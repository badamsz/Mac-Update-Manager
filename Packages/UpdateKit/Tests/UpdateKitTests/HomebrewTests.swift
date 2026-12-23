import XCTest
@testable import UpdateKit

final class HomebrewTests: XCTestCase {
    private func catalog() throws -> HomebrewCaskCatalog {
        try HomebrewCaskCatalog(data: Fixture.data("casks.json"))
    }

    func testParsesInstallerPackageNames() throws {
        let cask = try XCTUnwrap(HomebrewCaskCatalog.parse([
            "token": "jump-desktop-connect", "version": "10.17.26",
            "artifacts": [["pkg": [".jdc.sparkle_guided.pkg"]],
                          ["uninstall": [["pkgutil": "com.p5sys.jump.connect", "signal": ["QUIT", "com.p5sys.jump.connect"]]]]],
        ]))
        XCTAssertEqual(cask.packageNames, [".jdc.sparkle_guided.pkg"])
        XCTAssertTrue(cask.appNames.isEmpty)
        XCTAssertEqual(cask.bundleIdentifiers, ["com.p5sys.jump.connect"])
    }

    func testParsesAppNamesBundleIDsAndVersions() throws {
        let catalog = try catalog()
        XCTAssertEqual(catalog.count, 21)

        let firefox = try XCTUnwrap(catalog.casks["firefox"])
        XCTAssertEqual(firefox.appNames, ["Firefox.app"])
        XCTAssertEqual(firefox.bundleIdentifiers, ["org.mozilla.firefox"])
        XCTAssertTrue(firefox.autoUpdates)

        let arc = try XCTUnwrap(catalog.casks["arc"])
        XCTAssertEqual(arc.shortVersion, "1.176.1")
        XCTAssertEqual(arc.build, "92241")

        // "chrome-mac/Chromium.app" installs as Chromium.app.
        XCTAssertEqual(catalog.casks["chromium"]?.appNames, ["Chromium.app"])
        XCTAssertEqual(catalog.casks["chromium"]?.version, "latest")

        // launchctl labels are not bundle IDs of the app.
        XCTAssertEqual(catalog.casks["visual-studio-code"]?.bundleIdentifiers, ["com.microsoft.VSCode"])

        XCTAssertEqual(Set(catalog.casks(forAppNamed: "firefox.app").map(\.token)), ["firefox", "firefox@beta"])
        XCTAssertEqual(catalog.casks(forBundleID: "com.googlecode.iterm2").map(\.token).sorted(), ["iterm2", "iterm2@beta"])
    }

    func testMatchingPrefersStableUnlessOptedIn() throws {
        let catalog = try catalog()
        let iterm = InstalledApp.make("iTerm", version: "3.7.8", bundleID: "com.googlecode.iterm2")

        let stable = HomebrewCaskProvider(catalog: catalog)
        let match = try XCTUnwrap(stable.match(iterm, in: catalog, installed: []))
        XCTAssertEqual(match.0.token, "iterm2")
        XCTAssertEqual(match.1, .verified)

        let beta = HomebrewCaskProvider(catalog: catalog, channels: ["com.googlecode.iterm2": ["beta"]])
        XCTAssertEqual(beta.match(iterm, in: catalog, installed: [])?.0.token, "iterm2@beta")
    }

    func testInstalledCaskWinsAndCountsAsVerified() throws {
        let catalog = try catalog()
        let provider = HomebrewCaskProvider(catalog: catalog)
        // Name only, no bundle ID: an app-name match...
        let firefox = InstalledApp.make("Firefox", version: "160.0")
        XCTAssertEqual(provider.match(firefox, in: catalog, installed: [])?.1, .name)
        // ...unless Homebrew installed that cask; then the installed variant wins.
        let installed = provider.match(firefox, in: catalog, installed: ["firefox@beta"])
        XCTAssertEqual(installed?.0.token, "firefox@beta")
        XCTAssertEqual(installed?.1, .verified)
    }

    func testProviderSkipsAppleAppsAndUnknownApps() async throws {
        let provider = HomebrewCaskProvider(catalog: try catalog())
        let apps = [
            InstalledApp.make("Slack", version: "4.50.1", bundleID: "com.tinyspeck.slackmacgap"),
            InstalledApp.make("Safari", version: "26.1", bundleID: "com.apple.Safari"),
            InstalledApp.make("Homemade", version: "1.0", bundleID: "com.example.homemade"),
        ]
        let report = await provider.check(Inventory(apps: apps))
        XCTAssertEqual(report.candidates.count, 1)
        let slack = try XCTUnwrap(report.candidates[apps[0].id]?.first)
        XCTAssertEqual(slack.version, "4.53.292")
        XCTAssertEqual(slack.identifier, "slack")
        XCTAssertTrue(slack.selfUpdating)
        XCTAssertNotNil(slack.sha256)
    }

    func testFormulaeParsing() throws {
        let tools = try HomebrewFormulae.parse(Fixture.data("brew-info.json"))
        XCTAssertEqual(tools.map(\.name), ["git", "jq", "python@3.13"])
        let jq = tools[1]
        XCTAssertEqual(jq.installedVersion, "1.7.1")
        XCTAssertEqual(jq.latestVersion, "1.8.1")
        XCTAssertTrue(jq.isOutdated)
        XCTAssertFalse(tools[0].isOutdated)
        // A revision bump: same upstream version, new bottle.
        XCTAssertEqual(tools[2].latestVersion, "3.13.9_1")
        XCTAssertTrue(tools[2].isPinned)
    }
}

final class FormulaNameTests: XCTestCase {
    func testFormulaNames() {
        for ok in ["git", "node@22", "gcc", "libxml2", "user/tap/tool", "c++filt", "pkg-config", "python@3.13"] {
            XCTAssertTrue(Homebrew.isValidName(ok), ok)
        }
        for bad in ["", "--force", "a b", "x;rm", "$(id)", "naïve"] {
            XCTAssertFalse(Homebrew.isValidName(bad), bad)
        }
    }
}

final class SuccessorCaskTests: XCTestCase {
    /// RealVNC Viewer 7 (com.realvnc.vncviewer) was replaced by RealVNC
    /// Connect; the realvnc-connect-viewer cask only mentions the old app's
    /// preferences in its zap list.
    func testReplacementAppIsAHintNotAnUpdate() async throws {
        let catalog = try HomebrewCaskCatalog(data: try Fixture.data("realvnc-connect-viewer.json"))
        let viewer = InstalledApp.make("VNC Viewer", version: "7.15.1", bundleID: "com.realvnc.vncviewer")
        let report = await HomebrewCaskProvider(catalog: catalog).check(Inventory(apps: [viewer]))
        let candidate = try XCTUnwrap(report.candidates[viewer.id]?.first)
        XCTAssertEqual(candidate.matchStrength, .hint)
        XCTAssertEqual(candidate.replacement, "RealVNC Connect Viewer")

        let result = Resolver().resolve(viewer, candidates: [candidate])
        XCTAssertEqual(result.status, .possiblyNewer)
        XCTAssertTrue(result.explanation.hasPrefix("RealVNC Connect Viewer replaces this app"))
        var prefs = Preferences()
        prefs[viewer].confirmedMatches = [candidate.matchKey]
        XCTAssertNotEqual(UpdateChecker(providers: [], preferences: prefs).resolve(viewer, candidates: [candidate]).status, .updateAvailable,
                          "confirming doesn't turn a replacement into an update")
        let plan = UpdatePlanner(installedCasks: [], homebrewAvailable: true).plan(result)
        XCTAssertFalse(plan?.method.isAutomatic ?? false, "never installed over the old app")

        let cask = try XCTUnwrap(catalog.cask(token: "realvnc-connect-viewer"))
        XCTAssertFalse(cask.isSuccessor(of: "com.realvnc.rvncconnect", fileName: "RealVNC Connect.app"), "the new app itself matches normally")
    }
}
