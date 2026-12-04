import AppKit

/// `Greenroom --shared-check DIR APK PEER`: a device two apps share (SharedDevice), as the person and as an agent have
/// it. APK is the engine's test app, whose `apksim://crossapp` screen asks the package `dev.apksim.peer` a question;
/// PEER is that package (`testapps/peerapp`, the engine's own fixture).
///
/// The test app asks the peer and is answered across the two simulators, the device's one tile going from one app to
/// the other and back where it stands; an activity that is not exported is refused; the test app binds the peer's
/// service, uses its content provider and pings its receiver, with the peer in the background; the peer opened for no
/// result is left with Back; Home shows the home screen with both apps' own icons, and an icon opens its app; then the same
/// through the agent tools: `launch` with `with`, a `tap` whose answer says the other app came to the front, `apps`;
/// and, with `quiet-app.apk` and `host-app.apk` beside PEER (an app with no launcher activity and one that binds its
/// service in its first line, which `testapps/peerapp/build.sh` makes too), `apps open` by the package of an app that
/// has not run and on the app with no screen (issue 220), and that app found and bound at the host's start (issue 219):
/// left in the background when it is chosen or resumed, in front only showing the screen the host opens and left with
/// Back, its bind kept until a device is made, put second by Run Apps Together, and launched by an agent with the host.
/// One `[greenroom] shared: ok|FAIL ...` line a step, the window captured where there is something to see.
enum SharedCheck {
    static func run(workbench wb: Workbench, dir: URL, apk: URL, peer: URL, capture: @escaping (URL) -> Void) {
        Task { @MainActor in
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var failures = 0
            func say(_ s: String) { fputs("[greenroom] shared: \(s)\n", stdout); fflush(stdout) }
            func expect(_ ok: Bool, _ what: String) {
                if !ok { failures += 1 }
                say("\(ok ? "ok" : "FAIL") \(what)")
            }
            @MainActor func finish() -> Never {
                say(failures == 0 ? "done" : "failed")
                Engine.shared.stopAll()
                exit(failures == 0 ? 0 : 1)
            }
            @MainActor func wait(_ what: String, _ seconds: Double = 60, quietly: Bool = false, _ cond: @MainActor () async -> Bool) async -> Bool {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { if await cond() { return true }; try? await Task.sleep(nanoseconds: 150_000_000) }
                if !quietly { say("timed out waiting for \(what)") }
                return false
            }
            func ready(_ s: Simulator?) -> Bool { s?.state == .running && (s?.framesShown ?? 0) > 0 }
            @MainActor func ask(_ sim: Simulator, _ command: String) async -> String {
                await withCheckedContinuation { c in sim.send(command) { c.resume(returning: $0) } }
            }
            @MainActor func on(_ sim: Simulator?, _ text: String) async -> Bool {
                guard let sim, sim.state == .running else { return false }
                return await ask(sim, "nodes").contains(text)
            }
            /// A tap on the middle of the node with this text, as the person's click on the picture sends it.
            @MainActor func tap(_ sim: Simulator, _ text: String) async -> Bool {
                let nodes = ScreenNode.parse(await ask(sim, "nodes"))
                guard let n = nodes.first(where: { $0.label == text }) else { return false }
                let size = sim.deviceSize
                guard size.width > 0 else { return false }
                let at = CGPoint(x: n.frame.midX / size.width, y: n.frame.midY / size.height)
                sim.perform(.touch("down", at))
                sim.perform(.touch("up", at))
                return true
            }
            func tool(_ name: String, _ args: [String: Any]) async -> String {
                let tools = wb.agentTools ?? AgentTools()
                return await withCheckedContinuation { c in
                    DispatchQueue.global().async {
                        do { c.resume(returning: (try tools.call(name, args)).compactMap { $0["text"] as? String }.joined(separator: "\n")) }
                        catch let f as AgentTools.Failure { c.resume(returning: "FAILED: " + f.message) }
                        catch { c.resume(returning: "FAILED: \(error)") }
                    }
                }
            }
            func tile() -> SimulatorView? { wb.stage.views.count == 1 ? wb.stage.views[0] : nil }

            // What needs no engine.
            expect(SharedDevice.isBase64("rO0ABXcI+/=_-") && !SharedDevice.isBase64("rO0 quit") && !SharedDevice.isBase64(""), "an intent is base64 and nothing else")
            expect(SharedDevice.isNumber("12") && !SharedDevice.isNumber("1;2") && !SharedDevice.isNumber(""), "an id is digits")
            expect(SharedDevice.deviceOptions(["--data-slots", "s", "--device", "tablet", "--fresh", "--locale", "de-DE", "--rec", "all"]) == ["--device", "tablet", "--locale", "de-DE"],
                   "the other apps take the first one's device and language, not its data or recorder")

            // An APK's own manifest says its package and whether it has a screen to open (APKIdentity), before it runs.
            let quiet = peer.deletingLastPathComponent().appendingPathComponent("quiet-app.apk")
            let hasQuiet = fm.isReadableFile(atPath: quiet.path)
            expect(APKIdentity.package(of: peer) == "dev.apksim.peer" && APKIdentity.hasLauncher(of: peer) == true, "the peer's APK names its package and has a launcher activity")
            expect(APKIdentity.package(of: apk) == "dev.apksim.composeapp" && APKIdentity.hasLauncher(of: apk) == true, "and so does the test app's, a Gradle build's")
            let junk = dir.appendingPathComponent("junk.apk")
            try? Data("not an apk".utf8).write(to: junk)
            expect(APKIdentity.hasLauncher(of: junk) == nil && APKIdentity.package(of: junk) == nil, "a file that is no APK says neither")
            let host = peer.deletingLastPathComponent().appendingPathComponent("host-app.apk")
            if hasQuiet {
                expect(APKIdentity.package(of: quiet) == "dev.apksim.quiet" && APKIdentity.hasLauncher(of: quiet) == false,
                       "an APK of a service alone names its package, and has no launcher activity: its launcher alias is disabled, as to the engine")
                expect(SharedDevice.screenFirst([quiet, peer]) == [peer, quiet] && SharedDevice.screenFirst([quiet]) == nil,
                       "Run Apps Together puts an app with a screen first, and finds none among apps with none")
            } else {
                say("note: no quiet-app.apk beside the peer (testapps/peerapp/build.sh makes both): the steps for an app with no screen are left out")
            }

            // 1. A device of two apps: the first runs, the second waits to be opened.
            wb.window.setContentSize(NSSize(width: 1200, height: 900))
            guard let first = wb.open(apk, remember: false) else { expect(false, "the test app opens"); finish() }
            guard await wait("the first frame", 240, { ready(first) }) else { expect(false, "the test app runs"); finish() }

            // 0. A simulator alone: Home shows the home screen with its one app, and the icon brings it back, alone
            // as it was. It was only sent `home`, and stood still on its last frame.
            wb.home(nil)
            wb.stage.layoutSubtreeIfNeeded()
            expect(SharedDevice.of(first)?.alone == true && tile()?.homeShown != nil, "Home on a simulator alone shows a home screen in its tile")
            expect(await wait("its icon", 30, { tile()?.homeShown?.shownIcons.map(\.label) == ["ComposeApp"] }), "with its one app, by its own label")
            expect((await ask(first, "sysbars")).contains("hidden=home"), "and the app is in the background")
            try? await Task.sleep(nanoseconds: 400_000_000)
            capture(dir.appendingPathComponent("0-alone-home.png"))
            expect(tile()?.homeShown?.click(label: "ComposeApp") == true, "its icon is clicked")
            wb.stage.layoutSubtreeIfNeeded()
            expect(SharedDevice.all.isEmpty && tile()?.homeShown == nil && tile()?.simulator === first && Engine.shared.simulators.count == 1,
                   "the app is in front and the simulator alone again, the same one")
            expect(await wait("the app in front", 15, { !(await ask(first, "sysbars")).contains("hidden=home") }), "the app was resumed, not launched again")

            let device = wb.share(first, with: [peer])
            expect(device.apps.count == 2 && device.front?.simulator === first && Engine.shared.simulators.count == 1, "two apps on the device, one running, in front")
            first.send("open apksim://crossapp")
            expect(await wait("the test app to see the peer", 30, { await on(first, "peer installed: yes") }), "the test app's PackageManager has the peer, which its <queries> name")
            wb.stage.layoutSubtreeIfNeeded()
            let place = tile()?.frame ?? .zero

            // 2. An intent for a result: the peer starts, comes to the front in the same tile, and answers.
            expect(await tap(first, "Ask the peer"), "Ask the peer is tapped")
            guard await wait("the peer in front", 120, { device.front?.apk == peer && ready(device.front?.simulator) }), let second = device.front?.simulator else {
                expect(false, "the peer comes to the front"); finish()
            }
            expect(await wait("the question", 30, { await on(second, "question: six times seven?") }), "the peer was handed the intent, extras and all")
            wb.stage.layoutSubtreeIfNeeded()
            expect(Engine.shared.simulators.count == 2 && tile()?.simulator === second && tile()?.frame == place, "one tile still, the peer's now, where the test app's stood")
            expect(wb.selected === second, "the app in front is the chosen one: the log and the network pane are its")
            expect((await ask(first, "sysbars")).contains("hidden=home"), "the test app is in the background")
            try? await Task.sleep(nanoseconds: 600_000_000)
            capture(dir.appendingPathComponent("1-peer-in-front.png"))
            expect(await tap(second, "Answer"), "Answer is tapped")
            expect(await wait("the test app back in front", 30, { device.front?.simulator === first }), "the test app comes back when the peer has answered")
            expect(await wait("the answer", 30, { await on(first, "answer: ok, 42 from dev.apksim.peer") }), "the result reached the app that asked")
            wb.stage.layoutSubtreeIfNeeded()
            expect(tile()?.simulator === first && tile()?.frame == place && wb.selected === first, "the tile is the test app's again")

            // 3. An activity that is not exported is refused, and the device stays where it is.
            expect(await tap(first, "Ask a hidden activity"), "Ask a hidden activity is tapped")
            expect(await wait("the refusal", 30, { await on(first, "answer: cancelled") }) && device.front?.simulator === first, "an activity that is not exported answers cancelled")

            // 3b. A service, a content provider and a broadcast of the other app (apksim 0.79.0): the device carries the
            // bind and hands the broadcast on, the calls go between the two engines, and nothing comes to the front.
            _ = await ask(first, "tap-text Bind the service")
            expect(await wait("the service", 30, { await on(first, "service: connected to .PeerService") }), "the test app binds the peer's service, and its connection is told")
            expect(device.front?.simulator === first && tile()?.simulator === first, "a bind brings nothing to the front")
            _ = await ask(first, "tap-text Bind a private one")
            expect(await wait("the refusal", 30, { await on(first, "private service: refused") }), "a service that is not exported is refused")
            _ = await ask(first, "tap-text Unbind")
            expect(await wait("the unbind", 30, { await on(first, "service: unbound") }), "unbindService reaches the peer")
            // The provider's part is below the fold on a phone. Its button's tap is answered only when the provider
            // has been, as the app asks for it on its main thread: the binder comes on a connection of its own.
            for _ in 0..<2 { _ = await ask(first, "drag 411 1500 411 300"); _ = await ask(first, "settle 5000 200") }
            _ = await ask(first, "tap-text Use its provider")
            expect(await wait("the provider", 60, { await on(first, "rows 1:first note:0.5 2:edited by the test app:1.0, deleted 1, left 1") }),
                   "the test app uses the peer's content provider, asked for from its main thread: insert, update, query, delete")
            expect(await wait("the caller", 30, { await on(first, "who: uid dev.apksim.composeapp, package dev.apksim.composeapp, other true") }), "the provider sees the test app as its caller")
            expect(await wait("the refusal", 30, { await on(first, "private provider: refused") }), "a provider that is not exported is refused")
            _ = await ask(first, "drag 411 1500 411 300")
            _ = await ask(first, "settle 5000 200")
            _ = await ask(first, "tap-text Ping the peer")
            expect(await wait("the pong", 60, { await on(first, "broadcast: pong 2 from dev.apksim.peer (sent by dev.apksim.composeapp)") }),
                   "a broadcast reaches the peer's receiver, and its answer comes back")
            expect(device.front?.simulator === first && Engine.shared.simulators.count == 2, "the test app is in front still, and no simulator was added")
            try? await Task.sleep(nanoseconds: 400_000_000)
            capture(dir.appendingPathComponent("1b-service-provider-broadcast.png"))
            _ = await ask(first, "open apksim://crossapp")
            _ = await wait("the cross-app screen", 30, { await on(first, "Open the peer") })

            // 4. Opened for no result, and left with Back: the app that opened it comes back.
            expect(await tap(first, "Open the peer"), "Open the peer is tapped")
            expect(await wait("the peer in front", 30, { device.front?.simulator === second }), "a plain startActivity opens the peer too")
            expect(await wait("the peer's own screen", 30, { await on(second, "sees the test app: no") }), "the peer does not see the test app: it has no <queries>")
            // The engine starts every instance on its launcher activity, so the one the peer was handed lies over that:
            // the first Back may close only the one on top, where a device, which starts no other, is back already.
            wb.back(nil)
            if !(await wait("the test app back in front", 3, quietly: true, { device.front?.simulator === first })) {
                say("note: the first Back left the peer in front (its launcher activity under the one it was handed): pressing it again")
                wb.back(nil)
            }
            expect(await wait("the test app back in front", 30, { device.front?.simulator === first }), "Back on the peer's last screen brings the test app back")

            // 5. Home: the home screen over the tile, each app's own icon and label, both running.
            wb.home(nil)
            wb.stage.layoutSubtreeIfNeeded()
            expect(device.showsHome && tile()?.homeShown != nil && tile()?.frame == place, "Home shows the home screen in the device's tile")
            expect(await wait("the icons", 30, { device.apps.allSatisfy { $0.icon != nil } }), "each app's instance answered with an icon and its label")
            expect(device.apps.allSatisfy { device.ownIcon($0) != nil }, "and each icon is its app's own, not one picture for both (apksim 0.79.0)")
            let icons = tile()?.homeShown?.shownIcons ?? []
            expect(icons.map(\.label) == ["ComposeApp", "Peer"] && icons.allSatisfy(\.running), "the icons carry the apps' own labels, and both run: \(icons.map(\.label))")
            expect(icons.count == 2 && !icons[0].frame.intersects(icons[1].frame) && icons.allSatisfy { $0.frame.width > 20 }, "the icons stand beside each other")
            expect((await ask(first, "sysbars")).contains("hidden=home"), "the app that was in front is in the background")
            try? await Task.sleep(nanoseconds: 500_000_000)
            capture(dir.appendingPathComponent("2-home.png"))
            expect(tile()?.homeShown?.click(label: "Peer") == true, "the peer's icon is clicked")
            expect(await wait("the peer in front", 30, { device.front?.simulator === second && tile()?.homeShown == nil }), "an icon brings its app to the front, with no new launch")
            expect(Engine.shared.simulators.count == 2, "still two simulators")
            wb.back(nil)
            expect(await wait("the home screen", 30, { device.showsHome }), "Back on the last screen of an app opened from the home screen goes home")

            // 6. Closing the tile closes the device.
            wb.close(device: device.shown)
            expect(await wait("the device to close", 30, { Engine.shared.simulators.isEmpty && SharedDevice.all.isEmpty }), "closing the tile closes both apps")

            // 7. An agent's: launch with another app, a tap that opens it, and what it is told.
            let launched = await tool("launch", ["apk": apk.path, "with": [peer.path]])
            expect(launched.contains("shares its device with Peer"), "launch with another app says so: \(launched.split(separator: "\n").first ?? "")")
            let listed = await tool("apps", [:])
            expect(listed.contains("device of 2 apps") && listed.contains("Peer | not started"), "apps lists both, the peer not started: \(listed.replacingOccurrences(of: "\n", with: " / "))")
            _ = await tool("open_url", ["url": "apksim://crossapp"])
            // A bind of an app that does not run starts it in the background, and the agent is told.
            let bound = await tool("tap", ["text": "Bind the service"])
            expect(bound.contains("--- Peer") && bound.contains("was started in the background") && bound.contains("bound its service"),
                   "a tap that binds the peer's service says the peer was started in the background: \(bound.split(separator: "\n").last ?? "")")
            expect(await wait("the service", 120, { await on(SharedDevice.all.first?.apps.first?.simulator, "service: connected to .PeerService") }), "and the service connects once the peer is up")
            let behind = await tool("apps", [:])
            expect(behind.contains("in front: ComposeApp") && behind.range(of: #"Peer \| s\d+ in the background"#, options: .regularExpression) != nil,
                   "apps lists the peer as running in the background, the test app in front: \(behind.replacingOccurrences(of: "\n", with: " / "))")
            let tapped = await tool("tap", ["text": "Ask the peer"])
            expect(tapped.contains("--- Peer") && tapped.contains("is in front on this device now"), "the tap's answer says the peer came to the front: \(tapped.split(separator: "\n").last ?? "")")
            expect(await wait("the peer's question", 120, { await on(SharedDevice.all.first?.front?.simulator, "question: six times seven?") }), "the peer shows the question")
            // With no simulator named, a call is the app in front's, as a device has one screen.
            let answered = await tool("tap", ["text": "Answer"])
            expect(answered.contains("is in front again") && answered.contains("answered"), "and the tap that answers says the first app is back: \(answered.split(separator: "\n").last ?? "")")
            let checked = await tool("check", ["visible": ["answer: ok, 42 from dev.apksim.peer"]])
            expect(checked.hasPrefix("PASS"), "the answer is on the first app's screen: \(checked.split(separator: "\n").first ?? "")")
            let home = await tool("apps", ["action": "home"])
            expect(home.contains("showing its home screen") && SharedDevice.all.first?.showsHome == true, "apps home shows the home screen")
            let refused = await tool("screen", [:])
            expect(refused.contains("home screen"), "a call that names no simulator says the device is on its home screen: \(refused.prefix(90))")
            let opened = await tool("apps", ["action": "open", "app": "Peer"])
            expect(opened.contains("Peer is in front") && opened.contains("sees the test app: no"), "apps open brings the peer to the front and answers its screen: \(opened.split(separator: "\n").first ?? "")")
            let sims = await tool("simulators", [:])
            expect(sims.contains("on a device shared with ComposeApp: in front") && sims.contains("on a device shared with Peer: in the background"), "simulators says where each app stands")
            try? await Task.sleep(nanoseconds: 400_000_000)
            capture(dir.appendingPathComponent("3-agent.png"))

            // 8. `apps open` by package for an app that has not run, and on an app with no launcher activity (issues
            // 219, 220): the first answered "no app dev.apksim.peer on this device", the second ended while starting.
            guard hasQuiet, Engine.shared.namesPeersAtLaunch else {
                say("note: no quiet-app.apk, or an engine before 0.81.0 (\(Engine.shared.version)): the steps for an app with no launcher activity are left out")
                finish()
            }
            if let shown = SharedDevice.all.first?.shown { wb.close(device: shown) }
            expect(await wait("the device to close", 30, { Engine.shared.simulators.isEmpty && SharedDevice.all.isEmpty }), "the agent's device is closed")
            let three = await tool("launch", ["apk": apk.path, "with": [peer.path, quiet.path]])
            expect(three.contains("shares its device with"), "launch with two other apps: \(three.split(separator: "\n").first ?? "")")
            let named = Engine.shared.simulators.first?.options ?? []
            expect(named.contains("--peer") && named.contains(peer.path) && named.contains(quiet.path), "the launched app was told of the other two at its launch (--peer)")
            let waiting = await tool("apps", [:])
            expect(waiting.contains("device of 3 apps") && waiting.contains("Peer | not started (apps open starts it)")
                   && waiting.contains("quiet-app | not started (no launcher activity: another app's bind, or apps open, starts it in the background)"),
                   "apps lists the app with no launcher activity as one that starts in the background: \(waiting.replacingOccurrences(of: "\n", with: " / "))")
            let noScreen = await tool("apps", ["action": "open", "app": "dev.apksim.quiet"])
            expect(noScreen.contains("runs in the background: it has no launcher activity") && !noScreen.hasPrefix("FAILED"),
                   "apps open on it, by its package, starts it in the background and says it has no screen: \(noScreen.split(separator: "\n").first ?? "")")
            let quietSim = SharedDevice.all.first?.apps.last?.simulator
            expect(Engine.shared.simulators.count == 2 && quietSim?.state == .running && quietSim?.options.contains("--no-activity") == true
                   && SharedDevice.all.first?.front?.apk == apk, "it runs with no activity, and the test app is in front still")
            expect((await ask(quietSim ?? first, "activity")) == "none", "its engine has no activity")
            expect(quietSim?.options.contains(apk.path) == true && quietSim?.options.contains(peer.path) == true, "and it was told of the other two at its launch")
            _ = await tool("apps", ["action": "home"])
            wb.stage.layoutSubtreeIfNeeded()
            expect(await wait("the home screen", 15, { tile()?.homeShown?.shownIcons.map(\.label) == ["ComposeApp", "Peer"] }),
                   "the home screen has no icon for it, as a device's has none: \(tile()?.homeShown?.shownIcons.map(\.label) ?? [])")
            let byPackage = await tool("apps", ["action": "open", "app": "dev.apksim.peer"])
            expect(byPackage.contains("is in front") && byPackage.contains("sees the test app: no") && SharedDevice.all.first?.front?.apk == peer,
                   "apps open by the package of an app that has not run starts it in front: \(byPackage.split(separator: "\n").first ?? "")")
            let unknown = await tool("apps", ["action": "open", "app": "dev.apksim.nobody"])
            expect(unknown.hasPrefix("FAILED: no app dev.apksim.nobody on this device"), "a package no app here has is still refused: \(unknown)")
            // Chosen by the person, or resumed by an agent, an app with no screen stays in the background: in front it
            // was a screen that never draws, over the app that was there.
            let quietListed = await tool("apps", [:])
            let quietId = quietListed.split(separator: "\n").first { $0.contains("quiet-app.apk") }
                .flatMap { line in line.range(of: #"s\d+"#, options: .regularExpression).map { String(line[$0]) } } ?? ""
            expect(quietListed.contains("\(quietId) in the background (no launcher activity: no screen of its own)"), "apps says it has no screen of its own: \(quietListed.replacingOccurrences(of: "\n", with: " / "))")
            let resumed = await tool("set", ["setting": "resume", "sim": quietId])
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            expect(!resumed.hasPrefix("FAILED") && SharedDevice.all.first?.front?.apk == peer, "set with resume on it leaves the peer in front: \(resumed.split(separator: "\n").first ?? "")")
            expect(!resumed.contains("still animating"), "and its answer does not say an app with no activity is still animating")
            wb.select(quietSim)
            expect(await wait("the person to be told", 10, { wb.lastSaid.contains("has no screen") }) && SharedDevice.all.first?.front?.apk == peer && wb.selected === SharedDevice.all.first?.shown,
                   "chosen in the sidebar, it is said to have no screen, and the device stays as it was: \(wb.lastSaid)")
            let later = await ask(quietSim ?? first, "activity")
            expect(quietSim?.state == .running && later == "none", "it still runs, seconds later, with no activity")
            try? await Task.sleep(nanoseconds: 400_000_000)
            capture(dir.appendingPathComponent("4-agent-by-package.png"))
            // That message fades after 3 s: shown in the next pictures, it was over the screens of other apps.
            try? await Task.sleep(nanoseconds: 3_500_000_000)

            // 9. Issue 219: an app that targets 28, names nobody in <queries>, and looks for its companion app and
            // binds its service in its first line. It was told of the others only once it ran, so that line found
            // nothing ("installed no, bind false"), and the companion, which has no launcher activity, could not start.
            guard fm.isReadableFile(atPath: host.path) else {
                say("note: no host-app.apk beside the peer (testapps/peerapp/build.sh makes it): the app that binds at its start is left out")
                finish()
            }
            if let shown = SharedDevice.all.first?.shown { wb.close(device: shown) }
            expect(await wait("the device to close", 30, { Engine.shared.simulators.isEmpty && SharedDevice.all.isEmpty }), "the device of three is closed")
            let hosted = await tool("launch", ["apk": host.path, "with": [quiet.path]])
            expect(hosted.contains("shares its device with"), "the host app is launched with its companion: \(hosted.split(separator: "\n").first ?? "")")
            let hostSim = SharedDevice.all.first?.apps.first?.simulator
            expect(await wait("the host's first line", 30, { await on(hostSim, "at start: installed yes, bind true") }),
                   "in its first activity's onCreate the host app saw its companion and its bind was taken")
            expect(await wait("the service", 120, { await on(hostSim, "at start connected: dev.apksim.peer.PeerService") }),
                   "and the companion's service connected: it was started for the bind, with no activity")
            let companions = await tool("apps", [:])
            expect(companions.contains("in front: Host") && companions.range(of: #"\| s\d+ in the background \(no launcher activity: no screen of its own\) \| .*quiet-app\.apk"#, options: .regularExpression) != nil,
                   "apps lists the companion as running in the background: \(companions.replacingOccurrences(of: "\n", with: " / "))")
            let hostDevice = SharedDevice.all.first
            let companion = hostDevice?.apps.last?.simulator
            expect(companion?.options.contains(host.path) == true && companion?.options.contains("--no-activity") == true, "the companion was started with no activity, told of the host at its launch")
            try? await Task.sleep(nanoseconds: 400_000_000)
            capture(dir.appendingPathComponent("5-bound-at-start.png"))

            // 9b. The one screen the companion has, which no launcher names, opened by the host's intent: in front, and
            // left with Back, which its engine says only by having no activity again (its launcher alias is disabled).
            guard let hostSim, let companion else { expect(false, "the host and its companion run"); finish() }
            expect(await tap(hostSim, "Open the companion"), "Open the companion is tapped")
            let inFront = await wait("the companion in front", 60, { hostDevice?.front?.simulator === companion })
            expect(await wait("its screen", 30, { await on(companion, "A second app.") }) && inFront, "the companion comes to the front with the screen the host asked for")
            try? await Task.sleep(nanoseconds: 600_000_000)
            capture(dir.appendingPathComponent("6-companion-screen.png"))
            wb.back(nil)
            expect(await wait("the host back in front", 30, { hostDevice?.front?.simulator === hostSim }), "Back on that screen brings the host back")
            let after = await ask(companion, "activity")
            expect(companion.state == .running && after == "none", "and the companion runs on, with no activity again")

            // 10. The bind of the host's first line, printed before a device was made of it: kept, and handed to the
            // device once there is one. An agent's launch makes the device a moment after the app runs, which its first
            // line may beat or not; here the device is made after it, every time.
            wb.close(device: hostDevice?.shown ?? hostSim)
            expect(await wait("the device to close", 30, { Engine.shared.simulators.isEmpty && SharedDevice.all.isEmpty }), "the host's device is closed")
            guard let alone = wb.open(host, remember: false, options: SharedDevice.peerOptions([quiet])) else { expect(false, "the host opens alone"); finish() }
            expect(await wait("the host's first line", 120, { await on(alone, "at start: installed yes, bind true") }), "alone, told of its companion at its launch, the host binds it")
            try? await Task.sleep(nanoseconds: 800_000_000)
            let early = await on(alone, "connected:")
            expect(SharedDevice.of(alone) == nil && Engine.shared.simulators.count == 1 && !early, "nothing carries the bind yet: no device, no companion")
            wb.share(alone, with: [quiet])
            expect(await wait("the service", 120, { await on(alone, "at start connected: dev.apksim.peer.PeerService") }), "a device made of it later is handed that bind, and the service connects")

            // 11. Run Apps Together, the companion chosen first: the host, which has a screen, runs first under the
            // home screen, which has its icon alone, and its first line's bind starts the companion.
            wb.close(device: alone)
            expect(await wait("the device to close", 30, { Engine.shared.simulators.isEmpty && SharedDevice.all.isEmpty }), "the device is closed")
            guard let order = SharedDevice.screenFirst([quiet, host]), let together = wb.openTogether(order) else { expect(false, "the two apps open together"); finish() }
            expect(order == [host, quiet] && together.apps.first?.apk == host && together.showsHome, "the host is the device's first app, under its home screen")
            // The host's screen is under the home screen, where its nodes are not read: the companion the bind starts
            // says the bind reached the device, and the host's own text is read once it is in front.
            expect(await wait("the companion", 120, { together.apps.last?.simulator?.state == .running }), "and its bind at its start started the companion")
            wb.stage.layoutSubtreeIfNeeded()
            expect(await wait("the home screen", 30, { tile()?.homeShown?.shownIcons.map(\.label) == ["Host"] }), "the home screen has the host's icon alone: \(tile()?.homeShown?.shownIcons.map(\.label) ?? [])")
            try? await Task.sleep(nanoseconds: 500_000_000)
            capture(dir.appendingPathComponent("7-together-home.png"))
            if let first = together.apps.first { together.openIfShown(first) {} }
            expect(await wait("the service", 60, { await on(together.front?.simulator, "at start connected: dev.apksim.peer.PeerService") }), "the host, brought to the front, says the companion's service connected at its start")

            // 12. An agent's launch of the companion with the host: it starts with no activity, under the device's
            // home screen, and the host opened from there finds it at its start.
            wb.close(device: together.shown)
            expect(await wait("the device to close", 30, { Engine.shared.simulators.isEmpty && SharedDevice.all.isEmpty }), "the device is closed")
            let launchedQuiet = await tool("launch", ["apk": quiet.path, "with": [host.path]])
            expect(launchedQuiet.contains("it has no screen of its own") && SharedDevice.all.first?.showsHome == true
                   && Engine.shared.simulators.first?.options.contains("--no-activity") == true && !launchedQuiet.contains("still animating"),
                   "the companion launched with the host starts with no activity, under the home screen: \(launchedQuiet.split(separator: "\n").first ?? "")")
            let openedHost = await tool("apps", ["action": "open", "app": "host-app"])
            expect(openedHost.contains("is in front") && openedHost.contains("at start: installed yes, bind true"), "apps open brings the host up, which sees the companion at its start: \(openedHost.split(separator: "\n").first ?? "")")
            expect(await wait("the service", 120, { await on(SharedDevice.all.first?.front?.simulator, "at start connected: dev.apksim.peer.PeerService") }), "and binds its service, which runs already")
            finish()
        }
    }
}
