import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import WallspaceEngine
@testable import WallspaceCore

private enum EngineTestFixtureError: Error {
    case pixelBufferCreationFailed
    case imageContextCreationFailed
    case imageDestinationFailed
    case writerStartFailed(String)
    case writerFinishFailed(String)
}

private enum EngineTestFixtures {
    static func createSampleMP4(
        at url: URL,
        width: Int = 320,
        height: Int = 180,
        frameCount: Int = 10,
        fps: Int32 = 30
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
            throw EngineTestFixtureError.writerStartFailed("Cannot add video input to AVAssetWriter")
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw EngineTestFixtureError.writerStartFailed(writer.error?.localizedDescription ?? "Unknown start error")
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
                throw EngineTestFixtureError.pixelBufferCreationFailed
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
                throw EngineTestFixtureError.imageContextCreationFailed
            }

            let progress = CGFloat(frameIndex) / CGFloat(max(1, frameCount - 1))
            context.setFillColor(red: 0.12 + 0.5 * progress, green: 0.35, blue: 0.85 - 0.4 * progress, alpha: 1.0)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let presentationTime = CMTime(value: Int64(frameIndex), timescale: fps)
            if !adaptor.append(buffer, withPresentationTime: presentationTime) {
                throw EngineTestFixtureError.writerStartFailed(writer.error?.localizedDescription ?? "Append failed")
            }
        }

        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw EngineTestFixtureError.writerFinishFailed(writer.error?.localizedDescription ?? "Finish failed")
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
            throw EngineTestFixtureError.imageContextCreationFailed
        }

        context.setFillColor(red: 0.15, green: 0.6, blue: 0.85, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              ) else {
            throw EngineTestFixtureError.imageDestinationFailed
        }

        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw EngineTestFixtureError.imageDestinationFailed
        }
    }
}

private final class CancellationTrigger: @unchecked Sendable {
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

private final class CancellingStaticFrameProvider: StaticFrameProviding, @unchecked Sendable {
    private let trigger: CancellationTrigger
    private let errorToThrow: any Error

    init(trigger: CancellationTrigger, errorToThrow: any Error) {
        self.trigger = trigger
        self.errorToThrow = errorToThrow
    }

    func staticFrameURL(for item: WallpaperItem) async throws -> URL {
        trigger.cancel()
        throw errorToThrow
    }
}

private final class CancellingLockScreenAssetPreparer: LockScreenAssetPreparing, @unchecked Sendable {
    private let trigger: CancellationTrigger
    private let errorToThrow: any Error

    init(trigger: CancellationTrigger, errorToThrow: any Error) {
        self.trigger = trigger
        self.errorToThrow = errorToThrow
    }

    func prepareLockScreenAsset(for item: WallpaperItem) async throws -> URL {
        trigger.cancel()
        throw errorToThrow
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
    private var onCall: (@Sendable () -> Void)?

    init(stubbedError: (any Error)? = nil, onCall: (@Sendable () -> Void)? = nil) {
        self.stubbedError = stubbedError
        self.onCall = onCall
    }

    @MainActor
    func setDesktopImage(url: URL, forDisplayID displayID: String?) throws {
        let errorToThrow: (any Error)?
        let callback: (@Sendable () -> Void)?
        lock.lock()
        recordedCalls.append(Call(url: url, displayID: displayID))
        errorToThrow = stubbedError
        callback = onCall
        lock.unlock()

        callback?()
        if let errorToThrow {
            throw errorToThrow
        }
    }

    func calls() -> [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recordedCalls
    }
}

private final class ObserverBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: MonitorObserver?

    var observer: MonitorObserver? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            stored = newValue
        }
    }
}

private final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storedEvents: [MonitorEvent] = []

    func append(_ event: MonitorEvent) {
        lock.lock()
        storedEvents.append(event)
        lock.unlock()
    }

    func events() -> [MonitorEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storedEvents
    }
}

@Suite("LockScreen and Static Applier Tests")
struct LockScreenAndStaticApplierTests {
    private func makeWorkspace() throws -> (baseURL: URL, paths: StoragePaths) {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceEngineLockScreenTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()
        return (baseURL, paths)
    }

    @Test("StaticWallpaperApplier resolves images directly, extracts video frames, and validates errors")
    func testStaticApplierResolvesImageDirectlyAndExtractsVideoFrame() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let imageURL = baseURL.appendingPathComponent("still.png")
        let videoURL = baseURL.appendingPathComponent("loop.mp4")
        try EngineTestFixtures.createSamplePNG(at: imageURL, width: 64, height: 64)
        try await EngineTestFixtures.createSampleMP4(at: videoURL, width: 320, height: 180, frameCount: 10, fps: 30)

        let inspector = MediaMetadataInspector()
        let imageMeta = try await inspector.probe(url: imageURL)
        let videoMeta = try await inspector.probe(url: videoURL)

        let imageItem = WallpaperItem(
            title: "Still",
            category: "Minimal",
            mediaKind: .image,
            sourceKind: .copiedImport,
            filePath: imageURL.path,
            metadata: imageMeta,
            availability: .available
        )
        let videoItem = WallpaperItem(
            title: "Loop",
            category: "Abstract",
            mediaKind: .video,
            sourceKind: .copiedImport,
            filePath: videoURL.path,
            metadata: videoMeta,
            availability: .available
        )
        let offlineItem = WallpaperItem(
            title: "Offline",
            category: "Abstract",
            mediaKind: .video,
            sourceKind: .watchedFolder,
            filePath: videoURL.path,
            metadata: videoMeta,
            availability: .offlineMissing
        )
        let missingPath = baseURL.appendingPathComponent("missing.png").path
        let missingDiskItem = WallpaperItem(
            title: "Missing",
            category: "Minimal",
            mediaKind: .image,
            sourceKind: .copiedImport,
            filePath: missingPath,
            metadata: imageMeta,
            availability: .available
        )
        let corruptVideoURL = baseURL.appendingPathComponent("corrupt.mp4")
        try Data("not-a-video".utf8).write(to: corruptVideoURL)
        let corruptVideoItem = WallpaperItem(
            title: "Corrupt",
            category: "Abstract",
            mediaKind: .video,
            sourceKind: .copiedImport,
            filePath: corruptVideoURL.path,
            metadata: videoMeta,
            availability: .available
        )

        let generator = ThumbnailGenerator(paths: paths)
        let mockApplier = MockDesktopImageApplier()
        let logger = AppLogger(logFileURL: paths.logFileURL)
        let applier = StaticWallpaperApplier(
            thumbnailGenerator: generator,
            imageApplier: mockApplier,
            logger: logger
        )

        let appliedImageURL = try await applier.applyDesktopStaticImage(for: imageItem, displayID: "12345")
        #expect(appliedImageURL == URL(fileURLWithPath: imageItem.filePath))

        let appliedVideoFrameURL = try await applier.applyDesktopStaticImage(for: videoItem)
        #expect(appliedVideoFrameURL.deletingLastPathComponent().standardizedFileURL == paths.staticFramesDirectory.standardizedFileURL)
        #expect(appliedVideoFrameURL.pathExtension.lowercased() == "png")
        #expect(FileManager.default.fileExists(atPath: appliedVideoFrameURL.path))

        let frameSource = try #require(CGImageSourceCreateWithURL(appliedVideoFrameURL as CFURL, nil))
        #expect(CGImageSourceCreateImageAtIndex(frameSource, 0, nil) != nil)

        #expect(mockApplier.calls() == [
            MockDesktopImageApplier.Call(url: URL(fileURLWithPath: imageItem.filePath), displayID: "12345"),
            MockDesktopImageApplier.Call(url: appliedVideoFrameURL, displayID: nil)
        ])

        await #expect(throws: WallpaperEngineError.wallpaperOffline(offlineItem.id)) {
            _ = try await applier.applyDesktopStaticImage(for: offlineItem)
        }
        await #expect(throws: WallpaperEngineError.sourceFileMissing(missingPath)) {
            _ = try await applier.applyDesktopStaticImage(for: missingDiskItem)
        }
        await #expect(throws: WallpaperEngineError.staticFrameUnavailable(corruptVideoItem.id)) {
            _ = try await applier.applyDesktopStaticImage(for: corruptVideoItem)
        }

        let logs = await logger.readLogs()
        #expect(logs.contains("[ERROR]"))
    }

    @Test("StaticWallpaperApplier propagates CancellationError without logging error")
    func testStaticApplierCancellationPropagatesWithoutErrorLog() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let videoURL = baseURL.appendingPathComponent("cancel.mp4")
        try await EngineTestFixtures.createSampleMP4(at: videoURL, width: 320, height: 180, frameCount: 6, fps: 30)
        let videoMeta = try await MediaMetadataInspector().probe(url: videoURL)
        let videoItem = WallpaperItem(
            title: "Cancel",
            category: "Space",
            mediaKind: .video,
            sourceKind: .copiedImport,
            filePath: videoURL.path,
            metadata: videoMeta
        )

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let applier = StaticWallpaperApplier(
            thumbnailGenerator: ThumbnailGenerator(paths: paths),
            imageApplier: MockDesktopImageApplier(),
            logger: logger
        )

        let gate = AsyncStream<Void>.makeStream()
        let task = Task {
            for await _ in gate.stream { break }
            return try await applier.applyDesktopStaticImage(for: videoItem)
        }
        task.cancel()
        gate.continuation.finish()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }

        let logs = await logger.readLogs()
        #expect(!logs.contains("[ERROR]"))
    }

    @Test("StaticWallpaperApplier and LockScreenWallpaperBridge propagate CancellationError when catching wrapped failures under cancellation")
    func testWrappedFailureUnderCancellationPropagatesCancellationWithoutErrorOrWarningLogs() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let imageURL = baseURL.appendingPathComponent("cancel_still.png")
        let videoURL = baseURL.appendingPathComponent("cancel_loop.mp4")
        try EngineTestFixtures.createSamplePNG(at: imageURL, width: 64, height: 64)
        try await EngineTestFixtures.createSampleMP4(at: videoURL, width: 320, height: 180, frameCount: 6, fps: 30)

        let inspector = MediaMetadataInspector()
        let imageItem = WallpaperItem(
            title: "Cancel Still",
            category: "Minimal",
            mediaKind: .image,
            sourceKind: .copiedImport,
            filePath: imageURL.path,
            metadata: try await inspector.probe(url: imageURL)
        )
        let videoItem = WallpaperItem(
            title: "Cancel Loop",
            category: "Space",
            mediaKind: .video,
            sourceKind: .copiedImport,
            filePath: videoURL.path,
            metadata: try await inspector.probe(url: videoURL)
        )

        let logger = AppLogger(logFileURL: paths.logFileURL)

        // 1. StaticWallpaperApplier.resolveStaticImageURL + applyDesktopStaticImage when thumbnailGenerator throws wrapped failure under cancellation.
        let frameTrigger = CancellationTrigger()
        let frameApplier = StaticWallpaperApplier(
            staticFrameProvider: CancellingStaticFrameProvider(
                trigger: frameTrigger,
                errorToThrow: MediaPipelineError.thumbnailGenerationFailed(videoURL)
            ),
            imageApplier: MockDesktopImageApplier(),
            logger: logger
        )

        let resolveGate = AsyncStream<Void>.makeStream()
        let resolveTask = Task {
            for await _ in resolveGate.stream { break }
            return try await frameApplier.resolveStaticImageURL(for: videoItem)
        }
        frameTrigger.bind { resolveTask.cancel() }
        resolveGate.continuation.finish()

        await #expect(throws: CancellationError.self) {
            _ = try await resolveTask.value
        }

        let applyVideoTrigger = CancellationTrigger()
        let applyVideoApplier = StaticWallpaperApplier(
            staticFrameProvider: CancellingStaticFrameProvider(
                trigger: applyVideoTrigger,
                errorToThrow: MediaPipelineError.thumbnailGenerationFailed(videoURL)
            ),
            imageApplier: MockDesktopImageApplier(),
            logger: logger
        )
        let applyVideoGate = AsyncStream<Void>.makeStream()
        let applyVideoTask = Task {
            for await _ in applyVideoGate.stream { break }
            return try await applyVideoApplier.applyDesktopStaticImage(for: videoItem)
        }
        applyVideoTrigger.bind { applyVideoTask.cancel() }
        applyVideoGate.continuation.finish()

        await #expect(throws: CancellationError.self) {
            _ = try await applyVideoTask.value
        }

        // 2. StaticWallpaperApplier.applyDesktopStaticImage when DesktopImageApplying throws non-CancellationError under cancellation.
        let desktopTrigger = CancellationTrigger()
        let desktopApplier = MockDesktopImageApplier(
            stubbedError: WallpaperEngineError.displayNotFound("1"),
            onCall: { desktopTrigger.cancel() }
        )
        let imageApplier = StaticWallpaperApplier(
            thumbnailGenerator: ThumbnailGenerator(paths: paths),
            imageApplier: desktopApplier,
            logger: logger
        )
        let imageGate = AsyncStream<Void>.makeStream()
        let imageTask = Task {
            for await _ in imageGate.stream { break }
            return try await imageApplier.applyDesktopStaticImage(for: imageItem, displayID: "1")
        }
        desktopTrigger.bind { imageTask.cancel() }
        imageGate.continuation.finish()

        await #expect(throws: CancellationError.self) {
            _ = try await imageTask.value
        }

        // 3. LockScreenWallpaperBridge.applyLockScreen when VideoConversionService/preparer throws wrapped failure under cancellation.
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let stateStore = AppStateStore(paths: paths, persistence: persistence)
        let bridgeMockApplier = MockDesktopImageApplier()
        let bridgeStaticApplier = StaticWallpaperApplier(
            thumbnailGenerator: ThumbnailGenerator(paths: paths),
            imageApplier: bridgeMockApplier,
            logger: logger
        )
        let prepTrigger = CancellationTrigger()
        let bridgeWithCancellingPrep = LockScreenWallpaperBridge(
            stateStore: stateStore,
            staticApplier: bridgeStaticApplier,
            assetPreparer: CancellingLockScreenAssetPreparer(
                trigger: prepTrigger,
                errorToThrow: MediaPipelineError.exportFailed(videoURL, "AVError operationCancelled")
            ),
            logger: logger
        )

        let prepGate = AsyncStream<Void>.makeStream()
        let prepTask = Task {
            for await _ in prepGate.stream { break }
            return try await bridgeWithCancellingPrep.applyLockScreen(wallpaper: videoItem)
        }
        prepTrigger.bind { prepTask.cancel() }
        prepGate.continuation.finish()

        await #expect(throws: CancellationError.self) {
            _ = try await prepTask.value
        }
        #expect(bridgeMockApplier.calls().isEmpty)
        #expect(await bridgeWithCancellingPrep.activeLockScreenWallpaperID() == nil)

        // 4. LockScreenWallpaperBridge.applyLockScreen when DesktopImageApplying throws non-CancellationError under cancellation.
        let lockDesktopTrigger = CancellationTrigger()
        let lockDesktopApplier = MockDesktopImageApplier(
            stubbedError: WallpaperEngineError.displayNotFound("1"),
            onCall: { lockDesktopTrigger.cancel() }
        )
        let lockStaticApplier = StaticWallpaperApplier(
            thumbnailGenerator: ThumbnailGenerator(paths: paths),
            imageApplier: lockDesktopApplier,
            logger: logger
        )
        let bridgeWithCancellingDesktop = LockScreenWallpaperBridge(
            stateStore: stateStore,
            staticApplier: lockStaticApplier,
            videoConverter: VideoConversionService(paths: paths, logger: logger),
            logger: logger
        )

        let lockDesktopGate = AsyncStream<Void>.makeStream()
        let lockDesktopTask = Task {
            for await _ in lockDesktopGate.stream { break }
            return try await bridgeWithCancellingDesktop.applyLockScreen(wallpaper: imageItem)
        }
        lockDesktopTrigger.bind { lockDesktopTask.cancel() }
        lockDesktopGate.continuation.finish()

        await #expect(throws: CancellationError.self) {
            _ = try await lockDesktopTask.value
        }
        #expect(await bridgeWithCancellingDesktop.activeLockScreenWallpaperID() == nil)

        let logs = await logger.readLogs()
        #expect(!logs.contains("[ERROR]"))
        #expect(!logs.contains("[WARNING]"))
    }

    @Test("LockScreenWallpaperBridge arbitrates static sync and prepares lock screen asset")
    func testLockScreenBridgeArbitratesStaticSyncAndPreparesAsset() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let videoURL = baseURL.appendingPathComponent("lock_video.mp4")
        try await EngineTestFixtures.createSampleMP4(at: videoURL, width: 320, height: 180, frameCount: 10, fps: 30)
        let videoMeta = try await MediaMetadataInspector().probe(url: videoURL)
        let videoItem = WallpaperItem(
            title: "Lock Video",
            category: "Space",
            mediaKind: .video,
            sourceKind: .copiedImport,
            filePath: videoURL.path,
            metadata: videoMeta,
            availability: .available
        )

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let stateStore = AppStateStore(paths: paths, persistence: persistence)
        let mockApplier = MockDesktopImageApplier()
        let staticApplier = StaticWallpaperApplier(
            thumbnailGenerator: ThumbnailGenerator(paths: paths),
            imageApplier: mockApplier,
            logger: logger
        )
        let videoConverter = VideoConversionService(paths: paths, logger: logger)
        let bridge = LockScreenWallpaperBridge(
            stateStore: stateStore,
            staticApplier: staticApplier,
            videoConverter: videoConverter,
            logger: logger
        )

        #expect(bridge.isLiveExtensionAvailable == false)
        #expect(await bridge.shouldSuppressDesktopStaticSync() == false)
        #expect(await bridge.activeLockScreenWallpaperID() == nil)

        let appliedURL = try await bridge.applyLockScreen(wallpaper: videoItem)

        #expect(await bridge.shouldSuppressDesktopStaticSync() == true)
        #expect(await bridge.activeLockScreenWallpaperID() == videoItem.id)
        #expect(await stateStore.currentState().lockScreenWallpaperID == videoItem.id)

        let calls = mockApplier.calls()
        #expect(calls.count == 1)
        #expect(calls.first?.displayID == nil)
        #expect(calls.first?.url == appliedURL)
        #expect(FileManager.default.fileExists(atPath: appliedURL.path))

        let preparedMovURL = paths.preparedLockScreenDirectory.appendingPathComponent(
            "\(videoItem.id.uuidString).mov",
            isDirectory: false
        )
        #expect(FileManager.default.fileExists(atPath: preparedMovURL.path))

        try await bridge.clearLockScreenOverride()
        #expect(await bridge.shouldSuppressDesktopStaticSync() == false)
        #expect(await bridge.activeLockScreenWallpaperID() == nil)
        #expect(await stateStore.currentState().lockScreenWallpaperID == nil)
    }

    @Test("LockScreenWallpaperBridge logs warning and continues static sync when video export fails")
    func testLockScreenBridgeBestEffortPreparationContinuesStaticSync() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let fakeVideoURL = baseURL.appendingPathComponent("broken_video.mp4")
        try Data("not-a-valid-mp4".utf8).write(to: fakeVideoURL)
        let imageURL = baseURL.appendingPathComponent("fallback.png")
        try EngineTestFixtures.createSamplePNG(at: imageURL, width: 64, height: 64)

        let corruptVideoItem = WallpaperItem(
            title: "Broken",
            category: "Abstract",
            mediaKind: .video,
            sourceKind: .copiedImport,
            filePath: fakeVideoURL.path,
            metadata: WallpaperMetadata(width: 320, height: 180)
        )

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let stateStore = AppStateStore(paths: paths, persistence: persistence)
        let mockApplier = MockDesktopImageApplier()
        let staticApplier = StaticWallpaperApplier(
            thumbnailGenerator: ThumbnailGenerator(paths: paths),
            imageApplier: mockApplier,
            logger: logger
        )
        let bridge = LockScreenWallpaperBridge(
            stateStore: stateStore,
            staticApplier: staticApplier,
            videoConverter: VideoConversionService(paths: paths, logger: logger),
            logger: logger
        )

        // Pre-populate a valid cached static frame so static sync succeeds while conversion fails.
        let cachedFrameURL = paths.staticFramesDirectory.appendingPathComponent("\(corruptVideoItem.id.uuidString).png")
        try FileManager.default.copyItem(at: imageURL, to: cachedFrameURL)

        let appliedURL = try await bridge.applyLockScreen(wallpaper: corruptVideoItem)
        #expect(appliedURL.standardizedFileURL == cachedFrameURL.standardizedFileURL)
        #expect(await bridge.activeLockScreenWallpaperID() == corruptVideoItem.id)
        #expect(mockApplier.calls().count == 1)

        let logs = await logger.readLogs()
        #expect(logs.contains("[WARNING]"))

        let offlineItem = WallpaperItem(
            title: "Offline Lock",
            category: "Abstract",
            mediaKind: .image,
            sourceKind: .watchedFolder,
            filePath: imageURL.path,
            metadata: WallpaperMetadata(width: 64, height: 64),
            availability: .offlineMissing
        )
        await #expect(throws: WallpaperEngineError.wallpaperOffline(offlineItem.id)) {
            _ = try await bridge.applyLockScreen(wallpaper: offlineItem)
        }

        let missingPath = baseURL.appendingPathComponent("missing_lock.png").path
        let missingItem = WallpaperItem(
            title: "Missing Lock",
            category: "Abstract",
            mediaKind: .image,
            sourceKind: .copiedImport,
            filePath: missingPath,
            metadata: WallpaperMetadata(width: 64, height: 64)
        )
        await #expect(throws: WallpaperEngineError.sourceFileMissing(missingPath)) {
            _ = try await bridge.applyLockScreen(wallpaper: missingItem)
        }
        #expect(await bridge.activeLockScreenWallpaperID() == corruptVideoItem.id)
    }

    @Test("MonitorObserver delivers debounced notifications and stops cleanly including inside callback")
    func testMonitorObserverDeliversNotificationsAndStopsCleanly() async throws {
        let appCenter = NotificationCenter()
        let workspaceCenter = NotificationCenter()

        let collector = EventCollector()
        let (stream, continuation) = AsyncStream<MonitorEvent>.makeStream()
        let observer = MonitorObserver(
            appNotificationCenter: appCenter,
            workspaceNotificationCenter: workspaceCenter,
            debounceSeconds: 0.02
        )
        defer {
            observer.stop()
            continuation.finish()
        }

        observer.start { event in
            collector.append(event)
            continuation.yield(event)
        }

        appCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)

        let receivedFirstBatch: Set<MonitorEvent>? = try await withThrowingTaskGroup(of: Set<MonitorEvent>?.self) { group in
            group.addTask {
                var seen = Set<MonitorEvent>()
                for await event in stream {
                    seen.insert(event)
                    if seen.count == 3 {
                        return seen
                    }
                }
                return nil
            }
            group.addTask {
                try await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = try await group.next() ?? nil
            group.cancelAll()
            return first
        }

        #expect(receivedFirstBatch == [.screensChanged, .activeSpaceChanged, .systemDidWake])

        observer.stop()
        let countAfterStop = collector.events().count

        appCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(80))

        #expect(collector.events().count == countAfterStop)

        // Verify calling stop() directly from inside onEvent never deadlocks and drops subsequent queued events.
        let box = ObserverBox()
        let callbackCollector = EventCollector()
        let (stopStream, stopContinuation) = AsyncStream<MonitorEvent>.makeStream()

        let callbackObserver = MonitorObserver(
            appNotificationCenter: appCenter,
            workspaceNotificationCenter: workspaceCenter,
            debounceSeconds: 0.02
        )
        box.observer = callbackObserver
        defer {
            callbackObserver.stop()
            box.observer = nil
            stopContinuation.finish()
        }

        callbackObserver.start { event in
            callbackCollector.append(event)
            box.observer?.stop()
            stopContinuation.yield(event)
        }

        appCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)

        let firstCallbackEvent: MonitorEvent? = try await withThrowingTaskGroup(of: MonitorEvent?.self) { group in
            group.addTask {
                for await event in stopStream {
                    return event
                }
                return nil
            }
            group.addTask {
                try await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = try await group.next() ?? nil
            group.cancelAll()
            return first
        }

        #expect(firstCallbackEvent != nil)
        try await Task.sleep(for: .milliseconds(80))
        #expect(callbackCollector.events().count == 1)

        appCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await Task.sleep(for: .milliseconds(80))
        #expect(callbackCollector.events().count == 1)
    }

    @Test("DisplayDescriptor and SystemDesktopImageApplier handle display identifiers cleanly")
    @MainActor
    func testDisplayDescriptorAndSystemApplierErrorOnUnknownDisplay() throws {
        let descriptor = DisplayDescriptor(
            displayID: "69734466",
            cgDisplayID: 69734466,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        #expect(descriptor.scaleFactor == 2.0)
        #expect(descriptor.localizedName == "Display")
        #expect(descriptor.isMain == false)

        let displays = SystemScreenProvider().currentDisplays()
        for display in displays {
            #expect(display.displayID == String(display.cgDisplayID))
            #expect(display.scaleFactor > 0)
        }

        let applier = SystemDesktopImageApplier()
        let missingDisplayID = "nonexistent-display-id-\(UUID().uuidString)"
        let dummyURL = FileManager.default.temporaryDirectory.appendingPathComponent("unused.png")
        #expect(throws: WallpaperEngineError.displayNotFound(missingDisplayID)) {
            try applier.setDesktopImage(url: dummyURL, forDisplayID: missingDisplayID)
        }
    }
}
