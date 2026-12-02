import Foundation

// What the engine's `ui` commands say of an app's UI (apksim 0.77.0 and later; its docs/ui-inspection.md is the
// contract): one tree of windows, views and, inside each Compose host, its layout nodes, with stable ids; the details
// of one node; the node at a point. JSON, read with JSONSerialization; keys the contract adds later are ignored.
// Foundation only, no state: safe to parse and read on any thread.

/// One node of `ui tree`: a window, a view or a Compose layout node. Only what differs from a plain, visible, enabled
/// node is set, as the engine writes it.
struct UINode: HierarchyNode {
    enum Kind: String { case window, view, compose }
    var depth = 0
    /// `w12`, `v12`, `c345`: the same for as long as the node lives.
    var id = ""
    var kind = Kind.view
    var bounds = HierarchyBounds(left: 0, top: 0, right: 0, bottom: 0)
    /// A window's or a view's class, written whole.
    var className = ""
    /// `package:id/name`.
    var resId = ""
    /// The layout resource a view was inflated from (`inspect_header`).
    var layout = ""
    var visibility = "visible"
    var alpha: Double?, rotation: Double?, elevation: Double?, z: Double?
    var translation: [Double]?, scale: [Double]?
    var clickable = false, longClickable = false, onClick = false, focusable = false, focused = false, enabled = true, selected = false
    var text = "", hint = "", desc = "", password = false
    /// A view an `AndroidView` holds: its parent is the Compose node it sits in.
    var interop = false
    /// Its id in `nodes tree ids`.
    var a11y = ""
    // A Compose layout node.
    var placed = true, attached = true
    var modifiers: [String] = []
    var semantics: [(String, String)] = []
    var hasSemantics = false
    /// With names on: the composable and its call site, `Text` and `Home.kt:120`, and its innermost call.
    var name = "", src = "", call = ""
    /// The Compose host (a view's id) a layout node is in.
    var host = ""
    // A window.
    var windowType = 0, title = "", activity = "", state = ""
    var accessible = false
    // A Compose host view: where its children came from.
    var composeSource = ""
    var composeNote = ""
    var stale = false

    var simpleClass: String { className.split(separator: ".").last.map(String.init) ?? className }
    var idName: String { resId.split(separator: "/").last.map(String.init) ?? "" }
    /// What it says: its text, or its semantics' text or description, or its own description.
    var label: String {
        if !text.isEmpty { return text }
        if let t = semantics.first(where: { $0.0 == "text" })?.1, !t.isEmpty { return t }
        if !desc.isEmpty { return desc }
        return semantics.first(where: { $0.0 == "desc" })?.1 ?? hint
    }
    func semantic(_ key: String) -> String? { semantics.first { $0.0 == key }?.1 }
    var isHost: Bool { !composeSource.isEmpty }
    var shown: Bool { visibility == "visible" && placed && attached && bounds.width > 0 && bounds.height > 0 && (alpha ?? 1) > 0 }
    var tappable: Bool { clickable || longClickable || semantic("clickable") == "true" || semantic("longClickable") == "true" || semantic("editable") == "true" }

    /// A modifier element's short name: `PaddingElement` is `padding`. Made for every layout node of every reading
    /// (a thousand a time), so without splitting strings.
    static func modifierWord(_ m: String) -> String {
        var w = m.lastIndex(of: ".").map { m[m.index(after: $0)...] } ?? Substring(m)
        for suffix in ["ModifierElement", "Element", "Modifier"] where w.hasSuffix(suffix) && w.count > suffix.count { w = w.dropLast(suffix.count); break }
        guard let first = w.first else { return "" }
        return first.lowercased() + w.dropFirst()
    }

    /// Compose's own bookkeeping among the modifiers: focus, semantics plumbing, interop.
    private static let noise: Set<String> = ["appendedSemantics", "focusGroupProperties", "focusTarget", "focusTargetProperties", "focusTargetInterop",
                                             "focusOwnerImpl", "nestedScroll", "onGloballyPositioned", "bringIntoView", "childSemanticsNode", "consumedInsets",
                                             "pointerInteropFilter", "minimumInteractive", "textStringSimple", "textAnnotatedString", "suspendPointerInput",
                                             "drawBehind", "selectableTextAnnotatedString"]

    /// The modifiers a person wrote, as short words: Compose's own bookkeeping (and the root's lambdas) left out.
    var keyModifiers: [String] {
        var out: [String] = []
        for m in modifiers where !m.contains("$") {
            let w = Self.modifierWord(m)
            if !Self.noise.contains(w), !out.contains(w) { out.append(w) }
        }
        return out
    }

    /// The first of them: what an unnamed layout node's row is called by.
    var firstKeyModifier: String? {
        for m in modifiers where !m.contains("$") {
            let w = Self.modifierWord(m)
            if !Self.noise.contains(w) { return w }
        }
        return nil
    }
}

/// A Compose host's table of composable calls and their counts.
struct UIHost {
    struct Call {
        var id = "", name = "", file = "", pkg = "", parent = ""
        var line = 0
        var inline = false, scope = false
        var src: String { file.isEmpty ? "" : "\(file):\(line)" }
        /// Written outside Compose and Kotlin's own libraries: the app's.
        var isApps: Bool { !(pkg.hasPrefix("androidx.") || pkg.hasPrefix("kotlin.") || pkg.hasPrefix("kotlinx.") || pkg.hasPrefix("com.google.accompanist.")) }
    }
    var source = "layout", note = ""
    var stale = false
    var callsRev = 0
    var calls: [String: Call] = [:]
    /// Compositions and skips by call id, since counting began or was reset.
    var counts: [String: (compositions: Int, skips: Int)] = [:]

    /// The call a node's count belongs to: from its innermost call outwards, the first that can recompose by itself.
    func countedCall(from call: String) -> Call? {
        var at = call
        for _ in 0..<64 {
            guard let c = calls[at] else { return nil }
            if c.scope { return c }
            at = c.parent
        }
        return nil
    }
}

/// `ui tree`: the whole UI at one revision.
struct UITree {
    var rev = 0, frame = 0
    /// `{"rev":N,"unchanged":true}`: nothing changed since the revision asked about.
    var unchanged = false
    var width = 0, height = 0
    var density = 2.0
    var activity = ""
    /// `on`, `off` or `unavailable`, and why when unavailable (or how to turn them on).
    var names = "off", namesNote = "", recompositions = "off", recompositionsNote = ""
    var namesPending = false
    /// Sentences naming what the tree could not give (a minified build's layout nodes).
    var unavailable: [String] = []
    var hierarchy = Hierarchy<UINode>([])
    var hosts: [String: UIHost] = [:]
    var count: Int { hierarchy.count }
    var nodes: [UINode] { hierarchy.nodes }
    subscript(i: Int) -> UINode { hierarchy[i] }

    /// Compositions and skips of the composable a layout node belongs to, with counting on.
    func counts(of n: UINode) -> (call: UIHost.Call, compositions: Int, skips: Int)? {
        guard recompositions == "on", n.kind == .compose, !n.call.isEmpty, let h = hosts[n.host], let c = h.countedCall(from: n.call) else { return nil }
        let k = h.counts[c.id]
        return (c, k?.compositions ?? 0, k?.skips ?? 0)
    }

    /// Every counted call, the most compositions first: where the app recomposes.
    var hotSpots: [(call: UIHost.Call, compositions: Int, skips: Int, host: String)] {
        var out: [(call: UIHost.Call, compositions: Int, skips: Int, host: String)] = []
        for (hid, h) in hosts {
            for (cid, k) in h.counts {
                let call = h.calls[cid] ?? UIHost.Call(id: cid)
                out.append((call, k.compositions, k.skips, hid))
            }
        }
        return out.sorted { $0.compositions != $1.compositions ? $0.compositions > $1.compositions : $0.call.id < $1.call.id }
    }

    /// An error answer, or none at all: no tree (`unknown command` from an engine without `ui`).
    static func isError(_ raw: String) -> Bool { !raw.hasPrefix("{") }

    /// The engine's `ui tree` answer. `previous` is the tree the request's `since` was: a host whose `calls` were left
    /// out (they had not changed since then) keeps that tree's table.
    static func parse(_ raw: String, previous: UITree? = nil) -> UITree? {
        guard !isError(raw), let data = raw.data(using: .utf8), let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var t = UITree()
        t.rev = j["rev"] as? Int ?? 0
        if j["unchanged"] as? Bool == true { t.unchanged = true; return t }
        t.frame = j["frame"] as? Int ?? 0
        if let d = j["display"] as? [String: Any] {
            t.width = d["width"] as? Int ?? 0
            t.height = d["height"] as? Int ?? 0
            t.density = (d["density"] as? NSNumber)?.doubleValue ?? 2
        }
        t.activity = j["activity"] as? String ?? ""
        if let c = j["compose"] as? [String: Any] {
            t.names = c["names"] as? String ?? "off"
            t.namesNote = c["namesNote"] as? String ?? ""
            t.namesPending = c["namesPending"] as? Bool ?? false
            t.recompositions = c["recompositions"] as? String ?? "off"
            t.recompositionsNote = c["recompositionsNote"] as? String ?? ""
        }
        t.unavailable = j["unavailable"] as? [String] ?? []
        var flat: [UINode] = []
        var hosts: [String: UIHost] = [:]
        func visit(_ o: [String: Any], depth: Int, host: String) {
            var n = UINode(depth: depth)
            n.id = o["id"] as? String ?? ""
            n.kind = UINode.Kind(rawValue: o["type"] as? String ?? "") ?? .view
            if let b = o["bounds"] as? [Int], b.count == 4 { n.bounds = HierarchyBounds(left: b[0], top: b[1], right: b[2], bottom: b[3]) }
            n.className = o["class"] as? String ?? ""
            n.resId = o["resId"] as? String ?? ""
            n.layout = o["layout"] as? String ?? ""
            n.visibility = o["visibility"] as? String ?? "visible"
            n.alpha = (o["alpha"] as? NSNumber)?.doubleValue
            n.rotation = (o["rotation"] as? NSNumber)?.doubleValue
            n.elevation = (o["elevation"] as? NSNumber)?.doubleValue
            n.z = (o["z"] as? NSNumber)?.doubleValue
            n.translation = (o["translation"] as? [NSNumber])?.map(\.doubleValue)
            n.scale = (o["scale"] as? [NSNumber])?.map(\.doubleValue)
            n.clickable = o["clickable"] as? Bool ?? false
            n.longClickable = o["longClickable"] as? Bool ?? false
            n.onClick = o["onClick"] as? Bool ?? false
            n.focusable = o["focusable"] as? Bool ?? false
            n.focused = o["focused"] as? Bool ?? false
            n.enabled = o["enabled"] as? Bool ?? true
            n.selected = o["selected"] as? Bool ?? false
            n.text = o["text"] as? String ?? ""
            n.hint = o["hint"] as? String ?? ""
            n.desc = o["desc"] as? String ?? ""
            n.password = o["password"] as? Bool ?? false
            n.interop = o["interop"] as? Bool ?? false
            n.a11y = o["a11y"] as? String ?? ""
            n.placed = o["placed"] as? Bool ?? true
            n.attached = o["attached"] as? Bool ?? true
            n.modifiers = o["modifiers"] as? [String] ?? []
            if let sem = o["semantics"] as? [String: Any] {
                n.hasSemantics = true
                n.semantics = sem.keys.sorted().map { k in (k, Self.text(sem[k])) }
            }
            n.name = o["name"] as? String ?? ""
            n.src = o["src"] as? String ?? ""
            n.call = o["call"] as? String ?? ""
            n.windowType = o["windowType"] as? Int ?? 0
            n.title = o["title"] as? String ?? ""
            n.activity = o["activity"] as? String ?? ""
            n.state = o["state"] as? String ?? ""
            n.accessible = o["accessible"] as? Bool ?? false
            var inHost = n.kind == .compose ? host : ""
            if let c = o["compose"] as? [String: Any] {
                var h = UIHost()
                h.source = c["source"] as? String ?? "layout"
                h.note = c["note"] as? String ?? ""
                h.stale = c["stale"] as? Bool ?? false
                h.callsRev = c["callsRev"] as? Int ?? 0
                if let calls = c["calls"] as? [String: Any] {
                    for (cid, v) in calls {
                        guard let d = v as? [String: Any] else { continue }   // "…": "50 more", in the docs' examples
                        h.calls[cid] = UIHost.Call(id: cid, name: d["name"] as? String ?? "", file: d["file"] as? String ?? "", pkg: d["pkg"] as? String ?? "",
                                                   parent: d["parent"] as? String ?? "", line: d["line"] as? Int ?? 0,
                                                   inline: d["inline"] as? Bool ?? false, scope: d["scope"] as? Bool ?? false)
                    }
                } else if let old = previous?.hosts[n.id] {
                    h.calls = old.calls   // left out: unchanged since the revision asked about
                }
                if let counts = c["counts"] as? [String: Any] {
                    for (cid, v) in counts {
                        if let a = v as? [Int], a.count == 2 { h.counts[cid] = (a[0], a[1]) }
                    }
                }
                n.composeSource = h.source
                n.composeNote = h.note
                n.stale = h.stale
                hosts[n.id] = h
                inHost = n.id
            }
            n.host = n.kind == .compose ? inHost : ""
            flat.append(n)
            for child in o["children"] as? [Any] ?? [] {
                if let co = child as? [String: Any] { visit(co, depth: depth + 1, host: n.kind == .view && n.interop ? "" : inHost) }
            }
        }
        for w in j["windows"] as? [Any] ?? [] { if let wo = w as? [String: Any] { visit(wo, depth: 0, host: "") } }
        t.hierarchy = Hierarchy(flat)
        t.hosts = hosts
        return t
    }

    /// A JSON value as text: `true`, `12`, `Count 2`.
    static func text(_ v: Any?) -> String {
        switch v {
        case let s as String: return s
        case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
        case nil, is NSNull: return "null"
        case let a as [Any]: return "[" + a.map { text($0) }.joined(separator: ", ") + "]"
        case let d as [String: Any]: return "{" + d.keys.sorted().map { "\($0): \(text(d[$0]))" }.joined(separator: ", ") + "}"
        default: return "\(v!)"
        }
    }
}

/// `ui node ID`: everything about one node, kept as the engine's JSON object (its keys are many, and grow) with the
/// readers the inspector and the agents use.
struct UINodeDetail {
    let json: [String: Any]
    var id: String { json["id"] as? String ?? "" }
    var kind: String { json["type"] as? String ?? "" }

    static func parse(_ raw: String) -> UINodeDetail? {
        guard !UITree.isError(raw), let data = raw.data(using: .utf8), let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], j["id"] != nil else { return nil }
        return UINodeDetail(json: j)
    }

    func string(_ k: String) -> String? { json[k].map { UITree.text($0) } }
    func object(_ k: String) -> [String: Any]? { json[k] as? [String: Any] }
    func list(_ k: String) -> [[String: Any]] { json[k] as? [[String: Any]] ?? [] }

    /// Each modifier as `padding(horizontal=12.0.dp, vertical=8.0.dp)`, outermost first.
    var modifierLines: [String] {
        list("modifiers").map { m in
            let name = m["inspectorName"] as? String ?? UINode.modifierWord(m["name"] as? String ?? "?")
            if let values = m["values"] as? [String: Any], !values.isEmpty {
                return name + "(" + values.keys.sorted().map { "\($0)=\(Self.short(UITree.text(values[$0])))" }.joined(separator: ", ") + ")"
            }
            if let v = m["value"] { return name + "(" + Self.short(UITree.text(v)) + ")" }
            return name
        }
    }

    /// The composable's arguments, `text=Count 2`.
    var parameterLines: [String] {
        list("parameters").map { p in "\(p["name"] as? String ?? "?")=\(Self.short(UITree.text(p["value"])))" }
    }

    /// The calls around the node, outermost first, with their counts: named ones only (a `key` or a lambda's group says
    /// nothing to a reader), from the first the app wrote (Compose's own setup above it is the same for every node).
    var callLines: [String] {
        let named = list("calls").filter { !($0["name"] as? String ?? "").isEmpty }
        let isApps: ([String: Any]) -> Bool = { c in
            let pkg = c["pkg"] as? String ?? ""
            return !pkg.isEmpty && !(pkg.hasPrefix("androidx.") || pkg.hasPrefix("kotlin.") || pkg.hasPrefix("kotlinx.") || pkg.hasPrefix("com.google.accompanist."))
        }
        let from = named.firstIndex(where: isApps) ?? 0
        return named[from...].map { c in
            var s = (c["name"] as? String ?? "group") + ((c["file"] as? String).map { " \($0):\(c["line"] as? Int ?? 0)" } ?? "")
            if let n = c["compositions"] as? Int { s += " (\(n) compositions, \(c["skips"] as? Int ?? 0) skips)" }
            return s
        }
    }

    /// A value cut where it runs long (a lambda's class, a style's twenty fields).
    static func short(_ s: String) -> String { s.count > 90 ? String(s.prefix(87)) + "…" : s }
}

/// `ui at X Y`: the node at a point and the ids above it.
struct UIHit {
    var id: String?
    var path: [String] = []
    static func parse(_ raw: String) -> UIHit? {
        guard !UITree.isError(raw), let data = raw.data(using: .utf8), let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return UIHit(id: j["id"] as? String, path: j["path"] as? [String] ?? [])
    }
}
