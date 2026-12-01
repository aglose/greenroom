import Foundation

/// One HTTP exchange the app made, as the engine's network inspector reports it (`netwatch`): read from the app's own
/// connection as it passes, so watching changes nothing the app sees.
struct NetEvent {
    /// Its number in the list. The engine counts from its start, and one that starts again behind the same simulator
    /// (an app that restarts its own process) starts again at the first, so `Activity` counts on from the last.
    private(set) var id: Int
    /// The engine's own number for it, and which of the simulator's engines that was (the first is 0).
    let engineID: Int
    fileprivate(set) var engine = 0
    let start: Date
    let ms: Int
    let method: String
    let url: String
    let status: Int
    let reqBytes: Int
    let respBytes: Int
    let type: String?
    let http: String?
    let error: String?
    let mocked: Bool
    /// When Greenroom heard of it: for a connect that timed out, a minute or more after `start` (whose `ms` is 0).
    let received: Date

    var end: Date { start.addingTimeInterval(Double(ms) / 1000) }
    var failed: Bool { status == 0 || status >= 400 || error != nil }

    /// `api.example.com/v2/trips` from `https://api.example.com/v2/trips`.
    var shortURL: String {
        var s = url
        for p in ["https://", "http://", "wss://", "ws://"] where s.hasPrefix(p) { s.removeFirst(p.count) }
        return s
    }

    init?(json: [String: Any], received: Date) {
        guard let id = json["id"] as? Int, let method = json["method"] as? String, let url = json["url"] as? String else { return nil }
        self.id = id
        engineID = id
        self.method = method
        self.url = url
        status = json["status"] as? Int ?? 0
        ms = max(0, json["ms"] as? Int ?? 0)
        reqBytes = json["reqBytes"] as? Int ?? 0
        respBytes = json["respBytes"] as? Int ?? -1
        type = json["type"] as? String
        http = json["http"] as? String
        error = json["error"] as? String
        mocked = json["rule"] != nil || json["patched"] as? Bool == true
        self.received = received
        // `t`: when the request began, in epoch milliseconds. Without one, it ended as it arrived.
        if let t = json["t"] as? Double, t > 0 { start = Date(timeIntervalSince1970: t / 1000) }
        else { start = received.addingTimeInterval(-Double(ms) / 1000) }
    }

    fileprivate mutating func number(after base: Int, engine: Int) {
        id = base + engineID
        self.engine = engine
    }
}

/// What happened in one simulator lately, on one clock: touches, frames drawn, requests and log lines by level. The
/// timeline draws it and the network pane lists its requests. Kept for the last ten minutes.
final class Activity {
    struct LogMark { let time: Date; let level: Character }

    private let lock = NSLock()
    private var _touches: [Date] = []
    private var _frames: [Date] = []
    private var _requests: [NetEvent] = []
    /// The last request, as they arrived, whose headers and bodies the engine was found to have let go (NetworkKept):
    /// those before it are gone too. Counted from the first that ever arrived, as the list drops its oldest.
    private var _gone = 0
    private var _trimmed = 0
    /// Which of the simulator's engines runs, the number its exchanges are counted from, and the last number given.
    private var _engine = 0
    private var _base = 0
    private var _last = 0
    private var _logs: [LogMark] = []
    private static let keep: TimeInterval = 600
    /// Called on the main thread after new requests arrive (the network pane's, while it follows this simulator).
    var onRequests: (() -> Void)?
    /// Posted on the main thread after new requests arrive, with the Activity as its object, for any other listener.
    static let requestsArrived = Notification.Name("GreenroomActivityRequestsArrived")

    var touches: [Date] { lock.withLock { _touches } }
    var frames: [Date] { lock.withLock { _frames } }
    var requests: [NetEvent] { lock.withLock { _requests } }
    var logs: [LogMark] { lock.withLock { _logs } }

    func touched() { lock.withLock { _touches.append(Date()); trim(&_touches) } }

    func frameShown() {
        lock.withLock {
            _frames.append(Date())
            if _frames.count > 80_000 { _frames.removeFirst(_frames.count - 80_000) }
        }
    }

    /// Log output as it is written: each line that starts as android.util.Log's do (`E/Tag: ...`) is marked by level.
    func logged(_ data: Data) {
        let now = Date()
        var marks: [LogMark] = []
        for line in data.split(separator: 10, omittingEmptySubsequences: true) where line.count > 2 {
            let first = line[line.startIndex], second = line[line.startIndex + 1]
            if second == UInt8(ascii: "/"), "VDIWEF".utf8.contains(first) {
                marks.append(LogMark(time: now, level: Character(UnicodeScalar(first))))
            }
        }
        guard !marks.isEmpty else { return }
        lock.withLock { _logs += marks; if _logs.count > 20_000 { _logs.removeFirst(_logs.count - 20_000) } }
    }

    /// `engine`: whose it is (nil: the one that runs). One that the last engine's stream still held when the next
    /// engine had started is left out: its number could be one of the new engine's by now.
    func add(_ event: NetEvent, engine: Int? = nil) {
        lock.withLock {
            if let engine, engine != _engine { return }
            var e = event
            e.number(after: _base, engine: _engine)
            _last = max(_last, e.id)
            _requests.append(e)
            if _requests.count > 2000 {
                _trimmed += _requests.count - 2000
                _requests.removeFirst(_requests.count - 2000)
            }
        }
    }

    /// The engine has ended and another is started behind the same simulator: what is listed stays, with no headers or
    /// bodies behind it, and the next exchanges are counted on from there.
    func engineRestarted() {
        lock.withLock {
            _gone = _trimmed + _requests.count
            _engine += 1
            _base = _last
        }
    }

    /// The exchanges of the engine that runs, whose headers and bodies it can be asked for.
    var current: [NetEvent] { lock.withLock { _requests.filter { $0.engine == _engine } } }

    /// The running engine's own number for a listed exchange; nil when it was an earlier engine's, which is gone.
    func engineID(of id: Int) -> Int? {
        lock.withLock { _requests.last { $0.id == id }.flatMap { $0.engine == _engine ? $0.engineID : nil } }
    }

    /// The engine was found to have let go of this one's headers and bodies, and so of those before it.
    func setGone(_ e: NetEvent) {
        lock.withLock {
            if let at = _requests.lastIndex(where: { $0.id == e.id }) { _gone = max(_gone, _trimmed + at + 1) }
        }
    }

    /// How many of `rows` (some of the requests, as they arrived) are known gone.
    func gone(of rows: [NetEvent]) -> Int {
        lock.withLock {
            let ids = Set(_requests.prefix(max(0, _gone - _trimmed)).map(\.id))
            // One that has left the list since the rows were read counts as not known: it is asked for.
            return rows.prefix { ids.contains($0.id) }.count
        }
    }

    private func trim(_ list: inout [Date]) {
        let cut = Date().addingTimeInterval(-Activity.keep)
        if let first = list.first, first < cut { list.removeAll { $0 < cut } }
    }
}

/// The engine's `netwatch` stream: one JSON line per finished exchange, the recent ones first.
final class NetFeed {
    private let socket: LoopbackSocket

    init?(port: Int, token: String?) {
        guard let s = LoopbackSocket(port: port) else { return nil }
        socket = s
        if let token { guard s.write(line: "auth \(token)"), s.readLine() == "ok" else { s.close(); return nil } }
        guard s.write(line: "netwatch"), s.readLine() == "ok netwatch" else { s.close(); return nil }
    }

    /// `engine`: which of the simulator's engines this reads (Activity).
    func start(into activity: Activity, engine: Int) {
        let t = Thread { [socket] in
            let pending = NSLock()
            var scheduled = false
            while let line = socket.readLine() {
                guard let data = line.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let e = NetEvent(json: json, received: Date()) else { continue }
                activity.add(e, engine: engine)
                // The window hears at most five times a second, however fast a backlog streams in.
                let tell = pending.withLock { () -> Bool in if scheduled { return false }; scheduled = true; return true }
                if tell {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        pending.withLock { scheduled = false }
                        activity.onRequests?()
                        NotificationCenter.default.post(name: Activity.requestsArrived, object: activity)
                    }
                }
            }
        }
        t.name = "greenroom-netwatch"
        t.qualityOfService = .utility
        t.start()
    }

    func close() { socket.close() }
}
