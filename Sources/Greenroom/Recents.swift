import Foundation

/// The APKs opened lately, newest first. Kept in the app's preferences on this Mac and nowhere else. Under a check
/// they are kept in memory: a check's made-up APKs were filling the person's own list, twelve at a time.
enum Recents {
    private static let key = "recentApks"
    private static let limit = 12
    /// A check's list, and what guards it (an agent's `simulators` reads it off the main thread).
    private static var memory: [String] = []
    private static let lock = NSLock()

    private static var paths: [String] {
        get {
            guard CheckedDefault.inCheck else { return UserDefaults.standard.stringArray(forKey: key) ?? [] }
            lock.lock(); defer { lock.unlock() }
            return memory
        }
        set {
            guard CheckedDefault.inCheck else { UserDefaults.standard.set(newValue, forKey: key); return }
            lock.lock(); defer { lock.unlock() }
            memory = newValue
        }
    }

    static var all: [URL] {
        paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func add(_ url: URL) {
        var list = paths
        list.removeAll { $0 == url.path }
        list.insert(url.path, at: 0)
        paths = Array(list.prefix(limit))
    }

    static func forget(_ url: URL) { paths = paths.filter { $0 != url.path } }

    static func clear() {
        if CheckedDefault.inCheck { paths = [] } else { UserDefaults.standard.removeObject(forKey: key) }
    }
}
