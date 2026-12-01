import Foundation

/// Which of the listed exchanges the engine can still answer `network detail` for (#169). It keeps fewer than Activity
/// keeps rows, and lets the oldest go first, in the order its event stream sent them: that is the order of the rows
/// (an id taken first can be sent second, so ids are not compared). Those that are gone are therefore the first rows,
/// up to one boundary. How many it keeps follows the size of their bodies and is not told, so it is asked.
enum NetworkKept {
    /// What the engine's answer to `network detail ID` says of that exchange. Only its own "no exchange" means gone: a
    /// simulator that has ended, is slow or has its inspector off says nothing of what is kept.
    static func has(_ answer: String, id: Int) -> Bool? {
        if answer.hasPrefix("error: no exchange \(id) ") { return false }
        return answer.hasPrefix("{") ? true : nil
    }

    /// How many of `ids`, oldest first, are known gone: all of those up to and with `known` (the last one found gone
    /// before), and those found now. The oldest of the rest is asked for first, and only when that one has gone too is
    /// the boundary searched: one question where nothing was let go, and at most ten for the 300 rows a list has. An
    /// answer that says neither ends it: what is not known gone is not called gone, and
    /// `settled` is false.
    static func gone(_ ids: [Int], known: Int, has: (Int) -> Bool?) -> (gone: Int, settled: Bool) {
        var gone = known, end = ids.count
        guard gone < end else { return (gone, true) }
        guard let oldest = has(ids[gone]) else { return (gone, false) }
        if oldest { return (gone, true) }
        gone += 1
        while gone < end {
            let middle = (gone + end) / 2
            switch has(ids[middle]) {
            case false?: gone = middle + 1
            case true?: end = middle
            case nil: return (gone, false)
            }
        }
        return (gone, true)
    }

    /// A row of the list.
    static func row(_ e: NetEvent, gone: Bool) -> String {
        var line = "#\(e.id) \(e.method) \(e.status == 0 ? "failed" : String(e.status)) \(e.ms) ms \(AgentTools.bytes(e.respBytes))"
        if e.mocked { line += " mocked" }
        if gone { line += " (dropped)" }
        line += " " + (e.url.count > 300 ? String(e.url.prefix(300)) + "…" : e.url)
        if let err = e.error, !err.isEmpty { line += " | " + err }
        return line
    }

    /// The first lines of an exchange asked for by its id.
    static func head(_ e: NetEvent) -> [String] {
        ["#\(e.id) \(e.method) \(e.url)",
         "status \(e.status == 0 ? "failed" : String(e.status)) in \(e.ms) ms" + (e.http.map { ", \($0)" } ?? "") + (e.mocked ? ", answered by a rule" : "")]
    }

    /// One the engine has let go: what its row has, and that there is no more.
    static func dropped(_ e: NetEvent) -> [String] {
        var lines = head(e)
        if let err = e.error, !err.isEmpty { lines.append("error: \(err)") }
        lines.append("request body \(AgentTools.bytes(max(0, e.reqBytes))), response body "
            + (e.respBytes < 0 ? "of unknown size" : AgentTools.bytes(e.respBytes)) + (e.type.map { " (\($0))" } ?? ""))
        lines.append("dropped: its headers and bodies are gone (the engine keeps only recent exchanges, fewer when their bodies are large, and none from before the app restarted its own process), so there is nothing to read or to look for path and grep in")
        return lines
    }
}
