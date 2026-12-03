import Foundation

/// The Compose side of the `tree` and `inspect` tools, and the `recompositions` tool: what the engine's `ui` commands
/// say (UIHierarchy.swift; apksim 0.77.0 and later), as compact lines. On demand only, as the rest of `tree`.
extension AgentTools {
    static let recompositionsTool: Tool = (
        "recompositions", "Where a Compose app recomposes. action counts (default): the composables that composed most since counting began "
            + "or was reset, the most first, each with its call site, its compositions and skips, and the tree ids of its nodes (tree kind "
            + "compose with id shows them). on: count from now (also names every composable and its call site); off; reset: zero the "
            + "counts; names_on, names_off: composables' names and call sites alone; recreate: compose the screen again, so that what was "
            + "composed before names or counts were on has them (the activity is recreated, as on a rotation). A minified app has no names "
            + "or counts: the answer says why.",
        schema(["action": ["type": "string", "enum": ["counts", "on", "off", "reset", "names_on", "names_off", "recreate"]],
                "limit": ["type": "integer", "description": "counts: at most this many composables (default 20)"]]))

    /// A `ui` command's answer, or why there is none: an engine before 0.77.0 does not know the command.
    func ui(_ s: Simulator, _ command: String) throws -> String {
        let answer = s.sendSync(command)
        if answer.hasPrefix("{") { return answer }
        if answer.lowercased().contains("unknown command") {
            throw Failure(message: "this simulator's engine (apksim \(Engine.shared.version)) has no ui commands: the Compose tree needs apksim 0.77.0 or later")
        }
        throw Failure(message: "\(command): \(answer)")
    }

    /// `ui tree`, asked again while the engine is still reading composables' names: it reads them in slices of 1.5 ms,
    /// one at each `ui tree` asked (not in the time between two, and not at a cheaper `ui rev`), so a count belongs to
    /// a named call. At most 10 s, on the agent's thread, and only while names are being read.
    ///
    /// The asks follow each other with only a breath between. On this Mac the test app's inspect screen (1,031 named
    /// nodes, one recomposing every frame) took 8 or 9 asks, 0.09 s, with apksim 0.78.0 and 0.79.0 alike; 70 `ui rev`
    /// between them named nothing more. CI's runner, with a slower slice and a slower ask, needs many more: 20 asks
    /// 0.1 s apart failed there, a 2 s limit passed once and failed the next run.
    func uiTree(_ s: Simulator, all: Bool = false) throws -> UITree {
        let command = all ? "ui tree all" : "ui tree"
        guard var t = UITree.parse(try ui(s, command)) else { throw Failure(message: "ui tree: the engine's answer could not be read") }
        let deadline = Date().addingTimeInterval(10)
        while t.namesPending, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
            if let next = UITree.parse(try ui(s, command), previous: t), !next.unchanged { t = next }
        }
        return t
    }

    // MARK: tree kind compose

    /// `tree` with kind compose: windows, views and Compose layout nodes as one tree.
    func composeTree(_ s: Simulator, _ args: [String: Any]) throws -> String {
        let t = try uiTree(s, all: args["all"] as? Bool == true)
        let id = (args["id"] as? String)?.trimmingCharacters(in: .whitespaces) ?? "", text = (args["text"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let depth = args["depth"] as? Int, up = max(args["up"] as? Int ?? 0, 0), bounds = args["bounds"] as? Bool == true
        var head = "\(self.id(s)) ui tree rev \(t.rev) | \(t.activity.split(separator: ".").last.map(String.init) ?? "") | \(t.count) nodes | names \(t.names)"
            + (t.namesPending ? " (still reading)" : "") + ", recompositions \(t.recompositions)"
        var notes = t.unavailable.map { "unavailable: " + $0 }
        if t.names == "off" { notes.append("names off: recompositions action names_on (or on), then recreate, names each layout node by its composable") }
        else if t.names == "unavailable", !t.namesNote.isEmpty { notes.append("names unavailable: " + t.namesNote) }
        if t.recompositions == "unavailable", !t.recompositionsNote.isEmpty { notes.append("recompositions unavailable: " + t.recompositionsNote) }
        for (hid, h) in t.hosts.sorted(by: { $0.key < $1.key }) where h.source != "layout" {
            notes.append("\(hid): its Compose nodes are what Compose publishes to accessibility" + (h.note.isEmpty ? "" : " (\(h.note))"))
        }
        guard !t.nodes.isEmpty else { return ([head + " | no windows yet"] + notes).joined(separator: "\n") }
        var start: Int?
        if !id.isEmpty {
            guard let i = t.nodes.firstIndex(where: { $0.id == id }) else { throw Failure(message: "\(id) is not in the tree now: call tree kind compose") }
            start = i
            head += " | subtree of \(id)"
        } else if !text.isEmpty {
            func hit(_ ok: (UINode) -> Bool) -> Int? { t.nodes.indices.first { ok(t[$0]) && t[$0].shown } ?? t.nodes.indices.first { ok(t[$0]) } }
            let words: (UINode) -> [String] = { n in [n.label, n.name, n.src, n.semantic("testTag") ?? "", n.idName, n.simpleClass] }
            guard let i = hit({ words($0).contains(text) }) ?? hit({ words($0).contains { $0.localizedCaseInsensitiveContains(text) } }) else {
                return ([head + " | nothing with \(ScreenNode.quote(text)) in its text, name, call site, test tag, id or class"] + notes).joined(separator: "\n")
            }
            start = i
            head += " | subtree of \(t[i].id), the node with \(ScreenNode.quote(text))"
        }
        var lines: [String] = []
        var total = 0
        let starts: [Int]
        if let s0 = start { starts = [t.hierarchy.up(up, from: s0)] } else { starts = t.hierarchy.roots.reversed() }   // the window on top first
        for s0 in starts {
            let base = t[s0].depth
            for i in t.hierarchy.subtree(of: s0) {
                let rel = t[i].depth - base
                if let depth, rel > depth { continue }
                total += 1
                if lines.count >= Self.treeLineLimit { continue }
                var line = String(repeating: "  ", count: rel) + Self.uiLine(t[i], tree: t, bounds: bounds)
                if let depth, rel == depth {
                    let below = t.hierarchy.subtree(of: i).count - 1
                    if below > 0 { line += " (+\(below) below)" }
                }
                lines.append(line)
            }
        }
        var out = [head] + notes
        if let s0 = starts.first, start != nil {
            let path = t.hierarchy.ancestors(of: s0).map { t[$0].id + " " + Self.uiName(t[$0]) }
            if !path.isEmpty { out.append("in: " + path.joined(separator: " > ")) }
        }
        out += lines
        if total > lines.count { out.append("... \(total - lines.count) more nodes: narrow with id or text (up climbs to a container) or depth") }
        return out.joined(separator: "\n")
    }

    /// What a node is called in a line: its composable, else its class, else `Layout`.
    static func uiName(_ n: UINode) -> String {
        switch n.kind {
        case .window: return "window" + (n.activity.isEmpty ? "" : " " + n.activity + (n.state.isEmpty ? "" : "{\(n.state)}"))
        case .view: return n.simpleClass
        case .compose: return n.name.isEmpty ? "Layout" : n.name
        }
    }

    /// `c220 BasicText InspectActivity.kt:79 "Count 2" tag=inspect_count click {testTag clickable background padding} ×2/0`.
    static func uiLine(_ n: UINode, tree t: UITree, bounds: Bool) -> String {
        var parts = [n.id, uiName(n)]
        switch n.kind {
        case .window:
            parts.append("\(n.bounds.width)x\(n.bounds.height)")
            if n.focused { parts.append("focused") }
            if n.visibility != "visible" { parts.append(n.visibility) }
            if n.windowType == 2 { parts.append("dialog") } else if (1000...1999).contains(n.windowType) { parts.append("popup") }
        case .view:
            if !n.idName.isEmpty { parts.append("#" + n.idName) }
            if !n.password, !n.label.isEmpty { parts.append(clip(n.label)) }
            if !n.layout.isEmpty { parts.append("layout=" + n.layout) }
            if n.visibility != "visible" { parts.append(n.visibility) }
            if let a = n.alpha { parts.append("alpha=" + InspectorSnapshot.short(a)) }
            if n.clickable { parts.append("click") }
            if n.isHost { parts.append(n.composeSource == "layout" ? "[compose host]" : "[compose host: \(n.composeSource)]") }
            if n.interop { parts.append("[in compose]") }
        case .compose:
            if !n.src.isEmpty { parts.append(n.src) }
            if n.semantic("password") != "true", !n.label.isEmpty { parts.append(clip(n.label)) }
            if let tag = n.semantic("testTag") { parts.append("tag=" + tag) }
            if let role = n.semantic("role") { parts.append("role=" + role) }
            if n.semantic("clickable") == "true" { parts.append("click") }
            if n.semantic("editable") == "true" { parts.append("field") }
            if n.semantic("scrollable") == "true" { parts.append("scroll") }
            if !n.placed { parts.append("not-placed") }
            if !n.attached { parts.append("detached") }
            let mods = n.keyModifiers
            if !mods.isEmpty { parts.append("{" + mods.prefix(6).joined(separator: " ") + (mods.count > 6 ? " …" : "") + "}") }
            if let c = t.counts(of: n) { parts.append("×\(c.compositions)/\(c.skips)") }
        }
        if bounds { parts.append(n.bounds.text) }
        return parts.joined(separator: " ")
    }

    private static func clip(_ s: String) -> String { ScreenNode.quote(s.count > 80 ? String(s.prefix(77)) + "…" : s) }

    // MARK: inspect

    /// The `ui node` of a `screen` node: its id is read from `nodes tree ids`, which gives each accessibility node the id
    /// of the same node in `ui tree`. Nothing with an engine without `ui`.
    func uiId(for n: ScreenNode, in s: Simulator) -> String? { Self.uiId(for: n, inTreeIds: s.sendSync("nodes tree ids")) }

    /// The same from an answer of `nodes tree ids` already had (a check reads several nodes from one).
    static func uiId(for n: ScreenNode, inTreeIds raw: String) -> String? {
        guard !raw.hasPrefix("error"), !raw.hasPrefix("unknown") else { return nil }
        let b = "\(n.left),\(n.top),\(n.right),\(n.bottom)"
        for record in raw.split(separator: "\u{1E}") {
            let f = record.trimmingCharacters(in: .newlines).split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 9, f[4] == b else { continue }
            let label = !f[5].isEmpty ? f[5] : (!f[6].isEmpty ? f[6] : f[7])
            if String(label) == n.label, !f[8].contains(":"), !f[8].isEmpty { return String(f[8]) }
        }
        return nil
    }

    /// What `ui node` says of a node, as lines: its composable and call site, modifiers with their values, the
    /// composable's parameters, semantics, the calls around it with their counts; for a view its layout XML, layout
    /// params, padding, text attributes, drawables and XML attributes.
    func uiLines(_ s: Simulator, id: String) throws -> [String] {
        guard let d = UINodeDetail.parse(try ui(s, "ui node \(id)")) else { throw Failure(message: "ui node \(id): the answer could not be read") }
        var lines: [String] = []
        if d.kind == "compose" {
            lines.append("ui: \(id) Compose layout node" + (d.string("name").map { " \($0)" } ?? "") + (d.string("src").map { " at \($0)" } ?? "") + (d.string("host").map { ", in host \($0)" } ?? ""))
            if let m = d.json["size"] as? [Int], m.count == 2 { lines.append("size: \(m[0])x\(m[1]) px" + (d.json["placed"] as? Bool == false ? ", not placed" : "")) }
            let mods = d.modifierLines
            if !mods.isEmpty { lines.append("modifiers: " + mods.joined(separator: " ")) }
            let params = d.parameterLines
            if !params.isEmpty { lines.append("parameters" + (d.string("parametersOf").map { " of \($0)" } ?? "") + ": " + params.joined(separator: ", ")) }
            else if let note = d.string("parametersNote") { lines.append("parameters: " + note) }
            if let sp = d.object("semanticsProperties"), !sp.isEmpty { lines.append("semantics: " + sp.keys.sorted().map { "\($0)=\(UINodeDetail.short(UITree.text(sp[$0])))" }.joined(separator: ", ")) }
            let calls = d.callLines
            if !calls.isEmpty { lines.append("calls: " + calls.joined(separator: " > ")) }
        } else if d.kind == "view" {
            lines.append("ui: \(id) view " + (d.string("class") ?? "") + (d.string("layout").map { ", layout XML \($0)" } ?? ", made in code"))
            if let lp = d.object("layoutParams") {
                var w = ["\(UITree.text(lp["width"])) x \(UITree.text(lp["height"]))"]
                if let m = lp["margins"] as? [Int], m != [0, 0, 0, 0] { w.append("margins " + m.map(String.init).joined(separator: ",")) }
                lines.append("layout params: " + w.joined(separator: ", "))
            }
            if let p = d.json["padding"] as? [Int], p != [0, 0, 0, 0] { lines.append("padding: " + p.map(String.init).joined(separator: ",") + " px") }
            if let text = d.object("text") { lines.append("text: " + ["sizeSp", "color", "style", "weight", "gravity", "lines", "truncated"].compactMap { k in text[k].map { "\(k)=\(UITree.text($0))" } }.joined(separator: ", ")) }
            for k in ["background", "foreground"] { if let o = d.object(k) { lines.append("\(k): " + UINodeDetail.short(UITree.text(o))) } }
            if let a = d.object("attributes"), !a.isEmpty { lines.append("xml attributes: " + a.keys.sorted().map { "\($0)=\(UINodeDetail.short(UITree.text(a[$0])))" }.joined(separator: ", ")) }
        } else {
            lines.append("ui: \(id) \(d.kind)")
        }
        return lines
    }

    // MARK: recompositions

    func recompositions(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        let action = args["action"] as? String ?? "counts"
        let simple: [String: String] = ["on": "ui recompositions on", "off": "ui recompositions off", "reset": "ui recompositions reset",
                                        "names_on": "ui names on", "names_off": "ui names off"]
        if let command = simple[action] {
            let answer = try ui(s, command)
            let j = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any] ?? [:]
            var out = "\(id(s)) " + j.keys.sorted().filter { $0 != "note" }.map { "\($0) \(UITree.text(j[$0]))" }.joined(separator: ", ")
            if let note = j["note"] as? String { out += "\n" + note }
            if action == "on" || action == "names_on" { out += "\nA screen composed before this: action recreate composes it again." }
            return out
        }
        if action == "recreate" {
            _ = try command(s, "recreate")
            return "\(id(s)) composing the screen again (the activity was recreated): names and counts reach all of it"
        }
        guard action == "counts" else { throw Failure(message: "action is counts, on, off, reset, names_on, names_off or recreate") }
        let t = try uiTree(s)
        guard t.recompositions == "on" else {
            return "\(id(s)) recompositions \(t.recompositions)" + (t.recompositionsNote.isEmpty ? "" : ": " + t.recompositionsNote)
                + (t.recompositions == "off" ? ": action on counts from now" : "")
        }
        // The nodes of each counted call, so the agent can look at them with tree kind compose and id.
        var nodesOf: [String: [String]] = [:]
        for n in t.nodes where n.kind == .compose {
            if let c = t.counts(of: n) { nodesOf[n.host + "/" + c.call.id, default: []].append(n.id) }
        }
        let spots = t.hotSpots.filter { $0.compositions > 0 || $0.skips > 0 }
        guard !spots.isEmpty else { return "\(id(s)) recompositions on | nothing has recomposed since counting began or was reset" }
        let limit = max(args["limit"] as? Int ?? 20, 1)
        var out = ["\(id(s)) recompositions on | \(spots.count) composables have run since counting began or was reset, the most first"
                   + (t.namesPending ? " (names still being read)" : "")]
        for spot in spots.prefix(limit) {
            let c = spot.call
            let name = c.name.isEmpty ? "group \(c.id)" : c.name
            let ids = nodesOf[spot.host + "/" + c.id] ?? []
            out.append("\(name)" + (c.src.isEmpty ? "" : " \(c.src)") + ": \(spot.compositions) compositions, \(spot.skips) skips"
                       + (ids.isEmpty ? "" : " (nodes " + ids.prefix(6).joined(separator: " ") + (ids.count > 6 ? " +\(ids.count - 6)" : "") + ")"))
        }
        if spots.count > limit { out.append("... \(spots.count - limit) more: limit shows more") }
        return out.joined(separator: "\n")
    }
}
