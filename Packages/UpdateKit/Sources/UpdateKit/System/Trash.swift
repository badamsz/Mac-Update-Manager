import Foundation

/// Quoting for the few shell commands run with administrator rights.
public enum Shell {
    /// Single-quotes a path or argument for /bin/sh.
    public static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// The user's Trash: everything Mac Update Manager removes goes here, so
/// it can be put back.
public enum Trash {
    public static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    }

    /// A name in the Trash that won't collide:
    /// "~/.Trash/VLC 3.0.23 1764950000.app".
    public static func uniqueURL(for fileName: String, label: String? = nil, now: Date = Date()) -> URL {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        let name = [base, label, String(Int(now.timeIntervalSince1970))].compactMap { $0 }.joined(separator: " ")
        return folder.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
    }

    #if os(macOS)
    /// Moves an item to the Trash as Finder would; returns where it went.
    @discardableResult
    public static func move(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
    #endif
}

#if os(macOS)
extension PrivilegedRunner {
    /// `mv` with an administrator prompt, for folders the user can't change.
    public func move(_ source: String, to destination: String, prompt: String) async throws {
        try await run("/bin/mv \(Shell.quote(source)) \(Shell.quote(destination))", prompt: prompt)
    }

    /// Moves an item to the Trash with an administrator prompt; returns
    /// where it went.
    public func moveToTrash(_ path: String, label: String? = nil, prompt: String) async throws -> String {
        let target = Trash.uniqueURL(for: (path as NSString).lastPathComponent, label: label).path
        try await move(path, to: target, prompt: prompt)
        return target
    }
}
#endif
