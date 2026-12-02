import Foundation

/// `Greenroom --inspector-check`: the inspector's model (InspectorModel, InspectorProperties) from made-up answers in
/// the engine's forms: keys that stay with a node as a list scrolls and windows come and go, the difference between
/// two readings that turns the outline's rows into the new ones exactly, filters with the way to their matches,
/// picking at a point, and the properties joined from the other tree. No window, no engine, no state.
enum InspectorCheck {
    static func run() -> Never {
        var ok = true
        func expect(_ good: Bool, _ what: String, _ got: Any? = nil) {
            if !good { ok = false }
            print("[greenroom] inspector: \(good ? "ok  " : "FAIL") \(what)" + (good || got == nil ? "" : " (got: \(got!))"))
        }
        let rs = "\u{1E}"
        func rec(_ depth: Int, _ cls: String, id: String = "", flags: String = "v", _ b: String, text: String = "", desc: String = "") -> String {
            "\(depth)\t\(cls)\t\(id)\t\(flags)\t\(b)\t\(text)\t\(desc)\t\(rs)"
        }
        /// A View-based screen: a bar with a button and an unlabelled dot, a list showing rows `first...last`, and a
        /// popup menu on top when asked.
        func screen(_ first: Int, _ last: Int, menu: Bool = false) -> String {
            var r = [rec(0, "android.widget.FrameLayout", "0,0,822,1782"),
                     rec(1, "android.widget.LinearLayout", id: "app:id/root", "0,0,822,1782"),
                     rec(2, "android.widget.Button", id: "app:id/menu", flags: "cfv", "0,139,176,235", text: "Menu"),
                     rec(2, "android.view.View", id: "app:id/dot", flags: "cfv", "0,428,40,468"),
                     rec(2, "android.widget.ScrollView", id: "app:id/list", flags: "sfv", "0,468,822,1734"),
                     rec(3, "android.widget.LinearLayout", "0,468,822,1734")]
            for i in first...last {
                let top = 468 + (i - first) * 96
                r.append(rec(4, "android.widget.LinearLayout", "0,\(top),822,\(top + 96)"))
                r.append(rec(5, "android.widget.TextView", "0,\(top),646,\(top + 81)", text: "Row \(i)"))
                r.append(rec(5, "android.widget.Button", flags: "cfv", "646,\(top),822,\(top + 96)", text: "Open \(i)"))
            }
            if menu {
                r += [rec(0, "android.widget.FrameLayout", "0,235,392,523"), rec(1, "android.widget.ListView", flags: "sv", "0,235,392,523"),
                      rec(2, "android.widget.TextView", flags: "cfv", "0,235,392,331", text: "Share"), rec(2, "android.widget.TextView", flags: "cfv", "0,331,392,427", text: "Rename")]
            }
            return r.joined() + "\n"
        }
        func snap(_ raw: String) -> InspectorSnapshot { InspectorSnapshot.make(.accessibility, raw: raw, density: 2) }
        func key(_ s: InspectorSnapshot, _ label: String) -> Int? { s.items.first { $0.label == label }?.key }
        /// The outline after a difference is applied as Inspector applies it: each parent's rows taken out at their
        /// old places, the new ones put in at theirs, a new row's own children as they are now.
        func outline(after d: InspectorDelta, from old: InspectorDisplay, to new: InspectorDisplay) -> [Int: [Int]] {
            var kids = old.children
            for e in d.edits {
                var list = kids[e.parent] ?? []
                for i in e.removed.reversed() { list.remove(at: i) }
                for i in e.inserted { list.insert(new.children[e.parent]![i], at: i) }
                kids[e.parent] = list
            }
            for k in d.added { kids[k] = new.children[k] }
            for k in d.removed { kids[k] = nil }
            return kids.filter { !$0.value.isEmpty || $0.key == 0 }
        }
        func lands(_ a: InspectorSnapshot, _ fa: InspectorFilter, _ b: InspectorSnapshot, _ fb: InspectorFilter) -> (Bool, InspectorDelta) {
            let da = InspectorDisplay(a, fa), db = InspectorDisplay(b, fb)
            let d = InspectorDelta(from: (a, da), to: (b, db))
            return (outline(after: d, from: da, to: db) == db.children.filter { !$0.value.isEmpty || $0.key == 0 }, d)
        }

        // MARK: a reading made into rows
        let a = snap(screen(1, 12))
        expect(a.roots.count == 1 && a.items[0].kind == .window && a.items[0].simpleClass == "Window 1" && a.items[1].depth == 1, "a window's row heads its nodes", a.items.prefix(2).map(\.simpleClass))
        expect(Set(a.items.map(\.key)).count == a.items.count && a.items.count == 1 + 6 + 36, "every row has a key of its own", a.items.count)
        let dot = a.items.first { $0.idName == "dot" }!
        expect(dot.problems == [.noLabel, .small] && a.problemCount == 1, "a tappable node 20 dp wide that says nothing is a problem, both", (dot.problems.rawValue, a.problemCount))
        expect(a.items.first { $0.label == "Menu" }!.problems.isEmpty && a.items.first { $0.label == "Open 1" }!.problems.isEmpty, "an 88 by 48 dp button is not small")

        // MARK: keys as the list scrolls
        let b = snap(screen(3, 14))
        expect((3...12).allSatisfy { key(a, "Row \($0)") == key(b, "Row \($0)") && key(a, "Open \($0)") == key(b, "Open \($0)") },
               "a row that is still there keeps its key though the rows before it went")
        expect(key(a, "Menu") == key(b, "Menu") && a.items.first { $0.idName == "dot" }?.key == b.items.first { $0.idName == "dot" }?.key, "and so does what did not move")
        let (scrolled, ds) = lands(a, InspectorFilter(), b, InspectorFilter())
        expect(scrolled, "the difference turns the old rows into the new ones", ds.edits.map { ($0.parent, Array($0.removed), Array($0.inserted)) })
        expect(ds.edits.count == 1 && ds.edits[0].removed == IndexSet([0, 1]) && ds.edits[0].inserted == IndexSet([10, 11]) && ds.changed.isEmpty && ds.added.count == 6 && ds.removed.count == 6,
               "scrolling by two rows is two out at the top, two in at the bottom, and no row drawn again", (ds.edits.first?.removed.count, ds.changed.count, ds.added.count))
        let (same, dsame) = lands(a, InspectorFilter(), snap(screen(1, 12)), InspectorFilter())
        expect(same && dsame.isEmpty, "the same screen again changes nothing", dsame.edits.count)

        // MARK: windows
        let m = snap(screen(1, 12, menu: true))
        expect(m.roots.count == 2 && m.items[m.roots[1]].simpleClass == "Window 2", "a menu is a second window", m.roots.count)
        let (opened, dm) = lands(a, InspectorFilter(), m, InspectorFilter())
        expect(opened && dm.edits.count == 1 && dm.edits[0].parent == 0 && dm.edits[0].inserted == IndexSet([1]) && dm.added.count == 5, "a window that opens is put in whole, its row and its four nodes", dm.added.count)
        let (closed, _) = lands(m, InspectorFilter(), a, InspectorFilter())
        expect(closed, "and taken out whole when it closes")
        expect(m.deepest(atX: 100, y: 300).map { m.items[$0].label } == "Share" && a.deepest(atX: 100, y: 500).map { a.items[$0].label } == "Row 1"
               && a.deepest(atX: 700, y: 500).map { a.items[$0].label } == "Open 1", "a point picks the deepest node, in the window on top",
               [m.deepest(atX: 100, y: 300).map { m.items[$0].label }, a.deepest(atX: 100, y: 500).map { a.items[$0].label }])

        // MARK: filters
        let rowFive = InspectorFilter(query: "row 5", kind: .all)
        let five = InspectorDisplay(a, rowFive)
        let fiveKey = key(a, "Row 5")!
        let path = a.ancestors(of: a.index[fiveKey]!).map { a.items[$0].key }
        expect(five.matched == [fiveKey] && five.shown == Set(path + [fiveKey]) && path.allSatisfy { five.isPath($0) } && !five.isPath(fiveKey),
               "a search shows its match with the way down to it, marked as the way", five.shown.count)
        let problems = InspectorDisplay(a, InspectorFilter(query: "", kind: .problems))
        expect(problems.matchCount == 1 && problems.matched!.contains(dot.key), "the a11y filter shows the problems", problems.matchCount)
        let (narrowed, dn) = lands(a, InspectorFilter(), a, rowFive)
        let (widened, _) = lands(a, rowFive, a, InspectorFilter())
        let (follows, df) = lands(a, rowFive, b, rowFive)
        expect(narrowed && widened && follows, "a filter put on, taken off, and kept while the list scrolls lands on the right rows", [narrowed, widened, follows])
        expect(dn.changed.count == path.count && df.isEmpty, "the rows left as the way are drawn again as such; a filtered list that scrolled is unchanged", (dn.changed.count, df.edits.count))
        let byId = InspectorDisplay(a, InspectorFilter(query: "dot", kind: .all)), byClass = InspectorDisplay(a, InspectorFilter(query: "scrollview", kind: .all))
        expect(byId.matchCount == 1 && byClass.matchCount == 1, "a search finds an id and a class too", (byId.matchCount, byClass.matchCount))

        // A count that goes up changes a text, and with it the key of its row: the picked row goes on to the new one.
        let counted = { (n: Int) in snap(rec(0, "android.widget.FrameLayout", "0,0,822,1782") + rec(1, "android.widget.TextView", "0,0,400,80", text: "Title")
                                          + rec(1, "android.widget.TextView", "0,80,400,160", text: "Clicks: \(n)") + "\n") }
        let c0 = counted(0), c1 = counted(1)
        expect(c1.successor(of: key(c0, "Clicks: 0")!, in: c0) == key(c1, "Clicks: 1") && c1.successor(of: key(c0, "Title")!, in: c0) == nil,
               "a picked text whose words changed stays picked")

        // MARK: views, and the two trees joined
        let viewtree = "window 0: DecorView@0,0 822x1782 .MainActivity{resumed}; " +
            "  DecorView @0,0 822x1782; " +
            "    LinearLayout #root @0,0 822x1782; " +
            "      Button #menu @0,139 176x96 click; " +
            "      View #dot @0,428 40x40 click; " +
            "      TextView #turned @24,361 798x96 alpha=0.5 translate=24,0 rotation=4; " +
            "      FrameLayout #gone @0,0 822x100 gone; " +
            "        TextView #under @0,0 822x100; " +
            "      ComposeView @0,500 822x1000; " +
            "        AndroidComposeView @0,500 822x1000 [compose]; " +
            "  (9 views); " +
            "window 1: PopupDecorView@0,235 392x288 .MainActivity{resumed}; " +
            "  PopupDecorView @0,235 392x288; " +
            "    MenuDropDownListView @0,235 392x288 focused; " +
            "  (2 views); "
        let v = InspectorSnapshot.make(.views, raw: viewtree, density: 2)
        expect(v.roots.count == 2 && v.items[v.roots[1]].simpleClass == "Window 2" && v.items[v.roots[1]].label.hasPrefix("PopupDecorView"), "the Views layer has every window", v.roots.map { v.items[$0].label })
        let handled = InspectorSnapshot.make(.views, raw: "window 0: DecorView@0,0 822x1782; " + "  DecorView @0,0 822x1782; " + "    AndroidComposeView @0,0 822x1782 [compose]; " + "      AndroidViewsHandler @0,0 822x1782; " + "  (3 views); ", density: 2)
        expect(handled.deepest(atX: 400, y: 900).map { handled.items[$0].simpleClass } == "AndroidComposeView", "a click on a Compose screen's Views is on its host, not the empty holder over it")
        let under = v.items.first { $0.idName == "under" }!, turned = v.items.first { $0.idName == "turned" }!
        expect(!under.onScreen && under.states.isEmpty && turned.states.contains("alpha 0.5") && turned.states.contains("moved") && v.items.first { $0.states.contains("compose") } != nil,
               "a view under a gone one is not seen; alpha and transforms are said", (under.onScreen, turned.states))
        let v2 = InspectorSnapshot.make(.views, raw: viewtree.replacingOccurrences(of: "alpha=0.5", with: "alpha=0.25"), density: 2)
        let (_, dv) = lands(v, InspectorFilter(), v2, InspectorFilter())
        expect(dv.changed == [turned.key] && dv.edits.isEmpty, "a view whose alpha changed is the one row drawn again", dv.changed.count)
        let compose = AccessTree.parse(rec(0, "android.widget.FrameLayout", "0,0,822,1782") + rec(1, "android.view.View", flags: "cfv", "40,600,400,700", text: "Lisbon")
                                       + rec(1, "android.widget.TextView", id: "app:id/turned", "24,361,822,457", text: "Half-seen, turned"))
        let c = InspectorSnapshot.make(access: compose, density: 2)
        let lisbon = c.index[key(c, "Lisbon")!]!, half = c.index[key(c, "Half-seen, turned")!]!
        let pl = InspectorProperties(lisbon, of: c, join: v)
        let viewRow = pl.sections.first { $0.title == "View" }?.rows.first?.value ?? ""
        expect(viewRow.hasPrefix("drawn by its Compose host, AndroidComposeView"), "a Compose node's View is its host", viewRow)
        let ph = InspectorProperties(half, of: c, join: v)
        let viewRows = ph.sections.first { $0.title == "View" }?.rows ?? []
        expect(viewRows.contains { $0.name == "Alpha" && $0.value == "0.5" } && viewRows.contains { $0.name == "Rotation" && $0.value == "4°" } && viewRows.first?.value == "TextView #turned",
               "a View's node shows its view's alpha and transforms", viewRows.map { "\($0.name)=\($0.value)" })
        expect(ph.command == "gr tap-text \"Half-seen, turned\"" && pl.sections.contains { $0.title == "Layout" && $0.rows.contains { $0.value.contains("180 × 50 dp") } },
               "its gr command, and sizes in px and dp", (ph.command, pl.sections.first { $0.title == "Layout" }?.rows.map(\.value)))
        let dotView = v.index[v.items.first { $0.idName == "dot" }!.key]!
        let pv = InspectorProperties(dotView, of: v, join: snap(screen(1, 12)))
        expect(pv.verdict?.text == "Small, no label" && pv.sections.contains { $0.title.hasPrefix("Says") } && pv.command == "gr tap 20 448",
               "a view's properties take its accessibility node's problems", (pv.verdict?.text, pv.command))
        expect(c.counterpart(of: turned).map { c.items[$0].label } == "Half-seen, turned" && v.counterpart(of: c.items[lisbon]).map { v.items[$0].simpleClass } == "AndroidComposeView",
               "picking stays on the same thing across a switch of layer")

        // MARK: the Compose layer (ui tree)
        InspectorComposeCheck.run(expect)

        // MARK: what a reading costs here
        // A reading is parsed, made into rows and compared on the inspector's queue, as often as four times a second:
        // it must cost Greenroom little beside the app's walk of its tree. 469 nodes and 470 views, a list scrolled.
        func viewsAnswer(_ first: Int) -> String {
            var lines = ["window 0: DecorView@0,0 822x1782 .MainActivity{resumed}", "  DecorView @0,0 822x1782", "    LinearLayout #root @0,0 822x1782",
                         "      ScrollView #list @0,468 822x1266", "        LinearLayout @0,468 822x14400"]
            for i in 0..<150 {
                let top = 468 + i * 96 - (first - 1) * 96
                lines += ["          LinearLayout @0,\(top) 822x96", "            TextView @0,\(top + 7) 646x81", "            Button @646,\(top) 176x96 click"]
            }
            return (lines + ["  (455 views)"]).joined(separator: "; ") + "; "
        }
        func time(_ runs: Int, _ work: () -> Void) -> Double {
            let t0 = Date()
            for _ in 0..<runs { autoreleasepool { work() } }
            return Date().timeIntervalSince(t0) / Double(runs) * 1000
        }
        let rawA = screen(1, 150), rawB = screen(3, 152), rawV1 = viewsAnswer(1), rawV2 = viewsAnswer(3)
        let accessMs = time(20) {
            let s1 = InspectorSnapshot.make(.accessibility, raw: rawA, density: 2), s2 = InspectorSnapshot.make(.accessibility, raw: rawB, density: 2)
            _ = InspectorDelta(from: (s1, InspectorDisplay(s1, InspectorFilter())), to: (s2, InspectorDisplay(s2, InspectorFilter())))
        } / 2
        let viewsMs = time(20) {
            let s1 = InspectorSnapshot.make(.views, raw: rawV1, density: 2), s2 = InspectorSnapshot.make(.views, raw: rawV2, density: 2)
            _ = InspectorDelta(from: (s1, InspectorDisplay(s1, InspectorFilter())), to: (s2, InspectorDisplay(s2, InspectorFilter())))
        } / 2
        print(String(format: "[greenroom] inspector: a reading of 469 nodes is %.1f ms here, of 455 views %.1f ms", accessMs, viewsMs))

        print("inspector check: " + (ok ? "PASS" : "FAIL"))
        exit(ok ? 0 : 1)
    }
}
