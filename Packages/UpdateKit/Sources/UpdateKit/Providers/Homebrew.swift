import Foundation

/// Every `brew` call goes through here: where brew is, which environment
/// it runs in, and how its errors read.
///
/// Read-only calls skip Homebrew's auto-update (fast, and the versions match
/// what was just listed). Calls that change things let Homebrew refresh its
/// catalogue first, as it does in Terminal, so it agrees with the versions
/// found (a stale local catalogue made `--adopt` fail). They also get a
/// `SUDO_ASKPASS` helper (`AskPass`), so when Homebrew needs `sudo` — an
/// app owned by root, a package installer — macOS shows its password
/// dialog instead of brew failing for want of a terminal.
public struct Homebrew: Sendable {
    public let path: String?
    /// Show the password dialog when Homebrew needs sudo (off where there's
    /// a terminal to ask in, or no screen).
    public var asksForPassword: Bool

    public init(path: String? = Homebrew.locate(), asksForPassword: Bool = true) {
        self.path = path
        self.asksForPassword = asksForPassword
    }

    public static func locate() -> String? { ProcessRunner.find("brew") }

    public var isInstalled: Bool { path != nil }

    public enum Failure: Error, LocalizedError {
        case notInstalled
        case invalidName(String)
        /// `summary` is brew's error in one line; `output` all of it.
        case failed(code: Int32, summary: String, output: String)

        public var errorDescription: String? {
            switch self {
            case .notInstalled: "Homebrew is not installed."
            case let .invalidName(name): "\"\(name)\" isn't a Homebrew name."
            case let .failed(code, summary, _): "brew failed (\(code)): \(summary)"
            }
        }

        /// brew needed an administrator password and didn't get one (the
        /// dialog was cancelled, or couldn't be shown).
        public var needsPassword: Bool {
            if case let .failed(_, _, output) = self { return output.contains("sudo") || output.contains("password") }
            return false
        }
    }

    public static let readOnlyEnvironment = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1"]
    public static let changingEnvironment = ["HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1"]

    /// Names as Homebrew spells them ("node@22", "user/tap/tool", "c++filt").
    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "@+._/-".contains($0)) }
    }

    // MARK: Formulae

    /// `brew info --json=v2 --installed`.
    public func installedFormulae() async throws -> [CLIToolResult] {
        try HomebrewFormulae.parse(try await brew(["info", "--json=v2", "--installed"], changing: false))
    }

    /// `brew upgrade --formula <names>`; Homebrew skips pinned ones.
    public func upgrade(formulae names: [String], timeout: TimeInterval = 3600) async throws {
        _ = try await brew(["upgrade", "--formula"] + checked(names), changing: true, timeout: timeout,
                           reason: "Homebrew needs your administrator password to upgrade \(names.joined(separator: ", ")).")
    }

    /// `brew uninstall --formula <name>`; Homebrew refuses (and says why)
    /// when other installed formulae need it.
    public func uninstall(formula name: String) async throws {
        _ = try await brew(["uninstall", "--formula"] + checked([name]), changing: true, timeout: 600,
                           reason: "Homebrew needs your administrator password to remove \(name).")
    }

    /// The arguments to upgrade formulae in a terminal (`mum`).
    public func upgradeArguments(formulae names: [String]) throws -> [String] {
        ["upgrade", "--formula"] + (try checked(names))
    }

    // MARK: Casks

    public func upgrade(cask token: String) async throws {
        _ = try await brew(["upgrade", "--cask"] + checked([token]), changing: true, timeout: 1800,
                           reason: "Homebrew needs your administrator password to update \(token).")
    }

    public func reinstall(cask token: String) async throws {
        _ = try await brew(["reinstall", "--cask"] + checked([token]), changing: true, timeout: 1800,
                           reason: "Homebrew needs your administrator password to reinstall \(token).")
    }

    /// `brew install --cask --adopt`: take over an app installed by hand.
    public func adopt(cask token: String) async throws {
        _ = try await brew(["install", "--cask", "--adopt"] + checked([token]), changing: true, timeout: 900,
                           reason: "Homebrew needs your administrator password to take over \(token).")
    }

    public func uninstall(cask token: String) async throws {
        _ = try await brew(["uninstall", "--cask"] + checked([token]), changing: true, timeout: 900,
                           reason: "Homebrew needs your administrator password to remove \(token).")
    }

    /// Where Homebrew keeps its records of installed casks.
    /// The app names a cask installs; nil when brew can't say.
    public func appNames(cask token: String) async -> [String]? {
        guard Self.isValidName(token),
              let data = try? await brew(["info", "--cask", "--json=v2", token], changing: false, timeout: 120) else { return nil }
        return BrewCheck.appNames(fromInfo: data)
    }

    public func caskroom() async -> String? {
        guard let data = try? await brew(["--caskroom"], changing: false, timeout: 60) else { return nil }
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    // MARK: Running brew

    private func checked(_ names: [String]) throws -> [String] {
        guard !names.isEmpty else { throw Failure.invalidName("") }
        if let bad = names.first(where: { !Self.isValidName($0) }) { throw Failure.invalidName(bad) }
        return names
    }

    private func brew(_ arguments: [String], changing: Bool, timeout: TimeInterval = 300, reason: String? = nil) async throws -> Data {
        guard let path else { throw Failure.notInstalled }
        func run(_ environment: [String: String]) async throws -> Data {
            do {
                return try await ProcessRunner.run(path, arguments, environment: environment, timeout: timeout)
            } catch let ProcessRunner.Failure.exited(_, code, output) {
                throw Failure.failed(code: code, summary: ProcessRunner.summarize(output), output: output)
            }
        }
        guard changing else { return try await run(Self.readOnlyEnvironment) }
        guard asksForPassword, let reason else { return try await run(Self.changingEnvironment) }
        return try await AskPass.withHelper(reason: reason) { helper in
            try await run(Self.environment(askPass: helper))
        }
    }

    /// The environment for changes, with the password helper.
    static func environment(askPass helper: String) -> [String: String] {
        changingEnvironment.merging(["SUDO_ASKPASS": helper]) { _, new in new }
    }
}
