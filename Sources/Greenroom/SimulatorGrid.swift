import AppKit

/// The stage's simulators. Left alone they are tiled so each picture is as large as the space allows. Side by side a
/// person can also arrange them: drag a device by its body or caption to move it (it snaps to the stage's edges and
/// to the other devices), drag the grip at its bottom right to resize it (it keeps its shape, never gets smaller than
/// `SimulatorView.minimumLongSide` nor larger than the stage), and close it with the button at its top left. Once one
/// is moved or resized, every device stays where it is until Tidy Up tiles them again. The arrangement can also be
/// made smaller or larger as one (a pinch, ⌘-scroll, Zoom to Fit): the devices keep their places among each other,
/// and when the stage itself gets smaller (the window, a pane opening) they shrink together rather than pile up.
/// While any two devices are over each other a Spread button stands at the stage's top: it moves them apart by the
/// least that does it and makes the arrangement as large as the stage holds.
final class SimulatorGrid: NSView {
    private(set) var views: [SimulatorView] = []
    private let placeholder = SimulatorView(frame: .zero)
    /// How much memory the simulators take, in the top left corner, once that is a lot.
    let memoryLabel = MemoryLabel()
    /// Closes a simulator (its close button or menu).
    var onClose: ((Simulator) -> Void)?
    /// Shown only while devices put by hand are over each other: moves them apart (`spread`).
    let spreadButton = GlassButton(symbol: "arrow.left.and.right", title: "Spread", label: "Move the simulators apart so none is over another, as large as the stage holds",
                                   style: .accent, target: nil, action: nil)
    /// Whether any two devices are over each other now (their bodies and captions, not the empty padding around them).
    private(set) var hasOverlap = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(placeholder)
        addSubview(memoryLabel)
        spreadButton.onPress = { [weak self] in self?.spread() }
        spreadButton.isHidden = true
        spreadButton.alphaValue = 0
        addSubview(spreadButton)
        NSLayoutConstraint.activate([
            spreadButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            spreadButton.topAnchor.constraint(equalTo: topAnchor, constant: 10),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    /// The next layout moves the devices to their places rather than jumping (set when devices come or go).
    private var animateNext = false
    private var lastSideBySide = false
    private var arriving: [SimulatorView] = []

    /// Where a person put a device: its top left and its picture's long side, in this view's points. Kept to the
    /// stage when laid out rather than when stored, so a device a smaller window pushed in goes back when it grows.
    private struct Placement { var origin: CGPoint; var longSide: CGFloat }
    private var placements: [ObjectIdentifier: Placement] = [:]
    /// Devices brought forward by arranging them, frontmost last.
    private var stacking: [ObjectIdentifier] = []
    private var arrangeable = false
    private var gesture: (view: SimulatorView, start: CGPoint, from: Placement, resizing: Bool)?
    /// Whether the devices were put where they are by hand (Tidy Up undoes it).
    var isArranged: Bool { !placements.isEmpty }
    /// Whether Tidy Up would change anything on screen now.
    var canTidy: Bool { isArranged && arrangeable && !ignoreSavedArrangement }
    /// Set while Matrix Wall owns the stage so stale per-device placements never scramble the grid.
    var ignoreSavedArrangement = false {
        didSet {
            if ignoreSavedArrangement && isArranged {
                placements = [:]
                stacking = []
                gesture = nil
                needsLayout = true
            }
        }
    }

    func view(for sim: Simulator) -> SimulatorView? { views.first { $0.simulator === sim } }

    /// A device several apps share shows one of them at a time (SharedDevice): the view that showed `old` shows `new`,
    /// where it stands and at its size, as the device's screen changes and not the device.
    func hand(_ old: Simulator, to new: Simulator) {
        guard view(for: new) == nil, let v = view(for: old) else { return }
        let from = ObjectIdentifier(old), to = ObjectIdentifier(new)
        if let place = placements.removeValue(forKey: from) { placements[to] = place }
        if let i = stacking.firstIndex(of: from) { stacking[i] = to }
        v.show(new)
    }

    /// Shows these simulators, keeping the views of those already shown (so their pictures do not blink).
    func show(_ sims: [Simulator], chosen: Simulator?, sideBySide: Bool, hint: String, configure: (SimulatorView) -> Void) {
        var next: [SimulatorView] = []
        for sim in sims {
            if let v = view(for: sim) {
                next.append(v)
            } else {
                let v = SimulatorView(frame: .zero)
                configure(v)
                addSubview(v, positioned: .below, relativeTo: memoryLabel)
                v.show(sim)
                next.append(v)
            }
        }
        for v in views where !next.contains(where: { $0 === v }) {
            // A device leaving fades and sinks a little; the others close the gap as it goes.
            v.show(nil)
            v.arrangeable = false
            if Design.reduceMotion || window == nil { v.removeFromSuperview(); continue }
            Design.animate(Design.arrive, {
                v.animator().alphaValue = 0
                v.animator().setFrameOrigin(NSPoint(x: v.frame.minX, y: v.frame.minY + 18))
            }, done: { v.removeFromSuperview(); v.alphaValue = 1 })
        }
        let arriving = next.filter { v in !views.contains { $0 === v } }
        let leaving = views.filter { v in !next.contains { $0 === v } }
        views = next
        if !arriving.isEmpty || !leaving.isEmpty || lastSideBySide != sideBySide { animateNext = true }
        lastSideBySide = sideBySide
        self.arriving = arriving
        // Forget the places of simulators that are gone.
        let known = Set(Engine.shared.simulators.map(ObjectIdentifier.init))
        placements = placements.filter { known.contains($0.key) }
        stacking.removeAll { !known.contains($0) }
        arrangeable = sideBySide && views.count > 1
        restoreSaved()
        if let g = gesture, !arrangeable || !views.contains(where: { $0 === g.view }) { gesture = nil }
        for v in views {
            v.showsCaption = sideBySide && views.count > 1
            v.isChosen = v.simulator === chosen
            v.arranger = self
            v.arrangeable = arrangeable
        }
        placeholder.isHidden = !views.isEmpty
        if views.isEmpty { placeholder.show(nil, placeholder: hint) }
        applyStacking()
        needsLayout = true
    }

    /// Tiles the devices again, forgetting where they were put.
    func tidy() {
        guard isArranged else { return }
        placements = [:]
        stacking = []
        gesture = nil
        save()
        animateNext = true
        applyStacking()
        needsLayout = true
    }

    func close(_ sim: Simulator) { onClose?(sim) }

    /// Brings a device in front of the others (a click on it while they are arranged).
    func raise(_ v: SimulatorView) {
        guard isArranged, let id = v.simulator.map(ObjectIdentifier.init), stacking.last != id else { return }
        stacking.removeAll { $0 == id }
        stacking.append(id)
        applyStacking()
        refreshHover()
    }

    /// Marks the one device under the pointer, the frontmost where they overlap, so only its corner chips show.
    /// Asked again after every layout, since a device moving out from under a still pointer gets no exit event.
    func refreshHover() {
        guard let window, let content = window.contentView else { return }
        let hit = !views.isEmpty ? content.hitTest(content.convert(window.mouseLocationOutsideOfEventStream, from: nil)) : nil
        for v in views { v.hovering = hit.map { $0 === v || $0.isDescendant(of: v) } ?? false }
    }

    override func layout() {
        super.layout()
        placeholder.frame = bounds
        memoryLabel.sizeToFit()
        memoryLabel.frame.origin = CGPoint(x: 16, y: 0)
        guard !views.isEmpty else { noteOverlap(false); return }
        let arranged = canTidy && !bounds.isEmpty
        let target = arranged ? arrangedFrames() : tiledFrames()
        // Tiles are never over each other. While a device is being dragged the button stays as it was: it is the
        // person's own doing, and what they see when they let go is what counts.
        if gesture == nil { noteOverlap(arranged && overlapping(target)) }
        let animate = animateNext && window != nil && !Design.reduceMotion && gesture == nil
        animateNext = false
        let fresh = arriving
        arriving = []
        defer { if arrangeable { DispatchQueue.main.async { [weak self] in self?.refreshHover() } } }
        guard animate else { for (v, frame) in zip(views, target) { v.frame = frame }; return }
        for v in fresh {
            // A new device rises into its place from just below, fading in.
            if let i = views.firstIndex(where: { $0 === v }) { v.frame = target[i].offsetBy(dx: 0, dy: 24) }
            v.alphaValue = 0
        }
        Design.animate(Design.move, {
            for (v, frame) in zip(views, target) {
                v.animateLayout = true
                v.animator().frame = frame
                if fresh.contains(where: { $0 === v }) { v.animator().alphaValue = 1 }
            }
        }, done: { [weak self] in self?.views.forEach { $0.animateLayout = false } })
    }

    // MARK: Tiling

    private func tiledFrames() -> [CGRect] {
        // Rows of up to `cols` views. Within a row a view's width is in proportion to the square root of its
        // device's aspect ratio, which gives a phone and a tablet side by side pictures of about the same area.
        // Try every `cols` and keep the one whose smallest picture is largest.
        let aspects = views.map { v -> CGFloat in
            let s = v.simulator?.deviceSize ?? .zero
            return s.width > 0 ? s.width / s.height : 0.46
        }
        func frames(cols: Int) -> [CGRect] {
            let rows = Int(ceil(Double(views.count) / Double(cols)))
            let ch = bounds.height / CGFloat(rows)
            var out: [CGRect] = []
            for row in 0..<rows {
                let start = row * cols
                let end = min((row + 1) * cols, aspects.count)
                let weights = (start..<end).map { i -> CGFloat in
                    views[i].isWatch && views.count > 1 ? min(aspects[i].squareRoot(), 0.62) : aspects[i].squareRoot()
                }
                let total = weights.reduce(0, +)
                var x: CGFloat = 0
                for (offset, weight) in weights.enumerated() {
                    let i = start + offset
                    let w = bounds.width * weight / total
                    var rect = CGRect(x: x, y: CGFloat(row) * ch, width: w, height: ch)
                    if views[i].isWatch && views.count > 1 {
                        let cap = min(rect.width, rect.height, 320)
                        rect = CGRect(x: rect.midX - cap / 2, y: rect.midY - cap / 2, width: cap, height: cap)
                    }
                    out.append(rect)
                    x += w
                }
            }
            return out
        }
        func smallestPicture(_ cells: [CGRect]) -> CGFloat {
            zip(cells, aspects).map { cell, a in
                let w = min(cell.width, cell.height * a)
                return w * w / a
            }.min() ?? 0
        }
        var best = frames(cols: 1)
        for cols in 2...max(views.count, 2) where cols <= views.count {
            let candidate = frames(cols: cols)
            if smallestPicture(candidate) > smallestPicture(best) { best = candidate }
        }
        return best
    }

    // MARK: Arranging

    private func arrangedFrames() -> [CGRect] {
        // Devices that arrived since the arranging began are given a free spot on the stage as it is drawn now.
        let fresh = views.filter { v in v.simulator.map { placements[ObjectIdentifier($0)] == nil } ?? false }
        if !fresh.isEmpty {
            settle()
            for v in fresh {
                guard let sim = v.simulator else { continue }
                // On a stage with no room for it, the others are made smaller as one, toward the stage's corner,
                // until there is (or they are at their minimum): a device that opens does not cover the others.
                var spot = freeSpot(for: v, avoiding: placed().map { frame($0.view, $0.place) })
                var steps = 0
                while spot == nil, steps < 10 {
                    let items = placed()
                    let k = max(0.85, leastFactor(items))
                    guard k < 0.999 else { break }
                    for item in shiftedIn(items.map { ($0.view, scaled($0.view, $0.place, by: k, about: room.origin)) }) {
                        if let s = item.view.simulator { placements[ObjectIdentifier(s)] = item.place }
                    }
                    spot = freeSpot(for: v, avoiding: placed().map { frame($0.view, $0.place) })
                    steps += 1
                }
                let last = placed().last.map { frame($0.view, $0.place) } ?? .zero
                placements[ObjectIdentifier(sim)] = spot ?? Placement(origin: CGPoint(x: last.minX + 32, y: last.minY + 32), longSide: usualLongSide(for: v))
            }
            save()
        }
        let now = drawn()
        return views.map { v in v.simulator.flatMap { now[ObjectIdentifier($0)] }.map { frame(v, $0) } ?? .zero }
    }

    /// The room the devices have. A device's frame is its body with empty padding around it, so the frame may hang
    /// over the stage's sides and top by part of that padding: the body then comes close to the edge, which it could
    /// not when the whole frame was kept inside. Not over the bottom: the caption and the status are there.
    var room: CGRect { CGRect(x: -16, y: -12, width: bounds.width + 32, height: bounds.height + 12) }

    /// A placement's frame, exactly: the cell that holds a picture with its long side.
    private func frame(_ v: SimulatorView, _ p: Placement) -> CGRect {
        CGRect(origin: p.origin, size: v.cell(longSide: p.longSide).size)
    }

    private func union(_ items: [(view: SimulatorView, place: Placement)]) -> CGRect {
        items.reduce(CGRect.null) { $0.union(frame($1.view, $1.place)) }
    }

    /// A placement made `k` times its size, its picture's centre moved as far from `anchor` in proportion. No device
    /// gets smaller than its minimum (it then keeps that size and only moves).
    private func scaled(_ v: SimulatorView, _ p: Placement, by k: CGFloat, about anchor: CGPoint) -> Placement {
        func centre(_ origin: CGPoint, _ longSide: CGFloat) -> CGPoint {
            let c = v.cell(longSide: longSide)
            return CGPoint(x: origin.x + c.size.width / 2, y: origin.y + c.picture.y + (c.size.height - 2 * c.picture.y - 30) / 2)
        }
        let from = centre(p.origin, p.longSide)
        let longSide = max(p.longSide * k, min(p.longSide, v.minimumLongSide))
        let offset = centre(.zero, longSide)
        return Placement(origin: CGPoint(x: anchor.x + (from.x - anchor.x) * k - offset.x, y: anchor.y + (from.y - anchor.y) * k - offset.y),
                         longSide: longSide)
    }

    /// The largest factor from `low` to `high` at which the arrangement, scaled, is no larger than the room (`low`
    /// when even that is too large). Found by halving: a larger factor never makes the arrangement smaller.
    private func largestFitting(_ items: [(view: SimulatorView, place: Placement)], from low: CGFloat, to high: CGFloat, about anchor: CGPoint) -> CGFloat {
        let space = room.size
        func fits(_ k: CGFloat) -> Bool {
            let u = union(items.map { ($0.view, scaled($0.view, $0.place, by: k, about: anchor)) })
            return u.width <= space.width + 0.5 && u.height <= space.height + 0.5
        }
        if fits(high) { return high }
        var lo = low, hi = high
        for _ in 0..<14 { let mid = (lo + hi) / 2; if fits(mid) { lo = mid } else { hi = mid } }
        return lo
    }

    /// The least factor that still changes something: below it every device is at its minimum.
    private func leastFactor(_ items: [(view: SimulatorView, place: Placement)]) -> CGFloat {
        min(1, items.map { $0.view.minimumLongSide / max($0.place.longSide, 1) }.min() ?? 1)
    }

    /// The arrangement moved as one, by the least that brings it into the room (its top left when it is larger).
    private func shiftedIn(_ items: [(view: SimulatorView, place: Placement)]) -> [(view: SimulatorView, place: Placement)] {
        let u = union(items), space = room
        guard !u.isNull else { return items }
        let x = min(max(u.minX, space.minX), max(space.maxX - u.width, space.minX))
        let y = min(max(u.minY, space.minY), max(space.maxY - u.height, space.minY))
        return items.map { ($0.view, Placement(origin: CGPoint(x: $0.place.origin.x + x - u.minX, y: $0.place.origin.y + y - u.minY), longSide: $0.place.longSide)) }
    }

    private func placed() -> [(view: SimulatorView, place: Placement)] {
        views.compactMap { v in v.simulator.flatMap { placements[ObjectIdentifier($0)] }.map { (v, $0) } }
    }

    /// Where the devices are drawn now, from where they were put. On a stage that holds the arrangement that is
    /// where they were put. On a smaller one (the window was made smaller, a pane opened) the whole arrangement is
    /// made smaller about its corner and moved in, so the devices keep their places among each other; before, each
    /// was pushed in by itself and they ended up over one another. Only what that cannot fit (every device at its
    /// minimum) is then kept to the stage one by one. Nothing is stored: a stage that grows again shows them as put.
    private func drawn() -> [ObjectIdentifier: Placement] {
        var items = placed().map { (view: $0.view, place: Placement(origin: $0.place.origin, longSide: max($0.place.longSide, $0.view.minimumLongSide))) }
        let space = room
        let u = union(items)
        if !u.isNull, u.width > space.width + 0.5 || u.height > space.height + 0.5 {
            let k = largestFitting(items, from: leastFactor(items), to: 1, about: u.origin)
            items = items.map { ($0.view, scaled($0.view, $0.place, by: k, about: u.origin)) }
        }
        var out: [ObjectIdentifier: Placement] = [:]
        for item in shiftedIn(items) {
            guard let sim = item.view.simulator else { continue }
            let longSide = clampedLongSide(item.view, item.place.longSide, within: space.size)
            out[ObjectIdentifier(sim)] = Placement(origin: clampedOrigin(item.place.origin, size: item.view.cell(longSide: longSide).size), longSide: longSide)
        }
        return out
    }

    /// From now on the devices are where they are drawn: what a gesture starts from, so nothing jumps when one
    /// device is moved on a stage that had made the arrangement smaller.
    private func settle() {
        for (id, p) in drawn() { placements[id] = p }
    }

    private func clampedOrigin(_ o: CGPoint, size: CGSize) -> CGPoint {
        let space = room
        return CGPoint(x: min(max(o.x, space.minX), max(space.maxX - size.width, space.minX)).rounded(),
                       y: min(max(o.y, space.minY), max(space.maxY - size.height, space.minY)).rounded())
    }

    /// The long side kept to what is allowed: at least the device's minimum, and at most what fits in `space`.
    private func clampedLongSide(_ v: SimulatorView, _ longSide: CGFloat, within space: CGSize) -> CGFloat {
        let low = v.minimumLongSide
        func fits(_ l: CGFloat) -> Bool { let s = v.cell(longSide: l).size; return s.width <= space.width && s.height <= space.height }
        if longSide <= low || fits(longSide) { return max(longSide, low) }
        // Larger than the space: the largest that fits, found by halving (the cell grows with the long side).
        var lo = low, hi = longSide
        for _ in 0..<16 { let mid = (lo + hi) / 2; if fits(mid) { lo = mid } else { hi = mid } }
        return lo.rounded(.down)
    }

    /// The size a device that arrives is given: what the arranged devices have on average, kept to the stage.
    private func usualLongSide(for v: SimulatorView) -> CGFloat {
        let sizes = placed().map(\.place.longSide)
        var longSide = sizes.isEmpty ? max(v.pictureLongSide, v.minimumLongSide) : sizes.reduce(0, +) / CGFloat(sizes.count)
        if v.isWatch { longSide = min(longSide, max(v.minimumLongSide, 240)) }
        return clampedLongSide(v, longSide, within: room.size)
    }

    /// A spot for a device that has none: the first free one, scanning rows from the top left, at the size the
    /// arranged devices have on average, and where that fits nowhere at smaller sizes down to its minimum (it used
    /// to go over another device while the stage had room for a smaller one). Nil when there is none.
    private func freeSpot(for v: SimulatorView, avoiding taken: [CGRect]) -> Placement? {
        var longSide = usualLongSide(for: v)
        let space = room
        let step: CGFloat = 16
        while true {
            let size = v.cell(longSide: longSide).size
            var y = space.minY
            while y + size.height <= space.maxY {
                var x = space.minX
                while x + size.width <= space.maxX {
                    let r = CGRect(x: x, y: y, width: size.width, height: size.height)
                    if !taken.contains(where: { $0.insetBy(dx: 8, dy: 8).intersects(r) }) { return Placement(origin: r.origin, longSide: longSide) }
                    x += step
                }
                y += step
            }
            if longSide <= v.minimumLongSide { return nil }
            longSide = max(v.minimumLongSide, (longSide * 0.85).rounded(.down))
        }
    }

    /// From tiles to places: each device keeps its picture where it is, in a frame that fits it exactly.
    private func adoptTiles() {
        guard !isArranged else { return }
        for other in views {
            guard let s = other.simulator, other.frame.width > 0 else { continue }
            let longSide = other.pictureLongSide
            let cell = other.cell(longSide: longSide)
            let picture = other.pictureFrame.origin
            placements[ObjectIdentifier(s)] = Placement(origin: CGPoint(x: other.frame.minX + picture.x - cell.picture.x,
                                                                        y: other.frame.minY + picture.y - cell.picture.y),
                                                        longSide: longSide)
        }
    }

    func beginArranging(_ v: SimulatorView, at event: NSEvent, resizing: Bool) {
        guard arrangeable, let sim = v.simulator else { return }
        adoptTiles()
        settle()   // start from where they are drawn, so nothing a small window had moved or shrunk jumps
        let id = ObjectIdentifier(sim)
        guard let p = placements[id] else { return }
        stacking.removeAll { $0 == id }
        stacking.append(id)
        applyStacking()
        gesture = (v, convert(event.locationInWindow, from: nil), p, resizing)
        needsLayout = true
    }

    func continueArranging(_ v: SimulatorView, at event: NSEvent) {
        guard let g = gesture, g.view === v, let sim = v.simulator else { return }
        let at = convert(event.locationInWindow, from: nil)
        let dx = at.x - g.start.x, dy = at.y - g.start.y
        var p = g.from
        if g.resizing {
            // The picture keeps its shape: it follows whichever side the pointer pulls further, and stays on the stage.
            // It may grow to the whole stage from wherever it is: past the stage's edge it is moved up and left
            // instead of stopping. (It used to stop at the edge, so a device low or far right could not be made
            // larger at all, and the bottom of the stage was of little use.)
            let from = v.cell(longSide: g.from.longSide)
            let pictureW = from.size.width - 2 * from.picture.x
            let pictureH = from.size.height - 2 * from.picture.y - 30   // the caption under it
            let byW = g.from.longSide * (pictureW + dx) / max(pictureW, 1)
            let byH = g.from.longSide * (pictureH + dy) / max(pictureH, 1)
            p.longSide = clampedLongSide(v, max(byW, byH), within: room.size)
            p.origin = clampedOrigin(g.from.origin, size: v.cell(longSide: p.longSide).size)
        } else {
            let size = v.cell(longSide: p.longSide).size
            p.origin = clampedOrigin(snapped(clampedOrigin(CGPoint(x: g.from.origin.x + dx, y: g.from.origin.y + dy), size: size), size: size, moving: v), size: size)
        }
        placements[ObjectIdentifier(sim)] = p
        needsLayout = true
    }

    func endArranging(_ v: SimulatorView) {
        guard gesture?.view === v else { return }
        gesture = nil
        save()
        needsLayout = true
    }

    // MARK: Without a mouse (VoiceOver's actions on a device)

    /// Moves a device by a step, or makes it larger or smaller by a factor, as a drag would.
    func adjust(_ v: SimulatorView, by d: CGSize = .zero, scale: CGFloat = 1) {
        guard arrangeable, let sim = v.simulator else { return }
        adoptTiles()
        settle()
        let id = ObjectIdentifier(sim)
        guard var p = placements[id] else { return }
        if scale != 1 { p.longSide = clampedLongSide(v, p.longSide * scale, within: room.size) }
        let size = v.cell(longSide: p.longSide).size
        p.origin = clampedOrigin(CGPoint(x: p.origin.x + d.width, y: p.origin.y + d.height), size: size)
        placements[id] = p
        stacking.removeAll { $0 == id }
        stacking.append(id)
        applyStacking()
        save()
        needsLayout = true
    }

    // MARK: The arrangement as one

    /// Whether the arrangement can be made smaller or larger as one: several devices side by side, not a matrix wall.
    var canZoom: Bool { arrangeable && !ignoreSavedArrangement && !bounds.isEmpty && views.contains { $0.frame.width > 0 } }

    /// Makes every device `factor` times its size about a point of the stage (the pointer of a pinch; the stage's
    /// middle without one), the devices keeping their places among each other. Smaller stops where every device is
    /// at its minimum, larger where the arrangement fills the stage: nothing is ever put off the stage, so there is
    /// nothing to scroll to. Answers whether anything changed.
    @discardableResult
    func zoom(by factor: CGFloat, about anchor: CGPoint? = nil, animated: Bool = false, saving: Bool = true) -> Bool {
        guard canZoom, factor > 0, factor.isFinite else { return false }
        adoptTiles()
        settle()
        let items = placed()
        let about = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let k = factor < 1 ? max(factor, leastFactor(items)) : largestFitting(items, from: 1, to: factor, about: about)
        guard abs(k - 1) > 0.002 else { return false }
        store(shiftedIn(items.map { ($0.view, scaled($0.view, $0.place, by: k, about: about)) }), animated: animated, saving: saving)
        return true
    }

    /// The arrangement as large as the stage holds, in its middle.
    func zoomToFit() {
        guard canZoom else { return }
        adoptTiles()
        settle()
        store(centred(fitted(placed())), animated: true, saving: true)
    }

    private func store(_ items: [(view: SimulatorView, place: Placement)], animated: Bool, saving: Bool) {
        for item in items {
            if let sim = item.view.simulator { placements[ObjectIdentifier(sim)] = item.place }
        }
        gesture = nil
        if saving { save() }
        if animated { animateNext = true }
        needsLayout = true
    }

    /// A pinch on the stage, over a device or beside one.
    override func magnify(with event: NSEvent) {
        guard canZoom else { super.magnify(with: event); return }
        zoom(by: 1 + event.magnification, about: convert(event.locationInWindow, from: nil), saving: false)
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { save() }
    }

    /// A two-finger double tap fits the arrangement to the stage.
    override func smartMagnify(with event: NSEvent) {
        guard canZoom else { super.smartMagnify(with: event); return }
        zoomToFit()
    }

    /// ⌘ and the scroll wheel, over a device (which hands it on) or beside one. Without ⌘ the wheel is the app's.
    override func scrollWheel(with event: NSEvent) {
        guard canZoom, event.modifierFlags.contains(.command) else { super.scrollWheel(with: event); return }
        let dy = event.scrollingDeltaY
        guard dy != 0 else { return }
        zoom(by: exp(dy / (event.hasPreciseScrollingDeltas ? 240 : 24)), about: convert(event.locationInWindow, from: nil))
    }

    // MARK: Spread

    /// A device's body within its frame: the rim, the chips on its corners, the caption and the status, without the
    /// empty padding. Frames made smaller as one stand closer than their padding, so the frames themselves overlap
    /// where nothing a person sees does.
    private static func body(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + 16, y: frame.minY + 14, width: max(frame.width - 32, 0), height: max(frame.height - 16, 0))
    }

    private func overlapping(_ frames: [CGRect]) -> Bool {
        let bodies = frames.map(Self.body)
        for i in bodies.indices { for j in bodies.indices where j > i && bodies[i].intersects(bodies[j]) { return true } }
        return false
    }

    private func noteOverlap(_ on: Bool) {
        guard on != hasOverlap else { return }
        hasOverlap = on
        if on { spreadButton.isHidden = false }
        Design.animate(Design.snap, { spreadButton.animator().alphaValue = on ? 1 : 0 },
                       done: { [weak self] in if self?.hasOverlap == false { self?.spreadButton.isHidden = true } })
    }

    /// The devices moved apart until no two are over each other, each pair along the side that takes less of the
    /// stage and by half the overlap each, so every device ends near where it was; a pair that is apart is left.
    private func separated(_ items: [(view: SimulatorView, place: Placement)]) -> [(view: SimulatorView, place: Placement)] {
        var frames = items.map { frame($0.view, $0.place) }
        let gap: CGFloat = 12, space = room.size
        for _ in 0..<400 {
            var moved = false
            for i in frames.indices {
                for j in frames.indices where j > i {
                    let a = Self.body(frames[i]).insetBy(dx: -gap / 2, dy: -gap / 2), b = Self.body(frames[j]).insetBy(dx: -gap / 2, dy: -gap / 2)
                    let dx = min(a.maxX, b.maxX) - max(a.minX, b.minX), dy = min(a.maxY, b.maxY) - max(a.minY, b.minY)
                    guard dx > 0.01, dy > 0.01 else { continue }
                    moved = true
                    if dx / max(space.width, 1) <= dy / max(space.height, 1) {
                        let push = (a.midX <= b.midX ? 1 : -1) * (dx / 2 + 0.5)
                        frames[i].origin.x -= push
                        frames[j].origin.x += push
                    } else {
                        let push = (a.midY <= b.midY ? 1 : -1) * (dy / 2 + 0.5)
                        frames[i].origin.y -= push
                        frames[j].origin.y += push
                    }
                }
            }
            if !moved { break }
        }
        return zip(items, frames).map { ($0.view, Placement(origin: $1.origin, longSide: $0.place.longSide)) }
    }

    /// The arrangement as large as the room holds (or as small as it must be), about its middle.
    private func fitted(_ items: [(view: SimulatorView, place: Placement)]) -> [(view: SimulatorView, place: Placement)] {
        let u = union(items)
        guard !u.isNull else { return items }
        let about = CGPoint(x: u.midX, y: u.midY)
        let k = largestFitting(items, from: leastFactor(items), to: 8, about: about)
        return items.map { ($0.view, scaled($0.view, $0.place, by: k, about: about)) }
    }

    private func centred(_ items: [(view: SimulatorView, place: Placement)]) -> [(view: SimulatorView, place: Placement)] {
        let u = union(items), space = room
        guard !u.isNull else { return items }
        let dx = space.midX - u.midX, dy = space.midY - u.midY
        return items.map { ($0.view, Placement(origin: CGPoint(x: $0.place.origin.x + dx, y: $0.place.origin.y + dy), longSide: $0.place.longSide)) }
    }

    /// The Spread button: no device over another, each near where it was, the whole as large as the stage holds.
    /// Moving them apart makes the arrangement larger, and fitting that to the stage brings bodies together again
    /// (a body's padding and caption do not shrink with its picture), so the two take turns until both hold; a few
    /// turns do it. With every device at its minimum on a stage too small for them, some stay over each other.
    func spread() {
        guard canZoom, isArranged else { return }
        settle()
        var items = placed()
        guard items.count > 1 else { return }
        for _ in 0..<8 {
            items = fitted(separated(items))
            if !overlapping(items.map { frame($0.view, $0.place) }) { break }
        }
        store(centred(items), animated: true, saving: true)
    }

    // MARK: Kept across launches

    /// The arrangement is saved under each device's app, kind and place among devices of the same app and kind, so
    /// opening the same set again (or Greenroom reopening it) puts them back. Positions are the stage's points,
    /// kept to the stage when laid out.
    private static let savedKey = "stageArrangement"

    private func keys() -> [ObjectIdentifier: String] {
        var seen: [String: Int] = [:], out: [ObjectIdentifier: String] = [:]
        for v in views {
            guard let sim = v.simulator else { continue }
            var device = "phone"
            if let i = sim.options.firstIndex(of: "--device"), i + 1 < sim.options.count { device = sim.options[i + 1] }
            let base = sim.apk.lastPathComponent + "|" + device
            let n = seen[base, default: 0]
            seen[base] = n + 1
            out[ObjectIdentifier(sim)] = base + "|" + String(n)
        }
        return out
    }

    private func save() {
        let defaults = UserDefaults.standard
        guard isArranged else { defaults.removeObject(forKey: Self.savedKey); return }
        var saved = defaults.dictionary(forKey: Self.savedKey) as? [String: [Double]] ?? [:]
        for (id, key) in keys() {
            if let p = placements[id] { saved[key] = [p.origin.x, p.origin.y, p.longSide] }
        }
        defaults.set(saved, forKey: Self.savedKey)
    }

    /// The check's relaunch: places forgotten in memory, then read back from what was saved.
    func reloadSavedForCheck() {
        placements = [:]
        stacking = []
        restoreSaved()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// On a stage not arranged yet, the saved places of the devices shown, only when every current device matches a
    /// saved entry (so an unrelated device mix or Matrix Wall never inherits stale overlapping coordinates).
    private func restoreSaved() {
        guard arrangeable, !ignoreSavedArrangement, !isArranged, gesture == nil,
              let saved = UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: [Double]], !saved.isEmpty else { return }
        let currentKeys = keys()
        guard !currentKeys.isEmpty,
              currentKeys.values.allSatisfy({ saved[$0]?.count == 3 }) else { return }
        for (id, key) in currentKeys {
            if let s = saved[key], s.count == 3 { placements[id] = Placement(origin: CGPoint(x: s[0], y: s[1]), longSide: s[2]) }
        }
        if isArranged { animateNext = true }
    }

    /// Lines a moving device's edges up with the stage's and the other devices' when they come within a few points.
    private func snapped(_ o: CGPoint, size: CGSize, moving: SimulatorView) -> CGPoint {
        let others = views.filter { $0 !== moving }.map(\.frame)
        func snap(_ v: CGFloat, _ candidates: [CGFloat]) -> CGFloat {
            guard let near = candidates.min(by: { abs($0 - v) < abs($1 - v) }), abs(near - v) < 10 else { return v }
            return near
        }
        let space = room
        let xs: [CGFloat] = [space.minX, space.maxX - size.width] + others.flatMap { o -> [CGFloat] in [o.minX, o.maxX, o.minX - size.width, o.maxX - size.width] }
        let ys: [CGFloat] = [space.minY, space.maxY - size.height] + others.flatMap { o -> [CGFloat] in [o.minY, o.maxY, o.minY - size.height, o.maxY - size.height] }
        return CGPoint(x: snap(o.x, xs), y: snap(o.y, ys))
    }

    /// Draws (and hit-tests) the devices arranged last in front, and the memory label over everything.
    private func applyStacking() {
        final class Ranks { var of: [ObjectIdentifier: Int] = [:] }
        let ranks = Ranks()
        for (i, v) in views.enumerated() { ranks.of[ObjectIdentifier(v)] = i + 1 }
        for (i, id) in stacking.enumerated() {
            if let v = views.first(where: { $0.simulator.map(ObjectIdentifier.init) == id }) { ranks.of[ObjectIdentifier(v)] = views.count + 1 + i }
        }
        ranks.of[ObjectIdentifier(placeholder)] = 0
        ranks.of[ObjectIdentifier(memoryLabel)] = Int.max
        ranks.of[ObjectIdentifier(spreadButton)] = Int.max - 1
        withExtendedLifetime(ranks) {
            sortSubviews({ a, b, context in
                let r = Unmanaged<Ranks>.fromOpaque(context!).takeUnretainedValue()
                let x = r.of[ObjectIdentifier(a)] ?? 1, y = r.of[ObjectIdentifier(b)] ?? 1
                return x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame
            }, context: Unmanaged.passUnretained(ranks).toOpaque())
        }
    }
}
