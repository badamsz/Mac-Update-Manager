import Foundation

/// The container a download comes in.
public enum ArchiveKind: String, Codable, Sendable, Hashable {
    case dmg, zip, tarGZ, tarXZ, tarBZ2, pkg

    /// From the file name; nil when the name does not say (e.g. a
    /// redirecting URL), in which case the downloaded bytes decide.
    public static func guess(_ name: String) -> ArchiveKind? {
        let n = name.lowercased()
        if n.hasSuffix(".dmg") { return .dmg }
        if n.hasSuffix(".zip") { return .zip }
        if n.hasSuffix(".pkg") || n.hasSuffix(".mpkg") { return .pkg }
        if n.hasSuffix(".tar.gz") || n.hasSuffix(".tgz") { return .tarGZ }
        if n.hasSuffix(".tar.xz") || n.hasSuffix(".txz") { return .tarXZ }
        if n.hasSuffix(".tar.bz2") || n.hasSuffix(".tbz") { return .tarBZ2 }
        return nil
    }
}

/// A download that should contain the new version of an app.
public struct DownloadSpec: Codable, Sendable, Hashable {
    public var url: URL
    public var source: UpdateSource
    public var version: String
    public var sha256: String?
    /// Base64, as electron-updater publishes it.
    public var sha512: String?
    /// Sparkle's Ed25519 signature (base64) and the app's public key.
    public var edSignature: String?
    public var edPublicKey: String?
    public var kind: ArchiveKind?
    /// The source says the app updates itself (Homebrew's auto_updates).
    public var appUpdatesItself: Bool?
    /// The installer packages to run from the download, by name (a cask's
    /// `pkg`): found even when hidden, and only those.
    public var packageNames: [String]?

    public init(url: URL, source: UpdateSource, version: String, sha256: String? = nil, sha512: String? = nil,
                edSignature: String? = nil, edPublicKey: String? = nil, kind: ArchiveKind? = nil) {
        self.url = url
        self.source = source
        self.version = version
        self.sha256 = sha256
        self.sha512 = sha512
        self.edSignature = edSignature
        self.edPublicKey = edPublicKey
        self.kind = kind ?? ArchiveKind.guess(url.lastPathComponent)
    }

    /// What the download is checked with before the code signature.
    public var verification: Verification {
        if edSignature != nil, edPublicKey != nil { return .sparkleSignature }
        if sha512 != nil { return .sha512 }
        if sha256 != nil { return .sha256 }
        return .codeSignatureOnly
    }
}

/// How a download is checked before its code signature, strongest first.
public enum Verification: String, Codable, Sendable, CustomStringConvertible {
    case sparkleSignature = "Sparkle signature"
    case sha512 = "SHA-512"
    case sha256 = "SHA-256"
    /// Nothing published to check the file against.
    case codeSignatureOnly = "code signature only"

    public var description: String { rawValue }

    /// A published checksum or signature vouches for the file.
    public var hasPublishedCheck: Bool { self != .codeSignatureOnly }
}

/// How an app will be updated.
public enum UpdateMethod: Codable, Sendable, Hashable {
    /// Through the Mac App Store (or the `mas` command when installed).
    case appStore(trackID: String?, page: URL?)
    /// `brew upgrade --cask <token>`, for apps Homebrew installed.
    case homebrewCask(token: String)
    /// Download, verify and replace the bundle.
    case download(DownloadSpec)
    /// A GitHub release whose assets are listed when installing.
    case githubRelease(repository: String, tag: String, version: String)
    /// The app's own updater or the vendor's page does it.
    case manual(page: URL?, reason: String)

    public var summary: String {
        switch self {
        case .appStore: "Mac App Store"
        case let .homebrewCask(token): "brew upgrade --cask \(token)"
        case let .download(spec) where spec.kind == .pkg || !(spec.packageNames ?? []).isEmpty:
            spec.verification.hasPublishedCheck
                ? "Installer package from \(spec.source.displayName), checked by \(spec.verification) and opened in Installer"
                : "Installer package from \(spec.source.displayName), opened in Installer"
        case let .download(spec):
            !spec.verification.hasPublishedCheck
                ? "Download from \(spec.source.displayName), checked by code signature and Team ID"
                : "Download from \(spec.source.displayName), checked by \(spec.verification) and code signature"
        case let .githubRelease(repo, tag, _): "Download from GitHub release \(repo) \(tag), checked by code signature"
        case let .manual(_, reason): reason
        }
    }

    public var isAutomatic: Bool {
        switch self {
        case .manual: false
        default: true
        }
    }
}

/// What will happen to one app.
public struct UpdatePlan: Codable, Sendable, Hashable, Identifiable {
    public var id: String { app.id }
    public var app: InstalledApp
    public var targetVersion: String
    public var method: UpdateMethod
    /// A Homebrew cask to adopt the app into after a successful download
    /// install, so that Homebrew updates it from then on.
    public var adoptCask: String?

    public init(app: InstalledApp, targetVersion: String, method: UpdateMethod, adoptCask: String? = nil) {
        self.app = app
        self.targetVersion = targetVersion
        self.method = method
        self.adoptCask = adoptCask
    }
}

/// An installer package signed by someone other than the app's developer,
/// whose download was nevertheless verified by checksum or signature.
public struct SignerMismatch: Sendable {
    public var app: InstalledApp
    /// The installed app's Team ID.
    public var appTeam: String
    /// "Developer ID Installer: Name (TEAMID)".
    public var signer: String
    public var signerTeam: String
    /// What else vouched for the download.
    public var verification: Verification

    public init(app: InstalledApp, appTeam: String, signer: String, signerTeam: String, verification: Verification) {
        self.app = app
        self.appTeam = appTeam
        self.signer = signer
        self.signerTeam = signerTeam
        self.verification = verification
    }

    public var warning: String {
        "The installer package for \(app.name) is signed by \(signer), not by the developer of the installed app (\(appTeam)). "
            + "The download matched its \(verification) and the package is notarized by Apple, but only continue if you expect this signer."
    }
}

public enum SignerDecision: Sendable {
    case deny, allowOnce, allowAlways
}
