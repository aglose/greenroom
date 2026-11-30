import Foundation

/// `Greenroom --git-check`: git's turns (`GitTurns`, `Git.exec`) and what a slow agent call says in the log
/// (`AgentServer.Spent`), headless. `/bin/sleep` stands in for a slow git, as on a busy Mac with a large repository:
/// a scan of every worktree is piled up and a caller's own call is timed beside it; then the shared thread pool is
/// filled with blocked work and a call's timeout is timed. No repository, no state folder, no window (issue 112).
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

        print(outcome.ok ? "[greenroom] git: passed" : "[greenroom] git: FAILED")
        exit(outcome.ok ? 0 : 1)
    }
}
