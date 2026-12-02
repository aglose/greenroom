import Foundation

/// The `tree` tool, and what `inspect` takes from the trees: the accessibility tree, the View hierarchy and the windows
/// the engine answers (ViewHierarchy.swift), as compact indented lines. Where a node is one `screen` knows, its line
/// starts with the same ref, so what an agent reads it can act on. On demand only: a call asks the engine, nothing follows
/// a timer.
extension AgentTools {
    static let treeTool: Tool = (
        "tree", "The app's whole UI as a tree, indented two spaces a level, where screen is the flat list of what can be read or tapped. "
            + "kind accessibility (default): every node Views and Compose have, `e3 Button #save \"Save\" click`: its class, resource id, "
            + "text (desc= and hint= when it has them), what it can do (click longclick field pw-field checkable checked scroll disabled "
            + "hidden cut) and, with bounds, [l,t,r,b]; a node `screen` knows has its ref (a box that takes taps for one says `[tap box of e3]`). "
            + "Only the window on top, or with all every window (a menu, a dialog). kind views: the real View hierarchy of every window, "
            + "with what differs from a plain view (invisible, gone, alpha=, translate=, scale=, rotation=, z=, click, focused, [compose] "
            + "for a Compose host and [AndroidView] for a view inside one); it has no text and no refs. kind windows: just the windows "
            + "(class, size, place, activity and its state). kind compose (apksim 0.77.0 and later): views and, inside each Compose host, "
            + "its layout nodes as one tree, each with its stable id (`c220 BasicText Home.kt:79 \"Count 2\" tag=count click {padding "
            + "background clickable} ×12/0`: composable, call site, text, test tag, the modifiers that matter, and compositions/skips with "
            + "counting on; a view `v17 TextView #title \"Hi\" layout=header`); id answers that node's subtree; recompositions turns names "
            + "and counts on; inspect with id has its modifiers' values and its parameters. ref or text answers that node's subtree with the path above it; up climbs "
            + "that many levels first (the row a text is in); depth shows that many levels below it (0: the node alone). "
            + "At most \(treeLineLimit) lines: the answer says how many more and what narrows it.",
        schema(["kind": ["type": "string", "enum": ["accessibility", "views", "windows", "compose"]],
                "id": ["type": "string", "description": "kind compose: a node's id from an earlier tree (c220, v17): answer its subtree"],
                "ref": ["type": "string", "description": "a ref from screen: answer its subtree"],
                "text": ["type": "string", "description": "answer the subtree of the first node whose text, description or hint is this (a whole one first, else one containing it, in any case)"],
                "up": ["type": "integer", "description": "with ref or text: start this many levels above the node"],
                "depth": ["type": "integer", "description": "levels shown below the start (0 shows only it)"],
                "all": ["type": "boolean", "description": "accessibility: every window, not only the one on top; compose: the views of windows not shown too"],
                "bounds": ["type": "boolean", "description": "accessibility and compose: add each node's [l,t,r,b]"]]))

    static let treeLineLimit = 200

    // MARK: The tool

    func tree(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        let kind = args["kind"] as? String ?? "accessibility"
        guard ["accessibility", "views", "windows", "compose"].contains(kind) else { throw Failure(message: "kind is accessibility, views, windows or compose") }
        if kind == "compose" {
            if args["ref"] != nil { throw Failure(message: "kind compose takes id (c220, v17) or text, not ref") }
            return try composeTree(s, args)
        }
        if args["id"] != nil { throw Failure(message: "id goes with kind compose") }
        let ref = (args["ref"] as? String)?.trimmingCharacters(in: .whitespaces) ?? "", text = (args["text"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        if !ref.isEmpty, !text.isEmpty { throw Failure(message: "give ref or text, not both") }
        let depth = args["depth"] as? Int, up = max(args["up"] as? Int ?? 0, 0)
        if depth.map({ $0 < 0 }) == true { throw Failure(message: "depth is 0 or more") }
        if kind == "windows" {
            if !ref.isEmpty || !text.isEmpty || depth != nil || up > 0 { throw Failure(message: "ref, text, up and depth go with kind accessibility or views") }
            return windowsAnswer(s, ViewTree.windows(try command(s, "windows")))
        }
        let all = args["all"] as? Bool == true
        if all, kind == "views" { throw Failure(message: "all goes with kind accessibility: views answers every window") }
        // The refs `screen` hands out, brought up to date: the tree is read after them, a moment later than the screen.
        s.tree.update(nodes(s))
        let screen = s.tree.nodes
        let asked: ScreenNode? = ref.isEmpty ? nil : try resolveForTree(s, ref)
        if kind == "views" {
            let a11y = (asked != nil || !text.isEmpty) ? AccessTree.parse(try command(s, "nodes tree all")) : AccessTree()
            return viewsAnswer(s, ViewTree.parse(try command(s, "viewtree")), a11y: a11y, screen: screen, ref: asked, text: text, up: up, depth: depth)
        }
        return accessAnswer(s, AccessTree.parse(try command(s, all ? "nodes tree all" : "nodes tree")), screen: screen, ref: asked, text: text, up: up, depth: depth, all: all,
                            bounds: args["bounds"] as? Bool == true)
    }

    /// The node a ref names, as `screen` last had it.
    private func resolveForTree(_ s: Simulator, _ ref: String) throws -> ScreenNode {
        guard let n = s.tree.node(ref: ref) else { throw Failure(message: "\(ref) is not on screen: call screen") }
        return n
    }

    // MARK: Accessibility

    private func accessAnswer(_ s: Simulator, _ tree: AccessTree, screen: [ScreenNode], ref: ScreenNode?, text: String, up: Int, depth: Int?, all: Bool, bounds: Bool) -> String {
        let head = "\(id(s)) accessibility tree | \(activity(s))"
        guard !tree.nodes.isEmpty else { return head + " | no nodes: the app shows no window yet" }
        let refs = Self.treeRefs(tree, screen: screen)
        var from: Int
        var what = ""
        if let ref {
            guard let i = refs.own.first(where: { $0.value == ref.ref })?.key ?? Self.accessIndex(of: ref, in: tree) else {
                return "\(head) | \(ref.ref) \(ScreenNode.quote(ref.label)) is on screen but not in the tree of " + (all ? "any window" : "the window on top: try all")
            }
            from = i
            what = "of \(ref.ref)"
        } else if !text.isEmpty {
            guard let i = Self.accessIndex(text: text, in: tree) else {
                return "\(head) | no node with text \(ScreenNode.quote(text))" + (all ? "" : " in the window on top: try all")
            }
            from = i
            what = "of the node with text \(ScreenNode.quote(text))"
        } else {
            from = tree.hierarchy.roots[0]
        }
        let hasStart = !what.isEmpty
        from = tree.hierarchy.up(up, from: from)
        // Whole windows come with the one on top first: a menu is what the person sees, and the limit cuts the end.
        let starts = hasStart ? [from] : tree.hierarchy.roots.reversed()
        var lines: [String] = []
        var total = 0
        for start in starts {
            let base = tree.nodes[start].depth
            for i in tree.hierarchy.subtree(of: start) {
                let rel = tree.nodes[i].depth - base
                if let depth, rel > depth { continue }
                total += 1
                if lines.count >= Self.treeLineLimit { continue }
                var line = String(repeating: "  ", count: rel) + Self.accessLine(tree.nodes[i], ref: refs.own[i], box: refs.boxes[i], bounds: bounds)
                if let depth, rel == depth {
                    let below = tree.hierarchy.subtree(of: i).count - 1
                    if below > 0 { line += " (+\(below) below)" }
                }
                lines.append(line)
            }
        }
        var out = [head + " | " + (hasStart ? "subtree \(what): \(total) of \(tree.count) nodes" : "\(tree.count) nodes in \(tree.windows) window\(tree.windows == 1 ? "" : "s")" + (tree.windows > 1 ? ", the one on top first" : ""))]
        let path = tree.hierarchy.ancestors(of: from).map { Self.accessName(tree.nodes[$0]) }
        if !path.isEmpty { out.append("in: " + path.joined(separator: " > ")) }
        out += lines
        if total > lines.count {
            out.append("... \(total - lines.count) more nodes: narrow with ref or text (up climbs to a container), depth, or kind views for the Views alone")
        }
        return out.joined(separator: "\n")
    }

    /// `Button#save`, for a path.
    private static func accessName(_ n: AccessNode) -> String { n.simpleClass + (n.idName.isEmpty ? "" : "#" + n.idName) }

    /// A node's line, without its indent.
    static func accessLine(_ n: AccessNode, ref: String?, box: String?, bounds: Bool) -> String {
        var parts: [String] = []
        if let ref { parts.append(ref) }
        parts.append(n.simpleClass)
        if !n.idName.isEmpty { parts.append("#" + n.idName) }
        if !n.text.isEmpty { parts.append(clipped(n.text)) }
        if !n.desc.isEmpty { parts.append("desc=" + clipped(n.desc)) }
        if !n.hint.isEmpty { parts.append("hint=" + clipped(n.hint)) }
        parts += flagWords(n.flags)
        if let box { parts.append("[tap box of \(box)]") }
        if bounds { parts.append(n.bounds.text) }
        return parts.joined(separator: " ")
    }

    /// What a node can do and what state it is in, in the words `screen` uses where it has one. Focusable is left out of
    /// a line (nearly every control is); `inspect` has it.
    static func flagWords(_ f: AccessNode.Flags) -> [String] {
        var w: [String] = []
        if f.contains(.clickable) { w.append("click") }
        if f.contains(.longClickable) { w.append("longclick") }
        if f.contains(.editable) { w.append(f.contains(.password) ? "pw-field" : "field") } else if f.contains(.password) { w.append("password") }
        if f.contains(.checked) { w.append("checked") } else if f.contains(.checkable) { w.append("checkable") }
        if f.contains(.scrollable) { w.append("scroll") }
        if f.contains(.disabled) { w.append("disabled") }
        if !f.contains(.visible) { w.append("hidden") }
        if f.contains(.truncated) { w.append("cut") }
        return w
    }

    /// The same, and focusable, as words for `inspect`.
    static func stateWords(_ f: AccessNode.Flags) -> [String] {
        var w = flagWords(f).filter { $0 != "hidden" }
        if f.contains(.focusable) { w.append("focusable") }
        w.append(f.contains(.visible) ? "visible" : "not visible (scrolled away, covered or hidden)")
        return w
    }

    /// A text as quoted in an answer, cut where it is long.
    private static func clipped(_ s: String) -> String { ScreenNode.quote(s.count > 120 ? String(s.prefix(117)) + "…" : s) }

    // MARK: Refs

    private static func boundsKey(_ b: HierarchyBounds) -> String { "\(b.left),\(b.top),\(b.right),\(b.bottom)" }

    /// Which tree nodes `screen` knows, by index: a node with the bounds and label of one of its nodes has its ref, and an
    /// unlabelled box that takes taps for one (a row or tab, folded into its text there) is named by it in `boxes`.
    static func treeRefs(_ tree: AccessTree, screen: [ScreenNode]) -> (own: [Int: String], boxes: [Int: String]) {
        var queue: [String: [String]] = [:], boxes: [String: [String]] = [:]
        for n in screen where !n.ref.isEmpty {
            queue[boundsKey(HierarchyBounds(left: n.left, top: n.top, right: n.right, bottom: n.bottom)) + "|" + n.label, default: []].append(n.ref)
            if let h = n.hitBox { boxes[boundsKey(HierarchyBounds(left: h.left, top: h.top, right: h.right, bottom: h.bottom)), default: []].append(n.ref) }
        }
        var own: [Int: String] = [:], box: [Int: String] = [:]
        for (i, n) in tree.nodes.enumerated() {
            let key = boundsKey(n.bounds) + "|" + n.label
            if var q = queue[key], !q.isEmpty {
                own[i] = q.removeFirst()
                queue[key] = q
            } else if n.label.isEmpty, n.flags.contains(.clickable) || n.flags.contains(.editable), let r = boxes[boundsKey(n.bounds)]?.first {
                box[i] = r
            }
        }
        return (own, box)
    }

    /// The tree node `screen`'s node is: the first with its bounds and label (as the engine's `nodes` has them, which is
    /// what `screen` is made of).
    static func accessIndex(of n: ScreenNode, in tree: AccessTree) -> Int? {
        let b = HierarchyBounds(left: n.left, top: n.top, right: n.right, bottom: n.bottom)
        return tree.nodes.indices.first { tree[$0].bounds == b && tree[$0].label == n.label }
    }

    /// The first node whose text, description or hint is `text` whole, else one that contains it, in any case; a visible one first.
    static func accessIndex(text: String, in tree: AccessTree) -> Int? {
        func pick(_ ok: (AccessNode) -> Bool) -> Int? {
            let hits = tree.nodes.indices.filter { i in
                let n = tree[i]
                return ok(n)
            }
            return hits.first { tree[$0].flags.contains(.visible) } ?? hits.first
        }
        return pick { [$0.text, $0.desc, $0.hint].contains(text) }
            ?? pick { n in [n.text, n.desc, n.hint].contains { $0.localizedCaseInsensitiveContains(text) } }
    }

    // MARK: Windows and views

    private func windowsAnswer(_ s: Simulator, _ windows: [WindowInfo]) -> String {
        guard !windows.isEmpty else { return "\(id(s)) no windows: the app shows none yet" }
        return (["\(id(s)) \(windows.count) window\(windows.count == 1 ? "" : "s") | \(activity(s))"] + windows.enumerated().map { Self.windowLine($0.offset, $0.element) }).joined(separator: "\n")
    }

    /// `window 1 PopupLayout 360x320 at 454,160 focused MainActivity{resumed}`.
    static func windowLine(_ index: Int, _ w: WindowInfo) -> String {
        var parts = ["window \(index)", w.className, "\(w.bounds.width)x\(w.bounds.height)", "at \(w.bounds.left),\(w.bounds.top)"]
        if w.focused { parts.append("focused") }
        if w.visibility != .visible { parts.append(w.visibility == .gone ? "gone" : "invisible") }
        if !w.activity.isEmpty { parts.append(w.activity.hasPrefix(".") ? String(w.activity.dropFirst()) : w.activity) }
        if !w.activityState.isEmpty { parts[parts.count - 1] += "{\(w.activityState)}" }
        return parts.joined(separator: " ")
    }

    private static func number(_ d: Double) -> String { abs(d) < 1e9 && d == d.rounded() ? String(Int(d)) : String(format: "%g", d) }

    /// `FrameLayout #content @0,0 822x1782 alpha=0.5 click`, without its indent: the engine's own form.
    static func viewLine(_ v: ViewNode) -> String {
        var parts = [v.className]
        if !v.idName.isEmpty { parts.append("#" + v.idName) }
        parts.append("@\(v.bounds.left),\(v.bounds.top) \(v.bounds.width)x\(v.bounds.height)")
        parts += viewState(v)
        return parts.joined(separator: " ")
    }

    /// What differs in a view from a plain visible one, as the engine words it.
    static func viewState(_ v: ViewNode) -> [String] {
        var parts: [String] = []
        if v.visibility != .visible { parts.append(v.visibility == .gone ? "gone" : "invisible") }
        if let a = v.alpha { parts.append("alpha=\(number(a))") }
        if let t = v.translate { parts.append("translate=\(number(t.x)),\(number(t.y))") }
        if let z = v.z { parts.append("z=\(number(z))") }
        if let s = v.scale { parts.append("scale=\(number(s.x)),\(number(s.y))") }
        if let r = v.rotation { parts.append("rotation=\(number(r))") }
        if v.click { parts.append("click") }
        if v.longClick { parts.append("longclick") }
        if v.focused { parts.append("focused") }
        if v.compose { parts.append("[compose]") }
        if v.androidView { parts.append("[AndroidView]") }
        return parts + v.more
    }

    private func viewsAnswer(_ s: Simulator, _ tree: ViewTree, a11y: AccessTree, screen: [ScreenNode], ref: ScreenNode?, text: String, up: Int, depth: Int?) -> String {
        let head = "\(id(s)) view tree | \(activity(s))"
        guard !tree.windows.isEmpty else { return head + " | no views: the app shows no window yet" }
        var out: [String] = []
        var total = 0
        /// The views from `start` down, indented from `indent`, as many as are left of the limit.
        func list(_ window: ViewWindow, from start: Int, indent: Int) {
            let base = window.views[start].depth
            for i in window.views.subtree(of: start) {
                let rel = window.views[i].depth - base
                if let depth, rel > depth { continue }
                total += 1
                if out.count >= Self.treeLineLimit { continue }
                var line = String(repeating: "  ", count: rel + indent) + Self.viewLine(window.views[i])
                if let depth, rel == depth {
                    let below = window.views.subtree(of: i).count - 1
                    if below > 0 { line += " (+\(below) below)" }
                }
                out.append(line)
            }
        }
        if ref != nil || !text.isEmpty {
            // One view: the one a node is, or the one that holds it (a Compose node has no view of its own).
            let i = ref.flatMap { Self.accessIndex(of: $0, in: a11y) } ?? (text.isEmpty ? nil : Self.accessIndex(text: text, in: a11y))
            let named = ref.map { "\($0.ref) \(ScreenNode.quote($0.label))" } ?? "the node with text \(ScreenNode.quote(text))"
            guard let i else { return "\(head) | \(named) is not in the accessibility tree: call tree for what is there" }
            let found: (ViewTree.Place, String)
            if let p = tree.view(of: a11y[i]) { found = (p, "\(named) is this view") }
            else if let p = tree.host(of: a11y[i]) { found = (p, "\(named) has no view of its own: this view holds it") }
            else { return "\(head) | no view holds \(named)" }
            let window = tree.windows[found.0.window]
            let start = window.views.up(up, from: found.0.view)
            list(window, from: start, indent: 0)
            let path = window.views.ancestors(of: start).map { window.views[$0].className + (window.views[$0].idName.isEmpty ? "" : "#" + window.views[$0].idName) }
            out.insert(contentsOf: ["\(head) | \(found.1): \(total) of \(tree.viewCount) views",
                                    "in window \(window.index): " + (path.isEmpty ? "(its root)" : path.joined(separator: " > "))], at: 0)
            if total > out.count - 2 { out.append("... \(total - (out.count - 2)) more views: narrow with depth or up") }
            return out.joined(separator: "\n")
        }
        for window in tree.windows {
            total += 1
            if out.count < Self.treeLineLimit { out.append(Self.windowLine(window.index, window.info)) }
            for r in window.views.roots { list(window, from: r, indent: 1) }
        }
        out.insert("\(head) | \(tree.viewCount) views in \(tree.windows.count) window\(tree.windows.count == 1 ? "" : "s")", at: 0)
        if total > out.count - 1 { out.append("... \(total - (out.count - 1)) more lines: narrow with ref or text (up climbs to a container) or depth") }
        return out.joined(separator: "\n")
    }

    // MARK: What inspect adds

    /// What the trees say of the node `inspect` is about: its class, state, the path above it, how many nodes are under it,
    /// and, when a view has its bounds and class or id, the view's visibility, alpha and transforms. Nothing when the
    /// engine does not answer the trees (an older one), and a Compose node has no view of its own.
    func treeLines(for n: ScreenNode, in s: Simulator) -> [String] {
        let tree = AccessTree.parse(s.sendSync("nodes tree all"))
        guard let i = Self.accessIndex(of: n, in: tree) else { return [] }
        let node = tree[i]
        var lines = ["class: " + node.className, "state: " + Self.stateWords(node.flags).joined(separator: ", ")]
        let path = tree.hierarchy.ancestors(of: i).map { Self.accessName(tree[$0]) }
        if !path.isEmpty { lines.append("in: " + path.joined(separator: " > ")) }
        let kids = tree.hierarchy.children[i].count
        if kids > 0 { lines.append("children: \(kids) (\(tree.hierarchy.subtree(of: i).count - 1) in all)") }
        let views = ViewTree.parse(s.sendSync("viewtree"))
        if let p = views.view(of: node) {
            let v = views.windows[p.window].views[p.view]
            let state = Self.viewState(v)
            lines.append("view: " + v.className + (v.idName.isEmpty ? "" : " #" + v.idName) + (state.isEmpty ? ", an ordinary visible view" : ", " + state.joined(separator: " ")))
        } else if let p = views.host(of: node), views.windows[p.window].views[p.view].compose {
            lines.append("view: none of its own, drawn by Compose in " + views.windows[p.window].views[p.view].className)
        }
        return lines
    }
}
