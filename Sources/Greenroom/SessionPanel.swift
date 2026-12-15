import AppKit
import AVKit
import SwiftUI

// The session panel and the loop strip (docs/AGENT-FIRST-SPEC.md, A6), drawn from what ReviewController worked out.

struct PanelButton: ButtonStyle {
    enum Kind { case primary, plain, danger }
    var kind: Kind = .plain
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = kind == .primary ? SettingsTheme.accent : Color.white.opacity(configuration.isPressed ? 0.16 : 0.09)
        let ink: Color = kind == .primary ? SettingsTheme.onAccent : (kind == .danger ? SettingsTheme.record : SettingsTheme.ink)
        return configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
    }
}

private struct Card<Content: View>: View {
    let content: Content
    let tint: Color?
    init(tint: Color? = nil, @ViewBuilder content: () -> Content) {
        self.tint = tint
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(tint == nil ? 0 : 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, tint == nil ? 15 : 0)
            .background {
                if let tint {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tint.opacity(0.085))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(tint.opacity(0.22)))
                } else {
                    Rectangle().fill(SettingsTheme.stroke).frame(height: 1).frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
    }
}

private func heading(_ text: String) -> some View {
    Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(SettingsTheme.mute)
}

struct SessionPanelView: View {
    @ObservedObject var model: SessionPanelModel
    @FocusState private var writing: Bool
    @State private var previousOpen = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let s = model.state {
                if model.page.isBrief {
                    GeometryReader { space in
                        ScrollView {
                            SessionBrief(model: model, session: s)
                                .frame(minHeight: max(0, space.size.height - 14), alignment: .top)
                                .padding(.horizontal, 18).padding(.bottom, 14)
                        }
                    }
                    BriefFooter(model: model, session: s)
                } else {
                    ScrollViewReader { scroll in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 14) {
                                if model.page == .details {
                                    if !s.progress.isEmpty { progress(s) }
                                    if !s.previous.isEmpty { previous(s) }
                                    spec(s).id("spec")
                                    if model.merge.number != nil || !model.merge.blocked.isEmpty { pull } else if model.merge.none { noPull }
                                    if !s.calls.isEmpty { activity(s) }
                                } else {
                                    verdict(s).id("verdict")
                                    if let w = s.walkthrough, !s.offersWalkthrough { walkthrough(w) }
                                    ForEach(s.scripts) { proposed($0) }
                                    ForEach(s.reads) { asked($0) }
                                    if !s.criteria.isEmpty { acceptance(s).id("checks") }
                                    briefLinks
                                    tell(s).id("tell")
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.bottom, 14)
                        }
                        .id(s.worktree + model.page.rawValue)
                        // Request Changes with nothing written: the comment box comes to the person, cursor in it.
                        .onChange(of: model.askingChanges) {
                            guard model.askingChanges else { return }
                            withAnimation(.easeInOut(duration: 0.2)) { scroll.scrollTo("tell", anchor: .bottom) }
                            writing = true
                        }
                        .onChange(of: model.scrollRequest?.nonce) {
                            guard let target = model.scrollRequest?.id else { return }
                            withAnimation(.easeInOut(duration: 0.2)) { scroll.scrollTo(target, anchor: .top) }
                        }
                    }
                }
                if s.canAnswer && model.page == .review { answer(s) }
            } else if let w = model.loose {
                // A walkthrough on a simulator with no session: its card alone (#238).
                ScrollView(.vertical, showsIndicators: false) {
                    walkthrough(w).padding(.horizontal, 12).padding(.bottom, 14)
                }
            } else {
                Text("Choose a session to see what its agent set out to do, what it checked, and to answer it.")
                    .font(.system(size: 12)).foregroundStyle(SettingsTheme.mute)
                    .padding(16)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(SettingsTheme.stage).overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(SettingsTheme.cardFill)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }

    private var headerTitle: String {
        if model.loose != nil { return "Walkthrough" }
        if model.page == .review && model.state?.canAnswer != true { return "Session" }
        return model.page.rawValue
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                if model.state != nil && model.page != .review {
                    Button { model.show(.review) } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.plain).accessibilityLabel("Back to session")
                }
                Text(headerTitle)
                    .font(.system(size: 16, weight: .semibold))
                Spacer(minLength: 2)
                if model.state != nil && model.page == .review {
                    Button { model.show(.details) } label: {
                        HStack(spacing: 4) { Text("Details"); Image(systemName: "chevron.right").font(.system(size: 10)) }
                    }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                    .help("Session progress, previous builds, spec, pull request and activity")
                }
                Button { model.onAllAgents?() } label: { Image(systemName: "person.2") }
                    .buttonStyle(.plain).help("All agents").accessibilityLabel("All agents")
                Button { model.onClose?() } label: { Image(systemName: "xmark").font(.system(size: 10.5, weight: .semibold)) }
                    .buttonStyle(.plain).frame(width: 22, height: 22).background(Circle().fill(Color.white.opacity(0.07)))
                    .accessibilityLabel("Close")
            }
            .foregroundStyle(SettingsTheme.ink)
            if let s = model.state {
                Rectangle().fill(SettingsTheme.stroke).frame(height: 1)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        let name = s.sessionName.isEmpty ? s.title : s.sessionName
                        if let host = s.host {
                            Button { model.onOpenThread?() } label: {
                                HStack(spacing: 6) {
                                    Text(name).lineLimit(2)
                                    Image(systemName: "arrow.up.right").font(.system(size: 10))
                                }
                            }
                            .buttonStyle(.plain).help("Open in " + host)
                        } else { Text(name).lineLimit(2) }
                        HStack(spacing: 6) {
                            Image(nsImage: HarnessIcon.image(s.harness))
                                .foregroundStyle(Color(nsColor: HarnessIcon.color(s.harness)))
                                .accessibilityLabel(s.harness ?? "Project").help(s.harness ?? "Project")
                            Text(s.repository).lineLimit(1).truncationMode(.middle)
                        }
                        .font(.system(size: 12)).foregroundStyle(SettingsTheme.mute)
                    }
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(SettingsTheme.ink)
                    Spacer(minLength: 2)
                    if !s.sha.isEmpty {
                        Text(s.sha).font(.system(size: 11, design: .monospaced)).foregroundStyle(SettingsTheme.mute)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.075)))
                            .accessibilityLabel("Latest commit \(s.sha)").help(s.title).fixedSize()
                    }
                }
                if model.page == .details && s.title != s.sessionName {
                    Label(s.title, systemImage: "arrow.triangle.branch")
                        .font(.system(size: 12)).foregroundStyle(SettingsTheme.mute).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
    }

    private var briefLinks: some View {
        HStack(spacing: 16) {
            Button { model.show(.task) } label: { Label("Task brief", systemImage: "doc.text") }
                .help("Prepare a task prompt for a harness")
            Button { model.show(.opinion) } label: { Label("Second opinion", systemImage: "doc.on.doc") }
                .help("Prepare a clean review brief for a fresh conversation")
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Color(nsColor: Design.building))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func answer(_ s: SessionPanelState) -> some View {
        let changes = s.failedChecks > 0 || model.askingChanges || !model.draft.isEmpty || model.pin != nil
        let passed = s.passedChecks > 0 && !s.offersWalkthrough && s.walkthrough?.active != true
        return VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(SettingsTheme.stroke).frame(height: 1)
            Text("The agent gets your feedback with its review answer or when it next checks in.")
                .font(.system(size: 11)).foregroundStyle(SettingsTheme.mute).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Approve") { model.onApprove?() }
                    .buttonStyle(PanelButton(kind: passed && !changes ? .primary : .plain))
                    .help("Approve this commit. An unsent draft stays here.")
                Button { model.onRequestChanges?() } label: {
                    Text("Request Changes").frame(maxWidth: .infinity)
                }
                .buttonStyle(PanelButton(kind: changes ? .primary : .plain))
                .disabled(model.askingChanges && model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Include your draft and pinned view with the request")
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 16)
    }

    // MARK: Where it stands, and the person's answer

    private func tone(_ s: SessionPanelState) -> Color {
        switch s.verdict {
        case .asked, .ready:
            if s.failedChecks > 0 { return Color(nsColor: Design.failure) }
            return s.passedChecks > 0 ? SettingsTheme.accent : SettingsTheme.warning
        case .approved: return SettingsTheme.accent
        case .changes: return SettingsTheme.warning
        case .none: return s.kind == .failed ? Color(nsColor: Design.failure) : Color(nsColor: s.group.color)
        }
    }

    private func symbol(_ s: SessionPanelState) -> String {
        switch s.verdict {
        case .asked, .ready:
            if s.failedChecks > 0 { return "exclamationmark.circle" }
            return s.passedChecks > 0 ? "checkmark.circle" : "clock"
        case .approved: return "checkmark.circle"
        case .changes: return "exclamationmark.bubble"
        case .none:
            switch s.kind {
            case .building: return "shippingbox"
            case .failed, .needs: return "exclamationmark.circle"
            default: return "circle"
            }
        }
    }

    private func verdict(_ s: SessionPanelState) -> some View {
        Card(tint: tone(s)) {
            HStack(spacing: 7) {
                Image(systemName: symbol(s)).font(.system(size: 15, weight: .medium))
                Text(s.headline).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !s.elapsed.isEmpty {
                    Text(s.elapsed).font(.system(size: 12).monospacedDigit()).fixedSize()
                        .accessibilityLabel("Building for \(s.elapsed)")
                } else if !s.checkCount.isEmpty {
                    Text(s.checkCount).font(.system(size: 12).monospacedDigit()).fixedSize()
                        .accessibilityLabel(s.line)
                }
            }
            .foregroundStyle(tone(s))
            if !s.summary.isEmpty {
                Text(s.summary).font(.system(size: 13)).lineSpacing(2).foregroundStyle(SettingsTheme.ink.opacity(0.86)).fixedSize(horizontal: false, vertical: true)
            }
            if !s.errorDetails.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(s.errorDetails.enumerated()), id: \.offset) { _, l in
                        Text(l).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(SettingsTheme.ink.opacity(0.86)).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .textSelection(.enabled)
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(SettingsTheme.wellFill))
                .accessibilityLabel("What went wrong")
            }
            if !s.errorAction.isEmpty {
                Button(s.errorAction) { model.onOpenError?() }
                    .buttonStyle(PanelButton())
                    .help(s.errorAction == "Open CI Run" ? "Open the failed run on GitHub, in your browser" : "The whole log of the build that failed")
            }
            if s.offersWalkthrough {
                Button { model.onWalkthroughReplay?() } label: { Label("Start walkthrough", systemImage: "play.fill") }
                    .buttonStyle(PanelButton(kind: .primary))
                    .help("Walk the path the agent verified, on the simulator, at your own pace")
            }
            if let ch = s.changes {
                HStack(spacing: 6) {
                    Image(systemName: ch.crashes > 0 ? "exclamationmark.triangle.fill" : "plusminus")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ch.crashes > 0 ? SettingsTheme.record : (ch.hasDiff ? SettingsTheme.warning : SettingsTheme.mute))
                    Text(ch.line)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ch.crashes > 0 ? SettingsTheme.record : SettingsTheme.ink.opacity(0.86))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Changes…") { model.onOpenChanges?() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(SettingsTheme.accent)
                        .help(ch.detail.isEmpty ? "Open Changes for this session (⌘D)" : ch.detail)
                }
            }
            if !s.answerNote.isEmpty {
                Text(s.answerNote).font(.system(size: 11)).foregroundStyle(SettingsTheme.mute)
            }
        }
    }

    // MARK: The loop, a step a line

    private func progress(_ s: SessionPanelState) -> some View {
        Card {
            heading("Session progress")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(s.progress.enumerated()), id: \.element.id) { i, step in
                    Button { model.onStep?(step.name) } label: { StepRow(step: step, last: i == s.progress.count - 1) }
                        .buttonStyle(.plain)
                        .help("Open what \(step.name) is about")
                }
            }
        }
    }

    private func previous(_ s: SessionPanelState) -> some View {
        Card {
            Button { previousOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(SettingsTheme.mute)
                    heading("Previous builds")
                    Spacer()
                    Image(systemName: previousOpen ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(SettingsTheme.mute)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(previousOpen ? "Previous builds, shown" : "Previous builds, hidden")
            if previousOpen {
                ForEach(s.previous) { p in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(p.sha).font(.system(size: 12, design: .monospaced)).foregroundStyle(SettingsTheme.ink)
                            Spacer(minLength: 4)
                            // Neutral on purpose: a build the session moved on from is not a failure of the session.
                            Text(p.label).font(.system(size: 11, weight: .semibold)).foregroundStyle(SettingsTheme.mute)
                                .padding(.horizontal, 6).frame(height: 16)
                                .background(Capsule().fill(Color.white.opacity(0.08)))
                        }
                        Text(p.reason).font(.system(size: 11)).foregroundStyle(SettingsTheme.mute).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func walkthrough(_ w: SessionPanelState.Walkthrough) -> some View {
        Card {
            HStack(spacing: 6) {
                heading("Walkthrough" + (w.place.isEmpty ? "" : " " + w.place))
                Spacer()
                Text(w.status).font(.system(size: 10.5, weight: .medium)).foregroundStyle(w.active ? SettingsTheme.accent : SettingsTheme.mute)
            }
            if !w.title.isEmpty {
                Text(w.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(SettingsTheme.ink).fixedSize(horizontal: false, vertical: true)
            }
            if !w.note.isEmpty {
                // The step's label, as its note on the screen says it; the body under it says the rest.
                Text(w.note).font(.system(size: 12, weight: w.body.isEmpty ? .regular : .semibold)).foregroundStyle(SettingsTheme.ink.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !w.body.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(w.body.enumerated()), id: \.offset) { _, b in narration(b) }
                }
                .textSelection(.enabled)
            }
            if let url = w.before {
                before(url)
            }
            HStack(spacing: 8) {
                if w.active {
                    Button(w.step >= w.total ? "Done" : "Next Step") { model.onWalkthroughNext?() }
                        .buttonStyle(PanelButton(kind: .primary))
                        .help("Advance the agent's guided walkthrough on the simulator")
                    Button("Dismiss") { model.onWalkthroughDismiss?() }
                        .buttonStyle(PanelButton())
                        .help("Close the guided walkthrough overlay")
                } else if w.canReplay {
                    Button("Replay Walkthrough") { model.onWalkthroughReplay?() }
                        .buttonStyle(PanelButton())
                        .help("Start the agent's guided walkthrough again from step 1")
                }
            }
        }
    }

    @ViewBuilder private func narration(_ b: Narration.Block) -> some View {
        let words = SettingsTheme.ink.opacity(0.86)
        switch b.kind {
        case .paragraph:
            Text(b.text).font(.system(size: 12)).foregroundStyle(words).fixedSize(horizontal: false, vertical: true)
        case .heading:
            Text(b.text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(SettingsTheme.ink).fixedSize(horizontal: false, vertical: true)
        case .item(let marker):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).font(.system(size: 12).monospacedDigit()).foregroundStyle(SettingsTheme.mute)
                Text(b.text).font(.system(size: 12)).foregroundStyle(words).fixedSize(horizontal: false, vertical: true)
            }
        case .quote:
            Text(b.text).font(.system(size: 12)).italic().foregroundStyle(SettingsTheme.mute).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 8)
                .overlay(alignment: .leading) { Capsule().fill(SettingsTheme.stroke).frame(width: 2) }
        case .code:
            Text(b.text).font(.system(size: 11, design: .monospaced)).foregroundStyle(words).fixedSize(horizontal: false, vertical: true)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(SettingsTheme.wellFill))
        }
    }

    /// The screen before the change, for the person to hold beside the simulator's: a click opens it full size.
    @ViewBuilder private func before(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("BEFORE").font(.system(size: 9.5, weight: .semibold)).kerning(0.5).foregroundStyle(SettingsTheme.mute)
            if let shown = model.before, shown.url == url {
                Button { model.onOpenBefore?(url) } label: {
                    // The outline is round the picture, not the room beside a tall one: a phone's screen is given its
                    // own size, at most 320 points high (in a scroll view, fitting alone takes the whole width).
                    let size = shown.image.size, aspect = size.height > 0 ? size.width / size.height : 1
                    let high = aspect < 1 ? min(320, 290 / aspect) : nil
                    Image(nsImage: shown.image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: high.map { $0 * aspect }, height: high)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .help("Open the picture of the screen before, full size")
                .accessibilityLabel("The screen before the change")
            } else {
                Text(url.lastPathComponent).font(.system(size: 10.5)).foregroundStyle(SettingsTheme.mute).lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.top, 2)
    }

    private func proposed(_ p: ScriptProposal) -> some View {
        Card {
            heading("Script for your approval")
            Text(p.name).font(.system(size: 12.5, weight: .semibold, design: .monospaced)).foregroundStyle(SettingsTheme.ink)
            Text(p.why).font(.system(size: 12)).foregroundStyle(SettingsTheme.ink.opacity(0.86)).fixedSize(horizontal: false, vertical: true)
            Button("Review Script…") { ScriptReviewWindow.show(p) }
                .buttonStyle(PanelButton(kind: .primary))
                .help("Read all of it, and choose which of your variables it gets")
        }
    }

    /// A running script asks to read a field its proposal named and the person left unticked: answered here in a click.
    private func asked(_ r: ScriptReadRequests.Request) -> some View {
        Card {
            heading("A script asks to read")
            Text("\(r.read.field) from \(r.read.address)").font(.system(size: 12.5, weight: .semibold, design: .monospaced)).foregroundStyle(SettingsTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(ScriptReadRequests.question(r)).font(.system(size: 12)).foregroundStyle(SettingsTheme.ink.opacity(0.86)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Allow for \(r.script)") { ScriptReadRequests.answer(r.id, allow: true) }
                    .buttonStyle(PanelButton(kind: .primary))
                    .help("It reads this one field from now on; the run that asked goes on")
                Button("Don't Allow") { ScriptReadRequests.answer(r.id, allow: false) }
                    .buttonStyle(PanelButton())
                    .help("The run that asked is told no, and so is every run of it as approved until Greenroom quits")
            }
        }
    }

    private var pull: some View {
        Card {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                heading("Pull request")
                Spacer()
                if model.merge.number != nil {
                    Button("Open on GitHub") { model.onOpenPull?() }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(SettingsTheme.accent)
                }
            }
            if let n = model.merge.number {
                Text("#\(n) \(model.merge.title)").font(.system(size: 12, weight: .medium)).foregroundStyle(SettingsTheme.ink).lineLimit(2)
            }
            if !model.merge.detail.isEmpty {
                Text(model.merge.detail).font(.system(size: 11)).foregroundStyle(SettingsTheme.mute).fixedSize(horizontal: false, vertical: true)
            }
            if !model.merge.blocked.isEmpty {
                Text(model.merge.blocked).font(.system(size: 11)).foregroundStyle(model.merge.merged ? SettingsTheme.accent : SettingsTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.merge.posted.isEmpty {
                Button(model.merge.posted) { model.onOpenPosted?() }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(SettingsTheme.mute)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("Open the comment on GitHub")
            }
            HStack(spacing: 8) {
                if model.merge.canMerge || model.merge.busy {
                    Button(model.merge.busy ? "Merging…" : "Merge…") { model.onMerge?() }
                        .buttonStyle(PanelButton())
                        .disabled(model.merge.busy)
                        .help("Merge this pull request as your GitHub account. Only you can: no agent tool does.")
                }
                if model.merge.canPost || model.merge.posting {
                    Button(model.merge.posting ? "Posting…" : "Post What Was Checked") { model.onPost?() }
                        .buttonStyle(PanelButton())
                        .fixedSize()
                        .disabled(model.merge.posting)
                        .help("Adds a comment to the pull request as your GitHub account: the spec, each criterion's result and your answer for this commit. Not your comments to the agent, nor any recording.")
                }
            }
        }
    }

    private var noPull: some View {
        Card {
            heading("Pull request")
            Text("This branch has no pull request yet, so there is nothing to merge.").font(.system(size: 11.5)).foregroundStyle(SettingsTheme.mute)
                .fixedSize(horizontal: false, vertical: true)
            Button("Ask the Agent for One") { model.onAskForPull?() }
                .buttonStyle(PanelButton())
                .help("Sends the agent a comment asking it to open a pull request for this branch")
        }
    }

    // MARK: The spec

    private func spec(_ s: SessionPanelState) -> some View {
        Card {
            HStack(spacing: 6) {
                heading("Spec")
                Spacer()
                Button(s.specTitle == nil ? "Attach PRD / Jira…" : "Replace…") { model.onAttachExternalSpec?() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(SettingsTheme.accent)
                    .help("Attach a spec from a PRD, ERD, Jira ticket, pasted Markdown, or local file")
            }
            if let title = s.specTitle {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(SettingsTheme.ink).fixedSize(horizontal: false, vertical: true)
                if !s.specText.isEmpty {
                    Text(s.specText).font(.system(size: 12)).foregroundStyle(SettingsTheme.ink.opacity(0.86)).fixedSize(horizontal: false, vertical: true)
                }
                if let link = s.specLink {
                    Button(link) { model.onOpen?(link) }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(SettingsTheme.accent).lineLimit(1).truncationMode(.middle)
                }
                if !s.specSource.isEmpty {
                    if s.specFile != nil {
                        Button(s.specSource) { model.onOpenSpecFile?() }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5))
                            .foregroundStyle(s.specSourceWarns ? SettingsTheme.warning : SettingsTheme.accent.opacity(0.9))
                            .lineLimit(2).truncationMode(.middle)
                            .help("Open spec file in your editor")
                    } else {
                        Text(s.specSource).font(.system(size: 10.5)).foregroundStyle(s.specSourceWarns ? SettingsTheme.warning : SettingsTheme.mute)
                            .lineLimit(2).truncationMode(.middle)
                    }
                }
                if !s.reproduction.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("REPRODUCTION").font(.system(size: 9.5, weight: .semibold)).kerning(0.5).foregroundStyle(SettingsTheme.warning)
                        ForEach(Array(s.reproduction.enumerated()), id: \.offset) { idx, step in
                            Text("\(idx + 1). \(step)").font(.system(size: 11)).foregroundStyle(SettingsTheme.ink.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SettingsTheme.warning.opacity(0.08)))
                }
                if s.criteria.isEmpty {
                    Text(s.specSource.hasPrefix("From ") ? "The spec names no criteria: they are the list under a heading \u{201C}Acceptance criteria\u{201D}." : "The agent named no criteria.")
                        .font(.system(size: 11)).foregroundStyle(SettingsTheme.mute).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(s.dropped.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "minus.circle").font(.system(size: 13)).foregroundStyle(SettingsTheme.warning).padding(.top, 1)
                        Text(line).font(.system(size: 11)).foregroundStyle(SettingsTheme.warning).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            } else {
                Text("No spec attached yet. Attach a PRD, ERD, Jira ticket, or worktree spec file—or let the agent call Greenroom's spec tool.")
                    .font(.system(size: 11.5)).foregroundStyle(SettingsTheme.mute).fixedSize(horizontal: false, vertical: true)
                if !s.discoveredSpecs.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(s.discoveredSpecs, id: \.self) { rel in
                            Button("Attach \(rel)") { model.onAttachSpecFile?(rel) }
                                .buttonStyle(PanelButton())
                                .help("Bind this worktree Markdown file as the session's spec")
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    private func acceptance(_ s: SessionPanelState) -> some View {
        Card {
            HStack {
                heading("Acceptance checks")
                Spacer()
                Text(s.criteria.allSatisfy { $0.historical || $0.state == .none } ? "Pending" : "\(s.passedCriteria) of \(s.criteria.count) passed")
                    .font(.system(size: 12))
                    .foregroundStyle(s.passedCriteria == s.criteria.count ? SettingsTheme.accent : SettingsTheme.mute)
            }
            ForEach(s.criteria) { c in criterion(c, canAnswer: s.canAnswer) }
        }
    }

    private func criterion(_ c: SessionPanelState.Criterion, canAnswer: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: c.historical ? "clock" : c.state == .passed ? "checkmark.circle.fill" : (c.state == .failed ? "xmark.circle.fill" : "circle"))
                .font(.system(size: 13))
                .foregroundStyle(c.historical ? SettingsTheme.mute : c.state == .passed ? SettingsTheme.accent : (c.state == .failed ? SettingsTheme.record : SettingsTheme.mute.opacity(0.6)))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.text).font(.system(size: 12)).foregroundStyle(SettingsTheme.ink).fixedSize(horizontal: false, vertical: true)
                if c.state != .none || c.reproduced {
                    Text(c.detail).font(.system(size: 11))
                        .foregroundStyle(!c.historical && c.state == .failed ? Color(nsColor: Design.failure) : SettingsTheme.mute)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                if let pic = c.picture, let img = NSImage(contentsOfFile: pic) {
                    Button { model.onOpenPicture?(c) } label: {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 28, height: 42)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("View the screen captured when this criterion was checked")
                }
                if c.recording != nil {
                    Button { model.onPlay?(c) } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill").font(.system(size: 8))
                            Text(SessionPanelView.clock(c.second ?? 0)).font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(SettingsTheme.ink)
                    .padding(.horizontal, 7).frame(height: 20)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                    .help("Play the recording from just before this check")
                }
                if canAnswer {
                    Button { model.onChallengeCriterion?(c) } label: {
                        Image(systemName: "exclamationmark.bubble")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(SettingsTheme.mute.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Challenge criterion \(c.id + 1)")
                    .help("Challenge this criterion: pre-fills a comment to the agent for criterion #\(c.id + 1)")
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    static func clock(_ seconds: Double) -> String {
        let n = Int(seconds)
        return "\(n / 60):" + String(format: "%02d", n % 60)
    }

    // MARK: Telling the agent

    private func tell(_ s: SessionPanelState) -> some View {
        Card {
            heading("Your feedback")
            ForEach(s.comments) { c in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .top, spacing: 6) {
                        Text(c.text).font(.system(size: 12)).foregroundStyle(SettingsTheme.ink).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        if c.pending {
                            Button { model.onRemove?(c.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                                .buttonStyle(.plain).foregroundStyle(SettingsTheme.mute)
                                .help("Take it back: the agent has not been given it")
                        }
                    }
                    if let pin = c.pin { pinLine(pin, picture: c.picture) }
                    Text(c.status).font(.system(size: 10.5)).foregroundStyle(c.pending ? SettingsTheme.warning : SettingsTheme.mute)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
            }
            TextEditor(text: $model.draft)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .frame(height: 76)
                .padding(5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SettingsTheme.wellFill))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(SettingsTheme.warning, lineWidth: model.askingChanges ? 1.5 : 0))
                .focused($writing)
                .overlay(alignment: .topLeading) {
                    if model.draft.isEmpty {
                        Text(model.askingChanges ? "What should the agent change?" : "What should it change, or know?").font(.system(size: 12)).foregroundStyle(SettingsTheme.mute.opacity(0.7))
                            .padding(.horizontal, 10).padding(.vertical, 6).allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("Comment for the agent")
            if let pin = model.pin {
                pinLine("Pinned to \(ScreenNode.quote(pin.label))" + (pin.screen.isEmpty ? "" : " on \(pin.screen)"), picture: pin.picture)
            }
            HStack(spacing: 8) {
                Button(model.pin != nil ? "Unpin" : (model.pinning ? "Cancel" : "Pin to Screen")) { model.onPin?() }
                    .buttonStyle(PanelButton())
                    .disabled(!s.hasSimulator && model.pin == nil && !model.pinning)
                    .help(s.hasSimulator ? "Click a node on the session's device: the agent gets its name, where it is and a picture"
                                         : "The session's simulator is not running")
                Spacer()
                if !model.askingChanges {
                    Button("Send comment") { model.onSend?() }
                        .buttonStyle(PanelButton(kind: s.canAnswer ? .plain : .primary))
                        .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("The agent hears it with its next call, when its turn ends, or with the answer to its review")
                }
            }
            if model.askingChanges {
                HStack(spacing: 6) {
                    Text("Say what to change, then press Request Changes.").font(.system(size: 11)).foregroundStyle(SettingsTheme.warning)
                    Spacer(minLength: 4)
                    Button("Not now") { model.askingChanges = false }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(SettingsTheme.mute)
                }
            }
            if model.pinning {
                Text("Click what your comment is about on the device.").font(.system(size: 11)).foregroundStyle(SettingsTheme.warning)
            }
        }
    }

    private func pinLine(_ text: String, picture: String?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if let picture, let image = NSImage(contentsOfFile: picture) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 96, maxHeight: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .accessibilityLabel("A picture of it")
            }
            HStack(spacing: 4) {
                Image(systemName: "pin.fill").font(.system(size: 9))
                Text(text).font(.system(size: 10.5)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Color(nsColor: Design.difference))
        }
    }

    // MARK: What the agent did

    private func activity(_ s: SessionPanelState) -> some View {
        Card {
            heading("Last calls")
            ForEach(s.calls) { c in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(c.time).font(.system(size: 10).monospacedDigit()).foregroundStyle(SettingsTheme.mute)
                    Text(c.tool).font(.system(size: 11, weight: .semibold)).foregroundStyle(c.failed ? SettingsTheme.record : SettingsTheme.ink)
                    Text(c.summary).font(.system(size: 11)).foregroundStyle(SettingsTheme.mute).lineLimit(1).truncationMode(.tail)
                }
            }
        }
    }
}

/// One step of the loop in the panel's list: its mark, with a line down to the next, its name, and the reason
/// beside it. Under Build, while the commit's APK is waited for, the APK and the other CI checks have a line each.
private struct StepRow: View {
    let step: SessionPanelState.Step
    let last: Bool

    private var tint: Color { Color(nsColor: LoopStep(name: step.name, state: step.state, detail: "").color) }
    private var symbol: String {
        switch step.state {
        case .done: return "checkmark.circle"
        case .going: return "ellipsis.circle.fill"
        case .failed: return "exclamationmark.circle"
        case .waiting: return "pause.circle.fill"
        case .none: return "circle"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: step.state == .none ? 11 : 15)).foregroundStyle(step.state == .none ? SettingsTheme.mute.opacity(0.5) : tint)
                    .frame(width: 16, height: 16)
                if !last { Rectangle().fill(step.state == .done ? tint.opacity(0.4) : Color.white.opacity(0.16)).frame(width: 1).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(step.name).font(.system(size: 13, weight: step.state == .going || step.state == .failed ? .semibold : .medium))
                        .foregroundStyle(step.state == .none ? SettingsTheme.mute : step.state == .done ? SettingsTheme.ink : tint).fixedSize()
                    Spacer(minLength: 4)
                    Text(step.reason).font(.system(size: 12)).foregroundStyle(step.state == .none ? SettingsTheme.mute : tint)
                        .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                }
                if !step.parts.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(step.parts) { part in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(part.name).font(.system(size: 12)).foregroundStyle(SettingsTheme.ink.opacity(0.86)).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                Text(part.value).font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(part.state == .none ? SettingsTheme.mute : Color(nsColor: LoopStep(name: "", state: part.state, detail: "").color))
                                    .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.03)))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(SettingsTheme.stroke))
                }
            }
            .padding(.bottom, last ? 0 : 14)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([step.name, step.state == .none ? "not yet" : step.state.rawValue, step.reason] + step.parts.map { "\($0.name): \($0.value)" }).joined(separator: ", "))
    }
}

/// Device controls stay available while the inspector is closed. Details holds the six steps.
struct LoopStripView: View {
    @ObservedObject var model: LoopStripModel

    var body: some View {
        HStack(spacing: 7) {
            Text(model.driver.isEmpty ? model.title : model.driver)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(model.take == "Hand Back" ? SettingsTheme.warning : SettingsTheme.ink)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if !model.take.isEmpty {
                Button(model.take) { model.onTake?() }.buttonStyle(PanelButton()).fixedSize()
            }
            Button("Details") { model.onDetails?() }.buttonStyle(PanelButton()).fixedSize()
            Button(model.action) { model.onOpen?() }
                .buttonStyle(PanelButton(kind: model.action == "Review" ? .primary : .plain)).fixedSize()
        }
        .padding(.leading, 12).padding(.trailing, 5).frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: Design.stage).opacity(0.9)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }
}

/// A small window that plays a recording from a given second.
enum MomentPlayer {
    static func window(file: URL, second: Double, title: String) -> NSWindow {
        let player = AVPlayer(url: file)
        let view = AVPlayerView(frame: NSRect(x: 0, y: 0, width: 360, height: 640))
        view.player = player
        view.controlsStyle = .inline
        let w = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        w.contentView = view
        w.appearance = NSAppearance(named: .darkAqua)
        w.center()
        player.seek(to: CMTime(seconds: second, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in player.play() }
        return w
    }
}

/// A small window that shows the still frame captured when a criterion was checked.
enum PictureViewer {
    static func window(file: URL, title: String) -> NSWindow {
        let img = NSImage(contentsOf: file)
        let view = NSHostingView(rootView: VStack(spacing: 0) {
            if let img {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(12)
            }
            HStack {
                Text(file.lastPathComponent).font(.system(size: 11, design: .monospaced)).foregroundStyle(SettingsTheme.mute)
                Spacer()
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    .buttonStyle(PanelButton())
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .frame(minWidth: 360, minHeight: 540)
        .background(Color(nsColor: Design.stage))
        .environment(\.colorScheme, .dark))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 680),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        w.contentView = view
        w.appearance = NSAppearance(named: .darkAqua)
        w.center()
        return w
    }
}
