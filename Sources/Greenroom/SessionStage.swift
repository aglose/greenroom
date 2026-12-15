import AppKit

/// What the stage shows for a session the person chose that has no simulator: its name and why nothing runs.
/// Without it the stage kept the last simulator, which is another session's, beside this session's panel.
/// While the APK of its commit is on the way or failed, it says that in the card's and the panel's words, with the
/// commit and, for a failure, a button to where it is read (#250): a blank stage did not say whether to wait.
final class SessionStage: NSView {
    // The background covers the whole grid. Only the phone and its content shrink to clear the inspector.
    let visibleStage = NSLayoutGuide()
    private let device = PendingDevice()
    private let stack = NSStackView()
    private lazy var textWidth = stack.widthAnchor.constraint(lessThanOrEqualToConstant: 440)
    private let ring = NSView()
    private let symbol = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let state = NSTextField(labelWithString: "")
    private let line = NSTextField(wrappingLabelWithString: "")
    private let sha = NSTextField(labelWithString: "")
    private let pill = NSView()
    private let button = GlassButton(symbol: nil, title: "", label: "", style: .well, target: nil, action: nil)
    /// What it shows now.
    private(set) var words = StageWords()
    /// What it says (for a check).
    var texts: [String] { [title.stringValue, line.stringValue] }
    /// Its button opens the failure or launches the available build.
    var onAction: (() -> Void)? { didSet { button.onPress = onAction } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        // Its own stage, so running devices do not show through.
        let floor = StageBackground()
        ring.wantsLayer = true
        ring.layer?.cornerRadius = 36
        ring.layer?.borderWidth = 1
        symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        symbol.translatesAutoresizingMaskIntoConstraints = false
        ring.addSubview(symbol)
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = Design.ink
        title.alignment = .center
        title.lineBreakMode = .byTruncatingMiddle
        state.font = .systemFont(ofSize: 19, weight: .semibold)
        state.alignment = .center
        line.font = .systemFont(ofSize: 13)
        line.textColor = Design.mute
        line.alignment = .center
        line.maximumNumberOfLines = 5
        line.lineBreakMode = .byWordWrapping
        line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sha.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        sha.textColor = Design.mute
        sha.translatesAutoresizingMaskIntoConstraints = false
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 9
        pill.layer?.backgroundColor = Design.well.cgColor
        pill.layer?.borderColor = Design.stroke.cgColor
        pill.layer?.borderWidth = 1
        pill.addSubview(sha)
        pill.setAccessibilityLabel("Commit")
        for view in [ring, state, title, line, pill, button] as [NSView] { stack.addArrangedSubview(view) }
        stack.orientation = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(14, after: ring)
        stack.setCustomSpacing(12, after: line)
        stack.setCustomSpacing(14, after: pill)
        for v in [floor, stack] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        addSubview(device, positioned: .below, relativeTo: stack)
        addLayoutGuide(visibleStage)
        let fill = visibleStage.trailingAnchor.constraint(equalTo: trailingAnchor)
        fill.priority = .dragThatCannotResizeWindow
        NSLayoutConstraint.activate([
            fill, visibleStage.leadingAnchor.constraint(equalTo: leadingAnchor),
            visibleStage.topAnchor.constraint(equalTo: topAnchor), visibleStage.bottomAnchor.constraint(equalTo: bottomAnchor),
            floor.topAnchor.constraint(equalTo: topAnchor), floor.bottomAnchor.constraint(equalTo: bottomAnchor),
            floor.leadingAnchor.constraint(equalTo: leadingAnchor), floor.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerXAnchor.constraint(equalTo: visibleStage.centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textWidth,
            stack.widthAnchor.constraint(lessThanOrEqualTo: visibleStage.widthAnchor, constant: -48),
            ring.widthAnchor.constraint(equalToConstant: 72), ring.heightAnchor.constraint(equalToConstant: 72),
            symbol.centerXAnchor.constraint(equalTo: ring.centerXAnchor), symbol.centerYAnchor.constraint(equalTo: ring.centerYAnchor),
            sha.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 9), sha.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -9),
            sha.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2), sha.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2),
        ])
        show(StageWords())
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        // Leave room for the failure button even when the inspector takes most of the stage.
        let area = visibleStage.frame
        let width = min(306, area.width - 24, floor((area.height - 40) * 0.58))
        let height = min(610, area.height - 40, width * 2.1)
        device.isHidden = words.state.isEmpty || width < stack.frame.width + 30 || height < stack.frame.height + 86
        if !device.isHidden {
            device.frame = NSRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height).integral
        }
    }

    /// Only what changed is set: this is called at every look at the rows.
    func show(_ w: StageWords) {
        guard words != w || symbol.image == nil else { return }
        if title.stringValue != w.title { title.stringValue = w.title }
        if state.stringValue != w.state { state.stringValue = w.state }
        if line.stringValue != w.line { line.stringValue = w.line; line.toolTip = w.line }
        if sha.stringValue != w.sha { sha.stringValue = w.sha }
        if button.title != w.action {
            button.title = w.action
            button.toolTip = w.action
            button.setAccessibilityLabel(w.action)
            button.style = w.launchAPK == nil ? .well : .accent
        }
        state.isHidden = w.state.isEmpty
        textWidth.constant = w.state.isEmpty ? 440 : 242
        title.font = .systemFont(ofSize: w.state.isEmpty ? 17 : 13, weight: .semibold)
        needsLayout = true
        pill.isHidden = w.sha.isEmpty
        button.isHidden = w.action.isEmpty
        guard words.symbol != w.symbol || words.tone != w.tone || symbol.image == nil else { words = w; return }
        words = w
        let tint: NSColor
        switch w.tone {
        case .bad: tint = Design.failure
        case .go: tint = Attention.working.color
        case .ok: tint = Design.accent
        case .warn: tint = Design.warning
        case .plain: tint = Design.mute
        }
        symbol.image = NSImage(systemSymbolName: w.symbol, accessibilityDescription: nil)
        symbol.contentTintColor = tint
        state.textColor = tint
        ring.layer?.borderColor = tint.withAlphaComponent(0.35).cgColor
        ring.layer?.backgroundColor = tint.withAlphaComponent(0.10).cgColor
    }
}

/// A quiet outline stands in for the simulator until the APK can launch. It draws only when resized.
private final class PendingDevice: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let rim = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 42, yRadius: 42)
        Design.stage.setFill()
        rim.fill()
        NSColor.white.withAlphaComponent(0.24).setStroke()
        rim.lineWidth = 1.5
        rim.stroke()
        let screen = NSBezierPath(roundedRect: bounds.insetBy(dx: 7, dy: 7), xRadius: 36, yRadius: 36)
        NSGradient(starting: Design.stage, ending: NSColor(srgbRed: 0.14, green: 0.15, blue: 0.175, alpha: 1))?.draw(in: screen, angle: 90)
        Design.stroke.setStroke()
        screen.stroke()
        Design.stage.setFill()
        NSBezierPath(ovalIn: NSRect(x: bounds.midX - 6, y: bounds.maxY - 30, width: 12, height: 12)).fill()
        NSColor.white.withAlphaComponent(0.24).setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 50, y: 18, width: 100, height: 4), xRadius: 2, yRadius: 2).fill()
    }
}
