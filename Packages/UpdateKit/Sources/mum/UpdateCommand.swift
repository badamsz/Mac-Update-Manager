import ArgumentParser
import Foundation
import UpdateKit

struct Update: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Install updates.",
        discussion: "Running apps are asked to quit; previous versions go to the Trash (see `mum restore`).",
        aliases: ["upgrade"]
    )

    @OptionGroup var scan: ScanOptions
    @Argument(help: "Apps to update.") var apps: [String] = []
    @Flag(help: "Update every app that has an update.") var all = false
    @Flag(help: "Show how each update would be installed; change nothing.") var dryRun = false
    @Flag(name: [.customShort("y"), .long], help: "Don't ask before installing.") var yes = false
    @Flag(help: "Force quit what doesn't quit when asked (and its background service), without asking.") var forceQuit = false
    @Flag(help: "Print the plans as JSON (and install nothing).") var json = false
    @Option(help: ArgumentHelp("Plan from a saved `mum check --json --all` instead of checking now.", valueName: "file"))
    var results: String?

    func validate() throws {
        if apps.isEmpty && !all { throw ValidationError("name the apps to update, or pass --all") }
    }

    func run() async throws {
        if let results {
            let path = (results as NSString).expandingTildeInPath
            let saved: CheckRun
            do {
                saved = try JSONCoding.decoder().decode(CheckRun.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            } catch {
                fail("cannot read \(path): \(error)", code: 1)
            }
            return try await install(from: saved, inventory: Inventory(apps: saved.results.map(\.app)))
        }
        let inventory = scan.scanner.scan()
        try await install(from: await checkAndPrune(inventory), inventory: inventory)
    }

    private func install(from run: CheckRun, inventory: Inventory) async throws {
        var results = run.results
        if !apps.isEmpty {
            var picked: [AppCheckResult] = []
            for query in apps {
                let found = results.filter { matches($0.app, query) }
                if found.isEmpty { fail("no installed app called \(query)") }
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
        if json { return printJSON(plans) }
        if plans.isEmpty { return print("No updates to install.") }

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
        if !yes, !confirm("Previous versions go to the Trash; you'll be asked before open apps are quit. Install?") {
            return print("Nothing installed.")
        }
        let engine = UpdateEngine(confirmSigner: Self.askAboutSigner, confirmQuit: quitConfirmer(yes: yes, forceQuit: forceQuit))
        var failed = 0
        for plan in automatic {
            print("\(plan.app.name) \(plan.targetVersion):")
            let printer = InstallPrinter()
            do {
                let outcome = try await engine.install(plan, progress: { printer.stage($0) }, transfer: { printer.transfer($0) })
                printer.finish()
                print("  \(outcome.message)")
            } catch {
                printer.finish()
                failed += 1
                print("  failed: \(error.localizedDescription)")
            }
        }
        if failed > 0 { throw ExitCode(1) }
        #else
        print("Installing needs macOS.")
        #endif
    }

    /// An installer package signed by someone other than the app's
    /// developer, but verified by checksum/signature and notarized. `--yes`
    /// doesn't answer this; no answer is no.
    @Sendable static func askAboutSigner(_ mismatch: SignerMismatch) async -> SignerDecision {
        var prefs = loadPreferences()
        if prefs[mismatch.app].trustedPackageSigners.contains(mismatch.signerTeam) { return .allowAlways }
        print("\n  Warning: \(mismatch.warning)")
        print("  Open it in Installer? [y] this time, [a] always for \(mismatch.app.name), [N] no: ", terminator: "")
        fflush(stdout)
        switch readLine()?.lowercased() {
        case "y", "yes": return .allowOnce
        case "a", "always":
            prefs[mismatch.app].trustedPackageSigners.insert(mismatch.signerTeam)
            savePreferences(prefs)
            return .allowAlways
        default: return .deny
        }
    }
}

struct Uninstall: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Remove an app (to the Trash, or with Homebrew if it installed it).",
        discussion: """
        Without --zap, you're asked whether to also move the app's settings and data to the Trash. \
        For an app an installer package put there, what the package added outside the app (background \
        services, helper tools, support files) is listed too; without --package you're asked whether \
        to remove it (one administrator prompt). Files other packages share, and system extensions, are left alone.
        """
    )

    @OptionGroup var scan: ScanOptions
    @Argument(help: "The app to remove.") var app: String
    @Flag(help: "Also move its settings and data in ~/Library to the Trash.") var zap = false
    @Flag(help: "Also remove what its installer package added (stops its background services; asks for your password).") var package = false
    @Flag(help: "Show what would be removed; change nothing.") var dryRun = false
    @Flag(name: [.customShort("y"), .long], help: "Don't ask.") var yes = false
    @Flag(help: "Force quit what doesn't quit when asked (and its background service), without asking.") var forceQuit = false

    func run() async throws {
        #if os(macOS)
        let (found, inventory) = installedApps(named: app, scan: scan)
        guard found.count == 1, let target = found.first else {
            fail("several apps match \(app): " + found.map(\.path).joined(separator: ", ") + " — use the bundle ID")
        }
        if target.isAppleSystemApp { fail("\(target.name) is part of macOS") }
        if target.isMacPortsApp { fail("MacPorts installed \(target.name): remove its port with `mum ports uninstall <port>` (or sudo port uninstall), so MacPorts' records stay right.") }
        let uninstaller = Uninstaller(engine: UpdateEngine(confirmQuit: quitConfirmer(yes: yes, forceQuit: forceQuit)))
        let plan = await uninstaller.plan(for: target, cask: nil, installedCasks: inventory.installedCaskTokens)
        let bytes = ByteCountFormatter.string(fromByteCount: plan.leftoverSize, countStyle: .file)
        print("\(target.name) \(target.displayVersion ?? "") at \(target.path)")
        print("  \(plan.summary)")
        if let cleanup = plan.package { Self.describe(cleanup) }
        if plan.leftovers.isEmpty {
            print("  No settings or data found in ~/Library.")
        } else {
            print("  Settings and data (\(bytes)):")
            for item in plan.leftovers {
                print("    \(item.displayPath())  \(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))")
            }
        }
        if dryRun { return }
        var removeData = zap
        let removable = plan.package?.removableItems ?? []
        var removePackage = package
        if !yes {
            guard confirm("Uninstall \(target.name)?") else { return print("Nothing removed.") }
            if !plan.leftovers.isEmpty && !zap {
                removeData = confirm("Also move its settings and data (\(bytes)) to the Trash?")
            }
            if !removable.isEmpty && !package {
                removePackage = confirm("Also remove the \(removable.count) item\(removable.count == 1 ? "" : "s") its installer added (asks for your password)?")
            }
        }
        do {
            print(try await uninstaller.uninstall(plan, removing: removeData ? plan.leftovers : [],
                                                  packageItems: removePackage ? removable : []).message)
        } catch {
            fail(error.localizedDescription, code: 1)
        }
        #else
        print("Uninstalling needs macOS.")
        #endif
    }

    /// What the installer package added, grouped, with what stays and why.
    static func describe(_ cleanup: PackageCleanup) {
        if let receipt = cleanup.receipts.first {
            print("  Installed by the package \(receipt.id)\(receipt.version.map { " \($0)" } ?? "").")
        }
        for path in cleanup.vendorUninstallers {
            let run = PackageCleanup.uninstallCommand(for: path) ?? "open \(Shell.quote(path))"
            print("  The developer's uninstaller may remove it more thoroughly: \(run)")
        }
        for group in cleanup.groups {
            print("  \(group.kind.title):")
            for item in group.items {
                let job = item.label.map { "  (launchd \($0))" } ?? ""
                let kept = item.isRemovable ? "" : "  — kept: \(item.keptReason ?? "")"
                print("    \(item.path)\(job)\(kept)")
            }
        }
    }
}
