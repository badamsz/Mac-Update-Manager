import AppKit
import Foundation
import Observation
import UpdateKit

/// What the window and the menu bar show: the last check, the user's
/// per-app decisions, the job queues and the current filters.
///
/// The model is split by concern: this file holds the state, checking and
/// per-app decisions; `AppModel+Installing`, `+Uninstalling`, `+Tools` and
/// `+Background` hold the rest. Decisions that don't need the UI live in
/// UpdateKit (`ResultList`, `WorkQueue`, `NotificationPlanner`…) with tests.
/// Stored properties set from those files are `var`; views only read them.
@MainActor
@Observable
final class AppModel {
    typealias Section = LibrarySection
    typealias InstallState = WorkState

    // MARK: Check results and preferences

    private(set) var run: CheckRun?
    var tools: [CLIToolResult] = []
    private(set) var toolsError: String?
    /// MacPorts, when it's installed (the Ports section only shows then).
    var macPorts = MacPorts.locate()
    var ports: [PortResult] = []
    var portsError: String?
    /// When the ports tree was last synced; `port outdated` only knows
    /// about versions the tree has.
    var portsLastSync: Date?
    private(set) var isChecking = false
    private(set) var preferences = Preferences()
    private(set) var preferencesError: String?
    var installedCasks: Set<String> = []
    var history = UpdateHistory.load()
    /// A message for an alert (results of restores, uninstalls, errors).
    var alertMessage: String?

    // MARK: Jobs (see AppModel+Installing, +Tools, +Uninstalling)

    /// App installs and uninstalls, keyed by app ID.
    var installs = WorkQueue<String, UpdatePlan>()
    var isInstalling = false
    /// Formula upgrades and uninstalls, keyed by formula name.
    var toolJobs = WorkQueue<String, CLIToolResult>()
    var isUpgradingTools = false
    /// Port upgrades and uninstalls, keyed by port name.
    var portJobs = WorkQueue<String, PortResult>()
    var isChangingPorts = false
    var isSyncingPorts = false
    var engine = UpdateEngine()
    var signerQuestion: SignerQuestion?
    /// "Quit these to continue?" before an update or removal.
    var quitQuestion: QuitQuestion?
    /// Installs started by the background agent: nobody is there to ask,
    /// so apps that are open are left alone (unless you quit without asking).
    var unattendedInstalls: Set<String> = []
    var uninstallRequest: UninstallRequest?
    var isPreparingUninstall = false

    // MARK: Updating Mac Update Manager itself (see AppModel+SelfUpdate)

    /// A newer release of this app on GitHub, from the last check.
    var appUpdate: SelfUpdate.Release?
    var isCheckingAppUpdate = false
    var appUpdateError: String?
    /// Shows the "new version" sheet.
    var showsAppUpdate = false

    // MARK: Background agent and permissions (see AppModel+Background)

    let settings = AppSettings()
    let github = GitHubTokenModel()
    @ObservationIgnored private(set) var agent: BackgroundAgent!
    /// Apple's Software Update list, for information only.
    var macOSUpdates: [MacOSUpdate] = []
    /// App Management (Privacy & Security); nil until checked.
    var appManagement: AppManagementPermission.Status?
    /// Opens the main window; set by a view that has `openWindow`.
    @ObservationIgnored var openMainWindowAction: (() -> Void)?

    // MARK: Filters and selection

    var section: Section = .updates
    var searchText = ""
    var selection: AppCheckResult.ID?
    var historySelection: HistoryEntry.ID?
    var sortOrder = [KeyPathComparator(\AppCheckResult.statusRank), KeyPathComparator(\AppCheckResult.app.name)]

    init() {
        do {
            preferences = try Preferences.load()
        } catch {
            preferencesError = "Could not read \(Preferences.defaultURL.path): \(error.localizedDescription)"
        }
        engine.confirmSigner = { [weak self] mismatch in
            await self?.askSigner(mismatch) ?? .deny
        }
        engine.confirmQuit = { [weak self] request in
            await self?.askQuit(request) ?? .cancel
        }
        agent = BackgroundAgent(model: self)
    }

    // MARK: Derived lists

    var results: [AppCheckResult] { run?.results ?? [] }
    var lastChecked: Date? { run?.checkedAt }
    var issues: [SourceIssue] { run?.issues ?? [] }
    var installStates: [String: InstallState] { installs.states }
    var toolStates: [String: InstallState] { toolJobs.states }
    var counts: ResultList.Counts { ResultList.Counts(results: results, tools: tools, ports: ports) }

    /// Apps with an install result to show stay in Updates.
    private var keeping: Set<String> { Set(installs.states.keys) }

    /// Rows for the selected sidebar section, search applied.
    var visibleResults: [AppCheckResult] {
        ResultList.results(results, in: section, search: searchText, keeping: keeping).sorted(using: sortOrder)
    }

    var visibleTools: [CLIToolResult] { ResultList.tools(tools, search: searchText) }
    var visiblePorts: [PortResult] { ResultList.ports(ports, search: searchText) }
    var menuBarUpdates: [AppCheckResult] { ResultList.menuBar(results, keeping: keeping) }

    var selectedResult: AppCheckResult? {
        guard let selection else { return nil }
        return results.first { $0.id == selection }
    }

    var selectedHistoryEntry: HistoryEntry? {
        history.entries.first { $0.id == historySelection }
    }

    func preference(for app: InstalledApp) -> AppPreference { preferences[app] }

    // MARK: Checking

    func checkIfNeeded() async {
        startAgentIfNeeded()
    }

    /// `keepFinished` leaves finished jobs' results on screen (the check that
    /// follows an install); a check you start clears them.
    func check(keepFinished: Bool = false) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        if !keepFinished {
            installs.clearFinished()
            toolJobs.clearFinished()
            portJobs.clearFinished()
        }

        let prefs = preferences
        // Disk scanning and catalog parsing stay off the main thread.
        let appsTask = Task.detached(priority: .userInitiated) { () -> (CheckRun, Set<String>) in
            let inventory = InventoryScanner().scan()
            return (await UpdateChecker.standard(preferences: prefs).check(inventory), inventory.installedCaskTokens)
        }
        let toolsTask = Task.detached(priority: .utility) { () -> Result<[CLIToolResult], Error> in
            do { return .success(try await Homebrew().installedFormulae()) } catch { return .failure(error) }
        }
        macPorts = MacPorts.locate()
        let portsTask = macPorts.map { macPorts in
            Task.detached(priority: .utility) { () -> Result<[PortResult], Error> in
                do { return .success(try await macPorts.ports()) } catch { return .failure(error) }
            }
        }

        (run, installedCasks) = await appsTask.value
        // Ignores and skips that are over (date passed, newer release out).
        if preferences.prune(using: results) {
            savePreferences()
        }
        switch await toolsTask.value {
        case let .success(list):
            tools = list
            toolsError = nil
        case let .failure(error):
            tools = []
            toolsError = error.localizedDescription
        }
        if let portsTask {
            applyPorts(await portsTask.value)
        } else {
            ports = []
            portsError = nil
        }
        if let selection, !results.contains(where: { $0.id == selection }) {
            self.selection = nil
        }
    }

    /// Replaces the run after a partial re-check (AppModel+Background) or an
    /// uninstall.
    func replaceRun(_ new: CheckRun, installedCasks casks: Set<String>? = nil) {
        run = new
        if let casks { installedCasks = casks }
    }

    func reloadHistory() { history = UpdateHistory.load() }

    // MARK: Per-app decisions

    /// Saves preferences; a failure shows under the list and is logged.
    func savePreferences() {
        do {
            try preferences.save()
            preferencesError = nil
        } catch {
            preferencesError = "Could not save preferences: \(error.localizedDescription)"
            Log.storage.error("Couldn't save preferences: \(error)")
        }
    }

    /// Changes one app's preferences, saves them, and updates the list.
    /// Decisions that only reweigh what is already known (ignore, confirm,
    /// reject) apply at once; ones that change where to look (channels,
    /// mappings) run a new check.
    func update(_ app: InstalledApp, recheck: Bool, _ change: (inout AppPreference) -> Void) {
        var pref = preferences[app]
        change(&pref)
        preferences[app] = pref
        savePreferences()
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
        if ignored { ignore(app, until: nil) } else { stopIgnoring(app) }
    }

    /// Ignores an app for good (`until` nil) or until a date.
    func ignore(_ app: InstalledApp, until: Date?) {
        update(app, recheck: false) { pref in
            pref.ignored = until == nil
            pref.ignoredUntil = until
        }
    }

    func stopIgnoring(_ app: InstalledApp) {
        update(app, recheck: false) { pref in
            pref.ignored = false
            pref.ignoredUntil = nil
        }
    }

    /// Skips one version for good or until a date; a newer release shows
    /// again and clears the skip.
    func skip(_ version: String, of app: InstalledApp, until: Date?) {
        update(app, recheck: false) { pref in
            pref.skippedVersions.removeAll { $0.matches(version) }
            pref.skippedVersions.append(VersionSkip(version: version, until: until))
        }
    }

    func unskip(_ version: String, of app: InstalledApp) {
        update(app, recheck: false) { $0.skippedVersions.removeAll { $0.matches(version) } }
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

    func setMuted(_ muted: Bool, for app: InstalledApp) {
        update(app, recheck: false) { $0.muted = muted }
    }

    func setAutoInstall(_ on: Bool, for app: InstalledApp) {
        update(app, recheck: false) { $0.autoInstall = on }
    }

    /// Apps you've set to install automatically.
    var autoInstallApps: [InstalledApp] {
        results.map(\.app).filter { preferences[$0].autoInstall }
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

    // MARK: Opening apps

    func launch(_ app: InstalledApp) {
        let url = URL(fileURLWithPath: app.path)
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                Task { @MainActor in self.alertMessage = "Could not open \(app.name): \(error.localizedDescription)" }
            }
        }
    }
}

extension LibrarySection {
    var symbol: String {
        switch self {
        case .updates: "arrow.down.circle"
        case .review: "checkmark.seal"
        case .all: "square.grid.2x2"
        case .unsupported: "questionmark.circle"
        case .ignored: "eye.slash"
        case .history: "clock.arrow.circlepath"
        case .tools: "terminal"
        case .ports: "shippingbox"
        }
    }
}

extension UpdateStatus {
    var symbol: String {
        switch self {
        case .updateAvailable: "arrow.down.circle.fill"
        case .possiblyNewer: "questionmark.diamond.fill"
        case .upToDate: "checkmark.circle.fill"
        case .unknown: "exclamationmark.circle"
        case .unsupported: "circle.dashed"
        case .system: "apple.logo"
        case .managed: "shippingbox"
        case .ignored: "eye.slash"
        }
    }
}
