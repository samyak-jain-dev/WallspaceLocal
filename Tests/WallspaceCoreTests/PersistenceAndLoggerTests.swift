import Foundation
import Testing
@testable import WallspaceCore

@Suite("StoragePaths, PersistenceStore, and AppLogger Tests")
struct PersistenceAndLoggerTests {
    private func makeTemporaryPaths() throws -> (baseURL: URL, paths: StoragePaths) {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceLocalTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        return (baseURL, StoragePaths.temporary(baseURL: baseURL))
    }

    @Test("Atomic save and load round-trip preserves populated AppStateDocument")
    func testAtomicSaveAndLoadRoundTrip() async throws {
        let (baseURL, paths) = try makeTemporaryPaths()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        try paths.ensureDirectoriesExist()
        let logger = AppLogger(logFileURL: paths.logFileURL)
        let store = PersistenceStore(paths: paths, logger: logger)

        let wallpaperA = UUID()
        let wallpaperB = UUID()
        let populated = AppStateDocument(
            schemaVersion: 1,
            globalDesktopWallpaperID: wallpaperA,
            perMonitorOverrides: ["display-main": wallpaperB],
            lockScreenWallpaperID: wallpaperB,
            recentsIDs: [wallpaperA, wallpaperB],
            playbackSpeed: .onePointFive,
            preferOriginalQuality: false,
            syncStaticDesktopImage: false,
            showMenuBarIcon: false,
            keepRunningInMenuBar: true,
            cacheAutoClearIntervalDays: 7,
            dayNight: DayNightConfig(
                isEnabled: true,
                dayWallpaperID: wallpaperA,
                nightWallpaperID: wallpaperB,
                dayStartMinutes: 420,
                nightStartMinutes: 1140,
                applyToDesktop: true,
                applyToLockScreen: true
            ),
            lightDark: LightDarkConfig(
                isEnabled: true,
                lightWallpaperID: wallpaperA,
                darkWallpaperID: wallpaperB,
                applyToDesktop: false,
                applyToLockScreen: true
            ),
            autoPause: AutoPauseSettings(
                pauseOnFullscreen: true,
                pauseOnMaximizedWindow: true,
                pauseOnLowPowerMode: false,
                alwaysPauseOnBattery: true,
                pauseBelowBatteryPercent: 25,
                pausePlaylistsOnAutoPause: true
            ),
            watchedFolders: ["/Users/test/Movies/Wallpapers"]
        )

        try await store.save(populated, to: paths.stateFileURL)
        let reloaded = await store.load(AppStateDocument.self, from: paths.stateFileURL, default: .default)
        #expect(reloaded == populated)

        var updated = populated
        updated.cacheAutoClearIntervalDays = 30
        try await store.save(updated, to: paths.stateFileURL)
        let reloadedUpdated = await store.load(AppStateDocument.self, from: paths.stateFileURL, default: .default)
        #expect(reloadedUpdated == updated)
    }

    @Test("Corrupt JSON recovery backs up corrupt bytes, logs error, and returns default")
    func testCorruptJSONRecoveryCreatesBackup() async throws {
        let (baseURL, paths) = try makeTemporaryPaths()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        try paths.ensureDirectoriesExist()
        let corruptText = "{broken json"
        let corruptData = try #require(corruptText.data(using: .utf8))
        try corruptData.write(to: paths.stateFileURL)

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let store = PersistenceStore(paths: paths, logger: logger)

        let loaded = await store.load(AppStateDocument.self, from: paths.stateFileURL, default: .default)
        #expect(loaded == .default)

        let parentContents = try FileManager.default.contentsOfDirectory(
            at: paths.stateFileURL.deletingLastPathComponent(),
            includingPropertiesForKeys: nil
        )
        let backups = parentContents.filter { $0.lastPathComponent.hasPrefix("state.json.corrupt.") }
        #expect(backups.count == 1)

        let backupURL = try #require(backups.first)
        let backupData = try Data(contentsOf: backupURL)
        #expect(backupData == corruptData)

        let logs = await logger.readLogs()
        #expect(logs.contains("[ERROR]"))
    }

    @Test("Missing file returns default without creating backup or error log")
    func testMissingFileReturnsDefaultWithoutCreatingBackup() async throws {
        let (baseURL, paths) = try makeTemporaryPaths()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        try paths.ensureDirectoriesExist()
        let logger = AppLogger(logFileURL: paths.logFileURL)
        let store = PersistenceStore(paths: paths, logger: logger)

        let loaded = await store.load(AppStateDocument.self, from: paths.stateFileURL, default: .default)
        #expect(loaded == .default)

        let parentContents = try FileManager.default.contentsOfDirectory(
            at: paths.stateFileURL.deletingLastPathComponent(),
            includingPropertiesForKeys: nil
        )
        let backups = parentContents.filter { $0.lastPathComponent.contains(".corrupt.") }
        #expect(backups.isEmpty)

        let logs = await logger.readLogs()
        #expect(logs.isEmpty)
    }

    @Test("AppLogger writes, rotates cleanly at byte cap, and clears")
    func testLoggerWritesRotatesAtCapAndClears() async throws {
        let (baseURL, paths) = try makeTemporaryPaths()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        try paths.ensureDirectoriesExist()
        let maxBytes = 512
        let logger = AppLogger(logFileURL: paths.logFileURL, maxBytes: maxBytes)

        for index in 1...25 {
            await logger.log(.info, category: "LoggerTest", "Entry number \(index) with enough padding text")
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: paths.logFileURL.path)
        let fileSize = try #require(attributes[.size] as? Int)
        #expect(fileSize <= maxBytes)
        #expect(fileSize > 0)

        let contents = await logger.readLogs()
        #expect(contents.contains("Entry number 25 with enough padding text"))

        try await logger.clearLogs()
        let clearedContents = await logger.readLogs()
        #expect(clearedContents.isEmpty)
    }
}
