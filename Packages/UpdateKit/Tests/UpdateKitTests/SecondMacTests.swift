import XCTest
@testable import UpdateKit

/// Cases from a run on a second Mac (MacBook Pro, December 2026).
final class SecondMacTests: XCTestCase {
    func testStableNamedChannelCountsAsDefault() throws {
        // Proton Drive tags normal releases "stable" and staged ones
        // "gradual-rollout".
        let xml = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel>
        <item><sparkle:channel>gradual-rollout</sparkle:channel><sparkle:version>13025.3</sparkle:version><sparkle:shortVersionString>3.2.0</sparkle:shortVersionString><enclosure url="https://e.com/3.2.0.tar.xz"/></item>
        <item><sparkle:channel>stable</sparkle:channel><sparkle:version>12919.3</sparkle:version><sparkle:shortVersionString>3.1.1</sparkle:shortVersionString><enclosure url="https://e.com/3.1.1.tar.xz"/></item>
        </channel></rss>
        """
        let appcast = try SparkleAppcast(data: Data(xml.utf8))
        XCTAssertEqual(appcast.newestItem(systemVersion: "26.1")?.shortVersion, "3.1.1")
        XCTAssertEqual(appcast.newestItem(channels: ["gradual-rollout"], systemVersion: "26.1")?.shortVersion, "3.2.0")
    }

    func testDiscontinuedCasksStillDescribeTheApp() async throws {
        let designer = HomebrewCaskCatalog.Cask(
            token: "affinity-designer", names: ["Affinity Designer 2"], version: "2.6.5,3782",
            autoUpdates: false, deprecated: true, disabled: true, deprecationReason: "discontinued",
            appNames: ["Affinity Designer 2.app"], bundleIdentifiers: [],
            relatedIdentifiers: ["com.seriflabs.affinitydesigner2"])
        let catalog = HomebrewCaskCatalog(casks: [designer])
        let app = InstalledApp.make("Affinity Designer 2", version: "2.6.5", build: "3782", bundleID: "com.seriflabs.affinitydesigner2")

        let report = await HomebrewCaskProvider(catalog: catalog).check(Inventory(apps: [app]))
        let candidate = try XCTUnwrap(report.candidates[app.id]?.first)
        XCTAssertEqual(candidate.matchStrength, .verified)
        let result = Resolver().resolve(app, candidates: [candidate])
        XCTAssertEqual(result.status, .upToDate)
        XCTAssertTrue(result.explanation.contains("discontinued"), result.explanation)
    }

    func testOlderNameOnlyMatchIsProbablyAnotherProduct() {
        let launcher = InstalledApp.make("Python Launcher", version: "3.14.2", bundleID: "org.python.PythonLauncher")
        let result = Resolver().resolve(launcher, candidates: [
            VersionCandidate(source: .winget, version: "2.1.0.0", matchStrength: .hint, identifier: "OleksisFraga.PythonLauncher"),
        ])
        XCTAssertEqual(result.status, .unsupported)
        XCTAssertTrue(result.explanation.contains("different product"), result.explanation)
        XCTAssertNil(result.best)
        XCTAssertEqual(result.candidates.count, 1, "still shown, so the user can see what was found")

        // Same major version, a few builds behind: the same app.
        let revo = InstalledApp.make("Revo Scan 5 MetroX", version: "5.6.9.326", bundleID: "com.revopoint.RevoScan5MetroX")
        let same = Resolver().resolve(revo, candidates: [
            VersionCandidate(source: .winget, version: "5.6.9.274", matchStrength: .hint, identifier: "Revopoint.RevoScan5"),
        ])
        XCTAssertEqual(same.status, .upToDate)
        XCTAssertEqual(same.confidence, .low)
    }

    func testStaleCaskIsAFloorNotTheNewestVersion() {
        let makemkv = InstalledApp.make("MakeMKV", version: "v1.18.4", bundleID: "com.makemkv.MakeMKV")
        let stale = VersionCandidate(source: .homebrewCask, version: "v1.18.4", matchStrength: .verified, identifier: "makemkv",
                                     note: "Homebrew stopped tracking this app (fails gatekeeper check), so newer releases may exist.", isStale: true)
        let alone = Resolver().resolve(makemkv, candidates: [stale])
        XCTAssertEqual(alone.status, .upToDate)
        XCTAssertEqual(alone.confidence, .low)
        XCTAssertTrue(alone.explanation.contains("last version"), alone.explanation)

        let withWinget = Resolver().resolve(makemkv, candidates: [
            stale, VersionCandidate(source: .winget, version: "v2.0.0", matchStrength: .hint, identifier: "GuinpinSoft.MakeMKV"),
        ])
        XCTAssertEqual(withWinget.status, .possiblyNewer)
        XCTAssertTrue(withWinget.explanation.contains("for Windows"), withWinget.explanation)
    }
}
