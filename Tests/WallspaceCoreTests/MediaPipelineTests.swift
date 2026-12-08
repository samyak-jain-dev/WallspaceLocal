import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import WallspaceCore

private enum MediaFixtureError: Error {
    case pixelBufferCreationFailed
    case imageContextCreationFailed
    case imageDestinationFailed
    case writerStartFailed(String)
    case writerFinishFailed(String)
}

private enum MediaTestFixtures {
    static func createSampleMP4(
        at url: URL,
        width: Int = 320,
        height: Int = 180,
        frameCount: Int = 10,
        fps: Int32 = 30,
        transform: CGAffineTransform = .identity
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
        input.transform = transform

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
            throw MediaFixtureError.writerStartFailed("Cannot add video input to AVAssetWriter")
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw MediaFixtureError.writerStartFailed(writer.error?.localizedDescription ?? "Unknown start error")
        }
        writer.startSession(atSourceTime: .zero)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        for frameIndex in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }

            var pixelBuffer: CVPixelBuffer?
            let attributes = bufferAttributes as CFDictionary
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                attributes,
                &pixelBuffer
            )
            guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
                throw MediaFixtureError.pixelBufferCreationFailed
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
                throw MediaFixtureError.imageContextCreationFailed
            }

            let progress = CGFloat(frameIndex) / CGFloat(max(1, frameCount - 1))
            context.setFillColor(red: 0.15 + 0.6 * progress, green: 0.25, blue: 0.85 - 0.5 * progress, alpha: 1.0)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let presentationTime = CMTime(value: Int64(frameIndex), timescale: fps)
            if !adaptor.append(buffer, withPresentationTime: presentationTime) {
                throw MediaFixtureError.writerStartFailed(writer.error?.localizedDescription ?? "Append failed")
            }
        }

        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw MediaFixtureError.writerFinishFailed(writer.error?.localizedDescription ?? "Finish failed")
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
            throw MediaFixtureError.imageContextCreationFailed
        }

        context.setFillColor(red: 0.2, green: 0.55, blue: 0.9, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.95, green: 0.8, blue: 0.2, alpha: 1.0)
        context.fill(CGRect(x: 8, y: 8, width: max(1, width - 16), height: max(1, height - 16)))

        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              ) else {
            throw MediaFixtureError.imageDestinationFailed
        }

        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw MediaFixtureError.imageDestinationFailed
        }
    }

    static func createOrientedJPEG(at url: URL, width: Int = 80, height: Int = 40, exifOrientation: Int = 6) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw MediaFixtureError.imageContextCreationFailed
        }

        context.setFillColor(red: 0.9, green: 0.3, blue: 0.2, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.jpeg.identifier as CFString,
                  1,
                  nil
              ) else {
            throw MediaFixtureError.imageDestinationFailed
        }

        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: exifOrientation
        ]
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw MediaFixtureError.imageDestinationFailed
        }
    }

    static func createZeroByteFile(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
    }
}

@Suite("MediaPipeline Tests")
struct MediaPipelineTests {
    private func makeWorkspace() throws -> (baseURL: URL, paths: StoragePaths) {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceMediaPipelineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()
        return (baseURL, paths)
    }

    @Test("MediaMetadataInspector probes real video and image and rejects corrupt file")
    func testMetadataInspectorProbesRealVideoAndImageAndRejectsCorruptFile() async throws {
        let (baseURL, _) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let videoURL = baseURL.appendingPathComponent("sample.mp4")
        let imageURL = baseURL.appendingPathComponent("sample.png")
        let corruptURL = baseURL.appendingPathComponent("corrupt.mp4")

        try await MediaTestFixtures.createSampleMP4(at: videoURL, width: 320, height: 180, frameCount: 10, fps: 30)
        try MediaTestFixtures.createSamplePNG(at: imageURL, width: 64, height: 64)
        try MediaTestFixtures.createZeroByteFile(at: corruptURL)

        let inspector = MediaMetadataInspector()

        let videoMetadata = try await inspector.probe(url: videoURL)
        #expect(videoMetadata.width == 320)
        #expect(videoMetadata.height == 180)
        #expect((videoMetadata.durationSeconds ?? 0) > 0.1)
        #expect(videoMetadata.fileSizeBytes > 0)
        #expect(videoMetadata.codec != nil)
        #expect((videoMetadata.fps ?? 0) > 0)

        let imageMetadata = try await inspector.probe(url: imageURL)
        #expect(imageMetadata.width == 64)
        #expect(imageMetadata.height == 64)
        #expect(imageMetadata.durationSeconds == nil)
        #expect(imageMetadata.fileSizeBytes > 0)

        var didThrowForCorrupt = false
        do {
            _ = try await inspector.probe(url: corruptURL)
        } catch {
            didThrowForCorrupt = true
        }
        #expect(didThrowForCorrupt)
    }

    @Test("ThumbnailGenerator creates and caches thumbnails and static frames on disk")
    func testThumbnailAndStaticFrameGenerationCachesOnDisk() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let videoURL = baseURL.appendingPathComponent("clip.mp4")
        let imageURL = baseURL.appendingPathComponent("still.png")
        try await MediaTestFixtures.createSampleMP4(at: videoURL, width: 320, height: 180, frameCount: 10, fps: 30)
        try MediaTestFixtures.createSamplePNG(at: imageURL, width: 64, height: 64)

        let inspector = MediaMetadataInspector()
        let videoMeta = try await inspector.probe(url: videoURL)
        let imageMeta = try await inspector.probe(url: imageURL)

        let videoItem = WallpaperItem(
            title: "Clip",
            category: "Abstract",
            mediaKind: .video,
            sourceKind: .copiedImport,
            filePath: videoURL.path,
            metadata: videoMeta
        )
        let imageItem = WallpaperItem(
            title: "Still",
            category: "Minimal",
            mediaKind: .image,
            sourceKind: .copiedImport,
            filePath: imageURL.path,
            metadata: imageMeta
        )

        let generator = ThumbnailGenerator(paths: paths)

        for item in [videoItem, imageItem] {
            let thumbURL = try await generator.thumbnailURL(for: item, maxDimension: 640)
            let frameURL = try await generator.staticFrameURL(for: item)

            #expect(thumbURL.deletingLastPathComponent().standardizedFileURL == paths.thumbnailsDirectory.standardizedFileURL)
            #expect(frameURL.deletingLastPathComponent().standardizedFileURL == paths.staticFramesDirectory.standardizedFileURL)
            #expect(FileManager.default.fileExists(atPath: thumbURL.path))
            #expect(FileManager.default.fileExists(atPath: frameURL.path))

            let thumbSource = try #require(CGImageSourceCreateWithURL(thumbURL as CFURL, nil))
            #expect(CGImageSourceCreateImageAtIndex(thumbSource, 0, nil) != nil)

            let frameSource = try #require(CGImageSourceCreateWithURL(frameURL as CFURL, nil))
            #expect(CGImageSourceCreateImageAtIndex(frameSource, 0, nil) != nil)

            let thumbAttrsBefore = try FileManager.default.attributesOfItem(atPath: thumbURL.path)
            let frameAttrsBefore = try FileManager.default.attributesOfItem(atPath: frameURL.path)
            let thumbMtimeBefore = try #require(thumbAttrsBefore[.modificationDate] as? Date)
            let frameMtimeBefore = try #require(frameAttrsBefore[.modificationDate] as? Date)

            try await Task.sleep(for: .milliseconds(50))

            let cachedThumbURL = try await generator.thumbnailURL(for: item, maxDimension: 640)
            let cachedFrameURL = try await generator.staticFrameURL(for: item)
            #expect(cachedThumbURL == thumbURL)
            #expect(cachedFrameURL == frameURL)

            let thumbAttrsAfter = try FileManager.default.attributesOfItem(atPath: thumbURL.path)
            let frameAttrsAfter = try FileManager.default.attributesOfItem(atPath: frameURL.path)
            let thumbMtimeAfter = try #require(thumbAttrsAfter[.modificationDate] as? Date)
            let frameMtimeAfter = try #require(frameAttrsAfter[.modificationDate] as? Date)
            #expect(thumbMtimeAfter == thumbMtimeBefore)
            #expect(frameMtimeAfter == frameMtimeBefore)
        }
    }

    @Test("VideoConversionService converts video to readable lock screen .mov and hits cache")
    func testVideoConversionProducesReadableLockScreenMov() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let videoURL = baseURL.appendingPathComponent("lock_source.mp4")
        let imageURL = baseURL.appendingPathComponent("lock_image.png")
        try await MediaTestFixtures.createSampleMP4(at: videoURL, width: 320, height: 180, frameCount: 10, fps: 30)
        try MediaTestFixtures.createSamplePNG(at: imageURL, width: 64, height: 64)

        let inspector = MediaMetadataInspector()
        let videoMeta = try await inspector.probe(url: videoURL)
        let imageMeta = try await inspector.probe(url: imageURL)

        let videoItem = WallpaperItem(
            title: "Lock Source",
            category: "Space",
            mediaKind: .video,
            sourceKind: .copiedImport,
            filePath: videoURL.path,
            metadata: videoMeta
        )
        let imageItem = WallpaperItem(
            title: "Lock Image",
            category: "Minimal",
            mediaKind: .image,
            sourceKind: .copiedImport,
            filePath: imageURL.path,
            metadata: imageMeta
        )

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let service = VideoConversionService(paths: paths, logger: logger)

        let outputMovURL = try await service.prepareLockScreenAsset(for: videoItem)
        #expect(outputMovURL.pathExtension.lowercased() == "mov")
        #expect(outputMovURL.deletingLastPathComponent().standardizedFileURL == paths.preparedLockScreenDirectory.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: outputMovURL.path))

        let convertedMeta = try await inspector.probe(url: outputMovURL)
        #expect(convertedMeta.width == 320)
        #expect(convertedMeta.height == 180)
        #expect((convertedMeta.durationSeconds ?? 0) > 0.1)

        let attrsBefore = try FileManager.default.attributesOfItem(atPath: outputMovURL.path)
        let mtimeBefore = try #require(attrsBefore[.modificationDate] as? Date)
        try await Task.sleep(for: .milliseconds(50))

        let cachedMovURL = try await service.prepareLockScreenAsset(for: videoItem)
        #expect(cachedMovURL == outputMovURL)
        let attrsAfter = try FileManager.default.attributesOfItem(atPath: outputMovURL.path)
        let mtimeAfter = try #require(attrsAfter[.modificationDate] as? Date)
        #expect(mtimeAfter == mtimeBefore)

        let outputPngURL = try await service.prepareLockScreenAsset(for: imageItem)
        #expect(outputPngURL.pathExtension.lowercased() == "png")
        #expect(outputPngURL.deletingLastPathComponent().standardizedFileURL == paths.preparedLockScreenDirectory.standardizedFileURL)
        let convertedImageMeta = try await inspector.probe(url: outputPngURL)
        #expect(convertedImageMeta.width == 64)
        #expect(convertedImageMeta.height == 64)

        let pngAttrsBefore = try FileManager.default.attributesOfItem(atPath: outputPngURL.path)
        let pngMtimeBefore = try #require(pngAttrsBefore[.modificationDate] as? Date)
        try await Task.sleep(for: .milliseconds(50))
        let cachedPngURL = try await service.prepareLockScreenAsset(for: imageItem)
        #expect(cachedPngURL == outputPngURL)
        let pngAttrsAfter = try FileManager.default.attributesOfItem(atPath: outputPngURL.path)
        let pngMtimeAfter = try #require(pngAttrsAfter[.modificationDate] as? Date)
        #expect(pngMtimeAfter == pngMtimeBefore)
    }

    @Test("MetadataInspector handles rotated video and EXIF-oriented image and typed errors")
    func testRotatedMediaAndTypedPipelineErrors() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let rotatedVideoURL = baseURL.appendingPathComponent("rotated.mp4")
        let rotatedImageURL = baseURL.appendingPathComponent("rotated.jpg")
        let textURL = baseURL.appendingPathComponent("notes.txt")
        let corruptPNGURL = baseURL.appendingPathComponent("broken.png")

        try await MediaTestFixtures.createSampleMP4(
            at: rotatedVideoURL,
            width: 320,
            height: 180,
            frameCount: 6,
            fps: 30,
            transform: CGAffineTransform(rotationAngle: .pi / 2)
        )
        try MediaTestFixtures.createOrientedJPEG(at: rotatedImageURL, width: 80, height: 40, exifOrientation: 6)
        try Data("not media".utf8).write(to: textURL)
        try Data("not a png".utf8).write(to: corruptPNGURL)

        let inspector = MediaMetadataInspector()

        let rotatedVideoMeta = try await inspector.probe(url: rotatedVideoURL)
        #expect(rotatedVideoMeta.width == 180)
        #expect(rotatedVideoMeta.height == 320)

        let rotatedImageMeta = try await inspector.probe(url: rotatedImageURL)
        #expect(rotatedImageMeta.width == 40)
        #expect(rotatedImageMeta.height == 80)

        let generator = ThumbnailGenerator(paths: paths)
        let rotatedItem = WallpaperItem(
            title: "Rotated",
            category: "Abstract",
            mediaKind: .image,
            sourceKind: .copiedImport,
            filePath: rotatedImageURL.path,
            metadata: rotatedImageMeta
        )
        let staticFrameURL = try await generator.staticFrameURL(for: rotatedItem)
        let staticMeta = try await inspector.probe(url: staticFrameURL)
        #expect(staticMeta.width == 40)
        #expect(staticMeta.height == 80)

        await #expect(throws: MediaPipelineError.unsupportedMediaType(textURL)) {
            _ = try await inspector.probe(url: textURL)
        }
        await #expect(throws: MediaPipelineError.unreadableImage(corruptPNGURL)) {
            _ = try await inspector.probe(url: corruptPNGURL)
        }
    }

    @Test("FolderWatcher detects nested subdirectory creation across multiple folders")
    func testFolderWatcherDetectsNestedSubdirectoryCreation() async throws {
        let (baseURL, _) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let folder1 = baseURL.appendingPathComponent("WatchOne", isDirectory: true)
        let folder2 = baseURL.appendingPathComponent("WatchTwo", isDirectory: true)
        try FileManager.default.createDirectory(at: folder1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder2, withIntermediateDirectories: true)

        let (stream, continuation) = AsyncStream<[URL]>.makeStream()
        let watcher = FolderWatcher(debounceSeconds: 0.15) { urls in
            continuation.yield(urls)
        }
        defer {
            watcher.stop()
            continuation.finish()
        }

        watcher.watch(folders: [folder1, folder2])
        // Allow FSEvents stream registration to settle before triggering file creation.
        try await Task.sleep(for: .milliseconds(250))

        let nestedDir = folder2.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let clipURL = nestedDir.appendingPathComponent("clip.mp4", isDirectory: false)
        try Data("video-placeholder".utf8).write(to: clipURL)

        let canonicalFolder2 = MediaFileSupport.canonicalPath(for: folder2)
        let matchedBatch: [URL]? = try await withThrowingTaskGroup(of: [URL]?.self) { group in
            group.addTask {
                for await batch in stream {
                    let hasFolder2Event = batch.contains { url in
                        let canonical = MediaFileSupport.canonicalPath(for: url)
                        return canonical == canonicalFolder2 || canonical.hasPrefix(canonicalFolder2 + "/")
                    }
                    if hasFolder2Event {
                        return batch
                    }
                }
                return nil
            }
            group.addTask {
                try await Task.sleep(for: .seconds(3))
                return nil
            }

            let first = try await group.next() ?? nil
            group.cancelAll()
            return first
        }

        let received = try #require(matchedBatch)
        #expect(received.contains { url in
            let canonical = MediaFileSupport.canonicalPath(for: url)
            return canonical == canonicalFolder2 || canonical.hasPrefix(canonicalFolder2 + "/")
        })

        // Verify replacing watch list with empty stops stream cleanly and idempotently.
        watcher.watch(folders: [])
        watcher.stop()
        watcher.stop()
    }

    @Test("FolderWatcher replaces watch list and allows stopping inside callback without deadlocking")
    func testFolderWatcherReplacesFoldersAndStopsSafelyInsideCallback() async throws {
        let (baseURL, _) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let folderA = baseURL.appendingPathComponent("FolderA", isDirectory: true)
        let folderB = baseURL.appendingPathComponent("FolderB", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)

        final class WatcherBox: @unchecked Sendable {
            private let lock = NSLock()
            private var storedWatcher: FolderWatcher?

            var watcher: FolderWatcher? {
                get {
                    lock.lock()
                    defer { lock.unlock() }
                    return storedWatcher
                }
                set {
                    lock.lock()
                    defer { lock.unlock() }
                    storedWatcher = newValue
                }
            }
        }
        let box = WatcherBox()
        let (stream, continuation) = AsyncStream<[URL]>.makeStream()

        let watcher = FolderWatcher(debounceSeconds: 0.1) { urls in
            box.watcher?.stop()
            continuation.yield(urls)
        }
        box.watcher = watcher
        defer {
            watcher.stop()
            box.watcher = nil
            continuation.finish()
        }

        watcher.watch(folders: [folderA])
        watcher.watch(folders: [folderB])
        try await Task.sleep(for: .milliseconds(250))

        // Changes in folderA should no longer be watched; folderB should deliver and stop inside callback.
        try Data("ignored".utf8).write(to: folderA.appendingPathComponent("ignored.mp4"))
        try Data("active".utf8).write(to: folderB.appendingPathComponent("active.mp4"))

        let canonicalFolderB = MediaFileSupport.canonicalPath(for: folderB)
        let matched = try await withThrowingTaskGroup(of: [URL]?.self) { group in
            group.addTask {
                for await batch in stream {
                    return batch
                }
                return nil
            }
            group.addTask {
                try await Task.sleep(for: .seconds(3))
                return nil
            }
            let first = try await group.next() ?? nil
            group.cancelAll()
            return first
        }

        let batch = try #require(matched)
        #expect(batch.contains { url in
            let canonical = MediaFileSupport.canonicalPath(for: url)
            return canonical == canonicalFolderB || canonical.hasPrefix(canonicalFolderB + "/")
        })
        #expect(!batch.contains { url in
            let canonical = MediaFileSupport.canonicalPath(for: url)
            return canonical.hasPrefix(MediaFileSupport.canonicalPath(for: folderA) + "/")
        })
    }

    @Test("Non-finite and out-of-range dimensions fail cleanly in MediaMetadataInspector and ThumbnailGenerator")
    func testNonFiniteAndOutOfBoundsDimensionsFailCleanly() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        #expect(MediaMetadataInspector.validatedDimensions(naturalSize: CGSize(width: CGFloat.nan, height: 100), preferredTransform: .identity) == nil)
        #expect(MediaMetadataInspector.validatedDimensions(naturalSize: CGSize(width: 100, height: CGFloat.infinity), preferredTransform: .identity) == nil)
        #expect(MediaMetadataInspector.validatedDimensions(naturalSize: CGSize(width: 0, height: 100), preferredTransform: .identity) == nil)
        #expect(MediaMetadataInspector.validatedDimensions(naturalSize: CGSize(width: CGFloat(Int.max), height: 100), preferredTransform: .identity) == nil)
        #expect(MediaMetadataInspector.validatedDimensions(
            naturalSize: CGSize(width: 320, height: 180),
            preferredTransform: CGAffineTransform(a: .nan, b: 0, c: 0, d: 1, tx: 0, ty: 0)
        ) == nil)

        let rotated = MediaMetadataInspector.validatedDimensions(
            naturalSize: CGSize(width: 320, height: 180),
            preferredTransform: CGAffineTransform(rotationAngle: .pi / 2)
        )
        #expect(rotated?.width == 180)
        #expect(rotated?.height == 320)

        let imageURL = baseURL.appendingPathComponent("still.png")
        try MediaTestFixtures.createSamplePNG(at: imageURL, width: 64, height: 64)
        let meta = try await MediaMetadataInspector().probe(url: imageURL)
        let item = WallpaperItem(
            title: "Still",
            category: "Minimal",
            mediaKind: .image,
            sourceKind: .copiedImport,
            filePath: imageURL.path,
            metadata: meta
        )
        let generator = ThumbnailGenerator(paths: paths)

        for invalidDimension: CGFloat in [.nan, .infinity, -.infinity, 0, -10, CGFloat(Int.max)] {
            await #expect(throws: MediaPipelineError.thumbnailGenerationFailed(imageURL)) {
                _ = try await generator.thumbnailURL(for: item, maxDimension: invalidDimension)
            }
        }
    }

    @Test("ThumbnailGenerator and VideoConversionService replace stray directories and broken symlinks at cache destinations")
    func testCacheDestinationsReplaceStrayDirectoryAndBrokenSymlink() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let fileManager = FileManager.default
        let imageURL = baseURL.appendingPathComponent("still.png")
        let videoURL = baseURL.appendingPathComponent("clip.mp4")
        try MediaTestFixtures.createSamplePNG(at: imageURL, width: 64, height: 64)
        try await MediaTestFixtures.createSampleMP4(at: videoURL, width: 320, height: 180, frameCount: 6, fps: 30)

        let protectedTargetURL = baseURL.appendingPathComponent("protected.dat")
        let protectedData = Data("do-not-touch".utf8)
        try protectedData.write(to: protectedTargetURL)

        let inspector = MediaMetadataInspector()
        let imageItem = WallpaperItem(
            title: "Still",
            category: "Minimal",
            mediaKind: .image,
            sourceKind: .copiedImport,
            filePath: imageURL.path,
            metadata: try await inspector.probe(url: imageURL)
        )
        let videoItem = WallpaperItem(
            title: "Clip",
            category: "Abstract",
            mediaKind: .video,
            sourceKind: .copiedImport,
            filePath: videoURL.path,
            metadata: try await inspector.probe(url: videoURL)
        )

        let thumbStrayDir = paths.thumbnailsDirectory.appendingPathComponent("\(imageItem.id.uuidString)-128.jpg", isDirectory: true)
        try fileManager.createDirectory(at: thumbStrayDir, withIntermediateDirectories: true)
        try Data("stray".utf8).write(to: thumbStrayDir.appendingPathComponent("nested.txt"))

        let staticBrokenLink = paths.staticFramesDirectory.appendingPathComponent("\(imageItem.id.uuidString).png", isDirectory: false)
        try fileManager.createSymbolicLink(at: staticBrokenLink, withDestinationURL: baseURL.appendingPathComponent("missing.png"))

        let thumbValidLink = paths.thumbnailsDirectory.appendingPathComponent("\(videoItem.id.uuidString)-128.jpg", isDirectory: false)
        try fileManager.createSymbolicLink(at: thumbValidLink, withDestinationURL: protectedTargetURL)

        let lockVideoStrayDir = paths.preparedLockScreenDirectory.appendingPathComponent("\(videoItem.id.uuidString).mov", isDirectory: true)
        try fileManager.createDirectory(at: lockVideoStrayDir, withIntermediateDirectories: true)
        try Data("stray-mov".utf8).write(to: lockVideoStrayDir.appendingPathComponent("junk.bin"))

        let lockImageBrokenLink = paths.preparedLockScreenDirectory.appendingPathComponent("\(imageItem.id.uuidString).png", isDirectory: false)
        try fileManager.createSymbolicLink(at: lockImageBrokenLink, withDestinationURL: baseURL.appendingPathComponent("missing-lock.png"))

        let thumbGenerator = ThumbnailGenerator(paths: paths)
        let conversionService = VideoConversionService(paths: paths)

        let thumbURL = try await thumbGenerator.thumbnailURL(for: imageItem, maxDimension: 128)
        let staticURL = try await thumbGenerator.staticFrameURL(for: imageItem)
        let videoThumbURL = try await thumbGenerator.thumbnailURL(for: videoItem, maxDimension: 128)
        let lockMovURL = try await conversionService.prepareLockScreenAsset(for: videoItem)
        let lockPngURL = try await conversionService.prepareLockScreenAsset(for: imageItem)

        for outputURL in [thumbURL, staticURL, videoThumbURL, lockMovURL, lockPngURL] {
            let attrs = try fileManager.attributesOfItem(atPath: outputURL.path)
            #expect((attrs[.type] as? FileAttributeType) == .typeRegular)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            #expect(size > 0)
        }

        #expect(try Data(contentsOf: protectedTargetURL) == protectedData)
        #expect(try await inspector.probe(url: lockMovURL).width == 320)
        #expect(try await inspector.probe(url: lockPngURL).width == 64)
    }

    @Test("VideoConversionService propagates CancellationError without logging an error")
    func testVideoConversionCancellationDoesNotLogError() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let videoURL = baseURL.appendingPathComponent("cancel_source.mp4")
        try await MediaTestFixtures.createSampleMP4(at: videoURL, width: 320, height: 180, frameCount: 6, fps: 30)
        let meta = try await MediaMetadataInspector().probe(url: videoURL)
        let item = WallpaperItem(
            title: "Cancel",
            category: "Space",
            mediaKind: .video,
            sourceKind: .copiedImport,
            filePath: videoURL.path,
            metadata: meta
        )

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let service = VideoConversionService(paths: paths, logger: logger)

        let gate = AsyncStream<Void>.makeStream()
        let task = Task {
            for await _ in gate.stream { break }
            return try await service.prepareLockScreenAsset(for: item)
        }
        task.cancel()
        gate.continuation.finish()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }

        let logs = await logger.readLogs()
        #expect(!logs.contains("[ERROR]"))
    }
}
