import AppKit
import AVKit
import SwiftUI

// The session panel and the loop strip (docs/AGENT-FIRST-SPEC.md, A6), drawn from what ReviewController worked out.

private extension LoopStep {
    var tint: Color { Color(nsColor: color) }
}

private struct PanelButton: ButtonStyle {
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
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(SettingsTheme.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
    }
}

private func heading(_ text: String) -> some View {
    Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(0.6).foregroundStyle(SettingsTheme.mute)
}

struct SessionPanelView: View {
    @ObservedObject var model: SessionPanelModel
    @FocusState private var writing: Bool
    @State private var previousOpen = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let s = model.state {
                ScrollViewReader { scroll in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 10) {
                            verdict(s).id("verdict")
                            progress(s)
                            if let w = s.walkthrough { walkthrough(w, offeredAbove: s.offersWalkthrough) }
                            ForEach(s.scripts) { proposed($0) }
                            ForEach(s.reads) { asked($0) }
                            if model.merge.number != nil || !model.merge.blocked.isEmpty { pull } else if model.merge.none { noPull }
                            spec(s).id("spec")
                            if !s.previous.isEmpty { previous(s) }
                            tell(s).id("tell")
                            if !s.calls.isEmpty { activity(s) }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 14)
                    }
                    // Request Changes with nothing written: the comment box comes to the person, cursor in it.
                    .onChange(of: model.askingChanges) { asking in
                        guard asking else { return }
                        withAnimation(.easeInOut(duration: 0.2)) { scroll.scrollTo("tell", anchor: .bottom) }
                        writing = true
                    }
                    .onChange(of: model.scrollRequest?.nonce) { _ in
                        guard let target = model.scrollRequest?.id else { return }
                        withAnimation(.easeInOut(duration: 0.2)) { scroll.scrollTo(target, anchor: .top) }
                    }
                }
            } else if let w = model.loose {
                // A walkthrough on a simulator with no session: its card alone (#238).
                ScrollView(.vertical, showsIndicators: false) {
                    walkthrough(w, offeredAbove: false).padding(.horizontal, 12).padding(.bottom, 14)
                }
            } else {
                Text("Choose a session to see what its agent set out to do, what it checked, and to answer it.")
                    .font(.system(size: 12)).foregroundStyle(SettingsTheme.mute)
                    .padding(16)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(nsColor: Design.stage).opacity(0.92)))
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let s = model.state {
                Text(s.mark)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(SettingsTheme.ink)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(SettingsTheme.agent.opacity(0.75)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(SettingsTheme.ink).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 5) {
                        Text(s.repository).font(.system(size: 10.5)).foregroundStyle(SettingsTheme.mute).lineLimit(1)
                        if !s.sha.isEmpty {
                            // The commit everything below is said of.
                            Text(s.sha).font(.system(size: 10, design: .monospaced)).foregroundStyle(SettingsTheme.mute).lineLimit(1).fixedSize()
                                .help("The commit this session is at").accessibilityLabel("Commit \(s.sha)")
                        }
                    }
                }
            } else {
                Text(model.loose != nil ? "Walkthrough" : "Session").font(.system(size: 13, weight: .semibold)).foregroundStyle(SettingsTheme.ink)
            }
            Spacer(minLength: 4)
            Button("All agents") { model.onAllAgents?() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(SettingsTheme.mute)
                .help("Every agent's calls, pausing, and recording")
            Button { model.onClose?() } label: { Image(systemName: "xmark").font(.system(size: 10.5, weight: .semibold)) }
                .buttonStyle(.plain)
                .foregroundStyle(SettingsTheme.mute)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(0.07)))
                .accessibilityLabel("Close")
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    // MARK: Where it stands, and the person's answer

    private func tone(_ s: SessionPanelState) -> Color {
        switch s.verdict {
        case .asked, .ready, .approved: return SettingsTheme.accent
        case .changes: return SettingsTheme.warning
        case .none: return s.kind == .failed ? SettingsTheme.record : Color(nsColor: s.group.color)
        }
    }

    /// The mark before the headline: a symbol while the commit's APK is on the way or failed, which reads apart
    /// from the others without its colour; else the dot it always was.
    @ViewBuilder private func mark(_ s: SessionPanelState) -> some View {
        if s.verdict == .none, s.kind == .building || s.kind == .failed {
            Image(systemName: s.kind == .failed ? "exclamationmark.circle.fill" : "shippingbox.fill")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(tone(s))
        } else {
            Circle().fill(tone(s)).frame(width: 8, height: 8)
        }
    }

    private func verdict(_ s: SessionPanelState) -> some View {
        Card {
            HStack(spacing: 7) {
                mark(s)
                Text(s.headline).font(.system(size: 13, weight: .semibold)).foregroundStyle(SettingsTheme.ink)
                Spacer(minLength: 4)
                if !s.elapsed.isEmpty {
                    Text(s.elapsed).font(.system(size: 11).monospacedDigit()).foregroundStyle(SettingsTheme.mute).lineLimit(1).fixedSize()
                        .accessibilityLabel("Building for \(s.elapsed)")
                }
            }
            if !s.summary.isEmpty {
                Text(s.summary).font(.system(size: 12)).foregroundStyle(SettingsTheme.ink.opacity(0.86)).fixedSize(horizontal: false, vertical: true)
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
                Button { model.onWalkthroughReplay?() } label: { Label("Start Walkthrough", systemImage: "play.fill") }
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
            if s.canAnswer {
                HStack(spacing: 8) {
                    Button("Approve") { model.onApprove?() }
                        .buttonStyle(PanelButton(kind: (s.verdict == .asked || s.verdict == .ready) && !s.offersWalkthrough ? .primary : .plain))
                        .help("Tell the agent its work is approved, for the commit the session is at")
                    Button("Request Changes") { model.onRequestChanges?() }
                        .buttonStyle(PanelButton())
                        .help("Tell the agent what to change: your comments below go with it")
                }
                .padding(.top, 2)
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
                            Text(p.sha).font(.system(size: 11, design: .monospaced)).foregroundStyle(SettingsTheme.ink)
                            Spacer(minLength: 4)
                            // Neutral on purpose: a build the session moved on from is not a failure of the session.
                            Text(p.label).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(SettingsTheme.mute)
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

    private func walkthrough(_ w: SessionPanelState.Walkthrough, offeredAbove: Bool) -> some View {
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
                } else if w.canReplay, !offeredAbove {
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
                ForEach(s.criteria) { c in criterion(c) }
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

    private func criterion(_ c: SessionPanelState.Criterion) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: c.state == .passed ? "checkmark.circle.fill" : (c.state == .failed ? "xmark.circle.fill" : "circle"))
                .font(.system(size: 13))
                .foregroundStyle(c.state == .passed ? SettingsTheme.accent : (c.state == .failed ? SettingsTheme.record : SettingsTheme.mute.opacity(0.6)))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.text).font(.system(size: 12)).foregroundStyle(SettingsTheme.ink).fixedSize(horizontal: false, vertical: true)
                Text(c.detail).font(.system(size: 10.5)).foregroundStyle(c.state == .failed ? SettingsTheme.record.opacity(0.9) : SettingsTheme.mute)
                    .fixedSize(horizontal: false, vertical: true)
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
                Button { model.onChallengeCriterion?(c) } label: {
                    Image(systemName: "exclamationmark.bubble")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(SettingsTheme.mute.opacity(0.75))
                }
                .buttonStyle(.plain)
                .help("Challenge this criterion: pre-fills a comment to the agent for criterion #\(c.id + 1)")
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func clock(_ seconds: Double) -> String {
        let n = Int(seconds)
        return "\(n / 60):" + String(format: "%02d", n % 60)
    }

    // MARK: Telling the agent

    private func tell(_ s: SessionPanelState) -> some View {
        Card {
            heading("Tell the agent")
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
                .frame(height: 54)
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
                if model.askingChanges {
                    Button("Request Changes") { model.onRequestChanges?() }
                        .buttonStyle(PanelButton(kind: .primary))
                        .fixedSize()
                        .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("Sends what you wrote and tells the agent changes are requested")
                } else {
                    Button("Send") { model.onSend?() }
                        .buttonStyle(PanelButton(kind: .primary))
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
        case .done: return "checkmark.circle.fill"
        case .going: return "ellipsis.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .waiting: return "pause.circle.fill"
        case .none: return "circle"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(step.state == .none ? SettingsTheme.mute.opacity(0.5) : tint)
                    .frame(width: 16, height: 16)
                if !last { Rectangle().fill(Color.white.opacity(0.10)).frame(width: 1).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(step.name).font(.system(size: 12, weight: step.state == .going || step.state == .failed ? .semibold : .medium))
                        .foregroundStyle(step.state == .none ? SettingsTheme.mute : SettingsTheme.ink).fixedSize()
                    Spacer(minLength: 4)
                    Text(step.reason).font(.system(size: 11)).foregroundStyle(step.state == .failed ? SettingsTheme.record : SettingsTheme.mute)
                        .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                }
                if !step.parts.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(step.parts) { part in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(part.name).font(.system(size: 11)).foregroundStyle(SettingsTheme.ink.opacity(0.86)).fixedSize()
                                Spacer(minLength: 4)
                                Text(part.value).font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(part.state == .none ? SettingsTheme.mute : Color(nsColor: LoopStep(name: "", state: part.state, detail: "").color))
                                    .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(SettingsTheme.wellFill))
                }
            }
            .padding(.bottom, last ? 0 : 10)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([step.name, step.state == .none ? "not yet" : step.state.rawValue, step.reason] + step.parts.map { "\($0.name): \($0.value)" }).joined(separator: ", "))
    }
}

/// The loop across the top of the stage: where the chosen session is between the spec and the review.
struct LoopStripView: View {
    @ObservedObject var model: LoopStripModel

    var body: some View {
        // What does not fit goes in this order: the details of steps that are done, who is driving, the other
        // details, the lines between the steps.
        ViewThatFits(in: .horizontal) {
            row(details: 2, driver: true, lines: true)
            row(details: 1, driver: true, lines: true)
            row(details: 1, driver: false, lines: true)
            row(details: 0, driver: false, lines: true)
            row(details: 0, driver: false, lines: false)
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: Design.stage).opacity(0.9)))
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Loop for \(model.title)")
    }
}

extension LoopStripView {
    /// `details`: 2 every step's line, 1 only of steps under way, failed or waiting (what there is to act on), 0 none.
    fileprivate func row(details: Int, driver: Bool, lines: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(model.steps.enumerated()), id: \.offset) { i, step in
                if i > 0, lines { Rectangle().fill(Color.white.opacity(0.12)).frame(width: 14, height: 1) }
                Button { model.onStep?(step.name) } label: {
                    HStack(spacing: 5) {
                        Circle().fill(step.tint).frame(width: 7, height: 7)
                        Text(step.name).font(.system(size: 11.5, weight: step.state == .going ? .semibold : .medium))
                            .foregroundStyle(step.state == .none ? SettingsTheme.mute.opacity(0.7) : SettingsTheme.ink)
                            .lineLimit(1).fixedSize()
                        if details == 2 || (details == 1 && step.state != .done), !step.detail.isEmpty {
                            Text(step.detail).font(.system(size: 10.5)).foregroundStyle(step.state == .failed ? SettingsTheme.record : SettingsTheme.mute)
                                .lineLimit(1).fixedSize()
                        }
                    }
                    .padding(.horizontal, lines ? 6 : 4)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(step.detail.isEmpty ? step.name : "\(step.name): \(step.detail)")
            }
            Spacer(minLength: 8)
            if driver, !model.driver.isEmpty {
                Text(model.driver).font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(model.take == "Hand Back" ? SettingsTheme.warning : SettingsTheme.ink).lineLimit(1).fixedSize().padding(.trailing, 8)
            }
            if !model.take.isEmpty {
                Button(model.take) { model.onTake?() }
                    .buttonStyle(PanelButton())
                    .fixedSize()
                    .help(model.take == "Hand Back" ? "Let this session's agent act on the device again"
                                                    : "Take this session's device: its agent waits, the other sessions' agents go on")
                    .padding(.trailing, 6)
            }
            Button(model.action) { model.onOpen?() }
                .buttonStyle(PanelButton(kind: model.action == "Review" ? .primary : .plain))
                .fixedSize()
                .help("What this session set out to do, what was checked, and your answer")
        }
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
