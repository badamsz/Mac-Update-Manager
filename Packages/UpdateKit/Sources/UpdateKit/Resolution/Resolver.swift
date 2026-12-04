import Foundation

/// Turns every source's answer for one app into a single status.
///
/// Rules:
/// 1. Candidates are ranked by match strength, then by source trust
///    (vendor feed > App Store > GitHub > Homebrew > winget). The first one
///    with a comparable version is the answer.
/// 2. Sparkle compares builds (CFBundleVersion) when both sides have one,
///    as Sparkle itself does. Everything else compares the short version.
/// 3. Confidence starts from match strength and rises one step when another
///    source agrees; it drops one step when a verified source disagrees.
/// 4. A newer version from a name guess alone is "possibly newer", never
///    "update available".
public struct Resolver: Sendable {
    public init() {}

    public func resolve(_ app: InstalledApp, candidates: [VersionCandidate]) -> AppCheckResult {
        let ranked = candidates.sorted { a, b in
            if a.matchStrength != b.matchStrength { return a.matchStrength > b.matchStrength }
            return a.source < b.source
        }

        func result(_ status: UpdateStatus, _ confidence: Confidence, best: VersionCandidate? = nil, _ why: String) -> AppCheckResult {
            AppCheckResult(app: app, candidates: ranked, best: best, status: status, confidence: confidence, explanation: why)
        }

        if ranked.isEmpty {
            if app.isAppleSystemApp {
                return result(.system, .high, "Apple updates this app together with macOS.")
            }
            return result(.unsupported, .low, "No update source recognises this app.")
        }

        guard let installed = app.displayVersion else {
            return result(.unknown, .low, best: ranked.first, "The app does not state its version.")
        }

        let comparable = ranked.filter { compare($0, with: app) != nil }
        guard let best = comparable.first, let order = compare(best, with: app) else {
            let listed = ranked.map { "\($0.source.displayName): \($0.version)" }.joined(separator: ", ")
            return result(.unknown, .low, best: ranked.first, "No comparable version number (\(listed)).")
        }

        // Other sources that give the same version as the answer.
        let agreeing = comparable.dropFirst().filter { other in
            other.source != best.source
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
        let agreeNote = agreeing.isEmpty ? "" : " \(agreeing.map(\.source.displayName).joined(separator: ", ")) agrees."

        switch order {
        case .orderedDescending:
            if best.matchStrength == .hint {
                return result(.possiblyNewer, .low, best: best,
                              "\(sourceName) lists \(best.version), but it was matched by name only. Confirm the match before updating.")
            }
            // A verified source that says the installed version is current.
            let dissent = comparable.dropFirst().first { other in
                other.matchStrength >= .verified && compare(other, with: app) != .orderedDescending
            }
            var why = "\(sourceName) has \(best.version); you have \(installed).\(agreeNote)"
            if let dissent {
                confidence = Confidence(rawValue: max(0, confidence.rawValue - 1)) ?? .low
                why += " \(dissent.source.displayName) still lists \(dissent.version)."
            }
            return result(.updateAvailable, confidence, best: best, why)
        case .orderedSame:
            return result(.upToDate, confidence, best: best, "\(installed) is the newest version on \(sourceName).\(agreeNote)")
        case .orderedAscending:
            return result(.upToDate, confidence, best: best,
                          "\(installed) is newer than \(sourceName)'s \(best.version); the source may lag behind.")
        }
    }

    /// How the candidate compares with what is installed: `.orderedDescending`
    /// means the candidate is newer. Nil when either side can't be parsed.
    public func compare(_ candidate: VersionCandidate, with app: InstalledApp) -> ComparisonResult? {
        // Sparkle decides on the build number.
        if candidate.source == .sparkle, let build = candidate.build, let installedBuild = app.buildVersion,
           let result = AppVersion.compare(build, installedBuild) {
            return result
        }
        guard let installed = app.shortVersion ?? app.buildVersion,
              let short = AppVersion.compare(candidate.version, installed)
        else { return nil }
        // Same version, but a numeric build after Homebrew's comma can still
        // tell two builds apart.
        if short == .orderedSame, candidate.source == .homebrewCask,
           let build = candidate.build, build.allSatisfy(\.isASCIIDigit),
           let installedBuild = app.buildVersion, installedBuild.allSatisfy(\.isASCIIDigit),
           let byBuild = AppVersion.compare(build, installedBuild) {
            return byBuild
        }
        return short
    }
}
