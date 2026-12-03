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

            // Its sound: the toolbar's button, and what another (an agent, the palette) sets, which the button then shows.
            expect("a plain launch plays its sound", await wait("the engine's word on its sound", 20, { first.audio == .on && wb.debugMute == (false, true) }))
            wb.debugPressMute()
            expect("the mute button mutes it, and shows it", await wait("the mute", 20, { first.audio == .mute && wb.debugMute == (true, true) }))
            first.send("audio on")
            expect("... and shows an unmute that came another way", await wait("the unmute", 20, { first.audio == .on && wb.debugMute == (false, true) }))

            // The serial that came with a checkpoint's copy: an option of that launch alone (not of Open Beside As, or a comparison).
            var record = Checkpoints.Record(name: "c", package: "p", date: Date(), apk: "a.apk", signers: [], biometrics: "auto", serial: "KEPT")
            let launched = ["--appearance", "dark"] + Checkpoints.options(record, slot: "gc12345678", own: ["--device", "phone"])
            expect("a checkpoint's launch has its serial and biometrics", launched == ["--appearance", "dark", "--serial", "KEPT", "--data-slots", "gc12345678", "--biometrics", "auto", "--device", "phone"], launched.joined(separator: " "))
            expect("... which a launch that names its own wins over", Checkpoints.options(record, slot: "gc1", own: ["--serial", "MINE"]) == ["--data-slots", "gc1", "--biometrics", "auto", "--serial", "MINE"])
            expect("... and which goes with its data", Checkpoints.withoutSerial(launched) == ["--appearance", "dark", "--data-slots", "gc12345678", "--biometrics", "auto", "--device", "phone"], Checkpoints.withoutSerial(launched).joined(separator: " "))
            let ownSerial = ["--serial", "KEPT", "--data-slots", "gc87654321"]
            expect("a serial that came with no checkpoint stays", Checkpoints.withoutSerial(ownSerial) == ownSerial && Checkpoints.withoutSerial(["--data-slots", "gdphone", "--serial", "A"]) == ["--data-slots", "gdphone", "--serial", "A"])
            record.serial = nil
            expect("one with no serial adds none", !Checkpoints.options(record, slot: "gc1", own: []).contains("--serial"))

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
            // 3a''. A text that goes while a check waits for the screen to settle (#161): seen as it began, so it counts.
            func leaving(_ steps: [[String: Any]]) async -> (text: String, failed: Bool) {
                AgentTools.beforeCheckSettles = { s in
                    guard let (x, y) = tools.nodes(s).first(where: { $0.label == "Trips" })?.center else { return }
                    _ = s.sendSync("tap \(x) \(y)")
                }
                let r = await sequence(steps)
                AgentTools.beforeCheckSettles = nil
                _ = await sequence([["tool": "tap", "text": "Home"], ["tool": "wait_for", "text": "FAB clicks"]])
                return r
            }
            r = await leaving([["tool": "wait_for", "text": "FAB clicks"], ["tool": "check", "visible": ["FAB clicks"]]])
            expect("a check passes on a text that goes before the screen settles, and says so",
                   !r.failed && r.text.contains("2 check: PASS") && r.text.contains("gone when the screen settled: \"FAB clicks\""), r.text)
            r = await leaving([["tool": "check", "visible": ["Italian vacation"], "absent": ["FAB clicks"]]])
            expect("... and on one that comes only then, with what must be absent asked of the settled screen",
                   !r.failed && r.text.contains("1 check: PASS") && !r.text.contains("gone when the screen settled"), r.text)
            r = await leaving([["tool": "check", "absent": ["Italian vacation"]]])
            expect("... which fails when it has come by then", r.text.contains("1 check: FAIL") && r.text.contains("on screen but should not be: \"Italian vacation\""), r.text)
            // A slowed transition (20 times) is still moving when a tap gives up settling: the wait before a check adds no settling of its own.
            r = await sequence([["tool": "set", "setting": "animscale", "value": "20"], ["tool": "tap", "text": "Trips"], ["tool": "wait_for", "text": "Italian vacation"],
                                ["tool": "check", "visible": ["Italian vacation"]]])
            // Whatever it answered, the steps below are on the first screen at the usual speed.
            _ = await sequence([["tool": "set", "setting": "animscale", "value": "1"]])
            _ = await sequence([["tool": "tap", "text": "Home"], ["tool": "wait_for", "text": "FAB clicks"]])
            expect("a wait_for before a check leaves the settling to it", !r.failed && r.text.contains("2 tap: ") && r.text.contains("tapped \"Trips\" (still animating)")
                   && r.text.contains("3 wait_for: ") && !r.text.contains(" ms (still animating)") && r.text.contains("4 check: PASS"), r.text)
            // `exact`: a label that begins with the text is not it, and neither is the text in another case.
            r = await sequence([["tool": "check", "visible": ["fab CLICKS"]], ["tool": "check", "visible": ["Add", "Trips"], "absent": ["FAB clicks", "add", "ADD"], "exact": true],
                                ["tool": "wait_for", "text": "Add", "exact": true], ["tool": "wait_for", "text": "add", "exact": true, "gone": true]])
            expect("check and wait_for match part of a text in any case, and with exact the whole text as written", !r.failed && r.text.contains("all 4 steps ran"), r.text)
            r = await sequence([["tool": "check", "visible": ["trips"], "exact": true]])
            expect("... so one in another case is not on screen", r.text.contains("1 check: FAIL") && r.text.contains("not on screen: \"trips\""), r.text)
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
            // The person is told in the window, and stays told until they answer (#224).
            expect("the top bar says it waits, and the toast what for", await wait("the scripts chip", 10, {
                wb.scriptsText == "proposed.sh to approve" && wb.toast.text.contains("An agent proposed the script proposed.sh: to check")
            }), "\(wb.scriptsText ?? "no chip") | \(wb.toast.text)")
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
                expect("... and out of the top bar", await wait("the chip to go", 10, { wb.scriptsText == nil }), wb.scriptsText ?? "")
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
            let toldReplaced = await wait("the toast", 10, { wb.toast.text.contains("An agent replaced the script proposed.sh that waits: to check") })
            expect("... which the person is told replaced the one that waited", toldReplaced && store.pending.first?.replaced == true && shownTwo?.replaced == false
                && store.pending.first.map(ScriptsChip.line)?.hasSuffix("(replaces the one that waited)") == true, wb.toast.text)
            (NSApp.delegate as? AppDelegate)?.captureWindow(to: dir.appendingPathComponent("scripts-chip-replaced.png"))
            r = await propose("second.sh", head + "echo second\n")
            expect("two that wait are counted in the top bar", await wait("the count", 10, { wb.scriptsText == "2 scripts to approve" }), wb.scriptsText ?? "no chip")
            // The window as the person sees it, for whoever looks at this check's pictures.
            (NSApp.delegate as? AppDelegate)?.captureWindow(to: dir.appendingPathComponent("scripts-chip-two.png"))
            if let second = store.pending.first(where: { $0.name == "second.sh" }) { store.decline(second) }
            expect("... and one answered leaves the other", await wait("the count", 10, { wb.scriptsText == "proposed.sh to approve" }), wb.scriptsText ?? "no chip")
            let threeID = store.pending.first?.id
            r = await propose("proposed.sh", head + "echo three\n")
            expect("the same proposal again replaces nothing", !r.failed && !r.text.contains("in place of") && store.pending.map(\.id) == [threeID].compactMap { $0 } && store.pending.first?.replaced == true, r.text)
            if let shownTwo {
                try? store.accept(shownTwo, variables: ["GR_CHECK_OTHER"])
                expect("... and once what it replaced is approved, it replaces nothing", store.pending.first?.replaced == false)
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

            // 3a''. Of the app's traffic a proposed script reads one field of a named address, when the proposal names
            //       it and the person ticks it; and the review marks where the script uses the network itself.
            let codeURL = "https://signin.example.invalid/device/code"
            func read(_ address: String, _ field: String) -> TrafficRead { TrafficRead(address: address, field: field) }
            for (what, bad) in [("a query", [read(codeURL + "?x=1", "a")]), ("a host that is a pattern", [read("https://*.example.invalid/code", "a")]),
                                ("all of a host", [read("https://signin.example.invalid/*", "a")]), ("a * for the rest of a word", [read("https://signin.example.invalid/v1/sess*", "a")]),
                                ("a line's end after it", [read(codeURL + "\n", "a")]), ("a field with a line's end after it", [read(codeURL, "a\n")]), ("no scheme", [read("signin.example.invalid/code", "a")]),
                                ("a field that is no name", [read(codeURL, "a b")]), ("a field that is a pattern", [read(codeURL, "*")]),
                                ("the same read twice", [read(codeURL, "a"), read(codeURL, "a")]), ("six reads", (1...6).map { read(codeURL, "f\($0)") })] as [(String, [TrafficRead])] {
                expect("reads with \(what) are refused", (try? TrafficRead.validate(bad)) == nil)
            }
            expect("a read of a field of an address is taken", (try? TrafficRead.validate([read(codeURL, "device_code"), read("http://10.0.2.2:8080/v1/sessions/*", "data.session.id")])) != nil)
            let one = read(codeURL, "device_code"), rest = read("https://signin.example.invalid/v1/sessions/*", "id")
            expect("an address is its scheme, host, port and path, whatever the query",
                   one.matches(codeURL) && one.matches(codeURL + "?client=7") && one.matches("https://SIGNIN.example.invalid:443/device/code")
                   && !one.matches("http://signin.example.invalid/device/code") && !one.matches("https://signin.example.invalid/device/code/x")
                   && !one.matches("https://signin.example.invalid.evil.test/device/code") && !one.matches("https://signin.example.invalid:8443/device/code"))
            expect("a * is the last part of a path, and no way back out of it", rest.matches("https://signin.example.invalid/v1/sessions/42") && !rest.matches("https://signin.example.invalid/v1/tokens/42")
                   && !rest.matches("https://signin.example.invalid/v1/sessions/../tokens/42") && !rest.matches("https://signin.example.invalid/v1/sessions/%2E%2e/tokens/42"))
            let answer = Data(#"{"device_code":"dc-123456","interval":5,"done":false,"data":{"list":[{"id":"first"}]},"empty":"","none":null}"#.utf8)
            expect("a field is a text, a number or true/false, stepped into by dots",
                   one.value(in: answer) == "dc-123456" && read(codeURL, "interval").value(in: answer) == "5" && read(codeURL, "done").value(in: answer) == "false"
                   && read(codeURL, "data.list.0.id").value(in: answer) == "first")
            expect("... and never an object, a list, nothing, or what is not JSON",
                   read(codeURL, "data").value(in: answer) == nil && read(codeURL, "data.list").value(in: answer) == nil && read(codeURL, "empty").value(in: answer) == nil
                   && read(codeURL, "none").value(in: answer) == nil && read(codeURL, "absent").value(in: answer) == nil && one.value(in: Data("<html>".utf8)) == nil
                   && one.value(in: Data(#"{"device_code":"two\nlines"}"#.utf8)) == nil)
            // One run's view: only answers to requests made since it began, the newest that has the field.
            let began = Date()
            func event(_ id: Int, _ url: String, at: TimeInterval, status: Int = 200) -> NetEvent {
                NetEvent(json: ["id": id, "method": "POST", "url": url, "status": status, "t": (began.timeIntervalSince1970 + at) * 1000], received: Date())!
            }
            func detail(_ body: String) -> String { #"{"respBody":""# + Data(body.utf8).base64EncodedString() + #""}"# }
            var events = [event(1, codeURL, at: -30), event(2, "https://signin.example.invalid/other", at: 1)]
            var asked: [Int] = [], down = false
            let bodies = [1: #"{"device_code":"dc-before"}"#, 2: #"{"device_code":"dc-elsewhere"}"#, 3: #"{"error":"authorization_pending"}"#, 4: #"{"device_code":"dc-fresh"}"#, 5: #"{"error":"slow_down"}"#]
            let view = ScriptTraffic(reads: [one], since: began, requests: { events }, detail: { asked.append($0); return down ? "error: no answer within 30 s" : detail(bodies[$0] ?? "") })
            expect("a read the person did not tick is refused", { if case .refused = view.answer(address: codeURL, field: "interval") { return asked.isEmpty }; return false }())
            expect("an answer from before the script started is not read", view.answer(address: codeURL, field: "device_code") == .waiting("no answer from \(codeURL) since this script started") && asked.isEmpty)
            events.append(event(3, codeURL + "?poll=1", at: 2))
            expect("an answer without the field is waited past", view.answer(address: codeURL, field: "device_code") == .waiting("1 answer from \(codeURL) since this script started, none with device_code"))
            _ = view.answer(address: codeURL, field: "device_code")
            expect("... and looked at once", asked == [3], "\(asked)")
            events += [event(4, codeURL, at: 4), event(5, codeURL, at: 5), event(6, codeURL, at: 6, status: 0)]
            down = true
            expect("an answer the engine cannot give yet is waited for, not passed over for an older one", view.answer(address: codeURL, field: "device_code") == .waiting("the newest answer from \(codeURL) could not be read yet") && view.values.isEmpty)
            down = false
            expect("the newest answer that has the field is the one read", view.answer(address: codeURL, field: "device_code") == .value("dc-fresh") && view.answer(address: codeURL, field: "device_code") == .value("dc-fresh")
                   && view.values == ["dc-fresh"], "\(asked)")
            expect("the channel answers a read in base64, and waits or refuses in words",
                   ScriptChannel.answer("traffic \(codeURL) device_code", from: view) == "value64 " + Data("dc-fresh".utf8).base64EncodedString()
                   && ScriptChannel.answer("traffic \(codeURL) other", from: view).hasPrefix("error: this script may not read other")
                   && ScriptChannel.answer("traffic \(codeURL)", from: view).hasPrefix("error: traffic takes") && ScriptChannel.answer("traffic a b", from: nil).hasPrefix("error: "))
            // A read the proposal named and the person left unticked is asked of them, and waited for (issue #192). The
            // check answers as their click would: nothing else answers it, and a read never named is never asked.
            let asks = ScriptReadRequests.shared, interval = read(codeURL, "interval"), place = "/check/worktree"
            asks.reset()
            let since7 = [event(7, codeURL, at: 7)]
            func asker(_ script: String, _ digest: String, run: UUID) -> ScriptTraffic {
                ScriptTraffic(reads: [one], declared: [one, interval], ask: { asks.ask(script: script, digest: digest, read: $0, worktree: place, run: run) },
                              since: began, requests: { since7 }, detail: { _ in detail(#"{"device_code":"dc-later","interval":5}"#) })
            }
            func grant(_ name: String) -> Scripts.Grant? { (try? Scripts.grant(name)) ?? nil }
            try? Scripts.setGrant("asks.sh", .init(digest: "d1", allowed: true, proposed: true, declaredReads: [one, interval], reads: [one]))
            let run1 = UUID(), asking = asker("asks.sh", "d1", run: run1)
            expect("a read the proposal named and the person left unticked is asked of them, not refused",
                   asking.answer(address: codeURL, field: "interval") == .asking("the owner is asked in Greenroom to allow this script to read interval from \(codeURL)")
                   && asks.pending(worktree: place).map(\.read) == [interval] && asks.pending(worktree: "/elsewhere").isEmpty, "\(asks.pending())")
            _ = asking.answer(address: codeURL, field: "interval")
            expect("... once, however often the script asks", asks.pending().count == 1)
            expect("... and gr is told to wait for their answer", ScriptChannel.answer("traffic \(codeURL) interval", from: asking).hasPrefix("ask the owner is asked"))
            expect("a read the proposal never named is refused, and not asked", {
                if case .refused(let why) = asking.answer(address: codeURL, field: "user_code") { return why.contains("did not name it") && asks.pending().count == 1 }
                return false }())
            expect("nothing more is read before the person answers", grant("asks.sh")?.reads == [one] && asking.values.isEmpty)
            if let r = asks.pending().first { ScriptReadRequests.answer(r.id, allow: true) }
            expect("allowed, the run reads it on its next ask", asking.answer(address: codeURL, field: "interval") == .value("5") && asks.pending().isEmpty)
            expect("... and the script keeps it for later runs, and no more", grant("asks.sh")?.reads == [one, interval] && grant("asks.sh")?.declaredReads == [one, interval])

            try? Scripts.setGrant("no.sh", .init(digest: "d2", allowed: true, proposed: true, declaredReads: [one, interval], reads: [one]))
            let declining = asker("no.sh", "d2", run: UUID())
            _ = declining.answer(address: codeURL, field: "interval")
            if let r = asks.pending().first { ScriptReadRequests.answer(r.id, allow: false) }
            expect("declined, the run is refused it", {
                if case .refused(let why) = declining.answer(address: codeURL, field: "interval") { return why.contains("did not allow it") }
                return false }() && grant("no.sh")?.reads == [one])
            expect("... and so is the next run, without asking again", { if case .refused = asker("no.sh", "d2", run: UUID()).answer(address: codeURL, field: "interval") { return true }; return false }() && asks.pending().isEmpty)

            try? Scripts.setGrant("changed.sh", .init(digest: "d3", allowed: true, proposed: true, declaredReads: [one, interval], reads: [one]))
            _ = asker("changed.sh", "d3", run: UUID()).answer(address: codeURL, field: "interval")
            try? Scripts.setGrant("changed.sh", .init(digest: "d3-new", allowed: true, proposed: true, declaredReads: [one, interval], reads: [one]))
            let id3 = asks.pending().first?.id ?? ""
            expect("a script changed since it asked is not widened by an answer", (try? asks.allow(id3)) == nil && grant("changed.sh")?.reads == [one] && asks.pending().isEmpty)
            expect("... and that is no lasting no", asks.declined(script: "changed.sh", digest: "d3").isEmpty && asks.declined(script: "no.sh", digest: "d2") == [interval])

            try? Scripts.setGrant("ends.sh", .init(digest: "d4", allowed: true, proposed: true, declaredReads: [one, interval], reads: [one]))
            let run4 = UUID()
            _ = asker("ends.sh", "d4", run: run4).answer(address: codeURL, field: "interval")
            let run5 = UUID()
            _ = asker("ends.sh", "d4", run: run5).answer(address: codeURL, field: "interval")
            let joined = asks.ask(script: "ends.sh", digest: "d4", read: interval, worktree: "/check/other", run: run5)
            expect("another session's run of it joins the question, and is shown it too", joined == .asking && asks.pending().count == 1 && asks.pending(worktree: "/check/other").count == 1 && asks.pending(worktree: place).count == 1)
            let id4 = asks.pending().first?.id ?? ""
            expect("a run that ends is asked about no more", { asks.end(run: run4); asks.end(run: run5); return asks.pending().isEmpty }())
            expect("... and an Allow that comes after says nothing was added", { do { try asks.allow(id4); return false } catch { return "\(error.localizedDescription)".contains("nothing was added") } }() && grant("ends.sh")?.reads == [one])
            expect("... and the person's attention goes where it asked", AttentionState.judge({ var f = AttentionFacts(); f.read = "asks.sh asks to read interval"; return f }()) == AttentionState(group: .needs, line: "asks.sh asks to read interval", tone: .warn))
            asks.end(run: run1)
            for n in ["asks.sh", "no.sh", "changed.sh", "ends.sh"] { try? Scripts.setGrant(n, nil) }
            asks.reset()

            // What was stored before a proposed script could read anything still reads, and reads nothing.
            let oldGrant = try? JSONDecoder().decode(Scripts.Grant.self, from: Data(#"{"digest":"d","allowed":true,"proposed":true,"declared":["A"],"variables":["A"]}"#.utf8))
            let oldProposal = try? JSONDecoder().decode(ScriptProposal.self, from: Data(##"{"id":"i","name":"x.sh","body":"#!/bin/bash\n","variables":[],"why":"w","date":0,"declined":false}"##.utf8))
            expect("an approval and a proposal from before reads are kept, with none", oldGrant?.variables == ["A"] && oldGrant?.reads == [] && oldProposal?.reads == [] && oldProposal?.name == "x.sh")

            let uses = ScriptNetworkUse.find(in: head + """
                gr open "myapp://login?next=https://app.example.invalid/home"
                code=$(gr traffic \(codeURL) device_code)
                echo "netcat is not run here, and ncx is no program"
                curl -s -d "code=$code" https://Approve.example.invalid/device
                exec 5<>/dev/tcp/10.1.2.3/80
                python3 -c 'import urllib.request'
                # wget https://commented.example.invalid/x
                H=elsewhere; /usr/bin/nc "$H" 80
                gr open "https://web.example.invalid/?c=$code"

                """)
            expect("the lines where a script uses the network itself are found",
                   uses.lines == [5, 6, 7, 8, 9, 10, 11] && uses.names == ["netcat", "curl", "approve.example.invalid", "10.1.2.3", "urllib", "wget", "commented.example.invalid", "nc", "web.example.invalid"],
                   "\(uses.lines) \(uses.names)")
            expect("... and gr's deep links and reads are not among them", ScriptNetworkUse.find(in: head + "gr open \"myapp://x?u=https://app.example.invalid/x\"\ngr traffic \(codeURL) a\ngr tap-text curl-free\n").isEmpty)

            // Against the simulator: the test app asks an address a rule answers (nothing leaves this Mac), and the
            // script reads the one field it was allowed.
            func tell(_ command: String) async -> String { await withCheckedContinuation { c in first.send(command) { c.resume(returning: $0) } } }
            let codeValue = "dc-\(Int.random(in: 100_000...999_999))"
            let mocked = await tell("network rule add GET \(codeURL) 200 0 application/json " + Data(#"{"device_code":"\#(codeValue)","interval":5,"user_code":"WDJB-MJHT"}"#.utf8).base64EncodedString())
            let body2 = head + """
                gr open "apksim://network?url=\(codeURL)"
                gr wait Get 20 && gr tap-text Get
                code=$(gr traffic \(codeURL) device_code 30) && echo "read=$code length=${#code}"
                iv=$(gr traffic \(codeURL) interval 3) && echo "interval=$iv" || echo no-interval
                gr traffic \(codeURL) user_code 3 || echo no-user-code
                gr network detail 1 || echo no-detail
                curl --version >/dev/null 2>&1; echo "the-end"

                """
            r = await call("propose_script", ["name": "device-code.sh", "body": body2, "why": "to check", "reads": [["address": codeURL, "field": "device_code"], ["address": codeURL, "field": "interval"]]])
            expect("a proposal may name what it reads of the traffic", !r.failed && store.pending.first?.reads.count == 2, r.text)
            r = await call("propose_script", ["name": "device-code-2.sh", "body": body2, "why": "to check", "reads": [["address": codeURL + "?all", "field": "device_code"]]])
            expect("... and not a pattern of it", r.failed && r.text.contains("address is https://host/path") && store.pending.count == 1, r.text)
            if let p = store.pending.first {
                let model = ScriptReviewModel(proposal: p, again: false)
                expect("nothing of the traffic is ticked to begin with, and the network's lines are marked", model.tickedReads.isEmpty && model.network.lines == [9] && model.network.names == ["curl"], "\(model.network)")
                let shown = NSHostingView(rootView: ScriptReviewView(model: model))
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
                shown.sizingOptions = []
                win.contentView = shown
                shown.layoutSubtreeIfNeeded()
                try? await Task.sleep(nanoseconds: 500_000_000)
                if let rep = shown.bitmapImageRepForCachingDisplay(in: shown.bounds) {
                    shown.cacheDisplay(in: shown.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("review-traffic.png"))
                }
                model.tickedReads = [one]
                model.approve()
                expect("approving keeps what was ticked of it", model.problem == nil && (try? Scripts.grant("device-code.sh"))??.reads == [one] && (try? Scripts.grant("device-code.sh"))??.declaredReads.count == 2, model.problem ?? "")
            } else { expect("the proposal with reads waits", false) }
            r = await call("scripts", [:])
            try? r.text.write(to: dir.appendingPathComponent("scripts-tool.txt"), atomically: true, encoding: .utf8)
            expect("scripts tells the agent what the owner left unticked", r.text.contains("device-code.sh: you may run it; it may not read interval from \(codeURL) yet"), r.text)
            // The person's click on the question, a moment after it is asked: the run waits for it (issue #192).
            let answering = Task { @MainActor () -> TrafficRead? in
                for _ in 0..<400 {
                    if let q = ScriptReadRequests.shared.pending().first(where: { $0.script == "device-code.sh" }) {
                        // Where the person is asked, drawn for the pull request: a made-up session's panel, and Settings > Scripts.
                        @MainActor func picture<V: View>(_ view: V, _ size: NSSize, _ name: String) async {
                            let shown = NSHostingView(rootView: view)
                            let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
                            shown.sizingOptions = []
                            win.contentView = shown
                            shown.layoutSubtreeIfNeeded()
                            try? await Task.sleep(nanoseconds: 500_000_000)
                            if let rep = shown.bitmapImageRepForCachingDisplay(in: shown.bounds) {
                                shown.cacheDisplay(in: shown.bounds, to: rep)
                                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name))
                            }
                        }
                        let panel = SessionPanelModel()
                        var st = SessionPanelState(worktree: "/check/worktree", title: "feat/device-sign-in", repository: "example", mark: "", group: .needs,
                                                   line: "device-code.sh asks to read interval", verdict: .none, headline: "Needs you", summary: "", answerNote: "", canAnswer: false)
                        st.reads = [q]
                        panel.state = st
                        await picture(SessionPanelView(model: panel), NSSize(width: 340, height: 520), "read-asked-panel.png")
                        await picture(ScriptsSection().padding(18).frame(width: 720, height: 560, alignment: .topLeading).background(SettingsTheme.stage).environment(\.colorScheme, .dark),
                                      NSSize(width: 720, height: 560), "read-asked-settings.png")
                        try? await Task.sleep(nanoseconds: 3_000_000_000)   // with the pictures, longer than the 3 s gr traffic was given
                        ScriptReadRequests.answer(q.id, allow: true)
                        return q.read
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                return nil
            }
            r = await call("run_script", ["name": "device-code.sh", "timeout_s": 90])
            let allowed = await answering.value
            try? r.text.write(to: dir.appendingPathComponent("run-asks.txt"), atomically: true, encoding: .utf8)
            expect("a rule answers the test app's request", !mocked.hasPrefix("error"), mocked)
            expect("the script reads the field the person ticked, masked in its output", r.text.contains("read=•••• length=\(codeValue.count)") && !r.text.contains(codeValue), r.text)
            expect("one they left unticked is asked of them, and read once they allow it", allowed == read(codeURL, "interval") && r.text.contains("interval=5")
                   && r.text.contains("is asked in Greenroom to allow this script to read interval") && (try? Scripts.grant("device-code.sh"))??.reads.count == 2, r.text)
            expect("... not one it never named", r.text.contains("no-user-code") && r.text.contains("may not read user_code") && r.text.contains("did not name it") && !r.text.contains("WDJB"), r.text)
            expect("... and no request whole", r.text.contains("no-detail") && r.text.contains("the-end"), r.text)
            let deviceCode = Scripts.Script(url: Scripts.folder.appendingPathComponent("device-code.sh"), fromWorktree: false)
            try? Scripts.approveRead("device-code.sh", body: body2, variables: [], reads: [read(codeURL, "user_code")])
            expect("read again, it reads no more than it named", (try? Scripts.grant("device-code.sh"))??.reads == [])
            let own = write("own-traffic.sh", "gr traffic \(codeURL) device_code 1 || echo \"status=$?\"\n")
            if let o = await runIt(own, on: first) {
                expect("the person's own script is told gr traffic is not for it", o.output.joined().contains("traffic is for a script an agent proposed") && o.output.joined().contains("status=2"), o.output.joined(separator: "\n"))
            } else { expect("the person's own script starts", false) }
            _ = await tell("network rule clear")
            Scripts.approve(deviceCode, false)
            try? Scripts.setGrant("device-code.sh", nil)
            try? fm.removeItem(at: deviceCode.url)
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
            LaunchSettings.startsMuted = true   // in memory here (CheckedDefault)
            guard let fresh = wb.open(apk, remember: false, options: ["--fresh"]), await wait("the fresh launch", 240, { ready(fresh) }) else {
                expect("a fresh launch opens", false); return finish()
            }
            expect("a fresh launch runs on a throwaway slot", slot(fresh)?.hasPrefix("gf") == true, fresh.options.joined(separator: " "))

            expect("... and muted, with simulators set to start so", await wait("its sound", 20, { fresh.audio == .mute && wb.debugMute == (true, true) }), fresh.options.joined(separator: " "))
            Engine.shared.close(fresh)
            guard let silent = wb.open(apk, remember: false, options: ["--fresh", "--audio", "off"]), await wait("the launch without sound", 240, { ready(silent) }) else {
                expect("a launch without sound opens", false); return finish()
            }
            expect("a launch that names --audio keeps it, and off leaves nothing to press", await wait("its sound", 20, { silent.audio == .off && wb.debugMute == (false, false) }), silent.options.joined(separator: " "))
            var refused = ""
            silent.send("audio on") { refused = $0 }
            expect("... which the engine refuses to change", await wait("the refusal", 20, { refused.hasPrefix("error") }) && silent.audio == .off, refused)
            LaunchSettings.startsMuted = false

            Variables.shared.remove("GR_CHECK_SECRET")
            Variables.shared.remove("GR_CHECK_PLAIN")
            expect("variables are removed", Variables.shared.names().isEmpty)
            finish()
        }
    }
}
