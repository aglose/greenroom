import AppKit
import SwiftUI

/// What the Summary window shows, copied from `SummaryStore` while the window is open.
@MainActor
final class SummaryModel: ObservableObject {
    @Published var entries: [SummaryEntry] = []
    @Published var issues: [SummaryIssue] = []
    @Published var issuesAt: Date?
    /// GitHub is being asked.
    @Published var asking = false
    /// Why it could not be asked, in gh's words.
    @Published var problem = ""
    @Published var copied = false
    @Published var copiedRetro = false

    func reload() {
        let store = SummaryStore.shared
        let rows = store.entries.sorted { $0.last > $1.last }
        if entries != rows { entries = rows }
        if issues != store.issues { issues = store.issues }
        if issuesAt != store.issuesAt { issuesAt = store.issuesAt }
    }

    func refresh() {
        guard !asking else { return }
        asking = true
        problem = ""
        Task { @MainActor in
            let why = await SummaryStore.shared.refreshIssues()
            self.asking = false
            self.problem = why ?? ""
            self.reload()
        }
    }

    func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(SummaryStore.shared.markdown(), forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.copied = false }
    }

    func copyRetro() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(SummaryStore.shared.retroMarkdown(), forType: .string)
        copiedRetro = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.copiedRetro = false }
    }

    func issues(during e: SummaryEntry) -> Int? { issuesAt == nil ? nil : SummaryStore.shared.issues(during: e).count }
}

/// Window > Summary: what each session took (the person's time on it, the rounds of rework, what the checks
/// missed, the issues filed meanwhile) and the issues filed about Greenroom with how many are solved. Built when
/// first shown, and it follows the store only while it is open.
final class SummaryWindow: NSWindowController, NSWindowDelegate {
    static let shared = SummaryWindow()
    let model = SummaryModel()

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 700),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Summary"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Design.stage
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 820, height: 460)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SummaryView(model: model))
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        model.reload()
        SummaryStore.shared.onChange = { [weak self] in
            guard let self, self.window?.isVisible == true else { return }
            self.model.reload()
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { SummaryStore.shared.onChange = nil }
}

private struct Tile: View {
    let label: String
    let value: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(SettingsTheme.mute).lineLimit(1)
            Text(value).font(.system(size: 24, weight: .semibold).monospacedDigit()).foregroundStyle(SettingsTheme.ink).lineLimit(1).minimumScaleFactor(0.6)
            Text(detail).font(.system(size: 11)).foregroundStyle(SettingsTheme.mute).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 86, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(SettingsTheme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

private struct QuietButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(SettingsTheme.ink)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.09)))
            .opacity(enabled ? 1 : 0.4)
    }
}

struct SummaryView: View {
    @ObservedObject var model: SummaryModel

    // The table's columns after the first, which takes what is left.
    private enum Col {
        static let outcome: CGFloat = 92, time: CGFloat = 150, rework: CGFloat = 96, missed: CGFloat = 104, issues: CGFloat = 64, criteria: CGFloat = 112
    }

    private static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "d MMM"; return f }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    tiles
                    sessions
                    issuesCard
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SettingsTheme.stage)
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Summary").font(.system(size: 20, weight: .semibold)).foregroundStyle(SettingsTheme.ink)
                Text(since).font(.system(size: 12)).foregroundStyle(SettingsTheme.mute)
            }
            Spacer(minLength: 8)
            Button(model.copiedRetro ? "Copied Retro" : "Copy Retro for Skills") { model.copyRetro() }
                .buttonStyle(QuietButton())
                .disabled(model.entries.isEmpty)
                .help("Copies a Markdown summary of check escapes and rework-after-green to improve your specs and skills.")
            Button(model.copied ? "Copied" : "Copy as Markdown") { model.copy() }
                .buttonStyle(QuietButton())
                .disabled(model.entries.isEmpty)
                .help("The table and the totals, for a report. No path of this Mac is in it.")
        }
        .padding(.horizontal, 20)
        .padding(.top, 30)
        .padding(.bottom, 14)
    }

    private var since: String {
        guard let first = model.entries.map(\.first).min() else { return "What each session took, counted on this Mac." }
        return "What each session took, counted on this Mac since \(Self.day.string(from: first))."
    }

    // MARK: The headline numbers

    private var tiles: some View {
        let e = model.entries
        let n = e.count
        let time = e.reduce(0) { $0 + $1.attention }
        let rework = e.reduce(0) { $0 + $1.rework }
        let green = e.reduce(0) { $0 + $1.reworkAfterGreen }
        let missed = e.reduce(0) { $0 + $1.missed }
        let solved = model.issues.filter { !$0.open }.count
        return HStack(alignment: .top, spacing: 10) {
            Tile(label: "Sessions", value: "\(n)", detail: n == 0 ? "None yet" : "\(e.filter { $0.merged != nil }.count) merged, \(e.filter { $0.merged == nil && $0.approved != nil }.count) approved")
            Tile(label: "Your time in Greenroom", value: SummaryStore.time(time), detail: n == 0 || time <= 0 ? "With a session chosen and Greenroom in front" : "\(SummaryStore.time(time / Double(n))) a session")
            Tile(label: "Rework rounds", value: "\(rework)", detail: rework == 0 ? "Times you asked for changes" : "\(green) after every criterion had passed")
            let topEscape = SummaryStore.shared.escapeCounts().first
            let missedDetail = topEscape.map { "Top: \($0.reason.rawValue) (\($0.count))" } ?? "Your own count, set in each row"
            Tile(label: "Missed by the checks", value: "\(missed)", detail: missedDetail)
            Tile(label: "Issues filed about Greenroom", value: model.issuesAt == nil ? "–" : "\(model.issues.count)",
                 detail: model.issuesAt == nil ? "Not asked of GitHub yet" : "\(solved) solved, \(model.issues.count - solved) open")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: A row a session

    private func head(_ text: String, _ width: CGFloat? = nil, help: String) -> some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(0.5).foregroundStyle(SettingsTheme.mute)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .help(help)
    }

    private var sessions: some View {
        let longest = max(model.entries.map(\.attention).max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                head("Session", help: "The spec's title when the session has one, else its branch")
                head("Outcome", Col.outcome, help: "Merged, approved by you, in review, or still in progress")
                head("Your time", Col.time, help: "Minutes this session was the chosen one with Greenroom in front, while you were at the Mac. Time in the agent's own window is not counted.")
                head("Rework", Col.rework, help: "Times you asked for changes")
                head("Missed", Col.missed, help: "Defects you found that the checks had passed: count them here yourself")
                head("Issues", Col.issues, help: "Issues you filed about Greenroom between this session's first and last activity here")
                head("Criteria", Col.criteria, help: "The spec's criteria that passed, as they last stood")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            if model.entries.isEmpty {
                Text("Nothing yet. A session shows here once its agent declares a spec or runs a check, or you spend time on it.")
                    .font(.system(size: 12)).foregroundStyle(SettingsTheme.mute)
                    .padding(.horizontal, 12).padding(.vertical, 18)
            }
            ForEach(model.entries) { e in
                Rectangle().fill(SettingsTheme.stroke).frame(height: 1)
                row(e, longest: longest)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(SettingsTheme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
    }

    private func tone(_ e: SummaryEntry) -> Color {
        if e.merged != nil || e.approved != nil { return SettingsTheme.accent }
        return e.asked > 0 || e.rework > 0 ? SettingsTheme.warning : SettingsTheme.mute
    }

    private func row(_ e: SummaryEntry, longest: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(SettingsTheme.ink).lineLimit(1).truncationMode(.tail)
                    Text("\(e.repository) · \(e.branch) · \(Self.day.string(from: e.first))").font(.system(size: 10.5)).foregroundStyle(SettingsTheme.mute).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    Circle().fill(tone(e)).frame(width: 7, height: 7)
                    Text(e.outcome).font(.system(size: 12)).foregroundStyle(SettingsTheme.ink).lineLimit(1)
                }
                .frame(width: Col.outcome, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Text(SummaryStore.time(e.attention)).font(.system(size: 12).monospacedDigit()).foregroundStyle(SettingsTheme.ink).lineLimit(1)
                    // How it compares with the longest: one thin bar, the value beside it in words.
                    Capsule().fill(SettingsTheme.accent.opacity(0.85))
                        .frame(width: e.attention <= 0 ? 0 : max(4, (Col.time - 10) * CGFloat(e.attention / longest)), height: 4)
                }
                .frame(width: Col.time, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(e.rework)").font(.system(size: 12).monospacedDigit()).foregroundStyle(SettingsTheme.ink)
                    if e.reworkAfterGreen > 0 {
                        Text("\(e.reworkAfterGreen) after all passed").font(.system(size: 10)).foregroundStyle(SettingsTheme.warning).lineLimit(1)
                    }
                }
                .frame(width: Col.rework, alignment: .leading)
                HStack(spacing: 5) {
                    step("minus", "One fewer missed in \(e.title)", disabled: e.missed == 0) { SummaryStore.shared.setMissed(e.id, e.missed - 1) }
                    Text("\(e.missed)").font(.system(size: 12).monospacedDigit()).foregroundStyle(SettingsTheme.ink).frame(minWidth: 18)
                    step("plus", "One more missed in \(e.title)", disabled: false) { SummaryStore.shared.setMissed(e.id, e.missed + 1) }
                }
                .frame(width: Col.missed, alignment: .leading)
                Text(model.issues(during: e).map(String.init) ?? "–").font(.system(size: 12).monospacedDigit()).foregroundStyle(SettingsTheme.ink)
                    .frame(width: Col.issues, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.criteria == 0 ? "–" : "\(e.passed) of \(e.criteria)").font(.system(size: 12).monospacedDigit()).foregroundStyle(SettingsTheme.ink)
                    if e.failed > 0 { Text("\(e.failed) failed").font(.system(size: 10)).foregroundStyle(SettingsTheme.record).lineLimit(1) }
                    else if e.words > 0 { Text("\(e.words) the agent's word").font(.system(size: 10)).foregroundStyle(SettingsTheme.mute).lineLimit(1) }
                }
                .frame(width: Col.criteria, alignment: .leading)
            }
            if e.missed > 0 || e.reworkAfterGreen > 0 || !e.escapes.isEmpty {
                HStack(spacing: 6) {
                    Text("Escape:").font(.system(size: 10, weight: .medium)).foregroundStyle(SettingsTheme.mute)
                    ForEach(EscapeReason.allCases) { reason in
                        let on = e.escapes.contains(reason)
                        Button(reason.rawValue) { SummaryStore.shared.toggleEscape(e.id, reason) }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? SettingsTheme.onAccent : SettingsTheme.mute)
                            .padding(.horizontal, 7)
                            .frame(height: 18)
                            .background(Capsule().fill(on ? SettingsTheme.warning : Color.white.opacity(0.06)))
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .contextMenu {
            if let link = e.link, let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                Button("Open Its Ticket") { NSWorkspace.shared.open(url) }
            }
            Button("Remove from Summary") { SummaryStore.shared.remove(e.id) }
        }
    }

    private func step(_ symbol: String, _ label: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 9, weight: .bold)).frame(width: 20, height: 20) }
            .buttonStyle(.plain)
            .foregroundStyle(SettingsTheme.ink)
            .background(Circle().fill(Color.white.opacity(0.09)))
            .opacity(disabled ? 0.35 : 1)
            .disabled(disabled)
            .accessibilityLabel(label)
    }

    // MARK: The issues

    private static func took(_ seconds: TimeInterval) -> String {
        let h = seconds / 3600
        if h < 1 { return "\(max(1, Int(seconds / 60))) min" }
        if h < 48 { return "\(Int(h.rounded())) h" }
        return "\(Int((h / 24).rounded())) days"
    }

    private var issuesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("ISSUES FILED ABOUT GREENROOM").font(.system(size: 10, weight: .semibold)).kerning(0.5).foregroundStyle(SettingsTheme.mute)
                Spacer(minLength: 8)
                if let at = model.issuesAt {
                    Text("As GitHub said \(ReviewController.ago(at))").font(.system(size: 11)).foregroundStyle(SettingsTheme.mute)
                }
                Button(model.asking ? "Asking GitHub…" : "Refresh") { model.refresh() }
                    .buttonStyle(QuietButton())
                    .disabled(model.asking)
                    .help("Asks GitHub, through gh and your sign-in, for the issues you filed in \(SummaryStore.repository). Only when you press this.")
            }
            if !model.problem.isEmpty {
                Text(model.problem).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.warning).fixedSize(horizontal: false, vertical: true)
            }
            if model.issuesAt == nil {
                Text("Press Refresh to list the issues you filed in \(SummaryStore.repository) and how many are solved. Nothing is asked of GitHub until you do.")
                    .font(.system(size: 12)).foregroundStyle(SettingsTheme.mute).fixedSize(horizontal: false, vertical: true)
            } else if model.issues.isEmpty {
                Text("You have filed none.").font(.system(size: 12)).foregroundStyle(SettingsTheme.mute)
            }
            ForEach(model.issues.prefix(40)) { i in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("#\(i.number)").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(SettingsTheme.mute).frame(width: 44, alignment: .leading)
                    Text(i.title).font(.system(size: 12)).foregroundStyle(SettingsTheme.ink).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text(i.open ? "Open since \(Self.day.string(from: i.created))" : "Solved" + (i.closed.map { " in " + Self.took($0.timeIntervalSince(i.created)) } ?? ""))
                        .font(.system(size: 11)).foregroundStyle(i.open ? SettingsTheme.warning : SettingsTheme.mute).lineLimit(1).fixedSize()
                }
                .contentShape(Rectangle())
                .onTapGesture { if let raw = i.url, let url = URL(string: raw), url.scheme == "https" { NSWorkspace.shared.open(url) } }
                .accessibilityElement(children: .combine)
            }
            if model.issues.count > 40 {
                Text("and \(model.issues.count - 40) older ones").font(.system(size: 11)).foregroundStyle(SettingsTheme.mute)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(SettingsTheme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
    }
}
