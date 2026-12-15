import AppKit
import SwiftUI

/// `Greenroom --highlight-check`: what an agent points out on a screen (Highlights), from made-up screens and a
/// made-up person: a mark finds its node again and follows it, a path goes on when its step is done, and following
/// asks the engine only when the picture changed. Then where the outline and the note are put. No window, no engine.
///
/// `Greenroom --background --highlight-check DIR` goes on to draw every kind of mark over a made-up phone in a window of its own
/// and saves the pictures to DIR, for a person to look at.
enum HighlightCheck {
    static func run(dir: URL?) -> Never {
        var ok = true
        func expect(_ good: Bool, _ what: String) {
            if !good { ok = false }
            print("[greenroom] highlight: \(good ? "ok  " : "FAIL") \(what)")
        }
        logic(expect)
        narration(expect)
        geometry(expect)
        print(ok ? "[greenroom] highlight: all ok" : "[greenroom] highlight: FAILED")
        guard ok, let dir else { exit(ok ? 0 : 1) }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let looks = Looks(dir: dir)
        DispatchQueue.main.async { looks.start() }
        app.run()
        exit(1)
    }

    // MARK: Made-up screens

    static let device = CGSize(width: 1080, height: 2340)

    static func node(_ label: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int, click: Bool = false, id: String = "") -> ScreenNode {
        var n = ScreenNode()
        (n.left, n.top, n.right, n.bottom) = (x, y, x + w, y + h)
        n.text = label
        n.click = click
        n.resourceId = id
        return n
    }

    /// A list of trips under a title, with a tab bar; `scrolled` pixels up.
    static func trips(scrolled: Int = 0) -> [ScreenNode] {
        var nodes = [node("Trips", 60, 150, 300, 90)]
        for (i, name) in ["Lisbon", "Oslo", "Kyoto", "Lima", "Hobart", "Tromsø", "Nairobi"].enumerated() {
            let y = 330 + i * 250 - scrolled
            if y > 240, y < 2000 { nodes.append(node(name, 60, y, 960, 200, click: true)) }
        }
        nodes.append(node("Trips", 120, 2180, 200, 100, click: true))
        nodes.append(node("Settings", 760, 2180, 200, 100, click: true))
        nodes.append(node("", 880, 1900, 140, 140, click: true, id: "app:id/add"))
        return nodes
    }

    static func settings(scrolled: Int = 0) -> [ScreenNode] {
        var nodes = [node("Settings", 60, 150, 400, 90)]
        for (i, name) in ["Account", "Notifications", "Appearance", "Units", "Privacy", "Storage", "Help", "About", "Version 2.4"].enumerated() {
            let y = 330 + i * 250 - scrolled
            if y > 240, y < 2000 { nodes.append(node(name, 60, y, 960, 200, click: true)) }
        }
        nodes.append(node("Trips", 120, 2180, 200, 100, click: true))
        nodes.append(node("Settings", 760, 2180, 200, 100, click: true))
        return nodes
    }

    /// A dialog over the middle of the screen, `dy` pixels lower: a title, a primary button and a "CANCEL" text
    /// button under it, a label folded into the box that takes its tap. The screen behind is not among its nodes.
    static func dialog(dy: Int = 0) -> [ScreenNode] {
        var label = node("CANCEL", 470, 1270 + dy, 140, 60)
        label.hitBox = (240, 1240 + dy, 840, 1360 + dy)
        label.click = true
        return [node("Discard draft?", 240, 900 + dy, 600, 80), node("Discard", 240, 1100 + dy, 600, 120, click: true), label]
    }

    /// A model that reads a screen the check changes, by a clock the check moves.
    final class World {
        let model = Highlights()
        var nodes: [ScreenNode] = HighlightCheck.trips()
        var frames = 0
        var asked = 0
        var now: CFTimeInterval = 100
        var ends: [Highlights.End] = []
        var went: [String] = []

        init() {
            model.framesShown = { [unowned self] in self.frames }
            model.clock = { [unowned self] in self.now }
            model.askNodes = { [unowned self] answer in self.asked += 1; answer(self.nodes) }
            model.onEnd = { [unowned self] end, _, _ in self.ends.append(end) }
            model.onStep = { [unowned self] step, of, on in self.went.append("\(step)/\(of) \(on)") }
        }

        /// The app drew something: the next tick looks.
        func screen(_ nodes: [ScreenNode]) { self.nodes = nodes; frames += 1 }
        func pass(_ seconds: CFTimeInterval, ticks: Int = 1) { for _ in 0..<ticks { now += seconds / Double(ticks); model.tick() } }
        func touch(_ kind: String, _ x: CGFloat, _ y: CGFloat) {
            model.person(.touch(kind, CGPoint(x: x / HighlightCheck.device.width, y: y / HighlightCheck.device.height)), device: HighlightCheck.device)
        }
        func tap(_ x: CGFloat, _ y: CGFloat) { touch("down", x, y); touch("up", x, y) }
        func drag(_ x: CGFloat, _ y: CGFloat, to x2: CGFloat, _ y2: CGFloat) { touch("down", x, y); touch("move", x2, y2); touch("up", x2, y2) }
    }

    static func named(_ label: String, loose: Bool = false, note: String = "", gesture: Highlight.Gesture? = nil, button: String? = nil) -> Highlight {
        Highlight(target: .node(label: label, id: "", bounds: .zero, loose: loose), note: note, gesture: gesture, button: button)
    }

    // MARK: The model

    private static func logic(_ expect: (Bool, String) -> Void) {
        // Finding a mark among nodes.
        let list = trips()
        let oslo = Highlights.place(named("Oslo"), in: list)
        expect(oslo?.frame == CGRect(x: 60, y: 580, width: 960, height: 200), "a node is found by its label: \(String(describing: oslo?.frame))")
        expect(Highlights.place(named("osl"), in: list) == nil, "a part of a label finds nothing once the node is known")
        expect(Highlights.place(named("osl", loose: true), in: list)?.label == "Oslo", "a part of a label finds a node not yet seen, as tap does")
        expect(Highlights.place(named("Trips"), in: list)?.frame.minY == 2180, "of two nodes of one label the one that takes a tap is taken first")
        var title = named("Trips")
        title.frame = CGRect(x: 60, y: 150, width: 300, height: 90)
        expect(Highlights.place(title, in: list)?.frame.minY == 150, "... and afterwards the one nearest to where the mark was")
        let add = Highlight(target: .node(label: "", id: "app:id/add", bounds: .zero, loose: false))
        expect(Highlights.place(add, in: list)?.frame == CGRect(x: 880, y: 1900, width: 140, height: 140), "a node without a label is found by its resource id")
        let bare = Highlight(target: .node(label: "", id: "", bounds: CGRect(x: 880, y: 1900, width: 140, height: 140), loose: false))
        expect(Highlights.place(bare, in: list) != nil && Highlights.place(bare, in: trips(scrolled: 0).dropLast()) == nil, "one with neither only where it was")
        let area = Highlight(target: .area(CGRect(x: 10, y: 20, width: 30, height: 40)))
        expect(Highlights.place(area, in: [])?.frame == CGRect(x: 10, y: 20, width: 30, height: 40), "an area is where it was given")
        expect(Highlights.place(Highlight(target: .none, gesture: .swipeUp), in: list) == nil, "a gesture alone is nowhere on the screen")

        // Marks of one screen: they follow their nodes, go with them and come back.
        var w = World()
        var posts = 0
        let seen = NotificationCenter.default.addObserver(forName: Highlights.changed, object: nil, queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(seen) }
        w.model.show([[named("Kyoto", note: "The new trip"), named("Settings")]], path: false, seconds: 8, nodes: w.nodes)
        expect(w.model.marks.count == 2 && w.model.marks[0].frame?.minY == 830, "two marks are shown where their nodes are")
        w.pass(1, ticks: 8)
        expect(w.asked == 0, "a still screen is not asked for its nodes: \(w.asked)")
        w.screen(trips(scrolled: 300))
        w.pass(0.125)
        expect(w.asked == 1 && w.model.marks[0].frame?.minY == 530, "the person scrolls and the mark is on its node again within a tick")
        w.screen(trips(scrolled: 900))
        w.pass(0.125)
        expect(w.model.marks[0].frame == nil && w.model.marks[1].frame != nil && w.model.isShowing, "a node scrolled away takes its mark with it; the other stays")
        w.screen(trips(scrolled: 300))
        w.pass(0.125)
        expect(w.model.marks[0].frame?.minY == 530, "... and brings it back")
        expect(w.model.status.hasPrefix("highlighting \"Kyoto\", \"Settings\""), "the agent is told what shows: \(w.model.status)")
        // A screen that keeps drawing with nothing of ours moving (a spinner) is asked once a second.
        let before = w.asked
        for _ in 0..<80 { w.frames += 1; w.pass(0.125) }
        w.now -= 4   // the ten seconds above are not this highlight's life
        expect(w.asked - before <= 12 + 10 && w.asked - before >= 12, "a screen that keeps drawing is asked a dozen times, then once a second: \(w.asked - before) in 10 s")
        w.pass(9)
        expect(!w.model.isShowing && w.ends == [.expired] && w.model.status.contains("its time was over"), "it goes when its seconds are over")
        let after = w.asked
        w.frames += 5
        w.pass(1, ticks: 8)
        expect(w.asked == after, "nothing is asked once nothing is highlighted")
        expect(posts > 0, "what is to be drawn is announced")

        // Replacing, clearing, closing.
        w = World()
        w.model.show([[named("Oslo")]], path: false, seconds: nil, nodes: w.nodes)
        w.model.show([[named("Lima")]], path: false, seconds: nil, nodes: w.nodes)
        expect(w.ends == [.replaced] && w.model.marks.first?.name == "\"Lima\"", "a new highlight takes the old one's place")
        w.pass(700)
        expect(w.model.isShowing, "one that is held stays")
        w.model.dismiss()
        expect(w.ends.last == .dismissed && !w.model.isShowing && w.model.status.hasPrefix("the person closed it"), "the person closes it: \(w.model.status)")
        w.model.clear()
        expect(w.ends.count == 2, "clearing nothing ends nothing")

        // A path: tap Settings, swipe up to the last row, look at it.
        w = World()
        let path = [[named("Settings", loose: true, note: "Open Settings", gesture: .tap)],
                    [Highlight(target: .none, note: "Scroll to the end", gesture: .swipeUp)],
                    [named("Version", loose: true, note: "The new version row")]]
        w.model.show(path, path: true, seconds: nil, nodes: w.nodes)
        expect(w.model.index == 0 && w.model.marks.first?.frame?.minX == 760, "a path shows its first step: \(w.model.status)")
        w.tap(300, 700)
        expect(w.model.index == 0, "a tap elsewhere does not do the step")
        w.drag(540, 1500, to: 540, 600)
        w.pass(0.125)
        expect(w.model.index == 0, "nor does a swipe when a tap was asked")
        let gen = w.model.generation
        w.tap(860, 2230)
        expect(w.model.index == 1 && w.model.marks.isEmpty && w.model.generation != gen, "a tap on it does: the next step waits for the app's new screen")
        w.screen(settings())
        w.pass(0.2)
        expect(w.model.marks.isEmpty, "... which is not looked at for a moment after the tap")
        w.pass(0.4)
        expect(w.model.marks.count == 1 && w.model.marks[0].gesture == .swipeUp, "then the second step shows: \(w.model.status)")
        w.drag(540, 600, to: 540, 1500)
        w.pass(0.125)
        expect(w.model.index == 1, "a swipe the other way is not the step")
        w.drag(540, 1500, to: 540, 900)
        w.screen(settings(scrolled: 300))
        w.pass(0.125)
        expect(w.model.index == 1, "a swipe that did not bring the next step's node into view leaves the step up")
        w.drag(540, 1500, to: 540, 600)
        w.screen(settings(scrolled: 900))
        w.pass(0.125)
        expect(w.model.index == 2 && w.model.marks.first?.frame != nil, "one that did goes on to it: \(w.model.status)")
        expect(w.model.marks.first?.name == "\"Version 2.4\"", "the step keeps to the node its text first found")
        expect(w.model.isLast && w.model.stepsOn, "the last step waits for the person")
        w.model.next()
        expect(!w.model.isShowing && w.ends == [.finished] && w.model.status.hasPrefix("the person walked all 3 steps"), "its button ends the path: \(w.model.status)")
        expect(w.model.canReplay && w.model.replayCount == 3, "a finished walkthrough can be replayed from step 1")
        w.screen(trips(scrolled: 0))
        w.model.replay(nodes: w.nodes)
        expect(w.model.stepsOn && w.model.index == 0 && w.model.steps.count == 3, "replaying restarts the walkthrough at step 1")
        w.model.dismiss()
        expect(!w.model.isShowing && w.model.canReplay, "a dismissed walkthrough can still be replayed")

        // Getting there another way, skipping by hand, and a path whose end is a swipe.
        w = World()
        w.model.show([[named("Lisbon", gesture: .tap)], [named("Privacy", loose: true)]], path: true, seconds: nil, nodes: w.nodes)
        w.screen(settings())
        w.pass(0.125)
        expect(w.model.index == 1 && w.model.marks.first?.frame != nil, "a step whose node is gone while the next one's is there is behind the person")
        w = World()
        w.model.show([[named("Lisbon", gesture: .longPress)], [Highlight(target: .none, gesture: .swipeLeft)]], path: true, seconds: nil, nodes: w.nodes)
        w.model.next()
        w.pass(0.125)
        expect(w.model.index == 1 && w.model.marks.count == 1, "the note's button goes on without the gesture")
        w.model.person(.wheel(CGPoint(x: 0.5, y: 0.5), 3), device: device)
        w.pass(0.125)
        expect(w.ends == [.finished], "a last step that is a swipe is done by the swipe (the scroll wheel is one)")
        expect(w.model.status.contains("(1 passed with the note's button, nothing sent to the app; 2 swiped left)"), "the agent is told how each step ended: \(w.model.status)")
        w = World()
        w.model.show([[named("Lisbon", gesture: .tap)], [named("Privacy", loose: true)]], path: true, seconds: nil, nodes: w.nodes)
        w.screen(settings())
        w.pass(0.125)
        w.model.next()
        expect(w.model.status.contains("1 left behind as the screen moved on; 2 seen, the note's button pressed"), "... a step left behind as the screen moved on, and one only looked at: \(w.model.status)")

        // A dialog (#190): a window smaller than the screen and away from its corner, its nodes where the screen has
        // them. A tap on the step's node is the step; one just beside it is not, and the person is told it missed.
        w = World()
        w.screen(dialog())
        w.model.show([[named("Cancel", loose: true, note: "Close the dialog", gesture: .tap)], [named("Lisbon", loose: true)]], path: true, seconds: nil, nodes: w.nodes)
        expect(w.model.marks.first?.touch == CGRect(x: 240, y: 1240, width: 600, height: 120), "a step's node in a dialog is found where the screen has it: \(String(describing: w.model.marks.first?.touch))")
        var g = w.model.generation
        w.tap(540, 1225)
        expect(w.model.index == 0 && w.model.misses == [1, 0] && w.model.generation != g, "a tap just above the node is no step done, and it is drawn anew to say so")
        expect(w.model.status.contains("the person did 0: 1 not yet: 1 tap beside its node"), "... and the agent can hear of it: \(w.model.status)")
        w.tap(540, 1000)
        expect(w.model.misses == [1, 0], "a tap well away from it is something else the person did")
        // The dialog moved after the last look and before a new frame was counted: the outline is where the node was.
        // A tap there is judged against where the app has the node when the finger comes down.
        w.nodes = dialog(dy: 140)
        let stale = w.model.marks.first?.touch
        g = w.model.generation
        w.tap(540, 1300)
        expect(w.model.index == 0 && w.model.misses == [2, 0] && w.model.marks.first?.touch?.minY == 1380 && stale?.minY == 1240,
               "a tap on an outline the node has left is a miss, and the outline goes to the node: \(String(describing: w.model.marks.first?.touch))")
        w.tap(540, 1440)
        expect(w.model.index == 1 && w.model.stepEnds == [.gesture], "a tap on the node where it is now does the step")
        w.screen(trips())
        w.pass(0.6)
        w.model.next()
        expect(w.ends == [.finished] && w.model.status.contains("1 tapped \"CANCEL\" (after 2 taps beside it); 2 seen, the note's button pressed"), "the agent is told the tap reached the node, after two beside it: \(w.model.status)")
        // A touch that comes up before the engine has said where the node is: judged when it does.
        w = World()
        var answers: [([ScreenNode]) -> Void] = []
        w.model.show([[named("Oslo", gesture: .tap)], [named("Lima")]], path: true, seconds: nil, nodes: w.nodes)
        w.model.askNodes = { answers.append($0) }
        w.tap(540, 680)
        expect(w.model.index == 0 && answers.count == 1, "a tap waits for where the node is as the finger came down")
        answers.removeFirst()(w.nodes)
        expect(w.model.index == 1, "... and is the step once it is known")
        w = World()
        answers = []
        w.model.show([[named("Oslo", gesture: .tap)], [named("Lima")]], path: true, seconds: nil, nodes: w.nodes)
        w.model.askNodes = { answers.append($0) }
        w.tap(540, 680)
        w.tap(540, 1500)
        expect(w.model.index == 1, "a tap not yet answered for when the next comes is judged where its outline was drawn")
        answers.forEach { $0(w.nodes) }
        expect(w.model.index == 1 && w.model.misses == [0, 0], "... and the late answers change nothing")
        w = World()
        w.model.show([[named("Oslo", gesture: .tap)], [named("Lima")]], path: true, seconds: nil, nodes: w.nodes)
        w.model.askNodes = { $0([]) }
        w.tap(540, 680)
        expect(w.model.index == 1, "an answer with no nodes (an error) leaves the tap to the outline as drawn")

        w = World()
        w.model.show([[Highlight(target: .none, gesture: .swipeUp)], [named("Kyoto")]], path: true, seconds: nil, nodes: w.nodes)
        expect(w.model.index == 1, "a swipe towards what is already on screen is not asked for")
        w.model.alive = { false }
        w.pass(0.125)
        expect(!w.model.isShowing, "it ends with its simulator")

        // The agent hears of each step the person goes on from, and can wait for it (#191).
        w = World()
        w.model.show(path, path: true, seconds: nil, nodes: w.nodes)
        var woke = 0
        w.model.whenMoved { woke += 1 }
        w.model.heard = w.model.moves
        w.tap(860, 2230)
        expect(w.went == ["2/3 gesture"] && woke == 1, "the step's gesture tells the agent the person went on, and wakes a call that waits: \(w.went)")
        expect(w.model.heard != w.model.moves, "... and a call that waits after it was not told answers at once")
        w.model.heard = w.model.moves
        w.model.whenMoved { woke += 1 }
        w.screen(settings())
        w.pass(0.6)
        w.drag(540, 1500, to: 540, 600)
        w.screen(settings(scrolled: 900))
        w.pass(0.125)
        expect(w.went.last == "3/3 gesture" && woke == 2, "a swipe that brought the next step into view tells it too: \(w.went)")
        expect(w.model.status.contains("the person did 2"), "how far the person is: \(w.model.status)")
        w.model.whenMoved { woke += 1 }
        w.model.next()
        expect(w.went.count == 2 && w.ends == [.finished] && woke == 3, "the last step's button ends the path, which is told as its end, not as a step")
        w = World()
        w.model.show([[named("Kyoto", note: "Look at this")], [named("Lima", note: "And this")], [named("Oslo")]], path: true, seconds: nil, nodes: w.nodes)
        w.model.next()
        w.pass(0.125)
        expect(w.went == ["2/3 button"] && w.model.status.contains("(the last by its button)"), "pressing Next tells the agent the person pressed it: \(w.model.status)")
        w = World()
        w.model.show([[named("Lisbon", gesture: .tap)], [named("Privacy", loose: true)]], path: true, seconds: nil, nodes: w.nodes)
        w.screen(settings())
        w.pass(0.125)
        expect(w.went == ["2/2 there"] && w.model.status.contains("left behind"), "a step left behind another way is told as that: \(w.model.status)")
        w = World()
        w.model.show([[Highlight(target: .none, gesture: .swipeUp)], [Highlight(target: .none, gesture: .swipeUp)], [named("Kyoto")]], path: true, seconds: nil, nodes: [])
        w.model.person(.wheel(CGPoint(x: 0.5, y: 0.5), 3), device: device)
        w.screen(w.nodes)
        w.pass(0.125)
        expect(w.went == ["3/3 there"], "a swipe that leaves two steps behind at once is not told as both done: \(w.went)")
        w = World()
        w.model.show([[named("Kyoto")], [named("Lima")]], path: true, seconds: nil, nodes: w.nodes)
        let token = w.model.whenMoved { woke += 100 }
        w.model.forget(token)
        w.model.next()
        expect(woke < 100, "a call that stopped waiting is not called later")
        let ofStep = { (t: String) in AgentTools.isStepNotice(t, sid: "s1") }
        expect(ofStep(AgentTools.stepNotice(named("A"), step: 2, of: 3, on: .there, sid: "s1")) && !ofStep(AgentTools.stepNotice(named("A"), step: 2, of: 3, on: .gesture, sid: "s10"))
               && !ofStep("The person walked the 3 steps you highlighted on s1 to the end."), "a step's notice is told from another simulator's and from the path's end")
        let pressed = AgentTools.stepNotice(named("Lisbon", gesture: .tap, button: "Next"), step: 2, of: 3, on: .button, sid: "s1")
        expect(pressed == "The person pressed \"Next\" on step 1 of 3 you highlighted on s1: step 2 shows now.", "the agent's notice says which button: \(pressed)")
        expect(AgentTools.stepNotice(named("Lisbon", gesture: .tap), step: 2, of: 3, on: .button, sid: "s1").contains("\"Skip\""), "... Skip for a step with a gesture and no button of its own")
        expect(AgentTools.waits("highlight", ["wait": true]) && !AgentTools.waits("highlight", ["wait": true, "text": "Oslo"]) && !AgentTools.waits("highlight", [:]),
               "only a highlight that waits runs beside the simulator's lane, not one that shows marks")
        expect(AgentTools.highlightReads(["wait": true, "timeout_s": 30]), "waiting is a read: allowed while agents are paused")

        // A step with a gesture and a button of its own: either goes on.
        w = World()
        w.model.show([[named("Oslo", gesture: .tap, button: "Next")], [named("Kyoto")]], path: true, seconds: nil, nodes: w.nodes)
        expect(w.model.marks.first?.button == "Next", "a step keeps the button the agent named")
        w.model.next()
        expect(w.model.index == 1 && w.went == ["2/2 button"], "its button goes on")
        let named = HighlightNote(text: "Open this trip", badge: "1/2", way: .next, title: "Next", closes: true)
        let plain = HighlightNote(text: "Open this trip", badge: "1/2", way: .skip, closes: true)
        let titles = { (n: HighlightNote) in n.subviews.compactMap { ($0 as? NSButton)?.title }.prefix(1) }
        expect(Array(titles(named)) == ["Next"] && Array(titles(plain)) == ["Skip"], "the note's button has the words the agent named: \(titles(named)) \(titles(plain))")

        // The agent's turn's end is held while the person walks its steps, once for each thing they did (#237).
        w = World()
        w.model.show([[HighlightCheck.named("Kyoto", button: "Next")], [HighlightCheck.named("Lima", button: "Next")], [HighlightCheck.named("Oslo")]], path: true, seconds: nil, nodes: w.nodes)
        expect(w.model.holdsTurn(), "a path the person has not walked holds its agent's turn's end")
        expect(!w.model.holdsTurn(), "... once: with nothing new from the person, the next turn's end is not held (a path left alone keeps no agent going)")
        w.model.next()
        expect(w.model.holdsTurn() && !w.model.holdsTurn(), "a step the person went on from holds it once again")
        expect(!w.model.ask("Why did this change?"), "a question with no agent to hear it goes nowhere")
        var asked: [String] = []
        w.model.onAsk = { asked.append($0) }
        expect(w.model.ask("  Why did this change?\n") && asked == ["Why did this change?"], "a question from the step goes to its agent: \(asked)")
        expect(!w.model.ask("   ") && asked.count == 1, "... an empty one does not")
        expect(w.model.holdsTurn(), "a question holds the turn's end once again")
        let heldBefore = w.model.heldAt
        w.model.next()
        expect(w.model.holdsTurn(), "a hold whose words never reached the agent ...")
        w.model.heldAt = heldBefore
        expect(w.model.holdsTurn(), "... is taken back, and the next turn's end is held")
        w.model.next()
        expect(!w.model.isShowing && !w.model.holdsTurn() && !w.model.ask("and now?"), "a path walked to its end holds nothing and takes no question")
        w.model.show([[HighlightCheck.named("Kyoto")], [HighlightCheck.named("Lima")]], path: true, seconds: nil, nodes: w.nodes)
        expect(w.model.holdsTurn(), "a path shown again holds anew")
        w = World()
        w.model.show([[HighlightCheck.named("Kyoto", note: "New")]], path: false, seconds: nil, nodes: w.nodes)
        expect(!w.model.holdsTurn(), "marks that are not a path hold no turn")

        // The wait is as long as review's, and the helper gives a call that long.
        expect(AgentTools.highlightWait == 1800 && AgentShim.timeout(for: ["params": ["name": "highlight", "arguments": ["wait": true, "timeout_s": 1800]]]) == 1860,
               "highlight waits up to 1800 s, and the agent's helper waits for its answer that long and a minute")
        expect(AgentTools.waits("highlight", ["wait": true, "timeout_s": 1800]), "... beside the simulator's lane")

        // The step's note: an ask button, which opens a line to write in that sends to the agent.
        let asks = HighlightNote(text: "Open this trip", badge: "1/2", way: .next, title: "Next", closes: true, asks: true)
        var sent: [String] = []
        asks.onAsk = { sent.append($0); return true }
        let short = asks.fitting(264)
        let buttons = asks.subviews.compactMap { $0 as? NSButton }.map(\.toolTip)
        expect(buttons.contains("Ask the agent something about this step") && !plain.subviews.contains { ($0 as? NSButton)?.toolTip == "Ask the agent something about this step" },
               "a step whose agent hears has an ask button, one without has none")
        asks.setAsking(true)
        let tall = asks.fitting(264)
        expect(asks.isAsking && asks.field != nil && tall.height == short.height + HighlightNote.fieldRoom, "pressing it opens a line under the note: \(short) -> \(tall)")
        asks.field?.stringValue = "Can you go back to stop 1?"
        asks.send()
        expect(sent == ["Can you go back to stop 1?"] && asks.field?.stringValue == "" && asks.field?.placeholderString?.hasPrefix("Sent") == true,
               "Return sends it, and the line says it was sent: \(sent)")
        asks.setAsking(false)
        expect(!asks.isAsking && asks.fitting(264).height == short.height, "Escape closes the line, and the note is as before")

        // Drawn over a screen: the first step's note has the button, and a question half written when the step
        // moves on goes on in the next step's note.
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 416, height: 858))
        host.wantsLayer = true
        let overlay = HighlightOverlay(host: host)
        let place = HighlightOverlay.Place(picture: CGRect(x: 8, y: 8, width: 400, height: 842), device: device, radius: 30, bounds: host.bounds)
        w = World()
        w.model.onAsk = { _ in }
        w.model.show([[HighlightCheck.named("Kyoto", button: "Next")], [HighlightCheck.named("Lima", button: "Next")]], path: true, seconds: nil, nodes: w.nodes)
        overlay.update(w.model, place)
        let first = host.subviews.compactMap { $0 as? HighlightNote }.last
        expect(first?.canAsk == true, "the first step's note of a path an agent hears has the ask button")
        first?.setAsking(true)
        first?.field?.stringValue = "Why 3 nights?"
        w.model.next()
        overlay.update(w.model, place)
        w.pass(0.125)
        overlay.update(w.model, place)
        let second = host.subviews.compactMap { $0 as? HighlightNote }.last
        expect(second !== first && second?.isAsking == true && second?.field?.stringValue == "Why 3 nights?",
               "a question half written when the step moved on goes on in the next step's note: \(second?.field?.stringValue ?? "none")")
    }

    // MARK: What a step says beside the simulator (#238)

    /// A phone-sized picture, made up, as a PNG.
    static func picture(width: Int = 1080, height: Int = 2340) -> Data? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor(srgbRed: 0.96, green: 0.96, blue: 0.94, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // An old banner across the top, in the made-up app's red.
        ctx.setFillColor(NSColor(srgbRed: 0.78, green: 0.22, blue: 0.2, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: height - 520, width: width, height: 240))
        for i in 0..<6 {
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: 60, y: height - 800 - i * 250, width: width - 120, height: 200))
        }
        guard let image = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    static let body = """
        ## What changed
        The old build showed **"Trip saved"** in red, *over* the list.
        This build shows it in the banner, and `TripBanner` keeps it for 3 s.

        - before: red, over the list
        - now: the banner
        1. Open a trip
        > A quote, of two
        > lines.

        ```
        let shown = 3
        ```
        [why](https://example.com/why) and [not this](file:///etc/hosts)
        """

    private static func narration(_ expect: (Bool, String) -> Void) {
        // The body's Markdown as blocks the panel draws one by one, its inline Markdown kept.
        let blocks = Narration.parse(body)
        let kinds = blocks.map { b -> String in
            switch b.kind {
            case .paragraph: return "p"
            case .heading: return "h"
            case .item(let m): return m
            case .quote: return ">"
            case .code: return "code"
            }
        }
        expect(kinds == ["h", "p", "•", "•", "1.", ">", "code", "p"], "a body is read as headings, paragraphs, list items, a quote and code: \(kinds)")
        expect(blocks.count > 1 && String(blocks[1].text.characters).hasPrefix("The old build showed \"Trip saved\" in red, over the list. This build"),
               "a paragraph's lines are one paragraph, its Markdown taken out of the words: \(blocks.count > 1 ? String(blocks[1].text.characters) : "")")
        let bold = blocks.count > 1 && blocks[1].text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        expect(bold, "bold stays bold")
        expect(blocks.count > 5 && String(blocks[5].text.characters) == "A quote, of two lines.", "a quote's lines are one quote")
        expect(blocks.count > 6 && String(blocks[6].text.characters) == "let shown = 3", "code is kept as it was written")
        let links = blocks.last.map { $0.text.runs.compactMap { $0.link?.absoluteString } } ?? []
        expect(links == ["https://example.com/why"], "a web link stays a link, a file: one does not: \(links)")
        expect(Narration.blocks(body) == blocks && Narration.blocks("") == [], "the same body is read once, and an empty one has nothing")
        expect(Narration.parse("> Old: red\n\n> New: green").count == 2, "two quotes with a blank line between are two")

        // A step carries its body and before picture; the path its title. The panel's card is made from them.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("greenroom-highlight-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let worktree = folder.appendingPathComponent("worktree"), outside = folder.appendingPathComponent("elsewhere")
        try? FileManager.default.createDirectory(at: worktree.appendingPathComponent("shots"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let png = picture()
        try? png?.write(to: worktree.appendingPathComponent("shots/before.png"))
        try? png?.write(to: outside.appendingPathComponent("secret.png"))
        try? Data("not a picture".utf8).write(to: worktree.appendingPathComponent("shots/fake.png"))
        try? picture(width: 9000, height: 4)?.write(to: worktree.appendingPathComponent("shots/huge.png"))
        try? FileManager.default.createSymbolicLink(at: worktree.appendingPathComponent("shots/link.png"), withDestinationURL: outside.appendingPathComponent("secret.png"))
        func refused(_ raw: String) -> String? {
            do { _ = try AgentTools.beforeFile(raw, worktree: worktree.path, what: "step 1"); return nil } catch { return (error as? AgentTools.Failure)?.message ?? "\(error)" }
        }
        let found = try? AgentTools.beforeFile("shots/before.png", worktree: worktree.path, what: "step 1")
        expect(found?.lastPathComponent == "before.png" && found.map { $0.isInside(worktree) } == true, "a before picture is a file of the worktree, by a path relative to it")
        expect(refused(worktree.appendingPathComponent("shots/before.png").path) == nil, "... or its absolute path")
        let up = refused("../elsewhere/secret.png"), linked = refused("shots/link.png"), fake = refused("shots/fake.png")
        expect(up?.contains("not inside the worktree") == true && linked?.contains("not inside the worktree") == true,
               "one outside the worktree is refused, through .. or a link")
        expect(fake?.contains("could not be read as a picture") == true && refused("shots/none.png")?.contains("no file") == true
               && refused("README.md")?.contains("PNG or JPEG") == true, "so are a file that is no picture, a missing one and another kind")
        expect((try? AgentTools.beforeFile("shots/before.png", worktree: nil, what: "step 1")) == nil, "with no session there is no worktree to take it from")
        expect(refused("shots/huge.png")?.contains("at most 8000 pixels") == true,
               "a picture of more pixels than a phone's screen is refused before it is decoded: \(refused("shots/huge.png") ?? "taken")")
        expect(!AgentTools.highlightReads(["title": "Walkthrough"]) && !AgentTools.highlightReads(["body": "Why"]),
               "a title or body with nothing to show is a call to refuse, not a question of what shows")
        let small = found.flatMap { Narration.thumbnail($0, longest: 800) }
        expect(small.map { Int($0.size.height) == 800 && Int($0.size.width) == 369 } == true,
               "the panel keeps it at 800 pixels along its longer side, not 2340: \(small.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "none")")

        var stop = named("Oslo", note: "The banner now reads Trip saved", gesture: .tap)
        stop.body = body
        stop.before = found
        let h = Highlights()
        h.show([[named("Lisbon", note: "Open a trip")], [stop], [named("Kyoto")]], path: true, seconds: nil, title: "Walkthrough: the banner fix", nodes: trips())
        expect(h.isNarrated && h.title == "Walkthrough: the banner fix", "a path with a title and a step's body says more than its notes")
        var card = ReviewController.walkthroughSummary(for: h)
        expect(card?.title == "Walkthrough: the banner fix" && card?.status == "Step 1 of 3" && card?.body == [] && card?.before == nil,
               "the panel's card has the path's title and its step count; the first step has no body")
        h.next()
        card = ReviewController.walkthroughSummary(for: h)
        expect(card?.status == "Step 2 of 3" && card?.note == "The banner now reads Trip saved" && card?.body == blocks && card?.before == found,
               "on the second step the card has its note, its body as blocks, and its before picture")
        h.next()
        card = ReviewController.walkthroughSummary(for: h)
        expect(card?.status == "Step 3 of 3" && card?.body == [] && card?.before == nil, "a step with neither has none: the last one's picture goes")
        h.dismiss()
        card = ReviewController.walkthroughSummary(for: h)
        expect(card?.canReplay == true && card?.title == "Walkthrough: the banner fix", "a closed path keeps its title for its replay")
        h.replay(nodes: trips())
        expect(h.title == "Walkthrough: the banner fix" && h.isNarrated, "... and has it again when replayed")
        h.show([[named("Oslo")]], path: false, seconds: 8, nodes: trips())
        expect(h.title.isEmpty && !h.isNarrated, "marks of one screen have no title")
        let schema = AgentTools.highlightTool.schema["properties"] as? [String: Any]
        let stepProps = ((schema?["steps"] as? [String: Any])?["items"] as? [String: Any])?["properties"] as? [String: Any]
        expect(schema?["title"] != nil && ["body", "before", "before_screen", "button"].allSatisfy { stepProps?[$0] != nil } && schema?["body"] == nil,
               "the tool offers body and before on steps and title on the call, and not body on a single mark")
    }

    // MARK: Where things are drawn

    private static func geometry(_ expect: (Bool, String) -> Void) {
        // A phone's picture at a third of its pixels, in a view with the stage's margins.
        let picture = CGRect(x: 28, y: 24, width: 360, height: 780)
        let place = HighlightOverlay.Place(picture: picture, device: device, radius: 30, bounds: CGRect(x: 0, y: 0, width: 416, height: 858))
        func near(_ a: CGRect?, _ b: CGRect) -> Bool {
            guard let a else { return false }
            return abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01 && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01
        }
        let row = HighlightOverlay.ring(CGRect(x: 60, y: 580, width: 960, height: 200), place)
        expect(near(row?.rect, CGRect(x: 44, y: 24 + 580 / 3.0 - 4, width: 328, height: 200 / 3.0 + 8)), "an outline is its node with a little air: \(String(describing: row?.rect))")
        let dot = HighlightOverlay.ring(CGRect(x: 500, y: 500, width: 2, height: 2), place)
        expect(near(dot?.rect, CGRect(x: 28 + 501 / 3.0 - 13, y: 24 + 501 / 3.0 - 13, width: 26, height: 26)) && abs((dot?.radius ?? 0) - 13) < 0.01, "a point's outline is a fingertip's circle")
        let all = HighlightOverlay.ring(CGRect(x: 0, y: 60, width: 1080, height: 2280), place)
        expect(all?.rect == picture.insetBy(dx: 2, dy: 2) && all?.radius == 28, "a mark that fills the screen has the screen's shape")
        expect(HighlightOverlay.ring(CGRect(x: 0, y: 2400, width: 1080, height: 200), place) == nil, "what is below the screen has no outline")
        let edge = HighlightOverlay.ring(CGRect(x: 0, y: 2200, width: 1080, height: 300), place)
        expect(edge.map { $0.rect.maxY <= picture.maxY + 3 } == true, "one that runs off the screen is cut at its edge")

        let size = CGSize(width: 200, height: 34)
        let under = HighlightOverlay.note(size: size, around: row!.rect, picture: picture, bounds: place.bounds, taken: [])
        expect(under.tailUp == true && under.body.minY > row!.rect.maxY && under.body.midX == row!.rect.midX, "a note goes under its mark, pointing up at it")
        let low = CGRect(x: 60, y: 730, width: 300, height: 60)
        let over = HighlightOverlay.note(size: size, around: low, picture: picture, bounds: place.bounds, taken: [])
        expect(over.tailUp == false && over.body.maxY < low.minY, "over it where the screen ends under it")
        let second = HighlightOverlay.note(size: size, around: row!.rect, picture: picture, bounds: place.bounds, taken: [under.body])
        expect(!second.body.intersects(under.body), "not on another note")
        let corner = HighlightOverlay.note(size: size, around: CGRect(x: 350, y: 400, width: 30, height: 30), picture: picture, bounds: place.bounds, taken: [])
        expect(corner.body.maxX <= place.bounds.maxX - 4 && corner.tailX > 100 && corner.tailX <= size.width - 20, "a note at the screen's edge stays in the view, its tail still on the mark")
        let alone = HighlightOverlay.note(size: size, around: nil, picture: picture, bounds: place.bounds, taken: [])
        expect(alone.tailUp == nil && alone.body.midX == picture.midX && alone.body.maxY < picture.maxY, "a note about nothing on the screen sits over its lower part")
        let whole = HighlightOverlay.note(size: size, around: all!.rect, picture: picture, bounds: place.bounds, taken: [])
        expect(picture.contains(whole.body) && whole.tailUp == nil, "a note on a mark that fills the screen is inside it")
    }

    // MARK: Pictures

    /// Every kind of mark over a made-up phone, a window capture of each.
    private final class Looks: NSObject {
        let dir: URL
        let window: NSWindow
        let stage = Stage(frame: NSRect(x: 0, y: 0, width: 900, height: 900))
        let world = World()
        /// The Session panel beside the phone, for the walkthrough's scenes (#238).
        let panel = SessionPanelModel()
        private var panelView: NSView?

        init(dir: URL) {
            self.dir = dir
            window = NSWindow(contentRect: stage.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Highlight check"
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = Design.stage
            super.init()
            let content = NSView(frame: stage.frame)
            content.wantsLayer = true
            content.addSubview(stage)
            window.contentView = content
            window.center()
            window.makeKeyAndOrderFront(nil)
            if !CommandLine.arguments.contains("--background") { NSApp.activate() }   // behind the app the person types in
            stage.model = world.model
            NotificationCenter.default.addObserver(forName: Highlights.changed, object: nil, queue: .main) { [weak self] _ in self?.stage.sync() }
        }

        func note(_ what: String) { print("[greenroom] highlight: \(what)"); fflush(stdout) }
        func after(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }

        func capture(_ name: String) {
            // The window server sometimes gives the preceding page for a background window. For the
            // static panel scenes read the view directly, as on a locked screen.
            let staticPanel = panelView != nil && !name.contains("walkthrough")
            if staticPanel { panelView?.layoutSubtreeIfNeeded() }
            let file = dir.appendingPathComponent(name + ".png")
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
            if !locked, !staticPanel, let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
               let image = unsafeBitCast(sym, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 9)?.takeRetainedValue() {
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
                note("saved \(file.lastPathComponent)")
            } else if let root = stage.layer {
                // With the screen locked the window cannot be read: Core Animation's own drawing of the layers then,
                // which leaves out what only the window server does (the light on the outline, shadows, animations).
                let scale = window.backingScaleFactor, size = stage.bounds.size, whole = window.contentView?.bounds.size ?? size
                guard let ctx = CGContext(data: nil, width: Int(whole.width * scale), height: Int(whole.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                ctx.setFillColor(Design.stage.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: whole.width * scale, height: whole.height * scale))
                ctx.saveGState()
                ctx.scaleBy(x: scale, y: scale)
                // The stage is a flipped view: its layers are drawn from the top. It fills the window's height.
                ctx.translateBy(x: 0, y: size.height)
                ctx.scaleBy(x: 1, y: -1)
                root.render(in: ctx)
                ctx.restoreGState()
                // The Session panel beside it is SwiftUI's: drawn as a view, where it is (the content view is not flipped).
                if let panel = panelView, let rep = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) {
                    panel.cacheDisplay(in: panel.bounds, to: rep)
                    if let cg = rep.cgImage {
                        ctx.draw(cg, in: CGRect(x: panel.frame.minX * scale, y: panel.frame.minY * scale, width: panel.frame.width * scale, height: panel.frame.height * scale))
                    }
                }
                if let image = ctx.makeImage() { try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file) }
                note("saved \(file.lastPathComponent) (the layers as drawn here)")
            }
        }

        /// A narrated path's second step, with the Session panel beside the phone reading its title, step count, body
        /// and before picture: in a made-up session's panel, or alone for a simulator with no session.
        func walkthrough(session: Bool, ready: Bool = false) {
            if panelView == nil {
                window.setContentSize(NSSize(width: 1270, height: 900))
                let host = NSHostingView(rootView: SessionPanelView(model: panel))
                host.sizingOptions = []
                host.frame = NSRect(x: 904, y: 8, width: 358, height: 884)
                window.contentView?.addSubview(host)
                panelView = host
            }
            let file = dir.appendingPathComponent("made-up-before.png")
            try? HighlightCheck.picture()?.write(to: file)
            var stop = HighlightCheck.named("Kyoto", note: "The new trip is in the list now", gesture: .tap)
            stop.body = """
                The old build showed a red **Couldn't save** banner here and left the list as it was: the trip was saved, but \
                the list was read before the save finished.

                This build reads the list *after* the save, so:
                - the new trip is in the list at once
                - the banner is gone

                The change is in `TripStore.save`.
                """
            stop.before = file
            stage.app = "Trips"; stage.scrolled = 0; stage.long = 780
            world.model.show([[HighlightCheck.named("Lisbon", note: "Add a trip", gesture: .tap)], [stop], [HighlightCheck.named("Settings")]],
                             path: true, seconds: nil, title: "Walkthrough: a saved trip shows in the list", nodes: HighlightCheck.trips())
            if ready { world.model.clear() } else { world.model.next() }
            world.screen(HighlightCheck.trips())
            let card = ReviewController.walkthroughSummary(for: world.model)
            if session {
                var st = SessionPanelState(worktree: "/check/example", title: "fix/trip-list-after-save", repository: "example", group: .ready,
                                           line: "", verdict: .asked, headline: "Ready for your review", summary: "", answerNote: "", canAnswer: true)
                st.sessionName = "Show a new trip after saving"
                st.harness = "Claude Code"
                st.host = "T3 Code"
                st.walkthrough = card
                st.line = "3 of 3 checks passed"
                st.passedChecks = 3
                if ready {
                    st.sha = "c52db7e"
                    st.headline = "Ready for review"
                    st.summary = "All three checks passed on this build. Try the walkthrough at your own pace."
                    st.hasSimulator = true
                    st.specTitle = "Saved trips"
                    let criteria = ["Save a new trip", "Show it in the list", "Keep the dates after reopening"]
                    st.criteria = criteria.enumerated().map { i, text in
                        SessionPanelState.Criterion(id: i, text: text, state: .passed, detail: "Passed just now")
                    }
                    let details = ["3 criteria", "2 commits", "Debug APK", "", "3 of 3", "waiting for you"]
                    let loop = zip(LoopStep.names, details).map { LoopStep(name: $0, state: $0 == "Review" ? .going : .done, detail: $1) }
                    st.progress = SessionPanelState.steps(loop, head: HeadStatus(phase: .built), apk: "Debug APK")
                }
                panel.loose = nil
                panel.state = st
            } else {
                panel.state = nil
                panel.loose = card.map { var w = $0; w.place = "on Pixel 8"; return w }
            }
            panel.before = Narration.thumbnail(file, longest: 800).map { (file, $0) }
        }

        func start() {
            let trips = HighlightCheck.trips()
            typealias Scene = (name: String, show: () -> Void, at: [Double])
            let w = world
            let scenes: [Scene] = [
                ("1-tap", { w.model.show([[HighlightCheck.named("Oslo", note: "Open this trip", gesture: .tap)]], path: false, seconds: nil, nodes: trips) }, [0.25, 1.2]),
                ("2-marks", { w.model.show([[HighlightCheck.named("Kyoto", note: "New: the trip you added"),
                                             Highlight(target: .node(label: "", id: "app:id/add", bounds: .zero, loose: false), note: "Adds another", gesture: .longPress),
                                             HighlightCheck.named("Trips")]], path: false, seconds: nil, nodes: trips) }, [1.4]),
                ("3-path-tap", { w.model.show([[HighlightCheck.named("Settings", loose: true, note: "Open Settings", gesture: .tap)],
                                               [Highlight(target: .none, note: "Scroll to the end of the list", gesture: .swipeUp)],
                                               [HighlightCheck.named("Version", loose: true, note: "The version row now says 2.4")]],
                                              path: true, seconds: nil, nodes: trips) }, [1.2]),
                ("4-path-swipe", { [unowned self] in w.tap(860, 2230); self.stage.app = "Settings"; w.screen(HighlightCheck.settings()) }, [1.1, 1.45]),
                ("5-path-look", { [unowned self] in w.drag(540, 1500, to: 540, 600); self.stage.scrolled = 900; w.screen(HighlightCheck.settings(scrolled: 900)) }, [1.3]),
                ("6-screen", { [unowned self] in
                    self.stage.app = "Trips"; self.stage.scrolled = 0
                    w.model.show([[Highlight(target: .area(CGRect(x: 0, y: 0, width: 1080, height: 2340)), note: "The whole screen is new in this build")]],
                                 path: false, seconds: nil, nodes: trips) }, [0.5, 1.3]),
                ("7-swipe-left", { w.model.show([[HighlightCheck.named("Lima", note: "Swipe the row away to delete it", gesture: .swipeLeft)]],
                                                path: false, seconds: nil, dims: false, nodes: trips) }, [0.55, 0.9]),
                ("8-small", { [unowned self] in
                    self.stage.long = 300
                    w.model.show([[HighlightCheck.named("Oslo", note: "Open this trip", gesture: .tap), HighlightCheck.named("Settings", note: "Then here")]],
                                 path: false, seconds: nil, nodes: trips) }, [1.3]),
                ("9-button", { [unowned self] in
                    self.stage.long = 780
                    w.model.show([[HighlightCheck.named("Oslo", note: "Open this trip", gesture: .tap, button: "Next")], [HighlightCheck.named("Kyoto")]],
                                 path: true, seconds: nil, nodes: trips) }, [1.3]),
                // A step whose agent hears: the ask button, then the line it opens with a question being written (#237).
                ("10-ask", { [unowned self] in
                    w.model.onAsk = { _ in }
                    w.model.show([[HighlightCheck.named("Kyoto", note: "The trip you added now shows its dates", button: "Next")], [HighlightCheck.named("Oslo")]],
                                 path: true, seconds: nil, nodes: trips)
                    self.after(0.9) {
                        guard let note = self.stage.notes.first else { return }
                        note.setAsking(true)
                        note.field?.stringValue = "Why does it say 3 nights?"
                    } }, [0.6, 1.4]),
                ("11-ready", { [unowned self] in self.walkthrough(session: true, ready: true) }, [1.2]),
                ("11-task", { [unowned self] in self.panel.show(.task) }, [1.2]),
                ("11-opinion", { [unowned self] in self.panel.show(.opinion) }, [1.2]),
                ("11-swap", { [unowned self] in self.panel.destination = "Codex" }, [1.2]),
                ("11-pending", { [unowned self] in self.panel.show(.task); self.panel.state?.pendingFeedback = true }, [1.2]),
                ("11-details", { [unowned self] in
                    self.panel.state?.pendingFeedback = false
                    self.panel.show(.details) }, [1.2]),
                ("11-feedback", { [unowned self] in
                    guard var feedback = self.panel.state else { return }
                    feedback.failedChecks = 1
                    feedback.passedChecks = 2
                    feedback.line = "2 of 3 passed · 1 failed"
                    feedback.walkthrough = nil
                    feedback.criteria[2].state = .failed
                    feedback.criteria[2].detail = "The dates disappeared after reopening."
                    feedback.headline = "Review requested"
                    feedback.summary = "New trips now appear in the list."
                    self.panel.present(feedback)
                    self.panel.show(.review)
                    self.panel.draft = "Please keep the dates visible after reopening the app."
                    self.panel.pin = Work.Comment.Pin(label: "Kyoto", frame: [0, 0, 100, 50], screen: "Trips")
                }, [1.2]),
                ("11-walkthrough-panel", { [unowned self] in self.panel.pin = nil; self.panel.draft = ""; self.walkthrough(session: true) }, [1.6]),
                ("12-walkthrough-no-session", { [unowned self] in self.walkthrough(session: false) }, [1.2]),
            ]
            var t = 0.4
            for scene in scenes {
                after(t) { scene.show() }
                for (i, at) in scene.at.enumerated() { after(t + at) { [unowned self] in self.capture(scene.at.count > 1 ? "\(scene.name)-\(i + 1)" : scene.name) } }
                t += (scene.at.max() ?? 1) + 0.35
            }
            after(t) { [unowned self] in
                self.note("looks: \(scenes.count) scenes drawn, pictures in \(self.dir.path)")
                exit(0)
            }
            // The model's own timer is the app's; here the check's clock is the real one.
            world.model.clock = { CACurrentMediaTime() }
        }
    }

    /// A phone drawn by hand with the overlay on it: what SimulatorView does, without a simulator.
    private final class Stage: NSView {
        var model: Highlights?
        var app = "Trips" { didSet { needsDisplay = true } }
        var scrolled = 0 { didSet { needsDisplay = true } }
        var long: CGFloat = 780 { didSet { needsLayout = true; needsDisplay = true } }
        private var overlay: HighlightOverlay?
        /// The notes drawn now, for a scene that opens one's question line.
        var notes: [HighlightNote] { subviews.compactMap { $0 as? HighlightNote } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { fatalError("not used") }
        override var isFlipped: Bool { true }

        var picture: CGRect {
            let w = long * HighlightCheck.device.width / HighlightCheck.device.height
            return CGRect(x: (bounds.midX - w / 2).rounded(), y: (bounds.midY - long / 2).rounded(), width: w.rounded(), height: long)
        }

        override func layout() { super.layout(); sync() }

        func sync() {
            guard overlay != nil || model?.isShowing == true else { return }
            let o = overlay ?? HighlightOverlay(host: self)
            overlay = o
            o.update(model, HighlightOverlay.Place(picture: picture, device: HighlightCheck.device, radius: picture.width * 0.085, bounds: bounds))
        }

        override func draw(_ dirtyRect: NSRect) {
            let p = picture, k = p.width / HighlightCheck.device.width
            NSColor(white: 0.02, alpha: 1).setFill()
            NSBezierPath(roundedRect: p.insetBy(dx: -8, dy: -8), xRadius: p.width * 0.085 + 8, yRadius: p.width * 0.085 + 8).fill()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: p, xRadius: p.width * 0.085, yRadius: p.width * 0.085).addClip()
            NSColor(srgbRed: 0.96, green: 0.96, blue: 0.94, alpha: 1).setFill()
            p.fill()
            let nodes = app == "Trips" ? HighlightCheck.trips(scrolled: scrolled) : HighlightCheck.settings(scrolled: scrolled)
            for n in nodes {
                let r = CGRect(x: p.minX + CGFloat(n.left) * k, y: p.minY + CGFloat(n.top) * k, width: CGFloat(n.right - n.left) * k, height: CGFloat(n.bottom - n.top) * k)
                if n.label.isEmpty {
                    NSColor(srgbRed: 0.1, green: 0.45, blue: 0.35, alpha: 1).setFill()
                    NSBezierPath(ovalIn: r).fill()
                    continue
                }
                let row = n.click && n.top < 2100, heading = n.top < 300
                if row {
                    NSColor.white.setFill()
                    NSBezierPath(roundedRect: r, xRadius: 14 * k * 3, yRadius: 14 * k * 3).fill()
                }
                let font = NSFont.systemFont(ofSize: (heading ? 78 : 44) * k, weight: heading ? .bold : .medium)
                let text = NSAttributedString(string: n.label, attributes: [.font: font, .foregroundColor: NSColor(white: 0.12, alpha: 1)])
                text.draw(at: CGPoint(x: r.minX + (row ? 40 * k : 0), y: r.midY - text.size().height / 2))
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}
