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
    /// What happened.
    public enum Kind: String, Codable, Sendable {
        case appUpdate, formulaUpgrade, uninstall, portUpgrade
    }

    private var storedKind: Kind?
    /// Read from history written before `kind` existed.
    private var isUninstall: Bool?

    public var kind: Kind {
        get {
            if let storedKind { return storedKind }
            if isUninstall == true { return .uninstall }
            return appPath.hasPrefix("brew:") ? .formulaUpgrade : .appUpdate
        }
        set { storedKind = newValue; isUninstall = nil }
    }

    enum CodingKeys: String, CodingKey {
        case id, date, appName, bundleIdentifier, appPath, fromVersion, toVersion, method, trashedPath, restored, notes,
             previousPath, adoptedCask, isUninstall
        case storedKind = "kind"
    }

    public static let uninstalled = "Uninstalled"

    public init(id: UUID = UUID(), date: Date = Date(), kind: Kind = .appUpdate, appName: String, bundleIdentifier: String?,
                appPath: String, fromVersion: String, toVersion: String, method: String, trashedPath: String? = nil,
                restored: Bool = false, notes: [String] = []) {
        self.storedKind = kind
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

    /// A Homebrew formula upgrade (not restorable).
    public static func portUpgrade(name: String, from: String?, to: String) -> HistoryEntry {
        HistoryEntry(kind: .portUpgrade, appName: name, bundleIdentifier: nil, appPath: name,
                     fromVersion: from ?? "?", toVersion: to, method: "port upgrade \(name)")
    }

    public static func formulaUpgrade(_ tool: CLIToolResult) -> HistoryEntry {
        HistoryEntry(kind: .formulaUpgrade, appName: tool.name, bundleIdentifier: nil, appPath: tool.name,
                     fromVersion: tool.installedVersion, toVersion: tool.latestVersion,
                     method: "brew upgrade --formula \(tool.name)")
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
        do {
            return try JSONCoding.decoder().decode(UpdateHistory.self, from: data)
        } catch {
            Log.storage.error("Couldn't read \(url.path): \(error)")
            return UpdateHistory()
        }
    }

    public func save(to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONCoding.encoder().encode(self).write(to: url, options: .atomic)
    }

    /// Records one entry in the file at `url` (load, add, save); a failure
    /// to save is logged, never fatal to the update itself.
    public static func append(_ entry: HistoryEntry, at url: URL = defaultURL) {
        var history = load(from: url)
        history.record(entry)
        do { try history.save(to: url) } catch { Log.storage.error("Couldn't save history: \(error)") }
    }

    /// Marks an entry as restored in the file at `url`.
    public static func markRestored(_ id: UUID, at url: URL = defaultURL) {
        var history = load(from: url)
        guard let i = history.entries.firstIndex(where: { $0.id == id }) else { return }
        history.entries[i].restored = true
        do { try history.save(to: url) } catch { Log.storage.error("Couldn't save history: \(error)") }
    }

    /// Adds an entry and keeps the newest 200.
    public mutating func record(_ entry: HistoryEntry) {
        entries.insert(entry, at: 0)
        if entries.count > 200 { entries.removeLast(entries.count - 200) }
    }
}
