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
    @ObservationIgnored private let enableFolderWatcher: Bool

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
        enableFolderWatcher: Bool = true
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
        self.enableFolderWatcher = enableFolderWatcher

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
            enableFolderWatcher: true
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
        guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else {
            return
        }

        loadingState = .loading("Preparing local wallpaper library...")
        do {
            try paths.ensureDirectoriesExist()
            let loadedState = await stateStore.load()
            let loadedLibrary = await libraryStore.load()
            let loadedPlaylists = await playlistsStore.load()
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { return }

            customCategories = loadedLibrary.customCategories
            watchedFolders = loadedState.watchedFolders
            recentsIDs = loadedState.recentsIDs
            playbackSpeed = loadedState.playbackSpeed
            playlists = loadedPlaylists.playlists
            selectedPlaylistID = loadedPlaylists.playlists.first?.id
            activeCombinedPlaylistID = loadedPlaylists.activeCombinedPlaylistID
            activeDesktopOnlyPlaylistID = loadedPlaylists.activeDesktopOnlyPlaylistID
            activeLockScreenOnlyPlaylistID = loadedPlaylists.activeLockScreenOnlyPlaylistID
            dayNightConfig = loadedState.dayNight
            lightDarkConfig = loadedState.lightDark

            loadingState = .loading("Generating starter wallpapers...")
            _ = try await starterGenerator.ensureStartersExist(registerIn: libraryStore)
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { return }

            if !loadedState.watchedFolders.isEmpty {
                loadingState = .loading("Scanning watched folders...")
                let roots = loadedState.watchedFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
                _ = await libraryStore.scanWatchedFolders(roots)
                guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { return }
            }

            refreshDisplays()
            loadingState = .loading("Starting desktop wallpaper engine...")
            await engine.startAndRestore()
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { return }

            let bridge = AutomationBridge(viewModel: self, expectedEpoch: expectedEpoch)
            await automationArbiter.start(applyHandler: bridge)
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { return }

            updateFolderWatcher()
            await syncFromStores(expectedEpoch: expectedEpoch)
            guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { return }

            isBootstrapped = true
            loadingState = .ready

            let queuedLinks = pendingDeepLinks
            pendingDeepLinks.removeAll()
            for url in queuedLinks {
                guard !Task.isCancelled, lifecycleEpoch == expectedEpoch else { break }
                await handleDeepLink(url)
            }
        } catch is CancellationError {
            if lifecycleEpoch == expectedEpoch {
                loadingState = .idle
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
        lifecycleEpoch &+= 1
        folderScanTask?.cancel()
        folderScanTask = nil
        folderScanTaskID = nil
        toastDismissTask?.cancel()
        toastDismissTask = nil
        activeToast = nil
        folderWatcher?.stop()
        folderWatcher = nil
        engine.stopAll()
        isBootstrapped = false
        loadingState = .idle
        needsFollowUpWatcherScan = false
        pendingDeepLinks.removeAll()
        resetAutomationState()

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
    }

    func shutdownAndWait() async {
        shutdown()
        await pendingArbiterStopTask?.value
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
        watchedFolders = state.watchedFolders
        recentsIDs = state.recentsIDs
        playbackSpeed = state.playbackSpeed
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
