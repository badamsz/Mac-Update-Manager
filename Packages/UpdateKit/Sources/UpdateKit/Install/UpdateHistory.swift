import Foundation

/// One installed update, kept so it can be undone.
public struct HistoryEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var date: Date
    public var appName: String
    public var bundleIdentifier: String?
    public var appPath: String
    public var fromVersion: String
    public var toVersion: String
    public var method: String
    /// Where the previous version went in the Trash; nil when the update
    /// went through Homebrew or the App Store.
    public var trashedPath: String?
    /// Set once the previous version was put back.
    public var restored: Bool
    public var notes: [String]
    /// Where the previous version was, when the update renamed the bundle
    /// ("TigerVNC Viewer 1.15.0.app" → "… 1.16.2.app"). Nil means `appPath`.
    public var previousPath: String?
    /// The Homebrew cask this update adopted the app into; Restore removes
    /// that record again so Homebrew doesn't claim the older version.
    public var adoptedCask: String?
    /// An uninstall rather than an update; Restore puts the app back.
    public var isUninstall: Bool?

    public static let uninstalled = "Uninstalled"

    public init(id: UUID = UUID(), date: Date = Date(), appName: String, bundleIdentifier: String?, appPath: String,
                fromVersion: String, toVersion: String, method: String, trashedPath: String? = nil,
                restored: Bool = false, notes: [String] = []) {
        self.id = id
        self.date = date
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.appPath = appPath
        self.fromVersion = fromVersion
        self.toVersion = toVersion
        self.method = method
        self.trashedPath = trashedPath
        self.restored = restored
        self.notes = notes
    }

    /// The previous version is still in the Trash and can be put back.
    public var canRestore: Bool {
        guard !restored, let trashedPath else { return false }
        return FileManager.default.fileExists(atPath: trashedPath)
    }
}

/// The list of installed updates, newest first, in Application Support.
public struct UpdateHistory: Codable, Sendable {
    public var entries: [HistoryEntry]

    public init(entries: [HistoryEntry] = []) {
        self.entries = entries
    }

    public static var defaultURL: URL {
        Preferences.defaultURL.deletingLastPathComponent().appendingPathComponent("history.json")
    }

    public static func load(from url: URL = defaultURL) -> UpdateHistory {
        guard let data = try? Data(contentsOf: url) else { return UpdateHistory() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(UpdateHistory.self, from: data)) ?? UpdateHistory()
    }

    public func save(to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// Adds an entry and keeps the newest 200.
    public mutating func record(_ entry: HistoryEntry) {
        entries.insert(entry, at: 0)
        if entries.count > 200 { entries.removeLast(entries.count - 200) }
    }
}
