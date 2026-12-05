import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import UpdateKit

final class GitHubTokenTests: XCTestCase {
    func testEnvironmentComesFirst() {
        XCTAssertEqual(GitHubToken.current(environment: ["MUM_GITHUB_TOKEN": " abc \n", "GITHUB_TOKEN": "def"]), "abc")
        XCTAssertEqual(GitHubToken.current(environment: ["GITHUB_TOKEN": "def"]), "def")
    }

    func testTokenOnlyGoesToTheAPI() {
        var api = URLRequest(url: URL(string: "https://api.github.com/repos/a/b/releases/latest")!)
        GitHubToken.authorize(&api, token: "secret")
        XCTAssertEqual(api.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        var web = URLRequest(url: URL(string: "https://github.com/a/b/releases.atom")!)
        GitHubToken.authorize(&web, token: "secret")
        XCTAssertNil(web.value(forHTTPHeaderField: "Authorization"))
        var download = URLRequest(url: URL(string: "https://objects.githubusercontent.com/x")!)
        GitHubToken.authorize(&download, token: "secret")
        XCTAssertNil(download.value(forHTTPHeaderField: "Authorization"))
    }

    func testAPIAssetsCarryDigests() async throws {
        let json = #"""
        {"tag_name":"v2.1.10","assets":[
          {"name":"balenaEtcher-2.1.10-arm64.dmg","browser_download_url":"https://github.com/balena-io/etcher/releases/download/v2.1.10/balenaEtcher-2.1.10-arm64.dmg","digest":"sha256:44baa43cc425e6e236a7e6fc405fe9562e4955ddedc6e6f27e22d6e5905759fe"},
          {"name":"balenaEtcher-Setup-2.1.10.exe","browser_download_url":"https://github.com/balena-io/etcher/releases/download/v2.1.10/balenaEtcher-Setup-2.1.10.exe","digest":null}
        ]}
        """#
        let stub = StubFetcher()
        stub.on("https://api.github.com/repos/balena-io/etcher/releases/tags/v2.1.10", .init(body: Data(json.utf8)))
        let assets = try await GitHubAssets(fetcher: stub, token: "t").release(repository: "balena-io/etcher", tag: "v2.1.10")
        XCTAssertEqual(assets.count, 2)
        let mac = try XCTUnwrap(GitHubAssets.pick(assets.map(\.url), architecture: "arm64"))
        XCTAssertEqual(assets.first { $0.url == mac }?.sha256, "44baa43cc425e6e236a7e6fc405fe9562e4955ddedc6e6f27e22d6e5905759fe")
        XCTAssertNil(assets[1].sha256)
    }

    func testLatestReleaseUsesTheAPIWithAToken() async throws {
        let stub = StubFetcher()
        stub.on("https://api.github.com/repos/rustdesk/rustdesk/releases/latest",
                .init(body: Data(#"{"tag_name":"1.5.3","html_url":"https://github.com/rustdesk/rustdesk/releases/tag/1.5.3"}"#.utf8)))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = GitHubProvider(cache: CachedFetcher(fetcher: stub, directory: root, maxAge: 0), store: nil, token: "t")
        let release = await provider.latestRelease("rustdesk/rustdesk", tagPrefix: nil)
        XCTAssertEqual(release?.version, "1.5.3")
    }

    func testVerifyReportsARejectedToken() async {
        let stub = StubFetcher()
        stub.on("https://api.github.com/rate_limit", .init(status: 401, body: Data("{}".utf8)))
        do {
            _ = try await GitHubToken.verify("bad", fetcher: stub)
            XCTFail("expected a rejection")
        } catch {
            XCTAssertEqual(error.localizedDescription, "GitHub didn't accept this token.")
        }
    }

    func testVerifyReadsTheLimitAndLogin() async throws {
        let stub = StubFetcher()
        stub.on("https://api.github.com/rate_limit", .init(body: Data(#"{"resources":{"core":{"limit":5000,"remaining":4990}}}"#.utf8)))
        stub.on("https://api.github.com/user", .init(body: Data(#"{"login":"badamsz"}"#.utf8)))
        let status = try await GitHubToken.verify("good", fetcher: stub)
        XCTAssertEqual(status, GitHubToken.Status(login: "badamsz", limit: 5000, remaining: 4990))
    }
}
