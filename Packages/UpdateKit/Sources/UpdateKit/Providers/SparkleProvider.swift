import Foundation

/// Apps that name a Sparkle feed (SUFeedURL) in their Info.plist.
public struct SparkleProvider: UpdateProvider {
    public let source = UpdateSource.sparkle
    public let fetcher: any HTTPFetching
    public let systemVersion: String
    /// Opt-in channels per app (bundle ID -> channel names). Apps not listed
    /// get the stable channel only.
    public let channels: [String: Set<String>]
    public let maxConcurrentRequests: Int

    public init(
        fetcher: any HTTPFetching,
        systemVersion: String = SystemVersion.current,
        channels: [String: Set<String>] = [:],
        maxConcurrentRequests: Int = 8
    ) {
        self.fetcher = fetcher
        self.systemVersion = systemVersion
        self.channels = channels
        self.maxConcurrentRequests = maxConcurrentRequests
    }

    public func check(_ inventory: Inventory) async -> ProviderReport {
        let apps = inventory.apps.filter { $0.sparkleFeedURL != nil }
        var report = ProviderReport()

        await withTaskGroup(of: (InstalledApp, Result<VersionCandidate?, Error>).self) { group in
            var iterator = apps.makeIterator()
            func addNext() {
                guard let app = iterator.next() else { return }
                group.addTask { (app, await self.lookup(app)) }
            }
            for _ in 0..<maxConcurrentRequests { addNext() }
            while let (app, result) = await group.next() {
                switch result {
                case let .success(candidate?):
                    report.add(candidate, for: app)
                case .success(nil):
                    report.issues.append(SourceIssue(source: .sparkle, message: "Feed lists no release for this Mac", appID: app.id))
                case let .failure(error):
                    report.issues.append(SourceIssue(source: .sparkle, message: error.localizedDescription, appID: app.id))
                }
                addNext()
            }
        }
        return report
    }

    private func lookup(_ app: InstalledApp) async -> Result<VersionCandidate?, Error> {
        guard let feed = app.sparkleFeedURL else { return .success(nil) }
        do {
            let data = try await fetcher.data(from: feed)
            let appcast = try SparkleAppcast(data: data)
            let allowed = app.bundleIdentifier.flatMap { channels[$0] } ?? []
            guard let item = appcast.newestItem(channels: allowed, systemVersion: systemVersion),
                  let display = item.displayVersion
            else { return .success(nil) }
            return .success(VersionCandidate(
                source: .sparkle,
                version: display,
                build: item.version,
                matchStrength: .embedded,
                identifier: feed.absoluteString,
                downloadURL: item.isInformational ? nil : item.downloadURL,
                pageURL: item.link,
                releaseNotesURL: item.releaseNotesURL,
                releaseNotes: item.descriptionHTML,
                channel: item.channel
            ))
        } catch {
            return .failure(error)
        }
    }
}
