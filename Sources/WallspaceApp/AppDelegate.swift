import AppKit
import Foundation
import WallspaceEngine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var viewModel: AppViewModel?
    var openMainWindowHandler: (@MainActor () -> Void)?

    private var queuedDeepLinkURLs: [URL] = []
    private var deepLinkRunnerTask: Task<Void, Never>?
    private var deepLinkRunnerID: UUID?
    private var notificationObservers: [NSObjectProtocol] = []
    private var hasFinishedLaunching = false

    var pendingOpenURLCount: Int {
        queuedDeepLinkURLs.count
    }

    var hasActiveDeepLinkTask: Bool {
        deepLinkRunnerTask != nil
    }

    func attach(viewModel: AppViewModel) {
        if self.viewModel !== viewModel {
            self.viewModel = viewModel
        }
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
        removeObservers()
        deepLinkRunnerTask?.cancel()
        deepLinkRunnerTask = nil
        deepLinkRunnerID = nil
        queuedDeepLinkURLs.removeAll()
        viewModel?.shutdown()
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
                self.configureChromeIfMainBrowserWindow(window)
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
                self.configureChromeIfMainBrowserWindow(window)
            }
        }

        notificationObservers = [screenObserver, windowMainObserver, windowKeyObserver]
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        for token in notificationObservers {
            center.removeObserver(token)
        }
        notificationObservers.removeAll()
    }

    private func mainBrowserWindows(in application: NSApplication) -> [NSWindow] {
        application.windows.filter { isMainBrowserWindow($0) }
    }

    private func isMainBrowserWindow(_ window: NSWindow) -> Bool {
        !(window is DesktopWallpaperWindow)
            && !(window is NSPanel)
            && window.canBecomeMain
    }

    private func configureAllMainWindows(in application: NSApplication) {
        for window in mainBrowserWindows(in: application) {
            configureChrome(for: window)
        }
    }

    private func configureChromeIfMainBrowserWindow(_ window: NSWindow) {
        guard isMainBrowserWindow(window) else { return }
        configureChrome(for: window)
    }

    private func configureChrome(for window: NSWindow) {
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(
            srgbRed: 11.0 / 255.0,
            green: 12.0 / 255.0,
            blue: 15.0 / 255.0,
            alpha: 1.0
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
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
