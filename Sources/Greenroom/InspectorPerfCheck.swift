import AppKit

/// `Greenroom --inspector-perf-check DIR APK [TEXT]`: what the open inspector costs the app in the simulator and
/// Greenroom's window. It opens the APK, measures a still screen with the inspector closed and open, then taps TEXT
/// (default "Shader", the test app's tab that animates without end; "Scroll" for a View-based app that scrolls by
/// itself; an `apksim://` link is opened instead: `apksim://inspect?spin=1&tick=1`, the test app's screen of 1,048 nodes
/// that draws and recomposes every frame) and measures the moving screen with the inspector closed, open on the
/// Accessibility, Views and Compose layers, on Compose with names and recomposition counts on, then closed again. With
/// an engine that has `ui` (apksim 0.77.0 and later) the still screen is measured on the Compose layer too.
///
/// Each step prints the app's frame rate and frame times as the engine counts them (`frames`), the frames Greenroom
/// showed, Greenroom's processor time, the longest its main thread was busy in one pass of its run loop, the longest
/// the inspector's own work on it took, and the engine commands the inspector sent. Run it with `--background
/// --agent-check` and `GREENROOM_STATE` set to an empty folder, as `--perf-check` is; it ends `inspector perf check:
/// PASS|FAIL`. Not in `bundle.sh --check`: a shared runner's processor is too unsteady for frame times.
enum InspectorPerfCheck {
    fileprivate static var failures = 0

    // Budgets, from what this check measured (2026-12-01, debug build, an M-series Mac, engine 0.76.0) with a margin.
    // A View-based screen of 469 nodes scrolling at 120 fps: closed 120.0 fps, 94% on pace; open on Accessibility
    // 118.9 fps, 92% (a walk of the tree is about a frame of the app's main thread, once a second); open on Views 120.0,
    // 93%. The inspector it replaced (a flat list read every 1.5 s and reloaded whole) held Greenroom's main thread for
    // up to 139 ms at a time and took 16% of a core; this one 0.8 ms and 4%.
    /// Frames a second the app may lose with the inspector open, against the same moving screen with it closed.
    static let fpsLoss = 3.0
    /// Points of "on pace" it may lose.
    static let paceLoss = 6.0
    /// The longest Greenroom's main thread may be busy at a time, and the longest the inspector's own work may take on
    /// it, in ms: a frame of the window at 120 Hz.
    static let mainPass = 8.0, applyBudget = 8.0
    /// Percent of a core Greenroom may use beyond the same step with the inspector closed: 1 to 3 more on a quiet Mac,
    /// 8 more once with a load average of 12 (a reading is 6 ms of parsing and comparing in a debug build, 1.9 ms in
    /// a release one: `--inspector-check` times it), so a few times the quiet figure, as `--perf-check`'s budgets are.
    static let cpuMore = 8.0
    /// Engine commands it may send in 10 s of a still screen: the reading when it opened and the heartbeat.
    static let stillCommands = 2

    /// One step's figures.
    struct Step {
        var appFps = 0.0, p95 = 0.0, p99 = 0.0, onPace = 0.0, appFrames = 0
        var shownFps = 0.0, cpu = 0.0, longestPass = 0.0, passesOver8 = 0, inspectorPass = 0.0
        var footprint = 0.0
        /// The inspector's: engine commands sent, readings applied, its longest apply on the main thread, its interval.
        var commands = 0, readings = 0, longestApply = 0.0, interval = 0.0, cost = 0.0
        /// Compose layer questions the engine answered "unchanged".
        var unchanged = 0
        /// The most a reading took on the inspector's queue, in ms.
        var work = 0.0
        var line: String {
            String(format: "app %.1f fps, p95 %.1f ms, p99 %.1f ms, %.0f%% on pace; Greenroom showed %.1f fps, CPU %.1f%% of a core, main thread's longest pass %.1f ms (%d over 8 ms; with the inspector's work %.1f ms), footprint %.0f MB; inspector %d commands, %d readings, longest apply %.1f ms, a reading cost %.1f ms, its work here at most %.1f ms, asked every %.2f s",
                   appFps, p95, p99, onPace, shownFps, cpu, longestPass, passesOver8, inspectorPass, footprint, commands, readings, longestApply, cost, work, interval)
        }
    }

    /// `frames=N avg=X fps, interval p50=..ms p95=..ms p99=..ms max=..ms; on 120 Hz pace: P% | ...`, or `no frames`.
    static func parseFrames(_ reply: String, into s: inout Step) {
        func number(after key: String) -> Double? {
            guard let r = reply.range(of: key) else { return nil }
            return Double(reply[r.upperBound...].prefix { $0.isNumber || $0 == "." })
        }
        s.appFrames = Int(number(after: "frames=") ?? 0)
        s.appFps = number(after: "avg=") ?? 0
        s.p95 = number(after: "p95=") ?? 0
        s.p99 = number(after: "p99=") ?? 0
        s.onPace = reply.range(of: "pace: ").flatMap { Double(reply[$0.upperBound...].prefix { $0.isNumber }) } ?? 0
    }

    static func runIfAsked(_ app: AppDelegate) {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--inspector-perf-check"), i + 2 < args.count else { return }
        guard Engine.agentCheck, ProcessInfo.processInfo.environment["GREENROOM_STATE"]?.hasPrefix("/") == true else {
            print("inspector perf check: run it with --agent-check and GREENROOM_STATE set to an empty folder, never your own state")
            exit(2)
        }
        atexit { fflush(stdout); if InspectorPerfCheck.failures > 0 { _exit(1) } }
        let motion = i + 3 < args.count ? args[i + 3] : "Shader"
        let wb = app.workbench!
        wb.window.setContentSize(NSSize(width: 1440, height: 900))
        guard let sim = wb.open(URL(fileURLWithPath: args[i + 2]), remember: false) else {
            print("[greenroom] inspector-perf: FAIL the APK could not be opened"); print("inspector perf check: FAIL"); fflush(stdout)
            exit(1)
        }
        func after(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        let watch = MainThreadWatch()
        watch.start()

        func measure(_ label: String, _ seconds: Double, then: @escaping (Step) -> Void) {
            sim.send("frames") { _ in
                let c0 = PerfCheck.cpuSeconds(), t0 = Date(), shown0 = sim.framesShown
                let readings0 = wb.inspectorPane.feedFigures.readings, unchanged0 = wb.inspectorPane.unchangedReadings
                wb.inspectorPane.resetFeedFigures()
                watch.reset()
                after(seconds) {
                    sim.send("frames") { reply in
                        let dt = Date().timeIntervalSince(t0)
                        var s = Step()
                        parseFrames(reply, into: &s)
                        s.shownFps = Double(sim.framesShown - shown0) / dt
                        s.cpu = (PerfCheck.cpuSeconds() - c0) / dt * 100
                        (s.longestPass, s.passesOver8, s.inspectorPass) = (watch.longest, watch.over8, watch.longestInspector)
                        s.footprint = PerfCheck.footprintMB()
                        let f = wb.inspectorPane.feedFigures
                        (s.commands, s.longestApply, s.interval, s.cost) = (f.commands, f.longestApply, f.interval, f.cost)
                        s.readings = f.readings - readings0
                        s.unchanged = wb.inspectorPane.unchangedReadings - unchanged0
                        s.work = wb.inspectorPane.mostWork
                        print("[greenroom] inspector-perf: \(label): \(s.line)")
                        fflush(stdout)
                        then(s)
                    }
                }
            }
        }
        func say(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            print("[greenroom] inspector-perf: " + (ok ? "ok   " : "FAIL ") + what)
            fflush(stdout)
        }
        /// A step with the inspector open, held against the same screen with it closed.
        func hold(_ label: String, _ open: Step, against closed: Step, moving: Bool) {
            if moving {
                // `closed` is the worse of two closed steps, one before the open ones and one after (the lower frame
                // rates, the higher processor time): on a busy Mac the share of frames on pace drifts by several points
                // in a minute with nothing open (73% to 64% once).
                say(open.appFps >= closed.appFps - fpsLoss && open.onPace >= closed.onPace - paceLoss,
                    String(format: "%@: the app keeps %.1f fps and %.0f%% on pace (closed %.1f and %.0f%%; at most %.0f fps and %.0f points fewer)",
                           label, open.appFps, open.onPace, closed.appFps, closed.onPace, fpsLoss, paceLoss))
                say(open.shownFps >= closed.shownFps - fpsLoss, String(format: "%@: Greenroom shows %.1f fps (closed %.1f)", label, open.shownFps, closed.shownFps))
                say(open.readings >= 3, "\(label): the tree followed the moving screen (\(open.readings) readings)")
            } else {
                say(open.commands <= stillCommands, "\(label): \(open.commands) engine commands in 10 s of a still screen (at most \(stillCommands))")
            }
            // Held: the passes of the main thread the inspector did work in, with the layout and drawing it caused
            // there. Said beside it: the longest of any pass, which a busy Mac lengthens with the inspector closed too.
            say(open.inspectorPass <= mainPass && open.longestApply <= applyBudget,
                String(format: "%@: Greenroom's main thread at most %.1f ms at a time where the inspector worked (its own part %.1f ms; at most %.0f); the longest pass of any kind %.1f ms",
                       label, open.inspectorPass, open.longestApply, mainPass, open.longestPass))
            say(open.cpu <= closed.cpu + cpuMore, String(format: "%@: Greenroom %.1f%% of a core (closed %.1f%%, at most %.0f more)", label, open.cpu, closed.cpu, cpuMore))
        }
        func finish() {
            print("inspector perf check: " + (failures == 0 ? "PASS" : "FAIL"))
            fflush(stdout)
            NSApp.terminate(nil)
        }

        /// The Compose layer on a still screen: the app draws nothing and is asked for no tree; what the inspector asks
        /// (`ui tree since=`) the engine answers "unchanged" from its counter, on its own thread.
        func holdStillCompose(_ open: Step) {
            say(open.appFrames == 0 && open.readings == 0,
                "still, Compose: the app drew \(open.appFrames) frames and gave \(open.readings) trees; the inspector's \(open.commands) questions were answered \"unchanged\" (\(open.unchanged)) without it")
            say(open.inspectorPass <= mainPass, String(format: "still, Compose: Greenroom's main thread at most %.1f ms at a time where the inspector worked", open.inspectorPass))
        }

        // The steps, one after another: a pause, then what to do.
        let compose = { wb.inspectorPane.composeOffered }
        var results: [String: Step] = [:]
        var steps: [(Double, (@escaping () -> Void) -> Void)] = []
        func step(_ wait: Double, _ f: @escaping () -> Void) { steps.append((wait, { done in f(); done() })) }
        func measured(_ wait: Double, _ label: String, _ seconds: Double, when: @escaping () -> Bool = { true }) {
            steps.append((wait, { done in
                guard when() else { return done() }
                measure(label, seconds) { results[label] = $0; done() }
            }))
        }
        measured(4, "still, inspector closed", 6)
        step(0) { wb.setInspecting(true) }
        measured(3, "still, inspector open", 10)
        step(0) { if let o = results["still, inspector open"], let c = results["still, inspector closed"] { hold("still", o, against: c, moving: false) }
                  if compose() { wb.inspectorPane.setLayer(.compose) } }
        measured(3, "still, inspector open on Compose", 10, when: compose)
        step(0) {
            if let o = results["still, inspector open on Compose"] { holdStillCompose(o) }
            wb.inspectorPane.setLayer(.accessibility)
            wb.setInspecting(false)
            // An apksim:// link opens a screen of the test app (`apksim://inspect?spin=1&tick=1`: 1,048 nodes, drawing
            // and recomposing every frame); anything else is a text to tap.
            sim.send(motion.hasPrefix("apksim://") ? "open \(motion)" : "tap-text \(motion)")
        }
        measured(3, "moving, inspector closed", 8)
        step(0) { wb.setInspecting(true) }
        measured(2, "moving, inspector open", 8)
        step(0) { wb.inspectorPane.setLayer(.views) }
        measured(2, "moving, inspector open on Views", 8)
        step(0) { if compose() { wb.inspectorPane.setLayer(.compose) } }
        measured(3, "moving, inspector open on Compose", 8, when: compose)
        step(0) { if compose() { wb.inspectorPane.sendUI("ui recompositions on") } }
        measured(3, "moving, Compose with names and counts on", 8, when: compose)
        step(0) {
            if compose() { wb.inspectorPane.sendUI("ui recompositions off"); wb.inspectorPane.sendUI("ui names off") }
            wb.inspectorPane.setLayer(.accessibility)
            wb.setInspecting(false)
        }
        measured(2, "moving, inspector closed again", 8)
        step(0) {
            guard let closed = results["moving, inspector closed"], let again = results["moving, inspector closed again"] else { return }
            var low = closed
            low.appFps = min(closed.appFps, again.appFps)
            low.onPace = min(closed.onPace, again.onPace)
            low.shownFps = min(closed.shownFps, again.shownFps)
            low.cpu = max(closed.cpu, again.cpu)
            for (label, key) in [("moving, Accessibility", "moving, inspector open"), ("moving, Views", "moving, inspector open on Views"),
                                 ("moving, Compose", "moving, inspector open on Compose"), ("moving, Compose, names and counts", "moving, Compose with names and counts on")] {
                if let open = results[key] { hold(label, open, against: low, moving: true) }
            }
            if results["moving, inspector open on Compose"] == nil { print("[greenroom] inspector-perf: the engine (\(Engine.shared.version)) has no ui commands: no Compose layer to measure") }
        }
        func run(_ k: Int) {
            guard k < steps.count else { return finish() }
            after(steps[k].0) { steps[k].1 { run(k + 1) } }
        }

        var waited = 0.0
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { timer in
            waited += 0.1
            guard sim.framesShown > 0 || waited > 120 else { return }
            timer.invalidate()
            run(0)
        }
    }
}

/// How long the main thread is busy at a time: the stretch from its run loop waking to its going back to sleep. A
/// pass longer than a frame of the window (8 ms at 120 Hz) is a frame the window could not draw on time.
final class MainThreadWatch {
    /// The watch a check started, told by the inspector when it applied a reading (the pass it did so in, with the
    /// layout and drawing that follow in it, is the inspector's).
    static var shared: MainThreadWatch?
    private var observer: CFRunLoopObserver?
    private var woke: CFTimeInterval?
    private var inspectorInPass = false
    private(set) var longest = 0.0
    private(set) var over8 = 0
    /// The longest pass in which the inspector applied a reading.
    private(set) var longestInspector = 0.0

    func markInspector() { inspectorInPass = true }

    func start() {
        guard observer == nil else { return }
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let o = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
            guard let self else { return }
            let now = CACurrentMediaTime()
            if activity == .afterWaiting { self.woke = now; return }
            guard let woke = self.woke else { return }
            let ms = (now - woke) * 1000
            if ms > self.longest { self.longest = ms }
            if ms > 8 { self.over8 += 1 }
            if self.inspectorInPass, ms > self.longestInspector { self.longestInspector = ms }
            self.inspectorInPass = false
            self.woke = nil
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        observer = o
        Self.shared = self
    }

    func reset() { longest = 0; over8 = 0; longestInspector = 0 }

    deinit { if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) } }
}
