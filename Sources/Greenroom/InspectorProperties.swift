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

    /// `join`: the other layer's reading, when there is one.
    init(_ i: Int, of s: InspectorSnapshot, join: InspectorSnapshot?) {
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
