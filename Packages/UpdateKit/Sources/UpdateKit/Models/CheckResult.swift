import Foundation

public enum UpdateStatus: String, Codable, Sendable, CaseIterable {
    /// A trusted source has a newer version.
    case updateAvailable
    /// Only a weak source (a name guess) has a newer version.
    case possiblyNewer
    case upToDate
    /// Sources matched, but no version could be compared.
    case unknown
    /// No source knows this app.
    case unsupported
    /// Apple's own apps, updated with macOS.
    case system
    /// Installed and updated by a package manager (MacPorts) — update it there.
    case managed
    /// The user chose to ignore this app.
    case ignored

    public var displayName: String {
        switch self {
        case .updateAvailable: "Update available"
        case .possiblyNewer: "Possibly newer"
        case .upToDate: "Up to date"
        case .unknown: "Unknown"
        case .unsupported: "Unsupported"
        case .system: "Updated with macOS"
        case .managed: "Updated by MacPorts"
        case .ignored: "Ignored"
        }
    }
}

public enum Confidence: Int, Codable, Sendable, Comparable, CustomStringConvertible {
    case low = 0
    case medium = 1
    case high = 2

    public static func < (lhs: Confidence, rhs: Confidence) -> Bool { lhs.rawValue < rhs.rawValue }

    public var description: String {
        switch self {
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        }
    }
}

/// The outcome of checking one app.
public struct AppCheckResult: Identifiable, Sendable, Codable {
    public var id: String { app.id }
    public var app: InstalledApp
    /// Every source's answer, most trusted first.
    public var candidates: [VersionCandidate]
    /// The answer the status is based on.
    public var best: VersionCandidate?
    public var status: UpdateStatus
    public var confidence: Confidence
    /// One or two sentences on why, shown in the detail view.
    public var explanation: String
    /// Matches the user rejected for this app, kept so they can be undone.
    public var rejected: [VersionCandidate] = []

    public init(
        app: InstalledApp,
        candidates: [VersionCandidate],
        best: VersionCandidate?,
        status: UpdateStatus,
        confidence: Confidence,
        explanation: String
    ) {
        self.app = app
        self.candidates = candidates
        self.best = best
        self.status = status
        self.confidence = confidence
        self.explanation = explanation
    }

    public var availableVersion: String? { best?.version }

    /// Matches worth a look: the answer came from an app-name match or a
    /// guess that the user has not confirmed.
    public var needsReview: Bool {
        guard status != .ignored, let best else { return false }
        return best.matchStrength <= .name
    }
}

/// A Homebrew formula (command-line tool).
public struct CLIToolResult: Identifiable, Sendable, Codable, Hashable {
    public var id: String { name }
    public var name: String
    public var installedVersion: String
    public var latestVersion: String
    public var isOutdated: Bool
    public var isPinned: Bool
    public var summary: String?
    public var homepage: URL?

    public init(
        name: String,
        installedVersion: String,
        latestVersion: String,
        isOutdated: Bool,
        isPinned: Bool,
        summary: String? = nil,
        homepage: URL? = nil
    ) {
        self.name = name
        self.installedVersion = installedVersion
        self.latestVersion = latestVersion
        self.isOutdated = isOutdated
        self.isPinned = isPinned
        self.summary = summary
        self.homepage = homepage
    }
}

/// A problem a source ran into; shown, never fatal.
public struct SourceIssue: Sendable, Codable, Hashable {
    public var source: UpdateSource
    public var message: String
    public var appID: String?

    public init(source: UpdateSource, message: String, appID: String? = nil) {
        self.source = source
        self.message = message
        self.appID = appID
    }
}
