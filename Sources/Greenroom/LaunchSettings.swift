import AppKit

/// A repository's own simulator launch (Workspace.skin, Workspace.launchOptions): a stored device skin and any further
/// apksim options, added to every simulator Greenroom starts for that repository (main's row, its sessions, its pull
/// requests, and an agent's launch). Set before the first launch (the sheet shown when a repository is added) or later
/// in Settings > Build Recipes and the repository's + menu.
enum LaunchSettings {
    /// One stored skin, as `apksim skin list --json` gives it.
    struct Skin: Decodable, Equatable {
        let name: String
        var title: String?
        var device: String?
        var kind: String?
        var origin: String?
        var label: String { title.map { "\($0) (\(name))" } ?? name }
    }

    /// Options Greenroom sets on every launch itself, with how many values each takes: dropped from a person's own,
    /// since the simulator would not show in Greenroom (or would hold another session's data) with them changed.
    static let reserved: [String: Int] = [
        "--headless": 0, "--window": 1, "--control": 1, "--control-token-file": 1, "--data-slots": 1, "--instrument": 1,
        // A device's own: which apps share it (SharedDevice). `--no-activity` is not: an app with no launcher activity
        // is started alone with it, as the engine says when it refuses one without it.
        "--peer": 1,
    ]

    // MARK: Moving shared data

    /// The engine's option for APKs with a 4 KB-aligned native library whose writable data shares a 16 KB page with its
    /// code (Flipper's libevent, for one): it moves the data so macOS can map the library. Experimental in the engine,
    /// so it is only added once an app has crashed for want of it (Workbench.retryMovingSharedData).
    static let moveSharedData = "--move-shared-data"
    private static let moveSharedDataKey = "MoveSharedDataAPKs"

    /// Whether a loose APK (one no repository launches) crashed for want of `--move-shared-data` before.
    static func movesSharedData(_ apk: URL) -> Bool {
        (UserDefaults.standard.stringArray(forKey: moveSharedDataKey) ?? []).contains(apk.resolvingSymlinksInPath().path)
    }

    /// Remembers that a loose APK needs `--move-shared-data`, for its later launches.
    static func rememberMovesSharedData(_ apk: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: moveSharedDataKey) ?? []
        let path = apk.resolvingSymlinksInPath().path
        guard !paths.contains(path) else { return }
        paths.append(path)
        UserDefaults.standard.set(Array(paths.suffix(200)), forKey: moveSharedDataKey)
    }

    // MARK: Sound

    private static let startsMutedKey = "simulatorsStartMuted"

    /// Whether simulators start muted (off until the person turns it on). One whose launch names `--audio` itself starts
    /// as that says. Walks, replays and test runs are not simulators in this sense: the engine starts theirs.
    static var startsMuted: Bool {
        get { CheckedDefault.bool(startsMutedKey) }
        set { CheckedDefault.set(newValue, startsMutedKey) }
    }

    /// The last `--audio` of `words` (the engine takes the last of a repeated option).
    static func audio(in words: [String]) -> String? {
        guard let i = words.lastIndex(of: "--audio"), i + 1 < words.count else { return nil }
        return words[i + 1]
    }

    /// `words` with `--audio mute`, unless they name their sound.
    static func muted(_ words: [String]) -> [String] { audio(in: words) == nil ? words + ["--audio", "mute"] : words }

    /// `words` for a restart of a simulator whose sound is `now`: muted or unmuted since it started, it stays that way
    /// (a session's simulator restarts at each new build, and a person who muted it would hear it again), and one that
    /// ran before `startsMuted` was changed is not changed by that. Otherwise `words` as they are.
    static func keeping(_ now: Simulator.Audio?, in words: [String], startsMuted: Bool = startsMuted) -> [String] {
        guard let now, now != .off, (audio(in: words) ?? (startsMuted ? "mute" : "on")) != now.rawValue else { return words }
        return without(["--audio"], words) + ["--audio", now.rawValue]
    }

    // MARK: Options

    /// Splits a line as a shell would into words: spaces separate, single and double quotes group, a backslash
    /// escapes the next character. Nothing is expanded.
    static func tokens(_ line: String) -> [String] {
        var words: [String] = []
        var word = ""
        var inWord = false
        var quote: Character?
        var escaped = false
        for ch in line {
            if escaped { word.append(ch); escaped = false; inWord = true; continue }
            if ch == "\\" && quote != "'" { escaped = true; inWord = true; continue }
            if let q = quote {
                if ch == q { quote = nil } else { word.append(ch) }
                continue
            }
            if ch == "'" || ch == "\"" { quote = ch; inWord = true; continue }
            if ch.isWhitespace {
                if inWord { words.append(word); word = ""; inWord = false }
                continue
            }
            word.append(ch); inWord = true
        }
        if inWord { words.append(word) }
        return words
    }

    /// The person's options without the reserved ones (and their values), and what was dropped. A token that is an
    /// APK path is dropped too: the build is what runs.
    static func sanitized(_ words: [String]) -> (kept: [String], dropped: [String]) {
        var kept: [String] = []
        var dropped: [String] = []
        var i = 0
        while i < words.count {
            let w = words[i]
            let flag = w.split(separator: "=", maxSplits: 1).first.map(String.init) ?? w
            if let n = reserved[flag] {
                let takes = w.contains("=") ? 0 : n
                dropped.append(([w] + words.dropFirst(i + 1).prefix(takes)).joined(separator: " "))
                i += 1 + takes
                continue
            }
            if !w.hasPrefix("-"), w.lowercased().hasSuffix(".apk"), !(kept.last.map { $0.hasPrefix("-") && !$0.contains("=") } ?? false) {
                dropped.append(w); i += 1; continue
            }
            kept.append(w); i += 1
        }
        return (kept, dropped)
    }

    /// What `ws` adds to a launch: `--skin NAME` (with its device, so the rest of Greenroom knows the device's kind,
    /// unless the person's own options name one), then the person's own options. Placed before a caller's own options,
    /// so an agent's `device` or a matrix cell still wins.
    static func options(for ws: Workspace?) -> [String] {
        guard let ws else { return [] }
        let own = sanitized(tokens(ws.launchOptions)).kept
        var out: [String] = []
        let skin = ws.skin.trimmingCharacters(in: .whitespaces)
        if !skin.isEmpty, !own.contains("--skin") {
            out += ["--skin", skin]
            if !own.contains("--device"), let d = cachedSkins.first(where: { $0.name == skin })?.device, !d.isEmpty {
                out += ["--device", d]
            }
        }
        return out + own
    }

    /// The options of the launch profile `ws` names as its default, and why it has none when the named one cannot be read.
    static func defaultProfile(of ws: Workspace?) -> (words: [String], problem: String?) {
        guard let name = ws?.launchProfile, !name.isEmpty else { return ([], nil) }
        do {
            guard let words = try LaunchProfiles.all()[name] else { return ([], "\(name) is not saved any more") }
            return (LaunchProfiles.sanitized(words).kept, nil)
        } catch { return ([], (error as? LaunchProfiles.Problem)?.message ?? error.localizedDescription) }
    }

    /// What `ws` adds to the launch of a simulator: its own skin and options, then its default profile's. A walk and
    /// Changes' comparison have no profile (`walkOptions`): naming one must not change which maps a map is compared with.
    static func launchOptions(for ws: Workspace?) -> [String] {
        var words = defaultProfile(of: ws).words
        if let skin = DevHooks.value("--skin", in: words), DevHooks.value("--device", in: words) == nil,
           let d = cachedSkins.first(where: { $0.name == skin })?.device, !d.isEmpty { words += ["--device", d] }   // as `options` adds its skin's
        return layered(options(for: ws), words)
    }

    /// What `ws` adds to a walk's launches and a comparison's: the same, less `--appearance` (a walk captures the
    /// appearances its matrix names, a change tour is light).
    static func walkOptions(for ws: Workspace?) -> [String] { withoutAppearance(options(for: ws)) }

    /// The part of a map's profile (MapProfile.launch) that says how its walk launched, nil when plainly. Made from
    /// the stored settings alone (not the skin's resolved device), so it stays the same from one walk to the next.
    static func walkKey(for ws: Workspace?) -> String? {
        guard let ws else { return nil }
        let skin = ws.skin.trimmingCharacters(in: .whitespaces)
        let words = (skin.isEmpty ? [] : ["--skin", skin]) + withoutAppearance(sanitized(tokens(ws.launchOptions)).kept)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    private static func withoutAppearance(_ words: [String]) -> [String] { without(["--appearance"], words) }

    /// `words` less each of `flags` and its one value.
    private static func without(_ flags: Set<String>, _ words: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < words.count {
            if flags.contains(words[i]) { i += 2; continue }
            if let eq = words[i].firstIndex(of: "="), flags.contains(String(words[i][..<eq])) { i += 1; continue }
            out.append(words[i]); i += 1
        }
        return out
    }

    /// `base` with `over` after it. The engine takes the last of a repeated option; the ones a launch also names by
    /// argument (and Greenroom reads back, the device above all) are left out of `base` when `over` has them. A skin of `over`'s brings its own device: one that went with `base`'s skin goes too.
    static func layered(_ base: [String], _ over: [String]) -> [String] {
        var gone = Set(["--device", "--skin", "--appearance", "--locale", "--font-scale", "--debug", "--adb"]).intersection(over)
        if gone.contains("--skin"), base.contains("--skin") { gone.insert("--device") }
        return without(gone, base) + over
    }

    /// Words as one line `tokens` splits into the same words.
    static func line(_ words: [String]) -> String {
        words.map { w in
            w.range(of: "\\A[A-Za-z0-9_@%+=:,./-]+\\z", options: .regularExpression) != nil ? w : "'" + w.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    // MARK: Skins

    /// Posted on the main thread whenever the list of stored skins changes.
    static let skinsChanged = Notification.Name("GreenroomSkinsChanged")
    /// The skins listed last (empty until `loadSkins` has run once).
    private(set) static var cachedSkins: [Skin] = []

    /// Parameters for creating and saving a new device skin from a frame image.
    struct SkinSpec {
        var name: String
        var frame: URL
        var screen: String?          // "X,Y,W,H" or "auto"
        var cornerRadius: Int?
        var device: String?          // NAME or WxH@D
        var kind: String?            // phone | tablet | watch | foldable | desktop | tv
        var title: String?
        var cutout: String?          // hole:X,Y,R
        var mask: URL?
        var frameLand: URL?
    }

    static func isSkinName(_ name: String) -> Bool {
        name.range(of: "^[a-z0-9][a-z0-9-]{0,63}$", options: .regularExpression) != nil
    }

    /// Lists the engine's stored skins (its built-in ones and any added to Greenroom's engine state), off the main
    /// thread; `done` gets them on the main thread.
    static func loadSkins(_ done: (([Skin]) -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let (status, out) = runSkin(["list", "--json"])
            let skins = status == 0 ? ((try? JSONDecoder().decode([Skin].self, from: Data(out.utf8))) ?? []) : []
            DispatchQueue.main.async {
                if status == 0 {
                    let changed = cachedSkins != skins
                    cachedSkins = skins
                    if changed { NotificationCenter.default.post(name: skinsChanged, object: nil) }
                }
                done?(status == 0 ? skins : cachedSkins)
            }
        }
    }

    /// Synchronously reloads the stored skins list (never on the main thread).
    static func loadSkinsSync() -> [Skin] {
        precondition(!Thread.isMainThread)
        let (status, out) = runSkin(["list", "--json"])
        let skins = status == 0 ? ((try? JSONDecoder().decode([Skin].self, from: Data(out.utf8))) ?? []) : []
        return DispatchQueue.main.sync {
            if status == 0 {
                let changed = cachedSkins != skins
                cachedSkins = skins
                if changed { NotificationCenter.default.post(name: skinsChanged, object: nil) }
                return skins
            }
            return cachedSkins
        }
    }

    /// Creates and saves a skin from a local frame PNG and geometry (never on the main thread). Returns nil on success
    /// or the engine's error message.
    static func saveSkinSync(_ spec: SkinSpec) -> String? {
        precondition(!Thread.isMainThread)
        guard isSkinName(spec.name) else { return "skin name must be 1 to 64 of a-z, 0-9 and - (not starting with -)" }
        guard FileManager.default.fileExists(atPath: spec.frame.path) else { return "frame image not found: \(spec.frame.path)" }
        var args = ["add", spec.name, "--frame", spec.frame.path]
        if let screen = spec.screen, !screen.isEmpty { args += ["--screen", screen] }
        if let r = spec.cornerRadius { args += ["--corner-radius", "\(r)"] }
        if let d = spec.device, !d.isEmpty { args += ["--device", d] }
        if let k = spec.kind, !k.isEmpty { args += ["--kind", k] }
        if let t = spec.title, !t.isEmpty { args += ["--title", t] }
        if let c = spec.cutout, !c.isEmpty { args += ["--cutout", c] }
        if let m = spec.mask {
            guard FileManager.default.fileExists(atPath: m.path) else { return "mask image not found: \(m.path)" }
            args += ["--mask", m.path]
        }
        if let fl = spec.frameLand {
            guard FileManager.default.fileExists(atPath: fl.path) else { return "landscape frame image not found: \(fl.path)" }
            args += ["--frame-land", fl.path]
        }
        args.append("--force")
        let (status, out) = runSkin(args)
        if status == 0 { _ = loadSkinsSync(); return nil }
        return trimSkinError(out)
    }

    /// Adds a skin from a local folder (skin.json and images) or zip (never on the main thread). Returns nil on success
    /// or the engine's error message.
    static func addSkinSync(from url: URL) -> String? {
        precondition(!Thread.isMainThread)
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            return "skin source must be an existing local folder or zip file: \(url.path)"
        }
        let (status, out) = runSkin(["add", "--from", url.path, "--force"])
        if status == 0 { _ = loadSkinsSync(); return nil }
        return trimSkinError(out)
    }

    /// Removes a stored skin by name (never on the main thread). Returns nil on success or the engine's error message.
    static func removeSkinSync(name: String) -> String? {
        precondition(!Thread.isMainThread)
        guard isSkinName(name) else { return "skin name must be 1 to 64 of a-z, 0-9 and - (not starting with -)" }
        let (status, out) = runSkin(["remove", name])
        if status == 0 { _ = loadSkinsSync(); return nil }
        return trimSkinError(out)
    }

    private static func trimSkinError(_ out: String) -> String {
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "the engine could not save the skin" : trimmed.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n")
    }

    /// Adds a skin from a folder (skin.json and its images) or a zip of one, replacing one of the same name. `done`
    /// gets nil, or what the engine said went wrong, on the main thread.
    static func addSkin(from url: URL, _ done: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let (status, out) = runSkin(["add", "--from", url.path, "--force"])
            DispatchQueue.main.async {
                if status == 0 { loadSkins { _ in done(nil) } }
                else { done(out.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n")) }
            }
        }
    }

    /// Asks for a skin folder or zip and adds it; `done` gets the new skin's name (the folder's or zip's), or nil.
    static func chooseAndAddSkin(for window: NSWindow?, _ done: @escaping (String?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip, .folder]
        panel.message = "Choose a skin: a folder with skin.json and its frame image, or a zip of one (apksim docs/skins.md)."
        panel.prompt = "Add Skin"
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { done(nil); return }
            addSkin(from: url) { problem in
                if let problem {
                    let alert = NSAlert()
                    alert.messageText = "\(url.lastPathComponent) could not be added as a skin"
                    alert.informativeText = problem
                    alert.runModal()
                    done(nil)
                    return
                }
                // The engine names the skin from its skin.json; the newest match by folder name is the best guess.
                let base = url.deletingPathExtension().lastPathComponent.lowercased()
                done(cachedSkins.first(where: { $0.name == base })?.name)
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handle) } else { handle(panel.runModal()) }
    }

    private static func runSkin(_ args: [String]) -> (Int32, String) {
        let engine = Engine.shared
        // On the main thread, as every other call of it is (Engine.prepare): this runs off it, and two at once on an
        // empty state folder both copy the bundled app, the second failing on the first's file.
        guard DispatchQueue.main.sync(execute: { (try? engine.prepare()) != nil }) else { return (-1, "The simulator engine is missing.") }
        let p = Process()
        p.executableURL = engine.launcher
        p.arguments = ["skin"] + args
        var env = ProcessInfo.processInfo.environment
        env["APKSIM_HOME"] = engine.engineState.path
        p.environment = env
        p.currentDirectoryURL = engine.engineState
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, "The simulator engine could not be started.") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// The sheet that sets a repository's skin and launch options: shown when a repository is first added (before its
/// first simulator starts) and from its + menu.
final class LaunchSettingsSheet: NSObject {
    private let alert = NSAlert()
    private let skinPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let optionsField = NSTextField(frame: .zero)
    private let note = NSTextField(wrappingLabelWithString: "")
    private weak var window: NSWindow?
    private var keepAlive: LaunchSettingsSheet?

    /// Shows the sheet for `ws` on `window`; `save` gets the chosen skin ("" for none) and options line.
    /// `finished` runs after either button, once `save` (Save only) has.
    static func present(for ws: Workspace, firstTime: Bool, on window: NSWindow, save: @escaping (_ skin: String, _ options: String) -> Void,
                        finished: (() -> Void)? = nil) {
        let sheet = LaunchSettingsSheet()
        sheet.window = window
        sheet.keepAlive = sheet
        sheet.run(ws, firstTime: firstTime, save: save, finished: finished)
    }

    private func run(_ ws: Workspace, firstTime: Bool, save: @escaping (String, String) -> Void, finished: (() -> Void)?) {
        let name = ws.root.lastPathComponent
        alert.messageText = firstTime ? "How should \(name) launch?" : "Launch Options for \(name)"
        alert.informativeText = firstTime
            ? "Pick a device skin and any extra apksim options before \(name)'s first simulator starts. You can change them later from its + menu or in Settings."
            : "Used by every simulator Greenroom starts for \(name): main, its sessions and pull requests. A running simulator takes them when it next launches."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: firstTime ? "Use Defaults" : "Cancel")

        skinPopup.target = self
        skinPopup.action = #selector(skinPicked)
        fillSkins(LaunchSettings.cachedSkins, selected: ws.skin)
        LaunchSettings.loadSkins { [weak self] skins in self?.fillSkins(skins, selected: self?.selectedSkin ?? ws.skin) }

        optionsField.stringValue = ws.launchOptions
        optionsField.placeholderString = "e.g. --appearance dark --locale de-DE --move-shared-data"
        optionsField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        optionsField.target = self
        optionsField.action = #selector(optionsEdited)
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.stringValue = Self.help
        note.preferredMaxLayoutWidth = 380

        let skinLabel = NSTextField(labelWithString: "Skin")
        let optionsLabel = NSTextField(labelWithString: "apksim options")
        for l in [skinLabel, optionsLabel] { l.font = .systemFont(ofSize: 11, weight: .medium); l.textColor = .secondaryLabelColor }
        let stack = NSStackView(views: [skinLabel, skinPopup, optionsLabel, optionsField, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(12, after: skinPopup)
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: 150)
        for v in [skinPopup, optionsField, note] { v.widthAnchor.constraint(equalToConstant: 380).isActive = true }
        alert.accessoryView = stack
        alert.window.initialFirstResponder = skinPopup

        guard let window else { keepAlive = nil; finished?(); return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { finished?(); return }
            defer { self.keepAlive = nil; finished?() }
            guard response == .alertFirstButtonReturn else { return }
            save(self.selectedSkin, self.optionsField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static let help = "Greenroom keeps --headless, --control, --window and --data-slots to itself; anything else apksim takes (--device, --appearance, --locale, --network-profile, --move-shared-data, --jvm…) is passed on."
    private static let addTag = "__add__"

    private var selectedSkin: String {
        let v = skinPopup.selectedItem?.representedObject as? String ?? ""
        return v == Self.addTag ? "" : v
    }

    private func fillSkins(_ skins: [LaunchSettings.Skin], selected: String) {
        skinPopup.removeAllItems()
        skinPopup.addItem(withTitle: "None (plain screen)")
        skinPopup.lastItem?.representedObject = ""
        var names = skins.map(\.name)
        for s in skins {
            skinPopup.addItem(withTitle: s.label)
            skinPopup.lastItem?.representedObject = s.name
        }
        if !selected.isEmpty, !names.contains(selected) {   // stored, but the engine does not list it (yet)
            skinPopup.addItem(withTitle: "\(selected) (not found)")
            skinPopup.lastItem?.representedObject = selected
            names.append(selected)
        }
        skinPopup.menu?.addItem(.separator())
        skinPopup.addItem(withTitle: "Add Skin from Folder or Zip…")
        skinPopup.lastItem?.representedObject = Self.addTag
        skinPopup.selectItem(at: max(0, skinPopup.indexOfItem(withRepresentedObject: selected)))
    }

    @objc private func skinPicked() {
        guard skinPopup.selectedItem?.representedObject as? String == Self.addTag else { return }
        skinPopup.selectItem(at: 0)
        LaunchSettings.chooseAndAddSkin(for: nil) { [weak self] name in
            guard let self else { return }
            self.fillSkins(LaunchSettings.cachedSkins, selected: name ?? "")
        }
    }

    @objc private func optionsEdited() {
        let dropped = LaunchSettings.sanitized(LaunchSettings.tokens(optionsField.stringValue)).dropped
        note.stringValue = dropped.isEmpty ? Self.help : "Left out (Greenroom sets these itself): " + dropped.joined(separator: ", ")
        note.textColor = dropped.isEmpty ? .secondaryLabelColor : .systemOrange
    }
}
