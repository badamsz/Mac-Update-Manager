import XCTest
@testable import UpdateKit

final class MacPortsTests: XCTestCase {
    /// `port -q installed active`.
    private let installed = """
      curl @8.4.0_0+ssl (active)
      gettext @0.22.5_0 (active)
      python312 @3.12.8_0+lto+optimizations (active)
      zlib @1.3.1_0 (active)
    """
    /// `port -q installed requested`.
    private let requested = """
      curl @8.4.0_0+ssl (active)
      python312 @3.12.8_0+lto+optimizations (active)
    """
    /// `port -q outdated`.
    private let outdated = """
    curl                           8.4.0_0 < 8.11.1_0
    zlib                           1.3.1_0 = 1.3.1_0 (platform darwin 23 != darwin 24)
    """

    func testParsesInstalledPorts() {
        let ports = MacPorts.parseInstalled(installed)
        XCTAssertEqual(ports.map(\.name), ["curl", "gettext", "python312", "zlib"])
        XCTAssertEqual(ports[0].installedVersion, "8.4.0_0")
        XCTAssertEqual(ports[0].variants, "+ssl")
        XCTAssertEqual(ports[2].variants, "+lto+optimizations")
        XCTAssertEqual(ports[1].variants, "")
        XCTAssertTrue(MacPorts.parseInstalled("The following ports are currently installed:\nNone of the specified ports are installed.").isEmpty)
    }

    func testParsesOutdatedPorts() {
        XCTAssertEqual(MacPorts.parseOutdated(outdated), ["curl": "8.11.1_0", "zlib": "1.3.1_0"])
        XCTAssertEqual(MacPorts.parseOutdated("No installed ports are outdated."), [:])
    }

    func testPortsMergesAndSortsOutdatedFirst() async throws {
        let macports = MacPorts(path: "/opt/local/bin/port", run: { [installed, requested, outdated] args in
            switch args {
            case ["-q", "installed", "active"]: return installed
            case ["-q", "installed", "requested"]: return requested
            case ["-q", "outdated"]: return outdated
            default: XCTFail("unexpected \(args)"); return ""
            }
        })
        let ports = try await macports.ports()
        XCTAssertEqual(ports.map(\.name), ["curl", "zlib", "gettext", "python312"], "outdated first")
        let curl = ports[0]
        XCTAssertTrue(curl.isOutdated)
        XCTAssertEqual(curl.latestVersion, "8.11.1_0")
        XCTAssertTrue(curl.isRequested)
        XCTAssertTrue(ports[1].isOutdated, "rebuild for a new macOS counts")
        XCTAssertFalse(ports[2].isRequested, "gettext came in as a dependency")
        XCTAssertEqual(ports[2].latestVersion, ports[2].installedVersion)
        XCTAssertEqual(ResultList.Counts(results: [], tools: [], ports: ports).outdatedPorts, 2)
        XCTAssertEqual(ResultList.ports(ports, search: "PYTH").map(\.name), ["python312"])
    }

    final class RecordingRunner: PrivilegedRunner, @unchecked Sendable {
        var commands: [String] = []
        func run(_ command: String, prompt: String) async throws { commands.append(command) }
    }

    func testChangingCommandsRunAsRootAndCheckNames() async throws {
        let runner = RecordingRunner()
        let macports = MacPorts(path: "/opt/local/bin/port", run: { _ in "" }, privileged: runner)
        try await macports.upgrade(["curl", "python312"])
        try await macports.uninstall("gtk3+x11")
        try await macports.sync()
        XCTAssertEqual(runner.commands, [
            "'/opt/local/bin/port' '-N' 'upgrade' 'curl' 'python312' 2>&1",
            "'/opt/local/bin/port' '-N' 'uninstall' 'gtk3+x11' 2>&1",
            "'/opt/local/bin/port' '-N' 'selfupdate' 2>&1",
        ])
        do {
            try await macports.upgrade(["curl; rm -rf /"])
            XCTFail("expected an invalid name")
        } catch {
            XCTAssertTrue(runner.commands.count == 3, "nothing ran")
        }
        XCTAssertFalse(MacPorts.isValidName("-f"))
        XCTAssertEqual(try macports.arguments("upgrade", ["curl"]), ["-N", "upgrade", "curl"])
    }

    func testLastSyncIsTheNewestPortIndex() throws {
        let sources = FileManager.default.temporaryDirectory.appendingPathComponent("sources-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: sources) }
        let old = sources.appendingPathComponent("rsync.macports.org/macports/release/tarballs/ports")
        let new = sources.appendingPathComponent("github.com/macports/macports-ports")
        for dir in [old, new] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let a = old.appendingPathComponent("PortIndex"), b = new.appendingPathComponent("PortIndex")
        try Data().write(to: a)
        try Data().write(to: b)
        let then = Date(timeIntervalSince1970: 1_765_000_000)
        try FileManager.default.setAttributes([.modificationDate: then], ofItemAtPath: a.path)
        try FileManager.default.setAttributes([.modificationDate: then.addingTimeInterval(3600)], ofItemAtPath: b.path)
        let macports = MacPorts(run: { _ in "" }, sourcesFolder: sources)
        XCTAssertEqual(macports.lastSync(), then.addingTimeInterval(3600))
        XCTAssertNil(MacPorts(run: { _ in "" }, sourcesFolder: sources.appendingPathComponent("none")).lastSync())
    }

    func testMacPortsAppsAreLeftToMacPorts() {
        var app = InstalledApp.make("Inkscape", version: "1.2")
        app.path = "/Applications/MacPorts/Inkscape.app"
        let candidate = VersionCandidate(source: .homebrewCask, version: "1.4", matchStrength: .verified, identifier: "inkscape")
        let result = Resolver().resolve(app, candidates: [candidate])
        XCTAssertEqual(result.status, .managed)
        XCTAssertFalse(result.status.isActionable)
        XCTAssertTrue(ResultList.results([result], in: .updates).isEmpty, "not offered as an update")
        XCTAssertTrue(ResultList.results([result], in: .unsupported).isEmpty, "not unsupported either")
        XCTAssertEqual(ResultList.results([result], in: .all).count, 1)
        XCTAssertFalse(InstalledApp.make("Inkscape", version: "1.2").isMacPortsApp)
    }

    func testAdminPromptScript() {
        XCTAssertEqual(ProcessPrivilegedRunner.appleScript(#"'/opt/local/bin/port' "x" \y"#, prompt: #"Needs "password""#),
                       #"do shell script "'/opt/local/bin/port' \"x\" \\y" with prompt "Needs 'password'" with administrator privileges"#)
        XCTAssertEqual(ProcessPrivilegedRunner.lastLines("a\nb\n\n0:120: execution error: Error: Failed to build curl (1)", count: 1),
                       "Error: Failed to build curl (1)")
    }
}
