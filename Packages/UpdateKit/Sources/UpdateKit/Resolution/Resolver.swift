import Foundation

/// Turns every source's answer for one app into a single status.
///
/// Rules:
/// 1. Candidates are ranked by match strength, then by source trust
///    (vendor feed > App Store > GitHub > Homebrew > winget). The first one
///    with a comparable version is the answer.
/// 2. An app installed from the Mac App Store is decided by the App Store
///    alone; other sources describe a different download of the app and
///    are shown for information.
/// 3. Sparkle compares builds (CFBundleVersion) when both sides have one,
///    as Sparkle itself does. Other sources compare the short version, or
///    the build when the source's numbering matches the build instead
///    (Sonos: version 17.2, build 90.0.67171, cask 90.0-82050).
/// 4. Confidence starts from match strength and rises one step when another
///    source agrees; it drops one step when a verified source disagrees.
/// 5. A newer version from a name guess alone is "possibly newer", never
///    "update available".
public struct Resolver: Sendable {
    public init() {}

    public func resolve(_ app: InstalledApp, candidates: [VersionCandidate]) -> AppCheckResult {
        let ranked = candidates.sorted { a, b in
            if a.matchStrength != b.matchStrength { return a.matchStrength > b.matchStrength }
            return a.source < b.source
        }

        func result(_ status: UpdateStatus, _ confidence: Confidence, best: VersionCandidate? = nil, _ why: String) -> AppCheckResult {
            // Notes from the answer, or any note when there is no answer.
            let notes = (best.map { [$0] } ?? ranked).compactMap(\.note)
            let text = ([why] + Array(Set(notes)).sorted()).joined(separator: " ")
            return AppCheckResult(app: app, candidates: ranked, best: best, status: status, confidence: confidence, explanation: text)
        }

        // MacPorts put it there and updates it: a download or a cask would
        // leave MacPorts' records out of step.
        if app.isMacPortsApp {
            return AppCheckResult(app: app, candidates: ranked, best: nil, status: .managed, confidence: .high,
                                  explanation: "MacPorts installed this app and updates it: upgrade its port in the Ports section or with `port upgrade`.")
        }

        if ranked.isEmpty {
            if app.isAppleSystemApp {
                return result(.system, .high, "Apple updates this app together with macOS.")
            }
            if app.isAppStoreApp {
                return result(.unsupported, .low,
                              "Installed from the Mac App Store, but the App Store no longer lists this app. It may have been withdrawn or replaced by a new app.")
            }
            if app.hasElectronUpdater {
                return result(.unsupported, .low, "This app updates with electron-updater, which is not checked yet.")
            }
            return result(.unsupported, .low, "No update source recognises this app.")
        }

        guard let installed = app.displayVersion else {
            return result(.unknown, .low, best: ranked.first, "The app does not state its version.")
        }

        // App Store installs are decided by the App Store.
        let deciding = app.isAppStoreApp ? ranked.filter { $0.source == .appStore } : ranked
        if deciding.isEmpty {
            let others = ranked.map { "\($0.source.displayName) lists \($0.version)" }.joined(separator: "; ")
            return result(.unsupported, .low,
                          "Installed from the Mac App Store, but the App Store no longer lists this app. \(others) outside the App Store.")
        }

        let comparable = deciding.filter { compare($0, with: app) != nil }
        guard let best = comparable.first, let order = compare(best, with: app) else {
            let listed = deciding.map { "\($0.source.displayName): \($0.version)" }.joined(separator: ", ")
            return result(.unknown, .low, best: deciding.first, "No comparable version number (\(listed)).")
        }

        // Other sources (any, including non-deciding ones) that give the
        // same version as the answer.
        let agreeing = ranked.filter { other in
            other.source != best.source && compare(other, with: app) == order
                && other.parsedVersion != nil && best.parsedVersion != nil
                && other.parsedVersion! == best.parsedVersion!
        }

        var confidence: Confidence = switch best.matchStrength {
        case .embedded, .verified: .high
        case .name: .medium
        case .hint: .low
        }
        if !agreeing.isEmpty, confidence < .high {
            confidence = Confidence(rawValue: confidence.rawValue + 1) ?? .high
        }

        let sourceName = best.source.displayName
        let agreeNames = Set(agreeing.map(\.source.displayName)).sorted()
        let agreeNote: String = switch agreeNames.count {
        case 0: ""
        case 1: " \(agreeNames[0]) agrees."
        default: " \(agreeNames.dropLast().joined(separator: ", ")) and \(agreeNames.last!) agree."
        }
        let theirs = describe(best, against: app)
        let yours = describeInstalled(app, against: best)

        // For App Store apps, mention a newer version available elsewhere.
        var outsideNote = ""
        if app.isAppStoreApp, let newer = ranked.first(where: { $0.source != .appStore && compare($0, with: app) == .orderedDescending }) {
            outsideNote = " \(newer.source.displayName) lists \(describe(newer, against: app)) outside the App Store."
        }

        // A version from a source that stopped tracking the app is a floor,
        // not the newest version.
        if best.isStale, order != .orderedDescending {
            if let newer = ranked.first(where: { $0 != best && compare($0, with: app) == .orderedDescending }) {
                let what = newer.source == .winget ? "\(newer.version) for Windows" : newer.version
                return result(.possiblyNewer, .low, best: newer,
                              "\(newer.source.displayName) lists \(what); \(sourceName) last tracked \(best.version).")
            }
            return result(.upToDate, .low, best: best, "\(installed) matches the last version \(sourceName) tracked.")
        }

        switch order {
        case .orderedDescending:
            if best.source == .winget {
                return result(.possiblyNewer, .low, best: best,
                              "The winget catalog lists \(theirs) for Windows; the Mac release may differ. Check the publisher's site.")
            }
            if let replacement = best.replacement {
                return result(.possiblyNewer, .low, best: best,
                              "\(replacement) replaces this app (\(sourceName) lists \(theirs)). Installing it adds a new app instead of updating this one; get it from its web page if you want to switch, or ignore this app.")
            }
            if best.matchStrength == .hint {
                return result(.possiblyNewer, .low, best: best,
                              "\(sourceName) lists \(theirs), but it was matched by name only. Confirm the match before updating.")
            }
            // A verified source that says the installed version is current.
            let dissent = comparable.dropFirst().first { other in
                other.matchStrength >= .verified && compare(other, with: app) != .orderedDescending
            }
            var why = "\(sourceName) has \(theirs); you have \(yours).\(agreeNote)"
            if let dissent {
                confidence = Confidence(rawValue: max(0, confidence.rawValue - 1)) ?? .low
                why += " \(dissent.source.displayName) still lists \(dissent.version)."
            }
            return result(.updateAvailable, confidence, best: best, why)
        case .orderedSame:
            let windowsNote = best.source == .winget ? " (the Windows version; the Mac release may differ)" : ""
            return result(.upToDate, confidence, best: best, "\(installed) is the newest version on \(sourceName)\(windowsNote).\(agreeNote)\(outsideNote)")
        case .orderedAscending where best.matchStrength == .hint
            && best.parsedVersion?.components.first != AppVersion(installed)?.components.first:
            // An older major version found only by name is more likely
            // another product (winget's "Python Launcher" 1.x is a Windows
            // tool; python.org's is 3.14). Same major, slightly behind, is
            // the same app (Revo Scan 5.6.9.274 vs 5.6.9.326).
            return result(.unsupported, .low, best: nil,
                          "\(sourceName) has something by this name at \(best.version), older than your \(installed); it is probably a different product.")
        case .orderedAscending:
            return result(.upToDate, confidence, best: best,
                          "\(installed) is newer than \(sourceName)'s \(best.version); the source may lag behind.\(outsideNote)")
        }
    }

    /// How the candidate compares with what is installed: `.orderedDescending`
    /// means the candidate is newer. Nil when either side can't be parsed.
    public func compare(_ candidate: VersionCandidate, with app: InstalledApp) -> ComparisonResult? {
        comparison(candidate, app)?.result
    }

    private enum Basis { case short, build, buildNumbering }

    private func comparison(_ candidate: VersionCandidate, _ app: InstalledApp) -> (result: ComparisonResult, basis: Basis)? {
        // Homebrew already has this version (or newer) installed, and the
        // app's own version agrees as far as it goes: up to date, even when
        // the app says less (iStat Menus 7.50.3 reports 7.50).
        if candidate.source == .homebrewCask, let installed = candidate.installedCaskVersion,
           let byHomebrew = AppVersion.compare(candidate.version, InventoryScanner.caskHead(installed)),
           byHomebrew != .orderedDescending, Self.agrees(app, with: candidate.version) {
            return (byHomebrew == .orderedSame ? .orderedSame : .orderedAscending, .short)
        }
        // Sparkle decides on the build number.
        if candidate.source == .sparkle, let build = candidate.build, let installedBuild = app.buildVersion,
           let result = AppVersion.compare(build, installedBuild) {
            return (result, .build)
        }

        // The source numbers releases like the app's build, not its version.
        if let installedShort = app.shortVersion.flatMap(AppVersion.init),
           let installedBuild = app.buildVersion.flatMap(AppVersion.init),
           let theirs = candidate.parsedVersion,
           theirs.components.first != installedShort.components.first,
           theirs.components.first == installedBuild.components.first,
           installedBuild.components.count > 1 {
            var combined = candidate.version
            if let build = candidate.build, build.allSatisfy(\.isASCIIDigit) { combined += ".\(build)" }
            if let result = AppVersion.compare(combined, app.buildVersion!) { return (result, .buildNumbering) }
        }

        guard let installed = app.shortVersion ?? app.buildVersion,
              let short = AppVersion.compare(candidate.version, installed)
        else { return nil }
        // The catalog appends the build as one more component:
        // AdGuard 2.20.4 (build 2641) is listed as "2.20.4.2641".
        // Only when the extra component is exactly the installed build;
        // iStat Menus 7.50 against 7.50.3 is a real update.
        if short == .orderedDescending,
           let theirs = candidate.parsedVersion, let mine = AppVersion(installed),
           theirs.components.count == mine.components.count + 1,
           Array(theirs.components.prefix(mine.components.count)) == mine.components,
           let lastBuild = app.buildVersion.flatMap(AppVersion.init)?.components.last,
           theirs.components.last == lastBuild {
            return (.orderedSame, .build)
        }
        // Same version, but a numeric build (Homebrew's "1.2,456" or
        // "1.2-456") can still tell two builds apart.
        if short == .orderedSame, candidate.source == .homebrewCask,
           let build = candidate.build, build.allSatisfy(\.isASCIIDigit),
           let installedBuild = app.buildVersion, installedBuild.allSatisfy(\.isASCIIDigit),
           let byBuild = AppVersion.compare(build, installedBuild) {
            return (byBuild, .build)
        }
        return (short, .short)
    }

    /// Whether the app's own version matches `version` in the parts it has:
    /// 7.50 agrees with 7.50.3; 7.40 doesn't.
    static func agrees(_ app: InstalledApp, with version: String) -> Bool {
        guard let mine = (app.shortVersion ?? app.buildVersion).flatMap(AppVersion.init),
              let theirs = AppVersion(version) else { return false }
        let n = min(mine.components.count, theirs.components.count)
        return Array(mine.components.prefix(n)) == Array(theirs.components.prefix(n))
    }

    /// The candidate's version, with its build when the build decided.
    private func describe(_ candidate: VersionCandidate, against app: InstalledApp) -> String {
        switch comparison(candidate, app)?.basis {
        case .build?, .buildNumbering?:
            if let build = candidate.build, build != candidate.version { return "\(candidate.version) (build \(build))" }
            return candidate.version
        default:
            return candidate.version
        }
    }

    private func describeInstalled(_ app: InstalledApp, against candidate: VersionCandidate) -> String {
        let shown = app.displayVersion ?? "?"
        switch comparison(candidate, app)?.basis {
        case .build?, .buildNumbering?:
            if let build = app.buildVersion, build != shown { return "\(shown) (build \(build))" }
            return shown
        default:
            return shown
        }
    }
}
