import Foundation

public struct StoragePaths: Sendable, Equatable {
    public let appSupportDirectory: URL
    public let cachesDirectory: URL
    public let logFileURL: URL

    public init(appSupportDirectory: URL, cachesDirectory: URL, logFileURL: URL) {
        self.appSupportDirectory = appSupportDirectory
        self.cachesDirectory = cachesDirectory
        self.logFileURL = logFileURL
    }

    public var libraryFileURL: URL {
        appSupportDirectory.appendingPathComponent("library.json", isDirectory: false)
    }

    public var playlistsFileURL: URL {
        appSupportDirectory.appendingPathComponent("playlists.json", isDirectory: false)
    }

    public var stateFileURL: URL {
        appSupportDirectory.appendingPathComponent("state.json", isDirectory: false)
    }

    public var mediaDirectory: URL {
        appSupportDirectory.appendingPathComponent("Media", isDirectory: true)
    }

    public var startersDirectory: URL {
        appSupportDirectory.appendingPathComponent("Starters", isDirectory: true)
    }

    public var thumbnailsDirectory: URL {
        cachesDirectory.appendingPathComponent("Thumbnails", isDirectory: true)
    }

    public var staticFramesDirectory: URL {
        cachesDirectory.appendingPathComponent("StaticFrames", isDirectory: true)
    }

    public var preparedLockScreenDirectory: URL {
        cachesDirectory.appendingPathComponent("PreparedLockScreen", isDirectory: true)
    }

    public static var live: StoragePaths {
        let fileManager = FileManager.default
        let homeDirectory = fileManager.homeDirectoryForCurrentUser

        let baseAppSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
        let baseCaches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? homeDirectory.appendingPathComponent("Library/Caches", isDirectory: true)
        let baseLibrary = fileManager.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? homeDirectory.appendingPathComponent("Library", isDirectory: true)

        return StoragePaths(
            appSupportDirectory: baseAppSupport.appendingPathComponent(WallspaceCoreInfo.appName, isDirectory: true),
            cachesDirectory: baseCaches.appendingPathComponent(WallspaceCoreInfo.appName, isDirectory: true),
            logFileURL: baseLibrary
                .appendingPathComponent("Logs", isDirectory: true)
                .appendingPathComponent("\(WallspaceCoreInfo.appName).log", isDirectory: false)
        )
    }

    public static func temporary(baseURL: URL) -> StoragePaths {
        StoragePaths(
            appSupportDirectory: baseURL.appendingPathComponent("ApplicationSupport", isDirectory: true),
            cachesDirectory: baseURL.appendingPathComponent("Caches", isDirectory: true),
            logFileURL: baseURL
                .appendingPathComponent("Logs", isDirectory: true)
                .appendingPathComponent("\(WallspaceCoreInfo.appName).log", isDirectory: false)
        )
    }

    public func ensureDirectoriesExist() throws {
        let fileManager = FileManager.default
        let directories = [
            appSupportDirectory,
            mediaDirectory,
            startersDirectory,
            cachesDirectory,
            thumbnailsDirectory,
            staticFramesDirectory,
            preparedLockScreenDirectory,
            logFileURL.deletingLastPathComponent()
        ]
        for directory in directories {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }
}
