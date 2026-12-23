import Foundation
import Observation
import ServiceManagement
import UpdateKit

/// App-wide settings (Settings window), kept in UserDefaults. Per-app
/// choices live in preferences.json with the rest of `Preferences`.
@MainActor
@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    /// Hours between background checks.
    var checkIntervalHours: Int { didSet { defaults.set(checkIntervalHours, forKey: "checkIntervalHours") } }
    var notificationsEnabled: Bool { didSet { defaults.set(notificationsEnabled, forKey: "notificationsEnabled") } }
    var quietHoursEnabled: Bool { didSet { defaults.set(quietHoursEnabled, forKey: "quietHoursEnabled") } }
    var quietHours: QuietHours {
        didSet {
            defaults.set(quietHours.startMinute, forKey: "quietStart")
            defaults.set(quietHours.endMinute, forKey: "quietEnd")
        }
    }
    /// Upgrade outdated Homebrew formulae after background checks.
    var autoUpgradeFormulae: Bool { didSet { defaults.set(autoUpgradeFormulae, forKey: "autoUpgradeFormulae") } }
    /// Quit an app and its background processes for an update or removal
    /// without asking first. `mum` reads this too.
    var quitAppsWithoutAsking: Bool { didSet { defaults.set(quitAppsWithoutAsking, forKey: "quitAppsWithoutAsking") } }
    /// Force quit what doesn't quit when asked (and stop the background
    /// service behind it) without asking. `mum` reads this too.
    var forceQuitWithoutAsking: Bool { didSet { defaults.set(forceQuitWithoutAsking, forKey: "forceQuitWithoutAsking") } }
    var showInMenuBar: Bool { didSet { defaults.set(showInMenuBar, forKey: "showInMenuBar") } }
    /// With the menu bar item shown, closing the window hides the Dock icon.
    var hideDockIconWhenClosed: Bool { didSet { defaults.set(hideDockIconWhenClosed, forKey: "hideDockIconWhenClosed") } }
    /// Updates already announced ("appID@version"), so each is announced once.
    var notifiedKeys: Set<String> { didSet { defaults.set(Array(notifiedKeys.suffix(1000)), forKey: "notifiedKeys") } }
    var lastBackgroundCheck: Date? { didSet { defaults.set(lastBackgroundCheck, forKey: "lastBackgroundCheck") } }
    /// Look for new versions of Mac Update Manager on GitHub.
    var checkAppUpdates: Bool { didSet { defaults.set(checkAppUpdates, forKey: "checkAppUpdates") } }
    /// Offer beta (pre-release) versions of Mac Update Manager.
    var appUpdateBetas: Bool { didSet { defaults.set(appUpdateBetas, forKey: "appUpdateBetas") } }
    /// Versions of Mac Update Manager you chose to skip.
    var skippedAppVersions: Set<String> { didSet { defaults.set(Array(skippedAppVersions), forKey: "skippedAppVersions") } }

    private(set) var launchAtLoginError: String?
    /// Bumped when the login item changes, so views re-read its status.
    private var loginItemRevision = 0

    static let intervalChoices = [1, 3, 6, 12, 24]

    init() {
        defaults.register(defaults: [
            "checkIntervalHours": 6, "notificationsEnabled": true, "quietHoursEnabled": false,
            "quietStart": 22 * 60, "quietEnd": 7 * 60, "autoUpgradeFormulae": false, "quitAppsWithoutAsking": false, "forceQuitWithoutAsking": false,
            "showInMenuBar": true, "hideDockIconWhenClosed": true,
            "checkAppUpdates": true, "appUpdateBetas": false,
        ])
        checkIntervalHours = max(1, defaults.integer(forKey: "checkIntervalHours"))
        notificationsEnabled = defaults.bool(forKey: "notificationsEnabled")
        quietHoursEnabled = defaults.bool(forKey: "quietHoursEnabled")
        quietHours = QuietHours(startMinute: defaults.integer(forKey: "quietStart"), endMinute: defaults.integer(forKey: "quietEnd"))
        autoUpgradeFormulae = defaults.bool(forKey: "autoUpgradeFormulae")
        quitAppsWithoutAsking = defaults.bool(forKey: "quitAppsWithoutAsking")
        forceQuitWithoutAsking = defaults.bool(forKey: "forceQuitWithoutAsking")
        showInMenuBar = defaults.bool(forKey: "showInMenuBar")
        hideDockIconWhenClosed = defaults.bool(forKey: "hideDockIconWhenClosed")
        notifiedKeys = Set(defaults.stringArray(forKey: "notifiedKeys") ?? [])
        lastBackgroundCheck = defaults.object(forKey: "lastBackgroundCheck") as? Date
        checkAppUpdates = defaults.bool(forKey: "checkAppUpdates")
        appUpdateBetas = defaults.bool(forKey: "appUpdateBetas")
        skippedAppVersions = Set(defaults.stringArray(forKey: "skippedAppVersions") ?? [])
    }

    var isQuietNow: Bool { quietHoursEnabled && quietHours.contains(Date()) }

    // MARK: Login item (SMAppService.mainApp)

    var launchAtLogin: Bool {
        get { _ = loginItemRevision; return SMAppService.mainApp.status == .enabled }
        set {
            defer { loginItemRevision += 1 }
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                launchAtLoginError = nil
            } catch {
                Log.background.error("Login item change failed: \(error.localizedDescription)")
                launchAtLoginError = AppLocation.loginItemAdvice(errorDescription: error.localizedDescription,
                                                                 errorCode: (error as NSError).code,
                                                                 location: AppLocation(bundlePath: Bundle.main.bundlePath))
                launchAtLoginErrorIsSettings = AppLocation(bundlePath: Bundle.main.bundlePath) == .applications
            }
        }
    }

    /// The error points to System Settings (rather than the app's location).
    private(set) var launchAtLoginErrorIsSettings = false

    /// Reads the status again, after you come back from System Settings.
    func refreshLoginItem() {
        loginItemRevision += 1
        if launchAtLoginError != nil, SMAppService.mainApp.status == .enabled { launchAtLoginError = nil }
    }

    /// macOS asks the user to approve the login item in System Settings.
    var launchAtLoginNeedsApproval: Bool { _ = loginItemRevision; return SMAppService.mainApp.status == .requiresApproval }
}
