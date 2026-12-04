import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import UpdateKit

enum Fixture {
    static func data(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }
}

/// Serves canned responses by URL prefix and records requests.
final class StubFetcher: HTTPFetching, @unchecked Sendable {
    struct Response {
        var status: Int = 200
        var body: Data
        var headers: [String: String] = [:]
        /// The URL after redirects, when it differs from the request's.
        var finalURL: URL? = nil
    }

    private let lock = NSLock()
    private var routes: [(@Sendable (String) -> Bool, Response)] = []
    private(set) var requests: [URLRequest] = []

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    func on(_ prefix: String, _ response: Response) {
        locked { routes.append(({ $0.hasPrefix(prefix) }, response)) }
    }

    func when(_ matches: @escaping @Sendable (String) -> Bool, _ response: Response) {
        locked { routes.append((matches, response)) }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let match: Response? = locked {
            requests.append(request)
            let url = request.url!.absoluteString
            return routes.last { $0.0(url) }?.1
        }
        guard let match else { throw URLError(.cannotFindHost) }
        let response = HTTPURLResponse(url: match.finalURL ?? request.url!, statusCode: match.status, httpVersion: "HTTP/1.1", headerFields: match.headers)!
        return (match.body, response)
    }
}

extension InstalledApp {
    static func make(
        _ name: String,
        version: String?,
        build: String? = nil,
        bundleID: String? = nil,
        feed: String? = nil,
        appStore: Bool = false
    ) -> InstalledApp {
        InstalledApp(
            path: "/Applications/\(name).app",
            name: name,
            fileName: "\(name).app",
            bundleIdentifier: bundleID,
            shortVersion: version,
            buildVersion: build,
            sparkleFeedURL: feed.flatMap { URL(string: $0) },
            isAppStoreApp: appStore
        )
    }
}
