import Foundation

/// What uninstalling an app would remove.
public struct UninstallPlan: Sendable {
    public var app: InstalledApp
    /// The Homebrew cask that installed it; then `brew uninstall` is used.
    public var cask: String?
    /// Settings and data in ~/Library, removed only when asked.
    public var leftovers: [Leftover]
    /// The installer package that put it there, if any (its helpers may remain).
    public var packageID: String?

    public init(app: InstalledApp, cask: String? = nil, leftovers: [Leftover] = [], packageID: String? = nil) {
        self.app = app
        self.cask = cask
        self.leftovers = leftovers
        self.packageID = packageID
    }

    public var leftoverSize: Int64 { leftovers.reduce(0) { $0 + $1.size } }

    public var summary: String {
        if let cask { return "Uninstall with Homebrew (brew uninstall --cask \(cask))" }
        if app.isAppStoreApp { return "Move to the Trash (installed from the App Store; reinstall it from there)" }
        return "Move to the Trash"
    }

    /// The Homebrew cask that owns this app: one listed for it and installed.
    public static func cask(for result: AppCheckResult, installedCasks: Set<String>) -> String? {
        (result.candidates + result.rejected)
            .compactMap { $0.source == .homebrewCask ? $0.identifier : nil }
            .first { installedCasks.contains($0) }
    }
}

#if os(macOS)
import AppKit

public struct UninstallOutcome: Sendable {
    public var entry: HistoryEntry
    public var message: String
}

/// Removes apps: Homebrew casks with `brew uninstall`, everything else to
/// the Trash (so it can be restored), and on request the app's leftovers,
/// also to the Trash. Running apps are asked to quit first, never forced.
public struct Uninstaller: Sendable {
    public var engine: UpdateEngine

    public init(engine: UpdateEngine = UpdateEngine()) {
        self.engine = engine
    }

    /// Looks up the leftovers (with the cask's zap list when there is one)
    /// and whether an installer package put the app there.
    /// `cask` when known; otherwise an installed cask that installs this app
    /// (same bundle ID or file name) is looked up in the catalog.
    public func plan(for app: InstalledApp, cask: String?, installedCasks: Set<String> = []) async -> UninstallPlan {
        var cask = cask
        // The cask's zap list names data the heuristics can miss.
        var zap: [String] = []
        let store = CaskCatalogStore(cache: CachedFetcher(fetcher: URLSessionFetcher(), directory: UpdateChecker.defaultCacheDirectory))
        if let catalog = try? await store.catalog() {
            if cask == nil {
                let candidates = (app.bundleIdentifier.map(catalog.casks(forBundleID:)) ?? []) + catalog.casks(forAppNamed: app.fileName)
                cask = candidates.first { installedCasks.contains($0.token) && $0.appNames.contains(app.fileName) }?.token
            }
            if let cask, let entry = catalog.cask(token: cask) {
                zap = entry.zapPaths
            } else if let id = app.bundleIdentifier, let entry = catalog.casks(forBundleID: id).first(where: { $0.bundleIdentifiers.contains(id) }) {
                zap = entry.zapPaths
            }
        }
        let leftovers = LeftoverFinder.find(for: app, zapPaths: zap)
        let packageID = await packageReceipt(for: app)
        return UninstallPlan(app: app, cask: cask, leftovers: leftovers, packageID: packageID)
    }

    private func packageReceipt(for app: InstalledApp) async -> String? {
        guard let output = try? await engine.run("/usr/sbin/pkgutil", ["--file-info", app.path], timeout: 30) else { return nil }
        return String(decoding: output, as: UTF8.self).split(separator: "\n")
            .first { $0.hasPrefix("pkgid:") }
            .map { $0.dropFirst("pkgid:".count).trimmingCharacters(in: .whitespaces) }
    }

    public func uninstall(_ plan: UninstallPlan, removing leftovers: [Leftover]) async throws -> UninstallOutcome {
        let app = plan.app
        _ = try await engine.quit(app)

        var notes: [String] = []
        var trashed: String?
        if let cask = plan.cask, let brew = engine.brewPath {
            _ = try await engine.run(brew, ["uninstall", "--cask", cask], environment: HomebrewFormulae.changingBrew, timeout: 900)
            notes.append("Removed with Homebrew (brew uninstall --cask \(cask)).")
        } else {
            trashed = try await trash(app)
            notes.append("Moved to the Trash.")
        }

        var removed = 0
        var failed: [String] = []
        for leftover in leftovers where FileManager.default.fileExists(atPath: leftover.path) {
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: leftover.path), resultingItemURL: nil)
                removed += 1
            } catch {
                failed.append(leftover.displayPath())
            }
        }
        if removed > 0 { notes.append("\(removed) settings and data item\(removed == 1 ? "" : "s") moved to the Trash.") }
        if !failed.isEmpty { notes.append("Couldn't remove: \(failed.joined(separator: ", ")).") }
        if let pkg = plan.packageID {
            notes.append("Installed by the package \(pkg); helpers it added may remain. Use the vendor's uninstaller if it has one.")
        }

        var entry = HistoryEntry(appName: app.name, bundleIdentifier: app.bundleIdentifier, appPath: app.path,
                                 fromVersion: app.displayVersion ?? "?", toVersion: HistoryEntry.uninstalled,
                                 method: plan.cask.map { "brew uninstall --cask \($0)" } ?? "Uninstalled (moved to the Trash)",
                                 trashedPath: trashed, notes: notes)
        entry.isUninstall = true
        var history = UpdateHistory.load(from: engine.historyURL)
        history.record(entry)
        try? history.save(to: engine.historyURL)
        return UninstallOutcome(entry: entry, message: "Uninstalled \(app.name). " + notes.joined(separator: " "))
    }

    /// The bundle to the Trash, with the administrator prompt when needed.
    private func trash(_ app: InstalledApp) async throws -> String? {
        var result: NSURL?
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: app.path), resultingItemURL: &result)
            return (result as URL?)?.path
        } catch {
            let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
            let base = (app.fileName as NSString).deletingPathExtension
            let target = trash.appendingPathComponent("\(base) \(Int(Date().timeIntervalSince1970)).app").path
            func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            try await engine.privileged.run("/bin/mv \(q(app.path)) \(q(target))",
                                            prompt: "Mac Update Manager needs your password to remove \(app.name).")
            return target
        }
    }
}
#endif
