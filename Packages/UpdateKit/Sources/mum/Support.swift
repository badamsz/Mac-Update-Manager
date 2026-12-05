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
