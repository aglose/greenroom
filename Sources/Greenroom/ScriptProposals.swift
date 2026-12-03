import CryptoKit
import Foundation

/// A script an agent proposed (`propose_script`): its words, kept apart from the scripts that can run until the
/// person has read the whole of it and approved it (ScriptReview).
struct ScriptProposal: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var body: String
    /// The Variables it asks for. It gets those of them the person ticks, and no other.
    var variables: [String]
    /// What it asks to read of the app's traffic (`gr traffic`). It reads those of them the person ticks, and no other.
    var reads: [TrafficRead] = []
    /// The agent's word on what it is for.
    var why: String
    /// The worktree of the session it was proposed from, if any.
    var worktree: String?
    var date: Date
    var declined = false
    /// It took the place of an earlier proposal of this name that waited, which the person is told (#224).
    var replaced = false

    var digest: String { Scripts.digest(Data(body.utf8)) }
}

extension ScriptProposal {
    /// One written before proposals had `reads` has none.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        body = try c.decode(String.self, forKey: .body)
        variables = try c.decode([String].self, forKey: .variables)
        reads = try c.decodeIfPresent([TrafficRead].self, forKey: .reads) ?? []
        why = try c.decode(String.self, forKey: .why)
        worktree = try c.decodeIfPresent(String.self, forKey: .worktree)
        date = try c.decode(Date.self, forKey: .date)
        declined = try c.decodeIfPresent(Bool.self, forKey: .declined) ?? false
        replaced = try c.decodeIfPresent(Bool.self, forKey: .replaced) ?? false
    }
}

/// The proposals waiting for the person, and those they declined (so the same one is not asked again).
/// `<state>/script-proposals.json`, never the scripts folder: nothing here runs. Any thread.
final class ScriptProposals {
    static let shared = ScriptProposals()
    static let changed = Notification.Name("GreenroomScriptProposalsChanged")
    static let pendingLimit = 10
    /// The whole of it is meant to be read before it is approved.
    static let bodyLimit = 16_384

    struct Problem: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    private let lock = NSLock()
    private var loaded: [ScriptProposal]?
    private var file: URL { Engine.shared.state.appendingPathComponent("script-proposals.json") }

    private func all() -> [ScriptProposal] {   // with the lock held
        if let loaded { return loaded }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let read = (try? Data(contentsOf: file)).flatMap { try? d.decode([ScriptProposal].self, from: $0) } ?? []
        // The file is not trusted to hold only what `propose` let in.
        let ok = read.filter { p in (try? Self.validate(name: p.name, body: p.body, variables: p.variables, reads: p.reads)) != nil }
        loaded = ok
        return ok
    }

    private func save(_ list: [ScriptProposal]) {   // with the lock held
        loaded = list
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        e.dateEncodingStrategy = .iso8601
        if let d = try? e.encode(list) {
            try? d.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    var pending: [ScriptProposal] { lock.lock(); defer { lock.unlock() }; return all().filter { !$0.declined } }
    var declined: [ScriptProposal] { lock.lock(); defer { lock.unlock() }; return all().filter(\.declined) }
    func pending(worktree: String) -> [ScriptProposal] { pending.filter { $0.worktree == worktree } }

    // MARK: What may be proposed

    /// Throws unless the name is plain, the variables are ones the person can have, what it reads of the traffic is a
    /// field of a named address, and everything in the body can be seen: no control characters, and none that are
    /// invisible or reorder the text around them.
    static func validate(name: String, body: String, variables: [String], reads: [TrafficRead] = []) throws {
        func no(_ m: String) -> Problem { Problem(message: m) }
        guard name.range(of: "^[a-z0-9][a-z0-9_-]{0,47}(\\.(sh|py|rb|js))?$", options: .regularExpression) != nil else {
            throw no("name is a file name such as sign-in-myapp.sh: lower-case letters, digits, - and _, then .sh, .py, .rb or .js")
        }
        guard body.hasPrefix("#!/") else { throw no("body starts with #! and the program that runs it: #!/bin/bash") }
        guard body.utf8.count <= bodyLimit else { throw no("body is at most \(bodyLimit) bytes: the owner reads all of it") }
        for u in body.unicodeScalars {
            if u == "\n" || u == "\t" { continue }
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned:
                throw no("body has a character that cannot be seen (U+\(String(u.value, radix: 16, uppercase: true))): the owner must see all of it")
            case .spaceSeparator where u != " ":
                throw no("body has a space that is not a plain one (U+\(String(u.value, radix: 16, uppercase: true)))")
            default:
                if u.properties.isDefaultIgnorableCodePoint { throw no("body has a character that cannot be seen (U+\(String(u.value, radix: 16, uppercase: true))): the owner must see all of it") }
            }
        }
        guard variables.count <= 20, Set(variables).count == variables.count else { throw no("variables are at most 20 different names") }
        for v in variables where !Variables.isValid(v) { throw no("\(ScreenNode.quote(v)) can't be a variable's name") }
        try TrafficRead.validate(reads)
    }

    /// Why a script of this name may not be written: the file is the owner's own, or they changed it.
    static func refusal(name: String) throws {
        let url = Scripts.folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil else { return }
        let grant = try Scripts.grant(name)
        guard let grant, grant.proposed else { throw Problem(message: "\(name) is the owner's own script: choose another name") }
        guard Scripts.digest(url) == grant.digest else { throw Problem(message: "the owner has changed \(name) since it was approved: choose another name") }
    }

    // MARK: Proposing

    /// What became of it: waiting for the person (again, or in place of an earlier one of this name), or nothing to do.
    enum Outcome: Equatable { case waiting(replaced: Bool), already }

    func propose(name: String, body: String, variables: [String], reads: [TrafficRead] = [], why: String, worktree: String?) throws -> Outcome {
        try Self.validate(name: name, body: body, variables: variables, reads: reads)
        try Self.refusal(name: name)
        var new = ScriptProposal(id: UUID().uuidString, name: name, body: body, variables: variables, reads: reads, why: why, worktree: worktree, date: Date())
        if let g = try Scripts.grant(name), g.proposed, g.allowed, g.digest == new.digest, Set(variables).isSubset(of: g.declared), Set(reads).isSubset(of: g.declaredReads),
           FileManager.default.fileExists(atPath: Scripts.folder.appendingPathComponent(name).path) { return .already }
        lock.lock(); defer { lock.unlock() }
        var list = all()
        if list.contains(where: { $0.declined && $0.name == name && $0.digest == new.digest && Set($0.variables) == Set(variables) && Set($0.reads) == Set(reads) }) {
            throw Problem(message: "the owner declined \(name) as it is: ask them what to change")
        }
        let old = list.first { !$0.declined && $0.name == name }
        if let old, let other = old.worktree, other != worktree { throw Problem(message: "another session's agent has proposed a \(name), which waits for the owner: choose another name") }
        // The same again (an agent asking twice) is the one that waits: nothing replaced, and the id an open review
        // window approves stays the one in the list.
        if let old, old.digest == new.digest, Set(old.variables) == Set(variables), Set(old.reads) == Set(reads) { return .waiting(replaced: false) }
        if old == nil, list.filter({ !$0.declined }).count >= Self.pendingLimit { throw Problem(message: "\(Self.pendingLimit) scripts wait for the owner already") }
        list.removeAll { !$0.declined && $0.name == name }
        new.replaced = old != nil
        list.append(new)
        save(list)
        return .waiting(replaced: old != nil)
    }

    // MARK: The person's answer

    /// The person approved `p` as they saw it, giving it `ticked` of its variables and `reads` of what it asked to
    /// read of the traffic. What is written and pinned is `p.body`, whatever was proposed since: a newer proposal of
    /// the name stays, to be approved by itself.
    func accept(_ p: ScriptProposal, variables ticked: [String], reads: [TrafficRead] = []) throws {
        try Self.validate(name: p.name, body: p.body, variables: p.variables, reads: p.reads)
        try Self.refusal(name: p.name)
        // The grant before the file: a file with no grant would be the owner's own script, with every variable.
        try Scripts.setGrant(p.name, .init(digest: p.digest, allowed: true, proposed: true, declared: p.variables, variables: ticked.filter(p.variables.contains),
                                           declaredReads: p.reads, reads: reads.filter(p.reads.contains)))
        Scripts.prepareFolder()
        let url = Scripts.folder.appendingPathComponent(p.name)
        try Data(p.body.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        lock.lock(); defer { lock.unlock() }
        // A newer one of the name that waits replaces nothing that waits any more.
        save(all().filter { $0.id != p.id }.map { var q = $0; if q.name == p.name { q.replaced = false }; return q })
    }

    func decline(_ p: ScriptProposal) {
        lock.lock(); defer { lock.unlock() }
        var list = all().filter { $0.id != p.id }
        var d = p
        d.declined = true
        list.append(d)
        // The last few answers are enough to stop the same question.
        let old = list.filter(\.declined).dropLast(30).map(\.id)
        save(list.filter { !old.contains($0.id) })
    }

    /// For a check: as if nothing was ever proposed, or read again from the file.
    func reset(forget: Bool) {
        lock.lock(); defer { lock.unlock() }
        loaded = nil
        if forget { save([]) } else { DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) } }
    }
}

/// The control channel a proposed script gets in place of the engine's: the commands that act on and read the
/// screen as an agent may, and nothing else. The engine's own takes more (the app's traffic, files to write, quit).
/// `traffic ADDRESS FIELD` is answered here, never by the engine: one value the person allowed (ScriptTraffic).
final class ScriptChannel {
    let port: Int
    let token = UUID().uuidString
    private let lock = NSLock()
    private var ended = false
    private var open: Set<Int32> = []
    private let send: (String) -> String
    private let traffic: ScriptTraffic?

    static let allowed: [NSRegularExpression] = [
        "ping|nodes|activity|back|home",
        "tap -?[0-9]{1,5} -?[0-9]{1,5}",
        "swipe( -?[0-9]{1,5}){4}( [0-9]{1,5})?",
        "key [A-Za-z0-9_]{1,24}( [0-9]{1,2})?( (ctrl|shift|alt|meta)){0,4}",
        "type64 [A-Za-z0-9+/=]{0,60000}",
        "open [^\\s:]+:\\S*",
    ].map { try! NSRegularExpression(pattern: "\\A(?:" + $0 + ")\\z") }

    static func allows(_ command: String) -> Bool {
        allowed.contains { $0.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)) != nil }
    }

    /// What `traffic ADDRESS FIELD` is answered with: `value64` and the value in base64, `wait` and why there is
    /// none yet, `ask` while the person is asked to allow it, or an error.
    static func answer(_ line: String, from traffic: ScriptTraffic?) -> String {
        let p = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 3, !p[1].isEmpty, !p[2].isEmpty else { return "error: traffic takes an address and a field: gr traffic https://login.example.com/device/code device_code" }
        guard let traffic else { return "error: this script reads none of the app's traffic" }
        switch traffic.answer(address: p[1], field: p[2]) {
        case .value(let v): return "value64 " + Data(v.utf8).base64EncodedString()
        case .waiting(let why): return "wait " + why
        case .asking(let why): return "ask " + why
        case .refused(let why): return "error: " + why
        }
    }

    /// `send`: one command to the simulator, its answer back. Called on this channel's own threads.
    init?(send: @escaping (String) -> String, traffic: ScriptTraffic? = nil) {
        self.send = send
        self.traffic = traffic
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        _ = fcntl(s, F_SETFD, FD_CLOEXEC)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        var len = size
        let ok = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, size) == 0 && listen(s, 16) == 0 && getsockname(s, $0, &len) == 0 }
        }
        guard ok else { close(s); return nil }
        port = Int(UInt16(bigEndian: addr.sin_port))
        let t = Thread { [weak self] in
            defer { close(s) }   // here alone, so the number is never another file's while this still waits on it
            while true {
                var p = pollfd(fd: s, events: Int16(POLLIN), revents: 0)
                let n = poll(&p, 1, 250)
                if self?.over ?? true { return }
                if n <= 0 { continue }
                let c = accept(s, nil, nil)
                if c < 0 { continue }
                guard let self, self.keep(c) else { close(c); return }
                let one = Thread { [weak self] in self?.serve(c) }
                one.name = "greenroom-script-channel"
                one.start()
            }
        }
        t.name = "greenroom-script-listener"
        t.start()
    }

    /// No command is taken after this.
    func end() {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { return }
        ended = true
        for c in open { shutdown(c, SHUT_RDWR) }
    }

    deinit { end() }

    private var over: Bool { lock.lock(); defer { lock.unlock() }; return ended }

    private func keep(_ c: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { return false }
        _ = fcntl(c, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        open.insert(c)
        return true
    }

    private func serve(_ c: Int32) {
        defer { lock.lock(); open.remove(c); close(c); lock.unlock() }
        var known = false
        while let line = Self.line(c) {
            if over { return }
            let answer: String
            if !known {
                guard line == "auth " + token else { _ = Self.write(c, "error: not this script's simulator"); return }
                known = true
                answer = "ok"
            } else if line.hasPrefix("traffic ") {
                answer = Self.answer(line, from: traffic)
            } else if Self.allows(line) {
                answer = send(line).replacingOccurrences(of: "\n", with: " ")
            } else {
                answer = "error: a script an agent proposed cannot send \(line.split(separator: " ").first ?? "that")"
            }
            guard Self.write(c, answer) else { return }
        }
    }

    private static func line(_ c: Int32) -> String? {
        var bytes: [UInt8] = []
        var b: UInt8 = 0
        while bytes.count < 65_536 {
            guard read(c, &b, 1) == 1 else { return nil }
            if b == 10 { return String(decoding: bytes, as: UTF8.self) }
            bytes.append(b)
        }
        return nil
    }

    private static func write(_ c: Int32, _ text: String) -> Bool {
        let data = Array((text + "\n").utf8)
        var sent = 0
        while sent < data.count {
            let n = data.withUnsafeBytes { Darwin.write(c, $0.baseAddress! + sent, data.count - sent) }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}

// MARK: - The tool

extension AgentTools {
    static let proposeTool: (name: String, description: String, schema: [String: Any]) = (
        "propose_script", "Propose a script for the owner to approve (a sign-in, when scripts lists none): they read all of it in Greenroom, and only then can "
            + "run_script run it, exactly as they saw it. It gets only the variables you name and they tick, as environment variables: never put a password in it. "
            + "gr on its PATH drives the simulator: gr wait TEXT [SECONDS], gone TEXT, tap-text TEXT, type TEXT, key ENTER, tap X Y, swipe X1 Y1 X2 Y2, back, home, "
            + "open URL, nodes, activity. Of the app's traffic it sees only what reads names and the owner ticks: gr traffic ADDRESS FIELD [SECONDS] prints that "
            + "field (one line) of the newest JSON answer from that address to a request made after the script started (a device-code sign-in's id), masked in its output; "
            + "a read named here that the owner left unticked is asked of them when the script makes it, and gr traffic waits for their answer. "
            + "It may use the network itself (curl, to approve a device code): the owner is shown those lines. "
            + "Proposing the same name again replaces what waits; an approved one keeps running as it was until the new one is approved.",
        schema(["name": ["type": "string", "description": "a file name: sign-in-myapp.sh"],
                "body": ["type": "string", "description": "the whole script, starting with #!/bin/bash"],
                "variables": ["type": "array", "items": ["type": "string"], "description": "the owner's variables it needs, by name (scripts lists them; one that is not there yet, they can add)"],
                "reads": ["type": "array", "description": "what it reads of the app's traffic with gr traffic, 5 at most: one field of the JSON answers from one address each",
                          "items": ["type": "object", "required": ["address", "field"], "properties": [
                              "address": ["type": "string", "description": "https://login.example.com/device/code: no query; a * may stand for the path's last part (…/sessions/*)"],
                              "field": ["type": "string", "description": "device_code, or data.session.id"]]]],
                "why": ["type": "string", "description": "what it is for, in a sentence"], "worktree": worktree], required: ["name", "body", "why"], sim: false))

    func proposeScript(_ args: [String: Any], _ connection: Connection) throws -> String {
        guard let name = args["name"] as? String, let body = args["body"] as? String else { throw Failure(message: "propose_script needs name and body") }
        let why = (args["why"] as? String ?? "").components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !why.isEmpty, why.count <= 300 else { throw Failure(message: "why says what the script is for, in a sentence (300 characters at most)") }
        let text = body.hasSuffix("\n") ? body : body + "\n"
        var reads: [TrafficRead] = []
        if let given = args["reads"] {
            guard let list = given as? [[String: Any]] else { throw Failure(message: "reads is a list of {address, field}") }
            reads = try list.map { r in
                guard let address = r["address"] as? String, let field = r["field"] as? String else { throw Failure(message: "each of reads has an address and a field") }
                return TrafficRead(address: address, field: field)
            }
        }
        let outcome: ScriptProposals.Outcome
        do {
            outcome = try ScriptProposals.shared.propose(name: name, body: text, variables: args["variables"] as? [String] ?? [], reads: reads, why: why, worktree: connection.session?.worktree.path)
        } catch let p as ScriptProposals.Problem { throw Failure(message: p.message) }
        guard case .waiting(let replaced) = outcome else { return "\(name) is approved as it is: run_script runs it" }
        DispatchQueue.main.async { [weak self] in
            // The toast goes after a while; the top bar's chip (ScriptsChip) stays while it waits.
            let said = why.count > 90 ? why.prefix(89) + "…" : why
            self?.workbench?.toast.show((replaced ? "An agent replaced the script \(name) that waits" : "An agent proposed the script \(name)") + ": " + said, action: "Review…") {
                if let p = ScriptProposals.shared.pending.first(where: { $0.name == name }) { ScriptReviewWindow.show(p) }
            }
            self?.workbench?.sessions.onChange?()
        }
        return "\(name) waits for the owner to read and approve it in Greenroom" + (replaced ? " (in place of the one that waited)" : "")
            + ". It cannot run before that: ask them, and call scripts to see whether they have. Do not run its commands another way."
    }
}
