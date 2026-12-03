import Foundation

/// A tool call while it runs, as its agent's `greenroom --mcp` knows it: by the helper's process and the request's
/// id (the `X-Greenroom-Call` header). The helper asks how far a waiting call is (`greenroom/progress`) and passes on
/// the agent's `notifications/cancelled` (`greenroom/cancel`). Before, one agent's calls went one after another
/// through its helper and none could be stopped: the person pressing Esc during a `build` of 200 s, or a `review` of
/// half an hour, left the agent's next call waiting behind it.
///
/// A call that waits (build, changes, tests, snapshots, replay, review, wait_for) says what it is waiting for, and
/// looks whether it was cancelled. Cancelling ends only the wait: what the call started goes on in Greenroom, as when
/// its time is up. A call cancelled before its turn came is not made at all.
final class AgentCall {
    let key: String
    /// The agent is shown progress (its request had a `progressToken`): its calls may wait longer.
    let reportsProgress: Bool
    private let lock = NSLock()
    private var said = ""
    private var stopped = false

    private init(key: String, reportsProgress: Bool) { self.key = key; self.reportsProgress = reportsProgress }

    /// What the call is waiting for, in a few words ("building with local: > Task :app:compileDebugKotlin").
    func report(_ words: String) { lock.lock(); said = String(words.prefix(200)); lock.unlock() }
    var progress: String { lock.lock(); defer { lock.unlock() }; return said }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    /// Throws when the agent cancelled the call: `what` is what goes on in Greenroom without it.
    func check(_ what: String) throws {
        if cancelled { throw AgentTools.Failure(message: "cancelled by the agent: \(what)") }
    }

    // MARK: The calls that run

    private static let lock = NSLock()
    private static var running: [String: AgentCall] = [:]
    /// Cancelled before their call came, or before it began: kept a while, then forgotten.
    private static var early: [String: Date] = [:]
    private static let threadKey = "greenroom.agent-call"

    /// The call running on this thread (a tool runs on its lane's thread from start to end), if its helper named it.
    static var current: AgentCall? { Thread.current.threadDictionary[threadKey] as? AgentCall }

    /// The longest a waiting tool waits in one call: 200 s, as the agent is told no more, or 600 s for an agent that
    /// is shown the wait's progress and so is not left looking at nothing.
    static var longestWait: Int { current?.reportsProgress == true ? 600 : 200 }

    /// A key a helper may name: its process and the request's id, nothing a path or a word could be made of.
    static func valid(_ key: String?) -> String? {
        guard let key, key.range(of: "^[0-9]{1,10}-[A-Za-z0-9._-]{1,64}$", options: .regularExpression) != nil else { return nil }
        return key
    }

    /// Runs `body` as the call `key`. Nil when it was cancelled before it began, and so was not run.
    static func run<T>(key: String?, reportsProgress: Bool, _ body: () -> T) -> T? {
        guard let key = valid(key) else { return body() }
        let call = AgentCall(key: key, reportsProgress: reportsProgress)
        lock.lock()
        let early = self.early.removeValue(forKey: key) != nil
        if !early { running[key] = call }
        lock.unlock()
        if early { return nil }
        Thread.current.threadDictionary[threadKey] = call
        defer {
            Thread.current.threadDictionary[threadKey] = nil
            lock.lock(); running[key] = nil; lock.unlock()
        }
        return body()
    }

    static func cancel(_ key: String?) {
        guard let key = valid(key) else { return }
        lock.lock(); defer { lock.unlock() }
        if let call = running[key] {
            call.lock.lock(); call.stopped = true; call.lock.unlock()
        } else {
            let now = Date()
            early = early.filter { now.timeIntervalSince($0.value) < 3600 }
            early[key] = now
        }
    }

    /// What a running call said it waits for; nil when no such call runs.
    static func progress(of key: String?) -> String? {
        guard let key = valid(key) else { return nil }
        lock.lock(); let call = running[key]; lock.unlock()
        return call?.progress
    }
}
