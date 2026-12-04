import Compression
import CryptoKit
import Foundation

/// App data an agent saved under a name (`checkpoint save`), to start later simulators on (`launch` with `data`): sign
/// in once, then launch that state again and again, also with another build of the app.
///
/// - Kept in `checkpoints/<package>/<name>` of Greenroom's state folder (only the user can read it): `data` is the app's
///   data slot, `device` what the engine keeps of the device beside it (/sdcard, Settings values and the ANDROID_ID among
///   them), and `checkpoint.json` who it is of. Never swept; `limit` and `limitPerApp` bound them, and nothing but
///   `delete` removes one.
/// - It is copied with its simulator stopped, under the engine's own lock on the slot, into a hidden folder that is then
///   renamed: a checkpoint is whole or not there.
/// - A launch runs on a clone of it, in a throwaway slot (DeviceData.clonePrefix). The checkpoint, the session's slot and
///   the device's are never written.
/// - The owner's kept sign-ins (SignIns: `gsi…`, and `gsn…` while one is made) are never saved from. A session's data that
///   was started from one is the session's, and is saved as any other.
enum Checkpoints {
    struct Record: Codable {
        var name: String
        var package: String
        var date: Date
        /// The file name of the APK it was saved from.
        var apk: String
        /// Who signed that APK (APKIdentity.signers; none when it cannot tell).
        var signers: [String]
        /// The simulator's `--biometrics` value: data kept behind biometrics opens only with it.
        var biometrics: String?
        /// The serial number its app was told (none in one saved before this was kept): launches report it too, as an app
        /// or its server can know the device by it. The engine keeps the rest of what tells devices apart in `device`.
        var serial: String?
    }
    struct Problem: Error { let message: String; init(_ m: String) { message = m } }

    static let limitPerApp = 10, limit = 40
    static var root: URL { Engine.shared.state.appendingPathComponent("checkpoints", isDirectory: true) }
    private static var slots: URL { Engine.shared.engineState.appendingPathComponent("cache/data", isDirectory: true) }
    /// One change of the store (or copy out of it) at a time.
    private static let lock = NSLock()

    /// A name is a folder's name and nothing else: no dots or slashes, and lower case, as the disk may not tell cases apart.
    static func valid(_ name: String) -> Bool { matches(name, "\\A[a-z0-9][a-z0-9_-]{0,31}\\z") }
    static let nameRule = "a checkpoint's name is lower-case letters, digits, - and _, at most 32, and starts with a letter or digit"

    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
    private static func validPackage(_ s: String) -> Bool { matches(s, "\\A[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z0-9_]+)*\\z") && s.count <= 255 }
    private static func folder(_ name: String, _ package: String) -> URL {
        root.appendingPathComponent(package, isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }
    /// A real folder: not a link to one.
    private static func isFolder(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }

    // MARK: Listing

    static func list(package: String? = nil) -> [Record] {
        let fm = FileManager.default
        let packages = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        return packages.filter { validPackage($0) && (package == nil || $0 == package) }.sorted().flatMap { p in
            ((try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(p).path)) ?? []).sorted().compactMap { read($0, p) }
        }
    }

    private static func read(_ name: String, _ package: String) -> Record? {
        let at = folder(name, package)
        guard valid(name), isFolder(at) else { return nil }
        if let d = try? Data(contentsOf: at.appendingPathComponent("checkpoint.json")), var r = try? JSONDecoder().decode(Record.self, from: d) {
            (r.name, r.package) = (name, package)   // where it is says what it is
            return r
        }
        // It can be listed and deleted, and is launched with no APK.
        return Record(name: name, package: package, date: (try? at.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date(), apk: "an unknown APK", signers: ["?"])
    }

    static func bytes(_ r: Record) -> Int {
        let e = FileManager.default.enumerator(at: folder(r.name, r.package), includingPropertiesForKeys: [.fileSizeKey])
        return (e?.allObjects as? [URL] ?? []).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: Saving

    /// The data folder a simulator holds, from the line its engine logs as it takes it (`[apksim] data slot PATH pid N`,
    /// before any of the app's code runs): the app's package and the slot with its instance (`gdphone-0`). The line comes a
    /// moment after the control port's, so it is waited for (blocking).
    static func held(by sim: Simulator) -> (package: String, slot: String)? {
        let end = Date().addingTimeInterval(20)
        while true {
            if let at = logged(by: sim) { return (at.package, at.slot) }
            guard Date() < end, sim.isProcessRunning else { return logged(by: sim, or: sim.lastSlotLine).map { ($0.package, $0.slot) } }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// The same, if the line is there by now: with the process that holds the folder's lock, the JVM that runs the app.
    /// The newest such line: an app that restarts its own process has its folder taken again, by another JVM.
    private static func logged(by sim: Simulator, or other: String? = nil) -> (package: String, slot: String, pid: pid_t)? {
        guard let want = DevHooks.value("--data-slots", in: sim.options), let text = sim.slotLine ?? other,
              let r = text.range(of: "(?m)^\\[apksim\\] data slot .+ pid \\d+$", options: .regularExpression),
              let end = text[r].range(of: " pid ", options: .backwards) else { return nil }
        let path = URL(fileURLWithPath: String(text[r][..<end.lowerBound].dropFirst("[apksim] data slot ".count)))
        let package = path.deletingLastPathComponent().lastPathComponent, slot = path.lastPathComponent
        guard validPackage(package), matches(slot, "\\A" + NSRegularExpression.escapedPattern(for: want) + "-[0-9]+\\z"),
              let pid = pid_t(text[r][end.upperBound...]) else { return nil }
        return (package, slot, pid)
    }

    /// Waits (blocking) until `sim` has exited and its JVM has let go of the data folder it held, or `timeout` has passed
    /// since it exited; true when it has. The process that exits is the engine's launcher client, which the JVM tells just
    /// before it ends: one started on the same slot at that moment found the folder locked and took the slot's next
    /// instance, with none of the app's files or Settings values (issue 154: 2 of 10 restarts). The folder another
    /// simulator has taken meanwhile is not waited for.
    @discardableResult
    static func waitUntilReleased(by sim: Simulator, timeout: TimeInterval = 20) -> Bool {
        sim.waitUntilExit()
        guard let at = logged(by: sim, or: sim.lastSlotLine) else { return true }   // it ended before it took one
        // Ended while its app was restarting: the process that holds the folder, if one does, is not the one named.
        let known = sim.slotLine != nil
        let folder = slots.appendingPathComponent(at.package, isDirectory: true).appendingPathComponent(at.slot, isDirectory: true)
        func holds(_ pid: pid_t?) -> Bool { known ? pid == at.pid : pid != nil }
        let end = Date().addingTimeInterval(timeout)
        while DeviceData.isHeld(at.package + "/" + at.slot) || holds(DeviceData.lockHolder(folder)) {
            guard Date() < end else { return false }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return true
    }

    /// The data folders of a simulator and of the one that took its place, when they are not the same (blocking): the old one
    /// held on to it past the wait, or another simulator took it first.
    static func otherData(_ old: Simulator, _ new: Simulator) -> (now: String, was: String)? {
        guard let was = held(by: old), let now = held(by: new), was != now else { return nil }
        return (now.slot, was.slot)
    }

    /// What saving `sim` as `name` would write, checked before its app is stopped.
    static func plan(_ name: String, of sim: Simulator, overwrite: Bool) throws -> (record: Record, slot: String) {
        guard valid(name) else { throw Problem(nameRule) }
        guard let at = held(by: sim) else { throw Problem("which data this simulator runs on is not known: launch the APK again and save that one") }
        guard !["gsi", "gsn"].contains(where: at.slot.hasPrefix) else { throw Problem("this simulator runs on the owner's kept sign-in, which is never saved as a checkpoint") }
        guard APKIdentity.package(of: sim.apk) == at.package else { throw Problem("\(sim.apk.lastPathComponent) is not the APK this simulator was started from any more: launch it again and save that one") }
        guard let file = (try? FileManager.default.attributesOfItem(atPath: sim.apk.path))?[.modificationDate] as? Date,
              let start = (try? FileManager.default.attributesOfItem(atPath: sim.log.path))?[.creationDate] as? Date, file <= start else {
            throw Problem("\(sim.apk.lastPathComponent) has changed since this simulator was started from it: launch it again and save that one")
        }
        guard let signers = APKIdentity.signers(of: sim.apk) else { throw Problem("the signature of \(sim.apk.lastPathComponent) could not be read") }
        if DevHooks.har(of: sim)?.mode == "record" { throw Problem("this simulator records its traffic, which restarting it would begin anew: devtools har_stop first") }
        try room(for: name, at.package, overwrite: overwrite)
        return (Record(name: name, package: at.package, date: Date(), apk: sim.apk.lastPathComponent, signers: signers,
                       biometrics: DevHooks.value("--biometrics", in: sim.options), serial: serial(of: sim.options, slot: at.slot)), at.slot)
    }

    /// The serial number the engine gives an app: its last `--serial` (a checkpoint's launch has one, see `restore`), else
    /// one derived from the data slot it holds, which a copy in another slot would change. As the engine's
    /// DeviceIdentity.defaultSerial; mcp-check.py compares what the app is told, so an engine that changes it is noticed.
    static func serial(of options: [String], slot: String) -> String {
        if let i = options.lastIndex(of: "--serial"), i + 1 < options.count, !options[i + 1].isEmpty { return options[i + 1] }
        let h = Array(SHA256.hash(data: Data("apksim-serial:\(slot)".utf8))), digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var out = h[..<16].map { digits[Int($0) % 36] }
        out[0] = digits[10 + Int(h[16]) % 26]
        out[1] = digits[Int(h[17]) % 10]
        return String(out)
    }

    private static func room(for name: String, _ package: String, overwrite: Bool) throws {
        let all = list(), mine = all.filter { $0.package == package }
        if mine.contains(where: { $0.name == name }) {
            if !overwrite { throw Problem("\(package) has a checkpoint \(name) already: save under another name, or with overwrite to replace it") }
        } else if mine.count >= limitPerApp {
            throw Problem("\(package) has \(limitPerApp) checkpoints, the most an app may have: delete or overwrite one (\(names(mine)))")
        } else if all.count >= limit {
            throw Problem("there are \(limit) checkpoints, the most Greenroom keeps: delete one (checkpoint list)")
        }
    }

    static func names(_ records: [Record]) -> String { records.map(\.name).joined(separator: ", ") }

    /// Copies the slot into the store, and answers the settings values it keeps (`settings`). Blocking, with the simulator
    /// that held the slot already told to quit.
    static func save(_ plan: (record: Record, slot: String), overwrite: Bool) throws -> [String: String]? {
        let fm = FileManager.default, r = plan.record
        let from = slots.appendingPathComponent(r.package, isDirectory: true).appendingPathComponent(plan.slot, isDirectory: true)
        guard isFolder(from) else { throw Problem("the app's data is not there") }
        // The JVM can hold the slot for a moment after its launcher has exited (SlotClone.waitUntilFree): the copy is made
        // holding the engine's lock, so nothing writes meanwhile.
        DeviceData.hold(r.package + "/" + plan.slot)
        defer { DeviceData.drop(r.package + "/" + plan.slot) }
        let fd = open(from.appendingPathComponent(".lock").path, O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else { throw Problem("the app's data could not be locked") }
        defer { close(fd) }
        let end = Date().addingTimeInterval(20)
        while lockf(fd, F_TLOCK, 0) != 0 {
            guard Date() < end else { throw Problem("another simulator is using the app's data") }
            Thread.sleep(forTimeInterval: 0.1)
        }
        lock.lock(); defer { lock.unlock() }
        try room(for: r.name, r.package, overwrite: overwrite)
        let package = root.appendingPathComponent(r.package, isDirectory: true)
        for d in [root, package] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path)
        }
        // What a save that was cut short left.
        for left in (try? fm.contentsOfDirectory(atPath: package.path)) ?? [] where left.hasPrefix(".new-") {
            try? fm.removeItem(at: package.appendingPathComponent(left))
        }
        let new = package.appendingPathComponent(".new-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: new, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: new) }   // the half-made one, or the one it replaced
        try copy(from, new.appendingPathComponent("data"))
        let device = from.deletingLastPathComponent().appendingPathComponent(plan.slot + ".device", isDirectory: true)
        if isFolder(device) { try copy(device, new.appendingPathComponent("device")) }
        let json = new.appendingPathComponent("checkpoint.json")
        try JSONEncoder().encode(r).write(to: json)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: json.path)
        let kept = settings(in: new.appendingPathComponent("device"))
        let final = folder(r.name, r.package)
        if rename(new.path, final.path) == 0 { return kept }
        // There is one by that name: the two change places at once, and the old one goes.
        guard renamex_np(new.path, final.path, UInt32(RENAME_SWAP)) == 0 else { throw Problem("the checkpoint could not be put in its place: \(String(cString: strerror(errno)))") }
        return kept
    }

    /// An APFS clone shares the blocks; anywhere else a plain copy does the job. A link is never followed.
    private static func copy(_ from: URL, _ to: URL) throws {
        if clonefile(from.path, to.path, UInt32(CLONE_NOFOLLOW)) != 0 {
            do { try FileManager.default.copyItem(at: from, to: to) } catch { throw Problem("the data could not be copied: \(error.localizedDescription)") }
        }
    }

    // MARK: Settings values

    /// The Settings values a device folder keeps, those that differ from the engine's defaults: `global/KEY`, `secure/KEY`,
    /// `system/KEY`, with `!` before one that was deleted. nil when they cannot be read. The app can write the file: nothing
    /// is followed out of the folder, and its size is bounded.
    static func settings(in device: URL) -> [String: String]? {
        guard isFolder(device) else { return nil }
        let fd = open(device.appendingPathComponent("settings.properties").path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? [:] : nil }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= 1 << 20, let d = try? h.read(upToCount: 1 << 20) ?? Data() else { return nil }
        return properties(String(decoding: d, as: UTF8.self)).filter { key, _ in
            let k = key.hasPrefix("!") ? String(key.dropFirst()) : key
            return !notKept.contains(k) && matches(k, "\\A(global|secure|system(@[0-9]{1,9})?)/")
        }
    }

    /// The engine's own controls, which it applies from no file (SlotDevice.NOT_KEPT).
    private static let notKept: Set = ["global/animator_duration_scale", "system/font_scale", "global/bluetooth_on"]

    /// java.util.Properties' text format.
    static func properties(_ text: String) -> [String: String] {
        let s = Array(text.unicodeScalars)
        var out: [String: String] = [:], i = 0
        func ends(_ c: UnicodeScalar) -> Bool { c == "\n" || c == "\r" }
        func blank(_ c: UnicodeScalar) -> Bool { c == " " || c == "\t" || c == "\u{0C}" }
        /// The next character of the line, which a backslash at its end continues on the next.
        func next() -> (c: UnicodeScalar, escaped: Bool)? {
            while i < s.count, !ends(s[i]) {
                i += 1
                guard s[i - 1] == "\\" else { return (s[i - 1], false) }
                guard i < s.count else { return nil }
                let c = s[i]
                i += 1
                if ends(c) {
                    if c == "\r", i < s.count, s[i] == "\n" { i += 1 }
                    while i < s.count, blank(s[i]) { i += 1 }
                    continue
                }
                switch c {
                case "t": return ("\t", true)
                case "n": return ("\n", true)
                case "r": return ("\r", true)
                case "f": return ("\u{0C}", true)
                case "u":
                    let hex = s[i ..< min(i + 4, s.count)].reduce(into: "") { $0.unicodeScalars.append($1) }
                    i += hex.unicodeScalars.count
                    return (UInt32(hex, radix: 16).flatMap(UnicodeScalar.init) ?? "\u{FFFD}", true)
                default: return (c, true)
                }
            }
            return nil
        }
        while i < s.count {
            if blank(s[i]) || ends(s[i]) { i += 1; continue }
            if s[i] == "#" || s[i] == "!" {
                while i < s.count, !ends(s[i]) { i += 1 }
                continue
            }
            var key = "", value = "", separated = false, begun = false
            while let (c, escaped) = next() {
                if !escaped, c == "=" || c == ":" || blank(c) { separated = !blank(c); break }
                key.unicodeScalars.append(c)
            }
            while let (c, escaped) = next() {
                if !begun, !escaped {
                    if blank(c) { continue }
                    if !separated, c == "=" || c == ":" { separated = true; continue }
                }
                begun = true
                value.unicodeScalars.append(c)
            }
            out[key] = value
        }
        return out
    }

    private static let settingsListed = 30

    /// What a checkpoint keeps of them, for an answer: the keys alone, as the app chose the values (and the keys, so only
    /// plain ones are named). ANDROID_ID, which every app has, is not listed.
    static func describe(settings: [String: String]?) -> String {
        guard let settings else { return "which Settings values it keeps could not be read" }
        // With its types: without them this took the type checker half a second of every build.
        let keys: [(key: String, deleted: Bool)] = settings.keys
            .map { (k: String) -> (key: String, deleted: Bool) in k.hasPrefix("!") ? (String(k.dropFirst()), true) : (k, false) }
            .filter { $0.key != "secure/android_id" }.sorted { $0.key < $1.key }
        guard !keys.isEmpty else { return "it keeps no Settings values: none differs from the defaults" }
        let named = keys.filter { matches($0.key, "\\A[a-z]+(@[0-9]+)?/[A-Za-z0-9_.:-]{1,80}\\z") }.prefix(settingsListed)
            .map { $0.key + ($0.deleted ? " (deleted)" : "") }
        let more = keys.count - named.count
        return "it keeps \(keys.count) Settings value\(keys.count == 1 ? "" : "s"): " + (named + (more > 0 ? ["\(more) more"] : [])).joined(separator: ", ")
    }

    /// The settings a launch with `options` sets (`--setting`) to another value than these: the engine applies those last.
    static func overridden(_ settings: [String: String]?, by options: [String]) -> [String] {
        guard let settings else { return [] }
        var seeds: [String: String] = [:]   // the last of a key wins
        for (o, v) in zip(options, options.dropFirst()) where o == "--setting" {
            guard let eq = v.firstIndex(of: "="), let colon = v[..<eq].firstIndex(of: ":") else { continue }
            seeds["\(v[..<colon])/\(v[v.index(after: colon)..<eq])"] = String(v[v.index(after: eq)...])
        }
        return seeds.filter { key, value in settings["!" + key] != nil || settings[key].map { $0 != value } == true }.keys.sorted()
    }

    // MARK: Restoring

    /// A throwaway slot with the data of checkpoint `name` of `apk`'s app, held against the sweep until `DeviceData.drop`,
    /// and the settings values in it.
    static func restore(_ name: String, for apk: URL) throws -> (record: Record, slot: String, settings: [String: String]?) {
        guard valid(name) else { throw Problem(nameRule) }
        guard let package = APKIdentity.package(of: apk), validPackage(package) else { throw Problem("the package of \(apk.lastPathComponent) could not be read") }
        lock.lock(); defer { lock.unlock() }
        guard let r = read(name, package), isFolder(folder(name, package).appendingPathComponent("data")) else {
            let mine = list(package: package)
            throw Problem("no checkpoint \(name) of \(package): " + (mine.isEmpty ? "it has none (checkpoint save makes one)" : "it has \(names(mine))"))
        }
        guard let signers = APKIdentity.signers(of: apk) else { throw Problem("the signature of \(apk.lastPathComponent) could not be read") }
        guard signers == r.signers else {
            throw Problem("checkpoint \(name) is of a \(package) with another signature than \(apk.lastPathComponent): its data is not given to an APK of another signer, as on a device")
        }
        let slot = SlotClone.freshName(prefix: DeviceData.clonePrefix)
        DeviceData.hold(slot)
        do {
            let at = slots.appendingPathComponent(package, isDirectory: true)
            try FileManager.default.createDirectory(at: at, withIntermediateDirectories: true)
            for (part, suffix) in [("data", "-0"), ("device", "-0.device")] {
                let from = folder(name, package).appendingPathComponent(part, isDirectory: true)
                if isFolder(from) { try copy(from, at.appendingPathComponent(slot + suffix)) }
            }
        } catch {
            SlotClone.remove(slot, in: slots)
            DeviceData.drop(slot)
            throw error
        }
        return (r, slot, settings(in: slots.appendingPathComponent(package, isDirectory: true).appendingPathComponent(slot + "-0.device")))
    }

    /// The serial a launch on each of this run's clones was given (main thread), which is not its options' own.
    private static var given: [String: String] = [:]

    /// The options of a launch on the clone: the checkpoint's serial and biometrics, unless its `own` name them. The serial
    /// is put right before the slot, where `withoutSerial` finds it.
    static func options(_ record: Record, slot: String, own: [String]) -> [String] {
        let serial = own.contains("--serial") ? nil : record.serial
        given[slot] = serial
        return (serial.map { ["--serial", $0] } ?? []) + ["--data-slots", slot]
            + (own.contains("--biometrics") ? [] : record.biometrics.map { ["--biometrics", $0] } ?? []) + own
    }

    /// A simulator's options for a launch on other data than its checkpoint's: less the serial that came with that.
    static func withoutSerial(_ options: [String]) -> [String] {
        guard let i = options.firstIndex(of: "--data-slots"), i >= 2, i + 1 < options.count, let serial = given[options[i + 1]],
              options[i - 2] == "--serial", options[i - 1] == serial else { return options }
        return Array(options[..<(i - 2)] + options[i...])
    }

    /// The clone of a launch that did not happen.
    static func discard(_ slot: String) {
        SlotClone.remove(slot, in: slots)
        DeviceData.drop(slot)
    }

    // MARK: Deleting

    static func delete(_ name: String, package: String?) throws -> Record {
        guard valid(name) else { throw Problem(nameRule) }
        lock.lock(); defer { lock.unlock() }
        let found = list(package: package).filter { $0.name == name }
        guard let r = found.first else { throw Problem("no checkpoint \(name)" + (package.map { " of \($0)" } ?? "") + ": call checkpoint list") }
        guard found.count == 1 else { throw Problem("\(found.count) apps have a checkpoint \(name): say which with package (\(found.map(\.package).joined(separator: ", ")))") }
        // Out of the list at once, then gone.
        let gone = root.appendingPathComponent(r.package, isDirectory: true).appendingPathComponent(".new-" + UUID().uuidString, isDirectory: true)
        guard rename(folder(name, r.package).path, gone.path) == 0 else { throw Problem("checkpoint \(name) could not be deleted: \(String(cString: strerror(errno)))") }
        try? FileManager.default.removeItem(at: gone)
        rmdir(root.appendingPathComponent(r.package).path)   // when it was the app's last
        return r
    }
}

/// What an APK says it is: its package, who signed it and whether it has a screen to open, from the file itself. Read so
/// one app's saved data goes to that app alone (Checkpoints), and so an app that has not run yet can be told by its
/// package (AgentDeviceTools). Every offset comes from the file, so every read is checked.
enum APKIdentity {
    /// Little-endian reads that answer nil outside the bytes.
    private struct Bytes {
        let d: [UInt8]
        func u16(_ i: Int) -> Int? { i >= 0 && i + 2 <= d.count ? Int(d[i]) | Int(d[i + 1]) << 8 : nil }
        func u32(_ i: Int) -> Int? { u16(i).flatMap { lo in u16(i + 2).map { lo | $0 << 16 } } }
        /// The bytes a length before them counts, and where they end.
        func block(_ i: Int, end: Int) -> Range<Int>? {
            guard let n = u32(i), i + 4 + n <= end else { return nil }
            return i + 4 ..< i + 4 + n
        }
    }

    /// The file's bytes at an offset, or nil when it does not have them.
    private final class File {
        let h: FileHandle, size: Int
        init?(_ url: URL) {
            guard let h = try? FileHandle(forReadingFrom: url), let n = try? h.seekToEnd() else { return nil }
            (self.h, size) = (h, Int(n))
        }
        deinit { try? h.close() }
        func read(_ from: Int, _ n: Int) -> Bytes? {
            guard n > 0, from >= 0, from + n <= size, (try? h.seek(toOffset: UInt64(from))) != nil, let d = try? h.read(upToCount: n), d.count == n else { return nil }
            return Bytes(d: [UInt8](d))
        }
        /// Where the zip's central directory is, from the record at the file's end.
        func directory() -> (at: Int, size: Int)? {
            let tail = min(size, 22 + 65_535)
            guard let t = read(size - tail, tail),
                  let end = stride(from: tail - 22, through: 0, by: -1).first(where: { t.u32($0) == 0x0605_4b50 && t.u16($0 + 20) == tail - $0 - 22 }),
                  let n = t.u32(end + 12), let at = t.u32(end + 16) else { return nil }
            return (at, n)
        }
    }

    /// The APK's manifest, unpacked: a zip entry of binary XML.
    private static func manifest(of apk: URL) -> [UInt8]? {
        guard let f = File(apk), let (at, n) = f.directory(), n <= 64 << 20, let dir = f.read(at, n) else { return nil }
        let wanted = Array("AndroidManifest.xml".utf8)
        var pos = 0
        while dir.u32(pos) == 0x0201_4b50, let method = dir.u16(pos + 10), let packed = dir.u32(pos + 20), let full = dir.u32(pos + 24),
              let name = dir.u16(pos + 28), let extra = dir.u16(pos + 30), let comment = dir.u16(pos + 32), let local = dir.u32(pos + 42), pos + 46 + name <= n {
            if name == wanted.count, dir.d[pos + 46 ..< pos + 46 + name].elementsEqual(wanted) {
                guard packed <= 8 << 20, full > 0, full <= 16 << 20, let head = f.read(local, 30), let a = head.u16(26), let b = head.u16(28),
                      let raw = f.read(local + 30 + a + b, packed) else { return nil }
                if method == 0 { return raw.d }
                guard method == 8 else { return nil }
                var out = [UInt8](repeating: 0, count: full)   // never more than it says it is
                let got = compression_decode_buffer(&out, full, raw.d, packed, nil, COMPRESSION_ZLIB)
                return got == full ? out : nil
            }
            pos += 46 + name + extra + comment
        }
        return nil
    }

    /// The package the APK's manifest names.
    static func package(of apk: URL) -> String? { manifest(of: apk).flatMap { package(manifest: $0) } }

    /// Whether the APK has an activity a home screen starts: one, or an alias of one, with an intent filter of the
    /// action MAIN and the category LAUNCHER or HOME. The engine starts an app on that activity and on no other, so
    /// an app without one (services, content providers and receivers alone) has no screen to open (issue 220), and is
    /// started with none (issue 219). One the manifest disables (`android:enabled="false"`, a hidden icon's alias) is
    /// none, as it is to the engine; one whose `enabled` is a resource's value counts, as it cannot be told here.
    /// nil when the manifest cannot be read to its end.
    static func hasLauncher(of apk: URL) -> Bool? { manifest(of: apk).flatMap { hasLauncher(manifest: $0) } }

    static func package(manifest: [UInt8]) -> String? {
        var found: String?
        elements(of: manifest) { name, attributes in   // the first element: <manifest package="…">
            if name == "manifest" { found = attributes?["package"] }
            return false
        }
        return found
    }

    static func hasLauncher(manifest: [UInt8]) -> Bool? {
        var first = true, activity = false, disabled = false, filter = false, main = false, home = false
        var answer: Bool?
        elements(of: manifest) { name, attributes in
            if first {
                first = false
                guard name == "manifest", attributes != nil else { return false }
            }
            if let attributes {
                switch name {
                case "activity", "activity-alias": (activity, disabled) = (true, attributes["android:enabled"] == "false")
                case "intent-filter": if activity { (filter, main, home) = (true, false, false) }
                case "action": if filter, attributes["android:name"] == "android.intent.action.MAIN" { main = true }
                case "category":
                    if filter, let c = attributes["android:name"], c == "android.intent.category.LAUNCHER" || c == "android.intent.category.HOME" { home = true }
                default: break
                }
                return true
            }
            switch name {
            case "activity", "activity-alias": activity = false
            case "intent-filter":
                if filter, main, home, !disabled { answer = true; return false }
                filter = false
            case "manifest": answer = false; return false   // read to its end, and none was found
            default: break
            }
            return true
        }
        return answer
    }

    /// Reads a manifest's elements in their order until `each` answers false: an element's start with its name and its
    /// attributes' values (`package`, and `android:name` for one in a namespace), its end with its name and no
    /// attributes. It stops, without a word, where the bytes are not what they say they are.
    private static func elements(of manifest: [UInt8], _ each: (_ name: String, _ attributes: [String: String]?) -> Bool) {
        let b = Bytes(d: manifest)
        guard b.u16(0) == 0x0003 else { return }
        var pos = 8, pool: Int?, ids: (at: Int, count: Int)?
        func string(_ i: Int) -> String? {
            guard let pool, let count = b.u32(pool + 8), i >= 0, i < count, let flags = b.u32(pool + 16), let start = b.u32(pool + 20),
                  let header = b.u16(pool + 2), let offset = b.u32(pool + header + 4 * i) else { return nil }
            var at = pool + start + offset
            if flags & 0x100 != 0 {   // UTF-8: its length in characters, then in bytes, each in one byte or two
                var n = 0
                for _ in 0..<2 {
                    guard at + 1 < b.d.count else { return nil }
                    n = Int(b.d[at])
                    if n & 0x80 != 0 { n = (n & 0x7f) << 8 | Int(b.d[at + 1]); at += 1 }
                    at += 1
                }
                guard at + n <= b.d.count else { return nil }
                return String(decoding: b.d[at ..< at + n], as: UTF8.self)
            }
            guard var n = b.u16(at) else { return nil }
            at += 2
            if n & 0x8000 != 0 { guard let low = b.u16(at) else { return nil }; n = (n & 0x7fff) << 16 | low; at += 2 }
            guard at + 2 * n <= b.d.count else { return nil }
            return String(decoding: (0..<n).compactMap { b.u16(at + 2 * $0).map(UInt16.init) }, as: UTF16.self)
        }
        /// An attribute's name. A manifest whose names were stripped still has android:name's number (0x01010003) in
        /// its resource map, at the name's place in the pool, and android:enabled's (0x0101000e).
        func key(_ i: Int) -> String? {
            if let ids, i >= 0, i < ids.count, let id = b.u32(ids.at + 4 * i), id == 0x0101_0003 || id == 0x0101_000e { return id == 0x0101_0003 ? "name" : "enabled" }
            return string(i)
        }
        while let type = b.u16(pos), let header = b.u16(pos + 2), let size = b.u32(pos + 4), size >= 8, header >= 8, header <= size, pos + size <= manifest.count {
            if type == 0x0001, pool == nil { pool = pos }
            if type == 0x0180, ids == nil { ids = (pos + header, (size - header) / 4) }
            if type == 0x0102 {   // an element's start
                let e = pos + header
                guard let name = b.u32(e + 4).flatMap(string), let first = b.u16(e + 8), let step = b.u16(e + 10), step >= 20, let count = b.u16(e + 12) else { return }
                var attributes: [String: String] = [:]
                for i in 0..<count {
                    let a = e + first + i * step
                    guard let ns = b.u32(a), let k = b.u32(a + 4), let raw = b.u32(a + 8), let value = b.u32(a + 16) else { return }
                    // Its text as written, else its value when that is a string (type 3) or a boolean (0x12, written
                    // "true" or "false"): a number or a reference is left out.
                    guard let k = key(k), let v = raw != 0xffff_ffff ? string(raw) : b.d[a + 15] == 3 ? string(value)
                        : b.d[a + 15] == 0x12 ? (value == 0 ? "false" : "true") : nil else { continue }
                    attributes[ns == 0xffff_ffff ? k : "android:" + k] = v
                }
                if !each(name, attributes) { return }
            }
            if type == 0x0103 {   // its end
                guard let name = b.u32(pos + header + 4).flatMap(string) else { return }
                if !each(name, nil) { return }
            }
            pos += size
        }
    }

    /// The SHA-256 of each signer's certificate, sorted: from the APK Signing Block (v3.1, else v3, else v2). Empty when
    /// there is no such block (unsigned, or the old JAR signature alone): then nothing can be told. nil when there is one
    /// that cannot be read. The signature itself is not verified, and a rotated key is another signer.
    static func signers(of apk: URL) -> [String]? {
        // The signing block ends where the zip's central directory starts.
        guard let f = File(apk), let directory = f.directory()?.at else { return nil }
        guard directory >= 32, let foot = f.read(directory - 24, 24), foot.d[8...].elementsEqual("APK Sig Block 42".utf8) else { return [] }
        guard let n = foot.u32(0), foot.u32(4) == 0, n >= 24, n <= 16 << 20, n + 8 <= directory, let block = f.read(directory - n, n - 24) else { return nil }
        var found: [Int: Range<Int>] = [:], pos = 0
        while let length = block.u32(pos), block.u32(pos + 4) == 0, length >= 4, pos + 8 + length <= block.d.count, let id = block.u32(pos + 8) {
            found[id] = pos + 12 ..< pos + 8 + length
            pos += 8 + length
        }
        for id in [0x1b93_ad61, 0xf053_68c0, 0x7109_871a] {
            guard let value = found[id], let all = block.block(value.lowerBound, end: value.upperBound) else { continue }
            var certs: [String] = [], at = all.lowerBound
            while let signer = block.block(at, end: all.upperBound) {
                at = signer.upperBound
                guard let signed = block.block(signer.lowerBound, end: signer.upperBound), let digests = block.block(signed.lowerBound, end: signed.upperBound),
                      let list = block.block(digests.upperBound, end: signed.upperBound), let cert = block.block(list.lowerBound, end: list.upperBound) else { return nil }
                // A v3 signer covers a range of API levels; the engine runs every app as 36.
                if id != 0x7109_871a, let low = block.u32(list.upperBound), let high = block.u32(list.upperBound + 4), !(low <= 36 && 36 <= high) { continue }
                certs.append(MapJSON.sha256(Data(block.d[cert])))
            }
            if !certs.isEmpty { return certs.sorted() }
        }
        return nil
    }
}
