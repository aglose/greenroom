import AppKit

/// Draws what an agent points out (Highlights) over a simulator's picture: the rest of the screen dimmed, an
/// outline round each mark with a light running along it, a fingertip showing the gesture, and a note beside it.
///
/// All of it is Core Animation: once the layers are made, the window server moves them, and the app does nothing
/// per frame. Only a mark that follows its node (the person scrolls) is given a new place, without animation.
/// Made by a SimulatorView when there is first something to show.
final class HighlightOverlay {
    /// Where the picture is in the view, and what it is a picture of.
    struct Place: Equatable {
        var picture: CGRect
        var device: CGSize
        var radius: CGFloat
        var bounds: CGRect
    }

    private unowned let host: NSView
    /// The layer it all is in (OffscreenCapture draws it over a screenshot).
    let root = CALayer()
    /// Clipped to the screen's own shape: the dimming and the sheen stay on the glass.
    private let screen = CALayer()
    private let dim = CAShapeLayer()
    private var pieces: [Piece] = []
    /// Whose marks are drawn, and which of them: a view is given another simulator, whose count can be the same.
    private var drawn: Drawn?
    private struct Drawn: Equatable { let model: ObjectIdentifier; let generation: Int }
    private weak var model: Highlights?
    /// Where the marks were last drawn: a note that opens its question field is placed again there.
    private var lastPlace: Place?
    /// A question the person was writing when its note went (the step moved on): it goes on in the next step's note.
    private var draft: String?

    init(host: NSView) {
        self.host = host
        screen.masksToBounds = true
        screen.cornerCurve = .continuous
        dim.fillRule = .evenOdd
        dim.fillColor = NSColor(white: 0, alpha: 0.4).cgColor
        dim.opacity = 0
        screen.addSublayer(dim)
        root.addSublayer(screen)
        host.layer?.addSublayer(root)
    }

    /// The marks' notes as they are in the view, for a check to look at.
    var noteFrames: [CGRect] { pieces.compactMap { $0.note?.frame } }
    var ringFrames: [CGRect?] { pieces.map(\.rect) }
    var noteText: [String] { pieces.compactMap { $0.note?.text } }

    // MARK: Drawing

    func update(_ model: Highlights?, _ place: Place) {
        self.model = model
        let marks = model?.marks ?? []
        let key = marks.isEmpty ? nil : model.map { Drawn(model: ObjectIdentifier($0), generation: $0.generation) }
        var arriving = false
        if key != drawn {
            leave()
            drawn = key
            if let model { build(marks, model) }
            arriving = true
        }
        // Kept while the path shows: between two steps there is nothing to draw until the next one is found.
        if let words = draft {
            if let note = pieces.first?.note, note.canAsk {
                draft = nil
                note.setAsking(true)
                note.field?.stringValue = words
            } else if model?.stepsOn != true || !pieces.isEmpty {
                draft = nil
            }
        }
        guard !pieces.isEmpty, place.device.width > 0, place.picture.width > 0 else { return }
        lastPlace = place

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = place.bounds
        screen.frame = place.picture
        screen.cornerRadius = place.radius
        dim.frame = screen.bounds
        let short = min(place.picture.width, place.picture.height)
        var holes: [(CGRect, CGFloat)] = []
        for (piece, mark) in zip(pieces, marks) {
            // Where a gesture is asked for, the outline is round what takes it (the whole row or field a label is
            // in); a mark that only points is round the node itself.
            let ring = (mark.gesture != nil ? mark.touch ?? mark.frame : mark.frame).flatMap { Self.ring($0, place) }
            piece.rect = ring?.rect
            if let ring {
                piece.shape(ring.rect, radius: ring.radius)
                holes.append((ring.rect.offsetBy(dx: -place.picture.minX, dy: -place.picture.minY), ring.radius))
            }
            if let hint = piece.gesture {
                // A tap lands in the middle of the box that takes it; a swipe with nothing to start from, in the
                // middle of the screen.
                let touch = ring?.rect
                var at = touch.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: place.picture.midX, y: place.picture.midY)
                // A fingertip that stays put sits a little off the middle, where it hides less of a label.
                // (Only as far as leaves it inside a small one.)
                if let touch, hint.gesture.direction == nil {
                    at.x += max(0, min(touch.width / 2 - 20, 40))
                    at.y += max(0, min(touch.height / 2 - 18, 10))
                }
                hint.layer.position = at
                // On a small picture the fingertip is smaller too, and a swipe is a third of the screen along its way.
                let scale = min(1, max(0.6, short / 300))
                hint.layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
                let along = hint.gesture.direction?.dx == 0 ? place.picture.height : place.picture.width
                hint.build(length: max(56, min(along * 0.3, 170)) / scale, scale: scale)
            }
        }
        let cut = CGMutablePath()
        cut.addRect(screen.bounds)
        for (r, radius) in holes { cut.addPath(CGPath.rounded(r, radius: radius)) }
        dim.path = cut
        CATransaction.commit()

        // What comes and goes fades; what follows a scroll only moves.
        CATransaction.begin()
        CATransaction.setAnimationDuration(Design.reduceMotion ? 0 : 0.18)
        dim.opacity = model?.dims == true && !holes.isEmpty ? 1 : 0
        for (piece, mark) in zip(pieces, marks) {
            let there = piece.rect != nil
            piece.layer.opacity = there ? 1 : 0
            // A gesture with nothing to find shows wherever the screen is; one on a node goes with the node.
            piece.gesture?.layer.opacity = there || !mark.isNode ? 1 : 0
        }
        CATransaction.commit()

        placeNotes(marks, place, arriving: arriving)
        if arriving { arrive(place) }
        for piece in pieces { piece.keepMoving() }
    }

    /// The outline of a mark in the view: its frame with a little air, never smaller than a fingertip, and for a
    /// mark that fills the screen, the screen's own shape.
    static func ring(_ frame: CGRect, _ place: Place) -> (rect: CGRect, radius: CGFloat)? {
        guard var r = rect(frame, place) else { return nil }
        let p = place.picture
        if r.width * r.height >= p.width * p.height * 0.85 { return (p.insetBy(dx: 2, dy: 2), max(0, place.radius - 2)) }
        r = r.insetBy(dx: -4, dy: -4)
        if r.width < 26 { r = r.insetBy(dx: (r.width - 26) / 2, dy: 0) }
        if r.height < 26 { r = r.insetBy(dx: 0, dy: (r.height - 26) / 2) }
        r = r.intersection(p.insetBy(dx: -3, dy: -3))
        guard !r.isNull, r.width >= 8, r.height >= 8 else { return nil }
        // Something small has a round outline, like the fingertip it is the size of.
        let short = min(r.width, r.height)
        return (r, short <= 32 ? short / 2 : 12)
    }

    /// Device pixels to where the picture shows them; nil for what is not on the screen at all.
    static func rect(_ frame: CGRect, _ place: Place) -> CGRect? {
        let on = frame.intersection(CGRect(origin: .zero, size: place.device))
        guard !on.isNull, place.device.width > 0, place.device.height > 0 else { return nil }
        let sx = place.picture.width / place.device.width, sy = place.picture.height / place.device.height
        return CGRect(x: place.picture.minX + on.minX * sx, y: place.picture.minY + on.minY * sy, width: on.width * sx, height: on.height * sy)
    }

    private func build(_ marks: [Highlight], _ model: Highlights) {
        for (i, mark) in marks.enumerated() {
            let piece = Piece()
            root.addSublayer(piece.layer)
            if let g = mark.gesture {
                let hint = GestureHint(g)
                root.addSublayer(hint.layer)
                piece.gesture = hint
            }
            var text = mark.note
            var way: HighlightNote.Way?
            var badge: String?
            if model.isPath {
                if text.isEmpty { text = mark.gesture.map { $0.words.prefix(1).uppercased() + $0.words.dropFirst() } ?? "Look here" }
                // A button the agent named goes on as Next does, beside the step's gesture if it has one (#191).
                way = mark.gesture != nil && mark.button == nil ? .skip : (model.isLast ? .done : .next)
                badge = "\(model.index + 1)/\(model.steps.count)"
                // A tap beside the node reached something else in the app, or nothing: the person is told (#190).
                if model.index < model.misses.count, model.misses[model.index] > 0, mark.gesture != nil {
                    // First, where a long note cannot push it out of the four lines a note has.
                    text = "That missed it: \(mark.gesture == .longPress ? "touch and hold" : "tap") the middle of the outline\n" + text
                }
            } else if i == 0, model.until == nil, marks.allSatisfy({ $0.note.isEmpty }) {
                // One that stays needs a way to be closed.
                text = "Pointed out by the agent"
            }
            if !text.isEmpty {
                let note = HighlightNote(text: text, badge: badge, way: way, title: model.isPath ? mark.button : nil, closes: i == 0,
                                         asks: model.isPath && i == 0 && model.onAsk != nil)
                note.onGo = { [weak model] in model?.next() }
                note.onClose = { [weak model] in model?.dismiss() }
                note.onAsk = { [weak model] words in model?.ask(words) ?? false }
                // Its question field opened or closed: the note is taller or shorter, and is placed again.
                note.onResize = { [weak self] in
                    guard let self, let place = self.lastPlace else { return }
                    self.placeNotes(self.model?.marks ?? [], place, arriving: false)
                }
                note.alphaValue = 0
                host.addSubview(note)
                piece.note = note
            }
            pieces.append(piece)
        }
    }

    /// What was drawn fades and is taken away.
    private func leave() {
        let old = pieces
        pieces = []
        guard !old.isEmpty else { return }
        // A note going while the person writes in it gives the keyboard back to the simulator, and what they wrote
        // to the next step's note, if it takes a question.
        if let asking = old.compactMap(\.note).first(where: \.isAsking) {
            let words = asking.field?.stringValue ?? ""
            if !words.isEmpty { draft = words }
            host.window?.makeFirstResponder(host)
        }
        let layers = old.flatMap { [$0.layer] + ($0.gesture.map { [$0.layer] } ?? []) }
        let fade: TimeInterval = Design.reduceMotion ? 0 : 0.16
        CATransaction.begin()
        CATransaction.setAnimationDuration(fade)
        CATransaction.setCompletionBlock { layers.forEach { $0.removeFromSuperlayer() } }
        layers.forEach { $0.opacity = 0 }
        dim.opacity = 0
        CATransaction.commit()
        for note in old.compactMap(\.note) {
            Design.animate(fade, { note.animator().alphaValue = 0 }, done: { note.removeFromSuperview() })
        }
    }

    private func placeNotes(_ marks: [Highlight], _ place: Place, arriving: Bool) {
        var taken: [CGRect] = []
        let widest = min(264, max(150, place.bounds.width - 12))
        for (piece, mark) in zip(pieces, marks) {
            guard let note = piece.note else { continue }
            let shown = piece.rect != nil || !mark.isNode
            // The note keeps away from the fingertip's travel as well as from the mark.
            var around = piece.rect
            if let hint = piece.gesture, shown { around = around.map { $0.union(hint.reach) } ?? hint.reach }
            let size = note.fitting(widest)
            let spot = Self.note(size: size, around: around, picture: place.picture, bounds: place.bounds, taken: taken)
            note.lay(body: spot.body, tailUp: spot.tailUp, tailX: spot.tailX)
            taken.append(spot.body)
            // A step whose node is not on screen keeps its note: it is what says where to go.
            let alpha: CGFloat = shown || model?.isPath == true ? 1 : 0
            if arriving {
                let to = note.frame
                note.frame = to.offsetBy(dx: 0, dy: spot.tailUp == false ? 5 : -5)
                Design.animate(Design.arrive, { note.animator().alphaValue = alpha; note.animator().frame = to })
            } else if note.alphaValue != alpha {
                Design.animate(Design.snap, { note.animator().alphaValue = alpha })
            }
        }
    }

    /// Where a note goes: under what it is about, else over it, inside the screen before outside it and not on
    /// another note; with no room either way, on the mark's own lower edge. A note about nothing on the screen
    /// sits over the screen's lower part. `tailUp` says which edge points at the mark, nil for none.
    static func note(size: CGSize, around: CGRect?, picture: CGRect, bounds: CGRect, taken: [CGRect]) -> (body: CGRect, tailUp: Bool?, tailX: CGFloat) {
        let w = size.width, h = size.height, gap: CGFloat = 5 + HighlightNote.tail
        let lo = max(bounds.minX + 4, picture.minX - 24), hi = max(lo, min(bounds.maxX - 4, picture.maxX + 24) - w)
        guard let around else {
            let x = min(max(picture.midX - w / 2, lo), hi)
            return (CGRect(x: x.rounded(), y: (picture.maxY - h - max(18, picture.height * 0.1)).rounded(), width: w, height: h), nil, 0)
        }
        let x = min(max(around.midX - w / 2, lo), hi).rounded()
        let below = CGRect(x: x, y: (around.maxY + gap).rounded(), width: w, height: h)
        let above = CGRect(x: x, y: (around.minY - gap - h).rounded(), width: w, height: h)
        let tailX = min(max(around.midX - x, 20), w - 20)
        let inside = picture.insetBy(dx: -200, dy: 4), outside = bounds.insetBy(dx: -200, dy: 2)
        // A mark most of the screen high has its note on it: under the device there is only the caption.
        for free in [true, false] where around.height < picture.height * 0.6 {
            for room in [inside, outside] {
                for (r, up) in [(below, true), (above, false)] where room.contains(r) && !(free && taken.contains { $0.intersects(r) }) {
                    return (r, up, tailX)
                }
            }
        }
        let y = min(around.maxY, picture.maxY) - h - max(12, picture.height * 0.08)
        return (CGRect(x: x, y: max(y, picture.minY + 4).rounded(), width: w, height: h), nil, 0)
    }

    // MARK: Arriving

    /// A new mark is seen to arrive: the outline settles onto its view from a little larger, a ring goes out from
    /// it once, and a sheen crosses the view.
    private func arrive(_ place: Place) {
        guard !Design.reduceMotion else { return }
        for piece in pieces {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.2
            piece.gesture?.layer.add(fade, forKey: "arrive")
            guard let rect = piece.rect else { continue }
            let settle = CASpringAnimation(keyPath: "transform.scale")
            settle.fromValue = 1 + min(0.3, 22 / max(rect.width, rect.height))
            settle.toValue = 1
            settle.mass = 1
            settle.stiffness = 240
            settle.damping = 17
            settle.duration = settle.settlingDuration
            piece.layer.add(settle, forKey: "settle")
            piece.layer.add(fade, forKey: "arrive")

            let local = CGRect(origin: .zero, size: rect.size)
            let ping = CAShapeLayer()
            ping.frame = local
            ping.path = CGPath.rounded(local, radius: piece.radius)
            ping.fillColor = nil
            ping.strokeColor = NSColor(white: 1, alpha: 0.85).cgColor
            ping.lineWidth = 1.5
            ping.opacity = 0
            piece.layer.addSublayer(ping)
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 1
            grow.toValue = 1 + min(0.5, 30 / max(rect.width, rect.height))
            let out = CABasicAnimation(keyPath: "opacity")
            out.fromValue = 0.9
            out.toValue = 0
            let both = CAAnimationGroup()
            both.animations = [grow, out]
            both.duration = 0.7
            both.beginTime = CACurrentMediaTime() + 0.12
            both.timingFunction = CAMediaTimingFunction(name: .easeOut)

            let window = CALayer()
            window.frame = rect.offsetBy(dx: -place.picture.minX, dy: -place.picture.minY)
            window.cornerRadius = piece.radius
            window.cornerCurve = .continuous
            window.masksToBounds = true
            let band = CAGradientLayer()
            let bandWidth = max(40, rect.width * 0.55)
            band.colors = [NSColor(white: 1, alpha: 0), NSColor(white: 1, alpha: 0.34), NSColor(white: 1, alpha: 0)].map(\.cgColor)
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
            band.frame = CGRect(x: -bandWidth, y: -rect.height, width: bandWidth, height: rect.height * 3)
            band.setAffineTransform(CGAffineTransform(rotationAngle: 0.32))
            band.opacity = 0
            window.addSublayer(band)
            screen.addSublayer(window)
            let cross = CABasicAnimation(keyPath: "position.x")
            cross.fromValue = -bandWidth
            cross.toValue = rect.width + bandWidth
            let lit = CABasicAnimation(keyPath: "opacity")
            lit.fromValue = 1
            lit.toValue = 1
            let sheen = CAAnimationGroup()
            sheen.animations = [cross, lit]
            sheen.duration = 0.75
            sheen.beginTime = CACurrentMediaTime() + 0.22
            sheen.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

            CATransaction.begin()
            CATransaction.setCompletionBlock { ping.removeFromSuperlayer(); window.removeFromSuperlayer() }
            ping.add(both, forKey: "ping")
            band.add(sheen, forKey: "sheen")
            CATransaction.commit()
        }
    }

    // MARK: One mark's outline

    /// The outline of one mark: a glow, and over it a light that runs round, drawn as a turning conic gradient
    /// seen through the outline's stroke (wide and faint, then thin and bright).
    private final class Piece {
        let layer = CALayer()
        private let glow = CAShapeLayer()
        private let halo = Comet(width: 7, opacity: 0.34)
        private let line = Comet(width: 2.2, opacity: 1)
        var gesture: GestureHint?
        var note: HighlightNote?
        /// The outline in the view; nil while the mark is not on screen.
        var rect: CGRect?
        private(set) var radius: CGFloat = 0
        private var shaped = CGSize.zero

        init() {
            glow.fillColor = nil
            glow.strokeColor = Design.agentGlow.withAlphaComponent(0.9).cgColor
            glow.lineWidth = 2
            glow.shadowColor = Design.agentGlow.cgColor
            glow.shadowOpacity = 1
            glow.shadowRadius = 9
            glow.shadowOffset = .zero
            layer.opacity = 0
            layer.addSublayer(glow)
            layer.addSublayer(halo.layer)
            layer.addSublayer(line.layer)
        }

        func shape(_ rect: CGRect, radius: CGFloat) {
            layer.frame = rect
            guard rect.size != shaped || radius != self.radius else { return }
            shaped = rect.size
            self.radius = radius
            let local = CGRect(origin: .zero, size: rect.size)
            let path = CGPath.rounded(local, radius: radius)
            glow.frame = local
            glow.path = path
            halo.shape(path, local)
            line.shape(path, local)
        }

        /// The turning and the breathing go on for as long as the mark shows. A layer's animations are dropped when
        /// its view leaves the window (the stage is rebuilt, the window minimised), so they are put back when missing.
        func keepMoving() {
            guard !Design.reduceMotion else { return }
            halo.keepTurning()
            line.keepTurning()
            if glow.animation(forKey: "breathe") == nil {
                let breathe = CABasicAnimation(keyPath: "shadowRadius")
                breathe.fromValue = 6
                breathe.toValue = 13
                breathe.duration = 1.5
                breathe.autoreverses = true
                breathe.repeatCount = .infinity
                breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                glow.add(breathe, forKey: "breathe")
            }
            gesture?.keepMoving()
        }
    }

    private final class Comet {
        let layer = CALayer()
        private let mask = CAShapeLayer()
        private let turning = CAGradientLayer()

        init(width: CGFloat, opacity: Float) {
            mask.fillColor = nil
            mask.strokeColor = NSColor.white.cgColor
            mask.lineWidth = width
            turning.type = .conic
            turning.colors = Design.comet.map(\.cgColor)
            turning.locations = Design.cometStops
            turning.startPoint = CGPoint(x: 0.5, y: 0.5)
            turning.endPoint = CGPoint(x: 0.5, y: 0)
            layer.opacity = opacity
            layer.mask = mask
            layer.addSublayer(turning)
        }

        func shape(_ path: CGPath, _ local: CGRect) {
            layer.frame = local
            mask.frame = local
            mask.path = path
            // A square that covers the outline at every angle of its turn.
            let side = hypot(local.width, local.height) + 2 * mask.lineWidth + 4
            turning.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            turning.position = CGPoint(x: local.midX, y: local.midY)
        }

        func keepTurning() {
            guard turning.animation(forKey: "turn") == nil else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = 2 * Double.pi
            turn.duration = 3.4
            turn.repeatCount = .infinity
            turning.add(turn, forKey: "turn")
        }
    }
}

// MARK: - The gesture

/// A fingertip that shows what to do: it presses and a ring goes out (tap), presses while a dial fills (touch and
/// hold), or travels and leaves a trail that follows it (swipe). Its layer's position is where the gesture is made.
final class GestureHint {
    let layer = CALayer()
    let gesture: Highlight.Gesture
    private let finger = CALayer()
    private let ripple = CAShapeLayer()
    private let dial = CAShapeLayer()
    private let trail = CAGradientLayer()
    private let trailMask = CAShapeLayer()
    private var length: CGFloat = 0
    private var scale: CGFloat = 1
    private var from = CGPoint.zero, to = CGPoint.zero

    init(_ gesture: Highlight.Gesture) {
        self.gesture = gesture
        let d: CGFloat = 28
        finger.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        finger.cornerRadius = d / 2
        // The agent's violet under a white rim: seen on a light app and on a dark one.
        finger.backgroundColor = Design.agentGlow.withAlphaComponent(0.42).cgColor
        finger.borderColor = NSColor(white: 1, alpha: 0.95).cgColor
        finger.borderWidth = 1.5
        finger.shadowColor = NSColor.black.cgColor
        finger.shadowOpacity = 0.5
        finger.shadowRadius = 6
        finger.shadowOffset = CGSize(width: 0, height: 2)
        func circle(_ r: CGFloat) -> CGPath { CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil) }
        ripple.path = circle(15)
        ripple.fillColor = nil
        ripple.strokeColor = NSColor(white: 1, alpha: 0.9).cgColor
        ripple.lineWidth = 2
        ripple.opacity = 0
        // The dial starts at twelve o'clock.
        var quarter = CGAffineTransform(rotationAngle: -.pi / 2)
        dial.path = circle(21).copy(using: &quarter)
        dial.fillColor = nil
        dial.strokeColor = Design.accent.cgColor
        dial.lineWidth = 2.5
        dial.lineCap = .round
        dial.strokeEnd = 0
        trail.colors = [Design.agentGlow.withAlphaComponent(0), Design.difference.withAlphaComponent(0.6), NSColor(white: 1, alpha: 0.9)].map(\.cgColor)
        trail.locations = [0, 0.6, 1]
        trailMask.fillColor = nil
        trailMask.strokeColor = NSColor.white.cgColor
        trailMask.lineWidth = 11
        trailMask.lineCap = .round
        trail.mask = trailMask
        layer.opacity = 0
        switch gesture {
        case .tap: layer.addSublayer(ripple)
        case .longPress: layer.addSublayer(dial)
        default: layer.addSublayer(trail)
        }
        layer.addSublayer(finger)
    }

    /// The room the gesture takes around its place, in the view: a note keeps out of it.
    var reach: CGRect {
        let at = layer.position, k = scale
        guard gesture.direction != nil else { return CGRect(x: at.x - 24 * k, y: at.y - 24 * k, width: 48 * k, height: 48 * k) }
        return CGRect(x: at.x + min(from.x, to.x) * k, y: at.y + min(from.y, to.y) * k, width: abs(to.x - from.x) * k, height: abs(to.y - from.y) * k)
            .insetBy(dx: -18 * k, dy: -18 * k)
    }

    /// Lays the gesture out for a swipe of this length in its own measure (the screen's size decides it); `scale`
    /// is what its layer is drawn at.
    func build(length: CGFloat, scale: CGFloat) {
        self.scale = scale
        guard length != self.length else { return }
        self.length = length
        for l in [finger, ripple, dial, trailMask] as [CALayer] { l.removeAllAnimations() }
        guard let way = gesture.direction else { return }
        from = CGPoint(x: -way.dx * length / 2, y: -way.dy * length / 2)
        to = CGPoint(x: way.dx * length / 2, y: way.dy * length / 2)
        let box = CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y)).insetBy(dx: -10, dy: -10)
        trail.frame = box
        trail.startPoint = CGPoint(x: (from.x - box.minX) / box.width, y: (from.y - box.minY) / box.height)
        trail.endPoint = CGPoint(x: (to.x - box.minX) / box.width, y: (to.y - box.minY) / box.height)
        trailMask.frame = trail.bounds
        let line = CGMutablePath()
        line.move(to: CGPoint(x: from.x - box.minX, y: from.y - box.minY))
        line.addLine(to: CGPoint(x: to.x - box.minX, y: to.y - box.minY))
        trailMask.path = line
        // Without motion: the finger where the swipe ends, on the whole of its trail.
        finger.position = to
    }

    func keepMoving() {
        guard !Design.reduceMotion, finger.animation(forKey: "gesture") == nil else { return }
        let ease = CAMediaTimingFunction(name: .easeInEaseOut), even = CAMediaTimingFunction(name: .linear)
        func keys(_ path: String, _ values: [Any], _ times: [NSNumber], _ timings: [CAMediaTimingFunction]? = nil) -> CAKeyframeAnimation {
            let a = CAKeyframeAnimation(keyPath: path)
            a.values = values
            a.keyTimes = times
            a.timingFunctions = timings
            return a
        }
        func loop(_ layer: CALayer, _ period: CFTimeInterval, _ animations: [CAAnimation]) {
            let g = CAAnimationGroup()
            g.animations = animations
            g.duration = period * Design.slow
            g.repeatCount = .infinity
            layer.add(g, forKey: "gesture")
        }
        switch gesture {
        case .tap:
            loop(finger, 1.6, [keys("transform.scale", [1.12, 0.84, 0.84, 1.12, 1.12], [0, 0.16, 0.3, 0.5, 1], [ease, even, ease, even])])
            loop(ripple, 1.6, [keys("transform.scale", [0.8, 0.8, 2.3, 2.3], [0, 0.2, 0.72, 1], [even, CAMediaTimingFunction(name: .easeOut), even]),
                               keys("opacity", [0, 0.9, 0, 0], [0, 0.2, 0.72, 1])])
        case .longPress:
            loop(finger, 2.4, [keys("transform.scale", [1.12, 0.84, 0.84, 1.12, 1.12], [0, 0.1, 0.68, 0.8, 1], [ease, even, ease, even])])
            loop(dial, 2.4, [keys("strokeEnd", [0, 0, 1, 1], [0, 0.1, 0.66, 1]), keys("opacity", [0, 1, 1, 0, 0], [0, 0.1, 0.66, 0.8, 1])])
        default:
            let a = NSValue(point: from), b = NSValue(point: to)
            loop(finger, 1.9, [keys("position", [a, a, b, b], [0, 0.14, 0.58, 1], [even, ease, even]),
                               keys("opacity", [0, 1, 1, 0, 0], [0, 0.12, 0.58, 0.72, 1]),
                               keys("transform.scale", [1.15, 0.86, 0.86, 1.15, 1.15], [0, 0.12, 0.58, 0.72, 1])])
            loop(trailMask, 1.9, [keys("strokeEnd", [0, 0, 1, 1], [0, 0.14, 0.58, 1], [even, ease, even]),
                                  keys("strokeStart", [0, 0, 1, 1], [0, 0.3, 0.76, 1], [even, ease, even])])
        }
    }
}

// MARK: - The note

/// The words beside a mark: on a path, which step it is and a button to go on by hand; on the first note, a
/// button that closes everything the agent pointed out. A click on it never reaches the app under it.
final class HighlightNote: NSView, NSTextFieldDelegate {
    enum Way { case next, done, skip }
    static let tail: CGFloat = 6
    /// The question field's height, and the room it takes under the note's line.
    static let fieldHeight: CGFloat = 22, fieldRoom: CGFloat = 28

    var onGo: (() -> Void)?
    var onClose: (() -> Void)?
    /// The person's question from the step, for the agent (#237). Answers whether an agent was there to hear it.
    var onAsk: ((String) -> Bool)?
    /// The note's size changed (its question field opened or closed).
    var onResize: (() -> Void)?
    private let label: NSTextField
    private let badge = NSTextField(labelWithString: "")
    private let spark = CAGradientLayer()
    private let back = CAShapeLayer()
    private var go: NSButton?
    private var close: NSButton?
    private var ask: NSButton?
    /// Where the person writes to the agent, made when they first press Ask, in a box of its own that gives the
    /// words room on every side.
    private(set) var field: NSTextField?
    private var fieldBox: NSView?
    var isAsking: Bool { fieldBox?.isHidden == false }
    var canAsk: Bool { ask != nil }
    /// What it was last measured for and laid out as: a mark that follows a scroll asks both again at every step.
    private var fitted: (widest: CGFloat, size: CGSize)?
    private var laid: (body: CGRect, tailUp: Bool?, tailX: CGFloat)?

    /// `title`: the button's words, when the agent named them; else Next, Done or Skip by `way`.
    init(text: String, badge step: String?, way: Way?, title named: String? = nil, closes: Bool, asks: Bool = false) {
        label = NSTextField(wrappingLabelWithString: text)
        super.init(frame: .zero)
        wantsLayer = true
        back.fillColor = Design.noteFill.cgColor
        back.strokeColor = NSColor(white: 1, alpha: 0.16).cgColor
        back.lineWidth = 1
        back.shadowColor = NSColor.black.cgColor
        back.shadowOpacity = 0.5
        back.shadowRadius = 10
        back.shadowOffset = CGSize(width: 0, height: 3)
        layer?.addSublayer(back)
        // The agent's own mark before the words: a dot of its light, or on a path the step's number on it.
        spark.colors = [Design.agentGlow, Design.difference].map(\.cgColor)
        spark.startPoint = CGPoint(x: 0, y: 0)
        spark.endPoint = CGPoint(x: 1, y: 1)
        layer?.addSublayer(spark)
        label.font = .systemFont(ofSize: 12.5, weight: .medium)
        label.textColor = Design.ink
        label.isSelectable = false
        label.maximumNumberOfLines = 4
        label.lineBreakMode = .byWordWrapping
        addSubview(label)
        if let step {
            badge.stringValue = step
            badge.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
            badge.textColor = .white
            badge.alignment = .center
            addSubview(badge)
        }
        if let way {
            let title = named ?? (way == .skip ? "Skip" : way == .done ? "Done" : "Next")
            let b = NSButton(title: title, target: self, action: #selector(goPressed))
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = 10
            b.layer?.backgroundColor = (way == .skip ? Design.well : Design.accent).cgColor
            b.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: way == .skip ? Design.mute : Design.onAccent])
            b.toolTip = way == .skip ? "Go on to the next step without doing this one" : way == .done ? "Close the agent's steps" : "Go on to the next step"
            addSubview(b)
            go = b
        }
        if asks {
            // A question about the step goes to the agent from here: the person need not go to its chat (#237).
            let b = NSButton(image: NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "Ask the agent")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)) ?? NSImage(), target: self, action: #selector(askPressed))
            b.isBordered = false
            b.contentTintColor = Design.mute
            b.toolTip = "Ask the agent something about this step"
            b.setAccessibilityLabel("Ask the agent something about this step")
            addSubview(b)
            ask = b
        }
        if closes {
            let b = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8.5, weight: .bold)) ?? NSImage(), target: self, action: #selector(closePressed))
            b.isBordered = false
            b.contentTintColor = Design.mute
            b.toolTip = "Close what the agent pointed out"
            b.setAccessibilityLabel("Close what the agent pointed out")
            addSubview(b)
            close = b
        }
        setAccessibilityLabel("The agent's note: \(text)")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // The note is over the app's screen: a click on it is the note's, not a touch.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}

    var text: String { label.stringValue }

    @objc private func goPressed() { onGo?() }
    @objc private func closePressed() { onClose?() }
    @objc private func askPressed() { setAsking(!isAsking) }

    /// Opens the question field under the note's line, with the keyboard in it, or closes it and gives the keyboard
    /// back to the simulator.
    func setAsking(_ on: Bool) {
        guard ask != nil, on != isAsking else { return }
        if on, field == nil {
            let f = NSTextField(string: "")
            f.placeholderString = "Ask the agent about this step"
            f.font = .systemFont(ofSize: 11.5)
            f.textColor = Design.ink
            f.isBordered = false
            f.drawsBackground = false
            f.focusRingType = .none
            f.cell?.usesSingleLineMode = true
            f.cell?.isScrollable = true
            f.delegate = self
            f.setAccessibilityLabel("Ask the agent about this step")
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = 6
            box.layer?.backgroundColor = Design.wellOn.cgColor
            box.addSubview(f)
            addSubview(box)
            field = f
            fieldBox = box
        }
        fieldBox?.isHidden = !on
        ask?.contentTintColor = on ? Design.ink : Design.mute
        fitted = nil
        laid = nil
        onResize?()
        if on { window?.makeFirstResponder(field) } else if let host = superview { window?.makeFirstResponder(host) }
    }

    /// Return sends the question, Escape closes the field.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): send(); return true
        case #selector(NSResponder.cancelOperation(_:)): setAsking(false); return true
        default: return false
        }
    }

    /// Sends what is in the field. It stays open, empty, and says it was sent.
    func send() {
        guard let f = field else { return }
        let words = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        let heard = onAsk?(words) ?? false
        f.stringValue = ""
        f.placeholderString = heard ? "Sent to the agent. Ask more, or go on" : "No agent is listening to these steps"
    }

    private var badgeWidth: CGFloat { badge.stringValue.isEmpty ? 8 : ceil(badge.intrinsicContentSize.width) + 10 }
    private var goWidth: CGFloat { go.map { ceil($0.attributedTitle.size().width) + 18 } ?? 0 }
    private var trailing: CGFloat { (go != nil ? goWidth + 7 : 0) + (ask != nil ? 16 + 5 : 0) + (close != nil ? 16 + 5 : 0) }
    /// Below the note's line: the question field, while it is open.
    private var below: CGFloat { isAsking ? Self.fieldRoom : 0 }

    /// The note's size without its tail, no wider than this.
    func fitting(_ widest: CGFloat) -> CGSize {
        if let fitted, fitted.widest == widest { return fitted.size }
        let room = max(40, widest - 20 - badgeWidth - 7 - trailing)
        let text = label.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: room, height: 400)) ?? label.intrinsicContentSize
        // With the question field open the note is as wide as it may be, for room to write in.
        let width = isAsking ? max(40, widest) : ceil(min(room, text.width)) + 20 + badgeWidth + 7 + trailing
        let size = CGSize(width: width, height: max(20, ceil(text.height)) + 14 + below)
        fitted = (widest, size)
        return size
    }

    /// Puts the note at `body` (in its superview), with its tail on the edge that points at the mark.
    func lay(body: CGRect, tailUp: Bool?, tailX: CGFloat) {
        let t = tailUp == nil ? 0 : Self.tail
        let whole = CGRect(x: body.minX, y: body.minY - (tailUp == true ? t : 0), width: body.width, height: body.height + t)
        if let laid, laid.body.size == body.size, laid.tailUp == tailUp, laid.tailX == tailX {
            // Only moved: nothing inside it changes.
            if frame != whole { frame = whole }
            self.laid = (body, tailUp, tailX)
            return
        }
        laid = (body, tailUp, tailX)
        frame = whole
        let local = CGRect(x: 0, y: tailUp == true ? t : 0, width: body.width, height: body.height)
        // One outline for the body and its tail, so no line shows where they meet.
        let path = CGMutablePath(), rad = min(11, local.height / 2)
        path.move(to: CGPoint(x: local.minX + rad, y: local.minY))
        if tailUp == true {
            path.addLine(to: CGPoint(x: tailX - 7, y: local.minY))
            path.addLine(to: CGPoint(x: tailX, y: local.minY - t))
            path.addLine(to: CGPoint(x: tailX + 7, y: local.minY))
        }
        path.addArc(tangent1End: CGPoint(x: local.maxX, y: local.minY), tangent2End: CGPoint(x: local.maxX, y: local.maxY), radius: rad)
        path.addArc(tangent1End: CGPoint(x: local.maxX, y: local.maxY), tangent2End: CGPoint(x: local.minX, y: local.maxY), radius: rad)
        if tailUp == false {
            path.addLine(to: CGPoint(x: tailX + 7, y: local.maxY))
            path.addLine(to: CGPoint(x: tailX, y: local.maxY + t))
            path.addLine(to: CGPoint(x: tailX - 7, y: local.maxY))
        }
        path.addArc(tangent1End: CGPoint(x: local.minX, y: local.maxY), tangent2End: CGPoint(x: local.minX, y: local.minY), radius: rad)
        path.addArc(tangent1End: CGPoint(x: local.minX, y: local.minY), tangent2End: CGPoint(x: local.maxX, y: local.minY), radius: rad)
        path.closeSubpath()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        back.frame = bounds
        back.path = path
        // The note's line: all of it but the question field under it.
        let line = CGRect(x: local.minX, y: local.minY, width: local.width, height: local.height - below)
        let bw = badgeWidth, bh: CGFloat = badge.stringValue.isEmpty ? 8 : 17
        let mark = CGRect(x: 10, y: line.midY - bh / 2, width: bw, height: bh)
        spark.frame = mark
        spark.cornerRadius = bh / 2
        CATransaction.commit()
        if !badge.stringValue.isEmpty {
            let h = ceil(badge.intrinsicContentSize.height)
            badge.frame = CGRect(x: mark.minX, y: mark.midY - h / 2, width: bw, height: h)
        }
        let textX = mark.maxX + 7, textW = local.width - textX - 10 - trailing
        label.frame = CGRect(x: textX, y: line.minY + 7, width: textW, height: line.height - 14)
        var x = line.maxX - 10
        if let close {
            close.frame = CGRect(x: x - 16, y: line.midY - 8, width: 16, height: 16)
            x -= 16 + 5
        }
        if let ask {
            ask.frame = CGRect(x: x - 16, y: line.midY - 8, width: 16, height: 16)
            x -= 16 + 5
        }
        if let go { go.frame = CGRect(x: x - goWidth, y: line.midY - 10, width: goWidth, height: 20) }
        if let field, let box = fieldBox, isAsking {
            box.frame = CGRect(x: 10, y: line.maxY, width: local.width - 20, height: Self.fieldHeight)
            let h = ceil(field.intrinsicContentSize.height)
            field.frame = CGRect(x: 7, y: ((Self.fieldHeight - h) / 2).rounded(), width: box.frame.width - 14, height: h)
        }
    }
}
