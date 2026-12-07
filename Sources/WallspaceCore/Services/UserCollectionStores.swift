import Foundation

public actor UserCollectionStores {
    public static let maxRecents: Int = 25

    private let paths: StoragePaths
    private let persistence: PersistenceStore
    private var isMutatingState = false
    private var stateMutationWaiters: [CheckedContinuation<Void, Never>] = []

    public init(paths: StoragePaths, persistence: PersistenceStore) {
        self.paths = paths
        self.persistence = persistence
    }

    public func toggleLike(wallpaperID: UUID, library: LocalLibraryStore) async throws -> Bool {
        let items = await library.allItems()
        guard let existing = items.first(where: { $0.id == wallpaperID }) else {
            throw LocalLibraryError.itemNotFound(wallpaperID)
        }
        let updated = try await library.setLiked(id: wallpaperID, isLiked: !existing.isLiked)
        return updated.isLiked
    }

    public func recordApply(wallpaperID: UUID, library: LocalLibraryStore) async throws {
        _ = try await library.incrementApplyCount(id: wallpaperID)

        await acquireStateLock()
        defer { releaseStateLock() }

        var state = await persistence.load(AppStateDocument.self, from: paths.stateFileURL, default: .default)
        var updatedRecents = state.recentsIDs.filter { $0 != wallpaperID }
        updatedRecents.insert(wallpaperID, at: 0)
        if updatedRecents.count > Self.maxRecents {
            updatedRecents = Array(updatedRecents.prefix(Self.maxRecents))
        }
        state.recentsIDs = updatedRecents

        try await persistence.save(state, to: paths.stateFileURL)
    }

    public func recents() async -> [UUID] {
        let state = await persistence.load(AppStateDocument.self, from: paths.stateFileURL, default: .default)
        return Array(state.recentsIDs.prefix(Self.maxRecents))
    }

    private func acquireStateLock() async {
        if isMutatingState {
            await withCheckedContinuation { continuation in
                stateMutationWaiters.append(continuation)
            }
        }
        isMutatingState = true
    }

    private func releaseStateLock() {
        if !stateMutationWaiters.isEmpty {
            let next = stateMutationWaiters.removeFirst()
            next.resume()
        } else {
            isMutatingState = false
        }
    }
}
