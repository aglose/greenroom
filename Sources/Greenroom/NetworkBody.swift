import Foundation

/// One body of an exchange as the `network` tool answers it: JSON pretty-printed, text as it is, binary as its size.
struct NetworkBody {
    var data: Data
    /// Whether the engine kept only the beginning.
    var cut: Bool
    var type: String?

    /// The part asked for: a value in the JSON (`data.items[0].name`), the lines containing a text, or both.
    struct Part {
        var path = "", grep = ""
        /// How many lines around one that contains the text come with it.
        var context = 0
        /// How many characters on each side of the text are kept of a long line; nil is 120 and every place at most once.
        var chars: Int?
        var isEmpty: Bool { path.isEmpty && grep.isEmpty }
    }

    static let limit = 8192
    /// What can be asked for around a text: more than this is more than an answer holds.
    static let mostContext = 100, mostChars = 4000

    func lines(_ title: String, _ part: Part = Part()) -> [String] {
        // With a part asked for, a body that is not there is said: else nothing would tell it from a part not found.
        if data.isEmpty { return part.isEmpty ? [] : ["\(title): none"] }
        let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        let kept = cut && json == nil ? CutJSON(data) : nil
        guard var shown = (json ?? kept?.value).flatMap(NetworkBody.pretty) ?? text else {
            return ["\(title): \(AgentTools.bytes(data.count)) of binary\(type.map { " (\($0))" } ?? "")" + (part.isEmpty ? "" : ", in which path and grep find nothing")]
        }
        var about = AgentTools.bytes(data.count) + (cut ? ", cut by the engine" : "")
        let whole = about
        if let place = kept?.place, !place.isEmpty { about += " at \(place)" }
        if !part.path.isEmpty {
            guard let json = json ?? kept?.value else {
                return ["\(title) (\(about)): not " + (cut ? "whole, so it cannot be read as JSON" : "JSON") + ": use grep instead of path"]
            }
            switch NetworkBody.find(part.path, in: json, cut: kept) {
            case .found(let value, let steps):
                shown = NetworkBody.pretty(value) ?? "\(value)"
                // Of a body that is cut, whether this value is whole is said, and where the cut is when it is not.
                about = "\(part.path), " + (kept.map { $0.isCut(steps) ? "only what is before the cut, of " : "whole, of " } ?? "of ") + (kept?.isCut(steps) == true ? about : whole)
            case .missing(let why): return ["\(title) (\(about)): nothing at \(part.path): \(why)"]
            }
        }
        if !part.grep.isEmpty {
            var (all, found) = NetworkBody.matches(part.grep, in: shown)
            // A text taken from the JSON as the server wrote it ("status":5), or in what was dropped at the cut.
            if found.isEmpty, kept != nil, part.path.isEmpty, let text { (all, found) = NetworkBody.matches(part.grep, in: text) }
            about = "\(found.count) of \(all.count) lines contain \(ScreenNode.quote(part.grep)), " + about
            if found.isEmpty { return ["\(title) (\(about))"] }
            var part = part
            let asked = part.context
            // Lines before the first place that fill the answer would leave that place out of it.
            while part.context > 0, all[max(0, found[0] - part.context)..<found[0]].reduce(0, { $0 + min($1.count, 400) + 1 }) > NetworkBody.limit / 2 { part.context /= 2 }
            if part.context < asked { about += ", context \(part.context) as more leaves no room" }
            shown = NetworkBody.hits(found, of: all, part)
        }
        if shown.count > NetworkBody.limit { shown = String(shown.prefix(NetworkBody.limit)) + "\n… (\(shown.count - NetworkBody.limit) more characters)" }
        return ["\(title) (\(about)):", shown]
    }

    /// The body as text; one the engine cut may end in the middle of a character.
    private var text: String? {
        for end in 0...(cut ? min(3, data.count) : 0) {
            if let s = String(data: data.dropLast(end), encoding: .utf8) { return s }
        }
        return nil
    }

    private static func pretty(_ json: Any) -> String? {
        (try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys, .fragmentsAllowed]))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    private static func matches(_ grep: String, in text: String) -> (all: [String], found: [Int]) {
        let all = text.split(whereSeparator: \.isNewline).map(String.init)
        return (all, all.indices.filter { all[$0].trimmingCharacters(in: .whitespaces).range(of: grep, options: .caseInsensitive) != nil })
    }

    /// The lines at `found`, and with a context the lines around each: once where they meet, else with -- between them
    /// as grep has it, and indented as they were among themselves.
    private static func hits(_ found: [Int], of all: [String], _ part: Part) -> String {
        func indent(_ i: Int) -> Int { all[i].prefix { $0 == " " || $0 == "\t" }.count }
        guard part.context > 0 else {
            return found.map { around(part.grep, in: all[$0].trimmingCharacters(in: .whitespaces), part.chars) }.joined(separator: "\n")
        }
        var blocks: [ClosedRange<Int>] = []
        for i in found {
            let block = max(0, i - part.context)...min(all.count - 1, i + part.context)
            if let last = blocks.last, block.lowerBound <= last.upperBound + 1 { blocks[blocks.count - 1] = last.lowerBound...block.upperBound } else { blocks.append(block) }
        }
        let hit = Set(found)
        return blocks.map { block in
            let least = block.map(indent).min() ?? 0
            return block.map { i in
                let line = String(all[i].dropFirst(least))
                return hit.contains(i) ? around(part.grep, in: line, part.chars) : line.count > 400 ? String(line.prefix(400)) + "…" : line
            }.joined(separator: "\n")
        }.joined(separator: "\n--\n")
    }

    /// A long line (minified text, an embedded picture) cut down to what is around each place the text is at. With a
    /// number of characters asked for, each place has that many on both sides, and places that near are one piece.
    private static func around(_ grep: String, in line: String, _ chars: Int?) -> String {
        guard line.count > 400 else { return line }
        let ns = line as NSString, side = chars ?? 120
        var pieces: [NSRange] = [], from = 0, more = false
        while from < ns.length {
            let at = ns.range(of: grep, options: .caseInsensitive, range: NSRange(location: from, length: ns.length - from))
            if at.location == NSNotFound { break }
            let start = max(0, at.location - side), end = min(ns.length, at.location + at.length + side), last = pieces.last.map(NSMaxRange) ?? 0
            if chars != nil, let piece = pieces.last, start <= last {
                pieces[pieces.count - 1].length = max(last, end) - piece.location
                from = NSMaxRange(at)
                continue
            }
            if pieces.count == 30 { more = true; break }
            pieces.append(ns.rangeOfComposedCharacterSequences(for: NSRange(location: max(start, last), length: end - max(start, last))))
            from = chars == nil ? NSMaxRange(pieces[pieces.count - 1]) : NSMaxRange(at)
        }
        let texts = pieces.map { ($0.location > 0 ? "…" : "") + ns.substring(with: ns.rangeOfComposedCharacterSequences(for: $0)) }.joined(separator: "\n")
        return texts + (more ? "…\n… (more in this line)" : (pieces.last.map(NSMaxRange) ?? 0) < ns.length ? "…" : "")
    }

    enum Found { case found(Any, [String]), missing(String) }

    /// The value at a dotted path, and the steps to it: `a.b`, `items.0.name` or `items[0].name`. A key that itself has
    /// dots is found too. `cut` is the JSON when only its beginning was kept: there a value that is not found may be past the cut.
    static func find(_ path: String, in json: Any, cut: CutJSON? = nil) -> Found {
        if let whole = (json as? [String: Any])?[path] { return .found(whole, [path]) }   // a key with dots or brackets of its own
        var steps = path.replacingOccurrences(of: #"\[(\d+)\]"#, with: ".$1", options: .regularExpression).split(separator: ".").map(String.init)
        if steps.first == "$", (json as? [String: Any])?["$"] == nil { steps.removeFirst() }
        return find(steps[...], in: json, at: [], cut: cut)
    }

    private static func find(_ steps: ArraySlice<String>, in json: Any, at place: [String], cut: CutJSON?) -> Found {
        guard let step = steps.first else { return .found(json, place) }
        let here = place.isEmpty ? "the top" : place.joined(separator: ".")
        if cut?.isBroken(place) == true { return .missing("the engine's cut is in \(here)") }
        let isCut = cut?.isCut(place) == true
        let past = isCut ? ", and what is past the engine's cut is not known" : ""
        if let list = json as? [Any] {
            guard let i = Int(step), list.indices.contains(i) else {
                return .missing("\(here) is a list of " + (isCut ? "at least " : "") + "\(list.count)" + (list.isEmpty ? "" : " (0 to \(list.count - 1))") + past)
            }
            return find(steps.dropFirst(), in: list[i], at: place + [String(i)], cut: cut)
        }
        guard let object = json as? [String: Any] else { return .missing("\(here) is a single value") }
        var missing: Found?
        for n in 1...steps.count {   // "a.b" as one key after "a" alone
            let key = steps.prefix(n).joined(separator: ".")
            guard let value = object[key] else { continue }
            let result = find(steps.dropFirst(n), in: value, at: place + [key], cut: cut)
            if case .found = result { return result }
            missing = missing ?? result
        }
        if let missing { return missing }
        let keys = object.keys.sorted()
        if keys.isEmpty, isCut { return .missing("the engine's cut is at the start of \(here)") }
        return .missing((keys.isEmpty ? "\(here) is empty" : "\(here) has " + keys.prefix(20).joined(separator: ", ") + (keys.count > 20 ? " and \(keys.count - 20) more" : "")) + past)
    }
}
