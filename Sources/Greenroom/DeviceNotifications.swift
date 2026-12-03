import AppKit

/// A notification the app posted, as the engine describes it for a system that draws them (`notifications shell`,
/// apksim 0.80.0's Notifications.java): the texts, whether it can be swiped away, its progress, its actions' titles,
/// whether it pops up as a heads-up (a high-importance channel), and its small icon as a white mask.
///
/// Greenroom runs every engine headless, where the engine's own banner is never seen: before 0.80.0 a notification
/// was only a line in the log and the Device pane's Open notification. Now Greenroom draws them as apksim's own shell
/// does (`apksim os`, native/shell.m): icons in the status bar, a heads-up over the screen, and the shade.
struct DeviceNotification: Equatable {
    let key: String
    let title: String
    let text: String
    let bigText: String?
    let subText: String?
    /// When it says it happened, and when it was posted (ms since 1970): a new post of the same key is a new one.
    let when: Double
    let posted: Double
    let ongoing: Bool
    /// Its accent colour (ARGB), 0 for none.
    let color: Int
    /// 0 to 1, -1 while indeterminate, nil without a bar.
    let progress: Double?
    let actions: [String]
    let headsUp: Bool
    let icon: CGImage?

    /// The key as the engine takes it on a command line: a key holds the notification's tag, which may have spaces.
    var argument: String { "b64:" + Data(key.utf8).base64EncodedString() }

    static func == (a: DeviceNotification, b: DeviceNotification) -> Bool {
        a.key == b.key && a.posted == b.posted && a.title == b.title && a.text == b.text && a.bigText == b.bigText
            && a.subText == b.subText && a.ongoing == b.ongoing && a.progress == b.progress && a.actions == b.actions && a.color == b.color
    }

    /// The answer to `notifications shell`, base64 of a JSON array; nil for one that is not (an older engine's list).
    static func parse(_ answer: String) -> [DeviceNotification]? {
        guard let data = Data(base64Encoded: answer.trimmingCharacters(in: .whitespacesAndNewlines)),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return array.compactMap { o in
            guard let key = o["key"] as? String else { return nil }
            func number(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
            var icon: CGImage?
            if let b64 = o["icon"] as? String, let png = Data(base64Encoded: b64), let rep = NSBitmapImageRep(data: png) { icon = rep.cgImage }
            return DeviceNotification(
                key: key, title: o["title"] as? String ?? "", text: o["text"] as? String ?? "",
                bigText: o["bigText"] as? String, subText: o["subText"] as? String,
                when: number("when") ?? 0, posted: number("posted") ?? 0, ongoing: o["ongoing"] as? Bool ?? false,
                color: (o["color"] as? NSNumber)?.intValue ?? 0, progress: number("progress"),
                actions: o["actions"] as? [String] ?? [], headsUp: o["headsUp"] as? Bool ?? false, icon: icon)
        }
    }
}

extension Simulator {
    /// Posted (main thread) when a simulator's `notifications` change; the object is the simulator, and `headsUp` in
    /// the user info is a new one that pops up over the screen.
    static let notificationsChanged = Notification.Name("GreenroomSimulatorNotificationsChanged")

    /// Asks the engine to say when its notifications change (`[apksim] system: notifications`), once a connection is
    /// open: a new engine (after the app restarted its own process) has to be asked again, and starts with none.
    /// An engine before 0.80.0 answers with its list instead, and says nothing after.
    func watchNotifications() {
        notifications = []
        notificationsKnown = false
        send("notifications watch")
        // What there is now, which is not new: the engine says nothing until it changes (it was told of none).
        readNotifications()
    }

    /// Reads the notifications after the engine said they changed. Each change is one line and one read; a read started
    /// later wins over one whose answer comes after it.
    func readNotifications() {
        notificationsRead += 1
        let mine = notificationsRead
        send("notifications shell") { [weak self] answer in
            // The engine lists them by their ids (seen on 0.80.0): newest first is the shade's order, as a phone's.
            guard let self, self.notificationsRead == mine, let now = DeviceNotification.parse(answer)?.sorted(by: { $0.posted > $1.posted }) else { return }
            let before = self.notifications
            let first = !self.notificationsKnown
            self.notificationsKnown = true
            guard now != before else { return }
            self.notifications = now
            // A new one (a key not seen, or posted again) that asks for attention pops up, newest first, as a phone's
            // does: not those there when Greenroom first looked, nor any while Do Not Disturb is on.
            let seen = Set(before.map { "\($0.key)@\($0.posted)" })
            let popped = first || self.doNotDisturb ? nil : now.first { $0.headsUp && !seen.contains("\($0.key)@\($0.posted)") }
            NotificationCenter.default.post(name: Self.notificationsChanged, object: self, userInfo: popped.map { ["headsUp": $0] })
        }
    }

    /// A notification was tapped: its intent is sent (and one that cancels itself goes), as on a device.
    func openNotification(_ n: DeviceNotification) { send("notifications open \(n.argument)") }
    /// One of its action buttons, from 0.
    func notificationAction(_ n: DeviceNotification, _ index: Int) { send("notifications action \(n.argument) \(index + 1)") }
    /// Swiped away, or Clear all: gone unless ongoing, and its delete intent sent.
    func dismissNotification(_ n: DeviceNotification) { send("notifications dismiss \(n.argument)") }
}

/// The quick settings at the top of the shade, as apksim's shell has them (shell.m `setTile`): Internet (Wi-Fi), mobile
/// data, Bluetooth, airplane mode, dark theme and Do Not Disturb. Each one is the engine's own command for it, so the
/// app hears the change as it would on a device; their state is read from the engine each time the shade opens.
struct QuickSettings: Equatable {
    var wifi = true, data = true, bluetooth = true, airplane = false, dark = false, dnd = false

    enum Tile: String, CaseIterable {
        case wifi, data, bluetooth, airplane, dark, dnd
        var title: String {
            switch self {
            case .wifi: return "Internet"
            case .data: return "Mobile data"
            case .bluetooth: return "Bluetooth"
            case .airplane: return "Airplane mode"
            case .dark: return "Dark theme"
            case .dnd: return "Do Not Disturb"
            }
        }
        var symbol: String {
            switch self {
            case .wifi: return "wifi"
            case .data: return "antenna.radiowaves.left.and.right"
            case .bluetooth: return "dot.radiowaves.left.and.right"
            case .airplane: return "airplane"
            case .dark: return "circle.lefthalf.filled"
            case .dnd: return "moon.fill"
            }
        }
    }

    func isOn(_ t: Tile) -> Bool {
        switch t {
        case .wifi: return wifi
        case .data: return data
        case .bluetooth: return bluetooth
        case .airplane: return airplane
        case .dark: return dark
        case .dnd: return dnd
        }
    }

    /// From the engine's answers to `network wifi` ("wifi on, connected, ...; mobile data off"), `bluetooth` ("on (...)")
    /// and `config` (an app configuration in night mode has " night " in it, as Configuration.toString writes it).
    /// Airplane mode is every radio off.
    static func read(wifi: String, bluetooth: String, config: String, dnd: Bool) -> QuickSettings {
        var q = QuickSettings()
        q.wifi = !wifi.contains("wifi off")
        q.data = !wifi.contains("mobile data off")
        q.bluetooth = bluetooth.hasPrefix("on")
        let app = config.components(separatedBy: " | ").first ?? config
        q.dark = app.contains(" night ") || app.contains(" night}")
        q.airplane = !q.wifi && !q.data && !q.bluetooth
        q.dnd = dnd
        return q
    }
}

extension Simulator {
    /// Reads the quick settings' state from the engine. Off the main thread: three answers are waited for.
    func readQuickSettings(_ done: @escaping (QuickSettings) -> Void) {
        let dnd = doNotDisturb
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let q = QuickSettings.read(wifi: self.sendSync("network wifi", timeout: 3), bluetooth: self.sendSync("bluetooth", timeout: 3),
                                       config: self.sendSync("config", timeout: 3), dnd: dnd)
            DispatchQueue.main.async { done(q) }
        }
    }

    /// Turns a tile on or off, with what it means for the others as the shell does: airplane mode turns every radio
    /// off (and back on when it ends), and a radio turned on ends airplane mode.
    func setTile(_ tile: QuickSettings.Tile, on: Bool, in q: inout QuickSettings) {
        switch tile {
        case .wifi:
            q.wifi = on
            send(on ? "network wifi on" : "network wifi off")
        case .data:
            q.data = on
            send(on ? "network cellular on" : "network cellular off")
        case .bluetooth:
            q.bluetooth = on
            send(on ? "bluetooth on" : "bluetooth off")
        case .airplane:
            for radio in [QuickSettings.Tile.wifi, .data, .bluetooth] { setTile(radio, on: !on, in: &q) }
        case .dark:
            q.dark = on
            send(on ? "appearance dark" : "appearance light")
        case .dnd:
            q.dnd = on
            doNotDisturb = on
        }
        q.airplane = !q.wifi && !q.data && !q.bluetooth
    }
}
