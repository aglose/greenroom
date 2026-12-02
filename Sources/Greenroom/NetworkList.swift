import Foundation

/// A path that goes through every element of a list, or some: `events[*].name`, `events[10:20]`, `[*].tags[*].id`. Reading
/// one field of 30 events was a call for each (#170). One line an element, with the indices that lead to it. A list may
/// be filtered, `data[?status=='X']`, and the path may end in the fields kept of each element, `data[*].{id,status}` (#193).
struct NetworkList {
    /// What is before, between and after the lists, as it was written; always one more than there are slices.
    private var texts: [String] = []
    private var slices: [Slice] = []
    /// The keys kept of each element, as `.{id,status}` at the end asks: nil keeps the whole element.
    private var fields: [String]?

    private struct Slice {
        var from: Int, to: Int   // to: not included, Int.max is the end of the list
        var filter: NetworkFilter?
        var text: String {
            let range = from == 0 && to == .max ? (filter == nil ? "*" : "") : "\(from):\(to == .max ? "" : String(to))"
            return "[" + range + (filter.map { "?" + $0.text } ?? "") + "]"
        }
    }

    /// What one element answers. `json` is nil when it has nothing there, and `note` says so or why.
    struct Row {
        var indices: [Int], json: Any? = nil, note = "", why = "", past = false
        /// The fields kept of the element, when the path asked for some.
        var fields: String?
        var text: String { fields ?? json.flatMap { NetworkBody.compact($0) } ?? "" }
    }

    /// The elements, the first list of the path in words, and whether the engine's cut left out some of what was asked for.
    private(set) var rows: [Row] = []
    private(set) var about = ""
    private(set) var isCut = false
    /// Why the path cannot be read, when it has a filter or fields that are not written as they are.
    private(set) var problem: String?
    /// Whether a filter in a list past the first left out every element there.
    private(set) var filteredInside = false

    var found: Int { rows.reduce(0) { $0 + ($1.json == nil ? 0 : 1) } }

    /// Nil when the path has no list in it.
    init?(_ path: String, in json: Any, cut: CutJSON?) {
        var at = path.startIndex
        // A filter's strings may have ] in them, and its keys an index: [?tags[0]=='red'].
        for m in path.matches(of: #/\[(?:\*|([0-9]*):([0-9]*)(?:\?((?:'[^']*'|"[^"]*"|\[[^\]]*\]|[^\]'"])*))?|\?((?:'[^']*'|"[^"]*"|\[[^\]]*\]|[^\]'"])*))\]/#) {
            texts.append(String(path[at..<m.range.lowerBound]))
            func number(_ s: Substring?, _ none: Int) -> Int { s.map { $0.isEmpty ? none : Int($0) ?? .max } ?? none }
            var slice = Slice(from: number(m.output.1, 0), to: number(m.output.2, .max))
            if let text = m.output.3 ?? m.output.4 {
                slice.filter = NetworkFilter(String(text))
                if slice.filter == nil, problem == nil { problem = "?\(text) is not a filter: " + NetworkFilter.howTo }
            }
            slices.append(slice)
            at = m.range.upperBound
        }
        if slices.isEmpty { return nil }
        var last = String(path[at...])
        if let m = last.wholeMatch(of: #/(.*?)\.?\{([^{}]*)\}/#) {
            let keys = m.output.2.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if keys.contains(where: \.isEmpty) { problem = problem ?? "{\(m.output.2)} is not a list of fields: they are written .{id,status,start.at}" }
            fields = keys
            last = String(m.output.1)
        }
        texts.append(last)
        if problem == nil { walk(0, json, [], [], cut) }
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
        let here = steps.isEmpty ? "the top" : steps.joined(separator: ".")
        guard depth < slices.count else {
            guard let fields else {
                if partly { isCut = true }
                rows.append(Row(indices: indices, json: value, note: partly ? " (only what is before the cut)" : ""))
                return
            }
            guard value is [String: Any] else { return none("\(here) is " + (value is [Any] ? "a list" : "a single value") + ", not an object") }
            // In the order asked for, each as its key was written.
            var kept: [String] = [], missing: [String] = [], unknown: [String] = [], cutIn = false
            for key in fields {
                switch NetworkBody.find(key, in: value, at: steps, cut: cut) {
                case .found(let v, let s):
                    kept.append((NetworkBody.compact(key) ?? key) + ":" + (NetworkBody.compact(v) ?? ""))
                    if cut?.isCut(s) == true { cutIn = true }
                case .missing(_, let past): if past { unknown.append(key) } else { missing.append(key) }
                }
            }
            if cutIn || !unknown.isEmpty { isCut = true }
            let note = (missing.isEmpty ? "" : " (not there: \(missing.joined(separator: ", ")))")
                + (unknown.isEmpty ? "" : " (past the engine's cut: \(unknown.joined(separator: ", ")))")
                + (cutIn ? " (only what is before the cut)" : "")
            rows.append(Row(indices: indices, json: value, note: note, fields: "{" + kept.joined(separator: ",") + "}"))
            return
        }
        if cut?.isBroken(steps) == true { return none("the engine's cut is in \(here)", past: true) }
        guard let list = value as? [Any] else { return none("\(here) is " + (value is [String: Any] ? "an object" : "a single value") + ", not a list") }
        let slice = slices[depth]
        let size = "\(here) is a list of " + (partly ? "at least " : "") + "\(list.count)"
        if depth == 0 { about = size }
        if partly, slice.to > list.count { isCut = true }
        guard slice.from < min(slice.to, list.count) else {
            return none(size + (list.isEmpty ? "" : " (0 to \(list.count - 1))") + (partly ? ", and what is past the engine's cut is not known" : ""), past: partly)
        }
        let range = slice.from..<min(slice.to, list.count)
        guard let filter = slice.filter else {
            for i in range { walk(depth + 1, list[i], indices + [i], steps + [String(i)], cut) }
            return
        }
        var kept = 0
        for i in range {
            switch filter.keeps(list[i], at: steps + [String(i)], cut: cut) {
            case false?: continue
            case nil:
                // What decides it is past the cut: said, and not answered as kept.
                isCut = true
                rows.append(Row(indices: indices + [i], note: "(whether it is kept is past the engine's cut)", why: "whether it is kept is past the engine's cut", past: true))
            case true?:
                kept += 1
                walk(depth + 1, list[i], indices + [i], steps + [String(i)], cut)
            }
        }
        if depth == 0 { about += ", \(kept) of " + (range.count == list.count ? "them" : "the \(range.count) in \(slice.from):\(range.upperBound)") + " kept by ?\(filter.text)" }
        else if kept == 0 { filteredInside = true }
    }

    func label(_ row: Int) -> String { rows[row].indices.map { "[\($0)]" }.joined() + ": " }

    /// The path to one row's element, without the fields kept of it: what is read of it alone.
    private func path(to row: Int) -> String { path(rows[row].indices, fields: false) }

    private func path(_ fixed: [Int], _ next: Slice? = nil, fields withFields: Bool = true) -> String {
        var s = ""
        for (i, text) in texts.enumerated() {
            s += (i == 0 || text.isEmpty || text.hasPrefix(".") || text.hasPrefix("[") ? "" : ".") + text
            if i < fixed.count { s += "[\(fixed[i])]" }
            else if i == fixed.count, let next { s += next.text }
            else if i < slices.count { s += slices[i].text }
        }
        return s + (withFields ? fields.map { ".{" + $0.joined(separator: ",") + "}" } ?? "" : "")
    }

    /// The rows from one on, as paths: what is left of the inner lists it is in, then what is left of the outer ones.
    private func paths(from row: Int, among left: [Int]) -> [String] {
        let at = rows[row].indices
        return at.indices.reversed().compactMap { level in
            let from = level == at.count - 1 ? at[level] : at[level] + 1
            guard left.contains(where: { Array(rows[$0].indices.prefix(level)) == Array(at.prefix(level)) && rows[$0].indices[level] >= from }) else { return nil }
            return path(Array(at.prefix(level)), Slice(from: from, to: slices[level].to, filter: slices[level].filter))
        }
    }

    /// As many pieces as an answer holds, ending at a whole one, and the paths that answer the rest. A piece is an element,
    /// or with grep a match with its context. A first one that is too long alone is its beginning: else asking for the
    /// rest would answer the same again.
    /// With `first`, no more than that many pieces.
    func fitted(_ pieces: [NetworkBody.Piece], grep: Bool, first: Int? = nil) -> String {
        let limit = NetworkBody.limit
        var count = 0, size = 0
        while count < min(pieces.count, first ?? .max) {
            size += pieces[count].text.count + 1
            if size > limit + 1, count > 0 { break }
            count += 1
        }
        // Better to leave out an outer element that is there in part, when the answer has others; not when the
        // answer is the first so many asked for.
        if count < pieces.count, count < first ?? .max {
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
            let same = [grep ? "grep" : nil, first == nil ? nil : "first"].compactMap { $0 }.joined(separator: " and ")
            out += "\n… (\(left.count) more \(grep ? "matching " : "")lines: path " + paths(from: next.first, among: left.map(\.row)).joined(separator: ", then ") + (same.isEmpty ? "" : " with the same \(same)") + ")"
        }
        return out
    }
}
