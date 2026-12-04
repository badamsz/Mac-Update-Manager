import Foundation

/// The Homebrew cask catalog (`formulae.brew.sh/api/cask.json`), indexed by
/// the app bundles each cask installs and by the bundle IDs it names.
public struct HomebrewCaskCatalog: Sendable {
    public struct Cask: Sendable, Hashable {
        public var token: String
        public var names: [String]
        /// "1.2.3", "1.2.3,456" (version,build) or "latest".
        public var version: String
        public var homepage: URL?
        public var url: URL?
        public var sha256: String?
        public var autoUpdates: Bool
        public var deprecated: Bool
        public var disabled: Bool
        /// File names of the `.app` bundles the cask installs.
        public var appNames: [String]
        /// Bundle IDs named in `uninstall quit` / `uninstall launchctl` / `zap`.
        public var bundleIdentifiers: [String]

        /// The version without Homebrew's ",build" suffix.
        public var shortVersion: String {
            String(version.split(separator: ",", maxSplits: 1).first ?? Substring(version))
        }

        /// The part after the comma, when it looks like a build number.
        public var build: String? {
            let parts = version.split(separator: ",", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return String(parts[1])
        }

        /// Variants such as `firefox@beta` or `iterm2@nightly`.
        public var isVariant: Bool { token.contains("@") }
    }

    public private(set) var casks: [String: Cask] = [:]
    private var byAppName: [String: [String]] = [:]
    private var byBundleID: [String: [String]] = [:]

    public init(casks: [Cask]) {
        for cask in casks {
            self.casks[cask.token] = cask
            for app in cask.appNames { byAppName[app.lowercased(), default: []].append(cask.token) }
            for id in cask.bundleIdentifiers { byBundleID[id.lowercased(), default: []].append(cask.token) }
        }
    }

    /// Parses the JSON array served by the Homebrew API.
    public init(data: Data) throws {
        guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CocoaError(.coderReadCorrupt)
        }
        self.init(casks: array.compactMap(Self.parse))
    }

    public var count: Int { casks.count }

    public func casks(forAppNamed fileName: String) -> [Cask] {
        (byAppName[fileName.lowercased()] ?? []).compactMap { casks[$0] }
    }

    public func casks(forBundleID bundleID: String) -> [Cask] {
        (byBundleID[bundleID.lowercased()] ?? []).compactMap { casks[$0] }
    }

    static func parse(_ json: [String: Any]) -> Cask? {
        guard let token = json["token"] as? String, let version = json["version"] as? String else { return nil }
        let artifacts = json["artifacts"] as? [[String: Any]] ?? []

        var appNames: [String] = []
        var bundleIDs: [String] = []
        for artifact in artifacts {
            if let apps = artifact["app"] as? [Any] {
                // {"app": ["Foo.app"], "target": "/Applications/Foo.app"}.
                // The installed name is the target's; older payloads put the
                // target inside the array as {"target": ...}.
                var name = artifact["target"] as? String ?? apps.first as? String
                for case let options as [String: Any] in apps {
                    if let target = options["target"] as? String { name = target }
                }
                if let name { appNames.append((name as NSString).lastPathComponent) }
            }
            for key in ["uninstall", "zap"] {
                for case let stanza as [String: Any] in artifact[key] as? [Any] ?? [] {
                    bundleIDs += strings(stanza["quit"]) + strings(stanza["signal"]).filter { $0.contains(".") }
                }
            }
        }

        return Cask(
            token: token,
            names: json["name"] as? [String] ?? [],
            version: version,
            homepage: (json["homepage"] as? String).flatMap { URL(string: $0) },
            url: (json["url"] as? String).flatMap { URL(string: $0) },
            sha256: (json["sha256"] as? String).flatMap { $0 == "no_check" ? nil : $0 },
            autoUpdates: json["auto_updates"] as? Bool ?? false,
            deprecated: json["deprecated"] as? Bool ?? false,
            disabled: json["disabled"] as? Bool ?? false,
            appNames: appNames,
            bundleIdentifiers: Array(Set(bundleIDs.filter(looksLikeBundleID))).sorted()
        )
    }

    private static func strings(_ value: Any?) -> [String] {
        if let s = value as? String { return [s] }
        if let array = value as? [Any] { return array.compactMap { $0 as? String } }
        return []
    }

    private static func looksLikeBundleID(_ s: String) -> Bool {
        s.contains(".") && !s.contains("/") && !s.contains(" ") && !s.contains("*")
    }
}
