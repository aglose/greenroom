import Foundation

/// `Greenroom --git-check`: git's turns (`GitTurns`, `Git.exec`) and what a slow agent call says in the log
/// (`AgentServer.Spent`), headless. `/bin/sleep` stands in for a slow git, as on a busy Mac with a large repository:
/// a scan of every worktree is piled up and a caller's own call is timed beside it; then the shared thread pool is
/// filled with blocked work and a call's timeout is timed (issue 112). Then the worktree watcher on a repository the
/// check makes in a temporary folder, with worktrees: what it reports and which rows that reads again (issue 208).
/// And `Git.state` when only its `git status` times out or fails: never clean (issue 244). No state folder, no window.
enum GitCheck {
    static func run() -> Never {
        final class Outcome { var ok = true }   // (a captured `var` here makes the compiler call the last line's FAILED unreachable)
        let outcome = Outcome()
        func expect(_ good: Bool, _ what: String) { if !good { outcome.ok = false }; print("[greenroom] git: \(good ? "ok  " : "FAIL") \(what)") }
        let sleep = URL(fileURLWithPath: "/bin/sleep"), echo = URL(fileURLWithPath: "/bin/echo")
        let tmp = FileManager.default.temporaryDirectory
        func since(_ t: Date) -> Double { Date().timeIntervalSince(t) }
        func text(_ t: Double) -> String { String(format: "%.1f s", t) }
        /// Runs async work to the end (the check's thread may block: nothing else runs on it).
        func wait<T>(_ body: @escaping () async -> T) -> T {
            let done = DispatchSemaphore(value: 0)
            var out: T?
            Task.detached { out = await body(); done.signal() }
            done.wait()
            return out!
        }

        // The order of turns, on turns of its own: two at once, one of them a scan's at most.
        let small = GitTurns(width: 2, scanWidth: 1)
        let lock = NSLock()
        var order: [String] = []
        let all = DispatchGroup()
        func job(_ name: String, _ lane: Git.Lane, _ hold: TimeInterval) {
            all.enter()
            small.run(lane) { lock.lock(); order.append(name); lock.unlock(); Thread.sleep(forTimeInterval: hold); all.leave() }
        }
        job("scan 1", .scan, 0.4); job("scan 2", .scan, 0.1); job("scan 3", .scan, 0.1)
        Thread.sleep(forTimeInterval: 0.1)
        job("caller 1", .caller, 0.5); job("caller 2", .caller, 0.1)
        all.wait()
        expect(order == ["scan 1", "caller 1", "caller 2", "scan 2", "scan 3"], "a waiting caller starts before a waiting scan: \(order)")
        expect(small.peak.all == 2 && small.peak.scans == 1, "two ran at once and one scan at most: \(small.peak)")

        // A scan's pile of slow calls, ten seconds of them whatever the width (the issue's was 86 worktrees, five
        // calls each). A caller's own call starts at once.
        let turns = Git.turns
        expect(Git.scanWidth < Git.width, "a scan leaves turns free: \(Git.scanWidth) of \(Git.width)")
        let scans = DispatchGroup()
        let pile = Git.scanWidth * 40
        for _ in 0..<pile {
            scans.enter()
            Task.detached { _ = await Git.exec(sleep, ["0.25"], in: tmp, lane: .scan); scans.leave() }
        }
        Thread.sleep(forTimeInterval: 0.3)
        var began = Date()
        let said = wait { await Git.exec(echo, ["here"], in: tmp) }
        expect(said == "here\n" && since(began) < 2, "beside a scan of \(pile) slow calls, a caller's call answered in \(text(since(began)))")
        // And again while they are still going, several callers at once (an agent's `session`: five calls).
        began = Date()
        let five = wait { () -> [String?] in
            async let a = Git.exec(echo, ["1"], in: tmp), b = Git.exec(echo, ["2"], in: tmp), c = Git.exec(echo, ["3"], in: tmp)
            async let d = Git.exec(echo, ["4"], in: tmp), e = Git.exec(echo, ["5"], in: tmp)
            return await [a, b, c, d, e]
        }
        expect(five == ["1\n", "2\n", "3\n", "4\n", "5\n"] && since(began) < 2, "five callers' calls at once answered in \(text(since(began)))")
        expect(turns.peak.all <= Git.width && turns.peak.scans == Git.scanWidth,
               "never more than \(Git.width) at once, \(Git.scanWidth) of the scan: \(turns.peak)")

        // The shared pool with no thread to spare (400 blocked jobs, as the calls themselves once were): a call still
        // starts, and its timeout still stops it on time.
        for _ in 0..<400 { DispatchQueue.global(qos: .userInitiated).async { Thread.sleep(forTimeInterval: 8) } }
        Thread.sleep(forTimeInterval: 0.3)
        began = Date()
        let late = wait { await Git.exec(sleep, ["30"], in: tmp, timeout: 1) }
        expect(late == nil && since(began) < 4, "with the shared pool full, a call that outlasts its 1 s timeout was stopped after \(text(since(began)))")
        began = Date()
        let still = wait { await Git.exec(echo, ["still"], in: tmp) }
        expect(still == "still\n" && since(began) < 2, "and a call answered in \(text(since(began)))")
        began = Date()
        scans.wait()
        expect(since(began) > 1, "all of it beside a scan still going (\(text(since(began))) more)")
        expect(wait { await Git.exec(URL(fileURLWithPath: "/usr/bin/false"), [], in: tmp) } == nil, "a program that fails answers nothing")

        // What a slow call says in the log: its name and where the time went, and nothing when it was not slow.
        typealias Spent = AgentServer.Spent
        expect(Spent(turn: 0.1, git: 0.2, main: 0.1, adopt: 0, tool: 5).line("screen") == nil, "a quick call says nothing")
        expect(Spent(turn: 0, git: 0, main: 0, adopt: 0, tool: 29).line("launch") == nil, "nor a tool that waits by design, under \(Int(Spent.slowInAll)) s")
        expect(Spent(turn: 0, git: 0, main: 0, adopt: 0, tool: 141).line("spec") != nil, "a long call does")
        let line = Spent(turn: 80.25, git: 40, main: 0.5, adopt: 0, tool: 10.5).line("session") ?? ""
        expect(line == "agent call session took 131.2 s: 80.2 s waiting for its turn, 40.0 s in git and 0.5 s for the main thread "
               + "finding its session, 0.0 s adding its repository, 10.5 s in the tool", "a call slow before its tool began: \(line)")

        // The worktree watcher (issue 208), on a repository the check makes, with a main checkout and two worktrees:
        // what an agent's git does all day and the app's own reads report nothing, an index written names only its
        // worktree, and a commit, a checkout or a push only the worktree it was in, so only that one is read again.
        let box = tmp.appendingPathComponent("greenroom-git-check-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: box) }
        let repo = box.appendingPathComponent("repo", isDirectory: true)
        /// git as an agent runs it (it takes the index's lock and writes the index, which the app's own git does not),
        /// with no configuration of the person's (signing, a credential helper) and stopped after 20 s.
        func git(_ args: [String], in dir: URL) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-c", "user.name=check", "-c", "user.email=check@example.com", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"] + args
            p.currentDirectoryURL = dir
            var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            env["GIT_CONFIG_GLOBAL"] = "/dev/null"; env["GIT_CONFIG_NOSYSTEM"] = "1"; env["GIT_TERMINAL_PROMPT"] = "0"
            p.environment = env
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: stop)
            p.waitUntilExit()
            stop.cancel()
        }
        try? FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        git(["init", "-q", "-b", "main"], in: repo)
        try? "one\n".write(to: repo.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        git(["add", "-A"], in: repo)
        git(["commit", "-qm", "first"], in: repo)
        let w1 = box.appendingPathComponent("w1", isDirectory: true), w2 = box.appendingPathComponent("w2", isDirectory: true)
        git(["worktree", "add", "-q", "-b", "b1", w1.path, "main"], in: repo)
        git(["worktree", "add", "-q", "-b", "b2", w2.path, "main"], in: repo)
        let (mainPath, w1Path, w2Path) = (repo.resolvingSymlinksInPath().path, w1.resolvingSymlinksInPath().path, w2.resolvingSymlinksInPath().path)
        let all3 = [repo, w1, w2]
        expect(FileManager.default.fileExists(atPath: w2.appendingPathComponent("file.txt").path), "a repository with two worktrees made")
        // Past git's "racily clean" second, so that a `git status` with nothing changed has nothing to write.
        Thread.sleep(forTimeInterval: 1.1)
        for dir in all3 { git(["status"], in: dir) }

        let watcher = WorktreeWatcher(repo: repo, delivery: DispatchQueue(label: "greenroom-git-check-watch"))
        var seen = WorktreeWatcher.Change()
        watcher.onChange = { c in lock.lock(); seen.formUnion(c); lock.unlock() }
        expect(watcher.start(), "the watcher started")
        Thread.sleep(forTimeInterval: 1)
        /// What the watcher reported after `act`: within 5 s once `until` holds, and what came in 1 s after that. With
        /// no `until`, what came in 3 s (a change is reported 0.6 s after it).
        func reported(_ act: () -> Void, until: ((WorktreeWatcher.Change) -> Bool)? = nil) -> WorktreeWatcher.Change {
            lock.lock(); seen = WorktreeWatcher.Change(); lock.unlock()
            act()
            let end = Date().addingTimeInterval(until == nil ? 2 : 5)
            let until = until ?? { _ in false }
            while Date() < end { lock.lock(); let c = seen; lock.unlock(); if until(c) { break }; Thread.sleep(forTimeInterval: 0.1) }
            Thread.sleep(forTimeInterval: 1)
            lock.lock(); defer { lock.unlock() }
            return seen
        }
        func names(_ paths: Set<String>) -> [String] { paths.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted() }
        /// A change as the check prints it: worktrees by name, not by their temporary folder.
        func told(_ c: WorktreeWatcher.Change) -> String {
            if c.isEmpty { return "nothing" }
            return [c.all ? "the list" : nil, c.worktrees.isEmpty ? nil : "HEAD of \(names(c.worktrees))", c.branches.isEmpty ? nil : "branches \(c.branches.sorted())",
                    c.remotes.isEmpty ? nil : "remote branches \(c.remotes.sorted())", c.indexes.isEmpty ? nil : "index of \(names(c.indexes))"]
                .compactMap { $0 }.joined(separator: ", ")
        }
        func modified(_ url: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }
        let common = repo.appendingPathComponent(".git", isDirectory: true)
        let indexes = [common.appendingPathComponent("index"), common.appendingPathComponent("worktrees/w1/index"), common.appendingPathComponent("worktrees/w2/index")]

        // An agent that asks again and again with nothing changed: git takes the index's lock and writes nothing.
        let polled = reported({ for _ in 0..<3 { for dir in all3 { git(["status"], in: dir); git(["log", "-1"], in: dir) } } })
        expect(polled.isEmpty, "git status and git log run three times in each worktree, with nothing changed: \(told(polled))")
        // The app's own reads (the sidebar's, six git calls a worktree) write nothing: a pass does not set off another.
        let ownReads = reported({
            let states = wait { () -> [Git.State?] in var out: [Git.State?] = []; for dir in all3 { out.append(await Git.state(of: dir, lane: .scan)) }; return out }
            expect(states.allSatisfy { $0 != nil }, "the app read the three worktrees")
        })
        expect(ownReads.isEmpty, "and its reads reported \(told(ownReads))")
        // An agent at work. git writes an index when it has something to note there: a file added, or a file whose
        // time changed and whose content did not (`git status` notes that it is unchanged). An edited file it leaves
        // to the next `git add`, so editing and asking writes nothing: that is seen when the app is shown again.
        let before = indexes.map(modified)
        let edited = reported({
            FileManager.default.createFile(atPath: repo.appendingPathComponent("file.txt").path, contents: Data("one\n".utf8))
            git(["status"], in: repo)
            try? "two\n".write(to: w1.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
            git(["add", "file.txt"], in: w1)
            try? "two\n".write(to: w2.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
            git(["status"], in: w2)
            git(["update-ref", "ORIG_HEAD", "HEAD"], in: w2)
        }, until: { $0.indexes.count == 2 })
        let written = zip(["repo", "w1", "w2"], zip(before, indexes.map(modified))).filter { $0.1.0 != $0.1.1 }.map(\.0)
        expect(written == ["repo", "w1"] && edited == WorktreeWatcher.Change(indexes: [mainPath, w1Path]),
               "a file touched and a file added: indexes \(written) written, and reported only \(told(edited))")
        _ = reported({ git(["reset", "-q", "--hard"], in: w1); git(["checkout", "-q", "--", "file.txt"], in: w2) }, until: { $0.indexes.count == 2 })

        let commit = reported({
            try? "three\n".write(to: w2.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
            git(["commit", "-qam", "work"], in: w2)
        }, until: { !$0.branches.isEmpty })
        // (and that worktree's HEAD and index: a commit locks HEAD while it moves the branch, and writes the index)
        expect(!commit.all && commit.branches == ["b2"] && commit.worktrees.isSubset(of: [w2Path]) && commit.indexes.isSubset(of: [w2Path]) && commit.remotes.isEmpty,
               "a commit in a worktree reports its branch and nothing else: \(told(commit))")
        let detach = reported({ git(["checkout", "-q", "--detach"], in: w1) }, until: { !$0.worktrees.isEmpty })
        expect(!detach.all && detach.worktrees == [w1Path] && detach.branches.isEmpty && detach.indexes.isSubset(of: [w1Path]),
               "a checkout in a worktree reports that worktree alone: \(told(detach))")
        let switched = reported({ git(["checkout", "-q", "-b", "side"], in: repo) }, until: { !$0.worktrees.isEmpty })
        expect(!switched.all && switched.worktrees == [mainPath] && switched.indexes.isSubset(of: [mainPath]), "a checkout in the main checkout reports it alone: \(told(switched))")
        let origin = box.appendingPathComponent("origin.git", isDirectory: true)
        git(["init", "-q", "--bare", origin.path], in: box)
        git(["remote", "add", "origin", origin.path], in: repo)
        let pushed = reported({ git(["push", "-q", "-u", "origin", "b2"], in: w2) }, until: { !$0.remotes.isEmpty })
        expect(pushed == WorktreeWatcher.Change(remotes: ["origin/b2"]), "a push from a worktree reports the remote's branch: \(told(pushed))")
        let w3 = box.appendingPathComponent("w3", isDirectory: true)
        let added = reported({ git(["worktree", "add", "-q", "-b", "b3", w3.path, "main"], in: repo) }, until: \.all)
        expect(added.all, "a worktree added reads the list again")
        let removed = reported({ git(["worktree", "remove", w3.path], in: repo) }, until: \.all)
        expect(removed.all, "a worktree removed reads the list again")
        watcher.stop()

        // A worktree whose `git status` does not answer is not clean (issue 244): only that call is made to outlast a
        // 1 s timeout (an alias that sleeps), or to fail, and the rest of the read is git as the app runs it.
        func state(_ dir: URL) -> Git.State? { wait { await Git.state(of: dir, lane: .scan) } }
        git(["checkout", "-q", "b1"], in: w1)
        try? "staged\n".write(to: w1.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        git(["add", "file.txt"], in: w1)
        Git.statusArgsForCheck = ["-c", "alias.slowstatus=!sleep 2", "slowstatus"]
        Git.statusTimeoutForCheck = 1
        began = Date()
        let timedOut = state(w1)
        expect(timedOut?.dirty == true && timedOut?.unknown == nil && since(began) < 6,
               "git status timing out with a staged file: git diff finds the change, so it has changes (\(timedOut.map { "\($0.dirty), \($0.unknown ?? "known")" } ?? "no state"), \(text(since(began))))")
        git(["reset", "-q", "--hard"], in: w1)
        try? "new\n".write(to: w1.appendingPathComponent("untracked.txt"), atomically: true, encoding: .utf8)
        let unknown = state(w1)
        expect(unknown?.dirty == true && unknown?.unknown?.hasPrefix("git status timed out after 1 s") == true,
               "timing out with no tracked change (an untracked file git diff cannot see): not clean but unknown (\(unknown?.unknown ?? "known"))")
        try? FileManager.default.removeItem(at: w1.appendingPathComponent("untracked.txt"))
        Git.statusArgsForCheck = ["status", "--no-such-option"]
        Git.statusTimeoutForCheck = nil
        let failed = state(w1)
        expect(failed?.dirty == true && failed?.unknown?.hasPrefix("git status failed (exit 129)") == true,
               "git status exiting nonzero on a clean worktree: unknown (\(failed?.unknown ?? "known"))")
        Git.statusArgsForCheck = nil
        let clean = state(w1)
        expect(clean != nil && clean?.dirty == false && clean?.unknown == nil, "and once git status answers, the same worktree is clean")

        // Which rows a change reads again, among 112: the worktree that has the branch, the one whose upstream moved
        // (named as it is, or, before its first `push -u`, as its branch), and all of them when the list changed.
        func row(_ path: String, _ branch: String?, upstream: String? = nil) -> Session {
            Session(worktree: URL(fileURLWithPath: path), workspace: repo, branch: branch, head: "", dirty: false, ahead: 0,
                    agent: nil, build: nil, simulator: nil, outputs: nil, sourcesDate: nil, upstream: upstream)
        }
        let rows = [row(mainPath, "side"), row(w1Path, nil), row(w2Path, "b2"), row("/made-up/feature", "feature", upstream: "origin/agent/feature")]
            + (5...112).map { row("/made-up/w\($0)", "b\($0)", upstream: "origin/b\($0)") }
        func rowsFor(_ c: WorktreeWatcher.Change) -> [String]? { SessionsController.worktrees(for: c, among: rows).map(names) }
        let forCommit = rowsFor(commit), forDetach = rowsFor(detach), forPush = rowsFor(pushed)
        let forOther = rowsFor(WorktreeWatcher.Change(remotes: ["origin/agent/feature", "origin/b9"]))
        expect(forCommit == ["w2"] && forDetach == ["w1"] && forPush == ["w2"] && forOther == ["feature", "w9"],
               "of \(rows.count) worktrees, a commit reads \(forCommit ?? []), a checkout \(forDetach ?? []), a push \(forPush ?? []), two upstreams moving \(forOther ?? [])")
        expect(rowsFor(added) == nil, "and a worktree added reads them all")
        expect(rowsFor(edited) == [], "an index written reads nothing at once by itself (it takes its turn)")
        // Its turn: at once the first time, then not again for `indexSpacing` seconds, and then again.
        var read: [String: Date] = [:]
        let t0 = Date()
        let first = SessionsController.due([w1Path, w2Path], read: &read, now: t0)
        let soon = SessionsController.due([w1Path], read: &read, now: t0 + 5)
        let after = SessionsController.due([w1Path], read: &read, now: t0 + SessionsController.indexSpacing + 1)
        expect(first.now == [w1Path, w2Path] && soon.now.isEmpty && soon.later == [w1Path] && after.now == [w1Path],
               "a worktree whose index is written all the time is read again at most every \(Int(SessionsController.indexSpacing)) s")

        print(outcome.ok ? "[greenroom] git: passed" : "[greenroom] git: FAILED")
        exit(outcome.ok ? 0 : 1)
    }
}
