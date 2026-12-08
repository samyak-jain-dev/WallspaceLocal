import Foundation
import Testing
@testable import WallspaceCore

private struct StubMetadataProbe: MediaMetadataProbing {
    func probe(url: URL) async throws -> WallpaperMetadata {
        WallpaperMetadata(
            width: 3840,
            height: 2160,
            fps: 60.0,
            durationSeconds: 10.0,
            fileSizeBytes: 1024,
            codec: "hevc"
        )
    }
}

@Suite("AppStateStore Tests")
struct AppStateStoreTests {
    private func makeTemporaryWorkspace() throws -> (baseURL: URL, paths: StoragePaths) {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceAppStateStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()
        return (baseURL, paths)
    }

    private func writeTempFile(at url: URL, contents: String = "mock-media-bytes") throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: url)
    }

    @Test("State mutations persist and reload accurately in a fresh AppStateStore")
    func testStateMutationsPersistAcrossReloads() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = AppStateStore(paths: paths, persistence: persistence)

        let desktopID = UUID()
        let lockScreenID = UUID()
        let displayOneOverride = UUID()
        let displayTwoOverride = UUID()

        _ = try await store.setGlobalDesktopWallpaper(desktopID)
        _ = try await store.setPerMonitorOverride(displayID: "display-1", wallpaperID: displayOneOverride)
        _ = try await store.setPerMonitorOverride(displayID: "display-2", wallpaperID: displayTwoOverride)
        _ = try await store.setPerMonitorOverride(displayID: "display-1", wallpaperID: nil)
        _ = try await store.setLockScreenWallpaper(lockScreenID)
        _ = try await store.setPlaybackSpeed(.onePointFive)
        _ = try await store.setPreferOriginalQuality(false)
        _ = try await store.setSyncStaticDesktopImage(false)

        let beforeClear = await store.currentState()
        #expect(beforeClear.globalDesktopWallpaperID == desktopID)
        #expect(beforeClear.perMonitorOverrides == ["display-2": displayTwoOverride])
        #expect(beforeClear.lockScreenWallpaperID == lockScreenID)
        #expect(beforeClear.playbackSpeed == .onePointFive)
        #expect(beforeClear.preferOriginalQuality == false)
        #expect(beforeClear.syncStaticDesktopImage == false)

        let freshBeforeClear = AppStateStore(
            paths: paths,
            persistence: PersistenceStore(paths: paths, logger: logger)
        )
        let reloadedBeforeClear = await freshBeforeClear.load()
        #expect(reloadedBeforeClear == beforeClear)

        let clearedState = try await store.clearPerMonitorOverrides()
        #expect(clearedState.perMonitorOverrides.isEmpty)

        let freshAfterClear = AppStateStore(
            paths: paths,
            persistence: PersistenceStore(paths: paths, logger: logger)
        )
        let reloadedAfterClear = await freshAfterClear.load()
        #expect(reloadedAfterClear.perMonitorOverrides.isEmpty)
        #expect(reloadedAfterClear.globalDesktopWallpaperID == desktopID)
        #expect(reloadedAfterClear.lockScreenWallpaperID == lockScreenID)
        #expect(reloadedAfterClear.playbackSpeed == .onePointFive)
        #expect(reloadedAfterClear.preferOriginalQuality == false)
        #expect(reloadedAfterClear.syncStaticDesktopImage == false)
    }

    @Test("Concurrent state and recents mutations never drop updates")
    func testConcurrentStateAndRecentsMutationsNeverDropUpdates() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let stateStore = AppStateStore(paths: paths, persistence: persistence)
        let collections = UserCollectionStores(stateStore: stateStore)
        let library = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: StubMetadataProbe(),
            logger: logger
        )

        var appliedIDs: [UUID] = []
        for index in 0..<4 {
            let fileURL = baseURL.appendingPathComponent("Starters/clip_\(index).mp4", isDirectory: false)
            try writeTempFile(at: fileURL)
            let item = try await library.registerStarter(
                fileURL: fileURL,
                title: "Clip \(index)",
                category: "Abstract",
                tags: [],
                isExclusive: false,
                isLockscreenExclusive: false
            )
            appliedIDs.append(item.id)
        }

        let lockScreenID = UUID()
        var expectedOverrides: [String: UUID] = [:]
        for index in 1...6 {
            expectedOverrides["display-\(index)"] = UUID()
        }
        let overridesSnapshot = expectedOverrides
        let appliedSnapshot = appliedIDs

        try await withThrowingTaskGroup(of: Void.self) { group in
            for (displayID, wallpaperID) in overridesSnapshot {
                group.addTask {
                    _ = try await stateStore.setPerMonitorOverride(displayID: displayID, wallpaperID: wallpaperID)
                }
            }
            group.addTask {
                _ = try await stateStore.setPlaybackSpeed(.onePointFive)
            }
            group.addTask {
                _ = try await stateStore.setLockScreenWallpaper(lockScreenID)
            }
            for wallpaperID in appliedSnapshot {
                group.addTask {
                    try await collections.recordApply(wallpaperID: wallpaperID, library: library)
                }
            }
            try await group.waitForAll()
        }

        let inMemoryState = await stateStore.currentState()
        #expect(inMemoryState.perMonitorOverrides == expectedOverrides)
        #expect(inMemoryState.playbackSpeed == .onePointFive)
        #expect(inMemoryState.lockScreenWallpaperID == lockScreenID)
        #expect(Set(inMemoryState.recentsIDs) == Set(appliedIDs))
        #expect(inMemoryState.recentsIDs.count == appliedIDs.count)

        let diskState = await persistence.load(AppStateDocument.self, from: paths.stateFileURL, default: .default)
        #expect(diskState == inMemoryState)
        #expect(Set(await collections.recents()) == Set(appliedIDs))
    }

    @Test("Save failure leaves cached state unchanged")
    func testSaveFailureLeavesCachedStateUnchanged() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = AppStateStore(paths: paths, persistence: persistence)

        let initial = await store.currentState()
        #expect(initial.playbackSpeed == .normal)

        // Make appSupportDirectory read-only so PersistenceStore.save cannot write the temp state file.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: paths.appSupportDirectory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.appSupportDirectory.path)
        }

        await #expect(throws: (any Error).self) {
            _ = try await store.setPlaybackSpeed(.double)
        }

        let afterFailure = await store.currentState()
        #expect(afterFailure.playbackSpeed == .normal)
    }
}
