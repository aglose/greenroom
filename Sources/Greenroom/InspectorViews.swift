import AppKit

/// The inspector's outline: tells which row the pointer is over, and takes ← and → to close and open rows as Finder's
/// list does (NSOutlineView does that itself; nothing is added for it).
final class InspectorOutlineView: NSOutlineView {
    /// The row under the pointer, or -1 when it left.
    var onHoverRow: ((Int) -> Void)?
    private var tracking: NSTrackingArea?
    private var lastHover = -1

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hover(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hover(-1)
    }

    private func hover(_ r: Int) {
        guard r != lastHover else { return }
        lastHover = r
        onHoverRow?(r)
    }
}

/// A row's background: the picked row as the rest of the app marks a choice, the hovered one lightly.
final class InspectorRowView: NSTableRowView {
    var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isHovered, !isSelected else { return }
        Design.well.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 0.5), xRadius: 6, yRadius: 6).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 0.5), xRadius: 6, yRadius: 6)
        Design.accent.withAlphaComponent(0.16).setFill()
        p.fill()
        Design.accent.withAlphaComponent(0.45).setStroke()
        p.lineWidth = 1
        p.stroke()
    }

    override var isEmphasized: Bool { get { false } set {} }
}

/// One row of the tree: what kind of node, its class, id and text, its state, a count when the layer has one.
/// Laid out by hand: a row is made for each row scrolled into view, and re-shown in place when its node changes.
final class InspectorCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("inspector.row")
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let states = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private var shown: InspectorItem.Row?

    private static let symbols: [String: NSImage] = {
        var out: [String: NSImage] = [:]
        for s in ["macwindow", "character.cursor.ibeam", "hand.tap", "textformat", "square.dashed", "exclamationmark.triangle.fill", "square.on.square"] {
            out[s] = NSImage(systemSymbolName: s, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 10.5, weight: .medium))
        }
        return out
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        icon.imageScaling = .scaleProportionallyDown
        for l in [name, states, count] {
            l.lineBreakMode = .byTruncatingTail
            l.maximumNumberOfLines = 1
            l.cell?.truncatesLastVisibleLine = true
            addSubview(l)
        }
        name.font = .systemFont(ofSize: 11.5)
        states.font = .monospacedSystemFont(ofSize: 9.5, weight: .regular)
        states.textColor = Design.mute
        states.alignment = .right
        count.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        count.textColor = Design.warning
        count.alignment = .right
        addSubview(icon)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ row: InspectorItem.Row) {
        guard row != shown else { return }
        shown = row
        let symbol: String
        if row.kind == .window { symbol = "macwindow" }
        else if !row.problems.isEmpty { symbol = "exclamationmark.triangle.fill" }
        else if row.field { symbol = "character.cursor.ibeam" }
        else if row.tappable { symbol = "hand.tap" }
        else if !row.label.isEmpty { symbol = "textformat" }
        else if row.states.contains("compose") { symbol = "square.on.square" }
        else { symbol = "square.dashed" }
        icon.image = Self.symbols[symbol]
        icon.contentTintColor = !row.problems.isEmpty ? Design.warning : row.kind == .window ? Design.ink : row.tappable ? Design.accent : Design.mute

        let dim = row.path || !row.onScreen
        let text = NSMutableAttributedString()
        let ink = dim ? Design.mute : Design.ink
        text.append(NSAttributedString(string: row.simpleClass, attributes: [.foregroundColor: ink, .font: NSFont.systemFont(ofSize: 11.5, weight: row.kind == .window ? .bold : .semibold)]))
        if !row.idName.isEmpty {
            text.append(NSAttributedString(string: " #" + row.idName, attributes: [.foregroundColor: Design.accent.withAlphaComponent(dim ? 0.5 : 0.85), .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)]))
        }
        if !row.detail.isEmpty {
            // A composable's call site, or the layout XML a view came from.
            text.append(NSAttributedString(string: " " + row.detail, attributes: [.foregroundColor: Design.mute.withAlphaComponent(dim ? 0.5 : 0.8), .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)]))
        }
        if !row.label.isEmpty {
            let said = row.kind == .window ? "  " + row.label : "  “" + row.label.replacingOccurrences(of: "\n", with: " ") + "”"
            text.append(NSAttributedString(string: said, attributes: [.foregroundColor: dim ? Design.mute.withAlphaComponent(0.7) : Design.mute, .font: NSFont.systemFont(ofSize: 11.5)]))
        }
        name.attributedStringValue = text
        var words = row.states
        if row.problems.contains(.noLabel) { words.insert("no label", at: 0) }
        if row.problems.contains(.small) { words.insert("small", at: 0) }
        states.stringValue = words.prefix(3).joined(separator: " ")
        states.textColor = row.problems.isEmpty ? Design.mute : Design.warning
        // Compositions · skips, as Layout Inspector's two columns; lit while it is recomposing.
        count.stringValue = row.count.map { "\($0)" + (row.skips.map { " · \($0)" } ?? "") } ?? ""
        count.textColor = row.hot ? Design.onAccent : (row.count ?? 0) > 0 ? Design.warning : Design.mute
        count.drawsBackground = row.hot
        count.backgroundColor = row.hot ? Design.warning : .clear
        count.isHidden = row.count == nil
        wantsLayer = true
        layer?.backgroundColor = row.hot ? Design.warning.withAlphaComponent(0.13).cgColor : nil
        layer?.cornerRadius = 5
        var tip = row.states.joined(separator: ", ")
        if let c = row.count { tip += (tip.isEmpty ? "" : "\n") + "\(c) compositions, \(row.skips ?? 0) skips" + (row.hot ? ": recomposing now" : "") }
        toolTip = tip.isEmpty ? nil : tip
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        icon.frame = CGRect(x: 0, y: (h - 14) / 2, width: 14, height: 14)
        var right = bounds.width - 4
        if !count.isHidden {
            count.sizeToFit()
            let w = max(count.frame.width + (count.drawsBackground ? 6 : 0), 22)
            count.frame = CGRect(x: right - w, y: (h - count.frame.height) / 2, width: w, height: count.frame.height)
            right -= w + 6
        }
        states.sizeToFit()
        let sw = min(states.frame.width, max(bounds.width * 0.4, 0))
        states.frame = CGRect(x: right - sw, y: (h - states.frame.height) / 2, width: sw, height: states.frame.height)
        if sw > 0 { right -= sw + 6 }
        let nh = ceil(name.intrinsicContentSize.height)
        name.frame = CGRect(x: 19, y: (h - nh) / 2, width: max(right - 19, 0), height: nh)
    }
}

/// The picked row's properties: a title with a verdict and the copy button, then its sections of names and values.
/// When the same names come again (the node moved as the screen scrolled) only the values that differ are set.
final class InspectorPropertiesView: NSView {
    var onCopy: (() -> Void)?
    private let title = NSTextField(labelWithString: "No node picked")
    private let verdict = NSTextField(labelWithString: "")
    private let verdictPill = NSView()
    private let subtitle = NSTextField(wrappingLabelWithString: "")
    private let note = NSTextField(labelWithString: "")
    private var copyButton: GlassButton!
    private let scroll = NSScrollView()
    private let stack = InspectorStack()
    private var shown: InspectorProperties?
    private var shape: [[String]] = []
    private var values: [[NSTextField]] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.28).cgColor
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = Design.stroke.cgColor

        title.font = .systemFont(ofSize: 12.5, weight: .semibold)
        title.textColor = Design.ink
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        verdict.font = .systemFont(ofSize: 10.5, weight: .semibold)
        verdictPill.wantsLayer = true
        verdictPill.layer?.cornerRadius = 6
        verdictPill.layer?.borderWidth = 1
        verdict.translatesAutoresizingMaskIntoConstraints = false
        verdictPill.addSubview(verdict)
        NSLayoutConstraint.activate([
            verdict.topAnchor.constraint(equalTo: verdictPill.topAnchor, constant: 2),
            verdict.bottomAnchor.constraint(equalTo: verdictPill.bottomAnchor, constant: -2),
            verdict.leadingAnchor.constraint(equalTo: verdictPill.leadingAnchor, constant: 6),
            verdict.trailingAnchor.constraint(equalTo: verdictPill.trailingAnchor, constant: -6),
        ])
        verdictPill.isHidden = true
        verdictPill.setContentHuggingPriority(.required, for: .horizontal)
        copyButton = GlassButton(symbol: "doc.on.doc", title: "Copy gr", label: "Copy the gr command that taps it", style: .well, target: self, action: #selector(copyPressed))
        copyButton.font = .systemFont(ofSize: 11.5, weight: .medium)
        copyButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
        copyButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        copyButton.isEnabled = false
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let head = NSStackView(views: [title, spacer, verdictPill, copyButton])
        head.alignment = .centerY
        head.spacing = 6
        subtitle.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        subtitle.textColor = Design.mute
        subtitle.maximumNumberOfLines = 2
        note.font = .systemFont(ofSize: 10.5, weight: .medium)
        note.textColor = Design.warning
        note.isHidden = true

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 8, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        ])

        for v in [head, subtitle, note, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            head.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            head.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            head.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            subtitle.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 3),
            subtitle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            subtitle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            note.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 2),
            note.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            note.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The properties to show (nil: `placeholder`), and a note under the title (the node is no longer on screen).
    func show(_ p: InspectorProperties?, placeholder: String = "", note text: String = "") {
        note.stringValue = text
        note.isHidden = text.isEmpty
        guard let p else {
            shown = nil
            title.stringValue = "No node picked"
            title.textColor = Design.mute
            subtitle.stringValue = placeholder
            verdictPill.isHidden = true
            copyButton.isEnabled = false
            rebuild([])
            return
        }
        guard p != shown else { return }
        shown = p
        title.stringValue = p.title
        title.textColor = Design.ink
        subtitle.stringValue = p.subtitle
        copyButton.isEnabled = !p.command.isEmpty
        copyButton.toolTip = p.command.isEmpty ? "Copy the gr command that taps it" : "Copy: " + p.command
        if let v = p.verdict {
            verdictPill.isHidden = false
            let tint = v.ok ? Design.accent : Design.warning
            verdict.stringValue = (v.ok ? "✓ " : "⚠ ") + v.text
            verdict.textColor = tint
            verdictPill.layer?.backgroundColor = tint.withAlphaComponent(0.16).cgColor
            verdictPill.layer?.borderColor = tint.withAlphaComponent(0.4).cgColor
        } else {
            verdictPill.isHidden = true
        }
        let newShape = p.sections.map { [$0.title] + $0.rows.map(\.name) }
        if newShape != shape { rebuild(p.sections) } else { refill(p.sections) }
    }

    var command: String { shown?.command ?? "" }

    private var sectionViews: [String: NSView] = [:]

    /// Scrolls the properties to the first section whose title starts with `title` (a check shows the modifiers).
    func reveal(section title: String) {
        guard let v = sectionViews.first(where: { $0.key.hasPrefix(title) })?.value else { return }
        layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(v.frame.minY - 4, stack.frame.height - scroll.contentView.bounds.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func rebuild(_ sections: [InspectorProperties.Section]) {
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        shape = sections.map { [$0.title] + $0.rows.map(\.name) }
        values = []
        sectionViews = [:]
        for s in sections {
            let head = NSTextField(labelWithString: s.title.uppercased())
            head.font = .systemFont(ofSize: 9.5, weight: .semibold)
            head.textColor = Design.mute
            var fields: [NSTextField] = []
            var gridRows: [[NSView]] = []
            for r in s.rows {
                let key = NSTextField(labelWithString: r.name)
                key.font = .systemFont(ofSize: 10.5, weight: .medium)
                key.textColor = Design.mute
                let value = NSTextField(wrappingLabelWithString: r.value)
                value.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
                value.isSelectable = true
                value.maximumNumberOfLines = 4
                value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                value.preferredMaxLayoutWidth = valueWidth
                tone(value, r.tone)
                fields.append(value)
                gridRows.append([key, value])
            }
            let grid = NSGridView(views: gridRows)
            grid.rowSpacing = 3
            grid.columnSpacing = 10
            grid.column(at: 0).width = 74
            grid.column(at: 0).xPlacement = .leading
            grid.column(at: 1).xPlacement = .fill
            for i in 0..<grid.numberOfRows { grid.row(at: i).yPlacement = .top }
            let section = NSStackView(views: [head, grid])
            section.orientation = .vertical
            section.alignment = .leading
            section.spacing = 4
            stack.addArrangedSubview(section)
            sectionViews[s.title] = section
            section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            grid.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
            values.append(fields)
        }
    }

    /// How wide a value may be before it wraps: the panel's width less the names' column. A wrapping label is told it,
    /// or it sizes itself to one line of a width it guessed and is cut off.
    private var valueWidth: CGFloat { max(scroll.contentSize.width - 74 - 10 - 4, 80) }

    override func layout() {
        super.layout()
        let w = valueWidth
        for f in values.joined() where abs(f.preferredMaxLayoutWidth - w) > 0.5 { f.preferredMaxLayoutWidth = w }
    }

    private func refill(_ sections: [InspectorProperties.Section]) {
        for (s, section) in sections.enumerated() {
            for (r, row) in section.rows.enumerated() where r < values[s].count {
                let field = values[s][r]
                if field.stringValue != row.value { field.stringValue = row.value }
                tone(field, row.tone)
            }
        }
    }

    private func tone(_ f: NSTextField, _ t: InspectorProperties.Row.Tone) {
        let c: NSColor
        switch t {
        case .plain: c = Design.ink
        case .mute: c = Design.mute
        case .warning: c = Design.warning
        case .good: c = Design.accent
        }
        if f.textColor != c { f.textColor = c }
    }

    @objc private func copyPressed() { onCopy?() }
}

/// A stack laid out from the top, as a scroll view's document should be.
final class InspectorStack: NSStackView {
    override var isFlipped: Bool { true }
}
