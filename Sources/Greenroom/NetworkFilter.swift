import Foundation

/// What keeps an element of a list in a path: `data[?status=='PRE_START']`, `items[?n>3 && done!=true]` (#193). Finding
/// one element of hundreds was every element in full, or a script past the CLI. A small subset of JMESPath's filters:
/// a key in the element (dotted, or `@` for the element itself), ==, !=, <, <=, > or >=, and a string, number,
/// true, false or null; several joined with &&. < and > compare numbers with numbers and strings with strings (an ISO
/// date is one), and nothing else.
struct NetworkFilter {
    /// As it was written, without the `?`.
    let text: String
    private var tests: [(key: String, op: String, value: Literal)] = []

    enum Literal: Equatable {
        case string(String), number(Double), bool(Bool), null

        /// A value of the JSON as one; nil for a list or an object, which equals no literal.
        init?(json: Any) {
            switch json {
            case is NSNull: self = .null
            case let s as String: self = .string(s)
            case let n as NSNumber: self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
            default: return nil
            }
        }
    }

    /// Nil when it is not one: the answer says how one is written.
    init?(_ text: String) {
        self.text = text
        var parts: [String] = [], part = "", quote: Character?
        for c in text {
            if let q = quote { part.append(c); if c == q { quote = nil }; continue }
            if c == "'" || c == "\"" { quote = c }
            part.append(c)
            if part.hasSuffix("&&") { parts.append(String(part.dropLast(2))); part = "" }
        }
        guard quote == nil else { return nil }
        parts.append(part)
        for p in parts {
            guard let m = p.wholeMatch(of: #/\s*([^=!<>'"\s]+)\s*(==|!=|<=|>=|<|>)\s*(.+?)\s*/#), let value = Self.literal(String(m.output.3)) else { return nil }
            tests.append((String(m.output.1), String(m.output.2), value))
        }
    }

    private static func literal(_ s: String) -> Literal? {
        if s.count >= 2, let q = s.first, q == "'" || q == "\"", s.last == q {
            let inner = s.dropFirst().dropLast()
            return inner.contains(q) ? nil : .string(String(inner))
        }
        switch s {
        case "true": return .bool(true)
        case "false": return .bool(false)
        case "null": return .null
        default: return Double(s).flatMap { $0.isFinite ? .number($0) : nil }
        }
    }

    static let howTo = "a filter is [?status=='DONE'], [?n>3], [?a.b!=null && c==true], or [10:?n>3] from the 11th element on"

    /// Whether the element at `place` is kept: nil when what decides it is past the engine's cut. A key it has not is
    /// null, as in JMESPath.
    func keeps(_ json: Any, at place: [String], cut: CutJSON?) -> Bool? {
        var unknown = false
        for t in tests {
            let value: Any
            if t.key == "@" {
                if cut?.isCut(place) == true, !(json is [Any] || json is [String: Any]) { unknown = true; continue }
                value = json
            } else {
                switch NetworkBody.find(t.key, in: json, at: place, cut: cut) {
                case .found(let v, let steps):
                    // A value the cut went through is not what the server sent.
                    if cut?.isCut(steps) == true, !(v is [Any] || v is [String: Any]) { unknown = true; continue }
                    value = v
                case .missing(_, let past):
                    if past { unknown = true; continue }
                    value = NSNull()
                }
            }
            if !Self.compare(Literal(json: value), t.op, t.value) { return false }
        }
        return unknown ? nil : true
    }

    private static func compare(_ a: Literal?, _ op: String, _ b: Literal) -> Bool {
        switch op {
        case "==": return a == b
        case "!=": return a != b
        default:
            let order: ComparisonResult
            switch (a, b) {
            case (.number(let x)?, .number(let y)): order = x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame
            case (.string(let x)?, .string(let y)): order = x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame
            default: return false
            }
            switch op {
            case "<": return order == .orderedAscending
            case "<=": return order != .orderedDescending
            case ">": return order == .orderedDescending
            default: return order != .orderedAscending
            }
        }
    }
}
