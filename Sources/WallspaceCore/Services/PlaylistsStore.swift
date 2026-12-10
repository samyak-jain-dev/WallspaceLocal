import Foundation

public enum PlaylistsStoreError: Error, LocalizedError, Equatable, Sendable {
    case emptyName
    case playlistNotFound(UUID)
    case invalidIndex
    case wallpaperNotInPlaylist(UUID)

    public var errorDescription: String? {
        switch self {
        case .emptyName:
            return "Playlist name cannot be empty."
        case .playlistNotFound(let id):
            return "Playlist \(id.uuidString) was not found."
        case .invalidIndex:
            return "Playlist item index or order is invalid."
        case .wallpaperNotInPlaylist(let id):
            return "Wallpaper \(id.uuidString) is not in the playlist."
        }
    }
}

public actor PlaylistsStore {
    private let paths: StoragePaths
    private let persistence: PersistenceStore
    private var document: PlaylistsDocument?
    private var isMutatingDocument = false
    private var documentWaiters: [CheckedContinuation<Void, Never>] = []

    public init(paths: StoragePaths, persistence: PersistenceStore) {
        self.paths = paths
        self.persistence = persistence
    }

    public func load() async -> PlaylistsDocument {
        await acquireLock()
        defer { releaseLock() }

        let loaded = await persistence.load(PlaylistsDocument.self, from: paths.playlistsFileURL, default: .default)
        self.document = loaded
        return loaded
    }

    public func currentDocument() async -> PlaylistsDocument {
        await acquireLock()
        defer { releaseLock() }

        return await ensureLoadedLocked()
    }

    public func allPlaylists() async -> [WallpaperPlaylist] {
        await currentDocument().playlists
    }

    public func playlist(id: UUID) async -> WallpaperPlaylist? {
        await currentDocument().playlists.first { $0.id == id }
    }

    public func activePlaylistID(for slot: PlaylistSlot) async -> UUID? {
        let current = await currentDocument()
        switch slot {
        case .combined:
            return current.activeCombinedPlaylistID
        case .desktopOnly:
            return current.activeDesktopOnlyPlaylistID
        case .lockScreenOnly:
            return current.activeLockScreenOnlyPlaylistID
        }
    }

    public func createPlaylist(
        name: String,
        wallpaperIDs: [UUID] = [],
        rotationInterval: PlaylistRotationInterval = .thirtyMinutes,
        isShuffleEnabled: Bool = false
    ) async throws -> WallpaperPlaylist {
        let trimmedName = try validatePlaylistName(name)
        let deduplicatedIDs = deduplicatedUUIDs(wallpaperIDs)

        return try await mutateDocument { updated in
            let wholeSecondTimestamp = floor(Date().timeIntervalSince1970)
            let playlist = WallpaperPlaylist(
                name: trimmedName,
                wallpaperIDs: deduplicatedIDs,
                rotationInterval: rotationInterval,
                isShuffleEnabled: isShuffleEnabled,
                createdAt: Date(timeIntervalSince1970: wholeSecondTimestamp)
            )
            updated.playlists.append(playlist)
            return playlist
        }
    }

    public func renamePlaylist(id: UUID, name: String) async throws -> WallpaperPlaylist {
        let trimmedName = try validatePlaylistName(name)

        return try await updatePlaylist(id: id) { playlist in
            playlist.name = trimmedName
        }
    }

    public func deletePlaylist(id: UUID) async throws -> PlaylistsDocument {
        try await mutateDocument { updated in
            guard let index = updated.playlists.firstIndex(where: { $0.id == id }) else {
                throw PlaylistsStoreError.playlistNotFound(id)
            }
            updated.playlists.remove(at: index)
            if updated.activeCombinedPlaylistID == id {
                updated.activeCombinedPlaylistID = nil
            }
            if updated.activeDesktopOnlyPlaylistID == id {
                updated.activeDesktopOnlyPlaylistID = nil
            }
            if updated.activeLockScreenOnlyPlaylistID == id {
                updated.activeLockScreenOnlyPlaylistID = nil
            }
            return updated
        }
    }

    public func addWallpapers(_ wallpaperIDs: [UUID], to playlistID: UUID) async throws -> WallpaperPlaylist {
        try await updatePlaylist(id: playlistID) { playlist in
            var seen = Set(playlist.wallpaperIDs)
            for wallpaperID in wallpaperIDs where seen.insert(wallpaperID).inserted {
                playlist.wallpaperIDs.append(wallpaperID)
            }
        }
    }

    public func addWallpaper(_ wallpaperID: UUID, to playlistID: UUID) async throws -> WallpaperPlaylist {
        try await addWallpapers([wallpaperID], to: playlistID)
    }

    public func removeWallpaper(_ wallpaperID: UUID, from playlistID: UUID) async throws -> WallpaperPlaylist {
        try await updatePlaylist(id: playlistID) { playlist in
            guard playlist.wallpaperIDs.contains(wallpaperID) else {
                throw PlaylistsStoreError.wallpaperNotInPlaylist(wallpaperID)
            }
            playlist.wallpaperIDs.removeAll { $0 == wallpaperID }
        }
    }

    public func reorderWallpapers(in playlistID: UUID, orderedIDs: [UUID]) async throws -> WallpaperPlaylist {
        try await updatePlaylist(id: playlistID) { playlist in
            guard Set(orderedIDs) == Set(playlist.wallpaperIDs),
                  orderedIDs.count == playlist.wallpaperIDs.count else {
                throw PlaylistsStoreError.invalidIndex
            }
            playlist.wallpaperIDs = deduplicatedUUIDs(orderedIDs)
        }
    }

    public func moveWallpaper(in playlistID: UUID, fromIndex: Int, toIndex: Int) async throws -> WallpaperPlaylist {
        try await updatePlaylist(id: playlistID) { playlist in
            let count = playlist.wallpaperIDs.count
            guard fromIndex >= 0, fromIndex < count, toIndex >= 0, toIndex < count else {
                throw PlaylistsStoreError.invalidIndex
            }
            guard fromIndex != toIndex else {
                return
            }
            let moved = playlist.wallpaperIDs.remove(at: fromIndex)
            playlist.wallpaperIDs.insert(moved, at: toIndex)
        }
    }

    public func setRotationInterval(
        _ interval: PlaylistRotationInterval,
        for playlistID: UUID
    ) async throws -> WallpaperPlaylist {
        try await updatePlaylist(id: playlistID) { playlist in
            playlist.rotationInterval = interval
        }
    }

    public func setShuffleEnabled(_ enabled: Bool, for playlistID: UUID) async throws -> WallpaperPlaylist {
        try await updatePlaylist(id: playlistID) { playlist in
            playlist.isShuffleEnabled = enabled
        }
    }

    public func setActivePlaylist(_ playlistID: UUID?, for slot: PlaylistSlot) async throws -> PlaylistsDocument {
        try await mutateDocument { updated in
            if let playlistID {
                guard updated.playlists.contains(where: { $0.id == playlistID }) else {
                    throw PlaylistsStoreError.playlistNotFound(playlistID)
                }
                switch slot {
                case .combined:
                    updated.activeCombinedPlaylistID = playlistID
                    updated.activeDesktopOnlyPlaylistID = nil
                    updated.activeLockScreenOnlyPlaylistID = nil
                case .desktopOnly:
                    updated.activeDesktopOnlyPlaylistID = playlistID
                    updated.activeCombinedPlaylistID = nil
                case .lockScreenOnly:
                    updated.activeLockScreenOnlyPlaylistID = playlistID
                    updated.activeCombinedPlaylistID = nil
                }
            } else {
                switch slot {
                case .combined:
                    updated.activeCombinedPlaylistID = nil
                case .desktopOnly:
                    updated.activeDesktopOnlyPlaylistID = nil
                case .lockScreenOnly:
                    updated.activeLockScreenOnlyPlaylistID = nil
                }
            }
            return updated
        }
    }

    public func removeDeletedWallpaper(_ wallpaperID: UUID) async throws -> PlaylistsDocument {
        await acquireLock()
        defer { releaseLock() }

        var updated = await ensureLoadedLocked()
        var didModify = false
        for index in updated.playlists.indices {
            let originalCount = updated.playlists[index].wallpaperIDs.count
            updated.playlists[index].wallpaperIDs.removeAll { $0 == wallpaperID }
            if updated.playlists[index].wallpaperIDs.count != originalCount {
                didModify = true
            }
        }

        guard didModify else {
            return updated
        }

        try await persistence.save(updated, to: paths.playlistsFileURL)
        self.document = updated
        return updated
    }

    private func updatePlaylist(
        id: UUID,
        _ transform: (inout WallpaperPlaylist) throws -> Void
    ) async throws -> WallpaperPlaylist {
        try await mutateDocument { updated in
            guard let index = updated.playlists.firstIndex(where: { $0.id == id }) else {
                throw PlaylistsStoreError.playlistNotFound(id)
            }
            try transform(&updated.playlists[index])
            return updated.playlists[index]
        }
    }

    private func mutateDocument<Result: Sendable>(
        _ transform: (inout PlaylistsDocument) throws -> Result
    ) async throws -> Result {
        await acquireLock()
        defer { releaseLock() }

        var updated = await ensureLoadedLocked()
        let result = try transform(&updated)
        try await persistence.save(updated, to: paths.playlistsFileURL)
        self.document = updated
        return result
    }

    private func validatePlaylistName(_ rawName: String) throws -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PlaylistsStoreError.emptyName
        }
        return trimmed
    }

    private func deduplicatedUUIDs(_ ids: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return ids.filter { seen.insert($0).inserted }
    }

    private func acquireLock() async {
        if isMutatingDocument {
            await withCheckedContinuation { continuation in
                documentWaiters.append(continuation)
            }
        }
        isMutatingDocument = true
    }

    private func releaseLock() {
        if !documentWaiters.isEmpty {
            let next = documentWaiters.removeFirst()
            next.resume()
        } else {
            isMutatingDocument = false
        }
    }

    private func ensureLoadedLocked() async -> PlaylistsDocument {
        if let document {
            return document
        }
        let loaded = await persistence.load(PlaylistsDocument.self, from: paths.playlistsFileURL, default: .default)
        self.document = loaded
        return loaded
    }
}
