import AppKit

/// A check's picture of the window drawn by the app itself, for when the screen is locked and the window server gives
/// no picture of the window (CGWindowListCreateImage answers a blank one). Core Animation's own drawing of the window's
/// layers, which the checks used before, came out mostly white; each cause and what is done about it:
/// - A group of layers drawn at once off screen cleared what was under it (the inspector pane was a hole). The tree is
///   walked instead: a layer with nothing in it (a text, a shape, a picture) is drawn by Core Animation alone, one with
///   layers in it by hand around them (its colour, rounded corners, clipping, border).
/// - The glass panes: an NSVisualEffectView, or macOS 26's glass views, blur what is behind them through a layer of the
///   window server's, which comes out white. Their own layers are hidden for the picture and each filled with the
///   colour it shows.
/// - A colour made of a picture (the stage's dot grid) fills white: the stage's own colour for the picture. Grey
///   colours (`NSColor(white:)`) are converted to sRGB, and layers marked opaque are not, for the picture.
/// - The device's picture is a video layer (AVSampleBufferDisplayLayer), which draws nothing. The engine's own
///   screenshot of the same moment (`shot`) is drawn in its place, and what lies over the picture (the inspector's
///   outline, hover and recomposing boxes, a comparison's boxes, an agent's marks) drawn again on top of it.
/// - A pane slides in with an animation that goes with the display's ticks, and there are none: `Design.stillForChecks`.
/// Checks only: the person's window is never drawn this way.
enum OffscreenCapture {
    /// What a glass pane shows over the dark stage (`.hudWindow`, dark): measured off a capture of the window.
    static let glassFill = NSColor(srgbRed: 0.145, green: 0.15, blue: 0.165, alpha: 0.97).cgColor

    /// Asks each running simulator on the stage for its screenshot, then draws the window with them into `file`.
    static func capture(_ window: NSWindow, devices: [SimulatorView], to file: URL, then: @escaping () -> Void) {
        let running = devices.filter { $0.simulator?.state == .running }
        guard !running.isEmpty else { draw(window, devices: [], to: file); return then() }
        var shots: [ObjectIdentifier: CGImage] = [:]
        let group = DispatchGroup()
        for v in running {
            guard let sim = v.simulator else { continue }
            let path = file.deletingLastPathComponent().appendingPathComponent(".shot-\(UUID().uuidString.prefix(8)).png")
            group.enter()
            sim.send("shot \(path.path)") { _ in
                if let data = try? Data(contentsOf: path), let rep = NSBitmapImageRep(data: data), let image = rep.cgImage { shots[ObjectIdentifier(v)] = image }
                try? FileManager.default.removeItem(at: path)
                group.leave()
            }
        }
        group.notify(queue: .main) {
            draw(window, devices: running.map { ($0, shots[ObjectIdentifier($0)]) }, to: file)
            then()
        }
    }

    /// Draws the window's content into `file` now, each device's picture from its screenshot.
    static func draw(_ window: NSWindow, devices: [(SimulatorView, CGImage?)], to file: URL) {
        guard let view = window.contentView, let root = view.layer else { return }
        view.layoutSubtreeIfNeeded()
        let scale = window.backingScaleFactor
        let w = Int(view.bounds.width * scale), h = Int(view.bounds.height * scale)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.setFillColor(Design.stage.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)

        // The glass panes: their own layers (the blur, its tint) hidden, the pane filled instead.
        var hidden: [(CALayer, Bool)] = []
        var filled: [(CALayer, CGColor?)] = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for ev in effectViews(in: view) {
            guard let l = ev.layer else { continue }
            let own = Set(ev.subviews.compactMap { $0.layer.map(ObjectIdentifier.init) })
            for sub in l.sublayers ?? [] where !own.contains(ObjectIdentifier(sub)) {
                hidden.append((sub, sub.isHidden))
                sub.isHidden = true
            }
            filled.append((l, l.backgroundColor))
            l.backgroundColor = glassFill
        }
        var recoloured: [() -> Void] = []
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        func rgb(_ c: CGColor?) -> CGColor? {
            guard let c, c.pattern == nil, c.colorSpace?.model != .rgb else { return nil }
            return c.converted(to: srgb, intent: .defaultIntent, options: nil)
        }
        func patterns(_ l: CALayer) {
            // A layer marked opaque with no colour of its own (a scroll view's) is drawn off screen by copying a clear
            // background over what is under it: the picture had holes where the panes are.
            if l.isOpaque { l.isOpaque = false; recoloured.append { l.isOpaque = true } }
            if let c = l.backgroundColor, c.pattern != nil { filled.append((l, c)); l.backgroundColor = Design.stage.cgColor }
            if let was = l.backgroundColor, let now = rgb(was) { l.backgroundColor = now; recoloured.append { l.backgroundColor = was } }
            if let was = l.borderColor, let now = rgb(was) { l.borderColor = now; recoloured.append { l.borderColor = was } }
            if let shape = l as? CAShapeLayer {
                if let was = shape.fillColor, let now = rgb(was) { shape.fillColor = now; recoloured.append { shape.fillColor = was } }
                if let was = shape.strokeColor, let now = rgb(was) { shape.strokeColor = now; recoloured.append { shape.strokeColor = was } }
            }
            for sub in l.sublayers ?? [] { patterns(sub) }
        }
        patterns(root)
        for (v, _) in devices { v.offscreenHide(body: false) }
        CATransaction.commit()
        // Layer by layer: Core Animation's drawing of a whole group off screen cleared what was under it (the inspector
        // pane came out as a hole), while each layer alone draws right.
        view.effectiveAppearance.performAsCurrentDrawingAppearance { walk(root, root: root, in: ctx) }

        // Each device: its screenshot in the picture's place, then what is over the picture, drawn again on top.
        for (v, shot) in devices {
            let (r, radius) = v.offscreenPicture
            let inWindow = v.convert(r, to: view)
            if let shot {
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: inWindow, cornerWidth: min(radius, inWindow.width / 2), cornerHeight: min(radius, inWindow.height / 2), transform: nil))
                ctx.clip()
                ctx.draw(shot, in: inWindow)
                ctx.restoreGState()
            }
            v.offscreenRestore()
            // The marks over the picture, each layer alone where it is: drawing the whole view again (to have them
            // on top) draws it white. The view is flipped: its layers are drawn from the top.
            for layer in v.offscreenMarks where !layer.isHidden {
                let at = root.convert(layer.bounds, from: layer)
                ctx.saveGState()
                ctx.translateBy(x: at.minX, y: at.minY)
                if v.isFlipped { ctx.translateBy(x: 0, y: at.height); ctx.scaleBy(x: 1, y: -1) }
                layer.render(in: ctx)
                ctx.restoreGState()
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (l, was) in hidden { l.isHidden = was }
        for (l, was) in filled { l.backgroundColor = was }
        recoloured.forEach { $0() }

        CATransaction.commit()
        if let image = ctx.makeImage() { try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file) }
    }

    /// Draws a layer and what is in it: a layer with nothing in it (a text, a shape, a picture) by Core Animation, one
    /// with layers in it by hand around them (its colour, rounded corners, clipping and border), so that no group is
    /// drawn at once.
    private static func walk(_ l: CALayer, root: CALayer, in ctx: CGContext) {
        guard !l.isHidden, l.opacity > 0.01 else { return }
        let rect = root.convert(l.bounds, from: l)
        guard rect.width > 0, rect.height > 0 else { return }
        let subs = (l.sublayers ?? []).filter { !$0.isHidden }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if l.opacity < 0.999 { ctx.setAlpha(CGFloat(l.opacity)) }
        func alone(_ layer: CALayer) {
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.minY)
            // Its own drawing is the right way up in its own geometry: a flipped view's layers are drawn from the top.
            if layer.contentsAreFlipped() { ctx.translateBy(x: 0, y: rect.height); ctx.scaleBy(x: 1, y: -1) }
            layer.render(in: ctx)
            ctx.restoreGState()
        }
        if subs.isEmpty || l.mask != nil {
            alone(l)
            return
        }
        let radius = min(l.cornerRadius, rect.width / 2, rect.height / 2)
        let shape = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if l.contents != nil {
            // Its own picture (a button's title) and colour, without what is in it, then those.
            for sub in subs { sub.isHidden = true }
            let border = l.borderWidth
            l.borderWidth = 0
            alone(l)
            l.borderWidth = border
            for sub in subs { sub.isHidden = false }
        } else if let bg = l.backgroundColor, bg.alpha > 0 {
            ctx.addPath(shape)
            ctx.setFillColor(bg)
            ctx.fillPath()
        }
        ctx.saveGState()
        if l.masksToBounds { ctx.addPath(shape); ctx.clip() }
        for sub in subs { walk(sub, root: root, in: ctx) }
        ctx.restoreGState()
        if l.borderWidth > 0, let bc = l.borderColor {
            let inset = rect.insetBy(dx: l.borderWidth / 2, dy: l.borderWidth / 2)
            let r = max(radius - l.borderWidth / 2, 0)
            ctx.addPath(CGPath(roundedRect: inset, cornerWidth: min(r, inset.width / 2), cornerHeight: min(r, inset.height / 2), transform: nil))
            ctx.setStrokeColor(bc)
            ctx.setLineWidth(l.borderWidth)
            ctx.strokePath()
        }
    }

    private static func effectViews(in view: NSView) -> [NSView] {
        var out: [NSView] = []
        func walk(_ v: NSView) {
            // macOS 26's glass views (the sidebar's) are not NSVisualEffectViews but come out white the same way.
            if !v.isHidden, v is NSVisualEffectView || NSStringFromClass(type(of: v)).contains("GlassEffectView") { out.append(v) }
            for s in v.subviews { walk(s) }
        }
        walk(view)
        return out
    }
}
