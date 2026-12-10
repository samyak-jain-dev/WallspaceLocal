import Foundation

public enum AutomationSchedulerSource: String, Sendable, Codable, Equatable {
    case dayNight
    case lightDark
}

public struct AutomationStatusSnapshot: Sendable, Equatable {
    public let dayNightConfig: DayNightConfig
    public let lightDarkConfig: LightDarkConfig
    public let currentDayNightPhase: DayNightPhase?
    public let currentSystemAppearance: SystemAppearanceMode
    public let activeSlots: [PlaylistSlot: PlaylistSlotRuntimeState]
    public let desktopClaimedByScheduler: AutomationSchedulerSource?
    public let lockScreenClaimedByScheduler: AutomationSchedulerSource?
    public let isPausedByAutoPause: Bool

    public init(
        dayNightConfig: DayNightConfig,
        lightDarkConfig: LightDarkConfig,
        currentDayNightPhase: DayNightPhase?,
        currentSystemAppearance: SystemAppearanceMode,
        activeSlots: [PlaylistSlot: PlaylistSlotRuntimeState],
        desktopClaimedByScheduler: AutomationSchedulerSource?,
        lockScreenClaimedByScheduler: AutomationSchedulerSource?,
        isPausedByAutoPause: Bool
    ) {
        self.dayNightConfig = dayNightConfig
        self.lightDarkConfig = lightDarkConfig
        self.currentDayNightPhase = currentDayNightPhase
        self.currentSystemAppearance = currentSystemAppearance
        self.activeSlots = activeSlots
        self.desktopClaimedByScheduler = desktopClaimedByScheduler
        self.lockScreenClaimedByScheduler = lockScreenClaimedByScheduler
        self.isPausedByAutoPause = isPausedByAutoPause
    }
}

public protocol AutomationApplyHandling: Sendable {
    func applyAutomatedDesktop(_ item: WallpaperItem) async
    func applyAutomatedLockScreen(_ item: WallpaperItem) async
    func automationStatusDidChange(_ snapshot: AutomationStatusSnapshot) async
}

public actor AutomationArbiter {
    private let stateStore: AppStateStore
    private let playlistsStore: PlaylistsStore
    private let libraryStore: LocalLibraryStore
    private let playlistController: PlaylistPlaybackController
    private let dayNightScheduler: DayNightScheduler
    private let lightDarkController: LightDarkController
    private let logger: AppLogger?

    private var applyHandler: (any AutomationApplyHandling)?
    private var latestState: AppStateDocument = .default
    private var hasLoadedState = false
    private var isPausedByAutoPause = false
    private var arbiterEpoch: UInt64 = 0
    private var transitionDepth = 0

    private var isExecutingOperation = false
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        stateStore: AppStateStore,
        playlistsStore: PlaylistsStore,
        libraryStore: LocalLibraryStore,
        playlistController: PlaylistPlaybackController,
        dayNightScheduler: DayNightScheduler,
        lightDarkController: LightDarkController,
        logger: AppLogger? = nil
    ) {
        self.stateStore = stateStore
        self.playlistsStore = playlistsStore
        self.libraryStore = libraryStore
        self.playlistController = playlistController
        self.dayNightScheduler = dayNightScheduler
        self.lightDarkController = lightDarkController
        self.logger = logger
    }

    public func start(
        applyHandler: any AutomationApplyHandling,
        initialPausedByAutoPause: Bool = false
    ) async {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        arbiterEpoch &+= 1
        let expectedEpoch = arbiterEpoch
        self.applyHandler = applyHandler
        self.isPausedByAutoPause = initialPausedByAutoPause

        let loadedState = await stateStore.currentState()
        let _ = await playlistsStore.currentDocument()
        guard arbiterEpoch == expectedEpoch else { return }

        latestState = loadedState
        hasLoadedState = true

        let claims = Self.schedulerClaims(for: loadedState)
        // Pause scheduler-claimed playlist targets before starting playlist timers so initial emits never clobber schedulers.
        await playlistController.setExternalPause(
            desktopPausedByScheduler: claims.desktop != nil,
            lockScreenPausedByScheduler: claims.lockScreen != nil,
            pausedByAutoPause: isPausedByAutoPause
        )
        guard arbiterEpoch == expectedEpoch else { return }

        let dayNightHandler: @Sendable (DayNightTriggerEvent) async -> Void = { [weak self] event in
            await self?.handleDayNightEvent(event, expectedEpoch: expectedEpoch)
        }
        do {
            try await dayNightScheduler.start(config: loadedState.dayNight, onEvent: dayNightHandler)
        } catch {
            await logger?.log(
                .warning,
                category: "AutomationArbiter",
                "Ignoring invalid persisted Day/Night schedule: \(error.localizedDescription)"
            )
            let fallbackDisabled = DayNightConfig(
                isEnabled: false,
                dayWallpaperID: loadedState.dayNight.dayWallpaperID,
                nightWallpaperID: loadedState.dayNight.nightWallpaperID,
                dayStartMinutes: 420,
                nightStartMinutes: 1140,
                applyToDesktop: loadedState.dayNight.applyToDesktop,
                applyToLockScreen: loadedState.dayNight.applyToLockScreen
            )
            try? await dayNightScheduler.start(config: fallbackDisabled, onEvent: dayNightHandler)
        }
        guard arbiterEpoch == expectedEpoch else { return }

        let effectiveLightDark = Self.nonOverlappingLightDarkConfig(
            loadedState.lightDark,
            claims: claims
        )
        await lightDarkController.start(config: effectiveLightDark) { [weak self] event in
            await self?.handleLightDarkEvent(event, expectedEpoch: expectedEpoch)
        }
        guard arbiterEpoch == expectedEpoch else { return }

        await playlistController.start { [weak self] event in
            await self?.handlePlaylistRotation(event, expectedEpoch: expectedEpoch)
        }
        guard arbiterEpoch == expectedEpoch else { return }

        await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func statusSnapshot() async -> AutomationStatusSnapshot {
        await buildStatusSnapshot()
    }

    public func updateDayNightConfig(_ config: DayNightConfig) async throws -> AutomationStatusSnapshot {
        if config.isEnabled {
            try DayNightScheduler.validate(config)
        }

        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        let updatedState = try await stateStore.update { state in
            state.dayNight = config
            if config.isEnabled {
                if config.applyToDesktop {
                    state.lightDark.applyToDesktop = false
                }
                if config.applyToLockScreen {
                    state.lightDark.applyToLockScreen = false
                }
                if !state.lightDark.applyToDesktop && !state.lightDark.applyToLockScreen {
                    state.lightDark.isEnabled = false
                }
            }
        }
        latestState = updatedState
        hasLoadedState = true
        guard arbiterEpoch == expectedEpoch else { return await buildStatusSnapshot() }

        let claims = Self.schedulerClaims(for: updatedState)
        await playlistController.setExternalPause(
            desktopPausedByScheduler: claims.desktop != nil,
            lockScreenPausedByScheduler: claims.lockScreen != nil,
            pausedByAutoPause: isPausedByAutoPause
        )
        guard arbiterEpoch == expectedEpoch else { return await buildStatusSnapshot() }

        // Update displaced Light/Dark controller before Day/Night so Day/Night applies cleanly.
        await lightDarkController.updateConfig(updatedState.lightDark)
        guard arbiterEpoch == expectedEpoch else { return await buildStatusSnapshot() }
        try await dayNightScheduler.updateConfig(updatedState.dayNight)

        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func updateLightDarkConfig(_ config: LightDarkConfig) async throws -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        let updatedState = try await stateStore.update { state in
            state.lightDark = config
            if config.isEnabled {
                if config.applyToDesktop {
                    state.dayNight.applyToDesktop = false
                }
                if config.applyToLockScreen {
                    state.dayNight.applyToLockScreen = false
                }
                if !state.dayNight.applyToDesktop && !state.dayNight.applyToLockScreen {
                    state.dayNight.isEnabled = false
                }
            }
        }
        latestState = updatedState
        hasLoadedState = true
        guard arbiterEpoch == expectedEpoch else { return await buildStatusSnapshot() }

        let claims = Self.schedulerClaims(for: updatedState)
        await playlistController.setExternalPause(
            desktopPausedByScheduler: claims.desktop != nil,
            lockScreenPausedByScheduler: claims.lockScreen != nil,
            pausedByAutoPause: isPausedByAutoPause
        )
        guard arbiterEpoch == expectedEpoch else { return await buildStatusSnapshot() }

        // Update displaced Day/Night scheduler before Light/Dark so Light/Dark applies cleanly.
        do {
            try await dayNightScheduler.updateConfig(updatedState.dayNight)
        } catch {
            await logger?.log(
                .warning,
                category: "AutomationArbiter",
                "Failed to update Day/Night schedule during Light/Dark update: \(error.localizedDescription)"
            )
        }
        guard arbiterEpoch == expectedEpoch else { return await buildStatusSnapshot() }
        await lightDarkController.updateConfig(updatedState.lightDark)

        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func activatePlaylist(_ playlistID: UUID, for slot: PlaylistSlot) async throws -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        try await playlistController.activate(playlistID: playlistID, for: slot)
        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func stopPlaylistSlot(_ slot: PlaylistSlot) async throws -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        try await playlistController.stopSlot(slot)
        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func stepNextPlaylist(slot: PlaylistSlot) async -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        _ = await playlistController.next(slot: slot)
        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func stepPreviousPlaylist(slot: PlaylistSlot) async -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        _ = await playlistController.previous(slot: slot)
        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func resumeManualPlaylistPause(slot: PlaylistSlot) async -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        await playlistController.resumeManualPause(slot: slot)
        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func syncAfterLibraryOrPlaylistMutation() async -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        await playlistController.syncWithStores()
        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func handleManualApplyToAllDisplays() async -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        await playlistController.pauseDesktopForManualApply()
        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func handleManualApplyToSingleDisplay(displayID: String) async -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        // Single-display overrides preserve all automations for unpinned displays and Lock Screen.
        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func handleManualApplyToLockScreen() async -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        await playlistController.pauseLockScreenForManualApply()
        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func setAutoPausePausedPlaylists(_ paused: Bool) async -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        guard applyHandler != nil else {
            return await buildStatusSnapshot()
        }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        isPausedByAutoPause = paused
        let state = await currentAuthoritativeState()
        let claims = Self.schedulerClaims(for: state)
        await playlistController.setExternalPause(
            desktopPausedByScheduler: claims.desktop != nil,
            lockScreenPausedByScheduler: claims.lockScreen != nil,
            pausedByAutoPause: paused
        )
        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func handleWallpaperDeleted(_ wallpaperID: UUID) async throws -> AutomationStatusSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        transitionDepth += 1
        defer { transitionDepth -= 1 }

        let expectedEpoch = arbiterEpoch
        _ = try await playlistsStore.removeDeletedWallpaper(wallpaperID)

        let previousState = await currentAuthoritativeState()
        let updatedState = try await stateStore.update { state in
            if state.dayNight.dayWallpaperID == wallpaperID {
                state.dayNight.dayWallpaperID = nil
            }
            if state.dayNight.nightWallpaperID == wallpaperID {
                state.dayNight.nightWallpaperID = nil
            }
            if state.lightDark.lightWallpaperID == wallpaperID {
                state.lightDark.lightWallpaperID = nil
            }
            if state.lightDark.darkWallpaperID == wallpaperID {
                state.lightDark.darkWallpaperID = nil
            }
        }
        latestState = updatedState
        hasLoadedState = true

        let didChangeDayNight = (updatedState.dayNight != previousState.dayNight)
        let didChangeLightDark = (updatedState.lightDark != previousState.lightDark)
        guard arbiterEpoch == expectedEpoch else { return await buildStatusSnapshot() }

        await playlistController.syncWithStores()
        guard arbiterEpoch == expectedEpoch else { return await buildStatusSnapshot() }

        if didChangeDayNight {
            do {
                try await dayNightScheduler.updateConfig(updatedState.dayNight)
            } catch {
                await logger?.log(
                    .warning,
                    category: "AutomationArbiter",
                    "Failed to sync Day/Night scheduler after wallpaper deletion: \(error.localizedDescription)"
                )
            }
        }
        if didChangeLightDark {
            await lightDarkController.updateConfig(updatedState.lightDark)
        }

        return await notifyStatusChanged(expectedEpoch: expectedEpoch)
    }

    public func stopAll() async {
        arbiterEpoch &+= 1
        applyHandler = nil
        isPausedByAutoPause = false

        await playlistController.stopAll()
        await dayNightScheduler.stop()
        await lightDarkController.stop()
    }

    private func handleDayNightEvent(_ event: DayNightTriggerEvent, expectedEpoch: UInt64) async {
        guard arbiterEpoch == expectedEpoch, applyHandler != nil else { return }

        let state = await currentAuthoritativeState()
        let claims = Self.schedulerClaims(for: state)
        let applyDesktop = state.dayNight.isEnabled
            && state.dayNight.applyToDesktop
            && event.config.applyToDesktop
            && claims.desktop == .dayNight
        let applyLockScreen = state.dayNight.isEnabled
            && state.dayNight.applyToLockScreen
            && event.config.applyToLockScreen
            && claims.lockScreen == .dayNight

        guard applyDesktop || applyLockScreen else { return }

        if let item = await resolveAvailableWallpaper(
            id: event.wallpaperID,
            sourceLabel: "Day/Night (\(event.phase.rawValue))"
        ) {
            if applyDesktop, arbiterEpoch == expectedEpoch, let handler = applyHandler {
                await handler.applyAutomatedDesktop(item)
            }
            if applyLockScreen, arbiterEpoch == expectedEpoch, let handler = applyHandler {
                await handler.applyAutomatedLockScreen(item)
            }
        }

        if transitionDepth == 0 {
            await notifyStatusChanged(expectedEpoch: expectedEpoch)
        }
    }

    private func handleLightDarkEvent(_ event: LightDarkTriggerEvent, expectedEpoch: UInt64) async {
        guard arbiterEpoch == expectedEpoch, applyHandler != nil else { return }

        let state = await currentAuthoritativeState()
        let claims = Self.schedulerClaims(for: state)
        let applyDesktop = state.lightDark.isEnabled
            && state.lightDark.applyToDesktop
            && event.config.applyToDesktop
            && claims.desktop == .lightDark
        let applyLockScreen = state.lightDark.isEnabled
            && state.lightDark.applyToLockScreen
            && event.config.applyToLockScreen
            && claims.lockScreen == .lightDark

        guard applyDesktop || applyLockScreen else { return }

        if let item = await resolveAvailableWallpaper(
            id: event.wallpaperID,
            sourceLabel: "Light/Dark (\(event.mode.rawValue))"
        ) {
            if applyDesktop, arbiterEpoch == expectedEpoch, let handler = applyHandler {
                await handler.applyAutomatedDesktop(item)
            }
            if applyLockScreen, arbiterEpoch == expectedEpoch, let handler = applyHandler {
                await handler.applyAutomatedLockScreen(item)
            }
        }

        if transitionDepth == 0 {
            await notifyStatusChanged(expectedEpoch: expectedEpoch)
        }
    }

    private func handlePlaylistRotation(_ event: PlaylistRotationEvent, expectedEpoch: UInt64) async {
        guard arbiterEpoch == expectedEpoch, applyHandler != nil else { return }
        guard event.item.availability == .available else {
            await logger?.log(
                .warning,
                category: "AutomationArbiter",
                "Skipped offline playlist item \(event.item.id.uuidString)."
            )
            return
        }

        let state = await currentAuthoritativeState()
        let claims = Self.schedulerClaims(for: state)
        let applyDesktop = event.applyToDesktop && !isPausedByAutoPause && claims.desktop == nil
        let applyLockScreen = event.applyToLockScreen && !isPausedByAutoPause && claims.lockScreen == nil

        if applyDesktop, arbiterEpoch == expectedEpoch, let handler = applyHandler {
            await handler.applyAutomatedDesktop(event.item)
        }
        if applyLockScreen, arbiterEpoch == expectedEpoch, let handler = applyHandler {
            await handler.applyAutomatedLockScreen(event.item)
        }

        if transitionDepth == 0 {
            await notifyStatusChanged(expectedEpoch: expectedEpoch)
        }
    }

    private func resolveAvailableWallpaper(id: UUID?, sourceLabel: String) async -> WallpaperItem? {
        guard let id else {
            await logger?.log(
                .warning,
                category: "AutomationArbiter",
                "\(sourceLabel) has no wallpaper configured."
            )
            return nil
        }

        let items = await libraryStore.allItems()
        guard let item = items.first(where: { $0.id == id }) else {
            await logger?.log(
                .warning,
                category: "AutomationArbiter",
                "\(sourceLabel) references missing wallpaper \(id.uuidString)."
            )
            return nil
        }

        guard item.availability == .available else {
            await logger?.log(
                .warning,
                category: "AutomationArbiter",
                "\(sourceLabel) wallpaper '\(item.title)' is currently offline."
            )
            return nil
        }

        return item
    }

    private func currentAuthoritativeState() async -> AppStateDocument {
        if hasLoadedState {
            return latestState
        }
        let loaded = await stateStore.currentState()
        latestState = loaded
        hasLoadedState = true
        return loaded
    }

    private func buildStatusSnapshot() async -> AutomationStatusSnapshot {
        let state = await currentAuthoritativeState()
        let claims = Self.schedulerClaims(for: state)
        let phase = await dayNightScheduler.currentPhase()
        let appearance = await lightDarkController.currentAppearance()
        let activeSlots = await playlistController.runtimeStates()

        return AutomationStatusSnapshot(
            dayNightConfig: state.dayNight,
            lightDarkConfig: state.lightDark,
            currentDayNightPhase: phase,
            currentSystemAppearance: appearance,
            activeSlots: activeSlots,
            desktopClaimedByScheduler: claims.desktop,
            lockScreenClaimedByScheduler: claims.lockScreen,
            isPausedByAutoPause: isPausedByAutoPause
        )
    }

    @discardableResult
    private func notifyStatusChanged(expectedEpoch: UInt64) async -> AutomationStatusSnapshot {
        let snapshot = await buildStatusSnapshot()
        if arbiterEpoch == expectedEpoch, let handler = applyHandler {
            await handler.automationStatusDidChange(snapshot)
        }
        return snapshot
    }

    private static func schedulerClaims(
        for state: AppStateDocument
    ) -> (desktop: AutomationSchedulerSource?, lockScreen: AutomationSchedulerSource?) {
        let isValidDayNight = state.dayNight.isEnabled
            && (try? DayNightScheduler.validate(state.dayNight)) != nil

        let desktopClaim: AutomationSchedulerSource?
        if isValidDayNight && state.dayNight.applyToDesktop {
            desktopClaim = .dayNight
        } else if state.lightDark.isEnabled && state.lightDark.applyToDesktop {
            desktopClaim = .lightDark
        } else {
            desktopClaim = nil
        }

        let lockScreenClaim: AutomationSchedulerSource?
        if isValidDayNight && state.dayNight.applyToLockScreen {
            lockScreenClaim = .dayNight
        } else if state.lightDark.isEnabled && state.lightDark.applyToLockScreen {
            lockScreenClaim = .lightDark
        } else {
            lockScreenClaim = nil
        }

        return (desktopClaim, lockScreenClaim)
    }

    private static func nonOverlappingLightDarkConfig(
        _ config: LightDarkConfig,
        claims: (desktop: AutomationSchedulerSource?, lockScreen: AutomationSchedulerSource?)
    ) -> LightDarkConfig {
        guard config.isEnabled else { return config }
        var adjusted = config
        if claims.desktop == .dayNight {
            adjusted.applyToDesktop = false
        }
        if claims.lockScreen == .dayNight {
            adjusted.applyToLockScreen = false
        }
        if !adjusted.applyToDesktop && !adjusted.applyToLockScreen {
            adjusted.isEnabled = false
        }
        return adjusted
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
