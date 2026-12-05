import ArgumentParser
import Foundation
import UpdateKit

struct Ignore: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Ignore an app, or skip one of its versions.",
        discussion: "A skipped version shows again as soon as a newer release is available."
    )

    @OptionGroup var scan: ScanOptions
    @Argument(help: "The app.") var app: String
    @Option(name: .customLong("for"), help: ArgumentHelp("Only for a while: 12h, 7d, 2w or 3m.", valueName: "duration"))
    var duration: String?
    @Option(name: .customLong("version"), help: ArgumentHelp("Skip this version instead of ignoring the app.", valueName: "version"))
    var skipVersion: String?

    func validate() throws {
        if let duration, IgnoreDuration.parse(duration) == nil {
            throw ValidationError("--for takes a duration like 12h, 7d, 2w or 3m")
        }
    }

    func run() async throws {
        let until = duration.flatMap { IgnoreDuration.parse($0) }
        let when = until.map { " until \($0.formatted(date: .abbreviated, time: .shortened))" }
        var prefs = loadPreferences()
        for target in installedApps(named: app, scan: scan).apps {
            var pref = prefs[target]
            if let version = skipVersion {
                pref.skippedVersions.removeAll { $0.matches(version) }
                pref.skippedVersions.append(VersionSkip(version: version, until: until))
                print("\(target.name): skipping \(version)\(when ?? " until a newer release").")
            } else {
                pref.ignored = until == nil
                pref.ignoredUntil = until
                print("\(target.name): ignored\(when ?? "").")
            }
            prefs[target] = pref
        }
        savePreferences(prefs)
    }
}

struct Unignore: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Stop ignoring an app, or show a skipped version again.")

    @OptionGroup var scan: ScanOptions
    @Argument(help: "The app.") var app: String
    @Option(name: .customLong("version"), help: ArgumentHelp("Only show this skipped version again.", valueName: "version"))
    var skipVersion: String?

    func run() async throws {
        var prefs = loadPreferences()
        for target in installedApps(named: app, scan: scan).apps {
            var pref = prefs[target]
            if let version = skipVersion {
                pref.skippedVersions.removeAll { $0.matches(version) }
                print("\(target.name): \(version) shows again.")
            } else {
                pref.ignored = false
                pref.ignoredUntil = nil
                pref.skippedVersions = []
                print("\(target.name): no longer ignored.")
            }
            prefs[target] = pref
        }
        savePreferences(prefs)
    }
}

struct GitHubTokenCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "github-token",
        abstract: "Manage the optional GitHub token (more lookups an hour, checked GitHub downloads).",
        subcommands: [Status.self, Set.self, Remove.self],
        defaultSubcommand: Status.self
    )

    static func describe(_ status: GitHubToken.Status) -> String {
        (status.login.map { " Signed in as \($0)." } ?? "") + " \(status.remaining) of \(status.limit) API requests left this hour."
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Check the token in use.")

        func run() async throws {
            guard let token = GitHubToken.current() else {
                return print("No GitHub token. Add one with `mum github-token set` or Settings › GitHub.")
            }
            do {
                print("Token works." + GitHubTokenCommand.describe(try await GitHubToken.verify(token)))
            } catch {
                fail(error.localizedDescription, code: 1)
            }
        }
    }

    struct Set: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Check a token with GitHub and save it in the Keychain.")

        func run() async throws {
            guard let entered = getpass("GitHub token (input hidden): ").map({ String(cString: $0) })?
                .trimmingCharacters(in: .whitespaces), !entered.isEmpty
            else { throw ExitCode(2) }
            do {
                let status = try await GitHubToken.verify(entered)
                try GitHubToken.save(entered)
                print("Saved in the Keychain." + GitHubTokenCommand.describe(status))
            } catch {
                fail(error.localizedDescription, code: 1)
            }
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete the token from the Keychain.")

        func run() async throws {
            GitHubToken.delete()
            print("Removed from the Keychain.")
        }
    }
}
