import Foundation
#if os(macOS)
import AppKit
import Darwin
#endif

/// A process that runs code from inside an app bundle: the app itself, a
/// background app (menu bar helper, login item), or a plain process (an
/// XPC service, a helper tool). Any of them can keep files in the bundle
/// busy, so they're asked to quit before it is replaced or removed.
public struct RunningProcess: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        /// A regular app with a Dock icon.
        case app
        /// An app without a Dock icon (menu bar extra, agent, login item).
        case backgroundApp
        /// Not an app: a helper tool, XPC service or daemon.
        case process
    }

    public var pid: Int32
    public var name: String
    public var executablePath: String
    /// The `.app` it was started from, for apps.
    public var bundlePath: String?
    public var kind: Kind
    public var id: Int32 { pid }

    public init(pid: Int32, name: String, executablePath: String, bundlePath: String? = nil, kind: Kind) {
        self.pid = pid
        self.name = name
        self.executablePath = executablePath
        self.bundlePath = bundlePath
        self.kind = kind
    }

    /// "Zoom", "Zoom Helper (in the background)".
    public var label: String {
        switch kind {
        case .app: name
        case .backgroundApp, .process: "\(name) (in the background)"
        }
    }
}

/// Asked before quitting what runs from an app that is about to be
/// updated or removed.
public struct QuitRequest: Sendable {
    public enum Reason: Sendable { case update, uninstall }
    public var app: InstalledApp
    public var processes: [RunningProcess]
    public var reason: Reason
    /// These were asked to quit and didn't: the question is whether to
    /// force them (SIGKILL, and stop the background service behind them).
    public var isForce: Bool

    public init(app: InstalledApp, processes: [RunningProcess], reason: Reason, isForce: Bool = false) {
        self.app = app
        self.processes = processes
        self.reason = reason
        self.isForce = isForce
    }

    /// "Quit zoom.us to update it?" / "Force quit what's still running?"
    public var title: String {
        let verb = reason == .update ? "update" : "remove"
        if isForce { return "\(ProcessMatcher.joined(processes.map(\.name))) didn't quit. Force quit to \(verb) \(app.name)?" }
        return "Quit \(app.name) to \(verb) it?"
    }

    /// "Zoom and 2 background processes are running."
    public var summary: String {
        let foreground = processes.filter { $0.kind == .app }.map(\.name)
        let background = processes.count - foreground.count
        var parts = foreground
        if background > 0 { parts.append(background == 1 ? "1 background process" : "\(background) background processes") }
        let list = ProcessMatcher.joined(parts)
        if isForce {
            return "\(list) \(processes.count == 1 ? "is" : "are") still running from \(app.name). Force quitting stops \(processes.count == 1 ? "it" : "them") at once, and any background service behind them; unsaved work in them is lost. Ones that belong to the system ask for your password."
        }
        return "\(list) \(processes.count == 1 ? "is" : "are") running from \(app.name)."
    }

    /// One line per process, for the question's details.
    public var details: String { processes.map(\.label).joined(separator: "\n") }
}

public enum QuitDecision: Sendable, Equatable {
    /// Quit them and carry on.
    case quit
    /// Leave them running and don't install (or remove) the app.
    case cancel
}

public enum ProcessMatcher {
    /// "a", "a and b", "a, b and c".
    public static func joined(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    /// Whether `path` is `bundle` or inside it.
    static func isInside(_ path: String, bundle: String) -> Bool {
        let bundle = standardized(bundle)
        let path = standardized(path)
        return path == bundle || path.hasPrefix(bundle + "/")
    }

    private static func standardized(_ path: String) -> String {
        var p = URL(fileURLWithPath: path).standardizedFileURL.path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// The processes running code from the bundle at `appPath`, apps before
    /// background processes, without `excludingPID` (this process).
    public static func blocking(_ all: [RunningProcess], appPath: String, excludingPID: Int32? = nil) -> [RunningProcess] {
        var seen = Set<Int32>()
        return all
            .filter { $0.pid != excludingPID }
            .filter { isInside($0.executablePath, bundle: appPath) || $0.bundlePath.map { isInside($0, bundle: appPath) } == true }
            .filter { seen.insert($0.pid).inserted }
            .sorted { lhs, rhs in
                let order: [RunningProcess.Kind] = [.app, .backgroundApp, .process]
                let l = order.firstIndex(of: lhs.kind)!, r = order.firstIndex(of: rhs.kind)!
                return l != r ? l < r : lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    /// Whether the app itself (not just a helper) was among them, so it's
    /// opened again after an update.
    public static func includesApp(_ processes: [RunningProcess], appPath: String) -> Bool {
        processes.contains { $0.kind != .process && $0.bundlePath.map { standardized($0) == standardized(appPath) } == true }
    }
}

#if os(macOS)
extension ProcessMatcher {
    /// Every process this user can see: apps from NSWorkspace, the rest
    /// from the process table (helpers, XPC services, tools).
    public static func running() async -> [RunningProcess] {
        let apps: [RunningProcess] = await MainActor.run {
            NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.processIdentifier > 0 else { return nil }
                let exe = app.executableURL?.path ?? ""
                return RunningProcess(pid: app.processIdentifier,
                                      name: app.localizedName ?? (exe as NSString).lastPathComponent,
                                      executablePath: exe, bundlePath: app.bundleURL?.path,
                                      kind: app.activationPolicy == .regular ? .app : .backgroundApp)
            }
        }
        let known = Set(apps.map(\.pid))
        return apps + processTable().filter { !known.contains($0.pid) }
    }

    /// Plain processes from `proc_listallpids` / `proc_pidpath`; ones this
    /// user may not inspect are left out.
    static func processTable() -> [RunningProcess] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        }
        guard filled > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(filled)).compactMap { pid in
            guard pid > 0 else { return nil }
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { return nil }
            let path = String(cString: buffer)
            return RunningProcess(pid: pid, name: (path as NSString).lastPathComponent, executablePath: path, kind: .process)
        }
    }

    /// Asks each process to quit, never forcing it: apps get a normal Quit
    /// (they can ask to save), other processes SIGTERM. Apps go first,
    /// since quitting them often stops their helpers. Returns what is still
    /// running after `timeout`.
    public static func terminate(_ processes: [RunningProcess], timeout: TimeInterval) async -> [RunningProcess] {
        let apps = processes.filter { $0.kind != .process }
        let others = processes.filter { $0.kind == .process }
        await MainActor.run {
            for process in apps {
                if NSRunningApplication(processIdentifier: process.pid)?.terminate() != true {
                    kill(process.pid, SIGTERM)
                }
            }
        }
        var remaining = await wait(for: apps, timeout: timeout)
        // Helpers that stopped with their app don't need a signal.
        let stillOthers = others.filter(isAlive)
        for process in stillOthers { kill(process.pid, SIGTERM) }
        remaining += await wait(for: stillOthers, timeout: min(timeout, 10))
        return remaining
    }

    private static func wait(for processes: [RunningProcess], timeout: TimeInterval) async -> [RunningProcess] {
        let deadline = Date().addingTimeInterval(timeout)
        var alive = processes.filter(isAlive)
        while !alive.isEmpty, Date() < deadline {
            try? await Task.sleep(nanoseconds: 300_000_000)
            alive = alive.filter(isAlive)
        }
        return alive
    }

    /// `kill(pid, 0)`: ESRCH means it's gone; EPERM means it exists (but
    /// belongs to someone else).
    static func isAlive(_ process: RunningProcess) -> Bool {
        kill(process.pid, 0) == 0 || errno == EPERM
    }
}
#endif
