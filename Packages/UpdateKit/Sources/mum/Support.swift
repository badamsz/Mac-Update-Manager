import ArgumentParser
import Foundation
import UpdateKit

/// Prints "mum: <message>" to standard error and exits.
func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("mum: \(message)\n".utf8))
    exit(code)
}

func printJSON<T: Encodable>(_ value: T) {
    do {
        print(String(decoding: try JSONCoding.encoder().encode(value), as: UTF8.self))
    } catch {
        fail("couldn't write JSON: \(error.localizedDescription)", code: 1)
    }
}

func loadPreferences() -> Preferences {
    do { return try Preferences.load() } catch {
        fail("cannot read \(Preferences.defaultURL.path): \(error.localizedDescription)", code: 1)
    }
}

func savePreferences(_ preferences: Preferences) {
    do { try preferences.save() } catch {
        fail("couldn't save \(Preferences.defaultURL.path): \(error.localizedDescription)", code: 1)
    }
}

/// Asks a yes/no question on the terminal; anything but y/yes is no.
func confirm(_ question: String) -> Bool {
    print("\(question) [y/N] ", terminator: "")
    fflush(stdout)
    return ["y", "yes"].contains((readLine() ?? "").lowercased())
}

/// Columns padded to their widest cell, with a rule under the header.
func table(_ rows: [[String]]) {
    guard let header = rows.first else { return }
    var widths = header.map(\.count)
    for row in rows { for (i, cell) in row.enumerated() { widths[i] = max(widths[i], cell.count) } }
    for (n, row) in rows.enumerated() {
        let line = row.enumerated().map { i, cell in
            i == row.count - 1 ? cell : cell.padding(toLength: widths[i], withPad: " ", startingAt: 0)
        }.joined(separator: "  ")
        print(line)
        if n == 0 { print(widths.map { String(repeating: "-", count: $0) }.joined(separator: "  ")) }
    }
}

/// Whether APP names this app: its name, file name or bundle ID.
func matches(_ app: InstalledApp, _ query: String) -> Bool {
    let q = query.lowercased()
    let fileStem = (app.fileName as NSString).deletingPathExtension.lowercased()
    return app.name.lowercased() == q || fileStem == q || app.bundleIdentifier?.lowercased() == q
}

/// The installed apps APP names; fails when there are none.
func installedApps(named query: String, scan: ScanOptions) -> (apps: [InstalledApp], inventory: Inventory) {
    let inventory = scan.scanner.scan()
    let apps = inventory.apps.filter { matches($0, query) }
    if apps.isEmpty { fail("no installed app called \(query)") }
    return (apps, inventory)
}

func loadInventory(file: String?, scan: ScanOptions) throws -> Inventory {
    guard let file else { return scan.scanner.scan() }
    let path = (file as NSString).expandingTildeInPath
    do {
        return try JSONCoding.decoder().decode(Inventory.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    } catch {
        fail("cannot read \(path): \(error.localizedDescription)", code: 1)
    }
}

/// Checks the apps and drops ignores and skips that are over.
func checkAndPrune(_ inventory: Inventory) async -> CheckRun {
    let preferences = loadPreferences()
    let run = await UpdateChecker.standard(preferences: preferences).check(inventory)
    var pruned = preferences
    if pruned.prune(using: run.results) { savePreferences(pruned) }
    return run
}

#if os(macOS)
/// How `mum` answers "quit these to continue?": `--yes`, or the app's
/// "quit without asking" setting, quits; otherwise it asks on a terminal
/// and leaves everything running when nobody can answer.
/// Force quitting (what didn't quit when asked) needs `--force-quit`, the
/// app's "force quit without asking" setting, or a yes at the prompt:
/// `--yes` alone never forces anything.
func quitConfirmer(yes: Bool, forceQuit: Bool = false) -> @Sendable (QuitRequest) async -> QuitDecision {
    let defaults = UserDefaults(suiteName: SelfUpdate.bundleIdentifier)
    let quitWithoutAsking = yes || defaults?.bool(forKey: "quitAppsWithoutAsking") == true
    let forceWithoutAsking = forceQuit || defaults?.bool(forKey: "forceQuitWithoutAsking") == true
    return { request in
        if request.isForce {
            if forceWithoutAsking { return .quit }
            guard isatty(STDIN_FILENO) != 0 else { return .cancel }
            let lines = request.processes.map { "    \($0.label)" }.joined(separator: "\n")
            print("\n  \(request.summary)\n\(lines)")
            return confirm("  Force quit (unsaved work in them is lost)?") ? .quit : .cancel
        }
        if quitWithoutAsking { return .quit }
        guard isatty(STDIN_FILENO) != 0 else { return .cancel }
        let lines = request.processes.map { "    \($0.label)" }.joined(separator: "\n")
        print("\n  \(request.summary)\n\(lines)")
        let what = request.processes.count == 1 ? "it" : "them"
        return confirm("  Quit \(what) (unsaved work can still be saved)?") ? .quit : .cancel
    }
}

/// Prints an install's stages one per line and, on a terminal, keeps the
/// download line updated with its progress.
final class InstallPrinter: @unchecked Sendable {
    private let lock = NSLock()
    private let tty = isatty(STDOUT_FILENO) != 0
    private var downloading = false

    func stage(_ stage: InstallStage) {
        guard stage != .done else { return }
        lock.withLock {
            if downloading, tty { print("") }
            downloading = stage == .downloading
            print("  \(stage.rawValue.lowercased())…", terminator: downloading && tty ? "" : "\n")
            fflush(stdout)
        }
    }

    func transfer(_ progress: TransferProgress) {
        guard tty else { return }
        lock.withLock {
            guard downloading else { return }
            print("\r\u{1B}[2K  downloading… \(progress.summary)", terminator: "")
            fflush(stdout)
        }
    }

    /// Ends a download line left open.
    func finish() {
        lock.withLock {
            if downloading, tty { print("") }
            downloading = false
        }
    }
}
#endif
