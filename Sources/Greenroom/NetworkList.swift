import Foundation

/// A path that goes through every element of a list, or some: `events[*].name`, `events[10:20]`, `[*].tags[*].id`. Reading
/// one field of 30 events was a call for each (#170). One line an element, with the indices that lead to it.
struct NetworkList {
    /// What is before, between and after the lists, as it was written; always one more than there are slices.
    private var texts: [String] = []
    private var slices: [Slice] = []

    private struct Slice {
        var from: Int, to: Int   // to: not included, Int.max is the end of the list
        var text: String { from == 0 && to == .max ? "[*]" : "[\(from):\(to == .max ? "" : String(to))]" }
    }

    /// What one element answers. `json` is nil when it has nothing there, and `note` says so or why.
    struct Row {
        var indices: [Int], json: Any? = nil, note = "", why = "", past = false
        var text: String { json.flatMap { NetworkBody.compact($0) } ?? "" }
    }

    /// The elements, the first list of the path in words, and whether the engine's cut left out some of what was asked for.
    private(set) var rows: [Row] = []
    private(set) var about = ""
    private(set) var isCut = false

    var found: Int { rows.reduce(0) { $0 + ($1.json == nil ? 0 : 1) } }

    /// Nil when the path has no list in it.
    init?(_ path: String, in json: Any, cut: CutJSON?) {
        var at = path.startIndex
        for m in path.matches(of: #/\[(?:\*|([0-9]*):([0-9]*))\]/#) {
            texts.append(String(path[at..<m.range.lowerBound]))
            func number(_ s: Substring?, _ none: Int) -> Int { s.map { $0.isEmpty ? none : Int($0) ?? .max } ?? none }
            slices.append(Slice(from: number(m.output.1, 0), to: number(m.output.2, .max)))
            at = m.range.upperBound
        }
        if slices.isEmpty { return nil }
        texts.append(String(path[at...]))
        walk(0, json, [], [], cut)
    }

    private mutating func walk(_ depth: Int, _ json: Any, _ indices: [Int], _ place: [String], _ cut: CutJSON?) {
        func none(_ why: String, _ note: String? = nil, past: Bool = false) {
            if past { isCut = true }
            rows.append(Row(indices: indices, note: "(\(note ?? why))", why: why, past: past))
        }
        let text = depth > 0 && texts[depth].hasPrefix(".") ? String(texts[depth].dropFirst()) : texts[depth]
        var value = json, steps = place
        if !text.isEmpty {
            switch NetworkBody.find(text, in: json, at: place, cut: cut) {
            case .found(let v, let s): (value, steps) = (v, s)
            case .missing(let why, let past):
                // What is not there may be past the engine's cut: only then the line says more.
                return none(why, past ? nil : "not there", past: past)
            }
        }
        let partly = cut?.isCut(steps) == true
        guard depth < slices.count else {
            if partly { isCut = true }
            rows.append(Row(indices: indices, json: value, note: partly ? " (only what is before the cut)" : ""))
            return
        }
        let here = steps.isEmpty ? "the top" : steps.joined(separator: ".")
        if cut?.isBroken(steps) == true { return none("the engine's cut is in \(here)", past: true) }
        guard let list = value as? [Any] else { return none("\(here) is " + (value is [String: Any] ? "an object" : "a single value") + ", not a list") }
        let slice = slices[depth]
        let size = "\(here) is a list of " + (partly ? "at least " : "") + "\(list.count)"
        if depth == 0 { about = size }
        if partly, slice.to > list.count { isCut = true }
        guard slice.from < min(slice.to, list.count) else {
            return none(size + (list.isEmpty ? "" : " (0 to \(list.count - 1))") + (partly ? ", and what is past the engine's cut is not known" : ""), past: partly)
        }
        for i in slice.from..<min(slice.to, list.count) { walk(depth + 1, list[i], indices + [i], steps + [String(i)], cut) }
    }

    func label(_ row: Int) -> String { rows[row].indices.map { "[\($0)]" }.joined() + ": " }

    /// The path to one row.
    private func path(to row: Int) -> String { path(rows[row].indices) }

    private func path(_ fixed: [Int], _ next: Slice? = nil) -> String {
        var s = ""
        for (i, text) in texts.enumerated() {
            s += (i == 0 || text.isEmpty || text.hasPrefix(".") || text.hasPrefix("[") ? "" : ".") + text
            if i < fixed.count { s += "[\(fixed[i])]" }
            else if i == fixed.count, let next { s += next.text }
            else if i < slices.count { s += slices[i].text }
        }
        return s
    }

    /// The rows from one on, as paths: what is left of the inner lists it is in, then what is left of the outer ones.
    private func paths(from row: Int, among left: [Int]) -> [String] {
        let at = rows[row].indices
        return at.indices.reversed().compactMap { level in
            let from = level == at.count - 1 ? at[level] : at[level] + 1
            guard left.contains(where: { Array(rows[$0].indices.prefix(level)) == Array(at.prefix(level)) && rows[$0].indices[level] >= from }) else { return nil }
            return path(Array(at.prefix(level)), Slice(from: from, to: slices[level].to))
        }
    }

    /// As many pieces as an answer holds, ending at a whole one, and the paths that answer the rest. A piece is an element,
    /// or with grep a match with its context. A first one that is too long alone is its beginning: else asking for the
    /// rest would answer the same again.
    func fitted(_ pieces: [NetworkBody.Piece], grep: Bool) -> String {
        let limit = NetworkBody.limit
        var count = 0, size = 0
        while count < pieces.count {
            size += pieces[count].text.count + 1
            if size > limit + 1, count > 0 { break }
            count += 1
        }
        // Better to leave out an outer element that is there in part, when the answer has others.
        if count < pieces.count {
            let outer = rows[pieces[count].row].indices.first
            if let start = pieces[..<count].firstIndex(where: { rows[$0.row].indices.first == outer }), start > 0 { count = start }
        }
        var out = pieces[..<count].map(\.text).joined(separator: "\n")
        if out.count > limit, let first = pieces.first {
            let more = out.count - limit, path = path(to: first.row)
            let hint = grep ? "" : rows[first.row].json is [Any] ? ": path \(path)[*] answers an element a line" : ": grep with \(path), or a path into it, answers a part"
            out = String(out.prefix(limit)) + "\n… (\(more) more characters of \(path)\(hint))"
        }
        let left = pieces[count...]
        if let next = left.first {
            out += "\n… (\(left.count) more \(grep ? "matching " : "")lines: path " + paths(from: next.first, among: left.map(\.row)).joined(separator: ", then ") + (grep ? " with the same grep" : "") + ")"
        }
        return out
    }
}
