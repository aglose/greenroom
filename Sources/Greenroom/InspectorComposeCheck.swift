import AppKit

/// The Compose layer's part of `--inspector-check`: `ui tree`, `ui node` and `ui at` answers made up in the form
/// apksim's docs/ui-inspection.md gives (its own example, cut down), read into the inspector's rows and the agents' lines.
enum InspectorComposeCheck {
    /// A tree: a window, its views, a Compose host with three layout nodes, one an AndroidView holding a view from a
    /// layout XML. `count` is the counter's compositions; `calls`: whether the host's table of calls is in the answer.
    static func tree(rev: Int, count: Int, calls: Bool, minified: Bool = false, extraRow: Bool = false) -> String {
        let table = calls ? #""calls":{"g20":{"name":"ReusableComposeNode","file":"Layout.kt","line":128,"pkg":"androidx.compose.ui.layout","inline":true,"parent":"g21"},"g21":{"name":"Layout","file":"BasicText.kt","line":164,"pkg":"androidx.compose.foundation.text","inline":true,"parent":"g22"},"g22":{"name":"BasicText","file":"InspectActivity.kt","line":79,"pkg":"dev.apksim.composeapp","scope":true,"parent":"g23"},"g23":{"name":"Counter","file":"InspectActivity.kt","line":68,"pkg":"dev.apksim.composeapp","scope":true,"parent":"g1"},"g1":{"name":"Column","file":"InspectActivity.kt","line":65,"pkg":"dev.apksim.composeapp","inline":true},"…":"50 more"},"# : ""
        let host = minified
            ? #""compose":{"source":"accessibility","note":"Compose's classes are minified (R8): the nodes Compose publishes to accessibility"}"#
            : #""compose":{"source":"layout","callsRev":13,"# + table + #""counts":{"g22":[\#(count),1],"g23":[2,0]}}"#
        let extra = extraRow ? #",{"id":"c230","type":"compose","bounds":[0,244,822,300],"name":"Spacer","src":"InspectActivity.kt:90","call":"g1"}"# : ""
        return #"{"rev":\#(rev),"frame":8,"display":{"width":822,"height":1782,"density":2},"activity":"dev.apksim.composeapp.InspectActivity","nodes":12,"#
            + #""compose":{"names":"\#(minified ? "unavailable" : "on")",\#(minified ? #""namesNote":"R8 stripped the source information","# : "")"recompositions":"\#(minified ? "unavailable" : "on")"},"#
            + (minified ? #""unavailable":["Compose layout nodes: the app is minified (R8); its hosts show what Compose publishes to accessibility"],"# : "")
            + #""windows":[{"id":"w2","type":"window","class":"com.android.internal.policy.DecorView","bounds":[0,0,822,1782],"windowType":1,"activity":".InspectActivity","state":"resumed","accessible":true,"children":["#
            + #"{"id":"v2","type":"view","class":"com.android.internal.policy.DecorView","bounds":[0,0,822,1782],"children":["#
            + #"{"id":"v7","type":"view","class":"androidx.compose.ui.platform.AndroidComposeView","bounds":[0,0,822,300],"focusable":true,"a11y":"v7","# + host + #","children":["#
            + #"{"id":"c216","type":"compose","bounds":[0,0,822,300],"modifiers":["AndroidComposeView$root$1$1"],"semantics":{},"a11y":"v7","children":["#
            + #"{"id":"c217","type":"compose","bounds":[0,0,822,300],"name":"Column","src":"InspectActivity.kt:65","call":"g1","modifiers":["SystemInsetsPaddingModifierElement","BackgroundElement"],"children":["#
            + #"{"id":"c218","type":"compose","bounds":[0,48,822,164],"name":"AndroidView","src":"InspectActivity.kt:66","call":"g1","modifiers":["FillElement","FocusGroupPropertiesElement"],"children":["#
            + #"{"id":"v8","type":"view","class":"androidx.compose.ui.viewinterop.ViewFactoryHolder","bounds":[0,48,822,164],"interop":true,"children":["#
            + #"{"id":"v10","type":"view","class":"android.widget.TextView","resId":"dev.apksim.composeapp:id/inspect_title","bounds":[16,56,201,94],"text":"Inspect header","layout":"inspect_header"}]}]},"#
            + #"{"id":"c220","type":"compose","bounds":[0,164,144,229],"name":"BasicText","src":"InspectActivity.kt:79","call":"g20","modifiers":["TestTagElement","ClickableElement","BackgroundElement","PaddingElement","TextStringSimpleElement"],"semantics":{"testTag":"inspect_count","text":"Count \#(count)","clickable":true,"merges":true},"a11y":"c220"}"#
            + extra + #"]}]}]}]}]}]}"#
    }

    static let node = #"{"rev":13,"id":"c220","type":"compose","bounds":[0,164,144,229],"size":[144,65],"placed":true,"attached":true,"host":"v7","measurePolicy":"androidx.compose.foundation.text.EmptyMeasurePolicy","modifiers":[{"name":"TestTagElement","inspectorName":"testTag","values":{"tag":"inspect_count"}},{"name":"BackgroundElement","inspectorName":"background","value":"Color(0.18, 0.49, 0.19, 1.0)","values":{"color":"Color(0.18, 0.49, 0.19, 1.0)","shape":"RectangleShape"}},{"name":"PaddingElement","inspectorName":"padding","values":{"horizontal":"12.0.dp","vertical":"8.0.dp"}},{"name":"TextStringSimpleElement","inspectorName":"TextStringSimpleElement"}],"semanticsProperties":{"TestTag":"inspect_count","Text":"[Count 2]","OnClick":"action"},"calls":[{"id":"g23","name":"Counter","file":"InspectActivity.kt","line":68,"compositions":2,"skips":0},{"id":"g22","name":"BasicText","file":"InspectActivity.kt","line":79,"compositions":2,"skips":1}],"name":"BasicText","src":"InspectActivity.kt:79","parametersOf":"BasicText","parameters":[{"name":"text","value":"Count 2"},{"name":"maxLines","value":"2147483647"}]}"#

    static let viewNode = ##"{"rev":13,"id":"v10","type":"view","class":"android.widget.TextView","classes":["android.view.View"],"resId":"dev.apksim.composeapp:id/inspect_title","layout":"dev.apksim.composeapp:layout/inspect_header","bounds":[16,56,201,94],"frame":[16,8,201,46],"padding":[0,0,0,0],"layoutParams":{"class":"android.widget.LinearLayout$LayoutParams","width":"wrap_content","height":"wrap_content","margins":[0,0,0,4],"gravity":"none"},"background":null,"text":{"text":"Inspect header","sizePx":28,"sizeSp":14,"color":"#ffffffff","style":"normal"},"attributes":{"textSize":"14.0sp","layout_width":"wrap_content"}}"##

    /// `check`'s properties (#195): what is asked is read and refused before anything is looked at; parameters,
    /// modifiers and semantics are read from `ui node` as `inspect` reads them; a fill colour and a difference from
    /// the base from pictures made here.
    static func assertions(_ report: (Bool, String, Any?) -> Void) {
        func expect(_ good: Bool, _ what: String, _ got: Any? = nil) { report(good, what, got) }
        func refused(_ raw: Any) -> String? {
            do { _ = try PropertyAssertion.parse(raw); return nil } catch let f as AgentTools.Failure { return f.message } catch { return "\(error)" }
        }
        let asked: [[String: Any]] = [["ref": "e12", "param": "style", "equals": "SUBTLE"], ["text": "Save", "param": "MyButton.style", "contains": "subtle"],
                                      ["id": "c220", "modifier": "background.color", "contains": "0.18"], ["ref": "e3", "description": true, "excludes": "calendar"],
                                      ["ref": "e3", "resource": true, "contains": "ic_check"], ["ref": "e12", "color": "#2E7D32", "tolerance": 8],
                                      ["ref": "e12", "differs_from_base": 5, "base": "s2"]]
        let parsed = (try? PropertyAssertion.parse(asked)) ?? []
        expect(parsed.count == 7 && parsed[0] == PropertyAssertion(node: .ref("e12"), reading: .param("style", of: nil), expect: .equals("SUBTLE"))
               && parsed[1].reading == .param("style", of: "MyButton") && parsed[2].reading == .modifier("background", key: "color")
               && parsed[5].reading == .color(red: 0x2E, green: 0x7D, blue: 0x32, tolerance: 8) && parsed[6].reading == .differs(percent: 5, base: "s2"),
               "check's properties are read: the node, one thing to read of it, and what it should be", parsed.map(\.what))
        let wrong: [(Any, String)] = [([["param": "style", "equals": "x"]], "name the node"), ([["ref": "e1", "text": "Save", "param": "style", "equals": "x"]], "name the node"),
                                      ([["ref": "e1", "equals": "x"]], "read one of"), ([["ref": "e1", "param": "style", "semantics": "Role", "equals": "x"]], "read one of"),
                                      ([["ref": "e1", "param": "style"]], "equals, contains or excludes"), ([["ref": "e1", "color": "green"]], "#RRGGBB"),
                                      ([["ref": "e1", "color": "#00ff00", "equals": "x"]], "take no equals"), ([["ref": "e1", "differs_from_base": true]], "a percent"),
                                      ([["ref": "e1", "param": "style", "equals": "x", "colour": "#fff"]], "no \"colour\""), (["e12"], "a list of objects")]
        let messages = wrong.map { refused($0.0) }
        expect(zip(wrong, messages).allSatisfy { $0.1?.contains($0.0.1) == true } && messages.first??.hasPrefix("property 1: ") == true,
               "a property that names no node, reads two things or none, or says nothing of what it should be is refused, by its number", messages)
        let more = (try? PropertyAssertion.parse([["ref": "e1", "param": "ui.MyButton.style", "equals": "x"], ["ref": "e1", "param": ".style", "equals": "x"]])) ?? []
        expect(more.first?.reading == .param("style", of: "ui.MyButton") && more.last?.reading == .param(".style", of: nil)
               && refused([["ref": "e1", "color": "#+2E7D3"]]) != nil && refused([["ref": "e1", "color": "#2E7D32", "tolerance": "4"]])?.contains("whole number") == true
               && refused([["ref": "e1", "color": "#2E7D32", "tolerance": true]]) != nil && refused([["ref": "e1", "color": "#2E7D32", "tolerance": 4.5]]) != nil,
               "a qualified composable is split at the last dot; a colour of anything but hex digits, and a tolerance that is not a whole number, are refused", more.map(\.what))
        expect(AgentTools.word(["criterion": "1", "passed": true]) && !AgentTools.word(["criterion": "1", "passed": true, "properties": asked]),
               "a check with properties is not the agent's word, even with passed")

        // Read from ui node: the made-up counter's.
        guard let d = UINodeDetail.parse(node) else { expect(false, "the ui node is read"); return }
        let above = UINodeDetail(json: ["id": "c219", "type": "compose", "parametersOf": "MyButton", "parameters": [["name": "style", "value": "SUBTLE"]]])
        let p1 = PropertyAssertion.parameter("maxLines", of: nil, in: [d, above]), p2 = PropertyAssertion.parameter("style", of: nil, in: [d, above])
        let p3 = PropertyAssertion.parameter("text", of: "MyButton", in: [d, above])
        expect(p1?.value == "2147483647" && p1?.id == "c220" && p2?.value == "SUBTLE" && p2?.of == "MyButton" && p2?.id == "c219" && p3 == nil
               && PropertyAssertion.judge([p2!.value], .equals("SUBTLE")) && !PropertyAssertion.judge([p2!.value], .equals("subtle")),
               "a parameter is the node's composable's, else of a node above it; Composable.name asks that composable's alone; equals keeps case",
               [p1?.value, p2.map { "\($0.of).style=\($0.value) on \($0.id)" }, p3?.value])
        let bg = PropertyAssertion.modifier("background", key: "color", in: d).values, whole = PropertyAssertion.modifier("padding", key: nil, in: d).values
        let bare = UINodeDetail(json: ["id": "c1", "type": "compose", "modifiers": [["name": "BackgroundElement", "inspectorName": "BackgroundElement"]]])
        let unsaid = PropertyAssertion.modifier("background", key: "color", in: bare)
        expect(bg == ["Color(0.18, 0.49, 0.19, 1.0)"] && whole == ["padding(horizontal=12.0.dp, vertical=8.0.dp)"] && !PropertyAssertion.modifier("border", key: nil, in: d).found
               && unsaid.found && unsaid.values.isEmpty && PropertyAssertion.modifier("BackgroundElement", key: nil, in: bare).values == ["BackgroundElement"]
               && PropertyAssertion.semantics("testtag", in: d) == "inspect_count" && PropertyAssertion.judge(bg, .contains("0.49")) && PropertyAssertion.judge(bg, .excludes("0.9")),
               "a modifier's value or the whole modifier (background is BackgroundElement too, there without its values), and a semantics property by name in any case", bg + whole)
        let listed = UINodeDetail(json: ["id": "c2", "type": "compose", "semanticsProperties": ["ContentDescription": "[Add]", "Text": "[One, Two]", "Role": "Image"]])
        expect(PropertyAssertion.semantics("ContentDescription", in: listed) == "Add" && PropertyAssertion.semantics("text", in: listed) == "[One, Two]"
               && PropertyAssertion.semantics("Role", in: listed) == "Image" && PropertyAssertion.modifierKeys("padding", in: d) == ["horizontal", "vertical"],
               "a list of one in semantics is its item, as the content description it is; a modifier's values are named when the one asked is not there",
               [PropertyAssertion.semantics("ContentDescription", in: listed), PropertyAssertion.semantics("text", in: listed)])
        let view = UINodeDetail.parse(viewNode)!
        let res = PropertyAssertion.resources(in: UINodeDetail(json: view.json.merging(["foreground": "BitmapDrawable ic_check 48x48"]) { _, b in b }))
        expect(res.contains("dev.apksim.composeapp:id/inspect_title") && res.contains("dev.apksim.composeapp:layout/inspect_header") && res.contains("14.0sp")
               && PropertyAssertion.judge(res, .contains("ic_check")) && !PropertyAssertion.judge(res, .excludes("ic_check")),
               "a view's resources: its id, layout, XML attributes and drawables", res)

        // Pixels: a green button with white text on a grey screen; the base's is blue, two pixels lower.
        func picture(_ fill: CGColor, buttonTop: Int) -> CGImage {
            let ctx = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            // Device pixels have their origin at the top; the bitmap context's is at the bottom.
            ctx.setFillColor(fill); ctx.fill(CGRect(x: 100, y: 300 - buttonTop - 60, width: 200, height: 60))
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 150, y: 300 - buttonTop - 40, width: 100, height: 20))
            return ctx.makeImage()!
        }
        let head = picture(CGColor(srgbRed: 0x2E / 255.0, green: 0x7D / 255.0, blue: 0x32 / 255.0, alpha: 1), buttonTop: 100)
        let base = picture(CGColor(srgbRed: 0x1E / 255.0, green: 0x88 / 255.0, blue: 0xE5 / 255.0, alpha: 1), buttonTop: 102)
        let box = CGRect(x: 100, y: 100, width: 200, height: 60)
        let f = PropertyAssertion.fill(of: head, in: box)
        expect(f.map { PropertyAssertion.hex($0.red, $0.green, $0.blue) } == "#2E7D32" && (f?.share ?? 0) > 0.8 && (f?.share ?? 1) < 0.85
               && PropertyAssertion.hex("#ff2e7d32").map { "\($0.red),\($0.green),\($0.blue)" } == "46,125,50" && PropertyAssertion.hex("2E7D32") != nil,
               "a node's fill is the colour most of its pixels have (the text on it left out), and #AARRGGBB is read too", f.map { "\(PropertyAssertion.hex($0.red, $0.green, $0.blue)) \($0.share)" })
        let changed = PropertyAssertion.differing(head, box, base, box.offsetBy(dx: 0, dy: 2))
        let same = PropertyAssertion.differing(head, box, head, box)
        expect((changed ?? 0) > 80 && same == 0 && PropertyAssertion.differing(head, box, base, CGRect(x: 100, y: 102, width: 100, height: 30)).map { $0 > 50 } == true,
               "how much of a node differs from the same node on the base, found where it is there, and drawn at this size when its size differs", [changed, same])
        let big = CGRect(x: 0, y: 0, width: 400, height: 300)
        let t0 = Date()
        for _ in 0..<20 { _ = PropertyAssertion.fill(of: head, in: big) }
        expect(PropertyAssertion.fill(of: head, in: CGRect(x: 500, y: 500, width: 10, height: 10)) == nil, "a node off the picture has no fill")
        print(String(format: "[greenroom] inspector: a node's fill colour is %.2f ms here, for a node of the whole picture", Date().timeIntervalSince(t0) / 20 * 1000))
    }

    static func run(_ report: (Bool, String, Any?) -> Void) {
        func expect(_ good: Bool, _ what: String, _ got: Any? = nil) { report(good, what, got) }
        guard let t1 = UITree.parse(tree(rev: 13, count: 2, calls: true)) else { expect(false, "a ui tree is read", nil); return }
        expect(t1.rev == 13 && t1.count == 9 && t1.hosts["v7"]?.calls.count == 5 && t1.names == "on" && t1.density == 2,
               "a ui tree is read: its windows, views and Compose layout nodes in order, a host's calls (an entry that is no call left out)", (t1.count, t1.hosts["v7"]?.calls.count))
        let counter = t1.nodes.first { $0.id == "c220" }!
        expect(counter.host == "v7" && t1.nodes.first { $0.id == "v10" }?.host == "" && counter.keyModifiers == ["testTag", "clickable", "background", "padding"],
               "a layout node knows its host, a view inside an AndroidView none; its modifiers as short words, Compose's plumbing left out", counter.keyModifiers)
        let c = t1.counts(of: counter)
        expect(c?.call.name == "BasicText" && c?.compositions == 2 && c?.skips == 1, "a node's count is its innermost call that can recompose by itself (BasicText, not the inline Layout)", c.map { "\($0.call.name) \($0.compositions)/\($0.skips)" })
        expect(t1.hotSpots.first?.call.name == "BasicText" && t1.hotSpots.count == 2, "the hot spots, the most compositions first", t1.hotSpots.map(\.call.name))

        // Following: since=13 leaves the calls out; "unchanged" is a counter's answer.
        guard let t2 = UITree.parse(tree(rev: 20, count: 5, calls: false), previous: t1) else { expect(false, "a tree without its calls is read", nil); return }
        expect(t2.hosts["v7"]?.calls.count == 5 && t2.counts(of: t2.nodes.first { $0.id == "c220" }!)?.compositions == 5,
               "a host whose calls were left out (since was at or after callsRev) keeps the last table, and its counts still name calls", t2.hosts["v7"]?.calls.count)
        expect(UITree.parse(#"{"rev":20,"unchanged":true}"#, previous: t2)?.unchanged == true && UITree.parse("unknown command: ui") == nil,
               "\"unchanged\" is read as such; an engine without ui answers no tree")

        // Rows: keys are the engine's ids; the counter recomposing is lit; a node that came is put in.
        let s1 = InspectorSnapshot.make(ui: t1, previous: nil), s2 = InspectorSnapshot.make(ui: t2, previous: s1)
        let k = InspectorSnapshot.key(uiId: "c220")
        expect(Set(s1.items.map(\.key)).count == s1.items.count && s1[k]?.simpleClass == "BasicText" && s1[k]?.detail == "InspectActivity.kt:79" && s1[k]?.idName == "inspect_count"
               && s1[InspectorSnapshot.key(uiId: "v10")]?.detail == "inspect_header.xml" && InspectorSnapshot.key(uiId: "w2") != InspectorSnapshot.key(uiId: "v2"),
               "a row's key is its id (w2 and v2 apart); a composable's row says its call site, a view's its layout XML", s1[k].map { "\($0.simpleClass) \($0.detail)" })
        expect(s1[k]?.count == 2 && s1[k]?.hot == false && s2[k]?.count == 5 && s2[k]?.hot == true && s2.items.filter(\.hot).count == 1,
               "the count column has compositions and skips, and a row whose count went up since the last reading is lit", (s2[k]?.count, s2[k]?.hot))
        let d12 = InspectorDelta(from: (s1, InspectorDisplay(s1, InspectorFilter())), to: (s2, InspectorDisplay(s2, InspectorFilter())))
        expect(d12.edits.isEmpty && d12.changed == [k], "the same tree with a count gone up redraws that row alone", d12.changed.count)
        if let t3 = UITree.parse(tree(rev: 21, count: 5, calls: false, extraRow: true), previous: t2) {
            let s3 = InspectorSnapshot.make(ui: t3, previous: s2)
            let d23 = InspectorDelta(from: (s2, InspectorDisplay(s2, InspectorFilter())), to: (s3, InspectorDisplay(s3, InspectorFilter())))
            expect(d23.added == [InspectorSnapshot.key(uiId: "c230")] && d23.edits.count == 1 && s3[k]?.hot == false, "a node that comes is put in where it is", d23.added.count)
        }
        let pick = s1.uiIndex["c220"]
        expect(pick != nil && UIHit.parse(#"{"rev":13,"point":[72,196],"id":"c220","path":["w2","v2","v7","c216","c217","c220"]}"#)?.id == "c220",
               "ui at names the node a click picks, by id")

        // Properties from ui node.
        if let i = pick {
            let p = InspectorProperties(i, of: s1, join: nil, detail: UINodeDetail.parse(node))
            let mods = p.sections.first { $0.title == "Modifiers" }?.rows.map(\.value) ?? []
            let params = p.sections.first { $0.title.hasPrefix("Parameters") }?.rows.map { "\($0.name)=\($0.value)" } ?? []
            expect(mods == ["testTag(tag=inspect_count)", "background(color=Color(0.18, 0.49, 0.19, 1.0), shape=RectangleShape)", "padding(horizontal=12.0.dp, vertical=8.0.dp)", "TextStringSimpleElement"]
                   && params == ["text=Count 2", "maxLines=2147483647"] && p.sections.contains { $0.title == "Recompositions" }
                   && p.sections.contains { $0.title.hasPrefix("Calls") } && p.subtitle == "BasicText at InspectActivity.kt:79",
                   "a layout node's properties: its modifiers with their values, the composable's parameters, its counts, the calls around it", mods + params)
            let bare = InspectorProperties(i, of: s1, join: nil, detail: nil)
            expect(bare.sections.contains { $0.title == "Modifiers (reading values…)" }, "until ui node has come, the modifiers are the tree's, their values said to be on the way")
        }
        if let v = s1.uiIndex["v10"] {
            let p = InspectorProperties(v, of: s1, join: nil, detail: UINodeDetail.parse(viewNode))
            let node = p.sections.first { $0.title == "Node" }?.rows ?? []
            let layout = p.sections.first { $0.title == "Layout" }?.rows ?? []
            expect(node.contains { $0.name == "Layout XML" && $0.value == "dev.apksim.composeapp:layout/inspect_header" } && layout.contains { $0.name == "Layout params" && $0.value.hasPrefix("wrap_content × wrap_content; margins 0, 0, 0, 4") }
                   && p.sections.contains { $0.title == "Text attributes" } && p.sections.contains { $0.title == "XML attributes" },
                   "a view's properties: the layout XML it came from, its layout params, text attributes and XML attributes", node.map(\.value))
        }

        // The agents' line.
        let line = AgentTools.uiLine(counter, tree: t1, bounds: false)
        expect(line == "c220 BasicText InspectActivity.kt:79 \"Count 2\" tag=inspect_count click {testTag clickable background padding} ×2/1",
               "an agent's line: id, composable, call site, text, test tag, the modifiers that matter, compositions/skips", line)
        expect(AgentTools.uiLine(t1.nodes.first { $0.id == "v10" }!, tree: t1, bounds: false) == "v10 TextView #inspect_title \"Inspect header\" layout=inspect_header",
               "... and a view's, with its layout XML", AgentTools.uiLine(t1.nodes.first { $0.id == "v10" }!, tree: t1, bounds: false))

        assertions(report)

        // A minified app: what could not be had, in the engine's words.
        if let m = UITree.parse(tree(rev: 3, count: 0, calls: false, minified: true)) {
            expect(m.names == "unavailable" && m.namesNote.contains("R8") && m.unavailable.count == 1 && m.hosts["v7"]?.source == "accessibility" && m.counts(of: m.nodes.first { $0.id == "c220" }!) == nil,
                   "a minified app's tree says what it could not give and why, and counts nothing", m.unavailable)
        }

        // What a reading of 1,000 nodes costs here.
        var big = #"{"rev":5,"frame":1,"display":{"width":822,"height":1782,"density":2},"nodes":1000,"compose":{"names":"on","recompositions":"on"},"windows":[{"id":"w1","type":"window","class":"DecorView","bounds":[0,0,822,1782],"children":[{"id":"v1","type":"view","class":"androidx.compose.ui.platform.AndroidComposeView","bounds":[0,0,822,1782],"compose":{"source":"layout","callsRev":5,"counts":{"g1":[3,0]}},"children":["#
        big += (0..<100).map { r in
            #"{"id":"c\#(r * 10 + 1)","type":"compose","bounds":[0,\#(r * 96),822,\#(r * 96 + 96)],"name":"Row","src":"Home.kt:\#(r)","call":"g1","modifiers":["PaddingElement","ClickableElement"],"semantics":{"clickable":true},"children":["#
                + (2...10).map { j in #"{"id":"c\#(r * 10 + j)","type":"compose","bounds":[\#(j * 10),\#(r * 96),\#(j * 10 + 80),\#(r * 96 + 80)],"name":"Text","src":"Home.kt:\#(j)","call":"g1","semantics":{"text":"Item \#(r).\#(j)"}}"# }.joined(separator: ",") + "]}"
        }.joined(separator: ",") + "]}]}]}"
        let t0 = Date()
        var prev: InspectorSnapshot?
        for _ in 0..<10 {
            autoreleasepool {
                if let t = UITree.parse(big, previous: prev?.ui) {
                    let s = InspectorSnapshot.make(ui: t, previous: prev)
                    if let p = prev { _ = InspectorDelta(from: (p, InspectorDisplay(p, InspectorFilter())), to: (s, InspectorDisplay(s, InspectorFilter()))) }
                    prev = s
                }
            }
        }
        let ms = Date().timeIntervalSince(t0) / 10 * 1000
        // A real answer, when one is given (GREENROOM_UI_SAMPLE: a `ui tree` saved from an engine), timed by parts.
        if let path = ProcessInfo.processInfo.environment["GREENROOM_UI_SAMPLE"], let raw = try? String(contentsOfFile: path, encoding: .utf8) {
            func time(_ f: () -> Void) -> Double { let t = Date(); for _ in 0..<5 { autoreleasepool { f() } }; return Date().timeIntervalSince(t) / 5 * 1000 }
            let json = time { _ = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) }
            let parse = time { _ = UITree.parse(raw) }
            let t = UITree.parse(raw)!
            let rows = time { _ = InspectorSnapshot.make(ui: t, previous: nil) }
            let s = InspectorSnapshot.make(ui: t, previous: nil)
            let diff = time { _ = InspectorDelta(from: (s, InspectorDisplay(s, InspectorFilter())), to: (s, InspectorDisplay(s, InspectorFilter()))) }
            print(String(format: "[greenroom] inspector: the sample (%d KB, %d nodes): JSON %.1f ms, parse in all %.1f ms, rows %.1f ms, difference %.1f ms", raw.utf8.count / 1024, t.count, json, parse, rows, diff))
        }
        expect(prev?.items.count == 1002, "a made-up ui tree of 1,000 layout nodes is read", prev?.items.count)
        print(String(format: "[greenroom] inspector: a ui tree of 1,000 layout nodes (%d KB) is %.1f ms here, read, made into rows and compared", big.utf8.count / 1024, ms))
    }
}
