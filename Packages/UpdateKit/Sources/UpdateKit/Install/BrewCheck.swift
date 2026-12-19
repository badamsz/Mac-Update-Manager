import Foundation

/// How a Homebrew cask update is judged. The app's own version can't be
/// trusted to change — iStat Menus 7.50.3 still says 7.50 (2395) — so
/// Homebrew's record (its Caskroom version) counts too.
public enum BrewCheck {
    /// Whether `brew upgrade` changed anything: the bundle on disk, or the
    /// version Homebrew has installed.
    public static func updated(bundleUnchanged: Bool, caskBefore: String?, caskAfter: String?) -> Bool {
        !bundleUnchanged || (caskAfter != nil && caskAfter != caskBefore)
    }

    /// Whether the copy at the app's path is a stale one Homebrew didn't
    /// install: only when Homebrew says which apps the cask installs and
    /// none has this name. Unknown means keep it — never trash what
    /// Homebrew may have just put there.
    public static func isStaleCopy(appFileName: String, caskApps: [String]?) -> Bool {
        guard let caskApps, !caskApps.isEmpty else { return false }
        return !caskApps.contains { $0.caseInsensitiveCompare(appFileName) == .orderedSame }
    }

    /// The app names a cask installs, from `brew info --cask --json=v2`:
    /// `"app": ["iStat Menus.app"]`, or `{"target": "Renamed.app"}`.
    public static func appNames(fromInfo data: Data) -> [String]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cask = (root["casks"] as? [[String: Any]])?.first,
              let artifacts = cask["artifacts"] as? [[String: Any]] else { return nil }
        var names: [String] = []
        for artifact in artifacts {
            guard let apps = artifact["app"] as? [Any] else { continue }
            var last: String?
            for entry in apps {
                if let name = entry as? String {
                    last = name
                    names.append((name as NSString).lastPathComponent)
                } else if let options = entry as? [String: Any], let target = options["target"] as? String {
                    // `app "X.app", target: "Y.app"`: Y replaces X.
                    if let last { names.removeAll { $0 == (last as NSString).lastPathComponent } }
                    names.append((target as NSString).lastPathComponent)
                }
            }
        }
        return names
    }
}
