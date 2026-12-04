import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A repository's recent releases, from its public Atom feed
/// (`https://github.com/owner/repo/releases.atom`). The feed needs no API
/// token and is not rate limited like the REST API; it lists the newest
/// releases (about ten).
public struct GitHubReleaseFeed: Sendable {
    public struct Release: Sendable, Hashable {
        public var tag: String
        public var title: String?
        public var url: URL?
        public var updated: String?

        /// The tag from its first digit: "desktop-v2026.11.0" -> "2026.11.0".
        public var version: String? {
            guard let i = tag.firstIndex(where: \.isASCIIDigit) else { return nil }
            return String(tag[i...])
        }

        /// What comes before the version: "desktop-v", "v", "".
        public var tagPrefix: String {
            guard let i = tag.firstIndex(where: \.isASCIIDigit) else { return tag }
            return String(tag[..<i])
        }
    }

    public var releases: [Release]

    public init(releases: [Release]) { self.releases = releases }

    public init(data: Data) throws {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { throw parser.parserError ?? CocoaError(.coderReadCorrupt) }
        releases = delegate.releases
    }

    /// The newest release whose tag has `tagPrefix` (any prefix when nil);
    /// pre-releases only when `includePrereleases`.
    public func newest(tagPrefix: String? = nil, includePrereleases: Bool = false) -> Release? {
        releases
            .filter { release in
                guard let version = release.version.flatMap(AppVersion.init) else { return false }
                if let tagPrefix, release.tagPrefix.lowercased() != tagPrefix.lowercased() { return false }
                return includePrereleases || !version.isPrerelease
            }
            .max { AppVersion($0.version!)! < AppVersion($1.version!)! }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var releases: [Release] = []
        private var current: Release?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            text = ""
            if name == "entry" { current = Release(tag: "") }
            if name == "link", current != nil, let href = attributes["href"], let url = URL(string: href) {
                current?.url = url
                if let range = href.range(of: "/releases/tag/") {
                    let tag = String(href[range.upperBound...])
                    current?.tag = tag.removingPercentEncoding ?? tag
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "title": current?.title = value
            case "updated": current?.updated = value
            case "id":
                // "tag:github.com,2008:Repository/123/v1.2.3" when there is no link.
                if current?.tag.isEmpty == true, let slash = value.lastIndex(of: "/") {
                    current?.tag = String(value[value.index(after: slash)...])
                }
            case "entry":
                if let release = current, !release.tag.isEmpty { releases.append(release) }
                current = nil
            default: break
            }
            text = ""
        }
    }
}

/// A GitHub repository believed to publish an app, and why.
public struct RepositoryHint: Sendable, Hashable {
    public var repository: String
    public var tagPrefix: String?
    public var strength: MatchStrength
    public var origin: String

    /// Finds "owner/repo" and, for release downloads, the tag prefix in a
    /// GitHub URL. Ignores github.io pages and non-repository paths.
    public static func parse(_ url: URL?) -> (repository: String, tagPrefix: String?)? {
        guard let url, let host = url.host?.lowercased(), host == "github.com" || host == "www.github.com" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        let reserved: Set = ["orgs", "users", "sponsors", "apps", "marketplace", "settings", "features", "topics"]
        guard !reserved.contains(parts[0].lowercased()) else { return nil }
        let repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        var prefix: String?
        if parts.count >= 5, parts[2] == "releases", parts[3] == "download" {
            let tag = parts[4].removingPercentEncoding ?? parts[4]
            if let i = tag.firstIndex(where: \.isASCIIDigit) { prefix = String(tag[..<i]) }
        }
        return ("\(parts[0])/\(repo)", prefix)
    }
}
