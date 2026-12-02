import AppKit
import SwiftUI

/// `GREENROOM_STATE=EMPTY_DIR Greenroom --background --agent-check --summary-check DIR`: the Summary window's record
/// (Summary.swift). What happens to a session's work is counted (a review asked for, changes asked for, the round
/// that came after every criterion had passed, an approval, a merge), the person's time on a session is counted by
/// a clock the check moves (the chosen session, Greenroom in front or not, the Mac left alone), their own count of
/// what the checks missed is kept, the issues are asked of a stand-in `gh` and placed in a session's days, and all
/// of it is read back from disk and said as Markdown with no path of the Mac in it. The sessions are made up: no
/// repository, no engine, no real `gh`. A picture of the window is written to DIR (summary.png).
/// One `[greenroom] summary: ok|FAIL ...` line per step, then `summary check: PASS|FAIL`; exits 0 or 1.
enum SummaryCheck {
    static func run(dir: URL) {
        Task { @MainActor in
            let fm = FileManager.default
            var failures = 0
            func expect(_ ok: Bool, _ what: String) { if !ok { failures += 1 }; print("[greenroom] summary: \(ok ? "ok  " : "FAIL") \(what)"); fflush(stdout) }
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let root = dir.appendingPathComponent("summary-state-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)

            let store = SummaryStore.shared, work = WorkStore.shared
            var clock = Date(timeIntervalSince1970: 1_800_000_000)
            SummaryStore.now = { clock }
            WorkStore.now = { clock }
            TimeOnSession.now = { clock }
            work.use(root: root)
            store.use(root: root)
            // Made-up sessions: every folder under /x/homesafe-wt is a branch's worktree; the repository's own is nobody's task.
            var mergedOnGitHub = Set<String>()
            store.describe = { path in
                guard path.hasPrefix("/x/homesafe-wt/") else { return nil }
                let branch = "feat/" + (path as NSString).lastPathComponent
                return SummaryStore.Facts(id: "/x/homesafe|" + branch, repository: "homesafe", branch: branch, merged: mergedOnGitHub.contains(path))
            }
            let trip = "/x/homesafe-wt/trip-rename", total = "/x/homesafe-wt/total-rounding", main = "/x/homesafe"
            func entry(_ branch: String) -> SummaryEntry? { store.entries.first { $0.branch == "feat/" + branch } }

            // MARK: What happens to a session's work

            expect(store.entries.isEmpty, "nothing is known before anything happens")
            work.addComment(trip, text: "Looks off")
            work.turnEnded(trip)
            expect(store.entries.isEmpty, "a comment or a turn's end alone makes no entry")
            work.setSpec(trip, title: "Rename a trip", text: "", criteria: ["It can be renamed", "It keeps its dates", "The badge is green"], link: "https://example.invalid/browse/HS-7")
            var e = entry("trip-rename")
            expect(e?.title == "Rename a trip" && e?.repository == "homesafe" && e?.criteria == 3 && e?.passed == 0 && e?.link == "https://example.invalid/browse/HS-7" && e?.outcome == "In progress",
                   "a spec makes the session's entry, under its repository and branch: \(e.map { "\($0.title) \($0.id)" } ?? "-")")
            work.setSpec(main, title: "Not a task", text: "", criteria: [], link: nil)
            expect(store.entries.count == 1, "the repository's own checkout has none")
            clock = clock.addingTimeInterval(60)
            work.noteCheck(trip, passed: true, summary: "PASS | A", build: nil, criteria: [0])
            work.noteCheck(trip, passed: false, summary: "FAIL | A | not on screen: \"3 nights\"", build: nil, criteria: [1], why: "not on screen: \"3 nights\"")
            work.noteCheck(trip, passed: true, summary: "PASS | A | the agent's word: green", build: nil, criteria: [2], said: "green")
            e = entry("trip-rename")
            expect(e?.passed == 2 && e?.failed == 1 && e?.words == 1 && e?.last == clock, "its criteria as they last stood, the agent's own word counted apart: \(e.map { "\($0.passed)/\($0.failed)/\($0.words)" } ?? "-")")
            work.askReview(trip, summary: "Done")
            work.askReview(trip, summary: nil)
            work.answerReview(trip, .changes, head: "aaa")
            e = entry("trip-rename")
            expect(e?.asked == 1 && e?.rework == 1 && e?.reworkAfterGreen == 0 && e?.outcome == "In review", "a review asked for (joined, it is one) and changes asked for: a round of rework")
            work.noteCheck(trip, passed: true, summary: "PASS | A", build: nil, criteria: [1])
            work.askReview(trip, summary: "Nights added")
            work.answerReview(trip, .changes, head: "bbb")
            e = entry("trip-rename")
            expect(e?.rework == 2 && e?.reworkAfterGreen == 1, "changes asked for while every criterion stood as passed are counted as what the checks did not catch")
            work.askReview(trip, summary: "Again")
            work.answerReview(trip, .approved, head: "ccc")
            e = entry("trip-rename")
            expect(e?.asked == 3 && e?.approved == clock && e?.outcome == "Approved" && e?.rework == 2, "an approval is not a round, and the entry says approved")
            store.merged(trip)
            expect(entry("trip-rename")?.merged == clock && entry("trip-rename")?.outcome == "Merged", "a merge from Greenroom marks it merged")
            // A session merged on GitHub: the next thing known of it says so.
            work.setSpec(total, title: "Round the total", text: "", criteria: ["Two decimals"], link: nil)
            mergedOnGitHub.insert(total)
            clock = clock.addingTimeInterval(30)
            work.noteCheck(total, passed: true, summary: "PASS | Cart", build: nil, criteria: [0])
            expect(entry("total-rounding")?.merged == clock, "one merged elsewhere is marked when Greenroom next hears of it")

            // MARK: The person's time

            let real = TimeOnSession.idle()
            expect(real >= 0 && real < 10_000_000, "the system says how long ago the Mac was touched (\(Int(real)) s)")
            var idle = 0.0, front = true
            var chosen: String? = trip
            TimeOnSession.idle = { idle }
            let time = TimeOnSession()
            time.chosen = { chosen }
            time.inFront = { front }
            time.changed()
            clock = clock.addingTimeInterval(90)
            time.tick()
            expect(entry("trip-rename")?.attention == 90, "a session chosen with Greenroom in front counts, credited as it runs: \(entry("trip-rename")?.attention ?? -1)")
            clock = clock.addingTimeInterval(60)
            chosen = total
            time.changed()
            expect(entry("trip-rename")?.attention == 150 && entry("total-rounding")?.attention == 0, "choosing another session closes the first one's count")
            // The person walks away: 600 s pass, the Mac untouched for the last 500 of them.
            clock = clock.addingTimeInterval(600)
            idle = 500
            front = false
            time.changed()
            expect(entry("total-rounding")?.attention == 400, "a Mac left alone counts for five minutes after its last touch, and no longer: \(entry("total-rounding")?.attention ?? -1)")
            clock = clock.addingTimeInterval(1000)
            time.tick()
            expect(entry("total-rounding")?.attention == 400, "with Greenroom behind another app nothing counts")
            idle = 0
            front = true
            time.changed()
            clock = clock.addingTimeInterval(30)
            chosen = main
            time.changed()
            clock = clock.addingTimeInterval(120)
            chosen = nil
            time.changed()
            expect(entry("total-rounding")?.attention == 430 && store.entries.count == 2, "time on the repository's own checkout is no session's")
            time.close()

            // MARK: The person's own count

            let id = entry("trip-rename")?.id ?? ""
            store.setMissed(id, 2)
            store.setMissed(id, 3)
            expect(entry("trip-rename")?.missed == 3, "what the checks missed is the person's count")
            store.setMissed(id, -4)
            expect(entry("trip-rename")?.missed == 0, "... never under none")
            store.setMissed(id, 1)
            store.toggleEscape(id, .edgeCase)
            store.toggleEscape(id, .visualLayout)
            expect(entry("trip-rename")?.escapes == [.edgeCase, .visualLayout] && store.escapeCounts().count == 2,
                   "escape reason tags toggle and aggregate across sessions")
            store.toggleEscape(id, .visualLayout)
            expect(entry("trip-rename")?.escapes == [.edgeCase] && store.escapeCounts().first?.reason == .edgeCase,
                   "toggling an escape reason again removes it")
            let retro = store.retroMarkdown()
            expect(retro.contains("# Greenroom SDLC Retro") && retro.contains("**Edge-case state**: 1") && !retro.contains("/x/"),
                   "Copy Retro for Skills summarizes escape categories with no local paths")

            // MARK: The issues, asked of a stand-in gh

            let first = entry("trip-rename")?.first ?? clock
            let stamp = ISO8601DateFormatter()
            func at(_ offset: TimeInterval) -> String { stamp.string(from: first.addingTimeInterval(offset)) }
            let listed = """
            [{"number":130,"title":"A banner that stays | for nothing","state":"CLOSED","createdAt":"\(at(120))","closedAt":"\(at(120 + 3 * 3600))","url":"https://github.com/aglose/greenroom/issues/130"},
             {"number":129,"title":"An update drops the connection","state":"OPEN","createdAt":"\(at(30))","closedAt":null,"url":"https://github.com/aglose/greenroom/issues/129"},
             {"number":101,"title":"1 screens","state":"CLOSED","createdAt":"\(at(-86_400))","closedAt":"\(at(-80_000))","url":"https://github.com/aglose/greenroom/issues/101"},
             {"title":"no number"}]
            """
            let bin = root.appendingPathComponent("bin", isDirectory: true)
            try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let ghLog = root.appendingPathComponent("gh.log"), answer = root.appendingPathComponent("issues.json")
            try? listed.write(to: answer, atomically: true, encoding: .utf8)
            try? "#!/bin/sh\necho \"$*\" >> \"\(ghLog.path)\"\nif [ -f \"\(answer.path)\" ]; then cat \"\(answer.path)\"; else echo 'HTTP 401: Bad credentials (https://api.github.com/graphql)' >&2; exit 1; fi\n"
                .write(to: bin.appendingPathComponent("gh"), atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("gh").path)
            LoginEnvironment.override = ["PATH": bin.path + ":/usr/bin:/bin"]
            expect(store.issuesAt == nil && store.markdown().contains("| – |") && !store.markdown().contains("Issues filed about Greenroom"), "until GitHub is asked, nothing is said of issues")
            var why = await store.refreshIssues()
            let asked = ((try? String(contentsOf: ghLog, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            expect(why == nil && asked == "issue list --repo \(SummaryStore.repository) --author @me --state all --limit 500 --json number,title,state,createdAt,closedAt,url" && SummaryStore.repository == "aglose/greenroom",
                   "Refresh asks gh for the person's own issues in Greenroom's repository, and nothing else: \(asked)")
            expect(store.issues.map(\.number) == [130, 129, 101] && store.issues.filter { !$0.open }.count == 2 && store.issuesAt == clock, "the issues as GitHub said them, newest first, a row it cannot read left out")
            expect(store.issues(during: entry("trip-rename")!).map(\.number) == [130, 129] && store.issues(during: entry("total-rounding")!).map(\.number) == [130],
                   "an issue filed between a session's first and last activity is that session's; one filed while two were worked on is both's, and one from the day before neither's")
            try? fm.removeItem(at: answer)
            why = await store.refreshIssues()
            expect(why == "HTTP 401: Bad credentials (https://api.github.com/graphql)" && store.issues.count == 3, "a refusal is said in gh's words, and what was known stays: \(why ?? "-")")
            LoginEnvironment.override = nil

            // MARK: In words, and on disk

            let md = store.markdown()
            expect(md.contains("| Rename a trip (homesafe, feat/trip-rename) | Merged | 3 min | 2 | 1 | 2 | 3 of 3 (1 the agent's word) |")
                   && md.contains("| Round the total (homesafe, feat/total-rounding) | Merged | 7 min | 0 | 0 | 1 | 1 of 1 |"), "Copy as Markdown says a row a session: \(md.split(separator: "\n").dropFirst(2).prefix(2))")
            expect(md.contains("2 sessions, 2 merged. Your time in Greenroom: 10 min. Rework rounds: 2. Missed by the checks: 1.") && md.contains("Issues filed about Greenroom: 3, 2 solved.") && !md.contains("/x/"),
                   "... and the totals, with no path of this Mac")
            expect(SummaryStore.time(0) == "–" && SummaryStore.time(20) == "under a minute" && SummaryStore.time(3900) == "1 h 05 min", "time in words")
            let before = store.entries, issuesBefore = store.issues
            store.flush()
            let file = root.appendingPathComponent("summary.json")
            let mode = ((try? fm.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber)?.intValue ?? 0
            store.use(root: root)
            expect(store.entries == before && store.issues == issuesBefore && store.issuesAt != nil && mode == 0o600, "it is read back from summary.json, a file for the person alone")

            // MARK: The window

            let model = SummaryModel()
            model.reload()
            expect(model.entries.map(\.branch) == ["feat/total-rounding", "feat/trip-rename"] && model.issues(during: model.entries[1]) == 2 && model.issues(during: model.entries[0]) == 1, "the window lists the sessions, the one last touched first")
            let host = NSHostingView(rootView: SummaryView(model: model).frame(width: 1040, height: 700))
            host.frame = NSRect(x: 0, y: 0, width: 1040, height: 700)
            host.appearance = NSAppearance(named: .darkAqua)
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("summary.png"))
            }
            expect(fm.fileExists(atPath: dir.appendingPathComponent("summary.png").path), "the window is drawn (summary.png)")
            store.remove(id)
            expect(store.entries.map(\.branch) == ["feat/total-rounding"], "Remove from Summary takes a row out")

            store.flush()
            SummaryStore.now = { Date() }
            WorkStore.now = { Date() }
            TimeOnSession.now = { Date() }
            try? fm.removeItem(at: root)
            print("summary check: " + (failures == 0 ? "PASS" : "FAIL"))
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }
}
