import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Mac Update Manager updating itself from its own GitHub releases.
///
/// Only `api.github.com/repos/badamsz/Mac-Update-Manager/releases` is read,
/// and only a `MacUpdateManager-<version>.zip` asset of that repository is
/// downloaded. The install goes through `UpdateEngine` like any other
/// download, so the same checks apply: GitHub's SHA-256 digest of the asset,
/// a valid code signature, the same Team ID and bundle ID as the running
/// app, and a newer version. The engine doesn't quit the running app; the
/// app relaunches itself afterwards (`RelaunchHelper`).
public enum SelfUpdate {
    public static let repository = "badamsz/Mac-Update-Manager"
    public static let bundleIdentifier = "com.badamsz.MacUpdateManager"
    /// Info.plist key with the full release version ("0.2.0-beta.1");
    /// CFBundleShortVersionString only holds "0.2.0".
    public static let releaseVersionKey = "MUMReleaseVersion"

    /// One published release with a download for the app.
    public struct Release: Sendable, Hashable, Codable {
        public var version: String
        public var tag: String
        public var isPrerelease: Bool
        public var page: URL?
        public var notes: String
        public var publishedAt: Date?
        public var asset: URL
        /// GitHub's SHA-256 of the asset (hex).
        public var sha256: String?

        public init(version: String, tag: String, isPrerelease: Bool = false, page: URL? = nil, notes: String = "",
                    publishedAt: Date? = nil, asset: URL, sha256: String? = nil) {
            self.version = version
            self.tag = tag
            self.isPrerelease = isPrerelease
            self.page = page
            self.notes = notes
            self.publishedAt = publishedAt
            self.asset = asset
            self.sha256 = sha256
        }
    }

    public enum Failure: LocalizedError {
        case unreachable(String)
        case status(Int)
        case unreadable

        public var errorDescription: String? {
            switch self {
            case let .unreachable(message): "Couldn't reach GitHub: \(message)"
            case let .status(code) where code == 403 || code == 429:
                "GitHub's rate limit was reached. Try again later, or add a GitHub token in Settings."
            case let .status(code): "GitHub answered with status \(code)."
            case .unreadable: "GitHub's list of releases couldn't be read."
            }
        }
    }

    /// The version of the app at `bundle`: the full release version when the
    /// build recorded it, otherwise CFBundleShortVersionString.
    public static func currentVersion(info: [String: Any]) -> String? {
        let full = (info[releaseVersionKey] as? String)?.trimmingCharacters(in: .whitespaces)
        if let full, !full.isEmpty, !full.hasPrefix("$(") { return full }
        return info["CFBundleShortVersionString"] as? String
    }

    // MARK: Reading releases

    /// Releases from the API's list, newest first as GitHub lists them.
    /// Drafts, releases without the zip, and assets outside this repository
    /// are left out.
    static func parse(_ data: Data) throws -> [Release] {
        struct APIRelease: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL; let digest: String? }
            let tag_name: String
            let draft: Bool?
            let prerelease: Bool?
            let html_url: URL?
            let body: String?
            let published_at: String?
            let assets: [Asset]
        }
        let releases: [APIRelease]
        do { releases = try JSONDecoder().decode([APIRelease].self, from: data) } catch { throw Failure.unreadable }
        let dates = ISO8601DateFormatter()
        let allowedPrefix = "https://github.com/\(repository)/releases/download/".lowercased()
        return releases.compactMap { release in
            guard release.draft != true else { return nil }
            let version = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name
            guard let asset = release.assets.first(where: {
                $0.name == "MacUpdateManager-\(version).zip"
                    && $0.browser_download_url.absoluteString.lowercased().hasPrefix(allowedPrefix)
            }) else { return nil }
            let sha = asset.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
            return Release(version: version, tag: release.tag_name, isPrerelease: release.prerelease == true,
                           page: release.html_url, notes: notes(release.body ?? ""),
                           publishedAt: release.published_at.flatMap(dates.date(from:)),
                           asset: asset.browser_download_url, sha256: sha)
        }
    }

    /// The release notes without the download block the release workflow
    /// adds (`scripts/ci/release-notes.sh`), which means nothing in the app.
    static func notes(_ body: String) -> String {
        let text = body.replacingOccurrences(of: "\r\n", with: "\n")
        let cut = text.range(of: "### Download and install").map { String(text[..<$0.lowerBound]) } ?? text
        return cut.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The newest release newer than `current`; pre-releases only when
    /// `includePrereleases` (or when you're already on one, so a beta tester
    /// still gets the final release). Versions in `skipped` are passed over.
    public static func newest(in releases: [Release], than current: String, includePrereleases: Bool,
                              skipped: Set<String> = []) -> Release? {
        let onPrerelease = AppVersion(current)?.isPrerelease == true
        return releases
            .filter { includePrereleases || !$0.isPrerelease || (onPrerelease && AppVersion($0.version)?.isPrerelease == false) }
            .filter { !skipped.contains($0.version) }
            .filter { AppVersion.compare($0.version, current) == .orderedDescending }
            .max { AppVersion.compare($0.version, $1.version) == .orderedAscending }
    }

    /// Asks GitHub for the latest releases (token optional).
    public static func releases(fetcher: any HTTPFetching = URLSessionFetcher(),
                                token: String? = GitHubToken.current()) async throws -> [Release] {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=20") else { throw Failure.unreadable }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        GitHubToken.authorize(&request, token: token)
        let data: Data
        let response: HTTPURLResponse
        do { (data, response) = try await fetcher.send(request) } catch { throw Failure.unreachable(error.localizedDescription) }
        guard (200..<300).contains(response.statusCode) else { throw Failure.status(response.statusCode) }
        return try parse(data)
    }

    /// The available update, if any.
    public static func check(current: String, includePrereleases: Bool, skipped: Set<String> = [],
                             fetcher: any HTTPFetching = URLSessionFetcher(),
                             token: String? = GitHubToken.current()) async throws -> Release? {
        newest(in: try await releases(fetcher: fetcher, token: token), than: current,
               includePrereleases: includePrereleases, skipped: skipped)
    }

    /// The install plan for the running app: a download checked by GitHub's
    /// digest, code signature, Team ID, bundle ID and version.
    public static func plan(_ release: Release, for app: InstalledApp) -> UpdatePlan {
        let spec = DownloadSpec(url: release.asset, source: .github, version: release.version,
                                sha256: release.sha256, kind: .zip)
        return UpdatePlan(app: app, targetVersion: release.version, method: .download(spec))
    }

    /// Whether `app` is this app (the copy that's running, at `runningPath`).
    public static func isRunningApp(_ app: InstalledApp, runningPath: String?) -> Bool {
        guard let runningPath else { return false }
        return URL(fileURLWithPath: app.path).standardizedFileURL.path
            == URL(fileURLWithPath: runningPath).standardizedFileURL.path
    }
}
