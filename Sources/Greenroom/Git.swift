import CoreServices
import Foundation

/// Git through `/usr/bin/git`, always off the main thread and off the shared thread pools: a worktree's list, its
/// branch, head, whether it has changes and how far ahead of its upstream it is, and a merge base. Nothing here
/// writes to a repository.
enum Git {
    struct Worktree: Equatable {
        var path: URL
        var head: String
        var branch: String?
        var isBare = false
        var isPrunable = false
    }

    struct State: Equatable {
        var branch: String?
        var head: String
        var dirty: Bool
        var ahead: Int
        /// The newest of the head commit's date and the modified times of the changed files.
        var sourcesDate: Date?
    }

    private static let git = URL(fileURLWithPath: "/usr/bin/git")

    /// Whether `/usr/bin/git` is a real git: without the Command Line Tools it is a stub that offers to install them.
    /// Found out once, with `xcode-select -p`; nothing runs git again when it is not.
    static let available: Bool = {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["-p"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        // Waits without waitUntilExit, which runs the run loop: on the main thread that let layout and table callbacks
        // run inside this initializer, and anything there that asked for `available` again re-entered it.
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        guard (try? p.run()) != nil else { return false }
        done.wait()
        return p.terminationStatus == 0
    }()

    /// Switches off what a repository's own configuration could use to run a program: its fsmonitor hook and its hooks.
    private static let safe = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"]

    /// Who waits for a call. A pass over every worktree (the sidebar's refresh) is `.scan`: it is asked for by
    /// nobody in particular and comes in hundreds, so it takes turns behind everything else (`GitTurns`).
    enum Lane { case caller, scan }

    /// How many git processes run at once, and how many of them a scan may be. Calls beyond that wait their turn.
    static let width = max(4, ProcessInfo.processInfo.activeProcessorCount)
    static let scanWidth = max(2, width / 2)
    static let turns = GitTurns(width: width, scanWidth: scanWidth)
    /// The timeouts' own queue. On a global queue a timeout waits for a free thread of the shared pool, which is
    /// what a pile of slow calls uses up: under such a pile a 1 s timeout was seen to fire after 60 s.
    private static let timeouts = DispatchQueue(label: "greenroom-git-timeouts", qos: .userInitiated)

    /// Runs git in `dir` and gives its standard output, or nil when it failed or took longer than `timeout`.
    static func run(_ args: [String], in dir: URL, lane: Lane = .caller, timeout: TimeInterval = 20) async -> String? {
        guard available else { return nil }
        return await exec(git, safe + args, in: dir, lane: lane, timeout: timeout, named: "git " + (args.first ?? ""))
    }

    /// Runs a program as `run` runs git: when its turn comes, on a thread of its own, stopped after `timeout`
    /// (counted from its start). Never on the shared thread pools: a call blocks its thread until the program ends,
    /// and a few hundred of them at once (86 worktrees, five calls each) left no thread for anything else that
    /// uses the pool, an agent's call included (issue 112).
    /// `named` is what a recording calls the run (Signpost): the program, and git's subcommand; never its other arguments.
    static func exec(_ program: URL, _ args: [String], in dir: URL, lane: Lane = .caller, timeout: TimeInterval = 20, named: String? = nil) async -> String? {
        await withCheckedContinuation { cont in
            turns.run(lane) {
                let p = Process()
                p.executableURL = program
                p.arguments = args
                p.currentDirectoryURL = dir
                var env = ProcessInfo.processInfo.environment
                env["GIT_OPTIONAL_LOCKS"] = "0"      // reading status must not take the index lock a commit needs
                env["GIT_TERMINAL_PROMPT"] = "0"
                env["LC_ALL"] = "C"
                p.environment = env
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                guard (try? p.run()) != nil else { cont.resume(returning: nil); return }
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                timeouts.asyncAfter(deadline: .now() + timeout, execute: killer)
                let data = Signpost.interval("Program run", detail: named ?? program.lastPathComponent) { () -> Data in
                    let data = out.fileHandleForReading.readDataToEndOfFile()
                    p.waitUntilExit()
                    return data
                }
                killer.cancel()
                cont.resume(returning: p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil)
            }
        }
    }

    /// The main checkout of the repository `folder` is in (the folder itself, or one of its worktrees), or nil when
    /// it is not in a repository with a working tree.
    static func mainCheckout(of folder: URL) async -> URL? {
        guard let out = await run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: folder) else { return nil }
        let common = URL(fileURLWithPath: out.trimmingCharacters(in: .whitespacesAndNewlines))
        if common.lastPathComponent == ".git" { return common.deletingLastPathComponent() }
        // A git submodule's common dir is `<super>/.git/modules/<name>` (not bare): its own toplevel is its checkout.
        guard await run(["rev-parse", "--is-bare-repository"], in: folder)?.trimmingCharacters(in: .whitespacesAndNewlines) == "false" else { return nil }
        return await toplevel(of: folder)
    }

    /// `git rev-parse --show-toplevel`: the root of the worktree `folder` is in, symlinks resolved, or nil when it
    /// is in no working tree.
    static func toplevel(of folder: URL) async -> URL? {
        guard let out = await run(["rev-parse", "--path-format=absolute", "--show-toplevel"], in: folder) else { return nil }
        let path = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    }

    /// The git folder every worktree of the repository `folder` is in shares: what says two folders are of one repository.
    static func commonDir(containing folder: URL) async -> String? {
        guard let out = await run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: folder) else { return nil }
        return URL(fileURLWithPath: out.trimmingCharacters(in: .whitespacesAndNewlines)).resolvingSymlinksInPath().path
    }

    static func commonDir(of root: URL) -> URL { root.appendingPathComponent(".git", isDirectory: true) }

    static func parseWorktrees(_ porcelain: String) -> [Worktree] {
        var out: [Worktree] = []
        for block in porcelain.components(separatedBy: "\n\n") {
            var w = Worktree(path: URL(fileURLWithPath: "/"), head: "")
            var seen = false
            for line in block.split(separator: "\n") {
                if line.hasPrefix("worktree ") { w.path = URL(fileURLWithPath: String(line.dropFirst(9)), isDirectory: true); seen = true }
                else if line.hasPrefix("HEAD ") { w.head = String(line.dropFirst(5)) }
                else if line.hasPrefix("branch ") {
                    let ref = String(line.dropFirst(7))
                    w.branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst(11)) : ref
                }
                else if line == "bare" { w.isBare = true }
                else if line.hasPrefix("prunable") { w.isPrunable = true }
            }
            if seen { out.append(w) }
        }
        return out
    }

    /// `git worktree list --porcelain`: the main checkout first, then the linked worktrees. Bare entries and
    /// worktrees whose folder is gone are left out.
    static func worktrees(of repo: URL, lane: Lane = .caller) async -> [Worktree] {
        guard let out = await run(["worktree", "list", "--porcelain"], in: repo, lane: lane) else { return [] }
        return parseWorktrees(out)
            .filter { !$0.isBare && !$0.isPrunable && FileManager.default.fileExists(atPath: $0.path.path) }
            .map { var w = $0; w.path = w.path.resolvingSymlinksInPath(); return w }
    }

    /// A worktree's branch, head, changes, commits ahead of its upstream, and the date of its newest source change.
    static func state(of worktree: URL, lane: Lane = .caller) async -> State? {
        async let headOut = run(["rev-parse", "HEAD"], in: worktree, lane: lane)
        async let branchOut = run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: worktree, lane: lane)
        async let aheadOut = run(["rev-list", "--count", "@{upstream}..HEAD"], in: worktree, lane: lane)   // fails with no upstream: 0
        async let dateOut = run(["log", "-1", "--format=%ct"], in: worktree, lane: lane)
        async let statusOut = run(["status", "--porcelain=v1", "-z"], in: worktree, lane: lane, timeout: 8)
        let head = (await headOut?.trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
        let branch = await branchOut?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Freshly initialized repositories have an unborn HEAD (branch exists, no commits yet).
        guard !head.isEmpty || (branch?.isEmpty == false) else { return nil }
        let ahead = Int((await aheadOut)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
        var newest = (await dateOut).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.map { Date(timeIntervalSince1970: $0) }
        let status = await statusOut ?? ""
        let entries = status.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        // "XY path" records; a rename or copy is followed by its source path as a record of its own.
        var changed: [String] = []
        var skip = false
        for e in entries {
            if skip { skip = false; continue }
            guard e.count > 3 else { continue }
            changed.append(String(e.dropFirst(3)))
            if e.hasPrefix("R") || e.hasPrefix("C") { skip = true }
        }
        for rel in changed.prefix(500) {
            let f = worktree.appendingPathComponent(rel)
            if let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d > (newest ?? .distantPast) { newest = d }
        }
        return State(branch: branch?.isEmpty == false ? branch : nil, head: head, dirty: !changed.isEmpty, ahead: ahead, sourcesDate: newest)
    }

    /// The remote's default branch as it was last fetched (`origin/HEAD`), or nil when that is not known.
    static func remoteDefault(of repo: URL) async -> String? {
        let head = (await run(["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"], in: repo))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !head.isEmpty, await isCommit("refs/remotes/" + head, in: repo) else { return nil }   // it can name a branch that is gone
        return head
    }

    /// What the base of `ws` should be instead, when it was stored before the default branch was looked for ("origin/main"
    /// whatever the repository has) and there is no such branch. Nil for a base that is there, or any other: the person's.
    static func correctedBase(of ws: Workspace) async -> String? {
        // Asked so that a git that failed (nil) is not taken for a branch that is not there ("").
        guard ws.baseRef == Workspace.usualBase,
              let found = await run(["for-each-ref", "--format=%(refname)", "refs/remotes/" + ws.baseRef], in: ws.root), found.isEmpty,
              let base = await defaultBase(of: ws.root), base != ws.baseRef else { return nil }
        return base
    }

    /// What an agent is told of the base of `ws`: that it is not there, or that the remote's default branch is another.
    /// Nil when there is nothing to say.
    static func baseNote(of ws: Workspace) async -> String? {
        var there = false
        for ref in ws.baseRefs where !there { there = await isCommit(ref, in: ws.root) }
        if !there {
            let other = await defaultBase(of: ws.root).map { "the default branch is \($0)" } ?? "git fetch gets a branch the remote has"
            return "there is no such branch or commit here; \(other), and workspace base_ref changes it"
        }
        guard let remote = await remoteDefault(of: ws.root), remote != ws.baseRef, remote != "origin/" + ws.baseRef else { return nil }
        return "the remote's default branch is \(remote); workspace base_ref changes it"
    }

    /// What a change in this repository is compared with when nobody chose: the remote's default branch
    /// (`origin/HEAD`), else its main or master, else (with no remote called origin) the local one, named as the
    /// remote's it becomes once pushed (see `Workspace.baseRefs`). Nil when there is none. Reads what is fetched; no network.
    static func defaultBase(of repo: URL) async -> String? {
        if let head = await remoteDefault(of: repo) { return head }
        let remote = (await run(["remote"], in: repo) ?? "").split(whereSeparator: \.isNewline).contains("origin")
        for name in ["main", "master"] where await isCommit((remote ? "refs/remotes/origin/" : "refs/heads/") + name, in: repo) { return "origin/" + name }
        return nil
    }

    static func isCommit(_ ref: String, in dir: URL) async -> Bool {
        guard !ref.hasPrefix("-") else { return false }
        return await run(["rev-parse", "--verify", "--quiet", ref + "^{commit}"], in: dir) != nil
    }

    /// The commit two refs last had in common (what a pull request from `a` against `b` would show), or nil.
    static func mergeBase(_ a: String, _ b: String, in dir: URL) async -> String? {
        guard !a.hasPrefix("-"), !b.hasPrefix("-"), let out = await run(["merge-base", "--", a, b], in: dir) else { return nil }
        let sha = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : sha
    }
}

/// Whose turn it is to run git (`Git.exec`). At most `width` calls run at once, each on a thread of its own, and at
/// most `scanWidth` of them belong to a scan. A waiting caller starts before a waiting scan, so a call a person or
/// an agent waits for is never behind a pass over every worktree.
final class GitTurns: @unchecked Sendable {
    let width: Int
    let scanWidth: Int
    private let lock = NSLock()
    private var running = 0
    private var scanning = 0
    private var callers: [() -> Void] = []
    private var scans: [() -> Void] = []
    private var most = (all: 0, scans: 0)
    /// The most that ran at once, in all and of scans (the check reads them).
    var peak: (all: Int, scans: Int) { lock.lock(); defer { lock.unlock() }; return most }

    init(width: Int, scanWidth: Int) {
        self.width = max(1, width)
        self.scanWidth = min(max(1, scanWidth), self.width)
    }

    /// Runs `job` when its turn comes. `job` blocks until its work is done: that is what holds the turn.
    func run(_ lane: Git.Lane, _ job: @escaping () -> Void) {
        lock.lock()
        if lane == .scan { scans.append(job) } else { callers.append(job) }
        let next = admit()
        lock.unlock()
        next.forEach(start)
    }

    /// The jobs that may start now, counted as running. With the lock held.
    private func admit() -> [(Git.Lane, () -> Void)] {
        var out: [(Git.Lane, () -> Void)] = []
        while running < width {
            if !callers.isEmpty {
                out.append((.caller, callers.removeFirst()))
            } else if !scans.isEmpty, scanning < scanWidth {
                out.append((.scan, scans.removeFirst()))
                scanning += 1
            } else {
                break
            }
            running += 1
        }
        most = (max(most.all, running), max(most.scans, scanning))
        return out
    }

    private func start(_ lane: Git.Lane, _ job: @escaping () -> Void) {
        let thread = Thread { [self] in
            job()
            lock.lock()
            running -= 1
            if lane == .scan { scanning -= 1 }
            let next = admit()
            lock.unlock()
            next.forEach(start)
        }
        thread.name = lane == .scan ? "greenroom-git-scan" : "greenroom-git"
        thread.start()
    }
}

/// Reports, through FSEvents, when worktrees come or go, or when a worktree's `HEAD` or a branch moves: the
/// repository's `.git` folder is watched and only those paths count. No polling.
final class WorktreeWatcher {
    let repo: URL
    /// On the main thread.
    var onChange: (() -> Void)?

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "greenroom-worktreewatch", qos: .utility)
    private var pending: DispatchWorkItem?

    init(repo: URL) { self.repo = repo }

    deinit { stop() }

    @discardableResult
    func start() -> Bool {
        guard stream == nil else { return true }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let me = Unmanaged<WorktreeWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            me.changed(Array(list.prefix(count)))
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        let git = Git.commonDir(of: repo).resolvingSymlinksInPath().path
        guard let s = FSEventStreamCreate(nil, callback, &context, [git] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags) else { return false }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else { FSEventStreamInvalidate(s); FSEventStreamRelease(s); return false }
        stream = s
        return true
    }

    func stop() {
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            stream = nil
        }
        queue.sync { pending?.cancel(); pending = nil }
    }

    /// Whether a path under `.git` says a worktree appeared, went, switched branch or got a commit.
    static func matters(_ path: String) -> Bool {
        if path.contains("/objects/") { return false }
        if path.hasSuffix("/HEAD") || path.hasSuffix("/HEAD.lock") { return true }
        if path.contains("/refs/heads/") { return true }
        if path.contains("/worktrees/") { return true }
        return false
    }

    /// On the event queue.
    private func changed(_ paths: [String]) {
        guard paths.contains(where: Self.matters) else { return }
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in DispatchQueue.main.async { self?.onChange?() } }
        pending = item
        queue.asyncAfter(deadline: .now() + 0.3, execute: item)
    }
}
