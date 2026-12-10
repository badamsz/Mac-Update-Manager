import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Settings, caches and other data an app leaves in ~/Library.
public struct Leftover: Sendable, Hashable, Identifiable, Codable {
    public var id: String { path }
    public var path: String
    public var size: Int64

    public init(path: String, size: Int64) {
        self.path = path
        self.size = size
    }

    /// "~/Library/Caches/com.foo" for display.
    public func displayPath(home: String = NSHomeDirectory()) -> String {
        path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

/// Finds an app's leftovers by bundle ID (and, in a few folders, by exact
/// name), plus the paths its Homebrew cask's zap stanza lists. Only looks
/// in the user's own Library, never in shared group containers unless the
/// cask names them, and never for Apple apps.
public enum LeftoverFinder {
    /// ~/Library folders matched by bundle ID ("com.foo", "com.foo.plist",
    /// "com.foo.savedState", "com.foo.helper").
    static let byIdentifier = ["Application Support", "Caches", "Preferences", "Containers", "Saved Application State",
                               "HTTPStorages", "WebKit", "Logs", "Cookies", "Application Scripts", "LaunchAgents",
                               "Caches/com.apple.nsurlsessiond/Downloads"]
    /// Folders where apps often use their display name instead.
    static let byName = ["Application Support", "Caches", "Logs"]

    public static func find(for app: InstalledApp, zapPaths: [String] = [],
                            home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Leftover] {
        guard !app.isAppleSystemApp else { return [] }
        let fm = FileManager.default
        let library = home.appendingPathComponent("Library", isDirectory: true)
        var found = Set<String>()

        if let id = app.bundleIdentifier, id.split(separator: ".").count >= 2 {
            let lower = id.lowercased()
            for folder in byIdentifier {
                let dir = library.appendingPathComponent(folder, isDirectory: true)
                for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                    let n = name.lowercased()
                    if n == lower || n.hasPrefix(lower + ".") {
                        found.insert(dir.appendingPathComponent(name).path)
                    }
                }
            }
        }

        let name = (app.fileName as NSString).deletingPathExtension
        if name.count >= 3 {
            for folder in byName {
                let candidate = library.appendingPathComponent(folder).appendingPathComponent(name)
                if fm.fileExists(atPath: candidate.path) { found.insert(candidate.path) }
            }
        }

        for pattern in zapPaths {
            for path in expand(pattern, home: home) { found.insert(path) }
        }

        // Never the app itself, never outside the home folder.
        let homePath = home.standardizedFileURL.path + "/"
        let kept = found.filter { $0.hasPrefix(homePath) && !$0.hasPrefix(app.path) && $0 != library.path }
        // Moving a folder takes what's in it: list (and count) only the
        // outermost ("Caches/Jump Desktop", not also ".../jump.connect").
        return kept
            .filter { path in !kept.contains { path.hasPrefix($0 + "/") } }
            .sorted()
            .map { Leftover(path: $0, size: size(of: $0)) }
    }

    /// "~/Library/Preferences/com.foo*.plist" → the existing matches.
    static func expand(_ pattern: String, home: URL) -> [String] {
        guard pattern.hasPrefix("~/") else { return [] }
        let full = home.path + pattern.dropFirst(1)
        let parent = (full as NSString).deletingLastPathComponent
        let last = (full as NSString).lastPathComponent
        // Only the last component may be a glob; keep it simple and safe.
        guard !parent.contains("*"), !parent.contains("?") else { return [] }
        if !last.contains("*") && !last.contains("?") && !last.contains("[") {
            return FileManager.default.fileExists(atPath: full) ? [full] : []
        }
        return ((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? [])
            .filter { fnmatch(last, $0, 0) == 0 }
            .map { (parent as NSString).appendingPathComponent($0) }
    }

    static func size(of path: String) -> Int64 {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            return (try? fm.attributesOfItem(atPath: path)[.size] as? NSNumber)??.int64Value ?? 0
        }
        var total: Int64 = 0
        var count = 0
        let enumerator = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.fileSizeKey], options: [])
        while let url = enumerator?.nextObject() as? URL, count < 50_000 {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            count += 1
        }
        return total
    }
}
