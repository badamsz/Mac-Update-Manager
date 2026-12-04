import Foundation

/// Mac App Store apps, looked up by bundle ID with Apple's public lookup API.
public struct AppStoreProvider: UpdateProvider {
    public let source = UpdateSource.appStore
    public let fetcher: any HTTPFetching
    /// Two-letter storefront country; prices and availability differ per
    /// store, versions rarely do.
    public let country: String
    public let batchSize: Int

    public init(fetcher: any HTTPFetching, country: String? = nil, batchSize: Int = 50) {
        self.fetcher = fetcher
        self.country = (country ?? Locale.current.region?.identifier ?? "us").lowercased()
        self.batchSize = batchSize
    }

    struct LookupResponse: Decodable {
        struct Result: Decodable {
            let bundleId: String?
            let version: String?
            let trackId: Int?
            let trackViewUrl: String?
            let releaseNotes: String?
            let kind: String?
        }
        let results: [Result]
    }

    public func check(_ inventory: Inventory) async -> ProviderReport {
        let apps = inventory.apps.filter { $0.isAppStoreApp && $0.bundleIdentifier != nil }
        var report = ProviderReport()
        guard !apps.isEmpty else { return report }

        let byBundleID = Dictionary(grouping: apps, by: { $0.bundleIdentifier! })
        let ids = byBundleID.keys.sorted()

        for start in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = ids[start..<min(start + batchSize, ids.count)]
            var components = URLComponents(string: "https://itunes.apple.com/lookup")!
            components.queryItems = [
                URLQueryItem(name: "bundleId", value: batch.joined(separator: ",")),
                URLQueryItem(name: "country", value: country),
                URLQueryItem(name: "entity", value: "desktopSoftware"),
            ]
            do {
                let data = try await fetcher.data(from: components.url!)
                let response = try JSONDecoder().decode(LookupResponse.self, from: data)
                for result in response.results {
                    guard let bundleID = result.bundleId, let version = result.version,
                          let matches = byBundleID[bundleID] else { continue }
                    if let kind = result.kind, kind != "mac-software" { continue }
                    let candidate = VersionCandidate(
                        source: .appStore,
                        version: version,
                        matchStrength: .embedded,
                        identifier: result.trackId.map(String.init),
                        pageURL: result.trackViewUrl.flatMap { URL(string: $0) },
                        releaseNotes: result.releaseNotes
                    )
                    for app in matches { report.add(candidate, for: app) }
                }
            } catch {
                report.issues.append(SourceIssue(source: .appStore, message: error.localizedDescription))
            }
        }
        return report
    }
}
