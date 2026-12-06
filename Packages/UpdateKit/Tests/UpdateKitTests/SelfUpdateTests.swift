import XCTest
@testable import UpdateKit

final class SelfUpdateTests: XCTestCase {
    private func releases() throws -> [SelfUpdate.Release] {
        try SelfUpdate.parse(Fixture.data("mum-releases.json"))
    }

    func testParseSkipsDraftsAndForeignAssets() throws {
        let list = try releases()
        // The draft (0.4.0) and the release whose zip isn't on GitHub (0.2.1) are left out.
        XCTAssertEqual(list.map(\.version), ["0.3.0-beta.1", "0.2.0", "0.1.0"])
        let beta = list[0]
        XCTAssertTrue(beta.isPrerelease)
        XCTAssertEqual(beta.asset.lastPathComponent, "MacUpdateManager-0.3.0-beta.1.zip")
        XCTAssertEqual(beta.sha256, String(repeating: "3", count: 64))
        XCTAssertNotNil(beta.publishedAt)
        XCTAssertEqual(list[1].notes, "Self-update.")
    }

    func testNotesDropTheDownloadBlock() {
        let body = "Self-update.\r\n\r\n### Added\r\n\r\n- Thing\r\n\r\n### Download and install\r\n\r\n- [Download](https://example.com)"
        XCTAssertEqual(SelfUpdate.notes(body), "Self-update.\n\n### Added\n\n- Thing")
        XCTAssertEqual(SelfUpdate.notes("Just notes.\n"), "Just notes.")
    }

    func testNewestRespectsChannelAndSkips() throws {
        let list = try releases()
        XCTAssertEqual(SelfUpdate.newest(in: list, than: "0.1.0", includePrereleases: false)?.version, "0.2.0")
        XCTAssertEqual(SelfUpdate.newest(in: list, than: "0.1.0", includePrereleases: true)?.version, "0.3.0-beta.1")
        XCTAssertNil(SelfUpdate.newest(in: list, than: "0.2.0", includePrereleases: false))
        XCTAssertNil(SelfUpdate.newest(in: list, than: "0.1.0", includePrereleases: false, skipped: ["0.2.0"]))
        // A main-branch build ("0.1.0-abc1234") counts as 0.1.0.
        XCTAssertEqual(SelfUpdate.newest(in: list, than: "0.1.0-abc1234", includePrereleases: false)?.version, "0.2.0")
    }

    func testBetaTesterGetsTheFinalRelease() {
        let final = SelfUpdate.Release(version: "0.3.0", tag: "v0.3.0",
                                       asset: URL(string: "https://github.com/badamsz/Mac-Update-Manager/releases/download/v0.3.0/MacUpdateManager-0.3.0.zip")!)
        XCTAssertEqual(SelfUpdate.newest(in: [final], than: "0.3.0-beta.1", includePrereleases: false)?.version, "0.3.0")
    }

    func testCurrentVersionPrefersTheFullReleaseVersion() {
        XCTAssertEqual(SelfUpdate.currentVersion(info: ["CFBundleShortVersionString": "0.3.0", "MUMReleaseVersion": "0.3.0-beta.1"]), "0.3.0-beta.1")
        XCTAssertEqual(SelfUpdate.currentVersion(info: ["CFBundleShortVersionString": "0.3.0", "MUMReleaseVersion": "$(MUM_RELEASE_VERSION)"]), "0.3.0")
        XCTAssertEqual(SelfUpdate.currentVersion(info: ["CFBundleShortVersionString": "0.3.0"]), "0.3.0")
    }

    func testPlanIsAVerifiedZipDownload() throws {
        let release = try releases()[1]
        let app = InstalledApp.make("Mac Update Manager", version: "0.1.0", bundleID: SelfUpdate.bundleIdentifier)
        let plan = SelfUpdate.plan(release, for: app)
        guard case let .download(spec) = plan.method else { return XCTFail("expected a download") }
        XCTAssertEqual(spec.kind, .zip)
        XCTAssertEqual(spec.verification, .sha256)
        XCTAssertEqual(plan.targetVersion, "0.2.0")
        XCTAssertNil(plan.adoptCask)
        XCTAssertTrue(plan.replacesBundle)
    }

    func testCheckUsesTheAPIAndReportsRateLimits() async throws {
        let fetcher = StubFetcher()
        fetcher.on("https://api.github.com/repos/badamsz/Mac-Update-Manager/releases", .init(body: try Fixture.data("mum-releases.json")))
        let found = try await SelfUpdate.check(current: "0.1.0", includePrereleases: false, fetcher: fetcher, token: nil)
        XCTAssertEqual(found?.version, "0.2.0")
        XCTAssertNil(fetcher.requests.first?.value(forHTTPHeaderField: "Authorization"))

        let limited = StubFetcher()
        limited.on("https://api.github.com/", .init(status: 403, body: Data()))
        do {
            _ = try await SelfUpdate.check(current: "0.1.0", includePrereleases: false, fetcher: limited, token: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("rate limit"))
        }
    }

    func testRunningAppAndRelaunchArguments() {
        let app = InstalledApp.make("Mac Update Manager", version: "0.1.0")
        XCTAssertTrue(SelfUpdate.isRunningApp(app, runningPath: "/Applications/Mac Update Manager.app/"))
        XCTAssertFalse(SelfUpdate.isRunningApp(app, runningPath: "/Users/me/Downloads/Mac Update Manager.app"))
        XCTAssertFalse(SelfUpdate.isRunningApp(app, runningPath: nil))

        let args = RelaunchHelper.arguments(pid: 42, path: "/Applications/Mac Update Manager.app")
        XCTAssertEqual(args.suffix(2), ["42", "/Applications/Mac Update Manager.app"])
        XCTAssertFalse(args[1].contains("Mac Update Manager"), "the path is an argument, not part of the script")
    }
}
