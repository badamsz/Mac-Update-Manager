import Foundation

/// Lists a GitHub release's downloads from its public "expanded assets"
/// page (no API token) and picks the one for this Mac.
public struct GitHubAssets: Sendable {
    public let fetcher: any HTTPFetching

    public init(fetcher: any HTTPFetching) {
        self.fetcher = fetcher
    }

    public func assets(repository: String, tag: String) async throws -> [URL] {
        let escapedTag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag
        guard let url = URL(string: "https://github.com/\(repository)/releases/expanded_assets/\(escapedTag)") else {
            throw URLError(.badURL)
        }
        let html = String(decoding: try await fetcher.data(from: url), as: UTF8.self)
        return Self.parse(html: html, repository: repository)
    }

    static func parse(html: String, repository: String) -> [URL] {
        var urls: [URL] = []
        var seen = Set<String>()
        let marker = "href=\""
        var rest = Substring(html)
        while let start = rest.range(of: marker) {
            rest = rest[start.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { break }
            let href = String(rest[..<end])
            rest = rest[end...]
            guard href.lowercased().hasPrefix("/\(repository.lowercased())/releases/download/"),
                  !seen.contains(href),
                  let url = URL(string: "https://github.com" + href)
            else { continue }
            seen.insert(href)
            urls.append(url)
        }
        return urls
    }

    /// The asset for a Mac with this CPU, or nil when none looks like one.
    public static func pick(_ assets: [URL], architecture: String = ElectronProvider.hostArchitecture) -> URL? {
        let rejected = ["win", "windows", ".exe", ".msi", "linux", ".appimage", ".deb", ".rpm", ".flatpak", ".snap",
                        "android", ".apk", "ios", ".blockmap", ".sig", ".asc", ".sha256", ".sha512", "checksum",
                        "symbols", "dsym", "source", "src.", ".yml", ".json", ".txt"]
        let macWords = ["mac", "macos", "darwin", "osx", "apple", "universal"]
        let other = architecture == "arm64" ? ["x64", "x86_64", "intel", "amd64"] : ["arm64", "aarch64", "apple-silicon"]

        func score(_ url: URL) -> Int? {
            let name = url.lastPathComponent.lowercased()
            guard let kind = ArchiveKind.guess(name), kind != .tarBZ2 else { return nil }
            if rejected.contains(where: { name.contains($0) }) && !macWords.contains(where: { name.contains($0) }) { return nil }
            if name.contains(".exe") || name.contains(".msi") { return nil }
            var s = 0
            if macWords.contains(where: { name.contains($0) }) { s += 4 }
            if name.contains(architecture) || (architecture == "arm64" && name.contains("aarch64")) { s += 3 }
            else if name.contains("universal") { s += 2 }
            else if other.contains(where: { name.contains($0) }) { s -= 5 }
            switch kind {
            case .dmg: s += 2
            case .zip: s += 1
            case .pkg: s += 0
            default: s -= 1
            }
            return s
        }
        return assets.compactMap { url in score(url).map { (url, $0) } }
            .filter { $0.1 >= 0 }
            .max { $0.1 < $1.1 }?.0
    }
}
