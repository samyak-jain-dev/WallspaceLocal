import Foundation

public enum SystemAppearanceMode: String, Sendable, Codable, Equatable {
    case light
    case dark
}

public struct LightDarkTriggerEvent: Sendable, Equatable {
    public enum TriggerReason: String, Sendable, Equatable {
        case initial
        case appearanceChanged
        case configUpdate
    }

    public let mode: SystemAppearanceMode
    public let wallpaperID: UUID?
    public let config: LightDarkConfig
    public let reason: TriggerReason

    public init(
        mode: SystemAppearanceMode,
        wallpaperID: UUID?,
        config: LightDarkConfig,
        reason: TriggerReason
    ) {
        self.mode = mode
        self.wallpaperID = wallpaperID
        self.config = config
        self.reason = reason
    }
}

public protocol SystemAppearanceObserving: Sendable {
    func currentAppearance() -> SystemAppearanceMode
    func start(onChange: @escaping @Sendable (SystemAppearanceMode) -> Void)
    func stop()
}

public final class DistributedSystemAppearanceObserver: SystemAppearanceObserving, @unchecked Sendable {
    private static let themeChangedNotification = Notification.Name("AppleInterfaceThemeChangedNotification")

    private let userDefaults: UserDefaults
    private let notificationCenter: NotificationCenter
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var observerToken: NSObjectProtocol?
    private var activeHandler: (@Sendable (SystemAppearanceMode) -> Void)?

    public init(
        userDefaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = DistributedNotificationCenter.default()
    ) {
        self.userDefaults = userDefaults
        self.notificationCenter = notificationCenter
    }

    deinit {
        stop()
    }

    public func currentAppearance() -> SystemAppearanceMode {
        userDefaults.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
    }

    public func start(onChange: @escaping @Sendable (SystemAppearanceMode) -> Void) {
        let staleToken: NSObjectProtocol?
        let startGeneration: UInt64

        lock.lock()
        generation &+= 1
        startGeneration = generation
        staleToken = observerToken
        observerToken = nil
        activeHandler = onChange
        lock.unlock()

        if let staleToken {
            notificationCenter.removeObserver(staleToken)
        }

        let newToken = notificationCenter.addObserver(
            forName: Self.themeChangedNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleThemeNotification(expectedGeneration: startGeneration)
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

    public func stop() {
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

    private func handleThemeNotification(expectedGeneration: UInt64) {
        let handler: (@Sendable (SystemAppearanceMode) -> Void)?
        lock.lock()
        handler = (generation == expectedGeneration) ? activeHandler : nil
        lock.unlock()

        guard let handler else { return }
        // Read live defaults and invoke handler outside lock so stop() inside callback cannot deadlock.
        let mode = currentAppearance()
        handler(mode)
    }
}

private final class AppearanceTeardownState: @unchecked Sendable {
    private let lock = NSLock()
    private var observer: (any SystemAppearanceObserving)?
    private var continuation: AsyncStream<SystemAppearanceMode>.Continuation?
    private var deliveryTask: Task<Void, Never>?

    func attach(
        observer: any SystemAppearanceObserving,
        continuation: AsyncStream<SystemAppearanceMode>.Continuation,
        deliveryTask: Task<Void, Never>
    ) {
        let oldContinuation: AsyncStream<SystemAppearanceMode>.Continuation?
        let oldTask: Task<Void, Never>?

        lock.lock()
        oldContinuation = self.continuation
        oldTask = self.deliveryTask
        self.observer = observer
        self.continuation = continuation
        self.deliveryTask = deliveryTask
        lock.unlock()

        oldContinuation?.finish()
        oldTask?.cancel()
    }

    func teardownAll() {
        let activeObserver: (any SystemAppearanceObserving)?
        let activeContinuation: AsyncStream<SystemAppearanceMode>.Continuation?
        let activeTask: Task<Void, Never>?

        lock.lock()
        activeObserver = observer
        activeContinuation = continuation
        activeTask = deliveryTask
        observer = nil
        continuation = nil
        deliveryTask = nil
        lock.unlock()

        activeObserver?.stop()
        activeContinuation?.finish()
        activeTask?.cancel()
    }
}

public actor LightDarkController {
    private let observer: any SystemAppearanceObserving
    private let logger: AppLogger?
    private let teardown = AppearanceTeardownState()

    private var config: LightDarkConfig = .default
    private var onEvent: (@Sendable (LightDarkTriggerEvent) async -> Void)?
    private var lastEmittedMode: SystemAppearanceMode?
    private var epoch: UInt64 = 0

    public init(
        observer: any SystemAppearanceObserving = DistributedSystemAppearanceObserver(),
        logger: AppLogger? = nil
    ) {
        self.observer = observer
        self.logger = logger
    }

    deinit {
        teardown.teardownAll()
    }

    public static func wallpaperID(for mode: SystemAppearanceMode, config: LightDarkConfig) -> UUID? {
        switch mode {
        case .light:
            return config.lightWallpaperID
        case .dark:
            return config.darkWallpaperID
        }
    }

    public func currentAppearance() -> SystemAppearanceMode {
        observer.currentAppearance()
    }

    public func currentConfig() -> LightDarkConfig {
        config
    }

    public func start(
        config: LightDarkConfig,
        onEvent: @escaping @Sendable (LightDarkTriggerEvent) async -> Void
    ) async {
        stopObservationOnly()
        self.config = config
        self.onEvent = onEvent
        await activateObservation(config: config, reason: .initial)
    }

    public func updateConfig(_ config: LightDarkConfig) async {
        stopObservationOnly()
        self.config = config
        await activateObservation(config: config, reason: .configUpdate)
    }

    private func activateObservation(
        config: LightDarkConfig,
        reason: LightDarkTriggerEvent.TriggerReason
    ) async {
        guard Self.isEffective(config), let handler = self.onEvent else {
            self.lastEmittedMode = nil
            return
        }

        let activationEpoch = epoch
        let mode = observer.currentAppearance()
        self.lastEmittedMode = mode

        let event = LightDarkTriggerEvent(
            mode: mode,
            wallpaperID: Self.wallpaperID(for: mode, config: config),
            config: config,
            reason: reason
        )
        await handler(event)

        guard !Task.isCancelled,
              epoch == activationEpoch,
              self.onEvent != nil,
              Self.isEffective(self.config) else {
            return
        }

        beginSerialObservation(expectedEpoch: activationEpoch)
    }

    public func stop() {
        stopObservationOnly()
        onEvent = nil
        lastEmittedMode = nil
    }

    private static func isEffective(_ config: LightDarkConfig) -> Bool {
        config.isEnabled && (config.applyToDesktop || config.applyToLockScreen)
    }

    private func stopObservationOnly() {
        epoch &+= 1
        teardown.teardownAll()
        observer.stop()
    }

    private func beginSerialObservation(expectedEpoch: UInt64) {
        let (stream, continuation) = AsyncStream<SystemAppearanceMode>.makeStream()
        let deliveryTask = Task { [weak self] in
            for await mode in stream {
                guard !Task.isCancelled else { break }
                await self?.deliverObservedAppearance(mode, expectedEpoch: expectedEpoch)
            }
        }

        teardown.attach(observer: observer, continuation: continuation, deliveryTask: deliveryTask)
        observer.start { mode in
            continuation.yield(mode)
        }

        let latestMode = observer.currentAppearance()
        if latestMode != lastEmittedMode {
            continuation.yield(latestMode)
        }
    }

    private func deliverObservedAppearance(_ mode: SystemAppearanceMode, expectedEpoch: UInt64) async {
        guard !Task.isCancelled,
              epoch == expectedEpoch,
              Self.isEffective(config),
              let handler = onEvent else {
            return
        }

        guard mode != lastEmittedMode else {
            return
        }

        lastEmittedMode = mode
        let currentConfig = config
        let event = LightDarkTriggerEvent(
            mode: mode,
            wallpaperID: Self.wallpaperID(for: mode, config: currentConfig),
            config: currentConfig,
            reason: .appearanceChanged
        )
        await logger?.log(.info, category: "LightDarkController", "Appearance changed to \(mode.rawValue)")
        await handler(event)
    }
}
