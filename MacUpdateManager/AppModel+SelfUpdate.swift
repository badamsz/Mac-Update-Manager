import AppKit
import Foundation
import UpdateKit

/// Updating Mac Update Manager itself from its GitHub releases. The update
/// goes through the normal install queue and checks (`SelfUpdate.plan`);
/// the engine leaves this app running and the queue relaunches it at the end.
extension AppModel {
    /// The running version ("0.2.0", or "0.3.0-beta.1" for a beta).
    var currentAppVersion: String {
        SelfUpdate.currentVersion(info: Bundle.main.infoDictionary ?? [:]) ?? "?"
    }

    /// Install progress or result of the self-update, if one was started.
    var appUpdateState: InstallState? { runningApp.flatMap { installs[$0.id] } }

    var appUpdateTransfer: TransferProgress? { runningApp.flatMap { installs.transfers[$0.id] } }

    /// This app as the inventory reads it.
    private var runningApp: InstalledApp? {
        InventoryScanner(searchRoots: [], caskroomRoots: []).readApp(at: Bundle.main.bundleURL)
    }

    /// Why this copy can't replace itself, if it can't: macOS runs apps
    /// opened straight from Downloads or a disk image from a read-only copy.
    var appUpdateBlocker: String? {
        let path = Bundle.main.bundlePath
        if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") {
            return "Move Mac Update Manager to your Applications folder and open it from there to update it."
        }
        return nil
    }

    /// Asks GitHub for a newer release. A check you start shows the result
    /// either way; a background one only announces a new version.
    func checkForAppUpdate(userInitiated: Bool) async {
        guard !isCheckingAppUpdate else { return }
        isCheckingAppUpdate = true
        defer { isCheckingAppUpdate = false }
        do {
            let found = try await SelfUpdate.check(
                current: currentAppVersion, includePrereleases: settings.appUpdateBetas,
                // A version you skipped still shows when you ask.
                skipped: userInitiated ? [] : settings.skippedAppVersions)
            appUpdate = found
            appUpdateError = nil
            if userInitiated {
                if found != nil {
                    showsAppUpdate = true
                } else {
                    alertMessage = "Mac Update Manager \(currentAppVersion) is the newest version."
                }
            } else if let found {
                announceAppUpdate(found)
            }
        } catch {
            appUpdateError = error.localizedDescription
            Log.checks.error("Self-update check failed: \(error.localizedDescription)")
            if userInitiated { alertMessage = "Couldn't check for a new version of Mac Update Manager. \(error.localizedDescription)" }
        }
    }

    /// Queues the update; when it's in place the app relaunches.
    func installAppUpdate() {
        showsAppUpdate = false
        guard let release = appUpdate else { return }
        if let blocker = appUpdateBlocker { alertMessage = blocker; return }
        guard let app = runningApp else {
            alertMessage = "Couldn't read this copy of Mac Update Manager."
            return
        }
        install([SelfUpdate.plan(release, for: app)])
    }

    func skipAppUpdate() {
        showsAppUpdate = false
        guard let release = appUpdate else { return }
        settings.skippedAppVersions.insert(release.version)
        appUpdate = nil
    }

    /// Starts the new copy once this process has quit, then quits.
    func relaunch(from path: String) {
        do {
            try RelaunchHelper.start(path: path)
            NSApp.terminate(nil)
        } catch {
            Log.install.error("Couldn't relaunch: \(error.localizedDescription)")
            alertMessage = "Mac Update Manager was updated. Quit and open it again to use the new version."
        }
    }
}
