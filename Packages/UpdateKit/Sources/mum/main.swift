import Foundation
import UpdateKit

// mum: Mac Update Manager on the command line.
//
//   mum scan  [--root DIR]... [--json]          list installed apps
//   mum check [--root DIR]... [--json] [--all]  check for updates
//   mum brew  [--json]                          outdated Homebrew formulae

let usage = """
usage: mum scan  [--root DIR]... [--json]
       mum check [--root DIR]... [--inventory FILE] [--json] [--all]
       mum brew  [--json]

  --root DIR        search DIR for apps instead of /Applications and ~/Applications
  --inventory FILE  check the apps listed in FILE (from `mum scan --json`) instead of scanning
  --json      print JSON instead of a table
  --all       list every app, not just updates and problems
"""

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else {
    print(usage)
    exit(2)
}
arguments.removeFirst()

var roots: [URL] = []
var inventoryFile: String?
var json = false
var showAll = false
while !arguments.isEmpty {
    let arg = arguments.removeFirst()
    switch arg {
    case "--root":
        guard !arguments.isEmpty else { print(usage); exit(2) }
        roots.append(URL(fileURLWithPath: (arguments.removeFirst() as NSString).expandingTildeInPath, isDirectory: true))
    case "--inventory":
        guard !arguments.isEmpty else { print(usage); exit(2) }
        inventoryFile = (arguments.removeFirst() as NSString).expandingTildeInPath
    case "--json": json = true
    case "--all": showAll = true
    case "-h", "--help": print(usage); exit(0)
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

case "check":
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
