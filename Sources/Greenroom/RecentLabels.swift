import Foundation

/// What a row of the sidebar's Recent list says of an APK. Its path tells nothing: every worktree's build is
/// `app/build/outputs/apk/debug/app-debug.apk` and every stored one `builds/<key>/app.apk`, so three rows read the
/// same. The row names the pull request the APK is of; with none, whether it was built here or fetched, and the
/// branch or the worktree; and only an APK of no repository by its file.
struct RecentLabel: Equatable {
    var title: String
    var detail: String
    var symbol: String
    /// Whether `detail` is a folder's path (cut at its head when it is too long) and not words (cut at their end).
    var detailIsPath = false
}

enum RecentLabels {
    /// What the store's files say of a build by its key: its record, and the worktree whose history lists it.
    struct Stored {
        var build: Build?
        var worktree: String?
    }

    /// What Greenroom knows that an APK can be told by, in plain values: a check makes them up.
    struct Known {
        var sessions: [Session]
        /// The newest recorded build of each worktree, by its path (`SessionsController.builds`).
        var builds: [String: Build] = [:]
        /// The Review section's pull requests. Asked for only when a build names a pull request.
        var pulls: () -> [PullRequest] = { [] }
        /// The store's `builds` folder, in each spelling of its path (`spellings`).
        var buildsFolder: [String]
        var stored: (String) -> Stored = { _ in Stored() }
    }

    /// The spellings of one path: as given, and with its links followed both ways (`/tmp` is `/private/tmp`, and
    /// Foundation's resolving drops that `/private` again). Git names a worktree by one of them, a launch by another.
    static func spellings(of url: URL) -> [String] {
        var all = [url.standardizedFileURL.path, url.resolvingSymlinksInPath().path]
        if let real = realpath(url.path, nil) { all.append(String(cString: real)); free(real) }
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted }
    }

    /// Whether the file `path` is somewhere under `folder`.
    private static func inside(_ path: String, _ folder: String) -> Bool {
        guard path.utf8.count > folder.utf8.count + 1, path.hasPrefix(folder) else { return false }
        return folder.hasSuffix("/") || path.utf8[path.utf8.index(path.utf8.startIndex, offsetBy: folder.utf8.count)] == UInt8(ascii: "/")
    }

    /// The key of the stored build that `apk` (in its spellings) is the file of: `<builds>/<key>/app.apk`.
    static func storeKey(of apk: [String], in buildsFolder: [String]) -> String? {
        for folder in buildsFolder {
            for path in apk where inside(path, folder) {
                let rest = path.dropFirst(folder.count).split(separator: "/")
                if let key = rest.first, rest.count > 1 { return String(key) }
            }
        }
        return nil
    }

    /// The session whose worktree `apk` is in: the innermost, as a worktree can be a folder of its repository's checkout.
    static func session(holding apk: [String], among sessions: [Session]) -> Session? {
        var best: Session?
        for s in sessions {
            let folder = s.worktree.path
            guard apk.contains(where: { inside($0, folder) }) else { continue }
            if best == nil || folder.count > best!.worktree.path.count { best = s }
        }
        return best
    }

    static func label(for apk: URL, spelled: [String]? = nil, known: Known) -> RecentLabel {
        let paths = spelled ?? spellings(of: apk)
        var build: Build?
        var session: Session?
        var review: PullRequest?
        var key: String?
        var home: URL?
        if let k = storeKey(of: paths, in: known.buildsFolder) {
            key = k
            // A session that holds this build now has it as it is; the store's file was read once and is asked second.
            let newest = known.builds.first { $0.value.key == k }
            let holder = known.sessions.first { $0.build?.key == k } ?? newest.flatMap { n in known.sessions.first { $0.worktree.path == n.key } }
            let held = holder?.build.flatMap { $0.key == k ? $0 : nil } ?? newest?.value
            let stored = holder == nil ? known.stored(k) : Stored()
            build = held ?? stored.build
            session = holder ?? stored.worktree.flatMap { path in known.sessions.first { $0.worktree.path == path } }
            home = session?.workspace
            // The worktree may be on another branch by now: what it is today says nothing of this build then,
            // but for the repository.
            if let ref = build?.ref, let now = session?.branch, ref != now { session = nil }
            if build?.prNumber == nil || session == nil { review = known.pulls().first { $0.buildKey == k } }
        } else {
            session = self.session(holding: paths, among: known.sessions)
            home = session?.workspace
        }
        guard key != nil || session != nil else {
            // An APK of no repository Greenroom knows: its file, and the folder it is in.
            return RecentLabel(title: apk.lastPathComponent, detail: (apk.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                               symbol: "shippingbox", detailIsPath: true)
        }
        // A file under a worktree is what Gradle left there: built here.
        let source: Build.Source? = key == nil ? .local : build?.source
        let branch = build?.ref.flatMap { $0.isEmpty ? nil : $0 } ?? session?.branch ?? review.flatMap { $0.headRef.isEmpty ? nil : $0.headRef }
        let repository = home?.lastPathComponent ?? review.map { URL(fileURLWithPath: $0.workspace).lastPathComponent }
        // The worktree's folder is worth a word when it is not the branch over again, nor the repository's own checkout.
        let folder = session.flatMap { s in s.isMain || s.worktree.lastPathComponent == branch ? nil : s.worktree.lastPathComponent }
        let name = branch ?? folder ?? session.map { $0.shortHead.isEmpty ? $0.worktree.lastPathComponent : $0.shortHead }
        // A repository's own checkout hears of its agents' pull requests from many branches: only the one GitHub
        // names for its branch is its own.
        let number = build?.prNumber ?? review?.number ?? session.flatMap { $0.isMain ? $0.githubPR?.number : $0.prNumber }
        let sha = key == nil ? nil : build?.sha.flatMap { $0.isEmpty ? nil : String($0.prefix(7)) }

        var title: String
        var detail: [String] = []
        let symbol: String
        if let number {
            let named = pullTitle(number, session: session, review: review, known: known)
            title = "#\(number)" + ((named ?? name).map { " " + $0 } ?? "")
            symbol = "arrow.triangle.pull"
            if let source { detail.append(phrase(source)) }
            if named != nil, let name { detail.append(name) }
        } else {
            let word = source.map(word) ?? "Build"
            title = word + " · " + (name ?? "build \(String((key ?? "").prefix(8)))")
            symbol = source.map(Self.symbol) ?? "shippingbox"
            if let source, source != .local { detail.append(phrase(source)) }
        }
        if let repository { detail.append(repository) }
        if let folder, folder != name { detail.append(folder) }
        // A stored build is `app.apk` whatever it was; a worktree's file says which module and variant.
        if let sha { detail.append(sha) } else if key == nil { detail.append(apk.lastPathComponent) }
        if detail.isEmpty { detail.append("in Greenroom's builds") }
        return RecentLabel(title: title, detail: detail.joined(separator: " · "), symbol: symbol)
    }

    /// The title of pull request `number`: the session's own, the Review row's, or the one every pull request of that
    /// number here agrees on (a build names a number and no repository, and two repositories can both have a #12).
    private static func pullTitle(_ number: Int, session: Session?, review: PullRequest?, known: Known) -> String? {
        if let pr = session?.githubPR, pr.number == number, !pr.title.isEmpty { return pr.title }
        if let review, review.number == number, !review.title.isEmpty { return review.title }
        let home = (session?.workspace ?? review.map { URL(fileURLWithPath: $0.workspace) })?.path
        var titles = Set(known.sessions.filter { home == nil || $0.workspace.path == home }.compactMap { $0.githubPR }.filter { $0.number == number }.map(\.title))
        titles.formUnion(known.pulls().filter { $0.number == number && (home == nil || $0.workspace == home) }.map(\.title))
        titles.remove("")
        return titles.count == 1 ? titles.first : nil
    }

    /// Built on this Mac, or not: a CI's artifact and a build on the person's remote sandbox are both "Remote" here
    /// (the detail says which), and an APK someone linked from a file is neither.
    private static func word(_ source: Build.Source) -> String {
        switch source {
        case .local: return "Local"
        case .ci, .remote: return "Remote"
        case .file: return "Linked"
        }
    }

    private static func phrase(_ source: Build.Source) -> String {
        switch source {
        case .local: return "Built here"
        case .ci: return "From CI"
        case .remote: return "Remote build"
        case .file: return "Linked file"
        }
    }

    private static func symbol(_ source: Build.Source) -> String {
        switch source {
        case .local: return "hammer"
        case .ci, .remote: return "icloud.and.arrow.down"
        case .file: return "link"
        }
    }
}

/// The Recent rows' labels for the sidebar, which works its rows out again at every build line and agent's write:
/// what needs a file read (a path's spellings, a stored build's record and worktree) is read once for each APK and
/// kept while the list is the same, so a redraw compares paths in memory and touches no file. The main thread's.
final class RecentLabeler {
    private var listed: [String] = []
    private var spelled: [String: [String]] = [:]
    private var stored: [String: RecentLabels.Stored] = [:]
    private var buildsFolder: (root: String, spelled: [String])?
    /// How many times a file was read for a label (for a check).
    private(set) var reads = 0

    func labels(for apks: [URL], sessions: [Session], builds: [String: Build], pulls: @escaping () -> [PullRequest], store: SessionStore) -> [String: RecentLabel] {
        let paths = apks.map(\.path)
        // Another list (an APK was opened, perhaps a build filed a moment ago): what was read may be older than it.
        if paths != listed || buildsFolder?.root != store.builds.path {
            listed = paths
            spelled = [:]
            stored = [:]
            buildsFolder = (store.builds.path, RecentLabels.spellings(of: store.builds))
            reads += 1
        }
        let known = RecentLabels.Known(sessions: sessions, builds: builds, pulls: pulls,
                                       buildsFolder: buildsFolder?.spelled ?? [], stored: { [unowned self] key in
            if let have = self.stored[key] { return have }
            let read = RecentLabels.Stored(build: store.build(key), worktree: store.worktree(ofBuild: key))
            self.reads += 1
            self.stored[key] = read
            return read
        })
        var out: [String: RecentLabel] = [:]
        for apk in apks {
            if spelled[apk.path] == nil { spelled[apk.path] = RecentLabels.spellings(of: apk); reads += 1 }
            out[apk.path] = RecentLabels.label(for: apk, spelled: spelled[apk.path], known: known)
        }
        return out
    }
}
