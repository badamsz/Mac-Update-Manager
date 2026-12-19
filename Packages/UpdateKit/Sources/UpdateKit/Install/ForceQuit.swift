import Foundation

/// A launchd job that runs code from an app: a LaunchDaemon or LaunchAgent
/// plist, either in /Library or ~/Library, or inside the app itself
/// (Contents/Library/LaunchDaemons, registered with SMAppService).
public struct LaunchJob: Sendable, Hashable {
    public var label: String
    public var plist: String
    public var program: String
    /// A daemon (system domain, runs as root) rather than an agent.
    public var isDaemon: Bool
    /// The plist is inside the app: the app registers it again when it opens.
    public var isInBundle: Bool

    /// "system/<label>" or "gui/<uid>/<label>".
    public func target(uid: UInt32) -> String {
        (isDaemon ? "system" : "gui/\(uid)") + "/" + label
    }
}

/// Stopping what wouldn't quit. A process launchd keeps alive comes straight
/// back if it's only killed, so its job is booted out first (and loaded
/// again after the update); everything left is sent SIGKILL. Nothing here
/// runs without the user choosing Force Quit.
public enum ForceQuit {
    /// Jobs whose program is in the app: plists inside it, and in `folders`
    /// (LaunchDaemons and LaunchAgents folders).
    public static func jobs(appPath: String, folders: [URL]) -> [LaunchJob] {
        let app = URL(fileURLWithPath: appPath)
        let inside = ["Contents/Library/LaunchDaemons", "Contents/Library/LaunchAgents"].map { app.appendingPathComponent($0) }
        var found: [LaunchJob] = []
        for folder in inside + folders {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names.sorted() where name.hasSuffix(".plist") {
                let path = folder.appendingPathComponent(name).path
                guard let data = FileManager.default.contents(atPath: path),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let label = plist["Label"] as? String,
                      let program = program(of: plist, appPath: appPath),
                      PackageCleanup.runs(program, from: [appPath]),
                      !found.contains(where: { $0.label == label }) else { continue }
                found.append(LaunchJob(label: label, plist: path, program: program,
                                       isDaemon: folder.lastPathComponent == "LaunchDaemons",
                                       isInBundle: path.hasPrefix(app.path + "/")))
            }
        }
        return found
    }

    /// `Program`, the first of `ProgramArguments`, or `BundleProgram`
    /// (relative to the app, for SMAppService jobs).
    static func program(of plist: [String: Any], appPath: String) -> String? {
        if let program = plist["Program"] as? String { return program }
        if let first = (plist["ProgramArguments"] as? [String])?.first { return first }
        if let relative = plist["BundleProgram"] as? String { return URL(fileURLWithPath: appPath).appendingPathComponent(relative).path }
        return nil
    }

    /// Whether stopping these needs an administrator: daemons, and processes
    /// this user may not signal.
    public static func needsAdministrator(jobs: [LaunchJob], othersProcesses: Bool) -> Bool {
        othersProcesses || jobs.contains(where: \.isDaemon)
    }

    /// Boots out the jobs, then SIGKILLs the processes. Every step runs even
    /// if one fails; the caller checks what's still running.
    public static func script(jobs: [LaunchJob], pids: [Int32], uid: UInt32) -> String {
        var steps = jobs.map { "/bin/launchctl bootout \(Shell.quote($0.target(uid: uid))) >/dev/null 2>&1" }
        if !pids.isEmpty { steps.append("/bin/kill -9 \(pids.map(String.init).joined(separator: " ")) >/dev/null 2>&1") }
        steps.append("true")
        return steps.joined(separator: "; ")
    }

    /// Loads booted-out jobs again after the update. Jobs inside the app are
    /// left to the app, which registers them when it opens.
    public static func restoreScript(jobs: [LaunchJob], uid: UInt32) -> String? {
        let outside = jobs.filter { !$0.isInBundle && FileManager.default.fileExists(atPath: $0.plist) }
        guard !outside.isEmpty else { return nil }
        let steps = outside.map {
            "/bin/launchctl bootstrap \(Shell.quote($0.isDaemon ? "system" : "gui/\(uid)")) \(Shell.quote($0.plist)) >/dev/null 2>&1"
        }
        return (steps + ["true"]).joined(separator: "; ")
    }
}

/// Jobs a force quit stopped, by app path, until the update is done.
actor StoppedJobs {
    private var jobs: [String: [LaunchJob]] = [:]

    func set(_ list: [LaunchJob], for path: String) {
        jobs[path, default: []].append(contentsOf: list)
    }

    func take(for path: String) -> [LaunchJob] {
        defer { jobs[path] = nil }
        return jobs[path] ?? []
    }
}
