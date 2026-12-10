import Foundation

/// Something an installer package put outside the app bundle: a launch
/// daemon, a privileged helper, a command-line tool, a plug-in, a support
/// folder. Found from the package's receipt (`pkgutil`), or — for files a
/// postinstall script wrote — from a launchd job that runs the app's code.
public struct PackageItem: Sendable, Hashable, Identifiable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        /// A launchd job (LaunchDaemons / LaunchAgents plist).
        case backgroundService
        /// /Library/PrivilegedHelperTools.
        case helperTool
        /// /usr/local/bin and similar.
        case commandLineTool
        /// Audio, QuickLook, Spotlight, printer and other plug-ins.
        case plugin
        /// Another app the package installed (often its uninstaller).
        case app
        /// Folders and files in /Library/Application Support and elsewhere.
        case supportFile
        /// Kernel and system extensions: macOS only lets you remove these
        /// from System Settings (or the app's own uninstaller).
        case systemExtension

        public var title: String {
            switch self {
            case .backgroundService: "Background services"
            case .helperTool: "Helper tools"
            case .commandLineTool: "Command-line tools"
            case .plugin: "Plug-ins"
            case .app: "Other apps"
            case .supportFile: "Support files"
            case .systemExtension: "System extensions"
            }
        }
    }

    public var path: String
    public var kind: Kind
    /// The receipt that lists it; nil when found through a launchd job.
    public var packageID: String?
    /// Other installed packages that list the same path: left in place.
    public var sharedWith: [String]
    /// The launchd label, for background services (stopped before removal).
    public var label: String?

    public var id: String { path }

    public init(path: String, kind: Kind, packageID: String?, sharedWith: [String] = [], label: String? = nil) {
        self.path = path
        self.kind = kind
        self.packageID = packageID
        self.sharedWith = sharedWith
        self.label = label
    }

    /// Whether it can be removed here: not shared, not a system extension.
    public var isRemovable: Bool { sharedWith.isEmpty && kind != .systemExtension }

    /// Why it stays, when it does.
    public var keptReason: String? {
        if kind == .systemExtension { return "Remove it in System Settings › General › Login Items & Extensions, or with the app's own uninstaller." }
        if !sharedWith.isEmpty { return "Also installed by \(sharedWith.joined(separator: ", "))." }
        return nil
    }

    /// launchctl domain for stopping it: "system" or "gui/<uid>".
    func launchDomain(uid: UInt32) -> String? {
        guard kind == .backgroundService, label != nil else { return nil }
        return path.hasPrefix("/Library/LaunchDaemons/") ? "system" : "gui/\(uid)"
    }
}

/// What the installer package behind an app added, and how to remove it.
public struct PackageCleanup: Sendable, Hashable, Codable {
    public struct Receipt: Sendable, Hashable, Codable {
        public var id: String
        public var version: String?
        public var installedAt: Date?
    }

    /// Packages whose receipts list the app.
    public var receipts: [Receipt]
    public var items: [PackageItem]
    /// Uninstallers the vendor ships (in the package, beside or inside the
    /// app): safer than taking things apart, when there is one.
    public var vendorUninstallers: [String]

    public init(receipts: [Receipt], items: [PackageItem], vendorUninstallers: [String] = []) {
        self.receipts = receipts
        self.items = items
        self.vendorUninstallers = vendorUninstallers
    }

    public var removableItems: [PackageItem] { items.filter(\.isRemovable) }
    public var keptItems: [PackageItem] { items.filter { !$0.isRemovable } }

    public struct Group: Sendable, Identifiable {
        public var kind: PackageItem.Kind
        public var items: [PackageItem]
        public var id: PackageItem.Kind { kind }
    }

    /// Items grouped by kind, in `Kind` order.
    public var groups: [Group] {
        PackageItem.Kind.allCases.compactMap { kind in
            let list = items.filter { $0.kind == kind }
            return list.isEmpty ? nil : Group(kind: kind, items: list)
        }
    }

    /// Receipts to forget once `chosen` are gone: each one whose removable
    /// items were all chosen, so nothing it lists is left behind untracked.
    public func receiptsToForget(chosen: [PackageItem]) -> [String] {
        let chosenPaths = Set(chosen.map(\.path))
        return receipts.map(\.id).filter { id in
            items.filter { $0.packageID == id && $0.isRemovable }.allSatisfy { chosenPaths.contains($0.path) }
        }
    }

    // MARK: Parsing pkgutil

    /// `pkgutil --file-info <path>`: every "pkgid:" line.
    static func owners(fromFileInfo output: String) -> [String] {
        output.split(separator: "\n").compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("pkgid:") else { return nil }
            let id = t.dropFirst("pkgid:".count).trimmingCharacters(in: .whitespaces)
            return id.isEmpty ? nil : id
        }
    }

    /// `pkgutil --pkg-info <id>`: version, where it installed, and when.
    static func info(fromPkgInfo output: String) -> (version: String?, base: String, installedAt: Date?) {
        var fields: [String: String] = [:]
        for line in output.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[String(line[..<colon]).trimmingCharacters(in: .whitespaces)] =
                String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        let volume = fields["volume"].flatMap { $0.isEmpty ? nil : $0 } ?? "/"
        let location = fields["location"] ?? ""
        let base = normalize(volume + "/" + location)
        let date = fields["install-time"].flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
        return (fields["version"], base, date)
    }

    static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." && !part.isEmpty {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    // MARK: Which paths are items

    /// Folders that hold one folder per vendor or product: a child folder
    /// listed by a receipt is removed as one item.
    static let vendorFolders: Set<String> = [
        "/Applications", "/Library/Application Support", "/Library/Frameworks", "/Library/Caches", "/Library/Logs",
        "/Library/Preferences", "/Library/Audio/Plug-Ins/Components", "/Library/Audio/Plug-Ins/HAL",
        "/Library/Audio/Plug-Ins/VST", "/Library/Audio/Plug-Ins/VST3", "/Library/Audio/MIDI Drivers",
        "/Library/Internet Plug-Ins", "/Library/PreferencePanes", "/Library/QuickLook", "/Library/Spotlight",
        "/Library/Screen Savers", "/Library/Services", "/Library/Input Methods", "/Library/Extensions",
        "/Library/Printers", "/Library/Contextual Menu Items", "/Library/CoreMediaIO/Plug-Ins/DAL",
        "/Library/Filesystems", "/Library/Security/SecurityAgentPlugins", "/Library/DriverExtensions",
        "/Library/Mail/Bundles", "/Library/PrivilegedHelperTools", "/Library/LaunchDaemons", "/Library/LaunchAgents",
        "/opt",
    ]

    /// Never touched, nor anything inside them.
    static let protectedPrefixes = [
        "/System/", "/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/usr/lib/", "/usr/libexec/", "/usr/share/",
        "/private/var/db/", "/var/db/", "/Library/Apple/", "/Users/", "/private/var/folders/", "/dev/", "/cores/",
    ]

    /// Bundles removed whole wherever they are.
    static let bundleExtensions: Set<String> = [
        "app", "framework", "bundle", "plugin", "kext", "component", "vst", "vst3", "driver", "prefpane",
        "qlgenerator", "mdimporter", "saver", "xpc", "systemextension", "dext", "appex",
    ]

    /// The item a listed file belongs to: the vendor's folder in a shared
    /// folder, else the outermost bundle, else the file itself. Nil when the
    /// file is in the app (removed with it), the item would contain the app,
    /// or the path is one we never touch.
    static func itemRoot(for file: String, appPath: String) -> String? {
        let path = normalize(file)
        let app = normalize(appPath)
        if path == app || path.hasPrefix(app + "/") { return nil }
        if protectedPrefixes.contains(where: { path.hasPrefix($0) }) { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        func prefix(_ n: Int) -> String { "/" + parts.prefix(n).joined(separator: "/") }
        func usable(_ root: String) -> Bool { !(app == root || app.hasPrefix(root + "/")) }

        for n in 1..<parts.count where vendorFolders.contains(prefix(n)) {
            let root = prefix(n + 1)
            if usable(root) { return root }
            break
        }
        for n in 1...parts.count where !parts[n - 1].hasPrefix("._")
            && bundleExtensions.contains((parts[n - 1] as NSString).pathExtension.lowercased()) {
            let root = prefix(n)
            if usable(root) { return root }
        }
        // A file in a folder we don't know: just that file.
        return parts.count >= 3 ? path : nil
    }

    static func kind(of path: String) -> PackageItem.Kind {
        // "._Name.app" is a file of extra metadata (AppleDouble), not an app.
        if (path as NSString).lastPathComponent.hasPrefix("._") { return .supportFile }
        let ext = (path as NSString).pathExtension.lowercased()
        if ["kext", "systemextension", "dext"].contains(ext) || path.hasPrefix("/Library/Extensions/")
            || path.hasPrefix("/Library/DriverExtensions/") { return .systemExtension }
        if path.hasPrefix("/Library/LaunchDaemons/") || path.hasPrefix("/Library/LaunchAgents/")
            || path.contains("/Library/LaunchAgents/") { return .backgroundService }
        if path.hasPrefix("/Library/PrivilegedHelperTools/") { return .helperTool }
        if path.hasPrefix("/usr/local/bin/") || path.hasPrefix("/usr/local/sbin/") { return .commandLineTool }
        if ext == "app" { return .app }
        let pluginFolders = ["/Library/Audio/", "/Library/Internet Plug-Ins/", "/Library/PreferencePanes/", "/Library/QuickLook/",
                             "/Library/Spotlight/", "/Library/Screen Savers/", "/Library/Services/", "/Library/Input Methods/",
                             "/Library/Printers/", "/Library/Contextual Menu Items/", "/Library/CoreMediaIO/", "/Library/Filesystems/",
                             "/Library/Security/", "/Library/Mail/"]
        if pluginFolders.contains(where: path.hasPrefix) { return .plugin }
        return .supportFile
    }

    /// The items for a receipt's file list (paths relative to `base`).
    static func items(files: [String], base: String, appPath: String, packageID: String) -> [PackageItem] {
        var seen = Set<String>()
        return files.compactMap { file -> PackageItem? in
            let trimmed = file.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let root = itemRoot(for: base + "/" + trimmed, appPath: appPath),
                  seen.insert(root).inserted else { return nil }
            return PackageItem(path: root, kind: kind(of: root), packageID: packageID)
        }
    }

    // MARK: launchd jobs

    /// A launchd plist's label and the program it runs.
    static func launchJob(_ data: Data) -> (label: String, program: String)? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = plist["Label"] as? String else { return nil }
        let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
        guard let program else { return nil }
        return (label, program)
    }

    /// Whether a job runs code from the app or from one of the items.
    static func runs(_ program: String, from roots: [String]) -> Bool {
        let p = normalize(program)
        return roots.contains { p == normalize($0) || p.hasPrefix(normalize($0) + "/") }
    }

    // MARK: Vendor uninstallers

    static func isUninstaller(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        guard !name.hasPrefix("._") else { return false }
        return (name.hasSuffix(".app") || name.hasSuffix(".command") || name.hasSuffix(".tool") || name.hasSuffix(".sh"))
            && (name.contains("uninstall") || name.contains("remove"))
    }

    /// For an uninstaller that's a script, the Terminal command that runs
    /// it (they usually need administrator rights); nil for apps, which are
    /// opened. Jump Desktop Connect ships Contents/Resources/uninstall_mac.sh.
    public static func uninstallCommand(for path: String) -> String? {
        let ext = (path as NSString).pathExtension.lowercased()
        guard ["sh", "command", "tool"].contains(ext) else { return nil }
        return "sudo /bin/sh \(Shell.quote(path))"
    }

    // MARK: Removing

    /// One administrator command: stop the background services, move each
    /// item to the Trash, then forget the receipts. A step that fails
    /// doesn't stop the rest; the caller checks what is still there.
    static func removalScript(items: [PackageItem], forget: [String], uid: UInt32, trash: String, stamp: Int) -> String {
        var commands: [String] = []
        for item in items {
            if let domain = item.launchDomain(uid: uid), let label = item.label {
                commands.append("/bin/launchctl bootout \(Shell.quote(domain + "/" + label)) >/dev/null 2>&1")
            }
        }
        var used = Set<String>()
        for item in items {
            let name = (item.path as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension
            let base = (name as NSString).deletingPathExtension
            var target = ""
            for n in 0... {
                let stem = "\(base) \(stamp)" + (n == 0 ? "" : " \(n)")
                target = trash + "/" + (ext.isEmpty ? stem : "\(stem).\(ext)")
                if used.insert(target).inserted { break }
            }
            commands.append("/bin/mv -f \(Shell.quote(item.path)) \(Shell.quote(target)) 2>/dev/null")
        }
        for id in forget {
            commands.append("/usr/sbin/pkgutil --forget \(Shell.quote(id)) >/dev/null 2>&1")
        }
        commands.append("true")
        return commands.joined(separator: "; ")
    }
}

/// Reads the receipts and launchd jobs behind an app. `pkgutil` and the
/// file checks are passed in, so the rules can be tested anywhere.
public struct PackageInspector: Sendable {
    public var pkgutil: @Sendable ([String]) async throws -> String
    public var fileExists: @Sendable (String) -> Bool
    /// LaunchDaemons and LaunchAgents folders to look through.
    public var launchFolders: [URL]

    public init(pkgutil: @escaping @Sendable ([String]) async throws -> String,
                fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                launchFolders: [URL] = PackageInspector.standardLaunchFolders) {
        self.pkgutil = pkgutil
        self.fileExists = fileExists
        self.launchFolders = launchFolders
    }

    public static var standardLaunchFolders: [URL] {
        ["/Library/LaunchDaemons", "/Library/LaunchAgents"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            + [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents", isDirectory: true)]
    }

    #if os(macOS)
    /// Runs `/usr/sbin/pkgutil`.
    public static let system = PackageInspector(pkgutil: { arguments in
        let output = try await ProcessRunner.run("/usr/sbin/pkgutil", arguments, timeout: 60)
        return String(decoding: output, as: UTF8.self)
    })
    #endif

    /// What the app's package added, plus launchd jobs that run its code.
    /// Nil when there's nothing beyond the bundle.
    public func cleanup(for app: InstalledApp) async -> PackageCleanup? {
        guard !app.isAppleSystemApp, !app.isAppStoreApp else { return nil }
        let owners = await owners(of: app.path).filter { !$0.hasPrefix("com.apple.") }

        var receipts: [PackageCleanup.Receipt] = []
        var items: [PackageItem] = []
        for id in owners {
            guard let infoText = try? await pkgutil(["--pkg-info", id]) else { continue }
            let info = PackageCleanup.info(fromPkgInfo: infoText)
            receipts.append(.init(id: id, version: info.version, installedAt: info.installedAt))
            // `--only-files` only modifies `--files`; on its own pkgutil prints its usage.
            let files = (try? await pkgutil(["--only-files", "--files", id]))?.split(separator: "\n").map(String.init) ?? []
            for item in PackageCleanup.items(files: files, base: info.base, appPath: app.path, packageID: id)
            where fileExists(item.path) && !items.contains(where: { $0.path == item.path }) {
                items.append(item)
            }
        }

        // Other packages that list the same path keep it.
        let ours = Set(owners)
        for index in items.indices {
            items[index].sharedWith = await self.owners(of: items[index].path).filter { !ours.contains($0) }
        }

        // launchd jobs: labels for listed plists, and jobs a script added
        // that run code from the app or the items.
        let roots = [app.path] + items.map(\.path)
        for folder in launchFolders {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names.sorted() where name.hasSuffix(".plist") {
                let path = folder.appendingPathComponent(name).path
                guard let data = FileManager.default.contents(atPath: path),
                      let job = PackageCleanup.launchJob(data) else { continue }
                if let index = items.firstIndex(where: { $0.path == path }) {
                    items[index].label = job.label
                    items[index].kind = .backgroundService
                } else if PackageCleanup.runs(job.program, from: roots) {
                    items.append(PackageItem(path: path, kind: .backgroundService, packageID: nil, label: job.label))
                }
            }
        }

        let uninstallers = vendorUninstallers(for: app, items: items)
        guard !receipts.isEmpty || !items.isEmpty else { return nil }
        return PackageCleanup(receipts: receipts, items: items, vendorUninstallers: uninstallers)
    }

    private func owners(of path: String) async -> [String] {
        guard let output = try? await pkgutil(["--file-info", path]) else { return [] }
        return PackageCleanup.owners(fromFileInfo: output)
    }

    /// Uninstallers in the package, inside the app, or beside it in its own
    /// folder (not loose in /Applications).
    private func vendorUninstallers(for app: InstalledApp, items: [PackageItem]) -> [String] {
        var found = items.map(\.path).filter(PackageCleanup.isUninstaller)
        let fm = FileManager.default
        let resources = URL(fileURLWithPath: app.path).appendingPathComponent("Contents/Resources")
        let parent = URL(fileURLWithPath: app.path).deletingLastPathComponent()
        var folders = [resources]
        if !["/Applications", "/Applications/Utilities"].contains(parent.path) { folders.append(parent) }
        for folder in folders {
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                let path = folder.appendingPathComponent(name).path
                if PackageCleanup.isUninstaller(path), path != app.path { found.append(path) }
            }
        }
        var seen = Set<String>()
        found = found.filter { seen.insert($0).inserted }
        // "uninstall_mac_legacy.sh" is for old versions: only when it's all there is.
        let current = found.filter { !($0 as NSString).lastPathComponent.lowercased().contains("legacy") }
        return current.isEmpty ? found : current
    }
}
