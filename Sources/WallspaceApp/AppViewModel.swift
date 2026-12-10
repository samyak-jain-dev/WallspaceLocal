import AppKit
import CoreGraphics
import Foundation
import Observation
import WallspaceCore
import WallspaceEngine

private final class WorkspaceWakeObserver: SystemWakeObserving, @unchecked Sendable {
    private let notificationCenter: NotificationCenter
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var observerToken: NSObjectProtocol?
    private var activeHandler: (@Sendable () -> Void)?

    init(notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.notificationCenter = notificationCenter
    }

    deinit {
        stop()
    }

    func start(onWake: @escaping @Sendable () -> Void) {
        let staleToken: NSObjectProtocol?
        let startGeneration: UInt64

        lock.lock()
        generation &+= 1
        startGeneration = generation
        staleToken = observerToken
        observerToken = nil
        activeHandler = onWake
        lock.unlock()

        if let staleToken {
            notificationCenter.removeObserver(staleToken)
        }

        let newToken = notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.notifyIfActive(expectedGeneration: startGeneration)
        }

        var shouldDiscard = false
        lock.lock()
        if generation == startGeneration && activeHandler != nil {
            observerToken = newToken
        } else {
            shouldDiscard = true
        }
        lock.unlock()

        if shouldDiscard {
            notificationCenter.removeObserver(newToken)
        }
    }

    func stop() {
        let staleToken: NSObjectProtocol?

        lock.lock()
        generation &+= 1
        staleToken = observerToken
        observerToken = nil
        activeHandler = nil
        lock.unlock()

        if let staleToken {
            notificationCenter.removeObserver(staleToken)
        }
    }

    private func notifyIfActive(expectedGeneration: UInt64) {
        let handler: (@Sendable () -> Void)?
        lock.lock()
        handler = (generation == expectedGeneration) ? activeHandler : nil
        lock.unlock()

        // Invoke outside lock so stop() inside the callback cannot deadlock.
        handler?()
    }
}

@MainActor
private final class AutomationBridge: AutomationApplyHandling {
    private weak var viewModel: AppViewModel?
    private let expectedEpoch: UInt64

    init(viewModel: AppViewModel, expectedEpoch: UInt64) {
        self.viewModel = viewModel
        self.expectedEpoch = expectedEpoch
    }

    func applyAutomatedDesktop(_ item: WallpaperItem) async {
        await viewModel?.handleAutomatedDesktopApply(item, expectedEpoch: expectedEpoch)
    }

    func applyAutomatedLockScreen(_ item: WallpaperItem) async {
        await viewModel?.handleAutomatedLockScreenApply(item, expectedEpoch: expectedEpoch)
    }

    func automationStatusDidChange(_ snapshot: AutomationStatusSnapshot) async {
        viewModel?.handleAutomationStatusSnapshot(snapshot, expectedEpoch: expectedEpoch)
    }
}

@MainActor
private final class AutoPauseBridge: AutoPauseApplying {
    private weak var viewModel: AppViewModel?
    private let expectedEpoch: UInt64

    init(viewModel: AppViewModel, expectedEpoch: UInt64) {
        self.viewModel = viewModel
        self.expectedEpoch = expectedEpoch
    }

    func applyAutoPauseState(_ snapshot: AutoPauseStateSnapshot) async {
        await viewModel?.handleAutoPauseState(snapshot, expectedEpoch: expectedEpoch)
    }
}

private struct SplitMix64Generator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@MainActor
@Observable
final class AppViewModel {
    @ObservationIgnored private let paths: StoragePaths
    @ObservationIgnored private let persistence: PersistenceStore
    @ObservationIgnored private let logger: AppLogger
    @ObservationIgnored private let stateStore: AppStateStore
    @ObservationIgnored private let libraryStore: LocalLibraryStore
    @ObservationIgnored private let collections: UserCollectionStores
    @ObservationIgnored private let thumbnailGenerator: ThumbnailGenerator
    @ObservationIgnored private let videoConverter: VideoConversionService
    @ObservationIgnored private let starterGenerator: StarterWallpaperGenerator
    @ObservationIgnored private let staticApplier: StaticWallpaperApplier
    @ObservationIgnored private let lockScreenBridge: any LockScreenWallpaperControlling
    @ObservationIgnored private let screenProvider: any ScreenProviding
    @ObservationIgnored private let monitorObserver: any MonitorObserving
    @ObservationIgnored private let engine: DesktopWallpaperEngine
    @ObservationIgnored private let playlistsStore: PlaylistsStore
    @ObservationIgnored private let playlistController: PlaylistPlaybackController
    @ObservationIgnored private let dayNightScheduler: DayNightScheduler
    @ObservationIgnored private let lightDarkController: LightDarkController
    @ObservationIgnored private let automationArbiter: AutomationArbiter
    @ObservationIgnored private let cacheManager: CacheManager
    @ObservationIgnored private let autoPauseCoordinator: AutoPauseCoordinator
    @ObservationIgnored private let fullscreenMonitor: any FullscreenMonitoring
    @ObservationIgnored private let powerMonitor: any PowerStateMonitoring
    @ObservationIgnored private let statsMonitor: any SystemStatsProviding
    @ObservationIgnored private let loginItemController: any LoginItemControlling
    @ObservationIgnored private let enableFolderWatcher: Bool
    @ObservationIgnored private let enableSystemMonitors: Bool
    @ObservationIgnored private let now: @Sendable () -> Date

    @ObservationIgnored var onMenuBarStateChanged: (@MainActor () -> Void)? = nil

    @ObservationIgnored private var folderWatcher: FolderWatcher?
    @ObservationIgnored private var pendingDeepLinks: [URL] = []
    @ObservationIgnored private var isBootstrapping = false
    @ObservationIgnored private var isScanningWatchedFolders = false
    @ObservationIgnored private var needsFollowUpWatcherScan = false
    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored private var folderScanTask: Task<Void, Never>?
    @ObservationIgnored private var folderScanTaskID: UUID?
    @ObservationIgnored private var lifecycleEpoch: UInt64 = 0
    @ObservationIgnored private var pendingArbiterStopTask: Task<Void, Never>?
    @ObservationIgnored private var pendingArbiterStopID: UUID?
    @ObservationIgnored private var pendingAutoPauseStopTask: Task<Void, Never>?
    @ObservationIgnored private var pendingAutoPauseStopID: UUID?
    @ObservationIgnored private var lastFullscreenPausedDisplays: Set<String> = []
    @ObservationIgnored private var isAutomationArbiterRunning = false

    var pendingDeepLinkCount: Int {
        pendingDeepLinks.count
    }

    var selectedTab: WallspaceTab = .home
    var loadingState: AppLoadingState = .idle
    var items: [WallpaperItem] = []
    var customCategories: [String] = []
    var watchedFolders: [String] = []
    var recentsIDs: [UUID] = []
    var displays: [DisplayDescriptor] = []
    var activeAssignments: [String: UUID] = [:]
    var activeLockScreenWallpaperID: UUID? = nil
    var selectedApplyTarget: ApplyTarget = .allDisplays
    var playbackSpeed: PlaybackSpeed = .normal
    var isSearchOverlayPresented: Bool = false
    var searchOverlayQuery: String = ""
    var exploreSearchQuery: String = ""
    var exploreSelectedCategory: String? = nil
    var exploreMediaFilter: WallpaperMediaKind? = nil
    var exploreOnlyExclusive: Bool = false
    var exploreOnlyLockscreenExclusive: Bool = false
    var popularSortOption: SortOption = .mostApplied
    var popularMediaFilter: WallpaperMediaKind? = nil
    var fullscreenItemID: UUID? = nil
    var activeToast: AppToast? = nil
    var discoverOrderSeed: UInt64 = 1
    var isBootstrapped: Bool = false

    var playlists: [WallpaperPlaylist] = []
    var selectedPlaylistID: UUID? = nil
    var activeCombinedPlaylistID: UUID? = nil
    var activeDesktopOnlyPlaylistID: UUID? = nil
    var activeLockScreenOnlyPlaylistID: UUID? = nil
    var activePlaylistSlots: [PlaylistSlot: PlaylistSlotRuntimeState] = [:]
    var dayNightConfig: DayNightConfig = .default
    var lightDarkConfig: LightDarkConfig = .default
    var currentDayNightPhase: DayNightPhase? = nil
    var currentSystemAppearance: SystemAppearanceMode = .dark
    var desktopClaimedByScheduler: AutomationSchedulerSource? = nil
    var lockScreenClaimedByScheduler: AutomationSchedulerSource? = nil

    var autoPauseSettings: AutoPauseSettings = .default
    var autoPauseSnapshot: AutoPauseStateSnapshot = AutoPauseCoordinator.evaluateSnapshot(
        settings: .default,
        userPausedAll: false,
        powerStatus: .acDesktop,
        rawFullscreenDisplays: []
    )
    var preferOriginalQuality: Bool = true
    var syncStaticDesktopImage: Bool = true
    var showMenuBarIcon: Bool = true
    var keepRunningInMenuBar: Bool = true
    var cacheAutoClearIntervalDays: Int = 0
    var lastCacheAutoClearAt: Date? = nil
    var perMonitorOverrides: [String: UUID] = [:]
    var systemStats: SystemStatsSnapshot = .empty
    var loginItemStatus: LoginItemStatus = .disabled
    var logText: String = ""
    var isRegeneratingStarters: Bool = false

    init(
        paths: StoragePaths,
        persistence: PersistenceStore,
        logger: AppLogger,
        stateStore: AppStateStore,
        libraryStore: LocalLibraryStore,
        collections: UserCollectionStores,
        thumbnailGenerator: ThumbnailGenerator,
        videoConverter: VideoConversionService,
        starterGenerator: StarterWallpaperGenerator,
        staticApplier: StaticWallpaperApplier,
        lockScreenBridge: any LockScreenWallpaperControlling,
        screenProvider: any ScreenProviding,
        monitorObserver: any MonitorObserving,
        engine: DesktopWallpaperEngine,
        playlistsStore: PlaylistsStore? = nil,
        playlistController: PlaylistPlaybackController? = nil,
        dayNightScheduler: DayNightScheduler? = nil,
        lightDarkController: LightDarkController? = nil,
        automationArbiter: AutomationArbiter? = nil,
        cacheManager: CacheManager? = nil,
        autoPauseCoordinator: AutoPauseCoordinator? = nil,
        fullscreenMonitor: (any FullscreenMonitoring)? = nil,
        powerMonitor: (any PowerStateMonitoring)? = nil,
        statsMonitor: (any SystemStatsProviding)? = nil,
        loginItemController: (any LoginItemControlling)? = nil,
        enableFolderWatcher: Bool = true,
        enableSystemMonitors: Bool = false,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let resolvedPlaylistsStore = playlistsStore ?? PlaylistsStore(paths: paths, persistence: persistence)
        let resolvedPlaylistController = playlistController ?? PlaylistPlaybackController(
            playlistsStore: resolvedPlaylistsStore,
            libraryStore: libraryStore,
            logger: logger
        )
        let resolvedDayNightScheduler = dayNightScheduler ?? DayNightScheduler(logger: logger)
        let resolvedLightDarkController = lightDarkController ?? LightDarkController(logger: logger)
        let resolvedAutomationArbiter = automationArbiter ?? AutomationArbiter(
            stateStore: stateStore,
            playlistsStore: resolvedPlaylistsStore,
            libraryStore: libraryStore,
            playlistController: resolvedPlaylistController,
            dayNightScheduler: resolvedDayNightScheduler,
            lightDarkController: resolvedLightDarkController,
            logger: logger
        )
        let resolvedCacheManager = cacheManager ?? CacheManager(paths: paths)
        let resolvedAutoPauseCoordinator = autoPauseCoordinator ?? AutoPauseCoordinator()
        let resolvedFullscreenMonitor = fullscreenMonitor ?? SystemFullscreenMonitor()
        let resolvedPowerMonitor = powerMonitor ?? PowerStateMonitor()
        let resolvedStatsMonitor = statsMonitor ?? SystemStatsMonitor(cacheManager: resolvedCacheManager)
        let resolvedLoginItemController = loginItemController ?? LoginItemController()

        self.paths = paths
        self.persistence = persistence
        self.logger = logger
        self.stateStore = stateStore
        self.libraryStore = libraryStore
        self.collections = collections
        self.thumbnailGenerator = thumbnailGenerator
        self.videoConverter = videoConverter
        self.starterGenerator = starterGenerator
        self.staticApplier = staticApplier
        self.lockScreenBridge = lockScreenBridge
        self.screenProvider = screenProvider
        self.monitorObserver = monitorObserver
        self.engine = engine
        self.playlistsStore = resolvedPlaylistsStore
        self.playlistController = resolvedPlaylistController
        self.dayNightScheduler = resolvedDayNightScheduler
        self.lightDarkController = resolvedLightDarkController
        self.automationArbiter = resolvedAutomationArbiter
        self.cacheManager = resolvedCacheManager
        self.autoPauseCoordinator = resolvedAutoPauseCoordinator
        self.fullscreenMonitor = resolvedFullscreenMonitor
        self.powerMonitor = resolvedPowerMonitor
        self.statsMonitor = resolvedStatsMonitor
        self.loginItemController = resolvedLoginItemController
        self.enableFolderWatcher = enableFolderWatcher
        self.enableSystemMonitors = enableSystemMonitors
        self.now = now

        self.engine.onWarning = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self, self.isBootstrapped || self.loadingState != .idle else { return }
                self.activeAssignments = self.engine.activeAssignments
                self.showToast(kind: .warning, message: message)
            }
        }
    }

    static func makeLive() -> AppViewModel {
        let paths = StoragePaths.live
        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let stateStore = AppStateStore(paths: paths, persistence: persistence)
        let metadataProbe = MediaMetadataInspector()
        let libraryStore = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: metadataProbe,
            logger: logger
        )
        let collections = UserCollectionStores(stateStore: stateStore)
        let thumbnailGenerator = ThumbnailGenerator(paths: paths)
        let videoConverter = VideoConversionService(paths: paths, logger: logger)
        let starterGenerator = StarterWallpaperGenerator(
            paths: paths,
            metadataProbe: metadataProbe,
            logger: logger
        )
        let staticApplier = StaticWallpaperApplier(
            thumbnailGenerator: thumbnailGenerator,
            imageApplier: SystemDesktopImageApplier(),
            logger: logger
        )
        let lockScreenBridge = LockScreenWallpaperBridge(
            stateStore: stateStore,
            staticApplier: staticApplier,
            videoConverter: videoConverter,
            logger: logger
        )
        let screenProvider = SystemScreenProvider()
        let monitorObserver = MonitorObserver()
        let engine = DesktopWallpaperEngine(
            stateStore: stateStore,
            library: libraryStore,
            thumbnailGenerator: thumbnailGenerator,
            staticApplier: staticApplier,
            lockScreenBridge: lockScreenBridge,
            screenProvider: screenProvider,
            monitorObserver: monitorObserver,
            logger: logger
        )
        let playlistsStore = PlaylistsStore(paths: paths, persistence: persistence)
        let playlistController = PlaylistPlaybackController(
            playlistsStore: playlistsStore,
            libraryStore: libraryStore,
            logger: logger
        )
        let dayNightScheduler = DayNightScheduler(
            wakeObserver: WorkspaceWakeObserver(),
            logger: logger
        )
        let lightDarkController = LightDarkController(logger: logger)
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
        let fullscreenMonitor = SystemFullscreenMonitor()
        let powerMonitor = PowerStateMonitor()
        let statsMonitor = SystemStatsMonitor(cacheManager: cacheManager)
        let loginItemController = LoginItemController()
        return AppViewModel(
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
            enableFolderWatcher: true,
            enableSystemMonitors: true
        )
    }

    var availableItems: [WallpaperItem] {
        items.filter { $0.availability == .available }
    }

    var heroItems: [WallpaperItem] {
        let candidates = availableItems.filter { $0.isExclusive && $0.mediaKind == .video }
            + availableItems.filter { $0.isExclusive && $0.mediaKind != .video }
            + availableItems.filter { !$0.isExclusive && $0.mediaKind == .video }
            + availableItems.filter { !$0.isExclusive && $0.mediaKind != .video }

        var result: [WallpaperItem] = []
        var seen = Set<UUID>()
        for item in candidates where seen.insert(item.id).inserted {
            result.append(item)
            if result.count == 6 {
                break
            }
        }
        return result
    }

    var recentItems: [WallpaperItem] {
        let byID = Dictionary(availableItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return recentsIDs.compactMap { byID[$0] }
    }

    var favoriteItems: [WallpaperItem] {
        availableItems.filter(\.isLiked)
    }

    var exclusiveItems: [WallpaperItem] {
        availableItems.filter(\.isExclusive)
    }

    var lockscreenExclusiveItems: [WallpaperItem] {
        availableItems.filter(\.isLockscreenExclusive)
    }

    var customImportedItems: [WallpaperItem] {
        availableItems.filter { $0.sourceKind != .starter }
    }

    var allCategories: [String] {
        var seenLower = Set<String>()
        var categories: [String] = []
        for raw in availableItems.map(\.category) + customCategories {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seenLower.insert(key).inserted {
                categories.append(trimmed)
            }
        }
        return categories.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var categorySections: [(category: String, items: [WallpaperItem])] {
        var grouped: [String: (title: String, items: [WallpaperItem])] = [:]
        for item in availableItems {
            let trimmed = item.category.trimmingCharacters(in: .whitespacesAndNewlines)
            let categoryName = trimmed.isEmpty ? "Custom" : trimmed
            let key = categoryName.lowercased()
            if var entry = grouped[key] {
                entry.items.append(item)
                grouped[key] = entry
            } else {
                grouped[key] = (categoryName, [item])
            }
        }
        return grouped.values
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            .map { (category: $0.title, items: $0.items) }
    }

    var exploreFilteredItems: [WallpaperItem] {
        let trimmedSearch = exploreSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCategory = exploreSelectedCategory?.trimmingCharacters(in: .whitespacesAndNewlines)

        let filtered = availableItems.filter { item in
            if let trimmedCategory, !trimmedCategory.isEmpty,
               item.category.caseInsensitiveCompare(trimmedCategory) != .orderedSame {
                return false
            }
            if let exploreMediaFilter, item.mediaKind != exploreMediaFilter {
                return false
            }
            if exploreOnlyExclusive && !item.isExclusive {
                return false
            }
            if exploreOnlyLockscreenExclusive && !item.isLockscreenExclusive {
                return false
            }
            if !trimmedSearch.isEmpty && !matchesSearch(item, query: trimmedSearch) {
                return false
            }
            return true
        }
        return sortItems(filtered, by: .recentlyAdded)
    }

    var discoverItems: [WallpaperItem] {
        shuffledItems(availableItems, seed: discoverOrderSeed)
    }

    var latestItems: [WallpaperItem] {
        sortItems(availableItems, by: .recentlyAdded)
    }

    var popularItems: [WallpaperItem] {
        let filtered = availableItems.filter { item in
            if let popularMediaFilter, item.mediaKind != popularMediaFilter {
                return false
            }
            return true
        }
        return sortItems(filtered, by: popularSortOption)
    }

    var searchOverlayResults: [WallpaperItem] {
        let trimmed = searchOverlayQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return latestItems
        }
        return sortItems(
            availableItems.filter { matchesSearch($0, query: trimmed) },
            by: .recentlyAdded
        )
    }

    var fullscreenItem: WallpaperItem? {
        guard let fullscreenItemID else { return nil }
        return items.first { $0.id == fullscreenItemID }
    }

    var selectedPlaylist: WallpaperPlaylist? {
        guard let selectedPlaylistID else { return nil }
        return playlists.first { $0.id == selectedPlaylistID }
    }

    var hasAnyActivePlaylist: Bool {
        activeCombinedPlaylistID != nil
            || activeDesktopOnlyPlaylistID != nil
            || activeLockScreenOnlyPlaylistID != nil
    }

    var activeScheduleCount: Int {
        [dayNightConfig.isEnabled, lightDarkConfig.isEnabled].filter { $0 }.count
    }

    var isUserPausedAll: Bool {
        autoPauseSnapshot.userPausedAll
    }

    var isEffectivelyPausedAll: Bool {
        autoPauseSnapshot.isEffectivelyPausedAll
    }

    var primaryActivePlaylistSlot: PlaylistSlot? {
        if activeCombinedPlaylistID != nil {
            return .combined
        }
        if activeDesktopOnlyPlaylistID != nil {
            return .desktopOnly
        }
        if activeLockScreenOnlyPlaylistID != nil {
            return .lockScreenOnly
        }
        return nil
    }

    var primaryActivePlaylist: WallpaperPlaylist? {
        guard let slot = primaryActivePlaylistSlot else { return nil }
        let targetID: UUID?
        switch slot {
        case .combined:
            targetID = activeCombinedPlaylistID
        case .desktopOnly:
            targetID = activeDesktopOnlyPlaylistID
        case .lockScreenOnly:
            targetID = activeLockScreenOnlyPlaylistID
        }
        guard let targetID else { return nil }
        return playlists.first { $0.id == targetID }
    }

    var currentPreviewWallpaperItem: WallpaperItem? {
        if let mainDisplay = displays.first(where: \.isMain),
           let id = activeAssignments[mainDisplay.displayID],
           let assigned = item(for: id) {
            return assigned
        }
        for display in displays {
            if let id = activeAssignments[display.displayID],
               let assigned = item(for: id) {
                return assigned
            }
        }
        if let lockID = activeLockScreenWallpaperID,
           let lockItem = item(for: lockID) {
            return lockItem
        }
        return recentItems.first ?? availableItems.first
    }

    var activePauseSummaryLabel: String {
        guard autoPauseSnapshot.isEffectivelyPausedAll
                || !autoPauseSnapshot.fullscreenAutoPausedDisplays.isEmpty else {
            return "Playing"
        }
        let labels = autoPauseSnapshot.activeReasons.map(\.label)
        return labels.isEmpty ? "Paused" : labels.joined(separator: ", ")
    }

    var appSupportDirectoryURL: URL {
        paths.appSupportDirectory
    }

    var cachesDirectoryURL: URL {
        paths.cachesDirectory
    }

    var logFileURL: URL {
        paths.logFileURL
    }

    func playlistsContaining(wallpaperID: UUID) -> [WallpaperPlaylist] {
        playlists.filter { $0.wallpaperIDs.contains(wallpaperID) }
    }

    func item(for id: UUID?) -> WallpaperItem? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    func activeSlot(for playlistID: UUID) -> PlaylistSlot? {
        if activeCombinedPlaylistID == playlistID {
            return .combined
        }
        if activeDesktopOnlyPlaylistID == playlistID {
            return .desktopOnly
        }
        if activeLockScreenOnlyPlaylistID == playlistID {
            return .lockScreenOnly
        }
        return nil
    }

    func bootstrap() async {
        guard !isBootstrapping else { return }
        if isBootstrapped && loadingState == .ready {
            return
        }

        isBootstrapping = true
        defer { isBootstrapping = false }

        let expectedEpoch = lifecycleEpoch
        await pendingArbiterStopTask?.value
        await pendingAutoPauseStopTask?.value
        guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
            return
        }

        loadingState = .loading("Preparing local wallpaper library...")
        do {
            try paths.ensureDirectoriesExist()
            var loadedState = await stateStore.load()
            let loadedLibrary = await libraryStore.load()
            let loadedPlaylists = await playlistsStore.load()
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                    teardownRuntime(clearPendingDeepLinks: false)
                }
                return
            }

            if loadedState.cacheAutoClearIntervalDays > 0 {
                let currentTime = now()
                if loadedState.lastCacheAutoClearAt == nil {
                    if let updated = try? await stateStore.update({ state in
                        if state.cacheAutoClearIntervalDays > 0 && state.lastCacheAutoClearAt == nil {
                            state.lastCacheAutoClearAt = currentTime
                        }
                    }) {
                        loadedState = updated
                    }
                    guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                        if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                            teardownRuntime(clearPendingDeepLinks: false)
                        }
                        return
                    }
                } else if (try? cacheManager.clearCachesIfDue(
                    intervalDays: loadedState.cacheAutoClearIntervalDays,
                    lastClearedAt: loadedState.lastCacheAutoClearAt,
                    now: currentTime
                )) == true {
                    let intervalDays = loadedState.cacheAutoClearIntervalDays
                    if let updated = try? await stateStore.update({ state in
                        state.lastCacheAutoClearAt = currentTime
                    }) {
                        loadedState = updated
                    }
                    guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                        if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                            teardownRuntime(clearPendingDeepLinks: false)
                        }
                        return
                    }
                    await logger.log(
                        .info,
                        category: "AppViewModel",
                        "Automatically cleared disk caches after \(intervalDays)-day schedule."
                    )
                    guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                        if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                            teardownRuntime(clearPendingDeepLinks: false)
                        }
                        return
                    }
                }
            }

            customCategories = loadedLibrary.customCategories
            applyStateDocument(loadedState)
            playlists = loadedPlaylists.playlists
            selectedPlaylistID = loadedPlaylists.playlists.first?.id
            activeCombinedPlaylistID = loadedPlaylists.activeCombinedPlaylistID
            activeDesktopOnlyPlaylistID = loadedPlaylists.activeDesktopOnlyPlaylistID
            activeLockScreenOnlyPlaylistID = loadedPlaylists.activeLockScreenOnlyPlaylistID

            loadingState = .loading("Generating starter wallpapers...")
            _ = try await starterGenerator.ensureStartersExist(registerIn: libraryStore)
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                    teardownRuntime(clearPendingDeepLinks: false)
                }
                return
            }

            if !loadedState.watchedFolders.isEmpty {
                loadingState = .loading("Scanning watched folders...")
                let roots = loadedState.watchedFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
                _ = await libraryStore.scanWatchedFolders(roots)
                guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                    if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                        teardownRuntime(clearPendingDeepLinks: false)
                    }
                    return
                }
            }

            refreshDisplays()
            let initialPower = enableSystemMonitors ? powerMonitor.currentStatus() : .acDesktop
            let initialFullscreen = enableSystemMonitors
                ? fullscreenMonitor.currentOccludedDisplays(includeMaximized: loadedState.autoPause.pauseOnMaximizedWindow)
                : []
            let autoPauseBridge = AutoPauseBridge(viewModel: self, expectedEpoch: expectedEpoch)
            let initialAutoPause = await autoPauseCoordinator.start(
                settings: loadedState.autoPause,
                initialPowerStatus: initialPower,
                initialFullscreenDisplays: initialFullscreen,
                applyHandler: autoPauseBridge
            )
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                    teardownRuntime(clearPendingDeepLinks: false)
                }
                return
            }
            autoPauseSnapshot = initialAutoPause
            autoPauseSettings = initialAutoPause.settings

            loadingState = .loading("Starting desktop wallpaper engine...")
            await engine.startAndRestore()
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                    teardownRuntime(clearPendingDeepLinks: false)
                }
                return
            }

            let initialArbiterAutoPause = autoPauseSnapshot.shouldPausePlaylists
            let bridge = AutomationBridge(viewModel: self, expectedEpoch: expectedEpoch)
            await automationArbiter.start(
                applyHandler: bridge,
                initialPausedByAutoPause: initialArbiterAutoPause
            )
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                    teardownRuntime(clearPendingDeepLinks: false)
                }
                return
            }
            isAutomationArbiterRunning = true
            if autoPauseSnapshot.shouldPausePlaylists != initialArbiterAutoPause {
                let syncedSnapshot = await automationArbiter.setAutoPausePausedPlaylists(
                    autoPauseSnapshot.shouldPausePlaylists
                )
                guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                    if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                        teardownRuntime(clearPendingDeepLinks: false)
                    }
                    return
                }
                applyAutomationSnapshot(syncedSnapshot)
            }

            updateFolderWatcher()
            await syncFromStores(expectedEpoch: expectedEpoch)
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                    teardownRuntime(clearPendingDeepLinks: false)
                }
                return
            }

            await refreshSystemStats(expectedEpoch: expectedEpoch)
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                    teardownRuntime(clearPendingDeepLinks: false)
                }
                return
            }
            refreshLoginItemStatus()
            await refreshLogs(expectedEpoch: expectedEpoch)
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
                if Task.isCancelled && lifecycleEpoch == expectedEpoch {
                    teardownRuntime(clearPendingDeepLinks: false)
                }
                return
            }

            if enableSystemMonitors {
                fullscreenMonitor.start(includeMaximized: loadedState.autoPause.pauseOnMaximizedWindow) { [weak self] occluded in
                    Task { @MainActor [weak self] in
                        guard let self, self.lifecycleEpoch == expectedEpoch else { return }
                        await self.autoPauseCoordinator.updateFullscreenDisplays(occluded)
                    }
                }
                powerMonitor.start { [weak self] status in
                    Task { @MainActor [weak self] in
                        guard let self, self.lifecycleEpoch == expectedEpoch else { return }
                        await self.autoPauseCoordinator.updatePowerStatus(status)
                    }
                }
            }

            isBootstrapped = true
            loadingState = .ready
            onMenuBarStateChanged?()

            let queuedLinks = pendingDeepLinks
            pendingDeepLinks.removeAll()
            for url in queuedLinks {
                guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { break }
                await handleDeepLink(url)
            }
        } catch is CancellationError {
            if lifecycleEpoch == expectedEpoch {
                teardownRuntime(clearPendingDeepLinks: false)
            }
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Bootstrap failed: \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            loadingState = .failed(error.localizedDescription)
            showToast(kind: .error, message: "Failed to initialize library: \(error.localizedDescription)")
        }
    }

    func refreshDisplays() {
        displays = screenProvider.currentDisplays()
        if isBootstrapped {
            onMenuBarStateChanged?()
        }
    }

    func apply(_ item: WallpaperItem, target: ApplyTarget? = nil) async {
        let expectedEpoch = lifecycleEpoch
        let effectiveTarget = target ?? selectedApplyTarget
        do {
            guard item.availability == .available else {
                throw WallpaperEngineError.wallpaperOffline(item.id)
            }

            let snapshot: AutomationStatusSnapshot
            let toastMessage: String
            switch effectiveTarget {
            case .allDisplays:
                try await engine.applyToAllDisplays(item)
                guard lifecycleEpoch == expectedEpoch else { return }
                try await collections.recordApply(wallpaperID: item.id, library: libraryStore)
                guard lifecycleEpoch == expectedEpoch else { return }
                snapshot = await automationArbiter.handleManualApplyToAllDisplays()
                toastMessage = "Applied \"\(item.title)\" to all displays."

            case .display(let displayID):
                try await engine.apply(item, toDisplay: displayID)
                guard lifecycleEpoch == expectedEpoch else { return }
                try await collections.recordApply(wallpaperID: item.id, library: libraryStore)
                guard lifecycleEpoch == expectedEpoch else { return }
                snapshot = await automationArbiter.handleManualApplyToSingleDisplay(displayID: displayID)
                let displayName = displays.first(where: { $0.displayID == displayID })?.localizedName
                    ?? "Display \(displayID)"
                toastMessage = "Applied \"\(item.title)\" to \(displayName)."

            case .lockScreen:
                _ = try await lockScreenBridge.applyLockScreen(wallpaper: item)
                guard lifecycleEpoch == expectedEpoch else { return }
                try await collections.recordApply(wallpaperID: item.id, library: libraryStore)
                guard lifecycleEpoch == expectedEpoch else { return }
                snapshot = await automationArbiter.handleManualApplyToLockScreen()
                toastMessage = "Applied \"\(item.title)\" to Lock Screen."
            }

            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .success, message: toastMessage)
            refreshDisplays()
            await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            refreshDisplays()
            await logger.log(.error, category: "AppViewModel", "Apply failed for \(item.id.uuidString): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not apply \"\(item.title)\": \(error.localizedDescription)")
        }
    }

    func clearLockScreenOverride() async {
        let expectedEpoch = lifecycleEpoch
        do {
            try await lockScreenBridge.clearLockScreenOverride()
            guard lifecycleEpoch == expectedEpoch else { return }
            await engine.reapplyAll()
            guard lifecycleEpoch == expectedEpoch else { return }
            await syncFromStores(expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .info, message: "Cleared Lock Screen wallpaper override.")
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to clear lock screen override: \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not clear Lock Screen override: \(error.localizedDescription)")
        }
    }

    func setPlaybackSpeed(_ speed: PlaybackSpeed) async {
        let expectedEpoch = lifecycleEpoch
        do {
            try await engine.setPlaybackSpeed(speed)
            guard lifecycleEpoch == expectedEpoch else { return }
            playbackSpeed = speed
            onMenuBarStateChanged?()
            showToast(kind: .info, message: "Playback speed set to \(speed.label).")
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to set playback speed: \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not change playback speed: \(error.localizedDescription)")
        }
    }

    func toggleLike(_ item: WallpaperItem) async {
        let expectedEpoch = lifecycleEpoch
        do {
            _ = try await collections.toggleLike(wallpaperID: item.id, library: libraryStore)
            guard lifecycleEpoch == expectedEpoch else { return }
            let refreshedItems = await libraryStore.allItems()
            guard lifecycleEpoch == expectedEpoch else { return }
            items = refreshedItems
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Toggle like failed for \(item.id.uuidString): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not update favorite status: \(error.localizedDescription)")
        }
    }

    func presentToast(kind: AppToast.Kind, message: String) {
        showToast(kind: kind, message: message)
    }

    func importFiles(_ urls: [URL], unreadableDropCount: Int = 0) async {
        let expectedEpoch = lifecycleEpoch
        if urls.isEmpty {
            if unreadableDropCount > 0 {
                let message = unreadableDropCount == 1
                    ? "Could not read dropped file URL."
                    : "Could not read \(unreadableDropCount) dropped file URLs."
                showToast(kind: .error, message: message)
            }
            return
        }

        var importedCount = 0
        var failedNames: [String] = []

        for url in urls {
            guard lifecycleEpoch == expectedEpoch else { return }
            do {
                _ = try await libraryStore.importCopy(from: url)
                importedCount += 1
            } catch is CancellationError {
                return
            } catch {
                let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
                failedNames.append(name)
                await logger.log(
                    .warning,
                    category: "AppViewModel",
                    "Skipped import for \(url.path): \(error.localizedDescription)"
                )
            }
        }

        guard lifecycleEpoch == expectedEpoch else { return }
        let refreshedItems = await libraryStore.allItems()
        guard lifecycleEpoch == expectedEpoch else { return }
        items = refreshedItems
        let snapshot = await automationArbiter.syncAfterLibraryOrPlaylistMutation()
        guard lifecycleEpoch == expectedEpoch else { return }
        await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
        guard lifecycleEpoch == expectedEpoch else { return }

        if importedCount > 0 && failedNames.isEmpty && unreadableDropCount == 0 {
            let label = importedCount == 1 ? "1 wallpaper" : "\(importedCount) wallpapers"
            showToast(kind: .success, message: "Imported \(label).")
        } else if importedCount > 0 {
            var skippedParts: [String] = []
            if !failedNames.isEmpty {
                let previewNames = summarizeFileNames(failedNames)
                skippedParts.append("\(failedNames.count) invalid item(s): \(previewNames)")
            }
            if unreadableDropCount > 0 {
                skippedParts.append("\(unreadableDropCount) unreadable dropped item(s)")
            }
            showToast(
                kind: .warning,
                message: "Imported \(importedCount) wallpaper(s); skipped \(skippedParts.joined(separator: " and "))."
            )
        } else {
            let previewNames = summarizeFileNames(failedNames)
            if unreadableDropCount > 0 {
                showToast(
                    kind: .error,
                    message: "Could not import \(failedNames.count) item(s) (\(previewNames)); skipped \(unreadableDropCount) unreadable dropped item(s)."
                )
            } else {
                showToast(
                    kind: .error,
                    message: "Could not import \(failedNames.count) item(s): \(previewNames)."
                )
            }
        }
    }

    func addWatchedFolder(_ url: URL) async {
        let expectedEpoch = lifecycleEpoch
        let canonical = MediaFileSupport.canonicalPath(for: url)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            showToast(kind: .error, message: "Selected path is not a readable folder.")
            return
        }

        do {
            let alreadyWatched = watchedFolders.contains {
                MediaFileSupport.canonicalPath(for: URL(fileURLWithPath: $0)) == canonical
            }
            if !alreadyWatched {
                let updated = try await stateStore.update { state in
                    if !state.watchedFolders.contains(canonical) {
                        state.watchedFolders.append(canonical)
                    }
                }
                guard lifecycleEpoch == expectedEpoch else { return }
                watchedFolders = updated.watchedFolders
                updateFolderWatcher()
            }

            await rescanWatchedFolders()
            guard lifecycleEpoch == expectedEpoch else { return }

            let folderName = URL(fileURLWithPath: canonical).lastPathComponent
            if alreadyWatched {
                showToast(kind: .info, message: "Rescanned watched folder \"\(folderName)\".")
            } else {
                showToast(kind: .success, message: "Watching folder \"\(folderName)\".")
            }
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to add watched folder \(canonical): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not watch folder: \(error.localizedDescription)")
        }
    }

    func removeWatchedFolder(_ path: String) async {
        let expectedEpoch = lifecycleEpoch
        let canonical = MediaFileSupport.canonicalPath(for: URL(fileURLWithPath: path))
        do {
            let updated = try await stateStore.update { state in
                state.watchedFolders.removeAll {
                    $0 == path || MediaFileSupport.canonicalPath(for: URL(fileURLWithPath: $0)) == canonical
                }
            }
            guard lifecycleEpoch == expectedEpoch else { return }
            watchedFolders = updated.watchedFolders
            updateFolderWatcher()
            await rescanWatchedFolders()
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .info, message: "Removed watched folder.")
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to remove watched folder \(canonical): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not remove watched folder: \(error.localizedDescription)")
        }
    }

    func rescanWatchedFolders() async {
        let expectedEpoch = lifecycleEpoch
        guard !Task.isCancelled else { return }

        if isScanningWatchedFolders {
            needsFollowUpWatcherScan = true
            return
        }

        isScanningWatchedFolders = true
        defer { isScanningWatchedFolders = false }

        repeat {
            needsFollowUpWatcherScan = false
            let roots = watchedFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
            _ = await libraryStore.scanWatchedFolders(roots)
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { return }
        } while !Task.isCancelled && lifecycleEpoch == expectedEpoch && needsFollowUpWatcherScan

        guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { return }
        let refreshedItems = await libraryStore.allItems()
        guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { return }
        items = refreshedItems
        let snapshot = await automationArbiter.syncAfterLibraryOrPlaylistMutation()
        guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { return }
        await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
    }

    func updateMetadata(
        for id: UUID,
        title: String,
        category: String,
        tags: [String],
        isExclusive: Bool,
        isLockscreenExclusive: Bool
    ) async -> Bool {
        let expectedEpoch = lifecycleEpoch
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            showToast(kind: .warning, message: "Title cannot be empty.")
            return false
        }

        let trimmedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCategory.isEmpty else {
            showToast(kind: .warning, message: "Category cannot be empty.")
            return false
        }

        do {
            _ = try await libraryStore.updateMetadata(
                id: id,
                title: trimmedTitle,
                category: trimmedCategory,
                tags: tags,
                isExclusive: isExclusive,
                isLockscreenExclusive: isLockscreenExclusive
            )
            guard lifecycleEpoch == expectedEpoch else { return false }
            let refreshedItems = await libraryStore.allItems()
            guard lifecycleEpoch == expectedEpoch else { return false }
            items = refreshedItems
            showToast(kind: .success, message: "Saved changes to \"\(trimmedTitle)\".")
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return false }
            await logger.log(.error, category: "AppViewModel", "Metadata update failed for \(id.uuidString): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return false }
            showToast(kind: .error, message: "Could not save metadata: \(error.localizedDescription)")
            return false
        }
    }

    func addCustomCategory(_ name: String) async -> Bool {
        let expectedEpoch = lifecycleEpoch
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast(kind: .warning, message: "Category name cannot be empty.")
            return false
        }

        let isDuplicate = allCategories.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
            || customCategories.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        guard !isDuplicate else {
            showToast(kind: .warning, message: "Category \"\(trimmed)\" already exists.")
            return false
        }

        do {
            try await libraryStore.addCustomCategory(trimmed)
            guard lifecycleEpoch == expectedEpoch else { return false }
            let refreshedCategories = await libraryStore.customCategories()
            guard lifecycleEpoch == expectedEpoch else { return false }
            customCategories = refreshedCategories
            showToast(kind: .success, message: "Added category \"\(trimmed)\".")
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return false }
            await logger.log(.error, category: "AppViewModel", "Failed to add custom category \(trimmed): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return false }
            showToast(kind: .error, message: "Could not add category: \(error.localizedDescription)")
            return false
        }
    }

    func deleteWallpaper(_ item: WallpaperItem) async {
        let expectedEpoch = lifecycleEpoch
        do {
            let wasActiveDesktop = activeAssignments.values.contains(item.id)
            let wasActiveLockScreen = activeLockScreenWallpaperID == item.id

            try await libraryStore.deleteItem(id: item.id)
            guard lifecycleEpoch == expectedEpoch else { return }

            if fullscreenItemID == item.id {
                fullscreenItemID = nil
            }

            _ = try? await stateStore.update { state in
                if state.globalDesktopWallpaperID == item.id {
                    state.globalDesktopWallpaperID = nil
                }
                state.perMonitorOverrides = state.perMonitorOverrides.filter { $0.value != item.id }
                state.recentsIDs.removeAll { $0 == item.id }
                if state.lockScreenWallpaperID == item.id {
                    state.lockScreenWallpaperID = nil
                }
            }
            guard lifecycleEpoch == expectedEpoch else { return }

            if wasActiveLockScreen {
                try? await lockScreenBridge.clearLockScreenOverride()
                guard lifecycleEpoch == expectedEpoch else { return }
            }
            if wasActiveDesktop || wasActiveLockScreen {
                await engine.reapplyAll()
                guard lifecycleEpoch == expectedEpoch else { return }
            }

            let snapshot = try? await automationArbiter.handleWallpaperDeleted(item.id)
            guard lifecycleEpoch == expectedEpoch else { return }
            await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }

            switch item.sourceKind {
            case .watchedFolder:
                showToast(
                    kind: .info,
                    message: "Removed \"\(item.title)\" from catalog. Your original file on disk was not deleted."
                )
            case .copiedImport, .starter:
                showToast(kind: .info, message: "Deleted \"\(item.title)\" from local library.")
            }
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to delete wallpaper \(item.id.uuidString): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not delete \"\(item.title)\": \(error.localizedDescription)")
        }
    }

    func openFullscreen(_ item: WallpaperItem) {
        fullscreenItemID = item.id
    }

    func closeFullscreen() {
        fullscreenItemID = nil
    }

    func openSearchOverlay() {
        isSearchOverlayPresented = true
    }

    func closeSearchOverlay() {
        isSearchOverlayPresented = false
        searchOverlayQuery = ""
    }

    func handleDeepLink(_ url: URL) async {
        guard isBootstrapped else {
            pendingDeepLinks.append(url)
            return
        }

        guard let action = DeepLinkParser.parse(url) else {
            showToast(kind: .warning, message: "Ignored unrecognized or invalid WallspaceLocal link.")
            return
        }

        switch action {
        case .openWallpaper(let id):
            guard let item = items.first(where: { $0.id == id }) else {
                showToast(kind: .warning, message: "Wallpaper from link was not found in your local library.")
                return
            }
            guard item.availability == .available else {
                showToast(kind: .warning, message: "\"\(item.title)\" is currently offline.")
                return
            }
            isSearchOverlayPresented = false
            openFullscreen(item)

        case .applyWallpaper(let id):
            guard let item = items.first(where: { $0.id == id }) else {
                showToast(kind: .warning, message: "Wallpaper from link was not found in your local library.")
                return
            }
            guard item.availability == .available else {
                showToast(kind: .warning, message: "\"\(item.title)\" is currently offline.")
                return
            }
            await apply(item)
        }
    }

    func resetExploreFilters() {
        exploreSearchQuery = ""
        exploreSelectedCategory = nil
        exploreMediaFilter = nil
        exploreOnlyExclusive = false
        exploreOnlyLockscreenExclusive = false
    }

    func reshuffleDiscover() {
        let previousIDs = discoverItems.map(\.id)
        discoverOrderSeed &+= 1
        if previousIDs.count > 1 {
            for _ in 0..<7 {
                if shuffledItems(availableItems, seed: discoverOrderSeed).map(\.id) != previousIDs {
                    break
                }
                discoverOrderSeed &+= 1
            }
        }
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        activeToast = nil
    }

    func thumbnailURL(for item: WallpaperItem, maxDimension: CGFloat = 640) async -> URL? {
        guard item.availability == .available else {
            return nil
        }
        return try? await thumbnailGenerator.thumbnailURL(for: item, maxDimension: maxDimension)
    }

    func shutdown() {
        teardownRuntime(clearPendingDeepLinks: true)
    }

    func shutdownAndWait() async {
        shutdown()
        await pendingArbiterStopTask?.value
        await pendingAutoPauseStopTask?.value
    }

    private func teardownRuntime(clearPendingDeepLinks: Bool) {
        lifecycleEpoch &+= 1
        isAutomationArbiterRunning = false
        folderScanTask?.cancel()
        folderScanTask = nil
        folderScanTaskID = nil
        toastDismissTask?.cancel()
        toastDismissTask = nil
        activeToast = nil
        fullscreenMonitor.stop()
        powerMonitor.stop()
        folderWatcher?.stop()
        folderWatcher = nil
        engine.setPaused(false, forDisplay: nil)
        for displayID in lastFullscreenPausedDisplays.union(engine.pausedDisplayIDs) {
            engine.setPaused(false, forDisplay: displayID)
        }
        lastFullscreenPausedDisplays.removeAll()
        engine.stopAll()
        isBootstrapped = false
        loadingState = .idle
        needsFollowUpWatcherScan = false
        if clearPendingDeepLinks {
            pendingDeepLinks.removeAll()
        }
        resetAutomationState()
        resetPR5State()

        let arbiter = automationArbiter
        let previousStopTask = pendingArbiterStopTask
        let stopID = UUID()
        pendingArbiterStopID = stopID
        pendingArbiterStopTask = Task { @MainActor [weak self] in
            await previousStopTask?.value
            await arbiter.stopAll()
            if self?.pendingArbiterStopID == stopID {
                self?.pendingArbiterStopTask = nil
                self?.pendingArbiterStopID = nil
            }
        }

        let coordinator = autoPauseCoordinator
        let previousAutoPauseStopTask = pendingAutoPauseStopTask
        let autoPauseStopID = UUID()
        pendingAutoPauseStopID = autoPauseStopID
        pendingAutoPauseStopTask = Task { @MainActor [weak self] in
            await previousAutoPauseStopTask?.value
            await coordinator.stop()
            if self?.pendingAutoPauseStopID == autoPauseStopID {
                self?.pendingAutoPauseStopTask = nil
                self?.pendingAutoPauseStopID = nil
            }
        }
    }

    func toggleUserPause() async {
        let expectedEpoch = lifecycleEpoch
        let snapshot = await autoPauseCoordinator.toggleUserPausedAll()
        guard lifecycleEpoch == expectedEpoch else { return }
        if autoPauseSnapshot != snapshot {
            autoPauseSnapshot = snapshot
            onMenuBarStateChanged?()
        }
    }

    func setUserPausedAll(_ paused: Bool) async {
        let expectedEpoch = lifecycleEpoch
        let snapshot = await autoPauseCoordinator.setUserPausedAll(paused)
        guard lifecycleEpoch == expectedEpoch else { return }
        if autoPauseSnapshot != snapshot {
            autoPauseSnapshot = snapshot
            onMenuBarStateChanged?()
        }
    }

    func updateAutoPauseSettings(_ settings: AutoPauseSettings) async {
        let expectedEpoch = lifecycleEpoch
        do {
            let updated = try await stateStore.update { state in
                state.autoPause = settings
            }
            guard lifecycleEpoch == expectedEpoch else { return }
            autoPauseSettings = updated.autoPause
            let snapshot = await autoPauseCoordinator.updateSettings(updated.autoPause)
            guard lifecycleEpoch == expectedEpoch else { return }
            autoPauseSnapshot = snapshot
            if enableSystemMonitors {
                fullscreenMonitor.setIncludeMaximized(updated.autoPause.pauseOnMaximizedWindow)
            }
            onMenuBarStateChanged?()
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to save Auto-Pause settings: \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not save Auto-Pause settings: \(error.localizedDescription)")
        }
    }

    func reapplyCurrentWallpaper() async {
        let expectedEpoch = lifecycleEpoch
        refreshDisplays()
        await engine.reapplyAll()
        guard lifecycleEpoch == expectedEpoch else { return }
        await syncFromStores(expectedEpoch: expectedEpoch)
        guard lifecycleEpoch == expectedEpoch else { return }
        showToast(kind: .info, message: "Reapplied active wallpapers.")
    }

    func stepMenuBarNext() async {
        let expectedEpoch = lifecycleEpoch
        guard let slot = primaryActivePlaylistSlot else {
            showToast(kind: .info, message: "No active playlist is currently running.")
            return
        }
        await stepNextPlaylist(slot: slot)
        guard lifecycleEpoch == expectedEpoch else { return }
    }

    func stepMenuBarPrevious() async {
        let expectedEpoch = lifecycleEpoch
        guard let slot = primaryActivePlaylistSlot else {
            showToast(kind: .info, message: "No active playlist is currently running.")
            return
        }
        await stepPreviousPlaylist(slot: slot)
        guard lifecycleEpoch == expectedEpoch else { return }
    }

    func toggleMenuBarShuffle() async {
        let expectedEpoch = lifecycleEpoch
        guard let playlist = primaryActivePlaylist else {
            showToast(kind: .info, message: "No active playlist is currently running.")
            return
        }
        let nextShuffle = !playlist.isShuffleEnabled
        await setPlaylistShuffleEnabled(nextShuffle, for: playlist.id)
        guard lifecycleEpoch == expectedEpoch else { return }
        if let updated = playlists.first(where: { $0.id == playlist.id }),
           updated.isShuffleEnabled == nextShuffle {
            let stateLabel = updated.isShuffleEnabled ? "enabled" : "disabled"
            showToast(kind: .info, message: "Shuffle \(stateLabel) for \"\(updated.name)\".")
        }
    }

    func clearPerMonitorOverride(for displayID: String) async {
        let expectedEpoch = lifecycleEpoch
        do {
            _ = try await stateStore.setPerMonitorOverride(displayID: displayID, wallpaperID: nil)
            guard lifecycleEpoch == expectedEpoch else { return }
            await engine.reapplyAll()
            guard lifecycleEpoch == expectedEpoch else { return }
            await syncFromStores(expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            let displayName = displays.first(where: { $0.displayID == displayID })?.localizedName
                ?? "Display \(displayID)"
            showToast(kind: .info, message: "Cleared pinned wallpaper for \(displayName).")
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to clear override for display \(displayID): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not clear display override: \(error.localizedDescription)")
        }
    }

    func setPreferOriginalQuality(_ enabled: Bool) async {
        let expectedEpoch = lifecycleEpoch
        guard let updated = await persistStateUpdate(
            expectedEpoch: expectedEpoch,
            errorContext: "Failed to update playback quality preference",
            errorToastPrefix: "Could not update playback quality preference",
            { $0.preferOriginalQuality = enabled }
        ) else { return }
        preferOriginalQuality = updated.preferOriginalQuality
        onMenuBarStateChanged?()
    }

    func setSyncStaticDesktopImage(_ enabled: Bool) async {
        let expectedEpoch = lifecycleEpoch
        guard let updated = await persistStateUpdate(
            expectedEpoch: expectedEpoch,
            errorContext: "Failed to update static wallpaper sync setting",
            errorToastPrefix: "Could not update desktop sync setting",
            { $0.syncStaticDesktopImage = enabled }
        ) else { return }
        syncStaticDesktopImage = updated.syncStaticDesktopImage
        if updated.syncStaticDesktopImage {
            await engine.reapplyAll()
            guard lifecycleEpoch == expectedEpoch else { return }
            await syncFromStores(expectedEpoch: expectedEpoch)
        } else {
            onMenuBarStateChanged?()
        }
    }

    func setShowMenuBarIcon(_ enabled: Bool) async {
        let expectedEpoch = lifecycleEpoch
        guard let updated = await persistStateUpdate(
            expectedEpoch: expectedEpoch,
            errorContext: "Failed to update menu bar icon preference",
            errorToastPrefix: "Could not update menu bar icon setting",
            { $0.showMenuBarIcon = enabled }
        ) else { return }
        showMenuBarIcon = updated.showMenuBarIcon
        onMenuBarStateChanged?()
    }

    func setKeepRunningInMenuBar(_ enabled: Bool) async {
        let expectedEpoch = lifecycleEpoch
        guard let updated = await persistStateUpdate(
            expectedEpoch: expectedEpoch,
            errorContext: "Failed to update background running preference",
            errorToastPrefix: "Could not update background running setting",
            { $0.keepRunningInMenuBar = enabled }
        ) else { return }
        keepRunningInMenuBar = updated.keepRunningInMenuBar
        onMenuBarStateChanged?()
    }

    func setCacheAutoClearIntervalDays(_ days: Int) async {
        let expectedEpoch = lifecycleEpoch
        let clampedDays = max(0, days)
        let currentTime = now()
        guard let updated = await persistStateUpdate(
            expectedEpoch: expectedEpoch,
            errorContext: "Failed to update cache auto-clear interval",
            errorToastPrefix: "Could not update cache schedule",
            { state in
                state.cacheAutoClearIntervalDays = clampedDays
                if clampedDays > 0 && state.lastCacheAutoClearAt == nil {
                    state.lastCacheAutoClearAt = currentTime
                }
            }
        ) else { return }
        cacheAutoClearIntervalDays = updated.cacheAutoClearIntervalDays
        lastCacheAutoClearAt = updated.lastCacheAutoClearAt
    }

    private func persistStateUpdate(
        expectedEpoch: UInt64,
        errorContext: String,
        errorToastPrefix: String,
        _ transform: @Sendable (inout AppStateDocument) -> Void
    ) async -> AppStateDocument? {
        do {
            let updated = try await stateStore.update(transform)
            guard lifecycleEpoch == expectedEpoch else { return nil }
            return updated
        } catch is CancellationError {
            return nil
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return nil }
            await logger.log(.error, category: "AppViewModel", "\(errorContext): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return nil }
            showToast(kind: .error, message: "\(errorToastPrefix): \(error.localizedDescription)")
            return nil
        }
    }

    func clearDiskCache() async {
        let expectedEpoch = lifecycleEpoch
        do {
            try cacheManager.clearCaches()
            let clearedAt = now()
            let updated = try await stateStore.update { state in
                state.lastCacheAutoClearAt = clearedAt
            }
            guard lifecycleEpoch == expectedEpoch else { return }
            lastCacheAutoClearAt = updated.lastCacheAutoClearAt
            await refreshSystemStats(expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(
                .info,
                category: "AppViewModel",
                "Cleared disk caches (Thumbnails, StaticFrames, PreparedLockScreen)."
            )
            guard lifecycleEpoch == expectedEpoch else { return }
            await refreshLogs(expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(
                kind: .success,
                message: "Cleared disk caches. Imported wallpapers and starters were preserved."
            )
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to clear disk caches: \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            await refreshLogs(expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not clear disk caches: \(error.localizedDescription)")
        }
    }

    func clearRAM() async {
        let expectedEpoch = lifecycleEpoch
        URLCache.shared.removeAllCachedResponses()
        await engine.reapplyAll()
        guard lifecycleEpoch == expectedEpoch else { return }
        await syncFromStores(expectedEpoch: expectedEpoch)
        guard lifecycleEpoch == expectedEpoch else { return }
        await refreshSystemStats(expectedEpoch: expectedEpoch)
        guard lifecycleEpoch == expectedEpoch else { return }
        await logger.log(
            .info,
            category: "AppViewModel",
            "Cleared in-memory URL caches and refreshed wallpaper playback surfaces."
        )
        guard lifecycleEpoch == expectedEpoch else { return }
        await refreshLogs(expectedEpoch: expectedEpoch)
        guard lifecycleEpoch == expectedEpoch else { return }
        showToast(kind: .info, message: "Cleared memory cache and refreshed active wallpapers.")
    }

    func regenerateStarterPack() async {
        guard !isRegeneratingStarters else { return }
        let expectedEpoch = lifecycleEpoch
        isRegeneratingStarters = true
        defer {
            if lifecycleEpoch == expectedEpoch {
                isRegeneratingStarters = false
            }
        }

        do {
            let regenerated = try await starterGenerator.ensureStartersExist(
                registerIn: libraryStore,
                forceRegenerate: true
            )
            guard lifecycleEpoch == expectedEpoch else { return }
            let refreshedItems = await libraryStore.allItems()
            guard lifecycleEpoch == expectedEpoch else { return }
            items = refreshedItems
            let snapshot = await automationArbiter.syncAfterLibraryOrPlaylistMutation()
            guard lifecycleEpoch == expectedEpoch else { return }
            await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            await refreshSystemStats(expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(
                .info,
                category: "AppViewModel",
                "Regenerated \(regenerated.count) starter wallpaper(s)."
            )
            guard lifecycleEpoch == expectedEpoch else { return }
            await refreshLogs(expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .success, message: "Regenerated \(regenerated.count) starter wallpapers.")
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to regenerate starter pack: \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            await refreshLogs(expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not regenerate starter pack: \(error.localizedDescription)")
        }
    }

    func refreshSystemStats() async {
        await refreshSystemStats(expectedEpoch: lifecycleEpoch)
    }

    private func refreshSystemStats(expectedEpoch: UInt64) async {
        let sampled = await statsMonitor.sampleNow()
        guard lifecycleEpoch == expectedEpoch else { return }
        systemStats = sampled
        onMenuBarStateChanged?()
    }

    func refreshLogs() async {
        await refreshLogs(expectedEpoch: lifecycleEpoch)
    }

    private func refreshLogs(expectedEpoch: UInt64) async {
        let loaded = await logger.readLogs()
        guard lifecycleEpoch == expectedEpoch else { return }
        logText = loaded
    }

    func clearLogs() async {
        let expectedEpoch = lifecycleEpoch
        do {
            try await logger.clearLogs()
            guard lifecycleEpoch == expectedEpoch else { return }
            logText = ""
            showToast(kind: .info, message: "Cleared application logs.")
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to clear logs: \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not clear logs: \(error.localizedDescription)")
        }
    }

    func refreshLoginItemStatus() {
        loginItemStatus = loginItemController.status()
        onMenuBarStateChanged?()
    }

    func setStartOnLogin(_ enabled: Bool) async {
        let expectedEpoch = lifecycleEpoch
        do {
            let updatedStatus = try loginItemController.setEnabled(enabled)
            guard lifecycleEpoch == expectedEpoch else { return }
            loginItemStatus = updatedStatus
            onMenuBarStateChanged?()

            switch updatedStatus {
            case .enabled:
                showToast(kind: .success, message: "WallspaceLocal will launch at login.")
            case .disabled:
                showToast(kind: .info, message: "Launch at Login disabled.")
            case .requiresApproval:
                showToast(
                    kind: .warning,
                    message: "Launch at Login requires approval in System Settings > General > Login Items."
                )
            case .unavailable(let reason):
                let message = reason.isEmpty ? "Launch at Login is unavailable." : reason
                showToast(kind: .warning, message: message)
            }
        } catch let loginError as LoginItemError {
            guard lifecycleEpoch == expectedEpoch else { return }
            loginItemStatus = loginItemController.status()
            onMenuBarStateChanged?()
            await logger.log(.warning, category: "AppViewModel", "Launch at Login update failed: \(loginError.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            await refreshLogs(expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            switch loginError {
            case .unavailable(let message):
                showToast(kind: .warning, message: message)
            case .registrationFailed(let message):
                showToast(kind: .error, message: message)
            }
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            loginItemStatus = loginItemController.status()
            onMenuBarStateChanged?()
            await logger.log(.error, category: "AppViewModel", "Launch at Login update failed: \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            await refreshLogs(expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not update Launch at Login: \(error.localizedDescription)")
        }
    }

    func createPlaylist(
        name: String,
        wallpaperIDs: [UUID] = [],
        rotationInterval: PlaylistRotationInterval = .thirtyMinutes,
        isShuffleEnabled: Bool = false
    ) async -> WallpaperPlaylist? {
        let expectedEpoch = lifecycleEpoch
        do {
            let playlist = try await playlistsStore.createPlaylist(
                name: name,
                wallpaperIDs: wallpaperIDs,
                rotationInterval: rotationInterval,
                isShuffleEnabled: isShuffleEnabled
            )
            guard lifecycleEpoch == expectedEpoch else { return nil }
            selectedPlaylistID = playlist.id
            let snapshot = await automationArbiter.syncAfterLibraryOrPlaylistMutation()
            guard lifecycleEpoch == expectedEpoch else { return nil }
            await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return nil }
            showToast(kind: .success, message: "Created playlist \"\(playlist.name)\".")
            return playlist
        } catch PlaylistsStoreError.emptyName {
            guard lifecycleEpoch == expectedEpoch else { return nil }
            showToast(kind: .warning, message: PlaylistsStoreError.emptyName.localizedDescription)
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return nil }
            await logger.log(.error, category: "AppViewModel", "Failed to create playlist: \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return nil }
            showToast(kind: .error, message: "Could not create playlist: \(error.localizedDescription)")
            return nil
        }
    }

    func renamePlaylist(id: UUID, name: String) async -> Bool {
        let expectedEpoch = lifecycleEpoch
        do {
            let updated = try await playlistsStore.renamePlaylist(id: id, name: name)
            guard lifecycleEpoch == expectedEpoch else { return false }
            let snapshot = await automationArbiter.syncAfterLibraryOrPlaylistMutation()
            guard lifecycleEpoch == expectedEpoch else { return false }
            await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return false }
            showToast(kind: .success, message: "Renamed playlist to \"\(updated.name)\".")
            return true
        } catch PlaylistsStoreError.emptyName {
            guard lifecycleEpoch == expectedEpoch else { return false }
            showToast(kind: .warning, message: PlaylistsStoreError.emptyName.localizedDescription)
            return false
        } catch is CancellationError {
            return false
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return false }
            await logger.log(.error, category: "AppViewModel", "Failed to rename playlist \(id.uuidString): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return false }
            showToast(kind: .error, message: "Could not rename playlist: \(error.localizedDescription)")
            return false
        }
    }

    func deletePlaylist(id: UUID) async -> Bool {
        let expectedEpoch = lifecycleEpoch
        let deletedName = playlists.first(where: { $0.id == id })?.name
        do {
            _ = try await playlistsStore.deletePlaylist(id: id)
            guard lifecycleEpoch == expectedEpoch else { return false }
            if selectedPlaylistID == id {
                selectedPlaylistID = nil
            }
            let snapshot = await automationArbiter.syncAfterLibraryOrPlaylistMutation()
            guard lifecycleEpoch == expectedEpoch else { return false }
            await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return false }
            let displayName = deletedName.map { "\"\($0)\"" } ?? "playlist"
            showToast(kind: .info, message: "Deleted \(displayName).")
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return false }
            await logger.log(.error, category: "AppViewModel", "Failed to delete playlist \(id.uuidString): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return false }
            showToast(kind: .error, message: "Could not delete playlist: \(error.localizedDescription)")
            return false
        }
    }

    func toggleWallpaper(_ wallpaperID: UUID, inPlaylist playlistID: UUID) async {
        await performPlaylistMutation(actionName: "update playlist") {
            guard let playlist = await playlistsStore.playlist(id: playlistID) else {
                throw PlaylistsStoreError.playlistNotFound(playlistID)
            }
            if playlist.wallpaperIDs.contains(wallpaperID) {
                _ = try await playlistsStore.removeWallpaper(wallpaperID, from: playlistID)
            } else {
                _ = try await playlistsStore.addWallpaper(wallpaperID, to: playlistID)
            }
        }
    }

    func addWallpapers(_ wallpaperIDs: [UUID], toPlaylist playlistID: UUID) async {
        guard !wallpaperIDs.isEmpty else { return }
        let expectedEpoch = lifecycleEpoch
        var addedCount = 0
        var playlistName = ""
        await performPlaylistMutation(actionName: "add wallpapers to playlist") {
            let beforeCount = await playlistsStore.playlist(id: playlistID)?.wallpaperIDs.count ?? 0
            let updated = try await playlistsStore.addWallpapers(wallpaperIDs, to: playlistID)
            addedCount = max(0, updated.wallpaperIDs.count - beforeCount)
            playlistName = updated.name
        }
        guard lifecycleEpoch == expectedEpoch else { return }
        if addedCount > 0 {
            let label = addedCount == 1 ? "1 wallpaper" : "\(addedCount) wallpapers"
            showToast(kind: .success, message: "Added \(label) to \"\(playlistName)\".")
        }
    }

    func removeWallpaper(_ wallpaperID: UUID, fromPlaylist playlistID: UUID) async {
        await performPlaylistMutation(actionName: "remove wallpaper from playlist") {
            _ = try await playlistsStore.removeWallpaper(wallpaperID, from: playlistID)
        }
    }

    func moveWallpaper(inPlaylist playlistID: UUID, fromIndex: Int, toIndex: Int) async {
        await performPlaylistMutation(actionName: "reorder playlist") {
            _ = try await playlistsStore.moveWallpaper(in: playlistID, fromIndex: fromIndex, toIndex: toIndex)
        }
    }

    func reorderWallpapers(inPlaylist playlistID: UUID, orderedIDs: [UUID]) async {
        await performPlaylistMutation(actionName: "reorder playlist") {
            _ = try await playlistsStore.reorderWallpapers(in: playlistID, orderedIDs: orderedIDs)
        }
    }

    func setPlaylistRotationInterval(_ interval: PlaylistRotationInterval, for playlistID: UUID) async {
        await performPlaylistMutation(actionName: "update rotation interval") {
            _ = try await playlistsStore.setRotationInterval(interval, for: playlistID)
        }
    }

    func setPlaylistShuffleEnabled(_ enabled: Bool, for playlistID: UUID) async {
        await performPlaylistMutation(actionName: "update shuffle mode") {
            _ = try await playlistsStore.setShuffleEnabled(enabled, for: playlistID)
        }
    }

    private func performPlaylistMutation(
        actionName: String,
        _ operation: () async throws -> Void
    ) async {
        let expectedEpoch = lifecycleEpoch
        do {
            try await operation()
            guard lifecycleEpoch == expectedEpoch else { return }
            let snapshot = await automationArbiter.syncAfterLibraryOrPlaylistMutation()
            guard lifecycleEpoch == expectedEpoch else { return }
            await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to \(actionName): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not \(actionName): \(error.localizedDescription)")
        }
    }

    func activatePlaylist(_ playlistID: UUID, for slot: PlaylistSlot) async {
        let expectedEpoch = lifecycleEpoch
        do {
            let snapshot = try await automationArbiter.activatePlaylist(playlistID, for: slot)
            guard lifecycleEpoch == expectedEpoch else { return }
            await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            let playlistName = playlists.first(where: { $0.id == playlistID })?.name ?? "Playlist"
            let runtime = snapshot.activeSlots[slot]
            if let runtime, runtime.playableCount == 0 {
                showToast(
                    kind: .warning,
                    message: "Activated \"\(playlistName)\" for \(slotLabel(for: slot)), but it currently has no available wallpapers."
                )
            } else {
                showToast(kind: .success, message: "Started \"\(playlistName)\" for \(slotLabel(for: slot)).")
            }
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to activate playlist \(playlistID.uuidString): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not start playlist: \(error.localizedDescription)")
        }
    }

    func stopPlaylistSlot(_ slot: PlaylistSlot) async {
        let expectedEpoch = lifecycleEpoch
        do {
            let snapshot = try await automationArbiter.stopPlaylistSlot(slot)
            guard lifecycleEpoch == expectedEpoch else { return }
            await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .info, message: "Stopped \(slotLabel(for: slot)) playlist.")
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(.error, category: "AppViewModel", "Failed to stop playlist slot \(slot.rawValue): \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(kind: .error, message: "Could not stop playlist: \(error.localizedDescription)")
        }
    }

    func stepNextPlaylist(slot: PlaylistSlot) async {
        let expectedEpoch = lifecycleEpoch
        let snapshot = await automationArbiter.stepNextPlaylist(slot: slot)
        guard lifecycleEpoch == expectedEpoch else { return }
        await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
    }

    func stepPreviousPlaylist(slot: PlaylistSlot) async {
        let expectedEpoch = lifecycleEpoch
        let snapshot = await automationArbiter.stepPreviousPlaylist(slot: slot)
        guard lifecycleEpoch == expectedEpoch else { return }
        await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
    }

    func resumeManualPlaylistPause(slot: PlaylistSlot) async {
        let expectedEpoch = lifecycleEpoch
        let snapshot = await automationArbiter.resumeManualPlaylistPause(slot: slot)
        guard lifecycleEpoch == expectedEpoch else { return }
        await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
        guard lifecycleEpoch == expectedEpoch else { return }
        guard let updatedSlot = snapshot.activeSlots[slot] else { return }

        if updatedSlot.isEffectivelyRotatingDesktop || updatedSlot.isEffectivelyRotatingLockScreen {
            showToast(kind: .info, message: "Resumed \(slotLabel(for: slot)) playlist rotation.")
            return
        }

        if updatedSlot.playableCount == 0 {
            showToast(
                kind: .info,
                message: "Cleared manual pause for \(slotLabel(for: slot)) playlist. No playable wallpapers are available."
            )
            return
        }

        let pausedBySchedule = isSlotFullyPausedByScheduler(slot: slot, runtime: updatedSlot)
        if updatedSlot.isPausedByAutoPause && pausedBySchedule {
            showToast(
                kind: .info,
                message: "Cleared manual pause for \(slotLabel(for: slot)) playlist. Rotation remains paused by an active schedule and Auto-Pause."
            )
        } else if updatedSlot.isPausedByAutoPause {
            showToast(
                kind: .info,
                message: "Cleared manual pause for \(slotLabel(for: slot)) playlist. Rotation remains paused by Auto-Pause."
            )
        } else if pausedBySchedule {
            showToast(
                kind: .info,
                message: "Cleared manual pause for \(slotLabel(for: slot)) playlist. Rotation remains paused while an active schedule controls \(schedulerHoldTargetLabel(for: slot))."
            )
        } else {
            showToast(
                kind: .info,
                message: "Cleared manual pause for \(slotLabel(for: slot)) playlist. Rotation remains paused."
            )
        }
    }

    @discardableResult
    func updateDayNightConfig(_ config: DayNightConfig) async -> Bool {
        let expectedEpoch = lifecycleEpoch
        let previousLightDark = lightDarkConfig
        do {
            let snapshot = try await automationArbiter.updateDayNightConfig(config)
            guard lifecycleEpoch == expectedEpoch else { return false }
            await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return false }

            if previousLightDark.isEnabled && snapshot.lightDarkConfig != previousLightDark {
                if !snapshot.lightDarkConfig.isEnabled {
                    showToast(
                        kind: .info,
                        message: "Updated Day/Night schedule. Light/Dark Switcher was turned off because it shared the same target."
                    )
                } else {
                    showToast(
                        kind: .info,
                        message: "Updated Day/Night schedule. Light/Dark Switcher target was adjusted to avoid overlap."
                    )
                }
            }
            return true
        } catch DayNightScheduleError.invalidStartMinutes {
            guard lifecycleEpoch == expectedEpoch else { return false }
            showToast(kind: .warning, message: "Day and Night start times must be different.")
            return false
        } catch is CancellationError {
            return false
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return false }
            await logger.log(.error, category: "AppViewModel", "Failed to update Day/Night schedule: \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return false }
            showToast(kind: .error, message: "Could not update Day/Night schedule: \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    func updateLightDarkConfig(_ config: LightDarkConfig) async -> Bool {
        let expectedEpoch = lifecycleEpoch
        let previousDayNight = dayNightConfig
        do {
            let snapshot = try await automationArbiter.updateLightDarkConfig(config)
            guard lifecycleEpoch == expectedEpoch else { return false }
            await syncFromStores(preloadedSnapshot: snapshot, expectedEpoch: expectedEpoch)
            guard lifecycleEpoch == expectedEpoch else { return false }

            if previousDayNight.isEnabled && snapshot.dayNightConfig != previousDayNight {
                if !snapshot.dayNightConfig.isEnabled {
                    showToast(
                        kind: .info,
                        message: "Updated Light/Dark Switcher. Day/Night schedule was turned off because it shared the same target."
                    )
                } else {
                    showToast(
                        kind: .info,
                        message: "Updated Light/Dark Switcher. Day/Night schedule target was adjusted to avoid overlap."
                    )
                }
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return false }
            await logger.log(.error, category: "AppViewModel", "Failed to update Light/Dark switcher: \(error.localizedDescription)")
            guard lifecycleEpoch == expectedEpoch else { return false }
            showToast(kind: .error, message: "Could not update Light/Dark switcher: \(error.localizedDescription)")
            return false
        }
    }

    func assignWallpaperToDayNight(_ item: WallpaperItem, phase: DayNightPhase) async {
        let expectedEpoch = lifecycleEpoch
        var nextConfig = await stateStore.currentState().dayNight
        guard lifecycleEpoch == expectedEpoch else { return }
        switch phase {
        case .day:
            nextConfig.dayWallpaperID = item.id
        case .night:
            nextConfig.nightWallpaperID = item.id
        }
        let previousLightDark = lightDarkConfig
        guard await updateDayNightConfig(nextConfig), lifecycleEpoch == expectedEpoch else {
            return
        }
        let phaseLabel = phase == .day ? "Day" : "Night"
        let exclusionSuffix = (previousLightDark.isEnabled && lightDarkConfig != previousLightDark)
            ? " Light/Dark Switcher was adjusted to avoid overlap."
            : ""
        showToast(kind: .success, message: "Set \"\(item.title)\" as \(phaseLabel) wallpaper.\(exclusionSuffix)")
    }

    func assignWallpaperToLightDark(_ item: WallpaperItem, mode: SystemAppearanceMode) async {
        let expectedEpoch = lifecycleEpoch
        var nextConfig = await stateStore.currentState().lightDark
        guard lifecycleEpoch == expectedEpoch else { return }
        switch mode {
        case .light:
            nextConfig.lightWallpaperID = item.id
        case .dark:
            nextConfig.darkWallpaperID = item.id
        }
        let previousDayNight = dayNightConfig
        guard await updateLightDarkConfig(nextConfig), lifecycleEpoch == expectedEpoch else {
            return
        }
        let modeLabel = mode == .light ? "Light Mode" : "Dark Mode"
        let exclusionSuffix = (previousDayNight.isEnabled && dayNightConfig != previousDayNight)
            ? " Day/Night schedule was adjusted to avoid overlap."
            : ""
        showToast(kind: .success, message: "Set \"\(item.title)\" as \(modeLabel) wallpaper.\(exclusionSuffix)")
    }

    fileprivate func handleAutomatedDesktopApply(_ item: WallpaperItem, expectedEpoch: UInt64) async {
        guard lifecycleEpoch == expectedEpoch, !Task.isCancelled else { return }
        do {
            try await engine.applyToUnifiedDisplays(item)
            guard lifecycleEpoch == expectedEpoch, !Task.isCancelled else { return }
            try await collections.recordApply(wallpaperID: item.id, library: libraryStore)
            guard lifecycleEpoch == expectedEpoch, !Task.isCancelled else { return }
            await syncFromStores(expectedEpoch: expectedEpoch)
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(
                .warning,
                category: "AppViewModel",
                "Automated desktop apply failed for \(item.id.uuidString): \(error.localizedDescription)"
            )
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(
                kind: .warning,
                message: "Could not apply scheduled wallpaper \"\(item.title)\": \(error.localizedDescription)"
            )
        }
    }

    fileprivate func handleAutomatedLockScreenApply(_ item: WallpaperItem, expectedEpoch: UInt64) async {
        guard lifecycleEpoch == expectedEpoch, !Task.isCancelled else { return }
        do {
            _ = try await lockScreenBridge.applyLockScreen(wallpaper: item)
            guard lifecycleEpoch == expectedEpoch, !Task.isCancelled else { return }
            try await collections.recordApply(wallpaperID: item.id, library: libraryStore)
            guard lifecycleEpoch == expectedEpoch, !Task.isCancelled else { return }
            await syncFromStores(expectedEpoch: expectedEpoch)
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleEpoch == expectedEpoch else { return }
            await logger.log(
                .warning,
                category: "AppViewModel",
                "Automated Lock Screen apply failed for \(item.id.uuidString): \(error.localizedDescription)"
            )
            guard lifecycleEpoch == expectedEpoch else { return }
            showToast(
                kind: .warning,
                message: "Could not apply scheduled Lock Screen wallpaper \"\(item.title)\": \(error.localizedDescription)"
            )
        }
    }

    fileprivate func handleAutomationStatusSnapshot(_ snapshot: AutomationStatusSnapshot, expectedEpoch: UInt64) {
        guard lifecycleEpoch == expectedEpoch else { return }
        applyAutomationSnapshot(snapshot)
        if isBootstrapped {
            onMenuBarStateChanged?()
        }
    }

    fileprivate func handleAutoPauseState(_ snapshot: AutoPauseStateSnapshot, expectedEpoch: UInt64) async {
        guard lifecycleEpoch == expectedEpoch else { return }

        engine.setPaused(snapshot.isEffectivelyPausedAll, forDisplay: nil)
        let allTrackedDisplays = lastFullscreenPausedDisplays.union(snapshot.fullscreenAutoPausedDisplays)
        for displayID in allTrackedDisplays {
            engine.setPaused(snapshot.fullscreenAutoPausedDisplays.contains(displayID), forDisplay: displayID)
        }
        lastFullscreenPausedDisplays = snapshot.fullscreenAutoPausedDisplays

        autoPauseSettings = snapshot.settings
        autoPauseSnapshot = snapshot

        if isAutomationArbiterRunning {
            let arbiterSnapshot = await automationArbiter.setAutoPausePausedPlaylists(snapshot.shouldPausePlaylists)
            guard lifecycleEpoch == expectedEpoch else { return }
            activePlaylistSlots = arbiterSnapshot.activeSlots
        }
        onMenuBarStateChanged?()
    }

    private func applyStateDocument(_ state: AppStateDocument) {
        watchedFolders = state.watchedFolders
        recentsIDs = state.recentsIDs
        playbackSpeed = state.playbackSpeed
        perMonitorOverrides = state.perMonitorOverrides
        autoPauseSettings = state.autoPause
        preferOriginalQuality = state.preferOriginalQuality
        syncStaticDesktopImage = state.syncStaticDesktopImage
        showMenuBarIcon = state.showMenuBarIcon
        keepRunningInMenuBar = state.keepRunningInMenuBar
        cacheAutoClearIntervalDays = state.cacheAutoClearIntervalDays
        lastCacheAutoClearAt = state.lastCacheAutoClearAt
        dayNightConfig = state.dayNight
        lightDarkConfig = state.lightDark
    }

    private func resetPR5State() {
        autoPauseSettings = .default
        autoPauseSnapshot = AutoPauseCoordinator.evaluateSnapshot(
            settings: .default,
            userPausedAll: false,
            powerStatus: .acDesktop,
            rawFullscreenDisplays: []
        )
        perMonitorOverrides = [:]
        isRegeneratingStarters = false
    }

    private func applyAutomationSnapshot(_ snapshot: AutomationStatusSnapshot) {
        dayNightConfig = snapshot.dayNightConfig
        lightDarkConfig = snapshot.lightDarkConfig
        currentDayNightPhase = snapshot.currentDayNightPhase
        currentSystemAppearance = snapshot.currentSystemAppearance
        activePlaylistSlots = snapshot.activeSlots
        activeCombinedPlaylistID = snapshot.activeSlots[.combined]?.playlistID
        activeDesktopOnlyPlaylistID = snapshot.activeSlots[.desktopOnly]?.playlistID
        activeLockScreenOnlyPlaylistID = snapshot.activeSlots[.lockScreenOnly]?.playlistID
        desktopClaimedByScheduler = snapshot.desktopClaimedByScheduler
        lockScreenClaimedByScheduler = snapshot.lockScreenClaimedByScheduler
    }

    private func resetAutomationState() {
        playlists = []
        selectedPlaylistID = nil
        activeCombinedPlaylistID = nil
        activeDesktopOnlyPlaylistID = nil
        activeLockScreenOnlyPlaylistID = nil
        activePlaylistSlots = [:]
        dayNightConfig = .default
        lightDarkConfig = .default
        currentDayNightPhase = nil
        currentSystemAppearance = .dark
        desktopClaimedByScheduler = nil
        lockScreenClaimedByScheduler = nil
        activeAssignments = [:]
        activeLockScreenWallpaperID = nil
    }

    private func slotLabel(for slot: PlaylistSlot) -> String {
        switch slot {
        case .combined: "Combined"
        case .desktopOnly: "Desktop-only"
        case .lockScreenOnly: "Lock Screen-only"
        }
    }

    private func isSlotFullyPausedByScheduler(
        slot: PlaylistSlot,
        runtime: PlaylistSlotRuntimeState
    ) -> Bool {
        switch slot {
        case .combined:
            return runtime.isDesktopPausedByScheduler && runtime.isLockScreenPausedByScheduler
        case .desktopOnly:
            return runtime.isDesktopPausedByScheduler
        case .lockScreenOnly:
            return runtime.isLockScreenPausedByScheduler
        }
    }

    private func schedulerHoldTargetLabel(for slot: PlaylistSlot) -> String {
        switch slot {
        case .combined: "Desktop and Lock Screen"
        case .desktopOnly: "Desktop"
        case .lockScreenOnly: "Lock Screen"
        }
    }

    private func syncFromStores(
        preloadedSnapshot: AutomationStatusSnapshot? = nil,
        expectedEpoch: UInt64? = nil
    ) async {
        let targetEpoch = expectedEpoch ?? lifecycleEpoch
        guard lifecycleEpoch == targetEpoch else { return }

        let loadedItems = await libraryStore.allItems()
        let loadedCustomCategories = await libraryStore.customCategories()
        let state = await stateStore.currentState()
        let playlistsDoc = await playlistsStore.currentDocument()
        let lockScreenID = await lockScreenBridge.activeLockScreenWallpaperID()
        let snapshot: AutomationStatusSnapshot
        if let preloadedSnapshot {
            snapshot = preloadedSnapshot
        } else {
            snapshot = await automationArbiter.statusSnapshot()
        }
        guard lifecycleEpoch == targetEpoch else { return }

        items = loadedItems
        customCategories = loadedCustomCategories
        applyStateDocument(state)
        activeAssignments = engine.activeAssignments
        activeLockScreenWallpaperID = lockScreenID

        playlists = playlistsDoc.playlists
        if let selectedPlaylistID, !playlists.contains(where: { $0.id == selectedPlaylistID }) {
            self.selectedPlaylistID = playlists.first?.id
        } else if selectedPlaylistID == nil {
            self.selectedPlaylistID = playlists.first?.id
        }

        applyAutomationSnapshot(snapshot)
        if activeCombinedPlaylistID == nil && playlistsDoc.activeCombinedPlaylistID != nil {
            activeCombinedPlaylistID = playlistsDoc.activeCombinedPlaylistID
        }
        if activeDesktopOnlyPlaylistID == nil && playlistsDoc.activeDesktopOnlyPlaylistID != nil {
            activeDesktopOnlyPlaylistID = playlistsDoc.activeDesktopOnlyPlaylistID
        }
        if activeLockScreenOnlyPlaylistID == nil && playlistsDoc.activeLockScreenOnlyPlaylistID != nil {
            activeLockScreenOnlyPlaylistID = playlistsDoc.activeLockScreenOnlyPlaylistID
        }
        onMenuBarStateChanged?()
    }

    private func updateFolderWatcher() {
        guard enableFolderWatcher else { return }
        let folderURLs = watchedFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
        guard !folderURLs.isEmpty else {
            folderWatcher?.stop()
            folderWatcher = nil
            return
        }

        if folderWatcher == nil {
            folderWatcher = FolderWatcher { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.folderWatcher != nil else { return }
                    if self.folderScanTask != nil || self.isScanningWatchedFolders {
                        self.needsFollowUpWatcherScan = true
                        return
                    }
                    let scanID = UUID()
                    self.folderScanTaskID = scanID
                    self.folderScanTask = Task { @MainActor [weak self] in
                        defer {
                            if self?.folderScanTaskID == scanID {
                                self?.folderScanTask = nil
                                self?.folderScanTaskID = nil
                            }
                        }
                        await self?.rescanWatchedFolders()
                    }
                }
            }
        }
        folderWatcher?.watch(folders: folderURLs)
    }

    private func showToast(kind: AppToast.Kind, message: String) {
        toastDismissTask?.cancel()
        let toast = AppToast(kind: kind, message: message)
        activeToast = toast
        toastDismissTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.activeToast?.id == toast.id else { return }
            self.activeToast = nil
        }
    }

    private func matchesSearch(_ item: WallpaperItem, query: String) -> Bool {
        item.title.localizedCaseInsensitiveContains(query)
            || item.category.localizedCaseInsensitiveContains(query)
            || item.tags.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private func sortItems(_ input: [WallpaperItem], by sort: SortOption) -> [WallpaperItem] {
        input.sorted { lhs, rhs in
            switch sort {
            case .mostApplied:
                if lhs.applyCount != rhs.applyCount {
                    return lhs.applyCount > rhs.applyCount
                }
                return compareRecencyThenName(lhs, rhs)
            case .mostLiked:
                if lhs.likesCount != rhs.likesCount {
                    return lhs.likesCount > rhs.likesCount
                }
                return compareRecencyThenName(lhs, rhs)
            case .recentlyAdded:
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return compareNameThenID(lhs, rhs)
            case .nameAscending:
                let comparison = lhs.title.localizedStandardCompare(rhs.title)
                if comparison != .orderedSame {
                    return comparison == .orderedAscending
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }

    private func compareRecencyThenName(_ lhs: WallpaperItem, _ rhs: WallpaperItem) -> Bool {
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt > rhs.createdAt
        }
        return compareNameThenID(lhs, rhs)
    }

    private func compareNameThenID(_ lhs: WallpaperItem, _ rhs: WallpaperItem) -> Bool {
        let comparison = lhs.title.localizedStandardCompare(rhs.title)
        if comparison != .orderedSame {
            return comparison == .orderedAscending
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private func shuffledItems(_ input: [WallpaperItem], seed: UInt64) -> [WallpaperItem] {
        var canonical = input.sorted { $0.id.uuidString < $1.id.uuidString }
        guard canonical.count > 1 else { return canonical }
        var rng = SplitMix64Generator(seed: seed)
        canonical.shuffle(using: &rng)
        return canonical
    }

    private func summarizeFileNames(_ names: [String]) -> String {
        let preview = names.prefix(3).joined(separator: ", ")
        if names.count > 3 {
            return "\(preview), and \(names.count - 3) more"
        }
        return preview
    }
}
