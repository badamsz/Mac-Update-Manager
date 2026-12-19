import Foundation

/// Finds application bundles and reads what the update sources need from
/// them.
public struct InventoryScanner: Sendable {
    /// Folders searched for `.app` bundles.
    public var searchRoots: [URL]
    /// Homebrew Caskroom folders; each subfolder is an installed cask.
    public var caskroomRoots: [URL]
    /// How deep to look inside folders that are not apps
    /// (e.g. "/Applications/Adobe Photoshop 2026/Adobe Photoshop 2026.app").
    public var maxDepth: Int
    /// Reads code-signing team IDs (macOS only).
    public var readsTeamIdentifiers: Bool
    /// Leaves out launchers that other apps generate (CrossOver bottles,
    /// browser web apps, Parallels Windows apps); they have nothing to update.
    public var skipsAppShims: Bool

    /// Bundle ID prefixes of generated launchers.
    public static let shimPrefixes = [
        "com.codeweavers.CrossOverHelper.",
        "com.google.Chrome.app.",
        "com.microsoft.edgemac.app.",
        "com.brave.Browser.app.",
        "com.vivaldi.Vivaldi.app.",
        "com.apple.Safari.WebApp.",
        "com.parallels.winapp.",
    ]

    public init(
        searchRoots: [URL] = InventoryScanner.defaultSearchRoots,
        caskroomRoots: [URL] = InventoryScanner.defaultCaskroomRoots,
        maxDepth: Int = 3,
        readsTeamIdentifiers: Bool = true,
        skipsAppShims: Bool = true
    ) {
        self.searchRoots = searchRoots
        self.caskroomRoots = caskroomRoots
        self.maxDepth = maxDepth
        self.readsTeamIdentifiers = readsTeamIdentifiers
        self.skipsAppShims = skipsAppShims
    }

    public static var defaultSearchRoots: [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]
    }

    public static var defaultCaskroomRoots: [URL] {
        [
            URL(fileURLWithPath: "/opt/homebrew/Caskroom", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/Caskroom", isDirectory: true),
        ]
    }

    public func scan() -> Inventory {
        var seen = Set<String>()
        var apps: [InstalledApp] = []
        for root in searchRoots {
            collect(in: root, depth: 0, into: &apps, seen: &seen)
        }
        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let versions = Self.installedCaskVersions(in: caskroomRoots)
        return Inventory(apps: apps, installedCaskTokens: installedCaskTokens(), installedCaskVersions: versions)
    }

    private func collect(in folder: URL, depth: Int, into apps: inout [InstalledApp], seen: inout Set<String>) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        for item in items.sorted(by: { $0.path < $1.path }) {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if item.pathExtension.lowercased() == "app" {
                let resolved = item.resolvingSymlinksInPath().standardizedFileURL.path
                guard !seen.contains(resolved) else { continue }
                if let app = readApp(at: item) {
                    seen.insert(resolved)
                    apps.append(app)
                }
            } else if values?.isDirectory == true, values?.isSymbolicLink != true, depth < maxDepth {
                collect(in: item, depth: depth + 1, into: &apps, seen: &seen)
            }
        }
    }

    /// Reads one bundle. Returns nil for bundles without a readable
    /// Info.plist (broken copies, iOS app wrappers).
    public func readApp(at url: URL) -> InstalledApp? {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let plistURL = contents.appendingPathComponent("Info.plist")
        guard
            let data = try? Data(contentsOf: plistURL),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }

        func string(_ key: String) -> String? {
            guard let value = plist[key] as? String else { return nil }
            let trimmed = Self.clean(value)
            return trimmed.isEmpty ? nil : trimmed
        }

        if skipsAppShims, let id = string("CFBundleIdentifier"),
           Self.shimPrefixes.contains(where: { id.hasPrefix($0) }) {
            return nil
        }

        let fileName = url.lastPathComponent
        let fallbackName = String(fileName.dropLast(".app".count))
        let name = string("CFBundleDisplayName") ?? string("CFBundleName") ?? fallbackName

        let fm = FileManager.default
        let receipt = contents.appendingPathComponent("_MASReceipt/receipt").path
        let electron = contents.appendingPathComponent("Resources/app-update.yml").path

        var app = InstalledApp(
            path: url.path,
            name: name,
            fileName: fileName,
            bundleIdentifier: string("CFBundleIdentifier"),
            shortVersion: string("CFBundleShortVersionString"),
            buildVersion: string("CFBundleVersion"),
            sparkleFeedURL: string("SUFeedURL").flatMap { URL(string: $0) },
            sparklePublicKey: string("SUPublicEDKey"),
            isAppStoreApp: fm.fileExists(atPath: receipt),
            hasElectronUpdater: fm.fileExists(atPath: electron),
            minimumSystemVersion: string("LSMinimumSystemVersion")
        )
        if readsTeamIdentifiers {
            app.teamIdentifier = CodeSignature.teamIdentifier(of: url)
        }
        return app
    }

    /// Trims whitespace and invisible direction marks ("\u{200E}WhatsApp").
    static func clean(_ value: String) -> String {
        let invisible = CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{FEFF}")
        let scalars = value.unicodeScalars.filter { !invisible.contains($0) }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The newest version folder of each cask in the Caskroom
    /// (Caskroom/<token>/<version>/; hidden folders like .metadata skipped).
    public static func installedCaskVersions(in roots: [URL] = defaultCaskroomRoots) -> [String: String] {
        var versions: [String: String] = [:]
        let fm = FileManager.default
        for root in roots {
            for token in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where !token.hasPrefix(".") {
                let folder = root.appendingPathComponent(token).path
                let found = ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }
                guard let newest = found.max(by: { AppVersion.compare(Self.caskHead($0), Self.caskHead($1)) == .orderedAscending })
                else { continue }
                versions[token] = newest
            }
        }
        return versions
    }

    /// "17.3.0,4125" -> "17.3.0".
    static func caskHead(_ version: String) -> String {
        String(version.split(separator: ",", maxSplits: 1).first ?? Substring(version))
    }

    private func installedCaskTokens() -> Set<String> {
        var tokens = Set<String>()
        for root in caskroomRoots {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { continue }
            for item in items where !item.hasPrefix(".") {
                tokens.insert(item)
            }
        }
        return tokens
    }
}
