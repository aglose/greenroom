import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// The main window: running simulators and recent APKs in a sidebar, the selected simulator beside it,
/// device controls in the toolbar. An APK dropped anywhere on the window opens.
final class Workbench: NSObject, NSWindowDelegate, NSToolbarDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let window: NSWindow
    private let table = NSTableView()
    private let grid = SimulatorGrid(frame: .zero)
    private let memoryMeter = MemoryMeter()
    /// The stage of devices, for the checks.
    var stage: SimulatorGrid { grid }
    /// Every running simulator at once, tiled, rather than the chosen one alone.
    private(set) var sideBySide = false
    /// Input in one simulator, and the toolbar's commands, go to all of them.
    private(set) var mirror = false
    /// The matrix wall's simulators (MatrixWall.swift), empty when none runs.
    var matrixSims: [Simulator] = []
    /// Bumped by every run and close of the matrix (a pending check or callback can tell its wall is gone).
    var matrixGeneration = 0
    /// Side by side and mirroring as they were before the matrix took them over, put back when it closes.
    var beforeMatrix: (sideBySide: Bool, mirror: Bool)?

    /// A click at a fraction of the chosen simulator's screen, routed as the mouse's would be (mirrored when on). Checks.
    func clickForCheck(_ f: CGPoint) {
        guard let sim = selected, let v = grid.view(for: sim) else { return }
        v.route?(.touch("down", f), v); v.route?(.touch("up", f), v)
    }
    /// Differences between the chosen simulator and the others are found and marked as the apps are used.
    private(set) var comparing = false
    /// The inspector pane is open: the pointer picks nodes on the chosen simulator.
    private(set) var inspecting = false
    private let inspector = Inspector()
    /// The unified bottom dock (Log, Timeline, Compare) and flight recorder state.
    private let logPanel = LogPanel(frame: .zero)
    private lazy var bottomDock = BottomDock(logPanel: logPanel, timeline: timeline)
    private var bottomDockHeight: NSLayoutConstraint!
    private var bottomDockSavedHeight: CGFloat = 216
    private(set) var showingBottomDock = false
    var showingLog: Bool { showingBottomDock && bottomDock.activeTab == .log }
    var showingTimeline: Bool { showingBottomDock && bottomDock.activeTab == .timeline }
    private var logErrorCount = 0
    private var networkRuleCount = 0
    /// What the stage's "Can't reach" notice last showed for the selected simulator, and the addresses its × put away.
    private var unreachable: [Unreachable] = []
    private var unreachableDismissed: [ObjectIdentifier: Set<String>] = [:]
    private var unreachableExpiry: DispatchWorkItem?
    private var recording = Set<ObjectIdentifier>()
    private var recordingStarted: [ObjectIdentifier: Date] = [:]
    private var recordTimer: Timer?
    private let compareQueue = DispatchQueue(label: "greenroom-compare")
    private var compareScheduled = false
    private var compareTimer: Timer?
    /// What agents have done here, and the persistent right-drawer panel that shows it.
    let agentActivity = AgentActivity()
    var agentTools: AgentTools? {
        didSet {
            let panel = agentTools.map {
                AgentPanel(activity: agentActivity, tools: $0, selected: { [weak self] in
                    self?.selected.flatMap { self?.sessions.session(forSimulator: $0) }.map { ($0.worktree.path, $0.branch ?? $0.shortHead) }
                })
            }
            panel?.onClose = { [weak self] in self?.show(nil, closing: .agent) }
            panel?.onSay = { [weak self] text, problem in self?.toast.show(text, problem: problem) }
            agentPanel = panel
            mountAgentPanel()
        }
    }
    private var agentPanel: AgentPanel?
    private let agentHost = NSView()
    /// The review side: the session panel that shares the agent pane, the loop strip, pins and Merge (Review.swift).
    private(set) lazy var review = ReviewController(workbench: self)
    /// The agent pane shows every agent's calls (the old panel) instead of the chosen session.
    private(set) var agentPaneAll = false
    private var gridTop: NSLayoutConstraint!
    /// The chosen simulator, for the review side.
    var chosen: Simulator? { selected }
    func say(_ text: String, problem: Bool = false) { lastSaid = text; toast.show(text, problem: problem) }
    /// The last thing the review side said in the toast (for a check).
    private(set) var lastSaid = ""
    private let status = NSTextField(wrappingLabelWithString: "")
    // The floating chrome: a glass bar along the top, a badged rail on the right, override pills & Agent HUD on stage.
    private let header = GlassView()
    private var headerBar: NSStackView?
    private var sidebarCollapseObserver: NSKeyValueObservation?
    private let rail = GlassView(radius: 14)
    private let overrideBar = NSStackView()
    private let agentHud = GlassView(radius: 18)
    private let agentHudDot = NSView()
    private let agentHudLabel = NSTextField(labelWithString: "")
    private var agentHudPause: GlassButton!
    private var appChip: GlassButton!
    private var deviceButton: GlassButton!
    private var deviceButtons: [GlassButton] = []
    private var muteButton: GlassButton!
    private var exitMatrixButton: GlassButton!
    private var mirrorButton: GlassButton!
    private var layoutButtons: [GlassButton] = []
    private var recordButton: GlassButton!
    private var saveRecordButton: GlassButton!
    private var railButtons: [String: GlassButton] = [:]
    private var railLabels: [String: String] = [:]
    /// The rail's buttons from top to bottom, by id.
    private var railOrder: [String] = []
    /// The floating chrome and the library's split item (for a check).
    var chromeForCheck: (header: NSView, rail: NSView, buttons: [String: GlassButton], order: [String], sidebar: NSSplitViewItem) {
        (header, rail, railButtons, railOrder, splitController.splitViewItems[0])
    }
    private var railBadges: [String: NSTextField] = [:]
    private var railDots: [String: NSView] = [:]
    private var railDotCompactConstraints: [NSLayoutConstraint] = []
    private var railDotExpandedConstraints: [NSLayoutConstraint] = []
    private var railBadgeCompactConstraints: [NSLayoutConstraint] = []
    private var railBadgeExpandedConstraints: [NSLayoutConstraint] = []
    private var railSectionLabels: [NSTextField] = []
    private var railDividerWidths: [NSLayoutConstraint] = []
    private var railButtonWidths: [NSLayoutConstraint] = []
    private var railColumn: NSStackView?
    private var railToggleButton: GlassButton?
    private var railExpanded = false
    private static let railExpandedKey = "GreenroomRailExpanded"
    /// Stage width at which the right rail expands automatically to show labels (when the user has not overridden it).
    private static let railAutoExpandWidth: CGFloat = 1060
    private static let railCompactReserved: CGFloat = 68
    private static let railExpandedReserved: CGFloat = 172
    private var railReservedWidth: CGFloat { railExpanded ? Self.railExpandedReserved : Self.railCompactReserved }
    /// Whether the right rail is currently showing text labels alongside its icons (for checks and tests).
    var isRailExpanded: Bool { railExpanded }
    private var splitController: NSSplitViewController!
    // The timeline dock (hosted in BottomDock).
    private let timeline = TimelineDock(frame: .zero)
    private var gridTrailing: NSLayoutConstraint!

    // MARK: Panes built when first shown

    // The right-hand panes and the full-stage sheets are built the first time they are shown, not with the window.
    // Laid out with it, they were four fifths of its constraints, and Auto Layout's tables grow faster than their
    // number: tens of megabytes at launch for panes nobody had opened. Each `…IfBuilt` is nil until its pane was
    // shown once. Code that only asks a pane something (is it open, which overrides are on) or tells it news asks
    // that one: a pane never built answers as an empty one would. The plain name builds the pane, on the main thread.
    private var networkPaneIfBuilt: NetworkPane?
    private var devicePaneIfBuilt: DevicePane?
    private var testsPaneIfBuilt: TestsPane?
    private var diagnosticsPaneIfBuilt: DiagnosticsPane?
    private var recordingsPaneIfBuilt: RecordingsPane?
    private(set) var snapshotReviewIfBuilt: SnapshotReview?
    private(set) var screenMapIfBuilt: ScreenMap?
    private(set) var changesSheetIfBuilt: ChangesSheet?
    /// What lies over the stage, from the bottom up, as it was stacked when all of it was built at launch: one
    /// built later goes in under whichever of these is already there above it.
    private enum Layer: Int { case network, device, inspector, tests, diagnostics, recordings, agent, header, snapshots, map, changes, rail }
    private var layers: [Layer: NSView] = [:]
    /// The view the panes, the bar, the rail and the sheets are in.
    private var paneHost: NSView!
    /// The panes of the right-hand slot that are in the window: the view, the constraint that slides it, its width.
    private var slots: [RightPane: (view: NSView, leading: NSLayoutConstraint, width: CGFloat)] = [:]
    /// The height the tallest pane (Recordings) needs of the window. Built with the window, the panes held it this
    /// tall from the start (more than `contentMinSize`); the window keeps that floor, so that a pane first opened
    /// in a window at its smallest does not make it grow. `settle` says so in the log if a pane comes to need more.
    private static let paneFloor: CGFloat = 585
    /// The right-hand slot holds one glass drawer at a time; opening one sends the one there away.
    enum RightPane { case device, inspector, network, tests, diagnostics, recordings, agent }
    private(set) var rightPane: RightPane?
    private var returnToReview = false
    private var reviewBackPill: GlassButton?
    var isShowingReviewBackPill: Bool { !(reviewBackPill?.isHidden ?? true) }
    private var paneWidths: [RightPane: NSLayoutConstraint] = [:]
    var showingNetwork: Bool { rightPane == .network }
    var showingDevice: Bool { rightPane == .device }
    var showingTests: Bool { rightPane == .tests }
    var showingDiagnostics: Bool { rightPane == .diagnostics }
    var showingRecordings: Bool { rightPane == .recordings }
    var showingAgent: Bool { rightPane == .agent }
    /// Wide enough for a tree eight levels deep with its class, id and text, and the properties' names and values.
    private static let inspectorWidth: CGFloat = 380
    private static let agentWidth: CGFloat = 360
    private static let deviceWidth: CGFloat = 384
    // Tests pane (right slot, shared with Device and Network).
    private static let testsWidth: CGFloat = 520
    // Diagnostics pane (extras): performance, accessibility audit, background work, clipboard, skin.
    private static let diagnosticsWidth: CGFloat = 420
    // Recordings pane (right slot): see RecordingsPane.swift.
    private static let recordingsWidth: CGFloat = 470
    /// The APK screen (File > Run an APK…): on the stage only while `showingAPK`.
    private let emptyStage = EmptyStage(frame: .zero)
    /// What the stage shows with nothing running: waiting for an agent.
    private let waitingStage = WaitingStage(frame: .zero)
    /// What the stage shows for a chosen session with no simulator.
    private let sessionStage = SessionStage(frame: .zero)
    /// Whether it is shown, and what it says (for a check).
    var sessionStageShown: Bool { stageWanted[ObjectIdentifier(sessionStage)] ?? !sessionStage.isHidden }
    var sessionStageTexts: [String] { sessionStage.texts }
    /// All of what it shows (for a check).
    var sessionStageWords: StageWords { sessionStage.words }
    /// The Connect screen (first run, and File > Connect Agents…): on the stage only while `showingConnect`.
    private let connectStage = ConnectStage(frame: .zero)
    private var showingConnect = false
    private var showingAPK = false
    private var simulatorsSeen = 0
    private var stageWanted: [ObjectIdentifier: Bool] = [:]
    let toast = Toast(frame: .zero)
    let palette = Palette(frame: .zero)
    private let scrim = Scrim()
    // Screenshot tests (SnapshotReview.swift) and the screen map (ScreenMap.swift) are full-stage sheets, built
    // when first opened: `snapshotReview` and `screenMap`, below.
    /// The running walk in the top bar, while the map is closed as well as open.
    let walkChip = WalkProgressChip()
    /// The job queue, in the top bar whichever session is shown (JobsUI.swift).
    let jobsChip = JobsChip()
    /// How many sessions are ready, need the person or are at work, in the top bar (AttentionUI.swift).
    let attentionChip = AttentionChip()
    /// The scripts agents proposed that wait for the person, in the top bar (ScriptsChip.swift).
    let scriptsChip = ScriptsChip()
    // Changes (ChangesSheet.swift), a build against a base, is a full-stage sheet as well: `changesSheet`, below.
    private(set) var showingPalette = false
    private static let networkWidth: CGFloat = 600
    private var rows: [Row] = []
    /// What each row showed when it was drawn (`key(of:)`): a reload redraws only the rows whose key moved.
    private var rowKeys: [String] = []
    private var sidebarPending = false
    /// Rows are on their way to new places (a session going to Completed): the next look at them waits for that.
    private var sidebarMoving = 0
    private var sidebarWaiting = false
    private(set) var selected: Simulator?
    /// The Sessions section of the sidebar (SessionsController.swift).
    let sessions = SessionsController()

    private enum Row {
        case header(String)
        /// A group of the sidebar by attention ("Ready for review"), and how many rows it holds.
        case attentionHeader(Attention, Int)
        /// A repository, under the groups: its name and its + menu (the sidebar by attention has no header for it).
        case repository(String, URL, hidden: Int)
        /// A repository's header, with its + menu; `hidden` is how many of its worktrees the menu holds.
        case sessionsHeader(String, URL, hidden: Int)
        /// "Add a session" under a repository that shows none.
        case addSession(URL, hidden: Int)
        case suggestion(Session)
        /// The repository's main, kept built by itself (MainBuild.swift).
        case main(MainRow)
        case session(Session)
        case pull(PullRow)
        case simulator(Simulator)
        case recent(URL)
        case claudeOffer(ClaudeOffer)
        case claudeTitles
    }

    private static let hint = ""

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 780),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = Variant.name
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 900, height: 560)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        Variant.addBadge(to: window)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Design.stage

        let split = NSSplitViewController()
        splitController = split
        let side = NSSplitViewItem(sidebarWithViewController: sidebarController())
        side.minimumThickness = 280
        side.maximumThickness = 480
        side.isCollapsed = UserDefaults.standard.bool(forKey: Self.sidebarHiddenKey)   // open until the person folds it away
        split.addSplitViewItem(side)
        sidebarCollapseObserver = side.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateHeaderInset() }
        }
        let content = NSViewController()
        let stack = StageBackground()
        let loopStrip = review.stripView
        for v in [grid, waitingStage, sessionStage, connectStage, emptyStage, loopStrip, overrideBar, agentHud, bottomDock, toast] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; stack.addSubview(v) }
        // The loop strip sits over the devices of the chosen session, and the stage makes room for it.
        gridTop = grid.topAnchor.constraint(equalTo: stack.topAnchor, constant: Design.barHeight + 8)
        review.onStrip = { [weak self] on in self?.gridTop.constant = Design.barHeight + 8 + (on ? 44 : 0) }
        emptyStage.isHidden = true
        sessionStage.isHidden = true
        sessionStage.onAction = { [weak self] in
            guard let self, let staged = self.sessions.stagedSession else { return }
            // CI can replace the build between drawing the button and the click.
            let shown = self.sessionStage.words
            guard shown == self.sessions.stageWords(for: staged) else { self.reload(); return }
            if shown.launchAPK != nil { self.sessions.activate(staged) }
            else if shown.failure != nil { self.sessions.openError(of: staged) }
        }
        connectStage.isHidden = true
        connectStage.flow.onDone = { [weak self] in self?.leaveConnectScreen() }
        connectStage.flow.onRunAPK = { [weak self] in self?.runAPK(nil) }
        ConnectModel.shared.onChange = { [weak self] in self?.reloadWaitingStage() }
        emptyStage.onOpen = { [weak self] in self?.open($0) }
        emptyStage.onBack = { [weak self] in self?.leaveAPKScreen() }
        waitingStage.onRunAPK = { [weak self] in self?.runAPK(nil) }
        waitingStage.onAddRepo = { [weak self] in self?.addRepository(nil) }
        waitingStage.onConnect = { [weak self] in self?.connectAgents(nil) }
        DevHooks.shared.install(workbench: self, in: stack, over: grid)   // developer hooks (DevHooks.swift)
        emptyStage.onChoose = { NSApp.sendAction(Selector(("openDocument:")), to: nil, from: nil) }
        bottomDock.isHidden = true
        bottomDockHeight = bottomDock.heightAnchor.constraint(equalToConstant: 0)
        gridTrailing = grid.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -68)
        // What stands on the stage (the dock's bars, a card) may be wider than the room a pane leaves: it then runs
        // under the pane. It never pushes the window wider.
        gridTrailing.priority = .dragThatCannotResizeWindow

        overrideBar.orientation = .horizontal
        overrideBar.spacing = 6
        overrideBar.alignment = .centerY
        overrideBar.isHidden = true

        buildAgentHud()
        // On a narrow stage a notice's words give way, and nothing else.
        let overrideBarFits = overrideBar.leadingAnchor.constraint(greaterThanOrEqualTo: grid.leadingAnchor, constant: 14)
        overrideBarFits.priority = .defaultLow + 1
        NSLayoutConstraint.activate([
            gridTop,
            loopStrip.topAnchor.constraint(equalTo: stack.topAnchor, constant: Design.barHeight + 8),
            loopStrip.leadingAnchor.constraint(equalTo: grid.leadingAnchor, constant: 14),
            loopStrip.trailingAnchor.constraint(equalTo: grid.trailingAnchor, constant: -14),
            loopStrip.heightAnchor.constraint(equalToConstant: 38),
            grid.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            gridTrailing,
            grid.bottomAnchor.constraint(equalTo: bottomDock.topAnchor, constant: -6),
            emptyStage.topAnchor.constraint(equalTo: grid.topAnchor),
            emptyStage.bottomAnchor.constraint(equalTo: grid.bottomAnchor),
            emptyStage.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
            emptyStage.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
            sessionStage.topAnchor.constraint(equalTo: grid.topAnchor),
            sessionStage.bottomAnchor.constraint(equalTo: grid.bottomAnchor),
            sessionStage.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
            sessionStage.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
            waitingStage.topAnchor.constraint(equalTo: grid.topAnchor),
            waitingStage.bottomAnchor.constraint(equalTo: grid.bottomAnchor),
            waitingStage.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
            waitingStage.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
            connectStage.topAnchor.constraint(equalTo: grid.topAnchor),
            connectStage.bottomAnchor.constraint(equalTo: grid.bottomAnchor),
            connectStage.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
            connectStage.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
            overrideBar.trailingAnchor.constraint(equalTo: grid.trailingAnchor, constant: -14),
            overrideBar.topAnchor.constraint(equalTo: grid.topAnchor, constant: 12),
            overrideBarFits,
            agentHud.leadingAnchor.constraint(equalTo: grid.leadingAnchor, constant: 14),
            agentHud.topAnchor.constraint(equalTo: grid.topAnchor, constant: 12),
            agentHud.trailingAnchor.constraint(lessThanOrEqualTo: grid.trailingAnchor, constant: -14),
            toast.trailingAnchor.constraint(equalTo: grid.trailingAnchor, constant: -14),
            toast.bottomAnchor.constraint(equalTo: bottomDock.topAnchor, constant: -12),
            bottomDock.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: Design.margin),
            bottomDock.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
            bottomDock.bottomAnchor.constraint(equalTo: stack.bottomAnchor, constant: -Design.margin),
            bottomDockHeight,
        ])
        let drop = DropTarget(content: stack) { [weak self] in self?.open($0) }
        content.view = drop
        buildChrome(in: drop)
        linkPanes()
        grid.onClose = { [weak self] in self?.close(device: $0) }
        memoryMeter.onReading = { [weak self] in self?.grid.memoryLabel.show($0) }
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 520
        split.addSplitViewItem(contentItem)
        inspector.onPick = { [weak self] rect in
            guard let self, let sim = self.selected else { return }
            self.grid.view(for: sim)?.outlined = rect
        }
        inspector.onHover = { [weak self] rect in
            guard let self, let sim = self.selected else { return }
            self.grid.view(for: sim)?.hovered = rect
        }
        inspector.onAllBounds = { [weak self] rects in
            guard let self, let sim = self.selected else { return }
            self.grid.view(for: sim)?.allBounds = rects
        }
        inspector.onHot = { [weak self] rects in
            guard let self, let sim = self.selected else { return }
            self.grid.view(for: sim)?.hotBounds = rects
        }
        inspector.onClose = { [weak self] in self?.setInspecting(false) }
        inspector.onSay = { [weak self] text, problem in self?.toast.show(text, problem: problem) }
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1080, height: 780))

        // An empty toolbar only gives the title bar the height that centres the window buttons on the glass bar.
        let toolbar = NSToolbar(identifier: "workbench-empty")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.setContentSize(NSSize(width: 1440, height: 900))

        window.setFrameAutosaveName("Workbench3")   // the glass layout wants a larger first window
        if window.frame.origin == .zero { window.center() }
        if !side.isCollapsed {
            let saved = UserDefaults.standard.double(forKey: Self.sidebarWidthKey)
            let target = saved >= 280 && saved <= 480 ? CGFloat(saved) : 336
            split.splitView.setPosition(target, ofDividerAt: 0)
        }
        NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split.splitView, queue: .main) { [weak self] _ in
            guard let self, let side = self.splitController?.splitViewItems.first, !side.isCollapsed else { return }
            let w = side.viewController.view.frame.width
            if w >= 280 && w <= 480 { UserDefaults.standard.set(Double(w), forKey: Self.sidebarWidthKey) }
        }
        Engine.shared.onChange = { [weak self] in self?.reload() }
        NotificationCenter.default.addObserver(forName: SharedDevice.changed, object: nil, queue: .main) { [weak self] note in
            guard let self, let device = note.object as? SharedDevice else { return }
            self.deviceChanged(device)
        }
        reload()
        sessions.onChange = { [weak self] in self?.setNeedsSidebar() }   // the rows only: the stage did not change
        sessions.install(workbench: self)
        lookAtFirstRun()   // after the repositories are loaded: someone who has one is past first run
        let quick = QuickSignIn(workbench: self)
        quickSignIn = quick
        ScriptWindow.onOffersChanged = { [weak quick] in quick?.refresh() }
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        newFrame
    }

    /// The "Sign in with…" button on a device whose screen a script signed in from before (SignInOffers).
    private var quickSignIn: QuickSignIn?

    // MARK: Opening and selecting

    /// `behind`: an app of a device several share (SharedDevice), started behind the one in front. It is not chosen and
    /// not put beside the others, and the stage hears of it from its device, once it is one of the device's: told of a
    /// new simulator before that, it drew it as a device of its own for a moment.
    @discardableResult
    func open(_ apk: URL, remember: Bool = true, options: [String] = [], fromAgent: Bool = false, behind: Bool = false) -> Simulator? {
        Reports.shared.count(.apkOpened)
        let told = Engine.shared.onChange
        if behind { Engine.shared.onChange = nil }
        defer { if behind { Engine.shared.onChange = told } }
        do {
            // Plain launches keep their app data per device (DeviceData); a session's, or any naming a slot, keep theirs.
            let engine = Engine.shared
            let others = engine.simulators.filter(\.isAlive) + engine.closing
            // The bundled sample app is shown in dark appearance unless the launch names one (Self.sampleOptions).
            let shown = Self.sampleOptions(for: apk, options)
            let slotted = DeviceData.options(for: apk, shown, others: others, root: engine.engineState.appendingPathComponent("cache/data", isDirectory: true))
            let sim = try engine.open(apk: apk, options: slotted)
            if sim.displayLabel == nil, let stored = storedBuildLabel(for: apk) { sim.labelled(as: stored) }
            if remember {
                Recents.add(apk)
                // Not a check's: File > Open Recent is the person's, as their list of recent APKs is (Recents).
                if !CheckedDefault.inCheck { NSDocumentController.shared.noteNewRecentDocumentURL(apk) }
            }
            sim.onState = { [weak self, weak sim] state in
                guard let self, let sim else { return }
                switch state {
                case .starting: break
                case .running:
                    self.grid.view(for: sim)?.setMessage("")
                    if sim.restarts > 0 { self.appRestarted(sim) }
                case .restarting: self.grid.view(for: sim)?.setMessage(SimulatorView.comingMessage(sim))
                case .ended(let code):
                    if code != 0, sim.asksToMoveSharedData, !sim.options.contains(LaunchSettings.moveSharedData) {
                        self.retryMovingSharedData(sim)
                    } else {
                        self.grid.view(for: sim)?.setMessage(Self.ended(sim, code))
                    }
                    DeviceData.release(sim)   // a clone or fresh slot goes once nothing uses it
                }
                self.reload()
            }
            if behind {
                simulatorsSeen += 1   // no new device for the stage to make room for
            } else if fromAgent, selected?.isAlive == true, Engine.shared.simulators.filter(\.isAlive).count > 1 {
                sideBySide = true   // an agent's second simulator goes beside the first, not over it
                reload()
            } else {
                select(sim)
            }
            return sim
        } catch {
            if !fromAgent { NSAlert(error: error).beginSheetModal(for: window) }
            return nil
        }
    }

    /// The sample app Greenroom ships (apksim's test app, Material 3 Expressive) is shown dark by default, as its
    /// screenshots are: a launch that names an appearance keeps it, and every other APK follows its own default.
    static func sampleOptions(for apk: URL, _ options: [String]) -> [String] {
        let sample = Engine.shared.root.deletingLastPathComponent().appendingPathComponent("engine-testapp.apk")
        guard apk.standardizedFileURL.path == sample.standardizedFileURL.path else { return options }
        if options.contains(where: { $0 == "--appearance" || $0.hasPrefix("--appearance=") }) { return options }
        return ["--appearance", "dark"] + options
    }

    /// The app crashed because one of its native libraries is 4 KB aligned with writable data on a code page, which
    /// macOS cannot map, and the engine said `--move-shared-data` would fix it: relaunches once with it, in the same
    /// place and on the same data, and remembers it (in the repository's launch options, or for this APK).
    private func retryMovingSharedData(_ sim: Simulator) {
        let flag = LaunchSettings.moveSharedData
        let root = sessions.workspaceRoot(ofEnded: sim)
        if let root { sessions.addLaunchOption(flag, for: root) } else { LaunchSettings.rememberMovesSharedData(sim.apk) }
        grid.view(for: sim)?.setMessage("\(sim.name) needs \(flag): relaunching with it…")
        let label = sim.labelling
        let whose = root.map { "\($0.lastPathComponent)'s launch options" } ?? "this APK"
        DevHooks.shared.relaunch(sim, options: sim.options + [flag]) { [weak self] new in
            guard let self else { return }
            guard let new else { self.toast.show("\(sim.name) could not be relaunched with \(flag)", problem: true); return }
            if new.displayLabel == nil { new.labelled(as: label) }
            self.refreshCaptions()
            self.toast.show("\(sim.name) has a 4 KB-aligned native library: relaunched with \(flag) (kept in \(whose))")
        }
    }

    /// The app has restarted its own process and runs again: what was set since the launch went with the old one, and
    /// the person is told when something they can see was.
    private func appRestarted(_ sim: Simulator) {
        let key = ObjectIdentifier(sim)
        let recorded = recording.remove(key) != nil
        recordingStarted[key] = nil
        let set = !(devicePaneIfBuilt?.activeOverrides(for: sim) ?? []).isEmpty
        updateRecordTimer()
        devicePaneIfBuilt?.forget(sim)
        let network = networkPaneIfBuilt?.appRestarted(sim) ?? []
        refreshOverrides()
        updateChrome()
        let gone = network + [set ? "device settings" : nil, recorded ? "flight recorder" : nil].compactMap { $0 }
        if !gone.isEmpty { toast.show("\(sim.name) restarted its own process, without its \(gone.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))") }
    }

    private static func ended(_ sim: Simulator, _ code: Int32) -> String {
        if let why = sim.endReason { return "\(sim.name) ended: \(why)" }
        return code == 0 ? "\(sim.name) has quit" : "\(sim.name) ended (exit \(code)). Help > Show Simulator Logs has the details."
    }

    /// Readable label for a stored build APK (`builds/<key>/app.apk`), so loose simulators and recents never just say "app".
    private func storedBuildLabel(for apk: URL) -> (label: String?, commit: String?)? {
        let buildsDir = sessions.store.builds.standardizedFileURL.path + "/"
        let path = apk.standardizedFileURL.path
        guard path.hasPrefix(buildsDir) else { return nil }
        guard let key = path.dropFirst(buildsDir.count).split(separator: "/").first.map(String.init), !key.isEmpty else { return nil }
        if let b = sessions.store.build(key) {
            // A build of a branch is that branch's; one with no branch to its name has only its commit, or its key.
            let commit = b.sha.flatMap { $0.isEmpty ? nil : String($0.prefix(7)) }
            if let ref = b.ref, !ref.isEmpty { return (ref, commit) }
            return ("build \(commit ?? String(b.key.prefix(8)))", commit)
        }
        return ("build \(String(key.prefix(8)))", nil)
    }

    /// The device's menu, Rename…: a name for this simulator, shown first in its caption, the sidebar and the top
    /// bar. An empty one gives it back the name of what it runs.
    func rename(_ sim: Simulator) {
        let alert = NSAlert()
        alert.messageText = "Rename this simulator"
        alert.informativeText = "The name is shown before \(sim.displayLabel ?? sim.name). Leave it empty to show only that."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = sim.givenName ?? ""
        field.placeholderString = sim.displayLabel ?? sim.name
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self, weak sim] answer in
            guard answer == .alertFirstButtonReturn, let sim else { return }
            sim.givenName = Simulator.cleanLabel(field.stringValue, limit: Simulator.nameLimit)
            self?.refreshCaptions()
        }
    }

    /// Redraws every simulator's caption, top bar chip, and sidebar after a displayLabel, a name or a status changes.
    func refreshCaptions() {
        for v in grid.views { v.updateCaption() }
        if let sim = selected { window.subtitle = sim.effectiveLabel }
        updateChrome()
        setNeedsSidebar()
    }

    func select(_ sim: Simulator?) {
        // An app of a device several share that is behind another is brought to the device's front, which is what is
        // selected: selected as it was, it showed as a device of its own, where Back did nothing.
        var sim = sim
        if let s = sim, let device = SharedDevice.of(s), device.shown !== s, let app = device.app(of: s), s.isAlive {
            // One with no launcher activity comes to the front only showing an activity another app gave it: else the
            // device stays as it is, and the person is told why (issue 219).
            device.openIfShown(app) { [weak self] in
                self?.say("\(app.label) has no screen: it runs in the background, for the other apps on its device")
            }
            sim = device.shown
        }
        selected = sim
        window.subtitle = sim?.effectiveLabel ?? ""
        sessions.selected(sim)
        noteLastOpened(sim)
        reload()
        if let sim, let v = grid.view(for: sim) { window.makeFirstResponder(v) }
    }

    // MARK: Several apps on one device

    /// Makes `first`, which is open, a device it shares with the apps of `others` (SharedDevice): they start when they
    /// are first opened, from its home screen or by an intent of another app's, each as the same device as `first`.
    @discardableResult
    func share(_ first: Simulator, with others: [URL], alone: Bool = false) -> SharedDevice {
        SharedDevice.make(first: first, others: others, alone: alone) { [weak self] apk, options in
            self?.open(apk, remember: false, options: options, behind: true)
        }
    }

    /// Opens several APKs as the apps of one device, on its home screen (File > Run Apps Together…). The first runs
    /// under it, so the device has its size and shape at once; the others start when their icons are clicked. The
    /// first must have a launcher activity: `SharedDevice.screenFirst` puts one first.
    @discardableResult
    func openTogether(_ apks: [URL], options: [String] = []) -> SharedDevice? {
        let others = Array(apks.dropFirst())
        guard let first = apks.first, let sim = open(first, remember: true, options: options + SharedDevice.peerOptions(others)) else { return nil }
        let device = share(sim, with: others)
        device.home()
        return device
    }

    /// A device's app in front changed, or one of its apps started, ended, or drew its icon: the choice follows the
    /// app in front (the log, the network pane and the inspector are that app's), and the stage shows it.
    private func deviceChanged(_ device: SharedDevice) {
        if let s = selected, s !== device.shown, device.app(of: s) != nil, Engine.shared.simulators.contains(where: { $0 === device.shown }) {
            selected = device.shown
            window.subtitle = device.shown.effectiveLabel
            sessions.selected(device.shown)
        }
        reload()
    }

    /// File > Run Apps Together…: the APKs chosen in a panel, as the apps of one device.
    @objc func runAppsTogether(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "apk") ?? .data]
        panel.message = "Choose the apps of one device: each runs in a process of its own, and one can start another's screens"
        panel.prompt = "Run Together"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, !panel.urls.isEmpty else { return }
            let chosen = panel.urls
            // In the panel's order, an app of services alone could come first, which has no screen to start on: an
            // app that has one goes first. Their manifests are read here, off the main thread (issue 219).
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let apks = SharedDevice.screenFirst(chosen)
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard let apks else {
                        self.say("None of these apps has a launcher activity, so none has a screen to open: choose them with the app that uses them", problem: true)
                        return
                    }
                    self.openTogether(apks)
                }
            }
        }
    }

    /// Remembers what was chosen, for "Reopen what was open last" (LastOpened.swift): its session, else its APK.
    private func noteLastOpened(_ sim: Simulator?) {
        guard let sim else { return }
        sessions.reopenWhenListed = nil   // something else was chosen first: it is not to be replaced
        if let s = sessions.session(forSimulator: sim) { LastOpened.note(.session(worktree: s.worktree.path)) }
        else { LastOpened.note(.apk(path: sim.apk.path)) }
    }

    /// At launch, with "Reopen what was open last" on: opens the APK again, or the session once Sessions lists it.
    func reopenLast() {
        switch LastOpened.stored {
        case .apk(let path)?:
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path) { open(url) }
        case .session(let worktree)?:
            sessions.reopenWhenListed = worktree
        case nil: break
        }
    }

    /// The simulators on screen: all of them side by side, or the chosen one.
    private func refreshGrid() {
        let sims = Engine.shared.simulators
        // A device several apps share is one tile: the app in front, or under its home screen the one that was. Its
        // tile is handed from one app's simulator to the next, so it stays where it stands.
        for device in SharedDevice.all {
            for sim in device.simulators where sim !== device.shown { grid.hand(sim, to: device.shown) }
        }
        let onStage = sims.filter { sim in SharedDevice.of(sim).map { $0.shown === sim } ?? true }
        let shown = sideBySide ? onStage.filter { $0.isAlive || $0 === selected } : (selected.map { [$0] } ?? [])
        defer { for v in grid.views { v.showHome(v.simulator.flatMap(SharedDevice.of)) } }
        grid.show(shown, chosen: selected, sideBySide: sideBySide, hint: Self.hint) { [weak self] view in
            view.onSelect = { [weak self] v in
                guard let self, let sim = v.simulator, sim !== self.selected else { return }
                self.selected = sim
                self.window.subtitle = sim.name
                self.sessions.selected(sim)
                self.noteLastOpened(sim)
                self.reload()
            }
            view.onHover = { [weak self] v, inside in
                if let sim = v.simulator { self?.matrixHover(sim, inside: inside) }
            }
            view.describe = { [weak self] sim in
                guard let s = self?.sessions.session(forSimulator: sim) else { return nil }
                return "Session \(s.title) · \((s.worktree.path as NSString).abbreviatingWithTildeInPath)"
            }
            // The three-button bar's Home is the window's Home for this simulator (the click chose it first).
            view.onHome = { [weak self] in self?.home(nil) }
            view.onRename = { [weak self] v in
                if let sim = v.simulator { self?.rename(sim) }
            }
            view.onStatusCleared = { [weak self] in self?.refreshCaptions() }
            view.route = { [weak self] input, v in
                guard let self else { return }
                if self.mirror { Engine.shared.simulators.filter { $0.state == .running && Self.isInFront($0) }.forEach { $0.perform(input) } }
                else { v.simulator?.perform(input) }
                self.scheduleCompare()
            }
        }
        for v in grid.views {
            guard let sim = v.simulator else { continue }
            if case .ended(let code) = sim.state { v.setMessage(Self.ended(sim, code)) } else if sim.state == .restarting { v.setMessage(SimulatorView.comingMessage(sim)) }
        }
        for v in grid.views {
            // Pinning a comment picks a node too, on the session's own device, with the Inspector closed.
            let pinning = review.isPinning(v.simulator)
            v.inspecting = (inspecting && v.simulator === selected) || pinning
            // While inspecting, the pointer over the picture outlines what it is on, and a click picks it.
            v.onPoint = { [weak self, weak v] x, y in
                guard let self else { return }
                if let sim = v?.simulator, self.review.isPinning(sim) { self.review.point(sim, x: x, y: y) } else { self.inspector.hover(atDeviceX: x, y: y) }
            }
            v.onPointLeft = { [weak self] in self?.inspector.endHover() }
            v.onPick = { [weak self, weak v] x, y in
                guard let self, let sim = v?.simulator else { return }
                if self.review.isPinning(sim) { self.review.pick(sim, x: x, y: y) } else { self.inspector.pick(atDeviceX: x, y: y) }
            }
            v.onToggleMute = { [weak self, weak v] in
                guard let self, let sim = v?.simulator else { return }
                self.toggleAudioMute(for: sim)
            }
            v.onToggleTakeOver = { [weak self, weak v] in
                guard let self, let sim = v?.simulator, let s = self.sessions.session(forSimulator: sim) else { return }
                self.review.toggleTakeOver(for: s)
            }
            v.onSwapSkin = { [weak self, weak v] skin in
                guard let self, let sim = v?.simulator else { return }
                self.applySkin(skin, to: [sim])
            }
            v.onAddSkin = { [weak self, weak v] in
                guard let self, let sim = v?.simulator else { return }
                LaunchSettings.chooseAndAddSkin(for: self.window) { [weak self] name in
                    guard let self, let name else { return }
                    self.applySkin(name, to: [sim])
                }
            }
        }
        if inspecting { inspector.follow(selected) }
        refreshTileBadges()
    }

    /// Mutes or unmutes one simulator's audio output and surfaces a toast on error or change.
    func toggleAudioMute(for sim: Simulator) {
        if sim.audio == .off {
            toast.show("Audio was disabled when \(sim.effectiveLabel) launched (--audio off)", problem: true)
            return
        }
        let targetMuted = sim.audio != .mute
        sim.send(targetMuted ? "audio mute" : "audio on") { [weak self] reply in
            guard let self else { return }
            if reply.hasPrefix("error") {
                self.toast.show(reply, problem: true)
            } else {
                self.toast.show("\(targetMuted ? "Muted" : "Unmuted") \(sim.effectiveLabel)")
            }
            self.refreshTileBadges()
            self.reloadSidebar()
        }
    }

    /// Computes ownership, live agent activity, takeover and mute badges for one simulator tile.
    private func tileBadge(for sim: Simulator) -> SimulatorView.TileBadge {
        var b = SimulatorView.TileBadge()
        b.isAudioMuted = sim.audio == .mute || sim.audio == .off
        b.isAudioOff = sim.audio == .off
        b.isGloballyPaused = agentTools?.paused ?? false
        guard let s = sessions.session(forSimulator: sim) else { return b }
        if let mark = SessionsController.mark(for: s.displayAgent) {
            b.harnessMark = mark.letters
            b.harnessName = mark.name
        }
        b.sessionTitle = s.title
        b.shortcut = sessions.shortcutIndex(for: s)
        let taken = review.isTaken(s)
        let facts = sessions.facts(for: s)
        b.isTakenOver = taken
        b.isDriving = facts.calls && !taken && !b.isGloballyPaused
        b.canTakeOver = taken || facts.calls || facts.working != nil || s.displayAgent != nil
        if let latest = agentActivity.entries(session: s.worktree.path, all: false).last,
           Date().timeIntervalSince(latest.time) < 90 {
            let summary = latest.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if summary.isEmpty {
                b.agentActivity = latest.tool
            } else if summary.lowercased() == latest.tool.lowercased()
                        || summary.lowercased().hasPrefix(latest.tool.lowercased() + " ") {
                b.agentActivity = summary
            } else {
                b.agentActivity = "\(latest.tool) \(summary)"
            }
        }
        return b
    }

    func refreshTileBadges() {
        for v in grid.views {
            guard let sim = v.simulator else { continue }
            v.tileBadge = tileBadge(for: sim)
        }
    }

    func reload() {
        let sims = Engine.shared.simulators
        if let s = selected, !sims.contains(where: { $0 === s }) {
            // The next one is a device that runs and shows itself: not one that ended while another runs, nor an app
            // behind another on a device they share.
            func ownTile(_ x: Simulator) -> Bool { SharedDevice.of(x).map { $0.shown === x } ?? true }
            selected = sims.last { $0.isAlive && ownTile($0) } ?? sims.last(where: ownTile) ?? sims.last
            window.subtitle = selected?.name ?? ""
        }
        refreshGrid()
        memoryMeter.watch(sims)
        // An app that opens takes the stage back from the APK screen. With nothing running the stage waits for an agent.
        if sims.count > simulatorsSeen {
            showingAPK = false
            if showingConnect {   // the agent's app is here: the screens have done their work
                showingConnect = false
                ConnectModel.firstRunDone = true
                // First run's last step, in a line: the device is the thing to look at now.
                if Notifier.asked {
                    toast.show("You are set: sessions show in the sidebar by what they need, and ⌘' goes to the next that needs you")
                } else {
                    toast.show("You are set: sessions show in the sidebar by what they need, and ⌘' goes to the next that needs you", action: "Notify Me") { [weak self] in
                        Notifier.set(true) { granted in
                            if !granted { Notifier.set(false) }
                            self?.toast.show(granted ? "You are told when a session is ready or needs you. Settings > Agents changes it."
                                                     : "macOS did not allow notifications. System Settings > Notifications turns them on.", problem: !granted)
                        }
                    }
                }
            }
        }
        simulatorsSeen = sims.count
        setStage(emptyStage, shown: showingAPK) { self.emptyStage.reload() }
        setStage(connectStage, shown: showingConnect && !showingAPK) { self.reloadConnectStage() }
        setStage(waitingStage, shown: sims.isEmpty && !showingAPK && !showingConnect) { self.reloadWaitingStage() }
        let staged = sessions.stagedSession
        reloadSessionStage()
        setStage(sessionStage, shown: staged != nil && !showingAPK && !showingConnect) {}
        if showingLog { logPanel.follow(selected) }
        if showingNetwork { networkPane.follow(selected) }
        if showingDevice { devicePane.follow(selected) }
        testsPaneIfBuilt?.follow(selected)   // built, it starts from the chosen simulator
        if showingDiagnostics { diagnosticsPane.follow(selected) }
        if showingTimeline { timeline.follow(selected) }
        reloadSidebar()
        window.toolbar?.validateVisibleItems()
        updateChrome()
    }

    /// Asks for the rows to be worked out again, once, at the end of this turn of the run loop: a build line, a
    /// walk's progress and an agent session's write arriving together make one redraw, not three.
    private func setNeedsSidebar() {
        guard !sidebarPending else { return }
        sidebarPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sidebarPending else { return }
            self.reloadSidebar()
        }
    }

    private static let recentLimit = 3
    /// What each Recent row says (RecentLabels.swift), by its APK's path: worked out with the rows, as a pull
    /// request's title or a session's branch can arrive after the row did.
    private let recentLabeler = RecentLabeler()
    private var recentLabels: [String: RecentLabel] = [:]
    private func recentLabel(for apk: URL) -> RecentLabel {
        recentLabels[apk.path] ?? RecentLabel(title: apk.lastPathComponent, detail: "", symbol: "shippingbox")
    }
    private func labels(of apks: [URL], by labeler: RecentLabeler) -> [String: RecentLabel] {
        labeler.labels(for: apks, sessions: sessions.sessions, builds: sessions.builds, pulls: { [sessions] in sessions.pulls.all }, store: sessions.store)
    }
    /// The Recent rows in a few words each (for a check): "title | detail".
    var recentOutline: [String] {
        rows.compactMap { row in
            guard case .recent(let url) = row else { return nil }
            let label = recentLabel(for: url)
            return label.title + " | " + label.detail
        }
    }

    /// The sidebar's rows: each repository's sessions (the ones the person added, and any in use), what is worth
    /// adding, pull requests to review, simulators of no session, and recent APKs. Only rows whose key changed are
    /// redrawn.
    private func reloadSidebar() {
        sidebarPending = false
        if sidebarMoving != 0 { sidebarWaiting = true; return }
        sessions.forgetShortcuts()
        let sims = Engine.shared.simulators
        // Built aside and swapped in at once: groups() can run the run loop (Git.available waits for xcode-select), and
        // the table laying out there would read rows it was never told about.
        var rows: [Row] = []
        let groups = sessions.groups()
        if !groups.isEmpty && ClaudeUI.offersTitles { rows.append(.claudeTitles) }   // rows read as branches, and nothing is suggested, until it is on
        sessions.noteAttention()   // which group each session is in, since when, and the news of it
        attentionChip.show(sessions.lastCounts)
        reloadReview()
        // The stage of a session with no simulator says where its commit's build stands, which changes with the rows
        // (a job ends, CI answers) and not with the stage: it follows them, or it would say Building beside a panel
        // that says Build failed.
        reloadSessionStage()
        // The sessions whose pull request merged: one section at the very bottom, however the rest is grouped.
        var completed: [Session] = []
        if sessions.groupByRepository {
            for group in groups {
                guard let ws = group.workspace else { rows.append(.header(group.header)); continue }
                rows.append(.sessionsHeader(group.header, ws, hidden: group.hidden))
                let main = sessions.mainRow(for: ws)
                if let main { rows.append(.main(main)) }
                if group.sessions.isEmpty && main == nil { rows.append(.addSession(ws, hidden: group.hidden)) }
                for s in group.sessions {
                    if sessions.attention(of: s).group == .completed { completed.append(s) } else { rows.append(.session(s)) }
                }
            }
        } else {
            // By what they need (Attention.swift): the groups, then the repositories, each with its + menu.
            let sections = sessions.attentionGroups()
            // Keep review and permission shortcuts in their old order under one heading.
            let yourTurn = sections.filter { $0.group == .ready || $0.group == .needs }.flatMap(\.rows)
            for (group, list) in sections {
                if group == .needs && sections.contains(where: { $0.group == .ready }) { continue }
                let list = group == .ready ? yourTurn : list
                if group == .completed {
                    completed = list.compactMap { row -> Session? in if case .session(let s, _) = row { return s }; return nil }
                    continue
                }
                rows.append(.attentionHeader(group, list.count))
                for row in list {
                    switch row {
                    case .session(let s, _): rows.append(.session(s))
                    case .main(let m, _): rows.append(.main(m))
                    }
                }
            }
            if !groups.isEmpty {
                if groups.contains(where: { $0.workspace != nil }) { rows.append(.header("Repositories")) }
                for group in groups {
                    if let ws = group.workspace { rows.append(.repository(group.header, ws, hidden: group.hidden)) } else { rows.append(.header(group.header)) }
                }
            }
        }
        let suggested = sessions.suggestions()
        let offers = ClaudeSessions.shared.offers
        if !suggested.isEmpty || !offers.isEmpty {
            rows.append(.header("Suggested"))
            rows += suggested.prefix(4).map { .suggestion($0) }   // the rest are in the + menu
            rows += offers.prefix(2).map { .claudeOffer($0) }   // W1
        }
        let pullRows = sessions.pullRows()
        if !pullRows.isEmpty {
            rows.append(.header("Review"))
            rows += pullRows.map { .pull($0) }
        }
        let loose = sims.filter { sessions.session(forSimulator: $0) == nil && !sessions.pulls.owns($0) && !sessions.mainBuilds.owns($0) }   // a session's, main's or pull request's own is on its row
        if !loose.isEmpty {
            rows.append(.header("Running"))
            rows += loose.map { .simulator($0) }
        }
        // With sessions in the sidebar, the recent APKs are a short list (all of them are in File > Open Recent).
        let recents = groups.isEmpty ? Recents.all : Array(Recents.all.prefix(Self.recentLimit))
        recentLabels = labels(of: recents, by: recentLabeler)
        if !recents.isEmpty {
            rows.append(.header("Recent"))
            rows += recents.map { .recent($0) }
        }
        if !completed.isEmpty {
            rows.append(.attentionHeader(.completed, completed.count))
            if !sessions.completedCollapsed { rows += completed.map { .session($0) } }
        }
        var keys = rows.map(key(of:))
        let sameShape = keys.count == rowKeys.count && zip(rows, self.rows).allSatisfy { Self.identity($0) == Self.identity($1) }
        let changed = IndexSet(keys.indices.filter { !sameShape || keys[$0] != rowKeys[$0] })
        let old = self.rows.map(Self.identity)
        let oldKeys = Dictionary(zip(old, rowKeys), uniquingKeysWith: { a, _ in a })
        self.rows = rows
        if !sameShape, moveRows(from: old, to: rows.map(Self.identity)) {
            // A row that stayed or moved still shows what it did: it is drawn again when it has arrived.
            for (i, row) in rows.enumerated() { if let was = oldKeys[Self.identity(row)] { keys[i] = was } }
            self.rowKeys = keys
        } else if !sameShape {
            self.rowKeys = keys
            table.reloadData()
        }
        else if !changed.isEmpty {
            self.rowKeys = keys
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                // New cells first, then their heights: inside one update block the fresh cell was framed at the
                // row's old height and kept it, so a card switched to or from selected drew at the wrong size.
                table.reloadData(forRowIndexes: changed, columnIndexes: [0])
                table.noteHeightOfRows(withIndexesChanged: changed)
            }
        }
        let selected = self.selected
        let stagedPath = sessions.stagedSession?.worktree.path
        let want = stagedPath.flatMap { p in rows.firstIndex(where: { if case .session(let x) = $0 { return x.worktree.path == p }; return false }) }
            ?? selected.flatMap { s in rows.firstIndex(where: {
            if case .session(let x) = $0 { return x.simulator === s }
            if case .main(let x) = $0 { return x.simulator === s }
            if case .pull(let x) = $0 { return x.simulator === s }
            return false
        }) ?? rows.firstIndex(where: { if case .simulator(let x) = $0 { return x === s }; return false }) }
        if let want, table.selectedRow != want { table.selectRowIndexes([want], byExtendingSelection: false) }
        let alive = sims.filter(\.isAlive).count
        let notes = [ClaudeSessions.shared.note, groups.isEmpty ? nil : T3Sessions.shared.note].compactMap { $0 }
        status.stringValue = "\(alive == 0 ? "No simulators" : alive == 1 ? "1 simulator" : "\(alive) simulators") · engine \(Engine.shared.version)\nYour APKs stay on this Mac" + notes.map { "\n" + $0 }.joined()
    }

    /// Takes the table from the rows `old` to the rows `new` (their identities) with each row travelling to its
    /// place: a session that completed slides down to Completed, the ones under it close the gap, a section that
    /// appears fades in. `self.rows` is already the new rows. Answers false, having done nothing, when the change
    /// is not one to animate (the first rows, reduced motion, a check, which reads the rows at once, unless it was
    /// asked to run in slow motion so that this can be looked at).
    private func moveRows(from old: [String], to new: [String]) -> Bool {
        guard !old.isEmpty, !new.isEmpty, !Design.reduceMotion, !CheckedDefault.inCheck || Design.slow != 1, table.window != nil,
              table.numberOfRows == old.count, Set(old).count == old.count, Set(new).count == new.count else { return false }
        let before = Set(old), after = Set(new)
        // The rows that keep their order among themselves stay put; the others are the ones that travel.
        let kept = new.filter(before.contains)
        var out = Set<String>()
        for change in kept.difference(from: old.filter(after.contains)) { if case .insert(_, let id, _) = change { out.insert(id) } }
        let travelling = kept.filter(out.contains)
        sidebarMoving += 1
        let move = sidebarMoving
        let arrived: () -> Void = { [weak self] in
            guard let self, self.sidebarMoving == move else { return }
            self.sidebarMoving = 0
            self.sidebarWaiting = false
            self.reloadSidebar()   // the rows that moved are drawn as what they now are, and whatever waited is shown
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Design.move
            ctx.timingFunction = Design.moveTiming()
            table.beginUpdates()
            var now = old
            for i in now.indices.reversed() where !after.contains(now[i]) {
                table.removeRows(at: [i], withAnimation: .effectFade)
                now.remove(at: i)
            }
            // Each traveller goes to just under the row it follows in the new order (already in place: the ones
            // before it were moved first).
            for id in travelling {
                guard let from = now.firstIndex(of: id), let at = kept.firstIndex(of: id) else { continue }
                now.remove(at: from)
                let to = at == 0 ? 0 : (now.firstIndex(of: kept[at - 1]) ?? -1) + 1
                now.insert(id, at: to)
                if from != to { table.moveRow(at: from, to: to) }
            }
            for (i, id) in new.enumerated() where !before.contains(id) {
                table.insertRows(at: [i], withAnimation: .effectFade)
                now.insert(id, at: i)
            }
            table.endUpdates()
        }, completionHandler: arrived)
        // Should the table never say it finished (its window closed meanwhile), the sidebar is not left waiting.
        DispatchQueue.main.asyncAfter(deadline: .now() + Design.move + 0.4, execute: arrived)
        return true
    }

    /// Which thing a row stands for (not how it looks): rows that keep their identities in place are redrawn one by one.
    private static func identity(_ row: Row) -> String {
        switch row {
        case .header(let t): return "h:" + t
        case .attentionHeader(let g, _): return "ah:\(g.rawValue)"
        case .repository(let t, let ws, _): return "repo:" + t + ws.path
        case .sessionsHeader(let t, let ws, _): return "sh:" + t + ws.path
        case .addSession(let ws, _): return "add:" + ws.path
        case .suggestion(let s): return "sg:" + s.worktree.path
        case .main(let m): return "m:" + m.workspace.path
        case .session(let s): return "s:" + s.worktree.path
        case .pull(let p): return "p:" + p.pull.id
        case .simulator(let sim): return "sim:" + String(UInt(bitPattern: ObjectIdentifier(sim).hashValue))
        case .recent(let u): return "r:" + u.path
        case .claudeOffer(let o): return "o:" + o.repository.path
        case .claudeTitles: return "titles"
        }
    }

    /// Everything a row shows.
    private func key(of row: Row) -> String {
        switch row {
        case .sessionsHeader(_, let ws, let hidden), .repository(_, let ws, let hidden):
            let appTag = sessions.apps(for: ws).count > 1 ? (sessions.selectedApp(for: ws)?.id ?? "") : ""
            let scanning = sessions.scanningWorkspaces.contains(ws.path) ? "1" : "0"
            return Self.identity(row) + "|\(hidden)|\(sessions.apps(for: ws).count)|\(appTag)|\(scanning)"
        case .attentionHeader(let g, let count): return Self.identity(row) + "|\(count)" + (g == .completed ? "|\(sessions.completedCollapsed)" : "")
        case .addSession(_, let hidden): return Self.identity(row) + "|\(hidden)"
        case .session(let s):
            if sessions.groupByRepository { return Self.identity(row) + "|R|" + sessions.rowKey(for: s) }
            return Self.identity(row) + "|A|" + sessions.attentionKey(for: s, sessions.attention(of: s))
        case .suggestion(let s): return Self.identity(row) + "|" + sessions.suggestionKey(for: s)
        case .main(let m): return Self.identity(row) + "|" + sessions.mainRowKey(m)
        case .pull(let p): return Self.identity(row) + "|\(p.state)|\(p.build?.key ?? "")|\(p.simulator?.state == .running)|\(p.simulator != nil)|\(p.pull.title)|\(p.repo)"
        case .simulator(let sim): return Self.identity(row) + "|\(sim.state)|\(sim.status ?? "")|\(sim.effectiveLabel)|\(sim.audio?.rawValue ?? "")"
        case .claudeOffer(let o): return Self.identity(row) + "|\(o.count)"
        case .recent(let url):
            let label = recentLabel(for: url)
            return Self.identity(row) + "|" + label.title + "|" + label.detail + "|" + label.symbol
        default: return Self.identity(row)
        }
    }

    // MARK: Floating chrome

    private func buildAgentHud() {
        agentHud.isHidden = true
        agentHudDot.wantsLayer = true
        agentHudDot.layer?.cornerRadius = 4
        agentHudDot.layer?.backgroundColor = Design.agent.cgColor
        agentHudDot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        agentHudDot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        agentHudLabel.font = .systemFont(ofSize: 12, weight: .medium)
        agentHudLabel.textColor = Design.ink
        agentHudLabel.maximumNumberOfLines = 1
        agentHudLabel.lineBreakMode = .byTruncatingTail
        agentHudLabel.cell?.usesSingleLineMode = true
        agentHudLabel.cell?.truncatesLastVisibleLine = true
        agentHudLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        agentHudLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 320).isActive = true
        agentHudPause = GlassButton(symbol: nil, title: "Pause", label: "Pause or resume the agent", style: .well, target: self, action: #selector(toggleAgentPause(_:)))
        agentHudPause.font = .systemFont(ofSize: 11, weight: .semibold)
        agentHudPause.layer?.cornerRadius = 12
        agentHudPause.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let row = NSStackView(views: [agentHudDot, agentHudLabel, agentHudPause])
        row.spacing = 10
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 6)
        row.translatesAutoresizingMaskIntoConstraints = false
        agentHud.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: agentHud.topAnchor), row.bottomAnchor.constraint(equalTo: agentHud.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: agentHud.leadingAnchor), row.trailingAnchor.constraint(equalTo: agentHud.trailingAnchor),
        ])
    }

    @objc private func toggleAgentPause(_ sender: Any?) {
        guard let tools = agentTools else { return }
        tools.paused.toggle()
        agentPanel?.refresh()
        updateAgentHud()
        refreshTileBadges()
    }

    private func updateAgentHud() {
        guard let client = agentActivity.client else { agentHud.isHidden = true; return }
        agentHud.isHidden = false
        let paused = agentTools?.paused ?? false
        agentHudDot.layer?.backgroundColor = (paused ? Design.warning : Design.agent).cgColor
        let latest = agentActivity.entries(session: nil, all: true).last
        let action: String
        if paused {
            action = "Paused"
        } else if let latest {
            let summary = latest.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if summary.isEmpty {
                action = latest.tool
            } else if summary.lowercased() == latest.tool.lowercased()
                        || summary.lowercased().hasPrefix(latest.tool.lowercased() + " ") {
                action = summary
            } else {
                action = "\(latest.tool) \(summary)"
            }
        } else {
            action = "Connected"
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(
            string: client + "  ",
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Design.ink, .paragraphStyle: paragraph]
        )
        text.append(NSAttributedString(
            string: action,
            attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: Design.mute, .paragraphStyle: paragraph]
        ))
        agentHudLabel.attributedStringValue = text
        agentHud.toolTip = "\(client) — \(action)"
        agentHudPause.title = paused ? "Resume" : "Pause"
        agentHudPause.isOn = paused
    }

    private func mountAgentPanel() {
        agentHost.subviews.forEach { $0.removeFromSuperview() }
        review.model.onClose = { [weak self] in self?.show(nil, closing: .agent) }
        review.model.onAllAgents = { [weak self] in self?.setAgentPaneAll(true) }
        agentPanel?.onSession = { [weak self] in self?.setAgentPaneAll(false) }
        for v in [agentPanel?.view, review.panelView].compactMap({ $0 }) {
            v.translatesAutoresizingMaskIntoConstraints = false
            agentHost.addSubview(v)
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: agentHost.topAnchor), v.bottomAnchor.constraint(equalTo: agentHost.bottomAnchor),
                v.leadingAnchor.constraint(equalTo: agentHost.leadingAnchor), v.trailingAnchor.constraint(equalTo: agentHost.trailingAnchor),
            ])
        }
        layoutAgentPane()
    }

    /// Which of the pane's two panels shows: the chosen session's, or every agent's calls when there is no session
    /// chosen or the person asked for them. With no session, a walkthrough on the chosen simulator is the panel's
    /// while it goes on: its steps' bodies are read there (#238).
    private func layoutAgentPane() {
        let all = agentPaneAll || (review.session == nil && review.model.loose == nil)
        agentPanel?.view.isHidden = !all
        review.panelView.isHidden = all
    }

    func setAgentPaneAll(_ all: Bool) {
        agentPaneAll = all
        layoutAgentPane()
        if all { agentPanel?.refresh() } else { review.reload() }
    }

    /// The session panel, on the session the person chose.
    @objc func showSession(_ sender: Any? = nil) {
        guard agentPanel != nil else { return }
        review.model.show(.review)
        agentPaneAll = false
        review.reload()
        layoutAgentPane()
        if !showingAgent { show(.agent) }
    }

    /// Take Over, or Hand Back: the chosen session's device, from its agent to the person and back.
    @objc func toggleTakeOver(_ sender: Any? = nil) { review.toggleTakeOver() }

    /// Whether the session panel is what the agent pane shows (for a check).
    var sessionPanelShown: Bool { showingAgent && !review.panelView.isHidden }

    /// A comment began or stopped being pinned: the device's clicks pick a node meanwhile.
    func pinChanged() { refreshGrid() }

    /// What the stage says of the chosen session with no simulator. Sets only what changed.
    private func reloadSessionStage() {
        if let staged = sessions.stagedSession { sessionStage.show(sessions.stageWords(for: staged)) }
    }

    /// The review side follows the session the person chose.
    func reloadReview() {
        review.reload()
        layoutAgentPane()
    }

    /// An edge of a full-stage sheet that gives way to the window: a sheet that needs more room than a narrow window
    /// has is clipped, and never holds the window wider than a person drags it (hidden ones included).
    private static func giving(_ c: NSLayoutConstraint) -> NSLayoutConstraint {
        c.priority = .dragThatCannotResizeWindow
        return c
    }

    private func buildChrome(in host: NSView) {
        appChip = GlassButton(symbol: nil, title: "Open an APK", label: "Running apps", style: .well, target: self, action: #selector(showAppMenu(_:)))
        deviceButton = GlassButton(symbol: "iphone", title: "Phone", label: "Switch the device while the app runs", style: .plain, target: self, action: #selector(showDeviceMenu(_:)))
        deviceButtons = [
            GlassButton(symbol: "chevron.backward", label: "Back (⌘[)", target: self, action: #selector(back(_:))),
            GlassButton(symbol: "rotate.right", label: "Rotate (⌘R)", target: self, action: #selector(rotate(_:))),
            GlassButton(symbol: "circle.lefthalf.filled", label: "Light or dark (⇧⌘A)", target: self, action: #selector(appearance(_:))),
        ]
        muteButton = GlassButton(symbol: Self.soundSymbol(nil), label: Self.soundHint(nil), target: self, action: #selector(toggleMute(_:)))
        exitMatrixButton = GlassButton(symbol: "xmark.square", title: "Exit Matrix", label: "Close the matrix wall", style: .well, target: self, action: #selector(closeMatrix(_:)))
        exitMatrixButton.isHidden = true
        mirrorButton = GlassButton(symbol: "dot.radiowaves.left.and.right", title: "Mirror", label: "Send touches and keys to every device (⇧⌘M)", style: .well, target: self, action: #selector(toggleMirror(_:)))
        layoutButtons = [
            GlassButton(symbol: "iphone", label: "One device", target: self, action: #selector(showOne(_:))),
            GlassButton(symbol: "rectangle.split.2x1", label: "Every device, side by side (⌘\\)", target: self, action: #selector(showAll(_:))),
            GlassButton(symbol: "square.on.square.dashed", label: "Compare: mark what differs (⇧⌘D)", target: self, action: #selector(toggleCompare(_:))),
        ]
        let shot = GlassButton(symbol: "camera", label: "Screenshot (⌘S)", target: self, action: #selector(screenshot(_:)))
        recordButton = GlassButton(symbol: "record.circle", title: "", label: "Record input, log, network and screen (⌥⌘R)", style: .record, target: self, action: #selector(toggleRecording(_:)))
        saveRecordButton = GlassButton(symbol: "square.and.arrow.down", label: "Save recording (⇧⌘S)", style: .well, target: self, action: #selector(saveRecordingAndShow(_:)))
        saveRecordButton.isHidden = true
        let library = GlassButton(symbol: "sidebar.left", label: "Show or hide the library", target: self, action: #selector(toggleLibrary(_:)))
        let commands = GlassButton(symbol: "magnifyingglass", title: "⌘K", label: "Search every command, device, app and recording (⌘K)", style: .well, target: self, action: #selector(showPalette(_:)))

        func divider() -> NSView {
            let d = NSView()
            d.wantsLayer = true
            d.layer?.backgroundColor = Design.stroke.cgColor
            d.widthAnchor.constraint(equalToConstant: 1).isActive = true
            d.heightAnchor.constraint(equalToConstant: 16).isActive = true
            return d
        }

        func group(_ views: [NSView]) -> NSView {
            let well = NSView()
            well.wantsLayer = true
            well.layer?.backgroundColor = Design.well.cgColor
            well.layer?.cornerRadius = Design.controlRadius
            well.layer?.cornerCurve = .continuous
            let row = NSStackView(views: views)
            row.spacing = 2
            row.alignment = .centerY
            row.edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)
            row.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(row)
            NSLayoutConstraint.activate([row.topAnchor.constraint(equalTo: well.topAnchor), row.bottomAnchor.constraint(equalTo: well.bottomAnchor),
                                         row.leadingAnchor.constraint(equalTo: well.leadingAnchor), row.trailingAnchor.constraint(equalTo: well.trailingAnchor)])
            return well
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        walkChip.onOpen = { [weak self] in self?.showMap() }
        jobsChip.workbench = self
        attentionChip.onPress = { [weak self] in
            guard let self else { return }
            self.showLibrary()
            self.sessions.goToNextNeedingAttention()
        }
        let deviceCluster = group([deviceButton, divider()] + deviceButtons + [muteButton])
        let captureCluster = group([shot, divider(), recordButton, saveRecordButton])
        let bar = NSStackView(views: [library, appChip, deviceCluster, spacer, attentionChip, scriptsChip, jobsChip, walkChip, exitMatrixButton, mirrorButton, group(layoutButtons), captureCluster, commands])
        bar.spacing = 8
        bar.setHuggingPriority(.init(1), for: .horizontal)
        bar.setHuggingPriority(.init(1), for: .vertical)
        headerBar = bar
        updateHeaderInset()
        bar.translatesAutoresizingMaskIntoConstraints = false
        // A narrow window drops the buttons it can do without (each is in the menus and ⌘K too), then clips, rather
        // than the bar holding the window wide.
        bar.setClippingResistancePriority(.defaultLow, for: .horizontal)
        for (v, p) in [(commands, 300), (mirrorButton, 310), (captureCluster, 320), (deviceCluster, 340)] as [(NSView, Float)] {
            bar.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: p), for: v)
        }
        header.addSubview(bar)

        // Three labeled micro-clusters: Inspect (right drawers), Verify (Changes/Map/Snapshots/Tests/Recordings), Dock (BottomDock & Agent).
        enum RailEntry {
            case section(String)
            case item(String, String, String, String, Selector)
        }
        let railEntries: [RailEntry] = [
            .section("INSPECT"),
            .item("device", "slider.horizontal.3", "Device", "Device controls", #selector(toggleDevicePane(_:))),
            .item("inspect", "cursorarrow.rays", "Inspector", "Inspector: pick what is on screen (⌥⌘I)", #selector(toggleInspector(_:))),
            .item("network", "arrow.up.arrow.down", "Network", "Network: live requests & mocks", #selector(toggleNetwork(_:))),
            .item("diagnostics", "stethoscope", "Diagnostics", "Diagnostics: performance, accessibility, background work", #selector(toggleDiagnostics(_:))),
            .section("VERIFY"),
            .item("changes", "plusminus", "Changes", "Changes: compare session build against base (⌘D)", #selector(showChanges(_:))),
            .item("map", "point.3.connected.trianglepath.dotted", "Screen Map", "Screen map: walk every screen", #selector(toggleMap(_:))),
            .item("snapshots", "photo.stack", "Snapshots", "Screenshot tests", #selector(toggleSnapshots(_:))),
            .item("tests", "checkmark.circle", "Tests", "Tests: run an androidTest APK", #selector(toggleTests(_:))),
            .item("recordings", "film", "Recordings", "Recordings: replay & bisect", #selector(toggleRecordings(_:))),
            .section("DOCK"),
            .item("dock", "dock.rectangle", "Bottom Dock", "Bottom dock: Log, Timeline & Compare (⇧⌘L)", #selector(toggleBottomDock(_:))),
            .item("agent", "sparkles", "Agent", "Agent activity (⌥⌘A)", #selector(showAgent(_:))),
        ]
        var railViews: [NSView] = []
        func makeRailDivider() -> NSView {
            let line = NSView()
            line.wantsLayer = true
            line.layer?.backgroundColor = Design.stroke.cgColor
            line.heightAnchor.constraint(equalToConstant: 1).isActive = true
            let w = line.widthAnchor.constraint(equalToConstant: 26)
            w.isActive = true
            railDividerWidths.append(w)
            return line
        }
        for (idx, entry) in railEntries.enumerated() {
            switch entry {
            case .section(let title):
                if idx > 0 { railViews.append(makeRailDivider()) }
                let lbl = NSTextField(labelWithString: title)
                lbl.font = .systemFont(ofSize: 8, weight: .bold)
                lbl.textColor = Design.mute.withAlphaComponent(0.75)
                lbl.alignment = .center
                railSectionLabels.append(lbl)
                railViews.append(lbl)
            case .item(let id, let symbol, let shortTitle, let label, let action):
                let b = GlassButton(symbol: symbol, label: label, target: self, action: action)
                b.font = .systemFont(ofSize: 12, weight: .medium)
                railButtons[id] = b
                railLabels[id] = shortTitle
                railOrder.append(id)
                let wrap = NSView()
                wrap.translatesAutoresizingMaskIntoConstraints = false
                wrap.addSubview(b)
                let bw = wrap.widthAnchor.constraint(equalToConstant: 32)
                bw.isActive = true
                railButtonWidths.append(bw)
                NSLayoutConstraint.activate([
                    b.topAnchor.constraint(equalTo: wrap.topAnchor), b.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
                    b.leadingAnchor.constraint(equalTo: wrap.leadingAnchor), b.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
                ])
                // Small status dot (corner in compact mode, trailing-centered in expanded mode)
                let dot = NSView()
                dot.wantsLayer = true
                dot.layer?.cornerRadius = 3.5
                dot.isHidden = true
                dot.translatesAutoresizingMaskIntoConstraints = false
                wrap.addSubview(dot)
                let dotCompact = [
                    dot.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 2),
                    dot.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -2),
                ]
                let dotExpanded = [
                    dot.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
                    dot.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -10),
                ]
                railDotCompactConstraints += dotCompact
                railDotExpandedConstraints += dotExpanded
                NSLayoutConstraint.activate([
                    dot.widthAnchor.constraint(equalToConstant: 7), dot.heightAnchor.constraint(equalToConstant: 7),
                ] + dotCompact)
                railDots[id] = dot
                // Compact count pill (corner in compact mode, trailing-centered in expanded mode)
                let badge = NSTextField(labelWithString: "")
                badge.font = .systemFont(ofSize: 9, weight: .bold)
                badge.alignment = .center
                badge.wantsLayer = true
                badge.layer?.cornerRadius = 7
                badge.layer?.masksToBounds = true
                badge.isHidden = true
                badge.translatesAutoresizingMaskIntoConstraints = false
                wrap.addSubview(badge)
                let badgeCompact = [
                    badge.topAnchor.constraint(equalTo: wrap.topAnchor, constant: -2),
                    badge.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: 3),
                ]
                let badgeExpanded = [
                    badge.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
                    badge.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -8),
                ]
                railBadgeCompactConstraints += badgeCompact
                railBadgeExpandedConstraints += badgeExpanded
                NSLayoutConstraint.activate([
                    badge.heightAnchor.constraint(equalToConstant: 14),
                    badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 14),
                ] + badgeCompact)
                railBadges[id] = badge
                railViews.append(wrap)
            }
        }
        // Subtle expand / collapse toggle at the bottom of the rail (outside `railOrder` so pane checks ignore it).
        railViews.append(makeRailDivider())
        let toggle = GlassButton(symbol: "chevron.left.2", label: "Expand toolbar to show labels", target: self, action: #selector(toggleRailExpanded(_:)))
        toggle.font = .systemFont(ofSize: 11.5, weight: .medium)
        toggle.heightAnchor.constraint(equalToConstant: 26).isActive = true
        let toggleWrap = NSView()
        toggleWrap.translatesAutoresizingMaskIntoConstraints = false
        toggleWrap.addSubview(toggle)
        let tw = toggleWrap.widthAnchor.constraint(equalToConstant: 32)
        tw.isActive = true
        railButtonWidths.append(tw)
        NSLayoutConstraint.activate([
            toggle.topAnchor.constraint(equalTo: toggleWrap.topAnchor), toggle.bottomAnchor.constraint(equalTo: toggleWrap.bottomAnchor),
            toggle.leadingAnchor.constraint(equalTo: toggleWrap.leadingAnchor), toggle.trailingAnchor.constraint(equalTo: toggleWrap.trailingAnchor),
        ])
        railToggleButton = toggle
        railViews.append(toggleWrap)

        let column = NSStackView(views: railViews)
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 4
        column.edgeInsets = NSEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        column.translatesAutoresizingMaskIntoConstraints = false
        railColumn = column
        rail.addSubview(column)

        // The agent pane, then the bar and rail over it, then the palette's veil and the palette on top. The other
        // panes and the sheets take their places among these when they are first shown (`place`).
        paneHost = host
        place(agentHost, at: .agent)
        place(header, at: .header)
        place(rail, at: .rail)
        for v in [scrim, palette] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(v)
        }
        scrim.isHidden = true
        palette.isHidden = true
        scrim.onClick = { [weak self] in self?.hidePalette() }
        palette.onClose = { [weak self] in self?.hidePalette() }
        palette.source = { [weak self] in self?.paletteItems() ?? [] }
        NotificationCenter.default.addObserver(forName: Simulator.permissionChanged, object: nil, queue: .main) { [weak self] note in
            guard let self, (note.object as AnyObject?) === self.selected else { return }
            self.refreshOverrides()
        }
        NotificationCenter.default.addObserver(forName: Simulator.audioChanged, object: nil, queue: .main) { [weak self] note in
            guard let self, let sim = note.object as? Simulator else { return }
            self.devicePaneIfBuilt?.audioChanged(sim)
            if sim === self.selected { self.refreshMute() }
            self.refreshTileBadges()
            self.reloadSidebar()
        }
        NotificationCenter.default.addObserver(forName: Simulator.packageRead, object: nil, queue: .main) { [weak self] note in
            guard let self, (note.object as AnyObject?) === self.selected else { return }
            self.refreshOverrides()
            self.networkPaneIfBuilt?.showExpected()
        }
        // Requests arrive up to five times a second: the bar is rebuilt only when what it would say changes.
        NotificationCenter.default.addObserver(forName: Activity.requestsArrived, object: nil, queue: .main) { [weak self] note in
            guard let self, let sim = self.selected, (note.object as AnyObject?) === sim.activity else { return }
            if self.currentUnreachable(for: sim) != self.unreachable { self.refreshOverrides() }
        }
        host.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: host, queue: .main) { [weak self] _ in
            self?.updateRailExpansion(animated: false)
            self?.fitRightSlot()
        }
        mount(agentHost, as: .agent, width: Self.agentWidth)
        // The grid may run under the inspector on a narrow window. The empty phone and its button must stay clear.
        let visibleStage = sessionStage.visibleStage.trailingAnchor.constraint(lessThanOrEqualTo: agentHost.leadingAnchor, constant: -Design.margin)
        visibleStage.priority = .init(950)
        visibleStage.isActive = true
        NSLayoutConstraint.activate([
            host.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.paneFloor),
            header.topAnchor.constraint(equalTo: host.topAnchor, constant: 4),
            header.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 6),
            header.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -Design.margin),
            header.heightAnchor.constraint(equalToConstant: 44),
            bar.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            bar.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            rail.topAnchor.constraint(equalTo: header.bottomAnchor, constant: Design.margin),
            scrim.topAnchor.constraint(equalTo: host.topAnchor), scrim.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            scrim.leadingAnchor.constraint(equalTo: host.leadingAnchor), scrim.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            palette.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            palette.topAnchor.constraint(equalTo: host.topAnchor, constant: 110),
            rail.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -Design.margin),
            column.topAnchor.constraint(equalTo: rail.topAnchor),
            column.bottomAnchor.constraint(equalTo: rail.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: rail.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: rail.trailingAnchor),
        ])
        updateRailExpansion(animated: false)
    }

    @objc func toggleRailExpanded(_ sender: Any?) {
        let next = !railExpanded
        UserDefaults.standard.set(next, forKey: Self.railExpandedKey)
        setRailExpanded(next, animated: true)
    }

    private func desiredRailExpanded() -> Bool {
        if let saved = UserDefaults.standard.object(forKey: Self.railExpandedKey) as? Bool { return saved }
        guard let host = paneHost, host.bounds.width > 0 else { return false }
        return host.bounds.width >= Self.railAutoExpandWidth
    }

    private func updateRailExpansion(animated: Bool) {
        let want = desiredRailExpanded()
        guard want != railExpanded else { return }
        setRailExpanded(want, animated: animated)
    }

    func setRailExpanded(_ expanded: Bool, animated: Bool) {
        railExpanded = expanded
        let width: CGFloat = expanded ? 136 : 32
        let dividerWidth: CGFloat = expanded ? 124 : 26
        NSLayoutConstraint.deactivate(expanded ? railDotCompactConstraints : railDotExpandedConstraints)
        NSLayoutConstraint.activate(expanded ? railDotExpandedConstraints : railDotCompactConstraints)
        NSLayoutConstraint.deactivate(expanded ? railBadgeCompactConstraints : railBadgeExpandedConstraints)
        NSLayoutConstraint.activate(expanded ? railBadgeExpandedConstraints : railBadgeCompactConstraints)
        for id in railOrder {
            guard let b = railButtons[id] else { continue }
            b.leadingAligned = expanded
            b.title = expanded ? (railLabels[id] ?? "") : ""
        }
        if let toggle = railToggleButton {
            toggle.leadingAligned = expanded
            toggle.image = NSImage(systemSymbolName: expanded ? "chevron.right.2" : "chevron.left.2",
                                   accessibilityDescription: expanded ? "Collapse toolbar" : "Expand toolbar")?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            toggle.title = expanded ? "Collapse" : ""
            toggle.toolTip = expanded ? "Collapse toolbar to icons only" : "Expand toolbar to show labels"
            toggle.setAccessibilityLabel(toggle.toolTip ?? "Toggle toolbar width")
        }
        for lbl in railSectionLabels {
            lbl.alignment = expanded ? .left : .center
            lbl.font = .systemFont(ofSize: expanded ? 9 : 8, weight: .bold)
        }
        railColumn?.alignment = expanded ? .leading : .centerX
        railColumn?.edgeInsets = expanded ? NSEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
                                          : NSEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        let apply = {
            for c in self.railButtonWidths { c.constant = width }
            for c in self.railDividerWidths { c.constant = dividerWidth }
            self.syncRightSlotLayout()
            self.paneHost?.layoutSubtreeIfNeeded()
        }
        if animated && !Design.reduceMotion {
            Design.animate(Design.snap, apply)
        } else {
            apply()
        }
    }

    private func refreshOverrides() {
        overrideBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let sim = selected, sim.isAlive else {
            overrideBar.isHidden = true
            updateRailBadges(overrideCount: 0)
            return
        }
        if let asked = sim.permissionRequest {
            overrideBar.addArrangedSubview(makePermissionPrompt(asked, on: sim))
        }
        unreachable = currentUnreachable(for: sim)
        unreachableExpiry?.cancel()
        if let first = unreachable.first {
            overrideBar.addArrangedSubview(makeUnreachableNotice(first, more: unreachable.count - 1, on: sim))
            // Failures age out of the window: look again then, in case the app stopped trying.
            let again = DispatchWorkItem { [weak self] in self?.refreshOverrides() }
            unreachableExpiry = again
            DispatchQueue.main.asyncAfter(deadline: .now() + Unreachable.window / 4, execute: again)
        }
        let overrides = devicePaneIfBuilt?.activeOverrides(for: sim) ?? []   // overrides are set in the pane: none before it was shown
        for o in overrides {
            let pill = makeOverridePill(symbol: o.symbol, title: o.label, color: o.color) { [weak self] in
                self?.devicePaneIfBuilt?.clearOverride(o, on: sim)
                self?.toast.show("Cleared \(o.label)")
            }
            overrideBar.addArrangedSubview(pill)
        }
        if networkRuleCount > 0 {
            let label = networkRuleCount == 1 ? "1 Mock" : "\(networkRuleCount) Mocks"
            let pill = makeOverridePill(symbol: "theatermasks", title: label, color: Design.difference) { [weak self] in
                self?.networkPaneIfBuilt?.clearAllRules()
                self?.toast.show("Cleared all network rules")
            }
            overrideBar.addArrangedSubview(pill)
        }
        overrideBar.isHidden = overrideBar.arrangedSubviews.isEmpty
        updateRailBadges(overrideCount: overrides.count)
    }

    /// The app is waiting on a permission prompt the headless engine cannot show: the question, with its two answers.
    private func makePermissionPrompt(_ names: [String], on sim: Simulator) -> NSView {
        let phrase = Simulator.permissionPhrase(names)
        let question = NSTextField(labelWithString: "Allow \(phrase)?")
        question.font = .systemFont(ofSize: 11, weight: .semibold)
        question.textColor = Design.warning
        question.toolTip = "The app asked for " + names.joined(separator: ", ")
        let icon = NSImageView(image: NSImage(systemSymbolName: "hand.raised.fill", accessibilityDescription: "Permission request") ?? NSImage())
        icon.contentTintColor = Design.warning
        icon.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        func answer(_ title: String, _ command: String, accent: Bool) -> GlassButton {
            let b = GlassButton(symbol: nil, title: title, label: "\(title): \(phrase)", style: accent ? .accent : .well, target: nil, action: nil)
            b.font = .systemFont(ofSize: 11, weight: .semibold)
            b.heightAnchor.constraint(equalToConstant: 20).isActive = true
            b.layer?.cornerRadius = 10
            b.onPress = { [weak self] in
                sim.send(command) { reply in
                    if reply.hasPrefix("error") || reply.hasPrefix("no ") { self?.toast.show(reply, problem: true) }
                }
            }
            return b
        }
        let row = NSStackView(views: [icon, question, answer("Don't allow", "permission deny", accent: false), answer("Allow", "permission allow", accent: true)])
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 2, left: 10, bottom: 2, right: 3)
        row.wantsLayer = true
        row.layer?.cornerRadius = 12
        row.layer?.backgroundColor = Design.warning.withAlphaComponent(0.18).cgColor
        row.layer?.borderWidth = 1
        row.layer?.borderColor = Design.warning.withAlphaComponent(0.38).cgColor
        row.heightAnchor.constraint(equalToConstant: 24).isActive = true
        row.setAccessibilityLabel("The app asks for \(phrase)")
        return row
    }

    /// The addresses the selected simulator's app keeps failing to connect to, less those the notice's × put away and
    /// those the person said this app is expected to fail on.
    private func currentUnreachable(for sim: Simulator) -> [Unreachable] {
        guard sim.isAlive else { return [] }
        let dismissed = unreachableDismissed[ObjectIdentifier(sim)] ?? []
        return Unreachable.toWarn(Unreachable.find(in: sim.activity.requests), dismissed: dismissed, package: sim.package)
    }

    /// "Can't reach 127.0.0.1:8971 · nothing on this Mac is listening on port 8971": the address the app keeps trying
    /// and why it can't work from here. Clicking it opens the network pane; × hides it until another address fails,
    /// and Don't Warn keeps it away for the address it names in this app (the network pane lists those).
    private func makeUnreachableNotice(_ u: Unreachable, more: Int, on sim: Simulator) -> NSView {
        let color = Design.record
        let icon = NSImageView(image: NSImage(systemSymbolName: "wifi.exclamationmark", accessibilityDescription: "Can't reach a server") ?? NSImage())
        icon.contentTintColor = color
        icon.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        let text = NSMutableAttributedString(string: "Can't reach \(u.address)", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: color])
        text.append(NSAttributedString(string: "  ·  \(u.reason)" + (more > 0 ? "  (+\(more) more)" : ""),
                                       attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Design.ink]))
        let label = NSTextField(labelWithAttributedString: text)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 560).isActive = true
        label.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true   // the address, which comes first, stays readable
        let all = unreachable.map { "\($0.address): \($0.reason) (\($0.failures) failed connects in the last minute)" }
        label.toolTip = all.joined(separator: "\n") + "\nClick to open the network pane."
        let open = GlassButton(symbol: nil, title: "Network", label: "Open the network pane", style: .well, target: nil, action: nil)
        open.font = .systemFont(ofSize: 11, weight: .semibold)
        open.heightAnchor.constraint(equalToConstant: 20).isActive = true
        open.layer?.cornerRadius = 10
        open.onPress = { [weak self] in self?.setShowingNetwork(true) }
        var quiet: [NSView] = []
        if let package = sim.package {   // without it there is no app to remember the address for: only × then
            let b = GlassButton(symbol: nil, title: "Don't Warn", label: "Don't warn about \(u.address) in \(package) again (the network pane can undo it)", style: .well, target: nil, action: nil)
            b.font = .systemFont(ofSize: 11, weight: .semibold)
            b.heightAnchor.constraint(equalToConstant: 20).isActive = true
            b.layer?.cornerRadius = 10
            b.onPress = { [weak self] in
                // The next address's notice takes this one's place: a double click's second press is not meant for it.
                if let e = NSApp.currentEvent, e.type == .leftMouseDown || e.type == .leftMouseUp, e.clickCount > 1 { return }
                ExpectedUnreachable.add(u.address, of: package)
                self?.refreshOverrides()
                self?.networkPaneIfBuilt?.showExpected()
                self?.toast.show("No more warnings about \(u.address): Network can undo it")
            }
            quiet = [b]
        }
        let close = GlassButton(symbol: "xmark", title: "", label: "Hide this notice", style: .well, target: nil, action: nil)
        close.heightAnchor.constraint(equalToConstant: 20).isActive = true
        close.layer?.cornerRadius = 10
        close.onPress = { [weak self, weak sim] in
            guard let self, let sim else { return }
            self.unreachableDismissed[ObjectIdentifier(sim), default: []].formUnion(self.unreachable.map(\.address))
            self.refreshOverrides()
        }
        let row = NSStackView(views: [icon, label, open] + quiet + [close])
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 2, left: 10, bottom: 2, right: 3)
        row.wantsLayer = true
        row.layer?.cornerRadius = 12
        // Opaque: it sits over the device's top edge, and a see-through fill lets the bezel run through the words.
        row.layer?.backgroundColor = (Design.stage.blended(withFraction: 0.18, of: color) ?? Design.stage).cgColor
        row.layer?.borderWidth = 1
        row.layer?.borderColor = color.withAlphaComponent(0.4).cgColor
        row.heightAnchor.constraint(equalToConstant: 24).isActive = true
        row.setAccessibilityLabel("The app can't reach \(u.address): \(u.reason)")
        return row
    }

    private func makeOverridePill(symbol: String, title: String, color: NSColor, onClear: @escaping () -> Void) -> NSView {
        let b = GlassButton(symbol: symbol, title: "\(title)  ×", label: "Click to clear \(title)", style: .well, target: nil, action: nil)
        b.font = .systemFont(ofSize: 11, weight: .semibold)
        b.heightAnchor.constraint(equalToConstant: 24).isActive = true
        b.layer?.cornerRadius = 12
        b.layer?.backgroundColor = color.withAlphaComponent(0.18).cgColor
        b.layer?.borderWidth = 1
        b.layer?.borderColor = color.withAlphaComponent(0.38).cgColor
        b.contentTintColor = color
        b.attributedTitle = NSAttributedString(string: "\(title)  ×", attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 11, weight: .semibold)])
        b.onPress = onClear
        return b
    }

    private func updateRailBadges(overrideCount: Int) {
        if let dot = railDots["device"] {
            dot.isHidden = overrideCount == 0
            dot.layer?.backgroundColor = Design.warning.cgColor
        }
        if let badge = railBadges["network"] {
            badge.isHidden = networkRuleCount == 0
            badge.stringValue = " \(networkRuleCount) "
            badge.textColor = Design.stage
            badge.layer?.backgroundColor = Design.difference.cgColor
        }
        if let dot = railDots["dock"] {
            dot.isHidden = logErrorCount == 0
            dot.layer?.backgroundColor = Design.record.cgColor
        }
        if let dot = railDots["agent"] {
            dot.isHidden = agentActivity.client == nil
            dot.layer?.backgroundColor = ((agentTools?.paused ?? false) ? Design.warning : Design.accent).cgColor
        }
    }

    func updateChrome() {
        guard appChip != nil else { return }
        // Devices, not simulators: the apps of a device several share are one.
        let alive = Engine.shared.simulators.filter { sim in sim.isAlive && (SharedDevice.of(sim).map { $0.shown === sim } ?? true) }.count
        if let staged = sessions.stagedSession {
            let text = NSMutableAttributedString(string: "○ ", attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold), .foregroundColor: Design.mute])
            text.append(NSAttributedString(string: staged.title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: Design.ink]))
            appChip.title = staged.title
            appChip.attributedTitle = text
            appChip.toolTip = "Running apps"
        } else if let sim = selected {
            let dot = sim.state == .running ? "● " : (sim.state.isComing ? "◌ " : "○ ")
            let text = NSMutableAttributedString(string: dot, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold),
                                                                           .foregroundColor: sim.state == .running ? Design.accent : Design.mute])
            let primary = sim.effectiveLabel
            text.append(NSAttributedString(string: primary, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: Design.ink]))
            if alive > 1 {
                text.append(NSAttributedString(string: "  (\(alive) devices)", attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: Design.mute]))
            }
            appChip.title = primary
            appChip.attributedTitle = text
            // The commit its build is of, which the chip's title carried until it was found to say little there.
            appChip.toolTip = sim.commit.map { "\(sim.displayLabel ?? sim.name), commit \($0)" } ?? "Running apps"
        } else {
            appChip.title = "Open an APK"
            appChip.toolTip = "Running apps"
        }
        let kind = selected.flatMap { s -> String? in
            guard let i = s.options.firstIndex(of: "--device"), let d = s.options.dropFirst(i + 1).first else { return nil }
            return Self.title(d)
        } ?? "Phone"
        deviceButton.title = kind
        deviceButton.isEnabled = live != nil
        for b in deviceButtons { b.isEnabled = live != nil }
        refreshMute()
        exitMatrixButton?.isHidden = matrixSims.isEmpty
        mirrorButton.isOn = mirror
        mirrorButton.title = mirror ? "Mirroring" : "Mirror"
        mirrorButton.isHidden = alive < 2 && !mirror
        layoutButtons[0].isOn = !sideBySide
        layoutButtons[1].isOn = sideBySide && !comparing
        layoutButtons[2].isOn = comparing
        for b in layoutButtons.dropFirst() { b.isEnabled = alive > 1 || sideBySide }
        recordButton.isOn = isRecording
        if isRecording, let sim = selected, let start = recordingStarted[ObjectIdentifier(sim)] {
            let secs = max(0, Int(Date().timeIntervalSince(start)))
            recordButton.title = String(format: "%d:%02d", secs / 60, secs % 60)
        } else {
            recordButton.title = isRecording ? "0:00" : ""
        }
        recordButton.isEnabled = live != nil
        saveRecordButton?.isHidden = !isRecording
        railButtons["inspect"]?.isOn = inspecting
        railButtons["dock"]?.isOn = showingBottomDock
        railButtons["network"]?.isOn = showingNetwork
        railButtons["device"]?.isOn = showingDevice
        railButtons["tests"]?.isOn = showingTests
        railButtons["diagnostics"]?.isOn = showingDiagnostics
        railButtons["recordings"]?.isOn = showingRecordings
        railButtons["changes"]?.isOn = changesSheetIfBuilt?.isOpen ?? false
        timeline.saveButton.isEnabled = isRecording
        railButtons["agent"]?.isOn = showingAgent
        railButtons["snapshots"]?.isOn = snapshotReviewIfBuilt?.isOpen ?? false
        railButtons["map"]?.isOn = screenMapIfBuilt?.isOpen ?? false
        refreshOverrides()
        updateAgentHud()
    }

    @objc func toggleNetwork(_ sender: Any?) { setShowingNetwork(!showingNetwork) }
    @objc func toggleTimeline(_ sender: Any?) { setShowingTimeline(!showingTimeline) }

    @objc func toggleDevicePane(_ sender: Any?) { setShowingDevice(!showingDevice) }
    @objc func toggleTests(_ sender: Any?) { setShowingTests(!showingTests) }
    @objc func toggleDiagnostics(_ sender: Any?) { setShowingDiagnostics(!showingDiagnostics) }
    @objc func toggleRecordings(_ sender: Any?) { setShowingRecordings(!showingRecordings) }

    // MARK: Screenshot tests

    /// The screenshot tests' sheet, built and put in the window the first time it is asked for.
    var snapshotReview: SnapshotReview {
        if let sheet = snapshotReviewIfBuilt { return sheet }
        let sheet = SnapshotReview(frame: .zero)
        snapshotReviewIfBuilt = sheet
        mount(sheet: sheet, at: .snapshots)
        sheet.defaultAPK = { [weak self] in self?.selected?.apk }
        sheet.onSay = { [weak self] text, problem in self?.toast.show(text, problem: problem) }
        sheet.onToggle = { [weak self] in self?.updateChrome() }
        return sheet
    }

    @objc func toggleSnapshots(_ sender: Any?) { if let open = snapshotReviewIfBuilt, open.isOpen { open.close() } else { showSnapshots() } }

    func showSnapshots(run: Bool = false) {
        Reports.shared.count(.snapshots)
        screenMapIfBuilt?.close()   // a sheet that is not open (or was never built) has nothing to close
        changesSheetIfBuilt?.close()
        snapshotReview.open()
        if run { snapshotReview.runIfReady() }
    }

    // MARK: Screen map

    /// The screen map's sheet, built and put in the window the first time it is asked for.
    var screenMap: ScreenMap {
        if let sheet = screenMapIfBuilt { return sheet }
        let screenMap = ScreenMap(frame: .zero)
        screenMapIfBuilt = screenMap
        mount(sheet: screenMap, at: .map)
        screenMap.defaultAPK = { [weak self] in self?.selected?.apk }
        screenMap.worktree = { [weak self] in
            guard let self, let sim = self.selected else { return nil }
            if let w = self.worktree(of: sim) { return w }
            return self.sessions.mainBuilds.workspace(for: sim).map { self.sessions.mainBuilds.trunk(of: $0.root) }
        }
        screenMap.signInKey = { [weak self] in
            guard let self, let sim = self.selected else { return nil }
            if let s = self.sessions.session(forSimulator: sim) { return SignIns.key(workspace: s.workspace) }
            return self.sessions.mainBuilds.workspace(for: sim).map { SignIns.key(workspace: $0.root) }
        }
        screenMap.signInOnce = { [weak self] apk, key, app, done in
            guard let self else { return }
            self.screenMapIfBuilt?.close()   // the stage, with the device to sign in on, is under the sheet
            if !SignInOnce.begin(workbench: self, apk: apk, key: key, app: app, done: done) { done(false) }
        }
        screenMap.onSay = { [weak self] text, problem in self?.toast.show(text, problem: problem) }
        screenMap.onToggle = { [weak self] in self?.updateChrome() }
        screenMap.onProgress = { [weak self] p in self?.walkChip.show(p) }
        screenMap.onGo = { [weak self] screen, map in self?.goThere(screen, map) }
        screenMap.context = { [weak self] apk in await self?.mapContext(for: apk) }
        return screenMap
    }

    /// The history a walk of this APK is filed in: the session whose newest build it is (the same bytes), that build's clean
    /// commit, and the baseline rule (History.baseline) against the workspace's base ref. Nil when no session built it
    /// or the build has no clean commit.
    func mapContext(for apk: URL) async -> MapContext? {
        let key = await Task.detached { Workbench.fileKey(apk) }.value
        guard let key else { return nil }
        // A session's newest build, else the base branch's own build (the main row): its walk is the project's map.
        var found: (build: Build, workspace: Workspace)?
        if let session = sessions.sessions.first(where: { (sessions.builds[$0.worktree.path] ?? $0.build)?.key == key }),
           let build = sessions.builds[session.worktree.path] ?? session.build,
           let workspace = sessions.workspaces.first(where: { $0.root.path == session.workspace.path }) {
            found = (build, workspace)
        } else {
            for ws in sessions.workspaces {
                guard let row = sessions.mainBuilds.row(for: ws), let b = [row.current, row.newest].compactMap({ $0 }).first(where: { $0.key == key }) else { continue }
                found = (b, ws)
                break
            }
        }
        guard let (build, workspace) = found, History.fileable(build), let sha = build.sha,
              let (commit, tree) = await History.resolve(sha, in: workspace.root) else { return nil }
        let store = History.store(stateRoot: sessions.evidence.store.root, workspace: workspace.root)
        var onBase = false
        for r in workspace.baseRefs where !onBase {
            onBase = await Git.run(["merge-base", "--is-ancestor", commit, r], in: workspace.root) != nil
        }
        var ctx = MapContext(store: store, commit: commit, tree: tree, engine: Engine.shared.version) { profile in
            await History.baseline(commit: commit, mainRef: workspace.baseRef, in: workspace.root, store: store, profile: profile.id)
        }
        ctx.baseBranch = onBase ? MainBuilds.shortName(workspace.baseRef) : nil
        ctx.unsignedCounts = sessions.countsUnsigned(workspace.root)
        return ctx
    }

    /// The first 16 hex digits of a file's SHA-256: a build's key.
    nonisolated static func fileKey(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return String(hasher.finalize().map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    @objc func toggleMap(_ sender: Any?) { if let open = screenMapIfBuilt, open.isOpen { open.close() } else { showMap() } }

    func showMap(walk: Bool = false) {
        Reports.shared.count(.screenMap)
        snapshotReviewIfBuilt?.close()
        changesSheetIfBuilt?.close()
        screenMap.open()
        if walk, !screenMap.isWalking { screenMap.walk() }
    }

    // MARK: Changes

    /// The Changes sheet, built and put in the window the first time it is asked for.
    var changesSheet: ChangesSheet {
        if let sheet = changesSheetIfBuilt { return sheet }
        let sheet = ChangesSheet(frame: .zero)
        changesSheetIfBuilt = sheet
        mount(sheet: sheet, at: .changes)
        sheet.controller = sessions
        sheet.onSay = { [weak self] text, problem in self?.toast.show(text, problem: problem) }
        sheet.onToggle = { [weak self] in self?.updateChrome() }
        sheet.onGo = { [weak self] screen, map, session in self?.goThere(screen, map, session: session) }
        sheet.onLive = { [weak self] session, base in self?.compareLive(session: session, base: base) }
        return sheet
    }

    /// Opens a session's build side by side with a base build, with mirrored input, clear Head/Base labels, and
    /// signed-in data cloned when the repository has a kept sign-in.
    func compareLive(session: Session, base: Build) {
        sessions.activate(session)
        guard let headSim = sessions.simulator(for: session) else {
            toast.show("Could not open \(session.title) to compare", problem: true)
            return
        }
        headSim.displayLabel = "Head · \(session.simLabel)"
        let baseShort = base.sha.map { String($0.prefix(7)) } ?? String(base.key.prefix(8))
        let baseTitle = "Base · \(base.ref ?? "main") · \(baseShort)"
        let basePath = base.apk.resolvingSymlinksInPath().path

        // Reuse main's running simulator if it is already running this base APK (and is not the head simulator).
        var baseSim: Simulator?
        if let mainSim = sessions.mainBuilds.simulator(of: session.workspace),
           mainSim !== headSim,
           mainSim.apk.resolvingSymlinksInPath().path == basePath {
            baseSim = mainSim
        } else if let existing = Engine.shared.simulators.first(where: { $0.isAlive && $0 !== headSim && $0.apk.resolvingSymlinksInPath().path == basePath }) {
            baseSim = existing
        }
        if let baseSim {
            baseSim.displayLabel = baseTitle
        } else {
            // The repository's own skin and options, then the head's device, so the two are drawn alike.
            var opts: [String] = sessions.launchOptions(forWorkspace: session.workspace)
            if let deviceIdx = headSim.options.firstIndex(of: "--device"), deviceIdx + 1 < headSim.options.count {
                opts += ["--device", headSim.options[deviceIdx + 1]]
            }
            let dataRoot = Engine.shared.engineState.appendingPathComponent("cache/data", isDirectory: true)
            if let kept = SignIns.shared.record(SignIns.key(workspace: session.workspace)),
               case .cloned(let cloneSlot) = SlotClone.make(slot: kept.slot, in: dataRoot, prefix: DeviceData.clonePrefix) {
                opts += ["--data-slots", cloneSlot, "--biometrics", "auto"]
            } else {
                opts += ["--data-slots", DeviceData.clonePrefix + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))]
            }
            if let launched = open(base.apk, remember: false, options: opts) {
                launched.displayLabel = baseTitle
                baseSim = launched
            }
        }
        selected = headSim
        window.subtitle = headSim.effectiveLabel
        mirror = true
        setComparing(true)
        refreshCaptions()
        toast.show("Comparing \(session.title) side by side with \(base.ref ?? "base") (input mirrored)")
    }

    /// Device > Changes… (⌘D): the current session's build against its base.
    @objc func showChanges(_ sender: Any?) {
        guard let session = sessions.currentSession else { toast.show("Add a repository first: Changes compares a session's build with a base", problem: true); return }
        showChanges(of: session)
    }

    func showChanges(of session: Session, compare: Bool = true) {
        if let open = changesSheetIfBuilt, open.isOpen, open.session?.worktree.path == session.worktree.path { open.close(); return }
        snapshotReviewIfBuilt?.close()
        screenMapIfBuilt?.close()
        changesSheet.open(session: session, compare: compare)
    }

    /// Replays a screen's route from the map on the target simulator (or the session's simulator, starting/selecting it
    /// if needed): restart (at the route's deep link), then each step, settling after each. Closes open map/changes
    /// sheets first so the device can be watched getting there.
    func goThere(_ screen: MapScreen, _ map: ScreenMapData, session: Session? = nil, done: ((Bool) -> Void)? = nil) {
        if let session {
            if sessions.simulator(for: session) == nil { sessions.activate(session) }
            guard let sessionSim = sessions.simulator(for: session) else {
                // Not started yet (its data still held by one closing, no build yet, the launch sheet up): another
                // device's app must not be sent this route.
                // A build under way has said so already ("it opens when it is ready").
                if !sessions.buildQueue.isBuilding(session.worktree.path) {
                    toast.show("\(session.title)'s simulator is starting: Go There again once it is up", problem: true)
                }
                done?(false); return
            }
            select(sessionSim)
        }
        guard let initialSim = (session.flatMap { sessions.simulator(for: $0) }) ?? selected ?? Engine.shared.simulators.first(where: { $0.isAlive }) else {
            toast.show("Open the app first: the route is replayed on a running device", problem: true); done?(false); return
        }
        if session == nil {
            let mapped = map.apk?.lastPathComponent ?? map.apkName
            if !mapped.isEmpty, initialSim.apk.lastPathComponent != mapped {
                toast.show("The selected device runs \(initialSim.apk.lastPathComponent); this map is of \(mapped)", problem: true); done?(false); return
            }
        }
        screenMapIfBuilt?.close()
        changesSheetIfBuilt?.close()
        // If this session's repository has a kept sign-in and the simulator was launched without `--biometrics auto`
        // (e.g. before signing in), relaunch it seeded from the kept sign-in so signed-in routes can actually replay.
        let workspace = session?.workspace ?? sessions.session(forSimulator: initialSim)?.workspace ?? sessions.mainBuilds.workspace(for: initialSim)?.root
        let needsSignedInRelaunch: Bool = {
            guard let ws = workspace, SignIns.shared.record(SignIns.key(workspace: ws)) != nil else { return false }
            return !initialSim.options.contains("--biometrics")
        }()
        if needsSignedInRelaunch, let ws = workspace {
            toast.show("Signing in to go to \(screen.label)…")
            let targetSlot = SessionsController.slot(of: initialSim) ?? DeviceData.slot(for: initialSim.options)
            let label = initialSim.labelling
            let apk = initialSim.apk
            // Started again alone, it leaves the device it may have shared, and the apps that device had with it.
            let baseOpts = LaunchSettings.keeping(initialSim.audio, in: SharedDevice.withoutPeers(Checkpoints.withoutSerial(initialSim.options)))
            Engine.shared.close(initialSim)
            Task { @MainActor [weak self] in
                guard let self else { done?(false); return }
                await Task.detached(priority: .userInitiated) {
                    Checkpoints.waitUntilReleased(by: initialSim)
                    let root = Engine.shared.engineState.appendingPathComponent("cache/data", isDirectory: true)
                    if let kept = SignIns.shared.record(SignIns.key(workspace: ws)) {
                        SlotClone.waitUntilFree(kept.slot, in: root, timeout: 10)
                        SlotClone.seed(from: kept.slot, to: targetSlot, in: root, overwrite: true)
                    }
                }.value
                let opts = baseOpts + ["--biometrics", "auto"]
                guard let relaunched = self.open(apk, remember: false, options: opts) else {
                    self.toast.show("Could not restart simulator to go to \(screen.label)", problem: true)
                    done?(false)
                    return
                }
                relaunched.labelled(as: label)
                self.refreshCaptions()
                self.replayRoute(screen, on: relaunched, done: done)
            }
            return
        }
        replayRoute(screen, on: initialSim, done: done)
    }

    private func replayRoute(_ screen: MapScreen, on sim: Simulator, done: ((Bool) -> Void)?) {
        grid.view(for: sim).map { window.makeFirstResponder($0) }
        toast.show("Going to \(screen.label)…")
        let commands = [screen.start.map { "restart \($0)" } ?? "restart"] + screen.steps
        Task { @MainActor [weak self] in
            // Wait if the simulator was just started or relaunched.
            let readyDeadline = Date().addingTimeInterval(45)
            while sim.isAlive, !(sim.state == .running && sim.framesShown > 0), Date() < readyDeadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard sim.state == .running else {
                self?.toast.show("Simulator did not become ready to go to \(screen.label)", problem: true)
                done?(false)
                return
            }
            let failed: String? = await Task.detached(priority: .userInitiated) {
                for (i, c) in commands.enumerated() {
                    var answer = sim.sendSync(c)
                    if answer.hasPrefix("error"), i > 0 {
                        Thread.sleep(forTimeInterval: 0.8)
                        _ = sim.sendSync("settle 1500 150")
                        answer = sim.sendSync(c)
                    }
                    if answer.hasPrefix("error") { return "Step \(i) (\(ScreenMap.describe(c))) failed: " + answer.replacingOccurrences(of: "error: ", with: "") }
                    _ = sim.sendSync(i == 0 ? "settle 4000 300" : "settle 2500 150")
                }
                return nil
            }.value
            self?.toast.show(failed ?? "On \(screen.label)", problem: failed != nil)
            done?(failed == nil)
        }
    }

    // MARK: Command palette

    /// "Jobs" in the Window menu: the job queue's list, under its chip (or the top bar when nothing has run yet).
    @objc func showJobs(_ sender: Any?) {
        if jobsChip.isHidden || jobsChip.window == nil, let bar = headerBar { JobsPopover.toggle(from: bar, workbench: self) }
        else { jobsChip.open() }
    }

    @objc func showPalette(_ sender: Any?) {
        Reports.shared.count(.palette)
        if showingPalette { hidePalette(); return }
        presentPalette { $0.open() }
    }

    /// The palette as a picker of `items` alone (the + menu's worktree search).
    func showPalette(items: [PaletteItem], placeholder: String) {
        if showingPalette { palette.open(items: items, placeholder: placeholder); return }
        presentPalette { $0.open(items: items, placeholder: placeholder) }
    }

    private func presentPalette(_ open: (Palette) -> Void) {
        showingPalette = true
        scrim.isHidden = false
        palette.isHidden = false
        scrim.alphaValue = 0
        palette.alphaValue = 0
        palette.layer?.setAffineTransform(CGAffineTransform(translationX: 0, y: 8))
        open(palette)
        Design.animate(Design.arrive, {
            self.scrim.animator().alphaValue = 1
            self.palette.animator().alphaValue = 1
            self.palette.layer?.setAffineTransform(.identity)
        })
    }

    func hidePalette() {
        guard showingPalette else { return }
        showingPalette = false
        Design.animate(Design.snap, {
            self.scrim.animator().alphaValue = 0
            self.palette.animator().alphaValue = 0
        }, done: {
            if !self.showingPalette { self.scrim.isHidden = true; self.palette.isHidden = true }
        })
        if let sim = selected, let v = grid.view(for: sim) { window.makeFirstResponder(v) }
    }

    /// A device command from the palette, sent where the toolbar's go, with the engine's answer as a toast.
    private func run(_ command: String, _ done: String, on chosen: [Simulator]? = nil) {
        let to = chosen ?? targets
        guard !to.isEmpty else { toast.show("No device is running", problem: true); return }
        for (i, s) in to.enumerated() {
            s.send(command) { [weak self] answer in
                guard i == 0 else { return }
                let problem = answer.hasPrefix("error") || answer.hasPrefix("no ") || answer.contains(" has no ")
                self?.toast.show(problem ? answer.replacingOccurrences(of: "error: ", with: "") : (to.count > 1 ? "\(done) on \(to.count) devices" : done), problem: problem)
            }
        }
        scheduleCompare()
    }

    /// Everything the palette offers, as things stand now.
    private func paletteItems() -> [PaletteItem] {
        var out: [PaletteItem] = []
        func add(_ id: String, _ title: String, _ group: String, _ symbol: String, _ shortcut: String = "", keywords: String = "", _ run: @escaping () -> Void) {
            out.append(PaletteItem(id: id, title: title, group: group, symbol: symbol, shortcut: shortcut, keywords: keywords, run: run))
        }
        func setting(_ id: String, _ title: String, _ symbol: String, _ command: String, keywords: String = "") {
            add("set." + id, title, "Device", symbol, keywords: keywords) { [weak self] in self?.run(command, title) }
        }
        // Apps.
        add("open", "Run an APK…", "App", "folder", "⌘O", keywords: "open apk file drop") { [weak self] in self?.runAPK(nil) }
        add("together", "Run Apps Together…", "App", "square.grid.2x2", "", keywords: "several apps one device home screen launcher multi cross intents") { [weak self] in self?.runAppsTogether(nil) }
        add("connect", "Connect agents…", "App", "dot.radiowaves.left.and.right", keywords: "claude codex cursor mcp harness onboarding") { [weak self] in self?.connectAgents(nil) }
        add("compare.apk", "Compare with another build…", "App", "square.on.square.dashed", "⇧⌘O") { [weak self] in self?.compareWithAPK(nil) }
        add("matrix", "Matrix wall: every device, appearance, language and text size", "App", "square.grid.3x3", "⌥⌘X", keywords: "grid locale dark font rtl") { [weak self] in self?.showMatrix(nil) }
        if !matrixSims.isEmpty { add("matrix.close", "Close the matrix wall", "App", "xmark.square") { [weak self] in self?.closeMatrix(nil) } }
        let sample = Engine.shared.root.deletingLastPathComponent().appendingPathComponent("engine-testapp.apk")
        if FileManager.default.fileExists(atPath: sample.path) { add("open.sample", "Open the sample app", "App", "shippingbox") { [weak self] in self?.open(sample) } }
        // Named as in the sidebar's Recent rows: by pull request, or built here or fetched and the branch.
        let recent = Array(Recents.all.prefix(8))
        let named = labels(of: recent, by: RecentLabeler())   // its own: the sidebar's keeps what it read for its three
        for url in recent {
            let label = named[url.path]
            let title = label.map { $0.detailIsPath ? url.deletingPathExtension().lastPathComponent : $0.title } ?? url.deletingPathExtension().lastPathComponent
            add("open." + url.path, "Open " + title, "Recent", "clock.arrow.circlepath", keywords: url.path + " " + (label?.detail ?? "")) { [weak self] in self?.open(url) }
        }
        // Running devices.
        for sim in Engine.shared.simulators where sim.isAlive {
            let kind = sim.options.firstIndex(of: "--device").flatMap { i in i + 1 < sim.options.count ? Self.title(sim.options[i + 1]) : nil } ?? "Phone"
            add("switch." + String(UInt(bitPattern: ObjectIdentifier(sim).hashValue)), "Go to \(sim.name) on \(kind)", "Running", "iphone") { [weak self] in self?.select(sim) }
        }
        if let sim = live {
            for script in Scripts.available(for: worktree(of: sim)) {
                add("script." + script.url.path, "Run script: \(script.name)", "Scripts", "terminal", keywords: "script sign in login test setup") { [weak self] in
                    self?.runScript(at: script.url)
                }
            }
        }
        add("attention.next", "Go to the next session that needs you", "Sessions", "bell.badge", "⌘'", keywords: "ready review waiting attention next") { [weak self] in self?.nextNeedingYou(nil) }
        add("attention.group", sessions.groupByRepository ? "Group sessions by what they need" : "Group sessions by repository", "Sessions", "square.stack.3d.up",
            keywords: "sidebar group attention ready working quiet repository") { [weak self] in self?.toggleGroupByRepository(nil) }
        add("script.new", "New script…", "Scripts", "plus.rectangle.on.folder", keywords: "script sign in login automate") { [weak self] in self?.newScript(nil) }
        add("variables", "Variables (sign-ins for scripts)…", "Scripts", "key", keywords: "env environment secret password credentials keychain") { [weak self] in self?.showVariables(nil) }
        if live != nil {
            add("back", "Back", "Device", "chevron.backward", "⌘[") { [weak self] in self?.back(nil) }
            add("home", "Home", "Device", "house", "⇧⌘H") { [weak self] in self?.home(nil) }
            add("notifications", "Notifications", "Device", "bell", keywords: "shade quick settings notification pull down") { [weak self] in self?.notificationShade(nil) }
            add("rotate", "Rotate", "Device", "rotate.right", "⌘R") { [weak self] in self?.rotate(nil) }
            add("shake", "Shake", "Device", "iphone.radiowaves.left.and.right") { [weak self] in self?.shake(nil) }
            add("shot", "Save screenshot", "Device", "camera", "⌘S", keywords: "capture picture") { [weak self] in self?.screenshot(nil) }
            add("restart", "Restart the app", "App", "arrow.clockwise", "⇧⌘R") { [weak self] in self?.restart(nil) }
            add("close", "Close this simulator", "App", "xmark.circle", "⇧⌘W", keywords: "quit stop") { [weak self] in self?.closeSelected(nil) }
            if grid.canTidy {
                add("tidy", "Tidy up the simulators", "Device", "square.grid.2x2", keywords: "arrange layout tile reset size") { [weak self] in self?.tidyUp(nil) }
            }
            if grid.hasOverlap {
                add("spread", "Spread the simulators apart", "Device", "arrow.left.and.right", keywords: "overlap canvas arrange separate cover") { [weak self] in self?.spreadStage(nil) }
            }
            if grid.canZoom {
                add("zoom.fit", "Zoom the simulators to fit the stage", "Device", "arrow.up.left.and.arrow.down.right", "⌘9", keywords: "canvas arrange size fill larger") { [weak self] in self?.zoomStageToFit(nil) }
                add("zoom.out", "Zoom the simulators out", "Device", "minus.magnifyingglass", "⌘-", keywords: "canvas arrange size smaller") { [weak self] in self?.zoomStageOut(nil) }
                add("zoom.in", "Zoom the simulators in", "Device", "plus.magnifyingglass", "⌘=", keywords: "canvas arrange size larger") { [weak self] in self?.zoomStageIn(nil) }
            }
            setting("mute", "Mute", "speaker.slash", "audio mute", keywords: "sound audio silence volume")
            setting("unmute", "Unmute", "speaker.wave.2", "audio on", keywords: "sound audio volume")
            setting("dark", "Dark appearance", "moon", "appearance dark", keywords: "dark mode night theme")
            setting("light", "Light appearance", "sun.max", "appearance light", keywords: "light mode day theme")
            setting("skin.off", "Skin: None (off)", "iphone", "skin off", keywords: "frame bezel device skin remove clear")
            for s in LaunchSettings.cachedSkins {
                setting("skin.\(s.name)", "Skin: \(s.label)", "iphone.gen3", "skin \(s.name)", keywords: "frame bezel device skin \(s.name) \(s.device ?? "")")
            }
            for (d, _) in [("phone", 0), ("foldable", 0), ("pixel-10-pro-fold", 0), ("watch", 0), ("tablet", 0), ("desktop", 0), ("tv", 0)] {
                setting("device." + d, "Switch to \(Self.title(d))", "iphone.gen3", "device \(d)", keywords: "device size form factor")
                add("beside." + d, "Open beside as \(Self.title(d))", "Device", "rectangle.split.2x1", keywords: "another second") { [weak self] in
                    if let apk = self?.selected?.apk { self?.openBeside(apk: apk, device: d) }
                }
            }
            for (tag, name) in [("en-US", "English (US)"), ("fr-FR", "French"), ("de-DE", "German"), ("es-ES", "Spanish"), ("ja-JP", "Japanese"), ("ar-EG", "Arabic, right to left"), ("he-IL", "Hebrew, right to left"), ("hi-IN", "Hindi")] {
                setting("locale." + tag, "Language: \(name)", "globe", "locale \(tag)", keywords: "locale translate rtl " + tag)
            }
            for f in ["0.85", "1.0", "1.3", "1.5", "2.0"] { setting("font." + f, "Text size \(f)×", "textformat.size", "fontscale \(f)", keywords: "font scale accessibility larger") }
            for (n, t) in [("online", "Network: online"), ("3g", "Network: slow 3G"), ("lossy", "Network: lossy"), ("offline", "Network: offline")] {
                setting("net." + n, t, "wifi", "network \(n)", keywords: "conditions connection airplane")
            }
            for (v, t) in [("run", "Location: city run"), ("bike", "Location: bicycle ride"), ("drive", "Location: freeway drive"), ("37.7749 -122.4194", "Location: San Francisco"), ("51.5072 -0.1276", "Location: London"), ("35.6762 139.6503", "Location: Tokyo"), ("none", "Location: none")] {
                setting("loc." + v, t, "location", "location \(v)", keywords: "gps map")
            }
            for z in ["UTC", "America/Los_Angeles", "America/New_York", "Europe/London", "Asia/Tokyo"] { setting("tz." + z, "Time zone: \(z)", "clock", "timezone \(z)", keywords: "zone clock") }
            setting("anim.off", "Animations off", "tortoise", "animscale 0", keywords: "speed duration scale")
            setting("anim.on", "Animations on", "hare", "animscale 1", keywords: "speed duration scale")
            setting("anim.slow", "Slow animations", "tortoise.fill", "animscale 10", keywords: "speed duration scale")
            setting("bounds.on", "Show layout bounds", "square.dashed", "debug layout on", keywords: "debug outlines")
            setting("bounds.off", "Hide layout bounds", "square", "debug layout off", keywords: "debug outlines")
            setting("kb.on", "Software keyboard on", "keyboard", "keyboard soft on", keywords: "ime")
            setting("kb.off", "Software keyboard off", "keyboard", "keyboard soft off", keywords: "ime")
            setting("bt.off", "Bluetooth off", "antenna.radiowaves.left.and.right.slash", "bluetooth off")
            setting("bt.on", "Bluetooth on", "antenna.radiowaves.left.and.right", "bluetooth on")
            setting("thermal.severe", "Thermal: severe", "thermometer.high", "thermal severe", keywords: "heat hot")
            setting("thermal.none", "Thermal: normal", "thermometer.low", "thermal none", keywords: "heat")
            setting("recreate", "Recreate the activity", "arrow.triangle.2.circlepath", "recreate", keywords: "configuration change")
            setting("death", "Kill the process (state kept)", "bolt.slash", "process-death", keywords: "process death restore saved state")
            setting("memory", "Low memory warning", "memorychip", "memory low", keywords: "trim")
            setting("fp.ok", "Fingerprint: matching", "touchid", "biometrics match", keywords: "biometric auth")
            setting("fp.no", "Fingerprint: not matching", "touchid", "biometrics nomatch", keywords: "biometric auth")
            setting("perm.allow", "Allow the permission request", "checkmark.shield", "permission allow")
            setting("perm.deny", "Deny the permission request", "xmark.shield", "permission deny")
            setting("perm.reset", "Reset permissions", "shield", "permission reset")
            add(isRecording ? "rec.stop" : "rec.start", isRecording ? "Stop recording" : "Start recording", "Record", "record.circle", "⌥⌘R") { [weak self] in self?.toggleRecording(nil) }
            if isRecording { add("rec.save", "Save recording", "Record", "square.and.arrow.down", "⇧⌘S") { [weak self] in self?.saveRecordingAndShow(nil) } }
        }
        add("screen.rec", Recorder.isRecording(selected) ? "Stop recording the screen" : "Record the screen to a video", "Record", "video.circle", "⌃⌘R", keywords: "mp4 movie capture") { [weak self] in self?.toggleScreenRecording(nil) }
        out += DevHooks.shared.paletteItems(for: selected)   // developer hooks (DevHooks.swift)
        out += checkpointPaletteItems()                      // checkpoints (CheckpointsUI.swift)
        out += sessions.paletteItems()                       // worktree sessions (SessionsController.swift)
        // Layout and panes.
        add("layout.one", "Show one device", "View", "iphone") { [weak self] in self?.setSideBySide(false) }
        add("layout.all", "Show every device side by side", "View", "rectangle.split.2x1", "⌘\\") { [weak self] in self?.showAll(nil) }
        add("view.rail", railExpanded ? "Collapse canvas toolbar to icons" : "Expand canvas toolbar to show labels", "View", railExpanded ? "chevron.right.2" : "chevron.left.2",
            keywords: "rail toolbar labels sidebar right") { [weak self] in self?.toggleRailExpanded(nil) }
        add("compare", comparing ? "Stop comparing" : "Compare the devices", "View", "square.on.square.dashed", "⇧⌘D") { [weak self] in self?.toggleCompare(nil) }
        add("mirror", mirror ? "Stop mirroring input" : "Mirror input to every device", "View", "dot.radiowaves.left.and.right", "⇧⌘M") { [weak self] in self?.toggleMirror(nil) }
        add("pane.device", showingDevice ? "Hide device controls" : "Show device controls", "Panes", "slider.horizontal.3") { [weak self] in self?.toggleDevicePane(nil) }
        add("pane.diagnostics", showingDiagnostics ? "Hide diagnostics" : "Show diagnostics", "Panes", "stethoscope", keywords: "performance fps memory cpu accessibility background clipboard skin") { [weak self] in self?.toggleDiagnostics(nil) }
        add("diagnostics.audit", "Audit accessibility", "Panes", "checklist", keywords: "a11y labels touch targets") { [weak self] in self?.auditAccessibility() }
        add("pane.network", showingNetwork ? "Hide network" : "Show network", "Panes", "arrow.up.arrow.down", keywords: "requests http") { [weak self] in self?.toggleNetwork(nil) }
        add("tests.run", "Run tests…", "Tests", "checkmark.circle", keywords: "androidtest instrument espresso") { [weak self] in self?.runTests() }
        add("pane.tests", showingTests ? "Hide tests" : "Show tests", "Panes", "checkmark.circle", keywords: "androidtest instrument espresso") { [weak self] in self?.toggleTests(nil) }
        add("pane.recordings", "Show recordings", "Recordings", "film", keywords: "replay saved bundles apkrec") { [weak self] in self?.setShowingRecordings(true) }
        add("recordings.replay", "Replay a recording…", "Recordings", "play.fill", keywords: "replay build regression") { [weak self] in self?.setShowingRecordings(true); self?.recordingsPane.promptReplay() }
        add("recordings.bisect", "Find the first build that differs…", "Recordings", "arrow.triangle.branch", keywords: "bisect replay regression builds") { [weak self] in self?.setShowingRecordings(true); self?.recordingsPane.promptBisect() }
        add("pane.timeline", showingTimeline ? "Hide timeline" : "Show timeline", "Panes", "chart.bar.xaxis") { [weak self] in self?.toggleTimeline(nil) }
        add("pane.log", showingLog ? "Hide log" : "Show log", "Panes", "text.alignleft", "⇧⌘L", keywords: "logcat") { [weak self] in self?.toggleLog(nil) }
        add("pane.inspect", inspecting ? "Stop inspecting" : "Inspect the screen", "Panes", "cursorarrow.rays", "⌥⌘I", keywords: "nodes accessibility tree") { [weak self] in self?.toggleInspector(nil) }
        add("pane.agent", "Agent activity", "Panes", "sparkles", "⌥⌘A", keywords: "claude mcp") { [weak self] in self?.showAgent(nil) }
        if let s = review.session {
            add("session.take", review.isTaken(s) ? "Hand the device back to its agent" : "Take over this session's device", "Sessions", "hand.raised",
                keywords: "pause agent drive take over hand back") { [weak self] in self?.toggleTakeOver(nil) }
            add("session.post.verdict", "Post what was checked to the pull request", "Sessions", "checkmark.bubble",
                keywords: "verdict pr github comment spec criteria") { [weak self] in self?.review.postVerdict() }
        }
        add("pane.session", "Review this session", "Panes", "checkmark.seal", "⇧⌘'", keywords: "spec criteria approve request changes comment pin merge review") { [weak self] in self?.showSession(nil) }
        add("window.summary", "Summary: what each session took", "Panes", "chart.bar", "⇧⌘Y", keywords: "analytics statistics metrics time attention rework rounds issues solved missed trial report") { SummaryWindow.shared.show() }
        add("snapshots.run", "Run screenshot tests…", "Panes", "photo.stack", keywords: "golden snapshot visual regression compare") { [weak self] in self?.showSnapshots(run: true) }
        add("snapshots.show", "Show screenshot test results", "Panes", "photo.stack", keywords: "golden snapshot visual regression review") { [weak self] in self?.showSnapshots() }
        add("map.walk", "Map the app's screens…", "Map", "point.3.connected.trianglepath.dotted", keywords: "crawl explore walk graph screens") { [weak self] in self?.showMap(walk: true) }
        add("map.show", "Show the screen map", "Map", "point.3.connected.trianglepath.dotted", keywords: "crawl explore graph screens") { [weak self] in self?.showMap() }
        if let map = screenMapIfBuilt?.data {   // a map is read when the sheet first opens: none before
            for s in map.screens.prefix(30) {
                add("map.go." + s.id, "Go to " + s.label, "Map", "arrow.forward.circle", keywords: s.activity + " " + s.texts.prefix(6).joined(separator: " ")) { [weak self] in self?.goThere(s, map) }
            }
        }
        add("pane.library", "Show or hide the library", "Panes", "sidebar.left") { [weak self] in self?.toggleLibrary(nil) }
        add("help.feedback", "Report feedback…", "Help", "exclamationmark.bubble", keywords: "bug issue problem crash stacktrace screenshot github") { [weak self] in
            FeedbackWindow.shared.show(workbench: self)
        }
        // Recordings saved before.
        let files = (try? FileManager.default.contentsOfDirectory(at: recordings, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let newest = files.filter { $0.pathExtension == "apkrec" }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for f in newest.prefix(6) {
            add("recording." + f.lastPathComponent, "Open recording " + f.deletingPathExtension().lastPathComponent, "Recordings", "film", keywords: "replay trace") { [weak self] in self?.view(recording: f) }
        }
        for style in AppIconStyle.allCases {
            add("icon." + style.rawValue, "App icon: \(style.title)", "App", "app.badge", keywords: "app icon dock \(style.title)") { [weak self] in
                AppIcon.current = style
                self?.toast.show("App icon: \(style.title)")
            }
        }
        return out
    }

    /// The network pane slides in from the right; the stage makes room as it comes. It shares the place with the
    /// device pane: opening one sends the other away.
    func setShowingNetwork(_ on: Bool) { show(on ? .network : nil, closing: .network) }
    func setShowingDevice(_ on: Bool) { show(on ? .device : nil, closing: .device) }
    func setShowingTests(_ on: Bool) { show(on ? .tests : nil, closing: .tests) }

    /// "Run tests…": the pane opens, and runs at once when both APKs are known, else asks for the test APK.
    private func runTests() {
        setShowingTests(true)
        if testsPane.testAPK == nil { testsPane.chooseTestAPK() } else { testsPane.start() }
    }

    var tests: TestsPane { testsPane }

    private var testsPane: TestsPane {
        if let pane = testsPaneIfBuilt { return pane }
        let pane = TestsPane(frame: .zero)
        testsPaneIfBuilt = pane
        mount(pane, as: .tests, at: .tests, width: Self.testsWidth)
        pane.onSay = { [weak self] text, problem in self?.toast.show(text, problem: problem) }
        pane.onClose = { [weak self] in self?.setShowingTests(false) }
        pane.follow(selected)
        return pane
    }

    func setShowingDiagnostics(_ on: Bool) { show(on ? .diagnostics : nil, closing: .diagnostics) }

    /// The palette's "Audit accessibility": opens the pane if needed and runs the audit.
    func auditAccessibility() {
        if !showingDiagnostics { setShowingDiagnostics(true) }
        diagnosticsPane.audit()
    }

    var diagnostics: DiagnosticsPane { diagnosticsPane }

    /// The pane's marks, outlines and fps chips go to the device views (the view of the simulator it names).
    private var diagnosticsPane: DiagnosticsPane {
        if let pane = diagnosticsPaneIfBuilt { return pane }
        let pane = DiagnosticsPane(frame: .zero)
        diagnosticsPaneIfBuilt = pane
        mount(pane, as: .diagnostics, at: .diagnostics, width: Self.diagnosticsWidth)
        let grid = self.grid
        func view(_ sim: Simulator) -> SimulatorView? { grid.views.first { $0.simulator === sim } }
        pane.devices = { Engine.shared.simulators.filter { $0.state == .running } }
        pane.onMarks = { sim, boxes in view(sim)?.boxes = boxes }
        pane.onOutline = { [weak self] sim, rect in if self?.inspecting != true { view(sim)?.outlined = rect } }
        pane.onChip = { sim, text in view(sim)?.captionExtra = text ?? "" }
        pane.onSay = { [weak self] text, problem in self?.toast.show(text, problem: problem) }
        pane.onClose = { [weak self] in self?.setShowingDiagnostics(false) }
        return pane
    }

    private var devicePane: DevicePane {
        if let pane = devicePaneIfBuilt { return pane }
        let pane = DevicePane(frame: .zero)
        devicePaneIfBuilt = pane
        mount(pane, as: .device, at: .device, width: Self.deviceWidth)
        pane.targets = { [weak self, weak pane] in
            guard let self else { return [] }
            return pane?.toAll == true ? Engine.shared.simulators.filter { $0.state == .running } : (self.live.map { [$0] } ?? [])
        }
        pane.onOverridesChange = { [weak self] in self?.refreshOverrides() }
        pane.onClose = { [weak self] in self?.setShowingDevice(false) }
        return pane
    }

    private var recordingsPane: RecordingsPane {
        if let pane = recordingsPaneIfBuilt { return pane }
        let pane = RecordingsPane(frame: .zero)
        recordingsPaneIfBuilt = pane
        mount(pane, as: .recordings, at: .recordings, width: Self.recordingsWidth)
        pane.onSay = { [weak self] text, problem in self?.toast.show(text, problem: problem) }
        pane.onOpenTrace = { [weak self] file in self?.view(recording: file) }
        pane.onClose = { [weak self] in self?.setShowingRecordings(false) }
        return pane
    }

    /// A request picked in the network pane is a moment on the timeline (shown if it was not).
    private var networkPane: NetworkPane {
        if let pane = networkPaneIfBuilt { return pane }
        let pane = NetworkPane(frame: .zero)
        networkPaneIfBuilt = pane
        mount(pane, as: .network, at: .network, width: Self.networkWidth)
        pane.onSelect = { [weak self] e in
            guard let self else { return }
            if !self.showingTimeline { self.setShowingTimeline(true) }
            self.timeline.show(e.start)
        }
        pane.onRulesChange = { [weak self] count in
            self?.networkRuleCount = count
            self?.refreshOverrides()
        }
        pane.onExpectedChange = { [weak self] in self?.refreshOverrides() }
        pane.onSay = { [weak self] text, problem in self?.toast.show(text, problem: problem) }
        pane.onClose = { [weak self] in self?.setShowingNetwork(false) }
        return pane
    }

    // MARK: Putting a pane in the window

    /// Adds `view` over the stage at its place in the stack (`Layer`).
    private func place(_ view: NSView, at layer: Layer) {
        assert(Thread.isMainThread, "a pane is built on the main thread")
        view.translatesAutoresizingMaskIntoConstraints = false
        let above = layers.keys.filter { $0.rawValue > layer.rawValue }.min { $0.rawValue < $1.rawValue }.flatMap { layers[$0] }
        if let above { paneHost.addSubview(view, positioned: .below, relativeTo: above) } else { paneHost.addSubview(view) }
        layers[layer] = view
    }

    /// A pane of the right-hand slot, when it is first shown: placed, then mounted and laid out once where it
    /// waits, so that it slides in as one that was always there does.
    private func mount(_ view: NSView, as pane: RightPane, at layer: Layer, width: CGFloat) {
        place(view, at: layer)
        mount(view, as: pane, width: width)
        settle()
    }

    /// Hidden, a pane waits just off the window's right edge; shown, it slides in beside the rail.
    private func mount(_ view: NSView, as pane: RightPane, width: CGFloat) {
        view.isHidden = true
        let leading = view.leadingAnchor.constraint(equalTo: paneHost.trailingAnchor, constant: 20)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: header.bottomAnchor, constant: Design.margin),
            view.bottomAnchor.constraint(equalTo: paneHost.bottomAnchor, constant: -Design.margin),
            paneWidth(pane, view, width),
            leading,
        ])
        slots[pane] = (view, leading, width)
    }

    /// A full-stage sheet, when it is first opened: under the rail, which stays in reach over it.
    private func mount(sheet: NSView, at layer: Layer) {
        place(sheet, at: layer)
        let host: NSView = paneHost
        NSLayoutConstraint.activate([sheet.topAnchor.constraint(equalTo: host.topAnchor), sheet.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                                     sheet.leadingAnchor.constraint(equalTo: host.leadingAnchor), Self.giving(sheet.trailingAnchor.constraint(equalTo: host.trailingAnchor))])
        settle()
    }

    /// Lays out what was just added, at once and unanimated: it has its size before it is first shown, as it had
    /// when it was laid out with the window.
    private func settle() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            ctx.allowsImplicitAnimation = false
            paneHost.layoutSubtreeIfNeeded()
        }
        if let needs = window.contentView?.fittingSize.height, needs > Self.paneFloor + 0.5 {
            NSLog("Greenroom: a pane needs a window %.0f points tall, more than Workbench.paneFloor (%.0f): raise it", needs, Self.paneFloor)
        }
    }

    /// Puts `pane` in the right slot (nil: empties it, when `closing` is the one there now). The pane that leaves
    /// stops following its device, so nothing it shows keeps polling.
    func show(_ pane: RightPane?, closing: RightPane? = nil) {
        if let pane, pane != rightPane {
            switch pane {
            case .device: Reports.shared.count(.paneDevice)
            case .inspector: Reports.shared.count(.inspector)
            case .network: Reports.shared.count(.paneNetwork)
            case .tests: Reports.shared.count(.paneTests)
            case .diagnostics: Reports.shared.count(.paneDiagnostics)
            case .recordings: Reports.shared.count(.paneRecordings)
            case .agent: break
            }
        }
        if pane == nil, let closing, rightPane != closing { return }
        let old = rightPane
        if old == .agent, let pane, pane != .agent, review.session != nil {
            returnToReview = true
        } else if pane == .agent || pane == nil {
            returnToReview = false
        }
        rightPane = pane
        if old != pane, let old { activate(old, false) }
        if let pane { activate(pane, true) }
        layoutRightSlot()
        updateReviewBackPill()
    }

    private func updateReviewBackPill() {
        let show = returnToReview && rightPane != nil && rightPane != .agent && review.session != nil
        if show, reviewBackPill == nil, let host = paneHost {
            let b = GlassButton(symbol: "arrow.uturn.backward", title: "Back to Review", label: "Return to the Session panel without losing your draft", style: .well, target: self, action: #selector(showSession(_:)))
            b.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(b)
            NSLayoutConstraint.activate([
                b.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
                b.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 16),
                b.heightAnchor.constraint(equalToConstant: 28),
            ])
            reviewBackPill = b
        }
        if let pill = reviewBackPill {
            let hasDraft = !review.model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || review.model.pin != nil
            pill.title = hasDraft ? "Back to Review · draft" : "Back to Review"
            pill.isHidden = !show
        }
    }

    private func activate(_ pane: RightPane, _ on: Bool) {
        switch pane {
        case .device: if on { devicePane.follow(selected) } else { devicePaneIfBuilt?.follow(nil) }
        case .inspector:
            if on, slots[.inspector] == nil { mount(inspector.view, as: .inspector, at: .inspector, width: Self.inspectorWidth) }
            inspecting = on
            refreshGrid()   // follows the chosen simulator while open
            if !on { inspector.follow(nil) }
        case .network: if on { networkPane.follow(selected) } else { networkPaneIfBuilt?.follow(nil) }
        case .tests: if on { testsPane.setActive(true) } else { testsPaneIfBuilt?.setActive(false) }
        case .diagnostics: if on { diagnosticsPane.follow(selected) } else { diagnosticsPaneIfBuilt?.follow(nil) }
        case .recordings: if on { recordingsPane.setShown(true, folder: recordings) } else { recordingsPaneIfBuilt?.setShown(false, folder: recordings) }
        case .agent:
            if on { agentPanel?.refresh(); reloadReview() } else { review.endPin() }
        }
    }

    /// Each pane of the slot that is in the window (the others were never shown): its view, the constraint that
    /// slides it, its width.
    private var slot: [(RightPane, NSView, NSLayoutConstraint, CGFloat)] {
        slots.map { ($0.key, $0.value.view, $0.value.leading, $0.value.width) }
    }

    func setShowingRecordings(_ on: Bool) { show(on ? .recordings : nil, closing: .recordings) }

    /// A pane's width constraint, kept so a narrow window can have the pane narrower than it likes.
    private func paneWidth(_ pane: RightPane, _ view: NSView, _ width: CGFloat) -> NSLayoutConstraint {
        let c = view.widthAnchor.constraint(equalToConstant: width)
        paneWidths[pane] = c
        return c
    }

    /// The width a pane gets: the one it likes, or what the window has beside the rail when that is less. A pane
    /// never asks the window to grow.
    private func fitted(_ width: CGFloat, in host: NSView) -> CGFloat {
        min(width, max(200, host.bounds.width - railReservedWidth - Design.margin))
    }

    private func layoutRightSlot() {
        guard let host = paneHost else { return }
        let reserved = railReservedWidth
        let panes = slot
        for (p, view, _, _) in panes where p == rightPane { view.isHidden = false }
        let width = panes.first { $0.0 == rightPane }.map { fitted($0.3, in: host) } ?? 0
        if let pane = rightPane { paneWidths[pane]?.constant = width }
        Design.animate(Design.move, {
            // A constraint's animator applies its value at the display's next tick: with the screen locked (a check
            // drawing its pictures off screen) there is none, and the pane stayed off the window's edge.
            let still = Design.stillForChecks
            for (p, _, leading, _) in panes { (still ? leading : leading.animator()).constant = p == self.rightPane ? -(width + reserved) : 20 }
            (still ? self.gridTrailing : self.gridTrailing.animator()).constant = width > 0 ? -(width + reserved + Design.margin) : -reserved
            host.layoutSubtreeIfNeeded()
        }, done: {
            for (p, view, _, w) in self.slot where p != self.rightPane {
                view.isHidden = true
                self.paneWidths[p]?.constant = w
            }
        })
        updateChrome()
    }

    private func syncRightSlotLayout() {
        guard let host = paneHost else { return }
        let reserved = railReservedWidth
        if let pane = rightPane, let (_, _, leading, w) = slot.first(where: { $0.0 == pane }) {
            let width = fitted(w, in: host)
            paneWidths[pane]?.constant = width
            leading.constant = -(width + reserved)
            gridTrailing.constant = -(width + reserved + Design.margin)
        } else {
            gridTrailing.constant = -reserved
        }
    }

    private func fitRightSlot() {
        guard let pane = rightPane, let host = paneHost, let (_, _, leading, w) = slot.first(where: { $0.0 == pane }) else { return }
        let reserved = railReservedWidth
        let width = fitted(w, in: host)
        paneWidths[pane]?.constant = width
        leading.constant = -(width + reserved)
        gridTrailing.constant = -(width + reserved + Design.margin)
    }

    @objc func toggleBottomDock(_ sender: Any?) {
        setBottomDock(!showingBottomDock)
    }

    func setBottomDock(_ on: Bool, tab: BottomDock.Tab? = nil) {
        if let tab { bottomDock.select(tab) }
        showingBottomDock = on
        if on {
            bottomDock.isHidden = false
            logPanel.follow(bottomDock.activeTab == .log ? selected : nil)
            timeline.follow(bottomDock.activeTab == .timeline ? selected : nil)
            timeline.setShown(bottomDock.activeTab == .timeline)
        } else {
            logPanel.follow(nil)
            timeline.follow(nil)
            timeline.setShown(false)
        }
        Design.animate(Design.move, { self.bottomDockHeight.animator().constant = on ? self.bottomDockSavedHeight : 0 },
                       done: { if !self.showingBottomDock { self.bottomDock.isHidden = true } })
        window.toolbar?.validateVisibleItems()
        updateChrome()
    }

    /// The timeline docks along the bottom, inside the unified BottomDock.
    func setShowingTimeline(_ on: Bool) {
        if on { Reports.shared.count(.timeline) }
        if on {
            setBottomDock(true, tab: .timeline)
        } else if showingTimeline {
            setBottomDock(false)
        }
    }

    var network: NetworkPane { networkPane }
    var timelineDock: TimelineDock { timeline }
    var recordingsView: RecordingsPane { recordingsPane }

    /// The playhead dragged to a moment, as a person would (for scripted checks).
    func debugScrub(to time: Date) { timeline.show(time); timeline.onScrub?(time) }

    /// A moment picked on the timeline, as a request in the network pane (shown if it was not); the other way round
    /// is wired where the network pane is built.
    private func linkPanes() {
        timeline.onScrub = { [weak self] t in
            guard let self else { return }
            if !self.showingNetwork { self.setShowingNetwork(true) }
            self.networkPane.reveal(at: t)
            self.bottomDock.setTimelineLive(false)
        }
        timeline.onSave = { [weak self] in self?.saveRecordingAndShow(nil) }
        timeline.onClose = { [weak self] in self?.setBottomDock(false) }
        logPanel.onErrorCount = { [weak self] count in
            self?.logErrorCount = count
            self?.bottomDock.setLogErrorCount(count)
            self?.refreshOverrides()
        }
        bottomDock.onClose = { [weak self] in self?.setBottomDock(false) }
        bottomDock.onResizeDelta = { [weak self] delta in
            guard let self, self.showingBottomDock else { return }
            let next = min(max(self.bottomDockSavedHeight + delta, 140), 420)
            self.bottomDockSavedHeight = next
            self.bottomDockHeight.constant = next
        }
        bottomDock.onTabChange = { [weak self] tab in
            guard let self, self.showingBottomDock else { return }
            self.logPanel.follow(tab == .log ? self.selected : nil)
            self.timeline.follow(tab == .timeline ? self.selected : nil)
            self.timeline.setShown(tab == .timeline)
            self.bottomDock.setTimelineLive(self.timeline.isLive)
            self.updateChrome()
        }
        bottomDock.onHighlightDiff = { [weak self] item in
            guard let self else { return }
            for v in self.grid.views { v.outlined = nil }
            guard let item, let target = item.simulator ?? self.selected else { return }
            self.grid.view(for: target)?.outlined = item.rect
        }
    }

    private func updateHeaderInset() {
        let collapsed = splitController?.splitViewItems.first?.isCollapsed ?? false
        headerBar?.edgeInsets = NSEdgeInsets(top: 0, left: collapsed ? 76 : 8, bottom: 0, right: 8)
    }

    private static let sidebarHiddenKey = "sidebarHidden"
    private static let sidebarWidthKey = "sidebarWidthV2"

    /// Shows the sidebar if it is folded away.
    func showLibrary() {
        guard let item = splitController.splitViewItems.first, item.isCollapsed else { return }
        item.animator().isCollapsed = false
        UserDefaults.standard.set(false, forKey: Self.sidebarHiddenKey)
        updateHeaderInset()
    }

    @objc func addRepository(_ sender: Any?) { sessions.chooseRepository() }

    @objc func toggleLibrary(_ sender: Any?) {
        guard let item = splitController.splitViewItems.first else { return }
        let hide = !item.isCollapsed
        item.animator().isCollapsed = hide
        UserDefaults.standard.set(hide, forKey: Self.sidebarHiddenKey)   // remembered: the next window opens the same way
        updateHeaderInset()
    }

    @objc private func showOne(_ sender: Any?) { setSideBySide(false) }
    @objc private func showAll(_ sender: Any?) { if comparing { setComparing(false) }; setSideBySide(true) }
    @objc func shake(_ sender: Any?) { targets.forEach { $0.send("sensor shake") }; scheduleCompare() }

    @objc private func showAppMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for sim in Engine.shared.simulators {
            let item = menu.addItem(withTitle: sim.name + (sim.isAlive ? "" : " (ended)"), action: #selector(pickSimulator(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = sim
            item.state = sim === selected ? .on : .off
        }
        if !Engine.shared.simulators.isEmpty { menu.addItem(.separator()) }
        let open = menu.addItem(withTitle: "Open APK…", action: Selector(("openDocument:")), keyEquivalent: "")
        open.target = nil
        if selected != nil {
            menu.addItem(withTitle: "Restart App", action: #selector(restart(_:)), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Close Simulator", action: #selector(closeSelected(_:)), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(DevHooks.shared.submenuItem(for: selected))   // Developer ▸ (DevHooks.swift)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func pickSimulator(_ sender: NSMenuItem) {
        if let sim = sender.representedObject as? Simulator { select(sim) }
    }

    /// Applies a stored skin (or removes the skin when nil/empty) to the given simulators.
    func applySkin(_ skin: String?, to sims: [Simulator]) {
        let name = skin?.trimmingCharacters(in: .whitespaces)
        let off = name == nil || name!.isEmpty || name == "off"
        let cmd = off ? "skin off" : "skin \(name!)"
        let done = off ? "Removed skin" : "Skin: \(name!)"
        run(cmd, done, on: sims)
    }

    @objc private func pickSkin(_ sender: NSMenuItem) {
        applySkin(sender.representedObject as? String, to: targets)
    }

    @objc private func addSkinFromMenu(_ sender: Any?) {
        LaunchSettings.chooseAndAddSkin(for: window) { [weak self] name in
            guard let self, let name else { return }
            self.applySkin(name, to: self.targets)
        }
    }

    @objc private func showDeviceMenu(_ sender: NSButton) {
        if LaunchSettings.cachedSkins.isEmpty { LaunchSettings.loadSkins() }
        let menu = NSMenu()
        for d in Self.devices {
            let m = menu.addItem(withTitle: Self.title(d), action: #selector(device(_:)), keyEquivalent: "")
            m.target = self
            m.representedObject = d
        }
        menu.addItem(.separator())
        let skinItem = NSMenuItem(title: "Skin", action: nil, keyEquivalent: "")
        let skinMenu = NSMenu()
        let currentSkin = live?.activeSkin
        let none = skinMenu.addItem(withTitle: "None", action: #selector(pickSkin(_:)), keyEquivalent: "")
        none.target = self
        none.representedObject = nil
        none.state = currentSkin == nil ? .on : .off
        let skins = LaunchSettings.cachedSkins
        if !skins.isEmpty {
            skinMenu.addItem(.separator())
            for s in skins {
                let m = skinMenu.addItem(withTitle: s.label, action: #selector(pickSkin(_:)), keyEquivalent: "")
                m.target = self
                m.representedObject = s.name
                m.state = currentSkin == s.name ? .on : .off
            }
        }
        skinMenu.addItem(.separator())
        let addSkin = skinMenu.addItem(withTitle: "Add Skin…", action: #selector(addSkinFromMenu(_:)), keyEquivalent: "")
        addSkin.target = self
        skinItem.submenu = skinMenu
        menu.addItem(skinItem)
        menu.addItem(.separator())
        let again = NSMenuItem(title: "Open Beside As", action: nil, keyEquivalent: "")
        again.submenu = NSMenu()
        for d in Self.devices {
            let m = again.submenu!.addItem(withTitle: Self.title(d), action: #selector(openBeside(_:)), keyEquivalent: "")
            m.target = self
            m.representedObject = d
        }
        menu.addItem(again)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    // MARK: Sidebar

    /// Group headers start in line with the session cards' left edge, not against the sidebar's.
    private static let headerInset: CGFloat = 10

    private func sidebarController() -> NSViewController {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        let menu = NSMenu()
        menu.addItem(withTitle: "Close Simulator", action: #selector(closeClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Mark as Reviewed", action: #selector(markReviewedClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Reopen", action: #selector(reopenClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open the Agent's App", action: #selector(openAgentClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Remove from Sidebar", action: #selector(removeSessionClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Remove Repository from Sessions", action: #selector(removeRepositoryClicked), keyEquivalent: "").target = self
        menu.delegate = self
        // Walk Again, Stop Walking, ... (Evidence.swift), tagged: they act on a session's row and are hidden on others.
        sessions.evidence.menuItems().forEach { $0.tag = 78; menu.addItem($0) }
        table.menu = menu
        table.registerForDraggedTypes([.fileURL])   // a folder dropped here is a repository to add

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        status.font = .systemFont(ofSize: 11)
        status.textColor = .tertiaryLabelColor
        status.alignment = .left
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 4

        let view = NSView()
        for v in [scroll, status] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -8),
            status.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            status.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
        let controller = NSViewController()
        controller.view = view
        return controller
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    /// Cards are measured at the sidebar's width, so a resize re-measures them.
    func tableViewColumnDidResize(_ notification: Notification) {
        guard !rows.isEmpty else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            table.noteHeightOfRows(withIndexesChanged: IndexSet(rows.indices))
        }
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { return true }
        if case .attentionHeader = rows[row] { return true }
        if case .sessionsHeader = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        switch rows[row] {
        case .simulator, .session, .main, .claudeOffer, .claudeTitles, .pull, .suggestion, .addSession, .repository: return true
        default: return false
        }
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard !SessionsController.folders(in: info).isEmpty else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)   // the whole sidebar takes it
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let folders = SessionsController.folders(in: info)
        sessions.addRepositories(folders)
        return !folders.isEmpty
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { return 22 }
        if case .attentionHeader = rows[row] { return 24 }
        if case .repository = rows[row] { return 30 }
        if case .sessionsHeader = rows[row] { return 24 }
        if case .suggestion = rows[row] { return 38 }
        if case .addSession = rows[row] { return 34 }
        if case .session(let s) = rows[row] {
            return sessions.groupByRepository ? sessions.rowHeight(for: s, width: tableView.rect(ofColumn: 0).width) : sessions.attentionHeight(for: s)
        }
        if case .main = rows[row] { return 44 }
        if case .pull = rows[row] { return 54 }
        if case .claudeOffer = rows[row] { return 38 }
        return 36
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title):
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let inset = NSStackView(views: [label])
            inset.edgeInsets = NSEdgeInsets(top: 0, left: Self.headerInset, bottom: 0, right: 6)
            return inset
        case .attentionHeader(let group, let count):
            return SessionsController.attentionHeader(group, count: count, inset: Self.headerInset, collapsed: group == .completed ? sessions.completedCollapsed : nil)
        case .sessionsHeader(let title, let ws, let hidden), .repository(let title, let ws, let hidden):
            var asRow = false
            if case .repository = rows[row] { asRow = true }
            let label = NSTextField(labelWithString: title)
            label.font = asRow ? .systemFont(ofSize: 12, weight: .medium) : .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = asRow ? Design.ink.withAlphaComponent(0.85) : .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let add = ClosureButton(symbol: "plus", tip: "Add a session from \(ws.lastPathComponent), and the repository's settings") {}
            add.handler = { [weak self, weak add] in
                guard let self, let add else { return }
                self.sessions.addMenu(for: ws).popUp(positioning: nil, at: NSPoint(x: 0, y: add.bounds.height + 2), in: add)
            }
            add.contentTintColor = .secondaryLabelColor
            var views: [NSView] = [label]
            if asRow {
                let icon = NSImageView(image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil) ?? NSImage())
                icon.contentTintColor = .tertiaryLabelColor
                icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
                icon.setContentHuggingPriority(.required, for: .horizontal)
                views.insert(icon, at: 0)
                if hidden > 0 {
                    let more = NSTextField(labelWithString: "\(hidden) more")
                    more.font = .systemFont(ofSize: 10)
                    more.textColor = .tertiaryLabelColor
                    more.toolTip = "\(hidden) worktree\(hidden == 1 ? "" : "s") not in the sidebar: the + menu has \(hidden == 1 ? "it" : "them")"
                    more.setContentHuggingPriority(.required, for: .horizontal)
                    views.append(more)
                }
                let spacer = NSView()
                spacer.setContentHuggingPriority(.init(1), for: .horizontal)
                views.append(spacer)
            }
            if sessions.scanningWorkspaces.contains(ws.path) {
                let spin = NSProgressIndicator()
                spin.style = .spinning
                spin.controlSize = .mini
                spin.isIndeterminate = true
                spin.startAnimation(nil)
                spin.setContentHuggingPriority(.required, for: .horizontal)
                let stop = ClosureButton(symbol: "stop.circle", tip: "Stop local APK search for \(ws.lastPathComponent)") { [weak self] in
                    self?.sessions.stopLocalSearch(for: ws)
                }
                stop.contentTintColor = .secondaryLabelColor
                views.append(spin)
                views.append(stop)
            }
            let repoApps = sessions.apps(for: ws)
            if repoApps.count > 1, let active = sessions.selectedApp(for: ws) {
                let pill = ClosureButton(title: "\(active.displayName) ▾", tip: "Switch Android app in \(ws.lastPathComponent) (\(repoApps.count) apps)") {}
                pill.font = .systemFont(ofSize: 10, weight: .medium)
                pill.contentTintColor = Design.accent
                pill.wantsLayer = true
                pill.layer?.cornerRadius = 5
                pill.layer?.backgroundColor = Design.accent.withAlphaComponent(0.14).cgColor
                pill.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
                pill.handler = { [weak self, weak pill] in
                    guard let self, let pill else { return }
                    self.sessions.appMenu(for: ws).popUp(positioning: nil, at: NSPoint(x: 0, y: pill.bounds.height + 2), in: pill)
                }
                views.append(pill)
            }
            views.append(add)
            let stack = NSStackView(views: views)
            stack.spacing = 4
            stack.edgeInsets = NSEdgeInsets(top: 0, left: Self.headerInset, bottom: 0, right: 6)
            return stack
        case .addSession(_, let hidden):
            return cell(symbol: "plus.circle", tint: .controlAccentColor, title: "Add a session",
                        detail: hidden == 0 ? "No worktrees yet" : "\(hidden) worktree\(hidden == 1 ? "" : "s") to choose from")
        case .suggestion(let s):
            return sessions.suggestionCell(for: s)
        case .session(let session):
            return sessions.groupByRepository ? sessions.cell(for: session) : sessions.attentionCell(for: session, sessions.attention(of: session))
        case .main(let m):
            return sessions.mainCell(m)
        case .claudeOffer(let offer):
            return ClaudeUI.offerCell(offer)
        case .claudeTitles:
            return ClaudeUI.titlesPromptCell { [weak self] in
                UserDefaults.standard.set(true, forKey: ClaudeUI.titlesPromptHiddenKey)
                self?.reload()
            }
        case .pull(let pull):
            return sessions.pullCell(pull)
        case .simulator(let sim):
            let kind = sim.options.firstIndex(of: "--device").flatMap { i in i + 1 < sim.options.count ? Self.title(sim.options[i + 1]) : nil } ?? "Phone"
            var detail: String
            let symbol: String
            switch sim.state {
            case .starting: detail = "\(kind) · Starting…"; symbol = "circle.dotted"
            case .restarting: detail = "\(kind) · Restarting…"; symbol = "circle.dotted"
            case .running:
                // Where an agent says it stands, when it said so; the size in pixels told no two of them apart.
                detail = "\(kind) · \(sim.status ?? "Running")"
                symbol = "play.circle.fill"
            case .ended(let code): detail = code == 0 ? "\(kind) · Quit" : "\(kind) · Ended (exit \(code))"; symbol = "stop.circle"
            }
            if sim.audio == .mute || sim.audio == .off { detail += sim.audio == .off ? " · Audio off" : " · Muted" }
            let title = sim.effectiveLabel
            let rowView = cell(symbol: symbol, tint: sim.state == .running ? .systemGreen : .secondaryLabelColor, title: title, detail: detail)
            rowView.toolTip = (sim.apk.path as NSString).abbreviatingWithTildeInPath
            return rowView
        case .recent(let url):
            // Words are cut at their end (a pull request's title, a branch); only a folder's path at its head.
            let label = recentLabel(for: url)
            let rowView = cell(symbol: label.symbol, tint: .secondaryLabelColor, title: label.title, detail: label.detail,
                               titleBreak: label.detailIsPath ? .byTruncatingMiddle : .byTruncatingTail,
                               detailBreak: label.detailIsPath ? .byTruncatingHead : .byTruncatingTail, iconWidth: 20)
            let path = (url.path as NSString).abbreviatingWithTildeInPath
            rowView.toolTip = label.detailIsPath ? path : label.title + "\n" + label.detail + "\n" + path
            return rowView
        }
    }

    private func cell(symbol: String, tint: NSColor, title: String, detail: String,
                      titleBreak: NSLineBreakMode = .byTruncatingMiddle, detailBreak: NSLineBreakMode = .byTruncatingHead, iconWidth: CGFloat? = nil) -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = tint
        icon.setContentHuggingPriority(.required, for: .horizontal)
        // Rows whose icons differ in width (a pull request's, a hammer, a box) still begin their words in one line.
        if let iconWidth { icon.widthAnchor.constraint(equalToConstant: iconWidth).isActive = true }
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13)
        name.lineBreakMode = titleBreak
        let sub = NSTextField(labelWithString: detail)
        sub.font = .systemFont(ofSize: 10)
        sub.textColor = .secondaryLabelColor
        sub.lineBreakMode = detailBreak
        let text = NSStackView(views: [name, sub])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        let stack = NSStackView(views: [icon, text])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)
        return stack
    }

    @objc private func rowClicked() {
        let row = table.clickedRow
        guard row >= 0, row < rows.count else { return }
        // Read once: what a click does can work the rows out again at once, and this index is then another row's.
        let clicked = rows[row]
        if case .attentionHeader(.completed, _) = clicked { sessions.completedCollapsed.toggle() }
        if case .simulator(let sim) = clicked { select(sim) }
        if case .session(let session) = clicked { sessions.activate(session) }
        if case .main(let m) = clicked { sessions.openMain(m.workspace) }
        if case .suggestion(let s) = clicked { sessions.show(s) }
        if case .addSession(let ws, _) = clicked, let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) {
            sessions.addMenu(for: ws).popUp(positioning: nil, at: NSPoint(x: 8, y: view.bounds.height), in: view)
        }
        if case .repository(_, let ws, _) = clicked, let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) {
            sessions.addMenu(for: ws).popUp(positioning: nil, at: NSPoint(x: 8, y: view.bounds.height), in: view)
        }
        if case .claudeOffer(let offer) = clicked { sessions.addRepositories([offer.repository]) }
        if case .claudeTitles = clicked { ClaudeSessions.shared.enabled = true; reload() }   // the titles arrive with the read
        if case .pull(let pull) = clicked { sessions.openPull(pull) }
        if case .recent(let url) = clicked { open(url) }
    }

    /// The row's context menu: a session's row gets Build, Build with and the log in front (SessionsController).
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items.filter { $0.tag == 77 }.forEach { menu.removeItem($0) }
        let row = table.clickedRow
        let fixed: [Selector] = [#selector(closeClicked), #selector(markReviewedClicked), #selector(reopenClicked), #selector(openAgentClicked),
                                 #selector(removeSessionClicked), #selector(removeRepositoryClicked)]
        // Below the last row nothing is clicked: none of them would do anything (they showed what the last row left).
        guard row >= 0, row < rows.count else {
            for item in menu.items where item.action.map(fixed.contains) == true || item.tag == 78 { item.isHidden = true }
            return
        }
        var isSession = false
        if case .session = rows[row] { isSession = true }
        // A row with nothing for them (Recent, a group's header, a repository) showed all fifteen, greyed out.
        for item in menu.items where item.tag == 78 { item.isHidden = !isSession }
        // Each shown only on a row its action does something for: on a Recent, Review or Running row they did nothing.
        let clicked = rows[row]
        func shown(_ action: Selector) -> Bool {
            switch clicked {
            case .session: return true
            case .simulator, .pull: return action == #selector(closeClicked)
            case .main: return action == #selector(closeClicked) || action == #selector(removeRepositoryClicked)
            case .suggestion: return action == #selector(removeSessionClicked)
            case .sessionsHeader, .repository, .addSession: return action == #selector(removeRepositoryClicked)
            default: return false
            }
        }
        for item in menu.items where item.action.map(fixed.contains) == true { item.isHidden = !shown(item.action!) }
        if let open = menu.items.first(where: { $0.action == #selector(openAgentClicked) }) {
            if case .session(let s) = rows[row], let agent = s.displayAgent ?? s.agent { open.title = "Open in \(agent.appName)" } else { open.title = "Open the Agent's App" }
        }
        // "Mark as Reviewed": only on a session that is ready for review.
        for item in menu.items where item.action == #selector(markReviewedClicked) {
            if case .session(let s) = rows[row], sessions.attention(of: s).group == .ready { item.isHidden = false } else { item.isHidden = true }
        }
        // "Reopen": only on a session whose pull request merged (wherever it is filed: work under way shows it as working).
        for item in menu.items where item.action == #selector(reopenClicked) {
            if case .session(let s) = rows[row], sessions.isCompleted(s) { item.isHidden = false } else { item.isHidden = true }
        }
        var items: [NSMenuItem] = []
        if case .session(let session) = rows[row] { items = sessions.buildMenuItems(for: session) + [.separator()] }
        else if case .pull(let pull) = rows[row] { items = sessions.pullMenuItems(for: pull) + [.separator()] }
        else if case .main(let m) = rows[row] { items = sessions.mainMenuItems(m) + [.separator()] }
        else { return }
        for (i, item) in items.enumerated() { item.tag = 77; menu.insertItem(item, at: i) }
    }

    // MARK: The sidebar's context menu, for a check

    /// The first sidebar row of a kind: `session`, `main`, `recent`, `repository`, `header` (a group's), for a check.
    func sidebarRow(_ kind: String) -> Int? {
        rows.firstIndex { row in
            switch (kind, row) {
            case ("session", .session), ("main", .main), ("recent", .recent), ("repository", .repository), ("header", .attentionHeader): return true
            default: return false
            }
        }
    }

    /// For a check: right-clicks the sidebar at a row (nil: in the empty space under the last), as the person does,
    /// and while the menu is open writes a picture of it over the window to `file`; then closes it. Answers the items
    /// the menu showed, a separator as "—". A menu is a window of its own that `captureWindow` does not see. Nil: the
    /// rows fill the sidebar, so there is no space under them to click (a small screen's window).
    func photographSidebarMenu(at row: Int?, to file: URL) -> [String]? {
        guard let menu = table.menu, !rows.isEmpty else { return [] }
        if let row { table.scrollRowToVisible(row) }
        let point: NSPoint
        if let row, row < rows.count {
            let r = table.rect(ofRow: row)
            point = NSPoint(x: r.minX + 60, y: r.midY)
        } else {
            let last = table.rect(ofRow: rows.count - 1)
            point = NSPoint(x: last.minX + 60, y: min(last.maxY + 30, table.visibleRect.maxY - 4))
            guard table.row(at: point) < 0, point.y > last.maxY else { return nil }
        }
        let inWindow = table.convert(point, to: nil)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: inWindow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return [] }
        final class Seen { var titles: [String] = [] }
        let seen = Seen()
        // The menu is tracked in a loop of its own, inside rightMouseDown: a timer of the common modes runs there.
        let timer = Timer(timeInterval: 0.8, repeats: false) { [weak self] _ in
            seen.titles = menu.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "—" : $0.title }
            self?.photographMenuWindow(to: file)
            menu.cancelTracking()
        }
        RunLoop.main.add(timer, forMode: .common)
        table.rightMouseDown(with: event)
        timer.invalidate()
        return seen.titles
    }

    /// The window and the menu open over it, as one picture: each is captured as a window of this app (never the
    /// screen, which holds the person's other windows), and laid where it is on screen.
    private func photographMenuWindow(to file: URL) {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let capture = unsafeBitCast(sym, to: Capture.self)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
        func bounds(_ info: [String: Any]) -> CGRect? { (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
        guard let main = mine.first(where: { ($0[kCGWindowNumber as String] as? Int) == window.windowNumber }), let mainBounds = bounds(main),
              let menuInfo = mine.filter({ ($0[kCGWindowLayer as String] as? Int ?? 0) > 0 }).max(by: { ($0[kCGWindowLayer as String] as? Int ?? 0) < ($1[kCGWindowLayer as String] as? Int ?? 0) }),
              let menuBounds = bounds(menuInfo), let menuNumber = menuInfo[kCGWindowNumber as String] as? Int,
              let back = capture(.null, 8, UInt32(window.windowNumber), 9)?.takeRetainedValue(),
              let front = capture(.null, 8, UInt32(menuNumber), 9)?.takeRetainedValue() else { return }
        let scale = CGFloat(back.width) / max(mainBounds.width, 1)
        let all = mainBounds.union(menuBounds)
        guard let ctx = CGContext(data: nil, width: Int(all.width * scale), height: Int(all.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        // Screen bounds run down from the top; the picture's lines run up from the bottom.
        func place(_ b: CGRect) -> CGRect { CGRect(x: (b.minX - all.minX) * scale, y: (all.maxY - b.maxY) * scale, width: b.width * scale, height: b.height * scale) }
        ctx.draw(back, in: place(mainBounds))
        ctx.draw(front, in: place(menuBounds))
        guard let image = ctx.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
    }

    @objc private func closeClicked() {
        let row = table.clickedRow
        guard row >= 0, row < rows.count else { return }
        // Read once: closing a simulator works the rows out again at once (Engine.close > reload), so this index is
        // then another row's, or past the end when the closed one was last (a crash, reported from 0.15.0).
        let clicked = rows[row]
        if case .simulator(let sim) = clicked { Engine.shared.close(sim) }
        if case .session(let session) = clicked { sessions.closeSimulator(of: session) }
        if case .main(let m) = clicked { sessions.closeMain(m.workspace) }
        if case .pull(let pull) = clicked { sessions.closePullSimulator(pull) }
    }

    @objc private func openAgentClicked() {
        let row = table.clickedRow
        guard row >= 0, row < rows.count, case .session(let session) = rows[row] else { return }
        ClaudeSessions.open(session.displayAgent ?? session.agent, in: session.worktree) { [weak self] why in self?.toast.show(why, problem: true) }
    }

    /// The session row under the pointer when the sidebar's context menu opened.
    var clickedSession: Session? {
        let row = table.clickedRow
        guard row >= 0, row < rows.count, case .session(let s) = rows[row] else { return nil }
        return s
    }

    @objc private func markReviewedClicked() {
        if let s = clickedSession { sessions.markReviewed(s) }
    }

    @objc private func reopenClicked() {
        if let s = clickedSession { sessions.reopen(s) }
    }

    /// Window > Next Session That Needs You (⌘'): the next one that is ready for review or needs the person.
    @objc func nextNeedingYou(_ sender: Any?) { sessions.goToNextNeedingAttention() }

    /// Window > Group Sessions by Repository: the sidebar as it was, a repository's worktrees under its name.
    @objc func toggleGroupByRepository(_ sender: Any?) { sessions.groupByRepository.toggle() }

    /// The top bar's counts, as the chip shows them (for a check).
    var attentionText: String? { attentionChip.text }
    /// The top bar's proposed scripts, as the chip says them (for a check).
    var scriptsText: String? { scriptsChip.window == nil ? nil : scriptsChip.text }
    /// The sidebar's rows in a few words each (for a check): a group's header as "# Title n", a session by its title.
    var sidebarOutline: [String] {
        // The sessions' part of the sidebar: what is suggested, to review, running loose or recent comes after it,
        // and under those the completed sessions, which are the sessions' again.
        let own = rows.prefix { row in
            if case .header(let t) = row { return !["Suggested", "Review", "Running", "Recent"].contains(t) }
            if case .attentionHeader(.completed, _) = row { return false }
            return true
        }
        let done = rows.firstIndex { if case .attentionHeader(.completed, _) = $0 { return true }; return false }.map { rows[$0...] } ?? []
        return (own + done).compactMap { row in
            switch row {
            case .attentionHeader(let g, let n): return "# \(g.sectionName) \(n)"
            case .sessionsHeader(let t, _, _): return "## \(t)"
            case .repository(let t, _, _): return "repo \(t)"
            case .header(let t): return "# \(t)"
            case .session(let s): return s.title
            case .main(let m): return "main \(m.name)"
            default: return nil
            }
        }
    }

    @objc private func removeSessionClicked() {
        let row = table.clickedRow
        guard row >= 0, row < rows.count else { return }
        if case .session(let s) = rows[row] { sessions.remove(s) }
        if case .suggestion(let s) = rows[row] { sessions.dismiss(s) }
    }

    @objc private func removeRepositoryClicked() {
        let row = table.clickedRow
        guard row >= 0, row < rows.count else { return }
        if case .main(let m) = rows[row] { sessions.removeWorkspace(at: m.workspace); return }
        if case .sessionsHeader(_, let ws, _) = rows[row] { sessions.removeWorkspace(at: ws); return }
        if case .repository(_, let ws, _) = rows[row] { sessions.removeWorkspace(at: ws); return }
        if case .addSession(let ws, _) = rows[row] { sessions.removeWorkspace(at: ws); return }
        guard case .session(let session) = rows[row] else { return }
        sessions.removeWorkspace(containing: session)
    }

    // MARK: Toolbar and its commands

    private struct Tool {
        let id: String, label: String, symbol: String, command: Selector
    }

    private static let tools: [Tool] = [
        Tool(id: "back", label: "Back", symbol: "chevron.backward", command: #selector(back(_:))),
        Tool(id: "home", label: "Home", symbol: "house", command: #selector(home(_:))),
        Tool(id: "rotate", label: "Rotate", symbol: "rotate.right", command: #selector(rotate(_:))),
        Tool(id: "appearance", label: "Light or Dark", symbol: "circle.lefthalf.filled", command: #selector(appearance(_:))),
        Tool(id: "shot", label: "Screenshot", symbol: "camera", command: #selector(screenshot(_:))),
        Tool(id: "restart", label: "Restart App", symbol: "arrow.clockwise", command: #selector(restart(_:))),
        Tool(id: "close", label: "Close Simulator", symbol: "xmark.circle", command: #selector(closeSelected(_:))),
        Tool(id: "grid", label: "Side by Side", symbol: "rectangle.split.2x1", command: #selector(toggleSideBySide(_:))),
        Tool(id: "mirror", label: "Mirror Input", symbol: "arrow.triangle.branch", command: #selector(toggleMirror(_:))),
        Tool(id: "compare", label: "Compare", symbol: "plusminus.circle", command: #selector(toggleCompare(_:))),
        Tool(id: "agent", label: "Agent", symbol: "sparkles", command: #selector(showAgent(_:))),
        Tool(id: "inspect", label: "Inspector", symbol: "scope", command: #selector(toggleInspector(_:))),
        Tool(id: "record", label: "Record", symbol: "record.circle", command: #selector(toggleRecording(_:))),
        Tool(id: "log", label: "Log", symbol: "text.alignleft", command: #selector(toggleLog(_:))),
    ]
    private static let devices = ["phone", "foldable", "pixel-10-pro-fold", "watch", "tablet", "desktop", "tv"]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ["back", "rotate", "appearance", "device", "flex", "grid", "mirror", "compare", "flex", "agent", "record", "shot", "log", "inspect"].map {
            $0 == "flex" ? .flexibleSpace : NSToolbarItem.Identifier($0)
        }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + ["home", "restart", "close"].map { NSToolbarItem.Identifier($0) }   // also in the Device menu
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id.rawValue == "device" {
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "Device"
            item.toolTip = "Switch the device while the app runs"
            item.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: "Device")
            let menu = NSMenu()
            for d in Self.devices {
                let m = menu.addItem(withTitle: Self.title(d), action: #selector(device(_:)), keyEquivalent: "")
                m.target = self
                m.representedObject = d
            }
            menu.addItem(.separator())
            let again = NSMenuItem(title: "Open Beside As", action: nil, keyEquivalent: "")
            again.submenu = NSMenu()
            for d in Self.devices {
                let m = again.submenu!.addItem(withTitle: Self.title(d), action: #selector(openBeside(_:)), keyEquivalent: "")
                m.target = self
                m.representedObject = d
            }
            menu.addItem(again)
            item.menu = menu
            return item
        }
        guard let tool = Self.tools.first(where: { $0.id == id.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        if tool.id == "agent" {
            let button = NSButton(image: NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.label) ?? NSImage(),
                                  target: self, action: tool.command)
            button.bezelStyle = .toolbar
            item.view = button
            item.label = tool.label
            item.toolTip = "Connect an agent"
            return item
        }
        item.label = tool.label
        item.toolTip = tool.label
        item.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.label)
        item.isBordered = true
        item.target = self
        item.action = tool.command
        return item
    }

    @objc func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier.rawValue {
        case "grid":
            item.image = Self.toggleImage("rectangle.split.2x1", on: sideBySide, label: item.label)
            item.toolTip = sideBySide ? "Side by Side: every simulator is shown" : "Side by Side: show every simulator at once"
            return Engine.shared.simulators.count > 1 || sideBySide
        case "mirror":
            item.image = Self.toggleImage("arrow.triangle.branch", on: mirror, label: item.label)
            item.toolTip = mirror ? "Mirror Input: on. Touches, keys and toolbar commands go to every simulator" : "Mirror Input: send touches and keys to every simulator"
            return Engine.shared.simulators.count > 1 || mirror
        case "compare":
            item.image = Self.toggleImage("plusminus.circle", on: comparing, label: item.label)
            item.toolTip = comparing ? "Compare: differences from the chosen simulator are marked" : "Compare: mark what differs between the simulators"
            return Engine.shared.simulators.count > 1 || comparing
        case "record":
            item.image = isRecording ? NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: item.label)?
                .withSymbolConfiguration(.init(paletteColors: [.systemRed])) : NSImage(systemSymbolName: "record.circle", accessibilityDescription: item.label)
            item.toolTip = isRecording ? "Recording: File > Save Recording keeps the last minutes" : "Record input, log, network and screen for replay"
            return live != nil
        case "log":
            item.image = Self.toggleImage("text.alignleft", on: showingLog, label: item.label)
            return true
        case "inspect":
            item.image = Self.toggleImage("scope", on: inspecting, label: item.label)
            item.toolTip = inspecting ? "Inspector: clicks on the chosen simulator pick nodes" : "Inspector: see the nodes on screen"
            return true
        case "agent":
            (item.view as? NSButton)?.image = Self.toggleImage("sparkles", on: agentActivity.client != nil, label: item.label)
            item.toolTip = agentActivity.client.map { "\($0) is connected" } ?? "Connect an agent"
            return true
        case "close": return selected != nil
        default: return live != nil
        }
    }

    /// A toolbar symbol, in the accent colour while its switch is on.
    private static func toggleImage(_ symbol: String, on: Bool, label: String) -> NSImage? {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return on ? image?.withSymbolConfiguration(.init(paletteColors: [.controlAccentColor])) : image
    }

    static func title(_ device: String) -> String {
        switch device {
        case "tv": return "TV"
        case "pixel-10-pro-fold": return "Pixel 10 Pro Fold"
        default: return device.capitalized
        }
    }

    private var live: Simulator? { selected?.state == .running ? selected : nil }

    /// The simulators a toolbar command goes to: the chosen one, or every running one while input is mirrored.
    private var targets: [Simulator] {
        mirror ? Engine.shared.simulators.filter { $0.state == .running && Self.isInFront($0) } : (live.map { [$0] } ?? [])
    }

    /// Whether a simulator's app is on its device's screen: any is, but an app of a device several share (SharedDevice)
    /// that is behind another or under the home screen.
    static func isInFront(_ sim: Simulator) -> Bool {
        SharedDevice.of(sim).map { $0.front?.simulator === sim } ?? true
    }

    // MARK: Log and recordings

    @objc func toggleLog(_ sender: Any?) { setShowingLog(!showingLog) }

    func setShowingLog(_ on: Bool) {
        if on { Reports.shared.count(.log) }
        if on {
            setBottomDock(true, tab: .log)
        } else if showingLog {
            setBottomDock(false)
        }
    }

    /// The log lines shown (for scripted checks).
    var logLines: [String] { logPanel.shown }

    var isRecording: Bool { selected.map { recording.contains(ObjectIdentifier($0)) } ?? false }

    /// The flight recorder for the chosen simulator: input, log, network, database and screen for the last while,
    /// kept in the engine until saved. Recording takes checkpoints the app can notice (a brief stop and start), so
    /// it is off until asked for.
    @objc func toggleRecording(_ sender: Any?) {
        Reports.shared.count(.recording)
        guard let sim = live else { return }
        setFlightRecorder(sim, on: !recording.contains(ObjectIdentifier(sim)))
    }

    /// Whether `sim`'s flight recorder is on, and since when (an agent's `recorder` reads it).
    func flightRecorder(of sim: Simulator) -> Date? {
        let key = ObjectIdentifier(sim)
        return recording.contains(key) ? (recordingStarted[key] ?? Date()) : nil
    }

    /// Turns `sim`'s flight recorder on or off; `done` hears nil, or the engine's error.
    func setFlightRecorder(_ sim: Simulator, on: Bool, done: ((String?) -> Void)? = nil) {
        let key = ObjectIdentifier(sim)
        sim.send(on ? "rec on all" : "rec off all") { [weak self] answer in
            guard let self else { done?("Greenroom is closing"); return }
            if answer.hasPrefix("error") {
                self.toast.show("Recorder: " + answer.replacingOccurrences(of: "error: ", with: ""), problem: true)
                done?(answer.replacingOccurrences(of: "error: ", with: ""))
                return
            }
            defer { done?(nil) }
            if on {
                self.recording.insert(key)
                self.recordingStarted[key] = Date()
            } else {
                self.recording.remove(key)
                self.recordingStarted.removeValue(forKey: key)
            }
            self.updateRecordTimer()
            self.toast.show(on ? "Recording \(sim.name): input, log, network and screen" : "Recording stopped")
            self.updateChrome()
        }
    }

    private func updateRecordTimer() {
        if recording.isEmpty {
            recordTimer?.invalidate()
            recordTimer = nil
        } else if recordTimer == nil {
            recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let self else { return }
                let aliveKeys = Set(Engine.shared.simulators.filter(\.isAlive).map(ObjectIdentifier.init))
                self.recording.formIntersection(aliveKeys)
                self.recordingStarted = self.recordingStarted.filter { aliveKeys.contains($0.key) }
                if self.recording.isEmpty {
                    self.recordTimer?.invalidate()
                    self.recordTimer = nil
                }
                self.updateChrome()
            }
        }
    }

    var recordings: URL { Engine.shared.engineState.appendingPathComponent("recordings", isDirectory: true) }

    /// Saves what the recorder holds as a .apkrec bundle and shows it. `done` gets the file, or nil with the reason.
    func saveRecording(of chosen: Simulator? = nil, done: ((URL?, String) -> Void)? = nil) {
        guard let sim = chosen ?? live else { done?(nil, "no running simulator"); return }
        try? FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(sim.name.replacingOccurrences(of: " ", with: "-"))-\(stamp.string(from: Date())).apkrec"
        let file = recordings.appendingPathComponent(name)
        sim.send("rec save recordings/\(name)") { [weak self] answer in
            guard let self else { return }
            if answer.hasPrefix("error") {
                self.toast.show("Recording not saved: " + answer.replacingOccurrences(of: "error: ", with: ""), problem: true)
                done?(nil, answer)
                return
            }
            // The engine answers at once and writes the bundle after: wait until the file is there and has stopped growing.
            self.toast.show("Saving the recording…")
            var tries = 0, lastSize = -1
            Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { timer in
                tries += 1
                let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? -1
                if size > 0, size == lastSize {
                    timer.invalidate()
                    self.toast.show("Saved \(name)")
                    if self.showingRecordings { self.recordingsPane.refresh(select: file) }   // recordings pane: the new file
                    done?(file, answer)
                } else if tries > 100 {
                    timer.invalidate()
                    self.toast.show("Recording not saved: the engine wrote no file", problem: true)
                    done?(nil, answer)
                }
                lastSize = size
            }
        }
    }

    @objc func saveRecordingAndShow(_ sender: Any?) {
        saveRecording { file, _ in if let file { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
    }

    /// Opens a recording in the engine's trace viewer (a page it serves on this Mac only, in the default browser).
    func view(recording file: URL) {
        let p = Process()
        p.executableURL = Engine.shared.launcher
        p.arguments = ["rec", "view", file.path]
        var env = ProcessInfo.processInfo.environment
        env["APKSIM_HOME"] = Engine.shared.engineState.path
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    @objc func saveRecordingAndView(_ sender: Any?) {
        saveRecording { [weak self] file, _ in if let file { self?.view(recording: file) } }
    }

    // MARK: Inspecting

    @objc func toggleInspector(_ sender: Any?) { if !inspecting { Reports.shared.count(.inspector) }; setInspecting(!inspecting) }

    /// The inspector: the chosen simulator's nodes in a frosted glass right drawer, picked by pointing at the picture.
    /// While it is open clicks on that picture pick instead of tapping; keys and the toolbar still reach the app.
    func setInspecting(_ on: Bool) {
        show(on ? .inspector : nil, closing: .inspector)
        reload()
    }

    /// The outlined node's box on the chosen simulator (for scripted checks).
    var inspectorOutline: CGRect? { selected.flatMap { grid.view(for: $0)?.outlined } }

    /// The inspector pane, for scripted checks.
    var inspectorPane: Inspector { inspector }

    // MARK: Comparing

    @objc func toggleCompare(_ sender: Any?) { if !comparing { Reports.shared.count(.compare) }; setComparing(!comparing) }

    /// Compare mode: the simulators side by side, the differences from the chosen one marked on each picture
    /// (boxes: content only there or moved; shaded: pixels that differ) and listed in the BottomDock's Compare tab.
    func setComparing(_ on: Bool) {
        comparing = on
        compareTimer?.invalidate()
        compareTimer = nil
        if on {
            sideBySide = true
            // Content that loads by itself changes the answer too: look again every few seconds.
            compareTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.scheduleCompare(after: 0) }
            setBottomDock(true, tab: .compare)
        } else {
            for v in grid.views { v.boxes = []; v.areas = [] }
            bottomDock.setCompareSummary(text: "", items: [], counts: (0, 0, 0))
            if showingBottomDock && bottomDock.activeTab == .compare { setBottomDock(false) }
        }
        reload()
        if on { scheduleCompare(after: 0) }
    }

    /// The APK chosen in a panel, started beside the chosen simulator with input mirrored and differences marked:
    /// two builds of an app, driven as one.
    @objc func compareWithAPK(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "apk") ?? .data]
        panel.message = selected == nil ? "Choose the first of two builds to compare" : "Choose the build to compare with \(selected!.name)"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.compare(with: url)
        }
    }

    @discardableResult
    func compare(with apk: URL) -> Simulator? {
        let base = selected
        let sim = open(apk, remember: true, options: SharedDevice.withoutPeers(Checkpoints.withoutSerial(base?.options ?? [])))
        if let base, base.isAlive { selected = base; window.subtitle = base.name }
        mirror = true
        setComparing(true)
        return sim
    }

    /// What the compare tab says (for scripted checks).
    var compareText: String { bottomDock.compareText }

    private func scheduleCompare(after delay: TimeInterval = 0.5) {
        guard comparing, !compareScheduled else { return }
        compareScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let running = Engine.shared.simulators.filter { $0.state == .running }
            guard self.comparing, let base = self.live, running.count > 1 else {
                self.compareScheduled = false
                if self.comparing {
                    self.bottomDock.setCompareSummary(text: "Compare: open a second simulator (File > Compare With APK…, or the device menu's Open Beside As).", items: [], counts: (0, 0, 0))
                }
                return
            }
            let others = running.filter { $0 !== base }
            self.compareQueue.async {
                let results = others.map { ($0, base.compare(with: $0).comparison) }
                DispatchQueue.main.async {
                    self.compareScheduled = false
                    guard self.comparing else { return }
                    self.show(results, base: base)
                }
            }
        }
    }

    private func show(_ results: [(Simulator, ScreenComparison)], base: Simulator) {
        var baseBoxes: [CGRect] = []
        var text: [String] = []
        var diffItems: [CompareDiffItem] = []
        var totalAdded = 0, totalRemoved = 0, totalMoved = 0
        func rect(_ n: ScreenNode) -> CGRect { CGRect(x: n.left, y: n.top, width: n.right - n.left, height: n.bottom - n.top) }
        for (other, c) in results {
            baseBoxes += c.onlyA.map(rect) + c.moved.map { rect($0.a) }
            if let v = grid.view(for: other) {
                v.boxes = c.onlyB.map(rect) + c.moved.map { rect($0.b) }
                v.areas = c.cells
            }
            totalAdded += c.onlyA.count
            totalRemoved += c.onlyB.count
            totalMoved += c.moved.count
            var baseLabel = base.effectiveLabel
            var otherLabel = other.effectiveLabel
            if baseLabel == otherLabel {
                baseLabel += " (base)"
                otherLabel += " (compare)"
            }
            for n in c.onlyA.prefix(12) {
                diffItems.append(CompareDiffItem(symbol: "+", title: n.label.isEmpty ? "(unlabeled)" : n.label, detail: "Only in \(baseLabel)", rect: rect(n), isAdded: true, simulator: base))
            }
            for n in c.onlyB.prefix(12) {
                diffItems.append(CompareDiffItem(symbol: "−", title: n.label.isEmpty ? "(unlabeled)" : n.label, detail: "Only in \(otherLabel)", rect: rect(n), isAdded: false, simulator: other))
            }
            for pair in c.moved.prefix(12) {
                let dx = pair.b.left - pair.a.left, dy = pair.b.top - pair.a.top
                diffItems.append(CompareDiffItem(symbol: "↔", title: pair.a.label.isEmpty ? "(unlabeled)" : pair.a.label, detail: "Moved (\(dx >= 0 ? "+\(dx)" : "\(dx)"), \(dy >= 0 ? "+\(dy)" : "\(dy)")) px", rect: rect(pair.a), isAdded: false, simulator: base))
            }
            let size = other.deviceSize
            text.append("\(baseLabel) → \(otherLabel) \(Int(size.width))×\(Int(size.height)): \(c.summary)")
            text += c.lines(limit: 5).map { "  " + $0 }
        }
        grid.view(for: base)?.boxes = baseBoxes
        grid.view(for: base)?.areas = []
        bottomDock.setCompareSummary(text: text.joined(separator: "\n"), items: diffItems, counts: (totalAdded, totalRemoved, totalMoved))
    }

    @objc func toggleSideBySide(_ sender: Any?) { if !sideBySide { Reports.shared.count(.sideBySide) }; setSideBySide(!sideBySide) }
    @objc func toggleMirror(_ sender: Any?) { if !mirror { Reports.shared.count(.mirror) }; setMirror(!mirror) }

    func setSideBySide(_ on: Bool) {
        if !on, comparing { setComparing(false) }
        sideBySide = on
        reload()
    }

    func setMirror(_ on: Bool) {
        mirror = on
        window.subtitle = on ? "Mirroring input to every simulator" : (selected?.name ?? "")
        reload()
    }

    /// The chosen simulator's APK again, as another device, shown beside it.
    @objc func openBeside(_ sender: NSMenuItem) {
        guard let d = sender.representedObject as? String, let apk = selected?.apk else { return }
        openBeside(apk: apk, device: d)
    }

    @discardableResult
    func openBeside(apk: URL, device: String) -> Simulator? {
        let keep = selected
        var options: [String] = []
        var rest = ArraySlice(Checkpoints.withoutSerial(keep?.options ?? []))
        while let o = rest.popFirst() {
            if o == "--device" { _ = rest.popFirst(); continue }
            // The new device picks its own data (DeviceData); a session's slot stays with it.
            if o == "--data-slots", DeviceData.isOurs(rest.first) { _ = rest.popFirst(); continue }
            if o == "--fresh" { continue }
            if o == "--peer" { _ = rest.popFirst(); continue }   // a device's other app: the copy beside it is on no device
            options.append(o)
        }
        let sim = open(apk, remember: false, options: options + ["--device", device])
        sideBySide = true
        if let keep { selected = keep; window.subtitle = keep.name }
        reload()
        return sim
    }

    /// Shows where an agent touched a simulator.
    func agentTouched(_ sim: Simulator, x: Int, y: Int) {
        grid.view(for: sim)?.flashTouch(deviceX: x, deviceY: y)
    }

    /// Whether the person can see this simulator now: the devices have the stage and it is one of them.
    func isOnStage(_ sim: Simulator) -> Bool { !showingAPK && !showingConnect && grid.view(for: sim) != nil }

    @objc func showAgent(_ sender: Any?) {
        guard agentPanel != nil else { return }
        show(showingAgent ? nil : .agent, closing: .agent)
    }

    // MARK: The stage with no device on it

    /// Shows or hides one of the stage's screens with a fade. A screen asked for again while it fades out stays.
    private func setStage(_ view: NSView, shown: Bool, prepare: () -> Void) {
        let id = ObjectIdentifier(view)
        stageWanted[id] = shown
        guard view.isHidden == shown else { return }
        if shown { prepare(); view.alphaValue = 0; view.isHidden = false }
        Design.animate(Design.arrive, { view.animator().alphaValue = shown ? 1 : 0 },
                       done: { [weak self, weak view] in if self?.stageWanted[id] == false { view?.isHidden = true } })
    }

    private func reloadWaitingStage() {
        waitingStage.reload(client: agentActivity.client, listening: (NSApp.delegate as? AppDelegate)?.agentListening ?? false,
                            connected: ConnectModel.shared.connectedNames)
    }

    /// What the listening step of the Connect screen has heard: the agent's name and its last calls.
    private func reloadConnectStage() {
        let flow = connectStage.flow
        if flow.client != agentActivity.client { flow.client = agentActivity.client }
        let lines = agentActivity.entries(session: nil, all: true).suffix(4).map { e in
            (e.label.map { $0 + " · " } ?? "") + e.tool + (e.summary.isEmpty ? "" : ": " + e.summary)
        }
        if flow.lines != lines { flow.lines = lines }
    }

    /// The first time, with no repository added and nothing running, the Connect screen comes first. Otherwise the
    /// harnesses are looked at once, so the waiting stage can name what is connected.
    private func lookAtFirstRun() {
        guard Engine.shared.simulators.isEmpty else { return }
        ConnectModel.shared.refresh()
        guard !ConnectModel.firstRunDone, sessions.workspaces.isEmpty else { return }
        showingConnect = true
        reload()
        DispatchQueue.main.async { [weak self] in   // Escape leaves it
            guard let self, self.showingConnect, self.window.firstResponder === self.window else { return }
            self.window.makeFirstResponder(self.connectStage)
        }
    }

    /// File > Connect Agents…: the Connect screen takes the stage, over running devices too.
    @objc func connectAgents(_ sender: Any?) {
        if showingAPK { showingAPK = false }
        guard !showingConnect else { reload(); return }
        showingConnect = true
        connectStage.flow.step = 1
        ConnectModel.shared.refresh()
        reload()
        window.makeFirstResponder(connectStage)
    }

    private func leaveConnectScreen() {
        guard showingConnect else { return }
        showingConnect = false
        ConnectModel.firstRunDone = true
        reload()
        if let sel = selected, let v = grid.view(for: sel) { window.makeFirstResponder(v) }
    }

    /// What the person sees on the stage, in a few words (the `app` tool says it).
    var stageSummary: String {
        if showingAPK { return "the APK screen" }
        if showingConnect {
            let what = ["connecting agents", "waiting for an agent's first call", "what the sidebar says"][max(0, min(2, connectStage.flow.step - 1))]
            return "the Connect screen (step \(connectStage.flow.step) of \(ConnectFlow.steps): \(what))"
        }
        return Engine.shared.simulators.isEmpty ? "waiting for an agent" : "the devices"
    }

    /// Whether the Connect screen has the stage, and its step (for a check).
    var connectShown: Bool { showingConnect && (stageWanted[ObjectIdentifier(connectStage)] ?? false) }
    var connectFlow: ConnectFlow { connectStage.flow }

    /// File > Run an APK… (⌘O): the APK screen takes the stage, over running devices too.
    @objc func runAPK(_ sender: Any?) {
        guard !showingAPK else { return }
        showingAPK = true
        reload()
        window.makeFirstResponder(emptyStage)
    }

    /// The devices take the stage back from the Connect and APK screens: what a link to a session asks for.
    func showDevices() {
        leaveAPKScreen()
        leaveConnectScreen()
    }

    private func leaveAPKScreen() {
        guard showingAPK else { return }
        showingAPK = false
        reload()
        if let sel = selected, let v = grid.view(for: sel) { window.makeFirstResponder(v) }
    }

    /// Whether the APK screen has the stage (for a check).
    var apkScreenShown: Bool { showingAPK && !emptyStage.isHidden }
    /// Whether the stage waits for an agent, and what it says (for a check).
    var waitingShown: Bool { stageWanted[ObjectIdentifier(waitingStage)] ?? !waitingStage.isHidden }
    var waitingTexts: [String] { waitingStage.texts }

    /// File > Open Project Folder… and Clone from GitHub…: an app from source, by hand.
    @objc func openProjectFolder(_ sender: Any?) { sessions.chooseProjectToRun() }
    @objc func cloneFromGitHub(_ sender: Any?) { sessions.askToClone() }

    func agentChanged() {
        reloadWaitingStage()
        if showingConnect { reloadConnectStage() }
        agentPanel?.refresh()
        reloadReview()
        updateAgentHud()
        refreshTileBadges()
        updateChrome()
    }

    /// A click made as the mouse would make it, at a fraction of the simulator view's size (for scripted checks).
    func debugClick(atFraction f: CGPoint) {
        guard let sel = selected, let v = grid.view(for: sel) else { return }
        let p = v.convert(CGPoint(x: v.bounds.width * f.x, y: v.bounds.height * f.y), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            if type == .leftMouseDown { v.mouseDown(with: e) } else { v.mouseUp(with: e) }
        }
    }

    /// Text typed as the keyboard would type it, a key press per character (for scripted checks).
    func debugType(_ text: String) {
        for ch in text {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: String(ch),
                                           charactersIgnoringModifiers: String(ch), isARepeat: false, keyCode: 0) else { continue }
            if let sel = selected { grid.view(for: sel)?.keyDown(with: e) }
        }
    }

    /// Brings the chosen simulator's notification shade down over its screen, or puts it away (SimulatorView).
    @objc func notificationShade(_ sender: Any?) {
        guard let sim = selected, let v = grid.views.first(where: { $0.simulator === sim }) else { return }
        if v.shadeShown != nil { v.closeShade() } else { v.openShade() }
    }
    @objc func back(_ sender: Any?) { targets.filter(Self.isInFront).forEach { $0.send("back") }; scheduleCompare() }
    /// Home sends an app to the background and shows the device's home screen: on a device several apps share also
    /// when the app in front is still starting and takes no command yet, and on a simulator alone as a device of its
    /// one app (it was only sent `home` there, and stood still on its last frame with nothing to say why, or to bring
    /// it back by). A matrix wall's cells and mirrored devices go to the background as before, each under no screen.
    @objc func home(_ sender: Any?) {
        if !mirror, let sim = selected, let device = SharedDevice.of(sim) ?? (sim.state == .running && sim.cellLabel == nil ? share(sim, with: [], alone: true) : nil) {
            device.home()
        } else {
            targets.forEach { $0.send("home") }
        }
        scheduleCompare()
    }
    @objc func rotate(_ sender: Any?) { targets.forEach { $0.send("rotate right") }; scheduleCompare() }
    @objc func appearance(_ sender: Any?) { targets.forEach { $0.send("appearance toggle") }; scheduleCompare() }
    /// Mutes the chosen simulator (every one with sound while input is mirrored), or unmutes it: what it is now decides for all.
    @objc func toggleMute(_ sender: Any?) {
        guard let now = live?.audio, now != .off else { return }
        // One started without sound would refuse, and its refusal be shown for all.
        run(now == .mute ? "audio on" : "audio mute", now == .mute ? "Unmuted" : "Muted", on: targets.filter { $0.audio == .on || $0.audio == .mute })
    }

    /// The button says what the chosen simulator's sound is, whoever set it, and is off while that cannot change.
    private func refreshMute() {
        let audio = live?.audio, hint = Self.soundHint(audio)
        if muteButton.toolTip != hint {   // the chrome is redrawn far more often than this changes
            muteButton.image = NSImage(systemSymbolName: Self.soundSymbol(audio), accessibilityDescription: hint)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            muteButton.toolTip = hint
            muteButton.setAccessibilityLabel(hint)
        }
        muteButton.isOn = audio == .mute
        muteButton.isEnabled = audio == .on || audio == .mute
    }

    private static func soundSymbol(_ audio: Simulator.Audio?) -> String { audio == .mute || audio == .off ? "speaker.slash" : "speaker.wave.2" }

    private static func soundHint(_ audio: Simulator.Audio?) -> String {
        switch audio {
        case .mute: return "Unmute this simulator"
        case .off: return "This simulator was started without sound (--audio off)"
        case .on, nil: return "Mute this simulator"
        }
    }

    /// The mute button, pressed as the person does, and what it shows (for scripted checks).
    func debugPressMute() { muteButton.performClick(nil) }
    var debugMute: (on: Bool, enabled: Bool) { (muteButton.isOn, muteButton.isEnabled) }

    @objc func restart(_ sender: Any?) { targets.forEach { $0.send("restart") }; scheduleCompare() }
    @objc func closeSelected(_ sender: Any?) { if let s = selected { close(device: s) } }

    /// Closes what a tile shows, as the person asks: the simulator, and with it every app of a device several share.
    func close(device sim: Simulator) {
        if let device = SharedDevice.of(sim) { device.close() } else { Engine.shared.close(sim) }
    }
    /// Side by side: tiles the devices again after they were moved or resized by hand.
    @objc func tidyUp(_ sender: Any?) { grid.tidy() }
    // The arrangement as one (SimulatorGrid, "The arrangement as one"): a step smaller or larger, or as large as fits.
    @objc func zoomStageOut(_ sender: Any?) { grid.zoom(by: 1 / 1.2, animated: true) }
    @objc func zoomStageIn(_ sender: Any?) { grid.zoom(by: 1.2, animated: true) }
    @objc func zoomStageToFit(_ sender: Any?) { grid.zoomToFit() }
    @objc func spreadStage(_ sender: Any?) { grid.spread() }

    @objc func device(_ sender: NSMenuItem) {
        guard let d = sender.representedObject as? String else { return }
        live?.send("device \(d)")
    }

    /// Saves the app's pixels as a PNG in the state folder, copies the picture to the clipboard and shows the file.
    @objc func screenshot(_ sender: Any?) {
        Reports.shared.count(.screenshot)
        guard let sim = live else { return }
        let dir = Engine.shared.screenshots
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let file = dir.appendingPathComponent("\(sim.name) \(stamp.string(from: Date())).png")
        // The control channel splits on spaces: write under a plain name, then give the file its real one.
        let plain = dir.appendingPathComponent("shot-\(UUID().uuidString).png")
        // (a path relative to the engine's working folder, which is its state folder: the full path has a space.)
        sim.send("shot screenshots/\(plain.lastPathComponent)") { [weak self] answer in
            let written = FileManager.default.fileExists(atPath: plain.path)
            guard written, (try? FileManager.default.moveItem(at: plain, to: file)) != nil else {
                self?.toast.show("Screenshot failed: " + answer.replacingOccurrences(of: "error: ", with: ""), problem: true)
                return
            }
            if let image = NSImage(contentsOf: file) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
            }
            self?.toast.show("Screenshot copied, and saved as \(file.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }
}

extension Workbench {
    /// Device > Open QR Code Link: decodes the QR code on the chosen simulator's screen, one an app shows for a phone to
    /// scan, and opens its link in the default browser (#215). A code that holds no http(s) link is copied instead.
    @objc func openQRLink(_ sender: Any?) {
        guard let sim = live else { toast.show("No simulator is running", problem: true); return }
        let dir = Engine.shared.screenshots
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = dir.appendingPathComponent("qr-\(UUID().uuidString).png")
        sim.send("shot screenshots/\(file.lastPathComponent)") { [weak self] answer in
            // Reading the picture takes a few tens of milliseconds: off the main thread.
            DispatchQueue.global(qos: .userInitiated).async {
                let codes = QRCodes.picture(file).map(QRCodes.decode)
                try? FileManager.default.removeItem(at: file)
                DispatchQueue.main.async { self?.openQRLink(codes, answer: answer) }
            }
        }
    }

    private func openQRLink(_ codes: [QRCodes.Code]?, answer: String) {
        guard let codes else {
            toast.show("Could not read the screen" + (answer.hasPrefix("error") ? ": " + answer.replacingOccurrences(of: "error: ", with: "") : ""), problem: true)
            return
        }
        if let url = codes.lazy.compactMap({ QRCodes.link($0.payload) }).first {
            NSWorkspace.shared.open(url)
            toast.show("Opened \(url.host ?? url.absoluteString) from the QR code" + (codes.count > 1 ? " (the first link of \(codes.count) codes)" : ""))
        } else if let code = codes.first {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code.payload, forType: .string)
            toast.show(codes.count > 1 ? "No QR code holds a web link: the first one's text was copied" : "The QR code holds no web link: its text was copied")
        } else {
            toast.show("No QR code on the screen", problem: true)
        }
    }
}

/// Wraps the simulator view so an APK dropped on it opens.
private final class DropTarget: NSView {
    private let open: (URL) -> Void
    private var highlighted = false { didSet { needsDisplay = true } }

    init(content: NSView, open: @escaping (URL) -> Void) {
        self.open = open
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func apks(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { $0.pathExtension.lowercased() == "apk" }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        highlighted = !apks(sender).isEmpty
        return highlighted ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { highlighted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlighted = false
        let urls = apks(sender)
        urls.forEach(open)
        return !urls.isEmpty
    }

    override func draw(_ dirtyRect: NSRect) {
        guard highlighted else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 8), xRadius: 12, yRadius: 12)
        NSColor.controlAccentColor.withAlphaComponent(0.1).setFill()
        path.fill()
        NSColor.controlAccentColor.setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}

/// A dark veil over the window while the palette is open; a click on it closes the palette.
final class Scrim: NSView {
    var onClick: (() -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.35).cgColor
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func mouseDown(with event: NSEvent) { onClick?() }
}
