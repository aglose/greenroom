import Foundation

/// `sequence`: several steps on one simulator with nothing between them, for flows that cannot wait for a model to
/// answer each time (a code that expires). The steps are the tools that already drive a simulator, named in
/// `sequenceSteps` and nothing else: the only program a step can run is a script the owner allowed (`run_script`,
/// checked again when it runs). Every step is checked before the first one runs; the first that fails ends it; and
/// the person can stop it between any two, by pausing agents or taking the device.
extension AgentTools {
    static let sequenceSteps = ["tap", "type", "key", "swipe", "back", "open_url", "broadcast", "notifications", "set", "wait_for", "check", "run_script"]
    static let sequenceLimit = 20
    /// Seconds all steps may take together. The shim waits longer for a sequence (AgentShim.timeout): a step begun
    /// just before the end, a script's variable the person has to approve in 1Password, a turn behind another call.
    static let sequenceSeconds = 10...200

    static let sequenceTool: (name: String, description: String, schema: [String: Any]) = (
        "sequence", "Run up to \(sequenceLimit) steps on one simulator, one right after the other, and answer once: for what cannot wait for you between "
            + "steps (a code that expires). A step is {\"tool\": \"tap\", \"text\": \"Add\"}: the tool and its arguments beside it, without sim, the tool one of "
            + "\(sequenceSteps.joined(separator: ", ")). All steps are checked before the first runs. Stops at the first that fails (a wait_for that "
            + "times out, a check's FAIL, a script's exit other than 0) and says which steps ran and which did not. Answers a line per step and what changed on screen since the last answer.",
        acting(["steps": ["type": "array", "minItems": 1, "maxItems": sequenceLimit,
                          "items": ["type": "object", "properties": ["tool": ["type": "string", "enum": sequenceSteps]], "required": ["tool"]]],
                "timeout_s": ["type": "integer", "description": "for all steps together, 10-200 s (default 200)"], "worktree": worktree], required: ["steps"]))

    private struct Step { let tool: String; let args: [String: Any] }

    // MARK: Checking the steps

    private func checkedSteps(_ args: [String: Any]) throws -> [Step] {
        guard let raw = args["steps"] as? [Any], !raw.isEmpty else { throw Failure(message: "sequence needs steps: a list such as [{\"tool\": \"tap\", \"text\": \"Add\"}]") }
        guard raw.count <= AgentTools.sequenceLimit else { throw Failure(message: "a sequence has at most \(AgentTools.sequenceLimit) steps, not \(raw.count)") }
        return try raw.enumerated().map { i, one in
            do { return try step(one) } catch let f as Failure {
                throw Failure(message: "nothing was run. Step \(i + 1) of \(raw.count): \(f.message)")
            }
        }
    }

    private func step(_ raw: Any) throws -> Step {
        guard var args = raw as? [String: Any] else { throw Failure(message: "a step is an object such as {\"tool\": \"tap\", \"text\": \"Add\"}") }
        guard let name = args.removeValue(forKey: "tool") as? String, AgentTools.sequenceSteps.contains(name),
              let tool = AgentTools.tools.first(where: { $0.name == name }) else {
            throw Failure(message: "tool is one of \(AgentTools.sequenceSteps.joined(separator: ", "))")
        }
        for key in ["sim", "worktree", "changes"] where args[key] != nil { throw Failure(message: "a step takes no \(key): give it to the sequence") }
        let props = tool.schema["properties"] as? [String: Any] ?? [:]
        for (key, value) in args.sorted(by: { $0.key < $1.key }) {
            guard let p = props[key] as? [String: Any] else {
                throw Failure(message: "\(name) has no \(ScreenNode.quote(key)): it takes \(props.keys.filter { !["sim", "worktree", "changes"].contains($0) }.sorted().joined(separator: ", "))")
            }
            // check takes a criterion's number as a number too, and notifications a notification's.
            guard AgentTools.fits(value, p) || (["criterion", "open", "dismiss", "key"].contains(key) && AgentTools.fits(value, AgentTools.int)) else {
                let type = p["type"] as? String ?? "string"
                let kind = (p["enum"] as? [String])?.joined(separator: ", ") ?? (type == "array" ? ((p["items"] as? [String: Any])?["type"] as? String == "object" ? "a list of objects" : "a list of strings") : "a value of type \(type)")
                throw Failure(message: "\(name)'s \(key) is \((p["enum"] as? [String]) == nil ? "" : "one of ")\(kind)")
            }
        }
        for key in tool.schema["required"] as? [String] ?? [] where args[key] == nil { throw Failure(message: "\(name) needs \(key)") }
        func has(_ keys: String...) -> Bool { keys.allSatisfy { args[$0] != nil } }
        switch name {
        case "tap" where !(has("ref") || has("text") || has("x", "y")): throw Failure(message: "tap needs ref, text, or x and y")
        case "swipe" where !(has("direction") || has("x1", "y1", "x2", "y2")): throw Failure(message: "swipe needs direction, or x1, y1, x2 and y2")
        case "key": _ = try AgentTools.keyName(args)
        case "open_url": _ = try AgentTools.link(args)
        case "broadcast": _ = try AgentTools.broadcast(args)
        case "notifications":
            // A step acts: the list is for a call of its own, whose answer the agent reads.
            if case .list = try AgentTools.notificationRequest(args) { throw Failure(message: "notifications in a sequence needs open, action, dismiss or clear: list them in a call of its own") }
        case "set": _ = try AgentTools.settingAndValue(args)
        case "wait_for" where (args["text"] as? String)?.isEmpty ?? true: throw Failure(message: "wait_for needs text")
        case "check":
            // A judgement is of what the agent looked at, and it looks at nothing between these steps.
            if has("passed") { throw Failure(message: "a check's own judgement (passed) is for a call of its own, after you have looked") }
            if try (args["visible"] as? [String] ?? []).isEmpty && (args["absent"] as? [String] ?? []).isEmpty && PropertyAssertion.parse(args["properties"]).isEmpty {
                throw Failure(message: "check needs visible or absent texts or properties")
            }
        case "run_script": _ = try allowedScript(args)
        default: break
        }
        return Step(tool: name, args: args)
    }

    /// Whether a value is what a schema's property takes.
    private static func fits(_ value: Any, _ property: [String: Any]) -> Bool {
        let isBool = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
        switch property["type"] as? String ?? "string" {
        case "string": return (value as? String).map { (property["enum"] as? [String])?.contains($0) ?? true } ?? false
        case "integer": return !isBool && value is Int
        case "boolean": return isBool
        case "array": return (property["items"] as? [String: Any])?["type"] as? String == "object" ? value is [[String: Any]] : value is [String]
        default: return false
        }
    }

    // MARK: Running them

    func sequence(_ args: [String: Any], _ connection: Connection) throws -> [[String: Any]] {
        let s = try sim(args), name = id(s), size = try listing(args)
        let steps = try checkedSteps(args)
        // What each reference names now, which is what the agent saw: a reference can pass to other text in the same
        // place, and between these steps the agent is not told.
        var named: [String: ScreenNode] = [:]
        for (i, step) in steps.enumerated() {
            guard let ref = step.args["ref"] as? String else { continue }
            guard let node = s.tree.node(ref: ref) else {
                throw Failure(message: "nothing was run. Step \(i + 1) of \(steps.count): \(ref) is not on screen: call screen, or name what will be by its text")
            }
            named[ref] = node
        }
        let range = AgentTools.sequenceSeconds
        let seconds = min(max(args["timeout_s"] as? Int ?? range.upperBound, range.lowerBound), range.upperBound)
        let end = Date().addingTimeInterval(TimeInterval(seconds))
        let timeUp = "the sequence's \(seconds) s were up"
        // Who has the device is asked as for any action on this simulator, whichever steps these are.
        let here: [String: Any] = ["sim": name]
        let owner = target("sequence", here, connection)
        let begun = interruptions(owner)
        func held() -> Failure? {
            do { try refuseIfHeld("sequence", here, connection) } catch { return error as? Failure }
            return interruptions(owner) == begun ? nil
                : Failure(message: "The person at the Mac paused the agent or took the device while the sequence ran, and has given it back: look at the screen before going on")
        }

        let before = s.tree.nodes, was = activity(s)
        var lines: [String] = []
        var ran = 0
        /// Why it ended before its last step, and whether that is a check's FAIL (an answer, not an error).
        var stop: (why: String, verdict: Bool)?
        for (i, step) in steps.enumerated() {
            let label = "\(i + 1) \(step.tool)"
            if let f = held() { stop = ("before step \(i + 1) of \(steps.count) (\(step.tool)): \(f.message)", false); break }
            let left = end.timeIntervalSinceNow
            if left <= 0 { stop = ("before step \(i + 1) of \(steps.count) (\(step.tool)): \(timeUp)", false); break }
            do {
                // (A field's label is what was typed in it, so it changes and stays the same field.)
                if let ref = step.args["ref"] as? String, let was = named[ref], let now = s.tree.node(ref: ref), now.label != was.label, !(was.field && now.field) {
                    throw Failure(message: "\(ref) was \(ScreenNode.quote(was.label)) when the sequence began and is \(ScreenNode.quote(now.label)) now")
                }
                if step.tool == "run_script", left < 10 { throw Failure(message: "\(Int(left)) s are left for the script, which is too few") }
                let r = try run(step, on: s, next: i + 1 < steps.count ? steps[i + 1].tool : nil, left: left, connection: connection, interrupted: held)
                ran += 1
                lines.append("\(label): \(r.lines.joined(separator: "\n   "))")
                if !r.ok {
                    stop = ("at step \(i + 1) of \(steps.count) (\(step.tool))" + (step.tool != "check" && end.timeIntervalSinceNow <= 0 ? ": \(timeUp)" : ""), step.tool == "check")
                    break
                }
            } catch let f as Failure {
                ran += 1
                lines.append("\(label): FAILED")
                stop = ("at step \(i + 1) of \(steps.count) (\(step.tool)): \(f.message)" + (end.timeIntervalSinceNow <= 0 ? " (\(timeUp))" : ""), false)
                break
            }
        }

        var out: [String]
        if let stop {
            let rest = steps.enumerated().dropFirst(ran).map { "\($0.offset + 1) \($0.element.tool)" }
            out = ["\(stop.verdict ? "FAIL | " : "")\(name) sequence stopped \(stop.why)"] + lines
            if !rest.isEmpty { out.append("not run: " + rest.joined(separator: ", ")) }
        } else {
            out = ["\(name) sequence: all \(steps.count) step\(steps.count == 1 ? "" : "s") ran | \(activity(s))"] + lines
        }
        out += screenSince(before, was, s, size, scrolled: steps.allSatisfy { $0.tool == "swipe" })
        if let stop, !stop.verdict { throw Failure(message: out.joined(separator: "\n")) }
        return text(out.joined(separator: "\n"))
    }

    /// One step, as a call of its own is: recorded, in the person's list of calls, and a check of a criterion ticks
    /// it. What the person said is not handed over here but once, with the whole answer (`call`).
    private func run(_ step: Step, on s: Simulator, next: String?, left: TimeInterval, connection: Connection,
                     interrupted: @escaping () -> Failure?) throws -> (lines: [String], ok: Bool) {
        var args = step.args
        args["sim"] = id(s)
        currentSim = s
        beginRecording(s)
        do {
            var ok = true
            var lines: [String]
            switch step.tool {
            case "wait_for":
                args["timeout_ms"] = min(args["timeout_ms"] as? Int ?? 10_000, Int(left * 1000))
                // A check or another wait reads the screen at once, and the check settles it: settling here first cost up
                // to 2.5 s, in which a snackbar this step had just seen went (#161). Any other step needs a screen at rest.
                lines = [Self.first(try waitFor(args, settle: !["check", "wait_for"].contains(next), interrupted: interrupted))]
            case "run_script":
                args["timeout_s"] = min(args["timeout_s"] as? Int ?? 120, Int(left))
                let r = try runScript(args, lines: 10)
                ok = r.ok
                let output = r.answer.range(of: "\n--- output\n").map { r.answer[$0.upperBound...].split(separator: "\n").map(String.init) } ?? []
                lines = [Self.first(r.answer)] + output
            default:
                let answer = try perform(step.tool, args, connection).first?["text"] as? String ?? ""
                lines = [Self.first(answer)]
                if step.tool == "check" {
                    // The tree follows the screen it settled, for a later step that names a reference.
                    let raw = s.sendSync("nodes")
                    if !raw.hasPrefix("error") { s.tree.update(ScreenNode.parse(raw)) }
                    ok = answer.hasPrefix("PASS")
                    if let more = noteCheck(lines[0], args, connection) { lines += more.split(separator: "\n").map(String.init) }
                }
            }
            noteRecording(step.tool, step.args, failed: false)
            report(step.tool, lines[0], failed: false, connection)
            return (lines, ok)
        } catch let f as Failure {
            noteRecording(step.tool, step.args, failed: true)
            report(step.tool, f.message, failed: true, connection)
            throw f
        }
    }

    private static func first(_ answer: String) -> String { answer.split(separator: "\n").first.map(String.init) ?? "" }

    /// What changed on screen since `before` (what the agent was last answered), with the references the agent may use next. Nothing when the
    /// simulator no longer answers.
    private func screenSince(_ before: [ScreenNode], _ was: String, _ s: Simulator, _ size: ScreenTree.Size, scrolled: Bool) -> [String] {
        guard s.waitWhileRestarting() else { return [] }
        let raw = s.sendSync("nodes")
        guard !raw.hasPrefix("error") else { return [] }
        s.tree.update(ScreenNode.parse(raw))
        var lines = ScreenTree.change(from: before, to: s.tree.nodes).lines(size: size, activity: (was, activity(s)), scrolled: scrolled)
        if lines.isEmpty { lines = ["no change in the screen's text"] }
        if let asked = permissionLine(s) { lines.insert(asked, at: 0) }
        return ["--- what changed on screen since the last answer"] + lines
    }
}
