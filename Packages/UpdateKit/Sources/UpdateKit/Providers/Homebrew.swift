import Foundation

/// Every `brew` call goes through here: where brew is, which environment
/// it runs in, and how its errors read.
///
/// Read-only calls skip Homebrew's auto-update (fast, and the versions match
/// what was just listed). Calls that change things let Homebrew refresh its
/// catalogue first, as it does in Terminal, so it agrees with the versions
/// found (a stale local catalogue made `--adopt` fail).
public struct Homebrew: Sendable {
    public let path: String?

    public init(path: String? = Homebrew.locate()) {
        self.path = path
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

        /// brew stopped to ask for an administrator password.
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
        _ = try await brew(["upgrade", "--formula"] + checked(names), changing: true, timeout: timeout)
    }

    /// `brew uninstall --formula <name>`; Homebrew refuses (and says why)
    /// when other installed formulae need it.
    public func uninstall(formula name: String) async throws {
        _ = try await brew(["uninstall", "--formula"] + checked([name]), changing: true, timeout: 600)
    }

    /// The arguments to upgrade formulae in a terminal (`mum`).
    public func upgradeArguments(formulae names: [String]) throws -> [String] {
        ["upgrade", "--formula"] + (try checked(names))
    }

    // MARK: Casks

    public func upgrade(cask token: String) async throws {
        _ = try await brew(["upgrade", "--cask"] + checked([token]), changing: true, timeout: 1800)
    }

    public func reinstall(cask token: String) async throws {
        _ = try await brew(["reinstall", "--cask"] + checked([token]), changing: true, timeout: 1800)
    }

    /// `brew install --cask --adopt`: take over an app installed by hand.
    public func adopt(cask token: String) async throws {
        _ = try await brew(["install", "--cask", "--adopt"] + checked([token]), changing: true, timeout: 900)
    }

    public func uninstall(cask token: String) async throws {
        _ = try await brew(["uninstall", "--cask"] + checked([token]), changing: true, timeout: 900)
    }

    /// Where Homebrew keeps its records of installed casks.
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

    private func brew(_ arguments: [String], changing: Bool, timeout: TimeInterval = 300) async throws -> Data {
        guard let path else { throw Failure.notInstalled }
        do {
            return try await ProcessRunner.run(path, arguments,
                                               environment: changing ? Self.changingEnvironment : Self.readOnlyEnvironment,
                                               timeout: timeout)
        } catch let ProcessRunner.Failure.exited(_, code, output) {
            throw Failure.failed(code: code, summary: ProcessRunner.summarize(output), output: output)
        }
    }
}
