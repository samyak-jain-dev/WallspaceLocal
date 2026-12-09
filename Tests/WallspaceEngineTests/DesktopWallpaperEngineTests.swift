import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import WallspaceCore
@testable import WallspaceEngine

private enum CoordinatorFixtureError: Error {
    case pixelBufferCreationFailed
    case imageContextCreationFailed
    case imageDestinationFailed
    case writerStartFailed(String)
    case writerFinishFailed(String)
}

private enum CoordinatorTestFixtures {
    static func createSampleMP4(
        at url: URL,
        width: Int = 160,
        height: Int = 90,
        frameCount: Int = 6,
        fps: Int32 = 24
    ) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false

        let bufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: bufferAttributes
        )

        guard writer.canAdd(input) else {
            throw CoordinatorFixtureError.writerStartFailed("Cannot add video input")
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw CoordinatorFixtureError.writerStartFailed(writer.error?.localizedDescription ?? "Unknown start error")
        }
        writer.startSession(atSourceTime: .zero)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        for frameIndex in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }

            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                bufferAttributes as CFDictionary,
                &pixelBuffer
            )
            guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
                throw CoordinatorFixtureError.pixelBufferCreationFailed
            }

            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

            guard let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer),
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                throw CoordinatorFixtureError.imageContextCreationFailed
            }

            let progress = CGFloat(frameIndex) / CGFloat(max(1, frameCount - 1))
            context.setFillColor(red: 0.1 + 0.6 * progress, green: 0.4, blue: 0.9 - 0.3 * progress, alpha: 1.0)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let presentationTime = CMTime(value: Int64(frameIndex), timescale: fps)
            if !adaptor.append(buffer, withPresentationTime: presentationTime) {
                throw CoordinatorFixtureError.writerStartFailed(writer.error?.localizedDescription ?? "Append failed")
            }
        }

        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw CoordinatorFixtureError.writerFinishFailed(writer.error?.localizedDescription ?? "Finish failed")
        }
    }

    static func createSamplePNG(at url: URL, width: Int = 64, height: Int = 64) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw CoordinatorFixtureError.imageContextCreationFailed
        }

        context.setFillColor(red: 0.25, green: 0.72, blue: 0.55, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              ) else {
            throw CoordinatorFixtureError.imageDestinationFailed
        }

        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CoordinatorFixtureError.imageDestinationFailed
        }
    }
}

@MainActor
private final class MockWallpaperSurface: WallpaperSurfaceControlling {
    let displayID: String
    private(set) var currentFrame: CGRect
    private(set) var currentContent: WallpaperSurfaceContent = .none
    private(set) var isPaused: Bool = false
    private(set) var desiredPlaybackRate: Float = 1.0

    private(set) var updateFrameCalls: [CGRect] = []
    private(set) var displayVideoCount = 0
    private(set) var displayStaticImageCount = 0
    private(set) var ensureDesktopOrderCount = 0
    private(set) var clearAndCloseCount = 0
    private(set) var lastFallbackImageURL: URL?
    var stubbedStaticImageError: (any Error)?
    private var lastFailureHandler: (@Sendable (String) -> Void)?

    init(display: DisplayDescriptor) {
        self.displayID = display.displayID
        self.currentFrame = display.frame
    }

    func updateFrame(_ frame: CGRect) {
        currentFrame = frame
        updateFrameCalls.append(frame)
    }

    func displayVideo(
        url: URL,
        playbackRate: Float,
        paused: Bool,
        fallbackImageURL: URL?,
        onPlaybackFailure: @escaping @Sendable (String) -> Void
    ) {
        displayVideoCount += 1
        desiredPlaybackRate = playbackRate
        isPaused = paused
        currentContent = .video(url)
        lastFallbackImageURL = fallbackImageURL
        lastFailureHandler = onPlaybackFailure
    }

    func displayStaticImage(url: URL) throws {
        if let stubbedStaticImageError {
            throw stubbedStaticImageError
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw WallpaperEngineError.sourceFileMissing(url.path)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
            throw WallpaperEngineError.staticFrameUnavailable(UUID())
        }
        displayStaticImageCount += 1
        currentContent = .staticImage(url)
        lastFailureHandler = nil
    }

    func setPlaybackRate(_ rate: Float) {
        desiredPlaybackRate = rate
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
    }

    func ensureDesktopOrder() {
        ensureDesktopOrderCount += 1
    }

    func clearAndClose() {
        clearAndCloseCount += 1
        currentContent = .none
        lastFailureHandler = nil
    }

    func capturedFailureHandler() -> (@Sendable (String) -> Void)? {
        lastFailureHandler
    }
}

private final class MockScreenProvider: ScreenProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var displays: [DisplayDescriptor]

    init(displays: [DisplayDescriptor]) {
        self.displays = displays
    }

    @MainActor
    func currentDisplays() -> [DisplayDescriptor] {
        lock.lock()
        defer { lock.unlock() }
        return displays
    }

    func setDisplays(_ updated: [DisplayDescriptor]) {
        lock.lock()
        displays = updated
        lock.unlock()
    }
}

private final class MockMonitorObserver: MonitorObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (MonitorEvent) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func start(onEvent: @escaping @Sendable (MonitorEvent) -> Void) {
        lock.lock()
        startCount += 1
        handler = onEvent
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stopCount += 1
        handler = nil
        lock.unlock()
    }

    func emit(_ event: MonitorEvent) {
        lock.lock()
        let active = handler
        lock.unlock()
        active?(event)
    }
}

private final class MockDesktopImageApplier: DesktopImageApplying, @unchecked Sendable {
    struct Call: Sendable, Equatable {
        let url: URL
        let displayID: String?
    }

    private let lock = NSLock()
    private var recordedCalls: [Call] = []
    private var stubbedError: (any Error)?

    @MainActor
    func setDesktopImage(url: URL, forDisplayID displayID: String?) throws {
        let errorToThrow: (any Error)?
        lock.lock()
        recordedCalls.append(Call(url: url, displayID: displayID))
        errorToThrow = stubbedError
        lock.unlock()

        if let errorToThrow {
            throw errorToThrow
        }
    }

    func setStubbedError(_ error: (any Error)?) {
        lock.lock()
        stubbedError = error
        lock.unlock()
    }

    func calls() -> [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recordedCalls
    }

    func reset() {
        lock.lock()
        recordedCalls.removeAll()
        lock.unlock()
    }
}

private final class EngineCancellationTrigger: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?
    private var triggered = false

    func bind(_ cancelAction: @escaping @Sendable () -> Void) {
        let shouldTrigger: Bool
        lock.lock()
        action = cancelAction
        shouldTrigger = triggered
        lock.unlock()
        if shouldTrigger {
            cancelAction()
        }
    }

    func cancel() {
        let target: (@Sendable () -> Void)?
        lock.lock()
        triggered = true
        target = action
        lock.unlock()
        target?()
    }
}

private final class HookedStaticFrameProvider: StaticFrameProviding, @unchecked Sendable {
    private let fallback: ThumbnailGenerator
    private let onRequest: @Sendable (WallpaperItem) -> Void
    private let errorToThrow: (any Error)?

    init(
        fallback: ThumbnailGenerator,
        errorToThrow: (any Error)? = nil,
        onRequest: @escaping @Sendable (WallpaperItem) -> Void
    ) {
        self.fallback = fallback
        self.errorToThrow = errorToThrow
        self.onRequest = onRequest
    }

    func staticFrameURL(for item: WallpaperItem) async throws -> URL {
        onRequest(item)
        if let errorToThrow {
            throw errorToThrow
        }
        return try await fallback.staticFrameURL(for: item)
    }
}

private final class WarningCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []

    func record(_ message: String) {
        lock.lock()
        messages.append(message)
        lock.unlock()
    }

    func warnings() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return messages
    }
}

@Suite("Desktop Wallpaper Engine Tests", .serialized)
@MainActor
struct DesktopWallpaperEngineTests {
    @MainActor
    private struct TestHarness {
        let baseURL: URL
        let paths: StoragePaths
        let logger: AppLogger
        let persistence: PersistenceStore
        let stateStore: AppStateStore
        let library: LocalLibraryStore
        let thumbnailGenerator: ThumbnailGenerator
        let desktopApplier: MockDesktopImageApplier
        let staticApplier: StaticWallpaperApplier
        let lockScreenBridge: LockScreenWallpaperBridge
        let screenProvider: MockScreenProvider
        let monitorObserver: MockMonitorObserver
        let createdSurfaces: SurfaceRegistry
        let engine: DesktopWallpaperEngine

        func cleanup() {
            engine.stopAll()
            try? FileManager.default.removeItem(at: baseURL)
        }
    }

    @MainActor
    private final class SurfaceRegistry {
        private(set) var allSurfaces: [MockWallpaperSurface] = []
        private(set) var latestByDisplay: [String: MockWallpaperSurface] = [:]

        func create(for display: DisplayDescriptor) -> MockWallpaperSurface {
            let surface = MockWallpaperSurface(display: display)
            allSurfaces.append(surface)
            latestByDisplay[display.displayID] = surface
            return surface
        }
    }

    private func makeDisplay(
        id: String,
        cgID: UInt32,
        frame: CGRect,
        isMain: Bool = false
    ) -> DisplayDescriptor {
        DisplayDescriptor(
            displayID: id,
            cgDisplayID: cgID,
            frame: frame,
            visibleFrame: frame,
            scaleFactor: 2.0,
            localizedName: "Display \(id)",
            isMain: isMain
        )
    }

    private func makeHarness(
        displays: [DisplayDescriptor],
        staticFrameProvider: (any StaticFrameProviding)? = nil
    ) throws -> TestHarness {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceEngineCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let stateStore = AppStateStore(paths: paths, persistence: persistence)
        let library = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: MediaMetadataInspector(),
            logger: logger
        )
        let thumbnailGenerator = ThumbnailGenerator(paths: paths)
        let desktopApplier = MockDesktopImageApplier()
        let staticApplier = StaticWallpaperApplier(
            thumbnailGenerator: thumbnailGenerator,
            imageApplier: desktopApplier,
            logger: logger
        )
        let videoConverter = VideoConversionService(paths: paths, logger: logger)
        let lockScreenBridge = LockScreenWallpaperBridge(
            stateStore: stateStore,
            staticApplier: staticApplier,
            videoConverter: videoConverter,
            logger: logger
        )
        let screenProvider = MockScreenProvider(displays: displays)
        let monitorObserver = MockMonitorObserver()
        let registry = SurfaceRegistry()

        let engine = DesktopWallpaperEngine(
            stateStore: stateStore,
            library: library,
            staticFrameProvider: staticFrameProvider ?? thumbnailGenerator,
            staticApplier: staticApplier,
            lockScreenBridge: lockScreenBridge,
            screenProvider: screenProvider,
            monitorObserver: monitorObserver,
            surfaceFactory: { display in
                registry.create(for: display)
            },
            logger: logger
        )

        return TestHarness(
            baseURL: baseURL,
            paths: paths,
            logger: logger,
            persistence: persistence,
            stateStore: stateStore,
            library: library,
            thumbnailGenerator: thumbnailGenerator,
            desktopApplier: desktopApplier,
            staticApplier: staticApplier,
            lockScreenBridge: lockScreenBridge,
            screenProvider: screenProvider,
            monitorObserver: monitorObserver,
            createdSurfaces: registry,
            engine: engine
        )
    }

    private func importVideo(
        named name: String,
        into harness: TestHarness
    ) async throws -> WallpaperItem {
        let sourceURL = harness.baseURL.appendingPathComponent("\(name).mp4")
        try await CoordinatorTestFixtures.createSampleMP4(at: sourceURL)
        return try await harness.library.importCopy(from: sourceURL, category: "Abstract")
    }

    private func importImage(
        named name: String,
        into harness: TestHarness
    ) async throws -> WallpaperItem {
        let sourceURL = harness.baseURL.appendingPathComponent("\(name).png")
        try CoordinatorTestFixtures.createSamplePNG(at: sourceURL)
        return try await harness.library.importCopy(from: sourceURL, category: "Minimal")
    }

    private func waitUntil(
        timeoutSeconds: Double = 2.0,
        condition: @MainActor () async -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(timeoutSeconds * 1000))
        while ContinuousClock.now < deadline {
            if await condition() {
                return true
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        return await condition()
    }

    @Test("startAndRestore prioritizes per-monitor overrides over global and falls back cleanly on offline items")
    func testStartAndRestorePrioritizesPerMonitorOverridesOverGlobalAndSkipsOffline() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true),
            makeDisplay(id: "2", cgID: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080)),
            makeDisplay(id: "3", cgID: 3, frame: CGRect(x: 3360, y: 0, width: 1920, height: 1080))
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let itemA = try await importVideo(named: "global_a", into: harness)
        let itemB = try await importVideo(named: "override_b", into: harness)

        // Register a watched-folder item and then remove its file so LocalLibraryStore marks it .offlineMissing.
        let watchedFolder = harness.baseURL.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        let offlineSourceURL = watchedFolder.appendingPathComponent("offline_clip.mp4")
        try await CoordinatorTestFixtures.createSampleMP4(at: offlineSourceURL)
        let scannedBeforeDelete = await harness.library.scanWatchedFolders([watchedFolder])
        let offlineRegistered = try #require(scannedBeforeDelete.first(where: { $0.filePath == MediaFileSupport.canonicalPath(for: offlineSourceURL) }))
        try FileManager.default.removeItem(at: offlineSourceURL)
        let scannedAfterDelete = await harness.library.scanWatchedFolders([watchedFolder])
        let offlineItem = try #require(scannedAfterDelete.first(where: { $0.id == offlineRegistered.id }))
        #expect(offlineItem.availability == .offlineMissing)

        _ = try await harness.stateStore.update { state in
            state.globalDesktopWallpaperID = itemA.id
            state.perMonitorOverrides = [
                "2": itemB.id,
                "3": offlineItem.id,
                "99": itemB.id
            ]
            state.playbackSpeed = .onePointFive
        }

        await harness.engine.startAndRestore()

        // Disconnected monitor override must stay intact in state.json.
        let persistedAfterRestore = await harness.stateStore.currentState()
        #expect(persistedAfterRestore.perMonitorOverrides["99"] == itemB.id)

        #expect(harness.monitorObserver.startCount == 1)
        #expect(harness.engine.currentPlaybackSpeed == .onePointFive)
        #expect(harness.engine.activeAssignments == [
            "1": itemA.id,
            "2": itemB.id,
            "3": itemA.id
        ])

        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        let surface2 = try #require(harness.createdSurfaces.latestByDisplay["2"])
        let surface3 = try #require(harness.createdSurfaces.latestByDisplay["3"])

        #expect(surface1.currentContent == .video(URL(fileURLWithPath: itemA.filePath)))
        #expect(surface2.currentContent == .video(URL(fileURLWithPath: itemB.filePath)))
        #expect(surface3.currentContent == .video(URL(fileURLWithPath: itemA.filePath)))
        #expect(surface1.desiredPlaybackRate == 1.5)
        #expect(surface2.desiredPlaybackRate == 1.5)
        #expect(surface3.desiredPlaybackRate == 1.5)
        #expect(surface1.isPaused == false)
        #expect(surface2.isPaused == false)
        #expect(surface3.isPaused == false)

        let logs = await harness.logger.readLogs()
        #expect(logs.contains("[WARNING]"))
    }

    @Test("apply(_:toDisplay:) pins only target display and applyToAllDisplays resets overrides")
    func testApplyToSingleDisplayPinsOnlyThatDisplayAndApplyToAllResetsOverrides() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true),
            makeDisplay(id: "2", cgID: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let itemA = try await importVideo(named: "wall_a", into: harness)
        let itemB = try await importVideo(named: "wall_b", into: harness)
        let itemC = try await importImage(named: "wall_c", into: harness)

        try await harness.engine.applyToAllDisplays(itemA)
        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        let surface2 = try #require(harness.createdSurfaces.latestByDisplay["2"])

        #expect(surface1.currentContent == .video(URL(fileURLWithPath: itemA.filePath)))
        #expect(surface2.currentContent == .video(URL(fileURLWithPath: itemA.filePath)))
        #expect(harness.engine.activeAssignments == ["1": itemA.id, "2": itemA.id])

        let stateAfterAllA = await harness.stateStore.currentState()
        #expect(stateAfterAllA.globalDesktopWallpaperID == itemA.id)
        #expect(stateAfterAllA.perMonitorOverrides.isEmpty)

        try await harness.engine.apply(itemB, toDisplay: "2")
        #expect(surface1.currentContent == .video(URL(fileURLWithPath: itemA.filePath)))
        #expect(surface1.displayVideoCount == 1)
        #expect(surface2.currentContent == .video(URL(fileURLWithPath: itemB.filePath)))
        #expect(harness.engine.activeAssignments == ["1": itemA.id, "2": itemB.id])

        let stateAfterPin2 = await harness.stateStore.currentState()
        #expect(stateAfterPin2.globalDesktopWallpaperID == itemA.id)
        #expect(stateAfterPin2.perMonitorOverrides == ["2": itemB.id])

        // Error validation checks: unknown display, offline item, missing source file.
        await #expect(throws: WallpaperEngineError.displayNotFound("999")) {
            try await harness.engine.apply(itemB, toDisplay: "999")
        }

        var offlineItem = itemB
        offlineItem.availability = .offlineMissing
        await #expect(throws: WallpaperEngineError.wallpaperOffline(offlineItem.id)) {
            try await harness.engine.applyToAllDisplays(offlineItem)
        }

        let missingPath = harness.baseURL.appendingPathComponent("does_not_exist.mp4").path
        var missingItem = itemB
        missingItem.filePath = missingPath
        await #expect(throws: WallpaperEngineError.sourceFileMissing(missingPath)) {
            try await harness.engine.apply(missingItem, toDisplay: "1")
        }

        try await harness.engine.applyToAllDisplays(itemC)
        #expect(surface1.currentContent == .staticImage(URL(fileURLWithPath: itemC.filePath)))
        #expect(surface2.currentContent == .staticImage(URL(fileURLWithPath: itemC.filePath)))
        #expect(harness.engine.activeAssignments == ["1": itemC.id, "2": itemC.id])

        let stateAfterAllC = await harness.stateStore.currentState()
        #expect(stateAfterAllC.globalDesktopWallpaperID == itemC.id)
        #expect(stateAfterAllC.perMonitorOverrides.isEmpty)
    }

    @Test("Lock Screen override suppresses Desktop static sync while rendering both live and static Desktop wallpapers in window")
    func testLockScreenOverrideSuppressesDesktopStaticSyncWhileRenderingStaticDesktopInWindow() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true)
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let lockItem = try await importVideo(named: "lock_item", into: harness)
        let desktopVideo = try await importVideo(named: "desktop_video", into: harness)
        let desktopImage = try await importImage(named: "desktop_image", into: harness)

        _ = try await harness.lockScreenBridge.applyLockScreen(wallpaper: lockItem)
        #expect(await harness.lockScreenBridge.shouldSuppressDesktopStaticSync() == true)
        harness.desktopApplier.reset()

        try await harness.engine.applyToAllDisplays(desktopVideo)
        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        #expect(surface1.currentContent == .video(URL(fileURLWithPath: desktopVideo.filePath)))
        #expect(harness.desktopApplier.calls().isEmpty)

        try await harness.engine.applyToAllDisplays(desktopImage)
        #expect(surface1.currentContent == .staticImage(URL(fileURLWithPath: desktopImage.filePath)))
        #expect(harness.desktopApplier.calls().isEmpty)

        try await harness.lockScreenBridge.clearLockScreenOverride()
        #expect(await harness.lockScreenBridge.shouldSuppressDesktopStaticSync() == false)

        await harness.engine.reapplyAll()
        let syncCalls = harness.desktopApplier.calls()
        #expect(syncCalls.count == 1)
        #expect(syncCalls.first?.url == URL(fileURLWithPath: desktopImage.filePath))
    }

    @Test("Monitor disconnect tears down surface while preserving overrides and reconnect restores assigned wallpaper")
    func testMonitorDisconnectTearsDownSurfaceAndReconnectRestoresPersistedOverride() async throws {
        let display1 = makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true)
        let display2 = makeDisplay(id: "2", cgID: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
        let harness = try makeHarness(displays: [display1, display2])
        defer { harness.cleanup() }

        let itemA = try await importVideo(named: "primary_a", into: harness)
        let itemB = try await importVideo(named: "secondary_b", into: harness)

        await harness.engine.startAndRestore()
        try await harness.engine.applyToAllDisplays(itemA)
        try await harness.engine.apply(itemB, toDisplay: "2")

        let initialSurface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        let initialSurface2 = try #require(harness.createdSurfaces.latestByDisplay["2"])
        #expect(harness.engine.activeAssignments == ["1": itemA.id, "2": itemB.id])

        // Disconnect display "2" and resize display "1".
        let resizedDisplay1 = makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1680, height: 1050), isMain: true)
        harness.screenProvider.setDisplays([resizedDisplay1])
        harness.monitorObserver.emit(.screensChanged)

        let disconnected = try await waitUntil {
            initialSurface2.clearAndCloseCount == 1 && harness.engine.activeAssignments["2"] == nil
        }
        #expect(disconnected)
        #expect(initialSurface1.currentFrame == resizedDisplay1.frame)
        #expect(harness.engine.activeAssignments == ["1": itemA.id])

        // Override for "2" must remain in state.json while disconnected.
        let persistedDuringDisconnect = await harness.stateStore.currentState()
        #expect(persistedDuringDisconnect.perMonitorOverrides == ["2": itemB.id])

        // Reconnect display "2" with a new frame.
        let reconnectedDisplay2 = makeDisplay(id: "2", cgID: 2, frame: CGRect(x: 1680, y: 0, width: 2560, height: 1440))
        harness.screenProvider.setDisplays([resizedDisplay1, reconnectedDisplay2])
        harness.monitorObserver.emit(.screensChanged)

        let reconnected = try await waitUntil {
            harness.engine.activeAssignments["2"] == itemB.id
                && harness.createdSurfaces.latestByDisplay["2"] !== initialSurface2
        }
        #expect(reconnected)

        let restoredSurface2 = try #require(harness.createdSurfaces.latestByDisplay["2"])
        #expect(restoredSurface2 !== initialSurface2)
        #expect(restoredSurface2.currentFrame == reconnectedDisplay2.frame)
        #expect(restoredSurface2.currentContent == .video(URL(fileURLWithPath: itemB.filePath)))

        let orderCount1Before = initialSurface1.ensureDesktopOrderCount
        let orderCount2Before = restoredSurface2.ensureDesktopOrderCount

        harness.monitorObserver.emit(.activeSpaceChanged)
        harness.monitorObserver.emit(.systemDidWake)

        let spaceAndWakeHandled = try await waitUntil {
            initialSurface1.ensureDesktopOrderCount >= orderCount1Before + 2
                && restoredSurface2.ensureDesktopOrderCount >= orderCount2Before + 2
        }
        #expect(spaceAndWakeHandled)
        #expect(initialSurface1.isPaused == false)
        #expect(restoredSurface2.isPaused == false)
    }

    @Test("Playback speed changes while paused respect global and per-display pause state")
    func testPlaybackSpeedChangeWhilePausedRespectsPauseStateAndPerDisplayPause() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true),
            makeDisplay(id: "2", cgID: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let itemA = try await importVideo(named: "speed_video", into: harness)
        try await harness.engine.applyToAllDisplays(itemA)

        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        let surface2 = try #require(harness.createdSurfaces.latestByDisplay["2"])

        harness.engine.setPaused(true, forDisplay: "2")
        #expect(harness.engine.isDisplayEffectivelyPaused("1") == false)
        #expect(harness.engine.isDisplayEffectivelyPaused("2") == true)
        #expect(surface1.isPaused == false)
        #expect(surface2.isPaused == true)

        try await harness.engine.setPlaybackSpeed(.half)
        #expect(harness.engine.currentPlaybackSpeed == .half)
        #expect(surface1.isPaused == false)
        #expect(surface1.desiredPlaybackRate == 0.5)
        #expect(surface2.isPaused == true)
        #expect(surface2.desiredPlaybackRate == 0.5)

        harness.engine.setPaused(true)
        #expect(harness.engine.isGlobalPaused == true)
        #expect(surface1.isPaused == true)
        #expect(surface2.isPaused == true)

        try await harness.engine.setPlaybackSpeed(.double)
        #expect(harness.engine.currentPlaybackSpeed == .double)
        #expect(surface1.isPaused == true)
        #expect(surface1.desiredPlaybackRate == 2.0)
        #expect(surface2.isPaused == true)
        #expect(surface2.desiredPlaybackRate == 2.0)

        // Unpausing globally must resume display "1" while keeping display "2" paused until its per-display pause clears.
        harness.engine.setPaused(false)
        #expect(harness.engine.isGlobalPaused == false)
        #expect(surface1.isPaused == false)
        #expect(surface1.desiredPlaybackRate == 2.0)
        #expect(surface2.isPaused == true)
        #expect(surface2.desiredPlaybackRate == 2.0)

        harness.engine.setPaused(false, forDisplay: "2")
        #expect(surface2.isPaused == false)
        #expect(surface2.desiredPlaybackRate == 2.0)
    }

    @Test("Playback failure logs error, renders static fallback, fires onWarning, and ignores stale failures")
    func testPlaybackFailureTriggersStaticFallbackWarningAndIgnoresStaleFailures() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true)
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let video1 = try await importVideo(named: "failure_v1", into: harness)
        let video2 = try await importVideo(named: "replacement_v2", into: harness)

        let collector = WarningCollector()
        harness.engine.onWarning = { message in
            collector.record(message)
        }

        try await harness.engine.apply(video1, toDisplay: "1")
        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        let expectedFallbackURL = try #require(surface1.lastFallbackImageURL)
        let handlerForVideo1 = try #require(surface1.capturedFailureHandler())

        harness.desktopApplier.reset()
        handlerForVideo1("simulated decode failure")

        let gotWarning = try await waitUntil {
            !collector.warnings().isEmpty
        }
        #expect(gotWarning)

        #expect(collector.warnings().count == 1)
        #expect(surface1.currentContent == .staticImage(expectedFallbackURL))
        let logs = await harness.logger.readLogs()
        #expect(logs.contains("[ERROR]"))
        #expect(harness.desktopApplier.calls().contains(where: { $0.displayID == "1" && $0.url == expectedFallbackURL }))

        // Replace display "1" with video2 and then fire the stale closure from video1.
        try await harness.engine.apply(video2, toDisplay: "1")
        #expect(surface1.currentContent == .video(URL(fileURLWithPath: video2.filePath)))
        #expect(harness.engine.activeAssignments["1"] == video2.id)

        let warningsBeforeStale = collector.warnings().count
        harness.desktopApplier.reset()
        handlerForVideo1("late stale failure from video1")

        try await Task.sleep(for: .milliseconds(60))
        await Task.yield()

        #expect(surface1.currentContent == .video(URL(fileURLWithPath: video2.filePath)))
        #expect(harness.engine.activeAssignments["1"] == video2.id)
        #expect(collector.warnings().count == warningsBeforeStale)
        #expect(harness.desktopApplier.calls().isEmpty)

        // stopAll tears down observer and all surfaces cleanly.
        harness.engine.stopAll()
        #expect(harness.monitorObserver.stopCount >= 1)
        #expect(surface1.clearAndCloseCount == 1)
        #expect(harness.engine.activeAssignments.isEmpty)
    }

    @Test("applyToAllDisplays and apply(_:toDisplay:) rethrow CancellationError during static sync while logging other sync failures")
    func testApplyOperationsRethrowCancellationErrorDuringStaticSyncWhileLoggingOtherSyncErrors() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true)
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let video = try await importVideo(named: "cancel_sync_video", into: harness)
        let image = try await importImage(named: "cancel_sync_image", into: harness)

        harness.desktopApplier.setStubbedError(CancellationError())

        await #expect(throws: CancellationError.self) {
            try await harness.engine.applyToAllDisplays(video)
        }
        await #expect(throws: CancellationError.self) {
            try await harness.engine.apply(video, toDisplay: "1")
        }

        // Non-cancellation static sync errors remain best-effort and are logged without failing live playback.
        harness.desktopApplier.setStubbedError(WallpaperEngineError.displayNotFound("1"))
        try await harness.engine.applyToAllDisplays(video)
        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        #expect(surface1.currentContent == .video(URL(fileURLWithPath: video.filePath)))

        try await harness.engine.apply(image, toDisplay: "1")
        #expect(surface1.currentContent == .staticImage(URL(fileURLWithPath: image.filePath)))

        let logs = await harness.logger.readLogs()
        #expect(logs.contains("[WARNING]"))
    }

    @Test("Failing static image render tears down new surface without orphaning and preserves active video generation")
    func testFailedStaticImageRenderDoesNotOrphanSurfaceOrInvalidateActiveVideoGeneration() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true)
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let video1 = try await importVideo(named: "valid_video", into: harness)
        let corruptImageURL = harness.baseURL.appendingPathComponent("corrupt_image.png")
        try Data("not-a-valid-png".utf8).write(to: corruptImageURL)
        let corruptImage = WallpaperItem(
            title: "Corrupt Image",
            category: "Minimal",
            mediaKind: .image,
            sourceKind: .copiedImport,
            filePath: corruptImageURL.path,
            metadata: WallpaperMetadata(width: 64, height: 64),
            availability: .available
        )

        _ = try await harness.stateStore.setGlobalDesktopWallpaper(video1.id)

        // When no surface exists yet, throwing displayStaticImage must close the newly created surface without storing it.
        await #expect(throws: WallpaperEngineError.self) {
            try await harness.engine.apply(corruptImage, toDisplay: "1")
        }
        let failedSurface = try #require(harness.createdSurfaces.latestByDisplay["1"])
        #expect(failedSurface.clearAndCloseCount == 1)
        #expect(harness.engine.activeAssignments["1"] == nil)

        // Subsequent reconcileDisplays() must create a fresh surface and restore video1 instead of seeing an orphaned .none surface.
        await harness.engine.reconcileDisplays()
        let restoredSurface = try #require(harness.createdSurfaces.latestByDisplay["1"])
        #expect(restoredSurface !== failedSurface)
        #expect(restoredSurface.currentContent == .video(URL(fileURLWithPath: video1.filePath)))
        #expect(harness.engine.activeAssignments["1"] == video1.id)

        let expectedFallbackURL = try #require(restoredSurface.lastFallbackImageURL)
        let videoFailureHandler = try #require(restoredSurface.capturedFailureHandler())

        // When an active video surface fails to render a corrupt static image, its playback and failure token must remain intact.
        await #expect(throws: WallpaperEngineError.self) {
            try await harness.engine.applyToAllDisplays(corruptImage)
        }
        #expect(restoredSurface.currentContent == .video(URL(fileURLWithPath: video1.filePath)))
        #expect(harness.engine.activeAssignments["1"] == video1.id)

        let collector = WarningCollector()
        harness.engine.onWarning = { message in
            collector.record(message)
        }
        videoFailureHandler("failure after rejected static image")

        let gotWarning = try await waitUntil {
            !collector.warnings().isEmpty
        }
        #expect(gotWarning)
        #expect(restoredSurface.currentContent == .staticImage(expectedFallbackURL))
        let logs = await harness.logger.readLogs()
        #expect(logs.contains("[ERROR]"))
    }

    @Test("Playback failure without static fallback removes closed surface so space, wake, and reconcile do not reorder dead window")
    func testPlaybackFailureWithoutStaticFallbackRemovesClosedSurface() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true),
            makeDisplay(id: "2", cgID: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let healthyVideo = try await importVideo(named: "healthy_video", into: harness)
        let corruptVideoURL = harness.baseURL.appendingPathComponent("corrupt_no_fallback.mp4")
        try Data("not-a-valid-mp4".utf8).write(to: corruptVideoURL)
        let corruptVideo = WallpaperItem(
            title: "Corrupt No Fallback",
            category: "Abstract",
            mediaKind: .video,
            sourceKind: .copiedImport,
            filePath: corruptVideoURL.path,
            metadata: WallpaperMetadata(width: 160, height: 90),
            availability: .available
        )

        let collector = WarningCollector()
        harness.engine.onWarning = { message in
            collector.record(message)
        }

        await harness.engine.startAndRestore()
        try await harness.engine.applyToAllDisplays(healthyVideo)
        try await harness.engine.apply(corruptVideo, toDisplay: "1")

        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        let surface2 = try #require(harness.createdSurfaces.latestByDisplay["2"])
        #expect(surface1.lastFallbackImageURL == nil)

        let failureHandler = try #require(surface1.capturedFailureHandler())
        failureHandler("corrupt stream without fallback")

        let gotWarning = try await waitUntil {
            !collector.warnings().isEmpty && surface1.clearAndCloseCount == 1
        }
        #expect(gotWarning)
        #expect(collector.warnings().count == 1)
        #expect(surface1.currentContent == .none)
        #expect(harness.engine.activeAssignments["1"] == nil)
        #expect(harness.engine.activeAssignments["2"] == healthyVideo.id)

        let logs = await harness.logger.readLogs()
        #expect(logs.contains("[ERROR]"))

        // Duplicate stale callback for the closed surface must be ignored.
        failureHandler("duplicate callback after close")
        try await Task.sleep(for: .milliseconds(40))
        #expect(collector.warnings().count == 1)
        #expect(surface1.clearAndCloseCount == 1)

        // Space and wake events must not call ensureDesktopOrder on the closed dead surface.
        let order1Before = surface1.ensureDesktopOrderCount
        let order2Before = surface2.ensureDesktopOrderCount
        harness.monitorObserver.emit(.activeSpaceChanged)
        harness.monitorObserver.emit(.systemDidWake)

        let handledSpaceAndWake = try await waitUntil {
            surface2.ensureDesktopOrderCount >= order2Before + 2
        }
        #expect(handledSpaceAndWake)
        #expect(surface1.ensureDesktopOrderCount == order1Before)

        // With no playable assignment for display "1", reconcileDisplays() must not reorder dead surface1.
        _ = try await harness.stateStore.update { state in
            state.globalDesktopWallpaperID = nil
            state.perMonitorOverrides = ["2": healthyVideo.id]
        }
        await harness.engine.reconcileDisplays()
        #expect(surface1.ensureDesktopOrderCount == order1Before)
        #expect(harness.createdSurfaces.latestByDisplay["1"] === surface1)

        // With a valid global fallback restored, reconcileDisplays() creates a fresh surface instead of touching dead surface1.
        _ = try await harness.stateStore.update { state in
            state.globalDesktopWallpaperID = healthyVideo.id
            state.perMonitorOverrides = ["2": healthyVideo.id]
        }
        await harness.engine.reconcileDisplays()
        let replacedSurface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        #expect(replacedSurface1 !== surface1)
        #expect(replacedSurface1.currentContent == .video(URL(fileURLWithPath: healthyVideo.filePath)))
        #expect(surface1.ensureDesktopOrderCount == order1Before)
    }

    @Test("Failed static image render for library-registered item preserves state.json on both applyToAllDisplays and apply(_:toDisplay:)")
    func testFailedStaticImageRenderPreservesStateStoreOnApplyAllAndSingleDisplay() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true),
            makeDisplay(id: "2", cgID: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let video1 = try await importVideo(named: "state_video_1", into: harness)
        let video2 = try await importVideo(named: "state_video_2", into: harness)
        let corruptImage = try await importImage(named: "library_corrupt_image", into: harness)
        try Data("not-a-valid-png".utf8).write(to: URL(fileURLWithPath: corruptImage.filePath))

        _ = try await harness.stateStore.update { state in
            state.globalDesktopWallpaperID = video1.id
            state.perMonitorOverrides = ["2": video2.id]
        }

        // Before any surfaces exist: both apply(_:toDisplay:) and applyToAllDisplays must leave state.json untouched.
        await #expect(throws: WallpaperEngineError.self) {
            try await harness.engine.apply(corruptImage, toDisplay: "1")
        }
        let stateAfterPreSurfaceSingle = await AppStateStore(paths: harness.paths, persistence: harness.persistence).load()
        #expect(stateAfterPreSurfaceSingle.globalDesktopWallpaperID == video1.id)
        #expect(stateAfterPreSurfaceSingle.perMonitorOverrides == ["2": video2.id])

        await #expect(throws: WallpaperEngineError.self) {
            try await harness.engine.applyToAllDisplays(corruptImage)
        }
        let stateAfterPreSurfaceAll = await AppStateStore(paths: harness.paths, persistence: harness.persistence).load()
        #expect(stateAfterPreSurfaceAll.globalDesktopWallpaperID == video1.id)
        #expect(stateAfterPreSurfaceAll.perMonitorOverrides == ["2": video2.id])

        // With active surfaces running: failures must preserve both live surfaces and state.json.
        await harness.engine.startAndRestore()
        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        let surface2 = try #require(harness.createdSurfaces.latestByDisplay["2"])
        #expect(harness.engine.activeAssignments == ["1": video1.id, "2": video2.id])

        await #expect(throws: WallpaperEngineError.self) {
            try await harness.engine.apply(corruptImage, toDisplay: "1")
        }
        #expect(surface1.currentContent == .video(URL(fileURLWithPath: video1.filePath)))
        #expect(harness.engine.activeAssignments == ["1": video1.id, "2": video2.id])
        let stateAfterActiveSingle = await AppStateStore(paths: harness.paths, persistence: harness.persistence).load()
        #expect(stateAfterActiveSingle.globalDesktopWallpaperID == video1.id)
        #expect(stateAfterActiveSingle.perMonitorOverrides == ["2": video2.id])

        await #expect(throws: WallpaperEngineError.self) {
            try await harness.engine.applyToAllDisplays(corruptImage)
        }
        #expect(surface1.currentContent == .video(URL(fileURLWithPath: video1.filePath)))
        #expect(surface2.currentContent == .video(URL(fileURLWithPath: video2.filePath)))
        #expect(harness.engine.activeAssignments == ["1": video1.id, "2": video2.id])
        let stateAfterActiveAll = await AppStateStore(paths: harness.paths, persistence: harness.persistence).load()
        #expect(stateAfterActiveAll.globalDesktopWallpaperID == video1.id)
        #expect(stateAfterActiveAll.perMonitorOverrides == ["2": video2.id])

        // Reconcile confirms persisted state still resolves to video1 and video2 instead of corruptImage.
        await harness.engine.reconcileDisplays()
        #expect(surface1.currentContent == .video(URL(fileURLWithPath: video1.filePath)))
        #expect(surface2.currentContent == .video(URL(fileURLWithPath: video2.filePath)))
        #expect(harness.engine.activeAssignments == ["1": video1.id, "2": video2.id])
    }

    @Test("Multi-display partial render failure rolls back prior displays and mid-flight cancellation preserves state.json")
    func testPartialMultiDisplayFailureRollbackAndMidFlightCancellationPreserveState() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true),
            makeDisplay(id: "2", cgID: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
        ]
        let trigger = EngineCancellationTrigger()
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceEngineCancellationPaths-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: baseURL) }
        let tempPaths = StoragePaths.temporary(baseURL: baseURL)
        try tempPaths.ensureDirectoriesExist()
        let cancellingProvider = HookedStaticFrameProvider(
            fallback: ThumbnailGenerator(paths: tempPaths),
            errorToThrow: MediaPipelineError.thumbnailGenerationFailed(baseURL.appendingPathComponent("cancelled.mp4"))
        ) { _ in
            trigger.cancel()
        }

        let harness = try makeHarness(displays: displays, staticFrameProvider: cancellingProvider)
        defer { harness.cleanup() }

        let video1 = try await importVideo(named: "rollback_v1", into: harness)
        let video2 = try await importVideo(named: "rollback_v2", into: harness)
        let validImage = try await importImage(named: "rollback_img", into: harness)

        _ = try await harness.stateStore.update { state in
            state.globalDesktopWallpaperID = video1.id
            state.perMonitorOverrides = ["2": video2.id]
        }
        await harness.engine.startAndRestore()

        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        let surface2 = try #require(harness.createdSurfaces.latestByDisplay["2"])

        // Force display "2" to fail after display "1" renders validImage; display "1" must roll back to video1.
        surface2.stubbedStaticImageError = WallpaperEngineError.staticFrameUnavailable(validImage.id)
        await #expect(throws: WallpaperEngineError.staticFrameUnavailable(validImage.id)) {
            try await harness.engine.applyToAllDisplays(validImage)
        }
        surface2.stubbedStaticImageError = nil

        #expect(surface1.currentContent == .video(URL(fileURLWithPath: video1.filePath)))
        #expect(surface2.currentContent == .video(URL(fileURLWithPath: video2.filePath)))
        #expect(harness.engine.activeAssignments == ["1": video1.id, "2": video2.id])
        let persistedAfterRollback = await harness.stateStore.currentState()
        #expect(persistedAfterRollback.globalDesktopWallpaperID == video1.id)
        #expect(persistedAfterRollback.perMonitorOverrides == ["2": video2.id])

        // Mid-flight cancellation during resolveFallbackURL must propagate CancellationError and preserve state.json.
        let cancelGate = AsyncStream<Void>.makeStream()
        let cancelTask = Task {
            for await _ in cancelGate.stream { break }
            try await harness.engine.applyToAllDisplays(video2)
        }
        trigger.bind { cancelTask.cancel() }
        cancelGate.continuation.finish()

        await #expect(throws: CancellationError.self) {
            _ = try await cancelTask.value
        }

        let persistedAfterCancel = await AppStateStore(paths: harness.paths, persistence: harness.persistence).load()
        #expect(persistedAfterCancel.globalDesktopWallpaperID == video1.id)
        #expect(persistedAfterCancel.perMonitorOverrides == ["2": video2.id])
        #expect(harness.engine.activeAssignments == ["1": video1.id, "2": video2.id])
    }

    @Test("apply(_:toDisplay:) under active Lock Screen override suppresses DesktopImageApplying while rendering in window")
    func testApplyToDisplayUnderLockScreenOverrideSuppressesStaticSync() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true),
            makeDisplay(id: "2", cgID: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let lockItem = try await importVideo(named: "lock_override_item", into: harness)
        let desktopVideo = try await importVideo(named: "pin_video", into: harness)
        let desktopImage = try await importImage(named: "pin_image", into: harness)

        _ = try await harness.lockScreenBridge.applyLockScreen(wallpaper: lockItem)
        #expect(await harness.lockScreenBridge.shouldSuppressDesktopStaticSync() == true)
        harness.desktopApplier.reset()

        try await harness.engine.apply(desktopVideo, toDisplay: "2")
        let surface2 = try #require(harness.createdSurfaces.latestByDisplay["2"])
        #expect(surface2.currentContent == .video(URL(fileURLWithPath: desktopVideo.filePath)))
        #expect(harness.desktopApplier.calls().isEmpty)

        try await harness.engine.apply(desktopImage, toDisplay: "1")
        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        #expect(surface1.currentContent == .staticImage(URL(fileURLWithPath: desktopImage.filePath)))
        #expect(harness.desktopApplier.calls().isEmpty)

        try await harness.lockScreenBridge.clearLockScreenOverride()
        #expect(await harness.lockScreenBridge.shouldSuppressDesktopStaticSync() == false)

        await harness.engine.reapplyAll()
        let syncCalls = harness.desktopApplier.calls()
        #expect(syncCalls.count == 2)
        #expect(syncCalls.contains(MockDesktopImageApplier.Call(url: URL(fileURLWithPath: desktopImage.filePath), displayID: "1")))
        #expect(syncCalls.contains { $0.displayID == "2" })
    }

    @Test("startAndRestore invoked from an already-cancelled task does not start monitorObserver")
    func testStartAndRestoreWhenAlreadyCancelledDoesNotStartMonitoring() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true)
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let video = try await importVideo(named: "cancelled_start_video", into: harness)
        _ = try await harness.stateStore.setGlobalDesktopWallpaper(video.id)

        let gate = AsyncStream<Void>.makeStream()
        let task = Task { @MainActor in
            for await _ in gate.stream { break }
            await harness.engine.startAndRestore()
        }
        task.cancel()
        gate.continuation.finish()
        await task.value

        #expect(harness.monitorObserver.startCount == 0)
        #expect(harness.createdSurfaces.allSurfaces.isEmpty)
        #expect(harness.engine.activeAssignments.isEmpty)
    }

    @Test("applyToUnifiedDisplays updates unpinned displays, preserves playable overrides, falls back on offline overrides, and syncs static images")
    func testApplyToUnifiedDisplaysPreservesPinnedOverridesAndSyncsUnpinned() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true),
            makeDisplay(id: "2", cgID: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080)),
            makeDisplay(id: "3", cgID: 3, frame: CGRect(x: 3360, y: 0, width: 1920, height: 1080))
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let videoA = try await importVideo(named: "unified_a", into: harness)
        let videoB = try await importVideo(named: "pinned_b", into: harness)
        let imageC = try await importImage(named: "unified_c", into: harness)
        let imageD = try await importImage(named: "unified_d", into: harness)

        // Register a watched-folder item and remove its file so LocalLibraryStore marks it .offlineMissing.
        let watchedFolder = harness.baseURL.appendingPathComponent("UnifiedWatched", isDirectory: true)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        let offlineSourceURL = watchedFolder.appendingPathComponent("offline_override.mp4")
        try await CoordinatorTestFixtures.createSampleMP4(at: offlineSourceURL)
        let scannedBefore = await harness.library.scanWatchedFolders([watchedFolder])
        let offlineRegistered = try #require(scannedBefore.first { $0.filePath == MediaFileSupport.canonicalPath(for: offlineSourceURL) })
        try FileManager.default.removeItem(at: offlineSourceURL)
        let scannedAfter = await harness.library.scanWatchedFolders([watchedFolder])
        let offlineItem = try #require(scannedAfter.first { $0.id == offlineRegistered.id })
        #expect(offlineItem.availability == .offlineMissing)

        // When no displays are pinned and perMonitorOverrides is empty, static sync uses displayID: nil.
        harness.desktopApplier.reset()
        try await harness.engine.applyToUnifiedDisplays(imageC)
        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        let surface2 = try #require(harness.createdSurfaces.latestByDisplay["2"])
        let surface3 = try #require(harness.createdSurfaces.latestByDisplay["3"])

        #expect(surface1.currentContent == .staticImage(URL(fileURLWithPath: imageC.filePath)))
        #expect(surface2.currentContent == .staticImage(URL(fileURLWithPath: imageC.filePath)))
        #expect(surface3.currentContent == .staticImage(URL(fileURLWithPath: imageC.filePath)))
        #expect(harness.engine.activeAssignments == ["1": imageC.id, "2": imageC.id, "3": imageC.id])
        #expect(harness.desktopApplier.calls() == [
            MockDesktopImageApplier.Call(url: URL(fileURLWithPath: imageC.filePath), displayID: nil)
        ])

        // Pin display "2" with videoB, and record an offline override on "3" plus a disconnected override on "99".
        try await harness.engine.apply(videoB, toDisplay: "2")
        _ = try await harness.stateStore.update { state in
            state.perMonitorOverrides["3"] = offlineItem.id
            state.perMonitorOverrides["99"] = videoB.id
        }

        let surface2VideoCountBefore = surface2.displayVideoCount
        let surface2ImageCountBefore = surface2.displayStaticImageCount
        harness.desktopApplier.reset()

        try await harness.engine.applyToUnifiedDisplays(imageD)

        #expect(surface1.currentContent == .staticImage(URL(fileURLWithPath: imageD.filePath)))
        #expect(surface2.currentContent == .video(URL(fileURLWithPath: videoB.filePath)))
        #expect(surface2.displayVideoCount == surface2VideoCountBefore)
        #expect(surface2.displayStaticImageCount == surface2ImageCountBefore)
        #expect(surface3.currentContent == .staticImage(URL(fileURLWithPath: imageD.filePath)))
        #expect(harness.engine.activeAssignments == ["1": imageD.id, "2": videoB.id, "3": imageD.id])

        let stateAfterPinnedApply = await harness.stateStore.currentState()
        #expect(stateAfterPinnedApply.globalDesktopWallpaperID == imageD.id)
        #expect(stateAfterPinnedApply.perMonitorOverrides == [
            "2": videoB.id,
            "3": offlineItem.id,
            "99": videoB.id
        ])

        let syncCalls = harness.desktopApplier.calls()
        #expect(syncCalls.count == 2)
        #expect(syncCalls.contains(MockDesktopImageApplier.Call(url: URL(fileURLWithPath: imageD.filePath), displayID: "1")))
        #expect(syncCalls.contains(MockDesktopImageApplier.Call(url: URL(fileURLWithPath: imageD.filePath), displayID: "3")))
        #expect(!syncCalls.contains(where: { $0.displayID == "2" || $0.displayID == nil }))

        // If connected displays are unpinned while a disconnected override ("99") exists, static sync still targets connected displays individually.
        _ = try await harness.stateStore.update { state in
            state.perMonitorOverrides = ["99": videoB.id]
        }
        harness.desktopApplier.reset()
        try await harness.engine.applyToUnifiedDisplays(videoA)
        let connectedOnlyCalls = harness.desktopApplier.calls()
        #expect(connectedOnlyCalls.count == 3)
        #expect(Set(connectedOnlyCalls.compactMap(\.displayID)) == Set(["1", "2", "3"]))
        #expect(!connectedOnlyCalls.contains(where: { $0.displayID == nil }))
    }

    @Test("applyToUnifiedDisplays respects Lock Screen suppression, validates inputs, and rolls back on render, save, or cancellation failure")
    func testApplyToUnifiedDisplaysLockScreenSuppressionAndRollback() async throws {
        let displays = [
            makeDisplay(id: "1", cgID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true),
            makeDisplay(id: "2", cgID: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080)),
            makeDisplay(id: "3", cgID: 3, frame: CGRect(x: 3360, y: 0, width: 1920, height: 1080))
        ]
        let harness = try makeHarness(displays: displays)
        defer { harness.cleanup() }

        let lockItem = try await importVideo(named: "unified_lock", into: harness)
        let videoA = try await importVideo(named: "unified_base_a", into: harness)
        let videoB = try await importVideo(named: "unified_pin_b", into: harness)
        let validImage = try await importImage(named: "unified_valid_img", into: harness)
        let validImage2 = try await importImage(named: "unified_valid_img2", into: harness)

        _ = try await harness.stateStore.update { state in
            state.globalDesktopWallpaperID = videoA.id
            state.perMonitorOverrides = ["2": videoB.id]
        }
        await harness.engine.startAndRestore()

        let surface1 = try #require(harness.createdSurfaces.latestByDisplay["1"])
        let surface2 = try #require(harness.createdSurfaces.latestByDisplay["2"])
        let surface3 = try #require(harness.createdSurfaces.latestByDisplay["3"])

        // Lock Screen override suppresses static sync while updating unpinned displays.
        _ = try await harness.lockScreenBridge.applyLockScreen(wallpaper: lockItem)
        harness.desktopApplier.reset()

        try await harness.engine.applyToUnifiedDisplays(validImage)
        #expect(surface1.currentContent == .staticImage(URL(fileURLWithPath: validImage.filePath)))
        #expect(surface2.currentContent == .video(URL(fileURLWithPath: videoB.filePath)))
        #expect(surface3.currentContent == .staticImage(URL(fileURLWithPath: validImage.filePath)))
        #expect(harness.desktopApplier.calls().isEmpty)

        try await harness.lockScreenBridge.clearLockScreenOverride()

        // Validation errors reject offline/missing items cleanly.
        var offlineItem = validImage2
        offlineItem.availability = .offlineMissing
        await #expect(throws: WallpaperEngineError.wallpaperOffline(offlineItem.id)) {
            try await harness.engine.applyToUnifiedDisplays(offlineItem)
        }

        let missingPath = harness.baseURL.appendingPathComponent("missing_unified.png").path
        var missingItem = validImage2
        missingItem.filePath = missingPath
        await #expect(throws: WallpaperEngineError.sourceFileMissing(missingPath)) {
            try await harness.engine.applyToUnifiedDisplays(missingItem)
        }

        // Render failure on display "3" rolls back display "1" to validImage while keeping pinned display "2" intact.
        surface3.stubbedStaticImageError = WallpaperEngineError.staticFrameUnavailable(validImage2.id)
        await #expect(throws: WallpaperEngineError.staticFrameUnavailable(validImage2.id)) {
            try await harness.engine.applyToUnifiedDisplays(validImage2)
        }
        surface3.stubbedStaticImageError = nil

        #expect(surface1.currentContent == .staticImage(URL(fileURLWithPath: validImage.filePath)))
        #expect(surface2.currentContent == .video(URL(fileURLWithPath: videoB.filePath)))
        #expect(surface3.currentContent == .staticImage(URL(fileURLWithPath: validImage.filePath)))
        #expect(harness.engine.activeAssignments == ["1": validImage.id, "2": videoB.id, "3": validImage.id])
        let stateAfterRenderFail = await harness.stateStore.currentState()
        #expect(stateAfterRenderFail.globalDesktopWallpaperID == validImage.id)
        #expect(stateAfterRenderFail.perMonitorOverrides == ["2": videoB.id])

        // Persistence failure rolls back both unpinned displays and leaves state.json untouched.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: harness.paths.appSupportDirectory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: harness.paths.appSupportDirectory.path)
        }

        await #expect(throws: (any Error).self) {
            try await harness.engine.applyToUnifiedDisplays(validImage2)
        }

        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: harness.paths.appSupportDirectory.path)

        #expect(surface1.currentContent == .staticImage(URL(fileURLWithPath: validImage.filePath)))
        #expect(surface2.currentContent == .video(URL(fileURLWithPath: videoB.filePath)))
        #expect(surface3.currentContent == .staticImage(URL(fileURLWithPath: validImage.filePath)))
        #expect(harness.engine.activeAssignments == ["1": validImage.id, "2": videoB.id, "3": validImage.id])
        let stateAfterSaveFail = await AppStateStore(paths: harness.paths, persistence: harness.persistence).load()
        #expect(stateAfterSaveFail.globalDesktopWallpaperID == validImage.id)
        #expect(stateAfterSaveFail.perMonitorOverrides == ["2": videoB.id])

        // Mid-flight cancellation during resolveFallbackURL propagates CancellationError and preserves state.
        let trigger = EngineCancellationTrigger()
        let cancelTempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceUnifiedCancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cancelTempURL) }
        let tempPaths = StoragePaths.temporary(baseURL: cancelTempURL)
        try tempPaths.ensureDirectoriesExist()
        let cancellingProvider = HookedStaticFrameProvider(
            fallback: ThumbnailGenerator(paths: tempPaths),
            errorToThrow: MediaPipelineError.thumbnailGenerationFailed(cancelTempURL.appendingPathComponent("cancelled.mp4"))
        ) { _ in
            trigger.cancel()
        }
        let cancelHarness = try makeHarness(displays: displays, staticFrameProvider: cancellingProvider)
        defer { cancelHarness.cleanup() }

        let cancelBaseImage = try await importImage(named: "cancel_base_img", into: cancelHarness)
        let cancelPinImage = try await importImage(named: "cancel_pin_img", into: cancelHarness)
        let cancelTargetVideo = try await importVideo(named: "cancel_target_video", into: cancelHarness)

        _ = try await cancelHarness.stateStore.update { state in
            state.globalDesktopWallpaperID = cancelBaseImage.id
            state.perMonitorOverrides = ["2": cancelPinImage.id]
        }
        await cancelHarness.engine.startAndRestore()

        let cancelGate = AsyncStream<Void>.makeStream()
        let cancelTask = Task {
            for await _ in cancelGate.stream { break }
            try await cancelHarness.engine.applyToUnifiedDisplays(cancelTargetVideo)
        }
        trigger.bind { cancelTask.cancel() }
        cancelGate.continuation.finish()

        await #expect(throws: CancellationError.self) {
            _ = try await cancelTask.value
        }

        let stateAfterCancel = await AppStateStore(paths: cancelHarness.paths, persistence: cancelHarness.persistence).load()
        #expect(stateAfterCancel.globalDesktopWallpaperID == cancelBaseImage.id)
        #expect(stateAfterCancel.perMonitorOverrides == ["2": cancelPinImage.id])
        #expect(cancelHarness.engine.activeAssignments == [
            "1": cancelBaseImage.id,
            "2": cancelPinImage.id,
            "3": cancelBaseImage.id
        ])
    }
}
