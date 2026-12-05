import Foundation

/// Runs helper tools (brew, hdiutil, pkgutil, winget-go…) and finds them.
public enum ProcessRunner {
    public enum Failure: Error, LocalizedError {
        /// Non-zero exit; `output` is standard error.
        case exited(tool: String, code: Int32, output: String)

        public var errorDescription: String? {
            switch self {
            case let .exited(tool, code, output): "\(tool) exited with \(code): \(ProcessRunner.summarize(output))"
            }
        }
    }

    /// Where command-line tools are installed (Homebrew on Apple silicon,
    /// Intel, and Linux).
    public static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/home/linuxbrew/.linuxbrew/bin"]

    public static func find(_ name: String, in directories: [String] = searchPaths) -> String? {
        directories.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a tool and returns its standard output. Fails on a non-zero exit,
    /// with standard error as the message, or after `timeout` seconds.
    /// `input` is written to its standard input; `environment` is added to
    /// this process's environment.
    public static func run(_ executable: String, _ arguments: [String], environment: [String: String] = [:],
                           timeout: TimeInterval = 300, input: Data? = nil) async throws -> Data {
        let name = (executable as NSString).lastPathComponent
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            // Read while running so a large output can't fill the pipe and stall the tool.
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
                    continuation.resume(throwing: Failure.exited(tool: name, code: p.terminationStatus,
                                                                 output: errText.trimmingCharacters(in: .whitespacesAndNewlines)))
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

    /// Runs a tool attached to this terminal (its output shows as it runs)
    /// and returns its exit status. For `mum`.
    public static func runAttached(_ executable: String, _ arguments: [String], environment: [String: String] = [:]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The useful part of a tool's error output: its "Error:" lines
    /// (Homebrew's style), otherwise the last three lines, without
    /// Homebrew's "you have disabled automatic updates" boilerplate.
    public static func summarize(_ message: String) -> String {
        let lines = message.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let errors = lines.filter { $0.hasPrefix("Error:") }
            .map { $0.dropFirst("Error:".count).trimmingCharacters(in: .whitespaces) }
        let useful = (errors.isEmpty ? Array(lines.suffix(3)) : errors).filter {
            !$0.contains("disabled automatic updates") && !$0.contains("Do not report this issue") && !$0.hasPrefix("/opt/homebrew/Library")
        }
        return useful.isEmpty ? (lines.last ?? message) : useful.joined(separator: " ")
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
