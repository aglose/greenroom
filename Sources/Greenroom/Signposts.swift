import os

/// Named stretches of work that Instruments draws on its timeline (the Points of Interest row), so a recording says
/// what the app was doing and not only which function was running: a read of the sessions, a git call, a map
/// picture. Nothing is kept unless a recording is under way (`xcrun xctrace record`; .claude/skills/perf says how),
/// and outside one a stretch costs a few nanoseconds. A name is a fixed word and a detail is one of ours (git's
/// subcommand): never a path, a title or anything else of the person's.
enum Signpost {
    private static let poster = OSSignposter(subsystem: "io.github.aglose.greenroom", category: .pointsOfInterest)

    /// Runs `body` as one stretch called `name`. Stretches of the same name may overlap: each has its own id.
    static func interval<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let id = poster.makeSignpostID()
        let state = poster.beginInterval(name, id: id)
        defer { poster.endInterval(name, state) }
        return try body()
    }

    /// The same with a word of detail beside the name (which git call it was).
    static func interval<T>(_ name: StaticString, detail: String, _ body: () throws -> T) rethrows -> T {
        let id = poster.makeSignpostID()
        let state = poster.beginInterval(name, id: id, "\(detail, privacy: .public)")
        defer { poster.endInterval(name, state) }
        return try body()
    }

    /// Starts a stretch that waits on other work in the middle; call what it gives back when the work is over.
    static func begin(_ name: StaticString) -> () -> Void {
        let id = poster.makeSignpostID()
        let state = poster.beginInterval(name, id: id)
        return { poster.endInterval(name, state) }
    }
}
