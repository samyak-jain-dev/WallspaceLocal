import AppKit
import CoreGraphics
import Foundation
import IOKit.ps
import ServiceManagement
import Testing
@testable import WallspaceCore
@testable import WallspaceEngine

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    @discardableResult
    func mutate<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private enum LoginItemMockError: Error, LocalizedError {
    case permissionDenied

    var errorDescription: String? {
        "Background item management was denied."
    }
}

private final class FakeLoginItemService: LoginItemServiceAdapting, @unchecked Sendable {
    private let lock = NSLock()
    private var currentStatus: SMAppService.Status
    private var registerHandler: ((inout SMAppService.Status) throws -> Void)?
    private var unregisterHandler: ((inout SMAppService.Status) throws -> Void)?
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0

    init(
        status: SMAppService.Status,
        registerHandler: ((inout SMAppService.Status) throws -> Void)? = nil,
        unregisterHandler: ((inout SMAppService.Status) throws -> Void)? = nil
    ) {
        self.currentStatus = status
        self.registerHandler = registerHandler
        self.unregisterHandler = unregisterHandler
    }

    var serviceStatus: SMAppService.Status {
        lock.lock()
        defer { lock.unlock() }
        return currentStatus
    }

    func register() throws {
        lock.lock()
        defer { lock.unlock() }
        registerCalls += 1
        let handler = registerHandler
        if let handler {
            try handler(&currentStatus)
        } else {
            currentStatus = .enabled
        }
    }

    func unregister() throws {
        lock.lock()
        defer { lock.unlock() }
        unregisterCalls += 1
        let handler = unregisterHandler
        if let handler {
            try handler(&currentStatus)
        } else {
            currentStatus = .notRegistered
        }
    }
}

private func awaitStreamCondition<T: Sendable>(
    timeoutSeconds: Double = 2.0,
    stream: AsyncStream<T>,
    predicate: @escaping @Sendable ([T]) -> Bool
) async -> [T] {
    let collected = LockedBox<[T]>([])
    let finished = await withTaskGroup(of: Bool.self) { group in
        group.addTask {
            for await item in stream {
                let isDone = collected.mutate { items in
                    items.append(item)
                    return predicate(items)
                }
                if isDone {
                    return true
                }
            }
            return false
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            return false
        }
        let first = await group.next() ?? false
        group.cancelAll()
        return first
    }
    _ = finished
    return collected.get()
}

@Suite("System Monitors and Login Item Controller Tests")
struct SystemMonitorsTests {
    @Test("SystemFullscreenMonitor converts Cocoa to Quartz coordinates and applies multi-monitor occlusion filters")
    func testFullscreenMonitorQuartzConversionAndMultiMonitorOcclusion() {
        let primaryCocoaFrame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let primaryCocoaVisible = CGRect(x: 0, y: 70, width: 1920, height: 985)
        let upperCocoaFrame = CGRect(x: 0, y: 1080, width: 1920, height: 1080)
        let upperCocoaVisible = CGRect(x: 0, y: 1080, width: 1920, height: 1055)
        let rightCocoaFrame = CGRect(x: 1920, y: 0, width: 2560, height: 1440)
        let rightCocoaVisible = CGRect(x: 1920, y: 0, width: 2560, height: 1415)

        let primaryMaxY = primaryCocoaFrame.maxY

        let primaryQuartzFrame = SystemFullscreenMonitor.cocoaRectToQuartz(primaryCocoaFrame, primaryScreenMaxY: primaryMaxY)
        let primaryQuartzVisible = SystemFullscreenMonitor.cocoaRectToQuartz(primaryCocoaVisible, primaryScreenMaxY: primaryMaxY)
        let upperQuartzFrame = SystemFullscreenMonitor.cocoaRectToQuartz(upperCocoaFrame, primaryScreenMaxY: primaryMaxY)
        let upperQuartzVisible = SystemFullscreenMonitor.cocoaRectToQuartz(upperCocoaVisible, primaryScreenMaxY: primaryMaxY)
        let rightQuartzFrame = SystemFullscreenMonitor.cocoaRectToQuartz(rightCocoaFrame, primaryScreenMaxY: primaryMaxY)
        let rightQuartzVisible = SystemFullscreenMonitor.cocoaRectToQuartz(rightCocoaVisible, primaryScreenMaxY: primaryMaxY)

        #expect(primaryQuartzFrame == CGRect(x: 0, y: 0, width: 1920, height: 1080))
        #expect(primaryQuartzVisible == CGRect(x: 0, y: 25, width: 1920, height: 985))
        #expect(upperQuartzFrame == CGRect(x: 0, y: -1080, width: 1920, height: 1080))
        #expect(upperQuartzVisible == CGRect(x: 0, y: -1055, width: 1920, height: 1055))
        #expect(rightQuartzFrame == CGRect(x: 1920, y: -360, width: 2560, height: 1440))
        #expect(rightQuartzVisible == CGRect(x: 1920, y: -335, width: 2560, height: 1415))

        let displays = [
            DisplayGeometryRecord(displayID: "primary", quartzFrame: primaryQuartzFrame, quartzVisibleFrame: primaryQuartzVisible),
            DisplayGeometryRecord(displayID: "upper", quartzFrame: upperQuartzFrame, quartzVisibleFrame: upperQuartzVisible),
            DisplayGeometryRecord(displayID: "right", quartzFrame: rightQuartzFrame, quartzVisibleFrame: rightQuartzVisible)
        ]
        let ownPID: pid_t = 4242

        // Excluded windows covering the primary display must never occlude.
        let excludedWindows: [WindowGeometryRecord] = [
            WindowGeometryRecord(ownerPID: ownPID, ownerName: "WallspaceLocal", layer: 0, alpha: 1.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 101, ownerName: "Safari", layer: 3, alpha: 1.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 102, ownerName: "Safari", layer: 0, alpha: 0.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 103, ownerName: "Safari", layer: 0, alpha: 1.0, isOnscreen: false, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 104, ownerName: "Dock", layer: 0, alpha: 1.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 105, ownerName: "WindowManager", layer: 0, alpha: 1.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 106, ownerName: "Wallpaper", layer: 0, alpha: 1.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 107, ownerName: "Control Center", layer: 0, alpha: 1.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 108, ownerName: "Window Server", layer: 0, alpha: 1.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 109, ownerName: "Notification Center", layer: 0, alpha: 1.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 110, ownerName: "SystemUIServer", layer: 0, alpha: 1.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 111, ownerName: "loginwindow", layer: 0, alpha: 1.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 112, ownerName: "Spotlight", layer: 0, alpha: 1.0, isOnscreen: true, bounds: primaryQuartzFrame),
            WindowGeometryRecord(ownerPID: 113, ownerName: "Finder", layer: 0, alpha: 1.0, isOnscreen: true, bounds: CGRect(x: 200, y: 120, width: 900, height: 600))
        ]
        #expect(SystemFullscreenMonitor.detectOccludedDisplays(
            windows: excludedWindows,
            displays: displays,
            includeMaximized: true,
            ownPID: ownPID
        ).isEmpty)

        // True fullscreen on upper display occludes only upper display (both modes).
        let upperFullscreen = WindowGeometryRecord(
            ownerPID: 500,
            ownerName: "QuickTime Player",
            layer: 0,
            alpha: 1.0,
            isOnscreen: true,
            bounds: CGRect(x: 0, y: -1080, width: 1919, height: 1079)
        )
        #expect(SystemFullscreenMonitor.detectOccludedDisplays(
            windows: excludedWindows + [upperFullscreen],
            displays: displays,
            includeMaximized: false,
            ownPID: ownPID
        ) == ["upper"])

        // Maximized window on right display occludes right display ONLY when includeMaximized == true.
        let rightMaximized = WindowGeometryRecord(
            ownerPID: 501,
            ownerName: "Xcode",
            layer: 0,
            alpha: 1.0,
            isOnscreen: true,
            bounds: rightQuartzVisible
        )
        #expect(SystemFullscreenMonitor.detectOccludedDisplays(
            windows: [upperFullscreen, rightMaximized],
            displays: displays,
            includeMaximized: false,
            ownPID: ownPID
        ) == ["upper"])
        #expect(SystemFullscreenMonitor.detectOccludedDisplays(
            windows: [upperFullscreen, rightMaximized],
            displays: displays,
            includeMaximized: true,
            ownPID: ownPID
        ) == ["upper", "right"])
    }

    @Test("SystemFullscreenMonitor deduplicates emissions, handles live maximize toggle, and stops cleanly")
    func testFullscreenMonitorDeduplicationLiveToggleAndStop() async throws {
        let display = DisplayGeometryRecord(
            displayID: "main",
            quartzFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            quartzVisibleFrame: CGRect(x: 0, y: 25, width: 1920, height: 985)
        )
        let maximizedWindow = WindowGeometryRecord(
            ownerPID: 888,
            ownerName: "Safari",
            layer: 0,
            alpha: 1.0,
            isOnscreen: true,
            bounds: display.quartzVisibleFrame
        )
        let windowsBox = LockedBox<[WindowGeometryRecord]>([maximizedWindow])
        let appCenter = NotificationCenter()
        let workspaceCenter = NotificationCenter()

        let monitor = SystemFullscreenMonitor(
            pollIntervalSeconds: 0.04,
            pollLeewaySeconds: 0.01,
            ownPID: 9999,
            appNotificationCenter: appCenter,
            workspaceNotificationCenter: workspaceCenter,
            screenMetricsProvider: { [display] },
            windowListProvider: { windowsBox.get() }
        )

        let emissions = LockedBox<[Set<String>]>([])
        let (stream, continuation) = AsyncStream<Set<String>>.makeStream()
        defer {
            monitor.stop()
            continuation.finish()
        }

        monitor.start(includeMaximized: false) { set in
            emissions.mutate { $0.append(set) }
            continuation.yield(set)
        }

        // Wait for initial empty emission and let several polls fire to verify deduplication.
        let initialBatch = await awaitStreamCondition(timeoutSeconds: 1.5, stream: stream) { items in
            items.count >= 1
        }
        #expect(initialBatch == [[]])
        try await Task.sleep(for: .milliseconds(120))
        #expect(emissions.get() == [[]])

        // Live toggle includeMaximized -> true must emit ["main"].
        monitor.setIncludeMaximized(true)
        let afterToggle = await awaitStreamCondition(timeoutSeconds: 1.5, stream: stream) { items in
            items.contains(["main"])
        }
        #expect(afterToggle.last == ["main"])

        // Redundant polls and workspace notifications with identical state must not emit duplicates.
        let countBeforeDuplicate = emissions.get().count
        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try await Task.sleep(for: .milliseconds(120))
        #expect(emissions.get().count == countBeforeDuplicate)

        // Switching to a fullscreen window that changes occluded set from ["main"] to [] emits [].
        windowsBox.set([])
        workspaceCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        let afterClear = await awaitStreamCondition(timeoutSeconds: 1.5, stream: stream) { items in
            items.last == []
        }
        #expect(afterClear.last == [])

        // Stopping must drop all subsequent notifications and polls.
        monitor.stop()
        let countAfterStop = emissions.get().count
        windowsBox.set([maximizedWindow])
        workspaceCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        appCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await Task.sleep(for: .milliseconds(120))
        #expect(emissions.get().count == countAfterStop)
    }

    @Test("PowerStateMonitor parses desktop, AC, battery, Low Power Mode, invalid capacities, and lifecycle")
    func testPowerStateParserAndMonitorLifecycle() async throws {
        // Desktop Mac with zero power sources.
        let desktop = PowerStateMonitor.parsePowerSources([], isLowPowerModeEnabled: false)
        #expect(desktop == PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: false, batteryPercent: nil))

        // MacBook on AC at 85%.
        let acSource: [String: Any] = [
            kIOPSTypeKey: kIOPSInternalBatteryType,
            kIOPSPowerSourceStateKey: kIOPSACPowerValue,
            kIOPSCurrentCapacityKey: 85,
            kIOPSMaxCapacityKey: 100
        ]
        let onAC = PowerStateMonitor.parsePowerSources([acSource], isLowPowerModeEnabled: false)
        #expect(onAC == PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: false, batteryPercent: 85))

        // MacBook on battery at 42%.
        let battery42Source: [String: Any] = [
            kIOPSTypeKey: kIOPSInternalBatteryType,
            kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
            kIOPSCurrentCapacityKey: 42,
            kIOPSMaxCapacityKey: 100
        ]
        let onBattery42 = PowerStateMonitor.parsePowerSources([battery42Source], isLowPowerModeEnabled: false)
        #expect(onBattery42 == PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: 42))

        // MacBook on battery at 15% with Low Power Mode enabled, preferring internal battery over peripheral.
        let peripheralSource: [String: Any] = [
            kIOPSTypeKey: "Accessory",
            kIOPSPowerSourceStateKey: kIOPSACPowerValue,
            kIOPSCurrentCapacityKey: 99,
            kIOPSMaxCapacityKey: 100
        ]
        let battery15Source: [String: Any] = [
            kIOPSTypeKey: kIOPSInternalBatteryType,
            kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
            kIOPSCurrentCapacityKey: 15,
            kIOPSMaxCapacityKey: 100
        ]
        let lowPower15 = PowerStateMonitor.parsePowerSources(
            [peripheralSource, battery15Source],
            isLowPowerModeEnabled: true
        )
        #expect(lowPower15 == PowerStatusSnapshot(isLowPowerModeEnabled: true, isOnBattery: true, batteryPercent: 15))

        // Invalid maxCapacity == 0 must not crash or divide by zero.
        let invalidCapacitySource: [String: Any] = [
            kIOPSTypeKey: kIOPSInternalBatteryType,
            kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
            kIOPSCurrentCapacityKey: 50,
            kIOPSMaxCapacityKey: 0
        ]
        let invalidSnapshot = PowerStateMonitor.parsePowerSources([invalidCapacitySource], isLowPowerModeEnabled: false)
        #expect(invalidSnapshot == PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: nil))

        // Extreme and malformed capacities must clamp cleanly before Int conversion without trapping.
        let hugeCapacitySource: [String: Any] = [
            kIOPSTypeKey: kIOPSInternalBatteryType,
            kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
            kIOPSCurrentCapacityKey: 1e30,
            kIOPSMaxCapacityKey: 1.0
        ]
        let hugeSnapshot = PowerStateMonitor.parsePowerSources([hugeCapacitySource], isLowPowerModeEnabled: false)
        #expect(hugeSnapshot == PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: 100))

        let negativeCapacitySource: [String: Any] = [
            kIOPSTypeKey: kIOPSInternalBatteryType,
            kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
            kIOPSCurrentCapacityKey: -1e30,
            kIOPSMaxCapacityKey: 1.0
        ]
        let negativeSnapshot = PowerStateMonitor.parsePowerSources([negativeCapacitySource], isLowPowerModeEnabled: false)
        #expect(negativeSnapshot == PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: 0))

        let overflowProductSource: [String: Any] = [
            kIOPSTypeKey: kIOPSInternalBatteryType,
            kIOPSPowerSourceStateKey: kIOPSACPowerValue,
            kIOPSCurrentCapacityKey: Double.greatestFiniteMagnitude,
            kIOPSMaxCapacityKey: 0.1
        ]
        let overflowProductSnapshot = PowerStateMonitor.parsePowerSources([overflowProductSource], isLowPowerModeEnabled: false)
        #expect(overflowProductSnapshot == PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: false, batteryPercent: 100))

        let nonFiniteAndNegativeMaxSources: [[String: Any]] = [
            [
                kIOPSTypeKey: kIOPSInternalBatteryType,
                kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
                kIOPSCurrentCapacityKey: Double.infinity,
                kIOPSMaxCapacityKey: 100.0
            ],
            [
                kIOPSTypeKey: kIOPSInternalBatteryType,
                kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
                kIOPSCurrentCapacityKey: Double.nan,
                kIOPSMaxCapacityKey: 100.0
            ],
            [
                kIOPSTypeKey: kIOPSInternalBatteryType,
                kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
                kIOPSCurrentCapacityKey: 50.0,
                kIOPSMaxCapacityKey: -10.0
            ]
        ]
        for malformedSource in nonFiniteAndNegativeMaxSources {
            let snapshot = PowerStateMonitor.parsePowerSources([malformedSource], isLowPowerModeEnabled: false)
            #expect(snapshot == PowerStatusSnapshot(isLowPowerModeEnabled: false, isOnBattery: true, batteryPercent: nil))
        }

        // Monitor lifecycle: initial emission, deduplication, notification update, stop.
        let currentBox = LockedBox<PowerStatusSnapshot>(onAC)
        let center = NotificationCenter()
        let monitor = PowerStateMonitor(
            pollIntervalSeconds: 0.04,
            pollLeewaySeconds: 0.01,
            notificationCenter: center,
            statusProvider: { currentBox.get() }
        )

        let delivered = LockedBox<[PowerStatusSnapshot]>([])
        let (stream, continuation) = AsyncStream<PowerStatusSnapshot>.makeStream()
        defer {
            monitor.stop()
            continuation.finish()
        }

        monitor.start { snapshot in
            delivered.mutate { $0.append(snapshot) }
            continuation.yield(snapshot)
        }

        let initial = await awaitStreamCondition(timeoutSeconds: 1.5, stream: stream) { items in
            items.count >= 1
        }
        #expect(initial == [onAC])
        try await Task.sleep(for: .milliseconds(120))
        #expect(delivered.get() == [onAC])

        currentBox.set(lowPower15)
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        let updated = await awaitStreamCondition(timeoutSeconds: 1.5, stream: stream) { items in
            items.last == lowPower15
        }
        #expect(updated.last == lowPower15)

        let countBeforeDuplicate = delivered.get().count
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(delivered.get().count == countBeforeDuplicate)

        monitor.stop()
        let countAfterStop = delivered.get().count
        currentBox.set(desktop)
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        try await Task.sleep(for: .milliseconds(120))
        #expect(delivered.get().count == countAfterStop)
    }

    @Test("SystemStatsMonitor samples real finite CPU, memory, and disk cache bytes")
    func testSystemStatsMonitorReturnsRealFiniteStats() async throws {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WallspaceSystemStatsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseURL) }

        let paths = StoragePaths.temporary(baseURL: baseURL)
        try paths.ensureDirectoriesExist()

        let expectedBytes: Int64 = 4096
        let cachedThumbnail = paths.thumbnailsDirectory.appendingPathComponent("sample.jpg", isDirectory: false)
        try Data(repeating: 0xAB, count: Int(expectedBytes)).write(to: cachedThumbnail)

        let cacheManager = CacheManager(paths: paths)
        let monitor = SystemStatsMonitor(cacheManager: cacheManager)

        #expect(SystemStatsSnapshot.empty == SystemStatsSnapshot(cpuPercent: 0, memoryMB: 0, cacheBytes: 0, sampledAt: .distantPast))

        let firstSample = await monitor.sampleNow()
        #expect(firstSample.memoryMB > 0)
        #expect(firstSample.memoryMB.isFinite)
        #expect(firstSample.cpuPercent == 0)
        #expect(firstSample.cpuPercent.isFinite)
        #expect(firstSample.cacheBytes == expectedBytes)

        // Do brief work so wall-clock delta is strictly positive between samples.
        var acc = 0
        for index in 1...10_000 {
            acc &+= index &* 3
        }
        _ = acc
        try await Task.sleep(for: .milliseconds(25))

        let secondSample = await monitor.sampleNow()
        #expect(secondSample.memoryMB > 0)
        #expect(secondSample.memoryMB.isFinite)
        #expect(secondSample.cpuPercent >= 0)
        #expect(secondSample.cpuPercent.isFinite)
        #expect(secondSample.cacheBytes == expectedBytes)
        #expect(secondSample.sampledAt >= firstSample.sampledAt)
    }

    @Test("LoginItemController maps SMAppService statuses and guards non-app bundles")
    func testLoginItemControllerMappingAndNonAppBundleFallback() throws {
        let bareBinaryURL = URL(fileURLWithPath: "/tmp/WallspaceLocal")
        let nonAppService = FakeLoginItemService(status: .enabled)
        let nonAppController = LoginItemController(bundleURL: bareBinaryURL, service: nonAppService)

        let nonAppStatus = nonAppController.status()
        if case .unavailable(let reason) = nonAppStatus {
            #expect(reason.contains(".app bundle"))
            #expect(!reason.contains("\u{2014}"))
            #expect(nonAppStatus.isEnabled == false)
            #expect(nonAppStatus.label == reason)
        } else {
            Issue.record("Expected .unavailable for non-.app bundle, got \(nonAppStatus)")
        }

        #expect(throws: LoginItemError.unavailable("Launch at Login requires running WallspaceLocal from its .app bundle.")) {
            try nonAppController.setEnabled(true)
        }
        #expect(nonAppService.registerCalls == 0)
        #expect(nonAppService.unregisterCalls == 0)

        let appBundleURL = URL(fileURLWithPath: "/Applications/WallspaceLocal.app", isDirectory: true)
        let service = FakeLoginItemService(status: .notRegistered)
        let controller = LoginItemController(bundleURL: appBundleURL, service: service)

        #expect(controller.status() == .disabled)
        #expect(controller.status().isEnabled == false)

        let afterEnable = try controller.setEnabled(true)
        #expect(afterEnable == .enabled)
        #expect(afterEnable.isEnabled == true)
        #expect(controller.status() == .enabled)
        #expect(service.registerCalls == 1)

        let afterDisable = try controller.setEnabled(false)
        #expect(afterDisable == .disabled)
        #expect(service.unregisterCalls == 1)

        // When macOS moves status to requiresApproval while throwing from register(), controller surfaces .requiresApproval.
        let approvalService = FakeLoginItemService(
            status: .notRegistered,
            registerHandler: { status in
                status = .requiresApproval
                throw LoginItemMockError.permissionDenied
            }
        )
        let approvalController = LoginItemController(bundleURL: appBundleURL, service: approvalService)
        let approvalResult = try approvalController.setEnabled(true)
        #expect(approvalResult == .requiresApproval)
        #expect(approvalResult.isEnabled == false)
        #expect(!approvalResult.label.isEmpty)

        // When registration fails without approval status, controller throws LoginItemError.registrationFailed.
        let failingService = FakeLoginItemService(
            status: .notRegistered,
            registerHandler: { _ in
                throw LoginItemMockError.permissionDenied
            }
        )
        let failingController = LoginItemController(bundleURL: appBundleURL, service: failingService)
        #expect {
            try failingController.setEnabled(true)
        } throws: { error in
            guard case LoginItemError.registrationFailed(let message) = error else {
                return false
            }
            return !message.isEmpty && !message.contains("\u{2014}")
        }

        #expect(LoginItemController.mapServiceStatus(.enabled) == .enabled)
        #expect(LoginItemController.mapServiceStatus(.notRegistered) == .disabled)
        #expect(LoginItemController.mapServiceStatus(.requiresApproval) == .requiresApproval)
        if case .unavailable(let reason) = LoginItemController.mapServiceStatus(.notFound) {
            #expect(!reason.isEmpty)
        } else {
            Issue.record("Expected .unavailable for .notFound")
        }
    }
}
