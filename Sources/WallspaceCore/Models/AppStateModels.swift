import Foundation

public struct LibraryDocument: Sendable, Codable, Equatable {
    public var schemaVersion: Int
    public var items: [WallpaperItem]
    public var customCategories: [String]
    public var excludedWatchedPaths: [String]

    public static let `default` = LibraryDocument()

    public init(
        schemaVersion: Int = 1,
        items: [WallpaperItem] = [],
        customCategories: [String] = [],
        excludedWatchedPaths: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.items = items
        self.customCategories = customCategories
        self.excludedWatchedPaths = excludedWatchedPaths
    }
}

public struct PlaylistsDocument: Sendable, Codable, Equatable {
    public var schemaVersion: Int
    public var playlists: [WallpaperPlaylist]
    public var activeCombinedPlaylistID: UUID?
    public var activeDesktopOnlyPlaylistID: UUID?
    public var activeLockScreenOnlyPlaylistID: UUID?

    public static let `default` = PlaylistsDocument()

    public init(
        schemaVersion: Int = 1,
        playlists: [WallpaperPlaylist] = [],
        activeCombinedPlaylistID: UUID? = nil,
        activeDesktopOnlyPlaylistID: UUID? = nil,
        activeLockScreenOnlyPlaylistID: UUID? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.playlists = playlists
        self.activeCombinedPlaylistID = activeCombinedPlaylistID
        self.activeDesktopOnlyPlaylistID = activeDesktopOnlyPlaylistID
        self.activeLockScreenOnlyPlaylistID = activeLockScreenOnlyPlaylistID
    }
}

public struct AppStateDocument: Sendable, Codable, Equatable {
    public var schemaVersion: Int
    public var globalDesktopWallpaperID: UUID?
    public var perMonitorOverrides: [String: UUID]
    public var lockScreenWallpaperID: UUID?
    public var recentsIDs: [UUID]
    public var playbackSpeed: PlaybackSpeed
    public var preferOriginalQuality: Bool
    public var syncStaticDesktopImage: Bool
    public var showMenuBarIcon: Bool
    public var keepRunningInMenuBar: Bool
    public var cacheAutoClearIntervalDays: Int
    public var lastCacheAutoClearAt: Date?
    public var dayNight: DayNightConfig
    public var lightDark: LightDarkConfig
    public var autoPause: AutoPauseSettings
    public var watchedFolders: [String]

    public static let `default` = AppStateDocument()

    public init(
        schemaVersion: Int = 1,
        globalDesktopWallpaperID: UUID? = nil,
        perMonitorOverrides: [String: UUID] = [:],
        lockScreenWallpaperID: UUID? = nil,
        recentsIDs: [UUID] = [],
        playbackSpeed: PlaybackSpeed = .normal,
        preferOriginalQuality: Bool = true,
        syncStaticDesktopImage: Bool = true,
        showMenuBarIcon: Bool = true,
        keepRunningInMenuBar: Bool = true,
        cacheAutoClearIntervalDays: Int = 0,
        lastCacheAutoClearAt: Date? = nil,
        dayNight: DayNightConfig = .default,
        lightDark: LightDarkConfig = .default,
        autoPause: AutoPauseSettings = .default,
        watchedFolders: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.globalDesktopWallpaperID = globalDesktopWallpaperID
        self.perMonitorOverrides = perMonitorOverrides
        self.lockScreenWallpaperID = lockScreenWallpaperID
        self.recentsIDs = recentsIDs
        self.playbackSpeed = playbackSpeed
        self.preferOriginalQuality = preferOriginalQuality
        self.syncStaticDesktopImage = syncStaticDesktopImage
        self.showMenuBarIcon = showMenuBarIcon
        self.keepRunningInMenuBar = keepRunningInMenuBar
        self.cacheAutoClearIntervalDays = cacheAutoClearIntervalDays
        self.lastCacheAutoClearAt = lastCacheAutoClearAt
        self.dayNight = dayNight
        self.lightDark = lightDark
        self.autoPause = autoPause
        self.watchedFolders = watchedFolders
    }
}
