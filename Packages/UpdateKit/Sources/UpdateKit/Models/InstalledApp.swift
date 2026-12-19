import Foundation

/// An application bundle found on disk.
public struct InstalledApp: Identifiable, Hashable, Sendable, Codable {
    /// The bundle's path; unique per app.
    public var id: String { path }

    public var path: String
    /// Display name (CFBundleDisplayName, CFBundleName, or the file name).
    public var name: String
    /// The bundle's file name, e.g. "Firefox.app".
    public var fileName: String
    public var bundleIdentifier: String?
    /// CFBundleShortVersionString, the version people see.
    public var shortVersion: String?
    /// CFBundleVersion, the build number.
    public var buildVersion: String?
    /// The code-signing team (10 characters). Nil when unsigned, ad-hoc
    /// signed, or not read (Linux, tests).
    public var teamIdentifier: String?
    /// SUFeedURL from Info.plist, for apps that update with Sparkle.
    public var sparkleFeedURL: URL?
    /// SUPublicEDKey from Info.plist: the Ed25519 key Sparkle updates are
    /// signed with (base64).
    public var sparklePublicKey: String?
    /// True when the bundle holds a Mac App Store receipt.
    public var isAppStoreApp: Bool
    /// True when the bundle holds an electron-updater `app-update.yml`.
    public var hasElectronUpdater: Bool
    /// LSMinimumSystemVersion.
    public var minimumSystemVersion: String?

    public init(
        path: String,
        name: String,
        fileName: String,
        bundleIdentifier: String? = nil,
        shortVersion: String? = nil,
        buildVersion: String? = nil,
        teamIdentifier: String? = nil,
        sparkleFeedURL: URL? = nil,
        sparklePublicKey: String? = nil,
        isAppStoreApp: Bool = false,
        hasElectronUpdater: Bool = false,
        minimumSystemVersion: String? = nil
    ) {
        self.path = path
        self.name = name
        self.fileName = fileName
        self.bundleIdentifier = bundleIdentifier
        self.shortVersion = shortVersion
        self.buildVersion = buildVersion
        self.teamIdentifier = teamIdentifier
        self.sparkleFeedURL = sparkleFeedURL
        self.sparklePublicKey = sparklePublicKey
        self.isAppStoreApp = isAppStoreApp
        self.hasElectronUpdater = hasElectronUpdater
        self.minimumSystemVersion = minimumSystemVersion
    }

    /// The version to show: the short version, else the build.
    public var displayVersion: String? { shortVersion ?? buildVersion }

    /// Apple's own apps outside the App Store (Safari, Utilities) are
    /// updated with macOS itself.
    public var isAppleSystemApp: Bool {
        guard let id = bundleIdentifier, id.hasPrefix("com.apple.") else { return false }
        return !isAppStoreApp
    }
}

/// Everything the scanner found.
public struct Inventory: Sendable, Codable {
    public var apps: [InstalledApp]
    /// Tokens of casks Homebrew has installed (from the Caskroom).
    public var installedCaskTokens: Set<String>
    /// The version Homebrew has installed of each cask (its Caskroom folder,
    /// "7.50.3" or "17.3.0,4125"). An app's own version can lag behind it:
    /// iStat Menus 7.50.3 still says 7.50 (2395).
    public var installedCaskVersions: [String: String]

    public init(apps: [InstalledApp], installedCaskTokens: Set<String> = [], installedCaskVersions: [String: String] = [:]) {
        self.apps = apps
        self.installedCaskTokens = installedCaskTokens
        self.installedCaskVersions = installedCaskVersions
    }

    private enum CodingKeys: String, CodingKey { case apps, installedCaskTokens, installedCaskVersions }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apps = try c.decode([InstalledApp].self, forKey: .apps)
        installedCaskTokens = try c.decodeIfPresent(Set<String>.self, forKey: .installedCaskTokens) ?? []
        installedCaskVersions = try c.decodeIfPresent([String: String].self, forKey: .installedCaskVersions) ?? [:]
    }
}
