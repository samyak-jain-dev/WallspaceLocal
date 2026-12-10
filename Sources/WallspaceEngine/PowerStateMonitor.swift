import Foundation
import IOKit.ps
import WallspaceCore

public protocol PowerStateMonitoring: Sendable {
    func currentStatus() -> PowerStatusSnapshot
    func start(onChange: @escaping @Sendable (PowerStatusSnapshot) -> Void)
    func stop()
}

public final class PowerStateMonitor: PowerStateMonitoring, @unchecked Sendable {
    private let pollIntervalSeconds: TimeInterval
    private let pollLeewaySeconds: TimeInterval
    private let notificationCenter: NotificationCenter
    private let statusProvider: @Sendable () -> PowerStatusSnapshot

    private let lock = NSLock()
    private let evaluationQueue = DispatchQueue(label: "com.wallspacelocal.powerstatemonitor.eval", qos: .utility)
    private let deliveryQueue = DispatchQueue(label: "com.wallspacelocal.powerstatemonitor.delivery", qos: .userInitiated)

    private var generation: UInt64 = 0
    private var lastEmittedStatus: PowerStatusSnapshot?
    private var activeHandler: (@Sendable (PowerStatusSnapshot) -> Void)?
    private var observerToken: NSObjectProtocol?
    private var pollTimer: DispatchSourceTimer?

    public init(
        pollIntervalSeconds: TimeInterval = 10.0,
        pollLeewaySeconds: TimeInterval = 2.0,
        notificationCenter: NotificationCenter = .default,
        statusProvider: @escaping @Sendable () -> PowerStatusSnapshot = { PowerStateMonitor.readSystemPowerStatus() }
    ) {
        self.pollIntervalSeconds = (pollIntervalSeconds.isFinite && pollIntervalSeconds > 0)
            ? pollIntervalSeconds
            : 10.0
        self.pollLeewaySeconds = (pollLeewaySeconds.isFinite && pollLeewaySeconds >= 0)
            ? pollLeewaySeconds
            : 2.0
        self.notificationCenter = notificationCenter
        self.statusProvider = statusProvider
    }

    deinit {
        stop()
    }

    public static func parsePowerSources(
        _ descriptions: [[String: Any]],
        isLowPowerModeEnabled: Bool
    ) -> PowerStatusSnapshot {
        let internalBattery = descriptions.first {
            ($0[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType
        }
        let fallbackBattery = descriptions.first {
            $0[kIOPSCurrentCapacityKey] != nil || $0[kIOPSMaxCapacityKey] != nil
        }

        guard let battery = internalBattery ?? fallbackBattery else {
            return PowerStatusSnapshot(
                isLowPowerModeEnabled: isLowPowerModeEnabled,
                isOnBattery: false,
                batteryPercent: nil
            )
        }

        let powerState = battery[kIOPSPowerSourceStateKey] as? String
        let isOnBattery = (powerState == kIOPSBatteryPowerValue)

        let batteryPercent: Int?
        if let current = (battery[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue,
           let maxCapacity = (battery[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue,
           current.isFinite,
           maxCapacity.isFinite,
           maxCapacity > 0 {
            let rounded = ((current / maxCapacity) * 100.0).rounded()
            batteryPercent = Int(min(100.0, max(0.0, rounded)))
        } else {
            batteryPercent = nil
        }

        return PowerStatusSnapshot(
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            isOnBattery: isOnBattery,
            batteryPercent: batteryPercent
        )
    }

    public static func readSystemPowerStatus() -> PowerStatusSnapshot {
        let isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return parsePowerSources([], isLowPowerModeEnabled: isLowPower)
        }

        var descriptions: [[String: Any]] = []
        descriptions.reserveCapacity(list.count)
        for source in list {
            if let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] {
                descriptions.append(description)
            }
        }

        return parsePowerSources(descriptions, isLowPowerModeEnabled: isLowPower)
    }

    public func currentStatus() -> PowerStatusSnapshot {
        statusProvider()
    }

    public func start(onChange: @escaping @Sendable (PowerStatusSnapshot) -> Void) {
        let staleToken: NSObjectProtocol?
        let staleTimer: DispatchSourceTimer?
        let startGeneration: UInt64

        lock.lock()
        generation &+= 1
        startGeneration = generation
        staleToken = observerToken
        staleTimer = pollTimer
        observerToken = nil
        pollTimer = nil
        lastEmittedStatus = nil
        activeHandler = onChange
        lock.unlock()

        cleanup(token: staleToken, timer: staleTimer)

        let token = notificationCenter.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleEvaluation(expectedGeneration: startGeneration)
        }

        let timer = DispatchSource.makeTimerSource(queue: evaluationQueue)
        timer.schedule(
            deadline: .now() + pollIntervalSeconds,
            repeating: pollIntervalSeconds,
            leeway: dispatchTimeInterval(from: pollLeewaySeconds)
        )
        timer.setEventHandler { [weak self] in
            self?.evaluateAndEmitIfNeeded(expectedGeneration: startGeneration)
        }
        // Resume before storing or cancelling so libdispatch never deallocates a suspended timer.
        timer.resume()

        var shouldDiscard = false
        lock.lock()
        if generation == startGeneration && activeHandler != nil {
            observerToken = token
            pollTimer = timer
        } else {
            shouldDiscard = true
        }
        lock.unlock()

        if shouldDiscard {
            cleanup(token: token, timer: timer)
            return
        }

        scheduleEvaluation(expectedGeneration: startGeneration)
    }

    public func stop() {
        let staleToken: NSObjectProtocol?
        let staleTimer: DispatchSourceTimer?

        lock.lock()
        generation &+= 1
        staleToken = observerToken
        staleTimer = pollTimer
        observerToken = nil
        pollTimer = nil
        lastEmittedStatus = nil
        activeHandler = nil
        lock.unlock()

        cleanup(token: staleToken, timer: staleTimer)
    }

    private func scheduleEvaluation(expectedGeneration: UInt64) {
        evaluationQueue.async { [weak self] in
            self?.evaluateAndEmitIfNeeded(expectedGeneration: expectedGeneration)
        }
    }

    private func evaluateAndEmitIfNeeded(expectedGeneration: UInt64) {
        lock.lock()
        let isActive = (generation == expectedGeneration && activeHandler != nil)
        lock.unlock()
        guard isActive else { return }

        let nextStatus = statusProvider()

        var shouldEmit = false
        lock.lock()
        if generation == expectedGeneration,
           activeHandler != nil,
           nextStatus != lastEmittedStatus {
            lastEmittedStatus = nextStatus
            shouldEmit = true
        }
        lock.unlock()

        guard shouldEmit else { return }

        deliveryQueue.async { [weak self] in
            guard let self else { return }
            let handler: (@Sendable (PowerStatusSnapshot) -> Void)?
            self.lock.lock()
            handler = (self.generation == expectedGeneration) ? self.activeHandler : nil
            self.lock.unlock()

            // Invoked outside self.lock so calling stop() inside onChange cannot deadlock.
            handler?(nextStatus)
        }
    }

    private func cleanup(token: NSObjectProtocol?, timer: DispatchSourceTimer?) {
        timer?.cancel()
        if let token {
            notificationCenter.removeObserver(token)
        }
    }

    private func dispatchTimeInterval(from seconds: TimeInterval) -> DispatchTimeInterval {
        let clamped = max(0.0, min(seconds, 60.0))
        let nanoseconds = Int((clamped * 1_000_000_000).rounded())
        return .nanoseconds(nanoseconds)
    }
}
