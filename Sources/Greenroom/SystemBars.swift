import AppKit

/// The system bars of a simulator's device, as the engine says them (`sysbars`): the status bar and the gesture
/// handle Greenroom draws over the app, and whether the app went to the background.
///
/// The engine draws neither bar into its frames: its own Mac window lays them over the app's pixels (apksim's
/// simwindow.m, and shell.m for several apps), and Greenroom shows the frames in a window of its own. So a status bar
/// was never seen in Greenroom, and `bars status on|off` and `bars nav gesture|off` changed only the app's insets.
/// And Back on the app's root activity moves its task to the back as Android 12 and later do: the app stops and its
/// window is hidden, but the frames simply stop coming, so the tile went on showing the last screen of an app that was
/// no longer there, and every command after that seemed to do nothing.
///
/// From apksim 0.80.0 navigation can be three buttons (`bars nav buttons`), which Greenroom draws and acts on itself:
/// the engine takes their touches only in its own window, and Greenroom's engines are headless.
struct SystemBars: Equatable {
    /// Heights in device pixels, 0 for a bar the device does not have or the app hid.
    var status: Int
    var nav: Int
    /// Whether the icons, or the handle, are dark: the app asked for light bars.
    var darkStatus: Bool
    var darkNav: Bool
    /// The app went to the background (Back on its root activity, or `home`): a click brings it back (`resume`).
    var background: Bool
    /// Navigation is three buttons (Back, Home, Recents in a 48 dp bar, apksim 0.80.0's `bars nav buttons`) rather
    /// than the gesture handle. `sysbars` does not say which: the `bars` answer does ("nav buttons (shown)"), asked
    /// when the bar's height changes (`lookAtBars`).
    var buttons = false

    /// `status=48 nav=48 darkStatus=0 darkNav=0 hidden=none`; nil for an answer that is not one (an older engine's
    /// "unknown command", or an error).
    init?(answer: String) {
        var fields: [String: String] = [:]
        for word in answer.split(separator: " ") {
            let pair = word.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { fields[String(pair[0])] = String(pair[1]) }
        }
        guard let status = fields["status"].flatMap(Int.init), let nav = fields["nav"].flatMap(Int.init) else { return nil }
        self.status = status
        self.nav = nav
        darkStatus = fields["darkStatus"] == "1"
        darkNav = fields["darkNav"] == "1"
        background = fields["hidden"] == "home"
    }

    init(status: Int, nav: Int, darkStatus: Bool, darkNav: Bool, background: Bool) {
        self.status = status
        self.nav = nav
        self.darkStatus = darkStatus
        self.darkNav = darkNav
        self.background = background
    }

    /// Whether a command can change what the bars show: one the person or an agent sends that moves the app to
    /// another screen, hides or shows a bar, or sends the app to the background or back. A touch is asked after only
    /// when it ends, and nothing that only reads, so a drag costs nothing and the inspector's polling neither.
    static func mayChange(_ command: String) -> Bool {
        let verb = command.prefix { $0 != " " }
        if verb == "touch" { return command.hasPrefix("touch up") }
        if verb == "backgesture" { return command == "backgesture commit" }   // not each step of the swipe
        return changing.contains(String(verb))
    }

    private static let changing: Set<String> = [
        "back", "home", "resume", "lock", "unlock", "bars", "tap", "tap-text", "swipe", "key", "type", "type64", "open",
        "restart", "recreate", "process-death", "appearance", "device", "skin", "rotate", "fold", "fontscale", "locale",
        "notifications", "permission", "push", "system",
    ]

    /// Whether the `bars` answer says the navigation is three buttons: "status on (shown), nav buttons (shown)".
    static func buttons(inBarsAnswer answer: String) -> Bool { answer.contains("nav buttons") }

    /// Which of the three buttons a point of the screen is on (fractions of its width and height), as SystemUI lays
    /// them out and apksim's window takes them: Back, Home and Recents centred at 0.3, 0.5 and 0.7 of the width, each
    /// 0.2 wide. Nil off the bar or between the buttons; the bar takes such a touch all the same (`onNavBar`).
    func button(at f: CGPoint, deviceHeight: CGFloat) -> String? {
        guard onNavBar(f, deviceHeight: deviceHeight), f.x >= 0.2, f.x <= 0.8 else { return nil }
        return f.x < 0.4 ? "back" : f.x < 0.6 ? "home" : "recents"
    }

    /// Whether a point is on a three-button bar, which takes every touch on it as a device's does: not the app's.
    func onNavBar(_ f: CGPoint, deviceHeight: CGFloat) -> Bool {
        buttons && nav > 0 && !background && deviceHeight > 0 && f.y >= 1 - CGFloat(nav) / deviceHeight
    }
}

/// Whether Greenroom draws each bar over the app (Settings > General). Off, the app still leaves the bar's room, as
/// the device has it: only the drawing goes. The Device pane's Status bar and Navigation bar take a bar from one
/// device, its room too. Kept apart in a check (CheckedDefault), and stored as "hide" so a new install shows both.
enum SystemBarsShown {
    static let changed = Notification.Name("GreenroomSystemBarsShownChanged")
    private static let hideStatusKey = "hideStatusBar", hideNavKey = "hideGestureBar"

    static var status: Bool {
        get { !CheckedDefault.bool(hideStatusKey) }
        set { CheckedDefault.set(!newValue, hideStatusKey); NotificationCenter.default.post(name: changed, object: nil) }
    }
    static var nav: Bool {
        get { !CheckedDefault.bool(hideNavKey) }
        set { CheckedDefault.set(!newValue, hideNavKey); NotificationCenter.default.post(name: changed, object: nil) }
    }

    /// `bars` less what the person chose not to see; a backgrounded app's cover stays.
    static func filter(_ bars: SystemBars?) -> SystemBars? {
        guard var bars else { return nil }
        if !status { bars.status = 0 }
        if !nav { bars.nav = 0 }
        return bars
    }
}

extension Simulator {
    /// Asks the engine for its bars a few times after a command that may have changed them: an app takes its Back a few
    /// to tens of milliseconds, and an app's new screen sets its bars as it is drawn. A later command starts the asking
    /// again, so a burst of commands costs one series. Main thread.
    func lookAtBars() {
        barsLook += 1
        let mine = barsLook
        for delay in [0.1, 0.45, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.barsLook == mine, self.state == .running else { return }
                self.send("sysbars") { [weak self] answer in
                    guard let self else { return }
                    guard var now = SystemBars(answer: answer) else { return }
                    // A backgrounded app has no bars of its own to report (both answer light): the dark ones it had
                    // stay, so it does not come back with white icons over a light screen until the next look.
                    if now.background, let before = self.bars {
                        now.darkStatus = before.darkStatus
                        now.darkNav = before.darkNav
                    }
                    // Gestures or buttons: kept while the bar's height is, asked again when it changes (a `bars nav`
                    // command, a rotation, another device).
                    let before = self.bars
                    now.buttons = before?.buttons ?? false
                    self.bars = now
                    if now.nav > 0, now.nav != before?.nav || before == nil {
                        self.send("bars") { [weak self] answer in
                            guard let self, var bars = self.bars, !answer.hasPrefix("error") else { return }
                            bars.buttons = SystemBars.buttons(inBarsAnswer: answer)
                            self.bars = bars
                        }
                    }
                }
            }
        }
    }
}

/// The bars drawn over a simulator's picture: the clock, Wi-Fi and battery in the status bar and the gesture handle,
/// as the engine's own window draws them (simwindow.m), and while the app is in the background, a cover with its name
/// that says a click brings it back. Laid out in the picture's points; the bars' sizes follow the device's pixels.
final class SystemBarsLayer: CALayer {
    private let statusLayer = CALayer()
    private let clockLayer = CATextLayer()
    private let wifiLayer = CALayer()
    private let batteryLayer = CALayer()
    private let handleLayer = CALayer()
    private let coverLayer = CALayer()
    private let coverTitle = CATextLayer()
    private let coverHint = CATextLayer()
    private var shown: (bars: SystemBars, size: CGSize, device: CGSize, name: String, scale: CGFloat, corner: CGFloat)?
    private var styled: (dark: Bool, size: CGFloat)?
    /// Three-button navigation's Back, Home and Recents, in place of the handle (`SystemBars.buttons`).
    private let navButtons = (0..<3).map { _ in CAShapeLayer() }
    /// The notifications' small icons after the clock, newest first, as a phone's status bar shows them: each a white
    /// mask (the engine draws them so, `notifications shell`) over a layer of the icons' colour.
    private var iconLayers: [CALayer] = []
    private var icons: [CGImage] = []
    /// The status bar's unit (points per dp), the inset from its sides and its height, for laying the icons out.
    private var statusGeometry: (u: CGFloat, side: CGFloat, height: CGFloat, dark: Bool) = (1, 16, 0, false)
    /// What is drawn now, for a check: the status bar, the handle (or the three buttons in its place).
    var drawn: (status: Bool, handle: Bool) { (!isHidden && !statusLayer.isHidden, !isHidden && !handleLayer.isHidden) }
    var drawnButtons: Bool { !isHidden && !navButtons[0].isHidden }
    var drawnIcons: Int { isHidden || statusLayer.isHidden ? 0 : iconLayers.filter { !$0.isHidden }.count }

    override init() {
        super.init()
        masksToBounds = true
        isHidden = true
        for l in [statusLayer, clockLayer, wifiLayer, batteryLayer, handleLayer, coverLayer, coverTitle, coverHint] {
            l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "hidden": NSNull(), "string": NSNull(),
                         "backgroundColor": NSNull(), "foregroundColor": NSNull(), "fontSize": NSNull()]
        }
        actions = ["hidden": NSNull(), "contents": NSNull()]
        addSublayer(statusLayer)
        clockLayer.alignmentMode = .left
        clockLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        for l in [wifiLayer, batteryLayer] { l.contentsGravity = .resizeAspect }
        statusLayer.addSublayer(clockLayer)
        statusLayer.addSublayer(wifiLayer)
        statusLayer.addSublayer(batteryLayer)
        addSublayer(handleLayer)
        for b in navButtons {
            b.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "path": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull()]
            b.fillColor = nil
            b.lineJoin = .round
            b.isHidden = true
            addSublayer(b)
        }
        // The engine's own home placeholder's colour, so the two read as the same thing.
        coverLayer.backgroundColor = NSColor(srgbRed: 28 / 255, green: 32 / 255, blue: 38 / 255, alpha: 1).cgColor
        coverLayer.isHidden = true
        for (l, alpha) in [(coverTitle, 1.0), (coverHint, 0.6)] {
            l.alignmentMode = .center
            l.foregroundColor = NSColor.white.withAlphaComponent(alpha).cgColor
            l.isWrapped = true
            coverLayer.addSublayer(l)
        }
        insertSublayer(coverLayer, at: 0)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Draws `bars` over a picture `size` points large of a device `device` pixels large; nil draws nothing.
    func show(_ bars: SystemBars?, size: CGSize, device: CGSize, name: String, scale: CGFloat) {
        guard let bars, size.width > 0, device.width > 0 else {
            isHidden = true
            shown = nil
            return
        }
        isHidden = false
        updateClock()
        if let s = shown, s.bars == bars, s.size == size, s.device == device, s.name == name, s.scale == scale, s.corner == cornerRadius { return }
        shown = (bars, size, device, name, scale, cornerRadius)
        let k = size.width / device.width   // points per device pixel
        let sh = CGFloat(bars.status) * k, nh = CGFloat(bars.nav) * k
        let W = size.width, H = size.height
        // simwindow.m's proportions, for a 24 dp bar: a 12 pt clock, a 24×12 battery and a 15×11 Wi-Fi 16 pt from the
        // edge, a 108×4 handle. Here everything is in steps of the bar, which is 24 points at a density of 1.
        // Points per dp. Both bars may be away (the device has none, the app hid them, or Settings): the cover still
        // needs one, and a phone is about 411 dp wide.
        let u = sh > 0 ? sh / 24 : nh > 0 ? nh / 24 : W / 411
        // In from the screen's rounded corners, as a phone's status bar is: at 16 dp the clock's first digit was cut
        // off by the corner of a phone drawn with large ones.
        let side = max(16 * u, cornerRadius * 0.55)
        statusLayer.isHidden = sh == 0
        statusLayer.frame = CGRect(x: 0, y: 0, width: W, height: sh)
        let font = 12 * u
        clockLayer.fontSize = font
        clockLayer.contentsScale = scale
        clockLayer.frame = CGRect(x: side, y: (sh - font * 1.25) / 2, width: 60 * u, height: font * 1.3)
        batteryLayer.frame = CGRect(x: W - side - 24 * u, y: (sh - 12 * u) / 2, width: 24 * u, height: 12 * u)
        wifiLayer.frame = CGRect(x: W - side - 44 * u, y: (sh - 11 * u) / 2, width: 15 * u, height: 11 * u)
        handleLayer.isHidden = nh == 0 || bars.background || bars.buttons
        handleLayer.frame = CGRect(x: (W - 108 * u) / 2, y: H - nh / 2 - 2 * u, width: 108 * u, height: 4 * u)
        handleLayer.cornerRadius = 2 * u
        // simwindow.m's buttons: 24 dp boxes centred at 0.3, 0.5 and 0.7 of the width, in the middle of the 48 dp bar.
        // The bar's unit is the status bar's: with no status bar, the nav bar is 48 dp.
        let bu = sh > 0 ? u : nh / 48
        for (i, b) in navButtons.enumerated() {
            b.isHidden = nh == 0 || bars.background || !bars.buttons
            let box = 24 * bu
            b.frame = CGRect(x: W * (0.3 + 0.2 * CGFloat(i)) - box / 2, y: H - nh / 2 - box / 2, width: box, height: box)
            b.path = Self.buttonPath(i, box)
            b.lineWidth = 1.8 * bu
            b.contentsScale = scale
        }
        // Over a backgrounded app: its name a third of the way down, and the way back near the bottom.
        coverLayer.isHidden = !bars.background
        coverLayer.frame = bounds
        let title = max(11, 15 * u), hint = max(10, 12 * u)
        coverTitle.string = name
        coverTitle.fontSize = title
        coverTitle.contentsScale = scale
        coverTitle.frame = CGRect(x: 12, y: H / 3, width: W - 24, height: title * 2.6)
        coverHint.string = "In the background. Click to return to the app"
        coverHint.fontSize = hint
        coverHint.contentsScale = scale
        coverHint.frame = CGRect(x: 12, y: H - max(nh, 24 * u) - 48 * u, width: W - 24, height: hint * 2.6)
        // The icons are white over a backgrounded app's cover, whatever the app asked for.
        let dark = bars.darkStatus && !bars.background
        if styled?.dark != dark || styled?.size != u * scale {
            styled = (dark, u * scale)
            let fg = dark ? NSColor(white: 0.1, alpha: 1) : NSColor.white
            clockLayer.foregroundColor = fg.cgColor
            wifiLayer.contents = Self.symbol("wifi", fg, 10 * u, scale)
            batteryLayer.contents = Self.symbol("battery.100percent", fg, 11 * u, scale)
            wifiLayer.contentsScale = scale
            batteryLayer.contentsScale = scale
        }
        handleLayer.backgroundColor = (bars.darkNav ? NSColor(white: 0, alpha: 0.75) : NSColor(white: 1, alpha: 0.85)).cgColor
        let stroke = (bars.darkNav ? NSColor(white: 0.1, alpha: 0.85) : NSColor(white: 1, alpha: 0.9)).cgColor
        for b in navButtons { b.strokeColor = stroke }
        statusGeometry = (u, side, sh, dark)
        layoutIcons()
    }

    /// The buttons' shapes in a box `s` points square (y down): a triangle pointing left, a circle and a square with
    /// rounded corners, as SystemUI's and apksim's window's.
    private static func buttonPath(_ i: Int, _ s: CGFloat) -> CGPath {
        let p = CGMutablePath(), c = s / 2
        switch i {
        case 0:
            p.move(to: CGPoint(x: c - s * 0.24, y: c))
            p.addLine(to: CGPoint(x: c + s * 0.18, y: c - s * 0.25))
            p.addLine(to: CGPoint(x: c + s * 0.18, y: c + s * 0.25))
            p.closeSubpath()
        case 1: p.addEllipse(in: CGRect(x: c - s * 0.25, y: c - s * 0.25, width: s * 0.5, height: s * 0.5))
        default: p.addRoundedRect(in: CGRect(x: c - s * 0.21, y: c - s * 0.21, width: s * 0.42, height: s * 0.42), cornerWidth: s * 0.05, cornerHeight: s * 0.05)
        }
        return p
    }

    /// The notifications' icons, newest first (`Simulator.notifications`). Four at most, as a phone keeps room for the
    /// clock; the rest are a dot, as Android's "more" is.
    func showIcons(_ images: [CGImage]) {
        guard images.count != icons.count || zip(images, icons).contains(where: { $0 !== $1 }) else { return }
        icons = images
        layoutIcons()
    }

    private func layoutIcons() {
        let (u, side, sh, dark) = statusGeometry
        let shownCount = min(icons.count, 4), more = icons.count > 4
        while iconLayers.count < shownCount + 1 {
            let l = CALayer()
            l.contentsGravity = .resizeAspect
            l.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(), "contents": NSNull()]
            statusLayer.addSublayer(l)
            iconLayers.append(l)
        }
        let fg = dark ? NSColor(white: 0.1, alpha: 1) : NSColor.white
        // After the clock ("12:34" is about 30 dp at 12 dp), 17 dp apart.
        let size = 14 * u, x0 = side + 36 * u
        for (i, l) in iconLayers.enumerated() {
            let dot = more && i == shownCount
            l.isHidden = sh == 0 || (i >= shownCount && !dot)
            guard !l.isHidden else { continue }
            if dot {
                l.contents = nil
                l.backgroundColor = fg.cgColor
                l.frame = CGRect(x: x0 + CGFloat(i) * 17 * u + 4 * u, y: (sh - 4 * u) / 2, width: 4 * u, height: 4 * u)
                l.cornerRadius = 2 * u
            } else {
                l.backgroundColor = nil
                l.cornerRadius = 0
                l.frame = CGRect(x: x0 + CGFloat(i) * 17 * u, y: (sh - size) / 2, width: size, height: size)
                l.contents = Self.tinted(icons[i], fg)
            }
        }
    }

    /// A white mask (a notification's small icon) in `color`: drawn once, not masked at each frame, and a check's
    /// picture drawn off screen shows it (Core Animation does not draw masks there).
    static func tinted(_ image: CGImage, _ color: NSColor) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let r = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(image, in: r)
        ctx.setBlendMode(.sourceIn)
        ctx.setFillColor(color.usingColorSpace(.sRGB)?.cgColor ?? color.cgColor)
        ctx.fill(r)
        return ctx.makeImage()
    }

    /// The clock reads the Mac's time, to the minute: set when the bars are drawn and when the minute turns (SystemBarsClock).
    func updateClock() {
        let f = Self.clockFormat
        let now = f.string(from: Date())
        if clockLayer.string as? String != now { clockLayer.string = now }
    }

    private static let clockFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "H:mm"
        return f
    }()

    private static func symbol(_ name: String, _ color: NSColor, _ points: CGFloat, _ scale: CGFloat) -> CGImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: max(points, 4), weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let img = base.withSymbolConfiguration(config) else { return nil }
        var r = CGRect(x: 0, y: 0, width: img.size.width * scale, height: img.size.height * scale)
        return img.cgImage(forProposedRect: &r, context: nil, hints: nil)
    }
}

/// One timer for every simulator's clock, at each turn of the minute, and only while a status bar is drawn: a tile
/// asks for it when it shows one and gives it up when it stops.
enum SystemBarsClock {
    static let tick = Notification.Name("GreenroomSystemBarsClockTick")
    private static var users = 0
    private static var timer: Timer?

    static func use(_ on: Bool) {
        users = max(0, users + (on ? 1 : -1))
        if users > 0, timer == nil { schedule() }
        if users == 0 { timer?.invalidate(); timer = nil }
    }

    private static func schedule() {
        let now = Date()
        let next = (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60.2
        let t = Timer(fire: Date(timeIntervalSinceReferenceDate: next), interval: 0, repeats: false) { _ in
            timer = nil
            NotificationCenter.default.post(name: tick, object: nil)
            if users > 0 { schedule() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
