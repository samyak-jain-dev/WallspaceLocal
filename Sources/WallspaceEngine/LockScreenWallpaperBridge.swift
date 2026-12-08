import Foundation
import WallspaceCore

public protocol LockScreenWallpaperControlling: Sendable {
    var isLiveExtensionAvailable: Bool { get }
    func applyLockScreen(wallpaper: WallpaperItem) async throws -> URL
    func clearLockScreenOverride() async throws
    func activeLockScreenWallpaperID() async -> UUID?
    func shouldSuppressDesktopStaticSync() async -> Bool
}

internal protocol LockScreenAssetPreparing: Sendable {
    func prepareLockScreenAsset(for item: WallpaperItem) async throws -> URL
}

extension VideoConversionService: LockScreenAssetPreparing {}

public actor LockScreenWallpaperBridge: LockScreenWallpaperControlling {
    public nonisolated var isLiveExtensionAvailable: Bool { false }

    private let stateStore: AppStateStore
    private let staticApplier: StaticWallpaperApplier
    private let videoConverter: any LockScreenAssetPreparing
    private let logger: AppLogger?
    private var isMutatingLockScreen = false
    private var lockWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        stateStore: AppStateStore,
        staticApplier: StaticWallpaperApplier,
        videoConverter: VideoConversionService,
        logger: AppLogger? = nil
    ) {
        self.stateStore = stateStore
        self.staticApplier = staticApplier
        self.videoConverter = videoConverter
        self.logger = logger
    }

    init(
        stateStore: AppStateStore,
        staticApplier: StaticWallpaperApplier,
        assetPreparer: any LockScreenAssetPreparing,
        logger: AppLogger? = nil
    ) {
        self.stateStore = stateStore
        self.staticApplier = staticApplier
        self.videoConverter = assetPreparer
        self.logger = logger
    }

    public func applyLockScreen(wallpaper: WallpaperItem) async throws -> URL {
        try Task.checkCancellation()
        await acquireOperationLock()
        defer { releaseOperationLock() }
        try Task.checkCancellation()

        try StaticWallpaperApplier.validateAvailableRegularFile(for: wallpaper)

        do {
            _ = try await videoConverter.prepareLockScreenAsset(for: wallpaper)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            await logger?.log(
                .warning,
                category: "LockScreenWallpaperBridge",
                "Failed to prepare lock screen asset for \(wallpaper.id.uuidString): \(error.localizedDescription)"
            )
        }

        try Task.checkCancellation()
        let appliedURL = try await staticApplier.applyDesktopStaticImage(for: wallpaper, displayID: nil)
        try Task.checkCancellation()
        _ = try await stateStore.setLockScreenWallpaper(wallpaper.id)
        return appliedURL
    }

    public func clearLockScreenOverride() async throws {
        try Task.checkCancellation()
        await acquireOperationLock()
        defer { releaseOperationLock() }
        try Task.checkCancellation()

        _ = try await stateStore.setLockScreenWallpaper(nil)
    }

    public func activeLockScreenWallpaperID() async -> UUID? {
        await stateStore.currentState().lockScreenWallpaperID
    }

    public func shouldSuppressDesktopStaticSync() async -> Bool {
        await activeLockScreenWallpaperID() != nil
    }

    private func acquireOperationLock() async {
        if isMutatingLockScreen {
            await withCheckedContinuation { continuation in
                lockWaiters.append(continuation)
            }
        }
        isMutatingLockScreen = true
    }

    private func releaseOperationLock() {
        if !lockWaiters.isEmpty {
            let next = lockWaiters.removeFirst()
            next.resume()
        } else {
            isMutatingLockScreen = false
        }
    }
}
