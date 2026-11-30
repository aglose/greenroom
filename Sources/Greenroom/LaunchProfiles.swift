import Foundation

/// Named apksim options an agent keeps for its launches (`launch_settings profile: NAME options: LINE`, then
/// `launch profile: NAME`), for any APK. Global to this Mac and kept in Greenroom's state folder alone: they change no
/// repository's stored settings and no walk. A repository may name one as its default (`Workspace.launchProfile`).
enum LaunchProfiles {
    struct Problem: Error { let message: String }

    private static let lock = NSLock()
    private static var file: URL { Engine.shared.state.appendingPathComponent("launch-profiles.json") }

    static func isName(_ name: String) -> Bool {
        name.range(of: "\\A[a-z0-9][a-z0-9-]{0,63}\\z", options: .regularExpression) != nil
    }

    static func all() throws -> [String: [String]] {
        lock.lock(); defer { lock.unlock() }
        return try load()
    }

    /// The profile's options, or a problem that lists the known names.
    static func words(_ name: String) throws -> [String] {
        let known = try all()
        guard let words = known[name] else { throw unknown(name, known) }
        return words
    }

    /// Saves `words`, replacing a profile of the same name; answers whether there was one.
    static func save(_ name: String, _ words: [String]) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        var known = try load()
        let replaced = known.updateValue(words, forKey: name) != nil
        try store(known)
        return replaced
    }

    static func remove(_ name: String) throws {
        lock.lock(); defer { lock.unlock() }
        var known = try load()
        guard known.removeValue(forKey: name) != nil else { throw unknown(name, known) }
        try store(known)
    }

    /// The options a profile may hold, and what is left out of it: Greenroom's own, and `--fresh` (a launch's own choice,
    /// `fresh`, which puts the app on a data slot of its own; as a plain option it would empty a session's data).
    static func sanitized(_ words: [String]) -> (kept: [String], dropped: [String]) {
        let (kept, dropped) = LaunchSettings.sanitized(words)
        return (kept.filter { $0 != "--fresh" }, dropped + kept.filter { $0 == "--fresh" })
    }

    private static func unknown(_ name: String, _ known: [String: [String]]) -> Problem {
        Problem(message: "there is no launch profile called \(name): " + (known.isEmpty
            ? "none is saved (launch_settings with profile and options saves one)" : "the profiles are \(known.keys.sorted().joined(separator: ", "))"))
    }

    // A file that cannot be read is a problem, never an empty list: saving would drop what is in it.
    private static func load() throws -> [String: [String]] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        guard let data = try? Data(contentsOf: file), let known = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            throw Problem(message: "the saved launch profiles cannot be read (\(file.path))")
        }
        return known
    }

    private static func store(_ known: [String: [String]]) throws {
        let fm = FileManager.default
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try encoder.encode(known).write(to: file, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            throw Problem(message: "the launch profiles could not be saved: \(error.localizedDescription)")
        }
    }
}
