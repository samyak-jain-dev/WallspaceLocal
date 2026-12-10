import AppKit
import CoreGraphics
import Foundation

public struct WindowGeometryRecord: Sendable, Equatable {
    public let ownerPID: pid_t
    public let ownerName: String
    public let layer: Int
    public let alpha: Double
    public let isOnscreen: Bool
    public let bounds: CGRect

    public init(
        ownerPID: pid_t,
        ownerName: String,
        layer: Int,
        alpha: Double,
        isOnscreen: Bool,
        bounds: CGRect
    ) {
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.layer = layer
        self.alpha = alpha
        self.isOnscreen = isOnscreen
        self.bounds = bounds
    }
}

public struct DisplayGeometryRecord: Sendable, Equatable {
    public let displayID: String
    public let quartzFrame: CGRect
    public let quartzVisibleFrame: CGRect

    public init(
        displayID: String,
        quartzFrame: CGRect,
        quartzVisibleFrame: CGRect
    ) {
        self.displayID = displayID
        self.quartzFrame = quartzFrame
        self.quartzVisibleFrame = quartzVisibleFrame
    }
}

public protocol FullscreenMonitoring: Sendable {
    func currentOccludedDisplays(includeMaximized: Bool) -> Set<String>
    func start(includeMaximized: Bool, onChange: @escaping @Sendable (Set<String>) -> Void)
    func setIncludeMaximized(_ includeMaximized: Bool)
    func stop()
}

private final class MainThreadDisplayGeometryCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedDisplays: [DisplayGeometryRecord]?

    init() {
        if Thread.isMainThread {
            cachedDisplays = MainActor.assumeIsolated {
                SystemFullscreenMonitor.liveDisplayGeometries()
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                let snapshot = MainActor.assumeIsolated {
                    SystemFullscreenMonitor.liveDisplayGeometries()
                }
                self?.store(snapshot)
            }
        }
    }

    func store(_ displays: [DisplayGeometryRecord]) {
        lock.lock()
        cachedDisplays = displays
        lock.unlock()
    }

    func refreshAsync(completion: (@Sendable () -> Void)? = nil) {
        if Thread.isMainThread {
            let snapshot = MainActor.assumeIsolated {
                SystemFullscreenMonitor.liveDisplayGeometries()
            }
            store(snapshot)
            completion?()
        } else {
            DispatchQueue.main.async { [weak self] in
                let snapshot = MainActor.assumeIsolated {
                    SystemFullscreenMonitor.liveDisplayGeometries()
                }
                self?.store(snapshot)
                completion?()
            }
        }
    }

    func readSynchronously() -> [DisplayGeometryRecord] {
        if Thread.isMainThread {
            let snapshot = MainActor.assumeIsolated {
                SystemFullscreenMonitor.liveDisplayGeometries()
            }
            store(snapshot)
            return snapshot
        }

        lock.lock()
        let cached = cachedDisplays
        lock.unlock()
        if let cached {
            return cached
        }

        var snapshot: [DisplayGeometryRecord] = []
        DispatchQueue.main.sync {
            snapshot = MainActor.assumeIsolated {
                SystemFullscreenMonitor.liveDisplayGeometries()
            }
        }
        store(snapshot)
        return snapshot
    }

    func readForPoll(onPopulated: @escaping @Sendable () -> Void) -> [DisplayGeometryRecord]? {
        if Thread.isMainThread {
            let snapshot = MainActor.assumeIsolated {
                SystemFullscreenMonitor.liveDisplayGeometries()
            }
            store(snapshot)
            return snapshot
        }

        lock.lock()
        let cached = cachedDisplays
        lock.unlock()
        if let cached {
            return cached
        }

        refreshAsync(completion: onPopulated)
        return nil
    }
}

public final class SystemFullscreenMonitor: FullscreenMonitoring, @unchecked Sendable {
    private struct ObserverRegistration {
        let center: NotificationCenter
        let token: NSObjectProtocol
    }

    public static let excludedSystemOwnerNames: Set<String> = [
        "Dock",
        "Window Server",
        "WindowManager",
        "Control Center",
        "Notification Center",
        "SystemUIServer",
        "Wallpaper",
        "loginwindow",
        "Spotlight"
    ]

    private let pollIntervalSeconds: TimeInterval
    private let pollLeewaySeconds: TimeInterval
    private let ownPID: pid_t
    private let appNotificationCenter: NotificationCenter
    private let workspaceNotificationCenter: NotificationCenter
    private let customScreenMetricsProvider: (@Sendable () -> [DisplayGeometryRecord])?
    private let liveScreenCache: MainThreadDisplayGeometryCache?
    private let windowListProvider: @Sendable () -> [WindowGeometryRecord]

    private let lock = NSLock()
    private let evaluationQueue = DispatchQueue(label: "com.wallspacelocal.fullscreenmonitor.eval", qos: .utility)
    private let deliveryQueue = DispatchQueue(label: "com.wallspacelocal.fullscreenmonitor.delivery", qos: .userInitiated)

    private var generation: UInt64 = 0
    private var includeMaximized: Bool = false
    private var lastEmittedDisplays: Set<String>?
    private var activeHandler: (@Sendable (Set<String>) -> Void)?
    private var registrations: [ObserverRegistration] = []
    private var pollTimer: DispatchSourceTimer?

    public init(
        pollIntervalSeconds: TimeInterval = 2.0,
        pollLeewaySeconds: TimeInterval = 0.5,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        appNotificationCenter: NotificationCenter = .default,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        screenMetricsProvider: (@Sendable () -> [DisplayGeometryRecord])? = nil,
        windowListProvider: (@Sendable () -> [WindowGeometryRecord])? = nil
    ) {
        self.pollIntervalSeconds = (pollIntervalSeconds.isFinite && pollIntervalSeconds > 0)
            ? pollIntervalSeconds
            : 2.0
        self.pollLeewaySeconds = (pollLeewaySeconds.isFinite && pollLeewaySeconds >= 0)
            ? pollLeewaySeconds
            : 0.5
        self.ownPID = ownPID
        self.appNotificationCenter = appNotificationCenter
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.customScreenMetricsProvider = screenMetricsProvider
        self.liveScreenCache = (screenMetricsProvider == nil) ? MainThreadDisplayGeometryCache() : nil
        self.windowListProvider = windowListProvider ?? { SystemFullscreenMonitor.readOnScreenWindows() }
    }

    deinit {
        stop()
    }

    public static func cocoaRectToQuartz(_ cocoaRect: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(
            x: cocoaRect.origin.x,
            y: primaryScreenMaxY - cocoaRect.maxY,
            width: cocoaRect.width,
            height: cocoaRect.height
        )
    }

    public static func detectOccludedDisplays(
        windows: [WindowGeometryRecord],
        displays: [DisplayGeometryRecord],
        includeMaximized: Bool,
        ownPID: pid_t
    ) -> Set<String> {
        guard !displays.isEmpty else {
            return []
        }

        var occluded = Set<String>()
        for window in windows {
            guard window.layer == 0,
                  window.alpha > 0.01,
                  window.isOnscreen,
                  window.ownerPID != ownPID,
                  !window.bounds.isNull,
                  !window.bounds.isInfinite,
                  window.bounds.width > 0,
                  window.bounds.height > 0,
                  !excludedSystemOwnerNames.contains(window.ownerName) else {
                continue
            }

            for display in displays where !occluded.contains(display.displayID) {
                if isWindowFullscreen(window.bounds, on: display)
                    || (includeMaximized && isWindowMaximized(window.bounds, on: display)) {
                    occluded.insert(display.displayID)
                }
            }

            if occluded.count == displays.count {
                break
            }
        }

        return occluded
    }

    @MainActor
    public static func liveDisplayGeometries() -> [DisplayGeometryRecord] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            return []
        }
        let primary = screens.first { $0.frame.origin == .zero } ?? screens[0]
        let primaryMaxY = primary.frame.maxY

        return screens.compactMap { screen in
            guard let displayID = screen.wallspaceDisplayID else {
                return nil
            }
            return DisplayGeometryRecord(
                displayID: displayID,
                quartzFrame: cocoaRectToQuartz(screen.frame, primaryScreenMaxY: primaryMaxY),
                quartzVisibleFrame: cocoaRectToQuartz(screen.visibleFrame, primaryScreenMaxY: primaryMaxY)
            )
        }
    }

    public static func readOnScreenWindows() -> [WindowGeometryRecord] {
        // Metadata-only CGWindowList query avoids Accessibility and Screen Recording TCC prompts.
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var records: [WindowGeometryRecord] = []
        records.reserveCapacity(rawList.count)

        for entry in rawList {
            guard let pidNumber = entry[kCGWindowOwnerPID as String] as? NSNumber,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }

            let ownerName = entry[kCGWindowOwnerName as String] as? String ?? ""
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            let isOnscreen = (entry[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true

            records.append(
                WindowGeometryRecord(
                    ownerPID: pid_t(pidNumber.int32Value),
                    ownerName: ownerName,
                    layer: layer,
                    alpha: alpha,
                    isOnscreen: isOnscreen,
                    bounds: bounds
                )
            )
        }

        return records
    }

    public func currentOccludedDisplays(includeMaximized: Bool) -> Set<String> {
        let displays: [DisplayGeometryRecord]
        if let customScreenMetricsProvider {
            displays = customScreenMetricsProvider()
        } else {
            displays = liveScreenCache?.readSynchronously() ?? []
        }
        let windows = windowListProvider()
        return Self.detectOccludedDisplays(
            windows: windows,
            displays: displays,
            includeMaximized: includeMaximized,
            ownPID: ownPID
        )
    }

    public func start(includeMaximized: Bool, onChange: @escaping @Sendable (Set<String>) -> Void) {
        let staleRegistrations: [ObserverRegistration]
        let staleTimer: DispatchSourceTimer?
        let startGeneration: UInt64

        lock.lock()
        generation &+= 1
        startGeneration = generation
        staleRegistrations = registrations
        staleTimer = pollTimer
        registrations.removeAll()
        pollTimer = nil
        self.includeMaximized = includeMaximized
        self.lastEmittedDisplays = nil
        self.activeHandler = onChange
        lock.unlock()

        cleanup(registrations: staleRegistrations, timer: staleTimer)
        liveScreenCache?.refreshAsync()

        let screenToken = appNotificationCenter.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            if let liveScreenCache = self.liveScreenCache {
                liveScreenCache.refreshAsync { [weak self] in
                    self?.scheduleEvaluation(expectedGeneration: startGeneration)
                }
            } else {
                self.scheduleEvaluation(expectedGeneration: startGeneration)
            }
        }

        let workspaceNames: [NSNotification.Name] = [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ]

        var newRegistrations: [ObserverRegistration] = [
            ObserverRegistration(center: appNotificationCenter, token: screenToken)
        ]
        for name in workspaceNames {
            let token = workspaceNotificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.scheduleEvaluation(expectedGeneration: startGeneration)
            }
            newRegistrations.append(ObserverRegistration(center: workspaceNotificationCenter, token: token))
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
            registrations = newRegistrations
            pollTimer = timer
        } else {
            shouldDiscard = true
        }
        lock.unlock()

        if shouldDiscard {
            cleanup(registrations: newRegistrations, timer: timer)
            return
        }

        scheduleEvaluation(expectedGeneration: startGeneration)
    }

    public func setIncludeMaximized(_ includeMaximized: Bool) {
        var targetGeneration: UInt64?

        lock.lock()
        let changed = self.includeMaximized != includeMaximized
        self.includeMaximized = includeMaximized
        if changed && activeHandler != nil {
            targetGeneration = generation
        }
        lock.unlock()

        if let targetGeneration {
            scheduleEvaluation(expectedGeneration: targetGeneration)
        }
    }

    public func stop() {
        let staleRegistrations: [ObserverRegistration]
        let staleTimer: DispatchSourceTimer?

        lock.lock()
        generation &+= 1
        staleRegistrations = registrations
        staleTimer = pollTimer
        registrations.removeAll()
        pollTimer = nil
        lastEmittedDisplays = nil
        activeHandler = nil
        lock.unlock()

        cleanup(registrations: staleRegistrations, timer: staleTimer)
    }

    private func scheduleEvaluation(expectedGeneration: UInt64) {
        evaluationQueue.async { [weak self] in
            self?.evaluateAndEmitIfNeeded(expectedGeneration: expectedGeneration)
        }
    }

    private func evaluateAndEmitIfNeeded(expectedGeneration: UInt64) {
        let currentIncludeMaximized: Bool
        lock.lock()
        guard generation == expectedGeneration, activeHandler != nil else {
            lock.unlock()
            return
        }
        currentIncludeMaximized = includeMaximized
        lock.unlock()

        let displays: [DisplayGeometryRecord]
        if let customScreenMetricsProvider {
            displays = customScreenMetricsProvider()
        } else if let liveScreenCache {
            guard let cachedDisplays = liveScreenCache.readForPoll(onPopulated: { [weak self] in
                self?.scheduleEvaluation(expectedGeneration: expectedGeneration)
            }) else {
                return
            }
            displays = cachedDisplays
        } else {
            displays = []
        }

        let windows = windowListProvider()
        let occluded = Self.detectOccludedDisplays(
            windows: windows,
            displays: displays,
            includeMaximized: currentIncludeMaximized,
            ownPID: ownPID
        )

        var shouldEmit = false
        lock.lock()
        if generation == expectedGeneration,
           activeHandler != nil,
           occluded != lastEmittedDisplays {
            lastEmittedDisplays = occluded
            shouldEmit = true
        }
        lock.unlock()

        guard shouldEmit else { return }

        deliveryQueue.async { [weak self] in
            guard let self else { return }
            let handler: (@Sendable (Set<String>) -> Void)?
            self.lock.lock()
            handler = (self.generation == expectedGeneration) ? self.activeHandler : nil
            self.lock.unlock()

            // Invoked outside self.lock so calling stop() inside onChange cannot deadlock.
            handler?(occluded)
        }
    }

    private func cleanup(registrations: [ObserverRegistration], timer: DispatchSourceTimer?) {
        timer?.cancel()
        for registration in registrations {
            registration.center.removeObserver(registration.token)
        }
    }

    private static func isWindowFullscreen(_ bounds: CGRect, on display: DisplayGeometryRecord) -> Bool {
        guard display.quartzFrame.width > 0, display.quartzFrame.height > 0 else {
            return false
        }
        let intersection = bounds.intersection(display.quartzFrame)
        guard !intersection.isNull else {
            return false
        }
        return intersection.width >= display.quartzFrame.width - 2
            && intersection.height >= display.quartzFrame.height - 2
    }

    private static func isWindowMaximized(_ bounds: CGRect, on display: DisplayGeometryRecord) -> Bool {
        let visibleFrame = display.quartzVisibleFrame
        guard visibleFrame.width > 0, visibleFrame.height > 0 else {
            return false
        }
        let visibleIntersection = bounds.intersection(visibleFrame)
        guard !visibleIntersection.isNull else {
            return false
        }
        let visibleArea = visibleFrame.width * visibleFrame.height
        let intersectionArea = visibleIntersection.width * visibleIntersection.height
        return visibleIntersection.width >= visibleFrame.width * 0.95
            && visibleIntersection.height >= visibleFrame.height * 0.95
            && (intersectionArea / visibleArea) >= 0.92
    }

    private func dispatchTimeInterval(from seconds: TimeInterval) -> DispatchTimeInterval {
        let clamped = max(0.0, min(seconds, 60.0))
        let nanoseconds = Int((clamped * 1_000_000_000).rounded())
        return .nanoseconds(nanoseconds)
    }
}
