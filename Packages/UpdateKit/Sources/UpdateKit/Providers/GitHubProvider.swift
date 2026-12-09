import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Apps published on GitHub Releases. The repository comes from, in order:
/// the user's mapping, the app's electron-updater config, or the Homebrew
/// cask's download URL or homepage.
public struct GitHubProvider: UpdateProvider {
    public let source = UpdateSource.github
    public let cache: CachedFetcher
    public let store: CaskCatalogStore?
    public let preferences: Preferences
    public let maxConcurrentRequests: Int
    /// Optional; with it the newest-release lookup uses the API.
    public let token: String?

    public init(cache: CachedFetcher, store: CaskCatalogStore?, preferences: Preferences = Preferences(), maxConcurrentRequests: Int = 6,
                token: String? = GitHubToken.current()) {
        self.token = token
        self.cache = cache
        self.store = store
        self.preferences = preferences
        self.maxConcurrentRequests = maxConcurrentRequests
    }

    public func check(_ inventory: Inventory) async -> ProviderReport {
        let catalog = try? await store?.catalog()
        let caskMatcher = catalog.map { HomebrewCaskProvider(catalog: $0, channels: preferences.channels) }

        var hints: [(InstalledApp, RepositoryHint)] = []
        for app in inventory.apps where !app.isAppleSystemApp && !app.isAppStoreApp {
            if let hint = self.hint(for: app, catalog: catalog, matcher: caskMatcher, installed: inventory.installedCaskTokens) {
                hints.append((app, hint))
            }
        }

        return await check(hints: hints)
    }

    /// Checks the given repositories for the given apps.
    public func check(hints: [(InstalledApp, RepositoryHint)]) async -> ProviderReport {
        var report = ProviderReport()
        // One request per repository, however many apps share it.
        let repositories = Array(Set(hints.map(\.1.repository))).sorted()
        var feeds: [String: Result<GitHubReleaseFeed, Error>] = [:]
        await withTaskGroup(of: (String, Result<GitHubReleaseFeed, Error>).self) { group in
            var queue = repositories.makeIterator()
            func next() {
                guard let repo = queue.next() else { return }
                group.addTask { (repo, await self.feed(repo)) }
            }
            for _ in 0..<maxConcurrentRequests { next() }
            while let (repo, result) = await group.next() {
                feeds[repo] = result
                next()
            }
        }

        for (app, hint) in hints {
            switch feeds[hint.repository] {
            case let .success(feed)?:
                let beta = !preferences[app].channels.isDisjoint(with: ["beta", "prerelease", "alpha"])
                var found = feed.newest(tagPrefix: hint.tagPrefix, includePrereleases: beta)
                // The feed holds only the newest ~10 releases; when they are
                // all pre-releases or other products, ask for "latest".
                if found == nil, !beta { found = await latestRelease(hint.repository, tagPrefix: hint.tagPrefix) }
                guard let release = found, let version = release.version else {
                    report.issues.append(SourceIssue(source: .github, message: "\(hint.repository) has no recent release\(hint.tagPrefix.map { " tagged \($0)…" } ?? "")", appID: app.id))
                    continue
                }
                report.add(VersionCandidate(
                    source: .github,
                    version: version,
                    matchStrength: hint.strength,
                    identifier: hint.repository,
                    pageURL: release.url,
                    releaseNotesURL: release.url,
                    channel: AppVersion(version)?.isPrerelease == true ? "prerelease" : nil
                ), for: app)
            case let .failure(error)?:
                report.issues.append(SourceIssue(source: .github, message: "\(hint.repository): \(error.localizedDescription)", appID: app.id))
            case nil:
                break
            }
        }
        return report
    }

    /// Where this app is published on GitHub, if anywhere we can tell.
    func hint(for app: InstalledApp, catalog: HomebrewCaskCatalog?, matcher: HomebrewCaskProvider?, installed: Set<String>) -> RepositoryHint? {
        let pref = preferences[app]
        if let repo = pref.githubRepository, repo.contains("/") {
            return RepositoryHint(repository: repo, tagPrefix: pref.githubTagPrefix, strength: .verified, origin: "your mapping")
        }
        // Mac Update Manager itself: its own releases (see SelfUpdate).
        if app.bundleIdentifier == SelfUpdate.bundleIdentifier {
            return RepositoryHint(repository: SelfUpdate.repository, tagPrefix: nil, strength: .verified, origin: "Mac Update Manager's releases")
        }
        if app.hasElectronUpdater {
            let configURL = URL(fileURLWithPath: app.path).appendingPathComponent("Contents/Resources/app-update.yml")
            if let text = try? String(contentsOf: configURL, encoding: .utf8),
               let repo = ElectronProvider.config(SimpleYAML(text))?.githubRepository {
                return RepositoryHint(repository: repo, tagPrefix: nil, strength: .embedded, origin: "app-update.yml")
            }
        }
        if let catalog, let matcher, let (cask, strength) = matcher.match(app, in: catalog, installed: installed) {
            if let found = RepositoryHint.parse(cask.url) {
                return RepositoryHint(repository: found.repository, tagPrefix: found.tagPrefix, strength: strength, origin: "cask \(cask.token)")
            }
            if let found = RepositoryHint.parse(cask.homepage) {
                return RepositoryHint(repository: found.repository, tagPrefix: nil, strength: strength, origin: "cask \(cask.token) homepage")
            }
        }
        return nil
    }

    /// Follows github.com/<repo>/releases/latest to the newest stable
    /// release's tag page. No API token needed.
    func latestRelease(_ repository: String, tagPrefix: String?) async -> GitHubReleaseFeed.Release? {
        if token != nil, let release = await apiLatestRelease(repository) {
            if let tagPrefix, release.tagPrefix.lowercased() != tagPrefix.lowercased() { return nil }
            return release
        }
        guard let url = URL(string: "https://github.com/\(repository)/releases/latest") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        guard let (_, response) = try? await cache.fetcher.send(request),
              (200..<400).contains(response.statusCode),
              let final = response.url?.absoluteString,
              let range = final.range(of: "/releases/tag/")
        else { return nil }
        let tag = String(final[range.upperBound...]).removingPercentEncoding ?? ""
        let release = GitHubReleaseFeed.Release(tag: tag, url: response.url)
        guard let version = release.version.flatMap(AppVersion.init), !version.isPrerelease else { return nil }
        if let tagPrefix, release.tagPrefix.lowercased() != tagPrefix.lowercased() { return nil }
        return release
    }

    /// GET /repos/<repo>/releases/latest (newest non-prerelease, non-draft).
    func apiLatestRelease(_ repository: String) async -> GitHubReleaseFeed.Release? {
        struct Latest: Decodable { let tag_name: String; let html_url: URL? }
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else { return nil }
        var request = URLRequest(url: url)
        GitHubToken.authorize(&request, token: token)
        guard let (data, response) = try? await cache.fetcher.send(request), (200..<300).contains(response.statusCode),
              let latest = try? JSONDecoder().decode(Latest.self, from: data) else { return nil }
        let release = GitHubReleaseFeed.Release(tag: latest.tag_name, url: latest.html_url)
        guard let version = release.version.flatMap(AppVersion.init), !version.isPrerelease else { return nil }
        return release
    }

    func feed(_ repository: String) async -> Result<GitHubReleaseFeed, Error> {
        guard let url = URL(string: "https://github.com/\(repository)/releases.atom") else {
            return .failure(URLError(.badURL))
        }
        do {
            let name = "github-" + repository.replacingOccurrences(of: "/", with: "--") + ".atom"
            let (data, _) = try await cache.data(from: url, name: name)
            return .success(try GitHubReleaseFeed(data: data))
        } catch {
            return .failure(error)
        }
    }
}
