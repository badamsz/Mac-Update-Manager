import XCTest
@testable import UpdateKit

final class SystemHelperTests: XCTestCase {
    func testProcessRunnerReturnsOutputAndReportsFailures() async throws {
        let out = try await ProcessRunner.run("/bin/sh", ["-c", "printf hello"])
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "hello")
        do {
            _ = try await ProcessRunner.run("/bin/sh", ["-c", "echo 'Error: it broke' >&2; exit 3"])
            XCTFail("expected a failure")
        } catch let ProcessRunner.Failure.exited(tool, code, output) {
            XCTAssertEqual(tool, "sh")
            XCTAssertEqual(code, 3)
            XCTAssertEqual(ProcessRunner.summarize(output), "it broke")
        }
        let echoed = try await ProcessRunner.run("/bin/cat", [], input: Data("in".utf8))
        XCTAssertEqual(String(decoding: echoed, as: UTF8.self), "in")
    }

    func testFindLooksInTheGivenFolders() {
        XCTAssertEqual(ProcessRunner.find("sh", in: ["/nowhere", "/bin"]), "/bin/sh")
        XCTAssertNil(ProcessRunner.find("no-such-tool-here", in: ["/bin"]))
    }

    func testShellQuoting() {
        XCTAssertEqual(Shell.quote("/Applications/It's Here.app"), "'/Applications/It'\\''s Here.app'")
    }

    func testTrashNamesDontCollide() {
        let now = Date(timeIntervalSince1970: 1_764_950_000)
        XCTAssertEqual(Trash.uniqueURL(for: "VLC.app", label: "3.0.23", now: now).lastPathComponent, "VLC 3.0.23 1764950000.app")
        XCTAssertEqual(Trash.uniqueURL(for: "thunderbird", now: now).lastPathComponent, "thunderbird 1764950000")
    }

    func testJSONDatesReadBothSpellingsAndWriteISO() throws {
        struct Stamp: Codable, Equatable { var at: Date }
        let date = Date(timeIntervalSince1970: 1_764_950_000)
        let iso = try JSONCoding.decoder().decode(Stamp.self, from: Data(#"{"at":"2025-12-05T15:53:20Z"}"#.utf8))
        XCTAssertEqual(iso.at, date)
        let numeric = try JSONCoding.decoder().decode(Stamp.self, from: Data(#"{"at":\#(date.timeIntervalSinceReferenceDate)}"#.utf8))
        XCTAssertEqual(numeric.at, date)
        let written = String(decoding: try JSONCoding.encoder().encode(Stamp(at: date)), as: UTF8.self)
        XCTAssertTrue(written.contains("2025-12-05T15:53:20Z"))
    }

    func testHistoryKindRoundTripsAndReadsOldEntries() throws {
        let entry = HistoryEntry(kind: .uninstall, appName: "Foo", bundleIdentifier: nil, appPath: "/Applications/Foo.app",
                                 fromVersion: "1", toVersion: HistoryEntry.uninstalled, method: "x")
        let data = try JSONCoding.encoder().encode(entry)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""kind" : "uninstall""#))
        XCTAssertEqual(try JSONCoding.decoder().decode(HistoryEntry.self, from: data).kind, .uninstall)

        func old(_ extra: String, path: String) throws -> HistoryEntry {
            let json = #"{"id":"\#(UUID().uuidString)","date":0,"appName":"x","appPath":"\#(path)","fromVersion":"1","toVersion":"2","method":"m","restored":false,"notes":[]\#(extra)}"#
            return try JSONCoding.decoder().decode(HistoryEntry.self, from: Data(json.utf8))
        }
        XCTAssertEqual(try old(#","isUninstall":true"#, path: "/Applications/x.app").kind, .uninstall)
        XCTAssertEqual(try old("", path: "brew:git").kind, .formulaUpgrade)
        XCTAssertEqual(try old("", path: "/Applications/x.app").kind, .appUpdate)
    }

    func testVerificationIsOrderedAndDescribed() {
        let url = URL(string: "https://e.com/a.zip")!
        XCTAssertEqual(DownloadSpec(url: url, source: .github, version: "1").verification, .codeSignatureOnly)
        XCTAssertFalse(Verification.codeSignatureOnly.hasPublishedCheck)
        XCTAssertEqual(DownloadSpec(url: url, source: .homebrewCask, version: "1", sha256: "a").verification.description, "SHA-256")
    }

    func testHomebrewWithoutBrewSaysSo() async {
        do {
            try await Homebrew(path: nil).upgrade(cask: "vlc")
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Homebrew is not installed.")
        }
        do {
            try await Homebrew(path: "/bin/true").upgrade(cask: "--force")
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error.localizedDescription, "\"--force\" isn't a Homebrew name.")
        }
    }

    func testHomebrewFailuresAreSummarized() async {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("fake-brew-\(UUID().uuidString)")
        try? "#!/bin/sh\necho 'Warning: You have disabled automatic updates' >&2\necho 'Error: Cask vlc is not installed.' >&2\nexit 1\n"
            .write(to: script, atomically: true, encoding: .utf8)
        _ = try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }
        do {
            try await Homebrew(path: script.path).uninstall(cask: "vlc")
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error.localizedDescription, "brew failed (1): Cask vlc is not installed.")
        }
    }
}
