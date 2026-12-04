import AppKit

/// The `highlight` tool: an agent points something out on a simulator's screen for the person at the Mac, or lays
/// out the steps for them to repeat what it verified. Nothing is sent to the app: the marks are drawn over its
/// picture (Highlights, HighlightOverlay).
extension AgentTools {
    static let highlightMarks = 6, highlightSteps = 12, highlightNote = 140, highlightButton = 24, highlightBody = 2000, highlightTitle = 80
    /// The longest a `highlight` wait waits: as long as `review`'s, as a person reads and tries each step at their own
    /// pace (#237).
    static let highlightWait = 1800
    /// The most of a question the person asks from a step that the agent is given.
    static let highlightAsk = 2000

    private static let highlightMark: [String: Any] = [
        "ref": ["type": "string", "description": "a node on screen now (e3)"],
        "text": ["type": "string", "description": "a node by its text, as tap finds it"],
        "x": int, "y": int,
        "w": ["type": "integer", "description": "with x and y: an area's width (and h its height) in pixels; without, a point"], "h": int,
        "note": ["type": "string", "description": "a few words shown beside it, at most \(highlightNote) characters"],
        "gesture": ["type": "string", "enum": Highlight.Gesture.allCases.map(\.rawValue),
                    "description": "what to do there, shown by a fingertip; a swipe is the finger's way, as swipe's direction (swipe_up shows later content)"],
    ]

    /// A step of a path is a mark that can also name its note's button, and say more than its note in the Session
    /// panel beside the simulator (#238).
    private static let highlightStep: [String: Any] = highlightMark.merging([
        "button": ["type": "string", "description": "the words of a button on the step's note that goes on to the next step (\"Next\"), with or without a gesture; "
                   + "on the last step it ends the path. At most \(highlightButton) characters. Without it, a step with no gesture has Next (Done on the last) and one with a gesture Skip"],
        "body": ["type": "string", "description": "what you have to say at this stop, in Markdown (a few paragraphs, at most \(highlightBody) characters): what the old build "
                 + "showed here, what this one shows and why. Shown in the Session panel beside the simulator while the step shows; note stays the short label on the screen"],
        "before": ["type": "string", "description": "a PNG or JPEG of the screen before the change, a file in your worktree (a path relative to it): shown with the body, for the person to compare"],
        "before_screen": ["type": "string", "description": "instead of before: a screen id from your last changes, whose base side is shown"],
    ]) { a, _ in a }

    static let highlightTool: (name: String, description: String, schema: [String: Any]) = (
        "highlight", "Point something out on the simulator's screen to the person at the Mac, without touching the app: a glowing outline round "
            + "a node (ref or text) or an area (x, y, w, h), a note beside it, and a gesture shown on it. marks: up to \(highlightMarks) on this screen at once. "
            + "steps: a path of up to \(highlightSteps) for the person to repeat what you verified, one step shown at a time: a step is done when they make its "
            + "gesture on its node (or press its note's button; you are told which), and names its node by text, as later screens are not there yet. You are told on your next answer "
            + "each time the person goes on a step; to drive the app between steps yourself (the person only presses Next), call highlight with wait: it "
            + "answers when the person goes on, asks you something from the step (their words follow as \"--- from the person\") or ends the path, "
            + "then bring the app to the next step's screen. While steps of yours show and the person is not through them, your turn's end is "
            + "answered with where they are, for you to wait again. A mark follows its node while the "
            + "screen scrolls. A step's body (Markdown) and before picture, and the path's title, show in the Session panel beside the simulator "
            + "while the step does: say there what the note has no room for. It shows for seconds (default 8); with hold, and always for steps, until you clear it or the person closes it. "
            + "clear takes it away. Without arguments it answers what shows and how far the person is.",
        schema(highlightMark.merging([
            "marks": ["type": "array", "minItems": 1, "maxItems": highlightMarks, "items": ["type": "object", "properties": highlightMark, "additionalProperties": false]],
            "steps": ["type": "array", "minItems": 1, "maxItems": highlightSteps, "items": ["type": "object", "properties": highlightStep, "additionalProperties": false]],
            "title": ["type": "string", "description": "with steps: what the path is (\"Walkthrough: the banner fix\"), at most \(highlightTitle) characters, over the steps in the Session panel"],
            "seconds": ["type": "integer", "description": "how long it shows, 1-600 (default 8; steps stay until walked unless this is given)"],
            "hold": ["type": "boolean", "description": "stay until cleared or closed"],
            "dim": ["type": "boolean", "description": "dim the rest of the screen (default true)"],
            "clear": bool,
            "wait": ["type": "boolean", "description": "with no marks or steps: wait until the person goes on from the step shown, asks you something "
                     + "from it or the path ends (at once if they did since your last highlight call), then answer how far they are"],
            "timeout_s": ["type": "integer", "description": "with wait: how long this call waits, 1-\(highlightWait) s (default 120); the steps stay"],
        ]) { a, _ in a }))

    /// Whether this call only asks what is highlighted.
    static func highlightReads(_ args: [String: Any]) -> Bool {
        !["ref", "text", "x", "y", "note", "gesture", "marks", "steps", "clear", "title", "body", "before", "before_screen"].contains { args[$0] != nil && !(args[$0] is NSNull) }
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
            if args["wait"] as? Bool == true { return "\(sid) " + (try waitForStep(s, args, connection)) }
            // The worktree first: finding the simulator's session waits on the main thread itself.
            let worktree = highlightWorktree(s, connection)
            return "\(sid) " + DispatchQueue.main.sync { heard(s, worktree) }
        }
        let single = ["ref", "text", "x", "y", "note", "gesture", "body", "before", "before_screen"].contains { args[$0] != nil && !(args[$0] is NSNull) }
        let many = args["marks"] as? [[String: Any]], path = args["steps"] as? [[String: Any]]
        if args["marks"] != nil, many == nil { throw Failure(message: "marks is a list of marks, each with ref, text, or x and y") }
        if args["steps"] != nil, path == nil { throw Failure(message: "steps is a list of steps, each with text, a gesture or a note") }
        guard [single, many != nil, path != nil].filter({ $0 }).count == 1 else {
            throw Failure(message: "highlight takes one mark (ref, text, or x and y, with note and gesture), or marks, or steps: not several of them")
        }
        let title = ((args["title"] as? String) ?? "").split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if !title.isEmpty {
            guard path != nil else { throw Failure(message: "title is for steps: it names the path in the Session panel") }
            guard title.count <= AgentTools.highlightTitle else { throw Failure(message: "title is at most \(AgentTools.highlightTitle) characters") }
        }
        let device = s.deviceSize
        guard device.width > 0 else { throw Failure(message: "\(sid) has no picture yet: wait for it to start") }
        // The session's agent hears of a path walked to its end, or closed, and of each step the person goes on
        // from, on its next answer (#191); a step's before picture is a file of its worktree.
        let worktree = highlightWorktree(s, connection)
        let fresh = nodes(s)
        var steps: [[Highlight]]
        if let path {
            guard (1...AgentTools.highlightSteps).contains(path.count) else { throw Failure(message: "steps takes 1 to \(AgentTools.highlightSteps) steps") }
            steps = try path.enumerated().map { [try mark($0.element, s, fresh, device, here: false, worktree: worktree, what: "step \($0.offset + 1)")] }
        } else if let many {
            guard (1...AgentTools.highlightMarks).contains(many.count) else { throw Failure(message: "marks takes 1 to \(AgentTools.highlightMarks) marks") }
            steps = [try many.enumerated().map { try mark($0.element, s, fresh, device, here: true, worktree: worktree, what: "mark \($0.offset + 1)") }]
        } else {
            steps = [[try mark(args, s, fresh, device, here: true, worktree: worktree, what: "highlight")]]
        }
        var seconds: TimeInterval? = (args["seconds"] as? Int).map { TimeInterval(min(max($0, 1), 600)) }
        if args["hold"] as? Bool == true { seconds = nil } else if seconds == nil, path == nil { seconds = 8 }

        let own = connection.session?.worktree.path
        let isPath = path != nil
        let (onStage, inPanel): (Bool, Bool) = DispatchQueue.main.sync {
            let h = s.highlights ?? Highlights(s)
            s.highlights = h
            h.onEnd = { [weak self, weak h] end, step, of in
                guard isPath, let self, let worktree else { return }
                // The end says more than the last step's notice, which goes.
                if end == .finished || end == .dismissed { self.dropNotices(worktree) { Self.isStepNotice($0, sid: sid) } }
                // Which steps the app had the person's gesture for, and which were passed by hand (#190).
                let walked = h?.last?.walked ?? ""
                let how = walked.isEmpty ? "." : ": " + walked + "."
                switch end {
                case .finished: self.addNotice(worktree, "The person walked the \(of) step\(of == 1 ? "" : "s") you highlighted on \(sid) to the end" + how)
                case .dismissed: self.addNotice(worktree, "The person closed the steps you highlighted on \(sid) at step \(step) of \(of)" + how)
                default: break
                }
            }
            h.onStep = nil
            // Whose path it is: that agent's turn's end is held while the person walks it, and their questions from
            // a step go to it as their comments do, by its next answer, a wait or its turn's end (#237). The caller's
            // own session only: its turn's end and its answers are where those reach it. Set before showing, as the
            // first step's note is made then, with an ask button or without.
            h.agent = isPath ? own : nil
            h.onAsk = isPath && own != nil ? { [weak self, weak h] words in
                guard let self, let own, let h, h.stepsOn else { return }
                WorkStore.shared.addComment(own, text: "On step \(h.index + 1) of \(h.steps.count) you highlighted on \(sid): " + String(words.prefix(AgentTools.highlightAsk)))
                self.workbench?.agentChanged()
            } : nil
            h.show(steps, path: isPath, seconds: seconds, dims: args["dim"] as? Bool ?? true, title: title, nodes: fresh)
            h.heard = h.moves
            // Set after showing: a first step already behind on the screen as it is now is no news of the person.
            // One notice of the steps at a time, the latest: a long path must not push the session's other notices
            // out of the few that are kept.
            h.onStep = { [weak self] step, of, on in
                guard isPath, let self, let worktree, step >= 2, step - 2 < steps.count else { return }
                self.dropNotices(worktree) { Self.isStepNotice($0, sid: sid) }
                self.addNotice(worktree, Self.stepNotice(steps[step - 2][0], step: step, of: of, on: on, sid: sid))
            }
            // What the note has no room for is read beside the simulator: the panel opens for it when the right side
            // is free (#238).
            if h.isNarrated { self.workbench?.review.walkthroughStarted(on: s) }
            return (self.workbench?.isOnStage(s) ?? false, self.workbench?.review.showsWalkthrough(of: s) ?? false)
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
            lines = ["\(sid) showing the person \(steps.count) step\(steps.count == 1 ? "" : "s")\(title.isEmpty ? "" : " of " + ScreenNode.quote(title)), one at a time, "
                     + "\(seconds == nil ? "until they are walked, cleared or closed" : life):"]
            for (i, step) in steps.enumerated() {
                let m = step[0]
                let there = m.isNode ? (Highlights.place(m, in: fresh) != nil ? " (on screen)" : " (not on screen yet)") : ""
                let more = [m.body.isEmpty ? nil : "its body", m.before.map { "before \($0.lastPathComponent)" }].compactMap { $0 }
                lines.append("\(i + 1) \(said(m))\(there)" + (more.isEmpty ? "" : "; " + more.joined(separator: ", ")))
            }
            if steps.contains(where: { !$0[0].body.isEmpty || $0[0].before != nil }) || !title.isEmpty {
                lines.append(inPanel ? "the Session panel beside the simulator shows the title, step count, each step's body and before picture as the step shows"
                                     : "the title, bodies and before pictures show in the Session panel, which is not open beside the simulator now: the person sees the notes")
            }
            lines.append("highlight without arguments answers how far they are; with wait, it answers when they go on")
        } else {
            lines = ["\(sid) highlighted \(steps[0].map(said).joined(separator: ", ")) \(life)"]
        }
        if !onStage { lines.append("\(sid) is not on the stage now, so the person does not see it until it is") }
        return lines.joined(separator: "\n")
    }

    /// What the agent is told when the person went on from a step: `step` is the one shown now, `done` the one before.
    static func stepNotice(_ done: Highlight, step: Int, of: Int, on: Highlights.On, sid: String) -> String {
        let was = "step \(step - 1) of \(of) you highlighted on \(sid)"
        switch on {
        case .button:
            let words = done.button ?? (done.gesture == nil ? "Next" : "Skip")
            return "The person pressed \(ScreenNode.quote(words)) on \(was): step \(step) shows now."
        case .gesture: return "The person did \(was): step \(step) shows now."
        case .there: return "The screen moved on past \(was): step \(step) shows now."
        }
    }

    /// Whether a notice tells of a step of a path on this simulator (not of its end).
    static func isStepNotice(_ text: String, sid: String) -> Bool {
        ["The person pressed ", "The person did step ", "The screen moved on past "].contains { text.hasPrefix($0) } && text.contains(" you highlighted on \(sid):")
    }

    /// The worktree whose agent hears of a highlight: the caller's session, else the simulator's.
    private func highlightWorktree(_ s: Simulator, _ connection: Connection) -> String? {
        connection.session?.worktree.path ?? sessionOf(s)?.worktree.path
    }

    /// What shows, marked as heard (main thread): the notices of the same steps are not told again. `worktree` is
    /// found before, off the main thread: `sessionOf` waits on it, and from it, that wait never ended.
    private func heard(_ s: Simulator, _ worktree: String?) -> String {
        guard let h = s.highlights else { return "nothing is highlighted" }
        h.heard = h.moves
        let sid = id(s)
        if let worktree {
            dropNotices(worktree) { Self.isStepNotice($0, sid: sid) || ($0.hasPrefix("The person ") && $0.contains(" you highlighted on \(sid) ")) }
        }
        return h.status
    }

    /// `highlight` with `wait`: blocks this call (never the main thread) until the step shown changes, the path
    /// ends or the person asks something from a step, so an agent that drives the app between steps need not ask
    /// over and over (#191). It waits as long as `review` may, and the agent can cancel it as it can that (#237).
    private func waitForStep(_ s: Simulator, _ args: [String: Any], _ connection: Connection) throws -> String {
        let timeout = TimeInterval(min(AgentTools.highlightWait, max(1, args["timeout_s"] as? Int ?? 120)))
        let worktree = highlightWorktree(s, connection)
        // Only the caller's own session's words: they are what this answer hands over (handOver).
        let own = connection.session?.worktree.path
        func asked() -> Bool { own.map { !WorkStore.shared.work($0).pending.isEmpty } ?? false }
        let done = DispatchSemaphore(value: 0)
        let waiter: (Highlights, Int)? = DispatchQueue.main.sync {
            guard let h = s.highlights, h.stepsOn, h.heard == h.moves, !asked() else { return nil }
            return (h, h.whenMoved { done.signal() })
        }
        var late = false
        if let (h, token) = waiter {
            defer { DispatchQueue.main.sync { h.forget(token) } }
            let end = Date().addingTimeInterval(timeout)
            while true {
                if done.wait(timeout: .now() + (Engine.agentCheck ? 0.05 : 0.3)) == .success { break }
                // A question asked from the step ends the wait: it is handed over with this answer.
                if DispatchQueue.main.sync(execute: asked) { break }
                if let call = AgentCall.current {
                    try call.check("the steps stay; where the person is reaches you with your next call or your turn's end")
                    call.report("waiting for the person to go on from the step shown")
                }
                if Date() >= end { late = true; break }
            }
        }
        let status = DispatchQueue.main.sync { heard(s, worktree) }
        return late ? status + "; the person did not go on in \(Int(timeout)) s (call again with wait to go on waiting)" : status
    }

    /// At the end of the turn of the agent of `worktree` (main thread): while a path it laid out shows and the person
    /// is not through it, the words that keep its turn going, for it to wait for them (#237). Once the agent's turn
    /// ended, a Next pressed in Greenroom reached nobody: the person had to tell the agent in its chat to go on.
    /// Held once for each step the person goes on or question they ask (Highlights.holdsTurn), so a path left alone
    /// lets the turn end after one wait. `undo` takes the hold back when its words never reached the agent.
    func holdTurn(_ worktree: String) -> (say: String, undo: () -> Void)? {
        for s in Engine.shared.simulators {
            guard let h = s.highlights, h.agent == worktree else { continue }
            let before = h.heldAt
            guard h.holdsTurn() else { continue }
            let sid = id(s)
            let say = "The person is walking the steps you highlighted on \(sid) and is not through them: \(h.status). "
                + "Call highlight with sim \(sid), wait true and timeout_s up to \(AgentTools.highlightWait) to hear when they go on or ask you something, "
                + "then bring the app to the next step's screen if it needs you; or clear the highlight if you are done with it."
            return (say, { [weak h] in h?.heldAt = before })
        }
        return nil
    }

    /// One mark as the agent wrote it. `here`: it must be on the screen now (a step of a path need not be yet).
    private func mark(_ m: [String: Any], _ s: Simulator, _ fresh: [ScreenNode], _ device: CGSize, here: Bool, worktree: String?, what: String) throws -> Highlight {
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
        var button: String?
        if let b = m["button"] as? String {
            guard !here else { throw Failure(message: "\(what): button is for a step of steps") }
            let words = b.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty, words.count <= AgentTools.highlightButton else {
                throw Failure(message: "\(what): button is a few words, 1 to \(AgentTools.highlightButton) characters")
            }
            button = words
        }
        var body = "", before: URL?
        if let b = m["body"] as? String, !b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard !here else { throw Failure(message: "\(what): body is for a step of steps: it shows in the Session panel while the step does") }
            body = b.trimmingCharacters(in: .whitespacesAndNewlines)
            guard body.count <= AgentTools.highlightBody else { throw Failure(message: "\(what): body is at most \(AgentTools.highlightBody) characters (it has \(body.count))") }
        }
        let file = (m["before"] as? String).flatMap { $0.isEmpty ? nil : $0 }, screen = (m["before_screen"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if file != nil || screen != nil {
            guard !here else { throw Failure(message: "\(what): before is for a step of steps") }
            guard file == nil || screen == nil else { throw Failure(message: "\(what): before or before_screen, not both") }
            if let file {
                before = try Self.beforeFile(file, worktree: worktree, what: what)
            } else if let screen {
                guard let worktree else { throw Failure(message: "\(what): before_screen is a screen of the session's changes, and this call has no session") }
                guard let set = lastChanges(for: worktree) else {
                    throw Failure(message: "\(what): before_screen is a screen id from changes: call changes first")
                }
                guard let capture = AgentChanges.capture(set, screen: screen, side: "base") else {
                    throw Failure(message: "\(what): \(screen) has no base capture in the last comparison (a new screen has none): changes lists the screen ids")
                }
                before = capture
            }
        }
        return Highlight(target: target, note: note, gesture: gesture, button: button, body: body, before: before)
    }

    /// The picture a step's `before` names: a PNG or JPEG inside the worktree (a path relative to it, or absolute).
    /// One outside it is refused, through a link too: the picture is shown to the person as the agent's (#238).
    static func beforeFile(_ raw: String, worktree: String?, what: String) throws -> URL {
        guard let worktree else { throw Failure(message: "\(what): before is a file of the session's worktree, and this call has no session") }
        let root = URL(fileURLWithPath: worktree, isDirectory: true)
        let expanded = (raw as NSString).expandingTildeInPath
        let file = (expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : root.appendingPathComponent(expanded)).standardizedFileURL.resolvingSymlinksInPath()
        guard file.isInside(root) else { throw Failure(message: "\(what): before \(ScreenNode.quote(raw)) is not inside the worktree \(worktree)") }
        guard ["png", "jpg", "jpeg"].contains(file.pathExtension.lowercased()) else { throw Failure(message: "\(what): before is a PNG or JPEG file") }
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { throw Failure(message: "\(what): there is no file \(ScreenNode.quote(raw)) in the worktree") }
        guard (values?.fileSize ?? 0) <= 30_000_000 else { throw Failure(message: "\(what): before is a picture of at most 30 MB") }
        guard let size = Narration.pictureSize(file) else { throw Failure(message: "\(what): \(ScreenNode.quote(raw)) could not be read as a picture") }
        guard max(size.width, size.height) <= Narration.largestSide else {
            throw Failure(message: "\(what): before is \(size.width)x\(size.height): a picture of at most \(Narration.largestSide) pixels along a side")
        }
        return file
    }
}
