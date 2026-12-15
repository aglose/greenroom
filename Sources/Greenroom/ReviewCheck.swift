import AppKit
import SwiftUI

/// `GREENROOM_STATE=EMPTY_DIR Greenroom --background --agent-check --review-check DIR`: the review side of the window
/// (docs/AGENT-FIRST-SPEC.md, A6). The rules by themselves (which criteria a check names, what a pull request's
/// state allows, the words an agent is given), the work file through a whole loop (a spec, checks that tick its
/// criteria, a review asked for and answered, comments given once, all read back from disk), then a temporary
/// repository with two worktrees in the window: the session panel on the chosen session in each state, Approve and
/// Request Changes through the panel's own functions, Mark as Reviewed taking a request back, and Merge with a
/// stand-in `gh` on the PATH (what it is asked, what it is told to do, a refusal said in its own words). Then what
/// A7 and A8 added that needs no simulator: the lane a call runs in and a device taken over, and CI watched for a
/// pushed commit (asked of the stand-in `gh`, shown in the loop, fetched by a stand-in `ci` recipe told to start no
/// workflow, told to the agent once; a build of an older commit that ends after a newer push, as when that push
/// cancelled its run, turns nothing of the newer commit red: issue 248). No engine is started and no real `gh` is run. The agent's side, a comment pinned to a node and the hooks' answers are
/// checked on real simulators by scripts/mcp-check.py --sessions. Also a spec read from a Markdown file of a third
/// worktree through the `spec` tool itself, the file read again when it changes, a criterion taken out after it
/// failed, one ticked by a second agent, and what was checked posted to the pull request through the stand-in `gh`:
/// by the panel's button, and with the person's switch on by Approve and before Merge; and criteria ticked on an APK
/// beside the session, with what they were seen on. And `evidence`, each criterion's before and after as PNG files
/// and a table, cropped or whole, from made-up stills (issue 196). And the one status of a session's commit (#250):
/// the panel, the stage and the card while CI builds its APK, when its build fails on CI and when a stand-in recipe
/// fails here, and that a build which failed for the commit before, or ends late for it, is a previous build and
/// not the session's state. Pictures are written to DIR (review.png, review-spec-file.png, review-superseded-ci.png,
/// review-building.png, review-failed.png, review-failed-here.png, review-failed-narrow.png, review-superseded.png).
/// One `[greenroom] review: ok|FAIL ...` line per step, then `review check: PASS|FAIL`; exits 0 or 1.
enum ReviewCheck {
    static func run(workbench wb: Workbench, dir: URL, capture: @escaping (URL) -> Void) {
        Task { @MainActor in
            let fm = FileManager.default
            var failures = 0
            func expect(_ ok: Bool, _ what: String) { if !ok { failures += 1 }; print("[greenroom] review: \(ok ? "ok  " : "FAIL") \(what)"); fflush(stdout) }
            func settle(_ seconds: Double = 0.5) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            @MainActor func wait(_ what: String, _ seconds: Double = 20, _ cond: @MainActor () -> Bool) async -> Bool {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { if cond() { return true }; try? await Task.sleep(nanoseconds: 100_000_000) }
                print("[greenroom] review: timed out waiting for \(what)")
                return false
            }
            func finish() -> Never {
                print("review check: " + (failures == 0 ? "PASS" : "FAIL"))
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

            // MARK: The rules, by themselves

            typealias C = Work.Spec.Criterion
            let spec = Work.Spec(title: "t", text: "", criteria: [C(text: "The total rounds to two decimals"), C(text: "The trip can be renamed"), C(text: "The trip keeps its dates")], link: nil, at: Date())
            expect(spec.indices("2").found == [1] && spec.indices("2,3").found == [1, 2] && spec.indices("1 3").found == [0, 2], "a criterion is named by its number, or several")
            expect(spec.indices("9").found.isEmpty && spec.indices("9").unknown == ["9"] && spec.indices("2,9").found == [1], "a number the spec does not have is said, the others still count")
            expect(spec.indices("the trip can be renamed").found == [1] && spec.indices("rounds").found == [0], "... or by its words, or a part only it has")
            expect(spec.indices("The trip").found.isEmpty && spec.indices("The trip").unknown == ["The trip"], "words two criteria share name neither")

            let pr = #"{"number":12,"title":"Round the total","url":"https://github.com/example/homesafe/pull/12","state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","headRefOid":"abc1234def","baseRefName":"main","reviewDecision":"","statusCheckRollup":[{"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"CheckRun","status":"IN_PROGRESS","conclusion":""},{"__typename":"StatusContext","state":"FAILURE"},{"__typename":"CheckRun","status":"COMPLETED","conclusion":"SKIPPED"}]}"#
            let info = Merger.parse(pr)
            expect(info?.number == 12 && info?.head == "abc1234def" && info?.base == "main" && info?.passed == 2 && info?.failed == 1 && info?.pending == 1 && info?.review == nil,
                   "a pull request as gh says it: its commit, its base, its checks counted (\(info.map { "\($0.passed)/\($0.failed)/\($0.pending)" } ?? "-"))")
            expect(info?.checksLine == "1 of 4 checks failed", "its checks in a line: \(info?.checksLine ?? "-")")
            expect(Merger.methods(#"{"squashMergeAllowed":true,"mergeCommitAllowed":false,"rebaseMergeAllowed":true,"viewerDefaultMergeMethod":"REBASE"}"#) == [.rebase, .squash],
                   "only the ways the repository allows, the one it prefers first")
            var at = Session(worktree: URL(fileURLWithPath: "/x/wt"), workspace: URL(fileURLWithPath: "/x"), head: "abc1234def", dirty: false, ahead: 0)
            if var i = info {
                expect(Merger.block(i, session: at) == nil, "an open pull request at the session's commit can be merged")
                at.head = "fff0000aaa"
                expect(Merger.block(i, session: at)?.contains("push first") == true, "one at another commit cannot: what is merged is what was looked at")
                at.head = "abc1234def"
                i.isDraft = true
                expect(Merger.block(i, session: at)?.contains("draft") == true, "a draft cannot")
                i.isDraft = false; i.mergeable = "CONFLICTING"
                expect(Merger.block(i, session: at) == "It has conflicts with main", "one with conflicts cannot")
                i.mergeable = "MERGEABLE"; i.state = "MERGED"
                expect(Merger.block(i, session: at) == "Merged", "a merged one says so")
                i.state = "OPEN"; i.review = "CHANGES_REQUESTED"
                let w = Merger.warnings(i, session: at, approved: false, criteria: (failed: 1, unchecked: 0))
                expect(w == ["1 of 4 checks failed on GitHub.", "A reviewer on GitHub asked for changes.", "You have not approved this commit in Greenroom.", "1 of the spec's criteria failed."],
                       "what the person is told before a merge: \(w)")
            }
            let pinned = Work.Comment(id: "c1", text: "This is cut off", at: Date(), pin: Work.Comment.Pin(label: "Total", frame: [10, 20, 300, 80], screen: "CartActivity", picture: nil))
            let plain = Work.Comment(id: "c2", text: "And two lines\nof it", at: Date())
            var answered = Work.Review(summary: "", asked: Date())
            answered.answer = .changes
            expect(WorkStore.words((answered, [pinned, plain])).text == "changes requested:\n- This is cut off\n  pinned to \"Total\" [10,20,300,80] on CartActivity\n- And two lines\n  of it",
                   "the words an agent is given: the answer, each comment, a pinned one with its node")
            expect(WorkStore.words((nil, [plain])).text.hasPrefix("1 comment from the person:") && WorkStore.words((answered, [])).text.contains("left no comment"), "comments alone, and changes asked for with none")
            answered.answer = .approved
            expect(WorkStore.words((answered, [])).text == "approved", "an approval is one word")

            // A spec read from a Markdown file of the repository.
            let ticket = """
            # Claims status self-service

            Ticket: [HS-12](https://example.invalid/browse/HS-12)

            Customers see where their claim is, in the portal.
            They no longer phone to ask.

            ## Constraints
            No new sign-in.

            ## Acceptance criteria
            - [ ] The status shows on the claim's screen
            - [x] The next step is named,
              with its expected date
            1. Nothing asks for a sign-in
                - not even on a cold start
            - The status shows on the claim's screen

            ## Out of scope
            - Loss adjusters
            """
            let read = SpecFile.parse(ticket, name: "HS-12.md")
            expect(read.title == "Claims status self-service" && read.link == "https://example.invalid/browse/HS-12"
                   && read.text == "Customers see where their claim is, in the portal.\nThey no longer phone to ask.",
                   "a spec file's heading is the title, its ticket line the link, what stands before the first section the text: \(read.title) | \(read.link ?? "-") | \(read.text)")
            expect(read.criteria == ["The status shows on the claim's screen", "The next step is named, with its expected date", "Nothing asks for a sign-in not even on a cold start"],
                   "its criteria are the list under the heading that says so: boxes and numbers taken off, a second line and a nested item joined, one said twice kept once: \(read.criteria)")
            let pasted = SpecFile.parse("---\ntitle: \"Round the total\"\njira: https://example.invalid/browse/HS-9\n---\nThe total is wrong.\n\n**Acceptance Criteria**\n* Two decimals\n* No rounding up\n\n**Notes**\n* not this", name: "x.md")
            expect(pasted.title == "Round the total" && pasted.link == "https://example.invalid/browse/HS-9" && pasted.criteria == ["Two decimals", "No rounding up"] && pasted.text == "The total is wrong.",
                   "a ticket pasted from a tracker reads too: front matter, a bold line for a heading: \(pasted.criteria)")
            let boxes = SpecFile.parse("Do this:\n- [ ] One\n- [ ] Two\n- a plain item", name: "todo.md")
            expect(boxes.title == "todo" && boxes.criteria == ["One", "Two"], "with no heading that says criteria, the boxes to tick are them, and the file's name the title: \(boxes.criteria)")
            let many = SpecFile.parse("# Many\n## Criteria\n" + (1...45).map { "- number \($0)" }.joined(separator: "\n"), name: "m.md")
            expect(many.criteria.count == 40 && many.named == 45, "a file that names more criteria than a spec holds gives the first forty, and says how many it named")

            // S5 + S6: Reproduction section parsing, 3rd-party spec provenance, Red -> Green proof, S7 machine proof, S8 enriched PR verdict, S9 subagent verifier.
            let bugSpec = SpecFile.parse("# Fix crash on empty cart\nJira: https://example.invalid/browse/BUG-42\n\n## Reproduction\n1. Open Cart with 0 items\n2. Tap Checkout\n\n## Acceptance Criteria\n- [ ] Checkout button is disabled when cart is empty", name: "BUG-42.md")
            expect(bugSpec.reproduction == ["Open Cart with 0 items", "Tap Checkout"] && bugSpec.criteria == ["Checkout button is disabled when cart is empty"],
                   "bug-fix specs parse ## Reproduction steps alongside Acceptance Criteria")
            var extWork = Work()
            extWork.authors = ["100@1"]
            var c1 = C(text: "Checkout button disabled on empty cart")
            c1.repro = C.Repro(at: Date(), build: "b0", why: "Checkout button was enabled")
            c1.state = .passed; c1.build = "b1"; c1.by = "100@1#qa-verifier"; c1.other = true; c1.subagent = true
            var c2 = C(text: "Zero failed API requests")
            c2.state = .passed; c2.build = "b1"; c2.proof = "network"; c2.by = "100@1#qa-verifier"; c2.other = true; c2.subagent = true
            extWork.spec = Work.Spec(title: "Fix crash on empty cart", text: "", criteria: [c1, c2], link: "https://example.invalid/browse/BUG-42", at: Date(), source: "jira", sourceId: "BUG-42", reproduction: bugSpec.reproduction)
            let diffEntry = Evidence.Entry(key: "b1", date: Date(), status: .done(screens: 6, crashes: 0, unfinished: false), changed: 1, changedWords: "1 changed against main")
            let enrichedMD = PullVerdict.markdown(extWork, head: "abc1234def", build: "b1", repository: nil, changes: diffEntry)
            expect(enrichedMD.contains("spec: Jira BUG-42")
                   && enrichedMD.contains("passed (reproduced ✗ → fixed ✓), seen on screen")
                   && enrichedMD.contains("passed, verified via network")
                   && enrichedMD.contains("checked by a verifier subagent")
                   && enrichedMD.contains("Screen diff: 1 screen changed"),
                   "enriched PR verdict surfaces 3rd-party Jira provenance, Red -> Green proof, machine proof channel, verifier subagent, and Screen diff")
            let subConn = AgentTools.Connection(cwd: nil, parent: ProcessInfo.processInfo.processIdentifier, agentId: "qa-1")
            expect(subConn.isSubagent && (subConn.agent?.hasSuffix("#qa-1") == true) && AgentTools.alive(subConn.agent ?? ""),
                   "subagent verifier connection carries distinct #agentId while remaining alive under its parent PID")

            // What was checked, as the comment on the pull request says it.
            var w0 = Work()
            w0.authors = ["100"]
            var k1 = C(text: "The status shows | for @sam"); k1.state = .passed; k1.build = "k1"; k1.by = "200"; k1.other = true
            var k2 = C(text: "The badge is green"); k2.state = .passed; k2.build = "k1"; k2.said = "looked at a screenshot"; k2.by = "100"
            var k3 = C(text: "The date shows"); k3.state = .failed; k3.note = "not on screen: \"12 May\""; k3.build = "k0"
            w0.spec = Work.Spec(title: "Claims status", text: "Customers see claim status.", criteria: [k1, k2, k3, C(text: "Loss adjusters see it too")], link: "https://example.invalid/browse/HS-12", at: Date(),
                                file: "specs/HS 12.md", fileDigest: "x", fileState: .committed, dropped: [Work.Spec.Dropped(text: "Old one", state: .failed, at: Date())])
            var r0 = Work.Review(summary: "", asked: Date(timeIntervalSince1970: 0))
            r0.answer = .approved; r0.answered = Date(timeIntervalSince1970: 1_800_000_000); r0.head = "abc1234def"
            w0.review = r0
            let md = PullVerdict.markdown(w0, head: "abc1234def", build: "k1", repository: "https://github.com/example/homesafe").components(separatedBy: "\n")
            expect(md.first == PullVerdict.marker && md.contains("### Greenroom: approved at `abc1234`")
                   && md.contains("**Claims status** · spec: [`specs/HS 12.md`](https://github.com/example/homesafe/blob/abc1234def/specs/HS%2012.md) · [from](https://example.invalid/browse/HS-12)"),
                   "the comment says the commit and the answer, and links the spec's file at that commit: \(md.prefix(4))")
            expect(md.contains("| 1 | The status shows \\| for @\u{200B}sam | passed, seen on screen |") && md.contains("| 2 | The badge is green | passed, the agent's word: looked at a screenshot |")
                   && md.contains("| 3 | The date shows | **FAILED**: not on screen: \"12 May\" (on an older build) |") && md.contains("| 4 | Loss adjusters see it too | not checked |")
                   && md.contains("2 of 4 criteria passed, 1 failed, 1 not checked."),
                   "each criterion with how it stands and how that is known; a name in it calls nobody: \(md.filter { $0.hasPrefix("| ") })")
            expect(md.contains("- Criterion 1 was checked by a second agent, not the one that built the app.") && md.contains("- Criterion 2 is the agent's own judgement, which Greenroom did not see for itself.")
                   && md.contains("- Taken out of the spec after it had **failed**: \u{201C}Old one\u{201D}") && md.contains("- Approved in Greenroom on 2027-01-15 at 08:00 UTC, for this commit."),
                   "what a reader should know beside the table: a second agent's check, the agent's word, what was taken out, the approval: \(md.filter { $0.hasPrefix("- ") })")
            let later = PullVerdict.markdown(w0, head: "fff0000aaa", build: "k1", repository: nil)
            expect(later.contains("### Greenroom: checked at `fff0000`") && later.contains("- Not approved in Greenroom for this commit.") && later.contains("spec: `specs/HS 12.md`")
                   && PullVerdict.signature(w0, head: "fff0000aaa") != PullVerdict.signature(w0, head: "abc1234def"), "an approval is of its commit: at another the comment says checked, not approved")
            w0.authors.append("200")
            expect(!w0.checkedByAnother(k1) && !PullVerdict.markdown(w0, head: "abc1234def", build: "k1", repository: nil).contains("second agent"), "an agent that builds the app is no longer a second one")
            expect(!PullVerdict.auto, "nothing is posted to a pull request unasked: the switch starts off")
            let me = AgentTools.Connection(cwd: nil, parent: ProcessInfo.processInfo.processIdentifier).agent ?? ""
            let stamp = me.split(separator: "@").last.flatMap { Int($0) } ?? 0
            expect(me.hasPrefix("\(ProcessInfo.processInfo.processIdentifier)@") && abs(Date().timeIntervalSince1970 - Double(stamp)) < 3600 && AgentTools.alive(me)
                   && !AgentTools.alive("\(ProcessInfo.processInfo.processIdentifier)@\(stamp - 5)") && !AgentTools.alive("0") && AgentTools.Connection().agent == nil,
                   "an agent is its process and when that started: a later process with the same id is not it (\(me))")

            // Taking one session's device over, and the lanes calls run in.
            let changedEntry = Evidence.Entry(key: "k1", date: Date(), status: .done(screens: 8, crashes: 1, unfinished: false), changed: 2, changedWords: "1 added, 1 changed against main")
            let ch = ReviewController.changesSummary(for: changedEntry)
            expect(ch?.line == "2 screens changed · 1 crash" && ch?.hasDiff == true && ch?.crashes == 1 && ch?.detail == "1 added, 1 changed against main",
                   "Changes summary surfaces changed screen count and crashes in the Session panel: \(ch?.line ?? "-")")
            let cleanEntry = Evidence.Entry(key: "k2", date: Date(), status: .done(screens: 8, crashes: 0, unfinished: false), changed: 0, changedWords: "Same as main")
            expect(ReviewController.changesSummary(for: cleanEntry)?.line == "No screens changed", "zero changed screens says so")
            let hModel = Highlights()
            hModel.show([[Highlight(target: .none, note: "Open Settings", gesture: .tap)], [Highlight(target: .none, note: "Check Version")]], path: true, seconds: nil, nodes: [])
            let wtActive = ReviewController.walkthroughSummary(for: hModel)
            expect(wtActive?.active == true && wtActive?.step == 1 && wtActive?.total == 2 && wtActive?.note == "Open Settings",
                   "an active walkthrough shows its step and note in the Session panel")
            hModel.dismiss()
            let wtReplay = ReviewController.walkthroughSummary(for: hModel)
            expect(wtReplay?.active == false && wtReplay?.canReplay == true && wtReplay?.total == 2,
                   "a dismissed walkthrough stays replayable from the Session panel")
            // One the person never walked is theirs to start: a ready session's headline offers it first (#250).
            hModel.replay(nodes: [])
            hModel.clear()
            expect(wtReplay?.fresh == false && ReviewController.walkthroughSummary(for: hModel)?.fresh == true && ReviewController.walkthroughSummary(for: hModel)?.canReplay == true,
                   "a walkthrough that was closed is replayed; one that was taken off the screen unwalked is still to start")

            // Per-criterion evidence image encoding (JPEG, PNG, WebP) and persistence.
            if let ctx = CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.setFillColor(NSColor.systemTeal.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
                if let sampleCG = ctx.makeImage() {
                    let jpg = EvidenceImageFormat.encode(sampleCG, format: .jpeg, maxSize: 300)
                    let png = EvidenceImageFormat.encode(sampleCG, format: .png, maxSize: 300)
                    let webp = EvidenceImageFormat.encode(sampleCG, format: .webp, maxSize: 300)
                    expect(jpg?.ext == "jpg" && jpg?.data.prefix(2) == Data([0xFF, 0xD8]), "criterion evidence encodes valid JPEG")
                    expect(png?.ext == "png" && png?.data.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]), "criterion evidence encodes valid PNG")
                    let webpOK: Bool
                    if EvidenceImageFormat.cwebpPath() != nil {
                        webpOK = webp?.ext == "webp" && webp?.data.prefix(4) == Data("RIFF".utf8)
                    } else {
                        webpOK = webp?.ext == "png" && webp?.data.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47])
                    }
                    expect(webpOK, "criterion evidence encodes valid WebP (or falls back to PNG when cwebp is absent): ext=\(webp?.ext ?? "-")")
                    if let pngData = png?.data, let rep = NSBitmapImageRep(data: pngData) {
                        expect(max(rep.pixelsWide, rep.pixelsHigh) == 300, "criterion evidence downscales to maxSize: \(rep.pixelsWide)x\(rep.pixelsHigh)")
                    }
                }
            }

            expect(AttentionState.judge(AttentionFacts(working: "Codex", taken: true)) == AttentionState(group: .needs, line: "You have the device: hand it back", tone: .warn),
                   "a session whose device the person took over needs them, to hand it back")
            let tools = AgentTools()
            tools.takeOver("/x/wt")
            expect(tools.takenSince("/x/wt") != nil && tools.takenSince("/x/other") == nil, "taking over is one session's, not every agent's")
            tools.handBack("/x/wt")
            expect(tools.takenSince("/x/wt") == nil && tools.takeNotice("/x/wt") == nil, "handing back an agent that was never refused tells it nothing")
            func lane(_ name: String?, _ args: [String: Any] = [:], cwd: String = "/x/wt", parent: Int32 = 7) -> String {
                let m: [String: Any] = name.map { ["method": "tools/call", "params": ["name": $0, "arguments": args]] } ?? ["method": "tools/list"]
                return AgentServer.laneKey(m, hint: AgentServer.Hint(cwd: URL(fileURLWithPath: cwd), parent: parent), tools: tools)
            }
            expect(lane("tap", ["sim": "s3", "text": "Add"]) == "sim:s3" && lane("screen", ["sim": "s4"]) == "sim:s4", "calls on a simulator run in that simulator's lane, one at a time")
            expect(lane("session") == "agent:7|/x/wt" && lane(nil) == "agent:7|/x/wt" && lane("session", cwd: "/x/other", parent: 9) == "agent:9|/x/other", "an agent's other calls run in its own lane, beside other agents'")
            expect(lane("launch") == "launch:/x/wt" && lane("launch", ["apk": "/y/app.apk"]) == "launch:/y/app.apk", "a launch waits in a lane of its own target")

            // The loop strip, drawn by itself (it shows over a session's device, and this check starts none): wide and narrow.
            let stripModel = LoopStripModel()
            stripModel.title = "feat/trip-rename"
            stripModel.action = "Review"
            stripModel.driver = "Claude Code is driving"
            stripModel.take = "Take Over"
            for (name, width) in [("strip.png", 980), ("strip-narrow.png", 620)] {
                let host = NSHostingView(rootView: LoopStripView(model: stripModel).frame(width: CGFloat(width), height: 38))
                host.frame = NSRect(x: 0, y: 0, width: width, height: 38)
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name))
                }
            }
            expect(fm.fileExists(atPath: dir.appendingPathComponent("strip.png").path), "the loop strip is drawn (strip.png, strip-narrow.png)")

            // MARK: First run is left

            await settle()
            if wb.connectShown {
                wb.window.makeFirstResponder(nil)
                wb.connectFlow.onDone?()
                await settle()
            }

            // MARK: A repository, two worktrees, and a stand-in gh

            func git(_ args: [String], in folder: URL) -> Bool {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                p.arguments = ["-c", "user.name=Check", "-c", "user.email=check@example.invalid", "-c", "commit.gpgsign=false"] + args
                p.currentDirectoryURL = folder
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { return false }
                p.waitUntilExit()
                return p.terminationStatus == 0
            }
            let base = dir.resolvingSymlinksInPath().appendingPathComponent("review-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
            let repo = base.appendingPathComponent("homesafe", isDirectory: true)
            try? fm.createDirectory(at: repo, withIntermediateDirectories: true)
            try? "hello\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            guard git(["init", "-q", "-b", "main"], in: repo), git(["add", "."], in: repo), git(["commit", "-q", "-m", "first"], in: repo),
                  git(["remote", "add", "origin", "https://github.com/example/homesafe.git"], in: repo) else {
                expect(false, "could not make the repository (is /usr/bin/git there?)"); finish()
            }
            let names = ["trip-rename", "total-rounding", "claims-status"]
            func wt(_ n: String) -> URL { base.appendingPathComponent(n, isDirectory: true) }
            for n in names {
                guard git(["worktree", "add", "-q", "-b", "feat/" + n, wt(n).path], in: repo) else { expect(false, "could not make worktree \(n)"); finish() }
            }
            // gh, played by a script: it answers from files, and writes down what it was asked.
            let bin = base.appendingPathComponent("bin", isDirectory: true)
            try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let ghLog = base.appendingPathComponent("gh.log"), prFile = base.appendingPathComponent("pr.json"), refuse = base.appendingPathComponent("refuse")
            let script = """
            #!/bin/sh
            echo "$*" >> "\(ghLog.path)"
            case "$1 $2" in
              "run list") if [ -f "\(base.path)/runs-$4.json" ]; then cat "\(base.path)/runs-$4.json"; else echo "[]"; fi ;;
              "pr view") if [ -f "\(prFile.path)" ]; then cat "\(prFile.path)"; else echo "no pull requests found for branch" >&2; exit 1; fi ;;
              "repo view") echo '{"squashMergeAllowed":true,"mergeCommitAllowed":true,"rebaseMergeAllowed":false,"viewerDefaultMergeMethod":"SQUASH"}' ;;
              "pr comment") if [ -f "\(base.path)/refuse-comment" ]; then echo "GraphQL: Resource not accessible by personal access token (addComment)" >&2; exit 1; fi
                            cp "$5" "\(base.path)/comment.md"; echo "https://github.com/example/homesafe/pull/$3#issuecomment-1" ;;
              "pr merge") if [ -f "\(refuse.path)" ]; then echo "X Pull request is not mergeable: the base branch policy prohibits the merge." >&2; exit 1; fi
                          sed -i '' 's/"OPEN"/"MERGED"/' "\(prFile.path)" ;;
              *) exit 1 ;;
            esac
            """
            try? script.write(to: bin.appendingPathComponent("gh"), atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("gh").path)
            LoginEnvironment.override = ["PATH": bin.path + ":/usr/bin:/bin"]
            func asked() -> [String] { ((try? String(contentsOf: ghLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

            let sessions = wb.sessions
            let hooks = HookSessions.shared
            hooks.reset()
            Notifier.deliver = { _, _, _ in }
            Notifier.inFront = { false }
            var clock = Date()
            WorkStore.now = { clock }
            HookSessions.now = { clock }
            _ = await sessions.addRepository(repo).value
            _ = await wait("the rows") { sessions.sessions.count == names.count + 1 && sessions.sessions.allSatisfy { !$0.head.isEmpty } }
            sessions.showAll(in: repo)
            func row(_ n: String) -> Session? { sessions.sessions.first { $0.worktree.lastPathComponent == n } }
            guard let trip = row("trip-rename"), let total = row("total-rounding"), let claims = row("claims-status") else { expect(false, "the worktrees are listed"); finish() }
            sessions.setAuto(.off, for: trip)
            let review = wb.review
            let store = WorkStore.shared
            func choose(_ s: Session) { sessions.focus = s.worktree.path; wb.reloadReview() }
            func state() -> SessionPanelState? { review.model.state }
            func build(_ s: Session) {
                sessions.adopt(Build(key: "key-" + s.worktree.lastPathComponent, apk: base.appendingPathComponent("none.apk"), source: .local, sha: s.head, ref: s.branch, dirty: false, date: clock), forWorktree: s.worktree.path)
            }
            let tripPath = trip.worktree.path, totalPath = total.worktree.path

            // MARK: The stage, on a chosen session with no simulator

            sessions.go(to: trip)
            wb.reload()
            await settle()
            expect(wb.sessionStageShown && wb.sessionStageTexts.first == trip.title && review.session?.worktree.path == tripPath,
                   "a session with no simulator has the stage and the panel to itself: \(wb.sessionStageTexts)")
            expect(!(wb.sessionStageTexts.last ?? "").isEmpty, "... and the stage says why nothing runs: \(wb.sessionStageTexts.last ?? "-")")

            // MARK: The panel, on the chosen session

            wb.window.setContentSize(NSSize(width: 1380, height: 900))
            choose(total)
            await settle()
            expect(state()?.title == "feat/total-rounding" && state()?.repository == "homesafe" && state()?.verdict == SessionPanelState.Verdict.none && state()?.headline == "Quiet",
                   "the panel is about the session the person chose: \(state()?.title ?? "-"), \(state()?.headline ?? "-")")
            expect(state()?.specTitle == nil && state()?.criteria.isEmpty == true && state()?.canAnswer == false, "a session without a spec, review request or build has nothing to approve")
            expect(!wb.sessionPanelShown && review.stripView.isHidden, "nothing opens by itself for a quiet session, and with no simulator there is no loop strip")

            // A T3 Code thread on the main checkout and a second harness in the same worktree.
            do {
                var named = trip
                let thread = AgentSession(folder: trip.worktree, title: "Rename a trip", running: true, source: .t3, provider: "claude-code")
                let other = AgentSession(folder: trip.worktree, title: "Earlier conversation", source: .hook, harness: "Codex")
                named.agent = other
                named.agentSessions = [thread, other]
                named.branch = "main"
                let namedState = review.state(for: named)
                expect(named.title == thread.title && namedState.sessionName == named.title && namedState.repository == "homesafe"
                       && namedState.harness == "Claude Code" && namedState.host == "T3 Code", "title, harness and project come from the same displayed thread even on main")
                await checkHandoffs(namedState, expect: expect)
                let picker = SessionPanelModel()
                picker.present(namedState)
                var copied: String?
                picker.onCopyBrief = { copied = $0 }
                picker.draft = "Keep my feedback here"
                picker.pin = Work.Comment.Pin(label: "Trip", frame: [1, 2, 3, 4], screen: "Trips")
                for page in [SessionPage.task, .opinion] {
                    picker.show(page)
                    expect(picker.destination == "Claude Code" && namedState.destinations == ["Claude Code", "Codex", "Cursor"],
                           "both briefs select the current provider once, ahead of other choices")
                    let original = picker.briefText
                    picker.briefText += " Edited"
                    picker.destination = "Codex"
                    picker.copyBrief()
                    expect(copied == original + " Edited" && picker.briefText == original + " Edited" && picker.draft == "Keep my feedback here" && picker.pin?.label == "Trip",
                           "changing the harness preserves the edited brief and pinned review")
                }
                expect(picker.briefText.contains("independently") && !picker.briefText.contains("Keep my feedback here"), "the second opinion gets a fresh brief")
                picker.show(.review)
                picker.show(.opinion)
                expect(picker.destination == "Claude Code" && picker.briefText.hasSuffix(" Edited"), "going back preserves edits while reopening selects the default")
                picker.show(.review)
                picker.onCancelPick = { [weak picker] in picker?.pinning = false }
                picker.pinning = true
                picker.show(.details)
                expect(!picker.pinning && picker.pin?.label == "Trip", "leaving review cancels picking and preserves the attached pin")
                picker.present(review.state(for: total))
                expect(picker.draft.isEmpty && picker.pin == nil && picker.page == .review, "switching worktrees leaves the draft and its pin behind")
                picker.show(.task)
                copied = nil
                picker.copyBrief()
                expect(picker.destination == nil && copied == nil, "a worktree with no harness asks the person to choose before copying")
                picker.present(namedState)
                expect(picker.draft == "Keep my feedback here" && picker.pin?.label == "Trip", "returning restores that worktree's draft and pin")
                named.agentSessions = [other]
                picker.present(review.state(for: named))
                picker.show(.opinion)
                expect(picker.destination == "Codex", "the same picker defaults to Codex on its own session")
            }

            // A spec, and checks that tick its criteria.
            build(trip)
            store.setSpec(tripPath, title: "Rename a trip", text: "A trip can be renamed from its detail screen.", criteria: ["The trip can be renamed", "The trip keeps its dates", "The total rounds to two decimals"], link: "https://example.invalid/issues/7")
            clock = clock.addingTimeInterval(30)
            store.noteCheck(tripPath, passed: true, summary: "PASS | TripActivity", build: "key-trip-rename", criteria: [0])
            store.noteCheck(tripPath, passed: false, summary: "FAIL | TripActivity | not on screen: \"3 nights\"", build: "key-trip-rename", criteria: [1], why: "not on screen: \"3 nights\"")
            clock = clock.addingTimeInterval(120)
            choose(trip)
            await settle()
            let c = state()?.criteria ?? []
            expect(state()?.specTitle == "Rename a trip" && c.count == 3 && c[0].state == .passed && c[0].detail == "Passed 2 min ago"
                   && c[1].state == .failed && c[1].detail == "Failed 2 min ago · not on screen: \"3 nights\"" && c[2].detail == "Not checked yet",
                   "the spec with each criterion as it stands: \(c.map(\.detail))")
            expect(sessions.loop(for: trip).first?.state == .done && sessions.loop(for: trip).first?.detail == "3 criteria", "the loop's first step is done: \(sessions.loop(for: trip).first?.detail ?? "-")")
            store.setSpec(tripPath, title: "Rename a trip", text: "", criteria: ["The trip can be renamed", "The trip keeps its dates and nights"], link: nil)
            expect(store.work(tripPath).spec?.criteria.map(\.state) == [.passed, Work.Spec.Criterion.State.none], "a spec declared again keeps the tick of a criterion whose words did not change")
            expect(store.work(tripPath).spec?.dropped?.map(\.text) == ["The trip keeps its dates"] && store.work(tripPath).spec?.dropped?.first?.state == .failed,
                   "... and one taken out after it failed is remembered as taken out")
            wb.reloadReview()
            expect(state()?.dropped == ["Taken out after it had failed: \u{201C}The trip keeps its dates\u{201D}"] && state()?.specSource == "Declared by the agent",
                   "the panel says so, and that the spec is the agent's own words: \(state()?.dropped ?? [])")
            store.setSpec("/x/back", title: "t", text: "", criteria: ["One", "Two"], link: nil)
            store.noteCheck("/x/back", passed: false, summary: "FAIL | A | not on screen: \"Two\"", build: nil, criteria: [1], why: "not on screen: \"Two\"")
            store.setSpec("/x/back", title: "t", text: "", criteria: ["One"], link: nil)
            store.setSpec("/x/back", title: "t", text: "", criteria: ["One", "Two"], link: nil)
            expect(store.work("/x/back").spec?.dropped == nil && store.work("/x/back").spec?.criteria.last?.state == .failed, "a failed criterion taken out and put back is still failed: leaving unticks nothing")
            store.forget("/x/back")
            store.noteCheck(tripPath, passed: true, summary: "PASS | TripActivity", build: "key-older", criteria: [1])
            wb.reloadReview()
            expect(state()?.criteria.last?.detail.hasSuffix("on an older build") == true, "a tick from an older build says so: \(state()?.criteria.last?.detail ?? "-")")

            // The agent asks for a review; the person goes to the session.
            choose(total)
            store.askReview(tripPath, summary: "Renaming works; the dates stay.")
            await settle()
            expect(sessions.attention(of: trip).group == .ready && wb.sidebarOutline.first == "# Your turn 1", "a session that asked is ready for review: \(wb.sidebarOutline.prefix(2))")
            choose(trip)
            await settle(0.8)
            expect(wb.sessionPanelShown, "going to a session that waits for a review opens its panel")
            expect(state()?.verdict == .asked && state()?.headline == "Review requested" && state()?.summary == "Renaming works; the dates stay." && state()?.canAnswer == true,
                   "it says what the agent said: \(state()?.summary ?? "-")")
            store.askReview(tripPath, summary: nil)
            expect(store.work(tripPath).review?.summary == "Renaming works; the dates stay.", "asking again joins the same request")
            expect(state()?.checkCount == "1 failed" && state()?.failedChecks == 1 && state()?.passedCriteria == 1
                   && state()?.errorDetails == ["FAIL | TripActivity | not on screen: \"3 nights\""]
                   && state()?.criteria.last?.historical == true, "the failed check is visible and an old tick does not count toward this build")
            let brief = state()?.reviewBrief ?? ""
            expect(brief.contains(trip.shortHead) && brief.contains("1. The trip can be renamed\n2. The trip keeps its dates and nights")
                   && !brief.contains("Renaming works") && !brief.contains("Passed") && !brief.contains("Failed") && !brief.contains(tripPath),
                   "a fresh reviewer gets the branch, commit and criteria without the prior review or local path")
            capture(dir.appendingPathComponent("review.png"))
            review.model.show(.details)
            await settle()
            expect(review.model.page == .details && state()?.progress.map(\.name) == LoopStep.names, "Details shows the six steps")
            capture(dir.appendingPathComponent("review-details.png"))
            review.openLoopStep("Review")
            expect(review.model.page == .review, "the review step brings the feedback pane back")
            await settle()

            // Request Changes needs something said.
            review.requestChanges()
            expect(store.work(tripPath).reviewWaiting != nil && review.model.askingChanges, "Request Changes with nothing written answers nothing and brings the comment box to the person")
            await settle()
            capture(dir.appendingPathComponent("review-asking.png"))
            review.model.draft = "The nights are missing under the dates"
            // Hopping from Review to a debugging pane shows "Back to Review" and preserves the comment draft (S4).
            wb.show(.network)
            await settle(0.4)
            expect(wb.showingNetwork && wb.isShowingReviewBackPill && review.model.draft == "The nights are missing under the dates",
                   "hopping from Review to Network shows the Back to Review pill and keeps the comment draft")
            capture(dir.appendingPathComponent("review-back-pill.png"))
            wb.showSession()
            await settle(0.3)
            expect(wb.sessionPanelShown && !wb.isShowingReviewBackPill && review.model.draft == "The nights are missing under the dates",
                   "returning to Review hides the pill and restores the comment draft")
            review.requestChanges()
            await settle()
            var w = store.work(tripPath)
            expect(w.review?.answer == .changes && w.pending.count == 1 && review.model.draft.isEmpty && !review.model.askingChanges, "with a comment written it is sent with the answer")
            expect(state()?.verdict == .changes && state()?.headline.hasPrefix("Changes requested") == true && state()?.canAnswer == false
                   && state()?.answerNote == "The agent hears it with its next call, or when its turn ends.", "the panel says what was answered, and that the agent has not heard yet")
            expect(sessions.attention(of: trip).group != .ready && state()?.comments.first?.status == "Not given yet" && state()?.comments.first?.pending == true, "the session is no longer waiting for the person")
            let given = store.deliver(tripPath, via: "review")
            expect(given.map { WorkStore.words($0).text } == "changes requested:\n- The nights are missing under the dates", "the agent is given the answer and the comment")
            expect(store.deliver(tripPath, via: "review") == nil, "... once")
            wb.reloadReview()
            expect(state()?.answerNote == "The agent has been told." && state()?.comments.first?.status == "Given just now, with the answer to its review" && state()?.canAnswer == true,
                   "and the panel says it was told, with Approve there for what comes of it: \(state()?.comments.first?.status ?? "-")")
            let id = store.work(tripPath).comments.first?.id ?? ""
            store.removeComment(tripPath, id: id)
            expect(store.work(tripPath).comments.count == 1, "a comment the agent was given cannot be taken back")
            review.model.draft = "One more thing"
            review.send()
            let pending = store.work(tripPath).pending.first?.id ?? ""
            review.remove(pending)
            expect(store.work(tripPath).comments.count == 1 && store.work(tripPath).pending.isEmpty, "one it was not given can")

            // It asks again, and is approved: for the commit the session is at.
            clock = clock.addingTimeInterval(60)
            store.askReview(tripPath, summary: "Nights added.")
            wb.reloadReview()
            expect(state()?.verdict == .asked && state()?.canAnswer == true, "asked again, the answer is wanted again")
            review.approve()
            await settle()
            w = store.work(tripPath)
            expect(w.review?.answer == .approved && w.review?.head == trip.head && sessions.approvalStands(trip), "Approve answers it, for the commit the session is at")
            expect(state()?.verdict == .approved && state()?.headline.hasPrefix("Approved") == true && sessions.loop(for: trip).last?.detail == "approved", "the panel and the loop say approved")
            expect(store.deliver(tripPath, via: "turn end").map { WorkStore.words($0).text } == "approved", "the agent is told: approved")
            // What the session took is kept for the Summary window, under its repository and branch.
            let took = SummaryStore.shared.entries.first { $0.branch == "feat/trip-rename" }
            expect(took?.repository == "homesafe" && took?.title == "Rename a trip" && took?.rework == 1 && took?.asked == 2 && took?.approved != nil && took?.outcome == "Approved"
                   && !SummaryStore.shared.entries.contains { $0.branch == "main" },
                   "the Summary has the session: a round of rework, two reviews asked for, approved; the repository's own checkout is not in it: \(took.map { "\($0.rework)/\($0.asked) \($0.outcome)" } ?? "none")")

            // Ready by its turn's end, with no review asked for: the answer is kept for the agent all the same.
            build(total)
            hooks.heard(HookLog.Event(time: clock, harness: "codex", session: "s-total", cwd: total.worktree, event: "UserPromptSubmit"))
            store.noteCheck(totalPath, passed: true, summary: "PASS | CartActivity", build: "key-total-rounding")
            clock = clock.addingTimeInterval(20)
            hooks.heard(HookLog.Event(time: clock, harness: "codex", session: "s-total", cwd: total.worktree, event: "Stop"))
            _ = await wait("total-rounding ready") { sessions.attention(of: total).group == .ready }
            choose(total)
            await settle()
            expect(state()?.verdict == .ready && state()?.headline == "Ready for review" && state()?.checkCount == "1 passed", "a turn that ended with checks is ready, and says why: \(state()?.summary ?? "-")")
            var ready = review.state(for: total)
            ready.walkthrough = ReviewController.walkthroughSummary(for: hModel)
            expect(ready.offersWalkthrough, "a saved path is offered first when the current build passed")
            let guidePanel = SessionPanelModel()
            guidePanel.present(ready)
            expect(guidePanel.showsWalkthrough, "the session shows the walkthrough")
            guidePanel.show(.details)
            expect(!guidePanel.showsWalkthrough, "the agent is not told the walkthrough is visible in Details")
            ready.failedChecks = 1
            expect(!ready.offersWalkthrough, "a failed check does not offer a verified path")
            ready.failedChecks = 0
            ready.walkthrough?.place = "on another device"
            expect(!ready.offersWalkthrough, "another simulator's walkthrough is not the verified path")
            review.approve()
            await settle()
            expect(store.work(totalPath).answerWaiting?.answer == .approved && sessions.attention(of: total).group != .ready, "approving it keeps the answer for the agent, and the session is dealt with")
            hooks.heard(HookLog.Event(time: clock, harness: "codex", session: "s-total", cwd: total.worktree, event: "Stop"), continues: true)
            expect(hooks.midTurn(in: total.worktree), "a turn's end answered with what the person said leaves the session working")

            // Mark as Reviewed takes a waiting request back.
            clock = clock.addingTimeInterval(60)
            store.askReview(totalPath, summary: "Rounded.")
            expect(sessions.attention(of: total).group == .ready, "it asks")
            sessions.markReviewed(total)
            expect(store.work(totalPath).review == nil && sessions.attention(of: total).group != .ready, "Mark as Reviewed takes the request back")

            // Read back from disk.
            let kept = store.work(tripPath)
            store.reset()
            expect(store.work(tripPath) == kept && kept.spec != nil && kept.review != nil && kept.comments.count == 1, "the spec, the review and the comments are read back from the session's work file")

            // MARK: Merge, through a stand-in gh

            func writePR(head: String, state: String = "OPEN", checks: String = #"[{"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS"}]"#) {
                let json = #"{"number":12,"title":"Rename a trip","url":"https://github.com/example/homesafe/pull/12","state":"\#(state)","isDraft":false,"mergeable":"MERGEABLE","headRefOid":"\#(head)","baseRefName":"main","reviewDecision":"","statusCheckRollup":\#(checks)}"#
                try? json.write(to: prFile, atomically: true, encoding: .utf8)
            }
            choose(total)
            _ = await wait("no pull request") { asked().contains { $0.hasPrefix("pr view feat/total-rounding") } }
            await settle()
            _ = await wait("no pull request known") { review.model.merge.none }
            expect(review.model.merge == MergeLine(none: true) && !review.model.merge.canMerge, "a branch with no pull request shows no Merge, and says there is none")
            review.askForPull()
            review.askForPull()
            expect(store.work(totalPath).pending.map(\.text) == ["Please open a pull request for this branch."], "... and the agent can be asked for one, once")
            _ = store.deliver(totalPath, via: "tool answer")
            writePR(head: trip.head)
            clock = clock.addingTimeInterval(120)
            choose(trip)
            _ = await wait("the pull request") { review.model.merge.number == 12 && review.model.merge.canMerge }
            expect(review.model.merge.canMerge && review.model.merge.detail == "2 checks passed · can be merged into main" && review.model.merge.title == "Rename a trip",
                   "the session's pull request, read from gh: \(review.model.merge.detail)\(review.model.merge.blocked)")
            var question = ""
            var offered: [Merger.Method] = []
            Merger.answerForCheck = { text, methods in question = text; offered = methods; return nil }
            review.merge()
            await settle()
            expect(!asked().contains { $0.hasPrefix("pr merge") } && question.hasPrefix("\u{201C}Rename a trip\u{201D} into main, as your GitHub account. 2 checks passed on GitHub.") && offered == [.squash, .merge],
                   "Merge asks first, saying what and as whom, and offers the repository's ways: \(question) \(offered.map(\.rawValue))")
            expect(question.contains("1 of the spec's criteria") == false && !question.contains("You have not approved"), "an approved commit with its criteria checked carries no warning")
            try? "".write(to: refuse, atomically: true, encoding: .utf8)
            Merger.answerForCheck = { _, methods in methods.first }
            review.merge()
            _ = await wait("gh's refusal") { wb.lastSaid.hasPrefix("Not merged") }
            expect(wb.lastSaid == "Not merged: X Pull request is not mergeable: the base branch policy prohibits the merge.", "a merge GitHub refuses is said in gh's own words: \(wb.lastSaid)")
            try? fm.removeItem(at: refuse)
            _ = await wait("merge offered again") { review.model.merge.canMerge }
            review.merge()
            _ = await wait("the merge") { wb.lastSaid.hasPrefix("Merged") }
            expect(asked().last { $0.hasPrefix("pr merge") } == "pr merge 12 --squash --match-head-commit \(trip.head)", "it merges that pull request, that way, at the commit the session is at: \(asked().last { $0.hasPrefix("pr merge") } ?? "-")")
            _ = await wait("merged shown") { review.model.merge.merged }
            expect(wb.lastSaid == "Merged #12 into main" && review.model.merge.merged && !review.model.merge.canMerge && review.model.merge.blocked == "Merged", "and the panel says it is merged: \(wb.lastSaid) | \(review.model.merge)")
            expect(SummaryStore.shared.entries.first { $0.branch == "feat/trip-rename" }?.outcome == "Merged", "... and so does the Summary")
            // A commit nobody approved here, with a failing check on GitHub: the question says both.
            writePR(head: total.head, checks: #"[{"__typename":"StatusContext","state":"FAILURE"}]"#)
            clock = clock.addingTimeInterval(120)
            choose(total)
            _ = await wait("total's pull request") { review.model.merge.canMerge }
            Merger.answerForCheck = { text, _ in question = text; return nil }
            review.merge()
            await settle()
            expect(question.contains("1 of 1 check failed on GitHub.") && question.contains("You have not approved this commit in Greenroom."), "what is not right is said before the person says yes: \(question)")
            expect(!AgentTools.tools.contains { $0.name.contains("merge") || $0.name == "approve" }, "no tool of the agent interface merges or approves")

            // MARK: A spec that is a file of the repository, who checked, and what is said on the pull request

            guard let agentTools = wb.agentTools else { expect(false, "the agent interface is there"); finish() }
            // Two agents: this process, which runs, and its parent, which runs too and is another.
            let author = ProcessInfo.processInfo.processIdentifier, second = getppid()
            func connection(_ agent: Int32, _ s: Session) -> AgentTools.Connection { AgentTools.Connection(cwd: s.worktree, parent: agent, session: s) }
            // A tool, called as an agent calls it: on a thread of its own, the main thread free to answer it.
            func tool(_ name: String, _ args: [String: Any], as agent: Int32, in s: Session) async -> String {
                await withCheckedContinuation { cont in
                    DispatchQueue.global().async {
                        do { cont.resume(returning: (try agentTools.perform(name, args, connection(agent, s)).first?["text"] as? String) ?? "") }
                        catch { cont.resume(returning: "error: " + ((error as? AgentTools.Failure)?.message ?? "\(error)")) }
                    }
                }
            }
            func ticked(_ line: String, _ args: [String: Any], as agent: Int32, in s: Session) async -> String {
                await withCheckedContinuation { cont in
                    DispatchQueue.global().async { cont.resume(returning: agentTools.noteCheck(line, args, connection(agent, s)) ?? "") }
                }
            }
            let claimsPath = claims.worktree.path
            let specFile = claims.worktree.appendingPathComponent("specs/HS-12.md")
            try? fm.createDirectory(at: specFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? ticket.write(to: specFile, atomically: true, encoding: .utf8)
            sessions.setAuto(.off, for: claims)
            var said = await tool("spec", ["file": "specs/HS-12.md"], as: author, in: claims)
            expect(said.hasPrefix("the person now sees: Claims status self-service\nfrom specs/HS-12.md (not committed yet)") && said.contains("1. [ ] The status shows on the claim's screen")
                   && said.contains("from https://example.invalid/browse/HS-12") && said.hasSuffix("tick each with check: criterion is its number"),
                   "spec with file reads the spec from the repository's own file: \(said)")
            var held = store.work(claimsPath)
            expect(held.spec?.file == "specs/HS-12.md" && held.spec?.fileState == .untracked && held.spec?.criteria.count == 3 && held.authors == [connection(author, claims).agent ?? "-"] && held.authors.first?.contains("@") == true, "it is kept with where it is from, and who declared it")
            choose(claims)
            await settle()
            expect(state()?.specSource == "From specs/HS-12.md · not committed yet" && state()?.specSourceWarns == true && state()?.specTitle == "Claims status self-service",
                   "the panel says the file, and that it is not committed: \(state()?.specSource ?? "-")")
            said = await tool("spec", ["title": "Easier", "criteria": ["Something shows"]], as: author, in: claims)
            expect(said.hasPrefix("error: this session's spec is the file specs/HS-12.md") && store.work(claimsPath).spec?.criteria.count == 3,
                   "an agent does not put its own criteria in the place of a spec it was given: \(said)")
            said = await tool("spec", ["file": "../homesafe/README.md"], as: author, in: claims)
            expect(said.hasSuffix("is not in this worktree: a spec's file is one of the repository's own"), "a file outside the worktree is not read: \(said)")
            said = await tool("spec", ["file": "specs/none.md"], as: author, in: claims)
            expect(said == "error: there is no file specs/none.md in this worktree", "... and one that is not there is said: \(said)")
            // The second criterion fails; the file then loses it. The next check reads the file again.
            said = await ticked("FAIL | ClaimActivity | not on screen: \"Next step\"", ["criterion": "2", "visible": ["Next step"]], as: author, in: claims)
            expect(said.hasPrefix("criterion 2 FAILED: The next step is named, with its expected date") && store.work(claimsPath).checkedByAnother(store.work(claimsPath).spec!.criteria[1]) == false,
                   "the agent that declared the spec ticks as itself: \(said)")
            try? ticket.replacingOccurrences(of: "- [x] The next step is named,\n  with its expected date\n", with: "").write(to: specFile, atomically: true, encoding: .utf8)
            said = await ticked("PASS | ClaimActivity", ["criterion": "1", "visible": ["Status"]], as: second, in: claims)
            held = store.work(claimsPath)
            expect(said.contains("criterion 1 passed: The status shows on the claim's screen") && said.contains("the spec's file specs/HS-12.md changed: it has 2 criteria now")
                   && held.spec?.criteria.count == 2 && held.spec?.dropped?.map(\.text) == ["The next step is named, with its expected date"],
                   "a file that changed is read again before a criterion is ticked, and what it lost after failing is remembered: \(said)")
            expect(held.checkedByAnother(held.spec!.criteria[0]) && held.spec?.criteria[0].by == connection(second, claims).agent, "a criterion ticked by another agent than the one that declared or built is a second agent's")
            said = await ticked("PASS | ClaimActivity | the agent's word: no sign-in screen came", ["criterion": "2", "passed": true, "note": "no sign-in screen came"], as: author, in: claims)
            wb.reloadReview()
            let cs = state()?.criteria ?? []
            expect(cs.count == 2 && cs[0].detail == "Passed just now · by a second agent" && cs[1].detail == "Passed just now · the agent's word: no sign-in screen came"
                   && state()?.dropped.count == 1, "the panel says who checked and what is only the agent's word: \(cs.map(\.detail))")
            // Leave this row until the stand-in knows the new head. Otherwise a refresh can cache
            // the previous pull request against the new commit before writePR gets to run.
            choose(total)
            // The file is committed: asking about the spec asks git again.
            guard git(["add", "specs"], in: claims.worktree), git(["commit", "-q", "-m", "the spec"], in: claims.worktree) else { expect(false, "could not commit the spec"); finish() }
            sessions.refresh(supersede: true)
            _ = await wait("the spec's commit") { row("claims-status")?.head != claims.head }
            guard let claims2 = row("claims-status") else { finish() }
            said = await tool("spec", [:], as: author, in: claims2)
            expect(said.hasPrefix("Claims status self-service\nfrom specs/HS-12.md (committed)") && store.work(claimsPath).spec?.fileState == .committed, "once committed it says so: \(said.prefix(80))")

            // What was checked is said on the pull request when the person asks.
            writePR(head: claims2.head)
            clock = clock.addingTimeInterval(120)
            choose(claims2)
            _ = await wait("the pull request of the spec's session") { review.model.merge.number == 12 && review.model.merge.canPost }
            expect(review.model.merge.canPost && review.model.merge.posted.isEmpty && !asked().contains { $0.hasPrefix("pr comment") }, "nothing is posted until the person asks, and the panel offers it")
            await settle()
            capture(dir.appendingPathComponent("review-spec-file.png"))
            let commentFile = base.appendingPathComponent("comment.md")
            func comment() -> String { (try? String(contentsOf: commentFile, encoding: .utf8)) ?? "" }
            // How often gh was asked to comment: the one it refuses below counts too.
            func comments() -> Int { asked().filter { $0.hasPrefix("pr comment") }.count }
            try? "".write(to: base.appendingPathComponent("refuse-comment"), atomically: true, encoding: .utf8)
            review.postVerdict()
            _ = await wait("gh's refusal of the comment") { wb.lastSaid.hasPrefix("Not posted") }
            expect(wb.lastSaid == "Not posted to #12: GraphQL: Resource not accessible by personal access token (addComment)" && store.work(claimsPath).posted == nil && review.model.merge.canPost,
                   "a comment GitHub refuses is said in gh's own words, and can be tried again: \(wb.lastSaid)")
            try? fm.removeItem(at: base.appendingPathComponent("refuse-comment"))
            review.postVerdict()
            _ = await wait("the comment") { wb.lastSaid.hasPrefix("Posted") }
            let first = comment()
            expect(asked().last { $0.hasPrefix("pr comment") }?.hasPrefix("pr comment 12 --body-file ") == true && first.hasPrefix(PullVerdict.marker + "\n### Greenroom: checked at `\(claims2.shortHead)`"),
                   "Post What Was Checked adds a comment to that pull request, of the commit the session is at: \(first.split(separator: "\n").prefix(2))")
            expect(first.contains("spec: [`specs/HS-12.md`](https://github.com/example/homesafe/blob/\(claims2.head)/specs/HS-12.md)") && first.contains("| 1 | The status shows on the claim's screen | passed, seen on screen |")
                   && first.contains("- Criterion 1 was checked by a second agent") && first.contains("- Criterion 2 is the agent's own judgement")
                   && first.contains("- Taken out of the spec after it had **failed**: \u{201C}The next step is named, with its expected date\u{201D}") && first.contains("- Not approved in Greenroom for this commit."),
                   "it says the spec's file at the commit, each criterion, who checked, what was taken out, and that nobody approved yet")
            expect(!first.contains(claimsPath) && !first.contains(NSHomeDirectory()), "no path of this Mac is in it")
            let leftover = (try? fm.contentsOfDirectory(atPath: Engine.shared.state.appendingPathComponent("verdicts").path)) ?? []
            expect(leftover.isEmpty, "the file gh was given is removed: \(leftover)")
            wb.reloadReview()
            expect(!review.model.merge.canPost && review.model.merge.posted == "What was checked here is on the pull request, since just now"
                   && store.work(claimsPath).posted?.url == "https://github.com/example/homesafe/pull/12#issuecomment-1", "the panel says it is there, and the same is not offered twice: \(review.model.merge.posted)")
            // With the person's switch on, an approval is said there too, and what changed since goes before a merge.
            PullVerdict.auto = true
            review.approve()
            _ = await wait("the approval's comment") { comments() == 3 && comment().contains("approved at") }
            expect(comment().contains("### Greenroom: approved at `\(claims2.shortHead)`") && comment().contains("- Approved in Greenroom on "), "with the switch on, approving posts the approval: \(comment().split(separator: "\n").dropFirst().first ?? "-")")
            store.noteCheck(claimsPath, passed: true, summary: "PASS | ClaimActivity", build: nil, criteria: [1])
            _ = await wait("merge offered for the spec's session") { review.model.merge.canMerge }
            Merger.answerForCheck = { _, methods in methods.first }
            review.merge()
            _ = await wait("the merge of the spec's session") { wb.lastSaid.hasPrefix("Merged") }
            let order = asked().filter { $0.hasPrefix("pr comment") || $0.hasPrefix("pr merge") }
            expect(comments() == 4 && order.last == "pr merge 12 --squash --match-head-commit \(claims2.head)" && order.dropLast().last?.hasPrefix("pr comment 12") == true
                   && comment().contains("| 2 | Nothing asks for a sign-in not even on a cold start | passed, seen on screen |"),
                   "... and merging first says what stands now, when that is more than was posted: \(order.suffix(2).map { $0.prefix(20) })")
            PullVerdict.auto = false

            // An APK launched beside the session (issue 162): texts seen on it tick the named worktree's criteria, and
            // what they were seen on is said. No engine is started: the simulators are only named.
            func strange(_ apk: URL, _ line: String, _ args: [String: Any]) async -> String {
                await withCheckedContinuation { cont in
                    DispatchQueue.global().async {
                        var c = connection(author, claims2)
                        c.asked = true
                        agentTools.currentSim = Simulator(apk: apk, log: base.appendingPathComponent("none.log"))
                        defer { agentTools.currentSim = nil }
                        cont.resume(returning: agentTools.noteCheck(line, args, c) ?? "")
                    }
                }
            }
            let ciAPK = base.appendingPathComponent("app-ci.apk")
            try? Data("not an apk, for a check".utf8).write(to: ciAPK)
            store.setSpec(claimsPath, title: "Beside", text: "", criteria: ["One", "Two", "Three", "Four"], link: nil)
            said = await strange(ciAPK, "PASS | ClaimActivity", ["criterion": "2", "visible": ["Two"]])
            expect(said.contains("criterion 2 passed: Two") && said.contains("on app-ci.apk, beside the session") && said.hasSuffix("not checked yet: 1, 3, 4"),
                   "texts seen on an APK beside the session tick, say what on, and the criteria left are named: \(said)")
            said = await strange(ciAPK, "FAIL | ClaimActivity | not on screen: \"Three\"", ["criterion": "3", "visible": ["Three"]])
            expect(said.contains("criterion 3 FAILED: Three") && said.hasSuffix("not checked yet: 1, 4; failed: 3"), "... and a fail marks it failed: \(said)")
            said = await strange(ciAPK, "PASS | ClaimActivity | the agent's word: blue", ["criterion": "1", "passed": true, "note": "blue"])
            func standing(_ i: Int) -> Work.Spec.Criterion? { store.work(claimsPath).spec?.criteria[i] }
            expect(said.contains("criterion 1 passed: One") && said.contains("on app-ci.apk, beside the session") && standing(0)?.said == "blue" && standing(0)?.beside == "app-ci.apk" && standing(0)?.build == nil,
                   "the agent's word there is kept the same way: \(said)")
            expect(standing(1)?.beside == "app-ci.apk" && standing(1)?.build == nil && standing(1)?.recording == nil && store.work(claimsPath).checks(on: nil).allSatisfy { $0.beside == nil },
                   "it claims no build and no recording, and is not counted among the session's checks")
            choose(claims2)
            wb.reloadReview()
            expect(state()?.criteria[1].detail == "Passed just now · on app-ci.apk, beside the session" && state()?.criteria[0].detail == "Passed just now · the agent's word: blue · on app-ci.apk, beside the session",
                   "the panel says so: \(state()?.criteria.map(\.detail) ?? [])")
            func verdict(_ build: String?) -> String { PullVerdict.markdown(store.work(claimsPath), head: claims2.head, build: build, repository: nil) }
            expect(verdict(nil).contains("| 2 | Two | passed, seen on screen (on app-ci.apk, beside the session) |") && verdict("key-now").contains("(on app-ci.apk, beside the session)")
                   && verdict(nil).contains("- Criteria 1, 2 and 3 were checked on an APK that ran beside the session") && !verdict(nil).contains(base.path),
                   "... and the comment on the pull request, with the file's name and no path")
            store.setSpec(claimsPath, title: "Beside", text: "", criteria: ["One"], link: nil)
            expect(verdict(nil).contains("after it had passed on app-ci.apk, beside the session: \u{201C}Two\u{201D}"), "one that is taken out is said to have been checked there")
            store.setSpec(claimsPath, title: "Beside", text: "", criteria: ["One", "Two", "Three", "Four"], link: nil)
            expect(standing(1)?.state == .passed && standing(1)?.beside == "app-ci.apk", "taken out and put back, it still says so")
            let signed = PullVerdict.signature(store.work(claimsPath), head: claims2.head)
            store.noteCheck(claimsPath, passed: true, summary: "PASS | ClaimActivity", build: nil, criteria: [1])
            expect(standing(1)?.beside == nil && signed != PullVerdict.signature(store.work(claimsPath), head: claims2.head), "checked on the session's own since, it no longer does, and the comment is another")
            // A stored build is known by its folder: the session's own is its own wherever it ran.
            let storedAPK = sessions.store.folder(of: "0123456789abcdef").appendingPathComponent("app.apk")
            try? fm.createDirectory(at: storedAPK.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("not an apk, for a check".utf8).write(to: storedAPK)
            said = await strange(storedAPK, "PASS | ClaimActivity", ["criterion": "4", "visible": ["Four"]])
            expect(said.contains("on build 01234567, beside the session") && standing(3)?.build == nil && standing(3)?.on("key-now") == "on build 01234567, beside the session",
                   "a stored build that is not the session's is said to be that build: \(said)")
            sessions.adopt(Build(key: "0123456789abcdef", apk: storedAPK, source: .local, sha: claims2.head, ref: nil, dirty: false, date: clock), forWorktree: claimsPath)
            said = await strange(storedAPK, "PASS | ClaimActivity", ["criterion": "4", "visible": ["Four"]])
            expect(!said.contains("beside") && standing(3)?.beside == nil && standing(3)?.build == "0123456789abcdef", "... and the session's build is that: \(said)")
            // The agent's word with no simulator named, where several or none run (issue 171), as the server calls it.
            func call(_ args: [String: Any], _ c: AgentTools.Connection) async -> String {
                await withCheckedContinuation { cont in
                    DispatchQueue.global().async {
                        do { cont.resume(returning: (try agentTools.call("check", args, connection: c).first?["text"] as? String) ?? "") }
                        catch { cont.resume(returning: "error: " + ((error as? AgentTools.Failure)?.message ?? "\(error)")) }
                    }
                }
            }
            let mine = connection(author, claims2)
            store.setSpec(claimsPath, title: "Word", text: "", criteria: ["Red", "Green", "Blue"], link: nil)
            async let red = call(["criterion": "1", "passed": true, "note": "red"], mine)
            async let green = call(["criterion": "2", "passed": true, "note": "green"], mine)
            async let blue = call(["criterion": "3", "passed": true, "note": "blue"], mine)
            let words = await [red, green, blue]
            // Each counts from the state after its own: what is left after one is part of what was left after the one before.
            let lefts = words.compactMap { $0.split(separator: "\n").last.map(String.init) }.sorted { $0.count > $1.count }
            let sets = words.map { w -> Set<Substring> in w.range(of: "not checked yet: ").map { Set(w[$0.upperBound...].split(separator: ",").map { $0.drop { $0 == " " } }) } ?? [] }
            expect(sets.map(\.count).sorted() == [0, 1, 2] && sets.indices.allSatisfy { !sets[$0].contains(Substring(String($0 + 1))) }
                   && sets.allSatisfy { a in sets.allSatisfy { a.isSubset(of: $0) || $0.isSubset(of: a) } } && words.filter { $0.contains("every criterion has passed") }.count == 1,
                   "three given at once each answer what is left after their own: \(lefts)")
            expect(words[0].hasPrefix("PASS | no simulator | the agent's word: red\ncriterion 1 passed: Red"), "the agent's word needs no simulator: \(words[0])")
            expect(standing(0)?.said == "red" && standing(0)?.build == "0123456789abcdef" && standing(0)?.on("key-now") != nil && standing(0)?.recording == nil && standing(0)?.beside == nil,
                   "... and is of the session's build, with no moment of a recording")
            said = await call(["criterion": "2", "passed": false, "note": "it is teal"], mine)
            expect(said.hasPrefix("FAIL | no simulator | the agent's word: it is teal") && standing(1)?.note == "the agent's word: it is teal", "a fail keeps what was said: \(said)")
            var named = connection(author, total)
            (named.asked, named.session) = (true, claims2)
            said = await call(["criterion": "2", "passed": true], named)
            expect(said.hasPrefix("PASS | no simulator | the agent's word\ncriterion 2 passed: Green"), "with worktree it is that session's: \(said)")
            said = await call(["criterion": "2", "visible": ["Green"], "passed": true], named)
            expect(said.hasPrefix("error: ") && said.contains("has no simulator running"), "... while texts still need its simulator: \(said)")
            said = await call(["criterion": "2", "visible": ["Green"]], mine)
            expect(said == "error: no simulator is running: launch an APK first", "... or one that runs: \(said)")
            said = await call(["criterion": "2", "passed": true, "sim": "s999"], mine)
            expect(said == "error: no running simulator s999: call simulators", "a simulator that does not run is still refused: \(said)")
            said = await call(["criterion": "2", "passed": true], AgentTools.Connection())
            expect(said.hasPrefix("error: nothing was ticked: this folder is not a worktree") && said.hasSuffix("with worktree, or its simulator with sim"), "from no session it is refused, and says how: \(said)")
            said = await call(["passed": true], AgentTools.Connection())
            expect(said.hasPrefix("error: passed goes with criterion"), "with no criterion that is what is said: \(said)")

            // The before and after of each criterion, exported for a pull request (issue 196): made-up stills, as
            // `check` keeps them (JPEG before, PNG after), with where the checked node was.
            func tool(_ name: String, _ args: [String: Any], _ c: AgentTools.Connection) async -> String {
                await withCheckedContinuation { cont in
                    DispatchQueue.global().async {
                        do { cont.resume(returning: (try agentTools.call(name, args, connection: c).first?["text"] as? String) ?? "") }
                        catch { cont.resume(returning: "error: " + ((error as? AgentTools.Failure)?.message ?? "\(error)")) }
                    }
                }
            }
            func still(_ colour: NSColor, _ format: EvidenceImageFormat) -> String? {
                guard let ctx = CGContext(data: nil, width: 360, height: 720, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 360, height: 720))
                // The "Total" node at [36,288 .. 144,324] of the screen (y from the top), as the region below says.
                ctx.setFillColor(colour.cgColor); ctx.fill(CGRect(x: 36, y: 720 - 324, width: 108, height: 36))
                guard let cg = ctx.makeImage(), let e = EvidenceImageFormat.encode(cg, format: format) else { return nil }
                let file = dir.appendingPathComponent("still-\(UUID().uuidString).\(e.ext)")
                return (try? e.data.write(to: file)) == nil ? nil : file.path
            }
            let region = [0.1, 0.4, 0.3, 0.05]
            store.setSpec(claimsPath, title: "Total", text: "", criteria: ["The total has two decimals", "The badge is green", "The date shows", "The tax line shows"], link: nil)
            store.noteRepro(claimsPath, build: "b0", criteria: [0, 1], why: "the total had one decimal", picture: still(.systemRed, .jpeg), region: region)
            store.noteCheck(claimsPath, passed: true, summary: "PASS | CartActivity", build: "0123456789abcdef", criteria: [0], picture: still(.systemGreen, .png), region: region)
            store.noteCheck(claimsPath, passed: true, summary: "PASS | CartActivity", build: "0123456789abcdef", criteria: [1], said: "looked at it")
            store.noteCheck(claimsPath, passed: false, summary: "FAIL | CartActivity", build: "older", criteria: [3], why: "not on screen: \"Tax\"", picture: still(.systemOrange, .png))
            expect(standing(0)?.region == region && standing(0)?.repro?.region == region && standing(3)?.region == nil, "a check keeps where the texts it matched were, beside its still")
            // Only a folder of the worktree is written: one elsewhere is refused (the app writes no file an agent names).
            said = await tool("evidence", ["folder": dir.appendingPathComponent("elsewhere").path], named)
            expect(said.contains("is outside the worktree") && !fm.fileExists(atPath: dir.appendingPathComponent("elsewhere").path), "evidence refuses a folder outside the worktree: \(said)")
            let ignored = claims2.worktree.appendingPathComponent("greenroom-evidence", isDirectory: true)
            try? fm.createDirectory(at: ignored, withIntermediateDirectories: true)
            try? "*\n".write(to: ignored.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
            let out = ignored.appendingPathComponent("before-after", isDirectory: true)
            try? fm.createDirectory(at: out, withIntermediateDirectories: true)
            try? Data("stale".utf8).write(to: out.appendingPathComponent("criterion-3-after.png"))
            said = await tool("evidence", ["folder": out.path, "crop": true], named)
            let rows = said.split(separator: "\n").map(String.init)
            expect(rows.first == "wrote 4 pictures and before-after.md to greenroom-evidence/before-after (links in the table are relative to it):"
                   && rows.contains("| 1. The total has two decimals | ![Criterion 1 before](criterion-1-before.png) | ![Criterion 1 after](criterion-1-after.png) |")
                   && rows.contains("| 2. The badge is green | ![Criterion 2 before](criterion-2-before.png) | no picture |")
                   && rows.contains("| 3. The date shows (not checked) | not reproduced | not checked |")
                   && rows.contains("| 4. The tax line shows (**failed**) (after on an older build) | not reproduced | ![Criterion 4 after](criterion-4-after.png) |"),
                   "evidence answers a table of each criterion's before and after: \(rows)")
            expect(rows.contains("criterion 2: no after: its last check was your word, with no picture of its own") && rows.contains("criterion 3: not checked yet, so no after")
                   && rows.contains("criterion 4: its last check FAILED, so its after shows the failure") && rows.contains("criterion 4: its after was checked on an older build")
                   && rows.contains("criterion 3: no before: check it with phase repro on the base build to record one"),
                   "... and says what is missing, failed or of an older build: \(rows.filter { !$0.hasPrefix("|") })")
            let pictures = ["criterion-1-before.png", "criterion-1-after.png", "criterion-2-before.png", "criterion-4-after.png"].map { NSBitmapImageRep(data: (try? Data(contentsOf: out.appendingPathComponent($0))) ?? Data()) }
            expect(pictures.allSatisfy { $0 != nil } && !fm.fileExists(atPath: out.appendingPathComponent("criterion-3-after.png").path)
                   && (try? String(contentsOf: out.appendingPathComponent("before-after.md"), encoding: .utf8))?.contains("![Criterion 1 after](criterion-1-after.png)") == true,
                   "the pictures are PNG files beside the table's file, and one of an earlier export with nothing now is gone")
            let after = pictures[1], before = pictures[0], whole = pictures[3]
            // Cropped round the node, before and after alike; one with no region of its own stays whole.
            let middle = after?.colorAt(x: (after?.pixelsWide ?? 0) / 2, y: (after?.pixelsHigh ?? 0) / 2)
            expect(after?.pixelsWide == before?.pixelsWide && after?.pixelsHigh == before?.pixelsHigh && (after?.pixelsWide ?? 999) < 360 && (after?.pixelsHigh ?? 999) < 300
                   && whole?.pixelsWide == 360 && whole?.pixelsHigh == 720 && (middle?.greenComponent ?? 0) > 0.5 && (middle?.redComponent ?? 1) < 0.5,
                   "crop cuts before and after to the same part round the checked node: \(after?.pixelsWide ?? 0)x\(after?.pixelsHigh ?? 0), uncropped \(whole?.pixelsWide ?? 0)x\(whole?.pixelsHigh ?? 0)")
            said = await tool("evidence", ["criterion": "1"], named)
            let inTree = claims2.worktree.appendingPathComponent("greenroom-evidence/criterion-1-after.png").path
            expect(said.hasPrefix("wrote 2 pictures and before-after.md to greenroom-evidence") && fm.fileExists(atPath: inTree)
                   && NSBitmapImageRep(data: (try? Data(contentsOf: URL(fileURLWithPath: inTree))) ?? Data())?.pixelsHigh == 720 && !said.contains("| 2."),
                   "with no folder they go in the worktree, whole, and criterion picks which: \(said.split(separator: "\n").first ?? "")")
            expect((try? String(contentsOfFile: claims2.worktree.appendingPathComponent("greenroom-evidence/.gitignore").path, encoding: .utf8)) == "*\n"
                   && !fm.fileExists(atPath: claims2.worktree.appendingPathComponent("greenroom-evidence/criterion-4-after.png").path),
                   "... a folder that ignores itself, so the worktree is not dirty nor its build stale, holding only what the table shows")
            said = await tool("evidence", ["folder": "../elsewhere"], named)
            expect(said.hasPrefix("error: folder \"../elsewhere\" is outside the worktree"), "a relative folder out of the worktree is refused: \(said)")
            store.noteCheck(claimsPath, passed: true, summary: "PASS | CartActivity", build: "0123456789abcdef", criteria: [0], region: region)
            said = await tool("evidence", ["folder": out.path, "criterion": "1"], named)
            expect(standing(0)?.picture == nil && standing(0)?.region == nil && said.contains("| ![Criterion 1 before](criterion-1-before.png) | no picture |") && said.contains("criterion 1: no after: its last check kept no picture")
                   && !fm.fileExists(atPath: out.appendingPathComponent("criterion-1-after.png").path),
                   "a check on screen that kept no picture leaves none, so an earlier one is not shown as its after: \(said)")
            store.noteCheck(claimsPath, passed: true, summary: "PASS | CartActivity", build: "0123456789abcdef", criteria: [0], picture: still(.systemGreen, .png), region: region, proof: "properties")
            said = await tool("evidence", ["folder": out.path, "criterion": "1"], named)
            expect(said.contains("| ![Criterion 1 before](criterion-1-before.png) | ![Criterion 1 after](criterion-1-after.png) |"),
                   "a check of nodes' properties is one of the screen: its picture is the after (#205): \(said)")
            said = await tool("evidence", ["criterion": "9"], named)
            expect(said == "error: no criterion \"9\": the spec has 4 (call spec)", "a criterion the spec does not have is refused: \(said)")
            expect(!AgentTools.tools.contains { $0.name.contains("post") || $0.name.contains("comment") } && AgentTools.reviewTools.first { $0.name == "spec" }?.description.contains("file") == true,
                   "no tool of the agent interface posts to a pull request; spec says it reads a file")

            // MARK: CI, watched for a pushed session (A8)

            let run1 = CIWatch.Run(id: 4812, status: "in_progress", conclusion: "", workflow: "Build", url: nil, created: clock.addingTimeInterval(-200))
            let done = CIWatch.Run(id: 4811, status: "completed", conclusion: "success", workflow: "Lint", url: nil, created: clock.addingTimeInterval(-200))
            let bad = CIWatch.Run(id: 9, status: "completed", conclusion: "failure", workflow: "Build", url: nil, created: nil)
            expect(CIWatch.line(CIWatch.Entry(sha: "a", runs: [run1], first: clock), now: clock) == "CI run 4812 · 3 min"
                   && CIWatch.line(CIWatch.Entry(sha: "a", runs: [run1, done], first: clock), now: clock) == "CI · 1 of 2 runs done · 3 min"
                   && CIWatch.line(CIWatch.Entry(sha: "a", runs: [bad, done], first: clock), now: clock) == "CI run 9 failed"
                   && CIWatch.line(CIWatch.Entry(sha: "a", runs: [done], first: clock), now: clock) == nil, "a commit's runs in a line: going, several, failed, and nothing to say once passed")
            let listed = CIWatch.parse(#"[{"databaseId":1,"status":"completed","conclusion":"success","workflowName":"Build APK","headSha":"aaa","url":"u","createdAt":"2026-11-27T10:00:00Z"},{"databaseId":2,"status":"queued","conclusion":"","workflowName":"Lint","headSha":"aaa"},{"databaseId":3,"status":"completed","conclusion":"failure","workflowName":"Lint","headSha":"bbb"}]"#, sha: "aaa")
            expect(listed.map(\.id) == [1, 2] && listed[0].created != nil && CIWatch.counted(listed, workflow: "build-apk.yml").count == 2 && CIWatch.counted(listed, workflow: ".github/workflows/lint.yml").map(\.id) == [2],
                   "only the commit's own runs count, and the set workflow's when it has some")

            let watch = sessions.ciWatch
            CIWatch.now = { clock }
            func upstream(_ s: Session) -> Bool {
                guard let branch = s.branch else { return false }
                return git(["update-ref", "refs/remotes/origin/" + branch, "HEAD"], in: s.worktree)
                    && git(["config", "branch.\(branch).remote", "origin"], in: s.worktree) && git(["config", "branch.\(branch).merge", "refs/heads/" + branch], in: s.worktree)
            }
            func runs(_ sha: String, _ status: String, _ conclusion: String, id: Int) {
                let json = #"[{"databaseId":\#(id),"status":"\#(status)","conclusion":"\#(conclusion)","workflowName":"Build","headSha":"\#(sha)","url":"https://github.com/example/homesafe/actions/runs/\#(id)","createdAt":"2026-11-27T10:00:00Z"}]"#
                try? json.write(to: base.appendingPathComponent("runs-\(sha).json"), atomically: true, encoding: .utf8)
            }
            func listings() -> Int { asked().filter { $0.hasPrefix("run list") }.count }
            func tick() async { watch.tick(); _ = await wait("GitHub's answer") { !watch.busy }; await settle(0.2) }
            // A commit nobody pushed is not asked about.
            await tick()
            expect(listings() == 0 && watch.entry(for: tripPath)?.runs.isEmpty != false, "GitHub is not asked about a session whose commit is not pushed")
            // A new commit, pushed, with a run going.
            guard git(["commit", "-q", "--allow-empty", "-m", "nights"], in: trip.worktree), upstream(trip) else { expect(false, "could not commit and push in the worktree"); finish() }
            sessions.refresh(supersede: true)
            _ = await wait("the new commit") { row("trip-rename")?.head != trip.head && row("trip-rename")?.ahead == 0 }
            guard let trip2 = row("trip-rename") else { finish() }
            runs(trip2.head, "in_progress", "", id: 4812)
            await tick()
            expect(watch.entry(for: tripPath)?.active == true && listings() == 1, "a pushed commit's runs are asked of GitHub, unasked: \(watch.entry(for: tripPath)?.runs.map(\.status) ?? [])")
            let building = sessions.attention(of: trip2)
            expect(building.group == .working && building.line.hasPrefix("CI run 4812"), "while CI builds it the session is working, and says so: \(building.line)")
            expect(sessions.loop(for: trip2)[2].state == .going && sessions.loop(for: trip2)[2].detail.hasPrefix("CI run 4812"), "the loop's Build step shows the run: \(sessions.loop(for: trip2)[2].detail)")
            await tick()
            expect(listings() == 1, "GitHub is not asked again within half a minute")
            clock = clock.addingTimeInterval(31)
            await tick()
            expect(listings() == 2, "... and is after it")
            // It passes. A repository not known to build its APK on CI: nothing is fetched, and the agent is told.
            runs(trip2.head, "completed", "success", id: 4812)
            clock = clock.addingTimeInterval(31)
            await tick()
            expect(watch.entry(for: tripPath)?.passed == true && sessions.buildQueue.job(for: trip2) == nil, "runs that passed in a repository that builds nothing on CI fetch nothing")
            expect(wb.agentTools?.takeNotice(tripPath) == "CI passed for \(trip2.head.prefix(7)).", "the agent is told it passed")
            clock = clock.addingTimeInterval(120)
            await tick()
            expect(listings() == 3 && wb.agentTools?.takeNotice(tripPath) == nil, "a commit whose runs are over is not asked about again, and nothing is told twice")
            // A repository that builds on CI (an artifact is named for it): the APK is fetched, by the ci recipe, told to start nothing.
            let envFile = base.appendingPathComponent("recipe-env.txt"), fake = base.appendingPathComponent("ci.apk")
            try? Data("not an apk, for a check: \(UUID().uuidString)".utf8).write(to: fake)
            let recipe = base.appendingPathComponent("ci-recipe.sh")
            try? "#!/bin/sh\nenv | grep '^GREENROOM_' | sort > \"\(envFile.path)\"\ncp \"\(fake.path)\" \"$GREENROOM_OUT\"\n".write(to: recipe, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: recipe.path)
            if let i = sessions.workspaces.firstIndex(where: { $0.root.path == repo.path }) {
                sessions.workspaces[i].recipes["ci"] = Recipe(executable: recipe.path)
                sessions.workspaces[i].ci.artifact = "app-debug"
            }
            guard git(["commit", "-q", "--allow-empty", "-m", "more"], in: trip.worktree), upstream(trip) else { expect(false, "could not commit again"); finish() }
            sessions.refresh(supersede: true)
            _ = await wait("the newer commit") { row("trip-rename")?.head != trip2.head && row("trip-rename")?.ahead == 0 }
            guard let trip3 = row("trip-rename") else { finish() }
            // While CI builds the APK of the commit the session is at (#250): its card, its stage and its panel say
            // so in the same words, with the commit; the APK is told apart from the commit's other checks; nothing is
            // offered for review; and the commit before is a previous build.
            func workflow(_ name: String) { if let i = sessions.workspaces.firstIndex(where: { $0.root.path == repo.path }) { sessions.workspaces[i].ci.workflow = name } }
            workflow("Build")
            let began = ISO8601DateFormatter().string(from: clock.addingTimeInterval(-200))
            let two = #"[{"databaseId":4900,"status":"in_progress","conclusion":"","workflowName":"Build","headSha":"\#(trip3.head)","url":"https://github.com/example/homesafe/actions/runs/4900","createdAt":"\#(began)"},{"databaseId":4901,"status":"completed","conclusion":"success","workflowName":"Lint","headSha":"\#(trip3.head)","createdAt":"\#(began)"}]"#
            try? two.write(to: base.appendingPathComponent("runs-\(trip3.head).json"), atomically: true, encoding: .utf8)
            await tick()
            sessions.go(to: trip3)
            wb.reload()
            await settle()
            let onWay = state()
            expect(onWay?.kind == .building && onWay?.headline == "Building APK" && onWay?.elapsed == "3 min" && onWay?.sha == trip3.shortHead && onWay?.canAnswer == false
                   && onWay?.summary.hasPrefix("You can launch the simulator here") == true && onWay?.errorAction == "",
                   "while CI builds its commit's APK the panel says Building APK, for how long, and what to do: \(onWay?.headline ?? "-") | \(onWay?.elapsed ?? "-") | \(onWay?.summary ?? "-")")
            let buildStep = onWay?.progress.first { $0.name == "Build" }
            expect(buildStep?.state == .going && buildStep?.reason.hasPrefix("CI run 4900") == true
                   && buildStep?.parts.map { "\($0.name): \($0.value)" } == ["Debug APK: Building on CI", "Other CI checks: 1 of 1 passed"]
                   && onWay?.progress.map(\.name) == LoopStep.names && onWay?.progress.first { $0.name == "Run" }?.reason == "Waiting for the APK",
                   "its steps are a list with a reason each, the APK apart from the other CI checks: \(buildStep?.parts.map { "\($0.name): \($0.value)" } ?? []), \(onWay?.progress.map(\.reason) ?? [])")
            expect(sessions.attentionLine(for: trip3, sessions.attention(of: trip3)) == "Building APK · \(trip3.shortHead) · 3 min" && sessions.attention(of: trip3).group == .working,
                   "its card says the same, with the commit: \(sessions.attentionLine(for: trip3, sessions.attention(of: trip3)))")
            expect(wb.sessionStageShown && wb.sessionStageWords.state == "Building APK" && wb.sessionStageWords.sha == trip3.shortHead && wb.sessionStageWords.line == "Building on CI · 3 min"
                   && wb.sessionStageWords.action.isEmpty && wb.sessionStageTexts.first == trip3.title,
                   "and so does the stage, in place of a blank one: \(wb.sessionStageWords.state) · \(wb.sessionStageWords.sha)")
            expect(onWay?.previous == [SessionPanelState.Previous(sha: trip2.shortHead, reason: "CI passed on it before \(trip3.shortHead) was pushed.")] && onWay?.previous.first?.label == "Superseded",
                   "the commit before is listed as a previous build, superseded: \(onWay?.previous.map(\.reason) ?? [])")
            await settle()
            expect(onWay?.progress.last?.state == LoopStep.State.none && onWay?.passedCriteria == 0
                   && onWay?.criteria.allSatisfy(\.historical) == true, "the previous approval and checks stay off the new commit")
            capture(dir.appendingPathComponent("review-building.png"))
            clock = clock.addingTimeInterval(31)
            runs(trip3.head, "completed", "success", id: 4900)
            await tick()
            _ = await wait("CI's build", 60) { row("trip-rename").flatMap { sessions.currentBuild(of: $0) }.map { $0.source == .ci && $0.sha == trip3.head } ?? false }
            let fetched = row("trip-rename").flatMap { sessions.currentBuild(of: $0) }
            expect(fetched?.source == .ci && fetched?.sha == trip3.head, "when the runs pass, the APK is fetched and becomes the session's build: \(fetched.map { "\($0.source.rawValue) \($0.sha?.prefix(7) ?? "-")" } ?? "none")")
            let env = (try? String(contentsOf: envFile, encoding: .utf8)) ?? ""
            expect(env.contains("GREENROOM_CI_DISPATCH=0") && env.contains("GREENROOM_SHA=\(trip3.head)") && !asked().contains { $0.hasPrefix("workflow") },
                   "the recipe is told to start no workflow, and none was started")
            await tick()
            expect(wb.agentTools?.takeNotice(tripPath) == "CI built \(trip3.head.prefix(7)): Greenroom fetched its APK (build \(fetched?.key ?? "-")), and no simulator of the session runs it (launch starts the session's).", "the agent is told its build is there, and that nothing runs it")
            wb.reload()
            await settle()
            let there = state()?.progress.first { $0.name == "Build" }
            expect(state()?.kind != .building && state()?.headline == "Build complete" && there?.state == .done && there?.parts.isEmpty == true && state()?.canAnswer == true
                   && wb.sessionStageWords.state == "APK ready" && wb.sessionStageWords.action == "Launch Simulator" && wb.sessionStageWords.launchAPK == fetched?.apk,
                   "once its APK is there the panel and the stage stop saying it builds, and there is something to answer: \(state()?.headline ?? "-"), Build \(there?.state.rawValue ?? "-") \(there?.reason ?? "-"), stage \"\(wb.sessionStageWords.state)\"")
            capture(dir.appendingPathComponent("review-launch.png"))
            // A run a newer push cancelled (issue 248): the ci recipe of commit A still waits for CI when B is pushed,
            // and its failure arrives after the session has moved on to B, before another build is queued.
            let release = base.appendingPathComponent("ci-release")
            func ciRecipe(_ body: String) {
                try? "#!/bin/sh\n\(body)\n".write(to: recipe, atomically: true, encoding: .utf8)
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: recipe.path)
            }
            ciRecipe("while [ ! -f \"\(release.path)\" ]; do sleep 0.2; done\nshort=$(printf %.7s \"$GREENROOM_SHA\")\necho \"error: CI run 5000 of $short was cancelled, by a newer push or by hand: https://github.com/example/homesafe/actions/runs/5000\" >&2\nexit 1")
            guard git(["commit", "-q", "--allow-empty", "-m", "dates"], in: trip.worktree), upstream(trip) else { expect(false, "could not commit A"); finish() }
            sessions.refresh(supersede: true)
            _ = await wait("commit A") { row("trip-rename")?.head != trip3.head }
            guard let tripA = row("trip-rename"), let tripWS = sessions.workspace(of: tripA),
                  let jobA = sessions.buildQueue.start(tripA, workspace: tripWS, recipeName: "ci", store: sessions.store, environment: ["GREENROOM_CI_DISPATCH": "0"]) else { expect(false, "could not build commit A"); finish() }
            _ = await wait("A's recipe") { jobA.state == .running && jobA.run != nil }
            guard git(["commit", "-q", "--allow-empty", "-m", "dates again"], in: trip.worktree), upstream(trip) else { expect(false, "could not commit B"); finish() }
            sessions.refresh(supersede: true)
            _ = await wait("commit B") { row("trip-rename")?.head != tripA.head }
            guard let tripB = row("trip-rename") else { finish() }
            runs(tripB.head, "in_progress", "", id: 5001)
            clock = clock.addingTimeInterval(31)
            await tick()
            try? Data().write(to: release)
            _ = await wait("A's cancellation") { jobA.failure != nil }
            let bStep = sessions.loop(for: tripB)[2], bRow = sessions.buildAccessories(for: tripB)
            expect(jobA.sha == tripA.head && sessions.buildQueue.job(for: tripB) === jobA && jobA.failure?.contains("was cancelled") == true,
                   "the cancelled run of A ends A's job, the session's newest, with why: \(jobA.failure ?? "-")")
            expect(bStep.state == .going && bStep.detail.hasPrefix("CI run 5001") && bRow.color == nil && !(bRow.detail ?? "").hasPrefix("build failed") && sessions.attention(of: tripB).group == .working,
                   "the session on B shows B's CI going, not A's failure: \(bStep.state) \(bStep.detail), row \(bRow.detail ?? "-")")
            expect(jobA.ticket?.failure?.contains("of \(tripA.head.prefix(7)) was cancelled") == true && jobA.failure(at: tripA.head) != nil,
                   "Jobs keeps A's build with its commit and the cancellation: \(jobA.ticket?.failure ?? "-")")
            choose(tripB)
            await settle(0.8)
            capture(dir.appendingPathComponent("review-superseded-ci.png"))
            // A genuine failure of B still turns it red: its CI run, and a build of B that fails.
            runs(tripB.head, "completed", "failure", id: 5001)
            clock = clock.addingTimeInterval(31)
            await tick()
            _ = wb.agentTools?.takeNotice(tripPath)
            expect(sessions.loop(for: tripB)[2].state == .failed && sessions.loop(for: tripB)[2].detail == "CI run 5001 failed", "B's own failed run marks Build as failed: \(sessions.loop(for: tripB)[2].detail)")
            ciRecipe("echo 'error: boom' >&2\nexit 1")
            guard let jobB = sessions.buildQueue.start(tripB, workspace: tripWS, recipeName: "ci", store: sessions.store, environment: ["GREENROOM_CI_DISPATCH": "0"]) else { expect(false, "could not build commit B"); finish() }
            _ = await wait("B's build") { jobB.failure != nil }
            expect(sessions.loop(for: tripB)[2].state == .failed && sessions.buildAccessories(for: tripB).detail == "build failed: error: boom" && jobB.ticket?.failure == "error: boom (\(tripB.head.prefix(7)))",
                   "a build of B that fails is red in the loop and the row, and Jobs says its commit: \(sessions.buildAccessories(for: tripB).detail ?? "-"), \(jobB.ticket?.failure ?? "-")")
            // A run that fails: said once, with where to read it.
            guard upstream(total) else { expect(false, "could not push the other worktree"); finish() }
            guard git(["commit", "-q", "--allow-empty", "-m", "round"], in: total.worktree), upstream(total) else { expect(false, "could not commit in the other worktree"); finish() }
            sessions.refresh(supersede: true)
            _ = await wait("total's commit") { row("total-rounding")?.head != total.head && row("total-rounding")?.ahead == 0 }
            guard let total2 = row("total-rounding") else { finish() }
            runs(total2.head, "completed", "failure", id: 77)
            await tick()
            let failedLine = "CI failed for \(total2.head.prefix(7)): run 77 (Build) ended in failure. https://github.com/example/homesafe/actions/runs/77"
            expect(wb.agentTools?.takeNotice(totalPath) == failedLine, "a failed run is told to the agent, with where to read it")
            expect(sessions.loop(for: total2)[2].state == .failed && sessions.loop(for: total2)[2].detail == "CI run 77 failed" && watch.said(for: totalPath)?.hasPrefix("ci: run 77 (Build) failed") == true,
                   "and the loop's Build step says it failed: \(sessions.loop(for: total2)[2].detail)")
            await tick()
            expect(wb.agentTools?.takeNotice(totalPath) == nil, "... once")
            // A failed build of the commit it is at (#250): said in red by the card, the stage and the panel, with the
            // reason and a way to the run.
            sessions.go(to: total2)
            wb.reload()
            await settle()
            let failing = state()
            expect(failing?.kind == .failed && failing?.headline == "Build failed" && failing?.summary == "CI run 77 (Build) ended in failure."
                   && failing?.errorAction == "Open CI Run" && failing?.canAnswer == false && failing?.elapsed == "" && failing?.progress.first { $0.name == "Build" }?.reason == "Debug APK failed",
                   "CI failing on its commit: the panel says Build failed, why, and offers the run: \(failing?.headline ?? "-") | \(failing?.summary ?? "-") | \(failing?.errorAction ?? "-")")
            expect(sessions.attentionLine(for: total2, sessions.attention(of: total2)) == "Build failed · \(total2.shortHead)" && wb.sessionStageWords.state == "Build failed"
                   && wb.sessionStageWords.action == "Open CI Run" && wb.sessionStageWords.sha == total2.shortHead && wb.sessionStageWords.line.contains("successful build"),
                   "its card and its stage say the same: \(sessions.attentionLine(for: total2, sessions.attention(of: total2))) | \(wb.sessionStageWords.state)")
            await settle()
            capture(dir.appendingPathComponent("review-failed.png"))
            // A build that fails here, by a recipe that says what a compiler says.
            func standIn(_ name: String, _ body: String) {
                let file = base.appendingPathComponent(name + "-recipe.sh")
                try? ("#!/bin/sh\n" + body + "\n").write(to: file, atomically: true, encoding: .utf8)
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
                if let i = sessions.workspaces.firstIndex(where: { $0.root.path == repo.path }) { sessions.workspaces[i].recipes[name] = Recipe(executable: file.path) }
            }
            func start(_ s: Session, _ name: String) -> BuildJob? {
                sessions.workspace(of: s).flatMap { sessions.buildQueue.start(s, workspace: $0, recipeName: name, store: sessions.store) }
            }
            // What the session had before: a build made an hour ago (the check's own clock runs ahead of the Mac's, and
            // a build dated by it would be newer than any job).
            sessions.adopt(Build(key: "key-earlier", apk: base.appendingPathComponent("none.apk"), source: .local, sha: total.head, ref: total.branch, dirty: false, date: Date().addingTimeInterval(-3600)), forWorktree: totalPath)
            standIn("broken", "echo \"> Task :app:compileDebugKotlin FAILED\"\necho \"e: file://$GREENROOM_WORKTREE/app/src/main/kotlin/CalendarView.kt:42:9 Unresolved reference: savedView\"\nexit 1")
            let broken = start(total2, "broken")
            _ = await wait("the build to fail", 30) { broken?.failure != nil }
            // No reload is asked for here: the rows follow the job by themselves, and the panel and the stage with them.
            _ = await wait("the panel to say so") { state()?.errorAction == "Show Build Log" }
            let here = state()
            expect(broken?.sha == total2.head && here?.headline == "Build failed" && here?.errorAction == "Show Build Log"
                   && here?.summary == "Task :app:compileDebugKotlin FAILED."
                   && here?.errorDetails == ["e: app/src/main/kotlin/CalendarView.kt:42:9 Unresolved reference: savedView"] && sessions.loop(for: total2)[2] == LoopStep(name: "Build", state: .failed, detail: "broken failed"),
                   "a build of its commit that failed here: the compiler's own line in the panel, and the log to open: \(here?.errorDetails ?? []) | \(here?.summary ?? "-")")
            expect(wb.sessionStageWords.action == "Show Build Log" && wb.sessionStageWords.launchAPK == nil && wb.sessionStageWords.line.contains("successful build"),
                   "the stage follows the rows, so it says what the panel says: \(wb.sessionStageWords.line) | \(wb.sessionStageWords.action)")
            await settle()
            capture(dir.appendingPathComponent("review-failed-here.png"))
            review.model.draft = "Check the trip dates"
            review.model.askingChanges = true
            store.askReview(totalPath, summary: "An earlier request")
            wb.reloadReview()
            expect(state()?.kind == .failed && state()?.canAnswer == false && sessions.attention(of: total2).group != .ready,
                   "an outstanding review request cannot hide a failed APK")
            expect(!review.model.askingChanges && review.model.draft == "Check the trip dates",
                   "a draft outliving the build stays available as a comment without a review action")
            review.model.draft = ""
            sessions.markReviewed(total2)
            let original = wb.window.contentView!.bounds.size
            wb.window.setContentSize(NSSize(width: 1040, height: 660))
            await settle()
            capture(dir.appendingPathComponent("review-failed-narrow.png"))
            wb.window.setContentSize(original)
            await settle()

            // The session moves on to another commit: what failed is the commit before's, and says nothing of this one.
            guard git(["commit", "-q", "--allow-empty", "-m", "fix"], in: total.worktree) else { expect(false, "could not commit the fix"); finish() }
            sessions.refresh(supersede: true)
            _ = await wait("the fix's commit") { row("total-rounding")?.head != total2.head }
            guard let total3 = row("total-rounding") else { finish() }
            wb.reload()
            await settle()
            let moved = state()
            expect(sessions.headStatus(for: total3).phase != .failed && sessions.loop(for: total3)[2].state != .failed && moved?.kind != .failed && moved?.errorAction == "" && moved?.errorDetails.isEmpty == true
                   && sessions.attentionLine(for: total3, sessions.attention(of: total3)).hasPrefix("Build failed") == false && wb.sessionStageWords.state.isEmpty,
                   "a build that failed for the commit before is not this commit's state, on the card, the stage or the panel: \(moved?.headline ?? "-")")
            expect(moved?.previous.map(\.sha) == [total2.shortHead] && moved?.previous.first?.label == "Superseded"
                   && moved?.previous.first?.reason.hasPrefix("Its broken build failed before \(total3.shortHead) replaced it:") == true,
                   "it is a previous build, superseded: \(moved?.previous.map(\.reason) ?? [])")
            // A result that comes late: a build still running for one commit when the session goes on to the next,
            // whose APK CI is building. Its failing afterwards changes nothing that is said of the newer commit.
            standIn("late", "sleep 4\necho 'error: the build ended late' >&2\nexit 1")
            let slow = start(total3, "late")
            // Its recipe is started: it builds the commit the worktree was at then, whatever is committed after.
            _ = await wait("the slow build to run") { slow?.state == .running && slow?.run != nil }
            guard git(["commit", "-q", "--allow-empty", "-m", "again"], in: total.worktree) else { expect(false, "could not commit again"); finish() }
            sessions.refresh(supersede: true)
            _ = await wait("the newest commit") { row("total-rounding")?.head != total3.head }
            guard let total4 = row("total-rounding") else { finish() }
            watch.apply(total4, .runs([CIWatch.Run(id: 5001, status: "in_progress", conclusion: "", workflow: "Build", url: nil, created: clock)]))
            _ = await wait("the slow build to fail", 30) { slow?.failure != nil }
            wb.reload()
            await settle()
            let late = state()
            expect(slow?.sha == total3.head && late?.kind == .building && late?.headline == "Building APK" && sessions.loop(for: total4)[2].state == .going
                   && sessions.attentionLine(for: total4, sessions.attention(of: total4)).hasPrefix("Building APK · \(total4.shortHead)") && wb.sessionStageWords.state == "Building APK",
                   "a late failure of the commit before leaves the newest commit's state as it is: \(late?.headline ?? "-"), \(sessions.loop(for: total4)[2].state.rawValue)")
            expect(late?.previous.first?.sha == total3.shortHead && late?.previous.first?.reason.hasPrefix("Its late build failed before \(total4.shortHead) replaced it:") == true,
                   "... and is listed under previous builds: \(late?.previous.map { "\($0.sha) \($0.reason)" } ?? [])")
            await settle()
            capture(dir.appendingPathComponent("review-superseded.png"))
            // A late click cannot approve a pending APK. An answer from before the rebuild stays visible.
            let oldAnswer = store.work(totalPath).review
            review.approve()
            expect(store.work(totalPath).review == oldAnswer, "an approval click during a build leaves the answer untouched")
            store.answerReview(totalPath, .approved, head: total4.head)
            wb.reloadReview()
            expect(state()?.headline == "Building APK" && state()?.answerNote.hasPrefix("You approved it") == true && state()?.canAnswer == false,
                   "a rebuild keeps the prior approval under its status: \(state()?.headline ?? "-") | \(state()?.answerNote ?? "-")")
            // With nothing known of CI's runs any more, the late failure is still the commit before's.
            watch.reset()
            wb.reloadReview()
            expect(state()?.kind != .failed && state()?.previous.first?.sha == total3.shortHead, "with CI's runs forgotten, the late failure is still only a previous build: \(state()?.headline ?? "-")")
            // The person's switch.
            CIWatch.enabled = false
            await tick()
            expect(watch.entry(for: tripPath) == nil && watch.entry(for: totalPath) == nil, "with the switch off nothing is watched")
            CIWatch.enabled = true
            CIWatch.now = { Date() }

            // A build that runs out of time gives its job's id, and jobs with action wait answers how that job ended,
            // also when it ended between the two calls, without running the recipe again (#245: a second build call
            // after the first had failed started the recipe once more). A stand-in recipe counts its runs and waits
            // for a file that says how to end.
            let slowRuns = base.appendingPathComponent("slow-runs.txt"), slowGo = base.appendingPathComponent("slow-go")
            let slowRecipe = base.appendingPathComponent("slow-recipe.sh")
            try? """
                #!/bin/sh
                echo run >> "\(slowRuns.path)"
                while [ ! -e "\(slowGo.path)" ]; do sleep 0.2; done
                if [ "$(cat "\(slowGo.path)")" = fail ]; then echo "error: made-up failure for the check"; exit 3; fi
                cp "\(fake.path)" "$GREENROOM_OUT"

                """.write(to: slowRecipe, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowRecipe.path)
            if let i = sessions.workspaces.firstIndex(where: { $0.root.path == repo.path }) { sessions.workspaces[i].recipes["slow"] = Recipe(executable: slowRecipe.path) }
            func slowRunCount() -> Int { ((try? String(contentsOf: slowRuns, encoding: .utf8)) ?? "").split(separator: "\n").count }
            for outcome in ["built", "fail"] {
                guard let s = row("total-rounding") else { expect(false, "the session to build"); finish() }
                try? fm.removeItem(at: slowRuns); try? fm.removeItem(at: slowGo)
                said = await tool("build", ["recipe": "slow", "timeout_s": 10], as: author, in: s)
                let id = said.range(of: "as job [0-9a-f]{8}\\.", options: .regularExpression).map { String(said[$0].dropFirst(7).dropLast()) } ?? ""
                expect(said.hasPrefix("error: still building after 10 s: the slow build goes on in Greenroom as job ") && !id.isEmpty
                       && said.contains("call jobs with action wait and job \(id)"), "a build out of time says its job's id and how to wait for it: \(said)")
                if outcome == "built" {
                    said = await tool("jobs", ["action": "wait", "job": id, "timeout_s": 1], as: author, in: s)
                    expect(said.hasPrefix("error: job \(id) is not over after 1 s: \(id) build running"), "a wait that runs out of time says the job goes on: \(said)")
                }
                try? outcome.write(to: slowGo, atomically: true, encoding: .utf8)
                _ = await wait("the slow build to end", 30) { sessions.buildQueue.job(for: s)?.isActive == false }
                said = await tool("jobs", ["action": "wait", "job": id, "timeout_s": 5], as: author, in: s)
                if outcome == "built" {
                    expect(said.hasPrefix("built ") && said.contains("with the slow recipe"), "waiting for a build that ended meanwhile answers its build at once: \(said)")
                } else {
                    expect(said.hasPrefix("error: build failed (slow recipe): ") && said.contains("made-up failure for the check"),
                           "... and a failed one its reason and the log's error lines: \(said)")
                }
                expect(slowRunCount() == 1 && sessions.buildQueue.job(for: s)?.isActive == false, "the recipe ran once, and nothing was started again (\(outcome)): \(slowRunCount()) run(s)")
            }
            said = await tool("jobs", ["action": "wait", "job": "ffffffff"], as: author, in: row("total-rounding") ?? total2)
            expect(said.hasPrefix("error: no job ffffffff in Greenroom: it was never queued, or it ended long enough ago to be dropped"), "a job that is not there is said to be missing or expired: \(said)")
            expect(AgentTools.waits("jobs", ["action": "wait"]) && !AgentTools.waits("jobs", [:]) && AgentTools.readsOnly("jobs", ["action": "wait"]),
                   "jobs wait runs beside the other tools, and only reads")

            Merger.answerForCheck = nil
            LoginEnvironment.override = nil
            WorkStore.now = { Date() }
            HookSessions.now = { Date() }
            hooks.reset()
            try? fm.removeItem(at: base)
            finish()
        }
    }
}
