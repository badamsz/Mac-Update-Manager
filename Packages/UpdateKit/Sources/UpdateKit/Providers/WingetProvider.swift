import Foundation

/// Asks the bundled winget-go helper (`winget-go lookup`) about apps no Mac
/// source recognises. winget lists Windows packages, so a match is only a
/// hint: its version is the Windows version, and it never decides an
/// update on its own. When the package names a GitHub repository, that
/// repository's releases are checked too (also as a hint).
public struct WingetProvider: UpdateProvider {
    public let source = UpdateSource.winget
    public let helper: URL?
    public let github: GitHubProvider?
    public let timeout: TimeInterval

    public init(helper: URL? = WingetProvider.findHelper(), github: GitHubProvider? = nil, timeout: TimeInterval = 120) {
        self.helper = helper
        self.github = github
        self.timeout = timeout
    }

    /// The helper next to this executable (Contents/Helpers holds both mum
    /// and winget-go), inside the app bundle, `$MUM_WINGET_GO`, or on PATH.
    public static func findHelper() -> URL? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let env = ProcessInfo.processInfo.environment["MUM_WINGET_GO"] { candidates.append(env) }
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            candidates.append(exe.deletingLastPathComponent().appendingPathComponent("winget-go").path)
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/winget-go").path)
        for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            candidates.append("\(dir)/winget-go")
        }
        return candidates.first { fm.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    struct Output: Decodable {
        struct Lookup: Decodable {
            let key: String
            let matches: [Match]
        }
        struct Match: Decodable {
            let id: String
            let name: String
            let version: String
            let matchedBy: String
            let publisher: String?
            let homepage: String?
            let releaseNotesUrl: String?
            let githubRepository: String?
            let githubTagPrefix: String?
        }
        let results: [Lookup]
    }

    public func check(_ inventory: Inventory) async -> ProviderReport {
        var report = ProviderReport()
        guard let helper else {
            if !inventory.apps.isEmpty {
                report.issues.append(SourceIssue(source: .winget, message: "The winget-go helper is not installed."))
            }
            return report
        }
        let apps = inventory.apps.filter { !$0.isAppleSystemApp && !$0.isAppStoreApp }
        guard !apps.isEmpty else { return report }

        let output: Output
        do {
            output = try await lookup(apps, helper: helper)
        } catch {
            report.issues.append(SourceIssue(source: .winget, message: error.localizedDescription))
            return report
        }

        let byPath = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        var githubHints: [(InstalledApp, RepositoryHint)] = []
        for result in output.results {
            guard let app = byPath[result.key],
                  // Exact name matches only: normalized names are too loose
                  // across platforms.
                  let match = result.matches.first(where: { $0.matchedBy == "name" })
            else { continue }
            report.add(VersionCandidate(
                source: .winget,
                version: match.version,
                matchStrength: .hint,
                identifier: match.id,
                pageURL: match.homepage.flatMap { URL(string: $0) },
                releaseNotesURL: match.releaseNotesUrl.flatMap { URL(string: $0) }
            ), for: app)
            if let repo = match.githubRepository {
                githubHints.append((app, RepositoryHint(repository: repo, tagPrefix: match.githubTagPrefix, strength: .hint, origin: "winget \(match.id)")))
            }
        }

        if let github, !githubHints.isEmpty {
            let extra = await github.check(hints: githubHints)
            for (id, list) in extra.candidates { report.candidates[id, default: []] += list }
            report.issues += extra.issues
        }
        return report
    }

    private func lookup(_ apps: [InstalledApp], helper: URL) async throws -> Output {
        struct Query: Encodable { let key: String; let name: String }
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("mum-winget-\(UUID().uuidString).json")
        try JSONEncoder().encode(apps.map { Query(key: $0.id, name: $0.name) }).write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        let data = try await HomebrewFormulae.run(helper.path, ["lookup", "--input", input.path, "--details", "--limit", "3"],
                                                  environment: ["WINGET_GO_BACKEND": "portable"], timeout: timeout)
        return try JSONDecoder().decode(Output.self, from: data)
    }
}
