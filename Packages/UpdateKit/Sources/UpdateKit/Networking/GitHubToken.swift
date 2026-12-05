import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif

/// An optional GitHub personal access token. With one, GitHub lookups use
/// the API (5,000 requests an hour instead of 60) and GitHub downloads are
/// checked against the SHA-256 digest GitHub publishes for each asset.
/// No scopes are needed; a fine-grained token with public read-only access
/// is enough.
///
/// Read from MUM_GITHUB_TOKEN or GITHUB_TOKEN, otherwise the login Keychain.
public enum GitHubToken {
    static let service = "com.badamsz.MacUpdateManager.github"
    static let account = "token"

    public static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        for key in ["MUM_GITHUB_TOKEN", "GITHUB_TOKEN"] {
            if let value = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
        }
        return keychainToken()
    }

    /// Adds the token to a request for api.github.com.
    public static func authorize(_ request: inout URLRequest, token: String?) {
        guard let token, request.url?.host == "api.github.com" else { return }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    }

    /// What GitHub says about a token: its account and hourly limit.
    public struct Status: Sendable, Equatable {
        public var login: String?
        public var limit: Int
        public var remaining: Int
    }

    public enum Failure: Error, LocalizedError {
        case rejected
        case unreachable(String)

        public var errorDescription: String? {
            switch self {
            case .rejected: "GitHub didn't accept this token."
            case let .unreachable(detail): "Couldn't reach GitHub: \(detail)"
            }
        }
    }

    /// Checks a token against GitHub (`/rate_limit`, then `/user` for the name).
    public static func verify(_ token: String, fetcher: any HTTPFetching = URLSessionFetcher()) async throws -> Status {
        struct Limits: Decodable { struct Core: Decodable { let limit: Int; let remaining: Int }; struct Resources: Decodable { let core: Core }; let resources: Resources }
        struct User: Decodable { let login: String }
        var request = URLRequest(url: URL(string: "https://api.github.com/rate_limit")!)
        authorize(&request, token: token)
        let data: Data
        let response: HTTPURLResponse
        do { (data, response) = try await fetcher.send(request) } catch { throw Failure.unreachable(error.localizedDescription) }
        guard response.statusCode != 401 else { throw Failure.rejected }
        guard (200..<300).contains(response.statusCode), let limits = try? JSONDecoder().decode(Limits.self, from: data) else {
            throw Failure.unreachable("HTTP \(response.statusCode)")
        }
        var userRequest = URLRequest(url: URL(string: "https://api.github.com/user")!)
        authorize(&userRequest, token: token)
        let login = try? await fetcher.send(userRequest).0
        return Status(login: login.flatMap { try? JSONDecoder().decode(User.self, from: $0) }?.login,
                      limit: limits.resources.core.limit, remaining: limits.resources.core.remaining)
    }

    // MARK: Keychain

    public static func keychainToken() -> String? {
        #if canImport(Security) && os(macOS)
        var item: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
        #else
        return nil
        #endif
    }

    public static func save(_ token: String) throws {
        #if canImport(Security) && os(macOS)
        delete()
        let attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                         kSecAttrAccount as String: account, kSecAttrLabel as String: "Mac Update Manager GitHub token",
                                         kSecValueData as String: Data(token.utf8)]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "Couldn't save the token in the Keychain (\(status))."])
        }
        #endif
    }

    public static func delete() {
        #if canImport(Security) && os(macOS)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        #endif
    }
}
