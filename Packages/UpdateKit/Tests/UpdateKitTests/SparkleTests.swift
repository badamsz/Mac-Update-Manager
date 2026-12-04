import XCTest
@testable import UpdateKit

final class SparkleTests: XCTestCase {
    func testParsesItemsAndIgnoresDeltas() throws {
        let appcast = try SparkleAppcast(data: Fixture.data("appcast.xml"))
        XCTAssertEqual(appcast.items.count, 4)
        let stable = appcast.items[1]
        XCTAssertEqual(stable.version, "2210")
        XCTAssertEqual(stable.shortVersion, "2.2.1")
        XCTAssertEqual(stable.downloadURL?.absoluteString, "https://example.com/Example-2.2.1.zip")
        XCTAssertEqual(stable.edSignature, "abc==")
        XCTAssertEqual(stable.releaseNotesURL?.absoluteString, "https://example.com/notes/2.2.1.html")
        XCTAssertEqual(stable.descriptionHTML, "<p>Fixes.</p>")
        // Attributes on the enclosure are read too.
        XCTAssertEqual(appcast.items[3].version, "2200")
        XCTAssertEqual(appcast.items[3].shortVersion, "2.2.0")
    }

    func testNewestItemHonoursChannelsAndSystemVersion() throws {
        let appcast = try SparkleAppcast(data: Fixture.data("appcast.xml"))
        // 3.0 needs macOS 30, the beta needs the beta channel.
        XCTAssertEqual(appcast.newestItem(systemVersion: "26.1")?.shortVersion, "2.2.1")
        XCTAssertEqual(appcast.newestItem(channels: ["beta"], systemVersion: "26.1")?.shortVersion, "2.3.0b1")
        XCTAssertEqual(appcast.newestItem(systemVersion: "30.0")?.shortVersion, "3.0")
        // 2.2.1 needs macOS 13.
        XCTAssertEqual(appcast.newestItem(systemVersion: "12.7")?.shortVersion, "2.2.0")
    }

    func testProviderReportsNewestStableRelease() async throws {
        let stub = StubFetcher()
        stub.on("https://example.com/appcast.xml", .init(body: try Fixture.data("appcast.xml")))
        let app = InstalledApp.make("Example", version: "2.2.0", build: "2200", bundleID: "com.example.app", feed: "https://example.com/appcast.xml")
        let other = InstalledApp.make("Broken", version: "1.0", feed: "https://broken.example.net/feed.xml")
        let provider = SparkleProvider(fetcher: stub, systemVersion: "26.1")

        let report = await provider.check(Inventory(apps: [app, other]))
        let candidate = try XCTUnwrap(report.candidates[app.id]?.first)
        XCTAssertEqual(candidate.version, "2.2.1")
        XCTAssertEqual(candidate.build, "2210")
        XCTAssertEqual(candidate.matchStrength, .embedded)
        XCTAssertNil(report.candidates[other.id])
        XCTAssertEqual(report.issues.map(\.appID), [other.id])
    }

    func testProviderFollowsOptInChannel() async throws {
        let stub = StubFetcher()
        stub.on("https://example.com/appcast.xml", .init(body: try Fixture.data("appcast.xml")))
        let app = InstalledApp.make("Example", version: "2.2.1", build: "2210", bundleID: "com.example.app", feed: "https://example.com/appcast.xml")
        let provider = SparkleProvider(fetcher: stub, systemVersion: "26.1", channels: ["com.example.app": ["beta"]])

        let report = await provider.check(Inventory(apps: [app]))
        XCTAssertEqual(report.candidates[app.id]?.first?.version, "2.3.0b1")
        XCTAssertEqual(report.candidates[app.id]?.first?.channel, "beta")
    }
}
