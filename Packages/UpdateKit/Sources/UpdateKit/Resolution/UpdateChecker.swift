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
    public var preferences: Preferences

    public init(providers: [any UpdateProvider], resolver: Resolver = Resolver(), preferences: Preferences = Preferences()) {
        self.providers = providers
        self.resolver = resolver
        self.preferences = preferences
    }

    /// Every source: App Store, Sparkle, Electron, Homebrew casks, GitHub.
    public static func standard(
        cacheDirectory: URL = UpdateChecker.defaultCacheDirectory,
        fetcher: any HTTPFetching = URLSessionFetcher(),
        preferences: Preferences = Preferences()
    ) -> UpdateChecker {
        let cache = CachedFetcher(fetcher: fetcher, directory: cacheDirectory)
        let githubCache = CachedFetcher(fetcher: fetcher, directory: cacheDirectory.appendingPathComponent("github"), maxAge: 60 * 60)
        let store = CaskCatalogStore(cache: cache)
        let channels = preferences.channels
        return UpdateChecker(providers: [
            AppStoreProvider(fetcher: fetcher),
            SparkleProvider(fetcher: fetcher, channels: channels),
            ElectronProvider(fetcher: fetcher, channels: channels),
            HomebrewCaskProvider(store: store, preferences: preferences),
            GitHubProvider(cache: githubCache, store: store, preferences: preferences),
        ], preferences: preferences)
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
            resolve(app, candidates: merged[app.id] ?? [])
        }
        return CheckRun(results: results, issues: issues)
    }

    /// Applies the user's decisions, then resolves.
    public func resolve(_ app: InstalledApp, candidates: [VersionCandidate]) -> AppCheckResult {
        let pref = preferences[app]
        let adjusted = candidates
            .filter { !pref.rejectedMatches.contains($0.matchKey) }
            .map { candidate -> VersionCandidate in
                var c = candidate
                if pref.confirmedMatches.contains(c.matchKey), c.matchStrength < .verified { c.matchStrength = .verified }
                return c
            }
        var result = resolver.resolve(app, candidates: adjusted)
        result.rejected = candidates.filter { pref.rejectedMatches.contains($0.matchKey) }
        if pref.ignored {
            result.status = .ignored
            result.explanation = "You chose to ignore this app. " + result.explanation
        }
        return result
    }
}
