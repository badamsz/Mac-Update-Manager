import Foundation
import Observation
import UpdateKit

/// What the window shows: the last check, the user's per-app decisions and
/// the current filters.
@MainActor
@Observable
final class AppModel {
    enum Section: String, CaseIterable, Identifiable, Hashable {
        case updates = "Updates"
        case review = "Needs Review"
        case all = "All Apps"
        case unsupported = "Unsupported"
        case ignored = "Ignored"
        case tools = "Command-Line Tools"

        var id: Self { self }

        var symbol: String {
            switch self {
            case .updates: "arrow.down.circle"
            case .review: "checkmark.seal"
            case .all: "square.grid.2x2"
            case .unsupported: "questionmark.circle"
            case .ignored: "eye.slash"
            case .tools: "terminal"
            }
        }
    }

    private(set) var run: CheckRun?
    private(set) var tools: [CLIToolResult] = []
    private(set) var toolsError: String?
    private(set) var isChecking = false
    private(set) var preferences = Preferences()
    private(set) var preferencesError: String?

    var section: Section = .updates
    var searchText = ""
    var selection: AppCheckResult.ID?
    var sortOrder = [KeyPathComparator(\AppCheckResult.statusRank), KeyPathComparator(\AppCheckResult.app.name)]

    init() {
        do {
            preferences = try Preferences.load()
        } catch {
            preferencesError = "Could not read \(Preferences.defaultURL.path): \(error.localizedDescription)"
        }
    }

    var lastChecked: Date? { run?.checkedAt }
    var issues: [SourceIssue] { run?.issues ?? [] }
    private var results: [AppCheckResult] { run?.results ?? [] }

    var updateCount: Int { results.filter { $0.status.isActionable }.count }
    var reviewCount: Int { results.filter(\.needsReview).count }
    var unsupportedCount: Int { results.filter { $0.status == .unsupported || $0.status == .unknown }.count }
    var ignoredCount: Int { run?.count(.ignored) ?? 0 }
    var outdatedToolCount: Int { tools.filter(\.isOutdated).count }

    /// Rows for the selected sidebar section, search applied.
    var visibleResults: [AppCheckResult] {
        let inSection: [AppCheckResult] = switch section {
        case .updates: results.filter { $0.status.isActionable }
        case .review: results.filter(\.needsReview)
        case .all: results
        case .unsupported: results.filter { $0.status == .unsupported || $0.status == .unknown }
        case .ignored: results.filter { $0.status == .ignored }
        case .tools: []
        }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let searched = query.isEmpty ? inSection : inSection.filter {
            $0.app.name.localizedCaseInsensitiveContains(query)
                || ($0.app.bundleIdentifier ?? "").localizedCaseInsensitiveContains(query)
        }
        return searched.sorted(using: sortOrder)
    }

    var visibleTools: [CLIToolResult] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let list = query.isEmpty ? tools : tools.filter { $0.name.localizedCaseInsensitiveContains(query) }
        // Outdated first, then by name.
        return list.sorted { ($0.isOutdated ? 0 : 1, $0.name) < ($1.isOutdated ? 0 : 1, $1.name) }
    }

    var selectedResult: AppCheckResult? {
        guard let selection else { return nil }
        return results.first { $0.id == selection }
    }

    func preference(for app: InstalledApp) -> AppPreference { preferences[app] }

    // MARK: Checking

    func checkIfNeeded() async {
        if run == nil { await check() }
    }

    func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }

        let prefs = preferences
        // Disk scanning and catalog parsing stay off the main thread.
        let appsTask = Task.detached(priority: .userInitiated) { () -> CheckRun in
            let inventory = InventoryScanner().scan()
            return await UpdateChecker.standard(preferences: prefs).check(inventory)
        }
        let toolsTask = Task.detached(priority: .utility) { () -> Result<[CLIToolResult], Error> in
            do { return .success(try await HomebrewFormulae().installed()) } catch { return .failure(error) }
        }

        run = await appsTask.value
        switch await toolsTask.value {
        case let .success(list):
            tools = list
            toolsError = nil
        case let .failure(error):
            tools = []
            toolsError = error.localizedDescription
        }
        if let selection, !results.contains(where: { $0.id == selection }) {
            self.selection = nil
        }
    }

    // MARK: Per-app decisions

    /// Changes one app's preferences, saves them, and updates the list.
    /// Decisions that only reweigh what is already known (ignore, confirm,
    /// reject) apply at once; ones that change where to look (channels,
    /// mappings) run a new check.
    private func update(_ app: InstalledApp, recheck: Bool, _ change: (inout AppPreference) -> Void) {
        var pref = preferences[app]
        change(&pref)
        preferences[app] = pref
        do {
            try preferences.save()
            preferencesError = nil
        } catch {
            preferencesError = "Could not save preferences: \(error.localizedDescription)"
        }
        if recheck {
            Task { await check() }
        } else {
            reresolve(app)
        }
    }

    private func reresolve(_ app: InstalledApp) {
        guard var current = run, let index = current.results.firstIndex(where: { $0.id == app.id }) else { return }
        let old = current.results[index]
        let checker = UpdateChecker(providers: [], preferences: preferences)
        current.results[index] = checker.resolve(app, candidates: old.candidates + old.rejected)
        run = current
    }

    func setIgnored(_ ignored: Bool, for app: InstalledApp) {
        update(app, recheck: false) { $0.ignored = ignored }
    }

    func confirm(_ candidate: VersionCandidate, for app: InstalledApp) {
        update(app, recheck: false) {
            $0.confirmedMatches.insert(candidate.matchKey)
            $0.rejectedMatches.remove(candidate.matchKey)
        }
    }

    func reject(_ candidate: VersionCandidate, for app: InstalledApp) {
        update(app, recheck: false) {
            $0.rejectedMatches.insert(candidate.matchKey)
            $0.confirmedMatches.remove(candidate.matchKey)
        }
    }

    func undoReject(_ candidate: VersionCandidate, for app: InstalledApp) {
        update(app, recheck: false) { $0.rejectedMatches.remove(candidate.matchKey) }
    }

    func setBetaChannel(_ beta: Bool, for app: InstalledApp) {
        update(app, recheck: true) { pref in
            if beta { pref.channels.insert("beta") } else { pref.channels.remove("beta") }
        }
    }

    func setMappings(github: String, tagPrefix: String, cask: String, for app: InstalledApp) {
        func clean(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        update(app, recheck: true) {
            $0.githubRepository = clean(github).map(Self.normalizeRepository)
            $0.githubTagPrefix = clean(tagPrefix)
            $0.caskToken = clean(cask)
        }
    }

    /// Accepts "owner/repo" or a github.com URL.
    static func normalizeRepository(_ input: String) -> String {
        if let url = URL(string: input), let found = RepositoryHint.parse(url) { return found.repository }
        return input.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

extension UpdateStatus {
    /// Shown in the Updates list.
    var isActionable: Bool { self == .updateAvailable || self == .possiblyNewer }

    var symbol: String {
        switch self {
        case .updateAvailable: "arrow.down.circle.fill"
        case .possiblyNewer: "questionmark.diamond.fill"
        case .upToDate: "checkmark.circle.fill"
        case .unknown: "exclamationmark.circle"
        case .unsupported: "circle.dashed"
        case .system: "apple.logo"
        case .ignored: "eye.slash"
        }
    }
}

extension AppCheckResult {
    /// Sort key: updates first.
    var statusRank: Int {
        switch status {
        case .updateAvailable: 0
        case .possiblyNewer: 1
        case .unknown: 2
        case .unsupported: 3
        case .upToDate: 4
        case .system: 5
        case .ignored: 6
        }
    }

    var installedText: String { app.displayVersion ?? "—" }
    var availableText: String { best?.version ?? "—" }
    var sourceText: String { best?.source.displayName ?? "—" }
    var confidenceRank: Int { best == nil ? -1 : confidence.rawValue }
}
