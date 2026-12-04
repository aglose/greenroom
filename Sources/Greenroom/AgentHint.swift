import Foundation

// What a request says of the agent behind it (docs/AGENTS-INTERFACE.md, "Worktrees and sessions"): the shim's folder,
// its parent, and the project folder its harness named, which the app ties the connection to a session by.

extension AgentServer {
    /// What the shim said about itself.
    struct Hint {
        /// Its working folder.
        var cwd: URL?
        /// Its parent's process id: the agent.
        var parent: Int32?
        var agentId: String?
        /// The project folder the agent's harness named (Claude Code's CLAUDE_PROJECT_DIR), looked at only when `cwd`
        /// gives no session: a harness may start the server again in another folder (#234).
        var project: URL?
        /// The folder it sent when that is not there: "" when it could not read its own. Said in the answer, as
        /// nothing else ties the call to a session then.
        var gone: String?
    }

    /// What the shim said about itself: its working folder, its parent's process id and its harness's project. All
    /// optional (an older shim sends none), and a folder that is not an absolute path to a folder is dropped.
    static func hint(_ headers: [String: String]) -> Hint {
        func folder(_ header: String) -> (URL?, gone: String?) {
            guard let raw = headers[header]?.removingPercentEncoding else { return (nil, nil) }
            guard raw.hasPrefix("/"), !raw.contains("\0") else { return (nil, "") }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: raw, isDirectory: &isDir), isDir.boolValue else { return (nil, raw) }
            return (URL(fileURLWithPath: raw, isDirectory: true), nil)
        }
        let (cwd, gone) = folder("x-greenroom-cwd")
        let parent = headers["x-greenroom-parent"].flatMap { Int32($0) }.flatMap { $0 > 0 ? $0 : nil }
        let rawId = headers["x-greenroom-agent-id"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let agentId = rawId.flatMap { s -> String? in
            s.range(of: "^[A-Za-z0-9._:-]{1,64}$", options: .regularExpression) != nil ? s : nil
        }
        return Hint(cwd: cwd, parent: parent, agentId: agentId, project: folder("x-greenroom-project").0, gone: gone)
    }

    /// The folder a call's `worktree` argument names (a relative one from the caller's own folder, or with none the
    /// project; `tie` resolves it again from the folder the agent was found to be started in); nil: it has none.
    static func named(_ args: [String: Any], _ hint: Hint) -> URL? {
        guard let raw = (args["worktree"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty, !raw.contains("\0") else { return nil }
        let path = (raw as NSString).expandingTildeInPath
        return (path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true)
                                    : URL(fileURLWithPath: path, isDirectory: true, relativeTo: hint.cwd ?? hint.project)).standardizedFileURL
    }

    /// The folders a call is from, in the order they are tried: the shim's own, then the project folder its harness
    /// named, when the first is in no repository or in none that has a session. A harness may start the server again
    /// elsewhere (Claude Code, in the folder its own process is in by then), while the project it names stays the
    /// agent's (#234).
    static func folders(_ hint: Hint) -> [URL] {
        guard let project = hint.project, project.standardizedFileURL.path != hint.cwd?.standardizedFileURL.path else { return hint.cwd.map { [$0] } ?? [] }
        return (hint.cwd.map { [$0] } ?? []) + [project]
    }

    /// Why a call is tied to no session when the folder its shim sent is not there (#234): the shim outlived it.
    static func lost(_ gone: String) -> String {
        (gone.isEmpty ? "the folder this agent's Greenroom server was started in could not be read"
                      : "the folder this agent's Greenroom server was started in, \(gone), is not there any more")
            + ": reconnect the server from the agent's worktree (in Claude Code, /mcp), or run the greenroom command from there"
    }
}
