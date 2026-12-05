import AppKit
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
        case history = "History"
        case tools = "Command-Line Tools"

        var id: Self { self }

        var symbol: String {
            switch self {
            case .updates: "arrow.down.circle"
            case .review: "checkmark.seal"
            case .all: "square.grid.2x2"
            case .unsupported: "questionmark.circle"
            case .ignored: "eye.slash"
            case .history: "clock.arrow.circlepath"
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

    // Installing
    enum InstallState: Equatable {
        case queued
        case running(InstallStage)
        case done(String)
        /// Opened in Installer or the App Store for you to finish.
        case handedOff(String)
        case failed(String)

        var isPending: Bool {
            switch self {
            case .queued, .running: true
            case .done, .handedOff, .failed: false
            }
        }
    }

    private(set) var installStates: [String: InstallState] = [:]
    private(set) var installedCasks: Set<String> = []
    private(set) var history = UpdateHistory.load()
    private(set) var isInstalling = false
    var alertMessage: String?
    private var queue: [UpdatePlan] = []
    private var engine = UpdateEngine()

    /// A pending "installer signed by another developer" question.
    struct SignerQuestion: Identifiable {
        let id = UUID()
        let mismatch: SignerMismatch
        let reply: CheckedContinuation<SignerDecision, Never>
    }

    private(set) var signerQuestion: SignerQuestion?

    /// App Management (Privacy & Security), needed to replace other
    /// developers' apps. Nil until checked.
    private(set) var appManagement: AppManagementPermission.Status?

    // Background agent (Phase 4)
    let settings = AppSettings()
    @ObservationIgnored private(set) var agent: BackgroundAgent!
    /// Apple's Software Update list, for information only.
    private(set) var macOSUpdates: [MacOSUpdate] = []
    /// Opens the main window; set by a view that has `openWindow`.
    @ObservationIgnored var openMainWindowAction: (() -> Void)?

    var section: Section = .updates
    var searchText = ""
    var selection: AppCheckResult.ID?
    var historySelection: HistoryEntry.ID?

    var selectedHistoryEntry: HistoryEntry? {
        history.entries.first { $0.id == historySelection }
    }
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
        agent = BackgroundAgent(model: self)
    }

    // MARK: Background agent

    enum CheckReason { case launch, schedule }

    /// Updates for the menu bar: real updates first, then guesses, and apps
    /// installed since the last check you started.
    var menuBarUpdates: [AppCheckResult] {
        results.filter { $0.status.isActionable || installStates[$0.id] != nil }
            .sorted { ($0.statusRank, $0.app.name) < ($1.statusRank, $1.app.name) }
    }

    /// App updates (not guesses) waiting, for the menu bar badge.
    var pendingCount: Int { results.filter { $0.status == .updateAvailable }.count }

    /// Starts scheduled checks, the folder watcher and the first check.
    func startAgentIfNeeded() {
        agent.start()
    }

    /// A check started by the agent: refreshes everything, announces new
    /// updates once (not during quiet hours or while you're using the app),
    /// and installs what you opted in to.
    func backgroundCheck(reason: CheckReason) async {
        guard !isChecking, !isInstalling, !isUpgradingTools else { return }
        if reason == .launch, run != nil { return }
        await check(keepFinished: true)
        settings.lastBackgroundCheck = Date()
        if reason == .launch, appManagement == nil { await checkAppManagement() }
        if let list = try? await MacOSUpdate.fetch() { macOSUpdates = list }

        let fresh = NotificationPlanner.newUpdates(in: results, preferences: preferences, alreadyNotified: settings.notifiedKeys)
        let freshFormulae = tools.filter {
            $0.isOutdated && !$0.isPinned && !settings.notifiedKeys.contains("brew:\($0.name)@\($0.latestVersion)")
        }
        if let notice = NotificationPlanner.notice(for: fresh, formulae: freshFormulae) {
            if NSApp.isActive {
                // You're looking at the list already.
                settings.notifiedKeys.formUnion(notice.keys)
            } else if settings.notificationsEnabled, !settings.isQuietNow {
                agent.post(notice)
                settings.notifiedKeys.formUnion(notice.keys)
            }
            // During quiet hours nothing is marked, so the next check announces it.
        }

        let automatic = AutoInstallPolicy.plans(for: results, planner: UpdatePlanner(installedCasks: installedCasks), preferences: preferences)
        if !automatic.isEmpty { install(automatic) }
        if settings.autoUpgradeFormulae, !upgradableTools.isEmpty { upgradeTools(upgradableTools) }
    }

    /// Re-checks only the app bundles FSEvents reported as changed.
    func rescan(_ paths: Set<String>) async {
        guard var current = run, !isChecking, !isInstalling else { return }
        let prefs = preferences
        let (partial, inventory) = await Task.detached(priority: .utility) { () -> (CheckRun?, Inventory) in
            let inventory = InventoryScanner().scan()
            let changed = inventory.apps.filter { paths.contains($0.path) }
            guard !changed.isEmpty else { return (nil, inventory) }
            let run = await UpdateChecker.standard(preferences: prefs)
                .check(Inventory(apps: changed, installedCaskTokens: inventory.installedCaskTokens))
            return (run, inventory)
        }.value
        let present = Set(inventory.apps.map(\.path))
        current.results.removeAll { paths.contains($0.app.path) || !present.contains($0.app.path) }
        current.results += partial?.results ?? []
        run = current
        installedCasks = inventory.installedCaskTokens
    }

    func refreshMacOSUpdates() async {
        if let list = try? await MacOSUpdate.fetch() { macOSUpdates = list }
    }

    // MARK: Windows and the Dock

    func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        openMainWindowAction?()
        NSApp.activate(ignoringOtherApps: true)
    }

    func mainWindowOpened() {
        NSApp.setActivationPolicy(.regular)
    }

    /// With the menu bar item shown, the app keeps running in the menu bar.
    func mainWindowClosed() {
        if settings.showInMenuBar, settings.hideDockIconWhenClosed {
            NSApp.setActivationPolicy(.accessory)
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

    /// Asks whether to open an installer package signed by someone other
    /// than the app's developer (remembered answers skip the question).
    func askSigner(_ mismatch: SignerMismatch) async -> SignerDecision {
        if preferences[mismatch.app].trustedPackageSigners.contains(mismatch.signerTeam) { return .allowAlways }
        let decision = await withCheckedContinuation { (reply: CheckedContinuation<SignerDecision, Never>) in
            signerQuestion = SignerQuestion(mismatch: mismatch, reply: reply)
        }
        if decision == .allowAlways {
            update(mismatch.app, recheck: false) { $0.trustedPackageSigners.insert(mismatch.signerTeam) }
        }
        return decision
    }

    func answerSigner(_ decision: SignerDecision) {
        guard let question = signerQuestion else { return }
        signerQuestion = nil
        question.reply.resume(returning: decision)
    }

    func forgetSigner(_ team: String, for app: InstalledApp) {
        update(app, recheck: false) { $0.trustedPackageSigners.remove(team) }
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
        // Apps updated (or failed) since the last check you started stay in
        // the list, so their result can be read.
        case .updates: results.filter { $0.status.isActionable || installStates[$0.id] != nil }
        case .review: results.filter(\.needsReview)
        case .all: results
        case .unsupported: results.filter { $0.status == .unsupported || $0.status == .unknown }
        case .ignored: results.filter { $0.status == .ignored }
        case .tools, .history: []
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
        startAgentIfNeeded()
    }

    // MARK: Uninstalling

    struct UninstallRequest: Identifiable {
        let id = UUID()
        let plan: UninstallPlan
    }

    private(set) var uninstallRequest: UninstallRequest?
    private(set) var isPreparingUninstall = false

    /// Works out what uninstalling would remove, then asks (UninstallSheet).
    func prepareUninstall(_ result: AppCheckResult) {
        guard !result.app.isAppleSystemApp, !isPreparingUninstall else { return }
        isPreparingUninstall = true
        let casks = installedCasks
        let cask = UninstallPlan.cask(for: result, installedCasks: casks)
        let uninstaller = Uninstaller(engine: engine)
        Task {
            let plan = await uninstaller.plan(for: result.app, cask: cask, installedCasks: casks)
            uninstallRequest = UninstallRequest(plan: plan)
            isPreparingUninstall = false
        }
    }

    func cancelUninstall() {
        uninstallRequest = nil
    }

    func uninstall(_ plan: UninstallPlan, removing leftovers: [Leftover]) {
        uninstallRequest = nil
        let id = plan.app.id
        installStates[id] = .running(.removing)
        let uninstaller = Uninstaller(engine: engine)
        Task {
            do {
                let outcome = try await uninstaller.uninstall(plan, removing: leftovers)
                run?.results.removeAll { $0.app.path == plan.app.path }
                installStates[id] = nil
                if selection == id { selection = nil }
                alertMessage = outcome.message
            } catch {
                installStates[id] = .failed(error.localizedDescription)
            }
            history = UpdateHistory.load()
        }
    }

    /// `brew uninstall --formula`; Homebrew refuses if others depend on it.
    func uninstallTool(_ tool: CLIToolResult) {
        toolStates[tool.name] = .running(.removing)
        Task {
            do {
                try await HomebrewFormulae().uninstall(tool.name)
                toolStates[tool.name] = nil
                tools.removeAll { $0.name == tool.name }
            } catch {
                toolStates[tool.name] = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Homebrew formulae

    /// Per-formula upgrade progress, keyed by formula name.
    private(set) var toolStates: [String: InstallState] = [:]
    private(set) var isUpgradingTools = false

    var upgradableTools: [CLIToolResult] {
        tools.filter { $0.isOutdated && !$0.isPinned && toolStates[$0.name]?.isPending != true }
    }

    /// Upgrades formulae one at a time so each row shows its own result.
    func upgradeTools(_ list: [CLIToolResult]) {
        let queue = list.filter { toolStates[$0.name]?.isPending != true }
        guard !queue.isEmpty else { return }
        for tool in queue { toolStates[tool.name] = .queued }
        Task {
            isUpgradingTools = true
            let formulae = HomebrewFormulae()
            var history = UpdateHistory.load()
            for tool in queue {
                toolStates[tool.name] = .running(.runningHomebrew)
                do {
                    try await formulae.upgrade([tool.name])
                    toolStates[tool.name] = .done("Upgraded to \(tool.latestVersion) with Homebrew.")
                    history.record(HistoryEntry(appName: tool.name, bundleIdentifier: nil, appPath: "brew:\(tool.name)",
                                                fromVersion: tool.installedVersion, toVersion: tool.latestVersion,
                                                method: "brew upgrade --formula \(tool.name)"))
                } catch {
                    toolStates[tool.name] = .failed(error.localizedDescription)
                }
            }
            try? history.save()
            self.history = UpdateHistory.load()
            if let list = try? await formulae.installed() { tools = list }
            isUpgradingTools = false
        }
    }

    // MARK: App Management permission

    /// Tests the permission (macOS shows its prompt the first time).
    @discardableResult
    func checkAppManagement() async -> AppManagementPermission.Status {
        let apps = results.map(\.app)
        let status = await Task.detached(priority: .utility) { AppManagementPermission.probe(apps: apps) }.value
        appManagement = status
        return status
    }

    func openAppManagementSettings() {
        if !AppManagementPermission.openSettings() {
            alertMessage = "Open System Settings › Privacy & Security › App Management and turn on Mac Update Manager."
        }
    }

    /// Whether any queued plan replaces an app bundle itself (downloads),
    /// as opposed to Homebrew, the App Store or Installer doing it.
    func needsAppManagement(_ plans: [UpdatePlan]) -> Bool {
        plans.contains { plan in
            switch plan.method {
            case .download, .githubRelease: true
            default: false
            }
        }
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

    /// `keepFinished` leaves finished installs' results on screen (the
    /// check that follows an install); a check you start clears them.
    func check(keepFinished: Bool = false) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        if !keepFinished {
            installStates = installStates.filter { $0.value.isPending }
            toolStates = toolStates.filter { $0.value.isPending }
        }

        let prefs = preferences
        // Disk scanning and catalog parsing stay off the main thread.
        let appsTask = Task.detached(priority: .userInitiated) { () -> (CheckRun, Set<String>) in
            let inventory = InventoryScanner().scan()
            return (await UpdateChecker.standard(preferences: prefs).check(inventory), inventory.installedCaskTokens)
        }
        let toolsTask = Task.detached(priority: .utility) { () -> Result<[CLIToolResult], Error> in
            do { return .success(try await HomebrewFormulae().installed()) } catch { return .failure(error) }
        }

        (run, installedCasks) = await appsTask.value
        // Ignores and skips that are over (date passed, newer release out).
        if preferences.prune(using: results) {
            try? preferences.save()
        }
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

    // MARK: Installing

    func plan(for result: AppCheckResult) -> UpdatePlan? {
        UpdatePlanner(installedCasks: installedCasks).plan(result)
    }

    /// Updates that can be installed now: automatic, not already queued.
    var installablePlans: [UpdatePlan] {
        results.compactMap(plan(for:)).filter { plan in
            plan.method.isAutomatic && installStates[plan.id]?.isPending != true
        }
    }

    /// Queues updates; they install one at a time.
    func install(_ plans: [UpdatePlan]) {
        for plan in plans where installStates[plan.id]?.isPending != true {
            installStates[plan.id] = .queued
            queue.append(plan)
        }
        guard !isInstalling, !queue.isEmpty else { return }
        Task { await drainQueue() }
    }

    func cancelQueued() {
        for plan in queue { installStates[plan.id] = nil }
        queue.removeAll()
    }

    private func drainQueue() async {
        isInstalling = true
        var installedAny = false
        while !queue.isEmpty {
            let plan = queue.removeFirst()
            let id = plan.id
            installStates[id] = .running(.preparing)
            do {
                let outcome = try await engine.install(plan) { stage in
                    Task { @MainActor [weak self] in
                        guard let self, case .running = self.installStates[id] else { return }
                        self.installStates[id] = .running(stage)
                    }
                }
                installStates[id] = outcome.handedOff ? .handedOff(outcome.message) : .done(outcome.message)
                installedAny = true
            } catch {
                installStates[id] = .failed(error.localizedDescription)
            }
            history = UpdateHistory.load()
        }
        isInstalling = false
        if installedAny { await check(keepFinished: true) }
    }

    func restore(_ entry: HistoryEntry) async {
        do {
            alertMessage = try await engine.restore(entry)
        } catch {
            alertMessage = "Could not restore \(entry.appName): \(error.localizedDescription)"
        }
        history = UpdateHistory.load()
        await check()
    }

    func reloadHistory() { history = UpdateHistory.load() }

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

    // MARK: GitHub token

    /// Whether a token is saved in the Keychain (environment tokens aside).
    private(set) var hasGitHubToken = GitHubToken.keychainToken() != nil
    private(set) var gitHubTokenMessage: String?
    private(set) var isVerifyingGitHubToken = false

    /// Checks the token with GitHub, then keeps it in the Keychain.
    func saveGitHubToken(_ token: String) async {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        isVerifyingGitHubToken = true
        defer { isVerifyingGitHubToken = false }
        do {
            let status = try await GitHubToken.verify(token)
            try GitHubToken.save(token)
            hasGitHubToken = true
            gitHubTokenMessage = Self.describe(status, prefix: "Saved.")
        } catch {
            gitHubTokenMessage = error.localizedDescription
        }
    }

    func testGitHubToken() async {
        guard let token = GitHubToken.current() else { return }
        isVerifyingGitHubToken = true
        defer { isVerifyingGitHubToken = false }
        do {
            gitHubTokenMessage = Self.describe(try await GitHubToken.verify(token), prefix: "Working.")
        } catch {
            gitHubTokenMessage = error.localizedDescription
        }
    }

    func removeGitHubToken() {
        GitHubToken.delete()
        hasGitHubToken = false
        gitHubTokenMessage = "Removed. GitHub is checked without a token again."
    }

    private static func describe(_ status: GitHubToken.Status, prefix: String) -> String {
        let who = status.login.map { " Signed in as \($0)." } ?? ""
        return "\(prefix)\(who) \(status.remaining.formatted()) of \(status.limit.formatted()) API requests left this hour."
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
