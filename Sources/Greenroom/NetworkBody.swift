import Foundation

/// One body of an exchange as the `network` tool answers it: JSON pretty-printed, text as it is, binary as its size.
struct NetworkBody {
    var data: Data
    /// Whether the engine kept only the beginning.
    var cut: Bool
    var type: String?

    /// The part asked for: a value in the JSON (`data.items[0].name`), or one of each element (`data.items[*].name`), the lines containing a text, or both.
    struct Part {
        var path = "", grep = ""
        /// How many lines around one that contains the text come with it.
        var context = 0
        /// How many characters on each side of the text are kept of a long line; nil is 120 and every place at most once.
        var chars: Int?
        /// With a path through a list: only the first so many lines (elements, or with grep matches), as `limit` already
        /// means the newest requests and a slice counts before a filter.
        var first: Int?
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
        var list: NetworkList?, value = json ?? kept?.value
        if !part.path.isEmpty {
            guard let json = json ?? kept?.value else {
                return ["\(title) (\(about)): not " + (cut ? "whole, so it cannot be read as JSON" : "JSON") + ": use grep instead of path"]
            }
            switch NetworkBody.find(part.path, in: json, cut: kept) {
            case .found(let v, let steps):
                value = v
                shown = NetworkBody.pretty(v) ?? "\(v)"
                // Of a body that is cut, whether this value is whole is said, and where the cut is when it is not.
                about = "\(part.path), " + (kept.map { $0.isCut(steps) ? "only what is before the cut, of " : "whole, of " } ?? "of ") + (kept?.isCut(steps) == true ? about : whole)
            case .missing(let why, _):
                // Only here, so that a key that has [*] in its name is found as any other.
                guard let all = NetworkList(part.path, in: json, cut: kept) else {
                    let slice = part.path.range(of: #"\[[^\[\]]*:[^\[\]]*\]"#, options: .regularExpression) == nil ? "" : " (a slice is [10:20], [10:] or [:20])"
                    let filter = part.path.contains("[?") ? " (\(NetworkFilter.howTo))" : ""
                    let fields = part.path.hasSuffix("}") ? " (fields are kept of each element of a list: items[*].{id,status})" : ""
                    return ["\(title) (\(about)): nothing at \(part.path): \(why)\(slice)\(filter)\(fields)"]
                }
                if let problem = all.problem { return ["\(title) (\(about)): nothing at \(part.path): \(problem)"] }
                // A filter kept no element.
                guard let first = all.rows.first else {
                    return ["\(title) (\(about)): nothing at \(part.path): \(all.about)" + (all.filteredInside ? ", and the filter kept no element of the lists in them" : "")
                        + (all.isCut ? ", and what is past the engine's cut is not known" : "")]
                }
                if all.found == 0 {
                    let past = all.isCut && !first.past ? ", and what is past the engine's cut is not known" : ""
                    return ["\(title) (\(about)): nothing at \(part.path): \(first.why)\(past)"]
                }
                list = all
                about = "\(part.path), \(all.found) value\(all.found == 1 ? "" : "s"), \(all.about), "
                    + (kept == nil ? "of " : all.isCut ? "only what is before the cut, of " : "whole, of ") + (all.isCut ? about : whole)
            }
        }
        if list == nil, part.first != nil { return ["\(title) (\(about)): first goes with a path through a list: [*], a slice or a filter"] }
        if !part.grep.isEmpty {
            // Of a list, the values are looked in and not the indices before them.
            var (all, found) = list.map { NetworkBody.matches(part.grep, in: $0.rows.map(\.text)) } ?? NetworkBody.matches(part.grep, in: shown)
            // A text taken from the JSON as the server wrote it ("status":5), or in what was dropped at the cut.
            if found.isEmpty, kept != nil, part.path.isEmpty, let text { (all, found) = NetworkBody.matches(part.grep, in: text) }
            about = "\(found.count) of \(all.count) lines contain \(ScreenNode.quote(part.grep)), " + about
            if found.isEmpty { return ["\(title) (\(about))"] }
            /// A line as it is answered: an element's is one line, with its indices.
            func whole(_ i: Int, _ s: String) -> String { list.map { $0.label(i) + s.replacingOccurrences(of: "\n", with: " ") + $0.rows[i].note } ?? s }
            var part = part
            let asked = part.context
            // Lines before the first place that fill the answer would leave that place out of it.
            while part.context > 0, (max(0, found[0] - part.context)..<found[0]).reduce(0, { $0 + whole($1, String(all[$1].prefix(400))).count + 1 }) > NetworkBody.limit / 2 { part.context /= 2 }
            if part.context < asked { about += ", context \(part.context) as more leaves no room" }
            let hits = NetworkBody.hits(found, of: all, part, whole: whole)
            shown = list?.fitted(hits, grep: true, first: part.first) ?? hits.map(\.text).joined(separator: "\n")
        } else if let list {
            shown = list.fitted(list.rows.indices.map { Piece(row: $0, first: $0, text: list.label($0) + list.rows[$0].text + list.rows[$0].note) }, grep: false, first: part.first)
        }
        if list == nil, shown.count > NetworkBody.limit {
            let hint = part.grep.isEmpty ? NetworkBody.list(in: value, at: part.path).map { ": path \($0) answers that list an element a line" } ?? "" : ""
            shown = String(shown.prefix(NetworkBody.limit)) + "\n… (\(shown.count - NetworkBody.limit) more characters\(hint))"
        }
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

    /// On one line, as a list answers its elements.
    static func compact(_ json: Any) -> String? {
        (try? JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes, .sortedKeys, .fragmentsAllowed]))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    /// The path that answers a value too long for an answer an element a line: it is a list, or the longest in it is.
    private static func list(in value: Any?, at path: String) -> String? {
        if value is [Any] { return path + "[*]" }
        let lists = (value as? [String: Any] ?? [:]).compactMapValues { ($0 as? [Any])?.count }.filter { $0.value > 1 && !$0.key.isEmpty && !$0.key.contains("[") }
        return lists.max { ($0.value, $1.key) < ($1.value, $0.key) }.map { (path.isEmpty ? "" : path + ".") + $0.key + "[*]" }
    }

    private static func matches(_ grep: String, in text: String) -> (all: [String], found: [Int]) {
        matches(grep, in: text.split(whereSeparator: \.isNewline).map(String.init))
    }

    private static func matches(_ grep: String, in all: [String]) -> (all: [String], found: [Int]) {
        (all, all.indices.filter { all[$0].trimmingCharacters(in: .whitespaces).range(of: grep, options: .caseInsensitive) != nil })
    }

    /// A line that has the text, with its context, or an element of a list.
    struct Piece {
        var row: Int, first: Int   // `first`: the number of its first line
        var text: String
    }

    /// The lines at `found`, and with a context the lines around each: once where they meet, else with -- between them
    /// as grep has it, and indented as they were among themselves.
    /// `whole` makes of a line's number and what is kept of it what is answered.
    private static func hits(_ found: [Int], of all: [String], _ part: Part, whole: (Int, String) -> String) -> [Piece] {
        func indent(_ i: Int) -> Int { all[i].prefix { $0 == " " || $0 == "\t" }.count }
        guard part.context > 0 else {
            return found.map { Piece(row: $0, first: $0, text: whole($0, around(part.grep, in: all[$0].trimmingCharacters(in: .whitespaces), part.chars))) }
        }
        var blocks: [ClosedRange<Int>] = []
        for i in found {
            let block = max(0, i - part.context)...min(all.count - 1, i + part.context)
            if let last = blocks.last, block.lowerBound <= last.upperBound + 1 { blocks[blocks.count - 1] = last.lowerBound...block.upperBound } else { blocks.append(block) }
        }
        var rest = found[...]
        return blocks.enumerated().flatMap { n, block in
            let least = block.map(indent).min() ?? 0
            // Between two places, the lines after the first come with it, as far as the context goes.
            let places = Array(rest.prefix { $0 <= block.upperBound })
            rest = rest.dropFirst(places.count)
            return places.enumerated().map { k, place in
                let first = k == 0 ? block.lowerBound : min(place, places[k - 1] + part.context + 1)
                let end = k == places.count - 1 ? block.upperBound : min(places[k + 1] - 1, place + part.context)
                let text = (first...end).map { i in
                    let line = String(all[i].dropFirst(least))
                    return whole(i, i == place ? around(part.grep, in: line, part.chars) : line.count > 400 ? String(line.prefix(400)) + "…" : line)
                }.joined(separator: "\n")
                return Piece(row: place, first: first, text: (n > 0 && k == 0 ? "--\n" : "") + text)
            }
        }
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

    /// Not found, whether it may be past the engine's cut.
    enum Found { case found(Any, [String]), missing(String, past: Bool) }

    /// The value at a dotted path, and the steps to it: `a.b`, `items.0.name` or `items[0].name`. A key that itself has
    /// dots is found too. `cut` is the JSON when only its beginning was kept: there a value that is not found may be past the cut.
    /// `place` is the steps to `json` itself, when that is not the whole body.
    static func find(_ path: String, in json: Any, at place: [String] = [], cut: CutJSON? = nil) -> Found {
        if let whole = (json as? [String: Any])?[path] { return .found(whole, place + [path]) }   // a key with dots or brackets of its own
        var steps = path.replacingOccurrences(of: #"\[(\d+)\]"#, with: ".$1", options: .regularExpression).split(separator: ".").map(String.init)
        if steps.first == "$", place.isEmpty, (json as? [String: Any])?["$"] == nil { steps.removeFirst() }
        return find(steps[...], in: json, at: place, cut: cut)
    }

    private static func find(_ steps: ArraySlice<String>, in json: Any, at place: [String], cut: CutJSON?) -> Found {
        guard let step = steps.first else { return .found(json, place) }
        let here = place.isEmpty ? "the top" : place.joined(separator: ".")
        if cut?.isBroken(place) == true { return .missing("the engine's cut is in \(here)", past: true) }
        let isCut = cut?.isCut(place) == true
        let past = isCut ? ", and what is past the engine's cut is not known" : ""
        if let list = json as? [Any] {
            guard let i = Int(step), list.indices.contains(i) else {
                return .missing("\(here) is a list of " + (isCut ? "at least " : "") + "\(list.count)" + (list.isEmpty ? "" : " (0 to \(list.count - 1))") + past, past: isCut)
            }
            return find(steps.dropFirst(), in: list[i], at: place + [String(i)], cut: cut)
        }
        guard let object = json as? [String: Any] else { return .missing("\(here) is a single value", past: false) }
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
        if keys.isEmpty, isCut { return .missing("the engine's cut is at the start of \(here)", past: true) }
        return .missing((keys.isEmpty ? "\(here) is empty" : "\(here) has " + keys.prefix(20).joined(separator: ", ") + (keys.count > 20 ? " and \(keys.count - 20) more" : "")) + past, past: isCut)
    }
}
