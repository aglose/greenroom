import AppKit
import CryptoKit
import Security

/// Scripts the person runs against a simulator by hand (Device > Run Script, the palette): to sign in, seed an
/// account, walk to a screen before a test. Any executable, in any language.
///
/// - Where: `<state>/scripts/` for every app, and `.greenroom/scripts/` of a session's worktree for that session's
///   simulator. Device > Run Script > New Script… writes a commented example.
/// - What a script gets: the person's Variables (the Keychain) as environment variables, and
///   `GREENROOM_CONTROL_PORT` / `GREENROOM_CONTROL_TOKEN` (the simulator's control channel), `GREENROOM_APK`,
///   `GREENROOM_DEVICE`, `GREENROOM_WORKTREE` (a session's), `GREENROOM_ENGINE_SCRIPTS` (the engine's drive.py,
///   ctl.py...). `gr` is on its PATH: `gr tap-text "Sign in"`, `gr type "$LOGIN_PASSWORD"`, `gr wait "Welcome"`, or any
///   control command (`gr key ENTER`).
/// - Output is shown in a window of its own, secret values masked; nothing is written to disk.
/// - An agent may run a script from `<state>/scripts/` only once the person has allowed it in Settings, and only
///   as it was when allowed: the approval is the file's SHA-256, in the Keychain. An agent never reads a variable.
/// - A script an agent proposed (ScriptProposals) is the person's once they approved it, and stays narrower than one
///   they wrote: whoever runs it, it gets only the variables they ticked, a control channel with the commands an
///   agent may use (ScriptChannel), and it runs only as it was approved. Of the app's traffic it reads the fields
///   they ticked and nothing else (`gr traffic`, ScriptTraffic); the person's own scripts keep the engine's channel,
///   whole requests included (`gr network detail ID`).
enum Scripts {
    struct Script: Equatable {
        let url: URL
        var name: String { url.lastPathComponent }
        /// From a session's worktree rather than Greenroom's own folder.
        var fromWorktree: Bool
    }

    static var folder: URL { Engine.shared.state.appendingPathComponent("scripts", isDirectory: true) }
    static var binFolder: URL { Engine.shared.state.appendingPathComponent("bin", isDirectory: true) }

    static func worktreeFolder(_ worktree: URL) -> URL { worktree.appendingPathComponent(".greenroom/scripts", isDirectory: true) }

    /// The scripts in a folder: regular files, not hidden, not a README, by name.
    static func list(in dir: URL, fromWorktree: Bool = false) -> [Script] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        return files.filter {
            ((try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false) == true
                && !["md", "txt"].contains($0.pathExtension.lowercased())
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
         .map { Script(url: $0, fromWorktree: fromWorktree) }
    }

    /// What can run against `sim`: Greenroom's own scripts, then its session's.
    static func available(for worktree: URL?) -> [Script] {
        list(in: folder) + (worktree.map { list(in: worktreeFolder($0), fromWorktree: true) } ?? [])
    }

    static func prepareFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// Writes an example script and answers its file (a free name: sign-in.sh, sign-in-2.sh...).
    static func newScript() throws -> URL {
        prepareFolder()
        var url = folder.appendingPathComponent("sign-in.sh")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = folder.appendingPathComponent("sign-in-\(n).sh"); n += 1 }
        guard FileManager.default.createFile(atPath: url.path, contents: Data(template.utf8), attributes: [.posixPermissions: 0o700]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        forgetProposed(url.lastPathComponent)
        return url
    }

    /// The person's own script took this name: what was allowed of a proposed one (gone now) is not about it.
    static func forgetProposed(_ name: String) {
        if let g = try? grant(name), g.proposed { try? setGrant(name, nil) }
    }

    static let template = """
        #!/bin/bash
        # A Greenroom script: run it on a simulator from Device > Run Script or the command palette (⌘K).
        #
        # Your variables (Settings > Variables, kept in the Keychain) are environment variables here, for example
        # LOGIN_EMAIL and LOGIN_PASSWORD. Secret ones show as •••• in the output.
        #
        # gr drives the simulator this runs on:
        #   gr tap-text "Sign in"      tap the first node whose text contains this
        #   gr type "$LOGIN_EMAIL"     type text into the focused field
        #   gr key ENTER               press a key (TAB, DEL, DPAD_DOWN...)
        #   gr wait "Welcome" 30       wait up to 30 s for text on screen (fails after)
        #   gr tap 400 900             tap at device pixels
        #   gr open "myapp://login"    open a deep link
        #   gr nodes                   the screen's nodes, one line
        #   gr ANY CONTROL COMMAND     anything the engine's control channel takes
        # Also set: GREENROOM_APK, GREENROOM_DEVICE, GREENROOM_WORKTREE (a session's), GREENROOM_ENGINE_SCRIPTS.
        set -euo pipefail

        : "${LOGIN_EMAIL:?add LOGIN_EMAIL in Greenroom > Settings > Variables}"
        : "${LOGIN_PASSWORD:?add LOGIN_PASSWORD in Greenroom > Settings > Variables}"

        gr wait "Sign in" 20
        gr tap-text "Email"
        gr type "$LOGIN_EMAIL"
        gr tap-text "Password"
        gr type "$LOGIN_PASSWORD"
        gr tap-text "Sign in"
        gr wait "Welcome" 30
        echo "signed in as $LOGIN_EMAIL"

        """

    // MARK: The gr helper

    /// Writes `<state>/bin/gr` (0700), the helper on every script's PATH. Bash only: no Python or nc needed.
    static func installHelper() throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: binFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let gr = binFolder.appendingPathComponent("gr")
        if (try? String(contentsOf: gr, encoding: .utf8)) != helper {
            try? fm.removeItem(at: gr)
            guard fm.createFile(atPath: gr.path, contents: Data(helper.utf8), attributes: [.posixPermissions: 0o700]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        return gr
    }

    static let helper = #"""
        #!/bin/bash
        # gr: drives the simulator a Greenroom script runs on (Greenroom sets GREENROOM_CONTROL_PORT and _TOKEN).
        # Written by Greenroom: changes are replaced.
        set -u
        port=${GREENROOM_CONTROL_PORT:-}
        [ -n "$port" ] || { echo "gr: run this from a Greenroom script (no GREENROOM_CONTROL_PORT)" >&2; exit 2; }

        # One command, one answer line on stdout; status 1 when the engine answers "error...".
        send() {
          exec 3<>"/dev/tcp/127.0.0.1/$port" 2>/dev/null || { echo "gr: the simulator has gone" >&2; exit 2; }
          if [ -n "${GREENROOM_CONTROL_TOKEN:-}" ]; then
            printf 'auth %s\n' "$GREENROOM_CONTROL_TOKEN" >&3
            IFS= read -r ok <&3 || ok=
            [ "$ok" = ok ] || { exec 3>&-; echo "gr: the simulator refused the connection" >&2; exit 2; }
          fi
          printf '%s\n' "$1" >&3
          IFS= read -r answer <&3 || answer="error: no answer"
          exec 3>&-
          printf '%s\n' "$answer"
          case $answer in error*) return 1 ;; esac
          return 0
        }

        # The first node whose text contains $1: its centre as "X Y".
        find_node() {
          local all rest entry box l t r b
          all=$(send nodes) || return 1
          rest=$all
          while [ -n "$rest" ]; do
            entry=${rest%% ; *}
            if [ "$entry" = "$rest" ]; then rest=; else rest=${rest#* ; }; fi
            case $entry in
              *"$1"*)
                box=${entry#\[}; box=${box%%\]*}
                IFS=, read -r l t r b <<< "$box"
                echo "$(( (l + r) / 2 )) $(( (t + b) / 2 ))"
                return 0 ;;
            esac
          done
          return 1
        }

        cmd=${1:-}
        [ -n "$cmd" ] || { echo "usage: gr tap-text TEXT | type TEXT | wait TEXT [SECONDS] | gone TEXT [SECONDS] | open URL | traffic ADDRESS FIELD [SECONDS] | COMMAND..." >&2; exit 2; }
        shift
        case $cmd in
          traffic)
            # One field of the app's traffic, for a script an agent proposed: what its proposal named and the owner ticked.
            [ -n "${GREENROOM_TRAFFIC:-}" ] || { echo "gr: traffic is for a script an agent proposed; in your own, gr network detail ID answers a whole request" >&2; exit 2; }
            [ $# -ge 2 ] || { echo "usage: gr traffic ADDRESS FIELD [SECONDS]" >&2; exit 2; }
            secs=${3:-20}
            end=$(( $(date +%s) + secs ))
            while :; do
              got=$(send "traffic $1 $2") || [ -n "$got" ] || exit 2   # no answer: send has said why
              case $got in
                "value64 "*) printf '%s' "${got#value64 }" | base64 --decode; echo; exit 0 ;;
                "wait "*) why=${got#wait } ;;
                "ask "*)
                  # The owner is asked to allow it: their answer is waited for, 3 minutes or SECONDS if longer (and
                  # never past the run's own time), then SECONDS more for the value.
                  why=${got#ask }
                  if [ -z "${asked:-}" ]; then
                    echo "gr: $why: waiting for their answer" >&2
                    asked=$(( $(date +%s) + (secs > 180 ? secs : 180) ))
                  fi
                  [ "$(date +%s)" -lt "$asked" ] || { echo "gr: the owner did not answer in time" >&2; exit 1; }
                  end=$(( $(date +%s) + secs )) ;;
                *) echo "gr: ${got#error: }" >&2; exit 1 ;;
              esac
              [ "$(date +%s)" -lt "$end" ] || { echo "gr: $why within $secs s" >&2; exit 1; }
              sleep 0.3
            done ;;
          type)
            send "type64 $(printf '%s' "$*" | base64 | tr -d '\n')" >/dev/null ;;
          tap-text)
            xy=$(find_node "$*") || { echo "gr: no node with text \"$*\" on screen" >&2; exit 1; }
            send "tap $xy" >/dev/null ;;
          wait|gone)
            text=$1; secs=${2:-20}
            end=$(( $(date +%s) + secs ))
            while :; do
              all=$(send nodes) || exit 1
              case $all in *"$text"*) on=1 ;; *) on=0 ;; esac
              if [ "$cmd" = wait ] && [ $on = 1 ]; then exit 0; fi
              if [ "$cmd" = gone ] && [ $on = 0 ]; then exit 0; fi
              [ "$(date +%s)" -lt "$end" ] || { echo "gr: \"$text\" $([ "$cmd" = wait ] && echo "did not appear" || echo "is still on screen") within $secs s" >&2; exit 1; }
              sleep 0.3
            done ;;
          *)
            send "$cmd${*:+ $*}" ;;
        esac
        """#

    // MARK: Agent approvals

    /// The Keychain service holding approvals: account = script name, data = its SHA-256 when approved.
    private static var approvalService: String { (Bundle.main.bundleIdentifier ?? "Greenroom") + ".scripts" }
    private static var memoryApprovals: [String: Grant] = [:]
    private static let memoryLock = NSLock()
    private static var memory: Bool { CommandLine.arguments.contains { $0.hasPrefix("--") && $0.hasSuffix("-check") } }

    static func digest(_ url: URL) -> String? { (try? Data(contentsOf: url)).map(digest) }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    enum Approval: Equatable { case no, yes, changed }

    /// What the person allowed of a script.
    struct Grant: Codable, Equatable {
        /// The script's SHA-256 when it was allowed.
        var digest: String
        /// Agents may run it.
        var allowed = true
        /// An agent wrote it: `variables` (of the `declared` ones) are all it ever gets, and it never runs changed.
        var proposed = false
        var declared: [String] = []
        var variables: [String] = []
        /// What it asked to read of the app's traffic, and what of that the person ticked: all it ever reads of it.
        var declaredReads: [TrafficRead] = []
        var reads: [TrafficRead] = []
    }

    struct KeychainProblem: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "The Keychain could not be read: " + ((SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)") }
    }

    private static func item(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: approvalService, kSecAttrAccount as String: name]
    }

    /// What was allowed of the script of this name. Nil: nothing ever was. Throws when that cannot be told: a
    /// proposed script must not pass for the person's own, which gets every variable.
    static func grant(_ name: String) throws -> Grant? {
        if memory { memoryLock.lock(); defer { memoryLock.unlock() }; return memoryApprovals[name] }
        var q = item(name)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let d = out as? Data else { throw KeychainProblem(status: status) }
        if d.first == UInt8(ascii: "{") {
            guard let g = try? JSONDecoder().decode(Grant.self, from: d) else { throw KeychainProblem(status: errSecDecode) }
            return g
        }
        return Grant(digest: String(decoding: d, as: UTF8.self))   // the person's own script: the SHA-256 alone
    }

    static func setGrant(_ name: String, _ grant: Grant?) throws {
        if memory { memoryLock.lock(); defer { memoryLock.unlock() }; memoryApprovals[name] = grant; return }
        guard let grant else {
            let status = SecItemDelete(item(name) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainProblem(status: status) }
            return
        }
        let attrs: [String: Any] = [kSecValueData as String: grant.proposed ? try JSONEncoder().encode(grant) : Data(grant.digest.utf8),
                                    kSecAttrLabel as String: "Greenroom script an agent may run"]
        var status = SecItemUpdate(item(name) as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = item(name).merging(attrs) { $1 }
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainProblem(status: status) }
    }

    /// Whether an agent may run the script: approved, and the file is byte for byte what was approved.
    static func approval(_ script: Script) -> Approval {
        guard !script.fromWorktree, let g = try? grant(script.name), g.allowed else { return .no }
        return digest(script.url) == g.digest ? .yes : .changed
    }

    /// The person's switch for agents. A proposed script is only ever switched on by reading it (`approveRead`).
    static func approve(_ script: Script, _ on: Bool) {
        guard !script.fromWorktree else { return }
        do {
            if var g = try grant(script.name), g.proposed {
                guard !on else { return }
                g.allowed = false
                try setGrant(script.name, g)
            } else {
                try setGrant(script.name, on ? digest(script.url).map { Grant(digest: $0) } : nil)
            }
        } catch { NSLog("greenroom: the approval of \(script.name) was not changed: \(error.localizedDescription)") }
    }

    /// The person read a proposed script again (`body` is what they were shown) and allows that, with these of its
    /// declared variables and reads. The file is left alone: if it is not what they read, it is still refused.
    static func approveRead(_ name: String, body: String, variables: [String], reads: [TrafficRead] = []) throws {
        guard var g = try grant(name), g.proposed else { return }
        g.digest = digest(Data(body.utf8))
        g.allowed = true
        g.variables = variables.filter(g.declared.contains)
        g.reads = reads.filter(g.declaredReads.contains)
        try setGrant(name, g)
    }

    /// The person allowed a running script one more of the reads its proposal named (ScriptReadRequests). Only while
    /// it is still allowed as the text `digest` they approved: one changed or switched off since is not widened.
    static func allowRead(_ name: String, digest: String, read: TrafficRead) throws {
        guard var g = try grant(name), g.proposed, g.allowed, g.digest == digest else {
            throw ScriptReadRequests.Problem(message: "\(name) has changed or been switched off since it asked: review it in Settings > Scripts")
        }
        guard g.declaredReads.contains(read) else { throw ScriptReadRequests.Problem(message: "\(name)'s proposal did not name \(read.label)") }
        g.reads = g.declaredReads.filter { g.reads.contains($0) || $0 == read }
        try setGrant(name, g)
    }

    /// The environment a proposed script starts from: where programs are and who the person is, not whatever else
    /// their shell exports.
    static func plain(_ env: [String: String]) -> [String: String] {
        env.filter { ["PATH", "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "TERM"].contains($0.key) || $0.key.hasPrefix("LC_") }
    }
}

extension Scripts.Grant {
    /// One written before a proposed script could read any of the traffic reads none.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        digest = try c.decode(String.self, forKey: .digest)
        allowed = try c.decodeIfPresent(Bool.self, forKey: .allowed) ?? true
        proposed = try c.decodeIfPresent(Bool.self, forKey: .proposed) ?? false
        declared = try c.decodeIfPresent([String].self, forKey: .declared) ?? []
        variables = try c.decodeIfPresent([String].self, forKey: .variables) ?? []
        declaredReads = try c.decodeIfPresent([TrafficRead].self, forKey: .declaredReads) ?? []
        reads = try c.decodeIfPresent([TrafficRead].self, forKey: .reads) ?? []
    }
}

/// One run of a script against a simulator: its own process group, output as masked lines, a time limit.
final class ScriptRun {
    let script: Scripts.Script
    let simName: String
    /// Called on the main thread for each line, secrets masked.
    var onLine: ((String) -> Void)?
    private let lock = NSLock()
    private var pid: pid_t = 0
    private var cancelled = false
    private var reaped = false
    private var lines: [String] = []
    private var env: [String: String]
    private let cwd: URL
    /// The session's worktree, when it runs on a session's simulator: where a question it asks the person is shown.
    private let worktree: String?
    private weak var sim: Simulator?

    /// What the run came to: the exit code (nil: did not start, or stopped), and every line, masked.
    struct Outcome {
        var code: Int32?
        var timedOut: Bool
        var cancelled: Bool
        var failure: String?
        var output: [String]
    }

    /// Reads what the script needs of the simulator; main thread only.
    init?(script: Scripts.Script, sim: Simulator, worktree: URL?) {
        guard sim.isAlive, let port = sim.controlPort else { return nil }
        self.script = script
        simName = sim.name
        self.sim = sim
        var e: [String: String] = [
            "GREENROOM_CONTROL_PORT": String(port),
            "GREENROOM_APK": sim.apk.path,
            "GREENROOM_DEVICE": DevHooks.value("--device", in: sim.options) ?? "phone",
            "GREENROOM_ENGINE_SCRIPTS": Engine.shared.root.appendingPathComponent("scripts").path,
        ]
        if let t = sim.controlToken { e["GREENROOM_CONTROL_TOKEN"] = t }
        if let worktree { e["GREENROOM_WORKTREE"] = worktree.path }
        env = e
        cwd = worktree ?? Scripts.folder
        self.worktree = worktree?.path
    }

    /// Runs it to the end, or for at most `timeout`. Blocks: never on the main thread.
    func runSync(timeout: TimeInterval) -> Outcome {
        precondition(!Thread.isMainThread)
        let helper: URL
        do { helper = try Scripts.installHelper() } catch { return Outcome(code: nil, timedOut: false, cancelled: false, failure: "Could not write the gr helper: \(error.localizedDescription)", output: []) }
        let (base, _) = LoginEnvironment.resolve()
        // A script an agent proposed runs as it was approved, whoever starts it, and with less than the person's own.
        let scope: Scripts.Grant?
        func refused(_ why: String) -> Outcome { Outcome(code: nil, timedOut: false, cancelled: false, failure: why, output: []) }
        do { scope = script.fromWorktree ? nil : try Scripts.grant(script.name).flatMap { $0.proposed ? $0 : nil } } catch {
            return refused(error.localizedDescription)
        }
        var full = scope == nil ? base : Scripts.plain(base)
        // One read of the Keychain, then 1Password for any reference (it may ask the person to approve).
        let vars: [Variables.Variable]
        do { vars = try Variables.resolved(Variables.shared.all(only: scope.map { Set($0.variables) }), env: base) } catch {
            return Outcome(code: nil, timedOut: false, cancelled: false, failure: error.localizedDescription, output: [])
        }
        let secrets = Variables.secrets(of: vars)
        for v in vars { full[v.name] = v.value }
        var channel: ScriptChannel?
        // What it asked the person and still waits for is asked no more once it ends.
        let runID = UUID()
        defer { channel?.end(); ScriptReadRequests.shared.end(run: runID) }
        // What it reads of the app's traffic is masked in its output, like a secret it was given.
        var traffic: ScriptTraffic?
        if let scope {
            let target = sim
            let name = script.name, digest = scope.digest, place = worktree
            let reads = ScriptTraffic(reads: scope.reads, declared: scope.declaredReads,
                                      ask: { ScriptReadRequests.shared.ask(script: name, digest: digest, read: $0, worktree: place, run: runID) },
                                      since: Date(), requests: { target?.activity.current ?? [] },
                                      detail: { id in target.flatMap { t in t.activity.engineID(of: id).map { t.sendSync("network detail \($0)") } } ?? ControlChannel.gone })
            traffic = reads
            env["GREENROOM_TRAFFIC"] = "1"
            guard let c = ScriptChannel(send: { target?.sendSync($0) ?? "error: the simulator has gone" }, traffic: reads) else {
                return refused("Could not open a channel to the simulator for \(script.name)")
            }
            channel = c
            env["GREENROOM_CONTROL_PORT"] = String(c.port)
            env["GREENROOM_CONTROL_TOKEN"] = c.token
            env["GREENROOM_ENGINE_SCRIPTS"] = nil
        }
        for (k, v) in env { full[k] = v }
        full["PATH"] = helper.deletingLastPathComponent().path + ":" + (full["PATH"] ?? "/usr/bin:/bin")

        Scripts.prepareFolder()   // the working folder when the simulator is no session's
        let path = script.url.path
        let fm = FileManager.default
        let (exe, args) = fm.isExecutableFile(atPath: path) ? (path, [String]()) : ("/bin/bash", [path])
        lock.lock(); let early = cancelled; lock.unlock()
        if early { return Outcome(code: nil, timedOut: false, cancelled: true, failure: nil, output: []) }
        if let scope, Scripts.digest(script.url) != scope.digest {
            return refused("\(script.name) was proposed by an agent and has changed since you approved it: review it in Settings > Scripts")
        }
        let (spawned, why) = ProcessGroup.spawn(exe, args, env: full, cwd: cwd.path)
        guard let child = spawned else { return Outcome(code: nil, timedOut: false, cancelled: false, failure: "Could not start \(script.name): \(why)", output: []) }
        lock.lock(); pid = child.pid; let was = cancelled; lock.unlock()
        if was { killpg(child.pid, SIGTERM) }

        var splitter = LineSplitter()
        let emit: ([String]) -> Void = { [weak self] raw in
            guard let self, !raw.isEmpty else { return }
            let read = (traffic?.values ?? []).filter { $0.count >= 3 }
            let hide = read.isEmpty ? secrets : (secrets + read).sorted { $0.count > $1.count }
            let masked = raw.map { Variables.mask($0, hide) }
            self.lock.lock(); self.lines.append(contentsOf: masked); if self.lines.count > 5000 { self.lines.removeFirst(self.lines.count - 5000) }; self.lock.unlock()
            DispatchQueue.main.async { masked.forEach { self.onLine?($0) } }
        }
        let r = ProcessGroup.drain(child, deadline: Date().addingTimeInterval(timeout), grace: 5,
                                   onData: { emit(splitter.feed($0)) },
                                   reaped: { [weak self] in self?.lock.lock(); self?.reaped = true; self?.lock.unlock() })
        if let last = splitter.finish() { emit([last]) }
        let status = r.status
        let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        lock.lock(); let stopped = cancelled; let out = lines; lock.unlock()
        return Outcome(code: stopped ? nil : code, timedOut: r.timedOut, cancelled: stopped, failure: nil, output: out)
    }

    /// Ends the script and everything it started (SIGTERM, then SIGKILL after five seconds unless it is gone).
    func cancel() {
        lock.lock(); cancelled = true; let p = pid; lock.unlock()
        guard p > 0 else { return }
        killpg(p, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self else { return }
            self.lock.lock(); let gone = self.reaped; self.lock.unlock()
            if !gone { killpg(p, SIGKILL) }
        }
    }
}

/// A script's output as it runs, in a window of its own, with Stop.
final class ScriptWindow: NSWindowController, NSWindowDelegate {
    private static var open: [ScriptWindow] = []
    /// Nil for a window showing a run that has already ended (a quick sign-in's output).
    private let run: ScriptRun?
    private let script: Scripts.Script
    private weak var sim: Simulator?
    private let text = NSTextView()
    private let status = NSTextField(labelWithString: "Running…")
    private let stop = NSButton(title: "Stop", target: nil, action: nil)
    /// "Don't Offer": takes back the quick sign-in this run has just saved.
    private let undoOffer = NSButton(title: "Don't Offer", target: nil, action: nil)
    private var savedOffer: SignInOffers.Offer?
    private var finished = false
    /// Called when a run saved a quick sign-in, or one was taken back (the stage looks again).
    static var onOffersChanged: (() -> Void)?

    /// Starts `script` on `sim` and shows its window. Manual runs may take up to ten minutes.
    @discardableResult
    static func start(_ script: Scripts.Script, on sim: Simulator, worktree: URL?, relativeTo parent: NSWindow?) -> ScriptWindow? {
        guard let run = ScriptRun(script: script, sim: sim, worktree: worktree) else {
            let a = NSAlert()
            a.messageText = "\(sim.name) is not ready for a script yet"
            a.informativeText = "Wait until the simulator shows the app, then run \(script.name) again."
            if let parent { a.beginSheetModal(for: parent) } else { a.runModal() }
            return nil
        }
        let w = ScriptWindow(script: script, simName: sim.name, run: run)
        w.sim = sim
        w.present(relativeTo: parent)
        w.begin()
        return w
    }

    /// A window with the output of a run that has ended, as a quick sign-in's failure shows it.
    static func showFinished(script: Scripts.Script, simName: String, outcome: ScriptRun.Outcome, relativeTo parent: NSWindow?) {
        let w = ScriptWindow(script: script, simName: simName, run: nil)
        w.present(relativeTo: parent)
        outcome.output.forEach(w.append)
        w.done(outcome)
    }

    private func present(relativeTo parent: NSWindow?) {
        Self.open.append(self)
        showWindow(nil)
        if let parent, let win = window {
            let f = parent.frame
            win.setFrameTopLeftPoint(NSPoint(x: f.maxX - win.frame.width - 24, y: f.maxY - 80))
        }
    }

    private init(script: Scripts.Script, simName: String, run: ScriptRun?) {
        self.run = run
        self.script = script
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 320),
                             styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        window.title = "\(script.name) on \(simName)"
        window.isFloatingPanel = false
        window.hidesOnDeactivate = false
        super.init(window: window)
        window.delegate = self

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        text.isEditable = false
        text.isRichText = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityLabel("Script output")
        stop.target = self
        stop.action = #selector(stopOrClose(_:))
        stop.bezelStyle = .rounded
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail

        undoOffer.target = self
        undoOffer.action = #selector(takeBackOffer(_:))
        undoOffer.bezelStyle = .rounded
        undoOffer.isHidden = true
        undoOffer.toolTip = "Don't show a sign-in button for this script on this screen"
        let bar = NSStackView(views: [status, undoOffer, stop])
        bar.orientation = .horizontal
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [scroll, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 10, right: 12)
        stack.spacing = 8
        scroll.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = stack
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bar.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func begin() {
        guard let run else { return }
        run.onLine = { [weak self] line in self?.append(line) }
        let sim = self.sim
        let simID = sim.map(ObjectIdentifier.init)
        if let simID { QuickSignIn.scriptRunning.insert(simID) }
        DispatchQueue.global(qos: .userInitiated).async {
            // The screen it starts from: a sign-in it leaves becomes a quick sign-in (SignInOffers).
            let before = sim.flatMap(SignInOffers.capture)
            let o = run.runSync(timeout: 600)
            var after: SignInOffers.Print?
            // Whether it still runs is the main thread's to say.
            if o.code == 0, o.failure == nil, before?.looksLikeSignIn == true, let sim, DispatchQueue.main.sync(execute: { sim.isAlive }) { after = SignInOffers.capture(sim) }
            DispatchQueue.main.async { [weak self] in
                if let simID { QuickSignIn.scriptRunning.remove(simID) }
                self?.done(o)
                if let before, let after, !before.matches(after) { self?.offer(on: before) }
            }
        }
    }

    /// The run signed in from `screen` and left it: that screen offers the script from now on, once it is saved.
    private func offer(on screen: SignInOffers.Print) {
        guard SignInOffers.shared.add(script, on: screen), let saved = SignInOffers.shared.offers.last else { return }
        savedOffer = saved
        status.stringValue = "Finished · this sign-in screen now shows a button that runs \(script.name)"
        status.toolTip = status.stringValue
        undoOffer.isHidden = false
        Self.onOffersChanged?()
        NSAccessibility.post(element: status, notification: .announcementRequested, userInfo: [.announcement: status.stringValue])
    }

    @objc private func takeBackOffer(_ sender: Any?) {
        guard let o = savedOffer else { return }
        SignInOffers.shared.remove(o)
        savedOffer = nil
        undoOffer.isHidden = true
        status.stringValue = "Finished"
        Self.onOffersChanged?()
    }

    private func append(_ line: String) {
        let attr = NSAttributedString(string: line + "\n", attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.textColor])
        text.textStorage?.append(attr)
        text.scrollToEndOfDocument(nil)
    }

    private func done(_ o: ScriptRun.Outcome) {
        finished = true
        stop.title = "Close"
        if let f = o.failure { status.stringValue = f }
        else if o.cancelled { status.stringValue = "Stopped" }
        else if o.timedOut { status.stringValue = "Stopped after 10 minutes" }
        else if o.code == 0 { status.stringValue = "Finished" }
        else { status.stringValue = "Failed (exit \(o.code ?? -1))" }
        status.textColor = (o.code == 0 && o.failure == nil) ? .secondaryLabelColor : .systemRed
        NSAccessibility.post(element: status, notification: .announcementRequested, userInfo: [.announcement: status.stringValue])
    }

    @objc private func stopOrClose(_ sender: Any?) {
        if finished { window?.close() } else { run?.cancel(); status.stringValue = "Stopping…" }
    }

    func windowWillClose(_ notification: Notification) {
        if !finished { run?.cancel() }
        Self.open.removeAll { $0 === self }
    }
}
