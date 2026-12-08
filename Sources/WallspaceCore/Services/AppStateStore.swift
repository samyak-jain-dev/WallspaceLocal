import Foundation

public actor AppStateStore {
    private let paths: StoragePaths
    private let persistence: PersistenceStore
    private var state: AppStateDocument?
    private var isMutatingState = false
    private var stateWaiters: [CheckedContinuation<Void, Never>] = []

    public init(paths: StoragePaths, persistence: PersistenceStore) {
        self.paths = paths
        self.persistence = persistence
    }

    public func load() async -> AppStateDocument {
        await acquireStateLock()
        defer { releaseStateLock() }

        let loaded = await persistence.load(AppStateDocument.self, from: paths.stateFileURL, default: .default)
        self.state = loaded
        return loaded
    }

    public func currentState() async -> AppStateDocument {
        await acquireStateLock()
        defer { releaseStateLock() }

        return await ensureLoadedLocked()
    }

    public func update(_ transform: @Sendable (inout AppStateDocument) -> Void) async throws -> AppStateDocument {
        await acquireStateLock()
        defer { releaseStateLock() }

        var updated = await ensureLoadedLocked()
        transform(&updated)
        try await persistence.save(updated, to: paths.stateFileURL)
        self.state = updated
        return updated
    }

    public func setGlobalDesktopWallpaper(_ id: UUID?) async throws -> AppStateDocument {
        try await update { state in
            state.globalDesktopWallpaperID = id
        }
    }

    public func setPerMonitorOverride(displayID: String, wallpaperID: UUID?) async throws -> AppStateDocument {
        try await update { state in
            if let wallpaperID {
                state.perMonitorOverrides[displayID] = wallpaperID
            } else {
                state.perMonitorOverrides.removeValue(forKey: displayID)
            }
        }
    }

    public func clearPerMonitorOverrides() async throws -> AppStateDocument {
        try await update { state in
            state.perMonitorOverrides.removeAll()
        }
    }

    public func setLockScreenWallpaper(_ id: UUID?) async throws -> AppStateDocument {
        try await update { state in
            state.lockScreenWallpaperID = id
        }
    }

    public func setPlaybackSpeed(_ speed: PlaybackSpeed) async throws -> AppStateDocument {
        try await update { state in
            state.playbackSpeed = speed
        }
    }

    public func setPreferOriginalQuality(_ enabled: Bool) async throws -> AppStateDocument {
        try await update { state in
            state.preferOriginalQuality = enabled
        }
    }

    public func setSyncStaticDesktopImage(_ enabled: Bool) async throws -> AppStateDocument {
        try await update { state in
            state.syncStaticDesktopImage = enabled
        }
    }

    public func recordRecent(_ id: UUID, maxRecents: Int = 25) async throws -> AppStateDocument {
        let limit = max(0, maxRecents)
        return try await update { state in
            var updatedRecents = state.recentsIDs.filter { $0 != id }
            updatedRecents.insert(id, at: 0)
            if updatedRecents.count > limit {
                updatedRecents = Array(updatedRecents.prefix(limit))
            }
            state.recentsIDs = updatedRecents
        }
    }

    private func acquireStateLock() async {
        if isMutatingState {
            await withCheckedContinuation { continuation in
                stateWaiters.append(continuation)
            }
        }
        isMutatingState = true
    }

    private func releaseStateLock() {
        if !stateWaiters.isEmpty {
            let next = stateWaiters.removeFirst()
            next.resume()
        } else {
            isMutatingState = false
        }
    }

    private func ensureLoadedLocked() async -> AppStateDocument {
        if let state {
            return state
        }
        let loaded = await persistence.load(AppStateDocument.self, from: paths.stateFileURL, default: .default)
        self.state = loaded
        return loaded
    }
}
