import XCTest
@testable import UpdateKit

final class PhaseTwoTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mum-p2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// An app bundle with an electron-updater config.
    private func electronApp(_ name: String, version: String, id: String, updateYML: String) throws -> InstalledApp {
        let resources = root.appendingPathComponent("\(name).app/Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try updateYML.write(to: resources.appendingPathComponent("app-update.yml"), atomically: true, encoding: .utf8)
        return InstalledApp(path: root.appendingPathComponent("\(name).app").path, name: name, fileName: "\(name).app",
                            bundleIdentifier: id, shortVersion: version, hasElectronUpdater: true)
    }

    // MARK: YAML and Electron

    func testSimpleYAML() throws {
        let yaml = SimpleYAML(String(decoding: try Fixture.data("latest-mac.yml"), as: UTF8.self))
        XCTAssertEqual(yaml.values["version"], "8.37.0")
        XCTAssertEqual(yaml.values["releaseDate"], "2026-12-03T02:41:45.854Z")
        XCTAssertEqual(yaml.lists["files"]?.count, 3)
        XCTAssertEqual(yaml.lists["files"]?[1]["url"], "signal-desktop-mac-arm64-8.37.0.zip")
        XCTAssertEqual(yaml.lists["files"]?[1]["sha512"], "ARMSHA==")
        XCTAssertNil(yaml.values["minOSVersion"], "nested maps are not flattened")
    }

    func testElectronConfigs() {
        let github = ElectronProvider.config(SimpleYAML("owner: thomasnordquist\nrepo: MQTT-Explorer\nprovider: github\nupdaterCacheDirName: x\n"))
        XCTAssertEqual(github?.githubRepository, "thomasnordquist/MQTT-Explorer")
        XCTAssertEqual(github?.feedBase.absoluteString, "https://github.com/thomasnordquist/MQTT-Explorer/releases/latest/download/")
        let generic = ElectronProvider.config(SimpleYAML("provider: generic\nurl: 'https://updates.signal.org/desktop'\nchannel: latest\n"))
        XCTAssertEqual(generic?.feedBase.absoluteString, "https://updates.signal.org/desktop/")
        XCTAssertNil(ElectronProvider.config(SimpleYAML("provider: s3\nbucket: x\n")))
    }

    func testElectronPicksTheDownloadForThisMac() throws {
        let yaml = SimpleYAML(String(decoding: try Fixture.data("latest-mac.yml"), as: UTF8.self))
        XCTAssertEqual(ElectronProvider.pickFile(yaml, architecture: "arm64")?.url, "signal-desktop-mac-arm64-8.37.0.zip")
        XCTAssertEqual(ElectronProvider.pickFile(yaml, architecture: "x64")?.url, "signal-desktop-mac-x64-8.37.0.zip")
    }

    func testElectronProvider() async throws {
        let signal = try electronApp("Signal", version: "8.36.0", id: "org.whispersystems.signal-desktop",
                                     updateYML: "provider: generic\nurl: https://updates.signal.org/desktop\nchannel: latest\n")
        let stub = StubFetcher()
        stub.on("https://updates.signal.org/desktop/latest-mac.yml", .init(body: try Fixture.data("latest-mac.yml")))
        let report = await ElectronProvider(fetcher: stub, architecture: "arm64").check(Inventory(apps: [signal]))
        let candidate = try XCTUnwrap(report.candidates[signal.id]?.first)
        XCTAssertEqual(candidate.version, "8.37.0")
        XCTAssertEqual(candidate.matchStrength, .embedded)
        XCTAssertEqual(candidate.downloadURL?.absoluteString, "https://updates.signal.org/desktop/signal-desktop-mac-arm64-8.37.0.zip")
        XCTAssertEqual(candidate.sha512, "ARMSHA==")

        // Opting into beta reads beta-mac.yml.
        stub.on("https://updates.signal.org/desktop/beta-mac.yml", .init(body: Data("version: 8.38.0-beta.1\n".utf8)))
        let beta = await ElectronProvider(fetcher: stub, channels: ["org.whispersystems.signal-desktop": ["beta"]], architecture: "arm64")
            .check(Inventory(apps: [signal]))
        XCTAssertEqual(beta.candidates[signal.id]?.first?.version, "8.38.0-beta.1")
        XCTAssertEqual(beta.candidates[signal.id]?.first?.channel, "beta")
    }

    // MARK: GitHub

    func testReleaseFeed() throws {
        let feed = try GitHubReleaseFeed(data: Fixture.data("releases.atom"))
        XCTAssertEqual(feed.releases.map(\.tag), ["browser-v2026.12.0", "desktop-v2026.12.0-beta.1", "desktop-v2026.11.1", "cli-v2026.11.2", "nightly"])
        XCTAssertEqual(feed.releases[2].version, "2026.11.1")
        XCTAssertEqual(feed.releases[2].tagPrefix, "desktop-v")
        XCTAssertEqual(feed.newest(tagPrefix: "desktop-v")?.version, "2026.11.1")
        XCTAssertEqual(feed.newest(tagPrefix: "desktop-v", includePrereleases: true)?.version, "2026.12.0-beta.1")
        XCTAssertEqual(feed.newest(tagPrefix: "Desktop-V")?.tag, "desktop-v2026.11.1", "prefixes compare without case")
        // Without a prefix the newest of anything wins; "nightly" has no version.
        XCTAssertEqual(feed.newest()?.tag, "browser-v2026.12.0")
    }

    func testRepositoryHintParsing() {
        let download = RepositoryHint.parse(URL(string: "https://github.com/bitwarden/clients/releases/download/desktop-v2026.11.0/Bitwarden-2026.11.0-universal.dmg"))
        XCTAssertEqual(download?.repository, "bitwarden/clients")
        XCTAssertEqual(download?.tagPrefix, "desktop-v")
        XCTAssertEqual(RepositoryHint.parse(URL(string: "https://github.com/rustdesk/rustdesk/releases/download/1.5.3/x.dmg"))?.tagPrefix, "")
        XCTAssertEqual(RepositoryHint.parse(URL(string: "https://github.com/storytold/craft-launcher"))?.repository, "storytold/craft-launcher")
        XCTAssertNil(RepositoryHint.parse(URL(string: "https://github.com/sponsors/someone")))
        XCTAssertNil(RepositoryHint.parse(URL(string: "https://someone.github.io/app")))
        XCTAssertNil(RepositoryHint.parse(URL(string: "https://example.com/a/b")))
    }

    func testGitHubProviderUsesTheCasksTagPrefix() async throws {
        let cask = HomebrewCaskCatalog.Cask(
            token: "bitwarden", names: ["Bitwarden"], version: "2026.11.0",
            url: URL(string: "https://github.com/bitwarden/clients/releases/download/desktop-v2026.11.0/Bitwarden-2026.11.0-universal.dmg"),
            autoUpdates: true, deprecated: false, disabled: false,
            appNames: ["Bitwarden.app"], bundleIdentifiers: ["com.bitwarden.desktop"])
        let store = CaskCatalogStore(catalog: HomebrewCaskCatalog(casks: [cask]))
        let stub = StubFetcher()
        stub.on("https://github.com/bitwarden/clients/releases.atom", .init(body: try Fixture.data("releases.atom")))
        let cache = CachedFetcher(fetcher: stub, directory: root.appendingPathComponent("cache"), maxAge: 0)
        let app = InstalledApp.make("Bitwarden", version: "2026.11.0", bundleID: "com.bitwarden.desktop")

        let report = await GitHubProvider(cache: cache, store: store).check(Inventory(apps: [app]))
        let candidate = try XCTUnwrap(report.candidates[app.id]?.first)
        XCTAssertEqual(candidate.version, "2026.11.1", "browser and cli releases are another product")
        XCTAssertEqual(candidate.identifier, "bitwarden/clients")
        XCTAssertEqual(candidate.matchStrength, .verified)
        XCTAssertEqual(candidate.pageURL?.absoluteString, "https://github.com/bitwarden/clients/releases/tag/desktop-v2026.11.1")
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testGitHubProviderFollowsMappingsAndElectronConfig() async throws {
        let stub = StubFetcher()
        stub.on("https://github.com/thomasnordquist/MQTT-Explorer/releases.atom", .init(body: Data("""
        <feed xmlns="http://www.w3.org/2005/Atom"><entry><link rel="alternate" href="https://github.com/thomasnordquist/MQTT-Explorer/releases/tag/v0.4.0-beta.6"/></entry>
        <entry><link rel="alternate" href="https://github.com/thomasnordquist/MQTT-Explorer/releases/tag/v0.3.5"/></entry></feed>
        """.utf8)))
        stub.on("https://github.com/someone/moolticute/releases.atom", .init(body: Data("""
        <feed xmlns="http://www.w3.org/2005/Atom"><entry><link rel="alternate" href="https://github.com/someone/moolticute/releases/tag/v1.04.0"/></entry></feed>
        """.utf8)))
        let cache = CachedFetcher(fetcher: stub, directory: root.appendingPathComponent("cache"), maxAge: 0)
        let mqtt = try electronApp("MQTT Explorer", version: "0.3.5", id: "de.t7n.apps.mqtt-explorer",
                                   updateYML: "owner: thomasnordquist\nrepo: MQTT-Explorer\nprovider: github\n")
        let moolticute = InstalledApp.make("Moolticute", version: "1.03.0", bundleID: "com.mooltipass.moolticute")
        var prefs = Preferences()
        var p = AppPreference()
        p.githubRepository = "someone/moolticute"
        prefs[moolticute] = p

        let report = await GitHubProvider(cache: cache, store: nil, preferences: prefs).check(Inventory(apps: [mqtt, moolticute]))
        XCTAssertEqual(report.candidates[mqtt.id]?.first?.version, "0.3.5", "the beta is skipped")
        XCTAssertEqual(report.candidates[mqtt.id]?.first?.matchStrength, .embedded)
        XCTAssertEqual(report.candidates[moolticute.id]?.first?.version, "1.04.0")
        XCTAssertEqual(report.candidates[moolticute.id]?.first?.matchStrength, .verified)
    }

    func testMacUpdateManagerRecognizesItself() async throws {
        let stub = StubFetcher()
        stub.on("https://github.com/badamsz/Mac-Update-Manager/releases.atom", .init(body: Data("""
        <feed xmlns="http://www.w3.org/2005/Atom"><entry><link rel="alternate" href="https://github.com/badamsz/Mac-Update-Manager/releases/tag/v0.1.2"/></entry>
        <entry><link rel="alternate" href="https://github.com/badamsz/Mac-Update-Manager/releases/tag/v0.1.1"/></entry></feed>
        """.utf8)))
        let cache = CachedFetcher(fetcher: stub, directory: root.appendingPathComponent("cache"), maxAge: 0)
        let me = InstalledApp.make("Mac Update Manager", version: "0.1.1", bundleID: SelfUpdate.bundleIdentifier)
        let report = await GitHubProvider(cache: cache, store: nil).check(Inventory(apps: [me]))
        XCTAssertEqual(report.candidates[me.id]?.first?.version, "0.1.2")
        XCTAssertEqual(report.candidates[me.id]?.first?.matchStrength, .verified)
    }

    // MARK: Preferences

    func testPreferencesRoundTripAndTolerateMissingKeys() throws {
        let url = root.appendingPathComponent("prefs/preferences.json")
        var prefs = Preferences()
        let app = InstalledApp.make("Firefox", version: "160", bundleID: "org.mozilla.firefox")
        var p = AppPreference()
        p.channels = ["beta"]
        p.rejectedMatches = ["homebrewCask:firefox"]
        prefs[app] = p
        try prefs.save(to: url)
        let loaded = try Preferences.load(from: url)
        XCTAssertEqual(loaded[app], p)
        XCTAssertEqual(loaded.channels, ["org.mozilla.firefox": ["beta"]])

        try Data(#"{"apps":{"com.x":{"ignored":true}}}"#.utf8).write(to: url)
        XCTAssertEqual(try Preferences.load(from: url).apps["com.x"]?.ignored, true)
        XCTAssertTrue(try Preferences.load(from: root.appendingPathComponent("missing.json")).apps.isEmpty)

        // Clearing every field removes the entry.
        prefs[app] = AppPreference()
        XCTAssertTrue(prefs.apps.isEmpty)
    }

    func testCheckerAppliesPreferences() {
        let quip = InstalledApp.make("Quip", version: "1.7.2", bundleID: "com.bzg.quip")
        let etcher = InstalledApp.make("balenaEtcher", version: "2.1.6", bundleID: "io.balena.etcher")
        let zoom = InstalledApp.make("zoom.us", version: "7.1.9", bundleID: "us.zoom.xos")
        let wrong = VersionCandidate(source: .homebrewCask, version: "9.59.0", matchStrength: .name, identifier: "quip")
        let nameOnly = VersionCandidate(source: .homebrewCask, version: "2.1.9", matchStrength: .name, identifier: "balenaetcher")
        let update = VersionCandidate(source: .homebrewCask, version: "7.2.5", matchStrength: .verified, identifier: "zoom")

        var prefs = Preferences()
        var p = AppPreference(); p.rejectedMatches = [wrong.matchKey]; prefs[quip] = p
        p = AppPreference(); p.confirmedMatches = [nameOnly.matchKey]; prefs[etcher] = p
        p = AppPreference(); p.ignored = true; prefs[zoom] = p
        let checker = UpdateChecker(providers: [], preferences: prefs)

        XCTAssertEqual(checker.resolve(quip, candidates: [wrong]).status, .unsupported)
        let confirmed = checker.resolve(etcher, candidates: [nameOnly])
        XCTAssertEqual(confirmed.confidence, .high)
        XCTAssertFalse(confirmed.needsReview)
        XCTAssertTrue(Resolver().resolve(etcher, candidates: [nameOnly]).needsReview)
        XCTAssertEqual(checker.resolve(zoom, candidates: [update]).status, .ignored)
    }
}
