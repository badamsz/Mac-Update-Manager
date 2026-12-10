import Foundation

/// The sidebar's sections.
public enum LibrarySection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case updates = "Updates"
    case review = "Needs Review"
    case all = "All Apps"
    case unsupported = "Unsupported"
    case ignored = "Ignored"
    case history = "History"
    case tools = "Command-Line Tools"
    case ports = "Ports"

    public var id: Self { self }
}

extension UpdateStatus {
    /// Shown in the Updates list.
    public var isActionable: Bool { self == .updateAvailable || self == .possiblyNewer }

    /// Sort order everywhere: updates first.
    public var rank: Int {
        switch self {
        case .updateAvailable: 0
        case .possiblyNewer: 1
        case .unknown: 2
        case .unsupported: 3
        case .upToDate: 4
        case .system: 5
        case .managed: 6
        case .ignored: 7
        }
    }
}

extension AppCheckResult {
    public var statusRank: Int { status.rank }
    public var installedText: String { app.displayVersion ?? "—" }
    public var availableText: String { best?.version ?? "—" }
    public var sourceText: String { best?.source.displayName ?? "—" }
    public var confidenceRank: Int { best == nil ? -1 : confidence.rawValue }
}

/// Which results each list shows: the sidebar sections, search, the menu
/// bar, and the counts beside them.
public enum ResultList {
    /// A section's rows, unsorted. `keeping` are apps with an install result
    /// to show (updated or failed since the last check the user started);
    /// they stay in Updates even when no longer actionable.
    public static func results(_ results: [AppCheckResult], in section: LibrarySection,
                               search: String = "", keeping: Set<String> = []) -> [AppCheckResult] {
        let inSection: [AppCheckResult] = switch section {
        case .updates: results.filter { $0.status.isActionable || keeping.contains($0.id) }
        case .review: results.filter(\.needsReview)
        case .all: results
        case .unsupported: results.filter { $0.status == .unsupported || $0.status == .unknown }
        case .ignored: results.filter { $0.status == .ignored }
        case .tools, .ports, .history: []
        }
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return inSection }
        return inSection.filter {
            $0.app.name.localizedCaseInsensitiveContains(query)
                || ($0.app.bundleIdentifier ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    /// Formulae matching the search, outdated first, then by name.
    public static func tools(_ tools: [CLIToolResult], search: String = "") -> [CLIToolResult] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let list = query.isEmpty ? tools : tools.filter { $0.name.localizedCaseInsensitiveContains(query) }
        return list.sorted { ($0.isOutdated ? 0 : 1, $0.name) < ($1.isOutdated ? 0 : 1, $1.name) }
    }

    /// Ports matching the search, outdated first, then by name.
    public static func ports(_ ports: [PortResult], search: String = "") -> [PortResult] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let list = query.isEmpty ? ports : ports.filter { $0.name.localizedCaseInsensitiveContains(query) }
        return list.sorted { ($0.isOutdated ? 0 : 1, $0.name) < ($1.isOutdated ? 0 : 1, $1.name) }
    }

    /// The menu bar's list: updates first, then guesses, then installed ones.
    public static func menuBar(_ results: [AppCheckResult], keeping: Set<String> = []) -> [AppCheckResult] {
        self.results(results, in: .updates, keeping: keeping)
            .sorted { ($0.statusRank, $0.app.name) < ($1.statusRank, $1.app.name) }
    }

    /// The numbers beside the sidebar sections and on the menu bar icon.
    public struct Counts: Equatable, Sendable {
        public var updates = 0
        public var review = 0
        public var unsupported = 0
        public var ignored = 0
        public var outdatedTools = 0
        public var outdatedPorts = 0
        /// Real updates only (no guesses), for the menu bar badge.
        public var pending = 0

        public init(results: [AppCheckResult], tools: [CLIToolResult], ports: [PortResult] = []) {
            for r in results {
                if r.status.isActionable { updates += 1 }
                if r.status == .updateAvailable { pending += 1 }
                if r.needsReview { review += 1 }
                if r.status == .unsupported || r.status == .unknown { unsupported += 1 }
                if r.status == .ignored { ignored += 1 }
            }
            outdatedTools = tools.filter(\.isOutdated).count
            outdatedPorts = ports.filter(\.isOutdated).count
        }
    }
}

extension CheckRun {
    /// A run with some apps re-checked: results for `changed` paths are
    /// replaced by `partial`'s, and apps no longer on disk (`present`) are
    /// dropped.
    public func merging(_ partial: CheckRun?, changed: Set<String>, present: Set<String>) -> CheckRun {
        var merged = self
        merged.results.removeAll { changed.contains($0.app.path) || !present.contains($0.app.path) }
        merged.results += partial?.results ?? []
        return merged
    }
}

extension UpdatePlan {
    /// Mac Update Manager itself replaces the app bundle (rather than
    /// Homebrew, the App Store or Installer), so App Management is needed.
    public var replacesBundle: Bool {
        switch method {
        case .download, .githubRelease: true
        default: false
        }
    }
}

extension NotificationPlanner {
    /// What to do with a notice after a background check.
    public enum Delivery: Equatable, Sendable {
        /// Post it, and remember its updates as announced.
        case post
        /// Don't post; the user is looking at the list, so count them as seen.
        case markSeen
        /// Don't post or mark; the next check announces them (quiet hours,
        /// notifications off).
        case hold
    }

    public static func delivery(appIsActive: Bool, notificationsEnabled: Bool, quietNow: Bool) -> Delivery {
        if appIsActive { return .markSeen }
        return notificationsEnabled && !quietNow ? .post : .hold
    }
}
