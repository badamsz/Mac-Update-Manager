import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum HTTPError: Error, LocalizedError, Sendable {
    case status(Int, URL)
    case notHTTP(URL)

    public var errorDescription: String? {
        switch self {
        case let .status(code, url): "HTTP \(code) from \(url.host ?? url.absoluteString)"
        case let .notHTTP(url): "No HTTP response from \(url.absoluteString)"
        }
    }
}

/// Fetches data over HTTP. A protocol so tests can serve fixtures.
public protocol HTTPFetching: Sendable {
    /// Returns the body and response for any status code; callers decide
    /// what counts as success.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

extension HTTPFetching {
    /// GET that fails unless the status is 2xx.
    public func data(from url: URL, headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let (data, response) = try await send(request)
        guard (200..<300).contains(response.statusCode) else { throw HTTPError.status(response.statusCode, url) }
        return data
    }
}

public struct URLSessionFetcher: HTTPFetching {
    public static let userAgent = "MacUpdateManager/0.1 (+https://github.com/badamsz/Mac-Update-Manager)"

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
            // Conditional requests are handled by CachedFetcher.
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config)
        }
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url ?? URL(fileURLWithPath: "/")
        return try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let http = response as? HTTPURLResponse {
                    continuation.resume(returning: (data ?? Data(), http))
                } else {
                    continuation.resume(throwing: HTTPError.notHTTP(url))
                }
            }
            task.resume()
        }
    }
}
