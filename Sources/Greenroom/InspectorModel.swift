import Foundation

// What the inspector pane shows, as values: a layer's tree made into rows with keys that stay the same from one
// reading of the screen to the next, the rows a filter leaves, and the difference between two readings. Foundation
// only and no state: made and compared on the inspector's queue (InspectorFeed), applied on the main thread.

/// A tree of the app's UI the engine can be asked for. Each is a case here with its command and its `snapshot`: the
/// switch, the rows and the properties take it from these.
enum InspectorLayer: Int, CaseIterable {
    case accessibility, views, compose

    var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .views: return "Views"
        case .compose: return "Compose"
        }
    }

    var tip: String {
        switch self {
        case .accessibility: return "Every accessibility node of every window: Views and what Compose's semantics say"
        case .views: return "The View hierarchy of every window, with visibility, alpha and transforms; a Compose host is one box"
        case .compose: return "Views and, inside each Compose host, its layout nodes as one tree: composables and their call sites, modifiers, recomposition counts"
        }
    }

    /// What the engine is asked for this layer's tree (the Compose layer adds `since=REV`).
    var command: String {
        switch self {
        case .accessibility: return "nodes tree all"
        case .views: return "viewtree"
        case .compose: return "ui tree"
        }
    }

    /// The other tree, whose node of the same thing the properties show beside this one's. The Compose layer's tree
    /// has both, and its properties come from `ui node`.
    var joinLayer: InspectorLayer? {
        switch self {
        case .accessibility: return .views
        case .views: return .accessibility
        case .compose: return nil
        }
    }
}

/// One row: a window, or a node of the layer.
struct InspectorItem {
    enum Kind { case window, node }
    /// The same for the same node from one reading to the next (InspectorSnapshot, "Keys").
    var key = 0
    var kind = Kind.node
    /// 0 for a window; a window's top node is 1.
    var depth = 0
    var parent: Int?
    /// Which window, from the bottom one, 0 on.
    var window = 0
    /// The node in the layer's own tree: an index of `AccessTree.nodes`, or of the window's views. -1 for a window.
    var source = -1
    /// The class as the layer names it, and its simple name.
    var className = "", simpleClass = ""
    var idName = ""
    /// What it says (an accessibility node's text, else its description, else its hint).
    var label = ""
    var bounds = HierarchyBounds(left: 0, top: 0, right: 0, bottom: 0)
    /// On the screen and seen: not scrolled away, covered, hidden or of no size.
    var onScreen = true
    var tappable = false, field = false
    /// Short words for what it is now: `click`, `edit`, `checked`, `off`, `gone`, `alpha 0.5`, `compose`.
    var states: [String] = []
    var problems = Problems()
    /// A layer with counts (Compose, with recompositions on): its composable's compositions and skips.
    var count: Int?
    var skips: Int?
    /// Its count went up since the last reading: it is recomposing now.
    var hot = false
    /// Said after its name, muted: a composable's call site (`Home.kt:120`), the layout XML a view came from.
    var detail = ""
    /// Its id in the engine's `ui tree` (`v12`, `c345`), on the Compose layer.
    var uiId = ""

    struct Problems: OptionSet, Equatable {
        let rawValue: Int
        /// Tappable, and neither it nor anything in it says what it is: a screen reader reads nothing.
        static let noLabel = Problems(rawValue: 1)
        /// Tappable and smaller than 48 dp on a side.
        static let small = Problems(rawValue: 2)
    }

    /// What its row shows. Two readings whose rows are equal leave the row as it is.
    struct Row: Equatable {
        var kind = Kind.node
        var simpleClass = "", idName = "", label = ""
        var states: [String] = []
        var problems = Problems()
        var onScreen = true, tappable = false, field = false
        var count: Int?
        var skips: Int?
        var hot = false
        var detail = ""
        /// Shown only as the way to a match of the filter.
        var path = false
    }

    func row(path: Bool) -> Row {
        Row(kind: kind, simpleClass: simpleClass, idName: idName, label: label, states: states, problems: problems,
            onScreen: onScreen, tappable: tappable, field: field, count: count, skips: skips, hot: hot, detail: detail, path: path)
    }

    var rect: CGRect { CGRect(x: bounds.left, y: bounds.top, width: max(bounds.width, 0), height: max(bounds.height, 0)) }
}

/// A reading of one layer: its rows in document order (each window before its nodes), with parents and children.
///
/// Keys: a node's key is made from its parent's, what it is (class, id, and its text or the first text inside it) and
/// how many siblings before it are the same. A node that is still there in the next reading has the same key though
/// others came or went around it, or it moved: a list's rows keep theirs as it scrolls, and only what changed is drawn
/// again. A node that has nothing that tells it from its siblings is known by its place among them.
struct InspectorSnapshot {
    var layer = InspectorLayer.accessibility
    var items: [InspectorItem] = []
    var children: [[Int]] = []
    var roots: [Int] = []
    var index: [Int: Int] = [:]
    var access = AccessTree()
    var views = ViewTree()
    /// The Compose layer's tree, and its rows by the engine's id.
    var ui = UITree()
    var uiIndex: [String: Int] = [:]
    /// How many nodes have an accessibility problem.
    var problemCount = 0
    /// Screen pixels to dp.
    var density = 2.0

    init(layer: InspectorLayer = .accessibility, access: AccessTree = AccessTree(), views: ViewTree = ViewTree(), density: Double = 2) {
        (self.layer, self.access, self.views, self.density) = (layer, access, views, density)
    }

    var isEmpty: Bool { items.isEmpty }
    subscript(key: Int) -> InspectorItem? { index[key].map { items[$0] } }

    /// The layer's tree as the engine answered `layer.command`.
    static func make(_ layer: InspectorLayer, raw: String, density: Double) -> InspectorSnapshot {
        switch layer {
        case .accessibility: return make(access: AccessTree.parse(raw), density: density)
        case .views: return make(views: ViewTree.parse(raw), density: density)
        case .compose: return UITree.parse(raw).map { make(ui: $0, previous: nil) } ?? InspectorSnapshot(layer: .compose, density: density)
        }
    }

    /// The Compose layer: windows, views and Compose layout nodes as one tree, keyed by the engine's own ids (stable
    /// for as long as a node lives: no guessing from what it says). `previous`: the last reading, for which nodes'
    /// counts went up since.
    static func make(ui t: UITree, previous: InspectorSnapshot?) -> InspectorSnapshot {
        var s = InspectorSnapshot(layer: .compose, density: t.density)
        s.ui = t
        let minPx = 48 * t.density
        var item = [Int](repeating: -1, count: t.count)
        var window = -1
        for i in 0..<t.count {
            let n = t[i]
            var it = InspectorItem(depth: n.depth, parent: nil, source: i, bounds: n.bounds)
            it.uiId = n.id
            it.onScreen = n.shown
            switch n.kind {
            case .window:
                window += 1
                it.kind = .window
                it.className = n.className
                it.simpleClass = "Window \(window + 1)"
                it.label = n.activity.isEmpty ? n.simpleClass : n.activity
                if n.focused { it.states.append("focused") }
                if n.visibility != "visible" { it.states.append(n.visibility) }
                if !n.state.isEmpty, n.state != "resumed" { it.states.append(n.state) }
            case .view:
                it.className = n.className
                it.simpleClass = n.simpleClass
                it.idName = n.idName
                it.label = n.password ? "" : n.label
                if !n.layout.isEmpty { it.detail = n.layout + ".xml" }
                if n.visibility != "visible" { it.states.append(n.visibility) }
                if n.isHost { it.states.append(n.composeSource == "layout" ? "compose" : "compose (\(n.composeSource))") }
                if n.interop { it.states.append("in compose") }
                if n.clickable { it.states.append("click") }
                if let a = n.alpha { it.states.append("alpha " + short(a)) }
                if n.translation != nil || n.scale != nil || n.rotation != nil { it.states.append("moved") }
                it.tappable = n.clickable || n.longClickable
            case .compose:
                // A node is named by its composable once names are on; before that by what it is laid out with.
                it.className = n.name.isEmpty ? "LayoutNode" : n.name
                if t.hosts[n.host]?.source == "accessibility" {
                    // A minified app: what Compose publishes to accessibility, named by its role.
                    it.simpleClass = n.semantic("role").map { $0.split(separator: ".").last.map(String.init) ?? $0 } ?? "Node"
                    it.states.append("a11y")
                } else {
                    it.simpleClass = n.name.isEmpty ? (n.firstKeyModifier.map { "Layout · " + $0 } ?? "Layout") : n.name
                }
                it.idName = n.semantic("testTag") ?? ""
                it.label = n.semantic("password") == "true" ? "" : n.label
                it.detail = n.src
                if !n.placed { it.states.append("not placed") }
                if !n.attached { it.states.append("detached") }
                if n.semantic("clickable") == "true" { it.states.append("click") }
                if n.semantic("editable") == "true" { it.states.append("edit") }
                if let toggle = n.semantic("toggle") { it.states.append(toggle == "On" ? "checked" : "unchecked") }
                if n.semantic("scrollable") == "true" { it.states.append("scroll") }
                if n.semantic("enabled") == "false" { it.states.append("off") }
                it.tappable = n.tappable
                it.field = n.semantic("editable") == "true"
                if let c = t.counts(of: n) {
                    it.count = c.compositions
                    it.skips = c.skips
                }
            }
            it.window = max(window, 0)
            if it.tappable, it.onScreen, Double(n.bounds.width) < minPx || Double(n.bounds.height) < minPx { it.problems.insert(.small) }
            if !it.problems.isEmpty { s.problemCount += 1 }
            let parent = t.hierarchy.parents[i].map { item[$0] }
            if let now = it.count, let then = previous?[Self.key(uiId: n.id)]?.count, now > then { it.hot = true }
            s.append(it, parent: parent, key: Self.key(uiId: n.id))
            item[i] = s.items.count - 1
            s.uiIndex[n.id] = item[i]
        }
        return s
    }

    /// A row's key from the engine's id: `w12`, `v12` and `c12` apart.
    static func key(uiId: String) -> Int {
        let number = Int(uiId.dropFirst().prefix { $0.isNumber }) ?? 0
        let kind: Int
        switch uiId.first {
        case "w": kind = 1
        case "v": kind = 2
        case "c": kind = 3
        default: kind = 4
        }
        var k = number &* 8 &+ kind
        if uiId.contains(":") || uiId.count > 1 + String(number).count { var h = Hasher(); h.combine(uiId); k = h.finalize() | 7 }
        return k
    }

    static func make(access tree: AccessTree, density: Double) -> InspectorSnapshot {
        var s = InspectorSnapshot(layer: .accessibility, access: tree, density: density)
        let h = tree.hierarchy
        let minPx = 48 * density
        // The first text inside each node, for its key and to know whether a tappable one says anything.
        var inside = [String](repeating: "", count: h.count)
        for i in stride(from: h.count - 1, through: 0, by: -1) {
            if !h[i].label.isEmpty { inside[i] = h[i].label; continue }
            if let c = h.children[i].first(where: { !inside[$0].isEmpty }) { inside[i] = inside[c] }
        }
        var item = [Int](repeating: -1, count: h.count)   // a node's row
        let alike = alikeCounts(h.count, children: h.children) { "\(h[$0].className)#\(h[$0].resourceId)" }
        for (w, root) in h.roots.enumerated() {
            let r = h[root]
            s.append(InspectorItem(kind: .window, depth: 0, window: w, className: r.className, simpleClass: "Window \(w + 1)",
                                   label: r.simpleClass, bounds: r.bounds, onScreen: r.bounds.width > 0 && r.bounds.height > 0),
                     parent: nil, sig: "w")
            let windowRow = s.items.count - 1
            for i in h.subtree(of: root) {
                let n = h[i]
                var it = InspectorItem(depth: n.depth + 1, window: w, source: i, className: n.className, simpleClass: n.simpleClass, idName: n.idName,
                                       label: n.label, bounds: n.bounds)
                it.onScreen = n.flags.contains(.visible) && n.bounds.width > 0 && n.bounds.height > 0
                it.field = n.flags.contains(.editable)
                it.tappable = n.flags.contains(.clickable) || n.flags.contains(.longClickable) || it.field
                it.states = states(n.flags)
                if it.tappable {
                    if inside[i].isEmpty && n.desc.isEmpty && n.hint.isEmpty { it.problems.insert(.noLabel) }
                    if Double(n.bounds.width) < minPx || Double(n.bounds.height) < minPx, it.onScreen { it.problems.insert(.small) }
                }
                if !it.problems.isEmpty { s.problemCount += 1 }
                let parent = h.parents[i].map { item[$0] } ?? windowRow
                // What it says tells it from siblings of its kind (a list's rows), so a row keeps its key as rows
                // before it go; a node with none of its kind beside it is known without it, so a list's container
                // does not change with the first row it holds.
                let said = alike[i] > 1 ? "'" + inside[i].prefix(48) : ""
                s.append(it, parent: parent, sig: "\(n.className)#\(n.resourceId)" + said)
                item[i] = s.items.count - 1
            }
        }
        return s
    }

    static func make(views tree: ViewTree, density: Double) -> InspectorSnapshot {
        var s = InspectorSnapshot(layer: .views, views: tree, density: density)
        let minPx = 48 * density
        for (w, window) in tree.windows.enumerated() {
            let info = window.info
            var head = InspectorItem(kind: .window, depth: 0, window: w, className: info.className, simpleClass: "Window \(window.index + 1)",
                                     label: info.className + (info.activity.isEmpty ? "" : " " + info.activity), bounds: info.bounds)
            head.onScreen = info.visibility == .visible && info.bounds.width > 0
            if info.focused { head.states.append("focused") }
            if info.visibility != .visible { head.states.append(info.visibility == .gone ? "gone" : "invisible") }
            if !info.activityState.isEmpty, info.activityState != "resumed" { head.states.append(info.activityState) }
            s.append(head, parent: nil, sig: "w")
            let windowRow = s.items.count - 1
            let h = window.views
            var item = [Int](repeating: -1, count: h.count)
            // A view under a gone or invisible one is not seen either.
            var hidden = [Bool](repeating: false, count: h.count)
            for i in 0..<h.count {
                let v = h[i]
                hidden[i] = v.visibility != .visible || (h.parents[i].map { hidden[$0] } ?? false)
                var it = InspectorItem(depth: v.depth + 1, window: w, source: i, className: v.className,
                                       simpleClass: v.className.split(separator: ".").last.map(String.init) ?? v.className,
                                       idName: v.idName, bounds: v.bounds)
                it.onScreen = !hidden[i] && v.bounds.width > 0 && v.bounds.height > 0 && v.alpha != 0
                it.tappable = v.click || v.longClick
                it.states = states(v)
                if it.tappable, it.onScreen, Double(v.bounds.width) < minPx || Double(v.bounds.height) < minPx { it.problems.insert(.small) }
                if !it.problems.isEmpty { s.problemCount += 1 }
                s.append(it, parent: h.parents[i].map { item[$0] } ?? windowRow, sig: "\(v.className)#\(v.idName)")
                item[i] = s.items.count - 1
            }
        }
        return s
    }

    /// Adds a row under `parent` with a key of its own (the engine's id made a number).
    private mutating func append(_ item: InspectorItem, parent: Int?, key wanted: Int) {
        var it = item
        it.parent = parent
        var key = wanted
        while key == 0 || index[key] != nil { key &+= 1 }
        it.key = key
        let at = items.count
        items.append(it)
        children.append([])
        index[key] = at
        if let parent { children[parent].append(at) } else { roots.append(at) }
    }

    /// Adds a row under `parent` (a row's index), giving it its key.
    private mutating func append(_ item: InspectorItem, parent: Int?, sig: String) {
        var it = item
        it.parent = parent
        let place = Sibling(parent: parent ?? -1, sig: sig)
        let same = before[place, default: 0]
        before[place] = same + 1
        var hasher = Hasher()
        hasher.combine(parent.map { items[$0].key } ?? 0)
        hasher.combine(sig)
        hasher.combine(same)
        var key = hasher.finalize()
        while key == 0 || index[key] != nil { key &+= 1 }   // two the same by chance: rare, and both still shown
        it.key = key
        let at = items.count
        items.append(it)
        children.append([])
        index[key] = at
        if let parent { children[parent].append(at) } else { roots.append(at) }
    }
    /// How many siblings of each kind came before: a key's last part.
    private struct Sibling: Hashable { var parent: Int; var sig: String }
    private var before: [Sibling: Int] = [:]

    /// For each node, how many of its siblings (itself among them) are of its kind.
    private static func alikeCounts(_ total: Int, children: [[Int]], kind: (Int) -> String) -> [Int] {
        var out = [Int](repeating: 1, count: total)
        func tally(_ group: [Int]) {
            guard group.count > 1 else { return }
            var n: [String: Int] = [:]
            for i in group { n[kind(i), default: 0] += 1 }
            for i in group { out[i] = n[kind(i)] ?? 1 }
        }
        // A tree's roots are each under a window's row of their own: each is alone there.
        for c in children { tally(c) }
        return out
    }

    /// A row of this reading that is the picked row of the last one whose key changed (what it says changed: a count
    /// went up): the same parent, the same kind, the same place among its siblings.
    func successor(of key: Int, in old: InspectorSnapshot) -> Int? {
        guard index[key] == nil, let o = old.index[key], let p = old.items[o].parent, let np = index[old.items[p].key],
              let place = old.children[p].firstIndex(of: o), place < children[np].count else { return nil }
        let n = children[np][place]
        let (a, b) = (old.items[o], items[n])
        return a.className == b.className && a.idName == b.idName && old.index[b.key] == nil ? b.key : nil
    }

    private static func states(_ f: AccessNode.Flags) -> [String] {
        var out: [String] = []
        if f.contains(.clickable) { out.append("click") }
        if f.contains(.longClickable) { out.append("long") }
        if f.contains(.password) { out.append("password") } else if f.contains(.editable) { out.append("edit") }
        if f.contains(.checkable) { out.append(f.contains(.checked) ? "checked" : "unchecked") }
        if f.contains(.scrollable) { out.append("scroll") }
        if f.contains(.disabled) { out.append("off") }
        if f.contains(.truncated) { out.append("cut") }
        if !f.contains(.visible) { out.append("unseen") }
        return out
    }

    private static func states(_ v: ViewNode) -> [String] {
        var out: [String] = []
        if v.visibility == .gone { out.append("gone") } else if v.visibility == .invisible { out.append("invisible") }
        if v.compose { out.append("compose") }
        if v.androidView { out.append("in compose") }
        if v.click { out.append("click") }
        if v.longClick { out.append("long") }
        if v.focused { out.append("focused") }
        if let a = v.alpha { out.append("alpha " + short(a)) }
        if v.translate != nil || v.scale != nil || v.rotation != nil || v.z != nil { out.append("moved") }
        return out
    }

    static func short(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(format: "%.2f", d).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
    }

    // MARK: Asking it

    /// From the window down to the row's parent.
    func ancestors(of i: Int) -> [Int] {
        var chain: [Int] = []
        var at = items[i].parent
        while let p = at { chain.append(p); at = items[p].parent }
        return chain.reversed()
    }

    /// The deepest node seen at a screen position, in the window on top that has one there: what a pointer over the
    /// picture is on. Of two as deep, the later (drawn over the other).
    func deepest(atX x: Int, y: Int) -> Int? {
        for w in roots.reversed() {
            var best: Int?
            for i in subtree(of: w) where i != w {
                let it = items[i]
                guard it.onScreen, x >= it.bounds.left, x < it.bounds.right, y >= it.bounds.top, y < it.bounds.bottom else { continue }
                // Compose's holder of the Views it hosts lies over the whole host, empty: a click there is on the host.
                if it.simpleClass == "AndroidViewsHandler", children[i].isEmpty { continue }
                if best == nil || it.depth >= items[best!].depth { best = i }
            }
            if let best { return best }
        }
        return nil
    }

    /// The row and every row under it (rows are in document order; a window is 0 deep and its nodes 1 and more).
    func subtree(of i: Int) -> Range<Int> {
        var end = i + 1
        while end < items.count, items[end].depth > items[i].depth { end += 1 }
        return i..<end
    }

    /// The rectangles of every node seen, for "show all bounds".
    var allBounds: [CGRect] { items.filter { $0.kind == .node && $0.onScreen }.map(\.rect) }

    /// The row in this reading that is the same thing as `item` from another layer's: the same bounds, and of its
    /// class or with its id when several have them; else the smallest that holds it. Picking stays on it across a
    /// switch of layer.
    func counterpart(of item: InspectorItem) -> Int? {
        let same = items.indices.filter { items[$0].kind == item.kind && items[$0].bounds == item.bounds && items[$0].window == item.window }
        if let byId = same.last(where: { !item.idName.isEmpty && items[$0].idName == item.idName }) { return byId }
        if let byClass = same.last(where: { items[$0].simpleClass == item.simpleClass }) { return byClass }
        if let any = same.last { return any }
        guard item.kind == .node else { return nil }
        // A turned or moved view's accessibility bounds take in its transform and its View's do not: its id finds it.
        if !item.idName.isEmpty, let byId = items.indices.last(where: { items[$0].kind == .node && items[$0].window == item.window && items[$0].idName == item.idName }) { return byId }
        let holding = items.indices.filter { items[$0].kind == .node && items[$0].window == item.window && items[$0].onScreen && items[$0].bounds.contains(item.bounds) }
        return holding.min { a, b in
            let aa = items[a].bounds.width * items[a].bounds.height, bb = items[b].bounds.width * items[b].bounds.height
            return aa != bb ? aa < bb : a > b
        }
    }
}

/// What the person narrowed the tree to: a search of text, class and id, and all, tappable or with a problem.
struct InspectorFilter: Equatable {
    enum Kind: Int { case all, tappable, problems }
    var query = ""
    var kind = Kind.all
    var isEmpty: Bool { kind == .all && query.isEmpty }

    func matches(_ it: InspectorItem) -> Bool {
        guard it.kind == .node else { return false }
        switch kind {
        case .all: break
        case .tappable: if !it.tappable { return false }
        case .problems: if it.problems.isEmpty { return false }
        }
        if query.isEmpty { return true }
        return it.label.localizedCaseInsensitiveContains(query) || it.className.localizedCaseInsensitiveContains(query)
            || it.idName.localizedCaseInsensitiveContains(query)
    }
}

/// The rows shown: all of them, or a filter's matches with the way down to each.
struct InspectorDisplay {
    /// The keys shown under each shown key, in order; the windows under 0.
    var children: [Int: [Int]] = [:]
    var shown: Set<Int> = []
    /// With a filter: the rows it matched (the others shown are the way to them).
    var matched: Set<Int>?
    var matchCount: Int { matched?.count ?? shown.count }

    init() {}

    init(_ s: InspectorSnapshot, _ filter: InspectorFilter) {
        var keep = [Bool](repeating: filter.isEmpty, count: s.items.count)
        if !filter.isEmpty {
            var matched = Set<Int>()
            for (i, it) in s.items.enumerated() where filter.matches(it) {
                matched.insert(it.key)
                keep[i] = true
                var at = it.parent
                while let p = at, !keep[p] { keep[p] = true; at = s.items[p].parent }
            }
            self.matched = matched
        }
        children[0] = s.roots.filter { keep[$0] }.map { s.items[$0].key }
        for (i, it) in s.items.enumerated() where keep[i] {
            shown.insert(it.key)
            let kids = s.children[i].filter { keep[$0] }
            if !kids.isEmpty { children[it.key] = kids.map { s.items[$0].key } }
        }
    }

    func isPath(_ key: Int) -> Bool { matched.map { !$0.contains(key) } ?? false }
}

/// What changed between two readings as the outline sees it: the rows taken out and put in under each parent (their
/// places before and after, as NSOutlineView's removeItems and insertItems want them), and the rows that stayed but
/// show something else. A parent that came or went with its rows is in neither.
struct InspectorDelta {
    struct Edit { var parent: Int; var removed: IndexSet; var inserted: IndexSet }
    var edits: [Edit] = []
    /// Keys shown now and not before, in document order.
    var added: [Int] = []
    var removed: [Int] = []
    /// Keys shown in both whose row shows something else.
    var changed: [Int] = []
    /// Nothing shown before: the outline is loaded whole.
    var reset = false
    var isEmpty: Bool { edits.isEmpty && changed.isEmpty && !reset }

    init() {}

    init(from old: (InspectorSnapshot, InspectorDisplay), to new: (InspectorSnapshot, InspectorDisplay)) {
        let (os, od) = old, (ns, nd) = new
        if od.shown.isEmpty { reset = true; return }
        for (parent, now) in nd.children.sorted(by: { $0.key < $1.key }) {
            guard parent == 0 || od.shown.contains(parent) else { continue }
            let before = od.children[parent] ?? []
            guard before != now else { continue }
            let diff = now.difference(from: before)
            var removed = IndexSet(), inserted = IndexSet()
            for change in diff {
                switch change {
                case .remove(let at, _, _): removed.insert(at)
                case .insert(let at, _, _): inserted.insert(at)
                }
            }
            edits.append(Edit(parent: parent, removed: removed, inserted: inserted))
        }
        // A parent shown before with rows and now with none.
        for (parent, before) in od.children where nd.children[parent] == nil && !before.isEmpty && (parent == 0 || nd.shown.contains(parent)) {
            edits.append(Edit(parent: parent, removed: IndexSet(0..<before.count), inserted: IndexSet()))
        }
        added = ns.items.map(\.key).filter { nd.shown.contains($0) && !od.shown.contains($0) }
        removed = od.shown.filter { !nd.shown.contains($0) }
        for key in nd.shown where od.shown.contains(key) {
            guard let a = os[key], let b = ns[key] else { continue }
            if a.row(path: od.isPath(key)) != b.row(path: nd.isPath(key)) { changed.append(key) }
        }
    }
}
