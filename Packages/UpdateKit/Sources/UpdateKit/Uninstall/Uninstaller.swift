import Foundation

/// What uninstalling an app would remove.
public struct UninstallPlan: Sendable {
    public var app: InstalledApp
    /// The Homebrew cask that installed it; then `brew uninstall` is used.
    public var cask: String?
    /// Settings and data in ~/Library, removed only when asked.
    public var leftovers: [Leftover]
    /// What the installer package behind it added outside the bundle
    /// (background services, helpers, support files). Nil for Homebrew
    /// casks: `brew uninstall` handles their packages.
    public var package: PackageCleanup?

    public init(app: InstalledApp, cask: String? = nil, leftovers: [Leftover] = [], package: PackageCleanup? = nil) {
        self.app = app
        self.cask = cask
        self.leftovers = leftovers
        self.package = package
    }

    /// The package whose receipt lists the app, if any.
    public var packageID: String? { package?.receipts.first?.id }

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
    public var inspector: PackageInspector

    public init(engine: UpdateEngine = UpdateEngine(), inspector: PackageInspector = .system) {
        self.engine = engine
        self.inspector = inspector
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
        var leftovers = LeftoverFinder.find(for: app, zapPaths: zap)
        // Homebrew removes what a cask's package installed; otherwise read
        // the receipts.
        let package = cask == nil ? await inspector.cleanup(for: app) : nil
        if let package {
            // A launch agent in ~/Library shows once, with the package.
            let paths = Set(package.items.map(\.path))
            leftovers.removeAll { paths.contains($0.path) }
        }
        return UninstallPlan(app: app, cask: cask, leftovers: leftovers, package: package)
    }

    /// Removes the app; `leftovers` (settings and data) and `packageItems`
    /// (what its installer package added) as chosen.
    public func uninstall(_ plan: UninstallPlan, removing leftovers: [Leftover],
                          packageItems: [PackageItem] = []) async throws -> UninstallOutcome {
        let app = plan.app
        _ = try await engine.quitBlocking(app, reason: .uninstall)
        await engine.discardStoppedJobs(for: app)

        var notes: [String] = []
        var trashed: String?
        if let cask = plan.cask, engine.homebrew.isInstalled {
            try await engine.homebrew.uninstall(cask: cask)
            notes.append("Removed with Homebrew (brew uninstall --cask \(cask)).")
        } else {
            trashed = try await trash(app)
            notes.append("Moved to the Trash.")
        }

        var removed = 0
        var failed: [String] = []
        for leftover in leftovers where FileManager.default.fileExists(atPath: leftover.path) {
            do {
                try Trash.move(URL(fileURLWithPath: leftover.path))
                removed += 1
            } catch {
                Log.install.error("Couldn't move \(leftover.path) to the Trash: \(error)")
                failed.append(leftover.displayPath())
            }
        }
        if removed > 0 { notes.append("\(removed) settings and data item\(removed == 1 ? "" : "s") moved to the Trash.") }
        if !failed.isEmpty { notes.append("Couldn't remove: \(failed.joined(separator: ", ")).") }
        if let package = plan.package {
            notes.append(contentsOf: await removePackageItems(packageItems, of: package, app: app))
        }

        let entry = HistoryEntry(kind: .uninstall, appName: app.name, bundleIdentifier: app.bundleIdentifier, appPath: app.path,
                                 fromVersion: app.displayVersion ?? "?", toVersion: HistoryEntry.uninstalled,
                                 method: plan.cask.map { "brew uninstall --cask \($0)" } ?? "Uninstalled (moved to the Trash)",
                                 trashedPath: trashed, notes: notes)
        UpdateHistory.append(entry, at: engine.historyURL)
        return UninstallOutcome(entry: entry, message: "Uninstalled \(app.name). " + notes.joined(separator: " "))
    }

    /// Stops the chosen background services, moves the chosen items to the
    /// Trash and forgets fully removed receipts, all with one administrator
    /// prompt. The app is already gone by now, so a cancelled prompt or a
    /// failed item is reported rather than thrown.
    private func removePackageItems(_ chosen: [PackageItem], of package: PackageCleanup, app: InstalledApp) async -> [String] {
        let chosen = chosen.filter(\.isRemovable)
        let pkg = package.receipts.first.map { "the package \($0.id)" } ?? "its installer"
        let left = package.removableItems.filter { item in !chosen.contains(where: { $0.path == item.path }) }
        var notes: [String] = []
        if !chosen.isEmpty {
            let forget = package.receiptsToForget(chosen: chosen)
            let script = PackageCleanup.removalScript(items: chosen, forget: forget, uid: getuid(),
                                                      trash: Trash.folder.path, stamp: Int(Date().timeIntervalSince1970))
            do {
                try await engine.privileged.run(script, prompt: "Mac Update Manager needs your password to remove what \(app.name)'s installer added.")
                let failed = chosen.filter { FileManager.default.fileExists(atPath: $0.path) }
                let removed = chosen.count - failed.count
                let services = chosen.filter { $0.kind == .backgroundService && !failed.contains($0) }.count
                notes.append("\(removed) item\(removed == 1 ? "" : "s") installed by \(pkg) moved to the Trash"
                    + (services > 0 ? " (\(services) background service\(services == 1 ? "" : "s") stopped)." : "."))
                if !failed.isEmpty { notes.append("Couldn't remove: \(failed.map(\.path).joined(separator: ", ")).") }
                if !forget.isEmpty, failed.isEmpty { notes.append("Forgot the receipt\(forget.count == 1 ? "" : "s") \(forget.joined(separator: ", ")).") }
                notes.append("Restore puts back only the app, not these.")
            } catch {
                Log.install.error("Package cleanup for \(app.name) failed: \(error.localizedDescription)")
                notes.append("What \(pkg) installed was left in place: \(error.localizedDescription)")
            }
        }
        if !left.isEmpty { notes.append("Left \(left.count) item\(left.count == 1 ? "" : "s") installed by \(pkg) in place.") }
        if !package.keptItems.isEmpty {
            notes.append("Kept \(package.keptItems.map { ($0.path as NSString).lastPathComponent }.joined(separator: ", ")) (shared with other packages, or a system extension).")
        }
        return notes
    }

    /// The bundle to the Trash, with the administrator prompt when needed.
    private func trash(_ app: InstalledApp) async throws -> String? {
        do {
            return try Trash.move(URL(fileURLWithPath: app.path))?.path
        } catch {
            return try await engine.privileged.moveToTrash(app.path, prompt: "Mac Update Manager needs your password to remove \(app.name).")
        }
    }
}
#endif
