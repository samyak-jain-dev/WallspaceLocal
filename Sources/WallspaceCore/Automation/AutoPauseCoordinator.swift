import Foundation

public struct PowerStatusSnapshot: Sendable, Equatable {
    public var isLowPowerModeEnabled: Bool
    public var isOnBattery: Bool
    public var batteryPercent: Int? {
        didSet {
            batteryPercent = Self.clampPercent(batteryPercent)
        }
    }

    public static let acDesktop = PowerStatusSnapshot(
        isLowPowerModeEnabled: false,
        isOnBattery: false,
        batteryPercent: nil
    )

    public init(
        isLowPowerModeEnabled: Bool = false,
        isOnBattery: Bool = false,
        batteryPercent: Int? = nil
    ) {
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.isOnBattery = isOnBattery
        self.batteryPercent = Self.clampPercent(batteryPercent)
    }

    private static func clampPercent(_ value: Int?) -> Int? {
        value.map { min(100, max(0, $0)) }
    }
}

public enum AutoPauseReason: Sendable, Equatable, Hashable {
    case userPaused
    case lowPowerMode
    case onBattery
    case lowBattery(percent: Int, threshold: Int)
    case fullscreenDisplays(count: Int)

    public var label: String {
        switch self {
        case .userPaused:
            return "Paused by user"
        case .lowPowerMode:
            return "Low Power Mode active"
        case .onBattery:
            return "On battery power"
        case .lowBattery(let percent, let threshold):
            return "Battery at \(percent)% (below \(threshold)%)"
        case .fullscreenDisplays(let count):
            return count == 1
                ? "Fullscreen app on 1 display"
                : "Fullscreen app on \(count) displays"
        }
    }
}

public struct AutoPauseStateSnapshot: Sendable, Equatable {
    public let settings: AutoPauseSettings
    public let userPausedAll: Bool
    public let powerAutoPausedAll: Bool
    public let fullscreenAutoPausedDisplays: Set<String>
    public let powerStatus: PowerStatusSnapshot
    public let activeReasons: [AutoPauseReason]

    public var isEffectivelyPausedAll: Bool {
        userPausedAll || powerAutoPausedAll
    }

    public var isAutoPausedAnywhere: Bool {
        powerAutoPausedAll || !fullscreenAutoPausedDisplays.isEmpty
    }

    public var shouldPausePlaylists: Bool {
        settings.pausePlaylistsOnAutoPause && isAutoPausedAnywhere
    }

    public func isDisplayPaused(_ displayID: String) -> Bool {
        userPausedAll || powerAutoPausedAll || fullscreenAutoPausedDisplays.contains(displayID)
    }

    public init(
        settings: AutoPauseSettings = .default,
        userPausedAll: Bool = false,
        powerAutoPausedAll: Bool = false,
        fullscreenAutoPausedDisplays: Set<String> = [],
        powerStatus: PowerStatusSnapshot = .acDesktop,
        activeReasons: [AutoPauseReason] = []
    ) {
        self.settings = settings
        self.userPausedAll = userPausedAll
        self.powerAutoPausedAll = powerAutoPausedAll
        self.fullscreenAutoPausedDisplays = fullscreenAutoPausedDisplays
        self.powerStatus = powerStatus
        self.activeReasons = activeReasons
    }
}

public protocol AutoPauseApplying: Sendable {
    func applyAutoPauseState(_ snapshot: AutoPauseStateSnapshot) async
}

public actor AutoPauseCoordinator {
    private enum LifecycleState {
        case idle
        case running
        case stopped
    }

    private var settings: AutoPauseSettings
    private var userPausedAll: Bool = false
    private var powerStatus: PowerStatusSnapshot
    private var rawFullscreenDisplays: Set<String> = []
    private var applyHandler: (any AutoPauseApplying)?
    private var lastAppliedSnapshot: AutoPauseStateSnapshot?
    private var lifecycleState: LifecycleState = .idle
    private var coordinatorEpoch: UInt64 = 0

    private var isExecutingOperation = false
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        initialSettings: AutoPauseSettings = .default,
        initialPowerStatus: PowerStatusSnapshot = .acDesktop
    ) {
        self.settings = initialSettings
        self.powerStatus = initialPowerStatus
    }

    public static func evaluatePowerAutoPause(
        power: PowerStatusSnapshot,
        settings: AutoPauseSettings
    ) -> Bool {
        if settings.pauseOnLowPowerMode && power.isLowPowerModeEnabled {
            return true
        }
        if settings.alwaysPauseOnBattery && power.isOnBattery {
            return true
        }
        if power.isOnBattery,
           settings.pauseBelowBatteryPercent > 0,
           let pct = power.batteryPercent,
           pct < settings.pauseBelowBatteryPercent {
            return true
        }
        return false
    }

    public static func evaluateSnapshot(
        settings: AutoPauseSettings,
        userPausedAll: Bool,
        powerStatus: PowerStatusSnapshot,
        rawFullscreenDisplays: Set<String>
    ) -> AutoPauseStateSnapshot {
        let powerAutoPausedAll = evaluatePowerAutoPause(power: powerStatus, settings: settings)
        let fullscreenAutoPausedDisplays: Set<String> = settings.pauseOnFullscreen
            ? rawFullscreenDisplays
            : []

        var activeReasons: [AutoPauseReason] = []
        if userPausedAll {
            activeReasons.append(.userPaused)
        }
        if settings.pauseOnLowPowerMode && powerStatus.isLowPowerModeEnabled {
            activeReasons.append(.lowPowerMode)
        }
        if settings.alwaysPauseOnBattery && powerStatus.isOnBattery {
            activeReasons.append(.onBattery)
        }
        if powerStatus.isOnBattery,
           settings.pauseBelowBatteryPercent > 0,
           let pct = powerStatus.batteryPercent,
           pct < settings.pauseBelowBatteryPercent {
            activeReasons.append(.lowBattery(percent: pct, threshold: settings.pauseBelowBatteryPercent))
        }
        if !fullscreenAutoPausedDisplays.isEmpty {
            activeReasons.append(.fullscreenDisplays(count: fullscreenAutoPausedDisplays.count))
        }

        return AutoPauseStateSnapshot(
            settings: settings,
            userPausedAll: userPausedAll,
            powerAutoPausedAll: powerAutoPausedAll,
            fullscreenAutoPausedDisplays: fullscreenAutoPausedDisplays,
            powerStatus: powerStatus,
            activeReasons: activeReasons
        )
    }

    @discardableResult
    public func start(
        settings: AutoPauseSettings,
        initialPowerStatus: PowerStatusSnapshot,
        initialFullscreenDisplays: Set<String> = [],
        applyHandler: any AutoPauseApplying
    ) async -> AutoPauseStateSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        coordinatorEpoch &+= 1
        let expectedEpoch = coordinatorEpoch
        lifecycleState = .running
        self.settings = settings
        self.userPausedAll = false
        self.powerStatus = initialPowerStatus
        self.rawFullscreenDisplays = initialFullscreenDisplays
        self.applyHandler = applyHandler
        self.lastAppliedSnapshot = nil

        let snapshot = currentSnapshot()
        self.lastAppliedSnapshot = snapshot
        await applyHandler.applyAutoPauseState(snapshot)
        return coordinatorEpoch == expectedEpoch ? snapshot : currentSnapshot()
    }

    public func currentSnapshot() -> AutoPauseStateSnapshot {
        Self.evaluateSnapshot(
            settings: settings,
            userPausedAll: userPausedAll,
            powerStatus: powerStatus,
            rawFullscreenDisplays: rawFullscreenDisplays
        )
    }

    @discardableResult
    public func updateSettings(_ settings: AutoPauseSettings) async -> AutoPauseStateSnapshot {
        await performMutation {
            self.settings = settings
        }
    }

    @discardableResult
    public func setUserPausedAll(_ paused: Bool) async -> AutoPauseStateSnapshot {
        await performMutation {
            self.userPausedAll = paused
        }
    }

    @discardableResult
    public func toggleUserPausedAll() async -> AutoPauseStateSnapshot {
        await performMutation {
            self.userPausedAll.toggle()
        }
    }

    @discardableResult
    public func updatePowerStatus(_ status: PowerStatusSnapshot) async -> AutoPauseStateSnapshot {
        await performMutation {
            self.powerStatus = status
        }
    }

    @discardableResult
    public func updateFullscreenDisplays(_ displays: Set<String>) async -> AutoPauseStateSnapshot {
        await performMutation {
            self.rawFullscreenDisplays = displays
        }
    }

    public func stop() {
        coordinatorEpoch &+= 1
        lifecycleState = .stopped
        applyHandler = nil
        lastAppliedSnapshot = nil
        rawFullscreenDisplays.removeAll()
        userPausedAll = false
    }

    private func performMutation(_ mutate: () -> Void) async -> AutoPauseStateSnapshot {
        await acquireOperationLock()
        defer { releaseOperationLock() }

        guard lifecycleState != .stopped else {
            return currentSnapshot()
        }

        let expectedEpoch = coordinatorEpoch
        mutate()
        return await applyIfChanged(expectedEpoch: expectedEpoch)
    }

    private func applyIfChanged(expectedEpoch: UInt64) async -> AutoPauseStateSnapshot {
        let newSnapshot = currentSnapshot()
        guard coordinatorEpoch == expectedEpoch,
              lifecycleState == .running,
              let handler = applyHandler else {
            return newSnapshot
        }
        guard newSnapshot != lastAppliedSnapshot else {
            return newSnapshot
        }

        lastAppliedSnapshot = newSnapshot
        await handler.applyAutoPauseState(newSnapshot)
        return coordinatorEpoch == expectedEpoch ? newSnapshot : currentSnapshot()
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
