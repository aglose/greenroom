import AppKit

/// The home screen of a device several apps share (SharedDevice): the date, and each app's own icon and label to open
/// it by. It is drawn over the device's picture in its tile (SimulatorView) while no app is in front, where a device
/// shows its launcher. Nothing here is an app's: the apps under it run on, in the background.
///
/// It draws when it is shown and when an app's icon, label or state changes, never on a timer: the date is the day's,
/// read when it is laid out.
final class HomeScreenView: NSView {
    /// An app's icon was clicked.
    var onOpen: ((SharedDevice.App) -> Void)?
    /// A click anywhere on it, before anything else: the tile it is on is chosen by it.
    var onPress: (() -> Void)?

    private let wallpaper = CAGradientLayer()
    private let glow = CAGradientLayer()
    private let dateLabel = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let handle = CALayer()
    private var buttons: [HomeIcon] = []
    private var apps: [SharedDevice.App] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        // A dark stage's own colours, a shade towards the accent: the screen reads as Greenroom's, not as an app's.
        wallpaper.colors = [NSColor(srgbRed: 0.055, green: 0.165, blue: 0.137, alpha: 1), NSColor(srgbRed: 0.043, green: 0.071, blue: 0.094, alpha: 1),
                            NSColor(srgbRed: 0.027, green: 0.031, blue: 0.043, alpha: 1)].map(\.cgColor)
        wallpaper.locations = [0, 0.55, 1]
        wallpaper.startPoint = CGPoint(x: 0.1, y: 0)
        wallpaper.endPoint = CGPoint(x: 0.9, y: 1)
        glow.type = .radial
        glow.colors = [Design.accent.withAlphaComponent(0.22).cgColor, Design.accent.withAlphaComponent(0).cgColor]
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        handle.backgroundColor = NSColor(white: 1, alpha: 0.55).cgColor
        layer?.addSublayer(wallpaper)
        layer?.addSublayer(glow)
        layer?.addSublayer(handle)
        dateLabel.textColor = Design.ink
        dateLabel.lineBreakMode = .byTruncatingTail
        hint.textColor = Design.mute
        hint.alignment = .center
        hint.lineBreakMode = .byTruncatingTail
        addSubview(dateLabel)
        addSubview(hint)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Home screen")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// The round of the screen it lies over.
    var cornerRadius: CGFloat = 0 { didSet { layer?.cornerRadius = cornerRadius } }

    /// Shows a device's apps: the views of the ones already shown are kept.
    func show(_ device: SharedDevice) {
        // An app with no launcher activity has no icon, as on a device's home screen: there is no screen to open. A
        // simulator alone keeps its one app's, to come back to.
        let list = device.apps.filter { device.alone || $0.hasLauncher != false }
        let unseen = device.apps.count - list.count
        if list.count != apps.count || zip(list, apps).contains(where: { $0 !== $1 }) {
            buttons.forEach { $0.removeFromSuperview() }
            buttons = list.map { app in
                let b = HomeIcon(app: app)
                b.picture = { [weak device] in device?.ownIcon(app) }
                b.onClick = { [weak self] in self?.onOpen?(app) }
                b.onPress = { [weak self] in self?.onPress?() }
                addSubview(b)
                return b
            }
            apps = list
        }
        buttons.forEach { $0.refresh() }
        // One line, cut short when it is longer: "and 1 more with no screen" was, on a phone.
        hint.stringValue = (list.count == 1 ? "1 app on this device" : "\(list.count) apps on this device")
            + (unseen == 0 ? "" : ", \(unseen) with no screen")
        needsLayout = true
    }

    /// The icons as they are laid out, for a check: each app's label and whether its dot says it runs.
    var shownIcons: [(label: String, running: Bool, frame: CGRect)] { buttons.map { ($0.app.label, $0.app.isAlive, $0.frame) } }

    /// Clicks the icon of the app with this label, as the person would (a check's).
    @discardableResult
    func click(label: String) -> Bool {
        guard let b = buttons.first(where: { $0.app.label == label }) else { return false }
        b.onClick?()
        return true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wallpaper.frame = bounds
        let short = min(bounds.width, bounds.height)
        glow.frame = CGRect(x: bounds.midX - short * 0.9, y: -short * 0.75, width: short * 1.8, height: short * 1.8)
        let handleWidth = max(28, short * 0.3), handleHeight = max(2, short * 0.012)
        handle.frame = CGRect(x: bounds.midX - handleWidth / 2, y: bounds.height - max(7, short * 0.04), width: handleWidth, height: handleHeight)
        handle.cornerRadius = handleHeight / 2
        CATransaction.commit()

        // Everything is sized by the screen as it is drawn, so a small tile's home screen is the large one's, smaller.
        let pad = max(10, short * 0.07)
        let format = DateFormatter()
        format.setLocalizedDateFormatFromTemplate("EEEMMMd")
        dateLabel.stringValue = format.string(from: Date())
        dateLabel.font = .systemFont(ofSize: max(11, short * 0.085), weight: .semibold)
        let top = max(pad, short * 0.16)
        dateLabel.frame = CGRect(x: pad, y: top, width: bounds.width - 2 * pad, height: ceil(dateLabel.font!.pointSize * 1.3))
        hint.font = .systemFont(ofSize: max(9, short * 0.042))
        hint.frame = CGRect(x: pad, y: dateLabel.frame.maxY + 2, width: bounds.width - 2 * pad, height: ceil(hint.font!.pointSize * 1.4))
        hint.alignment = .left

        // A grid of four across a phone held upright and as many as fit a wider screen, from under the date down.
        let cell = max(48, short / 3.9)
        let columns = max(1, min(buttons.count, Int((bounds.width - 2 * pad) / cell)))
        let width = CGFloat(columns) * cell
        let startX = ((bounds.width - width) / 2).rounded()
        let startY = hint.frame.maxY + max(12, short * 0.09)
        let rowHeight = cell * 1.18
        for (i, b) in buttons.enumerated() {
            b.frame = CGRect(x: startX + CGFloat(i % columns) * cell, y: startY + CGFloat(i / columns) * rowHeight, width: cell, height: rowHeight)
        }
    }

    // A click that hits no icon is the home screen's own: it chooses the tile and goes no further (the app under it
    // is in the background, and takes no touches).
    override func mouseDown(with event: NSEvent) { onPress?() }
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}

/// One app on the home screen: its icon (its initial on a plain tile until its instance has drawn one), its label, and
/// a dot while it runs.
private final class HomeIcon: NSView {
    let app: SharedDevice.App
    var onClick: (() -> Void)?
    var onPress: (() -> Void)?
    /// The app's own icon, when it has drawn one that is its own (SharedDevice.ownIcon).
    var picture: () -> NSImage? = { nil }
    private var drawn: NSImage?
    private let tile = CALayer()
    /// The app's own icon, cut to the tile's round corners: the tile itself cannot cut it, as it casts the shadow.
    private let image = CALayer()
    private let initial = CATextLayer()
    private let dot = CALayer()
    private let label = NSTextField(labelWithString: "")
    private var pressed = false { didSet { if pressed != oldValue { animatePress() } } }

    init(app: SharedDevice.App) {
        self.app = app
        super.init(frame: .zero)
        wantsLayer = true
        tile.cornerCurve = .continuous
        image.contentsGravity = .resizeAspect
        image.cornerCurve = .continuous
        image.masksToBounds = true
        tile.shadowColor = NSColor.black.cgColor
        tile.shadowOpacity = 0.35
        tile.shadowRadius = 6
        tile.shadowOffset = CGSize(width: 0, height: 3)
        initial.alignmentMode = .center
        initial.foregroundColor = Design.ink.cgColor
        dot.backgroundColor = Design.accent.cgColor
        layer?.addSublayer(tile)
        tile.addSublayer(image)
        tile.addSublayer(initial)
        layer?.addSublayer(dot)
        label.alignment = .center
        label.textColor = Design.ink
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func refresh() {
        label.stringValue = app.label
        setAccessibilityLabel("Open \(app.label)" + (app.isAlive ? ", running" : ""))
        toolTip = app.isAlive ? "\(app.label) is running: click to bring it to the front" : "Open \(app.label)"
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drawn = picture()
        if let icon = drawn {
            image.contents = icon
            image.isHidden = false
            // An icon with a shape of its own has clear corners, and a tile behind it would show there.
            tile.backgroundColor = nil
            initial.isHidden = true
        } else {
            // Its initial on a colour of its own, which its label alone decides: the same at every run.
            var hash: UInt32 = 2_166_136_261
            for byte in app.label.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
            image.contents = nil
            image.isHidden = true
            tile.backgroundColor = NSColor(hue: CGFloat(hash % 360) / 360, saturation: 0.55, brightness: 0.62, alpha: 1).cgColor
            initial.string = String(app.label.prefix(1)).uppercased()
            initial.isHidden = false
        }
        dot.isHidden = !app.isAlive
        CATransaction.commit()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let side = (bounds.width * 0.6).rounded()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.frame = CGRect(x: ((bounds.width - side) / 2).rounded(), y: 2, width: side, height: side)
        tile.cornerRadius = side * 0.24
        image.frame = tile.bounds
        image.cornerRadius = side * 0.24
        image.contentsScale = window?.backingScaleFactor ?? 2
        initial.contentsScale = window?.backingScaleFactor ?? 2
        initial.fontSize = side * 0.46
        initial.frame = CGRect(x: 0, y: side * 0.2, width: side, height: side * 0.6)
        label.font = .systemFont(ofSize: max(8, bounds.width * 0.12), weight: .medium)
        let h = ceil(label.font!.pointSize * 1.35)
        let d = max(3, side * 0.09)
        dot.frame = CGRect(x: bounds.midX - d / 2, y: tile.frame.maxY + 4 + h + 3, width: d, height: d)
        dot.cornerRadius = d / 2
        CATransaction.commit()
        label.frame = CGRect(x: 0, y: tile.frame.maxY + 4, width: bounds.width, height: h)
    }

    private func animatePress() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Design.reduceMotion ? 0 : Design.snap)
        tile.opacity = pressed ? 0.6 : 1
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
        pressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        pressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let inside = pressed && bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}
