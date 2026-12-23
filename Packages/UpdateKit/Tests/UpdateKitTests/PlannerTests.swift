import XCTest
@testable import UpdateKit

final class PlannerTests: XCTestCase {
    private func result(_ app: InstalledApp, _ candidates: [VersionCandidate]) -> AppCheckResult {
        Resolver().resolve(app, candidates: candidates)
    }

    private let planner = UpdatePlanner(installedCasks: ["firefox"], homebrewAvailable: true)

    func testNothingToPlanWithoutAnUpdate() {
        let app = InstalledApp.make("Slack", version: "4.53.292")
        let r = result(app, [VersionCandidate(source: .homebrewCask, version: "4.53.292", matchStrength: .verified, identifier: "slack")])
        XCTAssertNil(planner.plan(r))
        let hint = result(InstalledApp.make("YubiKey Manager", version: "1.2.5"),
                          [VersionCandidate(source: .winget, version: "1.2.6", matchStrength: .hint)])
        XCTAssertNil(planner.plan(hint), "a guess is never installed")
    }

    func testHomebrewInstalledAppsUseBrew() {
        let app = InstalledApp.make("Firefox", version: "149.0", bundleID: "org.mozilla.firefox")
        let r = result(app, [VersionCandidate(source: .homebrewCask, version: "161.0.1", matchStrength: .verified, identifier: "firefox",
                                              downloadURL: URL(string: "https://example.com/Firefox.dmg"), sha256: "abc")])
        XCTAssertEqual(planner.plan(r)?.method, .homebrewCask(token: "firefox"))
        // Without brew on this Mac, download it instead.
        let noBrew = UpdatePlanner(installedCasks: ["firefox"], homebrewAvailable: false)
        guard case .download? = noBrew.plan(r)?.method else { return XCTFail("expected a download") }
    }

    func testSparkleSignatureBeatsOtherDownloadsAndAdoptsCask() throws {
        var app = InstalledApp.make("NetNewsWire", version: "7.2.1", build: "7224", bundleID: "com.ranchero.NetNewsWire-Evergreen",
                                    feed: "https://ranchero.com/downloads/netnewswire-release.xml")
        app.sparklePublicKey = "PUBKEY="
        let r = result(app, [
            VersionCandidate(source: .sparkle, version: "7.3.1", build: "7242", matchStrength: .embedded,
                             downloadURL: URL(string: "https://github.com/x/NetNewsWire7.3.1.zip"), edSignature: "SIG="),
            VersionCandidate(source: .homebrewCask, version: "7.3.1", matchStrength: .verified, identifier: "netnewswire",
                             downloadURL: URL(string: "https://github.com/x/NetNewsWire7.3.1.zip"), sha256: "abc"),
            VersionCandidate(source: .github, version: "7.3.1", matchStrength: .verified, identifier: "Ranchero-Software/NetNewsWire"),
        ])
        let plan = try XCTUnwrap(planner.plan(r))
        guard case let .download(spec) = plan.method else { return XCTFail("expected a download") }
        XCTAssertEqual(spec.source, .sparkle)
        XCTAssertEqual(spec.edSignature, "SIG=")
        XCTAssertEqual(spec.edPublicKey, "PUBKEY=")
        XCTAssertEqual(spec.kind, .zip)
        XCTAssertEqual(spec.verification, .sparkleSignature)
        XCTAssertEqual(spec.verification.description, "Sparkle signature")
        XCTAssertEqual(plan.adoptCask, "netnewswire")
    }

    func testInstallerPackagesAreNotAdopted() throws {
        let app = InstalledApp.make("zoom.us", version: "7.1.9", bundleID: "us.zoom.xos")
        let r = result(app, [VersionCandidate(source: .homebrewCask, version: "7.2.5.90525", matchStrength: .verified, identifier: "zoom",
                                              downloadURL: URL(string: "https://cdn.zoom.us/prod/7.2.5.90525/arm64/zoomusInstallerFull.pkg"),
                                              sha256: "abc")])
        let plan = try XCTUnwrap(planner.plan(r))
        XCTAssertNil(plan.adoptCask, "Installer finishes after we're done; nothing to adopt then")
    }

    /// Jump Desktop Connect: a disk image whose cask runs a hidden package.
    func testPackagesInsideDiskImagesAreNotAdopted() throws {
        let app = InstalledApp.make("Jump Desktop Connect", version: "10.17.20", bundleID: "com.p5sys.jump.connect")
        let r = result(app, [VersionCandidate(source: .homebrewCask, version: "10.17.26", matchStrength: .verified,
                                              identifier: "jump-desktop-connect",
                                              downloadURL: URL(string: "https://mirror.jumpdesktop.com/downloads/connect/JumpDesktopConnect-10.17.26.dmg"),
                                              sha256: "abc", packageNames: [".jdc.sparkle_guided.pkg"])])
        let plan = try XCTUnwrap(planner.plan(r))
        guard case let .download(spec) = plan.method else { return XCTFail("expected a download") }
        XCTAssertEqual(spec.kind, .dmg)
        XCTAssertEqual(spec.packageNames, [".jdc.sparkle_guided.pkg"])
        XCTAssertNil(plan.adoptCask)
        XCTAssertTrue(plan.method.summary.contains("opened in Installer"), plan.method.summary)
    }

    func testGitHubOnlyVersionResolvesAssetsLater() throws {
        let app = InstalledApp.make("balenaEtcher", version: "2.1.6", bundleID: "io.balena.etcher")
        let r = result(app, [
            VersionCandidate(source: .github, version: "2.1.10", matchStrength: .verified, identifier: "balena-io/etcher",
                             pageURL: URL(string: "https://github.com/balena-io/etcher/releases/tag/v2.1.10")),
            VersionCandidate(source: .homebrewCask, version: "2.1.9", matchStrength: .verified, identifier: "balenaetcher",
                             downloadURL: URL(string: "https://github.com/balena-io/etcher/releases/download/v2.1.9/x.dmg"), sha256: "abc"),
        ])
        let plan = try XCTUnwrap(planner.plan(r))
        XCTAssertEqual(plan.method, .githubRelease(repository: "balena-io/etcher", tag: "v2.1.10", version: "2.1.10"))
        XCTAssertNil(plan.adoptCask, "the cask is still on 2.1.9, so adopting would fail")
    }

    func testAppStoreAndVendorManagedApps() throws {
        let windowsApp = InstalledApp.make("Windows App", version: "11.4.4", bundleID: "com.microsoft.rdc.macos", appStore: true)
        let mas = result(windowsApp, [VersionCandidate(source: .appStore, version: "11.4.5", matchStrength: .embedded, identifier: "1295203466",
                                                        pageURL: URL(string: "https://apps.apple.com/app/id1295203466"))])
        XCTAssertEqual(planner.plan(mas)?.method, .appStore(trackID: "1295203466", page: URL(string: "https://apps.apple.com/app/id1295203466")))

        let outlook = InstalledApp.make("Microsoft Outlook", version: "16.100", bundleID: "com.microsoft.Outlook")
        let r = result(outlook, [VersionCandidate(source: .homebrewCask, version: "16.115", matchStrength: .verified, identifier: "microsoft-outlook",
                                                  downloadURL: URL(string: "https://example.com/o.pkg"))])
        let plan = try XCTUnwrap(planner.plan(r))
        guard case let .manual(_, reason) = plan.method else { return XCTFail("expected manual") }
        XCTAssertTrue(reason.contains("Microsoft AutoUpdate"))
        XCTAssertFalse(plan.method.isAutomatic)

        let code = InstalledApp.make("Code", version: "1.100", bundleID: "com.microsoft.VSCode")
        XCTAssertNil(UpdatePlanner.vendorManager(of: code), "VS Code updates itself, not through AutoUpdate")
    }

    func testNoDownloadMeansManual() throws {
        let app = InstalledApp.make("Thing", version: "1.0")
        let r = result(app, [VersionCandidate(source: .homebrewCask, version: "2.0", matchStrength: .verified, identifier: "thing",
                                              pageURL: URL(string: "https://thing.example"))])
        guard case let .manual(page, _)? = planner.plan(r)?.method else { return XCTFail("expected manual") }
        XCTAssertEqual(page?.absoluteString, "https://thing.example")
    }

    func testArchiveKinds() {
        XCTAssertEqual(ArchiveKind.guess("ProtonDrive-3.1.1.tar.xz"), .tarXZ)
        XCTAssertEqual(ArchiveKind.guess("Vivaldi.8.3.universal.tar.xz"), .tarXZ)
        XCTAssertEqual(ArchiveKind.guess("zoomusInstallerFull.pkg"), .pkg)
        XCTAssertEqual(ArchiveKind.guess("Bartender%207.zip"), .zip)
        XCTAssertNil(ArchiveKind.guess("rotation.php?file=HandBrake-1.11.2.dmg&update=true"), "query strings: decided by the bytes")
    }

    // MARK: GitHub assets

    private let html = """
    <ul>
    <li><a href="/balena-io/etcher/releases/download/v2.1.10/balenaEtcher-2.1.10-arm64.dmg" rel="nofollow">arm64 dmg</a></li>
    <li><a href="/balena-io/etcher/releases/download/v2.1.10/balenaEtcher-2.1.10-x64.dmg" rel="nofollow">x64 dmg</a></li>
    <li><a href="/balena-io/etcher/releases/download/v2.1.10/balenaEtcher-2.1.10.Setup.exe">exe</a></li>
    <li><a href="/balena-io/etcher/releases/download/v2.1.10/balenaEtcher-linux-x64-2.1.10.zip">linux</a></li>
    <li><a href="/balena-io/etcher/releases/download/v2.1.10/latest-mac.yml">yml</a></li>
    <li><a href="/balena-io/etcher/releases/download/v2.1.10/balenaEtcher-2.1.10-arm64.dmg">dup</a></li>
    <li><a href="/balena-io/etcher/archive/refs/tags/v2.1.10.zip">source</a></li>
    </ul>
    """

    func testAssetPicking() {
        let assets = GitHubAssets.parse(html: html, repository: "balena-io/etcher")
        XCTAssertEqual(assets.count, 5, "duplicates and source archives are left out")
        XCTAssertEqual(GitHubAssets.pick(assets, architecture: "arm64")?.lastPathComponent, "balenaEtcher-2.1.10-arm64.dmg")
        XCTAssertEqual(GitHubAssets.pick(assets, architecture: "x64")?.lastPathComponent, "balenaEtcher-2.1.10-x64.dmg")

        let universal = [URL(string: "https://github.com/a/b/releases/download/v1/App-1.0-universal.dmg")!,
                         URL(string: "https://github.com/a/b/releases/download/v1/App-1.0-win.zip")!]
        XCTAssertEqual(GitHubAssets.pick(universal, architecture: "arm64")?.lastPathComponent, "App-1.0-universal.dmg")
        let windowsOnly = [URL(string: "https://github.com/a/b/releases/download/v1/App-Setup.exe")!,
                           URL(string: "https://github.com/a/b/releases/download/v1/App-windows.zip")!]
        XCTAssertNil(GitHubAssets.pick(windowsOnly))
    }
}
