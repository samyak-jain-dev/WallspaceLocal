import Foundation

public actor UserCollectionStores {
    public static let maxRecents: Int = 25

    private let stateStore: AppStateStore

    public init(stateStore: AppStateStore) {
        self.stateStore = stateStore
    }

    public init(paths: StoragePaths, persistence: PersistenceStore) {
        self.stateStore = AppStateStore(paths: paths, persistence: persistence)
    }

    public func toggleLike(wallpaperID: UUID, library: LocalLibraryStore) async throws -> Bool {
        let updated = try await library.toggleLiked(id: wallpaperID)
        return updated.isLiked
    }

    public func recordApply(wallpaperID: UUID, library: LocalLibraryStore) async throws {
        _ = try await library.incrementApplyCount(id: wallpaperID)
        _ = try await stateStore.recordRecent(wallpaperID, maxRecents: Self.maxRecents)
    }

    public func recents() async -> [UUID] {
        let state = await stateStore.currentState()
        return Array(state.recentsIDs.prefix(Self.maxRecents))
    }
}
