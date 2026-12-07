import Foundation

public enum PlaylistRotationInterval: String, CaseIterable, Sendable, Codable, Equatable {
    case fiveMinutes
    case fifteenMinutes
    case thirtyMinutes
    case oneHour
    case threeHours
    case daily

    public var seconds: TimeInterval {
        switch self {
        case .fiveMinutes: 300
        case .fifteenMinutes: 900
        case .thirtyMinutes: 1800
        case .oneHour: 3600
        case .threeHours: 10800
        case .daily: 86400
        }
    }

    public var label: String {
        switch self {
        case .fiveMinutes: "5 Minutes"
        case .fifteenMinutes: "15 Minutes"
        case .thirtyMinutes: "30 Minutes"
        case .oneHour: "1 Hour"
        case .threeHours: "3 Hours"
        case .daily: "Daily"
        }
    }
}

public enum PlaylistSlot: String, CaseIterable, Sendable, Codable, Equatable {
    case combined
    case desktopOnly
    case lockScreenOnly
}

public struct WallpaperPlaylist: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var wallpaperIDs: [UUID]
    public var rotationInterval: PlaylistRotationInterval
    public var isShuffleEnabled: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        wallpaperIDs: [UUID] = [],
        rotationInterval: PlaylistRotationInterval = .thirtyMinutes,
        isShuffleEnabled: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.wallpaperIDs = wallpaperIDs
        self.rotationInterval = rotationInterval
        self.isShuffleEnabled = isShuffleEnabled
        self.createdAt = createdAt
    }
}

public struct DayNightConfig: Sendable, Codable, Equatable {
    public var isEnabled: Bool
    public var dayWallpaperID: UUID?
    public var nightWallpaperID: UUID?
    public var dayStartMinutes: Int
    public var nightStartMinutes: Int
    public var applyToDesktop: Bool
    public var applyToLockScreen: Bool

    public static let `default` = DayNightConfig()

    public init(
        isEnabled: Bool = false,
        dayWallpaperID: UUID? = nil,
        nightWallpaperID: UUID? = nil,
        dayStartMinutes: Int = 420,
        nightStartMinutes: Int = 1140,
        applyToDesktop: Bool = true,
        applyToLockScreen: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.dayWallpaperID = dayWallpaperID
        self.nightWallpaperID = nightWallpaperID
        self.dayStartMinutes = dayStartMinutes
        self.nightStartMinutes = nightStartMinutes
        self.applyToDesktop = applyToDesktop
        self.applyToLockScreen = applyToLockScreen
    }
}

public struct LightDarkConfig: Sendable, Codable, Equatable {
    public var isEnabled: Bool
    public var lightWallpaperID: UUID?
    public var darkWallpaperID: UUID?
    public var applyToDesktop: Bool
    public var applyToLockScreen: Bool

    public static let `default` = LightDarkConfig()

    public init(
        isEnabled: Bool = false,
        lightWallpaperID: UUID? = nil,
        darkWallpaperID: UUID? = nil,
        applyToDesktop: Bool = true,
        applyToLockScreen: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.lightWallpaperID = lightWallpaperID
        self.darkWallpaperID = darkWallpaperID
        self.applyToDesktop = applyToDesktop
        self.applyToLockScreen = applyToLockScreen
    }
}

public struct AutoPauseSettings: Sendable, Codable, Equatable {
    public var pauseOnFullscreen: Bool
    public var pauseOnMaximizedWindow: Bool
    public var pauseOnLowPowerMode: Bool
    public var alwaysPauseOnBattery: Bool
    public var pauseBelowBatteryPercent: Int
    public var pausePlaylistsOnAutoPause: Bool

    public static let `default` = AutoPauseSettings()

    public init(
        pauseOnFullscreen: Bool = true,
        pauseOnMaximizedWindow: Bool = false,
        pauseOnLowPowerMode: Bool = true,
        alwaysPauseOnBattery: Bool = false,
        pauseBelowBatteryPercent: Int = 20,
        pausePlaylistsOnAutoPause: Bool = false
    ) {
        self.pauseOnFullscreen = pauseOnFullscreen
        self.pauseOnMaximizedWindow = pauseOnMaximizedWindow
        self.pauseOnLowPowerMode = pauseOnLowPowerMode
        self.alwaysPauseOnBattery = alwaysPauseOnBattery
        self.pauseBelowBatteryPercent = pauseBelowBatteryPercent
        self.pausePlaylistsOnAutoPause = pausePlaylistsOnAutoPause
    }
}
