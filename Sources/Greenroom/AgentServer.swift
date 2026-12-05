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
    static func laneKey(_ message: [String: Any], hint: Hint, tools: AgentTools) -> String {
        let mine = "agent:\(hint.parent.map(String.init) ?? "-")|\(hint.cwd?.path ?? "-")"
        guard message["method"] as? String == "tools/call", let params = message["params"] as? [String: Any], let name = params["name"] as? String else { return mine }
        let args = params["arguments"] as? [String: Any] ?? [:]
        if let sim = args["sim"] as? String, !sim.isEmpty { return "sim:" + sim }
        let place = named(args, hint)
        // The agent's word is seen on its own session's simulator, when that runs (AgentTools.place).
        if place == nil, AgentTools.wordAlone(name, args),
           let s = DispatchQueue.main.sync(execute: { folders(hint).lazy.compactMap { tools.workbench?.sessions.session(containing: $0) }.first }),
           let sim = tools.simulator(ofSession: s) {
            return "sim:" + tools.id(sim)
        }
        if let place, AgentTools.drives(name, args) {   // that worktree's simulator
            guard let s = DispatchQueue.main.sync(execute: { tools.workbench?.sessions.session(atWorktree: place) }), let sim = tools.simulator(ofSession: s) else { return mine }
            return "sim:" + tools.id(sim)
        }
        if AgentTools.drives(name, args) || name == "close" || AgentTools.savesCheckpoint(name, args), let s = try? tools.pick(args) { return "sim:" + tools.id(s) }
        // A launch waits for its app to start: beside other agents' launches, but one at a time for one target.
        if name == "launch" {
            return "launch:" + ((args["apk"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (place ?? hint.cwd)?.resolvingSymlinksInPath().path ?? "-")
        }
        return mine
    }
    /// build and changes wait for minutes: they must not hold up the other tools' answers.
    private let slow = DispatchQueue(label: "greenroom-agent-slow-tools", attributes: .concurrent)
    /// The port it listens on, 0 until it does. Set once on the connection queue, when the listener is ready, and read
    /// there and on the main thread (`AppDelegate.agentListening`, `stop`).
    private(set) var port: UInt16 {
        get { portLock.lock(); defer { portLock.unlock() }; return listening }
        set { portLock.lock(); listening = newValue; portLock.unlock() }
    }
    private var listening: UInt16 = 0
    private let portLock = NSLock()
    /// Called on the main thread when an agent first talks to the server.
    var onClient: ((String) -> Void)?
    /// Called on the main thread once the endpoint listens (the waiting stage says so).
    var onReady: (() -> Void)?

    static var file: URL { Engine.shared.state.appendingPathComponent("agent.json") }
    /// That the app quit, when, and whether for an update: there until the next one listens. A shim leaves a copy that
    /// is on its way out, or being replaced, alone (AgentShim.Departure).
    static var quitFile: URL { Engine.shared.state.appendingPathComponent("agent-quit.json") }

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

    /// Guards the published file between the connection queue, which writes it, and `stop` on the main thread,
    /// which takes it back: a file written after that would send agents to a copy that has quit.
    private let fileLock = NSLock()
    private var stopped = false
    /// Tells when the published file is removed or moved away (`lost`).
    private var watch: DispatchSourceFileSystemObject?
    /// Tells when another copy, whose file is the one there, has gone without taking it back.
    private var holderExit: DispatchSourceProcess?
    private let mine = Int(ProcessInfo.processInfo.processIdentifier)

    /// The process the published file names, if there is a file and it names one: a number no process can have
    /// is none (the file is the person's, and what is read from it must not be able to end the app).
    private func holder() -> Int? {
        guard let data = try? Data(contentsOf: AgentServer.file),
              let pid = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["pid"] as? Int,
              pid > 0, pid <= Int(Int32.max) else { return nil }
        return pid
    }

    /// Whether a process is running. One that has ended and was not yet collected by the program that started it
    /// still answers a signal; it is not running.
    private static func isRunning(_ pid: Int) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid_t(pid), PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbi_status != 5   // SZOMB
    }

    /// `updating`: the app quits for an update to be installed (Updates).
    func stop(updating: Bool = false) {
        listener?.cancel()
        fileLock.lock(); defer { fileLock.unlock() }
        stopped = true
        unwatch()
        // Only this copy's own word is taken back: another copy on the same state folder may have published since,
        // and agents reach that one.
        if let pid = holder(), pid != mine { return }
        // Before the endpoint goes, so that a shim that finds none finds this.
        let note: [String: Any] = ["pid": Int(ProcessInfo.processInfo.processIdentifier), "at": Date().timeIntervalSince1970, "update": updating]
        if port != 0, let data = try? JSONSerialization.data(withJSONObject: note) { try? data.write(to: AgentServer.quitFile, options: .atomic) }
        try? FileManager.default.removeItem(at: AgentServer.file)
    }

    /// Where the server is and the token it wants, for the shim: a file only the user can read.
    private func publish() {
        // On the main thread, where simulators are started: `prepare` clears what an earlier run left (tokens, throwaway
        // data) only while none is on the stage, and must not look while one is being put there.
        DispatchQueue.main.sync { try? Engine.shared.prepare() }
        write()
    }

    /// Writes the file, unless the server has stopped, and watches it. On the connection queue.
    private func write(tries: Int = 0) {
        fileLock.lock(); defer { fileLock.unlock() }
        guard !stopped else { return }
        unwatch()   // before the file it watches is replaced: that is not a loss
        let json: [String: Any] = ["port": Int(port), "token": token, "pid": mine]
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return }
        // A file that could not be written (a full disk, no descriptor to spare) is tried again a few times:
        // nothing is watched now, so nothing else would.
        func again() {
            if tries < 5 { queue.asyncAfter(deadline: .now() + Double(tries + 1)) { [weak self] in self?.lost(tries: tries + 1) } }
        }
        // Written beside it and moved into place, so that no one reads half of it: another copy that watches the
        // file (`lost`) would take a half-written one for none, and publish over this. It holds the token, so it
        // is made readable by the user alone, not made and then closed to others.
        let file = AgentServer.file, beside = file.appendingPathExtension("\(mine)")
        unlink(beside.path)
        let fd = open(beside.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { again(); return }
        let wrote = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == data.count
        close(fd)
        guard wrote, rename(beside.path, file.path) == 0 else { unlink(beside.path); again(); return }
        try? FileManager.default.removeItem(at: AgentServer.quitFile)
        watchFile()
    }

    /// With `fileLock` held.
    private func unwatch() {
        watch?.cancel(); watch = nil
        holderExit?.cancel(); holderExit = nil
    }

    /// Watches the file that is there now, this copy's or another's (`holder`: that other's process). With
    /// `fileLock` held. `tries`: how often in a row there was no file to watch.
    private func watchFile(of holder: Int? = nil, tries: Int = 0) {
        let path = AgentServer.file.path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else {
            // It went between being written, or read, and being opened, and no event will tell of that: it is
            // looked at again. Not for ever: a state folder that is being removed is left to go.
            if tries < 5 { queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.lost(tries: tries + 1) } }
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.delete, .rename], queue: queue)
        source.setEventHandler { [weak self] in self?.lostSoon() }
        source.setCancelHandler { close(fd) }
        // A file that went after it was opened and before the system began to watch it is never told of: once it
        // watches, the file at the path must still be the one that was opened.
        source.setRegistrationHandler { [weak self, weak source] in
            guard let source, !source.isCancelled else { return }
            var opened = stat(), there = stat()
            if fstat(fd, &opened) != 0 || stat(path, &there) != 0 || opened.st_ino != there.st_ino || opened.st_dev != there.st_dev { self?.lostSoon(); return }
            // And it must name whom it was taken to name. Two copies that publish at the same moment each move
            // their file in, and the one that lost opens the other's believing it its own: it would watch that
            // file and not that copy's process, and hear nothing when the copy was killed.
            if let self, self.holder() != (holder ?? self.mine) { self.lostSoon() }
        }
        source.resume()
        watch = source
        // Another copy that is killed leaves its file, and no event: its process is watched as well.
        if let holder {
            let exit = DispatchSource.makeProcessSource(identifier: pid_t(holder), eventMask: .exit, queue: queue)
            exit.setEventHandler { [weak self] in self?.lostSoon() }
            exit.setRegistrationHandler { [weak self] in if !AgentServer.isRunning(holder) { self?.lostSoon() } }
            exit.resume()
            holderExit = exit
        }
    }

    /// The published file went, or the copy it named did, while this copy still listens. The token is only in this
    /// process, so no one else can put the file back, and until it is back no agent finds the app: that lasted
    /// until the app was opened again when a second copy on the same state folder published over this one and
    /// removed the file as it quit. So it is published again; unless another copy that is running has put its own
    /// there, which agents reach until it quits or is killed, and then this is called again.
    /// A moment after the event, not at it: a file that went because its whole state folder is being removed is
    /// not put back in the way of that, and a copy that is quitting has finished.
    private func lostSoon() {
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.lost() }
    }

    private func lost(tries: Int = 0) {
        let named = holder()
        if named == mine {
            // Published again already (two events, one loss): only watched, if it is not.
            fileLock.lock(); defer { fileLock.unlock() }
            if !stopped, watch == nil { watchFile(tries: tries) }
            return
        }
        if let other = named, AgentServer.isRunning(other) {
            fileLock.lock(); defer { fileLock.unlock() }
            guard !stopped else { return }
            unwatch()
            watchFile(of: other, tries: tries)
            return
        }
        // Not into a state folder that is gone or going (it would be made again half empty, or keep `rm` from
        // finishing): the folder is the engine's too, and without it there is nothing to reach.
        guard FileManager.default.fileExists(atPath: Engine.shared.engineState.path) else { return }
        write(tries: tries)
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
            // A length below zero is refused, not read: `prefix` traps on one, and this is before the token is asked for.
            guard let length = Int(headers["content-length"] ?? "0"), length >= 0, length <= 8 << 20 else {
                self.respond(connection, 400, "bad request"); return
            }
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
                var handed: (String, (answer: Work.Review?, comments: [Work.Comment]))?
                var held: (() -> Void)?
                if params["answers"] as? Bool == true, HookSessions.kind(event.event) == .turnEnd,
                   let s = self.tools.workbench?.sessions.session(containing: event.cwd) {
                    var parts: [String] = []
                    if let notice = self.tools.takeNotice(s.worktree.path) { parts.append("From Greenroom: " + notice) }
                    if let given = WorkStore.shared.deliver(s.worktree.path, via: "turn end") {
                        parts.append("The person at the Mac answered in Greenroom.\n" + WorkStore.words(given, paths: true).text)
                        handed = (s.worktree.path, given)
                    }
                    // Steps of this agent's the person is still walking keep its turn going, for it to wait for them (#237).
                    if let hold = self.tools.holdTurn(s.worktree.path) {
                        parts.append(hold.say)
                        held = hold.undo
                    }
                    if !parts.isEmpty { say = parts.joined(separator: "\n") }
                }
                HookSessions.shared.heard(event, continues: say != nil)
                self.tools.workbench?.agentChanged()
                if let say {
                    // A hook that gave up waiting does not carry it: it is put back, for the agent's next call.
                    self.respond(connection, 200, json: ["say": say]) { sent in
                        guard !sent else { return }
                        DispatchQueue.main.async {
                            if let (path, given) = handed { WorkStore.shared.undeliver(path, given) }
                            held?()
                        }
                    }
                } else { self.respond(connection, 202, "") }
            }
            return
        }
        // An agent's helper about one of its calls (AgentCall): it cancels the call's wait, or asks how far it is.
        // Answered here, beside every lane: neither waits for the call it is about.
        if message["method"] as? String == "greenroom/cancel" {
            AgentCall.cancel((message["params"] as? [String: Any])?["call"] as? String)
            respond(connection, 202, "")
            return
        }
        if message["method"] as? String == "greenroom/progress" {
            let words = AgentCall.progress(of: (message["params"] as? [String: Any])?["call"] as? String)
            respond(connection, 200, json: ["jsonrpc": "2.0", "id": message["id"] ?? NSNull(), "result": ["running": words != nil, "message": words ?? ""]])
            return
        }
        // Hints from a local program that already holds the token: they select a row and grant nothing.
        let hint = AgentServer.hint(headers)
        let callKey = AgentCall.valid(headers["x-greenroom-call"])
        let shown = ((message["params"] as? [String: Any])?["_meta"] as? [String: Any])?["progressToken"] != nil
        let isSlow = message["method"] as? String == "tools/call"
            && AgentTools.waits(((message["params"] as? [String: Any])?["name"] as? String) ?? "", (message["params"] as? [String: Any])?["arguments"] as? [String: Any] ?? [:])
        let asked = Date()
        let run = { [weak self] in
            guard let self else { return }
            var spent = Spent()
            spent.turn = Date().timeIntervalSince(asked)
            let isCall = message["method"] as? String == "tools/call"
            let args = (message["params"] as? [String: Any])?["arguments"] as? [String: Any] ?? [:]
            let who = isCall ? self.connect(hint, args: args, &spent) : self.note(hint)
            let found = Date()
            var cancelled = false
            let answer = AgentCall.run(key: callKey, reportsProgress: shown) { () -> [String: Any]? in
                let a = self.dispatch(message, connection: who)
                cancelled = AgentCall.current?.cancelled ?? false   // its helper drops the answer of a cancelled call
                return a
            }
                ?? ["jsonrpc": "2.0", "id": message["id"] ?? NSNull(),
                    "result": ["resultType": "complete", "isError": true, "content": [["type": "text", "text": "cancelled by the agent before it began: nothing was done"]]]]
            spent.tool = Date().timeIntervalSince(found)
            if isCall, let name = (message["params"] as? [String: Any])?["name"] as? String,
               AgentTools.tools.contains(where: { $0.name == name }), let line = spent.line(name) {   // a tool's own name only: never text a caller made up
                AgentServer.log.notice("\(line, privacy: .public)")
            }
            // The person's words this call handed over count as given only once its answer has left: one the agent's
            // helper no longer waited for puts them back, for the next call to carry.
            let handed = AgentTools.takeHanded()
            if let answer {
                self.respond(connection, 200, json: answer) { sent in
                    guard !sent || cancelled, !handed.isEmpty else { return }
                    DispatchQueue.main.async { for (path, given) in handed { WorkStore.shared.undeliver(path, given) } }
                }
            } else { self.respond(connection, 202, "") }   // a notification: nothing to answer
        }
        if isSlow { slow.async(execute: run); return }
        router.async { [weak self] in
            guard let self else { return }
            self.lane(AgentServer.laneKey(message, hint: hint, tools: self.tools)).async(execute: run)
        }
    }

    /// One shim: found again by its parent process (the agent) and its folder, so several agents in different
    /// worktrees stay apart. `session` is the worktree the folder is in, if it is in one of an added repository.
    private var known: [String: AgentTools.Connection] = [:]
    private let knownLock = NSLock()

    /// Every connection seen since the app started (the agent's parent process id is kept for W1 to join with
    /// Claude Code's own session files).
    var connections: [AgentTools.Connection] { knownLock.lock(); defer { knownLock.unlock() }; return Array(known.values) }

    private static func key(_ hint: Hint) -> String {
        "\(hint.parent.map(String.init) ?? "-")|\(hint.agentId ?? "-")|\(hint.cwd?.path ?? "-")"
    }

    private func note(_ hint: Hint) -> AgentTools.Connection {
        var c = AgentTools.Connection(cwd: hint.cwd, parent: hint.parent, agentId: hint.agentId)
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
    private func connect(_ hint: Hint, args: [String: Any], _ spent: inout Spent) -> AgentTools.Connection {
        var c = note(hint)
        c.session = nil
        let key = AgentServer.key(hint)
        if AgentServer.named(args, hint) != nil {
            c.asked = true
            (c.session, c.why) = tie(args, hint, &spent)
            guard let s = c.session else { return c }
            c.worktrees.insert(s.worktree.path)
            // What is kept is still the folder's own session: only that this agent works in that worktree too is added.
            knownLock.lock(); known[key]?.worktrees.insert(s.worktree.path); knownLock.unlock()
            return c
        }
        // The shim's folder, then the project its harness named: the first that has a session, or why none has.
        for folder in AgentServer.folders(hint) {
            let began = Date()
            let top = tools.blocking { await Git.toplevel(of: folder) }
            spent.git += Date().timeIntervalSince(began)
            guard let top else { continue }
            var (session, why): (Session?, String?) = (onMain(&spent) { tools.workbench?.sessions.session(atWorktree: top) }, nil)
            if session == nil { (session, why) = adopt(top, &spent) }
            if let session { c.session = session; c.why = nil; break }
            c.why = c.why ?? why
        }
        if c.session == nil, c.why == nil, let gone = hint.gone { c.why = AgentServer.lost(gone) }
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
    /// Started in: the shim's folder, or the project its harness named (`folders`), whichever is of that repository;
    /// a relative path is from it.
    private func tie(_ args: [String: Any], _ hint: Hint, _ spent: inout Spent) -> (Session?, String?) {
        // All of it is git but what the main thread and adding the repository took.
        let began = Date(), others = spent.main + spent.adopt
        defer { spent.git += Date().timeIntervalSince(began) - (spent.main + spent.adopt - others) }
        var refused: String?
        for from in AgentServer.folders(hint) {
            guard let home = tools.blocking({ await Git.mainCheckout(of: from)?.resolvingSymlinksInPath() }),
                  let folder = AgentServer.named(args, Hint(cwd: from)) else { continue }
            let (session, why) = tie(folder, from: from, home: home, &spent)
            if session != nil { return (session, nil) }
            refused = refused ?? why
        }
        return (nil, refused ?? "worktree names another worktree of the repository the agent was started in, and it was not started in one"
            + (hint.gone.map { " (\(AgentServer.lost($0)))" } ?? ""))
    }

    private func tie(_ folder: URL, from cwd: URL, home: URL, _ spent: inout Spent) -> (Session?, String?) {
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

    /// `sent` hears whether the answer left: not when the caller had gone (it closed the connection, or it failed).
    private func respond(_ connection: NWConnection, _ status: Int, json: [String: Any], sent: ((Bool) -> Void)? = nil) {
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        send(connection, status, "application/json", data, sent: sent)
    }

    private func respond(_ connection: NWConnection, _ status: Int, _ text: String) {
        send(connection, status, "text/plain; charset=utf-8", Data(text.utf8))
    }

    private func send(_ connection: NWConnection, _ status: Int, _ type: String, _ body: Data, sent: ((Bool) -> Void)? = nil) {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 413: "Too Large"][status] ?? "Error"
        var out = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        out.append(body)
        switch connection.state {
        case .failed, .cancelled: sent?(false); return
        default: break
        }
        connection.send(content: out, completion: .contentProcessed { error in
            sent?(error == nil)
            connection.cancel()
        })
    }

    // MARK: The protocol

    /// What the protocol refuses of a message before its method is looked at.
    static func refusal(_ m: [String: Any]) -> (code: Int, message: String, data: Any?)? {
        if let p = m["params"], !(p is [String: Any]), !(p is NSNull) { return (-32602, "params must be an object", nil) }
        let meta = (m["params"] as? [String: Any])?["_meta"] as? [String: Any] ?? [:]
        if let version = meta["io.modelcontextprotocol/protocolVersion"] as? String, version != modern, m["method"] as? String != "initialize" {
            return (-32022, "Unsupported protocol version", ["supported": [modern] + legacy, "requested": version])
        }
        return nil
    }

    /// The result of a message that only introduces the server and needs nothing of the running app: the shim gives
    /// the same one itself while there is no app to ask. nil: another message.
    static func handshake(_ method: String, _ params: [String: Any]) -> [String: Any]? {
        switch method {
        case "initialize":
            let want = params["protocolVersion"] as? String ?? ""
            let version = legacy.contains(want) ? want : (want == modern ? modern : legacy[0])
            // listChanged: the shim says so when an updated app is the one that answers from then on.
            return ["protocolVersion": version, "capabilities": ["tools": ["listChanged": true]],
                    "serverInfo": info, "instructions": AgentTools.instructions]
        case "server/discover":
            return ["resultType": "complete", "supportedVersions": [modern] + legacy,
                    "capabilities": ["tools": [String: Any]()], "instructions": AgentTools.instructions,
                    "ttlMs": 3_600_000, "cacheScope": "public",
                    "_meta": ["io.modelcontextprotocol/serverInfo": info]]
        case "ping":
            return [:]
        case "tools/list":
            return ["resultType": "complete", "tools": AgentTools.list(), "ttlMs": 3_600_000, "cacheScope": "public"]
        default:
            return nil
        }
    }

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
        if let refused = AgentServer.refusal(m) { return failure(refused.code, refused.message, refused.data) }
        switch method {
        case "initialize", "server/discover", "ping", "tools/list":
            if method == "initialize" {
                let client = ((params["clientInfo"] as? [String: Any])?["name"] as? String) ?? "an agent"
                DispatchQueue.main.async { self.onClient?(client) }
            }
            return result(AgentServer.handshake(method, params) ?? [:])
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
                _ = AgentTools.takeStructured()   // nothing a call before it left on this thread
                let content = try tools.call(name, params["arguments"] as? [String: Any] ?? [:], connection: connection)
                var answer: [String: Any] = ["resultType": "complete", "content": content]
                // What the tool found as data, for a tool that declares it (AgentStructured); a step of a sequence
                // gives its own, which is not the sequence's.
                let given = AgentTools.takeStructured()
                if AgentTools.outputSchemas[name] != nil { answer["structuredContent"] = given ?? [:] }
                return result(answer)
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
              let port = json["port"] as? Int, (1...65_535).contains(port), let token = json["token"] as? String,
              let pid = (json["pid"] as? Int).flatMap({ Int32(exactly: $0) }), pid > 0,   // a number no process or port has must not end the shim
              kill(pid, 0) == 0 else { return nil }
        return Endpoint(port: port, token: token, pid: pid)
    }

    /// What a copy of the app left when it quit (AgentServer.stop).
    struct Departure {
        let pid: Int32, at: Date, update: Bool

        static func read() -> Departure? {
            guard let data = try? Data(contentsOf: AgentServer.quitFile),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let pid = (json["pid"] as? Int).flatMap({ Int32(exactly: $0) }), let at = json["at"] as? Double else { return nil }
            return Departure(pid: pid, at: Date(timeIntervalSince1970: at), update: json["update"] as? Bool ?? false)
        }

        /// A note from the future (the clock was set back) says nothing.
        private var age: TimeInterval { let t = Date().timeIntervalSince(at); return t < -2 ? .infinity : t }
        /// Whether to leave it be. It can take seconds to quit, and `open` on one that is quitting starts nothing. Then
        /// it may be replaced: the old copy started under an update is the one that stays running, and a copy started
        /// while its files are put in place may not run at all.
        var holds: Bool { age < (update ? 60 : 10) || (age < 60 && kill(pid, 0) == 0) }
        /// Whether a call that finds no app met a restart, and is worth making again.
        var recent: Bool { age < 120 }
    }

    /// The copy this shim is of: the app that is started when none runs. Looked at once, before an update can have
    /// replaced its files.
    private static let bundle = Bundle.main.bundleURL
    private static let bundleParts: [String] = {
        let contents = bundle.appendingPathComponent("Contents")
        return [Bundle.main.executableURL?.path ?? CommandLine.arguments[0]]
            + ["Info.plist", "_CodeSignature/CodeResources", "Frameworks/Sparkle.framework/Sparkle"].map { contents.appendingPathComponent($0).path }
            .filter { FileManager.default.fileExists(atPath: $0) }
    }()
    /// Whether all of it is there: not while it is moved aside or half copied.
    private static var isWhole: Bool { bundleParts.allSatisfy { FileManager.default.fileExists(atPath: $0) } }
    /// Under a check, what is run in place of starting the app (scripts/mcp-check.py).
    private static let checkStart = Engine.agentCheck ? ProcessInfo.processInfo.environment["GREENROOM_CHECK_START"] : nil
    private static var startedAt: Date?
    private static var firstStart: Date?   // the first try since an app was last seen

    /// Starts the app in the background. At most one try in 15 s: a development build's bare executable would be a
    /// second copy each time.
    private static func start() {
        if let startedAt, Date().timeIntervalSince(startedAt) < 15 { return }
        startedAt = Date()
        if firstStart == nil { firstStart = startedAt }
        let p = Process()
        if let checkStart {
            p.executableURL = URL(fileURLWithPath: checkStart)
        } else if bundle.pathExtension == "app" {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", bundle.path, "--args", "--background"]
        } else if Engine.isBareOnThePersonsState {
            return   // it would only refuse (`absence` says so)
        } else {
            p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])   // a development build: the bare executable
            p.arguments = ["--background"]
        }
        p.standardOutput = FileHandle.nullDevice   // the protocol's, in a shim
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try? p.run()
    }

    enum Reached { case app(Endpoint), none(String) }

    /// The running app's endpoint, starting the app when there is none, or by `deadline` what to say instead. Not
    /// started under a check: a check starts the copy it tests itself, in its own state folder, and an app started
    /// here would be an ordinary one on the person's real state folder, left running after the check. It waits for the
    /// check's copy instead, unless it is given a way to start it. `dead`: an endpoint nothing listens at (a copy that
    /// was killed leaves it, and its process id may be another program's by now).
    static func reach(by deadline: Date, not dead: Endpoint? = nil, launch: Bool = true) -> Reached {
        // A bare build does not start the app on the person's own state (`start`): there is then no one to wait
        // for, beyond the moment an app that is open may take to publish again.
        let none = checkStart == nil && bundle.pathExtension != "app" && Engine.isBareOnThePersonsState
        let patience = Date().addingTimeInterval(3)
        while true {
            if let e = endpoint(), e.token != dead?.token { firstStart = nil; return .app(e) }
            let left = Departure.read()
            if launch, !Engine.agentCheck || checkStart != nil, left?.holds != true, isWhole { start() }
            if Date() >= deadline || (none && left?.recent != true && Date() >= patience) { return .none(absence(left)) }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    private static func absence(_ left: Departure?) -> String {
        if left?.recent == true { return "\(Variant.name) is restarting, try again in 10 s" }
        if !isWhole { return "\(Variant.name) is not at \(bundle.path) just now (it is being replaced, or was moved), try again in 10 s" }
        // A bare build would start itself, which it refuses to do on the person's own state (main.swift).
        if checkStart == nil, bundle.pathExtension != "app", Engine.isBareOnThePersonsState {
            return "\(Variant.name) is not open, and this is a build outside an app bundle, which does not start the app on your own state folder: open \(Variant.name) yourself, or connect through the app's own command (docs/AGENTS-INTERFACE.md)"
        }
        if let firstStart, Date().timeIntervalSince(firstStart) < 60 { return "\(Variant.name) is starting, try again in 10 s" }
        return "\(Variant.name) is not running and could not be started"
    }

    /// How long a call waits for an app: long enough for one to start, short of any harness's patience with a call.
    static let patience: TimeInterval = 20

    /// How long the app is given to answer a message: five minutes, or longer for a call that says it waits
    /// longer (`review` waits up to half an hour), with a minute to spare, and ten for a sequence.
    static func timeout(for message: [String: Any]?) -> TimeInterval {
        guard let params = message?["params"] as? [String: Any] else { return 300 }
        if params["name"] as? String == "sequence" { return 600 }   // AgentTools.sequenceSeconds says what it may wait for
        // A call shown progress may wait up to 600 s by default (AgentCall.longestWait).
        let shown = (params["_meta"] as? [String: Any])?["progressToken"] != nil
        guard let args = params["arguments"] as? [String: Any], let wait = args["timeout_s"] as? Int else { return shown ? 660 : 300 }
        return max(300, TimeInterval(min(max(wait, 0), 1800) + 60))
    }

    /// Whether the app at this endpoint is the one that is still running: then a call it did not answer in time is
    /// not sent again (it may have done it).
    static func stillRunning(_ e: Endpoint) -> Bool { endpoint()?.pid == e.pid }

    enum Posted {
        case answered(status: Int, data: Data)
        case undelivered       // nothing listens there: the app never had it
        case cut               // the app had it, or may have, and the connection ended without an answer
        case timedOut
    }

    enum Delivered {
        case answer(Data, from: Int32)
        case accepted          // a notification
        case absent(String)    // there is no app, or not yet
        case failed(String)
    }

    /// One message to the running app, which is started if it is not open. Sent again only when the first time cannot
    /// have done anything: the app never had it, refused it, or quit under a message that only reads.
    static func deliver(_ body: Data, _ message: [String: Any]?, cwd: String? = nil, call: String? = nil, timeout: TimeInterval, patience: TimeInterval = patience, launch: Bool = true) -> Delivered {
        var dead: Endpoint?
        var why = "\(Variant.name) is not running and could not be started"
        for _ in 0..<2 {
            let e: Endpoint
            switch reach(by: Date().addingTimeInterval(patience), not: dead, launch: launch) {
            case .app(let up): e = up
            case .none(let absence): return .absent(absence)
            }
            let posted = send(body, to: e, cwdOverride: cwd, call: call, timeout: timeout)
            switch posted {
            case .answered(200, _), .answered(202, _): break
            default: if launch { Thread.sleep(forTimeInterval: 0.5) }   // the app may be just quitting: then it is gone by now
            }
            switch posted {
            case .answered(200, let data): return .answer(data, from: e.pid)
            case .answered(202, _): return .accepted
            case .answered(let status, _):   // the token of an app that has quit since, for one
                why = "\(Variant.name) refused the message (HTTP \(status))"
            case .undelivered:
                dead = e
                why = "\(Variant.name) could not be reached, try again in 10 s"
            case .timedOut where stillRunning(e):
                return .failed("\(Variant.name) is running but did not answer within \(Int(timeout)) s")
            case .cut where stillRunning(e):
                return .failed("\(Variant.name) is running but closed the connection without an answer")
            case .cut, .timedOut:
                let name = (message?["params"] as? [String: Any])?["name"] as? String ?? "the call"
                why = "\(Variant.name) quit before it answered: \(name) may or may not have been done. It is restarting: try again in 10 s, and look at what there is before repeating it"
                if !repeats(message) { return .failed(why) }
            }
        }
        return .failed(why)
    }

    /// Whether doing it twice is the same as doing it once. (`feedback` hands over what the person said, once.)
    private static func repeats(_ message: [String: Any]?) -> Bool {
        guard message?["method"] as? String == "tools/call" else { return true }
        guard let name = (message?["params"] as? [String: Any])?["name"] as? String else { return false }
        return name != "feedback" && AgentTools.readOnly.contains(name)
    }

    static func post(_ body: Data, to e: Endpoint, cwdOverride: String? = nil, timeout: TimeInterval = 300) -> (status: Int, data: Data)? {
        if case .answered(let status, let data) = send(body, to: e, cwdOverride: cwdOverride, timeout: timeout) { return (status, data) }
        return nil
    }

    /// The folder this program was started in. One removed and made again at the same path (a worktree put back, a
    /// tool that makes its folder anew) leaves the process in a folder it can no longer read: every call of a shim
    /// that had been working for an hour then went with no folder and was tied to no session, while the command run
    /// from the same path worked (#234). Read at the start (`run`); if even then it cannot be, $PWD when that is the
    /// very folder the process is in, which it may not be (it is the shell's word).
    static let startFolder: String = {
        let now = FileManager.default.currentDirectoryPath
        guard now.isEmpty else { return now }
        var here = stat(), there = stat()
        guard let pwd = ProcessInfo.processInfo.environment["PWD"], pwd.hasPrefix("/"), stat(".", &here) == 0, stat(pwd, &there) == 0,
              here.st_dev == there.st_dev, here.st_ino == there.st_ino else { return "" }
        return pwd
    }()

    /// The folder this program is in, or the one it was started in when it cannot read that.
    static var folder: String {
        let now = FileManager.default.currentDirectoryPath
        return now.isEmpty ? startFolder : now
    }

    static func send(_ body: Data, to e: Endpoint, cwdOverride: String? = nil, call: String? = nil, timeout: TimeInterval = 300) -> Posted {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(e.port)/mcp")!)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(e.token)", forHTTPHeaderField: "Authorization")
        // Where the agent works and who started this shim: the app ties the connection to a worktree's session.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "/-_.~")
        let cwdPath = cwdOverride ?? folder
        if let cwd = cwdPath.addingPercentEncoding(withAllowedCharacters: allowed) {
            request.setValue(cwd, forHTTPHeaderField: "X-Greenroom-Cwd")
        }
        request.setValue(String(getppid()), forHTTPHeaderField: "X-Greenroom-Parent")
        if let call { request.setValue(call, forHTTPHeaderField: "X-Greenroom-Call") }
        let env = ProcessInfo.processInfo.environment
        // The project Claude Code says the agent works in, for when this program's own folder gives no session: a
        // server it starts again is started in the folder its own process is in by then (AgentServer.folders).
        if cwdOverride == nil, let project = env["CLAUDE_PROJECT_DIR"], project.hasPrefix("/"),
           let encoded = project.addingPercentEncoding(withAllowedCharacters: allowed) {
            request.setValue(encoded, forHTTPHeaderField: "X-Greenroom-Project")
        }
        if let agentId = env["GREENROOM_AGENT_ID"] ?? env["GREENROOM_AGENT_ROLE"], !agentId.isEmpty {
            request.setValue(agentId, forHTTPHeaderField: "X-Greenroom-Agent-Id")
        }
        let done = DispatchSemaphore(value: 0)
        var out = Posted.cut
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = timeout
        config.connectionProxyDictionary = [:]   // loopback only: never through a proxy
        let session = URLSession(configuration: config)
        session.dataTask(with: request) { data, response, error in
            switch (error as? URLError)?.code {
            case .cannotConnectToHost?: out = .undelivered
            case .timedOut?: out = .timedOut
            default: if error == nil, let http = response as? HTTPURLResponse { out = .answered(status: http.statusCode, data: data ?? Data()) }
            }
            done.signal()
        }.resume()
        done.wait()
        session.finishTasksAndInvalidate()   // a shim lives for days
        return out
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
        var json: [String: Any]?
        var why = "could not contact Greenroom"
        if let body = try? JSONSerialization.data(withJSONObject: payload) {
            switch deliver(body, payload, cwd: worktreePath, timeout: 300) {
            case .answer(let data, _): json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            case .accepted: break
            case .absent(let reason), .failed(let reason): why = reason
            }
        }
        guard let json else {
            FileHandle.standardError.write(Data("error: could not link \(absAPK): \(why)\n".utf8))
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

    /// The connection outlives the app: only the agent's closing it ends this process. What the app's files are asked
    /// for is read before the loop, as an update replaces them underneath.
    static func run() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        _ = (Engine.shared, AgentTools.instructions, bundleParts, startFolder)
        // What the calls share, under `state`: they run side by side (`calls`), each answering when it is done.
        let state = NSLock()
        var hello: Data?             // this agent's initialize
        var greeted: Int32?          // the app that has had it
        var listed: Int32?           // who gave the agent its tools: an app, or 0 for this shim
        var absent = Date.distantPast   // when a call last waited in vain for an app
        var cancelled = Set<String>()   // calls the agent cancelled: their answer is not given
        // A tool call runs beside the agent's others, and reading goes on meanwhile: one held open (a build, a review)
        // held up every later call of the agent, and an agent's `notifications/cancelled` could not be read until it
        // ended. Eight at a time; the app keeps each simulator's calls in turn (its lanes).
        let calls = DispatchQueue(label: "greenroom-shim-calls", attributes: .concurrent)
        let room = DispatchSemaphore(value: 8)
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let body = trimmed.data(using: .utf8) else { continue }
            guard let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
                say(Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"parse error"}}"#.utf8))
                continue
            }
            guard let method = message["method"] as? String, let id = message["id"], !(id is NSNull) else {
                // The agent cancelling a call: its wait in the app ends, and its answer is not given.
                if message["method"] as? String == "notifications/cancelled",
                   let asked = (message["params"] as? [String: Any])?["requestId"], let key = callKey(asked) {
                    state.lock(); cancelled.insert(key); state.unlock()
                    let note = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "greenroom/cancel", "params": ["call": key]])
                    if let note, let e = endpoint() { _ = post(note, to: e, timeout: 5) }
                    continue
                }
                if let e = endpoint() { _ = post(body, to: e, timeout: 5) }   // a notification: nothing to start an app for
                continue
            }
            let params = message["params"] as? [String: Any] ?? [:]
            func reply(_ answer: [String: Any]) {
                if let data = try? JSONSerialization.data(withJSONObject: answer.merging(["jsonrpc": "2.0", "id": id]) { $1 }) { say(data) }
            }
            // A harness that gets no answer, or an error, to its first messages gives the server up for the whole
            // session, and every agent sends them at startup whether it ever calls a tool or not. When the app is
            // open, forward to it; when it is not, answer here without starting the app — only a call starts it.
            let introduces = AgentServer.handshake(method, params) != nil
            if method == "initialize" { state.lock(); hello = body; state.unlock() }
            let key = callKey(id)
            let one = {
                state.lock()
                // Calls made together wait for one app: once one has waited in vain, the others do not wait as long.
                let patience: TimeInterval = introduces ? 0 : Date().timeIntervalSince(absent) < 5 ? 1 : AgentShim.patience
                state.unlock()
                let progress = method == "tools/call" ? (params["_meta"] as? [String: Any])?["progressToken"] : nil
                let watcher = progress.flatMap { token in key.map { Progress(token: token, call: $0) } }
                watcher?.start()
                let delivered = deliver(body, message, call: method == "tools/call" ? key : nil, timeout: introduces ? 10 : timeout(for: message), patience: patience, launch: !introduces)
                watcher?.stop()
                state.lock()
                if case .absent = delivered { if patience == AgentShim.patience { absent = Date() } } else { absent = .distantPast }
                let dropped = key.map { cancelled.remove($0) != nil } ?? false
                state.unlock()
                if dropped { return }   // cancelled: the agent wants no answer
                switch delivered {
                case .answer(let data, let pid):
                    say(kept(data, params))
                    state.lock()
                    if method == "initialize" { greeted = pid }
                    if method == "tools/list" { listed = pid }
                    // Another app than before (an update, most often): it is told who this is, and the agent that the
                    // tools may be others. Only a connection begun with `initialize` is: the later protocol has no
                    // messages of the server's own accord, and the list says there how long it is good for.
                    var tell: Data?
                    if let h = hello, pid != greeted { greeted = pid; tell = h }
                    var changed = false
                    if hello != nil, let was = listed, was != pid { listed = nil; changed = true }
                    state.unlock()
                    if let tell, let e = endpoint() { _ = post(tell, to: e, timeout: 5) }
                    if changed { say(Data(#"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"#.utf8)) }
                case .accepted:
                    break
                case .absent(let why), .failed(let why):
                    if introduces {
                        if let refused = AgentServer.refusal(message) {
                            var e: [String: Any] = ["code": refused.code, "message": refused.message]
                            if let data = refused.data { e["data"] = data }
                            reply(["error": e])
                        } else {
                            reply(["result": AgentServer.handshake(method, params) ?? [:]])
                            if method == "tools/list" { state.lock(); listed = 0; state.unlock() }
                        }
                    } else if method == "tools/call" {
                        reply(["result": ["resultType": "complete", "isError": true, "content": [["type": "text", "text": why]]]])
                    } else {
                        reply(["error": ["code": -32603, "message": why]])
                    }
                }
            }
            // The handshake, the list and a ping are answered here, in the order asked (the agent's next messages
            // assume them), and do not wait for a call that is held open.
            if method == "tools/call" {
                room.wait()
                calls.async { one(); room.signal() }
            } else {
                one()
            }
        }
        // The agent closed its end: what it asked before that is still answered.
        calls.sync(flags: .barrier) {}
        exit(0)
    }

    /// The app's name for one of this helper's calls: this process and the request's id.
    static func callKey(_ id: Any) -> String? {
        let raw: String
        if let n = id as? NSNumber { raw = n.stringValue } else if let s = id as? String { raw = s } else { return nil }
        let clean = String(raw.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0) ? Character($0) : "_" }.prefix(64))
        return clean.isEmpty ? nil : "\(getpid())-\(clean)"
    }

    /// While a call the agent is shown progress for waits, what the app says it is waiting for, every few seconds,
    /// as `notifications/progress`: an agent held in a build of minutes sees it go on, and is not left to call again.
    final class Progress {
        let token: Any, call: String
        private let lock = NSLock()
        private var done = false
        init(token: Any, call: String) { self.token = token; self.call = call }
        func start() {
            Thread.detachNewThread { [self] in
                let began = Date()
                var last = "", sent = 0.0
                let ask = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 0, "method": "greenroom/progress", "params": ["call": call]])
                while true {
                    for _ in 0..<15 { if finished { return }; Thread.sleep(forTimeInterval: 0.2) }
                    guard let ask, let e = endpoint(), let (status, data) = post(ask, to: e, timeout: 5), status == 200,
                          let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                          let result = answer["result"] as? [String: Any], result["running"] as? Bool == true else { continue }
                    let words = result["message"] as? String ?? ""
                    let waited = Date().timeIntervalSince(began).rounded()
                    // Progress only goes up; a note at least every 30 s even with nothing new to say.
                    guard waited > sent, words != last || waited - sent >= 30 else { continue }
                    if finished { return }
                    last = words; sent = waited
                    let note: [String: Any] = ["jsonrpc": "2.0", "method": "notifications/progress",
                                               "params": ["progressToken": token, "progress": waited,
                                                          "message": words.isEmpty ? "waiting, \(Int(waited)) s" : "\(words) (\(Int(waited)) s)"]]
                    if let data = try? JSONSerialization.data(withJSONObject: note) { say(data) }
                }
            }
        }
        private var finished: Bool { lock.lock(); defer { lock.unlock() }; return done }
        func stop() { lock.lock(); done = true; lock.unlock() }
    }

    /// One line at a time to the agent, whichever call or note it is: lines written together must not mix.
    private static let output = NSLock()
    private static func say(_ line: Data) { output.lock(); FileHandle.standardOutput.write(line + Data("\n".utf8)); output.unlock() }

    /// `screenshot` with `out`: the picture is written here, in the agent's own process, to a .png inside the
    /// `worktree` it names or the folder it runs in, and the answer says where in place of the picture (#194). The app
    /// writes no file an agent names (docs/AGENTS-INTERFACE.md, "What an agent cannot do"); and as the tool only reads
    /// and is allowed without asking, the shim keeps it to a picture in the agent's own folder, never over another file.
    static func kept(_ data: Data, _ params: [String: Any]) -> Data {
        guard params["name"] as? String == "screenshot", let args = params["arguments"] as? [String: Any], let out = args["out"] as? String,
              var answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var result = answer["result"] as? [String: Any], result["isError"] as? Bool != true,
              var content = result["content"] as? [[String: Any]],
              let at = content.firstIndex(where: { $0["type"] as? String == "image" }),
              let png = (content[at]["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return data }
        content.remove(at: at)   // a picture that was not kept is not answered either: at device size it is the costliest kind
        let here = URL(fileURLWithPath: folder, isDirectory: true)
        let base = ((args["worktree"] as? String).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true, relativeTo: here) } ?? here)
            .standardizedFileURL
        let file = URL(fileURLWithPath: out, relativeTo: base).standardizedFileURL
        do {
            try keep(png, at: file, inside: base)
            content.append(["type": "text", "text": "picture: \(file.path)"])
        } catch {
            content.append(["type": "text", "text": "the picture was not written to \(file.path): \(error.localizedDescription)"])
            result["isError"] = true
        }
        result["content"] = content
        answer["result"] = result
        return (try? JSONSerialization.data(withJSONObject: answer)) ?? data
    }

    private struct Refused: LocalizedError { let errorDescription: String? }

    private static func keep(_ png: Data, at file: URL, inside base: URL) throws {
        let fm = FileManager.default
        guard file.pathExtension.lowercased() == "png" else { throw Refused(errorDescription: "out is a .png file") }
        func within(_ u: URL, _ root: URL) -> Bool { u.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/") }
        guard within(file, base) else { throw Refused(errorDescription: "out is inside \(base.path)") }
        if (try? fm.destinationOfSymbolicLink(atPath: file.path)) != nil { throw Refused(errorDescription: "it is a symbolic link") }
        if fm.fileExists(atPath: file.path), let old = fm.contents(atPath: file.path), !old.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            throw Refused(errorDescription: "a file that is not a PNG is there")
        }
        // A folder on the way may be a link out of the worktree: where it really lands is looked at before anything is made.
        var there = file.deletingLastPathComponent()
        while !fm.fileExists(atPath: there.path), there.path != "/" { there.deleteLastPathComponent() }
        guard there.resolvingSymlinksInPath().path == base.resolvingSymlinksInPath().path || within(there.resolvingSymlinksInPath(), base.resolvingSymlinksInPath())
        else { throw Refused(errorDescription: "out is inside \(base.path)") }
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: file)
    }
}
