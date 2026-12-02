import AppKit

/// The inspector beside the simulators, as Android Studio's Layout Inspector and Flipper's layout plugin are: the
/// chosen simulator's UI as a tree (its accessibility nodes, or its Views), the picked node's properties, and the node
/// outlined on the picture. It follows the screen while it is open (InspectorFeed): each reading is compared with the
/// last off the main thread, and only the rows that came, went or show something else are touched, so what is open,
/// picked and scrolled to stays as it was.
///
/// Built when the pane is first shown; closed, it holds no timer and asks the engine nothing.
final class Inspector: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    /// A row of the outline: NSOutlineView knows rows by object, so a node that stays keeps its object, and with it
    /// whether it is open and picked.
    final class Node {
        let key: Int
        var children: [Node] = []
        init(_ key: Int) { self.key = key }
    }

    private let glass = GlassView(radius: 18)
    private let countBadge = NSTextField(labelWithString: "0")
    private let layers = NSSegmentedControl()
    private var boundsButton: GlassButton!
    private let search = NSSearchField()
    private var filterButtons: [GlassButton] = []
    private let outline = InspectorOutlineView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let properties = InspectorPropertiesView()
    // The Compose layer's switches, and what its tree could not give, in its own words.
    private var namesButton: GlassButton!, countsButton: GlassButton!, resetButton: GlassButton!, recreateButton: GlassButton!
    private let composeRow = NSStackView()
    private let banner = NSTextField(wrappingLabelWithString: "")
    /// Whether each simulator's engine answers `ui` (apksim 0.77.0 and later), asked once when it is first followed.
    private var uiSupport: [ObjectIdentifier: Bool] = [:]

    private var feed: InspectorFeed?
    private var top: [Node] = []
    private var rows: [Int: Node] = [:]
    /// Rows the person closed, by layer: every other row with children is open, new ones too.
    private var collapsed: [InspectorLayer: Set<Int>] = [:]
    private var layer = InspectorLayer.accessibility
    private var filter = InspectorFilter()
    private weak var simulator: Simulator?
    /// The picked row, its last properties, and the row as it was when last seen (for when it goes, and for its
    /// counterpart in the other layer after a switch).
    private var pickedKey: Int?
    private var pickedLast: InspectorItem?
    private var carried: InspectorItem?
    private var hoveredKey: Int?
    private var showsAllBounds = false
    /// The outline is being changed by a reading: its notifications are not the person's.
    private var applying = false

    /// The picked node's box to outline on the picture (nil for none).
    var onPick: ((CGRect?) -> Void)?
    /// The box under the pointer (over a row or over the picture) to outline lightly.
    var onHover: ((CGRect?) -> Void)?
    /// Every node's box with "show all bounds" on, none with it off.
    var onAllBounds: (([CGRect]) -> Void)?
    /// The boxes of the nodes recomposing now (their count went up in the last reading), on the Compose layer.
    var onHot: (([CGRect]) -> Void)?
    var onClose: (() -> Void)?
    /// Reports a short status message to the window (text, isProblem).
    var onSay: ((String, Bool) -> Void)?

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.appearance = NSAppearance(named: .darkAqua)
        glass.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(glass)

        let title = NSTextField(labelWithString: "Inspector")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = Design.ink
        countBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countBadge.textColor = Design.mute
        let countPill = pill(countBadge)
        let close = GlassButton(symbol: "xmark", label: "Close Inspector", target: self, action: #selector(closePressed))
        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = NSStackView(views: [title, countPill, headerSpacer, close])
        header.alignment = .centerY
        header.spacing = 8

        // The layer switch: a segmented control, which costs the window no graphics memory where a switch would
        // (.claude/skills/perf). Its segments are the layers, so a third is a case of InspectorLayer.
        layers.segmentCount = InspectorLayer.allCases.count
        for l in InspectorLayer.allCases {
            layers.setLabel(l.title, forSegment: l.rawValue)
            layers.setToolTip(l.tip, forSegment: l.rawValue)
            layers.setWidth(0, forSegment: l.rawValue)
        }
        layers.selectedSegment = layer.rawValue
        layers.controlSize = .small
        layers.segmentStyle = .rounded
        layers.target = self
        layers.action = #selector(layerPicked)
        boundsButton = GlassButton(symbol: "square.dashed", label: "Show every node's bounds on the picture", style: .well, target: self, action: #selector(toggleBounds))
        boundsButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let layerSpacer = NSView()
        layerSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let layerRow = NSStackView(views: [layers, layerSpacer, boundsButton])
        layerRow.alignment = .centerY
        layerRow.spacing = 6

        // The Compose layer's switches: names and call sites, recomposition counts, and a reset of the counts. Names
        // reach what composes after they are turned on: Recreate composes the screen again (as a rotation would).
        func small(_ symbol: String, _ title: String, _ tip: String, _ action: Selector) -> GlassButton {
            let b = GlassButton(symbol: symbol, title: title, label: tip, style: .well, target: self, action: action)
            b.font = .systemFont(ofSize: 11.5, weight: .medium)
            b.heightAnchor.constraint(equalToConstant: 24).isActive = true
            return b
        }
        namesButton = small("textformat", "Names", "Name each layout node by its composable and call site (ui names)", #selector(namesPressed))
        countsButton = small("arrow.triangle.2.circlepath", "Counts", "Count each composable's recompositions and skips (ui recompositions)", #selector(countsPressed))
        resetButton = small("arrow.counterclockwise", "Reset", "Zero the recomposition counts", #selector(resetPressed))
        recreateButton = small("arrow.clockwise.circle", "Recreate", "Compose the screen again, so that what was composed before names were on is named too", #selector(recreatePressed))
        composeRow.setViews([namesButton, countsButton, resetButton, recreateButton, NSView()], in: .leading)
        composeRow.orientation = .horizontal
        composeRow.alignment = .centerY
        composeRow.spacing = 6
        banner.font = .systemFont(ofSize: 11)
        banner.textColor = Design.warning
        banner.maximumNumberOfLines = 6

        search.placeholderString = "Search text, class or id"
        search.controlSize = .small
        search.delegate = self

        let filters: [(InspectorFilter.Kind, String, String)] = [
            (.all, "All", "Show every node"),
            (.tappable, "Tappable", "Show tappable nodes and input fields, with the way to them"),
            (.problems, "a11y", "Show accessibility problems (a tappable node with no label, or smaller than 48 dp), with the way to them"),
        ]
        filterButtons = filters.map { kind, text, tip in
            let b = GlassButton(symbol: nil, title: text, label: tip, style: .well, target: self, action: #selector(filterPicked(_:)))
            b.tag = kind.rawValue
            b.font = .systemFont(ofSize: 11.5, weight: .medium)
            b.heightAnchor.constraint(equalToConstant: 24).isActive = true
            b.layer?.cornerRadius = 12
            return b
        }
        let filterRow = NSStackView(views: filterButtons + [NSView()])
        filterRow.alignment = .centerY
        filterRow.spacing = 6

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("node"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = 22
        outline.intercellSpacing = NSSize(width: 0, height: 1)
        outline.indentationPerLevel = 11
        outline.style = .plain
        outline.backgroundColor = .clear
        outline.selectionHighlightStyle = .regular
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.autoresizesOutlineColumn = false
        outline.dataSource = self
        outline.delegate = self
        outline.onHoverRow = { [weak self] r in self?.hoverRow(r) }
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false

        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = Design.mute
        emptyLabel.alignment = .center

        properties.onCopy = { [weak self] in self?.copyCommand() }

        // A stack, so the Compose layer's row and the banner take no room when they are hidden.
        let controls = NSStackView(views: [search, filterRow, composeRow, banner])
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 8
        for v in [search, filterRow, composeRow, banner] as [NSView] { v.widthAnchor.constraint(equalTo: controls.widthAnchor).isActive = true }
        for v in [header, layerRow, controls, scroll, emptyLabel, properties] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        // The tree takes what the properties leave, and they take at most two fifths of the pane.
        let propsShare = properties.heightAnchor.constraint(equalTo: root.heightAnchor, multiplier: 0.4)
        propsShare.priority = .defaultHigh
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: root.topAnchor),
            glass.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            layerRow.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            layerRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            layerRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            controls.topAnchor.constraint(equalTo: layerRow.bottomAnchor, constant: 8),
            controls.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),

            scroll.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: properties.topAnchor, constant: -8),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            properties.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            properties.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            properties.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            properties.heightAnchor.constraint(greaterThanOrEqualToConstant: 150),
            propsShare,
        ])
        view = root
        refreshChrome()
        refreshLayers()
        showPicked()
    }

    private func pill(_ label: NSTextField) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = Design.well.cgColor
        box.layer?.cornerRadius = 7
        box.layer?.cornerCurve = .continuous
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -2),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
        ])
        return box
    }

    // MARK: Following a simulator

    /// Follows a simulator's screen while the pane is open; nil when it closes (nothing is asked any more).
    func follow(_ sim: Simulator?) {
        // Called whenever the stage is redrawn: only another simulator changes what is shown.
        let changed = sim !== simulator
        if changed {
            simulator = sim
            pickedKey = nil
            pickedLast = nil
            carried = nil
            hoveredKey = nil
            onPick?(nil)
            onHover?(nil)
        }
        if let sim {
            let f = feed ?? makeFeed()
            f.density = Self.density(of: sim)
            f.follow(sim)
            probeUI(sim)
        } else {
            feed?.follow(nil)
            onAllBounds?([])
        }
        if changed, isViewLoaded { refreshChrome(); showPicked() }
    }

    /// Asks the engine once whether it has the `ui` commands; the Compose layer is offered only where it does. An
    /// older engine answers `unknown command`.
    private func probeUI(_ sim: Simulator) {
        let id = ObjectIdentifier(sim)
        guard uiSupport[id] == nil else { return refreshLayers() }
        uiSupport[id] = false
        sim.send("ui rev") { [weak self, weak sim] answer in
            guard let self, let sim else { return }
            self.uiSupport[ObjectIdentifier(sim)] = answer.hasPrefix("{")
            self.refreshLayers()
        }
    }

    private var composeAvailable: Bool { simulator.map { uiSupport[ObjectIdentifier($0)] == true } ?? false }

    private func refreshLayers() {
        guard isViewLoaded else { return }
        let on = composeAvailable
        layers.setEnabled(on, forSegment: InspectorLayer.compose.rawValue)
        layers.setToolTip(on ? InspectorLayer.compose.tip : "This simulator's engine (\(Engine.shared.version)) has no `ui` commands: the Compose layer needs apksim 0.77.0 or later",
                          forSegment: InspectorLayer.compose.rawValue)
        if !on, layer == .compose { setLayer(.accessibility) }
    }

    private func makeFeed() -> InspectorFeed {
        let f = InspectorFeed()
        f.onUpdate = { [weak self] r in self?.apply(r) }
        feed = f
        return f
    }

    /// Screen pixels to dp. The engine's phone is 411 dp wide at 822 pixels; its foldable 2.6.
    static func density(of sim: Simulator) -> Double {
        if let i = sim.options.firstIndex(of: "--device"), i + 1 < sim.options.count, sim.options[i + 1].contains("pixel-10-pro-fold") { return 2.6 }
        let size = sim.deviceSize
        if min(size.width, size.height) >= 1050 && max(size.width, size.height) >= 2200 { return 2.6 }
        return 2.0
    }

    // MARK: Applying a reading

    private func apply(_ r: InspectorFeed.Result) {
        guard isViewLoaded, let feed else { return }
        // The engine said nothing changed (`ui tree since=`): nothing to do.
        if r.unchanged, r.detail == nil, r.snapshot == nil, !r.delta.reset { return }
        let s = feed.snapshot, d = feed.display
        applying = true
        if r.delta.reset || r.refiltered {
            reloadAll(s, d, openAll: r.refiltered && !filter.isEmpty)
        } else if !r.delta.isEmpty {
            applyDelta(r.delta, s, d)
        }
        applying = false
        if r.delta.reset, let carried, !s.isEmpty, let i = s.counterpart(of: carried) {
            // After a switch of layer the same thing stays picked.
            self.carried = nil
            pick(s.items[i].key, reveal: true)
        }
        // The picked node: its box follows it, and its properties come with the reading. One whose text changed
        // has a new key: it stays picked.
        if let old = pickedKey, let now = r.picked, now != old, s[old] == nil {
            pickedKey = now
            feed.picked = now
        }
        if let key = pickedKey {
            if let it = s[key] {
                pickedLast = it
                if r.picked == key, let p = r.properties { properties.show(p) } else if r.snapshot != nil || r.join != nil || r.detail != nil, let i = s.index[key] {
                    properties.show(InspectorProperties(i, of: s, join: feed.join, detail: detail(for: s.items[i])))
                }
                onPick?(it.onScreen ? it.rect : nil)
                if outline.selectedRow < 0 || (outline.item(atRow: outline.selectedRow) as? Node)?.key != key, let n = rows[key] {
                    let row = outline.row(forItem: n)
                    if row >= 0 { applying = true; outline.selectRowIndexes([row], byExtendingSelection: false); applying = false }
                }
            } else if !s.isEmpty {
                if let last = pickedLast { properties.show(InspectorProperties(gone: last, density: s.density), note: "No longer on the screen") }
                onPick?(nil)
            }
        }
        if let k = hoveredKey { onHover?(s[k].map(\.rect)) }
        if showsAllBounds { onAllBounds?(s.allBounds) }
        if r.snapshot != nil || r.delta.reset { onHot?(layer == .compose ? s.items.filter { $0.hot && $0.onScreen }.map(\.rect) : []) }
        refreshChrome()
    }

    /// The `ui node` the feed has of a row, when it is that row's.
    private func detail(for it: InspectorItem) -> UINodeDetail? {
        guard let d = feed?.detail, !it.uiId.isEmpty, d.id == it.uiId else { return nil }
        return d
    }

    private func reloadAll(_ s: InspectorSnapshot, _ d: InspectorDisplay, openAll: Bool) {
        rows = [:]
        func make(_ key: Int) -> Node {
            let n = Node(key)
            rows[key] = n
            n.children = (d.children[key] ?? []).map(make)
            return n
        }
        top = (d.children[0] ?? []).map(make)
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
        if !openAll {
            // The rows the person closed stay closed; the deepest first, so each is found where it is.
            let closed = collapsed[layer] ?? []
            for it in s.items.reversed() where closed.contains(it.key) { if let n = rows[it.key] { outline.collapseItem(n) } }
        }
        if let key = pickedKey, let n = rows[key] {
            let row = outline.row(forItem: n)
            if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false); outline.scrollRowToVisible(row) }
        } else {
            outline.deselectAll(nil)
        }
    }

    private func applyDelta(_ delta: InspectorDelta, _ s: InspectorSnapshot, _ d: InspectorDisplay) {
        let anchor = scrollAnchor()
        for key in delta.added { rows[key] = Node(key) }
        for key in delta.added { rows[key]?.children = (d.children[key] ?? []).compactMap { rows[$0] } }
        for e in delta.edits {
            let kids = (d.children[e.parent] ?? []).compactMap { rows[$0] }
            if e.parent == 0 { top = kids } else { rows[e.parent]?.children = kids }
        }
        outline.beginUpdates()
        for e in delta.edits {
            let parent: Node? = e.parent == 0 ? nil : rows[e.parent]
            if e.parent != 0 && parent == nil { continue }
            if !e.removed.isEmpty { outline.removeItems(at: e.removed, inParent: parent, withAnimation: []) }
            if !e.inserted.isEmpty { outline.insertItems(at: e.inserted, inParent: parent, withAnimation: []) }
        }
        outline.endUpdates()
        for key in delta.removed { rows[key] = nil }
        let closed = collapsed[layer] ?? []
        for key in delta.added { if let n = rows[key], !n.children.isEmpty, !closed.contains(key) { outline.expandItem(n) } }
        // Rows that stayed and show something else, where they are on screen; the others are made as they scroll in.
        for key in delta.changed {
            guard let n = rows[key], let it = s[key] else { continue }
            let row = outline.row(forItem: n)
            guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? InspectorCell else { continue }
            cell.show(it.row(path: d.isPath(key)))
        }
        restore(anchor)
    }

    /// The first row in view and how far above the view's top it is, to keep it there when rows come or go above it.
    private func scrollAnchor() -> (key: Int, offset: CGFloat)? {
        let vis = outline.visibleRect
        let r = outline.row(at: CGPoint(x: 0, y: vis.minY))
        guard r >= 0, let n = outline.item(atRow: r) as? Node else { return nil }
        return (n.key, outline.rect(ofRow: r).minY - vis.minY)
    }

    private func restore(_ anchor: (key: Int, offset: CGFloat)?) {
        guard let anchor, let n = rows[anchor.key] else { return }
        let r = outline.row(forItem: n)
        guard r >= 0 else { return }
        let vis = outline.visibleRect
        let y = max(outline.rect(ofRow: r).minY - anchor.offset, 0)
        if abs(y - vis.minY) > 0.5 { outline.scroll(NSPoint(x: vis.minX, y: y)) }
    }

    // MARK: Picking and pointing

    /// Picks the deepest node at a device position (a click on the picture) and shows its row, opening the way to it.
    /// On the Compose layer the engine says which (`ui at`): it knows what is drawn in front, and passes over an empty
    /// container laid over the content.
    func pick(atDeviceX x: Int, y: Int) {
        guard let feed else { return }
        let s = feed.snapshot
        if layer == .compose {
            feed.ask("ui at \(x) \(y)") { [weak self] answer in
                guard let self, self.layer == .compose, let f = self.feed else { return }
                if let id = UIHit.parse(answer)?.id, let i = f.snapshot.uiIndex[id] { self.pick(f.snapshot.items[i].key, reveal: true) }
                else if let i = f.snapshot.deepest(atX: x, y: y) { self.pick(f.snapshot.items[i].key, reveal: true) }
            }
            return
        }
        guard let i = s.deepest(atX: x, y: y) else { return }
        pick(s.items[i].key, reveal: true)
    }

    /// Outlines lightly the deepest node at a device position (the pointer over the picture), and its row if shown.
    func hover(atDeviceX x: Int, y: Int) {
        guard let s = feed?.snapshot else { return }
        setHover(s.deepest(atX: x, y: y).map { s.items[$0].key })
    }

    /// The pointer left the picture.
    func endHover() { setHover(nil) }

    private func hoverRow(_ r: Int) {
        setHover(r >= 0 ? (outline.item(atRow: r) as? Node)?.key : nil)
    }

    private func setHover(_ key: Int?) {
        guard key != hoveredKey else { return }
        if let old = hoveredKey, let n = rows[old], case let r = outline.row(forItem: n), r >= 0 { (outline.rowView(atRow: r, makeIfNecessary: false) as? InspectorRowView)?.isHovered = false }
        hoveredKey = key
        if let key, let n = rows[key], case let r = outline.row(forItem: n), r >= 0 { (outline.rowView(atRow: r, makeIfNecessary: false) as? InspectorRowView)?.isHovered = true }
        onHover?(key.flatMap { feed?.snapshot[$0] }.map(\.rect))
    }

    private func pick(_ key: Int?, reveal: Bool) {
        pickedKey = key
        feed?.picked = key
        guard let key, let s = feed?.snapshot, let i = s.index[key] else {
            pickedLast = nil
            showPicked()
            onPick?(nil)
            return
        }
        pickedLast = s.items[i]
        if reveal, let n = rows[key] {
            applying = true
            for a in s.ancestors(of: i) {
                collapsed[layer]?.remove(s.items[a].key)
                if let an = rows[s.items[a].key] { outline.expandItem(an) }
            }
            let row = outline.row(forItem: n)
            if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false); outline.scrollRowToVisible(row) }
            applying = false
        }
        showPicked()
        onPick?(s.items[i].onScreen ? s.items[i].rect : nil)
        if feed?.join == nil { feed?.refresh() }
    }

    private func showPicked() {
        guard let feed, let key = pickedKey, let i = feed.snapshot.index[key] else {
            properties.show(nil, placeholder: simulator == nil ? "Choose a running simulator." : "Click the picture, or pick a row above.")
            return
        }
        let note = rows[key] == nil ? "Not shown: the filter leaves it out" : ""
        properties.show(InspectorProperties(i, of: feed.snapshot, join: feed.join, detail: detail(for: feed.snapshot.items[i])), note: note)
    }

    // MARK: Chrome

    private func refreshChrome() {
        guard isViewLoaded else { return }
        let s = feed?.snapshot ?? InspectorSnapshot(), d = feed?.display ?? InspectorDisplay()
        let nodes = s.items.count - s.roots.count
        let windows = s.roots.count
        // Called with every reading: setting a button's title or a label's text lays the pane out again, so only
        // what changed is set (the same text set again cost a whole layout of the pane, 6 to 14 ms in a debug build).
        let ui = s.ui
        let compose = layer == .compose
        let named = compose && ui.nodes.contains { !$0.name.isEmpty }
        var notes = compose ? ui.unavailable : []
        if compose {
            if ui.names == "unavailable", !ui.namesNote.isEmpty { notes.append("Names: " + ui.namesNote) }
            if ui.recompositions == "unavailable", !ui.recompositionsNote.isEmpty { notes.append("Counts: " + ui.recompositionsNote) }
            for (id, h) in ui.hosts.sorted(by: { $0.key < $1.key }) where h.source != "layout" {
                notes.append("\(id): " + (h.note.isEmpty ? "its Compose nodes are read through accessibility" : h.note) + (h.stale ? " (from an earlier frame)" : ""))
            }
            if ui.namesPending { notes.append("Reading composables' names…") }
            else if ui.names == "on", !named, !s.isEmpty { notes.append("Names reach what composes from now on: Recreate composes this screen again.") }
        }
        let composeKey = compose ? [ui.names, ui.recompositions, named ? "named" : "", notes.joined(separator: "\n")].joined(separator: "|") : ""
        let state = ChromeState(sim: simulator.map(ObjectIdentifier.init), nodes: nodes, windows: windows, matches: d.matchCount, filter: filter,
                                problems: s.problemCount, bounds: showsAllBounds, empty: top.isEmpty, reading: feed?.isReading ?? true, hasTree: !s.isEmpty,
                                compose: composeKey, layer: layer)
        guard state != chromeShown else { return }
        chromeShown = state
        composeRow.isHidden = !compose
        banner.isHidden = notes.isEmpty
        banner.stringValue = notes.joined(separator: "\n")
        if compose {
            namesButton.isOn = ui.names == "on"
            namesButton.isEnabled = ui.names != "unavailable"
            countsButton.isOn = ui.recompositions == "on"
            countsButton.isEnabled = ui.recompositions != "unavailable"
            resetButton.isEnabled = ui.recompositions == "on"
            recreateButton.isHidden = !(ui.names == "on" && !named && !s.isEmpty)
        }
        if simulator == nil || s.isEmpty {
            countBadge.stringValue = "0"
        } else {
            countBadge.stringValue = (filter.isEmpty ? "\(nodes)" : "\(d.matchCount)/\(nodes)") + (windows > 1 ? " · \(windows) windows" : "")
        }
        countBadge.toolTip = simulator.map { "\($0.name): \(nodes) nodes in \(windows) window\(windows == 1 ? "" : "s")" }
        for b in filterButtons {
            let kind = InspectorFilter.Kind(rawValue: b.tag) ?? .all
            let issues = s.problemCount
            if kind == .problems {
                b.title = issues > 0 ? "a11y · \(issues)" : "a11y"
                b.layer?.borderWidth = issues > 0 ? 1 : 0
                b.layer?.borderColor = issues > 0 ? Design.warning.withAlphaComponent(0.65).cgColor : nil
            }
            b.isOn = kind == filter.kind
            if kind == .problems, issues > 0, !b.isOn {
                b.layer?.backgroundColor = Design.warning.withAlphaComponent(0.16).cgColor
                b.attributedTitle = NSAttributedString(string: b.title, attributes: [.foregroundColor: Design.warning, .font: b.font ?? .systemFont(ofSize: 11.5, weight: .medium)])
            }
        }
        boundsButton.isOn = showsAllBounds
        let empty = top.isEmpty
        emptyLabel.isHidden = !empty
        if simulator == nil { emptyLabel.stringValue = "Choose a running simulator." }
        else if feed?.isReading ?? true { emptyLabel.stringValue = "Reading the screen…" }
        else if s.isEmpty { emptyLabel.stringValue = "No nodes on the screen." }
        else { emptyLabel.stringValue = filter.kind == .problems && filter.query.isEmpty ? "No accessibility problems found." : "No matching nodes." }
    }

    private struct ChromeState: Equatable {
        var sim: ObjectIdentifier?
        var nodes, windows, matches: Int
        var filter: InspectorFilter
        var problems: Int
        var bounds, empty, reading, hasTree: Bool
        var compose: String
        var layer: InspectorLayer
    }
    private var chromeShown: ChromeState?

    // MARK: Actions

    @objc private func closePressed() { onClose?() }

    @objc private func layerPicked() {
        guard let l = InspectorLayer(rawValue: layers.selectedSegment) else { return }
        setLayer(l)
    }

    /// Shows another layer of the same screen; what was picked stays picked when the other layer has it too.
    func setLayer(_ l: InspectorLayer) {
        guard l != layer else { return }
        if l == .compose, !composeAvailable {
            if isViewLoaded { layers.selectedSegment = layer.rawValue }
            return
        }
        carried = pickedKey.flatMap { feed?.snapshot[$0] } ?? pickedLast
        layer = l
        if isViewLoaded { layers.selectedSegment = l.rawValue }
        pickedKey = nil
        pickedLast = nil
        hoveredKey = nil
        feed?.picked = nil
        onPick?(nil)
        onHover?(nil)
        onHot?([])
        // Compose's trees run deep (a dozen levels inside one host is common): less indent a level.
        outline.indentationPerLevel = l == .compose ? 8 : 11
        feed?.setLayer(l)
        showPicked()
    }

    @objc private func namesPressed() {
        guard let f = feed else { return }
        f.send(f.snapshot.ui.names == "on" ? "ui names off" : "ui names on")
    }

    @objc private func countsPressed() {
        guard let f = feed else { return }
        let on = f.snapshot.ui.recompositions == "on"
        f.send(on ? "ui recompositions off" : "ui recompositions on")
        onSay?(on ? "Recomposition counts off" : "Counting recompositions: the counts column shows compositions · skips", false)
    }

    @objc private func resetPressed() { feed?.send("ui recompositions reset") }

    @objc private func recreatePressed() {
        feed?.send("recreate")
        onSay?("Composing the screen again: names reach all of it", false)
    }

    @objc private func toggleBounds() {
        showsAllBounds.toggle()
        onAllBounds?(showsAllBounds ? feed?.snapshot.allBounds ?? [] : [])
        refreshChrome()
    }

    @objc private func filterPicked(_ sender: GlassButton) {
        filter.kind = InspectorFilter.Kind(rawValue: sender.tag) ?? .all
        feed?.setFilter(filter)
        refreshChrome()
    }

    func controlTextDidChange(_ obj: Notification) {
        filter.query = search.stringValue.trimmingCharacters(in: .whitespaces)
        feed?.setFilter(filter)
    }

    private func copyCommand() {
        let cmd = properties.command
        guard !cmd.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        onSay?("Copied: " + cmd, false)
    }

    // MARK: NSOutlineViewDataSource / NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Node)?.children.count ?? top.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Node)?.children[index] ?? top[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? Node)?.children.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let v = InspectorRowView()
        v.isHovered = (item as? Node)?.key == hoveredKey
        return v
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? Node, let feed, let it = feed.snapshot[n.key] else { return nil }
        let cell = outlineView.makeView(withIdentifier: InspectorCell.id, owner: nil) as? InspectorCell ?? InspectorCell(frame: .zero)
        cell.show(it.row(path: feed.display.isPath(n.key)))
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !applying else { return }
        let r = outline.selectedRow
        pick(r >= 0 ? (outline.item(atRow: r) as? Node)?.key : nil, reveal: false)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !applying, let n = notification.userInfo?["NSObject"] as? Node else { return }
        collapsed[layer, default: []].insert(n.key)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !applying, let n = notification.userInfo?["NSObject"] as? Node else { return }
        collapsed[layer]?.remove(n.key)
    }

    // MARK: For the checks

    var shownRows: Int { isViewLoaded ? outline.numberOfRows : 0 }
    var nodeCount: Int { feed?.snapshot.items.filter { $0.kind == .node }.count ?? 0 }
    var windowCount: Int { feed?.snapshot.roots.count ?? 0 }
    var pickedProperties: InspectorProperties? { pickedKey.flatMap { k in feed.flatMap { f in f.snapshot.index[k].map { InspectorProperties($0, of: f.snapshot, join: f.join, detail: detail(for: f.snapshot.items[$0])) } } } }
    var composeOffered: Bool { composeAvailable }
    /// Scrolls the properties to a section (for the checks' pictures).
    func revealProperties(_ section: String) { properties.reveal(section: section) }
    var uiTree: UITree { feed?.snapshot.ui ?? UITree() }
    var hotRows: Int { feed?.snapshot.items.filter(\.hot).count ?? 0 }
    /// Sends a `ui` command as the pane's buttons do (for the checks).
    func sendUI(_ command: String) { feed?.send(command) }
    var feedFigures: (commands: Int, readings: Int, longestApply: Double, interval: Double, cost: Double) {
        guard let f = feed else { return (0, 0, 0, 0, 0) }
        return (f.commands, f.readings, f.longestApply, f.interval, f.lastCost)
    }
    func resetFeedFigures() { feed?.resetFigures() }
    var unchangedReadings: Int { feed?.unchangedReadings ?? 0 }
    /// The most a reading took on the inspector's queue since the figures were reset, in ms.
    var mostWork: Double { feed?.mostWork ?? 0 }
    var currentLayer: InspectorLayer { layer }
    func setFilterForCheck(_ f: InspectorFilter) {
        filter = f
        if isViewLoaded { search.stringValue = f.query }
        feed?.setFilter(f)
        refreshChrome()
    }
    func setShowsAllBounds(_ on: Bool) { if on != showsAllBounds { toggleBounds() } }
}
