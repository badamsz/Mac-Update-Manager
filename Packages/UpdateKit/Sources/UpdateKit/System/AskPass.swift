import Foundation

/// A `SUDO_ASKPASS` helper: when a command run by the app needs `sudo`
/// (Homebrew replacing an app owned by root, such as Google Chrome after its
/// own updater ran), sudo runs this instead of asking a terminal, and it
/// shows the macOS password dialog. The password goes from the dialog
/// straight to sudo; the app never sees it. The helper is a script in a
/// private temporary folder, removed when the command ends.
public enum AskPass {
    /// The helper script. sudo passes its own prompt as $1; the dialog shows
    /// `reason` instead, passed to AppleScript as an argument rather than
    /// written into the script. Cancel makes osascript fail, so sudo does.
    static func script(reason: String) -> String {
        """
        #!/bin/sh
        exec /usr/bin/osascript - \(Shell.quote(reason)) <<'APPLESCRIPT'
        on run argv
            set answer to display dialog (item 1 of argv) default answer "" with hidden answer ¬
                with title "Mac Update Manager" with icon caution buttons {"Cancel", "OK"} default button "OK" cancel button "Cancel"
            return text returned of answer
        end run
        APPLESCRIPT

        """
    }

    /// Writes the helper (owner-only), runs `body` with its path, then
    /// removes it.
    public static func withHelper<T>(reason: String, _ body: (String) async throws -> T) async throws -> T {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("mum-askpass-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let helper = folder.appendingPathComponent("askpass")
        try Data(script(reason: reason).utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        return try await body(helper.path)
    }
}
