import Foundation

/// Apps that update with electron-updater: the bundle holds
/// `Contents/Resources/app-update.yml` naming the feed, and the feed's
/// `latest-mac.yml` lists the newest version.
public struct ElectronProvider: UpdateProvider {
    public let source = UpdateSource.electron
    public let fetcher: any HTTPFetching
    /// Opt-in channels per bundle ID; "beta" or "alpha" reads `beta-mac.yml`.
    public let channels: [String: Set<String>]
    /// The CPU to pick downloads for: "arm64" or "x64".
    public let architecture: String

    public init(fetcher: any HTTPFetching, channels: [String: Set<String>] = [:], architecture: String = ElectronProvider.hostArchitecture) {
        self.fetcher = fetcher
        self.channels = channels
        self.architecture = architecture
    }

    public static var hostArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x64"
        #endif
    }

    /// Where an app's feed lives, from its `app-update.yml`.
    public struct FeedConfig: Sendable, Equatable {
        public var feedBase: URL
        public var channel: String
        /// For GitHub feeds, the repository ("owner/repo").
        public var githubRepository: String?
        /// A custom provider (its own update server). Only checked when it
        /// gives a feed URL; its GitHub repository, if any, is left to the
        /// GitHub source.
        public var isCustom = false
    }

    public static func config(_ yaml: SimpleYAML) -> FeedConfig? {
        let channel = yaml.values["channel"] ?? "latest"
        let provider = yaml.values["provider"]?.lowercased()
        // generic, s3, spaces and custom providers that give a URL.
        if provider != "github", var url = yaml.values["url"], !url.isEmpty {
            if !url.hasSuffix("/") { url += "/" }
            guard let base = URL(string: url) else { return nil }
            return FeedConfig(feedBase: base, channel: channel, githubRepository: nil)
        }
        // github, and custom providers that still name their GitHub
        // repository (Rancher Desktop).
        guard let owner = yaml.values["owner"], let repo = yaml.values["repo"],
              let base = URL(string: "https://github.com/\(owner)/\(repo)/releases/latest/download/")
        else { return nil }
        return FeedConfig(feedBase: base, channel: channel, githubRepository: "\(owner)/\(repo)",
                          isCustom: provider != nil && provider != "github")
    }

    public func check(_ inventory: Inventory) async -> ProviderReport {
        var report = ProviderReport()
        await withTaskGroup(of: (InstalledApp, Result<VersionCandidate?, Error>).self) { group in
            for app in inventory.apps where app.hasElectronUpdater {
                group.addTask { (app, await self.lookup(app)) }
            }
            for await (app, result) in group {
                switch result {
                case let .success(candidate?): report.add(candidate, for: app)
                case .success(nil):
                    break
                case let .failure(error):
                    report.issues.append(SourceIssue(source: .electron, message: error.localizedDescription, appID: app.id))
                }
            }
        }
        return report
    }

    private func lookup(_ app: InstalledApp) async -> Result<VersionCandidate?, Error> {
        let configURL = URL(fileURLWithPath: app.path).appendingPathComponent("Contents/Resources/app-update.yml")
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else { return .success(nil) }
        let yaml = SimpleYAML(text)
        guard var config = Self.config(yaml), !config.isCustom else {
            // Custom update servers (Rancher Desktop, Termius) publish no
            // feed we can read. Say nothing: other sources may still cover
            // the app, and a GitHub repository is checked by that source.
            if yaml.values["provider"]?.lowercased() == "custom" { return .success(nil) }
            let provider = yaml.values["provider"] ?? "unknown"
            return .failure(ElectronError.unsupportedProvider(provider))
        }

        let optedIn = app.bundleIdentifier.flatMap { channels[$0] } ?? []
        if config.channel == "latest", let beta = ["beta", "alpha"].first(where: optedIn.contains) {
            config.channel = beta
        }
        let feedURL = config.feedBase.appendingPathComponent("\(config.channel)-mac.yml")
        do {
            // electron-updater's own User-Agent; some CDNs refuse others,
            // and some refuse anything but a browser.
            let data: Data
            do {
                data = try await fetcher.data(from: feedURL, headers: ["User-Agent": "electron-builder"])
            } catch HTTPError.status(403, _) {
                data = try await fetcher.data(from: feedURL, headers: ["User-Agent": Self.browserUserAgent])
            }
            let feed = SimpleYAML(String(decoding: data, as: UTF8.self))
            guard let version = feed.values["version"] else { return .success(nil) }
            let file = Self.pickFile(feed, architecture: architecture)
            return .success(VersionCandidate(
                source: .electron,
                version: version,
                matchStrength: .embedded,
                identifier: feedURL.absoluteString,
                downloadURL: file.flatMap { URL(string: $0.url, relativeTo: config.feedBase)?.absoluteURL },
                pageURL: config.githubRepository.flatMap { URL(string: "https://github.com/\($0)/releases") },
                sha512: file?.sha512,
                channel: config.channel == "latest" ? nil : config.channel
            ))
        } catch {
            return .failure(error)
        }
    }

    static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    enum ElectronError: LocalizedError {
        case unsupportedProvider(String)
        var errorDescription: String? {
            switch self {
            case let .unsupportedProvider(name): "Its update provider (\(name)) names no feed URL to check."
            }
        }
    }

    /// The download for this Mac: a zip (what electron-updater installs)
    /// for this architecture, else universal, else anything for macOS.
    static func pickFile(_ feed: SimpleYAML, architecture: String) -> (url: String, sha512: String?)? {
        let files = (feed.lists["files"] ?? []).compactMap { item -> (url: String, sha512: String?)? in
            guard let url = item["url"] else { return nil }
            return (url, item["sha512"])
        }
        let other = architecture == "arm64" ? ["x64", "x86_64", "intel"] : ["arm64", "aarch64"]
        func score(_ name: String) -> Int {
            let n = name.lowercased()
            var s = 0
            if n.contains(architecture) || (architecture == "arm64" && n.contains("aarch64")) { s += 4 }
            else if n.contains("universal") { s += 3 }
            else if !other.contains(where: n.contains) { s += 2 }
            if n.hasSuffix(".zip") { s += 1 }
            return s
        }
        if let best = files.max(by: { score($0.url) < score($1.url) }) { return best }
        if let path = feed.values["path"] { return (path, feed.values["sha512"]) }
        return nil
    }
}
