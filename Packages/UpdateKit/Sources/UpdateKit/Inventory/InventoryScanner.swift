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

    public init(
        searchRoots: [URL] = InventoryScanner.defaultSearchRoots,
        caskroomRoots: [URL] = InventoryScanner.defaultCaskroomRoots,
        maxDepth: Int = 3,
        readsTeamIdentifiers: Bool = true
    ) {
        self.searchRoots = searchRoots
        self.caskroomRoots = caskroomRoots
        self.maxDepth = maxDepth
        self.readsTeamIdentifiers = readsTeamIdentifiers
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
        return Inventory(apps: apps, installedCaskTokens: installedCaskTokens())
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
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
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
            isAppStoreApp: fm.fileExists(atPath: receipt),
            hasElectronUpdater: fm.fileExists(atPath: electron),
            minimumSystemVersion: string("LSMinimumSystemVersion")
        )
        if readsTeamIdentifiers {
            app.teamIdentifier = CodeSignature.teamIdentifier(of: url)
        }
        return app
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
