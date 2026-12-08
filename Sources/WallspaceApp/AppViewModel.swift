import CoreGraphics
import Foundation
import Observation
import WallspaceCore
import WallspaceEngine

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
    @ObservationIgnored private let enableFolderWatcher: Bool

    @ObservationIgnored private var folderWatcher: FolderWatcher?
    @ObservationIgnored private var pendingDeepLinks: [URL] = []
    @ObservationIgnored private var isBootstrapping = false
    @ObservationIgnored private var isScanningWatchedFolders = false
    @ObservationIgnored private var needsFollowUpWatcherScan = false
    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored private var folderScanTask: Task<Void, Never>?
    @ObservationIgnored private var folderScanTaskID: UUID?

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
        enableFolderWatcher: Bool = true
    ) {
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
        self.enableFolderWatcher = enableFolderWatcher

        self.engine.onWarning = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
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

    func bootstrap() async {
        guard !isBootstrapping else { return }
        if isBootstrapped && loadingState == .ready {
            return
        }

        isBootstrapping = true
        defer { isBootstrapping = false }

        loadingState = .loading("Preparing local wallpaper library...")
        do {
            try paths.ensureDirectoriesExist()
            let loadedState = await stateStore.load()
            let loadedLibrary = await libraryStore.load()

            customCategories = loadedLibrary.customCategories
            watchedFolders = loadedState.watchedFolders
            recentsIDs = loadedState.recentsIDs
            playbackSpeed = loadedState.playbackSpeed

            loadingState = .loading("Generating starter wallpapers...")
            _ = try await starterGenerator.ensureStartersExist(registerIn: libraryStore)

            if !loadedState.watchedFolders.isEmpty {
                loadingState = .loading("Scanning watched folders...")
                let roots = loadedState.watchedFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
                _ = await libraryStore.scanWatchedFolders(roots)
            }

            refreshDisplays()
            loadingState = .loading("Starting desktop wallpaper engine...")
            await engine.startAndRestore()

            updateFolderWatcher()
            await syncFromStores()

            isBootstrapped = true
            loadingState = .ready

            let queuedLinks = pendingDeepLinks
            pendingDeepLinks.removeAll()
            for url in queuedLinks {
                await handleDeepLink(url)
            }
        } catch is CancellationError {
            loadingState = .idle
        } catch {
            await logger.log(.error, category: "AppViewModel", "Bootstrap failed: \(error.localizedDescription)")
            loadingState = .failed(error.localizedDescription)
            showToast(kind: .error, message: "Failed to initialize library: \(error.localizedDescription)")
        }
    }

    func refreshDisplays() {
        displays = screenProvider.currentDisplays()
    }

    func apply(_ item: WallpaperItem, target: ApplyTarget? = nil) async {
        let effectiveTarget = target ?? selectedApplyTarget
        do {
            guard item.availability == .available else {
                throw WallpaperEngineError.wallpaperOffline(item.id)
            }

            switch effectiveTarget {
            case .allDisplays:
                try await engine.applyToAllDisplays(item)
                try await collections.recordApply(wallpaperID: item.id, library: libraryStore)
                showToast(kind: .success, message: "Applied \"\(item.title)\" to all displays.")

            case .display(let displayID):
                try await engine.apply(item, toDisplay: displayID)
                try await collections.recordApply(wallpaperID: item.id, library: libraryStore)
                let displayName = displays.first(where: { $0.displayID == displayID })?.localizedName
                    ?? "Display \(displayID)"
                showToast(kind: .success, message: "Applied \"\(item.title)\" to \(displayName).")

            case .lockScreen:
                _ = try await lockScreenBridge.applyLockScreen(wallpaper: item)
                try await collections.recordApply(wallpaperID: item.id, library: libraryStore)
                showToast(kind: .success, message: "Applied \"\(item.title)\" to Lock Screen.")
            }

            refreshDisplays()
            await syncFromStores()
        } catch is CancellationError {
            return
        } catch {
            refreshDisplays()
            await logger.log(.error, category: "AppViewModel", "Apply failed for \(item.id.uuidString): \(error.localizedDescription)")
            showToast(kind: .error, message: "Could not apply \"\(item.title)\": \(error.localizedDescription)")
        }
    }

    func clearLockScreenOverride() async {
        do {
            try await lockScreenBridge.clearLockScreenOverride()
            await engine.reapplyAll()
            await syncFromStores()
            showToast(kind: .info, message: "Cleared Lock Screen wallpaper override.")
        } catch is CancellationError {
            return
        } catch {
            await logger.log(.error, category: "AppViewModel", "Failed to clear lock screen override: \(error.localizedDescription)")
            showToast(kind: .error, message: "Could not clear Lock Screen override: \(error.localizedDescription)")
        }
    }

    func setPlaybackSpeed(_ speed: PlaybackSpeed) async {
        do {
            try await engine.setPlaybackSpeed(speed)
            playbackSpeed = speed
            showToast(kind: .info, message: "Playback speed set to \(speed.label).")
        } catch is CancellationError {
            return
        } catch {
            await logger.log(.error, category: "AppViewModel", "Failed to set playback speed: \(error.localizedDescription)")
            showToast(kind: .error, message: "Could not change playback speed: \(error.localizedDescription)")
        }
    }

    func toggleLike(_ item: WallpaperItem) async {
        do {
            _ = try await collections.toggleLike(wallpaperID: item.id, library: libraryStore)
            items = await libraryStore.allItems()
        } catch is CancellationError {
            return
        } catch {
            await logger.log(.error, category: "AppViewModel", "Toggle like failed for \(item.id.uuidString): \(error.localizedDescription)")
            showToast(kind: .error, message: "Could not update favorite status: \(error.localizedDescription)")
        }
    }

    func presentToast(kind: AppToast.Kind, message: String) {
        showToast(kind: kind, message: message)
    }

    func importFiles(_ urls: [URL], unreadableDropCount: Int = 0) async {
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

        items = await libraryStore.allItems()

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
                watchedFolders = updated.watchedFolders
                updateFolderWatcher()
            }

            await rescanWatchedFolders()

            let folderName = URL(fileURLWithPath: canonical).lastPathComponent
            if alreadyWatched {
                showToast(kind: .info, message: "Rescanned watched folder \"\(folderName)\".")
            } else {
                showToast(kind: .success, message: "Watching folder \"\(folderName)\".")
            }
        } catch is CancellationError {
            return
        } catch {
            await logger.log(.error, category: "AppViewModel", "Failed to add watched folder \(canonical): \(error.localizedDescription)")
            showToast(kind: .error, message: "Could not watch folder: \(error.localizedDescription)")
        }
    }

    func removeWatchedFolder(_ path: String) async {
        let canonical = MediaFileSupport.canonicalPath(for: URL(fileURLWithPath: path))
        do {
            let updated = try await stateStore.update { state in
                state.watchedFolders.removeAll {
                    $0 == path || MediaFileSupport.canonicalPath(for: URL(fileURLWithPath: $0)) == canonical
                }
            }
            watchedFolders = updated.watchedFolders
            updateFolderWatcher()
            await rescanWatchedFolders()
            showToast(kind: .info, message: "Removed watched folder.")
        } catch is CancellationError {
            return
        } catch {
            await logger.log(.error, category: "AppViewModel", "Failed to remove watched folder \(canonical): \(error.localizedDescription)")
            showToast(kind: .error, message: "Could not remove watched folder: \(error.localizedDescription)")
        }
    }

    func rescanWatchedFolders() async {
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
            guard !Task.isCancelled else { break }
        } while !Task.isCancelled && needsFollowUpWatcherScan

        guard !Task.isCancelled else { return }
        let refreshedItems = await libraryStore.allItems()
        guard !Task.isCancelled else { return }
        items = refreshedItems
    }

    func updateMetadata(
        for id: UUID,
        title: String,
        category: String,
        tags: [String],
        isExclusive: Bool,
        isLockscreenExclusive: Bool
    ) async -> Bool {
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
            items = await libraryStore.allItems()
            showToast(kind: .success, message: "Saved changes to \"\(trimmedTitle)\".")
            return true
        } catch is CancellationError {
            return false
        } catch {
            await logger.log(.error, category: "AppViewModel", "Metadata update failed for \(id.uuidString): \(error.localizedDescription)")
            showToast(kind: .error, message: "Could not save metadata: \(error.localizedDescription)")
            return false
        }
    }

    func addCustomCategory(_ name: String) async -> Bool {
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
            customCategories = await libraryStore.customCategories()
            showToast(kind: .success, message: "Added category \"\(trimmed)\".")
            return true
        } catch is CancellationError {
            return false
        } catch {
            await logger.log(.error, category: "AppViewModel", "Failed to add custom category \(trimmed): \(error.localizedDescription)")
            showToast(kind: .error, message: "Could not add category: \(error.localizedDescription)")
            return false
        }
    }

    func deleteWallpaper(_ item: WallpaperItem) async {
        do {
            let wasActiveDesktop = activeAssignments.values.contains(item.id)
            let wasActiveLockScreen = activeLockScreenWallpaperID == item.id

            try await libraryStore.deleteItem(id: item.id)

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

            if wasActiveLockScreen {
                try? await lockScreenBridge.clearLockScreenOverride()
            }
            if wasActiveDesktop || wasActiveLockScreen {
                await engine.reapplyAll()
            }

            await syncFromStores()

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
            await logger.log(.error, category: "AppViewModel", "Failed to delete wallpaper \(item.id.uuidString): \(error.localizedDescription)")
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
        folderScanTask?.cancel()
        folderScanTask = nil
        folderScanTaskID = nil
        toastDismissTask?.cancel()
        toastDismissTask = nil
        folderWatcher?.stop()
        folderWatcher = nil
        engine.stopAll()
        isBootstrapped = false
        loadingState = .idle
        needsFollowUpWatcherScan = false
        pendingDeepLinks.removeAll()
    }

    private func syncFromStores() async {
        items = await libraryStore.allItems()
        customCategories = await libraryStore.customCategories()
        let state = await stateStore.currentState()
        watchedFolders = state.watchedFolders
        recentsIDs = state.recentsIDs
        playbackSpeed = state.playbackSpeed
        activeAssignments = engine.activeAssignments
        activeLockScreenWallpaperID = await lockScreenBridge.activeLockScreenWallpaperID()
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
