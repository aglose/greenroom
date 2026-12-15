import Foundation

extension ReviewCheck {
    /// The real scratch worktree from the review check, with a stand-in for opening the other app.
    @MainActor static func checkHandoffs(_ state: SessionPanelState, expect: (Bool, String) -> Void) async {
        let text = "# A+B & C? %20\n100% 🟢\n&path=/wrong#end"
        let path = "/example/A+B & café"
        for client in [BriefHandoff.claude, .codex] {
            let link = client.link(worktree: path, text: text)
            let parts = link.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            let claude = client == .claude
            expect(parts?.scheme == (claude ? "claude-cli" : "codex") && parts?.host == (claude ? "open" : "new")
                   && parts?.queryItems == [URLQueryItem(name: claude ? "cwd" : "path", value: path),
                                            URLQueryItem(name: claude ? "q" : "prompt", value: text)]
                   && link?.absoluteString.contains("+") == false, "\(client.rawValue) gets the exact folder and multiline text as two parameters")
            expect(client.link(worktree: path, text: " \n") == nil && client.link(worktree: "../elsewhere", text: text) == nil,
                   "\(client.rawValue) refuses empty drafts and relative paths")
        }
        let controls = ["\u{200B}", "\u{202E}", "\u{7}", "\n"]
        expect(controls.allSatisfy { BriefHandoff.claude.link(worktree: path + $0, text: text) == nil }
               && BriefHandoff.claude.link(worktree: path + "/東京", text: text) != nil,
               "Claude Code rejects invisible folder controls and preserves ordinary Unicode")
        let limit = String(repeating: "a", count: 5000)
        expect(BriefHandoff.claude.link(worktree: path, text: limit) != nil
               && BriefHandoff.claude.link(worktree: path, text: limit + "a") == nil
               && BriefHandoff.codex.link(worktree: path, text: limit + "a") != nil, "Claude's link limit never truncates a brief or affects Codex")
        let model = SessionPanelModel()
        var opened: [URL] = []
        model.onOpenBrief = { client, url in
            opened.append(url)
            return client == .claude ? client.missing : nil
        }
        @MainActor func settle() async {
            for _ in 0..<500 where model.openingBrief { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        model.present(state)
        model.show(.task)
        model.briefText = text
        model.openBrief()
        model.openBrief()
        await settle()
        expect(opened.count == 1 && opened.first == BriefHandoff.claude.link(worktree: state.worktree, text: text)
               && model.briefError != nil && model.briefText == text, "one draft for two clicks, no automatic retry or lost edits when Claude Code is missing")
        var changed = state
        changed.harness = "Codex"
        model.present(changed)
        expect(model.destination == "Claude Code" && model.briefText == text, "an incoming session update cannot redirect the open draft")
        model.present(state)
        model.show(.opinion)
        var refused = ""
        model.onChooseReviewParent = { folder, name in
            let parent = folder.deletingLastPathComponent().appendingPathComponent("hidden\u{200B}")
            refused = parent.appendingPathComponent(name).path
            return parent
        }
        model.openBrief()
        await settle()
        var copied = ""
        model.onCopyBrief = { copied = $0 }
        model.copyBrief()
        expect(!refused.isEmpty && !FileManager.default.fileExists(atPath: refused) && opened.count == 1
               && model.briefError?.contains("invisible") == true && copied == state.reviewBrief,
               "Claude Code checks the chosen review folder before creating a checkout and Copy keeps the brief")
        model.destination = "Codex"
        model.onChooseReviewParent = { _, _ in nil }
        model.openBrief()
        await settle()
        expect(opened.count == 1 && model.briefError == nil, "cancelling a review checkout opens nothing")
        model.onChooseReviewParent = { folder, _ in folder }
        model.openBrief()
        await settle()
        expect(opened.count == 1 && model.briefError != nil, "a nested review checkout cannot receive the original session's feedback")
        var reviewPath = ""
        model.onChooseReviewParent = { folder, name in
            let parent = folder.deletingLastPathComponent()
            reviewPath = parent.appendingPathComponent(name).path
            return parent
        }
        model.openBrief()
        await settle()
        let review = URL(fileURLWithPath: reviewPath)
        let checkedOut = await Git.worktrees(of: review).first { $0.path.path == reviewPath }
        expect(opened.count == 2 && opened.last == BriefHandoff.codex.link(worktree: reviewPath, text: state.reviewBrief)
               && model.briefError == nil && checkedOut?.head == state.commit && checkedOut?.branch == nil && reviewPath != state.worktree,
               "a swapped second opinion opens a new Codex draft in a separate worktree at the exact commit")
        let store = WorkStore.shared
        let comment = store.addComment(state.worktree, text: "For the author")
        expect(store.deliver(reviewPath, via: "tool answer") == nil && store.deliver(reviewPath, via: "turn end") == nil
               && store.work(state.worktree).pending.contains(comment), "reviewer tools and hooks leave the original comment pending")
        store.removeComment(state.worktree, id: comment.id)
        if checkedOut != nil { _ = await Git.run(["worktree", "remove", reviewPath], in: URL(fileURLWithPath: state.worktree)) }
        model.openBrief()
        model.destination = "Claude Code"
        await settle()
        expect(opened.count == 2, "switching harnesses during validation cancels the previous handoff")
        var other = state
        other.worktree += "-second"
        model.present(other)
        model.show(.task)
        expect(model.briefText == state.taskBrief, "even identical requirements in another checkout start a separate draft")
        model.briefText = "A second task"
        model.present(state)
        model.show(.task)
        expect(model.briefText == text, "a round trip between worktrees restores task edits")
        model.show(.opinion)
        model.briefText = "Review only"
        model.present(nil)
        model.present(state)
        model.show(.opinion)
        expect(model.briefText == "Review only", "clearing and restoring selection keeps second opinion edits")
        model.present(other)
        model.show(.task)
        expect(model.briefText == "A second task", "task edits stay with the worktree")
        var stale = state
        stale.commit += "0"
        model.present(stale)
        model.show(.task)
        expect(model.briefText == state.taskBrief, "a changed full commit invalidates saved edits even when the short SHA matches")
        model.openBrief()
        await settle()
        expect(opened.count == 2 && model.briefError != nil, "a stale commit never opens the other app")
        model.destination = "Cursor"
        model.openBrief()
        expect(!model.openingBrief && model.briefError == nil, "a copy-only harness has no launch route")
    }
}
