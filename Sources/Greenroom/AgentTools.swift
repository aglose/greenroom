import AppKit
import Foundation

/// What an agent may do: the tools, their schemas and their answers. Every action answers with what changed on
/// screen since the last answer, in compact lines, so an agent seldom needs the whole screen or a picture.
final class AgentTools {
    struct Failure: Error { let message: String }

    weak var workbench: Workbench? {
        didSet { recording.onChange = { [weak self] in self?.workbench?.agentChanged() } }
    }
    /// The recording of an agent's session on a session's simulator (AgentRecording.swift).
    let recording = AgentRecording()
    /// The simulator the tool being run acts on, set while it runs. Calls on different simulators run at the same
    /// time (AgentServer's lanes), each on a thread of its own, so it is kept with the thread.
    var currentSim: Simulator? {
        get { Thread.current.threadDictionary["greenroom.currentSim"] as? Simulator }
        set { Thread.current.threadDictionary["greenroom.currentSim"] = newValue }
    }
    /// When the last check on this thread read a text that was gone by the time the screen settled: its moment in the
    /// recording (`noteCheck`). Nil when what it answered is on the settled screen.
    var checkSeen: Date? {
        get { Thread.current.threadDictionary["greenroom.checkSeen"] as? Date }
        set { Thread.current.threadDictionary["greenroom.checkSeen"] = newValue }
    }
    /// Where the nodes the last check on this thread matched were on the settled screen, in fractions of it
    /// (`Work.Spec.Criterion.region`), for `noteCheck`. Nil when it matched none.
    var checkRegion: [Double]? {
        get { Thread.current.threadDictionary["greenroom.checkRegion"] as? [Double] }
        set { Thread.current.threadDictionary["greenroom.checkRegion"] = newValue }
    }
    /// The folder of the newest `changes` answer of each session (by worktree path), for `screenshot`'s `screen`.
    var lastChanges: [String: ChangeSet] = [:]
    let changesLock = NSLock()
    /// Base resolutions in progress (by session and base): a call that gives up waiting leaves one running, and the next call joins it.
    var pendingResolves: [String: ResolveBox] = [:]
    final class ResolveBox { let group = DispatchGroup(); var result: BaseResolution? }
    /// One line per call, for the person watching (main thread).
    var onActivity: ((_ tool: String, _ summary: String, _ failed: Bool, _ session: Session?) -> Void)?

    /// Who is calling: the shim's working folder and its parent process (the agent), as it said, and the session
    /// the folder is a worktree of (nil: none, or a folder outside every added repository). Hints, not rights.
    struct Connection {
        var cwd: URL?
        var parent: Int32?
        /// Optional subagent/verifier identifier (`X-Greenroom-Agent-Id` / `GREENROOM_AGENT_ID` / `GREENROOM_AGENT_ROLE`)
        /// so a QA/verifier subagent inside a single harness can be distinguished from the author (docs/SDLC-PLAN.md, S9).
        var agentId: String? = nil
        var session: Session?
        /// With no session: why the folder's repository was not added by this call (AgentAdoption), for the answer.
        var why: String?
        /// The call named its worktree (its `worktree` argument): `session` is that one's, and with none `why` is the answer.
        var asked = false
        /// The worktrees (paths) this connection's calls have named: a call that drives one's simulator is that session's.
        var worktrees: Set<String> = []

        /// True when this connection carries a distinct subagent identifier inside a parent harness process.
        var isSubagent: Bool { agentId != nil && parent != nil }

        /// The agent behind the connection, as far as Greenroom can tell one from another: its process, named by
        /// its id and when it started (an id alone is given to another process in time), plus `#agentId` when a
        /// subagent/verifier identity was provided. Nil: an older shim said none.
        var agent: String? {
            let base = parent.map { pid in AgentTools.started(pid).map { "\(pid)@\($0)" } ?? String(pid) }
            if let base, let agentId { return "\(base)#\(agentId)" }
            return base ?? agentId
        }
    }

    /// The second a process started in, as the system has it. Nil: there is no such process.
    static func started(_ pid: Int32) -> Int? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard pid > 0, sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return Int(info.kp_proc.p_un.__p_starttime.tv_sec)
    }

    /// Whether an agent's process still runs: that process, not a later one with its id.
    static func alive(_ agent: String) -> Bool {
        let proc = String(agent.split(separator: "#", maxSplits: 1).first ?? "")
        let parts = proc.split(separator: "@")
        guard let pid = parts.first.flatMap({ Int32($0) }), pid > 0 else { return false }
        guard parts.count == 2, let start = Int(parts[1]) else { return kill(pid, 0) == 0 || errno == EPERM }
        return started(pid) == start
    }

    /// The person at the Mac paused the agent: actions are refused until it is lifted. Set on the main thread and
    /// asked by every call on its own thread, so it is kept under `takenLock` as the count of pauses is.
    var paused: Bool {
        get { takenLock.lock(); defer { takenLock.unlock() }; return isPaused }
        set { takenLock.lock(); if newValue, !isPaused { pauses += 1 }; isPaused = newValue; takenLock.unlock() }
    }
    private var isPaused = false
    private var pauses = 0

    private var ids: [ObjectIdentifier: String] = [:]
    private var nextID = 1
    private let idsLock = NSLock()

    // MARK: Taking over one session's device

    /// The sessions (by worktree path) whose device the person took over: their agents' actions wait until it is
    /// handed back. Kept in memory: a new launch of the app starts with every device the agents'.
    private var taken: [String: Date] = [:]
    /// The sessions whose agent was refused meanwhile: it is told when the device is handed back.
    private var refused = Set<String>()
    /// How often each session's device was taken: a sequence asks whether it was since it began.
    private var takes: [String: Int] = [:]
    private var notices: [String: [String]] = [:]
    private let takenLock = NSLock()

    func takenSince(_ worktree: String) -> Date? { takenLock.lock(); defer { takenLock.unlock() }; return taken[worktree] }

    func takeOver(_ worktree: String) {
        takenLock.lock()
        if taken[worktree] == nil { taken[worktree] = Date(); takes[worktree, default: 0] += 1 }
        takenLock.unlock()
    }

    func handBack(_ worktree: String) {
        takenLock.lock()
        taken[worktree] = nil
        let tell = refused.remove(worktree) != nil
        takenLock.unlock()
        if tell { addNotice(worktree, "The person handed the device back: you can act on it again.") }
    }

    /// Something Greenroom has to tell the agent of a session, once: the device was handed back, CI ended. It rides
    /// on the agent's next call's answer, or on its turn's end where the harness's hook carries words.
    func addNotice(_ worktree: String, _ text: String) {
        takenLock.lock()
        var list = notices[worktree] ?? []
        if !list.contains(text) { list.append(text) }
        notices[worktree] = Array(list.suffix(8))
        takenLock.unlock()
    }

    /// Takes back notices not yet given that an answer already said.
    func dropNotices(_ worktree: String, where said: (String) -> Bool) {
        takenLock.lock(); defer { takenLock.unlock() }
        guard let list = notices[worktree] else { return }
        let left = list.filter { !said($0) }
        notices[worktree] = left.isEmpty ? nil : left
    }

    func takeNotice(_ worktree: String) -> String? {
        takenLock.lock(); defer { takenLock.unlock() }
        return notices.removeValue(forKey: worktree)?.joined(separator: "\n")
    }

    /// How often the person paused agents or took this session's device: a sequence that sees it change stops,
    /// even when they resumed or handed back meanwhile, as the screen may not be what its next step was meant for.
    func interruptions(_ worktree: String?) -> Int {
        takenLock.lock(); defer { takenLock.unlock() }
        return pauses + (worktree.flatMap { takes[$0] } ?? 0)
    }

    /// The session a call acts on: the one whose simulator it names (or would reach), else the caller's own.
    func target(_ name: String, _ args: [String: Any], _ connection: Connection) -> String? {
        if args["sim"] is String || AgentTools.drives(name, args) || name == "close" || AgentTools.savesCheckpoint(name, args),
           let s = try? pick(args), let owner = sessionOf(s) { return owner.worktree.path }
        return connection.session?.worktree.path
    }

    /// What the server tells an agent about itself (`initialize`). The Debug copy says what it is first, so an
    /// agent that has both servers does not pick it to test an app. Some clients cut this at 4,096 characters.
    static let instructions = instructions(debug: Variant.isDebug)
    static let debugNotice = "This is Greenroom Debug, the development build of Greenroom itself. Use it only when asked to test the debug build; for testing an Android app use the greenroom server. "
    static func instructions(debug: Bool, script: URL? = CommandLink.lastingScript) -> String {
        (debug ? debugNotice : "") + releaseInstructions + (script.map { " In scripts, the same tools are the command \"\($0.path)\" (its help says how): run it from your worktree. They work there too if this connection is lost." } ?? "")
    }
    static let releaseInstructions = "Drives Android apps in Greenroom on this Mac; the person there sees the same simulators. "
        + "launch an APK, then tap/type/key/swipe: each action answers with the nodes that changed (+ added, - removed, "
        + "~ changed; refs like e3 stay the same while a node is on screen), or on another screen its main nodes "
        + "(changes none, summary or full answers less or more), so call screen or screenshot only when you "
        + "need all of it. check verifies texts in one call; sequence runs steps that must follow each other at once; highlight points a node out "
        + "to the person, or lays out steps for them to repeat what you verified. In a worktree: spec says what you set out to do, check with "
        + "criterion ticks it for the person, review asks them to look and waits for approved or their comments; a block "
        + "that begins \"--- from the person\" at the end of an answer is theirs. APKs and their data stay on this Mac. "
        + "Sign-ins are the owner's: never ask for or type passwords. To sign in, run_script a script the owner allowed "
        + "(scripts lists them; propose_script offers them a new one): it types their stored credentials, which you never see. "
        + "Working in another worktree than you were started in: pass its path as worktree to each tool that has it. "
        + "sim is a simulator's id (s1) when several run. The tool list is short: help answers a tool in full."

    // MARK: Schemas

    static let str: [String: Any] = ["type": "string"]
    static let int: [String: Any] = ["type": "integer"]
    static let bool: [String: Any] = ["type": "boolean"]
    static let exact: [String: Any] = ["type": "boolean", "description": "a text is a node's whole text, case kept (without it: any part of it, in any case)"]
    static let worktree: [String: Any] = ["type": "string", "description": "act for this other worktree of the repository (its path), not the one you were started in"]
    static let strings: [String: Any] = ["type": "array", "items": ["type": "string"]]

    static func schema(_ props: [String: Any] = [:], required: [String] = [], sim: Bool = true) -> [String: Any] {
        var p = props
        if sim { p["sim"] = ["type": "string", "description": "simulator id (s1), if several run"] }
        return ["type": "object", "properties": p, "required": required, "additionalProperties": false]
    }

    /// The schema of a tool that answers with what changed on screen.
    static func acting(_ props: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        schema(props.merging(["changes": ["type": "string", "enum": ["none", "summary", "full"],
            "description": "how much of what changed to answer: only counts, about 10 lines, or every change (default: up to 30 changes, or 20 lines of a new screen)"]]) { a, _ in a },
               required: required)
    }

    static let devices = ["phone", "foldable", "tablet", "desktop", "tv", "watch"]
    static let settings: [String: String] = [
        "appearance": "^(dark|light|toggle)$", "locale": "^[A-Za-z]{2,3}([-_][A-Za-z0-9]{2,8})*$", "fontscale": "^[0-9.]{1,4}$",
        "rotate": "^(left|right|portrait|landscape)$", "network": "^(online|offline|3g|lossy)$",
        "device": "^(phone|foldable|tablet|desktop|tv|watch|[0-9]{3,4}x[0-9]{3,4}(@[0-9.]+)?)$",
        "timezone": "^[A-Za-z_]+(/[A-Za-z_+-]+)*$", "animscale": "^[0-9.]{1,4}$",
        "permission": "^(allow|deny|reset|(grant|revoke) [A-Za-z0-9_.]+)$",
        "location": "^(none|run|bike|drive|-?[0-9]{1,2}(\\.[0-9]+)? -?[0-9]{1,3}(\\.[0-9]+)?)$", "home": "^$", "resume": "^$", "lock": "^$",
        "unlock": "^$", "recreate": "^$", "restart": "^$", "process-death": "^$",
        "skin": "^([a-z0-9-]{1,64}|off)$",
        // The Device pane's controls (DevicePane.swift), each one engine command (`engineCommand`).
        "statusbar": "^(on|off)$", "navbar": "^(gesture|buttons|off)$", "keyboard": "^(on|off)$", "layoutbounds": "^(on|off)$",
        "clock": "^(real|[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2})?(Z|[+-][0-9]{2}:?[0-9]{2})?)$",
        "thermal": "^(none|light|moderate|severe|critical)$", "bluetooth": "^(on|off)$", "fold": "^(closed|half|open)$",
        "tilt": "^-?[0-9]{1,3} -?[0-9]{1,3}$", "shake": "^$", "light": "^[0-9]{1,6}$", "proximity": "^(far|near)$",
        "camera": "^(pattern|off)$", "biometrics": "^(match|nomatch)$", "lowmemory": "^$", "push": "^[^=\\r\\n]{1,200}$",
        "notification": "^$", "audio": "^(mute|unmute)$",
    ]

    /// The engine's command for a setting the agent names otherwise (`set statusbar off` is `bars status off`).
    static func engineCommand(_ setting: String, _ value: String) -> String {
        switch setting {
        case "statusbar": return "bars status \(value)"
        case "navbar": return "bars nav \(value)"
        case "keyboard": return "keyboard soft \(value)"
        case "layoutbounds": return "debug layout \(value)"
        case "tilt": return "sensor tilt \(value)"
        case "shake": return "sensor shake"
        case "light": return "sensor light \(value)"
        case "proximity": return "sensor proximity \(value)"
        case "lowmemory": return "memory low"
        case "push": return "push title=Greenroom body=\(value)"
        case "notification": return "notifications last"
        case "audio": return value == "unmute" ? "audio on" : "audio mute"
        default: return value.isEmpty ? setting : "\(setting) \(value)"
        }
    }

    /// A location value is a route name, or a latitude and longitude on the globe.
    static func validLocation(_ value: String) -> Bool {
        let parts = value.split(separator: " ").compactMap { Double($0) }
        guard parts.count == 2 else { return ["none", "run", "bike", "drive"].contains(value) }
        return abs(parts[0]) <= 90 && abs(parts[1]) <= 180
    }

    /// The tools that act on a simulator and so are recorded (launch is noted when it has made one).
    static let driving: Set<String> = ["tap", "type", "key", "swipe", "back", "open_url", "broadcast", "notifications", "set", "screen", "check", "wait_for", "screenshot", "qr", "logs", "run_script",
                                       "network", "network_rule", "perf", "accessibility", "background", "clipboard", "inspect", "tree", "recompositions", "sequence", "highlight"]

    /// Whether this call acts on a simulator (`screenshot` with `screen` reads a stored picture).
    static func drives(_ name: String, _ args: [String: Any]) -> Bool {
        (driving.contains(name) && !(name == "screenshot" && args["screen"] != nil)) || actsOnSimulator(name, args)
    }

    /// The actions of devtools, recorder and apps that change a simulator (adb on relaunches it, a recording starts in
    /// it, an app comes to its front): they take turns on it with the other agents' calls, wait while the person has
    /// it taken over, and are recorded. Their status and lists only read. Before, they ran in the caller's own lane and
    /// could relaunch a simulator in the middle of another agent's sequence.
    static func actsOnSimulator(_ name: String, _ args: [String: Any]) -> Bool {
        let action = args["action"] as? String
        switch name {
        case "devtools": return !["status", "har_list"].contains(action ?? "status")
        case "recorder": return ["on", "off", "save"].contains(action ?? "status")
        case "apps": return ["open", "home"].contains(action ?? "list")
        default: return false
        }
    }

    /// Whether a `check` records the agent's own judgement and reads no texts.
    static func word(_ args: [String: Any]) -> Bool {
        args["passed"] is Bool && ((args["visible"] as? [String]) ?? []).isEmpty && ((args["absent"] as? [String]) ?? []).isEmpty
            && ((args["properties"] as? [Any]) ?? []).isEmpty
    }

    /// The same, with no simulator named: it needs none.
    static func wordAlone(_ name: String, _ args: [String: Any]) -> Bool { name == "check" && args["sim"] == nil && word(args) }

    /// Tools that wait for builds and walks: they run on their own queue so the others still answer meanwhile.
    static let slow: Set<String> = ["build", "changes", "replay", "tests", "snapshots", "review"]

    /// Whether a call waits long: a slow tool, or `highlight` waiting for the person to go on a step, which must not
    /// hold up the taps of the simulator's lane meanwhile (#191).
    static func waits(_ name: String, _ args: [String: Any]) -> Bool {
        slow.contains(name) || (name == "jobs" && args["action"] as? String == "wait") || (name == "highlight" && args["wait"] as? Bool == true && highlightReads(args))
    }

    static let readOnly: Set<String> = ["help", "simulators", "screen", "screenshot", "logs", "check", "wait_for", "compare", "session", "scripts", "history",
                                        "network", "perf", "accessibility", "inspect", "tree", "sessions", "agent_activity", "feedback"]

    static let tools: [(name: String, description: String, schema: [String: Any])] = core + reviewTools + debugTools + appTools + sharedTools

    static let core: [(name: String, description: String, schema: [String: Any])] = [
        ("launch", "Start an APK in Greenroom. Without apk, starts (or selects) this worktree's own simulator from its newest build, "
            + "with its own app data. Answers with the screen's nodes.", schema([
            "apk": ["type": "string", "description": "path of the .apk, or \"sample\" for the sample app that comes with Greenroom (omit in a worktree of an Android app's repository: the first call from one adds it to Greenroom)"],
            "device": ["type": "string", "enum": devices],
            "appearance": ["type": "string", "enum": ["light", "dark"]],
            "locale": str, "font_scale": ["type": "number"],
            "fresh": ["type": "boolean", "description": "start with empty app data. In a worktree it runs beside the session's simulator on a separate data slot: the session's own data is never emptied"],
            "data": ["type": "string", "description": "start on the app data saved as this checkpoint (checkpoint list), for any build of the same package and signer. It runs on a throwaway copy, in a worktree beside the session's simulator: the checkpoint and the app's other data are not changed. Not with fresh"],
            "skin": ["type": "string", "description": "a stored device skin for this launch (launch_settings lists them); in a worktree the repository's own skin is used without it"],
            "profile": ["type": "string", "description": "a saved launch profile's name (launch_settings saves and lists them): its options come after the repository's own and before this call's"],
            "options": ["type": "string", "description": "further apksim launch options for this launch, as one shell-style line (--network-profile 3g --timezone Europe/Berlin, --broadcast 'ACTION;es:KEY=VALUE;ez:KEY=true' to send the app a broadcast before its first screen); repeatable ones may be given more than once; added after the repository's own and the profile's. --headless, --window, --control, --data-slots and --peer are Greenroom's and left out"],
            "with": ["type": "array", "items": str, "description": "other apps for the same device, as .apk paths (or \"sample\"): the launched app shares its device with them, as apps installed together do. Each starts when it is first opened, by an intent of another app's for one of its exported activities or with apps, in a simulator of its own; the device shows one app at a time (apps lists them and says which)"],
            "worktree": worktree,
        ], sim: false)),
        ("launch_settings", "This worktree's repository's simulator skin and custom apksim launch options, which every simulator Greenroom starts "
            + "for it uses (main, sessions, pull requests, agents), and its walks and comparisons (a walk with other options is another map history). "
            + "Without arguments answers them and the stored skins. With skin and/or options it changes them for the repository: a running "
            + "simulator takes a new skin now, new options when it next launches. Also saves and removes reusable device skins on this Mac "
            + "(save_skin with frame PNG + geometry, or skin_from with a local skin folder or zip, or remove_skin). Also the launch profiles, named options for launches of "
            + "any APK (launch's profile), from any folder: listed without arguments; profile with options saves one, with remove removes it, alone answers it. "
            + "default_profile names the one every simulator Greenroom starts for this repository has (the session's own included), after its options; no walk has it.",
         schema(["skin": ["type": "string", "description": "a stored skin's name, or \"\" (or off) for none"],
                 "save_skin": ["type": "string", "description": "create and save a reusable device skin under this name (a-z, 0-9, -), using frame (a local PNG) and optional screen/corner_radius/device/kind/title/cutout/mask/frame_land"],
                 "skin_from": ["type": "string", "description": "import and save a device skin from a local folder (with skin.json and images) or local .zip file"],
                 "remove_skin": ["type": "string", "description": "remove a stored device skin by name"],
                 "frame": ["type": "string", "description": "local path to the skin's frame PNG (with save_skin)"],
                 "screen": ["type": "string", "description": "screen rect \"X,Y,W,H\" in frame pixels, or \"auto\" (with save_skin)"],
                 "corner_radius": ["type": "integer", "description": "screen corner radius in pixels (with save_skin)"],
                 "device": ["type": "string", "description": "device name or WxH@D for the skin (with save_skin)"],
                 "kind": ["type": "string", "description": "device kind: phone, tablet, watch, foldable, desktop, tv (with save_skin)"],
                 "title": ["type": "string", "description": "human-readable display title for the skin (with save_skin)"],
                 "cutout": ["type": "string", "description": "camera cutout spec such as hole:X,Y,R (with save_skin)"],
                 "mask": ["type": "string", "description": "local path to an optional mask PNG (with save_skin)"],
                 "frame_land": ["type": "string", "description": "local path to an optional landscape frame PNG (with save_skin)"],
                 "options": ["type": "string", "description": "the whole options line, replacing the old one (\"\" for none): --appearance dark --locale de-DE ..."],
                 "profile": ["type": "string", "description": "a launch profile's name (a-z, 0-9, -): options are then the profile's, and the repository's settings stay as they are"],
                 "default_profile": ["type": "string", "description": "the repository's default launch profile (a saved one's name), or \"\" for none"],
                 "remove": ["type": "boolean", "description": "remove the profile"], "worktree": worktree], sim: false)),
        ("simulators", "List running simulators and recently opened APKs: each simulator's id, APK, session, what it is shown as "
            + "to the person (the branch or pull request it runs, the name it was given), its status and its worktree.", schema(sim: false)),
        ("label", "Name a simulator and say where it stands, for the person at the Mac: both are shown under it, so they can tell "
            + "several simulators apart and see which one waits for them. name is a short name of your own (\"Checkout flow\"), shown "
            + "before the branch or pull request it runs. status is one line on where you left it (\"ready for review on the Pages "
            + "screen\"): set it when you stop for the person to look. A status goes by itself when you next act on the simulator "
            + "(tap, type, set...) or its app restarts; a name stays. \"\" clears either; with neither it answers both.",
         schema(["name": ["type": "string", "description": "at most \(Simulator.nameLimit) characters, \"\" for none"],
                 "status": ["type": "string", "description": "one line of at most \(Simulator.statusLimit) characters, \"\" for none"], "worktree": worktree])),
        ("close", "Stop a simulator.", schema()),
        ("checkpoint", "Save a simulator's app data under a name, to start later launches from it (launch with data): sign in once, save, and "
            + "launch that state again, also with another build of the app. action save (name, sim; it stops the app, copies its data and starts it "
            + "again: the screen is then the app's first one and the simulator has a new id; it answers which Settings keys it kept), list (default), delete (name). Kept on this Mac until deleted.",
         schema(["action": ["type": "string", "enum": ["save", "list", "delete"]],
                 "name": ["type": "string", "description": "lower-case letters, digits, - and _ (signed-in)"],
                 "overwrite": ["type": "boolean", "description": "save: replace the app's checkpoint of this name"],
                 "package": ["type": "string", "description": "list, delete: only this app's"]])),
        ("tap", "Tap a node by ref (e3), by its text, or at x,y; ms holds it down that long first, a long press (\(holdRange.lowerBound)-\(holdRange.upperBound)). Answers with what changed.",
         acting(["ref": str, "text": str, "x": int, "y": int, "ms": ["type": "integer", "description": "hold the touch down this long before lifting it: a long press (\(holdRange.lowerBound)-\(holdRange.upperBound) ms; Android's long press takes 400-500)"]])),
        ("type", "Type text; ref or tap_text taps a field first; enter presses Enter after.", acting(
            ["text": str, "ref": str, "tap_text": str, "enter": bool], required: ["text"])),
        ("key", "Press a key: ENTER, DEL, TAB, DPAD_DOWN, ...", acting(["key": str, "count": int, "modifiers": strings], required: ["key"])),
        ("swipe", "Swipe by direction (up shows later content), from the centre or from a ref; or x1,y1 to x2,y2.", acting([
            "direction": ["type": "string", "enum": ["up", "down", "left", "right"]], "ref": str,
            "x1": int, "y1": int, "x2": int, "y2": int, "ms": int])),
        ("back", "Press Back.", acting()),
        ("open_url", "Open a deep link in the app.", acting(["url": str], required: ["url"])),
        broadcastTool,
        notificationsTool,
        ("set", "Change the device or app state: appearance dark|light, locale fr-FR, fontscale 1.3, rotate left|right|portrait|"
            + "landscape, network online|offline|3g|lossy, device phone|tablet|..., timezone, animscale, permission allow|deny|"
            + "grant NAME|revoke NAME|reset, "
            + "location \"LAT LON\" (37.7749 -122.4194) or a moving route run|bike|drive, none clears it; skin NAME|off (a stored device skin, "
            + "this simulator only: launch_settings changes the repository's); statusbar on|off, navbar gesture|buttons|off (three-button navigation), keyboard on|off (soft keyboard), "
            + "layoutbounds on|off, clock ISO-8601 time|real, thermal none|light|moderate|severe|critical, bluetooth on|off, fold closed|half|open, "
            + "tilt \"PITCH ROLL\", light LUX, proximity far|near, camera pattern|off, biometrics match|nomatch, audio mute|unmute (what the person hears of the app), push BODY (a notification); "
            + "and (no value) home, resume, lock, unlock, recreate, restart, process-death, shake, lowmemory, notification (opens the last one).",
         acting(["setting": ["type": "string", "enum": settings.keys.sorted()], "value": str], required: ["setting"])),
        ("screen", "The whole screen as compact lines: ref \"label\" click|field. text keeps lines containing it.",
         schema(["text": str, "bounds": bool])),
        ("check", "Verify the screen in one call: every text in visible must be on screen, none in absent. Answers PASS or FAIL with what is wrong. "
            + "A text is found within a node's, in any case; exact: it is the node's whole text, case kept. "
            + "A visible text counts also when it goes before the screen settles (a snackbar). "
            + "criterion says which of the spec's criteria this check is about: a pass ticks it for the person, a fail marks it failed, "
            + "with the moment in the recording. With worktree and the sim of an APK launched beside the session it ticks too, and says which APK it was seen on. "
            + "properties checks what a node is beyond its text, read by Greenroom: a composable's parameter or a modifier's value (as inspect shows them), "
            + "a semantics property, the content description or resource (ic_check) of an icon inside it, its fill colour, or how much of it differs from the base "
            + "build's same screen; a criterion they pass is ticked as seen, not as your word. For a criterion neither can show (a layout you looked at in a screenshot) "
            + "give criterion with passed and note instead of visible, absent and properties: it is shown as your word, and needs no simulator (sim says which one you looked at).",
         schema(["visible": strings, "absent": strings, "exact": exact, "properties": PropertyAssertion.schema,
                 "criterion": ["type": "string", "description": "the criterion's number in the spec (1 is the first; several as \"2,3\") or its text"],
                 "phase": ["type": "string", "enum": ["repro", "verify"], "description": "repro records that a bug criterion failed before the fix (Red -> Green proof); verify (default) records the post-fix check"],
                 "passed": ["type": "boolean", "description": "with criterion and no visible, absent or properties: your own judgement (beside them it is not taken)"],
                 "note": ["type": "string", "description": "with passed: what you saw, in a few words"],
                 "timeout_ms": ["type": "integer", "description": "wait up to this long (100-120000 ms) for the texts to be as asked before checking: wait_for and check in one call"],
                 "worktree": worktree])),
        ("wait_for", "Wait until a text is on screen (or, with gone, no longer is). Answers with what changed.",
         acting(["text": str, "gone": bool, "exact": exact, "timeout_ms": int], required: ["text"])),
        ("screenshot", "A picture of the screen, for what the nodes do not show. annotate draws each tappable node's ref on it. "
            + "ref or text (with padding), or x,y,w,h, answers only that part, at device size: far fewer tokens for one control. "
            + "out writes the picture to that file (relative to the worktree) and answers its path instead of the picture. "
            + "With screen (an id from changes) it answers that screen's stored capture instead: side head (default), base, or diff. "
            + "With screen and commit it answers the stored capture of that screen at that commit (see history).",
         schema(["max_size": ["type": "integer", "description": "longest side in pixels (default 1000, or full size with a crop or out; 0 for full size)"], "annotate": bool,
                 "ref": ["type": "string", "description": "only this node (e3), with padding round it"],
                 "text": ["type": "string", "description": "only the node with this text, with padding round it"],
                 "x": ["type": "integer", "description": "with y, w and h: only this area, in device pixels"], "y": int, "w": int, "h": int,
                 "padding": ["type": "integer", "description": "device pixels round a ref's or text's node (default 16)"],
                 "out": ["type": "string", "description": "a .png path inside the worktree (or the folder the agent runs in), relative to it, to write the picture to; the answer then has its path, not the picture"],
                 "screen": ["type": "string", "description": "a screen id from the last changes answer (worktree sessions only), or with commit a screen's title or id"],
                 "side": ["type": "string", "enum": ["head", "base", "diff"]],
                 "commit": ["type": "string", "description": "with screen: the stored capture of that screen at this commit (from history)"], "worktree": worktree])),
        qrTool,
        ("compare", "How two simulators' screens differ (two builds, or two devices): - only on the base, + only on the other, > moved; "
            + "and, for screens of one size, the share of pixels that differ. map adds a picture of where.",
         schema(["base": ["type": "string", "description": "simulator id compared against (default: the first running)"],
                 "other": ["type": "string", "description": "simulator id compared (default: the second running)"], "map": bool], sim: false)),
        ("help", "The whole description of a tool and of each of its arguments: the tool list gives them in short. "
            + "Ask before using a tool's finer options (check's properties and criterion, highlight's steps, network's paths, launch_settings).",
         schema(["tool": ["type": "string", "description": "the tool's name"]], required: ["tool"], sim: false)),
        ("session", "This worktree's session in Greenroom: branch and commit, whether it has uncommitted changes, its build (age, "
            + "source, current or stale), the default recipe, the base changes are compared with, whether its simulator runs. "
            + "Only for an agent started in a worktree of a repository added to Greenroom (worktree names another of its worktrees).", schema(["worktree": worktree], sim: false)),
        ("build", "Build this worktree with a recipe and wait: answers the new build's key and age, or the log's last error lines. "
            + "The session's simulator then reloads on it with its data kept. The remote recipe needs the person's yes in Greenroom "
            + "(an agent cannot give it); ci never starts a workflow from here.",
         schema(["recipe": ["type": "string", "description": "local, pr-script, ci, remote or a custom recipe's name (default: the workspace's)"],
                 "launch": ["type": "boolean", "description": "once built, launch the session's simulator on it (or reload it) and answer its first screen, as launch does"],
                 "timeout_s": ["type": "integer", "description": "how long this call waits, 10-200 s (default 200; up to 600 when your client shows progress); the build goes on, and the answer gives its job id for jobs with action wait"], "worktree": worktree], sim: false)),
        ("link_apk", "Link a local .apk file on disk to this worktree's session and/or a pull request number (e.g. an APK fetched by a local Artifactory script). "
            + "Files it in Greenroom's store, updates the session/PR row, and reloads any running simulator (or launches it when open is true).",
         schema(["apk": ["type": "string", "description": "path to the local .apk file"],
                 "pr_number": ["type": "integer", "description": "pull request number this APK is for (optional; defaults to this session's PR)"],
                 "open": ["type": "boolean", "description": "launch the simulator if not already running (default false)"], "worktree": worktree], required: ["apk"], sim: false)),
        ("changes", "How this session's newest build differs from a base, as screens: + new, ~ changed (why: pixels, routes, texts), - gone, "
            + "> a control that now leads elsewhere, then counts, crashes (new, fixed or still there) and what the walk did not finish. "
            + "When both builds have a stored map the answer comes from history and its first line says so: no walk is started. Otherwise it walks both builds. "
            + "Screen ids in [brackets] go to screenshot's screen. An unbuilt base is answered as text saying what would build it; nothing is started.",
         schema(["base": ["type": "string", "description": "default: the workspace's base branch. Or session:BRANCH, pr:NUMBER, a branch/tag/commit, the path of an .apk, or snapshot:COMMIT (the stored map of that commit; no build needed)"],
                 "timeout_s": ["type": "integer", "description": "how long this call waits, 10-200 s (default 200; up to 600 when your client shows progress); the walk goes on, and calling changes again joins it"],
                 "criterion": ["type": "string", "description": "tick this spec criterion from the screen diff (passes when 0 crashes; with expect_unchanged, also 0 differing screens)"],
                 "expect_unchanged": ["type": "boolean", "description": "with criterion: require zero differing screens against base"],
                 "worktree": worktree], sim: false)),
        ("history", "The screen maps stored for this session's repository and profile, newest first: commit, date, screens, and what changed "
            + "against the one before. With screen (a title or id) that screen's lineage over time: each commit that changed it and why. "
            + "Reads only; nothing is walked. screenshot's screen and commit show a stored picture.",
         schema(["screen": ["type": "string", "description": "a screen's title or id: its lineage over time"], "worktree": worktree], sim: false)),
        ("scripts", "The owner's scripts (sign in, seed data, reach a screen) and whether you may run each, and the names of their "
            + "variables. Values are never shown.", schema(sim: false)),
        ("run_script", "Run a script the owner allowed on a simulator and wait for it: answers its exit status, its last output lines "
            + "(secret values as ••••) and what changed on screen. Use it to sign in instead of typing credentials.",
         acting(["name": ["type": "string", "description": "the script's file name, from scripts"],
                 "timeout_s": ["type": "integer", "description": "10-300 s (default 120); the script is stopped after it"]], required: ["name"])),
        proposeTool,
        sequenceTool,
        highlightTool,
        ("logs", "The app's log lines since the last call (android.util.Log's `W/Tag: message` and the engine's own), "
            + "each cut at \(LogFilter.cut) characters. Narrow them with tag, level, filter or match; with group, only what match found is answered.",
         schema(["filter": ["type": "string", "description": "keep lines containing this, in any case"],
                 "match": ["type": "string", "description": "keep lines this regular expression (ICU, as NSRegularExpression) finds in; (?i) for any case"],
                 "group": ["type": "integer", "description": "answer only what match found, not the line: 0 the whole match, 1 and on a capture group; each match on a line of its own"],
                 "tag": ["type": "string", "description": "keep the lines of this android.util.Log tag (exactly)"],
                 "level": ["type": "string", "description": "keep lines of this level and above: V, D, I, W, E, F, A or its word (verbose ... assert); W keeps warnings and errors"],
                 "last": ["type": "boolean", "description": "answer only the last line kept (with its stack trace), or the last match"],
                 "full": ["type": "boolean", "description": "answer whole lines, not cut"],
                 "lines": ["type": "integer", "description": "at most this many, the latest (default 60, at most 500)"]])),
    ]

    /// The tool list an agent is given at the start of every session. It was 71 KB (about 18,000 tokens, paid by
    /// every session before its first call): each description is now its first sentences, each argument's a line,
    /// and `help` answers the whole of a tool.
    static func list() -> [[String: Any]] {
        tools.map { t in
            var entry: [String: Any] = ["name": t.name, "description": brief(t.description, most: 320) + (brief(t.description, most: 320) == t.description ? "" : " (help has more)"),
                                        "inputSchema": briefSchema(t.schema),
                                        "annotations": ["readOnlyHint": readOnly.contains(t.name), "openWorldHint": false]]
            if let out = outputSchemas[t.name] { entry["outputSchema"] = out }
            return entry
        }
    }

    /// The first sentences of a text, up to about `most` characters: whole sentences, at least one.
    static func brief(_ text: String, most: Int) -> String {
        guard text.count > most else { return text }
        var out = ""
        var rest = Substring(text)
        while let end = rest.range(of: ". ") {
            let sentence = rest[..<end.lowerBound] + "."
            if !out.isEmpty, out.count + sentence.count + 1 > most { break }
            out += (out.isEmpty ? "" : " ") + sentence
            rest = rest[end.upperBound...]
        }
        if out.isEmpty || out.count > most * 2 { out = String(text.prefix(most)).trimmingCharacters(in: .whitespaces) + "…" }
        return out
    }

    /// A schema with each description in it cut to its first part, and an object inside an argument (a property of
    /// check's properties, a step of highlight's steps) named by its fields only: `help` has the whole schema.
    static func briefSchema(_ value: Any, depth: Int = 0) -> Any {
        if let d = value as? [String: Any] {
            if depth > 1, let props = d["properties"] as? [String: Any] {
                var out: [String: Any] = ["type": "object"]
                if let r = d["required"] { out["required"] = r }
                out["description"] = "fields: " + props.keys.sorted().joined(separator: ", ") + " (help has each)"
                return out
            }
            var out: [String: Any] = [:]
            for (k, v) in d {
                out[k] = k == "description" ? (v as? String).map { brief($0, most: 160) } ?? v
                       : briefSchema(v, depth: k == "properties" || k == "items" ? depth + 1 : depth)
            }
            // The two arguments most tools have, said once in the instructions: a line each on sixty tools was 8 KB.
            if depth == 0, var props = out["properties"] as? [String: Any] {
                if props["sim"] != nil { props["sim"] = ["type": "string"] }
                if props["worktree"] != nil { props["worktree"] = ["type": "string"] }
                out["properties"] = props
            }
            return out
        }
        if let a = value as? [Any] { return a.map { briefSchema($0, depth: depth) } }
        return value
    }

    /// `help`: a tool's whole description, then each argument's.
    static func help(_ t: (name: String, description: String, schema: [String: Any])) -> String {
        var lines = [t.name, t.description]
        let props = t.schema["properties"] as? [String: Any] ?? [:]
        let required = Set(t.schema["required"] as? [String] ?? [])
        for (k, v) in props.sorted(by: { $0.key < $1.key }) {
            let p = v as? [String: Any] ?? [:]
            var kind = p["type"] as? String ?? "object"
            if let e = p["enum"] as? [String] { kind = e.joined(separator: " | ") }
            lines.append("- \(k) (\(kind)\(required.contains(k) ? ", required" : ""))" + ((p["description"] as? String).map { ": " + $0 } ?? ""))
            // An argument made of objects: their fields, in the schema's own words.
            let inner = (p["items"] as? [String: Any])?["properties"] ?? p["properties"]
            if let inner = inner as? [String: Any] {
                for (f, fv) in inner.sorted(by: { $0.key < $1.key }) {
                    let fp = fv as? [String: Any] ?? [:]
                    lines.append("    - \(f) (\(fp["type"] as? String ?? "object"))" + ((fp["description"] as? String).map { ": " + $0 } ?? ""))
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Calling

    /// Runs a tool. Never on the main thread. Answers with MCP content blocks.
    func call(_ name: String, _ args: [String: Any], connection: Connection = Connection()) throws -> [[String: Any]] {
        Reports.shared.count(.agentTool)
        guard AgentTools.tools.contains(where: { $0.name == name }) else { throw Failure(message: "unknown tool \(name)") }
        if connection.asked, connection.session == nil {
            let why = connection.why ?? Self.noSession
            report(name, why, failed: true, connection)
            throw Failure(message: why)
        }
        var connection = connection, args = args
        if AgentTools.drives(name, args) || name == "label" {
            if connection.asked, let mine = connection.session {
                // The named worktree's own simulator, not whichever one runs. (The agent's word on a criterion needs none.)
                if let s = args["sim"] == nil ? simulator(ofSession: mine) : nil {
                    args["sim"] = id(s)
                } else if args["sim"] == nil, !AgentTools.wordAlone(name, args) {
                    let why = "\(mine.branch ?? mine.shortHead) has no simulator running: launch with worktree starts it (link_apk makes an APK its build), and sim names one that runs beside it"
                    report(name, why, failed: true, connection)
                    throw Failure(message: why)
                }
            } else if AgentTools.wordAlone(name, args) {
                do { try place(word: &args, &connection) } catch let f as Failure {
                    report(name, f.message, failed: true, connection)
                    throw f
                }
            } else if !connection.worktrees.isEmpty, let s = try? pick(args), let owner = sessionOf(s), connection.worktrees.contains(owner.worktree.path) {
                connection.session = owner   // the simulator of a worktree this agent named before: that session's call
            }
        }
        try refuseIfHeld(name, args, connection)
        // An agent that acts on a simulator has left where its status said it stood ("ready for review on the Pages
        // screen"): the status goes, so one the person reads is never about a screen the agent has since left.
        if AgentTools.drives(name, args), !AgentTools.readsOnly(name, args), let s = try? pick(args) { setStatus(nil, of: s) }
        // build and changes wait for minutes and run beside the other tools (AgentServer): they touch no simulator and no recording.
        let slow = AgentTools.waits(name, args)
        // A paused agent is not recorded, reading included: recording follows what the agent does, and it is not allowed to act.
        // A sequence records each of its steps itself (AgentSequence).
        let recorded = !slow && name != "sequence" && !(paused || AgentCheckHooks.pausedByCheck)
        currentSim = nil
        defer { currentSim = nil }
        // An agent driving a session's simulator is recorded (AgentRecording): the first action starts it.
        // (Not by the agent's word when no simulator of its session runs: `sim` would answer another's.)
        if recorded, AgentTools.drives(name, args), !AgentTools.wordAlone(name, args), let s = try? pick(args) {
            currentSim = s
            beginRecording(s)
        }
        do {
            var content = try perform(name, args, connection)
            let first = (content.first?["text"] as? String)?.split(separator: "\n").first.map(String.init) ?? "picture"
            if name == "check", let more = noteCheck(first, args, connection) { content = text((content.first?["text"] as? String ?? first) + "\n" + more) }
            // What the person said since the agent last heard from them rides on the answer (review and feedback hand it over themselves).
            if !AgentTools.talk.contains(name), let said = handOver(connection) { content += said }
            if let said = about(name, args).flatMap({ restartNote($0) }) { content += text(said) }
            if name != "launch", name != "apps", let said = about(name, args).flatMap({ deviceNews($0, acted: !AgentTools.readsOnly(name, args)) }) { content += text(said) }
            if recorded, name == "launch", let s = currentSim { beginRecording(s) }
            if recorded { noteRecording(name, args, failed: false) }
            report(name, first, failed: false, connection)
            return content
        } catch let f as Failure {
            if recorded { noteRecording(name, args, failed: true) }
            // (A sequence's failure is its whole answer; its steps are in the list by themselves.)
            report(name, name == "sequence" ? f.message.split(separator: "\n").first.map(String.init) ?? "" : f.message, failed: true, connection)
            // (A reference that went with the app's old process is refused: this says why.)
            if let said = about(name, args).flatMap({ restartNote($0) }) { throw Failure(message: f.message + "\n" + said) }
            throw f
        }
    }

    /// The simulator a call was about, when it was about one.
    private func about(_ name: String, _ args: [String: Any]) -> Simulator? {
        currentSim ?? (AgentTools.drives(name, args) && !AgentTools.wordAlone(name, args) ? try? pick(args) : nil)
    }

    /// Whose the agent's word is when the call names neither a worktree nor a simulator, and what it was seen on: the
    /// calling session's own running simulator, else the only one that runs when that is no session's, else none (it
    /// was refused for want of `sim` when several ran: issue 171). Another session's simulator says nothing about it,
    /// except that of a worktree this agent named before, whose call this is as any other on it is.
    private func place(word args: inout [String: Any], _ connection: inout Connection) throws {
        let only = try? pick(args), owner = only.flatMap { sessionOf($0) }
        if let owner, connection.worktrees.contains(owner.worktree.path) { connection.session = owner }
        guard let mine = connection.session else {
            if args["criterion"] == nil { return }   // `check` says what is missing
            throw Failure(message: "nothing was ticked: \(Self.noSession(connection)). Name the session's folder with worktree, or its simulator with sim")
        }
        if let s = simulator(ofSession: mine) ?? (owner == nil ? only : nil) { args["sim"] = id(s) }
    }

    /// Refuses an action while the person has paused agents, or has taken the device of the session it acts on.
    func refuseIfHeld(_ name: String, _ args: [String: Any], _ connection: Connection) throws {
        guard !AgentTools.readsOnly(name, args), !AgentTools.talk.contains(name) else { return }
        if paused || AgentCheckHooks.pausedByCheck {
            throw Failure(message: "The person at the Mac has paused the agent in Greenroom. Ask them to resume it.")
        }
        // The person took one session's device over (Take Over, in its loop strip): that session's agent waits, the others go on.
        if let path = target(name, args, connection), takenSince(path) != nil {
            takenLock.lock(); refused.insert(path); takenLock.unlock()
            throw Failure(message: "The person at the Mac took over this session's device in Greenroom, so your actions on it wait. Reading still works "
                + "(screen, check, screenshot, logs). They hand it back there: the answer of your next call after that says so, and session says who has the device.")
        }
    }

    /// The tool itself: what `call` does around it (refusing, recording, the person's words) is not here.
    func perform(_ name: String, _ args: [String: Any], _ connection: Connection) throws -> [[String: Any]] {
        switch name {
        case "help":
            guard let n = args["tool"] as? String, let t = AgentTools.tools.first(where: { $0.name == n }) else {
                throw Failure(message: "tool is one of: " + AgentTools.tools.map(\.name).joined(separator: ", "))
            }
            return text(AgentTools.help(t))
        case "session": return text(try sessionTool(connection))
        case "build":
            let built = try buildTool(args, connection)
            // build, then launch, then screen were three calls (and three turns of the agent) for the usual start.
            guard args["launch"] as? Bool == true else { return text(built) }
            var launchArgs: [String: Any] = [:]
            if let w = args["worktree"] { launchArgs["worktree"] = w }
            return text(built + "\n" + (try launch(launchArgs, connection)))
        case "link_apk": return text(try linkAPKTool(args, connection))
        case "changes":
            let (out, set) = try changesAnswer(args, connection)
            AgentTools.give(AgentTools.structured(set))
            guard args["criterion"] != nil else { return text(out) }
            // From the comparison, not its words: every answer has a "crashes:" line ("crashes: none" too), which read
            // as a crash failed every criterion. An answer with no comparison (a base offered) proves nothing.
            let expectUnchanged = (args["expect_unchanged"] as? Bool) ?? false
            let hasCrash = set?.headCrashed ?? false
            let hasDiff = set.map { $0.summary.new + $0.summary.changed + $0.summary.gone > 0 } ?? false
            let passed = set != nil && !hasCrash && (!expectUnchanged || !hasDiff)
            let why: String? = set == nil ? "no comparison was made" : hasCrash ? "the head build crashed in the walk"
                : (expectUnchanged && hasDiff ? "unexpected screen differences found" : nil)
            if let extra = noteToolProof(proof: "changes", passed: passed, summary: "\(passed ? "PASS" : "FAIL") | changes", why: why, args: args, connection: connection) {
                return text(out + "\n" + extra)
            }
            return text(out)
        case "history": return text(try historyTool(args, connection))
        case "launch": return text(try launch(args, connection))
        case "launch_settings": return text(try launchSettingsTool(args, connection))
        case "simulators": return text(simulators())
        case "label": return text(try label(args))
        case "close": return text(try close(args))
        case "checkpoint": return text(try checkpoint(args))
        case "tap": return text(try tap(args))
        case "type": return text(try type(args))
        case "key": return text(try key(args))
        case "swipe": return text(try swipe(args))
        case "back": return text(try act(try sim(args), "back", head: "back", size: try listing(args)))
        case "open_url": return text(try openURL(args))
        case "broadcast": return text(try sendBroadcast(args))
        case "notifications": return text(try notificationsCall(args))
        case "set": return text(try set(args))
        case "screen": return text(try screen(args))
        case "check": return text(try check(args))
        case "wait_for": return text(try waitFor(args))
        case "screenshot":
            guard args["screen"] != nil else { return try screenshot(args) }
            // A stored capture has no nodes, and is answered whole: a crop asked of it is said to be refused, not left out.
            if let crop = ["ref", "text", "x", "y", "w", "h", "padding", "annotate"].first(where: { args[$0] != nil }) {
                throw Failure(message: "screenshot with screen answers the stored capture whole: \(crop) is for the live screen")
            }
            return args["commit"] != nil ? try historyPicture(args, connection) : try changePicture(args, connection)
        case "qr": return text(try qr(args))
        case "logs": return text(try logs(args))
        case "scripts": return text(scriptsList())
        case "run_script": return text(try runScript(args).answer)
        case "propose_script": return text(try proposeScript(args, connection))
        case "sequence": return try sequence(args, connection)
        case "highlight": return text(try highlight(args, connection))
        case "compare": return try compare(args)
        default:
            guard let extra = try reviewCall(name, args, connection) ?? debugCall(name, args, connection) ?? appCall(name, args, connection)
                    ?? sharedCall(name, args, connection) else { throw Failure(message: "unknown tool \(name)") }
            return extra
        }
    }

    // MARK: Scripts

    private func scriptsList() -> String {
        let all = Scripts.list(in: Scripts.folder)
        var out: [String] = []
        if all.isEmpty { out.append("no scripts: the owner adds them in Greenroom (Device > Run Script > New Script…), or you propose one (propose_script)") }
        for s in all {
            switch Scripts.approval(s) {
            case .yes:
                // What its proposal named of the traffic and the owner left unticked: asked of them when it reads it
                // (issue #192), unless they said no to it since Greenroom started.
                var line = "\(s.name): you may run it"
                if let g = (try? Scripts.grant(s.name)) ?? nil, g.proposed {
                    let no = ScriptReadRequests.shared.declined(script: s.name, digest: g.digest)
                    let unticked = g.declaredReads.filter { !g.reads.contains($0) }
                    let ask = unticked.filter { !no.contains($0) }, refused = unticked.filter(no.contains)
                    if !ask.isEmpty {
                        line += "; it may not read \(ask.map(\.label).joined(separator: ", ")) yet: when it does, the owner is asked to allow it "
                            + "and gr traffic waits for their answer while run_script runs (a longer timeout_s gives them time)"
                    }
                    if !refused.isEmpty { line += "; the owner did not allow it to read \(refused.map(\.label).joined(separator: ", "))" }
                }
                out.append(line)
            case .no: out.append("\(s.name): not allowed for agents (the owner can allow it in Greenroom > Settings > Scripts)")
            case .changed: out.append("\(s.name): changed since the owner allowed it, so not allowed until they allow it again")
            }
        }
        for p in ScriptProposals.shared.pending { out.append("\(p.name): proposed, waits for the owner to approve it" + (all.contains { $0.name == p.name } ? " (until then the one they approved stays)" : "")) }
        for p in ScriptProposals.shared.declined where !all.contains(where: { $0.name == p.name }) && !ScriptProposals.shared.pending.contains(where: { $0.name == p.name }) {
            out.append("\(p.name): proposed, and the owner declined it")
        }
        let names = Variables.shared.names().map(\.name)
        out.append("variables: " + (names.isEmpty ? "none" : names.joined(separator: ", ")) + " (values are never shown)")
        return out.joined(separator: "\n")
    }

    /// The script a call names, when the owner allows agents to run it as it is now.
    func allowedScript(_ args: [String: Any]) throws -> Scripts.Script {
        guard let name = args["name"] as? String, !name.isEmpty else { throw Failure(message: "run_script needs name: call scripts") }
        guard let script = Scripts.list(in: Scripts.folder).first(where: { $0.name == name }) else {
            throw Failure(message: "no script \(name): call scripts")
        }
        switch Scripts.approval(script) {
        case .yes: break
        case .no: throw Failure(message: "\(name) is not allowed for agents. Ask the owner to allow it in Greenroom > Settings > Scripts, or to run it themselves.")
        case .changed: throw Failure(message: "\(name) has changed since the owner allowed it. Ask them to allow it again in Greenroom > Settings > Scripts.")
        }
        return script
    }

    /// `ok`: it ended by itself with exit status 0.
    func runScript(_ args: [String: Any], lines: Int = 40) throws -> (answer: String, ok: Bool) {
        let s = try sim(args), size = try listing(args)
        let script = try allowedScript(args), name = script.name
        let timeout = TimeInterval(min(300, max(10, args["timeout_s"] as? Int ?? 120)))
        let made: ScriptRun? = DispatchQueue.main.sync {
            ScriptRun(script: script, sim: s, worktree: self.workbench?.worktree(of: s))
        }
        guard let run = made else { throw Failure(message: "\(id(s)) is still starting: try again in a moment") }
        let before = activity(s)
        let o = run.runSync(timeout: timeout)
        if let f = o.failure { throw Failure(message: f) }
        let tail = o.output.suffix(lines)
        var head = "ran \(name)"
        if o.timedOut { head += ": stopped after \(Int(timeout)) s" }
        else if let c = o.code { head += c == 0 ? ": exit 0" : ": FAILED, exit \(c)" }
        let screen = answer(s, head: head, before: before, size: size)
        let output = tail.isEmpty ? "(no output)" : (o.output.count > tail.count ? "[…]\n" : "") + tail.joined(separator: "\n")
        return (screen + "\n--- output\n" + output, o.code == 0 && !o.timedOut)
    }

    func report(_ tool: String, _ summary: String, failed: Bool, _ connection: Connection) {
        DispatchQueue.main.async { self.onActivity?(tool, summary, failed, connection.session) }
    }

    func text(_ s: String) -> [[String: Any]] { [["type": "text", "text": s]] }

    // MARK: Finding simulators and nodes

    func id(_ sim: Simulator) -> String {
        idsLock.lock(); defer { idsLock.unlock() }
        let key = ObjectIdentifier(sim)
        if let known = ids[key] { return known }
        let made = "s\(nextID)"
        nextID += 1
        ids[key] = made
        return made
    }

    func all() -> [Simulator] { DispatchQueue.main.sync { Engine.shared.simulators } }

    /// The simulators that run now. A simulator's state is the main thread's, so it is read there.
    /// One whose app restarts its own process counts: it is back within seconds (`sim` and `Simulator.sendSync` wait).
    func running() -> [Simulator] { DispatchQueue.main.sync { Engine.shared.simulators.filter { $0.state == .running || $0.state == .restarting } } }

    /// The simulator a call is about, once its app is there to be asked: one that restarts its own process is waited for.
    func sim(_ args: [String: Any]) throws -> Simulator { try ready(pick(args)) }

    private func ready(_ s: Simulator) throws -> Simulator {
        guard s.waitWhileRestarting() else { throw Failure(message: "\(id(s)) has ended" + (endReason(s).map { ": " + $0 } ?? "") + ". Call simulators") }
        return s
    }

    private func endReason(_ s: Simulator) -> String? { DispatchQueue.main.sync { s.endReason } }

    /// Said once, on the next answer about the simulator: its app has restarted its own process, and what went with it.
    private func restartNote(_ s: Simulator) -> String? {
        let (times, at): (Int, Date?) = DispatchQueue.main.sync {
            guard s.state == .running else { return (0, nil) }   // said once it is back
            defer { s.restartsTold = s.restarts }
            return (s.restarts - s.restartsTold, s.lastRestart)
        }
        guard times > 0, let at else { return nil }
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm:ss"
        return "--- the app restarted its own process \(times == 1 ? "" : "\(times) times, the last ")at \(clock.string(from: at)) and runs again in \(id(s)), on the same data and launch options. "
            + "References from before are gone, and so is what was set since the launch: network rules and conditions, device settings, the clock, the flight recorder. Set again what you need."
    }

    /// The simulator a call names, or the only one, as it is now. (AgentServer finds a call's lane with it, and one lane's wait is not all agents'.)
    func pick(_ args: [String: Any]) throws -> Simulator {
        let live = running()
        if let want = args["sim"] as? String {
            if let s = live.first(where: { id($0) == want }) { return s }
            let why = all().first { id($0) == want }.flatMap { endReason($0) }
            throw Failure(message: why.map { "\(want) has ended: \($0). Call simulators" } ?? "no running simulator \(want): call simulators")
        }
        if live.count == 1 { return live[0] }
        // The apps of one device several share (SharedDevice): the one on its screen, as a device has one screen.
        let shared: (one: Bool, front: Simulator?) = live.count < 2 ? (false, nil) : DispatchQueue.main.sync {
            guard let device = SharedDevice.of(live[0]), live.allSatisfy({ device.app(of: $0) != nil }) else { return (false, nil) }
            return (true, device.front?.simulator)
        }
        if shared.one {
            if let front = shared.front, live.contains(where: { $0 === front }) { return front }
            throw Failure(message: "the device shows its home screen, with no app in front: apps with open brings one there, and sim names one in the background (\(live.map(id).joined(separator: ", ")))")
        }
        throw Failure(message: live.isEmpty ? "no simulator is running: launch an APK first"
                                            : "several simulators run (\(live.map(id).joined(separator: ", "))): say which with sim")
    }

    func command(_ sim: Simulator, _ command: String, timeout: TimeInterval = 30) throws -> String {
        let answer = sim.sendSync(command, timeout: timeout)
        if answer.hasPrefix("error") { throw Failure(message: "\(command.split(separator: " ").first ?? ""): \(answer)") }
        return answer
    }

    func nodes(_ sim: Simulator) -> [ScreenNode] { ScreenNode.parse(sim.sendSync("nodes")) }

    func activity(_ sim: Simulator) -> String {
        String(sim.sendSync("activity").split(separator: ".").last ?? "")
    }

    /// The node a reference named, found again on the screen as it is now (it may have moved, or gone).
    func resolve(_ sim: Simulator, ref: String) throws -> ScreenNode {
        guard let old = sim.tree.node(ref: ref) else { throw Failure(message: "\(ref) is not on screen: call screen") }
        let fresh = nodes(sim)
        let same = fresh.filter {
            $0.label == old.label && $0.field == old.field
                && (!old.label.isEmpty || ($0.left == old.left && $0.top == old.top && $0.right == old.right && $0.bottom == old.bottom))
        }
        guard let found = same.first else { throw Failure(message: "\(ref) \(ScreenNode.quote(old.label)) is no longer on screen: call screen") }
        return found
    }

    func find(_ sim: Simulator, text: String) throws -> ScreenNode {
        let fresh = nodes(sim)
        let exact = fresh.filter { $0.label == text }
        let loose = exact.isEmpty ? fresh.filter { $0.label.localizedCaseInsensitiveContains(text) } : exact
        guard let found = loose.first(where: { $0.click || $0.field }) ?? loose.first else {
            throw Failure(message: "no node with text \(ScreenNode.quote(text)) on screen: call screen")
        }
        return found
    }

    /// How much of what changed an action is asked to answer. Read before it acts: a word that is none of them does nothing.
    func listing(_ args: [String: Any]) throws -> ScreenTree.Size {
        guard let asked = args["changes"], !(asked is NSNull) else { return .auto }
        guard let size = (asked as? String).flatMap(ScreenTree.Size.init), size != .auto else { throw Failure(message: "changes is none, summary or full") }
        return size
    }

    /// Whether a node's label is what `check` or `wait_for` looks for: somewhere in it and in any case, or (`exact`) all
    /// of it as written: "SAVE" is also in "Saved yesterday", so that a button is gone could not be told (#161).
    static func matches(_ label: String, _ text: String, exact: Bool) -> Bool {
        exact ? label == text : label.localizedCaseInsensitiveContains(text)
    }

    /// Whether `settle` answered that the screen did not settle in its time. An app with no activity (one of services
    /// alone, started with none) answers `none`: nothing of its animates, and every answer said it still did.
    static func stillAnimating(_ settled: String) -> Bool {
        !settled.hasPrefix("settled") && settled.trimmingCharacters(in: .whitespacesAndNewlines) != "none"
    }

    /// Settles, reads the screen and says what changed since the last answer. The tree follows the screen at every size.
    func answer(_ sim: Simulator, head: String, before: String, size: ScreenTree.Size, scrolled: Bool = false) -> String {
        let settled = sim.sendSync("settle 2500 150", timeout: 10)
        let now = activity(sim)
        let change = sim.tree.update(nodes(sim))
        var first = "\(id(sim)) \(head)"
        if Self.stillAnimating(settled) { first += " (still animating)" }
        first += " | \(now)"
        if before != now { first += " (was \(before))" }
        var lines = change.lines(size: size, activity: (before, now), scrolled: scrolled)
        if let asked = permissionLine(sim) { lines.insert(asked, at: 0) }
        let same = lines.isEmpty
        // Only the nodes are compared: a change of colours, pictures or layout alone (dark mode, say) is not text, and
        // "no change" alone read as "it did not work" in a real agent session.
        return ([first] + lines + (same ? ["no change in the screen's text" + (size == .none ? "" : " (colours and pictures are not compared: screenshot shows them)")] : [])).joined(separator: "\n")
    }

    /// The engine is headless: the app waits on a system prompt that is not on screen, and nothing else says so.
    func permissionLine(_ sim: Simulator) -> String? {
        guard let asked = DispatchQueue.main.sync(execute: { sim.permissionRequest }) else { return nil }
        return "the app is waiting on a permission prompt for \(asked.joined(separator: ", ")): answer with set permission allow (or deny)"
    }

    func act(_ sim: Simulator, _ commandLine: String, head: String, size: ScreenTree.Size, scrolled: Bool = false) throws -> String {
        let before = activity(sim)
        _ = try command(sim, commandLine)
        return answer(sim, head: head, before: before, size: size, scrolled: scrolled)
    }

    private func showTouch(_ sim: Simulator, _ x: Int, _ y: Int) {
        DispatchQueue.main.async { self.workbench?.agentTouched(sim, x: x, y: y) }
    }

    // MARK: Tools

    private func launch(_ args: [String: Any], _ connection: Connection) throws -> String {
        var options: [String] = []
        var leftOut = ""
        if let d = args["device"] as? String {
            guard AgentTools.devices.contains(d) else { throw Failure(message: "device is one of \(AgentTools.devices.joined(separator: ", "))") }
            options += ["--device", d]
        }
        // A value that cannot be used is refused, as a device is: left out, the agent went on believing it tested it.
        if let a = args["appearance"] {
            guard let a = a as? String, ["light", "dark"].contains(a) else { throw Failure(message: "appearance is light or dark") }
            options += ["--appearance", a]
        }
        if let l = args["locale"] {
            guard let l = l as? String, l.range(of: AgentTools.settings["locale"]!, options: .regularExpression) != nil else {
                throw Failure(message: "locale is a language and region such as en-US or de-DE, not \(l)")
            }
            options += ["--locale", l]
        }
        if let f = args["font_scale"] {
            guard let f = (f as? NSNumber)?.doubleValue, f >= 0.5, f <= 3 else { throw Failure(message: "font_scale is a number from 0.5 to 3") }
            options += ["--font-scale", String(f)]
        }
        let fresh = args["fresh"] as? Bool == true
        if fresh { options.append("--fresh") }
        let data = args["data"] as? String
        if let skin = (args["skin"] as? String)?.trimmingCharacters(in: .whitespaces), !skin.isEmpty {
            guard skin.range(of: "^[a-z0-9-]{1,64}$", options: .regularExpression) != nil else { throw Failure(message: "skin is a stored skin's name (launch_settings lists them)") }
            options += ["--skin", skin]
        }
        if let line = args["options"] as? String, !line.isEmpty {
            let (kept, dropped) = LaunchSettings.sanitized(LaunchSettings.tokens(line))
            options += kept
            if !dropped.isEmpty { leftOut = " (left out, Greenroom sets these itself: \(dropped.joined(separator: ", ")))" }
        }
        var profile = ""
        if let given = args["profile"], !(given is NSNull) {
            profile = (given as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !profile.isEmpty else { throw Failure(message: "profile is a launch profile's name (launch_settings lists them)") }
        }
        if !profile.isEmpty {   // before the call's own arguments, which win
            options = LaunchSettings.layered(try mapped { LaunchProfiles.sanitized(try LaunchProfiles.words(profile)).kept }, options)
        }

        if data != nil, fresh || options.contains("--fresh") { throw Failure(message: "data and fresh do not go together: one starts on saved data, the other on none") }
        let others = try together(args)
        // The apps it shares its device with are named to it at its launch: it has them from its first line (issue 219).
        options += SharedDevice.peerOptions(others)
        /// An app with no launcher activity has no screen to start on. Launched with the apps that use it, it starts
        /// with none, under their device's home screen; alone, the engine refuses it and says to pass --no-activity.
        func startsWithNone(_ apk: URL) {
            guard !others.isEmpty, Engine.shared.namesPeersAtLaunch, !options.contains("--no-activity"), !options.contains("--activity"),
                  APKIdentity.hasLauncher(of: apk) == false else { return }
            options.append("--no-activity")
        }

        // The session this connection is tied to, as it is now (its build may be newer than when it was tied).
        let session: Session? = connection.session.flatMap { s in DispatchQueue.main.sync { self.workbench?.sessions.session(atWorktree: s.worktree) } }
        // Its data is being saved (checkpoint): its simulator is about to start again, and is then found as any other.
        let saved = Date().addingTimeInterval(60)
        while let slot = session?.slot, DeviceData.isHeld(slot), Date() < saved { Thread.sleep(forTimeInterval: 0.1) }
        let name: String
        let opened: Simulator?
        var note = ""
        var profileNote = profile.isEmpty ? "" : " | profile \(profile)"
        var replaced: Simulator?
        var started = true   // not one that was already running
        var mark = true   // the simulator is the session's (not so for another app's APK)
        /// A simulator beside the session's, on a data slot of its own that nothing else uses.
        func throwaway(_ apk: URL) -> Simulator? {
            let slot = "grx" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
            note = " (fresh data on a separate slot, beside the session's simulator; the session's own data is untouched)"
            return DispatchQueue.main.sync {
                let own = session.flatMap { s in self.workbench?.sessions.launchOptions(forWorkspace: s.workspace) } ?? []
                return self.workbench?.open(apk, remember: true, options: ["--data-slots", slot] + LaunchSettings.layered(own, options), fromAgent: true)
            }
        }
        /// The same on a throwaway copy of checkpoint `data`. Its restarts find the copy as the app left it.
        var copy: (package: String, slot: String)?
        func restored(_ apk: URL) throws -> Simulator? {
            let made: (record: Checkpoints.Record, slot: String, settings: [String: String]?)
            do { made = try Checkpoints.restore(data ?? "", for: apk) } catch let p as Checkpoints.Problem { throw Failure(message: p.message) }
            note = " (data of checkpoint \(made.record.name), saved \(age(made.record.date)), on a throwaway copy\(session != nil && mark ? " beside the session's simulator" : ""): the checkpoint and the app's other data are not changed)"
            copy = (made.record.package, made.slot + "-0")
            return DispatchQueue.main.sync {
                let own = mark ? session.flatMap { s in self.workbench?.sessions.launchOptions(forWorkspace: s.workspace) } ?? [] : []
                let all = LaunchSettings.layered(own.filter { $0 != "--fresh" }, options)
                let reset = Checkpoints.overridden(made.settings, by: all)
                if made.settings == nil, all.contains("--setting") { note += " (the Settings values the checkpoint keeps could not be read: whether --setting replaces one is not known)" }
                if !reset.isEmpty { note += " (--setting, of this launch, its profile or the repository, replaces what the checkpoint keeps of: \(reset.joined(separator: ", ")))" }
                let sim = self.workbench?.open(apk, remember: true, options: Checkpoints.options(made.record, slot: made.slot, own: all), fromAgent: true)
                if sim == nil { Checkpoints.discard(made.slot) } else { DeviceData.drop(made.slot) }
                return sim
            }
        }
        /// The session's slot is held until an old simulator on it has let go of it.
        func waitForSlot(_ session: Session) {
            let end = Date().addingTimeInterval(30)
            while Date() < end, let holder = DispatchQueue.main.sync(execute: { self.workbench?.sessions.holder(of: session.slot) }) {
                Checkpoints.waitUntilReleased(by: holder)
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        /// The device the session's old simulator shared with other apps, and which of them it was.
        var shared: (device: SharedDevice, app: SharedDevice.App)?
        var asked = args["apk"] as? String
        if asked == "sample" {   // the app that comes with Greenroom: no project and no build
            guard FileManager.default.isReadableFile(atPath: EmptyStage.sampleAPK.path) else { throw Failure(message: "this copy of Greenroom has no sample app: pass the path of an .apk") }
            asked = EmptyStage.sampleAPK.path
        }
        if let path = asked {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard url.pathExtension.lowercased() == "apk", FileManager.default.isReadableFile(atPath: url.path) else {
                throw Failure(message: "\(path) is not a readable .apk file")
            }
            name = url.lastPathComponent
            startsWithNone(url)
            // Only the session's own build is the session's app: any other APK is not run on its data, nor in its place.
            let own: Bool = session.map { s in DispatchQueue.main.sync {
                let mine = [s.outputs?.apk, s.build?.apk, self.workbench?.sessions.newestAPK(for: s)].compactMap { $0?.resolvingSymlinksInPath().path }
                return mine.contains(url.resolvingSymlinksInPath().path)
            } } ?? false
            if data != nil {
                mark = own
                opened = try restored(url)
            } else if own, fresh {
                opened = throwaway(url)
            } else if let session, own {
                DispatchQueue.main.sync {
                    if let old = self.workbench?.sessions.simulator(for: session) {
                        // On a device it shares with other apps, the new build takes the old one's place among them.
                        if let device = SharedDevice.of(old), let app = device.app(of: old) {
                            device.replacing(app); shared = (device, app)
                            // Named the device's apps, which it joins, and not the ones `with` names: a device keeps its apps.
                            options = device.relaunchOptions(options, for: app)
                        }
                        Engine.shared.close(old); replaced = old; note = " (replaced the session's running simulator; its data is kept)"
                    }
                }
                waitForSlot(session)
                opened = DispatchQueue.main.sync { self.workbench?.sessions.startForAgent(session, from: url, options: options) }
                if let shared { DispatchQueue.main.sync { shared.device.adopt(opened, for: shared.app) } }
            } else {
                mark = false
                opened = DispatchQueue.main.sync { self.workbench?.open(url, remember: true, options: options, fromAgent: true) }
            }
        } else {
            guard let session else {
                throw Failure(message: "this folder is not a worktree of a repository added to Greenroom" + (connection.why.map { " (\($0))" } ?? "") + ": pass apk")
            }
            let label = session.branch ?? session.shortHead
            let found: (alive: Simulator?, apk: URL?) = DispatchQueue.main.sync {
                (self.workbench?.sessions.simulator(for: session), self.workbench?.sessions.newestAPK(for: session))
            }
            if let alive = found.alive, !fresh, data == nil {
                DispatchQueue.main.sync { _ = self.workbench?.sessions.activate(session) }
                opened = alive
                name = "the session's running simulator"
                note = " (already running; \(profile.isEmpty ? "" : "profile \(profile), ")device and other options not applied)"
                profileNote = ""
                started = false
            } else {
                guard let apk = found.apk else { throw Failure(message: "no build yet for \(label)") }
                name = apk.lastPathComponent
                startsWithNone(apk)
                if data != nil { opened = try restored(apk) } else if fresh { opened = throwaway(apk) }
                else {
                    waitForSlot(session)
                    opened = DispatchQueue.main.sync { self.workbench?.sessions.startForAgent(session, from: apk, options: options) }
                }
            }
        }
        guard let sim = opened else { throw Failure(message: "Greenroom could not start \(name)") }
        currentSim = sim
        if mark, started, let ws = session.flatMap({ s in DispatchQueue.main.sync { self.workbench?.sessions.workspace(at: s.workspace) } }), !ws.launchProfile.isEmpty {
            if let problem = LaunchSettings.defaultProfile(of: ws).problem { note += " (started without the repository's default launch profile: \(problem))" }
            else { profileNote = " | default profile \(ws.launchProfile)" + profileNote }
        }
        // Marked as the session's, on whatever slot it runs.
        if let session, mark { DispatchQueue.main.sync { sim.agentSession = session.worktree.path } }
        let deadline = Date().addingTimeInterval(150)
        while Date() < deadline {
            let state = DispatchQueue.main.sync { sim.state }
            if state == .running { break }
            if case .ended(let code) = state { throw Failure(message: "\(name) ended while starting (exit \(code)):\n" + tail(sim, 12)) }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard DispatchQueue.main.sync(execute: { sim.state }) == .running else { throw Failure(message: "\(name) did not start within 150 s") }
        if let copy, Checkpoints.held(by: sim).map({ $0 == copy }) != true {
            DispatchQueue.main.sync { Engine.shared.close(sim) }
            throw Failure(message: "\(name) did not start on the data of checkpoint \(data ?? ""), so it was closed: try again")
        }
        if let replaced { note += otherData(replaced, sim) }
        note += share(sim, with: others)
        let settled = sim.sendSync("settle 20000 300", timeout: 30)
        sim.tree.update(nodes(sim))
        sim.logOffset = 0
        let size = DispatchQueue.main.sync { sim.deviceSize }
        let skinNote = DevHooks.value("--skin", in: DispatchQueue.main.sync { sim.options }).map { " | skin \($0)" } ?? ""
        var head = "\(id(sim)) launched \(name)\(session.flatMap { mark ? " for \($0.branch ?? $0.shortHead)" : nil } ?? "") \(Int(size.width))x\(Int(size.height)) | \(activity(sim))\(skinNote)\(profileNote)\(note)\(leftOut)"
        if Self.stillAnimating(settled) { head += " (still animating)" }
        return ([head] + sim.tree.nodes.filter { !$0.label.isEmpty || $0.click }.map(\.line)).joined(separator: "\n")
    }

    /// The session a simulator belongs to: the one an agent opened it for, else the one whose data slot it runs.
    func sessionOf(_ sim: Simulator) -> Session? {
        DispatchQueue.main.sync {
            guard let sessions = workbench?.sessions else { return nil }
            if let path = sim.agentSession, let s = sessions.sessions.first(where: { $0.worktree.path == path }) { return s }
            return sessions.session(forSimulator: sim)
        }
    }

    /// The running simulator of a session: its own, else one an agent opened for it.
    func simulator(ofSession s: Session) -> Simulator? {
        let own: Simulator? = DispatchQueue.main.sync { workbench?.sessions.simulator(for: s) }
        if let own, DispatchQueue.main.sync(execute: { own.state == .running || own.state == .restarting }) { return own }
        return running().first { sessionOf($0)?.worktree.path == s.worktree.path }
    }

    private func simulators() -> String {
        let sims = all()
        var lines = sims.map { s -> String in
            let state = DispatchQueue.main.sync { s.state }
            let size = DispatchQueue.main.sync { s.deviceSize }
            let what: String
            switch state {
            case .starting: what = "starting"
            case .running:
                let muted = DispatchQueue.main.sync { s.audio == .mute }   // now: its launch options say what it was
                what = "running \(Int(size.width))x\(Int(size.height)) | \(activity(s))" + (muted ? " | muted" : "")
            case .restarting: what = "restarting (the app restarts its own process)"
            case .ended(let code): what = "ended (exit \(code))" + (endReason(s).map { ": " + $0 } ?? "")
            }
            let session = sessionOf(s)
            let owner = session.map { " (session \($0.branch ?? $0.shortHead))" } ?? ""
            let device: String = DispatchQueue.main.sync {
                guard let d = SharedDevice.of(s), let app = d.app(of: s) else { return "" }
                if d.alone { return " | \(app.label), under its device's home screen: in the background (set with resume brings it to the front)" }
                let beside = d.apps.filter { $0 !== app }.map(\.label).joined(separator: ", ")
                return " | \(app.label), on a device shared with \(beside): " + (d.front === app ? "in front" : d.showsHome ? "under its home screen" : "in the background")
            }
            return "\(id(s)) \(s.apk.path)\(owner) \(what)" + (s.options.isEmpty ? "" : " [\(s.options.joined(separator: " "))]")
                + device + labels(s) + (session.map { " | worktree \($0.worktree.path)" } ?? "")
        }
        if lines.isEmpty { lines.append("no simulators") }
        let recent = Recents.all.prefix(8).map(\.path)
        if !recent.isEmpty { lines.append("recent: " + recent.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    /// What tells a simulator apart for the person, as `simulators` and `label` answer it: what its caption shows
    /// (the branch or pull request it runs), the name it was given, and its status.
    private func labels(_ s: Simulator) -> String {
        let (shown, commit, name, status) = DispatchQueue.main.sync { (s.cellLabel ?? s.displayLabel, s.commit, s.givenName, s.status) }
        return (shown.map { " | shown as \(ScreenNode.quote($0))" } ?? "") + (commit.map { " | commit \($0)" } ?? "") + (name.map { " | name \(ScreenNode.quote($0))" } ?? "")
            + (status.map { " | status \(ScreenNode.quote($0))" } ?? "")
    }

    private func setStatus(_ status: String?, of s: Simulator) {
        DispatchQueue.main.async { [weak self] in
            guard s.status != status else { return }
            s.status = status
            self?.workbench?.refreshCaptions()
        }
    }

    private func label(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        func given(_ key: String, limit: Int) throws -> String?? {
            guard let asked = args[key], !(asked is NSNull) else { return nil }
            guard let text = asked as? String else { throw Failure(message: "\(key) is a text") }
            let clean = Simulator.cleanLabel(text, limit: .max)
            if let clean, clean.count > limit { throw Failure(message: "\(key) is at most \(limit) characters (this one has \(clean.count)): say it shorter") }
            return .some(clean)
        }
        let name = try given("name", limit: Simulator.nameLimit), status = try given("status", limit: Simulator.statusLimit)
        DispatchQueue.main.sync {
            if let name { s.givenName = name }
            if let status { s.status = status }
            if name != nil || status != nil { workbench?.refreshCaptions() }
        }
        let now = labels(s)
        var answer = id(s) + (now.isEmpty ? " has no name and no status" : now)
        if case .some(.some) = status { answer += "\nthe status is shown under the simulator until you act on it again, change it or its app restarts" }
        return answer
    }

    private func close(_ args: [String: Any]) throws -> String {
        let s = try pick(args)
        let name = id(s)
        DispatchQueue.main.sync { Engine.shared.close(s) }
        return "\(name) closed"
    }

    /// Whether a call saves a checkpoint: it acts on a simulator, the tool's other actions on none.
    static func savesCheckpoint(_ name: String, _ args: [String: Any]) -> Bool { name == "checkpoint" && args["action"] as? String == "save" }

    private func checkpoint(_ args: [String: Any]) throws -> String {
        let package = args["package"] as? String
        func named() throws -> String {
            guard let n = args["name"] as? String else { throw Failure(message: "checkpoint \(args["action"] as? String ?? "") needs name") }
            return n
        }
        do {
            switch args["action"] as? String ?? "list" {
            case "list":
                let all = Checkpoints.list(package: package)
                if all.isEmpty { return "no checkpoints" + (package.map { " of \($0)" } ?? "") + " (checkpoint save makes one of a simulator's app data)" }
                return all.map { "\($0.name) | \($0.package) | \(Self.bytes(Checkpoints.bytes($0))) | saved \(age($0.date)) from \($0.apk)" + ($0.biometrics.map { " | biometrics \($0)" } ?? "") }.joined(separator: "\n")
            case "delete":
                let r = try Checkpoints.delete(try named(), package: package)
                return "deleted checkpoint \(r.name) of \(r.package) (simulators started on it go on, on their own copies)"
            case "save":
                let name = try named(), s = try sim(args), overwrite = args["overwrite"] as? Bool == true
                let options = DispatchQueue.main.sync { s.options }
                let plan = try Checkpoints.plan(name, of: s, overwrite: overwrite)
                // The app writes while it runs: its data is copied between its end and its next start, on the same slot (kept
                // from the cleanup of throwaway slots meanwhile).
                let slot = DevHooks.value("--data-slots", in: options) ?? ""
                DeviceData.hold(slot)
                let once = NSLock(), copied = DispatchSemaphore(value: 0)
                var begun = false, gaveUp = false
                var problem: String? = "the simulator did not stop"
                var settings: [String: String]?
                var new: Simulator?, late: String?
                do {
                    new = try relaunch(s, options: options) {
                        once.lock()
                        let go = !gaveUp
                        begun = go
                        once.unlock()
                        if go {
                            do { settings = try Checkpoints.save(plan, overwrite: overwrite); problem = nil } catch { problem = (error as? Checkpoints.Problem)?.message ?? error.localizedDescription }
                        }
                        copied.signal()
                    }
                } catch let f as Failure { late = f.message }
                once.lock()
                gaveUp = true   // a restart that is still waiting its turn copies nothing any more
                let copying = begun
                once.unlock()
                if copying, copied.wait(timeout: .now() + 60) != .success {
                    DispatchQueue.global(qos: .utility).async { copied.wait(); DeviceData.drop(slot) }
                    throw Failure(message: "checkpoint \(name) is still being copied, and the simulator starts again after it: call checkpoint list and simulators")
                }
                DeviceData.drop(slot)
                let at = new.flatMap { Checkpoints.held(by: $0) }
                let same = at.map { $0 == (plan.record.package, plan.slot) } ?? false
                let now = new.map { "\(id(s)) was started again as \(id($0))" + (same ? ", on the same data" : ", on OTHER data of its slot\(at.map { " (\($0.slot), not \(plan.slot))" } ?? ""): another simulator took its place") } ?? late ?? ""
                if let problem { throw Failure(message: "checkpoint \(name) is not saved: \(problem). \(now)") }
                let saved = "saved checkpoint \(name) of \(plan.record.package): launch with data \(name) starts on a copy of it. Beside its files, \(Checkpoints.describe(settings: settings))"
                guard let new else { return "\(saved). \(now)" }
                _ = new.sendSync("settle 20000 300", timeout: 30)
                new.tree.update(nodes(new))
                return "\(id(new)) \(saved). To copy its data whole the app was stopped: \(now) | \(activity(new))"
            default:
                throw Failure(message: "action is save, list or delete")
            }
        } catch let p as Checkpoints.Problem { throw Failure(message: p.message) }
    }

    private func tap(_ args: [String: Any]) throws -> String {
        let s = try sim(args), size = try listing(args)
        let x: Int, y: Int, what: String
        if let ref = args["ref"] as? String {
            let n = try resolve(s, ref: ref)
            (x, y) = n.center
            what = n.label.isEmpty ? ref : "\(ref) \(ScreenNode.quote(n.label))"
        } else if let t = args["text"] as? String {
            let n = try find(s, text: t)
            (x, y) = n.center
            what = ScreenNode.quote(n.label)
        } else if let px = args["x"] as? Int, let py = args["y"] as? Int {
            (x, y, what) = (px, py, "\(px),\(py)")
        } else {
            throw Failure(message: "tap needs ref, text, or x and y")
        }
        showTouch(s, x, y)
        guard let asked = args["ms"] as? Int else { return try act(s, "tap \(x) \(y)", head: "tapped \(what)", size: size) }
        // A long press is the person's: the finger goes down, stays still and comes up, as SimulatorView sends a held
        // mouse button, with nothing moving between (#233). The engine answers `touch` at once, so the hold is waited
        // here, on the tool's own thread. Once the finger is down the lift is always sent, so none is left on the device.
        let ms = min(max(asked, AgentTools.holdRange.lowerBound), AgentTools.holdRange.upperBound)
        let before = activity(s)
        _ = try command(s, "touch down \(x) \(y)")
        Thread.sleep(forTimeInterval: Double(ms) / 1000)
        let lifted = s.sendSync("touch up \(x) \(y)")
        if lifted.hasPrefix("error") { throw Failure(message: "held \(what) for \(ms) ms, but the lift was refused: \(lifted)") }
        return answer(s, head: "held \(what) for \(ms) ms", before: before, size: size)
    }

    /// How long `tap` with ms holds the touch, in milliseconds.
    static let holdRange = 100...10_000

    private func type(_ args: [String: Any]) throws -> String {
        let s = try sim(args), size = try listing(args)
        guard let t = args["text"] as? String else { throw Failure(message: "text is required") }
        let before = activity(s)
        var target: ScreenNode?
        if let ref = args["ref"] as? String { target = try resolve(s, ref: ref) }
        else if let tt = args["tap_text"] as? String { target = try find(s, text: tt) }
        if let target {
            let (x, y) = target.center
            showTouch(s, x, y)
            _ = try command(s, "tap \(x) \(y)")
            _ = s.sendSync("settle 1500 100", timeout: 5)
        }
        _ = try command(s, "type64 " + Data(t.utf8).base64EncodedString())
        if args["enter"] as? Bool == true { _ = try command(s, "key ENTER 1") }
        let shown = target?.password == true ? "\(t.count) characters" : ScreenNode.quote(t)
        return answer(s, head: "typed \(shown)", before: before, size: size)
    }

    static func keyName(_ args: [String: Any]) throws -> String {
        guard let k = args["key"] as? String, k.range(of: "^[A-Za-z0-9_]{1,24}$", options: .regularExpression) != nil else {
            throw Failure(message: "key is a name such as ENTER, DEL, TAB or DPAD_DOWN")
        }
        return k
    }

    private func key(_ args: [String: Any]) throws -> String {
        let s = try sim(args), size = try listing(args)
        let k = try AgentTools.keyName(args)
        let count = min(max(args["count"] as? Int ?? 1, 1), 50)
        let mods = (args["modifiers"] as? [String] ?? []).filter { ["ctrl", "shift", "alt", "meta"].contains($0) }
        return try act(s, (["key", k.uppercased(), String(count)] + mods).joined(separator: " "), head: "key \(k.uppercased())", size: size,
                       scrolled: ["PAGE_UP", "PAGE_DOWN", "MOVE_HOME", "MOVE_END", "SPACE", "DPAD_UP", "DPAD_DOWN", "DPAD_LEFT", "DPAD_RIGHT"].contains(k.uppercased()))
    }

    private func swipe(_ args: [String: Any]) throws -> String {
        let s = try sim(args), listed = try listing(args)
        let size = DispatchQueue.main.sync { s.deviceSize }
        let w = Int(size.width), h = Int(size.height)
        var x1 = w / 2, y1 = h / 2, x2 = w / 2, y2 = h / 2
        let head: String
        if let a = args["x1"] as? Int, let b = args["y1"] as? Int, let c = args["x2"] as? Int, let d = args["y2"] as? Int {
            (x1, y1, x2, y2) = (a, b, c, d)
            head = "swiped \(a),\(b) to \(c),\(d)"
        } else if let direction = args["direction"] as? String {
            if let ref = args["ref"] as? String { (x1, y1) = try resolve(s, ref: ref).center }
            let dx = w * 2 / 5, dy = h * 2 / 5
            switch direction {
            case "up": (x2, y2) = (x1, y1 - dy)
            case "down": (x2, y2) = (x1, y1 + dy)
            case "left": (x2, y2) = (x1 - dx, y1)
            case "right": (x2, y2) = (x1 + dx, y1)
            default: throw Failure(message: "direction is up, down, left or right")
            }
            if args["ref"] == nil {   // from the centre: start so the gesture stays on screen
                switch direction {
                case "up": (y1, y2) = (h * 7 / 10, h * 3 / 10)
                case "down": (y1, y2) = (h * 3 / 10, h * 7 / 10)
                case "left": (x1, x2) = (w * 7 / 10, w * 3 / 10)
                default: (x1, x2) = (w * 3 / 10, w * 7 / 10)
                }
            }
            head = "swiped \(direction)"
        } else {
            throw Failure(message: "swipe needs direction, or x1, y1, x2 and y2")
        }
        let ms = min(max(args["ms"] as? Int ?? 300, 50), 5000)
        showTouch(s, x1, y1)
        // `drag` holds before lifting, so the same swipe scrolls the same distance every time (no fling). The engine
        // answers it at once and plays it a frame at a time: the answer waits until it has ended, or one longer than
        // `settle`'s 2.5 s was answered while the finger was still down, and a sequence's next step came during it (#233).
        let before = activity(s), began = Date()
        _ = try command(s, "drag \(x1) \(y1) \(x2) \(y2) \(ms)")
        let left = Double(ms) / 1000 - Date().timeIntervalSince(began)
        if left > 0 { Thread.sleep(forTimeInterval: left) }
        return answer(s, head: head, before: before, size: listed, scrolled: true)
    }

    static func link(_ args: [String: Any]) throws -> String {
        guard let url = args["url"] as? String, !url.contains(where: \.isWhitespace), url.contains(":") else {
            throw Failure(message: "url is a link such as myapp://screen")
        }
        return url
    }

    private func openURL(_ args: [String: Any]) throws -> String {
        let s = try sim(args), size = try listing(args)
        let url = try AgentTools.link(args)
        return try act(s, "open \(url)", head: "opened \(url)", size: size)
    }

    static func settingAndValue(_ args: [String: Any]) throws -> (setting: String, value: String) {
        guard let setting = args["setting"] as? String, let pattern = AgentTools.settings[setting] else {
            throw Failure(message: "setting is one of \(AgentTools.settings.keys.sorted().joined(separator: ", "))")
        }
        var value = (args["value"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if setting == "location" {   // "37.7,-122.4" and "37.7, -122.4" mean the same place as "37.7 -122.4"
            value = value.replacingOccurrences(of: ",", with: " ").split(separator: " ").joined(separator: " ")
        }
        guard value.range(of: pattern, options: .regularExpression) != nil, setting != "location" || AgentTools.validLocation(value) else {
            throw Failure(message: pattern == "^$" ? "\(setting) takes no value" : "\(setting): \(ScreenNode.quote(value)) is not a value it takes")
        }
        return (setting, value)
    }

    private func set(_ args: [String: Any]) throws -> String {
        let s = try sim(args), size = try listing(args)
        let (setting, value) = try AgentTools.settingAndValue(args)
        let line = value.isEmpty ? setting : "\(setting) \(value)"
        let before = activity(s)
        _ = try command(s, AgentTools.engineCommand(setting, value), timeout: 60)
        // Sound changes nothing on the screen, and where it is worth muting a video plays: waiting for a still screen
        // would take all its time.
        if setting == "audio" { return "\(id(s)) \(line)" }
        _ = s.sendSync("settle 8000 250", timeout: 15)   // a configuration change rebuilds the screen
        return answer(s, head: line, before: before, size: size)
    }

    private func screen(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        s.tree.update(nodes(s))
        var shown = ScreenTree.Change.shown(s.tree.nodes)
        if let t = args["text"] as? String, !t.isEmpty { shown = shown.filter { $0.label.localizedCaseInsensitiveContains(t) } }
        let bounds = args["bounds"] as? Bool == true
        let size = DispatchQueue.main.sync { s.deviceSize }
        let lines = shown.map { bounds ? "\($0.line) [\($0.left),\($0.top),\($0.right),\($0.bottom)]" : $0.line }
        return (["\(id(s)) \(Int(size.width))x\(Int(size.height)) | \(activity(s)) | \(shown.count) nodes"] + lines).joined(separator: "\n")
    }

    /// For ScriptsCheck, which changes the screen just there: called by `check` between its first read and its settling.
    static var beforeCheckSettles: ((Simulator) -> Void)?

    private func check(_ args: [String: Any]) throws -> String {
        // (The agent's word with no simulator named: `call` found none of the session's.)
        let seenOn = AgentTools.wordAlone("check", args) ? nil : try sim(args)
        let visible = args["visible"] as? [String] ?? [], absent = args["absent"] as? [String] ?? []
        let exact = args["exact"] as? Bool == true
        let properties = try PropertyAssertion.parse(args["properties"])
        // With timeout_ms, the texts are waited for first (wait_for and check were the commonest pair of calls). The
        // check then reads the screen as it does without it, so a wait that ran out still answers what is wrong.
        if let ms = args["timeout_ms"] as? Int, let s = seenOn, !AgentTools.word(args), !(visible.isEmpty && absent.isEmpty) {
            let until = Date().addingTimeInterval(Double(min(max(ms, 100), 120_000)) / 1000)
            while Date() < until {
                let labels = nodes(s).map(\.label).filter { !$0.isEmpty }
                func on(_ t: String) -> Bool { labels.contains { AgentTools.matches($0, t, exact: exact) } }
                if visible.allSatisfy(on), !absent.contains(where: on) { break }
                try AgentCall.current?.check("nothing was checked")
                AgentCall.current?.report("waiting for the texts to check")
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        checkSeen = nil
        checkRegion = nil
        // The agent's own judgement of a criterion that texts cannot show: said as its word, never as seen on screen.
        if AgentTools.word(args), let passed = args["passed"] as? Bool {
            guard args["criterion"] != nil else { throw Failure(message: "passed goes with criterion: say which of the spec's criteria you judged") }
            let note = (args["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            AgentTools.give(["passed": passed, "word": true].merging(seenOn.map { ["sim": id($0)] } ?? [:]) { $1 })
            return "\(passed ? "PASS" : "FAIL") | \(seenOn.map { activity($0) } ?? "no simulator") | the agent's word" + (note.isEmpty ? "" : ": " + String(note.prefix(300)))
        }
        guard let s = seenOn, !(visible.isEmpty && absent.isEmpty && properties.isEmpty) else {
            throw Failure(message: "check needs visible or absent texts or properties (or, for a criterion neither can show, criterion with passed)")
        }
        func labels(_ read: [ScreenNode]? = nil) -> [String] { (read ?? nodes(s)).map(\.label).filter { !$0.isEmpty } }
        func on(_ t: String, _ labels: [String]) -> Bool { labels.contains { AgentTools.matches($0, t, exact: exact) } }
        // Read before settling as well as after: a screen with an animation on it takes all of the 2.5 s to settle, and
        // a snackbar that was there when the check began was gone by then, so the check said it never was (#161). What
        // must be absent is asked of the settled screen only, as it may still be arriving.
        var early = visible.isEmpty ? [] : labels()
        let at = Date()
        AgentTools.beforeCheckSettles?(s)
        _ = s.sendSync("settle 2500 150", timeout: 10)
        let settledNodes = nodes(s)
        let settled = labels(settledNodes)
        // Where what it looked for is, for a before/after picture cropped to it (issue 196): the settled screen's
        // nodes that any of its texts matched, absent ones that are there included (a bug's check often is one).
        let device = DispatchQueue.main.sync { s.deviceSize }
        // For each text the smallest node on screen it matched: a parent whose label folds its children's in, or a
        // row scrolled away, would stretch the box past what was checked.
        let screen = CGRect(origin: .zero, size: device)
        // With its types: without them this took the type checker half a second of every build.
        let boxes: [CGRect] = (visible + absent).compactMap { (t: String) -> CGRect? in
            let rects: [CGRect] = settledNodes.filter { !$0.label.isEmpty && AgentTools.matches($0.label, t, exact: exact) }
                .map { (n: ScreenNode) -> CGRect in CGRect(x: n.left, y: n.top, width: n.right - n.left, height: n.bottom - n.top).intersection(screen) }
            return rects.filter { !$0.isEmpty }.min { $0.width * $0.height < $1.width * $1.height }
        }
        if device.width > 0, device.height > 0, let first = boxes.first {
            let box = boxes.dropFirst().reduce(first) { $0.union($1) }
            checkRegion = [box.minX / device.width, box.minY / device.height, box.width / device.width, box.height / device.height].map(Double.init)
        }
        if settled.isEmpty { early = [] }   // the app crashed or the simulator no longer answers: not a text that went by itself
        let passing = visible.filter { !on($0, settled) && on($0, early) }
        let missing = visible.filter { !on($0, settled) && !on($0, early) }
        let present = absent.filter { on($0, settled) }
        let went = "gone when the screen settled: " + passing.map(ScreenNode.quote).joined(separator: ", ")
        // What was read of each property is in the answer either way, so the person sees what was seen (#195).
        let props = properties.isEmpty ? (read: [String](), failed: [String]()) : try checkProperties(properties, on: s)
        AgentTools.give(["passed": missing.isEmpty && present.isEmpty && props.failed.isEmpty, "sim": id(s), "word": false,
                         "missing": missing, "present": present, "gone_when_settled": passing, "properties_failed": props.failed])
        if missing.isEmpty, present.isEmpty, props.failed.isEmpty {
            let seen = (passing.isEmpty ? [] : [went]) + (props.read.isEmpty ? [] : ["read: " + props.read.joined(separator: "; ")])
            if !passing.isEmpty { checkSeen = at }
            return (["PASS", activity(s)] + seen).joined(separator: " | ")
        }
        var parts: [String] = []
        if !missing.isEmpty { parts.append("not on screen: " + missing.map(ScreenNode.quote).joined(separator: ", ")) }
        if !present.isEmpty { parts.append("on screen but should not be: " + present.map(ScreenNode.quote).joined(separator: ", ")) }
        if !props.failed.isEmpty { parts.append(props.failed.joined(separator: "; ")) }
        if !passing.isEmpty { parts.append(went) }
        if !props.read.isEmpty { parts.append("read: " + props.read.joined(separator: "; ")) }
        return "FAIL | \(activity(s)) | " + parts.joined(separator: "; ")
    }

    /// `interrupted` is asked as it waits: what it answers ends the wait (a sequence the person stops). `settle` false is
    /// for a step of a sequence whose next step reads the screen at once: only the first line is answered, and the tree
    /// stays as it was.
    func waitFor(_ args: [String: Any], settle: Bool = true, interrupted: (() -> Failure?)? = nil) throws -> String {
        let s = try sim(args), size = try listing(args)
        guard let t = args["text"] as? String, !t.isEmpty else { throw Failure(message: "text is required") }
        let gone = args["gone"] as? Bool == true, exact = args["exact"] as? Bool == true
        let timeout = Double(min(max(args["timeout_ms"] as? Int ?? 10_000, 100), 120_000)) / 1000
        let before = activity(s)
        let start = Date()
        while true {
            let on = nodes(s).contains { AgentTools.matches($0.label, t, exact: exact) }
            if on != gone {
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let head = "\(ScreenNode.quote(t)) \(gone ? "gone" : "on screen") after \(ms) ms"
                guard settle else { return "\(id(s)) \(head) | \(activity(s))" }
                return answer(s, head: head, before: before, size: size)
            }
            if let stop = interrupted?() { throw stop }
            try AgentCall.current?.check("nothing was waited for further")
            AgentCall.current?.report("waiting for \(ScreenNode.quote(t)) to be \(gone ? "gone" : "on screen")")
            if Date().timeIntervalSince(start) > timeout {
                throw Failure(message: "\(ScreenNode.quote(t)) was \(gone ? "still" : "not") on screen after \(Int(timeout * 1000)) ms | \(activity(s))")
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    private func screenshot(_ args: [String: Any]) throws -> [[String: Any]] {
        let s = try sim(args)
        let area = try screenshotArea(s, args)   // where the node is now, before the picture is taken
        let cg = try capture(s)
        let annotate = args["annotate"] as? Bool == true
        if annotate { s.tree.update(nodes(s)) }
        // Most pictures an agent asks for are of one control: the whole screen at 1000 px costs far more tokens than
        // that control at device size (#194). A crop, or a picture kept in a file, comes at full size unless asked.
        let device = (width: cg.width, height: cg.height)
        let crop = area.map { $0.intersection(CGRect(x: 0, y: 0, width: device.width, height: device.height)).integral }
        if let crop, crop.isEmpty || crop.isNull { throw Failure(message: "that area is not on the screen, which is \(device.width)x\(device.height) px") }
        let picture = try crop.map { r -> CGImage in
            guard let part = cg.cropping(to: r) else { throw Failure(message: "the screenshot could not be cropped") }
            return part
        } ?? cg
        let origin = crop?.origin ?? .zero
        let maxSize = args["max_size"] as? Int ?? (crop != nil || args["out"] != nil ? 0 : 1000)
        let longest = max(picture.width, picture.height)
        let scale = maxSize > 0 && longest > maxSize ? CGFloat(maxSize) / CGFloat(longest) : 1
        let w = max(Int(CGFloat(picture.width) * scale), 1), h = max(Int(CGFloat(picture.height) * scale), 1)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure(message: "the screenshot could not be drawn") }
        ctx.interpolationQuality = .high
        ctx.draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h))
        var legend = ""
        if annotate {
            let shown = crop ?? CGRect(x: 0, y: 0, width: device.width, height: device.height)
            let marked = s.tree.nodes.filter {
                ($0.click || $0.field) && shown.intersects(CGRect(x: $0.left, y: $0.top, width: $0.right - $0.left, height: $0.bottom - $0.top))
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            for n in marked {
                // Device pixels have their origin at the top; the bitmap context's is at the bottom. A crop moves it.
                let r = CGRect(x: (CGFloat(n.left) - origin.x) * scale, y: CGFloat(h) - (CGFloat(n.bottom) - origin.y) * scale,
                               width: CGFloat(n.right - n.left) * scale, height: CGFloat(n.bottom - n.top) * scale)
                NSColor.systemPink.setStroke()
                let box = NSBezierPath(rect: r.insetBy(dx: 1, dy: 1))
                box.lineWidth = 2
                box.stroke()
                let tag = NSAttributedString(string: n.ref, attributes: [
                    .font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.white, .backgroundColor: NSColor.systemPink])
                // Above the box's corner, so the tag does not cover the node's own text; inside when there is no room.
                let above = r.maxY + tag.size().height <= CGFloat(h)
                tag.draw(at: CGPoint(x: max(r.minX, 0), y: above ? r.maxY : r.maxY - tag.size().height))
            }
            NSGraphicsContext.restoreGraphicsState()
            legend = "\n" + marked.map(\.line).joined(separator: "\n")
        }
        guard let out = ctx.makeImage(), let png = NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:]) else {
            throw Failure(message: "the screenshot could not be encoded")
        }
        return [["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"],
                ["type": "text", "text": "\(id(s)) \(w)x\(h) (device \(device.width)x\(device.height)"
                    + (crop.map { ", area \(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "") + ") | \(activity(s))\(legend)"]]
    }

    /// The simulator's screen as the engine draws it, at device size (`screenshot`, `qr`).
    func capture(_ s: Simulator) throws -> CGImage {
        let dir = Engine.shared.screenshots
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = "agent-\(UUID().uuidString).png"
        let file = dir.appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try command(s, "shot screenshots/\(name)")
        guard let cg = QRCodes.picture(file) else { throw Failure(message: "the screenshot could not be read") }
        return cg
    }

    /// The part of the screen a screenshot is asked for, in device pixels, before it is clamped to the screen: a
    /// node's bounds with padding round them, or an area given as x, y, w and h. Nil for the whole screen.
    private func screenshotArea(_ s: Simulator, _ args: [String: Any]) throws -> CGRect? {
        let region = ["x", "y", "w", "h"].filter { args[$0] != nil }
        let named = ["ref", "text"].filter { args[$0] != nil }
        guard !(named.count > 0 && !region.isEmpty), named.count < 2 else { throw Failure(message: "screenshot takes one of ref, text, or x,y,w,h") }
        if !region.isEmpty {
            guard region.count == 4 else { throw Failure(message: "an area is x, y, w and h, all four, in device pixels") }
            guard let x = args["x"] as? Int, let y = args["y"] as? Int, let w = args["w"] as? Int, let h = args["h"] as? Int else {
                throw Failure(message: "x, y, w and h are whole numbers of device pixels")
            }
            guard w > 0, h > 0 else { throw Failure(message: "an area's w and h are more than 0") }
            if args["padding"] != nil { throw Failure(message: "padding is for ref or text: an area is as given") }
            return CGRect(x: x, y: y, width: w, height: h)
        }
        if args["padding"] != nil && named.isEmpty { throw Failure(message: "padding is for ref or text") }
        let padding = args["padding"] as? Int ?? 16
        guard padding >= 0 else { throw Failure(message: "padding is 0 or more") }
        let node: ScreenNode
        if let ref = args["ref"] as? String { node = try resolve(s, ref: ref) }
        else if let text = args["text"] as? String { node = try find(s, text: text) }
        else { return nil }
        guard node.right > node.left, node.bottom > node.top else { throw Failure(message: "\(ScreenNode.quote(node.label)) has no size on screen") }
        return CGRect(x: node.left, y: node.top, width: node.right - node.left, height: node.bottom - node.top).insetBy(dx: -CGFloat(padding), dy: -CGFloat(padding))
    }

    private func compare(_ args: [String: Any]) throws -> [[String: Any]] {
        let live = running()
        func pick(_ key: String, _ fallback: Int) throws -> Simulator {
            if let want = args[key] as? String {
                guard let s = live.first(where: { id($0) == want }) else { throw Failure(message: "no running simulator \(want): call simulators") }
                return s
            }
            guard live.count > fallback else { throw Failure(message: "compare needs two running simulators: launch the other build or device first") }
            return live[fallback]
        }
        let base = try ready(pick("base", 0)), other = try ready(pick("other", 1))
        guard base !== other else { throw Failure(message: "base and other are the same simulator") }
        let (c, image) = base.compare(with: other)
        let head = "\(id(base)) vs \(id(other)): \(c.isSame ? "SAME" : "DIFFERENT") | \(c.summary)"
        var content = text(([head] + c.lines()).joined(separator: "\n"))
        if args["map"] as? Bool == true, let image, !c.cells.isEmpty, let png = ScreenComparison.map(b: image, cells: c.cells) {
            content.insert(["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"], at: 0)
        }
        return content
    }

    private func logs(_ args: [String: Any]) throws -> String {
        // Read before the log, so that a pattern that is not one leaves the lines for the next call.
        let filter: LogFilter
        do { filter = try LogFilter(args) } catch let f as LogFilter.Failure { throw Failure(message: f.message) }
        let s = try sim(args)
        guard let handle = try? FileHandle(forReadingFrom: s.log) else { return "no log" }
        defer { try? handle.close() }
        try? handle.seek(toOffset: s.logOffset)
        let data = handle.readDataToEndOfFile()
        s.logOffset += UInt64(data.count)
        let text = String(decoding: data, as: UTF8.self).split(separator: "\n")
            .filter { !$0.contains("[apksim] control ") }   // the engine's echo of each command sent to it
            .joined(separator: "\n")
        return filter.answer(text)
    }

    func tail(_ sim: Simulator, _ count: Int) -> String {
        let all = (try? String(contentsOf: sim.log, encoding: .utf8)) ?? ""
        return all.split(separator: "\n").suffix(count).joined(separator: "\n")
    }
}
