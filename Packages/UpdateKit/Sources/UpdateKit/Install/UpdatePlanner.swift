import Foundation

/// Decides how each app with an update gets it.
///
/// 1. Apps their vendor's own updater manages (Microsoft AutoUpdate,
///    Adobe, JetBrains Toolbox) are left to it.
/// 2. App Store installs update through the App Store.
/// 3. Apps Homebrew installed update with `brew upgrade --cask` when the
///    cask has the new version.
/// 4. Otherwise the most trustworthy download of the new version: Sparkle
///    (Ed25519 signature) > Electron (SHA-512) > Homebrew's URL (SHA-256) >
///    GitHub release. Every download is also checked by code signature and
///    Team ID when installing.
public struct UpdatePlanner: Sendable {
    public var installedCasks: Set<String>
    public var homebrewAvailable: Bool

    public init(installedCasks: Set<String> = [], homebrewAvailable: Bool = Homebrew.locate() != nil) {
        self.installedCasks = installedCasks
        self.homebrewAvailable = homebrewAvailable
    }

    /// Nil when there is nothing to install (no update, or only a guess).
    public func plan(_ result: AppCheckResult) -> UpdatePlan? {
        guard result.status == .updateAvailable, let best = result.best else { return nil }
        let app = result.app
        let target = best.version

        if let manager = Self.vendorManager(of: app) {
            return UpdatePlan(app: app, targetVersion: target,
                              method: .manual(page: best.pageURL, reason: "Updated by \(manager); open the app to update it."))
        }

        if app.isAppStoreApp {
            let store = result.candidates.first { $0.source == .appStore }
            return UpdatePlan(app: app, targetVersion: target,
                              method: .appStore(trackID: store?.identifier, page: store?.pageURL))
        }

        let targetVersion = best.parsedVersion
        func isTarget(_ c: VersionCandidate) -> Bool {
            guard let v = c.parsedVersion, let t = targetVersion else { return c.version == target }
            return v == t
        }
        let cask = result.candidates.first { $0.source == .homebrewCask && !$0.isStale }

        // Homebrew installed it and has the new version.
        if homebrewAvailable, let cask, let token = cask.identifier, installedCasks.contains(token),
           let v = cask.parsedVersion, let t = targetVersion, !(v < t) {
            return UpdatePlan(app: app, targetVersion: cask.version, method: .homebrewCask(token: token))
        }

        // Adopt into Homebrew afterwards when a cask describes this app.
        var adopt: String?
        if homebrewAvailable, let cask, let token = cask.identifier, !installedCasks.contains(token),
           cask.matchStrength >= .verified, isTarget(cask) {
            adopt = token
        }

        let downloads = result.candidates
            .filter { isTarget($0) && $0.downloadURL != nil && !$0.isStale }
            .sorted { Self.downloadRank($0) < Self.downloadRank($1) }
        if let chosen = downloads.first, let url = chosen.downloadURL {
            var spec = DownloadSpec(
                url: url, source: chosen.source, version: chosen.version,
                sha256: chosen.sha256, sha512: chosen.sha512,
                edSignature: chosen.edSignature,
                edPublicKey: chosen.source == .sparkle ? app.sparklePublicKey : nil)
            spec.appUpdatesItself = chosen.selfUpdating ? true : nil
            spec.packageNames = chosen.packageNames
            // Installer packages finish in Installer, after we're done, so
            // there is nothing to adopt at that point.
            let isPackage = spec.kind == .pkg || !(spec.packageNames ?? []).isEmpty
            return UpdatePlan(app: app, targetVersion: target, method: .download(spec),
                              adoptCask: isPackage ? nil : adopt)
        }

        if let github = result.candidates.first(where: { $0.source == .github && isTarget($0) }),
           let repo = github.identifier, let tag = github.pageURL.flatMap(Self.tag(fromReleaseURL:)) {
            return UpdatePlan(app: app, targetVersion: target,
                              method: .githubRelease(repository: repo, tag: tag, version: github.version), adoptCask: adopt)
        }

        return UpdatePlan(app: app, targetVersion: target,
                          method: .manual(page: best.pageURL ?? best.releaseNotesURL,
                                          reason: "No source offers a download of \(target); get it from the publisher."))
    }

    static func downloadRank(_ c: VersionCandidate) -> Int {
        switch c.source {
        case .sparkle: c.edSignature != nil ? 0 : 3
        case .electron: c.sha512 != nil ? 1 : 4
        case .homebrewCask: c.sha256 != nil ? 2 : 5
        case .github: 6
        default: 9
        }
    }

    /// "https://github.com/o/r/releases/tag/v1.2" -> "v1.2".
    static func tag(fromReleaseURL url: URL) -> String? {
        let s = url.absoluteString
        guard let range = s.range(of: "/releases/tag/") else { return nil }
        let tag = String(s[range.upperBound...])
        return tag.isEmpty ? nil : (tag.removingPercentEncoding ?? tag)
    }

    /// The vendor updater that owns this app, if any. Replacing these
    /// bundles behind the updater's back can break it.
    public static func vendorManager(of app: InstalledApp) -> String? {
        guard let id = app.bundleIdentifier?.lowercased() else { return nil }
        if id.hasPrefix("com.microsoft."), !app.isAppStoreApp,
           !["com.microsoft.vscode", "com.microsoft.vscodeinsiders"].contains(id) {
            return "Microsoft AutoUpdate"
        }
        if id.hasPrefix("com.adobe.") { return "Adobe Creative Cloud" }
        if id.hasPrefix("com.jetbrains."), id != "com.jetbrains.toolbox",
           app.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path)
            || app.path.contains("/JetBrains Toolbox/") {
            return "JetBrains Toolbox"
        }
        return nil
    }
}
