import Foundation

/// Where this app is running from, and what that rules out. macOS runs an
/// app opened straight from Downloads or a disk image from a read-only
/// copy (App Translocation), which can neither replace itself nor be a
/// login item; one in an ordinary folder outside Applications can update
/// but macOS may refuse it as a login item.
public enum AppLocation: Equatable, Sendable {
    /// /Applications or ~/Applications (or a folder inside them).
    case applications
    /// App Translocation, or a disk image under /Volumes.
    case readOnly
    /// Anywhere else (Downloads, Desktop, a build folder).
    case elsewhere

    public init(bundlePath: String, home: String = NSHomeDirectory()) {
        if bundlePath.contains("/AppTranslocation/") || bundlePath.hasPrefix("/Volumes/") {
            self = .readOnly
        } else if bundlePath.hasPrefix("/Applications/") || bundlePath.hasPrefix(home + "/Applications/") {
            self = .applications
        } else {
            self = .elsewhere
        }
    }

    /// What to do so this copy can update itself; nil when it can.
    public var selfUpdateProblem: String? {
        self == .readOnly ? "Move Mac Update Manager to your Applications folder and open it from there to update it." : nil
    }

    /// What to do so this copy can open at login; nil when the location
    /// isn't the problem.
    public var loginItemProblem: String? {
        switch self {
        case .applications: nil
        case .readOnly, .elsewhere:
            "Mac Update Manager can only open at login from your Applications folder. Move it there, open it from there, and turn this on again."
        }
    }

    /// Advice for a failed login item change: the location first, then
    /// macOS's own refusal (`Operation not permitted` — turned off in
    /// System Settings), then the system's message as is.
    public static func loginItemAdvice(errorDescription: String, errorCode: Int?, location: AppLocation) -> String {
        if let problem = location.loginItemProblem { return problem }
        // EPERM (1) is what SMAppService returns when you've turned the app
        // off under Login Items & Extensions, or macOS needs you to allow it.
        if errorCode == 1 || errorDescription.localizedCaseInsensitiveContains("not permitted") {
            return "macOS didn't allow it. Turn on Mac Update Manager in System Settings › General › Login Items & Extensions, then come back."
        }
        return errorDescription
    }
}
