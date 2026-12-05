import Foundation
#if canImport(os)
import os
#endif

/// Diagnostics for failures that don't stop the work (a cache or history
/// file that couldn't be written, a source that couldn't be read). On macOS
/// they go to the unified log — Console.app, subsystem
/// com.badamsz.MacUpdateManager; elsewhere to standard error when
/// MUM_DEBUG is set.
public struct Log: Sendable {
    public let category: String

    public static let checks = Log(category: "checks")
    public static let install = Log(category: "install")
    public static let storage = Log(category: "storage")
    public static let background = Log(category: "background")

    public static let subsystem = "com.badamsz.MacUpdateManager"

    public func error(_ message: String) { write(message, error: true) }
    public func info(_ message: String) { write(message, error: false) }

    private func write(_ message: String, error: Bool) {
        #if canImport(os)
        let logger = Logger(subsystem: Self.subsystem, category: category)
        if error { logger.error("\(message, privacy: .public)") } else { logger.info("\(message, privacy: .public)") }
        #else
        if ProcessInfo.processInfo.environment["MUM_DEBUG"] != nil {
            FileHandle.standardError.write(Data("[\(category)] \(message)\n".utf8))
        }
        #endif
    }
}
