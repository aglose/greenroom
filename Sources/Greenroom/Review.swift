import AppKit
import SwiftUI

/// What the session panel shows about one session (docs/AGENT-FIRST-SPEC.md, A6): where it stands, the spec with
/// each criterion's check, what the person told its agent, the agent's last calls, and its pull request.
struct SessionPanelState: Equatable {
    struct Criterion: Equatable, Identifiable {
        var id: Int
        var text: String
        var state: Work.Spec.Criterion.State
        /// "Passed 2 min ago · seen on screen", "Failed · not on screen: "Total"".
        var detail: String
        /// The moment in the recording, when there is one that can be played now.
        var recording: String?
        var second: Double?
        /// A still frame captured when `check` ticked this criterion.
        var picture: String?
        /// True when a pre-fix bug reproduction was recorded (`Reproduced ✗ → Fixed ✓`).
        var reproduced = false
        /// A previous result stays readable, but only a check on this build earns a coloured mark.
        var historical = false
    }
    struct Comment: Equatable, Identifiable {
        var id: String
        var text: String
        var pin: String?
        var picture: String?
        var status: String
        var pending: Bool
    }
    struct Call: Equatable, Identifiable {
        var id: Int
        var time: String
        var tool: String
        var summary: String
        var failed: Bool
    }
    struct Changes: Equatable {
        /// "2 screens changed", "No screens changed", "Walking app (5 of 12 screens)…".
        var line: String
        /// Tooltip / subtitle: "2 added, 1 changed against main at 53ffe80".
        var detail: String
        var hasDiff: Bool
        var crashes: Int
    }
    struct Walkthrough: Equatable {
        var active: Bool
        var step: Int
        var total: Int
        var note: String
        var status: String
        var canReplay: Bool
        /// What the agent called the path, its step's body as blocks, and the picture of the screen before (#238).
        var title = ""
        var body: [Narration.Block] = []
        var before: URL?
        /// The simulator it is on, when that is not the session's own: "on Pixel 8".
        var place = ""
        /// It can be replayed and the person has neither walked it to its end nor closed it: theirs to start.
        var fresh = false
    }
    enum Verdict: Equatable { case none, asked, ready, approved, changes }

    var worktree: String
    var title: String
    var repository: String
    var group: Attention
    var line: String
    var verdict: Verdict
    var headline: String
    /// The agent's own summary when it asked, else what explains where the session stands.
    var summary: String
    /// Whether the agent has been told the answer.
    var answerNote: String
    var canAnswer: Bool
    var sessionName = ""
    var harness: String?
    var host: String?
    var otherHarnesses: [String] = []
    var pendingFeedback = false
    var specTitle: String?
    var specText = ""
    var specLink: String?
    /// Relative path in the worktree when the spec came from a repo file (clickable to open in editor).
    var specFile: String?
    /// Where the spec is from: "From specs/HS-12.md · committed", "From Jira PROJ-1234", or "Declared by the agent".
    var specSource = ""
    /// The file is not as the repository has it: what the person reads here is not yet what a pull request shows.
    var specSourceWarns = false
    /// Candidate spec files discovered in the worktree when no spec is attached yet.
    var discoveredSpecs: [String] = []
    /// Reproduction steps from a bug-fix spec (`## Reproduction`).
    var reproduction: [String] = []
    /// Criteria taken out after they had been checked, a line each.
    var dropped: [String] = []
    var criteria: [Criterion] = []
    var passedChecks = 0
    var failedChecks = 0
    var checkCount: String {
        guard verdict == .asked || verdict == .ready else { return "" }
        if failedChecks > 0 { return "\(failedChecks) failed" }
        return passedChecks > 0 ? "\(passedChecks) passed" : "No checks"
    }
    var passedCriteria: Int { criteria.filter { !$0.historical && $0.state == .passed }.count }

    /// Give another reviewer the requirements without the first agent's conclusions or the person's comments.
    var requirements: String {
        var lines = ["# " + (specTitle ?? title), [repository, title, sha].filter { !$0.isEmpty }.joined(separator: " · ")]
        if let file = specFile { lines.append("Spec file: " + file) }
        if let link = specLink { lines.append(link) }
        if !specText.isEmpty { lines.append("\n" + specText) }
        if !reproduction.isEmpty {
            lines.append("\n## Reproduction")
            for (i, step) in reproduction.enumerated() { lines.append("\(i + 1). \(step)") }
        }
        if !criteria.isEmpty { lines.append("\n## Acceptance criteria") }
        for c in criteria { lines.append("\(c.id + 1). \(c.text)") }
        return lines.joined(separator: "\n")
    }
    var comments: [Comment] = []
    var calls: [Call] = []
    /// What the panel says first is of this kind and of this commit (HeadStatus.swift, #250): the same words as the
    /// session's card and its stage.
    var kind = SessionHeadline.Kind.quiet
    var commit = ""
    var sha = ""
    /// For how long the commit's APK has been building ("" when it is not).
    var elapsed = ""
    /// A failed build's own lines, and what the button that opens the rest of it says ("" for no button).
    var errorDetails: [String] = []
    var errorAction = ""
    /// The agent left a walkthrough the person has not started, and the session is ready: offered first.
    var offersWalkthrough: Bool {
        guard let guide = walkthrough, guide.fresh, guide.place.isEmpty else { return false }
        return (verdict == .asked || verdict == .ready) && passedChecks > 0 && failedChecks == 0
    }
    /// The loop from top to bottom, a reason beside each step.
    var progress: [Step] = []
    /// What ended for commits the session has moved on from.
    var previous: [Previous] = []
    var hasSimulator = false
    /// What the walk / Changes comparison found for this session's build, when known.
    var changes: Changes?
    /// An active or recently completed guided walkthrough (`highlight` steps) on the session's simulator.
    var walkthrough: Walkthrough?
    /// The scripts its agent proposed, waiting for the person.
    var scripts: [ScriptProposal] = []
    /// What its scripts, running, ask the person to let them read of the app's traffic.
    var reads: [ScriptReadRequests.Request] = []
}

/// The pull request's line in the panel.
struct MergeLine: Equatable {
    var number: Int?
    var title = ""
    /// "3 checks passed · mergeable into main".
    var detail = ""
    /// Why Merge is not offered ("" when it is).
    var blocked = ""
    var canMerge = false
    var busy = false
    var merged = false
    /// The branch is on a GitHub repository and has no pull request (GitHub was asked).
    var none = false
    /// What was checked here can be said on the pull request now, and whether that is being done.
    var canPost = false
    var posting = false
    /// "On the pull request since 2 min ago", or "" when what stands here was not posted.
    var posted = ""
}

final class SessionPanelModel: ObservableObject {
    @Published var state: SessionPanelState?
    @Published private(set) var page = SessionPage.review
    @Published var destination: String? { didSet { if oldValue != destination { briefError = nil } } }
    @Published var briefText = "" { didSet { if briefError != nil { briefError = nil } } }
    @Published var openingBrief = false
    @Published var briefError: String?
    var onChooseReviewParent: (@MainActor (URL, String) async -> URL?)?
    var onOpenBrief: @MainActor (BriefHandoff, URL) async -> String? = { await $0.open($1) }
    // Feedback and pins are local to the worktree, even when the person switches sessions mid-review.
    private var drafts: [String: (text: String, pin: Work.Comment.Pin?)] = [:]
    // An edited brief belongs to the same checkout and commit, even if another checkout has the same spec.
    private typealias Edits = [SessionPage: (source: String, text: String)]
    private var edits: Edits = [:]
    private var savedEdits: [String: (commit: String, edits: Edits)] = [:]
    private var originalBrief = ""
    var onCancelPick: (() -> Void)?
    var showsWalkthrough: Bool { page == .review && (state?.walkthrough != nil || loose != nil) }

    func show(_ next: SessionPage) {
        guard page != next else { return }
        if pinning { onCancelPick?() }
        if page.isBrief {
            edits[page] = briefText == originalBrief ? nil : (originalBrief, briefText)
        }
        if next.isBrief {
            destination = state?.harness
            originalBrief = (next == .task ? state?.taskBrief : state?.reviewBrief) ?? ""
            if let edit = edits[next], edit.source == originalBrief { briefText = edit.text }
            else { briefText = originalBrief }
        } else if page.isBrief {
            destination = nil
            originalBrief = ""
            briefText = ""
        }
        page = next
    }

    func copyBrief() {
        guard page.isBrief, let destination, state?.destinations.contains(destination) == true,
              !briefText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onCopyBrief?(briefText)
    }

    func present(_ next: SessionPanelState?) {
        guard state != next else { return }
        if state?.worktree != next?.worktree {
            if let path = state?.worktree, !draft.isEmpty || pin != nil { drafts[path] = (draft, pin) }
            let saved = next.flatMap { drafts.removeValue(forKey: $0.worktree) }
            draft = saved?.text ?? ""
            pin = saved?.pin
            askingChanges = false
            show(.review)
            if let state, !edits.isEmpty { savedEdits[state.worktree] = (state.commit, edits) }
            let returning = next.flatMap { savedEdits.removeValue(forKey: $0.worktree) }
            edits = returning?.commit == next?.commit ? returning?.edits ?? [:] : [:]
        } else if state?.commit != next?.commit || state?.sha != next?.sha {
            // Do not put a brief for a different commit under the new commit's label.
            if page.isBrief { show(.review) }
            edits.removeAll()
        } else if page.isBrief, state?.harness != next?.harness || state?.otherHarnesses != next?.otherHarnesses {
            // Another agent can start working while the person edits. Never redirect an open draft.
            if let destination, next?.destinations.contains(destination) != true { self.destination = nil }
        }
        state = next
    }

    @Published var draft = ""
    @Published var pin: Work.Comment.Pin?
    @Published var pinning = false
    @Published var merge = MergeLine()
    /// The person pressed Request Changes with nothing written: the comment box is brought to them, and its
    /// button asks for the changes.
    @Published var askingChanges = false
    /// Set by clicking a step in Details to scroll the Session panel to that card ("verdict", "spec", "tell").
    @Published var scrollRequest: (id: String, nonce: Int)?
    /// A walkthrough on the chosen simulator while no session is chosen: the panel shows it alone (#238).
    @Published var loose: SessionPanelState.Walkthrough?
    /// The before picture of the step shown, made small: one at a time, and none when the step has none.
    @Published var before: (url: URL, image: NSImage)?

    var onApprove: (() -> Void)?
    var onRequestChanges: (() -> Void)?
    var onSend: (() -> Void)?
    var onPin: (() -> Void)?
    var onRemove: ((String) -> Void)?
    var onMerge: (() -> Void)?
    var onPost: (() -> Void)?
    var onOpenPosted: (() -> Void)?
    var onAskForPull: (() -> Void)?
    var onOpenChanges: (() -> Void)?
    var onOpenBefore: ((URL) -> Void)?
    var onOpenError: (() -> Void)?
    var onStep: ((String) -> Void)?
    var onWalkthroughNext: (() -> Void)?
    var onWalkthroughDismiss: (() -> Void)?
    var onWalkthroughReplay: (() -> Void)?
    var onPlay: ((SessionPanelState.Criterion) -> Void)?
    var onOpenPicture: ((SessionPanelState.Criterion) -> Void)?
    var onCopyBrief: ((String) -> Void)?
    var onOpenThread: (() -> Void)?
    var onChallengeCriterion: ((SessionPanelState.Criterion) -> Void)?
    var onOpenSpecFile: (() -> Void)?
    var onAttachSpecFile: ((String) -> Void)?
    var onAttachExternalSpec: (() -> Void)?
    var onOpen: ((String) -> Void)?
    var onOpenPull: (() -> Void)?
    var onAllAgents: (() -> Void)?
    var onClose: (() -> Void)?
}

final class LoopStripModel: ObservableObject {
    @Published var title = ""
    @Published var action = ""
    /// Who has the device: "Codex is driving", "You have the device", or "" when nobody is at it.
    @Published var driver = ""
    /// "Take Over" or "Hand Back" ("" when there is nothing to take: no agent is known for the session).
    @Published var take = ""
    var onOpen: (() -> Void)?
    var onTake: (() -> Void)?
    var onDetails: (() -> Void)?
}

/// The review side of the window: the session panel in the right slot, the loop strip over the stage, a comment
/// pinned to a node of the screen, and Merge. Main thread only.
final class ReviewController {
    private unowned let workbench: Workbench
    let model = SessionPanelModel()
    let strip = LoopStripModel()
    // Neither view sizes the window: the pane's and the strip's constraints say how large they are.
    private(set) lazy var panelView: NSView = {
        let v = NSHostingView(rootView: SessionPanelView(model: model))
        v.sizingOptions = []
        return v
    }()
    private(set) lazy var stripView: NSView = {
        let v = NSHostingView(rootView: LoopStripView(model: strip))
        v.sizingOptions = []
        v.isHidden = true
        return v
    }()
    /// Called when the strip should show or hide (the stage makes room for it).
    var onStrip: ((Bool) -> Void)?

    private var pulls: [String: (result: Result<Merger.Info?, Merger.Failure>, at: Date, head: String)] = [:]
    private var reading = Set<String>()
    private var merging: String?
    private var posting: String?
    /// The comment being pinned: the session, its simulator and the nodes on its screen when it began.
    private(set) var pinTarget: (worktree: String, sim: Simulator, nodes: [ScreenNode], screen: String)?
    private let queue = DispatchQueue(label: "greenroom-review")
    private var players: [NSWindow] = []
    private var highlightObserver: NSObjectProtocol?
    private var scrollNonce = 0
    /// The simulator whose walkthrough the panel shows (walkthroughSimulator), and the before picture being made.
    private weak var walkthroughSim: Simulator?
    private var beforeWanted: URL?
    /// A failed build's telling lines, and the job they were read from (errorLines).
    private var excerpt: (job: UUID, lines: [String])?
    private static let pictures = DispatchQueue(label: "greenroom-review-pictures", qos: .userInitiated)

    deinit {
        if let obs = highlightObserver { NotificationCenter.default.removeObserver(obs) }
    }

    init(workbench: Workbench) {
        self.workbench = workbench
        model.onApprove = { [weak self] in self?.approve() }
        model.onRequestChanges = { [weak self] in self?.requestChanges() }
        model.onSend = { [weak self] in self?.send() }
        model.onPin = { [weak self] in self?.togglePin() }
        model.onCancelPick = { [weak self] in self?.endPin() }
        model.onRemove = { [weak self] id in self?.remove(id) }
        model.onMerge = { [weak self] in self?.merge() }
        model.onPost = { [weak self] in self?.postVerdict() }
        model.onOpenPosted = { [weak self] in
            guard let s = self?.session, let raw = WorkStore.shared.work(s.worktree.path).posted?.url, let url = URL(string: raw), url.scheme == "https" else { return }
            NSWorkspace.shared.open(url)
        }
        model.onAskForPull = { [weak self] in self?.askForPull() }
        model.onOpenChanges = { [weak self] in
            guard let s = self?.session else { return }
            self?.workbench.showChanges(of: s)
        }
        model.onWalkthroughNext = { [weak self] in self?.walkthroughSim?.highlights?.next() }
        model.onWalkthroughDismiss = { [weak self] in self?.walkthroughSim?.highlights?.dismiss() }
        model.onWalkthroughReplay = { [weak self] in self?.walkthroughSim?.highlights?.replay() }
        model.onOpenBefore = { [weak self] url in
            guard let self else { return }
            let window = PictureViewer.window(file: url, title: "Before")
            self.players = self.players.filter(\.isVisible) + [window]
            window.makeKeyAndOrderFront(nil)
        }
        model.onPlay = { [weak self] c in self?.play(c) }
        model.onOpenPicture = { [weak self] c in self?.openPicture(c) }
        model.onOpenThread = { [weak self] in
            guard let self, let s = self.session, let agent = s.thread else { return }
            ClaudeSessions.open(agent, in: s.worktree) { [weak self] why in self?.workbench.say(why, problem: true) }
        }
        model.onChooseReviewParent = { [weak self] folder, name in
            guard let self else { return nil }
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.directoryURL = folder.deletingLastPathComponent()
            panel.message = "Choose where to create \(name). This separate Git worktree stays here after the review."
            panel.prompt = "Create Worktree"
            return await withCheckedContinuation { resume in
                panel.beginSheetModal(for: self.workbench.window) { result in
                    resume.resume(returning: result == .OK ? panel.url : nil)
                }
            }
        }
        model.onCopyBrief = { [weak self] brief in
            let board = NSPasteboard.general
            board.clearContents()
            self?.workbench.say(board.setString(brief, forType: .string) ? "Copied brief" : "Could not copy brief")
        }
        model.onChallengeCriterion = { [weak self] c in self?.challengeCriterion(c) }
        model.onOpenSpecFile = { [weak self] in self?.openSpecFile() }
        model.onAttachSpecFile = { [weak self] rel in self?.attachSpecFile(rel) }
        model.onAttachExternalSpec = { [weak self] in self?.promptExternalSpec() }
        model.onOpen = { raw in if let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) } }
        model.onOpenPull = { [weak self] in
            guard let s = self?.session, let url = self?.info(s)?.url ?? s.githubPR?.url else { return }
            NSWorkspace.shared.open(url)
        }
        model.onOpenError = { [weak self] in
            guard let self, let s = self.session else { return }
            self.sessions.openError(of: s)
        }
        model.onStep = { [weak self] name in self?.openLoopStep(name) }
        strip.onOpen = { [weak self] in self?.workbench.showSession() }
        strip.onTake = { [weak self] in self?.toggleTakeOver() }
        strip.onDetails = { [weak self] in self?.workbench.showSession(); self?.model.show(.details) }
        highlightObserver = NotificationCenter.default.addObserver(forName: Highlights.changed, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            // The session's simulator, or the chosen one, whose walkthrough the panel can show whether or not it has
            // a session (#238).
            let watched = [self.workbench.chosen, self.session.flatMap { self.sessions.simulator(for: $0) }].compactMap { $0 }
            guard note.object == nil || watched.contains(where: { $0 === note.object as AnyObject? }) else { return }
            self.workbench.reloadReview()
        }
        if Engine.agentCheck { watchForCheck() }
    }

    /// The session the panel was last about, and whether it was ready: a session the person goes to while it waits
    /// for their review opens its panel, when the right side is free.
    private var lastSeen: (path: String, ready: Bool)?

    private var sessions: SessionsController { workbench.sessions }

    /// The session the panel is about: the one the person last chose.
    var session: Session? {
        guard let path = sessions.focus else { return nil }
        return sessions.sessions.first { $0.worktree.path == path }
    }

    // MARK: What is shown

    func reload() {
        guard let s = session else {
            model.present(nil)
            // With no session chosen, a walkthrough going on on the chosen simulator is still read here.
            var loose = walkthrough(for: nil)
            if loose?.active != true { loose = nil }
            if model.loose != loose { model.loose = loose }
            walkthroughSim = loose == nil ? nil : walkthroughSimulator(nil)
            loadBefore(loose?.before)
            endPin()
            showStrip(nil)
            return
        }
        if model.loose != nil { model.loose = nil }
        if model.pinning, model.state?.worktree != s.worktree.path { endPin() }
        let next = state(for: s)
        if model.askingChanges, model.state?.worktree != next.worktree || !next.canAnswer {
            // A new build may have started while the person wrote. Keep the draft as an ordinary comment.
            model.askingChanges = false
        }
        model.present(next)
        // What the card's buttons act on and its picture follow the panel shown, not every state made.
        walkthroughSim = next.walkthrough == nil ? nil : walkthroughSimulator(s)
        loadBefore(next.walkthrough?.before)
        let ready = next.verdict == .asked || next.verdict == .ready
        if ready, lastSeen?.path != next.worktree, workbench.rightPane == nil { lastSeen = (next.worktree, ready); workbench.showSession() }
        lastSeen = (next.worktree, ready)
        let line = mergeLine(for: s)
        if model.merge != line { model.merge = line }
        refreshPull(s)
        showStrip(s)
    }

    private func showStrip(_ s: Session?) {
        // Over the devices only: when the chosen simulator is the session's own.
        let on = s.flatMap { sessions.simulator(for: $0) }.map { $0 === workbench.chosen } ?? false
        if let s, on {
            let title = s.title
            if strip.title != title { strip.title = title }
            let action = sessions.attention(of: s).group == .ready ? "Review" : "Session"
            if strip.action != action { strip.action = action }
            let d = driving(s)
            if strip.driver != d.line { strip.driver = d.line }
            if strip.take != d.button { strip.take = d.button }
        }
        if stripView.isHidden == on {
            stripView.isHidden = !on
            onStrip?(on)
        }
    }

    /// Click on one of the six stages in Details (Spec, Code, Build, Run, Verify, Review): jumps straight
    /// to that stage's detail (the Session panel card, pull request, build job/CI run, simulator, or Changes).
    func openLoopStep(_ name: String) {
        guard let s = session else { return }
        func focusPanel(_ target: String) {
            workbench.showSession()
            model.show(target == "spec" ? .details : .review)
            scrollNonce += 1
            model.scrollRequest = (target, scrollNonce)
        }
        switch name {
        case "Spec":
            focusPanel("spec")
        case "Code":
            if let url = info(s)?.url ?? s.githubPR?.url { NSWorkspace.shared.open(url) } else { focusPanel("verdict") }
        case "Build":
            // Where the commit's status is from: a job of it here, or CI's run. A job that ended for another commit
            // is in Jobs still, and is not what the step is about.
            let job = sessions.buildQueue.job(for: s).map(HeadStatus.Job.init)
            if job?.active == true || sessions.headStatus(for: s).link == .log {
                workbench.showJobs(nil)
            } else if let e = sessions.ciWatch.entry(for: s.worktree.path), e.sha == s.head,
                      let raw = (e.failed ?? e.runs.first(where: \.active) ?? e.runs.first)?.url,
                      let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            } else {
                workbench.showJobs(nil)
            }
        case "Run":
            if let sim = sessions.simulator(for: s) { workbench.select(sim) } else { focusPanel("verdict") }
        case "Verify":
            if let entry = sessions.evidence.entry(of: s.worktree.path), entry.changed != nil {
                workbench.showChanges(of: s)
            } else {
                focusPanel(model.state?.criteria.isEmpty == false ? "checks" : "spec")
            }
        case "Review":
            focusPanel("verdict")
        default:
            workbench.showSession()
        }
    }

    // MARK: Taking the device over

    /// Whether the person has the session's device.
    func isTaken(_ s: Session) -> Bool { workbench.agentTools?.takenSince(s.worktree.path) != nil }

    /// Who is at a session's device, and what the button beside it does.
    func driving(_ s: Session) -> (line: String, button: String) {
        if isTaken(s) { return ("You have the device", "Hand Back") }
        let f = sessions.facts(for: s)
        let who = s.thread?.harnessName
        if f.calls { return ("\(who ?? "An agent") is driving", "Take Over") }
        if f.working != nil || s.displayAgent != nil { return ("", "Take Over") }
        return ("", "")
    }

    /// Take Over: this session's agent waits (its actions are refused, reading still answers) while every other
    /// session's goes on. Hand Back lets it act again, and tells it so with its next call's answer.
    func toggleTakeOver(for target: Session? = nil) {
        guard let s = target ?? session, let tools = workbench.agentTools else { return }
        let path = s.worktree.path
        if tools.takenSince(path) != nil {
            tools.handBack(path)
            workbench.say("Handed \(s.branch ?? s.shortHead)'s device back to its agent")
        } else {
            tools.takeOver(path)
            workbench.say("You have \(s.branch ?? s.shortHead)'s device: its agent waits until you hand it back")
        }
        workbench.agentChanged()
        sessions.onChange?()
    }

    static func ago(_ date: Date) -> String {
        let n = max(0, Int(WorkStore.now().timeIntervalSince(date)))
        if n < 60 { return "just now" }
        if n < 5400 { return "\(n / 60) min ago" }
        if n < 129_600 { return "\(n / 3600) h ago" }
        return "\(n / 86_400) days ago"
    }

    func state(for s: Session) -> SessionPanelState {
        let path = s.worktree.path
        let work = WorkStore.shared.work(path)
        // The commit's status once, and from it where the session is filed and what is said first: the card, the
        // stage and this panel read the same three (HeadStatus.swift).
        let head = sessions.headStatus(for: s)
        let facts = sessions.facts(for: s, head: head)
        let attention = AttentionState.judge(facts)
        let first = sessions.headline(for: s, attention, head)
        let build = sessions.currentBuild(of: s)?.key
        let agent = s.thread
        let who = agent?.harnessName ?? "The agent"
        var st = SessionPanelState(worktree: path, title: s.branch ?? s.shortHead, repository: s.workspace.lastPathComponent,
                                   group: attention.group, line: attention.line, verdict: SessionPanelState.Verdict.none,
                                   headline: "", summary: "", answerNote: "", canAnswer: true)
        st.sessionName = s.title
        st.harness = agent?.harnessName
        st.host = agent?.appName
        st.otherHarnesses = s.agentSessions.filter { !$0.archived && !$0.settled }.map(\.harnessName)
        st.pendingFeedback = work.answerWaiting != nil || !work.pending.isEmpty
        st.hasSimulator = sessions.simulator(for: s)?.state == .running
        st.kind = first.kind
        st.commit = s.head
        st.sha = head.sha
        if attention.group == .ready {
            st.passedChecks = facts.passed
            st.failedChecks = facts.failed
            // A check can fail without naming a criterion, or outlive one that the agent rewrote.
            if facts.failed > 0 {
                st.errorDetails = work.checks(on: build).reversed()
                    .filter { !$0.passed && $0.at > (work.settled ?? .distantPast) }
                    .prefix(2).map { String($0.summary.prefix(220)) }
            }
        }
        // Where it stands, and whether the person's answer is still wanted.
        let stands = work.review.flatMap { r -> Work.Review? in
            guard r.answer != nil, attention.group != .ready else { return nil }
            return r.answer == .changes || r.head == nil || r.head == s.head ? r : nil
        }
        if let r = work.reviewWaiting, !head.withoutAPK {
            st.verdict = .asked
            st.headline = "Review requested"
            st.summary = r.summary.isEmpty ? "\(who) is waiting for your feedback." : r.summary
        } else if first.kind == .building || first.kind == .failed {
            // Keep the current build and its log visible even when rebuilding an approved commit.
            st.headline = first.title
            st.summary = first.line
            st.elapsed = first.elapsed
            if first.kind == .failed {
                st.errorAction = SessionsController.errorAction(head.link)
                if head.link == .log { st.errorDetails = errorLines(of: s) }
            }
            if let r = stands, let at = r.answered {
                st.answerNote = (r.answer == .approved ? "You approved it " : "You asked for changes ") + Self.ago(at) + "."
            }
        } else if let r = stands, let at = r.answered {
            st.verdict = r.answer == .approved ? .approved : .changes
            st.headline = (r.answer == .approved ? "Approved" : "Changes requested") + " · " + Self.ago(at)
            st.summary = r.summary
            st.answerNote = r.delivered ? "The agent has been told." : "The agent hears it with its next call, or when its turn ends."
            // After asking for changes the person can still approve what came of it, asked again or not.
            st.canAnswer = r.answer == .changes && r.delivered
        } else if attention.group == .ready {
            st.verdict = .ready
            st.headline = facts.failed > 0 ? "Checks failed" : "Ready for review"
            st.summary = facts.failed > 0 ? "Review the failures before approving this build." : "\(who) finished working on this build."
        } else {
            st.headline = first.kind == .quiet && head.phase == .built ? "Build complete" : first.title
            st.summary = first.line
            if let r = work.review, r.answer == .approved, r.head != nil, r.head != s.head {
                st.answerNote = "Your approval was for \(r.head!.prefix(7))."
            }
        }
        // A missing or stale APK gives no new work to approve. An explicit review can also be about code alone.
        st.canAnswer = st.canAnswer && !head.withoutAPK && (facts.buildCurrent || st.verdict == .asked)
        if let spec = work.spec {
            st.specTitle = spec.title
            st.specText = spec.text
            st.specLink = spec.link
            st.specFile = spec.file
            st.reproduction = spec.reproduction ?? []
            if let file = spec.file {
                st.specSource = "From \(file)" + (spec.fileState.map { " · " + $0.words } ?? "")
                st.specSourceWarns = spec.fileState != nil && spec.fileState != .committed
            } else if let ext = spec.externalLabel {
                st.specSource = "From \(ext)"
            } else {
                st.specSource = "Declared by the agent"
            }
            st.dropped = (spec.dropped ?? []).map { "Taken out after it had \($0.how): \u{201C}\($0.text)\u{201D}" }
            let live = workbench.agentTools?.recording.recording(for: path).flatMap { $0.live ? $0.file.path : nil }
            st.criteria = spec.criteria.enumerated().map { i, c in
                var detail = ""
                switch c.state {
                case .none:
                    detail = c.repro != nil ? "Reproduced ✗ · awaiting fix" : "Not checked yet"
                case .passed:
                    let base = c.repro != nil ? "Reproduced ✗ → Fixed ✓" : "Passed"
                    let via = c.proof.map { " · via \($0)" } ?? ""
                    let word = c.said.map { " · the agent's word" + ($0.isEmpty ? "" : ": " + $0) } ?? ""
                    detail = base + (c.at.map { " " + Self.ago($0) } ?? "") + via + word
                case .failed:
                    let via = c.proof.map { " · via \($0)" } ?? ""
                    detail = "Failed" + (c.at.map { " " + Self.ago($0) } ?? "") + via + (c.note.map { " · " + $0 } ?? "")
                }
                let historical = c.state != .none && (head.withoutAPK || head.phase == .stale || c.on(build) != nil)
                if historical { detail += " · " + (c.on(build) ?? "on a previous build") }
                if c.state != .none, work.checkedByAnother(c) {
                    detail += c.subagent == true ? " · by a verifier subagent" : " · by a second agent"
                }
                // A recording still being written cannot be played yet.
                let playable = c.recording.map { $0 != live && FileManager.default.fileExists(atPath: $0) } ?? false
                let hasPic = c.picture.map { FileManager.default.fileExists(atPath: $0) } ?? false
                return SessionPanelState.Criterion(id: i, text: c.text, state: c.state, detail: detail,
                                                   recording: playable ? c.recording : nil, second: playable ? c.second : nil,
                                                   picture: hasPic ? c.picture : nil, reproduced: c.repro != nil, historical: historical)
            }
        } else {
            st.discoveredSpecs = SpecFile.discover(in: s.worktree)
        }
        st.comments = work.comments.suffix(30).map { c in
            let how: String
            switch c.via {
            case "review"?: how = "with the answer to its review"
            case "turn end"?: how = "when its turn ended"
            case "tool answer"?: how = "with a tool's answer"
            case "feedback"?: how = "when it asked"
            default: how = ""
            }
            let status = c.delivered.map { "Given " + Self.ago($0) + (how.isEmpty ? "" : ", " + how) } ?? "Not given yet"
            let pin = c.pin.map { "Pinned to \(ScreenNode.quote($0.label))" + ($0.screen.isEmpty ? "" : " on \($0.screen)") }
            return SessionPanelState.Comment(id: c.id, text: c.text, pin: pin, picture: c.pin?.picture, status: status, pending: c.delivered == nil)
        }
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        st.calls = workbench.agentActivity.entries(session: path, all: false).suffix(12).enumerated().map { i, e in
            SessionPanelState.Call(id: i, time: f.string(from: e.time), tool: e.tool, summary: e.summary, failed: e.failed)
        }
        let variant = sessions.workspace(of: s)?.variant ?? ""
        st.progress = SessionPanelState.steps(sessions.loop(for: s, head: head, facts: facts), head: head, apk: variant.isEmpty ? "APK" : variant.prefix(1).uppercased() + variant.dropFirst() + " APK")
        st.previous = SessionPanelState.previous(head: s.head, job: sessions.buildQueue.job(for: s).map(HeadStatus.Job.init), ci: sessions.ciWatch.superseded[path], sources: s.sourcesDate)
        st.changes = Self.changesSummary(for: sessions.evidence.entry(of: path))
        st.walkthrough = walkthrough(for: s)
        // A live guide still needs Next and Dismiss. A saved guide for the old build must not invite a replay.
        if let guide = st.walkthrough, !guide.active,
           head.withoutAPK || head.phase == .stale || (guide.fresh && !st.offersWalkthrough) { st.walkthrough = nil }
        st.scripts = ScriptProposals.shared.pending(worktree: path)
        st.reads = ScriptReadRequests.shared.pending(worktree: path)
        return st
    }

    /// The lines of the session's failed build that say what went wrong. Kept for the job they are of: the panel's
    /// state is made at every look at the rows, and a log has thousands of lines.
    private func errorLines(of s: Session) -> [String] {
        guard let job = sessions.buildQueue.job(for: s), job.failure != nil else { return [] }
        if let kept = excerpt, kept.job == job.id { return kept.lines }
        let lines = HeadStatus.excerpt(job.lines, worktree: s.worktree.path)
        excerpt = (job.id, lines)
        return lines
    }

    static func changesSummary(for entry: Evidence.Entry?) -> SessionPanelState.Changes? {
        guard let entry else { return nil }
        switch entry.status {
        case .done(let screens, let crashes, let unfinished):
            if let changed = entry.changed {
                var line = changed == 0 ? "No screens changed" : "\(changed) screen\(changed == 1 ? "" : "s") changed"
                if crashes > 0 { line += " · \(crashes) crash\(crashes == 1 ? "" : "es")" }
                return SessionPanelState.Changes(line: line, detail: entry.changedWords ?? "\(screens) screens walked", hasDiff: changed > 0, crashes: crashes)
            }
            if crashes > 0 {
                return SessionPanelState.Changes(line: "\(crashes) crash\(crashes == 1 ? "" : "es") in walk", detail: "\(screens) screens walked", hasDiff: true, crashes: crashes)
            }
            let line = "\(screens) screen\(screens == 1 ? "" : "s") walked" + (unfinished ? " (unfinished)" : "")
            return SessionPanelState.Changes(line: line, detail: entry.changedWords ?? "", hasDiff: false, crashes: 0)
        case .walking(_, let known):
            let line = known > 0 ? "Walking app (\(entry.explored) of \(known) screens)…" : "Walking app…"
            return SessionPanelState.Changes(line: line, detail: "", hasDiff: false, crashes: 0)
        case .queued:
            return SessionPanelState.Changes(line: "Screen walk queued", detail: "", hasDiff: false, crashes: 0)
        case .needsSignIn:
            return SessionPanelState.Changes(line: "Screen walk needs sign-in", detail: "", hasDiff: false, crashes: 0)
        case .failed, .stopped:
            return nil
        }
    }

    /// The simulator whose walkthrough the panel shows: the chosen one or the session's, the one walking a path first.
    /// The chosen one may belong to no session (an agent that launched an APK outside a worktree): the panel is the
    /// one place beside it a step's body has room (#238).
    private func walkthroughSimulator(_ s: Session?) -> Simulator? {
        let candidates = [workbench.chosen, s.flatMap { sessions.simulator(for: $0) }].compactMap { $0 }
        return candidates.first { $0.highlights?.stepsOn == true } ?? candidates.first { $0.highlights?.canReplay == true }
    }

    private func walkthrough(for s: Session?) -> SessionPanelState.Walkthrough? {
        let sim = walkthroughSimulator(s)
        guard let sim, var w = Self.walkthroughSummary(for: sim.highlights) else { return nil }
        if s.map({ sessions.simulator(for: $0) !== sim }) ?? true { w.place = "on " + sim.effectiveLabel }
        return w
    }

    /// Whether the panel is open beside the simulator on this one's walkthrough.
    func showsWalkthrough(of sim: Simulator) -> Bool { workbench.sessionPanelShown && model.showsWalkthrough && walkthroughSim === sim }

    /// A path that says more than its notes began on this simulator: the panel that reads its bodies opens beside
    /// it when the right side is free, as a session waiting for review does.
    func walkthroughStarted(on sim: Simulator) {
        guard sim === workbench.chosen, workbench.rightPane == nil else { return }
        workbench.showSession()
    }

    /// The before picture of the step shown, made small off the main thread. Only the one shown is kept: a path of
    /// twelve phone screenshots at full size would be over a hundred megabytes for an app open all day.
    private func loadBefore(_ url: URL?) {
        guard let url else {
            beforeWanted = nil
            if model.before != nil { model.before = nil }
            return
        }
        guard beforeWanted != url else { return }
        beforeWanted = url
        if model.before != nil { model.before = nil }
        Self.pictures.async { [weak self] in
            let image = Narration.thumbnail(url, longest: 800)
            DispatchQueue.main.async {
                guard let self, self.beforeWanted == url, let image else { return }
                self.model.before = (url, image)
            }
        }
    }

    static func walkthroughSummary(for h: Highlights?) -> SessionPanelState.Walkthrough? {
        guard let h else { return nil }
        if h.stepsOn {
            let mark = h.steps[h.index].first
            return SessionPanelState.Walkthrough(active: true, step: h.index + 1, total: h.steps.count, note: mark?.note ?? "", status: "Step \(h.index + 1) of \(h.steps.count)",
                                                 canReplay: false, title: h.title, body: Narration.blocks(mark?.body ?? ""), before: mark?.before)
        }
        guard h.canReplay, h.replayCount > 0 else { return nil }
        let status: String
        switch h.last?.end {
        case .finished?: status = "Walkthrough completed (\(h.replayCount) steps)"
        case .dismissed?: status = "Walkthrough dismissed (\(h.replayCount) steps)"
        default: status = "Walkthrough ready (\(h.replayCount) steps)"
        }
        let walked = h.last?.end == .finished || h.last?.end == .dismissed
        return SessionPanelState.Walkthrough(active: false, step: 0, total: h.replayCount, note: "", status: status, canReplay: true, title: h.replayTitle, fresh: !walked)
    }

    // MARK: The person's answer

    func approve() {
        guard let s = session, !sessions.headStatus(for: s).withoutAPK else { return }
        WorkStore.shared.answerReview(s.worktree.path, .approved, head: s.head)
        workbench.say("Approved \(s.branch ?? s.shortHead) at \(s.shortHead)")
        if PullVerdict.auto { postWhenKnown(s) }
    }

    /// Asking for changes says what to change: a comment written and not yet given goes with it.
    func requestChanges() {
        guard let s = session, !sessions.headStatus(for: s).withoutAPK else { return }
        if !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { send() }
        guard !WorkStore.shared.work(s.worktree.path).pending.isEmpty else {
            model.askingChanges = true   // the panel scrolls to the comment box and puts the cursor in it
            return
        }
        model.askingChanges = false
        WorkStore.shared.answerReview(s.worktree.path, .changes, head: s.head)
        workbench.say("Asked \(s.branch ?? s.shortHead)'s agent for changes")
    }

    func send() {
        guard let s = session else { return }
        let text = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        WorkStore.shared.addComment(s.worktree.path, text: String(text.prefix(4000)), pin: model.pin)
        model.draft = ""
        model.pin = nil
        endPin()
    }

    func remove(_ id: String) {
        guard let s = session else { return }
        WorkStore.shared.removeComment(s.worktree.path, id: id)
    }

    // MARK: Pinning a comment to a node

    func isPinning(_ sim: Simulator?) -> Bool { sim != nil && pinTarget?.sim === sim }

    func togglePin() {
        if model.pin != nil { dropPin(); return }
        if pinTarget != nil || model.pinning { endPin(); return }
        beginPin()
    }

    private func dropPin() {
        if let p = model.pin?.picture { try? FileManager.default.removeItem(atPath: p) }
        model.pin = nil
    }

    /// The next click on the session's device picks what the comment is about.
    func beginPin() {
        guard let s = session, let sim = sessions.simulator(for: s), sim.state == .running else {
            workbench.say("Start the session's simulator to pin a comment to its screen", problem: true)
            return
        }
        model.pinning = true
        let path = s.worktree.path
        queue.async { [weak self] in
            let nodes = ScreenNode.parse(sim.sendSync("nodes", timeout: 10))
            let screen = String(sim.sendSync("activity").split(separator: ".").last ?? "")
            DispatchQueue.main.async {
                guard let self, self.model.pinning, self.session?.worktree.path == path else { return }
                self.pinTarget = (path, sim, nodes, screen)
                self.workbench.pinChanged()
                self.workbench.say("Click what your comment is about on \(s.branch ?? s.shortHead)'s screen")
            }
        }
    }

    func endPin() {
        let had = pinTarget != nil
        if let sim = pinTarget?.sim { workbench.stage.view(for: sim)?.outlined = nil }
        pinTarget = nil
        if model.pinning { model.pinning = false }
        if had { workbench.pinChanged() }
    }

    /// The node at a point of the device: the smallest that holds it.
    private func node(atX x: Int, y: Int) -> ScreenNode? {
        guard let t = pinTarget else { return nil }
        let p = CGPoint(x: x, y: y)
        func area(_ n: ScreenNode) -> CGFloat { n.frame.width * n.frame.height }
        // What has a name says more to an agent than a bare box inside it.
        let holding = t.nodes.filter { $0.frame.contains(p) }
        return holding.filter { !$0.label.isEmpty || !$0.resourceId.isEmpty }.min { area($0) < area($1) } ?? holding.min { area($0) < area($1) }
    }

    /// The pointer moved over the device while pinning: what would be picked is outlined.
    func point(_ sim: Simulator, x: Int, y: Int) {
        guard isPinning(sim) else { return }
        workbench.stage.view(for: sim)?.outlined = node(atX: x, y: y)?.frame
    }

    /// A click: the comment is about that node (or, where there is none, that place on the screen).
    func pick(_ sim: Simulator, x: Int, y: Int) {
        guard isPinning(sim), let t = pinTarget, let dir = WorkStore.shared.pins(t.worktree) else { return }
        let node = node(atX: x, y: y)
        let frame = node?.frame ?? CGRect(x: x - 48, y: y - 48, width: 96, height: 96)
        let label = node.map { n in !n.label.isEmpty ? n.label : (n.resourceId.isEmpty ? "an unlabelled \(n.field ? "field" : (n.click ? "control" : "node"))" : String(n.resourceId.split(separator: "/").last ?? "")) }
            ?? "the screen at \(x),\(y)"
        var pin = Work.Comment.Pin(label: label, frame: [Int(frame.minX), Int(frame.minY), Int(frame.maxX), Int(frame.maxY)], screen: t.screen)
        let size = sim.deviceSize
        let out = dir.appendingPathComponent(UUID().uuidString + ".png")
        queue.async { [weak self] in
            let made = Self.picture(of: sim, frame: frame, device: size, to: out)
            DispatchQueue.main.async {
                guard let self, self.pinTarget?.sim === sim else { try? FileManager.default.removeItem(at: out); return }
                if made { pin.picture = out.path }
                self.dropPin()
                self.model.pin = pin
                self.endPin()
            }
        }
    }

    /// A picture of the screen around a node, the node outlined, for the agent to see what is meant.
    private static func picture(of sim: Simulator, frame: CGRect, device: CGSize, to out: URL) -> Bool {
        let dir = Engine.shared.screenshots
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = "pin-\(UUID().uuidString).png"
        let file = dir.appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: file) }
        guard !sim.sendSync("shot screenshots/\(name)", timeout: 20).hasPrefix("error"),
              let cg = NSBitmapImageRep(data: (try? Data(contentsOf: file)) ?? Data())?.cgImage, device.width > 0 else { return false }
        let k = CGFloat(cg.width) / device.width
        let node = CGRect(x: frame.minX * k, y: frame.minY * k, width: frame.width * k, height: frame.height * k)
        // Room around it, so it can be told where on the screen it is.
        let margin = max(60 * k, min(node.width, node.height) * 0.5)
        var crop = node.insetBy(dx: -margin, dy: -margin)
        if crop.width < 360 * k { crop = crop.insetBy(dx: -(360 * k - crop.width) / 2, dy: 0) }
        if crop.height < 200 * k { crop = crop.insetBy(dx: 0, dy: -(200 * k - crop.height) / 2) }
        crop = crop.intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height)).integral
        guard !crop.isEmpty, let part = cg.cropping(to: crop) else { return false }
        let scale = min(1, 900 / max(crop.width, crop.height))
        let w = max(1, Int(crop.width * scale)), h = max(1, Int(crop.height * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.interpolationQuality = .high
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        // The image's origin is at the top, the context's at the bottom.
        let box = CGRect(x: (node.minX - crop.minX) * scale, y: CGFloat(h) - (node.maxY - crop.minY) * scale, width: node.width * scale, height: node.height * scale)
        ctx.setStrokeColor(Design.difference.cgColor)
        ctx.setLineWidth(3)
        ctx.stroke(box.insetBy(dx: -2, dy: -2))
        guard let image = ctx.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: out, options: .atomic)) != nil
    }

    // MARK: A criterion's moment

    /// Plays a recording from just before a check passed or failed.
    func play(_ c: SessionPanelState.Criterion) {
        guard let path = c.recording else { return }
        let window = MomentPlayer.window(file: URL(fileURLWithPath: path), second: max(0, (c.second ?? 0) - 3), title: c.text)
        players = players.filter(\.isVisible) + [window]
        window.makeKeyAndOrderFront(nil)
    }

    /// Shows the still frame captured when a check ticked this criterion.
    func openPicture(_ c: SessionPanelState.Criterion) {
        guard let path = c.picture else { return }
        let window = PictureViewer.window(file: URL(fileURLWithPath: path), title: c.text)
        players = players.filter(\.isVisible) + [window]
        window.makeKeyAndOrderFront(nil)
    }

    /// Pre-fills the comment box with a reference to criterion `#N` so the person can challenge or request changes on it.
    func challengeCriterion(_ c: SessionPanelState.Criterion) {
        guard model.state?.canAnswer == true else { return }
        let prefix = "Regarding criterion #\(c.id + 1) (\"\(c.text)\"): "
        if model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.draft = prefix
        } else if !model.draft.contains("#\(c.id + 1)") {
            model.draft = prefix + model.draft
        }
        model.askingChanges = true
    }

    /// Opens the session's repo spec file in the person's default text editor (read-only from Greenroom).
    func openSpecFile() {
        guard let s = session, let rel = WorkStore.shared.work(s.worktree.path).spec?.file else { return }
        let url = s.worktree.appendingPathComponent(rel)
        guard FileManager.default.fileExists(atPath: url.path) else {
            workbench.say("Spec file \(rel) is no longer in this worktree", problem: true)
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// Attaches a discovered worktree Markdown file as the session's spec.
    func attachSpecFile(_ relative: String) {
        guard let s = session else { return }
        let wt = s.worktree, path = wt.path
        Task { @MainActor [weak self] in
            let read = SpecFile.read(relative, in: wt)
            switch read {
            case .failure(let f):
                self?.workbench.say(f.message, problem: true)
            case .success(let r):
                let parsed = SpecFile.parse(r.text, name: (r.relative as NSString).lastPathComponent)
                let state = await SpecFile.state(of: r.relative, in: wt)
                WorkStore.shared.setSpec(path, title: parsed.title, text: parsed.text, criteria: parsed.criteria,
                                         link: parsed.link,
                                         file: SpecFile.Source(relative: r.relative, digest: SpecFile.digest(r.text), state: state),
                                         reproduction: parsed.reproduction)
                self?.workbench.say("Attached spec \(r.relative) (\(parsed.criteria.count) criteria)")
            }
        }
    }

    /// Lets the person paste a PRD/ERD/Jira ticket, enter a ticket key/URL for their local Spec Fetch Script, or pick a Markdown file.
    func promptExternalSpec() {
        guard let s = session else { return }
        let alert = NSAlert()
        alert.messageText = "Attach Spec (PRD, ERD, or Jira Ticket)"
        let hasScript = !SpecFile.fetchScript.isEmpty
        alert.informativeText = hasScript
            ? "Paste Markdown/text from a PRD, ERD, or Jira ticket, OR enter a single ticket key/URL (e.g. PROJ-123) to run your local Spec Fetch Script."
            : "Paste Markdown or plain text from a PRD, ERD, or Jira ticket (Greenroom parses headings, Acceptance Criteria, Reproduction, and Ticket links)."
        alert.addButton(withTitle: "Attach")
        alert.addButton(withTitle: "Choose File…")
        alert.addButton(withTitle: "Cancel")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 180))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let tv = NSTextView(frame: scroll.bounds)
        tv.isEditable = true
        tv.isRichText = false
        tv.font = .systemFont(ofSize: 12)
        scroll.documentView = tv
        alert.accessoryView = scroll
        alert.window.initialFirstResponder = tv
        let resp = alert.runModal()
        if resp == .alertSecondButtonReturn {
            let panel = NSOpenPanel()
            panel.directoryURL = s.worktree
            panel.allowedContentTypes = [.plainText]
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let wt = s.worktree.resolvingSymlinksInPath().standardizedFileURL
            let chosen = url.resolvingSymlinksInPath().standardizedFileURL
            let prefix = wt.path.hasSuffix("/") ? wt.path : wt.path + "/"
            if chosen.path.hasPrefix(prefix) {
                attachSpecFile(String(chosen.path.dropFirst(prefix.count)))
            } else if let text = try? String(contentsOf: chosen, encoding: .utf8) {
                let parsed = SpecFile.parse(text, name: chosen.lastPathComponent)
                WorkStore.shared.setSpec(s.worktree.path, title: parsed.title, text: parsed.text, criteria: parsed.criteria,
                                         link: parsed.link, source: "doc", sourceId: chosen.lastPathComponent, reproduction: parsed.reproduction)
                workbench.say("Attached spec \(chosen.lastPathComponent) (\(parsed.criteria.count) criteria)")
            }
            return
        }
        guard resp == .alertFirstButtonReturn else { return }
        let raw = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        // A single-line ticket key or URL with a configured local Spec Fetch Script runs that script off the main thread.
        if !raw.contains("\n"), hasScript {
            let wt = s.worktree, branch = s.branch
            workbench.say("Fetching spec \(raw)…")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = SpecFile.fetchExternal(ref: raw, worktree: wt, branch: branch)
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch result {
                    case .failure(let f): self.workbench.say(f.message, problem: true)
                    case .success(let ext):
                        WorkStore.shared.setSpec(wt.path, title: ext.parsed.title, text: ext.parsed.text, criteria: ext.parsed.criteria,
                                                 link: ext.parsed.link, source: ext.source ?? "external", sourceId: ext.sourceId,
                                                 reproduction: ext.parsed.reproduction)
                        self.workbench.say("Attached spec \(ext.parsed.title) (\(ext.parsed.criteria.count) criteria)")
                    }
                }
            }
            return
        }
        let parsed = SpecFile.parse(raw, name: "Pasted Spec")
        let inferred = SpecFile.inferSource(ref: parsed.link ?? raw, link: parsed.link)
        WorkStore.shared.setSpec(s.worktree.path, title: parsed.title, text: parsed.text, criteria: parsed.criteria,
                                 link: parsed.link, source: inferred == "external" ? "pasted" : inferred, reproduction: parsed.reproduction)
        workbench.say("Attached spec \(parsed.title) (\(parsed.criteria.count) criteria)")
    }

    // MARK: Merge

    private func info(_ s: Session) -> Merger.Info? {
        guard let r = pulls[s.worktree.path], case .success(let info) = r.result else { return nil }
        return info
    }

    /// Reads the session's pull request again when what is known is old, or of another commit.
    private func refreshPull(_ s: Session, force: Bool = false) {
        let path = s.worktree.path
        guard GitHubRemote.has(s.workspace), s.branch != nil, !reading.contains(path) else { return }
        if !force, let known = pulls[path], known.head == s.head, WorkStore.now().timeIntervalSince(known.at) < 60 { return }
        // With no pull request known for the branch there is nothing to ask about, until the row finds one.
        if !force, s.githubPR == nil, pulls[path] != nil, !Engine.agentCheck { return }
        reading.insert(path)
        let head = s.head
        let asked = changed[path, default: 0]
        Task { @MainActor [weak self] in
            let result = await Merger.read(s)
            guard let self else { return }
            self.reading.remove(path)
            // A merge ended while GitHub was being asked: this answer is of before it, so it is asked again.
            guard self.changed[path, default: 0] == asked else { self.refreshPull(s, force: true); return }
            self.pulls[path] = (result, WorkStore.now(), head)
            if self.session?.worktree.path == path { self.reload() }
        }
    }

    /// Counts the merges tried per worktree: an answer GitHub gave to a question from before one is not kept.
    private var changed: [String: Int] = [:]

    func mergeLine(for s: Session) -> MergeLine {
        let path = s.worktree.path
        guard let known = pulls[path] else {
            return s.githubPR.map { MergeLine(number: $0.number, title: $0.title, detail: "Reading it from GitHub…") } ?? MergeLine()
        }
        switch known.result {
        case .failure(let f):
            return MergeLine(number: s.githubPR?.number, title: s.githubPR?.title ?? "", detail: "", blocked: f.message)
        case .success(nil):
            return MergeLine(none: true)
        case .success(let info?):
            var line = MergeLine(number: info.number, title: info.title)
            line.busy = merging == path
            line.merged = info.state == "MERGED"
            if let why = Merger.block(info, session: s) {
                line.blocked = why
            } else {
                line.canMerge = merging == nil
                line.detail = info.checksLine + " · " + (info.mergeable == "MERGEABLE" ? "can be merged into \(info.base)" : "GitHub is still working out whether it can be merged")
            }
            // What was checked here, on the pull request: said of the commit it is at, so never of one it has not got.
            if info.head == s.head, info.state != "CLOSED" {
                let work = WorkStore.shared.work(path)
                if let p = work.posted, p.signature == PullVerdict.signature(work, head: s.head) {
                    line.posted = "What was checked here is on the pull request, since " + Self.ago(p.at)
                } else {
                    line.canPost = posting == nil && merging == nil
                }
                line.posting = posting == path
            }
            return line
        }
    }

    /// A session with no pull request: the person asks its agent for one, as a comment like any other.
    func askForPull() {
        guard let s = session else { return }
        let text = "Please open a pull request for this branch."
        guard !WorkStore.shared.work(s.worktree.path).pending.contains(where: { $0.text == text }) else { return }
        WorkStore.shared.addComment(s.worktree.path, text: text)
        workbench.say("Asked \(s.branch ?? s.shortHead)'s agent for a pull request: it hears with its next call or its turn's end")
    }

    // MARK: What was checked, on the pull request

    /// The comment for a session as it stands, and what it is of.
    private func verdict(of s: Session, info: Merger.Info) -> (body: String, signature: String) {
        let work = WorkStore.shared.work(s.worktree.path)
        let entry = sessions.evidence.entry(of: s.worktree.path)
        let body = PullVerdict.markdown(work, head: s.head, build: sessions.currentBuild(of: s)?.key,
                                        repository: PullVerdict.repository(of: info.url), changes: entry)
        return (body, PullVerdict.signature(work, head: s.head))
    }

    /// Posts what was checked on the session's pull request, as the person. `quiet`: it follows an approval or
    /// goes before a merge, and says something only when it fails. Answers why it was not posted (nil: it was, or
    /// what stands is there already).
    @MainActor @discardableResult
    func post(_ s: Session, info: Merger.Info, quiet: Bool) async -> String? {
        let path = s.worktree.path
        guard info.head == s.head else { return "the pull request is at \(info.head.prefix(7)) and this session at \(s.shortHead): push first" }
        // Whether the spec's file is committed is said in the comment: asked now, not as it was when last read.
        if let file = WorkStore.shared.work(path).spec?.file {
            let state = await SpecFile.state(of: file, in: s.worktree)
            WorkStore.shared.setSpecFileState(path, state)
        }
        let (body, signature) = verdict(of: s, info: info)
        if WorkStore.shared.work(path).posted?.signature == signature { return nil }
        posting = path
        reload()
        let result = await PullVerdict.post(body, to: info.number, in: s.worktree)
        posting = nil
        var why: String?
        switch result {
        case .success(let url):
            WorkStore.shared.notePosted(path, Work.Posted(signature: signature, head: s.head, at: WorkStore.now(), url: url))
            if !quiet { workbench.say("Posted what was checked to #\(info.number)") }
        case .failure(let f):
            why = f.message
            workbench.say("Not posted to #\(info.number): \(f.message)", problem: true)
        }
        reload()
        return why
    }

    /// The panel's button.
    func postVerdict() {
        guard let s = session, posting == nil, let info = info(s) else { return }
        Task { @MainActor [weak self] in await self?.post(s, info: info, quiet: false) }
    }

    /// After an approval, with the person's switch on: the session's pull request is read if it is not known yet,
    /// and what was checked is posted when it is open at the commit that was approved.
    private func postWhenKnown(_ s: Session) {
        guard GitHubRemote.has(s.workspace), s.branch != nil else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            var known = self.info(s)
            if known == nil || known?.head != s.head, case .success(let read?) = await Merger.read(s) {
                known = read
                self.pulls[s.worktree.path] = (.success(read), WorkStore.now(), s.head)
            }
            guard let info = known, info.state == "OPEN", info.head == s.head else { return }
            await self.post(s, info: info, quiet: false)
        }
    }

    func merge() {
        guard let s = session, merging == nil, let info = info(s), Merger.block(info, session: s) == nil else { return }
        let path = s.worktree.path
        let spec = WorkStore.shared.work(path).spec
        let criteria = (failed: spec?.criteria.filter { $0.state == .failed }.count ?? 0, unchecked: spec?.criteria.filter { $0.state == .none }.count ?? 0)
        let warnings = Merger.warnings(info, session: s, approved: sessions.approvalStands(s), criteria: criteria)
        Merger.ask(info, warnings: warnings, in: workbench.window) { [weak self] method in
            guard let self, let method else { return }
            self.merging = path
            self.reload()
            Task { @MainActor [weak self] in
                // With the person's switch on, what was checked is said on the pull request before it is merged.
                // A comment that could not be posted is said, and stops no merge.
                if PullVerdict.auto { await self?.post(s, info: info, quiet: true) }
                let why = await Merger.merge(info, method: method, in: s.worktree)
                guard let self else { return }
                self.merging = nil
                self.changed[path, default: 0] += 1
                if let why {
                    self.workbench.say("Not merged: \(why)", problem: true)
                } else {
                    self.workbench.say("Merged #\(info.number) into \(info.base)")
                    SummaryStore.shared.merged(path)
                    if case .success(var done?) = self.pulls[path]?.result { done.state = "MERGED"; self.pulls[path]?.result = .success(done) }
                }
                self.refreshPull(s, force: true)
                if why == nil { self.sessions.pullsChanged(in: s.workspace) }   // its row moves to Completed
                self.reload()
            }
        }
    }

    // MARK: The person, for scripts/mcp-check.py

    /// Only with `--agent-check`: the check cannot click, so it writes what the person would do to
    /// `review-person-check.json` in the state folder: {"worktree", "comment"?, "pin": [x, y]?, "answer": "approved"|"changes"?,
    /// "take": true|false?}.
    /// It is done through the same functions the panel's buttons call, and the file is replaced by `.done`.
    private func watchForCheck() {
        let file = Engine.shared.state.appendingPathComponent("review-person-check.json")
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, let data = try? Data(contentsOf: file) else { return }
            try? FileManager.default.removeItem(at: file)
            guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let path = o["worktree"] as? String,
                  let s = self.sessions.sessions.first(where: { $0.worktree.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path }) else {
                try? Data("no such session".utf8).write(to: file.appendingPathExtension("done"))
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                var said = "ok"
                self.sessions.focus = s.worktree.path
                self.reload()
                if let text = o["comment"] as? String {
                    self.model.draft = text
                    if let at = o["pin"] as? [Int], at.count == 2 {
                        self.beginPin()
                        for _ in 0..<100 where self.pinTarget == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                        if let sim = self.pinTarget?.sim { self.pick(sim, x: at[0], y: at[1]) } else { said = "no simulator to pin to" }
                        for _ in 0..<200 where self.model.pin == nil && self.pinTarget != nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                        if self.model.pin?.picture == nil { said = "the pin has no picture" }
                    }
                    self.send()
                }
                if let take = o["take"] as? Bool, take != self.isTaken(s) { self.toggleTakeOver() }
                switch o["answer"] as? String {
                case "approved"?: self.approve()
                case "changes"?: self.requestChanges()
                default: break
                }
                try? Data(said.utf8).write(to: file.appendingPathExtension("done"))
            }
        }
        RunLoop.main.add(t, forMode: .common)
    }
}
