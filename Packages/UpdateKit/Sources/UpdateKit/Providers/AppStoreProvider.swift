import Foundation

/// Mac App Store apps, looked up by bundle ID with Apple's public lookup API.
///
/// Two passes: first restricted to Mac software, then, for bundle IDs not
/// found, unrestricted. The second pass finds universal-purchase and iPad
/// apps that run on the Mac (Keynote, TestFlight, Catalyst apps); Apple lists
/// those with kind "software", and only the ones whose supported devices
/// include a Mac are accepted.
public struct AppStoreProvider: UpdateProvider {
    public let source = UpdateSource.appStore
    public let fetcher: any HTTPFetching
    /// Two-letter storefront country; prices and availability differ per
    /// store, versions rarely do.
    public let country: String
    public let batchSize: Int

    public init(fetcher: any HTTPFetching, country: String? = nil, batchSize: Int = 50) {
        self.fetcher = fetcher
        // The API wants a two-letter store code; "001" (world) and other
        // region codes are rejected with HTTP 400.
        let code = (country ?? Locale.current.region?.identifier ?? "us").lowercased()
        self.country = code.count == 2 && code.allSatisfy(\.isLetter) ? code : "us"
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
            let supportedDevices: [String]?
        }
        let results: [Result]
    }

    public func check(_ inventory: Inventory) async -> ProviderReport {
        let apps = inventory.apps.filter { $0.isAppStoreApp && $0.bundleIdentifier != nil }
        var report = ProviderReport()
        guard !apps.isEmpty else { return report }

        let byBundleID = Dictionary(grouping: apps, by: { $0.bundleIdentifier! })
        var found = Set<String>()

        func run(_ ids: [String], macOnly: Bool) async {
            for start in stride(from: 0, to: ids.count, by: batchSize) {
                let batch = ids[start..<min(start + batchSize, ids.count)]
                var components = URLComponents(string: "https://itunes.apple.com/lookup")!
                components.queryItems = [
                    URLQueryItem(name: "bundleId", value: batch.joined(separator: ",")),
                    URLQueryItem(name: "country", value: country),
                ] + (macOnly ? [URLQueryItem(name: "entity", value: "desktopSoftware")] : [])
                do {
                    let data = try await fetcher.data(from: components.url!)
                    let response = try JSONDecoder().decode(LookupResponse.self, from: data)
                    for result in response.results {
                        guard let bundleID = result.bundleId, let version = result.version,
                              let matches = byBundleID[bundleID], !found.contains(bundleID),
                              Self.runsOnMac(result)
                        else { continue }
                        found.insert(bundleID)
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
        }

        await run(byBundleID.keys.sorted(), macOnly: true)
        let missing = byBundleID.keys.filter { !found.contains($0) }.sorted()
        if !missing.isEmpty { await run(missing, macOnly: false) }
        return report
    }

    static func runsOnMac(_ result: LookupResponse.Result) -> Bool {
        if result.kind == "mac-software" { return true }
        return result.supportedDevices?.contains { $0.hasPrefix("MacDesktop") } ?? false
    }
}
