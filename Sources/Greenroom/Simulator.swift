import AVFoundation
import Foundation

/// One running APK: the engine process (headless), its control channel and its screen stream.
/// The picture is shown by whoever sets `onSample`; input goes back through `control`.
final class Simulator {
    /// What the engine does with the app's sound: played, decoded but silent, or not decoded at all (a launch option,
    /// which nothing changes while it runs). Named as `--audio` takes it and as the `audio` command answers it.
    enum Audio: String {
        case on, mute, off

        /// The engine's answer to `audio` or `audio on|mute` (`audio mute`); nil when it is an error.
        init?(answer: String) {
            let words = answer.split(whereSeparator: \.isWhitespace)
            guard words.count == 2, words[0] == "audio" else { return nil }
            self.init(rawValue: String(words[1]))
        }
    }

    enum State: Equatable {
        case starting
        case running
        /// The app restarts its own process: the engine has ended, and its next launch of the app has not answered yet.
        case restarting
        case ended(Int32)

        /// On its way: not running yet, or not again yet.
        var isComing: Bool { self == .starting || self == .restarting }
    }

    let apk: URL
    let log: URL
    /// A number of its own, never given again. An ObjectIdentifier is an address, which a simulator opened later can
    /// get once a closed one is gone: panes kept by it gave the new simulator the old one's Offline or dark mode.
    let serial = Simulator.nextSerial()
    private static let serialLock = NSLock()
    private static var lastSerial = 0
    private static func nextSerial() -> Int { serialLock.lock(); defer { serialLock.unlock() }; lastSerial += 1; return lastSerial }
    private(set) var state: State = .starting { didSet { if state != oldValue { onState?(state); NotificationCenter.default.post(name: Self.stateChanged, object: self) } } }
    private(set) var control: ControlChannel?
    /// The picture's size, set on the frame reader's thread when a frame of another size arrives.
    private(set) var deviceSize: CGSize {
        get { lock.lock(); defer { lock.unlock() }; return size }
        set { lock.lock(); size = newValue; lock.unlock() }
    }
    private var size = CGSize.zero
    /// The device it runs as: what its launch names, then what the engine says (main thread only).
    private var device = "phone"
    /// The shape the device is drawn in (main thread only).
    var shape: DeviceShape { DeviceShape(device: device, pictured: deviceSize) }
    /// The frames decoded so far, counted on the frame reader's thread.
    var framesShown: Int { lock.lock(); defer { lock.unlock() }; return shown }
    private var shown = 0

    /// Each decodable frame, on the frame reader's thread.
    var onSample: ((CMSampleBuffer) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return listener }
        set { lock.lock(); listener = newValue; lock.unlock() }
    }
    private var listener: ((CMSampleBuffer) -> Void)?
    /// A second listener for each decodable frame (the Recorder's), on the frame reader's thread; nil unless recording.
    var sampleTap: ((CMSampleBuffer) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return tap }
        set { lock.lock(); tap = newValue; lock.unlock() }
    }
    private var tap: ((CMSampleBuffer) -> Void)?
    /// Guards what the frame reader's thread, the reader of the engine's output and agents' calls share with the main
    /// thread: the picture's size, the count of frames, both listeners, the screen stream, the control port and the
    /// log's offset.
    private let lock = NSLock()
    /// Guards the engine's output on its way in: the log file from when it is opened to when it is closed, and the
    /// text kept between two reads (`pendingOutput`). The reader of the output and the engine's exit
    /// are two threads, and writing to a file handle the other has closed raises an exception that ends the app.
    /// A lock of its own: this one is held across a write to the disk, and the main thread takes `lock` to draw.
    private let outputLock = NSLock()
    /// Posted (main thread) when `state` changes; the object is the simulator.
    static let stateChanged = Notification.Name("GreenroomSimulatorStateChanged")
    /// Called on the main thread.
    var onState: ((State) -> Void)?
    /// The permissions the app is waiting to be answered on (short names, ACCESS_FINE_LOCATION), or none. The engine
    /// runs headless, so its own prompt never shows: Greenroom asks instead (Workbench), and `permission allow|deny` answers.
    private(set) var permissionRequest: [String]? {
        didSet { if permissionRequest != oldValue { NotificationCenter.default.post(name: Self.permissionChanged, object: self) } }
    }
    /// Posted (main thread) when `permissionRequest` changes; the object is the simulator.
    static let permissionChanged = Notification.Name("GreenroomSimulatorPermissionChanged")
    /// The package its APK names, read once off the main thread as it starts (set on the main thread); nil until then, and when it can't be read.
    private(set) var package: String? {
        didSet { NotificationCenter.default.post(name: Self.packageRead, object: self) }
    }
    /// Posted (main thread) when `package` is known; the object is the simulator.
    static let packageRead = Notification.Name("GreenroomSimulatorPackageRead")
    /// Its sound, as the engine last said (main thread only); nil until it has been asked, and when the engine has no
    /// such command. A launch's `--audio`, the person's button and an agent's `set audio` all end here.
    private(set) var audio: Audio?
    /// Posted (main thread) when `audio` is known, and after every command that sets it, also one that was refused (a
    /// control that already shows the new state then goes back to this one); the object is the simulator.
    static let audioChanged = Notification.Name("GreenroomSimulatorAudioChanged")
    /// The device skin currently applied to this simulator (main thread only); nil for none.
    private(set) var activeSkin: String? {
        didSet { if activeSkin != oldValue { NotificationCenter.default.post(name: Self.skinChanged, object: self) } }
    }
    /// Posted (main thread) when `activeSkin` changes; the object is the simulator.
    static let skinChanged = Notification.Name("GreenroomSimulatorSkinChanged")
    /// Whether the engine said the app needs `--move-shared-data` (a 4 KB-aligned native library whose writable data
    /// shares a 16 KB page with its code): set before the process ends, so the exit handler can relaunch with it.
    private(set) var asksToMoveSharedData = false
    /// Every input a person makes on this simulator, as it is sent ("Sign In Once" records it).
    var onPerform: ((SimulatorInput) -> Void)?
    /// What the engine prints for the system of a device several apps share, less its mark (`start ID INTENT APK`, an
    /// intent of the app's for another app; `result TOKEN CODE DATA`, its answer to one handed to it): SharedDevice
    /// passes it on. Main thread, in the order printed. What was printed before anything listened is handed over when
    /// something does: an app launched with the other apps named (`--peer`) can bind one's service in its first
    /// line, before the device that carries the bind is made of its simulator (issue 219).
    var onSystem: ((String) -> Void)? {
        // In its turn, not inside the assignment: the device is not whole yet while it attaches itself.
        didSet { if onSystem != nil, !unheard.isEmpty { DispatchQueue.main.async { [weak self] in self?.hearUnheard() } } }
    }
    /// System lines printed before anything listened (main thread). Kept only for a simulator launched with the other
    /// apps named: an app alone prints none, and lines one kept after it left a device would reach the next it joins.
    private var unheard: [String] = []

    /// Hands what was printed before anything listened to what listens now, ahead of every later line. A line read
    /// while the device was being made is queued on the main thread before the hand-over that `onSystem` queues, and
    /// came first: an `unbind` before its `bind`. A line at a time, as the listener can go meanwhile.
    private func hearUnheard() {
        while !unheard.isEmpty, let heard = onSystem { heard(unheard.removeFirst()) }
    }
    /// Each command as it is sent to the engine (main thread): a device several apps share follows by it which of them
    /// went to the background, came back, or may have left its last screen.
    var onSent: ((String) -> Void)?
    /// What an agent is pointing out on this screen for the person (main thread only); nil until one first does.
    var highlights: Highlights?
    var onSize: ((CGSize) -> Void)?
    /// Its system bars, and whether its app went to the background, as the engine last said (`sysbars`, SystemBars.swift).
    /// Main thread only; nil until asked, and from an engine that has no such command.
    var bars: SystemBars? { didSet { if bars != oldValue { onBars?(bars) } } }
    /// Called on the main thread when `bars` changes.
    var onBars: ((SystemBars?) -> Void)?
    /// The series of looks at the bars under way (SystemBars.swift): a newer command's series ends the one before.
    var barsLook = 0
    /// The notifications its app has posted and may show, newest first, as the engine last said (`notifications shell`,
    /// DeviceNotifications.swift). Main thread only; empty from an engine before 0.80.0.
    var notifications: [DeviceNotification] = []
    /// The reads of the notifications started: only the newest one's answer is taken.
    var notificationsRead = 0
    /// Whether it has read them once: those there at the first read are not new, and pop up nothing.
    var notificationsKnown = false
    /// The quick settings' Do Not Disturb: a new notification does not pop up over the screen. Greenroom's own, as the
    /// system's is a phone's: the app is not told.
    var doNotDisturb = false
    /// A predictive back swipe on its view that the engine took (`backgesture start` answered): the person's Back that
    /// ends it is `backgesture commit` (SimulatorView, `perform`).
    var backSwipeOpen = false

    private let process = Process()
    // An app that restarts its own process (a developer screen that switches a feature flag or the backend) is launched
    // again by the engine (0.73.0 on), behind the same `process`, on the same data and with the same options and token.
    // The engine itself is a new one: every connection ends, the control port is named again, and what was set over
    // the old connections is gone. `--no-relaunch-on-exit` among the options: such an app ends its simulator instead.

    /// Which of its engines runs: 0, and one more for each restart. A connection belongs to one of them. `lock`.
    private var generation = 0
    /// The generation of the channels this holds (main thread only).
    private var connected = 0
    /// How often the app has restarted its own process, the last one, how many of them an agent was told of, and for how
    /// many the new app was waited for, to come to rest. Main thread only.
    private(set) var restarts = 0
    private(set) var lastRestart: Date?
    var restartsTold = 0
    private var restartsSettled = 0
    /// How long the engine may take from the app's end until it answers again. The test app takes a second; the engine
    /// itself waits up to 10 s for the old one to let go of the data.
    static let restartLimit: TimeInterval = 60
    /// Told by the engine that it was not launched again, or not in time: why it ended (main thread only).
    private(set) var endReason: String?
    /// It was told to quit: an engine that comes back after that is told again (main thread only).
    private var quitting = false
    /// The adb port the engine named, with `--adb` (main thread only). A restart takes another with `--adb auto`.
    private(set) var adbPort: Int? { didSet { if let adbPort { onADB?(adbPort) } } }
    /// Called on the main thread when the engine names its adb port.
    var onADB: ((Int) -> Void)?
    /// The engine's line about the data folder it took, `[apksim] data slot PATH pid N`: nil until it is printed. A
    /// restart's engine prints its own, which names another process; `lastSlotLine` is the one before meanwhile.
    var slotLine: String? { lock.lock(); defer { lock.unlock() }; return slotSaid }
    var lastSlotLine: String? { lock.lock(); defer { lock.unlock() }; return slotSaid ?? slotSaidBefore }
    private var slotSaid: String?, slotSaidBefore: String?

    /// The screen stream, set on the main thread once it is connected. `requestKeyframe` reads it wherever a viewer
    /// finds its decoder lost: on the frame reader's thread, or the one a renderer's notice is posted on (SimulatorView).
    private var frames: FrameChannel? {
        get { lock.lock(); defer { lock.unlock() }; return stream }
        set { lock.lock(); stream = newValue; lock.unlock() }
    }
    private var stream: FrameChannel?
    /// The log file while it can be written: nil before the engine starts, and again once it has exited.
    private var logHandle: FileHandle?
    /// The start of a line whose end has not been read yet.
    private var pendingOutput = Data()
    /// The pipe the engine prints to, read from its start on.
    private var output: FileHandle?
    /// The control port, set by the reader of the engine's output once the engine names it; nil while it restarts.
    private var port: Int? {
        get { lock.lock(); defer { lock.unlock() }; return named }
        set { lock.lock(); named = newValue; lock.unlock() }
    }
    private var named: Int?
    /// The port the first engine named (the output reader's, under `outputLock`).
    private var firstPort: Int?
    /// The control channel's token, when the engine can be told to want one (Engine.supportsControlToken).
    private var token: String?
    private var tokenFile: URL?

    /// What an agent was last told is on this screen, and the references it holds.
    let tree = ScreenTree()
    /// Touches, frames, requests and log lines, for the timeline and the network pane.
    let activity = Activity()
    private var netFeed: NetFeed?
    /// Whether other programs on this Mac are kept off this simulator's control channel.
    var isPrivate: Bool { token != nil }
    /// The control channel's port and token, for a script the person runs against this simulator (Scripts).
    var controlPort: Int? { port }
    var controlToken: String? { token }
    /// How much of the log an agent has already been given. A launch sets it from its own lane while a call in the
    /// simulator's lane reads the log (AgentServer).
    var logOffset: UInt64 {
        get { lock.lock(); defer { lock.unlock() }; return given }
        set { lock.lock(); given = newValue; lock.unlock() }
    }
    private var given: UInt64 = 0
    /// The launch options this simulator was started with (shown to agents).
    private(set) var options: [String] = []
    /// The worktree of the session an agent opened this simulator for (main thread only), whatever data it runs on.
    var agentSession: String?

    var name: String { apk.deletingPathExtension().lastPathComponent }
    /// A human-readable label identifying the branch, PR, or build this simulator runs (e.g. `main` or
    /// `#366 Draft · demo/greenroom-ui-diff-e2e`). Shown on the stage caption, sidebar Running row, and header chip.
    var displayLabel: String?
    /// The commit what it runs was built from, short (`753faed`), where that is known. It was the label's second half
    /// (`main · 753faed`), in the top bar and under the device at once; it says something only when the build is not
    /// the one expected, so it is in the caption's and the chip's tooltips and in what `simulators` answers an agent.
    var commit: String?
    /// The label and the commit of `other`: what a simulator relaunched in its place goes on being.
    func labelled(as other: (label: String?, commit: String?)) {
        displayLabel = other.label
        commit = other.commit
    }
    var labelling: (label: String?, commit: String?) { (displayLabel, commit) }
    /// A matrix wall cell's combination ("Dark · German"), shown under its picture instead of the APK's name.
    var cellLabel: String?
    /// A name an agent (the `label` tool) or the person (the device's menu) gave this simulator: shown first, before
    /// the branch or pull request it runs, and kept when it restarts on a new build.
    var givenName: String?
    /// Where an agent says this simulator stands, for the person ("ready for review on the Pages screen"): shown
    /// under its caption until the agent acts on the simulator again, changes it, or the app restarts.
    var status: String?
    var effectiveLabel: String { cellLabel ?? givenName ?? displayLabel ?? name }
    static let nameLimit = 60, statusLimit = 120
    /// A name or status as it is kept: one line, its ends trimmed, no longer than `limit`; nil when nothing is left.
    static func cleanLabel(_ text: String, limit: Int) -> String? {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(limit))
    }
    /// The engine process (a warm launch's client) for checks.
    var processID: Int32 { process.processIdentifier }
    var isAlive: Bool { if case .ended = state { return false }; return true }

    init(apk: URL, log: URL) {
        self.apk = apk
        self.log = log
    }

    /// Starts the engine headless with a control port of its choosing, and connects once it names the port.
    func start(launcher: URL, stateDir: URL, options: [String], controlToken: Bool = false) throws {
        FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let opened = try FileHandle(forWritingTo: log)
        outputLock.lock(); logHandle = opened; outputLock.unlock()

        let pipe = Pipe()
        process.executableURL = launcher
        var control = ["--headless", "--control", "auto"]
        if controlToken {
            // A token only this app and the engine know: no other program on this Mac can drive the simulator.
            var bytes = [UInt8](repeating: 0, count: 24)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            let made = bytes.map { String(format: "%02x", $0) }.joined()
            let dir = stateDir.appendingPathComponent("tokens", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = dir.appendingPathComponent(UUID().uuidString)
            guard FileManager.default.createFile(atPath: file.path, contents: Data(made.utf8), attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            token = made
            tokenFile = file
            control += ["--control-token-file", file.path]
        }
        DispatchQueue.global(qos: .utility).async { [weak self, apk] in
            guard let package = APKIdentity.package(of: apk) else { return }
            DispatchQueue.main.async { self?.package = package }
        }
        // Here, where every Simulator starts: one that is not on the stage (a comparison's, a sign-in's) has no button
        // to mute it with. It is not one of `options`, which another launch (Open Beside As) takes as asked for.
        process.arguments = control + (LaunchSettings.startsMuted ? LaunchSettings.muted(options) : options) + [apk.path]
        self.options = options
        if let i = options.firstIndex(of: "--skin"), i + 1 < options.count, options[i + 1] != "off" {
            activeSkin = options[i + 1]
        }
        device = DeviceShape.launched(options)
        var env = ProcessInfo.processInfo.environment
        env["APKSIM_HOME"] = stateDir.path
        env["APKSIM_LOGCAT"] = "1"   // the app's android.util.Log lines go to the simulator's log file
        process.environment = env
        process.currentDirectoryURL = stateDir
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        // Reads of the pipe never wait: the engine's exit takes what is left in it, and a program the engine started
        // can keep the pipe's other end open long after, so "until its end" could be a wait without one.
        let output = pipe.fileHandleForReading
        outputLock.lock(); self.output = output; outputLock.unlock()
        _ = fcntl(output.fileDescriptor, F_SETFL, fcntl(output.fileDescriptor, F_GETFL) | O_NONBLOCK)
        output.readabilityHandler = { [weak self] handle in
            // At the pipe's end there is nothing more to wait for, and a pipe at its end counts as readable for
            // good: an engine that closed its output and went on running had this called without pause, half a
            // core until it exited.
            let ended = self.map { $0.takeOutput(from: handle, last: false) } ?? Simulator.available(in: handle).ended
            if ended { handle.readabilityHandler = nil }
        }
        // The simulator is held by this block, not weakly. Once it is off the stage its last holder is the block
        // that drops it from `Engine.closing` when its process has exited, and on a busy Mac that one ran before
        // this one's part on the main thread: the simulator was gone, and its end was never told. No state
        // change, its token file left, and its copy of the app's data never released (a few hundred MB until the
        // app was next opened). The process holds this block and the simulator holds the process, so the block
        // is let go at its end, and when the process never starts.
        process.terminationHandler = { [self] proc in
            output.readabilityHandler = nil
            // Before the main thread hears of the exit: what the engine said last is in the log, and what it means
            // (a permission asked, `asksToMoveSharedData`) is ahead of the exit in the main thread's queue.
            self.takeOutput(from: output, last: true)
            DispatchQueue.main.async {
                if let file = self.tokenFile { try? FileManager.default.removeItem(at: file) }
                self.frames?.close()
                self.control?.close()
                self.netFeed?.close()
                self.adbPort = nil
                self.pictureStopped = false   // the window says the simulator ended instead
                self.state = .ended(proc.terminationStatus)
                self.bars = nil   // a new app, or none: not one in the background
                Reports.shared.engineEnded(status: proc.terminationStatus)
                self.process.terminationHandler = nil
            }
        }
        do { try process.run() } catch {
            // Only the termination handler cleaned up, and a process that never started has none: its token file
            // (a secret), the open log and the pipe's reader stayed.
            process.terminationHandler = nil
            output.readabilityHandler = nil
            if let file = tokenFile { try? FileManager.default.removeItem(at: file) }
            outputLock.lock(); try? logHandle?.close(); logHandle = nil; outputLock.unlock()
            throw error
        }
    }

    /// What the engine has printed since the last read goes to the log, the timeline, and the watch for its control
    /// port and its permission requests. Called by the reader of the engine's output as it arrives and once, with
    /// `last`, by the engine's exit, which closes the log. A read that was already on its way when the engine exited
    /// finds the log closed and leaves the pipe alone: what a program the engine left behind prints is not kept.
    /// Says whether the pipe is at its end.
    @discardableResult
    private func takeOutput(from pipe: FileHandle, last: Bool) -> Bool {
        outputLock.lock(); defer { outputLock.unlock() }
        guard let logHandle else { return false }
        let (data, ended) = Simulator.available(in: pipe)
        defer {
            if last {
                try? logHandle.close()
                self.logHandle = nil
            }
        }
        if !data.isEmpty {
            try? logHandle.write(contentsOf: data)
            activity.logged(data)
            readLines(data)
        }
        return ended
    }

    /// What the engine has printed by now, read at once rather than when the pipe's reader comes to it. It says that it
    /// is launched again before its connections end, so one that has ended knows by this which end it was.
    private func catchUp() {
        outputLock.lock()
        let pipe = logHandle == nil ? nil : output
        outputLock.unlock()
        if let pipe { takeOutput(from: pipe, last: false) }
    }

    /// What a pipe that does not block holds now, up to 1 MB. A pipe holds 64 KB, so that is all of it unless a program
    /// prints without pause: the rest is then read at the next call, and at the engine's exit it is not kept.
    /// `ended`: every program that could write to it has closed it, and nothing more will come.
    private static func available(in pipe: FileHandle) -> (data: Data, ended: Bool) {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while data.count < 1 << 20 {
            let n = read(pipe.fileDescriptor, &buffer, buffer.count)
            if n > 0 { data.append(buffer, count: n) }
            else if n == 0 { return (data, true) }
            else if errno == EINTR { continue }
            else { break }   // nothing more for now (EAGAIN)
        }
        return (data, false)
    }

    /// Reads the lines that have their end. Called with `outputLock` held (`pendingOutput`). What they mean is the main
    /// thread's to hear, in their order.
    private func readLines(_ data: Data) {
        pendingOutput.append(data)
        guard let end = pendingOutput.lastIndex(of: 10) else {
            // No line of the engine's is longer than an intent handed to another app (`[apksim] system: start`), which
            // is the base64 of a Parcel: a megabyte at most on a device, a third more as text.
            if pendingOutput.count > 1 << 21 { pendingOutput.removeAll() }
            return
        }
        let whole = pendingOutput[...end]
        pendingOutput = Data(pendingOutput[(end + 1)...])
        for bytes in whole.split(separator: 10) {
            // Most of a log is the app's own lines, for which this one look is all there is.
            let engines = bytes.range(of: Self.mark) != nil
            if engines || bytes.range(of: Self.moveMark) != nil { take(line: String(decoding: bytes, as: UTF8.self)) }
        }
    }

    private static let mark = Data("[apksim] ".utf8), moveMark = Data("launch with \(LaunchSettings.moveSharedData)".utf8)

    private func take(line: String) {
        if Self.isEcho(line) { return }
        if line.hasPrefix(Self.systemMark) {
            let said = String(line.dropFirst(Self.systemMark.count))
            // What the app shows in its notifications changed (`notifications watch`): every simulator's, not only one
            // of a device several apps share.
            if said == "notifications" { DispatchQueue.main.async { [weak self] in self?.readNotifications() }; return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.hearUnheard()
                if let heard = self.onSystem { heard(said) } else if self.options.contains("--peer"), self.unheard.count < 64 { self.unheard.append(said) }
            }
        } else if let restart = Self.restart(line) {
            switch restart {
            case .launchedAgain:
                // Counted here and not on the main thread: what the next lines name is the next engine's.
                lock.lock()
                generation += 1
                named = nil
                slotSaidBefore = slotSaid ?? slotSaidBefore
                slotSaid = nil
                let now = generation
                lock.unlock()
                activity.engineRestarted()
                DispatchQueue.main.async { [weak self] in self?.restarted(now) }
            case .ended(let why):
                DispatchQueue.main.async { [weak self] in self?.endReason = why }
            }
        } else if let digits = Self.controlPort(line) {
            // The engine prints it on stderr once the channel is open, before any of the app's code runs. After a restart
            // that is not so: what the app printed as it went can come first. So another port than the one it had is not
            // taken, which an app could name to be sent the token. (The engine takes another when some program on this Mac
            // has taken its own in that second.)
            if let firstPort, firstPort != digits {
                lock.lock(); let waited = named == nil, now = generation; lock.unlock()
                guard waited else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isCurrent(now), self.state == .restarting else { return }
                    self.endReason = "the app restarted its own process and its control port was taken by another program"
                    self.stop()
                }
                return
            }
            firstPort = digits
            lock.lock()
            let first = named == nil, now = generation
            if first { named = digits }
            lock.unlock()
            if first { DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.connect(port: digits, generation: now) } }
        } else if line.hasPrefix("[apksim] data slot ") {
            lock.lock(); slotSaid = line; lock.unlock()
        } else if let r = line.range(of: #"(?<=\[apksim\] adb device on localhost:)\d+"#, options: .regularExpression), let port = Int(line[r]) {
            DispatchQueue.main.async { [weak self] in self?.adbPort = port }
        } else if let change = Self.permissionChange(line) {
            DispatchQueue.main.async { [weak self] in self?.permissionRequest = change }
        } else if Self.asksToMoveSharedData(line) {
            DispatchQueue.main.async { [weak self] in self?.asksToMoveSharedData = true }
        }
    }

    /// The mark of a line for the system of a device several apps share (apksim's SystemLink).
    static let systemMark = "[apksim] system: "

    /// Whether a line is the engine's echo of a command sent to it (`[apksim] control 12:38:05 open app://...`), whose
    /// words are not the engine's.
    static func isEcho(_ line: String) -> Bool {
        line.hasPrefix("[apksim] control ") && !line.hasPrefix("[apksim] control port ")
    }

    /// The port in `[apksim] control port N`, also behind text the app printed without ending its line.
    static func controlPort(_ line: String) -> Int? {
        line.range(of: #"(?<=\[apksim\] control port )\d+$"#, options: .regularExpression).flatMap { Int(line[$0]) }
    }

    /// What the engine says of an app that restarts its own process: it launches it again, or its simulator ends, and why.
    enum Restart: Equatable { case launchedAgain, ended(String) }

    static func restart(_ line: String) -> Restart? {
        guard let at = line.range(of: "[apksim] restart: "), !isEcho(line) else { return nil }
        let said = line[at.upperBound...]
        if let r = said.range(of: "could not launch it again: "), r.lowerBound == said.startIndex {
            return .ended("the app restarted its own process and could not be launched again: \(said[r.upperBound...])")
        }
        guard said.hasPrefix("the app started ") else { return nil }
        if said.hasSuffix("; launching it again") { return .launchedAgain }
        guard let r = said.range(of: "; not launched again ("), said.hasSuffix(")") else { return nil }
        let why = said[r.upperBound...].dropLast()
        return .ended("the app restarted its own process and was not launched again" + (why.hasPrefix("--") ? "" : " (\(why))"))
    }

    /// The app has restarted its own process: what was the old engine's ends here, and the picture, the log, the timeline
    /// and the given name go on. Main thread.
    private func restarted(_ now: Int) {
        if case .ended = state { return }
        frames?.close(); frames = nil
        pictureStopped = false   // the window says the app is restarting instead
        control?.close(); control = nil
        netFeed?.close(); netFeed = nil
        tree.forget()
        permissionRequest = nil
        highlights?.clear()
        status = nil
        adbPort = nil
        unheard = []   // the old process's binds and intents went with it: its device drops them as well (`.restarting`)
        device = DeviceShape.launched(options)
        restarts += 1
        lastRestart = Date()
        state = .restarting
        bars = nil   // a new app, or none: not one in the background
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restartLimit) { [weak self] in
            guard let self, self.state == .restarting, self.isCurrent(now) else { return }
            self.endReason = "the app restarted its own process and did not answer again within \(Int(Self.restartLimit)) s"
            self.stop()
        }
    }

    private func isCurrent(_ other: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return generation == other }

    /// Ends the process without asking the engine.
    private func stop() {
        process.terminate()
        let p = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
    }

    /// What one engine line does to the waiting request: names it, clears it (.some(nil)), or nothing (nil).
    static func permissionChange(_ line: String) -> [String]?? {
        let waiting = "[apksim] permission request waiting: "
        if line.hasPrefix(waiting) {
            let names = line.dropFirst(waiting.count).prefix { $0 != "(" }
            return .some(names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        }
        if line.hasPrefix("[apksim] permission allowed:") || line.hasPrefix("[apksim] permission denied:") { return .some(nil) }
        return nil
    }

    /// Whether a log line is the engine's advice to launch with `--move-shared-data` (an UnsatisfiedLinkError for a
    /// 4 KB-aligned library it could not map without it).
    static func asksToMoveSharedData(_ line: String) -> Bool {
        line.contains("launch with \(LaunchSettings.moveSharedData)") && line.contains("4 KB aligned")
    }

    /// What a person reads for the permissions asked: "location", "camera and microphone".
    static func permissionPhrase(_ names: [String]) -> String {
        let words: [String] = names.map { name in
            switch name {
            case let n where n.contains("LOCATION"): return "location"
            case "CAMERA": return "camera"
            case "RECORD_AUDIO": return "microphone"
            case "POST_NOTIFICATIONS": return "notifications"
            case let n where n.contains("CONTACTS"): return "contacts"
            case let n where n.contains("CALENDAR"): return "calendar"
            case let n where n.hasPrefix("READ_MEDIA") || n.contains("EXTERNAL_STORAGE"): return "photos and files"
            case let n where n.hasPrefix("BLUETOOTH"): return "nearby devices"
            case "NEARBY_WIFI_DEVICES": return "nearby devices"
            case let n where n.hasPrefix("BODY_SENSORS"): return "body sensors"
            case "ACTIVITY_RECOGNITION": return "physical activity"
            default: return name.lowercased().replacingOccurrences(of: "_", with: " ")
            }
        }
        var seen = Set<String>()
        let unique = words.filter { seen.insert($0).inserted }
        return unique.count <= 1 ? (unique.first ?? "a permission") : unique.dropLast().joined(separator: ", ") + " and " + unique.last!
    }

    /// Opens the channels of the engine that named `port`, unless the app has restarted since.
    private func connect(port: Int, generation: Int) {
        let opened = ControlChannel(port: port, token: token, onEnd: { [weak self] in self?.catchUp() })
        guard let control = opened, let frames = openFrames(port: port, generation: generation) else {
            opened?.close()
            catchUp()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCurrent(generation) else { return }   // the engine that could not be reached has gone
                if generation > 0 { self.endReason = "the app restarted its own process and its new one could not be reached" }
                self.process.terminate()
            }
            return
        }
        // The app's requests, when the engine was started with its network inspector (a third connection; none otherwise).
        let feed = options.contains("--network-inspect") ? NetFeed(port: port, token: token) : nil
        feed?.start(into: activity, engine: generation)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // The engine ended, or the app restarted, while its channels were being opened: its end found none to
            // close, so they are closed here, and the state is left as it is.
            var over = !self.isCurrent(generation)
            if case .ended = self.state { over = true }
            if over { frames.close(); control.close(); feed?.close(); return }
            // Kept on the main thread, which closes them when the engine ends.
            self.frames = frames
            self.streamOpened = Date()
            self.streamsOpened += 1
            self.netFeed = feed
            self.control = control
            self.connected = generation
            self.state = .running
            frames.start()
            control.send("redraw")   // a frame for the new subscriber, even if the screen is still
            self.lookAtBars()
            self.watchNotifications()
            self.askAudio(keeping: generation > 0 ? self.audio : nil)
            if self.quitting { control.send("quit") }
            guard generation > 0 else { return }
            self.onSize?(self.deviceSize)   // a device or a skin chosen since the launch is the launch's again
            self.askDevice()
        }
    }

    /// A screen stream from the engine that named `port`, its frames decoded and handed on, not yet started. Off the
    /// main thread: it waits for the engine's answer.
    private func openFrames(port: Int, generation: Int, patience: Int? = nil) -> FrameChannel? {
        guard let frames = FrameChannel(port: port, kbps: 24_000, token: token, patience: patience) else { return nil }
        let decoder = VideoDecoder()
        var first = true   // the reader's thread only
        // The channel keeps these closures, so they must not keep the channel: neither would ever be released.
        frames.onFrame = { [weak self, weak frames] frame in
            // A picture of the app that has gone is not shown over the one that came.
            guard let self, self.isCurrent(generation) else { return }
            if first {
                first = false
                DispatchQueue.main.async { self.pictureStopped = false }
            }
            let size = CGSize(width: frame.width, height: frame.height)
            if size != self.deviceSize {
                self.deviceSize = size
                DispatchQueue.main.async { self.onSize?(size); Engine.shared.onChange?(); self.askDevice(); self.lookAtBars() }
            }
            if let sample = decoder.sampleBuffer(for: frame) {
                self.lock.lock(); self.shown += 1; self.lock.unlock()
                self.activity.frameShown()
                self.onSample?(sample)
                self.sampleTap?(sample)
            } else {
                frames?.requestKeyframe()
            }
        }
        frames.onEnd = { [weak self, weak frames] in
            guard let self, let frames, !frames.isClosed else { return }
            self.catchUp()   // a restart's line, which the engine prints before it ends its connections
            DispatchQueue.main.async { self.streamEnded(frames, port: port, generation: generation) }
        }
        return frames
    }

    /// The engine ended the screen stream while it runs on (issue #216). It does that to every H.264 stream when its
    /// encoder fails five times in a row, about a second, and expects the viewer to ask again, as its own web viewer
    /// does. Nothing here did: the window kept the last picture for good while `shot`, on the control channel, went on
    /// showing the app. Asked again after half a second (an engine that is quitting or restarting says so first, and
    /// is not asked), then after twice as long each time, up to 15 s, unless the stream that ended had held for a
    /// minute. Main thread.
    private func streamEnded(_ ended: FrameChannel, port: Int, generation: Int) {
        guard frames === ended, isCurrent(generation), state == .running, !quitting else { return }
        ended.close()   // a stream whose reader stopped at a bad frame is still open at the engine's end
        frames = nil
        // The window says its picture is old once no frame has come for a while: a reopen that works takes half a
        // second, and a notice that blinks for that long says nothing.
        let shown = framesShown
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.framesShown == shown, self.isCurrent(generation), self.state == .running else { return }
            self.pictureStopped = true
        }
        // A stream that ends a second after each reopen is asked for less and less often, even if it showed a frame.
        if let opened = streamOpened, Date().timeIntervalSince(opened) > 60 { streamRetries = 0 }
        reopenFrames(port: port, generation: generation)
    }

    /// How often in a row the screen stream was asked for again (main thread only).
    private var streamRetries = 0
    /// When the stream that is open, or was last, was opened (main thread only).
    private var streamOpened: Date?
    /// The screen streams opened, the first included (main thread only): a check counts them.
    private(set) var streamsOpened = 0
    /// The engine ended the screen stream and no frame has come since (main thread only): what the window shows is
    /// an old picture, and it says so (SimulatorView).
    private(set) var pictureStopped = false {
        didSet { if pictureStopped != oldValue { NotificationCenter.default.post(name: Self.pictureChanged, object: self) } }
    }
    /// Posted (main thread) when `pictureStopped` changes; the object is the simulator.
    static let pictureChanged = Notification.Name("GreenroomSimulatorPictureChanged")
    /// A check holds the stream back, to see the window while it is away: each reopen counts as one that failed.
    var holdStreamForCheck = false

    private func reopenFrames(port: Int, generation: Int) {
        let wait = min(15, 0.5 * pow(2, Double(streamRetries)))
        streamRetries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.frames == nil, self.isCurrent(generation), self.state == .running, !self.quitting else { return }
            if self.holdStreamForCheck { self.reopenFrames(port: port, generation: generation); return }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                // An engine that takes the connection and never answers would hold the retries up for good.
                let opened = self.openFrames(port: port, generation: generation, patience: 10)
                DispatchQueue.main.async {
                    guard self.frames == nil, self.isCurrent(generation), self.state == .running, !self.quitting else { opened?.close(); return }
                    guard let opened else { self.reopenFrames(port: port, generation: generation); return }
                    self.frames = opened
                    self.streamOpened = Date()
                    self.streamsOpened += 1
                    opened.start()
                    self.control?.send("redraw")   // a frame now, even if the screen is still
                }
            }
        }
    }

    /// Ends the screen stream as the engine does when its encoder fails (for a check).
    func endStreamAsEngine() { frames?.endAsEngine() }

    func requestKeyframe() { frames?.requestKeyframe() }

    func send(_ command: String, reply: ((String) -> Void)? = nil) {
        guard let control else {
            switch state {
            case .restarting: reply?(Self.restartingAnswer)
            case .ended: reply?(ControlChannel.gone)
            default: reply?("error: the simulator is still starting")
            }
            return
        }
        onSent?(command)
        if SystemBars.mayChange(command) { lookAtBars() }
        let switches = command.hasPrefix("device ") || command.hasPrefix("skin "), sounds = command.hasPrefix("audio "), to = connected
        let skinCommand = command.hasPrefix("skin ") ? String(command.dropFirst(5)).trimmingCharacters(in: .whitespaces) : nil
        control.send(command, reply: reply == nil && !switches && !sounds ? nil : { [weak self] answer in
            reply?(self?.explained(answer, to) ?? answer)
            if switches { self?.askDevice() }   // the new one may have the pixels of the last
            if let skinCommand, !answer.hasPrefix("error") {
                self?.activeSkin = (skinCommand.isEmpty || skinCommand == "off" || skinCommand == "none") ? nil : skinCommand
            }
            if sounds { self?.heard(audio: answer) }
        })
    }

    /// Asks the engine about its sound. After an app's restart of its own process the engine is as it was launched:
    /// `kept`, what it was before, is set again instead, or one muted by hand would be heard.
    private func askAudio(keeping kept: Audio?) {
        let set = kept == .on || kept == .mute
        control?.send(set ? "audio \(kept?.rawValue ?? "")" : "audio") { [weak self] in self?.heard(audio: $0) }
    }

    private func heard(audio answer: String) {
        if let now = Audio(answer: answer) { audio = now }
        NotificationCenter.default.post(name: Self.audioChanged, object: self)
    }

    /// What a command gets that the engine can not be sent because the app is restarting, and one it took and owed an
    /// answer when the app did.
    static let restartingAnswer = "error: the app is restarting its own process"
    static let restartedAnswer = "error: the app restarted its own process before it answered"
    static func isRestart(_ answer: String) -> Bool { answer == restartingAnswer || answer == restartedAnswer }

    /// "The simulator has gone" of a connection to an engine the app has restarted since, or of one that said why it ended.
    private func explained(_ answer: String, _ to: Int) -> String {
        guard answer == ControlChannel.gone else { return answer }
        if !isCurrent(to) { return Self.restartedAnswer }
        return endReason.map { "\(answer): \($0)" } ?? answer
    }

    /// Learns the device it runs as now: a skin or a later `device` makes it another than its launch's, and the picture's
    /// size alone does not tell that from a rotation.
    private func askDevice() {
        control?.send("device") { [weak self] answer in
            guard let self, let now = DeviceShape.running(answer), now != self.device else { return }
            self.device = now
            self.onSize?(self.deviceSize)
        }
    }

    /// Sends a command and waits for its answer. Never on the main thread (answers are delivered there). One that only
    /// looks at the app is asked again, of the app that came back, when the app restarts its own process meanwhile. A
    /// tap is not: it was meant for a screen that has gone.
    func sendSync(_ command: String, timeout: TimeInterval = 30) -> String {
        guard Self.looks(command) else { return ask(command, timeout: timeout) }
        settleAfterRestart()
        var answer = ask(command, timeout: timeout)
        for _ in 0..<3 where Self.isRestart(answer) && waitWhileRestarting() {
            settleAfterRestart()
            answer = ask(command, timeout: timeout)
        }
        return answer
    }

    /// Lets an app that has restarted its process come to rest, once for each time it did: what starts draws nothing for
    /// a moment, and that is no screen to say of that a text is not on it, or to act on.
    private func settleAfterRestart() {
        let due: Bool = DispatchQueue.main.sync {
            guard state == .running else { return false }
            defer { restartsSettled = restarts }
            return restarts > restartsSettled
        }
        if due { _ = ask("settle 20000 300", timeout: 30) }
    }

    private static func looks(_ command: String) -> Bool {
        ["nodes", "viewtree", "windows", "settle", "activity", "stats", "frames", "shot", "a11y"].contains(command.prefix { $0 != " " }) || command == "network rule list"
    }

    /// Waits until an app that restarts its own process is back, and says whether it runs. Never on the main thread.
    @discardableResult
    func waitWhileRestarting() -> Bool {
        precondition(!Thread.isMainThread)
        let end = Date().addingTimeInterval(Self.restartLimit + 5)
        while true {
            let now = DispatchQueue.main.sync { state }
            guard now == .restarting, Date() < end else { return now == .running }
            Thread.sleep(forTimeInterval: 0.03)
        }
    }

    private func ask(_ command: String, timeout: TimeInterval) -> String {
        precondition(!Thread.isMainThread)
        let done = DispatchSemaphore(value: 0)
        var answer = ""
        DispatchQueue.main.async { self.send(command) { answer = $0; done.signal() } }
        // An answer that comes after the wait is over is written on the main thread: it is not read here then.
        guard done.wait(timeout: .now() + timeout) == .success else { return "error: no answer within \(Int(timeout)) s" }
        return answer
    }

    /// The same on a connection of its own, closed after it: for a command the engine answers late, behind which the
    /// person's touches would wait (a connection's commands are answered in order).
    func sendAside(_ command: String, timeout: TimeInterval) -> String {
        precondition(!Thread.isMainThread)
        lock.lock()
        let port = named, to = generation
        lock.unlock()
        guard let port, let channel = ControlChannel(port: port, token: token, patience: 10, onEnd: { [weak self] in self?.catchUp() }) else {
            return port == nil && DispatchQueue.main.sync { state } == .restarting ? Self.restartingAnswer : "error: the simulator has gone, or does not answer"
        }
        defer { channel.close() }
        let done = DispatchSemaphore(value: 0)
        var answer = ""
        channel.send(command) { answer = $0; done.signal() }
        guard done.wait(timeout: .now() + timeout) == .success else { return "error: no answer within \(Int(timeout)) s" }
        return DispatchQueue.main.sync { explained(answer, to) }
    }

    /// Text as typed, spaces and all.
    func type(_ text: String) {
        send("type64 " + Data(text.utf8).base64EncodedString())
    }

    func quit() {
        guard process.isRunning else { return }
        quitting = true
        if control != nil { send("quit") } else { process.terminate() }
        let p = process
        // SIGTERM after 3 s, and SIGKILL 5 s after that: an engine whose JVM hung in its shutdown stayed for good, and
        // with it the waits on its exit (its data slot, a signed-in walk's "Signing in…").
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
    }

    /// Asks the simulator to exit immediately during app shutdown / update relaunch: sends `quit` if connected and
    /// `SIGTERM` right away (the 3 s `asyncAfter` fallback in `quit()` never fires before `exit()`).
    func terminateNow() {
        guard process.isRunning else { return }
        quitting = true
        if control != nil { send("quit") }
        process.terminate()
    }

    var isProcessRunning: Bool { process.isRunning }

    func waitUntilExit() { process.waitUntilExit() }

    /// Waits up to `timeout` seconds for the simulator process to exit, sending `SIGKILL` if it does not.
    func waitUntilExit(timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(25_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    func killNow() {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}
