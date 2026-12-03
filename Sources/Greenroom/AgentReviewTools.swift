import AppKit

/// The tools of the loop's two ends (docs/AGENT-FIRST-SPEC.md, A6): `spec` says what a session is for before the
/// work, `check` ticks its criteria, `review` says the work is done and waits for the person's answer, `feedback`
/// reads what the person said. What the person says also reaches the agent without being asked for: with the answer
/// of a waiting `review`, when the turn ends (its harness's hook), and at the end of the next tool's answer.
extension AgentTools {
    static let reviewTools: [Tool] = [
        ("spec", "Say what this session is for, before you start: a title, the text, and the acceptance criteria you will check. "
            + "The person sees it in Greenroom beside the simulator, each criterion ticked as check passes it. Calling it again "
            + "replaces it (a criterion whose words did not change keeps its tick; one taken out after it was checked is shown to "
            + "the person as taken out). When the task came as a spec file in the repository, give file instead: its heading is the "
            + "title and the list under \"Acceptance criteria\" the criteria, read again whenever it changes, and the criteria are "
            + "then changed in the file, not here. Without arguments answers the spec as it stands.",
         schema(["title": ["type": "string", "description": "a few words: what changes"],
                 "file": ["type": "string", "description": "a Markdown spec in this worktree (specs/HS-12.md), instead of title, text and criteria"],
                 "text": ["type": "string", "description": "the task as you understand it, in a few sentences"],
                 "criteria": ["type": "array", "items": ["type": "string"], "description": "what must be true when you are done, one checkable sentence each"],
                 "reproduction": ["type": "array", "items": ["type": "string"], "description": "steps to reproduce the bug before fixing (optional, for bug-fix specs)"],
                 "source": ["type": "string", "description": "3rd-party spec source when fetched externally: jira, prd, erd, linear, notion, confluence, github-issue, doc"],
                 "source_id": ["type": "string", "description": "external ticket or doc identifier (e.g. PROJ-1234)"],
                 "link": ["type": "string", "description": "the issue, PRD/ERD, Jira ticket, or pull request it comes from, if any"], "worktree": worktree], sim: false)),
        ("review", "Say you are done and ask the person to look: Greenroom files the session as ready for review, with the spec, each "
            + "criterion's check and the recording of what you did. Waits for their answer: approved, or changes requested with their "
            + "comments (some pinned to a node of the screen, with a picture). If they have not answered when the wait ends it says so: "
            + "end your turn (their answer reaches you with your next call or your turn's end) or call review again, which joins the same request. "
            + "Only the person approves and merges; nothing here does.",
         schema(["summary": ["type": "string", "description": "what you did and what you checked, in a few sentences"],
                 "timeout_s": ["type": "integer", "description": "how long this call waits, 10-1800 s (default 200)"], "worktree": worktree], sim: false)),
        ("feedback", "What the person told you that you have not been given: their answer to your review and their comments, a pinned "
            + "one with its node and a picture. all answers every comment of this session again.",
         schema(["all": bool, "worktree": worktree], sim: false)),
        ("evidence", "Before and after pictures of each criterion, for the pull request: the still frame of its check with phase repro "
            + "(before) and of its last check (after), written as PNG files criterion-N-before.png and criterion-N-after.png into folder, "
            + "with a Markdown table that shows them (also written there, as before-after.md). Upload the pictures and paste the table, "
            + "its links changed to where they went. Says which criteria have no before or after, and which were checked on an older "
            + "build, beside the session, or failed. crop cuts both pictures to the part of the screen the checks matched, outlined.",
         schema(["folder": ["type": "string", "description": "where to write them: a path in the worktree (default greenroom-evidence), or an absolute one"],
                 "crop": ["type": "boolean", "description": "cut each picture to the nodes the checks matched (default the whole screen)"],
                 "criterion": ["type": "string", "description": "only these criteria: a number (1 is the first), several as \"2,3\", or the text (default all)"],
                 "worktree": worktree], sim: false)),
    ]

    /// Tools that neither act on a simulator nor change the app: a paused agent may still say what it is doing,
    /// hear the person and gather what it checked for the pull request.
    static let talk: Set<String> = ["spec", "review", "feedback", "evidence"]

    func reviewCall(_ name: String, _ args: [String: Any], _ connection: Connection) throws -> [[String: Any]]? {
        switch name {
        case "spec": return text(try specTool(args, connection))
        case "review": return try reviewTool(args, connection)
        case "feedback": return try feedbackTool(args, connection)
        case "evidence": return text(try evidenceTool(args, connection))
        default: return nil
        }
    }

    // MARK: spec

    private func specTool(_ args: [String: Any], _ connection: Connection) throws -> String {
        let (s, _) = try tied(connection)
        let path = s.worktree.path
        let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let body = (args["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let criteria = (args["criteria"] as? [String])?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let reproduction = (args["reproduction"] as? [String])?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let link = (args["link"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = (args["source"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceId = (args["source_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let file = (args["file"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let declares = !title.isEmpty || !body.isEmpty || criteria != nil || reproduction != nil || link != nil || source != nil || sourceId != nil || !file.isEmpty
        var notes: [String] = []
        let old = mainSync { WorkStore.shared.work(path).spec }
        if !file.isEmpty {
            guard title.isEmpty, body.isEmpty, criteria == nil else {
                throw Failure(message: "give file, or the title, text and criteria in your own words, not both: the file says them")
            }
            notes += try readSpec(file, link: link, of: s, connection)
        } else if declares {
            // A spec that is a file is changed in the file, where the person sees what changed: an agent does not
            // put its own words in the place of a spec it was given.
            if let f = old?.file, !title.isEmpty || !body.isEmpty || criteria != nil, FileManager.default.fileExists(atPath: s.worktree.appendingPathComponent(f).path) {
                throw Failure(message: "this session's spec is the file \(f): change the file (the person sees its diff), or give file to read another. Only link can be given beside it")
            }
            guard !(title.isEmpty && old == nil) else { throw Failure(message: "spec needs a title: a few words for what changes") }
            if let criteria, criteria.count > SpecFile.mostCriteria { throw Failure(message: "a spec holds 40 criteria at most: say the ones the person will care about") }
            if let criteria, Set(criteria).count != criteria.count { throw Failure(message: "two criteria say the same: each is checked on its own") }
            let kept = old?.file.flatMap { f in old.map { SpecFile.Source(relative: f, digest: $0.fileDigest ?? "", state: $0.fileState) } }
            mainSync {
                WorkStore.shared.setSpec(path, title: title.isEmpty ? old!.title : String(title.prefix(200)),
                                         text: args["text"] == nil ? (old?.text ?? "") : String(body.prefix(4000)),
                                         criteria: (criteria ?? old?.criteria.map(\.text) ?? []).map { String($0.prefix(400)) },
                                         link: args["link"] == nil ? old?.link : (link?.isEmpty == true ? nil : link),
                                         // Only the link was given: the file is still where the rest comes from.
                                         file: title.isEmpty && body.isEmpty && criteria == nil ? kept : nil,
                                         source: args["source"] == nil ? old?.source : (source?.isEmpty == true ? nil : String(source!.prefix(40))),
                                         sourceId: args["source_id"] == nil ? old?.sourceId : (sourceId?.isEmpty == true ? nil : String(sourceId!.prefix(80))),
                                         reproduction: args["reproduction"] == nil ? old?.reproduction : reproduction?.prefix(20).map { String($0.prefix(400)) })
                WorkStore.shared.noteAuthor(path, connection.agent)
            }
        } else if let note = refreshSpec(of: s, whole: true) {
            notes.append(note)
        }
        guard let spec = mainSync({ WorkStore.shared.work(path).spec }) else {
            return "no spec yet: call spec with a title, the text and the criteria you will check, or with file for a spec in the repository"
        }
        let build = mainSync { self.workbench?.sessions.currentBuild(of: s)?.key }
        var lines = [(declares ? "the person now sees: " : "") + spec.title]
        if let f = spec.file { lines.append("from \(f)" + (spec.fileState.map { " (\($0.words))" } ?? "")) }
        else if let ext = spec.externalLabel { lines.append("from \(ext)") }
        if !spec.text.isEmpty { lines.append(spec.text) }
        if let l = spec.link { lines.append("from \(l)") }
        for (i, c) in spec.criteria.enumerated() { lines.append("\(i + 1). \(Self.mark(c, on: build)) \(c.text)" + (c.note.map { " (\($0))" } ?? "")) }
        if spec.criteria.isEmpty {
            lines.append(spec.file == nil ? "no criteria: say them, and check each with check's criterion"
                                          : "the file names no criteria: they are the list under a heading \"Acceptance criteria\"")
        } else if declares { lines.append("tick each with check: criterion is its number") }
        // What was taken out since the spec was last said: the agent is told the person sees it.
        let before = Set((old?.dropped ?? []).map(\.text))
        for d in spec.dropped ?? [] where !before.contains(d.text) {
            lines.append("taken out after it had \(d.how), which the person is shown: \(d.text)")
        }
        return (lines + notes).joined(separator: "\n")
    }

    /// Reads a spec from a file of the worktree and makes it the session's. Answers what to add to the tool's answer.
    private func readSpec(_ file: String, link: String?, of s: Session, _ connection: Connection?) throws -> [String] {
        let read: (relative: String, text: String)
        switch SpecFile.read(file, in: s.worktree) {
        case .success(let r): read = r
        case .failure(let f): throw Failure(message: f.message)
        }
        let parsed = SpecFile.parse(read.text, name: (read.relative as NSString).lastPathComponent)
        let wt = s.worktree
        let state = blocking { await SpecFile.state(of: read.relative, in: wt) }
        let path = s.worktree.path
        mainSync {
            let old = WorkStore.shared.work(path).spec
            WorkStore.shared.setSpec(path, title: parsed.title, text: parsed.text, criteria: parsed.criteria,
                                     link: (link?.isEmpty == false ? link : nil) ?? parsed.link ?? (old?.file == read.relative ? old?.link : nil),
                                     file: SpecFile.Source(relative: read.relative, digest: SpecFile.digest(read.text), state: state),
                                     reproduction: parsed.reproduction)
            if let agent = connection?.agent { WorkStore.shared.noteAuthor(path, agent) }
        }
        return parsed.named > 0 ? ["the file names \(parsed.named) criteria: a spec holds \(SpecFile.mostCriteria), so the first \(SpecFile.mostCriteria) are kept"] : []
    }

    /// A spec that is a file is read again when the file changed (and, `whole`, asked again how it stands in git):
    /// before a criterion is ticked, before a review is asked for, and when the spec is asked about. Answers a line
    /// for the agent when something is to be said.
    @discardableResult
    func refreshSpec(of s: Session, whole: Bool) -> String? {
        let path = s.worktree.path
        guard let spec = mainSync({ WorkStore.shared.work(path).spec }), let file = spec.file else { return nil }
        guard case .success(let read) = SpecFile.read(file, in: s.worktree) else {
            return "the spec's file \(file) can no longer be read: the spec stays as it was last read"
        }
        if SpecFile.digest(read.text) != spec.fileDigest {
            let before = spec.criteria.map(\.text)
            guard (try? readSpec(file, link: nil, of: s, nil)) != nil else { return nil }
            let after = mainSync { WorkStore.shared.work(path).spec?.criteria.map(\.text) ?? [] }
            return after == before ? nil : "the spec's file \(file) changed: it has \(after.count) criteri\(after.count == 1 ? "on" : "a") now (spec says them)"
        }
        if whole {
            let wt = s.worktree
            let state = blocking { await SpecFile.state(of: file, in: wt) }
            if state != spec.fileState { mainSync { WorkStore.shared.setSpecFileState(path, state) } }
        }
        return nil
    }

    /// How a criterion stands, in a word.
    static func mark(_ c: Work.Spec.Criterion, on build: String?) -> String {
        switch c.state {
        case .none: return "[ ]"
        // With no build known (after a restart, before the session's simulator runs) nothing says the tick is old.
        case .passed: return c.on(build).map { "[passed \($0)]" } ?? "[passed]"
        case .failed: return c.on(build).map { "[failed \($0)]" } ?? "[FAILED]"
        }
    }

    // MARK: check, for a criterion

    /// `check` answered: it counts for the session whose simulator it looked at, else the caller's (WorkStore), and
    /// ticks the criteria it named. Answers the lines to add to the tool's answer about those. A call that names its
    /// worktree ticks that session's: its own word, or texts seen on a simulator of that session or of none (an APK
    /// launched beside it, which is said with the tick). Never texts seen on another session's simulator. The agent's
    /// word with no simulator counts for the named worktree's session, else the caller's.
    func noteCheck(_ line: String, _ args: [String: Any], _ connection: Connection) -> String? {
        let word = AgentTools.word(args)
        // The agent's word with no simulator (`call` names the one it may be of): not whichever one happens to run.
        let sim = currentSim ?? (AgentTools.wordAlone("check", args) ? nil : try? self.pick(args))
        let named: String? = (args["criterion"] as? String) ?? (args["criterion"] as? Int).map(String.init)
        let owner = sim.flatMap { self.sessionOf($0) }
        // A spec that is a file is read again first, so a criterion is ticked in the spec as the file has it now.
        var changed: String?
        if named != nil, let target = connection.asked && word ? connection.session : owner ?? connection.session { changed = refreshSpec(of: target, whole: false) }
        let said: String? = word ? String(((args["note"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)) : nil
        // Read from the node's properties, not only its text: the person is told which (Review's "via properties"),
        // and both when texts were checked beside them (either may have decided it).
        let texts = !((args["visible"] as? [String]) ?? []).isEmpty || !((args["absent"] as? [String]) ?? []).isEmpty
        let proof: String? = word || ((args["properties"] as? [Any]) ?? []).isEmpty ? nil : texts ? "texts and properties" : "properties"
        let seen = checkSeen ?? Date()   // read here: it is this thread's
        let region = word ? nil : checkRegion   // the same
        // Capture a still frame off the main thread when a real screen check names a criterion, so the Session panel
        // shows instant visual proof even if screen recording is off or mid-segment (docs/SDLC-PLAN.md, S3).
        var capturedPicture: String?
        if let named, !named.trimmingCharacters(in: .whitespaces).isEmpty, !word, let sim, mainSync({ sim.state == .running }) {
            let targetInfo: (path: String, build: String?, format: EvidenceImageFormat)? = mainSync {
                guard let sessions = self.workbench?.sessions,
                      let s = owner ?? connection.session,
                      owner == nil || owner?.worktree.path == s.worktree.path,
                      let spec = WorkStore.shared.work(s.worktree.path).spec,
                      !spec.indices(named).found.isEmpty else { return nil }
                return (s.worktree.path, sessions.currentBuild(of: s)?.key, EvidenceImageFormat.current)
            }
            if let info = targetInfo {
                capturedPicture = Self.captureCheckPicture(of: sim, worktree: info.path, build: info.build, format: info.format)
            }
        }
        return mainSync {
            guard let sessions = self.workbench?.sessions else { return nil }
            guard let s = connection.asked && word ? connection.session : owner ?? connection.session else {
                return named == nil ? nil : "criterion: this simulator belongs to no session, so nothing was ticked"
            }
            let path = s.worktree.path
            let passed = line.hasPrefix("PASS")
            var lines: [String] = [], found: [Int] = []
            // Seen on a simulator that is not the session's: it is not claimed to be of the session's build, unless it
            // runs the stored file of that very one, and what it was seen on is kept.
            let current = sessions.currentBuild(of: s)?.key
            let strange = sim.flatMap { owner?.worktree.path == path ? nil : $0.apk }
            let beside: String? = strange.flatMap { apk in
                guard let stored = sessions.store.key(ofStored: apk) else { return String(apk.lastPathComponent.filter { !$0.isNewline }.prefix(100)) }
                return stored == current ? nil : "build \(stored.prefix(8))"
            }
            if connection.asked, !word, let mine = connection.session, let owner, owner.worktree.path != mine.worktree.path {
                let whose = owner.branch ?? owner.shortHead
                if named != nil { lines.append("criterion: this simulator is \(whose)'s, not \(mine.branch ?? mine.shortHead)'s, so nothing was ticked (leave sim out for its own)") }
            } else if let named, !named.trimmingCharacters(in: .whitespaces).isEmpty {
                if let spec = WorkStore.shared.work(path).spec {
                    let r = spec.indices(named)
                    found = r.found
                    for i in r.found { lines.append("criterion \(i + 1) \(passed ? "passed" : "FAILED")\(proof.map { " (verified via \($0))" } ?? ""): \(spec.criteria[i].text)") }
                    if let beside, !r.found.isEmpty {
                        lines.append("the person is told it was on \(beside), beside the session (link_apk, then launch with no apk, makes an APK the session's build)")
                    }
                    for u in r.unknown { lines.append("no criterion \(ScreenNode.quote(u)): the spec has \(spec.criteria.count) (call spec)") }
                } else {
                    lines.append("criterion: this session has no spec yet (call spec first)")
                }
            }
            let isRepro = (args["phase"] as? String)?.lowercased() == "repro"
            let why = passed ? nil : line.split(separator: "|").dropFirst(2).joined(separator: "|").trimmingCharacters(in: .whitespaces)
            // A second agent's verdict: its process is not one that built the app or declared the spec, and one of
            // those still runs (an agent that was restarted has a new process too, and is not a second one).
            let authors = WorkStore.shared.work(path).authors
            let other = connection.agent.map { me in !authors.contains(me) && (connection.isSubagent || authors.contains(where: Self.alive)) } ?? false
            if isRepro && !found.isEmpty {
                if !passed {
                    WorkStore.shared.noteRepro(path, build: beside == nil ? current : nil, criteria: found,
                                               why: (why?.isEmpty ?? true) ? nil : why,
                                               moment: strange == nil ? sim.flatMap { self.recording.moment(of: $0, at: seen) } : nil,
                                               picture: strange == nil ? capturedPicture : nil, region: region)
                    lines = found.compactMap { i -> String? in
                        guard let spec = WorkStore.shared.work(path).spec, spec.criteria.indices.contains(i) else { return nil }
                        return "reproduced bug for criterion \(i + 1) (Red): \(spec.criteria[i].text) — fix and run check again to verify (Green)"
                    }
                } else {
                    lines.append("phase=repro: check passed, so the bug did not reproduce on this build")
                }
            } else {
                WorkStore.shared.noteCheck(path, passed: passed, summary: line, build: beside == nil ? current : nil, criteria: found,
                                           why: (why?.isEmpty ?? true) ? nil : why, moment: strange == nil ? sim.flatMap { self.recording.moment(of: $0, at: seen) } : nil,
                                           picture: strange == nil ? capturedPicture : nil, region: region,
                                           proof: proof, said: said, by: connection.agent, other: other, subagent: connection.isSubagent, beside: beside)
            }
            if let changed { lines.append(changed) }
            if !isRepro, !found.isEmpty, let spec = WorkStore.shared.work(path).spec {
                // By their numbers: a count ("2 not checked yet") reads as one.
                func numbers(_ state: Work.Spec.Criterion.State) -> String { spec.criteria.indices.filter { spec.criteria[$0].state == state }.map { String($0 + 1) }.joined(separator: ", ") }
                let left = numbers(.none), failed = numbers(.failed)
                if left.isEmpty, failed.isEmpty { lines.append("every criterion has passed: call review when you are done") }
                else { lines.append([left.isEmpty ? nil : "not checked yet: " + left, failed.isEmpty ? nil : "failed: " + failed].compactMap { $0 }.joined(separator: "; ")) }
            }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
    }

    /// Captures a downscaled still frame of `sim` on the caller's thread and saves it under the build's check evidence folder.
    private static func captureCheckPicture(of sim: Simulator, worktree: String, build: String?, format: EvidenceImageFormat) -> String? {
        guard let destDir = DispatchQueue.main.sync(execute: { WorkStore.shared.checkEvidenceFolder(for: worktree, build: build) }) else { return nil }
        let shotsDir = Engine.shared.screenshots
        try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmpName = "chk-\(UUID().uuidString).png"
        let tmpFile = shotsDir.appendingPathComponent(tmpName)
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        guard !sim.sendSync("shot screenshots/\(tmpName)", timeout: 10).hasPrefix("error"),
              let raw = try? Data(contentsOf: tmpFile),
              let cg = NSBitmapImageRep(data: raw)?.cgImage,
              let encoded = EvidenceImageFormat.encode(cg, format: format) else { return nil }
        let out = destDir.appendingPathComponent("check-\(UUID().uuidString).\(encoded.ext)")
        guard (try? encoded.data.write(to: out, options: .atomic)) != nil else { return nil }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: out.path)
        return out.path
    }

    /// Ticks spec criteria from a machine-observed debugging/test tool (`network`, `accessibility`, `tests`,
    /// `snapshots`, `replay`, `changes`) so Greenroom records non-text proof directly instead of falling back to
    /// "the agent's word" (docs/SDLC-PLAN.md, S7). Returns extra answer lines when `criterion` was given.
    func noteToolProof(proof: String, passed: Bool, summary: String, why: String? = nil, args: [String: Any], connection: Connection) -> String? {
        guard let raw = (args["criterion"] as? String) ?? (args["criterion"] as? Int).map(String.init),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let isRepro = (args["phase"] as? String)?.lowercased() == "repro"
        // A tool that observed a simulator proves its session's criterion; one that takes none (changes, tests,
        // snapshots, replay) only the caller's own: `pick` would find the one simulator running, another session's.
        let observesSimulator = proof == "network" || proof == "accessibility"
        let owner = observesSimulator ? (try? pick(args)).flatMap { sessionOf($0) } : nil
        guard let target = owner ?? connection.session else {
            return "criterion: this call is not tied to a session (name worktree or run from one)"
        }
        let changed = refreshSpec(of: target, whole: false)
        return mainSync {
            guard let sessions = self.workbench?.sessions else { return nil }
            let path = target.worktree.path
            guard let spec = WorkStore.shared.work(path).spec else {
                return "criterion: this session has no spec yet (call spec first)"
            }
            let r = spec.indices(raw)
            var lines: [String] = []
            for u in r.unknown { lines.append("no criterion \(ScreenNode.quote(u)): the spec has \(spec.criteria.count) (call spec)") }
            guard !r.found.isEmpty else { return lines.isEmpty ? nil : lines.joined(separator: "\n") }
            let current = sessions.currentBuild(of: target)?.key
            if isRepro {
                if !passed {
                    WorkStore.shared.noteRepro(path, build: current, criteria: r.found, why: why)
                    for i in r.found { lines.append("reproduced bug for criterion \(i + 1) via \(proof) (Red): \(spec.criteria[i].text)") }
                } else {
                    lines.append("phase=repro: \(proof) check passed, so the bug did not reproduce on this build")
                }
            } else {
                let authors = WorkStore.shared.work(path).authors
                let other = connection.agent.map { me in !authors.contains(me) && (connection.isSubagent || authors.contains(where: Self.alive)) } ?? false
                WorkStore.shared.noteCheck(path, passed: passed, summary: summary, build: current, criteria: r.found,
                                           why: passed ? nil : why, proof: proof, by: connection.agent, other: other, subagent: connection.isSubagent)
                for i in r.found { lines.append("criterion \(i + 1) \(passed ? "passed" : "FAILED") (verified via \(proof)): \(spec.criteria[i].text)") }
            }
            if let changed { lines.append(changed) }
            if !isRepro, let updated = WorkStore.shared.work(path).spec {
                func numbers(_ state: Work.Spec.Criterion.State) -> String { updated.criteria.indices.filter { updated.criteria[$0].state == state }.map { String($0 + 1) }.joined(separator: ", ") }
                let left = numbers(.none), failed = numbers(.failed)
                if left.isEmpty, failed.isEmpty { lines.append("every criterion has passed: call review when you are done") }
                else { lines.append([left.isEmpty ? nil : "not checked yet: " + left, failed.isEmpty ? nil : "failed: " + failed].compactMap { $0 }.joined(separator: "; ")) }
            }
            return lines.joined(separator: "\n")
        }
    }

    // MARK: evidence

    /// The before and after of the criteria, as files the agent uploads and a table it pastes (EvidenceExport, issue 196).
    private func evidenceTool(_ args: [String: Any], _ connection: Connection) throws -> String {
        let (s, _) = try tied(connection)
        let path = s.worktree.path
        let (spec, build) = mainSync { (WorkStore.shared.work(path).spec, self.workbench?.sessions.currentBuild(of: s)?.key) }
        guard let spec else { throw Failure(message: "this session has no spec yet: call spec, check each criterion (with phase repro for the bug first), then ask for the evidence") }
        guard !spec.criteria.isEmpty else { throw Failure(message: "the spec has no criteria: their checks are what the pictures are of") }
        var indices = Array(spec.criteria.indices)
        if let named = (args["criterion"] as? String) ?? (args["criterion"] as? Int).map(String.init), !named.trimmingCharacters(in: .whitespaces).isEmpty {
            let r = spec.indices(named)
            guard r.unknown.isEmpty else { throw Failure(message: "no criterion \(r.unknown.map(ScreenNode.quote).joined(separator: ", ")): the spec has \(spec.criteria.count) (call spec)") }
            indices = r.found
        }
        let given = (args["folder"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let root = s.worktree.standardizedFileURL.path
        let expanded = (given as NSString).expandingTildeInPath
        let folder = (expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded)
            : s.worktree.appendingPathComponent(given.isEmpty ? "greenroom-evidence" : given, isDirectory: true)).standardizedFileURL
        // Only a folder of the worktree, its links followed: the app writes no file an agent names elsewhere
        // (docs/AGENTS-INTERFACE.md, "What an agent cannot do"), and an absolute folder anywhere was taken, its files
        // of these names replaced.
        // realpath of the deepest folder that is there, then the rest: Foundation's own resolving drops "/private"
        // only from a path that exists, so a folder not made yet and its worktree disagreed.
        func realPath(_ url: URL) -> String {
            var head = url.standardizedFileURL, tail: [String] = []
            while !FileManager.default.fileExists(atPath: head.path), head.path != "/" { tail.insert(head.lastPathComponent, at: 0); head.deleteLastPathComponent() }
            let resolved = head.path.withCString { p -> String in
                guard let r = realpath(p, nil) else { return head.path }
                defer { free(r) }
                return String(cString: r)
            }
            return ([resolved] + tail).joined(separator: "/").replacingOccurrences(of: "//", with: "/")
        }
        let realRoot = realPath(s.worktree)
        let real = realPath(folder)
        let inside = real.hasPrefix(realRoot + "/")
        guard inside else {
            throw Failure(message: "folder \(ScreenNode.quote(given)) is outside the worktree: evidence is written only in it (default greenroom-evidence); copy the files elsewhere yourself")
        }
        let result: EvidenceExport.Result
        do {
            // The default folder ignores itself: untracked, its pictures would make the session's build look stale (the
            // newest change of its sources) and be swept into a commit of everything.
            if given.isEmpty {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try "*\n".write(to: folder.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
            }
            result = try EvidenceExport.export(spec, build: build, criteria: indices, to: folder, crop: args["crop"] as? Bool == true)
        } catch { throw Failure(message: "the folder \(folder.path) could not be written: \(error.localizedDescription)") }
        let shown = folder.path.hasPrefix(root + "/") ? String(folder.path.dropFirst(root.count + 1)) : inside ? String(real.dropFirst(realRoot.count + 1)) : folder.path
        var lines = [result.files.isEmpty ? "no pictures to write: wrote only \(shown)/\(EvidenceExport.tableName)"
                                          : "wrote \(result.files.count) picture\(result.files.count == 1 ? "" : "s") and \(EvidenceExport.tableName) to \(shown) (links in the table are relative to it):"]
        lines.append(result.table)
        lines += result.notes
        return lines.joined(separator: "\n")
    }

    // MARK: review

    private func reviewTool(_ args: [String: Any], _ connection: Connection) throws -> [[String: Any]] {
        let (s, _) = try tied(connection)
        let path = s.worktree.path
        let summary = (args["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let wait = TimeInterval(min(max((args["timeout_s"] as? Int) ?? 200, 10), 1800))
        // The person reviews the spec as its file has it now, and is told whether that file is committed.
        refreshSpec(of: s, whole: true)
        // An answer already given for the commit the session is at (the person approved before being asked) is
        // the answer. One given for an older commit is not: the work changed since, so they are asked again.
        let standing: Bool = mainSync {
            let w = WorkStore.shared.work(path)
            if let a = w.answerWaiting, a.head == nil || a.head == s.head { return true }
            WorkStore.shared.askReview(path, summary: summary.map { String($0.prefix(4000)) })
            // Finalize the session's active recording segment now so criterion play buttons work immediately in review.
            self.recording.endTakes(forSession: path)
            return false
        }
        if !standing {
            mainSync { self.workbench?.agentChanged() }
            let end = Date().addingTimeInterval(wait)
            while Date() < end {
                // Their answer ends the wait; so does a comment written meanwhile, which is handed over at once.
                if mainSync({ let w = WorkStore.shared.work(path); return w.answerWaiting != nil || !w.pending.isEmpty }) { break }
                // The person can also take the request back by marking the session reviewed.
                if mainSync({ WorkStore.shared.work(path).review == nil }) { return text("the person dismissed the request without an answer") }
                if let call = AgentCall.current {
                    try call.check("the request stays open in Greenroom; their answer reaches you with your next call or your turn's end")
                    call.report("waiting for the person to review")
                }
                Thread.sleep(forTimeInterval: Engine.agentCheck ? 0.05 : 0.3)
            }
        }
        let given = mainSync { WorkStore.shared.deliver(path, via: "review") }
        if let given { AgentTools.handed(path, given) }
        if let given, given.answer != nil { return Self.blocks(given) }
        if let given {
            // A comment with no answer yet: the request stays open, and the session ready for review.
            var out = Self.blocks(given)
            if let first = out.first?["text"] as? String {
                out[0] = ["type": "text", "text": "the person has not answered yet, but wrote:\n" + first.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().joined(separator: "\n")
                    + "\nYour request stays open: deal with this, then call review again."]
            }
            return out
        }
        return text("still waiting: the person has not answered after \(Int(wait)) s. The session stays ready for review in Greenroom. "
            + (connection.asked && connection.cwd.flatMap({ c in mainSync { self.workbench?.sessions.session(containing: c) } })?.worktree.path != path
               // The turn's end is heard for the folder the agent was started in, not for a worktree it named.
               ? "Call review again with worktree to keep waiting, or end your turn and call feedback with worktree in your next: their answer also comes with any call that names it."
               : "End your turn: their answer reaches you with your next call or your turn's end; or call review again to keep waiting."))
    }

    /// What the person said, as content blocks: the words, then the pictures of the pinned comments.
    static func blocks(_ given: (answer: Work.Review?, comments: [Work.Comment])) -> [[String: Any]] {
        let w = WorkStore.words(given)
        var out: [[String: Any]] = [["type": "text", "text": w.text]]
        for p in w.pictures {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: p)) else { continue }
            out.append(["type": "image", "data": data.base64EncodedString(), "mimeType": "image/png"])
        }
        return out
    }

    // MARK: feedback

    private func feedbackTool(_ args: [String: Any], _ connection: Connection) throws -> [[String: Any]] {
        let (s, _) = try tied(connection)
        let path = s.worktree.path
        if args["all"] as? Bool == true {
            let (given, w) = mainSync { (WorkStore.shared.deliver(path, via: "feedback"), WorkStore.shared.work(path)) }
            if let given { AgentTools.handed(path, given) }   // on this call's thread, not the main one
            var lines: [String] = []
            if let r = w.review {
                switch r.answer {
                case .approved?: lines.append("review: approved" + (r.head.map { " at \($0.prefix(7))" } ?? "") + (r.head != nil && r.head != s.head ? " (the session has moved on since: ask again with review)" : ""))
                case .changes?: lines.append("review: changes requested")
                case nil: lines.append("review: waiting for the person")
                }
            }
            if w.comments.isEmpty { lines.append("no comments") }
            var blocks = Self.blocks((nil, w.comments))
            if !w.comments.isEmpty, let first = blocks.first?["text"] as? String {
                lines.append(first.split(separator: "\n").dropFirst().joined(separator: "\n"))
            }
            blocks[0] = ["type": "text", "text": lines.joined(separator: "\n")]
            return blocks
        }
        let handed = mainSync { WorkStore.shared.deliver(path, via: "feedback") }
        if let handed { AgentTools.handed(path, handed) }
        guard let given = handed else {
            let waiting = mainSync { WorkStore.shared.work(path).reviewWaiting != nil }
            return text(waiting ? "nothing new: the person has not answered your review yet" : "nothing new from the person")
        }
        return Self.blocks(given)
    }

    /// What the person said since the agent last heard from them, to add to the end of a tool's answer: handed over
    /// and marked as given. Nil: nothing.
    func handOver(_ connection: Connection) -> [[String: Any]]? {
        guard let s = connection.session else { return nil }
        var out: [[String: Any]] = []
        if let notice = takeNotice(s.worktree.path) { out.append(["type": "text", "text": "--- from Greenroom\n" + notice]) }
        if let given = mainSync({ WorkStore.shared.deliver(s.worktree.path, via: "tool answer") }) {
            AgentTools.handed(s.worktree.path, given)
            var blocks = Self.blocks(given)
            if let first = blocks.first?["text"] as? String {
                blocks[0] = ["type": "text", "text": "--- from the person at the Mac, in Greenroom\n" + first]
            }
            out += blocks
        }
        return out.isEmpty ? nil : out
    }

    /// The lines `session` adds about the spec and the review.
    func reviewLines(_ s: Session) -> [String] {
        mainSync {
            let w = WorkStore.shared.work(s.worktree.path)
            var lines: [String] = []
            if let spec = w.spec {
                let n = spec.criteria.count, p = spec.criteria.filter { $0.state == .passed }.count, f = spec.criteria.filter { $0.state == .failed }.count
                lines.append("spec: \(ScreenNode.quote(spec.title))" + (n == 0 ? ", no criteria" : ", \(p) of \(n) criteria passed" + (f > 0 ? ", \(f) failed" : ""))
                             + (spec.file.map { ", from \($0)" } ?? ""))
            } else {
                lines.append("spec: none (spec says what this session is for; the person sees it)")
            }
            if let ci = self.workbench?.sessions.ciWatch.said(for: s.worktree.path) { lines.append(ci) }
            if let since = self.takenSince(s.worktree.path) {
                lines.append("device: the person took it over \(self.age(since)): your actions on it wait until they hand it back")
            }
            if let r = w.review {
                switch r.answer {
                case nil: lines.append("review: waiting for the person")
                case .approved?: lines.append("review: approved" + (r.head.map { " at \($0.prefix(7))" } ?? "") + (r.head != nil && r.head != s.head ? ", but the session has moved on since" : ""))
                case .changes?: lines.append("review: changes requested")
                }
            }
            return lines
        }
    }
}
