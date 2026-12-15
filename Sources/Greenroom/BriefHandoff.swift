import AppKit

/// Both apps support a draft in a new conversation. Neither link appends to an existing thread.
/// Use the app's bundle id so the brief goes to that app even when another app handles the same scheme.
enum BriefHandoff: String {
    case codex = "Codex"
    case claude = "Claude Code"

    var bundleID: String {
        switch self {
        case .codex: return "com.openai.codex"
        case .claude: return "com.anthropic.claude-code-url-handler"
        }
    }

    var missing: String {
        switch self {
        case .codex: return "Install the Codex desktop app or copy the brief."
        case .claude: return "Open Claude Code in a terminal and send a prompt to enable links, or copy the brief."
        }
    }

    func problem(with text: String) -> String? {
        if self == .claude && text.utf16.count > 5000 {
            return "Claude Code links hold up to 5,000 characters. Shorten the brief or copy it in full."
        }
        return nil
    }

    func folderProblem(_ worktree: String) -> String? {
        guard worktree.hasPrefix("/"), !worktree.hasPrefix("//"), !worktree.split(separator: "/").contains(".."),
              !worktree.utf8.contains(0) else { return "Choose a local folder with an absolute path or copy the brief." }
        // Claude Code rejects invisible and bidirectional controls in cwd. Never strip them:
        // that could send the draft to a different checkout with a similar name.
        if self == .claude && worktree.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) != nil {
            return "Claude Code can’t open a folder with invisible control characters. Choose another location or copy the brief."
        }
        return nil
    }

    func link(worktree: String, text: String) -> URL? {
        guard folderProblem(worktree) == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              problem(with: text) == nil else { return nil }
        // A literal plus can otherwise turn into a space when the client decodes the query.
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let path = worktree.addingPercentEncoding(withAllowedCharacters: safe),
              let prompt = text.addingPercentEncoding(withAllowedCharacters: safe) else { return nil }
        switch self {
        case .codex: return URL(string: "codex://new?path=\(path)&prompt=\(prompt)")
        case .claude: return URL(string: "claude-cli://open?cwd=\(path)&q=\(prompt)")
        }
    }

    @MainActor
    func open(_ url: URL) async -> String? {
        let workspace = NSWorkspace.shared
        guard !CheckedDefault.inCheck, let app = workspace.urlForApplication(withBundleIdentifier: bundleID) else { return missing }
        do {
            _ = try await workspace.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            return nil
        } catch {
            // Launch Services errors can contain the whole URL, including the person's brief.
            return "Couldn’t open \(rawValue). Try again or copy the brief."
        }
    }
}

extension SessionPanelModel {
    func openBrief() {
        guard !openingBrief, page.isBrief, let state, let destination, state.destinations.contains(destination),
              let client = BriefHandoff(rawValue: destination),
              !briefText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, client.problem(with: briefText) == nil else { return }
        let folder = URL(fileURLWithPath: state.worktree, isDirectory: true)
        let selected = page
        let text = briefText
        openingBrief = true
        briefError = nil
        Task { @MainActor in
            defer { openingBrief = false }
            func stillSelected() -> Bool {
                self.state?.worktree == state.worktree && self.state?.commit == state.commit
                    && page == selected && self.destination == destination && briefText == text
            }
            var target = folder
            if selected == .opinion {
                guard CheckedDefault.inCheck || NSWorkspace.shared.urlForApplication(withBundleIdentifier: client.bundleID) != nil else {
                    briefError = client.missing
                    return
                }
                // Feedback rides on the next call from a worktree. A new chat in the original checkout
                // could consume the author's pending answers. Never fall back to it if creation fails.
                let name = "\(state.repository)-review-\(state.sha)-\(UUID().uuidString.prefix(6))"
                guard let parent = await onChooseReviewParent?(folder, name), stillSelected() else { return }
                target = parent.resolvingSymlinksInPath().appendingPathComponent(name, isDirectory: true)
                guard !target.path.hasPrefix(folder.path + "/"), !FileManager.default.fileExists(atPath: target.path) else {
                    briefError = "Choose a location outside the original worktree with room for a new folder."
                    return
                }
            }
            // Validate the actual destination before creating anything on disk.
            if let problem = client.folderProblem(target.path) {
                briefError = problem
                return
            }
            guard let url = client.link(worktree: target.path, text: text) else {
                briefError = "Couldn’t prepare the link. Copy the brief instead."
                return
            }
            // A linked checkout can go away or move to another commit while the editor is open.
            let root = await Git.toplevel(of: folder)
            let head = await Git.run(["rev-parse", "--verify", "HEAD"], in: folder)
            guard stillSelected() else { return }
            guard root?.path == folder.path, !state.commit.isEmpty,
                  head?.trimmingCharacters(in: .whitespacesAndNewlines) == state.commit else {
                briefError = "Couldn’t verify this checkout and commit. Refresh the session or copy the brief."
                return
            }
            if selected == .opinion {
                let result = await Git.run(["worktree", "add", "--detach", target.path, state.commit], in: folder, timeout: 120)
                guard stillSelected() else { return }
                guard result != nil, await Git.toplevel(of: target)?.path == target.path,
                      await Git.run(["rev-parse", "HEAD"], in: target)?.trimmingCharacters(in: .whitespacesAndNewlines) == state.commit else {
                    if stillSelected() { briefError = "Couldn’t prepare the review worktree. Check the chosen folder and Git worktrees." }
                    return
                }
            }
            guard stillSelected() else { return }
            let error = await onOpenBrief(client, url)
            if stillSelected(), let error {
                briefError = selected == .opinion ? "\(error) The review worktree is \(target.lastPathComponent)." : error
            }
        }
    }
}
