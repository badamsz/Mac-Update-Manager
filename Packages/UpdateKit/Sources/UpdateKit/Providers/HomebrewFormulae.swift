import Foundation

/// Reads `brew info --json=v2 --installed` (see `Homebrew.installedFormulae`).
public enum HomebrewFormulae {
    public static func parse(_ data: Data) throws -> [CLIToolResult] {
        struct Info: Decodable {
            struct Formula: Decodable {
                struct Versions: Decodable { let stable: String? }
                struct Installed: Decodable { let version: String }
                let name: String
                let desc: String?
                let homepage: String?
                let versions: Versions
                let revision: Int?
                let installed: [Installed]
                let pinned: Bool?
                let outdated: Bool?
            }
            let formulae: [Formula]
        }
        let info = try JSONDecoder().decode(Info.self, from: data)
        return info.formulae.compactMap { f in
            guard let installed = f.installed.last?.version else { return nil }
            var latest = f.versions.stable ?? installed
            if let revision = f.revision, revision > 0 { latest += "_\(revision)" }
            return CLIToolResult(
                name: f.name,
                installedVersion: installed,
                latestVersion: latest,
                isOutdated: f.outdated ?? (installed != latest),
                isPinned: f.pinned ?? false,
                summary: f.desc,
                homepage: f.homepage.flatMap { URL(string: $0) }
            )
        }.sorted { $0.name < $1.name }
    }
}
