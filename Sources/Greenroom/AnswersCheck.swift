import Foundation

/// `Greenroom --answers-check` (and part of `--connect-check`): how much an action answers of what changed on screen
/// (ScreenTree.Change) and which part of a body the network tool answers (NetworkBody), from made-up screens and
/// bodies, and which exchanges it says are dropped (NetworkKept). No window, no engine, no state.
enum AnswersCheck {
    static func run() -> Never {
        var ok = true
        cases { good, what, got in
            if !good { ok = false }
            print("[greenroom] answers: \(good ? "ok  " : "FAIL") \(what)" + (good || got.isEmpty ? "" : " (got: \(got))"))
        }
        print("answers check: " + (ok ? "PASS" : "FAIL"))
        exit(ok ? 0 : 1)
    }

    static func cases(_ expect: (Bool, String, String) -> Void) {
        func ok(_ good: Bool, _ what: String, _ got: [String] = []) { expect(good, what, got.joined(separator: " | ")) }

        // The tool list every agent is given at the start of each session: 71 KB before it was made short (52 KB
        // after), with help answering a tool in full.
        let toolList = AgentTools.list()
        let size = (try? JSONSerialization.data(withJSONObject: toolList))?.count ?? 0
        ok(size < 56_000, "the tool list is \(size / 1000) KB, under 56 KB")
        let check = toolList.first { $0["name"] as? String == "check" }
        ok((check?["description"] as? String)?.hasSuffix("(help has more)") == true, "a long description is cut to its first sentences, and says help has more")
        let helpText = AgentTools.tools.first { $0.name == "check" }.map(AgentTools.help) ?? ""
        ok(helpText.contains("criterion says which of the spec's criteria") && helpText.contains("    - modifier (string)"),
           "help answers a tool's whole description and the fields of its arguments' objects", [String(helpText.prefix(120))])
        ok(toolList.allSatisfy { ($0["inputSchema"] as? [String: Any])?["type"] as? String == "object" }
           && ["check", "network", "tests", "changes", "perf"].allSatisfy { n in toolList.contains { $0["name"] as? String == n && $0["outputSchema"] != nil } },
           "every tool keeps its input schema, and the five that answer data declare it")
        func node(_ label: String, _ y: Int, click: Bool = false, field: Bool = false, x: Int = 0) -> ScreenNode {
            ScreenNode(left: x, top: y * 10, right: x + 100, bottom: y * 10 + 8, field: field, click: click, text: label)
        }
        /// A screen of a tab: its own texts and buttons, then the tab bar every tab has.
        func tab(_ name: String, texts: Int, buttons: Int, x: Int) -> [ScreenNode] {
            // Three arrays with their types: as one expression it took the type checker a second of every build.
            let own: [ScreenNode] = (0..<texts).map { node("\(name) text \($0)", $0 * 2 + x, x: x) }
            let pressable: [ScreenNode] = (0..<buttons).map { node("\(name) button \($0)", $0 * 2 + 1 + x, click: true, x: x) }
            let bar: [ScreenNode] = ["Home", "Classes", "Profile"].enumerated().map { node($1, 900 + $0, click: true) }
            return own + pressable + bar
        }
        typealias Sized = ScreenTree.Size
        func change(_ from: [ScreenNode], _ to: [ScreenNode]) -> ScreenTree.Change {
            let tree = ScreenTree()
            tree.update(from)
            return tree.update(to)
        }
        func length(_ l: [String]) -> Int { l.joined(separator: "\n").count }
        let home = tab("Home", texts: 120, buttons: 12, x: 0), classes = tab("Classes", texts: 140, buttons: 9, x: 3)
        let one = ("Main", "Main"), two = ("HomeActivity", "ClassesActivity")

        // Another tab in the same activity: the activity does not say it, the nodes do.
        let switched = change(home, classes)
        var l = switched.lines(size: .auto, activity: one)
        ok(l.first == "most of the screen changed (152 nodes):", "a tab that replaces the screen in one activity is answered as a screen, with no name made up", l)
        ok(l.contains { $0.hasSuffix("\"Classes button 8\" click") } && l.contains { $0.hasSuffix("\"Profile\" click") } && l.last == "... 132 more texts: call screen", "... with everything that can be tapped, and what is left out", l)
        ok(l.allSatisfy { !$0.hasPrefix("- ") && !$0.hasPrefix("+ ") } && length(l) * 3 < length(switched.lines(size: .full, activity: one)) && length(l) < length(switched.lines()), "... in less than the diff, cut or whole", ["\(length(l)) of \(length(switched.lines()))"])
        l = switched.lines(size: .auto, activity: two)
        ok(l.first == "screen changed: HomeActivity -> ClassesActivity (152 nodes):", "another activity is named", l)
        let many = change(home, tab("Many", texts: 30, buttons: 40, x: 3)).lines(size: .auto, activity: one)
        ok(many.count == 22 && many.last == "... 28 more to tap or type in, 25 more texts: call screen", "more controls than fit are counted", many)
        ok(many[1].hasSuffix("\"Many button 0\" click") && !many.contains { $0.hasSuffix("\"Profile\" click") }, "... the new ones first", many)
        ok(many[16].hasSuffix("\"Many text 0\""), "... and the first of the texts", many)
        l = change(home, tab("Article", texts: 40, buttons: 1, x: 3)).lines(size: .auto, activity: two)
        ok(l.count == 22 && l[5].hasSuffix("\"Article text 0\"") && l.last == "... 24 more texts: call screen", "a screen to read is answered with its texts", l)
        l = change(home, []).lines(size: .auto, activity: ("HomeActivity", ""))
        ok(l.count == 31 && l[0].hasPrefix("- "), "an app that ended is no new screen", l)
        let rows = (0..<30).flatMap { [node("", $0 * 4 + 1, click: true, x: 5), node("Row \($0)", $0 * 4 + 1, x: 5), node("at \($0)", $0 * 4 + 1, x: 5)] }
        l = change(home, rows).lines(size: .auto, activity: one)
        ok(l.count > 1 && l[1].hasSuffix(" click around \"Row 0\""), "a row to tap that has no text of its own says what is in it", l)

        // Nothing that was short gets longer, and nothing that was said is lost.
        var form = tab("Form", texts: 40, buttons: 8, x: 0)
        let before = form
        form[3].text = "Form text 3: wrong code"
        form.insert(node("Try again later", 300), at: 5)
        l = change(before, form).lines(size: .auto, activity: one)
        ok(l.count == 2 && l[0].contains("-> \"Form text 3: wrong code\"") && l[1].hasSuffix("\"Try again later\""), "an error on a screen that stays is answered as text", l)
        ok(change(before, form).lines(size: .summary, activity: one) == l, "... in a summary too", l)
        l = change([node("One", 1), node("Next", 2, click: true)], [node("Two", 10), node("Done", 20, click: true)]).lines(size: .auto, activity: two)
        ok(l.count == 4 && l.contains { $0.hasPrefix("+ ") && $0.hasSuffix("\"Two\"") }, "a small screen that changes whole stays a diff", l)
        l = change(home, tab("Step", texts: 8, buttons: 2, x: 3)).lines(size: .auto, activity: one)
        ok(l.first == "most of the screen changed (13 nodes):" && l.contains { $0.hasSuffix("\"Step text 0\"") } && l.count == 14, "a screen that fits is answered whole, texts included", l)
        l = change([], home).lines(size: .auto, activity: one)
        ok(l.count == 31 && l[0].hasPrefix("+ "), "with nothing known of the screen before, what is there is added", l)
        l = switched.lines(size: .auto, activity: one, scrolled: true)
        ok(l.count == 31 && l[0].hasPrefix("+ "), "a swipe in one activity answers the texts that came", l)
        ok(switched.lines(size: .auto, activity: two, scrolled: true)[0].hasPrefix("screen changed"), "... but a swipe into another activity is a new screen", l)
        let shortest = (1...30).map { change(tab("Was", texts: $0, buttons: 2, x: 0), tab("Is", texts: 2, buttons: $0, x: 3)) }.filter { $0.lines(limit: 300).count <= 30 }
        ok(shortest.count > 10 && shortest.allSatisfy { length($0.lines(size: .auto, activity: two)) <= length($0.lines()) }, "no diff that fits is answered as something longer", ["\(shortest.count)"])

        // The sizes, and references that stay right at each.
        ok(switched.lines(size: .full, activity: two).count == 149 + 132, "full lists every change", ["\(switched.lines(size: .full, activity: two).count)"])
        ok(switched.lines(size: .none, activity: two) == ["changes not listed: 0 changed, 149 added, 132 removed"], "none lists none, and says how many", switched.lines(size: .none, activity: two))
        ok(change(home, home).lines(size: .none, activity: one).isEmpty && change(home, home).lines(size: .auto, activity: one).isEmpty, "an unchanged screen has no lines")
        let tree = ScreenTree()
        tree.update(home)
        let ref = tree.nodes.last?.ref ?? ""
        _ = tree.update(classes).lines(size: .none, activity: one)
        l = switched.lines(size: .summary, activity: one)
        ok(l.count == 12 && l.last == "... 4 more to tap or type in, 138 more texts: call screen", "a summary of a screen is shorter still", l)
        ok((1...30).allSatisfy { let c = change(tab("Was", texts: $0, buttons: 2, x: 0), tab("Is", texts: 2, buttons: $0, x: 3)); return c.lines(size: .summary, activity: two).count <= 12 }, "a summary never has more than 12 lines")
        ok(tree.node(ref: ref)?.label == "Profile" && tree.nodes.contains { $0.label == "Classes button 1" && !$0.ref.isEmpty }, "with none the tree follows the screen")
        let seen = ScreenTree()
        seen.update(home)
        let first = seen.nodes
        seen.update(form); seen.update(classes)
        l = ScreenTree.change(from: first, to: seen.nodes).lines(size: .auto, activity: one)
        ok(l.first == "most of the screen changed (152 nodes):" && l[1].hasSuffix("\"Classes button 0\" click"), "from an earlier look (a sequence's) another screen is a screen too", l)
        ok(Sized(rawValue: "some") == nil && Sized(rawValue: "summary") == .summary, "a size is one of the words")

        // The network tool's bodies.
        func body(_ s: String, cut: Bool = false, path: String = "", grep: String = "", context: Int = 0, chars: Int? = nil, first: Int? = nil) -> [String] {
            NetworkBody(data: Data(s.utf8), cut: cut, type: nil).lines("response body", .init(path: path, grep: grep, context: context, chars: chars, first: first))
        }
        let filler = String(repeating: "x", count: 9000)
        let json = #"{"a":"\#(filler)","module_data":{"badges":[{"name":"First","n":1},{"name":"Second","url":"https://x/y"}],"with.dot":true,"none":null},"z":5}"#
        l = body(json)
        ok(l.count == 2 && l[1].contains("more characters)") && !l[1].contains("Second"), "a whole body is cut at 8 KB")
        l = body(json, path: "module_data.badges[1].name")
        ok(l.count == 2 && l[1] == "\"Second\"" && l[0].contains("module_data.badges[1].name"), "a path is found past the cut", l)
        ok(body(json, path: "module_data.badges.0")[1].contains("\"First\""), "... an index may be a step", body(json, path: "module_data.badges.0"))
        ok(body(json, path: "$.z").last == "5" && body(json, path: "module_data.none").last == "null" && body(json, path: "module_data.with.dot").last == "true", "... single values, null and keys with dots too")
        l = body(json, path: "module_data.medals")
        ok(l.count == 1 && l[0].hasSuffix("nothing at module_data.medals: module_data has badges, none, with.dot"), "a path that is not there says what is", l)
        ok(body(json, path: "module_data.badges[2]")[0].contains("module_data.badges is a list of 2 (0 to 1)"), "... an index out of range too", body(json, path: "module_data.badges[2]"))
        ok(body(json, path: "z.y")[0].hasSuffix("z is a single value"), "... and a step into a value", body(json, path: "z.y"))
        l = body(json, grep: "SECOND")
        ok(l.count == 2 && l[1] == "\"name\" : \"Second\"," && l[0].contains("1 of "), "grep answers the lines that contain it, past the cut", l)
        ok(body(json, path: "module_data.badges[0]", grep: "Second").count == 1, "... within the path", body(json, path: "module_data.badges[0]", grep: "Second"))
        l = body(json, grep: "xxx")
        ok(l.count == 2 && l[1].hasSuffix("… (more in this line)") && l[1].count < NetworkBody.limit, "a long line is cut around what is found, and says there is more", ["\(l.last?.count ?? 0)"])
        let minified = "{" + (0..<30).map { "\"k\($0)\":\"\(String(repeating: "y", count: 500))\",\"status\":\($0)" }.joined(separator: ",")
        l = body(minified, cut: true, grep: "\"status\":")
        ok(l.count == 2 && l[1].components(separatedBy: "\"status\":").count == 31 && l[1].contains("\"status\":29"), "every place in one long line is answered", [l[0]])
        ok(body(#"{"filter[0]":"x","a.b":1}"#, path: "filter[0]").last == "\"x\"", "a key with brackets of its own is found")
        ok(body("<p>hi</p>", path: "a")[0].contains("not JSON: use grep") && body("<p>hi</p>", grep: "HI").last == "<p>hi</p>", "text that is no JSON takes grep only", body("<p>hi</p>", path: "a"))
        // JSON the engine cut (#155): read as far as it goes.
        let list = #"{"meta":{"n":900},"data":["# + (0..<40).map { #"{"id":\#($0),"token":"t\#($0)","at":{"start":"0\#($0)"}}"# }.joined(separator: ",")
        let cutList = list + #",{"id":40,"token":"t4"#
        l = body(cutList, cut: true, path: "data[30]")
        ok(l.count == 2 && l[0].contains("(data[30], whole, of ") && l[0].hasSuffix("cut by the engine):") && l[1].contains("\"t30\"") && l[1].contains("\"030\""), "a value that is whole in what the engine kept is answered, and said to be whole", l)
        ok(body(cutList, cut: true, path: "data.39.at.start").last == "\"039\"" && body(cutList, cut: true, path: "meta.n").last == "900", "... at any depth")
        l = body(cutList, cut: true, path: "data[40]")
        ok(l.count == 2 && l[0].contains("only what is before the cut, of ") && l[0].contains("cut by the engine at data.40.token") && l[1].contains("\"id\" : 40") && l[1].contains("\"t4… (cut by the engine)\""), "one the cut went through is said to be, and where the cut is", l)
        ok(body(cutList, cut: true, path: "data.40.id")[0].contains("whole, of") && body(cutList, cut: true, path: "data.40.id").last == "40", "... what is whole in it is whole")
        ok(body(cutList, cut: true, path: "data")[0].contains("only what is before the cut") && body(cutList, cut: true, path: "$")[0].contains("only what is before the cut"), "... as are the list and the top")
        l = body(cutList, cut: true, path: "data[41].id")
        ok(l.count == 1 && l[0].hasSuffix("nothing at data[41].id: data is a list of at least 41 (0 to 40), and what is past the engine's cut is not known"), "an index past the cut is not said to be missing", l)
        l = body(cutList, cut: true, path: "data[40].at")
        ok(l.count == 1 && l[0].hasSuffix("data.40 has id, token, and what is past the engine's cut is not known") && body(cutList, cut: true, path: "next")[0].contains("not known"), "... nor is a key", l)
        l = body(cutList, cut: true, path: "data[3].x")
        ok(l.count == 1 && l[0].hasSuffix("data.3 has at, id, token"), "... but one that is missing in a whole object is", l)
        ok(body(cutList, cut: true, path: "data[40].token.x")[0].hasSuffix("the engine's cut is in data.40.token"), "a step into the value that was cut says so")
        l = body(cutList, cut: true, grep: "\"T30\"")
        ok(l.count == 2 && l[1] == "\"token\" : \"t30\"" && l[0].contains("1 of "), "grep answers lines of a cut body too", l)
        l = body(#"{"a":1,"page":""# + filler + "needle" + filler, cut: true, grep: "needle")
        ok(l.count == 2 && l[1].contains("xneedlex"), "... also inside the string that was cut", [l[0]])
        ok(body(#"{"a":1,"needle"#, cut: true, grep: "needle").last == #"{"a":1,"needle"#, "... and in a key that was cut, and a text as the server wrote it")
        ok(body(#"{"a":1,"a":{"b":2,"c":"x"#, cut: true, path: "a")[0].contains("not whole"), "a key that is there twice, with the cut in the second, is not answered as the first")
        // Wherever the cut falls, what is answered as whole is what the whole body has there.
        let whole = #" {"a" : [1.5e3, true ,null,"é😀\"\\",[],{}], "😀é😀":{"x":-12,"y":"é😀"} , "k.l":[[12],[3,"z"]]} "#
        let bytes = [UInt8](whole.utf8), paths = ["a", "a.0", "a.1", "a.2", "a.3", "a.4", "a.5", "😀é😀", "😀é😀.x", "😀é😀.y", "k.l", "k.l.0", "k.l.0.0", "k.l.1", "k.l.1.1"]
        func at(_ path: String, _ json: Any, _ cut: CutJSON?) -> (NSObject, whole: Bool)? {
            guard case .found(let v, let steps) = NetworkBody.find(path, in: json, cut: cut), let o = v as? NSObject else { return nil }
            return (o, cut?.isCut(steps) != true)
        }
        let full = (try? JSONSerialization.jsonObject(with: Data(bytes))) ?? ""
        var wrong: [String] = [], wholes = 0
        for n in 2..<bytes.count - 1 {
            guard let c = CutJSON(Data(bytes[..<n])) else { wrong.append("\(n) not read"); continue }
            for p in paths {
                guard let part = at(p, c.value, c), let all = at(p, full, nil) else { continue }
                if part.whole { wholes += 1; if part.0 != all.0 { wrong.append("\(n) \(p)") } }
            }
        }
        ok(wrong.isEmpty && wholes > 500 && paths.allSatisfy { at($0, full, nil) != nil }, "cut at any byte, JSON is read and nothing cut is answered as whole", wrong + ["\(wholes)"])
        ok(body(#"{"n":12"#, cut: true, path: "n").last == "\"12… (cut by the engine)\"" && body(#"{"n":"#, cut: true, path: "n").last == "\"… (cut by the engine)\"", "a number at the cut is not answered as one")
        ok(body(#"{"a":["#, cut: true, path: "a[0]")[0].contains("a is a list of at least 0, and") && body(#"{"a":{"#, cut: true, path: "a.b")[0].hasSuffix("the engine's cut is at the start of a"), "nothing kept of a list or an object is said", body(#"{"a":["#, cut: true, path: "a[0]"))
        ok(CutJSON(Data("{\"a\":1}\n{\"a\":".utf8)) == nil && CutJSON(Data("[x, y".utf8)) == nil && CutJSON(Data("{a: 1".utf8)) == nil && CutJSON(Data("<p>".utf8)) == nil && CutJSON(Data()) == nil && CutJSON(Data("[]".utf8)) == nil, "what is no JSON, or is whole, is not read as cut")
        ok(body("<p>hi", cut: true, path: "a")[0].contains("cut by the engine): not whole") && body("<p>hi", cut: true, grep: "hi").last == "<p>hi", "text the engine cut takes grep only")
        ok(body(#"{"a":[1"#)[1] == #"{"a":[1"#, "JSON that came broken from the server is text as it is")
        // grep with a context.
        l = body(cutList, cut: true, path: "data", grep: "\"t30\"", context: 1)
        ok(l.count == 2 && l[1] == "  \"id\" : 30,\n  \"token\" : \"t30\"\n},", "a line of context is a line before and after", l)
        l = body(list + "]}", path: "data", grep: "\"id\" : 1", context: 4)
        ok(l[0].contains("11 of ") && l[1].contains("{\n  \"at\" : {\n    \"start\" : \"01\"\n  },\n  \"id\" : 1,") && l[1].components(separatedBy: "\n--\n").count == 2 && l[1].components(separatedBy: "\"id\" : 11,").count == 2, "... lines two places share are answered once, and indented as they were", l)
        ok(body("a\nb\nc", grep: "b", context: 100).last == "a\nb\nc" && body("a\nneedle\n" + filler, grep: "needle", context: 1).last == "a\nneedle\n" + String(filler.prefix(400)) + "…", "... of text too, where a long line is its beginning")
        l = body(String(repeating: filler.prefix(100) + "\n", count: 100) + "needle", grep: "needle", context: 100)
        ok(l[1].hasSuffix("x\nneedle") && l[0].contains("context 25 as more"), "... and no more of it than leaves room for the place itself", l)
        let long = filler + "needle" + String(repeating: "y", count: 300) + "needle" + filler
        ok(body(long, grep: "needle", chars: 1000).last == "…" + String(filler.prefix(1000)) + "needle" + String(repeating: "y", count: 300) + "needle" + String(filler.prefix(1000)) + "…", "characters asked for are on both sides of every place in a long line", [String(body(long, grep: "needle", chars: 1000).last?.count ?? 0)])
        ok(body(long, grep: "needle").last?.components(separatedBy: "\n").count == 2 && body(long, grep: "x", chars: 4000)[1].count < NetworkBody.limit + 100, "... and without, the pieces are as they were, within 8 KB")
        // A path through the elements of a list (#170), in a batch as an analytics library uploads it.
        func element(_ i: Int) -> String { i == 3 ? #"{"session_id":7}"# : #"{"event_type":"type \#(i)","event_properties":{"n":\#(i),"url":"https://x/y","text":"\#(filler.prefix(600))"},"tags":[{"id":"a\#(i)"},{"id":"b\#(i)"}]}"# }
        let batch = #"{"api_key":"k","events":["# + (0..<30).map(element).joined(separator: ",") + "]}"
        func answered(_ l: [String]) -> [String] { l.count == 2 ? l[1].components(separatedBy: "\n") : [] }
        /// Every line of an answer and of those its last line leads to, and how many answers it took.
        func all(_ path: String, _ s: String, cut: Bool = false, grep: String = "", context: Int = 0) -> (rows: [String], calls: Int) {
            var got: [String] = [], left = [path], calls = 0
            while !left.isEmpty, calls < 100 {
                calls += 1
                var r = answered(body(s, cut: cut, path: left.removeFirst(), grep: grep, context: context))
                if let last = r.last, let at = last.range(of: "lines: path ") {
                    left = last[at.upperBound...].dropLast().replacingOccurrences(of: " with the same grep", with: "").components(separatedBy: ", then ") + left
                    r.removeLast()
                }
                got += r
            }
            return (got, calls)
        }
        l = body(batch, path: "events[*].event_type")
        ok(answered(l).count == 30 && answered(l)[12] == "[12]: \"type 12\"" && answered(l)[3] == "[3]: (not there)" && l[0].contains("(events[*].event_type, 29 values, events is a list of 30, of "), "a path with [*] answers each element on a line, with its index, and says which has nothing there", l)
        ok(answered(body(batch, path: "events[10:12].event_properties.n")) == ["[10]: 10", "[11]: 11"] && answered(body(batch, path: "events[28:].event_type")).count == 2 && answered(body(batch, path: "events[:2].event_type")).count == 2 && answered(body(batch, path: "events[29:90].event_type")) == ["[29]: \"type 29\""], "... with a slice some of them")
        ok(answered(body(batch, path: "events[3:5]")).first == "[3]: {\"session_id\":7}" && answered(body("[[1,2],[3]]", path: "$[*]")) == ["[0]: [1,2]", "[1]: [3]"] && answered(body("[[1,2],[3]]", path: "[*][*]")) == ["[0][0]: 1", "[0][1]: 2", "[1][0]: 3"], "... the elements themselves, of a list at the top, and of lists in lists")
        ok(answered(body(batch, path: "events[2:4].tags[*].id")) == ["[2][0]: \"a2\"", "[2][1]: \"b2\"", "[3]: (not there)"] && answered(body(#"{"a":[{"b":[1]},{"b":[]},{"b":{}}]}"#, path: "a[*].b[*]")) == ["[0][0]: 1", "[1]: (a.1.b is a list of 0)", "[2]: (a.2.b is an object, not a list)"], "... with what an element without a list has instead", answered(body(batch, path: "events[2:4].tags[*].id")))
        l = body(batch, path: "events[*].event_properties")
        ok(l[1].count < NetworkBody.limit + 100 && answered(l).dropLast().allSatisfy { $0.hasSuffix("}") || $0.hasSuffix("(not there)") } && answered(l).last == "… (17 more lines: path events[13:].event_properties)", "past 8 KB it ends at a whole element and names the path that goes on", [l[0], answered(l).last ?? ""])
        let read = all("events[*].event_properties", batch)
        ok(read.calls == 3 && read.rows.count == 30 && read.rows.last?.hasPrefix("[29]: {\"n\":29,") == true && all("events[1:20].event_properties", batch).rows == Array(read.rows[1..<20]), "... so 20 KB is three calls, and a slice goes on to its own end", ["\(read.calls) \(read.rows.count)"])
        func array(_ items: [String]) -> String { "[" + items.joined(separator: ",") + "]" }
        func value(_ s: String, _ length: Int) -> String { "{\"v\":\"\(s)\(filler.prefix(length))\"}" }
        let nested = array((0..<6).map { i in array((0..<(i == 2 ? 30 : 5)).map { value(String($0), 500) }) })
        let inner = all("[*][*].v", nested).rows.map { $0.prefix { $0 != ":" } }
        ok(inner.count == 55 && Set(inner).count == 55 && inner.first == "[0][0]" && inner.last == "[5][4]" && answered(body(nested, path: "[2:][*].v")).last?.hasSuffix("path [2][15:].v, then [3:][*].v)") == true, "... in lists in lists too, each element once", [answered(body(nested, path: "[2:][*].v")).last ?? ""])
        let large = #"{"a":[{"v":"\#(filler)"},{"v":[\#((0..<3000).map(String.init).joined(separator: ","))]},{"v":1}]}"#
        l = body(large, path: "a[*].v")
        ok(l[1].contains("more characters of a[0].v: grep with a[0].v") && l[1].hasSuffix("… (2 more lines: path a[1:].v)") && body(large, path: "a[1:].v")[1].contains("path a[1].v[*] answers") && body(large, path: "a[1:].v")[1].hasSuffix("path a[2:].v)") && answered(body(large, path: "a[2:].v")) == ["[2]: 1"], "... and one longer than the answer is its beginning, and is gone past", [String(l[1].suffix(200))])
        ok(body(batch)[1].hasSuffix("more characters: path events[*] answers that list an element a line)") && body(batch, path: "events")[1].hasSuffix(": path events[*] answers that list an element a line)"), "a body or a list that is cut says how to read it", [String(body(batch)[1].suffix(100))])
        l = body(batch, path: "events[*].event_properties", grep: "\"N\":2")
        ok(l[0].contains("11 of 30 lines contain") && answered(l)[0].hasPrefix("[2]: {\"n\":2,") && answered(l).last?.hasPrefix("[29]: ") == true && answered(l).allSatisfy { $0.count < 400 }, "grep in it keeps the index, of a long element too", answered(l))
        ok(body(batch, path: "events[*].event_type", grep: "[1").count == 1 && answered(body(batch, path: "events[*].event_type", grep: "type 4", context: 1)) == ["[3]: (not there)", "[4]: \"type 4\"", "[5]: \"type 5\""], "... does not look in the indices, and takes a context")
        let found = all("events[*].event_properties", batch, grep: "xxx")
        ok(found.calls > 1 && found.rows.filter { $0.hasPrefix("[") }.count == 29, "... and goes on past 8 KB", ["\(found.calls) \(found.rows.count)"])
        let sparse = array((0..<60).map { value(($0 % 5 == 4 ? "needle" : "other") + String($0), 380) })
        let around = all("[*].v", sparse, grep: "needle", context: 1)
        ok(around.calls == 2 && Set(around.rows.filter { $0.hasPrefix("[") }).count == 35 && around.rows.filter { $0.contains("needle") }.count == 12, "... every match with the lines around it, wherever the answer ends", ["\(around.calls)"] + around.rows.map { String($0.prefix(20)) })
        let pair = #"{"a":["short","needle\#(filler)needle"]}"#
        ok(body(pair, path: "a[*]", grep: "needle", context: 1, chars: 4000)[1].hasPrefix("[0]: \"short\"\n[1]: \"needle") && answered(body(pair, path: "a[*]", grep: "needle")).count == 1, "... a match that is too long too, and one with several places is one line", answered(body(pair, path: "a[*]", grep: "needle")))
        ok(body(batch, path: "events[-5:]")[0].hasSuffix("(a slice is [10:20], [10:] or [:20])") && body(large, path: "a[*]v")[1].contains("grep with a[0].v"), "a slice that is none is said to be")
        ok(answered(body(#"{"a[*]":1,"b":{"c[0:2]":2,"d":[{"e[0]":3}]}}"#, path: "a[*]")) == ["1"] && answered(body(#"{"b":{"c[0:2]":2}}"#, path: "b.c[0:2]")) == ["2"] && answered(body(#"{"d":[{"e[0]":3},{"f.g":4}]}"#, path: "d[*].e[0]")).first == "[0]: 3" && answered(body(#"{"d":[{"f.g":4}]}"#, path: "d[*].f.g")) == ["[0]: 4"], "keys with brackets or dots of their own are found")
        ok(body(batch, path: "events[*].none")[0].hasSuffix("nothing at events[*].none: events.0 has event_properties, event_type, tags") && body(batch, path: "events[30:]")[0].hasSuffix("events is a list of 30 (0 to 29)") && body(batch, path: "api_key[*]")[0].hasSuffix("api_key is a single value, not a list") && body(batch, path: "none[*].x")[0].hasSuffix("the top has api_key, events") && body(batch, path: "events[99999999999999999999:]").count == 1, "a list that is not there says what is", body(batch, path: "events[*].none"))
        // ... of a body the engine cut.
        l = body(cutList, cut: true, path: "data[*].token")
        ok(answered(l).count == 41 && answered(l)[40] == "[40]: \"t4… (cut by the engine)\" (only what is before the cut)" && l[0].contains("data is a list of at least 41, only what is before the cut, of ") && l[0].contains("at data.40.token"), "of a list that was cut, what is kept is answered and said to be that", [l[0], answered(l).last ?? ""])
        ok(body(cutList, cut: true, path: "data[0:41].id")[0].contains("data is a list of at least 41, whole, of ") && body(cutList, cut: true, path: "data[0:42].id")[0].contains("only what is before"), "... but a slice that ends before the cut is whole")
        l = body(cutList, cut: true, path: "data[39:].at.start")
        ok(answered(l) == ["[39]: \"039\"", "[40]: (data.40 has id, token, and what is past the engine's cut is not known)"] && l[0].contains("only what is before"), "... a field the last element has not is not said to be missing", l)
        ok(body(cutList, cut: true, path: "data[50:]")[0].hasSuffix("data is a list of at least 41 (0 to 40), and what is past the engine's cut is not known") && body(cutList, cut: true, path: "data[*].x")[0].hasSuffix("data.0 has at, id, token, and what is past the engine's cut is not known") && body(cutList, cut: true, path: "data[:9].x")[0].hasSuffix("data.0 has at, id, token") && body(cutList, cut: true, path: "data[40].token[*]")[0].hasSuffix("the engine's cut is in data.40.token"), "... nor an element", body(cutList, cut: true, path: "data[*].x"))
        ok(body(cutList, cut: true, path: "meta.none[*]")[0].hasSuffix("meta has n") && body(cutList, cut: true, path: "meta.n[*]")[0].hasSuffix("not a list") && answered(body(#"{"d":[{"i":{"y":1}},{"i":{"x":2},"t":"x"#, cut: true, path: "d[:2].i.y")) == ["[0]: 1", "[1]: (not there)"], "... but what is missing in a whole object is")
        // Filters, the fields kept of each element and the first so many (#193), in a list too long to read whole.
        func plan(_ i: Int) -> String {
            #"{"id":\#(i),"status":"\#(i % 3 == 0 ? "PRE_START" : "LIVE")","start":"2026-12-02T\#(10 + i):00:00Z","done":\#(i % 2 == 0),"#
                + (i == 5 ? #""note":null,"# : i == 7 ? #""note":"a]b","# : "") + #""about":"\#(filler.prefix(1100))"}"#
        }
        let plans = #"{"data":["# + (0..<12).map(plan).joined(separator: ",") + "]}"
        l = body(plans, path: "data[?status=='PRE_START'].{id,status,start}")
        ok(answered(l) == ["[0]: {\"id\":0,\"status\":\"PRE_START\",\"start\":\"2026-12-02T10:00:00Z\"}", "[3]: {\"id\":3,\"status\":\"PRE_START\",\"start\":\"2026-12-02T13:00:00Z\"}", "[6]: {\"id\":6,\"status\":\"PRE_START\",\"start\":\"2026-12-02T16:00:00Z\"}", "[9]: {\"id\":9,\"status\":\"PRE_START\",\"start\":\"2026-12-02T19:00:00Z\"}"]
            && l[0].contains("4 values, data is a list of 12, 4 of them kept by ?status=='PRE_START', of "), "a filter keeps the elements that match, and .{} the fields asked for, in their order", l)
        func ids(_ path: String) -> [String] { answered(body(plans, path: path)).map { String($0.prefix { $0 != ":" }) } }
        ok(ids("data[?status=='PRE_START' && start>'2026-12-02T14'].id") == ["[6]", "[9]"] && ids("data[?id>=10].id") == ["[10]", "[11]"] && ids("data[?id<1.5].id") == ["[0]", "[1]"]
            && ids("data[?done==false && id!=1].id") == ["[3]", "[5]", "[7]", "[9]", "[11]"] && ids(#"data[?status!="LIVE"].id"#) == ["[0]", "[3]", "[6]", "[9]"],
           "... with ==, !=, <, >, <=, >=, && and numbers, strings and true or false", ids("data[?status=='PRE_START' && start>'2026-12-02T14'].id"))
        ok(ids("data[?note==null].id").count == 11 && ids("data[?note!=null].id") == ["[7]"] && ids("data[?note=='a]b'].id") == ["[7]"] && ids("data[?id>'3'].id").isEmpty && ids("data[?@!=null].id").count == 12 && answered(body(#"{"a":[{"t":["red"]},{"t":["blue"]}]}"#, path: "a[?t[0]=='blue'].t")) == ["[1]: [\"blue\"]"],
           "... a key an element has not is null, a string may have ] in it, a key an index, and a number is not compared with a string", ids("data[?note==null].id"))
        ok(ids("data[5:?status=='PRE_START'].id") == ["[6]", "[9]"] && body(plans, path: "data[5:?status=='PRE_START'].id")[0].contains("2 of the 7 in 5:12 kept by") && answered(body(#"[[{"id":4}],[{"id":5},{"id":4}]]"#, path: "[*][?id==4].id")) == ["[0][0]: 4", "[1][1]: 4"], "... after a slice, and in a list in a list")
        l = body(plans, path: "data[?status=='DONE']")
        ok(l.count == 1 && l[0].hasSuffix("nothing at data[?status=='DONE']: data is a list of 12, 0 of them kept by ?status=='DONE'") && body(#"{"a":[{"b":[1]}]}"#, path: "a[*].b[?@>5]")[0].hasSuffix("a is a list of 1, and the filter kept no element of the lists in them"), "a filter that keeps none says so", l)
        ok(body(plans, path: "data[?status=]")[0].contains("?status= is not a filter: a filter is") && body(plans, path: "data[?status=='x' && ]")[0].contains("not a filter") && body(plans, path: "data[*].{id,}")[0].contains("is not a list of fields")
            && body(plans, path: "data.{id}")[0].contains("(fields are kept of each element of a list"), "... and one that is not written as one says how it is", body(plans, path: "data[?status=]"))
        ok(answered(body(plans, path: "data[:2].{id,none,about.x}")) == ["[0]: {\"id\":0} (not there: none, about.x)", "[1]: {\"id\":1} (not there: none, about.x)"] && answered(body(#"{"a":[1,{"b":{"c":2}}]}"#, path: "a[*].{b.c}")) == ["[0]: (a.0 is a single value, not an object)", "[1]: {\"b.c\":2}"], "fields an element has not are said, and dotted ones are found")
        l = body(plans, path: "data[?status=='LIVE'].id", first: 3)
        ok(answered(l) == ["[1]: 1", "[2]: 2", "[4]: 4", "… (5 more lines: path data[5:?status=='LIVE'].id with the same first)"] && answered(body(plans, path: "data[5:?status=='LIVE'].id", first: 3)).last == "… (2 more lines: path data[10:?status=='LIVE'].id with the same first)", "first answers that many, and names the path to the next", l)
        l = body(plans, path: "data[*]", grep: "PRE_START", first: 1)
        ok(answered(l).count == 2 && answered(l)[0].hasPrefix("[0]: ") && answered(l)[1] == "… (3 more matching lines: path data[3:] with the same grep and first)" && body(plans, path: "data", first: 1)[0].hasSuffix("first goes with a path through a list: [*], a slice or a filter"), "... of the matches with grep, and only with a list", l)
        let unread = all("data[?status=='LIVE']", plans)
        ok(unread.calls == 2 && unread.rows.count == 8 && unread.rows.last?.hasPrefix("[11]: {") == true, "a filtered list past 8 KB goes on with the filter", ["\(unread.calls) \(unread.rows.count)"])
        l = body(cutList, cut: true, path: "data[?id>37].token")
        ok(answered(l) == ["[38]: \"t38\"", "[39]: \"t39\"", "[40]: \"t4… (cut by the engine)\" (only what is before the cut)"] && l[0].contains("3 of them kept by ?id>37, only what is before the cut"), "of a body the engine cut, the filter reads what it kept", l)
        ok(answered(body(cutList, cut: true, path: "data[38:?token!='t0'].id")) == ["[38]: 38", "[39]: 39", "[40]: (whether it is kept is past the engine's cut)"] && answered(body(cutList, cut: true, path: "data[38:?at.start>'0'].id")).last == "[40]: (whether it is kept is past the engine's cut)", "... and does not keep or leave out what the cut decides", answered(body(cutList, cut: true, path: "data[38:?token!='t0'].id")))
        ok(answered(body(#"{"a":["x","y","t4"#, cut: true, path: "a[?@!='t40']")) == ["[0]: \"x\"", "[1]: \"y\"", "[2]: (whether it is kept is past the engine's cut)"] && body(#"{"a":[{"b":"\#(filler)"}]}"#, path: "a[*].{b}")[1].contains("more characters of a[0]: grep with a[0], or"), "... of the element itself too, and an element too long names its path", answered(body(#"{"a":["x","y","t4"#, cut: true, path: "a[?@!='t40']")))
        ok(answered(body(cutList, cut: true, path: "data[39:].{id,token,at.start}")) == ["[39]: {\"id\":39,\"token\":\"t39\",\"at.start\":\"039\"}", "[40]: {\"id\":40,\"token\":\"t4… (cut by the engine)\"} (past the engine's cut: at.start) (only what is before the cut)"], "... and fields past the cut are said to be", answered(body(cutList, cut: true, path: "data[39:].{id,token,at.start}")))
        let accented = Data("caf\u{e9}".utf8).dropLast()
        ok(NetworkBody(data: Data(accented), cut: true, type: nil).lines("b").last == "caf", "a body cut inside a character is still text")
        l = NetworkBody(data: Data([0xff, 0xd8, 0, 1]), cut: false, type: "image/jpeg").lines("response body", .init(grep: "a"))
        ok(l == ["response body: 4 B of binary (image/jpeg), in which path and grep find nothing"], "binary is said to be binary", l)
        // The exchanges the engine has let go (#169): the first rows, up to a boundary found with few questions.
        func event(_ id: Int, resp: Int = 21, error: String? = nil) -> NetEvent {
            var j: [String: Any] = ["id": id, "method": "POST", "url": "https://h/v1/import", "status": error == nil ? 200 : 0, "ms": 63, "reqBytes": 2048, "respBytes": resp]
            if let error { j["error"] = error } else { j["type"] = "application/json" }
            return NetEvent(json: j, received: Date())!
        }
        // As the engine's stream sent them: 8 before 7, which compared by id would be on the wrong side.
        let order = Array(1...6) + [8, 7] + Array(9...300)
        var most = 0
        let wrongs = (0...300).filter { dropped in
            let left = Set(order.suffix(300 - dropped))
            var asked = 0
            let found = NetworkKept.gone(order, known: 0) { asked += 1; return left.contains($0) }
            most = max(most, asked)
            return found != (dropped, true)
        }
        ok(wrongs.isEmpty && most <= 10, "which of 300 exchanges are dropped is found, wherever the boundary is, with at most ten questions", ["\(wrongs.prefix(5))", "\(most)"])
        var asked: [Int] = []
        ok(NetworkKept.gone(order, known: 0) { asked.append($0); return true } == (0, true) && asked == [1], "... with one where none is", ["\(asked)"])
        asked = []
        ok(NetworkKept.gone(order, known: 7) { asked.append($0); return true } == (7, true) && asked == [7] && NetworkKept.gone(order, known: 300) { asked.append($0); return true } == (300, true) && asked == [7], "... none of it about those found dropped before", ["\(asked)"])
        asked = []
        ok(NetworkKept.gone(order, known: 0) { asked.append($0); return nil } == (0, false) && asked == [1] && NetworkKept.gone(order, known: 0) { $0 == 1 ? false : nil } == (1, false) && NetworkKept.gone([], known: 0, has: { _ in false }) == (0, true), "no answer ends it, with only what is certain, and is said", ["\(asked)"])
        ok(NetworkKept.has("error: no exchange 44 (only recent exchanges are kept: at most 300, fewer when their bodies are large)", id: 44) == false && NetworkKept.has(#"{"id":44}"#, id: 44) == true, "the engine's no exchange means dropped")
        ok(["error: the simulator has gone", "error: no answer within 5 s", "error: the network inspector is off", "error: no exchange 440 (x)", "", "error"].allSatisfy { NetworkKept.has($0, id: 44) == nil }, "... and no other error does")
        ok(NetworkKept.row(event(44), gone: true) == "#44 POST 200 63 ms 21 B (dropped) https://h/v1/import" && NetworkKept.row(event(44), gone: false) == "#44 POST 200 63 ms 21 B https://h/v1/import", "a dropped exchange is marked in the list", [NetworkKept.row(event(44), gone: true)])
        l = NetworkKept.dropped(event(44))
        ok(l.count == 4 && l[0] == "#44 POST https://h/v1/import" && l[1] == "status 200 in 63 ms" && l[2] == "request body 2.0 KB, response body 21 B (application/json)" && l[3].hasPrefix("dropped: its headers and bodies are gone"), "asked for, it is answered from its row", l)
        l = NetworkKept.dropped(event(45, resp: -1, error: "timeout"))
        ok(l[1].hasPrefix("status failed") && l[2] == "error: timeout" && l[3].hasSuffix("response body of unknown size"), "... a failed one too", l)
        let activity = Activity()
        (1...2000).forEach { activity.add(event($0)) }
        activity.setGone(event(500)); activity.setGone(event(30))
        let arrived = activity.requests
        ok(activity.gone(of: arrived) == 500 && activity.gone(of: arrived.filter { $0.id % 100 == 0 }) == 5, "what was found dropped is remembered, and covers the older ones", ["\(activity.gone(of: arrived))"])
        (2001...2400).forEach { activity.add(event($0)) }
        ok(activity.gone(of: activity.requests) == 100 && activity.requests.first?.id == 401, "... also as the list lets its oldest rows go", ["\(activity.gone(of: activity.requests))"])
        (2401...2600).forEach { activity.add(event($0)) }
        ok(activity.gone(of: activity.requests) == 0, "... to the last of them")
        // An app that restarts its own process: its next engine counts its exchanges from 1 again (#177).
        let again = Activity()
        (1...3).forEach { again.add(event($0), engine: 0) }
        again.engineRestarted()
        again.add(event(9), engine: 0); again.add(event(1), engine: 1); again.add(event(2), engine: 1)
        ok(again.requests.map(\.id) == [1, 2, 3, 4, 5], "a restarted engine's exchanges are numbered on, and what the old one's stream still held is left out", ["\(again.requests.map(\.id))"])
        ok(again.gone(of: again.requests) == 3 && again.engineID(of: 3) == nil && again.engineID(of: 4) == 1 && again.engineID(of: 5) == 2, "... the old engine's are dropped, and the new one's asked for by its numbers")
        ok(body("").isEmpty && body("", path: "a") == ["response body: none"], "no body is nothing, or said when a part is asked for", body("", path: "a"))
    }
}
