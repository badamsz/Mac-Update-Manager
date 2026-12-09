import AppKit
import Foundation
import UpdateKit

/// The menu-bar agent's side of the model: background checks, partial
/// re-checks, macOS updates, and the window/Dock behaviour.
extension AppModel {
    enum CheckReason { case launch, schedule }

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
        await refreshMacOSUpdates()
        if settings.checkAppUpdates { await checkForAppUpdate(userInitiated: false) }

        let fresh = NotificationPlanner.newUpdates(in: results, preferences: preferences, alreadyNotified: settings.notifiedKeys)
        let freshFormulae = tools.filter {
            $0.isOutdated && !$0.isPinned && !settings.notifiedKeys.contains(NotificationPlanner.key($0))
        }
        if let notice = NotificationPlanner.notice(for: fresh, formulae: freshFormulae) {
            switch NotificationPlanner.delivery(appIsActive: NSApp.isActive, notificationsEnabled: settings.notificationsEnabled,
                                                quietNow: settings.isQuietNow) {
            case .post:
                agent.post(notice)
                settings.notifiedKeys.formUnion(notice.keys)
            case .markSeen:
                settings.notifiedKeys.formUnion(notice.keys)
            case .hold:
                break
            }
        }

        let automatic = AutoInstallPolicy.plans(for: results, planner: UpdatePlanner(installedCasks: installedCasks), preferences: preferences)
        if !automatic.isEmpty { install(automatic, unattended: true) }
        if settings.autoUpgradeFormulae, !upgradableTools.isEmpty { upgradeTools(upgradableTools) }
    }

    /// Announces a new version of this app once, like other updates.
    func announceAppUpdate(_ release: SelfUpdate.Release) {
        let key = "\(SelfUpdate.bundleIdentifier)@\(release.version)"
        guard !settings.notifiedKeys.contains(key) else { return }
        switch NotificationPlanner.delivery(appIsActive: NSApp.isActive, notificationsEnabled: settings.notificationsEnabled,
                                            quietNow: settings.isQuietNow) {
        case .post:
            agent.postAppUpdate(version: release.version)
            settings.notifiedKeys.insert(key)
        case .markSeen:
            settings.notifiedKeys.insert(key)
        case .hold:
            break
        }
    }

    /// Re-checks only the app bundles FSEvents reported as changed.
    func rescan(_ paths: Set<String>) async {
        guard let current = run, !isChecking, !isInstalling else { return }
        let prefs = preferences
        let (partial, inventory) = await Task.detached(priority: .utility) { () -> (CheckRun?, Inventory) in
            let inventory = InventoryScanner().scan()
            let changed = inventory.apps.filter { paths.contains($0.path) }
            guard !changed.isEmpty else { return (nil, inventory) }
            let run = await UpdateChecker.standard(preferences: prefs)
                .check(Inventory(apps: changed, installedCaskTokens: inventory.installedCaskTokens))
            return (run, inventory)
        }.value
        replaceRun(current.merging(partial, changed: paths, present: Set(inventory.apps.map(\.path))),
                   installedCasks: inventory.installedCaskTokens)
    }

    func refreshMacOSUpdates() async {
        do {
            macOSUpdates = try await MacOSUpdate.fetch()
        } catch {
            Log.background.error("softwareupdate --list failed: \(error.localizedDescription)")
        }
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
}
