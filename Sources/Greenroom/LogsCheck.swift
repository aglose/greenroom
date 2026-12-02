import Foundation

/// `Greenroom --logs-check`: what the `logs` tool answers of made-up log lines (LogFilter): a tag, a minimum level, a
/// regex and its capture group, the last hit, and long lines cut unless `full`. No window, no engine, no state.
enum LogsCheck {
    static func run() -> Never {
        var ok = true
        func expect(_ good: Bool, _ what: String, _ got: String = "") {
            if !good { ok = false }
            print("[greenroom] logs: \(good ? "ok  " : "FAIL") \(what)" + (good || got.isEmpty ? "" : " (got: \(got.prefix(300)))"))
        }
        func answer(_ args: [String: Any], _ text: String) -> String {
            do { return try LogFilter(args).answer(text) } catch let f as LogFilter.Failure { return "error: " + f.message } catch { return "error: \(error)" }
        }
        let id1 = "0123456789abcdef0123456789abcdef", id2 = "fedcba9876543210fedcba9876543210"
        let body = String(repeating: "x", count: 5000)
        // The shapes the engine writes, as a simulator's log has them: android.util.Log's lines, the engine's own, a JVM's, a stack trace.
        let log = [
            "I/ActivityTaskManager: START u0 {cmp=com.example/.HomeActivity}",
            "D/OkHttp: --> GET https://api.example.com/remote_config/\(id1)?Activity=1 \(body)",
            "[apksim] broadcast com.example.SET_FLAG: result=7",
            "W/PesReader: Unexpected start code prefix: 1",
            "E/AndroidRuntime: FATAL EXCEPTION: main",
            "\tat com.example.Home.onCreate(Home.java:12)",
            "Nov 28, 2026 10:26:53 AM com.example.Monitor start",
            "INFO: NetworkMonitor started",
            "I/HomeSafeTTFP: Activity resumed in 412 ms",
            "D/OkHttp: --> GET https://api.example.com/remote_v2/\(id2)",
            "V/Choreographer: frame",
        ].joined(separator: "\n")

        // The case that asked for it: a word that is also in network bodies.
        var a = answer(["filter": "Activity"], log)
        expect(a.contains("(a line cut at \(LogFilter.cut) characters") && !a.contains(body) && a.contains("… (+"),
               "a long line is cut at \(LogFilter.cut) characters by default and says by how much", a)
        a = answer(["filter": "Activity", "full": true], log)
        expect(a.contains(body) && !a.contains("cut at"), "full answers the whole line", String(a.suffix(200)))
        a = answer(["match": "remote_.*?/([0-9a-f]{32})", "group": 1, "last": true], log)
        expect(a == id2, "match with group and last answers only the last id, as grep -o would", a)
        a = answer(["match": "remote_.*?/([0-9a-f]{32})", "group": 1], log)
        expect(a == id1 + "\n" + id2, "match with group answers each match on a line of its own", a)
        a = answer(["match": "remote_[a-z0-9]+", "group": 0], log)
        expect(a == "remote_config\nremote_v2", "group 0 answers the whole match", a)
        a = answer(["match": "^I/.*Activity"], log)
        expect(a.split(separator: "\n").count == 2 && a.hasPrefix("I/ActivityTaskManager") && a.hasSuffix("412 ms"),
               "match without group answers the lines it found in", a)
        a = answer(["match": "(?i)fatal exception"], log)
        expect(a == "E/AndroidRuntime: FATAL EXCEPTION: main", "(?i) makes a match in any case", a)

        a = answer(["tag": "OkHttp", "match": "remote_v2"], log)
        expect(a == "D/OkHttp: --> GET https://api.example.com/remote_v2/\(id2)", "tag and match keep the lines that have both", a)
        a = answer(["tag": "PesReader"], log)
        expect(a == "W/PesReader: Unexpected start code prefix: 1", "tag keeps one tag's lines", a)
        a = answer(["tag": "Pes"], log)
        expect(a == "no new log lines that match", "a tag is matched whole, not as a part", a)
        a = answer(["level": "W"], log)
        expect(a == "W/PesReader: Unexpected start code prefix: 1\nE/AndroidRuntime: FATAL EXCEPTION: main\n\tat com.example.Home.onCreate(Home.java:12)",
               "level W keeps warnings and errors, a stack trace with its line, and no line of the engine's own", a)
        a = answer(["level": "error"], log)
        expect(a.hasPrefix("E/AndroidRuntime") && a.split(separator: "\n").count == 2, "a level may be its word", a)
        a = answer(["tag": "AndroidRuntime"], log)
        expect(a.hasSuffix("Home.java:12)"), "a stack trace's lines go with their tag", a)

        a = answer(["tag": "AndroidRuntime", "last": true], log)
        expect(a == "E/AndroidRuntime: FATAL EXCEPTION: main\n\tat com.example.Home.onCreate(Home.java:12)", "last answers the last line with its stack trace", a)
        a = answer(["level": "all"], log)
        expect(a.hasPrefix("error: level is one of"), "a word that only starts as a level does is an error, not that level", a)
        a = answer(["match": "remote_v2/(x*)", "group": 1], log)
        expect(a == "no new log lines that match", "an empty match is left out, as grep -o does", a)

        // A hit deep in a long line is kept in view, after the line's start.
        let deep = "D/OkHttp: <-- 200 {\"items\":\"" + String(repeating: "y", count: 2000) + "\",\"lastActivity\":\"resumed\"}" + String(repeating: "z", count: 2000)
        a = answer(["filter": "lastactivity"], deep)
        expect(a.contains("D/OkHttp: <-- 200") && a.contains("\"lastActivity\":\"resumed\"") && a.contains("… (+") && a.count < LogFilter.cut + 200,
               "a line kept by filter is cut around what it found, after its start", a)
        a = answer(["match": "last[A-Z]\\w+"], deep)
        expect(a.contains("lastActivity") && a.count < LogFilter.cut + 200, "... and by match", a)

        // A pattern that backtracks without end on a long line is stopped, not left to hold the simulator.
        let started = Date()
        a = answer(["match": "(a+)+$"], "D/Body: " + String(repeating: "a", count: 40) + "!\nI/Next: aaa")
        let took = Date().timeIntervalSince(started)
        expect(took < LogFilter.budget + 1.5 && a.hasPrefix("(match took over"), "a pattern that backtracks without end is stopped in about \(Int(LogFilter.budget)) s (\(String(format: "%.1f", took)) s) and says so", a)

        a = answer(["lines": 2], log)
        expect(a.hasPrefix("(9 earlier lines left out)\n") && a.hasSuffix("V/Choreographer: frame"), "lines keeps the latest and says how many were left out", a)
        a = answer(["filter": "nothing like this"], log)
        expect(a == "no new log lines that match", "nothing that matches says so", a)
        expect(answer([:], "") == "no new log lines", "nothing new says so")

        a = answer(["match": "remote_(["], log)
        expect(a.hasPrefix("error: match is not a regular expression"), "a pattern that is not one is an error", a)
        a = answer(["match": "remote_", "group": 1], log)
        expect(a.hasPrefix("error: group 1: match has 0 capture groups"), "a group the pattern does not have is an error", a)
        a = answer(["group": 1], log)
        expect(a == "error: group needs match", "group without match is an error", a)
        a = answer(["level": "loud"], log)
        expect(a.hasPrefix("error: level is one of"), "a level that is not one is an error", a)

        print("logs check: " + (ok ? "PASS" : "FAIL"))
        exit(ok ? 0 : 1)
    }
}
