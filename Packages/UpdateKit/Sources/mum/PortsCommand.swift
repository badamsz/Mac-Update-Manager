import ArgumentParser
import Foundation
import UpdateKit

struct Ports: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "MacPorts ports.",
        discussion: "Changes run `sudo port …` in this terminal, so MacPorts asks for your password and shows its progress.",
        subcommands: [List.self, Upgrade.self, Uninstall.self, Sync.self],
        defaultSubcommand: List.self
    )

    static func macPorts() -> MacPorts {
        guard let macPorts = MacPorts.locate() else { fail("MacPorts isn't installed (no \(MacPorts.defaultPath)).", code: 1) }
        return macPorts
    }

    /// `sudo port <arguments>` in the foreground.
    static func sudo(_ macPorts: MacPorts, _ arguments: [String]) throws -> Int32 {
        try ProcessRunner.runAttached("/usr/bin/sudo", [macPorts.path] + arguments)
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List outdated ports.")

        @Flag(help: "List every installed port.") var all = false
        @Flag(help: "Print every port as JSON.") var json = false

        func run() async throws {
            let macPorts = Ports.macPorts()
            let ports: [PortResult]
            do { ports = try await macPorts.ports() } catch { fail(error.localizedDescription, code: 1) }
            if json { return printJSON(ports) }
            let shown = all ? ports : ports.filter(\.isOutdated)
            var rows = [["Port", "Installed", "Latest", "Variants", "Requested"]]
            for p in shown {
                rows.append([p.name, p.installedVersion, p.isOutdated ? p.latestVersion : "", p.variants, p.isRequested ? "yes" : ""])
            }
            table(rows)
            print("\n\(ports.filter(\.isOutdated).count) of \(ports.count) ports outdated")
            if let date = macPorts.lastSync() {
                print("Ports tree synced \(date.formatted(.relative(presentation: .named))); `mum ports sync` fetches newer versions.")
            } else {
                print("The ports tree hasn't been synced; `mum ports sync` fetches newer versions.")
            }
        }
    }

    struct Upgrade: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Upgrade ports (sudo port upgrade).")

        @Argument(help: "Ports to upgrade.") var ports: [String] = []
        @Flag(help: "Upgrade every outdated port.") var all = false
        @Flag(help: "Show what would be upgraded; change nothing.") var dryRun = false
        @Flag(name: [.customShort("y"), .long], help: "Don't ask.") var yes = false

        func validate() throws {
            if ports.isEmpty && !all { throw ValidationError("name the ports to upgrade, or pass --all") }
            if let bad = ports.first(where: { !MacPorts.isValidName($0) }) { throw ValidationError("invalid port name \(bad)") }
        }

        func run() async throws {
            let macPorts = Ports.macPorts()
            let installed: [PortResult]
            do { installed = try await macPorts.ports() } catch { fail(error.localizedDescription, code: 1) }
            let names = all ? installed.filter(\.isOutdated).map(\.name) : ports
            if names.isEmpty { return print("Every port is up to date.") }
            var rows = [["Port", "Installed", "Latest"]]
            for name in names {
                let p = installed.first { $0.name == name }
                rows.append([name, p?.installedVersion ?? "?", p?.latestVersion ?? "?"])
            }
            table(rows)
            if dryRun { return }
            if !yes, !confirm("\nUpgrade \(names.count) with MacPorts (may build from source)?") { return print("Nothing upgraded.") }
            let status = try Ports.sudo(macPorts, try macPorts.arguments("upgrade", names))
            let after = (try? await macPorts.ports()) ?? []
            for name in names {
                guard let now = after.first(where: { $0.name == name }), !now.isOutdated else { continue }
                let before = installed.first { $0.name == name }?.installedVersion
                if before != now.installedVersion { UpdateHistory.append(.portUpgrade(name: name, from: before, to: now.installedVersion)) }
            }
            if status != 0 { throw ExitCode(status) }
        }
    }

    struct Uninstall: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Uninstall ports (MacPorts refuses if others depend on them).")

        @Argument(help: "Ports to uninstall.") var ports: [String]
        @Flag(name: [.customShort("y"), .long], help: "Don't ask.") var yes = false

        func validate() throws {
            if let bad = ports.first(where: { !MacPorts.isValidName($0) }) { throw ValidationError("invalid port name \(bad)") }
        }

        func run() async throws {
            let macPorts = Ports.macPorts()
            if !yes, !confirm("Uninstall \(ports.joined(separator: ", ")) with MacPorts?") { return print("Nothing removed.") }
            let status = try Ports.sudo(macPorts, try macPorts.arguments("uninstall", ports))
            if status != 0 { throw ExitCode(status) }
        }
    }

    struct Sync: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Update MacPorts and sync the ports tree (sudo port selfupdate).")

        func run() async throws {
            let macPorts = Ports.macPorts()
            let status = try Ports.sudo(macPorts, try macPorts.arguments("selfupdate", []))
            if status != 0 { throw ExitCode(status) }
        }
    }
}
