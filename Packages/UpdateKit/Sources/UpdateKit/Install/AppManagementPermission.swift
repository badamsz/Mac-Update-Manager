#if os(macOS)
import AppKit
import Foundation

/// macOS's App Management privacy setting (Ventura and later), which an
/// updater needs to replace other developers' apps. There is no API to ask
/// for it or read it: the only way is to try changing an app, which also
/// makes macOS show its prompt the first time.
public enum AppManagementPermission {
    public enum Status: String, Sendable {
        case granted
        case denied
        /// No suitable app to test with (none owned by this user).
        case unknown
    }

    /// Creates and immediately deletes an empty file inside an installed
    /// app from another developer. Only apps owned by this user are tried,
    /// so a refusal can only come from App Management, not file permissions.
    public static func probe(apps: [InstalledApp], ownTeam: String? = Bundle.main.teamIdentifier) -> Status {
        let fm = FileManager.default
        let uid = NSNumber(value: getuid())
        let candidates = apps.filter { app in
            !app.isAppStoreApp && !app.isAppleSystemApp && app.teamIdentifier != nil && app.teamIdentifier != ownTeam
                && app.path.hasPrefix("/Applications/")
        }
        for app in candidates.prefix(8) {
            let contents = URL(fileURLWithPath: app.path).appendingPathComponent("Contents", isDirectory: true)
            guard let owner = try? fm.attributesOfItem(atPath: contents.path)[.ownerAccountID] as? NSNumber, owner == uid else { continue }
            let probe = contents.appendingPathComponent(".mac-update-manager-probe-\(UUID().uuidString)")
            if fm.createFile(atPath: probe.path, contents: nil) {
                try? fm.removeItem(at: probe)
                return .granted
            }
            // createFile hides the reason; ask open(2) for it.
            let fd = open(probe.path, O_CREAT | O_WRONLY | O_EXCL, 0o600)
            let failure = errno
            if fd >= 0 {
                close(fd)
                unlink(probe.path)
                return .granted
            }
            if failure == EPERM { return .denied }
        }
        return .unknown
    }

    /// Opens System Settings › Privacy & Security › App Management.
    @discardableResult
    public static func openSettings() -> Bool {
        let urls = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AppBundles",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles",
        ]
        return urls.contains { NSWorkspace.shared.open(URL(string: $0)!) }
    }
}

extension Bundle {
    /// The Team ID this process is signed with, if any.
    public var teamIdentifier: String? {
        CodeSignature.teamIdentifier(of: bundleURL)
    }
}
#endif
