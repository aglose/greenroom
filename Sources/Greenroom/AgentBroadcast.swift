import Foundation

/// `broadcast`: a broadcast intent to the app that runs, as `adb shell am broadcast` sends one, without adb on the
/// device (turning it on restarts the app, which loses what the app had set up: issue 156). The engine runs the line
/// itself (`tabshell limited`, apksim's TabShell) and keeps it to the app: a component of another package is refused.
struct Broadcast {
    let action: String
    let component: String?
    /// Each extra as `am` takes it: its option, its key and its value.
    let extras: [(option: String, key: String, value: String)]

    struct Problem: Error { let message: String }

    static let grammar = "an extra is TYPE:KEY=VALUE with the type es (string), ez (true or false), ei (int), el (long) or ef (float), such as es:user=Ann or ez:debug=true"

    static func isAction(_ s: String) -> Bool { s.range(of: "\\A[A-Za-z0-9_.$:/-]{1,255}\\z", options: .regularExpression) != nil }

    /// The extras are written as in the launch option `--broadcast`. What is wrong is said without the value, which can be a secret.
    init(action: String, component: String? = nil, extras given: [String] = []) throws {
        guard Broadcast.isAction(action) else { throw Problem(message: "action is an intent action such as com.example.app.SET_FLAG") }
        if let component, component.range(of: "\\A[A-Za-z0-9_.]+/[A-Za-z0-9_.$]+\\z", options: .regularExpression) == nil {
            throw Problem(message: "component is PACKAGE/CLASS such as com.example.app/.DebugReceiver")
        }
        self.action = action
        self.component = component
        extras = try given.enumerated().map { i, one in
            let wrong = "extra \(i + 1): "
            // By code point: to a Character, `=` with a combining mark after it is no `=`.
            let u = one.unicodeScalars
            guard let colon = u.firstIndex(of: ":"), let eq = u.firstIndex(of: "="), colon < eq else { throw Problem(message: wrong + Broadcast.grammar) }
            let type = String(u[..<colon]), key = String(u[u.index(after: colon)..<eq]), text = String(u[u.index(after: eq)...])
            guard !key.isEmpty else { throw Problem(message: wrong + Broadcast.grammar) }
            // A number is written again in decimal: `am` would read 010 as octal, and the launch option does not.
            let value: String?
            switch type {
            case "es": value = text
            case "ez": value = ["true", "false"].contains(text) ? text : nil
            case "ei": value = Int32(text).map(String.init)
            case "el": value = Int64(text).map(String.init)
            case "ef": value = Float(text).flatMap { $0.isFinite ? String($0) : nil }
            default: throw Problem(message: wrong + Broadcast.grammar)
            }
            guard let value else { throw Problem(message: wrong + "the value of \(ScreenNode.quote(key)) does not fit \(type) (\(Broadcast.grammar))") }
            // The engine looks for a pipe after it has taken the quotes off.
            guard key != "|", value != "|" else { throw Problem(message: wrong + "the engine takes no key or value that is | alone") }
            return ("--" + type, key, value)
        }
    }

    /// The command line, every word in single quotes: the engine's shell (AdbShell.parse) then takes spaces, `;`, `&&`
    /// and `>` in one as they are, and a quote of its own is `'\''`. By code point, as that shell reads it: a quote with a
    /// combining mark after it is a quote to it, and none to a comparison of characters.
    var line: String {
        var words = ["-a", action]
        if let component { words += ["-n", component] }
        for e in extras { words += [e.option, e.key, e.value] }
        return "am broadcast " + words.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''", options: .literal) + "'" }.joined(separator: " ")
    }

    var command: String { "tabshell limited " + Data(line.utf8).base64EncodedString() }

    /// What the engine answered (`ok STATUS BASE64`; a line that failed is `ok` too, with another status), in words.
    /// `seconds` is how long it took: the engine gives the receivers 10 s, then says result=0 as when none set one.
    static func outcome(_ answer: String, seconds: TimeInterval) throws -> String {
        let parts = answer.split(separator: " ")
        guard parts.count >= 2, parts[0] == "ok", let status = Int(parts[1]),
              let out = Data(base64Encoded: parts.count > 2 ? String(parts[2]) : "").map({ String(decoding: $0, as: UTF8.self) }) else {
            // The engine does not take back what it has put to the app's main thread.
            let late = answer.contains("TimeoutException") || answer.contains("no answer within")
            throw Problem(message: "broadcast: " + (late ? "the app did not take it in time (its main thread is busy). It may still be delivered: look before you send it again"
                                                         : String(answer.prefix(300))))
        }
        let completed = out.range(of: "Broadcast completed: ")
        guard status == 0, let completed else {
            let why = out.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "apksim: not allowed from a page: ", with: "")
            throw Problem(message: "broadcast: " + (why.isEmpty ? "the engine answered status \(status)" : String(why.prefix(300))))
        }
        var result = out[completed.upperBound...].split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if result.count > 500 { result = result.prefix(500) + "…" }
        guard result == "result=0" else { return result }
        return seconds >= 10 ? "result=0 after \(Int(seconds)) s: a receiver was perhaps not done in time, or the app was busy" : "result=0: no receiver set a result, or none heard it"
    }
}

extension AgentTools {
    static let broadcastTool: (name: String, description: String, schema: [String: Any]) = (
        "broadcast", "Send a broadcast intent to the running app, without restarting it (no adb needed): a debug receiver's action and extras. It goes to this app alone. "
            + "Answers the result the receivers set and what changed. To send one at launch, before the first screen: launch with options \"--broadcast 'ACTION;es:KEY=VALUE;ez:KEY=true'\".",
        acting(["action": str,
                "component": ["type": "string", "description": "PACKAGE/CLASS of one of the app's receivers (com.example.app/.DebugReceiver), for one that declares no action"],
                "extras": ["type": "array", "items": ["type": "string"],
                           "description": "each TYPE:KEY=VALUE, type es string, ez true|false, ei int, el long, ef float: [\"es:user=Ann Lee\", \"ez:debug=true\"]"]],
               required: ["action"]))

    static func broadcast(_ args: [String: Any]) throws -> Broadcast {
        func given(_ key: String) -> Any? { args[key].flatMap { $0 is NSNull ? nil : $0 } }
        guard let action = args["action"] as? String else { throw Failure(message: "broadcast needs action") }
        let component = given("component"), extras = given("extras")
        guard component == nil || component is String else { throw Failure(message: "component is PACKAGE/CLASS") }
        guard extras == nil || extras is [String] else { throw Failure(message: "extras is a list of strings: \(Broadcast.grammar)") }
        do { return try Broadcast(action: action, component: component as? String, extras: extras as? [String] ?? []) }
        catch let p as Broadcast.Problem { throw Failure(message: p.message) }
    }

    func sendBroadcast(_ args: [String: Any]) throws -> String {
        let s = try sim(args), size = try listing(args)
        let broadcast = try AgentTools.broadcast(args)
        let before = activity(s)
        let start = Date()
        // On a connection of its own: the engine answers when the receivers are done (up to 10 s for one that goes
        // async), and the person's touches would wait behind it. 60 s is the engine's own limit for such a line.
        let answered = s.sendAside(broadcast.command, timeout: 60)
        do {
            let outcome = try Broadcast.outcome(answered, seconds: Date().timeIntervalSince(start))
            return answer(s, head: "sent \(broadcast.action) (\(outcome))", before: before, size: size)
        } catch let p as Broadcast.Problem { throw Failure(message: p.message) }
    }
}
