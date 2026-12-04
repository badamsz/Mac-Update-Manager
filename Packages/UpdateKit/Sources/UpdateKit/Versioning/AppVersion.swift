import Foundation

/// A version string, parsed so that two versions can be compared.
///
/// Handles the formats seen across update sources:
/// - plain dotted numbers: `1.2.3`, `2024.10.01`
/// - prefixes: `v1.2`, `Version 3.0`, `jq-1.8`
/// - Homebrew cask versions with a build after a comma: `1.2.3,456`
/// - build numbers in parentheses: `6.0.2 (6020)`
/// - pre-releases: `1.2.0-beta.1`, `1.2b3`, `2.0 RC 2`, `3.1-alpha`
/// - build metadata: `1.2.3+abc` (ignored)
///
/// Missing trailing components count as zero, so `1.2` equals `1.2.0`.
/// A release sorts after any pre-release of the same numbers.
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public enum Stage: Int, Comparable, Sendable {
        case development = 0
        case alpha = 1
        case beta = 2
        case releaseCandidate = 3

        public static func < (lhs: Stage, rhs: Stage) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public struct Prerelease: Hashable, Sendable {
        public let stage: Stage
        public let number: Int
    }

    /// The string this was parsed from.
    public let raw: String
    /// The numeric components, e.g. `[1, 2, 3]`.
    public let components: [Int]
    /// Non-nil for pre-release versions.
    public let prerelease: Prerelease?

    public var isPrerelease: Bool { prerelease != nil }
    public var description: String { raw }

    /// Returns nil when the string holds no number at all (for example
    /// Homebrew's `latest`).
    public init?(_ string: String) {
        raw = string
        var s = Substring(string.trimmingCharacters(in: .whitespacesAndNewlines))

        // Homebrew: "1.2.3,456" -> "1.2.3"; "6.0.2 (6020)" -> "6.0.2".
        if let comma = s.firstIndex(of: ",") { s = s[..<comma] }
        if let paren = s.firstIndex(of: "(") { s = s[..<paren] }

        // Skip any prefix up to the first digit ("v", "Version ", "jq-").
        guard let firstDigit = s.firstIndex(where: \.isASCIIDigit) else { return nil }
        s = s[firstDigit...]

        // Dotted numeric part.
        var numbers: [Int] = []
        var current = ""
        var index = s.startIndex
        while index < s.endIndex {
            let c = s[index]
            if c.isASCIIDigit {
                current.append(c)
            } else if c == "." {
                guard !current.isEmpty else { break }
                // A dot not followed by a digit ends the version ("1.2.").
                let next = s.index(after: index)
                guard next < s.endIndex, s[next].isASCIIDigit else { break }
                numbers.append(Int(current.prefix(18)) ?? Int.max)
                current = ""
            } else {
                break
            }
            index = s.index(after: index)
        }
        if !current.isEmpty { numbers.append(Int(current.prefix(18)) ?? Int.max) }
        guard !numbers.isEmpty else { return nil }
        components = numbers
        prerelease = Self.parsePrerelease(s[index...])
    }

    /// Reads a pre-release marker from what follows the numbers:
    /// "-beta.1", "b3", " RC 2", "-alpha", "a1", "-dev". Anything else
    /// (architecture names, "+metadata", "-1" package revisions) is not a
    /// pre-release.
    private static func parsePrerelease(_ suffix: Substring) -> Prerelease? {
        var s = suffix.drop { $0 == "-" || $0 == "_" || $0 == " " || $0 == "~" }
        if s.first == "+" { return nil }
        s = Substring(s.lowercased())

        let markers: [(String, Stage)] = [
            ("alpha", .alpha), ("beta", .beta), ("preview", .beta), ("pre", .beta),
            ("rc", .releaseCandidate), ("dev", .development), ("nightly", .development),
            ("snapshot", .development), ("a", .alpha), ("b", .beta), ("c", .releaseCandidate),
        ]
        for (marker, stage) in markers where s.hasPrefix(marker) {
            let rest = s.dropFirst(marker.count)
            // A single-letter marker must be followed by a digit or the end
            // ("1.2b3", "1.0a") so that "1.2-arm64" or "1.0-build" don't count.
            if marker.count == 1, let next = rest.first, !next.isASCIIDigit { continue }
            // "pre" must not be a prefix of another word, e.g. "premium".
            if marker.count > 1, let next = rest.first, next.isLetter { continue }
            let digits = rest.drop { !$0.isASCIIDigit }.prefix { $0.isASCIIDigit }
            return Prerelease(stage: stage, number: Int(digits.prefix(9)) ?? 0)
        }
        return nil
    }

    /// Components with trailing zeros removed, so 1.2 and 1.2.0 are equal.
    private var trimmed: ArraySlice<Int> {
        var c = components[...]
        while c.count > 1, c.last == 0 { c = c.dropLast() }
        return c
    }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool {
        lhs.trimmed == rhs.trimmed && lhs.prerelease == rhs.prerelease
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(Array(trimmed))
        hasher.combine(prerelease)
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for i in 0..<count {
            let l = i < lhs.components.count ? lhs.components[i] : 0
            let r = i < rhs.components.count ? rhs.components[i] : 0
            if l != r { return l < r }
        }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil), (nil, _?): return false
        case (_?, nil): return true
        case let (l?, r?):
            if l.stage != r.stage { return l.stage < r.stage }
            return l.number < r.number
        }
    }
}

extension AppVersion {
    /// Compares two version strings; nil when either can't be parsed.
    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult? {
        guard let l = AppVersion(lhs), let r = AppVersion(rhs) else { return nil }
        if l == r { return .orderedSame }
        return l < r ? .orderedAscending : .orderedDescending
    }
}

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
