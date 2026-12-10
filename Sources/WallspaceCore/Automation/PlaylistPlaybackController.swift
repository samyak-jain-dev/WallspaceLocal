import Foundation

public struct PlaylistRotationEvent: Sendable, Equatable {
    public let slot: PlaylistSlot
    public let playlistID: UUID
    public let item: WallpaperItem
    public let applyToDesktop: Bool
    public let applyToLockScreen: Bool

    public init(
        slot: PlaylistSlot,
        playlistID: UUID,
        item: WallpaperItem,
        applyToDesktop: Bool,
        applyToLockScreen: Bool
    ) {
        self.slot = slot
        self.playlistID = playlistID
        self.item = item
        self.applyToDesktop = applyToDesktop
        self.applyToLockScreen = applyToLockScreen
    }
}

public struct PlaylistSlotRuntimeState: Sendable, Equatable {
    public let slot: PlaylistSlot
    public let playlistID: UUID
    public let currentWallpaperID: UUID?
    public let isDesktopPausedByManualApply: Bool
    public let isLockScreenPausedByManualApply: Bool
    public let isDesktopPausedByScheduler: Bool
    public let isLockScreenPausedByScheduler: Bool
    public let isPausedByAutoPause: Bool
    public let playableCount: Int

    public init(
        slot: PlaylistSlot,
        playlistID: UUID,
        currentWallpaperID: UUID?,
        isDesktopPausedByManualApply: Bool,
        isLockScreenPausedByManualApply: Bool,
        isDesktopPausedByScheduler: Bool,
        isLockScreenPausedByScheduler: Bool,
        isPausedByAutoPause: Bool,
        playableCount: Int
    ) {
        self.slot = slot
        self.playlistID = playlistID
        self.currentWallpaperID = currentWallpaperID
        self.isDesktopPausedByManualApply = isDesktopPausedByManualApply
        self.isLockScreenPausedByManualApply = isLockScreenPausedByManualApply
        self.isDesktopPausedByScheduler = isDesktopPausedByScheduler
        self.isLockScreenPausedByScheduler = isLockScreenPausedByScheduler
        self.isPausedByAutoPause = isPausedByAutoPause
        self.playableCount = playableCount
    }

    public var isEffectivelyRotatingDesktop: Bool {
        let coversDesktop = (slot == .combined || slot == .desktopOnly)
        return coversDesktop
            && playableCount > 0
            && !isDesktopPausedByManualApply
            && !isDesktopPausedByScheduler
            && !isPausedByAutoPause
    }

    public var isEffectivelyRotatingLockScreen: Bool {
        let coversLockScreen = (slot == .combined || slot == .lockScreenOnly)
        return coversLockScreen
            && playableCount > 0
            && !isLockScreenPausedByManualApply
            && !isLockScreenPausedByScheduler
            && !isPausedByAutoPause
    }
}

private final class PlaylistTeardownState: @unchecked Sendable {
    private let lock = NSLock()
    private var timerTasks: [PlaylistSlot: Task<Void, Never>] = [:]

    func replaceTimerTask(_ newTask: Task<Void, Never>?, for slot: PlaylistSlot) {
        let oldTask: Task<Void, Never>?
        lock.lock()
        oldTask = timerTasks[slot]
        if let newTask {
            timerTasks[slot] = newTask
        } else {
            timerTasks.removeValue(forKey: slot)
        }
        lock.unlock()
        oldTask?.cancel()
    }

    func hasTimerTask(for slot: PlaylistSlot) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return timerTasks[slot] != nil
    }

    func cancelAll() {
        let tasksToCancel: [Task<Void, Never>]
        lock.lock()
        tasksToCancel = Array(timerTasks.values)
        timerTasks.removeAll()
        lock.unlock()

        for task in tasksToCancel {
            task.cancel()
        }
    }
}

public actor PlaylistPlaybackController {
    private static let maxHistoryCount = 200

    private struct SlotRuntimeRecord {
        var slot: PlaylistSlot
        var playlist: WallpaperPlaylist
        var orderedPlayableIDs: [UUID]
        var playableItemsByID: [UUID: WallpaperItem]
        var currentWallpaperID: UUID?
        var history: [UUID]
        var remainingShuffleQueue: [UUID]
        var isDesktopPausedByManualApply: Bool
        var isLockScreenPausedByManualApply: Bool
        var isDesktopPausedByScheduler: Bool
        var isLockScreenPausedByScheduler: Bool
        var isPausedByAutoPause: Bool
        var armedIntervalSeconds: TimeInterval
        var timerEpoch: UInt64

        var runtimeState: PlaylistSlotRuntimeState {
            PlaylistSlotRuntimeState(
                slot: slot,
                playlistID: playlist.id,
                currentWallpaperID: currentWallpaperID,
                isDesktopPausedByManualApply: isDesktopPausedByManualApply,
                isLockScreenPausedByManualApply: isLockScreenPausedByManualApply,
                isDesktopPausedByScheduler: isDesktopPausedByScheduler,
                isLockScreenPausedByScheduler: isLockScreenPausedByScheduler,
                isPausedByAutoPause: isPausedByAutoPause,
                playableCount: orderedPlayableIDs.count
            )
        }

        var isEffectivelyRotating: Bool {
            let state = runtimeState
            return state.isEffectivelyRotatingDesktop || state.isEffectivelyRotatingLockScreen
        }
    }

    private let playlistsStore: PlaylistsStore
    private let libraryStore: LocalLibraryStore
    private let sleep: SchedulerSleep
    private let shuffler: @Sendable ([UUID]) -> [UUID]
    private let logger: AppLogger?
    private let teardown = PlaylistTeardownState()

    private var onRotation: (@Sendable (PlaylistRotationEvent) async -> Void)?
    private var slotRecords: [PlaylistSlot: SlotRuntimeRecord] = [:]
    private var desktopPausedByScheduler = false
    private var lockScreenPausedByScheduler = false
    private var pausedByAutoPause = false
    private var lifecycleEpoch: UInt64 = 0
    private var timerEpochSequence: UInt64 = 0

    private var isExecutingOperation = false
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        playlistsStore: PlaylistsStore,
        libraryStore: LocalLibraryStore,
        sleep: @escaping SchedulerSleep = DayNightScheduler.defaultSleep,
        shuffler: @escaping @Sendable ([UUID]) -> [UUID] = { $0.shuffled() },
        logger: AppLogger? = nil
    ) {
        self.playlistsStore = playlistsStore
        self.libraryStore = libraryStore
        self.sleep = sleep
        self.shuffler = shuffler
        self.logger = logger
    }

    deinit {
        teardown.cancelAll()
    }

    public func start(onRotation: @escaping @Sendable (PlaylistRotationEvent) async -> Void) async {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        lifecycleEpoch &+= 1
        let expectedEpoch = lifecycleEpoch
        teardown.cancelAll()
        slotRecords.removeAll()
        self.onRotation = onRotation

        let doc = await playlistsStore.currentDocument()
        let allItems = await libraryStore.allItems()
        guard lifecycleEpoch == expectedEpoch else { return }

        let activePlaylists = Self.activePlaylistsBySlot(from: doc)
        let availableByID = Self.availableItemsByID(from: allItems)

        for slot in PlaylistSlot.allCases {
            guard lifecycleEpoch == expectedEpoch else { return }
            guard let playlist = activePlaylists[slot] else { continue }
            var record = makeFreshRecord(slot: slot, playlist: playlist, availableByID: availableByID)
            let state = record.runtimeState

            var initialEvent: PlaylistRotationEvent?
            if record.isEffectivelyRotating, let item = selectInitialItem(in: &record) {
                initialEvent = PlaylistRotationEvent(
                    slot: slot,
                    playlistID: playlist.id,
                    item: item,
                    applyToDesktop: state.isEffectivelyRotatingDesktop,
                    applyToLockScreen: state.isEffectivelyRotatingLockScreen
                )
            }
            slotRecords[slot] = record

            if let initialEvent {
                await emitAndArmIfCurrent(
                    initialEvent,
                    slot: slot,
                    expectedLifecycleEpoch: expectedEpoch,
                    expectedTimerEpoch: record.timerEpoch
                )
            }
        }
    }

    public func syncWithStores(applyInitialIfNewSlot: Bool = false) async {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        let expectedEpoch = lifecycleEpoch
        let doc = await playlistsStore.currentDocument()
        let allItems = await libraryStore.allItems()
        guard lifecycleEpoch == expectedEpoch else { return }

        let activePlaylists = Self.activePlaylistsBySlot(from: doc)
        let availableByID = Self.availableItemsByID(from: allItems)

        for existingSlot in Array(slotRecords.keys) where activePlaylists[existingSlot] == nil {
            teardown.replaceTimerTask(nil, for: existingSlot)
            slotRecords.removeValue(forKey: existingSlot)
        }

        for slot in PlaylistSlot.allCases {
            guard lifecycleEpoch == expectedEpoch else { return }
            guard let playlist = activePlaylists[slot] else { continue }

            if var existing = slotRecords[slot], existing.playlist.id == playlist.id {
                let wasRotating = existing.isEffectivelyRotating
                reconcileRecord(&existing, with: playlist, availableByID: availableByID)
                let nowRotating = existing.isEffectivelyRotating
                let intervalChanged = existing.armedIntervalSeconds != playlist.rotationInterval.seconds

                if !nowRotating {
                    existing.timerEpoch = nextTimerEpoch()
                    slotRecords[slot] = existing
                    teardown.replaceTimerTask(nil, for: slot)
                } else if !wasRotating || intervalChanged || !teardown.hasTimerTask(for: slot) {
                    existing.timerEpoch = nextTimerEpoch()
                    slotRecords[slot] = existing
                    armTimerIfActive(
                        for: slot,
                        expectedLifecycleEpoch: expectedEpoch,
                        expectedTimerEpoch: existing.timerEpoch
                    )
                } else {
                    slotRecords[slot] = existing
                }
            } else {
                teardown.replaceTimerTask(nil, for: slot)
                var fresh = makeFreshRecord(slot: slot, playlist: playlist, availableByID: availableByID)
                let state = fresh.runtimeState

                var initialEvent: PlaylistRotationEvent?
                if applyInitialIfNewSlot, fresh.isEffectivelyRotating, let item = selectInitialItem(in: &fresh) {
                    initialEvent = PlaylistRotationEvent(
                        slot: slot,
                        playlistID: playlist.id,
                        item: item,
                        applyToDesktop: state.isEffectivelyRotatingDesktop,
                        applyToLockScreen: state.isEffectivelyRotatingLockScreen
                    )
                }
                slotRecords[slot] = fresh

                if let initialEvent {
                    await emitAndArmIfCurrent(
                        initialEvent,
                        slot: slot,
                        expectedLifecycleEpoch: expectedEpoch,
                        expectedTimerEpoch: fresh.timerEpoch
                    )
                } else if fresh.isEffectivelyRotating {
                    armTimerIfActive(
                        for: slot,
                        expectedLifecycleEpoch: expectedEpoch,
                        expectedTimerEpoch: fresh.timerEpoch
                    )
                }
            }
        }
    }

    public func activate(playlistID: UUID, for slot: PlaylistSlot) async throws {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        let expectedEpoch = lifecycleEpoch
        let doc = try await playlistsStore.setActivePlaylist(playlistID, for: slot)
        let allItems = await libraryStore.allItems()
        guard lifecycleEpoch == expectedEpoch else { return }

        let activePlaylists = Self.activePlaylistsBySlot(from: doc)
        let availableByID = Self.availableItemsByID(from: allItems)

        // Stop any slot displaced by PlaylistSlot exclusivity (e.g. combined vs split slots).
        for existingSlot in Array(slotRecords.keys) where activePlaylists[existingSlot] == nil {
            teardown.replaceTimerTask(nil, for: existingSlot)
            slotRecords.removeValue(forKey: existingSlot)
        }

        guard let playlist = activePlaylists[slot] else {
            teardown.replaceTimerTask(nil, for: slot)
            slotRecords.removeValue(forKey: slot)
            return
        }

        teardown.replaceTimerTask(nil, for: slot)
        var record = makeFreshRecord(slot: slot, playlist: playlist, availableByID: availableByID)
        let state = record.runtimeState

        var initialEvent: PlaylistRotationEvent?
        if record.isEffectivelyRotating, let item = selectInitialItem(in: &record) {
            initialEvent = PlaylistRotationEvent(
                slot: slot,
                playlistID: playlist.id,
                item: item,
                applyToDesktop: state.isEffectivelyRotatingDesktop,
                applyToLockScreen: state.isEffectivelyRotatingLockScreen
            )
        }
        slotRecords[slot] = record

        if let initialEvent {
            await emitAndArmIfCurrent(
                initialEvent,
                slot: slot,
                expectedLifecycleEpoch: expectedEpoch,
                expectedTimerEpoch: record.timerEpoch
            )
        }
    }

    public func stopSlot(_ slot: PlaylistSlot) async throws {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        _ = try await playlistsStore.setActivePlaylist(nil, for: slot)
        teardown.replaceTimerTask(nil, for: slot)
        slotRecords.removeValue(forKey: slot)
    }

    public func next(slot: PlaylistSlot) async -> PlaylistRotationEvent? {
        await stepSlot(slot, direction: .forward)
    }

    public func previous(slot: PlaylistSlot) async -> PlaylistRotationEvent? {
        await stepSlot(slot, direction: .backward)
    }

    public func resumeManualPause(slot: PlaylistSlot) async {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        let expectedEpoch = lifecycleEpoch
        guard let existingRecord = slotRecords[slot] else { return }
        let wasManuallyPaused = existingRecord.isDesktopPausedByManualApply || existingRecord.isLockScreenPausedByManualApply

        let allItems = await libraryStore.allItems()
        let latestPlaylist = await playlistsStore.playlist(id: existingRecord.playlist.id)
        guard lifecycleEpoch == expectedEpoch, var record = slotRecords[slot] else { return }

        guard let latestPlaylist else {
            teardown.replaceTimerTask(nil, for: slot)
            slotRecords.removeValue(forKey: slot)
            return
        }

        let availableByID = Self.availableItemsByID(from: allItems)
        reconcileRecord(&record, with: latestPlaylist, availableByID: availableByID)

        record.isDesktopPausedByManualApply = false
        record.isLockScreenPausedByManualApply = false
        record.timerEpoch = nextTimerEpoch()
        teardown.replaceTimerTask(nil, for: slot)

        guard record.isEffectivelyRotating else {
            slotRecords[slot] = record
            return
        }

        let currentItem: WallpaperItem?
        let pickedNewItem: Bool
        if let currentID = record.currentWallpaperID, let existingItem = record.playableItemsByID[currentID] {
            currentItem = existingItem
            pickedNewItem = false
        } else {
            currentItem = stepForwardItem(in: &record)
            pickedNewItem = (currentItem != nil)
        }

        slotRecords[slot] = record

        if let item = currentItem, (wasManuallyPaused || pickedNewItem) {
            let state = record.runtimeState
            let event = PlaylistRotationEvent(
                slot: slot,
                playlistID: record.playlist.id,
                item: item,
                applyToDesktop: state.isEffectivelyRotatingDesktop,
                applyToLockScreen: state.isEffectivelyRotatingLockScreen
            )
            await emitAndArmIfCurrent(
                event,
                slot: slot,
                expectedLifecycleEpoch: expectedEpoch,
                expectedTimerEpoch: record.timerEpoch
            )
        } else {
            armTimerIfActive(
                for: slot,
                expectedLifecycleEpoch: expectedEpoch,
                expectedTimerEpoch: record.timerEpoch
            )
        }
    }

    public func pauseDesktopForManualApply() async {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        for slot in [PlaylistSlot.combined, .desktopOnly] {
            guard var record = slotRecords[slot] else { continue }
            record.isDesktopPausedByManualApply = true
            if !record.isEffectivelyRotating {
                record.timerEpoch = nextTimerEpoch()
                teardown.replaceTimerTask(nil, for: slot)
            }
            slotRecords[slot] = record
        }
    }

    public func pauseLockScreenForManualApply() async {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        for slot in [PlaylistSlot.combined, .lockScreenOnly] {
            guard var record = slotRecords[slot] else { continue }
            record.isLockScreenPausedByManualApply = true
            if !record.isEffectivelyRotating {
                record.timerEpoch = nextTimerEpoch()
                teardown.replaceTimerTask(nil, for: slot)
            }
            slotRecords[slot] = record
        }
    }

    public func setExternalPause(
        desktopPausedByScheduler: Bool,
        lockScreenPausedByScheduler: Bool,
        pausedByAutoPause: Bool
    ) async {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        self.desktopPausedByScheduler = desktopPausedByScheduler
        self.lockScreenPausedByScheduler = lockScreenPausedByScheduler
        self.pausedByAutoPause = pausedByAutoPause

        let expectedEpoch = lifecycleEpoch
        for slot in Array(slotRecords.keys) {
            guard var record = slotRecords[slot] else { continue }
            let wasRotating = record.isEffectivelyRotating
            record.isDesktopPausedByScheduler = desktopPausedByScheduler
            record.isLockScreenPausedByScheduler = lockScreenPausedByScheduler
            record.isPausedByAutoPause = pausedByAutoPause
            let nowRotating = record.isEffectivelyRotating

            if !nowRotating {
                if wasRotating || teardown.hasTimerTask(for: slot) {
                    record.timerEpoch = nextTimerEpoch()
                    teardown.replaceTimerTask(nil, for: slot)
                }
                slotRecords[slot] = record
            } else if !wasRotating || !teardown.hasTimerTask(for: slot) {
                record.timerEpoch = nextTimerEpoch()
                slotRecords[slot] = record
                armTimerIfActive(
                    for: slot,
                    expectedLifecycleEpoch: expectedEpoch,
                    expectedTimerEpoch: record.timerEpoch
                )
            } else {
                slotRecords[slot] = record
            }
        }
    }

    public func runtimeStates() -> [PlaylistSlot: PlaylistSlotRuntimeState] {
        var result: [PlaylistSlot: PlaylistSlotRuntimeState] = [:]
        for (slot, record) in slotRecords {
            result[slot] = record.runtimeState
        }
        return result
    }

    public func stopAll() {
        lifecycleEpoch &+= 1
        onRotation = nil
        teardown.cancelAll()
        slotRecords.removeAll()
        desktopPausedByScheduler = false
        lockScreenPausedByScheduler = false
        pausedByAutoPause = false
    }

    private enum StepDirection {
        case forward
        case backward
    }

    private func stepSlot(_ slot: PlaylistSlot, direction: StepDirection) async -> PlaylistRotationEvent? {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        let expectedEpoch = lifecycleEpoch
        guard let initialRecord = slotRecords[slot] else { return nil }

        let allItems = await libraryStore.allItems()
        let latestPlaylist = await playlistsStore.playlist(id: initialRecord.playlist.id)
        guard lifecycleEpoch == expectedEpoch, var record = slotRecords[slot] else { return nil }

        guard let latestPlaylist else {
            teardown.replaceTimerTask(nil, for: slot)
            slotRecords.removeValue(forKey: slot)
            return nil
        }

        let availableByID = Self.availableItemsByID(from: allItems)
        reconcileRecord(&record, with: latestPlaylist, availableByID: availableByID)

        if (slot == .combined || slot == .desktopOnly) && !record.isDesktopPausedByScheduler {
            record.isDesktopPausedByManualApply = false
        }
        if (slot == .combined || slot == .lockScreenOnly) && !record.isLockScreenPausedByScheduler {
            record.isLockScreenPausedByManualApply = false
        }

        record.timerEpoch = nextTimerEpoch()
        teardown.replaceTimerTask(nil, for: slot)

        guard record.isEffectivelyRotating else {
            slotRecords[slot] = record
            return nil
        }

        let selectedItem: WallpaperItem?
        switch direction {
        case .forward:
            selectedItem = stepForwardItem(in: &record)
        case .backward:
            selectedItem = stepBackwardItem(in: &record)
        }

        guard let item = selectedItem else {
            slotRecords[slot] = record
            return nil
        }

        slotRecords[slot] = record
        let state = record.runtimeState
        let event = PlaylistRotationEvent(
            slot: slot,
            playlistID: record.playlist.id,
            item: item,
            applyToDesktop: state.isEffectivelyRotatingDesktop,
            applyToLockScreen: state.isEffectivelyRotatingLockScreen
        )

        await emitAndArmIfCurrent(
            event,
            slot: slot,
            expectedLifecycleEpoch: expectedEpoch,
            expectedTimerEpoch: record.timerEpoch
        )
        return event
    }

    private func emitAndArmIfCurrent(
        _ event: PlaylistRotationEvent,
        slot: PlaylistSlot,
        expectedLifecycleEpoch: UInt64,
        expectedTimerEpoch: UInt64
    ) async {
        if let handler = onRotation {
            await handler(event)
        }

        guard !Task.isCancelled,
              lifecycleEpoch == expectedLifecycleEpoch,
              let currentRecord = slotRecords[slot],
              currentRecord.timerEpoch == expectedTimerEpoch,
              currentRecord.isEffectivelyRotating else {
            return
        }

        armTimerIfActive(
            for: slot,
            expectedLifecycleEpoch: expectedLifecycleEpoch,
            expectedTimerEpoch: expectedTimerEpoch
        )
    }

    private func armTimerIfActive(
        for slot: PlaylistSlot,
        expectedLifecycleEpoch: UInt64,
        expectedTimerEpoch: UInt64
    ) {
        guard lifecycleEpoch == expectedLifecycleEpoch,
              onRotation != nil,
              var record = slotRecords[slot],
              record.timerEpoch == expectedTimerEpoch,
              record.isEffectivelyRotating else {
            return
        }

        let initialIntervalSeconds = record.playlist.rotationInterval.seconds
        record.armedIntervalSeconds = initialIntervalSeconds
        slotRecords[slot] = record

        let sleepFn = self.sleep
        let logger = self.logger

        // Capture weak self while sleeping so dropping the controller cancels timers in deinit immediately.
        let task = Task<Void, Never> { [weak self] in
            var intervalSeconds = initialIntervalSeconds
            while !Task.isCancelled {
                do {
                    try await sleepFn(intervalSeconds)
                } catch is CancellationError {
                    return
                } catch {
                    await logger?.log(
                        .warning,
                        category: "PlaylistPlaybackController",
                        "Rotation sleep interrupted for \(slot.rawValue): \(error.localizedDescription)"
                    )
                    return
                }

                guard !Task.isCancelled else { return }
                guard let nextIntervalSeconds = await self?.handleTimerTick(
                    for: slot,
                    expectedLifecycleEpoch: expectedLifecycleEpoch,
                    expectedTimerEpoch: expectedTimerEpoch
                ) else {
                    return
                }
                intervalSeconds = nextIntervalSeconds
            }
        }
        teardown.replaceTimerTask(task, for: slot)
    }

    private func handleTimerTick(
        for slot: PlaylistSlot,
        expectedLifecycleEpoch: UInt64,
        expectedTimerEpoch: UInt64
    ) async -> TimeInterval? {
        guard !Task.isCancelled,
              lifecycleEpoch == expectedLifecycleEpoch,
              let initialRecord = slotRecords[slot],
              initialRecord.timerEpoch == expectedTimerEpoch,
              initialRecord.isEffectivelyRotating,
              onRotation != nil else {
            return nil
        }

        let allItems = await libraryStore.allItems()
        let latestPlaylist = await playlistsStore.playlist(id: initialRecord.playlist.id)

        guard !Task.isCancelled,
              lifecycleEpoch == expectedLifecycleEpoch,
              var record = slotRecords[slot],
              record.timerEpoch == expectedTimerEpoch,
              let handler = onRotation else {
            return nil
        }

        guard let latestPlaylist else {
            teardown.replaceTimerTask(nil, for: slot)
            slotRecords.removeValue(forKey: slot)
            return nil
        }

        let availableByID = Self.availableItemsByID(from: allItems)
        reconcileRecord(&record, with: latestPlaylist, availableByID: availableByID)

        guard record.isEffectivelyRotating, let item = stepForwardItem(in: &record) else {
            record.timerEpoch = nextTimerEpoch()
            slotRecords[slot] = record
            teardown.replaceTimerTask(nil, for: slot)
            return nil
        }

        let nextIntervalSeconds = record.playlist.rotationInterval.seconds
        record.armedIntervalSeconds = nextIntervalSeconds
        slotRecords[slot] = record

        let state = record.runtimeState
        let event = PlaylistRotationEvent(
            slot: slot,
            playlistID: record.playlist.id,
            item: item,
            applyToDesktop: state.isEffectivelyRotatingDesktop,
            applyToLockScreen: state.isEffectivelyRotatingLockScreen
        )

        await handler(event)

        guard !Task.isCancelled,
              lifecycleEpoch == expectedLifecycleEpoch,
              let postRecord = slotRecords[slot],
              postRecord.timerEpoch == expectedTimerEpoch,
              postRecord.isEffectivelyRotating,
              onRotation != nil else {
            return nil
        }

        let refreshedIntervalSeconds = postRecord.playlist.rotationInterval.seconds
        if postRecord.armedIntervalSeconds != refreshedIntervalSeconds {
            var updatedPostRecord = postRecord
            updatedPostRecord.armedIntervalSeconds = refreshedIntervalSeconds
            slotRecords[slot] = updatedPostRecord
        }
        return refreshedIntervalSeconds
    }

    private func nextTimerEpoch() -> UInt64 {
        timerEpochSequence &+= 1
        return timerEpochSequence
    }

    private func makeFreshRecord(
        slot: PlaylistSlot,
        playlist: WallpaperPlaylist,
        availableByID: [UUID: WallpaperItem]
    ) -> SlotRuntimeRecord {
        let resolved = Self.resolvePlayable(for: playlist, availableByID: availableByID)
        return SlotRuntimeRecord(
            slot: slot,
            playlist: playlist,
            orderedPlayableIDs: resolved.orderedIDs,
            playableItemsByID: resolved.byID,
            currentWallpaperID: nil,
            history: [],
            remainingShuffleQueue: [],
            isDesktopPausedByManualApply: false,
            isLockScreenPausedByManualApply: false,
            isDesktopPausedByScheduler: desktopPausedByScheduler,
            isLockScreenPausedByScheduler: lockScreenPausedByScheduler,
            isPausedByAutoPause: pausedByAutoPause,
            armedIntervalSeconds: playlist.rotationInterval.seconds,
            timerEpoch: nextTimerEpoch()
        )
    }

    private func reconcileRecord(
        _ record: inout SlotRuntimeRecord,
        with updatedPlaylist: WallpaperPlaylist,
        availableByID: [UUID: WallpaperItem]
    ) {
        let oldPlayableSet = Set(record.orderedPlayableIDs)
        let wasShuffleEnabled = record.playlist.isShuffleEnabled

        let resolved = Self.resolvePlayable(for: updatedPlaylist, availableByID: availableByID)
        let newPlayableSet = Set(resolved.orderedIDs)

        record.playlist = updatedPlaylist
        record.orderedPlayableIDs = resolved.orderedIDs
        record.playableItemsByID = resolved.byID

        if let currentID = record.currentWallpaperID, !newPlayableSet.contains(currentID) {
            record.currentWallpaperID = nil
        }

        let allowedPlaylistIDs = Set(updatedPlaylist.wallpaperIDs)
        record.history.removeAll { !allowedPlaylistIDs.contains($0) }

        if updatedPlaylist.isShuffleEnabled {
            if !wasShuffleEnabled {
                record.remainingShuffleQueue = buildShuffleBag(
                    orderedIDs: resolved.orderedIDs,
                    lastPlayedID: record.currentWallpaperID
                )
            } else {
                var filtered = record.remainingShuffleQueue.filter { newPlayableSet.contains($0) }
                let filteredSet = Set(filtered)
                for id in resolved.orderedIDs where !oldPlayableSet.contains(id)
                    && !filteredSet.contains(id)
                    && id != record.currentWallpaperID {
                    filtered.append(id)
                }
                record.remainingShuffleQueue = filtered
            }
        } else {
            record.remainingShuffleQueue.removeAll()
        }
    }

    private func selectInitialItem(in record: inout SlotRuntimeRecord) -> WallpaperItem? {
        guard !record.orderedPlayableIDs.isEmpty else {
            record.currentWallpaperID = nil
            return nil
        }

        if record.playlist.isShuffleEnabled {
            var bag = buildShuffleBag(orderedIDs: record.orderedPlayableIDs, lastPlayedID: nil)
            let firstID = bag.removeFirst()
            record.remainingShuffleQueue = bag
            record.currentWallpaperID = firstID
            return record.playableItemsByID[firstID]
        } else {
            let firstID = record.orderedPlayableIDs[0]
            record.remainingShuffleQueue.removeAll()
            record.currentWallpaperID = firstID
            return record.playableItemsByID[firstID]
        }
    }

    private func stepForwardItem(in record: inout SlotRuntimeRecord) -> WallpaperItem? {
        guard !record.orderedPlayableIDs.isEmpty else {
            record.currentWallpaperID = nil
            record.remainingShuffleQueue.removeAll()
            return nil
        }

        let previousID = record.currentWallpaperID
        let nextID: UUID

        if record.playlist.isShuffleEnabled {
            record.remainingShuffleQueue.removeAll { record.playableItemsByID[$0] == nil }
            if record.remainingShuffleQueue.isEmpty {
                record.remainingShuffleQueue = buildShuffleBag(
                    orderedIDs: record.orderedPlayableIDs,
                    lastPlayedID: previousID
                )
            }
            guard !record.remainingShuffleQueue.isEmpty else {
                record.currentWallpaperID = nil
                return nil
            }
            nextID = record.remainingShuffleQueue.removeFirst()
        } else {
            let count = record.orderedPlayableIDs.count
            let currentIndex = previousID.flatMap { record.orderedPlayableIDs.firstIndex(of: $0) }
            let nextIndex = currentIndex.map { ($0 + 1) % count } ?? 0
            nextID = record.orderedPlayableIDs[nextIndex]
        }

        if let previousID {
            appendHistory(previousID, into: &record.history)
        }
        record.currentWallpaperID = nextID
        return record.playableItemsByID[nextID]
    }

    private func stepBackwardItem(in record: inout SlotRuntimeRecord) -> WallpaperItem? {
        guard !record.orderedPlayableIDs.isEmpty else {
            record.currentWallpaperID = nil
            return nil
        }

        let oldCurrentID = record.currentWallpaperID

        while let candidateID = record.history.popLast() {
            if let item = record.playableItemsByID[candidateID] {
                if record.playlist.isShuffleEnabled,
                   let oldCurrentID,
                   oldCurrentID != candidateID,
                   record.playableItemsByID[oldCurrentID] != nil,
                   !record.remainingShuffleQueue.contains(oldCurrentID) {
                    record.remainingShuffleQueue.insert(oldCurrentID, at: 0)
                }
                record.currentWallpaperID = candidateID
                return item
            }
        }

        let count = record.orderedPlayableIDs.count
        let currentIndex = oldCurrentID.flatMap { record.orderedPlayableIDs.firstIndex(of: $0) }
        let prevIndex = currentIndex.map { ($0 - 1 + count) % count } ?? (count - 1)
        let prevID = record.orderedPlayableIDs[prevIndex]

        if record.playlist.isShuffleEnabled,
           let oldCurrentID,
           oldCurrentID != prevID,
           record.playableItemsByID[oldCurrentID] != nil,
           !record.remainingShuffleQueue.contains(oldCurrentID) {
            record.remainingShuffleQueue.insert(oldCurrentID, at: 0)
        }
        record.currentWallpaperID = prevID
        return record.playableItemsByID[prevID]
    }

    private func buildShuffleBag(orderedIDs: [UUID], lastPlayedID: UUID?) -> [UUID] {
        guard !orderedIDs.isEmpty else { return [] }

        let allowed = Set(orderedIDs)
        var seen = Set<UUID>()
        var bag = shuffler(orderedIDs).filter { allowed.contains($0) && seen.insert($0).inserted }
        for id in orderedIDs where seen.insert(id).inserted {
            bag.append(id)
        }

        // Prevent immediate repeat across cycle wrap when at least two playable items exist.
        if bag.count >= 2, let lastPlayedID, bag[0] == lastPlayedID {
            bag.swapAt(0, 1)
        }
        return bag
    }

    private func appendHistory(_ id: UUID, into history: inout [UUID]) {
        history.append(id)
        if history.count > Self.maxHistoryCount {
            history.removeFirst(history.count - Self.maxHistoryCount)
        }
    }

    private static func activePlaylistsBySlot(from doc: PlaylistsDocument) -> [PlaylistSlot: WallpaperPlaylist] {
        let playlistsByID = Dictionary(
            doc.playlists.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var result: [PlaylistSlot: WallpaperPlaylist] = [:]
        if let combinedID = doc.activeCombinedPlaylistID,
           let combined = playlistsByID[combinedID] {
            result[.combined] = combined
            return result
        }
        if let desktopID = doc.activeDesktopOnlyPlaylistID,
           let desktop = playlistsByID[desktopID] {
            result[.desktopOnly] = desktop
        }
        if let lockID = doc.activeLockScreenOnlyPlaylistID,
           let lock = playlistsByID[lockID] {
            result[.lockScreenOnly] = lock
        }
        return result
    }

    private static func availableItemsByID(from items: [WallpaperItem]) -> [UUID: WallpaperItem] {
        var result: [UUID: WallpaperItem] = [:]
        for item in items where item.availability == .available {
            result[item.id] = item
        }
        return result
    }

    private static func resolvePlayable(
        for playlist: WallpaperPlaylist,
        availableByID: [UUID: WallpaperItem]
    ) -> (orderedIDs: [UUID], byID: [UUID: WallpaperItem]) {
        var seen = Set<UUID>()
        var orderedIDs: [UUID] = []
        var byID: [UUID: WallpaperItem] = [:]
        for id in playlist.wallpaperIDs where seen.insert(id).inserted {
            if let item = availableByID[id] {
                orderedIDs.append(id)
                byID[id] = item
            }
        }
        return (orderedIDs, byID)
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
