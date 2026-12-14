import Foundation

nonisolated enum LockedTextStore {
    private static let lock = NSLock()

    static func text(for url: URL) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let file = fileURL(for: url) else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    static func store(_ text: String, for url: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard let file = fileURL(for: url, creatingDirectory: true) else { return }
        try? Data(text.utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func remove(for url: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard let file = fileURL(for: url) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    static func move(from source: URL, to destination: URL) {
        guard let text = text(for: source) else { return }
        store(text, for: destination)
        remove(for: source)
    }

    private static func fileURL(for documentURL: URL, creatingDirectory: Bool = false) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        var directory = base.appending(path: "LockedText", directoryHint: .isDirectory)
        if creatingDirectory, !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? directory.setResourceValues(values)
        }
        return directory.appending(path: documentURL.deletingPathExtension().lastPathComponent + ".txt")
    }
}
