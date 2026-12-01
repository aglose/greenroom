import AppKit

/// What the window's pictures cost: the graphics memory the system counts against the app, which is none of the
/// heap's, and the layers that hold a picture of their own.
enum Surfaces {
    /// The graphics memory counted against this process, in MB: what `footprint` prints as "Owned physical footprint
    /// (unmapped) (graphics)" and its IOSurface and IOAccelerator rows.
    static func graphicsMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.ledger_tag_graphics_footprint) / 1_048_576 : -1
    }

    /// Reads `graphicsMB` twenty times a second and keeps the most it was: the memory comes for about a second at
    /// a time, which a reading now and then misses.
    final class Watch {
        private let queue = DispatchQueue(label: "greenroom.surfaces.watch")
        private let timer: DispatchSourceTimer
        private var most = 0.0, least = Double.infinity

        init() {
            timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: 0.05)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let now = Surfaces.graphicsMB()
                self.most = max(self.most, now)
                self.least = min(self.least, now)
            }
            timer.resume()
        }

        deinit { timer.cancel() }

        /// The most it was since the last call, and starts over.
        func takePeak() -> Double { take().most }

        /// The most and the least it was since the last call, and starts over. The least is what is held all the
        /// while: what comes for a second when a slider is drawn is not in it.
        func take() -> (most: Double, least: Double) {
            queue.sync {
                let now = Surfaces.graphicsMB()
                let both = (max(most, now), min(least, now))
                most = 0
                least = .infinity
                return both
            }
        }
    }

    /// Tells every SwiftUI view in the app that the screens changed, as AppKit does when a display is plugged in,
    /// the Dock grows by an icon or the power state changes: each then draws itself again, the sliders and switches
    /// macOS draws through SwiftUI among them. The name is AppKit's own and not in its headers: a check may post
    /// it (and finds out with a slider of its own whether it still works); the app never does.
    static func sayTheScreensChanged() {
        NotificationCenter.default.post(name: Notification.Name("_NSHostingViewBaseGlobalEnvironmentDidChange"), object: nil)
    }

    /// The sliders and switches under `view`, each with the views it is in.
    static func knobs(under view: NSView) -> [(view: NSView, hidden: Bool, place: String)] {
        var out: [(NSView, Bool, String)] = []
        func walk(_ v: NSView) {
            if v is NSSlider || v is NSSwitch {
                var names: [String] = [], at: NSView? = v
                while let x = at, names.count < 8 { names.append(String(describing: type(of: x)) + (x.isHidden ? " (hidden)" : "")); at = x.superview }
                out.append((v, v.isHiddenOrHasHiddenAncestor, names.joined(separator: " in ")))
            }
            v.subviews.forEach(walk)
        }
        walk(view)
        return out
    }

    /// How many views Tab goes through from the window's first before it is back there, or nil when the chain ends
    /// at a view that leads nowhere (Tab then stays where it is) or goes round without coming back to the first.
    static func tabLoop(of window: NSWindow) -> Int? {
        guard let first = window.contentView else { return nil }
        var at = first.nextKeyView, count = 1
        while let view = at, count < 20_000 {
            if view === first { return count }
            at = view.nextKeyView
            count += 1
        }
        return nil
    }

    struct Row {
        var depth: Int
        var owner: String
        var kind: String
        var pixels: CGSize
        var contents: String
        var opaque: Bool
        var why: [String]
        var hidden: Bool
        /// What a picture of this size takes, at four bytes a pixel.
        var mb: Double { contents.isEmpty ? 0 : Double(pixels.width * pixels.height) * 4 / 1_048_576 }
    }

    /// Every layer of the window that holds a picture of its own, or that the system must draw apart before it can
    /// lay it on the window (a rounded clip, a mask, a blur, a shadow it has to work out).
    static func rows(of window: NSWindow) -> [Row] {
        guard var root = window.contentView?.superview?.layer ?? window.contentView?.layer else { return [] }
        while let up = root.superlayer { root = up }
        var out: [Row] = []
        func walk(_ layer: CALayer, _ depth: Int, _ owner: String, _ hidden: Bool) {
            let name = (layer.delegate as? NSView).map { String(describing: type(of: $0)) } ?? owner
            let hidden = hidden || layer.isHidden || layer.opacity == 0
            var why: [String] = []
            if layer.masksToBounds, layer.cornerRadius > 0 { why.append("rounded clip") }
            if layer.mask != nil { why.append("mask") }
            if layer.shouldRasterize { why.append("rasterized") }
            if layer.shadowOpacity > 0, layer.shadowPath == nil { why.append("shadow without a path") }
            if let f = layer.filters, !f.isEmpty { why.append("filters") }
            if let f = layer.backgroundFilters, !f.isEmpty { why.append("background filters") }
            if layer.compositingFilter != nil { why.append("compositing filter") }
            if layer.opacity < 1, layer.opacity > 0, !(layer.sublayers ?? []).isEmpty { why.append("group opacity") }
            var contents = ""
            var pixels = CGSize(width: layer.bounds.width * layer.contentsScale, height: layer.bounds.height * layer.contentsScale)
            if let c = layer.contents {
                contents = String(describing: type(of: c))
                if CFGetTypeID(c as CFTypeRef) == CGImage.typeID {
                    let image = c as! CGImage
                    contents = "CGImage"
                    pixels = CGSize(width: image.width, height: image.height)
                }
            }
            let kind = String(describing: type(of: layer))
            let plain = kind == "CALayer" || kind.hasSuffix("NSViewBackingLayer")
            if !contents.isEmpty || !why.isEmpty || !plain {
                out.append(Row(depth: depth, owner: name, kind: kind, pixels: pixels, contents: contents, opaque: layer.isOpaque, why: why, hidden: hidden))
            }
            for sub in layer.sublayers ?? [] { walk(sub, depth + 1, name, hidden) }
            if let mask = layer.mask { walk(mask, depth + 1, name + " (mask)", hidden) }
        }
        walk(root, 0, "window", false)
        return out
    }

    static func describe(_ row: Row) -> String {
        var parts = ["\(row.owner) \(row.kind) \(Int(row.pixels.width))x\(Int(row.pixels.height)) px"]
        if !row.contents.isEmpty { parts.append(String(format: "%@, %.2f MB", row.contents, row.mb)) }
        if row.opaque { parts.append("opaque") }
        parts += row.why
        if row.hidden { parts.append("hidden") }
        return String(repeating: " ", count: min(row.depth, 30)) + parts.joined(separator: ", ")
    }
}

/// `Greenroom --surface-check DIR`: holds the window's graphics memory to a number, in states the check makes itself
/// so that the answer does not depend on what else is on the screen.
///
/// The memory in question is not the window's own pictures (a bare window of the same size, measured here too, has
/// almost none): it is what macOS 26 takes, for about a second, each time it draws a slider or a switch (`WhileShown`
/// has the story). So the check asks: was any of it taken when the window first showed; is a slider or a switch
/// in the window while hidden; and, after each pane that has one was opened and closed, is any taken when the
/// system says the screens changed (the check says so itself, and first proves with a hidden slider of its own
/// that saying so is answered), and does Tab still come round the window. It prints `[greenroom] surface: ok|FAIL|note ...` a step and ends `surface check:
/// PASS|FAIL`; DIR gets `layers.txt` (every layer with a picture of its own or drawn apart) and a still of each
/// state. Run it with `--background --agent-check` and `GREENROOM_STATE` set to an empty folder.
enum SurfaceCheck {
    /// The graphics memory the window may hold at a step, in MB: 0 to 4 here; one slider drawn is 108 to 116.
    static let graphicsBudgetMB = 20.0
    /// Kept from launch: the first reading must be before the window's first picture.
    private static var watch: Surfaces.Watch?

    static func runIfAsked(_ app: AppDelegate) {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--surface-check"), i + 1 < args.count else { return }
        guard Engine.agentCheck, ProcessInfo.processInfo.environment["GREENROOM_STATE"]?.hasPrefix("/") == true else {
            print("surface check: run it with --agent-check and GREENROOM_STATE set to an empty folder, never on your own state")
            exit(2)
        }
        let dir = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let watch = Surfaces.Watch()
        Self.watch = watch
        let wb = app.workbench!
        let window = wb.window
        window.setContentSize(NSSize(width: 1440, height: 900))
        var failures = 0
        func say(_ ok: Bool?, _ what: String) {
            if ok == false { failures += 1 }
            print("[greenroom] surface: " + (ok == nil ? "note " : ok! ? "ok   " : "FAIL ") + what)
            fflush(stdout)
        }
        func after(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        func mb(_ v: Double) -> String { String(format: "%.0f MB", v) }
        let budget = graphicsBudgetMB
        /// Whether this macOS draws a slider the costly way, and answers the change of screens the check makes up.
        var answered = false

        /// Says the screens changed, waits out the second the memory would be held, and reports the most it was.
        func change(_ label: String, then: @escaping () -> Void) {
            _ = watch.takePeak()
            Surfaces.sayTheScreensChanged()
            after(2.5) {
                let peak = watch.takePeak()
                if answered { say(peak <= budget, "\(label): the screens change, graphics memory \(mb(peak)) at most (\(mb(budget)) allowed)") }
                else { say(nil, "\(label): graphics memory \(mb(peak)) at most, which proves nothing on this macOS") }
                then()
            }
        }

        /// Opens something that has a slider or a switch, takes a still, closes it, and asks again.
        func visit(_ name: String, open: @escaping () -> Void, close: @escaping () -> Void, then: @escaping () -> Void) {
            _ = watch.takePeak()
            open()
            after(2.5) {
                say(nil, "\(name) open: graphics memory \(mb(watch.takePeak())) for a moment")
                app.captureWindow(to: dir.appendingPathComponent(name.replacingOccurrences(of: " ", with: "-") + ".png"))
                close()
                after(2.5) {
                    // A view taken out of the window takes its link in Tab's chain with it (WhileShown mends it).
                    let round = Surfaces.tabLoop(of: window)
                    say(round != nil, "\(name) opened and closed: Tab still comes round the window" + (round.map { " (\($0) views)" } ?? ": the chain ends"))
                    change("\(name) opened and closed", then: then)
                }
            }
        }

        func connectStage(_ v: NSView) -> ConnectStage? { (v as? ConnectStage) ?? v.subviews.lazy.compactMap(connectStage).first }

        /// 4. In front, ordered out, and beside a bare window of the same size: what the window holds when still.
        func visibility() {
            window.orderFrontRegardless()
            after(2.5) {
                _ = watch.takePeak()
                after(1.5) {
                    let front = watch.takePeak()
                    let seen = window.occlusionState.contains(.visible)
                    say(front <= budget, "in front and still" + (seen ? "" : " (not on screen: locked, or covered all the same)") + ": graphics memory \(mb(front)) (\(mb(budget)) allowed)")
                    window.orderOut(nil)
                    after(2.5) {
                        _ = watch.takePeak()
                        after(1.5) {
                            let out = watch.takePeak()
                            say(out <= budget, "ordered out: graphics memory \(mb(out)) (\(mb(budget)) allowed)")
                            let bare = NSWindow(contentRect: window.contentRect(forFrameRect: window.frame), styleMask: window.styleMask, backing: .buffered, defer: false)
                            bare.isReleasedWhenClosed = false
                            let fill = NSView()
                            fill.wantsLayer = true
                            fill.layer?.backgroundColor = Design.stage.cgColor
                            bare.contentView = fill
                            bare.orderFrontRegardless()
                            after(2.5) {
                                say(nil, "a bare window of the same size, one layer in it: graphics memory \(mb(watch.takePeak())) at most")
                                bare.close()
                                print("surface check: " + (failures == 0 ? "PASS" : "FAIL"))
                                fflush(stdout)
                                // The app quits in its own way; the answer is the exit status all the same.
                                if failures > 0 { atexit { _exit(1) } }
                                NSApp.terminate(nil)
                            }
                        }
                    }
                }
            }
        }

        after(3) {
            // 1. Before anyone opened a pane.
            let first = watch.takePeak()
            say(first <= budget, "the window's first picture: graphics memory \(mb(first)) at most (\(mb(budget)) allowed)")
            let frame = window.contentView?.superview ?? window.contentView!
            let hidden = Surfaces.knobs(under: frame).filter(\.hidden)
            say(hidden.isEmpty, "\(hidden.count) sliders or switches in the window while hidden" + (hidden.isEmpty ? "" : ": " + hidden.prefix(6).map(\.place).joined(separator: "; ")))
            let rows = Surfaces.rows(of: window)
            try? rows.map(Surfaces.describe).joined(separator: "\n").write(to: dir.appendingPathComponent("layers.txt"), atomically: true, encoding: .utf8)
            let own = rows.filter { !$0.contents.isEmpty && !$0.hidden }.sorted { $0.mb > $1.mb }
            say(nil, String(format: "%d layers shown hold a picture of their own, %.1f MB in all; the largest: %@", own.count, own.reduce(0) { $0 + $1.mb },
                            own.prefix(3).map { String(format: "%@ %dx%d px %.1f MB", $0.owner, Int($0.pixels.width), Int($0.pixels.height), $0.mb) }.joined(separator: ", ")))
            app.captureWindow(to: dir.appendingPathComponent("window.png"))

            // 2. A slider of the check's own, hidden: what one costs here, and whether a made-up change is answered.
            let probe = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
            probe.frame = NSRect(x: 0, y: 0, width: 120, height: 20)
            probe.isHidden = true
            window.contentView?.addSubview(probe)
            after(2.5) {
                let drawn = watch.takePeak()
                Surfaces.sayTheScreensChanged()
                after(2.5) {
                    let again = watch.takePeak()
                    probe.removeFromSuperview()
                    answered = drawn > budget && again > budget
                    say(nil, "a hidden slider put in the window: \(mb(drawn)) for a moment, and \(mb(again)) again when the screens change"
                        + (answered ? "" : ": this macOS does not draw a slider that way, so the steps below prove nothing here"))
                    after(2.5) {
                        // 3. The window as it opened, then after each thing that has a slider or a switch.
                        change("nothing opened") {
                            visit("device pane", open: { wb.setShowingDevice(true) }, close: { wb.setShowingDevice(false) }) {
                                visit("screenshot tests", open: { wb.toggleSnapshots(nil) }, close: { wb.toggleSnapshots(nil) }) {
                                    visit("screen map", open: { wb.toggleMap(nil) }, close: { wb.toggleMap(nil) }) {
                                        // Its switch is on the last step: on the first there is none to draw.
                                        visit("connect screen", open: { wb.connectAgents(nil); connectStage(frame)?.flow.step = ConnectFlow.steps }, close: { connectStage(frame)?.cancelOperation(nil) }) {
                                            visit("settings", open: { SettingsWindow.shared.show(tab: .general, activate: false) }, close: { SettingsWindow.shared.window?.close() }) {
                                                // Asked again now that the panes are built: before any was, none could be found.
                                                let left = Surfaces.knobs(under: frame).filter(\.hidden)
                                                say(left.isEmpty, "\(left.count) sliders or switches in the window while hidden, after each was opened and closed" + (left.isEmpty ? "" : ": " + left.prefix(6).map(\.place).joined(separator: "; ")))
                                                visibility()
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
