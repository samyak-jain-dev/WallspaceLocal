import Foundation
import Testing
@testable import WallspaceCore

@Suite("WallspaceCore Domain Model & Codable Tests")
struct ModelCodableTests {
    @Test("AppStateDocument default values match specification")
    func testAppStateDefaults() {
        let state = AppStateDocument.default
        #expect(state.schemaVersion == 1)
        #expect(state.globalDesktopWallpaperID == nil)
        #expect(state.perMonitorOverrides.isEmpty)
        #expect(state.lockScreenWallpaperID == nil)
        #expect(state.recentsIDs.isEmpty)
        #expect(state.playbackSpeed == .normal)
        #expect(state.preferOriginalQuality == true)
        #expect(state.syncStaticDesktopImage == true)
        #expect(state.showMenuBarIcon == true)
        #expect(state.keepRunningInMenuBar == true)
        #expect(state.cacheAutoClearIntervalDays == 0)
        #expect(state.dayNight == .default)
        #expect(state.lightDark == .default)
        #expect(state.autoPause == .default)
        #expect(state.watchedFolders.isEmpty)
    }

    @Test("Automation and document defaults match specification")
    func testAutomationAndDocumentDefaults() {
        let dayNight = DayNightConfig.default
        #expect(dayNight.isEnabled == false)
        #expect(dayNight.dayWallpaperID == nil)
        #expect(dayNight.nightWallpaperID == nil)
        #expect(dayNight.dayStartMinutes == 420)
        #expect(dayNight.nightStartMinutes == 1140)
        #expect(dayNight.applyToDesktop == true)
        #expect(dayNight.applyToLockScreen == false)

        let lightDark = LightDarkConfig.default
        #expect(lightDark.isEnabled == false)
        #expect(lightDark.lightWallpaperID == nil)
        #expect(lightDark.darkWallpaperID == nil)
        #expect(lightDark.applyToDesktop == true)
        #expect(lightDark.applyToLockScreen == false)

        let autoPause = AutoPauseSettings.default
        #expect(autoPause.pauseOnFullscreen == true)
        #expect(autoPause.pauseOnMaximizedWindow == false)
        #expect(autoPause.pauseOnLowPowerMode == true)
        #expect(autoPause.alwaysPauseOnBattery == false)
        #expect(autoPause.pauseBelowBatteryPercent == 20)
        #expect(autoPause.pausePlaylistsOnAutoPause == false)

        let library = LibraryDocument.default
        #expect(library.schemaVersion == 1)
        #expect(library.items.isEmpty)
        #expect(library.customCategories.isEmpty)
        #expect(library.excludedWatchedPaths.isEmpty)

        let playlists = PlaylistsDocument.default
        #expect(playlists.schemaVersion == 1)
        #expect(playlists.playlists.isEmpty)
        #expect(playlists.activeCombinedPlaylistID == nil)
        #expect(playlists.activeDesktopOnlyPlaylistID == nil)
        #expect(playlists.activeLockScreenOnlyPlaylistID == nil)
    }

    @Test("PlaybackSpeed rates and labels match specification")
    func testPlaybackSpeedCases() {
        #expect(PlaybackSpeed.allCases.map(\.rate) == [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
        #expect(PlaybackSpeed.allCases.map(\.label) == ["0.25x", "0.5x", "0.75x", "1.0x", "1.25x", "1.5x", "2.0x"])
    }

    @Test("PlaylistRotationInterval durations match specification")
    func testPlaylistRotationIntervals() {
        #expect(PlaylistRotationInterval.allCases.map(\.seconds) == [300, 900, 1800, 3600, 10800, 86400])
        #expect(PlaylistRotationInterval.allCases.allSatisfy { !$0.label.isEmpty })
    }

    @Test("WallpaperMetadata is4K handles landscape, vertical, and 1080p")
    func testWallpaperMetadataIs4K() {
        let landscape4K = WallpaperMetadata(
            width: 3840,
            height: 2160,
            fps: 60.0,
            durationSeconds: 30.0,
            fileSizeBytes: 42_000_000,
            codec: "hevc"
        )
        let vertical4K = WallpaperMetadata(
            width: 2160,
            height: 3840,
            fps: 30.0,
            durationSeconds: 20.0,
            fileSizeBytes: 25_000_000,
            codec: "h264"
        )
        let hd1080p = WallpaperMetadata(
            width: 1920,
            height: 1080,
            fps: nil,
            durationSeconds: nil,
            fileSizeBytes: 3_500_000,
            codec: nil
        )

        #expect(landscape4K.is4K == true)
        #expect(vertical4K.is4K == true)
        #expect(hd1080p.is4K == false)
    }

    @Test("JSON Codable round-trip preserves AppStateDocument, LibraryDocument, and PlaylistsDocument")
    func testDocumentCodableRoundTrips() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()

        let wallpaperID = UUID()
        let secondWallpaperID = UUID()
        let playlistID = UUID()
        let fixedDate = Date(timeIntervalSince1970: 1_733_600_000)

        let item = WallpaperItem(
            id: wallpaperID,
            title: "Solar Drift",
            category: "Abstract",
            tags: ["4k", "loop", "dark"],
            isExclusive: true,
            isLockscreenExclusive: false,
            mediaKind: .video,
            sourceKind: .starter,
            filePath: "/Users/test/Wallpapers/solar-drift.mp4",
            metadata: WallpaperMetadata(
                width: 3840,
                height: 2160,
                fps: 60.0,
                durationSeconds: 18.5,
                fileSizeBytes: 18_400_000,
                codec: "hevc"
            ),
            likesCount: 12,
            applyCount: 4,
            createdAt: fixedDate,
            isLiked: true,
            availability: .available
        )

        let library = LibraryDocument(
            schemaVersion: 1,
            items: [item],
            customCategories: ["Minimal"],
            excludedWatchedPaths: ["/Users/test/Pictures/ignored.mp4"]
        )

        let playlist = WallpaperPlaylist(
            id: playlistID,
            name: "Work Focus",
            wallpaperIDs: [wallpaperID, secondWallpaperID],
            rotationInterval: .oneHour,
            isShuffleEnabled: true,
            createdAt: fixedDate
        )

        let playlistsDoc = PlaylistsDocument(
            schemaVersion: 1,
            playlists: [playlist],
            activeCombinedPlaylistID: playlistID,
            activeDesktopOnlyPlaylistID: nil,
            activeLockScreenOnlyPlaylistID: playlistID
        )

        let appState = AppStateDocument(
            schemaVersion: 1,
            globalDesktopWallpaperID: wallpaperID,
            perMonitorOverrides: ["display-1": secondWallpaperID],
            lockScreenWallpaperID: secondWallpaperID,
            recentsIDs: [wallpaperID, secondWallpaperID],
            playbackSpeed: .onePointTwoFive,
            preferOriginalQuality: false,
            syncStaticDesktopImage: false,
            showMenuBarIcon: false,
            keepRunningInMenuBar: false,
            cacheAutoClearIntervalDays: 14,
            dayNight: DayNightConfig(
                isEnabled: true,
                dayWallpaperID: wallpaperID,
                nightWallpaperID: secondWallpaperID,
                dayStartMinutes: 450,
                nightStartMinutes: 1200,
                applyToDesktop: true,
                applyToLockScreen: true
            ),
            lightDark: LightDarkConfig(
                isEnabled: true,
                lightWallpaperID: wallpaperID,
                darkWallpaperID: secondWallpaperID,
                applyToDesktop: false,
                applyToLockScreen: true
            ),
            autoPause: AutoPauseSettings(
                pauseOnFullscreen: false,
                pauseOnMaximizedWindow: true,
                pauseOnLowPowerMode: false,
                alwaysPauseOnBattery: true,
                pauseBelowBatteryPercent: 35,
                pausePlaylistsOnAutoPause: true
            ),
            watchedFolders: ["/Users/test/Movies/Wallpapers"]
        )

        let decodedLibrary = try decoder.decode(LibraryDocument.self, from: encoder.encode(library))
        #expect(decodedLibrary == library)

        let decodedPlaylists = try decoder.decode(PlaylistsDocument.self, from: encoder.encode(playlistsDoc))
        #expect(decodedPlaylists == playlistsDoc)

        let decodedState = try decoder.decode(AppStateDocument.self, from: encoder.encode(appState))
        #expect(decodedState == appState)
    }
}
