import AppKit
import SwiftUI

/// The small project line has room for one harness mark. Keep the host in the help text.
enum HarnessIcon {
    private static let claude = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
        NSColor(srgbRed: 1, green: 0.58, blue: 0.39, alpha: 1).setFill()
        func block(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            NSBezierPath(rect: NSRect(x: x, y: y, width: w, height: h)).fill()
        }
        block(2, 4, 12, 4)
        block(2, 11, 12, 2)
        block(2, 8, 2, 3)
        block(5, 8, 6, 3)
        block(12, 8, 2, 3)
        block(0, 6, 2, 3)
        block(14, 6, 2, 3)
        for x in [3, 5, 10, 12] { block(CGFloat(x), 2, 1, 2) }
        return true
    }

    static func image(_ name: String?) -> NSImage {
        if name == "Claude Code" { return claude }
        let symbol: String
        switch name {
        case "Codex": symbol = "terminal.fill"
        case "Cursor": symbol = "cursorarrow"
        case "T3 Code": symbol = "square.stack.3d.up.fill"
        case "Gemini CLI": symbol = "sparkles"
        case nil: symbol = "folder"
        default: symbol = "chevron.left.forwardslash.chevron.right"
        }
        return NSImage(systemSymbolName: symbol, accessibilityDescription: name ?? "Project")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium)) ?? NSImage()
    }

    static func color(_ name: String?) -> NSColor {
        Harnesses.connectable.first { $0.name == name }?.color ?? Design.mute
    }
}

enum SessionPage: String {
    case review = "Review"
    case details = "Details"
    case task = "Task brief"
    case opinion = "Second opinion"

    var isBrief: Bool { self == .task || self == .opinion }
}

extension SessionPanelState {
    /// A host such as T3 Code can run the same provider as a standalone session. Show its provider only once.
    var destinations: [String] {
        var names: [String] = []
        for name in [harness].compactMap({ $0 }) + otherHarnesses + Harnesses.connectable.map(\.name) {
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    var taskBrief: String {
        requirements + "\n\nImplement this task in the indicated worktree. Use Greenroom to verify the result and report anything you could not test."
    }

    var reviewBrief: String {
        requirements + "\n\nReview this commit independently. Leave the code unchanged. Use Greenroom to verify the requirements, cite evidence and flag anything you could not verify."
    }
}

/// Changing destinations leaves the editor alone. Both actions take exactly the text shown.
struct SessionBrief: View {
    @ObservedObject var model: SessionPanelModel
    let session: SessionPanelState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.page == .task ? "Choose a harness for this task." : "The review brief leaves out earlier findings, comments and screenshots.")
                .font(.system(size: 12)).foregroundStyle(SettingsTheme.mute).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 4) {
                ForEach(session.destinations, id: \.self) { name in
                    let selected = model.destination == name
                    Button { model.destination = name } label: {
                        HStack(spacing: 10) {
                            Image(nsImage: HarnessIcon.image(name)).foregroundStyle(Color(nsColor: HarnessIcon.color(name))).frame(width: 19)
                            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(SettingsTheme.ink)
                            Spacer(minLength: 2)
                            if name == session.harness {
                                Text("Default").font(.system(size: 11, weight: .medium)).foregroundStyle(SettingsTheme.mute)
                            }
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected ? SettingsTheme.accent : SettingsTheme.mute)
                        }
                        .padding(11)
                        .background(RoundedRectangle(cornerRadius: 9).fill(selected ? SettingsTheme.accent.opacity(0.12) : SettingsTheme.wellFill))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? SettingsTheme.accent.opacity(0.6) : SettingsTheme.stroke))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name + (name == session.harness ? ", default" : "") + (selected ? ", selected" : ""))
                }
            }
            Text("Edit brief").font(.system(size: 12, weight: .semibold)).foregroundStyle(SettingsTheme.mute)
            TextEditor(text: $model.briefText)
                .font(.system(size: 13)).foregroundStyle(SettingsTheme.ink)
                .scrollContentBackground(.hidden).padding(8).frame(minHeight: 200, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 9).fill(SettingsTheme.wellFill))
                .accessibilityLabel("Edit brief")
        }
    }

}

struct BriefFooter: View {
    @ObservedObject var model: SessionPanelModel
    let session: SessionPanelState

    private var client: BriefHandoff? { model.destination.flatMap(BriefHandoff.init(rawValue:)) }

    private var hint: String {
        guard let name = model.destination else { return "Choose a harness to continue." }
        if let error = model.briefError ?? client?.problem(with: model.briefText) { return error }
        if model.page == .opinion {
            return client == nil ? "Paste into a new conversation in a separate checkout to keep feedback apart."
                : "Choose a location for a separate Git worktree at \(session.sha). Review and send the draft there."
        }
        if let client {
            let folder = URL(fileURLWithPath: session.worktree).lastPathComponent
            let place = client == .claude ? "terminal session" : "chat"
            return "Opens a new \(place) in \(folder). Review and send the draft there."
        }
        return "Paste the brief into a \(name) conversation."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(SettingsTheme.stroke).frame(height: 1)
            Text(hint).font(.system(size: 12))
                .foregroundStyle(model.briefError == nil ? SettingsTheme.mute : SettingsTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
                .help(session.worktree)
            if session.pendingFeedback && model.page == .task {
                Label("A new agent in this worktree could receive your pending feedback.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(SettingsTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button { model.copyBrief() } label: {
                    Label(client == nil ? "Copy brief" : "Copy", systemImage: "doc.on.doc")
                        .frame(maxWidth: client == nil ? .infinity : nil)
                }
                .buttonStyle(PanelButton(kind: client == nil ? .primary : .plain))
                .help("Copy the brief to paste into an existing conversation or another app")
                if let client {
                    Button { model.openBrief() } label: {
                        Label(model.openingBrief ? "Opening…" : "Open in \(client.rawValue)" + (model.page == .opinion ? "…" : ""), systemImage: "arrow.up.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PanelButton(kind: .primary))
                    .disabled(model.openingBrief || client.problem(with: model.briefText) != nil)
                }
            }
            .disabled(model.destination == nil || model.briefText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 18).padding(.bottom, 16)
    }
}
