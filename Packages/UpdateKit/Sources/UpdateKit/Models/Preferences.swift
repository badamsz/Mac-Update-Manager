import Foundation

/// What the user decided about one app. Keyed by bundle ID (or path when an
/// app has none) so it survives the app moving or being reinstalled.
public struct AppPreference: Codable, Sendable, Hashable {
    /// Leave this app out of update counts, for good.
    public var ignored = false
    /// Leave it out until this date (a snooze); nil when not snoozed.
    public var ignoredUntil: Date?
    /// Versions you chose to skip. A skip ends at its date, or as soon as a
    /// newer release than the skipped one is available (`Preferences.prune`).
    public var skippedVersions: [VersionSkip] = []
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
        case ignored, ignoredUntil, skippedVersions, channels, githubRepository, githubTagPrefix, caskToken, confirmedMatches, rejectedMatches, trustedPackageSigners, muted, autoInstall
    }

    // Every key is optional so older and hand-edited files still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ignored = try c.decodeIfPresent(Bool.self, forKey: .ignored) ?? false
        ignoredUntil = try c.decodeIfPresent(Date.self, forKey: .ignoredUntil)
        skippedVersions = try c.decodeIfPresent([VersionSkip].self, forKey: .skippedVersions) ?? []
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

/// One skipped version of an app, permanently (`until` nil) or until a date.
public struct VersionSkip: Codable, Sendable, Hashable {
    public var version: String
    public var until: Date?

    public init(version: String, until: Date? = nil) {
        self.version = version
        self.until = until
    }

    public func isActive(at now: Date) -> Bool { until.map { $0 > now } ?? true }

    /// Same version, allowing for spelling ("v1.2" and "1.2.0").
    public func matches(_ other: String) -> Bool {
        version == other || AppVersion.compare(version, other) == .orderedSame
    }
}

extension AppPreference {
    /// Ignored for good, or snoozed until a date still ahead.
    public func isIgnored(at now: Date = Date()) -> Bool {
        ignored || (ignoredUntil.map { $0 > now } ?? false)
    }

    /// The active skip covering `version`, if any.
    public func skip(for version: String, at now: Date = Date()) -> VersionSkip? {
        skippedVersions.first { $0.isActive(at: now) && $0.matches(version) }
    }
}

/// All per-app decisions, stored as JSON in Application Support.
public struct Preferences: Codable, Sendable {
    public var apps: [String: AppPreference]

    public init(apps: [String: AppPreference] = [:]) {
        self.apps = apps
    }

    /// Drops ignores and skips that are over: snoozes and skips whose date
    /// has passed, and skipped versions once a newer release is available.
    /// Returns whether anything changed (so the caller saves).
    @discardableResult
    public mutating func prune(using results: [AppCheckResult], now: Date = Date()) -> Bool {
        var changed = false
        for result in results {
            var pref = self[result.app]
            let before = pref
            if let until = pref.ignoredUntil, until <= now { pref.ignoredUntil = nil }
            let available = result.best?.version
            pref.skippedVersions.removeAll { skip in
                if !skip.isActive(at: now) { return true }
                guard let available else { return false }
                return AppVersion.compare(available, skip.version) == .orderedDescending
            }
            if pref != before {
                self[result.app] = pref
                changed = true
            }
        }
        return changed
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
