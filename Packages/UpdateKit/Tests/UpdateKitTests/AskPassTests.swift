import XCTest
@testable import UpdateKit

final class AskPassTests: XCTestCase {
    func testScriptShowsTheReasonAsAnArgument() {
        let script = AskPass.script(reason: "Homebrew needs your administrator password to update Tom's \"app\".")
        XCTAssertTrue(script.hasPrefix("#!/bin/sh\n"))
        XCTAssertTrue(script.contains(#"exec /usr/bin/osascript - 'Homebrew needs your administrator password to update Tom'\''s "app".' <<'APPLESCRIPT'"#),
                      "the reason is a quoted argument, never part of the AppleScript")
        XCTAssertTrue(script.contains("with hidden answer"))
        XCTAssertTrue(script.contains("(item 1 of argv)"))
    }

    func testHelperIsPrivateAndRemoved() async throws {
        var seen: String?
        try await AskPass.withHelper(reason: "x") { path in
            seen = path
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
            let folder = (path as NSString).deletingLastPathComponent
            let folderAttributes = try FileManager.default.attributesOfItem(atPath: folder)
            XCTAssertEqual((folderAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        }
        let path = try XCTUnwrap(seen)
        XCTAssertFalse(FileManager.default.fileExists(atPath: (path as NSString).deletingLastPathComponent), "gone afterwards")
    }

    /// A stand-in brew that records the SUDO_ASKPASS it was given and
    /// whether that helper existed while it ran.
    private func fakeBrew() throws -> (brew: String, log: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fakebrew-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("log")
        let brew = folder.appendingPathComponent("brew")
        try Data("""
        #!/bin/sh
        if [ -n "$SUDO_ASKPASS" ] && [ -x "$SUDO_ASKPASS" ]; then echo "askpass $*" >> '\(log.path)'; else echo "none $*" >> '\(log.path)'; fi
        echo "analytics=$HOMEBREW_NO_ANALYTICS" >> '\(log.path)'

        """.utf8).write(to: brew)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
        return (brew.path, log)
    }

    func testChangingCommandsGetTheHelper() async throws {
        let (brew, log) = try fakeBrew()
        try await Homebrew(path: brew).upgrade(cask: "google-chrome")
        _ = try? await Homebrew(path: brew).installedFormulae()
        try await Homebrew(path: brew, asksForPassword: false).uninstall(cask: "zoom")
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        // (HOMEBREW_NO_AUTO_UPDATE isn't checked here: CI machines set it for
        // every process. `testPasswordFailuresAreRecognized` checks the app's own.)
        XCTAssertEqual(lines, [
            "askpass upgrade --cask google-chrome",
            "analytics=1",
            "none info --json=v2 --installed",
            "analytics=1",
            "none uninstall --cask zoom",
            "analytics=1",
        ])
    }

    func testPasswordFailuresAreRecognized() {
        let cancelled = Homebrew.Failure.failed(code: 1, summary: "x", output: "sudo: no password was provided\nsudo: a password is required")
        XCTAssertTrue(cancelled.needsPassword)
        XCTAssertFalse(Homebrew.Failure.failed(code: 1, summary: "x", output: "Error: Download failed").needsPassword)
        XCTAssertEqual(Homebrew.environment(askPass: "/tmp/h")["SUDO_ASKPASS"], "/tmp/h")
        XCTAssertNil(Homebrew.environment(askPass: "/tmp/h")["HOMEBREW_NO_AUTO_UPDATE"], "changes let Homebrew refresh first")
    }
}
