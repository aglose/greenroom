import Foundation

/// One thing a script an agent proposed may read of the app's traffic: one field of the JSON answers from one
/// address. The proposal names it (`reads`), the person ticks it when they approve, and `gr traffic` prints it.
/// Nothing else of the traffic reaches such a script: not a header, not what the app sent, not another field.
struct TrafficRead: Codable, Hashable {
    /// `https://login.example.com/device/code`: a scheme, a host and a path, no query. A `*` in place of the path's
    /// last part (`…/v1/sessions/*`) stands for the rest of it.
    var address: String
    /// Where the value is in the answer: `device_code`, or `data.session.id` (a number steps into a list).
    var field: String

    static let limit = 5
    /// A value longer than this is not what a sign-in waits for.
    static let valueLimit = 4096

    var label: String { "\(field) from \(address)" }

    static func validate(_ reads: [TrafficRead]) throws {
        func no(_ m: String) -> ScriptProposals.Problem { .init(message: m) }
        guard reads.count <= limit, Set(reads).count == reads.count else { throw no("reads are at most \(limit) different fields") }
        for r in reads {
            guard r.address.count <= 300,
                  r.address.range(of: "^https?://[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?(:[0-9]{1,5})?/[A-Za-z0-9._~%@+,;=/-]*\\*?\\z", options: .regularExpression) != nil,
                  parts(r.address.hasSuffix("*") ? String(r.address.dropLast()) : r.address) != nil else {
                throw no("a read's address is https://host/path with no query (\(ScreenNode.quote(r.address)) is not); a * may stand for the path's last part")
            }
            // A * is a whole part of the path, under at least one that is named: never the rest of a word or all of a host.
            guard !r.address.hasSuffix("*") || (r.address.hasSuffix("/*") && r.address.split(separator: "/").count > 3) else {
                throw no("a * stands for the last part of a path that is named before it, as in https://host/v1/sessions/* (\(ScreenNode.quote(r.address)) is not)")
            }
            guard r.field.range(of: "^[A-Za-z0-9_-]{1,64}(\\.[A-Za-z0-9_-]{1,64}){0,7}\\z", options: .regularExpression) != nil else {
                throw no("a read's field is a name in the JSON answer, with dots to step in: device_code, data.session.id (\(ScreenNode.quote(r.field)) is not)")
            }
        }
    }

    private static func parts(_ address: String) -> (scheme: String, host: String, port: Int, path: String)? {
        guard let c = URLComponents(string: address), let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = c.host?.lowercased(), !host.isEmpty else { return nil }
        return (scheme, host, c.port ?? (scheme == "https" ? 443 : 80), c.percentEncodedPath.isEmpty ? "/" : c.percentEncodedPath)
    }

    /// Whether a request went to this address. Its query is not looked at. A path that steps back (`..`) is never
    /// under a `*`: where it ends up is the server's to say.
    func matches(_ url: String) -> Bool {
        let rest = address.hasSuffix("*")
        guard let want = Self.parts(rest ? String(address.dropLast()) : address), let got = Self.parts(url),
              want.scheme == got.scheme, want.host == got.host, want.port == got.port else { return false }
        guard rest else { return got.path == want.path }
        let dots = got.path.lowercased().replacingOccurrences(of: "%2e", with: ".").split(separator: "/", omittingEmptySubsequences: false).contains { $0 == "." || $0 == ".." }
        return got.path.hasPrefix(want.path) && !dots
    }

    /// The field's value in an answer's body: a text of one line, a number or true/false. Nil when the body is not
    /// JSON, has no such field, or holds a list, an object or nothing there.
    func value(in body: Data) -> String? {
        guard var at = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) else { return nil }
        for key in field.split(separator: ".") {
            if let d = at as? [String: Any], let next = d[String(key)] { at = next }
            else if let list = at as? [Any], let i = Int(key), list.indices.contains(i) { at = list[i] }
            else { return nil }
        }
        let text: String
        if let s = at as? String { text = s }
        else if let n = at as? NSNumber { text = CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue }
        else { return nil }
        // One line: what a script prints is masked line by line, and an id or a code is never more.
        let lines = text.unicodeScalars.contains { [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }
        return text.isEmpty || lines || text.utf8.count > Self.valueLimit ? nil : text
    }
}

/// What one run of a proposed script may read of the app's traffic, and what it has read. Only answers to requests
/// the app made after the run began: a script reads what its own steps brought about, never what came before it.
/// Any thread.
final class ScriptTraffic {
    enum Answer: Equatable {
        case value(String)
        /// Not there yet: `gr traffic` asks again until its time is up.
        case waiting(String)
        /// The person is asked to allow it: `gr traffic` asks again for as long as the run lasts.
        case asking(String)
        case refused(String)
    }

    /// What the person ticked, and what of the rest of `declared` they have allowed since the run began.
    private var reads: [TrafficRead]
    /// What its proposal named: of these alone, one not ticked is asked for (`ask`) rather than refused.
    private let declared: [TrafficRead]
    private let ask: ((TrafficRead) -> ScriptReadRequests.Answer)?
    private let since: Date
    private let requests: () -> [NetEvent]
    private let detail: (Int) -> String
    private let lock = NSLock()
    /// The exchanges already looked at that do not have the field.
    private var without: [TrafficRead: Set<Int>] = [:]
    private var given: [String] = []

    /// `requests`: the simulator's exchanges, oldest first. `detail`: the engine's answer to `network detail ID`.
    /// `ask`: the person's answer about a read of `declared` they did not tick, asked of them the first time.
    init(reads: [TrafficRead], declared: [TrafficRead] = [], ask: ((TrafficRead) -> ScriptReadRequests.Answer)? = nil,
         since: Date, requests: @escaping () -> [NetEvent], detail: @escaping (Int) -> String) {
        self.reads = reads
        self.declared = declared
        self.ask = ask
        self.since = since
        self.requests = requests
        self.detail = detail
    }

    /// What the script was handed, to be masked in its output like a secret variable.
    var values: [String] { lock.withLock { given } }

    func answer(address: String, field: String) -> Answer {
        let read = TrafficRead(address: address, field: field)
        if !lock.withLock({ reads.contains(read) }) {
            // Named but not ticked: the person is asked (issue #192). Never named: refused, as the proposal was read without it.
            guard declared.contains(read) else {
                return .refused("this script may not read \(field) from \(address): its proposal did not name it in reads, so the owner was never asked. Propose the script again with it")
            }
            switch ask?(read) ?? .declined {
            case .allowed: lock.withLock { if !reads.contains(read) { reads.append(read) } }
            case .asking: return .asking("the owner is asked in Greenroom to allow this script to read \(field) from \(address)")
            case .declined: return .refused("this script may not read \(field) from \(address): the owner left it unticked and did not allow it")
            }
        }
        let skip = lock.withLock { without[read] ?? [] }
        let all = requests().filter { $0.start >= since && $0.status != 0 && read.matches($0.url) }
        for e in all.reversed() where !skip.contains(e.id) {
            // The engine did not say: asked again next time, and no older answer is taken for this one meanwhile.
            guard let body = Self.response(detail(e.id)) else { return .waiting("the newest answer from \(address) could not be read yet") }
            if let v = read.value(in: body) {
                lock.withLock { if !given.contains(v) { given.append(v) } }
                return .value(v)
            }
            lock.withLock { without[read, default: []].insert(e.id) }
        }
        return .waiting(all.isEmpty ? "no answer from \(address) since this script started"
                                    : "\(all.count) answer\(all.count == 1 ? "" : "s") from \(address) since this script started, none with \(field)")
    }

    /// The answer's body in the engine's `network detail` (JSON, the body in base64). Nil when the engine gave none.
    static func response(_ detail: String) -> Data? {
        guard let d = (try? JSONSerialization.jsonObject(with: Data(detail.utf8))) as? [String: Any] else { return nil }
        return (d["respBody"] as? String).flatMap { Data(base64Encoded: $0) } ?? Data()
    }
}

/// Where a script uses the network itself, as far as its words show: the programs and addresses a reader should
/// look at before they approve it. What it finds is marked in the review; that it finds nothing proves nothing.
/// A line that looks like a comment is looked at too: inside a quoted text it would not be one.
enum ScriptNetworkUse {
    struct Found: Equatable {
        /// Line numbers, from 1.
        var lines: [Int] = []
        /// The programs and hosts named on them, as first met.
        var names: [String] = []
        var isEmpty: Bool { lines.isEmpty }
    }

    private static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let program = regex("(?<![A-Za-z0-9_.-])(curl|wget|nc|ncat|netcat|socat|ssh|scp|sftp|rsync|telnet|ftp)(?![A-Za-z0-9_-])")
    private static let device = regex("/dev/(tcp|udp)/([A-Za-z0-9.-]+)?")
    private static let url = regex("(?i)\\b(?:https?|wss?|ftp)://([A-Za-z0-9.-]+)")
    private static let library = regex("\\b(urllib|http\\.client|httpx|aiohttp|requests\\.(?:get|post|put|patch|delete|request|Session)|socket\\.|Net::HTTP|open-uri|URLSession|XMLHttpRequest|fetch\\(|require\\(['\"](?:node:)?(?:https?|net)['\"]\\))")
    /// gr's own addresses are the app's, not the script's: the one it reads the traffic of, and a deep link. A web
    /// address it has the simulator open is marked like any other: what is in it goes to that server.
    private static let app = regex("(?<![A-Za-z0-9_./-])gr\\s+(?:traffic\\s+|open\\s+(?![\"']?(?i:https?|wss?|ftp):))(?:\"[^\"]*\"|'[^']*'|\\S+)")

    static func find(in body: String) -> Found {
        var found = Found()
        func note(_ name: String) { if !name.isEmpty, !found.names.contains(name) { found.names.append(name) } }
        for (i, line) in body.components(separatedBy: "\n").enumerated() {
            if i == 0, line.hasPrefix("#!") { continue }
            let ns = line as NSString, whole = NSRange(location: 0, length: ns.length)
            var hit = false
            for m in program.matches(in: line, range: whole) { hit = true; note(ns.substring(with: m.range(at: 1))) }
            for m in device.matches(in: line, range: whole) {
                hit = true
                note(m.range(at: 2).location == NSNotFound ? "/dev/" + ns.substring(with: m.range(at: 1)) : ns.substring(with: m.range(at: 2)))
            }
            for m in library.matches(in: line, range: whole) { hit = true; note(ns.substring(with: m.range(at: 1)).trimmingCharacters(in: CharacterSet(charactersIn: "(."))) }
            let own = app.stringByReplacingMatches(in: line, range: whole, withTemplate: "gr") as NSString
            for m in url.matches(in: own as String, range: NSRange(location: 0, length: own.length)) { hit = true; note(own.substring(with: m.range(at: 1)).lowercased()) }
            if hit { found.lines.append(i + 1) }
        }
        return found
    }

    /// "curl, login.example.com and 2 more".
    static func words(_ f: Found) -> String {
        let shown = f.names.prefix(4).joined(separator: ", ")
        return f.names.count > 4 ? shown + " and \(f.names.count - 4) more" : shown
    }
}
