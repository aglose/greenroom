import AppKit

/// `GREENROOM_STATE=EMPTY_DIR Greenroom --background --agent-check --attention-check DIR`: the sidebar by what
/// sessions need (docs/AGENT-FIRST-SPEC.md, "Sessions, by what they need"; step A5). A temporary git repository
/// with a worktree for each case is added, and each is brought to its state the way it happens for real: a
/// harness's hooks heard (a turn running, a permission asked for, a turn's end), a `check` noted, a build filed.
/// It asserts where each session is filed and in what order, the counts in the top bar, the Dock badge, the
/// notification for a session that became ready or came to need the person (handed to the check, never posted), the
/// ⌘' order, the six marks of the loop, the grouping by repository given back, and first run's last screen. Also
/// the one status of a session's commit (HeadStatus.swift, #250): its rule by itself (building, failed, a build or
/// a CI run of the commit before, the headline and the panel's steps made from it), and on two cards, with CI's
/// answers handed to the watch (no `gh` is run). A
/// picture of each is written to DIR (set.png, attention.png, cards.png, repositories.png, status-unknown.png: a
/// worktree whose `git status` fails, issue 244). No engine is started, nothing is
/// built, and the person's settings are neither read nor changed. One `[greenroom] attention: ok|FAIL ...` line per
/// step, then `attention check: PASS|FAIL`; exits 0 or 1.
enum AttentionCheck {
    static func run(workbench wb: Workbench, dir: URL, capture: @escaping (URL) -> Void) {
        Task { @MainActor in
            let fm = FileManager.default
            var failures = 0
            func expect(_ ok: Bool, _ what: String) { if !ok { failures += 1 }; print("[greenroom] attention: \(ok ? "ok  " : "FAIL") \(what)"); fflush(stdout) }
            func settle(_ seconds: Double = 0.7) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            @MainActor func wait(_ what: String, _ seconds: Double = 20, _ cond: @MainActor () -> Bool) async -> Bool {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { if cond() { return true }; try? await Task.sleep(nanoseconds: 100_000_000) }
                print("[greenroom] attention: timed out waiting for \(what)")
                return false
            }
            func finish() -> Never {
                print("attention check: " + (failures == 0 ? "PASS" : "FAIL"))
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

            /// The sidebar's context menu, opened by a right-click as the person opens it: a session's row offers its
            /// actions and its walks, a repository's only its removal, and a Recent row, a group's header and the space
            /// under the rows open no menu (they offered actions that did nothing, and walks of no session, greyed out).
            /// What opens is photographed over the window.
            @MainActor func rightClick(_ kind: String, _ row: Int?) async {
                guard kind == "below the rows" || row != nil else { expect(false, "the sidebar has a \(kind) row to right-click"); return }
                let expected: [String] = ["session": ["Close Simulator", "Open the Agent's App", "Remove from Sidebar", "Remove Repository from Sessions", "Walk Again"],
                                          "repository": ["Remove Repository from Sessions"]][kind] ?? []
                let file = dir.appendingPathComponent("menu-\(kind.replacingOccurrences(of: " ", with: "-")).png")
                guard let titles = wb.photographSidebarMenu(at: row, to: file) else {
                    print("[greenroom] attention: ok   right-click on \(kind): not tried, the rows fill the sidebar on this screen"); fflush(stdout)
                    return
                }
                await settle(0.4)
                let known = ["Close Simulator", "Open the Agent's App", "Remove from Sidebar", "Remove Repository from Sessions", "Walk Again"]
                // A session's agent's app is named when the session knows it ("Open in Claude Code").
                let got = titles.map { $0.hasPrefix("Open in ") ? "Open the Agent's App" : $0 }.filter(known.contains)
                expect(got == expected && (expected.isEmpty ? titles.allSatisfy { $0 == "—" } : true),
                       "right-click on \(kind): \(expected.isEmpty ? "no menu" : "the menu offers " + expected.joined(separator: ", ")) (\(titles.joined(separator: " | ")))")
                let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
                if !expected.isEmpty, !locked { expect(fm.fileExists(atPath: file.path), "... photographed over the window (\(file.lastPathComponent))") }
            }

            // MARK: The rule, by itself

            typealias F = AttentionFacts
            func judge(_ f: F) -> AttentionState { AttentionState.judge(f) }
            expect(judge(F()).group == .quiet, "nothing known: quiet")
            expect(judge(F(working: "Codex")) == AttentionState(group: .working, line: "Codex is working", tone: .go), "a turn running: working, and whose")
            expect(judge(F(building: "Building with local")).group == .working && judge(F(calls: true)).line == "An agent is driving", "a build going, or calls arriving: working")
            expect(judge(F(waiting: "Claude Code", working: "Claude Code")) == AttentionState(group: .needs, line: "Claude Code is waiting for you", tone: .warn), "a harness waiting on a permission: needs you, before working")
            expect(judge(F(signIn: true)).line == "Needs a sign-in" && judge(F(asked: "remote")).line == "A remote build needs your yes" && judge(F(paused: true)).line == "Agents are paused",
                   "a sign-in, a remote build's yes, a pause: needs you, each in its words")
            expect(judge(F(script: "sign-in.sh", working: "Codex")) == AttentionState(group: .needs, line: "sign-in.sh needs your approval", tone: .warn), "a proposed script: needs you, though its turn still runs")
            expect(judge(F(turnEnded: true, buildCurrent: true, passed: 5)) == AttentionState(group: .ready, line: "5 of 5 checks passed", tone: .ok), "a turn ended on a current build with checks: ready")
            expect(judge(F(turnEnded: true, buildCurrent: true, passed: 3, failed: 1)) == AttentionState(group: .ready, line: "3 of 4 passed · 1 failed", tone: .bad), "... a failed check is said, and it is still ready")
            expect(judge(F(turnEnded: true, buildCurrent: true)).group == .quiet, "a turn ended with no check: quiet (the owner's decision 5)")
            expect(judge(F(turnEnded: true, buildCurrent: false, passed: 2)).group == .quiet, "... or on a build that is not current: quiet")
            expect(judge(F(turnEnded: false, buildCurrent: true, passed: 2)).group == .quiet, "checks alone, with no turn's end heard: quiet")
            expect(judge(F(working: "Codex", turnEnded: true, buildCurrent: true, passed: 2)).group == .working, "a new turn takes a ready session back to working")
            expect(judge(F(review: "done", working: "Codex")).group == .ready, "a session that asked for a review is ready though its turn still runs")
            let counts: [Attention: Int] = [.ready: 1, .needs: 2, .working: 3, .quiet: 4]
            expect(Attention.summary(counts) == "1 ready · 2 need you · 3 working" && Attention.summary([.needs: 1]) == "1 needs you" && Attention.summary([.quiet: 3]) == nil,
                   "the top bar's words: \(Attention.summary(counts) ?? "-")")
            expect(Attention.badge(counts) == "3" && Attention.badge([.working: 2]) == nil, "the Dock badge counts ready and needing sessions, and nothing else")
            let said = Notifier.words("Rename a trip", AttentionState(group: .ready, line: "5 of 5 checks passed", tone: .ok), repository: "homesafe")
            expect(said.title == "Ready for review: Rename a trip" && said.body == "5 of 5 checks passed · homesafe", "a notification's words: \(said.title) | \(said.body)")
            expect(SessionsController.short(20) == "just now" && SessionsController.short(250) == "4 min" && SessionsController.short(7300) == "2 h" && SessionsController.short(200_000) == "2 d", "how long, in a card's few letters")
            expect(SessionsController.mark(name: "Claude Code") == "CC" && SessionsController.mark(name: "Codex") == "CX" && SessionsController.mark(name: "Cursor") == "CU" && SessionsController.mark(name: "opencode") == "OP",
                   "a harness's two letters")
            var t3 = AgentSession(folder: URL(fileURLWithPath: "/x"))
            t3.source = .t3
            t3.provider = "codex"
            expect(SessionsController.mark(for: t3)?.letters == "CX" && SessionsController.mark(for: t3)?.name == "Codex in T3 Code" && SessionsController.mark(for: nil) == nil, "a T3 Code thread is marked by the harness it runs")

            // MARK: A commit's one status, by itself (#250)

            typealias H = HeadStatus
            let shaA = "a71e604" + String(repeating: "a", count: 33), shaB = "c52db7e" + String(repeating: "b", count: 33)
            let t0 = Date(timeIntervalSince1970: 1_800_000_000)
            func run(_ id: Int, _ status: String, _ conclusion: String = "", workflow: String = "Build", url: String? = nil) -> CIWatch.Run {
                CIWatch.Run(id: id, status: status, conclusion: conclusion, workflow: workflow, url: url, created: t0.addingTimeInterval(-200))
            }
            func ci(_ sha: String, _ runs: [CIWatch.Run], others: [CIWatch.Run] = []) -> CIWatch.Entry { CIWatch.Entry(sha: sha, runs: runs, others: others, first: t0) }
            func built(_ sha: String) -> Build { Build(key: "k", apk: URL(fileURLWithPath: "/x/app.apk"), source: .local, sha: sha, ref: nil, dirty: false, date: t0) }
            /// The status of a session at commit B, from what is known of it.
            func status(job: H.Job? = nil, ci: CIWatch.Entry? = nil, build: Build? = nil, current: Bool = false, fromCI: Bool = true, asked: Bool = false, sources: Date? = nil) -> H {
                var f = H.Facts(head: shaB)
                f.job = job; f.ci = ci; f.build = build; f.buildCurrent = current; f.apkFromCI = fromCI; f.askedRemote = asked; f.now = t0
                f.built = build?.date; f.sources = sources
                return H.judge(f)
            }
            let going = ci(shaB, [run(4812, "in_progress")])
            let broke = H.Job(state: .failed("Execution failed for task ':app:compileDebugKotlin'\nCompilation error"), head: shaB, recipe: "local", since: t0.addingTimeInterval(60), ended: t0.addingTimeInterval(90))
            expect(status() == H(sha: "c52db7e") && status().step.state == LoopStep.State.none, "nothing known of a commit: no status, and no Build mark")
            let compiling = status(job: H.Job(state: .running, head: shaB, recipe: "local", progress: "40%"))
            expect(compiling.phase == .building && compiling.title == "Building APK" && compiling.working == "Building with local" && compiling.apk == "Compiling · 40%"
                   && compiling.step == LoopStep(name: "Build", state: .going, detail: "local") && compiling.withoutAPK,
                   "a recipe running: Building APK, in the sidebar's words and the Build step's: \(compiling.title) | \(compiling.apk)")
            let queued = status(job: H.Job(state: .queued, head: shaB, recipe: "local", waiting: "waiting for Build main"))
            expect(queued.phase == .queued && queued.title == "Waiting to build" && queued.working == "Waiting to build with local" && queued.apk == "Queued: waiting for Build main",
                   "a build that waits its turn says why: \(queued.apk)")
            expect(status(job: H.Job(state: .running, head: shaB, recipe: "ci", source: .ci)).apk == "Fetching from CI", "the ci recipe compiles nothing: it fetches")
            // The case the issue is about: the build of the commit before ended red while CI compiles this one.
            let old = H.Job(state: .failed("cancelled by GitHub"), head: shaA, recipe: "ci", source: .ci)
            let replaced = status(job: old, ci: going)
            expect(replaced.phase == .building && replaced.title == "Building APK" && replaced.detail == "CI run 4812 · 3 min" && replaced.step.state == .going
                   && judge(F(building: replaced.working)) == AttentionState(group: .working, line: "CI run 4812 · 3 min", tone: .go),
                   "a job that failed for the commit before, while CI builds this one: building, in the group, the Build mark and the headline alike (\(replaced.title), \(replaced.step.state.rawValue))")
            expect(old.superseded(by: shaB) && !broke.superseded(by: shaB) && !H.Job(state: .failed("x"), head: "", recipe: "local").superseded(by: shaB)
                   && !H.Job(state: .running, head: shaA, recipe: "local").superseded(by: shaB),
                   "a job is of another commit when it ended at one; one that names no commit, or still runs, is this commit's")
            expect(status(job: old).phase == H.Phase.none && status(job: H.Job(state: .cancelled, head: shaA, recipe: "ci")).phase == H.Phase.none
                   && status(job: old, build: built(shaB), current: true).phase == .built,
                   "a late result of the commit before, with nothing else known: never this commit's failure")
            expect(status(ci: ci(shaA, [run(9, "completed", "failure")])).phase == H.Phase.none, "nor are CI's runs of the commit before, which the watch holds until GitHub answers for this one")
            // A build of a worktree with changes in it built no commit: whether it still stands is told by the sources.
            let dirty = H.Job(state: .failed("Compilation error"), head: shaA, recipe: "local", dirty: true, since: t0.addingTimeInterval(-100), ended: t0.addingTimeInterval(-50))
            expect(!dirty.superseded(by: shaB, sources: t0.addingTimeInterval(-80)) && status(job: dirty, sources: t0.addingTimeInterval(-80)).phase == .failed,
                   "changes committed while they were being built: the build's failure is still the session's, though its commit is another")
            expect(dirty.superseded(by: shaB, sources: t0) && dirty.superseded(by: shaA, sources: t0) && status(job: dirty, sources: t0).phase == H.Phase.none && !dirty.superseded(by: shaB),
                   "... and no longer once the sources changed after it ended")
            // A failure that is this commit's own still says so.
            let failed = status(job: broke)
            expect(failed.phase == .failed && failed.title == "Build failed" && failed.detail == "local failed" && failed.reason == "Compilation error." && failed.link == .log
                   && failed.step.state == .failed && failed.withoutAPK && failed.working == nil,
                   "a build of this commit that failed here: Build failed, why in a line, its log to read: \(failed.reason)")
            expect(status(job: broke, ci: going).phase == .building && status(job: broke, ci: going, fromCI: false).phase == .failed,
                   "... unless CI is building its APK; CI that only checks it does not hide the failure")
            let since = Build(key: "k2", apk: URL(fileURLWithPath: "/x/app.apk"), source: .local, sha: shaB, ref: nil, dirty: false, date: t0.addingTimeInterval(120))
            expect(status(job: broke, build: built(shaB), current: true).phase == .failed && status(job: broke, build: since, current: true).phase == .built,
                   "... or an APK was made since, by a build of the agent's own or a linked file: that is what the session has")
            let red = status(ci: ci(shaB, [run(77, "completed", "failure", url: "https://example.invalid/runs/77")]))
            expect(red.phase == .failed && red.title == "Build failed" && red.detail == "CI run 77 failed" && red.reason == "CI run 77 (Build) ended in failure." && red.link == .url("https://example.invalid/runs/77"),
                   "CI failing on this commit: Build failed, which run, and where it is read: \(red.reason)")
            let checksFailed = status(ci: ci(shaB, [run(77, "completed", "failure")]), fromCI: false)
            expect(checksFailed.title == "CI failed" && checksFailed.phase == .failed && !checksFailed.withoutAPK, "in a repository that fetches no APK from CI that is CI failing, not the build")
            expect(status(ci: ci(shaB, [run(77, "completed", "failure")]), build: built(shaB), current: true).step == LoopStep(name: "Build", state: .done, detail: "local"),
                   "CI failing on a commit that was built since: the build stands")
            expect(status(build: built(shaA), current: false).step == LoopStep(name: "Build", state: .waiting, detail: "local · stale"), "a build older than the sources: stale")
            let checking = status(ci: going, fromCI: false)
            expect(checking.phase == .checking && checking.title == "CI is running" && checking.working == "CI run 4812 · 3 min" && !checking.pending && checking.apk.isEmpty,
                   "CI running where no APK comes from it: work under way, and no APK promised")
            let again = status(ci: going, build: built(shaB), current: true)
            expect(again.phase == .checking && again.reason == "Its APK is here already." && !again.withoutAPK,
                   "CI running again on a commit whose APK is here: checks, not a build to wait for (nothing more is fetched for it)")
            expect(status(asked: true).step == LoopStep(name: "Build", state: .waiting, detail: "needs your yes") && status(job: H.Job(state: .running, head: shaB, recipe: "remote"), asked: true).phase == .building,
                   "the remote recipe's yes is waited for, until a build runs")
            let lint = run(1, "completed", "success", workflow: "Lint"), tests = run(2, "in_progress", workflow: "Tests"), audit = run(3, "completed", "failure", workflow: "Audit")
            expect(status(ci: ci(shaB, [run(4812, "in_progress")], others: [lint, tests])).checks?.words == "1 of 2 passed"
                   && status(ci: ci(shaB, [run(4812, "in_progress")], others: [lint, tests, audit])).checks?.words == "1 of 3 passed · 1 failed" && going.others.isEmpty && status(ci: going).checks == nil,
                   "the commit's other CI checks are counted apart from its APK's")
            expect(CIWatch.others([run(4812, "in_progress"), lint, tests], workflow: "build.yml").map(\.id) == [1, 2] && CIWatch.others([lint, tests], workflow: "").isEmpty
                   && CIWatch.others([lint, tests], workflow: "build.yml").isEmpty, "... they are the runs of other workflows than the one set for the APK, when that has runs")

            // What is said first, from where the session is filed and its commit's status.
            typealias Head = SessionHeadline
            let working = AttentionState(group: .working, line: "CI run 4812 · 3 min", tone: .go)
            let onWay = Head.judge(working, replaced, device: .opens, now: t0)
            expect(onWay.kind == .building && onWay.title == "Building APK" && onWay.sha == "c52db7e" && onWay.elapsed == "3 min" && onWay.line == "The simulator will launch automatically when the APK is ready."
                   && onWay.card == "Building APK · c52db7e · 3 min", "while the APK is on the way: what, of which commit, for how long, and what happens next: \(onWay.card ?? "-") | \(onWay.line)")
            expect(Head.judge(working, replaced, device: .running, now: t0).line == "The simulator will reload automatically when the APK is ready."
                   && Head.judge(working, replaced, device: .none, now: t0).line.hasPrefix("You can launch the simulator here"), "... in words that are true of its simulator")
            let quietFailed = Head.judge(judge(F()), failed, device: .none, now: t0)
            expect(quietFailed.kind == .failed && quietFailed.title == "Build failed" && quietFailed.tone == .bad && quietFailed.card == "Build failed · c52db7e"
                   && quietFailed.line == "Compilation error.", "a failed build is said in red, with the reason: \(quietFailed.line)")
            expect(Head.judge(judge(F(working: "Codex")), failed, device: .running, now: t0).line == "Compilation error. The simulator is still running the previous build.", "... and what its simulator still runs")
            let asks = AttentionState(group: .ready, line: "5 of 5 checks passed", tone: .ok)
            expect(Head.judge(asks, failed, device: .none, now: t0) == Head(kind: .ready, title: "Ready for review", line: "5 of 5 checks passed", sha: "c52db7e", tone: .ok)
                   && Head.judge(judge(F(waiting: "Codex")), compiling, device: .none, now: t0).kind == .needs && Head.judge(asks, failed, device: .none, now: t0).card == nil,
                   "a session that is ready, or needs the person, says that first whatever its build does")
            expect(Head.judge(AttentionState(group: .completed, line: "Pull request merged", tone: .plain), red, device: .none, now: t0).card == nil, "... and so does one whose pull request merged")
            let plain = Head.judge(judge(F(working: "Codex")), status(build: built(shaB), current: true), device: .running, now: t0)
            expect(plain.kind == .working && plain.title == "Working" && plain.line == "Codex is working" && plain.card == nil && Head.judge(judge(F()), status(), device: .none, now: t0).title == "Quiet",
                   "with a build that stands, the session says what it said before")
            let checked = Head.judge(working, checking, device: .none, now: t0)
            expect(checked.kind == .working && checked.title == "CI is running" && checked.card == nil && checked.line == "CI is checking c52db7e. No APK is fetched from CI for this repository.",
                   "CI that only checks is work under way, not an APK to wait for: \(checked.line)")

            // The panel's list of steps, and what it lists as previous builds.
            let loop = LoopStep.names.map { LoopStep(name: $0, state: .none, detail: "") }
            func listed(_ head: H, _ change: (inout [LoopStep]) -> Void = { _ in }) -> [SessionPanelState.Step] {
                var steps = loop
                steps[2] = head.step
                change(&steps)
                return SessionPanelState.steps(steps, head: head, apk: "Debug APK")
            }
            let waiting = listed(status(ci: ci(shaB, [run(4812, "in_progress")], others: [lint, tests])))
            expect(waiting.map(\.reason) == ["None declared", "No changes yet", "CI run 4812 · 3 min", "Waiting for the APK", "Pending", "Pending"],
                   "every step has a reason, and those after Build wait for the APK: \(waiting.map(\.reason))")
            expect(waiting[2].parts == [SessionPanelState.Step.Part(name: "Debug APK", value: "Building on CI", state: .going), SessionPanelState.Step.Part(name: "Other CI checks", value: "1 of 2 passed", state: .none)],
                   "under Build, the APK and the other CI checks have a line each: \(waiting[2].parts.map { "\($0.name): \($0.value)" })")
            let stood = listed(status(build: built(shaB), current: true)) { $0[0] = LoopStep(name: "Spec", state: .done, detail: "3 criteria"); $0[3].state = .done; $0[4] = LoopStep(name: "Verify", state: .done, detail: "3 of 3") }
            expect(stood.map(\.reason) == ["3 criteria", "No changes yet", "local", "Running", "3 of 3 passed", "Not asked for yet"] && stood[2].parts.isEmpty, "with a build that stands they say what they did: \(stood.map(\.reason))")
            expect(listed(failed)[2].reason == "Debug APK failed" && listed(failed)[2].parts.isEmpty && listed(failed)[3].reason == "Blocked by build" && listed(status())[3].reason == "Not launched", "a failed build says so under Build")
            let past = SessionPanelState.previous(head: shaB, job: old, ci: ci(shaA, [run(9, "in_progress")]))
            expect(past == [SessionPanelState.Previous(sha: "a71e604", reason: "Its ci build failed before c52db7e replaced it: cancelled by GitHub.")] && past.first?.label == "Superseded",
                   "a build that ended for the commit before is a previous build, superseded, one line a commit: \(past.map(\.reason))")
            expect(SessionPanelState.previous(head: shaB, job: H.Job(state: .cancelled, head: shaA, recipe: "ci"), ci: nil).first?.reason == "Its ci build was cancelled. c52db7e replaced it."
                   && SessionPanelState.previous(head: shaB, job: nil, ci: ci(shaA, [run(9, "in_progress")])).first?.reason == "CI was still running it when c52db7e was pushed."
                   && SessionPanelState.previous(head: shaB, job: nil, ci: ci(shaA, [run(9, "completed", "failure")])).first?.reason == "CI run 9 failed on it before c52db7e was pushed.",
                   "... cancelled, still running or failed, each in neutral words")
            expect(SessionPanelState.previous(head: shaA, job: dirty, ci: nil, sources: t0).first?.reason == "Its local build failed before the sources changed: Compilation error."
                   && SessionPanelState.previous(head: shaA, job: dirty, ci: nil, sources: t0.addingTimeInterval(-80)).isEmpty, "... as is one whose worktree changed since, of the same commit")
            expect(SessionPanelState.previous(head: shaB, job: broke, ci: going).isEmpty && SessionPanelState.previous(head: shaB, job: H.Job(state: .built, head: shaA, recipe: "local"), ci: nil).isEmpty,
                   "what is of this commit, and a build that succeeded before, are not listed there")
            let kotlin = ["> Task :app:compileDebugKotlin FAILED", "e: file:///x/wt/app/src/CalendarView.kt:42:9 Unresolved reference: savedView", "", "FAILURE: Build failed with an exception."]
            expect(H.excerpt(kotlin, worktree: "/x/wt") == ["e: app/src/CalendarView.kt:42:9 Unresolved reference: savedView"], "a failed build's own lines are the compiler's, the worktree's path taken off: \(H.excerpt(kotlin, worktree: "/x/wt"))")
            expect(H.excerpt(["* What went wrong:", "Execution failed for task ':app:mergeDebugResources'.", "> A failure occurred", "* Try:", "> Run with --stacktrace"]) == ["Execution failed for task ':app:mergeDebugResources'.", "> A failure occurred"]
                   && H.excerpt(["one", "two", "", "three", "four"]) == ["two", "three", "four"] && H.excerpt([]).isEmpty, "... else what Gradle says went wrong, else the log's last lines")

            // MARK: First run's last screen

            await settle()
            expect(wb.connectShown, "first run: the Connect screen is up")
            wb.connectFlow.step = 3
            await settle()
            expect(wb.stageSummary == "the Connect screen (step 3 of 3: what the sidebar says)", "its third step says what the sidebar's groups mean: \(wb.stageSummary)")
            expect(Attention.allCases.allSatisfy { !ConnectFlowView.meaning($0).isEmpty }, "... a line for each group")
            expect(!Notifier.asked && !Notifier.enabled, "notifications are off until asked for")
            capture(dir.appendingPathComponent("set.png"))
            wb.connectFlow.setNotify(true)
            expect(Notifier.asked && Notifier.enabled && wb.connectFlow.notify, "the switch on that screen turns them on")
            wb.window.makeFirstResponder(nil)
            wb.connectFlow.onDone?()
            await settle()
            expect(!wb.connectShown, "Done leaves first run")

            // MARK: A repository, and a worktree for each case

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
            let base = dir.resolvingSymlinksInPath().appendingPathComponent("attention-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
            let repo = base.appendingPathComponent("homesafe", isDirectory: true)
            try? fm.createDirectory(at: repo, withIntermediateDirectories: true)
            try? "hello\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            guard git(["init", "-q", "-b", "main"], in: repo), git(["add", "."], in: repo), git(["commit", "-q", "-m", "first"], in: repo) else {
                expect(false, "could not make the repository (is /usr/bin/git there?)"); finish()
            }
            let names = ["trip-rename", "total-rounding", "empty-inbox", "settings-dark", "offline-banner"]
            func wt(_ n: String) -> URL { base.appendingPathComponent(n, isDirectory: true) }
            for n in names {
                guard git(["worktree", "add", "-q", "-b", "feat/" + n, wt(n).path], in: repo) else { expect(false, "could not make worktree \(n)"); finish() }
            }
            let sessions = wb.sessions
            let hooks = HookSessions.shared
            hooks.reset()
            var sent: [(title: String, body: String, worktree: String)] = []
            Notifier.deliver = { sent.append(($0, $1, $2)) }
            Notifier.inFront = { false }
            var clock = Date()
            WorkStore.now = { clock }
            HookSessions.now = { clock }

            _ = await sessions.addRepository(repo).value
            _ = await wait("the rows") { sessions.sessions.count == names.count + 1 && sessions.sessions.allSatisfy { !$0.head.isEmpty } }
            sessions.showAll(in: repo)
            func row(_ n: String) -> Session? { sessions.sessions.first { $0.worktree.lastPathComponent == n } }
            guard let any = row(names[0]) else { expect(false, "the worktrees are listed"); finish() }
            sessions.setAuto(.off, for: any)   // no walk: this check starts no engine
            await settle()
            expect(wb.sidebarOutline.first == "# Quiet 6" && wb.attentionText == nil && Notifier.badge == nil,
                   "six sessions with nothing known of them: all quiet, no counts in the top bar, no badge (\(wb.sidebarOutline.prefix(2)))")
            expect(wb.sidebarOutline.suffix(2) == ["# Repositories", "repo homesafe"], "the repository is listed under the groups, with its + menu: \(wb.sidebarOutline.suffix(2))")

            /// A hook heard from HARNESS in worktree N, as the agent endpoint hands it on.
            func hook(_ harness: String, _ n: String, _ event: String) {
                hooks.heard(HookLog.Event(time: clock, harness: harness, session: "s-" + n, cwd: wt(n), event: event))
            }
            func build(_ n: String) {
                guard let s = row(n) else { return }
                sessions.adopt(Build(key: "key-" + n, apk: base.appendingPathComponent("none-\(n).apk"), source: .local, sha: s.head, ref: s.branch, dirty: false, date: clock), forWorktree: s.worktree.path)
            }
            func check(_ n: String, _ passed: Bool) {
                guard let s = row(n) else { return }
                WorkStore.shared.noteCheck(s.worktree.path, passed: passed, summary: passed ? "PASS | Main" : "FAIL | Main | not on screen: \"€24.90\"", build: sessions.currentBuild(of: s)?.key)
            }
            func group(_ n: String) -> Attention? { row(n).map { sessions.attention(of: $0).group } }

            // Working: two agents' turns begin.
            clock = clock.addingTimeInterval(10)
            hook("codex", "offline-banner", "UserPromptSubmit")
            clock = clock.addingTimeInterval(10)
            hook("claude", "settings-dark", "UserPromptSubmit")
            _ = await wait("the working rows") { group("offline-banner") == .working && group("settings-dark") == .working }
            await settle()
            expect(wb.sidebarOutline.prefix(3) == ["# In progress 2", "feat/offline-banner", "feat/settings-dark"], "two turns running: Working, in the order they began: \(wb.sidebarOutline.prefix(3))")
            expect(wb.attentionText == "2 working" && Notifier.badge == nil && sent.isEmpty, "the top bar counts them; working is no badge and no notification")

            // Ready: a build, checks, and the turn's end. The first to finish is on top.
            for n in ["trip-rename", "total-rounding"] { hook(n == "trip-rename" ? "claude" : "cursor", n, n == "trip-rename" ? "UserPromptSubmit" : "beforeSubmitPrompt"); build(n) }
            _ = await wait("the builds") { row("trip-rename").map { sessions.buildIsCurrent($0) } == true && row("total-rounding").map { sessions.buildIsCurrent($0) } == true }
            for _ in 0..<5 { check("trip-rename", true) }
            for ok in [true, true, false, true] { check("total-rounding", ok) }
            expect(group("trip-rename") == .working && group("total-rounding") == .working, "a build and checks while the turn runs: still working")
            clock = clock.addingTimeInterval(60)
            hook("cursor", "total-rounding", "stop")
            clock = clock.addingTimeInterval(120)
            hook("claude", "trip-rename", "Stop")
            _ = await wait("the ready rows") { group("trip-rename") == .ready && group("total-rounding") == .ready }
            await settle()
            expect(wb.sidebarOutline.prefix(3) == ["# Your turn 2", "feat/total-rounding", "feat/trip-rename"], "their turns end: Ready for review, the first to finish on top: \(wb.sidebarOutline.prefix(3))")
            let rounding = row("total-rounding").map { sessions.attention(of: $0) }
            expect(rounding == AttentionState(group: .ready, line: "3 of 4 passed · 1 failed", tone: .bad), "a failed check shows on its card: \(rounding?.line ?? "-")")
            expect(sent.map(\.title) == ["Ready for review: feat/total-rounding", "Ready for review: feat/trip-rename"] && sent.first?.body == "3 of 4 passed · 1 failed · homesafe",
                   "each is a notification, as Greenroom is not in front: \(sent.map(\.title))")
            expect(Notifier.badge == "2" && wb.attentionText == "2 ready · 2 working", "the badge and the top bar follow: \(Notifier.badge ?? "-"), \(wb.attentionText ?? "-")")

            // Needs you: a harness asks for a permission.
            clock = clock.addingTimeInterval(30)
            hook("codex", "empty-inbox", "UserPromptSubmit")
            hook("codex", "empty-inbox", "PermissionRequest")
            _ = await wait("the needing row") { group("empty-inbox") == .needs }
            await settle()
            expect(wb.sidebarOutline.prefix(4) == ["# Your turn 3", "feat/total-rounding", "feat/trip-rename", "feat/empty-inbox"], "a permission asked for: Needs you, under Ready: \(wb.sidebarOutline.prefix(5))")
            expect(sent.last?.title == "Needs you: feat/empty-inbox" && sent.last?.body == "Codex is waiting for you · homesafe" && sent.count == 3, "... and a notification saying who waits: \(sent.last?.body ?? "-")")
            expect(Notifier.badge == "3" && wb.attentionText == "2 ready · 1 needs you · 2 working", "three wait for the person: \(wb.attentionText ?? "-")")
            let outline = wb.sidebarOutline
            expect(outline == ["# Your turn 3", "feat/total-rounding", "feat/trip-rename", "feat/empty-inbox", "# In progress 2", "feat/offline-banner", "feat/settings-dark",
                               "# Quiet 1", "main", "# Repositories", "repo homesafe"], "the whole sidebar, by what each needs: \(outline)")

            // The cards.
            if let s = row("trip-rename") {
                let steps = sessions.loop(for: s)
                expect(steps.map(\.name) == LoopStep.names && steps[2].state == .done && steps[4].state == .done && steps[4].detail == "5 of 5" && steps[5].state == .going,
                       "a ready session's loop: built, verified 5 of 5, review waiting: \(steps.map { "\($0.name) \($0.state.rawValue)" })")
                expect(sessions.attentionLine(for: s, sessions.attention(of: s)) == "5 of 5 checks passed", "its card's line: \(sessions.attentionLine(for: s, sessions.attention(of: s)))")
                expect(SessionsController.mark(for: s.displayAgent)?.letters == "CC", "... and its harness's mark: \(SessionsController.mark(for: s.displayAgent)?.letters ?? "-")")
            }
            // Code (#247): a pushed branch is clean and level with its upstream, but its open pull request still changes the base.
            do {
                let url = URL(fileURLWithPath: "/x/wt")
                func code(dirty: Bool = false, ahead: Int = 0, pr: GH.BranchPull? = nil, working: Bool = false) -> LoopStep {
                    var s = Session(worktree: url, workspace: URL(fileURLWithPath: "/x"), head: "abc1234def", dirty: dirty, ahead: ahead)
                    s.githubPR = pr
                    return SessionsController.codeStep(for: s, working: working, building: false)
                }
                func pull(_ state: String, _ add: Int?, _ del: Int?) -> GH.BranchPull {
                    GH.BranchPull(number: 7, title: "t", branch: "feat/x", state: state, isDraft: false, url: nil, additions: add, deletions: del, changedFiles: 1)
                }
                let pushed = code(pr: pull("OPEN", 12, 3))
                expect(pushed.state == .done && pushed.detail == "+12 −3", "a clean pushed branch with an open pull request that has changes: Code is done, \(pushed.detail)")
                let unpushed = code(ahead: 2, pr: pull("OPEN", 12, 3))
                expect(unpushed.state == .done && unpushed.detail == "2 commits", "commits not pushed: Code counts them, as before: \(unpushed.detail)")
                expect(code(dirty: true).detail == "edited", "an edit is still 'edited'")
                expect(code().state == .none, "a clean branch level with its base and no pull request: no Code step")
                expect(code(pr: pull("OPEN", 0, 0)).state == .none && code(pr: pull("OPEN", nil, nil)).state == .none, "an open pull request with no changes, or none counted yet: no Code step")
                expect(code(pr: pull("MERGED", 12, 3)).state == .none, "a merged pull request is not work in progress")
                expect(code(pr: pull("OPEN", 12, 3), working: true).state == .going, "the agent working with no build: still going")
            }
            if let s = row("total-rounding") { expect(sessions.loop(for: s)[4].state == .failed, "a failed check marks Verify as failed") }
            if let s = row("offline-banner") {
                clock = clock.addingTimeInterval(240)
                expect(sessions.attentionLine(for: s, sessions.attention(of: s)).hasPrefix("Codex is working · "), "a working card says who and for how long: \(sessions.attentionLine(for: s, sessions.attention(of: s)))")
            }
            // A commit's status on the cards (#250): CI building one session's APK and failing on another's, handed to
            // the watch as GitHub's answers are (this check asks no gh). The repository is one whose APKs come from CI.
            let watch = sessions.ciWatch
            CIWatch.now = { clock }
            func fromCI(_ on: Bool) {
                guard let i = sessions.workspaces.firstIndex(where: { $0.root.path == repo.path }) else { return }
                sessions.workspaces[i].recipes["ci"] = on ? Recipe(executable: "/usr/bin/true") : nil
                sessions.workspaces[i].ci.artifact = on ? "app-debug" : ""
            }
            fromCI(true)
            if let dark = row("settings-dark"), let banner = row("offline-banner") {
                // What the watch still holds of the commit before: a failed run that is not this commit's.
                var before = dark
                before.head = shaA
                watch.apply(before, .runs([CIWatch.Run(id: 9, status: "completed", conclusion: "failure", workflow: "Build", url: nil, created: clock)]))
                expect(watch.entry(for: dark.worktree.path)?.failed != nil && sessions.headStatus(for: dark).phase == HeadStatus.Phase.none && sessions.loop(for: dark)[2].state == LoopStep.State.none,
                       "a failed run of another commit than the session is at marks nothing on its card")
                watch.apply(dark, .runs([CIWatch.Run(id: 4812, status: "in_progress", conclusion: "", workflow: "Build", url: nil, created: clock.addingTimeInterval(-200))]))
                let line = sessions.attentionLine(for: dark, sessions.attention(of: dark))
                expect(group("settings-dark") == .working && sessions.loop(for: dark)[2].state == .going && line == "Building APK · \(dark.shortHead) · 3 min" && sessions.headline(for: dark).kind == .building,
                       "CI building its commit's APK: the card is Working, its Build mark goes, and its line says which commit: \(line)")
                expect(watch.superseded[dark.worktree.path]?.sha == shaA && wb.review.state(for: dark).previous.map(\.sha) == ["a71e604"] && wb.review.state(for: dark).headline == "Building APK",
                       "... and the commit before is in its panel's previous builds, while the panel says Building APK too")
                watch.apply(banner, .runs([CIWatch.Run(id: 77, status: "completed", conclusion: "failure", workflow: "Build", url: "https://example.invalid/runs/77", created: clock)]))
                let failedLine = sessions.attentionLine(for: banner, sessions.attention(of: banner))
                expect(group("offline-banner") == .working && sessions.loop(for: banner)[2].state == .failed && failedLine == "Build failed · \(banner.shortHead)" && sessions.headline(for: banner).tone == .bad,
                       "CI failing on a commit: its card says Build failed, in red, where it was filed before: \(failedLine)")
            }
            // The two cards drawn by themselves (cards.png): a window photographed while the screen is locked has no sidebar.
            let shown = ["settings-dark", "offline-banner"].compactMap(row).map { session -> Session in
                var named = session
                let dark = session.worktree.lastPathComponent == "settings-dark"
                named.agentSessions = [AgentSession(folder: session.worktree, title: dark ? "Dark mode for settings" : "Show a banner when offline",
                                                     running: true, source: .t3, provider: dark ? "claude" : "codex")]
                return named
            }
            let cards = NSStackView(views: shown.map { sessions.attentionCell(for: $0, sessions.attention(of: $0)) })
            cards.orientation = .vertical
            cards.spacing = 8
            cards.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
            cards.appearance = NSAppearance(named: .darkAqua)
            cards.wantsLayer = true
            cards.layer?.backgroundColor = Design.stage.cgColor
            cards.frame = NSRect(x: 0, y: 0, width: 300, height: shown.reduce(CGFloat(20)) { $0 + sessions.attentionHeight(for: $1) + 8 })
            for card in cards.views { card.widthAnchor.constraint(equalToConstant: 280).isActive = true }
            cards.layoutSubtreeIfNeeded()
            if let rep = cards.bitmapImageRepForCachingDisplay(in: cards.bounds) {
                cards.cacheDisplay(in: cards.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("cards.png"))
            }
            expect(shown.count == 2 && fm.fileExists(atPath: dir.appendingPathComponent("cards.png").path), "the two cards are drawn by themselves (cards.png)")
            wb.window.setContentSize(NSSize(width: 1280, height: 860))
            await settle(1.2)
            capture(dir.appendingPathComponent("attention.png"))
            watch.reset()
            CIWatch.now = { Date() }
            fromCI(false)
            sessions.onChange?()
            await settle(0.3)
            if let s = row("offline-banner") { expect(sessions.attentionLine(for: s, sessions.attention(of: s)).hasPrefix("Codex is working · "), "with nothing known of its commit's build the card says what it said: \(sessions.attentionLine(for: s, sessions.attention(of: s)))") }
            // With room under the rows: a right-click there opens nothing (it showed what the last row had left).
            await rightClick("below the rows", nil)

            // ⌘' and ⌘1-9 follow the order shown.
            sessions.focus = nil
            let first = sessions.nextNeedingAttention()
            sessions.focus = first?.worktree.path
            let second = sessions.nextNeedingAttention()
            sessions.focus = second?.worktree.path
            let third = sessions.nextNeedingAttention()
            sessions.focus = third?.worktree.path
            let around = sessions.nextNeedingAttention()
            expect([first, second, third, around].map { $0?.worktree.lastPathComponent ?? "-" } == ["total-rounding", "trip-rename", "empty-inbox", "total-rounding"],
                   "⌘' goes through the ready ones, then the one that needs you, and round again: \([first, second, third, around].map { $0?.worktree.lastPathComponent ?? "-" })")
            expect(sessions.orderedSessions().map(\.worktree.lastPathComponent) == ["total-rounding", "trip-rename", "empty-inbox", "offline-banner", "settings-dark", "homesafe"]
                   && row("total-rounding").flatMap { sessions.shortcutIndex(for: $0) } == 1, "⌘1-9 pick rows in the order shown")

            // The person deals with one; the agent of another starts again; the permission is answered.
            let before = sent.count
            if let s = row("total-rounding") { sessions.markReviewed(s) }
            hook("claude", "trip-rename", "UserPromptSubmit")
            hook("codex", "empty-inbox", "PostToolUse")
            _ = await wait("the rows to move") { group("total-rounding") == .quiet && group("trip-rename") == .working && group("empty-inbox") == .working }
            await settle()
            expect(group("total-rounding") == .quiet, "Mark as Reviewed takes a session out of Ready")
            expect(group("trip-rename") == .working && group("empty-inbox") == .working, "a new turn, and a tool that ran after the permission: working again")
            expect(Notifier.badge == nil && wb.attentionText == "4 working" && sent.count == before, "nothing waits for the person now, and leaving a group is no news: \(wb.attentionText ?? "-")")
            hook("claude", "trip-rename", "Stop")
            _ = await wait("ready again") { group("trip-rename") == .ready }
            await settle()
            expect(group("trip-rename") == .ready && sent.count == before + 1, "its turn ends again on the same build and checks: ready again, and said once")
            hook("cursor", "total-rounding", "beforeSubmitPrompt")
            hook("cursor", "total-rounding", "stop")
            await settle()
            expect(group("total-rounding") == .quiet, "a turn that ends with no new check, after the person dealt with the session: quiet, not ready again")

            // An edit after the build: the build is no longer of the sources. (The check's clock runs ahead of the
            // real one, so the file is dated after the build by hand.)
            let edited = wt("trip-rename").appendingPathComponent("NOTES.md")
            try? "more\n".write(to: edited, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.modificationDate: clock.addingTimeInterval(3600)], ofItemAtPath: edited.path)
            sessions.refresh(supersede: true)
            let stale = await wait("the edit", 15) { row("trip-rename").map { !sessions.buildIsCurrent($0) } ?? false }
            expect(stale && group("trip-rename") == .quiet, "an edit after the build: the build is stale and the session is no longer ready (\(group("trip-rename")?.title ?? "-"))")

            // Notifications off, and in front: nothing is sent.
            let count = sent.count
            Notifier.inFront = { true }
            hook("codex", "offline-banner", "PermissionRequest")
            _ = await wait("needs") { group("offline-banner") == .needs }
            await settle()
            expect(sent.count == count, "with Greenroom in front nothing is sent")
            Notifier.inFront = { false }
            Notifier.set(false)
            hook("claude", "settings-dark", "Notification")
            _ = await wait("needs") { group("settings-dark") == .needs }
            await settle()
            expect(sent.count == count && Notifier.badge == "2", "with notifications off nothing is sent, and the badge still counts")

            // A script its agent proposed: needs the person until they answer.
            if let s = row("trip-rename") {
                let before = group("trip-rename")
                _ = try? ScriptProposals.shared.propose(name: "sign-in-check.sh", body: "#!/bin/bash\necho hi\n", variables: [], why: "to sign in", worktree: s.worktree.path)
                expect(group("trip-rename") == .needs && sessions.attention(of: s).line == "sign-in-check.sh needs your approval", "a proposed script files its session under Needs you (\(group("trip-rename")?.title ?? "-"))")
                expect(wb.review.state(for: s).scripts.map(\.name) == ["sign-in-check.sh"], "... and its panel has it to review")
                if let p = ScriptProposals.shared.pending(worktree: s.worktree.path).first { ScriptProposals.shared.decline(p) }
                expect(group("trip-rename") == before, "... until the person answers")
            }

            // The grouping by repository, given back.
            sessions.groupByRepository = true
            await settle()
            expect(wb.sidebarOutline.first == "## homesafe" && !wb.sidebarOutline.contains { $0.hasPrefix("# Your turn") || $0.hasPrefix("repo ") }, "Group Sessions by Repository gives the old sidebar back: \(wb.sidebarOutline.prefix(2))")
            expect(wb.attentionText == "2 need you · 1 working", "... and the top bar still counts: \(wb.attentionText ?? "-")")
            capture(dir.appendingPathComponent("repositories.png"))
            sessions.groupByRepository = false
            await settle()
            expect(wb.sidebarOutline.first == "# Your turn 2", "and back")

            // Completed: a session whose pull request merged goes to the bottom of the sidebar, until it is reopened
            // or has a new pull request.
            func pull(_ number: Int, _ state: String) {
                guard let s = row("total-rounding"), let branch = s.branch else { return }
                sessions.checkedOutPRs[s.workspace.path] = [branch: GH.BranchPull(number: number, title: "Round totals", branch: branch, state: state, isDraft: false)]
                sessions.onChange?()
            }
            func tail(_ n: Int) -> [String] { Array(wb.sidebarOutline.suffix(n)) }
            pull(41, "MERGED")
            await settle()
            expect(group("total-rounding") == .completed && tail(2) == ["# Completed 1", "#41 Round totals"], "a merged pull request: the session is under Completed, at the bottom: \(tail(3))")
            expect(sessions.orderedSessions().last?.worktree.lastPathComponent == "total-rounding" && !wb.sidebarOutline.dropLast(2).contains("#41 Round totals"), "... and nowhere else, the last that ⌘1-9 reach")
            hook("claude", "total-rounding", "UserPromptSubmit")
            _ = await wait("working") { group("total-rounding") == .working }
            expect(group("total-rounding") == .working, "an agent at work in it again: it is shown as working, not as done")
            hook("claude", "total-rounding", "Stop")
            _ = await wait("completed again") { group("total-rounding") == .completed }
            expect(group("total-rounding") == .completed, "... and done again when its turn ends")
            sessions.completedCollapsed = true
            await settle()
            expect(tail(1) == ["# Completed 1"], "folded, Completed is its header: \(tail(2))")
            sessions.completedCollapsed = false
            sessions.groupByRepository = true
            await settle()
            expect(tail(2) == ["# Completed 1", "#41 Round totals"] && wb.sidebarOutline.filter { $0 == "#41 Round totals" }.count == 1, "by repository too, it is under Completed and not under its repository: \(tail(3))")
            sessions.groupByRepository = false
            if let s = row("total-rounding") { sessions.reopen(s) }
            await settle()
            expect(group("total-rounding") == .quiet && !wb.sidebarOutline.contains("# Completed 1"), "Reopen takes it back among the others, and Completed goes with its last session")
            pull(42, "OPEN")
            await settle()
            expect(group("total-rounding") == .quiet, "a new pull request of it: not done")
            pull(42, "MERGED")
            await settle()
            expect(group("total-rounding") == .completed, "... until that one merges too: reopening held only for the one before")
            sessions.completeOnMerge = false
            await settle()
            expect(group("total-rounding") == .quiet, "with the setting off, a merge moves nothing")
            sessions.completeOnMerge = true
            await settle(0.2)   // under GREENROOM_SLOW_MOTION the card is on its way down here
            capture(dir.appendingPathComponent("completing.png"))
            await settle(1.5)
            expect(tail(2) == ["# Completed 1", "#42 Round totals"], "and with it on again the session goes back down: \(tail(3))")
            capture(dir.appendingPathComponent("completed.png"))

            // Kept across a restart of the app: what was noted is in the state folder.
            let path = row("trip-rename")?.worktree.path ?? ""
            let kept = WorkStore.shared.work(path)
            WorkStore.shared.reset()
            expect(!kept.checks.isEmpty && WorkStore.shared.work(path) == kept, "a session's checks and its turn's end are read back from the state folder")

            // Recent: an APK run from a worktree is named by its pull request, or as built here and by its branch, and
            // one of no repository by its file. Each worktree's is the same file name in the same folders. (Last: the
            // files are new in the worktrees, and nothing after this reads their rows.)
            let output = "app/build/outputs/apk/debug/app-debug.apk"
            let recent = [wt("total-rounding").appendingPathComponent(output), wt("empty-inbox").appendingPathComponent(output), base.appendingPathComponent("loose/riders.apk")]
            for apk in recent.reversed() {
                try? fm.createDirectory(at: apk.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data("only a file to name".utf8).write(to: apk)
                Recents.add(apk)
            }
            sessions.onChange?()
            await settle()
            let named = wb.recentOutline
            expect(named.count == 3 && named.prefix(2) == ["#42 Round totals | Built here · feat/total-rounding · homesafe · total-rounding · app-debug.apk", "Local · feat/empty-inbox | homesafe · empty-inbox · app-debug.apk"],
                   "Recent names a worktree's APK by its pull request, or as built here on its branch: \(named.prefix(2))")
            expect(named.last?.hasPrefix("riders.apk | ") == true && named.last?.hasSuffix("/loose") == true, "... and an APK of no repository by its file and folder: \(named.last ?? "-")")
            capture(dir.appendingPathComponent("recent.png"))

            // The sidebar's context menu, opened by a right-click as the person opens it: each kind of row offers only
            // what acts on it (Recent and Review rows, and the space under the rows, offered actions that did nothing).
            for kind in ["session", "repository", "recent", "header"] { await rightClick(kind, wb.sidebarRow(kind)) }

            // A worktree whose `git status` fails (its index unreadable, as git itself fails on it): not clean but
            // unknown, on its row and in the agent's `session` (issue 244); then read again once git answers. Last:
            // an index written twice is read again 30 s later (`indexSpacing`), which would land in the right-clicks.
            if let s = row("homesafe") {
                let index = repo.appendingPathComponent(".git/index")
                let saved = try? Data(contentsOf: index)
                try? Data("not an index".utf8).write(to: index)
                sessions.refresh(supersede: true)
                let unknown = await wait("the unknown status", 15) { row("homesafe")?.unknown != nil }
                let meta = row("homesafe").map { sessions.metadataText(for: $0) } ?? ""
                expect(unknown && row("homesafe")?.dirty == true && meta.contains("changes unknown") && !meta.contains("edited"),
                       "git status failing: the row is not clean, and says its changes are unknown (\(row("homesafe")?.unknown ?? "known"); \(meta))")
                let code = row("homesafe").map { sessions.loop(for: $0)[1] }
                expect(code?.state == LoopStep.State.none, "an unknown status alone is no edit in the loop's Code (\(code.map { "\($0.state.rawValue) \($0.detail)" } ?? "-"))")
                let tools = wb.agentTools ?? AgentTools()
                let connection = AgentTools.Connection(cwd: s.worktree, parent: ProcessInfo.processInfo.processIdentifier, session: s)
                let said = await Task.detached { (try? tools.sessionTool(connection)) ?? "" }.value
                print(said.split(separator: "\n").prefix(3).map { "[greenroom] attention:      | " + $0 }.joined(separator: "\n"))
                expect(said.hasPrefix("main ") && said.contains("(status unknown)") && said.contains("status unknown: git status failed (exit 128)"),
                       "the agent's session says the status is unknown, and why")
                // Pictured grouped by repository, where a row with no agent line says "edited" (and now "changes unknown").
                sessions.groupByRepository = true
                wb.window.setContentSize(NSSize(width: 1280, height: 860))
                await settle(1.2)
                capture(dir.appendingPathComponent("status-unknown.png"))
                sessions.groupByRepository = false
                if let saved { try? saved.write(to: index) }
                sessions.refresh(supersede: true)
                let known = await wait("the status again", 15) { row("homesafe").map { $0.unknown == nil } ?? false }
                let again = row("homesafe").map { sessions.metadataText(for: $0) } ?? ""
                expect(known && !again.contains("changes unknown"), "once git status answers again, the row says what it has (\(again))")
            }

            Notifier.deliver = nil
            if failures == 0 { try? fm.removeItem(at: base) }
            finish()
        }
    }
}
