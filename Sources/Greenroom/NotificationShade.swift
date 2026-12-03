import AppKit

/// What a phone's SystemUI draws of an app's notifications, over a simulator's picture (DeviceNotifications.swift): a
/// heads-up card that drops in at the top for a new urgent one, and the shade pulled down from the status bar with the
/// quick settings and every notification. Sizes follow the picture's width, so a small tile shows the same shade as a
/// large one, smaller. Main thread only.
enum ShadeStyle {
    /// Points per dp of a 411 dp wide phone drawn `width` points wide, not below what stays readable.
    static func unit(_ width: CGFloat) -> CGFloat { max(0.62, width / 411) }
    static let panel = NSColor(srgbRed: 0.13, green: 0.14, blue: 0.16, alpha: 0.97)
    static let card = NSColor(srgbRed: 0.19, green: 0.20, blue: 0.23, alpha: 1)
    static let tileOn = NSColor(srgbRed: 0.66, green: 0.78, blue: 0.98, alpha: 1)
    static let tileOff = NSColor(srgbRed: 0.24, green: 0.25, blue: 0.27, alpha: 1)
    static let ink = NSColor(white: 0.96, alpha: 1)
    static let mute = NSColor(white: 0.72, alpha: 1)

    static func label(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = ink, lines: Int = 1) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.maximumNumberOfLines = lines
        l.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        l.cell?.truncatesLastVisibleLine = true
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }

    /// The small icon in the notification's colour (or white), in a round badge as the shade shows it.
    static func badge(_ n: DeviceNotification, size: CGFloat) -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        v.wantsLayer = true
        let tint = n.color != 0 ? NSColor(srgbRed: CGFloat((n.color >> 16) & 255) / 255, green: CGFloat((n.color >> 8) & 255) / 255,
                                          blue: CGFloat(n.color & 255) / 255, alpha: 1) : tileOn
        v.layer?.backgroundColor = tint.cgColor
        v.layer?.cornerRadius = size / 2
        if let icon = n.icon {
            let glyph = CALayer()
            glyph.contents = SystemBarsLayer.tinted(icon, NSColor(white: 0.08, alpha: 1))
            glyph.contentsGravity = .resizeAspect
            glyph.frame = CGRect(x: size * 0.2, y: size * 0.2, width: size * 0.6, height: size * 0.6)
            v.layer?.addSublayer(glyph)
        }
        v.widthAnchor.constraint(equalToConstant: size).isActive = true
        v.heightAnchor.constraint(equalToConstant: size).isActive = true
        return v
    }
}

/// A new urgent notification, over the top of the screen for a few seconds as Android's heads-up is. A click opens it.
final class HeadsUpView: NSView {
    let notification: DeviceNotification
    var onOpen: ((DeviceNotification) -> Void)?
    var onGone: (() -> Void)?
    private var timer: Timer?

    init(_ n: DeviceNotification, app: String, width: CGFloat) {
        notification = n
        super.init(frame: .zero)
        wantsLayer = true
        let u = ShadeStyle.unit(width)
        layer?.backgroundColor = ShadeStyle.card.cgColor
        layer?.cornerRadius = 20 * u
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 8 * u
        let head = ShadeStyle.label(app, size: 10.5 * u, color: ShadeStyle.mute)
        let title = ShadeStyle.label(n.title, size: 13 * u, weight: .semibold)
        let text = ShadeStyle.label(n.text, size: 12 * u, color: ShadeStyle.mute, lines: 2)
        let texts = NSStackView(views: [head, title, text])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2 * u
        let row = NSStackView(views: [ShadeStyle.badge(n, size: 28 * u), texts])
        row.alignment = .top
        row.spacing = 10 * u
        row.edgeInsets = NSEdgeInsets(top: 12 * u, left: 14 * u, bottom: 12 * u, right: 14 * u)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        toolTip = "Click to open the notification"
        // Android keeps a heads-up about five seconds.
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in self?.dismiss() }
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        onOpen?(notification)
        dismiss()
    }

    func dismiss() {
        timer?.invalidate()
        timer = nil
        guard superview != nil else { return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.18
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.removeFromSuperview()
            self?.onGone?()
        })
    }
}

/// The notification shade over the screen: quick settings at the top, then the notifications, newest first, each with
/// its texts, progress and action buttons, a ✕ for one that can be dismissed, and Clear all. A click below the panel,
/// or Escape, closes it.
final class NotificationShadeView: NSView {
    var onOpen: ((DeviceNotification) -> Void)?
    var onAction: ((DeviceNotification, Int) -> Void)?
    var onDismiss: ((DeviceNotification) -> Void)?
    var onTile: ((QuickSettings.Tile, Bool) -> Void)?
    var onClose: (() -> Void)?

    private let panel = NSView()
    private var notifications: [DeviceNotification] = []
    private var settings = QuickSettings()
    private var builtWidth: CGFloat = 0
    /// What the shade lists, for a check: the notifications' titles, and the tiles that are on.
    var shownTitles: [String] { notifications.map(\.title) }
    var tilesOn: [QuickSettings.Tile] { QuickSettings.Tile.allCases.filter { settings.isOn($0) } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.45).cgColor
        panel.wantsLayer = true
        panel.layer?.backgroundColor = ShadeStyle.panel.cgColor
        addSubview(panel)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    func show(_ notifications: [DeviceNotification], settings: QuickSettings) {
        guard notifications != self.notifications || settings != self.settings || builtWidth != bounds.width else { return }
        self.notifications = notifications
        self.settings = settings
        rebuild()
    }

    override func layout() {
        super.layout()
        if builtWidth != bounds.width { rebuild() } else { place() }
    }

    private func place() {
        let fit = panel.fittingSize.height
        panel.frame = NSRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, fit))
    }

    private func rebuild() {
        builtWidth = bounds.width
        panel.subviews.forEach { $0.removeFromSuperview() }
        guard bounds.width > 0 else { return }
        let u = ShadeStyle.unit(bounds.width)
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .width
        column.spacing = 8 * u
        column.edgeInsets = NSEdgeInsets(top: 14 * u, left: 12 * u, bottom: 14 * u, right: 12 * u)
        column.translatesAutoresizingMaskIntoConstraints = false

        let clock = DateFormatter()
        clock.dateFormat = "H:mm"
        let day = DateFormatter()
        day.setLocalizedDateFormatFromTemplate("EEEMMMd")
        let time = ShadeStyle.label(clock.string(from: Date()), size: 26 * u, weight: .regular)
        let date = ShadeStyle.label(day.string(from: Date()), size: 12 * u, color: ShadeStyle.mute)
        let head = NSStackView(views: [time, date])
        head.alignment = .firstBaseline
        head.spacing = 8 * u
        column.addArrangedSubview(head)

        // Two rows of three tiles.
        let tiles = QuickSettings.Tile.allCases.map { tileButton($0, u: u) }
        for row in [Array(tiles[0..<3]), Array(tiles[3..<6])] {
            let r = NSStackView(views: row)
            r.distribution = .fillEqually
            r.spacing = 6 * u
            column.addArrangedSubview(r)
        }

        if notifications.isEmpty {
            let none = ShadeStyle.label("No notifications", size: 12 * u, color: ShadeStyle.mute)
            none.alignment = .center
            column.addArrangedSubview(none)
        } else {
            for n in notifications {
                let c = card(n, u: u)
                column.addArrangedSubview(c)
                c.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24 * u).isActive = true
            }
            if notifications.contains(where: { !$0.ongoing }) {
                let clear = pill("Clear all", u: u) { [weak self] in
                    guard let self else { return }
                    for n in self.notifications where !n.ongoing { self.onDismiss?(n) }
                }
                let r = NSStackView(views: [NSView(), clear])
                column.addArrangedSubview(r)
            }
        }
        let grip = NSView()
        grip.wantsLayer = true
        grip.layer?.backgroundColor = ShadeStyle.mute.withAlphaComponent(0.6).cgColor
        grip.layer?.cornerRadius = 2 * u
        grip.widthAnchor.constraint(equalToConstant: 32 * u).isActive = true
        grip.heightAnchor.constraint(equalToConstant: 4 * u).isActive = true
        let gripRow = NSView()
        grip.translatesAutoresizingMaskIntoConstraints = false
        gripRow.addSubview(grip)
        NSLayoutConstraint.activate([grip.centerXAnchor.constraint(equalTo: gripRow.centerXAnchor), grip.topAnchor.constraint(equalTo: gripRow.topAnchor),
                                     grip.bottomAnchor.constraint(equalTo: gripRow.bottomAnchor)])
        column.addArrangedSubview(gripRow)

        panel.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: panel.leadingAnchor), column.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            column.topAnchor.constraint(equalTo: panel.topAnchor),
            column.widthAnchor.constraint(equalToConstant: bounds.width),
        ])
        panel.layer?.cornerRadius = 24 * u
        panel.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]   // the bottom, in a flipped view
        panel.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 10)
        panel.layoutSubtreeIfNeeded()
        panel.frame = NSRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, column.fittingSize.height))
    }

    private func tileButton(_ t: QuickSettings.Tile, u: CGFloat) -> NSView {
        let on = settings.isOn(t)
        let b = ShadeButton { [weak self] in self?.onTile?(t, !on) }
        b.wantsLayer = true
        b.layer?.backgroundColor = (on ? ShadeStyle.tileOn : ShadeStyle.tileOff).cgColor
        b.layer?.cornerRadius = 18 * u
        let fg = on ? NSColor(white: 0.08, alpha: 1) : ShadeStyle.ink
        let icon = NSImageView()
        if let img = NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12 * u, weight: .medium)) { icon.image = img }
        icon.contentTintColor = fg
        let title = ShadeStyle.label(t.title, size: 10 * u, weight: .medium, color: fg)
        let row = NSStackView(views: [icon, title])
        row.spacing = 5 * u
        row.edgeInsets = NSEdgeInsets(top: 9 * u, left: 9 * u, bottom: 9 * u, right: 6 * u)
        row.translatesAutoresizingMaskIntoConstraints = false
        b.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: b.leadingAnchor), row.trailingAnchor.constraint(lessThanOrEqualTo: b.trailingAnchor),
            row.topAnchor.constraint(equalTo: b.topAnchor), row.bottomAnchor.constraint(equalTo: b.bottomAnchor),
        ])
        b.toolTip = "\(t.title): \(on ? "on" : "off")"
        return b
    }

    private func card(_ n: DeviceNotification, u: CGFloat) -> NSView {
        let c = ShadeButton { [weak self] in self?.onOpen?(n) }
        c.wantsLayer = true
        c.layer?.backgroundColor = ShadeStyle.card.cgColor
        c.layer?.cornerRadius = 18 * u
        let title = ShadeStyle.label(n.title, size: 12.5 * u, weight: .semibold)
        let texts = NSStackView(views: [title])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2 * u
        if let sub = n.subText, !sub.isEmpty { texts.insertArrangedSubview(ShadeStyle.label(sub, size: 10 * u, color: ShadeStyle.mute), at: 0) }
        let body = n.bigText ?? n.text
        if !body.isEmpty {
            let l = ShadeStyle.label(body, size: 11.5 * u, color: ShadeStyle.mute, lines: 3)
            l.preferredMaxLayoutWidth = bounds.width - 110 * u   // the card less its margins, badge and ✕
            texts.addArrangedSubview(l)
        }
        if let p = n.progress {
            // A track and its filled part, as a phone's shade draws it (indeterminate: a third, still).
            let bar = ProgressStripe(fraction: p < 0 ? 0.33 : p, height: 4 * u)
            texts.addArrangedSubview(bar)
            bar.widthAnchor.constraint(equalTo: texts.widthAnchor).isActive = true
        }
        if !n.actions.isEmpty {
            let buttons = n.actions.enumerated().map { i, a in pill(a, u: u, filled: false) { [weak self] in self?.onAction?(n, i) } }
            let r = NSStackView(views: buttons)
            r.spacing = 6 * u
            texts.addArrangedSubview(r)
        }
        texts.setHuggingPriority(.defaultLow, for: .horizontal)   // the card's width, not its texts'
        var row: [NSView] = [ShadeStyle.badge(n, size: 26 * u), texts]
        if !n.ongoing {
            let x = ShadeButton { [weak self] in self?.onDismiss?(n) }
            let mark = ShadeStyle.label("✕", size: 11 * u, color: ShadeStyle.mute)
            mark.translatesAutoresizingMaskIntoConstraints = false
            x.addSubview(mark)
            NSLayoutConstraint.activate([mark.centerXAnchor.constraint(equalTo: x.centerXAnchor), mark.centerYAnchor.constraint(equalTo: x.centerYAnchor),
                                         x.widthAnchor.constraint(equalToConstant: 18 * u), x.heightAnchor.constraint(equalToConstant: 18 * u)])
            x.toolTip = "Dismiss"
            row.append(x)
        }
        let r = NSStackView(views: row)
        r.alignment = .top
        r.spacing = 10 * u
        r.edgeInsets = NSEdgeInsets(top: 11 * u, left: 12 * u, bottom: 11 * u, right: 10 * u)
        r.translatesAutoresizingMaskIntoConstraints = false
        c.addSubview(r)
        NSLayoutConstraint.activate([
            r.leadingAnchor.constraint(equalTo: c.leadingAnchor), r.trailingAnchor.constraint(equalTo: c.trailingAnchor),
            r.topAnchor.constraint(equalTo: c.topAnchor), r.bottomAnchor.constraint(equalTo: c.bottomAnchor),
        ])
        // The texts take what the badge, the ✕ and the margins leave: a stack view of labels that may shrink gave them
        // their shortest width.
        texts.widthAnchor.constraint(equalTo: c.widthAnchor, constant: -(12 + 26 + 10 + (n.ongoing ? 0 : 10 + 18) + 10) * u).isActive = true
        c.toolTip = n.ongoing ? "Ongoing: it cannot be dismissed" : nil
        return c
    }

    private func pill(_ title: String, u: CGFloat, filled: Bool = true, _ action: @escaping () -> Void) -> NSView {
        let b = ShadeButton(action)
        b.wantsLayer = true
        b.layer?.backgroundColor = (filled ? ShadeStyle.tileOff : NSColor.clear).cgColor
        b.layer?.cornerRadius = 12 * u
        let l = ShadeStyle.label(title, size: 11 * u, weight: .medium, color: filled ? ShadeStyle.ink : ShadeStyle.tileOn)
        l.translatesAutoresizingMaskIntoConstraints = false
        b.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 10 * u), l.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -10 * u),
            l.topAnchor.constraint(equalTo: b.topAnchor, constant: 5 * u), l.bottomAnchor.constraint(equalTo: b.bottomAnchor, constant: -5 * u),
        ])
        return b
    }

    /// A click on the dimmed screen below the panel closes the shade; one on the panel's own background does nothing.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if !panel.frame.contains(p) { onClose?() }
    }
}

/// A notification's progress: a rounded track and the part done.
final class ProgressStripe: NSView {
    private let fill = CALayer()
    private let fraction: CGFloat
    init(fraction: Double, height: CGFloat) {
        self.fraction = CGFloat(max(0, min(1, fraction)))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = ShadeStyle.tileOff.cgColor
        layer?.cornerRadius = height / 2
        fill.backgroundColor = ShadeStyle.tileOn.cgColor
        fill.cornerRadius = height / 2
        layer?.addSublayer(fill)
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func layout() {
        super.layout()
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height)
    }
}

/// A view that acts on a click that ends on it, as a button does, with no look of its own.
final class ShadeButton: NSView {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    /// Its texts and icons are part of it: a click on them is its own, unless it is on a button inside it (a card's ✕).
    override func hitTest(_ point: NSPoint) -> NSView? {
        var v = super.hitTest(point)
        while let cur = v, cur !== self {
            if cur is ShadeButton { return cur }
            v = cur.superview
        }
        return v
    }
}
