import AppKit
import Foundation
import WallspaceEngine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var viewModel: AppViewModel?
    private(set) var menuBarController: MenuBarController?
    var openMainWindowHandler: (@MainActor () -> Void)?
    var openSettingsWindowHandler: (@MainActor () -> Void)?

    private let enableLiveStatusItem: Bool
    private let terminateHandler: @MainActor () -> Void

    private var queuedDeepLinkURLs: [URL] = []
    private var deepLinkRunnerTask: Task<Void, Never>?
    private var deepLinkRunnerID: UUID?
    private var keepRunningEvaluationTask: Task<Void, Never>?
    private var keepRunningEvaluationID: UUID?
    private var notificationObservers: [NSObjectProtocol] = []
    private var hasFinishedLaunching = false

    override convenience init() {
        self.init(enableLiveStatusItem: true)
    }

    init(
        enableLiveStatusItem: Bool,
        terminateHandler: @escaping @MainActor () -> Void = { NSApplication.shared.terminate(nil) }
    ) {
        self.enableLiveStatusItem = enableLiveStatusItem
        self.terminateHandler = terminateHandler
        super.init()
    }

    var pendingOpenURLCount: Int {
        queuedDeepLinkURLs.count
    }

    var hasActiveDeepLinkTask: Bool {
        deepLinkRunnerTask != nil
    }

    func attach(viewModel: AppViewModel) {
        if self.viewModel !== viewModel {
            self.viewModel?.onMenuBarStateChanged = nil
            menuBarController?.stop()
            menuBarController = nil
            self.viewModel = viewModel
        }

        registerObservers()

        if menuBarController == nil {
            let controller = MenuBarController(
                viewModel: viewModel,
                enableLiveStatusItem: enableLiveStatusItem,
                onOpenMainWindow: { [weak self] in
                    self?.revealOrReopenMainWindow(in: NSApplication.shared)
                },
                onOpenSettings: { [weak self] in
                    self?.revealOrOpenSettingsWindow()
                },
                onQuit: { [weak self] in
                    self?.terminateHandler()
                }
            )
            controller.start()
            menuBarController = controller
        }

        viewModel.onMenuBarStateChanged = { [weak self] in
            self?.handleMenuBarStateChanged()
        }
        handleMenuBarStateChanged()
        startDeepLinkRunnerIfNeeded()
    }

    func waitForPendingDeepLinks() async {
        while true {
            if let runnerTask = deepLinkRunnerTask {
                await runnerTask.value
                continue
            }
            if viewModel != nil && !queuedDeepLinkURLs.isEmpty {
                startDeepLinkRunnerIfNeeded()
                continue
            }
            break
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        hasFinishedLaunching = true
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.appearance = NSAppearance(named: .darkAqua)

        registerObservers()
        configureAllMainWindows(in: app)
        app.activate(ignoringOtherApps: true)

        Task { @MainActor [weak self] in
            await Task.yield()
            self?.configureAllMainWindows(in: NSApplication.shared)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }

        queuedDeepLinkURLs.append(contentsOf: urls)
        startDeepLinkRunnerIfNeeded()

        if hasFinishedLaunching {
            revealOrReopenMainWindow(in: application)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let activeWindow = mainBrowserWindows(in: sender).first(where: { $0.isVisible || $0.isMiniaturized }) {
            if activeWindow.isMiniaturized {
                activeWindow.deminiaturize(nil)
            }
            configureChrome(for: activeWindow)
            activeWindow.makeKeyAndOrderFront(nil)
            sender.activate(ignoringOtherApps: true)
            return false
        }

        sender.activate(ignoringOtherApps: true)
        if flag {
            openMainWindowHandler?()
            return false
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        keepRunningEvaluationTask?.cancel()
        keepRunningEvaluationTask = nil
        keepRunningEvaluationID = nil
        removeObservers()
        deepLinkRunnerTask?.cancel()
        deepLinkRunnerTask = nil
        deepLinkRunnerID = nil
        queuedDeepLinkURLs.removeAll()
        menuBarController?.stop()
        menuBarController = nil
        viewModel?.onMenuBarStateChanged = nil
        viewModel?.shutdown()
    }

    func revealOrOpenSettingsWindow() {
        let application = NSApplication.shared
        if let existing = application.windows.first(where: {
            isSettingsWindow($0) && ($0.isVisible || $0.isMiniaturized)
        }) {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            configureSettingsChrome(for: existing)
            existing.makeKeyAndOrderFront(nil)
            application.activate(ignoringOtherApps: true)
            return
        }

        application.activate(ignoringOtherApps: true)
        openSettingsWindowHandler?()
    }

    func evaluateKeepRunningPolicy(
        in application: NSApplication = .shared,
        excluding closingWindow: NSWindow? = nil
    ) {
        guard let viewModel else { return }
        // Never strand the user without a Dock icon when the menu bar icon is hidden.
        if enableLiveStatusItem, application.activationPolicy() != .regular {
            application.setActivationPolicy(.regular)
        }
        guard !viewModel.keepRunningInMenuBar else { return }
        guard !hasOpenAppWindows(in: application, excluding: closingWindow) else { return }
        terminateHandler()
    }

    private func handleMenuBarStateChanged() {
        if enableLiveStatusItem, NSApplication.shared.activationPolicy() != .regular {
            NSApplication.shared.setActivationPolicy(.regular)
        }
        menuBarController?.syncVisibility()
    }

    private func startDeepLinkRunnerIfNeeded() {
        guard viewModel != nil,
              deepLinkRunnerTask == nil,
              !queuedDeepLinkURLs.isEmpty else {
            return
        }

        let runnerID = UUID()
        deepLinkRunnerID = runnerID
        deepLinkRunnerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.deepLinkRunnerID == runnerID {
                    self.deepLinkRunnerTask = nil
                    self.deepLinkRunnerID = nil
                }
            }
            while !Task.isCancelled,
                  let viewModel = self.viewModel,
                  !self.queuedDeepLinkURLs.isEmpty {
                let nextURL = self.queuedDeepLinkURLs.removeFirst()
                await viewModel.handleDeepLink(nextURL)
            }
        }
    }

    private func registerObservers() {
        guard notificationObservers.isEmpty else { return }
        let center = NotificationCenter.default

        let screenObserver = center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.viewModel?.refreshDisplays()
            }
        }

        let windowMainObserver = center.addObserver(
            forName: NSWindow.didBecomeMainNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let window = notification.object as? NSWindow
            Task { @MainActor [weak self] in
                guard let self, let window else { return }
                self.configureChromeIfManagedWindow(window)
            }
        }

        let windowKeyObserver = center.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let window = notification.object as? NSWindow
            Task { @MainActor [weak self] in
                guard let self, let window else { return }
                self.configureChromeIfManagedWindow(window)
            }
        }

        let windowCloseObserver = center.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let window = notification.object as? NSWindow
            Task { @MainActor [weak self] in
                guard let self, let window else { return }
                guard self.isMainBrowserWindow(window) || self.isSettingsWindow(window) else {
                    return
                }
                self.scheduleKeepRunningPolicyEvaluation(excluding: window)
            }
        }

        notificationObservers = [
            screenObserver,
            windowMainObserver,
            windowKeyObserver,
            windowCloseObserver
        ]
    }

    private func scheduleKeepRunningPolicyEvaluation(excluding closingWindow: NSWindow) {
        keepRunningEvaluationTask?.cancel()
        let evaluationID = UUID()
        keepRunningEvaluationID = evaluationID
        keepRunningEvaluationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.keepRunningEvaluationID == evaluationID {
                    self.keepRunningEvaluationTask = nil
                    self.keepRunningEvaluationID = nil
                }
            }
            await Task.yield()
            guard !Task.isCancelled else { return }
            self.evaluateKeepRunningPolicy(in: NSApplication.shared, excluding: closingWindow)
        }
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        for token in notificationObservers {
            center.removeObserver(token)
        }
        notificationObservers.removeAll()
    }

    private func hasOpenAppWindows(
        in application: NSApplication,
        excluding closingWindow: NSWindow? = nil
    ) -> Bool {
        application.windows.contains { window in
            guard window !== closingWindow else { return false }
            guard isMainBrowserWindow(window) || isSettingsWindow(window) else { return false }
            return window.isVisible || window.isMiniaturized
        }
    }

    private func mainBrowserWindows(in application: NSApplication) -> [NSWindow] {
        application.windows.filter { isMainBrowserWindow($0) }
    }

    private func isMainBrowserWindow(_ window: NSWindow) -> Bool {
        !(window is DesktopWallpaperWindow)
            && !(window is NSPanel)
            && window.sheetParent == nil
            && !isSettingsWindow(window)
            && window.canBecomeMain
    }

    private func isSettingsWindow(_ window: NSWindow) -> Bool {
        guard !(window is DesktopWallpaperWindow),
              !(window is NSPanel),
              window.sheetParent == nil else {
            return false
        }
        if let rawID = window.identifier?.rawValue.lowercased(),
           rawID == "settings" || rawID.hasPrefix("settings-") || rawID.contains(".settings") {
            return true
        }
        return window.title == "Settings"
    }

    private func configureAllMainWindows(in application: NSApplication) {
        for window in mainBrowserWindows(in: application) {
            configureChrome(for: window)
        }
    }

    private func configureChromeIfManagedWindow(_ window: NSWindow) {
        if isMainBrowserWindow(window) {
            configureChrome(for: window)
        } else if isSettingsWindow(window) {
            configureSettingsChrome(for: window)
        }
    }

    private func configureChrome(for window: NSWindow) {
        configureSettingsChrome(for: window)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
    }

    private func configureSettingsChrome(for window: NSWindow) {
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = MenuBarStyle.canvas
    }

    private func revealOrReopenMainWindow(in application: NSApplication) {
        if let activeWindow = mainBrowserWindows(in: application).first(where: { $0.isVisible || $0.isMiniaturized }) {
            if activeWindow.isMiniaturized {
                activeWindow.deminiaturize(nil)
            }
            configureChrome(for: activeWindow)
            activeWindow.makeKeyAndOrderFront(nil)
            application.activate(ignoringOtherApps: true)
            return
        }

        application.activate(ignoringOtherApps: true)
        openMainWindowHandler?()
    }
}
