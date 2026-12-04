import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import UpdateKit

final class WingetAndFallbackTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mum-wg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A stand-in for winget-go that checks its arguments and prints a
    /// canned answer.
    private func fakeHelper(output: String, exitCode: Int = 0) throws -> URL {
        let url = root.appendingPathComponent("winget-go")
        let script = """
        #!/bin/sh
        [ "$1" = "lookup" ] || { echo "unexpected command $1" >&2; exit 3; }
        [ "$WINGET_GO_BACKEND" = "portable" ] || { echo "backend not portable" >&2; exit 4; }
        cat <<'JSON'
        \(output)
        JSON
        exit \(exitCode)
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    func testWingetMatchesAreHintsAndOnlyExactNames() async throws {
        let makemkv = InstalledApp.make("MakeMKV", version: "v1.18.4", bundleID: "com.makemkv.MakeMKV")
        let loose = InstalledApp.make("Loose", version: "1.0", bundleID: "com.example.loose")
        let helper = try fakeHelper(output: """
        {"results":[
          {"key":"\(makemkv.id)","matches":[{"source":"winget","id":"GuinpinSoft.MakeMKV","name":"MakeMKV","version":"1.18.5","matchedBy":"name","homepage":"https://www.makemkv.com/"}]},
          {"key":"\(loose.id)","matches":[{"source":"winget","id":"X.LooseThing","name":"Loose Thing","version":"9.0","matchedBy":"normalizedName"}]}
        ]}
        """)
        let report = await WingetProvider(helper: helper).check(Inventory(apps: [makemkv, loose]))
        let candidate = try XCTUnwrap(report.candidates[makemkv.id]?.first)
        XCTAssertEqual(candidate.source, .winget)
        XCTAssertEqual(candidate.matchStrength, .hint)
        XCTAssertEqual(candidate.identifier, "GuinpinSoft.MakeMKV")
        XCTAssertNil(report.candidates[loose.id], "normalized-name matches are too loose across platforms")
        XCTAssertTrue(report.issues.isEmpty, "\(report.issues)")

        // A hint alone is at most "possibly newer".
        let result = Resolver().resolve(makemkv, candidates: [candidate])
        XCTAssertEqual(result.status, .possiblyNewer)
    }

    func testWingetFailuresAreReportedNotFatal() async throws {
        let app = InstalledApp.make("X", version: "1.0")
        let broken = try fakeHelper(output: "not json", exitCode: 0)
        let report = await WingetProvider(helper: broken).check(Inventory(apps: [app]))
        XCTAssertTrue(report.candidates.isEmpty)
        XCTAssertEqual(report.issues.count, 1)

        let missing = await WingetProvider(helper: nil).check(Inventory(apps: [app]))
        XCTAssertEqual(missing.issues.first?.message, "The winget-go helper is not installed.")
    }

    func testFallbackProvidersOnlySeeUnmatchedApps() async throws {
        struct Recorder: UpdateProvider {
            let source = UpdateSource.winget
            let seen: @Sendable ([String]) -> Void
            func check(_ inventory: Inventory) async -> ProviderReport {
                seen(inventory.apps.map(\.name))
                return ProviderReport()
            }
        }
        struct Fixed: UpdateProvider {
            let source = UpdateSource.homebrewCask
            let candidates: [String: [VersionCandidate]]
            func check(_ inventory: Inventory) async -> ProviderReport { ProviderReport(candidates: candidates) }
        }
        final class Box: @unchecked Sendable { var names: [String] = [] }
        let box = Box()
        let known = InstalledApp.make("Known", version: "1.0")
        let stale = InstalledApp.make("Stale", version: "1.0")
        let guessed = InstalledApp.make("Guessed", version: "1.0")
        let unknown = InstalledApp.make("Unknown", version: "1.0")
        let safari = InstalledApp.make("Safari", version: "26", bundleID: "com.apple.Safari")
        let checker = UpdateChecker(
            providers: [Fixed(candidates: [
                known.id: [VersionCandidate(source: .homebrewCask, version: "1.0", matchStrength: .name)],
                guessed.id: [VersionCandidate(source: .github, version: "1.0", matchStrength: .hint)],
                stale.id: [VersionCandidate(source: .homebrewCask, version: "1.0", matchStrength: .verified, isStale: true)],
            ])],
            fallbackProviders: [Recorder(seen: { box.names = $0 })]
        )
        _ = await checker.check(Inventory(apps: [known, guessed, stale, unknown, safari]))
        XCTAssertEqual(box.names, ["Guessed", "Stale", "Unknown"])
    }

    func testElectronCustomProviderWithRepository() {
        let rancher = ElectronProvider.config(SimpleYAML("""
        owner: rancher-sandbox
        repo: rancher-desktop
        provider: custom
        upgradeServer: https://desktop.version.rancher.io/v1/checkupgrade
        """))
        XCTAssertEqual(rancher?.githubRepository, "rancher-sandbox/rancher-desktop")
        XCTAssertEqual(rancher?.isCustom, true)
        XCTAssertEqual(ElectronProvider.config(SimpleYAML("owner: a\nrepo: b\nprovider: github\n"))?.isCustom, false)
        XCTAssertNil(ElectronProvider.config(SimpleYAML("provider: keygen\naccount: x\n")))
    }

    func testElectronFeedsGetElectronBuildersUserAgent() async throws {
        let resources = root.appendingPathComponent("CyberBrick.app/Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try "provider: generic\nurl: https://public-cdn.example.com/cyberbrick\n".write(to: resources.appendingPathComponent("app-update.yml"), atomically: true, encoding: .utf8)
        let app = InstalledApp(path: root.appendingPathComponent("CyberBrick.app").path, name: "CyberBrick", fileName: "CyberBrick.app",
                               shortVersion: "0.7.0", hasElectronUpdater: true)
        let stub = StubFetcher()
        stub.on("https://public-cdn.example.com/cyberbrick/latest-mac.yml", .init(body: Data("version: 0.8.0\n".utf8)))
        let report = await ElectronProvider(fetcher: stub).check(Inventory(apps: [app]))
        XCTAssertEqual(report.candidates[app.id]?.first?.version, "0.8.0")
        XCTAssertEqual(stub.requests.first?.value(forHTTPHeaderField: "User-Agent"), "electron-builder")
    }

    func testCustomProvidersAreSkippedQuietly() async throws {
        let resources = root.appendingPathComponent("Rancher Desktop.app/Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try "owner: rancher-sandbox\nrepo: rancher-desktop\nprovider: custom\n".write(to: resources.appendingPathComponent("app-update.yml"), atomically: true, encoding: .utf8)
        let app = InstalledApp(path: root.appendingPathComponent("Rancher Desktop.app").path, name: "Rancher Desktop",
                               fileName: "Rancher Desktop.app", shortVersion: "1.25.0", hasElectronUpdater: true)
        let stub = StubFetcher()
        let report = await ElectronProvider(fetcher: stub).check(Inventory(apps: [app]))
        XCTAssertTrue(report.candidates.isEmpty)
        XCTAssertTrue(report.issues.isEmpty, "\(report.issues)")
        XCTAssertTrue(stub.requests.isEmpty, "no request to a feed that does not exist")
    }

    func testBrowserUserAgentRetryAfter403() async throws {
        let resources = root.appendingPathComponent("Strict.app/Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try "provider: generic\nurl: https://cdn.example.com/app\n".write(to: resources.appendingPathComponent("app-update.yml"), atomically: true, encoding: .utf8)
        let app = InstalledApp(path: root.appendingPathComponent("Strict.app").path, name: "Strict", fileName: "Strict.app",
                               shortVersion: "1.0", hasElectronUpdater: true)
        final class UAStub: HTTPFetching, @unchecked Sendable {
            var agents: [String] = []
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let ua = request.value(forHTTPHeaderField: "User-Agent") ?? ""
                agents.append(ua)
                let ok = ua.hasPrefix("Mozilla/")
                return (ok ? Data("version: 1.1\n".utf8) : Data(),
                        HTTPURLResponse(url: request.url!, statusCode: ok ? 200 : 403, httpVersion: nil, headerFields: nil)!)
            }
        }
        let stub = UAStub()
        let report = await ElectronProvider(fetcher: stub).check(Inventory(apps: [app]))
        XCTAssertEqual(report.candidates[app.id]?.first?.version, "1.1")
        XCTAssertEqual(stub.agents.count, 2)
        XCTAssertEqual(stub.agents.first, "electron-builder")
    }

    func testGitHubFallsBackToLatestWhenTheFeedHoldsOnlyBetas() async throws {
        let stub = StubFetcher()
        stub.on("https://github.com/thomasnordquist/MQTT-Explorer/releases.atom", .init(body: Data("""
        <feed xmlns="http://www.w3.org/2005/Atom"><entry><link rel="alternate" href="https://github.com/thomasnordquist/MQTT-Explorer/releases/tag/v0.4.0-beta.6"/></entry></feed>
        """.utf8)))
        stub.on("https://github.com/thomasnordquist/MQTT-Explorer/releases/latest", .init(
            body: Data(), finalURL: URL(string: "https://github.com/thomasnordquist/MQTT-Explorer/releases/tag/v0.3.5")))
        let cache = CachedFetcher(fetcher: stub, directory: root.appendingPathComponent("cache"), maxAge: 0)
        let app = InstalledApp.make("MQTT Explorer", version: "0.3.5")
        let hint = RepositoryHint(repository: "thomasnordquist/MQTT-Explorer", tagPrefix: nil, strength: .embedded, origin: "test")

        let report = await GitHubProvider(cache: cache, store: nil).check(hints: [(app, hint)])
        XCTAssertEqual(report.candidates[app.id]?.first?.version, "0.3.5")
        XCTAssertTrue(report.issues.isEmpty, "\(report.issues)")
        XCTAssertEqual(stub.requests.last?.httpMethod, "HEAD")
    }

    func testAgreementGrammar() {
        let app = InstalledApp.make("Bitwarden", version: "2026.11.0", appStore: true)
        let r = Resolver().resolve(app, candidates: [
            VersionCandidate(source: .appStore, version: "2026.11.0", matchStrength: .embedded),
            VersionCandidate(source: .electron, version: "2026.11.0", matchStrength: .embedded),
            VersionCandidate(source: .homebrewCask, version: "2026.11.0", matchStrength: .verified),
        ])
        XCTAssertTrue(r.explanation.hasSuffix("Electron updater and Homebrew cask agree."), r.explanation)
    }
}
