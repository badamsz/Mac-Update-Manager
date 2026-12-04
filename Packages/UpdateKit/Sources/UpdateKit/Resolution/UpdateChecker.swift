import Foundation

/// The result of one full check.
public struct CheckRun: Sendable, Codable {
    public var results: [AppCheckResult]
    public var issues: [SourceIssue]
    public var checkedAt: Date

    public init(results: [AppCheckResult], issues: [SourceIssue], checkedAt: Date = Date()) {
        self.results = results
        self.issues = issues
        self.checkedAt = checkedAt
    }

    public func count(_ status: UpdateStatus) -> Int {
        results.filter { $0.status == status }.count
    }
}

/// Runs every provider at once and resolves each app.
public struct UpdateChecker: Sendable {
    public var providers: [any UpdateProvider]
    public var resolver: Resolver

    public init(providers: [any UpdateProvider], resolver: Resolver = Resolver()) {
        self.providers = providers
        self.resolver = resolver
    }

    /// The providers of Phase 1: App Store, Sparkle, Homebrew casks.
    public static func standard(
        cacheDirectory: URL = UpdateChecker.defaultCacheDirectory,
        fetcher: any HTTPFetching = URLSessionFetcher(),
        channels: [String: Set<String>] = [:]
    ) -> UpdateChecker {
        let cache = CachedFetcher(fetcher: fetcher, directory: cacheDirectory)
        return UpdateChecker(providers: [
            AppStoreProvider(fetcher: fetcher),
            SparkleProvider(fetcher: fetcher, channels: channels),
            HomebrewCaskProvider(cache: cache, channels: channels),
        ])
    }

    public static var defaultCacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("com.badamsz.MacUpdateManager", isDirectory: true)
    }

    public func check(_ inventory: Inventory) async -> CheckRun {
        let reports = await withTaskGroup(of: ProviderReport.self) { group in
            for provider in providers {
                group.addTask { await provider.check(inventory) }
            }
            var all: [ProviderReport] = []
            for await report in group { all.append(report) }
            return all
        }

        var merged: [String: [VersionCandidate]] = [:]
        var issues: [SourceIssue] = []
        for report in reports {
            for (id, list) in report.candidates { merged[id, default: []] += list }
            issues += report.issues
        }

        let results = inventory.apps.map { app in
            resolver.resolve(app, candidates: merged[app.id] ?? [])
        }
        return CheckRun(results: results, issues: issues)
    }
}
