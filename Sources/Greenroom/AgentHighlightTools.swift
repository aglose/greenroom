import AppKit

/// The `highlight` tool: an agent points something out on a simulator's screen for the person at the Mac, or lays
/// out the steps for them to repeat what it verified. Nothing is sent to the app: the marks are drawn over its
/// picture (Highlights, HighlightOverlay).
extension AgentTools {
    static let highlightMarks = 6, highlightSteps = 12, highlightNote = 140

    private static let highlightMark: [String: Any] = [
        "ref": ["type": "string", "description": "a node on screen now (e3)"],
        "text": ["type": "string", "description": "a node by its text, as tap finds it"],
        "x": int, "y": int,
        "w": ["type": "integer", "description": "with x and y: an area's width (and h its height) in pixels; without, a point"], "h": int,
        "note": ["type": "string", "description": "a few words shown beside it, at most \(highlightNote) characters"],
        "gesture": ["type": "string", "enum": Highlight.Gesture.allCases.map(\.rawValue),
                    "description": "what to do there, shown by a fingertip; a swipe is the finger's way, as swipe's direction (swipe_up shows later content)"],
    ]

    static let highlightTool: (name: String, description: String, schema: [String: Any]) = (
        "highlight", "Point something out on the simulator's screen to the person at the Mac, without touching the app: a glowing outline round "
            + "a node (ref or text) or an area (x, y, w, h), a note beside it, and a gesture shown on it. marks: up to \(highlightMarks) on this screen at once. "
            + "steps: a path of up to \(highlightSteps) for the person to repeat what you verified, one step shown at a time: a step is done when they make its "
            + "gesture (or press its note's button), and names its node by text, as later screens are not there yet. A mark follows its node while the "
            + "screen scrolls. It shows for seconds (default 8); with hold, and always for steps, until you clear it or the person closes it. "
            + "clear takes it away. Without arguments it answers what shows and how far the person is.",
        schema(highlightMark.merging([
            "marks": ["type": "array", "minItems": 1, "maxItems": highlightMarks, "items": ["type": "object", "properties": highlightMark, "additionalProperties": false]],
            "steps": ["type": "array", "minItems": 1, "maxItems": highlightSteps, "items": ["type": "object", "properties": highlightMark, "additionalProperties": false]],
            "seconds": ["type": "integer", "description": "how long it shows, 1-600 (default 8; steps stay until walked unless this is given)"],
            "hold": ["type": "boolean", "description": "stay until cleared or closed"],
            "dim": ["type": "boolean", "description": "dim the rest of the screen (default true)"],
            "clear": bool,
        ]) { a, _ in a }))

    /// Whether this call only asks what is highlighted.
    static func highlightReads(_ args: [String: Any]) -> Bool {
        !["ref", "text", "x", "y", "note", "gesture", "marks", "steps", "clear"].contains { args[$0] != nil && !(args[$0] is NSNull) }
    }

    func highlight(_ args: [String: Any], _ connection: Connection) throws -> String {
        let s = try sim(args), sid = id(s)
        if args["clear"] as? Bool == true {
            let was: Bool = DispatchQueue.main.sync {
                let showing = s.highlights?.isShowing ?? false
                s.highlights?.clear()
                return showing
            }
            return "\(sid) " + (was ? "the highlight is cleared" : "nothing was highlighted")
        }
        if AgentTools.highlightReads(args) {
            return "\(sid) " + DispatchQueue.main.sync { s.highlights?.status ?? "nothing is highlighted" }
        }
        let single = ["ref", "text", "x", "y", "note", "gesture"].contains { args[$0] != nil && !(args[$0] is NSNull) }
        let many = args["marks"] as? [[String: Any]], path = args["steps"] as? [[String: Any]]
        if args["marks"] != nil, many == nil { throw Failure(message: "marks is a list of marks, each with ref, text, or x and y") }
        if args["steps"] != nil, path == nil { throw Failure(message: "steps is a list of steps, each with text, a gesture or a note") }
        guard [single, many != nil, path != nil].filter({ $0 }).count == 1 else {
            throw Failure(message: "highlight takes one mark (ref, text, or x and y, with note and gesture), or marks, or steps: not several of them")
        }
        let device = s.deviceSize
        guard device.width > 0 else { throw Failure(message: "\(sid) has no picture yet: wait for it to start") }
        let fresh = nodes(s)
        var steps: [[Highlight]]
        if let path {
            guard (1...AgentTools.highlightSteps).contains(path.count) else { throw Failure(message: "steps takes 1 to \(AgentTools.highlightSteps) steps") }
            steps = try path.enumerated().map { [try mark($0.element, s, fresh, device, here: false, what: "step \($0.offset + 1)")] }
        } else if let many {
            guard (1...AgentTools.highlightMarks).contains(many.count) else { throw Failure(message: "marks takes 1 to \(AgentTools.highlightMarks) marks") }
            steps = [try many.enumerated().map { try mark($0.element, s, fresh, device, here: true, what: "mark \($0.offset + 1)") }]
        } else {
            steps = [[try mark(args, s, fresh, device, here: true, what: "highlight")]]
        }
        var seconds: TimeInterval? = (args["seconds"] as? Int).map { TimeInterval(min(max($0, 1), 600)) }
        if args["hold"] as? Bool == true { seconds = nil } else if seconds == nil, path == nil { seconds = 8 }

        // The session's agent hears of a path walked to its end, or closed, on its next answer.
        let worktree = connection.session?.worktree.path ?? sessionOf(s)?.worktree.path
        let isPath = path != nil
        let onStage: Bool = DispatchQueue.main.sync {
            let h = s.highlights ?? Highlights(s)
            s.highlights = h
            h.onEnd = { [weak self] end, step, of in
                guard isPath, let worktree else { return }
                switch end {
                case .finished: self?.addNotice(worktree, "The person walked the \(of) step\(of == 1 ? "" : "s") you highlighted on \(sid) to the end.")
                case .dismissed: self?.addNotice(worktree, "The person closed the steps you highlighted on \(sid) at step \(step) of \(of).")
                default: break
                }
            }
            h.show(steps, path: isPath, seconds: seconds, dims: args["dim"] as? Bool ?? true, nodes: fresh)
            return self.workbench?.isOnStage(s) ?? false
        }

        func said(_ m: Highlight) -> String {
            switch (m.gesture, m.target) {
            case (let g?, .none): return g.words
            case (let g?, _): return "\(g.words) \(m.name)"
            case (nil, .none): return "a note"
            default: return m.name
            }
        }
        let life = seconds.map { "for \(Int($0)) s" } ?? "until you clear it or the person closes it"
        var lines: [String]
        if isPath {
            lines = ["\(sid) showing the person \(steps.count) step\(steps.count == 1 ? "" : "s"), one at a time, \(seconds == nil ? "until they are walked, cleared or closed" : life):"]
            for (i, step) in steps.enumerated() {
                let m = step[0]
                let there = m.isNode ? (Highlights.place(m, in: fresh) != nil ? " (on screen)" : " (not on screen yet)") : ""
                lines.append("\(i + 1) \(said(m))\(there)")
            }
            lines.append("highlight without arguments answers how far they are")
        } else {
            lines = ["\(sid) highlighted \(steps[0].map(said).joined(separator: ", ")) \(life)"]
        }
        if !onStage { lines.append("\(sid) is not on the stage now, so the person does not see it until it is") }
        return lines.joined(separator: "\n")
    }

    /// One mark as the agent wrote it. `here`: it must be on the screen now (a step of a path need not be yet).
    private func mark(_ m: [String: Any], _ s: Simulator, _ fresh: [ScreenNode], _ device: CGSize, here: Bool, what: String) throws -> Highlight {
        var gesture: Highlight.Gesture?
        if let g = m["gesture"] as? String {
            guard let known = Highlight.Gesture(rawValue: g) else {
                throw Failure(message: "\(what): gesture is one of \(Highlight.Gesture.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            gesture = known
        }
        // One line, and no longer than a person reads at a glance.
        let note = String(((m["note"] as? String) ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces).prefix(AgentTools.highlightNote))
        var target = Highlight.Target.none
        if let ref = m["ref"] as? String {
            let n = try resolve(s, ref: ref)
            target = .node(label: n.label, id: n.resourceId,
                           bounds: CGRect(x: n.left, y: n.top, width: n.right - n.left, height: n.bottom - n.top), loose: false)
        } else if let t = m["text"] as? String, !t.isEmpty {
            let asked = Highlight(target: .node(label: t, id: "", bounds: .zero, loose: true))
            if let found = Highlights.place(asked, in: fresh) {
                target = .node(label: found.label, id: "", bounds: found.frame, loose: false)
            } else if here {
                throw Failure(message: "\(what): no node with text \(ScreenNode.quote(t)) on screen: call screen")
            } else {
                target = asked.target
            }
        } else if let x = m["x"] as? Int, let y = m["y"] as? Int {
            let w = m["w"] as? Int ?? 0, h = m["h"] as? Int ?? 0
            // A point is a small area: its outline is drawn no smaller than a fingertip.
            let r = w > 0 && h > 0 ? CGRect(x: x, y: y, width: w, height: h) : CGRect(x: x - 1, y: y - 1, width: 2, height: 2)
            guard r.intersects(CGRect(origin: .zero, size: device)) else {
                throw Failure(message: "\(what): \(x),\(y) is not on the screen (\(Int(device.width))x\(Int(device.height)))")
            }
            target = .area(r)
        } else if m["x"] != nil || m["y"] != nil {
            throw Failure(message: "\(what): an area needs both x and y")
        }
        if case .none = target {
            if gesture == .tap || gesture == .longPress { throw Failure(message: "\(what): a \(gesture!.words) needs a place: ref, text, or x and y") }
            if gesture == nil, note.isEmpty { throw Failure(message: "\(what) points at nothing: give ref, text, x and y, a swipe gesture or a note") }
        }
        return Highlight(target: target, note: note, gesture: gesture)
    }
}
