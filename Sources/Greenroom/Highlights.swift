import AppKit

/// One thing an agent points out on a simulator's screen for the person at the Mac: a node, an area, or only a
/// gesture, with a note beside it. Positions are device pixels, as everywhere the agent tools speak of the screen.
struct Highlight: Equatable {
    /// What the person is shown to do there. A swipe is named by the way the finger goes, as the `swipe` tool's
    /// direction is: up shows later content.
    enum Gesture: String, CaseIterable {
        case tap, longPress = "long_press"
        case swipeUp = "swipe_up", swipeDown = "swipe_down", swipeLeft = "swipe_left", swipeRight = "swipe_right"

        /// The finger's way with y downwards, or nil for a touch that stays where it is.
        var direction: CGVector? {
            switch self {
            case .tap, .longPress: return nil
            case .swipeUp: return CGVector(dx: 0, dy: -1)
            case .swipeDown: return CGVector(dx: 0, dy: 1)
            case .swipeLeft: return CGVector(dx: -1, dy: 0)
            case .swipeRight: return CGVector(dx: 1, dy: 0)
            }
        }

        var words: String {
            switch self {
            case .tap: return "tap"
            case .longPress: return "touch and hold"
            default: return rawValue.replacingOccurrences(of: "_", with: " ")
            }
        }

        /// The gesture made, as the agent is told a step was done: `tapped`, `swiped up`.
        var done: String {
            switch self {
            case .tap: return "tapped"
            case .longPress: return "touched and held"
            default: return "swiped " + rawValue.dropFirst("swipe_".count)
            }
        }
    }

    enum Target: Equatable {
        /// A node, found again on every screen by its label; one without a label by its resource id, and one with
        /// neither only where it was. `loose` until it is first found: a step written before its screen is there
        /// names a node by a part of its text, as `tap` does, and keeps to the node that text first found.
        case node(label: String, id: String, bounds: CGRect, loose: Bool)
        case area(CGRect)
        /// Nothing on the screen: a gesture at its centre, or a note alone.
        case none
    }

    var target: Target
    var note = ""
    var gesture: Gesture?
    /// On a path, the words of the note's button the agent asked for (`"Next"`): the step then has the button
    /// whether or not it has a gesture, and either goes on (#191). Nil: the button its gesture implies.
    var button: String?
    /// On a path, what the agent has to say at this stop, in Markdown: what the screen showed before, what it shows
    /// now and why. The note on the screen is its label; this is read in the Session panel beside the simulator while
    /// the step shows (#238).
    var body = ""
    /// On a path, a picture of the screen before the change (a file of the worktree's, or a comparison's base
    /// capture), shown with the body for the person to compare with the simulator.
    var before: URL?
    /// Where it is on the screen now; nil while its node is not there (scrolled away, another screen).
    var frame: CGRect?
    /// The box a touch on it lands in (the row a label was folded into): where the person's tap counts as done.
    var touch: CGRect?

    var isNode: Bool { if case .node = target { return true }; return false }

    /// What the agent is told it pointed at: `"Save"`, `120,300 200x80`, `the screen`.
    var name: String {
        switch target {
        case .node(let label, let id, let b, _):
            if !label.isEmpty { return ScreenNode.quote(label) }
            if !id.isEmpty { return id }
            return "the node at \(Int(b.minX)),\(Int(b.minY))"
        case .area(let r): return "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))"
        case .none: return "the screen"
        }
    }
}

/// What an agent is pointing out on one simulator (main thread only): the marks of a screen, or a path of steps
/// shown one at a time and walked by the person. It follows the screen while it shows: a mark stays on its node as
/// the person scrolls, goes when the node does and comes back with it.
///
/// What following costs: a timer of 8 a second that reads one counter, only while something is highlighted, and
/// one `nodes` question to the engine for a tick in which the picture changed. A screen that keeps changing with no
/// mark moving (a spinner) is asked once a second.
final class Highlights {
    /// Posted (main thread) when what is to be drawn changed; the object is the simulator.
    static let changed = Notification.Name("GreenroomHighlightsChanged")

    enum End: Equatable {
        case finished            // the person walked the path to its end
        case dismissed           // the person closed it
        case expired, cleared, replaced
    }

    private(set) var steps: [[Highlight]] = []
    /// Steps the person walks, one shown at a time; false for the marks of one screen, all shown together.
    private(set) var isPath = false
    /// The last guided path shown on this simulator, kept so the person can replay it from the Session panel.
    private var savedPath: (steps: [[Highlight]], dims: Bool, title: String)?
    /// What the agent called the path shown ("Walkthrough: the banner fix"), shown over its steps in the Session panel.
    private(set) var title = ""
    private(set) var index = 0
    /// Counts up whenever other marks are to be drawn (shown, a step on, ended): the drawing is made anew then, and
    /// only moved otherwise.
    private(set) var generation = 0
    /// Whether the marks shown were looked for on the screen as it is now. Right after a step is done they were
    /// not yet (the app is still on its way to the next screen), and nothing is drawn until they were.
    private(set) var ready = false
    private(set) var dims = true
    /// When it goes by itself, by `clock`; nil for one that stays until it is cleared or closed.
    private(set) var until: CFTimeInterval?
    /// How the last one ended and how far the person was then, for the agent's question.
    private(set) var last: (end: End, step: Int, of: Int, path: Bool, walked: String)?
    /// How each step of the path shown went on, so far, as the agent is told (#190): by its gesture on its node, so
    /// the app had it there; by the note's button, so the app had nothing from the step; or left behind.
    private(set) var stepEnds: [On] = []
    /// For each step of the path shown, the taps the person made beside its node instead of on it.
    private(set) var misses: [Int] = []
    /// Told how it ended (the agent of the session hears of a path walked or closed).
    var onEnd: ((End, _ step: Int, _ of: Int) -> Void)?
    /// How a path went on to its next step: the note's button, the step's gesture, or the person got there another way.
    enum On: Equatable { case button, gesture, there }
    /// Told when a path goes on to a step short of its end (`step` is the one now shown, from 1), so the agent of
    /// the session can drive the app between steps without asking over and over (#191).
    var onStep: ((_ step: Int, _ of: Int, On) -> Void)?
    /// Called once, and dropped, the next time the step shown changes or it ends: `highlight` calls that wait.
    private var waiters: [(id: Int, then: () -> Void)] = []
    private var waiterCount = 0
    /// Counts up whenever the step shown changes or it ends; `heard` is the count the agent was last told of, so a
    /// `highlight` call that waits answers at once when the person moved since (they may press Next between calls).
    private(set) var moves = 0
    var heard = 0
    /// How the path last went on to a step.
    private(set) var lastOn: On?
    /// What the person did with the path shown that its agent has news of: each move on (or its end) and each question
    /// asked from a step. The agent's turn's end is held for the path once for each (#237), never twice for the same
    /// news, so a path nobody walks cannot keep an agent going.
    private(set) var news = 0
    /// `news` when the agent's turn's end was last held for the path shown; nil while it was not.
    var heldAt: Int?
    /// The person's question from the step shown, for its agent (nil: no agent hears it, and no field is offered).
    var onAsk: ((String) -> Void)?
    /// The worktree of the session whose agent laid out the path shown: its turn's end is held for it.
    var agent: String?

    var isShowing: Bool { !steps.isEmpty }
    /// The marks to draw now.
    var marks: [Highlight] { isShowing && ready ? steps[index] : [] }
    /// Whether the note of the step shown has a way on: a path's step, done by hand.
    var stepsOn: Bool { isPath && isShowing }
    var isLast: Bool { index + 1 >= steps.count }
    /// Whether a previously shown guided walkthrough can be replayed from the Session panel.
    var canReplay: Bool { !isShowing && savedPath != nil }
    var replayCount: Int { savedPath?.steps.count ?? 0 }
    /// The title of the path that can be replayed.
    var replayTitle: String { savedPath?.title ?? "" }
    /// Whether the path shown says more than its notes: a step's body or before picture, or a title.
    var isNarrated: Bool { isPath && (!title.isEmpty || steps.contains { $0.contains { !$0.body.isEmpty || $0.before != nil } }) }

    // What it reads the screen through: a simulator's, or a check's made-up one.
    var framesShown: () -> Int = { 0 }
    var askNodes: (@escaping ([ScreenNode]) -> Void) -> Void = { _ in }
    var alive: () -> Bool = { true }
    /// The time everything here goes by (a check moves it).
    var clock: () -> CFTimeInterval = { CACurrentMediaTime() }
    weak var owner: AnyObject?

    private var timer: Timer?
    private var seenFrames = -1
    private var asking = false
    private var lastAsked: CFTimeInterval = 0
    /// Not looked at before this: a tap that ends a step starts the app's change of screen, and its nodes are neither
    /// screen's for a moment.
    private var quietUntil: CFTimeInterval = 0
    /// Answers in a row that moved nothing: after a dozen the screen is asked once a second, until something moves
    /// or the person touches it.
    private var still = 0
    private var down: CGPoint?
    /// A tap of the person's on the step shown, from the finger coming down until it is judged: where it came down
    /// and went up, the box the mark was drawn round then, and once the engine has said, where the node was.
    private struct Tap { let seq: Int, step: Int, at: CGPoint, drawn: CGRect?; var seen: CGRect??; var up: CGPoint? }
    private var tap: Tap?
    private var taps = 0
    private var swiped = false

    init() {}

    deinit {
        // A timer is taken off its run loop on the thread that put it there.
        guard let t = timer else { return }
        if Thread.isMainThread { t.invalidate() } else { DispatchQueue.main.async { t.invalidate() } }
    }

    /// The highlights of a simulator: they read its screen and end with it.
    convenience init(_ sim: Simulator) {
        self.init()
        owner = sim
        framesShown = { [weak sim] in sim?.framesShown ?? 0 }
        alive = { [weak sim] in sim?.isAlive ?? false }
        askNodes = { [weak sim] answer in
            guard let sim else { return }
            sim.send("nodes") { raw in
                // The answer is read off the main thread: a screen of a few hundred nodes is a few milliseconds of
                // regular expressions, eight times a second while the person scrolls.
                Highlights.reading.async {
                    let nodes = ScreenNode.parse(raw)
                    DispatchQueue.main.async { answer(nodes) }
                }
            }
        }
    }

    private static let reading = DispatchQueue(label: "greenroom.highlights", qos: .userInitiated)

    // MARK: Showing and ending

    /// Shows these marks instead of whatever was shown. `nodes` is the screen as it is now.
    func show(_ steps: [[Highlight]], path: Bool, seconds: TimeInterval?, dims: Bool = true, title: String = "", nodes: [ScreenNode]) {
        if isShowing { end(.replaced) }
        guard !steps.isEmpty, steps.allSatisfy({ !$0.isEmpty }) else { return }
        self.steps = steps
        isPath = path
        self.title = path ? title : ""
        if path { savedPath = (steps, dims, self.title) }
        self.dims = dims
        index = 0
        generation += 1
        ready = false
        until = seconds.map { clock() + $0 }
        last = nil
        lastOn = nil
        heldAt = nil
        stepEnds = []
        misses = Array(repeating: 0, count: steps.count)
        still = 0
        swiped = false
        down = nil
        tap = nil
        quietUntil = 0
        seenFrames = framesShown()
        resolve(nodes)
        guard isShowing, timer == nil else { return }
        let t = Timer(timeInterval: 0.125, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.03
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func clear() { if isShowing { end(.cleared) } }

    /// Calls `then` once when the step shown changes or it ends (main thread). Answers what `forget` takes, for a
    /// call that stopped waiting first.
    @discardableResult func whenMoved(_ then: @escaping () -> Void) -> Int {
        waiterCount += 1
        waiters.append((waiterCount, then))
        return waiterCount
    }

    func forget(_ waiter: Int) { waiters.removeAll { $0.id == waiter } }

    private func moved() {
        moves += 1
        news += 1
        let w = waiters
        waiters = []
        w.forEach { $0.then() }
    }

    /// The person closed it.
    func dismiss() { if isShowing { end(.dismissed) } }

    /// The person asked the agent something from the step shown (#237). Answers whether it went to an agent.
    @discardableResult func ask(_ text: String) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard stepsOn, !words.isEmpty, let onAsk else { return false }
        news += 1
        onAsk(words)
        return true
    }

    /// Whether the end of its agent's turn is to be held for the path shown: one the person has not walked, with
    /// news of them since the last time it was held (or never held yet). Marks it held.
    func holdsTurn() -> Bool {
        guard stepsOn, heldAt != news else { return false }
        heldAt = news
        return true
    }

    /// The person pressed the note's button of the step shown: on to the next, whatever its gesture was.
    func next() {
        guard stepsOn else { return }
        advance(quiet: 0, .button)
    }

    /// Replays the last guided walkthrough shown on this simulator, starting from step 1.
    func replay(nodes: [ScreenNode]? = nil) {
        guard let saved = savedPath, alive() else { return }
        // The person walks it again by themselves: no agent's turn is held for it, and no agent waits for their
        // questions (#237).
        agent = nil
        onAsk = nil
        if let nodes {
            show(saved.steps, path: true, seconds: nil, dims: saved.dims, title: saved.title, nodes: nodes)
        } else {
            askNodes { [weak self] current in
                guard let self, let saved = self.savedPath, self.alive() else { return }
                self.show(saved.steps, path: true, seconds: nil, dims: saved.dims, title: saved.title, nodes: current)
            }
        }
    }

    private func end(_ how: End) {
        let step = index + 1, of = steps.count
        last = (how, how == .finished ? of : step, of, isPath, walked)
        steps = []
        index = 0
        ready = false
        until = nil
        generation += 1
        timer?.invalidate()
        timer = nil
        post()
        onEnd?(how, how == .finished ? of : step, of)
        moved()
    }

    private func advance(quiet: CFTimeInterval, _ on: On) {
        guard isShowing else { return }
        stepEnds.append(on)
        if isLast { end(.finished); return }
        index += 1
        generation += 1
        ready = false
        swiped = false
        down = nil
        tap = nil
        still = 0
        quietUntil = clock() + quiet
        lastOn = on
        post()
        onStep?(index + 1, steps.count, on)
        moved()
    }

    private func post() { NotificationCenter.default.post(name: Self.changed, object: owner) }

    // MARK: Following the screen

    func tick() {
        guard isShowing else { return }
        guard alive() else { end(.cleared); return }
        let now = clock()
        if let until, now >= until { end(.expired); return }
        guard !asking, now >= quietUntil else { return }
        let frames = framesShown()
        guard frames != seenFrames || !ready else { return }
        if still >= 12, ready, now - lastAsked < 1 { return }
        seenFrames = frames
        asking = true
        lastAsked = now
        askNodes { [weak self] nodes in
            guard let self else { return }
            self.asking = false
            // A step done while the question was out: its answer is of the screen before the tap.
            if self.clock() < self.quietUntil { self.seenFrames = -1; return }
            self.resolve(nodes)
        }
    }

    /// Finds the marks shown on the screen as it is now, and on a path, sees whether the person is already further.
    func resolve(_ nodes: [ScreenNode]) {
        guard isShowing else { return }
        if isPath {
            // At most the whole path in one look: each step on asks the same of the next.
            var hops = steps.count
            var on: On?
            while hops > 0, stepIsDone(on: nodes) {
                // A swipe the person made is the step's gesture. A step left behind otherwise (the person's way of
                // their own, or the agent's taps), or more than one at once, is only seen to be behind.
                on = on == nil && mark0IsSwipe && swiped ? .gesture : .there
                hops -= 1
                stepEnds.append(on ?? .there)
                if isLast { end(.finished); return }
                index += 1
                generation += 1
                ready = false
                swiped = false
                down = nil
                tap = nil
            }
            if let on {
                lastOn = on
                onStep?(index + 1, steps.count, on)
                moved()
            }
        }
        var moved = !ready
        for i in steps[index].indices {
            var mark = steps[index][i]
            let found = Self.place(mark, in: nodes)
            if found?.frame != mark.frame { moved = true }
            mark.frame = found?.frame
            mark.touch = found?.touch
            if let label = found?.label, case .node(_, let id, let b, true) = mark.target { mark.target = .node(label: label, id: id, bounds: b, loose: false) }
            steps[index][i] = mark
        }
        ready = true
        still = moved ? 0 : still + 1
        if moved { post() }
    }

    private var mark0IsSwipe: Bool { steps[index].first?.gesture?.direction != nil }

    /// Whether the step shown is behind the person on this screen: what the next step points at is there and this
    /// step's own node is not (they got there another way), or its swipe was made and brought the next into view.
    private func stepIsDone(on nodes: [ScreenNode]) -> Bool {
        guard let mark = steps[index].first else { return false }
        let next = isLast ? nil : steps[index + 1].first
        let nextThere = next.map { $0.isNode && Self.place($0, in: nodes) != nil } ?? false
        if mark.gesture?.direction != nil {
            // A swipe leads to what the next step shows. With nothing to find there (the last step, or one that
            // points at no node) the person's swipe is all there is to see.
            if nextThere { return true }
            return swiped && !(next?.isNode ?? false)
        }
        return mark.isNode && nextThere && Self.place(mark, in: nodes) == nil
    }

    /// What the person did on the simulator, as it is sent (`Simulator.perform`).
    func person(_ input: SimulatorInput, device: CGSize) {
        guard isShowing else { return }
        still = 0
        // A tap still waiting for the engine's answer when the next touch comes is judged where its mark was drawn.
        if case .touch("down", _) = input, var waiting = tap, waiting.up != nil {
            if waiting.seen == nil { waiting.seen = .some(waiting.drawn) }
            tap = waiting
            judge(short: min(device.width, device.height))
        }
        guard isPath, ready, let mark = steps[index].first, device.width > 0 else { return }
        func px(_ f: CGPoint) -> CGPoint { CGPoint(x: f.x * device.width, y: f.y * device.height) }
        let short = min(device.width, device.height)
        switch input {
        case .touch("down", let f):
            down = px(f)
            tap = nil
            guard mark.gesture != nil, mark.gesture?.direction == nil else { break }
            taps += 1
            let seq = taps, step = index, drawn = mark.touch ?? mark.frame
            tap = Tap(seq: seq, step: step, at: px(f), drawn: drawn)
            guard case .node = mark.target else { tap?.seen = .some(drawn); break }
            // The node is asked for where the app has it as the finger comes down, before the app acts on the tap: a
            // mark drawn where the node was a moment ago (#190) must not make a tap beside the node count, nor one
            // on the node a miss.
            askNodes { [weak self] nodes in
                guard let self, self.isShowing, self.index == step, self.tap?.seq == seq else { return }
                var box: CGRect?
                // An error, or a screen on its way, answers no nodes: the mark as drawn stands, and so it does when
                // the answer has no node for it.
                if !nodes.isEmpty {
                    self.resolve(nodes)
                    guard self.isShowing, self.index == step, self.tap?.seq == seq else { return }
                    box = self.steps[step].first.flatMap { $0.touch ?? $0.frame }
                }
                self.tap?.seen = .some(box ?? drawn)
                if self.tap?.up != nil { self.judge(short: short) }
            }
        case .touch("up", let f):
            guard let from = down else { return }
            let to = px(f), dx = to.x - from.x, dy = to.y - from.y
            down = nil
            if let way = mark.gesture?.direction {
                // A drag the gesture's way for a twelfth of the screen is the swipe; whether it is enough is seen on
                // the screen it leaves (stepIsDone).
                if dx * way.dx + dy * way.dy >= short / 12 { swiped = true; seenFrames = -1 }
            } else if tap != nil, hypot(dx, dy) < short / 12 {
                tap?.up = to
                if tap?.seen != nil { judge(short: short) }
            } else {
                tap = nil
            }
        case .wheel:
            // The scroll wheel is a swipe along its axis; which way it turns the content is the app's to say.
            if mark.gesture?.direction != nil { swiped = true; seenFrames = -1 }
        default: break
        }
    }

    /// A tap or a touch and hold of the person on the step shown, once it is known where its node was when the finger
    /// came down. Where it came down decides, as it does in the app, which hands the whole touch to what is there: on
    /// the node, the step is done (the app had the gesture there); just beside it, the person is told it missed and
    /// the step stays. One further away is something else they did.
    private func judge(short: CGFloat) {
        guard let t = tap, t.up != nil, let seen = t.seen else { return }
        tap = nil
        guard isShowing, t.step == index, let box = seen else { return }
        if box.contains(t.at) {
            advance(quiet: 0.45, .gesture)
        } else if box.insetBy(dx: -short / 12, dy: -short / 12).contains(t.at) {
            misses[index] += 1
            // Drawn anew: the note says it missed, and the outline arrives again where the node is.
            generation += 1
            post()
        }
    }

    // MARK: Finding a mark on a screen

    /// Where a mark is among these nodes: its frame, the box a tap on it lands in, and the label it was found by.
    static func place(_ mark: Highlight, in nodes: [ScreenNode]) -> (frame: CGRect, touch: CGRect, label: String)? {
        switch mark.target {
        case .none: return nil
        case .area(let r): return (r, r, "")
        case .node(let label, let id, let bounds, let loose):
            func own(_ n: ScreenNode) -> CGRect { CGRect(x: n.left, y: n.top, width: n.right - n.left, height: n.bottom - n.top) }
            var found: [ScreenNode]
            if !label.isEmpty {
                found = nodes.filter { $0.label == label }
                if found.isEmpty, loose { found = nodes.filter { $0.label.localizedCaseInsensitiveContains(label) } }
            } else if !id.isEmpty {
                found = nodes.filter { $0.resourceId == id && $0.label.isEmpty }
            } else {
                found = nodes.filter { own($0) == bounds }
            }
            found = found.filter { $0.right > $0.left && $0.bottom > $0.top }
            guard !found.isEmpty else { return nil }
            // Several of one label (the rows of a list): the one nearest to where the mark was, so it stays on its
            // own row while the list scrolls; before it was anywhere, the one that takes a tap.
            let anchor = mark.frame ?? (bounds.isEmpty ? nil : bounds)
            let pick: ScreenNode
            if let anchor {
                func far(_ n: ScreenNode) -> CGFloat { let r = own(n); return hypot(r.midX - anchor.midX, r.midY - anchor.midY) }
                pick = found.min { far($0) < far($1) }!
            } else {
                pick = found.first { $0.click || $0.field } ?? found[0]
            }
            return (own(pick), pick.frame, pick.label)
        }
    }

    // MARK: What the agent is told

    /// How each step of the path shown came to its end so far, and the taps beside the node of the one shown:
    /// `1 tapped "Save"; 2 passed with the note's button, nothing sent to the app`. Empty before the first step ends.
    var walked: String {
        var said: [String] = []
        for (i, how) in stepEnds.enumerated() where i < steps.count {
            let mark = steps[i].first
            let on = mark.map { $0.isNode || $0.frame != nil ? " " + $0.name : "" } ?? ""
            var line: String
            switch how {
            case .gesture: line = "\(i + 1) \(mark?.gesture?.done ?? "done")\(on)"
            case .button: line = mark?.gesture == nil ? "\(i + 1) seen, the note's button pressed" : "\(i + 1) passed with the note's button, nothing sent to the app"
            case .there: line = "\(i + 1) left behind as the screen moved on"
            }
            if i < misses.count, misses[i] > 0 { line += " (after \(misses[i]) tap\(misses[i] == 1 ? "" : "s") beside it)" }
            said.append(line)
        }
        if isShowing, index >= stepEnds.count, index < misses.count, misses[index] > 0 {
            said.append("\(index + 1) not yet: \(misses[index]) tap\(misses[index] == 1 ? "" : "s") beside its node")
        }
        return said.joined(separator: "; ")
    }

    /// A line for the agent's question of how far the person is.
    var status: String {
        if isShowing {
            let left = until.map { " (\(max(1, Int(($0 - clock()).rounded()))) s left)" } ?? " (until it is cleared or the person closes it)"
            if isPath {
                let mark = steps[index].first
                let what = mark.map { $0.note.isEmpty ? $0.name : ScreenNode.quote($0.note) } ?? ""
                let there = (mark?.isNode ?? false) && ready && mark?.frame == nil ? ", not on screen now" : ""
                let how = index == 0 ? "" : lastOn == .button ? " (the last by its button)" : lastOn == .there ? " (the last left behind as the screen moved on)" : ""
                return "step \(index + 1) of \(steps.count) is showing (\(what)\(there)); the person did \(index)\(how)" + (walked.isEmpty ? "" : ": " + walked) + left
            }
            let names = steps[index].map(\.name).joined(separator: ", ")
            let gone = steps[index].filter { $0.isNode && $0.frame == nil }.count
            let away = !ready || gone == 0 ? "" : steps[index].count == 1 ? " (not on screen now)" : " (\(gone) of them not on screen now)"
            return "highlighting \(names)" + away + left
        }
        guard let last else { return "nothing is highlighted" }
        switch last.end {
        case .finished: return "the person walked all \(last.of) steps (\(last.walked)): nothing is highlighted now"
        case .dismissed: return last.path ? "the person closed it at step \(last.step) of \(last.of)" + (last.walked.isEmpty ? "" : " (\(last.walked))") + ": nothing is highlighted now"
                                          : "the person closed it: nothing is highlighted now"
        case .expired: return "its time was over: nothing is highlighted now"
        case .cleared, .replaced: return "nothing is highlighted"
        }
    }
}
