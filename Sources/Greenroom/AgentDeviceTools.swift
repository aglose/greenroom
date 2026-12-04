import Foundation

/// What agents have of a device several apps share (SharedDevice): `launch` with `with` makes one, `apps` lists its apps
/// and brings one to the front, and an answer about one of its apps says when another came to the front.
extension AgentTools {
    static let sharedTools: [(name: String, description: String, schema: [String: Any])] = [
        ("apps", "The apps of a device several apps share (launch with `with` makes one): which is in front, which run and as which simulators. "
            + "Each app is a simulator of its own, so every tool works on it by its id; the device shows one of them at a time, or its home screen. "
            + "An intent of one app for another's exported activity (startActivity, startActivityForResult) opens that app in front, and its "
            + "result goes back to the app that asked; a bind of another app's service, a use of its content provider or a broadcast for it "
            + "reaches it in the background, started for it when it does not run. action list (default); open brings app to the front, starting it when it does not run, "
            + "and answers with its screen (an app with no launcher activity has none: open starts it in the background); home shows the home screen, where the person opens an app by its icon.", schema([
            "action": ["type": "string", "enum": ["list", "open", "home"]],
            "app": ["type": "string", "description": "for open: the app's label, its APK's file name, its package, or its simulator's id (s2)"],
        ])),
    ]

    func sharedCall(_ name: String, _ args: [String: Any], _ connection: Connection) throws -> [[String: Any]]? {
        guard name == "apps" else { return nil }
        return text(try apps(args))
    }

    /// The device a call is about: the one `sim` is an app of, else the only one there is.
    private func device(_ args: [String: Any]) throws -> SharedDevice {
        if args["sim"] is String {
            let s = try pick(args)
            guard let d = DispatchQueue.main.sync(execute: { SharedDevice.of(s).flatMap { $0.alone ? nil : $0 } }) else {
                throw Failure(message: "\(id(s)) has its device to itself: launch with `with` starts an app on a device it shares with others")
            }
            return d
        }
        let all = DispatchQueue.main.sync { SharedDevice.all.filter { !$0.alone } }
        if all.count == 1 { return all[0] }
        throw Failure(message: all.isEmpty ? "no device is shared by several apps: launch with `with` starts one"
                                           : "several devices are shared by apps: say which with sim, the id of one of its apps (simulators lists them)")
    }

    private func apps(_ args: [String: Any]) throws -> String {
        let device = try device(args)
        switch args["action"] as? String ?? "list" {
        case "list":
            return listing(device)
        case "home":
            DispatchQueue.main.sync { device.home(); device.forgetNews() }
            return "the device shows its home screen\n" + listing(device)
        case "open":
            guard let want = (args["app"] as? String)?.trimmingCharacters(in: .whitespaces), !want.isEmpty else {
                throw Failure(message: "open needs app: " + names(device))
            }
            let found: SharedDevice.App? = DispatchQueue.main.sync {
                device.app(named: want) ?? device.apps.first { app in app.simulator.map { self.id($0) == want } ?? false }
            } ?? self.app(packaged: want, on: device)
            guard let app = found else { throw Failure(message: "no app \(want) on this device: " + names(device)) }
            // An app with no launcher activity (services, providers and receivers alone) has no screen to bring to
            // the front: it is started in the background, as a bind of its service starts it (issues 219, 220). An
            // engine before 0.81.0 could not start one at all: it ended while starting, exit 2, which read as a crash.
            let its: (apk: URL, label: String) = DispatchQueue.main.sync { (app.apk, app.label) }
            if APKIdentity.hasLauncher(of: its.apk) == false {
                guard Engine.shared.namesPeersAtLaunch else {
                    throw Failure(message: "\(its.label) has no screen to open: \(its.apk.lastPathComponent) has no launcher activity. "
                        + "The engine (\(Engine.shared.version)) starts an app on that activity alone, so it cannot run this one, for another app's bind either")
                }
                let behind: Simulator? = DispatchQueue.main.sync {
                    guard device.startBehind(app) else { return nil }
                    device.forgetNews()
                    return app.simulator
                }
                guard let behind else { throw Failure(message: "Greenroom could not start \(its.apk.lastPathComponent)") }
                try waitUntilRuns(behind, name: its.apk.lastPathComponent)
                // It may show an activity all the same, one another app's intent started: then it opens as any app. An
                // answer that is no activity's name (it ended meanwhile, or did not answer) is no screen to open either.
                let shows = behind.sendSync("activity", timeout: 60).trimmingCharacters(in: .whitespacesAndNewlines)
                if shows.hasPrefix("error") { throw Failure(message: "\(its.label) did not say whether it shows an activity: \(shows)") }
                if shows == "none" || shows.isEmpty {
                    let label = DispatchQueue.main.sync { app.label }
                    return "\(id(behind)) \(label) runs in the background: it has no launcher activity, so no screen to bring to the front. "
                        + "The other apps' binds, content providers and broadcasts reach it\n" + listing(device)
                }
            }
            let opened: Simulator? = DispatchQueue.main.sync {
                guard device.open(app) else { return nil }
                device.forgetNews()
                return app.simulator
            }
            guard let sim = opened else { throw Failure(message: "Greenroom could not start \(app.apk.lastPathComponent)") }
            currentSim = sim
            try waitUntilRuns(sim, name: app.apk.lastPathComponent)
            let settled = sim.sendSync("settle 20000 300", timeout: 30)
            sim.tree.update(nodes(sim))
            let label = DispatchQueue.main.sync { app.label }
            var head = "\(id(sim)) \(label) is in front | \(activity(sim))"
            if Self.stillAnimating(settled) { head += " (still animating)" }
            return ([head] + sim.tree.nodes.filter { !$0.label.isEmpty || $0.click }.map(\.line)).joined(separator: "\n")
        default:
            throw Failure(message: "action is list, open or home")
        }
    }

    /// Waits for a simulator that was just started to run, as `launch` does.
    func waitUntilRuns(_ sim: Simulator, name: String) throws {
        let deadline = Date().addingTimeInterval(150)
        while Date() < deadline {
            let state = DispatchQueue.main.sync { sim.state }
            if state == .running { return }
            if case .ended(let code) = state { throw Failure(message: "\(name) ended while starting (exit \(code)):\n" + tail(sim, 12)) }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw Failure(message: "\(name) did not start within 150 s")
    }

    /// An app of the device by its package, read from each APK's own manifest, here and not on the main thread: an
    /// app that has not run yet has no simulator to say it, so `open` did not know it by its package (issue 220).
    private func app(packaged want: String, on device: SharedDevice) -> SharedDevice.App? {
        let apps = DispatchQueue.main.sync { device.apps.map { (app: $0, apk: $0.apk) } }
        return apps.first { APKIdentity.package(of: $0.apk)?.lowercased() == want.lowercased() }?.app
    }

    private func names(_ device: SharedDevice) -> String {
        DispatchQueue.main.sync { device.apps.map(\.label).joined(separator: ", ") }
    }

    /// A device's apps, a line each: its label, its simulator, where it stands, its APK.
    private func listing(_ device: SharedDevice) -> String {
        // The apps that wait to be opened and have no launcher activity, from their APKs' manifests, read before the
        // main thread is asked: `open` has no screen of theirs to bring to the front, and the list says so.
        let waiting = DispatchQueue.main.sync { device.apps.filter { $0.simulator == nil }.map(\.apk) }
        let screenless = Set(waiting.filter { APKIdentity.hasLauncher(of: $0) == false }.map(\.path))
        return DispatchQueue.main.sync {
            let head = device.front.map { "in front: \($0.label)" } ?? "showing its home screen"
            return (["device of \(device.apps.count) apps, \(head)"] + device.apps.map { app in
                let where_: String
                if let sim = app.simulator {
                    switch sim.state {
                    case .ended: where_ = "\(self.id(sim)) ended"
                    case .starting: where_ = "\(self.id(sim)) starting" + (device.front === app ? ", in front" : "")
                    default:
                        where_ = "\(self.id(sim)) " + (device.front === app ? "in front" : app.hasLauncher == false ? "in the background (no launcher activity: no screen of its own)" : "in the background")
                    }
                } else {
                    where_ = !screenless.contains(app.apk.path) ? "not started (apps open starts it)"
                        : Engine.shared.namesPeersAtLaunch ? "not started (no launcher activity: another app's bind, or apps open, starts it in the background)"
                        : "not started (no launcher activity: it has no screen to open)"
                }
                return "\(app.label) | \(where_) | \(app.apk.path)"
            }).joined(separator: "\n")
        }
    }

    /// The APKs `launch` names in `with`, read before anything is started: each a readable .apk, or the sample app.
    func together(_ args: [String: Any]) throws -> [URL] {
        guard let given = args["with"] else { return [] }
        guard let paths = given as? [String], !paths.isEmpty, paths.count <= 12 else { throw Failure(message: "with is a list of up to 12 .apk paths") }
        return try paths.map { path in
            if path == "sample" {
                guard FileManager.default.isReadableFile(atPath: EmptyStage.sampleAPK.path) else { throw Failure(message: "this copy of Greenroom has no sample app: pass the path of an .apk") }
                return EmptyStage.sampleAPK
            }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard url.pathExtension.lowercased() == "apk", FileManager.default.isReadableFile(atPath: url.path) else {
                throw Failure(message: "\(path), in with, is not a readable .apk file")
            }
            return url
        }
    }

    /// Makes a launched simulator share its device with `others`, and says so for the launch's answer. One that
    /// already shares a device keeps it.
    func share(_ sim: Simulator, with others: [URL]) -> String {
        guard !others.isEmpty else {
            let apps: [String]? = DispatchQueue.main.sync { SharedDevice.of(sim).flatMap { d in d.alone ? nil : d.apps.filter { $0.simulator !== sim }.map(\.label) } }
            return apps.map { " | shares its device with \($0.joined(separator: ", ")) (apps lists them)" } ?? ""
        }
        return DispatchQueue.main.sync {
            if let device = SharedDevice.of(sim), !device.alone {
                let has = Set(device.apps.map { $0.apk.standardizedFileURL.path })
                let missing = others.filter { !has.contains($0.standardizedFileURL.path) }.map(\.lastPathComponent)
                return " | shares its device with \(device.apps.filter { $0.simulator !== sim }.map(\.label).joined(separator: ", "))"
                    + (missing.isEmpty ? "" : " (not with \(missing.joined(separator: ", ")): a device keeps the apps it was started with; close its simulators to start it with others)")
            }
            guard let workbench = self.workbench else { return "" }
            let device = workbench.share(sim, with: others)
            device.forgetNews()
            var with = " | shares its device with \(device.apps.dropFirst().map(\.label).joined(separator: ", "))"
            // It ran before it had a device to share: the others are told to it now, not at its launch. A plain launch
            // again gives the same running simulator back; one of its build (apk) starts it again in its place.
            if Engine.shared.namesPeersAtLaunch, !sim.options.contains("--peer") {
                with += " (it was running already, so it knows them from now on and not from its start: launch with apk, its build, starts it again knowing them, its data kept)"
            }
            // An app of services alone, started with no activity: the device shows its home screen over it.
            if sim.options.contains("--no-activity") {
                with += " (it has no screen of its own: the device shows its home screen, and apps open brings one of them to the front)"
            }
            guard Engine.shared.passesIntents else {
                return with + " (apps lists and opens them; this engine, \(Engine.shared.version), passes no intents between apps: apksim 0.78.0 and later does)"
            }
            return with + ": an intent for one of their exported activities opens it in front, as a simulator of its own, "
                + (Engine.shared.passesBinders ? "a bind of one of their services, a use of one of their content providers or an explicit broadcast "
                    + "starts it in the background, " : "")
                + "and this app's PackageManager sees the ones its <queries> name, or all of them below target 30 (apps lists and opens them)"
        }
    }

    /// What happened on the device a simulator shares since an agent was last told, for the end of an answer. After
    /// an action it waits a moment: the app's intent for another app is read from the engine's output, which is behind
    /// the action's own answer by a few milliseconds.
    func deviceNews(_ sim: Simulator, acted: Bool) -> String? {
        guard DispatchQueue.main.sync(execute: { SharedDevice.of(sim) != nil }) else { return nil }
        if acted { Thread.sleep(forTimeInterval: 0.15) }
        let lines: [String] = DispatchQueue.main.sync { SharedDevice.of(sim)?.news { self.id($0) } ?? [] }
        return lines.isEmpty ? nil : lines.map { "--- " + $0 }.joined(separator: "\n")
    }
}
