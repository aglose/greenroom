import Foundation

/// `Greenroom --tree-check`: the engine's accessibility tree, View hierarchy and window list (ViewHierarchy) from made-up
/// answers in the forms engine 0.76.0 gives, and the lines the `tree` and `inspect` tools make of them (AgentTreeTools):
/// the refs a node shares with `screen`, the flags, the paths. No window, no engine, no state.
enum TreeCheck {
    static func run() -> Never {
        var ok = true
        func expect(_ good: Bool, _ what: String, _ got: Any? = nil) {
            if !good { ok = false }
            print("[greenroom] tree: \(good ? "ok  " : "FAIL") \(what)" + (good || got == nil ? "" : " (got: \(got!))"))
        }
        let rs = "\u{1E}"
        /// One record of `nodes tree`, as the engine writes it.
        func rec(_ depth: Int, _ cls: String, id: String = "", flags: String = "v", _ b: String, text: String = "", desc: String = "", hint: String = "") -> String {
            "\(depth)\t\(cls)\t\(id)\t\(flags)\t\(b)\t\(text)\t\(desc)\t\(hint)\(rs)"
        }

        // MARK: the accessibility tree
        // A window with a list row, as Compose draws it (classes `android.view.View`), then a menu in a window on top.
        let row = [
            rec(0, "android.widget.FrameLayout", "0,0,822,1782"),
            rec(1, "android.view.View", flags: "sv", "0,176,822,1606"),
            rec(2, "android.view.View", flags: "cfv", "32,800,790,944"),
            rec(3, "android.widget.TextView", "168,828,264,876", text: "Item 1"),
            rec(3, "android.view.View", flags: "ckKfv", "590,824,670,920"),
            rec(4, "android.view.View", "614,848,662,896", desc: "Save Item 1"),
            rec(3, "android.widget.EditText", id: "com.example:id/search", flags: "clefvt", "32,552,790,664", hint: "Search places"),
            rec(3, "android.widget.EditText", flags: "cepv", "32,500,790,540"),
        ]
        let menu = [rec(0, "android.view.ViewGroup", id: "android:id/content", "454,160,814,480"), rec(1, "android.view.View", flags: "cdv", "454,176,814,272"),
                    rec(2, "android.widget.TextView", "550,204,790,244", text: "Clear saved places")]
        let one = AccessTree.parse((row.joined()) + "\n")
        expect(one.count == 8 && one.windows == 1, "a window's records are its nodes, the newline after the last ignored", "\(one.count) nodes, \(one.windows) windows")
        let h = one.hierarchy
        expect(h.parents == [nil, 0, 1, 2, 2, 4, 2, 2] && h.children[2] == [3, 4, 6, 7] && h.roots == [0], "parents and children follow the depths", h.parents)
        expect(h.subtree(of: 2) == 2..<8 && h.subtree(of: 4) == 4..<6 && h.subtree(of: 0) == 0..<8, "a subtree is a run of nodes", [h.subtree(of: 2), h.subtree(of: 4)])
        expect(h.ancestors(of: 5) == [0, 1, 2, 4] && h.ancestors(of: 0).isEmpty && h.up(2, from: 5) == 2 && h.up(9, from: 5) == 0, "the path above a node, and climbing")
        expect(one[4].flags == [.clickable, .checkable, .checked, .focusable, .visible] && one[4].flags.letters == "ckKfv",
               "flag letters are read and written back", one[4].flags.letters)
        expect(one[6].flags.contains(.truncated) && one[6].flags.contains(.editable) && one[6].idName == "search" && one[6].label == "Search places", "a field: editable, cut, its id's name, its hint as its label")
        expect(one[7].flags.contains(.password) && one[7].text.isEmpty, "a password field is blank")
        expect(one[5].label == "Save Item 1" && one[5].simpleClass == "View" && one[3].simpleClass == "TextView" && one[0].resourceId.isEmpty && one[0].idName.isEmpty, "label and class names")
        let two = AccessTree.parse((row + menu).joined())
        expect(two.windows == 2 && two.hierarchy.roots == [0, 8] && two.hierarchy.parents[9] == 8 && two.hierarchy.subtree(of: 0) == 0..<8, "the next window's root starts another tree", two.hierarchy.roots)
        expect(two[8].resourceId == "android:id/content" && two[8].idName == "content" && two[9].flags.contains(.disabled) && !two[8].flags.contains(.clickable), "an id with the android package; a disabled node")
        expect(AccessTree.parse("error: no window").count == 0 && AccessTree.parse("").count == 0, "an error or nothing is an empty tree")
        let odd = AccessTree.parse("0\tandroid.view.View\t\tvXz\t1,2,3,4\t\t\t\(rs)x\tnot a record\(rs)1\tandroid.view.View\t\tv\tbad bounds\t\t\t\(rs)1\tandroid.view.View\t\tv\t5,6,7,8\(rs)")
        expect(odd.count == 2 && odd[0].flags == .visible && odd[1].bounds == HierarchyBounds(left: 5, top: 6, right: 7, bottom: 8) && odd[1].text.isEmpty,
               "a letter it does not know is left out; a record it cannot read is skipped; a short one is read as far as it goes", odd.count)
        let jump = Hierarchy([AccessNode(depth: 0), AccessNode(depth: 2), AccessNode(depth: 1), AccessNode(depth: 2)])
        expect(jump.parents == [nil, 0, 0, 2], "a level that is skipped hangs off the nearest shallower node", jump.parents)

        // MARK: windows and views
        let head0 = "window 0: DecorView@0,0 822x1782 focused .MainActivity{resumed}"
        let views0 = ["  DecorView @0,0 822x1782", "    LinearLayout @0,0 822x1782", "      ViewStub #action_mode_bar_stub @0,0 0x0 gone",
                      "      FrameLayout #content @0,0 822x1782", "        ComposeView @0,0 822x1782", "          AndroidComposeView @0,0 822x1782 [compose]",
                      "            View @0,0 0x0", "    androidx.activity.EdgeToEdge$enableEdgeToEdge$1$2 @0,0 0x0 gone",
                      "    ImageButton #fab @630,1414 160x160 alpha=0.5 translate=0,-12.5 z=6 scale=1.2,1.2 rotation=15 click longclick focused",
                      "    FrameLayout @0,100 822x300 [AndroidView]", "  (10 views)"]
        let head1 = "window 1: PopupLayout@454,160 360x320 .MainActivity{paused}"
        let views1 = ["  PopupLayout #content @454,160 360x320", "    AndroidComposeView @454,160 360x320 [compose]", "  (2 views)"]
        let file = ([head0] + views0 + [head1] + views1).joined(separator: "\n") + "\n"
        let joined = ([head0] + views0 + [head1] + views1).joined(separator: "; ")
        let a = ViewTree.parse(file), b = ViewTree.parse(joined)
        expect(a.windows.count == 2 && a.viewCount == 12 && a.windows.map(\.declaredCount) == [10, 2], "two windows with their views and the counts the engine ended them with", a.windows.map { $0.views.count })
        expect(b.windows.count == 2 && b.viewCount == 12 && b.windows[0].views.nodes.map(\.className) == a.windows[0].views.nodes.map(\.className)
               && b.windows[1].views.parents == a.windows[1].views.parents, "a control reply (lines joined with \"; \") reads as a file does")
        expect(ViewTree.parse(joined + ";").viewCount == 12 && ViewTree.parse(joined + "; ").viewCount == 12, "a reply that ends with \"; \" reads the same")
        let w0 = a.windows[0]
        expect(w0.info.className == "DecorView" && w0.info.bounds == HierarchyBounds(left: 0, top: 0, right: 822, bottom: 1782) && w0.info.focused && w0.info.activity == ".MainActivity" && w0.info.activityState == "resumed",
               "a window's head", w0.info)
        expect(a.windows[1].index == 1 && a.windows[1].info.bounds.left == 454 && !a.windows[1].info.focused && a.windows[1].info.activityState == "paused", "the window on top")
        expect(w0.views.parents == [nil, 0, 1, 1, 3, 4, 5, 0, 0, 0] && w0.views.roots == [0] && w0.views[0].depth == 0 && w0.views[5].compose && w0.views[7].className == "androidx.activity.EdgeToEdge$enableEdgeToEdge$1$2",
               "views nest by two spaces a level, from the window's root at 0", w0.views.parents)
        let fab = w0.views[8]
        expect(fab.idName == "fab" && fab.bounds == HierarchyBounds(left: 630, top: 1414, right: 790, bottom: 1574) && fab.alpha == 0.5 && fab.translate?.y == -12.5 && fab.z == 6 && fab.scale?.x == 1.2 && fab.rotation == 15
               && fab.click && fab.longClick && fab.focused && fab.visibility == .visible && fab.transformed, "what differs from a plain view: alpha, translate, z, scale, rotation, click, longclick, focused")
        expect(w0.views[2].visibility == .gone && !w0.views[2].transformed && w0.views[9].androidView && !w0.views[0].compose, "gone, and a view hosted inside Compose")
        expect(w0.views.nodes.allSatisfy { $0.more.isEmpty } && ViewNode.parse("Foo @1,2 3x4 elevation=3 click", depth: 0)?.more == ["elevation=3"], "a word it does not know is kept")
        expect(ViewTree.parse("error: nothing").windows.isEmpty && ViewTree.parse("").windows.isEmpty && ViewTree.parse("garbage; more garbage").windows.isEmpty, "an error, nothing or garbage is no windows")
        let loose = ViewTree.parse("window 0: DecorView@0,0 10x10 .A{resumed}; stray; window x: no; window 1: nonsense; window 2: V@1,2 3x4 invisible; @1,2 3x4; bar @1,2 3x4")
        expect(loose.windows.map(\.index) == [0, 2] && loose.windows[1].info.visibility == .invisible && loose.windows[1].views.count == 0, "a line that is none of a head, a view or a count is skipped", loose.windows.map(\.index))
        let list = ViewTree.windows("DecorView@0,0 822x1782 focused .MainActivity{resumed}; PopupLayout@454,160 360x320 .MainActivity{resumed}; ")
        expect(list.count == 2 && list[1].className == "PopupLayout" && list[0].focused && list[1].bounds.width == 360 && ViewTree.windows("error: x").isEmpty && ViewTree.windows("").isEmpty, "the windows alone, with no `window N:` and a \"; \" at the end", list.count)

        // MARK: which view an accessibility node is
        let compose = AccessNode(depth: 5, className: "android.view.View", bounds: HierarchyBounds(left: 614, top: 848, right: 662, bottom: 896), desc: "Save Item 1")
        let composeHost = a.host(of: compose)
        expect(a.view(of: compose) == nil && composeHost == ViewTree.Place(window: 0, view: 5), "a Compose node has no view of its own; its host is the Compose view", composeHost as Any)
        let button = AccessNode(depth: 3, className: "android.widget.ImageButton", resourceId: "com.example:id/fab", bounds: fab.bounds)
        expect(a.view(of: button) == ViewTree.Place(window: 0, view: 8) && a.view(of: AccessNode(depth: 3, className: "android.widget.Other", bounds: fab.bounds)) == nil, "a node is the view with its bounds and its id (or class)")
        let menuNode = AccessNode(depth: 0, className: "android.view.ViewGroup", resourceId: "android:id/content", bounds: HierarchyBounds(left: 454, top: 160, right: 814, bottom: 480))
        expect(a.view(of: menuNode) == ViewTree.Place(window: 1, view: 0), "... in the window on top", a.view(of: menuNode) as Any)

        // MARK: the lines of the tools
        let screenTree = ScreenTree()
        screenTree.update(ScreenNode.parse("[168,828,264,876] text=\"Item 1\" ; [32,800,790,944] clickable ; [614,848,662,896] desc=\"Save Item 1\" ; [590,824,670,920] clickable ; [32,552,790,664] field clickable hint=\"Search places\""))
        let known = screenTree.nodes
        let refs = AgentTools.treeRefs(one, screen: known)
        let itemRef = known.first { $0.text == "Item 1" }?.ref ?? "?", saveRef = known.first { $0.desc == "Save Item 1" }?.ref ?? "?"
        expect(refs.own[3] == itemRef && refs.own[5] == saveRef && refs.own[0] == nil, "a node `screen` knows has its ref", refs.own)
        expect(AgentTools.accessIndex(of: known.first { $0.text == "Item 1" }!, in: one) == 3 && AgentTools.accessIndex(text: "save item", in: one) == 5 && AgentTools.accessIndex(text: "Item 1", in: one) == 3
               && AgentTools.accessIndex(text: "nothing like it", in: one) == nil, "a node by its ref's bounds and label, or by its text: a whole one first, then any case")
        expect(AgentTools.accessLine(one[3], ref: itemRef, box: nil, bounds: false) == "\(itemRef) TextView \"Item 1\"", "a text", AgentTools.accessLine(one[3], ref: itemRef, box: nil, bounds: false))
        expect(AgentTools.accessLine(one[6], ref: nil, box: nil, bounds: true) == "EditText #search hint=\"Search places\" click longclick field cut [32,552,790,664]", "a field with its id, hint, cut text and bounds", AgentTools.accessLine(one[6], ref: nil, box: nil, bounds: true))
        expect(AgentTools.accessLine(one[4], ref: nil, box: "e9", bounds: false) == "View click checked [tap box of e9]" && AgentTools.accessLine(one[7], ref: nil, box: nil, bounds: false) == "EditText click pw-field",
               "click, checked and the box a text's taps go to; a password field", AgentTools.accessLine(one[4], ref: nil, box: "e9", bounds: false))
        expect(AgentTools.flagWords(one[1].flags) == ["scroll"] && AgentTools.flagWords([]) == ["hidden"] && AgentTools.stateWords(one[2].flags) == ["click", "focusable", "visible"]
               && AgentTools.stateWords([.checkable, .disabled]).last == "not visible (scrolled away, covered or hidden)", "scroll, hidden; `inspect` adds focusable and visibility", AgentTools.stateWords(one[2].flags))
        let box = AccessTree.parse(rec(0, "android.view.View", flags: "ckfv", "32,688,131,784") + rec(1, "android.widget.TextView", "64,716,99,756", text: "All"))
        let tabs = ScreenTree()
        tabs.update(ScreenNode.parse("[32,688,131,784] clickable ; [64,716,99,756] text=\"All\""))
        let boxed = AgentTools.treeRefs(box, screen: tabs.nodes)
        expect(boxed.own[1] == tabs.nodes.first?.ref && boxed.boxes[0] == tabs.nodes.first?.ref && boxed.own[0] == nil, "an unlabelled box a text's taps go to is named by it", boxed)
        expect(AgentTools.windowLine(1, a.windows[1].info) == "window 1 PopupLayout 360x320 at 454,160 MainActivity{paused}" && AgentTools.windowLine(0, w0.info) == "window 0 DecorView 822x1782 at 0,0 focused MainActivity{resumed}",
               "a window's line", AgentTools.windowLine(1, a.windows[1].info))
        let viewForms = views0.dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
        expect(zip(viewForms, w0.views.nodes).allSatisfy { AgentTools.viewLine($0.1) == $0.0 }, "a view's line is the engine's own", zip(viewForms, w0.views.nodes).first { AgentTools.viewLine($0.1) != $0.0 }.map { AgentTools.viewLine($0.1) })

        print("tree check: " + (ok ? "PASS" : "FAIL"))
        exit(ok ? 0 : 1)
    }
}
