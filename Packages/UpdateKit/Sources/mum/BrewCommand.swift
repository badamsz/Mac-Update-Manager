import ArgumentParser
import Foundation
import UpdateKit

struct Brew: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Homebrew formulae (command-line tools).",
        subcommands: [List.self, Upgrade.self, Uninstall.self],
        defaultSubcommand: List.self
    )

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List outdated formulae.")

        @Flag(help: "Print every formula as JSON.") var json = false

        func run() async throws {
            let tools: [CLIToolResult]
            do { tools = try await Homebrew().installedFormulae() } catch { fail(error.localizedDescription, code: 1) }
            if json { return printJSON(tools) }
            let outdated = tools.filter(\.isOutdated)
            var rows = [["Formula", "Installed", "Latest", "Pinned"]]
            for t in outdated { rows.append([t.name, t.installedVersion, t.latestVersion, t.isPinned ? "yes" : ""]) }
            table(rows)
            print("\n\(outdated.count) of \(tools.count) formulae outdated")
        }
    }

    struct Upgrade: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Upgrade formulae (pinned ones are left alone).")

        @Argument(help: "Formulae to upgrade.") var formulae: [String] = []
        @Flag(help: "Upgrade every outdated formula.") var all = false
        @Flag(help: "Show what would be upgraded; change nothing.") var dryRun = false
        @Flag(name: [.customShort("y"), .long], help: "Don't ask.") var yes = false

        func validate() throws {
            if formulae.isEmpty && !all { throw ValidationError("name the formulae to upgrade, or pass --all") }
            if let bad = formulae.first(where: { !Homebrew.isValidName($0) }) { throw ValidationError("invalid formula name \(bad)") }
        }

        func run() async throws {
            let homebrew = Homebrew()
            let tools: [CLIToolResult]
            do { tools = try await homebrew.installedFormulae() } catch { fail(error.localizedDescription, code: 1) }
            let names = all ? tools.filter { $0.isOutdated && !$0.isPinned }.map(\.name) : formulae
            if names.isEmpty { return print("Every formula is up to date.") }
            var rows = [["Formula", "Installed", "Latest"]]
            for name in names {
                let t = tools.first { $0.name == name }
                rows.append([name, t?.installedVersion ?? "?", t?.latestVersion ?? "?"])
            }
            table(rows)
            if dryRun { return }
            if !yes, !confirm("\nUpgrade \(names.count) with Homebrew?") { return print("Nothing upgraded.") }
            // Run brew in the foreground so its progress shows.
            guard let brew = homebrew.path else { fail(Homebrew.Failure.notInstalled.localizedDescription, code: 1) }
            let status = try ProcessRunner.runAttached(brew, try homebrew.upgradeArguments(formulae: names),
                                                       environment: Homebrew.changingEnvironment)
            if status == 0 {
                for tool in tools where names.contains(tool.name) { UpdateHistory.append(.formulaUpgrade(tool)) }
            }
            if status != 0 { throw ExitCode(status) }
        }
    }

    struct Uninstall: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Uninstall formulae (Homebrew refuses if others need them).")

        @Argument(help: "Formulae to uninstall.") var formulae: [String]
        @Flag(name: [.customShort("y"), .long], help: "Don't ask.") var yes = false

        func run() async throws {
            if !yes, !confirm("Uninstall \(formulae.joined(separator: ", ")) with Homebrew?") { return print("Nothing removed.") }
            var failures = 0
            for name in formulae {
                do {
                    try await Homebrew().uninstall(formula: name)
                    print("\(name): uninstalled.")
                } catch {
                    failures += 1
                    print("\(name): \(error.localizedDescription)")
                }
            }
            if failures > 0 { throw ExitCode(1) }
        }
    }
}
