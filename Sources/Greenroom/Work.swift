import AppKit
import Foundation

/// Format used for per-criterion still frames captured when `check` ticks a spec criterion (docs/SDLC-PLAN.md, S3).
/// Kept locally under the build's evidence folder (`evidence/<build key>/checks/`).
enum EvidenceImageFormat: String, Codable, CaseIterable {
    case jpeg, png, webp

    static let key = "evidenceImageFormat"

    static var current: EvidenceImageFormat {
        get { CheckedDefault.string(key).flatMap(Self.init(rawValue:)) ?? .jpeg }
        set { CheckedDefault.set(newValue.rawValue, key) }
    }

    var label: String {
        switch self {
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .webp: return "WebP"
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .webp: return "webp"
        }
    }

    /// `cwebp` on standard Mac install paths, when present.
    static func cwebpPath() -> String? {
        for p in ["/opt/homebrew/bin/cwebp", "/usr/local/bin/cwebp", "/usr/bin/cwebp"] {
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// Downscales `cg` to at most `maxSize` px on its longest side and encodes it in `format`.
    /// Runs off the main thread. For `.webp`, uses `cwebp` when available and falls back cleanly to `.png` otherwise.
    static func encode(_ cg: CGImage, format: EvidenceImageFormat = .current, maxSize: Int = 720) -> (data: Data, ext: String)? {
        let longest = max(cg.width, cg.height)
        guard longest > 0 else { return nil }
        let scale = longest > maxSize ? CGFloat(maxSize) / CGFloat(longest) : 1
        let w = max(1, Int((CGFloat(cg.width) * scale).rounded()))
        let h = max(1, Int((CGFloat(cg.height) * scale).rounded()))
        let image: CGImage
        if scale < 1 {
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let scaled = ctx.makeImage() else { return nil }
            image = scaled
        } else {
            image = cg
        }
        let rep = NSBitmapImageRep(cgImage: image)
        switch format {
        case .jpeg:
            guard let d = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else { return nil }
            return (d, "jpg")
        case .png:
            guard let d = rep.representation(using: .png, properties: [:]) else { return nil }
            return (d, "png")
        case .webp:
            guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
            if let bin = cwebpPath(), let webp = encodeWebP(png: png, cwebp: bin) { return (webp, "webp") }
            return (png, "png")
        }
    }

    private static func encodeWebP(png: Data, cwebp: String) -> Data? {
        let tmp = FileManager.default.temporaryDirectory
        let id = UUID().uuidString
        let inURL = tmp.appendingPathComponent("gr-ev-\(id).png")
        let outURL = tmp.appendingPathComponent("gr-ev-\(id).webp")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        guard (try? png.write(to: inURL, options: .atomic)) != nil else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cwebp)
        p.arguments = ["-q", "82", "-quiet", inURL.path, "-o", outURL.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch { return nil }
        guard p.terminationStatus == 0, let out = try? Data(contentsOf: outURL), out.count > 12 else { return nil }
        return out
    }
}

/// What Greenroom knows of the work in one session (docs/AGENT-FIRST-SPEC.md, "The window"): the checks its agent
/// ran, when its turn last ended, what it asked for that only the person can give, and when the person last dealt
/// with it. It is what tells a session that is ready for review from one that is only quiet.
///
/// Nothing here is an agent's word alone: a check is noted by the `check` tool as it answers, a turn's end by the
/// harness's hook.
struct Work: Codable, Equatable {
    struct Check: Codable, Equatable {
        var at: Date
        var passed: Bool
        /// The answer's first line ("PASS | MainActivity").
        var summary: String
        /// The key of the build it ran on, when the session had one.
        var build: String?
        /// Set when it ran on a simulator that is not the session's: what that one runs (`Criterion.beside`).
        var beside: String?
    }

    /// What the session is for, as its agent declared it (`spec`).
    struct Spec: Codable, Equatable {
        struct Criterion: Codable, Equatable {
            enum State: String, Codable { case none, passed, failed }
            /// A pre-fix reproduction recorded via `check(phase: "repro")` or `replay(phase: "repro")` (docs/SDLC-PLAN.md, S6).
            struct Repro: Codable, Equatable {
                var at: Date
                var build: String?
                var why: String?
                var recording: String?
                var second: Double?
                var picture: String?
                /// Where the checked texts were on that picture (`Criterion.region`).
                var region: [Double]?
            }
            var text: String
            var state: State = .none
            /// What the check said when it failed.
            var note: String?
            var at: Date?
            /// The build the check ran on: a tick on an older build is said to be one.
            var build: String?
            /// The recording the moment can be seen in, and the second in it.
            var recording: String?
            var second: Double?
            /// A still frame captured when `check` ticked this criterion (`evidence/<build>/checks/...`).
            var picture: String?
            /// Where on the screen the nodes the check matched were, as x, y, width and height in fractions of the
            /// screen (so it holds for the downscaled `picture`): what the before/after export crops to (issue 196).
            /// Nil: the check matched no node, or ran before it was kept.
            var region: [Double]?
            /// Machine-observed proof channel when not screen text ("network", "accessibility", "tests", "snapshots", "replay", "changes").
            var proof: String?
            /// Recorded pre-fix bug reproduction (`Reproduced ✗ → Fixed ✓`).
            var repro: Repro?
            /// Set when the verdict is the agent's own judgement and nothing Greenroom saw: what it said of it ("" when
            /// it said nothing more). Nil: texts seen on screen.
            var said: String?
            /// The agent that checked it (`AgentTools.Connection.agent`).
            var by: String?
            /// That agent was a second one: it ran beside an agent that built the app or declared the spec, and was
            /// not one of them. Whether it still counts is asked of `Work.checkedByAnother`.
            var other: Bool?
            /// True when the independent verifier was a subagent inside the same harness rather than a separate session (S9).
            var subagent: Bool?
            /// Set when it was checked on a simulator that is not the session's: what that one runs (its APK's file
            /// name, never a path). `build` is then nil: an APK from anywhere is not claimed to be the session's build.
            var beside: String?

            /// Whether its verdict was read off the screen by `check` (texts, or the properties of nodes: #205), so its
            /// `picture` is of that verdict. The agent's word and another tool's proof keep no picture of their own.
            var seenOnScreen: Bool { Self.seenOnScreen(said: said, proof: proof) }
            static func seenOnScreen(said: String?, proof: String?) -> Bool { said == nil && (proof == nil || proof!.hasSuffix("properties")) }

            /// What it was checked on, when that is not BUILD, the session's build now. Nil: that build (or, with
            /// none known and nothing beside it, whatever ran).
            func on(_ build: String?) -> String? {
                if let beside { return "on \(beside), beside the session" }
                return build != nil && self.build != build ? "on an older build" : nil
            }
        }
        /// A criterion that was taken out of the spec after it had been checked, and how it stood then.
        struct Dropped: Codable, Equatable {
            var text: String
            var state: Criterion.State
            var at: Date
            /// The criterion's own (`Criterion.beside`): put back, it still says what it was checked on.
            var beside: String?
            /// "failed", "passed on app-ci.apk, beside the session".
            var how: String { (state == .failed ? "failed" : "passed") + (beside.map { " on \($0), beside the session" } ?? "") }
        }
        var title: String
        var text: String
        var criteria: [Criterion]
        /// An issue or pull request it comes from.
        var link: String?
        var at: Date
        /// The file of the worktree it was read from (`spec` with `file`), a digest of what was read, and how the
        /// file stood in git then. Nil: the agent declared it in its own words or it came from a 3rd-party source.
        var file: String?
        var fileDigest: String?
        var fileState: SpecFile.State?
        /// 3rd-party spec provenance ("jira", "prd", "erd", "linear", "notion", "confluence", "github-issue", "pasted", "doc")
        /// and optional identifier (e.g. "PROJ-1234") (docs/SDLC-PLAN.md, S5).
        var source: String?
        var sourceId: String?
        /// Steps under `## Reproduction` when a bug-fix spec includes them (docs/SDLC-PLAN.md, S6).
        var reproduction: [String]?
        /// What was taken out after it had been checked: the person is shown it, so a criterion that failed cannot
        /// leave a spec unseen. Optional so a file written before it existed still reads.
        var dropped: [Dropped]?

        /// Human-readable label for a 3rd-party spec source ("Jira PROJ-1234", "PRD", "ERD", "Pasted spec").
        var externalLabel: String? {
            guard let source, !source.isEmpty else { return nil }
            let name: String
            switch source.lowercased() {
            case "jira": name = "Jira"
            case "prd": name = "PRD"
            case "erd": name = "ERD"
            case "linear": name = "Linear"
            case "notion": name = "Notion"
            case "confluence": name = "Confluence"
            case "github-issue", "github": name = "GitHub Issue"
            case "pasted": name = "Pasted spec"
            case "doc": name = "Document"
            default: name = source.capitalized
            }
            if let sourceId, !sourceId.isEmpty { return "\(name) \(sourceId)" }
            return name
        }

        /// The criteria a `check` named: numbers (1 is the first, several as "2,3") or a criterion's text. Answers
        /// their indices, and the words that matched none.
        func indices(_ named: String) -> (found: [Int], unknown: [String]) {
            var found: [Int] = [], unknown: [String] = []
            let whole = named.trimmingCharacters(in: .whitespacesAndNewlines)
            let numbers = whole.split(whereSeparator: { ", ".contains($0) }).map { Int($0) }
            if !numbers.isEmpty, numbers.allSatisfy({ $0 != nil }) {
                for n in numbers.compactMap({ $0 }) { if criteria.indices.contains(n - 1) { found.append(n - 1) } else { unknown.append(String(n)) } }
            } else if let i = criteria.firstIndex(where: { $0.text.caseInsensitiveCompare(whole) == .orderedSame }) {
                found = [i]
            } else {
                let loose = criteria.indices.filter { criteria[$0].text.localizedCaseInsensitiveContains(whole) }
                if loose.count == 1 { found = loose } else if !whole.isEmpty { unknown = [whole] }
            }
            return (Array(Set(found)).sorted(), unknown)
        }
    }

    /// The agent said it is done (`review`), and what the person answered.
    struct Review: Codable, Equatable {
        enum Answer: String, Codable { case approved, changes }
        var summary: String
        var asked: Date
        var answer: Answer?
        var answered: Date?
        /// The commit the answer was given on: an approval stands for that commit and no other.
        var head: String?
        /// Whether the agent has been told the answer.
        var delivered = false
    }

    /// What was posted to the session's pull request of what was checked here (PullVerdict).
    struct Posted: Codable, Equatable {
        /// What the comment says, in short (`PullVerdict.signature`): the same again is not posted twice.
        var signature: String
        var head: String
        var at: Date
        var url: String?
    }

    /// Something the person told the agent, optionally about one node of the screen.
    struct Comment: Codable, Equatable, Identifiable {
        struct Pin: Codable, Equatable {
            /// The node's label (or what it is, when it has none), its frame in device pixels, and the screen it was on.
            var label: String
            var frame: [Int]
            var screen: String
            /// A picture of it, in the state folder.
            var picture: String?
        }
        var id: String
        var text: String
        var at: Date
        var pin: Pin?
        var delivered: Date?
        /// How it reached the agent: "review", "turn end", "feedback".
        var via: String?
    }

    var spec: Spec?
    var review: Review?
    var comments: [Comment] = []
    var checks: [Check] = []
    /// The agents that built this session's app or declared its spec: a criterion one of them ticks is not checked
    /// by a second agent. The newest eight.
    var authors: [String] = []
    var posted: Posted?
    /// When the agent's turn last ended (its harness's hook said so).
    var turnEnded: Date?
    /// When the person last dealt with it: a session they have looked at is not ready again until its agent does more.
    var settled: Date?
    /// What the agent asked for that only the person can give ("remote": the remote recipe's yes), and when.
    var asked: String?
    var askedAt: Date?

    /// The checks that ran on BUILD (nil: on whatever ran, for a session with no filed build). One on an APK beside
    /// the session is of neither.
    func checks(on build: String?) -> [Check] { checks.filter { $0.build == build && $0.beside == nil } }

    /// The comments the agent has not been given.
    var pending: [Comment] { comments.filter { $0.delivered == nil } }
    /// A review the agent asked for that the person has not answered.
    var reviewWaiting: Review? { review.flatMap { $0.answer == nil ? $0 : nil } }
    /// An answer the agent has not been told.
    var answerWaiting: Review? { review.flatMap { $0.answer != nil && !$0.delivered ? $0 : nil } }

    /// Whether a criterion's verdict is a second agent's: one that ran beside the agent that built or declared, and
    /// has not since become one of them.
    func checkedByAnother(_ c: Spec.Criterion) -> Bool {
        guard c.other == true, let by = c.by else { return false }
        return !authors.contains(by)
    }

    private enum Keys: String, CodingKey { case checks, turnEnded, settled, asked, askedAt, spec, review, comments, authors, posted }

    init() {}

    // A file written before a field existed still reads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        checks = (try? c.decodeIfPresent([Check].self, forKey: .checks)) ?? []
        turnEnded = try? c.decodeIfPresent(Date.self, forKey: .turnEnded)
        settled = try? c.decodeIfPresent(Date.self, forKey: .settled)
        asked = try? c.decodeIfPresent(String.self, forKey: .asked)
        askedAt = try? c.decodeIfPresent(Date.self, forKey: .askedAt)
        spec = try? c.decodeIfPresent(Spec.self, forKey: .spec)
        review = try? c.decodeIfPresent(Review.self, forKey: .review)
        comments = (try? c.decodeIfPresent([Comment].self, forKey: .comments)) ?? []
        authors = (try? c.decodeIfPresent([String].self, forKey: .authors)) ?? []
        posted = try? c.decodeIfPresent(Posted.self, forKey: .posted)
    }
}

/// Every session's `Work`, by its worktree's path. Kept in the state folder (`work/<slot>.json`, one small file a
/// session), so a session that was ready for review still is after Greenroom restarts. Main thread only.
final class WorkStore {
    static let shared = WorkStore()

    /// The time, for a check to move.
    static var now: () -> Date = { Date() }
    /// How many checks a session keeps (the oldest go).
    static let kept = 200

    private var all: [String: Work] = [:]
    private var loaded = Set<String>()
    /// Where the files are (nil: nothing is written, as before a store is set).
    private(set) var folder: URL?
    /// Told when a session's work changed.
    var onChange: (() -> Void)?

    /// Uses the state folder ROOT (the check's own, so a check never touches the person's).
    func use(root: URL) {
        folder = root.appendingPathComponent("work", isDirectory: true)
        all = [:]
        loaded = []
    }

    private func file(_ worktree: String) -> URL? {
        folder?.appendingPathComponent(SessionStore.slot(for: URL(fileURLWithPath: worktree)) + ".json")
    }

    func work(_ worktree: String) -> Work {
        if let w = all[worktree] { return w }
        guard loaded.insert(worktree).inserted, let file = file(worktree), let data = try? Data(contentsOf: file),
              let w = try? Self.decoder.decode(Work.self, from: data) else { return Work() }
        all[worktree] = w
        return w
    }

    // Dates as numbers: they read back as exactly what was written.
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e }()
    private static let decoder = JSONDecoder()

    /// Changes one session's work, and keeps it. Says nothing when the change changed nothing.
    func change(_ worktree: String, _ edit: (inout Work) -> Void) {
        var w = work(worktree)
        let before = w
        edit(&w)
        guard w != before else { return }
        all[worktree] = w
        loaded.insert(worktree)
        if let file = file(worktree), let data = try? Self.encoder.encode(w) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? data.write(to: file, options: .atomic)
        }
        SummaryStore.shared.observe(worktree, before: before, after: w)   // what the session took, kept after it is gone
        onChange?()
    }

    /// The `check` tool answered, on a simulator of this session, or on one that is not (`beside`: what that runs,
    /// and `build` is then nil). `criteria`: the spec's criteria it was about (their
    /// indices), ticked or marked failed with `why` and the moment in the recording.
    /// `said`: the verdict is the agent's own word, and what it said. `by`: the agent, and `other` whether it is a
    /// second one (AgentReviewTools.noteCheck).
    func noteCheck(_ worktree: String, passed: Bool, summary: String, build: String?, criteria: [Int] = [], why: String? = nil,
                   moment: (recording: String, second: Double)? = nil, picture: String? = nil, region: [Double]? = nil, proof: String? = nil,
                   said: String? = nil, by: String? = nil, other: Bool = false, subagent: Bool = false,
                   beside: String? = nil) {
        change(worktree) { w in
            let now = Self.now()
            w.checks.append(Work.Check(at: now, passed: passed, summary: summary, build: build, beside: beside))
            if w.checks.count > Self.kept { w.checks.removeFirst(w.checks.count - Self.kept) }
            for i in criteria where w.spec?.criteria.indices.contains(i) == true {
                w.spec?.criteria[i].state = passed ? .passed : .failed
                w.spec?.criteria[i].note = passed ? nil : why
                w.spec?.criteria[i].at = now
                w.spec?.criteria[i].build = build
                w.spec?.criteria[i].recording = moment?.recording
                w.spec?.criteria[i].second = moment?.second
                // A check that looked at the screen and kept no picture (one beside the session, or a capture that
                // failed) leaves none: an earlier one would be taken for this verdict's (issue 196). The agent's word
                // and another tool's proof leave the last one for the panel, and are never exported with it.
                if picture != nil || Work.Spec.Criterion.seenOnScreen(said: said, proof: proof) { w.spec?.criteria[i].picture = picture; w.spec?.criteria[i].region = picture == nil ? nil : region }
                w.spec?.criteria[i].proof = proof
                w.spec?.criteria[i].said = said
                w.spec?.criteria[i].by = by
                w.spec?.criteria[i].other = other ? true : nil
                w.spec?.criteria[i].subagent = (other && subagent) ? true : nil
                w.spec?.criteria[i].beside = beside
            }
        }
    }

    /// Records a pre-fix bug reproduction (`phase: "repro"`) on criteria so a later pass shows `Reproduced ✗ → Fixed ✓`.
    func noteRepro(_ worktree: String, build: String?, criteria: [Int], why: String?, moment: (recording: String, second: Double)? = nil, picture: String? = nil,
                   region: [Double]? = nil) {
        change(worktree) { w in
            let now = Self.now()
            let r = Work.Spec.Criterion.Repro(at: now, build: build, why: why, recording: moment?.recording, second: moment?.second, picture: picture,
                                              region: picture == nil ? nil : region)
            for i in criteria where w.spec?.criteria.indices.contains(i) == true {
                w.spec?.criteria[i].repro = r
            }
        }
    }

    /// Folder for still frames captured when `check` ticks a criterion: under the build's evidence folder when known
    /// (pruned with the build), else under `work/checks/<slot>/`.
    func checkEvidenceFolder(for worktree: String, build: String?) -> URL? {
        if let build, !build.isEmpty {
            let dir = SessionStore.shared.root.appendingPathComponent("evidence/\(build)/checks", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return dir
        }
        guard let folder else { return nil }
        let dir = folder.appendingPathComponent("checks/\(SessionStore.slot(for: URL(fileURLWithPath: worktree)))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    /// How many criteria taken out of a spec are remembered.
    static let keptDropped = 40

    /// `spec`: what the session is for. Declared again it replaces the one before; a criterion whose words did not
    /// change keeps its tick. One that had been checked and is no longer there is remembered as taken out, until
    /// its words are back (and it then stands as it stood). `file`: the file of the worktree it was read from.
    func setSpec(_ worktree: String, title: String, text: String, criteria: [String], link: String?,
                 file: SpecFile.Source? = nil, source: String? = nil, sourceId: String? = nil, reproduction: [String]? = nil) {
        change(worktree) { w in
            let old = w.spec?.criteria ?? []
            let now = Self.now()
            let before = w.spec?.dropped ?? []
            // One that was taken out and is put back stands as it stood: leaving and returning unticks nothing.
            let next = criteria.map { words -> Work.Spec.Criterion in
                if let kept = old.first(where: { $0.text == words }) { return kept }
                guard let back = before.last(where: { $0.text == words }) else { return Work.Spec.Criterion(text: words) }
                return Work.Spec.Criterion(text: words, state: back.state, note: back.state == .failed ? "taken out of the spec and put back" : nil, at: back.at, beside: back.beside)
            }
            var dropped = before.filter { !criteria.contains($0.text) }
            for c in old where c.state != .none && !criteria.contains(c.text) { dropped.append(Work.Spec.Dropped(text: c.text, state: c.state, at: now, beside: c.beside)) }
            if dropped.count > Self.keptDropped { dropped.removeFirst(dropped.count - Self.keptDropped) }
            w.spec = Work.Spec(title: title, text: text, criteria: next, link: link, at: now, file: file?.relative, fileDigest: file?.digest,
                               fileState: file?.state, source: source, sourceId: sourceId,
                               reproduction: reproduction?.isEmpty == false ? reproduction : nil,
                               dropped: dropped.isEmpty ? nil : dropped)
        }
    }

    /// How a spec's file stands in git now (it was committed since it was read, say).
    func setSpecFileState(_ worktree: String, _ state: SpecFile.State?) {
        change(worktree) { w in if w.spec?.file != nil { w.spec?.fileState = state } }
    }

    /// An agent built this session's app, or declared its spec.
    func noteAuthor(_ worktree: String, _ agent: String?) {
        guard let agent else { return }
        change(worktree) { w in
            guard !w.authors.contains(agent) else { return }
            w.authors.append(agent)
            if w.authors.count > 8 { w.authors.removeFirst(w.authors.count - 8) }
        }
    }

    /// What was checked was posted to the session's pull request.
    func notePosted(_ worktree: String, _ posted: Work.Posted) { change(worktree) { $0.posted = posted } }

    /// `review`: the agent says it is done. A review still waiting is joined: its summary is kept unless a new one is given.
    func askReview(_ worktree: String, summary: String?) {
        change(worktree) { w in
            if var r = w.reviewWaiting {
                if let summary, !summary.isEmpty { r.summary = summary }
                w.review = r
            } else {
                w.review = Work.Review(summary: summary ?? "", asked: Self.now())
            }
        }
    }

    /// The person's answer. With no review asked for (a session that became ready when its turn ended), the answer
    /// is kept all the same, for the agent to be told. Either way the person has dealt with the session.
    func answerReview(_ worktree: String, _ answer: Work.Review.Answer, head: String?) {
        change(worktree) { w in
            let now = Self.now()
            var r = w.reviewWaiting ?? Work.Review(summary: "", asked: w.turnEnded ?? now)
            r.answer = answer
            r.answered = now
            r.head = head
            r.delivered = false
            w.review = r
            w.settled = now
        }
    }

    /// The person tells the agent something. Answers the comment.
    @discardableResult
    func addComment(_ worktree: String, text: String, pin: Work.Comment.Pin? = nil) -> Work.Comment {
        let c = Work.Comment(id: UUID().uuidString, text: text, at: Self.now(), pin: pin)
        change(worktree) { w in
            w.comments.append(c)
            if w.comments.count > Self.kept { w.comments.removeFirst(w.comments.count - Self.kept) }
        }
        return c
    }

    /// Takes back a comment the agent has not been given (and its picture).
    func removeComment(_ worktree: String, id: String) {
        change(worktree) { w in
            for c in w.comments where c.id == id && c.delivered == nil { if let p = c.pin?.picture { try? FileManager.default.removeItem(atPath: p) } }
            w.comments.removeAll { $0.id == id && $0.delivered == nil }
        }
    }

    /// Where the pictures of a session's pinned comments are kept (made when asked for).
    func pins(_ worktree: String) -> URL? {
        guard let dir = file(worktree)?.deletingPathExtension().appendingPathExtension("pins") else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    /// Hands the agent everything it has not been told: the answer to its review and the comments. Marks them
    /// given, by `via`. Answers what there was (nil: nothing).
    func deliver(_ worktree: String, via: String) -> (answer: Work.Review?, comments: [Work.Comment])? {
        let w = work(worktree)
        let answer = w.answerWaiting, comments = w.pending
        guard answer != nil || !comments.isEmpty else { return nil }
        let now = Self.now()
        change(worktree) { w in
            if w.review?.answer != nil { w.review?.delivered = true }
            for i in w.comments.indices where w.comments[i].delivered == nil { w.comments[i].delivered = now; w.comments[i].via = via }
        }
        return (answer, comments)
    }

    /// What one `deliver` gave, put back as not given: the answer that carried it never reached the agent (its helper
    /// had given up waiting, or the harness's hook its few seconds). It is then handed over again, by the next call,
    /// `feedback` or turn's end, instead of being lost while it said it had been given.
    func undeliver(_ worktree: String, _ given: (answer: Work.Review?, comments: [Work.Comment])) {
        let ids = Set(given.comments.map(\.id))
        change(worktree) { w in
            if given.answer != nil { w.review?.delivered = false }
            for i in w.comments.indices where ids.contains(w.comments[i].id) { w.comments[i].delivered = nil; w.comments[i].via = nil }
        }
    }

    /// What `deliver` would hand over, in words, for an agent: the answer first, then each comment, a pinned one with
    /// its node. `pictures` are the files of the pinned ones' pictures, in order.
    /// `paths`: say where each picture is on disk (for a harness's hook, which carries words only).
    static func words(_ given: (answer: Work.Review?, comments: [Work.Comment]), paths: Bool = false) -> (text: String, pictures: [String]) {
        var lines: [String] = []
        if let a = given.answer?.answer {
            lines.append(a == .approved ? "approved" : "changes requested:")
        } else if !given.comments.isEmpty {
            lines.append(given.comments.count == 1 ? "1 comment from the person:" : "\(given.comments.count) comments from the person:")
        }
        var pictures: [String] = []
        for c in given.comments {
            lines.append("- " + c.text.replacingOccurrences(of: "\n", with: "\n  "))
            if let pin = c.pin {
                let f = pin.frame.count == 4 ? " [\(pin.frame[0]),\(pin.frame[1]),\(pin.frame[2]),\(pin.frame[3])]" : ""
                var where_ = "  pinned to \(ScreenNode.quote(pin.label))\(f)" + (pin.screen.isEmpty ? "" : " on \(pin.screen)")
                if let p = pin.picture, FileManager.default.fileExists(atPath: p) { pictures.append(p); where_ += paths ? " (picture: \(p))" : " (picture \(pictures.count))" }
                lines.append(where_)
            }
        }
        if given.answer?.answer == .changes, given.comments.isEmpty { lines.append("- (the person left no comment: ask them what to change)") }
        return (lines.joined(separator: "\n"), pictures)
    }

    /// The agent's turn ended (its harness's hook said so).
    func turnEnded(_ worktree: String) { change(worktree) { $0.turnEnded = Self.now() } }

    /// The person dealt with it. A review still waiting for an answer is taken back with it.
    func settle(_ worktree: String) {
        change(worktree) { w in
            w.settled = Self.now()
            if w.reviewWaiting != nil { w.review = nil }
        }
    }

    /// The agent asked for something only the person gives; `nil` when it was given, or no longer wanted.
    func ask(_ worktree: String, _ what: String?) {
        change(worktree) { w in
            guard w.asked != what else { return }
            w.asked = what
            w.askedAt = what == nil ? nil : Self.now()
        }
    }

    /// The session is gone (its worktree was removed): its file goes too.
    func forget(_ worktree: String) {
        all[worktree] = nil
        loaded.remove(worktree)
        if let file = file(worktree) {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: file.deletingPathExtension().appendingPathExtension("pins"))
        }
    }

    /// For a check: as if nothing was ever noted (the files stay).
    func reset() { all = [:]; loaded = [] }
}
