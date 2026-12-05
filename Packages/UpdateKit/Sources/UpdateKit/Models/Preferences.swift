import Foundation

/// What the user decided about one app. Keyed by bundle ID (or path when an
/// app has none) so it survives the app moving or being reinstalled.
public struct AppPreference: Codable, Sendable, Hashable {
    /// Leave this app out of update counts.
    public var ignored = false
    /// Opted-in pre-release channels, e.g. ["beta"]. Empty means stable.
    public var channels: Set<String> = []
    /// A GitHub repository to check, "owner/repo".
    public var githubRepository: String?
    /// Only tags starting with this, for repositories that release several
    /// products ("desktop-v" in bitwarden/clients).
    public var githubTagPrefix: String?
    /// A Homebrew cask to use instead of the one matched automatically.
    public var caskToken: String?
    /// Matches the user confirmed (`VersionCandidate.matchKey`); they count
    /// as verified.
    public var confirmedMatches: Set<String> = []
    /// Matches the user rejected; they are dropped.
    public var rejectedMatches: Set<String> = []
    /// Team IDs the user accepted as signers of this app's installer
    /// packages when they differ from the app's own developer.
    public var trustedPackageSigners: Set<String> = []
    /// No notifications for this app (it still shows in the list).
    public var muted = false
    /// Background checks may install this app's updates without asking.
    public var autoInstall = false

    public init() {}

    public var isEmpty: Bool { self == AppPreference() }

    enum CodingKeys: String, CodingKey {
        case ignored, channels, githubRepository, githubTagPrefix, caskToken, confirmedMatches, rejectedMatches, trustedPackageSigners, muted, autoInstall
    }

    // Every key is optional so older and hand-edited files still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ignored = try c.decodeIfPresent(Bool.self, forKey: .ignored) ?? false
        channels = try c.decodeIfPresent(Set<String>.self, forKey: .channels) ?? []
        githubRepository = try c.decodeIfPresent(String.self, forKey: .githubRepository)
        githubTagPrefix = try c.decodeIfPresent(String.self, forKey: .githubTagPrefix)
        caskToken = try c.decodeIfPresent(String.self, forKey: .caskToken)
        confirmedMatches = try c.decodeIfPresent(Set<String>.self, forKey: .confirmedMatches) ?? []
        rejectedMatches = try c.decodeIfPresent(Set<String>.self, forKey: .rejectedMatches) ?? []
        trustedPackageSigners = try c.decodeIfPresent(Set<String>.self, forKey: .trustedPackageSigners) ?? []
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        autoInstall = try c.decodeIfPresent(Bool.self, forKey: .autoInstall) ?? false
    }
}

/// All per-app decisions, stored as JSON in Application Support.
public struct Preferences: Codable, Sendable {
    public var apps: [String: AppPreference]

    public init(apps: [String: AppPreference] = [:]) {
        self.apps = apps
    }

    public static func key(for app: InstalledApp) -> String {
        app.bundleIdentifier ?? app.path
    }

    public subscript(app: InstalledApp) -> AppPreference {
        get { apps[Self.key(for: app)] ?? AppPreference() }
        set {
            let key = Self.key(for: app)
            apps[key] = newValue.isEmpty ? nil : newValue
        }
    }

    /// Opt-in channels by bundle ID, for the providers.
    public var channels: [String: Set<String>] {
        apps.compactMapValues { $0.channels.isEmpty ? nil : $0.channels }
    }

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("com.badamsz.MacUpdateManager/preferences.json")
    }

    /// Missing file: empty preferences. Unreadable file: an error, so a
    /// typo in a hand edit is reported instead of wiping the settings.
    public static func load(from url: URL = defaultURL) throws -> Preferences {
        guard FileManager.default.fileExists(atPath: url.path) else { return Preferences() }
        return try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: url))
    }

    public func save(to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
