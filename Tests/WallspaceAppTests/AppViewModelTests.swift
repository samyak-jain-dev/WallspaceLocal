import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import WallspaceApp
@testable import WallspaceCore
@testable import WallspaceEngine

private enum AppTestFixtureError: Error {
    case imageCreationFailed
}

private enum AppTestFixtures {
    static func createSamplePNG(at url: URL, width: Int = 64, height: Int = 64) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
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
            throw AppTestFixtureError.imageCreationFailed
        }

        context.setFillColor(red: 0.24, green: 0.56, blue: 0.88, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              ) else {
            throw AppTestFixtureError.imageCreationFailed
        }

        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw AppTestFixtureError.imageCreationFailed
        }
    }
}

private final class FakeScreenProvider: ScreenProviding, @unchecked Sendable {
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

private final class FakeMonitorObserver: MonitorObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (MonitorEvent) -> Void)?

    func start(onEvent: @escaping @Sendable (MonitorEvent) -> Void) {
        lock.lock()
        handler = onEvent
        lock.unlock()
    }

    func stop() {
        lock.lock()
        handler = nil
        lock.unlock()
    }
}

private final class FakeDesktopImageApplier: DesktopImageApplying, @unchecked Sendable {
    struct Call: Sendable, Equatable {
        let url: URL
        let displayID: String?
    }

    private let lock = NSLock()
    private var recordedCalls: [Call] = []

    @MainActor
    func setDesktopImage(url: URL, forDisplayID displayID: String?) throws {
        lock.lock()
        recordedCalls.append(Call(url: url, displayID: displayID))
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

@MainActor
private final class FakeWallpaperSurface: WallpaperSurfaceControlling {
    let displayID: String
    private(set) var currentFrame: CGRect
    private(set) var currentContent: WallpaperSurfaceContent = .none
    private(set) var isPaused: Bool = false
    private(set) var desiredPlaybackRate: Float = 1.0

    init(display: DisplayDescriptor) {
        self.displayID = display.displayID
        self.currentFrame = display.frame
    }

    func updateFrame(_ frame: CGRect) {
        currentFrame = frame
    }

    func displayVideo(
        url: URL,
        playbackRate: Float,
        paused: Bool,
        fallbackImageURL: URL?,
        onPlaybackFailure: @escaping @Sendable (String) -> Void
    ) {
        desiredPlaybackRate = playbackRate
        isPaused = paused
        currentContent = .video(url)
    }

    func displayStaticImage(url: URL) throws {
        currentContent = .staticImage(url)
    }

    func setPlaybackRate(_ rate: Float) {
        desiredPlaybackRate = rate
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
    }

    func ensureDesktopOrder() {}

    func clearAndClose() {
        currentContent = .none
    }
}

private final class TestAppClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func set(_ newDate: Date) {
        lock.lock()
        current = newDate
        lock.unlock()
    }
}

private final class TestAppWakeObserver: SystemWakeObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?

    func start(onWake: @escaping @Sendable () -> Void) {
        lock.lock()
        handler = onWake
        lock.unlock()
    }

    func stop() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    func triggerWake() {
        let current: (@Sendable () -> Void)?
        lock.lock()
        current = handler
        lock.unlock()
        current?()
    }

    func isObserving() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return handler != nil
    }
}

private final class TestAppAppearanceObserver: SystemAppearanceObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var mode: SystemAppearanceMode
    private var handler: (@Sendable (SystemAppearanceMode) -> Void)?

    init(initialMode: SystemAppearanceMode) {
        self.mode = initialMode
    }

    func currentAppearance() -> SystemAppearanceMode {
        lock.lock()
        defer { lock.unlock() }
        return mode
    }

    func start(onChange: @escaping @Sendable (SystemAppearanceMode) -> Void) {
        lock.lock()
        handler = onChange
        lock.unlock()
    }

    func stop() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    func setModeAndNotify(_ newMode: SystemAppearanceMode) {
        let current: (@Sendable (SystemAppearanceMode) -> Void)?
        lock.lock()
        mode = newMode
        current = handler
        lock.unlock()
        current?(newMode)
    }

    func isObserving() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return handler != nil
    }
}

private final class TestAutomationSleeper: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var waiters: [Waiter] = []

    func sleep(_ duration: TimeInterval) async throws {
        try Task.checkCancellation()
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append(Waiter(id: waiterID, continuation: continuation))
                lock.unlock()
            }
        } onCancel: {
            cancelWaiter(id: waiterID)
        }
    }

    func activeWaiterCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return waiters.count
    }

    private func cancelWaiter(id: UUID) {
        let removed: Waiter?
        lock.lock()
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            removed = waiters.remove(at: index)
        } else {
            removed = nil
        }
        lock.unlock()
        removed?.continuation.resume(throwing: CancellationError())
    }
}

@Suite("AppViewModel Tests")
@MainActor
struct AppViewModelTests {
    private struct Harness {
        let baseURL: URL
        let paths: StoragePaths
        let stateStore: AppStateStore
        let libraryStore: LocalLibraryStore
        let screenProvider: FakeScreenProvider
        let imageApplier: FakeDesktopImageApplier
        let viewModel: AppViewModel
    }

    private func makeHarness(
        displays: [DisplayDescriptor] = [
            DisplayDescriptor(
                displayID: "1",
                cgDisplayID: 1,
                frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1040),
                localizedName: "Studio Display",
                isMain: true
            ),
            DisplayDescriptor(
                displayID: "2",
                cgDisplayID: 2,
                frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                visibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                localizedName: "Side Monitor",
                isMain: false
            )
        ]
    ) throws -> Harness {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceAppViewModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let stateStore = AppStateStore(paths: paths, persistence: persistence)
        let inspector = MediaMetadataInspector()
        let libraryStore = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: inspector,
            logger: logger
        )
        let collections = UserCollectionStores(stateStore: stateStore)
        let thumbnailGenerator = ThumbnailGenerator(paths: paths)
        let videoConverter = VideoConversionService(paths: paths, logger: logger)
        let starterGenerator = StarterWallpaperGenerator(
            paths: paths,
            metadataProbe: inspector,
            width: 320,
            height: 180,
            fps: 10,
            durationSeconds: 0.2,
            logger: logger
        )
        let imageApplier = FakeDesktopImageApplier()
        let staticApplier = StaticWallpaperApplier(
            thumbnailGenerator: thumbnailGenerator,
            imageApplier: imageApplier,
            logger: logger
        )
        let lockScreenBridge = LockScreenWallpaperBridge(
            stateStore: stateStore,
            staticApplier: staticApplier,
            videoConverter: videoConverter,
            logger: logger
        )
        let screenProvider = FakeScreenProvider(displays: displays)
        let monitorObserver = FakeMonitorObserver()
        let engine = DesktopWallpaperEngine(
            stateStore: stateStore,
            library: libraryStore,
            thumbnailGenerator: thumbnailGenerator,
            staticApplier: staticApplier,
            lockScreenBridge: lockScreenBridge,
            screenProvider: screenProvider,
            monitorObserver: monitorObserver,
            surfaceFactory: { FakeWallpaperSurface(display: $0) },
            logger: logger
        )
        let viewModel = AppViewModel(
            paths: paths,
            persistence: persistence,
            logger: logger,
            stateStore: stateStore,
            libraryStore: libraryStore,
            collections: collections,
            thumbnailGenerator: thumbnailGenerator,
            videoConverter: videoConverter,
            starterGenerator: starterGenerator,
            staticApplier: staticApplier,
            lockScreenBridge: lockScreenBridge,
            screenProvider: screenProvider,
            monitorObserver: monitorObserver,
            engine: engine,
            enableFolderWatcher: false
        )

        return Harness(
            baseURL: baseURL,
            paths: paths,
            stateStore: stateStore,
            libraryStore: libraryStore,
            screenProvider: screenProvider,
            imageApplier: imageApplier,
            viewModel: viewModel
        )
    }

    @Test("Bootstrap generates compact starters and populates Home rows")
    func testBootstrapGeneratesStartersAndPopulatesHomeRows() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()

        #expect(harness.viewModel.isBootstrapped)
        #expect(harness.viewModel.loadingState == .ready)
        #expect(harness.viewModel.items.count == 6)
        #expect(harness.viewModel.availableItems.count == 6)
        #expect(!harness.viewModel.heroItems.isEmpty)
        #expect(harness.viewModel.heroItems.count <= 6)
        #expect(harness.viewModel.exclusiveItems.count == 3)
        #expect(harness.viewModel.lockscreenExclusiveItems.count == 3)
        #expect(harness.viewModel.categorySections.count == 6)
        #expect(harness.viewModel.displays.count == 2)
    }

    @Test("Apply targets record recents and respect Lock Screen static arbitration")
    func testApplyTargetsRecordRecentsAndRespectLockScreenArbitration() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        let items = harness.viewModel.availableItems
        let itemA = try #require(items.first)
        let itemB = try #require(items.dropFirst().first)
        let itemC = try #require(items.dropFirst(2).first)
        let itemD = try #require(items.dropFirst(3).first)

        await harness.viewModel.apply(itemA, target: .allDisplays)
        #expect(harness.viewModel.activeAssignments["1"] == itemA.id)
        #expect(harness.viewModel.activeAssignments["2"] == itemA.id)
        #expect(harness.viewModel.recentsIDs.first == itemA.id)
        #expect(harness.viewModel.activeLockScreenWallpaperID == nil)
        #expect(!harness.imageApplier.calls().isEmpty)

        await harness.viewModel.apply(itemB, target: .display("2"))
        #expect(harness.viewModel.activeAssignments["1"] == itemA.id)
        #expect(harness.viewModel.activeAssignments["2"] == itemB.id)
        #expect(Array(harness.viewModel.recentsIDs.prefix(2)) == [itemB.id, itemA.id])

        harness.imageApplier.reset()
        await harness.viewModel.apply(itemC, target: .lockScreen)
        #expect(harness.viewModel.activeLockScreenWallpaperID == itemC.id)
        #expect(harness.viewModel.activeAssignments["1"] == itemA.id)
        #expect(harness.viewModel.activeAssignments["2"] == itemB.id)
        #expect(harness.viewModel.recentsIDs.first == itemC.id)
        #expect(harness.imageApplier.calls().count == 1)

        harness.imageApplier.reset()
        await harness.viewModel.apply(itemD, target: .allDisplays)
        #expect(harness.viewModel.activeAssignments["1"] == itemD.id)
        #expect(harness.viewModel.activeAssignments["2"] == itemD.id)
        #expect(harness.viewModel.activeLockScreenWallpaperID == itemC.id)
        #expect(harness.imageApplier.calls().isEmpty)

        await harness.viewModel.clearLockScreenOverride()
        #expect(harness.viewModel.activeLockScreenWallpaperID == nil)
    }

    @Test("Explore filtering, Popular sorting, Discover reshuffle, and Search overlay work accurately")
    func testExploreFilteringPopularSortingAndSearchOverlay() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        let pngURL = harness.baseURL.appendingPathComponent("Imports/zenith_sky.png", isDirectory: false)
        try AppTestFixtures.createSamplePNG(at: pngURL)
        await harness.viewModel.importFiles([pngURL])

        let vm = harness.viewModel
        let all = vm.availableItems
        #expect(all.count == 7)

        let staticItem = try #require(all.first { $0.mediaKind == .image })
        let auroraItem = try #require(all.first { $0.title == "Aurora Prism" })
        let nebulaItem = try #require(all.first { $0.title == "Orbital Nebula" })

        await vm.apply(auroraItem, target: .allDisplays)
        await vm.apply(auroraItem, target: .allDisplays)
        await vm.apply(nebulaItem, target: .allDisplays)
        await vm.toggleLike(staticItem)

        vm.exploreSelectedCategory = "Nature"
        #expect(vm.exploreFilteredItems.count == 1)
        #expect(vm.exploreFilteredItems.first?.title == "Emerald Canopy")

        vm.resetExploreFilters()
        vm.exploreOnlyExclusive = true
        #expect(vm.exploreFilteredItems.count == 3)

        vm.exploreOnlyLockscreenExclusive = true
        #expect(vm.exploreFilteredItems.count == 1)
        #expect(vm.exploreFilteredItems.first?.id == nebulaItem.id)

        vm.resetExploreFilters()
        vm.exploreMediaFilter = .image
        #expect(vm.exploreFilteredItems.count == 1)
        #expect(vm.exploreFilteredItems.first?.id == staticItem.id)

        vm.resetExploreFilters()
        vm.exploreSearchQuery = "COSMOS"
        #expect(vm.exploreFilteredItems.map(\.id) == [nebulaItem.id])

        vm.resetExploreFilters()
        #expect(vm.exploreFilteredItems.count == 7)

        let initialDiscover = vm.discoverItems.map(\.id)
        vm.reshuffleDiscover()
        let reshuffledDiscover = vm.discoverItems.map(\.id)
        #expect(reshuffledDiscover != initialDiscover)
        #expect(Set(reshuffledDiscover) == Set(initialDiscover))

        vm.popularMediaFilter = nil
        vm.popularSortOption = .mostApplied
        #expect(vm.popularItems.first?.id == auroraItem.id)

        vm.popularSortOption = .mostLiked
        #expect(vm.popularItems.first?.id == staticItem.id)

        vm.popularSortOption = .recentlyAdded
        #expect(vm.popularItems.first?.id == staticItem.id)

        vm.popularSortOption = .nameAscending
        #expect(vm.popularItems.first?.title == "Aurora Prism")
        #expect(vm.popularItems.last?.title == "Zenith Sky")

        vm.openSearchOverlay()
        #expect(vm.isSearchOverlayPresented)
        vm.searchOverlayQuery = "nebula"
        #expect(vm.searchOverlayResults.map(\.id) == [nebulaItem.id])
        vm.closeSearchOverlay()
        #expect(!vm.isSearchOverlayPresented)
    }

    @Test("Import batch imports valid siblings and surfaces warning/error toast for invalid entries")
    func testImportBatchHandlesMixedValidAndInvalidFiles() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()

        let validPNG = harness.baseURL.appendingPathComponent("Drop/ocean_horizon.png", isDirectory: false)
        try AppTestFixtures.createSamplePNG(at: validPNG)

        let fakeMP4Dir = harness.baseURL.appendingPathComponent("Drop/fake.mp4", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeMP4Dir, withIntermediateDirectories: true)

        let unsupportedTXT = harness.baseURL.appendingPathComponent("Drop/readme.txt", isDirectory: false)
        try Data("not media".utf8).write(to: unsupportedTXT)

        await harness.viewModel.importFiles([fakeMP4Dir, validPNG, unsupportedTXT])

        #expect(harness.viewModel.customImportedItems.count == 1)
        #expect(harness.viewModel.customImportedItems.first?.title == "Ocean Horizon")
        #expect(harness.viewModel.activeToast?.kind == .warning)

        await harness.viewModel.importFiles([unsupportedTXT])
        #expect(harness.viewModel.activeToast?.kind == .error)
    }

    @Test("Metadata updates validate title and custom categories reject blanks and duplicates")
    func testMetadataUpdateValidationAndCustomCategories() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        let target = try #require(harness.viewModel.availableItems.first)
        let originalTitle = target.title

        let rejectedBlank = await harness.viewModel.updateMetadata(
            for: target.id,
            title: "   \n  ",
            category: "Abstract",
            tags: [],
            isExclusive: false,
            isLockscreenExclusive: false
        )
        #expect(!rejectedBlank)
        #expect(harness.viewModel.activeToast?.kind == .warning)
        #expect(harness.viewModel.items.first(where: { $0.id == target.id })?.title == originalTitle)

        let updated = await harness.viewModel.updateMetadata(
            for: target.id,
            title: "  Midnight Peak  ",
            category: "  Atmospheric  ",
            tags: ["  calm ", "night", "calm"],
            isExclusive: true,
            isLockscreenExclusive: true
        )
        #expect(updated)
        #expect(harness.viewModel.activeToast?.kind == .success)

        let refreshed = try #require(harness.viewModel.items.first(where: { $0.id == target.id }))
        #expect(refreshed.title == "Midnight Peak")
        #expect(refreshed.category == "Atmospheric")
        #expect(refreshed.tags == ["calm", "night"])
        #expect(refreshed.isExclusive)
        #expect(refreshed.isLockscreenExclusive)

        let emptyCategoryAdded = await harness.viewModel.addCustomCategory("   ")
        #expect(!emptyCategoryAdded)
        #expect(harness.viewModel.activeToast?.kind == .warning)

        let addedCategory = await harness.viewModel.addCustomCategory("  Synthwave  ")
        #expect(addedCategory)
        #expect(harness.viewModel.customCategories.contains("Synthwave"))
        #expect(harness.viewModel.allCategories.contains("Synthwave"))

        let duplicateCustom = await harness.viewModel.addCustomCategory("synthwave")
        #expect(!duplicateCustom)
        #expect(harness.viewModel.activeToast?.kind == .warning)
        #expect(harness.viewModel.customCategories.filter { $0.caseInsensitiveCompare("Synthwave") == .orderedSame }.count == 1)
    }

    @Test("Deep links queue before bootstrap and reject unknown or malformed URLs")
    func testDeepLinkQueuedBeforeBootstrapAndRejectsInvalidOrUnknown() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        let firstPNG = harness.baseURL.appendingPathComponent("Seed/alpha_wave.png", isDirectory: false)
        let secondPNG = harness.baseURL.appendingPathComponent("Seed/beta_wave.png", isDirectory: false)
        try AppTestFixtures.createSamplePNG(at: firstPNG)
        try AppTestFixtures.createSamplePNG(at: secondPNG)
        let seededA = try await harness.libraryStore.importCopy(from: firstPNG, category: "Abstract")
        let seededB = try await harness.libraryStore.importCopy(from: secondPNG, category: "Minimal")

        let openURL = try #require(URL(string: "wallspace-local://wallpaper/\(seededA.id.uuidString)"))
        await harness.viewModel.handleDeepLink(openURL)
        #expect(harness.viewModel.fullscreenItemID == nil)

        await harness.viewModel.bootstrap()
        #expect(harness.viewModel.fullscreenItemID == seededA.id)

        let applyURL = try #require(URL(string: "wallspace-local://apply/\(seededB.id.uuidString)"))
        await harness.viewModel.handleDeepLink(applyURL)
        #expect(harness.viewModel.activeAssignments.values.contains(seededB.id))

        let unknownURL = try #require(URL(string: "wallspace-local://wallpaper/\(UUID().uuidString)"))
        await harness.viewModel.handleDeepLink(unknownURL)
        #expect(harness.viewModel.activeToast?.kind == .warning)

        let traversalURL = try #require(URL(string: "wallspace-local://wallpaper/../etc/passwd"))
        await harness.viewModel.handleDeepLink(traversalURL)
        #expect(harness.viewModel.activeToast?.kind == .warning)
    }

    @Test("Watched folders scan files and deleting a watched item preserves the file on disk")
    func testWatchedFolderAddScanAndDeleteCatalogOnly() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()

        let watchedRoot = harness.baseURL.appendingPathComponent("Watched", isDirectory: true)
        let watchedImage = watchedRoot.appendingPathComponent("Landscapes/mountain_dawn.png", isDirectory: false)
        try AppTestFixtures.createSamplePNG(at: watchedImage)

        await harness.viewModel.addWatchedFolder(watchedRoot)
        let canonicalWatchedRoot = MediaFileSupport.canonicalPath(for: watchedRoot)
        #expect(harness.viewModel.watchedFolders.contains(canonicalWatchedRoot))

        let watchedItem = try #require(
            harness.viewModel.availableItems.first {
                $0.sourceKind == .watchedFolder && $0.title == "Mountain Dawn"
            }
        )
        #expect(watchedItem.category == "Landscapes")

        await harness.viewModel.deleteWallpaper(watchedItem)
        #expect(!harness.viewModel.items.contains(where: { $0.id == watchedItem.id }))
        #expect(FileManager.default.fileExists(atPath: watchedImage.path))

        await harness.viewModel.rescanWatchedFolders()
        #expect(!harness.viewModel.items.contains(where: { $0.id == watchedItem.id }))

        await harness.viewModel.removeWatchedFolder(canonicalWatchedRoot)
        #expect(!harness.viewModel.watchedFolders.contains(canonicalWatchedRoot))
    }

    @Test("HoverVideoPreviewView tears down AVQueuePlayer and AVPlayerLooper on pause and dismantle")
    func testHoverVideoPreviewTeardownLifecycle() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        let videoItem = try #require(harness.viewModel.availableItems.first { $0.mediaKind == .video })
        let videoURL = URL(fileURLWithPath: videoItem.filePath)

        let container = PreviewContainerView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        #expect(!container.hasActivePlayer)

        container.update(
            url: videoURL,
            isPlaying: true,
            playbackRate: 1.5,
            isMuted: true,
            volume: 0.0,
            videoGravity: .resizeAspectFill
        )
        #expect(container.hasActivePlayer)
        #expect(container.isPlayerMuted == true)
        #expect(container.playerVolume == 0.0)
        #expect(container.activePlayerRate == 1.5)

        container.update(
            url: videoURL,
            isPlaying: true,
            playbackRate: 1.25,
            isMuted: false,
            volume: 0.6,
            videoGravity: .resizeAspect
        )
        #expect(container.hasActivePlayer)
        #expect(container.isPlayerMuted == false)
        #expect(container.playerVolume == 0.6)
        #expect(container.activePlayerRate == 1.25)

        container.update(
            url: videoURL,
            isPlaying: false,
            playbackRate: 1.0,
            isMuted: true,
            volume: 0.0,
            videoGravity: .resizeAspectFill
        )
        #expect(!container.hasActivePlayer)
        #expect(container.activePlayerRate == nil)

        container.update(
            url: videoURL,
            isPlaying: true,
            playbackRate: 1.0,
            isMuted: true,
            volume: 0.0,
            videoGravity: .resizeAspectFill
        )
        #expect(container.hasActivePlayer)

        HoverVideoPreviewView.dismantleNSView(container, coordinator: ())
        #expect(!container.hasActivePlayer)
    }

    @Test("Theme formatters, thumbnail generation, and shared component views render cleanly")
    func testThemeFormattersAndComponentViews() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        let firstItem = try #require(harness.viewModel.availableItems.first)

        let thumbURL = try #require(await harness.viewModel.thumbnailURL(for: firstItem, maxDimension: 320))
        #expect(FileManager.default.fileExists(atPath: thumbURL.path))

        #expect(WallspaceTheme.formatDuration(0.4) == "0.4s")
        #expect(WallspaceTheme.formatDuration(12.0) == "0:12")
        #expect(WallspaceTheme.formatDuration(75.0) == "1:15")
        #expect(WallspaceTheme.formatResolution(WallpaperMetadata(width: 3840, height: 2160)) == "3840x2160")
        #expect(!WallspaceTheme.formatFileSize(2048).isEmpty)

        var selectedTarget: ApplyTarget = .allDisplays
        let pickerBinding = Binding<ApplyTarget>(
            get: { selectedTarget },
            set: { selectedTarget = $0 }
        )

        let compositeView = VStack(spacing: 12) {
            ApplyTargetPicker(selection: pickerBinding, displays: harness.viewModel.displays)
            WallpaperCardView(
                item: firstItem,
                viewModel: harness.viewModel,
                showPopularityCounters: true
            )
            ToastBannerView(
                toast: AppToast(kind: .info, message: "Applied starter wallpaper."),
                onDismiss: {}
            )
        }
        .frame(width: 420, height: 420)

        let hostingView = NSHostingView(rootView: compositeView)
        hostingView.frame = NSRect(x: 0, y: 0, width: 420, height: 420)
        hostingView.layoutSubtreeIfNeeded()
        #expect(hostingView.fittingSize.width > 0)
        #expect(hostingView.fittingSize.height > 0)
    }

    @Test("All SwiftUI views including PlaylistsView and 5-tab RootShellView render cleanly in NSHostingView at 900x620 and 1240x820")
    func testAllViewsRenderCleanlyInsideNSHostingView() async throws {
        let harness = try makeAutomationHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        let pngURL = harness.baseURL.appendingPathComponent("RenderSmoke/horizon_glow.png", isDirectory: false)
        try AppTestFixtures.createSamplePNG(at: pngURL, width: 320, height: 180)
        await harness.viewModel.importFiles([pngURL])

        let vm = harness.viewModel
        let videoItem = try #require(vm.availableItems.first { $0.mediaKind == .video })
        let imageItem = try #require(vm.availableItems.first { $0.mediaKind == .image })
        let allAvailableIDs = vm.availableItems.map(\.id)

        #expect(WallspaceTab.allCases.map(\.title) == ["Home", "Explore", "Popular", "Playlists", "Custom"])

        await vm.apply(videoItem, target: .allDisplays)
        await vm.apply(imageItem, target: .lockScreen)

        let sizes = [
            CGSize(width: 900, height: 620),
            CGSize(width: 1240, height: 820)
        ]

        func assertLayoutsCleanly<V: View>(_ view: V) {
            for size in sizes {
                let hostingView = NSHostingView(
                    rootView: AnyView(view.frame(width: size.width, height: size.height))
                )
                hostingView.frame = NSRect(origin: .zero, size: size)
                hostingView.layoutSubtreeIfNeeded()
                #expect(hostingView.fittingSize.width > 0)
                #expect(hostingView.fittingSize.height > 0)
                #expect(hostingView.fittingSize.width <= size.width)
                #expect(hostingView.bounds.size == size)

                hostingView.rootView = AnyView(EmptyView())
                hostingView.layoutSubtreeIfNeeded()
            }
        }

        // Empty playlists state on both sub-tabs.
        assertLayoutsCleanly(PlaylistsView(viewModel: vm, initialSection: .playlists))
        assertLayoutsCleanly(PlaylistsView(viewModel: vm, initialSection: .schedules))

        // Populate playlists (1-item, 4-item collage, and empty) + active slot + schedule assignments.
        let activePlaylist = try #require(await vm.createPlaylist(
            name: "Daytime Rotation",
            wallpaperIDs: Array(allAvailableIDs.prefix(4)),
            rotationInterval: .fifteenMinutes,
            isShuffleEnabled: true
        ))
        _ = try #require(await vm.createPlaylist(
            name: "Single Item Set",
            wallpaperIDs: [videoItem.id],
            rotationInterval: .oneHour,
            isShuffleEnabled: false
        ))
        _ = try #require(await vm.createPlaylist(name: "Draft Empty Set"))
        await vm.activatePlaylist(activePlaylist.id, for: .combined)
        await vm.assignWallpaperToDayNight(videoItem, phase: .day)
        await vm.assignWallpaperToLightDark(imageItem, mode: .dark)
        await vm.apply(imageItem, target: .lockScreen)

        assertLayoutsCleanly(HomeView(viewModel: vm))
        assertLayoutsCleanly(ExploreView(viewModel: vm))
        assertLayoutsCleanly(PopularView(viewModel: vm))
        assertLayoutsCleanly(PlaylistsView(viewModel: vm, initialSection: .playlists))
        assertLayoutsCleanly(PlaylistsView(viewModel: vm, initialSection: .schedules))
        assertLayoutsCleanly(CustomView(viewModel: vm))
        assertLayoutsCleanly(FullscreenPreviewView(item: videoItem, viewModel: vm))
        assertLayoutsCleanly(FullscreenPreviewView(item: imageItem, viewModel: vm))

        vm.searchOverlayQuery = ""
        assertLayoutsCleanly(SearchOverlayView(viewModel: vm))
        vm.searchOverlayQuery = "zzznomatch"
        assertLayoutsCleanly(SearchOverlayView(viewModel: vm))
        vm.searchOverlayQuery = ""

        for tab in WallspaceTab.allCases {
            vm.selectedTab = tab
            assertLayoutsCleanly(RootShellView(viewModel: vm))
        }

        vm.selectedTab = .home
        vm.openFullscreen(imageItem)
        vm.openSearchOverlay()
        assertLayoutsCleanly(RootShellView(viewModel: vm))
        vm.closeSearchOverlay()
        vm.closeFullscreen()

        await vm.shutdownAndWait()
    }

    @Test("AppDelegate queues pre-attachment deep links and executes warm deep links serially in FIFO order")
    func testAppDelegateForwardsPreAttachmentAndWarmDeepLinks() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        let firstPNG = harness.baseURL.appendingPathComponent("DelegateLinks/first.png", isDirectory: false)
        let secondPNG = harness.baseURL.appendingPathComponent("DelegateLinks/second.png", isDirectory: false)
        try AppTestFixtures.createSamplePNG(at: firstPNG)
        try AppTestFixtures.createSamplePNG(at: secondPNG)
        let seededA = try await harness.libraryStore.importCopy(from: firstPNG, category: "Abstract")
        let seededB = try await harness.libraryStore.importCopy(from: secondPNG, category: "Minimal")

        let openAURL = try #require(URL(string: "wallspace-local://wallpaper/\(seededA.id.uuidString)"))
        let openBURL = try #require(URL(string: "wallspace-local://wallpaper/\(seededB.id.uuidString)"))
        let applyAURL = try #require(URL(string: "wallspace-local://apply/\(seededA.id.uuidString)"))
        let applyBURL = try #require(URL(string: "wallspace-local://apply/\(seededB.id.uuidString)"))

        let delegate = AppDelegate()
        delegate.application(NSApplication.shared, open: [openAURL])
        #expect(delegate.pendingOpenURLCount == 1)
        #expect(!delegate.hasActiveDeepLinkTask)
        #expect(harness.viewModel.fullscreenItemID == nil)

        delegate.attach(viewModel: harness.viewModel)
        await delegate.waitForPendingDeepLinks()
        #expect(delegate.pendingOpenURLCount == 0)
        #expect(!delegate.hasActiveDeepLinkTask)

        await harness.viewModel.bootstrap()
        #expect(harness.viewModel.fullscreenItemID == seededA.id)

        delegate.application(NSApplication.shared, open: [applyAURL])
        delegate.application(NSApplication.shared, open: [applyBURL, openBURL])
        #expect(delegate.hasActiveDeepLinkTask)
        #expect(delegate.pendingOpenURLCount == 3)

        await delegate.waitForPendingDeepLinks()
        #expect(!delegate.hasActiveDeepLinkTask)
        #expect(delegate.pendingOpenURLCount == 0)
        #expect(harness.viewModel.activeAssignments["1"] == seededB.id)
        #expect(harness.viewModel.activeAssignments["2"] == seededB.id)
        #expect(Array(harness.viewModel.recentsIDs.prefix(2)) == [seededB.id, seededA.id])
        #expect(harness.viewModel.fullscreenItemID == seededB.id)

        delegate.application(NSApplication.shared, open: [applyAURL, applyBURL])
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(!delegate.hasActiveDeepLinkTask)
        #expect(delegate.pendingOpenURLCount == 0)
        #expect(!harness.viewModel.isBootstrapped)
        #expect(harness.viewModel.loadingState == .idle)
    }

    @Test("Deleting an active Lock-Screen-only wallpaper triggers desktop static-image resync")
    func testDeletingActiveLockScreenWallpaperResyncsDesktopStaticImage() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        let desktopPNG = harness.baseURL.appendingPathComponent("LockResync/desktop_anchor.png", isDirectory: false)
        let lockPNG = harness.baseURL.appendingPathComponent("LockResync/lock_only.png", isDirectory: false)
        try AppTestFixtures.createSamplePNG(at: desktopPNG)
        try AppTestFixtures.createSamplePNG(at: lockPNG)
        let desktopItem = try await harness.libraryStore.importCopy(from: desktopPNG, category: "Minimal")
        let lockItem = try await harness.libraryStore.importCopy(from: lockPNG, category: "Minimal")

        await harness.viewModel.bootstrap()
        await harness.viewModel.apply(desktopItem, target: .allDisplays)
        let expectedDesktopCalls = harness.imageApplier.calls()
        #expect(!expectedDesktopCalls.isEmpty)

        harness.imageApplier.reset()
        await harness.viewModel.apply(lockItem, target: .lockScreen)
        #expect(harness.viewModel.activeLockScreenWallpaperID == lockItem.id)
        #expect(harness.imageApplier.calls().count == 1)

        harness.imageApplier.reset()
        await harness.viewModel.deleteWallpaper(lockItem)
        #expect(harness.viewModel.activeLockScreenWallpaperID == nil)
        #expect(!harness.viewModel.items.contains(where: { $0.id == lockItem.id }))
        #expect(harness.imageApplier.calls() == expectedDesktopCalls)
    }

    @Test("AppViewModel.shutdown resets bootstrap state, loading state, and queued deep links")
    func testShutdownResetsLifecycleStateAndQueuedDeepLinks() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        let seedPNG = harness.baseURL.appendingPathComponent("ShutdownSeed/aurora.png", isDirectory: false)
        try AppTestFixtures.createSamplePNG(at: seedPNG)
        let seeded = try await harness.libraryStore.importCopy(from: seedPNG, category: "Abstract")

        await harness.viewModel.bootstrap()
        #expect(harness.viewModel.isBootstrapped)
        #expect(harness.viewModel.loadingState == .ready)

        harness.viewModel.shutdown()
        #expect(!harness.viewModel.isBootstrapped)
        #expect(harness.viewModel.loadingState == .idle)
        #expect(harness.viewModel.pendingDeepLinkCount == 0)

        let queuedApplyURL = try #require(URL(string: "wallspace-local://apply/\(seeded.id.uuidString)"))
        await harness.viewModel.handleDeepLink(queuedApplyURL)
        #expect(harness.viewModel.pendingDeepLinkCount == 1)

        harness.viewModel.shutdown()
        #expect(!harness.viewModel.isBootstrapped)
        #expect(harness.viewModel.loadingState == .idle)
        #expect(harness.viewModel.pendingDeepLinkCount == 0)

        await harness.viewModel.bootstrap()
        #expect(harness.viewModel.isBootstrapped)
        #expect(harness.viewModel.loadingState == .ready)
        #expect(harness.viewModel.activeAssignments.isEmpty)
    }

    @Test("DropURLBatch deduplicates callbacks and unreadable drop URLs surface error or warning toasts")
    func testDropURLBatchAndUnreadableDropToasts() async throws {
        let validURL = URL(fileURLWithPath: "/tmp/valid_wallpaper.png")
        let batch = DropURLBatch(count: 2)
        batch.record(validURL, at: 0)
        batch.record(nil, at: 0)
        batch.record(nil, at: 1)

        let result = await batch.waitForResult()
        #expect(result.urls == [validURL])
        #expect(result.unreadableCount == 1)

        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        await harness.viewModel.importFiles([], unreadableDropCount: 2)
        #expect(harness.viewModel.activeToast?.kind == .error)
        #expect(harness.viewModel.activeToast?.message.contains("2 dropped file URLs") == true)

        let pngURL = harness.baseURL.appendingPathComponent("DropBatch/prism.png", isDirectory: false)
        try AppTestFixtures.createSamplePNG(at: pngURL)
        await harness.viewModel.importFiles([pngURL], unreadableDropCount: 1)
        #expect(harness.viewModel.activeToast?.kind == .warning)
        #expect(harness.viewModel.activeToast?.message.contains("1 unreadable dropped item(s)") == true)
    }

    @Test("Apply failure refreshes connected displays when target display is no longer present")
    func testApplyDisplayNotFoundRefreshesDisplays() async throws {
        let harness = try makeHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        #expect(harness.viewModel.displays.count == 2)
        let item = try #require(harness.viewModel.availableItems.first)

        let remainingDisplay = DisplayDescriptor(
            displayID: "1",
            cgDisplayID: 1,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1040),
            localizedName: "Studio Display",
            isMain: true
        )
        harness.screenProvider.setDisplays([remainingDisplay])

        await harness.viewModel.apply(item, target: .display("2"))
        #expect(harness.viewModel.activeToast?.kind == .error)
        #expect(harness.viewModel.displays == [remainingDisplay])
    }

    private struct AutomationHarness {
        let baseURL: URL
        let paths: StoragePaths
        let stateStore: AppStateStore
        let playlistsStore: PlaylistsStore
        let libraryStore: LocalLibraryStore
        let screenProvider: FakeScreenProvider
        let imageApplier: FakeDesktopImageApplier
        let clock: TestAppClock
        let calendar: Calendar
        let wakeObserver: TestAppWakeObserver
        let appearanceObserver: TestAppAppearanceObserver
        let sleeper: TestAutomationSleeper
        let viewModel: AppViewModel
    }

    private func makeAutomationHarness(
        hour: Int = 10,
        minute: Int = 0,
        initialAppearance: SystemAppearanceMode = .dark
    ) throws -> AutomationHarness {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceAutomationVMTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let initialDate = calendar.date(from: DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: 2026,
            month: 6,
            day: 15,
            hour: hour,
            minute: minute,
            second: 0
        ))!

        let clock = TestAppClock(initialDate)
        let wakeObserver = TestAppWakeObserver()
        let appearanceObserver = TestAppAppearanceObserver(initialMode: initialAppearance)
        let sleeper = TestAutomationSleeper()

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let stateStore = AppStateStore(paths: paths, persistence: persistence)
        let playlistsStore = PlaylistsStore(paths: paths, persistence: persistence)
        let inspector = MediaMetadataInspector()
        let libraryStore = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: inspector,
            logger: logger
        )
        let collections = UserCollectionStores(stateStore: stateStore)
        let thumbnailGenerator = ThumbnailGenerator(paths: paths)
        let videoConverter = VideoConversionService(paths: paths, logger: logger)
        let starterGenerator = StarterWallpaperGenerator(
            paths: paths,
            metadataProbe: inspector,
            width: 320,
            height: 180,
            fps: 10,
            durationSeconds: 0.2,
            logger: logger
        )
        let imageApplier = FakeDesktopImageApplier()
        let staticApplier = StaticWallpaperApplier(
            thumbnailGenerator: thumbnailGenerator,
            imageApplier: imageApplier,
            logger: logger
        )
        let lockScreenBridge = LockScreenWallpaperBridge(
            stateStore: stateStore,
            staticApplier: staticApplier,
            videoConverter: videoConverter,
            logger: logger
        )
        let displays = [
            DisplayDescriptor(
                displayID: "1",
                cgDisplayID: 1,
                frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1040),
                localizedName: "Studio Display",
                isMain: true
            ),
            DisplayDescriptor(
                displayID: "2",
                cgDisplayID: 2,
                frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                visibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                localizedName: "Side Monitor",
                isMain: false
            )
        ]
        let screenProvider = FakeScreenProvider(displays: displays)
        let monitorObserver = FakeMonitorObserver()
        let engine = DesktopWallpaperEngine(
            stateStore: stateStore,
            library: libraryStore,
            thumbnailGenerator: thumbnailGenerator,
            staticApplier: staticApplier,
            lockScreenBridge: lockScreenBridge,
            screenProvider: screenProvider,
            monitorObserver: monitorObserver,
            surfaceFactory: { FakeWallpaperSurface(display: $0) },
            logger: logger
        )
        let playlistController = PlaylistPlaybackController(
            playlistsStore: playlistsStore,
            libraryStore: libraryStore,
            sleep: { duration in try await sleeper.sleep(duration) },
            logger: logger
        )
        let dayNightScheduler = DayNightScheduler(
            now: { clock.now() },
            calendar: calendar,
            wakeObserver: wakeObserver,
            sleep: { duration in try await sleeper.sleep(duration) },
            logger: logger
        )
        let lightDarkController = LightDarkController(
            observer: appearanceObserver,
            logger: logger
        )
        let automationArbiter = AutomationArbiter(
            stateStore: stateStore,
            playlistsStore: playlistsStore,
            libraryStore: libraryStore,
            playlistController: playlistController,
            dayNightScheduler: dayNightScheduler,
            lightDarkController: lightDarkController,
            logger: logger
        )

        let viewModel = AppViewModel(
            paths: paths,
            persistence: persistence,
            logger: logger,
            stateStore: stateStore,
            libraryStore: libraryStore,
            collections: collections,
            thumbnailGenerator: thumbnailGenerator,
            videoConverter: videoConverter,
            starterGenerator: starterGenerator,
            staticApplier: staticApplier,
            lockScreenBridge: lockScreenBridge,
            screenProvider: screenProvider,
            monitorObserver: monitorObserver,
            engine: engine,
            playlistsStore: playlistsStore,
            playlistController: playlistController,
            dayNightScheduler: dayNightScheduler,
            lightDarkController: lightDarkController,
            automationArbiter: automationArbiter,
            enableFolderWatcher: false
        )

        return AutomationHarness(
            baseURL: baseURL,
            paths: paths,
            stateStore: stateStore,
            playlistsStore: playlistsStore,
            libraryStore: libraryStore,
            screenProvider: screenProvider,
            imageApplier: imageApplier,
            clock: clock,
            calendar: calendar,
            wakeObserver: wakeObserver,
            appearanceObserver: appearanceObserver,
            sleeper: sleeper,
            viewModel: viewModel
        )
    }

    private func waitUntil(
        timeoutIterations: Int = 80,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        for _ in 0..<timeoutIterations {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("Playlist CRUD, unlimited creation, reordering, and Combined vs Split slot activation through AppViewModel")
    func testPlaylistCRUDAndSlotActivationThroughAppViewModel() async throws {
        let harness = try makeAutomationHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        let vm = harness.viewModel
        let available = vm.availableItems
        #expect(available.count >= 4)

        let w1 = available[0]
        let w2 = available[1]
        let w3 = available[2]
        let w4 = available[3]

        let blankResult = await vm.createPlaylist(name: "   \n  ")
        #expect(blankResult == nil)
        #expect(vm.activeToast?.kind == .warning)

        let p1 = try #require(await vm.createPlaylist(
            name: "Focus Set",
            wallpaperIDs: [w1.id, w2.id],
            rotationInterval: .fiveMinutes,
            isShuffleEnabled: false
        ))
        let p2 = try #require(await vm.createPlaylist(name: "Desktop Rotation", wallpaperIDs: [w2.id, w3.id]))
        let p3 = try #require(await vm.createPlaylist(name: "Lock Screen Set", wallpaperIDs: [w4.id, w1.id]))
        let p4 = try #require(await vm.createPlaylist(name: "Overflow Fourth", wallpaperIDs: [w1.id]))

        #expect(vm.playlists.count == 4)
        #expect(vm.selectedPlaylistID == p4.id)
        #expect(vm.selectedPlaylist?.id == p4.id)

        let blankRename = await vm.renamePlaylist(id: p1.id, name: "  ")
        #expect(!blankRename)
        #expect(vm.activeToast?.kind == .warning)

        let renamed = await vm.renamePlaylist(id: p1.id, name: "Morning Loops")
        #expect(renamed)
        #expect(vm.playlists.first(where: { $0.id == p1.id })?.name == "Morning Loops")

        await vm.toggleWallpaper(w3.id, inPlaylist: p1.id)
        #expect(vm.playlists.first(where: { $0.id == p1.id })?.wallpaperIDs == [w1.id, w2.id, w3.id])
        #expect(vm.playlistsContaining(wallpaperID: w3.id).map(\.id).contains(p1.id))

        await vm.moveWallpaper(inPlaylist: p1.id, fromIndex: 2, toIndex: 0)
        #expect(vm.playlists.first(where: { $0.id == p1.id })?.wallpaperIDs == [w3.id, w1.id, w2.id])

        await vm.reorderWallpapers(inPlaylist: p1.id, orderedIDs: [w1.id, w2.id, w3.id])
        #expect(vm.playlists.first(where: { $0.id == p1.id })?.wallpaperIDs == [w1.id, w2.id, w3.id])

        await vm.setPlaylistRotationInterval(.fifteenMinutes, for: p1.id)
        await vm.setPlaylistShuffleEnabled(false, for: p1.id)
        #expect(vm.playlists.first(where: { $0.id == p1.id })?.rotationInterval == .fifteenMinutes)

        await vm.activatePlaylist(p1.id, for: .combined)
        #expect(vm.activeCombinedPlaylistID == p1.id)
        #expect(vm.activeSlot(for: p1.id) == .combined)
        #expect(vm.hasAnyActivePlaylist)
        #expect(vm.activeAssignments["1"] == w1.id)
        #expect(vm.activeAssignments["2"] == w1.id)
        #expect(vm.activeLockScreenWallpaperID == w1.id)

        await vm.stepNextPlaylist(slot: .combined)
        #expect(vm.activeAssignments["1"] == w2.id)
        #expect(vm.activeAssignments["2"] == w2.id)
        #expect(vm.activeLockScreenWallpaperID == w2.id)

        await vm.stepPreviousPlaylist(slot: .combined)
        #expect(vm.activeAssignments["1"] == w1.id)
        #expect(vm.activeLockScreenWallpaperID == w1.id)

        await vm.activatePlaylist(p2.id, for: .desktopOnly)
        await vm.activatePlaylist(p3.id, for: .lockScreenOnly)
        #expect(vm.activeCombinedPlaylistID == nil)
        #expect(vm.activeDesktopOnlyPlaylistID == p2.id)
        #expect(vm.activeLockScreenOnlyPlaylistID == p3.id)
        #expect(vm.activeSlot(for: p2.id) == .desktopOnly)
        #expect(vm.activeSlot(for: p3.id) == .lockScreenOnly)
        #expect(vm.activeAssignments["1"] == w2.id)
        #expect(vm.activeAssignments["2"] == w2.id)
        #expect(vm.activeLockScreenWallpaperID == w4.id)

        await vm.stepNextPlaylist(slot: .desktopOnly)
        #expect(vm.activeAssignments["1"] == w3.id)
        #expect(vm.activeLockScreenWallpaperID == w4.id)

        await vm.apply(w1, target: .allDisplays)
        #expect(vm.activeAssignments["1"] == w1.id)
        #expect(vm.activeAssignments["2"] == w1.id)
        #expect(vm.activeDesktopOnlyPlaylistID == p2.id)
        #expect(vm.activePlaylistSlots[.desktopOnly]?.isDesktopPausedByManualApply == true)

        await vm.resumeManualPlaylistPause(slot: .desktopOnly)
        #expect(vm.activePlaylistSlots[.desktopOnly]?.isDesktopPausedByManualApply == false)
        #expect(vm.activeAssignments["1"] == w3.id)

        let deletedOverflow = await vm.deletePlaylist(id: p4.id)
        #expect(deletedOverflow)
        #expect(!vm.playlists.contains(where: { $0.id == p4.id }))

        await vm.stopPlaylistSlot(.desktopOnly)
        await vm.stopPlaylistSlot(.lockScreenOnly)
        #expect(!vm.hasAnyActivePlaylist)
        #expect(vm.activeDesktopOnlyPlaylistID == nil)
        #expect(vm.activeLockScreenOnlyPlaylistID == nil)

        await vm.shutdownAndWait()
    }

    @Test("Automation applies to unified displays while preserving pinned single monitor overrides")
    func testAutomationAppliesToUnifiedDisplaysWhilePreservingPinnedSingleMonitor() async throws {
        let harness = try makeAutomationHarness(hour: 10, minute: 0)
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        let vm = harness.viewModel
        let available = vm.availableItems
        let wallA = available[0]
        let wallB = available[1]
        let wallC = available[2]
        let wallD = available[3]

        await vm.apply(wallB, target: .display("2"))
        #expect(vm.activeAssignments["2"] == wallB.id)

        let config = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: wallA.id,
            nightWallpaperID: wallC.id,
            dayStartMinutes: 7 * 60,
            nightStartMinutes: 19 * 60,
            applyToDesktop: true,
            applyToLockScreen: false
        )
        let saved = await vm.updateDayNightConfig(config)
        #expect(saved)
        #expect(vm.currentDayNightPhase == .day)
        #expect(vm.desktopClaimedByScheduler == .dayNight)
        #expect(vm.activeAssignments["1"] == wallA.id)
        #expect(vm.activeAssignments["2"] == wallB.id)

        let nightDate = harness.calendar.date(from: DateComponents(
            calendar: harness.calendar,
            timeZone: harness.calendar.timeZone,
            year: 2026,
            month: 6,
            day: 15,
            hour: 21,
            minute: 0,
            second: 0
        ))!
        harness.clock.set(nightDate)
        harness.wakeObserver.triggerWake()

        let transitionedToNight = await waitUntil {
            vm.currentDayNightPhase == .night && vm.activeAssignments["1"] == wallC.id
        }
        #expect(transitionedToNight)
        #expect(vm.activeAssignments["1"] == wallC.id)
        #expect(vm.activeAssignments["2"] == wallB.id)

        await vm.apply(wallD, target: .allDisplays)
        #expect(vm.activeAssignments["1"] == wallD.id)
        #expect(vm.activeAssignments["2"] == wallD.id)

        await vm.shutdownAndWait()
    }

    @Test("Schedules enforce per-target mutual exclusion, quick-assign, deletion pruning, and clean shutdown")
    func testSchedulesMutualExclusionAndQuickAssignAndDeletionPruning() async throws {
        let harness = try makeAutomationHarness(hour: 10, minute: 0, initialAppearance: .dark)
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        let vm = harness.viewModel
        let available = vm.availableItems
        let wallA = available[0]
        let wallB = available[1]
        let wallC = available[2]
        let wallD = available[3]

        await vm.assignWallpaperToDayNight(wallA, phase: .day)
        await vm.assignWallpaperToDayNight(wallB, phase: .night)
        await vm.assignWallpaperToLightDark(wallC, mode: .light)
        await vm.assignWallpaperToLightDark(wallD, mode: .dark)
        #expect(vm.dayNightConfig.dayWallpaperID == wallA.id)
        #expect(vm.dayNightConfig.nightWallpaperID == wallB.id)
        #expect(vm.lightDarkConfig.lightWallpaperID == wallC.id)
        #expect(vm.lightDarkConfig.darkWallpaperID == wallD.id)
        #expect(vm.activeToast?.kind == .success)

        let invalidEqualTimes = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: wallA.id,
            nightWallpaperID: wallB.id,
            dayStartMinutes: 600,
            nightStartMinutes: 600,
            applyToDesktop: true,
            applyToLockScreen: false
        )
        let equalTimesAccepted = await vm.updateDayNightConfig(invalidEqualTimes)
        #expect(!equalTimesAccepted)
        #expect(vm.activeToast?.kind == .warning)
        #expect(!vm.dayNightConfig.isEnabled)

        var splitDayNight = vm.dayNightConfig
        splitDayNight.isEnabled = true
        splitDayNight.applyToDesktop = true
        splitDayNight.applyToLockScreen = false
        #expect(await vm.updateDayNightConfig(splitDayNight))

        var splitLightDark = vm.lightDarkConfig
        splitLightDark.isEnabled = true
        splitLightDark.applyToDesktop = false
        splitLightDark.applyToLockScreen = true
        #expect(await vm.updateLightDarkConfig(splitLightDark))

        #expect(vm.dayNightConfig.isEnabled)
        #expect(vm.lightDarkConfig.isEnabled)
        #expect(vm.activeScheduleCount == 2)
        #expect(vm.desktopClaimedByScheduler == .dayNight)
        #expect(vm.lockScreenClaimedByScheduler == .lightDark)
        #expect(vm.activeAssignments["1"] == wallA.id)
        #expect(vm.activeLockScreenWallpaperID == wallD.id)

        harness.appearanceObserver.setModeAndNotify(.light)
        let switchedToLight = await waitUntil {
            vm.currentSystemAppearance == .light && vm.activeLockScreenWallpaperID == wallC.id
        }
        #expect(switchedToLight)
        #expect(vm.activeAssignments["1"] == wallA.id)

        var claimBothDayNight = vm.dayNightConfig
        claimBothDayNight.applyToDesktop = true
        claimBothDayNight.applyToLockScreen = true
        #expect(await vm.updateDayNightConfig(claimBothDayNight))
        #expect(!vm.lightDarkConfig.isEnabled)
        #expect(!vm.lightDarkConfig.applyToLockScreen)
        #expect(vm.lockScreenClaimedByScheduler == .dayNight)
        #expect(vm.activeLockScreenWallpaperID == wallA.id)
        #expect(vm.activeScheduleCount == 1)
        #expect(vm.activeToast?.kind == .info)

        let playlist = try #require(await vm.createPlaylist(name: "Delete Pruning", wallpaperIDs: [wallA.id, wallB.id]))
        await vm.deleteWallpaper(wallA)

        #expect(vm.playlists.first(where: { $0.id == playlist.id })?.wallpaperIDs == [wallB.id])
        #expect(vm.dayNightConfig.dayWallpaperID == nil)
        #expect(vm.dayNightConfig.nightWallpaperID == wallB.id)

        await vm.shutdownAndWait()
        #expect(!vm.isBootstrapped)
        #expect(vm.loadingState == .idle)
        #expect(vm.playlists.isEmpty)
        #expect(!vm.hasAnyActivePlaylist)
        #expect(vm.activeScheduleCount == 0)
        #expect(vm.dayNightConfig == .default)
        #expect(vm.lightDarkConfig == .default)
        #expect(vm.currentDayNightPhase == nil)
        #expect(vm.desktopClaimedByScheduler == nil)
        #expect(vm.lockScreenClaimedByScheduler == nil)
        #expect(!harness.wakeObserver.isObserving())
        #expect(!harness.appearanceObserver.isObserving())
        #expect(harness.sleeper.activeWaiterCount() == 0)
    }

    @Test("PR 4 reusable playlist and schedule components lay out cleanly in NSHostingView")
    func testPlaylistAndScheduleComponentsRenderCleanlyInsideNSHostingView() async throws {
        let harness = try makeAutomationHarness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        let vm = harness.viewModel
        let sample = try #require(vm.availableItems.first)
        let existingPlaylist = try #require(await vm.createPlaylist(name: "Ambient Set", wallpaperIDs: [sample.id]))

        func assertLayoutsCleanly<V: View>(_ view: V, size: CGSize) {
            let hostingView = NSHostingView(
                rootView: AnyView(view.frame(width: size.width, height: size.height))
            )
            hostingView.frame = NSRect(origin: .zero, size: size)
            hostingView.layoutSubtreeIfNeeded()
            #expect(hostingView.fittingSize.width > 0)
            #expect(hostingView.fittingSize.height > 0)
            #expect(hostingView.bounds.size == size)

            hostingView.rootView = AnyView(EmptyView())
            hostingView.layoutSubtreeIfNeeded()
        }

        assertLayoutsCleanly(CreatePlaylistSheet(viewModel: vm, initialWallpaperIDs: [sample.id]), size: CGSize(width: 420, height: 340))
        assertLayoutsCleanly(CreatePlaylistSheet(viewModel: vm, existingPlaylist: existingPlaylist), size: CGSize(width: 420, height: 240))
        assertLayoutsCleanly(AddToPlaylistPopover(item: sample, viewModel: vm, iconOnly: false), size: CGSize(width: 220, height: 60))
        assertLayoutsCleanly(AddToPlaylistPopover(item: sample, viewModel: vm, iconOnly: true), size: CGSize(width: 80, height: 60))
        assertLayoutsCleanly(
            WallpaperPickerSheet(
                viewModel: vm,
                title: "Add Wallpapers",
                mode: .multiple(excludedIDs: [], onConfirm: { _ in })
            ),
            size: CGSize(width: 640, height: 540)
        )
        assertLayoutsCleanly(
            WallpaperPickerSheet(
                viewModel: vm,
                title: "Choose Day Wallpaper",
                mode: .single(selectedID: sample.id, onSelect: { _ in })
            ),
            size: CGSize(width: 640, height: 540)
        )
        assertLayoutsCleanly(
            ScrollView(.vertical) {
                AutomationSchedulesSection(viewModel: vm)
                    .padding(20)
            },
            size: CGSize(width: 900, height: 620)
        )
        assertLayoutsCleanly(
            ScrollView(.vertical) {
                AutomationSchedulesSection(viewModel: vm)
                    .padding(20)
            },
            size: CGSize(width: 1240, height: 820)
        )
        assertLayoutsCleanly(
            PlaylistsView(viewModel: vm, initialSection: .playlists),
            size: CGSize(width: 900, height: 620)
        )
        assertLayoutsCleanly(
            PlaylistsView(viewModel: vm, initialSection: .schedules),
            size: CGSize(width: 900, height: 620)
        )
        assertLayoutsCleanly(
            PlaylistsView(viewModel: vm, initialSection: .playlists),
            size: CGSize(width: 1240, height: 820)
        )
        assertLayoutsCleanly(
            PlaylistsView(viewModel: vm, initialSection: .schedules),
            size: CGSize(width: 1240, height: 820)
        )

        await vm.shutdownAndWait()
    }

    @Test("Resuming manual pause while scheduler claims target reports paused toast and PlaylistsView renders long combined status cleanly at 900x620")
    func testResumeManualPauseWhileScheduleClaimsTargetAndLongCombinedStatusRender() async throws {
        let harness = try makeAutomationHarness(hour: 10, minute: 0)
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await harness.viewModel.bootstrap()
        let vm = harness.viewModel
        let available = vm.availableItems
        #expect(available.count >= 4)

        let wallA = available[0]
        let wallB = available[1]
        let wallC = available[2]
        let wallD = available[3]

        let desktopPlaylist = try #require(await vm.createPlaylist(
            name: "Desktop Rotation",
            wallpaperIDs: [wallA.id, wallB.id]
        ))
        await vm.activatePlaylist(desktopPlaylist.id, for: .desktopOnly)
        await vm.apply(wallC, target: .allDisplays)
        #expect(vm.activePlaylistSlots[.desktopOnly]?.isDesktopPausedByManualApply == true)

        let desktopSchedule = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: wallD.id,
            nightWallpaperID: wallB.id,
            dayStartMinutes: 7 * 60,
            nightStartMinutes: 19 * 60,
            applyToDesktop: true,
            applyToLockScreen: false
        )
        #expect(await vm.updateDayNightConfig(desktopSchedule))
        #expect(vm.desktopClaimedByScheduler == .dayNight)
        #expect(vm.activePlaylistSlots[.desktopOnly]?.isDesktopPausedByScheduler == true)
        #expect(vm.activeAssignments["1"] == wallD.id)

        await vm.resumeManualPlaylistPause(slot: .desktopOnly)
        let desktopRuntime = try #require(vm.activePlaylistSlots[.desktopOnly])
        #expect(desktopRuntime.isDesktopPausedByManualApply == false)
        #expect(desktopRuntime.isDesktopPausedByScheduler == true)
        #expect(desktopRuntime.isEffectivelyRotatingDesktop == false)
        #expect(vm.activeAssignments["1"] == wallD.id)
        #expect(vm.activeToast?.kind == .info)
        #expect(vm.activeToast?.message.contains("Resumed") == false)
        #expect(vm.activeToast?.message.contains("active schedule controls Desktop") == true)

        let combinedPlaylist = try #require(await vm.createPlaylist(
            name: "Evening Ambient Landscape Collection",
            wallpaperIDs: [wallA.id, wallB.id, wallC.id],
            rotationInterval: .fifteenMinutes,
            isShuffleEnabled: true
        ))
        await vm.activatePlaylist(combinedPlaylist.id, for: .combined)
        await vm.apply(wallC, target: .allDisplays)
        await vm.apply(wallB, target: .lockScreen)

        let combinedRuntime = try #require(vm.activePlaylistSlots[.combined])
        #expect(combinedRuntime.isDesktopPausedByScheduler == true)
        #expect(combinedRuntime.isDesktopPausedByManualApply == true)
        #expect(combinedRuntime.isLockScreenPausedByManualApply == true)
        #expect(combinedRuntime.isLockScreenPausedByScheduler == false)

        for size in [CGSize(width: 900, height: 620), CGSize(width: 1240, height: 820)] {
            let hostingView = NSHostingView(
                rootView: AnyView(
                    PlaylistsView(viewModel: vm, initialSection: .playlists)
                        .frame(width: size.width, height: size.height)
                )
            )
            hostingView.frame = NSRect(origin: .zero, size: size)
            hostingView.layoutSubtreeIfNeeded()
            #expect(hostingView.fittingSize.width > 0)
            #expect(hostingView.fittingSize.height > 0)
            #expect(hostingView.fittingSize.width <= size.width)
            #expect(hostingView.bounds.size == size)

            hostingView.rootView = AnyView(EmptyView())
            hostingView.layoutSubtreeIfNeeded()
        }

        await vm.shutdownAndWait()
    }
}
