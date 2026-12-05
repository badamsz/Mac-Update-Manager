import Foundation
import UpdateKit

// mum: Mac Update Manager on the command line.
//
//   mum scan  [--root DIR]... [--json]          list installed apps
//   mum check [--root DIR]... [--json] [--all]  check for updates
//   mum brew  [--json]                          outdated Homebrew formulae
//   mum update [APP...|--all] [--dry-run] [--yes]  install updates
//   mum history [--json]                        past updates
//   mum restore N                               put back the version before update N

let usage = """
usage: mum scan  [--root DIR]... [--json]
       mum check [--root DIR]... [--inventory FILE] [--json] [--all]
       mum brew  [--json]
       mum brew upgrade [FORMULA...|--all] [--dry-run] [--yes]
       mum update [APP...|--all] [--dry-run] [--yes] [--json]
       mum history [--json]
       mum restore N
       mum uninstall APP [--zap] [--dry-run] [--yes]  remove an app (--zap: its settings and data too)
       mum brew uninstall FORMULA...
       mum ignore APP [--for 7d] [--version V]   ignore an app, or skip one version (until a newer release)
       mum unignore APP [--version V]
       mum github-token [status|set|remove]
       mum macos [--json]               macOS updates from Software Update (information only)
       mum permissions                  test App Management (needed to replace apps)

  APP               an app name, file name or bundle ID (case-insensitive)
  --dry-run         show how each update would be installed, change nothing
  --yes             do not ask before installing
  --root DIR        search DIR for apps instead of /Applications and ~/Applications
  --inventory FILE  check the apps listed in FILE (from `mum scan --json`) instead of scanning
  --results FILE    update: plan from a saved `mum check --json --all` instead of checking now
  --json      print JSON instead of a table
  --all       list every app (check), or update every app (update)
"""

var arguments = Array(CommandLine.arguments.dropFirst())
guard let rawCommand = arguments.first else {
    print(usage)
    exit(2)
}
arguments.removeFirst()
let command = rawCommand == "upgrade" ? "update" : rawCommand

var roots: [URL] = []
var inventoryFile: String?
var resultsFile: String?
var ignoreFor: String?
var versionArg: String?
var json = false
var showAll = false
var dryRun = false
var zapData = false
var assumeYes = false
var positional: [String] = []
while !arguments.isEmpty {
    let arg = arguments.removeFirst()
    switch arg {
    case "--root":
        guard !arguments.isEmpty else { print(usage); exit(2) }
        roots.append(URL(fileURLWithPath: (arguments.removeFirst() as NSString).expandingTildeInPath, isDirectory: true))
    case "--inventory":
        guard !arguments.isEmpty else { print(usage); exit(2) }
        inventoryFile = (arguments.removeFirst() as NSString).expandingTildeInPath
    case "--results":
        guard !arguments.isEmpty else { print(usage); exit(2) }
        resultsFile = (arguments.removeFirst() as NSString).expandingTildeInPath
    case "--for":
        guard !arguments.isEmpty else { print(usage); exit(2) }
        ignoreFor = arguments.removeFirst()
    case "--version":
        guard !arguments.isEmpty else { print(usage); exit(2) }
        versionArg = arguments.removeFirst()
    case "--json": json = true
    case "--all": showAll = true
    case "--dry-run": dryRun = true
    case "--zap": zapData = true
    case "--yes", "-y": assumeYes = true
    case "-h", "--help": print(usage); exit(0)
    case _ where !arg.hasPrefix("-"): positional.append(arg)
    default:
        FileHandle.standardError.write(Data("mum: unknown option \(arg)\n".utf8))
        exit(2)
    }
}

func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    if let data = try? encoder.encode(value) { print(String(decoding: data, as: UTF8.self)) }
}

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

let scanner = roots.isEmpty ? InventoryScanner() : InventoryScanner(searchRoots: roots)

switch command {
case "scan":
    let inventory = scanner.scan()
    if json { printJSON(inventory); exit(0) }
    var rows = [["Name", "Version", "Bundle ID", "Team", "Kind"]]
    for app in inventory.apps {
        var kind: [String] = []
        if app.isAppStoreApp { kind.append("App Store") }
        if app.sparkleFeedURL != nil { kind.append("Sparkle") }
        if app.hasElectronUpdater { kind.append("Electron") }
        if app.isAppleSystemApp { kind.append("Apple") }
        rows.append([app.name, app.displayVersion ?? "?", app.bundleIdentifier ?? "-", app.teamIdentifier ?? "-", kind.joined(separator: ", ")])
    }
    table(rows)
    print("\n\(inventory.apps.count) apps, \(inventory.installedCaskTokens.count) Homebrew casks installed")

case "check", "update":
    if command == "update", positional.isEmpty, !showAll {
        FileHandle.standardError.write(Data("mum: name the apps to update, or pass --all\n".utf8))
        exit(2)
    }
    if command == "check", !positional.isEmpty { print(usage); exit(2) }
    if command == "update", let resultsFile {
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let saved = try decoder.decode(CheckRun.self, from: Data(contentsOf: URL(fileURLWithPath: resultsFile)))
            await update(saved, inventory: Inventory(apps: saved.results.map(\.app)))
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("mum: cannot read \(resultsFile): \(error)\n".utf8))
            exit(1)
        }
    }
    let inventory: Inventory
    if let inventoryFile {
        do {
            inventory = try JSONDecoder().decode(Inventory.self, from: Data(contentsOf: URL(fileURLWithPath: inventoryFile)))
        } catch {
            FileHandle.standardError.write(Data("mum: cannot read \(inventoryFile): \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    } else {
        inventory = scanner.scan()
    }
    let preferences: Preferences
    do {
        preferences = try Preferences.load()
    } catch {
        FileHandle.standardError.write(Data("mum: cannot read \(Preferences.defaultURL.path): \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    let run = await UpdateChecker.standard(preferences: preferences).check(inventory)
    var pruned = preferences
    if pruned.prune(using: run.results) { try? pruned.save() }
    if command == "update" {
        await update(run, inventory: inventory)
        exit(0)
    }
    if json { printJSON(run); exit(0) }
    let order: [UpdateStatus] = [.updateAvailable, .possiblyNewer, .unknown, .unsupported, .upToDate, .system, .ignored]
    let shown = run.results
        .filter { showAll || [.updateAvailable, .possiblyNewer, .unknown].contains($0.status) }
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
        .unsupported: "unsupported", .upToDate: "up to date", .system: "updated with macOS",
        .ignored: "ignored",
    ]
    let summary = order.map { "\(run.count($0)) \(labels[$0]!)" }.joined(separator: ", ")
    print("\n\(run.results.count) apps: \(summary)")
    if !run.issues.isEmpty {
        print("\(run.issues.count) source problems (use --json for details)")
    }

case "history":
    let history = UpdateHistory.load()
    if json { printJSON(history.entries); exit(0) }
    var rows = [["#", "Date", "App", "From", "To", "How", "Restorable"]]
    let formatter = DateFormatter()
    formatter.dateStyle = .short
    formatter.timeStyle = .short
    for (i, e) in history.entries.enumerated() {
        rows.append(["\(i + 1)", formatter.string(from: e.date), e.appName, e.fromVersion, e.toVersion, e.method,
                     e.restored ? "restored" : (e.canRestore ? "yes" : "")])
    }
    table(rows)

case "restore":
    #if os(macOS)
    let history = UpdateHistory.load()
    guard let n = positional.first.flatMap(Int.init), (1...history.entries.count).contains(n) else {
        FileHandle.standardError.write(Data("mum: give the number of an update from `mum history`\n".utf8))
        exit(2)
    }
    let entry = history.entries[n - 1]
    do {
        print(try await UpdateEngine().restore(entry))
    } catch {
        FileHandle.standardError.write(Data("mum: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    #else
    FileHandle.standardError.write(Data("mum: restoring needs macOS\n".utf8))
    exit(1)
    #endif

case "ignore", "unignore":
    guard let query = positional.first else {
        FileHandle.standardError.write(Data("mum: name the app\n".utf8))
        exit(2)
    }
    let apps = scanner.scan().apps.filter { matches($0, query) }
    guard !apps.isEmpty else {
        FileHandle.standardError.write(Data("mum: no installed app called \(query)\n".utf8))
        exit(2)
    }
    var until: Date?
    if let ignoreFor {
        guard let date = IgnoreDuration.parse(ignoreFor) else {
            FileHandle.standardError.write(Data("mum: --for takes a duration like 12h, 7d, 2w or 3m\n".utf8))
            exit(2)
        }
        until = date
    }
    var prefs = (try? Preferences.load()) ?? Preferences()
    for app in apps {
        var pref = prefs[app]
        switch (command, versionArg) {
        case ("ignore", let version?):
            pref.skippedVersions.removeAll { $0.matches(version) }
            pref.skippedVersions.append(VersionSkip(version: version, until: until))
            print("\(app.name): skipping \(version) " + (until.map { "until \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "until a newer release") + ".")
        case ("ignore", nil):
            pref.ignored = until == nil
            pref.ignoredUntil = until
            print("\(app.name): ignored" + (until.map { " until \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "") + ".")
        case (_, let version?):
            pref.skippedVersions.removeAll { $0.matches(version) }
            print("\(app.name): \(version) shows again.")
        default:
            pref.ignored = false
            pref.ignoredUntil = nil
            pref.skippedVersions = []
            print("\(app.name): no longer ignored.")
        }
        prefs[app] = pref
    }
    do { try prefs.save() } catch {
        FileHandle.standardError.write(Data("mum: \(error.localizedDescription)\n".utf8))
        exit(1)
    }

case "github-token":
    switch positional.first ?? "status" {
    case "set":
        guard let entered = getpass("GitHub token (input hidden): ").map({ String(cString: $0) }),
              !entered.trimmingCharacters(in: .whitespaces).isEmpty else { exit(2) }
        do {
            let status = try await GitHubToken.verify(entered.trimmingCharacters(in: .whitespaces))
            try GitHubToken.save(entered.trimmingCharacters(in: .whitespaces))
            print("Saved in the Keychain." + (status.login.map { " Signed in as \($0)." } ?? "") + " \(status.remaining) of \(status.limit) API requests left this hour.")
        } catch {
            FileHandle.standardError.write(Data("mum: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    case "remove":
        GitHubToken.delete()
        print("Removed from the Keychain.")
    default:
        guard let token = GitHubToken.current() else {
            print("No GitHub token. Add one with `mum github-token set` or Settings › GitHub.")
            exit(0)
        }
        do {
            let status = try await GitHubToken.verify(token)
            print("Token works." + (status.login.map { " Signed in as \($0)." } ?? "") + " \(status.remaining) of \(status.limit) API requests left this hour.")
        } catch {
            FileHandle.standardError.write(Data("mum: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

case "macos":
    // Apple's Software Update, for information; mum never installs these.
    do {
        let updates = try await MacOSUpdate.fetch()
        if json { printJSON(updates); exit(0) }
        if updates.isEmpty { print("No macOS updates."); exit(0) }
        var rows = [["Update", "Version", "Size", "Restart"]]
        for u in updates { rows.append([u.title, u.version ?? "", u.size ?? "", u.needsRestart ? "yes" : ""]) }
        table(rows)
        print("\nInstall these from System Settings › General › Software Update.")
    } catch {
        FileHandle.standardError.write(Data("mum: \(error.localizedDescription)\n".utf8))
        exit(1)
    }

case "permissions":
    #if os(macOS)
    let status = AppManagementPermission.probe(apps: scanner.scan().apps)
    switch status {
    case .granted: print("App Management: on (for the app running mum, e.g. Terminal).")
    case .denied:
        print("App Management: off. Turn on your terminal app in System Settings › Privacy & Security › App Management.")
        exit(1)
    case .unknown: print("App Management: couldn't test (no app in /Applications belongs to your account).")
    }
    #else
    print("App Management is a macOS setting.")
    #endif

case "brew" where positional.first == "uninstall":
    let names = Array(positional.dropFirst())
    guard !names.isEmpty else {
        FileHandle.standardError.write(Data("mum: name the formulae to uninstall\n".utf8))
        exit(2)
    }
    if !assumeYes {
        print("Uninstall \(names.joined(separator: ", ")) with Homebrew? [y/N] ", terminator: "")
        guard let answer = readLine(), ["y", "yes"].contains(answer.lowercased()) else { print("Nothing removed."); exit(0) }
    }
    var failures = 0
    for name in names {
        do {
            try await HomebrewFormulae().uninstall(name)
            print("\(name): uninstalled.")
        } catch {
            failures += 1
            print("\(name): \(error.localizedDescription)")
        }
    }
    exit(failures == 0 ? 0 : 1)

case "uninstall":
    #if os(macOS)
    guard let query = positional.first else {
        FileHandle.standardError.write(Data("mum: name the app to uninstall\n".utf8))
        exit(2)
    }
    let inventory = scanner.scan()
    let found = inventory.apps.filter { matches($0, query) }
    guard found.count == 1, let app = found.first else {
        let message = found.isEmpty ? "no installed app called \(query)"
            : "several apps match \(query): " + found.map(\.path).joined(separator: ", ") + " — use the bundle ID"
        FileHandle.standardError.write(Data("mum: \(message)\n".utf8))
        exit(2)
    }
    if app.isAppleSystemApp {
        FileHandle.standardError.write(Data("mum: \(app.name) is part of macOS\n".utf8))
        exit(2)
    }
    let uninstaller = Uninstaller()
    let plan = await uninstaller.plan(for: app, cask: nil, installedCasks: inventory.installedCaskTokens)
    let bytes = ByteCountFormatter.string(fromByteCount: plan.leftoverSize, countStyle: .file)
    print("\(app.name) \(app.displayVersion ?? "") at \(app.path)")
    print("  \(plan.summary)")
    if let pkg = plan.packageID { print("  Installed by the package \(pkg); helpers it added may remain.") }
    if plan.leftovers.isEmpty {
        print("  No settings or data found in ~/Library.")
    } else {
        print("  Settings and data (\(bytes)):")
        for item in plan.leftovers {
            print("    \(item.displayPath())  \(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))")
        }
    }
    if dryRun { exit(0) }
    var removeData = zapData
    if !assumeYes {
        print("Uninstall \(app.name)? [y/N] ", terminator: "")
        guard let answer = readLine(), ["y", "yes"].contains(answer.lowercased()) else { print("Nothing removed."); exit(0) }
        if !plan.leftovers.isEmpty && !zapData {
            print("Also move its settings and data (\(bytes)) to the Trash? [y/N] ", terminator: "")
            removeData = ["y", "yes"].contains((readLine() ?? "").lowercased())
        }
    }
    do {
        let outcome = try await uninstaller.uninstall(plan, removing: removeData ? plan.leftovers : [])
        print(outcome.message)
    } catch {
        FileHandle.standardError.write(Data("mum: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    #else
    print("Uninstalling needs macOS.")
    #endif

case "brew" where positional.first == "upgrade":
    do {
        let formulae = HomebrewFormulae()
        let tools = try await formulae.installed()
        let names = showAll
            ? tools.filter { $0.isOutdated && !$0.isPinned }.map(\.name)
            : Array(positional.dropFirst())
        if names.isEmpty {
            print(showAll ? "Every formula is up to date." : "name the formulae to upgrade, or pass --all")
            exit(showAll ? 0 : 2)
        }
        if let bad = names.first(where: { !HomebrewFormulae.isValidName($0) }) {
            FileHandle.standardError.write(Data("mum: invalid formula name \(bad)\n".utf8))
            exit(2)
        }
        var rows = [["Formula", "Installed", "Latest"]]
        for name in names {
            let t = tools.first { $0.name == name }
            rows.append([name, t?.installedVersion ?? "?", t?.latestVersion ?? "?"])
        }
        table(rows)
        if dryRun { exit(0) }
        if !assumeYes {
            print("\nUpgrade \(names.count) with Homebrew? [y/N] ", terminator: "")
            guard let answer = readLine(), ["y", "yes"].contains(answer.lowercased()) else { print("Nothing upgraded."); exit(0) }
        }
        // Run brew in the foreground so its progress shows.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: formulae.brewPath!)
        process.arguments = ["upgrade", "--formula"] + names
        process.environment = ProcessInfo.processInfo.environment.merging(HomebrewFormulae.quietBrew) { $1 }
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus == 0 {
            var history = UpdateHistory.load()
            for name in names {
                let t = tools.first { $0.name == name }
                history.record(HistoryEntry(appName: name, bundleIdentifier: nil, appPath: "brew:\(name)",
                                            fromVersion: t?.installedVersion ?? "?", toVersion: t?.latestVersion ?? "?",
                                            method: "brew upgrade --formula \(name)"))
            }
            try? history.save()
        }
        exit(process.terminationStatus)
    } catch {
        FileHandle.standardError.write(Data("mum: \(error.localizedDescription)\n".utf8))
        exit(1)
    }

case "brew":
    do {
        let tools = try await HomebrewFormulae().installed()
        if json { printJSON(tools); exit(0) }
        let outdated = tools.filter(\.isOutdated)
        var rows = [["Formula", "Installed", "Latest", "Pinned"]]
        for t in outdated { rows.append([t.name, t.installedVersion, t.latestVersion, t.isPinned ? "yes" : ""]) }
        table(rows)
        print("\n\(outdated.count) of \(tools.count) formulae outdated")
    } catch {
        FileHandle.standardError.write(Data("mum: \(error.localizedDescription)\n".utf8))
        exit(1)
    }

default:
    print(usage)
    exit(2)
}

// MARK: update

nonisolated func matches(_ app: InstalledApp, _ query: String) -> Bool {
    let q = query.lowercased()
    let fileStem = (app.fileName as NSString).deletingPathExtension.lowercased()
    return app.name.lowercased() == q || fileStem == q || app.bundleIdentifier?.lowercased() == q
}

@MainActor func update(_ run: CheckRun, inventory: Inventory) async {
    var results = run.results
    if !positional.isEmpty {
        var picked: [AppCheckResult] = []
        for query in positional {
            let found = results.filter { matches($0.app, query) }
            if found.isEmpty {
                FileHandle.standardError.write(Data("mum: no installed app called \(query)\n".utf8))
                exit(2)
            }
            for r in found {
                if r.status != .updateAvailable {
                    // Several apps can share a name (an App Store copy and a
                    // direct download); say which one this is.
                    let which = found.count > 1 ? " (\(r.app.path))" : ""
                    print("\(r.app.name)\(which): \(r.status.displayName.lowercased()), nothing to install.")
                }
                picked.append(r)
            }
        }
        results = picked
    }
    let planner = UpdatePlanner(installedCasks: inventory.installedCaskTokens)
    let plans = results.compactMap(planner.plan)
    if json { printJSON(plans); return }
    if plans.isEmpty { print("No updates to install."); return }

    var rows = [["App", "Installed", "New", "How"]]
    for p in plans {
        var how = p.method.summary
        if let token = p.adoptCask { how += "; then adopt into Homebrew as \(token)" }
        rows.append([p.app.name, p.app.displayVersion ?? "?", p.targetVersion, how])
    }
    table(rows)
    let automatic = plans.filter(\.method.isAutomatic)
    print("\n\(automatic.count) of \(plans.count) can be installed by Mac Update Manager.")
    if dryRun || automatic.isEmpty { return }

    #if os(macOS)
    if !assumeYes {
        print("Running apps will be asked to quit; previous versions go to the Trash. Install? [y/N] ", terminator: "")
        guard let answer = readLine(), ["y", "yes"].contains(answer.lowercased()) else { print("Nothing installed."); return }
    }
    let engine = UpdateEngine(confirmSigner: { mismatch in
        // Installer package signed by someone other than the app's
        // developer, but verified by checksum/signature and notarized.
        var prefs = (try? Preferences.load()) ?? Preferences()
        if prefs[mismatch.app].trustedPackageSigners.contains(mismatch.signerTeam) { return .allowAlways }
        print("\n  Warning: \(mismatch.warning)")
        print("  Open it in Installer? [y] this time, [a] always for \(mismatch.app.name), [N] no: ", terminator: "")
        fflush(stdout)
        switch readLine()?.lowercased() {
        case "y", "yes": return .allowOnce
        case "a", "always":
            prefs[mismatch.app].trustedPackageSigners.insert(mismatch.signerTeam)
            try? prefs.save()
            return .allowAlways
        default: return .deny
        }
    })
    var failed = 0
    for plan in automatic {
        print("\(plan.app.name) \(plan.targetVersion): ", terminator: "")
        fflush(stdout)
        do {
            let outcome = try await engine.install(plan) { stage in
                if stage != .done { print("\(stage.rawValue.lowercased())… ", terminator: ""); fflush(stdout) }
            }
            print("\n  \(outcome.message)")
        } catch {
            failed += 1
            print("\n  failed: \(error.localizedDescription)")
        }
    }
    if failed > 0 { exit(1) }
    #else
    print("Installing needs macOS.")
    #endif
}
