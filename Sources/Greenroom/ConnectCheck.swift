import Foundation

/// `Greenroom --connect-check DIR`: the connectors (Claude Code, Codex, Cursor) against stand-ins, in a fresh folder
/// inside DIR: a `claude` and a `codex` program, a home folder and an applications folder of the check's own. The stand-in records every call's arguments and keeps a "registered" flag, so the check can see what ran:
/// connect runs the expected `mcp add` line (and a second connect runs no second one), an already connected server is
/// found through `mcp get` and, when that answers nothing useful, through `mcp list`, a server whose name only starts
/// with ours is not ours, disconnect runs `mcp remove`, a failing `claude` says why, and a PATH with no `claude`
/// says so. The real `claude` is never run: the lookup path is the stand-in's folder alone, and the login shell is
/// not asked. One `[greenroom] connect: ok|FAIL ...` line per step, then `connect check: PASS|FAIL`; exits 0 or 1.
enum ConnectCheck {
    /// ClaudeConnect never runs on the main thread (it asserts so), so the check runs on a thread of its own.
    static func run(dir: URL) -> Never {
        Thread.detachNewThread { body(dir: dir) }
        dispatchMain()
    }

    /// The stand-ins every connector's check runs against, in BASE: `bin/claude` and `bin/codex`, which record their
    /// arguments (calls.log, codex-calls.log) and keep what was registered in files beside them, a home folder of
    /// its own, and an applications folder with a Cursor.app in it. After this no connector looks at the person's
    /// own programs, files or login shell.
    static func standIns(_ base: URL) {
        let fm = FileManager.default
        let bin = base.appendingPathComponent("bin", isDirectory: true)
        try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try? fm.createDirectory(at: base.appendingPathComponent("home"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: base.appendingPathComponent("apps/Cursor.app"), withIntermediateDirectories: true)
        let N = ClaudeConnect.serverName
        let script = """
        #!/bin/sh
        D="$(cd "$(dirname "$0")/.." && pwd)"
        echo "$*" >> "$D/calls.log"
        listed() { if [ -f "$D/registered" ]; then echo "$(cat "$D/registered"): $(cat "$D/registered-exe") --mcp - connected"; fi; echo "other: /x - connected"; }
        if [ -f "$D/hang" ]; then sleep 30; exit 0; fi
        case "$1 $2" in
          "mcp get")
            if [ -f "$D/get-unsupported" ]; then echo "error: unknown command 'get'" >&2; exit 2; fi
            if [ "$(cat "$D/registered" 2>/dev/null)" = "\(N)" ]; then echo "\(N):"; echo "  Scope: User config"; echo "  Command: $(cat "$D/registered-exe")"; exit 0; fi
            echo "No MCP server named \"\(N)\". Configured servers: other" >&2; exit 1 ;;
          "mcp list") echo "Checking MCP server health..."; listed; exit 0 ;;
          "mcp add")
            if [ -f "$D/fail-add" ]; then echo "error: could not write the configuration: permission denied" >&2; exit 1; fi
            echo \(N) > "$D/registered"; echo "$7" > "$D/registered-exe"; echo "Added stdio MCP server \(N) to user config"; exit 0 ;;
          "plugin list")
            echo "Installed plugins:"; echo; echo "  > other@market"; echo "    Status: enabled"; echo
            if [ -f "$D/plugin" ]; then echo "  > greenroom@greenroom"; echo "    Version: 1"; echo "    Scope: user"; echo "    Status: $(cat "$D/plugin")"; echo; fi
            exit 0 ;;
          "mcp remove")
            if [ -f "$D/registered" ]; then rm -f "$D/registered"; echo "Removed MCP server \(N)"; exit 0; fi
            echo "No MCP server named \"\(N)\". Configured servers: other" >&2; exit 1 ;;
        esac
        echo "unexpected: $*" >&2; exit 3
        """
        let codex = """
        #!/bin/sh
        D="$(cd "$(dirname "$0")/.." && pwd)"
        echo "$*" >> "$D/codex-calls.log"
        case "$1 $2" in
          "mcp get")
            if [ ! -f "$D/codex-exe" ]; then echo "Error: No MCP server named '$3' found." >&2; exit 1; fi
            if [ "$4" = "--json" ]; then
              if [ -f "$D/codex-no-json" ]; then echo "error: unexpected argument '--json' found" >&2; exit 2; fi
              enabled=true
              if [ -f "$D/codex-disabled" ]; then enabled=false; fi
              printf '{"name":"%s","enabled":%s,"transport":{"type":"stdio","command":"%s","args":["--mcp"],"env":null}}\\n' "$3" "$enabled" "$(cat "$D/codex-exe")"
            elif [ -f "$D/codex-disabled" ]; then echo "$3 (disabled)"
            else echo "$3"; echo "  transport: stdio"; echo "  command: $(cat "$D/codex-exe")"; echo "  args: --mcp"; fi
            exit 0 ;;
          "mcp add")
            if [ -f "$D/codex-fail-add" ]; then echo "error: the configuration is read-only" >&2; exit 1; fi
            echo "$5" > "$D/codex-exe"; echo "Added global MCP server '$3'."; exit 0 ;;
          "mcp remove") rm -f "$D/codex-exe"; echo "Removed global MCP server '$3'."; exit 0 ;;
        esac
        echo "unexpected: $*" >&2; exit 3
        """
        for (name, text) in [("claude", script), ("codex", codex)] {
            let f = bin.appendingPathComponent(name)
            try? text.write(to: f, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        }
        LoginEnvironment.override = [:]   // the login shell is not asked
        ClaudeConnect.pathOverride = bin.path + ":/usr/bin:/bin"
        Harnesses.home = base.appendingPathComponent("home")
        Harnesses.appFolders = [base.appendingPathComponent("apps")]
        CommandLink.systemFolders = []   // the command is never linked into /usr/local/bin or /opt/homebrew/bin by a check
        ClaudeConnect.systemFolders = []   // and the person's own claude is never found there
    }

    private static func body(dir: URL) -> Never {
        var failures = 0
        func say(_ s: String) { fputs("[greenroom] connect: \(s)\n", stdout); fflush(stdout) }
        func expect(_ ok: Bool, _ what: String, _ got: String = "") {
            if !ok { failures += 1 }
            say((ok ? "ok " : "FAIL ") + what + (ok || got.isEmpty ? "" : " (got: \(got))"))
        }
        let fm = FileManager.default
        let base = dir.resolvingSymlinksInPath().appendingPathComponent("connect-check-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        let bin = base.appendingPathComponent("bin", isDirectory: true)
        let empty = base.appendingPathComponent("empty", isDirectory: true)
        try? fm.createDirectory(at: empty, withIntermediateDirectories: true)
        standIns(base)
        let N = ClaudeConnect.serverName   // "greenroom", or the debug copy's "greenroom-debug"
        ClaudeConnect.repositoryOnlyOverride = false   // the Debug copy's own rule has its cases further down
        let log = base.appendingPathComponent("calls.log")
        func calls() -> [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        func flag(_ name: String, _ on: Bool) {
            let f = base.appendingPathComponent(name)
            if on { fm.createFile(atPath: f.path, contents: Data()) } else { try? fm.removeItem(at: f) }
        }
        func registered(as name: String?, exe: String = ClaudeConnect.executable) {
            let f = base.appendingPathComponent("registered")
            if let name { try? name.write(to: f, atomically: true, encoding: .utf8); try? exe.write(to: base.appendingPathComponent("registered-exe"), atomically: true, encoding: .utf8) }
            else { try? fm.removeItem(at: f) }
        }

        ClaudeConnect.timeout = 20
        let exe = ClaudeConnect.executable

        // The command as shown.
        expect(ClaudeConnect.displayCommand() == "claude mcp add --scope user \(N) -- \"\(exe)\" --mcp", "the command shown is claude mcp add --scope user \(N) -- \"<this app>\" --mcp", ClaudeConnect.displayCommand())
        expect(ClaudeConnect.addArguments(executable: exe) == ["mcp", "add", "--scope", "user", "\(N)", "--", exe, "--mcp"], "the arguments are the shown command's")

        // Not connected: connect runs the add line.
        expect(ClaudeConnect.status() == .notConnected, "a server list without \(N) is not connected")
        try? fm.removeItem(at: log)
        let first = ClaudeConnect.connect()
        if case .connected = first {} else { expect(false, "connect on a fresh stand-in connects", "\(first)") }
        expect(calls().contains("mcp add --scope user \(N) -- \(exe) --mcp"), "connect ran claude mcp add --scope user \(N) -- <this app> --mcp", calls().joined(separator: " | "))
        expect(ClaudeConnect.status() == .connected, "after connecting, mcp get names it")

        // Already connected: no second add.
        try? fm.removeItem(at: log)
        let again = ClaudeConnect.connect()
        expect(again == .alreadyConnected, "connecting again says already connected", "\(again)")
        expect(!calls().contains { $0.hasPrefix("mcp add") }, "... and runs no second mcp add", calls().joined(separator: " | "))

        // `get` unsupported: the list names it.
        flag("get-unsupported", true)
        expect(ClaudeConnect.status() == .connected, "with mcp get unusable, mcp list naming \(N) counts as connected")
        expect(ClaudeConnect.connect() == .alreadyConnected, "... and connect says already connected")
        // A server whose name only starts with ours is not ours.
        registered(as: "\(N)-other")
        expect(ClaudeConnect.status() == .notConnected, "a listed server called \(N)-other is not \(N)")
        registered(as: "\(N)")
        flag("get-unsupported", false)

        // An entry that runs another copy is not this one: Reconnect removes it and adds this.
        registered(as: "\(N)", exe: "/Applications/Other.app/Contents/MacOS/Greenroom")
        let other = ClaudeConnect.status()
        expect(other == .otherCopy("/Applications/Other.app/Contents/MacOS/Greenroom"), "a \(N) entry running another program is connected to another copy", "\(other)")
        try? fm.removeItem(at: log)
        expect(ClaudeConnect.connect() == .otherCopy("/Applications/Other.app/Contents/MacOS/Greenroom"), "connect does not overwrite it by itself")
        expect(!calls().contains { $0.hasPrefix("mcp add") || $0.hasPrefix("mcp remove") }, "... and runs no add or remove", calls().joined(separator: " | "))
        flag("get-unsupported", true)
        expect(ClaudeConnect.status() == .otherCopy("/Applications/Other.app/Contents/MacOS/Greenroom"), "the same through mcp list when get is unusable")
        flag("get-unsupported", false)
        try? fm.removeItem(at: log)
        let re = ClaudeConnect.reconnect()
        if case .connected = re {} else { expect(false, "reconnect connects", "\(re)") }
        let seq = calls().filter { $0.hasPrefix("mcp remove") || $0.hasPrefix("mcp add") }
        expect(seq == ["mcp remove --scope user \(N)", "mcp add --scope user \(N) -- \(exe) --mcp"], "reconnect runs remove, then add", seq.joined(separator: " | "))
        expect(ClaudeConnect.status() == .connected, "and the entry then runs this copy")
        // The whole command is compared, not a piece of it: a longer path that contains this one, or a name that only starts with it.
        for lookalike in ["/Users/me" + ClaudeConnect.executable, ClaudeConnect.executable + "2"] {
            registered(as: "\(N)", exe: lookalike)
            let st = ClaudeConnect.status()
            expect(st == .otherCopy(lookalike), "a command that only contains this program's path is another copy (\(lookalike.suffix(24)))", "\(st)")
        }
        // A path with a space is read whole, through get and through list.
        ClaudeConnect.executableOverride = "/tmp/Green room/Greenroom"
        registered(as: "\(N)", exe: "/tmp/Green room/Greenroom")
        expect(ClaudeConnect.status() == .connected, "a program path with a space is this copy (get)")
        flag("get-unsupported", true)
        expect(ClaudeConnect.status() == .connected, "... and through list")
        registered(as: "\(N)", exe: "/tmp/Green room/Other")
        expect(ClaudeConnect.status() == .otherCopy("/tmp/Green room/Other"), "a different path with the same first word is another copy, named whole")
        flag("get-unsupported", false)
        ClaudeConnect.executableOverride = nil
        registered(as: "\(N)")
        // A copy macOS runs from App Translocation is never registered.
        registered(as: nil)
        ClaudeConnect.executableOverride = "/private/var/folders/ab/xyz/T/AppTranslocation/ABC/d/Greenroom.app/Contents/MacOS/Greenroom"
        try? fm.removeItem(at: log)
        let moved = ClaudeConnect.connect()
        if case .failed(let why) = moved { expect(why.contains("Applications") && !calls().contains { $0.hasPrefix("mcp add") }, "an App Translocation path is refused with a move-to-Applications message and no add", why) }
        else { expect(false, "an App Translocation path is refused", "\(moved)") }
        expect(ClaudeConnect.reconnect().message.contains("Applications"), "so is a reconnect")
        ClaudeConnect.executableOverride = nil
        registered(as: "\(N)", exe: "/Applications/Other.app/Contents/MacOS/Greenroom")
        // Reconnect says what happened at each step: a failing add after the remove, and a remove that finds nothing.
        flag("fail-add", true)
        let half = ClaudeConnect.reconnect()
        if case .failed(let why) = half { expect(why.contains("removed") && why.contains("none") && why.contains("permission denied"), "reconnect with a failing add says the old entry is gone and why", why) }
        else { expect(false, "reconnect with a failing add fails", "\(half)") }
        flag("fail-add", false)
        let noEntry = ClaudeConnect.reconnect()
        if case .failed(let why) = noEntry { expect(why.contains("nothing was added"), "reconnect with no entry to remove says nothing was added", why) }
        else { expect(false, "reconnect with no entry fails", "\(noEntry)") }
        registered(as: "\(N)")
        // `get` saying there is no such server is final: no mcp list after it.
        registered(as: nil)
        try? fm.removeItem(at: log)
        expect(ClaudeConnect.status() == .notConnected, "no such server")
        expect(!calls().contains { $0.hasPrefix("mcp list") }, "... without asking mcp list", calls().joined(separator: " | "))
        registered(as: "\(N)")

        // Disconnect.
        try? fm.removeItem(at: log)
        let off = ClaudeConnect.disconnect()
        if case .disconnected = off {} else { expect(false, "disconnect removes it", "\(off)") }
        expect(calls().contains("mcp remove --scope user \(N)"), "disconnect ran claude mcp remove --scope user \(N)", calls().joined(separator: " | "))
        expect(ClaudeConnect.status() == .notConnected, "after disconnecting it is not connected")
        expect(ClaudeConnect.disconnect() == .notConnected, "disconnecting when it is not connected says so")

        // A failure says why.
        flag("fail-add", true)
        let bad = ClaudeConnect.connect()
        if case .failed(let why) = bad { expect(why.contains("permission denied") && why.contains("exit 1"), "a failing add reports claude's own words and its exit status", why) }
        else { expect(false, "a failing add is a failure", "\(bad)") }
        flag("fail-add", false)

        // A claude that hangs: every call answers at the deadline, the process ended.
        flag("hang", true)
        ClaudeConnect.timeout = 2
        let t0 = Date()
        let hung = ClaudeConnect.connect()
        let took = Date().timeIntervalSince(t0)
        if case .failed(let why) = hung { expect(why.contains("timed out") && took < 15, "a hanging claude is stopped at its deadline and said so (\(String(format: "%.1f", took)) s)", why) }
        else { expect(took < 15 && hung != .alreadyConnected, "a hanging claude is stopped at its deadline", "\(hung) after \(took) s") }
        expect(ClaudeConnect.disconnect().message.contains("timed out"), "disconnect says it timed out too")
        flag("hang", false)
        ClaudeConnect.timeout = 20

        // No claude.
        ClaudeConnect.pathOverride = empty.path + ":/usr/bin:/bin"
        expect(ClaudeConnect.status() == .missing, "a PATH with no claude is missing")
        expect(ClaudeConnect.connect() == .missing, "connect says claude was not found")
        expect(ClaudeConnect.connect().message.contains("not found"), "... in words")
        expect(ClaudeConnect.disconnect() == .missing, "so does disconnect")

        // A claude that is not on the PATH (reached by an alias, or its folder never added) is found where its
        // installers put it, and connects the same.
        registered(as: nil)
        try? fm.removeItem(at: log)
        let offPath = Harnesses.home.appendingPathComponent(".claude/local", isDirectory: true)
        try? fm.createDirectory(at: offPath, withIntermediateDirectories: true)
        // The stand-in keeps its files beside its own folder, so the one off the PATH hands over to it.
        try? "#!/bin/sh\nexec \"\(bin.path)/claude\" \"$@\"\n".write(to: offPath.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: offPath.appendingPathComponent("claude").path)
        expect(ClaudeConnect.status() == .notConnected, "a claude off the PATH is found in ~/.claude/local", "\(ClaudeConnect.status())")
        expect(Harnesses.claude.status() == .notConnected, "... so Claude Code is on this Mac", "\(Harnesses.claude.status())")
        if case .connected = ClaudeConnect.connect() {} else { expect(false, "... and connects", "\(ClaudeConnect.connect())") }
        expect(ClaudeConnect.status() == .connected && calls().contains { $0.hasPrefix("mcp add") }, "... through claude mcp add", "\(ClaudeConnect.status()) after \(calls().joined(separator: " | "))")
        expect(ClaudeConnect.disconnect().ok && ClaudeConnect.status() == .notConnected, "... and disconnects")
        let desktopCopy = Harnesses.home.appendingPathComponent("Library/Application Support/Claude/claude-code/2.1.9/abc/claude.app/Contents/MacOS/claude").path
        let newerCopy = Harnesses.home.appendingPathComponent("Library/Application Support/Claude/claude-code/2.1.10/abc/claude.app/Contents/MacOS/claude").path
        for copy in [desktopCopy, newerCopy] { try? fm.createDirectory(atPath: (copy as NSString).deletingLastPathComponent, withIntermediateDirectories: true) }
        let found = ClaudeConnect.places()
        expect(found.first == Harnesses.home.appendingPathComponent(".local/bin/claude").path, "the native installer's folder is looked in first")
        expect(found.suffix(2) == [newerCopy, desktopCopy], "the Claude desktop app's own copy is looked for last, the newest first", "\(found.suffix(2))")
        try? fm.removeItem(at: offPath)
        try? fm.removeItem(at: Harnesses.home.appendingPathComponent("Library/Application Support/Claude"))
        expect(ClaudeConnect.status() == .missing, "with none anywhere it is missing again")

        // A harness that was not found still says how to add Greenroom to it by hand.
        let claudeByHand = Harnesses.claude.byHand()
        expect(Harnesses.claude.status() == .notInstalled && claudeByHand.contains(ClaudeConnect.displayCommand()), "a Claude Code that was not found still shows its claude mcp add line", claudeByHand)
        expect(claudeByHand.contains(ClaudeConnect.pluginMarketplaceCommand) && claudeByHand.contains(ClaudeConnect.pluginInstallCommand), "... and the plugin's two commands")
        expect(Harnesses.codex.byHand() == CodexConnect.displayCommand() && Harnesses.cursor.byHand().contains("\"command\": \"\(exe)\""), "Codex and Cursor show theirs")
        expect(!Harnesses.connectable.contains { $0.byHand().contains("writes Greenroom's skill") }, "... and none says Greenroom writes anything")

        // What the agent's recording stores of a call: shapes, never content.
        func shape(_ tool: String, _ args: [String: Any]) -> String { AgentRecording.shape(tool: tool, args: args) }
        expect(shape("set", ["setting": "appearance", "value": "dark"]) == "set: appearance", "a known setting is named, never its value")
        expect(shape("set", ["setting": "hunter2-SECRET"]) == "set: a setting", "an unknown setting name is not stored")
        expect(AgentTools.validLocation("37.7749 -122.4194") && AgentTools.validLocation("drive") && AgentTools.validLocation("none"),
               "set location takes a latitude and longitude, a route, or none")
        expect(!AgentTools.validLocation("91 0") && !AgentTools.validLocation("0 181") && !AgentTools.validLocation("walk"),
               "set location refuses a place off the globe and an unknown route")
        let asked = "[apksim] permission request waiting: ACCESS_FINE_LOCATION, ACCESS_COARSE_LOCATION (answer with the control command `permission allow` or `permission deny`)"
        expect(Simulator.permissionChange(asked) == .some(["ACCESS_FINE_LOCATION", "ACCESS_COARSE_LOCATION"]), "a waiting permission request is read with its names")
        expect(Simulator.permissionChange("[apksim] permission allowed: CAMERA") == .some(nil) && Simulator.permissionChange("[apksim] permission denied: CAMERA") == .some(nil),
               "an answered permission request clears the prompt")
        expect(Simulator.permissionChange("[apksim] permission  something else") == nil, "other engine lines leave the prompt as it is")
        let unmappable = "java.lang.UnsatisfiedLinkError: lib/arm64-v8a/libevent_extra-2.1.so is 4 KB aligned and its writable data at 0x1f000 shares a 16 KB page with its code, which macOS cannot map (no page is writable and executable at once). Rebuild it for 16 KB pages (NDK r27 or later, or -Wl,-z,max-page-size=16384), or launch with --move-shared-data to have apksim move the data (experimental)"
        expect(Simulator.asksToMoveSharedData(unmappable) && !Simulator.asksToMoveSharedData("[apksim] exit 10: the app crashed (FATAL EXCEPTION above)"),
               "the engine's advice to launch with --move-shared-data is recognised, other lines are not")
        // What the engine says of an app that restarts its own process, and what only looks like it.
        let restart = "[apksim] restart: the app started .MainActivity (NEW_TASK|CLEAR_TASK) 0 ms before Runtime.exit(0), restarting its process"
        expect(Simulator.restart(restart + "; launching it again") == .launchedAgain && Simulator.restart("no newline" + restart + "; launching it again") == .launchedAgain,
               "an app the engine launches again is read, behind what the app printed too")
        expect(Simulator.restart(restart + "; not launched again (it restarted 4 times within 60 s)") == .ended("the app restarted its own process and was not launched again (it restarted 4 times within 60 s)"),
               "... one it does not, with its reason")
        expect(Simulator.restart(restart + "; not launched again (--no-relaunch-on-exit)") == .ended("the app restarted its own process and was not launched again"), "... which is not the option's name")
        expect(Simulator.restart("[apksim] restart: could not launch it again: no client") == .ended("the app restarted its own process and could not be launched again: no client"), "... and one it could not launch")
        expect(Simulator.restart("[apksim] control 12:38:05 open x://" + restart + "; launching it again") == nil && Simulator.restart("[apksim] exit 0: the app called Runtime.exit(0)") == nil
               && Simulator.restart(restart + "; the session launches it again") == nil, "... a command's echo and other lines are none of them")
        expect(Simulator.controlPort("[apksim] control port 59804") == 59804 && Simulator.controlPort("[apksim] control port 59804 x") == nil && Simulator.controlPort("[apksim] control 12:38:05 nodes") == nil,
               "the control port is read from its own line")
        expect(Simulator.permissionPhrase(["ACCESS_FINE_LOCATION", "ACCESS_COARSE_LOCATION"]) == "location"
               && Simulator.permissionPhrase(["CAMERA", "RECORD_AUDIO"]) == "camera and microphone", "a permission request reads as what it is for")
        expect(shape("swipe", ["direction": "up"]) == "swipe: up" && shape("swipe", ["direction": "SECRET"]) == "swipe: by points", "a swipe stores only a real direction")
        expect(shape("open_url", ["url": "myapp://reset?token=SECRET#x"]) == "open_url: myapp", "an app's own link is stored as its scheme alone", shape("open_url", ["url": "myapp://reset?token=SECRET#x"]))
        let web = shape("open_url", ["url": "https://example.com/docs/0123456789abcdef0123456789abcdef/page?q=SECRET#frag"])
        expect(web == "open_url: https://example.com/docs/…/page", "a web link keeps host and path, token-like segments become an ellipsis, no query or fragment", web)
        expect(shape("broadcast", ["action": "com.example.SET_FLAG", "extras": ["es:token=SECRET"]]) == "broadcast: com.example.SET_FLAG", "a broadcast is stored as its action, without its extras")
        expect(shape("broadcast", ["action": "SECRET word"]) == "broadcast: an action", "... and not what is no action")
        // A broadcast's command line: every word is data, whatever is in it, and an extra fits its type.
        func line(_ extras: [String]) -> String { (try? Broadcast(action: "a.B", extras: extras))?.line ?? "refused" }
        expect(line(["es:k=it's a; b && c > \"d\" = e"]) == "am broadcast '-a' 'a.B' '--es' 'k' 'it'\\''s a; b && c > \"d\" = e'", "a broadcast's words are quoted one by one", line(["es:k=it's a; b && c > \"d\" = e"]))
        let marked = line(["es:k=\u{301}a=it'\u{FE0F}s; b"])
        expect(marked == "am broadcast '-a' 'a.B' '--es' 'k' '\u{301}a=it'\\''\u{FE0F}s; b'", "... a quote or = with a combining mark after it too", marked)
        expect(line(["es:k=", "ez:b=true", "ei:n=010", "el:t=5000000000", "ef:f=1.5"]) == "am broadcast '-a' 'a.B' '--es' 'k' '' '--ez' 'b' 'true' '--ei' 'n' '10' '--el' 't' '5000000000' '--ef' 'f' '1.5'",
               "extras of each type, a number in decimal", line(["es:k=", "ez:b=true", "ei:n=010", "el:t=5000000000", "ef:f=1.5"]))
        let misfits = ["ez:b=yes", "ei:n=5000000000", "ei:n=1.5", "ef:f=nan", "xx:k=v", "es:=v", "k=v", "es:k", "es:k=|"]
        expect(misfits.allSatisfy { line([$0]) == "refused" }, "an extra that does not fit its type is refused", "\(misfits.filter { line([$0]) != "refused" })")
        expect((try? Broadcast(action: "a.B; ls")) == nil && (try? Broadcast(action: "")) == nil && (try? Broadcast(action: "a.B", component: ".Receiver")) == nil
               && (try? Broadcast(action: "a.B", component: "com.example/.Receiver")) != nil, "an action is one word, a component a package and a class")
        func outcome(_ status: Int, _ out: String, _ seconds: TimeInterval = 0) -> String {
            do { return try Broadcast.outcome("ok \(status) " + Data(out.utf8).base64EncodedString(), seconds: seconds) } catch { return "failed: " + ((error as? Broadcast.Problem)?.message ?? "") }
        }
        expect(outcome(0, "Broadcasting: Intent { act=a.B }\nBroadcast completed: result=7, data=\"x\"\n") == "result=7, data=\"x\"", "a broadcast's result is answered")
        expect(outcome(0, "Broadcast completed: result=0\n").hasSuffix("or none heard it") && outcome(0, "Broadcast completed: result=0\n", 10.1).contains("perhaps not done in time"), "result=0 says what it can mean")
        expect(outcome(126, "apksim: not allowed from a page: a component of another package (this app is a)\n") == "failed: broadcast: a component of another package (this app is a)", "a line the engine refused is a failure, though its answer starts with ok")
        do { _ = try Broadcast.outcome("error: java.util.concurrent.TimeoutException", seconds: 30); expect(false, "a broadcast the app did not take fails") }
        catch { expect((error as? Broadcast.Problem)?.message.contains("may still be delivered") == true, "a broadcast the app did not take in time may still arrive, and that is said") }
        expect(LaunchSettings.sanitized(LaunchSettings.tokens("--broadcast 'a.B;es:k=two words.apk' --broadcast 'a.C;ez:b=true'")).kept == ["--broadcast", "a.B;es:k=two words.apk", "--broadcast", "a.C;ez:b=true"]
               && LaunchSettings.layered(["--broadcast", "a.B", "--locale", "de-DE"], ["--broadcast", "a.C", "--locale", "fr-FR"]) == ["--broadcast", "a.B", "--broadcast", "a.C", "--locale", "fr-FR"],
               "launch options keep every --broadcast, with spaces in its value")
        // A device several apps share (issue 219): its apps are Greenroom's to name (--peer), and only as the engine's
        // launcher takes them, at most 32 paths that end in .apk as written; a copy on no device names none; an app with
        // no launcher activity may be started with none by the person or an agent (--no-activity), and does not animate.
        expect(LaunchSettings.sanitized(["--peer", "/x/a.apk", "--no-activity", "--locale", "de-DE"]).kept == ["--no-activity", "--locale", "de-DE"],
               "--peer is left out of typed options, --no-activity is not")
        let upper = URL(fileURLWithPath: "/x/Companion.APK"), lower = URL(fileURLWithPath: "/x/a b.apk")
        let many = (0..<40).map { URL(fileURLWithPath: "/x/app\($0).apk") }
        expect(SharedDevice.peerArguments([upper, lower]) == ["--peer", "/x/a b.apk"] && SharedDevice.peerArguments(many).count == 64,
               "a launch names the apps the launcher takes, at most 32: \(SharedDevice.peerArguments([upper, lower]))")
        expect(SharedDevice.withoutPeers(["--peer", "/x/a.apk", "--locale", "de-DE", "--peer", "/x/b.apk", "--no-activity"]) == ["--locale", "de-DE", "--no-activity"],
               "a simulator on no device is launched naming no other app")
        expect(!AgentTools.stillAnimating("none") && !AgentTools.stillAnimating("settled 120") && AgentTools.stillAnimating("moving"),
               "an app with no activity is not said to be still animating")
        // Notifications: which one is stored as what was done, never its key or title; a key goes to the engine whole.
        expect(shape("notifications", ["dismiss": "0|a.b|10|Ann's message|1"]) == "notifications: dismissed one" && shape("notifications", [:]) == "notifications: listed"
               && shape("notifications", ["action": 2, "key": "1"]) == "notifications: tapped an action", "a notification call is stored as what it did, without its key")
        func request(_ args: [String: Any]) -> String {
            do { return "\(try AgentTools.notificationRequest(args))" } catch { return "refused: " + ((error as? AgentTools.Failure)?.message ?? "") }
        }
        let decoded = (try? JSONSerialization.jsonObject(with: Data(#"{"action": 1, "key": 2, "clear": true}"#.utf8))) as? [String: Any] ?? [:]
        expect(request(decoded.filter { $0.key != "clear" }) == "action(\"2\", 1)" && request(["clear": decoded["clear"] as Any]) == "clear",
               "numbers and booleans as JSON brings them are told apart", request(decoded.filter { $0.key != "clear" }))
        expect(request(["open": 2]) == "open(\"2\")" && request(["action": 1, "key": "k"]) == "action(\"k\", 1)" && request(["clear": false]) == "list",
               "a notification is named by its key or its number, and clear false lists", request(["open": 2]))
        expect(request(["open": "1", "dismiss": "1"]).hasPrefix("refused: notifications does one of") && request(["action": 1]).hasPrefix("refused: action goes with key")
               && request(["action": 0, "key": "1"]).hasPrefix("refused: action is") && request(["key": "1"]).hasPrefix("refused: key goes with action"), "two things at once, or an action without its notification, is refused")
        let key = "0|dev.app|10|two words|10123"
        expect(PostedNotification.word(key) == "b64:" + Data(key.utf8).base64EncodedString() && !PostedNotification.word(key).contains(" "), "a key with spaces is sent as one word")
        let shell = Data(#"[{"key":"k1","title":"Downloading maps","text":"Lisbon, 40%","when":1,"posted":1,"ongoing":false,"color":0,"progress":0.4,"actions":["Pause","Cancel"],"headsUp":false,"icon":"iVBORw0KGgo="},{"key":"k2","title":"Trip in progress","text":"Day 3","when":1,"posted":2,"ongoing":true,"color":0,"actions":[],"headsUp":true}]"#.utf8).base64EncodedString()
        let posted = PostedNotification.parse(shell) ?? []
        let lines = posted.enumerated().map { $0.element.line($0.offset + 1) }
        expect(lines == ["1 \"Trip in progress\" — \"Day 3\" | ongoing (cannot be dismissed) | heads-up | key \"k2\"",
                         "2 \"Downloading maps\" — \"Lisbon, 40%\" | progress 40% | actions 1 \"Pause\", 2 \"Cancel\" | key \"k1\""]
               && PostedNotification.parse("none") == nil, "the engine's notifications are listed a line each, newest first, without their icons", lines.joined(separator: " / "))
        expect(LaunchSettings.muted(["--device", "phone"]) == ["--device", "phone", "--audio", "mute"]
               && LaunchSettings.muted(["--audio", "on", "--device", "phone"]) == ["--audio", "on", "--device", "phone"] && LaunchSettings.muted(["--audio", "off"]) == ["--audio", "off"],
               "simulators that start muted leave a launch that names --audio as it is")
        expect(!LaunchSettings.startsMuted, "simulators start with sound until the person turns that off")
        func kept(_ now: Simulator.Audio?, _ words: [String], startsMuted: Bool = false) -> [String] { LaunchSettings.keeping(now, in: words, startsMuted: startsMuted) }
        expect(kept(nil, ["--adb", "auto"]) == ["--adb", "auto"] && kept(.on, ["--adb", "auto"]) == ["--adb", "auto"] && kept(.mute, ["--audio", "on", "--audio", "mute"]) == ["--audio", "on", "--audio", "mute"]
               && kept(.off, ["--audio", "off"]) == ["--audio", "off"], "a simulator whose sound was not changed restarts with the options it had")
        expect(kept(.mute, ["--adb", "auto"]) == ["--adb", "auto", "--audio", "mute"] && kept(.on, ["--audio", "mute", "--adb", "auto"]) == ["--adb", "auto", "--audio", "on"],
               "... and one muted or unmuted since it started stays so")
        expect(kept(.on, ["--adb", "auto"], startsMuted: true) == ["--adb", "auto", "--audio", "on"] && kept(.mute, ["--adb", "auto"], startsMuted: true) == ["--adb", "auto"],
               "... also one that played before simulators were set to start muted")
        expect(Simulator.Audio(answer: "audio mute\n") == .mute && Simulator.Audio(answer: "audio on") == .on && Simulator.Audio(answer: "audio off") == .off
               && Simulator.Audio(answer: "error: audio off is a launch option (--audio off): players keep the codec list they read") == nil, "the engine's answer about sound is read, an error is not one")
        expect(AgentTools.engineCommand("audio", "mute") == "audio mute" && AgentTools.engineCommand("audio", "unmute") == "audio on", "set audio mute|unmute is the engine's audio mute|on")
        expect(shape("type", ["text": "hunter2"]) == "type: typed 7 characters", "typing stores only a count")
        expect(shape("tap", ["text": "Sign in"]) == "tap: text of 7 characters", "a tap stores only the text's length")
        expect(shape("tap", ["text": "Sign in", "ms": 1500]) == "tap: held" && shape("tap", ["x": 4, "y": 9, "ms": 600]) == "tap: held", "a long press is stored as one, and nothing of what it held")

        // --- The other ways in (docs/AGENT-FIRST-SPEC.md, "Installing, per harness") ---
        ClaudeConnect.pathOverride = bin.path + ":/usr/bin:/bin"
        registered(as: nil)

        // Claude Code's plugin counts as connected, and connecting on top of it is not offered.
        func plugin(_ status: String?) {
            let f = base.appendingPathComponent("plugin")
            if let status { try? status.write(to: f, atomically: true, encoding: .utf8) } else { try? fm.removeItem(at: f) }
        }
        expect(!ClaudeConnect.pluginInstalled() && Harnesses.claude.status() == .notConnected, "with no entry and no plugin, Claude Code is not connected")
        plugin("✔ enabled")
        expect(ClaudeConnect.pluginInstalled() && Harnesses.claude.status() == .connected("through the plugin"), "the plugin, enabled, is a connection", "\(Harnesses.claude.status())")
        plugin("✘ disabled")
        expect(!ClaudeConnect.pluginInstalled() && Harnesses.claude.status() == .notConnected, "a disabled plugin is not")
        plugin("✔ enabled")
        registered(as: "\(N)")
        if case .connected(let how) = Harnesses.claude.status() { expect(how.contains("twice"), "an entry and the plugin together are said to list the tools twice", how) }
        else { expect(false, "an entry and the plugin together are connected") }
        registered(as: "\(N)", exe: "/Applications/Other.app/Contents/MacOS/Greenroom")
        if case .connected(let how) = Harnesses.claude.status() { expect(how.contains("plugin") && how.contains("/Applications/Other.app"), "the plugin with an entry for another copy names that copy", how) }
        else { expect(false, "the plugin with an entry for another copy is connected") }
        plugin(nil)
        registered(as: nil)

        // The Debug copy is never added for every project: its repository's .mcp.json registers it.
        ClaudeConnect.repositoryOnlyOverride = true
        try? fm.removeItem(at: log)
        expect(ClaudeConnect.connect() == .repositoryOnly && ClaudeConnect.reconnect() == .repositoryOnly, "the Debug copy's connect adds nothing")
        expect(!calls().contains { $0.hasPrefix("mcp add") }, "... it runs no claude mcp add", calls().joined(separator: " | "))
        expect(ClaudeConnect.connect().message.contains(".mcp.json"), "... and says the repository registers it")
        plugin("✔ enabled")
        expect(!ClaudeConnect.pluginInstalled(), "the plugin, which starts the release copy, is not the Debug copy's connection")
        plugin(nil)
        registered(as: "\(N)")
        expect(ClaudeConnect.status() == .connected, "an entry for every project left by an earlier build is seen")
        if case .disconnected = ClaudeConnect.disconnect() {} else { expect(false, "... and can be removed") }
        expect(calls().contains("mcp remove --scope user \(N)") && ClaudeConnect.status() == .notConnected, "removing it runs claude mcp remove --scope user \(N)", calls().joined(separator: " | "))
        ClaudeConnect.repositoryOnlyOverride = false
        expect(AgentTools.instructions(debug: false, script: nil) == AgentTools.releaseInstructions && AgentTools.releaseInstructions.hasPrefix("Drives Android apps in Greenroom"),
               "the release copy's instructions are as they were")
        let command = URL(fileURLWithPath: "/Applications/Greenroom Debug.app/Contents/Resources/bin/greenroom")
        let withCommand = AgentTools.instructions(debug: true, script: command)
        expect(withCommand.contains("the same tools are the command \"\(command.path)\"") && withCommand.count < 4096, "the instructions say where the app's own command is (\(withCommand.count) characters)", withCommand)
        let debugWords = AgentTools.instructions(debug: true, script: nil)
        expect(debugWords.hasPrefix("This is Greenroom Debug") && debugWords.hasSuffix(AgentTools.releaseInstructions) && debugWords.count < 4096,
               "the Debug copy's instructions open by saying what it is, then say the same (\(debugWords.count) characters)")
        expect(AgentTools.instructions == AgentTools.instructions(debug: Variant.isDebug), "this copy sends its own variant's instructions")

        // Codex: its own command.
        let codexLog = base.appendingPathComponent("codex-calls.log")
        func codexCalls() -> [String] { ((try? String(contentsOf: codexLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        func codexRegistered(_ exe: String?) {
            let f = base.appendingPathComponent("codex-exe")
            if let exe { try? exe.write(to: f, atomically: true, encoding: .utf8) } else { try? fm.removeItem(at: f) }
        }
        expect(CodexConnect.displayCommand() == "codex mcp add \(N) -- \"\(exe)\" --mcp", "Codex's command as shown", CodexConnect.displayCommand())
        expect(CodexConnect.status() == .notConnected, "a Codex without the server is not connected", "\(CodexConnect.status())")
        let cx = CodexConnect.connect()
        expect(cx.ok && cx.message.hasPrefix("Connected"), "connecting Codex connects", cx.message)
        expect(codexCalls().contains("mcp add \(N) -- \(exe) --mcp"), "... by codex mcp add \(N) -- <this app> --mcp", codexCalls().joined(separator: " | "))
        expect(CodexConnect.status() == .connected("as MCP server \(N)"), "... and codex mcp get then names this copy", "\(CodexConnect.status())")
        try? fm.removeItem(at: codexLog)
        expect(CodexConnect.connect().message.hasPrefix("Already connected") && !codexCalls().contains { $0.hasPrefix("mcp add") }, "connecting again adds nothing")
        flag("codex-no-json", true)
        expect(CodexConnect.status() == .connected("as MCP server \(N)"), "a Codex whose get has no --json is read from its plain answer", "\(CodexConnect.status())")
        flag("codex-disabled", true)
        let disabled = CodexConnect.status()
        if case .inactive(let why) = disabled { expect(why.contains("Enable"), "plain Codex output reports a disabled server") }
        else { expect(false, "plain Codex output reports a disabled server") }
        flag("codex-no-json", false)
        try? fm.removeItem(at: codexLog)
        expect(CodexConnect.status() == disabled && !CodexConnect.connect().ok
               && !codexCalls().contains { $0.hasPrefix("mcp add") || $0.hasPrefix("mcp remove") },
               "disabled Codex JSON leaves the server untouched even when its command matches")
        flag("codex-disabled", false)
        expect(!CodexConnect.entry(in: "command: \(exe)\nargs: --background").isConnected
               && !CodexConnect.entry(in: #"{"enabled":true,"transport":{"command":"\#(exe)","args":[]}}"#).isConnected,
               "Codex must launch the MCP shim to count as connected")
        codexRegistered("/Applications/Other.app/Contents/MacOS/Greenroom")
        expect(CodexConnect.status() == .otherCopy("/Applications/Other.app/Contents/MacOS/Greenroom"), "an entry running another program is another copy", "\(CodexConnect.status())")
        try? fm.removeItem(at: codexLog)
        expect(CodexConnect.connect().ok && !codexCalls().contains { $0.hasPrefix("mcp add") || $0.hasPrefix("mcp remove") }, "connect does not overwrite it by itself")
        let cxRe = CodexConnect.replace()
        expect(cxRe.ok && codexCalls().filter { $0.hasPrefix("mcp remove") || $0.hasPrefix("mcp add") } == ["mcp remove \(N)", "mcp add \(N) -- \(exe) --mcp"], "reconnect runs remove, then add", cxRe.message)
        expect(CodexConnect.disconnect().ok && CodexConnect.status() == .notConnected, "disconnect runs codex mcp remove")
        flag("codex-fail-add", true)
        let cxBad = CodexConnect.connect()
        expect(!cxBad.ok && cxBad.message.contains("read-only") && cxBad.message.contains("exit 1"), "a failing add reports codex's own words", cxBad.message)
        flag("codex-fail-add", false)

        // Cursor: the one file that is written. Other entries and other keys stay.
        let cursorFile = CursorConnect.file
        expect(cursorFile.path.hasPrefix(base.path), "the check writes Cursor's file in a home of its own", cursorFile.path)
        func cursorJSON() -> [String: Any] { ((try? Data(contentsOf: cursorFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:] }
        func cursorServers() -> [String: Any] { cursorJSON()["mcpServers"] as? [String: Any] ?? [:] }
        Harnesses.appFolders = [empty]
        expect(CursorConnect.status() == .notInstalled && !CursorConnect.connect().ok && !fm.fileExists(atPath: cursorFile.path), "with no Cursor on this Mac nothing is written")
        Harnesses.appFolders = [base.appendingPathComponent("apps")]
        expect(CursorConnect.status() == .notConnected, "a Cursor with no mcp.json is not connected")
        let cu = CursorConnect.connect()
        expect(cu.ok && CursorConnect.status() == .connected("in ~/.cursor/mcp.json"), "connecting Cursor writes the entry", cu.message)
        expect((cursorServers()[N] as? [String: Any])?["command"] as? String == exe && (cursorServers()[N] as? [String: Any])?["args"] as? [String] == ["--mcp"], "... with this app as its command and --mcp", "\(cursorServers())")
        let alone = CursorConnect.disconnect()
        expect(alone.ok && !fm.fileExists(atPath: cursorFile.path) && CursorConnect.status() == .notConnected, "disconnecting takes away a file that held this entry alone", alone.message)
        try? fm.createDirectory(at: cursorFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? #"{"mcpServers": {"other": {"url": "https://example.com/mcp"}, "\#(N)": {"command": "/Applications/Other.app/Contents/MacOS/Greenroom", "args": ["--mcp"]}}, "theirs": 7}"#.write(to: cursorFile, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cursorFile.path)
        expect(CursorConnect.status() == .otherCopy("/Applications/Other.app/Contents/MacOS/Greenroom"), "an entry running another program is another copy", "\(CursorConnect.status())")
        expect(CursorConnect.connect().ok && CursorConnect.status().isConnected, "reconnect points the entry at this copy")
        expect((cursorServers()["other"] as? [String: Any])?["url"] as? String == "https://example.com/mcp" && cursorJSON()["theirs"] as? Int == 7, "the other entries and keys are kept", "\(cursorJSON())")
        expect(((try? fm.attributesOfItem(atPath: cursorFile.path))?[.posixPermissions] as? NSNumber)?.intValue == 0o600, "... and the file keeps its permissions")
        expect(CursorConnect.disconnect().ok && cursorServers()[N] == nil && cursorServers()["other"] != nil && CursorConnect.status() == .notConnected, "disconnect takes out this entry alone", "\(cursorServers())")
        let commented = "{\n  // my servers\n  \"mcpServers\": {}\n}\n"
        try? commented.write(to: cursorFile, atomically: true, encoding: .utf8)
        if case .unknown = CursorConnect.status() {} else { expect(false, "a file that is not plain JSON is not read as empty", "\(CursorConnect.status())") }
        expect(!CursorConnect.connect().ok && !CursorConnect.disconnect().ok && (try? String(contentsOf: cursorFile, encoding: .utf8)) == commented, "... and is left exactly as it is")
        try? fm.removeItem(at: cursorFile)

        // The screen's one button connects what is ticked, found and not connected, and nothing else.
        func onMain<T>(_ work: () -> T) -> T { DispatchQueue.main.sync(execute: work) }
        func wait(_ start: (@escaping () -> Void) -> Void) { let done = DispatchSemaphore(value: 0); onMain { start { done.signal() } }; done.wait() }
        let model = ConnectModel.shared
        ConnectModel.lookups = true
        plugin("✔ enabled")
        wait { model.refresh(then: $0) }
        expect(onMain { model.pending.map(\.id) } == ["codex", "cursor"] && onMain { model.connectedNames } == ["Claude Code"], "the screen offers to connect Codex and Cursor, and Claude Code is connected through the plugin", "\(onMain { model.rows.map { "\($0.id): \(String(describing: $0.link))" } })")
        onMain { model.toggle("cursor") }
        try? fm.removeItem(at: log); try? fm.removeItem(at: codexLog)
        wait { model.connectTicked(then: $0) }
        expect(onMain { model.connectedNames } == ["Claude Code", "Codex"] && !fm.fileExists(atPath: cursorFile.path) && !calls().contains { $0.hasPrefix("mcp add") },
               "the one button connects the ticked harness alone: Codex, not the unticked Cursor, and nothing more for Claude Code", "\(onMain { model.connectedNames })")
        onMain { model.toggle("cursor") }
        wait { model.connectTicked(then: $0) }
        expect(onMain { model.connectedNames } == ["Claude Code", "Codex", "Cursor"] && onMain { model.pending.isEmpty }, "ticked again, Cursor is connected too", "\(onMain { model.connectedNames })")
        expect(WaitingStage.statusText(client: nil, listening: true, connected: onMain { model.connectedNames }) == "Listening · Claude Code, Codex and Cursor connected", "the waiting stage names what is connected")

        // --- The skill and the command (docs/AGENT-FIRST-SPEC.md, A3) ---
        let home = base.appendingPathComponent("home")
        let shared = Skills.Place.agents, claudes = Skills.Place.claude
        func read(_ f: URL) -> String { (try? String(contentsOf: f, encoding: .utf8)) ?? "" }
        expect(shared.file.path == home.path + "/.agents/skills/greenroom/SKILL.md" && claudes.file.path == home.path + "/.claude/skills/greenroom/SKILL.md",
               "the check's skills are in a home of its own", shared.file.path)
        // What the model just did: Codex and Cursor each brought the skill, and Claude Code's is the plugin's.
        expect(Skills.state(shared) == .ours(asked: ["codex", "cursor"], current: true), "connecting Codex and Cursor wrote one skill, asked for by both", "\(Skills.state(shared))")
        expect(Skills.state(claudes) == .none, "Claude Code through the plugin gets no second skill")
        expect(onMain { model.rows.first { $0.id == "codex" }?.skill } == .ours(asked: ["codex", "cursor"], current: true) && onMain { model.rows.first { $0.id == "claude" }?.skillPlace } == nil,
               "the rows say so", "\(onMain { model.rows.map { "\($0.id): \(String(describing: $0.skill))" } })")
        expect(onMain { model.rows.first { $0.id == "cursor" }?.message ?? "" }.contains("~/.agents/skills/greenroom/SKILL.md"), "connecting says where the skill is", onMain { model.rows.first { $0.id == "cursor" }?.message ?? "" })
        // ... and its hooks. Claude Code's plugin here is one from before it had hooks, so its row offers them.
        expect(Hooks.state(.codex) == .ours(current: true) && Hooks.state(.cursor) == .ours(current: true) && Hooks.state(.claude) == .none,
               "connecting Codex and Cursor wrote each its hooks, and nothing in Claude Code's settings", "\(Hooks.state(.codex)) \(Hooks.state(.cursor)) \(Hooks.state(.claude))")
        expect(onMain { model.rows.first { $0.id == "codex" }?.hooks } == .ours(current: true) && onMain { model.rows.first { $0.id == "cursor" }?.hooksPlace } == .cursor
               && onMain { model.rows.first { $0.id == "claude" }?.hooks } == Hooks.State.none,
               "the rows say so", "\(onMain { model.rows.map { "\($0.id): \(String(describing: $0.hooks))" } })")
        expect(onMain { model.rows.first { $0.id == "codex" }?.message ?? "" }.contains("~/.codex/hooks.json") && onMain { model.rows.first { $0.id == "codex" }?.message ?? "" }.contains("/hooks"),
               "connecting Codex says where its hooks are, and to trust them", onMain { model.rows.first { $0.id == "codex" }?.message ?? "" })
        wait { model.addHooks("claude", then: $0) }
        expect(Hooks.state(.claude) == .ours(current: true) && onMain { model.rows.first { $0.id == "claude" }?.hooks } == .ours(current: true), "Add the Hooks writes Claude Code's", "\(Hooks.state(.claude))")
        wait { model.disconnect("cursor", then: $0) }
        expect(Hooks.state(.cursor) == .none && !fm.fileExists(atPath: Hooks.Place.cursor.file.path) && onMain { model.rows.first { $0.id == "cursor" }?.message ?? "" }.contains("hooks were removed"),
               "disconnecting Cursor takes its hooks out", onMain { model.rows.first { $0.id == "cursor" }?.message ?? "" })
        wait { model.connect("cursor", then: $0) }
        expect(Hooks.state(.cursor) == .ours(current: true), "... and connecting it again puts them back")
        try? fm.removeItem(at: Hooks.Place.claude.file)


        // The text: the plugin's, without what only the plugin has.
        let skillText = Skills.text() ?? ""
        expect(skillText.hasPrefix("---\nname: greenroom\ndescription: "), "the skill is named greenroom, as its folder is", String(skillText.prefix(40)))
        expect(!skillText.contains("$ARGUMENTS") && !skillText.contains("argument-hint") && !skillText.lowercased().contains("plugin"), "it has no plugin argument and does not speak of a plugin")
        expect(skillText.contains("`greenroom session`") && skillText.contains("`check`") && skillText.contains("Connect Agents"), "it names the tools, the command and where to connect again")
        expect(Skills.text(from: "---\nname: other\n---\nwords\n") == nil && Skills.text(from: nil) == nil, "a source the rewordings do not fit gives no text, not half of one")
        let written = read(shared.file)
        expect(written.hasPrefix(skillText) && written.hasSuffix("Asked for by: codex, cursor. -->\n") && written.components(separatedBy: "greenroom-skill:").count == 2,
               "the file is the text, then one line saying it is Greenroom's and who asked", String(written.suffix(120)))

        // Who asked: a name is added once, taken off alone, and the file goes with the last.
        expect(Skills.install(shared, for: "codex") == Skills.Result(ok: true, message: ""), "asking again changes nothing")
        wait { model.addSharedSkill(then: $0) }
        expect(Skills.state(shared) == .ours(asked: ["codex", "cursor", "you"], current: true) && onMain { model.sharedMessage } == "Written: ~/.agents/skills/greenroom/SKILL.md."
               && onMain { model.sharedSkill } == Skills.state(shared), "Add the Skill under another agent adds the person to it", "\(Skills.state(shared)) \(onMain { model.sharedMessage ?? "" })")
        wait { model.disconnect("codex", then: $0) }
        expect(Skills.state(shared) == .ours(asked: ["cursor", "you"], current: true) && onMain { model.rows.first { $0.id == "codex" }?.link } == .notConnected,
               "disconnecting Codex takes its name off and leaves the skill", "\(Skills.state(shared))")
        expect(onMain { model.rows.first { $0.id == "codex" }?.message ?? "" }.contains("stays: Cursor and you asked for it too"), "... and says who it stays for", onMain { model.rows.first { $0.id == "codex" }?.message ?? "" })
        expect(onMain { model.rows.first { $0.id == "cursor" }?.skill } == .ours(asked: ["cursor", "you"], current: true), "Cursor's row sees the change")
        wait { model.addSharedSkill(then: $0) }
        expect(onMain { model.sharedMessage } == "Already there: ~/.agents/skills/greenroom/SKILL.md." && !onMain { model.sharedFailed }, "... and a second time says it is there")
        wait { model.removeSharedSkill(then: $0) }
        expect(Skills.state(shared) == .ours(asked: ["cursor"], current: true) && (onMain { model.sharedMessage } ?? "").hasPrefix("The skill at"), "Remove It takes the person off", onMain { model.sharedMessage } ?? "")
        wait { model.disconnect("cursor", then: $0) }
        expect(Skills.state(shared) == .none && !fm.fileExists(atPath: shared.folder.path) && fm.fileExists(atPath: shared.folder.deletingLastPathComponent().path),
               "with the last name the file and its folder go, and the skills folder stays")
        expect(onMain { model.rows.first { $0.id == "cursor" }?.message ?? "" }.contains("was removed"), "... and the row says it was removed", onMain { model.rows.first { $0.id == "cursor" }?.message ?? "" })

        // An earlier Greenroom's text is brought up to date; looking never makes a file.
        wait { model.connect("codex", then: $0) }
        expect(Skills.state(shared) == .ours(asked: ["codex"], current: true), "connected again, Codex has its skill again")
        try? fm.removeItem(at: shared.file)
        wait { model.refresh(then: $0) }
        expect(Skills.state(shared) == .none && onMain { model.rows.first { $0.id == "codex" }?.skill } == Skills.State.none, "a skill the person deleted is not written back by looking: the row offers it")
        wait { model.addSkill("codex", then: $0) }
        expect(Skills.state(shared) == .ours(asked: ["codex"], current: true), "Add the Skill on the row writes it")
        let old = "---\nname: greenroom\n---\nan earlier text\n\n" + written.components(separatedBy: "\n").filter { $0.hasPrefix("<!-- greenroom-skill:") }.joined().replacingOccurrences(of: "codex, cursor", with: "you") + "\n"
        try? old.write(to: shared.file, atomically: true, encoding: .utf8)
        expect(Skills.state(shared) == .ours(asked: ["you"], current: false), "a file with Greenroom's line and other text is an earlier Greenroom's", "\(Skills.state(shared))")
        wait { model.refresh(then: $0) }
        expect(Skills.state(shared) == .ours(asked: ["codex", "you"], current: true) && read(shared.file).hasPrefix(skillText), "looking brings it to this copy's text and adds the connected harness", "\(Skills.state(shared))")
        // Disconnected outside Greenroom: looking takes the name off.
        codexRegistered(nil)
        wait { model.refresh(then: $0) }
        expect(Skills.state(shared) == .ours(asked: ["you"], current: true), "a harness disconnected outside Greenroom loses its name on the skill at the next look", "\(Skills.state(shared))")
        Skills.remove(shared, for: "you")
        expect(Skills.state(shared) == .none, "and the person's own goes when they remove it")

        // A skill somebody else wrote there is never touched.
        let theirs = "---\nname: greenroom\ndescription: mine\n---\nMy own notes.\n"
        try? fm.createDirectory(at: shared.folder, withIntermediateDirectories: true)
        try? theirs.write(to: shared.file, atomically: true, encoding: .utf8)
        expect(Skills.state(shared) == .theirs, "a file without Greenroom's line is somebody else's")
        let refused = Skills.install(shared, for: "codex")
        expect(!refused.ok && refused.message.contains("not Greenroom's") && read(shared.file) == theirs, "it is not written over", refused.message)
        expect(Skills.remove(shared, for: "codex") == Skills.Result(ok: true, message: "") && read(shared.file) == theirs, "... and not removed")
        Skills.refresh(shared)
        wait { model.connect("codex", then: $0) }
        expect(read(shared.file) == theirs && onMain { model.rows.first { $0.id == "codex" }?.link?.isConnected } == true && onMain { model.rows.first { $0.id == "codex" }?.skill } == .theirs
               && onMain { model.rows.first { $0.id == "codex" }?.message ?? "" }.contains("left as it is"), "connecting Codex beside it connects, leaves the file and says so", onMain { model.rows.first { $0.id == "codex" }?.message ?? "" })
        wait { model.addSharedSkill(then: $0) }
        expect(onMain { model.sharedFailed } && read(shared.file) == theirs, "Add the Skill is refused there too")
        wait { model.disconnect("codex", then: $0) }
        expect(read(shared.file) == theirs, "disconnecting leaves it as well")
        try? fm.removeItem(at: shared.folder)

        // Claude Code without the plugin has its skill in ~/.claude/skills; with the plugin, the plugin's.
        plugin(nil)
        registered(as: "\(N)")
        expect(Harnesses.claude.status().isConnected && Harnesses.claude.skill() == .claude, "Claude Code connected without the plugin takes its skill from ~/.claude/skills")
        expect(Harnesses.settleSkill(Harnesses.claude, .otherCopy("/x")) == nil && Harnesses.settleSkill(Harnesses.claude, .unknown("?")) == nil && Skills.state(claudes) == .none,
               "a harness on another copy, or one that did not answer, changes no skill")
        expect(Harnesses.settleSkill(Harnesses.claude, Harnesses.claude.status(), creating: false) == nil && Skills.state(claudes) == .none, "looking at a connected harness makes no file")
        let cs = Harnesses.settleSkill(Harnesses.claude, Harnesses.claude.status())
        expect(cs?.ok == true && Skills.state(claudes) == .ours(asked: ["claude"], current: true) && Skills.state(shared) == .none, "connected, it is written there and nowhere else", cs?.message ?? "")
        plugin("✔ enabled")
        expect(Harnesses.claude.status().isConnected && Harnesses.claude.skill() == nil, "with the plugin, the plugin has the skill")
        Harnesses.settleSkill(Harnesses.claude, Harnesses.claude.status(), creating: false)
        expect(Skills.state(claudes) == .none && !fm.fileExists(atPath: claudes.folder.path), "... and Greenroom's copy in ~/.claude/skills goes at the next look")
        plugin(nil)
        Harnesses.settleSkill(Harnesses.claude, Harnesses.claude.status())
        ClaudeConnect.repositoryOnlyOverride = true
        expect(Harnesses.settleSkill(Harnesses.claude, .notConnected) == nil && Skills.state(claudes).isOurs, "the Debug copy changes no skill")
        ClaudeConnect.repositoryOnlyOverride = false
        registered(as: nil)
        expect(Harnesses.settleSkill(Harnesses.claude, Harnesses.claude.status())?.message.contains("was removed") == true && Skills.state(claudes) == .none, "disconnected, it goes")
        plugin("✔ enabled")

        // The greenroom command: a link to the script inside this app, in a folder of the person's on their PATH.
        let fakeApp = base.appendingPathComponent("apps/Greenroom.app"), otherApp = base.appendingPathComponent("apps/Other Greenroom.app")
        for app in [fakeApp, otherApp] {
            let s = app.appendingPathComponent("Contents/Resources/bin/greenroom")
            try? fm.createDirectory(at: s.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "#!/bin/sh\necho greenroom \"$@\"\n".write(to: s, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.path)
        }
        let script = fakeApp.appendingPathComponent("Contents/Resources/bin/greenroom")
        let localBin = home.appendingPathComponent(".local/bin"), link = localBin.appendingPathComponent("greenroom")
        func dest() -> String? { try? fm.destinationOfSymbolicLink(atPath: link.path) }
        CommandLink.scriptOverride = script
        if case .unavailable(let why) = CommandLink.state() { expect(why.contains("~/.local/bin") && why.contains("PATH") && !why.contains("/usr/local/bin"), "with none of its folders on the PATH the command cannot be added, and the row says why", why) }
        else { expect(false, "with none of its folders on the PATH the command cannot be added", "\(CommandLink.state())") }
        expect(!CommandLink.install().ok && !fm.fileExists(atPath: localBin.path), "... and adding it writes nothing")
        expect(CommandLink.byHand == "sudo ln -sf \"\(script.path)\" /usr/local/bin/greenroom", "what to type instead is shown", CommandLink.byHand)
        ClaudeConnect.pathOverride = bin.path + ":" + localBin.path + ":/usr/bin:/bin"
        if case .unavailable = CommandLink.state() {} else { expect(false, "a folder on the PATH that does not exist is not made", "\(CommandLink.state())") }
        try? fm.createDirectory(at: localBin, withIntermediateDirectories: true)
        expect(CommandLink.state() == .available(link.path) && CommandLink.displayCommand(.available(link.path)) == "ln -sf \"\(script.path)\" \"\(link.path)\"",
               "with ~/.local/bin on the PATH it can be added there, and the command is shown first", "\(CommandLink.state())")
        wait { model.addCommand(then: $0) }
        expect(onMain { model.command } == .installed(link.path) && dest() == script.path && onMain { model.commandMessage ?? "" }.hasPrefix("Added") && !onMain { model.commandFailed },
               "Add links it to the script inside this app", "\(String(describing: onMain { model.command })) \(dest() ?? "no link")")
        let ran = ClaudeConnect.run(link.path, ["tools"], env: ["PATH": "/usr/bin:/bin"])
        expect(ran.status == 0 && ran.output.contains("greenroom tools"), "... and the link runs it", ran.output)
        expect(CommandLink.install() == CommandLink.Result(ok: true, message: "Already there: ~/.local/bin/greenroom."), "adding again says it is there", CommandLink.install().message)
        wait { model.removeCommand(then: $0) }
        expect(onMain { model.command } == .available(link.path) && dest() == nil && fm.fileExists(atPath: script.path), "Remove takes the link away and leaves the script")
        // Another program of that name is left alone.
        try? "#!/bin/sh\necho theirs\n".write(to: link, atomically: true, encoding: .utf8)
        expect(CommandLink.state() == .taken(link.path), "another program called greenroom on the PATH is seen", "\(CommandLink.state())")
        expect(!CommandLink.install().ok && !CommandLink.remove().ok && read(link) == "#!/bin/sh\necho theirs\n", "... and neither replaced nor removed")
        try? fm.removeItem(at: link)
        // A link into another copy of Greenroom is said so, and Point It Here moves it.
        let otherScript = otherApp.appendingPathComponent("Contents/Resources/bin/greenroom")
        try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: otherScript.path)
        expect(CommandLink.state() == .otherCopy(link.path, otherApp.path), "a link into another Greenroom.app is another copy's", "\(CommandLink.state())")
        expect(!CommandLink.remove().ok && dest() == otherScript.path, "Remove leaves another copy's link")
        expect(CommandLink.install().ok && dest() == script.path, "Point It Here moves it to this app", dest() ?? "no link")
        try? fm.removeItem(at: link)
        try? fm.removeItem(at: otherApp)
        try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: otherScript.path)
        expect(CommandLink.state() == .otherCopy(link.path, otherApp.path), "a link whose Greenroom.app is gone is still seen", "\(CommandLink.state())")
        expect(CommandLink.install().ok && dest() == script.path, "... and can be pointed here")
        try? fm.removeItem(at: link)
        CommandLink.scriptOverride = nil
        ClaudeConnect.pathOverride = bin.path + ":/usr/bin:/bin"

        ClaudeConnect.repositoryOnlyOverride = true
        expect(onMain { model.pending.isEmpty && model.connectedNames.isEmpty }, "the Debug copy's screen offers no harness to connect")
        registered(as: "\(N)")
        wait { model.refresh(then: $0) }
        expect(onMain { model.debugEntry } == .connected, "the Debug copy's screen sees its entry for every project")
        wait { model.removeDebugEntry(then: $0) }
        expect(onMain { model.debugEntry } == .notConnected && calls().contains("mcp remove --scope user \(N)"), "... and Remove It runs claude mcp remove --scope user \(N)")
        try? fm.removeItem(at: shared.folder)
        wait { model.addSharedSkill(then: $0) }
        wait { model.addCommand(then: $0) }
        expect(Skills.state(shared) == .none, "the Debug copy writes no skill and adds no command")
        ClaudeConnect.repositoryOnlyOverride = false
        ConnectModel.lookups = false

        // --- Hooks: each harness's file, and the status they give (docs/AGENT-FIRST-SPEC.md, A4) ---
        HooksCheck.cases(base: base) { expect($0, $1, $2) }

        // --- What agents are answered ---
        AnswersCheck.cases { expect($0, $1, $2) }

        expect(ConnectModel.displayName(client: "claude-code") == "Claude Code" && ConnectModel.displayName(client: "codex-mcp-client") == "Codex" && ConnectModel.displayName(client: "my-agent") == "my-agent",
               "an MCP client's name reads as the harness the person knows")

        if failures == 0 { try? fm.removeItem(at: base) }
        say(failures == 0 ? "done" : "stopped with \(failures) failure(s)")
        print("connect check: " + (failures == 0 ? "PASS" : "FAIL"))
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }
}
