import AVFoundation
import Foundation
import Testing
@testable import WallspaceCore

@Suite("StarterWallpaperGenerator, CacheManager, and DeepLinkParser Tests")
struct StarterCacheDeepLinkTests {
    private func makeWorkspace() throws -> (baseURL: URL, paths: StoragePaths) {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceStarterCacheDeepLinkTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()
        return (baseURL, paths)
    }

    @Test("StarterWallpaperGenerator creates 6 playable looping MP4s and is idempotent")
    func testStarterGeneratorCreatesSixPlayableLoopingMP4sAndIsIdempotent() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let inspector = MediaMetadataInspector()
        let library = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: inspector,
            logger: logger
        )
        let generator = StarterWallpaperGenerator(
            paths: paths,
            metadataProbe: inspector,
            width: 320,
            height: 180,
            fps: 10,
            durationSeconds: 0.4,
            logger: logger
        )

        let firstItems = try await generator.ensureStartersExist(registerIn: library)
        #expect(firstItems.count == 6)

        let startersDirContents = try FileManager.default.contentsOfDirectory(
            at: paths.startersDirectory,
            includingPropertiesForKeys: nil
        )
        let mp4Files = startersDirContents.filter { $0.pathExtension.lowercased() == "mp4" }
        #expect(mp4Files.count == 6)
        #expect(startersDirContents.allSatisfy { !$0.lastPathComponent.hasPrefix(".") })

        let expectedCategories: Set<String> = [
            "Abstract", "Nature", "Minimal", "Space", "Urban", "Monochrome"
        ]
        #expect(Set(firstItems.map(\.category)) == expectedCategories)
        #expect(firstItems.filter(\.isExclusive).count >= 2)
        #expect(firstItems.filter(\.isLockscreenExclusive).count >= 2)

        let canonicalStartersDir = MediaFileSupport.canonicalPath(for: paths.startersDirectory)
        var initialMtimes: [String: Date] = [:]

        for item in firstItems {
            #expect(item.mediaKind == .video)
            #expect(item.sourceKind == .starter)
            #expect(item.availability == .available)
            #expect(item.metadata.width == 320)
            #expect(item.metadata.height == 180)
            #expect(item.metadata.fileSizeBytes > 0)
            #expect((item.metadata.durationSeconds ?? 0) > 0.2)
            #expect(item.filePath.hasPrefix(canonicalStartersDir + "/"))
            #expect(FileManager.default.fileExists(atPath: item.filePath))

            let fileURL = URL(fileURLWithPath: item.filePath)
            let reProbed = try await inspector.probe(url: fileURL)
            #expect(reProbed.width == 320)
            #expect(reProbed.height == 180)
            #expect(reProbed.fileSizeBytes > 0)

            let asset = AVURLAsset(url: fileURL)
            let imageGenerator = AVAssetImageGenerator(asset: asset)
            imageGenerator.appliesPreferredTrackTransform = true
            let (firstFrame, _) = try await imageGenerator.image(at: .zero)
            #expect(firstFrame.width == 320)
            #expect(firstFrame.height == 180)

            let attrs = try FileManager.default.attributesOfItem(atPath: item.filePath)
            initialMtimes[item.filePath] = try #require(attrs[.modificationDate] as? Date)
        }

        try await Task.sleep(for: .milliseconds(50))

        let secondItems = try await generator.ensureStartersExist(registerIn: library)
        #expect(secondItems.map(\.id) == firstItems.map(\.id))
        #expect(await library.allItems().count == 6)

        for item in secondItems {
            let attrs = try FileManager.default.attributesOfItem(atPath: item.filePath)
            let currentMtime = try #require(attrs[.modificationDate] as? Date)
            #expect(currentMtime == initialMtimes[item.filePath])
        }
    }

    @Test("StarterWallpaperGenerator replaces zero-byte file and rejects invalid config")
    func testStarterGeneratorReplacesZeroByteAndValidatesConfig() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let inspector = MediaMetadataInspector()
        let library = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: inspector,
            logger: logger
        )

        let customSpec = StarterWallpaperSpec(
            slug: "custom-pulse",
            title: "Custom Pulse",
            category: "Abstract",
            tags: ["custom"],
            isExclusive: true,
            isLockscreenExclusive: false,
            palette: [
                StarterColorRGB(r: 0.1, g: 0.2, b: 0.5),
                StarterColorRGB(r: 0.7, g: 0.3, b: 0.8)
            ]
        )
        let destination = paths.startersDirectory.appendingPathComponent("custom-pulse.mp4", isDirectory: false)
        try Data().write(to: destination)

        let generator = StarterWallpaperGenerator(
            paths: paths,
            metadataProbe: inspector,
            specs: [customSpec],
            width: 320,
            height: 180,
            fps: 10,
            durationSeconds: 0.3,
            logger: logger
        )
        let items = try await generator.ensureStartersExist(registerIn: library)
        #expect(items.count == 1)
        #expect(items[0].metadata.fileSizeBytes > 0)
        #expect(items[0].metadata.width == 320)
        #expect(items[0].metadata.height == 180)

        let invalidGenerator = StarterWallpaperGenerator(
            paths: paths,
            metadataProbe: inspector,
            specs: [customSpec],
            width: 0,
            height: 180,
            fps: 10,
            durationSeconds: 0.4,
            logger: logger
        )
        await #expect(throws: StarterGeneratorError.invalidConfiguration) {
            _ = try await invalidGenerator.ensureStartersExist(registerIn: library)
        }

        let traversalSpec = StarterWallpaperSpec(
            slug: "../escape",
            title: "Bad",
            category: "Abstract",
            tags: [],
            isExclusive: false,
            isLockscreenExclusive: false,
            palette: [StarterColorRGB(r: 0.5, g: 0.5, b: 0.5)]
        )
        let traversalGenerator = StarterWallpaperGenerator(
            paths: paths,
            metadataProbe: inspector,
            specs: [traversalSpec],
            width: 320,
            height: 180,
            fps: 10,
            durationSeconds: 0.4,
            logger: logger
        )
        await #expect(throws: StarterGeneratorError.invalidConfiguration) {
            _ = try await traversalGenerator.ensureStartersExist(registerIn: library)
        }
    }

    @Test("CacheManager clears cache directories while preserving custom media, starters, and symlink targets")
    func testCacheManagerClearsCachesButPreservesCustomMediaAndStarters() async throws {
        let (baseURL, paths) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let fileManager = FileManager.default

        let thumbData = Data(repeating: 0xAA, count: 120)
        let nestedThumbData = Data(repeating: 0xBB, count: 80)
        let staticFrameData = Data(repeating: 0xCC, count: 256)
        let lockScreenData = Data(repeating: 0xDD, count: 512)
        let customMediaData = Data("precious-custom-video-bytes".utf8)
        let starterData = Data("precious-starter-video-bytes".utf8)
        let libraryStateData = Data("{\"schemaVersion\":1}".utf8)

        let thumbFile = paths.thumbnailsDirectory.appendingPathComponent("thumb1.jpg")
        let nestedThumbDir = paths.thumbnailsDirectory.appendingPathComponent("nested", isDirectory: true)
        try fileManager.createDirectory(at: nestedThumbDir, withIntermediateDirectories: true)
        let nestedThumbFile = nestedThumbDir.appendingPathComponent(".temp-thumb.tmp.jpg")
        let staticFrameFile = paths.staticFramesDirectory.appendingPathComponent("frame1.png")
        let lockScreenFile = paths.preparedLockScreenDirectory.appendingPathComponent("lock1.mov")

        let customMediaFile = paths.mediaDirectory.appendingPathComponent("imported.mp4")
        let starterFile = paths.startersDirectory.appendingPathComponent("starter.mp4")

        try thumbData.write(to: thumbFile)
        try nestedThumbData.write(to: nestedThumbFile)
        try staticFrameData.write(to: staticFrameFile)
        try lockScreenData.write(to: lockScreenFile)
        try customMediaData.write(to: customMediaFile)
        try starterData.write(to: starterFile)
        try libraryStateData.write(to: paths.libraryFileURL)

        // Symlinks inside cache directories must never delete or measure targets outside cache roots.
        let symlinkToMediaFile = paths.thumbnailsDirectory.appendingPathComponent("link-to-media.mp4")
        let symlinkToStartersDir = paths.staticFramesDirectory.appendingPathComponent("link-to-starters")
        try fileManager.createSymbolicLink(at: symlinkToMediaFile, withDestinationURL: customMediaFile)
        try fileManager.createSymbolicLink(at: symlinkToStartersDir, withDestinationURL: paths.startersDirectory)

        let expectedCacheBytes = Int64(
            thumbData.count + nestedThumbData.count + staticFrameData.count + lockScreenData.count
        )
        let cacheManager = CacheManager(paths: paths)

        #expect(cacheManager.cacheSizeBytes() == expectedCacheBytes)

        try cacheManager.clearCaches()

        #expect(cacheManager.cacheSizeBytes() == 0)

        for cacheDir in [
            paths.thumbnailsDirectory,
            paths.staticFramesDirectory,
            paths.preparedLockScreenDirectory
        ] {
            var isDir: ObjCBool = false
            #expect(fileManager.fileExists(atPath: cacheDir.path, isDirectory: &isDir))
            #expect(isDir.boolValue == true)
            let remaining = try fileManager.contentsOfDirectory(atPath: cacheDir.path)
            #expect(remaining.isEmpty)
        }

        #expect(try Data(contentsOf: customMediaFile) == customMediaData)
        #expect(try Data(contentsOf: starterFile) == starterData)
        #expect(try Data(contentsOf: paths.libraryFileURL) == libraryStateData)

        // Missing cache directories should return 0 and be recreated cleanly on clearCaches().
        try fileManager.removeItem(at: paths.thumbnailsDirectory)
        try fileManager.removeItem(at: paths.staticFramesDirectory)
        try fileManager.removeItem(at: paths.preparedLockScreenDirectory)
        #expect(cacheManager.cacheSizeBytes() == 0)

        try cacheManager.clearCaches()
        #expect(fileManager.fileExists(atPath: paths.thumbnailsDirectory.path))
        #expect(fileManager.fileExists(atPath: paths.staticFramesDirectory.path))
        #expect(fileManager.fileExists(atPath: paths.preparedLockScreenDirectory.path))

        // If a cache directory itself is replaced with a symlink, clearCaches removes only the link.
        try fileManager.removeItem(at: paths.thumbnailsDirectory)
        try fileManager.createSymbolicLink(at: paths.thumbnailsDirectory, withDestinationURL: paths.mediaDirectory)
        #expect(cacheManager.cacheSizeBytes() == 0)

        try cacheManager.clearCaches()
        let restoredAttrs = try fileManager.attributesOfItem(atPath: paths.thumbnailsDirectory.path)
        #expect((restoredAttrs[.type] as? FileAttributeType) == .typeDirectory)
        #expect(try Data(contentsOf: customMediaFile) == customMediaData)
    }

    @Test("DeepLinkParser accepts valid wallspace-local URLs and rejects malformed or traversal URLs")
    func testDeepLinkParserAcceptsValidAndRejectsMalformedURLs() throws {
        let uuid = UUID()
        let lowerUUIDString = uuid.uuidString.lowercased()
        let upperUUIDString = uuid.uuidString.uppercased()

        let validOpen = try #require(URL(string: "wallspace-local://wallpaper/\(uuid.uuidString)"))
        let validApply = try #require(URL(string: "wallspace-local://apply/\(uuid.uuidString)"))
        let normalizedOpen = try #require(URL(string: "WALLSPACE-LOCAL://WALLPAPER/\(lowerUUIDString)"))
        let normalizedApply = try #require(URL(string: "Wallspace-Local://Apply/\(upperUUIDString)"))

        #expect(DeepLinkParser.parse(validOpen) == .openWallpaper(uuid))
        #expect(DeepLinkParser.parse(validApply) == .applyWallpaper(uuid))
        #expect(DeepLinkParser.parse(normalizedOpen) == .openWallpaper(uuid))
        #expect(DeepLinkParser.parse(normalizedApply) == .applyWallpaper(uuid))

        let compactUUID = uuid.uuidString.replacingOccurrences(of: "-", with: "")
        let rejectedStrings = [
            "https://wallpaper/\(uuid.uuidString)",
            "wallspace://wallpaper/\(uuid.uuidString)",
            "file:///wallpaper/\(uuid.uuidString)",
            "wallspace-local://delete/\(uuid.uuidString)",
            "wallspace-local://settings/\(uuid.uuidString)",
            "wallspace-local:///\(uuid.uuidString)",
            "wallspace-local:wallpaper/\(uuid.uuidString)",
            "wallspace-local://wallpaper/",
            "wallspace-local://wallpaper",
            "wallspace-local://apply/",
            "wallspace-local://wallpaper/not-a-uuid",
            "wallspace-local://wallpaper/\(compactUUID)",
            "wallspace-local://wallpaper/\(uuid.uuidString)-extra",
            "wallspace-local://wallpaper/../../etc/passwd",
            "wallspace-local://wallpaper/%2e%2e/secret",
            "wallspace-local://wallpaper/%2E%2E%2Fsecret",
            "wallspace-local://wallpaper/\(uuid.uuidString)/extra",
            "wallspace-local://wallpaper/\(uuid.uuidString)/",
            "wallspace-local://wallpaper//\(uuid.uuidString)",
            "wallspace-local://wallpaper/\(uuid.uuidString)?action=delete",
            "wallspace-local://wallpaper/\(uuid.uuidString)#fragment",
            "wallspace-local://user@wallpaper/\(uuid.uuidString)",
            "wallspace-local://wallpaper:8080/\(uuid.uuidString)",
            "wallspace-local://wall%70aper/\(uuid.uuidString)"
        ]

        for raw in rejectedStrings {
            let url = try #require(URL(string: raw))
            #expect(DeepLinkParser.parse(url) == nil, "Expected nil for malformed URL: \(raw)")
        }
    }
}
