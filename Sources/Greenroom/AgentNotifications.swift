import Foundation

/// `notifications`: what the app has posted, as the system's notification shade has it, and the person's touches on
/// them: open one, tap one of its action buttons, swipe it away, or clear them all. The engine's `notifications`
/// command (apksim's Notifications) answers and does each; `set notification` still opens the last one shown, as the
/// Device pane's button does.
struct PostedNotification: Decodable {
    let key: String
    let title: String
    let text: String
    let bigText: String?
    let subText: String?
    let ongoing: Bool
    /// When it was posted, in milliseconds since 1970.
    let posted: Double?
    /// 0 to 1, or -1 when the bar has no end (indeterminate); nil when it has no bar.
    let progress: Double?
    let actions: [String]
    let headsUp: Bool

    /// The engine's `notifications shell` answer: base64 of a JSON array, newest first here. Each one's small icon is
    /// in it too, as base64 of a PNG: not decoded here, and never answered to an agent.
    static func parse(_ answer: String) -> [PostedNotification]? {
        let b64 = answer.hasPrefix("ok ") ? String(answer.dropFirst(3)) : answer
        guard let data = Data(base64Encoded: b64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let all = try? JSONDecoder().decode([PostedNotification].self, from: data) else { return nil }
        // apksim 0.80.0 answers them in the order of their ids, not of their posting (measured: one posted last with a
        // lower id came second of four), and the shade shows the newest on top. Stable: the same time keeps its order.
        return all.enumerated().sorted { a, b in
            let x = a.element.posted ?? 0, y = b.element.posted ?? 0
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
    }

    /// A key as the engine takes it: a key holds the notification's tag, which may have spaces in it, and a command's
    /// words are split at spaces.
    static func word(_ key: String) -> String { "b64:" + Data(key.utf8).base64EncodedString() }

    /// One line of the listing, numbered from 1.
    func line(_ number: Int) -> String {
        var parts = ["\(number) \(ScreenNode.quote(title))" + (text.isEmpty ? "" : " — " + ScreenNode.quote(text))]
        if let bigText, bigText != text { parts.append("expanded " + ScreenNode.quote(String(bigText.prefix(300)))) }
        if let subText, !subText.isEmpty { parts.append("sub " + ScreenNode.quote(subText)) }
        if let progress { parts.append(progress < 0 ? "progress without an end" : "progress \(Int((progress * 100).rounded()))%") }
        if !actions.isEmpty { parts.append("actions " + actions.enumerated().map { "\($0.offset + 1) \(ScreenNode.quote($0.element))" }.joined(separator: ", ")) }
        if ongoing { parts.append("ongoing (cannot be dismissed)") }
        if headsUp { parts.append("heads-up") }
        parts.append("key " + ScreenNode.quote(key))
        return parts.joined(separator: " | ")
    }
}

extension AgentTools {
    static let notificationsTool: (name: String, description: String, schema: [String: Any]) = (
        "notifications", "The notifications the app has posted, newest first, as the notification shade shows them: title, text, progress, "
            + "action buttons, whether ongoing or heads-up, and each one's key. With open, action, dismiss or clear it does what the person's touch "
            + "on the shade does and answers what changed on screen. An app that targets Android 13 or later posts none without POST_NOTIFICATIONS "
            + "(set permission grant android.permission.POST_NOTIFICATIONS).",
        acting(["open": ["type": "string", "description": "tap a notification, as in the shade: its key, its number in the list (\"1\" is the newest), or last (the last one shown as a heads-up)"],
                "action": ["type": "integer", "description": "with key: tap its action button of this number (1 is the first)"],
                "key": ["type": "string", "description": "with action: the notification's key, or its number in the list"],
                "dismiss": ["type": "string", "description": "swipe a notification away: its key, or its number in the list. An ongoing one cannot be"],
                "clear": ["type": "boolean", "description": "remove them all, ongoing ones too, as the app's own cancelAll does"]]))

    /// What a call asks for. Checked before anything is sent, and before a sequence's first step runs.
    enum NotificationRequest {
        case list
        case open(String)
        case action(String, Int)
        case dismiss(String)
        case clear
    }

    static func notificationRequest(_ args: [String: Any]) throws -> NotificationRequest {
        func given(_ key: String) -> Any? { args[key].flatMap { $0 is NSNull ? nil : $0 } }
        /// A JSON number: one from JSONSerialization is an NSNumber, which `is Bool` says yes to, 1 and all.
        func number(_ v: Any) -> Int? {
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            return v as? Int
        }
        /// A key or a number, as text: a number may come as one.
        func which(_ key: String) throws -> String? {
            guard let v = given(key) else { return nil }
            if let n = number(v) { return String(n) }
            guard let s = v as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty else { throw Failure(message: "\(key) is a notification's key, or its number in the list") }
            return s
        }
        let open = try which("open"), dismiss = try which("dismiss"), key = try which("key")
        let action = given("action"), clear = given("clear") as? Bool == true
        let asked = [open != nil, action != nil, dismiss != nil, clear].filter { $0 }.count
        guard asked <= 1 else { throw Failure(message: "notifications does one of open, action, dismiss or clear in a call") }
        if let open { return .open(open) }
        if let dismiss { return .dismiss(dismiss) }
        if clear { return .clear }
        if let action {
            guard let n = number(action), n >= 1 else { throw Failure(message: "action is an action button's number, 1 for the first") }
            guard let key else { throw Failure(message: "action goes with key: the notification's key, or its number in the list") }
            return .action(key, n)
        }
        if key != nil { throw Failure(message: "key goes with action: the number of the action button to tap") }
        return .list
    }

    func notificationsCall(_ args: [String: Any]) throws -> String {
        let s = try sim(args), size = try listing(args)
        let request = try AgentTools.notificationRequest(args)
        let posted = try notifications(s)
        /// The notification a key or a number names, from what the engine answered just now.
        func find(_ which: String) throws -> PostedNotification {
            if let n = posted.first(where: { $0.key == which }) { return n }
            if let i = Int(which), i >= 1, i <= posted.count { return posted[i - 1] }
            throw Failure(message: posted.isEmpty ? "the app has no notifications" + noneWhy : "no notification \(ScreenNode.quote(which)): there are \(posted.count), 1 to \(posted.count) (notifications lists them with their keys)")
        }
        switch request {
        case .list:
            guard !posted.isEmpty else { return "\(id(s)) no notifications" + noneWhy }
            return (["\(id(s)) \(posted.count) notification\(posted.count == 1 ? "" : "s"), newest first"] + posted.enumerated().map { $0.element.line($0.offset + 1) }).joined(separator: "\n")
        case .open(let which):
            let before = activity(s)
            // last is the engine's own word: the last one shown as a heads-up, which the list does not say.
            let target = which == "last" ? nil : try find(which)
            let said = try command(s, "notifications open " + (target.map { PostedNotification.word($0.key) } ?? "last"))
            if said == "no such notification" || said == "no notification" { throw Failure(message: "no notification has been shown yet" + noneWhy) }
            let head = said.hasPrefix("opened: ") ? "opened \(ScreenNode.quote(String(said.dropFirst(8))))"
                : said.hasPrefix("the notification has no action: ") ? "\(ScreenNode.quote(target?.title ?? String(said.dropFirst(32)))) has nothing to open: the app gave it no intent"
                : said
            return answer(s, head: head, before: before, size: size)
        case .action(let which, let number):
            let n = try find(which)
            guard number <= n.actions.count else {
                throw Failure(message: "\(ScreenNode.quote(n.title)) has " + (n.actions.isEmpty ? "no action buttons" : "\(n.actions.count) action button\(n.actions.count == 1 ? "" : "s"): " + n.actions.enumerated().map { "\($0.offset + 1) \(ScreenNode.quote($0.element))" }.joined(separator: ", ")))
            }
            let before = activity(s)
            let said = try command(s, "notifications action \(PostedNotification.word(n.key)) \(number)")
            guard said == "ok" else { throw Failure(message: "\(ScreenNode.quote(n.actions[number - 1])) of \(ScreenNode.quote(n.title)): " + (said == "its intent was cancelled" ? "the app had cancelled its intent" : said)) }
            return answer(s, head: "tapped \(ScreenNode.quote(n.actions[number - 1])) on \(ScreenNode.quote(n.title))", before: before, size: size)
        case .dismiss(let which):
            let n = try find(which)
            let before = activity(s)
            let said = try command(s, "notifications dismiss " + PostedNotification.word(n.key))
            if said == "ongoing" { throw Failure(message: "\(ScreenNode.quote(n.title)) is ongoing and cannot be dismissed: the person cannot swipe it away either. The app removes it, or clear does") }
            guard said == "ok" else { throw Failure(message: "dismiss: " + said) }
            return answer(s, head: "dismissed \(ScreenNode.quote(n.title))", before: before, size: size)
        case .clear:
            let before = activity(s)
            let said = try command(s, "notifications clear")
            guard said == "ok" else { throw Failure(message: "clear: " + said) }
            return answer(s, head: "cleared \(posted.count) notification\(posted.count == 1 ? "" : "s")", before: before, size: size)
        }
    }

    /// Why there may be none: the engine lists none for an app that may not post them, and cannot say which it was.
    private var noneWhy: String {
        " (an app that targets Android 13 or later needs POST_NOTIFICATIONS: set permission grant android.permission.POST_NOTIFICATIONS)"
    }

    func notifications(_ s: Simulator) throws -> [PostedNotification] {
        let answer = try command(s, "notifications shell")
        guard let posted = PostedNotification.parse(answer) else {
            throw Failure(message: "notifications: the engine answered " + ScreenNode.quote(String(answer.prefix(120))) + ": it lists them from apksim 0.80.0 on")
        }
        return posted
    }
}
