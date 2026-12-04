import XCTest
@testable import UpdateKit

final class InventoryAndCheckerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mum-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func makeApp(_ relativePath: String, plist: [String: Any], receipt: Bool = false, electron: Bool = false) throws -> URL {
        let app = root.appendingPathComponent(relativePath, isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        if receipt {
            let dir = contents.appendingPathComponent("_MASReceipt", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("r".utf8).write(to: dir.appendingPathComponent("receipt"))
        }
        if electron {
            let dir = contents.appendingPathComponent("Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("provider: github\n".utf8).write(to: dir.appendingPathComponent("app-update.yml"))
        }
        return app
    }

    private func scanner() -> InventoryScanner {
        InventoryScanner(searchRoots: [root], caskroomRoots: [root.appendingPathComponent("Caskroom")], readsTeamIdentifiers: false)
    }

    func testScannerReadsBundles() throws {
        try makeApp("Example.app", plist: [
            "CFBundleIdentifier": "com.example.app",
            "CFBundleName": "Example",
            "CFBundleDisplayName": "Example Pro",
            "CFBundleShortVersionString": "2.2.0",
            "CFBundleVersion": "2200",
            "SUFeedURL": "https://example.com/appcast.xml",
            "LSMinimumSystemVersion": "13.0",
        ])
        try makeApp("Notes.app", plist: ["CFBundleIdentifier": "com.example.notes", "CFBundleShortVersionString": "5.4"], receipt: true)
        try makeApp("Vendor Suite/Vendor Tool.app", plist: ["CFBundleIdentifier": "com.vendor.tool", "CFBundleShortVersionString": "1.0"], electron: true)
        // Not an app: no Info.plist.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Broken.app/Contents"), withIntermediateDirectories: true)
        // Brew-installed casks.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Caskroom/firefox/161.0.1"), withIntermediateDirectories: true)

        let inventory = scanner().scan()
        XCTAssertEqual(inventory.apps.map(\.name), ["Example Pro", "Notes", "Vendor Tool"])
        XCTAssertEqual(inventory.installedCaskTokens, ["firefox"])

        let example = inventory.apps[0]
        XCTAssertEqual(example.fileName, "Example.app")
        XCTAssertEqual(example.bundleIdentifier, "com.example.app")
        XCTAssertEqual(example.shortVersion, "2.2.0")
        XCTAssertEqual(example.buildVersion, "2200")
        XCTAssertEqual(example.sparkleFeedURL?.absoluteString, "https://example.com/appcast.xml")
        XCTAssertEqual(example.minimumSystemVersion, "13.0")
        XCTAssertFalse(example.isAppStoreApp)

        XCTAssertTrue(inventory.apps[1].isAppStoreApp)
        XCTAssertTrue(inventory.apps[2].hasElectronUpdater)
        XCTAssertTrue(inventory.apps[2].path.hasSuffix("Vendor Suite/Vendor Tool.app"))
    }

    func testAppStoreProviderBatchesLookups() async throws {
        let stub = StubFetcher()
        stub.on("https://itunes.apple.com/lookup", .init(body: try Fixture.data("itunes-lookup.json")))
        let notes = InstalledApp.make("Notes", version: "5.3", bundleID: "com.example.notes", appStore: true)
        let timer = InstalledApp.make("Timer", version: "1.0", bundleID: "com.example.timer", appStore: true)
        let direct = InstalledApp.make("Direct", version: "1.0", bundleID: "com.example.direct")

        let report = await AppStoreProvider(fetcher: stub, country: "US").check(Inventory(apps: [notes, timer, direct]))
        XCTAssertEqual(stub.requests.count, 1)
        let query = stub.requests[0].url!.query ?? ""
        XCTAssertTrue(query.contains("com.example.notes,com.example.timer"))
        XCTAssertTrue(query.contains("country=us"))
        XCTAssertFalse(query.contains("direct"))

        let candidate = try XCTUnwrap(report.candidates[notes.id]?.first)
        XCTAssertEqual(candidate.version, "5.4")
        XCTAssertEqual(candidate.identifier, "123456")
        XCTAssertEqual(candidate.matchStrength, .embedded)
        XCTAssertNil(report.candidates[direct.id])
    }

    func testCachedFetcherRevalidates() async throws {
        let stub = StubFetcher()
        let url = URL(string: "https://example.com/catalog.json")!
        stub.on(url.absoluteString, .init(body: Data("v1".utf8), headers: ["ETag": "\"abc\""]))
        let cache = CachedFetcher(fetcher: stub, directory: root.appendingPathComponent("cache"), maxAge: 0)

        let (first, origin1) = try await cache.data(from: url, name: "catalog.json")
        XCTAssertEqual(String(decoding: first, as: UTF8.self), "v1")
        XCTAssertEqual(origin1, .network)

        stub.on(url.absoluteString, .init(status: 304, body: Data()))
        let (second, origin2) = try await cache.data(from: url, name: "catalog.json")
        XCTAssertEqual(String(decoding: second, as: UTF8.self), "v1")
        XCTAssertEqual(origin2, .notModified)
        XCTAssertEqual(stub.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"abc\"")

        stub.on(url.absoluteString, .init(status: 503, body: Data()))
        let (third, origin3) = try await cache.data(from: url, name: "catalog.json")
        XCTAssertEqual(String(decoding: third, as: UTF8.self), "v1")
        XCTAssertEqual(origin3, .staleAfterError)
    }

    func testCheckerMergesAllSources() async throws {
        try makeApp("Example.app", plist: [
            "CFBundleIdentifier": "com.example.app",
            "CFBundleShortVersionString": "2.2.0",
            "CFBundleVersion": "2200",
            "SUFeedURL": "https://example.com/appcast.xml",
        ])
        try makeApp("Slack.app", plist: ["CFBundleIdentifier": "com.tinyspeck.slackmacgap", "CFBundleShortVersionString": "4.53.292"])
        try makeApp("Notes.app", plist: ["CFBundleIdentifier": "com.example.notes", "CFBundleShortVersionString": "5.3"], receipt: true)
        try makeApp("Homemade.app", plist: ["CFBundleIdentifier": "com.example.homemade", "CFBundleShortVersionString": "0.1"])

        let stub = StubFetcher()
        stub.on("https://example.com/appcast.xml", .init(body: try Fixture.data("appcast.xml")))
        stub.on("https://itunes.apple.com/lookup", .init(body: try Fixture.data("itunes-lookup.json")))
        let checker = UpdateChecker(providers: [
            AppStoreProvider(fetcher: stub, country: "us"),
            SparkleProvider(fetcher: stub, systemVersion: "26.1"),
            HomebrewCaskProvider(catalog: try HomebrewCaskCatalog(data: Fixture.data("casks.json"))),
        ])

        let run = await checker.check(scanner().scan())
        let byName = Dictionary(uniqueKeysWithValues: run.results.map { ($0.app.name, $0) })
        XCTAssertEqual(byName["Example"]?.status, .updateAvailable)
        XCTAssertEqual(byName["Example"]?.availableVersion, "2.2.1")
        XCTAssertEqual(byName["Slack"]?.status, .upToDate)
        XCTAssertEqual(byName["Notes"]?.status, .updateAvailable)
        XCTAssertEqual(byName["Notes"]?.best?.source, .appStore)
        XCTAssertEqual(byName["Homemade"]?.status, .unsupported)
        XCTAssertEqual(run.count(.updateAvailable), 2)
        XCTAssertTrue(run.issues.isEmpty, "\(run.issues)")
    }
}

extension InventoryAndCheckerTests {
    func testScannerSkipsGeneratedLaunchers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mum-shims-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, id) in [("7-Zip File Manager", "com.codeweavers.CrossOverHelper.ABC.DEF"), ("Gmail", "com.google.Chrome.app.xyz"), ("Real", "com.example.real")] {
            let contents = dir.appendingPathComponent("\(name).app/Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleShortVersionString": "1.0"], format: .xml, options: 0)
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
        }
        let scanner = InventoryScanner(searchRoots: [dir], caskroomRoots: [], readsTeamIdentifiers: false)
        XCTAssertEqual(scanner.scan().apps.map(\.name), ["Real"])
        var keepAll = scanner
        keepAll.skipsAppShims = false
        XCTAssertEqual(keepAll.scan().apps.count, 3)
    }
}
