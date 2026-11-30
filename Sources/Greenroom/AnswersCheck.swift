import Foundation

/// `Greenroom --answers-check` (and part of `--connect-check`): how much an action answers of what changed on screen
/// (ScreenTree.Change) and which part of a body the network tool answers (NetworkBody), from made-up screens and
/// bodies. No window, no engine, no state.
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
        func node(_ label: String, _ y: Int, click: Bool = false, field: Bool = false, x: Int = 0) -> ScreenNode {
            ScreenNode(left: x, top: y * 10, right: x + 100, bottom: y * 10 + 8, field: field, click: click, text: label)
        }
        /// A screen of a tab: its own texts and buttons, then the tab bar every tab has.
        func tab(_ name: String, texts: Int, buttons: Int, x: Int) -> [ScreenNode] {
            (0..<texts).map { node("\(name) text \($0)", $0 * 2 + x, x: x) } + (0..<buttons).map { node("\(name) button \($0)", $0 * 2 + 1 + x, click: true, x: x) }
                + ["Home", "Classes", "Profile"].enumerated().map { node($1, 900 + $0, click: true) }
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
        func body(_ s: String, cut: Bool = false, path: String = "", grep: String = "") -> [String] {
            NetworkBody(data: Data(s.utf8), cut: cut, type: nil).lines("response body", .init(path: path, grep: grep))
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
        ok(body(#"{"a": {"b": "#, cut: true, path: "a.b")[0].contains("cut by the engine): not whole") && body(#"{"a": {"b": "#, cut: true, grep: "b").count == 2, "JSON the engine cut cannot be read by path and says so")
        let accented = Data("caf\u{e9}".utf8).dropLast()
        ok(NetworkBody(data: Data(accented), cut: true, type: nil).lines("b").last == "caf", "a body cut inside a character is still text")
        l = NetworkBody(data: Data([0xff, 0xd8, 0, 1]), cut: false, type: "image/jpeg").lines("response body", .init(grep: "a"))
        ok(l == ["response body: 4 B of binary (image/jpeg), in which path and grep find nothing"], "binary is said to be binary", l)
        ok(body("").isEmpty && body("", path: "a") == ["response body: none"], "no body is nothing, or said when a part is asked for", body("", path: "a"))
    }
}
