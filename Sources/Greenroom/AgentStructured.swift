import Foundation

/// What a tool found as data (MCP `structuredContent`), beside the text it answers, for the tools an agent most often
/// acts on: `check`, `network`, `tests`, `changes` and `perf`. An agent decides from fields, not from parsing a line,
/// and the fields are what the criterion proofs are ticked from, so the two cannot disagree. Each is declared in the
/// tool's `outputSchema`; every answer of one of these tools that is not an error carries them.
extension AgentTools {
    private static let structuredKey = "greenroom.structured"

    /// Called by a tool as it answers: kept for its call (on the call's own thread) until the answer is sent.
    static func give(_ data: [String: Any]) { Thread.current.threadDictionary[structuredKey] = data }

    /// What the call's tool gave, taken: nil when it gave nothing.
    static func takeStructured() -> [String: Any]? {
        defer { Thread.current.threadDictionary[structuredKey] = nil }
        return Thread.current.threadDictionary[structuredKey] as? [String: Any]
    }

    // MARK: What the person said, handed over by this call

    private static let handedKey = "greenroom.handed"

    /// What a call handed over of the person's words (WorkStore.deliver), so it can be put back if its answer never
    /// leaves (AgentServer). Called on the call's own thread.
    static func handed(_ worktree: String, _ given: (answer: Work.Review?, comments: [Work.Comment])) {
        var list = Thread.current.threadDictionary[handedKey] as? [(String, (answer: Work.Review?, comments: [Work.Comment]))] ?? []
        list.append((worktree, given))
        Thread.current.threadDictionary[handedKey] = list
    }

    static func takeHanded() -> [(String, (answer: Work.Review?, comments: [Work.Comment]))] {
        defer { Thread.current.threadDictionary[handedKey] = nil }
        return Thread.current.threadDictionary[handedKey] as? [(String, (answer: Work.Review?, comments: [Work.Comment]))] ?? []
    }

    private static let string: [String: Any] = ["type": "string"]
    private static let integer: [String: Any] = ["type": "integer"]
    private static let number: [String: Any] = ["type": "number"]
    private static let boolean: [String: Any] = ["type": "boolean"]
    private static func list(_ item: [String: Any]) -> [String: Any] { ["type": "array", "items": item] }
    private static func object(_ properties: [String: Any]) -> [String: Any] { ["type": "object", "properties": properties] }

    /// Each tool's `outputSchema`. Fields are left out when they do not apply, so none is required.
    static let outputSchemas: [String: [String: Any]] = [
        "check": object([
            "passed": boolean, "sim": string, "word": boolean,
            "missing": list(string), "present": list(string), "gone_when_settled": list(string), "properties_failed": list(string),
        ]),
        "network": object([
            "sim": string, "total": integer, "matched": integer,
            "requests": list(object(["id": integer, "method": string, "status": integer, "ms": integer, "bytes": integer,
                                     "url": string, "failed": boolean, "mocked": boolean])),
        ]),
        "tests": object([
            "state": string, "passed": integer, "failed": integer, "ignored": integer, "done": integer, "expected": integer,
            "failures": list(string),
        ]),
        "changes": object([
            "compared": boolean, "new": integer, "changed": integer, "gone": integer, "same": integer, "unreached": integer,
            "identical": boolean, "head_crashed": boolean,
            "screens": list(object(["id": string, "title": string, "status": string])),
        ]),
        "perf": object([
            "sim": string, "fps": number, "p50_ms": number, "p95_ms": number, "heap_mb": number, "footprint_mb": number,
            "cpu_percent": number,
        ]),
    ]

    /// A request as data.
    static func structured(_ e: NetEvent) -> [String: Any] {
        ["id": e.id, "method": e.method, "status": e.status, "ms": e.ms, "bytes": e.respBytes, "url": e.url, "failed": e.failed, "mocked": e.mocked]
    }

    /// A comparison as data (nil: none was made, a base was offered instead).
    static func structured(_ set: ChangeSet?) -> [String: Any] {
        guard let set else { return ["compared": false] }
        let n = set.summary
        return ["compared": true, "new": n.new, "changed": n.changed, "gone": n.gone, "same": n.same, "unreached": set.unreached,
                "identical": set.identical, "head_crashed": set.headCrashed,
                "screens": set.screens.filter { $0.status != .same }.map { ["id": $0.id, "title": $0.title, "status": $0.status.rawValue] }]
    }
}
