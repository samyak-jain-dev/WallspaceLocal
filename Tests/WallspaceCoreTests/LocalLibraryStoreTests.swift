import Foundation
import Testing
@testable import WallspaceCore

private enum MockProbeError: Error, Sendable {
    case corruptFile(String)
}

private struct MockMediaMetadataProbe: MediaMetadataProbing {
    let corruptFilenames: Set<String>
    let metadataByFilename: [String: WallpaperMetadata]

    init(
        corruptFilenames: Set<String> = [],
        metadataByFilename: [String: WallpaperMetadata] = [:]
    ) {
        self.corruptFilenames = corruptFilenames
        self.metadataByFilename = metadataByFilename
    }

    func probe(url: URL) async throws -> WallpaperMetadata {
        let filename = url.lastPathComponent
        if corruptFilenames.contains(filename) {
            throw MockProbeError.corruptFile(filename)
        }
        if let custom = metadataByFilename[filename] {
            return custom
        }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        if MediaFileSupport.mediaKind(for: url) == .image {
            return WallpaperMetadata(width: 1920, height: 1080, fileSizeBytes: fileSize)
        }
        return WallpaperMetadata(
            width: 3840,
            height: 2160,
            fps: 60.0,
            durationSeconds: 12.0,
            fileSizeBytes: fileSize,
            codec: "hevc"
        )
    }
}

@Suite("LocalLibraryStore, MediaFileSupport, and UserCollectionStores Tests")
struct LocalLibraryStoreTests {
    private func makeTemporaryWorkspace() throws -> (baseURL: URL, paths: StoragePaths) {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceLocalLibraryTests-\(UUID().uuidString)", isDirectory: true)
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
        let data = Data(contents.utf8)
        try data.write(to: url)
    }

    @Test("Import copy places file in Media directory and delete removes only internal copy")
    func testCopyImportCopiesIntoManagedMediaAndDeleteRemovesOnlyInternalCopy() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: MockMediaMetadataProbe(),
            logger: logger
        )

        let sourceURL = baseURL.appendingPathComponent("External/aurora_borealis-4k.mp4", isDirectory: false)
        try writeTempFile(at: sourceURL, contents: "external-video-payload")

        let imported = try await store.importCopy(from: sourceURL, category: "Space", tags: ["aurora", "night"])

        #expect(imported.sourceKind == .copiedImport)
        #expect(imported.mediaKind == .video)
        #expect(imported.title == "Aurora Borealis 4k")
        #expect(imported.category == "Space")
        #expect(imported.tags == ["aurora", "night"])
        #expect(imported.availability == .available)

        let mediaDirCanonical = MediaFileSupport.canonicalPath(for: paths.mediaDirectory)
        #expect(imported.filePath.hasPrefix(mediaDirCanonical + "/"))
        #expect(FileManager.default.fileExists(atPath: imported.filePath))
        #expect(FileManager.default.fileExists(atPath: sourceURL.path))

        try await store.deleteItem(id: imported.id)

        let remaining = await store.allItems()
        #expect(remaining.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: imported.filePath))
        #expect(FileManager.default.fileExists(atPath: sourceURL.path))

        let reloadedStore = LocalLibraryStore(
            paths: paths,
            persistence: PersistenceStore(paths: paths, logger: logger),
            metadataProbe: MockMediaMetadataProbe(),
            logger: logger
        )
        #expect(await reloadedStore.allItems().isEmpty)
    }

    @Test("Watched folder scan skips hidden, unsupported, and corrupt files while logging probe failures")
    func testWatchedFolderScanSkipsHiddenAndUnsupportedAndCorruptFiles() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let watchedRoot = baseURL.appendingPathComponent("Watched", isDirectory: true)
        try writeTempFile(at: watchedRoot.appendingPathComponent(".DS_Store"), contents: "hidden")
        try writeTempFile(at: watchedRoot.appendingPathComponent("notes.txt"), contents: "plain text")
        try writeTempFile(at: watchedRoot.appendingPathComponent("SubNature/my_forest_clip.mp4"), contents: "valid-mp4")
        try writeTempFile(at: watchedRoot.appendingPathComponent("SubNature/corrupt.mp4"), contents: "broken-mp4")

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: MockMediaMetadataProbe(corruptFilenames: ["corrupt.mp4"]),
            logger: logger
        )

        let scanned = await store.scanWatchedFolders([watchedRoot])
        #expect(scanned.count == 1)

        let item = try #require(scanned.first)
        #expect(item.sourceKind == .watchedFolder)
        #expect(item.mediaKind == .video)
        #expect(item.category == "SubNature")
        #expect(item.title == "My Forest Clip")
        #expect(item.availability == .available)

        let logs = await logger.readLogs()
        #expect(logs.contains("[ERROR]"))
        #expect(logs.contains("corrupt.mp4"))
    }

    @Test("Deleting watched item tombstones canonical path without deleting disk file and blocks rescan import")
    func testDeleteWatchedItemHidesWithoutTouchingDiskAndSurvivesRescan() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let watchedRoot = baseURL.appendingPathComponent("Watched", isDirectory: true)
        let watchedFile = watchedRoot.appendingPathComponent("ocean_waves.mp4", isDirectory: false)
        try writeTempFile(at: watchedFile, contents: "ocean-video")

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let store = LocalLibraryStore(
            paths: paths,
            persistence: PersistenceStore(paths: paths, logger: logger),
            metadataProbe: MockMediaMetadataProbe(),
            logger: logger
        )

        let initial = await store.scanWatchedFolders([watchedRoot])
        #expect(initial.count == 1)
        let item = try #require(initial.first)
        #expect(item.category == "Custom")

        try await store.deleteItem(id: item.id)

        #expect(FileManager.default.fileExists(atPath: watchedFile.path))
        let canonicalFile = MediaFileSupport.canonicalPath(for: watchedFile)
        #expect(await store.excludedWatchedPaths() == [canonicalFile])
        #expect(await store.allItems().isEmpty)

        let freshStore = LocalLibraryStore(
            paths: paths,
            persistence: PersistenceStore(paths: paths, logger: logger),
            metadataProbe: MockMediaMetadataProbe(),
            logger: logger
        )
        #expect(await freshStore.excludedWatchedPaths() == [canonicalFile])

        let afterRescan = await freshStore.scanWatchedFolders([watchedRoot])
        #expect(afterRescan.isEmpty)
        #expect(FileManager.default.fileExists(atPath: watchedFile.path))
    }

    @Test("Missing watched file transitions to offlineMissing and recovers preserving likes and apply count")
    func testMissingWatchedFileBecomesOfflineAndRecoversPreservingLikes() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let watchedRoot = baseURL.appendingPathComponent("ExternalDrive/Wallpapers", isDirectory: true)
        let watchedFile = watchedRoot.appendingPathComponent("City/night_rain.mov", isDirectory: false)
        try writeTempFile(at: watchedFile, contents: "rain-v1")

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: MockMediaMetadataProbe(),
            logger: logger
        )
        let collections = UserCollectionStores(paths: paths, persistence: persistence)

        let initial = await store.scanWatchedFolders([watchedRoot])
        let item = try #require(initial.first)

        let likedState = try await collections.toggleLike(wallpaperID: item.id, library: store)
        #expect(likedState == true)
        try await collections.recordApply(wallpaperID: item.id, library: store)

        try FileManager.default.removeItem(at: watchedFile)
        let offlineScan = await store.scanWatchedFolders([watchedRoot])
        #expect(offlineScan.count == 1)

        let offlineItem = try #require(offlineScan.first)
        #expect(offlineItem.id == item.id)
        #expect(offlineItem.availability == .offlineMissing)
        #expect(offlineItem.isLiked == true)
        #expect(offlineItem.likesCount == 1)
        #expect(offlineItem.applyCount == 1)

        let availableOnly = await store.query(includeOffline: false)
        #expect(availableOnly.isEmpty)

        let includingOffline = await store.query(includeOffline: true)
        #expect(includingOffline.count == 1)
        #expect(includingOffline.first?.id == item.id)

        try writeTempFile(at: watchedFile, contents: "rain-v2-restored")
        let recoveredScan = await store.scanWatchedFolders([watchedRoot])
        let recoveredItem = try #require(recoveredScan.first)
        #expect(recoveredItem.id == item.id)
        #expect(recoveredItem.availability == .available)
        #expect(recoveredItem.isLiked == true)
        #expect(recoveredItem.likesCount == 1)
        #expect(recoveredItem.applyCount == 1)
    }

    @Test("Metadata editing, custom categories, and query filtering and sorting work accurately")
    func testMetadataEditAndQueryFilteringSorting() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: MockMediaMetadataProbe(),
            logger: logger
        )

        let videoA = baseURL.appendingPathComponent("Sources/alpha_horizon.mp4")
        let imageB = baseURL.appendingPathComponent("Sources/beta_peaks.png")
        let videoC = baseURL.appendingPathComponent("Sources/gamma_pulse.m4v")
        try writeTempFile(at: videoA)
        try writeTempFile(at: imageB)
        try writeTempFile(at: videoC)

        let itemA = try await store.importCopy(from: videoA, category: "Space", tags: ["nebula"])
        try await Task.sleep(for: .milliseconds(20))
        let itemB = try await store.importCopy(from: imageB, category: "Nature", tags: ["mountain"])
        try await Task.sleep(for: .milliseconds(20))
        let itemC = try await store.importCopy(from: videoC, category: "Abstract", tags: ["neon"])

        try await store.addCustomCategory("Minimalist")
        try await store.addCustomCategory("Minimalist")
        #expect(await store.customCategories() == ["Minimalist"])

        let editedB = try await store.updateMetadata(
            id: itemB.id,
            title: "Alpine Sunrise",
            category: "Minimalist",
            tags: ["peaks", "4K", "Calm"],
            isExclusive: true,
            isLockscreenExclusive: true
        )
        #expect(editedB.title == "Alpine Sunrise")
        #expect(editedB.category == "Minimalist")
        #expect(editedB.tags == ["peaks", "4K", "Calm"])
        #expect(editedB.isExclusive == true)
        #expect(editedB.isLockscreenExclusive == true)

        _ = try await store.updateMetadata(id: itemC.id, isExclusive: true, isLockscreenExclusive: false)

        // Apply counts: itemA = 3, itemC = 2, itemB = 1
        _ = try await store.incrementApplyCount(id: itemA.id)
        _ = try await store.incrementApplyCount(id: itemA.id)
        _ = try await store.incrementApplyCount(id: itemA.id)
        _ = try await store.incrementApplyCount(id: itemC.id)
        _ = try await store.incrementApplyCount(id: itemC.id)
        _ = try await store.incrementApplyCount(id: itemB.id)

        // Likes: itemB = 1 (liked), others = 0
        _ = try await store.setLiked(id: itemB.id, isLiked: true)

        // Search across title, category, and tags (case-insensitive)
        #expect(await store.query(search: "alpine").map(\.id) == [itemB.id])
        #expect(await store.query(search: "minimalist").map(\.id) == [itemB.id])
        #expect(await store.query(search: "calm").map(\.id) == [itemB.id])

        // Filters
        #expect(await store.query(category: "Space").map(\.id) == [itemA.id])
        #expect(await store.query(mediaKind: .image).map(\.id) == [itemB.id])
        #expect(await store.query(onlyExclusive: true).count == 2)
        #expect(await store.query(onlyLockscreenExclusive: true).map(\.id) == [itemB.id])

        // SortOrder checks
        let byMostApplied = await store.query(sort: .mostApplied)
        #expect(byMostApplied.map(\.id) == [itemA.id, itemC.id, itemB.id])

        let byMostLiked = await store.query(sort: .mostLiked)
        #expect(byMostLiked.first?.id == itemB.id)

        let byRecentlyAdded = await store.query(sort: .recentlyAdded)
        #expect(byRecentlyAdded.map(\.id) == [itemC.id, itemB.id, itemA.id])

        let byName = await store.query(sort: .nameAscending)
        #expect(byName.map(\.title) == ["Alpha Horizon", "Alpine Sunrise", "Gamma Pulse"])
    }

    @Test("Recents list deduplicates, moves repeated item to front, caps at 25, and persists to state.json")
    func testRecentsDedupAndCapAt25() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: MockMediaMetadataProbe(),
            logger: logger
        )
        let collections = UserCollectionStores(paths: paths, persistence: persistence)

        var ids: [UUID] = []
        for index in 0..<29 {
            let file = baseURL.appendingPathComponent("Starters/clip_\(index).mp4")
            try writeTempFile(at: file)
            let item = try await store.registerStarter(
                fileURL: file,
                title: "Clip \(index)",
                category: "Abstract",
                tags: ["starter"],
                isExclusive: false,
                isLockscreenExclusive: false
            )
            ids.append(item.id)
        }

        // Record 29 unique applies, then repeat an earlier ID (ids[10]) as the 30th apply
        for id in ids {
            try await collections.recordApply(wallpaperID: id, library: store)
        }
        let repeatedID = ids[10]
        try await collections.recordApply(wallpaperID: repeatedID, library: store)

        let recents = await collections.recents()
        #expect(recents.count == UserCollectionStores.maxRecents)
        #expect(recents.count == 25)
        #expect(recents.first == repeatedID)
        #expect(Set(recents).count == 25)

        // Verify persisted in state.json via a fresh instance and direct decode
        let reloadedCollections = UserCollectionStores(
            paths: paths,
            persistence: PersistenceStore(paths: paths, logger: logger)
        )
        #expect(await reloadedCollections.recents() == recents)

        let persistedState = await persistence.load(AppStateDocument.self, from: paths.stateFileURL, default: .default)
        #expect(persistedState.recentsIDs == recents)
    }

    @Test("Additional edge cases: starter idempotency, like floor at 0, and validation errors")
    func testAdditionalEdgeCases() async throws {
        let (baseURL, paths) = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let store = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: MockMediaMetadataProbe(),
            logger: logger
        )

        // Unsupported file extension
        let badFile = baseURL.appendingPathComponent("readme.md")
        try writeTempFile(at: badFile, contents: "text")
        await #expect(throws: LocalLibraryError.unsupportedMediaType(badFile)) {
            _ = try await store.importCopy(from: badFile)
        }

        // Empty category validation
        await #expect(throws: LocalLibraryError.emptyCategoryName) {
            try await store.addCustomCategory("   ")
        }

        // Missing item errors
        let missingID = UUID()
        await #expect(throws: LocalLibraryError.itemNotFound(missingID)) {
            try await store.deleteItem(id: missingID)
        }

        // Starter registration idempotency + setLiked floor at 0
        let starterFile = paths.startersDirectory.appendingPathComponent("ambient_flow.mp4")
        try writeTempFile(at: starterFile)
        let first = try await store.registerStarter(
            fileURL: starterFile,
            title: "Ambient Flow",
            category: "Abstract",
            tags: ["ambient"],
            isExclusive: true,
            isLockscreenExclusive: false
        )
        let second = try await store.registerStarter(
            fileURL: starterFile,
            title: "Ambient Flow",
            category: "Abstract",
            tags: ["ambient"],
            isExclusive: true,
            isLockscreenExclusive: false
        )
        #expect(first.id == second.id)
        #expect(await store.allItems().count == 1)

        let unliked = try await store.setLiked(id: first.id, isLiked: false)
        #expect(unliked.isLiked == false)
        #expect(unliked.likesCount == 0)

        let liked = try await store.setLiked(id: first.id, isLiked: true)
        let likedAgain = try await store.setLiked(id: first.id, isLiked: true)
        #expect(liked.likesCount == 1)
        #expect(likedAgain.likesCount == 1)

        // Deleting a starter removes catalog entry without deleting starter file
        try await store.deleteItem(id: first.id)
        #expect(await store.allItems().isEmpty)
        #expect(FileManager.default.fileExists(atPath: starterFile.path))
    }
}
