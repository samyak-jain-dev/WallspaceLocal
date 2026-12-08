import AppKit
import Foundation

public enum MonitorEvent: Sendable, Equatable {
    case screensChanged
    case activeSpaceChanged
    case systemDidWake
}

public protocol MonitorObserving: AnyObject, Sendable {
    func start(onEvent: @escaping @Sendable (MonitorEvent) -> Void)
    func stop()
}

public final class MonitorObserver: MonitorObserving, @unchecked Sendable {
    private struct ObserverRegistration {
        let center: NotificationCenter
        let token: NSObjectProtocol
    }

    private struct PendingDebounce {
        let sequence: UInt64
        let workItem: DispatchWorkItem
    }

    private let appNotificationCenter: NotificationCenter
    private let workspaceNotificationCenter: NotificationCenter
    private let debounceSeconds: TimeInterval

    private let lock = NSLock()
    private let debounceQueue = DispatchQueue(label: "com.wallspacelocal.monitorobserver.debounce", qos: .userInitiated)
    private let deliveryQueue = DispatchQueue(label: "com.wallspacelocal.monitorobserver.delivery", qos: .userInitiated)

    private var generation: UInt64 = 0
    private var nextDebounceSequence: UInt64 = 0
    private var registrations: [ObserverRegistration] = []
    private var pendingDebounces: [MonitorEvent: PendingDebounce] = [:]
    private var activeHandler: (@Sendable (MonitorEvent) -> Void)?

    public init(
        appNotificationCenter: NotificationCenter = .default,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        debounceSeconds: TimeInterval = 0.05
    ) {
        self.appNotificationCenter = appNotificationCenter
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.debounceSeconds = (debounceSeconds.isFinite && debounceSeconds >= 0) ? debounceSeconds : 0.05
    }

    deinit {
        stop()
    }

    public func start(onEvent: @escaping @Sendable (MonitorEvent) -> Void) {
        let staleRegistrations: [ObserverRegistration]
        let staleWorkItems: [DispatchWorkItem]
        let startGeneration: UInt64

        lock.lock()
        generation &+= 1
        startGeneration = generation
        staleRegistrations = registrations
        staleWorkItems = pendingDebounces.values.map(\.workItem)
        registrations.removeAll()
        pendingDebounces.removeAll()
        activeHandler = onEvent
        lock.unlock()

        cleanup(registrations: staleRegistrations, workItems: staleWorkItems)

        // Use queue: nil so tests and non-main posters schedule debounces without needing a spinning RunLoop.
        let newRegistrations = [
            ObserverRegistration(
                center: appNotificationCenter,
                token: appNotificationCenter.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification,
                    object: nil,
                    queue: nil
                ) { [weak self] _ in
                    self?.schedule(event: .screensChanged, tokenGeneration: startGeneration)
                }
            ),
            ObserverRegistration(
                center: workspaceNotificationCenter,
                token: workspaceNotificationCenter.addObserver(
                    forName: NSWorkspace.activeSpaceDidChangeNotification,
                    object: nil,
                    queue: nil
                ) { [weak self] _ in
                    self?.schedule(event: .activeSpaceChanged, tokenGeneration: startGeneration)
                }
            ),
            ObserverRegistration(
                center: workspaceNotificationCenter,
                token: workspaceNotificationCenter.addObserver(
                    forName: NSWorkspace.didWakeNotification,
                    object: nil,
                    queue: nil
                ) { [weak self] _ in
                    self?.schedule(event: .systemDidWake, tokenGeneration: startGeneration)
                }
            )
        ]

        var shouldDiscardNewRegistrations = false
        lock.lock()
        if generation == startGeneration && activeHandler != nil {
            registrations = newRegistrations
        } else {
            shouldDiscardNewRegistrations = true
        }
        lock.unlock()

        if shouldDiscardNewRegistrations {
            cleanup(registrations: newRegistrations, workItems: [])
        }
    }

    public func stop() {
        let staleRegistrations: [ObserverRegistration]
        let staleWorkItems: [DispatchWorkItem]

        lock.lock()
        generation &+= 1
        staleRegistrations = registrations
        staleWorkItems = pendingDebounces.values.map(\.workItem)
        registrations.removeAll()
        pendingDebounces.removeAll()
        activeHandler = nil
        lock.unlock()

        cleanup(registrations: staleRegistrations, workItems: staleWorkItems)
    }

    private func schedule(event: MonitorEvent, tokenGeneration: UInt64) {
        var cancelledWorkItem: DispatchWorkItem?
        var scheduledWorkItem: DispatchWorkItem?

        lock.lock()
        if generation == tokenGeneration && activeHandler != nil {
            cancelledWorkItem = pendingDebounces[event]?.workItem
            nextDebounceSequence &+= 1
            let sequence = nextDebounceSequence
            let workItem = DispatchWorkItem { [weak self] in
                self?.flush(event: event, sequence: sequence, expectedGeneration: tokenGeneration)
            }
            pendingDebounces[event] = PendingDebounce(sequence: sequence, workItem: workItem)
            scheduledWorkItem = workItem
        }
        lock.unlock()

        cancelledWorkItem?.cancel()
        if let scheduledWorkItem {
            if debounceSeconds == 0 {
                debounceQueue.async(execute: scheduledWorkItem)
            } else {
                debounceQueue.asyncAfter(deadline: .now() + debounceSeconds, execute: scheduledWorkItem)
            }
        }
    }

    private func flush(event: MonitorEvent, sequence: UInt64, expectedGeneration: UInt64) {
        let shouldDeliver: Bool

        lock.lock()
        if generation == expectedGeneration,
           pendingDebounces[event]?.sequence == sequence,
           activeHandler != nil {
            pendingDebounces.removeValue(forKey: event)
            shouldDeliver = true
        } else {
            shouldDeliver = false
        }
        lock.unlock()

        guard shouldDeliver else { return }

        deliveryQueue.async { [weak self] in
            guard let self else { return }
            let handler: (@Sendable (MonitorEvent) -> Void)?
            self.lock.lock()
            handler = (self.generation == expectedGeneration) ? self.activeHandler : nil
            self.lock.unlock()

            // Invoked outside self.lock so calling stop() inside onEvent cannot deadlock.
            handler?(event)
        }
    }

    private func cleanup(registrations: [ObserverRegistration], workItems: [DispatchWorkItem]) {
        for workItem in workItems {
            workItem.cancel()
        }
        // Remove observers outside self.lock to avoid lock-order inversion with NotificationCenter.
        for registration in registrations {
            registration.center.removeObserver(registration.token)
        }
    }
}
