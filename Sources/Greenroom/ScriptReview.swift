import AppKit
import SwiftUI

/// The whole of a script an agent wrote, for the person to read, with the variables it asks for and what it asks to
/// read of the app's traffic to tick, and the lines where it uses the network itself marked. What they approve is the
/// text shown here and nothing later. Opened from Settings > Scripts, the session's panel (Needs you)
/// and the toast that says one was proposed.
final class ScriptReviewWindow: NSWindowController, NSWindowDelegate {
    private static var open: [String: ScriptReviewWindow] = [:]

    static func show(_ p: ScriptProposal) {
        present(ScriptReviewModel(proposal: p, again: false))
    }

    /// A proposed script that is there already: switched on again, or changed since it was approved.
    static func showAgain(_ script: Scripts.Script, _ grant: Scripts.Grant) {
        do {
            let body = try String(contentsOf: script.url, encoding: .utf8)
            try ScriptProposals.validate(name: script.name, body: body, variables: grant.declared, reads: grant.declaredReads)
            let p = ScriptProposal(id: "again." + script.name, name: script.name, body: body, variables: grant.declared, reads: grant.declaredReads,
                                   why: Scripts.digest(Data(body.utf8)) == grant.digest ? "As you approved it." : "It has changed since you approved it.", worktree: nil, date: Date())
            // Changed since: what was ticked of the traffic was ticked for another script.
            present(ScriptReviewModel(proposal: p, again: true, ticked: grant.variables, tickedReads: Scripts.digest(Data(body.utf8)) == grant.digest ? grant.reads : []))
        } catch {
            let a = NSAlert()
            a.messageText = "\(script.name) cannot be reviewed"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }

    private static func present(_ model: ScriptReviewModel) {
        if let w = open[model.proposal.id] { w.window?.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        let w = ScriptReviewWindow(model)
        open[model.proposal.id] = w
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private let id: String

    private init(_ model: ScriptReviewModel) {
        id = model.proposal.id
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 620),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Review \(model.proposal.name)"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Design.stage
        window.minSize = NSSize(width: 520, height: 440)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ScriptReviewView(model: model))
        host.sizingOptions = []
        window.contentView = host
        window.center()
        super.init(window: window)
        window.delegate = self
        model.close = { [weak self] in self?.window?.close() }
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) { Self.open[id] = nil }
}

final class ScriptReviewModel: ObservableObject {
    struct Variable: Identifiable {
        var id: String
        var note: String
    }

    let proposal: ScriptProposal
    /// An approved script read again, not a proposal.
    let again: Bool
    let variables: [Variable]
    let replaces: Bool
    /// Where the body uses the network itself, as far as its words show.
    let network: ScriptNetworkUse.Found
    @Published var ticked: Set<String>
    @Published var tickedReads: Set<TrafficRead>
    @Published var problem: String?
    var close: (() -> Void)?

    /// A secret variable, and one that is not there yet (it may become one), is never ticked to begin with; nor is
    /// anything of the app's traffic, which can hold a token.
    init(proposal: ScriptProposal, again: Bool, ticked: [String]? = nil, tickedReads: [TrafficRead] = []) {
        self.proposal = proposal
        self.again = again
        network = ScriptNetworkUse.find(in: proposal.body)
        self.tickedReads = Set(tickedReads.filter(proposal.reads.contains))
        let known = Variables.shared.names()
        variables = proposal.variables.map { n in
            guard let v = known.first(where: { $0.name == n }) else { return Variable(id: n, note: "not set: add it in Settings > Variables") }
            return Variable(id: n, note: v.onePassword ? "secret, from 1Password" : (v.secret ? "secret" : "not secret"))
        }
        self.ticked = Set(ticked ?? proposal.variables.filter { n in known.contains { $0.name == n && !$0.secret } })
        replaces = !again && FileManager.default.fileExists(atPath: Scripts.folder.appendingPathComponent(proposal.name).path)
    }

    private func tell(_ text: String) {
        guard let path = proposal.worktree, let wb = (NSApp.delegate as? AppDelegate)?.workbench else { return }
        wb.agentTools?.addNotice(path, text)
        wb.sessions.onChange?()
    }

    func approve() {
        let given = proposal.variables.filter(ticked.contains), reads = proposal.reads.filter(tickedReads.contains)
        do {
            if again {
                try Scripts.approveRead(proposal.name, body: proposal.body, variables: given, reads: reads)
                NotificationCenter.default.post(name: ScriptProposals.changed, object: nil)
            } else {
                try ScriptProposals.shared.accept(proposal, variables: given, reads: reads)
                let not = proposal.variables.filter { !given.contains($0) }, unread = proposal.reads.filter { !reads.contains($0) }
                tell("The person approved \(proposal.name): run_script runs it." + (not.isEmpty ? "" : " It does not get \(not.joined(separator: ", ")).")
                     + (unread.isEmpty ? "" : " It may not read \(unread.map(\.label).joined(separator: ", "))."))
            }
            close?()
        } catch { problem = error.localizedDescription }
    }

    func decline() {
        if !again {
            ScriptProposals.shared.decline(proposal)
            tell("The person declined the script \(proposal.name).")
        }
        close?()
    }
}

struct ScriptReviewView: View {
    @ObservedObject var model: ScriptReviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.proposal.name).font(.system(size: 16, weight: .semibold, design: .monospaced)).foregroundStyle(SettingsTheme.ink)
                Text((model.again ? "" : "The agent says: ") + model.proposal.why).font(.system(size: 12.5)).foregroundStyle(SettingsTheme.ink.opacity(0.86)).fixedSize(horizontal: false, vertical: true)
                if model.replaces {
                    Text("Replaces the script of this name you approved before.").font(.system(size: 12)).foregroundStyle(SettingsTheme.warning)
                }
            }
            Text("An agent wrote this. It runs on this Mac as you: it can use the network and your files, and send what you tick below anywhere. Read all of it.")
                .font(.system(size: 12)).foregroundStyle(SettingsTheme.warning).fixedSize(horizontal: false, vertical: true)
            if !model.network.isEmpty {
                Text("It uses the network itself (\(ScriptNetworkUse.words(model.network))): see the marked \(model.network.lines.count == 1 ? "line" : "lines"), \(model.network.lines.map(String.init).joined(separator: ", ")) from the top. Greenroom does not limit where it connects or what it sends there.")
                    .font(.system(size: 12)).foregroundStyle(SettingsTheme.warning).fixedSize(horizontal: false, vertical: true)
            }
            ScriptBody(text: model.proposal.body, marked: model.network.lines)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(SettingsTheme.stroke, lineWidth: 1))
            VStack(alignment: .leading, spacing: 6) {
                Text(model.variables.isEmpty ? "It asks for none of your variables, and gets none." : "It gets the variables you tick, and no other:")
                    .font(.system(size: 12)).foregroundStyle(SettingsTheme.mute)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.variables) { v in
                            Toggle(isOn: Binding(get: { model.ticked.contains(v.id) }, set: { on in if on { model.ticked.insert(v.id) } else { model.ticked.remove(v.id) } })) {
                                HStack(spacing: 8) {
                                    Text(v.id).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(SettingsTheme.ink)
                                    Text(v.note).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.mute)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: model.variables.isEmpty ? 0 : CGFloat(min(model.variables.count, 5)) * 22)
            }
            if !model.proposal.reads.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Of the app's traffic it reads what you tick, from answers that come while it runs, and nothing else:")
                        .font(.system(size: 12)).foregroundStyle(SettingsTheme.mute)
                    ForEach(model.proposal.reads, id: \.self) { r in
                        Toggle(isOn: Binding(get: { model.tickedReads.contains(r) }, set: { on in if on { model.tickedReads.insert(r) } else { model.tickedReads.remove(r) } })) {
                            HStack(spacing: 8) {
                                Text(r.field).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(SettingsTheme.ink)
                                Text("from " + r.address).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(SettingsTheme.mute)
                                    .lineLimit(1).truncationMode(.middle).help(r.address)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            if let problem = model.problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(SettingsTheme.record).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(model.again ? "Cancel" : "Decline") { model.decline() }
                Spacer()
                if !model.again { Button("Later") { model.close?() }.keyboardShortcut(.cancelAction) }
                // No Return key: approving is never a reflex.
                Button("Approve for Agents") { model.approve() }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SettingsTheme.stage)
        .environment(\.colorScheme, .dark)
    }
}

/// The text as it is: monospaced, wrapped so that no part of a line lies out of view, selectable.
private struct ScriptBody: NSViewRepresentable {
    let text: String
    /// The lines (from 1) to mark: where the script uses the network itself.
    var marked: [Int] = []

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let v = scroll.documentView as? NSTextView {
            v.isEditable = false
            v.isRichText = false
            v.backgroundColor = NSColor(white: 0, alpha: 0.32)
            v.textContainerInset = NSSize(width: 8, height: 8)
            // A line's wrapped rest is set in, so it is never taken for a line of its own (nor the other way round).
            let wrap = NSMutableParagraphStyle()
            wrap.headIndent = 36
            wrap.paragraphSpacing = 2
            let shown = NSMutableAttributedString(string: text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: Design.ink, .paragraphStyle: wrap])
            var at = 0
            for (i, line) in text.components(separatedBy: "\n").enumerated() {
                let length = (line as NSString).length
                if marked.contains(i + 1) { shown.addAttribute(.backgroundColor, value: Design.warning.withAlphaComponent(0.26), range: NSRange(location: at, length: length)) }
                at += length + 1
            }
            v.textStorage?.setAttributedString(shown)
            v.setAccessibilityLabel("The script")
        }
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}
