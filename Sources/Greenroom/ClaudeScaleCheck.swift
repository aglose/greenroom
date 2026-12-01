import Foundation

/// `Greenroom --claude-scale-check`: what reading Claude Code's sessions costs as they grow in number. A read follows
/// every write Claude Code makes, so a cost that grows with the square of the sessions is a processor held busy by an
/// idle app. Checks that the join gives the same sessions as the plain one it replaced (every record against every
/// group, kept here to compare with), on records made up at random and on the cases that matter; that four times the
/// records take about four times as long and not sixteen; that a second read of 1,200 made-up transcripts opens
/// none of them and stays short; and that a read after the watcher's events asks only the files they name, counted
/// and not timed, finds what a read of everything finds (a transcript renamed in letter case only among them), and
/// gives way to one when the events cannot be gone by.
/// Files are written to a temporary folder and removed; the real `~/.claude` is never read. No window, no engine.
/// One `[greenroom] claude-scale: ok|FAIL ...` line per step; exits 0 or 1.
enum ClaudeScaleCheck {
    typealias Record = ClaudeReader.Record

    static func run() -> Never {
        var ok = true
        func expect(_ good: Bool, _ what: String) { if !good { ok = false }; print("[greenroom] claude-scale: \(good ? "ok  " : "FAIL") \(what)") }

        // 1. The same answer as the join it replaced.
        var random = Random(seed: 20_261_130)
        var differing = 0
        for trial in 0..<400 {
            let records = made(count: 2 + trial % 60, ids: 1 + trial % 45, &random)
            if !same(ClaudeReader.group(records), plain(records)) { differing += 1 }
        }
        expect(differing == 0, "400 sets of records made up at random join as they did (\(differing) differ)")

        func record(_ name: String, _ ids: String...) -> Record { Record(ids: Set(ids), folder: "/fixture/" + name, title: name) }
        let bridge = [record("a", "1"), record("b", "2"), record("c", "3"), record("d", "3", "1"), record("e", "2")]
        let bridged = ClaudeReader.group(bridge)
        expect(same(bridged, plain(bridge)) && bridged.map(\.title) == ["a", "b"] && bridged.first?.ids == ["1", "3"],
               "a record that shares an id with two groups makes them one, in the first one's place (\(bridged.map { $0.ids.sorted() }))")
        let chain = (0..<50).map { record("n\($0)", "\($0)", "\($0 + 1)") }
        expect(ClaudeReader.group(chain).count == 1 && same(ClaudeReader.group(chain.reversed()), plain(chain.reversed())),
               "fifty records, each sharing an id with the next, are one session from either end")
        let bare = [Record(folder: "/fixture/x"), record("a", "1"), Record(folder: "/fixture/y"), record("b", "1")]
        expect(ClaudeReader.group(bare).count == 3 && same(ClaudeReader.group(bare), plain(bare)), "records with no id stay on their own")
        expect(ClaudeReader.group([]).isEmpty, "no records, no sessions")

        // 2. In step with the number: no record shares an id, which is the usual case (a transcript each) and the
        // one where every record once looked at every group.
        func apart(_ n: Int) -> [Record] { (0..<n).map { Record(ids: ["session-\($0)", "host-\($0)"], folder: "/fixture/w\($0 % 40)") } }
        let small = apart(2_000), large = apart(8_000)
        let t1 = seconds { _ = ClaudeReader.group(small) }, t4 = seconds { _ = ClaudeReader.group(large) }
        expect(ClaudeReader.group(large).count == 8_000, "8,000 records that share nothing are 8,000 groups")
        expect(t4 < 1, String(format: "8,000 records join in under a second (%.0f ms)", t4 * 1000))
        expect(t4 < max(t1, 0.001) * 10, String(format: "four times the records take about four times as long, not sixteen (%.1f ms, then %.1f ms: %.1f times)",
                                                 t1 * 1000, t4 * 1000, t4 / max(t1, 0.000_001)))

        // 3. A whole read: 300 project folders of four transcripts, and a desktop file for one in ten.
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("greenroom-claude-scale-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        let roots = ClaudeRoots(sessions: base.appendingPathComponent("sessions", isDirectory: true),
                                desktop: base.appendingPathComponent("desktop", isDirectory: true),
                                projects: base.appendingPathComponent("projects", isDirectory: true))
        var written = 0
        for folder in 0..<300 {
            let dir = roots.projects.appendingPathComponent("-fixture-work-\(folder)", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for n in 0..<4 {
                let id = "fixture-\(folder)-\(n)"
                let line = #"{"type":"user","sessionId":"\#(id)","cwd":"/fixture/work-\#(folder)","gitBranch":"feat-\#(n)","message":{"content":"Fixture: made up"}}"# + "\n"
                if (try? line.write(to: dir.appendingPathComponent(id + ".jsonl"), atomically: false, encoding: .utf8)) != nil { written += 1 }
            }
        }
        let desk = roots.desktop.appendingPathComponent("a/b", isDirectory: true)
        try? fm.createDirectory(at: desk, withIntermediateDirectories: true)
        try? fm.createDirectory(at: roots.sessions, withIntermediateDirectories: true)
        for folder in stride(from: 0, to: 300, by: 10) {
            let text = #"{"cliSessionId":"fixture-\#(folder)-0","sessionId":"desk-\#(folder)","cwd":"/fixture/work-\#(folder)","title":"Fixture: desk \#(folder)"}"#
            try? text.write(to: desk.appendingPathComponent("local_\(folder).json"), atomically: false, encoding: .utf8)
        }
        expect(written == 1_200, "1,200 made-up transcripts written (\(written))")

        let cache = ClaudeReader.Cache()
        ClaudeReader.resetOpened()
        var first = ClaudeReader.Result()
        let cold = seconds(runs: 1) { first = ClaudeReader.read(roots, cache: cache) }
        expect(first.sessions.count == 1_200 && first.parsed == 1_230 && ClaudeReader.opened.count == 1_230,
               "a first read opens each file once and finds 1,200 sessions (\(first.sessions.count) sessions, \(first.parsed) of \(first.seen) files, \(ClaudeReader.opened.count) opened)")
        expect(first.sessions.filter { $0.title?.hasPrefix("Fixture: desk") == true }.count == 30, "the 30 desktop files are joined to their transcripts, and title them")
        ClaudeReader.resetOpened()
        var second = ClaudeReader.Result()
        let warm = seconds { second = ClaudeReader.read(roots, cache: cache) }
        expect(ClaudeReader.opened.isEmpty && second.sessions == first.sessions, "reading again opens no file and finds the same sessions (\(ClaudeReader.opened.count) opened)")
        expect(warm < 1, String(format: "reading 1,200 unchanged transcripts again takes under a second (%.0f ms; the first read %.0f ms)", warm * 1000, cold * 1000))

        // 4. A read after the watcher's events: in step with what changed.
        following(roots, cache, in: base, everything: warm, expect)

        // 5. Transcripts of the size real ones are: what is read of one, and what a read holds (ClaudeLargeCheck.swift).
        largeTranscripts(in: base, expect)

        try? fm.removeItem(at: base)   // here and not in a `defer`: `exit` runs none
        print(ok ? "[greenroom] claude-scale: all ok" : "[greenroom] claude-scale: FAILED")
        exit(ok ? 0 : 1)
    }

    /// What a read after events costs and finds, on the 1,200 transcripts `cache` has read. Each step changes files,
    /// names them as FSEvents would (by the path the file system gives, which is not the one the roots were given
    /// by: the temporary folder is behind a symlink), and holds the read to the files it asked and opened and to the
    /// sessions a read of everything, with nothing kept, finds.
    private static func following(_ roots: ClaudeRoots, _ cache: ClaudeReader.Cache, in base: URL, everything warm: Double, _ expect: (Bool, String) -> Void) {
        let fm = FileManager.default
        let real = ClaudeReader.truePath(of: base.path) ?? base.path
        func heard(_ files: URL...) -> ClaudeReader.Events { ClaudeReader.Events(paths: Set(files.map { real + $0.path.dropFirst(base.path.count) })) }
        func project(_ n: Int) -> URL { roots.projects.appendingPathComponent("-fixture-work-\(n)", isDirectory: true) }
        func transcript(_ folder: Int, _ n: Int) -> URL { project(folder).appendingPathComponent("fixture-\(folder)-\(n).jsonl") }
        func line(_ id: String, _ folder: String) -> String {
            #"{"type":"user","sessionId":"\#(id)","cwd":"\#(folder)","gitBranch":"feat","message":{"content":"Fixture: made up"}}"# + "\n"
        }
        func append(_ text: String, to file: URL) {
            guard let h = try? FileHandle(forWritingTo: file) else { return }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(text.utf8))
            try? h.close()
        }
        /// A read after `events`: its sessions, how long it took, the files it opened and asked, the folders it listed.
        func read(_ events: ClaudeReader.Events, now: Date = Date()) -> (sessions: [AgentSession], seconds: Double, opened: [String], asked: Int, listed: Int) {
            ClaudeReader.resetOpened()
            var result = ClaudeReader.Result()
            let took = seconds(runs: 1) { result = ClaudeReader.read(roots, cache: cache, events: events, now: now) }
            return (result.sessions, took, ClaudeReader.opened.map { ($0 as NSString).lastPathComponent }, ClaudeReader.asked, ClaudeReader.listed)
        }
        func whole() -> [AgentSession] { ClaudeReader.read(roots).sessions }
        func has(_ sessions: [AgentSession], _ id: String) -> Bool { sessions.contains { $0.ids.contains(id) } }

        // One transcript of 1,200 is written to.
        let busy = transcript(7, 2)
        append(line("fixture-7-2", "/fixture/work-7"), to: busy)
        let one = read(heard(busy))
        expect(one.opened == [busy.lastPathComponent] && one.asked == 1 && one.listed == 0,
               "after one transcript of 1,200 is written to, a read that follows the event opens that file, asks 1 file its time and lists no folder (opened \(one.opened.count), asked \(one.asked), listed \(one.listed))")
        expect(one.sessions.count == 1_200 && one.sessions == whole(),
               String(format: "and finds the sessions a read of everything finds (%.1f ms; everything again %.0f ms)", one.seconds * 1000, warm * 1000))

        // What Claude Code writes most: a subagent's transcript, three folders down, and files that are no session's.
        let deep = project(7).appendingPathComponent("fixture-7-2/subagents/agent-1.jsonl")
        try? fm.createDirectory(at: deep.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? line("agent-1", "/fixture/work-7").write(to: deep, atomically: false, encoding: .utf8)
        let other = project(7).appendingPathComponent("fixture-7-2/tool-results/1.txt")
        let unread = read(heard(deep, other, roots.sessions.appendingPathComponent("notes.txt")))
        expect(unread.opened.isEmpty && unread.asked == 0 && unread.listed == 0 && unread.sessions == one.sessions,
               "files below where sessions are kept, or not named as one, are not asked or opened (asked \(unread.asked))")

        // New: a transcript in a folder there already, a project folder with one, a desktop file, a terminal session.
        let added = project(7).appendingPathComponent("fixture-new.jsonl")
        try? line("fixture-new", "/fixture/work-7").write(to: added, atomically: false, encoding: .utf8)
        let folder = roots.projects.appendingPathComponent("-fixture-new-folder", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? line("fixture-new-folder", "/fixture/new").write(to: folder.appendingPathComponent("fixture-new-folder.jsonl"), atomically: false, encoding: .utf8)
        let desk = roots.desktop.appendingPathComponent("a/c/local_new.json")
        try? fm.createDirectory(at: desk.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? #"{"sessionId":"desk-new","cwd":"/fixture/desk-new","title":"Fixture: new desk"}"#.write(to: desk, atomically: false, encoding: .utf8)
        // A process of our own to be the terminal session, so that it can end with its file as it was.
        let terminal = Process()
        terminal.executableURL = URL(fileURLWithPath: "/bin/sleep")
        terminal.arguments = ["60"]
        try? terminal.run()
        let pidFile = roots.sessions.appendingPathComponent("\(terminal.processIdentifier).json")
        try? #"{"pid":\#(terminal.processIdentifier),"sessionId":"cli-new","cwd":"/fixture/cli-new","status":"busy"}"#.write(to: pidFile, atomically: false, encoding: .utf8)
        // The folder's own event names the folder, and the file in it has one too; the desktop file's folder likewise.
        let more = read(heard(added, folder, folder.appendingPathComponent("fixture-new-folder.jsonl"), desk.deletingLastPathComponent(), desk, pidFile))
        expect(has(more.sessions, "fixture-new") && has(more.sessions, "fixture-new-folder") && has(more.sessions, "desk-new")
               && more.sessions.first { $0.ids.contains("cli-new") }?.status == .working && more.sessions.count == 1_204 && more.sessions == whole(),
               "a new transcript, a new project folder, a new desktop file and a new terminal session show up (\(more.sessions.count) sessions)")
        expect(more.opened.count == 4 && more.asked == 8 && more.listed == 2, "and cost their own four files and two folders (opened \(more.opened.count), asked \(more.asked), listed \(more.listed))")

        // The terminal session's process ends; its file does not change and no event comes.
        terminal.terminate()
        terminal.waitUntilExit()
        let ended = read(ClaudeReader.Events())
        expect(ended.sessions.first { $0.ids.contains("cli-new") }?.running == false && ended.asked == 0 && ended.opened.isEmpty,
               "a terminal session whose process ended is not running at the next read, with no file asked (asked \(ended.asked))")

        // Gone: a file removed, a file renamed, a folder renamed (its files have no event of their own), a folder moved away.
        try? fm.removeItem(at: added)
        let renamed = project(8).appendingPathComponent("fixture-renamed.jsonl")
        try? fm.moveItem(at: transcript(8, 0), to: renamed)
        let moved = roots.projects.appendingPathComponent("-fixture-moved", isDirectory: true)
        try? fm.moveItem(at: project(9), to: moved)
        try? fm.moveItem(at: project(10), to: base.appendingPathComponent("moved-away", isDirectory: true))
        try? fm.removeItem(at: pidFile)
        let fewer = read(heard(added, transcript(8, 0), renamed, project(9), moved, project(10), pidFile))
        // (The desktop file of the folder moved away is left, and is a session by itself: three fewer, not four.)
        expect(!has(fewer.sessions, "fixture-new") && !has(fewer.sessions, "fixture-8-0") && has(fewer.sessions, "fixture-renamed") && has(fewer.sessions, "fixture-9-3")
               && !has(fewer.sessions, "fixture-10-1") && !has(fewer.sessions, "cli-new") && fewer.sessions.count == 1_199 && fewer.sessions == whole(),
               "a removed file, a renamed file, a renamed folder and a folder moved away are followed (\(fewer.sessions.count) sessions)")
        expect(fewer.opened.count == 5 && fewer.asked == 11 && fewer.listed == 1,
               "and cost the renamed file and the four under the folder's new name (opened \(fewer.opened.count), asked \(fewer.asked), listed \(fewer.listed))")

        // A transcript renamed in letter case only. Where the volume does not tell case apart the old name still
        // answers, and the event names both: it was two sessions until everything was read. (Where the volume does
        // tell them apart this is a plain rename.)
        let lower = transcript(14, 0), upper = project(14).appendingPathComponent("FIXTURE-14-0.jsonl")
        let moved14 = rename(lower.path, upper.path) == 0
        let blind = fm.fileExists(atPath: lower.path)
        let recased = read(heard(lower, upper))
        expect(moved14 && has(recased.sessions, "FIXTURE-14-0") && !has(recased.sessions, "fixture-14-0") && recased.sessions.count == fewer.sessions.count
               && recased.sessions == whole() && recased.asked == 2 && recased.listed == 0,
               "a transcript renamed in letter case only is one session, by its new name (\(recased.sessions.count) sessions, asked \(recased.asked); this volume \(blind ? "does not tell" : "tells") case apart)")

        // A transcript written anew and moved over the old one under a name that differs in case: the volume keeps
        // the old name and the event names the new, which no item has. It is read all the same, by the name it has.
        // (Where the volume tells case apart this would be one more file, and the counts below would not hold.)
        if blind {
            let anew = project(15).appendingPathComponent("fixture-15-0.tmp"), shouted = project(15).appendingPathComponent("FIXTURE-15-0.jsonl")
            try? line("fixture-15-0-anew", "/fixture/work-15").write(to: anew, atomically: false, encoding: .utf8)
            let over = rename(anew.path, shouted.path) == 0
            let replaced = read(heard(shouted))
            expect(over && replaced.opened == ["fixture-15-0.jsonl"] && replaced.sessions == whole() && replaced.asked == 1 && replaced.listed == 0,
                   "a transcript replaced under a name that differs in case only is read by the name it has (asked \(replaced.asked), opened \(replaced.opened.count))")
        }

        // A transcript grows old: no event, and no file asked.
        let old = transcript(11, 0)
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-ClaudeReader.window + 30)], ofItemAtPath: old.path)
        let young = read(heard(old))
        let aged = read(ClaudeReader.Events(), now: Date().addingTimeInterval(60))
        expect(has(young.sessions, "fixture-11-0") && !has(aged.sessions, "fixture-11-0") && aged.sessions.count == young.sessions.count - 1 && aged.asked == 0,
               "a transcript that passes out of the 30 days leaves at the next read, with no event and no file asked")
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: old.path)
        _ = read(heard(old))

        // When the events cannot be gone by, everything is read.
        let files = 1_230 + 3 - 1 - 4   // the 1,230 written first, the three added that are left, less one removed and a folder of four
        append(line("fixture-12-0", "/fixture/work-12"), to: transcript(12, 0))   // changed, and named by no event
        let dropped = read(ClaudeReader.Events(everything: true))
        expect(dropped.asked == files && dropped.listed > 300 && dropped.opened == [transcript(12, 0).lastPathComponent],
               "events that say some were dropped give a read of everything (asked \(dropped.asked) of \(files), listed \(dropped.listed))")
        append(line("fixture-12-1", "/fixture/work-12"), to: transcript(12, 1))
        let elsewhere = read(ClaudeReader.Events(paths: ["/fixture/not/under/a/root.jsonl"]))
        expect(elsewhere.asked == files && elsewhere.opened == [transcript(12, 1).lastPathComponent], "an event under none of the roots gives a read of everything (asked \(elsewhere.asked))")
        append(line("fixture-12-2", "/fixture/work-12"), to: transcript(12, 2))
        let rootItself = read(heard(roots.projects))
        expect(rootItself.asked >= files && rootItself.opened == [transcript(12, 2).lastPathComponent], "an event for the folder of project folders itself gives a read of everything (asked \(rootItself.asked))")
        append(line("fixture-12-3", "/fixture/work-12"), to: transcript(12, 3))
        let quiet = read(ClaudeReader.Events())
        let late = read(ClaudeReader.Events(), now: Date().addingTimeInterval(ClaudeReader.everythingAfter + 1))
        expect(quiet.asked == 0 && late.asked == files && late.opened == [transcript(12, 3).lastPathComponent],
               "everything is read again \(Int(ClaudeReader.everythingAfter)) s after it last was, and not before (asked \(quiet.asked), then \(late.asked))")

        _ = read(ClaudeReader.Events(everything: true))   // everything was "last read" in that future: read it now, so the reads below follow

        // What the watcher hears: paths to follow, or word that only everything will do.
        var hearing = ClaudeReader.Events()
        hearing.hear(["/a", "/b"], [0, 0])
        let plain = hearing.paths == ["/a", "/b"] && !hearing.everything
        var distrusted = 0
        for flag in [kFSEventStreamEventFlagMustScanSubDirs, kFSEventStreamEventFlagUserDropped, kFSEventStreamEventFlagKernelDropped,
                     kFSEventStreamEventFlagEventIdsWrapped, kFSEventStreamEventFlagRootChanged, kFSEventStreamEventFlagMount, kFSEventStreamEventFlagUnmount] {
            var e = ClaudeReader.Events(paths: ["/kept"])
            e.hear(["/a", "/b"], [0, FSEventStreamEventFlags(flag)])
            if e.everything && e.paths.isEmpty { distrusted += 1 }
        }
        var odd = ClaudeReader.Events(), unnamed = ClaudeReader.Events(), many = ClaudeReader.Events(), after = ClaudeReader.Events(everything: true)
        odd.hear(["/a", "/b"], [0])
        unnamed.hear(nil, [0])
        many.hear((0...ClaudeReader.Events.most).map { "/p\($0)" }, Array(repeating: 0, count: ClaudeReader.Events.most + 1))
        after.hear(["/a"], [0])
        expect(plain && distrusted == 7, "the watcher keeps the paths it is told, and none once a flag says some were dropped, joined or a root moved (\(distrusted) of 7 flags)")
        expect(odd.everything && unnamed.everything && many.everything && many.paths.isEmpty && after.everything && after.paths.isEmpty,
               "paths without their flags, paths that are not strings and more than \(ClaudeReader.Events.most) paths all ask for everything, and stay asking")

        // A session's folder is a symlink that is then pointed elsewhere: resolved once, and again when everything is read.
        let first = base.appendingPathComponent("target-a", isDirectory: true), second = base.appendingPathComponent("target-b", isDirectory: true)
        let link = base.appendingPathComponent("link")
        for target in [first, second] { try? fm.createDirectory(at: target, withIntermediateDirectories: true) }
        try? fm.createSymbolicLink(at: link, withDestinationURL: first)
        let linked = project(13).appendingPathComponent("fixture-linked.jsonl")
        try? line("fixture-linked", link.path).write(to: linked, atomically: false, encoding: .utf8)
        let follows = read(heard(linked))
        let before = follows.sessions.first { $0.ids.contains("fixture-linked") }?.folder
        try? fm.removeItem(at: link)
        try? fm.createSymbolicLink(at: link, withDestinationURL: second)
        let afterLink = read(ClaudeReader.Events(everything: true)).sessions.first { $0.ids.contains("fixture-linked") }?.folder
        expect(follows.asked <= 2, "that read followed its event (asked \(follows.asked))")
        expect(before?.lastPathComponent == "target-a" && afterLink?.lastPathComponent == "target-b",
               "a session's folder named through a symlink is where the link leads, and where it leads now once everything is read (\(before?.lastPathComponent ?? "?"), then \(afterLink?.lastPathComponent ?? "?"))")

        // A session written before its folder is made (through the link): where the folder is, once it is there,
        // at the next read and not at the next read of everything.
        let early = project(13).appendingPathComponent("fixture-early.jsonl")
        try? line("fixture-early", link.path + "/made-later").write(to: early, atomically: false, encoding: .utf8)
        let unmade = read(heard(early)).sessions.first { $0.ids.contains("fixture-early") }?.folder
        try? fm.createDirectory(at: second.appendingPathComponent("made-later", isDirectory: true), withIntermediateDirectories: true)
        let madeRead = read(ClaudeReader.Events())
        let made = madeRead.sessions.first { $0.ids.contains("fixture-early") }?.folder
        expect(unmade != nil && made?.path == second.appendingPathComponent("made-later").path && madeRead.asked == 0,
               "a session's folder that was not there is found where it is once it is made, with no file asked (\(made?.path.hasSuffix("target-b/made-later") == true ? "under the link's target" : made?.lastPathComponent ?? "?"))")

        // A root that was not there when everything was read: found when it is.
        let late2 = base.appendingPathComponent("second", isDirectory: true)
        let partial = ClaudeRoots(sessions: late2.appendingPathComponent("sessions", isDirectory: true), desktop: late2.appendingPathComponent("desktop", isDirectory: true),
                                  projects: late2.appendingPathComponent("projects", isDirectory: true))
        let only = partial.projects.appendingPathComponent("-fixture-only/fixture-only.jsonl")
        try? fm.createDirectory(at: only.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? line("fixture-only", "/fixture/only").write(to: only, atomically: false, encoding: .utf8)
        let own = ClaudeReader.Cache()
        let alone = ClaudeReader.read(partial, cache: own)
        append(line("fixture-only", "/fixture/only"), to: only)
        ClaudeReader.resetOpened()
        let still = ClaudeReader.read(partial, cache: own, events: heard(only))
        let followed = ClaudeReader.asked == 1 && ClaudeReader.listed == 0
        try? fm.createDirectory(at: partial.desktop, withIntermediateDirectories: true)
        try? #"{"sessionId":"desk-late","cwd":"/fixture/desk-late","title":"Fixture: late desk"}"#.write(to: partial.desktop.appendingPathComponent("local_late.json"), atomically: false, encoding: .utf8)
        let found = ClaudeReader.read(partial, cache: own, events: ClaudeReader.Events())
        expect(alone.sessions.count == 1 && still.sessions.count == 1 && followed && has(found.sessions, "desk-late"),
               "with two roots missing a read still follows events, and a root made later is read when it appears (\(found.sessions.count) sessions)")
        // The roots are not the ones the cache last read: everything, of the new ones.
        let swapped = ClaudeReader.read(roots, cache: own, events: ClaudeReader.Events())
        expect(swapped.sessions == whole(), "a cache that last read other roots reads everything of these")
    }

    /// The join as it was: every record against every group. What `ClaudeReader.group` must agree with.
    static func plain(_ records: [Record]) -> [Record] {
        var groups: [Record] = []
        for r in records {
            if let i = groups.firstIndex(where: { !$0.ids.isDisjoint(with: r.ids) }) {
                groups[i] = ClaudeReader.merge(groups[i], r)
                var j = i + 1
                while j < groups.count {
                    if !groups[i].ids.isDisjoint(with: groups[j].ids) { groups[i] = ClaudeReader.merge(groups[i], groups[j]); groups.remove(at: j) } else { j += 1 }
                }
            } else {
                groups.append(r)
            }
        }
        return groups
    }

    /// The same groups in the same order, and the same sessions out of them (which fields won a merge shows there).
    private static func same(_ a: [Record], _ b: [Record]) -> Bool {
        a.map(\.ids) == b.map(\.ids) && a.map(\.pidName) == b.map(\.pidName) && a.map(\.busy) == b.map(\.busy)
            && ClaudeReader.sessions(of: a) == ClaudeReader.sessions(of: b)
    }

    /// `count` records with one to three ids each out of `ids`, and fields that differ, so that an order of merging
    /// other than the plain join's gives another title, branch or date.
    private static func made(count: Int, ids: Int, _ random: inout Random) -> [Record] {
        (0..<count).map { n in
            var r = Record()
            for _ in 0..<random.below(4) { r.ids.insert("id-\(random.below(ids))") }
            r.folder = random.below(8) == 0 ? nil : "/fixture/w\(random.below(6))"
            r.repository = random.below(3) == 0 ? "/fixture/main\(random.below(3))" : nil
            r.title = random.below(2) == 0 ? "title \(n)" : nil
            r.pidName = random.below(3) == 0 ? "name \(n)" : nil
            r.branch = random.below(2) == 0 ? "branch-\(n)" : nil
            r.summary = random.below(3) == 0 ? "summary \(n)" : nil
            r.date = random.below(4) == 0 ? nil : Date(timeIntervalSince1970: 1_700_000_000 + Double(random.below(100_000)))
            r.busy = random.below(3) == 0
            r.waiting = random.below(4) == 0
            r.alive = random.below(3) == 0
            r.archived = random.below(6) == 0
            r.fromDesktop = random.below(3) == 0
            if random.below(4) == 0, let u = URL(string: "https://example.invalid/pull/\(random.below(5))") {
                r.prs = [u]
                r.prInfo[u] = (random.below(2) == 0 ? .open : nil, random.below(2) == 0 ? "pr-\(n)" : nil)
            }
            return r
        }
    }

    /// The shortest of a few runs, in seconds: the machine's other work lengthens a run and never shortens one.
    private static func seconds(runs: Int = 5, _ body: () -> Void) -> Double {
        var best = Double.infinity
        for _ in 0..<runs {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
        }
        return best
    }

    /// The same numbers at every run (SplitMix64), so a failure can be met again.
    struct Random {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func below(_ n: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(max(n, 1)))
        }
    }
}
