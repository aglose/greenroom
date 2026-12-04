import AppKit

/// `Greenroom --highlight-dialog-check DIR APK` (the engine's test app): steps an agent lays out with `highlight` over a
/// dialog, a window smaller than the screen and away from its corner, on a 1920x1080 device as in #190. The outline
/// must be round the node where the engine has it, and the person's click on it, made through the simulator's view,
/// must reach the app (the dialog counts its taps) and do the step. A click just beside the node does no step and is
/// told to the person. The agent hears how each step ended. The window is captured into DIR at each stage.
enum HighlightDialogCheck {
    static func run(workbench wb: Workbench, dir: URL, apk: URL, capture: @escaping (URL, @escaping () -> Void) -> Void) {
        Task { @MainActor in
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var ok = true
            func say(_ s: String) { fputs("[greenroom] highlight-dialog: \(s)\n", stdout); fflush(stdout) }
            func expect(_ good: Bool, _ what: String, _ got: @autoclosure () -> String = "") {
                if !good { ok = false }
                say((good ? "ok   " : "FAIL ") + what + (good ? "" : " | got: " + got()))
            }
            @MainActor func wait(_ what: String, _ seconds: Double, _ cond: @MainActor () async -> Bool) async -> Bool {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { if await cond() { return true }; try? await Task.sleep(nanoseconds: 250_000_000) }
                expect(false, "waiting for \(what)")
                return false
            }
            @MainActor func finish() { say(ok ? "all ok" : "FAILED"); NSApp.terminate(nil) }
            @MainActor func shot(_ name: String) async {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in capture(dir.appendingPathComponent(name + ".png")) { done.resume() } }
            }

            guard let sim = wb.open(apk, remember: false, options: ["--device", "960x540@2"]),
                  await wait("the first frame", 180, { sim.state == .running && sim.framesShown > 0 }) else { return finish() }
            let tools = wb.agentTools ?? AgentTools()
            func call(_ tool: String, _ args: [String: Any]) async -> String {
                await Task.detached {
                    do { return (try tools.call(tool, args)).first?["text"] as? String ?? "" }
                    catch { return (error as? AgentTools.Failure)?.message ?? "\(error)" }
                }.value
            }
            func nodes() async -> [ScreenNode] { await Task.detached { tools.nodes(sim) }.value }
            func has(_ label: String) async -> Bool { await nodes().contains { $0.label == label } }

            sim.send("open apksim://dialogs")
            guard await wait("the dialogs screen", 30, { await has("Compose dialog") }) else { return finish() }
            _ = await call("tap", ["text": "Compose dialog"])
            guard await wait("the Compose dialog", 15, { await has("Compose count") }) else { return finish() }
            let windows = await Task.detached { sim.sendSync("windows") }.value
            say("device \(Int(sim.deviceSize.width))x\(Int(sim.deviceSize.height)); windows: \(windows)")

            let laid = await call("highlight", ["steps": [
                ["text": "Compose count", "gesture": "tap", "note": "Count once"],
                ["text": "Compose close", "gesture": "tap", "note": "Close the dialog"],
                ["text": "Tap behind", "note": "Back behind the dialog"],
            ]])
            expect(laid.contains("1 tap \"Compose count\" (on screen)") && laid.contains("2 tap \"Compose close\" (on screen)"), "steps over the dialog name nodes on screen", laid)
            guard let view = wb.stage.view(for: sim), let model = sim.highlights else { expect(false, "the simulator's view and its highlights"); return finish() }
            // Whose steps they are: the check's simulator is no session's, so a made-up worktree stands for its agent's (#237).
            let agent = "/greenroom-check/agent"
            model.agent = agent
            let held = tools.holdTurn(agent)?.say ?? ""
            expect(held.contains("step 1 of 3 is showing") && held.contains("wait true") && held.contains("timeout_s up to 1800"),
                   "the agent's turn's end is held while the person has not walked its steps, with where they are", held)
            say("turn's end held: " + held)
            expect(tools.holdTurn(agent) == nil && tools.holdTurn("/greenroom-check/another") == nil,
                   "... once, with nothing new from the person, and never for another agent")

            /// The outline the step's node should have, from where the engine has the node now.
            func wanted(_ label: String) async -> (ring: CGRect, node: CGRect)? {
                guard let n = await nodes().first(where: { $0.label == label }) else { return nil }
                let pic = view.offscreenPicture
                let place = HighlightOverlay.Place(picture: pic.rect, device: sim.deviceSize, radius: pic.radius, bounds: view.bounds)
                return HighlightOverlay.ring(n.frame, place).map { ($0.rect, n.frame) }
            }
            func drawn() -> CGRect? { view.highlightsDrawn?.ringFrames.first ?? nil }
            /// A click of the person's on the picture, at a point of the view, through the view as the mouse's would be.
            func click(_ p: CGPoint) async {
                let at = view.convert(p, to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: wb.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                    if type == .leftMouseDown { view.mouseDown(with: e); try? await Task.sleep(nanoseconds: 90_000_000) } else { view.mouseUp(with: e) }
                }
            }
            func inView(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                let r = view.offscreenPicture.rect
                return CGPoint(x: r.minX + x / sim.deviceSize.width * r.width, y: r.minY + y / sim.deviceSize.height * r.height)
            }
            func taps() async -> String { await nodes().first { $0.label.hasPrefix("compose dialog taps") }?.label ?? "none" }

            // 1. The outline is round the node, inside the dialog's window.
            guard await wait("the first step's outline", 10, { drawn() != nil }), let want = await wanted("Compose count") else { return finish() }
            try? await Task.sleep(nanoseconds: 900_000_000)
            expect(drawn() == want.ring, "the outline of a node in the dialog is round where the engine has it: node \(want.node)", "\(String(describing: drawn())) for \(want.ring)")
            await shot("h1-step-in-dialog")

            // 2. Just above the button, on the dialog's title: no step, and the person is told.
            await click(inView(want.node.midX, want.node.minY - 18))
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            expect(model.index == 0 && model.misses.first == 1, "a click just above the node does not do the step, and counts as a miss", "step \(model.index + 1), misses \(model.misses)")
            let counted = await taps()
            expect(counted == "compose dialog taps: 0", "... nor did the app get a tap on it", counted)
            expect(view.highlightsDrawn?.noteText.first?.contains("That missed it") == true, "the note tells the person it missed", view.highlightsDrawn?.noteText.first ?? "no note")
            await shot("h2-missed")

            // 3. On the outline: the app has the tap and the step is done.
            guard let ring = drawn() else { expect(false, "the outline after the miss"); return finish() }
            await click(CGPoint(x: ring.midX, y: ring.midY))
            _ = await wait("the app to count the tap", 5, { await taps() == "compose dialog taps: 1" })
            expect(model.index == 1, "a click on the outline reaches the app and does the step", "step \(model.index + 1)")
            // Not on: the wait below would wait for the person for half an hour.
            guard model.index == 1 else { return finish() }
            let again = tools.holdTurn(agent)?.say ?? ""
            expect(again.contains("step 2 of 3 is showing"), "a step done holds the turn's end once again", again)
            let waited = await call("highlight", ["wait": true, "timeout_s": 1800])
            expect(waited.contains("step 2 of 3 is showing"), "a wait of up to 1800 s answers at once when the person went on since the agent last heard", waited)
            guard await wait("the second step's outline", 10, { drawn() != nil }), let close = await wanted("Compose close") else { return finish() }
            try? await Task.sleep(nanoseconds: 900_000_000)
            expect(drawn() == close.ring, "the next step's outline is round its node in the dialog", "\(String(describing: drawn())) for \(close.ring)")
            await shot("h3-second-step")

            // 4. Close the dialog through the outline; the last step is behind it.
            if let r = drawn() { await click(CGPoint(x: r.midX, y: r.midY)) }
            _ = await wait("the dialog to close", 5, { await !has("Compose close") })
            _ = await wait("the last step", 5, { model.index == 2 && drawn() != nil })
            expect(model.index == 2, "the click on the second outline closed the dialog and did the step", "step \(model.index + 1)")
            try? await Task.sleep(nanoseconds: 900_000_000)
            await shot("h4-behind")
            model.next()
            expect(tools.holdTurn(agent) == nil, "steps walked to the end hold no turn")
            let status = await call("highlight", [:])
            expect(status.contains("1 tapped \"Compose count\" (after 1 tap beside it); 2 tapped \"Compose close\"; 3 seen, the note's button pressed"),
                   "the agent hears how each step ended", status)
            say(status)

            // 5. A path that says more than its notes (#238). This simulator has no session: its walkthrough is the
            // panel's while it goes on, opened beside the simulator; a before picture needs a session's worktree.
            let noBefore = await call("highlight", ["steps": [["text": "Compose dialog", "note": "Open it", "before": "shots/before.png"]]])
            expect(noBefore.contains("this call has no session"), "a before picture with no session's worktree is refused", noBefore)
            let narrated = await call("highlight", ["title": "Walkthrough: the dialog", "steps": [
                ["text": "Compose dialog", "note": "The dialog opens from here", "body": "The old build opened it **twice**.\n\nThis one opens it once."],
                ["text": "Compose dialog", "note": "And closes"],
            ]])
            expect(narrated.contains("of \"Walkthrough: the dialog\"") && narrated.contains("1 \"Compose dialog\"") && narrated.contains("; its body")
                   && narrated.contains("the Session panel beside the simulator shows"), "the agent is told the panel beside the simulator shows the narration", narrated)
            say(noBefore)
            say(narrated)
            let loose = wb.review.model.loose
            expect(wb.sessionPanelShown && loose?.title == "Walkthrough: the dialog" && loose?.status == "Step 1 of 2" && loose?.body.count == 2
                   && loose?.place.hasPrefix("on ") == true, "with no session the panel shows the walkthrough alone: its title, step count and body",
                   "\(wb.sessionPanelShown) \(String(describing: loose))")
            try? await Task.sleep(nanoseconds: 900_000_000)
            await shot("h5-narrated")
            model.dismiss()
            try? await Task.sleep(nanoseconds: 300_000_000)
            expect(wb.review.model.loose == nil && !wb.sessionPanelShown, "when it ends the pane goes back to every agent's calls")
            finish()
        }
    }
}
