import CryptoKit
import Foundation

/// What was checked in Greenroom, said on the session's pull request: a comment with the spec, each criterion's
/// result and the person's approval for the commit. It is what makes the review outlive this Mac: the pull request
/// carries who asked for what, what was checked, and who approved it.
///
/// Posted by `gh`, as the account the person signed it in with, and only by the person: with the panel's button,
/// or when they approve or merge with the setting on (off unless they turn it on). No tool of the agent interface
/// reaches this file. What the person told the agent, recordings and pictures are never in it.
enum PullVerdict {
    /// The comment's first line, not shown by GitHub: tells a comment of Greenroom's from any other.
    static let marker = "<!-- greenroom:verdict -->"

    static let key = "postVerdict"
    /// The person's switch (Settings > Agents): post when they approve or merge. Off unless turned on.
    static var auto: Bool {
        get { CheckedDefault.bool(key) }
        set { CheckedDefault.set(newValue, key) }
    }

    /// Whether the person's answer is for this commit.
    private static func answer(_ work: Work, head: String) -> Work.Review.Answer? {
        guard let r = work.review, let a = r.answer, r.head == nil || r.head == head else { return nil }
        return a
    }

    /// What a comment would say, in short: the commit, the answer and how each criterion stands. Two comments
    /// with the same signature say the same, so the second is not posted.
    static func signature(_ work: Work, head: String) -> String {
        var parts = [head, answer(work, head: head)?.rawValue ?? "-"]
        if let spec = work.spec {
            parts.append(spec.title)
            for c in spec.criteria { parts.append("\(c.state.rawValue)|\(c.said == nil ? "seen" : "said")|\(work.checkedByAnother(c))|\(c.text)" + (c.beside.map { "|beside \($0)" } ?? "")) }
            for d in spec.dropped ?? [] { parts.append("dropped|\(d.state.rawValue)|\(d.text)" + (d.beside.map { "|beside \($0)" } ?? "")) }
        } else {
            let known = work.checks.filter { $0.beside == nil }
            parts.append("checks \(known.filter(\.passed).count)/\(known.count)")
        }
        return SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Words that came from a spec or an agent, made safe for a comment posted as the person: one line, no table
    /// bar, and no `@name` that would call somebody.
    static func plain(_ text: String, cell: Bool = false) -> String {
        var t = text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "@", with: "@\u{200B}").replacingOccurrences(of: "<", with: "&lt;")
        if cell { t = t.replacingOccurrences(of: "|", with: "\\|") }
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static func when(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd 'at' HH:mm 'UTC'"
        return f.string(from: date)
    }

    private static func list(_ numbers: [Int]) -> String {
        let n = numbers.map(String.init)
        if n.count <= 1 { return n.first ?? "" }
        return n.dropLast().joined(separator: ", ") + " and " + n.last!
    }

    /// The comment. `build`: the key of the build of the commit, to say a tick is of an older one. `repository`:
    /// the repository's address on GitHub ("https://github.com/owner/name"), to link the spec's file at the commit.
    static func markdown(_ work: Work, head: String, build: String?, repository: String?, changes: Evidence.Entry? = nil) -> String {
        let short = String(head.prefix(7))
        let said = answer(work, head: head)
        var out = [marker]
        switch said {
        case .approved?: out.append("### Greenroom: approved at `\(short)`")
        case .changes?: out.append("### Greenroom: changes requested at `\(short)`")
        case nil: out.append("### Greenroom: checked at `\(short)`")
        }
        out.append("")
        var notes: [String] = []
        if let spec = work.spec {
            var from = "**\(plain(spec.title))**"
            if let file = spec.file {
                let path = file.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
                let shown = "`\(file.replacingOccurrences(of: "`", with: "'"))`"
                if spec.fileState == .committed, let repository { from += " · spec: [\(shown)](\(repository)/blob/\(head)/\(path))" }
                else { from += " · spec: \(shown)" + (spec.fileState.map { $0 == .committed ? "" : " (\($0.words))" } ?? "") }
            } else if let ext = spec.externalLabel {
                from += " · spec: \(plain(ext))"
            } else {
                from += " · spec declared by the agent"
            }
            if let link = spec.link, let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") { from += " · [from](\(link))" }
            out.append(from)
            out.append("")
            if !spec.text.isEmpty {
                let text = spec.text.count > 600 ? String(spec.text.prefix(600)) + "…" : spec.text
                out += text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + plain(String($0)) }
                out.append("")
            }
            if spec.criteria.isEmpty {
                out.append("The spec names no criteria.")
            } else {
                out.append("| # | Criterion | Result |")
                out.append("| --- | --- | --- |")
                var others: [Int] = [], subagents: [Int] = [], words: [Int] = [], beside: [Int] = []
                for (i, c) in spec.criteria.enumerated() {
                    var result: String
                    switch c.state {
                    case .none:
                        result = c.repro != nil ? "reproduced ✗ (awaiting fix)" : "not checked"
                    case .passed:
                        let how: String
                        if let proof = c.proof {
                            how = "verified via \(plain(proof, cell: true))"
                        } else if let said = c.said {
                            how = "the agent's word" + (said.isEmpty ? "" : ": " + plain(said, cell: true))
                        } else {
                            how = "seen on screen"
                        }
                        result = (c.repro != nil ? "passed (reproduced ✗ → fixed ✓), " : "passed, ") + how
                    case .failed:
                        let via = c.proof.map { " via \(plain($0, cell: true))" } ?? ""
                        result = "**FAILED**\(via)" + (c.note.map { ": " + plain($0, cell: true) } ?? "")
                    }
                    if c.state != .none {
                        if let on = c.on(build) {
                            result += " (\(plain(on, cell: true)))"
                            if c.beside != nil { beside.append(i + 1) }
                        }
                        if c.said != nil { words.append(i + 1) }
                        if work.checkedByAnother(c) {
                            if c.subagent == true { subagents.append(i + 1) } else { others.append(i + 1) }
                        }
                    }
                    out.append("| \(i + 1) | \(plain(c.text, cell: true)) | \(result) |")
                }
                out.append("")
                let n = spec.criteria.count, p = spec.criteria.filter { $0.state == .passed }.count, f = spec.criteria.filter { $0.state == .failed }.count
                var line = "\(p) of \(n) criteri\(n == 1 ? "on" : "a") passed"
                if f > 0 { line += ", \(f) failed" }
                if n - p - f > 0 { line += ", \(n - p - f) not checked" }
                out.append(line + ".")
                if !others.isEmpty {
                    notes.append("\(others.count == spec.criteria.count ? "Every criterion was" : "Criteri\(others.count == 1 ? "on" : "a") \(list(others)) \(others.count == 1 ? "was" : "were")") checked by a second agent, not the one that built the app.")
                }
                if !subagents.isEmpty {
                    notes.append("\(subagents.count == spec.criteria.count ? "Every criterion was" : "Criteri\(subagents.count == 1 ? "on" : "a") \(list(subagents)) \(subagents.count == 1 ? "was" : "were")") checked by a verifier subagent, not the agent that built the app.")
                }
                if !beside.isEmpty {
                    notes.append("Criteri\(beside.count == 1 ? "on" : "a") \(list(beside)) \(beside.count == 1 ? "was" : "were") checked on an APK that ran beside the session, which Greenroom does not take for a build of this commit.")
                }
                if !words.isEmpty {
                    notes.append("Criteri\(words.count == 1 ? "on" : "a") \(list(words)) \(words.count == 1 ? "is" : "are") the agent's own judgement, which Greenroom did not see for itself.")
                }
            }
            for d in spec.dropped ?? [] {
                notes.append("Taken out of the spec after it had \(d.state == .failed ? "**failed**" : "passed")\(d.beside.map { " on \(plain($0)), beside the session" } ?? ""): \u{201C}\(plain(d.text))\u{201D}")
            }
        } else {
            let mine = work.checks(on: build)
            out.append("No spec was declared for this session." + (mine.isEmpty ? " No check ran on the build of this commit."
                : " \(mine.filter(\.passed).count) of \(mine.count) check\(mine.count == 1 ? "" : "s") passed on the build of this commit."))
        }
        if let entry = changes, case .done(let screens, let crashes, _) = entry.status {
            var parts: [String] = []
            if let ch = entry.changed {
                parts.append(ch == 0 ? "0 screens changed" : "\(ch) screen\(ch == 1 ? "" : "s") changed")
            } else {
                parts.append("\(screens) screen\(screens == 1 ? "" : "s") walked")
            }
            if let words = entry.changedWords, !words.isEmpty { parts.append("(\(plain(words)))") }
            parts.append("\(crashes) crash\(crashes == 1 ? "" : "es")")
            notes.append("Screen diff: " + parts.joined(separator: " · ") + ".")
        }
        switch said {
        case .approved?: notes.append("Approved in Greenroom\(work.review?.answered.map { " on " + when($0) } ?? ""), for this commit.")
        case .changes?: notes.append("Changes were requested in Greenroom\(work.review?.answered.map { " on " + when($0) } ?? "").")
        case nil: notes.append("Not approved in Greenroom for this commit.")
        }
        out.append("")
        out += notes.map { "- " + $0 }
        out.append("")
        out.append("<sub>Posted from Greenroom by the person who reviewed it there. The checks ran in a simulator on their Mac; the recordings stay on it.</sub>")
        return out.joined(separator: "\n") + "\n"
    }

    /// "https://github.com/owner/name" of a pull request's own address.
    static func repository(of pull: URL?) -> String? {
        guard let s = pull?.absoluteString, let r = s.range(of: "/pull/") else { return nil }
        return String(s[..<r.lowerBound])
    }

    /// Posts the comment on pull request `number`. Answers the comment's address (nil when gh said none), or why
    /// it was not posted, in gh's own words. The words go to gh in a file of the state folder, removed after.
    static func post(_ body: String, to number: Int, in dir: URL) async -> Result<String?, Merger.Failure> {
        let folder = Engine.shared.state.appendingPathComponent("verdicts", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? Data(body.utf8).write(to: file, options: .atomic)) != nil else { return .failure(Merger.Failure(message: "the comment could not be written to the state folder")) }
        let r = await GH.run(["pr", "comment", String(number), "--body-file", file.path], in: dir, timeout: 60)
        guard r.status == 0 else { return .failure(Merger.Failure(message: r.status == 127 ? r.err : GH.why(r))) }
        let url = r.out.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { $0.hasPrefix("https://") }
        return .success(url)
    }
}
