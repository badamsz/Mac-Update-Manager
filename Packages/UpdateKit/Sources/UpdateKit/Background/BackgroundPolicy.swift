import Foundation

/// A daily window without notifications ("22:00–07:00"). Times are minutes
/// after midnight; a window may cross midnight.
public struct QuietHours: Codable, Sendable, Equatable {
    public var startMinute: Int
    public var endMinute: Int

    public init(startMinute: Int = 22 * 60, endMinute: Int = 7 * 60) {
        self.startMinute = startMinute
        self.endMinute = endMinute
    }

    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if startMinute == endMinute { return false }
        return startMinute < endMinute
            ? (startMinute..<endMinute).contains(minute)
            : minute >= startMinute || minute < endMinute
    }
}

/// One grouped notification for a check.
public struct UpdateNotice: Sendable, Equatable {
    public var title: String
    public var body: String
    /// Keys (`NotificationPlanner.key`) of the updates it announces.
    public var keys: [String]
}

/// Decides what a background check announces: each version of each app
/// once, never ignored or muted apps, and never guesses.
public enum NotificationPlanner {
    public static func key(_ result: AppCheckResult) -> String {
        "\(result.app.id)@\(result.availableVersion ?? "")"
    }

    public static func key(_ formula: CLIToolResult) -> String {
        "brew:\(formula.name)@\(formula.latestVersion)"
    }

    public static func newUpdates(in results: [AppCheckResult], preferences: Preferences,
                                  alreadyNotified: Set<String>) -> [AppCheckResult] {
        results.filter { result in
            result.status == .updateAvailable
                && !preferences[result.app].muted
                && !preferences[result.app].isIgnored()
                && !alreadyNotified.contains(key(result))
        }
        .sorted { $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending }
    }

    public static func notice(for updates: [AppCheckResult], formulae: [CLIToolResult] = []) -> UpdateNotice? {
        let outdatedFormulae = formulae.filter { $0.isOutdated && !$0.isPinned }
        guard !updates.isEmpty || !outdatedFormulae.isEmpty else { return nil }
        var parts: [String] = []
        if !updates.isEmpty { parts.append(updates.count == 1 ? "1 app update" : "\(updates.count) app updates") }
        if !outdatedFormulae.isEmpty {
            parts.append(outdatedFormulae.count == 1 ? "1 Homebrew formula" : "\(outdatedFormulae.count) Homebrew formulae")
        }
        let title = parts.joined(separator: " and ") + " available"
        let names = updates.map { "\($0.app.name) \($0.availableVersion ?? "")" } + outdatedFormulae.map { "\($0.name) \($0.latestVersion)" }
        let shown = names.prefix(4).joined(separator: ", ")
        let body = names.count > 4 ? "\(shown) and \(names.count - 4) more" : shown
        return UpdateNotice(title: title, body: body, keys: updates.map(key) + outdatedFormulae.map { key($0) })
    }
}

/// Which updates a background check may install without asking: only apps
/// the user opted in, only methods that finish unattended (no Installer
/// package, no App Store page), and never a guess.
public enum AutoInstallPolicy {
    public static func plans(for results: [AppCheckResult], planner: UpdatePlanner, preferences: Preferences) -> [UpdatePlan] {
        results.compactMap { result -> UpdatePlan? in
            guard preferences[result.app].autoInstall, !preferences[result.app].isIgnored(),
                  let plan = planner.plan(result), isUnattended(plan.method) else { return nil }
            return plan
        }
    }

    public static func isUnattended(_ method: UpdateMethod) -> Bool {
        switch method {
        case .homebrewCask, .githubRelease: true
        case let .download(spec): spec.kind != .pkg
        case .appStore, .manual: false
        }
    }
}
