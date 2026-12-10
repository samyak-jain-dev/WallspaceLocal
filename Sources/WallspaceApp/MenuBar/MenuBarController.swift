import AppKit
import Foundation
import WallspaceCore
import WallspaceEngine

@MainActor
private final class MenuActionBox: NSObject {
    let handler: @MainActor () -> Void

    init(handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }
}

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let viewModel: AppViewModel
    private let enableLiveStatusItem: Bool
    private var onOpenMainWindow: (@MainActor () -> Void)?
    private var onOpenSettings: (@MainActor () -> Void)?
    private var onQuit: (@MainActor () -> Void)?

    let menu: NSMenu
    let thumbnailView: ThumbnailMenuItemView
    let controlsRowView: PlaylistControlsRowView

    var isStatusItemVisible: Bool {
        statusItem != nil
    }

    private var statusItem: NSStatusItem?
    private var isMenuOpen = false
    private var isStopped = false

    private var cpuStatItem: NSMenuItem?
    private var memoryStatItem: NSMenuItem?
    private var cacheStatItem: NSMenuItem?
    private var loginItemMenuItem: NSMenuItem?

    private var statsRefreshTask: Task<Void, Never>?
    private var statsRefreshID: UUID?
    private var activeActionTasks: [UUID: Task<Void, Never>] = [:]

    init(
        viewModel: AppViewModel,
        enableLiveStatusItem: Bool = true,
        onOpenMainWindow: @escaping @MainActor () -> Void,
        onOpenSettings: @escaping @MainActor () -> Void,
        onQuit: @escaping @MainActor () -> Void = { NSApplication.shared.terminate(nil) }
    ) {
        self.viewModel = viewModel
        self.enableLiveStatusItem = enableLiveStatusItem
        self.onOpenMainWindow = onOpenMainWindow
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit

        let menu = NSMenu(title: WallspaceCoreInfo.appName)
        menu.autoenablesItems = false
        menu.minimumWidth = MenuBarStyle.itemWidth
        self.menu = menu

        self.thumbnailView = ThumbnailMenuItemView()
        self.controlsRowView = PlaylistControlsRowView()
        super.init()

        self.menu.delegate = self
        configureCustomViewCallbacks()
    }

    func start() {
        isStopped = false
        menu.delegate = self
        configureCustomViewCallbacks()
        syncVisibility()
        rebuildMenu()
    }

    func syncVisibility() {
        guard !isStopped else { return }

        if enableLiveStatusItem {
            if viewModel.showMenuBarIcon {
                if statusItem == nil {
                    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                    if let button = item.button {
                        let icon = NSImage(
                            systemSymbolName: "display.2",
                            accessibilityDescription: WallspaceCoreInfo.appName
                        )
                        icon?.isTemplate = true
                        button.image = icon
                        button.imagePosition = .imageOnly
                        button.toolTip = WallspaceCoreInfo.appName
                        button.setAccessibilityLabel(WallspaceCoreInfo.appName)
                    }
                    item.menu = menu
                    statusItem = item
                }
            } else if let existing = statusItem {
                existing.menu = nil
                NSStatusBar.system.removeStatusItem(existing)
                statusItem = nil
            }
        }

        thumbnailView.update(with: viewModel)
        controlsRowView.update(with: viewModel)
        updateSystemStatTitles()
        loginItemMenuItem?.state = viewModel.loginItemStatus.isEnabled ? .on : .off
    }

    func rebuildMenu() {
        guard !isStopped else { return }

        thumbnailView.update(with: viewModel)
        controlsRowView.update(with: viewModel)

        menu.removeAllItems()
        cpuStatItem = nil
        memoryStatItem = nil
        cacheStatItem = nil
        loginItemMenuItem = nil

        let thumbnailItem = NSMenuItem()
        thumbnailItem.view = thumbnailView
        menu.addItem(thumbnailItem)

        let controlsItem = NSMenuItem()
        controlsItem.view = controlsRowView
        menu.addItem(controlsItem)

        menu.addItem(.separator())

        menu.addItem(makeRecentsSubmenuItem())
        menu.addItem(makePlaylistsSubmenuItem())
        menu.addItem(makePlaybackSpeedSubmenuItem())

        menu.addItem(.separator())

        let cpuItem = makeInfoItem(title: Self.cpuTitle(for: viewModel.systemStats), symbolName: "cpu")
        let memoryItem = makeInfoItem(title: Self.memoryTitle(for: viewModel.systemStats), symbolName: "memorychip")
        let cacheItem = makeInfoItem(title: Self.cacheTitle(for: viewModel.systemStats), symbolName: "internaldrive")
        cpuStatItem = cpuItem
        memoryStatItem = memoryItem
        cacheStatItem = cacheItem
        menu.addItem(cpuItem)
        menu.addItem(memoryItem)
        menu.addItem(cacheItem)

        menu.addItem(makeActionItem(title: "Clear Cache", symbolName: "trash") { [weak self] in
            guard let self else { return }
            self.thumbnailView.cancelLoading()
            self.runAsyncAction {
                await self.viewModel.clearDiskCache()
            }
        })

        menu.addItem(makeActionItem(title: "Clear RAM", symbolName: "eraser") { [weak self] in
            guard let self else { return }
            self.runAsyncAction {
                await self.viewModel.clearRAM()
            }
        })

        menu.addItem(.separator())

        let loginItem = makeActionItem(title: "Start on Login", symbolName: "person.badge.key") { [weak self] in
            guard let self else { return }
            let targetEnabled = !self.viewModel.loginItemStatus.isEnabled
            self.runAsyncAction {
                await self.viewModel.setStartOnLogin(targetEnabled)
            }
        }
        loginItem.state = viewModel.loginItemStatus.isEnabled ? .on : .off
        loginItemMenuItem = loginItem
        menu.addItem(loginItem)

        menu.addItem(makeActionItem(title: "Open WallspaceLocal", symbolName: "macwindow") { [weak self] in
            self?.onOpenMainWindow?()
        })

        menu.addItem(
            makeActionItem(title: "Settings...", symbolName: "gearshape", keyEquivalent: ",") { [weak self] in
                self?.onOpenSettings?()
            }
        )

        menu.addItem(makeActionItem(title: "Hide Menu Bar Icon", symbolName: "eye.slash") { [weak self] in
            guard let self else { return }
            self.runAsyncAction {
                await self.viewModel.setShowMenuBarIcon(false)
            }
        })

        menu.addItem(.separator())

        menu.addItem(
            makeActionItem(title: "Quit WallspaceLocal", symbolName: "power", keyEquivalent: "q") { [weak self] in
                self?.onQuit?()
            }
        )
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard !isStopped, menu === self.menu else { return }
        isMenuOpen = true
        rebuildMenu()

        statsRefreshTask?.cancel()
        let refreshID = UUID()
        statsRefreshID = refreshID
        statsRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.statsRefreshID == refreshID {
                    self.statsRefreshTask = nil
                    self.statsRefreshID = nil
                }
            }
            await self.viewModel.refreshSystemStats()
            guard !Task.isCancelled, !self.isStopped, self.isMenuOpen else { return }
            self.updateSystemStatTitles()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        isMenuOpen = false
        statsRefreshTask?.cancel()
        statsRefreshTask = nil
        statsRefreshID = nil
        thumbnailView.cancelLoading()
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        isMenuOpen = false
        statsRefreshTask?.cancel()
        statsRefreshTask = nil
        statsRefreshID = nil

        for task in activeActionTasks.values {
            task.cancel()
        }
        activeActionTasks.removeAll()

        thumbnailView.cancelLoading()
        thumbnailView.onActivate = nil
        controlsRowView.actions = PlaylistControlsRowView.Actions()

        menu.delegate = nil
        menu.removeAllItems()
        cpuStatItem = nil
        memoryStatItem = nil
        cacheStatItem = nil
        loginItemMenuItem = nil

        if let existing = statusItem {
            existing.menu = nil
            NSStatusBar.system.removeStatusItem(existing)
            statusItem = nil
        }

        onOpenMainWindow = nil
        onOpenSettings = nil
        onQuit = nil
    }

    func waitForPendingActions() async {
        if let statsTask = statsRefreshTask {
            await statsTask.value
        }
        while !activeActionTasks.isEmpty {
            let pending = Array(activeActionTasks.values)
            for task in pending {
                await task.value
            }
        }
    }

    private func configureCustomViewCallbacks() {
        thumbnailView.onActivate = { [weak self] in
            guard let self, !self.isStopped else { return }
            if let currentItem = self.viewModel.currentPreviewWallpaperItem,
               currentItem.availability == .available {
                self.viewModel.closeSearchOverlay()
                self.viewModel.openFullscreen(currentItem)
            }
            self.onOpenMainWindow?()
        }

        controlsRowView.actions = PlaylistControlsRowView.Actions(
            onReapply: { [weak self] in
                guard let self else { return }
                self.runAsyncAction {
                    await self.viewModel.reapplyCurrentWallpaper()
                }
            },
            onPrevious: { [weak self] in
                guard let self else { return }
                self.runAsyncAction {
                    await self.viewModel.stepMenuBarPrevious()
                }
            },
            onTogglePlayPause: { [weak self] in
                guard let self else { return }
                self.runAsyncAction {
                    await self.viewModel.toggleUserPause()
                }
            },
            onNext: { [weak self] in
                guard let self else { return }
                self.runAsyncAction {
                    await self.viewModel.stepMenuBarNext()
                }
            },
            onToggleShuffle: { [weak self] in
                guard let self else { return }
                self.runAsyncAction {
                    await self.viewModel.toggleMenuBarShuffle()
                }
            }
        )
    }

    private func makeRecentsSubmenuItem() -> NSMenuItem {
        let submenu = NSMenu(title: "Recents")
        submenu.autoenablesItems = false

        let recents = Array(viewModel.recentItems.prefix(15))
        if recents.isEmpty {
            let emptyItem = NSMenuItem(title: "No Recent Wallpapers", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            submenu.addItem(emptyItem)
        } else {
            var activeIDs = Set(viewModel.activeAssignments.values)
            if let lockScreenID = viewModel.activeLockScreenWallpaperID {
                activeIDs.insert(lockScreenID)
            }
            for item in recents {
                let symbolName = item.mediaKind == .video ? "film" : "photo"
                let menuItem = makeActionItem(title: item.title, symbolName: symbolName) { [weak self] in
                    guard let self else { return }
                    self.runAsyncAction {
                        await self.viewModel.apply(item, target: .allDisplays)
                    }
                }
                menuItem.state = activeIDs.contains(item.id) ? .on : .off
                submenu.addItem(menuItem)
            }
        }

        let parentItem = NSMenuItem(title: "Recents", action: nil, keyEquivalent: "")
        parentItem.image = menuSymbolImage("clock")
        parentItem.submenu = submenu
        return parentItem
    }

    private func makePlaylistsSubmenuItem() -> NSMenuItem {
        let submenu = NSMenu(title: "Playlists")
        submenu.autoenablesItems = false

        if viewModel.playlists.isEmpty {
            let emptyItem = NSMenuItem(title: "No Playlists Yet", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            submenu.addItem(emptyItem)
        } else {
            for playlist in viewModel.playlists {
                let activeSlot = viewModel.activeSlot(for: playlist.id)
                let title: String
                if let activeSlot {
                    title = "\(playlist.name) (\(Self.slotDisplayLabel(activeSlot)))"
                } else {
                    title = playlist.name
                }
                let menuItem = makeActionItem(title: title, symbolName: "rectangle.stack") { [weak self] in
                    guard let self else { return }
                    self.runAsyncAction {
                        if let currentActiveSlot = self.viewModel.activeSlot(for: playlist.id) {
                            await self.viewModel.stopPlaylistSlot(currentActiveSlot)
                        } else {
                            await self.viewModel.activatePlaylist(playlist.id, for: .combined)
                        }
                    }
                }
                menuItem.state = activeSlot != nil ? .on : .off
                submenu.addItem(menuItem)
            }
        }

        submenu.addItem(.separator())

        submenu.addItem(makeActionItem(title: "Manage Playlists...", symbolName: "slider.horizontal.3") { [weak self] in
            guard let self else { return }
            self.viewModel.closeSearchOverlay()
            self.viewModel.closeFullscreen()
            self.viewModel.selectedTab = .playlists
            self.onOpenMainWindow?()
        })

        let parentItem = NSMenuItem(title: "Playlists", action: nil, keyEquivalent: "")
        parentItem.image = menuSymbolImage("rectangle.stack")
        parentItem.submenu = submenu
        return parentItem
    }

    private func makePlaybackSpeedSubmenuItem() -> NSMenuItem {
        let submenu = NSMenu(title: "Playback Speed")
        submenu.autoenablesItems = false

        for speed in PlaybackSpeed.allCases {
            let menuItem = makeActionItem(title: speed.label, symbolName: nil) { [weak self] in
                guard let self else { return }
                self.runAsyncAction {
                    await self.viewModel.setPlaybackSpeed(speed)
                }
            }
            menuItem.state = (viewModel.playbackSpeed == speed) ? .on : .off
            submenu.addItem(menuItem)
        }

        let parentItem = NSMenuItem(title: "Playback Speed", action: nil, keyEquivalent: "")
        parentItem.image = menuSymbolImage("speedometer")
        parentItem.submenu = submenu
        return parentItem
    }

    private func makeInfoItem(title: String, symbolName: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.image = menuSymbolImage(symbolName)
        return item
    }

    private func makeActionItem(
        title: String,
        symbolName: String?,
        keyEquivalent: String = "",
        handler: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let item = NSMenuItem(
            title: title,
            action: #selector(invokeMenuAction(_:)),
            keyEquivalent: keyEquivalent
        )
        item.target = self
        item.representedObject = MenuActionBox(handler: handler)
        if let symbolName {
            item.image = menuSymbolImage(symbolName)
        }
        return item
    }

    @objc private func invokeMenuAction(_ sender: NSMenuItem) {
        guard !isStopped,
              let box = sender.representedObject as? MenuActionBox else {
            return
        }
        box.handler()
    }

    private func runAsyncAction(_ operation: @escaping @MainActor () async -> Void) {
        guard !isStopped else { return }
        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            defer {
                self?.activeActionTasks.removeValue(forKey: taskID)
            }
            await operation()
        }
        activeActionTasks[taskID] = task
    }

    private func updateSystemStatTitles() {
        let stats = viewModel.systemStats
        cpuStatItem?.title = Self.cpuTitle(for: stats)
        memoryStatItem?.title = Self.memoryTitle(for: stats)
        cacheStatItem?.title = Self.cacheTitle(for: stats)
    }

    private func menuSymbolImage(_ name: String) -> NSImage? {
        MenuBarStyle.symbolImage(name, pointSize: 13, weight: .regular)
    }

    private static func cpuTitle(for stats: SystemStatsSnapshot) -> String {
        let value = stats.cpuPercent.isFinite ? max(0.0, stats.cpuPercent) : 0.0
        return "CPU: \(String(format: "%.1f", value))%"
    }

    private static func memoryTitle(for stats: SystemStatsSnapshot) -> String {
        let value = stats.memoryMB.isFinite ? max(0.0, stats.memoryMB) : 0.0
        return "Memory: \(String(format: "%.1f", value)) MB"
    }

    private static func cacheTitle(for stats: SystemStatsSnapshot) -> String {
        "Disk Cache: \(WallspaceTheme.formatFileSize(stats.cacheBytes))"
    }

    private static func slotDisplayLabel(_ slot: PlaylistSlot) -> String {
        switch slot {
        case .combined: "Combined"
        case .desktopOnly: "Desktop Only"
        case .lockScreenOnly: "Lock Screen Only"
        }
    }
}
