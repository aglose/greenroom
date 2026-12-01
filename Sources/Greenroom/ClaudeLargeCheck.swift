import Foundation

/// The step of `Greenroom --claude-scale-check` for transcripts of the size real ones are. The other steps' made-up
/// transcripts are a line of a few hundred bytes each, and a read of 1,200 of them showed nothing of what a read of
/// real ones cost: Claude Code's are 1.6 MB at the median and 171 MB at the largest, with lines of several MB, and a
/// first read of 1,400 of them held 350 MB at once. Checks that the lines taken from a transcript's two ends are the
/// ones the plain way gives (the first 64 KB and the last 32 KB read whole, each line copied, kept here to compare
/// with), on the sizes where they could differ and on files made up at random; that a transcript of 50 MB gives its
/// session for 40,000 bytes read; that the summary is of the last line that gives one; and that reading 400
/// transcripts of 100 KB leaves no more memory held when it ends than what it keeps, measured and not timed. Files
/// are written under the check's temporary folder, which it removes.
extension ClaudeScaleCheck {
    static func largeTranscripts(in base: URL, _ expect: (Bool, String) -> Void) {
        let fm = FileManager.default
        let top = base.appendingPathComponent("large", isDirectory: true)
        func roots(_ name: String) -> ClaudeRoots {
            let at = top.appendingPathComponent(name, isDirectory: true)
            return ClaudeRoots(sessions: at.appendingPathComponent("sessions", isDirectory: true), desktop: at.appendingPathComponent("desktop", isDirectory: true),
                               projects: at.appendingPathComponent("projects", isDirectory: true))
        }
        func write(_ data: Data, _ file: URL) {
            try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file)
        }
        /// A line of a transcript, as Claude Code writes one, with `text` for what was said.
        func line(_ type: String, _ id: String, _ text: String, branch: String = "feat-large", more: String = "") -> String {
            #"{"parentUuid":null,"isSidechain":false,"cwd":"/fixture/\#(id)","sessionId":"\#(id)","version":"0.0.0","gitBranch":"\#(branch)","type":"\#(type)","#
                + more + #""message":{"role":"\#(type)","content":"\#(text)"}}"# + "\n"
        }
        let filler = String(repeating: "Fixture text, made up for a check: caf\u{E9}, na\u{EF}ve, \u{2014} and so on. ", count: 30)   // 1.7 KB

        // 1. The same lines as the plain way, where the two could differ.
        var shapes: [(name: String, bytes: Data)] = []
        func shape(_ name: String, _ parts: [(byte: UInt8, count: Int)]) {
            var d = Data()
            for part in parts { d.append(Data(repeating: part.byte, count: part.count)) }
            shapes.append((name, d))
        }
        let a = UInt8(ascii: "a"), b = UInt8(ascii: "b"), nl = UInt8(10)
        let first = ClaudeReader.headFirst, most = ClaudeReader.headMost, tail = 32_768
        shape("empty", [])
        shape("one byte", [(a, 1)])
        shape("only line ends", [(nl, 9)])
        shape("only line ends, long", [(nl, most + 500)])
        shape("no line end", [(a, 300)])
        shape("no line end, long", [(a, most + tail + 77)])
        shape("blank lines first", [(nl, 3), (a, 40), (nl, 2), (b, 40), (nl, 1)])
        shape("blank lines past the first piece", [(nl, first + 10), (a, 40), (nl, 1), (b, most + tail), (nl, 1)])
        for at in [first - 1, first, first + 1] { shape("first line ends at \(at)", [(a, at), (nl, 1), (b, most + tail), (nl, 1), (a, 20), (nl, 1)]) }
        for at in [most - 1, most, most + 1] { shape("first line ends at \(at)", [(a, at), (nl, 1), (b, tail + 50), (nl, 1), (a, 20), (nl, 1)]) }
        for size in [most - 1, most, most + 1] { shape("\(size) bytes in all", [(a, 100), (nl, 1), (b, size - 202), (nl, 1), (a, 99), (nl, 1)]) }
        for before in [tail - 1, tail, tail + 1] { shape("a line begins \(before) from the end", [(a, 100), (nl, 1), (b, most + 300), (nl, 1), (a, before - 1), (nl, 1)]) }
        shape("the end is one long line", [(a, 100), (nl, 1), (b, 3 * tail), (nl, 1)])
        shape("the end is not ended", [(a, 100), (nl, 1), (b, most + 300), (nl, 1), (a, 500), (nl, 1), (b, 500)])
        shape("carriage returns", [(a, 100), (13, 1), (nl, 1), (b, most + 300), (13, 1), (nl, 1), (a, 500), (13, 1), (nl, 1)])
        var random = Random(seed: 20_261_201)
        for n in 0..<120 {
            // Lines of every length that matters, blank ones among them, to a size on either side of each limit.
            var d = Data()
            let size = [900, first + 300, most - 2_000, most + 2_000, most + tail + 5_000, 260_000][random.below(6)] + random.below(1_500)
            while d.count < size {
                let length = [0, 0, 1, 80, 700, 5_000, 9_000, 40_000, 70_000][random.below(9)]
                d.append(Data(repeating: UInt8(ascii: "a") + UInt8(random.below(26)), count: length == 0 ? 0 : length + random.below(64)))
                d.append(nl)
            }
            if random.below(4) == 0 { d.removeLast() }
            shapes.append(("random \(n)", d))
        }
        var differing: [String] = []
        for (n, made) in shapes.enumerated() {
            let file = top.appendingPathComponent("shapes/\(n).jsonl")
            write(made.bytes, file)
            let now = ClaudeReader.edges(of: file), was = plainEdges(of: file)
            if now.first != was.first || now.last != was.last { differing.append(made.name) }
        }
        expect(differing.isEmpty, "\(shapes.count) made-up files give the first line and the last lines they gave when 64 KB and 32 KB were read whole (\(differing.isEmpty ? "none differ" : differing.prefix(4).joined(separator: ", ")))")

        // 2. One transcript of 50 MB: usual lines, three of 3 MB, then a title, a pull request and what was asked last.
        let big = roots("big")
        let bigFile = big.projects.appendingPathComponent("-fixture-big/fixture-big.jsonl")
        try? fm.createDirectory(at: bigFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: bigFile.path, contents: nil)
        var bigSize = 0
        if let h = try? FileHandle(forWritingTo: bigFile) {
            func put(_ text: String) { let d = Data(text.utf8); bigSize += d.count; try? h.write(contentsOf: d) }
            put(line("user", "fixture-big", "Fixture: the first thing asked", branch: "feat-first"))
            let usual = String(repeating: line("assistant", "fixture-big", filler), count: 500)   // about 1 MB
            let long = line("user", "fixture-big", String(repeating: filler, count: 1_800))        // about 3 MB
            for n in 0..<40 {
                put(usual)
                if n % 15 == 5 { put(long) }
            }
            put(#"{"type":"custom-title","customTitle":"Fixture: a large one","sessionId":"fixture-big"}"# + "\n")
            put(#"{"type":"pr-link","sessionId":"fixture-big","prUrl":"https://example.invalid/fixture/pull/7"}"# + "\n")
            put(line("user", "fixture-big", "Fixture: the last thing asked"))
            for _ in 0..<4 { put(line("assistant", "fixture-big", filler)) }
            try? h.close()
        }
        ClaudeReader.resetOpened()
        let one = ClaudeReader.read(big).sessions
        let read = ClaudeReader.bytesRead
        let found = one.first
        expect(bigSize > 50_000_000 && one.count == 1 && found?.folder.path == "/fixture/fixture-big" && found?.title == "Fixture: a large one" && found?.branch == "feat-large"
               && found?.pullRequests.map(\.absoluteString) == ["https://example.invalid/fixture/pull/7"] && found?.summary == "Fixture: the last thing asked",
               "a transcript of \(bigSize / 1_000_000) MB with lines of 3 MB gives its session: folder, title, branch, pull request and what was asked last (\(found?.title ?? "none"))")
        expect(read > 0 && read <= 40_000, "and \(read) bytes of it are read (at most 40,000: its first \(first / 1024) KB and its last \(tail / 1024) KB)")

        // 3. Which line the summary is of: the last the person wrote that gives one.
        let said = roots("said")
        func transcript(_ id: String, _ lines: [String]) { write(Data(lines.joined().utf8), said.projects.appendingPathComponent("-fixture-said/\(id).jsonl")) }
        let result = #""message":{"role":"user","content":[{"type":"tool_result","content":"Fixture: a tool's answer"}]}}"#
        transcript("said-last", [line("user", "said-last", "Fixture: first"), line("assistant", "said-last", "Fixture: answer"), line("user", "said-last", "Fixture: second")])
        transcript("said-before-tool", [line("user", "said-before-tool", "Fixture: asked"), #"{"type":"user","cwd":"/fixture/said-before-tool","# + result + "\n"])
        transcript("said-before-meta", [line("user", "said-before-meta", "Fixture: asked"), line("user", "said-before-meta", "Fixture: not the person's", more: #""isMeta":true,"#)])
        transcript("said-before-tag", [line("user", "said-before-tag", "Fixture: asked"), line("user", "said-before-tag", "<fixture-tag>")])
        transcript("said-nothing", [line("assistant", "said-nothing", "Fixture: answer")])
        let summaries = Dictionary(ClaudeReader.read(said).sessions.map { ($0.folder.lastPathComponent, $0.summary ?? "none") }, uniquingKeysWith: { first, _ in first })
        expect(summaries == ["said-last": "Fixture: second", "said-before-tool": "Fixture: asked", "said-before-meta": "Fixture: asked", "said-before-tag": "Fixture: asked", "said-nothing": "none"],
               "the summary is of the last line the person wrote, past a tool's answer, a line that is not theirs and one that is only a tag (\(summaries.sorted { $0.key < $1.key }.map(\.value).joined(separator: ", ")))")

        // 4. Memory: 400 transcripts of 100 KB, read as a first read reads them, one after another in one go. What
        // Foundation makes for each must be given back before the next, or it is all held until the read's block
        // ends: the footprint when the read ends says which, on any Mac.
        let many = roots("many")
        let body = Data(String(repeating: line("assistant", "fixture-many", filler), count: 50).utf8)   // about 100 KB
        for n in 0..<400 {
            var d = Data(line("user", "fixture-many-\(n)", "Fixture: asked of \(n)").utf8)
            d.append(body)
            write(d, many.projects.appendingPathComponent("-fixture-many-\(n % 40)/fixture-many-\(n).jsonl"))
        }
        let before = PerfCheck.footprintMB()
        ClaudeReader.resetOpened()
        let all = ClaudeReader.read(many, cache: ClaudeReader.Cache()).sessions
        let grew = PerfCheck.footprintMB() - before
        let each = ClaudeReader.bytesRead / 400
        expect(all.count == 400 && each > 0 && each <= 40_000, "400 transcripts of \(body.count / 1000) KB are 400 sessions for \(each) bytes read of each (at most 40,000)")
        expect(grew <= Self.heldBudgetMB, String(format: "and reading them leaves %.1f MB more held when it ends (at most %.0f; it was 64 MB when nothing was given back until the end)", max(grew, 0), Self.heldBudgetMB))
    }

    /// How much the footprint may have grown when a read of 400 transcripts of 100 KB ends. What is kept of them is
    /// well under 1 MB; the rest is room the allocator has not given back.
    static let heldBudgetMB = 16.0

    /// The edges of a transcript as they were read: the first 64 KB whole for the first line, the last 32 KB whole
    /// for the last lines, each line a copy. What `ClaudeReader.edges` must agree with.
    static func plainEdges(of file: URL, tail: Int = 32_768) -> (first: Data?, last: [Data]) {
        guard let h = try? FileHandle(forReadingFrom: file) else { return (nil, []) }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 65_536), !head.isEmpty else { return (nil, []) }
        let first = head.split(separator: 10, maxSplits: 1, omittingEmptySubsequences: true).first.map { Data($0) }
        let size = (try? h.seekToEnd()) ?? 0
        var last: [Data] = []
        if size <= UInt64(head.count) {
            last = Array(head.split(separator: 10, omittingEmptySubsequences: true).dropFirst().map { Data($0) })
        } else {
            let from = size > UInt64(tail) ? size - UInt64(tail) : 0
            try? h.seek(toOffset: from)
            if let t = try? h.readToEnd() {
                var lines = t.split(separator: 10, omittingEmptySubsequences: true).map { Data($0) }
                if from > 0, !lines.isEmpty { lines.removeFirst() }
                last = lines
            }
        }
        return (first, last)
    }
}
