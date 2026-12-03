import AppKit

/// One of `check`'s `properties` (#195): what a node is beyond its text, read by Greenroom rather than taken on the
/// agent's word. "The subtle style" or "a check icon, not a calendar" could only be ticked with passed and note,
/// which the person sees as the agent's word; these are read from what `inspect` and `tree kind compose` read (the
/// engine's `ui node`), from the accessibility nodes inside the node, and from the screen's pixels in its bounds.
struct PropertyAssertion: Equatable {
    enum Node: Equatable { case ref(String), text(String), id(String) }
    enum Reading: Equatable {
        /// A composable's argument, of the composable `of` when named (`MyButton.style`).
        case param(String, of: String?)
        /// A modifier, as `inspect` writes it, or one of its values (`background.color`).
        case modifier(String, key: String?)
        case semantics(String)
        /// The content description of the node or of an icon or image inside it.
        case description
        /// The resource id, or a drawable or XML attribute, of the node or of what is inside it.
        case resource
        /// The colour most of the node's pixels have, within `tolerance` in each channel.
        case color(red: Int, green: Int, blue: Int, tolerance: Int)
        /// The share of the node's pixels that differ from the same node on another simulator, more than `percent`.
        case differs(percent: Double, base: String?)
    }
    enum Expect: Equatable { case equals(String), contains(String), excludes(String) }

    var node: Node
    var reading: Reading
    /// For the readings that are text; nil for color and differs.
    var expect: Expect?

    static let schema: [String: Any] = [
        "type": "array",
        "description": "what nodes are beyond their text, read by Greenroom (not your word): each names a node (ref, text, or id from "
            + "tree kind compose), one thing to read, and for a text reading equals, contains or excludes",
        "items": ["type": "object", "additionalProperties": false, "properties": [
            "ref": ["type": "string"], "text": ["type": "string", "description": "the node with this text"],
            "id": ["type": "string", "description": "a node's id from tree kind compose (c220, v17)"],
            "param": ["type": "string", "description": "a composable's argument as inspect shows them (style), on the node or the nodes above it; "
                      + "Composable.name (MyButton.style) for that composable's"],
            "modifier": ["type": "string", "description": "a modifier on the node (background), or one of its values (background.color)"],
            "semantics": ["type": "string", "description": "a semantics property of the node (ContentDescription, Role, TestTag, Selected)"],
            "description": ["type": "boolean", "description": "the content description of the node or of an icon or image inside it"],
            "resource": ["type": "boolean", "description": "the resource id, drawable or XML attribute of the node or of what is inside it (ic_check)"],
            "color": ["type": "string", "description": "#RRGGBB: the node's fill, the colour most of its pixels have"],
            "tolerance": ["type": "integer", "description": "with color: how far each channel may be from it, 0 to 255 (default 16)"],
            "differs_from_base": ["type": "number", "description": "pass when more than this percent of the node's pixels differ from the same node "
                                  + "on the base simulator (the same screen of the base build)"],
            "base": ["type": "string", "description": "with differs_from_base: the base simulator's id (default: the only other one running)"],
            "equals": ["type": "string", "description": "the value is this, whole (case kept)"],
            "contains": ["type": "string", "description": "the value has this in it, in any case"],
            "excludes": ["type": "string", "description": "the value does not have this in it, in any case"]]]]

    /// `check`'s `properties`, read and refused as a whole before anything is looked at.
    static func parse(_ raw: Any?) throws -> [PropertyAssertion] {
        guard let raw, !(raw is NSNull) else { return [] }
        guard let list = raw as? [[String: Any]] else { throw AgentTools.Failure(message: "properties is a list of objects such as {\"ref\": \"e12\", \"param\": \"style\", \"equals\": \"SUBTLE\"}") }
        guard list.count <= 20 else { throw AgentTools.Failure(message: "a check has at most 20 properties, not \(list.count)") }
        return try list.enumerated().map { i, p in
            do { return try one(p) } catch let f as AgentTools.Failure { throw AgentTools.Failure(message: "property \(i + 1): \(f.message)") }
        }
    }

    private static func one(_ p: [String: Any]) throws -> PropertyAssertion {
        typealias Failure = AgentTools.Failure
        let known: Set<String> = ["ref", "text", "id", "param", "modifier", "semantics", "description", "resource", "color", "tolerance",
                                  "differs_from_base", "base", "equals", "contains", "excludes"]
        if let k = p.keys.sorted().first(where: { !known.contains($0) }) { throw Failure(message: "no \(ScreenNode.quote(k)): it takes \(known.sorted().joined(separator: ", "))") }
        func string(_ k: String) throws -> String? {
            guard let v = p[k] else { return nil }
            guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { throw Failure(message: "\(k) is a text") }
            return s
        }
        let nodes = try [("ref", string("ref").map(Node.ref)), ("text", string("text").map(Node.text)), ("id", string("id").map(Node.id))].filter { $0.1 != nil }
        guard nodes.count == 1, let node = nodes[0].1 else { throw Failure(message: "name the node with one of ref, text or id") }
        var readings: [Reading] = []
        if let s = try string("param") {
            // At the last dot: a parameter's name has none, a composable's may be qualified (ui.MyButton.style).
            if let dot = s.lastIndex(of: "."), dot != s.startIndex, s.index(after: dot) != s.endIndex {
                readings.append(.param(String(s[s.index(after: dot)...]), of: String(s[..<dot])))
            } else {
                readings.append(.param(s, of: nil))
            }
        }
        if let s = try string("modifier") {
            let parts = s.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let name = parts.first, !name.isEmpty, parts.count == 1 || !parts[1].isEmpty else {
                throw Failure(message: "modifier is a modifier's name, or name.key (padding.start), not \(s)")
            }
            readings.append(.modifier(name, key: parts.count == 2 ? parts[1] : nil))
        }
        if let s = try string("semantics") { readings.append(.semantics(s)) }
        for k in ["description", "resource"] where p[k] != nil {
            guard p[k] as? Bool == true else { throw Failure(message: "\(k) is true") }
            readings.append(k == "description" ? .description : .resource)
        }
        if let s = try string("color") {
            guard let c = hex(s) else { throw Failure(message: "color is #RRGGBB (or #AARRGGBB), not \(s)") }
            var tolerance = 16
            if let t = p["tolerance"] {
                let isBool = (t as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
                guard !isBool, let n = t as? Int, (0...255).contains(n), (t as? NSNumber)?.doubleValue == Double(n) else { throw Failure(message: "tolerance is a whole number, 0 to 255") }
                tolerance = n
            }
            readings.append(.color(red: c.red, green: c.green, blue: c.blue, tolerance: tolerance))
        } else if p["tolerance"] != nil { throw Failure(message: "tolerance goes with color") }
        if let v = p["differs_from_base"] {
            let isBool = (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
            guard !isBool, let n = (v as? NSNumber)?.doubleValue, (0..<100).contains(n) else { throw Failure(message: "differs_from_base is a percent, 0 to under 100") }
            readings.append(.differs(percent: n, base: try string("base")))
        } else if p["base"] != nil { throw Failure(message: "base goes with differs_from_base") }
        guard readings.count == 1, let reading = readings.first else {
            throw Failure(message: "read one of param, modifier, semantics, description, resource, color or differs_from_base")
        }
        let expects = try [string("equals").map(Expect.equals), string("contains").map(Expect.contains), string("excludes").map(Expect.excludes)].compactMap { $0 }
        switch reading {
        case .color, .differs:
            guard expects.isEmpty else { throw Failure(message: "color and differs_from_base take no equals, contains or excludes") }
            return PropertyAssertion(node: node, reading: reading, expect: nil)
        default:
            guard expects.count == 1 else { throw Failure(message: "say what the value should be with one of equals, contains or excludes") }
            return PropertyAssertion(node: node, reading: reading, expect: expects[0])
        }
    }

    /// `#2E7D32`, `2e7d32`, or Android's `#ff2e7d32` (its alpha left out: a screen's pixels have none).
    static func hex(_ s: String) -> (red: Int, green: Int, blue: Int)? {
        var h = s.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6 || h.count == 8, h.allSatisfy(\.isHexDigit), let v = UInt32(h, radix: 16) else { return nil }
        return (Int((v >> 16) & 0xFF), Int((v >> 8) & 0xFF), Int(v & 0xFF))
    }

    static func hex(_ red: Int, _ green: Int, _ blue: Int) -> String { String(format: "#%02X%02X%02X", red, green, blue) }

    /// The node as the answer names it: `e12`, `"Save"`, `c220`.
    var name: String {
        switch node {
        case .ref(let r): return r
        case .text(let t): return ScreenNode.quote(t)
        case .id(let i): return i
        }
    }

    /// What is read, as the answer says it: `param style`, `modifier background.color`.
    var what: String {
        switch reading {
        case .param(let n, let of): return "param " + (of.map { "\($0)." } ?? "") + n
        case .modifier(let n, let key): return "modifier " + n + (key.map { "." + $0 } ?? "")
        case .semantics(let k): return "semantics " + k
        case .description: return "content description"
        case .resource: return "resource"
        case .color(let r, let g, let b, _): return "fill " + Self.hex(r, g, b)
        case .differs(let p, _): return "differs from the base by more than \(AgentTools.percent(p))%"
        }
    }

    /// Whether the values read meet `e`: equals and contains by one of them, excludes by none.
    static func judge(_ values: [String], _ e: Expect) -> Bool {
        switch e {
        case .equals(let x): return values.contains { $0.trimmingCharacters(in: .whitespaces) == x }
        case .contains(let x): return values.contains { $0.localizedCaseInsensitiveContains(x) }
        case .excludes(let x): return !values.contains { $0.localizedCaseInsensitiveContains(x) }
        }
    }

    static func describe(_ e: Expect) -> String {
        switch e {
        case .equals(let x): return "should be " + ScreenNode.quote(x)
        case .contains(let x): return "should contain " + ScreenNode.quote(x)
        case .excludes(let x): return "should not contain " + ScreenNode.quote(x)
        }
    }

    // MARK: From ui node

    /// The argument `name` (of the composable `of`) in the first of `chain` (the node, then the nodes above it) whose
    /// parameters have it: `ui node` gives the arguments of a node's innermost composable that can recompose by itself.
    static func parameter(_ name: String, of: String?, in chain: [UINodeDetail]) -> (value: String, of: String, id: String)? {
        for d in chain where d.kind == "compose" {
            let owner = d.string("parametersOf") ?? ""
            if let of, owner.caseInsensitiveCompare(of) != .orderedSame { continue }
            if let p = d.list("parameters").first(where: { ($0["name"] as? String) == name }) { return (UITree.text(p["value"]), owner, d.id) }
        }
        return nil
    }

    /// The modifiers called `name` (by their inspector name, or the word `inspect` gives a class: `background` is also
    /// `BackgroundElement`, which a modifier that does not describe itself to Compose's inspector is called), and of
    /// those, whole as `inspect` writes them or their value `key`. A modifier there without that value is `found`
    /// with no values: the engine was given none (a real `background` gave none on apksim 0.77.0).
    static func modifier(_ name: String, key: String?, in d: UINodeDetail) -> (found: Bool, values: [String]) {
        let wanted = UINode.modifierWord(name).lowercased()
        let matching = d.list("modifiers").filter { m in
            [(m["inspectorName"] as? String) ?? "", m["name"] as? String ?? ""].contains { !$0.isEmpty && UINode.modifierWord($0).lowercased() == wanted }
        }
        let values = matching.compactMap { m -> String? in
            let called = (m["inspectorName"] as? String) ?? UINode.modifierWord(m["name"] as? String ?? "")
            guard let key else {
                if let values = m["values"] as? [String: Any], !values.isEmpty {
                    return called + "(" + values.keys.sorted().map { "\($0)=\(UITree.text(values[$0]))" }.joined(separator: ", ") + ")"
                }
                return m["value"].map { called + "(" + UITree.text($0) + ")" } ?? called
            }
            return (m["values"] as? [String: Any])?.first { $0.key.lowercased() == key.lowercased() }.map { UITree.text($0.value) }
        }
        return (!matching.isEmpty, values)
    }

    /// The names of the values the modifiers called `name` have, for an answer that says which there are.
    static func modifierKeys(_ name: String, in d: UINodeDetail) -> [String] {
        let wanted = UINode.modifierWord(name).lowercased()
        return Array(Set(d.list("modifiers").filter { m in
            [(m["inspectorName"] as? String) ?? "", m["name"] as? String ?? ""].contains { !$0.isEmpty && UINode.modifierWord($0).lowercased() == wanted }
        }.flatMap { (($0["values"] as? [String: Any]) ?? [:]).keys })).sorted()
    }

    /// A semantics property's value. A list's (`Text`, `ContentDescription`) comes as `[Add]`: one item is given bare.
    static func semantics(_ key: String, in d: UINodeDetail) -> String? {
        guard let v = (d.object("semanticsProperties") ?? [:]).first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value else { return nil }
        if let list = v as? [Any], list.count == 1 { return UITree.text(list[0]) }
        let t = UITree.text(v)
        if t.hasPrefix("["), t.hasSuffix("]"), t.count >= 2, !t.dropFirst().dropLast().contains(", ") { return String(t.dropFirst().dropLast()) }
        return t
    }

    /// What a view's `ui node` says of resources: its id, its layout, its XML attributes' values and its drawables.
    static func resources(in d: UINodeDetail) -> [String] {
        var out = ["resId", "layout"].compactMap { d.string($0) }.filter { $0 != "null" }
        out += (d.object("attributes") ?? [:]).values.map { UITree.text($0) }
        out += (d.object("resolvedResources") ?? [:]).keys
        for k in ["background", "foreground", "drawable", "src"] where d.json[k] != nil && !(d.json[k] is NSNull) { out.append(UITree.text(d.json[k])) }
        return out
    }

    // MARK: From pixels

    /// The colour most of `rect`'s pixels have (in buckets of 8 levels a channel, averaged), and the share that do.
    /// At most about 40,000 pixels are looked at: a node the size of the screen costs no more than a button.
    static func fill(of image: CGImage, in rect: CGRect) -> (red: Int, green: Int, blue: Int, share: Double)? {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !r.isNull, r.width >= 1, r.height >= 1, let crop = image.cropping(to: r), let px = ScreenComparison.rgba(crop) else { return nil }
        let w = crop.width, h = crop.height
        let step = max(1, Int((Double(w * h) / 40_000).squareRoot().rounded(.up)))
        var counts: [Int: (n: Int, r: Int, g: Int, b: Int)] = [:]
        var total = 0
        for y in stride(from: 0, to: h, by: step) {
            for x in stride(from: 0, to: w, by: step) {
                let i = (y * w + x) * 4
                let key = Int(px[i] >> 3) << 10 | Int(px[i + 1] >> 3) << 5 | Int(px[i + 2] >> 3)
                let c = counts[key] ?? (0, 0, 0, 0)
                counts[key] = (c.n + 1, c.r + Int(px[i]), c.g + Int(px[i + 1]), c.b + Int(px[i + 2]))
                total += 1
            }
        }
        guard total > 0, let top = counts.values.max(by: { $0.n < $1.n }) else { return nil }
        return (top.r / top.n, top.g / top.n, top.b / top.n, Double(top.n) / Double(total))
    }

    /// The percent of pixels that differ between the node's box on one screen and on another (the other's drawn at
    /// this one's size when the boxes differ).
    static func differing(_ a: CGImage, _ aRect: CGRect, _ b: CGImage, _ bRect: CGRect) -> Double? {
        func crop(_ i: CGImage, _ r: CGRect) -> CGImage? {
            let c = r.integral.intersection(CGRect(x: 0, y: 0, width: i.width, height: i.height))
            return c.isNull || c.width < 1 || c.height < 1 ? nil : i.cropping(to: c)
        }
        guard let ca = crop(a, aRect), var cb = crop(b, bRect) else { return nil }
        if cb.width != ca.width || cb.height != ca.height {
            guard let ctx = CGContext(data: nil, width: ca.width, height: ca.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(cb, in: CGRect(x: 0, y: 0, width: ca.width, height: ca.height))
            guard let scaled = ctx.makeImage() else { return nil }
            cb = scaled
        }
        guard let p = ScreenComparison.pixels(a: ca, b: cb), p.total > 0 else { return nil }
        return Double(p.differing) / Double(p.total) * 100
    }
}

extension AgentTools {
    static func percent(_ p: Double) -> String { p == p.rounded() ? String(Int(p)) : String(format: "%.1f", p) }

    /// Reads each of `list` on `s`'s screen, settled: what was read for each that held, and what is wrong with each
    /// that did not. A node that is not there, or a value that is not what was asked, is a failure of the check; an
    /// engine that cannot read it at all is refused (nothing was seen either way).
    func checkProperties(_ list: [PropertyAssertion], on s: Simulator) throws -> (read: [String], failed: [String]) {
        let fresh = nodes(s)
        var treeIds: String?
        var tree: UITree?
        var details: [String: UINodeDetail] = [:]
        var screenshot: CGImage?
        func detail(_ id: String) throws -> UINodeDetail {
            if let d = details[id] { return d }
            guard let d = UINodeDetail.parse(try ui(s, "ui node \(id)")) else { throw Failure(message: "ui node \(id): the answer could not be read") }
            details[id] = d
            return d
        }
        func uiTree() throws -> UITree {
            if let tree { return tree }
            guard let t = UITree.parse(try ui(s, "ui tree")) else { throw Failure(message: "ui tree: the engine's answer could not be read") }
            tree = t
            return t
        }
        func uid(_ n: ScreenNode) -> String? {
            if treeIds == nil { treeIds = s.sendSync("nodes tree ids") }
            return Self.uiId(for: n, inTreeIds: treeIds ?? "")
        }
        func image() throws -> CGImage {
            if let screenshot { return screenshot }
            guard let i = s.capture() else { throw Failure(message: "the screen could not be captured") }
            screenshot = i
            return i
        }
        func inside(_ b: HierarchyBounds) -> [ScreenNode] {
            fresh.filter { $0.left >= b.left && $0.top >= b.top && $0.right <= b.right && $0.bottom <= b.bottom && $0.right > $0.left && $0.bottom > $0.top }
        }

        var read: [String] = [], failed: [String] = []
        for a in list {
            // The node: by reference, by text, or by its id in the ui tree.
            var screen: ScreenNode?, id: String?, bounds = HierarchyBounds(left: 0, top: 0, right: 0, bottom: 0)
            switch a.node {
            case .ref(let r):
                guard let n = try? resolve(s, ref: r) else { failed.append("\(r) is not on screen"); continue }
                screen = n
            case .text(let t):
                guard let n = try? find(s, text: t) else { failed.append("no node with text \(ScreenNode.quote(t)) on screen"); continue }
                screen = n
            case .id(let i):
                guard let n = try uiTree().nodes.first(where: { $0.id == i }) else { failed.append("\(i) is not in the tree now"); continue }
                id = i
                bounds = n.bounds
            }
            if let n = screen { bounds = HierarchyBounds(left: n.left, top: n.top, right: n.right, bottom: n.bottom); id = uid(n) }
            func needsUI() throws -> String {
                guard let id else {
                    _ = try ui(s, "ui tree")   // says why when the engine has no ui commands
                    throw Failure(message: "\(a.name): its node in the ui tree was not found, so its \(a.what) cannot be read (inspect it, or name it by id from tree kind compose)")
                }
                return id
            }

            switch a.reading {
            case .param(let name, let of):
                let start = try needsUI()
                // The node, then the Compose nodes above it, one at a time until one has the argument: a view or a
                // window above has no parameters, and a node above that cannot be read is passed over.
                var ds = [try detail(start)]
                var p = PropertyAssertion.parameter(name, of: of, in: ds)
                if p == nil, let t = try? uiTree(), let i = t.nodes.firstIndex(where: { $0.id == start }) {
                    for j in t.hierarchy.ancestors(of: i).reversed().prefix(8) where t[j].kind == .compose {
                        guard let d = try? detail(t[j].id) else { continue }
                        ds.append(d)
                        if let found = PropertyAssertion.parameter(name, of: of, in: [d]) { p = found; break }
                    }
                }
                guard let p else {
                    if case .excludes = a.expect! { read.append("\(a.name) has no parameter \(of.map { "\($0)." } ?? "")\(name)"); continue }
                    var some = ""
                    if let had = ds.first(where: { !$0.list("parameters").isEmpty }) {
                        let owner: String = had.string("parametersOf") ?? "its composable"
                        some = " (\(owner) has " + had.parameterLines.prefix(6).joined(separator: ", ") + ")"
                    } else if let note = ds.first?.string("parametersNote") {
                        some = " (" + note + ")"
                    }
                    failed.append("\(a.name): no parameter \(of.map { "\($0)." } ?? "")\(name) on it or the nodes above it\(some)")
                    continue
                }
                let shown = "\(a.name) \(p.of.isEmpty ? "" : p.of + ".")\(name)=\(UINodeDetail.short(p.value))" + (p.id == start ? "" : " (on \(p.id))")
                if PropertyAssertion.judge([p.value], a.expect!) { read.append(shown) } else { failed.append(shown + ", " + PropertyAssertion.describe(a.expect!)) }
            case .modifier(let name, let key):
                let d = try detail(try needsUI())
                guard d.kind == "compose" else { failed.append("\(a.name) is a view: modifiers are Compose's"); continue }
                let (found, values) = PropertyAssertion.modifier(name, key: key, in: d)
                guard !values.isEmpty else {
                    if case .excludes = a.expect! { read.append("\(a.name) has no modifier \(name)" + (found ? " with \(key ?? "")" : "")); continue }
                    let mods = d.list("modifiers").map { ($0["inspectorName"] as? String) ?? UINode.modifierWord($0["name"] as? String ?? "?") }
                    let keys = PropertyAssertion.modifierKeys(name, in: d)
                    if found, let key, !keys.isEmpty {
                        failed.append("\(a.name)'s \(name) modifier has no \(key): it has " + keys.joined(separator: ", "))
                    } else if found, let key {
                        failed.append("\(a.name)'s \(name) modifier says nothing of \(key): Compose's inspector was given no values for it (color reads the fill from its pixels)")
                    } else {
                        failed.append("\(a.name) has no modifier \(name)" + (mods.isEmpty ? "" : " (it has " + mods.joined(separator: " ") + ")"))
                    }
                    continue
                }
                let shown = "\(a.name) " + values.map(UINodeDetail.short).joined(separator: ", ")
                if PropertyAssertion.judge(values, a.expect!) { read.append(shown) } else { failed.append(shown + ", " + PropertyAssertion.describe(a.expect!)) }
            case .semantics(let key):
                let d = try detail(try needsUI())
                guard let v = PropertyAssertion.semantics(key, in: d) else {
                    let keys = (d.object("semanticsProperties") ?? [:]).keys.sorted()
                    if case .excludes = a.expect! { read.append("\(a.name) has no \(key)"); continue }
                    failed.append("\(a.name) has no semantics \(key)" + (keys.isEmpty ? "" : " (it has " + keys.prefix(10).joined(separator: ", ") + ")"))
                    continue
                }
                let shown = "\(a.name) \(key)=\(UINodeDetail.short(v))"
                if PropertyAssertion.judge([v], a.expect!) { read.append(shown) } else { failed.append(shown + ", " + PropertyAssertion.describe(a.expect!)) }
            case .description:
                var values = ([screen].compactMap { $0 } + inside(bounds)).map(\.desc)
                if let id, let d = try? detail(id), let v = PropertyAssertion.semantics("ContentDescription", in: d) { values.append(v.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))) }
                values = Array(Set(values.filter { !$0.isEmpty })).sorted()
                let shown = "\(a.name) content description " + (values.isEmpty ? "none" : values.prefix(6).map(ScreenNode.quote).joined(separator: ", "))
                if PropertyAssertion.judge(values, a.expect!) { read.append(shown) } else { failed.append(shown + ", " + PropertyAssertion.describe(a.expect!)) }
            case .resource:
                let within = [screen].compactMap { $0 } + inside(bounds)
                var values = within.map(\.resourceId)
                // What the views' `ui node` adds (drawables, XML attributes): the node's and at most 12 inside it.
                let ids = ([id] + within.map(uid)).compactMap { $0 }
                for i in Array(NSOrderedSet(array: ids)).compactMap({ $0 as? String }).prefix(13) {
                    if let d = try? detail(i), d.kind == "view" { values += PropertyAssertion.resources(in: d) }
                }
                values = Array(Set(values.filter { !$0.isEmpty && $0 != "null" })).sorted()
                let shown = "\(a.name) resources " + (values.isEmpty ? "none" : values.prefix(6).map { UINodeDetail.short($0) }.joined(separator: ", ") + (values.count > 6 ? " …" : ""))
                if PropertyAssertion.judge(values, a.expect!) { read.append(shown) } else { failed.append(shown + ", " + PropertyAssertion.describe(a.expect!)) }
            case .color(let r, let g, let b, let tolerance):
                let rect = CGRect(x: bounds.left, y: bounds.top, width: bounds.width, height: bounds.height)
                guard let f = PropertyAssertion.fill(of: try image(), in: rect) else { failed.append("\(a.name) has no pixels on screen"); continue }
                let shown = "\(a.name) fill \(PropertyAssertion.hex(f.red, f.green, f.blue)) (\(Int((f.share * 100).rounded()))% of it)"
                if abs(f.red - r) <= tolerance, abs(f.green - g) <= tolerance, abs(f.blue - b) <= tolerance { read.append(shown) }
                else { failed.append(shown + ", should be \(PropertyAssertion.hex(r, g, b))" + (tolerance == 16 ? "" : " within \(tolerance)")) }
            case .differs(let percent, let baseId):
                let others = running().filter { $0 !== s }
                let base: Simulator
                if let baseId {
                    guard let b = others.first(where: { self.id($0) == baseId }) else { throw Failure(message: "no other running simulator \(baseId): call simulators") }
                    base = b
                } else {
                    guard others.count == 1 else {
                        throw Failure(message: others.isEmpty ? "differs_from_base needs the base build running beside this one: launch it (changes, or launch with its apk)"
                                                              : "several other simulators run (\(others.map { self.id($0) }.joined(separator: ", "))): say which is the base with base")
                    }
                    base = others[0]
                }
                _ = base.sendSync("settle 2500 150", timeout: 10)
                // The same node there: by its text, else in the same place.
                let theirs = nodes(base)
                let label = screen?.label ?? ""
                // By its whole text, else in the same place, else the one node whose text has it (two would be a guess).
                let loose = label.isEmpty ? [] : theirs.filter { $0.label.localizedCaseInsensitiveContains(label) }
                let match = (label.isEmpty ? nil : theirs.first { $0.label == label })
                    ?? theirs.first { $0.left == bounds.left && $0.top == bounds.top && $0.right == bounds.right && $0.bottom == bounds.bottom }
                    ?? (loose.count == 1 ? loose[0] : nil)
                guard let m = match else { failed.append("\(a.name) is not on the base's screen (\(self.id(base)))"); continue }
                guard let other = base.capture() else { throw Failure(message: "the base's screen could not be captured") }
                guard let p = PropertyAssertion.differing(try image(), CGRect(x: bounds.left, y: bounds.top, width: bounds.width, height: bounds.height),
                                                          other, CGRect(x: m.left, y: m.top, width: m.right - m.left, height: m.bottom - m.top)) else {
                    failed.append("\(a.name) has no pixels on screen"); continue
                }
                let shown = "\(a.name) differs from the base (\(self.id(base))) in \(Self.percent((p * 10).rounded() / 10))% of its pixels"
                if p > percent { read.append(shown) } else { failed.append(shown + ", should be more than \(Self.percent(percent))%") }
            }
        }
        return (read, failed)
    }
}
