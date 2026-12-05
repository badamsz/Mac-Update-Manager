import Foundation
import Observation
import UpdateKit

/// Settings › GitHub: the optional token, checked with GitHub before it's
/// kept in the Keychain.
@MainActor
@Observable
final class GitHubTokenModel {
    /// A token is saved in the Keychain (environment tokens aside).
    private(set) var hasToken = GitHubToken.keychainToken() != nil
    private(set) var message: String?
    private(set) var isVerifying = false

    func save(_ token: String) async {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        isVerifying = true
        defer { isVerifying = false }
        do {
            let status = try await GitHubToken.verify(token)
            try GitHubToken.save(token)
            hasToken = true
            message = Self.describe(status, prefix: "Saved.")
        } catch {
            message = error.localizedDescription
        }
    }

    func test() async {
        guard let token = GitHubToken.current() else { return }
        isVerifying = true
        defer { isVerifying = false }
        do {
            message = Self.describe(try await GitHubToken.verify(token), prefix: "Working.")
        } catch {
            message = error.localizedDescription
        }
    }

    func remove() {
        GitHubToken.delete()
        hasToken = false
        message = "Removed. GitHub is checked without a token again."
    }

    private static func describe(_ status: GitHubToken.Status, prefix: String) -> String {
        let who = status.login.map { " Signed in as \($0)." } ?? ""
        return "\(prefix)\(who) \(status.remaining.formatted()) of \(status.limit.formatted()) API requests left this hour."
    }
}
