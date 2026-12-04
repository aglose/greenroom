import Foundation

/// The bundled apksim release: where it is, where its state goes, and how an APK is launched with it.
/// Greenroom never reads an APK itself; it hands the path to the engine, which runs it locally.
final class Engine {
    static let shared = Engine()
    /// Launched by scripts/mcp-check.py: its GREENROOM_STATE, GREENROOM_ADD_REPOSITORY and GREENROOM_CHECK_FEEDS count.
    /// (What follows `--cli` is the `greenroom` command's own line: a text typed there is not a flag of ours.)
    static let agentCheck = CommandLine.arguments.prefix { $0 != "--cli" }.contains("--agent-check")

    /// The engine's folder: `Contents/Resources/engine` in the app, or `GREENROOM_ENGINE` for a development run.
    let root: URL
    /// Everything the engine writes (caches, app data, logs). Private to the user.
    let state: URL
    /// Whether `state` is the person's own folder (the app's, or the debug copy's) and not one a check was given.
    let stateIsThePersons: Bool
    /// Whether this is a build outside an app bundle that would run on the person's own state folder, which it
    /// does not do unless asked to in so many words (`main.swift` says why). A folder named like an app is not one:
    /// a bundle has an identifier.
    static var isBareOnThePersonsState: Bool {
        let bundled = Bundle.main.bundlePath.lowercased().hasSuffix(".app") && Bundle.main.bundleIdentifier != nil
        return !bundled && shared.stateIsThePersons && ProcessInfo.processInfo.environment["GREENROOM_OWN_STATE"] != "1"
    }

    private(set) var running: [Instance] = []
    /// The simulators shown in the workbench, oldest first. Ended ones stay until closed.
    private(set) var simulators: [Simulator] = []
    var onChange: (() -> Void)?

    final class Instance {
        let apk: URL
        let process: Process
        let log: URL
        init(apk: URL, process: Process, log: URL) { self.apk = apk; self.process = process; self.log = log }
    }

    enum Failure: LocalizedError {
        case engineMissing(URL)
        case notAnApk(URL)
        var errorDescription: String? {
            switch self {
            case .engineMissing(let u): return "The simulator engine is missing from this copy of Greenroom (\(u.path))."
            case .notAnApk(let u): return "\(u.lastPathComponent) is not an APK."
            }
        }
    }

    private init() {
        if let dev = ProcessInfo.processInfo.environment["GREENROOM_ENGINE"], !dev.isEmpty {
            root = URL(fileURLWithPath: dev)
        } else {
            root = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("engine")
        }
        // What the engine can do, read from its launcher once, here: an agent's launch asks on a thread of its own, and
        // a lazy property two threads first read at the same moment is made twice, each writing it while the other reads.
        let launcherText = (try? String(contentsOf: root.appendingPathComponent("apksim"), encoding: .utf8)) ?? ""
        supportsControlToken = launcherText.contains("--control-token-file")
        supportsNoRelaunch = launcherText.contains("--no-relaunch-on-exit")
        namesPeersAtLaunch = launcherText.contains("--peer)") && launcherText.contains("--no-activity)")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // GREENROOM_STATE: another state folder, for checks that must not touch (or meet) the person's own. Only
        // with --agent-check on the command line (scripts/mcp-check.py passes it): never from the environment alone.
        if Engine.agentCheck, let other = ProcessInfo.processInfo.environment["GREENROOM_STATE"], other.hasPrefix("/") {
            state = URL(fileURLWithPath: other, isDirectory: true)
        } else if let (flag, i) = Engine.checksWithFolder.compactMap({ f in Engine.ownArguments.firstIndex(of: f).map { (f, $0) } }).first,
                  i + 1 < Engine.ownArguments.count {
            // `--evidence-check DIR APK` (and the others of the list) keep their whole state (store, engine, app data,
            // kept sign-ins, the agent endpoint) in DIR/evidence-check/engine-state (DIR/changes-check/engine-state...).
            state = URL(fileURLWithPath: Engine.ownArguments[i + 1], isDirectory: true).resolvingSymlinksInPath()
                .appendingPathComponent(flag.dropFirst(2).replacingOccurrences(of: "-check", with: "") + "-check/engine-state", isDirectory: true)
        } else {
            // A check never gets the person's own state folder. On it, the check's copy of the app published its agent
            // endpoint over theirs (their agents then called the check), cleared the tokens of the simulators they had
            // running and showed their sessions. One that reaches here has no folder of its own (above) and stops,
            // before anything is read or written. docs/CHECKS.md says how each is started.
            if let flag = Engine.checkWithoutState { Engine.refuse(flag) }
            state = support.appendingPathComponent(Variant.stateFolder, isDirectory: true)   // "Greenroom Debug" for the debug copy
        }
        // The app's folder or the debug copy's, by whatever path it was named (a link to it is it).
        let given = state.resolvingSymlinksInPath().path
        stateIsThePersons = ["Greenroom", "Greenroom Debug"].contains { given == support.appendingPathComponent($0, isDirectory: true).resolvingSymlinksInPath().path }
    }

    /// The checks whose first argument is a folder of their own, DIR: started as their headers say, their state is in
    /// it. Every check that opens the window and takes a DIR is here; the others are refused without `--agent-check`
    /// and `GREENROOM_STATE` (below, and their own guards in AppDelegate).
    private static let checksWithFolder = [
        "--evidence-check", "--changes-check", "--scripts-check", "--map-impact-check", "--map-signin-check",
        "--sign-in-check", "--map-check", "--map-history-live", "--sessions-check", "--builds-check", "--main-check",
        "--recipes-check", "--claude-check", "--recorder-check", "--replay-check", "--snapshots-check", "--tests-check",
        "--devhooks-check", "--arrange-check", "--resize-check", "--matrix-check", "--extras-check", "--mock-check",
        "--palette-check", "--motion-check", "--network-check", "--stage-check", "--visual-check", "--compare-check",
        "--inspect-check", "--record-check", "--shared-check", "--highlight-dialog-check", "--bars-check",
    ]

    /// The `--<name>-check` on the command line, if this run is one. Not `--agent-check`, which only says the run is a
    /// check's; and not `--privacy-check`, which must run on the folder a customer's copy uses: scripts/network-check.sh
    /// moves the person's aside first and refuses while a Greenroom is running.
    private static var checkWithoutState: String? {
        ownArguments.first { ($0.hasPrefix("--") && $0.hasSuffix("-check") && $0 != "--agent-check" && $0 != "--privacy-check") || $0 == "--map-history-live" }
    }

    /// The command line up to `--cli`: what follows is the `greenroom` command's, typed by a person or an agent, and
    /// a word of theirs that is a check's flag (`greenroom type --text --network-check`) is not a check.
    private static let ownArguments = Array(CommandLine.arguments.prefix { $0 != "--cli" })

    private static func refuse(_ flag: String) -> Never {
        let name = flag.dropFirst(2).replacingOccurrences(of: "-check", with: "")
        print("[greenroom] \(name): FAIL it has no state folder of its own: give it its DIR, or --agent-check and GREENROOM_STATE set to an empty folder, never your own state (docs/CHECKS.md says how each is started)")
        exit(2)
    }

    var launcher: URL { root.appendingPathComponent("apksim") }

    var version: String {
        let v = try? String(contentsOf: root.appendingPathComponent("work/release"), encoding: .utf8)
        return v?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
    }

    private var clearedOldTokens = false

    /// Creates the state folder readable by the user alone, and puts the bundled training app where the engine
    /// looks for it, so the engine's first run downloads nothing. On the main thread only, where simulators are
    /// started: it reads `simulators`, and two calls at once would both copy the app, one failing on the other's file.
    /// Calling it again is harmless.
    func prepare() throws {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: launcher.path) else { throw Failure.engineMissing(launcher) }
        for dir in [state, engineState, logs] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        if simulators.isEmpty {
            // Tokens of simulators from an earlier run of the app: nothing answers to them now. Once a run, at the
            // first call, which comes before this run has written any. Cleared at every call with nothing on the
            // stage, a device that is never on the stage (a walk's sign-in, a tour's two) lost the token it had just
            // written to the next call, before its engine had read it, and ended at once ("did not start (no first
            // frame)"): the agent endpoint's call at launch did that to --map-signin-check's first sign-in every time.
            if !clearedOldTokens {
                clearedOldTokens = true
                try? fm.removeItem(at: engineState.appendingPathComponent("tokens", isDirectory: true))
            }
            DeviceData.sweep(in: engineState.appendingPathComponent("cache/data", isDirectory: true))   // copies an earlier run left
        }
        let bundled = root.deletingLastPathComponent().appendingPathComponent("engine-testapp.apk")
        let wanted = engineState.appendingPathComponent("testapp-\(version).apk")
        if fm.fileExists(atPath: bundled.path), !fm.fileExists(atPath: wanted.path) {
            try fm.copyItem(at: bundled, to: wanted)
        }
    }

    /// Whether this engine has `--control-token-file` (apksim after 0.53.0): its control channel then answers
    /// only this app. Older engines answer any program on this Mac.
    let supportsControlToken: Bool

    /// Whether this engine has `--no-relaunch-on-exit` (apksim 0.73.0 and later, which by default launches an app again
    /// when it restarts its own process).
    let supportsNoRelaunch: Bool

    /// Whether a launch can name the other apps of the app's device (`--peer`) and start an app with no activity
    /// (`--no-activity`): apksim 0.81.0 and later. Before it an app learned of the others only once it ran commands,
    /// after its first screen, so one that looked for a companion app or bound its service at startup found nothing,
    /// and an app with no launcher activity could not be started at all (issue 219).
    let namesPeersAtLaunch: Bool

    /// The option of a simulator that ends when its app restarts its own process, for what could not follow it there: a
    /// comparison's two, whose steps are taken together, and a sign-in's, whose script would go on in another process
    /// than it began in. (A walk's launches are crawl.py's, which reads each one's own output.) The simulators on the
    /// stage follow it.
    var endOnRestart: [String] { supportsNoRelaunch ? ["--no-relaunch-on-exit"] : [] }

    /// Whether this engine passes intents between the apps of a device they share (`system peer`, `deliver` and
    /// `result`: apksim 0.78.0 and later). With an older one the apps still share the device and its home screen, and
    /// an intent for another app goes nowhere, as it does with one app alone.
    private(set) lazy var passesIntents: Bool = atLeast(minor: 78)
    /// Whether it also carries binds, content providers and broadcasts between them (`system bind`, `bound`,
    /// `broadcast`: apksim 0.79.0 and later). Only what agents are told depends on it: an older engine prints none of
    /// the lines that ask for them.
    private(set) lazy var passesBinders: Bool = atLeast(minor: 79)

    private func atLeast(minor: Int) -> Bool {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return true }   // a source checkout says no version: taken for a new one
        return parts[0] > 0 || parts[1] >= minor
    }

    var engineState: URL { state.appendingPathComponent("engine", isDirectory: true) }
    var logs: URL { state.appendingPathComponent("logs", isDirectory: true) }

    /// Starts the APK in a simulator of its own. `options` are apksim launch options placed before the APK.
    @discardableResult
    func launch(apk: URL, options: [String] = [], onExit: ((Int32) -> Void)? = nil) throws -> Instance {
        guard apk.pathExtension.lowercased() == "apk" else { throw Failure.notAnApk(apk) }
        try prepare()
        let log = logs.appendingPathComponent("instance-\(Int(Date().timeIntervalSince1970 * 1000)).log")
        FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let out = try FileHandle(forWritingTo: log)

        let p = Process()
        p.executableURL = launcher
        p.arguments = options + [apk.path]
        var env = ProcessInfo.processInfo.environment
        env["APKSIM_HOME"] = engineState.path
        p.environment = env
        p.currentDirectoryURL = engineState
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice

        let instance = Instance(apk: apk, process: p, log: log)
        p.terminationHandler = { [weak self] proc in
            try? out.close()
            DispatchQueue.main.async {
                self?.running.removeAll { $0 === instance }
                self?.onChange?()
                onExit?(proc.terminationStatus)
            }
        }
        try p.run()
        running.append(instance)
        onChange?()
        return instance
    }

    /// Starts the APK headless for the workbench: its screen is streamed to the app and drawn there.
    func open(apk: URL, options: [String] = []) throws -> Simulator {
        guard apk.pathExtension.lowercased() == "apk" else { throw Failure.notAnApk(apk) }
        try prepare()
        let log = logs.appendingPathComponent("simulator-\(Int(Date().timeIntervalSince1970 * 1000)).log")
        let sim = Simulator(apk: apk, log: log)
        // The network inspector reads the app's own connections as they pass (no proxy, nothing changed), so the
        // network pane and timeline have the requests from the first one on.
        var inspect = options.contains("--network-inspect") ? options : options + ["--network-inspect"]
        // A loose APK that crashed for want of it before (LaunchSettings.movesSharedData); a repository's keeps it in
        // its launch options instead.
        if !inspect.contains(LaunchSettings.moveSharedData), LaunchSettings.movesSharedData(apk) { inspect.append(LaunchSettings.moveSharedData) }
        try sim.start(launcher: launcher, stateDir: engineState, options: inspect, controlToken: supportsControlToken)
        simulators.append(sim)
        onChange?()
        return sim
    }

    /// Puts `new` where `old` stood in the list and drops `old` (a relaunch keeps its place on the stage).
    func replace(_ old: Simulator, with new: Simulator) {
        SharedDevice.replaced(old, with: new)   // on a device several apps share, the app is the new one's now
        if let at = simulators.firstIndex(where: { $0 === old }) {
            simulators.removeAll { $0 === new }
            simulators.insert(new, at: min(at, simulators.count))
            simulators.removeAll { $0 === old }
        }
        onChange?()
    }

    /// Simulators taken off the stage that have not exited yet, or whose JVM still holds its data slot (it can for a moment
    /// after the process has exited: Checkpoints.waitUntilReleased).
    private(set) var closing: [Simulator] = []

    func close(_ sim: Simulator) {
        ScreenRecording.shared.finishSync(sim)   // a recording of it ends here, as a finished file
        sim.quit()
        simulators.removeAll { $0 === sim }
        SharedDevice.closed(sim)   // an app of a device several share: the device goes with its last one
        closing.append(sim)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            Checkpoints.waitUntilReleased(by: sim)
            DispatchQueue.main.async { self?.closing.removeAll { $0 === sim } }
        }
        onChange?()
    }

    var screenshots: URL { engineState.appendingPathComponent("screenshots", isDirectory: true) }

    /// Asks every simulator to quit immediately (`SIGTERM`, with a bounded wait and `SIGKILL` fallback so no engine
    /// child processes stay alive inside the app bundle during a Sparkle update swap) and stops the engine's standbys.
    func stopAll() {
        for i in running where i.process.isRunning { i.process.terminate() }
        // The ones closing too: their SIGTERM, 3 s after `quit`, never comes once the app has exited.
        let all = simulators + closing.filter { c in !simulators.contains { $0 === c } }
        for s in all { s.terminateNow() }
        let simDeadline = Date().addingTimeInterval(1.5)
        for s in all where s.isProcessRunning {
            let remaining = simDeadline.timeIntervalSinceNow
            if remaining > 0 { s.waitUntilExit(timeout: remaining) }
            else { s.killNow() }
        }
        let p = Process()
        p.executableURL = launcher
        p.arguments = ["--stop-standbys"]
        var env = ProcessInfo.processInfo.environment
        env["APKSIM_HOME"] = engineState.path
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        // Bounded: this runs as the app quits, and quitting must not hang on the engine or outlast Sparkle's relaunch.
        let deadline = Date().addingTimeInterval(2)
        while p.isRunning, Date() < deadline { usleep(50_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
    }
}
