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
        var isEmpty: Bool { path.isEmpty && grep.isEmpty }
    }

    static let limit = 8192

    func lines(_ title: String, _ part: Part = Part()) -> [String] {
        // With a part asked for, a body that is not there is said: else nothing would tell it from a part not found.
        if data.isEmpty { return part.isEmpty ? [] : ["\(title): none"] }
        let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        guard var shown = json.flatMap(NetworkBody.pretty) ?? text else {
            return ["\(title): \(AgentTools.bytes(data.count)) of binary\(type.map { " (\($0))" } ?? "")" + (part.isEmpty ? "" : ", in which path and grep find nothing")]
        }
        var about = AgentTools.bytes(data.count) + (cut ? ", cut by the engine" : "")
        if !part.path.isEmpty {
            guard let json else {
                return ["\(title) (\(about)): not " + (cut ? "whole, so it cannot be read as JSON" : "JSON") + ": use grep instead of path"]
            }
            switch NetworkBody.find(part.path, in: json) {
            case .found(let value):
                shown = NetworkBody.pretty(value) ?? "\(value)"
                about = "\(part.path), of " + about
            case .missing(let why): return ["\(title) (\(about)): nothing at \(part.path): \(why)"]
            }
        }
        if !part.grep.isEmpty {
            let all = shown.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            let found = all.filter { $0.range(of: part.grep, options: .caseInsensitive) != nil }
            about = "\(found.count) of \(all.count) lines contain \(ScreenNode.quote(part.grep)), " + about
            if found.isEmpty { return ["\(title) (\(about))"] }
            shown = found.map { NetworkBody.around(part.grep, in: $0) }.joined(separator: "\n")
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

    /// A long line (minified text, an embedded picture) cut down to what is around each place the text is at.
    private static func around(_ grep: String, in line: String) -> String {
        guard line.count > 400 else { return line }
        let ns = line as NSString, side = 120
        var pieces: [String] = [], from = 0, end = 0
        while true {
            let at = ns.range(of: grep, options: .caseInsensitive, range: NSRange(location: from, length: ns.length - from))
            if at.location == NSNotFound { break }
            if pieces.count == 30 { return pieces.joined(separator: "\n") + "…\n… (more in this line)" }
            let start = max(end, at.location - side)
            end = min(ns.length, at.location + at.length + side)
            let piece = ns.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
            end = max(piece.location + piece.length, at.location + at.length)
            from = end
            pieces.append((piece.location > 0 ? "…" : "") + ns.substring(with: piece))
            if from >= ns.length { break }
        }
        return pieces.joined(separator: "\n") + (end < ns.length ? "…" : "")
    }

    enum Found { case found(Any), missing(String) }

    /// The value at a dotted path: `a.b`, `items.0.name` or `items[0].name`. A key that itself has dots is found too.
    static func find(_ path: String, in json: Any) -> Found {
        if let whole = (json as? [String: Any])?[path] { return .found(whole) }   // a key with dots or brackets of its own
        var steps = path.replacingOccurrences(of: #"\[(\d+)\]"#, with: ".$1", options: .regularExpression).split(separator: ".").map(String.init)
        if steps.first == "$", (json as? [String: Any])?["$"] == nil { steps.removeFirst() }
        return find(steps[...], in: json, at: "")
    }

    private static func find(_ steps: ArraySlice<String>, in json: Any, at place: String) -> Found {
        guard let step = steps.first else { return .found(json) }
        let here = place.isEmpty ? "the top" : place
        func below(_ name: String) -> String { place.isEmpty ? name : place + "." + name }
        if let list = json as? [Any] {
            guard let i = Int(step), list.indices.contains(i) else { return .missing("\(here) is a list of \(list.count)" + (list.isEmpty ? "" : " (0 to \(list.count - 1))")) }
            return find(steps.dropFirst(), in: list[i], at: below(step))
        }
        guard let object = json as? [String: Any] else { return .missing("\(here) is a single value") }
        var missing: Found?
        for n in 1...steps.count {   // "a.b" as one key after "a" alone
            let key = steps.prefix(n).joined(separator: ".")
            guard let value = object[key] else { continue }
            let result = find(steps.dropFirst(n), in: value, at: below(key))
            if case .found = result { return result }
            missing = missing ?? result
        }
        if let missing { return missing }
        let keys = object.keys.sorted()
        return .missing(keys.isEmpty ? "\(here) is empty" : "\(here) has " + keys.prefix(20).joined(separator: ", ") + (keys.count > 20 ? " and \(keys.count - 20) more" : ""))
    }
}
