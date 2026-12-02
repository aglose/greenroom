import AppKit

/// A run of a proposed script asked for a field of the app's traffic its proposal named but the person left unticked
/// (issue #192). Refusing it outright failed the same sign-in on every run, and the agent finished it by hand. Instead
/// the person is asked, in the session's panel (Needs you), Settings > Scripts and a toast, and `gr traffic` waits for
/// their answer while the run lasts. Allowed, the read is added to the script's grant for good; declined, it is
/// refused for that script as approved until Greenroom quits. A read the proposal did not name is never asked for, and
/// nothing here is ever answered but by the person's click. Any thread.
final class ScriptReadRequests {
    static let shared = ScriptReadRequests()

    enum Answer: Equatable { case allowed, asking, declined }

    struct Request: Identifiable, Equatable {
        let id: String
        let script: String
        /// The script as approved: an answer is about that text alone.
        let digest: String
        let read: TrafficRead
        /// The worktrees of the sessions whose runs asked: each of their panels shows it.
        fileprivate(set) var worktrees: Set<String> = []
        let date: Date
        fileprivate(set) var answer: Answer = .asking
        /// The runs waiting on it. It goes when the last of them ends.
        fileprivate var runs: Set<UUID> = []
    }

    struct Problem: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    private struct Key: Hashable { let script: String, digest: String, read: TrafficRead }

    private let lock = NSLock()
    private var requests: [Request] = []
    private var declined: Set<Key> = []

    /// What a run is told when its script reads `read`: given (the person allowed it, now or before), asked, or not.
    /// An answer is the runs' that waited for it: a run that asks later is asked again, or reads the grant as it is.
    func ask(script: String, digest: String, read: TrafficRead, worktree: String?, run: UUID) -> Answer {
        let key = Key(script: script, digest: digest, read: read)
        func same(_ r: Request) -> Bool { Key(script: r.script, digest: r.digest, read: r.read) == key }
        enum Step { case told(Answer), joined(Request?), fresh }
        let step: Step = lock.withLock {
            if let r = requests.first(where: { same($0) && $0.runs.contains(run) && $0.answer != .asking }) { return .told(r.answer) }
            if declined.contains(key) { return .told(.declined) }
            guard let i = requests.firstIndex(where: { same($0) && $0.answer == .asking }) else { return .fresh }
            requests[i].runs.insert(run)
            guard let worktree, !requests[i].worktrees.contains(worktree) else { return .joined(nil) }
            requests[i].worktrees.insert(worktree)
            return .joined(requests[i])   // another session waits on it too: told there as well
        }
        switch step {
        case .told(let a): return a
        case .joined(let r): if let r { announce(r) }; return .asking
        case .fresh: break
        }
        // Allowed since the run began (by an answer to another run, or a review in Settings): read as the grant is now.
        if let g = (try? Scripts.grant(script)) ?? nil, g.proposed, g.allowed, g.digest == digest, g.reads.contains(read) { return .allowed }
        let made: Request? = lock.withLock {
            if let i = requests.firstIndex(where: { same($0) && $0.answer == .asking }) {
                requests[i].runs.insert(run)
                if let worktree { requests[i].worktrees.insert(worktree) }
                return nil
            }
            var r = Request(id: UUID().uuidString, script: script, digest: digest, read: read, date: Date())
            r.runs = [run]
            if let worktree { r.worktrees = [worktree] }
            requests.append(r)
            return r
        }
        if let made { announce(made) }
        return .asking
    }

    /// The requests that wait for the person, oldest first; `worktree` narrows them to a session's.
    func pending(worktree: String? = nil) -> [Request] {
        lock.withLock { requests.filter { r in r.answer == .asking && (worktree.map { r.worktrees.contains($0) } ?? true) } }
    }

    /// What the person declined of this script as approved, until Greenroom quits.
    func declined(script: String, digest: String) -> [TrafficRead] {
        lock.withLock { declined.filter { $0.script == script && $0.digest == digest }.map(\.read) }
    }

    /// The person allowed it: the read is added to the script's grant, if the script is still the one they approved
    /// and its proposal named the read. Main thread: it is their click.
    func allow(_ id: String) throws {
        guard let r = lock.withLock({ requests.first { $0.id == id && $0.answer == .asking } }) else {
            throw Problem(message: "The run that asked has ended, so nothing was added. To let the script read it, review the script in Settings > Scripts and tick it.")
        }
        do { try Scripts.allowRead(r.script, digest: r.digest, read: r.read) } catch {
            // The waiting run is told now, not when its time runs out; a later run asks again (a yes that could not
            // be kept is not a no).
            settle(id, .declined)
            throw error
        }
        settle(id, .allowed)
    }

    /// The person said no: the read stays refused for this script as approved until Greenroom quits.
    func decline(_ id: String) {
        lock.withLock {
            if let r = requests.first(where: { $0.id == id }) { declined.insert(Key(script: r.script, digest: r.digest, read: r.read)) }
        }
        settle(id, .declined)
    }

    /// A run ended: what only it waited for is asked no more.
    func end(run: UUID) {
        let gone: Bool = lock.withLock {
            let before = requests.filter { $0.answer == .asking }.count
            for i in requests.indices { requests[i].runs.remove(run) }
            requests.removeAll { $0.runs.isEmpty }
            return requests.filter { $0.answer == .asking }.count != before
        }
        if gone { changed() }
    }

    /// For a check: as if nothing was ever asked.
    func reset() { lock.withLock { requests = []; declined = [] } }

    private func settle(_ id: String, _ answer: Answer) {
        lock.withLock { if let i = requests.firstIndex(where: { $0.id == id }) { requests[i].answer = answer } }
        changed()
    }

    private func changed() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: ScriptProposals.changed, object: nil)
            (NSApp.delegate as? AppDelegate)?.workbench?.sessions.onChange?()
        }
    }

    private func announce(_ r: Request) {
        changed()
        DispatchQueue.main.async {
            (NSApp.delegate as? AppDelegate)?.workbench?.toast.show("\(r.script) asks to read \(r.read.field) of the app's traffic", action: "Answer…") {
                Self.confirm(r.id)
            }
        }
    }

    /// The question in a window of its own, for the toast and Settings. Main thread.
    static func confirm(_ id: String) {
        guard let r = shared.pending().first(where: { $0.id == id }) else { return }
        let a = NSAlert()
        a.messageText = "Allow \(r.script) to read \(r.read.field)?"
        a.informativeText = question(r)
        a.addButton(withTitle: "Allow")
        a.addButton(withTitle: "Don't Allow")
        a.buttons.first?.keyEquivalent = ""   // no Return key: allowing is never a reflex
        answer(id, allow: a.runModal() == .alertFirstButtonReturn)
    }

    /// What the person is asked, in words.
    static func question(_ r: Request) -> String {
        "\(r.script), a script an agent proposed and you approved, is running and asks to read \(r.read.field) from the app's answers from \(r.read.address). "
            + "Its proposal named this read; you left it unticked. Allowed, it reads that one field from now on, masked in its output like a secret, and nothing else of the traffic."
    }

    /// The person's click, from any of the places that ask. Main thread.
    static func answer(_ id: String, allow: Bool) {
        guard allow else { shared.decline(id); return }
        do { try shared.allow(id) } catch {
            let a = NSAlert()
            a.messageText = "The read was not allowed"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }
}
