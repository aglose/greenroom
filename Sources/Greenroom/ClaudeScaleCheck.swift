import Foundation

/// `Greenroom --claude-scale-check`: what reading Claude Code's sessions costs as they grow in number. A read follows
/// every write Claude Code makes, so a cost that grows with the square of the sessions is a processor held busy by an
/// idle app. Checks that the join gives the same sessions as the plain one it replaced (every record against every
/// group, kept here to compare with), on records made up at random and on the cases that matter; that four times the
/// records take about four times as long and not sixteen; and that a second read of 1,200 made-up transcripts opens
/// none of them and stays short. Files are written to a temporary folder and removed; the real `~/.claude` is never
/// read. No window, no engine. One `[greenroom] claude-scale: ok|FAIL ...` line per step; exits 0 or 1.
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
        defer { try? fm.removeItem(at: base) }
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

        print(ok ? "[greenroom] claude-scale: all ok" : "[greenroom] claude-scale: FAILED")
        exit(ok ? 0 : 1)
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
    private struct Random {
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
