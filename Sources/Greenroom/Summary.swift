import AppKit

/// What one session took, kept after its worktree is gone: the Summary window's row for it. A session is a branch
/// of a repository, so the same worktree on another branch is another entry.
///
/// Everything here is counted on this Mac from what happened in Greenroom, and stays on it. Three numbers are
/// Greenroom's own (the time, the reviews, the rounds of changes); one only the person can know, and they count it
/// themselves (`missed`).
/// Why a defect or rework slipped past green checks (docs/SDLC-PLAN.md, S10).
enum EscapeReason: String, Codable, CaseIterable, Identifiable {
    case missingSpec = "Missing spec criterion"
    case visualLayout = "Visual / layout miss"
    case edgeCase = "Edge-case state"
    case agentWord = "Agent's-word check wrong"
    case regression = "Untouched screen regression"

    var id: String { rawValue }
}

struct SummaryEntry: Codable, Equatable, Identifiable {
    /// The repository's folder and the branch.
    var id: String
    var repository: String
    var branch: String
    /// The spec's title when it has one, else the branch.
    var title: String
    /// The issue or ticket the spec comes from.
    var link: String?
    var first: Date
    var last: Date
    /// Seconds the person had the session chosen with Greenroom in front, while they were at the Mac
    /// (`TimeOnSession`). Time spent reading the agent in its own window is not Greenroom's to see.
    var attention: TimeInterval = 0
    /// Reviews its agent asked for.
    var asked = 0
    /// Times the person asked for changes: the rounds of rework.
    var rework = 0
    /// Of those, the times every criterion of the spec stood as passed: what the checks did not catch.
    var reworkAfterGreen = 0
    var approved: Date?
    var merged: Date?
    /// Defects the person found that the checks had passed: their own count, set in the Summary window.
    var missed = 0
    /// Escape reason tags for rework-after-green or missed defects (docs/SDLC-PLAN.md, S10).
    var escapes: [EscapeReason] = []
    /// The spec's criteria as they last stood: how many, passed, failed, and passed on the agent's word alone.
    var criteria = 0, passed = 0, failed = 0, words = 0

    /// Where it stands, in a word.
    var outcome: String {
        if merged != nil { return "Merged" }
        if approved != nil { return "Approved" }
        if asked > 0 || rework > 0 { return "In review" }
        return "In progress"
    }

    private enum Keys: String, CodingKey {
        case id, repository, branch, title, link, first, last, attention, asked, rework, reworkAfterGreen, approved, merged, missed, escapes, criteria, passed, failed, words
    }

    init(id: String, repository: String, branch: String, at: Date) {
        self.id = id; self.repository = repository; self.branch = branch; title = branch; first = at; last = at
    }

    // A file written before a count existed still reads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        repository = try c.decode(String.self, forKey: .repository)
        branch = try c.decode(String.self, forKey: .branch)
        title = (try? c.decode(String.self, forKey: .title)) ?? branch
        link = try? c.decodeIfPresent(String.self, forKey: .link)
        first = try c.decode(Date.self, forKey: .first)
        last = (try? c.decode(Date.self, forKey: .last)) ?? first
        attention = (try? c.decode(TimeInterval.self, forKey: .attention)) ?? 0
        func n(_ k: Keys) -> Int { (try? c.decode(Int.self, forKey: k)) ?? 0 }
        asked = n(.asked); rework = n(.rework); reworkAfterGreen = n(.reworkAfterGreen); missed = n(.missed)
        escapes = (try? c.decodeIfPresent([EscapeReason].self, forKey: .escapes)) ?? []
        criteria = n(.criteria); passed = n(.passed); failed = n(.failed); words = n(.words)
        approved = try? c.decodeIfPresent(Date.self, forKey: .approved)
        merged = try? c.decodeIfPresent(Date.self, forKey: .merged)
    }
}

/// An issue the person filed about Greenroom, as GitHub last said it.
struct SummaryIssue: Codable, Equatable, Identifiable {
    var number: Int
    var title: String
    var open: Bool
    var created: Date
    var closed: Date?
    var url: String?
    var id: Int { number }
}

/// The record behind the Summary window: an entry a session, and the issues GitHub last listed. One small file in
/// the state folder (`summary.json`), written a few seconds after a change so a burst of changes is one write.
/// Main thread only.
final class SummaryStore {
    static let shared = SummaryStore()

    /// The time, for a check to move.
    static var now: () -> Date = { Date() }
    /// How many entries are kept (the ones longest untouched go).
    static let kept = 400

    /// What a worktree's session is, asked when something happens in it. Nil: it is no session's.
    struct Facts { var id: String; var repository: String; var branch: String; var merged: Bool }
    var describe: ((String) -> Facts?)?
    /// Told when what the window shows changed.
    var onChange: (() -> Void)?

    private(set) var entries: [SummaryEntry] = []
    private(set) var issues: [SummaryIssue] = []
    /// When GitHub was last asked for the issues (nil: never).
    private(set) var issuesAt: Date?
    private var file: URL?
    private var writing: DispatchWorkItem?

    private struct Stored: Codable {
        var entries: [SummaryEntry]
        var issues: [SummaryIssue]?
        var issuesAt: Date?
    }

    // Dates as numbers: they read back as exactly what was written.
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e }()

    /// Uses the state folder ROOT (the check's own, so a check never touches the person's).
    func use(root: URL) {
        flush()
        file = root.appendingPathComponent("summary.json")
        entries = []; issues = []; issuesAt = nil
        guard let file, let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        entries = s.entries
        issues = s.issues ?? []
        issuesAt = s.issuesAt
    }

    /// Writes what is waiting to be written, now (the app is quitting, or a check reads the file).
    func flush() {
        guard let pending = writing else { return }
        pending.cancel()
        writing = nil
        write()
    }

    private func write() {
        guard let file, let data = try? Self.encoder.encode(Stored(entries: entries, issues: issues.isEmpty ? nil : issues, issuesAt: issuesAt)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func changed() {
        onChange?()
        guard writing == nil else { return }
        let item = DispatchWorkItem { [weak self] in self?.writing = nil; self?.write() }
        writing = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    /// Changes the entry of a worktree's session, making it when this is the first thing known of it.
    private func change(_ worktree: String, _ edit: (inout SummaryEntry) -> Void) {
        guard let facts = describe?(worktree) else { return }
        let now = Self.now()
        var i = entries.firstIndex { $0.id == facts.id }
        if i == nil {
            entries.append(SummaryEntry(id: facts.id, repository: facts.repository, branch: facts.branch, at: now))
            if entries.count > Self.kept, let oldest = entries.indices.dropLast().min(by: { entries[$0].last < entries[$1].last }) { entries.remove(at: oldest) }
            i = entries.count - 1
        }
        guard let i else { return }
        let before = entries[i]
        edit(&entries[i])
        if facts.merged, entries[i].merged == nil { entries[i].merged = now }
        guard entries[i] != before || before.first == now else { return }
        entries[i].last = now
        changed()
    }

    /// A session's work changed (WorkStore): a review asked for, an answer given, a spec declared, a criterion
    /// ticked. What happened is told from the difference.
    func observe(_ worktree: String, before: Work, after: Work) {
        // Only what the window shows makes an entry: a comment or a turn's end alone does not.
        let asked = after.reviewWaiting != nil && before.reviewWaiting == nil
        let answered = after.review?.answered != nil && after.review?.answered != before.review?.answered
        guard asked || answered || after.spec != before.spec || after.checks.count != before.checks.count else { return }
        change(worktree) { e in
            if asked { e.asked += 1 }
            if answered, let answer = after.review?.answer {
                switch answer {
                case .approved: e.approved = after.review?.answered
                case .changes:
                    e.rework += 1
                    e.approved = nil
                    // Every criterion stood as passed, and the person still found something to change.
                    if let c = before.spec?.criteria, !c.isEmpty, c.allSatisfy({ $0.state == .passed }) { e.reworkAfterGreen += 1 }
                }
            }
            if let spec = after.spec {
                e.title = spec.title
                e.link = spec.link
                e.criteria = spec.criteria.count
                e.passed = spec.criteria.filter { $0.state == .passed }.count
                e.failed = spec.criteria.filter { $0.state == .failed }.count
                e.words = spec.criteria.filter { $0.state == .passed && $0.said != nil }.count
            }
        }
    }

    /// The person spent this long on the session (TimeOnSession).
    func attended(_ worktree: String, seconds: TimeInterval) {
        guard seconds > 0 else { return }
        change(worktree) { $0.attention += seconds }
    }

    /// The session's pull request was merged.
    func merged(_ worktree: String) {
        change(worktree) { if $0.merged == nil { $0.merged = Self.now() } }
    }

    /// The person's own count of what the checks missed.
    func setMissed(_ id: String, _ n: Int) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].missed != max(0, n) else { return }
        entries[i].missed = max(0, n)
        changed()
    }

    /// Toggles an escape reason tag on a session entry (docs/SDLC-PLAN.md, S10).
    func toggleEscape(_ id: String, _ reason: EscapeReason) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        if entries[i].escapes.contains(reason) { entries[i].escapes.removeAll { $0 == reason } }
        else { entries[i].escapes.append(reason) }
        changed()
    }

    /// Escape counts across all stored sessions, highest first.
    func escapeCounts() -> [(reason: EscapeReason, count: Int)] {
        var counts: [EscapeReason: Int] = [:]
        for e in entries { for r in e.escapes { counts[r, default: 0] += 1 } }
        return counts.map { ($0.key, $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.reason.rawValue < $1.reason.rawValue }
    }

    func remove(_ id: String) {
        guard entries.contains(where: { $0.id == id }) else { return }
        entries.removeAll { $0.id == id }
        changed()
    }

    func setIssues(_ list: [SummaryIssue]) {
        issues = list.sorted { $0.number > $1.number }
        issuesAt = Self.now()
        changed()
    }

    /// The issues filed while a session was worked on here: between the first and the last thing known of it.
    func issues(during e: SummaryEntry) -> [SummaryIssue] {
        let end = e.merged.map { max($0, e.last) } ?? e.last
        return issues.filter { $0.created >= e.first && $0.created <= end }
    }

    // MARK: Asking GitHub for the issues

    /// Greenroom's own repository on GitHub, where Help > Report Feedback files.
    static let repository: String = {
        let base = FeedbackBuilder.newIssueBaseURL
        let parts = base.replacingOccurrences(of: "https://github.com/", with: "").split(separator: "/")
        return parts.count >= 2 ? "\(parts[0])/\(parts[1])" : "aglose/greenroom"
    }()

    private static let stamp: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()

    /// What `gh issue list --json number,title,state,createdAt,closedAt,url` printed.
    static func parse(_ json: String) -> [SummaryIssue]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] else { return nil }
        return rows.compactMap { o in
            guard let number = o["number"] as? Int, let created = (o["createdAt"] as? String).flatMap({ stamp.date(from: $0) }) else { return nil }
            return SummaryIssue(number: number, title: o["title"] as? String ?? "", open: (o["state"] as? String ?? "OPEN").uppercased() == "OPEN", created: created,
                                closed: (o["closedAt"] as? String).flatMap { stamp.date(from: $0) }, url: o["url"] as? String)
        }
    }

    /// Asks GitHub, through `gh` and the person's sign-in, for the issues they filed about Greenroom. Only when the
    /// person presses Refresh in the Summary window: nothing asks by itself. Answers why not, in gh's words.
    @MainActor
    func refreshIssues() async -> String? {
        let r = await GH.run(["issue", "list", "--repo", Self.repository, "--author", "@me", "--state", "all", "--limit", "500",
                              "--json", "number,title,state,createdAt,closedAt,url"], in: FileManager.default.homeDirectoryForCurrentUser, timeout: 60)
        guard r.status == 0 else { return r.status == 127 ? r.err : GH.why(r) }
        guard let list = Self.parse(r.out) else { return "gh's answer about the issues could not be read" }
        setIssues(list)
        return nil
    }

    // MARK: In words

    /// "42 min", "1 h 05 min", "under a minute".
    static func time(_ seconds: TimeInterval) -> String {
        let m = Int((seconds / 60).rounded())
        if seconds <= 0 { return "–" }
        if m < 1 { return "under a minute" }
        if m < 60 { return "\(m) min" }
        return "\(m / 60) h " + String(format: "%02d", m % 60) + " min"
    }

    /// The whole of it as a Markdown table, for a report: the numbers and no path of this Mac.
    func markdown() -> String {
        let rows = entries.sorted { $0.last > $1.last }
        func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
        var out = ["| Session | Outcome | Your time in Greenroom | Rework rounds | Missed by the checks | Issues filed | Criteria passed |", "| --- | --- | --- | --- | --- | --- | --- |"]
        for e in rows {
            let filed = issuesAt == nil ? "–" : String(issues(during: e).count)
            let criteria = e.criteria == 0 ? "–" : "\(e.passed) of \(e.criteria)" + (e.words > 0 ? " (\(e.words) the agent's word)" : "")
            out.append("| \(cell(e.title)) (\(cell(e.repository)), \(cell(e.branch))) | \(e.outcome) | \(Self.time(e.attention)) | \(e.rework) | \(e.missed) | \(filed) | \(criteria) |")
        }
        let total = rows.reduce(0) { $0 + $1.attention }
        out.append("")
        out.append("\(rows.count) session\(rows.count == 1 ? "" : "s"), \(rows.filter { $0.merged != nil }.count) merged. Your time in Greenroom: \(Self.time(total)). "
            + "Rework rounds: \(rows.reduce(0) { $0 + $1.rework }). Missed by the checks: \(rows.reduce(0) { $0 + $1.missed }).")
        if issuesAt != nil {
            out.append("Issues filed about Greenroom: \(issues.count), \(issues.filter { !$0.open }.count) solved.")
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// Retro export focused on check escapes and skill/spec improvements (zero local paths).
    func retroMarkdown() -> String {
        let rows = entries.sorted { $0.last > $1.last }
        let rework = rows.reduce(0) { $0 + $1.rework }
        let afterGreen = rows.reduce(0) { $0 + $1.reworkAfterGreen }
        let missed = rows.reduce(0) { $0 + $1.missed }
        let totalWords = rows.reduce(0) { $0 + $1.words }
        let totalPassed = rows.reduce(0) { $0 + $1.passed }
        var out = ["# Greenroom SDLC Retro", ""]
        out.append("- Sessions: \(rows.count) (\(rows.filter { $0.merged != nil }.count) merged)")
        out.append("- Rework rounds: \(rework) (\(afterGreen) after every criterion had passed)")
        out.append("- Missed by checks: \(missed)")
        if totalPassed > 0 { out.append("- Criteria passed on agent's word alone: \(totalWords) of \(totalPassed)") }
        let counts = escapeCounts()
        if !counts.isEmpty {
            out.append("")
            out.append("## Top Escape Categories")
            for (reason, c) in counts { out.append("- **\(reason.rawValue)**: \(c)") }
        }
        let escaped = rows.filter { $0.missed > 0 || $0.reworkAfterGreen > 0 || !$0.escapes.isEmpty }
        if !escaped.isEmpty {
            out.append("")
            out.append("## Sessions With Escapes")
            for e in escaped {
                let tags = e.escapes.isEmpty ? "untagged" : e.escapes.map(\.rawValue).joined(separator: ", ")
                out.append("- **\(e.title)** (\(e.repository), `\(e.branch)`): \(e.reworkAfterGreen) rework-after-green, \(e.missed) missed — \(tags)")
            }
        }
        return out.joined(separator: "\n") + "\n"
    }
}

/// Counts the time the person spends on a session: the seconds it is the chosen one while Greenroom is in front and
/// they are at the Mac. They count as there until five minutes after they last touched it (watching an agent work
/// is time spent; a Mac left alone is not).
///
/// It follows what changes (the chosen session, the app coming to the front or leaving it) and, only while a
/// session is being counted, one timer a minute that asks the system how long ago the Mac was touched. Its cost is
/// the same whatever the number of sessions.
final class TimeOnSession {
    /// The app's own: it counts nothing until `start`, so a check that chooses sessions moves no clock.
    static let shared: TimeOnSession = { let t = TimeOnSession(); t.following = false; return t }()

    /// The time, and how long ago the person touched the Mac, for a check to say.
    static var now: () -> Date = { Date() }
    static var idle: () -> TimeInterval = {
        // Any input, of any program: asked of the system, which needs no permission to say how long ago it was.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
    /// How long after their last touch the person still counts as there.
    static let away: TimeInterval = 300
    static let every: TimeInterval = 60

    /// The chosen session's worktree, asked when something changes. Nil: none is chosen.
    var chosen: (() -> String?)?
    /// Whether Greenroom is in front.
    var inFront: () -> Bool = { NSApp.isActive }
    /// Where the seconds go.
    var credit: (String, TimeInterval) -> Void = { SummaryStore.shared.attended($0, seconds: $1) }

    private var open: (worktree: String, since: Date)?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var following = true

    /// Begins following the app: called once, by the app itself and never under a check.
    func start() {
        guard observers.isEmpty else { return }
        following = true
        let nc = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.changed() })
        }
        observers.append(nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in self?.close() })
        changed()
    }

    /// The seconds since `since` that count: up to five minutes after the person's last touch.
    private func counted(since: Date) -> TimeInterval {
        let now = Self.now()
        let until = min(now, now.addingTimeInterval(Self.away - Self.idle()))
        return max(0, until.timeIntervalSince(since))
    }

    /// Credits what has run and stops counting.
    func close() {
        if let o = open { credit(o.worktree, counted(since: o.since)) }
        open = nil
        timer?.invalidate()
        timer = nil
    }

    /// The chosen session changed, or Greenroom came to the front or left it.
    func changed() {
        guard following else { return }
        let target = inFront() ? chosen?() : nil
        guard target != open?.worktree else { return }
        close()
        guard let target else { return }
        open = (target, Self.now())
        let t = Timer(timeInterval: Self.every, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Once a minute while a session is counted: what has run is credited, so a crash loses a minute at most.
    func tick() {
        guard let o = open else { return }
        credit(o.worktree, counted(since: o.since))
        open = (o.worktree, Self.now())
    }
}
