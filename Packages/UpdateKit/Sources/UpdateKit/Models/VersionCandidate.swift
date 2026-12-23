import Foundation

/// Where version information comes from.
public enum UpdateSource: String, Codable, Sendable, CaseIterable, Comparable {
    case sparkle
    case electron
    case appStore
    case github
    case homebrewCask
    case homebrewFormula
    case winget

    public var displayName: String {
        switch self {
        case .sparkle: "Sparkle"
        case .electron: "Electron updater"
        case .appStore: "Mac App Store"
        case .github: "GitHub Releases"
        case .homebrewCask: "Homebrew cask"
        case .homebrewFormula: "Homebrew formula"
        case .winget: "winget catalog"
        }
    }

    /// Lower is more trusted. A vendor's own feed beats a catalog someone
    /// else keeps up to date.
    public var trustRank: Int {
        switch self {
        case .sparkle, .electron: 0
        case .appStore: 1
        case .github: 2
        case .homebrewCask, .homebrewFormula: 3
        case .winget: 4
        }
    }

    public static func < (lhs: UpdateSource, rhs: UpdateSource) -> Bool {
        lhs.trustRank == rhs.trustRank ? lhs.rawValue < rhs.rawValue : lhs.trustRank < rhs.trustRank
    }
}

/// How sure a source is that it describes this particular app.
public enum MatchStrength: Int, Codable, Sendable, Comparable, CustomStringConvertible {
    /// A guess from a normalised name; never enough to offer an install.
    case hint = 0
    /// The `.app` file name matches a catalog entry.
    case name = 1
    /// The bundle identifier matches, or Homebrew installed this app.
    case verified = 2
    /// The feed or receipt is inside the app bundle itself.
    case embedded = 3

    public static func < (lhs: MatchStrength, rhs: MatchStrength) -> Bool { lhs.rawValue < rhs.rawValue }

    public var description: String {
        switch self {
        case .hint: "name guess"
        case .name: "app name"
        case .verified: "bundle ID"
        case .embedded: "in the app"
        }
    }
}

/// One source's answer to "what is the newest version of this app?".
public struct VersionCandidate: Hashable, Sendable, Codable {
    public var source: UpdateSource
    /// The version people see (comparable with CFBundleShortVersionString).
    public var version: String
    /// The build (comparable with CFBundleVersion), when the source has one.
    public var build: String?
    public var matchStrength: MatchStrength
    /// The source's own ID: cask token, App Store ID, feed URL.
    public var identifier: String?
    public var downloadURL: URL?
    /// A web page for the app or release.
    public var pageURL: URL?
    public var releaseNotesURL: URL?
    public var releaseNotes: String?
    /// SHA-256 of the download, when the source publishes one.
    public var sha256: String?
    /// SHA-512 (base64) of the download, as electron-updater publishes it.
    public var sha512: String?
    /// Sparkle's Ed25519 signature of the download (base64).
    public var edSignature: String?
    /// The source says the app updates itself (Homebrew `auto_updates`).
    public var selfUpdating: Bool
    /// The release channel, nil for stable.
    public var channel: String?
    /// Something the user should know, e.g. "Homebrew marks this app as
    /// discontinued."
    public var note: String?
    /// The source stopped tracking the app for another reason than it
    /// being discontinued, so its version may be out of date.
    public var isStale: Bool
    /// Set when the source describes a different app that replaces this one
    /// (its name); such a candidate is never installed over the app.
    public var replacement: String?
    /// For a Homebrew cask that's installed: the version Homebrew has
    /// (its Caskroom), which can be newer than the app's own version string.
    public var installedCaskVersion: String?
    /// Installer packages a Homebrew cask runs from its download, by name.
    public var packageNames: [String]?

    public init(
        source: UpdateSource,
        version: String,
        build: String? = nil,
        matchStrength: MatchStrength,
        identifier: String? = nil,
        downloadURL: URL? = nil,
        pageURL: URL? = nil,
        releaseNotesURL: URL? = nil,
        releaseNotes: String? = nil,
        sha256: String? = nil,
        sha512: String? = nil,
        edSignature: String? = nil,
        selfUpdating: Bool = false,
        channel: String? = nil,
        note: String? = nil,
        isStale: Bool = false,
        replacement: String? = nil,
        installedCaskVersion: String? = nil,
        packageNames: [String]? = nil
    ) {
        self.source = source
        self.version = version
        self.build = build
        self.matchStrength = matchStrength
        self.identifier = identifier
        self.downloadURL = downloadURL
        self.pageURL = pageURL
        self.releaseNotesURL = releaseNotesURL
        self.releaseNotes = releaseNotes
        self.sha256 = sha256
        self.sha512 = sha512
        self.edSignature = edSignature
        self.selfUpdating = selfUpdating
        self.channel = channel
        self.note = note
        self.isStale = isStale
        self.replacement = replacement
        self.installedCaskVersion = installedCaskVersion
        self.packageNames = packageNames
    }

    public var parsedVersion: AppVersion? { AppVersion(version) }

    /// Identifies this source's match for an app, for confirm/reject
    /// preferences: "homebrewCask:firefox", "github:owner/repo".
    public var matchKey: String { "\(source.rawValue):\(identifier ?? "")" }
}
