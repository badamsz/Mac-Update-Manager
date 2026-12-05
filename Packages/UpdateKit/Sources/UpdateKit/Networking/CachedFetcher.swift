import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Downloads a URL and keeps the body on disk, revalidating with
/// `If-None-Match` / `If-Modified-Since`. An unchanged catalog then costs one
/// 304 instead of a 20 MB download.
public struct CachedFetcher: Sendable {
    public let fetcher: any HTTPFetching
    public let directory: URL
    /// Within this age the cached copy is used without asking the server.
    public let maxAge: TimeInterval

    public init(fetcher: any HTTPFetching, directory: URL, maxAge: TimeInterval = 15 * 60) {
        self.fetcher = fetcher
        self.directory = directory
        self.maxAge = maxAge
    }

    private struct Meta: Codable {
        var etag: String?
        var lastModified: String?
        var fetchedAt: Date
    }

    public enum Origin: Sendable, Equatable {
        case network, notModified, fresh, staleAfterError
    }

    public func data(from url: URL, name: String) async throws -> (Data, Origin) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let bodyURL = directory.appendingPathComponent(name)
        let metaURL = directory.appendingPathComponent(name + ".meta.json")

        let cached = try? Data(contentsOf: bodyURL)
        let meta = (try? Data(contentsOf: metaURL)).flatMap { try? JSONCoding.decoder().decode(Meta.self, from: $0) }

        if let cached, let meta, Date().timeIntervalSince(meta.fetchedAt) < maxAge {
            return (cached, .fresh)
        }

        var request = URLRequest(url: url)
        if cached != nil, let meta {
            if let etag = meta.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let modified = meta.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
        }

        do {
            let (data, response) = try await fetcher.send(request)
            if response.statusCode == 304, let cached, var meta {
                meta.fetchedAt = Date()
                Self.write(meta, to: metaURL)
                return (cached, .notModified)
            }
            guard (200..<300).contains(response.statusCode) else { throw HTTPError.status(response.statusCode, url) }
            let newMeta = Meta(
                etag: response.value(forHTTPHeaderField: "ETag"),
                lastModified: response.value(forHTTPHeaderField: "Last-Modified"),
                fetchedAt: Date()
            )
            try data.write(to: bodyURL, options: .atomic)
            Self.write(newMeta, to: metaURL)
            return (data, .network)
        } catch {
            Log.checks.error("\(url.host ?? url.absoluteString): \(error.localizedDescription)")
            // Offline or the server is down: an old catalog beats none.
            if let cached { return (cached, .staleAfterError) }
            throw error
        }
    }

    /// The cache's bookkeeping is best effort; a failed write only costs a
    /// full download next time.
    private static func write(_ meta: Meta, to url: URL) {
        do {
            try JSONCoding.encoder().encode(meta).write(to: url, options: .atomic)
        } catch {
            Log.storage.error("Couldn't write \(url.lastPathComponent): \(error)")
        }
    }
}
