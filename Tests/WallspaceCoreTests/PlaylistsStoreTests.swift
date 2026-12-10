import Foundation
import Testing
@testable import WallspaceCore

@Suite("PlaylistsStore Tests")
struct PlaylistsStoreTests {
    private func makeTemporaryWorkspace() throws -> (baseURL: URL, paths: StoragePaths) {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspacePlaylistsStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()
        return (baseURL, paths)
    }

    @Test("Create unlimited playlists, deduplicate items, edit, reorder, and reload")
    func testCreateUnlimitedPlaylistsCRUDAndReload() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = PlaylistsStore(paths: paths, persistence: persistence)

        let w1 = UUID()
        let w2 = UUID()
        let w3 = UUID()
        let w4 = UUID()
        let w5 = UUID()

        var created: [WallpaperPlaylist] = []
        for index in 1...12 {
            let playlist = try await store.createPlaylist(
                name: "  Playlist \(index)\n ",
                wallpaperIDs: index == 1 ? [w1, w2, w1, w3, w2] : [w1],
                rotationInterval: index == 1 ? .fifteenMinutes : .thirtyMinutes,
                isShuffleEnabled: index == 1
            )
            created.append(playlist)
        }

        let all = await store.allPlaylists()
        #expect(all.count == 12)

        let first = try #require(await store.playlist(id: created[0].id))
        #expect(first.name == "Playlist 1")
        #expect(first.wallpaperIDs == [w1, w2, w3])
        #expect(first.rotationInterval == .fifteenMinutes)
        #expect(first.isShuffleEnabled == true)

        let renamed = try await store.renamePlaylist(id: first.id, name: "  Morning Mix  ")
        #expect(renamed.name == "Morning Mix")

        let afterAddOne = try await store.addWallpaper(w4, to: first.id)
        #expect(afterAddOne.wallpaperIDs == [w1, w2, w3, w4])

        let afterAddBatch = try await store.addWallpapers([w2, w5, w5, w1], to: first.id)
        #expect(afterAddBatch.wallpaperIDs == [w1, w2, w3, w4, w5])

        let afterRemove = try await store.removeWallpaper(w3, from: first.id)
        #expect(afterRemove.wallpaperIDs == [w1, w2, w4, w5])

        let afterMoveForward = try await store.moveWallpaper(in: first.id, fromIndex: 0, toIndex: 2)
        #expect(afterMoveForward.wallpaperIDs == [w2, w4, w1, w5])

        let afterMoveBackward = try await store.moveWallpaper(in: first.id, fromIndex: 3, toIndex: 1)
        #expect(afterMoveBackward.wallpaperIDs == [w2, w5, w4, w1])

        let afterMoveSame = try await store.moveWallpaper(in: first.id, fromIndex: 1, toIndex: 1)
        #expect(afterMoveSame.wallpaperIDs == [w2, w5, w4, w1])

        let afterReorder = try await store.reorderWallpapers(in: first.id, orderedIDs: [w1, w4, w2, w5])
        #expect(afterReorder.wallpaperIDs == [w1, w4, w2, w5])

        let afterInterval = try await store.setRotationInterval(.daily, for: first.id)
        #expect(afterInterval.rotationInterval == .daily)

        let afterShuffle = try await store.setShuffleEnabled(false, for: first.id)
        #expect(afterShuffle.isShuffleEnabled == false)

        let expectedDoc = await store.currentDocument()
        let reloadedStore = PlaylistsStore(
            paths: paths,
            persistence: PersistenceStore(paths: paths, logger: logger)
        )
        let reloadedDoc = await reloadedStore.load()
        #expect(reloadedDoc == expectedDoc)
    }

    @Test("Validation errors reject bad names, missing IDs, invalid indices, and save failures leave state unchanged")
    func testValidationErrorsAndSaveFailureSafety() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = PlaylistsStore(paths: paths, persistence: persistence)

        let w1 = UUID()
        let w2 = UUID()
        let missingPlaylistID = UUID()
        let absentWallpaperID = UUID()

        #expect(PlaylistsStoreError.emptyName.errorDescription?.isEmpty == false)
        #expect(PlaylistsStoreError.playlistNotFound(missingPlaylistID).errorDescription?.isEmpty == false)
        #expect(PlaylistsStoreError.invalidIndex.errorDescription?.isEmpty == false)
        #expect(PlaylistsStoreError.wallpaperNotInPlaylist(absentWallpaperID).errorDescription?.isEmpty == false)

        await #expect(throws: PlaylistsStoreError.emptyName) {
            _ = try await store.createPlaylist(name: "   \n\t ")
        }

        let playlist = try await store.createPlaylist(name: "Valid", wallpaperIDs: [w1, w2])
        let emptyPlaylist = try await store.createPlaylist(name: "Empty")

        await #expect(throws: PlaylistsStoreError.emptyName) {
            _ = try await store.renamePlaylist(id: playlist.id, name: "  ")
        }
        await #expect(throws: PlaylistsStoreError.playlistNotFound(missingPlaylistID)) {
            _ = try await store.renamePlaylist(id: missingPlaylistID, name: "Valid")
        }
        await #expect(throws: PlaylistsStoreError.playlistNotFound(missingPlaylistID)) {
            _ = try await store.deletePlaylist(id: missingPlaylistID)
        }
        await #expect(throws: PlaylistsStoreError.playlistNotFound(missingPlaylistID)) {
            _ = try await store.addWallpaper(w1, to: missingPlaylistID)
        }
        await #expect(throws: PlaylistsStoreError.playlistNotFound(missingPlaylistID)) {
            _ = try await store.addWallpapers([w1], to: missingPlaylistID)
        }
        await #expect(throws: PlaylistsStoreError.playlistNotFound(missingPlaylistID)) {
            _ = try await store.removeWallpaper(w1, from: missingPlaylistID)
        }
        await #expect(throws: PlaylistsStoreError.wallpaperNotInPlaylist(absentWallpaperID)) {
            _ = try await store.removeWallpaper(absentWallpaperID, from: playlist.id)
        }
        await #expect(throws: PlaylistsStoreError.playlistNotFound(missingPlaylistID)) {
            _ = try await store.reorderWallpapers(in: missingPlaylistID, orderedIDs: [w1, w2])
        }
        await #expect(throws: PlaylistsStoreError.invalidIndex) {
            _ = try await store.reorderWallpapers(in: playlist.id, orderedIDs: [w1])
        }
        await #expect(throws: PlaylistsStoreError.invalidIndex) {
            _ = try await store.reorderWallpapers(in: playlist.id, orderedIDs: [w1, absentWallpaperID])
        }
        await #expect(throws: PlaylistsStoreError.invalidIndex) {
            _ = try await store.reorderWallpapers(in: playlist.id, orderedIDs: [w1, w1])
        }
        await #expect(throws: PlaylistsStoreError.playlistNotFound(missingPlaylistID)) {
            _ = try await store.moveWallpaper(in: missingPlaylistID, fromIndex: 0, toIndex: 0)
        }
        await #expect(throws: PlaylistsStoreError.invalidIndex) {
            _ = try await store.moveWallpaper(in: playlist.id, fromIndex: -1, toIndex: 0)
        }
        await #expect(throws: PlaylistsStoreError.invalidIndex) {
            _ = try await store.moveWallpaper(in: playlist.id, fromIndex: 0, toIndex: 2)
        }
        await #expect(throws: PlaylistsStoreError.invalidIndex) {
            _ = try await store.moveWallpaper(in: emptyPlaylist.id, fromIndex: 0, toIndex: 0)
        }
        await #expect(throws: PlaylistsStoreError.playlistNotFound(missingPlaylistID)) {
            _ = try await store.setRotationInterval(.oneHour, for: missingPlaylistID)
        }
        await #expect(throws: PlaylistsStoreError.playlistNotFound(missingPlaylistID)) {
            _ = try await store.setShuffleEnabled(true, for: missingPlaylistID)
        }
        await #expect(throws: PlaylistsStoreError.playlistNotFound(missingPlaylistID)) {
            _ = try await store.setActivePlaylist(missingPlaylistID, for: .combined)
        }

        let beforeSaveFailure = await store.currentDocument()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: paths.appSupportDirectory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.appSupportDirectory.path)
        }

        await #expect(throws: (any Error).self) {
            _ = try await store.renamePlaylist(id: playlist.id, name: "Should Not Commit")
        }

        let afterSaveFailure = await store.currentDocument()
        #expect(afterSaveFailure == beforeSaveFailure)
    }

    @Test("Slot exclusivity rules and playlist deletion clear matching active slots")
    func testSlotExclusivityAndDeleteClearsSlots() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = PlaylistsStore(paths: paths, persistence: persistence)

        let combined = try await store.createPlaylist(name: "Combined")
        let desktop = try await store.createPlaylist(name: "Desktop Only")
        let lockScreen = try await store.createPlaylist(name: "Lock Only")

        // Desktop-only and Lock-Screen-only can run simultaneously.
        _ = try await store.setActivePlaylist(desktop.id, for: .desktopOnly)
        _ = try await store.setActivePlaylist(lockScreen.id, for: .lockScreenOnly)
        #expect(await store.activePlaylistID(for: .desktopOnly) == desktop.id)
        #expect(await store.activePlaylistID(for: .lockScreenOnly) == lockScreen.id)
        #expect(await store.activePlaylistID(for: .combined) == nil)

        // Activating combined clears both split slots.
        let combinedDoc = try await store.setActivePlaylist(combined.id, for: .combined)
        #expect(combinedDoc.activeCombinedPlaylistID == combined.id)
        #expect(combinedDoc.activeDesktopOnlyPlaylistID == nil)
        #expect(combinedDoc.activeLockScreenOnlyPlaylistID == nil)

        // Activating desktop-only clears combined while preserving lock-screen-only.
        let desktopDoc = try await store.setActivePlaylist(desktop.id, for: .desktopOnly)
        #expect(desktopDoc.activeCombinedPlaylistID == nil)
        #expect(desktopDoc.activeDesktopOnlyPlaylistID == desktop.id)
        #expect(desktopDoc.activeLockScreenOnlyPlaylistID == nil)

        let bothSplitDoc = try await store.setActivePlaylist(lockScreen.id, for: .lockScreenOnly)
        #expect(bothSplitDoc.activeCombinedPlaylistID == nil)
        #expect(bothSplitDoc.activeDesktopOnlyPlaylistID == desktop.id)
        #expect(bothSplitDoc.activeLockScreenOnlyPlaylistID == lockScreen.id)

        // Setting nil clears only the targeted slot.
        let clearedDesktopOnly = try await store.setActivePlaylist(nil, for: .desktopOnly)
        #expect(clearedDesktopOnly.activeDesktopOnlyPlaylistID == nil)
        #expect(clearedDesktopOnly.activeLockScreenOnlyPlaylistID == lockScreen.id)

        // Activating desktop-only while lock-screen-only is already active preserves lock-screen-only.
        let reactivatedDesktopOnly = try await store.setActivePlaylist(desktop.id, for: .desktopOnly)
        #expect(reactivatedDesktopOnly.activeCombinedPlaylistID == nil)
        #expect(reactivatedDesktopOnly.activeDesktopOnlyPlaylistID == desktop.id)
        #expect(reactivatedDesktopOnly.activeLockScreenOnlyPlaylistID == lockScreen.id)

        // Activating lock-screen-only clears combined while preserving desktop-only.
        _ = try await store.setActivePlaylist(combined.id, for: .combined)
        _ = try await store.setActivePlaylist(desktop.id, for: .desktopOnly)
        _ = try await store.setActivePlaylist(lockScreen.id, for: .lockScreenOnly)
        #expect(await store.activePlaylistID(for: .combined) == nil)
        #expect(await store.activePlaylistID(for: .desktopOnly) == desktop.id)
        #expect(await store.activePlaylistID(for: .lockScreenOnly) == lockScreen.id)

        // Deleting an active playlist clears its slot without clearing sibling slots.
        let afterDeleteDesktop = try await store.deletePlaylist(id: desktop.id)
        #expect(afterDeleteDesktop.activeDesktopOnlyPlaylistID == nil)
        #expect(afterDeleteDesktop.activeLockScreenOnlyPlaylistID == lockScreen.id)
        #expect(afterDeleteDesktop.playlists.map(\.id) == [combined.id, lockScreen.id])

        _ = try await store.setActivePlaylist(combined.id, for: .combined)
        let afterDeleteCombined = try await store.deletePlaylist(id: combined.id)
        #expect(afterDeleteCombined.activeCombinedPlaylistID == nil)
        #expect(afterDeleteCombined.playlists.map(\.id) == [lockScreen.id])

        let reactivatedLockOnly = try await store.setActivePlaylist(lockScreen.id, for: .lockScreenOnly)
        #expect(reactivatedLockOnly.activeLockScreenOnlyPlaylistID == lockScreen.id)
        let afterDeleteLockScreen = try await store.deletePlaylist(id: lockScreen.id)
        #expect(afterDeleteLockScreen.activeLockScreenOnlyPlaylistID == nil)
        #expect(afterDeleteLockScreen.playlists.isEmpty)

        let reloaded = PlaylistsStore(
            paths: paths,
            persistence: PersistenceStore(paths: paths, logger: logger)
        )
        let reloadedDoc = await reloaded.load()
        #expect(reloadedDoc == afterDeleteLockScreen)
    }

    @Test("removeDeletedWallpaper prunes deleted ID from all playlists and uses no-op fast path when absent")
    func testRemoveDeletedWallpaperPrunesAllPlaylistsAndFastPaths() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = PlaylistsStore(paths: paths, persistence: persistence)

        let deletedID = UUID()
        let keepA = UUID()
        let keepB = UUID()

        // No playlists file yet; absent ID must be a no-op without writing playlists.json.
        let initialNoOp = try await store.removeDeletedWallpaper(deletedID)
        #expect(initialNoOp.playlists.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.playlistsFileURL.path))

        let p1 = try await store.createPlaylist(name: "One", wallpaperIDs: [keepA, deletedID, keepB])
        let p2 = try await store.createPlaylist(name: "Two", wallpaperIDs: [deletedID])
        let p3 = try await store.createPlaylist(name: "Three", wallpaperIDs: [keepB])

        let pruned = try await store.removeDeletedWallpaper(deletedID)
        let prunedP1 = try #require(pruned.playlists.first { $0.id == p1.id })
        let prunedP2 = try #require(pruned.playlists.first { $0.id == p2.id })
        let prunedP3 = try #require(pruned.playlists.first { $0.id == p3.id })

        #expect(prunedP1.wallpaperIDs == [keepA, keepB])
        #expect(prunedP2.wallpaperIDs.isEmpty)
        #expect(prunedP3.wallpaperIDs == [keepB])

        let reloaded = await PlaylistsStore(
            paths: paths,
            persistence: PersistenceStore(paths: paths, logger: logger)
        ).load()
        #expect(reloaded == pruned)
    }

    @Test("Concurrent playlist mutations serialize via FIFO lock without dropping updates")
    func testConcurrentMutationsSerializeCleanly() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = PlaylistsStore(paths: paths, persistence: persistence)

        let sharedPlaylist = try await store.createPlaylist(name: "Shared")
        let addedIDs = (0..<12).map { _ in UUID() }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<10 {
                group.addTask {
                    _ = try await store.createPlaylist(name: "Concurrent \(index)")
                }
            }
            for wallpaperID in addedIDs {
                group.addTask {
                    _ = try await store.addWallpaper(wallpaperID, to: sharedPlaylist.id)
                }
            }
            group.addTask {
                _ = try await store.setShuffleEnabled(true, for: sharedPlaylist.id)
            }
            group.addTask {
                _ = try await store.setRotationInterval(.fiveMinutes, for: sharedPlaylist.id)
            }
            try await group.waitForAll()
        }

        let inMemory = await store.currentDocument()
        #expect(inMemory.playlists.count == 11)

        let updatedShared = try #require(inMemory.playlists.first { $0.id == sharedPlaylist.id })
        #expect(Set(updatedShared.wallpaperIDs) == Set(addedIDs))
        #expect(updatedShared.wallpaperIDs.count == addedIDs.count)
        #expect(updatedShared.isShuffleEnabled == true)
        #expect(updatedShared.rotationInterval == .fiveMinutes)

        let onDisk = await persistence.load(PlaylistsDocument.self, from: paths.playlistsFileURL, default: .default)
        #expect(onDisk == inMemory)
    }
}
