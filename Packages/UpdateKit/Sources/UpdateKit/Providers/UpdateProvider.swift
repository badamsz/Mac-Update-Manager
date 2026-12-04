import Foundation

/// What one source found for a set of apps.
public struct ProviderReport: Sendable {
    /// Candidates keyed by `InstalledApp.id`.
    public var candidates: [String: [VersionCandidate]]
    public var issues: [SourceIssue]

    public init(candidates: [String: [VersionCandidate]] = [:], issues: [SourceIssue] = []) {
        self.candidates = candidates
        self.issues = issues
    }

    mutating func add(_ candidate: VersionCandidate, for app: InstalledApp) {
        candidates[app.id, default: []].append(candidate)
    }
}

/// A source of version information for installed apps.
public protocol UpdateProvider: Sendable {
    var source: UpdateSource { get }
    /// Looks up every app this source can identify. Never throws: problems
    /// go into the report so one broken feed doesn't stop the check.
    func check(_ inventory: Inventory) async -> ProviderReport
}

/// The running macOS version, for Sparkle's minimum-system checks.
public enum SystemVersion {
    /// Empty off macOS, which turns the minimum-system checks off.
    public static var current: String {
        #if os(macOS)
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        #else
        return ""
        #endif
    }
}
