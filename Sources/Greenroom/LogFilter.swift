import Foundation

/// What the `logs` tool keeps of the lines it read and how much of each it answers. `filter` alone matched long
/// network-body lines that happened to contain the word and answered 25 of them (about 6 KB) when the agent wanted one
/// lifecycle line, and an agent that wanted one id out of a URL piped the CLI through `grep -o` (issue #198): so a
/// regex whose match or capture group can be the whole answer, a tag, a minimum level, and lines cut short by default.
///
/// The engine writes android.util.Log's lines as `W/Tag: message` (one letter of VDIWEFA, a slash, the tag up to the
/// first `: `); its own lines (`[apksim] ...`, a JVM's `INFO: ...`) have no level. A line that starts with a space or a
/// tab (a stack trace's `\tat ...`) goes with the line before it: for `tag` and `level`, and as one entry for `last`.
/// Each call starts afresh, so a trace's lines read by the next call than its first line have no tag of their own.
struct LogFilter {
    struct Failure: Error { let message: String }

    static let levels = Array("VDIWEFA")
    static let words: [String: Character] = ["verbose": "V", "debug": "D", "info": "I", "warn": "W", "warning": "W",
                                             "error": "E", "fatal": "F", "assert": "A"]
    /// Each line is cut at this many characters unless `full` is given.
    static let cut = 300
    /// How long `match` may take over one call's lines: it runs on the simulator's lane, which a pattern that
    /// backtracks without end (`(a+)+$` on a long body) would hold for every other call to that simulator.
    static let budget: TimeInterval = 2

    var contains: String?
    var match: NSRegularExpression?
    /// Answer only the match (0) or this capture group of it, not the whole line.
    var group: Int?
    var tag: String?
    /// The lowest level kept: W keeps W, E, F and A.
    var level: Character?
    var lines = 60
    var last = false
    var full = false

    init() {}

    init(_ args: [String: Any]) throws {
        if let f = args["filter"] as? String, !f.isEmpty { contains = f }
        if let m = args["match"] as? String, !m.isEmpty {
            do { match = try NSRegularExpression(pattern: m) } catch { throw Failure(message: "match is not a regular expression: \(m)") }
        }
        if let g = args["group"] as? Int {
            guard let match else { throw Failure(message: "group needs match") }
            guard g >= 0, g <= match.numberOfCaptureGroups else {
                throw Failure(message: "group \(g): match has \(match.numberOfCaptureGroups) capture group\(match.numberOfCaptureGroups == 1 ? "" : "s") (0 is the whole match)")
            }
            group = g
        }
        if let t = args["tag"] as? String, !t.isEmpty { tag = t }
        if let l = args["level"] as? String, !l.isEmpty {
            let u = l.uppercased()
            if u.count == 1, let c = u.first, Self.levels.contains(c) { level = c }
            else if let c = Self.words[l.lowercased()] { level = c }
            else { throw Failure(message: "level is one of V, D, I, W, E, F, A (or verbose, debug, info, warning, error, fatal, assert), not \(l)") }
        }
        lines = min(max(args["lines"] as? Int ?? 60, 1), 500)
        last = args["last"] as? Bool ?? false
        full = args["full"] as? Bool ?? false
    }

    /// A line's level and tag, when it is android.util.Log's.
    static func parse(_ line: Substring) -> (level: Character, tag: Substring)? {
        guard line.count > 2, let first = line.first, levels.contains(first),
              line[line.index(after: line.startIndex)] == "/" else { return nil }
        let rest = line.dropFirst(2)
        guard let colon = rest.range(of: ": ") ?? (rest.hasSuffix(":") ? rest.index(before: rest.endIndex)..<rest.endIndex : nil) else { return nil }
        return (first, rest[..<colon.lowerBound])
    }

    /// What is answered of the text read since the last call (the engine's echo of each command already dropped).
    func answer(_ text: String) -> String {
        // An entry is a line and the lines that go with it (a stack trace); each kept line keeps where its hit is, to cut around it.
        var entries: [[(line: String, hit: Int?)]] = []
        var previous: (level: Character, tag: Substring)?
        var keptPrevious = false
        let deadline = Date().addingTimeInterval(Self.budget)
        var stopped = false
        for line in text.split(separator: "\n") {
            let continues = line.first == " " || line.first == "\t"
            let parsed: (level: Character, tag: Substring)?
            if continues { parsed = previous } else { parsed = Self.parse(line); previous = parsed }
            let joins = continues && keptPrevious
            func keep(_ s: String, _ hit: Int?) {
                if joins && group == nil && !entries.isEmpty { entries[entries.count - 1].append((s, hit)) } else { entries.append([(s, hit)]) }
            }
            keptPrevious = false
            if let tag, parsed?.tag != Substring(tag) { continue }
            if let level, (parsed.flatMap { Self.levels.firstIndex(of: $0.level) } ?? -1) < Self.levels.firstIndex(of: level)! { continue }
            var hit: Int?
            if let contains {
                guard let r = line.range(of: contains, options: .caseInsensitive, locale: .current) else { continue }
                hit = line.distance(from: line.startIndex, to: r.lowerBound)
            }
            if let match {
                if stopped { continue }
                let s = String(line), ns = s as NSString
                var found: [NSTextCheckingResult] = []
                match.enumerateMatches(in: s, options: .reportProgress, range: NSRange(location: 0, length: ns.length)) { m, _, stop in
                    if let m { found.append(m) }
                    if Date() > deadline { stopped = true; stop.pointee = true }
                }
                if stopped { continue }
                if found.isEmpty { continue }
                if let group {
                    // Like grep -o: each match of the line on a line of its own; one whose group took no part, or is empty, is left out.
                    for m in found where m.range(at: group).location != NSNotFound && m.range(at: group).length > 0 {
                        keep(ns.substring(with: m.range(at: group)), nil)
                    }
                    continue
                }
                hit = hit ?? ns.substring(to: found[0].range.location).count
            }
            keep(String(line), hit)
            keptPrevious = true
        }
        if last { entries = Array(entries.suffix(1)) }
        let kept = entries.flatMap { $0 }
        let note = stopped ? ["(match took over \(Int(Self.budget)) s and was stopped: the lines after are left out; a pattern that backtracks less, or tag or filter first, is faster)"] : []
        if kept.isEmpty { return (note + ["no new log lines" + (contains != nil || match != nil || tag != nil || level != nil ? " that match" : "")]).joined(separator: "\n") }
        let dropped = max(kept.count - lines, 0)
        var cut = 0
        let shown = kept.suffix(lines).map { k -> String in
            let l = k.line
            guard !full, l.count > Self.cut else { return l }
            cut += 1
            // A hit past the cut is kept in view: the line's start (its tag), then the stretch around the hit.
            if let hit = k.hit, hit > Self.cut - 60 {
                let head = 100, from = hit - 40, length = Self.cut - head
                let start = l.index(l.startIndex, offsetBy: from), end = l.index(start, offsetBy: length, limitedBy: l.endIndex) ?? l.endIndex
                let after = l.distance(from: end, to: l.endIndex)
                return String(l.prefix(head)) + " … " + String(l[start..<end]) + (after > 0 ? "… (+\(after))" : "")
            }
            return String(l.prefix(Self.cut)) + "… (+\(l.count - Self.cut))"
        }
        var head = note
        if dropped > 0 { head.append("(\(dropped) earlier lines left out)") }
        if cut > 0 { head.append("(\(cut == 1 ? "a line" : "\(cut) lines") cut at \(Self.cut) characters: full answers them whole)") }
        return (head + shown).joined(separator: "\n")
    }
}
