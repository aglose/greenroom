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
struct SystemBars: Equatable {
    /// Heights in device pixels, 0 for a bar the device does not have or the app hid.
    var status: Int
    var nav: Int
    /// Whether the icons, or the handle, are dark: the app asked for light bars.
    var darkStatus: Bool
    var darkNav: Bool
    /// The app went to the background (Back on its root activity, or `home`): a click brings it back (`resume`).
    var background: Bool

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
        return changing.contains(String(verb))
    }

    private static let changing: Set<String> = [
        "back", "home", "resume", "lock", "unlock", "bars", "tap", "tap-text", "swipe", "key", "type", "type64", "open",
        "restart", "recreate", "process-death", "appearance", "device", "skin", "rotate", "fold", "fontscale", "locale",
        "notifications", "permission", "push", "system",
    ]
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
                    self.bars = now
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
    /// What is drawn now, for a check: the status bar, the handle.
    var drawn: (status: Bool, handle: Bool) { (!isHidden && !statusLayer.isHidden, !isHidden && !handleLayer.isHidden) }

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
        handleLayer.isHidden = nh == 0 || bars.background
        handleLayer.frame = CGRect(x: (W - 108 * u) / 2, y: H - nh / 2 - 2 * u, width: 108 * u, height: 4 * u)
        handleLayer.cornerRadius = 2 * u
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
