import XCTest
@testable import UpdateKit

final class BackgroundTests: XCTestCase {
    private func date(_ hour: Int, _ minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: hour, minute: minute))!
    }

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func testQuietHoursAcrossMidnight() {
        let quiet = QuietHours(startMinute: 22 * 60, endMinute: 7 * 60)
        XCTAssertTrue(quiet.contains(date(23, 30), calendar: utc))
        XCTAssertTrue(quiet.contains(date(6, 59), calendar: utc))
        XCTAssertFalse(quiet.contains(date(7, 0), calendar: utc))
        XCTAssertFalse(quiet.contains(date(12, 0), calendar: utc))
        let day = QuietHours(startMinute: 9 * 60, endMinute: 17 * 60)
        XCTAssertTrue(day.contains(date(12, 0), calendar: utc))
        XCTAssertFalse(day.contains(date(18, 0), calendar: utc))
        XCTAssertFalse(QuietHours(startMinute: 0, endMinute: 0).contains(date(0, 0), calendar: utc))
    }

    private func update(_ name: String, _ installed: String, _ available: String) -> AppCheckResult {
        Resolver().resolve(InstalledApp.make(name, version: installed, bundleID: "com.example.\(name.lowercased())"),
                           candidates: [VersionCandidate(source: .homebrewCask, version: available, matchStrength: .verified,
                                                         identifier: name.lowercased())])
    }

    func testNotifiesEachVersionOnceAndSkipsMutedApps() throws {
        let vlc = update("VLC", "3.0.23", "3.0.24")
        let zoom = update("Zoom", "7.1", "7.2")
        let same = update("Slack", "4.5", "4.5")
        var prefs = Preferences()
        prefs[zoom.app].muted = true

        let first = NotificationPlanner.newUpdates(in: [vlc, zoom, same], preferences: prefs, alreadyNotified: [])
        XCTAssertEqual(first.map(\.app.name), ["VLC"])
        let notice = try XCTUnwrap(NotificationPlanner.notice(for: first))
        XCTAssertEqual(notice.title, "1 app update available")
        XCTAssertEqual(notice.body, "VLC 3.0.24")

        let again = NotificationPlanner.newUpdates(in: [vlc], preferences: prefs, alreadyNotified: Set(notice.keys))
        XCTAssertTrue(again.isEmpty, "the same version isn't announced twice")
        XCTAssertNil(NotificationPlanner.notice(for: []))
    }

    func testNoticeGroupsAppsAndFormulae() throws {
        let apps = (1...5).map { update("App\($0)", "1.0", "2.0") }
        let formula = CLIToolResult(name: "git", installedVersion: "2.50", latestVersion: "2.51", isOutdated: true, isPinned: false)
        let notice = try XCTUnwrap(NotificationPlanner.notice(for: apps, formulae: [formula]))
        XCTAssertEqual(notice.title, "5 app updates and 1 Homebrew formula available")
        XCTAssertTrue(notice.body.hasSuffix("and 2 more"))
    }

    func testAutoInstallOnlyOptedInUnattendedUpdates() {
        let planner = UpdatePlanner(installedCasks: ["vlc"], homebrewAvailable: true)
        let vlc = update("VLC", "3.0.23", "3.0.24")
        let zoom = Resolver().resolve(InstalledApp.make("Zoom", version: "7.1", bundleID: "us.zoom.xos"), candidates: [
            VersionCandidate(source: .homebrewCask, version: "7.2", matchStrength: .verified, identifier: "zoom",
                             downloadURL: URL(string: "https://cdn.zoom.us/zoomusInstallerFull.pkg"), sha256: "abc"),
        ])
        var prefs = Preferences()
        XCTAssertTrue(AutoInstallPolicy.plans(for: [vlc, zoom], planner: planner, preferences: prefs).isEmpty, "nothing without opt-in")
        prefs[vlc.app].autoInstall = true
        prefs[zoom.app].autoInstall = true
        let plans = AutoInstallPolicy.plans(for: [vlc, zoom], planner: planner, preferences: prefs)
        XCTAssertEqual(plans.map(\.app.name), ["VLC"], "installer packages need a person")
    }

    func testParsesSoftwareUpdateList() {
        let output = """
        Software Update Tool

        Finding available software
        Software Update found the following new or updated software:
        * Label: macOS Tahoe 26.2-25C56
        \tTitle: macOS Tahoe 26.2, Version: 26.2, Size: 7351603KiB, Recommended: YES, Action: restart,
        * Label: Command Line Tools for Xcode-27.2
        \tTitle: Command Line Tools for Xcode, Version: 27.2, Size: 912345KiB, Recommended: YES,
        """
        let updates = MacOSUpdate.parse(output)
        XCTAssertEqual(updates.count, 2)
        XCTAssertEqual(updates[0].title, "macOS Tahoe 26.2")
        XCTAssertEqual(updates[0].version, "26.2")
        XCTAssertTrue(updates[0].needsRestart)
        XCTAssertFalse(updates[1].needsRestart)
        XCTAssertTrue(updates[0].recommended)
        XCTAssertTrue(MacOSUpdate.parse("Software Update Tool\n\nFinding available software\nNo new software available.\n").isEmpty)
    }

    func testOldPreferencesStillLoad() throws {
        let json = #"{"apps":{"org.videolan.vlc":{"ignored":false}}}"#
        let prefs = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
        XCTAssertFalse(prefs.apps["org.videolan.vlc"]!.muted)
        XCTAssertFalse(prefs.apps["org.videolan.vlc"]!.autoInstall)
    }
}
