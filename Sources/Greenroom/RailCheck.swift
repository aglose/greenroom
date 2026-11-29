import AppKit

extension AppDelegate {
    /// `Greenroom --agent-check --rail-check DIR [APK]` with `GREENROOM_STATE` set: presses every button of the right
    /// rail (Inspect, Verify, Dock) twice, at several window sizes, with the library shown and folded away. A press
    /// may open a pane, a sheet or the dock; it must never move or resize the window, fold or squeeze the library,
    /// or take the top bar or the rail away. Prints one `[greenroom] rail:` line per press, `FAIL` where a rule does
    /// not hold, and captures the window after each first press.
    func railCheckIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--rail-check"), i + 1 < args.count else { return }
        guard Engine.agentCheck, ProcessInfo.processInfo.environment["GREENROOM_STATE"]?.hasPrefix("/") == true else {
            print("[greenroom] rail: FAIL run it with --agent-check and GREENROOM_STATE, not on the person's own state")
            exit(1)
        }
        let dir = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let wb = workbench!
        let w = wb.window
        w.setFrameAutosaveName("")   // the sizes tried here are not the person's
        if i + 2 < args.count, !args[i + 2].hasPrefix("--") { wb.open(URL(fileURLWithPath: args[i + 2]), remember: false) }
        let parts = wb.chromeForCheck
        let ids = parts.order
        var failures = 0

        func r(_ rect: CGRect) -> String { "\(Int(rect.minX.rounded())),\(Int(rect.minY.rounded())) \(Int(rect.width.rounded()))x\(Int(rect.height.rounded()))" }
        /// What a press must leave alone.
        struct Shape: Equatable {
            var window: CGRect, sidebarFolded: Bool, sidebarWidth: CGFloat, header: CGRect, rail: CGRect
        }
        func shape() -> Shape {
            w.contentView!.layoutSubtreeIfNeeded()
            let side = parts.sidebar
            return Shape(window: w.frame, sidebarFolded: side.isCollapsed, sidebarWidth: side.isCollapsed ? 0 : side.viewController.view.frame.width.rounded(),
                         header: parts.header.convert(parts.header.bounds, to: nil).integral, rail: parts.rail.convert(parts.rail.bounds, to: nil).integral)
        }
        /// The view a click at the middle of `v` lands on is `v` (or inside it): nothing lies over it.
        func reachable(_ v: NSView) -> Bool {
            guard !v.isHiddenOrHasHiddenAncestor, let content = w.contentView, let top = content.superview else { return false }
            let p = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
            guard content.bounds.contains(content.convert(p, from: nil)), let hit = top.hitTest(top.convert(p, from: nil)) else { return false }
            return hit === v || hit.isDescendant(of: v)
        }
        func problems(_ before: Shape, _ after: Shape, button: GlassButton) -> [String] {
            var out: [String] = []
            if after.window != before.window { out.append("window \(r(before.window)) -> \(r(after.window))") }
            if after.sidebarFolded != before.sidebarFolded { out.append("library \(after.sidebarFolded ? "folded away" : "unfolded")") }
            else if after.sidebarWidth != before.sidebarWidth { out.append("library width \(Int(before.sidebarWidth)) -> \(Int(after.sidebarWidth))") }
            if after.rail != before.rail { out.append("rail \(r(before.rail)) -> \(r(after.rail))") }
            if after.header != before.header { out.append("top bar \(r(before.header)) -> \(r(after.header))") }
            if !reachable(button) { out.append("its own button is covered or hidden") }
            let screen = w.contentView!.convert(w.contentView!.bounds, to: nil)
            if !screen.contains(after.rail) { out.append("rail outside the window \(r(after.rail))") }
            if !screen.contains(after.header) { out.append("top bar outside the window \(r(after.header))") }
            return out
        }

        struct Scene { let size: NSSize; let folded: Bool }
        let min = w.contentMinSize
        var scenes: [Scene] = []
        for size in [NSSize(width: 1440, height: 900), NSSize(width: 1100, height: 700), min] {
            for folded in [false, true] { scenes.append(Scene(size: size, folded: folded)) }
        }
        var steps: [() -> Void] = []
        func after(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        func next() {
            guard !steps.isEmpty else {
                print("[greenroom] rail: \(failures == 0 ? "PASS" : "FAIL \(failures)")")
                NSApp.terminate(nil)
                return
            }
            steps.removeFirst()()
        }
        for (n, scene) in scenes.enumerated() {
            let name = "\(Int(scene.size.width))x\(Int(scene.size.height)) library \(scene.folded ? "folded" : "shown")"
            steps.append {
                parts.sidebar.isCollapsed = scene.folded
                var f = w.frameRect(forContentRect: NSRect(origin: .zero, size: scene.size))
                f.origin = NSPoint(x: 80, y: (w.screen?.visibleFrame.maxY ?? 900) - f.height - 40)
                w.setFrame(f, display: true)
                after(1.0) {
                    let s = shape()
                    print("[greenroom] rail: scene \(name): window \(r(s.window)) library \(Int(s.sidebarWidth)) rail \(r(s.rail)) top bar \(r(s.header))")
                    next()
                }
            }
            for id in ids {
                guard let button = parts.buttons[id] else { continue }
                steps.append {
                    let before = shape()
                    let on = button.isOn
                    button.performClick(nil)
                    after(0.9) {
                        let opened = shape()
                        var bad = problems(before, opened, button: button)
                        if opened.window.size != before.window.size {   // what on the stage asks for the width

                            func dump(_ v: NSView, _ depth: Int) {
                                let f = v.fittingSize.width
                                guard f > 300, depth < 7 else { return }
                                print("[greenroom] rail:   wants " + String(repeating: "  ", count: depth) + "\(type(of: v)) fitting \(Int(f)) width \(Int(v.frame.width)) hidden \(v.isHidden)")
                                for c in v.subviews { dump(c, depth + 1) }
                            }
                            for v in wb.stage.superview!.subviews { dump(v, 0) }
                        }
                        self.captureWindow(to: dir.appendingPathComponent("\(n + 1)-\(id).png"))
                        let nowOn = button.isOn
                        button.performClick(nil)
                        after(0.9) {
                            let closed = shape()
                            bad += problems(before, closed, button: button).map { "after the second press: " + $0 }
                            if button.isOn != on { bad.append("a second press did not put it back (\(on ? "on" : "off") -> \(button.isOn ? "on" : "off"))") }
                            if !bad.isEmpty { failures += 1 }
                            print("[greenroom] rail: \(bad.isEmpty ? "ok" : "FAIL") \(name): \(id) \(on ? "on" : "off") -> \(nowOn ? "on" : "off") -> \(button.isOn ? "on" : "off")"
                                  + (bad.isEmpty ? "" : ": " + bad.joined(separator: "; ")))
                            next()
                        }
                    }
                }
            }
        }
        // A hang must not hold the check for ever.
        after(600) { print("[greenroom] rail: FAIL timed out"); NSApp.terminate(nil) }
        after(i + 2 < args.count ? 12 : 3) { next() }
    }
}
