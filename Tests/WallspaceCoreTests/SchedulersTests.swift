import Foundation
import Testing
@testable import WallspaceCore

private final class FakeClock: @unchecked Sendable {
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

private final class FakeWakeObserver: SystemWakeObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0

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
        let currentHandler: (@Sendable () -> Void)?
        lock.lock()
        currentHandler = handler
        lock.unlock()
        currentHandler?()
    }

    func metrics() -> (starts: Int, stops: Int, isObserving: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (startCount, stopCount, handler != nil)
    }
}

private final class ControllableSleeper: @unchecked Sendable {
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
                let signalsToResume = registerWaiter(id: waiterID, duration: duration, continuation: continuation)
                for signal in signalsToResume {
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
        var signalsToResume: [CheckedContinuation<Void, Never>] = []
        lock.lock()
        if Task.isCancelled {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return []
        }
        recordedDurations.append(duration)
        waiters.append(Waiter(id: id, duration: duration, continuation: continuation))
        signalsToResume = arrivalSignals
        arrivalSignals.removeAll()
        lock.unlock()
        return signalsToResume
    }

    func waitForNextSleepCall(expectedTotalCount: Int) async {
        while true {
            let alreadyReached: Bool = {
                lock.lock()
                defer { lock.unlock() }
                return recordedDurations.count >= expectedTotalCount
            }()
            if alreadyReached {
                return
            }
            await withCheckedContinuation { continuation in
                lock.lock()
                if recordedDurations.count >= expectedTotalCount {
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
        let nextWaiter: Waiter?
        lock.lock()
        if waiters.isEmpty {
            nextWaiter = nil
        } else {
            nextWaiter = waiters.removeFirst()
        }
        lock.unlock()

        guard let nextWaiter else { return false }
        nextWaiter.continuation.resume()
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

private final class FakeSystemAppearanceObserver: SystemAppearanceObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var mode: SystemAppearanceMode
    private var handler: (@Sendable (SystemAppearanceMode) -> Void)?
    private var startCount = 0
    private var stopCount = 0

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
        startCount += 1
        handler = onChange
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stopCount += 1
        handler = nil
        lock.unlock()
    }

    func setModeAndNotify(_ newMode: SystemAppearanceMode) {
        let currentHandler: (@Sendable (SystemAppearanceMode) -> Void)?
        lock.lock()
        mode = newMode
        currentHandler = handler
        lock.unlock()
        currentHandler?(newMode)
    }

    func setModeWithoutNotifying(_ newMode: SystemAppearanceMode) {
        lock.lock()
        mode = newMode
        lock.unlock()
    }

    func metrics() -> (starts: Int, stops: Int, isObserving: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (startCount, stopCount, handler != nil)
    }
}

private final class RecordedEvents<Event: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Event] = []
    private var waiters: [(targetCount: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func append(_ item: Event) {
        var ready: [CheckedContinuation<Void, Never>] = []
        lock.lock()
        items.append(item)
        let currentCount = items.count
        var remaining: [(targetCount: Int, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in waiters {
            if currentCount >= waiter.targetCount {
                ready.append(waiter.continuation)
            } else {
                remaining.append(waiter)
            }
        }
        waiters = remaining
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
        let metAlready: Bool = {
            lock.lock()
            defer { lock.unlock() }
            return items.count >= target
        }()
        if metAlready {
            return
        }

        await withCheckedContinuation { continuation in
            lock.lock()
            if items.count >= target {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append((targetCount: target, continuation: continuation))
                lock.unlock()
            }
        }
    }
}

@Suite("DayNightScheduler and LightDarkController Tests")
struct SchedulersTests {
    private static func makeNewYorkCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private static func makeDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int = 0,
        nanosecond: Int = 0,
        calendar: Calendar
    ) -> Date {
        let components = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second,
            nanosecond: nanosecond
        )
        return calendar.date(from: components)!
    }

    @Test("Day/Night phase evaluation handles normal, inverted, and invalid schedules")
    func testDayNightPhaseNormalAndInvertedSchedules() throws {
        let calendar = Self.makeNewYorkCalendar()
        let dayID = UUID()
        let nightID = UUID()

        let normalConfig = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: dayID,
            nightWallpaperID: nightID,
            dayStartMinutes: 7 * 60,
            nightStartMinutes: 19 * 60,
            applyToDesktop: true,
            applyToLockScreen: false
        )
        try DayNightScheduler.validate(normalConfig)
        #expect(DayNightScheduler.wallpaperID(for: .day, config: normalConfig) == dayID)
        #expect(DayNightScheduler.wallpaperID(for: .night, config: normalConfig) == nightID)

        let n0659 = Self.makeDate(year: 2026, month: 6, day: 15, hour: 6, minute: 59, calendar: calendar)
        let n0700 = Self.makeDate(year: 2026, month: 6, day: 15, hour: 7, minute: 0, calendar: calendar)
        let n1859 = Self.makeDate(year: 2026, month: 6, day: 15, hour: 18, minute: 59, calendar: calendar)
        let n1900 = Self.makeDate(year: 2026, month: 6, day: 15, hour: 19, minute: 0, calendar: calendar)

        #expect(DayNightScheduler.phase(at: n0659, config: normalConfig, calendar: calendar) == .night)
        #expect(DayNightScheduler.phase(at: n0700, config: normalConfig, calendar: calendar) == .day)
        #expect(DayNightScheduler.phase(at: n1859, config: normalConfig, calendar: calendar) == .day)
        #expect(DayNightScheduler.phase(at: n1900, config: normalConfig, calendar: calendar) == .night)

        let invertedConfig = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: dayID,
            nightWallpaperID: nightID,
            dayStartMinutes: 20 * 60,
            nightStartMinutes: 6 * 60,
            applyToDesktop: true,
            applyToLockScreen: true
        )
        try DayNightScheduler.validate(invertedConfig)

        let i1959 = Self.makeDate(year: 2026, month: 6, day: 15, hour: 19, minute: 59, calendar: calendar)
        let i2000 = Self.makeDate(year: 2026, month: 6, day: 15, hour: 20, minute: 0, calendar: calendar)
        let i0200 = Self.makeDate(year: 2026, month: 6, day: 16, hour: 2, minute: 0, calendar: calendar)
        let i0559 = Self.makeDate(year: 2026, month: 6, day: 16, hour: 5, minute: 59, calendar: calendar)
        let i0600 = Self.makeDate(year: 2026, month: 6, day: 16, hour: 6, minute: 0, calendar: calendar)

        #expect(DayNightScheduler.phase(at: i1959, config: invertedConfig, calendar: calendar) == .night)
        #expect(DayNightScheduler.phase(at: i2000, config: invertedConfig, calendar: calendar) == .day)
        #expect(DayNightScheduler.phase(at: i0200, config: invertedConfig, calendar: calendar) == .day)
        #expect(DayNightScheduler.phase(at: i0559, config: invertedConfig, calendar: calendar) == .day)
        #expect(DayNightScheduler.phase(at: i0600, config: invertedConfig, calendar: calendar) == .night)

        let equalError = DayNightScheduleError.invalidStartMinutes(day: 420, night: 420)
        #expect(equalError.errorDescription?.isEmpty == false)

        let equalConfig = DayNightConfig(isEnabled: true, dayStartMinutes: 420, nightStartMinutes: 420)
        #expect(throws: equalError) {
            try DayNightScheduler.validate(equalConfig)
        }
        // Defensive fallback for equal times returns .day rather than trapping.
        #expect(DayNightScheduler.phase(at: n1900, config: equalConfig, calendar: calendar) == .day)

        let negativeConfig = DayNightConfig(isEnabled: true, dayStartMinutes: -1, nightStartMinutes: 1140)
        #expect(throws: DayNightScheduleError.invalidStartMinutes(day: -1, night: 1140)) {
            try DayNightScheduler.validate(negativeConfig)
        }

        let overflowConfig = DayNightConfig(isEnabled: true, dayStartMinutes: 420, nightStartMinutes: 1440)
        #expect(throws: DayNightScheduleError.invalidStartMinutes(day: 420, night: 1440)) {
            try DayNightScheduler.validate(overflowConfig)
        }
    }

    @Test("nextBoundaryDate handles midnight wrap, inverted schedules, and DST transitions")
    func testDayNightNextBoundaryAcrossMidnightAndDST() {
        let calendar = Self.makeNewYorkCalendar()
        let normalConfig = DayNightConfig(isEnabled: true, dayStartMinutes: 420, nightStartMinutes: 1140)

        let beforeDay = Self.makeDate(year: 2026, month: 6, day: 15, hour: 6, minute: 30, calendar: calendar)
        let expectedDay = Self.makeDate(year: 2026, month: 6, day: 15, hour: 7, minute: 0, calendar: calendar)
        #expect(DayNightScheduler.nextBoundaryDate(after: beforeDay, config: normalConfig, calendar: calendar) == expectedDay)

        let duringDay = Self.makeDate(year: 2026, month: 6, day: 15, hour: 12, minute: 0, calendar: calendar)
        let expectedNight = Self.makeDate(year: 2026, month: 6, day: 15, hour: 19, minute: 0, calendar: calendar)
        #expect(DayNightScheduler.nextBoundaryDate(after: duringDay, config: normalConfig, calendar: calendar) == expectedNight)

        let afterNight = Self.makeDate(year: 2026, month: 6, day: 15, hour: 22, minute: 30, calendar: calendar)
        let expectedNextMorning = Self.makeDate(year: 2026, month: 6, day: 16, hour: 7, minute: 0, calendar: calendar)
        #expect(DayNightScheduler.nextBoundaryDate(after: afterNight, config: normalConfig, calendar: calendar) == expectedNextMorning)

        // Exact boundary must advance strictly to the following transition.
        #expect(DayNightScheduler.nextBoundaryDate(after: expectedDay, config: normalConfig, calendar: calendar) == expectedNight)

        let invertedConfig = DayNightConfig(isEnabled: true, dayStartMinutes: 20 * 60, nightStartMinutes: 6 * 60)
        let invertedLateNight = Self.makeDate(year: 2026, month: 6, day: 15, hour: 23, minute: 15, calendar: calendar)
        let expectedInvertedMorning = Self.makeDate(year: 2026, month: 6, day: 16, hour: 6, minute: 0, calendar: calendar)
        #expect(DayNightScheduler.nextBoundaryDate(after: invertedLateNight, config: invertedConfig, calendar: calendar) == expectedInvertedMorning)

        // Spring-forward DST in America/New_York on 2026-03-08 (02:00 jumps to 03:00).
        let beforeSpringDST = Self.makeDate(year: 2026, month: 3, day: 7, hour: 20, minute: 0, calendar: calendar)
        let expectedSpringMorning = Self.makeDate(year: 2026, month: 3, day: 8, hour: 7, minute: 0, calendar: calendar)
        let nextSpring = DayNightScheduler.nextBoundaryDate(after: beforeSpringDST, config: normalConfig, calendar: calendar)
        #expect(nextSpring == expectedSpringMorning)
        #expect(nextSpring?.timeIntervalSince(beforeSpringDST) == 10.0 * 3600.0)

        // Fall-back DST in America/New_York on 2026-11-01 (01:00 repeats).
        let beforeFallDST = Self.makeDate(year: 2026, month: 11, day: 1, hour: 0, minute: 30, calendar: calendar)
        let expectedFallMorning = Self.makeDate(year: 2026, month: 11, day: 1, hour: 7, minute: 0, calendar: calendar)
        let nextFall = DayNightScheduler.nextBoundaryDate(after: beforeFallDST, config: normalConfig, calendar: calendar)
        #expect(nextFall == expectedFallMorning)
        #expect(nextFall?.timeIntervalSince(beforeFallDST) == 7.5 * 3600)

        let invalidConfig = DayNightConfig(isEnabled: true, dayStartMinutes: 420, nightStartMinutes: 420)
        #expect(DayNightScheduler.nextBoundaryDate(after: beforeDay, config: invalidConfig, calendar: calendar) == nil)
    }

    @Test("DayNightScheduler handles timer boundaries, wake re-evaluation, early wakeup guard, and stop")
    func testDayNightSchedulerTimerFiresBoundaryAndWakeReEvaluatesMissedBoundary() async throws {
        let calendar = Self.makeNewYorkCalendar()
        let startTime = Self.makeDate(year: 2026, month: 6, day: 15, hour: 6, minute: 59, second: 50, calendar: calendar)
        let clock = FakeClock(startTime)
        let wakeObserver = FakeWakeObserver()
        let sleeper = ControllableSleeper()
        let events = RecordedEvents<DayNightTriggerEvent>()

        let dayID = UUID()
        let nightID = UUID()
        let config = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: dayID,
            nightWallpaperID: nightID,
            dayStartMinutes: 420,
            nightStartMinutes: 1140,
            applyToDesktop: true,
            applyToLockScreen: false
        )

        let scheduler = DayNightScheduler(
            now: { clock.now() },
            calendar: calendar,
            wakeObserver: wakeObserver,
            sleep: { duration in
                try await sleeper.sleep(duration)
            }
        )

        // Invalid config throws when enabled, while disabled invalid config keeps scheduler idle.
        let badEnabled = DayNightConfig(isEnabled: true, dayStartMinutes: 300, nightStartMinutes: 300)
        await #expect(throws: DayNightScheduleError.invalidStartMinutes(day: 300, night: 300)) {
            try await scheduler.start(config: badEnabled) { _ in }
        }

        try await scheduler.start(config: config) { event in
            events.append(event)
        }

        await events.waitUntilCount(atLeast: 1)
        #expect(events.all() == [
            DayNightTriggerEvent(phase: .night, wallpaperID: nightID, config: config, reason: .initial)
        ])
        #expect(await scheduler.currentPhase() == .night)
        #expect(await scheduler.currentConfig() == config)

        // Initial sleep targets 07:00:00 (10 seconds from 06:59:50).
        await sleeper.waitForNextSleepCall(expectedTotalCount: 1)
        #expect(sleeper.durations().first == 10.0)
        #expect(wakeObserver.metrics().isObserving == true)

        // Simulate spurious early wakeup 1 millisecond before 07:00:00: must not emit boundary or spin at 0s.
        let oneMsEarly = Self.makeDate(
            year: 2026,
            month: 6,
            day: 15,
            hour: 6,
            minute: 59,
            second: 59,
            nanosecond: 999_000_000,
            calendar: calendar
        )
        clock.set(oneMsEarly)
        #expect(sleeper.resumeNextWaiter() == true)

        await sleeper.waitForNextSleepCall(expectedTotalCount: 2)
        #expect(events.all().count == 1)
        #expect(sleeper.durations()[1] >= 0.05)

        // Simulate sleep across 07:00 boundary + wake at 08:00:00.
        let wakeAtEight = Self.makeDate(year: 2026, month: 6, day: 15, hour: 8, minute: 0, calendar: calendar)
        clock.set(wakeAtEight)
        wakeObserver.triggerWake()

        await events.waitUntilCount(atLeast: 2)
        #expect(events.all().last == DayNightTriggerEvent(
            phase: .day,
            wallpaperID: dayID,
            config: config,
            reason: .wakeOrClockChange
        ))
        #expect(await scheduler.currentPhase() == .day)

        await sleeper.waitForNextSleepCall(expectedTotalCount: 3)
        #expect(sleeper.durations()[2] == 11 * 3600)

        // Duplicate wake while still in .day phase must NOT re-emit .wakeOrClockChange.
        let wakeAtNine = Self.makeDate(year: 2026, month: 6, day: 15, hour: 9, minute: 0, calendar: calendar)
        clock.set(wakeAtNine)
        wakeObserver.triggerWake()

        await sleeper.waitForNextSleepCall(expectedTotalCount: 4)
        #expect(sleeper.durations()[3] == 10 * 3600)
        #expect(events.all().count == 2)

        // Advance clock to 19:00:00 and let boundary timer fire.
        let eveningBoundary = Self.makeDate(year: 2026, month: 6, day: 15, hour: 19, minute: 0, calendar: calendar)
        clock.set(eveningBoundary)
        #expect(sleeper.resumeNextWaiter() == true)

        await events.waitUntilCount(atLeast: 3)
        #expect(events.all().last == DayNightTriggerEvent(
            phase: .night,
            wallpaperID: nightID,
            config: config,
            reason: .boundary
        ))
        await sleeper.waitForNextSleepCall(expectedTotalCount: 5)

        // Stop must cancel sleep, detach observers, clear phase, and block future callbacks.
        await scheduler.stop()
        #expect(await scheduler.currentPhase() == nil)
        #expect(wakeObserver.metrics().isObserving == false)
        #expect(wakeObserver.metrics().stops >= 1)

        // Ensure no lingering active waiters remain after cancellation settles.
        for _ in 0..<20 {
            if sleeper.activeWaiterCount() == 0 { break }
            await Task.yield()
        }
        #expect(sleeper.activeWaiterCount() == 0)

        clock.set(Self.makeDate(year: 2026, month: 6, day: 16, hour: 7, minute: 0, calendar: calendar))
        wakeObserver.triggerWake()
        await scheduler.handleWakeOrClockChange()
        #expect(events.all().count == 3)
    }

    @Test("DayNightScheduler updateConfig toggles live and FoundationClockAndDayObserver cleans up safely")
    func testDayNightUpdateConfigAndFoundationClockObserverSafety() async throws {
        let calendar = Self.makeNewYorkCalendar()
        let clock = FakeClock(Self.makeDate(year: 2026, month: 6, day: 15, hour: 10, minute: 0, calendar: calendar))
        let wakeObserver = FakeWakeObserver()
        let sleeper = ControllableSleeper()
        let events = RecordedEvents<DayNightTriggerEvent>()

        let dayA = UUID()
        let dayB = UUID()
        let nightA = UUID()

        let scheduler = DayNightScheduler(
            now: { clock.now() },
            calendar: calendar,
            wakeObserver: wakeObserver,
            sleep: { duration in
                try await sleeper.sleep(duration)
            }
        )

        let disabledConfig = DayNightConfig(isEnabled: false, dayStartMinutes: 420, nightStartMinutes: 420)
        try await scheduler.start(config: disabledConfig) { event in
            events.append(event)
        }
        #expect(events.all().isEmpty)
        #expect(await scheduler.currentPhase() == nil)
        #expect(wakeObserver.metrics().starts == 0)

        let enabledConfig = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: dayA,
            nightWallpaperID: nightA,
            dayStartMinutes: 420,
            nightStartMinutes: 1140,
            applyToDesktop: true,
            applyToLockScreen: false
        )
        try await scheduler.updateConfig(enabledConfig)
        await events.waitUntilCount(atLeast: 1)
        #expect(events.all().last == DayNightTriggerEvent(
            phase: .day,
            wallpaperID: dayA,
            config: enabledConfig,
            reason: .configUpdate
        ))

        let updatedWallpaperConfig = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: dayB,
            nightWallpaperID: nightA,
            dayStartMinutes: 420,
            nightStartMinutes: 1140,
            applyToDesktop: true,
            applyToLockScreen: true
        )
        try await scheduler.updateConfig(updatedWallpaperConfig)
        await events.waitUntilCount(atLeast: 2)
        #expect(events.all().last == DayNightTriggerEvent(
            phase: .day,
            wallpaperID: dayB,
            config: updatedWallpaperConfig,
            reason: .configUpdate
        ))

        try await scheduler.updateConfig(disabledConfig)
        #expect(await scheduler.currentPhase() == nil)
        #expect(wakeObserver.metrics().isObserving == false)
        #expect(events.all().count == 2)

        // Verify FoundationClockAndDayObserver handles both notifications and stop() inside callback.
        let center = NotificationCenter()
        let callCounter = RecordedEvents<String>()
        var observer: FoundationClockAndDayObserver? = FoundationClockAndDayObserver(notificationCenter: center)
        do {
            let activeObserver = observer!
            activeObserver.start {
                callCounter.append("fired")
                activeObserver.stop()
            }
        }

        center.post(name: .NSSystemClockDidChange, object: nil)
        center.post(name: .NSCalendarDayChanged, object: nil)
        #expect(callCounter.all().count == 1)

        // Re-start and drop reference to confirm deinit removes observers cleanly.
        let secondCounter = RecordedEvents<String>()
        observer?.start {
            secondCounter.append("deinit-check")
        }
        center.post(name: .NSCalendarDayChanged, object: nil)
        #expect(secondCounter.all().count == 1)

        observer = nil
        center.post(name: .NSSystemClockDidChange, object: nil)
        #expect(secondCounter.all().count == 1)
    }

    @Test("LightDarkController delivers initial event, deduplicates mode repeats, serializes updates, and stops cleanly")
    func testLightDarkControllerInitialDeliveryDeduplicationAndStop() async {
        let observer = FakeSystemAppearanceObserver(initialMode: .light)
        let controller = LightDarkController(observer: observer)
        let events = RecordedEvents<LightDarkTriggerEvent>()

        let lightID = UUID()
        let darkID = UUID()
        let config = LightDarkConfig(
            isEnabled: true,
            lightWallpaperID: lightID,
            darkWallpaperID: darkID,
            applyToDesktop: true,
            applyToLockScreen: false
        )

        #expect(LightDarkController.wallpaperID(for: .light, config: config) == lightID)
        #expect(LightDarkController.wallpaperID(for: .dark, config: config) == darkID)
        #expect(await controller.currentAppearance() == .light)

        await controller.start(config: config) { event in
            events.append(event)
        }

        await events.waitUntilCount(atLeast: 1)
        #expect(events.all() == [
            LightDarkTriggerEvent(mode: .light, wallpaperID: lightID, config: config, reason: .initial)
        ])
        #expect(observer.metrics().isObserving == true)

        // Switching .light -> .dark fires .appearanceChanged once; duplicate .dark is deduplicated.
        observer.setModeAndNotify(.dark)
        observer.setModeAndNotify(.dark)

        await events.waitUntilCount(atLeast: 2)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(events.all().count == 2)
        #expect(events.all().last == LightDarkTriggerEvent(
            mode: .dark,
            wallpaperID: darkID,
            config: config,
            reason: .appearanceChanged
        ))

        // Rapid alternating changes must be delivered serially in exact FIFO order.
        observer.setModeAndNotify(.light)
        observer.setModeAndNotify(.dark)

        await events.waitUntilCount(atLeast: 4)
        #expect(events.all().suffix(2).map(\.mode) == [.light, .dark])

        // Disabling via updateConfig stops observer and ignores future theme notifications.
        let disabledConfig = LightDarkConfig(
            isEnabled: false,
            lightWallpaperID: lightID,
            darkWallpaperID: darkID,
            applyToDesktop: true,
            applyToLockScreen: false
        )
        await controller.updateConfig(disabledConfig)
        #expect(observer.metrics().isObserving == false)
        observer.setModeAndNotify(.light)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(events.all().count == 4)

        // Re-enabling via updateConfig emits .configUpdate with live observer appearance.
        await controller.updateConfig(config)
        await events.waitUntilCount(atLeast: 5)
        #expect(events.all().last == LightDarkTriggerEvent(
            mode: .light,
            wallpaperID: lightID,
            config: config,
            reason: .configUpdate
        ))
        #expect(observer.metrics().isObserving == true)

        await controller.stop()
        #expect(observer.metrics().isObserving == false)
        #expect(observer.metrics().stops >= 2)

        observer.setModeAndNotify(.dark)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(events.all().count == 5)
        #expect(await controller.currentAppearance() == .dark)
    }

    @Test("DistributedSystemAppearanceObserver reads live defaults and cleans up on stop and deinit")
    func testDistributedSystemAppearanceObserverLiveDefaultsAndTeardown() {
        let suiteName = "WallspaceLightDarkTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let center = NotificationCenter()
        let recorded = RecordedEvents<SystemAppearanceMode>()
        var observer: DistributedSystemAppearanceObserver? = DistributedSystemAppearanceObserver(
            userDefaults: defaults,
            notificationCenter: center
        )

        // Suite overrides NSGlobalDomain so test stays deterministic on both Light and Dark hosts.
        defaults.set("Light", forKey: "AppleInterfaceStyle")
        #expect(observer?.currentAppearance() == .light)
        defaults.set("Dark", forKey: "AppleInterfaceStyle")
        #expect(observer?.currentAppearance() == .dark)

        do {
            let activeObserver = observer!
            activeObserver.start { mode in
                recorded.append(mode)
                activeObserver.stop()
            }
        }

        center.post(name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
        center.post(name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
        #expect(recorded.all() == [.dark])

        let secondRecorded = RecordedEvents<SystemAppearanceMode>()
        observer?.start { mode in
            secondRecorded.append(mode)
        }
        defaults.set("Light", forKey: "AppleInterfaceStyle")
        center.post(name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
        #expect(secondRecorded.all() == [.light])

        observer = nil
        defaults.set("Dark", forKey: "AppleInterfaceStyle")
        center.post(name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
        #expect(secondRecorded.all() == [.light])

        let expectedGlobalMode: SystemAppearanceMode =
            UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
        let defaultObserver = DistributedSystemAppearanceObserver()
        #expect(defaultObserver.currentAppearance() == expectedGlobalMode)
    }

    @Test("Deinit without stop cancels active tasks and stops observers, and no-target config stays idle")
    func testDeinitWithoutStopAndNoTargetIdleBehavior() async throws {
        let calendar = Self.makeNewYorkCalendar()
        let clock = FakeClock(Self.makeDate(year: 2026, month: 6, day: 15, hour: 10, minute: 0, calendar: calendar))
        let wakeObserver = FakeWakeObserver()
        let sleeper = ControllableSleeper()
        let dayEvents = RecordedEvents<DayNightTriggerEvent>()

        // Enabled config with neither Desktop nor Lock Screen enabled stays idle without events or observers.
        var scheduler: DayNightScheduler? = DayNightScheduler(
            now: { clock.now() },
            calendar: calendar,
            wakeObserver: wakeObserver,
            sleep: { duration in
                try await sleeper.sleep(duration)
            }
        )
        let noTargetConfig = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: UUID(),
            nightWallpaperID: UUID(),
            dayStartMinutes: 420,
            nightStartMinutes: 1140,
            applyToDesktop: false,
            applyToLockScreen: false
        )
        try await scheduler?.start(config: noTargetConfig) { event in
            dayEvents.append(event)
        }
        #expect(dayEvents.all().isEmpty)
        #expect(wakeObserver.metrics().starts == 0)

        let activeDayConfig = DayNightConfig(
            isEnabled: true,
            dayWallpaperID: UUID(),
            nightWallpaperID: UUID(),
            dayStartMinutes: 420,
            nightStartMinutes: 1140,
            applyToDesktop: true,
            applyToLockScreen: false
        )
        try await scheduler?.updateConfig(activeDayConfig)
        await sleeper.waitForNextSleepCall(expectedTotalCount: 1)
        #expect(wakeObserver.metrics().isObserving == true)
        #expect(sleeper.activeWaiterCount() == 1)

        // Dropping DayNightScheduler without stop() must immediately cancel sleep and stop observers.
        scheduler = nil
        for _ in 0..<40 {
            if !wakeObserver.metrics().isObserving && sleeper.activeWaiterCount() == 0 {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(wakeObserver.metrics().isObserving == false)
        #expect(sleeper.activeWaiterCount() == 0)

        // Dropping LightDarkController without stop() must immediately stop appearance observation.
        let appearanceObserver = FakeSystemAppearanceObserver(initialMode: .light)
        var controller: LightDarkController? = LightDarkController(observer: appearanceObserver)
        let activeLightDarkConfig = LightDarkConfig(
            isEnabled: true,
            lightWallpaperID: UUID(),
            darkWallpaperID: UUID(),
            applyToDesktop: true,
            applyToLockScreen: false
        )
        await controller?.start(config: activeLightDarkConfig) { _ in }
        #expect(appearanceObserver.metrics().isObserving == true)

        controller = nil
        for _ in 0..<40 {
            if !appearanceObserver.metrics().isObserving {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(appearanceObserver.metrics().isObserving == false)

        // Verify defaultSleep returns immediately for non-positive/NaN intervals and respects cancellation.
        try await DayNightScheduler.defaultSleep(0)
        try await DayNightScheduler.defaultSleep(-5)
        try await DayNightScheduler.defaultSleep(.nan)

        let cancelledTask = Task {
            try await DayNightScheduler.defaultSleep(60)
        }
        cancelledTask.cancel()
        await #expect(throws: CancellationError.self) {
            try await cancelledTask.value
        }
    }
}