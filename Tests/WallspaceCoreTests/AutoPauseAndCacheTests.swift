import AVFoundation
import Foundation
import Testing
@testable import WallspaceCore

private actor RecordingAutoPauseHandler: AutoPauseApplying {
    private(set) var appliedSnapshots: [AutoPauseStateSnapshot] = []

    func applyAutoPauseState(_ snapshot: AutoPauseStateSnapshot) async {
        appliedSnapshots.append(snapshot)
    }

    func count() -> Int {
        appliedSnapshots.count
    }

    func latest() -> AutoPauseStateSnapshot? {
        appliedSnapshots.last
    }
}

@Suite("AutoPauseCoordinator, CacheManager Auto-Clear, and Starter Force Regeneration Tests")
struct AutoPauseAndCacheTests {
    private func makeWorkspace() throws -> (baseURL: URL, paths: StoragePaths) {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceAutoPauseCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()
        return (baseURL, paths)
    }

    @Test("Power auto-pause evaluation truth table and reason labels")
    func testAutoPausePowerEvaluationTruthTable() {
        let aggressiveSettings = AutoPauseSettings(
            pauseOnFullscreen: true,
            pauseOnMaximizedWindow: false,
            pauseOnLowPowerMode: true,
            alwaysPauseOnBattery: true,
            pauseBelowBatteryPercent: 99,
            pausePlaylistsOnAutoPause: false
        )

        // AC desktop Mac (nil battery) never power-pauses when Low Power Mode is off.
        #expect(AutoPauseCoordinator.evaluatePowerAutoPause(power: .acDesktop, settings: aggressiveSettings) == false)

        // Clamping battery percent bounds to 0...100.
        let clampedLow = PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: -12)
        let clampedHigh = PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: 145)
        #expect(clampedLow.batteryPercent == 0)
        #expect(clampedHigh.batteryPercent == 100)
        #expect(PowerStatusSnapshot.acDesktop.batteryPercent == nil)

        // Low Power Mode triggers if and only if pauseOnLowPowerMode is true.
        let lowPowerDesktop = PowerStatusSnapshot(isLowPowerModeEnabled: true, isOnBattery: false, batteryPercent: nil)
        #expect(AutoPauseCoordinator.evaluatePowerAutoPause(power: lowPowerDesktop, settings: .default) == true)
        var disabledLowPower = AutoPauseSettings.default
        disabledLowPower.pauseOnLowPowerMode = false
        #expect(AutoPauseCoordinator.evaluatePowerAutoPause(power: lowPowerDesktop, settings: disabledLowPower) == false)

        // alwaysPauseOnBattery triggers only when actually on battery.
        var batteryOnlySettings = AutoPauseSettings.default
        batteryOnlySettings.alwaysPauseOnBattery = true
        batteryOnlySettings.pauseBelowBatteryPercent = 0
        let acWithBattery = PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: false, batteryPercent: 50)
        let discharging50 = PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: 50)
        #expect(AutoPauseCoordinator.evaluatePowerAutoPause(power: acWithBattery, settings: batteryOnlySettings) == false)
        #expect(AutoPauseCoordinator.evaluatePowerAutoPause(power: discharging50, settings: batteryOnlySettings) == true)

        // Threshold check: strictly less than pauseBelowBatteryPercent on battery, disabled at 0 or on AC.
        let thresholdSettings = AutoPauseSettings(
            pauseOnFullscreen: true,
            pauseOnMaximizedWindow: false,
            pauseOnLowPowerMode: false,
            alwaysPauseOnBattery: false,
            pauseBelowBatteryPercent: 20,
            pausePlaylistsOnAutoPause: false
        )
        let battery19 = PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: 19)
        let battery20 = PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: 20)
        let ac10 = PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: false, batteryPercent: 10)
        let batteryNil = PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: nil)
        #expect(AutoPauseCoordinator.evaluatePowerAutoPause(power: battery19, settings: thresholdSettings) == true)
        #expect(AutoPauseCoordinator.evaluatePowerAutoPause(power: battery20, settings: thresholdSettings) == false)
        #expect(AutoPauseCoordinator.evaluatePowerAutoPause(power: ac10, settings: thresholdSettings) == false)
        #expect(AutoPauseCoordinator.evaluatePowerAutoPause(power: batteryNil, settings: thresholdSettings) == false)

        var zeroThresholdSettings = thresholdSettings
        zeroThresholdSettings.pauseBelowBatteryPercent = 0
        let battery1 = PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: 1)
        #expect(AutoPauseCoordinator.evaluatePowerAutoPause(power: battery1, settings: zeroThresholdSettings) == false)

        // Ordered activeReasons and plain-English labels (zero em dashes).
        let combinedSettings = AutoPauseSettings(
            pauseOnFullscreen: true,
            pauseOnMaximizedWindow: false,
            pauseOnLowPowerMode: true,
            alwaysPauseOnBattery: true,
            pauseBelowBatteryPercent: 20,
            pausePlaylistsOnAutoPause: true
        )
        let combinedPower = PowerStatusSnapshot(isLowPowerModeEnabled: true, isOnBattery: true, batteryPercent: 15)
        let combinedSnapshot = AutoPauseCoordinator.evaluateSnapshot(
            settings: combinedSettings,
            userPausedAll: true,
            powerStatus: combinedPower,
            rawFullscreenDisplays: ["display-1", "display-2"]
        )
        #expect(combinedSnapshot.activeReasons == [
            .userPaused,
            .lowPowerMode,
            .onBattery,
            .lowBattery(percent: 15, threshold: 20),
            .fullscreenDisplays(count: 2)
        ])
        for reason in combinedSnapshot.activeReasons {
            #expect(!reason.label.isEmpty)
            #expect(!reason.label.contains("\u{2014}"))
        }
    }

    @Test("Display pause formula and playlist pause gating")
    func testAutoPauseDisplayFormulaAndPlaylistPauseFlag() {
        // Per-display fullscreen pause affects only the fullscreen display, not others.
        let fullscreenOnly = AutoPauseCoordinator.evaluateSnapshot(
            settings: .default,
            userPausedAll: false,
            powerStatus: .acDesktop,
            rawFullscreenDisplays: ["1"]
        )
        #expect(fullscreenOnly.isDisplayPaused("1") == true)
        #expect(fullscreenOnly.isDisplayPaused("2") == false)
        #expect(fullscreenOnly.isEffectivelyPausedAll == false)
        #expect(fullscreenOnly.isAutoPausedAnywhere == true)
        #expect(fullscreenOnly.shouldPausePlaylists == false)
        #expect(fullscreenOnly.activeReasons == [.fullscreenDisplays(count: 1)])

        // Turning off pauseOnFullscreen clears fullscreenAutoPausedDisplays even if rawFullscreenDisplays has IDs.
        var fullscreenDisabled = AutoPauseSettings.default
        fullscreenDisabled.pauseOnFullscreen = false
        fullscreenDisabled.pausePlaylistsOnAutoPause = true
        let ignoredFullscreen = AutoPauseCoordinator.evaluateSnapshot(
            settings: fullscreenDisabled,
            userPausedAll: false,
            powerStatus: .acDesktop,
            rawFullscreenDisplays: ["1"]
        )
        #expect(ignoredFullscreen.fullscreenAutoPausedDisplays.isEmpty)
        #expect(ignoredFullscreen.isDisplayPaused("1") == false)
        #expect(ignoredFullscreen.isAutoPausedAnywhere == false)
        #expect(ignoredFullscreen.shouldPausePlaylists == false)
        #expect(ignoredFullscreen.activeReasons.isEmpty)

        // Enabling pausePlaylistsOnAutoPause pauses playlists during fullscreen or power auto-pause.
        var pausePlaylistsSettings = AutoPauseSettings.default
        pausePlaylistsSettings.pausePlaylistsOnAutoPause = true
        let fullscreenWithPlaylistPause = AutoPauseCoordinator.evaluateSnapshot(
            settings: pausePlaylistsSettings,
            userPausedAll: false,
            powerStatus: .acDesktop,
            rawFullscreenDisplays: ["1"]
        )
        #expect(fullscreenWithPlaylistPause.shouldPausePlaylists == true)

        let lowPowerWithDefault = AutoPauseCoordinator.evaluateSnapshot(
            settings: .default,
            userPausedAll: false,
            powerStatus: PowerStatusSnapshot(isLowPowerModeEnabled: true, isOnBattery: false, batteryPercent: nil),
            rawFullscreenDisplays: []
        )
        #expect(lowPowerWithDefault.powerAutoPausedAll == true)
        #expect(lowPowerWithDefault.isDisplayPaused("2") == true)
        #expect(lowPowerWithDefault.shouldPausePlaylists == false)

        let lowPowerWithPlaylistPause = AutoPauseCoordinator.evaluateSnapshot(
            settings: pausePlaylistsSettings,
            userPausedAll: false,
            powerStatus: PowerStatusSnapshot(isLowPowerModeEnabled: true, isOnBattery: false, batteryPercent: nil),
            rawFullscreenDisplays: []
        )
        #expect(lowPowerWithPlaylistPause.shouldPausePlaylists == true)

        // User pause alone pauses all displays but never triggers shouldPausePlaylists.
        let userPauseOnly = AutoPauseCoordinator.evaluateSnapshot(
            settings: pausePlaylistsSettings,
            userPausedAll: true,
            powerStatus: .acDesktop,
            rawFullscreenDisplays: []
        )
        #expect(userPauseOnly.isEffectivelyPausedAll == true)
        #expect(userPauseOnly.isDisplayPaused("1") == true)
        #expect(userPauseOnly.isDisplayPaused("2") == true)
        #expect(userPauseOnly.isAutoPausedAnywhere == false)
        #expect(userPauseOnly.shouldPausePlaylists == false)
        #expect(userPauseOnly.activeReasons == [.userPaused])
    }

    @Test("AutoPauseCoordinator deduplicates identical updates, toggles user pause, and ignores post-stop updates")
    func testAutoPauseCoordinatorDeduplicationAndStop() async {
        let coordinator = AutoPauseCoordinator()
        let handler = RecordingAutoPauseHandler()

        let started = await coordinator.start(
            settings: .default,
            initialPowerStatus: .acDesktop,
            initialFullscreenDisplays: [],
            applyHandler: handler
        )
        #expect(started.isEffectivelyPausedAll == false)
        #expect(await handler.count() == 1)

        // Duplicate updates do not trigger applyHandler.
        _ = await coordinator.updatePowerStatus(.acDesktop)
        _ = await coordinator.updateFullscreenDisplays([])
        _ = await coordinator.setUserPausedAll(false)
        _ = await coordinator.updateSettings(.default)
        #expect(await handler.count() == 1)

        // Real state changes trigger applyHandler once per distinct snapshot.
        let fsSnapshot = await coordinator.updateFullscreenDisplays(["display-1"])
        #expect(fsSnapshot.fullscreenAutoPausedDisplays == ["display-1"])
        #expect(await handler.count() == 2)

        _ = await coordinator.updateFullscreenDisplays(["display-1"])
        #expect(await handler.count() == 2)

        // toggleUserPausedAll flips state cleanly.
        let pausedByUser = await coordinator.toggleUserPausedAll()
        #expect(pausedByUser.userPausedAll == true)
        #expect(pausedByUser.isEffectivelyPausedAll == true)
        #expect(await handler.count() == 3)

        let resumedByUser = await coordinator.toggleUserPausedAll()
        #expect(resumedByUser.userPausedAll == false)
        #expect(await handler.count() == 4)

        // Setting pauseOnFullscreen = false drops fullscreen pause; subsequent raw fullscreen updates deduplicate.
        var noFullscreenSettings = AutoPauseSettings.default
        noFullscreenSettings.pauseOnFullscreen = false
        let afterDisabledFS = await coordinator.updateSettings(noFullscreenSettings)
        #expect(afterDisabledFS.fullscreenAutoPausedDisplays.isEmpty)
        #expect(await handler.count() == 5)

        _ = await coordinator.updateFullscreenDisplays(["display-1", "display-2"])
        #expect(await handler.count() == 5)

        // Re-enable pauseOnFullscreen + pause user, then stop().
        _ = await coordinator.updateSettings(.default)
        _ = await coordinator.setUserPausedAll(true)
        let countBeforeStop = await handler.count()
        #expect(countBeforeStop == 7)

        await coordinator.stop()
        let afterStopState = await coordinator.currentSnapshot()
        #expect(afterStopState.fullscreenAutoPausedDisplays.isEmpty)
        #expect(afterStopState.userPausedAll == false)

        // Post-stop updates must be ignored (no applyHandler call, no transient mutation).
        let postStopPower = await coordinator.updatePowerStatus(
            PowerStatusSnapshot(isLowPowerModeEnabled: true, isOnBattery: true, batteryPercent: 5)
        )
        let postStopFullscreen = await coordinator.updateFullscreenDisplays(["display-99"])
        let postStopToggle = await coordinator.toggleUserPausedAll()
        let postStopSet = await coordinator.setUserPausedAll(true)
        let postStopSettings = await coordinator.updateSettings(
            AutoPauseSettings(pauseOnFullscreen: false, pausePlaylistsOnAutoPause: true)
        )

        #expect(await handler.count() == countBeforeStop)
        #expect(postStopPower.powerAutoPausedAll == false)
        #expect(postStopFullscreen.fullscreenAutoPausedDisplays.isEmpty)
        #expect(postStopToggle.userPausedAll == false)
        #expect(postStopSet.userPausedAll == false)
        #expect(postStopSettings == afterStopState)
    }

    @Test("CacheManager scheduled auto-clear checks and backward-compatible AppStateDocument decode")
    func testCacheManagerAutoClearAndAppStateBackwardCompatDecode() throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let cacheManager = CacheManager(paths: paths)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Interval <= 0 never clears.
        #expect(cacheManager.shouldAutoClear(intervalDays: 0, lastClearedAt: Date(timeIntervalSince1970: 0), now: now) == false)
        #expect(cacheManager.shouldAutoClear(intervalDays: -7, lastClearedAt: Date(timeIntervalSince1970: 0), now: now) == false)

        // Nil baseline returns false so first enablement records baseline instead of wiping immediately.
        #expect(cacheManager.shouldAutoClear(intervalDays: 7, lastClearedAt: nil, now: now) == false)

        // Elapsed < N days returns false; elapsed >= N days returns true.
        let justBeforeDue = now.addingTimeInterval(-(7 * 86_400 - 1))
        let exactDue = now.addingTimeInterval(-(7 * 86_400))
        let pastDue = now.addingTimeInterval(-(8 * 86_400))
        let futureClockSkew = now.addingTimeInterval(600)
        #expect(cacheManager.shouldAutoClear(intervalDays: 7, lastClearedAt: justBeforeDue, now: now) == false)
        #expect(cacheManager.shouldAutoClear(intervalDays: 7, lastClearedAt: futureClockSkew, now: now) == false)
        #expect(cacheManager.shouldAutoClear(intervalDays: 7, lastClearedAt: exactDue, now: now) == true)
        #expect(cacheManager.shouldAutoClear(intervalDays: 7, lastClearedAt: pastDue, now: now) == true)

        // Populate cache directories and protected Media / Starters directories.
        let thumbFile = paths.thumbnailsDirectory.appendingPathComponent("thumb.jpg")
        let staticFrameFile = paths.staticFramesDirectory.appendingPathComponent("frame.png")
        let lockFile = paths.preparedLockScreenDirectory.appendingPathComponent("lock.mov")
        let mediaFile = paths.mediaDirectory.appendingPathComponent("user-video.mp4")
        let starterFile = paths.startersDirectory.appendingPathComponent("starter.mp4")

        try Data("thumb".utf8).write(to: thumbFile)
        try Data("frame".utf8).write(to: staticFrameFile)
        try Data("lock".utf8).write(to: lockFile)
        try Data("media".utf8).write(to: mediaFile)
        try Data("starter".utf8).write(to: starterFile)
        #expect(cacheManager.cacheSizeBytes() > 0)

        // Not due -> keeps caches intact.
        let clearedEarly = try cacheManager.clearCachesIfDue(intervalDays: 7, lastClearedAt: justBeforeDue, now: now)
        #expect(clearedEarly == false)
        #expect(FileManager.default.fileExists(atPath: thumbFile.path))

        // Due -> clears Thumbnails, StaticFrames, PreparedLockScreen while keeping Media and Starters intact.
        let clearedOnTime = try cacheManager.clearCachesIfDue(intervalDays: 7, lastClearedAt: exactDue, now: now)
        #expect(clearedOnTime == true)
        #expect(cacheManager.cacheSizeBytes() == 0)
        #expect(!FileManager.default.fileExists(atPath: thumbFile.path))
        #expect(!FileManager.default.fileExists(atPath: staticFrameFile.path))
        #expect(!FileManager.default.fileExists(atPath: lockFile.path))
        #expect(try Data(contentsOf: mediaFile) == Data("media".utf8))
        #expect(try Data(contentsOf: starterFile) == Data("starter".utf8))

        // Legacy PR 4 state.json missing lastCacheAutoClearAt decodes cleanly with nil.
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "perMonitorOverrides": {},
          "recentsIDs": [],
          "playbackSpeed": "normal",
          "preferOriginalQuality": true,
          "syncStaticDesktopImage": true,
          "showMenuBarIcon": true,
          "keepRunningInMenuBar": true,
          "cacheAutoClearIntervalDays": 14,
          "dayNight": {
            "isEnabled": false,
            "dayStartMinutes": 420,
            "nightStartMinutes": 1140,
            "applyToDesktop": true,
            "applyToLockScreen": false
          },
          "lightDark": {
            "isEnabled": false,
            "applyToDesktop": true,
            "applyToLockScreen": false
          },
          "autoPause": {
            "pauseOnFullscreen": true,
            "pauseOnMaximizedWindow": false,
            "pauseOnLowPowerMode": true,
            "alwaysPauseOnBattery": false,
            "pauseBelowBatteryPercent": 20,
            "pausePlaylistsOnAutoPause": false
          },
          "watchedFolders": []
        }
        """
        let decodedLegacy = try JSONDecoder().decode(AppStateDocument.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.cacheAutoClearIntervalDays == 14)
        #expect(decodedLegacy.lastCacheAutoClearAt == nil)

        // Non-nil lastCacheAutoClearAt round-trips via Codable.
        var stateWithTimestamp = AppStateDocument.default
        stateWithTimestamp.lastCacheAutoClearAt = now
        let encoded = try JSONEncoder().encode(stateWithTimestamp)
        let decodedWithTimestamp = try JSONDecoder().decode(AppStateDocument.self, from: encoded)
        #expect(decodedWithTimestamp == stateWithTimestamp)
    }

    @Test("StarterWallpaperGenerator forceRegenerate overwrites existing and corrupted starter files")
    func testStarterWallpaperGeneratorForceRegenerateOverwritesExistingFiles() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let fileManager = FileManager.default
        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let inspector = MediaMetadataInspector()
        let library = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: inspector,
            logger: logger
        )
        let generator = StarterWallpaperGenerator(
            paths: paths,
            metadataProbe: inspector,
            width: 160,
            height: 90,
            fps: 10,
            durationSeconds: 0.2,
            logger: logger
        )

        let initialItems = try await generator.ensureStartersExist(registerIn: library)
        #expect(initialItems.count == 6)

        var initialModDates: [String: Date] = [:]
        for item in initialItems {
            let attrs = try fileManager.attributesOfItem(atPath: item.filePath)
            initialModDates[item.filePath] = try #require(attrs[.modificationDate] as? Date)
        }

        // Replace the first starter file with non-empty dummy bytes.
        let dummyData = Data("not-a-valid-mp4-starter".utf8)
        let corruptedURL = URL(fileURLWithPath: initialItems[0].filePath)
        try dummyData.write(to: corruptedURL)
        #expect(try Data(contentsOf: corruptedURL) == dummyData)

        try await Task.sleep(for: .milliseconds(50))

        let regeneratedItems = try await generator.ensureStartersExist(
            registerIn: library,
            forceRegenerate: true
        )
        #expect(regeneratedItems.count == 6)
        #expect(regeneratedItems.map(\.id) == initialItems.map(\.id))
        #expect(await library.allItems().count == 6)

        for item in regeneratedItems {
            let fileURL = URL(fileURLWithPath: item.filePath)
            let attrs = try fileManager.attributesOfItem(atPath: item.filePath)
            let updatedModDate = try #require(attrs[.modificationDate] as? Date)
            let previousModDate = try #require(initialModDates[item.filePath])
            #expect(updatedModDate > previousModDate)

            let probed = try await inspector.probe(url: fileURL)
            #expect(probed.width == 160)
            #expect(probed.height == 90)
            #expect(probed.fileSizeBytes > Int64(dummyData.count))

            let asset = AVURLAsset(url: fileURL)
            let imageGenerator = AVAssetImageGenerator(asset: asset)
            imageGenerator.appliesPreferredTrackTransform = true
            let (cgImage, _) = try await imageGenerator.image(at: .zero)
            #expect(cgImage.width == 160)
            #expect(cgImage.height == 90)
        }

        let startersContents = try fileManager.contentsOfDirectory(
            at: paths.startersDirectory,
            includingPropertiesForKeys: nil
        )
        #expect(startersContents.count == 6)
        #expect(startersContents.allSatisfy { !$0.lastPathComponent.hasPrefix(".") })

        // Force regeneration with updated dimensions refreshes catalog metadata while preserving ID and user fields.
        let customizedTarget = try await library.updateMetadata(
            id: initialItems[0].id,
            title: "Custom Starter Title",
            category: "Custom",
            tags: ["user-tag"]
        )
        _ = try await library.setLiked(id: customizedTarget.id, isLiked: true)
        _ = try await library.incrementApplyCount(id: customizedTarget.id)

        let upsizedGenerator = StarterWallpaperGenerator(
            paths: paths,
            metadataProbe: inspector,
            width: 320,
            height: 180,
            fps: 12,
            durationSeconds: 0.3,
            logger: logger
        )
        let upsizedItems = try await upsizedGenerator.ensureStartersExist(
            registerIn: library,
            forceRegenerate: true
        )
        #expect(upsizedItems.count == 6)
        #expect(upsizedItems.map(\.id) == initialItems.map(\.id))

        let refreshedFirst = try #require(upsizedItems.first)
        let refreshedProbe = try await inspector.probe(url: URL(fileURLWithPath: refreshedFirst.filePath))
        #expect(refreshedFirst.id == customizedTarget.id)
        #expect(refreshedFirst.title == "Custom Starter Title")
        #expect(refreshedFirst.category == "Custom")
        #expect(refreshedFirst.tags == ["user-tag"])
        #expect(refreshedFirst.isLiked == true)
        #expect(refreshedFirst.likesCount == 1)
        #expect(refreshedFirst.applyCount == 1)
        #expect(refreshedFirst.metadata.width == 320)
        #expect(refreshedFirst.metadata.height == 180)
        #expect(refreshedFirst.metadata == refreshedProbe)

        let persistedFirst = try #require((await library.allItems()).first(where: { $0.id == customizedTarget.id }))
        #expect(persistedFirst.metadata == refreshedProbe)
        #expect(persistedFirst.likesCount == 1)
        #expect(persistedFirst.applyCount == 1)
    }
}
