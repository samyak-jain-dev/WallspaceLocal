import Foundation

public enum DayNightPhase: String, Sendable, Codable, Equatable {
    case day
    case night
}

public enum DayNightScheduleError: Error, LocalizedError, Equatable, Sendable {
    case invalidStartMinutes(day: Int, night: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidStartMinutes(let day, let night):
            return "Day start (\(day)m) and night start (\(night)m) must be within 0..<1440 and cannot be equal."
        }
    }
}

public struct DayNightTriggerEvent: Sendable, Equatable {
    public enum TriggerReason: String, Sendable, Equatable {
        case initial
        case boundary
        case wakeOrClockChange
        case configUpdate
    }

    public let phase: DayNightPhase
    public let wallpaperID: UUID?
    public let config: DayNightConfig
    public let reason: TriggerReason

    public init(
        phase: DayNightPhase,
        wallpaperID: UUID?,
        config: DayNightConfig,
        reason: TriggerReason
    ) {
        self.phase = phase
        self.wallpaperID = wallpaperID
        self.config = config
        self.reason = reason
    }
}

public protocol SystemWakeObserving: Sendable {
    func start(onWake: @escaping @Sendable () -> Void)
    func stop()
}

public final class FoundationClockAndDayObserver: SystemWakeObserving, @unchecked Sendable {
    private let notificationCenter: NotificationCenter
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var tokens: [NSObjectProtocol] = []
    private var activeHandler: (@Sendable () -> Void)?

    public init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
    }

    deinit {
        stop()
    }

    public func start(onWake: @escaping @Sendable () -> Void) {
        let staleTokens: [NSObjectProtocol]
        let startGeneration: UInt64

        lock.lock()
        generation &+= 1
        startGeneration = generation
        staleTokens = tokens
        tokens.removeAll()
        activeHandler = onWake
        lock.unlock()

        for token in staleTokens {
            notificationCenter.removeObserver(token)
        }

        let newTokens = [
            notificationCenter.addObserver(
                forName: .NSSystemClockDidChange,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.notifyIfActive(expectedGeneration: startGeneration)
            },
            notificationCenter.addObserver(
                forName: .NSCalendarDayChanged,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.notifyIfActive(expectedGeneration: startGeneration)
            }
        ]

        var shouldDiscard = false
        lock.lock()
        if generation == startGeneration && activeHandler != nil {
            tokens = newTokens
        } else {
            shouldDiscard = true
        }
        lock.unlock()

        if shouldDiscard {
            for token in newTokens {
                notificationCenter.removeObserver(token)
            }
        }
    }

    public func stop() {
        let staleTokens: [NSObjectProtocol]

        lock.lock()
        generation &+= 1
        staleTokens = tokens
        tokens.removeAll()
        activeHandler = nil
        lock.unlock()

        for token in staleTokens {
            notificationCenter.removeObserver(token)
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

public typealias SchedulerSleep = @Sendable (TimeInterval) async throws -> Void

private final class SchedulerTeardownState: @unchecked Sendable {
    private enum WakeSlot {
        case pending
        case running(Task<Void, Never>)
        case cancelled
    }

    private let lock = NSLock()
    private var timerTask: Task<Void, Never>?
    private var wakeSlots: [UUID: WakeSlot] = [:]
    private var wakeObserver: (any SystemWakeObserving)?
    private var clockObserver: FoundationClockAndDayObserver?

    func attachObservers(
        wakeObserver: (any SystemWakeObserving)?,
        clockObserver: FoundationClockAndDayObserver
    ) {
        lock.lock()
        self.wakeObserver = wakeObserver
        self.clockObserver = clockObserver
        lock.unlock()
    }

    func replaceTimerTask(_ newTask: Task<Void, Never>?) {
        let oldTask: Task<Void, Never>?
        lock.lock()
        oldTask = timerTask
        timerTask = newTask
        lock.unlock()
        oldTask?.cancel()
    }

    func reserveWakeTask(id: UUID) {
        lock.lock()
        wakeSlots[id] = .pending
        lock.unlock()
    }

    func attachWakeTask(_ task: Task<Void, Never>, id: UUID) {
        var shouldCancel = false
        lock.lock()
        switch wakeSlots[id] {
        case .pending:
            wakeSlots[id] = .running(task)
        case .cancelled:
            wakeSlots.removeValue(forKey: id)
            shouldCancel = true
        case .running, nil:
            break
        }
        lock.unlock()

        if shouldCancel {
            task.cancel()
        }
    }

    func finishWakeTask(id: UUID) {
        lock.lock()
        wakeSlots.removeValue(forKey: id)
        lock.unlock()
    }

    func teardownAll() {
        let oldTimerTask: Task<Void, Never>?
        var tasksToCancel: [Task<Void, Never>] = []
        let activeWakeObserver: (any SystemWakeObserving)?
        let activeClockObserver: FoundationClockAndDayObserver?

        lock.lock()
        oldTimerTask = timerTask
        timerTask = nil
        for (id, slot) in wakeSlots {
            switch slot {
            case .pending:
                wakeSlots[id] = .cancelled
            case .running(let task):
                wakeSlots.removeValue(forKey: id)
                tasksToCancel.append(task)
            case .cancelled:
                break
            }
        }
        activeWakeObserver = wakeObserver
        activeClockObserver = clockObserver
        wakeObserver = nil
        clockObserver = nil
        lock.unlock()

        oldTimerTask?.cancel()
        for task in tasksToCancel {
            task.cancel()
        }
        activeWakeObserver?.stop()
        activeClockObserver?.stop()
    }
}

public actor DayNightScheduler {
    private static let minimumSleepSeconds: TimeInterval = 0.05
    private static let maxClampedSleepSeconds: TimeInterval = 1_000_000_000.0

    public static let defaultSleep: SchedulerSleep = { duration in
        if duration.isNaN || duration <= 0 {
            try Task.checkCancellation()
            return
        }
        let clampedSeconds = duration.isFinite
            ? min(duration, maxClampedSleepSeconds)
            : maxClampedSleepSeconds
        let nanoseconds = UInt64((clampedSeconds * 1_000_000_000.0).rounded(.up))
        try await Task.sleep(nanoseconds: nanoseconds)
    }

    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let wakeObserver: (any SystemWakeObserving)?
    private let clockObserver = FoundationClockAndDayObserver()
    private let sleep: SchedulerSleep
    private let logger: AppLogger?
    private let teardown = SchedulerTeardownState()

    private var config: DayNightConfig = .default
    private var onEvent: (@Sendable (DayNightTriggerEvent) async -> Void)?
    private var lastEmittedPhase: DayNightPhase?
    private var lifecycleEpoch: UInt64 = 0
    private var timerEpoch: UInt64 = 0

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current,
        wakeObserver: (any SystemWakeObserving)? = nil,
        sleep: @escaping SchedulerSleep = DayNightScheduler.defaultSleep,
        logger: AppLogger? = nil
    ) {
        self.now = now
        self.calendar = calendar
        self.wakeObserver = wakeObserver
        self.sleep = sleep
        self.logger = logger
    }

    deinit {
        teardown.teardownAll()
    }

    public static func validate(_ config: DayNightConfig) throws {
        guard (0..<1440).contains(config.dayStartMinutes),
              (0..<1440).contains(config.nightStartMinutes),
              config.dayStartMinutes != config.nightStartMinutes else {
            throw DayNightScheduleError.invalidStartMinutes(
                day: config.dayStartMinutes,
                night: config.nightStartMinutes
            )
        }
    }

    public static func phase(
        at date: Date,
        config: DayNightConfig,
        calendar: Calendar = .current
    ) -> DayNightPhase {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        let dayStart = config.dayStartMinutes
        let nightStart = config.nightStartMinutes

        if dayStart == nightStart {
            return .day
        } else if dayStart < nightStart {
            return (minutes >= dayStart && minutes < nightStart) ? .day : .night
        } else {
            return (minutes >= dayStart || minutes < nightStart) ? .day : .night
        }
    }

    public static func wallpaperID(for phase: DayNightPhase, config: DayNightConfig) -> UUID? {
        switch phase {
        case .day:
            return config.dayWallpaperID
        case .night:
            return config.nightWallpaperID
        }
    }

    public static func nextBoundaryDate(
        after date: Date,
        config: DayNightConfig,
        calendar: Calendar = .current
    ) -> Date? {
        guard (0..<1440).contains(config.dayStartMinutes),
              (0..<1440).contains(config.nightStartMinutes),
              config.dayStartMinutes != config.nightStartMinutes else {
            return nil
        }

        let candidates = [config.dayStartMinutes, config.nightStartMinutes].compactMap { minuteOfDay -> Date? in
            let components = DateComponents(
                hour: minuteOfDay / 60,
                minute: minuteOfDay % 60,
                second: 0
            )
            guard let next = calendar.nextDate(
                after: date,
                matching: components,
                matchingPolicy: .nextTimePreservingSmallerComponents
            ), next > date else {
                return nil
            }
            return next
        }

        return candidates.min()
    }

    public func currentPhase() -> DayNightPhase? {
        lastEmittedPhase
    }

    public func currentConfig() -> DayNightConfig {
        config
    }

    public func start(
        config: DayNightConfig,
        onEvent: @escaping @Sendable (DayNightTriggerEvent) async -> Void
    ) async throws {
        if config.isEnabled {
            try Self.validate(config)
        }

        stopRuntimeOnly()
        self.config = config
        self.onEvent = onEvent
        await activateSchedule(config: config, reason: .initial)
    }

    public func updateConfig(_ config: DayNightConfig) async throws {
        if config.isEnabled {
            try Self.validate(config)
        }

        stopRuntimeOnly()
        self.config = config
        await activateSchedule(config: config, reason: .configUpdate)
    }

    private func activateSchedule(
        config: DayNightConfig,
        reason: DayNightTriggerEvent.TriggerReason
    ) async {
        guard Self.isEffective(config), let handler = self.onEvent else {
            self.lastEmittedPhase = nil
            return
        }

        let activationEpoch = lifecycleEpoch
        let currentDate = now()
        let currentPhase = Self.phase(at: currentDate, config: config, calendar: calendar)
        self.lastEmittedPhase = currentPhase

        let event = DayNightTriggerEvent(
            phase: currentPhase,
            wallpaperID: Self.wallpaperID(for: currentPhase, config: config),
            config: config,
            reason: reason
        )
        await handler(event)

        guard !Task.isCancelled,
              lifecycleEpoch == activationEpoch,
              self.onEvent != nil,
              Self.isEffective(self.config) else {
            return
        }

        attachObservers(expectedEpoch: activationEpoch)
        scheduleNextBoundaryTimer(expectedLifecycleEpoch: activationEpoch)
    }

    public func handleWakeOrClockChange() async {
        await handleWakeOrClockChange(expectedLifecycleEpoch: lifecycleEpoch)
    }

    public func stop() {
        stopRuntimeOnly()
        onEvent = nil
        lastEmittedPhase = nil
    }

    private static func isEffective(_ config: DayNightConfig) -> Bool {
        config.isEnabled && (config.applyToDesktop || config.applyToLockScreen)
    }

    private func stopRuntimeOnly() {
        lifecycleEpoch &+= 1
        timerEpoch &+= 1
        teardown.teardownAll()
        wakeObserver?.stop()
        clockObserver.stop()
    }

    private func attachObservers(expectedEpoch: UInt64) {
        teardown.attachObservers(wakeObserver: wakeObserver, clockObserver: clockObserver)
        let onWake: @Sendable () -> Void = { [weak self, teardown] in
            let taskID = UUID()
            teardown.reserveWakeTask(id: taskID)
            let wakeTask = Task<Void, Never> { [weak self] in
                defer { teardown.finishWakeTask(id: taskID) }
                guard !Task.isCancelled, let self else { return }
                await self.handleWakeOrClockChange(expectedLifecycleEpoch: expectedEpoch)
            }
            teardown.attachWakeTask(wakeTask, id: taskID)
        }
        wakeObserver?.start(onWake: onWake)
        clockObserver.start(onWake: onWake)
    }

    private func handleWakeOrClockChange(expectedLifecycleEpoch: UInt64) async {
        guard !Task.isCancelled,
              lifecycleEpoch == expectedLifecycleEpoch,
              Self.isEffective(config),
              let handler = onEvent else {
            return
        }

        let currentConfig = config
        let currentDate = now()
        let evaluatedPhase = Self.phase(at: currentDate, config: currentConfig, calendar: calendar)

        if evaluatedPhase != lastEmittedPhase {
            lastEmittedPhase = evaluatedPhase
            timerEpoch &+= 1
            teardown.replaceTimerTask(nil)

            let event = DayNightTriggerEvent(
                phase: evaluatedPhase,
                wallpaperID: Self.wallpaperID(for: evaluatedPhase, config: currentConfig),
                config: currentConfig,
                reason: .wakeOrClockChange
            )
            await handler(event)

            guard !Task.isCancelled,
                  lifecycleEpoch == expectedLifecycleEpoch,
                  self.onEvent != nil,
                  Self.isEffective(self.config) else {
                return
            }
        }

        scheduleNextBoundaryTimer(expectedLifecycleEpoch: expectedLifecycleEpoch)
    }

    private enum BoundaryStep: Sendable {
        case stop
        case emittedAndContinue
        case sleep(TimeInterval)
    }

    private func scheduleNextBoundaryTimer(expectedLifecycleEpoch: UInt64) {
        guard lifecycleEpoch == expectedLifecycleEpoch,
              onEvent != nil,
              Self.isEffective(config) else {
            timerEpoch &+= 1
            teardown.replaceTimerTask(nil)
            return
        }

        timerEpoch &+= 1
        let expectedTimerEpoch = timerEpoch
        let sleepFn = self.sleep
        let logger = self.logger

        // Hold only a weak reference while sleeping so deinit runs immediately if owner drops scheduler.
        let task = Task<Void, Never> { [weak self] in
            while !Task.isCancelled {
                guard let step = await self?.nextBoundaryStep(
                    expectedLifecycleEpoch: expectedLifecycleEpoch,
                    expectedTimerEpoch: expectedTimerEpoch
                ) else {
                    return
                }

                switch step {
                case .stop:
                    return
                case .emittedAndContinue:
                    continue
                case .sleep(let delay):
                    do {
                        try await sleepFn(delay)
                    } catch is CancellationError {
                        return
                    } catch {
                        await logger?.log(
                            .warning,
                            category: "DayNightScheduler",
                            "Boundary sleep interrupted: \(error.localizedDescription)"
                        )
                        return
                    }
                }
            }
        }
        teardown.replaceTimerTask(task)
    }

    private func nextBoundaryStep(
        expectedLifecycleEpoch: UInt64,
        expectedTimerEpoch: UInt64
    ) async -> BoundaryStep {
        guard !Task.isCancelled,
              lifecycleEpoch == expectedLifecycleEpoch,
              timerEpoch == expectedTimerEpoch,
              Self.isEffective(config),
              let handler = onEvent else {
            return .stop
        }

        let currentConfig = config
        let currentDate = now()
        let evaluatedPhase = Self.phase(at: currentDate, config: currentConfig, calendar: calendar)

        if evaluatedPhase != lastEmittedPhase {
            lastEmittedPhase = evaluatedPhase
            let event = DayNightTriggerEvent(
                phase: evaluatedPhase,
                wallpaperID: Self.wallpaperID(for: evaluatedPhase, config: currentConfig),
                config: currentConfig,
                reason: .boundary
            )
            await handler(event)
            return .emittedAndContinue
        }

        guard let nextBoundary = Self.nextBoundaryDate(
            after: currentDate,
            config: currentConfig,
            calendar: calendar
        ) else {
            return .stop
        }

        // Enforce a minimum delay so early wakeups or clock slew never trigger a 0s spin loop.
        let rawDelay = nextBoundary.timeIntervalSince(currentDate)
        return .sleep(max(Self.minimumSleepSeconds, rawDelay))
    }
}
