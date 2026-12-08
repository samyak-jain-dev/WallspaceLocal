import AppKit
import Foundation
import WallspaceCore

public protocol DesktopImageApplying: Sendable {
    @MainActor func setDesktopImage(url: URL, forDisplayID displayID: String?) throws
}

public struct SystemDesktopImageApplier: DesktopImageApplying, Sendable {
    public init() {}

    @MainActor
    public func setDesktopImage(url: URL, forDisplayID displayID: String?) throws {
        let options: [NSWorkspace.DesktopImageOptionKey: Any] = [
            .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
            .allowClipping: true
        ]

        let screens = NSScreen.screens
        if let displayID {
            guard let targetScreen = screens.first(where: { $0.wallspaceDisplayID == displayID }) else {
                throw WallpaperEngineError.displayNotFound(displayID)
            }
            try NSWorkspace.shared.setDesktopImageURL(url, for: targetScreen, options: options)
        } else {
            for screen in screens {
                try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: options)
            }
        }
    }
}

public enum WallpaperEngineError: Error, Sendable, Equatable, LocalizedError {
    case wallpaperOffline(UUID)
    case sourceFileMissing(String)
    case displayNotFound(String)
    case staticFrameUnavailable(UUID)
    case playbackFailed(String)

    public var errorDescription: String? {
        switch self {
        case .wallpaperOffline(let id):
            return "Wallpaper \(id.uuidString) is offline."
        case .sourceFileMissing(let path):
            return "Source file missing at path: \(path)"
        case .displayNotFound(let displayID):
            return "Display not found: \(displayID)"
        case .staticFrameUnavailable(let id):
            return "Static frame unavailable for wallpaper \(id.uuidString)."
        case .playbackFailed(let reason):
            return "Playback failed: \(reason)"
        }
    }
}

internal protocol StaticFrameProviding: Sendable {
    func staticFrameURL(for item: WallpaperItem) async throws -> URL
}

extension ThumbnailGenerator: StaticFrameProviding {}

public actor StaticWallpaperApplier {
    private let thumbnailGenerator: any StaticFrameProviding
    private let imageApplier: any DesktopImageApplying
    private let logger: AppLogger?

    public init(
        thumbnailGenerator: ThumbnailGenerator,
        imageApplier: any DesktopImageApplying = SystemDesktopImageApplier(),
        logger: AppLogger? = nil
    ) {
        self.thumbnailGenerator = thumbnailGenerator
        self.imageApplier = imageApplier
        self.logger = logger
    }

    init(
        staticFrameProvider: any StaticFrameProviding,
        imageApplier: any DesktopImageApplying = SystemDesktopImageApplier(),
        logger: AppLogger? = nil
    ) {
        self.thumbnailGenerator = staticFrameProvider
        self.imageApplier = imageApplier
        self.logger = logger
    }

    public func resolveStaticImageURL(for item: WallpaperItem) async throws -> URL {
        try Task.checkCancellation()
        try Self.validateAvailableRegularFile(for: item)

        switch item.mediaKind {
        case .image:
            return URL(fileURLWithPath: item.filePath)
        case .video:
            do {
                return try await thumbnailGenerator.staticFrameURL(for: item)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                throw WallpaperEngineError.staticFrameUnavailable(item.id)
            }
        }
    }

    public func applyDesktopStaticImage(for item: WallpaperItem, displayID: String? = nil) async throws -> URL {
        do {
            try Task.checkCancellation()
            let imageURL = try await resolveStaticImageURL(for: item)
            try Task.checkCancellation()
            try await imageApplier.setDesktopImage(url: imageURL, forDisplayID: displayID)
            return imageURL
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            await logger?.log(
                .error,
                category: "StaticWallpaperApplier",
                "Failed to apply static desktop image for \(item.id.uuidString): \(error.localizedDescription)"
            )
            throw error
        }
    }

    static func validateAvailableRegularFile(for item: WallpaperItem) throws {
        guard item.availability == .available else {
            throw WallpaperEngineError.wallpaperOffline(item.id)
        }
        guard !item.filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WallpaperEngineError.sourceFileMissing(item.filePath)
        }

        let resolvedURL = URL(fileURLWithPath: item.filePath).standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular else {
            throw WallpaperEngineError.sourceFileMissing(item.filePath)
        }
    }
}
