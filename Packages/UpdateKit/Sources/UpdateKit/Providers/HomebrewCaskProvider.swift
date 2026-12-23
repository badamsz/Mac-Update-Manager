import Foundation

/// Matches apps to Homebrew casks, whether or not Homebrew installed them.
public struct HomebrewCaskProvider: UpdateProvider {
    public static let catalogURL = URL(string: "https://formulae.brew.sh/api/cask.json")!

    public let source = UpdateSource.homebrewCask
    public let store: CaskCatalogStore
    public let preferences: Preferences
    /// Bundle IDs whose user opted into a cask variant channel ("beta",
    /// "nightly", "devel"), matching `token@channel`.
    public var channels: [String: Set<String>] { preferences.channels }

    public init(store: CaskCatalogStore, preferences: Preferences = Preferences()) {
        self.store = store
        self.preferences = preferences
    }

    /// For tests and for callers that already hold a catalog.
    public init(catalog: HomebrewCaskCatalog, channels: [String: Set<String>] = [:]) {
        store = CaskCatalogStore(catalog: catalog)
        preferences = Preferences(apps: channels.mapValues { var p = AppPreference(); p.channels = $0; return p })
    }

    public func check(_ inventory: Inventory) async -> ProviderReport {
        var report = ProviderReport()
        let catalog: HomebrewCaskCatalog
        do {
            catalog = try await store.catalog()
        } catch {
            report.issues.append(SourceIssue(source: .homebrewCask, message: "Cask catalog unavailable: \(error.localizedDescription)"))
            return report
        }

        for app in inventory.apps where !app.isAppleSystemApp {
            guard let (cask, matched) = match(app, in: catalog, installed: inventory.installedCaskTokens) else { continue }
            var strength = matched
            var replacement: String?
            if let id = app.bundleIdentifier, cask.isSuccessor(of: id, fileName: app.fileName) {
                // A different app that replaces this one: a hint, never an
                // update to install over it.
                strength = .hint
                replacement = cask.names.first ?? cask.token
            }
            report.add(VersionCandidate(
                source: .homebrewCask,
                version: cask.shortVersion,
                build: cask.build,
                matchStrength: strength,
                identifier: cask.token,
                downloadURL: cask.url,
                pageURL: cask.homepage,
                sha256: cask.sha256,
                selfUpdating: cask.autoUpdates,
                channel: cask.token.split(separator: "@").dropFirst().first.map(String.init),
                note: Self.note(for: cask),
                isStale: (cask.disabled || cask.deprecated) && cask.deprecationReason != "discontinued",
                replacement: replacement,
                installedCaskVersion: inventory.installedCaskVersions[cask.token],
                packageNames: cask.packageNames.isEmpty ? nil : cask.packageNames
            ), for: app)
        }
        return report
    }

    static func note(for cask: HomebrewCaskCatalog.Cask) -> String? {
        guard cask.deprecated || cask.disabled else { return nil }
        switch cask.deprecationReason {
        case "discontinued"?: return "Homebrew marks this app as discontinued; there will be no further updates."
        case let reason?: return "Homebrew stopped tracking this app (\(reason.replacingOccurrences(of: "_", with: " "))), so newer releases may exist."
        case nil: return "Homebrew stopped tracking this app, so newer releases may exist."
        }
    }

    /// Picks the cask for an app and how sure the match is.
    ///
    /// Order: a cask Homebrew installed that ships this app name; a cask
    /// naming the bundle ID; a cask shipping this app name. A name match is
    /// verified when the cask names the bundle ID or the signing team, and
    /// rejected when the cask names only another vendor's IDs (Quip by
    /// "com.bzg" is not the Salesforce Quip cask). Variants (`@beta`) only win
    /// when the user opted into that channel or Homebrew installed that
    /// variant.
    func match(_ app: InstalledApp, in catalog: HomebrewCaskCatalog, installed: Set<String>) -> (HomebrewCaskCatalog.Cask, MatchStrength)? {
        // A cask the user chose.
        if let token = preferences[app].caskToken, let chosen = catalog.casks[token] {
            return (chosen, .verified)
        }
        let byName = catalog.casks(forAppNamed: app.fileName)
        let byID = app.bundleIdentifier.map { catalog.casks(forBundleID: $0) } ?? []
        let optedIn = app.bundleIdentifier.flatMap { channels[$0] } ?? []

        if let brewed = (byName + byID).first(where: { installed.contains($0.token) }) {
            return (brewed, .verified)
        }

        func best(_ list: [HomebrewCaskCatalog.Cask]) -> HomebrewCaskCatalog.Cask? {
            // Disabled casks still describe the app (often its last
            // release: Affinity v2); live ones win below.
            let preferred = list.filter { cask in
                guard cask.isVariant else { return true }
                let channel = cask.token.split(separator: "@").dropFirst().first.map(String.init) ?? ""
                return optedIn.contains(channel)
            }
            // Opted-in variant first, then a live cask over a deprecated one,
            // then the shortest token ("firefox" over "firefox-developer").
            return preferred.sorted { a, b in
                if a.isVariant != b.isVariant { return a.isVariant }
                if a.disabled != b.disabled { return !a.disabled }
                if a.deprecated != b.deprecated { return !a.deprecated }
                return a.token.count < b.token.count
            }.first
        }

        if let cask = best(byID) {
            return (cask, .verified)
        }

        let plausible = byName.filter { cask in
            guard let id = app.bundleIdentifier, !cask.allIdentifiers.isEmpty else { return true }
            return cask.names(id) || cask.sharesVendor(with: id)
        }
        guard let cask = best(plausible) else { return nil }
        if let id = app.bundleIdentifier, cask.names(id) { return (cask, .verified) }
        if let team = app.teamIdentifier, cask.teamIdentifiers.contains(team) { return (cask, .verified) }
        return (cask, .name)
    }
}
