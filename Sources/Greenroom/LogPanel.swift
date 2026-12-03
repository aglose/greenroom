import AppKit

/// The chosen simulator's log as it is written: the app's android.util.Log lines and the engine's own.
final class LogPanel: NSView, NSSearchFieldDelegate {
    private enum LevelFilter: Int, CaseIterable {
        case all, error, warn, info, debug
    }

    private enum Severity: Hashable {
        case error, warn, info, debug, other
    }

    private let text = NSTextView()
    private let scroll = NSScrollView()
    private let filter = NSSearchField()
    private var allButton: GlassButton!
    private var errorButton: GlassButton!
    private var warnButton: GlassButton!
    private var infoButton: GlassButton!
    private var debugButton: GlassButton!
    private var activeFilter: LevelFilter = .all

    private var lines: [String] = []
    /// Each line's severity, worked out once when it is read (it was worked out four times a line at every tick).
    private var levels: [Severity] = []
    private var counts: [Severity: Int] = [:]
    /// How many lines the text view holds: new lines are added to it, not the whole text set again.
    private var renderedLines = 0
    private var offset: UInt64 = 0
    /// The first read starts this far from the end of a long log, at a line's start: a log grows all day, and it was
    /// read whole on the main thread at every switch of device, though only the last `limit` lines are kept.
    private static let firstRead: UInt64 = 2 << 20
    private var skipToLine = false
    private var timer: Timer?
    private weak var simulator: Simulator?
    private var lastErrorCount = 0
    private static let limit = 4000

    private static let monoFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private static let errorColor = NSColor(srgbRed: 1.0, green: 0.482, blue: 0.447, alpha: 1) // #FF7B72
    private static let infoColor = NSColor(srgbRed: 0.576, green: 0.773, blue: 0.992, alpha: 1)  // #93C5FD
    private static let debugColor = Design.mute
    private static let defaultColor = Design.ink.withAlphaComponent(0.85)

    /// Fired on the main queue whenever the number of error/fatal (`E`/`F`) lines changes.
    var onErrorCount: ((Int) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)

        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.font = Self.monoFont
        text.textColor = Self.defaultColor
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 12, height: 6)
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true

        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        allButton = makeFilterButton(title: "All", label: "Show all log lines", filter: .all)
        errorButton = makeFilterButton(title: "Errors", label: "Show error log lines", filter: .error)
        warnButton = makeFilterButton(title: "Warn", label: "Show warning log lines", filter: .warn)
        infoButton = makeFilterButton(title: "Info", label: "Show info log lines", filter: .info)
        debugButton = makeFilterButton(title: "Debug", label: "Show debug log lines", filter: .debug)

        filter.placeholderString = "Filter tag or text"
        filter.controlSize = .small
        filter.font = .systemFont(ofSize: 11)
        filter.delegate = self
        filter.translatesAutoresizingMaskIntoConstraints = false

        let clearButton = GlassButton(symbol: "trash", label: "Clear log", style: .well, target: self, action: #selector(clearLog(_:)))
        let copyButton = GlassButton(symbol: "doc.on.doc", label: "Copy shown log", style: .well, target: self, action: #selector(copyLog(_:)))
        for b in [clearButton, copyButton] {
            b.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)

        let topBar = NSStackView(views: [allButton, errorButton, warnButton, infoButton, debugButton, spacer, filter, clearButton, copyButton])
        topBar.orientation = .horizontal
        topBar.alignment = .centerY
        topBar.spacing = 6
        topBar.translatesAutoresizingMaskIntoConstraints = false
        // The dock is as wide as the stage, and a pane on the right can leave the stage narrow: the bar then gives up
        // the filter's width, then its buttons, then clips. It never holds the stage (and so the window) wide, shown
        // or hidden.
        topBar.setClippingResistancePriority(.defaultLow, for: .horizontal)
        for (v, p) in [(copyButton, 300), (clearButton, 310), (debugButton, 320), (infoButton, 330)] as [(NSView, Float)] {
            topBar.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: p), for: v)
        }
        let filterWidth = filter.widthAnchor.constraint(equalToConstant: 190)
        filterWidth.priority = .defaultLow

        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topBar)
        addSubview(scroll)

        let scrollBottom = scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        scrollBottom.priority = .init(250)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            filterWidth,
            filter.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
            filter.widthAnchor.constraint(lessThanOrEqualToConstant: 190),
            scroll.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollBottom,
        ])

        refreshFilterButtons()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func makeFilterButton(title: String, label: String, filter: LevelFilter) -> GlassButton {
        let button = GlassButton(symbol: nil, title: title, label: label, style: .well, target: self, action: #selector(selectFilter(_:)))
        button.tag = filter.rawValue
        button.font = .systemFont(ofSize: 11, weight: .medium)
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    @objc private func selectFilter(_ sender: NSButton) {
        guard let next = LevelFilter(rawValue: sender.tag) else { return }
        activeFilter = next
        refreshFilterButtons()
        render()
    }

    @objc private func clearLog(_ sender: Any?) {
        lines = []
        levels = []
        counts = [:]
        notifyErrorCountIfNeeded()
        refreshFilterButtons()
        render()
    }

    @objc private func copyLog(_ sender: Any?) {
        let content = shown.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
    }

    /// Follows this simulator's log from its start (nil: stops).
    func follow(_ sim: Simulator?) {
        guard sim !== simulator else { return }
        simulator = sim
        lines = []
        levels = []
        counts = [:]
        offset = 0
        skipToLine = false
        if let sim, let size = (try? FileManager.default.attributesOfItem(atPath: sim.log.path)[.size] as? NSNumber)?.uint64Value, size > Self.firstRead {
            offset = size - Self.firstRead
            skipToLine = true
        }
        timer?.invalidate()
        timer = sim == nil ? nil : Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.read() }
        notifyErrorCountIfNeeded()
        refreshFilterButtons()
        render()
        read()
    }

    private func read() {
        guard let sim = simulator, let handle = try? FileHandle(forReadingFrom: sim.log) else { return }
        defer { try? handle.close() }
        try? handle.seek(toOffset: offset)
        var data = handle.readDataToEndOfFile()
        if skipToLine {
            guard let nl = data.firstIndex(of: 10) else { return }
            let start = data.index(after: nl)
            offset += UInt64(start - data.startIndex)
            data = data.subdata(in: start..<data.endIndex)
            skipToLine = false
        }
        guard !data.isEmpty else { return }
        // Whole lines only: the rest is read next time.
        guard let end = data.lastIndex(of: 10) else { return }
        let whole = data[...end]
        offset += UInt64(whole.count)
        let fresh = String(decoding: whole, as: UTF8.self).split(separator: "\n").map(String.init)
            .filter { !$0.contains("[apksim] control ") }   // the engine's echo of every command sent to it
        guard !fresh.isEmpty else { return }
        let freshLevels = fresh.map(Self.severity)
        lines += fresh
        levels += freshLevels
        for l in freshLevels { counts[l, default: 0] += 1 }
        var dropped = 0, droppedShown = 0
        if lines.count > LogPanel.limit {
            dropped = lines.count - LogPanel.limit
            for i in 0..<dropped {
                counts[levels[i], default: 1] -= 1
                if isShown(lines[i], levels[i]) { droppedShown += 1 }
            }
            lines.removeFirst(dropped)
            levels.removeFirst(dropped)
        }
        notifyErrorCountIfNeeded()
        refreshFilterButtons()
        // More new lines than are kept: some were never shown, and the whole text is made again.
        if fresh.count > LogPanel.limit { render(); return }
        append(zip(fresh, freshLevels).filter { isShown($0.0, $0.1) }, droppingFirst: droppedShown)
    }

    private func isShown(_ line: String, _ level: Severity) -> Bool {
        switch activeFilter {
        case .all: break
        case .error: if level != .error { return false }
        case .warn: if level != .warn { return false }
        case .info: if level != .info { return false }
        case .debug: if level != .debug { return false }
        }
        let q = filter.stringValue
        return q.isEmpty || line.localizedCaseInsensitiveContains(q)
    }

    private func attributed(_ line: String, _ level: Severity) -> NSAttributedString {
        NSAttributedString(string: line, attributes: [.font: Self.monoFont, .foregroundColor: Self.color(for: level)])
    }

    /// Adds lines to the end of the text, and takes the first lines that are no longer kept from its start.
    private func append(_ new: [(String, Severity)], droppingFirst drop: Int) {
        guard let storage = text.textStorage, drop > 0 || !new.isEmpty else { return }
        let atEnd = scroll.contentView.bounds.maxY >= (scroll.documentView?.frame.maxY ?? 0) - 30
        storage.beginEditing()
        if drop > 0 {
            let string = storage.string as NSString
            var cut = 0, gone = 0
            while gone < drop, cut < string.length {
                let nl = string.range(of: "\n", range: NSRange(location: cut, length: string.length - cut))
                cut = nl.location == NSNotFound ? string.length : nl.location + 1
                gone += 1
            }
            storage.deleteCharacters(in: NSRange(location: 0, length: cut))
            renderedLines = cut >= string.length ? 0 : max(0, renderedLines - gone)
        }
        let more = NSMutableAttributedString()
        for (line, level) in new {
            if storage.length > 0 || more.length > 0 { more.append(NSAttributedString(string: "\n", attributes: [.font: Self.monoFont])) }
            more.append(attributed(line, level))
        }
        storage.append(more)
        renderedLines += new.count
        storage.endEditing()
        if atEnd { text.scrollToEndOfDocument(nil) }
    }

    /// The lines shown now (for scripted checks).
    var shown: [String] { zip(lines, levels).filter { isShown($0.0, $0.1) }.map(\.0) }

    private static func severity(of line: String) -> Severity {
        if line.contains(" E/") || line.contains(" E ") || line.contains(" F/") || line.contains(" F ")
            || line.hasPrefix("E/") || line.hasPrefix("F/")
            || line.localizedCaseInsensitiveContains("error:") {
            return .error
        }
        if line.contains(" W/") || line.contains(" W ") || line.hasPrefix("W/") {
            return .warn
        }
        if line.contains(" I/") || line.contains(" I ") || line.hasPrefix("I/") {
            return .info
        }
        if line.contains(" D/") || line.contains(" D ") || line.hasPrefix("D/") {
            return .debug
        }
        return .other
    }

    private static func color(for severity: Severity) -> NSColor {
        switch severity {
        case .error: return errorColor
        case .warn: return Design.warning
        case .info: return infoColor
        case .debug: return debugColor
        case .other: return defaultColor
        }
    }

    private func levelCounts() -> (all: Int, error: Int, warn: Int, info: Int, debug: Int) {
        (lines.count, counts[.error] ?? 0, counts[.warn] ?? 0, counts[.info] ?? 0, counts[.debug] ?? 0)
    }

    private func notifyErrorCountIfNeeded() {
        let count = counts[.error] ?? 0
        guard count != lastErrorCount else { return }
        lastErrorCount = count
        if Thread.isMainThread {
            onErrorCount?(count)
        } else {
            DispatchQueue.main.async { [weak self] in self?.onErrorCount?(count) }
        }
    }

    private func refreshFilterButtons() {
        let c = levelCounts()
        allButton.title = c.all > 0 ? "All (\(c.all))" : "All"
        errorButton.title = c.error > 0 ? "Errors (\(c.error))" : "Errors"
        warnButton.title = c.warn > 0 ? "Warn (\(c.warn))" : "Warn"
        infoButton.title = c.info > 0 ? "Info (\(c.info))" : "Info"
        debugButton.title = c.debug > 0 ? "Debug (\(c.debug))" : "Debug"

        allButton.isOn = activeFilter == .all
        errorButton.isOn = activeFilter == .error
        warnButton.isOn = activeFilter == .warn
        infoButton.isOn = activeFilter == .info
        debugButton.isOn = activeFilter == .debug
    }

    private func render() {
        let atEnd = scroll.contentView.bounds.maxY >= (scroll.documentView?.frame.maxY ?? 0) - 30
        let visible = zip(lines, levels).filter { isShown($0.0, $0.1) }
        let attributed = NSMutableAttributedString()
        for (idx, (line, level)) in visible.enumerated() {
            if idx > 0 { attributed.append(NSAttributedString(string: "\n", attributes: [.font: Self.monoFont])) }
            attributed.append(self.attributed(line, level))
        }
        text.textStorage?.setAttributedString(attributed)
        renderedLines = visible.count
        if atEnd { text.scrollToEndOfDocument(nil) }
    }

    func controlTextDidChange(_ note: Notification) { render() }
}
