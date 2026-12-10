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
    private(set) var displayVideoPausedHistory: [Bool] = []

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
        displayVideoPausedHistory.append(paused)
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

private final class FakeFullscreenMonitor: FullscreenMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var occludedDisplays: Set<String>
    private var handler: (@Sendable (Set<String>) -> Void)?
    private var includeMaximizedFlags: [Bool] = []
    private var startCalls = 0
    private var stopCalls = 0

    init(initialOccludedDisplays: Set<String> = []) {
        self.occludedDisplays = initialOccludedDisplays
    }

    func currentOccludedDisplays(includeMaximized: Bool) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        includeMaximizedFlags.append(includeMaximized)
        return occludedDisplays
    }

    func start(includeMaximized: Bool, onChange: @escaping @Sendable (Set<String>) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        startCalls += 1
        includeMaximizedFlags.append(includeMaximized)
        handler = onChange
    }

    func setIncludeMaximized(_ includeMaximized: Bool) {
        lock.lock()
        defer { lock.unlock() }
        includeMaximizedFlags.append(includeMaximized)
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopCalls += 1
        handler = nil
    }

    func emit(_ displays: Set<String>) {
        let activeHandler: (@Sendable (Set<String>) -> Void)?
        lock.lock()
        occludedDisplays = displays
        activeHandler = handler
        lock.unlock()
        activeHandler?(displays)
    }

    func recordedIncludeMaximizedFlags() -> [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return includeMaximizedFlags
    }

    func recordedStartCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return startCalls
    }

    func recordedStopCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return stopCalls
    }

    func isObserving() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return handler != nil
    }
}

private final class FakePowerStateMonitor: PowerStateMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var status: PowerStatusSnapshot
    private var handler: (@Sendable (PowerStatusSnapshot) -> Void)?
    private var startCalls = 0
    private var stopCalls = 0

    init(initialStatus: PowerStatusSnapshot = .acDesktop) {
        self.status = initialStatus
    }

    func currentStatus() -> PowerStatusSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return status
    }

    func start(onChange: @escaping @Sendable (PowerStatusSnapshot) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        startCalls += 1
        handler = onChange
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopCalls += 1
        handler = nil
    }

    func emit(_ nextStatus: PowerStatusSnapshot) {
        let activeHandler: (@Sendable (PowerStatusSnapshot) -> Void)?
        lock.lock()
        status = nextStatus
        activeHandler = handler
        lock.unlock()
        activeHandler?(nextStatus)
    }

    func recordedStartCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return startCalls
    }

    func recordedStopCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return stopCalls
    }

    func isObserving() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return handler != nil
    }
}

private actor FakeSystemStatsProvider: SystemStatsProviding {
    private let cacheManager: CacheManager
    private let nowProvider: @Sendable () -> Date
    private var sampleCalls = 0

    init(
        cacheManager: CacheManager,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.cacheManager = cacheManager
        self.nowProvider = now
    }

    func sampleNow() async -> SystemStatsSnapshot {
        sampleCalls += 1
        return SystemStatsSnapshot(
            cpuPercent: Double(sampleCalls) * 1.5,
            memoryMB: 128.0 + Double(sampleCalls),
            cacheBytes: cacheManager.cacheSizeBytes(),
            sampledAt: nowProvider()
        )
    }

    func recordedSampleCount() -> Int {
        sampleCalls
    }
}

private final class FakeLoginItemController: LoginItemControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var currentStatus: LoginItemStatus
    private var nextError: LoginItemError?
    private var nextStatusOverride: LoginItemStatus?
    private var setEnabledCalls: [Bool] = []

    init(initialStatus: LoginItemStatus = .disabled) {
        self.currentStatus = initialStatus
    }

    func status() -> LoginItemStatus {
        lock.lock()
        defer { lock.unlock() }
        return currentStatus
    }

    func setEnabled(_ enabled: Bool) throws -> LoginItemStatus {
        lock.lock()
        defer { lock.unlock() }
        setEnabledCalls.append(enabled)
        if let error = nextError {
            nextError = nil
            throw error
        }
        if let overrideStatus = nextStatusOverride {
            nextStatusOverride = nil
            currentStatus = overrideStatus
            return overrideStatus
        }
        currentStatus = enabled ? .enabled : .disabled
        return currentStatus
    }

    func setNextStatusOverride(_ status: LoginItemStatus?) {
        lock.lock()
        defer { lock.unlock() }
        nextStatusOverride = status
    }

    func setNextError(_ error: LoginItemError?) {
        lock.lock()
        defer { lock.unlock() }
        nextError = error
    }

    func setExternalStatus(_ status: LoginItemStatus) {
        lock.lock()
        defer { lock.unlock() }
        currentStatus = status
    }

    func recordedSetEnabledCalls() -> [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return setEnabledCalls
    }
}

private final class SurfaceRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var surfaces: [String: FakeWallpaperSurface] = [:]

    func register(_ surface: FakeWallpaperSurface, for displayID: String) {
        lock.lock()
        defer { lock.unlock() }
        surfaces[displayID] = surface
    }

    func surface(for displayID: String) -> FakeWallpaperSurface? {
        lock.lock()
        defer { lock.unlock() }
        return surfaces[displayID]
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

        let delegate = AppDelegate(enableLiveStatusItem: false)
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

    private struct PR5Harness {
        let baseURL: URL
        let paths: StoragePaths
        let logger: AppLogger
        let stateStore: AppStateStore
        let playlistsStore: PlaylistsStore
        let libraryStore: LocalLibraryStore
        let cacheManager: CacheManager
        let engine: DesktopWallpaperEngine
        let screenProvider: FakeScreenProvider
        let imageApplier: FakeDesktopImageApplier
        let surfaceRegistry: SurfaceRegistry
        let clock: TestAppClock
        let fullscreenMonitor: FakeFullscreenMonitor
        let powerMonitor: FakePowerStateMonitor
        let statsMonitor: FakeSystemStatsProvider
        let loginItemController: FakeLoginItemController
        let viewModel: AppViewModel
    }

    private func makePR5Harness(
        initialDate: Date = Date(timeIntervalSince1970: 1_800_000_000),
        initialOccludedDisplays: Set<String> = [],
        initialPowerStatus: PowerStatusSnapshot = .acDesktop,
        initialLoginStatus: LoginItemStatus = .disabled,
        enableSystemMonitors: Bool = true
    ) throws -> PR5Harness {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspacePR5VMTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()

        let clock = TestAppClock(initialDate)
        let wakeObserver = TestAppWakeObserver()
        let appearanceObserver = TestAppAppearanceObserver(initialMode: .dark)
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
        let surfaceRegistry = SurfaceRegistry()
        let engine = DesktopWallpaperEngine(
            stateStore: stateStore,
            library: libraryStore,
            thumbnailGenerator: thumbnailGenerator,
            staticApplier: staticApplier,
            lockScreenBridge: lockScreenBridge,
            screenProvider: screenProvider,
            monitorObserver: monitorObserver,
            surfaceFactory: { display in
                let surface = FakeWallpaperSurface(display: display)
                surfaceRegistry.register(surface, for: display.displayID)
                return surface
            },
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
        let cacheManager = CacheManager(paths: paths)
        let autoPauseCoordinator = AutoPauseCoordinator()
        let fullscreenMonitor = FakeFullscreenMonitor(initialOccludedDisplays: initialOccludedDisplays)
        let powerMonitor = FakePowerStateMonitor(initialStatus: initialPowerStatus)
        let statsMonitor = FakeSystemStatsProvider(cacheManager: cacheManager, now: { clock.now() })
        let loginItemController = FakeLoginItemController(initialStatus: initialLoginStatus)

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
            cacheManager: cacheManager,
            autoPauseCoordinator: autoPauseCoordinator,
            fullscreenMonitor: fullscreenMonitor,
            powerMonitor: powerMonitor,
            statsMonitor: statsMonitor,
            loginItemController: loginItemController,
            enableFolderWatcher: false,
            enableSystemMonitors: enableSystemMonitors,
            now: { clock.now() }
        )

        return PR5Harness(
            baseURL: baseURL,
            paths: paths,
            logger: logger,
            stateStore: stateStore,
            playlistsStore: playlistsStore,
            libraryStore: libraryStore,
            cacheManager: cacheManager,
            engine: engine,
            screenProvider: screenProvider,
            imageApplier: imageApplier,
            surfaceRegistry: surfaceRegistry,
            clock: clock,
            fullscreenMonitor: fullscreenMonitor,
            powerMonitor: powerMonitor,
            statsMonitor: statsMonitor,
            loginItemController: loginItemController,
            viewModel: viewModel
        )
    }

    @Test("Auto-Pause integrates per-display fullscreen, power, playlist gating, user pause, and clean shutdown")
    func testAutoPauseFullscreenPerDisplayPowerAndPlaylistSettingIntegration() async throws {
        let harness = try makePR5Harness()
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        let vm = harness.viewModel
        var menuBarUpdateCount = 0
        vm.onMenuBarStateChanged = {
            menuBarUpdateCount += 1
        }

        await vm.bootstrap()
        #expect(harness.fullscreenMonitor.recordedStartCount() == 1)
        #expect(harness.powerMonitor.recordedStartCount() == 1)
        #expect(harness.fullscreenMonitor.isObserving())
        #expect(harness.powerMonitor.isObserving())
        #expect(menuBarUpdateCount > 0)

        let videos = vm.availableItems.filter { $0.mediaKind == .video }
        #expect(videos.count >= 2)
        let video1 = videos[0]
        let video2 = videos[1]

        let playlist = try #require(await vm.createPlaylist(
            name: "Desktop Rotation",
            wallpaperIDs: [video1.id, video2.id],
            rotationInterval: .fifteenMinutes,
            isShuffleEnabled: false
        ))
        await vm.activatePlaylist(playlist.id, for: .desktopOnly)
        #expect(vm.primaryActivePlaylistSlot == .desktopOnly)
        #expect(vm.primaryActivePlaylist?.id == playlist.id)
        #expect(vm.currentPreviewWallpaperItem?.id == video1.id)
        #expect(vm.activeAssignments["1"] == video1.id)
        #expect(vm.activeAssignments["2"] == video1.id)
        #expect(vm.activePauseSummaryLabel == "Playing")
        #expect(!vm.isUserPausedAll)
        #expect(!vm.isEffectivelyPausedAll)
        #expect(!harness.engine.isDisplayEffectivelyPaused("1"))
        #expect(!harness.engine.isDisplayEffectivelyPaused("2"))

        let surface1 = try #require(harness.surfaceRegistry.surface(for: "1"))
        let surface2 = try #require(harness.surfaceRegistry.surface(for: "2"))
        #expect(!surface1.isPaused)
        #expect(!surface2.isPaused)

        // Fullscreen on display "1" pauses ONLY display "1" while "2" keeps playing and playlist keeps rotating.
        harness.fullscreenMonitor.emit(["1"])
        let pausedDisplay1 = await waitUntil {
            vm.autoPauseSnapshot.fullscreenAutoPausedDisplays == ["1"]
                && vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == false
        }
        #expect(pausedDisplay1)
        #expect(vm.autoPauseSnapshot.isDisplayPaused("1"))
        #expect(!vm.autoPauseSnapshot.isDisplayPaused("2"))
        #expect(!vm.isEffectivelyPausedAll)
        #expect(harness.engine.isDisplayEffectivelyPaused("1"))
        #expect(!harness.engine.isDisplayEffectivelyPaused("2"))
        #expect(surface1.isPaused)
        #expect(!surface2.isPaused)
        #expect(vm.activePauseSummaryLabel == "Fullscreen app on 1 display")
        #expect(!vm.autoPauseSnapshot.shouldPausePlaylists)
        #expect(vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == false)
        #expect(vm.activePlaylistSlots[.desktopOnly]?.isEffectivelyRotatingDesktop == true)

        await vm.stepMenuBarNext()
        #expect(vm.activeAssignments["1"] == video2.id)
        #expect(vm.activeAssignments["2"] == video2.id)
        #expect(surface1.isPaused)
        #expect(!surface2.isPaused)

        // Enabling pausePlaylistsOnAutoPause pauses playlist rotation and updates maximized flag on monitor.
        var updatedSettings = vm.autoPauseSettings
        updatedSettings.pausePlaylistsOnAutoPause = true
        updatedSettings.pauseOnMaximizedWindow = true
        await vm.updateAutoPauseSettings(updatedSettings)
        #expect(vm.autoPauseSettings == updatedSettings)
        #expect(harness.fullscreenMonitor.recordedIncludeMaximizedFlags().last == true)
        #expect(vm.autoPauseSnapshot.shouldPausePlaylists)
        #expect(vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == true)
        #expect(vm.activePlaylistSlots[.desktopOnly]?.isEffectivelyRotatingDesktop == false)

        // Exiting fullscreen unpauses display "1" and resumes playlist rotation.
        harness.fullscreenMonitor.emit([])
        let clearedFullscreen = await waitUntil {
            vm.autoPauseSnapshot.fullscreenAutoPausedDisplays.isEmpty
                && vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == false
        }
        #expect(clearedFullscreen)
        #expect(!harness.engine.isDisplayEffectivelyPaused("1"))
        #expect(!harness.engine.isDisplayEffectivelyPaused("2"))
        #expect(!surface1.isPaused)
        #expect(!surface2.isPaused)
        #expect(vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == false)
        #expect(vm.activePauseSummaryLabel == "Playing")

        // Low Power Mode + 15% battery triggers global power auto-pause on all displays and pauses playlists.
        harness.powerMonitor.emit(PowerStatusSnapshot(isLowPowerModeEnabled: true, isOnBattery: true, batteryPercent: 15))
        let powerPaused = await waitUntil {
            vm.autoPauseSnapshot.powerAutoPausedAll
                && vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == true
        }
        #expect(powerPaused)
        #expect(vm.isEffectivelyPausedAll)
        #expect(harness.engine.isDisplayEffectivelyPaused("1"))
        #expect(harness.engine.isDisplayEffectivelyPaused("2"))
        #expect(surface1.isPaused)
        #expect(surface2.isPaused)
        #expect(vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == true)
        #expect(vm.activePauseSummaryLabel.contains("Low Power Mode active"))
        #expect(vm.activePauseSummaryLabel.contains("Battery at 15%"))

        // Returning to AC clears power pause.
        harness.powerMonitor.emit(.acDesktop)
        let powerCleared = await waitUntil {
            !vm.autoPauseSnapshot.powerAutoPausedAll
                && vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == false
        }
        #expect(powerCleared)
        #expect(!vm.isEffectivelyPausedAll)
        #expect(!surface1.isPaused)
        #expect(!surface2.isPaused)

        // User Play/Pause toggles userPausedAll without pausing playlists.
        await vm.toggleUserPause()
        #expect(vm.isUserPausedAll)
        #expect(vm.isEffectivelyPausedAll)
        #expect(harness.engine.isDisplayEffectivelyPaused("1"))
        #expect(harness.engine.isDisplayEffectivelyPaused("2"))
        #expect(surface1.isPaused)
        #expect(surface2.isPaused)
        #expect(!vm.autoPauseSnapshot.shouldPausePlaylists)
        #expect(vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == false)
        #expect(vm.activePauseSummaryLabel == "Paused by user")

        await vm.toggleUserPause()
        #expect(!vm.isUserPausedAll)
        #expect(!vm.isEffectivelyPausedAll)
        #expect(!surface1.isPaused)
        #expect(!surface2.isPaused)
        #expect(vm.activePauseSummaryLabel == "Playing")

        await vm.setUserPausedAll(true)
        #expect(vm.isUserPausedAll)
        #expect(vm.isEffectivelyPausedAll)
        await vm.setUserPausedAll(false)
        #expect(!vm.isUserPausedAll)

        // Shutdown stops monitors, coordinator, and engine pause flags cleanly.
        await vm.shutdownAndWait()
        #expect(!harness.fullscreenMonitor.isObserving())
        #expect(!harness.powerMonitor.isObserving())
        #expect(harness.fullscreenMonitor.recordedStopCount() >= 1)
        #expect(harness.powerMonitor.recordedStopCount() >= 1)
        #expect(!vm.isBootstrapped)
        #expect(!vm.isUserPausedAll)
        #expect(!vm.isEffectivelyPausedAll)
        #expect(vm.autoPauseSnapshot.fullscreenAutoPausedDisplays.isEmpty)
        #expect(!harness.engine.isGlobalPaused)
        #expect(harness.engine.pausedDisplayIDs.isEmpty)
    }

    @Test("Storage cache auto-clear, clearDiskCache, clearRAM, regenerateStarterPack, stats, logs, and login item")
    func testStorageCacheAutoClearClearCacheClearRAMRegenerateStartersAndLogs() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let harness = try makePR5Harness(initialDate: baseDate, initialLoginStatus: .disabled)
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        let vm = harness.viewModel
        #expect(vm.appSupportDirectoryURL == harness.paths.appSupportDirectory)
        #expect(vm.cachesDirectoryURL == harness.paths.cachesDirectory)
        #expect(vm.logFileURL == harness.paths.logFileURL)

        // Seed cached thumbnail, imported media copy, log line, and 8-day-old cache auto-clear state.
        let seededThumb = harness.paths.thumbnailsDirectory.appendingPathComponent("stale_thumb.jpg", isDirectory: false)
        let seededStatic = harness.paths.staticFramesDirectory.appendingPathComponent("stale_frame.png", isDirectory: false)
        let seededLock = harness.paths.preparedLockScreenDirectory.appendingPathComponent("stale_lock.mov", isDirectory: false)
        try Data(repeating: 0x11, count: 2048).write(to: seededThumb)
        try Data(repeating: 0x22, count: 1024).write(to: seededStatic)
        try Data(repeating: 0x33, count: 512).write(to: seededLock)

        let sourcePNG = harness.baseURL.appendingPathComponent("ImportSource/calm_ocean.png", isDirectory: false)
        try AppTestFixtures.createSamplePNG(at: sourcePNG)
        let importedItem = try await harness.libraryStore.importCopy(from: sourcePNG, category: "Minimal")
        await harness.logger.log(.info, category: "SeedTest", "Initial seeded log line")

        let eightDaysAgo = baseDate.addingTimeInterval(-(8 * 86_400))
        // With nil baseline and interval > 0, bootstrap records baseline timestamp without wiping existing caches.
        _ = try await harness.stateStore.update { state in
            state.cacheAutoClearIntervalDays = 7
            state.lastCacheAutoClearAt = nil
        }
        let baselineThumb = harness.paths.thumbnailsDirectory.appendingPathComponent("baseline_kept.jpg", isDirectory: false)
        try Data(repeating: 0x05, count: 128).write(to: baselineThumb)
        let baselineDate = baseDate.addingTimeInterval(-3600)
        harness.clock.set(baselineDate)
        await vm.bootstrap()
        #expect(FileManager.default.fileExists(atPath: baselineThumb.path))
        #expect(vm.lastCacheAutoClearAt == baselineDate)
        await vm.shutdownAndWait()

        harness.clock.set(baseDate)
        _ = try await harness.stateStore.update { state in
            state.cacheAutoClearIntervalDays = 7
            state.lastCacheAutoClearAt = eightDaysAgo
        }

        await vm.bootstrap()
        #expect(!FileManager.default.fileExists(atPath: seededThumb.path))
        #expect(!FileManager.default.fileExists(atPath: seededStatic.path))
        #expect(!FileManager.default.fileExists(atPath: seededLock.path))
        #expect(FileManager.default.fileExists(atPath: importedItem.filePath))
        #expect(vm.items.contains(where: { $0.id == importedItem.id }))
        #expect(vm.items.filter { $0.sourceKind == .starter }.count == 6)
        #expect(vm.cacheAutoClearIntervalDays == 7)
        #expect(vm.lastCacheAutoClearAt == baseDate)
        let persistedAfterBootstrap = await harness.stateStore.currentState()
        #expect(persistedAfterBootstrap.lastCacheAutoClearAt == baseDate)
        #expect(vm.systemStats.cacheBytes == 0)
        #expect(vm.systemStats.memoryMB > 0)
        #expect(vm.loginItemStatus == .disabled)
        #expect(vm.logText.contains("Initial seeded log line"))

        // Populate cache and test refreshSystemStats + clearDiskCache.
        let manualThumb = harness.paths.thumbnailsDirectory.appendingPathComponent("manual_thumb.jpg", isDirectory: false)
        try Data(repeating: 0x44, count: 4096).write(to: manualThumb)
        await vm.refreshSystemStats()
        #expect(vm.systemStats.cacheBytes == 4096)

        let laterDate = baseDate.addingTimeInterval(3600)
        harness.clock.set(laterDate)
        await vm.clearDiskCache()
        #expect(!FileManager.default.fileExists(atPath: manualThumb.path))
        #expect(FileManager.default.fileExists(atPath: importedItem.filePath))
        #expect(vm.systemStats.cacheBytes == 0)
        #expect(vm.lastCacheAutoClearAt == laterDate)
        #expect(vm.activeToast?.kind == .success)
        #expect(vm.activeToast?.message.contains("preserved") == true)

        // Apply imported item, then test clearRAM.
        await vm.apply(importedItem, target: .allDisplays)
        await vm.clearRAM()
        #expect(vm.activeToast?.kind == .info)
        #expect(vm.activeAssignments["1"] == importedItem.id)
        #expect(vm.logText.contains("Cleared in-memory"))

        // Corrupt a starter file and verify regenerateStarterPack replaces it cleanly.
        let starterItem = try #require(vm.availableItems.first { $0.sourceKind == .starter })
        let dummyData = Data("corrupted-starter-bytes".utf8)
        try dummyData.write(to: URL(fileURLWithPath: starterItem.filePath))
        await vm.regenerateStarterPack()
        #expect(!vm.isRegeneratingStarters)
        #expect(vm.activeToast?.kind == .success)
        let regeneratedData = try Data(contentsOf: URL(fileURLWithPath: starterItem.filePath))
        #expect(regeneratedData != dummyData)
        #expect(regeneratedData.count > dummyData.count)
        #expect(vm.availableItems.count == 7)

        // Logs refresh and clear.
        await harness.logger.log(.warning, category: "StorageAudit", "Fresh diagnostic warning")
        await vm.refreshLogs()
        #expect(vm.logText.contains("Fresh diagnostic warning"))
        await vm.clearLogs()
        #expect(vm.logText.isEmpty)
        #expect(await harness.logger.readLogs().isEmpty)

        // Login item status + toggles (enabled, disabled, requiresApproval, unavailable, registrationFailed).
        await vm.setStartOnLogin(true)
        #expect(vm.loginItemStatus == .enabled)
        #expect(vm.activeToast?.kind == .success)

        await vm.setStartOnLogin(false)
        #expect(vm.loginItemStatus == .disabled)
        #expect(vm.activeToast?.kind == .info)

        harness.loginItemController.setNextStatusOverride(.requiresApproval)
        await vm.setStartOnLogin(true)
        #expect(vm.loginItemStatus == .requiresApproval)
        #expect(vm.activeToast?.kind == .warning)

        harness.loginItemController.setNextError(.unavailable("Requires .app bundle"))
        await vm.setStartOnLogin(true)
        #expect(vm.activeToast?.kind == .warning)

        harness.loginItemController.setNextError(.registrationFailed("Denied by policy"))
        await vm.setStartOnLogin(true)
        #expect(vm.activeToast?.kind == .error)

        harness.loginItemController.setExternalStatus(.enabled)
        vm.refreshLoginItemStatus()
        #expect(vm.loginItemStatus == .enabled)
        #expect(harness.loginItemController.recordedSetEnabledCalls().count == 5)

        await vm.shutdownAndWait()
    }

    @Test("Playback and Menu Bar preferences, per-monitor pin clear, reapply, and menu bar playlist controls")
    func testPlaybackAndMenuBarPreferencesAndPerMonitorPinClear() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let harness = try makePR5Harness(initialDate: baseDate, enableSystemMonitors: false)
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        let vm = harness.viewModel
        var menuBarUpdateCount = 0
        vm.onMenuBarStateChanged = {
            menuBarUpdateCount += 1
        }

        await vm.bootstrap()
        #expect(vm.preferOriginalQuality)
        #expect(vm.syncStaticDesktopImage)
        #expect(vm.showMenuBarIcon)
        #expect(vm.keepRunningInMenuBar)
        #expect(vm.perMonitorOverrides.isEmpty)
        #expect(vm.cacheAutoClearIntervalDays == 0)
        #expect(vm.lastCacheAutoClearAt == nil)
        #expect(vm.primaryActivePlaylistSlot == nil)
        #expect(vm.primaryActivePlaylist == nil)

        // Negative auto-clear days clamps to 0 without baseline; positive interval sets baseline from nil.
        await vm.setCacheAutoClearIntervalDays(-3)
        #expect(vm.cacheAutoClearIntervalDays == 0)
        #expect(vm.lastCacheAutoClearAt == nil)

        await vm.setCacheAutoClearIntervalDays(14)
        #expect(vm.cacheAutoClearIntervalDays == 14)
        #expect(vm.lastCacheAutoClearAt == baseDate)

        // Preferences persist cleanly and notify menu bar hook.
        let countBeforeMenuBarPrefs = menuBarUpdateCount
        await vm.setPreferOriginalQuality(false)
        await vm.setShowMenuBarIcon(false)
        await vm.setKeepRunningInMenuBar(false)
        #expect(!vm.preferOriginalQuality)
        #expect(!vm.showMenuBarIcon)
        #expect(!vm.keepRunningInMenuBar)
        #expect(menuBarUpdateCount >= countBeforeMenuBarPrefs + 2)

        let persistedPrefs = await harness.stateStore.currentState()
        #expect(!persistedPrefs.preferOriginalQuality)
        #expect(!persistedPrefs.showMenuBarIcon)
        #expect(!persistedPrefs.keepRunningInMenuBar)
        #expect(persistedPrefs.cacheAutoClearIntervalDays == 14)
        #expect(persistedPrefs.lastCacheAutoClearAt == baseDate)

        let items = vm.availableItems
        let wallA = try #require(items.first)
        let wallB = try #require(items.dropFirst().first)
        let wallC = try #require(items.dropFirst(2).first)

        // Disabling syncStaticDesktopImage skips static desktop sync; re-enabling catches up via reapplyAll().
        await vm.setSyncStaticDesktopImage(false)
        #expect(!vm.syncStaticDesktopImage)
        harness.imageApplier.reset()
        await vm.apply(wallA, target: .allDisplays)
        #expect(harness.imageApplier.calls().isEmpty)

        await vm.setSyncStaticDesktopImage(true)
        #expect(vm.syncStaticDesktopImage)
        #expect(!harness.imageApplier.calls().isEmpty)

        // Per-monitor override + clearPerMonitorOverride(for:) restores global wallpaper on display "2".
        await vm.apply(wallB, target: .display("2"))
        #expect(vm.perMonitorOverrides["2"] == wallB.id)
        #expect(vm.activeAssignments["1"] == wallA.id)
        #expect(vm.activeAssignments["2"] == wallB.id)
        #expect(vm.currentPreviewWallpaperItem?.id == wallA.id)

        await vm.clearPerMonitorOverride(for: "2")
        #expect(vm.perMonitorOverrides.isEmpty)
        #expect(vm.activeAssignments["1"] == wallA.id)
        #expect(vm.activeAssignments["2"] == wallA.id)
        #expect(vm.activeToast?.kind == .info)

        // Reapply current wallpaper syncs cleanly.
        harness.imageApplier.reset()
        await vm.reapplyCurrentWallpaper()
        #expect(!harness.imageApplier.calls().isEmpty)
        #expect(vm.activeToast?.kind == .info)

        // Menu bar playlist actions show informative toast when no playlist is active.
        await vm.stepMenuBarNext()
        #expect(vm.activeToast?.kind == .info)
        await vm.stepMenuBarPrevious()
        #expect(vm.activeToast?.kind == .info)
        await vm.toggleMenuBarShuffle()
        #expect(vm.activeToast?.kind == .info)

        // With active combined playlist, menu bar actions step forward/back and toggle shuffle.
        let playlist = try #require(await vm.createPlaylist(
            name: "Menu Bar Mix",
            wallpaperIDs: [wallA.id, wallB.id, wallC.id],
            rotationInterval: .thirtyMinutes,
            isShuffleEnabled: false
        ))
        await vm.activatePlaylist(playlist.id, for: .combined)
        #expect(vm.primaryActivePlaylistSlot == .combined)
        #expect(vm.primaryActivePlaylist?.id == playlist.id)
        #expect(vm.activeAssignments["1"] == wallA.id)

        await vm.stepMenuBarNext()
        #expect(vm.activeAssignments["1"] == wallB.id)
        #expect(vm.activeLockScreenWallpaperID == wallB.id)

        await vm.stepMenuBarPrevious()
        #expect(vm.activeAssignments["1"] == wallA.id)
        #expect(vm.activeLockScreenWallpaperID == wallA.id)

        await vm.toggleMenuBarShuffle()
        #expect(vm.primaryActivePlaylist?.isShuffleEnabled == true)
        #expect(vm.activeToast?.kind == .info)

        await vm.toggleMenuBarShuffle()
        #expect(vm.primaryActivePlaylist?.isShuffleEnabled == false)
        #expect(vm.activeToast?.kind == .info)

        await vm.shutdownAndWait()
    }

    @Test("MenuBarController builds menu, submenus, stats, thumbnail preview, and playlist controls cleanly")
    func testMenuBarControllerBuildsMenuSubmenusStatsAndControlsCleanly() async throws {
        let harness = try makePR5Harness(enableSystemMonitors: false)
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        let vm = harness.viewModel
        let seededCache = harness.paths.thumbnailsDirectory.appendingPathComponent("menu_stat_seed.jpg", isDirectory: false)
        try Data(repeating: 0x3A, count: 4096).write(to: seededCache)

        var openMainCount = 0
        var openSettingsCount = 0
        var quitCount = 0

        let controller = MenuBarController(
            viewModel: vm,
            enableLiveStatusItem: false,
            onOpenMainWindow: { openMainCount += 1 },
            onOpenSettings: { openSettingsCount += 1 },
            onQuit: { quitCount += 1 }
        )
        defer { controller.stop() }

        controller.start()
        #expect(!controller.isStatusItemVisible)
        #expect(controller.thumbnailView.isShowingEmptyFallback)
        #expect(!controller.controlsRowView.previousButton.isEnabled)
        #expect(!controller.controlsRowView.nextButton.isEnabled)
        #expect(!controller.controlsRowView.shuffleButton.isEnabled)
        let emptyRecents = try #require(controller.menu.item(withTitle: "Recents")?.submenu)
        #expect(emptyRecents.item(withTitle: "No Recent Wallpapers")?.isEnabled == false)
        let emptyPlaylists = try #require(controller.menu.item(withTitle: "Playlists")?.submenu)
        #expect(emptyPlaylists.item(withTitle: "No Playlists Yet")?.isEnabled == false)

        await vm.bootstrap()
        let videos = vm.availableItems.filter { $0.mediaKind == .video }
        #expect(videos.count >= 2)
        let video1 = videos[0]
        let video2 = videos[1]

        await vm.apply(video1, target: .allDisplays)
        await vm.apply(video2, target: .allDisplays)

        let activePlaylist = try #require(await vm.createPlaylist(
            name: "Menu Focus Mix",
            wallpaperIDs: [video1.id, video2.id],
            rotationInterval: .fifteenMinutes,
            isShuffleEnabled: false
        ))
        let idlePlaylist = try #require(await vm.createPlaylist(
            name: "Evening Calm",
            wallpaperIDs: [video2.id],
            rotationInterval: .thirtyMinutes,
            isShuffleEnabled: false
        ))
        await vm.activatePlaylist(activePlaylist.id, for: .combined)

        controller.menuWillOpen(controller.menu)
        await controller.waitForPendingActions()

        let loadedThumb = await waitUntil {
            controller.thumbnailView.hasLoadedArtwork
        }
        #expect(loadedThumb)

        controller.thumbnailView.layoutSubtreeIfNeeded()
        controller.controlsRowView.layoutSubtreeIfNeeded()
        #expect(controller.thumbnailView.bounds.size == CGSize(width: 268, height: 156))
        #expect(controller.controlsRowView.bounds.size == CGSize(width: 268, height: 48))
        let expectedCardRect = controller.thumbnailView.bounds.insetBy(
            dx: MenuBarStyle.horizontalInset,
            dy: MenuBarStyle.verticalInset
        )
        #expect(controller.thumbnailView.trackingAreas.contains { area in
            area.rect == expectedCardRect && area.options.contains(.inVisibleRect)
        })

        #expect(!controller.thumbnailView.isShowingEmptyFallback)
        #expect(controller.thumbnailView.displayedTitleText == video1.title)
        #expect(controller.thumbnailView.displayedMetadataText.contains(video1.category))
        #expect(controller.thumbnailView.displayedMetadataText.contains("Live"))
        #expect(controller.thumbnailView.displayedStatusText == "Playing")

        let controls = controller.controlsRowView
        let controlButtons = [
            controls.reapplyButton,
            controls.previousButton,
            controls.playPauseButton,
            controls.nextButton,
            controls.shuffleButton
        ]
        for button in controlButtons {
            #expect(!(button.accessibilityLabel() ?? "").isEmpty)
            #expect(!(button.toolTip ?? "").isEmpty)
        }
        #expect(controls.reapplyButton.isEnabled)
        #expect(controls.previousButton.isEnabled)
        #expect(controls.playPauseButton.isEnabled)
        #expect(controls.nextButton.isEnabled)
        #expect(controls.shuffleButton.isEnabled)
        #expect(!controls.shuffleButton.isToggledOn)

        let recentsItem = try #require(controller.menu.item(withTitle: "Recents"))
        let recentsSubmenu = try #require(recentsItem.submenu)
        #expect(recentsSubmenu.items.contains { $0.title == video1.title })
        #expect(recentsSubmenu.items.contains { $0.title == video2.title })

        let playlistsItem = try #require(controller.menu.item(withTitle: "Playlists"))
        let playlistsSubmenu = try #require(playlistsItem.submenu)
        let activePlaylistMenuItem = try #require(
            playlistsSubmenu.items.first { $0.title.contains(activePlaylist.name) }
        )
        #expect(activePlaylistMenuItem.title.contains("Combined"))
        #expect(activePlaylistMenuItem.state == .on)

        let idlePlaylistMenuItem = try #require(
            playlistsSubmenu.items.first { $0.title == idlePlaylist.name }
        )
        #expect(idlePlaylistMenuItem.state == .off)

        let managePlaylistsItem = try #require(playlistsSubmenu.item(withTitle: "Manage Playlists..."))
        _ = managePlaylistsItem.target?.perform(managePlaylistsItem.action, with: managePlaylistsItem)
        #expect(vm.selectedTab == .playlists)
        #expect(openMainCount == 1)

        let speedItem = try #require(controller.menu.item(withTitle: "Playback Speed"))
        let speedSubmenu = try #require(speedItem.submenu)
        #expect(speedSubmenu.items.count == PlaybackSpeed.allCases.count)
        #expect(speedSubmenu.item(withTitle: PlaybackSpeed.normal.label)?.state == .on)

        let fastSpeedItem = try #require(speedSubmenu.item(withTitle: PlaybackSpeed.onePointFive.label))
        _ = fastSpeedItem.target?.perform(fastSpeedItem.action, with: fastSpeedItem)
        await controller.waitForPendingActions()
        #expect(vm.playbackSpeed == .onePointFive)

        let disabledInfoTitles = controller.menu.items.filter { !$0.isEnabled && !$0.isSeparatorItem }.map(\.title)
        #expect(disabledInfoTitles.contains { $0.hasPrefix("CPU: ") && $0.hasSuffix("%") })
        #expect(disabledInfoTitles.contains { $0.hasPrefix("Memory: ") && $0.hasSuffix(" MB") })
        #expect(disabledInfoTitles.contains { $0.hasPrefix("Disk Cache: ") })

        let expectedDiskCacheTitle = "Disk Cache: \(WallspaceTheme.formatFileSize(vm.systemStats.cacheBytes))"
        #expect(disabledInfoTitles.contains(expectedDiskCacheTitle))

        controls.playPauseButton.performClick(nil)
        await controller.waitForPendingActions()
        controller.syncVisibility()
        #expect(vm.isUserPausedAll)
        #expect(controller.thumbnailView.displayedStatusText == "Paused by user")
        #expect(controls.playPauseButton.accessibilityLabel() == "Resume Wallpaper Playback")

        controls.shuffleButton.performClick(nil)
        await controller.waitForPendingActions()
        controller.syncVisibility()
        #expect(vm.primaryActivePlaylist?.isShuffleEnabled == true)
        #expect(controls.shuffleButton.isToggledOn)

        controls.nextButton.performClick(nil)
        await controller.waitForPendingActions()
        controller.syncVisibility()
        #expect(vm.activeAssignments["1"] == video2.id)
        #expect(controller.thumbnailView.displayedTitleText == video2.title)

        controller.thumbnailView.performActivation()
        #expect(openMainCount == 2)
        #expect(vm.fullscreenItemID == video2.id)

        let loginMenuItem = try #require(controller.menu.item(withTitle: "Start on Login"))
        #expect(loginMenuItem.state == .off)
        _ = loginMenuItem.target?.perform(loginMenuItem.action, with: loginMenuItem)
        await controller.waitForPendingActions()
        controller.syncVisibility()
        #expect(vm.loginItemStatus.isEnabled)
        #expect(controller.menu.item(withTitle: "Start on Login")?.state == .on)

        let video2ThumbSettled = await waitUntil {
            !controller.thumbnailView.hasPendingLoad
        }
        #expect(video2ThumbSettled)

        let clearCacheItem = try #require(controller.menu.item(withTitle: "Clear Cache"))
        _ = clearCacheItem.target?.perform(clearCacheItem.action, with: clearCacheItem)
        await controller.waitForPendingActions()
        #expect(vm.systemStats.cacheBytes == 0)

        let openItem = try #require(controller.menu.item(withTitle: "Open WallspaceLocal"))
        _ = openItem.target?.perform(openItem.action, with: openItem)
        #expect(openMainCount == 3)

        let settingsItem = try #require(controller.menu.item(withTitle: "Settings..."))
        #expect(settingsItem.keyEquivalent == ",")
        _ = settingsItem.target?.perform(settingsItem.action, with: settingsItem)
        #expect(openSettingsCount == 1)

        let quitItem = try #require(controller.menu.item(withTitle: "Quit WallspaceLocal"))
        #expect(quitItem.keyEquivalent == "q")
        _ = quitItem.target?.perform(quitItem.action, with: quitItem)
        #expect(quitCount == 1)

        controller.menuDidClose(controller.menu)
        #expect(!controller.thumbnailView.hasPendingLoad)

        // Wallpaper active solely on Lock Screen shows checked state in Recents submenu.
        let lockOnlyItem = try #require(videos.dropFirst(2).first)
        await vm.apply(lockOnlyItem, target: .lockScreen)
        controller.rebuildMenu()
        let lockRecentsSubmenu = try #require(controller.menu.item(withTitle: "Recents")?.submenu)
        #expect(!vm.activeAssignments.values.contains(lockOnlyItem.id))
        #expect(vm.activeLockScreenWallpaperID == lockOnlyItem.id)
        #expect(lockRecentsSubmenu.item(withTitle: lockOnlyItem.title)?.state == .on)

        await vm.shutdownAndWait()
        controller.rebuildMenu()
        #expect(!controller.controlsRowView.previousButton.isEnabled)
        #expect(!controller.controlsRowView.nextButton.isEnabled)
        #expect(!controller.controlsRowView.shuffleButton.isEnabled)

        controller.stop()
        #expect(!controller.isStatusItemVisible)
        #expect(controller.menu.delegate == nil)
        #expect(controller.menu.items.isEmpty)
    }

    @Test("AppDelegate keepRunningInMenuBar policy, settings reveal, and applicationWillTerminate teardown")
    func testAppDelegateKeepRunningInMenuBarPolicyAndTeardown() async throws {
        let harness = try makePR5Harness(enableSystemMonitors: false)
        let vm = harness.viewModel

        var terminateCount = 0
        var openMainCount = 0
        var openSettingsCount = 0

        let delegate = AppDelegate(
            enableLiveStatusItem: false,
            terminateHandler: { terminateCount += 1 }
        )
        delegate.openMainWindowHandler = { openMainCount += 1 }
        delegate.openSettingsWindowHandler = { openSettingsCount += 1 }

        let browserWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        browserWindow.title = WallspaceCoreInfo.appName
        browserWindow.isReleasedWhenClosed = false

        let settingsWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        settingsWindow.title = "Settings"
        settingsWindow.identifier = NSUserInterfaceItemIdentifier("settings")
        settingsWindow.isReleasedWhenClosed = false

        defer {
            browserWindow.orderOut(nil)
            browserWindow.close()
            settingsWindow.orderOut(nil)
            settingsWindow.close()
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            vm.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        await vm.bootstrap()
        delegate.attach(viewModel: vm)

        let controller = try #require(delegate.menuBarController)
        #expect(!controller.isStatusItemVisible)
        #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        #expect(vm.keepRunningInMenuBar)

        delegate.revealOrOpenSettingsWindow()
        #expect(openSettingsCount == 1)

        // Closing browser window when keepRunningInMenuBar == true keeps the app alive.
        browserWindow.orderBack(nil)
        #expect(browserWindow.isVisible)
        browserWindow.close()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(terminateCount == 0)
        #expect(vm.isBootstrapped)
        #expect(delegate.menuBarController != nil)

        // Disabling keepRunningInMenuBar while browser and Settings are open waits until all close.
        await vm.setKeepRunningInMenuBar(false)
        #expect(!vm.keepRunningInMenuBar)

        browserWindow.orderBack(nil)
        settingsWindow.orderBack(nil)
        delegate.revealOrOpenSettingsWindow()
        #expect(openSettingsCount == 1)

        browserWindow.close()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(terminateCount == 0)

        settingsWindow.close()
        let didTerminateOnLastWindowClose = await waitUntil {
            terminateCount == 1
        }
        #expect(didTerminateOnLastWindowClose)

        // Verify Quit callback routes cleanly through terminateHandler and Open routes cleanly.
        let openMenuItem = try #require(controller.menu.item(withTitle: "Open WallspaceLocal"))
        _ = openMenuItem.target?.perform(openMenuItem.action, with: openMenuItem)
        #expect(openMainCount == 1)

        let quitMenuItem = try #require(controller.menu.item(withTitle: "Quit WallspaceLocal"))
        _ = quitMenuItem.target?.perform(quitMenuItem.action, with: quitMenuItem)
        #expect(terminateCount == 2)

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(delegate.menuBarController == nil)
        #expect(vm.onMenuBarStateChanged == nil)
        #expect(!vm.isBootstrapped)
        #expect(vm.loadingState == .idle)
    }

    @Test("SettingsView all 7 sections and updated RootShellView with Settings button render cleanly in NSHostingView")
    func testSettingsViewAllSectionsAndUpdatedRootShellRenderCleanly() async throws {
        let harness = try makePR5Harness(
            initialOccludedDisplays: ["1"],
            initialPowerStatus: PowerStatusSnapshot(
                isLowPowerModeEnabled: true,
                isOnBattery: true,
                batteryPercent: 35
            ),
            initialLoginStatus: .requiresApproval,
            enableSystemMonitors: true
        )
        defer {
            harness.viewModel.shutdown()
            try? FileManager.default.removeItem(at: harness.baseURL)
        }

        let vm = harness.viewModel
        let watchedDir = harness.baseURL.appendingPathComponent("WatchedFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
        try AppTestFixtures.createSamplePNG(
            at: watchedDir.appendingPathComponent("dawn_ridge.png", isDirectory: false),
            width: 320,
            height: 180
        )

        await harness.logger.log(.info, category: "SettingsSmoke", "Loaded local settings test fixture.")
        await harness.logger.log(.warning, category: "SettingsSmoke", "Simulated battery warning entry.")
        await harness.logger.log(.error, category: "SettingsSmoke", "Simulated diagnostic error entry.")

        await vm.bootstrap()
        await vm.addWatchedFolder(watchedDir)

        let videoItem = try #require(vm.availableItems.first { $0.mediaKind == .video })
        let imageItem = try #require(vm.availableItems.first { $0.mediaKind == .image })
        await vm.apply(videoItem, target: .allDisplays)
        await vm.apply(imageItem, target: .display("2"))
        await vm.apply(imageItem, target: .lockScreen)
        await vm.assignWallpaperToDayNight(videoItem, phase: .day)
        await vm.assignWallpaperToLightDark(imageItem, mode: .dark)
        await vm.refreshSystemStats()
        await vm.refreshLogs()

        #expect(SettingsSection.allCases.map(\.title) == [
            "General",
            "Playback",
            "Automation",
            "Power & Pause",
            "Storage & Cache",
            "Logs",
            "About"
        ])
        #expect(vm.activeLockScreenWallpaperID == imageItem.id)
        #expect(vm.perMonitorOverrides["2"] == imageItem.id)
        #expect(!vm.watchedFolders.isEmpty)
        #expect(!vm.logText.isEmpty)

        func assertLayoutsCleanly<V: View>(_ view: V, sizes: [CGSize]) {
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

        let settingsSizes = [
            CGSize(width: 360, height: 500),
            CGSize(width: 680, height: 500),
            CGSize(width: 760, height: 580)
        ]
        for section in SettingsSection.allCases {
            assertLayoutsCleanly(
                SettingsView(viewModel: vm, initialSection: section),
                sizes: settingsSizes
            )
        }

        let rootShellSizes = [
            CGSize(width: 900, height: 620),
            CGSize(width: 1240, height: 820)
        ]
        for tab in WallspaceTab.allCases {
            vm.selectedTab = tab
            assertLayoutsCleanly(
                RootShellView(viewModel: vm, onImportRequested: {}, onOpenSettings: {}),
                sizes: rootShellSizes
            )
        }

        await vm.shutdownAndWait()
    }

    @Test("Launching already auto-paused starts surfaces paused and suppresses initial playlist rotation")
    func testBootstrapStartsSurfacesPausedAndSuppressesInitialPlaylistRotation() async throws {
        // Phase 1: Initial Low Power Mode + pausePlaylistsOnAutoPause == true.
        do {
            let harness = try makePR5Harness(
                initialPowerStatus: PowerStatusSnapshot(
                    isLowPowerModeEnabled: true,
                    isOnBattery: false,
                    batteryPercent: nil
                ),
                enableSystemMonitors: true
            )
            defer {
                harness.viewModel.shutdown()
                try? FileManager.default.removeItem(at: harness.baseURL)
            }

            let seeder = StarterWallpaperGenerator(
                paths: harness.paths,
                metadataProbe: MediaMetadataInspector(),
                width: 320,
                height: 180,
                fps: 10,
                durationSeconds: 0.2,
                logger: harness.logger
            )
            let starters = try await seeder.ensureStartersExist(registerIn: harness.libraryStore)
            let videos = starters.filter { $0.mediaKind == .video }
            #expect(videos.count >= 3)
            let savedDesktop = videos[0]
            let playlistItemA = videos[1]
            let playlistItemB = videos[2]

            _ = try await harness.stateStore.update { state in
                state.globalDesktopWallpaperID = savedDesktop.id
                state.autoPause.pauseOnLowPowerMode = true
                state.autoPause.pausePlaylistsOnAutoPause = true
            }
            let playlist = try await harness.playlistsStore.createPlaylist(
                name: "Launch Low Power Mix",
                wallpaperIDs: [playlistItemA.id, playlistItemB.id],
                rotationInterval: .fifteenMinutes,
                isShuffleEnabled: false
            )
            _ = try await harness.playlistsStore.setActivePlaylist(playlist.id, for: .desktopOnly)

            let vm = harness.viewModel
            await vm.bootstrap()

            let surface1 = try #require(harness.surfaceRegistry.surface(for: "1"))
            let surface2 = try #require(harness.surfaceRegistry.surface(for: "2"))
            #expect(surface1.displayVideoPausedHistory == [true])
            #expect(surface2.displayVideoPausedHistory == [true])
            #expect(surface1.isPaused)
            #expect(surface2.isPaused)
            #expect(vm.isEffectivelyPausedAll)
            #expect(vm.autoPauseSnapshot.shouldPausePlaylists)
            #expect(vm.activeAssignments["1"] == savedDesktop.id)
            #expect(vm.activeAssignments["2"] == savedDesktop.id)
            #expect(vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == true)
            #expect(vm.activePlaylistSlots[.desktopOnly]?.currentWallpaperID == nil)
            #expect(vm.activePlaylistSlots[.desktopOnly]?.isEffectivelyRotatingDesktop == false)

            // Clearing Low Power Mode resumes desktop playback and unpauses playlist rotation.
            harness.powerMonitor.emit(.acDesktop)
            let resumed = await waitUntil {
                !vm.isEffectivelyPausedAll
                    && vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == false
            }
            #expect(resumed)
            #expect(!surface1.isPaused)
            #expect(!surface2.isPaused)
            #expect(vm.activePlaylistSlots[.desktopOnly]?.isEffectivelyRotatingDesktop == true)

            await vm.shutdownAndWait()
        }

        // Phase 2: Initial fullscreen display "1" + pausePlaylistsOnAutoPause == true.
        do {
            let harness = try makePR5Harness(
                initialOccludedDisplays: ["1"],
                initialPowerStatus: .acDesktop,
                enableSystemMonitors: true
            )
            defer {
                harness.viewModel.shutdown()
                try? FileManager.default.removeItem(at: harness.baseURL)
            }

            let seeder = StarterWallpaperGenerator(
                paths: harness.paths,
                metadataProbe: MediaMetadataInspector(),
                width: 320,
                height: 180,
                fps: 10,
                durationSeconds: 0.2,
                logger: harness.logger
            )
            let starters = try await seeder.ensureStartersExist(registerIn: harness.libraryStore)
            let videos = starters.filter { $0.mediaKind == .video }
            #expect(videos.count >= 3)
            let savedDesktop = videos[0]
            let playlistItemA = videos[1]
            let playlistItemB = videos[2]

            _ = try await harness.stateStore.update { state in
                state.globalDesktopWallpaperID = savedDesktop.id
                state.autoPause.pauseOnFullscreen = true
                state.autoPause.pausePlaylistsOnAutoPause = true
            }
            let playlist = try await harness.playlistsStore.createPlaylist(
                name: "Launch Fullscreen Mix",
                wallpaperIDs: [playlistItemA.id, playlistItemB.id],
                rotationInterval: .fifteenMinutes,
                isShuffleEnabled: false
            )
            _ = try await harness.playlistsStore.setActivePlaylist(playlist.id, for: .desktopOnly)

            let vm = harness.viewModel
            await vm.bootstrap()

            let surface1 = try #require(harness.surfaceRegistry.surface(for: "1"))
            let surface2 = try #require(harness.surfaceRegistry.surface(for: "2"))
            #expect(surface1.displayVideoPausedHistory == [true])
            #expect(surface2.displayVideoPausedHistory == [false])
            #expect(surface1.isPaused)
            #expect(!surface2.isPaused)
            #expect(vm.autoPauseSnapshot.fullscreenAutoPausedDisplays == ["1"])
            #expect(vm.autoPauseSnapshot.shouldPausePlaylists)
            #expect(vm.activeAssignments["1"] == savedDesktop.id)
            #expect(vm.activeAssignments["2"] == savedDesktop.id)
            #expect(vm.activePlaylistSlots[.desktopOnly]?.isPausedByAutoPause == true)
            #expect(vm.activePlaylistSlots[.desktopOnly]?.currentWallpaperID == nil)

            await vm.shutdownAndWait()
        }
    }

    @Test("SettingsView log filtering anchors level tokens, keeps continuations, and caps display tail at 1500 lines")
    func testSettingsViewLogFilteringAnchoringAndDisplayTailCap() {
        let rawLog = [
            "[2026-12-10T15:00:00.000Z] [INFO] [Engine] Bootstrapped fine (unrelated text mentioning ] [ERROR] [ inside body)",
            "[2026-12-10T15:00:01.000Z] [ERROR] [Engine] Playback failed:",
            "continuation line 1 with details",
            "[bracketed-detail] continuation line 2",
            "[2026-12-10T15:00:02.000Z] [DEBUG] [Engine] Debug trace line",
            "[2026-12-10T15:00:03.000Z] [WARNING] [Storage] Low disk cache warning"
        ].joined(separator: "\n")

        let errorLines = SettingsView.filterLogLines(rawLog, level: .error)
        #expect(errorLines == [
            "[2026-12-10T15:00:01.000Z] [ERROR] [Engine] Playback failed:",
            "continuation line 1 with details",
            "[bracketed-detail] continuation line 2"
        ])

        let infoLines = SettingsView.filterLogLines(rawLog, level: .info)
        #expect(infoLines == [
            "[2026-12-10T15:00:00.000Z] [INFO] [Engine] Bootstrapped fine (unrelated text mentioning ] [ERROR] [ inside body)"
        ])

        let warningLines = SettingsView.filterLogLines(rawLog, level: .warning)
        #expect(warningLines == [
            "[2026-12-10T15:00:03.000Z] [WARNING] [Storage] Low disk cache warning"
        ])

        let manyLines = (1...1605).map { index in
            "[2026-12-10T15:00:00.000Z] [INFO] [Bulk] Entry \(index)"
        }
        let tail = SettingsView.displayedLogTail(from: manyLines)
        #expect(tail.totalMatchingCount == 1605)
        #expect(tail.lines.count == SettingsView.maxDisplayedLogLines)
        #expect(tail.lines.first == "[2026-12-10T15:00:00.000Z] [INFO] [Bulk] Entry 106")
        #expect(tail.lines.last == "[2026-12-10T15:00:00.000Z] [INFO] [Bulk] Entry 1605")
    }
}
