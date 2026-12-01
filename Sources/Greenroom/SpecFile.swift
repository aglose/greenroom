import CryptoKit
import Foundation

/// A session's spec read from a file of its worktree (`spec` with `file`): a Markdown file the people who own the
/// task wrote or accepted, in the repository beside the code, so the criteria an agent is held to are not only its
/// own. The title is the first heading, the criteria the list under a heading that says "criteria" (or
/// "acceptance", "done when", "definition of done"), the text what stands before the first section.
///
/// Nothing here writes to the file or the repository.
enum SpecFile {
    struct Parsed: Equatable {
        var title: String
        var text: String
        var criteria: [String]
        var link: String?
        /// How many criteria the file names, when that is more than a spec holds.
        var named = 0
    }

    /// How the file stood in git when it was read.
    enum State: String, Codable {
        /// As the commit the worktree is at has it.
        case committed
        /// In the repository, with changes that are not committed.
        case changed
        /// Not in the repository (yet).
        case untracked

        var words: String {
            switch self {
            case .committed: return "committed"
            case .changed: return "with uncommitted changes"
            case .untracked: return "not committed yet"
            }
        }
    }

    /// Where a spec came from, kept with it.
    struct Source: Equatable {
        /// The file's path in the worktree.
        var relative: String
        var digest: String
        var state: State?
    }

    struct Failure: Error, Equatable { var message: String }

    /// A file larger than this is not a spec.
    static let most = 200_000
    /// What a spec holds (AgentReviewTools): criteria, and the letters of each, of the title and of the text.
    static let mostCriteria = 40

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Reads the file an agent named: a path in the worktree, or from its top. A path that leaves the worktree
    /// (by `..` or through a link) is refused: an agent names files of the work, not of the Mac.
    static func read(_ raw: String, in worktree: URL) -> Result<(relative: String, text: String), Failure> {
        let named = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !named.isEmpty, !named.contains("\0") else { return .failure(Failure(message: "file is the spec's path in the worktree")) }
        let root = worktree.resolvingSymlinksInPath().standardizedFileURL
        let url = (named.hasPrefix("/") ? URL(fileURLWithPath: named) : root.appendingPathComponent(named)).resolvingSymlinksInPath().standardizedFileURL
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard url.path.hasPrefix(prefix) else { return .failure(Failure(message: "\(named) is not in this worktree: a spec's file is one of the repository's own")) }
        let relative = String(url.path.dropFirst(prefix.count))
        guard !relative.hasPrefix(".git/") else { return .failure(Failure(message: "\(named) is git's own, not a spec")) }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return .failure(Failure(message: "there is no file \(relative) in this worktree"))
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        guard size <= most else { return .failure(Failure(message: "\(relative) is \(size / 1000) kB: a spec is a page of Markdown, not more than \(most / 1000) kB")) }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            return .failure(Failure(message: "\(relative) could not be read as text"))
        }
        return .success((relative, text))
    }

    /// How the file stands in git: two questions of the worktree, on the caller's own thread's time.
    static func state(of relative: String, in worktree: URL) async -> State? {
        guard await Git.run(["ls-files", "--error-unmatch", "--", relative], in: worktree) != nil else {
            // Not in the index: new, or the folder is no repository at all (then nothing is said of it).
            return await Git.run(["rev-parse", "--git-dir"], in: worktree) == nil ? nil : .untracked
        }
        guard let status = await Git.run(["status", "--porcelain", "--", relative], in: worktree) else { return nil }
        return status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .committed : .changed
    }

    // MARK: Reading the Markdown

    private static let criteriaWords = ["criteria", "acceptance", "done when", "definition of done"]
    private static let linkWords = ["link", "ticket", "issue", "jira", "source", "story"]

    /// A heading's words (`## Acceptance criteria`), or those of a line that is only bold (`**Acceptance criteria**`)
    /// or ends in a colon and says criteria ("Acceptance criteria:"), as tickets pasted from a tracker have them.
    private static func heading(_ line: String) -> (level: Int, words: String)? {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") {
            let level = t.prefix { $0 == "#" }.count
            let rest = t.dropFirst(level)
            guard level <= 6, rest.isEmpty || rest.first == " " else { return nil }
            return (level, rest.trimmingCharacters(in: CharacterSet(charactersIn: " #")))
        }
        for mark in ["**", "__"] where t.hasPrefix(mark) && t.hasSuffix(mark) && t.count > 4 {
            let inner = String(t.dropFirst(2).dropLast(2))
            if !inner.contains(mark) { return (7, inner.trimmingCharacters(in: CharacterSet(charactersIn: " :"))) }
        }
        if t.hasSuffix(":"), t.count <= 40, !isItem(line), criteriaWords.contains(where: { t.lowercased().contains($0) }) {
            return (7, String(t.dropLast()))
        }
        return nil
    }

    private static func isItem(_ line: String) -> Bool { item(line) != nil }

    /// A list item's indent and words, its marker and any checkbox taken off.
    private static func item(_ line: String) -> (indent: Int, words: String)? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        var t = Substring(line.trimmingCharacters(in: .whitespaces))
        if let f = t.first, "-*+".contains(f), t.dropFirst().first == " " {
            t = t.dropFirst(2)
        } else {
            let digits = t.prefix { $0.isNumber }
            let after = t.dropFirst(digits.count)
            guard !digits.isEmpty, digits.count <= 3, let dot = after.first, ".)".contains(dot), after.dropFirst().first == " " else { return nil }
            t = after.dropFirst(2)
        }
        t = Substring(t.trimmingCharacters(in: .whitespaces))
        for box in ["[ ]", "[x]", "[X]"] where t.hasPrefix(box) { t = Substring(t.dropFirst(3).trimmingCharacters(in: .whitespaces)) }
        return (indent, String(t))
    }

    /// The first web address in a line.
    private static func address(in line: String) -> String? {
        guard let r = line.range(of: #"https?://[^\s<>()\[\]"']+"#, options: .regularExpression) else { return nil }
        return String(line[r]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;"))
    }

    /// "Ticket: https://…", "**Jira:** [HS-12](https://…)": the address, when the line is such a one.
    private static func linkLine(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: CharacterSet(charactersIn: " *_-"))
        guard let colon = t.firstIndex(of: ":") else { return nil }
        let key = t[..<colon].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " *_"))
        guard linkWords.contains(key) else { return nil }
        return address(in: String(t[t.index(after: colon)...]))
    }

    /// The spec a Markdown file says. `name` is the file's, for a file with no heading.
    static func parse(_ markdown: String, name: String) -> Parsed {
        var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var title = "", link: String?
        // Front matter: only its title and its link are read.
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---", let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for l in lines[1..<end] {
                if let found = linkLine(l) { link = link ?? found }
                let parts = l.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, parts[0].lowercased() == "title" { title = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            }
            lines.removeFirst(end + 1)
        }

        var intro: [String] = [], firstSection: [String] = [], criteria: [String] = [], boxes: [String] = []
        // Where the line being read belongs: before any section, in the first one, in the criteria, or elsewhere.
        enum Place { case intro, first, criteria, other }
        var place = Place.intro, sections = 0, itemIndent = 0, fenced = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fenced.toggle(); continue }
            if fenced { continue }
            if let h = heading(line) {
                if h.level == 1, title.isEmpty, sections == 0, intro.allSatisfy({ $0.isEmpty }) { title = h.words; continue }
                if criteriaWords.contains(where: { h.words.lowercased().contains($0) }) { place = .criteria; continue }
                sections += 1
                place = sections == 1 ? .first : .other
                continue
            }
            if let found = linkLine(line) { link = link ?? found; continue }
            if let i = item(line), trimmed.contains("[ ]") || trimmed.contains("[x]") || trimmed.contains("[X]") { boxes.append(i.words) }
            switch place {
            case .intro: intro.append(trimmed)
            case .first: firstSection.append(trimmed)
            case .other: break
            case .criteria:
                if let i = item(line) {
                    // An item further in than the list's own belongs to the one above it.
                    if criteria.isEmpty { itemIndent = i.indent }
                    if i.indent > itemIndent + 1, !criteria.isEmpty { criteria[criteria.count - 1] += " " + i.words } else if !i.words.isEmpty { criteria.append(i.words) }
                } else if !trimmed.isEmpty, !criteria.isEmpty {
                    criteria[criteria.count - 1] += " " + trimmed   // an item's second line
                }
            }
        }
        // No heading says criteria: a list of boxes to tick is one.
        if criteria.isEmpty { criteria = boxes }
        var seen = Set<String>()
        criteria = criteria.map { String($0.trimmingCharacters(in: .whitespaces).prefix(400)) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        let named = criteria.count
        if criteria.count > mostCriteria { criteria = Array(criteria.prefix(mostCriteria)) }

        func paragraph(_ ls: [String]) -> String {
            var out: [String] = []
            for l in ls where !(l.isEmpty && (out.last?.isEmpty ?? true)) { out.append(l) }
            while out.last?.isEmpty == true { out.removeLast() }
            return out.joined(separator: "\n")
        }
        var text = paragraph(intro)
        if text.isEmpty { text = paragraph(firstSection) }
        if title.isEmpty { title = (name as NSString).deletingPathExtension }
        return Parsed(title: String(title.prefix(200)), text: String(text.prefix(1500)), criteria: criteria, link: link, named: named > mostCriteria ? named : 0)
    }
}
