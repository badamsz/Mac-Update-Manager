import XCTest
@testable import UpdateKit

/// Cases from a real Mac (December 2026) that the first version got wrong.
final class RealWorldTests: XCTestCase {
    private let resolver = Resolver()

    private func catalog() throws -> HomebrewCaskCatalog {
        try HomebrewCaskCatalog(data: Fixture.data("casks.json"))
    }

    private func app(_ name: String, _ version: String?, build: String? = nil, id: String? = nil,
                     team: String? = nil, appStore: Bool = false, file: String? = nil) -> InstalledApp {
        var app = InstalledApp.make(name, version: version, build: build, bundleID: id, appStore: appStore)
        app.teamIdentifier = team
        if let file { app.fileName = file }
        return app
    }

    // MARK: Cask catalog

    func testRemovalPathsYieldBundleAndTeamIDs() throws {
        let catalog = try catalog()
        XCTAssertEqual(catalog.casks["quip"]?.relatedIdentifiers.contains("com.quip.Desktop"), true)
        XCTAssertEqual(catalog.casks["yoink"]?.teamIdentifiers, ["G78RJ6NLJU"])
        XCTAssertEqual(catalog.casks["speedify"]?.teamIdentifiers, ["42L9495X72"])
        XCTAssertEqual(catalog.casks["speedify"]?.relatedIdentifiers.contains("com.connectify.Speedify"), true)
        // Shared-file-list paths name the app, not Apple.
        XCTAssertFalse(catalog.casks.values.contains { $0.relatedIdentifiers.contains { $0.lowercased().hasPrefix("com.apple.") } })

        XCTAssertEqual(HomebrewCaskCatalog.identifier(inPath: "~/Library/Preferences/md.obsidian.plist"), "md.obsidian")
        XCTAssertEqual(HomebrewCaskCatalog.identifier(inPath: "~/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/md.obsidian.sfl*"), "md.obsidian")
        XCTAssertEqual(HomebrewCaskCatalog.identifier(inPath: "~/Library/Caches/org.inkscape.Inkscape*"), "org.inkscape.Inkscape")
        XCTAssertNil(HomebrewCaskCatalog.identifier(inPath: "~/Library/Application Support/Zoo Design Studio"))
        XCTAssertNil(HomebrewCaskCatalog.identifier(inPath: "~/Library/Group Containers/G78RJ6NLJU.group.at.EternalStorms.Yoink"))
        XCTAssertNil(HomebrewCaskCatalog.identifier(inPath: "/Users/Shared/.iStatMenus"))
    }

    func testHyphenBuilds() throws {
        let catalog = try catalog()
        XCTAssertEqual(catalog.casks["parallels"]?.shortVersion, "27.1.0")
        XCTAssertEqual(catalog.casks["parallels"]?.build, "58756")
        // "90.0-82050,vHbjDs9q4X": the hyphen build wins over the download hash.
        XCTAssertEqual(catalog.casks["sonos"]?.shortVersion, "90.0")
        XCTAssertEqual(catalog.casks["sonos"]?.build, "82050")
        XCTAssertNil(HomebrewCaskCatalog.Cask.splitHyphenBuild("150-105c"))
        XCTAssertNil(HomebrewCaskCatalog.Cask.splitHyphenBuild("1.2-beta"))
    }

    func testNameMatchFromAnotherVendorIsRejected() throws {
        let catalog = try catalog()
        let provider = HomebrewCaskProvider(catalog: catalog)
        // Quip.app by com.bzg is not Salesforce Quip (com.quip.Desktop).
        let quip = app("Quip", "1.7.2", id: "com.bzg.quip")
        XCTAssertNil(provider.match(quip, in: catalog, installed: []))
        // Same vendor, different TLD: still a candidate, by name only.
        let zoo = app("Zoo Design Studio", "1.1.4", id: "dev.zoo.modeling-app")
        XCTAssertEqual(provider.match(zoo, in: catalog, installed: [])?.1, .name)
    }

    func testRemovalPathIDsAndTeamsVerifyMatches() throws {
        let catalog = try catalog()
        let provider = HomebrewCaskProvider(catalog: catalog)
        // Bundle ID appears only in zap paths.
        let speedify = app("Speedify", "17.3.0", id: "com.connectify.Speedify")
        XCTAssertEqual(provider.match(speedify, in: catalog, installed: [])?.1, .verified)
        // Bundle ID not named, but the signing team is.
        let yoink = app("Yoink", "3.7.6", id: "at.EternalStorms.Yoink", team: "G78RJ6NLJU")
        XCTAssertEqual(provider.match(yoink, in: catalog, installed: [])?.1, .verified)
        // Wildcard quit ID ("io.balena.etcher.*").
        let etcher = app("balenaEtcher", "2.1.6", id: "io.balena.etcher")
        XCTAssertEqual(provider.match(etcher, in: catalog, installed: [])?.1, .verified)
    }

    // MARK: Resolver

    func testAppStoreInstallsAreDecidedByTheAppStore() {
        let speedify = app("Speedify", "17.3.0", build: "4049", id: "com.connectify.Speedify", appStore: true)
        let r = resolver.resolve(speedify, candidates: [
            VersionCandidate(source: .appStore, version: "17.3.0", matchStrength: .embedded),
            VersionCandidate(source: .homebrewCask, version: "17.3.0", build: "4125", matchStrength: .verified),
        ])
        XCTAssertEqual(r.status, .upToDate)
        XCTAssertTrue(r.explanation.contains("outside the App Store"), r.explanation)
        XCTAssertFalse(r.explanation.contains("agrees"), r.explanation)

        let delisted = resolver.resolve(app("Keynote", "14.5", id: "com.apple.iWork.Keynote", appStore: true), candidates: [])
        XCTAssertEqual(delisted.status, .unsupported)
        XCTAssertTrue(delisted.explanation.contains("no longer lists"))

        let elsewhere = resolver.resolve(app("Old", "1.0", id: "com.example.old", appStore: true), candidates: [
            VersionCandidate(source: .homebrewCask, version: "2.0", matchStrength: .verified),
        ])
        XCTAssertEqual(elsewhere.status, .unsupported)
    }

    func testSourceNumberedLikeTheBuild() {
        // Sonos: version 17.2, build 90.0.67171; Homebrew lists 90.0-82050.
        let sonos = app("Sonos", "17.2", build: "90.0.67171", id: "com.sonos.macController2")
        let newer = resolver.resolve(sonos, candidates: [
            VersionCandidate(source: .homebrewCask, version: "90.0", build: "82050", matchStrength: .verified),
        ])
        XCTAssertEqual(newer.status, .updateAvailable)
        XCTAssertTrue(newer.explanation.contains("build"), newer.explanation)
        let same = resolver.resolve(sonos, candidates: [
            VersionCandidate(source: .homebrewCask, version: "90.0", build: "67171", matchStrength: .verified),
        ])
        XCTAssertEqual(same.status, .upToDate)
    }

    func testBuildAppendedAsAComponent() {
        // AdGuard 2.20.4 build 2641; Homebrew lists 2.20.4.2641.
        let adguard = app("AdGuard", "2.20.4", build: "2641")
        XCTAssertEqual(resolver.resolve(adguard, candidates: [
            VersionCandidate(source: .homebrewCask, version: "2.20.4.2641", matchStrength: .verified),
        ]).status, .upToDate)
        // iStat Menus 7.50 build 2356; 7.50.3 is a real update.
        let istat = app("iStat Menus", "7.50", build: "2356")
        XCTAssertEqual(resolver.resolve(istat, candidates: [
            VersionCandidate(source: .homebrewCask, version: "7.50.3", matchStrength: .name),
        ]).status, .updateAvailable)
        // Parallels 27.1.0 build 58756; Homebrew 27.1.0-58756.
        let parallels = app("Parallels Desktop", "27.1.0", build: "58756")
        XCTAssertEqual(resolver.resolve(parallels, candidates: [
            VersionCandidate(source: .homebrewCask, version: "27.1.0", build: "58756", matchStrength: .verified),
        ]).status, .upToDate)
    }

    func testElectronAppsSayWhyTheyAreUnsupported() {
        var mqtt = app("MQTT Explorer", "0.3.5")
        mqtt.hasElectronUpdater = true
        XCTAssertTrue(resolver.resolve(mqtt, candidates: []).explanation.contains("electron-updater"))
    }

    // MARK: Sources and scanner

    func testUniversalPurchaseAppsAreFoundInSecondPass() async throws {
        let stub = StubFetcher()
        stub.when({ $0.contains("itunes.apple.com/lookup") && $0.contains("entity=desktopSoftware") },
                  .init(body: Data(#"{"resultCount":0,"results":[]}"#.utf8)))
        stub.when({ $0.contains("itunes.apple.com/lookup") && !$0.contains("entity=") },
                  .init(body: try Fixture.data("itunes-universal.json")))
        let keynote = app("Keynote Creator Studio", "16.0", id: "com.apple.Keynote", appStore: true)
        let phone = app("Phone Only", "1.0", id: "com.example.iphoneonly", appStore: true)

        let report = await AppStoreProvider(fetcher: stub, country: "us").check(Inventory(apps: [keynote, phone]))
        XCTAssertEqual(stub.requests.count, 2)
        XCTAssertEqual(report.candidates[keynote.id]?.first?.version, "16.0")
        XCTAssertNil(report.candidates[phone.id], "an iPhone-only listing must not count")
    }

    func testInvalidCountryFallsBackToUS() {
        XCTAssertEqual(AppStoreProvider(fetcher: StubFetcher(), country: "001").country, "us")
        XCTAssertEqual(AppStoreProvider(fetcher: StubFetcher(), country: "GB").country, "gb")
    }

    func testSparkleRequestsLookLikeSparkle() {
        let snagit = app("Snagit", "2027.0.1")
        XCTAssertEqual(SparkleProvider.headers(for: snagit)["User-Agent"], "Snagit/2027.0.1 Sparkle/2.7.0")
        XCTAssertEqual(SparkleProvider.headers(for: app("iStat Menus", "7.50"))["User-Agent"], "iStatMenus/7.50 Sparkle/2.7.0")
    }

    func testInvisibleCharactersAreStripped() {
        XCTAssertEqual(InventoryScanner.clean("\u{200E}WhatsApp "), "WhatsApp")
    }
}
