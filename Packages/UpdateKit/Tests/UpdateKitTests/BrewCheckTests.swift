import XCTest
@testable import UpdateKit

/// iStat Menus 7.50.3 from Homebrew still reports 7.50 (2395): the update
/// went through, the app was trashed as a "stale copy", and the list kept
/// offering 7.50.3.
final class BrewCheckTests: XCTestCase {
    private let istat = InstalledApp.make("iStat Menus", version: "7.50", build: "2395", bundleID: "com.bjango.istatmenus")

    private func candidate(installed: String?) -> VersionCandidate {
        VersionCandidate(source: .homebrewCask, version: "7.50.3", matchStrength: .verified, identifier: "istat-menus",
                         installedCaskVersion: installed)
    }

    func testHomebrewsRecordDecides() {
        let resolver = Resolver()
        XCTAssertEqual(resolver.resolve(istat, candidates: [candidate(installed: "7.50.3")]).status, .upToDate,
                       "Homebrew has 7.50.3 and the app's 7.50 agrees")
        XCTAssertEqual(resolver.resolve(istat, candidates: [candidate(installed: "7.50.4")]).status, .upToDate)
        XCTAssertEqual(resolver.resolve(istat, candidates: [candidate(installed: "7.50.2")]).status, .updateAvailable)
        XCTAssertEqual(resolver.resolve(istat, candidates: [candidate(installed: nil)]).status, .updateAvailable,
                       "not installed with Homebrew: 7.50 vs 7.50.3 stands")
        let older = InstalledApp.make("iStat Menus", version: "7.40", bundleID: "com.bjango.istatmenus")
        XCTAssertEqual(resolver.resolve(older, candidates: [candidate(installed: "7.50.3")]).status, .updateAvailable,
                       "the app's own 7.40 contradicts Homebrew's record (replaced by hand)")
        XCTAssertTrue(Resolver.agrees(istat, with: "7.50.3"))
        XCTAssertFalse(Resolver.agrees(older, with: "7.50.3"))
    }

    func testUpdateCheckUsesHomebrewsVersionToo() {
        XCTAssertTrue(BrewCheck.updated(bundleUnchanged: true, caskBefore: "7.50", caskAfter: "7.50.3"), "the iStat case")
        XCTAssertTrue(BrewCheck.updated(bundleUnchanged: false, caskBefore: "1", caskAfter: "1"))
        XCTAssertFalse(BrewCheck.updated(bundleUnchanged: true, caskBefore: "7.50.3", caskAfter: "7.50.3"))
        XCTAssertFalse(BrewCheck.updated(bundleUnchanged: true, caskBefore: nil, caskAfter: nil))
    }

    func testNeverTrashesTheAppHomebrewInstalls() {
        XCTAssertFalse(BrewCheck.isStaleCopy(appFileName: "iStat Menus.app", caskApps: ["iStat Menus.app"]))
        XCTAssertFalse(BrewCheck.isStaleCopy(appFileName: "iStat Menus.app", caskApps: ["istat menus.app"]))
        XCTAssertFalse(BrewCheck.isStaleCopy(appFileName: "iStat Menus.app", caskApps: nil), "unknown: keep it")
        XCTAssertFalse(BrewCheck.isStaleCopy(appFileName: "iStat Menus.app", caskApps: []))
        XCTAssertTrue(BrewCheck.isStaleCopy(appFileName: "Foo 2.app", caskApps: ["Foo.app"]), "Homebrew installs another name")
    }

    func testReadsAppNamesFromBrewInfo() {
        let info = Data("""
        {"formulae": [], "casks": [{"token": "istat-menus", "artifacts": [
          {"uninstall": [{"quit": "com.bjango.istatmenus"}]},
          {"app": ["iStat Menus.app"]},
          {"zap": [{"trash": ["~/Library/Preferences/com.bjango.istatmenus.plist"]}]}
        ]}]}
        """.utf8)
        XCTAssertEqual(BrewCheck.appNames(fromInfo: info), ["iStat Menus.app"])
        let renamed = Data(#"{"casks": [{"artifacts": [{"app": ["Foo Beta.app", {"target": "Foo.app"}]}]}]}"#.utf8)
        XCTAssertEqual(BrewCheck.appNames(fromInfo: renamed), ["Foo.app"])
        XCTAssertNil(BrewCheck.appNames(fromInfo: Data("not json".utf8)))
    }

    func testReadsHomebrewsInstalledVersions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Caskroom-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for path in ["istat-menus/7.50.3", "istat-menus/7.50", "istat-menus/.metadata", "zoom/6.3.1.49183", "empty"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        XCTAssertEqual(InventoryScanner.installedCaskVersions(in: [root]), ["istat-menus": "7.50.3", "zoom": "6.3.1.49183"])
    }

    func testOldInventoryFilesStillLoad() throws {
        let old = Data(#"{"apps": [], "installedCaskTokens": ["zoom"]}"#.utf8)
        let inventory = try JSONDecoder().decode(Inventory.self, from: old)
        XCTAssertEqual(inventory.installedCaskTokens, ["zoom"])
        XCTAssertEqual(inventory.installedCaskVersions, [:])
    }
}
