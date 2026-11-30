import Foundation
import os
import Network

/// The agent interface: the Model Context Protocol, served by the running app so an agent and the person at the Mac
/// work on the same simulators. It listens on this Mac's loopback interface only, on a port of the system's
/// choosing, and answers only requests that carry the token it wrote to a file readable by the user alone
/// (`agent.json` in the state folder). A request with an `Origin` header, which every browser adds to a page's
/// cross-site request, is refused: no web page can drive it. Agents reach it through `Greenroom --mcp` (AgentShim).
final class AgentServer {
    static let modern = "2026-07-28"
    static let legacy = ["2025-11-25", "2025-06-18"]
    static let info: [String: Any] = ["name": "greenroom", "title": Variant.name, "version": "1"]

    let tools = AgentTools()
    private var listener: NWListener?
    private let token: String
    private let queue = DispatchQueue(label: "greenroom-agent-connections")
    /// Tool calls run off the main thread (they wait for answers delivered there), one at a time in each lane: a
    /// lane for each simulator, one for each launch's target, and one for each agent's other calls. So an agent
    /// that waits on one device does not hold up another agent's device, and two calls never act on one simulator
    /// at once.
    private var lanes: [String: DispatchQueue] = [:]
    private let lanesLock = NSLock()
    /// Finds lanes: resolving a call's simulator asks the main thread, which must not be done on the connection queue.
    private let router = DispatchQueue(label: "greenroom-agent-router")

    private func lane(_ key: String) -> DispatchQueue {
        lanesLock.lock(); defer { lanesLock.unlock() }
        if let q = lanes[key] { return q }
        let q = DispatchQueue(label: "greenroom-agent-tools." + key)
        lanes[key] = q
        return q
    }

    /// The lane a message runs in.
    static func laneKey(_ message: [String: Any], hint: (cwd: URL?, parent: Int32?), tools: AgentTools) -> String {
        let mine = "agent:\(hint.parent.map(String.init) ?? "-")|\(hint.cwd?.path ?? "-")"
        guard message["method"] as? String == "tools/call", let params = message["params"] as? [String: Any], let name = params["name"] as? String else { return mine }
        let args = params["arguments"] as? [String: Any] ?? [:]
        if let sim = args["sim"] as? String, !sim.isEmpty { return "sim:" + sim }
        let place = named(args, hint)
        if let place, AgentTools.drives(name, args) {   // that worktree's simulator
            guard let s = DispatchQueue.main.sync(execute: { tools.workbench?.sessions.session(atWorktree: place) }), let sim = tools.simulator(ofSession: s) else { return mine }
            return "sim:" + tools.id(sim)
        }
        if AgentTools.driving.contains(name) || name == "close" || AgentTools.savesCheckpoint(name, args), let s = try? tools.sim(args) { return "sim:" + tools.id(s) }
        // A launch waits for its app to start: beside other agents' launches, but one at a time for one target.
        if name == "launch" {
            return "launch:" + ((args["apk"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (place ?? hint.cwd)?.resolvingSymlinksInPath().path ?? "-")
        }
        return mine
    }
    /// build and changes wait for minutes: they must not hold up the other tools' answers.
    private let slow = DispatchQueue(label: "greenroom-agent-slow-tools", attributes: .concurrent)
    private(set) var port: UInt16 = 0
    /// Called on the main thread when an agent first talks to the server.
    var onClient: ((String) -> Void)?
    /// Called on the main thread once the endpoint listens (the waiting stage says so).
    var onReady: (() -> Void)?

    static var file: URL { Engine.shared.state.appendingPathComponent("agent.json") }

    init() {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        token = bytes.map { String(format: "%02x", $0) }.joined()
    }

    func start() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, case .ready = state, let port = listener.port?.rawValue else { return }
            self.port = port
            self.publish()
            DispatchQueue.main.async { self.onReady?() }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        // Only this copy's own word is taken back: another copy on the same state folder may have published since,
        // and agents reach that one.
        if let data = try? Data(contentsOf: AgentServer.file),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let pid = json["pid"] as? Int, pid != Int(ProcessInfo.processInfo.processIdentifier) { return }
        try? FileManager.default.removeItem(at: AgentServer.file)
    }

    /// Where the server is and the token it wants, for the shim: a file only the user can read.
    private func publish() {
        try? Engine.shared.prepare()
        let json: [String: Any] = ["port": Int(port), "token": token, "pid": Int(ProcessInfo.processInfo.processIdentifier)]
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return }
        let file = AgentServer.file
        try? FileManager.default.removeItem(at: file)
        FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    // MARK: HTTP

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if buffer.count > 8 << 20 { self.respond(connection, 413, "too large"); return }
            guard let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if done || error != nil { connection.cancel() } else { self.read(connection, buffer: buffer) }
                return
            }
            let head = String(decoding: buffer[..<headEnd.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for line in head.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let length = Int(headers["content-length"] ?? "0") ?? 0
            let body = buffer[headEnd.upperBound...]
            if body.count < length {
                if done || error != nil { connection.cancel() } else { self.read(connection, buffer: buffer) }
                return
            }
            self.handle(connection, requestLine: head.first ?? "", headers: headers, body: Data(body.prefix(length)))
        }
    }

    private func handle(_ connection: NWConnection, requestLine: String, headers: [String: String], body: Data) {
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { respond(connection, 400, "bad request"); return }
        // A browser adds Origin to a page's request to another site, and cannot be told not to.
        if headers["origin"] != nil { respond(connection, 403, "requests from web pages are refused"); return }
        let host = headers["host"] ?? ""
        guard host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else { respond(connection, 403, "wrong host"); return }
        guard parts[0] == "POST", parts[1] == "/mcp" else { respond(connection, 404, "not found"); return }
        guard let given = headers["authorization"], AgentServer.same(given, "Bearer \(token)") else {
            respond(connection, 401, "the token in agent.json is required")
            return
        }
        guard let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            respond(connection, 200, json: ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]])
            return
        }
        // `greenroom hook EVENT`: a harness saying where its turn is. A note, not a call: it registers no
        // connection, adds no repository and gets no answer.
        if message["method"] as? String == "greenroom/hook" {
            let params = message["params"] as? [String: Any] ?? [:]
            DispatchQueue.main.async { [weak self] in
                guard let self, let event = HookLog.shared.add(params) else { self?.respond(connection, 202, ""); return }
                // A turn's end, from a hook that can pass an answer on (`answers`): what the person said and the
                // agent has not been given goes back with it, and the harness carries on with the turn.
                var say: String?
                if params["answers"] as? Bool == true, HookSessions.kind(event.event) == .turnEnd,
                   let s = self.tools.workbench?.sessions.session(containing: event.cwd) {
                    var parts: [String] = []
                    if let notice = self.tools.takeNotice(s.worktree.path) { parts.append("From Greenroom: " + notice) }
                    if let given = WorkStore.shared.deliver(s.worktree.path, via: "turn end") {
                        parts.append("The person at the Mac answered in Greenroom.\n" + WorkStore.words(given, paths: true).text)
                    }
                    if !parts.isEmpty { say = parts.joined(separator: "\n") }
                }
                HookSessions.shared.heard(event, continues: say != nil)
                self.tools.workbench?.agentChanged()
                if let say { self.respond(connection, 200, json: ["say": say]) } else { self.respond(connection, 202, "") }
            }
            return
        }
        // Hints from a local program that already holds the token: they select a row and grant nothing.
        let hint = AgentServer.hint(headers)
        let isSlow = message["method"] as? String == "tools/call"
            && AgentTools.slow.contains(((message["params"] as? [String: Any])?["name"] as? String) ?? "")
        let asked = Date()
        let run = { [weak self] in
            guard let self else { return }
            var spent = Spent()
            spent.turn = Date().timeIntervalSince(asked)
            let isCall = message["method"] as? String == "tools/call"
            let args = (message["params"] as? [String: Any])?["arguments"] as? [String: Any] ?? [:]
            let who = isCall ? self.connect(hint, worktree: AgentServer.named(args, hint), &spent) : self.note(hint)
            let found = Date()
            let answer = self.dispatch(message, connection: who)
            spent.tool = Date().timeIntervalSince(found)
            if isCall, let name = (message["params"] as? [String: Any])?["name"] as? String,
               AgentTools.tools.contains(where: { $0.name == name }), let line = spent.line(name) {   // a tool's own name only: never text a caller made up
                AgentServer.log.notice("\(line, privacy: .public)")
            }
            if let answer { self.respond(connection, 200, json: answer) }
            else { self.respond(connection, 202, "") }   // a notification: nothing to answer
        }
        if isSlow { slow.async(execute: run); return }
        router.async { [weak self] in
            guard let self else { return }
            self.lane(AgentServer.laneKey(message, hint: hint, tools: self.tools)).async(execute: run)
        }
    }

    /// What the shim said about itself: its working folder and its parent's process id. Both optional (an older
    /// shim sends neither), and a folder that is not an absolute path to a folder is dropped.
    static func hint(_ headers: [String: String]) -> (cwd: URL?, parent: Int32?) {
        var cwd: URL?
        if let raw = headers["x-greenroom-cwd"]?.removingPercentEncoding, raw.hasPrefix("/"), !raw.contains("\0") {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: raw, isDirectory: &isDir), isDir.boolValue { cwd = URL(fileURLWithPath: raw, isDirectory: true) }
        }
        let parent = headers["x-greenroom-parent"].flatMap { Int32($0) }.flatMap { $0 > 0 ? $0 : nil }
        return (cwd, parent)
    }

    /// One shim: found again by its parent process (the agent) and its folder, so several agents in different
    /// worktrees stay apart. `session` is the worktree the folder is in, if it is in one of an added repository.
    private var known: [String: AgentTools.Connection] = [:]
    private let knownLock = NSLock()

    /// Every connection seen since the app started (the agent's parent process id is kept for W1 to join with
    /// Claude Code's own session files).
    var connections: [AgentTools.Connection] { knownLock.lock(); defer { knownLock.unlock() }; return Array(known.values) }

    private static func key(_ hint: (cwd: URL?, parent: Int32?)) -> String { "\(hint.parent.map(String.init) ?? "-")|\(hint.cwd?.path ?? "-")" }

    /// The folder a call's `worktree` argument names (a relative one from the caller's own folder); nil: it has none.
    static func named(_ args: [String: Any], _ hint: (cwd: URL?, parent: Int32?)) -> URL? {
        guard let raw = (args["worktree"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty, !raw.contains("\0") else { return nil }
        let path = (raw as NSString).expandingTildeInPath
        return (path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true)
                                    : URL(fileURLWithPath: path, isDirectory: true, relativeTo: hint.cwd)).standardizedFileURL
    }

    private func note(_ hint: (cwd: URL?, parent: Int32?)) -> AgentTools.Connection {
        var c = AgentTools.Connection(cwd: hint.cwd, parent: hint.parent)
        let key = AgentServer.key(hint)
        knownLock.lock(); defer { knownLock.unlock() }
        // Agents that have exited are forgotten.
        known = known.filter { $0.value.parent.map { kill($0, 0) == 0 || errno == EPERM } ?? true }
        if let old = known[key] { c.session = old.session; c.worktrees = old.worktrees }
        known[key] = c
        return c
    }

    /// Where a tool call's time went, in seconds: waiting for its turn in its lane, then finding its session (git,
    /// the main thread, adding its repository), then the tool itself. A call that was slow before its tool began,
    /// or slow in all, says so in this Mac's system log: the tool's name and these numbers, nothing of what it was
    /// given or answered. That is how a slow call is told apart afterwards (issue 112), since nothing can be
    /// attached to the release app to look. Read with
    /// `log show --last 1h --predicate 'subsystem == "io.github.aglose.greenroom" AND category == "agent"'`.
    private static let log = Logger(subsystem: "io.github.aglose.greenroom", category: "agent")
    struct Spent {
        var turn = 0.0, git = 0.0, main = 0.0, adopt = 0.0, tool = 0.0
        /// Before its tool began, a call is only waiting: over this is worth a line.
        static let slowBefore = 2.0
        /// `launch`, `build`, `review` and others wait by design: only a long call is worth a line for its tool's time.
        static let slowInAll = 30.0

        func line(_ name: String) -> String? {
            let before = turn + git + main + adopt
            guard before >= Spent.slowBefore || before + tool >= Spent.slowInAll else { return nil }
            func s(_ t: Double) -> String { String(format: "%.1f s", t) }
            return "agent call \(name) took \(s(before + tool)): \(s(turn)) waiting for its turn, \(s(git)) in git and "
                + "\(s(main)) for the main thread finding its session, \(s(adopt)) adding its repository, \(s(tool)) in the tool"
        }
    }

    /// The connection of a request, tied to the session of its folder, or for this call alone to the worktree it
    /// names. (Not from then on: subagents share a shim, and one's switch would move the others.) On the tool queue,
    /// never the main thread.
    private func connect(_ hint: (cwd: URL?, parent: Int32?), worktree: URL?, _ spent: inout Spent) -> AgentTools.Connection {
        var c = note(hint)
        c.session = nil
        let key = AgentServer.key(hint)
        if let worktree {
            c.asked = true
            (c.session, c.why) = tie(worktree, cwd: hint.cwd, &spent)
            guard let s = c.session else { return c }
            c.worktrees.insert(s.worktree.path)
            // What is kept is still the folder's own session: only that this agent works in that worktree too is added.
            knownLock.lock(); known[key]?.worktrees.insert(s.worktree.path); knownLock.unlock()
            return c
        }
        if let cwd = hint.cwd {
            let began = Date()
            let top = tools.blocking { await Git.toplevel(of: cwd) }
            spent.git = Date().timeIntervalSince(began)
            if let top {
                c.session = onMain(&spent) { tools.workbench?.sessions.session(atWorktree: top) }
                if c.session == nil { (c.session, c.why) = adopt(top, &spent) }
            }
        }
        knownLock.lock()
        if let now = known[key] { c.worktrees = now.worktrees }   // one named meanwhile, by another of its calls
        known[key] = c
        knownLock.unlock()
        return c
    }

    /// Asks the main thread, and counts the wait.
    private func onMain<T>(_ spent: inout Spent, _ body: () -> T) -> T {
        let asked = Date()
        defer { spent.main += Date().timeIntervalSince(asked) }
        return DispatchQueue.main.sync(execute: body)
    }

    /// The session of the worktree a call names, or why it has none: it must be a worktree of the repository the
    /// agent was started in. One Greenroom does not list yet is brought as a call made from inside it would be.
    private func tie(_ folder: URL, cwd: URL?, _ spent: inout Spent) -> (Session?, String?) {
        // All of it is git but what the main thread and adding the repository took.
        let began = Date(), others = spent.main + spent.adopt
        defer { spent.git += Date().timeIntervalSince(began) - (spent.main + spent.adopt - others) }
        guard let cwd, let home = tools.blocking({ await Git.mainCheckout(of: cwd)?.resolvingSymlinksInPath() }) else {
            return (nil, "worktree names another worktree of the repository the agent was started in, and it was not started in one")
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            return (nil, "worktree: there is no folder \(folder.path)")
        }
        let repository = tools.blocking { await Git.commonDir(containing: cwd) }
        guard let top = tools.blocking({ await Git.toplevel(of: folder) }), repository != nil, tools.blocking({ await Git.commonDir(containing: folder) }) == repository,
              !onMain(&spent, { tools.workbench?.sessions.mainBuilds.isTrunk(top) ?? false }) else {
            return (nil, "worktree: \(folder.path) is not a worktree of \(home.lastPathComponent), the repository the agent was started in (git worktree list has them)")
        }
        // Not the worktree a folder inside happens to be in: what is left of a removed worktree under the main checkout is not the main checkout.
        guard AgentServer.sameFolder(folder, top) else {
            return (nil, "worktree: \(folder.path) is a folder inside the worktree \(top.path): pass the worktree's own path")
        }
        if let s = onMain(&spent, { tools.workbench?.sessions.session(atWorktree: top) }) { return (s, nil) }
        let (session, why) = adopt(top, &spent)
        return (session, session == nil ? "worktree: \(folder.path) is not a worktree of a repository added to Greenroom" + (why.map { " (\($0))" } ?? "") : nil)
    }

    /// One folder, however its path is written (a symbolic link, another letter case).
    private static func sameFolder(_ a: URL, _ b: URL) -> Bool {
        let id = { (u: URL) in try? u.resolvingSymlinksInPath().resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier }
        guard let x = id(a), let y = id(b) else { return false }
        return x.isEqual(y)
    }

    /// A repository adds itself (AgentAdoption): a call from a worktree no session has adds its repository, when the
    /// worktree holds an Android app, the person did not remove that repository, and agents are not paused. A new
    /// worktree of a repository already added is only shown. Answers the session, or why there is none. On the tool
    /// queue, never the main thread.
    private func adopt(_ top: URL, _ spent: inout Spent) -> (Session?, String?) {
        let began = Date()
        defer { spent.adopt += Date().timeIntervalSince(began) }
        guard AgentAdoption.enabled, let sessions = DispatchQueue.main.sync(execute: { tools.workbench?.sessions }) else { return (nil, nil) }
        let done = DispatchSemaphore(value: 0)
        var found: URL?
        Task.detached { found = await Git.mainCheckout(of: top)?.resolvingSymlinksInPath(); done.signal() }
        done.wait()
        guard let root = found else { return (nil, nil) }
        let name = root.lastPathComponent
        let known = DispatchQueue.main.sync { sessions.workspace(at: root) != nil }
        if !known {
            if AgentAdoption.isRemoved(root) {
                return (nil, "\(name) was removed from Greenroom by the person at the Mac: only they can add it back, with File > Add Repository…")
            }
            if tools.paused || AgentCheckHooks.pausedByCheck { return (nil, "agents are paused, so \(name) was not added") }
            // An agent that launches an APK by its path from some other repository adds nothing.
            guard AndroidProject.isApp(top) else { return (nil, "no Android app was found in \(top.lastPathComponent), so it was not added") }
        }
        let task = DispatchQueue.main.sync { sessions.addRepository(top, quietIfExisting: true, byAgent: true) }
        Task.detached { _ = await task.value; done.signal() }
        done.wait()
        // The row is there at once; its branch, commit and build are read from git a moment later. The call that
        // added it is answered from what was read, not from the empty row (ten seconds at most, for a large one).
        let end = Date().addingTimeInterval(10)
        var session = DispatchQueue.main.sync { sessions.session(atWorktree: top) }
        while session?.head.isEmpty ?? false, Date() < end {
            Thread.sleep(forTimeInterval: 0.1)
            session = DispatchQueue.main.sync { sessions.session(atWorktree: top) }
        }
        return (session, nil)
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    private func respond(_ connection: NWConnection, _ status: Int, json: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        send(connection, status, "application/json", data)
    }

    private func respond(_ connection: NWConnection, _ status: Int, _ text: String) {
        send(connection, status, "text/plain; charset=utf-8", Data(text.utf8))
    }

    private func send(_ connection: NWConnection, _ status: Int, _ type: String, _ body: Data) {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 413: "Too Large"][status] ?? "Error"
        var out = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        out.append(body)
        connection.send(content: out, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: The protocol

    /// One JSON-RPC message in, its answer out (nil for a notification).
    func dispatch(_ m: [String: Any], connection: AgentTools.Connection = AgentTools.Connection()) -> [String: Any]? {
        guard let method = m["method"] as? String, let id = m["id"], !(id is NSNull) else { return nil }
        func result(_ r: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": r] }
        func failure(_ code: Int, _ message: String, _ data: Any? = nil) -> [String: Any] {
            var e: [String: Any] = ["code": code, "message": message]
            if let data { e["data"] = data }
            return ["jsonrpc": "2.0", "id": id, "error": e]
        }
        let params = m["params"] as? [String: Any] ?? [:]
        if let p = m["params"], !(p is [String: Any]), !(p is NSNull) { return failure(-32602, "params must be an object") }
        let meta = params["_meta"] as? [String: Any] ?? [:]
        if let version = meta["io.modelcontextprotocol/protocolVersion"] as? String, version != AgentServer.modern, method != "initialize" {
            return failure(-32022, "Unsupported protocol version",
                           ["supported": [AgentServer.modern] + AgentServer.legacy, "requested": version])
        }
        switch method {
        case "initialize":
            let want = params["protocolVersion"] as? String ?? ""
            let version = AgentServer.legacy.contains(want) ? want : (want == AgentServer.modern ? AgentServer.modern : AgentServer.legacy[0])
            let client = ((params["clientInfo"] as? [String: Any])?["name"] as? String) ?? "an agent"
            DispatchQueue.main.async { self.onClient?(client) }
            return result(["protocolVersion": version, "capabilities": ["tools": ["listChanged": false]],
                           "serverInfo": AgentServer.info, "instructions": AgentTools.instructions])
        case "server/discover":
            return result(["resultType": "complete", "supportedVersions": [AgentServer.modern] + AgentServer.legacy,
                           "capabilities": ["tools": [String: Any]()], "instructions": AgentTools.instructions,
                           "ttlMs": 3_600_000, "cacheScope": "public",
                           "_meta": ["io.modelcontextprotocol/serverInfo": AgentServer.info]])
        case "ping":
            return result([:])
        case "tools/list":
            return result(["resultType": "complete", "tools": AgentTools.list(), "ttlMs": 3_600_000, "cacheScope": "public"])
        case "greenroom/open":
            // `greenroom open`: the window comes forward, on a place a link names. It only navigates (Links).
            guard let workbench = tools.workbench else { return failure(-32603, "Greenroom is not ready") }
            var link: URL?
            if let raw = params["link"] as? String, !raw.isEmpty {
                guard let url = URL(string: raw), Links.handles(url) else {
                    return result(["resultType": "complete", "isError": true, "content": [["type": "text", "text": "\(raw) is not a \(Links.scheme):// link"]]])
                }
                link = url
            } else if params["session"] as? Bool == true, let s = connection.session {
                link = URL(string: Links.session(s.worktree))   // `greenroom open DIR`: the session of the folder it names
            }
            let (said, ok) = DispatchQueue.main.sync { () -> (String, Bool) in
                let answer = link.map { Links.open($0, in: workbench) } ?? ("Greenroom's window", true)
                Links.bringForward(workbench)
                return answer
            }
            return result(["resultType": "complete", "isError": !ok, "content": [["type": "text", "text": said]]])
        case "tools/call":
            guard let name = params["name"] as? String else { return failure(-32602, "name is required") }
            if let a = params["arguments"], !(a is [String: Any]), !(a is NSNull) { return failure(-32602, "arguments must be an object") }
            guard AgentTools.tools.contains(where: { $0.name == name }) else { return failure(-32602, "unknown tool \(name)") }
            do {
                let content = try tools.call(name, params["arguments"] as? [String: Any] ?? [:], connection: connection)
                return result(["resultType": "complete", "content": content])
            } catch let f as AgentTools.Failure {
                return result(["resultType": "complete", "isError": true, "content": [["type": "text", "text": f.message]]])
            } catch {
                return result(["resultType": "complete", "isError": true, "content": [["type": "text", "text": "internal error: \(error)"]]])
            }
        default:
            return failure(-32601, "method not found: \(method)")
        }
    }
}

/// `Greenroom --mcp`: what an agent runs. Speaks the protocol on stdin and stdout (one JSON message a line) and
/// passes each message to the running app, starting Greenroom first if it is not open. It holds no state: the
/// simulators belong to the app, where the person can see them. The `greenroom` command (CLI) reaches the app the
/// same way.
enum AgentShim {
    struct Endpoint { let port: Int; let token: String; let pid: Int32 }

    /// The running app's endpoint, if an app is running.
    static func endpoint() -> Endpoint? {
        guard let data = try? Data(contentsOf: AgentServer.file),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let port = json["port"] as? Int, let token = json["token"] as? String, let pid = json["pid"] as? Int,
              kill(Int32(pid), 0) == 0 else { return nil }
        return Endpoint(port: port, token: token, pid: Int32(pid))
    }

    /// The running app's endpoint, starting the app (in the background) when there is none. Not under a check: a
    /// check starts the copy it tests itself, in its own state folder, and an app started here would be an ordinary
    /// one on the person's real state folder, left running after the check. It waits for the check's copy instead.
    static func connect() -> Endpoint? {
        if let e = endpoint() { return e }
        if Engine.agentCheck {
            for _ in 0..<150 {
                Thread.sleep(forTimeInterval: 0.1)
                if let e = endpoint() { return e }
            }
            return nil
        }
        let p = Process()
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", bundle.path]
        } else {
            p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])   // a development build: the bare executable
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
        }
        guard (try? p.run()) != nil else { return nil }
        for _ in 0..<150 {
            if let e = endpoint() { return e }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return nil
    }

    /// How long the app is given to answer a message: five minutes, or longer for a call that says it waits
    /// longer (`review` waits up to half an hour), with a minute to spare, and ten for a sequence.
    static func timeout(for message: [String: Any]?) -> TimeInterval {
        guard let params = message?["params"] as? [String: Any], let args = params["arguments"] as? [String: Any] else { return 300 }
        if params["name"] as? String == "sequence" { return 600 }   // AgentTools.sequenceSeconds says what it may wait for
        guard let wait = args["timeout_s"] as? Int else { return 300 }
        return max(300, TimeInterval(min(max(wait, 0), 1800) + 60))
    }

    /// Whether the app at this endpoint is the one that is still running: then a call it did not answer in time is
    /// not sent again (it may have done it).
    static func stillRunning(_ e: Endpoint) -> Bool { endpoint()?.pid == e.pid }

    static func post(_ body: Data, to e: Endpoint, cwdOverride: String? = nil, timeout: TimeInterval = 300) -> (status: Int, data: Data)? {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(e.port)/mcp")!)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(e.token)", forHTTPHeaderField: "Authorization")
        // Where the agent works and who started this shim: the app ties the connection to a worktree's session.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "/-_.~")
        let cwdPath = cwdOverride ?? FileManager.default.currentDirectoryPath
        if let cwd = cwdPath.addingPercentEncoding(withAllowedCharacters: allowed) {
            request.setValue(cwd, forHTTPHeaderField: "X-Greenroom-Cwd")
        }
        request.setValue(String(getppid()), forHTTPHeaderField: "X-Greenroom-Parent")
        let done = DispatchSemaphore(value: 0)
        var out: (Int, Data)?
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = timeout
        config.connectionProxyDictionary = [:]   // loopback only: never through a proxy
        URLSession(configuration: config).dataTask(with: request) { data, response, _ in
            if let http = response as? HTTPURLResponse { out = (http.statusCode, data ?? Data()) }
            done.signal()
        }.resume()
        done.wait()
        return out.map { (status: $0.0, data: $0.1) }
    }

    /// `Greenroom --link-apk APK [--pr N] [--worktree DIR] [--open]`: notifies the running Greenroom app that a
    /// local APK file is meant for a PR and/or worktree session and links it over the authenticated loopback channel.
    static func linkAPK(args: [String]) -> Never {
        func usage() -> Never {
            FileHandle.standardError.write(Data("usage: Greenroom --link-apk PATH.apk [--pr NUMBER] [--worktree DIR] [--open]\n".utf8))
            exit(2)
        }
        guard !args.isEmpty else { usage() }
        var apkPath = ""
        var prNumber: Int?
        var worktreePath: String?
        var shouldOpen = false
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--pr":
                guard i + 1 < args.count, let n = Int(args[i + 1].trimmingCharacters(in: CharacterSet(charactersIn: "#"))), n > 0 else { usage() }
                prNumber = n; i += 2
            case "--worktree":
                guard i + 1 < args.count else { usage() }
                worktreePath = (args[i + 1] as NSString).expandingTildeInPath; i += 2
            case "--open":
                shouldOpen = true; i += 1
            case "--agent-check":
                i += 1
            default:
                if apkPath.isEmpty && !a.hasPrefix("-") { apkPath = (a as NSString).expandingTildeInPath; i += 1 }
                else { usage() }
            }
        }
        guard !apkPath.isEmpty else { usage() }
        let absAPK = apkPath.hasPrefix("/") ? apkPath : URL(fileURLWithPath: apkPath).path
        var toolArgs: [String: Any] = ["apk": absAPK, "open": shouldOpen]
        if let prNumber { toolArgs["pr_number"] = prNumber }
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": ["name": "link_apk", "arguments": toolArgs],
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let e = connect(),
              let r = post(body, to: e, cwdOverride: worktreePath),
              r.status == 200,
              let json = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any] else {
            FileHandle.standardError.write(Data("error: could not contact Greenroom to link \(absAPK)\n".utf8))
            exit(1)
        }
        if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
            FileHandle.standardError.write(Data("error: \(msg)\n".utf8))
            exit(1)
        }
        if let res = json["result"] as? [String: Any] {
            let content = (res["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
            if (res["isError"] as? Bool) == true {
                FileHandle.standardError.write(Data("error: \(content)\n".utf8))
                exit(1)
            }
            if !content.isEmpty { print(content) }
            exit(0)
        }
        FileHandle.standardError.write(Data("error: unexpected response from Greenroom\n".utf8))
        exit(1)
    }

    static func run() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let body = trimmed.data(using: .utf8) else { continue }
            let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let id = message?["id"]
            let wantsAnswer = message?["method"] != nil && id != nil && !(id is NSNull)
            var answer: Data?
            let timeout = timeout(for: message)
            var unanswered = false
            for attempt in 0..<2 {
                guard let e = connect() else { break }
                if let r = post(body, to: e, timeout: timeout) {
                    if r.status == 200 { answer = r.data }
                    if r.status == 200 || r.status == 202 { break }
                } else if stillRunning(e) {
                    unanswered = true   // it is running and did not answer in time: sending it again could do it twice
                    break
                }
                if attempt == 0 { Thread.sleep(forTimeInterval: 0.5) }   // the app may have just quit: look again
            }
            if message == nil, answer == nil {
                answer = Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"parse error"}}"#.utf8)
            } else if wantsAnswer, answer == nil {
                let why = unanswered ? "Greenroom is running but did not answer within \(Int(timeout)) s" : "Greenroom is not running and could not be started"
                let failure: [String: Any] = ["jsonrpc": "2.0", "id": id!, "error": ["code": -32603, "message": why]]
                answer = try? JSONSerialization.data(withJSONObject: failure)
            }
            if let answer, wantsAnswer || message == nil {
                FileHandle.standardOutput.write(answer)
                FileHandle.standardOutput.write(Data("\n".utf8))
            }
        }
        exit(0)
    }
}
