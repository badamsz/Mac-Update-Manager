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
    /// Asked only about apps the main providers found nothing for (winget).
    public var fallbackProviders: [any UpdateProvider]
    public var resolver: Resolver
    public var preferences: Preferences

    public init(providers: [any UpdateProvider], fallbackProviders: [any UpdateProvider] = [],
                resolver: Resolver = Resolver(), preferences: Preferences = Preferences()) {
        self.providers = providers
        self.fallbackProviders = fallbackProviders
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
        let github = GitHubProvider(cache: githubCache, store: store, preferences: preferences)
        return UpdateChecker(providers: [
            AppStoreProvider(fetcher: fetcher),
            SparkleProvider(fetcher: fetcher, channels: channels),
            ElectronProvider(fetcher: fetcher, channels: channels),
            HomebrewCaskProvider(store: store, preferences: preferences),
            github,
        ], fallbackProviders: [
            WingetProvider(github: github),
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

        // Fallbacks for apps nothing recognised by more than a name guess,
        // or only by a source that stopped tracking them (MakeMKV).
        if !fallbackProviders.isEmpty {
            let unmatched = inventory.apps.filter { app in
                !app.isAppleSystemApp && !preferences[app].isIgnored()
                    && (merged[app.id] ?? []).allSatisfy { $0.matchStrength < .name || $0.isStale }
            }
            if !unmatched.isEmpty {
                let rest = Inventory(apps: unmatched, installedCaskTokens: inventory.installedCaskTokens,
                                     installedCaskVersions: inventory.installedCaskVersions)
                let more = await withTaskGroup(of: ProviderReport.self) { group in
                    for provider in fallbackProviders {
                        group.addTask { await provider.check(rest) }
                    }
                    var all: [ProviderReport] = []
                    for await report in group { all.append(report) }
                    return all
                }
                for report in more {
                    for (id, list) in report.candidates { merged[id, default: []] += list }
                    issues += report.issues
                }
            }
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
                if pref.confirmedMatches.contains(c.matchKey), c.matchStrength < .verified, c.replacement == nil { c.matchStrength = .verified }
                return c
            }
        var result = resolver.resolve(app, candidates: adjusted)
        result.rejected = candidates.filter { pref.rejectedMatches.contains($0.matchKey) }
        let now = Date()
        if pref.ignored {
            result.status = .ignored
            result.explanation = "You chose to ignore this app. " + result.explanation
        } else if let until = pref.ignoredUntil, until > now {
            result.status = .ignored
            result.explanation = "Ignored until \(Self.day(until)). " + result.explanation
        } else if [.updateAvailable, .possiblyNewer].contains(result.status),
                  let version = result.best?.version, let skip = pref.skip(for: version, at: now) {
            result.status = .ignored
            let span = skip.until.map { " until \(Self.day($0))" } ?? ""
            result.explanation = "You skipped version \(version)\(span); a newer release will show again. " + result.explanation
        }
        return result
    }

    static func day(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }
}
