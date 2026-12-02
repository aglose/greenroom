import AppKit

/// Keeps the inspector's tree in step with the chosen simulator's screen while the pane is open (main thread; the
/// reading and comparing on `queue`).
///
/// What it costs, measured on a View-based screen of 469 nodes that scrolls at 120 frames a second
/// (`--inspector-perf-check`, docs/CHECKS.md): `nodes tree all` walks the app's tree on its main thread, about 8 ms a
/// time there, and `viewtree` about 0.7 ms. Asked every half second the app kept 119.7 fps with 88% of its frames on
/// pace (120.0 and 89% unasked); every quarter of a second 83%. So a layer's tree is asked for at most once in sixty
/// times what its last answer took (8 ms: every 0.48 s; a small screen's 3 ms: every 0.25 s), and only when the
/// picture changed since the last one: a still screen is asked nothing but a heartbeat every 10 s. Only the layer
/// shown is read, and the other tree (the properties' View or accessibility node) only while a row is picked: with
/// every reading when it is the cheap `viewtree`, else when picked and then at most every 2 s.
///
/// The Compose layer (`ui tree`, apksim 0.77.0 and later) is asked differently. The engine counts its UI's revisions
/// and answers `ui tree since=REV` with "unchanged" from that counter on its control thread, without the app's main
/// thread; a changed tree is copied on the app's main thread in the slack after a frame, about 1 µs a node. So that
/// layer is asked when the picture changed, with no share of the app's time to keep to, at most once in forty times
/// what reading it costs Greenroom and never more than ten times a second; a still screen gets a `since` once a
/// second, which the app never sees. The picked node's `ui node` comes with a reading at most once a second.
final class InspectorFeed {
    struct Result {
        var snapshot: InspectorSnapshot?
        var display: InspectorDisplay?
        var delta = InspectorDelta()
        var join: InspectorSnapshot?
        var refiltered = false
        /// The picked row's properties as of this reading, and which row they are of: another key than the one asked
        /// when what it says changed (InspectorSnapshot.successor).
        var picked: Int?
        var properties: InspectorProperties?
        /// Milliseconds the reading took on `queue`.
        var work = 0.0
        /// The Compose layer: the picked node's `ui node`, and whether the tree was unchanged since the last reading.
        var detail: UINodeDetail?
        var unchanged = false
    }

    /// A reading or a new filter was applied: `snapshot`, `display` and `join` are the new ones.
    var onUpdate: ((Result) -> Void)?

    private(set) var snapshot = InspectorSnapshot()
    private(set) var display = InspectorDisplay()
    private(set) var join: InspectorSnapshot?
    /// The Compose layer's picked node, as `ui node` last said it.
    private(set) var detail: UINodeDetail?
    private(set) weak var sim: Simulator?
    private(set) var layer = InspectorLayer.accessibility
    private(set) var filter = InspectorFilter()
    /// Whether nothing has been read since the last reset.
    var isReading: Bool { snapshot.isEmpty && sim != nil && readings == 0 }
    var density = 2.0
    /// The row whose properties are shown, by key: its other tree is read, and the properties made with each reading.
    var picked: Int? { didSet { if picked != nil && picked != oldValue { joinDue = true } } }

    // For the checks: what it asked of the engine and what its work on the main thread took.
    private(set) var commands = 0
    private(set) var readings = 0
    /// Compose layer readings the engine answered "unchanged" (from its counter, without the app).
    private(set) var unchangedReadings = 0
    private(set) var longestApply = 0.0
    private(set) var interval: CFTimeInterval = InspectorFeed.fastest
    private(set) var lastCost = 0.0
    /// Milliseconds the last reading took on `queue`, and the most one took.
    private(set) var lastWork = 0.0, mostWork = 0.0

    private var timer: Timer?
    private var generation = 0
    private var busy = false
    private var seenFrames = -1
    private var lastAsked: CFTimeInterval = -.infinity
    private var lastJoin: CFTimeInterval = -.infinity
    private var joinDue = false
    private var refilterDue = false

    private static let queue = DispatchQueue(label: "greenroom.inspector", qos: .userInitiated)
    /// How often the picture's frame count is looked at: a counter read under a lock, nothing more.
    static let tick: TimeInterval = 0.125
    static let heartbeat: CFTimeInterval = 10
    static let fastest: CFTimeInterval = 0.25, slowest: CFTimeInterval = 2
    /// The Compose layer's: a `since` costs the app nothing, so it is asked more often.
    static let composeHeartbeat: CFTimeInterval = 1, composeFastest: CFTimeInterval = 0.1
    static let detailEvery: CFTimeInterval = 1
    /// A reading is at most this many times its cost apart: the app's main thread gives a sixtieth of its time to it.
    static let share = 60.0
    /// And at most this many times what reading it costs Greenroom (parsing, rows, comparing on `queue`): a fortieth
    /// of a core. 6 ms for 470 views in a debug build, 1.9 ms in a release one (`--inspector-check`).
    static let ownShare = 40.0
    /// The expensive other tree is read again at most this often while the screen changes.
    static let joinEvery: CFTimeInterval = 2

    deinit { timer?.invalidate() }

    /// Follows a simulator's screen (nil: stops; nothing is asked or timed).
    func follow(_ sim: Simulator?) {
        if sim !== self.sim {
            self.sim = sim
            reset()
        }
        if sim == nil {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let t = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in self?.pump() }
            t.tolerance = 0.03
            RunLoop.main.add(t, forMode: .common)
            timer = t
            pump()
        }
    }

    func setLayer(_ l: InspectorLayer) {
        guard l != layer else { return }
        layer = l
        reset()
    }

    func setFilter(_ f: InspectorFilter) {
        guard f != filter else { return }
        filter = f
        refilterDue = true
        pump()
    }

    /// Asks again now, the shown tree and the other.
    func refresh() {
        seenFrames = -1
        lastAsked = -.infinity
        joinDue = picked != nil
        pump()
    }

    private func reset() {
        generation += 1
        snapshot = InspectorSnapshot(layer: layer)
        display = InspectorDisplay()
        join = nil
        detail = nil
        seenFrames = -1
        lastAsked = -.infinity
        lastJoin = -.infinity
        joinDue = picked != nil
        readings = 0
        interval = Self.fastest
        var r = Result()
        r.delta.reset = true
        onUpdate?(r)
        pump()
    }

    /// Starts what is due, if nothing is running: a new filter applied, or the screen read when its picture changed.
    private func pump() {
        guard !busy, let sim else { return }
        if refilterDue { refilter(); return }
        guard sim.state == .running else { return }
        let now = CACurrentMediaTime()
        let frames = sim.framesShown
        let changed = frames != seenFrames
        let compose = layer == .compose
        // The heartbeat is for a still screen: while the picture changes, the interval alone paces the readings (a
        // 1 s heartbeat once overrode the Compose layer's 2 s interval on a screen of 1,000 nodes).
        let read = changed ? now - lastAsked >= interval : now - lastAsked >= (compose ? Self.composeHeartbeat : Self.heartbeat)
        let readJoin: Bool
        if compose {
            readJoin = picked.flatMap { snapshot[$0] } != nil && (joinDue || (read && changed && now - lastJoin >= Self.detailEvery))
        } else {
            let cheapJoin = layer.joinLayer == .views
            readJoin = picked != nil && (joinDue || (read && (cheapJoin || now - lastJoin >= Self.joinEvery)))
        }
        guard read || readJoin else { return }
        fetch(sim, frames: frames, read: read, readJoin: readJoin)
    }

    /// Sends a command of the Compose layer's (`ui recompositions reset`), then reads the tree again.
    func send(_ command: String, then: ((String) -> Void)? = nil) {
        guard let sim else { return }
        commands += 1
        sim.send(command) { [weak self] answer in
            then?(answer)
            self?.refresh()
        }
    }

    /// Asks the engine something once (`ui at X Y`); the answer comes on the main thread.
    func ask(_ command: String, answer: @escaping (String) -> Void) {
        guard let sim else { return }
        commands += 1
        sim.send(command, reply: answer)
    }

    private func fetch(_ sim: Simulator, frames: Int, read: Bool, readJoin: Bool) {
        busy = true
        joinDue = false
        let gen = generation, layer = layer, filter = filter, density = density, picked = picked
        let base = (snapshot, display), oldJoin = join, oldDetail = detail
        let pickedId = picked.flatMap { snapshot[$0]?.uiId } ?? ""
        let sent = CACurrentMediaTime()
        if read { seenFrames = frames; lastAsked = sent }
        if readJoin { lastJoin = sent }
        var raw: String?, joinRaw: String?, cost = 0.0
        let group = DispatchGroup()
        // Both on the simulator's one connection, answered in order: the shown tree's time is its own.
        if read {
            commands += 1
            group.enter()
            // The Compose layer says which revision it has: an unchanged tree is answered from a counter, and a
            // host's table of calls is left out when it has not changed since.
            let command = layer == .compose && !snapshot.isEmpty ? "ui tree since=\(snapshot.ui.rev)" : layer.command
            sim.send(command) { answer in raw = answer; cost = (CACurrentMediaTime() - sent) * 1000; group.leave() }
        }
        if readJoin {
            let command = layer == .compose ? (pickedId.isEmpty ? nil : "ui node \(pickedId)") : layer.joinLayer?.command
            if let command {
                commands += 1
                group.enter()
                sim.send(command) { answer in joinRaw = answer; group.leave() }
            }
        }
        group.notify(queue: Self.queue) { [weak self] in
            var r = Result()
            let started = CACurrentMediaTime()
            autoreleasepool {
                // An error (the app restarting) leaves the tree as it was.
                if let raw, !raw.hasPrefix("error") {
                    var made: InspectorSnapshot?
                    if layer == .compose {
                        if let t = UITree.parse(raw, previous: base.0.ui) {
                            if t.unchanged { r.unchanged = true } else { made = InspectorSnapshot.make(ui: t, previous: base.0) }
                        }
                    } else {
                        made = InspectorSnapshot.make(layer, raw: raw, density: density)
                    }
                    if let s = made {
                        let d = InspectorDisplay(s, filter)
                        r.snapshot = s
                        r.display = d
                        r.delta = InspectorDelta(from: base, to: (s, d))
                    }
                }
                if let joinRaw, !joinRaw.hasPrefix("error") {
                    if layer == .compose { r.detail = UINodeDetail.parse(joinRaw) }
                    else if let other = layer.joinLayer { r.join = InspectorSnapshot.make(other, raw: joinRaw, density: density) }
                }
                let s = r.snapshot ?? base.0
                let now = picked.flatMap { s.index[$0] != nil ? $0 : s.successor(of: $0, in: base.0) }
                if let now, let i = s.index[now] {
                    r.picked = now
                    let detail = r.detail ?? oldDetail
                    r.properties = InspectorProperties(i, of: s, join: r.join ?? oldJoin, detail: detail?.id == s.items[i].uiId ? detail : nil)
                }
            }
            r.work = (CACurrentMediaTime() - started) * 1000
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard gen == self.generation else { self.pump(); return }
                if raw != nil, !r.unchanged {
                    self.lastCost = cost
                    self.lastWork = r.work
                    self.mostWork = max(self.mostWork, r.work)
                    self.interval = layer == .compose
                        ? min(max(r.work / 1000 * Self.ownShare, Self.composeFastest), Self.slowest)
                        : min(max(cost / 1000 * Self.share, r.work / 1000 * Self.ownShare, Self.fastest), Self.slowest)
                }
                self.apply(r)
                self.pump()
            }
        }
    }

    private func refilter() {
        refilterDue = false
        busy = true
        let gen = generation, s = snapshot, base = (snapshot, display), filter = filter
        Self.queue.async { [weak self] in
            var r = Result()
            let d = InspectorDisplay(s, filter)
            r.display = d
            r.delta = InspectorDelta(from: base, to: (s, d))
            r.refiltered = true
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if gen == self.generation { self.apply(r) }
                self.pump()
            }
        }
    }

    private func apply(_ r: Result) {
        let started = CACurrentMediaTime()
        if let s = r.snapshot { snapshot = s; readings += 1 }
        if let d = r.display { display = d }
        if let j = r.join { join = j }
        if let d = r.detail { detail = d }
        if r.unchanged { unchangedReadings += 1 }
        onUpdate?(r)
        longestApply = max(longestApply, (CACurrentMediaTime() - started) * 1000)
        MainThreadWatch.shared?.markInspector()
    }

    func resetFigures() { longestApply = 0; commands = 0; mostWork = 0 }
}
