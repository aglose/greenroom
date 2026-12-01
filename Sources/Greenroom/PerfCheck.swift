import AppKit

/// `Greenroom --perf-check DIR APK`: what the app itself costs. Time from opening an APK to its first picture; the
/// app's own CPU (not the engine's) idle with one device running, with each pane open in turn, with a Claude session
/// writing beside 1,200 made-up transcripts (written under DIR; the real `~/.claude` is never read), and after closing
/// everything (nothing may keep polling); its memory footprint at each step, the graphics memory it held through
/// the step, and the most it ever took.
///
/// Each figure has a budget, a few times what this check measures on a quiet Mac, so that it fails on work that
/// should not be there and not on a busy afternoon: `[greenroom] perf: ok|FAIL ...` a step, then `perf check:
/// PASS|FAIL`; exits 0 or 1. Run it with `--background --agent-check` and `GREENROOM_STATE` set to an empty folder
/// (.claude/skills/perf has the whole command): it opens a simulator, and must not do that on your own state. Not
/// part of `bundle.sh --check`: a shared build machine's processor is too unsteady to hold to a few percent.
enum PerfCheck {
    /// Percent of one core the app may use at a step where nothing is asked of it.
    static let cpuBudget = 4.0
    /// The same with a Claude session writing: each write is followed by a read that asks only the file that
    /// changed. About 1% here; 3% when every read asked every session's file, and 22% with the join that looked
    /// at every group for every record.
    static let sessionsCpuBudget = 4.0
    /// The app's footprint with its window up and nothing in it (47 MB here). A pane or a sheet built with the
    /// window again, and not when first shown, is what this one catches: all of them were 50 MB more.
    static let windowUpBudgetMB = 80.0
    /// The app's footprint at any step, graphics memory apart (95 MB at most here, with every pane opened once),
    /// and the most it may ever have taken, graphics memory and all (195 MB: the device pane's slider, drawn, is
    /// about 110 MB of it for a second).
    static let footprintBudgetMB = 150.0, peakBudgetMB = 300.0
    /// Seconds from opening the APK to its first picture.
    static let firstPictureBudget = 15.0
    /// The graphics memory the app may hold through a step with no slider or switch on screen, in MB, a change of
    /// the screens included. One of those drawn is 108 to 116 MB for a second (`WhileShown`), and one left in the
    /// window while hidden is drawn at every such change.
    static let graphicsBudgetMB = 20.0
    fileprivate static var failures = 0

    static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// The most the footprint has been since launch (what `heap` and Activity Monitor call the peak).
    static func peakFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.ledger_phys_footprint_peak) / 1_048_576 : -1
    }

    static func runIfAsked(_ app: AppDelegate) {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--perf-check"), i + 2 < args.count else { return }
        guard Engine.agentCheck, ProcessInfo.processInfo.environment["GREENROOM_STATE"]?.hasPrefix("/") == true else {
            print("perf check: run it with --agent-check and GREENROOM_STATE set to an empty folder, never on your own state")
            exit(2)
        }
        // The app quits in its own way (its simulator with it); the answer is the exit status all the same.
        atexit { fflush(stdout); if PerfCheck.failures > 0 { _exit(1) } }
        func say(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            print("[greenroom] perf: " + (ok ? "ok   " : "FAIL ") + what)
            fflush(stdout)
        }
        let dir = URL(fileURLWithPath: args[i + 1]).resolvingSymlinksInPath()
        let wb = app.workbench!
        wb.window.setContentSize(NSSize(width: 1440, height: 900))
        say(footprintMB() <= windowUpBudgetMB, String(format: "window up, app footprint %.0f MB (at most %.0f)", footprintMB(), windowUpBudgetMB))
        let opened = Date()
        guard let sim = wb.open(URL(fileURLWithPath: args[i + 2]), remember: false) else {
            say(false, "the APK could not be opened")
            print("perf check: FAIL"); fflush(stdout)
            exit(1)
        }
        func after(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        /// Graphics memory comes and goes by the second: about 110 MB each time macOS draws a slider or a switch,
        /// which it does again whenever the screens change (`WhileShown`). So a step's footprint is read without
        /// it, and it is held apart: the most it was through the step, read twenty times a second.
        let graphics = Surfaces.Watch()
        /// The app's CPU over `seconds`, as a percent of one core, and its memory. `still` is a step with no slider
        /// or switch on screen: it starts by saying the screens changed, which is when one left in the window
        /// while hidden would be drawn, and holds the graphics memory to its budget.
        func measure(_ label: String, _ seconds: Double, budget: Double = cpuBudget, still: Bool = false, then: @escaping () -> Void) {
            if still { Surfaces.sayTheScreensChanged() }
            _ = graphics.takePeak()
            let c0 = cpuSeconds(), t0 = Date()
            after(seconds) {
                let pct = (cpuSeconds() - c0) / Date().timeIntervalSince(t0) * 100
                let mb = footprintMB() - Surfaces.graphicsMB(), (held, kept) = graphics.take()
                // With a slider on screen the most it was is the second one takes to draw, which no budget is put
                // on; the least it was is what the step kept all the while, and a pane that kept its pictures
                // would show there and nowhere else.
                let allowed = String(format: " (%.0f allowed)", graphicsBudgetMB)
                say(pct <= budget && mb <= footprintBudgetMB && kept <= graphicsBudgetMB && (!still || held <= graphicsBudgetMB),
                    String(format: "%@: app CPU %.1f%% of a core (at most %.0f), footprint %.0f MB without graphics (at most %.0f), graphics memory %.0f MB kept%@ and %.0f MB at most%@",
                           label, pct, budget, mb, footprintBudgetMB, kept, allowed, held, still ? allowed : ""))
                then()
            }
        }
        /// A Claude Code session at work beside 1,200 others: one transcript written to four times a second, which
        /// the app follows with a read. What that read costs, beside so many others it must not ask again, is what
        /// this step measures.
        func sessions(then: @escaping () -> Void) {
            let fm = FileManager.default
            let base = dir.appendingPathComponent("perf-check-claude-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
            let roots = ClaudeRoots(sessions: base.appendingPathComponent("sessions", isDirectory: true),
                                    desktop: base.appendingPathComponent("desktop", isDirectory: true),
                                    projects: base.appendingPathComponent("projects", isDirectory: true))
            for folder in [roots.sessions, roots.desktop] { try? fm.createDirectory(at: folder, withIntermediateDirectories: true) }
            func line(_ id: String, _ folder: Int) -> String {
                #"{"type":"user","sessionId":"\#(id)","cwd":"/fixture/work-\#(folder)","gitBranch":"feat","message":{"content":"Fixture: made up"}}"# + "\n"
            }
            var busy: URL?
            for folder in 0..<300 {
                let d = roots.projects.appendingPathComponent("-fixture-work-\(folder)", isDirectory: true)
                try? fm.createDirectory(at: d, withIntermediateDirectories: true)
                for n in 0..<4 {
                    let file = d.appendingPathComponent("fixture-\(folder)-\(n).jsonl")
                    try? line("fixture-\(folder)-\(n)", folder).write(to: file, atomically: false, encoding: .utf8)
                    if busy == nil { busy = file }
                }
            }
            let claude = ClaudeSessions.shared
            claude.roots = roots
            claude.enabledOverride = true
            claude.changedSwitch()
            let writer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
                guard let busy, let h = try? FileHandle(forWritingTo: busy) else { return }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: Data(line("fixture-0-0", 0).utf8))
                try? h.close()
            }
            after(3) {   // the first read, of every file, is not what a session at work costs
                say(claude.sessions.count == 1_200, "1,200 made-up Claude sessions read (\(claude.sessions.count))")
                measure("a Claude session writing, 1,200 transcripts", 14, budget: sessionsCpuBudget) {
                    writer.invalidate()
                    claude.enabledOverride = false
                    claude.changedSwitch()
                    try? fm.removeItem(at: base)
                    then()
                }
            }
        }
        var waited = 0.0
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { timer in
            waited += 0.05
            guard sim.framesShown > 0 || waited > 120 else { return }
            timer.invalidate()
            let first = Date().timeIntervalSince(opened)
            say(sim.framesShown > 0 && first <= firstPictureBudget, String(format: "APK to first picture %.2f s (at most %.0f)", first, firstPictureBudget))
            // The app's own screen is still; the engine idles. Then each pane, one at a time.
            after(4) {
                let panes: [(String, () -> Void)] = [
                    ("device pane", { wb.setShowingDevice(true) }),
                    ("network pane", { wb.setShowingNetwork(true) }),
                    ("diagnostics pane", { wb.setShowingDiagnostics(true) }),
                    ("tests pane", { wb.setShowingTests(true) }),
                    ("recordings pane", { wb.setShowingRecordings(true) }),
                    ("timeline", { wb.show(nil, closing: wb.rightPane); wb.setShowingTimeline(true) }),
                    ("timeline, not redrawing", { wb.timelineDock.setShown(false) }),
                    ("log", { wb.setShowingTimeline(false); wb.setShowingLog(true) }),
                ]
                func step(_ k: Int) {
                    guard k < panes.count else {
                        wb.setShowingLog(false)
                        wb.show(nil, closing: wb.rightPane)
                        after(1.5) {
                            sessions {
                                after(1.5) {
                                    measure("idle again, every pane closed", 10, still: true) {
                                        say(peakFootprintMB() <= peakBudgetMB, String(format: "the most the app ever took: %.0f MB (at most %.0f)", peakFootprintMB(), peakBudgetMB))
                                        print("perf check: " + (failures == 0 ? "PASS" : "FAIL"))
                                        fflush(stdout)
                                        NSApp.terminate(nil)
                                    }
                                }
                            }
                        }
                        return
                    }
                    panes[k].1()
                    after(1.5) { measure(panes[k].0 + " open", 6) { step(k + 1) } }
                }
                measure("idle, one device, no panes", 10, still: true) { step(0) }
            }
        }
    }
}
