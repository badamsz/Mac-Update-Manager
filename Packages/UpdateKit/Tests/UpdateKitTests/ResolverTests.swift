import XCTest
@testable import UpdateKit

final class ResolverTests: XCTestCase {
    let resolver = Resolver()

    private func candidate(_ source: UpdateSource, _ version: String, build: String? = nil, _ strength: MatchStrength) -> VersionCandidate {
        VersionCandidate(source: source, version: version, build: build, matchStrength: strength)
    }

    func testUnsupportedAndSystem() {
        let custom = resolver.resolve(.make("Homemade", version: "1.0", bundleID: "com.example.x"), candidates: [])
        XCTAssertEqual(custom.status, .unsupported)
        let safari = resolver.resolve(.make("Safari", version: "26.1", bundleID: "com.apple.Safari"), candidates: [])
        XCTAssertEqual(safari.status, .system)
    }

    func testUpdateAvailableFromTrustedSource() {
        let app = InstalledApp.make("Slack", version: "4.50.1", bundleID: "com.tinyspeck.slackmacgap")
        let r = resolver.resolve(app, candidates: [candidate(.homebrewCask, "4.53.292", .verified)])
        XCTAssertEqual(r.status, .updateAvailable)
        XCTAssertEqual(r.confidence, .high)
        XCTAssertEqual(r.availableVersion, "4.53.292")
    }

    func testVendorFeedOutranksCatalog() {
        // Homebrew already lists a newer version than the vendor's own feed
        // offers this Mac; the vendor feed decides.
        let app = InstalledApp.make("Example", version: "2.2.1", build: "2210", feed: "https://example.com/a.xml")
        let r = resolver.resolve(app, candidates: [
            candidate(.homebrewCask, "2.3.0", .name),
            candidate(.sparkle, "2.2.1", build: "2210", .embedded),
        ])
        XCTAssertEqual(r.best?.source, .sparkle)
        XCTAssertEqual(r.status, .upToDate)
        XCTAssertEqual(r.candidates.first?.source, .sparkle)
    }

    func testSparkleComparesBuilds() {
        // Same short version, newer build: Sparkle would offer it.
        let app = InstalledApp.make("Example", version: "2.2", build: "2201")
        let r = resolver.resolve(app, candidates: [candidate(.sparkle, "2.2", build: "2205", .embedded)])
        XCTAssertEqual(r.status, .updateAvailable)
    }

    func testCaskBuildAfterCommaBreaksTies() {
        let app = InstalledApp.make("Arc", version: "1.176.1", build: "92200")
        let newer = resolver.resolve(app, candidates: [candidate(.homebrewCask, "1.176.1", build: "92241", .verified)])
        XCTAssertEqual(newer.status, .updateAvailable)
        let same = resolver.resolve(app, candidates: [candidate(.homebrewCask, "1.176.1", build: "a1b2c3", .verified)])
        XCTAssertEqual(same.status, .upToDate)
    }

    func testAgreementRaisesConfidence() {
        let app = InstalledApp.make("Firefox", version: "160.0")
        let alone = resolver.resolve(app, candidates: [candidate(.homebrewCask, "161.0.1", .name)])
        XCTAssertEqual(alone.confidence, .medium)
        let agreed = resolver.resolve(app, candidates: [
            candidate(.homebrewCask, "161.0.1", .name),
            candidate(.winget, "161.0.1", .hint),
        ])
        XCTAssertEqual(agreed.confidence, .high)
        XCTAssertTrue(agreed.explanation.contains("winget"))
    }

    func testVerifiedDissentLowersConfidence() {
        let app = InstalledApp.make("Notes", version: "5.4", bundleID: "com.example.notes", feed: "https://example.com/a.xml")
        let r = resolver.resolve(app, candidates: [
            candidate(.sparkle, "5.5", .embedded),
            candidate(.homebrewCask, "5.4", .verified),
        ])
        XCTAssertEqual(r.status, .updateAvailable)
        XCTAssertEqual(r.confidence, .medium)
    }

    func testNameGuessOnlyIsPossiblyNewer() {
        let app = InstalledApp.make("Zoom", version: "6.4.0")
        let r = resolver.resolve(app, candidates: [candidate(.winget, "6.5.0", .hint)])
        XCTAssertEqual(r.status, .possiblyNewer)
        XCTAssertEqual(r.confidence, .low)
    }

    func testInstalledNewerThanSourceIsUpToDate() {
        let app = InstalledApp.make("Firefox", version: "162.0")
        let r = resolver.resolve(app, candidates: [candidate(.homebrewCask, "161.0.1", .name)])
        XCTAssertEqual(r.status, .upToDate)
        XCTAssertTrue(r.explanation.contains("newer than"))
    }

    func testUncomparableVersions() {
        let app = InstalledApp.make("Chromium", version: "140.0.1")
        let r = resolver.resolve(app, candidates: [candidate(.homebrewCask, "latest", .name)])
        XCTAssertEqual(r.status, .unknown)
        let noVersion = resolver.resolve(.make("Odd", version: nil), candidates: [candidate(.homebrewCask, "1.0", .name)])
        XCTAssertEqual(noVersion.status, .unknown)
    }

    func testPrereleaseIsNewerThanOlderRelease() {
        let app = InstalledApp.make("Firefox", version: "161.0.1")
        let r = resolver.resolve(app, candidates: [candidate(.homebrewCask, "162.0b5", .verified)])
        XCTAssertEqual(r.status, .updateAvailable)
    }
}
