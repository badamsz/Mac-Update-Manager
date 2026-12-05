import ArgumentParser
import Foundation
import UpdateKit

/// mum: Mac Update Manager on the command line. Each subcommand is its own
/// type; ArgumentParser builds the help, checks the arguments and routes.
@main
struct MUM: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mum",
        abstract: "Mac Update Manager on the command line.",
        discussion: """
        APP is an app's name, file name or bundle ID (case-insensitive).
        mum shares settings and history with the Mac Update Manager app.
        """,
        subcommands: [
            Scan.self, Check.self, Update.self, History.self, Restore.self, Uninstall.self,
            Ignore.self, Unignore.self, Brew.self, MacOS.self, GitHubTokenCommand.self, Permissions.self,
        ]
    )
}

/// --root, for commands that scan the app folders.
struct ScanOptions: ParsableArguments {
    @Option(name: .customLong("root"), help: ArgumentHelp("Search this folder for apps instead of /Applications and ~/Applications.",
                                                          valueName: "dir"))
    var roots: [String] = []

    var scanner: InventoryScanner {
        roots.isEmpty
            ? InventoryScanner()
            : InventoryScanner(searchRoots: roots.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) })
    }
}

struct Scan: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List installed apps.")

    @OptionGroup var scan: ScanOptions
    @Flag(help: "Print JSON instead of a table.") var json = false

    func run() async throws {
        let inventory = scan.scanner.scan()
        if json { return printJSON(inventory) }
        var rows = [["Name", "Version", "Bundle ID", "Team", "Kind"]]
        for app in inventory.apps {
            var kind: [String] = []
            if app.isAppStoreApp { kind.append("App Store") }
            if app.sparkleFeedURL != nil { kind.append("Sparkle") }
            if app.hasElectronUpdater { kind.append("Electron") }
            if app.isAppleSystemApp { kind.append("Apple") }
            rows.append([app.name, app.displayVersion ?? "?", app.bundleIdentifier ?? "-", app.teamIdentifier ?? "-",
                         kind.joined(separator: ", ")])
        }
        table(rows)
        print("\n\(inventory.apps.count) apps, \(inventory.installedCaskTokens.count) Homebrew casks installed")
    }
}

struct Check: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Check for updates.")

    @OptionGroup var scan: ScanOptions
    @Option(help: ArgumentHelp("Check the apps listed in this file (from `mum scan --json`) instead of scanning.", valueName: "file"))
    var inventory: String?
    @Flag(help: "Print JSON instead of a table.") var json = false
    @Flag(help: "List every app, not just updates and problems.") var all = false

    func run() async throws {
        let inventory = try loadInventory(file: inventory, scan: scan)
        let run = await checkAndPrune(inventory)
        if json { return printJSON(run) }
        let order: [UpdateStatus] = [.updateAvailable, .possiblyNewer, .unknown, .unsupported, .upToDate, .system, .ignored]
        let shown = run.results
            .filter { all || [.updateAvailable, .possiblyNewer, .unknown].contains($0.status) }
            .sorted { (order.firstIndex(of: $0.status)!, $0.app.name) < (order.firstIndex(of: $1.status)!, $1.app.name) }
        var rows = [["App", "Installed", "Available", "Source", "Confidence", "Status"]]
        for r in shown {
            rows.append([
                r.app.name, r.app.displayVersion ?? "?", r.availableVersion ?? "-",
                r.best?.source.displayName ?? "-", r.best == nil ? "-" : r.confidence.description, r.status.displayName,
            ])
        }
        table(rows)
        let labels: [UpdateStatus: String] = [
            .updateAvailable: "with updates", .possiblyNewer: "possibly newer", .unknown: "unknown",
            .unsupported: "unsupported", .upToDate: "up to date", .system: "updated with macOS", .ignored: "ignored",
        ]
        print("\n\(run.results.count) apps: " + order.map { "\(run.count($0)) \(labels[$0]!)" }.joined(separator: ", "))
        if !run.issues.isEmpty {
            print("\(run.issues.count) source problems (use --json for details)")
        }
    }
}

struct History: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List past updates and uninstalls.")

    @Flag(help: "Print JSON instead of a table.") var json = false

    func run() async throws {
        let history = UpdateHistory.load()
        if json { return printJSON(history.entries) }
        var rows = [["#", "Date", "App", "From", "To", "How", "Restorable"]]
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        for (i, e) in history.entries.enumerated() {
            rows.append(["\(i + 1)", formatter.string(from: e.date), e.appName, e.fromVersion, e.toVersion, e.method,
                         e.restored ? "restored" : (e.canRestore ? "yes" : "")])
        }
        table(rows)
    }
}

struct Restore: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Put back the version from before an update (or an uninstalled app).")

    @Argument(help: "The update's number in `mum history`.") var number: Int

    func run() async throws {
        #if os(macOS)
        let history = UpdateHistory.load()
        guard number >= 1, number <= history.entries.count else {
            throw ValidationError("there's no update \(number); see `mum history`")
        }
        do {
            print(try await UpdateEngine().restore(history.entries[number - 1]))
        } catch {
            fail(error.localizedDescription, code: 1)
        }
        #else
        fail("restoring needs macOS", code: 1)
        #endif
    }
}

struct MacOS: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "macos",
                                                    abstract: "List macOS updates from Software Update (information only).")

    @Flag(help: "Print JSON instead of a table.") var json = false

    func run() async throws {
        // Apple's Software Update, for information; mum never installs these.
        let updates: [MacOSUpdate]
        do { updates = try await MacOSUpdate.fetch() } catch { fail(error.localizedDescription, code: 1) }
        if json { return printJSON(updates) }
        if updates.isEmpty { return print("No macOS updates.") }
        var rows = [["Update", "Version", "Size", "Restart"]]
        for u in updates { rows.append([u.title, u.version ?? "", u.size ?? "", u.needsRestart ? "yes" : ""]) }
        table(rows)
        print("\nInstall these from System Settings › General › Software Update.")
    }
}

struct Permissions: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Test App Management, which replacing apps needs.")

    @OptionGroup var scan: ScanOptions

    func run() async throws {
        #if os(macOS)
        switch AppManagementPermission.probe(apps: scan.scanner.scan().apps) {
        case .granted: print("App Management: on (for the app running mum, e.g. Terminal).")
        case .denied:
            print("App Management: off. Turn on your terminal app in System Settings › Privacy & Security › App Management.")
            throw ExitCode(1)
        case .unknown: print("App Management: couldn't test (no app in /Applications belongs to your account).")
        }
        #else
        print("App Management is a macOS setting.")
        #endif
    }
}
