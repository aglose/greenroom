import Foundation

// What the engine says of an app's whole UI, as values: the accessibility tree (`nodes tree [all]`), the View hierarchy
// of every window (`viewtree`) and the windows alone (`windows`). The agent's `tree` and `inspect` read these, and the
// inspector pane is to be built on them. Foundation only, no state: safe to parse and read on any thread.
//
// The formats are the engine's as 0.76.0 answers them (read off a running engine, not its documentation):
//   nodes tree   records ended by U+001E, fields by a tab: depth, class, resource id, flags, `l,t,r,b`, text, description, hint.
//   viewtree     `window N: Class@x,y WxH [focused] [invisible|gone] [Activity{state}]`, then the window's views, two spaces
//                to a level starting at two: `Class #id @x,y WxH` and what differs from a plain view, then `  (N views)`.
//                A control reply is one line, so the lines come joined with "; " (a file would have newlines).
//   windows      the same window lines, with no `window N:` and a "; " at the end.
// A node of another kind (a Compose layout node, with its composable's name and recomposition count) is another
// struct beside these, held in a `Hierarchy` of its own.

/// Screen pixels, left, top, right, bottom.
struct HierarchyBounds: Equatable {
    var left = 0, top = 0, right = 0, bottom = 0
    var width: Int { right - left }
    var height: Int { bottom - top }

    /// `l,t,r,b`, as the engine writes it.
    init?(_ text: Substring) {
        let n = text.split(separator: ",", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard n.count == 4, let l = n[0], let t = n[1], let r = n[2], let b = n[3] else { return nil }
        (left, top, right, bottom) = (l, t, r, b)
    }
    init(left: Int, top: Int, right: Int, bottom: Int) { (self.left, self.top, self.right, self.bottom) = (left, top, right, bottom) }
    /// A view's `@x,y WxH`.
    init(x: Int, y: Int, width: Int, height: Int) { self.init(left: x, top: y, right: x + width, bottom: y + height) }

    var text: String { "[\(left),\(top),\(right),\(bottom)]" }
    func contains(_ other: HierarchyBounds) -> Bool { other.left >= left && other.top >= top && other.right <= right && other.bottom <= bottom }
}

/// What a tree's nodes have in common: how deep they are. A tree is nodes in document order, parents before children.
protocol HierarchyNode {
    var depth: Int { get }
}

/// Nodes in document order with their parents and children. A node's parent is the nearest node before it that is
/// shallower; a node that has none is a root (a window's). A tree's nodes are one run: `subtree(of:)` is a range.
struct Hierarchy<Node: HierarchyNode> {
    let nodes: [Node]
    private(set) var parents: [Int?] = []
    private(set) var children: [[Int]] = []
    private(set) var roots: [Int] = []
    private var ends: [Int] = []

    init(_ nodes: [Node]) {
        self.nodes = nodes
        var open: [Int] = []   // the chain from a root down to the node before this one
        parents = Array(repeating: nil, count: nodes.count)
        children = Array(repeating: [], count: nodes.count)
        ends = Array(repeating: nodes.count, count: nodes.count)
        for (i, n) in nodes.enumerated() {
            while let top = open.last, nodes[top].depth >= n.depth {
                ends[top] = i
                open.removeLast()
            }
            if let top = open.last { parents[i] = top; children[top].append(i) } else { roots.append(i) }
            open.append(i)
        }
    }

    var isEmpty: Bool { nodes.isEmpty }
    var count: Int { nodes.count }
    subscript(i: Int) -> Node { nodes[i] }

    /// The node and everything under it.
    func subtree(of i: Int) -> Range<Int> { i..<ends[i] }

    /// From a root down to the node's parent.
    func ancestors(of i: Int) -> [Int] {
        var chain: [Int] = []
        var at = parents[i]
        while let p = at { chain.append(p); at = parents[p] }
        return chain.reversed()
    }

    /// The node `levels` above this one, or its root if there are fewer.
    func up(_ levels: Int, from i: Int) -> Int {
        var at = i
        for _ in 0..<max(levels, 0) { guard let p = parents[at] else { break }; at = p }
        return at
    }
}

// MARK: The accessibility tree

/// One node of `nodes tree`: a View, or a Compose node as its semantics tell it (they come as `android.view.View`).
struct AccessNode: HierarchyNode {
    var depth = 0
    /// The class as written: `android.widget.TextView`.
    var className = ""
    /// The resource's full name (`com.example:id/save`, `android:id/content`), or empty.
    var resourceId = ""
    var flags = Flags()
    var bounds = HierarchyBounds(left: 0, top: 0, right: 0, bottom: 0)
    /// Blank for a password field, which the engine already empties.
    var text = "", desc = "", hint = ""

    /// The engine's letters, c l e k K s f p d v t.
    struct Flags: OptionSet {
        let rawValue: Int
        static let clickable = Flags(rawValue: 1), longClickable = Flags(rawValue: 2), editable = Flags(rawValue: 4)
        static let checkable = Flags(rawValue: 8), checked = Flags(rawValue: 16), scrollable = Flags(rawValue: 32)
        static let focusable = Flags(rawValue: 64), password = Flags(rawValue: 128), disabled = Flags(rawValue: 256)
        /// Visible to the user: a node without it is scrolled away, covered or hidden.
        static let visible = Flags(rawValue: 512)
        /// Its text is cut off.
        static let truncated = Flags(rawValue: 1024)
        private static let letters: [(Character, Flags)] = [("c", .clickable), ("l", .longClickable), ("e", .editable), ("k", .checkable), ("K", .checked),
                                                            ("s", .scrollable), ("f", .focusable), ("p", .password), ("d", .disabled), ("v", .visible), ("t", .truncated)]
        /// A letter the engine adds later is left out, not an error.
        init(letters text: Substring) {
            var f = Flags()
            for ch in text { if let hit = Self.letters.first(where: { $0.0 == ch }) { f.insert(hit.1) } }
            self = f
        }
        init(rawValue: Int) { self.rawValue = rawValue }
        var letters: String { String(Self.letters.filter { contains($0.1) }.map(\.0)) }
    }

    /// What it says, as `screen` has it: the text, else the description, else the hint.
    var label: String { !text.isEmpty ? text : (!desc.isEmpty ? desc : hint) }
    /// `TextView` for `android.widget.TextView`.
    var simpleClass: String { className.split(separator: ".").last.map(String.init) ?? className }
    /// The resource's name without its package: `save`.
    var idName: String { resourceId.split(separator: "/").last.map(String.init) ?? "" }
}

/// The accessibility tree of the windows the engine answered: one root a window.
struct AccessTree {
    let hierarchy: Hierarchy<AccessNode>
    init(_ nodes: [AccessNode] = []) { hierarchy = Hierarchy(nodes) }
    var nodes: [AccessNode] { hierarchy.nodes }
    var count: Int { hierarchy.count }
    subscript(i: Int) -> AccessNode { hierarchy[i] }
    /// How many windows' roots it holds (`nodes tree` answers one window, `all` every one).
    var windows: Int { hierarchy.roots.count }

    /// The engine's `nodes tree` answer. A record that is not nine fields of the form is skipped; an error answer is none.
    static func parse(_ raw: String) -> AccessTree {
        if raw.hasPrefix("error") { return AccessTree() }
        var out: [AccessNode] = []
        for record in raw.split(separator: "\u{1E}") {
            let f = record.trimmingCharacters(in: .newlines).split(separator: "\t", maxSplits: 7, omittingEmptySubsequences: false)
            guard f.count >= 5, let depth = Int(f[0]), let bounds = HierarchyBounds(f[4]) else { continue }
            var n = AccessNode(depth: depth, className: String(f[1]), resourceId: String(f[2]), flags: AccessNode.Flags(letters: f[3]), bounds: bounds)
            if f.count > 5 { n.text = String(f[5]) }
            if f.count > 6 { n.desc = String(f[6]) }
            if f.count > 7 { n.hint = String(f[7]) }
            out.append(n)
        }
        return AccessTree(out)
    }
}

// MARK: The windows and their views

/// A window the engine lists, from `windows` or the head of a window in `viewtree`.
struct WindowInfo: Equatable {
    /// The root view's class: `DecorView`, `PopupLayout`.
    var className = ""
    var bounds = HierarchyBounds(left: 0, top: 0, right: 0, bottom: 0)
    var focused = false
    var visibility = ViewNode.Visibility.visible
    /// The activity it belongs to as the engine names it (`.MainActivity`), and its state (`resumed`, `stopped`, `finishing`,
    /// `destroyed`, `paused`), when it has one.
    var activity = "", activityState = ""

    /// `DecorView@0,0 822x1782 [focused] .MainActivity{resumed}`, or nil when it is not a window's line.
    static func parse(_ line: Substring) -> WindowInfo? {
        let words = line.split(separator: " ", omittingEmptySubsequences: true)
        guard words.count >= 2, let at = words[0].firstIndex(of: "@"),
              let xy = ViewNode.point(words[0][words[0].index(after: at)...]), let size = ViewNode.size(words[1]) else { return nil }
        var w = WindowInfo(className: String(words[0][..<at]), bounds: HierarchyBounds(x: xy.0, y: xy.1, width: size.0, height: size.1))
        for word in words.dropFirst(2) {
            switch word {
            case "focused": w.focused = true
            case "invisible": w.visibility = .invisible
            case "gone": w.visibility = .gone
            default:
                if let open = word.firstIndex(of: "{"), word.hasSuffix("}") {
                    w.activity = String(word[..<open])
                    w.activityState = String(word[word.index(after: open)..<word.index(before: word.endIndex)])
                }
            }
        }
        return w
    }
}

/// One view of `viewtree`: what the engine says of it, and only what differs from a plain visible view.
struct ViewNode: HierarchyNode {
    /// 0 for a window's root view.
    var depth = 0
    /// The class's simple name, or the whole name of an anonymous or nested one (`androidx.activity.EdgeToEdge$enableEdgeToEdge$1$2`).
    var className = ""
    /// The id's name without its package: `content`.
    var idName = ""
    var bounds = HierarchyBounds(left: 0, top: 0, right: 0, bottom: 0)
    enum Visibility { case visible, invisible, gone }
    var visibility = Visibility.visible
    var alpha: Double?
    var translate: (x: Double, y: Double)?
    var z: Double?
    var scale: (x: Double, y: Double)?
    var rotation: Double?
    var click = false, longClick = false, focused = false
    /// A Compose host, opaque here: what is inside is in the accessibility tree.
    var compose = false
    /// A view hosted inside Compose.
    var androidView = false
    /// Words the engine adds later, kept as written.
    var more: [String] = []

    /// Whether it has been moved, scaled, turned or made see-through.
    var transformed: Bool { alpha != nil || translate != nil || z != nil || scale != nil || rotation != nil }

    static func point(_ s: Substring) -> (Int, Int)? {
        let p = s.split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
        guard p.count == 2, let x = p[0], let y = p[1] else { return nil }
        return (x, y)
    }
    static func size(_ s: Substring) -> (Int, Int)? {
        let p = s.split(separator: "x", omittingEmptySubsequences: false).map { Int($0) }
        guard p.count == 2, let w = p[0], let h = p[1] else { return nil }
        return (w, h)
    }
    private static func pair(_ s: Substring) -> (x: Double, y: Double)? {
        let p = s.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
        guard p.count == 2, let x = p[0], let y = p[1] else { return nil }
        return (x, y)
    }

    /// `FrameLayout #content @0,0 822x1782 alpha=0.5 click`, without its indent.
    static func parse(_ line: Substring, depth: Int) -> ViewNode? {
        let words = line.split(separator: " ", omittingEmptySubsequences: true)
        guard let name = words.first, !name.hasPrefix("#"), !name.hasPrefix("@") else { return nil }
        var v = ViewNode(depth: depth, className: String(name))
        var placed = false
        var at = 1
        while at < words.count {
            let w = words[at]
            at += 1
            if w.hasPrefix("#") { v.idName = String(w.dropFirst()) }
            else if w.hasPrefix("@"), let xy = point(w.dropFirst()), at < words.count, let size = size(words[at]) {
                v.bounds = HierarchyBounds(x: xy.0, y: xy.1, width: size.0, height: size.1)
                placed = true
                at += 1
            }
            else if w == "invisible" { v.visibility = .invisible }
            else if w == "gone" { v.visibility = .gone }
            else if w == "click" { v.click = true }
            else if w == "longclick" { v.longClick = true }
            else if w == "focused" { v.focused = true }
            else if w == "[compose]" { v.compose = true }
            else if w == "[AndroidView]" { v.androidView = true }
            else if w.hasPrefix("alpha="), let a = Double(w.dropFirst(6)) { v.alpha = a }
            else if w.hasPrefix("z="), let z = Double(w.dropFirst(2)) { v.z = z }
            else if w.hasPrefix("rotation="), let r = Double(w.dropFirst(9)) { v.rotation = r }
            else if w.hasPrefix("translate="), let t = pair(w.dropFirst(10)) { v.translate = t }
            else if w.hasPrefix("scale="), let s = pair(w.dropFirst(6)) { v.scale = s }
            else { v.more.append(String(w)) }
        }
        return placed ? v : nil
    }
}

/// One window of `viewtree`: its head and its views.
struct ViewWindow {
    var index = 0
    var info = WindowInfo()
    var views = Hierarchy<ViewNode>([])
    /// The count the engine ended it with, `(11 views)`: the views it listed are as many unless the answer was cut.
    var declaredCount: Int?
}

/// The View hierarchy of every window the engine answered, bottom window first.
struct ViewTree {
    var windows: [ViewWindow] = []
    var viewCount: Int { windows.reduce(0) { $0 + $1.views.count } }

    /// The lines of an answer: a file's, or a control reply's, where they are joined with "; " (and may end with one).
    static func lines(_ raw: String) -> [Substring] {
        var s = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if s.hasSuffix(";") { s = s.dropLast() }
        if s.contains("\n") { return s.split(separator: "\n", omittingEmptySubsequences: true) }
        return s.components(separatedBy: "; ").map { Substring($0) }.filter { !$0.allSatisfy(\.isWhitespace) }
    }

    /// The engine's `viewtree` answer. A line that is none of a window's head, a view or a count is skipped.
    static func parse(_ raw: String) -> ViewTree {
        if raw.hasPrefix("error") { return ViewTree() }
        var done: [ViewWindow] = []
        var open: ViewWindow?
        var views: [ViewNode] = []
        func close() {
            guard var w = open else { return }
            w.views = Hierarchy(views)
            done.append(w)
            open = nil
            views = []
        }
        for line in lines(raw) {
            if line.hasPrefix("window "), let colon = line.firstIndex(of: ":"), let n = Int(line[line.index(line.startIndex, offsetBy: 7)..<colon]) {
                close()
                guard let info = WindowInfo.parse(line[line.index(after: colon)...]) else { continue }
                open = ViewWindow(index: n, info: info)
                continue
            }
            let indent = line.prefix { $0 == " " }.count
            let body = line.dropFirst(indent)
            guard open != nil, indent >= 2 else { continue }
            if body.hasPrefix("("), body.hasSuffix(" views)") || body.hasSuffix(" view)") {
                open?.declaredCount = Int(body.dropFirst().prefix { $0.isNumber })
            } else if let v = ViewNode.parse(body, depth: indent / 2 - 1) {
                views.append(v)
            }
        }
        close()
        return ViewTree(windows: done)
    }

    /// The windows of a `windows` answer: their lines alone, with no `window N:` before them.
    static func windows(_ raw: String) -> [WindowInfo] {
        if raw.hasPrefix("error") { return [] }
        return lines(raw).compactMap { line in
            let head = line.hasPrefix("window "), colon = line.firstIndex(of: ":")
            return WindowInfo.parse(head ? colon.map { line[line.index(after: $0)...] } ?? line : line)
        }
    }

    /// Where a view is: its window's place in `windows` and its index in that window's views.
    struct Place: Equatable { var window: Int, view: Int }

    /// The view an accessibility node is, when one has its bounds and is of its class or has its id (a View-based
    /// screen). A Compose node has none of its own: `host(of:)`.
    func view(of node: AccessNode) -> Place? {
        for (w, window) in windows.enumerated().reversed() {   // the window on top first
            let same = window.views.nodes.indices.filter { window.views[$0].bounds == node.bounds && window.views[$0].visibility != .gone }
            if let byId = node.idName.isEmpty ? nil : same.last(where: { window.views[$0].idName == node.idName }) { return Place(window: w, view: byId) }
            if let byClass = same.last(where: { window.views[$0].className == node.simpleClass }) { return Place(window: w, view: byClass) }
        }
        return nil
    }

    /// The smallest view that holds a node's bounds, in the window on top that has one: for a Compose node, the host. Of
    /// views the same size (a Compose host and the views it keeps beside it) the Compose host, else the innermost.
    func host(of node: AccessNode) -> Place? {
        for (w, window) in windows.enumerated().reversed() {
            let holding = window.views.nodes.indices.filter { window.views[$0].bounds.contains(node.bounds) && window.views[$0].visibility != .gone && window.views[$0].bounds.width > 0 }
            func area(_ i: Int) -> Int { window.views[i].bounds.width * window.views[i].bounds.height }
            if let i = holding.min(by: { a, b in
                if area(a) != area(b) { return area(a) < area(b) }
                if window.views[a].compose != window.views[b].compose { return window.views[a].compose }
                return a > b
            }) { return Place(window: w, view: i) }
        }
        return nil
    }
}
