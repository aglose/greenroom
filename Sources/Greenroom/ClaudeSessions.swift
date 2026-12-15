import AppKit
import CoreServices

// The Claude Code link of docs/SESSIONS-PLAN.md ("5. The Claude Code link", "Show my Claude Code sessions").
// Reads, and only reads, three of Claude Code's own files, on this Mac, off the main thread, when the switch in
// Settings is on. They are not an interface Claude Code promises: every field is optional here, a file that does not
// parse is skipped without a word, and when nothing parses the rows stay plain worktree rows with one line saying so.

/// A pull request an agent's session opened, with its state when the desktop app recorded one.
struct AgentPR: Equatable {
    enum State: String { case open = "OPEN", merged = "MERGED", closed = "CLOSED" }
    var url: URL
    var state: State?
    /// The branch it is from, when known: a main checkout's sessions open pull requests from many branches.
    var branch: String?
    var number: Int? { Int(url.lastPathComponent) }
}

/// What is known of one agent's session: read from Claude Code's files, from T3 Code, or heard from a harness's hooks.
struct AgentSession: Equatable {
    enum Status: String { case working, idle, waiting }

    /// The session's working folder (symlinks resolved): a worktree, or a main checkout.
    var folder: URL
    /// The repository's main checkout when the files name it (the desktop app's `originCwd`).
    var repository: URL?
    var title: String?
    var status: Status = .idle
    var branch: String?
    var pullRequests: [URL] = []
    /// The same pull requests with their state and branch (the desktop app's files have them; a transcript's do not).
    var prs: [AgentPR] = []
    var lastActivity: Date?
    /// Whether the process of a `~/.claude/sessions/<pid>.json` file is still there.
    var running = false
    var archived = false
    /// Where it is known from: Claude Code's files, a T3 Code thread (T3Sessions.swift), or a harness's hooks
    /// (HookSessions.swift), all shown the same way.
    enum Source: String { case claude, t3, hook }
    var source: Source = .claude
    /// The T3 Code thread's id, or the id a harness's hooks gave (nil for sessions read from Claude Code's files).
    var id: String?
    /// The harness, for a session known from hooks ("Codex", "Cursor", "Claude Code").
    var harness: String? = nil
    /// Every id Claude Code's files give the session: a hook's session id is matched against them.
    var ids: Set<String> = []
    /// Whether a T3 Code thread has been settled (finished and put aside).
    var settled = false
    /// Model name when known (e.g. from T3 Code).
    var model: String? = nil
    /// Provider name when known (e.g. "antigravity", "claude", "codex").
    var provider: String? = nil
    /// Short single-line summary of the latest user request / what the session is working on.
    var summary: String? = nil
    /// Raw status string when known (e.g. "running", "waiting", "failed", "interrupted", "completed").
    var rawStatus: String? = nil
    /// Web/deep link to the thread when provided (T3 Code).
    var link: URL? = nil

    var pullRequest: URL? { pullRequests.first }
    /// Human-readable source name.
    var sourceName: String {
        switch source {
        case .t3: return "T3 Code"
        case .claude: return "Claude Code"
        case .hook: return harness ?? "Agent"
        }
    }
    /// T3 Code hosts threads for several harnesses. Its provider identifies the one doing the work.
    var harnessName: String {
        guard source == .t3, let name = provider?.lowercased() else { return sourceName }
        if name.contains("claude") { return "Claude Code" }
        if name.contains("codex") { return "Codex" }
        if name.contains("cursor") { return "Cursor" }
        if name.contains("antigravity") { return "Antigravity" }
        if name.contains("gemini") { return "Gemini CLI" }
        if name.contains("copilot") { return "Copilot" }
        return sourceName
    }

    /// The app "Open in ..." names: Claude's desktop app for Claude Code's sessions, else the harness itself.
    var appName: String { source == .claude || harness == "Claude Code" ? "Claude" : sourceName }
    /// Short readable model badge (trims verbose prefixes if present).
    var shortModel: String? {
        guard let m = model, !m.isEmpty else { return nil }
        return m.replacingOccurrences(of: "claude-", with: "")
    }
    /// What a row shows: the same session without the time of its last activity, which moves with every write.
    var shown: AgentSession { var c = self; c.lastActivity = nil; return c }
}

/// Where the three sources are. Injectable, so a check can point the reader at fixtures.
struct ClaudeRoots {
    /// `~/.claude/sessions`
    var sessions: URL
    /// `~/Library/Application Support/Claude/claude-code-sessions`
    var desktop: URL
    /// `~/.claude/projects`
    var projects: URL

    static var real: ClaudeRoots {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ClaudeRoots(sessions: home.appendingPathComponent(".claude/sessions", isDirectory: true),
                           desktop: home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true),
                           projects: home.appendingPathComponent(".claude/projects", isDirectory: true))
    }

    var all: [URL] { [sessions, desktop, projects] }
}

/// A repository that has Claude sessions but was not added to Sessions.
struct ClaudeOffer: Equatable {
    var repository: URL
    var count: Int
}

// MARK: Reader

/// Reads the three sources into `AgentSession` values. Pure of UI; safe on any queue.
enum ClaudeReader {
    struct Result {
        var sessions: [AgentSession] = []
        /// Files looked at, and how many of them gave a session: when the first is above zero and the second is not,
        /// Claude Code's files have changed shape.
        var seen = 0
        var parsed = 0
    }

    /// Every file the reader opened, for a check to assert that nothing was opened with the switch off; and how many
    /// files it asked for their time and how many folders it listed, for a check to hold a read to what changed.
    private static let lock = NSLock()
    private static var openedFiles: [String] = []
    /// Only a check keeps the list (it asks by resetting it): the app would add a path at every read for as long
    /// as it runs.
    private static var keepingOpened = false
    private static var askedCount = 0, listedCount = 0
    /// How many bytes of the files it took into memory, for a check to hold a large transcript to its two ends.
    private static var readCount = 0
    static var opened: [String] { lock.lock(); defer { lock.unlock() }; return openedFiles }
    static var asked: Int { lock.lock(); defer { lock.unlock() }; return askedCount }
    static var listed: Int { lock.lock(); defer { lock.unlock() }; return listedCount }
    static var bytesRead: Int { lock.lock(); defer { lock.unlock() }; return readCount }
    static func resetOpened() { lock.lock(); keepingOpened = true; openedFiles = []; askedCount = 0; listedCount = 0; readCount = 0; lock.unlock() }
    private static func note(_ url: URL) { lock.lock(); if keepingOpened { openedFiles.append(url.path) }; lock.unlock() }
    private static func count(asked: Int = 0, listed: Int = 0, read: Int = 0) { lock.lock(); askedCount += asked; listedCount += listed; readCount += read; lock.unlock() }

    /// A record before the sources are joined.
    struct Record {
        var ids: Set<String> = []
        var folder: String?
        var repository: String?
        var title: String?
        var pidName: String?
        var busy = false
        var waiting = false
        var alive = false
        var pid: Int32?
        var procStart: Date?
        var branch: String?
        var prs: [URL] = []
        var prInfo: [URL: (state: AgentPR.State?, branch: String?)] = [:]
        var date: Date?
        var archived = false
        var fromDesktop = false
        var summary: String?
    }

    /// What the reader keeps between reads: the parsed record of each file, by path, valid while the file's modified
    /// time and size are the same; where the files are, so that a read that follows the watcher's events lists and
    /// asks only what they name; and the folders whose symlinks were resolved since everything was last read. Only
    /// the process check is redone each time. One read at a time has it (`lock`, for the length of the read).
    final class Cache {
        struct Entry { var mtime: Date?; var size: Int?; var record: Record? }
        fileprivate let lock = NSLock()
        fileprivate var entries: [String: Entry] = [:]
        fileprivate var listing: Listing?
        fileprivate var resolved: [String: URL] = [:]
    }

    /// Where the files of the three sources were when they were last looked for: each source's paths, in order.
    fileprivate struct Listing {
        /// The roots it is of. `real` is each as the file system names it, which is how an event's path begins (a
        /// root given under `/tmp` is under `/private/tmp` there); nil for a root that was not there.
        var roots: [String]
        var real: [String?]
        var files: [[String]] = []
        /// When everything was last listed and asked.
        var whole: Date
    }

    /// What the watcher heard between two reads.
    struct Events {
        /// The paths its events named, as FSEvents gives them.
        var paths: Set<String> = []
        /// Events were dropped or joined, a root moved, or watching has just begun: only a read of everything can
        /// be gone by.
        var everything = false

        /// Events that say the others cannot be gone by: some were dropped, or joined into "look at everything
        /// below", or a root itself was made, moved or removed.
        static let distrusted = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
        /// More paths than this between two reads are not worth following one by one, and are not kept.
        static let most = 2_000

        /// Takes one callback's paths and flags in. Paths that did not come as strings, or not one flag a path,
        /// cannot be gone by either.
        mutating func hear(_ named: [String]?, _ flags: [FSEventStreamEventFlags]) {
            if let named, named.count == flags.count, !everything {
                for (path, flag) in zip(named, flags) {
                    if flag & Self.distrusted != 0 { everything = true } else { paths.insert(path) }
                }
                if paths.count > Self.most { everything = true }
            } else {
                everything = true
            }
            if everything { paths = [] }
        }
    }

    /// One of the three sources: its root, and which files under it are its own (by name, and by how many names
    /// below the root they are).
    private struct Source {
        var root: URL
        var ext: String
        var prefix = ""
        var least = 1, most = 1
    }
    private static let transcripts = 2
    private static func sources(of roots: ClaudeRoots) -> [Source] {
        [Source(root: roots.sessions, ext: "json"),                           // live terminal sessions
         Source(root: roots.desktop, ext: "json", prefix: "local_", most: 6), // the desktop app's sessions
         Source(root: roots.projects, ext: "jsonl", least: 2, most: 2)]       // transcripts, a folder a project
    }

    /// Transcripts not touched for this long are not opened at all.
    static let window: TimeInterval = 30 * 86_400
    /// A read that follows events reads everything instead when that was last done this long ago. It bounds what no
    /// event tells: a session's folder whose symlink now leads elsewhere, an event the system lost without a word.
    static let everythingAfter: TimeInterval = 300

    /// Reads everything: lists the three sources and asks every file its time.
    static func read(_ roots: ClaudeRoots, cache: Cache? = nil) -> Result {
        read(roots, cache: cache ?? Cache(), events: Events(everything: true))
    }

    /// A read after the watcher's events. It lists the folders and asks the files the events name and takes the rest
    /// as the last read left it, so a write to one transcript among a thousand costs one file and not a thousand.
    /// It reads everything instead when the events cannot be gone by: they say so themselves, one names a path under
    /// none of the roots or the folder of project folders itself, the roots are not the ones last read, a root has
    /// appeared, or everything was last read `everythingAfter` ago.
    static func read(_ roots: ClaudeRoots, cache: Cache, events: Events, now: Date = Date()) -> Result {
        cache.lock.lock(); defer { cache.lock.unlock() }
        let sources = sources(of: roots)
        if !follow(events, sources, cache, now) { everything(sources, cache, now) }
        return answer(cache, now)
    }

    /// Lists every source and asks every file, and forgets what a read that follows events must not go on trusting.
    private static func everything(_ sources: [Source], _ cache: Cache, _ now: Date) {
        var listing = Listing(roots: sources.map(\.root.path), real: sources.map { truePath(of: $0.root.path) }, whole: now)
        for (kind, source) in sources.enumerated() {
            var found: [(path: String, url: URL)] = []
            if kind == transcripts {
                // Every item of the folder of project folders is looked in as a folder (one that is none lists
                // nothing, a symlink to one too).
                let folders = (try? FileManager.default.contentsOfDirectory(at: source.root, includingPropertiesForKeys: nil)) ?? []
                count(listed: 1)
                for folder in folders { found += files(in: folder, at: source.root.path + "/" + folder.lastPathComponent, ext: source.ext, depth: 1) }
                found.sort { $0.path < $1.path }
            } else {
                found = files(in: source.root, at: source.root.path, ext: source.ext, depth: source.most).filter { $0.url.lastPathComponent.hasPrefix(source.prefix) }
            }
            for file in found { ask(file.url, file.path, kind, cache, now) }
            listing.files.append(found.map(\.path))
        }
        let listed = Set(listing.files.joined())
        cache.entries = cache.entries.filter { listed.contains($0.key) }
        cache.listing = listing
        cache.resolved = [:]
    }

    /// Brings the cache up to date with what the watcher heard, or answers false when only a read of everything can.
    private static func follow(_ events: Events, _ sources: [Source], _ cache: Cache, _ now: Date) -> Bool {
        guard !events.everything, var listing = cache.listing, listing.roots == sources.map(\.root.path) else { return false }
        let age = now.timeIntervalSince(listing.whole)
        guard age >= 0, age < everythingAfter else { return false }
        // A root that was not there when everything was read, and is now, has never been listed.
        for (kind, source) in sources.enumerated() where listing.real[kind] == nil && truePath(of: source.root.path) != nil { return false }
        // The cache gives its listing up while it is changed (it is then the one holder of the paths, which are
        // changed in place) and has it back at the end; with none, the read of everything that follows makes it anew.
        cache.listing = nil
        let heads = listing.real.map { root in root.map { (root: $0, head: $0 + "/", count: $0.count + 1) } }
        for heard in events.paths {
            // Which source it is in, and the names below that root.
            var place: (kind: Int, names: [Substring])?
            for (kind, head) in heads.enumerated() {
                guard let head else { continue }
                if heard == head.root { place = (kind, []) } else if heard.hasPrefix(head.head) { place = (kind, heard.dropFirst(head.count).split(separator: "/")) }
                if place != nil { break }
            }
            guard let (kind, names) = place else { return false }   // under none of the roots as they were
            let source = sources[kind]
            // A folder here would hold files of the source; a file here would be one of them. Anything else (a
            // subagent's transcript, three folders down, is most of what Claude Code writes) is not looked at.
            let folder = names.count < source.most
            let file = names.count >= source.least && names.count <= source.most
                && (String(names[names.count - 1]) as NSString).pathExtension == source.ext && names[names.count - 1].hasPrefix(source.prefix)
            guard folder || file else { continue }
            // A change to the folder of project folders itself is a change to any of them.
            if kind == transcripts, names.isEmpty { return false }
            let path = names.isEmpty ? source.root.path : source.root.path + "/" + names.joined(separator: "/")
            let url = URL(fileURLWithPath: path)
            var values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey, .nameKey])
            count(asked: 1)
            // A volume that does not tell letter case apart answers for a name the item does not have: a transcript
            // renamed in case only answered for its old name and its new, an event named both, and it was two
            // sessions until everything was read. By a name that is its own but for the case, it is not there.
            // The item is then asked by its own name with what was just learned of it, which costs no call: an event
            // can name a transcript by a name it does not have and never by its own (a file moved over one whose name
            // differs in case keeps that one's name), and its row would otherwise wait for a read of everything.
            var own: (path: String, url: URL, values: URLResourceValues)?
            if let last = names.last, let found = values, let name = found.name, name != last, name.caseInsensitiveCompare(String(last)) == .orderedSame {
                if file, found.isDirectory != true, (name as NSString).pathExtension == source.ext, name.hasPrefix(source.prefix) {
                    let path = (path as NSString).deletingLastPathComponent + "/" + name
                    own = (path, URL(fileURLWithPath: path), found)
                }
                values = nil
            }
            if folder {
                // What was under it is looked for again, unless it is a file of the source and so never was a folder.
                var dropped: [String] = []
                if !position(of: path, in: listing.files[kind]).found {
                    let under = path + "/"
                    dropped = listing.files[kind].filter { $0.hasPrefix(under) }
                    if !dropped.isEmpty { listing.files[kind].removeAll { $0.hasPrefix(under) } }
                }
                if values?.isDirectory == true {
                    for found in files(in: url, at: path, ext: source.ext, depth: source.most - names.count) where found.url.lastPathComponent.hasPrefix(source.prefix) {
                        insert(found.path, into: &listing.files[kind])
                        ask(found.url, found.path, kind, cache, now)
                    }
                }
                for gone in dropped where !position(of: gone, in: listing.files[kind]).found { cache.entries[gone] = nil }
            }
            if file {
                if let values, values.isDirectory != true {
                    insert(path, into: &listing.files[kind])
                    ask(url, path, kind, cache, now, values: values)
                } else {
                    let at = position(of: path, in: listing.files[kind])
                    if at.found { listing.files[kind].remove(at: at.index) }
                    cache.entries[path] = nil
                }
                if let own {
                    insert(own.path, into: &listing.files[kind])
                    ask(own.url, own.path, kind, cache, now, values: own.values)
                }
            }
        }
        cache.listing = listing
        return true
    }

    /// Where a path is in a source's paths, or where it would go: they are kept in order.
    private static func position(of path: String, in paths: [String]) -> (index: Int, found: Bool) {
        var low = 0, high = paths.count
        while low < high {
            let middle = (low + high) / 2
            if paths[middle] < path { low = middle + 1 } else { high = middle }
        }
        return (low, low < paths.count && paths[low] == path)
    }

    private static func insert(_ path: String, into paths: inout [String]) {
        let at = position(of: path, in: paths)
        if !at.found { paths.insert(path, at: at.index) }
    }

    /// Asks a file its time and size, and reads it when they are not what they were when it was last read. A
    /// transcript whose time is out of the window is not opened, and keeps no record. `values`: the answer, when the
    /// file was asked already.
    private static func ask(_ file: URL, _ path: String, _ kind: Int, _ cache: Cache, _ now: Date, values: URLResourceValues? = nil) {
        if values == nil { count(asked: 1) }
        let v = values ?? (try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]))
        let mtime = v?.contentModificationDate, size = v?.fileSize
        if kind == transcripts, let mtime, now.timeIntervalSince(mtime) > window { cache.entries[path] = nil; return }
        if let entry = cache.entries[path], entry.mtime == mtime, entry.size == size { return }
        let name = file.deletingPathExtension().lastPathComponent
        var record: Record?
        // What Foundation makes while a file is read and parsed (the bytes, the objects of each line) is given back
        // here, a file at a time. A dispatch queue gives it back only when its block ends, and a first read's block
        // reads every file: 1,400 transcripts were 350 MB held at once, which left 120 MB of the heap dirty for
        // good though almost nothing in it was still in use.
        autoreleasepool {
            switch kind {
            case 0: record = json(file).flatMap { Record(pid: $0) }
            case 1: record = json(file).flatMap { Record(desktop: $0) }
            default: record = Record(transcript: file)   // the first line and the end only
            }
        }
        if kind != 0 { record?.ids.insert(name) }
        cache.entries[path] = Cache.Entry(mtime: mtime, size: size, record: record)
    }

    /// The sessions of the files as the cache has them. Each pid file's process is looked for now, and each
    /// transcript's time held against the window now: a session ends, and a transcript grows old, with no event.
    private static func answer(_ cache: Cache, _ now: Date) -> Result {
        var result = Result()
        var records: [Record] = []
        records.reserveCapacity(cache.entries.count)
        for (kind, paths) in (cache.listing?.files ?? []).enumerated() {
            for path in paths {
                result.seen += 1
                guard let entry = cache.entries[path], var record = entry.record else { continue }
                if kind == transcripts, let mtime = entry.mtime, now.timeIntervalSince(mtime) > window { continue }
                if let pid = record.pid { record.alive = isAlive(pid, startedBefore: record.procStart) }
                result.parsed += 1
                records.append(record)
            }
        }
        result.sessions = sessions(of: group(records), resolved: &cache.resolved)
        return result
    }

    /// The records gathered into groups that share no id, in the order each group's first record came. A record joins
    /// the earliest group it shares an id with; the later groups it also touches (it bridged them) are folded into
    /// that one, in their order. Each id names the group that holds it, so a record costs its own ids and not a look
    /// at every group: with a thousand transcripts, and a read at every write Claude Code makes, looking at every
    /// group was a second of processor time a read (ClaudeScaleCheck holds this to a straight line).
    static func group(_ records: [Record]) -> [Record] {
        var groups: [Record?] = []      // a folded group leaves nil, so the others keep their place
        var holder: [String: Int] = [:] // id -> the index of the group that holds it
        holder.reserveCapacity(records.count * 2)   // an id or two a record: growing it as it filled was a third of the join
        for r in records {
            var hits: [Int] = []
            for id in r.ids { if let g = holder[id], !hits.contains(g) { hits.append(g) } }
            guard let first = hits.min() else {
                for id in r.ids { holder[id] = groups.count }
                groups.append(r)
                continue
            }
            var merged = merge(groups[first]!, r)
            for g in hits.sorted() where g != first {
                merged = merge(merged, groups[g]!)
                groups[g] = nil
            }
            if hits.count > 1 { for id in merged.ids { holder[id] = first } } else { for id in r.ids { holder[id] = first } }
            groups[first] = merged
        }
        return groups.compactMap { $0 }
    }

    static func sessions(of groups: [Record]) -> [AgentSession] {
        var resolved: [String: URL] = [:]
        return sessions(of: groups, resolved: &resolved)
    }

    /// `resolved`: the folders whose symlinks were followed already. Many sessions share a folder, and a cache keeps
    /// them from read to read, until everything is read again: following them was a fifth of a read's cost.
    static func sessions(of groups: [Record], resolved: inout [String: URL]) -> [AgentSession] {
        // A folder that is not there resolves to itself, and that answer is wrong once it is made (a session's file
        // can be written before its worktree is): it is kept for this read only.
        var missing: [String: URL] = [:]
        func res(_ p: String) -> URL {
            if let u = resolved[p] ?? missing[p] { return u }
            let u = resolve(p)
            if FileManager.default.fileExists(atPath: u.path) { resolved[p] = u } else { missing[p] = u }
            return u
        }
        return groups.compactMap { g in
            guard let folder = g.folder else { return nil }
            var status = AgentSession.Status.idle
            if g.alive && g.busy { status = .working }
            if g.waiting && !g.archived { status = .waiting }
            let prs = g.prs.map { AgentPR(url: $0, state: g.prInfo[$0]?.state, branch: g.prInfo[$0]?.branch) }
            return AgentSession(folder: res(folder), repository: g.repository.map(res), title: g.title ?? g.pidName, status: status,
                                 branch: g.branch, pullRequests: g.prs, prs: prs, lastActivity: g.date, running: g.alive, archived: g.archived,
                                 ids: g.ids, summary: g.summary)
        }
    }

    /// The first record's fields win where it has them (the desktop app's title over a transcript's, say); the
    /// order the sources are read in is the order of trust.
    static func merge(_ a: Record, _ b: Record) -> Record {
        var r = a
        r.ids.formUnion(b.ids)
        // The desktop app's own title is what the person sees there.
        if b.fromDesktop, let t = b.title { r.title = t } else { r.title = a.title ?? b.title }
        r.pidName = a.pidName ?? b.pidName
        r.folder = a.folder ?? b.folder
        r.repository = a.repository ?? b.repository
        r.busy = a.busy || b.busy
        r.waiting = a.waiting || b.waiting
        r.alive = a.alive || b.alive
        r.branch = a.branch ?? b.branch
        for u in b.prs where !r.prs.contains(u) { r.prs.append(u) }
        for (u, info) in b.prInfo where r.prInfo[u]?.state == nil { r.prInfo[u] = info }
        r.date = [a.date, b.date].compactMap { $0 }.max()
        r.archived = a.archived || b.archived
        r.fromDesktop = a.fromDesktop || b.fromDesktop
        r.summary = a.summary ?? b.summary
        return r
    }

    // MARK: Files

    /// The files with this extension under `dir`, `depth` folders down, in the order of their paths. `path` is the
    /// folder's, and each file's is made from it and the names below: a listing gives its items by the path the file
    /// system has for them, which need not begin as the root was given, and a file must have one path here however
    /// it was come by. Each is made once, as a string of this language: asking the URL again at every comparison
    /// compared Foundation's strings, a character at a time.
    private static func files(in dir: URL, at path: String, ext: String, depth: Int) -> [(path: String, url: URL)] {
        var found: [(path: String, url: URL)] = []
        var listed = 0
        func look(_ dir: URL, _ at: String, _ depth: Int) {
            guard depth > 0 else { return }
            listed += 1
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
            for item in items {
                if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    look(item, at + "/" + item.lastPathComponent, depth - 1)
                } else if item.pathExtension == ext {
                    var path = at + "/" + item.lastPathComponent
                    path.makeContiguousUTF8()
                    found.append((path, item))
                }
            }
        }
        look(dir, path, depth)
        count(listed: listed)
        return found.sorted { $0.path < $1.path }
    }

    /// A folder's path as the file system itself gives it, which is how FSEvents names what is in it; nil when it is
    /// not there.
    static func truePath(of path: String) -> String? {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        return buffer.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } }
    }

    /// A whole small file as a JSON object, or nil (unreadable, empty, truncated, not an object, or very large).
    fileprivate static func json(_ file: URL) -> [String: Any]? {
        note(file)
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: 1_000_000), !data.isEmpty else { return nil }
        count(read: data.count)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// How much of a transcript's start is read to find its first line: this much, and when the line does not end
    /// there, up to `headMost`. A longer first line is not read to its end (and so does not parse).
    static let headFirst = 4_096, headMost = 65_536

    /// The first line, and the lines of the last `tail` bytes. Never the whole file: of a transcript of 50 MB, or
    /// one whose lines are several MB each, it takes 36 KB. A file no longer than `headMost` is read whole, and
    /// every line after the first counts. The lines are parts of what was read and not copies of it. (A check holds
    /// them to the lines the plain way gives: ClaudeLargeCheck.)
    static func edges(of file: URL, tail: Int = 32_768) -> (first: Data?, last: [Data], modified: Date?) {
        note(file)
        guard let h = try? FileHandle(forReadingFrom: file) else { return (nil, [], nil) }
        defer { try? h.close() }
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil
        func take(_ data: Data?) -> Data { count(read: data?.count ?? 0); return data ?? Data() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: 0)
        if size <= UInt64(headMost) {
            let lines = lines(of: take(try? h.read(upToCount: headMost)))
            return (lines.first, Array(lines.dropFirst()), modified)
        }
        // Nearly every first line ends in the first few KB: the rest of the 64 KB was two thirds of what a read of
        // every transcript asked of the disk at launch.
        var head = take(try? h.read(upToCount: headFirst))
        if !endsFirstLine(head) { head.append(take(try? h.read(upToCount: headMost - head.count))) }
        let first = lines(of: head, most: 1).first
        try? h.seek(toOffset: size > UInt64(tail) ? size - UInt64(tail) : 0)
        var last = lines(of: take(try? h.readToEnd()))
        if size > UInt64(tail), !last.isEmpty { last.removeFirst() }   // cut in the middle
        return (first, last, modified)
    }

    /// The lines of `data` that are not empty, from its start, and no more than `most` of them. Each is a part of
    /// `data`, which it keeps in memory for as long as it is kept itself.
    private static func lines(of data: Data, most: Int = .max) -> [Data] {
        var ranges: [Range<Int>] = []
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            var at = 0
            while at < bytes.count, ranges.count < most {
                if bytes[at] == 10 { at += 1; continue }
                let end = memchr(base + at, 10, bytes.count - at).map { base.distance(to: UnsafeRawPointer($0)) } ?? bytes.count
                ranges.append(at..<end)
                at = end + 1
            }
        }
        return ranges.map { data[(data.startIndex + $0.lowerBound)..<(data.startIndex + $0.upperBound)] }
    }

    /// Whether the first line of `data` that is not empty ends in it.
    private static func endsFirstLine(_ data: Data) -> Bool {
        guard let start = data.firstIndex(where: { $0 != 10 }) else { return false }
        return data[start...].firstIndex(of: 10) != nil
    }

    /// Whether a process with this id exists and is the one the file was written by: a process that began more than a
    /// minute after the file says it started is a later process that reused the id.
    static func isAlive(_ pid: Int32, startedBefore start: Date? = nil) -> Bool {
        guard pid > 0, kill(pid, 0) == 0 || errno == EPERM else { return false }
        if let start, let actual = startTime(of: pid), actual.timeIntervalSince(start) > 60 { return false }
        return true
    }

    static func startTime(of pid: Int32) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_usec) / 1e6)
    }

    fileprivate static func resolve(_ path: String) -> URL { URL(fileURLWithPath: path).resolvingSymlinksInPath() }

    fileprivate static func string(_ v: Any?) -> String? {
        guard let s = v as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// A 32-bit integer from a JSON number or a numeric string; nil for a boolean, a fraction, or anything that does
    /// not fit (never a trap).
    fileprivate static func int32(_ v: Any?) -> Int32? {
        if let n = v as? NSNumber {
            guard CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            let d = n.doubleValue
            guard d.isFinite, d == d.rounded() else { return nil }
            return Int32(exactly: d)
        }
        return (v as? String).flatMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
    }

    fileprivate static func date(_ v: Any?) -> Date? {
        if let n = v as? NSNumber {
            guard CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            let d = n.doubleValue
            guard d.isFinite, abs(d) < 1e14 else { return nil }
            return Date(timeIntervalSince1970: d > 1e11 ? d / 1000 : d)
        }
        guard let s = v as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    fileprivate static func url(_ v: Any?) -> URL? {
        if let s = string(v), let u = URL(string: s), u.scheme != nil { return u }
        if let d = v as? [String: Any] { return url(d["url"] ?? d["prUrl"] ?? d["html_url"]) }
        return nil
    }

}

extension ClaudeReader.Record {
    /// `~/.claude/sessions/<pid>.json`: pid, sessionId, cwd, name, status, updatedAt, hostSessionId.
    init?(pid obj: [String: Any]) {
        self.init()
        folder = ClaudeReader.string(obj["cwd"])
        guard folder != nil else { return nil }
        for k in ["sessionId", "hostSessionId"] { if let s = ClaudeReader.string(obj[k]) { ids.insert(s) } }
        pidName = ClaudeReader.string(obj["name"])
        busy = (obj["status"] as? String) == "busy"
        pid = ClaudeReader.int32(obj["pid"])
        procStart = ClaudeReader.date(obj["procStart"] ?? obj["startedAt"])
        date = ClaudeReader.date(obj["updatedAt"])
    }

    /// A desktop app file: title, cwd, originCwd, folderPlace, isArchived, prs, lastActivityAt,
    /// interruptedAwaitingPerson, cliSessionId.
    init?(desktop obj: [String: Any]) {
        self.init()
        let place = obj["folderPlace"] as? [String: Any]
        let origin = place?["origin"] as? [String: Any]
        folder = ClaudeReader.string(obj["cwd"]) ?? ClaudeReader.string(place?["cwd"]) ?? ClaudeReader.string(obj["originCwd"])
        guard folder != nil else { return nil }
        repository = ClaudeReader.string(obj["originCwd"]) ?? ClaudeReader.string(origin?["cwd"])
        for k in ["cliSessionId", "sessionId"] { if let s = ClaudeReader.string(obj[k]) { ids.insert(s) } }
        title = ClaudeReader.string(obj["title"])
        archived = (obj["isArchived"] as? Bool) ?? false
        waiting = (obj["interruptedAwaitingPerson"] as? Bool) ?? false
        date = ClaudeReader.date(obj["lastActivityAt"])
        if let list = obj["prs"] as? [Any] {
            for item in list {
                guard let u = ClaudeReader.url(item) else { continue }
                if !prs.contains(u) { prs.append(u) }
                let d = item as? [String: Any]
                prInfo[u] = (ClaudeReader.string(d?["state"]).flatMap { AgentPR.State(rawValue: $0.uppercased()) }, ClaudeReader.string(d?["branch"]))
            }
        }
        fromDesktop = true
    }

    /// A transcript: cwd and gitBranch on its lines, a "custom-title" line, a "pr-link" line.
    init?(transcript file: URL) {
        self.init()
        let e = ClaudeReader.edges(of: file)
        var lines: [[String: Any]] = []
        for d in ([e.first].compactMap { $0 }) + e.last {
            if let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { lines.append(o) }
        }
        guard !lines.isEmpty else { return nil }
        // The first line that has a folder, the last that has a branch.
        folder = lines.compactMap { ClaudeReader.string($0["cwd"]) }.first
        guard folder != nil else { return nil }
        branch = lines.compactMap { ClaudeReader.string($0["gitBranch"]) }.last
        for o in lines {
            switch o["type"] as? String {
            case "custom-title": if let t = ClaudeReader.string(o["customTitle"]) { title = t }
            case "pr-link": if let u = ClaudeReader.url(o["prUrl"] ?? o["url"] ?? o["pr"]), !prs.contains(u) { prs.append(u) }
            default: break
            }
        }
        // The summary is of the last line the person wrote that gives one, so the lines are asked from the end and
        // no further: making one of every such line, to keep the last, was a quarter of a read of every transcript.
        for o in lines.reversed() where (o["type"] as? String) == "user" && (o["isMeta"] as? Bool) != true {
            guard let msg = o["message"] as? [String: Any] else { continue }
            let raw: String? = {
                if let s = ClaudeReader.string(msg["content"]) { return s }
                if let arr = msg["content"] as? [[String: Any]] {
                    return arr.first(where: { ($0["type"] as? String) == "text" }).flatMap { ClaudeReader.string($0["text"]) }
                }
                return nil
            }()
            if let raw, let snippet = T3Reader.cleanSnippet(raw) { summary = snippet; break }
        }
        date = e.modified
    }
}

// MARK: Model

/// The reader, its switch and its refresh. One instance (`shared`) for the app; roots are replaceable.
final class ClaudeSessions {
    static let shared = ClaudeSessions()
    static let defaultsKey = "claudeSessionsShow"

    var roots = ClaudeRoots.real

    private init() {
        // A hidden check (`--<name>-check`) never reads the real folders: it points `roots` at its fixtures itself.
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--") && $0.hasSuffix("-check") }) {
            enabledOverride = false
            let none = URL(fileURLWithPath: "/nonexistent-greenroom-check", isDirectory: true)
            roots = ClaudeRoots(sessions: none, desktop: none, projects: none)
        }
    }
    /// A check's own answer for the switch, so it never writes the person's preference.
    var enabledOverride: Bool?
    var enabled: Bool {
        get { enabledOverride ?? UserDefaults.standard.bool(forKey: Self.defaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.defaultsKey); changedSwitch() }
    }

    /// Every session read at the last refresh (none with the switch off).
    private(set) var sessions: [AgentSession] = []
    /// One line for the sidebar when files were found and none could be read; nil otherwise.
    private(set) var note: String?
    private(set) var offers: [ClaudeOffer] = []
    /// Told on the main thread after each refresh.
    var onChange: (() -> Void)?

    private var stream: FSEventStreamRef?
    /// What the stream was given to watch: each root's path, and whether the root was there.
    private struct Watched: Equatable { var path: String; var there: Bool }
    private var watching: [Watched] = []
    private let queue = DispatchQueue(label: "greenroom-claudesessions", qos: .utility)
    /// The debounce's one pending reload and when the burst of events it covers began. Under `lock`, since the
    /// event queue sets it and the main thread cancels it; nothing waits on the queue.
    private let lock = NSLock()
    private var pending: DispatchWorkItem?
    private var burstStart: Date?
    /// What the watcher has heard since a read last began. Under `lock`: the event queue adds to it, the read that
    /// answers for it takes it, the main thread empties it when watching stops or begins.
    private var heard = ClaudeReader.Events()
    private var scans = 0
    private let cache = ClaudeReader.Cache()
    private var generation = 0
    /// Which working out of the offers is the latest (the main thread's): that one publishes and tells `onChange`,
    /// an earlier one stops. Its own count and not `generation`, which every read moves on: a read that then finds
    /// nothing a row shows changed starts no working out of its own, so the one it had dropped was the only one
    /// that would have told of the change before it, and the rows kept their old titles.
    private var offersRun = 0
    private var mainCheckouts: [String: URL?] = [:]
    /// The main checkout of a folder, as git gives it. A check puts a slow one here: that a change is told however
    /// long git takes, and whatever is read meanwhile, cannot be held with a git that answers at once.
    var mainCheckout: @MainActor (URL) async -> URL? = { await Git.mainCheckout(of: $0) }
    private var loadedOnce = false

    deinit { stopWatching() }

    /// Starts or stops according to the switch, then reads once. Cheap to call again.
    func changedSwitch() {
        if enabled { startWatching() } else { stopWatching() }
        reload()
    }

    /// Reads the three sources on a utility queue and publishes the answer on the main thread: everything, every
    /// folder listed and every file asked its time. With the switch off it opens nothing and publishes an empty
    /// answer.
    func reload() { load(following: false) }

    /// `following`: the watcher's own reload. It reads what the events since the last read named, which is in step
    /// with what changed and not with how many sessions there are (a busy session writes every second or so, all
    /// day), and tells no one when no session changed in a way a row shows.
    private func load(following: Bool) {
        generation += 1
        let mine = generation
        guard enabled else {
            sessions = []; note = nil; offers = []; loadedOnce = false
            offersRun += 1   // offers being worked out are of sessions no longer shown
            onChange?()
            return
        }
        // A root that has appeared, or whose symlinks lead elsewhere now, is watched from here; the read below is
        // then of everything.
        if following { startWatching() }
        let roots = self.roots, cache = self.cache, quiet = following
        lock.lock(); scans += 1; lock.unlock()
        queue.async { [weak self] in
            // What was heard up to here, this read answers for; what is heard while it runs waits for the next.
            var events = ClaudeReader.Events(everything: true)
            if let self {
                self.lock.lock()
                if following { events = self.heard }
                self.heard = ClaudeReader.Events()
                self.lock.unlock()
            }
            let result = Signpost.interval("Claude sessions read") { ClaudeReader.read(roots, cache: cache, events: events) }
            self?.lock.lock(); self?.scans -= 1; self?.lock.unlock()
            DispatchQueue.main.async {
                guard let self, mine == self.generation, self.enabled else { return }
                let note = result.seen > 0 && result.parsed == 0
                // Nearly every session is the same as it was, time and all: only one that is not is compared as shown.
                if quiet, self.loadedOnce, note == (self.note != nil), result.sessions.count == self.sessions.count,
                   zip(result.sessions, self.sessions).allSatisfy({ $0 == $1 || $0.shown == $1.shown }) {
                    self.sessions = result.sessions   // the times, for ranking, without telling anyone
                    return
                }
                self.loadedOnce = true
                self.sessions = result.sessions
                self.note = result.seen > 0 && result.parsed == 0
                    ? "Claude Code's session files could not be read (a newer version?), so rows show branches."
                    : nil
                self.refreshOffers()   // tells `onChange`, once, when the offers are known
            }
        }
    }

    /// Whether a read is under way (a check waits for none before it counts opened files).
    var isScanning: Bool { lock.lock(); defer { lock.unlock() }; return scans > 0 }

    /// Gives each row its agent's session (nil when none is known), carrying the pull requests of every session of
    /// that worktree. Each path is resolved once and sessions are matched on strings: with hundreds of sessions and
    /// a dozen worktrees, resolving inside the match ran to hundreds of thousands of file system calls on the main
    /// thread at every write Claude Code made.
    func attach(_ rows: [Session]) -> [Session] {
        // Claude Code's files and T3 Code's threads, each behind its switch, then what the harnesses' hooks say.
        let pool = HookSessions.shared.joined(with: (enabled ? sessions : []) + T3Sessions.shared.sessions)
        guard !pool.isEmpty else {
            return rows.map { var r = $0; r.agent = nil; r.agentSessions = []; return r }
        }
        let paths = rows.map { $0.worktree.resolvingSymlinksInPath().path }
        var byOwner: [String: [AgentSession]] = [:]
        for s in pool {   // `folder` was resolved when read
            if let o = Self.owner(path: s.folder.path, among: paths) { byOwner[o, default: []].append(s) }
        }
        return zip(rows, paths).map { row, path in
            var r = row
            guard let mine = byOwner[path], !mine.isEmpty else { r.agent = nil; r.agentSessions = []; return r }
            let sorted = mine.sorted { Self.rank($0) > Self.rank($1) }
            var best = sorted[0]
            for s in sorted { for pr in s.prs where !best.prs.contains(where: { $0.url == pr.url }) { best.prs.append(pr) } }
            r.agent = best
            r.agentSessions = sorted
            return r
        }
    }

    /// `owner(of:among:)` on paths already resolved.
    static func owner(path f: String, among worktrees: [String]) -> String? {
        var best: String?
        for p in worktrees {
            guard f == p || f.hasPrefix(p.hasSuffix("/") ? p : p + "/") else { continue }
            if best == nil || p.count > best!.count { best = p }
        }
        return best
    }

    /// The worktree a folder belongs to: the folder itself or the deepest of `worktrees` above it (matched on whole
    /// path components, so `/a/app` is not above `/a/app-2`, and a worktree nested in the main checkout wins over it).
    static func owner(of folder: URL, among worktrees: [URL]) -> String? {
        owner(path: folder.resolvingSymlinksInPath().path, among: worktrees.map { $0.resolvingSymlinksInPath().path })
    }

    /// The best session of a worktree: not archived over archived, running over not, then the most recent. `among`
    /// is every worktree of the rows, so a session started in a subfolder finds its worktree.
    static func best(for worktree: URL, among all: [URL] = [], in list: [AgentSession]) -> AgentSession? {
        let path = worktree.resolvingSymlinksInPath().path
        let paths = (all + [worktree]).map { $0.resolvingSymlinksInPath().path }
        return list.filter { owner(path: $0.folder.path, among: paths) == path }.max { rank($0) < rank($1) }
    }

    fileprivate static func rank(_ s: AgentSession) -> (Int, Int, Int, Date) {
        let liveTier = s.status == .waiting ? 3 : (s.running && s.status == .working ? 2 : (s.running ? 1 : 0))
        return (s.archived ? 0 : 1, s.settled ? 0 : 1, liveTier, s.lastActivity ?? .distantPast)
    }

    // MARK: Offers

    /// The workspaces changed: the offers are worked out again from the sessions already read.
    func workspacesChanged() {
        guard enabled else { return }
        refreshOffers()
    }

    /// Android repositories (`AndroidProject.isApp`) with live-ish Claude sessions (not archived, active in the last 30
    /// days or running) that are not among `workspaces`' main checkouts. The main checkout of a folder is asked of git once.
    ///
    /// It ends by telling `onChange`, which is the one telling of the sessions it was begun for as well, so it must
    /// not be lost: only a later working out takes its place (that one tells), never a read that began meanwhile.
    /// Each main checkout is kept as it is learned and not at the end, so that one whose place was taken leaves
    /// the next less to ask: with many folders to learn and changes coming faster than git answered for them all,
    /// none ever ended, nothing was kept, and each began again from the first folder.
    private func refreshOffers() {
        offersRun += 1
        let mine = offersRun
        let added = Set(workspaceRoots().map { $0.resolvingSymlinksInPath().path })
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        let recent = sessions.filter { !$0.archived && ($0.running || ($0.lastActivity ?? .distantPast) > cutoff) }
        Task { @MainActor in
            var found: [String: (URL, Int)] = [:]
            var done = Set<String>()
            var perFolder: [String: Int] = [:]
            for s in recent { perFolder[s.folder.path, default: 0] += 1 }
            for s in recent {
                let key = s.folder.path
                guard !done.contains(key) else { continue }
                var repo: URL?
                if let r = s.repository, FileManager.default.fileExists(atPath: r.path) { repo = r }
                else if let cached = self.mainCheckouts[key] { repo = cached }
                else {
                    let answer = await self.mainCheckout(s.folder)?.resolvingSymlinksInPath()
                    // A later working out may have asked of the same folder and been answered first. That git found
                    // nothing this time (it can run out of time) does not take away what it found then.
                    if answer != nil || self.mainCheckouts.index(forKey: key) == nil { self.mainCheckouts[key] = .some(answer) }
                    guard mine == self.offersRun else { return }
                    repo = self.mainCheckouts[key] ?? nil
                }
                guard let repo else { continue }
                _ = done.insert(key)
                if added.contains(repo.path) { continue }
                // Only a repository with an app to run is worth offering (an added one shows whatever it is).
                if found[repo.path] == nil {
                    let app = await Task.detached(priority: .utility) { AndroidProject.isApp(repo) }.value
                    guard mine == self.offersRun else { return }
                    if !app { continue }
                }
                found[repo.path] = (repo, (found[repo.path]?.1 ?? 0) + (perFolder[key] ?? 0))
            }
            guard mine == self.offersRun else { return }
            self.offers = found.values.map { ClaudeOffer(repository: $0.0, count: $0.1) }.sorted { ($0.count, $1.repository.path) > ($1.count, $0.repository.path) }
            self.onChange?()
        }
    }

    // MARK: FSEvents

    /// Watches the three roots. A root that is there is watched where its symlinks lead; one that is not, where it
    /// will be (the stream then says when it is made). Does nothing while that is what is watched already, so it is
    /// asked again at every read the watcher starts.
    func startWatching() {
        let targets = roots.all.map { root in
            FileManager.default.fileExists(atPath: root.path) ? Watched(path: root.resolvingSymlinksInPath().path, there: true)
                                                              : Watched(path: Self.place(ofMissing: root), there: false)
        }
        guard targets != watching else { return }
        stopWatching()
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            // With `UseCFTypes` the paths are an array of strings.
            let names = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String]
            Unmanaged<ClaudeSessions>.fromOpaque(info).takeUnretainedValue().changed(names, UnsafeBufferPointer(start: flags, count: count))
        }
        // `WatchRoot`: a root that is made, moved or removed is told too (`RootChanged`).
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        guard let s = FSEventStreamCreate(nil, callback, &context, targets.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else { FSEventStreamInvalidate(s); FSEventStreamRelease(s); return }
        stream = s
        watching = targets
        // What changed before this stream began, it never tells: the next read is of everything.
        lock.lock(); heard = ClaudeReader.Events(everything: true); lock.unlock()
    }

    /// Where a root that is not there will be: the nearest folder above it that is there, as the file system names
    /// it (symlinks followed), and the names below. That is the path its first event will have.
    private static func place(ofMissing root: URL) -> String {
        var above = root.standardizedFileURL, below: [String] = []
        while above.path != "/" {
            if let real = ClaudeReader.truePath(of: above.path) { return ([real] + below).joined(separator: "/") }
            below.insert(above.lastPathComponent, at: 0)
            above.deleteLastPathComponent()
        }
        return "/" + below.joined(separator: "/")
    }

    func stopWatching() {
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            stream = nil
        }
        watching = []
        // A read already running is dropped by `generation`. With no stream, no read may go by events.
        lock.lock(); pending?.cancel(); pending = nil; burstStart = nil; heard = ClaudeReader.Events(everything: true); lock.unlock()
    }

    /// On the event queue. The paths are kept for the read; the reload is coalesced, one 1.5 s after the last change,
    /// but never more than 6 s after the first of a burst (a busy session writes all the time: its status dot must
    /// not wait for it to stop).
    private func changed(_ paths: [String]?, _ flags: UnsafeBufferPointer<FSEventStreamEventFlags>) {
        lock.lock(); defer { lock.unlock() }
        heard.hear(paths, Array(flags))
        let now = Date()
        if pending != nil, let start = burstStart, now.timeIntervalSince(start) >= 6 { return }   // already due
        pending?.cancel()
        if pending == nil { burstStart = now }
        let item = DispatchWorkItem { [weak self] in
            self?.lock.lock(); self?.pending = nil; self?.burstStart = nil; self?.lock.unlock()
            DispatchQueue.main.async { self?.load(following: true) }
        }
        pending = item
        queue.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    /// The main checkouts of the workspaces added; set by the sessions controller. Offers leave these out.
    var workspaceRoots: () -> [URL] = { [] }

    // MARK: Opening a session's app

    /// Brings Claude's desktop app up. SS1 (docs/SESSIONS-PLAN.md, spikes): if it has a `claude://` link that opens a
    /// given session, build it from `session` here; until the format is known this only activates the app.
    @discardableResult
    static func openInClaude(_ session: AgentSession?) -> Bool {
        let ws = NSWorkspace.shared
        guard let app = ws.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") else { return false }
        ws.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    /// Brings up the app AGENT's session is in: T3 Code on the worktree's thread, Claude's desktop app, or the
    /// harness's own app when it has one (Cursor on the worktree's folder). `failed` gets what to say when there is
    /// nothing to open: a harness in a terminal has no window Greenroom can find.
    static func open(_ agent: AgentSession?, in worktree: URL, failed: @escaping (String) -> Void) {
        switch agent?.source {
        case .t3?:
            T3Sessions.open(worktree) { why in
                guard let why else { return }
                if let link = agent?.link { NSWorkspace.shared.open(link) } else { failed(why) }
            }
        case .hook? where agent?.harness != "Claude Code":
            let name = agent?.harness ?? "The agent"
            if name == "Cursor", let app = Harnesses.app("Cursor.app") {
                NSWorkspace.shared.open([worktree], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } else if name == "Codex", let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: BriefHandoff.codex.bundleID) {
                NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            } else {
                failed("\(name) has no app here that Greenroom can open: look in the terminal it runs in")
            }
        default:
            if !openInClaude(agent) { failed("The Claude desktop app is not installed on this Mac") }
        }
    }
}

// MARK: Row pieces

enum ClaudeUI {
    /// The status dot of a row: green working, grey idle, orange waiting for you; nothing for a session that is
    /// archived or not running (a finished one is not shown as live).
    static func dot(for c: AgentSession?) -> NSView? {
        guard let c else { return nil }
        let (symbol, tint, label): (String, NSColor, String)
        if c.archived { (symbol, tint, label) = ("circle.dotted", .tertiaryLabelColor, "\(c.sourceName) session archived") }
        else if c.status == .waiting { (symbol, tint, label) = ("exclamationmark.circle.fill", .systemOrange, "\(c.sourceName) is waiting for you") }
        else if c.running && c.status == .working { (symbol, tint, label) = ("circle.fill", .systemGreen, "\(c.sourceName) is working") }
        else if c.running { (symbol, tint, label) = ("circle.fill", .secondaryLabelColor, "\(c.sourceName) is idle") }
        else { (symbol, tint, label) = ("circle", .tertiaryLabelColor, "\(c.sourceName) session finished") }
        let v = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage())
        v.contentTintColor = tint
        v.toolTip = label
        v.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 8, weight: .regular)
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        return v
    }

    /// Set when the person closes the prompt below; it is not shown again.
    static let titlesPromptHiddenKey = "claudeTitlesPromptHidden"

    /// Whether the sidebar offers to show Claude Code's titles: the switch is off, the person has not closed the
    /// offer, and Claude Code is on this Mac. Only `~/.claude`'s existence is looked at, never a file in it, so the
    /// switch stays the one thing that lets Greenroom read them. Never in a check (it sets its own switch).
    static var offersTitles: Bool {
        let claude = ClaudeSessions.shared
        guard claude.enabledOverride == nil, !claude.enabled, !UserDefaults.standard.bool(forKey: titlesPromptHiddenKey) else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        return FileManager.default.fileExists(atPath: home.path)
    }

    /// "Show Claude Code's sessions": clicking the row turns the switch on; the cross closes the offer.
    static func titlesPromptCell(onHide: @escaping () -> Void) -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .controlAccentColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let name = NSTextField(labelWithString: "Show Claude Code's sessions")
        name.font = .systemFont(ofSize: 12)
        name.lineBreakMode = .byTruncatingTail
        let sub = NSTextField(labelWithString: "Titles, pull requests and what to add")
        sub.font = .systemFont(ofSize: 10)
        sub.textColor = .secondaryLabelColor
        sub.lineBreakMode = .byTruncatingTail
        let text = NSStackView(views: [name, sub])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let close = ClosureButton(symbol: "xmark", tip: "Don't offer this again (it stays in Settings)", handler: onHide)
        close.contentTintColor = .tertiaryLabelColor
        let stack = NSStackView(views: [icon, text, close])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 6)
        stack.toolTip = "Reads Claude Code's session files on this Mac, only to name rows. The same as \"Show my Claude Code sessions\" in Settings."
        return stack
    }

    /// Clear, non-truncating offer row for a repository that has Claude sessions.
    static func offerCell(_ offer: ClaudeOffer) -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: "plus.circle.fill", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .controlAccentColor
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let repoName = NSTextField(labelWithString: offer.repository.lastPathComponent)
        repoName.font = .systemFont(ofSize: 12.5, weight: .semibold)
        repoName.textColor = Design.ink
        repoName.lineBreakMode = .byTruncatingTail
        repoName.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let countPill = NSTextField(labelWithString: "\(offer.count) Claude Code session\(offer.count == 1 ? "" : "s")")
        countPill.font = .systemFont(ofSize: 10, weight: .medium)
        countPill.textColor = Design.mute
        countPill.setContentHuggingPriority(.required, for: .horizontal)
        countPill.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topRow = NSStackView(views: [repoName, countPill])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6

        let sub = NSTextField(labelWithString: "Add repository to Sessions")
        sub.font = .systemFont(ofSize: 10.5)
        sub.textColor = .secondaryLabelColor
        sub.lineBreakMode = .byTruncatingTail

        let text = NSStackView(views: [topRow, sub])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [icon, text])
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.toolTip = "\(offer.count) Claude Code session\(offer.count == 1 ? "" : "s") found in \((offer.repository.path as NSString).abbreviatingWithTildeInPath). Click to add."
        return stack
    }
}
