import Foundation
import Testing
@testable import WallspaceCore

private final class TestClock: @unchecked Sendable {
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

private final class TestWakeObserver: SystemWakeObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?
    private var startCount = 0
    private var stopCount = 0

    func start(onWake: @escaping @Sendable () -> Void) {
        lock.lock()
        startCount += 1
        handler = onWake
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stopCount += 1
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

private final class TestAppearanceObserver: SystemAppearanceObserving, @unchecked Sendable {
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

private final class TestControllableSleeper: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let duration: TimeInterval
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var waiters: [Waiter] = []
    private var recordedDurations: [TimeInterval] = []
    private var arrivalSignals: [CheckedContinuation<Void, Never>] = []

    func sleep(_ duration: TimeInterval) async throws {
        try Task.checkCancellation()
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let signals = registerWaiter(id: waiterID, duration: duration, continuation: continuation)
                for signal in signals {
                    signal.resume()
                }
            }
        } onCancel: {
            cancelWaiter(id: waiterID)
        }
    }

    private func registerWaiter(
        id: UUID,
        duration: TimeInterval,
        continuation: CheckedContinuation<Void, any Error>
    ) -> [CheckedContinuation<Void, Never>] {
        lock.lock()
        if Task.isCancelled {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return []
        }
        recordedDurations.append(duration)
        waiters.append(Waiter(id: id, duration: duration, continuation: continuation))
        let signals = arrivalSignals
        arrivalSignals.removeAll()
        lock.unlock()
        return signals
    }

    func waitForSleepCall(atLeast count: Int) async {
        while true {
            let ready: Bool = {
                lock.lock()
                defer { lock.unlock() }
                return recordedDurations.count >= count
            }()
            if ready {
                return
            }
            await withCheckedContinuation { continuation in
                lock.lock()
                if recordedDurations.count >= count {
                    lock.unlock()
                    continuation.resume()
                } else {
                    arrivalSignals.append(continuation)
                    lock.unlock()
                }
            }
        }
    }

    func resumeNextWaiter() -> Bool {
        let waiter: Waiter?
        lock.lock()
        waiter = waiters.isEmpty ? nil : waiters.removeFirst()
        lock.unlock()
        guard let waiter else { return false }
        waiter.continuation.resume()
        return true
    }

    func durations() -> [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return recordedDurations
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

private final class TestEventRecorder<Event: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Event] = []
    private var waiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func append(_ event: Event) {
        var ready: [CheckedContinuation<Void, Never>] = []
        lock.lock()
        items.append(event)
        let count = items.count
        var pending: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in waiters {
            if count >= waiter.target {
                ready.append(waiter.continuation)
            } else {
                pending.append(waiter)
            }
        }
        waiters = pending
        lock.unlock()
        for continuation in ready {
            continuation.resume()
        }
    }

    func all() -> [Event] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    func waitUntilCount(atLeast target: Int) async {
        let alreadyMet: Bool = {
            lock.lock()
            defer { lock.unlock() }
            return items.count >= target
        }()
        if alreadyMet {
            return
        }
        await withCheckedContinuation { continuation in
            lock.lock()
            if items.count >= target {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append((target: target, continuation: continuation))
                lock.unlock()
            }
        }
    }
}

private final class ScriptedShuffler: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [[UUID]]

    init(sequences: [[UUID]]) {
        self.queue = sequences
    }

    func shuffle(_ input: [UUID]) -> [UUID] {
        lock.lock()
        defer { lock.unlock() }
        guard !queue.isEmpty else {
            return input.reversed()
        }
        return queue.removeFirst()
    }
}

private struct TestMetadataProbe: MediaMetadataProbing {
    func probe(url: URL) async throws -> WallpaperMetadata {
        WallpaperMetadata(width: 1920, height: 1080, fileSizeBytes: 1024)
    }
}

private final class FakeAutomationApplyHandler: AutomationApplyHandling, @unchecked Sendable {
    let desktopApplies = TestEventRecorder<WallpaperItem>()
    let lockScreenApplies = TestEventRecorder<WallpaperItem>()
    let snapshots = TestEventRecorder<AutomationStatusSnapshot>()

    func applyAutomatedDesktop(_ item: WallpaperItem) async {
        desktopApplies.append(item)
    }

    func applyAutomatedLockScreen(_ item: WallpaperItem) async {
        lockScreenApplies.append(item)
    }

    func automationStatusDidChange(_ snapshot: AutomationStatusSnapshot) async {
        snapshots.append(snapshot)
    }
}

@Suite("PlaylistPlaybackController and AutomationArbiter Tests")
struct PlaylistAndArbiterTests {
    private struct TestHarness {
        let baseURL: URL
        let paths: StoragePaths
        let logger: AppLogger
        let persistence: PersistenceStore
        let stateStore: AppStateStore
        let playlistsStore: PlaylistsStore
        let libraryStore: LocalLibraryStore
    }

    private func makeHarness() throws -> TestHarness {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspacePlaylistArbiterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()

        let logger = AppLogger(logFileURL: paths.logFileURL)
        let persistence = PersistenceStore(paths: paths, logger: logger)
        let stateStore = AppStateStore(paths: paths, persistence: persistence)
        let playlistsStore = PlaylistsStore(paths: paths, persistence: persistence)
        let libraryStore = LocalLibraryStore(
            paths: paths,
            persistence: persistence,
            metadataProbe: TestMetadataProbe(),
            logger: logger
        )
        return TestHarness(
            baseURL: baseURL,
            paths: paths,
            logger: logger,
            persistence: persistence,
            stateStore: stateStore,
            playlistsStore: playlistsStore,
            libraryStore: libraryStore
        )
    }

    private func registerWallpaper(
        in harness: TestHarness,
        filename: String,
        title: String
    ) async throws -> WallpaperItem {
        let fileURL = harness.paths.startersDirectory.appendingPathComponent(filename, isDirectory: false)
        try Data("stub-image".utf8).write(to: fileURL)
        return try await harness.libraryStore.registerStarter(
            fileURL: fileURL,
            title: title,
            category: "Nature",
            tags: [],
            isExclusive: false,
            isLockscreenExclusive: false
        )
    }

    private static func makeNewYorkCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private static func makeDate(
        hour: Int,
        minute: Int,
        calendar: Calendar
    ) -> Date {
        let components = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: 2026,
            month: 6,
            day: 15,
            hour: hour,
            minute: minute,
            second: 0
        )
        return calendar.date(from: components)!
    }

    @Test("Playlist sequential rotation, history walking, and shuffle bag avoiding consecutive repeats")
    func testPlaylistSequentialAndShuffleRotationWithNoImmediateRepeat() async throws {
        let harness = try makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.baseURL) }

        let w1 = try await registerWallpaper(in: harness, filename: "one.jpg", title: "One")
        let w2 = try await registerWallpaper(in: harness, filename: "two.jpg", title: "Two")
        let w3 = try await registerWallpaper(in: harness, filename: "three.jpg", title: "Three")

        let sequential = try await harness.playlistsStore.createPlaylist(
            name: "Sequential",
            wallpaperIDs: [w1.id, w2.id, w3.id],
            rotationInterval: .fiveMinutes,
            isShuffleEnabled: false
        )
        let shuffled = try await harness.playlistsStore.createPlaylist(
            name: "Shuffled",
            wallpaperIDs: [w1.id, w2.id, w3.id],
            rotationInterval: .fifteenMinutes,
            isShuffleEnabled: true
        )

        let sleeper = TestControllableSleeper()
        let scriptedShuffler = ScriptedShuffler(sequences: [
            [w1.id, w2.id, w3.id],
            [w3.id, w1.id, w2.id]
        ])
        let events = TestEventRecorder<PlaylistRotationEvent>()

        let controller = PlaylistPlaybackController(
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            sleep: { duration in
                try await sleeper.sleep(duration)
            },
            shuffler: { ids in
                scriptedShuffler.shuffle(ids)
            },
            logger: harness.logger
        )

        await controller.start { event in
            events.append(event)
        }
        #expect(events.all().isEmpty)

        // Sequential activation immediately emits w1 and arms 5-minute sleep.
        try await controller.activate(playlistID: sequential.id, for: .desktopOnly)
        await events.waitUntilCount(atLeast: 1)
        await sleeper.waitForSleepCall(atLeast: 1)
        #expect(sleeper.durations().last == 300.0)
        #expect(events.all().last == PlaylistRotationEvent(
            slot: .desktopOnly,
            playlistID: sequential.id,
            item: w1,
            applyToDesktop: true,
            applyToLockScreen: false
        ))

        // Timed ticks walk sequential order w2 -> w3 -> w1.
        #expect(sleeper.resumeNextWaiter() == true)
        await events.waitUntilCount(atLeast: 2)
        await sleeper.waitForSleepCall(atLeast: 2)
        #expect(events.all().last?.item.id == w2.id)

        #expect(sleeper.resumeNextWaiter() == true)
        await events.waitUntilCount(atLeast: 3)
        await sleeper.waitForSleepCall(atLeast: 3)
        #expect(events.all().last?.item.id == w3.id)

        #expect(sleeper.resumeNextWaiter() == true)
        await events.waitUntilCount(atLeast: 4)
        await sleeper.waitForSleepCall(atLeast: 4)
        #expect(events.all().last?.item.id == w1.id)

        // Previous walks back through history stack: w1 -> w3 -> w2.
        let prev1 = await controller.previous(slot: .desktopOnly)
        #expect(prev1?.item.id == w3.id)
        await sleeper.waitForSleepCall(atLeast: 5)
        let prev2 = await controller.previous(slot: .desktopOnly)
        #expect(prev2?.item.id == w2.id)
        await sleeper.waitForSleepCall(atLeast: 6)
        let nextAfterPrev = await controller.next(slot: .desktopOnly)
        #expect(nextAfterPrev?.item.id == w3.id)
        await sleeper.waitForSleepCall(atLeast: 7)

        // Activate shuffled playlist: cycle 1 is [w1, w2, w3]; cycle 2 starts with w3 so swap avoids repeating w3.
        try await controller.activate(playlistID: shuffled.id, for: .desktopOnly)
        await events.waitUntilCount(atLeast: 8)
        let shuffleStartIndex = events.all().count - 1
        #expect(events.all()[shuffleStartIndex].item.id == w1.id)

        await sleeper.waitForSleepCall(atLeast: 8)
        #expect(sleeper.durations().last == 900.0)

        for step in 1...5 {
            #expect(sleeper.resumeNextWaiter() == true)
            await events.waitUntilCount(atLeast: shuffleStartIndex + 1 + step)
            await sleeper.waitForSleepCall(atLeast: 8 + step)
        }

        let shuffleSequence = events.all()[shuffleStartIndex...].map(\.item.id)
        // Cycle 1: [w1, w2, w3]. Cycle 2: scripted [w3, w1, w2] becomes [w1, w3, w2].
        #expect(shuffleSequence == [w1.id, w2.id, w3.id, w1.id, w3.id, w2.id])
        for index in 1..<shuffleSequence.count {
            #expect(shuffleSequence[index] != shuffleSequence[index - 1])
        }

        // Previous in shuffle mode walks history back from w2 -> w3 -> w1.
        let shufflePrev1 = await controller.previous(slot: .desktopOnly)
        #expect(shufflePrev1?.item.id == w3.id)
        let shufflePrev2 = await controller.previous(slot: .desktopOnly)
        #expect(shufflePrev2?.item.id == w1.id)

        await controller.stopAll()
        for _ in 0..<20 {
            if sleeper.activeWaiterCount() == 0 { break }
            await Task.yield()
        }
        #expect(sleeper.activeWaiterCount() == 0)
    }

    @Test("Playlist skips offline items and handles all-offline playlists cleanly without infinite loops")
    func testPlaylistSkipsOfflineItemsAndHandlesAllOfflineCleanly() async throws {
        let harness = try makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.baseURL) }

        let watchedRoot = harness.baseURL.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: watchedRoot, withIntermediateDirectories: true)
        let fileA = watchedRoot.appendingPathComponent("alpha.jpg")
        let fileB = watchedRoot.appendingPathComponent("beta.jpg")
        let fileC = watchedRoot.appendingPathComponent("gamma.jpg")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)
        try Data("c".utf8).write(to: fileC)

        let scanned = await harness.libraryStore.scanWatchedFolders([watchedRoot])
        let byTitle = Dictionary(uniqueKeysWithValues: scanned.map { ($0.title, $0) })
        let wA = try #require(byTitle["Alpha"])
        let wB = try #require(byTitle["Beta"])
        let wC = try #require(byTitle["Gamma"])

        let playlist = try await harness.playlistsStore.createPlaylist(
            name: "Watched Mix",
            wallpaperIDs: [wA.id, wB.id, wC.id],
            rotationInterval: .fiveMinutes,
            isShuffleEnabled: false
        )

        let sleeper = TestControllableSleeper()
        let events = TestEventRecorder<PlaylistRotationEvent>()
        let controller = PlaylistPlaybackController(
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            sleep: { duration in
                try await sleeper.sleep(duration)
            },
            logger: harness.logger
        )

        await controller.start { event in
            events.append(event)
        }
        try await controller.activate(playlistID: playlist.id, for: .desktopOnly)
        await events.waitUntilCount(atLeast: 1)
        await sleeper.waitForSleepCall(atLeast: 1)
        #expect(events.all().last?.item.id == wA.id)

        // Mark middle item Beta offline.
        try FileManager.default.removeItem(at: fileB)
        _ = await harness.libraryStore.scanWatchedFolders([watchedRoot])
        await controller.syncWithStores()

        let stateAfterMiddleOffline = try #require(await controller.runtimeStates()[.desktopOnly])
        #expect(stateAfterMiddleOffline.playableCount == 2)
        #expect(stateAfterMiddleOffline.isEffectivelyRotatingDesktop == true)

        #expect(sleeper.resumeNextWaiter() == true)
        await events.waitUntilCount(atLeast: 2)
        await sleeper.waitForSleepCall(atLeast: 2)
        #expect(events.all().last?.item.id == wC.id)

        // Mark ALL remaining items offline.
        try FileManager.default.removeItem(at: fileA)
        try FileManager.default.removeItem(at: fileC)
        _ = await harness.libraryStore.scanWatchedFolders([watchedRoot])
        await controller.syncWithStores()

        let allOfflineState = try #require(await controller.runtimeStates()[.desktopOnly])
        #expect(allOfflineState.playableCount == 0)
        #expect(allOfflineState.isEffectivelyRotatingDesktop == false)

        for _ in 0..<20 {
            if sleeper.activeWaiterCount() == 0 { break }
            await Task.yield()
        }
        #expect(sleeper.activeWaiterCount() == 0)
        #expect(await controller.next(slot: .desktopOnly) == nil)
        #expect(await controller.previous(slot: .desktopOnly) == nil)

        // Restore Beta online and resync: controller recovers cleanly and resumes rotating.
        try Data("b-restored".utf8).write(to: fileB)
        _ = await harness.libraryStore.scanWatchedFolders([watchedRoot])
        await controller.syncWithStores()

        let recoveredState = try #require(await controller.runtimeStates()[.desktopOnly])
        #expect(recoveredState.playableCount == 1)
        #expect(recoveredState.isEffectivelyRotatingDesktop == true)
        await sleeper.waitForSleepCall(atLeast: 3)

        #expect(sleeper.resumeNextWaiter() == true)
        await events.waitUntilCount(atLeast: 3)
        #expect(events.all().last?.item.id == wB.id)

        try await controller.stopSlot(.desktopOnly)
        await controller.stopAll()

        // Verify offline skipping in shuffle mode without calling syncWithStores() first.
        try Data("a-restored".utf8).write(to: fileA)
        try Data("c-restored".utf8).write(to: fileC)
        _ = await harness.libraryStore.scanWatchedFolders([watchedRoot])

        let shuffledMix = try await harness.playlistsStore.createPlaylist(
            name: "Shuffled Watched Mix",
            wallpaperIDs: [wA.id, wB.id, wC.id],
            rotationInterval: .fiveMinutes,
            isShuffleEnabled: true
        )
        let shuffleSleeper = TestControllableSleeper()
        let shuffleShuffler = ScriptedShuffler(sequences: [
            [wA.id, wB.id, wC.id],
            [wC.id, wA.id, wB.id]
        ])
        let shuffleEvents = TestEventRecorder<PlaylistRotationEvent>()
        let shuffleController = PlaylistPlaybackController(
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            sleep: { try await shuffleSleeper.sleep($0) },
            shuffler: { shuffleShuffler.shuffle($0) },
            logger: harness.logger
        )
        await shuffleController.start { event in
            shuffleEvents.append(event)
        }
        try await shuffleController.activate(playlistID: shuffledMix.id, for: .desktopOnly)
        await shuffleEvents.waitUntilCount(atLeast: 1)
        await shuffleSleeper.waitForSleepCall(atLeast: 1)
        #expect(shuffleEvents.all().last?.item.id == wA.id)

        // Mark Beta offline in library; shuffle bag [wB, wC] must skip wB and emit wC on tick.
        try FileManager.default.removeItem(at: fileB)
        _ = await harness.libraryStore.scanWatchedFolders([watchedRoot])
        #expect(shuffleSleeper.resumeNextWaiter() == true)
        await shuffleEvents.waitUntilCount(atLeast: 2)
        await shuffleSleeper.waitForSleepCall(atLeast: 2)
        #expect(shuffleEvents.all().last?.item.id == wC.id)

        // Mark remaining items offline; next tick stops cleanly with zero infinite loops.
        try FileManager.default.removeItem(at: fileA)
        try FileManager.default.removeItem(at: fileC)
        _ = await harness.libraryStore.scanWatchedFolders([watchedRoot])
        #expect(shuffleSleeper.resumeNextWaiter() == true)
        for _ in 0..<40 {
            if await shuffleController.runtimeStates()[.desktopOnly]?.playableCount == 0 {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(shuffleSleeper.activeWaiterCount() == 0)
        let shuffleAllOffline = try #require(await shuffleController.runtimeStates()[.desktopOnly])
        #expect(shuffleAllOffline.playableCount == 0)
        #expect(shuffleAllOffline.isEffectivelyRotatingDesktop == false)

        await shuffleController.stopAll()
    }

    @Test("Arbiter enforces per-target mutual exclusion while permitting split-target simultaneous operation")
    func testArbiterMutualExclusionAndSplitTargetSimultaneousOperation() async throws {
        let harness = try makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.baseURL) }

        let dayWP = try await registerWallpaper(in: harness, filename: "day.jpg", title: "Day")
        let nightWP = try await registerWallpaper(in: harness, filename: "night.jpg", title: "Night")
        let lightWP = try await registerWallpaper(in: harness, filename: "light.jpg", title: "Light")
        let darkWP = try await registerWallpaper(in: harness, filename: "dark.jpg", title: "Dark")

        let calendar = Self.makeNewYorkCalendar()
        let clock = TestClock(Self.makeDate(hour: 10, minute: 0, calendar: calendar))
        let wakeObserver = TestWakeObserver()
        let dayNightSleeper = TestControllableSleeper()
        let appearanceObserver = TestAppearanceObserver(initialMode: .dark)
        let playlistSleeper = TestControllableSleeper()

        let dayNightScheduler = DayNightScheduler(
            now: { clock.now() },
            calendar: calendar,
            wakeObserver: wakeObserver,
            sleep: { try await dayNightSleeper.sleep($0) },
            logger: harness.logger
        )
        let lightDarkController = LightDarkController(
            observer: appearanceObserver,
            logger: harness.logger
        )
        let playlistController = PlaylistPlaybackController(
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            sleep: { try await playlistSleeper.sleep($0) },
            logger: harness.logger
        )
        let arbiter = AutomationArbiter(
            stateStore: harness.stateStore,
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            playlistController: playlistController,
            dayNightScheduler: dayNightScheduler,
            lightDarkController: lightDarkController,
            logger: harness.logger
        )

        let handler = FakeAutomationApplyHandler()
        await arbiter.start(applyHandler: handler)

        // Enable Day/Night on Desktop ONLY and Light/Dark on Lock Screen ONLY.
        let dayNightDesktopOnly = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: dayWP.id,
            nightWallpaperID: nightWP.id,
            dayStartMinutes: 420,
            nightStartMinutes: 1140,
            applyToDesktop: true,
            applyToLockScreen: false
        )
        let lightDarkLockOnly = LightDarkConfig(
            isEnabled: true,
            lightWallpaperID: lightWP.id,
            darkWallpaperID: darkWP.id,
            applyToDesktop: false,
            applyToLockScreen: true
        )

        _ = try await arbiter.updateDayNightConfig(dayNightDesktopOnly)
        let splitSnapshot = try await arbiter.updateLightDarkConfig(lightDarkLockOnly)

        #expect(splitSnapshot.dayNightConfig == dayNightDesktopOnly)
        #expect(splitSnapshot.lightDarkConfig == lightDarkLockOnly)
        #expect(splitSnapshot.desktopClaimedByScheduler == .dayNight)
        #expect(splitSnapshot.lockScreenClaimedByScheduler == .lightDark)
        #expect(handler.desktopApplies.all().last?.id == dayWP.id)
        #expect(handler.lockScreenApplies.all().last?.id == darkWP.id)

        // Appearance change applies ONLY to Lock Screen while Day/Night stays active on Desktop.
        let desktopCountBeforeAppearance = handler.desktopApplies.all().count
        appearanceObserver.setModeAndNotify(.light)
        await handler.lockScreenApplies.waitUntilCount(atLeast: 2)
        #expect(handler.lockScreenApplies.all().last?.id == lightWP.id)
        #expect(handler.desktopApplies.all().count == desktopCountBeforeAppearance)

        // Invalid Day/Night config throws without clobbering existing Day/Night or Light/Dark.
        let invalidDayNight = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: dayWP.id,
            nightWallpaperID: nightWP.id,
            dayStartMinutes: 600,
            nightStartMinutes: 600,
            applyToDesktop: true,
            applyToLockScreen: true
        )
        await #expect(throws: DayNightScheduleError.invalidStartMinutes(day: 600, night: 600)) {
            _ = try await arbiter.updateDayNightConfig(invalidDayNight)
        }
        let persistedAfterInvalid = await harness.stateStore.currentState()
        #expect(persistedAfterInvalid.dayNight == dayNightDesktopOnly)
        #expect(persistedAfterInvalid.lightDark == lightDarkLockOnly)

        // Enabling Day/Night on BOTH targets automatically turns off Light/Dark completely.
        let dayNightBoth = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: dayWP.id,
            nightWallpaperID: nightWP.id,
            dayStartMinutes: 420,
            nightStartMinutes: 1140,
            applyToDesktop: true,
            applyToLockScreen: true
        )
        let overrideSnapshot = try await arbiter.updateDayNightConfig(dayNightBoth)
        #expect(overrideSnapshot.lightDarkConfig.applyToDesktop == false)
        #expect(overrideSnapshot.lightDarkConfig.applyToLockScreen == false)
        #expect(overrideSnapshot.lightDarkConfig.isEnabled == false)
        #expect(overrideSnapshot.desktopClaimedByScheduler == .dayNight)
        #expect(overrideSnapshot.lockScreenClaimedByScheduler == .dayNight)
        #expect(appearanceObserver.isObserving() == false)

        let lockCountAfterOverride = handler.lockScreenApplies.all().count
        appearanceObserver.setModeAndNotify(.dark)
        try await Task.sleep(for: .milliseconds(25))
        #expect(handler.lockScreenApplies.all().count == lockCountAfterOverride)

        // Symmetric override: enabling Light/Dark on Desktop ONLY leaves Day/Night active on Lock Screen.
        let lightDarkDesktopOnly = LightDarkConfig(
            isEnabled: true,
            lightWallpaperID: lightWP.id,
            darkWallpaperID: darkWP.id,
            applyToDesktop: true,
            applyToLockScreen: false
        )
        let symmetricSplit = try await arbiter.updateLightDarkConfig(lightDarkDesktopOnly)
        #expect(symmetricSplit.dayNightConfig.applyToDesktop == false)
        #expect(symmetricSplit.dayNightConfig.applyToLockScreen == true)
        #expect(symmetricSplit.dayNightConfig.isEnabled == true)
        #expect(symmetricSplit.desktopClaimedByScheduler == .lightDark)
        #expect(symmetricSplit.lockScreenClaimedByScheduler == .dayNight)
        #expect(handler.desktopApplies.all().last?.id == darkWP.id)

        // Enabling Light/Dark on BOTH turns off Day/Night completely.
        let lightDarkBoth = LightDarkConfig(
            isEnabled: true,
            lightWallpaperID: lightWP.id,
            darkWallpaperID: darkWP.id,
            applyToDesktop: true,
            applyToLockScreen: true
        )
        let lightDarkAllSnapshot = try await arbiter.updateLightDarkConfig(lightDarkBoth)
        #expect(lightDarkAllSnapshot.dayNightConfig.applyToDesktop == false)
        #expect(lightDarkAllSnapshot.dayNightConfig.applyToLockScreen == false)
        #expect(lightDarkAllSnapshot.dayNightConfig.isEnabled == false)
        #expect(wakeObserver.isObserving() == false)

        await arbiter.stopAll()
    }

    @Test("Combined playlist pauses Desktop when Desktop is claimed by scheduler while Lock Screen continues")
    func testCombinedPlaylistPartialPauseWhenDesktopClaimedByScheduler() async throws {
        let harness = try makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.baseURL) }

        let p1 = try await registerWallpaper(in: harness, filename: "p1.jpg", title: "P1")
        let p2 = try await registerWallpaper(in: harness, filename: "p2.jpg", title: "P2")
        let p3 = try await registerWallpaper(in: harness, filename: "p3.jpg", title: "P3")
        let dayWP = try await registerWallpaper(in: harness, filename: "day.jpg", title: "Day")
        let nightWP = try await registerWallpaper(in: harness, filename: "night.jpg", title: "Night")

        let combined = try await harness.playlistsStore.createPlaylist(
            name: "Combined",
            wallpaperIDs: [p1.id, p2.id, p3.id],
            rotationInterval: .fiveMinutes,
            isShuffleEnabled: false
        )

        let calendar = Self.makeNewYorkCalendar()
        let clock = TestClock(Self.makeDate(hour: 10, minute: 0, calendar: calendar))
        let dayNightSleeper = TestControllableSleeper()
        let playlistSleeper = TestControllableSleeper()

        let arbiter = AutomationArbiter(
            stateStore: harness.stateStore,
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            playlistController: PlaylistPlaybackController(
                playlistsStore: harness.playlistsStore,
                libraryStore: harness.libraryStore,
                sleep: { try await playlistSleeper.sleep($0) },
                logger: harness.logger
            ),
            dayNightScheduler: DayNightScheduler(
                now: { clock.now() },
                calendar: calendar,
                wakeObserver: TestWakeObserver(),
                sleep: { try await dayNightSleeper.sleep($0) },
                logger: harness.logger
            ),
            lightDarkController: LightDarkController(
                observer: TestAppearanceObserver(initialMode: .light),
                logger: harness.logger
            ),
            logger: harness.logger
        )

        let handler = FakeAutomationApplyHandler()
        await arbiter.start(applyHandler: handler)

        _ = try await arbiter.activatePlaylist(combined.id, for: .combined)
        await playlistSleeper.waitForSleepCall(atLeast: 1)
        #expect(handler.desktopApplies.all().map(\.id) == [p1.id])
        #expect(handler.lockScreenApplies.all().map(\.id) == [p1.id])

        // Claim Desktop only via Day/Night scheduler.
        let dayNightDesktop = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: dayWP.id,
            nightWallpaperID: nightWP.id,
            dayStartMinutes: 420,
            nightStartMinutes: 1140,
            applyToDesktop: true,
            applyToLockScreen: false
        )
        let claimedSnapshot = try await arbiter.updateDayNightConfig(dayNightDesktop)
        let slotState = try #require(claimedSnapshot.activeSlots[.combined])
        #expect(slotState.isDesktopPausedByScheduler == true)
        #expect(slotState.isLockScreenPausedByScheduler == false)
        #expect(slotState.isEffectivelyRotatingDesktop == false)
        #expect(slotState.isEffectivelyRotatingLockScreen == true)
        #expect(handler.desktopApplies.all().last?.id == dayWP.id)

        // Next rotation tick must apply p2 ONLY to Lock Screen, NOT Desktop.
        let desktopCountBeforeTick = handler.desktopApplies.all().count
        #expect(playlistSleeper.resumeNextWaiter() == true)
        await handler.lockScreenApplies.waitUntilCount(atLeast: 2)
        await playlistSleeper.waitForSleepCall(atLeast: 2)

        #expect(handler.lockScreenApplies.all().last?.id == p2.id)
        #expect(handler.desktopApplies.all().count == desktopCountBeforeTick)

        // Stepping next manually also targets ONLY Lock Screen while Desktop is scheduler-claimed.
        _ = await arbiter.stepNextPlaylist(slot: .combined)
        await playlistSleeper.waitForSleepCall(atLeast: 3)
        #expect(handler.lockScreenApplies.all().last?.id == p3.id)
        #expect(handler.desktopApplies.all().count == desktopCountBeforeTick)

        // Releasing Day/Night restores Desktop rotation on the combined slot cleanly.
        let released = try await arbiter.updateDayNightConfig(DayNightConfig(isEnabled: false))
        let releasedSlot = try #require(released.activeSlots[.combined])
        #expect(releasedSlot.isDesktopPausedByScheduler == false)
        #expect(releasedSlot.isEffectivelyRotatingDesktop == true)
        #expect(releasedSlot.isEffectivelyRotatingLockScreen == true)

        #expect(playlistSleeper.resumeNextWaiter() == true)
        await handler.desktopApplies.waitUntilCount(atLeast: desktopCountBeforeTick + 1)
        await playlistSleeper.waitForSleepCall(atLeast: 4)
        #expect(handler.desktopApplies.all().last?.id == p1.id)
        #expect(handler.lockScreenApplies.all().last?.id == p1.id)

        // Symmetric case: Lock Screen claimed by Light/Dark ONLY pauses Lock Screen while Desktop continues.
        let lightWP = try await registerWallpaper(in: harness, filename: "light.jpg", title: "Light")
        let lockClaimed = try await arbiter.updateLightDarkConfig(LightDarkConfig(
            isEnabled: true,
            lightWallpaperID: lightWP.id,
            darkWallpaperID: lightWP.id,
            applyToDesktop: false,
            applyToLockScreen: true
        ))
        let lockClaimedSlot = try #require(lockClaimed.activeSlots[.combined])
        #expect(lockClaimedSlot.isDesktopPausedByScheduler == false)
        #expect(lockClaimedSlot.isLockScreenPausedByScheduler == true)
        #expect(lockClaimedSlot.isEffectivelyRotatingDesktop == true)
        #expect(lockClaimedSlot.isEffectivelyRotatingLockScreen == false)
        #expect(handler.lockScreenApplies.all().last?.id == lightWP.id)

        let lockCountBeforeTick = handler.lockScreenApplies.all().count
        let desktopCountBeforeLockClaimedTick = handler.desktopApplies.all().count
        #expect(playlistSleeper.resumeNextWaiter() == true)
        await handler.desktopApplies.waitUntilCount(atLeast: desktopCountBeforeLockClaimedTick + 1)
        await playlistSleeper.waitForSleepCall(atLeast: 5)
        #expect(handler.desktopApplies.all().last?.id == p2.id)
        #expect(handler.lockScreenApplies.all().count == lockCountBeforeTick)

        await arbiter.stopAll()
    }

    @Test("Manual apply semantics pause targeted slots without discarding them and Next resumes manual pause")
    func testManualApplySemanticsAndNextResumesManualPause() async throws {
        let harness = try makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.baseURL) }

        let p1 = try await registerWallpaper(in: harness, filename: "p1.jpg", title: "P1")
        let p2 = try await registerWallpaper(in: harness, filename: "p2.jpg", title: "P2")
        let p3 = try await registerWallpaper(in: harness, filename: "p3.jpg", title: "P3")
        let dayWP = try await registerWallpaper(in: harness, filename: "day.jpg", title: "Day")
        let nightWP = try await registerWallpaper(in: harness, filename: "night.jpg", title: "Night")

        let desktopPlaylist = try await harness.playlistsStore.createPlaylist(
            name: "Desktop Playlist",
            wallpaperIDs: [p1.id, p2.id, p3.id],
            rotationInterval: .fiveMinutes,
            isShuffleEnabled: false
        )
        let lockPlaylist = try await harness.playlistsStore.createPlaylist(
            name: "Lock Playlist",
            wallpaperIDs: [p1.id, p2.id],
            rotationInterval: .fiveMinutes,
            isShuffleEnabled: false
        )

        let calendar = Self.makeNewYorkCalendar()
        let clock = TestClock(Self.makeDate(hour: 10, minute: 0, calendar: calendar))
        let dayNightSleeper = TestControllableSleeper()
        let playlistSleeper = TestControllableSleeper()

        let arbiter = AutomationArbiter(
            stateStore: harness.stateStore,
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            playlistController: PlaylistPlaybackController(
                playlistsStore: harness.playlistsStore,
                libraryStore: harness.libraryStore,
                sleep: { try await playlistSleeper.sleep($0) },
                logger: harness.logger
            ),
            dayNightScheduler: DayNightScheduler(
                now: { clock.now() },
                calendar: calendar,
                wakeObserver: TestWakeObserver(),
                sleep: { try await dayNightSleeper.sleep($0) },
                logger: harness.logger
            ),
            lightDarkController: LightDarkController(
                observer: TestAppearanceObserver(initialMode: .light),
                logger: harness.logger
            ),
            logger: harness.logger
        )

        let handler = FakeAutomationApplyHandler()
        await arbiter.start(applyHandler: handler)

        _ = try await arbiter.activatePlaylist(desktopPlaylist.id, for: .desktopOnly)
        await playlistSleeper.waitForSleepCall(atLeast: 1)

        // Single-display manual apply does NOT pause playlist rotation.
        let afterSingle = await arbiter.handleManualApplyToSingleDisplay(displayID: "display-2")
        let singleState = try #require(afterSingle.activeSlots[.desktopOnly])
        #expect(singleState.isDesktopPausedByManualApply == false)
        #expect(singleState.isEffectivelyRotatingDesktop == true)
        #expect(playlistSleeper.activeWaiterCount() == 1)

        // Manual apply to all displays pauses Desktop playlist rotation without discarding it.
        let afterAll = await arbiter.handleManualApplyToAllDisplays()
        let pausedState = try #require(afterAll.activeSlots[.desktopOnly])
        #expect(pausedState.isDesktopPausedByManualApply == true)
        #expect(pausedState.isEffectivelyRotatingDesktop == false)
        #expect(await harness.playlistsStore.activePlaylistID(for: .desktopOnly) == desktopPlaylist.id)

        for _ in 0..<20 {
            if playlistSleeper.activeWaiterCount() == 0 { break }
            await Task.yield()
        }
        #expect(playlistSleeper.activeWaiterCount() == 0)

        // Clicking Next resumes manual pause, applies p2, and re-arms timer.
        let afterNext = await arbiter.stepNextPlaylist(slot: .desktopOnly)
        let resumedState = try #require(afterNext.activeSlots[.desktopOnly])
        #expect(resumedState.isDesktopPausedByManualApply == false)
        #expect(resumedState.isEffectivelyRotatingDesktop == true)
        #expect(resumedState.currentWallpaperID == p2.id)
        #expect(handler.desktopApplies.all().last?.id == p2.id)
        await playlistSleeper.waitForSleepCall(atLeast: 2)

        // Manual apply to Lock Screen pauses Lock Screen playlist without discarding it, and Previous resumes it.
        _ = try await arbiter.activatePlaylist(lockPlaylist.id, for: .lockScreenOnly)
        await playlistSleeper.waitForSleepCall(atLeast: 3)
        #expect(handler.lockScreenApplies.all().last?.id == p1.id)

        let afterLockManual = await arbiter.handleManualApplyToLockScreen()
        let lockPausedState = try #require(afterLockManual.activeSlots[.lockScreenOnly])
        #expect(lockPausedState.isLockScreenPausedByManualApply == true)
        #expect(lockPausedState.isEffectivelyRotatingLockScreen == false)
        #expect(await harness.playlistsStore.activePlaylistID(for: .lockScreenOnly) == lockPlaylist.id)

        let afterLockPrev = await arbiter.stepPreviousPlaylist(slot: .lockScreenOnly)
        let lockResumedState = try #require(afterLockPrev.activeSlots[.lockScreenOnly])
        #expect(lockResumedState.isLockScreenPausedByManualApply == false)
        #expect(lockResumedState.isEffectivelyRotatingLockScreen == true)
        #expect(handler.lockScreenApplies.all().last?.id == p2.id)

        // Manual apply to all displays temporarily overrides Day/Night until next boundary event.
        _ = try await arbiter.updateDayNightConfig(DayNightConfig(
            isEnabled: true,
            dayWallpaperID: dayWP.id,
            nightWallpaperID: nightWP.id,
            dayStartMinutes: 420,
            nightStartMinutes: 1140,
            applyToDesktop: true,
            applyToLockScreen: false
        ))
        await dayNightSleeper.waitForSleepCall(atLeast: 1)
        #expect(handler.desktopApplies.all().last?.id == dayWP.id)

        let afterManualWithDayNight = await arbiter.handleManualApplyToAllDisplays()
        #expect(afterManualWithDayNight.dayNightConfig.isEnabled == true)
        #expect(dayNightSleeper.activeWaiterCount() == 1)

        clock.set(Self.makeDate(hour: 19, minute: 0, calendar: calendar))
        let countBeforeBoundary = handler.desktopApplies.all().count
        #expect(dayNightSleeper.resumeNextWaiter() == true)
        await handler.desktopApplies.waitUntilCount(atLeast: countBeforeBoundary + 1)
        #expect(handler.desktopApplies.all().last?.id == nightWP.id)

        await arbiter.stopAll()
    }

    @Test("Wallpaper deletion prunes playlists and schedules, invalid persisted minutes are handled, and stopAll cleans up")
    func testWallpaperDeletionPrunesPlaylistsAndSchedulesAndStopAllCleansUp() async throws {
        let harness = try makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.baseURL) }

        let w1 = try await registerWallpaper(in: harness, filename: "w1.jpg", title: "W1")
        let w2 = try await registerWallpaper(in: harness, filename: "w2.jpg", title: "W2")
        let w3 = try await registerWallpaper(in: harness, filename: "w3.jpg", title: "W3")

        // Seed invalid persisted Day/Night minutes before start() to verify graceful handling without crash.
        _ = try await harness.stateStore.update { state in
            state.dayNight = DayNightConfig(
                isEnabled: true,
                dayWallpaperID: w2.id,
                nightWallpaperID: w3.id,
                dayStartMinutes: 500,
                nightStartMinutes: 500,
                applyToDesktop: true,
                applyToLockScreen: false
            )
        }

        let pl1 = try await harness.playlistsStore.createPlaylist(
            name: "First",
            wallpaperIDs: [w1.id, w2.id],
            rotationInterval: .fiveMinutes
        )
        let pl2 = try await harness.playlistsStore.createPlaylist(
            name: "Second",
            wallpaperIDs: [w2.id, w3.id],
            rotationInterval: .fiveMinutes
        )
        _ = try await harness.playlistsStore.setActivePlaylist(pl1.id, for: .desktopOnly)

        let calendar = Self.makeNewYorkCalendar()
        let clock = TestClock(Self.makeDate(hour: 10, minute: 0, calendar: calendar))
        let wakeObserver = TestWakeObserver()
        let dayNightSleeper = TestControllableSleeper()
        let appearanceObserver = TestAppearanceObserver(initialMode: .light)
        let playlistSleeper = TestControllableSleeper()

        let playlistController = PlaylistPlaybackController(
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            sleep: { try await playlistSleeper.sleep($0) },
            logger: harness.logger
        )
        let dayNightScheduler = DayNightScheduler(
            now: { clock.now() },
            calendar: calendar,
            wakeObserver: wakeObserver,
            sleep: { try await dayNightSleeper.sleep($0) },
            logger: harness.logger
        )
        let lightDarkController = LightDarkController(
            observer: appearanceObserver,
            logger: harness.logger
        )

        let arbiter = AutomationArbiter(
            stateStore: harness.stateStore,
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            playlistController: playlistController,
            dayNightScheduler: dayNightScheduler,
            lightDarkController: lightDarkController,
            logger: harness.logger
        )

        let handler = FakeAutomationApplyHandler()
        await arbiter.start(applyHandler: handler)

        // Start succeeded despite invalid persisted minutes, and valid updates still work.
        _ = try await arbiter.updateDayNightConfig(DayNightConfig(
            isEnabled: true,
            dayWallpaperID: w2.id,
            nightWallpaperID: w3.id,
            dayStartMinutes: 420,
            nightStartMinutes: 1140,
            applyToDesktop: true,
            applyToLockScreen: false
        ))
        _ = try await arbiter.updateLightDarkConfig(LightDarkConfig(
            isEnabled: true,
            lightWallpaperID: w2.id,
            darkWallpaperID: w1.id,
            applyToDesktop: false,
            applyToLockScreen: true
        ))
        // Keep pl1 active on desktopOnly while Desktop is scheduler-claimed so deletion sync updates playableCount.
        _ = try await arbiter.activatePlaylist(pl1.id, for: .desktopOnly)

        // Delete w2 from library and notify arbiter.
        try await harness.libraryStore.deleteItem(id: w2.id)
        let postDeleteSnapshot = try await arbiter.handleWallpaperDeleted(w2.id)

        let prunedPl1 = try #require(await harness.playlistsStore.playlist(id: pl1.id))
        let prunedPl2 = try #require(await harness.playlistsStore.playlist(id: pl2.id))
        #expect(prunedPl1.wallpaperIDs == [w1.id])
        #expect(prunedPl2.wallpaperIDs == [w3.id])

        #expect(postDeleteSnapshot.dayNightConfig.dayWallpaperID == nil)
        #expect(postDeleteSnapshot.dayNightConfig.nightWallpaperID == w3.id)
        #expect(postDeleteSnapshot.lightDarkConfig.lightWallpaperID == nil)
        #expect(postDeleteSnapshot.lightDarkConfig.darkWallpaperID == w1.id)
        #expect(postDeleteSnapshot.activeSlots[.desktopOnly]?.playableCount == 1)

        // stopAll() stops all timers and observers with zero post-stop callbacks.
        await arbiter.stopAll()

        for _ in 0..<20 {
            if dayNightSleeper.activeWaiterCount() == 0 && playlistSleeper.activeWaiterCount() == 0 {
                break
            }
            await Task.yield()
        }
        #expect(dayNightSleeper.activeWaiterCount() == 0)
        #expect(playlistSleeper.activeWaiterCount() == 0)
        #expect(wakeObserver.isObserving() == false)
        #expect(appearanceObserver.isObserving() == false)

        let desktopCountAtStop = handler.desktopApplies.all().count
        let lockCountAtStop = handler.lockScreenApplies.all().count
        let snapshotCountAtStop = handler.snapshots.all().count

        clock.set(Self.makeDate(hour: 19, minute: 0, calendar: calendar))
        wakeObserver.triggerWake()
        appearanceObserver.setModeAndNotify(.dark)
        _ = await playlistController.next(slot: .desktopOnly)
        try await Task.sleep(for: .milliseconds(25))

        #expect(handler.desktopApplies.all().count == desktopCountAtStop)
        #expect(handler.lockScreenApplies.all().count == lockCountAtStop)
        #expect(handler.snapshots.all().count == snapshotCountAtStop)
    }

    @Test("Auto-pause, resumeManualPlaylistPause, stopPlaylistSlot, mutation sync, missing scheduler target, and deinit cleanup")
    func testAutoPauseResumeStopSlotMutationSyncAndDeinitCleanup() async throws {
        let harness = try makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.baseURL) }

        let w1 = try await registerWallpaper(in: harness, filename: "w1.jpg", title: "W1")
        let w2 = try await registerWallpaper(in: harness, filename: "w2.jpg", title: "W2")

        let twoItemShuffled = try await harness.playlistsStore.createPlaylist(
            name: "Two Item Shuffled",
            wallpaperIDs: [w1.id, w2.id],
            rotationInterval: .fiveMinutes,
            isShuffleEnabled: true
        )

        let calendar = Self.makeNewYorkCalendar()
        let clock = TestClock(Self.makeDate(hour: 10, minute: 0, calendar: calendar))
        let playlistSleeper = TestControllableSleeper()
        let dayNightSleeper = TestControllableSleeper()

        let arbiter = AutomationArbiter(
            stateStore: harness.stateStore,
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            playlistController: PlaylistPlaybackController(
                playlistsStore: harness.playlistsStore,
                libraryStore: harness.libraryStore,
                sleep: { try await playlistSleeper.sleep($0) },
                logger: harness.logger
            ),
            dayNightScheduler: DayNightScheduler(
                now: { clock.now() },
                calendar: calendar,
                wakeObserver: TestWakeObserver(),
                sleep: { try await dayNightSleeper.sleep($0) },
                logger: harness.logger
            ),
            lightDarkController: LightDarkController(
                observer: TestAppearanceObserver(initialMode: .light),
                logger: harness.logger
            ),
            logger: harness.logger
        )

        let handler = FakeAutomationApplyHandler()
        await arbiter.start(applyHandler: handler)

        // Default Fisher-Yates shuffler on 2 items must alternate without consecutive repeats across cycle wraps.
        _ = try await arbiter.activatePlaylist(twoItemShuffled.id, for: .combined)
        await playlistSleeper.waitForSleepCall(atLeast: 1)
        for step in 1...5 {
            #expect(playlistSleeper.resumeNextWaiter() == true)
            await handler.desktopApplies.waitUntilCount(atLeast: 1 + step)
            await playlistSleeper.waitForSleepCall(atLeast: 1 + step)
        }
        let twoItemApplied = handler.desktopApplies.all().map(\.id)
        #expect(twoItemApplied.count == 6)
        for index in 1..<twoItemApplied.count {
            #expect(twoItemApplied[index] != twoItemApplied[index - 1])
        }

        // Auto-pause pauses active playlist rotation and stops timers; disabling auto-pause resumes rotation.
        let autoPaused = await arbiter.setAutoPausePausedPlaylists(true)
        #expect(autoPaused.isPausedByAutoPause == true)
        #expect(autoPaused.activeSlots[.combined]?.isPausedByAutoPause == true)
        #expect(autoPaused.activeSlots[.combined]?.isEffectivelyRotatingDesktop == false)
        #expect(autoPaused.activeSlots[.combined]?.isEffectivelyRotatingLockScreen == false)
        for _ in 0..<20 {
            if playlistSleeper.activeWaiterCount() == 0 { break }
            await Task.yield()
        }
        #expect(playlistSleeper.activeWaiterCount() == 0)

        let autoResumed = await arbiter.setAutoPausePausedPlaylists(false)
        #expect(autoResumed.isPausedByAutoPause == false)
        #expect(autoResumed.activeSlots[.combined]?.isEffectivelyRotatingDesktop == true)
        await playlistSleeper.waitForSleepCall(atLeast: 7)

        // Manual pause + resumeManualPlaylistPause re-applies current item and re-arms timer.
        _ = await arbiter.handleManualApplyToAllDisplays()
        let countBeforeResume = handler.desktopApplies.all().count
        let afterResume = await arbiter.resumeManualPlaylistPause(slot: .combined)
        #expect(afterResume.activeSlots[.combined]?.isDesktopPausedByManualApply == false)
        #expect(afterResume.activeSlots[.combined]?.isEffectivelyRotatingDesktop == true)
        #expect(handler.desktopApplies.all().count == countBeforeResume + 1)
        await playlistSleeper.waitForSleepCall(atLeast: 8)

        // Rotation interval edit in store before tick fires must apply updated interval on next sleep without waiting for syncWithStores().
        _ = try await harness.playlistsStore.setRotationInterval(.thirtyMinutes, for: twoItemShuffled.id)
        let sleepCountBeforeIntervalTick = playlistSleeper.durations().count
        #expect(playlistSleeper.resumeNextWaiter() == true)
        await playlistSleeper.waitForSleepCall(atLeast: sleepCountBeforeIntervalTick + 1)
        #expect(playlistSleeper.durations().last == 1800.0)

        // Calling syncAfterLibraryOrPlaylistMutation afterwards sees the interval is already armed and keeps the existing timer.
        _ = await arbiter.syncAfterLibraryOrPlaylistMutation()
        #expect(playlistSleeper.durations().count == sleepCountBeforeIntervalTick + 1)
        #expect(playlistSleeper.activeWaiterCount() == 1)

        // syncAfterLibraryOrPlaylistMutation reconciles interval edits live when called before a tick fires.
        _ = try await harness.playlistsStore.setRotationInterval(.oneHour, for: twoItemShuffled.id)
        _ = await arbiter.syncAfterLibraryOrPlaylistMutation()
        await playlistSleeper.waitForSleepCall(atLeast: sleepCountBeforeIntervalTick + 2)
        #expect(playlistSleeper.durations().last == 3600.0)

        // stopPlaylistSlot clears persisted active slot and runtime state.
        let afterStopSlot = try await arbiter.stopPlaylistSlot(.combined)
        #expect(afterStopSlot.activeSlots.isEmpty)
        #expect(await harness.playlistsStore.activePlaylistID(for: .combined) == nil)

        // Scheduler pointing to nil/missing wallpaper logs warning safely without crashing or applying.
        let desktopBeforeMissing = handler.desktopApplies.all().count
        let missingWallpaperSnap = try await arbiter.updateDayNightConfig(DayNightConfig(
            isEnabled: true,
            dayWallpaperID: UUID(),
            nightWallpaperID: nil,
            dayStartMinutes: 420,
            nightStartMinutes: 1140,
            applyToDesktop: true,
            applyToLockScreen: false
        ))
        #expect(missingWallpaperSnap.currentDayNightPhase == .day)
        #expect(handler.desktopApplies.all().count == desktopBeforeMissing)
        let currentSnap = await arbiter.statusSnapshot()
        #expect(currentSnap == missingWallpaperSnap)

        await arbiter.stopAll()

        // Dropping PlaylistPlaybackController without stopAll() must cancel its sleeping timer in deinit.
        let deinitSleeper = TestControllableSleeper()
        var standaloneController: PlaylistPlaybackController? = PlaylistPlaybackController(
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            sleep: { try await deinitSleeper.sleep($0) },
            logger: harness.logger
        )
        await standaloneController?.start { _ in }
        try await standaloneController?.activate(playlistID: twoItemShuffled.id, for: .desktopOnly)
        await deinitSleeper.waitForSleepCall(atLeast: 1)
        #expect(deinitSleeper.activeWaiterCount() == 1)

        standaloneController = nil
        for _ in 0..<40 {
            if deinitSleeper.activeWaiterCount() == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(deinitSleeper.activeWaiterCount() == 0)

        // Verify stopAll() clears external pause flags so a fresh start without setExternalPause rotates cleanly.
        let resetSleeper = TestControllableSleeper()
        let resetEvents = TestEventRecorder<PlaylistRotationEvent>()
        let resetController = PlaylistPlaybackController(
            playlistsStore: harness.playlistsStore,
            libraryStore: harness.libraryStore,
            sleep: { try await resetSleeper.sleep($0) },
            logger: harness.logger
        )
        _ = try await harness.playlistsStore.setActivePlaylist(twoItemShuffled.id, for: .desktopOnly)
        await resetController.setExternalPause(
            desktopPausedByScheduler: true,
            lockScreenPausedByScheduler: true,
            pausedByAutoPause: true
        )
        await resetController.stopAll()
        await resetController.start { event in
            resetEvents.append(event)
        }
        await resetEvents.waitUntilCount(atLeast: 1)
        let restartedState = try #require(await resetController.runtimeStates()[.desktopOnly])
        #expect(restartedState.isDesktopPausedByScheduler == false)
        #expect(restartedState.isLockScreenPausedByScheduler == false)
        #expect(restartedState.isPausedByAutoPause == false)
        #expect(restartedState.isEffectivelyRotatingDesktop == true)
        await resetController.stopAll()
    }
}
