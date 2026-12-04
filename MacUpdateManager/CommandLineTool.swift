import AppKit
import Foundation

/// Links the bundled `mum` tool into /usr/local/bin.
enum CommandLineTool {
    static let linkURL = URL(fileURLWithPath: "/usr/local/bin/mum")

    /// Contents/Helpers/mum inside this app.
    static var bundledURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/mum")
    }

    enum State: Equatable {
        case notInstalled
        /// The link points at this copy of the app.
        case installed
        /// Something else is at /usr/local/bin/mum (another copy of the app, or a file).
        case other(String)
    }

    static var state: State {
        let fm = FileManager.default
        if let target = try? fm.destinationOfSymbolicLink(atPath: linkURL.path) {
            let resolved = URL(fileURLWithPath: target, relativeTo: linkURL.deletingLastPathComponent()).standardizedFileURL.path
            return resolved == bundledURL.standardizedFileURL.path ? .installed : .other(resolved)
        }
        if fm.fileExists(atPath: linkURL.path) { return .other(linkURL.path) }
        return .notInstalled
    }

    enum Failure: LocalizedError {
        case missingHelper
        case translocated
        case cancelled
        case script(String)

        var errorDescription: String? {
            switch self {
            case .missingHelper:
                "This copy of the app has no command-line tool inside it."
            case .translocated:
                "Move Mac Update Manager to your Applications folder first. macOS is running it from a temporary location, so a link to it would stop working."
            case .cancelled:
                nil
            case let .script(message):
                message
            }
        }
    }

    /// Creates or replaces the link. Asks for an administrator password when
    /// /usr/local/bin is not writable (the usual case on Apple silicon).
    static func install() throws {
        let helper = bundledURL.path
        guard FileManager.default.isExecutableFile(atPath: helper) else { throw Failure.missingHelper }
        // Gatekeeper runs quarantined apps from a random read-only path.
        guard !helper.contains("/AppTranslocation/") else { throw Failure.translocated }

        let fm = FileManager.default
        let dir = linkURL.deletingLastPathComponent().path
        if fm.isWritableFile(atPath: dir) {
            try? fm.removeItem(at: linkURL)
            try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: helper)
            return
        }

        let command = "/bin/mkdir -p \(quoted(dir)) && /bin/ln -sfn \(quoted(helper)) \(quoted(linkURL.path))"
        try runAsAdministrator(command)
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func runAsAdministrator(_ command: String) throws {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with prompt \"Mac Update Manager wants to install the mum command-line tool.\" with administrator privileges"
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { throw Failure.script("Could not prepare the installer.") }
        script.executeAndReturnError(&error)
        if let error {
            // -128: the user clicked Cancel.
            if (error[NSAppleScript.errorNumber] as? Int) == -128 { throw Failure.cancelled }
            throw Failure.script(error[NSAppleScript.errorMessage] as? String ?? "The link could not be created.")
        }
    }

    /// Runs the install and reports the outcome in an alert.
    @MainActor
    static func installWithAlert() {
        let alert = NSAlert()
        if case let .other(path) = state {
            let confirm = NSAlert()
            confirm.messageText = "Replace the existing mum command?"
            confirm.informativeText = "\(linkURL.path) currently points to \(path). It will point to this copy of Mac Update Manager instead."
            confirm.addButton(withTitle: "Replace")
            confirm.addButton(withTitle: "Cancel")
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            try install()
            alert.messageText = "Command-line tool installed"
            alert.informativeText = "Run \u{201C}mum check\u{201D} in Terminal. \(linkURL.path) links to this app, so it updates when the app does."
        } catch Failure.cancelled {
            return
        } catch {
            alert.alertStyle = .warning
            alert.messageText = "The command-line tool was not installed"
            alert.informativeText = error.localizedDescription
        }
        alert.runModal()
    }
}
