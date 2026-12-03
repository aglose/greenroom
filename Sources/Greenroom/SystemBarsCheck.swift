import AppKit

extension AppDelegate {
    /// `Greenroom --bars-check DIR APK`: opens the app and checks what SystemBars.swift draws over it: the status bar and
    /// the gesture handle as the engine says them, a bar the `bars` command takes away, Back by a swipe in from the
    /// screen's left edge, the cover of an app that went to the background that way, and a click that brings it back.
    /// Then turns each bar's drawing off in Settings > General and on again. From apksim 0.80.0: the swipe is predictive
    /// back (`backgesture start`, progress, then commit, or cancel when it comes back to the edge), three-button
    /// navigation draws its buttons and its Home acts, and the app's notifications show: a heads-up for an urgent one,
    /// icons in the status bar, and the shade (from the status bar) with its quick settings, actions and dismissal.
    /// Captures the window with the bars, with the cover, with both bars off, with three buttons, with a heads-up and
    /// with the shade, and the Settings window, in DIR. Prints one `[greenroom] bars:` line per step and exits 1 when one
    /// failed.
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
        func captureOther(_ w: NSWindow, to file: URL) {
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
                  let image = unsafeBitCast(sym, to: Capture.self)(.null, 8, UInt32(w.windowNumber), 9)?.takeRetainedValue() else { return }
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
        }
        func view() -> SimulatorView? {
            func find(_ v: NSView) -> SimulatorView? {
                if let s = v as? SimulatorView, s.simulator === sim { return s }
                for sub in v.subviews { if let s = find(sub) { return s } }
                return nil
            }
            return workbench.window.contentView.flatMap(find)
        }
        /// The commands sent to the engine meanwhile, as `onSent` hears them (a device several apps share hears them too).
        var sent: [String] = []
        let heard = sim.onSent
        sim.onSent = { c in sent.append(c); heard?(c) }
        /// A command's answer.
        func ask(_ command: String) async -> String {
            await withCheckedContinuation { done in sim.send(command) { done.resume(returning: $0) } }
        }
        /// A press, a drag through `via` and a release, through the view's own handlers, at fractions of the screen.
        func drag(_ v: SimulatorView, from a: CGPoint, via: [CGPoint] = [], to b: CGPoint) async {
            let r = v.pictureFrame
            func event(_ type: NSEvent.EventType, _ f: CGPoint) -> NSEvent {
                let p = v.convert(CGPoint(x: r.minX + f.x * r.width, y: r.minY + f.y * r.height), to: nil)
                return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: v.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            v.mouseDown(with: event(.leftMouseDown, a))
            var from = a
            for to in via + [b] {
                for k in 1...6 {
                    let t = CGFloat(k) / 6
                    v.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)))
                    // As a pointer moves: the engine's answers come in between (where Back goes), and the swipe's
                    // progress is sent at most every 8 ms.
                    try? await Task.sleep(nanoseconds: 12_000_000)
                }
                from = to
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
            // A swipe that comes back to the edge is no Back: the app is told the swipe was cancelled.
            sent = []
            await drag(v, from: CGPoint(x: 0.01, y: 0.5), via: [CGPoint(x: 0.3, y: 0.5)], to: CGPoint(x: 0.015, y: 0.5))
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            step(sent.contains { $0.hasPrefix("backgesture start ") } && sent.contains("backgesture cancel") && !sent.contains("backgesture commit")
                    && sim.bars?.background == false, "a swipe brought back to the edge is cancelled, not Back: \(Set(sent.map { $0.split(separator: " ").prefix(2).joined(separator: " ") }).sorted())")
            // A swipe in from the left edge is Back: on the app's root screen it goes to the background.
            sent = []
            await drag(v, from: CGPoint(x: 0.01, y: 0.5), to: CGPoint(x: 0.3, y: 0.52))
            step(await until(5) { sim.bars?.background == true }, "a swipe in from the left edge is Back, and the app went to the background")
            step(sent.contains { $0.hasPrefix("backgesture start ") } && sent.contains { $0.hasPrefix("backgesture progress ") } && sent.contains("backgesture commit"),
                 "... a predictive one: the app was told of the swipe as it went, then Back (\(sent.filter { $0.hasPrefix("backgesture") }.count) backgesture commands)")
            let started = await ask("backgesture start 10 900 left")
            _ = await ask("backgesture cancel")
            step(started.contains("target="), "the engine answers where Back goes: \(started)")
            try? await Task.sleep(nanoseconds: 500_000_000)
            await capture("2-background.png")
            // A click on the cover brings it back.
            await drag(v, from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.5, y: 0.5))
            step(await until(5) { sim.bars?.background == false }, "a click on the cover brings the app back")
            // Settings > General can take either bar's drawing away, and give it back.
            SystemBarsShown.status = false
            v.layoutSubtreeIfNeeded()
            step(!v.barsDrawn.status && v.barsDrawn.handle, "Settings' Show the status bar, off: the status bar is not drawn, the handle is")
            SystemBarsShown.nav = false
            v.layoutSubtreeIfNeeded()
            step(!v.barsDrawn.status && !v.barsDrawn.handle, "Show the gesture bar, off: neither is drawn")
            SettingsWindow.shared.show(tab: .general, activate: false)
            SettingsWindow.shared.window?.setContentSize(NSSize(width: 760, height: 1000))   // both switches in the picture
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await capture("3-bars-off.png")
            if let w = SettingsWindow.shared.window { captureOther(w, to: dir.appendingPathComponent("4-settings.png")) }
            SettingsWindow.shared.window?.close()
            SystemBarsShown.status = true
            SystemBarsShown.nav = true
            v.layoutSubtreeIfNeeded()
            step(v.barsDrawn.status && v.barsDrawn.handle, "both on again: both are drawn")
            // A drag from the edge that goes down is the app's, not Back.
            await drag(v, from: CGPoint(x: 0.01, y: 0.3), to: CGPoint(x: 0.02, y: 0.6))
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            step(sim.bars?.background == false, "a drag down from the edge is not Back")

            // Three-button navigation (apksim 0.80.0): a 48 dp bar, its buttons drawn in place of the handle.
            sim.send("bars nav buttons")
            step(await until(5) { sim.bars?.buttons == true && (sim.bars?.nav ?? 0) > (sim.bars?.status ?? 0) },
                 "bars nav buttons: three-button navigation, a \(sim.bars?.nav ?? 0) px bar (the status bar is \(sim.bars?.status ?? 0) px)")
            v.layoutSubtreeIfNeeded()
            step(v.barsButtonsDrawn && !v.barsDrawn.handle, "Back, Home and Recents are drawn, the handle is not")
            try? await Task.sleep(nanoseconds: 800_000_000)
            await capture("5-buttons.png")
            // With buttons there is no Back gesture: a swipe in from the edge is the app's.
            await drag(v, from: CGPoint(x: 0.01, y: 0.5), to: CGPoint(x: 0.3, y: 0.52))
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            step(sim.bars?.background == false, "with three buttons, a swipe in from the edge is not Back")
            // Home: the app goes to the background (and the device's home screen shows).
            let barY = 1 - CGFloat(sim.bars?.nav ?? 0) / max(sim.deviceSize.height, 1) / 2
            await drag(v, from: CGPoint(x: 0.5, y: barY), to: CGPoint(x: 0.5, y: barY))
            step(await until(5) { sim.bars?.background == true }, "a click on the Home button sends the app to the background")
            sim.send("resume")
            step(await until(5) { sim.bars?.background == false }, "and it comes back")
            // Home made it a device of its one app (Workbench `home`), which listens to what it is sent: so does this.
            let device = sim.onSent
            sim.onSent = { c in sent.append(c); device?(c) }
            try? await Task.sleep(nanoseconds: 800_000_000)
            sim.send("bars nav gesture")
            step(await until(5) { sim.bars?.buttons == false && (sim.bars?.nav ?? 0) > 0 }, "bars nav gesture: the handle again")

            // Notifications (apksim 0.80.0, `notifications watch` and `shell`): the test app posts one per kind.
            _ = await ask("permission grant android.permission.POST_NOTIFICATIONS")
            sim.send("open apksim://notify?kind=urgent")
            step(await until(10) { v.headsUpShown != nil }, "an urgent notification pops up as a heads-up: \(v.headsUpShown?.notification.title ?? "none")")
            v.layoutSubtreeIfNeeded()
            step(v.barsIconsDrawn == 1, "its icon is in the status bar (\(v.barsIconsDrawn))")
            try? await Task.sleep(nanoseconds: 600_000_000)
            await capture("6-heads-up.png")
            sim.send("open apksim://notify?kind=progress")
            sim.send("open apksim://notify?kind=ongoing")
            step(await until(10) { sim.notifications.count == 3 }, "three notifications: \(sim.notifications.map(\.title))")
            let progress = sim.notifications.first { $0.title == "Downloading maps" }
            step(progress?.progress == 0.4 && progress?.actions == ["Pause", "Cancel"] && sim.notifications.first { $0.title == "Trip in progress" }?.ongoing == true,
                 "with their progress, actions and whether they can be dismissed")
            // A click on the status bar brings the shade down.
            v.headsUpShown?.dismiss()
            await drag(v, from: CGPoint(x: 0.5, y: 0.01), to: CGPoint(x: 0.5, y: 0.01))
            step(v.shadeShown != nil, "a click on the status bar brings the shade down")
            step(await until(5) { v.shadeShown?.tilesOn.contains(.wifi) == true }, "its quick settings are read from the engine: \(v.shadeShown?.tilesOn.map(\.rawValue) ?? [])")
            try? await Task.sleep(nanoseconds: 800_000_000)
            v.layoutSubtreeIfNeeded()
            step(v.shadeShown?.shownTitles.count == 3, "it lists them: \(v.shadeShown?.shownTitles ?? [])")
            await capture("7-shade.png")
            // A tile is the engine's own setting: dark theme reaches the app.
            v.shadeShown?.onTile?(.dark, true)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let night = await ask("config")
            step(QuickSettings.read(wifi: "", bluetooth: "", config: night, dnd: false).dark && v.shadeShown?.tilesOn.contains(.dark) == true,
                 "the Dark theme tile turns the app dark")
            try? await Task.sleep(nanoseconds: 600_000_000)
            await capture("8-shade-dark.png")
            v.shadeShown?.onTile?(.dark, false)
            // An action button, and dismissal: an ongoing one stays.
            sent = []
            if let n = progress { v.shadeShown?.onAction?(n, 0) }
            step(sent.contains { $0.hasPrefix("notifications action b64:") && $0.hasSuffix(" 1") }, "an action button sends the notification's action")
            if let ongoing = sim.notifications.first(where: { $0.ongoing }) { v.shadeShown?.onDismiss?(ongoing) }
            if let urgent = sim.notifications.first(where: { $0.title == "Gate change" }) { v.shadeShown?.onDismiss?(urgent) }
            step(await until(5) { !sim.notifications.contains { $0.title == "Gate change" } }, "✕ dismisses one")
            step(sim.notifications.contains { $0.ongoing }, "an ongoing one cannot be dismissed")
            // A click on a notification opens it, and the shade goes.
            if let n = sim.notifications.first(where: { $0.title == "Downloading maps" }) { v.shadeShown?.onOpen?(n) }
            step(v.shadeShown == nil, "a click on a notification opens it and puts the shade away")
            sim.send("notifications clear")
            step(await until(5) { sim.notifications.isEmpty && v.barsIconsDrawn == 0 }, "cleared, no icon is left in the status bar")
            print("[greenroom] bars: \(failed == 0 ? "PASS" : "FAIL \(failed)")")
            exit(failed == 0 ? 0 : 1)
        }
    }
}
