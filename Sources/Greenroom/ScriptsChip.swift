import AppKit

/// The scripts agents proposed that wait for the person, in the top bar until each is approved or declined (#224).
/// The toast that comes with a proposal goes after 8 s, or under the next one, and the sidebar's line reaches only a
/// proposal from a session's worktree: an agent that polled `scripts` for a sign-in it proposed three times waited 15
/// minutes for an approval nobody had seen. A click opens the review of the one that waits, or a menu of them all.
final class ScriptsChip: NSView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var observer: NSObjectProtocol?
    private(set) var pending: [ScriptProposal] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Design.well.cgColor
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        icon.image = NSImage(systemSymbolName: "scroll", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        icon.contentTintColor = Attention.needs.color
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.textColor = Attention.needs.color
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.init(255), for: .horizontal)
        let row = NSStackView(views: [icon, label])
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 11)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: GlassButtonCell.iconOnly.height),
            widthAnchor.constraint(lessThanOrEqualToConstant: 260),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        isHidden = true
        // Posted on main by every save: the list is the store's cached one, so this costs a filter of ten at most.
        observer = NotificationCenter.default.addObserver(forName: ScriptProposals.changed, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// "sign-in.sh to approve", "3 scripts to approve".
    static func words(_ pending: [ScriptProposal]) -> String? {
        switch pending.count {
        case 0: return nil
        case 1: return "\(pending[0].name) to approve"
        default: return "\(pending.count) scripts to approve"
        }
    }

    /// One proposal in a line: "sign-in.sh: to sign in to the app (replaces the one that waited)".
    static func line(_ p: ScriptProposal) -> String {
        "\(p.name): \(p.why)" + (p.replaced ? " (replaces the one that waited)" : "")
    }

    /// What the chip says, for a check.
    var text: String? { isHidden ? nil : label.stringValue }

    func refresh() {
        pending = ScriptProposals.shared.pending
        let words = Self.words(pending)
        isHidden = words == nil
        label.stringValue = words ?? ""
        toolTip = pending.isEmpty ? nil : "An agent proposed, for you to read and approve:\n" + pending.map(Self.line).joined(separator: "\n")
            + (pending.count == 1 ? "\nClick to review it." : "\nClick to choose one to review.")
        setAccessibilityLabel(words.map { "Proposed scripts: " + $0 } ?? "")
    }

    /// The review of the one that waits, or a menu of them all, newest first.
    func open() {
        refresh()
        if pending.count == 1 { ScriptReviewWindow.show(pending[0]); return }
        guard !pending.isEmpty else { return }
        let menu = NSMenu()
        for p in pending.sorted(by: { $0.date > $1.date }) {
            let why = p.why.count > 70 ? p.why.prefix(69) + "…" : p.why
            let item = NSMenuItem(title: "\(p.name)\(p.replaced ? " (replaced)" : "") — \(why)", action: #selector(review(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = p.id
            item.toolTip = Self.line(p)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.height + 4 : -4), in: self)
    }

    @objc private func review(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let p = ScriptProposals.shared.pending.first(where: { $0.id == id }) else { return }
        ScriptReviewWindow.show(p)
    }

    override func mouseDown(with event: NSEvent) { layer?.backgroundColor = Design.wellOn.cgColor }
    override func mouseUp(with event: NSEvent) {
        layer?.backgroundColor = Design.well.cgColor
        if bounds.contains(convert(event.locationInWindow, from: nil)) { open() }
    }
    override func accessibilityPerformPress() -> Bool { open(); return true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
