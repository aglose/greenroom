import Foundation

/// JSON of which the engine kept only the beginning (256 KB of a body, in its inspector), read as far as it goes: what
/// the cut left open is closed and then parsed as any other JSON. Refusing it left `path` no way to one element of a
/// 900 KB list and `grep` one long line (#155).
struct CutJSON {
    let value: Any
    /// The steps to the innermost object or list the cut left open. That one and each around it, the top included, are
    /// not whole; everything else is.
    let open: [String]
    /// The key or index, in the innermost open one, of the value the cut went through: what was kept of it is in `value` as
    /// a string that ends with `mark`, whatever it was, since the 12 of a number may have been 12 or 1234.
    let broken: String?

    static let mark = "… (cut by the engine)"

    /// Where the cut is, as a path; empty at the top.
    var place: String { (open + (broken.map { [$0] } ?? [])).joined(separator: ".") }

    /// Whether the cut is in the object or list at these steps, or in the value there.
    func isCut(_ steps: [String]) -> Bool { open.starts(with: steps) || isBroken(steps) }

    func isBroken(_ steps: [String]) -> Bool { broken.map { open + [$0] == steps } ?? false }

    /// Nil when it is not the beginning of a JSON object or list.
    init?(_ data: Data) {
        struct Frame {
            var list: Bool
            var index = -1
            var key: Range<Int>?
        }
        enum Expect { case value, key, colon, after }
        let quote = UInt8(ascii: "\"")
        var b = [UInt8](data)
        if b.starts(with: [0xef, 0xbb, 0xbf]) { b.removeFirst(3) }
        var frames: [Frame] = [], expect = Expect.value
        var i = 0, good = 0   // `good`: after the last value that is whole, or the last bracket that opens
        var beginning: [UInt8]?   // the text up to the cut, with what was kept of the value it went through as an open string

        scan: while i < b.count {
            let c = b[i]
            if c == 0x20 || (0x09...0x0d).contains(c) { i += 1; continue }
            let frame = frames.last
            switch expect {
            case .value:
                if c == UInt8(ascii: "]"), let frame, frame.list, frame.index == -1 { frames.removeLast(); i += 1; good = i; expect = .after; continue }
                if frame?.list == true { frames[frames.count - 1].index += 1 }
                if c == UInt8(ascii: "{") || c == UInt8(ascii: "[") {
                    let list = c == UInt8(ascii: "[")
                    frames.append(Frame(list: list))
                    i += 1; good = i; expect = list ? .value : .key
                } else if frame == nil {
                    return nil   // a single value: nothing to look in
                } else if c == quote {
                    let (end, closed) = CutJSON.string(b, i)
                    guard closed else { beginning = Array(b[..<end]); break scan }
                    i = end; good = i; expect = .after
                } else {
                    let end = b[i...].firstIndex { !CutJSON.isWord($0) } ?? b.count
                    let word = String(decoding: b[i..<end], as: UTF8.self), names = ["true", "false", "null"]
                    if end == i { return nil }
                    if end == b.count, !names.contains(word) {
                        guard names.contains(where: { $0.hasPrefix(word) }) || word.allSatisfy({ "0123456789+-.eE".contains($0) }) else { return nil }
                        beginning = b[..<i] + [quote] + b[i..<end]
                        break scan
                    }
                    i = end; good = i; expect = .after
                }
            case .key:
                if c == UInt8(ascii: "}"), frame?.key == nil { frames.removeLast(); i += 1; good = i; expect = .after; continue }
                guard c == quote else { return nil }
                let (end, closed) = CutJSON.string(b, i)
                guard closed else { break scan }
                frames[frames.count - 1].key = i..<end
                i = end; expect = .colon
            case .colon:
                guard c == UInt8(ascii: ":") else { return nil }
                i += 1; expect = .value
            case .after:
                guard let frame else { return nil }   // text after the whole of it
                if c == UInt8(ascii: ",") { expect = frame.list ? .value : .key }
                else if c == UInt8(ascii: frame.list ? "]" : "}") { frames.removeLast(); good = i + 1 }
                else { return nil }
                i += 1
            }
        }

        guard let last = frames.last else { return nil }
        if beginning == nil, !last.list, expect == .colon || expect == .value {
            beginning = b + Array((expect == .colon ? ":\"" : "\"").utf8)
        }
        var text = beginning.map { $0 + Array((CutJSON.mark + "\"").utf8) } ?? Array(b[..<good])
        text += frames.reversed().map { UInt8(ascii: $0.list ? "]" : "}") }
        guard let json = try? JSONSerialization.jsonObject(with: Data(text)) else { return nil }
        func step(_ f: Frame) -> String {
            f.list ? String(f.index) : f.key.flatMap { try? JSONSerialization.jsonObject(with: Data(b[$0]), options: [.fragmentsAllowed]) as? String } ?? ""
        }
        // Of two equal keys the parser keeps one, which need not be the one the cut is in: then the steps lead elsewhere.
        var inner: Any? = json
        for f in frames.dropLast() { inner = f.list ? (inner as? [Any])?.last : (inner as? [String: Any])?[step(f)] }
        let end = last.list ? (inner as? [Any])?.last : (inner as? [String: Any])?[step(last)]
        guard last.list ? inner is [Any] : inner is [String: Any], beginning == nil || (end as? String)?.hasSuffix(CutJSON.mark) == true else { return nil }
        value = json
        open = frames.dropLast().map(step)
        broken = beginning == nil ? nil : step(last)
    }

    private static func isWord(_ c: UInt8) -> Bool {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."): return true
        default: return false
        }
    }

    /// Where the string that begins at `start` ends, or, when it is not closed, where the last character of it that is
    /// whole does: the cut can be inside a UTF-8 character, an escape or a pair of them.
    private static func string(_ b: [UInt8], _ start: Int) -> (end: Int, closed: Bool) {
        var i = start + 1
        while i < b.count {
            if b[i] == UInt8(ascii: "\"") { return (i + 1, true) }
            var size = 1
            if b[i] == UInt8(ascii: "\\") {
                size = 2
                if i + 1 < b.count, b[i + 1] == UInt8(ascii: "u") {
                    size = 6
                    // Half a character: the other half is an escape too, if what follows can still be one.
                    if i + 6 <= b.count, let code = UInt16(String(decoding: b[i + 2..<i + 6], as: UTF8.self), radix: 16), (0xd800...0xdbff).contains(code),
                       Array("\\u".utf8).starts(with: b[(i + 6)...].prefix(2)) { size = 12 }
                }
            } else if b[i] >= 0xc0 {
                size = b[i] >= 0xf0 ? 4 : b[i] >= 0xe0 ? 3 : 2
            }
            if i + size > b.count { return (i, false) }
            i += size
        }
        return (i, false)
    }
}
