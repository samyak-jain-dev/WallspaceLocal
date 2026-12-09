import Foundation
import WallspaceCore

private final class EngineTaskTracker: @unchecked Sendable {
    private enum TaskSlot {
        case pending
        case running(Task<Void, Never>)
        case cancelled
    }

    private let lock = NSLock()
    private var slots: [UUID: TaskSlot] = [:]
    private var isObserving = false

    func markObserving(_ observing: Bool) {
        lock.lock()
        isObserving = observing
        lock.unlock()
    }

    func consumeObservingIfActive() -> Bool {
        lock.lock()
        let active = isObserving
        isObserving = false
        lock.unlock()
        return active
    }

    func reserve(id: UUID) {
        lock.lock()
        slots[id] = .pending
        lock.unlock()
    }

    func attach(_ task: Task<Void, Never>, id: UUID) {
        var shouldCancel = false
        lock.lock()
        switch slots[id] {
        case .pending:
            slots[id] = .running(task)
        case .cancelled:
            slots.removeValue(forKey: id)
            shouldCancel = true
        case .running, nil:
            break
        }
        lock.unlock()

        if shouldCancel {
            task.cancel()
        }
    }

    func finish(id: UUID) {
        lock.lock()
        slots.removeValue(forKey: id)
        lock.unlock()
    }

    func cancelAll() {
        var activeTasks: [Task<Void, Never>] = []
        lock.lock()
        for (id, slot) in slots {
            switch slot {
            case .pending:
                slots[id] = .cancelled
            case .running(let task):
                slots.removeValue(forKey: id)
                activeTasks.append(task)
            case .cancelled:
                break
            }
        }
        lock.unlock()

        for task in activeTasks {
            task.cancel()
        }
    }
}

@MainActor
public final class DesktopWallpaperEngine {
    public typealias SurfaceFactory = @MainActor (DisplayDescriptor) -> any WallpaperSurfaceControlling

    public private(set) var activeAssignments: [String: UUID] = [:]
    public private(set) var currentPlaybackSpeed: PlaybackSpeed = .normal
    public private(set) var isGlobalPaused: Bool = false
    public private(set) var pausedDisplayIDs: Set<String> = []
    public var onWarning: (@Sendable (String) -> Void)?

    private let stateStore: AppStateStore
    private let library: LocalLibraryStore
    private let thumbnailGenerator: any StaticFrameProviding
    private let staticApplier: StaticWallpaperApplier
    private let lockScreenBridge: any LockScreenWallpaperControlling
    private let screenProvider: any ScreenProviding
    private let monitorObserver: any MonitorObserving
    private let surfaceFactory: SurfaceFactory
    private let logger: AppLogger?
    private let taskTracker = EngineTaskTracker()

    private var surfaces: [String: any WallpaperSurfaceControlling] = [:]
    private var displayGeneration: [String: UInt64] = [:]
    private var engineEpoch: UInt64 = 0
    private var isMonitoringActive = false

    private var isExecutingOperation = false
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        stateStore: AppStateStore,
        library: LocalLibraryStore,
        thumbnailGenerator: ThumbnailGenerator,
        staticApplier: StaticWallpaperApplier,
        lockScreenBridge: any LockScreenWallpaperControlling,
        screenProvider: any ScreenProviding = SystemScreenProvider(),
        monitorObserver: any MonitorObserving = MonitorObserver(),
        surfaceFactory: @escaping SurfaceFactory = { DesktopWallpaperWindow(display: $0) },
        logger: AppLogger? = nil
    ) {
        self.stateStore = stateStore
        self.library = library
        self.thumbnailGenerator = thumbnailGenerator
        self.staticApplier = staticApplier
        self.lockScreenBridge = lockScreenBridge
        self.screenProvider = screenProvider
        self.monitorObserver = monitorObserver
        self.surfaceFactory = surfaceFactory
        self.logger = logger
    }

    init(
        stateStore: AppStateStore,
        library: LocalLibraryStore,
        staticFrameProvider: any StaticFrameProviding,
        staticApplier: StaticWallpaperApplier,
        lockScreenBridge: any LockScreenWallpaperControlling,
        screenProvider: any ScreenProviding = SystemScreenProvider(),
        monitorObserver: any MonitorObserving = MonitorObserver(),
        surfaceFactory: @escaping SurfaceFactory = { DesktopWallpaperWindow(display: $0) },
        logger: AppLogger? = nil
    ) {
        self.stateStore = stateStore
        self.library = library
        self.thumbnailGenerator = staticFrameProvider
        self.staticApplier = staticApplier
        self.lockScreenBridge = lockScreenBridge
        self.screenProvider = screenProvider
        self.monitorObserver = monitorObserver
        self.surfaceFactory = surfaceFactory
        self.logger = logger
    }

    deinit {
        taskTracker.cancelAll()
        if taskTracker.consumeObservingIfActive() {
            monitorObserver.stop()
        }
    }

    public func isDisplayEffectivelyPaused(_ displayID: String) -> Bool {
        isGlobalPaused || pausedDisplayIDs.contains(displayID)
    }

    public func startAndRestore() async {
        guard !Task.isCancelled else { return }
        startMonitoring()
        let expectedEpoch = engineEpoch
        await withOperationLock {
            guard !Task.isCancelled, engineEpoch == expectedEpoch else { return }
            await restoreConnectedDisplaysLocked(
                reapplyExistingSurfaces: true,
                onlyMissingSurfaces: false,
                expectedEpoch: expectedEpoch
            )
        }
    }

    public func applyToAllDisplays(_ item: WallpaperItem) async throws {
        try StaticWallpaperApplier.validateAvailableRegularFile(for: item)

        let expectedEpoch = engineEpoch
        try await withThrowingOperationLock {
            try Task.checkCancellation()
            guard engineEpoch == expectedEpoch else { return }
            try StaticWallpaperApplier.validateAvailableRegularFile(for: item)

            let fallbackURL = try await resolveFallbackURL(for: item)
            try Task.checkCancellation()
            guard engineEpoch == expectedEpoch else { return }

            let displays = deduplicatedDisplays()
            let connectedIDs = Set(displays.map(\.displayID))
            guard let updatedState = try await renderAndPersistDisplaysLocked(
                item,
                targetDisplays: displays,
                connectedIDs: connectedIDs,
                fallbackURL: fallbackURL,
                expectedEpoch: expectedEpoch,
                persistState: {
                    try await stateStore.update { state in
                        state.perMonitorOverrides.removeAll()
                        state.globalDesktopWallpaperID = item.id
                    }
                }
            ), engineEpoch == expectedEpoch else {
                return
            }

            try Task.checkCancellation()

            if updatedState.syncStaticDesktopImage,
               !(await lockScreenBridge.shouldSuppressDesktopStaticSync()) {
                try Task.checkCancellation()
                guard engineEpoch == expectedEpoch else { return }
                try await syncStaticImage(for: item, displayID: nil)
            }
        }
    }

    public func applyToUnifiedDisplays(_ item: WallpaperItem) async throws {
        try StaticWallpaperApplier.validateAvailableRegularFile(for: item)

        let expectedEpoch = engineEpoch
        try await withThrowingOperationLock {
            try Task.checkCancellation()
            guard engineEpoch == expectedEpoch else { return }
            try StaticWallpaperApplier.validateAvailableRegularFile(for: item)

            let fallbackURL = try await resolveFallbackURL(for: item)
            try Task.checkCancellation()
            guard engineEpoch == expectedEpoch else { return }

            let state = await stateStore.currentState()
            let items = await library.allItems()
            try Task.checkCancellation()
            guard engineEpoch == expectedEpoch else { return }

            let itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let displays = deduplicatedDisplays()
            let connectedIDs = Set(displays.map(\.displayID))

            var unpinnedDisplays: [DisplayDescriptor] = []
            var offlineOverrides: [(displayID: String, overrideID: UUID)] = []
            for display in displays {
                if let overrideID = state.perMonitorOverrides[display.displayID] {
                    if let overrideItem = itemsByID[overrideID], isItemPlayable(overrideItem) {
                        continue
                    }
                    offlineOverrides.append((display.displayID, overrideID))
                }
                unpinnedDisplays.append(display)
            }

            for entry in offlineOverrides {
                await logger?.log(
                    .warning,
                    category: "DesktopWallpaperEngine",
                    "Per-monitor override \(entry.overrideID.uuidString) for display \(entry.displayID) is offline or missing; applying unified wallpaper."
                )
            }

            try Task.checkCancellation()
            guard engineEpoch == expectedEpoch else { return }

            guard let updatedState = try await renderAndPersistDisplaysLocked(
                item,
                targetDisplays: unpinnedDisplays,
                connectedIDs: connectedIDs,
                fallbackURL: fallbackURL,
                expectedEpoch: expectedEpoch,
                persistState: {
                    try await stateStore.setGlobalDesktopWallpaper(item.id)
                }
            ), engineEpoch == expectedEpoch else {
                return
            }

            try Task.checkCancellation()

            if updatedState.syncStaticDesktopImage,
               !(await lockScreenBridge.shouldSuppressDesktopStaticSync()) {
                try Task.checkCancellation()
                guard engineEpoch == expectedEpoch else { return }
                if unpinnedDisplays.count == displays.count && updatedState.perMonitorOverrides.isEmpty {
                    try await syncStaticImage(for: item, displayID: nil)
                } else {
                    for display in unpinnedDisplays {
                        try Task.checkCancellation()
                        guard engineEpoch == expectedEpoch else { return }
                        try await syncStaticImage(for: item, displayID: display.displayID)
                    }
                }
            }
        }
    }

    public func apply(_ item: WallpaperItem, toDisplay displayID: String) async throws {
        try StaticWallpaperApplier.validateAvailableRegularFile(for: item)
        guard deduplicatedDisplays().contains(where: { $0.displayID == displayID }) else {
            throw WallpaperEngineError.displayNotFound(displayID)
        }

        let expectedEpoch = engineEpoch
        try await withThrowingOperationLock {
            try Task.checkCancellation()
            guard engineEpoch == expectedEpoch else { return }
            try StaticWallpaperApplier.validateAvailableRegularFile(for: item)
            guard let targetDisplay = deduplicatedDisplays().first(where: { $0.displayID == displayID }) else {
                throw WallpaperEngineError.displayNotFound(displayID)
            }

            let fallbackURL = try await resolveFallbackURL(for: item)
            try Task.checkCancellation()
            guard engineEpoch == expectedEpoch else { return }

            try renderItem(
                item,
                on: targetDisplay,
                fallbackURL: fallbackURL,
                expectedEpoch: expectedEpoch
            )

            let updatedState: AppStateDocument
            do {
                try Task.checkCancellation()
                guard engineEpoch == expectedEpoch else { return }
                updatedState = try await stateStore.setPerMonitorOverride(
                    displayID: displayID,
                    wallpaperID: item.id
                )
            } catch {
                await rollbackModifiedDisplaysLocked([displayID], expectedEpoch: expectedEpoch)
                throw error
            }

            guard engineEpoch == expectedEpoch else { return }
            try Task.checkCancellation()

            if updatedState.syncStaticDesktopImage,
               !(await lockScreenBridge.shouldSuppressDesktopStaticSync()) {
                try Task.checkCancellation()
                guard engineEpoch == expectedEpoch else { return }
                try await syncStaticImage(for: item, displayID: displayID)
            }
        }
    }

    public func setPlaybackSpeed(_ speed: PlaybackSpeed) async throws {
        let expectedEpoch = engineEpoch
        try await withThrowingOperationLock {
            try Task.checkCancellation()
            guard engineEpoch == expectedEpoch else { return }
            _ = try await stateStore.setPlaybackSpeed(speed)
            try Task.checkCancellation()
            guard engineEpoch == expectedEpoch else { return }

            currentPlaybackSpeed = speed
            for surface in surfaces.values {
                surface.setPlaybackRate(speed.rate)
            }
        }
    }

    public func setPaused(_ paused: Bool, forDisplay displayID: String? = nil) {
        if let displayID {
            if paused {
                pausedDisplayIDs.insert(displayID)
            } else {
                pausedDisplayIDs.remove(displayID)
            }
            if let surface = surfaces[displayID] {
                surface.setPaused(isDisplayEffectivelyPaused(displayID))
            }
            return
        }

        isGlobalPaused = paused
        for (id, surface) in surfaces {
            surface.setPaused(isDisplayEffectivelyPaused(id))
        }
    }

    public func reconcileDisplays() async {
        let expectedEpoch = engineEpoch
        await withOperationLock {
            guard !Task.isCancelled, engineEpoch == expectedEpoch else { return }
            await restoreConnectedDisplaysLocked(
                reapplyExistingSurfaces: false,
                onlyMissingSurfaces: true,
                expectedEpoch: expectedEpoch
            )
        }
    }

    public func reapplyAll() async {
        let expectedEpoch = engineEpoch
        await withOperationLock {
            guard !Task.isCancelled, engineEpoch == expectedEpoch else { return }
            await restoreConnectedDisplaysLocked(
                reapplyExistingSurfaces: true,
                onlyMissingSurfaces: false,
                expectedEpoch: expectedEpoch
            )
        }
    }

    public func stopAll() {
        isMonitoringActive = false
        engineEpoch &+= 1
        taskTracker.cancelAll()
        taskTracker.markObserving(false)
        monitorObserver.stop()

        let knownDisplayIDs = Set(displayGeneration.keys).union(surfaces.keys)
        for displayID in knownDisplayIDs {
            displayGeneration[displayID] = (displayGeneration[displayID] ?? 0) &+ 1
        }

        for surface in surfaces.values {
            surface.clearAndClose()
        }
        surfaces.removeAll()
        activeAssignments.removeAll()
    }

    private func startMonitoring() {
        taskTracker.cancelAll()
        if taskTracker.consumeObservingIfActive() {
            monitorObserver.stop()
        }

        isMonitoringActive = true
        let expectedEpoch = engineEpoch
        taskTracker.markObserving(true)

        monitorObserver.start { [weak self, taskTracker] event in
            let taskID = UUID()
            taskTracker.reserve(id: taskID)
            let task = Task { @MainActor [weak self] in
                defer { taskTracker.finish(id: taskID) }
                guard let self else { return }
                await self.handleMonitorEvent(event, expectedEpoch: expectedEpoch)
            }
            taskTracker.attach(task, id: taskID)
        }
    }

    private func handleMonitorEvent(_ event: MonitorEvent, expectedEpoch: UInt64) async {
        guard !Task.isCancelled, isMonitoringActive, engineEpoch == expectedEpoch else {
            return
        }

        switch event {
        case .screensChanged:
            await withOperationLock {
                guard !Task.isCancelled, isMonitoringActive, engineEpoch == expectedEpoch else {
                    return
                }
                await restoreConnectedDisplaysLocked(
                    reapplyExistingSurfaces: false,
                    onlyMissingSurfaces: true,
                    expectedEpoch: expectedEpoch
                )
            }

        case .activeSpaceChanged, .systemDidWake:
            await withOperationLock {
                guard !Task.isCancelled, isMonitoringActive, engineEpoch == expectedEpoch else {
                    return
                }
                for (displayID, surface) in surfaces {
                    surface.ensureDesktopOrder()
                    surface.setPlaybackRate(currentPlaybackSpeed.rate)
                    surface.setPaused(isDisplayEffectivelyPaused(displayID))
                }
            }
        }
    }

    private func restoreConnectedDisplaysLocked(
        reapplyExistingSurfaces: Bool,
        onlyMissingSurfaces: Bool,
        expectedEpoch: UInt64
    ) async {
        let state = await stateStore.currentState()
        let items = await library.allItems()
        guard !Task.isCancelled, engineEpoch == expectedEpoch else {
            return
        }

        currentPlaybackSpeed = state.playbackSpeed

        let displays = deduplicatedDisplays()
        let connectedIDs = Set(displays.map(\.displayID))
        teardownDisconnectedSurfaces(connectedIDs: connectedIDs)

        let itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var fallbackCache: [UUID: URL?] = [:]
        var appliedByDisplay: [(display: DisplayDescriptor, item: WallpaperItem, usedOverride: Bool)] = []

        for display in displays {
            guard !Task.isCancelled, engineEpoch == expectedEpoch else {
                return
            }

            if let existingSurface = surfaces[display.displayID], onlyMissingSurfaces {
                existingSurface.updateFrame(display.frame)
                existingSurface.ensureDesktopOrder()
                continue
            }

            if let applied = await restoreDisplayLocked(
                display,
                state: state,
                itemsByID: itemsByID,
                fallbackCache: &fallbackCache,
                expectedEpoch: expectedEpoch
            ) {
                appliedByDisplay.append(applied)
            }
        }

        guard !Task.isCancelled, engineEpoch == expectedEpoch else {
            return
        }

        if reapplyExistingSurfaces {
            for display in displays {
                surfaces[display.displayID]?.ensureDesktopOrder()
            }
        }

        guard !appliedByDisplay.isEmpty,
              state.syncStaticDesktopImage,
              !Task.isCancelled,
              engineEpoch == expectedEpoch else {
            return
        }

        let suppressSync = await lockScreenBridge.shouldSuppressDesktopStaticSync()
        guard !suppressSync, !Task.isCancelled, engineEpoch == expectedEpoch else {
            return
        }

        let allSameGlobal = !onlyMissingSurfaces
            && appliedByDisplay.count == displays.count
            && appliedByDisplay.allSatisfy { !$0.usedOverride && $0.item.id == state.globalDesktopWallpaperID }
            && state.perMonitorOverrides.isEmpty

        if allSameGlobal, let globalItem = appliedByDisplay.first?.item {
            await syncStaticImageBestEffort(for: globalItem, displayID: nil)
        } else {
            for entry in appliedByDisplay {
                guard !Task.isCancelled, engineEpoch == expectedEpoch else { return }
                await syncStaticImageBestEffort(for: entry.item, displayID: entry.display.displayID)
            }
        }
    }

    private func resolveCandidateItems(
        for displayID: String,
        state: AppStateDocument,
        itemsByID: [UUID: WallpaperItem]
    ) async -> [(item: WallpaperItem, usedOverride: Bool)] {
        var candidates: [(item: WallpaperItem, usedOverride: Bool)] = []

        if let overrideID = state.perMonitorOverrides[displayID] {
            if let overrideItem = itemsByID[overrideID], isItemPlayable(overrideItem) {
                candidates.append((overrideItem, true))
            } else {
                await logger?.log(
                    .warning,
                    category: "DesktopWallpaperEngine",
                    "Per-monitor override \(overrideID.uuidString) for display \(displayID) is offline or missing; falling back to global wallpaper."
                )
            }
        }

        if let globalID = state.globalDesktopWallpaperID {
            if let globalItem = itemsByID[globalID], isItemPlayable(globalItem) {
                if candidates.first?.item.id != globalItem.id {
                    candidates.append((globalItem, false))
                }
            } else {
                await logger?.log(
                    .warning,
                    category: "DesktopWallpaperEngine",
                    "Global desktop wallpaper \(globalID.uuidString) for display \(displayID) is offline or missing."
                )
            }
        }

        return candidates
    }

    private func renderAndPersistDisplaysLocked(
        _ item: WallpaperItem,
        targetDisplays: [DisplayDescriptor],
        connectedIDs: Set<String>,
        fallbackURL: URL?,
        expectedEpoch: UInt64,
        persistState: @MainActor () async throws -> AppStateDocument
    ) async throws -> AppStateDocument? {
        var modifiedDisplays: [String] = []
        do {
            for display in targetDisplays {
                try Task.checkCancellation()
                guard engineEpoch == expectedEpoch else {
                    await rollbackModifiedDisplaysLocked(modifiedDisplays, expectedEpoch: expectedEpoch)
                    return nil
                }
                try renderItem(
                    item,
                    on: display,
                    fallbackURL: fallbackURL,
                    expectedEpoch: expectedEpoch
                )
                modifiedDisplays.append(display.displayID)
            }

            try Task.checkCancellation()
            guard engineEpoch == expectedEpoch else {
                await rollbackModifiedDisplaysLocked(modifiedDisplays, expectedEpoch: expectedEpoch)
                return nil
            }

            let updatedState = try await persistState()
            guard engineEpoch == expectedEpoch else { return nil }
            teardownDisconnectedSurfaces(connectedIDs: connectedIDs)
            return updatedState
        } catch {
            await rollbackModifiedDisplaysLocked(modifiedDisplays, expectedEpoch: expectedEpoch)
            throw error
        }
    }

    private func restoreDisplayLocked(
        _ display: DisplayDescriptor,
        state: AppStateDocument,
        itemsByID: [UUID: WallpaperItem],
        fallbackCache: inout [UUID: URL?],
        expectedEpoch: UInt64
    ) async -> (display: DisplayDescriptor, item: WallpaperItem, usedOverride: Bool)? {
        let candidates = await resolveCandidateItems(
            for: display.displayID,
            state: state,
            itemsByID: itemsByID
        )
        guard !Task.isCancelled, engineEpoch == expectedEpoch else {
            return nil
        }

        for candidate in candidates {
            let fallbackURL: URL?
            if let cached = fallbackCache[candidate.item.id] {
                fallbackURL = cached
            } else {
                do {
                    let resolved = try await resolveFallbackURL(for: candidate.item)
                    fallbackCache[candidate.item.id] = resolved
                    fallbackURL = resolved
                } catch is CancellationError {
                    return nil
                } catch {
                    fallbackCache[candidate.item.id] = nil
                    fallbackURL = nil
                }
            }

            guard !Task.isCancelled, engineEpoch == expectedEpoch else {
                return nil
            }

            do {
                try renderItem(
                    candidate.item,
                    on: display,
                    fallbackURL: fallbackURL,
                    expectedEpoch: expectedEpoch
                )
                return (display, candidate.item, candidate.usedOverride)
            } catch {
                await logger?.log(
                    .warning,
                    category: "DesktopWallpaperEngine",
                    "Failed to render wallpaper \(candidate.item.id.uuidString) on display \(display.displayID): \(error.localizedDescription)"
                )
            }
        }

        teardownSurface(forDisplayID: display.displayID)
        return nil
    }

    // Run inside an uncancelled Task so caller cancellation still restores pre-existing surfaces cleanly.
    private func rollbackModifiedDisplaysLocked(_ displayIDs: [String], expectedEpoch: UInt64) async {
        guard !displayIDs.isEmpty, engineEpoch == expectedEpoch else { return }

        await Task { @MainActor [self] in
            guard engineEpoch == expectedEpoch else { return }
            let state = await stateStore.currentState()
            let items = await library.allItems()
            guard engineEpoch == expectedEpoch else { return }

            let displaysByID = Dictionary(
                deduplicatedDisplays().map { ($0.displayID, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var fallbackCache: [UUID: URL?] = [:]

            for displayID in displayIDs {
                guard engineEpoch == expectedEpoch else { return }
                guard let display = displaysByID[displayID] else {
                    teardownSurface(forDisplayID: displayID)
                    continue
                }
                _ = await restoreDisplayLocked(
                    display,
                    state: state,
                    itemsByID: itemsByID,
                    fallbackCache: &fallbackCache,
                    expectedEpoch: expectedEpoch
                )
            }
        }.value
    }

    private func renderItem(
        _ item: WallpaperItem,
        on display: DisplayDescriptor,
        fallbackURL: URL?,
        expectedEpoch: UInt64
    ) throws {
        if let existing = surfaces[display.displayID] {
            existing.updateFrame(display.frame)
            try render(
                item,
                on: existing,
                fallbackURL: fallbackURL,
                expectedEpoch: expectedEpoch
            )
            return
        }

        let created = surfaceFactory(display)
        do {
            try render(
                item,
                on: created,
                fallbackURL: fallbackURL,
                expectedEpoch: expectedEpoch
            )
            surfaces[display.displayID] = created
        } catch {
            created.clearAndClose()
            throw error
        }
    }

    private func render(
        _ item: WallpaperItem,
        on surface: any WallpaperSurfaceControlling,
        fallbackURL: URL?,
        expectedEpoch: UInt64
    ) throws {
        let displayID = surface.displayID
        let rate = currentPlaybackSpeed.rate
        let paused = isDisplayEffectivelyPaused(displayID)

        switch item.mediaKind {
        case .image:
            let imageURL = URL(fileURLWithPath: item.filePath)
            try surface.displayStaticImage(url: imageURL)
            displayGeneration[displayID] = (displayGeneration[displayID] ?? 0) &+ 1
            activeAssignments[displayID] = item.id
            surface.setPlaybackRate(rate)
            surface.setPaused(paused)

        case .video:
            let generation = (displayGeneration[displayID] ?? 0) &+ 1
            displayGeneration[displayID] = generation
            activeAssignments[displayID] = item.id
            let videoURL = URL(fileURLWithPath: item.filePath)
            surface.displayVideo(
                url: videoURL,
                playbackRate: rate,
                paused: paused,
                fallbackImageURL: fallbackURL,
                onPlaybackFailure: { [weak self, taskTracker] reason in
                    let taskID = UUID()
                    taskTracker.reserve(id: taskID)
                    let task = Task { @MainActor [weak self] in
                        defer { taskTracker.finish(id: taskID) }
                        guard let self else { return }
                        await self.handlePlaybackFailure(
                            displayID: displayID,
                            expectedGeneration: generation,
                            expectedEpoch: expectedEpoch,
                            item: item,
                            fallbackURL: fallbackURL,
                            reason: reason
                        )
                    }
                    taskTracker.attach(task, id: taskID)
                }
            )
        }
    }

    private func handlePlaybackFailure(
        displayID: String,
        expectedGeneration: UInt64,
        expectedEpoch: UInt64,
        item: WallpaperItem,
        fallbackURL: URL?,
        reason: String
    ) async {
        guard !Task.isCancelled,
              engineEpoch == expectedEpoch,
              displayGeneration[displayID] == expectedGeneration else {
            return
        }

        await withOperationLock {
            guard !Task.isCancelled,
                  engineEpoch == expectedEpoch,
                  displayGeneration[displayID] == expectedGeneration,
                  let surface = surfaces[displayID] else {
                return
            }

            let warningMessage = "Playback failed on display \(displayID) for '\(item.title)': \(reason)"
            var hasStaticFallback = false

            if case .staticImage = surface.currentContent {
                hasStaticFallback = true
            } else {
                var resolvedURL = fallbackURL
                if resolvedURL == nil {
                    resolvedURL = try? await staticApplier.resolveStaticImageURL(for: item)
                }
                guard !Task.isCancelled,
                      engineEpoch == expectedEpoch,
                      displayGeneration[displayID] == expectedGeneration else {
                    return
                }

                if let resolvedURL {
                    do {
                        try surface.displayStaticImage(url: resolvedURL)
                        hasStaticFallback = true
                    } catch {
                        await logger?.log(
                            .warning,
                            category: "DesktopWallpaperEngine",
                            "Failed to render static fallback for display \(displayID): \(error.localizedDescription)"
                        )
                    }
                }
            }

            guard engineEpoch == expectedEpoch,
                  displayGeneration[displayID] == expectedGeneration else {
                return
            }

            if !hasStaticFallback {
                surface.clearAndClose()
                surfaces.removeValue(forKey: displayID)
                activeAssignments.removeValue(forKey: displayID)
            }

            // Defer generation invalidation until after error logging and onWarning for expectedGeneration.
            defer {
                if !hasStaticFallback,
                   engineEpoch == expectedEpoch,
                   displayGeneration[displayID] == expectedGeneration {
                    displayGeneration[displayID] = expectedGeneration &+ 1
                }
            }

            guard !Task.isCancelled else {
                return
            }

            if hasStaticFallback {
                let state = await stateStore.currentState()
                guard !Task.isCancelled,
                      engineEpoch == expectedEpoch,
                      displayGeneration[displayID] == expectedGeneration else {
                    return
                }

                if state.syncStaticDesktopImage,
                   !(await lockScreenBridge.shouldSuppressDesktopStaticSync()) {
                    guard !Task.isCancelled,
                          engineEpoch == expectedEpoch,
                          displayGeneration[displayID] == expectedGeneration else {
                        return
                    }
                    await syncStaticImageBestEffort(for: item, displayID: displayID)
                }
            }

            guard !Task.isCancelled,
                  engineEpoch == expectedEpoch,
                  displayGeneration[displayID] == expectedGeneration else {
                return
            }

            await logger?.log(.error, category: "DesktopWallpaperEngine", warningMessage)

            guard !Task.isCancelled,
                  engineEpoch == expectedEpoch,
                  displayGeneration[displayID] == expectedGeneration else {
                return
            }

            onWarning?(warningMessage)
        }
    }

    private func resolveFallbackURL(for item: WallpaperItem) async throws -> URL? {
        guard item.mediaKind == .video else { return nil }
        do {
            return try await thumbnailGenerator.staticFrameURL(for: item)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            await logger?.log(
                .warning,
                category: "DesktopWallpaperEngine",
                "Could not extract fallback static frame for \(item.id.uuidString): \(error.localizedDescription)"
            )
            return nil
        }
    }

    private func syncStaticImage(for item: WallpaperItem, displayID: String?) async throws {
        do {
            _ = try await staticApplier.applyDesktopStaticImage(for: item, displayID: displayID)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            await logger?.log(
                .warning,
                category: "DesktopWallpaperEngine",
                "Static desktop image sync failed for \(item.id.uuidString): \(error.localizedDescription)"
            )
        }
    }

    private func syncStaticImageBestEffort(for item: WallpaperItem, displayID: String?) async {
        do {
            try await syncStaticImage(for: item, displayID: displayID)
        } catch is CancellationError {
            return
        } catch {
            return
        }
    }

    private func teardownDisconnectedSurfaces(connectedIDs: Set<String>) {
        let disconnectedIDs = surfaces.keys.filter { !connectedIDs.contains($0) }
        for displayID in disconnectedIDs {
            teardownSurface(forDisplayID: displayID)
        }
    }

    private func teardownSurface(forDisplayID displayID: String) {
        displayGeneration[displayID] = (displayGeneration[displayID] ?? 0) &+ 1
        if let surface = surfaces.removeValue(forKey: displayID) {
            surface.clearAndClose()
        }
        activeAssignments.removeValue(forKey: displayID)
    }

    private func deduplicatedDisplays() -> [DisplayDescriptor] {
        var seen = Set<String>()
        var result: [DisplayDescriptor] = []
        for display in screenProvider.currentDisplays() {
            if seen.insert(display.displayID).inserted {
                result.append(display)
            }
        }
        return result
    }

    private func isItemPlayable(_ item: WallpaperItem) -> Bool {
        do {
            try StaticWallpaperApplier.validateAvailableRegularFile(for: item)
            return true
        } catch {
            return false
        }
    }

    private func withOperationLock(_ body: () async -> Void) async {
        await acquireOperationLock()
        defer { releaseOperationLock() }
        await body()
    }

    private func withThrowingOperationLock(_ body: () async throws -> Void) async throws {
        await acquireOperationLock()
        defer { releaseOperationLock() }
        try await body()
    }

    private func acquireOperationLock() async {
        if isExecutingOperation {
            await withCheckedContinuation { continuation in
                operationWaiters.append(continuation)
            }
        }
        isExecutingOperation = true
    }

    private func releaseOperationLock() {
        if !operationWaiters.isEmpty {
            let next = operationWaiters.removeFirst()
            next.resume()
        } else {
            isExecutingOperation = false
        }
    }
}
