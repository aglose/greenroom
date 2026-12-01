import Foundation

/// `Greenroom --recent-labels-check`: what the sidebar's Recent rows say of an APK (RecentLabels), from made-up
/// worktrees, pull requests and builds: a pull request first, then built here or fetched and the branch, and a file
/// only for an APK of no repository. Also that a redraw reads no file, and that a check's recent APKs are not put in
/// the person's list. No window, no engine, no git; its files are in a folder of its own that it removes.
enum RecentLabelsCheck {
    static func run() -> Never {
        var ok = true
        func expect(_ good: Bool, _ what: String) { if !good { ok = false }; print("[greenroom] recent-labels: \(good ? "ok  " : "FAIL") \(what)") }
        func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
        func pull(_ number: Int, _ title: String, _ branch: String) -> GH.BranchPull { GH.BranchPull(number: number, title: title, branch: branch, state: "OPEN", isDraft: false) }
        func session(_ worktree: String, in repo: String, branch: String?, head: String = "0123456789abcdef", pr: GH.BranchPull? = nil, agent: AgentSession? = nil) -> Session {
            Session(worktree: url(worktree), workspace: url(repo), branch: branch, head: head, dirty: false, ahead: 0, agent: agent, githubPR: pr)
        }
        func stored(_ key: String, _ source: Build.Source, ref: String? = nil, sha: String? = nil, pr: Int? = nil) -> Build {
            Build(key: key, apk: url("/state/builds/\(key)/app.apk"), source: source, sha: sha, ref: ref, dirty: false, date: Date(timeIntervalSince1970: 1), prNumber: pr)
        }
        let output = "app/build/outputs/apk/debug/app-debug.apk"

        // Worktrees: each one's Gradle output is the same file name in the same folders.
        let main = session("/work/bikes", in: "/work/bikes", branch: "main")
        let login = session("/work/bikes-login", in: "/work/bikes", branch: "fix-login", pr: pull(12, "Signing in keeps the rider's name", "fix-login"))
        let maps = session("/work/wt/maps-7", in: "/work/bikes", branch: "offline-maps")
        let nested = session("/work/bikes/.claude/worktrees/quiet", in: "/work/bikes", branch: "quiet")
        let detached = session("/work/wt/bisect", in: "/work/bikes", branch: nil, head: "feedc0ffee1234")
        var known = RecentLabels.Known(sessions: [main, login, maps, nested, detached], buildsFolder: ["/state/builds"])
        func label(_ path: String) -> RecentLabel { RecentLabels.label(for: url(path), spelled: [path], known: known) }
        func says(_ path: String, _ title: String, _ detail: String, _ what: String) {
            let l = label(path)
            expect(l.title == title && l.detail == detail, "\(what): \(l.title) | \(l.detail)")
        }

        says("/work/bikes-login/\(output)", "#12 Signing in keeps the rider's name", "Built here · fix-login · bikes · bikes-login · app-debug.apk", "a worktree with a pull request is named by it")
        says("/work/wt/maps-7/\(output)", "Local · offline-maps", "bikes · maps-7 · app-debug.apk", "a worktree with none says it was built here, and its branch")
        says("/work/bikes/\(output)", "Local · main", "bikes · app-debug.apk", "the repository's own checkout by its branch")
        says("/work/bikes/.claude/worktrees/quiet/\(output)", "Local · quiet", "bikes · app-debug.apk", "a worktree inside the checkout is itself, not the checkout")
        says("/work/wt/bisect/\(output)", "Local · bisect", "bikes · app-debug.apk", "a worktree on no branch by its folder")
        expect(Set(known.sessions.map { label($0.worktree.path + "/" + output).title }).count == known.sessions.count, "five builds of one file name read as five")
        expect(label("/work/bikes-login/\(output)").symbol == "arrow.triangle.pull" && label("/work/wt/maps-7/\(output)").symbol == "hammer", "the icon is a pull request's, or a build's")
        says("/work/bikes-login-2/\(output)", "app-debug.apk", "/work/bikes-login-2/app/build/outputs/apk/debug", "a folder whose name only begins like a worktree's is none")
        expect(label("/work/bikes-login-2/\(output)").detailIsPath && !label("/work/bikes/\(output)").detailIsPath, "only a file's row shows a path")

        // The repository's own checkout hears of its agents' pull requests from every branch: none of them names its build.
        let agent = AgentSession(folder: url("/work/bikes"), prs: [AgentPR(url: URL(string: "https://github.com/x/bikes/pull/40")!, state: .open, branch: nil)])
        known.sessions[0] = session("/work/bikes", in: "/work/bikes", branch: "main", agent: agent)
        expect(known.sessions[0].prNumber == 40, "(the checkout's agent has a pull request)")
        says("/work/bikes/\(output)", "Local · main", "bikes · app-debug.apk", "... and the checkout's build is still main's")
        known.sessions[0] = main

        // Stored builds: all `builds/<key>/app.apk`, told by their record.
        let records: [String: Build] = [
            "aaaa000000000001": stored("aaaa000000000001", .ci, ref: "offline-maps", sha: "1111111aaaaaaa"),
            "aaaa000000000002": stored("aaaa000000000002", .remote, ref: "offline-maps", sha: "2222222aaaaaaa"),
            "aaaa000000000003": stored("aaaa000000000003", .ci, ref: "fix-login", sha: "3333333aaaaaaa", pr: 12),
            "aaaa000000000004": stored("aaaa000000000004", .file, pr: 77),
            "aaaa000000000005": stored("aaaa000000000005", .file),
            "aaaa000000000006": stored("aaaa000000000006", .local, ref: "old-idea", sha: "6666666aaaaaaa"),
            "aaaa000000000007": stored("aaaa000000000007", .ci, sha: "7777777aaaaaaa"),
        ]
        var history: [String: String] = ["aaaa000000000001": "/work/wt/maps-7", "aaaa000000000002": "/work/wt/maps-7", "aaaa000000000003": "/work/bikes-login", "aaaa000000000006": "/work/wt/maps-7"]
        known.stored = { key in RecentLabels.Stored(build: records[key], worktree: history[key]) }
        func build(_ key: String) -> String { "/state/builds/\(key)/app.apk" }
        says(build("aaaa000000000001"), "Remote · offline-maps", "From CI · bikes · maps-7 · 1111111", "a CI's build is remote, and says it is CI's")
        says(build("aaaa000000000002"), "Remote · offline-maps", "Remote build · bikes · maps-7 · 2222222", "the remote recipe's is remote too")
        says(build("aaaa000000000003"), "#12 Signing in keeps the rider's name", "From CI · fix-login · bikes · bikes-login · 3333333", "a fetched build of a pull request is named by it")
        says(build("aaaa000000000005"), "Linked · build aaaa0000", "Linked file", "a linked file nothing else is known of")
        says(build("aaaa000000000006"), "Local · old-idea", "bikes · 6666666", "a build of the branch a worktree was on then is that branch's, in its repository")
        says(build("aaaa00000000ffff"), "Build · build aaaa0000", "in Greenroom's builds", "a build whose record is gone")
        expect(label(build("aaaa000000000001")).symbol == "icloud.and.arrow.down", "a fetched build's icon")

        // A build that names a pull request and no worktree: its title is the Review row's.
        says(build("aaaa000000000004"), "#77", "Linked file", "a pull request nothing here has a title for is its number")
        var reviews = [PullRequest(workspace: "/work/bikes", number: 77, title: "The map follows the rider", headSha: "", headRef: "follow", buildKey: "aaaa000000000004"),
                       PullRequest(workspace: "/work/bikes", number: 90, title: "Battery level on the home screen", headSha: "7777777aaaaaaa", headRef: "battery", buildKey: "aaaa000000000007")]
        known.pulls = { reviews }
        says(build("aaaa000000000004"), "#77 The map follows the rider", "Linked file · follow · bikes", "... and the Review row's title when there is one")
        says(build("aaaa000000000007"), "#90 Battery level on the home screen", "From CI · battery · bikes · 7777777", "a Review row's build is its pull request's, though the record names none")
        // Two repositories with a #77: a build that names only the number is not given either's title.
        reviews[0].buildKey = nil
        reviews.append(PullRequest(workspace: "/work/trains", number: 77, title: "Timetables", headSha: "", headRef: "times"))
        says(build("aaaa000000000004"), "#77", "Linked file", "a number two repositories have is given neither's title")

        // The session that holds a build has it as it is now: a pull request linked after the file was read counts.
        history["aaaa000000000001"] = nil
        known.builds["/work/wt/maps-7"] = stored("aaaa000000000001", .ci, ref: "offline-maps", sha: "1111111aaaaaaa", pr: 90)
        says(build("aaaa000000000001"), "#90 Battery level on the home screen", "From CI · offline-maps · bikes · maps-7 · 1111111", "a pull request linked to a session's build later names it")

        // On disk: a store, and paths spelled two ways (the temporary folder is behind a link).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("greenroom-recent-labels-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(root: dir.appendingPathComponent("state", isDirectory: true))
        let worktree = dir.appendingPathComponent("wt/riders", isDirectory: true)
        let apk = worktree.appendingPathComponent(output)
        try? FileManager.default.createDirectory(at: apk.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("not an APK, only a file to name".utf8).write(to: apk)
        let spellings = RecentLabels.spellings(of: apk)
        expect(spellings.count > 1, "a path behind a link has more than one spelling (\(spellings.count))")
        let filed = store.record(apk: apk, source: .ci, sha: "abcdef0123456", ref: "riders", dirty: false, prNumber: nil)
        // Git names the worktree by one spelling, the launch by another.
        let home = RecentLabels.spellings(of: worktree).last ?? worktree.path
        if let filed { store.note(build: filed.key, of: home) }
        expect(filed != nil && store.worktree(ofBuild: filed?.key ?? "") == home, "the store says which worktree a build was of")
        expect(store.worktree(ofBuild: "0000000000000000") == nil, "... and of a build no history lists, none")
        let riders = Session(worktree: url(home), workspace: url(home), branch: "riders", head: "abcdef0123456", dirty: false, ahead: 0)
        let labeler = RecentLabeler()
        let listed = [url(spellings[0]), filed?.apk ?? apk]
        func labels() -> [String: RecentLabel] { labeler.labels(for: listed, sessions: [riders], builds: [:], pulls: { [] }, store: store) }
        let first = labels()
        expect(spellings[0] != home + "/" + output && first[listed[0].path]?.title == "Local · riders", "a worktree's build under another spelling of its path: \(first[listed[0].path]?.title ?? "none")")
        expect(first[listed[1].path]?.title == "Remote · riders" && first[listed[1].path]?.detail == "From CI · riders · abcdef0",
               "a stored build read from the store: \(first[listed[1].path].map { $0.title + " | " + $0.detail } ?? "none")")
        // A redraw: nothing is read again while the list is the same; another list is read afresh.
        let reads = labeler.reads
        for _ in 0..<50 { _ = labels() }
        expect(labeler.reads == reads && labels() == first, "fifty redraws read no file (\(reads) reads for the first)")
        _ = labeler.labels(for: [listed[1]], sessions: [riders], builds: [:], pulls: { [] }, store: store)
        expect(labeler.reads > reads, "another list is read afresh")

        // The sidebar asks at every redraw: three rows against five hundred worktrees stay far under a frame.
        let many = (0..<500).map { session("/work/wt/w\($0)", in: "/work/bikes", branch: "b\($0)") }
        let busy = RecentLabels.Known(sessions: many, buildsFolder: ["/state/builds"])
        let paths = ["/work/wt/w499/\(output)", "/work/wt/w250/\(output)", "/elsewhere/app.apk"]
        let began = Date()
        var titles: [String] = []
        for _ in 0..<40 { titles = paths.map { RecentLabels.label(for: url($0), spelled: [$0], known: busy).title } }
        let each = Date().timeIntervalSince(began) / 40 * 1000
        expect(titles == ["Local · b499", "Local · b250", "app.apk"] && each < 5, String(format: "three rows among 500 worktrees: %.2f ms a redraw", each))

        // A check's recent APKs are its own: the person's list is as it was.
        let person = UserDefaults.standard.stringArray(forKey: "recentApks")
        Recents.add(apk)
        expect(Recents.all.map(\.path) == [apk.path], "a check's recent APK is listed to it")
        expect(UserDefaults.standard.stringArray(forKey: "recentApks") == person, "... and not put in the person's list")
        Recents.forget(apk)
        expect(Recents.all.isEmpty, "... and can be forgotten")

        print("[greenroom] recent-labels: \(ok ? "ok" : "FAIL")")
        exit(ok ? 0 : 1)
    }
}
