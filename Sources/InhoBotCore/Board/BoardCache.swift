import Foundation

/// The board's last answers, kept on the iPhone so the app shows them the moment it opens and refreshes behind them:
/// today's checklist and the week's past days, PRs & issues, and the board's cards. Never the inbox or the sales
/// batch. Each file is the board's JSON as it came, in one folder per board address, unreadable while the phone is
/// locked and left out of device backups. Signing out of the board deletes it.
public final class BoardCache: Sendable {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    /// `<root>/<board address>`, e.g. `BoardCache/mac-mini.example.ts.net-8443`.
    public convenience init(root: URL, origin: String) {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        let name = String(origin.replacingOccurrences(of: "https://", with: "").map { allowed.contains($0) ? $0 : "-" })
        self.init(folder: root.appending(path: name.isEmpty ? "board" : name, directoryHint: .isDirectory))
    }

    /// Digests older than this are deleted when a new one is saved.
    public static let digestDays = 10

    public func save(_ data: Data, as name: String, now: Date = Date()) {
        guard Self.valid(name) else { return }
        let manager = FileManager.default
        if !manager.fileExists(atPath: folder.path) {
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            var excluded = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? excluded.setResourceValues(values)
        }
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        let file = folder.appending(path: name + ".json")
        guard (try? data.write(to: file, options: options)) != nil else { return }
        try? manager.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        if name.hasPrefix("digest-") { prune(before: now.addingTimeInterval(-Double(Self.digestDays) * 86_400)) }
    }

    /// The saved JSON and when it was saved.
    public func load(_ name: String) -> (data: Data, savedAt: Date)? {
        guard Self.valid(name) else { return nil }
        let file = folder.appending(path: name + ".json")
        guard let data = try? Data(contentsOf: file),
              let saved = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        else { return nil }
        return (data, saved)
    }

    /// This board's whole copy (signing out).
    public func clear() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func prune(before cutoff: Date) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix("digest-") {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < cutoff { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Letters, digits and dashes only: the name is a file name.
    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 40 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}
