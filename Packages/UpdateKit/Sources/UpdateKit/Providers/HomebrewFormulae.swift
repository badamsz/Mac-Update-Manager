import Foundation

/// Installed Homebrew formulae (command-line tools), read from the local
/// `brew` so the versions match what Homebrew itself would upgrade to.
public struct HomebrewFormulae: Sendable {
    public let brewPath: String?

    public init(brewPath: String? = HomebrewFormulae.findBrew()) {
        self.brewPath = brewPath
    }

    public static func findBrew() -> String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew", "/home/linuxbrew/.linuxbrew/bin/brew"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public enum Failure: Error, LocalizedError {
        case brewMissing
        case brewFailed(Int32, String)

        public var errorDescription: String? {
            switch self {
            case .brewMissing: "Homebrew is not installed."
            case let .brewFailed(code, message): "exited with \(code): \(message)"
            }
        }
    }

    /// Runs `brew info --json=v2 --installed`. Homebrew may refresh its API
    /// data first, so this can take a few seconds.
    public func installed() async throws -> [CLIToolResult] {
        guard let brewPath else { throw Failure.brewMissing }
        let data = try await Self.run(brewPath, ["info", "--json=v2", "--installed"], environment: Self.quietBrew)
        return try Self.parse(data)
    }

    /// Formula names as Homebrew spells them ("node@22", "user/tap/tool").
    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "@+._/-".contains($0)) }
    }

    /// `brew upgrade --formula <names>`. Pinned formulae are skipped by
    /// Homebrew itself. Returns brew's output.
    @discardableResult
    public func upgrade(_ names: [String], timeout: TimeInterval = 3600) async throws -> String {
        guard let brewPath else { throw Failure.brewMissing }
        guard !names.isEmpty, names.allSatisfy(Self.isValidName) else { throw Failure.brewFailed(2, "invalid formula name") }
        let data = try await Self.run(brewPath, ["upgrade", "--formula"] + names, environment: Self.changingBrew, timeout: timeout)
        return String(decoding: data, as: UTF8.self)
    }

    /// `brew uninstall --formula <name>`. Homebrew refuses when other
    /// installed formulae depend on it, and says which.
    public func uninstall(_ name: String) async throws {
        guard let brewPath else { throw Failure.brewMissing }
        guard Self.isValidName(name) else { throw Failure.brewFailed(2, "invalid formula name") }
        do {
            _ = try await Self.run(brewPath, ["uninstall", "--formula", name], environment: Self.changingBrew, timeout: 600)
        } catch let Failure.brewFailed(code, message) {
            throw Failure.brewFailed(code, Self.summarize(message))
        }
    }

    public static func parse(_ data: Data) throws -> [CLIToolResult] {
        struct Info: Decodable {
            struct Formula: Decodable {
                struct Versions: Decodable { let stable: String? }
                struct Installed: Decodable { let version: String }
                let name: String
                let desc: String?
                let homepage: String?
                let versions: Versions
                let revision: Int?
                let installed: [Installed]
                let pinned: Bool?
                let outdated: Bool?
            }
            let formulae: [Formula]
        }
        let info = try JSONDecoder().decode(Info.self, from: data)
        return info.formulae.compactMap { f in
            guard let installed = f.installed.last?.version else { return nil }
            var latest = f.versions.stable ?? installed
            if let revision = f.revision, revision > 0 { latest += "_\(revision)" }
            return CLIToolResult(
                name: f.name,
                installedVersion: installed,
                latestVersion: latest,
                isOutdated: f.outdated ?? (installed != latest),
                isPinned: f.pinned ?? false,
                summary: f.desc,
                homepage: f.homepage.flatMap { URL(string: $0) }
            )
        }.sorted { $0.name < $1.name }
    }

    /// For read-only brew calls: no auto-update, no analytics.
    /// For brew commands that change things (upgrade, reinstall, adopt,
    /// uninstall): Homebrew may refresh its catalogue first, as it does in
    /// Terminal, so it agrees with the versions we found.
    public static let changingBrew = ["HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1"]

    /// The useful part of brew's error output: its "Error:" lines, without
    /// the "you have disabled automatic updates" boilerplate.
    public static func summarize(_ message: String) -> String {
        let lines = message.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let errors = lines.filter { $0.hasPrefix("Error:") }
            .map { $0.dropFirst("Error:".count).trimmingCharacters(in: .whitespaces) }
        let useful = (errors.isEmpty ? Array(lines.suffix(3)) : errors).filter {
            !$0.contains("disabled automatic updates") && !$0.contains("Do not report this issue") && !$0.hasPrefix("/opt/homebrew/Library")
        }
        return useful.isEmpty ? (lines.last ?? message) : useful.joined(separator: " ")
    }

    public static let quietBrew = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1"]

    /// Runs a helper tool and returns its standard output. Fails on a
    /// non-zero exit, with standard error as the message, or after
    /// `timeout` seconds. `input` is written to its standard input.
    static func run(_ executable: String, _ arguments: [String], environment: [String: String] = [:],
                    timeout: TimeInterval = 300, input: Data? = nil) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env.merge(environment) { $1 }
            process.environment = env
            let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            // Read while running so a large JSON can't fill the pipe and stall brew.
            let collector = OutputCollector()
            out.fileHandleForReading.readabilityHandler = { handle in collector.append(handle.availableData) }
            process.terminationHandler = { p in
                watchdog.cancel()
                out.fileHandleForReading.readabilityHandler = nil
                collector.append(out.fileHandleForReading.readDataToEndOfFile())
                let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                if p.terminationStatus == 0 {
                    continuation.resume(returning: collector.data)
                } else {
                    continuation.resume(throwing: Failure.brewFailed(p.terminationStatus, errText.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
            let stdin = Pipe()
            if input != nil { process.standardInput = stdin }
            do {
                try process.run()
                if let input {
                    try? stdin.fileHandleForWriting.write(contentsOf: input)
                    try? stdin.fileHandleForWriting.close()
                }
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ chunk: Data) {
        lock.lock(); buffer.append(chunk); lock.unlock()
    }

    var data: Data {
        lock.lock(); defer { lock.unlock() }
        return buffer
    }
}
