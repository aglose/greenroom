import AppKit

extension AppDelegate {
    /// `Greenroom --bars-check DIR APK`: opens the app and checks what SystemBars.swift draws over it: the status bar and
    /// the gesture handle as the engine says them, a bar the `bars` command takes away, Back by a swipe in from the
    /// screen's left edge, the cover of an app that went to the background that way, and a click that brings it back.
    /// Captures the window with the bars, and with the cover, in DIR. Prints one `[greenroom] bars:` line per step and
    /// exits 1 when one failed.
    func barsCheckIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--bars-check"), i + 2 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        workbench.window.setContentSize(NSSize(width: 1300, height: 900))
        workbench.window.center()
        guard let sim = workbench.open(URL(fileURLWithPath: args[i + 2]), remember: false) else {
            print("[greenroom] bars: FAIL the app did not open")
            exit(1)
        }
        var failed = 0
        func step(_ ok: Bool, _ what: String) {
            if !ok { failed += 1 }
            print("[greenroom] bars: \(ok ? "ok" : "FAIL") \(what)")
        }
        func until(_ seconds: Double, _ condition: @escaping () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !condition() {
                if Date() > end { return false }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return true
        }
        func capture(_ name: String) async {
            await withCheckedContinuation { done in captureWindow(to: dir.appendingPathComponent(name)) { done.resume() } }
        }
        func view() -> SimulatorView? {
            func find(_ v: NSView) -> SimulatorView? {
                if let s = v as? SimulatorView, s.simulator === sim { return s }
                for sub in v.subviews { if let s = find(sub) { return s } }
                return nil
            }
            return workbench.window.contentView.flatMap(find)
        }
        /// A press, a drag and a release through the view's own handlers, at fractions of the screen.
        func drag(_ v: SimulatorView, from a: CGPoint, to b: CGPoint) {
            let r = v.pictureFrame
            func event(_ type: NSEvent.EventType, _ f: CGPoint) -> NSEvent {
                let p = v.convert(CGPoint(x: r.minX + f.x * r.width, y: r.minY + f.y * r.height), to: nil)
                return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: v.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            v.mouseDown(with: event(.leftMouseDown, a))
            for k in 1...6 {
                let t = CGFloat(k) / 6
                v.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)))
            }
            v.mouseUp(with: event(.leftMouseUp, b))
        }
        Task { @MainActor in
            step(await until(120) { sim.framesShown > 0 }, "the app drew its first frame")
            step(await until(10) { (sim.bars?.status ?? 0) > 0 && (sim.bars?.nav ?? 0) > 0 },
                 "the engine said its bars: \(sim.bars.map { "status \($0.status) px, nav \($0.nav) px" } ?? "none")")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await capture("1-bars.png")
            sim.send("bars status off")
            step(await until(5) { sim.bars?.status == 0 && (sim.bars?.nav ?? 0) > 0 }, "bars status off takes the status bar away and leaves the handle")
            sim.send("bars status on")
            step(await until(5) { (sim.bars?.status ?? 0) > 0 }, "bars status on brings it back")
            guard let v = view() else {
                step(false, "the simulator's view is on the stage")
                exit(1)
            }
            // A swipe in from the left edge is Back: on the app's root screen it goes to the background.
            drag(v, from: CGPoint(x: 0.01, y: 0.5), to: CGPoint(x: 0.3, y: 0.52))
            step(await until(5) { sim.bars?.background == true }, "a swipe in from the left edge is Back, and the app went to the background")
            try? await Task.sleep(nanoseconds: 500_000_000)
            await capture("2-background.png")
            // A click on the cover brings it back.
            drag(v, from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.5, y: 0.5))
            step(await until(5) { sim.bars?.background == false }, "a click on the cover brings the app back")
            // A drag from the edge that goes down is the app's, not Back.
            drag(v, from: CGPoint(x: 0.01, y: 0.3), to: CGPoint(x: 0.02, y: 0.6))
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            step(sim.bars?.background == false, "a drag down from the edge is not Back")
            print("[greenroom] bars: \(failed == 0 ? "PASS" : "FAIL \(failed)")")
            exit(failed == 0 ? 0 : 1)
        }
    }
}
