import Foundation

/// Loads the Homebrew cask catalog once per check and shares it between
/// the providers that need it (Homebrew, GitHub).
public actor CaskCatalogStore {
    private let load: @Sendable () async throws -> HomebrewCaskCatalog
    private var task: Task<HomebrewCaskCatalog, Error>?

    public init(cache: CachedFetcher) {
        load = {
            let (data, _) = try await cache.data(from: HomebrewCaskProvider.catalogURL, name: "homebrew-cask.json")
            return try HomebrewCaskCatalog(data: data)
        }
    }

    public init(catalog: HomebrewCaskCatalog) {
        load = { catalog }
    }

    public func catalog() async throws -> HomebrewCaskCatalog {
        if let task { return try await task.value }
        let new = Task { try await load() }
        task = new
        do {
            return try await new.value
        } catch {
            task = nil
            throw error
        }
    }
}
