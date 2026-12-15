import AppKit

// `GREENROOM_STATE=EMPTY_DIR Greenroom --agent-check --smoke APK` (CI and scripts/bundle.sh --check): runs the APK headless in the bundled engine until its
// first frame, prints the engine's output, and exits with its status. No window, no app.
let arguments = CommandLine.arguments

// `Greenroom --cli ...`: the `greenroom` command (bin/greenroom runs this). First, so nothing typed after it is
// taken for one of the flags below.
if let i = arguments.firstIndex(of: "--cli") { CLI.run(Array(arguments[(i + 1)...])) }
// `Greenroom --mcp`: the agent interface on stdin and stdout, passed on to the running app (AgentShim).
if arguments.contains("--mcp") { AgentShim.run() }
// `Greenroom --link-apk APK [--pr N] [--worktree DIR] [--open]`: link a local APK to a PR/session in the running app.
if let i = arguments.firstIndex(of: "--link-apk") { AgentShim.linkAPK(args: Array(arguments[(i + 1)...])) }
// `Greenroom --connect-check DIR`: Connect Claude Code against a stand-in `claude` (ConnectCheck).
if let i = arguments.firstIndex(of: "--connect-check"), i + 1 < arguments.count { ConnectCheck.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --real-harness ID look|connect|disconnect`: one connector against the real harness, by hand (RealHarness).
if let i = arguments.firstIndex(of: "--real-harness") { RealHarness.run(id: i + 1 < arguments.count ? arguments[i + 1] : "", action: i + 2 < arguments.count ? arguments[i + 2] : "") }
// `Greenroom --t3-check DIR`: T3 Code's threads through a stand-in `t3` (T3Check).
if let i = arguments.firstIndex(of: "--t3-check"), i + 1 < arguments.count { T3Check.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --t3-live REPO`: one read of your own T3 Code's threads for REPO, printed.
if let i = arguments.firstIndex(of: "--t3-live"), i + 1 < arguments.count { T3Check.live(repo: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --map-contract-check [DIR]`: map history's stored form and its fixtures (MapFixtures).
if let i = arguments.firstIndex(of: "--map-contract-check") {
    MapContractCheck.run(dir: i + 1 < arguments.count ? URL(fileURLWithPath: arguments[i + 1]) : nil)
}
// `Greenroom --map-store-check DIR`: the map history store, headless, against small walks written into DIR.
if let i = arguments.firstIndex(of: "--map-store-check"), i + 1 < arguments.count { MapStoreCheck.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --map-pairing-check`: map history's pairing finds the fixtures' lineages (MapPairing).
if arguments.contains("--map-pairing-check") { MapPairingCheck.run() }
// `Greenroom --map-history-check DIR`: map history wired into comparisons (History), headless, no engine (HistoryCheck).
if let i = arguments.firstIndex(of: "--map-history-check"), i + 1 < arguments.count { HistoryCheck.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --map-share-check DIR`: map sharing through git between a bare origin and clones, headless, no network (MapShareCheck).
if let i = arguments.firstIndex(of: "--map-share-check"), i + 1 < arguments.count { MapShareCheck.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --map-impact-check DIR [APK]`: walking only what changed (MapImpact, the seeded walk, misses), headless (MapImpactCheck).
if let i = arguments.firstIndex(of: "--map-impact-check"), i + 1 < arguments.count {
    MapImpactCheck.run(dir: URL(fileURLWithPath: arguments[i + 1]), apk: i + 2 < arguments.count ? URL(fileURLWithPath: arguments[i + 2]) : nil)
}
// `Greenroom --answers-check`: what an action and the network tool answer, from made-up screens and bodies (AnswersCheck).
if arguments.contains("--answers-check") { AnswersCheck.run() }
// `Greenroom --tree-check`: the engine's accessibility tree, view hierarchy and windows, and the lines the tree tool makes of them (TreeCheck).
if arguments.contains("--tree-check") { TreeCheck.run() }
// `Greenroom --logs-check`: what the logs tool answers of made-up log lines: tag, level, match and its group, cut lines (LogsCheck).
if arguments.contains("--logs-check") { LogsCheck.run() }
// `Greenroom --qr-check`: QR codes on made-up screens decoded where they are, and which may go to the browser (QRCheck).
if arguments.contains("--qr-check") { QRCheck.run() }
// `Greenroom --inspector-check`: the inspector's rows, keys, filters and differences from made-up answers (InspectorCheck).
if arguments.contains("--inspector-check") { InspectorCheck.run() }
// `Greenroom --unreachable-check`: the stage's "Can't reach" notice from made-up network rows (UnreachableCheck).
if arguments.contains("--unreachable-check") { UnreachableCheck.run() }
// `Greenroom --device-shape-check`: which body a screen is drawn in, from made-up launches and sizes (DeviceShapeCheck).
if arguments.contains("--device-shape-check") { DeviceShapeCheck.run() }
// `Greenroom --highlight-check [DIR]`: what an agent points out on a screen, from made-up screens; with DIR it draws them too (HighlightCheck).
if let i = arguments.firstIndex(of: "--highlight-check") {
    HighlightCheck.run(dir: i + 1 < arguments.count && !arguments[i + 1].hasPrefix("--") ? URL(fileURLWithPath: arguments[i + 1]) : nil)
}
// `Greenroom --recent-labels-check`: what the sidebar's Recent rows say of an APK, from made-up worktrees and builds (RecentLabelsCheck).
if arguments.contains("--recent-labels-check") { RecentLabelsCheck.run() }
// `Greenroom --git-check`: git's turns beside a scan of every worktree, and a timeout with the thread pool full (GitCheck).
if arguments.contains("--git-check") { GitCheck.run() }
// `Greenroom --claude-scale-check`: joining Claude Code's sessions costs in step with their number (ClaudeScaleCheck).
if arguments.contains("--claude-scale-check") { ClaudeScaleCheck.run() }
// `Greenroom --map-layout-check`: the map's layout (MapLayout) on the fixtures.
if arguments.contains("--map-layout-check") { MapLayoutCheck.run() }
// `Greenroom --map-git-check DIR`: map snapshots in git refs, between a bare repository and two clones (MapGitCheck).
if let i = arguments.firstIndex(of: "--map-git-check"), i + 1 < arguments.count { MapGitCheck.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --map-import WALK_DIR --repo REPO --commit SHA ...`: files a walk as a map snapshot by hand (MapTool).
if let i = arguments.firstIndex(of: "--map-import") { MapTool.run(Array(arguments[(i + 1)...])) }
// `Greenroom --map-surface-check DIR`: the map's renderer on 2,000 made-up screens, in a window of its own (MapSurfaceCheck).
if let i = arguments.firstIndex(of: "--map-surface-check"), i + 1 < arguments.count { MapSurfaceCheck.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --map-export-check DIR`: the HTML export of the "mixed" and "grow" pairs, headless (MapExportCheck).
if let i = arguments.firstIndex(of: "--map-export-check"), i + 1 < arguments.count { MapExportCheck.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --map-navigator-check DIR`: getting around the map (filters, changes first, groups, search, minimap, keys) on made-up maps (MapNavigatorCheck).
if let i = arguments.firstIndex(of: "--map-navigator-check"), i + 1 < arguments.count { MapNavigatorCheck.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --map-detail-check DIR`: the map's detail column and time strip on a made-up history (MapDetailCheck).
if let i = arguments.firstIndex(of: "--map-detail-check"), i + 1 < arguments.count { MapDetailCheck.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --map-walks DIR WALK_A WALK_B`: two finished walks through import, pairing, diff and the HTML export (MapWalksTool).
if let i = arguments.firstIndex(of: "--map-walks"), i + 3 < arguments.count {
    MapWalksTool.run(dir: URL(fileURLWithPath: arguments[i + 1]), a: URL(fileURLWithPath: arguments[i + 2]), b: URL(fileURLWithPath: arguments[i + 3]))
}
// `Greenroom --sign-in-check DIR`: the kept sign-in's store, a walk's sign-in wall, and the recorded script (SignInCheck).
if let i = arguments.firstIndex(of: "--sign-in-check"), i + 1 < arguments.count { SignInCheck.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --walk-defaults-check DIR`: a walk's defaults (the whole app, devices at once), its events, and what is kept (WalkDefaultsCheck).
if let i = arguments.firstIndex(of: "--walk-defaults-check"), i + 1 < arguments.count { WalkDefaultsCheck.run(dir: URL(fileURLWithPath: arguments[i + 1])) }
// `Greenroom --jobs-check [DIR]`: the job queue's order, lanes, limit, holds, pauses and gates, on stand-in jobs; with
// DIR, its list and chip are drawn there as PNGs (JobsCheck).
if let i = arguments.firstIndex(of: "--jobs-check") {
    JobsCheck.run(dir: i + 1 < arguments.count ? URL(fileURLWithPath: arguments[i + 1]) : nil)
}
/// A build that is not inside an app bundle (`swift build`'s product) does not run on the person's own state
/// folder. What gets this far would start the engine there, or open as the app itself: the person's sessions shown,
/// git run in their repositories, and the agent endpoint of the Greenroom they have open taken from it. That
/// happened: a stale build was given a check's flag it did not know, and so opened as the app. A check has a state
/// folder of its own (GREENROOM_STATE with --agent-check, or its DIR), and the app is the bundle.
func refuseThePersonsStateOutsideABundle() {
    guard Engine.isBareOnThePersonsState else { return }
    FileHandle.standardError.write(Data("""
        greenroom: this is a build outside an app bundle, and it would run on your own state folder
        (\(Engine.shared.state.path)).
        A check runs as: GREENROOM_STATE=<empty folder> GREENROOM_ENGINE=<engine> Greenroom --background --agent-check --<name>-check ...
        (a flag this build does not know is not a check: it would open the app). To run the app, build the debug
        copy (scripts/bundle.sh --variant debug). To run this build on your own state all the same, set GREENROOM_OWN_STATE=1.

        """.utf8))
    exit(2)
}

// `GREENROOM_STATE=EMPTY_DIR Greenroom --agent-check --feedback-check`: Report Feedback formatting, URL truncation, and screenshot staging (FeedbackCheck).
if arguments.contains("--feedback-check") {
    refuseThePersonsStateOutsideABundle()   // it stages screenshots under the state folder
    FeedbackCheck.run()
}
// Both smoke runs use a signed bundle too. A bundle in a scratch checkout still has the installed
// app's identity, and preparing the engine there would sweep the running app's simulator tokens.
if let mode = arguments.first(where: { $0 == "--smoke" || $0 == "--smoke-stream" }) {
    guard Engine.agentCheck, ProcessInfo.processInfo.environment["GREENROOM_STATE"]?.hasPrefix("/") == true,
          !Engine.shared.stateIsThePersons, let i = arguments.firstIndex(of: mode), i + 1 < arguments.count else {
        FileHandle.standardError.write(Data("greenroom: smoke runs require --agent-check, a separate GREENROOM_STATE and an APK\n".utf8))
        exit(2)
    }
}
if let i = arguments.firstIndex(of: "--smoke"), i + 1 < arguments.count {
    let apk = URL(fileURLWithPath: arguments[i + 1])
    do {
        var status: Int32 = 1
        let instance = try Engine.shared.launch(apk: apk, options: ["--headless", "--exit-after-first-frame"])
        instance.process.waitUntilExit()
        status = instance.process.terminationStatus
        let log = (try? String(contentsOf: instance.log, encoding: .utf8)) ?? ""
        print(log, terminator: "")
        print("[greenroom] smoke: engine \(Engine.shared.version) exit \(status)")
        Engine.shared.stopAll()
        exit(status)
    } catch {
        FileHandle.standardError.write(Data("[greenroom] smoke failed: \(error.localizedDescription)\n".utf8))
        exit(2)
    }
}

// `GREENROOM_STATE=EMPTY_DIR Greenroom --agent-check --smoke-stream APK`: the workbench's path without a window. Starts the APK headless, connects the
// control channel and the screen stream, decodes frames for a few seconds while tapping and typing, and reports.
if let i = arguments.firstIndex(of: "--smoke-stream"), i + 1 < arguments.count {
    do {
        let sim = try Engine.shared.open(apk: URL(fileURLWithPath: arguments[i + 1]))
        // Counted on the frame reader's thread and read by the timer on the main thread, so under a lock.
        let counted = NSLock()
        var count = 0, first: Double?
        let started = Date()
        sim.onSample = { _ in
            counted.lock(); defer { counted.unlock() }
            count += 1
            if first == nil { first = Date().timeIntervalSince(started) }
        }
        func decoded() -> (samples: Int, firstFrame: Double?) { counted.lock(); defer { counted.unlock() }; return (count, first) }
        var stats = "", activity = ""
        func finish() {
            let size = sim.deviceSize
            let (samples, firstFrame) = decoded()
            print("[greenroom] smoke-stream: \(samples) frames decoded, first after \(String(format: "%.2f", firstFrame ?? -1)) s, device \(Int(size.width))x\(Int(size.height)), state \(sim.state)")
            print("[greenroom] activity: \(activity)")
            print("[greenroom] control channel: \(sim.isPrivate ? "token required" : "open to local programs (this engine has no --control-token-file)")")
            print("[greenroom] stats: \(stats.prefix(160))")
            let ok = samples > 0 && size.width > 0 && !activity.isEmpty && !activity.hasPrefix("error")
            if !ok, let log = try? String(contentsOf: sim.log, encoding: .utf8) {
                print("[greenroom] engine log, last lines:\n" + log.split(separator: "\n").suffix(25).joined(separator: "\n"))
            }
            Engine.shared.stopAll()
            exit(ok ? 0 : 1)
        }
        // Wait for the first frame (a cold engine on a slow machine takes a while), then drive the app briefly.
        var waited = 0.0
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { timer in
            waited += 0.25
            let ended: Bool = { if case .ended = sim.state { return true }; return false }()
            let shown = decoded().firstFrame != nil
            guard shown || waited >= 120 || ended else { return }
            timer.invalidate()
            guard shown else { finish(); return }
            sim.send("tap 411 600")
            sim.type("hi there")
            sim.send("activity") { activity = $0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { sim.send("stats") { stats = $0 } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish() }
        }
        RunLoop.main.run()
    } catch {
        FileHandle.standardError.write(Data("[greenroom] smoke-stream failed: \(error.localizedDescription)\n".utf8))
        exit(2)
    }
}

refuseThePersonsStateOutsideABundle()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
