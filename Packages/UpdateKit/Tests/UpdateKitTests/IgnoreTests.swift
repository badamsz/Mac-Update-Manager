import XCTest
@testable import UpdateKit

final class IgnoreTests: XCTestCase {
    private let app = InstalledApp.make("VLC", version: "3.0.23", bundleID: "org.videolan.vlc")

    private func candidates(_ version: String) -> [VersionCandidate] {
        [VersionCandidate(source: .homebrewCask, version: version, matchStrength: .verified, identifier: "vlc")]
    }

    private func checker(_ prefs: Preferences) -> UpdateChecker {
        UpdateChecker(providers: [], preferences: prefs)
    }

    func testSnoozeIgnoresUntilTheDate() {
        var prefs = Preferences()
        prefs[app].ignoredUntil = Date().addingTimeInterval(3600)
        XCTAssertEqual(checker(prefs).resolve(app, candidates: candidates("3.0.24")).status, .ignored)
        prefs[app].ignoredUntil = Date().addingTimeInterval(-3600)
        XCTAssertEqual(checker(prefs).resolve(app, candidates: candidates("3.0.24")).status, .updateAvailable)
    }

    func testSkippedVersionIsHiddenUntilANewerRelease() {
        var prefs = Preferences()
        prefs[app].skippedVersions = [VersionSkip(version: "3.0.24")]
        let skipped = checker(prefs).resolve(app, candidates: candidates("3.0.24"))
        XCTAssertEqual(skipped.status, .ignored)
        XCTAssertTrue(skipped.explanation.contains("skipped version 3.0.24"))
        XCTAssertFalse(prefs.prune(using: [skipped]), "same release: the skip stays")

        let newer = checker(prefs).resolve(app, candidates: candidates("3.0.25"))
        XCTAssertEqual(newer.status, .updateAvailable, "a newer release shows again")
        XCTAssertTrue(prefs.prune(using: [newer]))
        XCTAssertTrue(prefs[app].skippedVersions.isEmpty, "the old skip is cleaned up")
        XCTAssertTrue(prefs[app].isEmpty)
    }

    func testTimedSkipsAndSnoozesExpire() {
        var prefs = Preferences()
        let past = Date().addingTimeInterval(-60)
        prefs[app].skippedVersions = [VersionSkip(version: "3.0.24", until: past)]
        prefs[app].ignoredUntil = past
        XCTAssertEqual(checker(prefs).resolve(app, candidates: candidates("3.0.24")).status, .updateAvailable)
        let result = checker(prefs).resolve(app, candidates: candidates("3.0.24"))
        XCTAssertTrue(prefs.prune(using: [result]))
        XCTAssertNil(prefs[app].ignoredUntil)
        XCTAssertTrue(prefs[app].skippedVersions.isEmpty)
    }

    func testSkipMatchesVersionSpellings() {
        XCTAssertTrue(VersionSkip(version: "v2.0").matches("2.0.0"))
        XCTAssertFalse(VersionSkip(version: "2.0").matches("2.0.1"))
    }

    func testDurations() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(IgnoreDuration.parse("12h", from: now, calendar: utc), now.addingTimeInterval(12 * 3600))
        XCTAssertEqual(IgnoreDuration.parse("7d", from: now, calendar: utc), now.addingTimeInterval(7 * 86400))
        XCTAssertEqual(IgnoreDuration.parse("2w", from: now, calendar: utc), now.addingTimeInterval(14 * 86400))
        XCTAssertNotNil(IgnoreDuration.parse("1m", from: now, calendar: utc))
        XCTAssertNil(IgnoreDuration.parse("soon"))
        XCTAssertNil(IgnoreDuration.parse("0d"))
    }
}
