import AppKit

/// Where the commit a session is at stands with its APK (#250): queued, building, failed, built, or nothing yet.
/// Worked out once, by `SessionsController.headStatus(for:)`, and read by every place that says it: the sidebar's
/// card (its group through `facts`, its Build mark through `loop`, its last line), the stage of a session with no
/// simulator, and the Session panel. Each used to look at the build queue and the CI watch by itself and in its own
/// order, so a card could say Working beside a red Build mark while the new APK compiled.
///
/// What keeps them from disagreeing again is `judge`'s one rule: only what is of the head commit sets the state. A
/// job that ended for another commit, and CI's runs of one, are previous builds (`SessionPanelState.previous`):
/// listed in neutral words, and never the state.
struct HeadStatus: Equatable {
    enum Phase: String {
        /// Nothing built, and nothing under way.
        case none
        /// A build of it waits in the job queue.
        case queued
        /// Its APK is being made: a recipe runs here, or CI builds it for a repository whose APKs come from CI.
        case building
        /// CI runs on it in a repository that fetches nothing from CI: its checks, with no APK to wait for.
        case checking
        case failed
        /// The remote recipe waits for the person's yes.
        case asked
        /// Its newest build is older than its sources.
        case stale
        case built
    }

    /// Where the whole of a failure is read: the session's build log, or a CI run's page in the person's browser
    /// (opened there, never fetched here).
    enum Link: Equatable { case log, url(String) }

    /// The commit's CI runs that are not its APK's.
    struct Checks: Equatable {
        var passed = 0
        var failed = 0
        var total = 0

        /// "9 of 11 passed", "9 of 11 passed · 1 failed".
        var words: String { "\(passed) of \(total) passed" + (failed > 0 ? " · \(failed) failed" : "") }
    }

    /// The session's newest job in the build queue: as much of it as the status is made from.
    struct Job: Equatable {
        enum State: Equatable { case queued, running, failed(String), cancelled, built }

        var state: State
        /// The commit it builds ("" when that was not known).
        var head: String
        var recipe: String
        var source: Build.Source = .local
        /// The worktree had changes that were not committed when it started: it built no commit.
        var dirty = false
        /// When it was queued or began to run, and when it ended.
        var since = Date()
        var ended: Date?
        /// Why it waits in the queue, as the queue says it.
        var waiting: String?
        /// How far it has got ("40%"), when it can say.
        var progress: String?
        /// The session's commit when it was asked for (`BuildJob.askedSHA`): the row may not have caught up with a
        /// commit the tree has when the job starts, and the job is that row's too.
        var asked = ""

        var active: Bool { state == .queued || state == .running }
        /// Whether it ended for other sources than the session has now. A job that built a commit is that commit's,
        /// whatever came after; one that names no commit is taken as the head's, as every job was before they did. A
        /// job that built a worktree with changes in it built no commit: it is superseded when the sources changed
        /// after it ended, as a build is stale when they did. (Committing, while it runs, the very changes it is
        /// building moves the head and changes nothing it built: its failure is still the session's.)
        func superseded(by head: String, sources: Date? = nil) -> Bool {
            guard !active else { return false }
            if dirty { return sources.map { $0 > (ended ?? since) } ?? false }
            return !self.head.isEmpty && !head.isEmpty && self.head != head && asked != head
        }
    }

    /// What is known of a session, from which its commit's status follows. Gathered on the main thread; `judge` is pure.
    struct Facts {
        var head: String
        var job: Job?
        /// What the CI watch holds for the worktree, of whichever commit: `judge` reads it only when it is the head's.
        var ci: CIWatch.Entry?
        /// The build that counts as the session's, and whether it is of its sources as they are.
        var build: Build?
        var buildCurrent = false
        /// The worktree has an APK among its own Gradle outputs.
        var outputs = false
        /// When the session's newest APK was made (a stored build or a Gradle output), and when its sources last changed.
        var built: Date?
        var sources: Date?
        /// The remote recipe was asked for and still has no yes.
        var askedRemote = false
        /// The repository's APKs come from CI, so a run on the commit is its APK on the way.
        var apkFromCI = false
        var now = Date()
    }

    /// The commit, short.
    var sha = ""
    var phase = Phase.none
    /// "Building APK", "Waiting to build", "Build failed", "CI is running", "CI failed": said first by every surface
    /// while it holds ("" when the commit's build is not what there is to say).
    var title = ""
    /// The Build step's few words: "local", "CI run 4812 · 3 min", "local failed", "ci · stale".
    var detail = ""
    /// What the sidebar says of a session it files under Working for this: "Building with local" (nil: nothing is under way).
    var working: String?
    /// Why it failed, in a line, and where the rest is read.
    var reason = ""
    var link: Link?
    /// Since when it has been under way.
    var since: Date?
    /// The APK's own line in the panel's Build step: "Compiling · 40%", "Building on CI", "Failed".
    var apk = ""
    /// Its other CI checks, when it has some.
    var checks: Checks?
    /// The session's newest build is of its sources as they are, whatever is under way: kept for `facts`, which
    /// would otherwise work it out a second time for the same row.
    var buildCurrent = false

    /// The APK of the commit is on its way.
    var pending: Bool { phase == .queued || phase == .building }
    /// The commit has no APK yet, or will have none: there is nothing of it to run or to review. A failure of CI
    /// in a repository that fetches no APK from it is not that: what was built here still stands.
    var withoutAPK: Bool { pending || (phase == .failed && !apk.isEmpty) }

    /// A commit's status, from what is known of its session. In the order things outrank each other: a build under
    /// way here; CI building its APK; a build of it that failed here; the remote recipe's yes; CI checking it; CI
    /// having failed on it; and last the build there is. A job that ended for another commit, and the CI watch's
    /// entry while it is still of the commit before, are passed over: they are not this commit's.
    static func judge(_ f: Facts) -> HeadStatus {
        var st = HeadStatus(sha: String(f.head.prefix(7)))
        st.buildCurrent = f.buildCurrent
        let ci = f.ci.flatMap { $0.sha == f.head ? $0 : nil }
        if let others = ci?.others, !others.isEmpty {
            st.checks = Checks(passed: others.filter { !$0.active && !$0.failed }.count, failed: others.filter(\.failed).count, total: others.count)
        }
        if let job = f.job, job.active {
            st.detail = job.recipe
            st.since = job.since
            if job.state == .queued {
                st.phase = .queued
                st.title = "Waiting to build"
                st.working = "Waiting to build with \(job.recipe)"
                st.apk = "Queued" + (job.waiting.map { ": " + $0 } ?? "")
            } else {
                st.phase = .building
                st.title = "Building APK"
                st.working = "Building with \(job.recipe)"
                // The ci recipe compiles nothing: it waits for CI's run and fetches what that made.
                st.apk = (job.source == .ci ? "Fetching from CI" : "Compiling") + (job.progress.map { " · " + $0 } ?? "")
            }
            return st
        }
        // CI's runs on a commit whose APK is here already are checks: nothing more is fetched for it (CIWatch.settle).
        if f.apkFromCI, let ci, ci.active, f.build?.sha != ci.sha, let line = CIWatch.line(ci, now: f.now) {
            st.phase = .building
            st.title = "Building APK"
            st.detail = line
            st.working = line
            st.since = ci.runs.compactMap(\.created).min() ?? ci.first
            st.apk = "Building on CI"
            return st
        }
        // A build that failed here stands while nothing newer does: an APK made since (a build the agent ran by
        // itself, one the person linked) is what the session has now.
        if let job = f.job, case .failed(let why) = job.state, !job.superseded(by: f.head, sources: f.sources),
           !(f.built.map { $0 > (job.ended ?? job.since) } ?? false) {
            st.phase = .failed
            st.title = "Build failed"
            st.detail = "\(job.recipe) failed"
            st.reason = Self.sentence(Self.lastLine(why))
            st.link = .log
            st.apk = "Failed"
            return st
        }
        if f.askedRemote {
            st.phase = .asked
            st.detail = "needs your yes"
            return st
        }
        if let ci, ci.active, let line = CIWatch.line(ci, now: f.now) {
            st.phase = .checking
            st.title = "CI is running"
            st.detail = line
            st.working = line
            st.reason = f.build?.sha == ci.sha ? "Its APK is here already." : "No APK is fetched from CI for this repository."
            st.since = ci.runs.compactMap(\.created).min() ?? ci.first
            return st
        }
        // CI failed on the commit, and nothing built it since: a build of this very commit is what stands instead.
        if let ci, let bad = ci.failed, f.build?.sha != ci.sha, let line = CIWatch.line(ci, now: f.now) {
            st.phase = .failed
            st.title = f.apkFromCI ? "Build failed" : "CI failed"
            st.detail = line
            st.reason = "CI run \(bad.id)" + (bad.workflow.isEmpty ? "" : " (\(bad.workflow))") + " ended in \(bad.conclusion.isEmpty ? "failure" : bad.conclusion)."
            st.link = bad.url.map { .url($0) }
            st.apk = f.apkFromCI ? "Failed" : ""
            return st
        }
        if f.build != nil || f.outputs {
            let source = f.build.map { $0.source.rawValue } ?? "local"
            st.phase = f.buildCurrent ? .built : .stale
            st.detail = f.buildCurrent ? source : "\(source) · stale"
        }
        return st
    }

    /// The last line of a failure, which is the one that says it, without the mark Gradle puts before a task's.
    static func lastLine(_ why: String) -> String {
        let last = why.split(separator: "\n").last.map(String.init) ?? why
        return last.hasPrefix("> ") ? String(last.dropFirst(2)) : last
    }

    /// A reason as a sentence of its own: other sentences follow it.
    static func sentence(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last else { return "" }
        return ".!?".contains(last) ? t : t + "."
    }

    /// The Build step of the loop: the card's mark, the strip's and the panel's are this one.
    var step: LoopStep {
        switch phase {
        case .none: return LoopStep(name: "Build", state: .none, detail: "")
        case .queued, .building, .checking: return LoopStep(name: "Build", state: .going, detail: detail)
        case .failed: return LoopStep(name: "Build", state: .failed, detail: detail)
        case .asked, .stale: return LoopStep(name: "Build", state: .waiting, detail: detail)
        case .built: return LoopStep(name: "Build", state: .done, detail: detail)
        }
    }

    /// The lines of a build's log that say what went wrong, for the panel to show without the log being opened:
    /// the compiler's own (`e: …`, `… error: …`), else what Gradle says went wrong, else the log's last lines. At
    /// most four, a worktree's path taken off the front of a file's.
    static func excerpt(_ log: [String], worktree: String = "") -> [String] {
        func short(_ l: String) -> String {
            var s = l.trimmingCharacters(in: .whitespaces)
            if !worktree.isEmpty { s = s.replacingOccurrences(of: "file://" + worktree + "/", with: "").replacingOccurrences(of: worktree + "/", with: "") }
            return s.count > 220 ? String(s.prefix(219)) + "…" : s
        }
        let said = log.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let errors = said.filter { $0.hasPrefix("e: ") || $0.contains(": error: ") }
        if !errors.isEmpty { return errors.prefix(4).map(short) }
        if let at = said.lastIndex(where: { $0.hasPrefix("* What went wrong") }) {
            let after = said[(at + 1)...].prefix { !$0.hasPrefix("* ") }
            if !after.isEmpty { return after.prefix(4).map(short) }
        }
        return said.suffix(3).map(short)
    }
}

extension HeadStatus.Job {
    /// A job of the build queue, as the status reads it.
    init(_ job: BuildJob) {
        switch job.state {
        case .queued: state = .queued
        case .running: state = .running
        case .built: state = .built
        case .failed(let why): state = .failed(why)
        case .cancelled: state = .cancelled
        }
        head = job.sha
        asked = job.askedSHA
        recipe = job.recipeName
        source = job.source
        dirty = job.dirty
        since = job.ticket?.started ?? job.started
        ended = job.ticket?.ended
        if job.state == .queued { waiting = job.ticket?.held == true ? "paused in Jobs" : job.ticket?.waiting }
        // In steps of five: the panel is drawn again when this changes, and a Gradle build names a task many times a second.
        if job.state == .running, let share = job.ticket?.progress?.fraction { progress = "\(Int(share * 20) * 5)%" }
    }
}

/// What a session's card, its stage and its panel say first (#250): what is happening with the commit it is at, and
/// what there is to do about it. Made from where the session is filed (`AttentionState`) and its commit's status
/// (`HeadStatus`), so the three cannot say different things.
struct SessionHeadline: Equatable {
    enum Kind: String { case ready, needs, building, failed, working, completed, quiet }

    var kind = Kind.quiet
    /// "Building APK", "Build failed", "Ready for review".
    var title = "Quiet"
    /// What explains it, and what happens next.
    var line = ""
    /// The commit it is said of, short.
    var sha = ""
    /// For how long it has been building: "3 min" ("" when it is not).
    var elapsed = ""
    var tone = AttentionState.Tone.plain

    /// What stands between the session and a running app of the commit, for the words about its simulator.
    enum Device { case running, opens, none }

    /// A session that is ready, or needs the person, says that whatever its build does: those are the person's to
    /// act on. So does one whose pull request merged: what CI made of its last commit is no longer news. Then its
    /// commit's APK, on its way or failed; then the rest as the sidebar files it.
    static func judge(_ state: AttentionState, _ head: HeadStatus, device: Device, now: Date) -> SessionHeadline {
        var h = SessionHeadline(kind: .quiet, title: state.group.title, line: state.line, sha: head.sha, tone: state.tone)
        switch state.group {
        case .ready: h.kind = .ready; return h
        case .needs: h.kind = .needs; return h
        case .completed: h.kind = .completed; return h
        case .working: h.kind = .working
        case .quiet: h.kind = .quiet
        }
        let commit = head.sha.isEmpty ? "this commit" : head.sha
        switch head.phase {
        case .queued, .building:
            h.kind = .building
            h.title = head.title
            h.tone = .go
            h.elapsed = head.since.map { since in
                let passed = now.timeIntervalSince(since)
                return passed < 60 ? "just started" : SessionsController.short(passed)
            } ?? ""
            switch device {
            case .running: h.line = "The simulator will reload automatically when the APK is ready."
            case .opens: h.line = "The simulator will launch automatically when the APK is ready."
            case .none: h.line = "You can launch the simulator here when the APK is ready."
            }
        case .checking:
            // Work under way, and no APK to wait for: the session's own build, if it has one, is still what runs.
            h.title = head.title
            h.tone = .go
            h.line = "CI is checking \(commit). " + head.reason
        case .failed:
            h.kind = .failed
            h.title = head.title
            h.tone = .bad
            h.line = head.reason
            if device == .running && !head.apk.isEmpty { h.line += " The simulator is still running the previous build." }
        case .none, .asked, .stale, .built: break
        }
        return h
    }

    /// The sidebar card's last line for it: "Building APK · c52db7e · 3 min", "Build failed · c52db7e" (nil: the
    /// card says what it said before there was a headline).
    var card: String? {
        guard kind == .building || kind == .failed else { return nil }
        return ([title, sha] + (elapsed.isEmpty || elapsed == "just started" ? [] : [elapsed])).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// What the stage of a session with no simulator shows in place of a device.
struct StageWords: Equatable {
    /// An SF Symbol for the ring over the words.
    var symbol = "iphone"
    var title = ""
    /// The headline while the commit's APK is on its way, failed or ready ("" otherwise).
    var state = ""
    var line = ""
    var sha = ""
    var failure: HeadStatus.Link?
    var launchAPK: URL?
    var action: String { launchAPK == nil ? SessionsController.errorAction(failure) : "Launch Simulator" }
    var tone = AttentionState.Tone.plain
}

extension SessionsController {
    /// The status of the commit a session is at. Asked for every row at every look, so it costs a few look-ups in
    /// memory: the repository's settings (its default recipe is read from the app's settings) are asked only when
    /// CI has runs of the commit, or a remote build was asked for. `work`: the session's, when the caller has it.
    func headStatus(for s: Session, work: Work? = nil) -> HeadStatus {
        let path = s.worktree.path
        let build = currentBuild(of: s)
        var f = HeadStatus.Facts(head: s.head)
        f.job = buildQueue.job(for: s).map(HeadStatus.Job.init)
        f.build = build
        f.outputs = s.outputs != nil
        f.built = [build?.date, s.outputs?.date].compactMap { $0 }.max()
        f.sources = s.sourcesDate
        // As `buildIsCurrent` has it, from the build already looked up.
        f.buildCurrent = f.built.map { built in !(s.sourcesDate.map { $0 > built } ?? false) } ?? false
        // What was asked for stands only while it is still missing (the remote recipe's yes may have been given since).
        f.askedRemote = (work ?? WorkStore.shared.work(path)).asked == "remote" && workspace(of: s)?.refusal(forRecipe: "remote") != nil
        if let entry = ciWatch.entry(for: path), entry.sha == s.head {
            f.ci = entry
            f.now = CIWatch.now()
            // Whether its APK comes from CI changes what is said only while its runs go or have failed: a commit
            // whose runs passed, which is most pushed sessions most of the time, asks nothing more.
            if entry.active || entry.failed != nil {
                f.apkFromCI = build?.source == .ci || entry.fetching || (workspace(of: s).map(ciWatch.knownToFetch) ?? false)
            }
        }
        return HeadStatus.judge(f)
    }

    /// What the session's surfaces say first.
    func headline(for s: Session, _ state: AttentionState, _ head: HeadStatus) -> SessionHeadline {
        let device: SessionHeadline.Device = simulator(for: s) != nil ? .running : (openWhenBuilt.contains(s.worktree.path) ? .opens : .none)
        return SessionHeadline.judge(state, head, device: device, now: WorkStore.now())
    }

    /// What the stage says of a session with no simulator: its commit and why nothing runs, with the same headline
    /// its card and its panel have while its APK is on the way or failed.
    func stageWords(for s: Session) -> StageWords {
        let head = headStatus(for: s)
        let h = headline(for: s, AttentionState.judge(facts(for: s, head: head)), head)
        var w = StageWords(title: s.title, sha: head.sha)
        switch h.kind {
        case .building:
            w.symbol = "shippingbox"
            w.state = h.title
            w.line = openWhenBuilt.contains(s.worktree.path) ? h.line : [head.apk, h.elapsed].filter { !$0.isEmpty }.joined(separator: " · ")
            w.tone = h.tone
        case .failed:
            w.symbol = "exclamationmark.circle"
            w.state = h.title
            w.line = head.apk.isEmpty ? h.line : "The simulator needs a successful build of this commit."
            w.tone = h.tone
            w.failure = head.link
        default: standby(s, head: head, words: &w)
        }
        return w
    }

    /// What the button that opens a failure says.
    static func errorAction(_ link: HeadStatus.Link?) -> String {
        switch link {
        case .log?: return "Show Build Log"
        case .url?: return "Open CI Run"
        case nil: return ""
        }
    }

    /// Opens where a failed build of the session's commit is read: its log here, or the CI run in the browser.
    func openError(of s: Session) {
        switch headStatus(for: s).link {
        case .log?: showBuildLog(s, from: nil)
        case .url(let raw)?:
            if let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
        case nil: break
        }
    }
}

// MARK: - The Session panel's steps and previous builds

extension SessionPanelState {
    /// One step of the loop as the panel lists it, top to bottom: its mark, its name, and a reason beside it even
    /// when nothing has happened in it yet.
    struct Step: Equatable, Identifiable {
        /// A line under the Build step: the APK, and the commit's other checks.
        struct Part: Equatable, Identifiable {
            var name: String
            var value: String
            var state: LoopStep.State
            var id: String { name }
        }

        var name: String
        var state: LoopStep.State
        var reason: String
        var parts: [Part] = []
        var id: String { name }
    }

    /// A build of a commit the session has moved on from: never the session's state, and never said in red.
    struct Previous: Equatable, Identifiable {
        var sha: String
        var label = "Superseded"
        var reason: String
        var id: String { sha + "\u{1f}" + reason }
    }

    /// The loop's six steps with a reason each. `apk` names the APK in the Build step ("Debug APK").
    static func steps(_ loop: [LoopStep], head: HeadStatus, apk: String) -> [Step] {
        // Until the commit has an APK, the steps after Build wait for it, and say so.
        let waits = head.withoutAPK
        return loop.map { step in
            var reason = step.detail
            var parts: [Step.Part] = []
            switch step.name {
            case "Spec": if step.state == .none { reason = "None declared" }
            case "Code": if reason.isEmpty { reason = step.state == .going ? "The agent is at work" : "No changes yet" }
            case "Build":
                switch head.phase {
                case .none: reason = "Not built yet"
                case .queued: reason = "Queued · " + head.detail
                case .building, .checking: reason = head.detail
                case .failed: reason = "Failed"
                case .asked, .stale, .built: break
                }
                if head.phase == .failed && !head.apk.isEmpty && head.checks == nil {
                    reason = apk + " failed"
                } else if !head.apk.isEmpty {
                    parts.append(Step.Part(name: apk, value: head.apk, state: step.state))
                }
                // The other checks are told apart from the APK only while the APK is what is waited for.
                if let checks = head.checks, !parts.isEmpty {
                    parts.append(Step.Part(name: "Other CI checks", value: checks.words, state: checks.failed > 0 ? .failed : .none))
                }
            case "Run":
                switch step.state {
                case .done: reason = waits ? "Running previous build" : "Running"
                case .going: reason = "Starting"
                case .none: reason = waits ? (head.phase == .failed ? "Blocked by build" : "Waiting for the APK") : "Not launched"
                case .failed, .waiting: break
                }
            case "Verify":
                if step.state == .none { reason = waits ? "Pending" : "Not run yet" } else if !reason.isEmpty { reason += " passed" } else { reason = "Under way" }
            case "Review": if step.state == .none { reason = waits ? "Pending" : "Not asked for yet" }
            default: break
            }
            return Step(name: step.name, state: step.state, reason: reason, parts: parts)
        }
    }

    /// What ended for a commit the session is no longer at: its newest job, and the CI runs of the commit before.
    /// One line a commit, the job's first (it is what ran here).
    /// `sources`: when the session's sources last changed.
    static func previous(head: String, job: HeadStatus.Job?, ci: CIWatch.Entry?, sources: Date? = nil) -> [Previous] {
        let now = head.isEmpty ? "a newer commit" : String(head.prefix(7))
        var out: [Previous] = []
        if let job, job.superseded(by: head, sources: sources) {
            let sha = String(job.head.prefix(7))
            // What replaced it: another commit, or changes to the worktree it had built with changes in it.
            let moved = !job.head.isEmpty && job.head != head
            switch job.state {
            case .failed(let why):
                let last = HeadStatus.sentence(HeadStatus.lastLine(why))
                out.append(Previous(sha: sha, reason: "Its \(job.recipe) build failed before " + (moved ? "\(now) replaced it" : "the sources changed") + ": " + last))
            case .cancelled:
                out.append(Previous(sha: sha, reason: "Its \(job.recipe) build was cancelled. " + (moved ? "\(now) replaced it." : "The sources changed since.")))
            case .queued, .running, .built: break
            }
        }
        if let ci, ci.sha != head, !ci.runs.isEmpty, !out.contains(where: { $0.sha == String(ci.sha.prefix(7)) }) {
            let reason: String
            if ci.active { reason = "CI was still running it when \(now) was pushed." } else if let bad = ci.failed { reason = "CI run \(bad.id) failed on it before \(now) was pushed." } else { reason = "CI passed on it before \(now) was pushed." }
            out.append(Previous(sha: String(ci.sha.prefix(7)), reason: reason))
        }
        return out
    }
}
