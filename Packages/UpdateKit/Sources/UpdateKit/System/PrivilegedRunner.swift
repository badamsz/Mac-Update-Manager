import Foundation

/// Runs a shell command as an administrator (asks for a password).
public protocol PrivilegedRunner: Sendable {
    func run(_ command: String, prompt: String) async throws
}

/// The macOS password prompt, run by `osascript` in its own process so a
/// long command (a MacPorts build) doesn't hold up the app. Output goes to
/// the error message when it fails.
public struct ProcessPrivilegedRunner: PrivilegedRunner {
    public var timeout: TimeInterval

    public init(timeout: TimeInterval = 6 * 3600) {
        self.timeout = timeout
    }

    public func run(_ command: String, prompt: String) async throws {
        do {
            _ = try await ProcessRunner.run("/usr/bin/osascript", ["-e", Self.appleScript(command, prompt: prompt)], timeout: timeout)
        } catch let ProcessRunner.Failure.exited(_, _, output) {
            if output.contains("(-128)") { throw ProcessPrivilegedRunner.Failure.cancelled }
            throw ProcessPrivilegedRunner.Failure.failed(Self.lastLines(output))
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case cancelled
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .cancelled: "Cancelled."
            case let .failed(message): message
            }
        }
    }

    /// `do shell script "…" with prompt "…" with administrator privileges`,
    /// with the command escaped for an AppleScript string.
    static func appleScript(_ command: String, prompt: String) -> String {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let promptText = prompt.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "'")
        return "do shell script \"\(escaped)\" with prompt \"\(promptText)\" with administrator privileges"
    }

    /// The end of a long log: what went wrong is usually last.
    static func lastLines(_ output: String, count: Int = 6) -> String {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let text = lines.suffix(count).joined(separator: "\n")
        return text.replacingOccurrences(of: #"^\d+:\d+: execution error: "#, with: "", options: .regularExpression)
    }
}
