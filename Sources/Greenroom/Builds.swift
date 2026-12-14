import Foundation

/// One build of one session: queued, running, or finished (kept until the next one starts, for its log and reason).
final class BuildJob {
    enum State: Equatable {
        case queued
        case running
        case built(Build)
        case failed(String)
        case cancelled
    }

    let id = UUID()
    /// The worktree's path: a session's identity.
    let session: String
    let workspace: URL
    let title: String
    let recipeName: String
    let source: Build.Source
    /// The commit it builds: the session's head when it was asked for, then the tree's when it started. A failure
    /// is that commit's, not the session's once it has moved on (issue 248: a CI run cancelled because a newer push
    /// superseded it was shown as the newer commit's failure).
    fileprivate(set) var sha: String
    /// The session's head when it was asked for: the row may not have caught up with a commit the tree has when
    /// the job starts, and its failure is shown against either.
    let askedSHA: String
    private(set) var state: State = .queued
    private(set) var lines: [String] = []
    let started = Date()
    var run: RecipeRun?
    fileprivate var cancelRequested = false
    /// The person paused it while it ran: its recipe is ended, and the job goes back to the queue, held.
    fileprivate var pauseRequested = false
    /// Its place in the job queue (Jobs.swift).
    fileprivate(set) var ticket: QueueJob?
    /// The recipe is done and its APK is being filed: a cancel now is honoured before the hand-off.
    fileprivate var handingOff = false
    fileprivate var recipe: Recipe
    fileprivate var module: String
    fileprivate var variant: String
    fileprivate var out: URL
    fileprivate var logFile: URL
    /// The workspace's recipe settings, as the recipe's environment (RecipeSettings.swift).
    fileprivate var extra: [String: String]
    /// The name its task count is remembered under (`BuildTaskCounts`), once it has started.
    fileprivate var taskCounts: String?
    /// A sandbox the remote recipe made from a template (it says so in a line of its log).
    fileprivate(set) var createdSandbox: String?
    /// The worktree had changes that were not committed when it started: what it built is then no commit's, and
    /// whether its result still stands is told by when the sources last changed (HeadStatus.swift, #250).
    fileprivate(set) var dirty = false
    /// Pull request metadata associated with this session at launch time, if any.
    fileprivate var prNumber: Int?
    fileprivate var prTitle: String?
    fileprivate var prURL: String?
    fileprivate var prState: String?

    init(session: Session, workspace: Workspace, recipeName: String, recipe: Recipe, store: SessionStore, environment: [String: String] = [:]) {
        self.session = session.worktree.path
        self.workspace = workspace.root
        self.title = session.title
        self.recipeName = recipeName
        self.source = Recipe.source(ofRecipeNamed: recipeName)
        self.sha = session.head
        self.askedSHA = session.head
        self.recipe = recipe
        self.module = workspace.module ?? ""
        self.variant = workspace.variant
        self.prNumber = session.prNumber
        self.prTitle = session.prTitle
        self.prURL = session.prURL?.absoluteString
        self.prState = session.prState
        self.extra = workspace.recipeEnvironment.merging(environment) { _, new in new }
        let work = store.root.appendingPathComponent("sessions/work/\(session.slot)", isDirectory: true)
        self.out = work.appendingPathComponent("app.apk")
        self.logFile = work.appendingPathComponent("build.log")
    }

    var isActive: Bool { state == .queued || state == .running }
    var lastLine: String? { lines.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
    var failure: String? { if case .failed(let why) = state { return why }; return nil }
    var shortSHA: String { String(sha.prefix(7)) }
    /// Whether it builds the commit `head`: a job whose commit is not known is taken to.
    func builds(_ head: String) -> Bool { sha.isEmpty || head.isEmpty || sha == head || askedSHA == head }
    /// Its failure, when it is one of the session's commit as it is now: a failure of a commit the session has moved
    /// on from is kept in its log and in Jobs, and turns nothing red.
    func failure(at head: String) -> String? { builds(head) ? failure : nil }

    fileprivate func set(_ s: State) { state = s }
    fileprivate func append(_ l: String) {
        lines.append(l)
        if lines.count > 5000 { lines.removeFirst(lines.count - 5000) }
    }
}

/// The builds: one build at a time per workspace (Gradle's daemon and caches are shared by its worktrees),
/// builds of different workspaces may overlap. When each one starts is the job queue's decision (`JobQueue`, a lane
/// per workspace): the person can hold, reorder and cancel them there. A finished recipe becomes a `Build` in the
/// store, handed to the session, whose simulator then reloads through `SessionsController.adopt`. A failure keeps
/// the last good build.
final class Builds {
    private weak var sessions: SessionsController?
    /// The newest job of each session (by worktree path): active, or finished with its log.
    private(set) var jobs: [String: BuildJob] = [:]
    private var running: [String: BuildJob] = [:]   // by workspace path

    /// Told on the main thread when a job's state changed (not for each line: see `onLine`).
    var onChange: (() -> Void)?
    /// Told on the main thread for each log line of a job.
    var onLine: ((BuildJob, String) -> Void)?
    /// Told when a build is filed and the session handed it, on the main thread.
    var onBuilt: ((BuildJob, Build) -> Void)?

    init(sessions: SessionsController) { self.sessions = sessions }

    func job(for session: Session) -> BuildJob? { jobs[session.worktree.path] }
    /// Whether a recipe of this workspace is running now (Evidence holds its walks back meanwhile).
    func isBuilding(workspace: String) -> Bool { running[workspace] != nil }
    func isBuilding(_ worktree: String) -> Bool { jobs[worktree]?.isActive ?? false }

    // MARK: Start and cancel

    /// Queues a build of `session` with the recipe named (the workspace's default when nil). Gives the job, or nil
    /// when there is nothing to run (and says why through `error`).
    @discardableResult
    func start(_ session: Session, workspace: Workspace, recipeName: String? = nil, store: SessionStore, environment: [String: String] = [:], error: (String) -> Void = { _ in }) -> BuildJob? {
        if let j = jobs[session.worktree.path], j.isActive { error("\(session.title) is already building"); return nil }
        let name = recipeName ?? workspace.defaultRecipeName
        guard let recipe = workspace.recipe(named: name) else { error("There is no recipe called \(name)"); return nil }
        if let why = workspace.refusal(forRecipe: name) { error(why); return nil }   // the remote recipe needs the person's yes
        let job = BuildJob(session: session, workspace: workspace, recipeName: name, recipe: recipe, store: store, environment: environment)
        jobs[job.session] = job
        WorkStore.shared.ask(job.session, nil)   // a build is under way: a yes the agent waited for was given, or is no longer wanted
        job.append("queued: \(name) for \(session.title)")
        let ticket = QueueJob(kind: .build, title: "Build \(session.title)", owner: job.session, lane: "build:" + job.workspace.path, detail: "\(name) recipe")
        ticket.pauseTip = "Stop the build and keep it in the queue. Resuming builds again; Gradle reuses what it had finished."
        ticket.begin = { [weak self, weak job] in
            guard let self, let job else { return }
            self.launch(job, store: store, session: session)
        }
        ticket.onCancel = { [weak self, weak job] in
            guard let self, let job, self.jobs[job.session] === job else { return }
            self.cancel(job.session)
        }
        ticket.onPause = { [weak self, weak job] in
            guard let self, let job, self.jobs[job.session] === job else { return "That build is over." }
            return self.pause(job)
        }
        job.ticket = ticket
        onChange?()
        JobQueue.shared.submit(ticket)
        return job
    }

    /// Ends a job: a queued one is dropped, a running one has its whole process group ended.
    /// For the app quitting: every running recipe's group gets SIGTERM at once, then SIGKILL after one shared grace.
    func terminateAll() {
        let active = jobs.values.filter(\.isActive)
        for job in active { job.cancelRequested = true }
        RecipeRun.killNow(active.compactMap(\.run))
        Bases.killAll()
    }

    func cancel(_ worktree: String) {
        guard let job = jobs[worktree], job.isActive else { return }
        if job.state == .queued {
            job.set(.cancelled)
            onChange?()
            if let t = job.ticket { JobQueue.shared.finish(t, .cancelled) }
        } else {
            job.cancelRequested = true
            if !job.handingOff { job.run?.cancel() }   // the run's completion does the rest
        }
    }

    /// Pauses a running build: its recipe is ended (a Gradle daemon would not stop for less) and the job goes back
    /// to the queue, held, to be built again when the person resumes it. Gives why not, when it cannot be.
    private func pause(_ job: BuildJob) -> String? {
        guard job.state == .running, !job.cancelRequested else { return "\(job.title) is not building now." }
        guard !job.handingOff else { return "\(job.title) is built already: its APK is being filed." }
        guard !job.pauseRequested else { return nil }
        job.pauseRequested = true
        if let t = job.ticket { JobQueue.shared.update(t, detail: "pausing…") }
        job.run?.cancel()   // the run's completion does the rest
        return nil
    }

    // MARK: Running

    /// The queue's go-ahead for a job: its workspace's lane is free.
    private func launch(_ job: BuildJob, store: SessionStore, session: Session?) {
        guard job.state == .queued else { return }
        running[job.workspace.path] = job
        job.set(.running)
        onChange?()
        let hint = session
        Task { @MainActor in
            // What the tree is now, not what the row showed a while ago.
            let wt = URL(fileURLWithPath: job.session, isDirectory: true)
            let state = await Git.state(of: wt)
            let sha = state?.head ?? hint?.head ?? ""
            if !sha.isEmpty { job.sha = sha }
            let ref = state?.branch ?? hint?.branch ?? ""
            let dirty = state?.dirty ?? true   // not read is not clean: a build filed as its commit's would stand for it (issue 244)
            job.dirty = dirty
            var extra = job.extra
            if let slug = await GitHubRemote.repoSlug(for: wt) { extra["GREENROOM_REPO_SLUG"] = slug }
            let rj = RecipeJob(worktree: wt, repo: job.workspace, ref: ref, sha: sha, dirty: dirty, module: job.module, variant: job.variant, out: job.out,
                               prNumber: job.prNumber, prTitle: job.prTitle, prURL: job.prURL, prState: job.prState, extra: extra)
            let run = RecipeRun(recipe: job.recipe, job: rj)
            // How many tasks the last build like this one ran: what this one's count is held against.
            let counts = BuildTaskCounts.name(workspace: job.workspace.path, recipe: job.recipeName, module: job.module, variant: job.variant)
            run.expectedTasks = BuildTaskCounts.expected(counts)
            job.taskCounts = counts
            job.run = run
            if job.cancelRequested || job.pauseRequested {
                self.finish(job, outcome: .cancelled, store: store, sha: sha, ref: ref, dirty: dirty)
                return
            }
            run.onLine = { [weak self, weak job] line in
                guard let self, let job else { return }
                job.append(line)
                if let t = job.ticket, !job.pauseRequested { JobQueue.shared.update(t, detail: line) }
                if line.hasPrefix("greenroom: sandbox-created ") { job.createdSandbox = String(line.dropFirst(27)).trimmingCharacters(in: .whitespaces) }
                self.onLine?(job, line)
            }
            run.onProgress = { [weak job] progress in
                if let job, let t = job.ticket, !job.pauseRequested { JobQueue.shared.update(t, progress: .some(progress)) }
            }
            run.start { [weak self] outcome in
                self?.finish(job, outcome: outcome, store: store, sha: sha, ref: ref, dirty: dirty)
            }
        }
    }

    private func finish(_ job: BuildJob, outcome: RecipeOutcome, store: SessionStore, sha: String, ref: String, dirty: Bool) {
        let work = job.logFile.deletingLastPathComponent()
        let log = job.run?.logText ?? (job.lines.joined(separator: "\n") + "\n")
        // The remote recipe made a sandbox from a template: keep its id in the workspace's settings, so the next build resumes it.
        if let made = job.createdSandbox { sessions?.noteCreatedSandbox(made, workspaceRoot: job.workspace.path) }
        let release = { [self] in
            if running[job.workspace.path] === job { running[job.workspace.path] = nil }
            onChange?()
            guard let t = job.ticket else { return }
            switch job.state {
            case .built: JobQueue.shared.finish(t, .done, detail: "built with the \(job.recipeName) recipe")
            // Jobs keeps it after a newer build of the session replaced it here: it says which commit it was of.
            case .failed(let why): JobQueue.shared.finish(t, .failed(job.sha.isEmpty || why.contains(job.shortSHA) ? why : why + " (\(job.shortSHA))"))
            default: JobQueue.shared.finish(t, .cancelled)
            }
        }
        switch outcome {
        case .cancelled where job.pauseRequested && !job.cancelRequested:
            // Paused, not cancelled: back to the queue, held. Nothing of the build so far is filed.
            let note = "paused: the build was stopped and waits in the queue. Resuming builds again; Gradle reuses what it had finished."
            job.append(note)
            onLine?(job, note)
            job.pauseRequested = false
            job.run = nil
            job.set(.queued)
            if running[job.workspace.path] === job { running[job.workspace.path] = nil }
            onChange?()
            if let t = job.ticket { JobQueue.shared.requeue(t, held: true, detail: "stopped; resuming builds again") }
        case .cancelled:
            let note = "cancelled. A Gradle daemon the recipe started may finish its current task."
            job.append(note)
            onLine?(job, note)
            job.set(.cancelled)
            try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try? log.write(to: job.logFile, atomically: true, encoding: .utf8)
            release()
        case .failed(let why):
            job.set(.failed(why))
            try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try? log.write(to: job.logFile, atomically: true, encoding: .utf8)
            release()
        case .built:
            let out = job.out, source = job.source
            let prNumber = job.run?.resolvedPRNumber ?? job.prNumber
            if let name = job.taskCounts, let run = job.run { BuildTaskCounts.note(run.tasksRun, for: name) }
            // The recipe is over; what is left (the APK is hashed and filed) has no measure.
            if let t = job.ticket { JobQueue.shared.update(t, detail: "filing the APK", progress: .some(nil)) }
            job.handingOff = true
            DispatchQueue.global(qos: .utility).async { [weak self] in
                // Hashing and cloning a big APK is off the main thread.
                // CI built the pushed commit, whatever the worktree has changed since.
                let build = store.record(apk: out, source: source, sha: sha.isEmpty ? nil : sha, ref: ref.isEmpty ? nil : ref, dirty: source == .ci ? false : dirty, date: Date(), prNumber: prNumber)
                if let build {
                    store.note(build: build.key, of: job.session)
                    try? log.write(to: store.folder(of: build.key).appendingPathComponent("build.log"), atomically: true, encoding: .utf8)
                }
                try? FileManager.default.removeItem(at: out)
                DispatchQueue.main.async {
                    guard let self else { return }
                    if build != nil, job.cancelRequested {
                        // Cancel came while the APK was being filed: honoured before the session is handed it.
                        let note = "cancelled before the build was adopted: it is kept in the store, the session keeps running its previous build"
                        job.append(note)
                        self.onLine?(job, note)
                        job.set(.cancelled)
                    } else if let build {
                        job.set(.built(build))
                        self.sessions?.adopt(build, forWorktree: job.session)
                        self.onBuilt?(job, build)
                    } else {
                        job.set(.failed("The APK could not be stored"))
                    }
                    release()
                }
            }
        }
    }
}
