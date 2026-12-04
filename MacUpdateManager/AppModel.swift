import Foundation
import Observation
import UpdateKit

/// What the window shows: the last check and the user's filters.
@MainActor
@Observable
final class AppModel {
    enum Section: String, CaseIterable, Identifiable, Hashable {
        case updates = "Updates"
        case all = "All Apps"
        case unsupported = "Unsupported"
        case tools = "Command-Line Tools"

        var id: Self { self }

        var symbol: String {
            switch self {
            case .updates: "arrow.down.circle"
            case .all: "square.grid.2x2"
            case .unsupported: "questionmark.circle"
            case .tools: "terminal"
            }
        }
    }

    private(set) var run: CheckRun?
    private(set) var tools: [CLIToolResult] = []
    private(set) var toolsError: String?
    private(set) var isChecking = false

    var section: Section = .updates
    var searchText = ""
    var selection: AppCheckResult.ID?
    var sortOrder = [KeyPathComparator(\AppCheckResult.statusRank), KeyPathComparator(\AppCheckResult.app.name)]

    var lastChecked: Date? { run?.checkedAt }
    var issues: [SourceIssue] { run?.issues ?? [] }

    var updateCount: Int { (run?.results ?? []).filter { $0.status.isActionable }.count }
    var unsupportedCount: Int { run?.count(.unsupported) ?? 0 }
    var outdatedToolCount: Int { tools.filter(\.isOutdated).count }

    /// Rows for the selected sidebar section, search applied.
    var visibleResults: [AppCheckResult] {
        let all = run?.results ?? []
        let inSection: [AppCheckResult] = switch section {
        case .updates: all.filter { $0.status.isActionable }
        case .all: all
        case .unsupported: all.filter { $0.status == .unsupported || $0.status == .unknown }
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
        return run?.results.first { $0.id == selection }
    }

    func checkIfNeeded() async {
        if run == nil { await check() }
    }

    func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }

        // Disk scanning and catalog parsing stay off the main thread.
        let appsTask = Task.detached(priority: .userInitiated) { () -> CheckRun in
            let inventory = InventoryScanner().scan()
            return await UpdateChecker.standard().check(inventory)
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
        if let selection, run?.results.contains(where: { $0.id == selection }) != true {
            self.selection = nil
        }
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
        }
    }

    var installedText: String { app.displayVersion ?? "—" }
    var availableText: String { best?.version ?? "—" }
    var sourceText: String { best?.source.displayName ?? "—" }
    var confidenceRank: Int { best == nil ? -1 : confidence.rawValue }
}
