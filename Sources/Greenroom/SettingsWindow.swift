import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, variables, scripts, agents, recipes, privacy
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .variables: "Variables"
        case .scripts: "Scripts"
        case .agents: "Agents"
        case .recipes: "Build Recipes"
        case .privacy: "Privacy"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .variables: "key.horizontal"
        case .scripts: "terminal"
        case .agents: "sparkles"
        case .recipes: "hammer"
        case .privacy: "lock.shield"
        }
    }
}

/// Shared dark-glass styling helpers for Settings SwiftUI views.
enum SettingsTheme {
    static let stage = Color(nsColor: Design.stage)
    static let ink = Color(nsColor: Design.ink)
    static let mute = Color(nsColor: Design.mute)
    static let accent = Color(nsColor: Design.accent)
    static let onAccent = Color(nsColor: Design.onAccent)
    static let warning = Color(nsColor: Design.warning)
    static let record = Color(nsColor: Design.record)
    static let agent = Color(nsColor: Design.agent)
    static let cardFill = Color.white.opacity(0.055)
    static let wellFill = Color.black.opacity(0.32)
    static let stroke = Color.white.opacity(0.09)
}

struct SettingsCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SettingsTheme.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(SettingsTheme.stroke, lineWidth: 1)
        )
    }
}

struct SettingsCopyChip: View {
    let text: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(SettingsTheme.ink)
                .lineLimit(2)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied ? "Copied ✓" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(copied ? SettingsTheme.accent : SettingsTheme.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.09)))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SettingsTheme.wellFill))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
    }
}

/// Greenroom > Settings… (⌘,): dark-glass sidebar navigation over General, Variables, Scripts, Agents, Build Recipes & Privacy.
final class SettingsWindow: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindow()
    private var initialTab: SettingsTab = .general
    private var initialWorkspacePath: String?

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Settings"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Design.stage
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 660, height: 480)
        window.contentView = NSHostingView(rootView: SettingsView(initialTab: .general, initialWorkspacePath: nil))
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A closed window's switches are still drawn again at every change of the screens (WhileShown says what that
    /// costs), so what the window shows goes when it closes; `show` builds it again.
    func windowWillClose(_ notification: Notification) { window?.contentView = NSView() }

    /// `activate`: false for a check, which must not take the keyboard from whoever is at the Mac.
    func show(tab: SettingsTab? = nil, workspacePath: String? = nil, activate: Bool = true) {
        if let tab { initialTab = tab }
        if let workspacePath { initialWorkspacePath = workspacePath }
        window?.contentView = NSHostingView(rootView: SettingsView(initialTab: initialTab, initialWorkspacePath: initialWorkspacePath))
        guard activate else { window?.orderFront(nil); return }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

struct SettingsView: View {
    @State private var selectedTab: SettingsTab
    @State private var selectedWorkspacePath: String?

    @State private var automatic = Updates.shared.checksAutomatically
    @State private var crashes = Reports.shared.crashes
    @State private var usage = Reports.shared.usage
    @State private var waiting: [String] = []
    @State private var claudeSessions = ClaudeSessions.shared.enabled
    @State private var t3Sessions = T3Sessions.shared.enabled
    @State private var reopenLast = LastOpened.enabled
    @State private var startsMuted = LaunchSettings.startsMuted
    @State private var showsStatusBar = SystemBarsShown.status
    @State private var showsGestureBar = SystemBarsShown.nav
    @State private var autoArchive = UserDefaults.standard.object(forKey: SessionsController.completeOnMergeKey) as? Bool ?? true
    @State private var notifySessions = Notifier.enabled
    @State private var groupByRepository = CheckedDefault.bool(SessionsController.groupByRepositoryKey)
    @State private var watchCI = CIWatch.enabled
    @State private var postVerdict = PullVerdict.auto
    @State private var evidenceFormat = EvidenceImageFormat.current
    @State private var specFetchScript = SpecFile.fetchScript
    @State private var sessionsWarm = max(1, min(6, UserDefaults.standard.object(forKey: "sessionsWarm") as? Int ?? 3))

    // Sidebar badges
    @State private var variableCount = 0
    @State private var hasModifiedScripts = false
    @State private var claudeConnected = false

    init(initialTab: SettingsTab = .general, initialWorkspacePath: String? = nil) {
        _selectedTab = State(initialValue: initialTab)
        _selectedWorkspacePath = State(initialValue: initialWorkspacePath)
    }

    private func refresh() {
        waiting = Reports.shared.waiting().map(\.1)
        crashes = Reports.shared.crashes
        usage = Reports.shared.usage
        automatic = Updates.shared.checksAutomatically
        reopenLast = LastOpened.enabled
        startsMuted = LaunchSettings.startsMuted
        showsStatusBar = SystemBarsShown.status
        showsGestureBar = SystemBarsShown.nav
        sessionsWarm = max(1, min(6, UserDefaults.standard.object(forKey: "sessionsWarm") as? Int ?? 3))
        variableCount = Variables.shared.names().count
        let scripts = Scripts.list(in: Scripts.folder)
        hasModifiedScripts = scripts.contains { Scripts.approval($0) == .changed } || !ScriptProposals.shared.pending.isEmpty
        ConnectModel.shared.refresh { claudeConnected = !ConnectModel.shared.connectedNames.isEmpty }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(SettingsTheme.stroke).frame(width: 1)
            ScrollView {
                tabContent
            }
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SettingsTheme.stage)
        }
        .background(SettingsTheme.stage)
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(.dark)
        .tint(SettingsTheme.accent)
        .onAppear(perform: refresh)
        .frame(minWidth: 660, minHeight: 480)
    }

    var tabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch selectedTab {
            case .general: generalTab
            case .variables:
                VariablesSection(onCountChange: { variableCount = $0 })
            case .scripts:
                ScriptsSection(onChangedState: { hasModifiedScripts = $0 })
            case .agents: agentsTab
            case .recipes:
                WorkspaceRecipesSection(selectedPath: $selectedWorkspacePath)
            case .privacy: privacyTab
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 36)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer().frame(height: 36)
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 18)
                            .foregroundStyle(isSelected ? SettingsTheme.accent : SettingsTheme.mute)
                        Text(tab.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? SettingsTheme.accent : SettingsTheme.ink)
                        Spacer()
                        sidebarBadge(for: tab)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? SettingsTheme.accent.opacity(0.15) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Divider().overlay(SettingsTheme.stroke)
            HStack {
                Text("Greenroom")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(SettingsTheme.mute)
                Spacer()
                HStack(spacing: 4) {
                    Circle().fill(SettingsTheme.accent).frame(width: 6, height: 6)
                    Text("Local")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(SettingsTheme.accent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(width: 196)
        .frame(maxHeight: .infinity)
        .background(Color.black.opacity(0.28))
    }

    @ViewBuilder
    private func sidebarBadge(for tab: SettingsTab) -> some View {
        switch tab {
        case .variables where variableCount > 0:
            Text("\(variableCount)")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(SettingsTheme.mute)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.08)))
        case .scripts where hasModifiedScripts:
            Circle().fill(SettingsTheme.warning).frame(width: 7, height: 7)
                .help("A script changed since you approved it for agents, or one waits for your approval")
        case .agents where claudeConnected:
            Circle().fill(SettingsTheme.accent).frame(width: 7, height: 7)
                .help("An agent is connected")
        default:
            EmptyView()
        }
    }

    // MARK: - General

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("General")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SettingsTheme.ink)
                Text("App icon, simulator lifecycle, the bars drawn over devices, and updates.")
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsTheme.mute)
            }

            AppIconSection()

            SettingsCard {
                settingsToggleRow(
                    title: "Reopen what was open last",
                    subtitle: "At launch, Greenroom opens the session or APK you were using when it last quit. Off, it starts on the drop stage.",
                    isOn: $reopenLast
                )
                .onChange(of: reopenLast) { _, on in LastOpened.enabled = on }
            }

            SettingsCard {
                settingsToggleRow(
                    title: "Start simulators muted",
                    subtitle: "An app's sound is not played until you unmute its simulator. A launch whose options name --audio starts as they say. Those running now stay as they are, and screen map walks, replays and test runs are not changed.",
                    isOn: $startsMuted
                )
                .onChange(of: startsMuted) { _, on in LaunchSettings.startsMuted = on }
            }

            SettingsCard {
                settingsToggleRow(
                    title: "Show the status bar",
                    subtitle: "The clock, Wi-Fi and battery drawn over the top of each device's screen. Off, the app still leaves the room the bar takes; the Device pane's Status bar takes the bar from one device, its room too.",
                    isOn: $showsStatusBar
                )
                .onChange(of: showsStatusBar) { _, on in SystemBarsShown.status = on }

                settingsToggleRow(
                    title: "Show the gesture bar",
                    subtitle: "The handle drawn over the bottom of each device's screen. A swipe in from the screen's left or right edge is Back either way; the Device pane's Navigation bar takes the bar from one device, its room too.",
                    isOn: $showsGestureBar
                )
                .onChange(of: showsGestureBar) { _, on in SystemBarsShown.nav = on }
            }

            SettingsCard {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Warm session simulators")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(SettingsTheme.ink)
                        Text("Keep up to \(sessionsWarm) session \(sessionsWarm == 1 ? "simulator" : "simulators") alive; least recently used quit automatically.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(SettingsTheme.mute)
                    }
                    Spacer()
                    HStack(spacing: 3) {
                        ForEach(1...6, id: \.self) { count in
                            let active = sessionsWarm == count
                            Button("\(count)") {
                                sessionsWarm = count
                                UserDefaults.standard.set(count, forKey: "sessionsWarm")
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: active ? .bold : .medium, design: .monospaced))
                            .foregroundStyle(active ? SettingsTheme.onAccent : SettingsTheme.mute)
                            .frame(width: 26, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(active ? SettingsTheme.accent : Color.clear)
                            )
                        }
                    }
                    .padding(3)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SettingsTheme.wellFill))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
                }
            }

            SettingsCard {
                if Updates.shared.available {
                    settingsToggleRow(
                        title: "Check for updates automatically",
                        subtitle: "Checks GitHub Releases with zero device or APK identifiers.",
                        isOn: $automatic
                    )
                    .onChange(of: automatic) { _, on in Updates.shared.checksAutomatically = on }

                    Divider().overlay(SettingsTheme.stroke)

                    HStack {
                        Text(lastChecked)
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsTheme.mute)
                        Spacer()
                        Button("Check Now") { Updates.shared.checkForUpdates(nil) }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(SettingsTheme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.09)))
                    }
                } else {
                    Text("Updates are off in this build (not a packaged app).")
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsTheme.mute)
                }
            }
        }
    }

    // MARK: - Agents

    private var agentsTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Agents & MCP")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SettingsTheme.ink)
                Text("Connect local coding agents to Greenroom simulators and surface active sessions.")
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsTheme.mute)
            }

            SettingsCard {
                HarnessList(model: ConnectModel.shared, ticks: false)
            }
            .onAppear { ConnectModel.shared.refresh() }

            SettingsCard {
                settingsToggleRow(
                    title: "Notify me when a session is ready or needs me",
                    subtitle: "A notification on this Mac when an agent's session becomes ready for review or waits on you, while Greenroom is not in front. ⌘' goes to the next one.",
                    isOn: $notifySessions
                )
                .onChange(of: notifySessions) { _, on in
                    guard on != Notifier.enabled else { return }
                    Notifier.set(on) { granted in if on, !granted { notifySessions = false; Notifier.set(false) } }
                }

                settingsToggleRow(
                    title: "Group sessions by repository",
                    subtitle: "The sidebar lists each repository's worktrees under its name, instead of by what they need from you (ready for review, needs you, working, quiet).",
                    isOn: $groupByRepository
                )
                .onChange(of: groupByRepository) { _, on in (NSApp.delegate as? AppDelegate)?.workbench?.sessions.groupByRepository = on }

                settingsToggleRow(
                    title: "Watch CI for pushed sessions",
                    subtitle: "For a session whose commit is pushed, asks GitHub (gh, your sign-in) for that commit's runs, shows them in its loop, fetches the APK of a repository that builds on CI, and tells the agent how it ended. It never starts a workflow.",
                    isOn: $watchCI
                )
                .onChange(of: watchCI) { _, on in
                    CIWatch.enabled = on
                    (NSApp.delegate as? AppDelegate)?.workbench?.sessions.ciWatch.tick()
                }

                settingsToggleRow(
                    title: "Post what was checked to the pull request",
                    subtitle: "When you approve a session or merge its pull request, adds a comment there (gh, your sign-in): the spec, each criterion's result and your approval for that commit. Your comments to the agent and the recordings are never posted. Off, the session panel's button posts it when you ask.",
                    isOn: $postVerdict
                )
                .onChange(of: postVerdict) { _, on in PullVerdict.auto = on }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Criterion evidence image format")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(SettingsTheme.ink)
                            Text("Format for still frames captured when an agent checks a spec criterion. WebP uses cwebp when installed, else PNG.")
                                .font(.system(size: 11))
                                .foregroundStyle(SettingsTheme.mute)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Picker("", selection: $evidenceFormat) {
                            ForEach(EvidenceImageFormat.allCases, id: \.self) { fmt in
                                Text(fmt.label).tag(fmt)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 180)
                        .onChange(of: evidenceFormat) { _, fmt in EvidenceImageFormat.current = fmt }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Local Spec Fetch Script (optional)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(SettingsTheme.ink)
                    Text("Executable script run with GREENROOM_SPEC_REF / GREENROOM_SPEC_URL to fetch Jira tickets, PRDs, or ERDs using your own CLI and credentials. Greenroom never contacts external trackers.")
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsTheme.mute)
                        .fixedSize(horizontal: false, vertical: true)
                    TextField("~/bin/fetch-spec.sh", text: $specFetchScript)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .onChange(of: specFetchScript) { _, val in SpecFile.fetchScript = val }
                }
            }

            SettingsCard {
                settingsToggleRow(
                    title: "Read Claude Code's session files",
                    subtitle: "Titles, pull requests and sessions from before Claude Code was connected, from its local transcripts. A connected agent's status comes from its hooks. Sent nowhere.",
                    isOn: $claudeSessions
                )
                .onChange(of: claudeSessions) { _, on in ClaudeSessions.shared.enabled = on }

                settingsToggleRow(
                    title: "Move a session to Completed when its pull request merges",
                    subtitle: "Completed is at the bottom of the sidebar. Reopening a session, or a new pull request of it, brings it back.",
                    isOn: $autoArchive
                )
                .onChange(of: autoArchive) { _, on in (NSApp.delegate as? AppDelegate)?.workbench?.sessions.completeOnMerge = on }
            }

            SettingsCard {
                settingsToggleRow(
                    title: "Show T3 Code threads",
                    subtitle: "Polls your local t3 CLI every 20 seconds while Greenroom is active to name worktree rows and suggest active threads.",
                    isOn: $t3Sessions
                )
                .onChange(of: t3Sessions) { _, on in T3Sessions.shared.enabled = on }
            }
        }
    }

    // MARK: - Privacy

    private var privacyTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Privacy & Diagnostics")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SettingsTheme.ink)
                Text("Local-first execution guarantee and optional crash telemetry.")
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsTheme.mute)
            }

            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(SettingsTheme.accent.opacity(0.18))
                        .frame(width: 36, height: 36)
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(SettingsTheme.accent)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your APKs never leave this Mac")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(SettingsTheme.ink)
                    Text("Every app runs natively on Apple Silicon. Greenroom never uploads APKs, screenshots, recordings, app data, or repository contents.")
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsTheme.mute)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(SettingsTheme.accent.opacity(0.11)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(SettingsTheme.accent.opacity(0.32), lineWidth: 1))

            SettingsCard {
                settingsToggleRow(title: "Send crash reports", subtitle: nil, isOn: $crashes)
                    .onChange(of: crashes) { _, on in Reports.shared.crashes = on; refresh() }

                settingsToggleRow(title: "Send usage statistics", subtitle: nil, isOn: $usage)
                    .onChange(of: usage) { _, on in Reports.shared.usage = on; refresh() }

                Text("Reports hold Greenroom's and macOS's versions, the day, and either a Greenroom crash address, an engine exit status, or feature counts. Never anything from your APKs.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsTheme.mute)

                Divider().overlay(SettingsTheme.stroke)

                DisclosureGroup {
                    if waiting.isEmpty {
                        Text("Nothing queued.")
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsTheme.mute)
                            .padding(.top, 4)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ScrollView {
                                Text(waiting.joined(separator: "\n\n"))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(SettingsTheme.mute)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                            }
                            .frame(height: 130)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SettingsTheme.wellFill))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))

                            HStack {
                                Spacer()
                                Button("Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(waiting.joined(separator: "\n\n"), forType: .string)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(SettingsTheme.ink)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.09)))

                                Button("Discard") {
                                    Reports.shared.discardWaiting()
                                    refresh()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(SettingsTheme.record)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(SettingsTheme.record.opacity(0.16)))
                            }
                        }
                        .padding(.top, 6)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("Waiting to be sent")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(SettingsTheme.ink)
                        Text("\(waiting.count)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(SettingsTheme.mute)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.08)))
                    }
                }

                if Reports.shared.endpoint == nil {
                    Text("This build has no address to send reports to: they stay on this Mac.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(SettingsTheme.mute)
                }
            }
        }
    }

    private func settingsToggleRow(title: String, subtitle: String?, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(SettingsTheme.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(SettingsTheme.mute)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }

    private var lastChecked: String {
        guard let d = Updates.shared.lastChecked else { return "Never checked" }
        return "Last checked " + d.formatted(.relative(presentation: .named))
    }
}

/// Per-workspace CI & remote builder settings (replaces the legacy NSAlert in RecipesUI).
struct WorkspaceRecipesSection: View {
    @Binding var selectedPath: String?
    @State private var workspaces: [Workspace] = []
    @State private var moduleSpec = ""
    @State private var discoveredApps: [AndroidAppTarget] = []
    @State private var ciArtifact = ""
    @State private var ciAPK = ""
    @State private var ciWorkflow = ""
    @State private var ciURL = ""
    @State private var ciFetch = ""
    @State private var ciNotice: String? = nil
    @State private var prFetchScript = ""
    @State private var skipLocalAPKScan = false
    @State private var disableLocalBuilds = false
    @State private var skin = ""
    @State private var launchOptions = ""
    @State private var launchProfile = ""
    @State private var shownProfile = ""
    @State private var profiles: [String] = []
    @State private var skins: [LaunchSettings.Skin] = LaunchSettings.cachedSkins
    @State private var remoteSandbox = ""
    @State private var remoteTemplate = ""
    @State private var remoteConsent: Bool? = nil
    @State private var savedBanner = false
    @State private var scriptNotice: String? = nil

    private var controller: SessionsController? { (NSApp.delegate as? AppDelegate)?.workbench.sessions }

    private var activeWorkspace: Workspace? {
        if let p = selectedPath, let w = workspaces.first(where: { $0.root.path == p }) { return w }
        return workspaces.first
    }

    private func reload() {
        workspaces = controller?.workspaces ?? []
        if selectedPath == nil || !workspaces.contains(where: { $0.root.path == selectedPath }) {
            selectedPath = workspaces.first?.root.path
        }
        loadFields()
    }

    private func loadFields() {
        guard let ws = activeWorkspace else { return }
        moduleSpec = ws.module ?? ""
        discoveredApps = AndroidProject.cachedApps(in: ws.root) ?? []
        let root = ws.root
        if AndroidProject.cachedApps(in: root) == nil {
            AndroidProject.probe(root) {
                if activeWorkspace?.root.path == root.path {
                    discoveredApps = AndroidProject.cachedApps(in: root) ?? []
                }
            }
        }
        ciArtifact = ws.ci.artifact
        ciAPK = ws.ci.apk
        ciWorkflow = ws.ci.workflow
        ciURL = ws.ci.url
        ciFetch = ws.ci.fetch
        ciNotice = nil
        prFetchScript = ws.prFetchScript
        skipLocalAPKScan = ws.skipLocalAPKScan
        disableLocalBuilds = ws.disableLocalBuilds
        skin = ws.skin
        launchOptions = ws.launchOptions
        launchProfile = ws.launchProfile
        shownProfile = ws.launchProfile
        profiles = ((try? LaunchProfiles.all()) ?? [:]).keys.sorted()
        LaunchSettings.loadSkins { skins = $0 }
        remoteSandbox = ws.remote.sandbox
        remoteTemplate = ws.remote.template
        remoteConsent = ws.remote.consent
        scriptNotice = nil
    }

    private func save() {
        guard let c = controller, let ws = activeWorkspace,
              let i = c.workspaces.firstIndex(where: { $0.root.path == ws.root.path }) else { return }
        let trimmedMod = moduleSpec.trimmingCharacters(in: .whitespacesAndNewlines)
        let newMod = trimmedMod.isEmpty ? nil : trimmedMod
        let moduleChanged = c.workspaces[i].module != newMod
        let scanChanged = c.workspaces[i].skipLocalAPKScan != skipLocalAPKScan
        let disableChanged = c.workspaces[i].disableLocalBuilds != disableLocalBuilds
        c.workspaces[i].ci.artifact = ciArtifact.trimmingCharacters(in: .whitespacesAndNewlines)
        c.workspaces[i].ci.apk = ciAPK.trimmingCharacters(in: .whitespacesAndNewlines)
        c.workspaces[i].ci.workflow = ciWorkflow.trimmingCharacters(in: .whitespacesAndNewlines)
        c.workspaces[i].ci.url = ciURL.trimmingCharacters(in: .whitespacesAndNewlines)
        c.workspaces[i].ci.fetch = ciFetch.trimmingCharacters(in: .whitespacesAndNewlines)
        c.workspaces[i].prFetchScript = prFetchScript.trimmingCharacters(in: .whitespacesAndNewlines)
        c.workspaces[i].remote.sandbox = remoteSandbox.trimmingCharacters(in: .whitespacesAndNewlines)
        c.workspaces[i].remote.template = remoteTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        c.store.saveWorkspaces(c.workspaces)
        c.setLaunch(skin: skin, options: launchOptions.trimmingCharacters(in: .whitespacesAndNewlines), for: ws.root)
        if launchProfile != shownProfile { c.setLaunchProfile(launchProfile, for: ws.root); shownProfile = launchProfile }   // an agent may have set one meanwhile
        if moduleChanged { c.setAppModule(newMod, for: ws.root, silent: true) }
        if scanChanged { c.setSkipLocalAPKScan(skipLocalAPKScan, for: ws.root, silent: true) }
        if disableChanged { c.setDisableLocalBuilds(disableLocalBuilds, for: ws.root, silent: true) }
        c.onChange?()
        workspaces = c.workspaces
        savedBanner = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { savedBanner = false }
    }

    private func choosePRScript() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Choose a local executable script that fetches or links an APK for a PR."
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !FileManager.default.isExecutableFile(atPath: url.path) {
            scriptNotice = "\(url.lastPathComponent) is not executable yet (run chmod +x)."
        } else {
            scriptNotice = nil
        }
        prFetchScript = url.path
        save()
    }

    private func chooseCIFetchScript() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Choose a program of yours that fetches the APK CI built for a commit."
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ciNotice = FileManager.default.isExecutableFile(atPath: url.path) ? nil : "\(url.lastPathComponent) is not executable yet (run chmod +x)."
        ciFetch = url.path
        save()
    }

    private func createCIFetchScriptTemplate() {
        guard let ws = activeWorkspace else { return }
        do {
            let url = try PRFetchScript.createTemplate(for: ws.root.lastPathComponent, suffix: "ci-apk", text: CIFetchScript.template)
            ciFetch = url.path
            ciNotice = "Created \(url.lastPathComponent): edit it with the command that fetches the APK."
            save()
            NSWorkspace.shared.open(url)
        } catch {
            ciNotice = "Could not create starter script: \(error.localizedDescription)"
        }
    }

    private func createPRScriptTemplate() {
        guard let ws = activeWorkspace else { return }
        do {
            let url = try PRFetchScript.createTemplate(for: ws.root.lastPathComponent)
            prFetchScript = url.path
            scriptNotice = "Created \(url.lastPathComponent) — edit it with your download/link command."
            save()
            NSWorkspace.shared.open(url)
        } catch {
            scriptNotice = "Could not create starter script: \(error.localizedDescription)"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Build Recipes")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SettingsTheme.ink)
                    Text("Configure GitHub Actions CI and boat.dev remote builds per repository.")
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsTheme.mute)
                }
                Spacer()
                if !workspaces.isEmpty {
                    Picker("", selection: Binding(
                        get: { activeWorkspace?.root.path ?? "" },
                        set: { selectedPath = $0; loadFields() }
                    )) {
                        ForEach(workspaces, id: \.root.path) { ws in
                            Text(ws.root.lastPathComponent).tag(ws.root.path)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
            }

            if activeWorkspace == nil {
                SettingsCard {
                    Text("No repositories added yet. Connect a Git repository from the sidebar or stage to configure CI and remote build recipes.")
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsTheme.mute)
                }
            } else {
                SettingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Android App & Module")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(SettingsTheme.ink)
                            Text(discoveredApps.count > 1
                                 ? "This repository has \(discoveredApps.count) Android apps. Choose which one to build and run."
                                 : "Leave blank to auto-detect, or set a Gradle module (e.g. :app or consumer/:app).")
                                .font(.system(size: 11.5))
                                .foregroundStyle(SettingsTheme.mute)
                        }
                        Spacer()
                        if discoveredApps.count > 1 {
                            Picker("", selection: $moduleSpec) {
                                ForEach(discoveredApps, id: \.id) { target in
                                    Text(target.displayName).tag(target.id)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 200)
                        }
                    }
                    field("Gradle module / composite target", text: $moduleSpec, placeholder: "Auto-detect (e.g. :app or consumer/:app)")
                }

                SettingsCard {
                    Text("Local APK Search & Builds")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(SettingsTheme.ink)
                    Toggle(isOn: $skipLocalAPKScan) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Skip local APK scan")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsTheme.ink)
                            Text("Don't walk local build/outputs/apk directories or watch Gradle outputs. Rely on your PR script or linked APKs.")
                                .font(.system(size: 11))
                                .foregroundStyle(SettingsTheme.mute)
                        }
                    }
                    .toggleStyle(.switch)
                    Toggle(isOn: $disableLocalBuilds) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Disable local Gradle builds")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsTheme.ink)
                            Text("Never run ./gradlew locally for this repository (including automatic main-branch builds).")
                                .font(.system(size: 11))
                                .foregroundStyle(SettingsTheme.mute)
                        }
                    }
                    .toggleStyle(.switch)
                }

                SettingsCard {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Simulator Skin & Launch Options")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(SettingsTheme.ink)
                        Text("Every simulator of this repository (main, sessions, pull requests, agents) starts with these. A running one takes a new skin now, new options when it next launches.")
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsTheme.mute)
                    }
                    HStack(spacing: 8) {
                        Text("Skin")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(SettingsTheme.mute)
                        Picker("", selection: $skin) {
                            Text("None (plain screen)").tag("")
                            ForEach(skins, id: \.name) { s in Text(s.label).tag(s.name) }
                            if !skin.isEmpty, !skins.contains(where: { $0.name == skin }) { Text("\(skin) (not found)").tag(skin) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                        Button("Add Skin…") {
                            LaunchSettings.chooseAndAddSkin(for: SettingsWindow.shared.window) { name in
                                skins = LaunchSettings.cachedSkins
                                if let name { skin = name }
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(SettingsTheme.ink)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.09)))
                        Spacer()
                    }
                    field("Custom apksim options", text: $launchOptions, placeholder: "e.g. --appearance dark --locale de-DE --network-profile 3g")
                    let dropped = LaunchSettings.sanitized(LaunchSettings.tokens(launchOptions)).dropped
                    if !dropped.isEmpty {
                        Text("Left out (Greenroom sets these itself): " + dropped.joined(separator: ", "))
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsTheme.warning)
                    }
                    if !profiles.isEmpty || !launchProfile.isEmpty {   // an agent saves them (launch_settings)
                        HStack(spacing: 8) {
                            Text("Launch profile")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(SettingsTheme.mute)
                            Picker("", selection: $launchProfile) {
                                Text("None").tag("")
                                ForEach(profiles, id: \.self) { Text($0).tag($0) }
                                if !launchProfile.isEmpty, !profiles.contains(launchProfile) { Text("\(launchProfile) (not found)").tag(launchProfile) }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 260)
                            Spacer()
                        }
                    }
                }

                SettingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("PR APK Script (Artifactory / Custom Storage)")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(SettingsTheme.ink)
                            Text("Greenroom never accesses Artifactory directly. Your local script runs with your credentials, receives GREENROOM_PR_NUMBER / GREENROOM_SHA / GREENROOM_REF, and writes to $GREENROOM_OUT or prints GREENROOM_APK=/path/to/app.apk.")
                                .font(.system(size: 11))
                                .foregroundStyle(SettingsTheme.mute)
                        }
                        Spacer()
                    }
                    HStack(spacing: 8) {
                        field("Local executable script path", text: $prFetchScript, placeholder: "/path/to/fetch-pr-apk.sh")
                        VStack(spacing: 4) {
                            Spacer().frame(height: 15)
                            HStack(spacing: 6) {
                                Button("Choose…") { choosePRScript() }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(SettingsTheme.ink)
                                    .padding(.horizontal, 9).padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.09)))
                                Button("Create Template…") { createPRScriptTemplate() }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(SettingsTheme.ink)
                                    .padding(.horizontal, 9).padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.09)))
                            }
                        }
                    }
                    if let scriptNotice {
                        Text(scriptNotice)
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsTheme.warning)
                    }
                }

                SettingsCard {
                    Text("GitHub Actions CI Recipe")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(SettingsTheme.ink)
                    HStack(spacing: 12) {
                        field("Artifact name", text: $ciArtifact, placeholder: "e.g. app-debug-apk")
                        field("APK glob pattern", text: $ciAPK, placeholder: "*.apk")
                    }
                    field("Dispatch workflow (optional)", text: $ciWorkflow, placeholder: "ci.yml (needs workflow_dispatch)")
                    Divider().overlay(SettingsTheme.stroke)
                    // Another store than GitHub's artifacts (issue 197): an address the recipe fills in, or a program.
                    VStack(alignment: .leading, spacing: 2) {
                        Text("APK in another store")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(SettingsTheme.ink)
                        Text("When CI leaves the APK somewhere other than GitHub's artifacts. The recipe fills in {run_number}, {run_id}, {run_attempt}, {workflow}, {sha}, {short_sha}, {branch}, {pr}, {repo} and {variant}, and fetches https://, s3://, gs:// or a path with your own tools and sign-ins. Several addresses are tried in order; one that names something a commit has none of (a {pr}) is left out. A script fetches from any other store.")
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsTheme.mute)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    field("Artifact address", text: $ciURL, placeholder: "https://builds.example.com/android/{run_number}/app-debug.apk")
                    HStack(spacing: 8) {
                        field("Artifact script (optional)", text: $ciFetch, placeholder: "/path/to/fetch-ci-apk.sh")
                        VStack(spacing: 4) {
                            Spacer().frame(height: 15)
                            HStack(spacing: 6) {
                                Button("Choose…") { chooseCIFetchScript() }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(SettingsTheme.ink)
                                    .padding(.horizontal, 9).padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.09)))
                                Button("Create Template…") { createCIFetchScriptTemplate() }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(SettingsTheme.ink)
                                    .padding(.horizontal, 9).padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.09)))
                            }
                        }
                    }
                    if let ciNotice {
                        Text(ciNotice)
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsTheme.warning)
                    }
                }

                SettingsCard {
                    HStack {
                        Text("Remote Builder (boat.dev)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(SettingsTheme.ink)
                        Spacer()
                        Button("Copy Setup Script") { RemoteBuilder.copy() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(SettingsTheme.ink)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.09)))
                    }
                    HStack(spacing: 12) {
                        field("Sandbox ID", text: $remoteSandbox, placeholder: "Resumed & stopped per build")
                        field("Template snapshot", text: $remoteTemplate, placeholder: "Snapshot id to create from")
                    }
                    Divider().overlay(SettingsTheme.stroke)
                    HStack {
                        let allowed = remoteConsent == true
                        Text("Source upload consent: ")
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsTheme.mute)
                        + Text(allowed ? "Allowed for this repo" : "Not granted")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(allowed ? SettingsTheme.accent : SettingsTheme.warning)
                        Spacer()
                        if allowed, let root = activeWorkspace?.root.path {
                            Button("Revoke") {
                                controller?.setRemoteConsent(nil, forRoot: root)
                                reload()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(SettingsTheme.record)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(SettingsTheme.record.opacity(0.16)))
                        }
                    }
                }

                HStack {
                    if savedBanner {
                        Text("Saved ✓")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(SettingsTheme.accent)
                    }
                    Spacer()
                    Button("Save Changes") { save() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SettingsTheme.onAccent)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SettingsTheme.accent))
                }
            }
        }
        .onAppear(perform: reload)
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(SettingsTheme.mute)
            TextField(label, text: text, prompt: Text(placeholder))
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(SettingsTheme.ink)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(SettingsTheme.wellFill))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
