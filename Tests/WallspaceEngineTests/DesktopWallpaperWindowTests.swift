import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import WallspaceEngine
@testable import WallspaceCore

private enum WindowTestFixtureError: Error {
    case imageContextCreationFailed
    case imageDestinationFailed
    case starterGenerationFailed
}

private final class FailureRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var reasons: [String] = []

    func record(_ reason: String) {
        lock.lock()
        reasons.append(reason)
        lock.unlock()
    }

    func recordedReasons() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return reasons
    }
}

@Suite("Desktop Wallpaper Window Tests", .serialized)
@MainActor
struct DesktopWallpaperWindowTests {
    private func ensureAppKitInitialized() {
        _ = NSApplication.shared
    }

    private func makeWorkspace() throws -> (baseURL: URL, paths: StoragePaths) {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceWindowTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()
        return (baseURL, paths)
    }

    private func generateSampleMP4(paths: StoragePaths) async throws -> URL {
        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let library = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: MediaMetadataInspector(),
            logger: logger
        )
        let spec = StarterWallpaperGenerator.defaultSpecs[0]
        let generator = StarterWallpaperGenerator(
            paths: paths,
            specs: [spec],
            width: 160,
            height: 90,
            fps: 12,
            durationSeconds: 1.0,
            logger: logger
        )
        let items = try await generator.ensureStartersExist(registerIn: library)
        guard let first = items.first else {
            throw WindowTestFixtureError.starterGenerationFailed
        }
        return URL(fileURLWithPath: first.filePath)
    }

    private func createSamplePNG(at url: URL, width: Int = 64, height: Int = 64) throws {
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
            throw WindowTestFixtureError.imageContextCreationFailed
        }

        context.setFillColor(red: 0.2, green: 0.55, blue: 0.85, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              ) else {
            throw WindowTestFixtureError.imageDestinationFailed
        }

        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw WindowTestFixtureError.imageDestinationFailed
        }
    }

    private func makeDisplayDescriptor(frame: CGRect = CGRect(x: 0, y: 0, width: 1280, height: 720)) -> DisplayDescriptor {
        DisplayDescriptor(
            displayID: "101",
            cgDisplayID: 101,
            frame: frame,
            visibleFrame: CGRect(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: max(1, frame.height - 25)),
            scaleFactor: 2.0,
            localizedName: "Test Display",
            isMain: true
        )
    }

    private func awaitFirstFailure(from stream: AsyncStream<String>, timeoutSeconds: Double = 3.0) async throws -> String? {
        try await withThrowingTaskGroup(of: String?.self) { group in
            group.addTask {
                for await reason in stream {
                    return reason
                }
                return nil
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeoutSeconds))
                return nil
            }
            let first = try await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    @Test("DesktopWallpaperWindow configures borderless desktop level, collection behavior, focus rejection, and frame updates")
    func testDesktopWindowPropertiesMatchDesktopLevelSpec() {
        ensureAppKitInitialized()

        let initialFrame = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let window = DesktopWallpaperWindow(display: makeDisplayDescriptor(frame: initialFrame))
        defer { window.clearAndClose() }

        let expectedCollection: NSWindow.CollectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary
        ]

        #expect(window.displayID == "101")
        #expect(window.styleMask == [.borderless])
        #expect(window.level.rawValue == Int(CGWindowLevelForKey(.desktopWindow)))
        #expect(window.ignoresMouseEvents == true)
        #expect(window.hasShadow == false)
        #expect(window.isOpaque == true)
        #expect(window.backgroundColor == .black)
        #expect(window.isReleasedWhenClosed == false)
        #expect(window.canBecomeKey == false)
        #expect(window.canBecomeMain == false)
        #expect(window.collectionBehavior.contains(expectedCollection))
        #expect(window.currentContent == .none)
        #expect(window.isPaused == false)
        #expect(window.desiredPlaybackRate == 1.0)
        #expect(window.currentFrame == initialFrame)
        #expect(window.frame == initialFrame)

        let updatedFrame = CGRect(x: 40, y: 60, width: 1024, height: 640)
        window.updateFrame(updatedFrame)
        #expect(window.currentFrame == updatedFrame)
        #expect(window.frame == updatedFrame)
        if let container = window.contentView as? DesktopSurfaceContainerView {
            #expect(container.bounds.size == updatedFrame.size)
            #expect(container.staticImageLayer.frame == container.bounds)
            #expect(container.playerLayer.frame == container.bounds)
        } else {
            Issue.record("Expected DesktopSurfaceContainerView as contentView")
        }
    }

    @Test("Changing playback rate while paused does not unpause video")
    func testPlaybackRateChangeWhilePausedDoesNotUnpauseVideo() async throws {
        ensureAppKitInitialized()
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let videoURL = try await generateSampleMP4(paths: paths)
        let window = DesktopWallpaperWindow(display: makeDisplayDescriptor())
        defer { window.clearAndClose() }

        window.displayVideo(
            url: videoURL,
            playbackRate: 1.0,
            paused: true,
            fallbackImageURL: nil
        ) { _ in }

        #expect(window.currentContent == .video(videoURL))
        #expect(window.isPaused == true)
        #expect(window.desiredPlaybackRate == 1.0)
        #expect(window.isPlayerLayerHidden == false)

        let player = try #require(window.activePlayer)
        #expect(player.rate == 0)
        #expect(player.isMuted == true)
        #expect(player.volume == 0)
        #expect(player.preventsDisplaySleepDuringVideoPlayback == false)
        #expect(player.actionAtItemEnd == .none)

        window.setPlaybackRate(1.5)
        #expect(window.isPaused == true)
        #expect(window.desiredPlaybackRate == 1.5)
        #expect(window.activePlayer?.rate == 0)

        window.setPaused(false)
        #expect(window.isPaused == false)
        #expect(window.activePlayer?.rate == 1.5)

        window.setPaused(true)
        #expect(window.isPaused == true)
        #expect(window.activePlayer?.rate == 0)

        window.clearAndClose()
        #expect(window.activePlayer == nil)
        #expect(window.currentContent == .none)
    }

    @Test("Corrupt 0-byte video fails over to static fallback image and fires failure handler once")
    func testCorruptVideoFailsOverToStaticFallbackAndCallsHandler() async throws {
        ensureAppKitInitialized()
        let (baseURL, _) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let corruptURL = baseURL.appendingPathComponent("corrupt_zero.mp4")
        try Data().write(to: corruptURL)
        let fallbackPNG = baseURL.appendingPathComponent("fallback.png")
        try createSamplePNG(at: fallbackPNG)

        let window = DesktopWallpaperWindow(display: makeDisplayDescriptor())
        defer { window.clearAndClose() }

        let recorder = FailureRecorder()
        let (stream, continuation) = AsyncStream<String>.makeStream()
        defer { continuation.finish() }

        window.displayVideo(
            url: corruptURL,
            playbackRate: 1.0,
            paused: false,
            fallbackImageURL: fallbackPNG
        ) { reason in
            recorder.record(reason)
            continuation.yield(reason)
        }

        let failureReason = try await awaitFirstFailure(from: stream, timeoutSeconds: 3.0)
        try await Task.sleep(for: .milliseconds(50))

        #expect(failureReason != nil)
        #expect(recorder.recordedReasons().count == 1)
        #expect(window.activePlayer == nil)
        #expect(window.isPlayerLayerHidden == true)
        #expect(window.staticImageLayerHasContents == true)
        #expect(window.currentContent == .staticImage(fallbackPNG))
    }

    @Test("Displaying static image tears down video playback and clearAndClose is idempotent")
    func testStaticImageDisplayTearsDownVideoAndClearAndCloseIsIdempotent() async throws {
        ensureAppKitInitialized()
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let videoURL = try await generateSampleMP4(paths: paths)
        let pngURL = baseURL.appendingPathComponent("still.png")
        try createSamplePNG(at: pngURL)

        let window = DesktopWallpaperWindow(display: makeDisplayDescriptor())
        defer { window.clearAndClose() }

        weak var weakPlayer: AVQueuePlayer?
        try autoreleasepool {
            window.displayVideo(
                url: videoURL,
                playbackRate: 1.0,
                paused: false,
                fallbackImageURL: nil
            ) { _ in }

            weakPlayer = window.activePlayer
            #expect(weakPlayer != nil)
            #expect(window.currentContent == .video(videoURL))
            #expect(window.isPlayerLayerHidden == false)

            try window.displayStaticImage(url: pngURL)
        }

        #expect(window.activePlayer == nil)
        for _ in 0..<50 {
            if weakPlayer == nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(weakPlayer == nil)
        #expect(window.isPlayerLayerHidden == true)
        #expect(window.currentContent == .staticImage(pngURL))
        #expect(window.staticImageLayerHasContents == true)

        window.clearAndClose()
        window.clearAndClose()

        #expect(window.currentContent == .none)
        #expect(window.staticImageLayerHasContents == false)
        #expect(window.activePlayer == nil)
        #expect(window.isPlayerLayerHidden == true)
    }

    @Test("Non-zero corrupt video triggers AVFoundation failure fallback, static validation throws, and playback rate sanitizes")
    func testNonZeroCorruptVideoFallbackStaticValidationAndRateSanitization() async throws {
        ensureAppKitInitialized()
        let (baseURL, _) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let garbageVideoURL = baseURL.appendingPathComponent("garbage.mp4")
        try Data("not-a-valid-mp4-container".utf8).write(to: garbageVideoURL)
        let badImageURL = baseURL.appendingPathComponent("not_an_image.png")
        try Data("invalid-png".utf8).write(to: badImageURL)
        let missingImageURL = baseURL.appendingPathComponent("missing.png")
        let fallbackPNG = baseURL.appendingPathComponent("fallback.png")
        try createSamplePNG(at: fallbackPNG)

        let window = DesktopWallpaperWindow(display: makeDisplayDescriptor())
        defer { window.clearAndClose() }

        window.setPlaybackRate(.nan)
        #expect(window.desiredPlaybackRate == 1.0)
        window.setPlaybackRate(-2.0)
        #expect(window.desiredPlaybackRate == 0.1)

        #expect(throws: WallpaperEngineError.sourceFileMissing(missingImageURL.path)) {
            try window.displayStaticImage(url: missingImageURL)
        }
        #expect(throws: WallpaperEngineError.self) {
            try window.displayStaticImage(url: badImageURL)
        }

        let recorder = FailureRecorder()
        let (stream, continuation) = AsyncStream<String>.makeStream()
        defer { continuation.finish() }

        window.displayVideo(
            url: garbageVideoURL,
            playbackRate: .infinity,
            paused: false,
            fallbackImageURL: fallbackPNG
        ) { reason in
            recorder.record(reason)
            continuation.yield(reason)
        }

        #expect(window.desiredPlaybackRate == 1.0)
        let reason = try await awaitFirstFailure(from: stream, timeoutSeconds: 5.0)
        try await Task.sleep(for: .milliseconds(50))

        #expect(reason != nil)
        #expect(recorder.recordedReasons().count == 1)
        #expect(window.activePlayer == nil)
        #expect(window.isPlayerLayerHidden == true)
        #expect(window.staticImageLayerHasContents == true)
        #expect(window.currentContent == .staticImage(fallbackPNG))
    }
}
