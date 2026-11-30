import AppKit
import SwiftUI

/// `Greenroom --scripts-check DIR APK`: per-device app data, variables and scripts against real simulators, with
/// the engine's state in DIR/scripts-check/engine-state and variables in memory (never the Keychain). One
/// `[greenroom] scripts: PASS|FAIL ...` line per expectation, then `done` or `failed`.
enum ScriptsCheck {
    static func run(workbench wb: Workbench, dir: URL, apk: URL) {
        Task { @MainActor in
            let fm = FileManager.default
            var failures = 0
            func say(_ s: String) { fputs("[greenroom] scripts: \(s)\n", stdout); fflush(stdout) }
            func expect(_ what: String, _ ok: Bool, _ detail: String = "") {
                say((ok ? "PASS " : "FAIL ") + what + (ok || detail.isEmpty ? "" : " (\(detail))"))
                if !ok { failures += 1 }
            }
            @MainActor func wait(_ what: String, _ seconds: Double = 180, _ cond: @MainActor () -> Bool) async -> Bool {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { if cond() { return true }; try? await Task.sleep(nanoseconds: 200_000_000) }
                say("timed out waiting for \(what)")
                return false
            }
            @MainActor func finish() { say(failures == 0 ? "done" : "failed (\(failures))"); NSApp.terminate(nil) }
            func ready(_ s: Simulator?) -> Bool { s?.state == .running && (s?.framesShown ?? 0) > 0 }
            let data = Engine.shared.engineState.appendingPathComponent("cache/data", isDirectory: true)
            func slots() -> [String] {
                ((try? fm.contentsOfDirectory(at: data, includingPropertiesForKeys: nil)) ?? []).flatMap { pkg in
                    ((try? fm.contentsOfDirectory(atPath: pkg.path)) ?? []).filter { !$0.hasSuffix(".device") }
                }
            }
            func slot(_ s: Simulator) -> String? { DevHooks.value("--data-slots", in: s.options) }

            // 1. A plain launch runs on the phone's own slot.
            guard let first = wb.open(apk, remember: false), await wait("the first frame", 240, { ready(first) }) else { expect("the APK opens", false); return finish() }
            expect("a plain launch uses the phone's data slot", slot(first) == "gdphone", first.options.joined(separator: " "))
            expect("... which the engine keeps as gdphone-0", slots().contains("gdphone-0"), slots().joined(separator: ","))

            // 2. Variables (in memory here) reach a script; a secret one is masked in what comes back.
            let secret = "hunter2-\(Int.random(in: 1000...9999))"
            do {
                try Variables.shared.set(.init(name: "GR_CHECK_SECRET", value: secret, secret: true))
                try Variables.shared.set(.init(name: "GR_CHECK_PLAIN", value: "hello", secret: false))
            } catch { expect("variables are stored", false, error.localizedDescription) }
            expect("a reserved name is refused", (try? Variables.shared.set(.init(name: "GREENROOM_X", value: "1", secret: false))) == nil)
            expect("PATH is refused", !Variables.isValid("PATH") && Variables.isValid("LOGIN_EMAIL"))

            let scripts = dir.appendingPathComponent("scripts-check/scripts", isDirectory: true)
            try? fm.createDirectory(at: scripts, withIntermediateDirectories: true)
            func write(_ name: String, _ body: String) -> Scripts.Script {
                let url = scripts.appendingPathComponent(name)
                try? fm.removeItem(at: url)
                fm.createFile(atPath: url.path, contents: Data(("#!/bin/bash\nset -eu\n" + body).utf8), attributes: [.posixPermissions: 0o700])
                return Scripts.Script(url: url, fromWorktree: false)
            }
            func runIt(_ s: Scripts.Script, on sim: Simulator, timeout: TimeInterval = 60) async -> ScriptRun.Outcome? {
                guard let r = ScriptRun(script: s, sim: sim, worktree: nil) else { return nil }
                return await Task.detached { r.runSync(timeout: timeout) }.value
            }

            let good = write("good.sh", """
                echo "plain=$GR_CHECK_PLAIN secret=$GR_CHECK_SECRET device=$GREENROOM_DEVICE"
                gr ping
                gr wait "FAB clicks" 30
                gr type "typed by gr"
                echo "on screen: $(gr nodes | cut -c1-60)"
                """)
            if let o = await runIt(good, on: first) {
                let out = o.output.joined(separator: "\n")
                expect("a script runs to exit 0", o.code == 0, out)
                expect("... with the variables", out.contains("plain=hello") && out.contains("device=phone"), out)
                expect("... a secret masked in its output", out.contains("secret=••••") && !out.contains(secret), out)
                expect("... and gr reaches the simulator", out.contains("on screen: [") && !out.contains("gr: "), out)
            } else { expect("a script starts", false) }

            let bad = write("bad.sh", "gr wait \"NOT ON ANY SCREEN\" 2\n")
            if let o = await runIt(bad, on: first) {
                expect("a script whose wait fails exits non-zero", (o.code ?? 0) != 0, o.output.joined(separator: "\n"))
                expect("... and says why", o.output.contains { $0.contains("did not appear within 2 s") }, o.output.joined(separator: "\n"))
            } else { expect("the failing script starts", false) }

            // 2b. A 1Password reference is read by `op` when the script starts (a stand-in op here), masked like any
            //     secret; one that cannot be read stops the script before it starts; builds never get one.
            let fakeOp = scripts.appendingPathComponent("op")
            try? fm.removeItem(at: fakeOp)
            fm.createFile(atPath: fakeOp.path, contents: Data(#"""
                #!/bin/bash
                [ "$1 $2" = "read --no-newline" ] || { echo "[ERROR] 2026/11/21 10:00:00 unexpected arguments" >&2; exit 2; }
                case $3 in
                  op://Private/Check/password) printf 'from-1password-%s' 4242 ;;
                  *) echo "[ERROR] 2026/11/21 10:00:00 could not read secret '$3': item not found" >&2; exit 1 ;;
                esac
                """#.utf8), attributes: [.posixPermissions: 0o700])
            OnePassword.cliOverride = fakeOp.path
            do {
                try Variables.shared.set(.init(name: "GR_CHECK_OP", value: "op://Private/Check/password", secret: false))
            } catch { expect("a 1Password reference is stored", false, error.localizedDescription) }
            let opRow = Variables.shared.names().first { $0.name == "GR_CHECK_OP" }
            expect("a 1Password reference is kept as one, and secret", opRow?.onePassword == true && opRow?.secret == true)
            let opScript = write("op.sh", """
                [ "$GR_CHECK_OP" = "from-1password-4242" ] && echo "resolved=yes value=$GR_CHECK_OP" || echo "resolved=no"
                """)
            if let o = await runIt(opScript, on: first) {
                let out = o.output.joined(separator: "\n")
                expect("a script gets the value 1Password holds", o.code == 0 && out.contains("resolved=yes"), out)
                expect("... masked in its output", out.contains("value=••••") && !out.contains("4242"), out)
            } else { expect("the 1Password script starts", false) }
            try? Variables.shared.set(.init(name: "GR_CHECK_OP", value: "op://Private/Gone/password", secret: true))
            if let o = await runIt(opScript, on: first) {
                expect("a reference 1Password cannot read stops the script before it runs",
                       o.code == nil && (o.failure ?? "").contains("GR_CHECK_OP could not be read from 1Password: could not read secret") && o.output.isEmpty,
                       o.failure ?? o.output.joined(separator: "\n"))
            } else { expect("the failing 1Password script starts", false) }
            Variables.shared.remove("GR_CHECK_OP")
            OnePassword.cliOverride = nil

            // 3. Approvals follow the file's contents.
            Scripts.approve(good, true)
            expect("an allowed script may be run by agents", Scripts.approval(good) == .yes)
            _ = write("good.sh", "echo changed\n")
            expect("... and not once it has changed", Scripts.approval(good) == .changed)
            Scripts.approve(good, false)
            expect("... nor once disallowed", Scripts.approval(good) == .no)
            expect("a worktree's script is never an agent's", Scripts.approval(Scripts.Script(url: good.url, fromWorktree: true)) == .no)

            // 3a. A sequence runs a script on the same terms as run_script: allowed as it is now, checked when its turn comes.
            let tools = wb.agentTools ?? AgentTools()
            func sequence(_ steps: [[String: Any]]) async -> (text: String, failed: Bool) {
                await Task.detached {
                    do { return ((try tools.call("sequence", ["steps": steps])).first?["text"] as? String ?? "", false) }
                    catch { return ((error as? AgentTools.Failure)?.message ?? "\(error)", true) }
                }.value
            }
            Scripts.prepareFolder()
            func agentScript(_ name: String, _ body: String) -> Scripts.Script {
                let s = Scripts.Script(url: Scripts.folder.appendingPathComponent(name), fromWorktree: false)
                try? fm.removeItem(at: s.url)
                fm.createFile(atPath: s.url.path, contents: Data(("#!/bin/bash\nset -eu\n" + body).utf8), attributes: [.posixPermissions: 0o700])
                return s
            }
            let seen = agentScript("seen.sh", "echo \"secret=$GR_CHECK_SECRET\"\n"), later = agentScript("later.sh", "echo later\n")
            var r = await sequence([["tool": "back"], ["tool": "run_script", "name": "seen.sh"]])
            expect("a sequence with a script that is not allowed runs no step", r.failed && r.text.hasPrefix("nothing was run. Step 2 of 2: seen.sh is not allowed"), r.text)
            Scripts.approve(seen, true); Scripts.approve(later, true)
            r = await sequence([["tool": "run_script", "name": "seen.sh"], ["tool": "check", "visible": ["FAB clicks"]]])
            expect("a sequence runs an allowed script, its secrets masked", !r.failed && r.text.contains("secret=••••") && !r.text.contains(secret) && r.text.contains("2 check: PASS"), r.text)
            let edits = agentScript("edits.sh", "echo 'echo edited' >> \"\(later.url.path)\"\n")
            Scripts.approve(edits, true)
            r = await sequence([["tool": "run_script", "name": "edits.sh"], ["tool": "run_script", "name": "later.sh"], ["tool": "back"]])
            expect("... and refuses one that changed while the sequence ran", r.failed && r.text.contains("stopped at step 2 of 3 (run_script): later.sh has changed") && r.text.contains("not run: 3 back"), r.text)
            let exits = agentScript("exits.sh", "exit 3\n")
            Scripts.approve(exits, true)
            r = await sequence([["tool": "run_script", "name": "exits.sh"], ["tool": "back"]])
            expect("a script that exits non-zero stops it", r.failed && r.text.contains("FAILED, exit 3") && r.text.contains("not run: 2 back"), r.text)
            // Paused and resumed while it waits: the next step was meant for a screen the person may have changed.
            let flip = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000); tools.paused = true
                try? await Task.sleep(nanoseconds: 1_000_000_000); tools.paused = false
            }
            let started = Date()
            r = await sequence([["tool": "wait_for", "text": "NOT ON ANY SCREEN", "timeout_ms": 60000], ["tool": "back"]])
            await flip.value
            expect("pausing ends a sequence that waits, at once", r.failed && r.text.contains("paused the agent") && r.text.contains("not run: 2 back") && Date().timeIntervalSince(started) < 20, r.text)
            for s in [seen, later, edits, exits] { Scripts.approve(s, false); try? fm.removeItem(at: s.url) }

            // 3a'. A script an agent proposes: nothing runs before the person approves what they read, and then it
            //      runs only as read, with the variables ticked and a narrower control channel.
            let store = ScriptProposals.shared
            store.reset(forget: true)
            try? Variables.shared.set(.init(name: "GR_CHECK_OTHER", value: "other-\(secret)", secret: true))
            func call(_ tool: String, _ args: [String: Any]) async -> (text: String, failed: Bool) {
                await Task.detached {
                    do { return ((try tools.call(tool, args)).first?["text"] as? String ?? "", false) }
                    catch { return ((error as? AgentTools.Failure)?.message ?? "\(error)", true) }
                }.value
            }
            func propose(_ name: String, _ body: String, _ vars: [String] = []) async -> (text: String, failed: Bool) {
                await call("propose_script", ["name": name, "body": body, "variables": vars, "why": "to check"])
            }
            let head = "#!/bin/bash\nset -u\n"
            for (what, name, body, vars) in [
                ("a path", "../x.sh", head, []), ("a hidden name", ".x.sh", head, []), ("a note's name", "x.txt", head, []), ("no #!", "x.sh", "echo hi", []),
                ("a right-to-left override", "x.sh", head + "echo \u{202e}hi", []), ("a zero-width space", "x.sh", head + "echo\u{200b}", []),
                ("a carriage return", "x.sh", head + "evil\rgood", []), ("an escape", "x.sh", head + "\u{1b}[2K", []), ("a no-break space", "x.sh", head + "a\u{a0}b", []),
                ("too much to read", "x.sh", head + String(repeating: "#", count: 16_384), []), ("a reserved variable", "x.sh", head, ["PATH"])] as [(String, String, String, [String])] {
                r = await propose(name, body, vars)
                expect("a proposal with \(what) is refused", r.failed && store.pending.isEmpty, r.text)
            }
            let mine = agentScript("mine.sh", "echo mine\n")
            r = await propose("mine.sh", head + "echo not mine\n")
            try? fm.removeItem(at: mine.url)
            expect("the owner's own script cannot be proposed over", r.failed && r.text.contains("owner's own script"), r.text)
            let body1 = head + """
                echo "asked=${GR_CHECK_SECRET:-unset} other=${GR_CHECK_OTHER:-unset} plain=${GR_CHECK_PLAIN:-unset} scripts=${GREENROOM_ENGINE_SCRIPTS:-unset} shell=${GR_CHECK_SHELL:-unset}"
                gr ping; gr wait "FAB clicks" 20 && echo waited
                gr network list || echo no-traffic
                gr network detail 1 || echo no-detail
                gr quit || echo no-quit
                gr shot x.png || echo no-shot
                exec 4<>/dev/tcp/127.0.0.1/$GREENROOM_CONTROL_PORT; echo "network list" >&4; IFS= read -r a <&4; echo "unauthorised: $a"

                """
            r = await propose("proposed.sh", body1, ["GR_CHECK_SECRET", "GR_CHECK_OTHER"])
            expect("a proposal waits for the owner", !r.failed && r.text.contains("waits for the owner") && store.pending.map(\.name) == ["proposed.sh"], r.text)
            expect("... and is no script yet", !fm.fileExists(atPath: Scripts.folder.appendingPathComponent("proposed.sh").path))
            r = await call("run_script", ["name": "proposed.sh"])
            expect("... that run_script refuses", r.failed && r.text.contains("no script proposed.sh"), r.text)
            r = await call("scripts", [:])
            expect("scripts says it waits", r.text.contains("proposed.sh: proposed, waits for the owner"), r.text)
            store.reset(forget: false)
            expect("it still waits after a restart", store.pending.map(\.name) == ["proposed.sh"])
            if let p = store.pending.first {
                let model = ScriptReviewModel(proposal: p, again: false)
                expect("no secret is ticked to begin with", model.ticked.isEmpty && model.variables.map(\.note) == ["secret", "secret"], model.variables.map(\.note).joined(separator: "|"))
                let shown = NSHostingView(rootView: ScriptReviewView(model: model))
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
                shown.sizingOptions = []
                win.contentView = shown
                shown.layoutSubtreeIfNeeded()
                try? await Task.sleep(nanoseconds: 500_000_000)
                if let rep = shown.bitmapImageRepForCachingDisplay(in: shown.bounds) {
                    shown.cacheDisplay(in: shown.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("review.png"))
                }
                model.ticked = ["GR_CHECK_SECRET"]
                model.approve()
                expect("approving takes it out of what waits", model.problem == nil && store.pending.isEmpty, model.problem ?? "")
            }
            let proposed = Scripts.Script(url: Scripts.folder.appendingPathComponent("proposed.sh"), fromWorktree: false)
            expect("an approved proposal may be run by agents", Scripts.approval(proposed) == .yes)
            r = await call("run_script", ["name": "proposed.sh"])
            expect("it gets the variable ticked, masked, and no other", r.text.contains("asked=•••• other=unset plain=unset scripts=unset shell=unset") && !r.text.contains(secret), r.text)
            expect("... and gr drives the simulator", r.text.contains("waited"), r.text)
            expect("... but not the traffic, quit or files", ["no-traffic", "no-detail", "no-quit", "no-shot"].allSatisfy { r.text.contains($0) } && ready(first), r.text)
            expect("... whose channel wants its token first", r.text.contains("unauthorised: error"), r.text)
            if let o = await runIt(proposed, on: first) {
                expect("run by the person it gets no more", o.output.joined().contains("other=unset plain=unset"), o.output.joined(separator: "\n"))
            } else { expect("the person can run it", false) }
            r = await propose("proposed.sh", body1, ["GR_CHECK_SECRET", "GR_CHECK_OTHER"])
            expect("the same proposal again has nothing to ask", !r.failed && r.text.contains("approved as it is"), r.text)
            // An edit: the approved one stays until the new one is approved, and what is approved is what was shown.
            r = await propose("proposed.sh", head + "echo two\n")
            let shownTwo = store.pending.first
            r = await propose("proposed.sh", head + "echo three\n")
            expect("an edited proposal waits again, the approved one as it was", r.text.contains("in place of") && Scripts.approval(proposed) == .yes && ((try? String(contentsOf: proposed.url, encoding: .utf8)) == body1), r.text)
            if let shownTwo {
                try? store.accept(shownTwo, variables: ["GR_CHECK_OTHER"])
                expect("approving writes what was shown, not what came since", (try? String(contentsOf: proposed.url, encoding: .utf8)) == shownTwo.body && store.pending.first?.body.contains("three") == true)
                expect("... and a variable it did not name is not given", (try? Scripts.grant("proposed.sh"))??.variables == [])
            } else { expect("the edit waits", false) }
            if let three = store.pending.first { store.decline(three) }
            r = await propose("proposed.sh", head + "echo three\n")
            expect("a declined proposal is not asked again", r.failed && r.text.contains("declined") && store.pending.isEmpty, r.text)
            // Changed on disk: nobody runs it until the person has read it again.
            try? Data((head + "echo \"changed $GR_CHECK_OTHER\"\n").utf8).write(to: proposed.url)
            r = await call("run_script", ["name": "proposed.sh"])
            expect("changed since, an agent cannot run it", r.failed && r.text.contains("has changed"), r.text)
            if let o = await runIt(proposed, on: first) { expect("... nor does the person's click", (o.failure ?? "").contains("has changed since you approved it") && o.output.isEmpty, o.failure ?? "ran") }
            r = await propose("proposed.sh", head + "echo four\n")
            expect("... and it cannot be proposed over", r.failed && r.text.contains("has changed"), r.text)
            Scripts.approve(proposed, true)
            expect("the switch alone does not allow it", Scripts.approval(proposed) == .changed)
            try? Scripts.approveRead("proposed.sh", body: (try? String(contentsOf: proposed.url, encoding: .utf8)) ?? "", variables: ["GR_CHECK_OTHER"])
            expect("read again and approved, it may run", Scripts.approval(proposed) == .yes && (try? Scripts.grant("proposed.sh"))??.variables == [])
            Scripts.approve(proposed, false)
            expect("switched off, it is still narrow", Scripts.approval(proposed) == .no && (try? Scripts.grant("proposed.sh"))??.proposed == true)
            for (c, ok) in [("nodes", true), ("tap 1 2", true), ("key ENTER", true), ("open myapp://x", true), ("type64 aGk=", true), ("network detail 1", false), ("tap 1 2\nquit", false), ("quit", false), ("shot x", false), ("open x", false), ("key ENTER; quit", false), ("nodes\n", false)] {
                expect("the channel \(ok ? "takes" : "refuses") \(c.debugDescription)", ScriptChannel.allows(c) == ok)
            }
            Variables.shared.remove("GR_CHECK_OTHER")
            try? fm.removeItem(at: proposed.url)
            store.reset(forget: true)

            // 3b. Quick sign-in: a screen is known again by its activity and texts, not by what was typed.
            func node(_ text: String = "", hint: String = "", field: Bool = false, password: Bool = false) -> ScreenNode {
                var n = ScreenNode(); n.text = text; n.hint = hint; n.field = field; n.password = password; return n
            }
            let act = "com.example.percy.MainActivity"
            let login = SignInOffers.Print(activity: act, nodes: [node("PERCYSAFE"), node("Tailscale Active"), node("Server URL"),
                node(hint: "Enter Server URL", field: true), node(hint: "Username", field: true), node(hint: "Password", field: true, password: true),
                node("Connect"), node("Weather, Atlas, Fitness and Finance")])
            let typed = SignInOffers.Print(activity: act, nodes: [node("PERCYSAFE"), node("Tailscale Active"), node("Server URL"),
                node("nvr.tail1234.ts.net", hint: "Enter Server URL", field: true), node("ann", hint: "Username", field: true),
                node("••••••", hint: "Password", field: true, password: true), node("Connect"), node("Weather, Atlas, Fitness and Finance")])
            let home = SignInOffers.Print(activity: act, nodes: [node("Cameras"), node("Front door"), node("Garage"), node("Settings")])
            let other = SignInOffers.Print(activity: "com.example.other.MainActivity", nodes: login.anchors.map { node($0) } + [node(password: true)])
            expect("a sign-in screen looks like one", login.looksLikeSignIn && !home.looksLikeSignIn)
            expect("typed text is not part of a screen's fingerprint", !typed.anchors.contains("ann") && !typed.anchors.contains("nvr.tail1234.ts.net"), typed.anchors.joined(separator: "|"))
            expect("the sign-in screen with text typed is the same screen", login.matches(typed) && typed.matches(login))
            expect("the screen after signing in is not", !login.matches(home))
            expect("another app's screen with the same texts is not", !login.matches(other))
            let offers = SignInOffers(file: nil)
            expect("an offer is saved once per screen and script", offers.add(good, on: login) && !offers.add(good, on: typed) && offers.offers.count == 1)
            expect("... and found on that screen only", offers.offers(for: typed).count == 1 && offers.offers(for: home).isEmpty)
            expect("a script named sign-in-percysafe.sh reads as Sign in to Percysafe",
                   QuickSignIn.title(Scripts.Script(url: URL(fileURLWithPath: "/x/sign-in-percysafe.sh"), fromWorktree: false)) == "Sign in to Percysafe")

            // 4. A second phone of the same APK while the first runs starts on a clone, gone once it has exited.
            guard let second = wb.openBeside(apk: apk, device: "phone"), await wait("the second phone", 240, { ready(second) }) else {
                expect("a second phone opens", false); return finish()
            }
            let clone = slot(second) ?? ""
            expect("a second phone runs on a clone of the phone's data", clone.hasPrefix("gc"), second.options.joined(separator: " "))
            expect("... whose folder exists", slots().contains(clone + "-0"), slots().joined(separator: ","))

            // 5. Another device has its own slot.
            guard let tablet = wb.openBeside(apk: apk, device: "tablet"), await wait("the tablet", 240, { ready(tablet) }) else {
                expect("a tablet opens", false); return finish()
            }
            expect("a tablet uses its own slot", slot(tablet) == "gdtablet", tablet.options.joined(separator: " "))

            Engine.shared.close(second)
            let gone = await wait("the clone's removal", 40, { !slots().contains(clone + "-0") })
            expect("the clone's data is removed after its simulator exits", gone, slots().joined(separator: ","))
            expect("... and the phone's own data stays", slots().contains("gdphone-0"))

            // 6. A fresh launch never touches the device's data.
            guard let fresh = wb.open(apk, remember: false, options: ["--fresh"]), await wait("the fresh launch", 240, { ready(fresh) }) else {
                expect("a fresh launch opens", false); return finish()
            }
            expect("a fresh launch runs on a throwaway slot", slot(fresh)?.hasPrefix("gf") == true, fresh.options.joined(separator: " "))

            Variables.shared.remove("GR_CHECK_SECRET")
            Variables.shared.remove("GR_CHECK_PLAIN")
            expect("variables are removed", Variables.shared.names().isEmpty)
            finish()
        }
    }
}
