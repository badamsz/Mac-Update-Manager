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
        /// Homebrew's reason, e.g. "discontinued".
        public var deprecationReason: String? = nil
        /// File names of the `.app` bundles the cask installs.
        public var appNames: [String]
        /// Bundle IDs the cask quits or signals on uninstall: the app itself.
        public var bundleIdentifiers: [String]
        /// IDs found in the paths the cask removes (preferences, caches,
        /// containers). Usually the app's bundle ID, sometimes a helper's.
        public var relatedIdentifiers: [String] = []
        /// Team IDs found in group-container paths ("G78RJ6NLJU.group.…").
        public var teamIdentifiers: [String] = []
        /// Files the cask removes on uninstall/zap ("~/Library/Caches/com.foo*").
        public var zapPaths: [String] = []
        /// Installer packages the cask runs, by name in its download
        /// (Jump Desktop Connect: ".jdc.sparkle_guided.pkg", a hidden file).
        public var packageNames: [String] = []

        /// Every ID the cask names, strongest first.
        public var allIdentifiers: [String] { bundleIdentifiers + relatedIdentifiers }

        /// The version without Homebrew's ",build" or "-build" suffix:
        /// "17.3.0,4125" and "27.1.0-58756" give "17.3.0" and "27.1.0".
        public var shortVersion: String {
            let head = Self.head(version)
            return Self.splitHyphenBuild(head)?.0 ?? head
        }

        /// The build after the comma, or after a hyphen that follows a dotted
        /// version ("27.1.0-58756").
        public var build: String? {
            if let hyphen = Self.splitHyphenBuild(Self.head(version))?.1 { return hyphen }
            let parts = version.split(separator: ",", maxSplits: 1)
            return parts.count == 2 ? String(parts[1]) : nil
        }

        private static func head(_ version: String) -> String {
            String(version.split(separator: ",", maxSplits: 1).first ?? Substring(version))
        }

        /// "27.1.0-58756" -> ("27.1.0", "58756"); nil for "150-105c" or "1.2-beta".
        static func splitHyphenBuild(_ s: String) -> (String, String)? {
            guard let dash = s.lastIndex(of: "-") else { return nil }
            let left = s[..<dash], right = s[s.index(after: dash)...]
            guard !right.isEmpty, right.allSatisfy(\.isASCIIDigit),
                  left.contains("."), left.allSatisfy({ $0.isASCIIDigit || $0 == "." })
            else { return nil }
            return (String(left), String(right))
        }

        /// Whether this cask names the given bundle ID, exactly, through a
        /// wildcard ("io.balena.etcher.*"), or as the parent of a helper ID
        /// ("com.bjango.istatmenus" for "com.bjango.istatmenus.agent").
        public func names(_ bundleID: String) -> Bool {
            let id = bundleID.lowercased()
            return allIdentifiers.contains { raw in
                var other = raw.lowercased()
                if other.hasSuffix("*") {
                    other.removeLast()
                    if other.hasSuffix(".") { other.removeLast() }
                }
                return id == other || id.hasPrefix(other + ".") || other.hasPrefix(id + ".")
            }
        }

        /// Whether the cask names IDs from the same vendor: the second part
        /// of the reverse-DNS name ("quip" in com.quip.Desktop). Quip by
        /// "com.bzg" does not share one; "dev.zoo" and "com.zoo" do.
        public func sharesVendor(with bundleID: String) -> Bool {
            func vendor(_ id: String) -> Substring? {
                let parts = id.lowercased().split(separator: ".")
                return parts.count >= 2 ? parts[1] : nil
            }
            guard let mine = vendor(bundleID) else { return false }
            return allIdentifiers.contains { vendor($0) == mine }
        }

        /// A cask for a different app that replaces this one: it quits or
        /// installs other bundle IDs and only mentions this one among the
        /// files it cleans up (RealVNC Connect Viewer lists the old VNC
        /// Viewer's preferences). Installing it adds the new app rather than
        /// updating the installed one.
        public func isSuccessor(of bundleID: String, fileName: String) -> Bool {
            let id = bundleID.lowercased()
            guard !bundleIdentifiers.isEmpty,
                  !bundleIdentifiers.contains(where: { let o = $0.lowercased(); return o == id || id.hasPrefix(o + ".") }),
                  !appNames.contains(where: { $0.caseInsensitiveCompare(fileName) == .orderedSame })
            else { return false }
            return names(bundleID)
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
            for id in Set(cask.allIdentifiers.map { $0.lowercased() }) where !id.contains("*") {
                byBundleID[id, default: []].append(cask.token)
            }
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

    public func cask(token: String) -> Cask? { casks[token] }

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
        var paths: [String] = []
        var packages: [String] = []
        for artifact in artifacts {
            // {"pkg": ["Foo.pkg"]} or {"pkg": ["Foo.pkg", {"choices": …}]}.
            if let pkg = (artifact["pkg"] as? [Any])?.first as? String {
                packages.append(pkg)
            }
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
                    paths += strings(stanza["trash"]) + strings(stanza["delete"]) + strings(stanza["rmdir"])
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
            deprecationReason: (json["disable_reason"] as? String) ?? (json["deprecation_reason"] as? String),
            appNames: appNames,
            bundleIdentifiers: Array(Set(bundleIDs.filter(looksLikeBundleID))).sorted(),
            relatedIdentifiers: Array(Set(paths.compactMap(identifier(inPath:))).subtracting(bundleIDs)).sorted(),
            teamIdentifiers: Array(Set(paths.compactMap(teamIdentifier(inPath:)))).sorted(),
            zapPaths: Array(Set(paths)).sorted(),
            packageNames: packages
        )
    }

    /// The bundle ID a removal path is named after, if any:
    /// "~/Library/Preferences/com.quip.Desktop.plist" -> "com.quip.Desktop".
    static func identifier(inPath path: String) -> String? {
        var name = (path as NSString).lastPathComponent
        for suffix in [".plist", ".savedState", ".binarycookies"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        if let range = name.range(of: ".sfl") { name = String(name[..<range.lowerBound]) }
        while name.hasSuffix("*") || name.hasSuffix(".") { name.removeLast() }
        // "G78RJ6NLJU.group.at.example" is a group container, not an app.
        if teamPrefix(of: name) != nil { return nil }
        guard looksLikeBundleID(name), name.split(separator: ".").count >= 2,
              let first = name.first, first.isLetter,
              !name.lowercased().hasPrefix("com.apple.")
        else { return nil }
        return name
    }

    /// "~/Library/Group Containers/G78RJ6NLJU.group.at.example" -> "G78RJ6NLJU".
    static func teamIdentifier(inPath path: String) -> String? {
        teamPrefix(of: (path as NSString).lastPathComponent)
    }

    private static func teamPrefix(of name: String) -> String? {
        let parts = name.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 10,
              parts[0].allSatisfy({ ($0.isUppercase && $0.isASCII) || $0.isASCIIDigit }),
              parts[0].contains(where: \.isLetter)
        else { return nil }
        return String(parts[0])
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
