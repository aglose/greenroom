import AppKit

/// What the stage shows for a session the person chose that has no simulator: its name and why nothing runs.
/// Without it the stage kept the last simulator, which is another session's, beside this session's panel.
/// While the APK of its commit is on the way or failed, it says that in the card's and the panel's words, with the
/// commit and, for a failure, a button to where it is read (#250): a blank stage did not say whether to wait.
final class SessionStage: NSView {
    private let ring = NSView()
    private let symbol = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let state = NSTextField(labelWithString: "")
    private let line = NSTextField(wrappingLabelWithString: "")
    private let sha = NSTextField(labelWithString: "")
    private let pill = NSView()
    private let button = GlassButton(symbol: nil, title: "", label: "Open where the failure is read", style: .well, target: nil, action: nil)
    /// What it shows now.
    private(set) var words = StageWords()
    /// What it says (for a check).
    var texts: [String] { [title.stringValue, line.stringValue] }
    /// Its button, for failed builds.
    var onAction: (() -> Void)? { didSet { button.onPress = onAction } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        // Its own stage, so running devices do not show through.
        let floor = StageBackground()
        ring.wantsLayer = true
        ring.layer?.cornerRadius = 28
        ring.layer?.borderWidth = 1
        symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 21, weight: .regular)
        symbol.translatesAutoresizingMaskIntoConstraints = false
        ring.addSubview(symbol)
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = Design.ink
        title.alignment = .center
        title.lineBreakMode = .byTruncatingMiddle
        state.font = .systemFont(ofSize: 13, weight: .semibold)
        state.alignment = .center
        line.font = .systemFont(ofSize: 13)
        line.textColor = Design.mute
        line.alignment = .center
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
        let stack = NSStackView(views: [ring, title, state, line, pill, button])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(14, after: ring)
        stack.setCustomSpacing(12, after: line)
        stack.setCustomSpacing(14, after: pill)
        for v in [floor, stack] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            floor.topAnchor.constraint(equalTo: topAnchor), floor.bottomAnchor.constraint(equalTo: bottomAnchor),
            floor.leadingAnchor.constraint(equalTo: leadingAnchor), floor.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
            ring.widthAnchor.constraint(equalToConstant: 56), ring.heightAnchor.constraint(equalToConstant: 56),
            symbol.centerXAnchor.constraint(equalTo: ring.centerXAnchor), symbol.centerYAnchor.constraint(equalTo: ring.centerYAnchor),
            sha.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 9), sha.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -9),
            sha.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2), sha.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2),
        ])
        show(StageWords())
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Only what changed is set: this is called at every look at the rows.
    func show(_ w: StageWords) {
        if title.stringValue != w.title { title.stringValue = w.title }
        if state.stringValue != w.state { state.stringValue = w.state }
        if line.stringValue != w.line { line.stringValue = w.line }
        if sha.stringValue != w.sha { sha.stringValue = w.sha }
        if button.title != w.action { button.title = w.action }
        state.isHidden = w.state.isEmpty
        pill.isHidden = w.sha.isEmpty
        button.isHidden = w.action.isEmpty
        guard words.symbol != w.symbol || words.tone != w.tone || symbol.image == nil else { words = w; return }
        words = w
        let tint: NSColor
        switch w.tone {
        case .bad: tint = Design.record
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
