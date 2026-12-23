import Foundation

/// Picks the app to install from a download that may hold several (the
/// PreForm disk image has FormWashCureUpdater.app beside PreForm.app):
/// the one with the installed app's bundle ID, then its file name, then
/// the only app there. With no installed app to match, the first.
public enum AppPicker {
    /// Apps up to `depth` folders down, in name order; not inside other apps.
    public static func apps(in folder: URL, depth: Int) -> [URL] {
        var found: [URL] = []
        walk(folder, depth: depth) { url in
            if url.pathExtension.lowercased() == "app" { found.append(url); return false }
            return true
        }
        return found
    }

    public static func pick(in folder: URL, matching app: InstalledApp?, depth: Int = 3) -> URL? {
        choose(apps(in: folder, depth: depth), matching: app) {
            InventoryScanner(searchRoots: [], caskroomRoots: [], readsTeamIdentifiers: false).readApp(at: $0)?.bundleIdentifier
        }
    }

    static func choose(_ apps: [URL], matching app: InstalledApp?, bundleID: (URL) -> String?) -> URL? {
        guard let app else { return apps.first }
        if let id = app.bundleIdentifier, let match = apps.first(where: { bundleID($0) == id }) { return match }
        if let match = apps.first(where: { $0.lastPathComponent == app.fileName }) { return match }
        return apps.count == 1 ? apps[0] : nil
    }

    /// The installer package to run from a download. With `names` (a
    /// cask's `pkg`), only those, found even when hidden — Jump Desktop
    /// Connect's disk image holds ".jdc.sparkle_guided.pkg". Without, the
    /// first visible package.
    public static func package(in folder: URL, named names: [String], depth: Int = 2) -> URL? {
        let isPackage: (URL) -> Bool = { ["pkg", "mpkg"].contains($0.pathExtension.lowercased()) }
        guard !names.isEmpty else {
            var found: URL?
            walk(folder, depth: depth) { url in
                if found == nil, isPackage(url) { found = url; return false }
                return found == nil && !isPackage(url) && url.pathExtension.lowercased() != "app"
            }
            return found
        }
        let wanted = Set(names.map { ($0 as NSString).lastPathComponent.lowercased() })
        var found: URL?
        walk(folder, depth: depth, includingHidden: true) { url in
            if found == nil, isPackage(url), wanted.contains(url.lastPathComponent.lowercased()) { found = url; return false }
            return found == nil && !isPackage(url) && url.pathExtension.lowercased() != "app"
        }
        return found
    }

    /// Visits entries breadth-first in name order, skipping links and hidden
    /// files; `visit` returns whether to descend.
    static func walk(_ folder: URL, depth: Int, includingHidden: Bool = false, _ visit: (URL) -> Bool) {
        guard depth >= 0, let items = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: includingHidden ? [] : [.skipsHiddenFiles])
        else { return }
        for item in items.sorted(by: { $0.path < $1.path }) {
            // AppleDouble files ("._Foo.pkg") are never what we want.
            if item.lastPathComponent.hasPrefix("._") { continue }
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            if visit(item), values?.isDirectory == true { walk(item, depth: depth - 1, includingHidden: includingHidden, visit) }
        }
    }
}
