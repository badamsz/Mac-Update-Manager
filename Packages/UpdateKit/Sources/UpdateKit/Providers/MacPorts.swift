import Foundation

/// An installed MacPorts port.
public struct PortResult: Identifiable, Sendable, Codable, Hashable {
    public var id: String { name }
    public var name: String
    /// "1.3.1_0": version and revision.
    public var installedVersion: String
    /// The ports tree's version; the installed one when it isn't outdated.
    public var latestVersion: String
    public var isOutdated: Bool
    /// "+universal+lto", as installed.
    public var variants: String
    /// You asked for it, rather than it coming in as a dependency.
    public var isRequested: Bool

    public init(name: String, installedVersion: String, latestVersion: String? = nil, isOutdated: Bool = false,
                variants: String = "", isRequested: Bool = false) {
        self.name = name
        self.installedVersion = installedVersion
        self.latestVersion = latestVersion ?? installedVersion
        self.isOutdated = isOutdated
        self.variants = variants
        self.isRequested = isRequested
    }
}

/// MacPorts (`/opt/local/bin/port`): installed and outdated ports, and
/// upgrading, removing and syncing them. Reading needs no password;
/// anything that changes ports runs as root through `privileged`, in its
/// own process, since MacPorts builds from source and can take a long time.
public struct MacPorts: Sendable {
    public static let defaultPath = "/opt/local/bin/port"

    public enum Failure: LocalizedError {
        case invalidName(String)

        public var errorDescription: String? {
            switch self {
            case let .invalidName(name): "\"\(name)\" isn't a port name."
            }
        }
    }

    public var path: String
    /// Runs `port` with arguments and returns its output (read-only commands).
    public var run: @Sendable ([String]) async throws -> String
    public var privileged: any PrivilegedRunner
    /// Where `port selfupdate` keeps the ports tree, to tell when it last ran.
    public var sourcesFolder: URL

    public init(path: String = MacPorts.defaultPath,
                run: (@Sendable ([String]) async throws -> String)? = nil,
                privileged: any PrivilegedRunner = ProcessPrivilegedRunner(),
                sourcesFolder: URL = URL(fileURLWithPath: "/opt/local/var/macports/sources", isDirectory: true)) {
        self.path = path
        self.run = run ?? { arguments in
            String(decoding: try await ProcessRunner.run(path, arguments, timeout: 300), as: UTF8.self)
        }
        self.privileged = privileged
        self.sourcesFolder = sourcesFolder
    }

    /// MacPorts, if it's installed.
    public static func locate(at path: String = defaultPath) -> MacPorts? {
        FileManager.default.isExecutableFile(atPath: path) ? MacPorts(path: path) : nil
    }

    // MARK: Reading

    /// Installed (active) ports, marked as requested and outdated.
    public func ports() async throws -> [PortResult] {
        async let installed = run(["-q", "installed", "active"])
        async let requested = run(["-q", "installed", "requested"])
        async let outdated = run(["-q", "outdated"])
        return Self.merge(installed: Self.parseInstalled(try await installed),
                          requested: Set(Self.parseInstalled((try? await requested) ?? "").map(\.name)),
                          outdated: Self.parseOutdated(try await outdated))
    }

    /// When the ports tree was last synced (`port selfupdate` / `sync`):
    /// the newest PortIndex under the sources folder.
    public func lastSync() -> Date? {
        guard let walker = FileManager.default.enumerator(at: sourcesFolder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                         options: [.skipsHiddenFiles]) else { return nil }
        var newest: Date?
        for case let url as URL in walker {
            if walker.level > 8 { walker.skipDescendants(); continue }
            guard url.lastPathComponent == "PortIndex",
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
            if newest.map({ date > $0 }) ?? true { newest = date }
        }
        return newest
    }

    // MARK: Changing (as root)

    /// `port -N upgrade <names>`: builds or downloads the new versions.
    public func upgrade(_ names: [String]) async throws {
        try await privileged.run(try command(["-N", "upgrade"], names),
                                 prompt: "Mac Update Manager needs your password to upgrade MacPorts ports.")
    }

    /// `port -N uninstall <name>`; MacPorts refuses (and says why) when other
    /// installed ports depend on it.
    public func uninstall(_ name: String) async throws {
        try await privileged.run(try command(["-N", "uninstall"], [name]),
                                 prompt: "Mac Update Manager needs your password to remove \(name) with MacPorts.")
    }

    /// `port -N selfupdate`: updates MacPorts and syncs the ports tree, so
    /// `port outdated` knows about new versions.
    public func sync() async throws {
        try await privileged.run(try command(["-N", "selfupdate"], []),
                                 prompt: "Mac Update Manager needs your password to sync the MacPorts ports tree.")
    }

    /// The arguments for the same commands in a terminal (`mum ports`).
    public func arguments(_ verb: String, _ names: [String]) throws -> [String] {
        try Self.check(names)
        return ["-N", verb] + names
    }

    func command(_ verb: [String], _ names: [String]) throws -> String {
        try Self.check(names)
        return ([path] + verb + names).map(Shell.quote).joined(separator: " ") + " 2>&1"
    }

    // MARK: Parsing

    /// Port names: letters, digits and `-_.+`.
    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-")
            && name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.+".unicodeScalars.contains($0) }
    }

    static func check(_ names: [String]) throws {
        if let bad = names.first(where: { !isValidName($0) }) { throw Failure.invalidName(bad) }
    }

    /// `port -q installed`: "  zlib @1.3.1_0 (active)",
    /// "  python312 @3.12.8_0+lto+optimizations (active)".
    static func parseInstalled(_ output: String) -> [PortResult] {
        output.split(separator: "\n").compactMap { raw in
            let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, parts[1].hasPrefix("@") else { return nil }
            let versionAndVariants = parts[1].dropFirst()
            let plus = versionAndVariants.firstIndex(of: "+")
            let version = String(versionAndVariants[..<(plus ?? versionAndVariants.endIndex)])
            let variants = plus.map { String(versionAndVariants[$0...]) } ?? ""
            return PortResult(name: String(parts[0]), installedVersion: version, variants: variants)
        }
    }

    /// `port -q outdated`: "curl  8.4.0_0 < 8.11.1_0", sometimes with a
    /// note after it ("(platform darwin 23 != darwin 24)"). Name → newest.
    static func parseOutdated(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        for raw in output.split(separator: "\n") {
            let parts = raw.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 4, let compare = parts.firstIndex(where: { ["<", "=", "!=", ">"].contains($0) }),
                  compare >= 2, compare + 1 < parts.count else { continue }
            result[parts[0]] = parts[compare + 1]
        }
        return result
    }

    static func merge(installed: [PortResult], requested: Set<String>, outdated: [String: String]) -> [PortResult] {
        var seen = Set<String>()
        return installed.compactMap { port in
            guard seen.insert(port.name).inserted else { return nil }
            var port = port
            port.isRequested = requested.contains(port.name)
            if let newer = outdated[port.name] {
                port.latestVersion = newer
                port.isOutdated = true
            }
            return port
        }
        .sorted { ($0.isOutdated ? 0 : 1, $0.name) < ($1.isOutdated ? 0 : 1, $1.name) }
    }
}

extension InstalledApp {
    /// Apps MacPorts installed (in /Applications/MacPorts): MacPorts updates
    /// and removes them.
    public var isMacPortsApp: Bool {
        path.hasPrefix("/Applications/MacPorts/")
    }
}
