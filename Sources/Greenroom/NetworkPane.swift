import AppKit

/// The chosen simulator's requests as they happen: conditions to apply, a filter, the list with a waterfall, and the
/// selected exchange's headers and bodies (asked of the engine when it is selected). Floats over the stage on glass.
final class NetworkPane: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let glass = GlassView(radius: 18)
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let filter = NSSearchField()
    private let count = NSTextField(labelWithString: "")
    private var conditionButtons: [GlassButton] = []
    private let detailTitle = NSTextField(labelWithString: "")
    private let detailStatus = NSTextField(labelWithString: "")
    private var tabButtons: [GlassButton] = []
    private let detailText = NSTextView()
    private let empty = NSTextField(wrappingLabelWithString: "")
    private weak var simulator: Simulator?
    private var shown: [NetEvent] = []
    private var detail: [String: Any]?
    private var tab = 2   // Headers, Request, Response
    private var condition = "online"
    /// The request under the timeline's playhead, marked in the list.
    private(set) var atPlayhead: Int?
    /// Called when a request is picked in the list (not when the timeline picks one).
    var onSelect: ((NetEvent) -> Void)?
    private var revealing = false
    /// The engine's rules (mocks, failures, delays, patches), shown as chips above the list.
    private let rulesStrip = NSStackView()
    private let rulesFlow = NSStackView()
    private let rulesHead = NSStackView()
    private var rulesHeight: NSLayoutConstraint!
    /// The addresses this app is expected not to reach (ExpectedUnreachable), each with its undo, under the rules.
    private let expectedRow = NSStackView()
    private let expectedFlow = FlippedStack()
    private var expectedHeight: NSLayoutConstraint!
    private var expected: [String] = []
    /// Called when one was taken back.
    var onExpectedChange: (() -> Void)?
    private(set) var rules: [[String: Any]] = []
    /// Called whenever the active mock/patch rule count changes.
    var onRulesChange: ((Int) -> Void)?
    var onClose: (() -> Void)?
    private var actionButtons: [GlassButton] = []
    private var selectedEvent: NetEvent?
    private var ruleTimer: Timer?
    private let editor = NSPopover()

    private static let conditions = [("online", "Online"), ("3g", "3G"), ("lossy", "Lossy"), ("offline", "Offline")]
    private static let columns: [(String, String, CGFloat)] = [("method", "Method", 66), ("url", "Request", 210), ("status", "Status", 50),
                                                               ("size", "Size", 74), ("time", "Time", 60), ("fall", "Waterfall", 84)]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        let title = NSTextField(labelWithString: "Network")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = Design.ink
        count.font = .systemFont(ofSize: 12)
        count.textColor = Design.mute
        conditionButtons = Self.conditions.map { id, name in
            let b = GlassButton(symbol: nil, title: name, label: "Network conditions: \(name)", target: self, action: #selector(conditionPicked(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(id)
            return b
        }
        filter.placeholderString = "Filter by host, path or status"
        filter.controlSize = .small
        filter.delegate = self

        for (id, _, width) in Self.columns {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.width = width
            c.minWidth = id == "url" ? 120 : width
            c.resizingMask = id == "url" ? .autoresizingMask : []
            table.addTableColumn(c)
        }
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.rowHeight = 28
        table.intercellSpacing = NSSize(width: 8, height: 0)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false

        let heads = NSStackView(views: Self.columns.map { _, name, width in
            let l = NSTextField(labelWithString: name)
            l.font = .systemFont(ofSize: 11, weight: .semibold)
            l.textColor = Design.mute
            if name != "Request" { l.widthAnchor.constraint(equalToConstant: width).isActive = true }
            else { l.setContentHuggingPriority(.init(1), for: .horizontal) }
            return l
        })
        heads.spacing = 8

        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(white: 0, alpha: 0.3).cgColor
        card.layer?.cornerRadius = 12
        card.layer?.cornerCurve = .continuous
        card.layer?.borderWidth = 1
        card.layer?.borderColor = Design.stroke.cgColor
        detailTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        detailTitle.textColor = Design.ink
        detailTitle.lineBreakMode = .byTruncatingMiddle
        detailTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailStatus.font = .systemFont(ofSize: 12, weight: .semibold)
        tabButtons = ["Headers", "Request", "Response"].enumerated().map { i, name in
            let b = GlassButton(symbol: nil, title: name, label: name, target: self, action: #selector(tabPicked(_:)))
            b.tag = i
            return b
        }
        detailText.isEditable = false
        detailText.isRichText = true
        detailText.drawsBackground = false
        detailText.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        detailText.textColor = Design.ink
        detailText.textContainerInset = NSSize(width: 4, height: 6)
        detailText.autoresizingMask = [.width]
        let detailScroll = NSScrollView()
        detailScroll.documentView = detailText
        detailScroll.drawsBackground = false
        detailScroll.hasVerticalScroller = true
        detailScroll.autohidesScrollers = true
        let tabs = NSStackView(views: tabButtons)
        tabs.spacing = 2
        let detailHead = NSStackView(views: [detailTitle, detailStatus, NSView(), tabs])
        detailHead.spacing = 8
        // What can be done to this request from now on: the engine answers it, fails it, slows it or patches it.
        actionButtons = [
            ("Mock response…", "theatermasks", #selector(mockPicked(_:))),
            ("Fail", "exclamationmark.octagon", #selector(failPicked(_:))),
            ("Slow by 3 s", "tortoise", #selector(slowPicked(_:))),
            ("Patch JSON…", "curlybraces", #selector(patchPicked(_:))),
        ].map { name, symbol, action in
            let b = GlassButton(symbol: symbol, title: name, label: name, style: .well, target: self, action: action)
            b.font = .systemFont(ofSize: 12, weight: .medium)
            b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            return b
        }
        let actionRow = NSStackView(views: actionButtons)
        actionRow.spacing = 6
        for v in [detailHead, detailScroll, actionRow] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(v) }

        empty.font = .systemFont(ofSize: 13)
        empty.textColor = Design.mute
        empty.alignment = .center
        empty.stringValue = "Requests show here as the app makes them. They are read from the app's own connections as they pass: nothing to set up and nothing changed."

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let close = GlassButton(symbol: "xmark", label: "Close Network", style: .plain, target: self, action: #selector(closePressed))
        close.heightAnchor.constraint(equalToConstant: 26).isActive = true
        let top = NSStackView(views: [title, count, spacer] + conditionButtons + [close])
        top.spacing = 4
        let rulesTitle = NSTextField(labelWithString: "Rules")
        rulesTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        rulesTitle.textColor = Design.difference
        let clear = GlassButton(symbol: nil, title: "Clear all", label: "Remove every rule", target: self, action: #selector(clearRules(_:)))
        clear.font = .systemFont(ofSize: 12, weight: .medium)
        clear.heightAnchor.constraint(equalToConstant: 24).isActive = true
        rulesFlow.orientation = .vertical
        rulesFlow.alignment = .leading
        rulesFlow.spacing = 4
        for v in [rulesTitle, NSView(), clear] { rulesHead.addArrangedSubview(v) }
        let expectedHead = NSTextField(labelWithString: "Not warned about")
        expectedHead.font = .systemFont(ofSize: 12, weight: .semibold)
        expectedHead.textColor = Design.mute
        expectedHead.toolTip = "Addresses this app is expected not to reach: the stage doesn't warn about them"
        expectedFlow.orientation = .vertical
        expectedFlow.alignment = .leading
        expectedFlow.spacing = 4
        // A few at a time, so that many of them don't take the pane from the requests.
        let expectedScroll = NSScrollView()
        expectedScroll.documentView = expectedFlow
        expectedScroll.drawsBackground = false
        expectedScroll.hasVerticalScroller = true
        expectedScroll.autohidesScrollers = true
        expectedFlow.translatesAutoresizingMaskIntoConstraints = false
        expectedHeight = expectedScroll.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            expectedHeight,
            expectedScroll.widthAnchor.constraint(equalTo: expectedFlow.widthAnchor, constant: 12),
            expectedFlow.topAnchor.constraint(equalTo: expectedScroll.contentView.topAnchor),
            expectedFlow.leadingAnchor.constraint(equalTo: expectedScroll.contentView.leadingAnchor),
        ])
        let expectedList = NSStackView(views: [expectedHead, expectedScroll])
        expectedList.orientation = .vertical
        expectedList.alignment = .leading
        expectedList.spacing = 6
        for v in [expectedList, NSView()] { expectedRow.addArrangedSubview(v) }
        rulesStrip.orientation = .vertical
        rulesStrip.alignment = .width
        rulesStrip.spacing = 6
        rulesStrip.addArrangedSubview(rulesHead)
        rulesStrip.addArrangedSubview(rulesFlow)
        rulesStrip.addArrangedSubview(expectedRow)
        updateStrip()
        for v in [top, filter, rulesStrip, heads, scroll, empty, card] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor), glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor), glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            top.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            filter.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
            filter.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            filter.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            rulesStrip.topAnchor.constraint(equalTo: filter.bottomAnchor, constant: 10),
            rulesStrip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            rulesStrip.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            heads.topAnchor.constraint(equalTo: rulesStrip.bottomAnchor, constant: 10),
            heads.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            heads.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            scroll.topAnchor.constraint(equalTo: heads.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            scroll.heightAnchor.constraint(equalTo: heightAnchor, multiplier: 0.42),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -40),
            card.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            detailHead.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            detailHead.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            detailHead.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            detailScroll.topAnchor.constraint(equalTo: detailHead.bottomAnchor, constant: 8),
            detailScroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            detailScroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            detailScroll.bottomAnchor.constraint(equalTo: actionRow.topAnchor, constant: -8),
            actionRow.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            actionRow.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])
        refreshButtons()
        reload()
        showDetail()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Lists this simulator's requests from now on (nil: none).
    func follow(_ sim: Simulator?) {
        guard sim !== simulator else { return }
        simulator?.activity.onRequests = nil
        simulator = sim
        sim?.activity.onRequests = { [weak self] in self?.reload() }
        detail = nil
        atPlayhead = nil
        selectedEvent = nil
        rules = []
        // Each simulator numbers its requests from 1: the last one's #12 selected was this one's #12, showing the
        // last one's headers and bodies.
        revealing = true
        table.deselectAll(nil)
        shown = []
        revealing = false
        reload()
        showDetail()
        refreshRules()
        showExpected()
        // Hit counts change as the app makes requests: looked at every few seconds while the pane follows a device.
        ruleTimer?.invalidate()
        ruleTimer = sim == nil ? nil : Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            if self?.rules.isEmpty == false { self?.refreshRules() }
        }
    }

    /// The followed app has restarted its own process and runs again: its rules and the condition went with it. Says
    /// which there were.
    @discardableResult
    func appRestarted(_ sim: Simulator) -> [String] {
        guard sim === simulator else { return [] }
        let had = (rules.isEmpty ? [] : ["network rules"]) + (condition == "online" ? [] : ["network condition"])
        condition = "online"
        refreshButtons()
        refreshRules()
        reload()
        return had
    }

    func reload() {
        let all = simulator?.activity.requests ?? []
        let f = filter.stringValue.trimmingCharacters(in: .whitespaces)
        let selectedID = table.selectedRow >= 0 && table.selectedRow < shown.count ? shown[table.selectedRow].id : nil
        let atEnd = scroll.contentView.bounds.maxY >= table.frame.maxY - 40
        shown = f.isEmpty ? all : all.filter { $0.url.localizedCaseInsensitiveContains(f) || String($0.status) == f || $0.method.localizedCaseInsensitiveContains(f) }
        count.stringValue = all.isEmpty ? "" : (shown.count == all.count ? "\(all.count)" : "\(shown.count) of \(all.count)")
        empty.isHidden = !all.isEmpty
        // With no device the pane said requests would show, and its Online/3G/Offline buttons sent to nothing.
        empty.stringValue = simulator == nil
            ? "No app is running. Open one, or select its device, to see the requests it makes."
            : "Requests show here as the app makes them. They are read from the app's own connections as they pass: nothing to set up and nothing changed."
        if conditionButtons.contains(where: { $0.isEnabled != (simulator != nil) }) { refreshButtons() }
        revealing = true
        table.reloadData()
        var lost = false
        if let id = selectedID, let i = shown.firstIndex(where: { $0.id == id }) { table.selectRowIndexes([i], byExtendingSelection: false) }
        else if selectedID != nil {
            // A filter hid it: the row left selected would be another request, which Mock and Fail would act on.
            table.deselectAll(nil)
            selectedEvent = nil
            detail = nil
            lost = true
        }
        revealing = false
        if lost { showDetail() }
        if atEnd, selectedID == nil, !shown.isEmpty { table.scrollRowToVisible(shown.count - 1) }
    }

    /// Selects the request at this moment (the one under way then, else the nearest to start), from the timeline.
    func reveal(at time: Date) {
        guard !shown.isEmpty else { return }
        let hit = shown.last { $0.start <= time && $0.end.addingTimeInterval(0.05) >= time }
            ?? shown.min { abs($0.start.timeIntervalSince(time)) < abs($1.start.timeIntervalSince(time)) }
        guard let hit, let i = shown.firstIndex(where: { $0.id == hit.id }) else { return }
        atPlayhead = hit.id
        revealing = true
        table.selectRowIndexes([i], byExtendingSelection: false)
        table.scrollRowToVisible(i)
        revealing = false
        table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<shown.count), columnIndexes: [1])
        load(hit)
    }

    // MARK: Conditions

    @objc private func conditionPicked(_ sender: GlassButton) {
        guard let id = sender.identifier?.rawValue, let sim = simulator else { return }
        sim.send("network \(id)") { [weak self] answer in
            guard let self, !answer.hasPrefix("error") else { return }
            self.condition = id
            self.refreshButtons()
        }
    }

    private func refreshButtons() {
        for b in conditionButtons {
            // The chosen condition is lit: green while online, the warning tint while the network is held back.
            // With no device none is lit: a lit button that could not be pressed was green with no legible title.
            let on = simulator != nil && b.identifier?.rawValue == condition
            b.style = on && condition != "online" ? .record : .plain
            b.isOn = on
            b.isEnabled = simulator != nil
        }
        for b in tabButtons { b.isOn = b.tag == tab }
    }

    func controlTextDidChange(_ note: Notification) { reload() }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let r = RoundRow()
        r.striped = row % 2 == 1
        return r
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let e = shown[row]
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        func label(_ s: String, _ color: NSColor = Design.ink, font: NSFont = mono) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.font = font
            l.textColor = color
            l.lineBreakMode = .byTruncatingTail
            return l
        }
        // Each cell's text sits on the row's middle line.
        func centred(_ l: NSView) -> NSView {
            let box = NSView()
            l.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(l)
            NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: box.leadingAnchor), l.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                                         l.centerYAnchor.constraint(equalTo: box.centerYAnchor)])
            return box
        }
        switch column?.identifier.rawValue {
        case "method":
            let color: NSColor = e.method == "GET" ? Design.accent : e.method == "CONNECT" || e.method == "DNS" ? Design.mute : NSColor(srgbRed: 0.5, green: 0.72, blue: 1, alpha: 1)
            return centred(label(e.method, color))
        case "url":
            // One line, cut in the middle. An attributed string draws with its own paragraph style, not the field's
            // line break mode, so without one a long address wrapped onto a second line that spilled over the rows
            // above and below it. The host is dimmed so the path, which is what tells requests apart, reads first.
            let one = NSMutableParagraphStyle()
            one.lineBreakMode = .byTruncatingMiddle
            let url = e.shortURL
            let cut = url.firstIndex(of: "/") ?? url.endIndex
            let text = NSMutableAttributedString(string: String(url[..<cut]), attributes: [.font: mono, .foregroundColor: Design.mute])
            text.append(NSAttributedString(string: String(url[cut...]), attributes: [.font: mono, .foregroundColor: Design.ink]))
            func tag(_ s: String, _ color: NSColor) {
                text.append(NSAttributedString(string: "  " + s, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: color]))
            }
            if e.id == atPlayhead { tag("at playhead", NSColor(srgbRed: 1, green: 0.70, blue: 0.68, alpha: 1)) }
            if e.mocked { tag("rule", Design.difference) }
            text.addAttribute(.paragraphStyle, value: one, range: NSRange(location: 0, length: text.length))
            let l = label("")
            l.attributedStringValue = text
            l.lineBreakMode = .byTruncatingMiddle
            l.maximumNumberOfLines = 1
            l.cell?.wraps = false
            l.toolTip = e.url
            return centred(l)
        case "status":
            let s = e.status == 0 ? "failed" : String(e.status)
            return centred(label(s, e.failed ? NSColor(srgbRed: 1, green: 0.48, blue: 0.44, alpha: 1) : Design.ink))
        case "size": return centred(label(Self.bytes(e.respBytes), Design.mute))
        case "time": return centred(label(e.ms >= 1000 ? String(format: "%.1f s", Double(e.ms) / 1000) : "\(e.ms) ms", Design.mute))
        default:
            let first = shown.first?.start ?? e.start
            let last = shown.map(\.end).max() ?? e.end
            let span = max(last.timeIntervalSince(first), 0.001)
            let bar = WaterfallBar()
            bar.from = e.start.timeIntervalSince(first) / span
            bar.to = e.end.timeIntervalSince(first) / span
            bar.color = e.failed ? NSColor(srgbRed: 1, green: 0.48, blue: 0.44, alpha: 1) : e.mocked ? Design.difference : e.ms > 1000 ? Design.warning : Design.accent
            return bar
        }
    }

    func tableViewSelectionDidChange(_ note: Notification) {
        guard !revealing else { return }
        let row = table.selectedRow
        guard row >= 0, row < shown.count else { detail = nil; showDetail(); return }
        let e = shown[row]
        load(e)
        onSelect?(e)
    }

    static func bytes(_ n: Int) -> String {
        if n < 0 { return "?" }
        if n < 1024 { return "\(n) B" }
        if n < 1024 * 1024 { return String(format: "%.1f kB", Double(n) / 1024) }
        return String(format: "%.1f MB", Double(n) / 1024 / 1024)
    }

    // MARK: Detail

    private func load(_ e: NetEvent) {
        selectedEvent = e
        updateActions()
        detailTitle.stringValue = "\(e.method) \(e.shortURL)"
        detailStatus.stringValue = e.status == 0 ? "failed" : String(e.status)
        detailStatus.textColor = e.failed ? NSColor(srgbRed: 1, green: 0.6, blue: 0.56, alpha: 1) : Design.accent
        detail = nil
        detailText.string = "Loading…"
        guard let sim = simulator else { return }
        guard let its = sim.activity.engineID(of: e.id) else {
            detailText.string = "The app has restarted its own process since: this request's headers and bodies are gone."
            return
        }
        sim.send("network detail \(its)") { [weak self] answer in
            // An answer for a request no longer shown (another device, another row) is not this one's.
            guard let self, sim === self.simulator, self.selectedEvent?.id == e.id else { return }
            if answer.hasPrefix("error") { self.detailText.string = answer.replacingOccurrences(of: "error: ", with: ""); return }
            self.detail = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any]
            self.showDetail()
        }
    }

    // MARK: Rules

    private func updateActions() {
        let ok = selectedEvent.map { $0.method != "CONNECT" && $0.method != "DNS" } ?? false
        for b in actionButtons { b.isEnabled = ok }
    }

    /// The selected request's address as a rule pattern: its query (which changes from call to call) becomes `*`.
    private func pattern(_ e: NetEvent) -> String {
        var url = e.url
        if let q = url.firstIndex(of: "?") { url = String(url[..<q]) + "*" }
        return url.replacingOccurrences(of: " ", with: "%20")
    }

    /// Adds a rule; `kind` is a status, `patch`, or `0` (the server's answer, delayed).
    func addRule(method: String, pattern: String, kind: String, latency: Int, type: String, body: Data) {
        guard let sim = simulator else { return }
        let b64 = body.isEmpty ? "-" : body.base64EncodedString()
        sim.send("network rule add \(method) \(pattern) \(kind) \(latency) \(type) \(b64)") { [weak self] answer in
            guard let self else { return }
            if answer.hasPrefix("error") { self.say(answer.replacingOccurrences(of: "error: ", with: ""), problem: true) }
            else { self.say("Rule added: the next matching request gets it (the app's connections to that host are reopened)") }
            self.refreshRules()
        }
    }

    var onSay: ((String, Bool) -> Void)?
    private func say(_ text: String, problem: Bool = false) { onSay?(text, problem) }

    /// Selects the latest request whose address contains `text` (for scripted checks).
    func debugSelect(containing text: String) {
        guard let i = shown.lastIndex(where: { $0.url.contains(text) && $0.method == "GET" }) else { return }
        table.selectRowIndexes([i], byExtendingSelection: false)
    }
    func debugFail() { failPicked(nil) }
    func debugMock(body: String) {
        guard let e = selectedEvent else { return }
        addRule(method: e.method, pattern: pattern(e), kind: "200", latency: 0, type: "text/plain", body: Data(body.utf8))
    }

    @objc private func failPicked(_ sender: Any?) {
        guard let e = selectedEvent else { return }
        let body = Data(#"{"error":"a failure Greenroom made up"}"#.utf8)
        addRule(method: e.method, pattern: pattern(e), kind: "503", latency: 0, type: "application/json", body: body)
    }

    @objc private func slowPicked(_ sender: Any?) {
        guard let e = selectedEvent else { return }
        addRule(method: e.method, pattern: pattern(e), kind: "0", latency: 3000, type: "-", body: Data())
    }

    @objc private func mockPicked(_ sender: NSButton) { openEditor(sender, patch: false) }
    @objc private func patchPicked(_ sender: NSButton) { openEditor(sender, patch: true) }

    /// The editor for a mock (status, type, body: the real answer to start from) or a patch (a JSON merge patch).
    private func openEditor(_ anchor: NSView, patch: Bool) {
        guard let e = selectedEvent else { return }
        let view = RuleEditor(patch: patch, event: e, realBody: patch ? nil : responseText(), realType: e.type)
        view.onAdd = { [weak self] status, type, body in
            guard let self else { return }
            self.editor.close()
            self.addRule(method: e.method, pattern: self.pattern(e), kind: patch ? "patch" : String(status), latency: 0,
                         type: patch ? "-" : type, body: Data(body.utf8))
        }
        view.onCancel = { [weak self] in self?.editor.close() }
        let vc = NSViewController()
        vc.view = view
        editor.contentViewController = vc
        editor.behavior = .transient
        editor.appearance = NSAppearance(named: .darkAqua)
        editor.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    /// The selected exchange's response body as text, if it is text.
    private func responseText() -> String? {
        guard let d = detail, let data = Data(base64Encoded: d["respBody"] as? String ?? ""), !data.isEmpty else { return nil }
        if let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .withoutEscapingSlashes]) {
            return String(decoding: pretty, as: UTF8.self)
        }
        return String(data: data, encoding: .utf8)
    }

    func refreshRules() {
        guard let sim = simulator else { showRules([]); return }
        sim.send("network rule list") { [weak self] answer in
            // (An app that is restarting says nothing of its rules: they are asked for when it is back.)
            guard let self, sim === self.simulator, !Simulator.isRestart(answer) else { return }
            let list = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [[String: Any]] ?? []
            self.showRules(list)
        }
    }

    private func showRules(_ list: [[String: Any]]) {
        rules = list
        rulesFlow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for r in list {
            let id = r["id"] as? Int ?? 0
            let status = r["status"] as? Int ?? 0
            let what: String
            if r["patch"] as? Bool == true { what = "patched" }
            else if r["forward"] != nil { what = "forwarded" }
            else if status > 0 { what = "answers \(status)" }
            else { what = "+\((r["latencyMs"] as? Int ?? 0) / 1000) s" }
            let pattern = (r["pattern"] as? String ?? "").replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
            let hits = r["hits"] as? Int ?? 0
            let text = "\(r["method"] as? String ?? "*") \(pattern)  →  \(what)  ·  \(hits) hit\(hits == 1 ? "" : "s")"
            rulesFlow.addArrangedSubview(chip(text, color: Design.difference, remove: "Remove this rule") { [weak self] in
                self?.simulator?.send("network rule remove \(id)") { _ in self?.refreshRules() }
            })
        }
        updateStrip()
        onRulesChange?(list.count)
    }

    /// Lists the addresses the followed app is expected not to reach. They are no rules: the engine knows nothing of them.
    func showExpected() {
        expected = simulator?.package.map { ExpectedUnreachable.addresses(of: $0) } ?? []
        expectedFlow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for address in expected {
            expectedFlow.addArrangedSubview(chip(address, color: Design.mute, remove: "Warn about \(address) again") { [weak self] in
                guard let self, let package = self.simulator?.package else { return }
                ExpectedUnreachable.remove(address, of: package)
                self.showExpected()
                self.onExpectedChange?()
            })
        }
        expectedHeight.constant = min(expectedFlow.fittingSize.height, 82)   // a row cut in half says there are more
        updateStrip()
    }

    /// The strip has the rules, the expected addresses, or both; hidden with neither (the rules' head keeps its place).
    private func updateStrip() {
        rulesHead.isHidden = rules.isEmpty && !expected.isEmpty
        rulesFlow.isHidden = rules.isEmpty && !expected.isEmpty
        expectedRow.isHidden = expected.isEmpty
        rulesStrip.isHidden = rules.isEmpty && expected.isEmpty
    }

    /// A line of the strip, with the × that takes it away.
    private func chip(_ text: String, color: NSColor, remove: String, onRemove: @escaping () -> Void) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = Design.ink
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let button = GlassButton(symbol: "xmark", label: remove, target: nil, action: nil)
        button.onPress = onRemove
        let chip = NSStackView(views: [label, button])
        chip.spacing = 4
        chip.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 0)
        chip.wantsLayer = true
        chip.layer?.backgroundColor = color.withAlphaComponent(0.14).cgColor
        chip.layer?.cornerRadius = 8
        chip.widthAnchor.constraint(lessThanOrEqualToConstant: 560).isActive = true
        return chip
    }

    func clearAllRules() {
        clearRules(nil)
    }

    @objc private func clearRules(_ sender: Any?) {
        simulator?.send("network rule clear") { [weak self] _ in self?.refreshRules() }
    }

    @objc private func closePressed() { onClose?() }

    @objc private func tabPicked(_ sender: GlassButton) {
        tab = sender.tag
        refreshButtons()
        showDetail()
    }

    private func showDetail() {
        updateActions()
        guard let d = detail else {
            if table.selectedRow < 0 {
                detailTitle.stringValue = "No request selected"
                detailStatus.stringValue = ""
                detailText.string = "Pick a request to see its headers and bodies, or scrub the timeline to the moment it was made."
            }
            return
        }
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let out = NSMutableAttributedString()
        func line(_ s: String, _ color: NSColor = Design.ink) { out.append(NSAttributedString(string: s + "\n", attributes: [.font: mono, .foregroundColor: color])) }
        func headers(_ key: String) {
            for h in d[key] as? [[String]] ?? [] where h.count == 2 {
                out.append(NSAttributedString(string: h[0] + ": ", attributes: [.font: mono, .foregroundColor: NSColor(srgbRed: 0.5, green: 0.72, blue: 1, alpha: 1)]))
                line(h[1])
            }
        }
        switch tab {
        case 0:
            line("Request", Design.mute); headers("reqHeaders"); line("")
            line("Response", Design.mute); headers("respHeaders")
            if d["trailers"] != nil { line(""); line("Trailers", Design.mute); headers("trailers") }
            if let e = d["error"] as? String { line(""); line("Error: " + e, NSColor(srgbRed: 1, green: 0.6, blue: 0.56, alpha: 1)) }
        default:
            let side = tab == 1 ? "req" : "resp"
            let data = Data(base64Encoded: d["\(side)Body"] as? String ?? "") ?? Data()
            if data.isEmpty { line(tab == 1 ? "No request body." : "No response body.", Design.mute) }
            else if let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
                    let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                line(String(decoding: pretty, as: UTF8.self))
            } else if let text = String(data: data, encoding: .utf8) {
                // Pages often start with blank lines; and a very long body is shown in part, so the pane stays quick.
                let trimmed = text.drop { $0.isWhitespace || $0.isNewline }
                line(String(trimmed.prefix(65_536)))
                if trimmed.count > 65_536 { line("(the first 64 kB of \(Self.bytes(data.count)) shown)", Design.mute) }
            } else {
                line("\(Self.bytes(data.count)) of binary data", Design.mute)
            }
            if d["\(side)Cut"] as? Bool == true { line("(cut: only the first part of the body is kept)", Design.mute) }
        }
        detailText.textStorage?.setAttributedString(out)
    }
}

/// A request's span within the visible list's time, as a rounded bar.
private final class WaterfallBar: NSView {
    var from = 0.0, to = 0.0
    var color = Design.accent
    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let x = CGFloat(from) * w
        let width = max(5, CGFloat(to - from) * w)
        let r = NSRect(x: min(x, w - 3), y: bounds.midY - 3, width: min(width, w - min(x, w - 3)), height: 6)
        color.setFill()
        NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
    }
}

/// A selected row as a soft rounded tint rather than the system's bar.
private final class RoundRow: NSTableRowView {
    /// Every other row is faintly lighter, so the eye stays on one request across the columns.
    var striped = false
    override func drawBackground(in dirtyRect: NSRect) {
        guard striped else { return }
        NSColor(white: 1, alpha: 0.04).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 0), xRadius: 6, yRadius: 6).fill()
    }
    override func drawSelection(in dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 2, dy: 1)
        Design.accent.withAlphaComponent(0.16).setFill()
        let p = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        p.fill()
        Design.accent.withAlphaComponent(0.45).setStroke()
        p.lineWidth = 1
        p.stroke()
    }
    override var isEmphasized: Bool { get { false } set {} }
}

/// The form for a new mock (status, content type, body) or patch (a JSON merge patch over the real answer).
final class RuleEditor: NSView {
    var onAdd: ((Int, String, String) -> Void)?
    var onCancel: (() -> Void)?
    private let status = NSTextField(string: "200")
    private let type = NSTextField(string: "application/json")
    private let body = NSTextView()
    private let patch: Bool

    init(patch: Bool, event: NetEvent, realBody: String?, realType: String?) {
        self.patch = patch
        super.init(frame: NSRect(x: 0, y: 0, width: 460, height: 380))
        let title = NSTextField(labelWithString: patch ? "Patch the answer to \(event.method) \(event.shortURL)" : "Mock the answer to \(event.method) \(event.shortURL)")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        let hint = NSTextField(wrappingLabelWithString: patch
            ? "A JSON merge patch: its keys replace the server's, null removes one. The real request still goes out."
            : "The engine answers in the server's place; nothing leaves the Mac for this request. Starts from the real answer.")
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        status.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        type.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        if let realType { type.stringValue = realType.split(separator: ";").first.map(String.init) ?? realType }
        body.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        body.isRichText = false
        body.isAutomaticQuoteSubstitutionEnabled = false
        body.string = patch ? "{\n  \"name\": \"Changed by Greenroom\"\n}" : (realBody ?? "{\n  \"ok\": true\n}")
        let scroll = NSScrollView()
        scroll.documentView = body
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        body.autoresizingMask = [.width]
        func labelled(_ name: String, _ field: NSView, _ width: CGFloat) -> NSView {
            let l = NSTextField(labelWithString: name)
            l.font = .systemFont(ofSize: 12)
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            return NSStackView(views: [l, field])
        }
        let fields = NSStackView(views: patch ? [] : [labelled("Status", status, 60), labelled("Type", type, 220)])
        fields.spacing = 16
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelled))
        cancel.keyEquivalent = "\u{1b}"
        let add = NSButton(title: patch ? "Add patch" : "Add mock", target: self, action: #selector(added))
        add.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, add])
        let column = NSStackView(views: [title, hint, fields, scroll, buttons])
        column.orientation = .vertical
        column.alignment = .width
        column.spacing = 10
        column.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor), column.bottomAnchor.constraint(equalTo: bottomAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor), column.trailingAnchor.constraint(equalTo: trailingAnchor),
            widthAnchor.constraint(equalToConstant: 460), scroll.heightAnchor.constraint(equalToConstant: 200),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func cancelled() { onCancel?() }
    @objc private func added() {
        let code = Int(status.stringValue.trimmingCharacters(in: .whitespaces)) ?? 200
        onAdd?(code, type.stringValue.trimmingCharacters(in: .whitespaces), body.string)
    }
}

/// A stack whose rows scroll from the top.
private final class FlippedStack: NSStackView { override var isFlipped: Bool { true } }
