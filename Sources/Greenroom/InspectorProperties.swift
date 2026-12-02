import Foundation

/// What the inspector says of a picked row, as sections of names and values: everything its layer's tree has, and
/// from the other tree the same thing seen there (a node's View: visibility, alpha, transforms, or "drawn by its
/// Compose host"; a View's accessibility node: what it says, its state, its problems). Foundation only.
struct InspectorProperties: Equatable {
    struct Row: Equatable {
        enum Tone { case plain, mute, warning, good }
        var name: String, value: String
        var tone = Tone.plain
    }
    struct Section: Equatable {
        var title: String
        var rows: [Row]
    }

    var title = ""
    var subtitle = ""
    /// A short verdict for a tappable node: "OK", "No label", "Small".
    var verdict: (text: String, ok: Bool)?
    var sections: [Section] = []
    /// The `gr` command (a script's, Scripts.swift) that taps it: `gr tap-text "Save"`, else `gr tap 120 300`.
    var command = ""

    static func == (a: InspectorProperties, b: InspectorProperties) -> Bool {
        a.title == b.title && a.subtitle == b.subtitle && a.verdict?.text == b.verdict?.text && a.verdict?.ok == b.verdict?.ok
            && a.sections == b.sections && a.command == b.command
    }

    /// `join`: the other layer's reading, when there is one. `detail`: the Compose layer's `ui node` of this row.
    init(_ i: Int, of s: InspectorSnapshot, join: InspectorSnapshot?, detail: UINodeDetail? = nil) {
        if s.layer == .compose { self = InspectorProperties(compose: i, of: s, detail: detail); return }
        let it = s.items[i]
        let d = s.density
        title = it.simpleClass
        func px(_ b: HierarchyBounds) -> String { "\(b.left), \(b.top) – \(b.right), \(b.bottom)" }
        func dp(_ v: Int) -> String { InspectorSnapshot.short((Double(v) / d * 10).rounded() / 10) }
        var layout = [
            Row(name: "Bounds", value: px(it.bounds) + " px"),
            Row(name: "Size", value: "\(it.bounds.width) × \(it.bounds.height) px"),
            Row(name: "Size in dp", value: "\(dp(it.bounds.width)) × \(dp(it.bounds.height)) dp"),
            Row(name: "Position", value: "\(dp(it.bounds.left)), \(dp(it.bounds.top)) dp"),
        ]
        if it.kind == .window {
            subtitle = it.label
            sections.append(Section(title: "Window", rows: windowRows(it, s)))
            sections.append(Section(title: "Layout", rows: layout))
            let nodes = s.subtree(of: i).count - 1
            sections.append(Section(title: "Holds", rows: [Row(name: s.layer == .views ? "Views" : "Nodes", value: "\(nodes)")]))
            command = ""
            return
        }
        subtitle = it.className
        layout.append(Row(name: "Taps at", value: "\(it.bounds.left + it.bounds.width / 2), \(it.bounds.top + it.bounds.height / 2)"))
        if !it.onScreen { layout.append(Row(name: "Seen", value: "no: scrolled away, covered, hidden or of no size", tone: .mute)) }

        var access: (AccessNode, InspectorItem)?
        var view: (ViewNode, WindowInfo, InspectorItem)?
        switch s.layer {
        case .accessibility:
            access = (s.access[it.source], it)
            // Its own View has its bounds; a larger one that holds it is its host (below).
            if let join, let j = join.counterpart(of: it), join.items[j].kind == .node, join.items[j].bounds == it.bounds || (!it.idName.isEmpty && join.items[j].idName == it.idName) {
                let w = join.views.windows[join.items[j].window]
                view = (w.views[join.items[j].source], w.info, join.items[j])
            }
        case .compose:
            break
        case .views:
            let w = s.views.windows[it.window]
            view = (w.views[it.source], w.info, it)
            if let join, let j = join.counterpart(of: it), join.items[j].kind == .node, join.items[j].bounds == it.bounds || (!it.idName.isEmpty && join.items[j].idName == it.idName) {
                access = (join.access[join.items[j].source], join.items[j])
            }
        }

        var identity = [Row(name: "Class", value: it.className)]
        if s.layer == .accessibility, let (n, _) = access, !n.resourceId.isEmpty { identity.append(Row(name: "Id", value: n.resourceId)) }
        else if !it.idName.isEmpty { identity.append(Row(name: "Id", value: it.idName)) }
        identity.append(Row(name: "Window", value: "\(it.window + 1)"))
        sections.append(Section(title: "Node", rows: identity))

        if let (n, a) = access {
            var text: [Row] = []
            if n.flags.contains(.password) { text.append(Row(name: "Text", value: "hidden: a password field", tone: .mute)) }
            else if !n.text.isEmpty { text.append(Row(name: "Text", value: n.text)) }
            if !n.desc.isEmpty { text.append(Row(name: "Description", value: n.desc)) }
            if !n.hint.isEmpty { text.append(Row(name: "Hint", value: n.hint)) }
            if text.isEmpty { text.append(Row(name: "Text", value: "none", tone: .mute)) }
            sections.append(Section(title: s.layer == .accessibility ? "Says" : "Says (its accessibility node)", rows: text))
            sections.append(Section(title: "State", rows: [Row(name: "Flags", value: Self.flagWords(n.flags))]))
            var problems: [Row] = []
            if a.problems.contains(.noLabel) { problems.append(Row(name: "No label", value: "a screen reader says nothing for this control", tone: .warning)) }
            if a.problems.contains(.small) {
                problems.append(Row(name: "Small", value: "\(dp(a.bounds.width)) × \(dp(a.bounds.height)) dp: a target is 48 × 48 dp at least", tone: .warning))
            }
            if a.tappable {
                verdict = a.problems.isEmpty ? ("OK", true) : (a.problems == [.noLabel, .small] ? "Small, no label" : a.problems.contains(.noLabel) ? "No label" : "Small", false)
                if problems.isEmpty { problems.append(Row(name: "Target", value: "labelled, 48 dp or more", tone: .good)) }
            }
            if !problems.isEmpty { sections.append(Section(title: "Accessibility", rows: problems)) }
            command = n.label.isEmpty ? "" : "gr tap-text \(ScreenNode.quote(n.label))"
        } else if s.layer == .views {
            sections.append(Section(title: "Says", rows: [Row(name: "Accessibility", value: join == nil ? "reading the accessibility tree…" : "no accessibility node of its bounds", tone: .mute)]))
            if !it.problems.isEmpty {
                verdict = ("Small", false)
                sections.append(Section(title: "Accessibility", rows: [Row(name: "Small", value: "\(dp(it.bounds.width)) × \(dp(it.bounds.height)) dp: a target is 48 × 48 dp at least", tone: .warning)]))
            }
        }
        if command.isEmpty { command = "gr tap \(it.bounds.left + it.bounds.width / 2) \(it.bounds.top + it.bounds.height / 2)" }

        sections.append(Section(title: "Layout", rows: layout))

        if let (v, _, vi) = view {
            var rows: [Row] = []
            if s.layer == .accessibility { rows.append(Row(name: "View", value: vi.simpleClass + (vi.idName.isEmpty ? "" : " #" + vi.idName))) }
            rows.append(Row(name: "Visibility", value: v.visibility == .visible ? "visible" : v.visibility == .gone ? "gone" : "invisible",
                            tone: v.visibility == .visible ? .plain : .warning))
            rows.append(Row(name: "Alpha", value: v.alpha.map(InspectorSnapshot.short) ?? "1"))
            if let t = v.translate { rows.append(Row(name: "Translate", value: "\(InspectorSnapshot.short(t.x)), \(InspectorSnapshot.short(t.y)) px")) }
            if let sc = v.scale { rows.append(Row(name: "Scale", value: "\(InspectorSnapshot.short(sc.x)) × \(InspectorSnapshot.short(sc.y))")) }
            if let r = v.rotation { rows.append(Row(name: "Rotation", value: InspectorSnapshot.short(r) + "°")) }
            if let z = v.z { rows.append(Row(name: "Z", value: InspectorSnapshot.short(z))) }
            if v.translate == nil && v.scale == nil && v.rotation == nil && v.z == nil { rows.append(Row(name: "Transforms", value: "none", tone: .mute)) }
            var does: [String] = []
            if v.click { does.append("clickable") }
            if v.longClick { does.append("long-clickable") }
            if v.focused { does.append("focused") }
            if v.compose { does.append("hosts Compose") }
            if v.androidView { does.append("inside Compose") }
            does += v.more
            if !does.isEmpty { rows.append(Row(name: "Also", value: does.joined(separator: ", "))) }
            sections.append(Section(title: "View", rows: rows))
        } else if s.layer == .accessibility {
            let host = join.flatMap { j -> String? in
                guard let at = j.counterpart(of: it), j.items[at].kind == .node else { return nil }
                let hv = j.items[at]
                let w = j.views.windows[hv.window]
                return (w.views[hv.source].compose ? "drawn by its Compose host, " : "no View of its own; inside ") + hv.simpleClass + (hv.idName.isEmpty ? "" : " #" + hv.idName)
            }
            sections.append(Section(title: "View", rows: [Row(name: "View", value: host ?? (join == nil ? "reading the views…" : "none found"), tone: .mute)]))
        }

        let path = s.ancestors(of: i).map { s.items[$0] }.map { $0.kind == .window ? $0.simpleClass : $0.simpleClass + ($0.idName.isEmpty ? "" : " #" + $0.idName) }
        sections.append(Section(title: "Path", rows: [Row(name: "Above", value: path.joined(separator: " › "))]))
        let kids = s.children[i].map { s.items[$0] }
        var under = [Row(name: "Children", value: "\(kids.count)")]
        for k in kids.prefix(8) { under.append(Row(name: "", value: k.simpleClass + (k.idName.isEmpty ? "" : " #" + k.idName) + (k.label.isEmpty ? "" : " “\(k.label.prefix(40))”"))) }
        if kids.count > 8 { under.append(Row(name: "", value: "and \(kids.count - 8) more", tone: .mute)) }
        sections.append(Section(title: "Children", rows: under))
    }

    /// A row of the Compose layer: what `ui tree` says of it at once, and what `ui node` adds when it has come (modifiers
    /// with their values, the composable's parameters, semantics, the calls around it with their counts; for a view its
    /// layout params, padding, drawables, text attributes and the layout XML it came from).
    init(compose i: Int, of s: InspectorSnapshot, detail: UINodeDetail?) {
        let it = s.items[i]
        let n = s.ui[it.source]
        let d = s.density
        func dp(_ v: Int) -> String { InspectorSnapshot.short((Double(v) / d * 10).rounded() / 10) }
        func short(_ x: Any?) -> String { UINodeDetail.short(UITree.text(x)) }
        title = it.simpleClass
        let b = it.bounds
        var layout = [Row(name: "Bounds", value: "\(b.left), \(b.top) – \(b.right), \(b.bottom) px"),
                      Row(name: "Size", value: "\(b.width) × \(b.height) px"),
                      Row(name: "Size in dp", value: "\(dp(b.width)) × \(dp(b.height)) dp"),
                      Row(name: "Position", value: "\(dp(b.left)), \(dp(b.top)) dp")]
        if n.kind == .window {
            subtitle = n.className
            var rows = [Row(name: "Id", value: n.id), Row(name: "Title", value: n.title)]
            if !n.activity.isEmpty { rows.append(Row(name: "Activity", value: n.activity + (n.state.isEmpty ? "" : " (\(n.state))"))) }
            rows.append(Row(name: "Type", value: Self.windowType(n.windowType)))
            if n.focused { rows.append(Row(name: "Focused", value: "yes")) }
            if n.visibility != "visible" { rows.append(Row(name: "Visibility", value: n.visibility, tone: .warning)) }
            sections = [Section(title: "Window", rows: rows), Section(title: "Layout", rows: layout),
                        Section(title: "Holds", rows: [Row(name: "Nodes", value: "\(s.subtree(of: i).count - 1)")])]
            return
        }
        layout.append(Row(name: "Taps at", value: "\(b.left + b.width / 2), \(b.top + b.height / 2)"))
        if !it.onScreen { layout.append(Row(name: "Seen", value: n.placed ? "no: hidden, of no size or out of the layout" : "no: measured, not placed", tone: .mute)) }
        if let detail {
            if let f = detail.json["frame"] as? [Int], f.count == 4 { layout.append(Row(name: "In its parent", value: "\(f[0]), \(f[1]) – \(f[2]), \(f[3]) px")) }
            if let m = detail.json["measured"] as? [Int], m.count == 2 { layout.append(Row(name: "Measured", value: "\(m[0]) × \(m[1]) px")) }
            if let p = detail.json["padding"] as? [Int], p.count == 4, p != [0, 0, 0, 0] { layout.append(Row(name: "Padding", value: p.map(String.init).joined(separator: ", ") + " px (l, t, r, b)")) }
            if let lp = detail.object("layoutParams") {
                var words = ["\(UITree.text(lp["width"])) × \(UITree.text(lp["height"]))"]
                if let m = lp["margins"] as? [Int], m != [0, 0, 0, 0] { words.append("margins " + m.map(String.init).joined(separator: ", ")) }
                for (k, v) in lp.sorted(by: { $0.key < $1.key }) where !["class", "width", "height", "margins"].contains(k) { words.append("\(k) \(UITree.text(v))") }
                layout.append(Row(name: "Layout params", value: words.joined(separator: "; ")))
            }
            if let mp = detail.string("measurePolicy") { layout.append(Row(name: "Measured by", value: mp.split(separator: ".").last.map(String.init) ?? mp)) }
        }

        var node = [Row(name: "Id", value: n.id)]
        switch n.kind {
        case .view:
            subtitle = n.className
            if !n.resId.isEmpty { node.append(Row(name: "Resource id", value: n.resId)) }
            let xml = detail?.string("layout") ?? (n.layout.isEmpty ? nil : n.layout)
            node.append(Row(name: "Layout XML", value: xml.map { $0.contains(":layout/") ? $0 : "layout/\($0).xml" } ?? "none: made in code", tone: xml == nil ? .mute : .plain))
            if let classes = detail?.json["classes"] as? [String], !classes.isEmpty { node.append(Row(name: "Extends", value: classes.joined(separator: " › "))) }
            if n.interop { node.append(Row(name: "In Compose", value: "an AndroidView's view: its parent is the layout node it sits in")) }
            if n.isHost {
                let h = s.ui.hosts[n.id]
                node.append(Row(name: "Compose host", value: h?.source == "layout" ? "its children are Compose's layout nodes" : "its children are what Compose publishes to accessibility",
                                tone: h?.source == "layout" ? .plain : .warning))
                if let note = h?.note, !note.isEmpty { node.append(Row(name: "Why", value: note, tone: .warning)) }
            }
        case .compose:
            subtitle = n.src.isEmpty ? "a Compose layout node" : "\(n.name) at \(n.src)"
            if !n.name.isEmpty { node.append(Row(name: "Composable", value: n.name)) }
            if !n.src.isEmpty { node.append(Row(name: "Call site", value: n.src)) }
            if n.name.isEmpty { node.append(Row(name: "Composable", value: s.ui.names == "on" ? "not named yet (names reach what composes from now)" : "names are \(s.ui.names)", tone: .mute)) }
            node.append(Row(name: "Host", value: n.host))
            if !n.a11y.isEmpty { node.append(Row(name: "Accessibility", value: n.a11y)) }
        case .window: break
        }
        node.append(Row(name: "Window", value: "\(it.window + 1)"))
        sections.append(Section(title: "Node", rows: node))

        // What it says.
        var says: [Row] = []
        if n.password { says.append(Row(name: "Text", value: "hidden: a password field", tone: .mute)) }
        else if !n.text.isEmpty { says.append(Row(name: "Text", value: n.text)) }
        if !n.hint.isEmpty { says.append(Row(name: "Hint", value: n.hint)) }
        if !n.desc.isEmpty { says.append(Row(name: "Description", value: n.desc)) }
        if n.kind == .compose, n.hasSemantics {
            for (k, v) in n.semantics { says.append(Row(name: k, value: v)) }
            if n.semantics.isEmpty { says.append(Row(name: "Semantics", value: "a semantics modifier with nothing set", tone: .mute)) }
        }
        if !says.isEmpty { sections.append(Section(title: n.kind == .compose ? "Semantics" : "Says", rows: says)) }
        if it.tappable { verdict = it.problems.contains(.small) ? ("Small", false) : ("OK", true) }
        if it.problems.contains(.small) {
            sections.append(Section(title: "Accessibility", rows: [Row(name: "Small", value: "\(dp(b.width)) × \(dp(b.height)) dp: a target is 48 × 48 dp at least", tone: .warning)]))
        }

        // Recompositions, with counting on.
        if let c = s.ui.counts(of: n) {
            sections.append(Section(title: "Recompositions", rows: [
                Row(name: "Counted call", value: c.call.name + (c.call.src.isEmpty ? "" : " at \(c.call.src)")),
                Row(name: "Compositions", value: "\(c.compositions)", tone: it.hot ? .warning : .plain),
                Row(name: "Skips", value: "\(c.skips)"),
            ]))
        }

        sections.append(Section(title: "Layout", rows: layout))

        if n.kind == .compose {
            let mods = detail.map { $0.modifierLines } ?? n.modifiers.map(UINode.modifierWord)
            sections.append(Section(title: "Modifiers" + (detail == nil ? " (reading values…)" : ""),
                                    rows: mods.isEmpty ? [Row(name: "", value: "none", tone: .mute)] : mods.enumerated().map { Row(name: "\($0.offset + 1)", value: $0.element) }))
            if let detail {
                let params = detail.parameterLines
                let of = detail.string("parametersOf") ?? ""
                if !params.isEmpty { sections.append(Section(title: "Parameters" + (of.isEmpty ? "" : " of \(of)"), rows: params.map { line in
                    let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
                    return Row(name: parts.first ?? "", value: parts.count > 1 ? parts[1] : "")
                })) } else if let note = detail.string("parametersNote") {
                    sections.append(Section(title: "Parameters", rows: [Row(name: "", value: note, tone: .mute)]))
                }
                if let sp = detail.object("semanticsProperties"), !sp.isEmpty {
                    sections.append(Section(title: "Semantics properties", rows: sp.keys.sorted().map { Row(name: $0, value: short(sp[$0])) }))
                }
                let calls = detail.callLines
                if !calls.isEmpty { sections.append(Section(title: "Calls, outermost first", rows: calls.map { Row(name: "", value: $0) })) }
            }
        } else if n.kind == .view {
            var view: [Row] = []
            view.append(Row(name: "Visibility", value: n.visibility, tone: n.visibility == "visible" ? .plain : .warning))
            view.append(Row(name: "Alpha", value: n.alpha.map(InspectorSnapshot.short) ?? "1"))
            if let t = n.translation { view.append(Row(name: "Translation", value: t.map(InspectorSnapshot.short).joined(separator: ", ") + " px")) }
            if let sc = n.scale { view.append(Row(name: "Scale", value: sc.map(InspectorSnapshot.short).joined(separator: " × "))) }
            if let r = n.rotation { view.append(Row(name: "Rotation", value: InspectorSnapshot.short(r) + "°")) }
            if let e = n.elevation { view.append(Row(name: "Elevation", value: InspectorSnapshot.short(e))) }
            if let detail {
                for k in ["background", "foreground"] {
                    if let o = detail.json[k] as? [String: Any] { view.append(Row(name: k.capitalized, value: short(o))) }
                }
                if let flags = detail.object("flags") {
                    let on = flags.keys.sorted().filter { flags[$0] as? Bool == true }
                    view.append(Row(name: "Flags", value: on.isEmpty ? "none" : on.joined(separator: ", ")))
                }
            }
            sections.append(Section(title: "View", rows: view))
            if let text = detail?.object("text") {
                var rows: [Row] = []
                if let sp = text["sizeSp"] { rows.append(Row(name: "Size", value: "\(UITree.text(sp)) sp (\(UITree.text(text["sizePx"])) px)")) }
                for k in ["color", "style", "weight", "gravity", "lines", "truncated", "letterSpacing", "allCaps"] { if let v = text[k] { rows.append(Row(name: k, value: UITree.text(v))) } }
                sections.append(Section(title: "Text attributes", rows: rows))
            }
            if let attrs = detail?.object("attributes"), !attrs.isEmpty {
                sections.append(Section(title: "XML attributes" + (detail?.string("style").map { " (style \($0))" } ?? ""), rows: attrs.keys.sorted().map { Row(name: $0, value: short(attrs[$0])) }))
            }
        }

        let path = s.ancestors(of: i).map { s.items[$0] }.map { $0.kind == .window ? $0.simpleClass : $0.simpleClass + ($0.idName.isEmpty ? "" : " #" + $0.idName) }
        sections.append(Section(title: "Path", rows: [Row(name: "Above", value: path.joined(separator: " › "))]))
        let kids = s.children[i].map { s.items[$0] }
        var under = [Row(name: "Children", value: "\(kids.count)")]
        for k in kids.prefix(8) { under.append(Row(name: "", value: k.simpleClass + (k.detail.isEmpty ? "" : " " + k.detail) + (k.label.isEmpty ? "" : " “\(k.label.prefix(40))”"))) }
        if kids.count > 8 { under.append(Row(name: "", value: "and \(kids.count - 8) more", tone: .mute)) }
        sections.append(Section(title: "Children", rows: under))
        let label = n.label
        command = !label.isEmpty && !n.password ? "gr tap-text \(ScreenNode.quote(label))" : "gr tap \(b.left + b.width / 2) \(b.top + b.height / 2)"
    }

    static func windowType(_ t: Int) -> String {
        switch t {
        case 1: return "an activity's window (1)"
        case 2: return "a dialog (2)"
        case 1000...1999: return "a popup or sub-window (\(t))"
        case 2005: return "a toast (2005)"
        default: return "\(t)"
        }
    }

    /// What is still known of a picked node that has gone from the screen: what it was and where.
    init(gone it: InspectorItem, density d: Double) {
        title = it.simpleClass
        subtitle = it.className
        func dp(_ v: Int) -> String { InspectorSnapshot.short((Double(v) / d * 10).rounded() / 10) }
        var rows = [Row(name: "Class", value: it.className)]
        if !it.idName.isEmpty { rows.append(Row(name: "Id", value: it.idName)) }
        if !it.label.isEmpty { rows.append(Row(name: "Said", value: it.label)) }
        sections = [Section(title: "Node", rows: rows),
                    Section(title: "Last seen", rows: [Row(name: "Bounds", value: "\(it.bounds.left), \(it.bounds.top) – \(it.bounds.right), \(it.bounds.bottom) px"),
                                                        Row(name: "Size", value: "\(dp(it.bounds.width)) × \(dp(it.bounds.height)) dp")])]
    }

    private func windowRows(_ it: InspectorItem, _ s: InspectorSnapshot) -> [Row] {
        guard s.layer == .views, it.window < s.views.windows.count else {
            return [Row(name: "Top node", value: it.className)]
        }
        let w = s.views.windows[it.window].info
        var rows = [Row(name: "Root", value: w.className)]
        if !w.activity.isEmpty { rows.append(Row(name: "Activity", value: w.activity + (w.activityState.isEmpty ? "" : " (\(w.activityState))"))) }
        rows.append(Row(name: "Focused", value: w.focused ? "yes" : "no"))
        rows.append(Row(name: "Visibility", value: w.visibility == .visible ? "visible" : w.visibility == .gone ? "gone" : "invisible"))
        return rows
    }

    static func flagWords(_ f: AccessNode.Flags) -> String {
        let words: [(AccessNode.Flags, String)] = [(.clickable, "clickable"), (.longClickable, "long-clickable"), (.editable, "editable"), (.password, "password"),
                                                   (.checkable, "checkable"), (.checked, "checked"), (.scrollable, "scrollable"), (.focusable, "focusable"),
                                                   (.disabled, "disabled"), (.visible, "seen"), (.truncated, "text cut off")]
        let on = words.filter { f.contains($0.0) }.map(\.1)
        return on.isEmpty ? "none" : on.joined(separator: ", ")
    }
}
