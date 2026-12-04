import AppKit

/// Several apps on one device: each runs in a simulator of its own, as an Android app has a process of its own, and
/// this is the small system between them that a device has: which app is in front, a home screen to open the others
/// from (HomeScreen.swift), and the intents one app sends another.
///
/// The engine's side is apksim's (its docs/multi-app.md, "Across apps"; `native/shell.m` is its own system, which
/// this follows). An instance is told of the other apps (`system peer APK`), which its PackageManager then shows as
/// its manifest's `<queries>` allow. An intent of its app for another's exported activity is printed for the system
/// (`[apksim] system: start ID INTENT APK`): the app it is for is opened and handed it (`system deliver TOKEN
/// INTENT`), and a result goes back the same way (`[apksim] system: result TOKEN CODE DATA`, then `system result ID
/// CODE DATA` to the app that asked). An app that leaves the front gets `home` (onPause, onStop) and draws nothing;
/// one that comes back gets `resume`, which is no launch.
///
/// From apksim 0.79.0 the apps also bind each other's services, use each other's content providers and send each
/// other broadcasts. A bind is carried the same way (`bind ID INTENT APK`, `system bind TOKEN INTENT` to the
/// service's app, its `bound TOKEN ENDPOINT HANDLE`, `system bound ID ENDPOINT HANDLE` to the client; `unbind` and
/// `unbound` likewise), a provider is asked for as a bind (`provider ID INTENT APK`), and the calls themselves go
/// straight between the two engines, not through here. A broadcast (`broadcast INTENT APK`, "-" for every other
/// running app) is handed on with `system broadcast INTENT`. An app that is bound, asked for a provider or sent an
/// explicit broadcast while it does not run is started in the background: it shows nothing.
///
/// apksim has a shell of its own for this (`apksim os`), in a window of its own. Here the apps stay simulators of
/// Greenroom's, so the log, the network pane, the inspector and every agent tool work on each of them, and the stage
/// shows the device as one tile: the app in front, or the home screen.
///
/// All of it is the main thread's.
final class SharedDevice {
    /// One of the device's apps. It has a simulator from when it is first opened until that one is closed.
    final class App {
        /// The APK it runs: a new build's once one was launched in its place (`adopt`).
        fileprivate(set) var apk: URL
        fileprivate(set) var simulator: Simulator?
        /// Its own label and launcher icon, which only its running instance can draw (`appicon`): the APK's name and
        /// no icon until it first runs, then kept in the state folder for the next time.
        fileprivate(set) var label: String
        fileprivate(set) var icon: NSImage?
        /// The icon's bytes, to tell a picture that is the app's own from one every app is given (`ownIcon`).
        fileprivate var iconBytes: Data?
        /// Whether its APK has a launcher activity, read from the file off the main thread when the device is made;
        /// nil until then, and when it cannot be told. An app without one (services, providers and receivers alone)
        /// has no screen to open: it is not on the home screen, and it is started with no activity (issue 219).
        fileprivate(set) var hasLauncher: Bool?
        var isRunning: Bool { simulator?.state == .running }
        var isAlive: Bool { simulator?.isAlive == true }

        fileprivate init(apk: URL) {
            self.apk = apk
            label = apk.deletingPathExtension().lastPathComponent
        }
    }

    /// What changed on the device that an agent driving one of its apps is told on its next answer (`news`).
    private enum Event {
        /// `app` came to the front: `by` started one of its activities, or nobody did (the home screen, a tool).
        case opened(App, by: App?)
        /// `app` is in front again: `from` answered it, was left with Back, or ended.
        case returned(App, from: App, why: String)
        /// The home screen is shown; `from` was in front.
        case home(from: App?)
        /// `app` was started in the background, for `by`'s `what` ("bound its service").
        case started(App, by: App, what: String)
    }

    /// An intent one app started for a result: who asked, under which id of its own, and the only app that may answer.
    private struct Request { let from: App; let id: String; let to: App }
    /// A service of `to` that `from` bound, or a content provider of it that `from` asked for, under `from`'s own id.
    private struct Binding { let from: App; let id: String; let to: App; let provider: Bool }

    /// Every device that several apps share, oldest first.
    private(set) static var all: [SharedDevice] = []
    /// The device a simulator is an app of.
    static func of(_ sim: Simulator) -> SharedDevice? { all.first { $0.app(of: sim) != nil } }
    /// Posted when a device's front app, its apps' simulators, labels or icons change; the object is the device.
    static let changed = Notification.Name("GreenroomSharedDeviceChanged")

    let apps: [App]
    /// The app on screen; nil while the home screen is.
    private(set) var front: App?
    /// The simulator whose tile the device is shown in while the home screen is up: the app that was in front last.
    private var anchor: Simulator
    /// The launch options the device's other apps start with, so each is the same device as the first.
    let options: [String]
    /// Starts an app's simulator behind the others (Workbench.open): nil when it could not be started.
    private let start: (URL, [String]) -> Simulator?
    /// A simulator that shares its device with nobody, whose Home was pressed: a device of its one app, for as long as
    /// its home screen shows. When the app is in front again the simulator is as it was, alone: a device kept on would
    /// put a home screen over it when it ends, where a simulator alone says why it ended.
    let alone: Bool

    private var callers: [ObjectIdentifier: App] = [:]
    private var requests: [Int: Request] = [:]
    private var binds: [Int: Binding] = [:]
    private var lastToken = 0
    /// Commands for an app whose simulator is not up yet, in their order.
    private var waiting: [ObjectIdentifier: [String]] = [:]
    /// Whether the command being sent is this device's own (`sent` then leaves it alone).
    private var own = false
    /// Counts the looks at whether an app left its last screen, so one a later input replaced is dropped.
    private var looks: [ObjectIdentifier: Int] = [:]
    private var observers: [ObjectIdentifier: NSObjectProtocol] = [:]
    private var events: [Event] = []
    /// An app whose simulator is being replaced by a new launch of it (`replacing`): its end is not the device's.
    private var replaced: App?

    /// A device of `first`, which runs, and the apps of `others`, which start when they are first opened.
    @discardableResult
    static func make(first: Simulator, others: [URL], alone: Bool = false, start: @escaping (URL, [String]) -> Simulator?) -> SharedDevice {
        of(first)?.endAlone()
        let device = SharedDevice(first: first, others: alone ? [] : others, alone: alone, start: start)
        all.append(device)
        device.changedNow()
        return device
    }

    private init(first: Simulator, others: [URL], alone: Bool, start: @escaping (URL, [String]) -> Simulator?) {
        self.alone = alone
        let mine = App(apk: first.apk)
        mine.simulator = first
        var seen = [first.apk.standardizedFileURL.path]
        var list = [mine]
        for apk in others where !seen.contains(apk.standardizedFileURL.path) {
            seen.append(apk.standardizedFileURL.path)
            list.append(App(apk: apk))
        }
        apps = list
        // One started with no activity (an app of services alone, launched with the apps that use it) has nothing to
        // show: the device shows its home screen over it, where the others are opened (issue 219).
        let screenless = first.options.contains("--no-activity")
        front = screenless ? nil : mine
        anchor = first
        // A simulator alone is started again as it was, its data and all: there is no other app to make alike.
        options = alone ? first.options : Self.deviceOptions(first.options)
        self.start = start
        for app in apps { loadKept(app) }
        // The manifests are read aside, the first app's too: it can run on an activity no launcher names (`--activity`).
        if screenless { mine.hasLauncher = false }
        for app in apps where app.hasLauncher == nil {
            let apk = app.apk
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak app] in
                let has = APKIdentity.hasLauncher(of: apk)
                DispatchQueue.main.async {
                    guard let self, let app, app.apk == apk, app.hasLauncher == nil else { return }
                    app.hasLauncher = has
                    if has == false { self.changedNow() }   // the home screen leaves it out
                }
            }
        }
        attach(mine, first)
    }

    /// The launch options that name a device's other apps to one of them (`--peer`), so its PackageManager has them
    /// from its first line; none for an engine that has no such option. Its launcher takes at most 32, each a path
    /// that ends in ".apk" as written, and refuses the whole launch for any other: one of those (Companion.APK) is
    /// told once the app runs (`system peer`, in `ready`), as every app was before.
    static func peerOptions(_ others: [URL]) -> [String] {
        Engine.shared.namesPeersAtLaunch ? peerArguments(others) : []
    }

    /// `--peer` and the path of each of `others` the engine's launcher takes, whatever the engine.
    static func peerArguments(_ others: [URL]) -> [String] {
        others.filter { $0.path.hasSuffix(".apk") }.prefix(32).flatMap { ["--peer", $0.path] }
    }

    /// The same for one of this device's apps: the others, as they are now.
    func peerOptions(for app: App) -> [String] {
        Self.peerOptions(apps.filter { $0 !== app }.map(\.apk))
    }

    /// The options one of the device's apps is launched with again (a developer hook's restart, a new build in its
    /// place): the ones it ran with, naming the other apps as they are now and not as at its launch, when it may not
    /// have been on this device yet, or `with` named others, or another app was another build (issue 219).
    func relaunchOptions(_ options: [String], for app: App) -> [String] {
        var out = Self.withoutPeers(options) + peerOptions(for: app)
        if Engine.shared.namesPeersAtLaunch, !out.contains("--no-activity"), !out.contains("--activity"), hasNoLauncher(app) { out.append("--no-activity") }
        return out
    }

    /// Launch options less the device apps they name (`--peer`), for a simulator on no device: a copy beside one of a
    /// device's apps, or one started again on its own, would see apps whose binds and intents nothing carries.
    static func withoutPeers(_ options: [String]) -> [String] {
        var out: [String] = [], rest = ArraySlice(options)
        while let o = rest.popFirst() { if o == "--peer" { _ = rest.popFirst() } else { out.append(o) } }
        return out
    }

    /// The APKs to run as one device's apps, the first that has a launcher activity first: the device's first app runs
    /// under its home screen from the start, and one with no screen could not start there. Nil when none has one.
    /// Reads the APKs: not on the main thread.
    static func screenFirst(_ apks: [URL]) -> [URL]? {
        guard let i = apks.firstIndex(where: { APKIdentity.hasLauncher(of: $0) != false }) else { return nil }
        var out = apks
        out.insert(out.remove(at: i), at: 0)
        return out
    }

    /// Whether an app has no launcher activity. Read here, once, when it was not yet read aside: an app is started a
    /// moment after its device is made only by another app that binds it in its first line.
    func hasNoLauncher(_ app: App) -> Bool {
        if app.hasLauncher == nil { app.hasLauncher = APKIdentity.hasLauncher(of: app.apk) }
        return app.hasLauncher == false
    }

    /// Of a simulator's launch options, the ones that make the device what it is: the others (its data, its recorder,
    /// its network rules) are the first app's own.
    static func deviceOptions(_ options: [String]) -> [String] {
        let kept: Set<String> = ["--device", "--fold", "--skin", "--appearance", "--locale", "--timezone", "--font-scale", "--audio"]
        var out: [String] = []
        var i = 0
        while i < options.count {
            if kept.contains(options[i]), i + 1 < options.count { out += [options[i], options[i + 1]]; i += 2 } else { i += 1 }
        }
        return out
    }

    // MARK: What is shown

    /// The simulator whose tile shows the device: the app in front, or under the home screen the one that was.
    var shown: Simulator { front?.simulator ?? anchor }
    var showsHome: Bool { front == nil }
    func app(of sim: Simulator) -> App? { apps.first { $0.simulator === sim } }
    /// The simulators of its apps that have one, in the apps' order.
    var simulators: [Simulator] { apps.compactMap(\.simulator) }

    /// An app by what an agent or a person calls it: its label, its APK's name with or without `.apk`, or its package,
    /// which only an app that has started says here (the agents' `apps` reads the others' from their APKs).
    func app(named name: String) -> App? {
        let want = name.lowercased()
        return apps.first { $0.label.lowercased() == want }
            ?? apps.first { $0.apk.lastPathComponent.lowercased() == want || $0.apk.deletingPathExtension().lastPathComponent.lowercased() == want }
            ?? apps.first { $0.simulator?.package?.lowercased() == want }
    }

    // MARK: Front and back

    /// Brings an app to the front, starting it when it does not run. Says whether it is there, or on its way.
    @discardableResult
    func open(_ app: App) -> Bool { bring(app, by: nil) }

    /// Brings an app to the front as `open` does when it has something to show there. An app with no launcher activity
    /// has only an activity another app's intent gave it, and its engine is asked whether it still has one: while it
    /// has none, the device stays as it is and `nothing` is called (main thread, a moment later). In front, it was a
    /// screen that never draws over the app that was there (issue 219).
    func openIfShown(_ app: App, nothing: @escaping () -> Void) {
        guard !alone, hasNoLauncher(app) else { open(app); return }
        guard let sim = app.simulator, sim.state == .running else { nothing(); return }
        own = true
        sim.send("activity") { [weak self, weak app] answer in
            guard let self, let app else { return }
            let now = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if now.isEmpty || now == "none" || now.hasPrefix("error") { nothing() } else if self.front !== app { self.open(app) }
        }
        own = false
    }

    /// Starts an app where it is not in front, as a bind of its service does: for an app with no launcher activity,
    /// which has no screen to bring there. Says whether it runs, or is on its way.
    @discardableResult
    func startBehind(_ app: App) -> Bool {
        guard launch(app) else { return false }
        changedNow()
        return true
    }

    /// Starts an app's simulator when it has none that runs or is on its way. It is not brought to the front by this:
    /// once it is up it is sent `home` unless it is the front app by then (`ready`).
    private func launch(_ app: App) -> Bool {
        if app.isAlive { return true }
        let old = app.simulator
        // The other apps are named at the launch, and an app with no launcher activity starts with none: the engine
        // refused to start one otherwise (issue 219).
        var options = options + peerOptions(for: app)
        if Engine.shared.namesPeersAtLaunch, hasNoLauncher(app) { options.append("--no-activity") }
        guard let sim = start(app.apk, options) else { return false }
        app.simulator = sim
        if let old {   // one that ended: the new one takes its place in the list, and its tile
            detach(old)
            if anchor === old { anchor = sim }
            Engine.shared.replace(old, with: sim)
        }
        attach(app, sim)
        return true
    }

    private func bring(_ app: App, by caller: App?) -> Bool {
        guard launch(app), let sim = app.simulator else { return false }
        // Opened from the home screen or by a tool, it is nobody's to come back to: Back on its last screen goes home.
        if caller == nil { callers[ObjectIdentifier(app)] = nil }
        let was = front
        front = app
        anchor = sim
        if was !== app, let old = was?.simulator, old.state == .running { send(old, "home") }
        if sim.state == .running, was !== app {
            send(sim, "resume")
            // It is in front from now: the tile would show the cover of an app in the background (SystemBars) for the
            // tenth of a second until the bars are next asked for, under where the home screen just was.
            if var bars = sim.bars, bars.background { bars.background = false; sim.bars = bars }
        }
        if was !== app { note(.opened(app, by: caller)) }
        if alone { dissolve() } else { changedNow() }
        return true
    }

    /// The device of a simulator alone ends, and the simulator is alone again: its app is back in front.
    private func dissolve() {
        Self.all.removeAll { $0 === self }
        for sim in simulators { detach(sim) }
        changedNow()
    }

    /// Ends the device of a simulator alone whatever it shows, the app brought back from under its home screen: the
    /// simulator is about to share a device with other apps.
    func endAlone() {
        guard alone else { return }
        if front == nil, let sim = apps.first?.simulator, sim.state == .running { send(sim, "resume") }
        dissolve()
    }

    /// Shows the home screen: the app in front goes to the background, as it does on a device.
    func home() {
        guard let app = front else { return }
        if let sim = app.simulator, sim.state == .running { send(sim, "home") }
        front = nil
        note(.home(from: app))
        changedNow()
    }

    /// Back, as the person presses it: the front app's, and nothing on the home screen.
    func back() {
        guard let sim = front?.simulator, sim.state == .running else { return }
        sim.send("back")   // seen by `sent`, which looks whether the app left its last screen
    }

    /// The front app is no longer on screen (it left its last screen, or it ended): the app that started it comes back,
    /// or the home screen.
    private func left(_ app: App, why: String) {
        guard front === app else { return }
        let caller = callers.removeValue(forKey: ObjectIdentifier(app))
        if let caller, caller !== app, caller.isAlive, let sim = caller.simulator {
            front = caller
            anchor = sim
            if sim.state == .running { send(sim, "resume") }
            note(.returned(caller, from: app, why: why))
        } else {
            front = nil
            // The tile stays a running app's where there is one: an ended simulator's goes when it is closed.
            if !app.isAlive, let other = aliveWithScreen?.simulator { anchor = other }
            note(.home(from: app))
        }
        changedNow()
    }

    /// An app that runs, one with a launcher activity first: under the home screen the tile, and the choice of the
    /// person and of agents, are its. An app with none has nothing on its screen (issue 219).
    private var aliveWithScreen: App? { apps.first { $0.isAlive && $0.hasLauncher != false } ?? apps.first { $0.isAlive } }

    // MARK: An app's simulator

    private func attach(_ app: App, _ sim: Simulator) {
        sim.onSystem = { [weak self, weak app] line in
            guard let self, let app, app.simulator != nil else { return }
            self.system(line, from: app)
        }
        sim.onSent = { [weak self, weak app, weak sim] command in
            guard let self, let app, let sim, app.simulator === sim, !self.own else { return }
            self.sent(command, to: app)
        }
        observers[ObjectIdentifier(sim)] = NotificationCenter.default.addObserver(forName: Simulator.stateChanged, object: sim, queue: nil) { [weak self, weak app, weak sim] _ in
            guard let self, let app, let sim, app.simulator === sim else { return }
            switch sim.state {
            case .running: self.ready(app)
            case .ended: self.ended(app)
            case .restarting: self.dropBinds(of: app)   // a new process: its binders went with the old one
            default: break
            }
            self.changedNow()
        }
        if sim.state == .running { ready(app) }
    }

    private func detach(_ sim: Simulator) {
        sim.onSystem = nil
        sim.onSent = nil
        if let o = observers.removeValue(forKey: ObjectIdentifier(sim)) { NotificationCenter.default.removeObserver(o) }
        looks[ObjectIdentifier(sim)] = nil
    }

    /// The app's engine answers (at its start, and again each time the app restarts its own process, which is a new
    /// engine that knows nothing of the others): it is told of the other apps, given what waited for it, and put where
    /// the device has it.
    private func ready(_ app: App) {
        guard let sim = app.simulator else { return }
        if Engine.shared.passesIntents { for other in apps where other !== app { send(sim, "system peer " + other.apk.path) } }
        for command in waiting.removeValue(forKey: ObjectIdentifier(app)) ?? [] { send(sim, command) }
        if front !== app { send(sim, "home") }   // left, or never in front, before it was up
        readIcon(app)
    }

    /// The app's simulator ended: what it was asked is answered cancelled, as a device answers for an app that died,
    /// and the device shows what was under it.
    private func ended(_ app: App) {
        for (token, r) in requests where r.to === app || r.from === app {
            requests[token] = nil
            if r.to === app, let asker = r.from.simulator, asker.state == .running { send(asker, "system result \(r.id) 0 -") }
        }
        waiting[ObjectIdentifier(app)] = nil
        dropBinds(of: app)
        if replaced !== app { left(app, why: "ended") }
    }

    /// A simulator of the device was closed (Engine.close). The device goes with its last one.
    static func closed(_ sim: Simulator) {
        guard let device = of(sim), let app = device.app(of: sim) else { return }
        device.detach(sim)
        device.ended(app)
        app.simulator = nil
        if device.replaced === app { return }
        let left = device.simulators
        if left.isEmpty {
            all.removeAll { $0 === device }
        } else if device.anchor === sim {
            device.anchor = device.front?.simulator ?? device.aliveWithScreen?.simulator ?? left[0]
        }
        device.changedNow()
    }

    /// A relaunch put `new` where `old` stood (Engine.replace: a developer hook's restart, a launch option added): the
    /// app `old` was is `new` now, in front if it was.
    static func replaced(_ old: Simulator, with new: Simulator) {
        guard let device = of(old), let app = device.app(of: old) else { return }
        device.detach(old)
        app.simulator = new
        if device.anchor === old { device.anchor = new }
        device.attach(app, new)
        device.changedNow()
    }

    /// Closes the device: every app's simulator.
    func close() {
        Self.all.removeAll { $0 === self }
        for sim in simulators {
            detach(sim)
            Engine.shared.close(sim)
        }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// A new launch of an app takes its old simulator's place (an agent's `launch` of a new build): between `replacing`
    /// and `adopt` the old one's end is not the app's.
    func replacing(_ app: App) { replaced = app }

    func adopt(_ sim: Simulator?, for app: App) {
        replaced = nil
        guard let sim else {   // the new launch failed: the app is as if closed
            if simulators.isEmpty { Self.all.removeAll { $0 === self } }
            changedNow()
            return
        }
        let wasFront = front === app || front == nil && simulators.isEmpty
        app.simulator = sim
        if app.apk.standardizedFileURL.path != sim.apk.standardizedFileURL.path {
            // Another file than the build before: the other apps know this one by its APK, and are told again.
            app.apk = sim.apk
            for other in apps where other !== app { if let s = other.simulator, s.state == .running { send(s, "system peer " + sim.apk.path) } }
        }
        attach(app, sim)
        if wasFront || !anchor.isAlive { anchor = sim }
        if wasFront { front = app }
        changedNow()
    }

    // MARK: Between the apps

    /// A line an app's engine printed for the system. Its words are the app's to choose (an app can print the line
    /// itself), and they go into a command for another app's engine: an id is digits and an intent base64, or the line
    /// is dropped.
    private func system(_ line: String, from app: App) {
        let w = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard let sim = app.simulator else { return }
        if binding(w, from: app) { return }
        if w.first == "broadcast" {
            // `broadcast INTENT APK`: the APK is the rest of the line, as a path can have spaces.
            let b = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard b.count == 3, Self.isBase64(b[1]) else { return }
            let command = "system broadcast \(b[1])"
            if b[2] == "-" {
                // An implicit broadcast reaches the receivers of processes that run, as on a device: nothing is started.
                for other in apps where other !== app { if other.isRunning, let s = other.simulator { send(s, command) } }
            } else if let to = other(than: app, at: b[2]) {
                hand(command, to: to, startedBy: app, for: "sent it a broadcast")
            }
            return
        }
        if w.count == 4, w[0] == "start", Self.isNumber(w[1]), Self.isBase64(w[2]) {
            guard let to = other(than: app, at: w[3]) else {
                if w[1] != "0" { send(sim, "system result \(w[1]) 0 -") }   // RESULT_CANCELED: no such app here
                return
            }
            var token = 0
            if w[1] != "0" {
                lastToken += 1
                token = lastToken
                requests[token] = Request(from: app, id: w[1], to: to)
            }
            let command = "system deliver \(token) \(w[2])"
            if to.isRunning, let s = to.simulator { send(s, command) } else { waiting[ObjectIdentifier(to), default: []].append(command) }
            callers[ObjectIdentifier(to)] = app
            if !bring(to, by: app), token != 0 {   // it could not be started
                requests[token] = nil
                send(sim, "system result \(w[1]) 0 -")
            }
        } else if w.count == 4, w[0] == "result", let token = Int(w[1]), Int(w[2]) != nil, w[3] == "-" || Self.isBase64(w[3]) {
            guard let r = requests[token], r.to === app else { return }   // not a request this app was given
            requests[token] = nil
            if let asker = r.from.simulator, asker.state == .running { send(asker, "system result \(r.id) \(w[2]) \(w[3])") }
            // The activity that answered has finished: the app that asked comes back, as in its task on a device.
            if front === app, callers[ObjectIdentifier(app)] === r.from { left(app, why: "answered") }
        }
    }

    /// The app, other than `app`, that runs the APK at `path` (as an engine names another app: by the path it was
    /// told in `system peer`).
    private func other(than app: App, at path: String) -> App? {
        let want = URL(fileURLWithPath: path).standardizedFileURL.path
        return apps.first { $0 !== app && $0.apk.standardizedFileURL.path == want }
    }

    /// Gives a command to an app's engine: now when it runs, else once it is up, starting it in the background when
    /// it has no simulator (a device starts a process for a bind, a provider or an explicit broadcast and shows
    /// nothing). Says whether it will get there.
    @discardableResult
    private func hand(_ command: String, to: App, startedBy app: App, for what: String) -> Bool {
        if to.isRunning, let s = to.simulator { send(s, command); return true }
        waiting[ObjectIdentifier(to), default: []].append(command)
        if to.isAlive { return true }
        guard launch(to) else {
            waiting[ObjectIdentifier(to)]?.removeAll { $0 == command }
            return false
        }
        note(.started(to, by: app, what: what))
        changedNow()
        return true
    }

    /// Lines about a binding to another app's service, or a content provider of another app asked for as one:
    /// `bind|provider ID INTENT APK` from the client and `unbind ID` when it lets go; `bound TOKEN ENDPOINT HANDLE`
    /// from the service's app once its service is bound, and `unbound TOKEN` when it went. Says whether the line was
    /// one of these. What an app chose goes into a command for another's engine only as digits, base64 or an
    /// endpoint's own letters.
    private func binding(_ w: [String], from app: App) -> Bool {
        guard let verb = w.first, ["bind", "provider", "unbind", "bound", "unbound"].contains(verb) else { return false }
        let provider = verb == "provider"
        if verb == "bind" || provider {
            guard w.count == 4, Self.isNumber(w[1]), Self.isBase64(w[2]) else { return true }
            guard let to = other(than: app, at: w[3]) else {
                tell(app, "system unbound \(w[1])", aside: provider)
                return true
            }
            lastToken += 1
            let token = lastToken
            binds[token] = Binding(from: app, id: w[1], to: to, provider: provider)
            if !hand("system bind \(token) \(w[2])", to: to, startedBy: app, for: provider ? "asked for its content provider" : "bound its service") {
                binds[token] = nil
                tell(app, "system unbound \(w[1])", aside: provider)
            }
        } else if verb == "unbind" {
            guard w.count == 2 else { return true }
            for (token, b) in binds where b.from === app && b.id == w[1] { unbind(token) }
        } else {
            guard w.count == (verb == "bound" ? 4 : 2), let token = Int(w[1]), let b = binds[token], b.to === app else { return true }   // not a binding this app was asked for
            if verb == "bound" {
                guard Self.isEndpoint(w[2]), Self.isEndpoint(w[3]) else { return true }
                tell(b.from, "system bound \(b.id) \(w[2]) \(w[3])", aside: b.provider)
            } else {
                tell(b.from, "system unbound \(b.id)", aside: b.provider)
                binds[token] = nil
            }
        }
        return true
    }

    /// A command for an app's engine: on the connection its input goes on, or `aside` on one of its own. A thread of
    /// an app that asks for a provider waits for the answer, and it can be its main thread: on the connection with the
    /// input, a command still waiting for that thread would hold the answer up, and the app would never go on.
    private func tell(_ app: App, _ command: String, aside: Bool) {
        guard let sim = app.simulator, sim.state == .running else { return }
        guard aside else { send(sim, command); return }
        DispatchQueue.global(qos: .userInitiated).async { _ = sim.sendAside(command, timeout: 5) }
    }

    /// Ends a binding in the service's app: `system unbind` when it is up, else the `system bind` still waiting for it
    /// is dropped (sent later, it would bind a service nobody holds for as long as that app runs).
    private func unbind(_ token: Int) {
        guard let b = binds.removeValue(forKey: token) else { return }
        if b.to.isRunning, let s = b.to.simulator {
            send(s, "system unbind \(token)")
        } else {
            waiting[ObjectIdentifier(b.to)]?.removeAll { $0.hasPrefix("system bind \(token) ") }
        }
    }

    /// An app's process went (it ended, or restarted itself): the services it bound are unbound in their apps, and the
    /// clients of its own are told they went.
    private func dropBinds(of app: App) {
        for (token, b) in binds {
            if b.from === app {
                unbind(token)
            } else if b.to === app {
                tell(b.from, "system unbound \(b.id)", aside: b.provider)
                binds[token] = nil
            }
        }
    }

    static func isNumber(_ s: String) -> Bool { !s.isEmpty && s.count <= 18 && s.allSatisfy { $0.isASCII && $0.isNumber } }
    /// A binder's endpoint ("PORT:KEY") or its handle, as an engine prints them: letters, digits and a few signs.
    static func isEndpoint(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 200 && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 58) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 43 || $0 == 47 || $0 == 61 || $0 == 45 || $0 == 95 || $0 == 46 }
    }
    static func isBase64(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 43 || $0 == 47 || $0 == 61 || $0 == 45 || $0 == 95 }
    }

    /// A command somebody else sent one of the apps: the person's Home or Back, a touch, an agent's `set` or `tap`.
    private func sent(_ command: String, to app: App) {
        let word = command.prefix { $0 != " " }
        switch word {
        case "home":
            if front === app {
                front = nil
                note(.home(from: app))
                changedNow()
            }
        case "resume":
            // One with no launcher activity that shows none has nothing to bring to the front (an agent's `set` with
            // `resume` on it): the device stays as it is, and its engine has no activity to resume.
            if front !== app { openIfShown(app) {} }
        case "back", "key", "tap", "swipe", "click", "open":
            look(app)
        case "backgesture":
            if command == "backgesture commit" { look(app) }   // a predictive back swipe's Back
        case "touch":
            if command.hasPrefix("touch up") { look(app) }
        default: break
        }
    }

    /// Whether the front app left its last screen, asked a few times after an input that could have done it: an app
    /// takes its Back a few to tens of milliseconds, and says so only when asked (`sysbars` answers `hidden=home`).
    /// An app with no launcher activity is asked for its activity as well: its engine says `hidden=home` only of Back
    /// on a launcher activity, and Back on the one another app's intent gave it left the device showing a screen that
    /// no longer draws, with nothing to take Back or a touch (issue 219).
    private func look(_ app: App) {
        guard front === app, let sim = app.simulator else { return }
        let key = ObjectIdentifier(sim)
        let mine = (looks[key] ?? 0) + 1
        looks[key] = mine
        for delay in [0.08, 0.3, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak app, weak sim] in
                guard let self, let app, let sim, self.looks[key] == mine, self.front === app, app.simulator === sim, sim.state == .running else { return }
                self.own = true
                sim.send("sysbars") { [weak self, weak app, weak sim] answer in
                    guard let self, let app, self.looks[key] == mine, self.front === app else { return }
                    if answer.contains("hidden=home") { self.leftAfterLook(app, key, mine); return }
                    guard app.hasLauncher == false, let sim, app.simulator === sim, sim.state == .running else { return }
                    self.own = true
                    sim.send("activity") { [weak self, weak app] now in
                        guard let self, let app, self.looks[key] == mine, self.front === app,
                              now.trimmingCharacters(in: .whitespacesAndNewlines) == "none" else { return }
                        self.leftAfterLook(app, key, mine)
                    }
                    self.own = false
                }
                self.own = false
            }
        }
    }

    private func leftAfterLook(_ app: App, _ key: ObjectIdentifier, _ mine: Int) {
        looks[key] = mine + 1   // the looks still to come have their answer
        left(app, why: "left with Back")
    }

    private func send(_ sim: Simulator, _ command: String) {
        own = true
        sim.send(command)
        own = false
    }

    private func changedNow() { NotificationCenter.default.post(name: Self.changed, object: self) }

    // MARK: For agents

    private func note(_ event: Event) {
        events.append(event)
        if events.count > 12 { events.removeFirst(events.count - 12) }
    }

    /// What happened on the device since this was last asked, a line each, with every app named as `name` has its
    /// simulator: said once, on an agent's next answer about one of its apps.
    func news(name: (Simulator) -> String) -> [String] {
        defer { events = [] }
        func said(_ app: App) -> String { app.simulator.map { "\(app.label) (\(name($0)))" } ?? app.label }
        return events.map { event in
            switch event {
            case .opened(let app, let by?):
                return "\(said(app)) is in front on this device now: \(said(by)) started one of its activities and waits in the background"
            case .opened(let app, nil):
                return "\(said(app)) is in front on this device now"
            case .returned(let app, let from, let why):
                return "\(said(app)) is in front again: \(said(from)) \(why == "answered" ? "answered and went to the background" : why == "ended" ? "ended" : "was \(why)")"
            case .home(let from?):
                return "the device shows its home screen: \(said(from)) \(from.isAlive ? "is in the background" : "ended")"
                    + (alone && from.isAlive ? " (set with resume brings it to the front)" : "")
            case .home(nil):
                return "the device shows its home screen"
            case .started(let app, let by, let what):
                return "\(said(app)) was started in the background on this device: \(said(by)) \(what)"
            }
        }
    }

    /// Nothing of what happened so far is news: the answer being written says it itself.
    func forgetNews() { events = [] }

    // MARK: Labels and icons

    /// The app's icon, when it is its own. An engine can draw the same stand-in for every app (0.78.0's `appicon`
    /// asked a PackageManager that knew no app's real one), and a picture two different apps share tells neither from
    /// the other: the home screen then shows each app's initial, in a colour of its own.
    func ownIcon(_ app: App) -> NSImage? {
        guard let bytes = app.iconBytes, !apps.contains(where: { $0 !== app && $0.iconBytes == bytes }) else { return nil }
        return app.icon
    }

    private static var kept: URL { Engine.shared.engineState.appendingPathComponent("cache/home", isDirectory: true) }

    /// The file an app's icon is kept in: named by its APK's path, so two builds of an app keep one each.
    private static func iconFile(_ app: App) -> URL {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325   // FNV-1a
        for byte in app.apk.standardizedFileURL.path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return kept.appendingPathComponent(String(hash, radix: 16) + ".png")
    }

    /// The label and icon kept from an earlier run, unless the APK is newer than they are.
    private func loadKept(_ app: App) {
        let file = Self.iconFile(app), fm = FileManager.default
        guard let made = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
              let built = (try? fm.attributesOfItem(atPath: app.apk.path))?[.modificationDate] as? Date, made >= built else { return }
        if let label = try? String(contentsOf: file.appendingPathExtension("label"), encoding: .utf8), !label.isEmpty { app.label = label }
        DispatchQueue.global(qos: .utility).async { [weak self, weak app] in
            let bytes = try? Data(contentsOf: file), image = bytes.flatMap { NSImage(data: $0) }
            DispatchQueue.main.async {
                guard let self, let app, let image, app.icon == nil else { return }
                app.icon = image
                app.iconBytes = bytes
                self.changedNow()
            }
        }
    }

    /// Asks the running app for its launcher icon and label, once a run.
    private func readIcon(_ app: App) {
        guard let sim = app.simulator else { return }
        let file = Self.iconFile(app)
        try? FileManager.default.createDirectory(at: Self.kept, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        own = true
        sim.send("appicon \(file.path) 192") { [weak self, weak app] answer in
            guard answer.hasPrefix("ok") else { return }
            let label = answer.dropFirst(2).trimmingCharacters(in: .whitespaces)
            DispatchQueue.global(qos: .utility).async {
                if !label.isEmpty { try? label.write(to: file.appendingPathExtension("label"), atomically: true, encoding: .utf8) }
                let bytes = try? Data(contentsOf: file), image = bytes.flatMap { NSImage(data: $0) }
                DispatchQueue.main.async {
                    guard let self, let app else { return }
                    if !label.isEmpty { app.label = label }
                    if let image { app.icon = image; app.iconBytes = bytes }
                    self.changedNow()
                }
            }
        }
        own = false
    }
}
