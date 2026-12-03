import Foundation

/// The agent's debugging tools: what the Network, Diagnostics, Device and Inspector panes show, the developer hooks
/// (adb, a debugger, HAR traffic), the flight recorder and its replays, instrumentation tests and screenshot tests.
/// Each answers in compact text, as the driving tools do (AgentTools.swift).
extension AgentTools {
    typealias Tool = (name: String, description: String, schema: [String: Any])

    static let debugTools: [Tool] = [
        ("network", "The app's HTTP traffic as the Network pane shows it, newest last: #id METHOD STATUS ms size url (mocked when a rule "
            + "answered; (dropped): the engine no longer has its headers and bodies, as it keeps only recent exchanges). "
            + "filter keeps requests whose address, method or status contains it; failed keeps failures. With id: that "
            + "exchange's headers and bodies (credentials such as Authorization and Cookie are shown as ••••, bodies cut at 8 KB). "
            + "path answers one value of the JSON bodies, or with [*] or a slice one line an element (cut, it names the path that goes on); "
            + "[?status=='X'] keeps the elements that match (==, !=, <, >, <=, >= with a string, number, true, false or null; && joins), "
            + "a path ending .{id,status} keeps those fields of each, and first the first N lines; "
            + "grep the lines of the bodies that contain a text; both look before the cut, and "
            + "with either headers are left out unless headers is true. context answers the lines around each too. Of a body over "
            + "256 KB the engine keeps the beginning: path and grep read that, and the answer says what the cut left out.",
         schema(["filter": str, "failed": bool, "limit": ["type": "integer", "description": "newest N (default 40, at most 300)"],
                 "id": ["type": "integer", "description": "one request's #id: its headers and bodies"],
                 "headers": ["type": "boolean", "description": "with id: false leaves the headers out"],
                 "path": ["type": "string", "description": "with id: a value in the JSON bodies, such as data.items[0].name, or of each element: items[*].name, items[10:20], items[?status=='DONE' && n>3].{id,start}"],
                 "first": ["type": "integer", "description": "with a path through a list: only the first N lines (elements, or with grep matches)"],
                 "grep": ["type": "string", "description": "with id: only the body lines (within path, if given) containing this"],
                 "context": ["type": "integer", "description": "with grep: lines before and after each (default 0, at most \(NetworkBody.mostContext))"],
                 "context_chars": ["type": "integer", "description": "with grep: characters kept on each side of it in a line over 400 (default 120, at most \(NetworkBody.mostChars))"],
                 "criterion": ["type": "string", "description": "tick this spec criterion from the network check (machine-observed proof)"],
                 "expect_status": ["type": "integer", "description": "with criterion: assert a matching request returned this HTTP status (0 asserts zero failed requests)"],
                 "worktree": worktree])),
        ("network_rule", "Mock, patch, fail or slow the app's requests (the Network pane's rules). action list (default), add, remove "
            + "or clear. add: method (GET, POST...), pattern (the address, * matches anything: https://api.example.com/v1/items*), "
            + "status (an HTTP status answered from Greenroom; 0 lets the server answer, only delayed), body (the answer, or with "
            + "patch a JSON merge patch over the server's answer), content_type, latency_ms. The next matching request gets it; a rule "
            + "that stays at 0 hits while network lists its requests is on a connection no rule reaches (one that is not HTTP, a socket made past the engine), and list says so.",
         schema(["action": ["type": "string", "enum": ["list", "add", "remove", "clear"]],
                 "method": str, "pattern": str, "status": int, "patch": bool, "body": str, "content_type": str, "latency_ms": int,
                 "rule": ["type": "integer", "description": "the rule's id, for remove"]])),
        ("perf", "How the app runs now: frame rate and frame times (p50, p95, share of frames on pace) since the last call, Java heap, "
            + "memory footprint, CPU use over about a second, and the time a cold start took when the engine knows it.",
         schema(["sample_ms": ["type": "integer", "description": "how long CPU use is measured over, 200-5000 ms (default 1000)"]])),
        ("accessibility", "Audits the screen for accessibility: controls with no label, touch targets under 48 dp, and the like. Each "
            + "finding gives its bounds and the nearest node's ref. With criterion, ticks the spec criterion when findings <= max_issues (default 0).",
         schema(["criterion": ["type": "string", "description": "tick this spec criterion from the accessibility audit (machine-observed proof)"],
                 "max_issues": ["type": "integer", "description": "with criterion: pass when findings <= max_issues (default 0)"],
                 "worktree": worktree])),
        ("background", "The app's scheduled background work: jobs, services and alarms. run_job runs a scheduled job now (its number, "
            + "from the list).", schema(["run_job": int])),
        ("clipboard", "The device's clipboard: answers it, or with text puts text on it.", schema(["text": str])),
        ("inspect", "Everything about one node: kind, label, text, hint, description, resource id, bounds, size, where a tap lands, "
            + "the box that takes the tap, and accessibility problems; from the trees its class, state, the path above it, how many nodes "
            + "are under it, and the view's visibility, alpha and transforms when a view has it. With apksim 0.77.0 and later also what `ui node` "
            + "says: a Compose node's composable and call site, its modifiers with their values, the composable's parameters, semantics and "
            + "the calls around it with their counts; a view's layout XML, layout params, padding, text attributes and drawables. By ref or "
            + "text, or by id from tree kind compose (c220, v17) for that alone.", schema(["ref": str, "text": str, "id": str])),
        treeTool,
        recompositionsTool,
        ("devtools", "Developer hooks on a simulator. Each but status and har_list restarts the app with the same options and data. "
            + "action: status (default), adb_on (answers the adb connect command), adb_off, debugger_on (a JDWP port for Android "
            + "Studio's Remote JVM Debug), debugger_off, har_record (record all traffic to a HAR in Greenroom's state folder), "
            + "har_save (write it now), har_stop, har_list (the recorded HARs), har_replay (answer every request from a recorded "
            + "HAR, by name; nothing leaves the Mac).",
         schema(["action": ["type": "string", "enum": ["status", "adb_on", "adb_off", "debugger_on", "debugger_off", "har_record", "har_save", "har_stop", "har_list", "har_replay"]],
                 "name": ["type": "string", "description": "har_replay: a HAR's name from har_list"]])),
        ("recorder", "The flight recorder: it keeps the last while of input, log, network, database and screen of a simulator so a "
            + "problem can be replayed. action status (default), on, off, save (writes it as a recording and answers its name), "
            + "or list (the saved recordings, newest first).",
         schema(["action": ["type": "string", "enum": ["status", "on", "off", "save", "list"]]])),
        ("replay", "Replays a saved recording headless, on its own build or on another APK, and answers whether the app did the same: "
            + "same, diverged (where, and how many pixels), crashed, or cannot replay. Waits up to timeout_s; calling again with the "
            + "same recording joins a replay still running.",
         schema(["recording": ["type": "string", "description": "a recording's name, from recorder list"],
                 "apk": ["type": "string", "description": "path of another build's .apk to replay on (default: the recording's own)"],
                 "timeout_s": ["type": "integer", "description": "10-200 s (default 200; up to 600 when your client shows progress)"],
                 "criterion": ["type": "string", "description": "tick this spec criterion from the replay result (machine-observed proof)"],
                 "phase": ["type": "string", "enum": ["repro", "verify"], "description": "repro records a pre-fix failure on base (Red -> Green)"],
                 "worktree": worktree], required: ["recording"], sim: false)),
        ("tests", "Runs the app's instrumentation tests headless (androidTest APK) and answers passed, failed and ignored, with each "
            + "failure's first stack lines. Without test_apk it answers the last run (still running or not). stop ends a run.",
         schema(["test_apk": ["type": "string", "description": "path of the androidTest .apk"],
                 "app_apk": ["type": "string", "description": "path of the app's .apk (default: this worktree's newest build, else the only running simulator's)"],
                 "filter": ["type": "string", "description": "a class, Class#method or package, as -e class takes it"],
                 "stop": bool, "timeout_s": ["type": "integer", "description": "10-200 s (default 200; up to 600 with progress); the run goes on, and tests without test_apk answers it"],
                 "criterion": ["type": "string", "description": "tick this spec criterion when instrumentation tests pass with 0 failures"],
                 "worktree": worktree], sim: false)),
        ("snapshots", "The screenshot tests the owner set up in Snapshots (a spec of screens and the golden pictures). action status "
            + "(default: the last results), run (capture and compare with the goldens, and wait), record (capture new goldens), or "
            + "accept (make the named results' captures the goldens: ids as status lists them, screen/combo). Accept and record "
            + "write picture files in the repository.",
         schema(["action": ["type": "string", "enum": ["status", "run", "record", "accept"]], "ids": strings,
                 "timeout_s": ["type": "integer", "description": "10-200 s (default 200; up to 600 when your client shows progress)"],
                 "criterion": ["type": "string", "description": "tick this spec criterion when all snapshot comparisons match"],
                 "worktree": worktree], sim: false)),
    ]

    /// Runs a debugging tool; nil when `name` is not one.
    func debugCall(_ name: String, _ args: [String: Any], _ connection: Connection) throws -> [[String: Any]]? {
        func withProof(_ out: String, proof: String, passed: Bool, why: String?) -> [[String: Any]] {
            guard let extra = noteToolProof(proof: proof, passed: passed, summary: "\(passed ? "PASS" : "FAIL") | \(proof)", why: why, args: args, connection: connection) else {
                return text(out)
            }
            return text(out + "\n" + extra)
        }
        switch name {
        case "network":
            let out = try network(args)
            guard args["criterion"] != nil else { return text(out) }
            // From the requests themselves: the rows' words ("45 ms", "200 B") matched the status codes looked for.
            let rows = try sim(args).activity.requests.filter { networkMatches($0, args) }
            let expectStatus = args["expect_status"] as? Int
            let passed: Bool
            let why: String?
            if expectStatus == 0 {
                passed = !rows.contains(where: \.failed)
                why = passed ? nil : "failed network request observed"
            } else if let code = expectStatus {
                passed = rows.contains { $0.status == code }
                why = passed ? nil : "no matching request returned HTTP \(code)"
            } else {
                let has2xx = rows.contains { (200...299).contains($0.status) }
                passed = has2xx && !rows.contains(where: \.failed)
                why = passed ? nil : (rows.isEmpty ? "no matching network requests" : "network request failed or non-2xx")
            }
            return withProof(out, proof: "network", passed: passed, why: why)
        case "network_rule": return text(try networkRule(args))
        case "perf": return text(try perf(args))
        case "accessibility":
            let out = try accessibility(args)
            guard args["criterion"] != nil else { return text(out) }
            let maxIssues = args["max_issues"] as? Int ?? 0
            let lines = out.split(separator: "\n").filter { !$0.isEmpty }
            let findings = out.lowercased().contains("no accessibility") ? 0 : max(0, lines.count - 1)
            let passed = findings <= maxIssues
            return withProof(out, proof: "accessibility", passed: passed, why: passed ? nil : "\(findings) accessibility finding(s) (limit \(maxIssues))")
        case "background": return text(try background(args))
        case "clipboard": return text(try clipboard(args))
        case "inspect": return text(try inspect(args))
        case "tree": return text(try tree(args))
        case "recompositions": return text(try recompositions(args))
        case "devtools": return text(try devtools(args))
        case "recorder": return text(try recorder(args))
        case "replay":
            var outcome: ReplayOutcome?
            let out = try replay(args, outcome: &outcome)
            guard args["criterion"] != nil else { return text(out) }
            // A replay still running proves nothing yet: it is ticked when an answer has its outcome.
            guard let outcome else { return text(out + "\ncriterion: not ticked while the replay runs") }
            return withProof(out, proof: "replay", passed: outcome.isSame, why: outcome.isSame ? nil : String(out.prefix(160)))
        case "tests":
            let out = try tests(args, connection)
            guard args["criterion"] != nil else { return text(out) }
            // From the run: one still going, stopped, or that ran no test proves nothing, though its line says "0 failed".
            let verdict: (passed: Bool, why: String?)? = DispatchQueue.main.sync {
                guard let run = Self.lastTests, case .finished(_, let stopped) = run.state else { return nil }
                if stopped { return (false, "the test run was stopped") }
                if run.failed > 0 { return (false, "\(run.failed) instrumentation test\(run.failed == 1 ? "" : "s") failed") }
                if run.passed == 0 { return (false, "no tests ran") }
                return (true, nil)
            }
            guard let verdict else { return text(out + "\ncriterion: not ticked while the tests run") }
            return withProof(out, proof: "tests", passed: verdict.passed, why: verdict.why)
        case "snapshots":
            let out = try snapshots(args, connection)
            guard args["criterion"] != nil, let wb = workbench else { return text(out) }
            // From the results: words such as a screen's name ("error-dialog") failed a run that matched, and "still
            // running" or "no spec" passed one that proved nothing.
            let kinds: [SnapshotResult.Kind]? = DispatchQueue.main.sync {
                let review = wb.snapshotReview
                guard review.run?.isRunning != true, !review.results.isEmpty else { return nil }
                return review.results.map(\.kind)
            }
            guard let kinds else { return text(out + "\ncriterion: not ticked: no finished comparison") }
            let bad = kinds.filter { $0 == .different || $0 == .error || $0 == .new }.count
            return withProof(out, proof: "snapshots", passed: bad == 0, why: bad == 0 ? nil : "\(bad) screenshot\(bad == 1 ? "" : "s") differ, are new or failed")
        default: return nil
        }
    }

    // MARK: Network

    /// Header names whose values are credentials: never answered.
    static let secretHeaders: Set<String> = ["authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key", "x-auth-token", "x-csrf-token", "x-xsrf-token"]

    static func isSecretHeader(_ name: String) -> Bool {
        let n = name.lowercased()
        return secretHeaders.contains(n) || n.contains("token") || n.contains("secret") || n.contains("password") || n.contains("api-key") || n.contains("apikey")
    }

    static func bytes(_ n: Int) -> String {
        n < 1024 ? "\(n) B" : n < 1_048_576 ? String(format: "%.1f KB", Double(n) / 1024) : String(format: "%.1f MB", Double(n) / 1_048_576)
    }

    private func network(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        let part = NetworkBody.Part(path: args["path"] as? String ?? "", grep: args["grep"] as? String ?? "",
                                    context: min(max(args["context"] as? Int ?? 0, 0), NetworkBody.mostContext),
                                    chars: (args["context_chars"] as? Int).map { min(max($0, 0), NetworkBody.mostChars) },
                                    first: args["first"] as? Int)
        if part.grep.isEmpty, part.context > 0 || (part.chars ?? 0) > 0 { throw Failure(message: "context and context_chars go with grep") }
        if let first = part.first, first < 1 { throw Failure(message: "first is how many lines to answer: 1 or more") }
        if part.path.isEmpty, part.first != nil { throw Failure(message: "first goes with a path through a list: items[*], items[10:20] or items[?status=='DONE']") }
        if let id = args["id"] as? Int { return try networkDetail(s, id, args, part) }
        if !part.isEmpty { throw Failure(message: "path and grep go with id: the list takes filter") }
        var all = s.activity.requests
        let total = all.count
        all = all.filter { networkMatches($0, args) }
        let limit = min(max(args["limit"] as? Int ?? 40, 1), 300)
        let shown = Array(all.suffix(limit))
        AgentTools.give(["sim": id(s), "total": total, "matched": all.count, "requests": shown.map(AgentTools.structured)])
        guard !shown.isEmpty else {
            return total == 0 ? "\(id(s)) no requests yet (the app has made none since it started, or it uses no HTTP)" : "\(id(s)) no request of \(total) matches"
        }
        var lines = ["\(id(s)) \(shown.count) of \(total) requests" + (all.count > shown.count ? " (\(all.count - shown.count) earlier matches left out)" : "")]
        // Asked of the rows shown alone, and nothing while requests arrive: a detail can be 0.7 MB. On a connection of
        // its own, for the person's touches not to wait behind them, and for five seconds in all.
        let known = s.activity.gone(of: shown), end = Date().addingTimeInterval(5)
        let (gone, settled) = NetworkKept.gone(shown.map(\.id), known: known) {
            let left = end.timeIntervalSinceNow
            // An earlier engine's numbers are this one's too: those are gone, and nothing is asked of them.
            guard let its = s.activity.engineID(of: $0) else { return false }
            return left > 0 ? NetworkKept.has(s.sendAside("network detail \(its)", timeout: left), id: its) : nil
        }
        if gone > known { s.activity.setGone(shown[gone - 1]) }
        if !settled { lines[0] += " (the engine did not say which of them it has dropped" + (gone > 0 ? ": at least those marked)" : ")") }
        lines += shown.enumerated().map { NetworkKept.row($1, gone: $0 < gone) }
        return lines.joined(separator: "\n")
    }

    /// Whether a request is one the list answers: `filter` (address, status or method) and `failed`.
    private func networkMatches(_ e: NetEvent, _ args: [String: Any]) -> Bool {
        if args["failed"] as? Bool == true, !e.failed { return false }
        guard let f = (args["filter"] as? String)?.trimmingCharacters(in: .whitespaces), !f.isEmpty else { return true }
        return e.url.localizedCaseInsensitiveContains(f) || String(e.status) == f || e.method.localizedCaseInsensitiveContains(f)
    }

    private func networkDetail(_ s: Simulator, _ id: Int, _ args: [String: Any], _ part: NetworkBody.Part) throws -> String {
        guard let e = s.activity.requests.first(where: { $0.id == id }) else { throw Failure(message: "no request #\(id): call network") }
        AgentTools.give(["sim": self.id(s), "total": s.activity.requests.count, "matched": 1, "requests": [AgentTools.structured(e)]])
        // A refusal other than "no exchange" is an error as it was: it does not say the exchange is gone.
        let its = s.activity.engineID(of: id)
        let answer = its.map { s.sendSync("network detail \($0)") } ?? ""
        if its.map({ NetworkKept.has(answer, id: $0) == false }) ?? true {
            s.activity.setGone(e)
            let lines = NetworkKept.dropped(e)
            // A path or grep that could not be looked for is no answer: a script would read these lines as one.
            if !part.isEmpty { throw Failure(message: lines.joined(separator: "\n")) }
            return lines.joined(separator: "\n")
        }
        if answer.hasPrefix("error") { throw Failure(message: "network: \(answer)") }
        guard let d = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any] else { throw Failure(message: "network detail: \(answer.prefix(200))") }
        var lines = NetworkKept.head(e)
        if let err = d["error"] as? String, !err.isEmpty { lines.append("error: \(err)") }
        // Asked for a part of the bodies, the headers are left out unless asked for too.
        let showHeaders = args["headers"] as? Bool ?? part.isEmpty
        func headers(_ key: String, _ title: String) {
            guard showHeaders, let list = d[key] as? [[String]], !list.isEmpty else { return }
            lines.append(title + ":")
            for h in list where h.count == 2 { lines.append("  \(h[0]): \(Self.isSecretHeader(h[0]) ? "••••" : h[1])") }
        }
        func body(_ key: String, cut: String, _ title: String, type: String?) {
            let data = (d[key] as? String).flatMap { Data(base64Encoded: $0) } ?? Data()
            lines += NetworkBody(data: data, cut: d[cut] as? Bool == true, type: type).lines(title, part)
        }
        headers("reqHeaders", "request headers")
        body("reqBody", cut: "reqCut", "request body", type: nil)
        headers("respHeaders", "response headers")
        headers("trailers", "trailers")
        body("respBody", cut: "respCut", "response body", type: e.type)
        return lines.joined(separator: "\n")
    }

    private func networkRule(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        let action = args["action"] as? String ?? "list"
        switch action {
        case "add":
            guard let method = (args["method"] as? String)?.uppercased(), method.range(of: "^[A-Z]{3,10}$", options: .regularExpression) != nil else {
                throw Failure(message: "add needs method: GET, POST, PUT, PATCH, DELETE...")
            }
            guard let pattern = args["pattern"] as? String, !pattern.isEmpty, pattern.count <= 2000, !pattern.contains(where: \.isWhitespace) else {
                throw Failure(message: "add needs pattern: an address with no spaces, * for anything (https://api.example.com/v1/items*)")
            }
            let patch = args["patch"] as? Bool == true
            let status = args["status"] as? Int ?? (patch ? 200 : 0)
            guard patch || status == 0 || (100...599).contains(status) else { throw Failure(message: "status is an HTTP status (100-599), or 0 to delay the server's own answer") }
            let latency = min(max(args["latency_ms"] as? Int ?? 0, 0), 120_000)
            let body = Data((args["body"] as? String ?? "").utf8)
            if patch, (try? JSONSerialization.jsonObject(with: body)) == nil { throw Failure(message: "a patch's body is a JSON merge patch (an object)") }
            if !patch, status == 0, latency == 0 { throw Failure(message: "a rule with status 0 only delays: give latency_ms, or a status to answer with") }
            var type = (args["content_type"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            if type.isEmpty { type = body.isEmpty ? "-" : ((try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed])) != nil ? "application/json" : "text/plain") }
            guard type == "-" || type.range(of: "^[A-Za-z0-9!#$&^_.+-]+/[A-Za-z0-9!#$&^_.+-]+(;[ A-Za-z0-9=._-]*)?$", options: .regularExpression) != nil else {
                throw Failure(message: "content_type is a media type such as application/json")
            }
            let kind = patch ? "patch" : String(status)
            _ = try command(s, "network rule add \(method) \(pattern) \(kind) \(latency) \(type.replacingOccurrences(of: " ", with: "")) \(body.isEmpty ? "-" : body.base64EncodedString())")
            return "rule added: the next \(method) to \(pattern) " + (patch ? "is patched" : status == 0 ? "waits \(latency) ms" : "gets \(status)" + (latency > 0 ? " after \(latency) ms" : ""))
                + " (the app's connections to that host are reopened)\n" + (try ruleList(s))
        case "remove":
            guard let rule = args["rule"] as? Int else { throw Failure(message: "remove needs rule: its id, from list") }
            _ = try command(s, "network rule remove \(rule)")
            return "rule \(rule) removed\n" + (try ruleList(s))
        case "clear":
            _ = try command(s, "network rule clear")
            return "every rule removed: the app's requests reach the network again"
        case "list": return try ruleList(s)
        default: throw Failure(message: "action is list, add, remove or clear")
        }
    }

    private func ruleList(_ s: Simulator) throws -> String {
        let answer = try command(s, "network rule list")
        let list = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [[String: Any]] ?? []
        if list.isEmpty { return "no rules" }
        // What the engine said about connections it could not put a rule on (one that is not HTTP, a socket
        // made past it): their requests are still listed by network, so a rule that stays at 0 hits is explained here.
        let notes = Self.ruleNotes(log: (try? String(contentsOf: s.log, encoding: .utf8)) ?? "")
        let unreached = notes.isEmpty ? "" : "\nno rule reaches these connections, though network lists their requests (the engine says):\n"
            + notes.map { "  " + $0 }.joined(separator: "\n")
        return list.map { r in
            let what: String
            if r["patch"] as? Bool == true { what = "patch" }
            else if r["forward"] != nil { what = "forward" }
            else if let st = r["status"] as? Int, st > 0 { what = "answers \(st)" }
            else { what = "delays" }
            let latency = (r["latencyMs"] as? Int).flatMap { $0 > 0 ? " +\($0) ms" : nil } ?? ""
            return "rule \(r["id"] as? Int ?? 0): \(r["method"] as? String ?? "*") \(r["pattern"] as? String ?? "") \(what)\(latency), \(r["hits"] as? Int ?? 0) hits"
        }.joined(separator: "\n") + unreached
    }

    /// The engine's lines, in a simulator's log, about connections no rule applies to ("network: HOST:80 is not
    /// HTTP/1.1: carried as it is, so no inspector rule applies to it"): each once, the newest six, without the prefix.
    /// Not its line on an HTTP/2 client's tunnel that "no inspector rule concerns": a rule added later reaches that one (0.74.0).
    static func ruleNotes(log: String) -> [String] {
        var out: [String] = []
        for line in log.split(separator: "\n") {
            guard let at = line.range(of: "network: "), line[at.upperBound...].range(of: "no (inspector )?rule[ ,]", options: .regularExpression) != nil,
                  !line.contains("no inspector rule concerns it") else { continue }
            let note = String(line[at.upperBound...].prefix(300))
            if !out.contains(note) { out.append(note) }
        }
        return Array(out.suffix(6))
    }

    // MARK: Diagnostics

    private func perf(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        let wait = Double(min(max(args["sample_ms"] as? Int ?? 1000, 200), 5000)) / 1000
        let first = DiagnosticsPane.parseStats(s.sendSync("stats"))
        let t0 = ProcessInfo.processInfo.systemUptime
        Thread.sleep(forTimeInterval: wait)
        let framesReply = s.sendSync("frames")
        let statsReply = s.sendSync("stats")
        let second = DiagnosticsPane.parseStats(statsReply)
        let elapsed = ProcessInfo.processInfo.systemUptime - t0
        let m = DiagnosticsPane.parseFrames(framesReply)
        var lines = ["\(id(s)) | \(activity(s))"]
        var data: [String: Any] = ["sim": id(s)]
        data["fps"] = m.fps; data["p50_ms"] = m.p50; data["p95_ms"] = m.p95
        data["heap_mb"] = second["heapUsedMb"]; data["footprint_mb"] = second["footprintMb"]
        if let a = first["cpuMs"], let b = second["cpuMs"], elapsed > 0 { data["cpu_percent"] = max(0, (b - a) / (elapsed * 1000) * 100) }
        AgentTools.give(data)
        if let fps = m.fps {
            lines.append(fps > 0 ? String(format: "frames: %.0f fps", fps) + (m.p50.map { String(format: ", p50 %.1f ms", $0) } ?? "")
                + (m.p95.map { String(format: ", p95 %.1f ms", $0) } ?? "") + (m.pace.map { ", \($0) on pace" } ?? "")
                : "frames: none drawn since the last call (the screen is still)")
        }
        if let h = second["heapUsedMb"] { lines.append(String(format: "java heap: %.1f MB", h)) }
        if let f = second["footprintMb"] { lines.append(String(format: "footprint: %.1f MB", f)) }
        if let a = first["cpuMs"], let b = second["cpuMs"], elapsed > 0 {
            lines.append(String(format: "cpu: %.0f%% of one core over %.1f s", max(0, (b - a) / (elapsed * 1000) * 100), elapsed))
        }
        let known: Set<String> = ["heapUsedMb", "footprintMb", "cpuMs"]
        let rest = second.filter { !known.contains($0.key) }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value == $0.value.rounded() ? String(Int($0.value)) : String(format: "%.1f", $0.value))" }
        if !rest.isEmpty { lines.append("engine: " + rest.joined(separator: " ")) }
        if lines.count == 1 { lines.append("the engine gave no figures: \(framesReply.prefix(200)) | \(statsReply.prefix(200))") }
        return lines.joined(separator: "\n")
    }

    private func accessibility(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        let (head, found) = DiagnosticsPane.parseAudit(try command(s, "a11y"))
        guard !found.isEmpty else { return "\(id(s)) \(head) | \(activity(s))" }
        s.tree.update(nodes(s))
        let all = s.tree.nodes
        let lines = found.map { f -> String in
            let r = f.rect
            // The node whose bounds match the finding best: the one it overlaps most.
            let best = all.max { a, b in Self.overlap(a.frame, r) < Self.overlap(b.frame, r) }
            let near = best.flatMap { Self.overlap($0.frame, r) > 0 ? " (\($0.line))" : nil } ?? ""
            return "[\(Int(r.minX)),\(Int(r.minY)),\(Int(r.maxX)),\(Int(r.maxY))] \(f.text)\(near)"
        }
        return (["\(id(s)) \(head) | \(activity(s))"] + lines).joined(separator: "\n")
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }

    private func background(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        var lines: [String] = []
        if let job = args["run_job"] as? Int {
            let answer = try command(s, "jobs run \(job)")
            lines.append("job \(job): \(answer.isEmpty ? "run" : answer)")
            _ = s.sendSync("settle 2500 150", timeout: 10)
        }
        for kind in ["jobs", "services", "alarms"] {
            let items = DiagnosticsPane.items(s.sendSync(kind))
            lines.append("\(kind): " + (items.isEmpty ? "none" : "\(items.count)"))
            lines += items.prefix(30).map { "  " + $0 }
        }
        return lines.joined(separator: "\n")
    }

    private func clipboard(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        if let t = args["text"] as? String {
            guard !t.isEmpty, t.count <= 4000 else { throw Failure(message: "text is 1 to 4000 characters") }
            _ = try command(s, "clipboard set " + t.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " "))
            return "clipboard set (\(t.count) characters)"
        }
        let now = try command(s, "clipboard")
        return now == "(empty)" ? "the clipboard is empty" : "clipboard: " + ScreenNode.quote(now.count > 4000 ? String(now.prefix(4000)) + "…" : now)
    }

    private func inspect(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        if let id = (args["id"] as? String)?.trimmingCharacters(in: .whitespaces), !id.isEmpty {
            if args["ref"] != nil || args["text"] != nil { throw Failure(message: "give id, or ref or text") }
            return "\(self.id(s)) " + (try uiLines(s, id: id)).joined(separator: "\n")
        }
        let n: ScreenNode
        if let ref = args["ref"] as? String {
            n = try resolve(s, ref: ref)
        } else if let t = args["text"] as? String, !t.isEmpty {
            let fresh = nodes(s)
            guard let hit = fresh.first(where: { $0.label == t }) ?? fresh.first(where: { $0.label.localizedCaseInsensitiveContains(t) }) else {
                throw Failure(message: "no node with text \(ScreenNode.quote(t)) on screen: call screen")
            }
            n = hit
        } else {
            throw Failure(message: "inspect needs ref or text")
        }
        s.tree.update(nodes(s))
        let ref = s.tree.nodes.first { $0.left == n.left && $0.top == n.top && $0.right == n.right && $0.bottom == n.bottom && $0.label == n.label }?.ref ?? ""
        let kind = n.field ? (n.password ? "password field" : "text field") : (n.click ? "tappable" : "text")
        var lines = ["\(ref.isEmpty ? "node" : ref) \(kind)"]
        if n.password { lines.append("text: (\(n.text.count) characters, not shown)") }
        else if !n.text.isEmpty { lines.append("text: " + ScreenNode.quote(n.text)) }
        if !n.hint.isEmpty { lines.append("hint: " + ScreenNode.quote(n.hint)) }
        if !n.desc.isEmpty { lines.append("content description: " + ScreenNode.quote(n.desc)) }
        if !n.resourceId.isEmpty { lines.append("resource id: " + n.resourceId) }
        let w = n.right - n.left, h = n.bottom - n.top
        lines.append("bounds: [\(n.left),\(n.top),\(n.right),\(n.bottom)], \(w)x\(h) px")
        let (cx, cy) = n.center
        lines.append("a tap lands at \(cx),\(cy)")
        if let hb = n.hitBox { lines.append("taken by the box [\(hb.left),\(hb.top),\(hb.right),\(hb.bottom)] around it (a row or tab)") }
        var problems: [String] = []
        if (n.click || n.field) && n.label.isEmpty { problems.append("no label for a screen reader") }
        let density = DispatchQueue.main.sync { DevHooks.value("--density", in: s.options).flatMap { Double($0) } } ?? Self.density(of: s)
        let dpW = Double(n.frame.width) / density, dpH = Double(n.frame.height) / density
        if n.click || n.field, min(dpW, dpH) < 48 { problems.append(String(format: "touch target %.0fx%.0f dp, under 48 dp", dpW, dpH)) }
        lines += treeLines(for: n, in: s)
        // The same node in `ui tree`, where the engine has it: modifiers, parameters, calls, layout XML.
        if let uid = uiId(for: n, in: s), let more = try? uiLines(s, id: uid) { lines += more }
        lines.append(problems.isEmpty ? "accessibility: no problem found" : "accessibility: " + problems.joined(separator: "; "))
        return lines.joined(separator: "\n")
    }

    /// The screen's density, from its width (a phone of 1080 px wide is 2.625).
    private static func density(of s: Simulator) -> Double {
        let w = DispatchQueue.main.sync { min(s.deviceSize.width, s.deviceSize.height) }
        return w >= 1400 ? 2 : w >= 1000 ? 2.625 : w >= 700 ? 2 : 1.5
    }

    // MARK: Developer hooks

    /// Relaunches `sim` with `options` (DevHooks: same APK, same data, same place) and waits for the new simulator.
    func relaunch(_ sim: Simulator, options: [String], whileStopped: (() -> Void)? = nil) throws -> Simulator {
        let done = DispatchSemaphore(value: 0)
        var new: Simulator?
        DispatchQueue.main.async {
            DevHooks.shared.relaunch(sim, options: options, then: {
                $0?.agentSession = sim.agentSession   // still the session's, when it runs beside the session's own
                new = $0
                done.signal()
            }, whileStopped: whileStopped)
        }
        guard done.wait(timeout: .now() + 120) == .success, let new else { throw Failure(message: "the simulator did not start again: call simulators") }
        let deadline = Date().addingTimeInterval(60)
        while DispatchQueue.main.sync(execute: { new.state.isComing }), Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        guard DispatchQueue.main.sync(execute: { new.state }) == .running else { throw Failure(message: "the simulator did not start again: \(tail(new, 5))") }
        new.logOffset = 0
        return new
    }

    private static var hars: URL { Engine.shared.engineState.appendingPathComponent("hars", isDirectory: true) }

    /// What a restart's answer adds when the new simulator did not find the old one's data.
    func otherData(_ old: Simulator, _ new: Simulator) -> String {
        Checkpoints.otherData(old, new).map { " | on OTHER data of its slot (\($0.now), not \($0.was)): its files and Settings values are not those it had" } ?? ""
    }

    private func devtools(_ args: [String: Any]) throws -> String {
        let action = args["action"] as? String ?? "status"
        if action == "har_list" {
            // In steps, with their types: as one expression it took the type checker a second of every build.
            func modified(_ f: URL) -> Date { (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
            let found: [URL] = FileManager.default.enumerator(at: Self.hars, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])?.allObjects as? [URL] ?? []
            let files = found.filter { $0.pathExtension == "har" }.sorted { modified($0) > modified($1) }
            if files.isEmpty { return "no HARs recorded (devtools har_record records one)" }
            return files.prefix(30).map { f in
                let size = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { age($0) } ?? ""
                return "\(f.deletingPathExtension().lastPathComponent) \(Self.bytes(size)) \(date)"
            }.joined(separator: "\n")
        }
        let s = try sim(args)
        let opts = DispatchQueue.main.sync { s.options }
        switch action {
        case "status":
            var lines = ["\(id(s)) | \(activity(s))"]
            let adb = DispatchQueue.main.sync { DevHooks.hasADB(s) ? DevHooks.shared.adbPort(of: s) : nil as Int? }
            lines.append(DevHooks.hasADB(s) ? (adb.map { "adb: on, adb connect localhost:\($0)" } ?? "adb: starting") : "adb: off")
            lines.append(DevHooks.debugPort(of: s).map { "debugger: JDWP on localhost:\($0)" } ?? "debugger: off")
            if let har = DevHooks.har(of: s) { lines.append("traffic: \(har.mode == "record" ? "recording to" : "answered from") \(har.file.deletingPathExtension().lastPathComponent)") }
            else { lines.append("traffic: live") }
            if let watch = DispatchQueue.main.sync(execute: { DevHooks.shared.watchLabel }) { lines.append("watching: \(watch)") }
            return lines.joined(separator: "\n")
        case "adb_on":
            var target = s, other = ""
            if !DevHooks.hasADB(s) {
                target = try relaunch(s, options: opts + ["--adb", "auto"])
                other = otherData(s, target)
            }
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if let port = DispatchQueue.main.sync(execute: { DevHooks.shared.adbPort(of: target) }) {
                    return "\(id(target)) adb is on: adb connect localhost:\(port), then adb -s localhost:\(port) shell\(other)"
                }
                Thread.sleep(forTimeInterval: 0.3)
            }
            return "\(id(target)) adb is starting: call devtools status for its port\(other)"
        case "adb_off":
            guard DevHooks.hasADB(s) else { return "\(id(s)) adb is already off" }
            let new = try relaunch(s, options: DevHooks.without(["--adb"], from: opts))
            return "\(id(new)) adb is off\(otherData(s, new))"
        case "debugger_on":
            if let port = DevHooks.debugPort(of: s) { return "\(id(s)) debugger: JDWP on localhost:\(port) (Run > Edit Configurations > Remote JVM Debug)" }
            guard let port = DevHooks.freePort() else { throw Failure(message: "no free port for the debugger") }
            let new = try relaunch(s, options: opts + ["--debug", String(port)])
            return "\(id(new)) debugger: JDWP on localhost:\(port) (Android Studio: Run > Edit Configurations > Remote JVM Debug, host localhost, port \(port)). The app does not wait for it.\(otherData(s, new))"
        case "debugger_off":
            guard DevHooks.debugPort(of: s) != nil else { return "\(id(s)) no debugger is attached" }
            let new = try relaunch(s, options: DevHooks.without(["--debug"], from: opts))
            return "\(id(new)) debugger detached\(otherData(s, new))"
        case "har_record":
            try? FileManager.default.createDirectory(at: Self.hars, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyyMMdd-HHmmss"
            let file = Self.hars.appendingPathComponent("agent-\(stamp.string(from: Date())).har")
            let new = try relaunch(s, options: DevHooks.without(["--network"], from: opts) + ["--network", "record", file.path])
            return "\(id(new)) recording all traffic to \(file.deletingPathExtension().lastPathComponent): it is written on har_save, har_stop, or when the simulator closes\(otherData(s, new))"
        case "har_save":
            guard DevHooks.har(of: s)?.mode == "record" else { throw Failure(message: "this simulator is not recording traffic: devtools har_record first") }
            let answer = try command(s, "network save")
            return "saved \(DevHooks.har(of: s)?.file.deletingPathExtension().lastPathComponent ?? "the HAR")" + (answer.isEmpty || answer == "ok" ? "" : ": \(answer)")
        case "har_stop":
            guard let har = DevHooks.har(of: s) else { return "\(id(s)) its traffic is already live" }
            let new = try relaunch(s, options: DevHooks.without(["--network"], from: opts))
            return "\(id(new)) traffic is live again" + (har.mode == "record" ? "; recorded \(har.file.deletingPathExtension().lastPathComponent)" : "") + otherData(s, new)
        case "har_replay":
            guard let name = args["name"] as? String, name.range(of: "^[A-Za-z0-9._-]{1,120}$", options: .regularExpression) != nil else {
                throw Failure(message: "har_replay needs name: one from devtools har_list")
            }
            let found = (FileManager.default.enumerator(at: Self.hars, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
                .first { $0.pathExtension == "har" && $0.deletingPathExtension().lastPathComponent == name }
            guard let file = found else { throw Failure(message: "no HAR called \(name): call devtools har_list") }
            let new = try relaunch(s, options: DevHooks.without(["--network"], from: opts) + ["--network", "replay", file.path])
            return "\(id(new)) every request is answered from \(name); one the file lacks gets a 599, and nothing leaves this Mac\(otherData(s, new))"
        default:
            throw Failure(message: "action is status, adb_on, adb_off, debugger_on, debugger_off, har_record, har_save, har_stop, har_list or har_replay")
        }
    }

    // MARK: Flight recorder and replay

    private func recordings() -> [Recording] {
        guard let wb = workbench else { return [] }
        let folder = DispatchQueue.main.sync { wb.recordings }
        let done = DispatchSemaphore(value: 0)
        var found: [Recording] = []
        AgentTools.recordingStore.load(from: folder) { found = $0; done.signal() }
        // A list that comes after the wait is over is written on the main thread: it is not read here then.
        guard done.wait(timeout: .now() + 20) == .success else { return [] }
        return found.sorted { $0.date > $1.date }
    }

    static let recordingStore = RecordingStore()

    private func recorder(_ args: [String: Any]) throws -> String {
        let action = args["action"] as? String ?? "status"
        guard let wb = workbench else { throw Failure(message: "Greenroom is not ready") }
        if action == "list" {
            let all = recordings()
            if all.isEmpty { return "no recordings (recorder on, then save, makes one)" }
            return all.prefix(30).map { r in
                "\(r.name) | \(r.meta.replacingOccurrences(of: "  ·  ", with: ", "))" + (r.apkName.map { " | \($0)" } ?? "") + (r.package.map { " (\($0))" } ?? "")
            }.joined(separator: "\n")
        }
        let s = try sim(args)
        switch action {
        case "status":
            let since = DispatchQueue.main.sync { wb.flightRecorder(of: s) }
            return since.map { "\(id(s)) the flight recorder is on, since \(age($0)): save writes what it holds" } ?? "\(id(s)) the flight recorder is off: on starts it"
        case "on", "off":
            let on = action == "on"
            if (DispatchQueue.main.sync { wb.flightRecorder(of: s) } != nil) == on { return "\(id(s)) the flight recorder is already \(action)" }
            let done = DispatchSemaphore(value: 0)
            var problem: String?
            DispatchQueue.main.async { wb.setFlightRecorder(s, on: on) { problem = $0; done.signal() } }
            guard done.wait(timeout: .now() + 30) == .success else { throw Failure(message: "the engine did not answer") }
            if let problem { throw Failure(message: "recorder: \(problem)") }
            return on ? "\(id(s)) recording input, log, network, database and screen: save writes it" : "\(id(s)) the flight recorder is off"
        case "save":
            let done = DispatchSemaphore(value: 0)
            var file: URL?, why = ""
            DispatchQueue.main.async { wb.saveRecording(of: s) { file = $0; why = $1; done.signal() } }
            guard done.wait(timeout: .now() + 70) == .success else { throw Failure(message: "the recording is still being written: call recorder list") }
            guard let file else { throw Failure(message: "not saved: " + why.replacingOccurrences(of: "error: ", with: "")) }
            return "saved \(file.deletingPathExtension().lastPathComponent): replay replays it"
        default:
            throw Failure(message: "action is status, on, off, save or list")
        }
    }

    final class ReplayBox { let group = DispatchGroup(); var outcome: ReplayOutcome?; var apk: String? }
    private static var replays: [String: ReplayBox] = [:]
    private static let replaysLock = NSLock()

    private func replay(_ args: [String: Any], outcome found: inout ReplayOutcome?) throws -> String {
        guard let name = args["recording"] as? String, !name.isEmpty else { throw Failure(message: "replay needs recording: a name from recorder list") }
        let apk = try (args["apk"] as? String).map { try apkFile($0) }
        let key = name + "|" + (apk?.path ?? "")
        let timeout = Double(min(max(args["timeout_s"] as? Int ?? AgentCall.longestWait, 10), AgentCall.longestWait))
        Self.replaysLock.lock()
        var box = Self.replays[key]
        if let b = box, b.outcome != nil { Self.replays[key] = nil; box = nil }
        let joined = box != nil
        Self.replaysLock.unlock()
        if box == nil {
            guard let rec = recordings().first(where: { $0.name == name }) else { throw Failure(message: "no recording called \(name): call recorder list") }
            let b = ReplayBox()
            b.apk = apk?.lastPathComponent
            b.group.enter()
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyyMMdd-HHmmss"
            let out = Engine.shared.engineState.appendingPathComponent("replays/\(rec.name)-\(stamp.string(from: Date()))", isDirectory: true)
            let job = ReplayJob(bundle: rec.url, apk: apk, out: out)
            ReplayRunner.shared.submit(job, token: ReplayRunner.shared.token) { run in
                b.outcome = ReplayRunner.interpret(run, out: out)
                b.group.leave()
            }
            Self.replaysLock.lock(); Self.replays[key] = b; Self.replaysLock.unlock()
            box = b
        }
        guard let b = box else { throw Failure(message: "the replay did not start") }
        let until = Date().addingTimeInterval(timeout)
        while b.group.wait(timeout: .now() + 1) == .timedOut, Date() < until {
            if let call = AgentCall.current {
                try call.check("the replay of \(name) goes on in Greenroom; call replay again with the same recording to join it")
                call.report("replaying \(name)")
            }
        }
        guard b.group.wait(timeout: .now()) == .success, let outcome = b.outcome else {
            return "the replay of \(name) is still running\(joined ? " (joined)" : ""): call replay again with the same recording to wait for it"
        }
        Self.replaysLock.lock(); Self.replays[key] = nil; Self.replaysLock.unlock()
        found = outcome
        return "\(name) on \(b.apk ?? "its own build"): \(outcome.word) | \(outcome.detail)"
    }

    /// An APK the agent named: an existing .apk file.
    func apkFile(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        var dir: ObjCBool = false
        guard url.pathExtension.lowercased() == "apk", FileManager.default.fileExists(atPath: url.path, isDirectory: &dir), !dir.boolValue else {
            throw Failure(message: "\(path) is not an .apk file")
        }
        return url
    }

    // MARK: Instrumentation tests

    private static var lastTests: TestRun?

    private func tests(_ args: [String: Any], _ connection: Connection) throws -> String {
        let timeout = Double(min(max(args["timeout_s"] as? Int ?? AgentCall.longestWait, 10), AgentCall.longestWait))
        if args["stop"] as? Bool == true {
            guard let run = DispatchQueue.main.sync(execute: { Self.lastTests }), run.isRunning else { return "no test run is going" }
            DispatchQueue.main.sync { run.stop() }
        }
        if let testPath = args["test_apk"] as? String {
            if let run = DispatchQueue.main.sync(execute: { Self.lastTests }), run.isRunning { throw Failure(message: "a test run is going: tests answers it, stop ends it") }
            let testAPK = try apkFile(testPath)
            let appAPK: URL
            if let a = args["app_apk"] as? String { appAPK = try apkFile(a) }
            else if let s = connection.session, let b = mainSync({ workbench?.sessions.builds[s.worktree.path] ?? workbench?.sessions.session(atWorktree: s.worktree)?.build }) { appAPK = b.apk }
            else if !connection.asked, let s = try? pick([:]) { appAPK = s.apk }
            else { throw Failure(message: "tests needs app_apk: no build of this worktree and no single running simulator to take it from") }
            var config = TestRun.Config(testAPK: testAPK, appAPK: appAPK)
            config.classFilter = (args["filter"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard config.classFilter.range(of: "^[A-Za-z0-9_.#$,]*$", options: .regularExpression) != nil else { throw Failure(message: "filter is a class, Class#method or package") }
            let run = TestRun(config: config)
            try mainSync { try run.start(); Self.lastTests = run }
        }
        guard let run = DispatchQueue.main.sync(execute: { Self.lastTests }) else {
            AgentTools.give(["state": "none"])
            return "no test run yet: give test_apk (the androidTest APK) to start one"
        }
        let deadline = Date().addingTimeInterval(timeout)
        while DispatchQueue.main.sync(execute: { run.isRunning }), Date() < deadline {
            if let call = AgentCall.current {
                try call.check("the test run goes on in Greenroom; call tests to see it")
                call.report(DispatchQueue.main.sync { "\(run.done) of \(run.expected > 0 ? String(run.expected) : "?") tests done, \(run.failed) failed" })
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return DispatchQueue.main.sync {
            let state: String
            switch run.state {
            case .idle: state = "idle"
            case .running: state = "running"
            case .finished(_, let stopped): state = stopped ? "stopped" : "finished"
            }
            AgentTools.give(["state": state, "passed": run.passed, "failed": run.failed, "ignored": run.ignored, "done": run.done, "expected": run.expected,
                             "failures": run.allTests.filter { $0.status == .failed }.map(\.id)])
            return Self.describe(run)
        }
    }

    private static func describe(_ run: TestRun) -> String {
        let name = run.config.testAPK.lastPathComponent
        var head: String
        switch run.state {
        case .idle: head = "\(name): not started"
        case .running: head = "\(name): running, \(run.done) of \(run.expected > 0 ? String(run.expected) : "?") done after \(Int(run.elapsed)) s (tests answers it again)"
        case .finished(let exit, let stopped): head = "\(name): \(stopped ? "stopped" : run.failed > 0 ? "FAILED" : run.passed > 0 ? "PASSED" : "no tests ran") in \(Int(run.elapsed)) s" + (exit != 0 && run.done == 0 ? " (exit \(exit))" : "")
        }
        head += " | \(run.passed) passed, \(run.failed) failed, \(run.ignored) ignored"
        var lines = [head]
        if let p = run.problem { lines.append("problem: \(p)") }
        for t in run.allTests where t.status == .failed {
            lines.append("FAIL \(t.id)" + (t.ms.map { " (\($0) ms)" } ?? ""))
            lines += t.stack.split(separator: "\n").prefix(6).map { "  " + $0 }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Screenshot tests

    private func snapshots(_ args: [String: Any], _ connection: Connection) throws -> String {
        guard let wb = workbench else { throw Failure(message: "Greenroom is not ready") }
        let review = DispatchQueue.main.sync { wb.snapshotReview }   // built when first asked for, which is the main thread's to do
        let action = args["action"] as? String ?? "status"
        let timeout = Double(min(max(args["timeout_s"] as? Int ?? AgentCall.longestWait, 10), AgentCall.longestWait))
        func setup() -> String {
            DispatchQueue.main.sync {
                guard let spec = review.specURL else { return "no spec: the owner chooses one in Greenroom's Snapshots" }
                return "spec \(spec.lastPathComponent), APK \(review.effectiveAPK?.lastPathComponent ?? "none"), goldens \(review.goldensDir?.path ?? "none")"
            }
        }
        func results() -> String {
            DispatchQueue.main.sync {
                let list = review.results
                if review.run?.isRunning == true { return "a run is going" }
                if list.isEmpty { return "no results yet: snapshots run compares" }
                var lines = [SnapshotReview.summary(list)]
                for r in list where r.kind != .same {
                    lines.append("\(r.id): \(r.statusText)" + (r.percent.map { String(format: " (%.2f%% of pixels)", $0) } ?? "") + (r.detail.isEmpty ? "" : " | \(r.detail)"))
                }
                return lines.joined(separator: "\n")
            }
        }
        func waitForRun() -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while DispatchQueue.main.sync(execute: { review.run?.isRunning == true }), Date() < deadline {
                if AgentCall.current?.cancelled == true { return false }
                AgentCall.current?.report("the screenshot tests are running")
                Thread.sleep(forTimeInterval: 0.5)
            }
            return DispatchQueue.main.sync { review.run?.isRunning != true }
        }
        switch action {
        case "status":
            return setup() + "\n" + results()
        case "run", "record":
            let ready = DispatchQueue.main.sync { review.specURL != nil }
            guard ready else { throw Failure(message: setup()) }
            let started: Bool = DispatchQueue.main.sync {
                if review.run?.isRunning == true { return true }
                review.start(action == "record" ? .record : .compare)
                return review.run?.isRunning == true
            }
            guard started else { throw Failure(message: "the run did not start (it needs Python 3 and the spec's script): " + setup()) }
            guard waitForRun() else { return "the screenshot tests are still running: snapshots status answers them when done" }
            return results()
        case "accept":
            guard let ids = args["ids"] as? [String], !ids.isEmpty else { throw Failure(message: "accept needs ids (screen/combo), from snapshots status") }
            let known = DispatchQueue.main.sync { Set(review.results.map(\.id)) }
            let unknown = ids.filter { !known.contains($0) }
            guard unknown.isEmpty else { throw Failure(message: "not in the last results: \(unknown.joined(separator: ", "))") }
            let n = DispatchQueue.main.sync { review.accept(ids) }
            return "\(n) golden\(n == 1 ? "" : "s") written\n" + results()
        default:
            throw Failure(message: "action is status, run, record or accept")
        }
    }
}
