import AppKit
import Foundation
import UpdateKit
import UserNotifications

/// The menu-bar agent's background work: scheduled checks
/// (NSBackgroundActivityScheduler, so macOS defers them on battery or under
/// load), rescans when apps change (FSEvents), notifications and opt-in
/// automatic installs.
@MainActor
final class BackgroundAgent {
    private weak var model: AppModel?
    private var scheduler: NSBackgroundActivityScheduler?
    private var watcher: AppFolderWatcher?
    private var pendingPaths: Set<String> = []
    private var rescanTask: Task<Void, Never>?
    private let notifications = NotificationHandler()
    private(set) var isStarted = false

    init(model: AppModel) {
        self.model = model
    }

    func start() {
        guard !isStarted, let model else { return }
        isStarted = true
        notifications.model = model
        notifications.register()
        reschedule()
        watcher = AppFolderWatcher { [weak self] paths in
            Task { @MainActor in self?.appsChanged(paths) }
        }
        Task { await model.backgroundCheck(reason: .launch) }
    }

    /// Call when the interval setting changes.
    func reschedule() {
        guard let model else { return }
        scheduler?.invalidate()
        let interval = TimeInterval(model.settings.checkIntervalHours) * 3600
        let activity = NSBackgroundActivityScheduler(identifier: "com.badamsz.MacUpdateManager.check")
        activity.repeats = true
        activity.interval = interval
        activity.tolerance = interval / 4
        activity.qualityOfService = .utility
        activity.schedule { [weak model] completion in
            Task { @MainActor in
                await model?.backgroundCheck(reason: .schedule)
                completion(.finished)
            }
        }
        scheduler = activity
    }

    /// FSEvents reported changed bundles; rescan them once things settle.
    private func appsChanged(_ paths: Set<String>) {
        guard let model, !paths.isEmpty else { return }
        // Our own installs move bundles around; they re-check afterwards anyway.
        if model.isInstalling { return }
        pendingPaths.formUnion(paths)
        rescanTask?.cancel()
        rescanTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self, let model = self.model else { return }
            let paths = self.pendingPaths
            self.pendingPaths = []
            await model.rescan(paths)
        }
    }

    func post(_ notice: UpdateNotice) {
        notifications.post(notice)
    }

    func postAppUpdate(version: String) {
        notifications.postAppUpdate(version: version)
    }

    func requestNotificationPermission() {
        notifications.requestAuthorization()
    }
}

/// UserNotifications: one grouped alert per check, with Update All and
/// Show actions.
final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    weak var model: AppModel?
    static let category = "UPDATES"
    static let updateAll = "UPDATE_ALL"

    func register() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let updateAll = UNNotificationAction(identifier: Self.updateAll, title: "Update All", options: [])
        let show = UNNotificationAction(identifier: "SHOW", title: "Show", options: [.foreground])
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [updateAll, show],
                                                                 intentIdentifiers: [])])
        requestAuthorization()
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func post(_ notice: UpdateNotice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.categoryIdentifier = Self.category
        content.threadIdentifier = "updates"
        // One alert at a time: a newer check replaces the previous one.
        let request = UNNotificationRequest(identifier: "updates", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// A new version of Mac Update Manager; opening it shows the update.
    func postAppUpdate(version: String) {
        let content = UNMutableNotificationContent()
        content.title = "Mac Update Manager \(version) is available"
        content.body = "Click to see what's new and install it."
        content.threadIdentifier = "app-update"
        content.userInfo = ["appUpdate": true]
        let request = UNNotificationRequest(identifier: "app-update", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let isAppUpdate = response.notification.request.content.userInfo["appUpdate"] as? Bool == true
        Task { @MainActor [weak self] in
            guard let model = self?.model else { return }
            if isAppUpdate {
                model.showMainWindow()
                model.showsAppUpdate = model.appUpdate != nil
            } else if action == Self.updateAll {
                model.install(model.installablePlans)
            } else {
                model.section = .updates
                model.showMainWindow()
            }
        }
        completionHandler()
    }
}
