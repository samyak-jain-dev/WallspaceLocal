import AppKit
import SwiftUI
import WallspaceCore
import WallspaceEngine

enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general
    case playback
    case automation
    case power
    case storage
    case logs
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .playback: "Playback"
        case .automation: "Automation"
        case .power: "Power & Pause"
        case .storage: "Storage & Cache"
        case .logs: "Logs"
        case .about: "About"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .playback: "display"
        case .automation: "clock.arrow.circlepath"
        case .power: "bolt.batteryblock"
        case .storage: "internaldrive"
        case .logs: "doc.text"
        case .about: "info.circle"
        }
    }

    var subtitle: String {
        switch self {
        case .general:
            "Configure startup behavior, Menu Bar visibility, and watched local folders."
        case .playback:
            "Adjust live wallpaper playback speed, static sync, and connected display pins."
        case .automation:
            "Manage Day/Night schedules and macOS Light/Dark appearance switching."
        case .power:
            "Control fullscreen occlusion detection, battery limits, and manual pause."
        case .storage:
            "Inspect live resource usage, manage disk caches, and regenerate starter wallpapers."
        case .logs:
            "Filter, copy, reveal, or clear local WallspaceLocal diagnostic logs."
        case .about:
            "Inspect offline app details and local Application Support, Caches, and log paths."
        }
    }
}

enum LogFilterLevel: String, CaseIterable, Identifiable, Sendable {
    case all
    case info
    case warning
    case error

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .info: "INFO"
        case .warning: "WARNING"
        case .error: "ERROR"
        }
    }

    var tagToken: String? {
        switch self {
        case .all: nil
        case .info: "[INFO]"
        case .warning: "[WARNING]"
        case .error: "[ERROR]"
        }
    }
}

struct SettingsView: View {
    let viewModel: AppViewModel
    var initialSection: SettingsSection = .general

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _selectedSection: State<SettingsSection>
    private var _isRescanningFolders = State(initialValue: false)
    private var _isRefreshingStats = State(initialValue: false)
    private var _isRefreshingLogs = State(initialValue: false)
    private var _logFilterLevel = State(initialValue: LogFilterLevel.all)
    private var _isClearLogsAlertPresented = State(initialValue: false)
    private var _isRegenerateStartersAlertPresented = State(initialValue: false)

    init(viewModel: AppViewModel, initialSection: SettingsSection = .general) {
        self.viewModel = viewModel
        self.initialSection = initialSection
        self._selectedSection = State(initialValue: initialSection)
    }

    private var selectedSection: SettingsSection {
        get { _selectedSection.wrappedValue }
        nonmutating set { _selectedSection.wrappedValue = newValue }
    }

    private var isRescanningFolders: Bool {
        get { _isRescanningFolders.wrappedValue }
        nonmutating set { _isRescanningFolders.wrappedValue = newValue }
    }

    private var isRefreshingStats: Bool {
        get { _isRefreshingStats.wrappedValue }
        nonmutating set { _isRefreshingStats.wrappedValue = newValue }
    }

    private var isRefreshingLogs: Bool {
        get { _isRefreshingLogs.wrappedValue }
        nonmutating set { _isRefreshingLogs.wrappedValue = newValue }
    }

    private var logFilterLevel: LogFilterLevel {
        get { _logFilterLevel.wrappedValue }
        nonmutating set { _logFilterLevel.wrappedValue = newValue }
    }

    private var isClearLogsAlertPresented: Bool {
        get { _isClearLogsAlertPresented.wrappedValue }
        nonmutating set { _isClearLogsAlertPresented.wrappedValue = newValue }
    }

    private var isRegenerateStartersAlertPresented: Bool {
        get { _isRegenerateStartersAlertPresented.wrappedValue }
        nonmutating set { _isRegenerateStartersAlertPresented.wrappedValue = newValue }
    }

    var body: some View {
        HStack(spacing: 0) {
            navigationRail
                .frame(width: 188)
                .frame(maxHeight: .infinity)
                .background(WallspaceTheme.surface)

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(width: 1)

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(WallspaceTheme.canvas)
        }
        .overlay(alignment: .bottom) {
            if let toast = viewModel.activeToast {
                ToastBannerView(toast: toast, onDismiss: viewModel.dismissToast)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WallspaceTheme.canvas)
        .environment(\.colorScheme, .dark)
        .task {
            await refreshAllSettingsData()
        }
        .onChange(of: selectedSection) { _, newSection in
            Task {
                await refreshData(for: newSection)
            }
        }
        .alert(
            "Regenerate Starter Pack?",
            isPresented: Binding(
                get: { isRegenerateStartersAlertPresented },
                set: { isRegenerateStartersAlertPresented = $0 }
            )
        ) {
            Button("Regenerate") {
                Task {
                    await viewModel.regenerateStarterPack()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This recreates the built-in starter wallpapers on disk. Your imported wallpapers and watched folders will not be changed.")
        }
        .alert(
            "Clear Application Logs?",
            isPresented: Binding(
                get: { isClearLogsAlertPresented },
                set: { isClearLogsAlertPresented = $0 }
            )
        ) {
            Button("Clear Logs", role: .destructive) {
                Task {
                    await viewModel.clearLogs()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears all saved lines in \(viewModel.logFileURL.lastPathComponent). New diagnostic events will continue logging here.")
        }
    }

    private var navigationRail: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Settings")
                .font(.title3.bold())
                .foregroundStyle(WallspaceTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.top, 16)
                .padding(.bottom, 8)

            ForEach(SettingsSection.allCases) { section in
                SettingsSidebarTabButton(
                    section: section,
                    isSelected: selectedSection == section,
                    action: {
                        selectedSection = section
                    }
                )
            }

            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private var detailPane: some View {
        if selectedSection == .logs {
            VStack(alignment: .leading, spacing: 18) {
                sectionHeader(for: .logs)
                loadingStatusBannerIfNeeded
                logsSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 18) {
                    sectionHeader(for: selectedSection)
                    loadingStatusBannerIfNeeded
                    selectedSectionBody
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private func sectionHeader(for section: SettingsSection) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(section.title)
                .font(.title2.bold())
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text(section.subtitle)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var loadingStatusBannerIfNeeded: some View {
        switch viewModel.loadingState {
        case .ready:
            EmptyView()
        case .idle:
            settingsLoadingBanner(message: "Preparing local wallpaper library...")
        case .loading(let message):
            settingsLoadingBanner(message: message)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.warningText)
                        .accessibilityHidden(true)

                    Text("Library Initialization Failed")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                }

                Text(message)
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    Task {
                        await viewModel.bootstrap()
                    }
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                .buttonStyle(PrimaryActionButtonStyle())
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WallspaceTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                    .strokeBorder(WallspaceTheme.warningText, lineWidth: 1)
            }
        }
    }

    private func settingsLoadingBanner(message: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(WallspaceTheme.accentReadable)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    @ViewBuilder
    private var selectedSectionBody: some View {
        switch selectedSection {
        case .general:
            generalSection
        case .playback:
            playbackSection
        case .automation:
            AutomationSchedulesSection(viewModel: viewModel)
        case .power:
            powerSection
        case .storage:
            storageSection
        case .logs:
            logsSection
        case .about:
            aboutSection
        }
    }

    // MARK: - General

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            settingsCard(title: "App Startup & Menu Bar") {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 10) {
                            Toggle(
                                "Launch at Login",
                                isOn: Binding(
                                    get: { viewModel.loginItemStatus.isEnabled },
                                    set: { newValue in
                                        Task {
                                            await viewModel.setStartOnLogin(newValue)
                                        }
                                    }
                                )
                            )
                            .toggleStyle(.switch)
                            .tint(WallspaceTheme.accent)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(WallspaceTheme.textPrimary)
                            .disabled(isLoginItemUnavailable)
                            .pointingHandCursor()

                            Spacer(minLength: 8)

                            statusBadge(
                                title: loginItemBadgeTitle,
                                foreground: loginItemStatusColor
                            )
                        }

                        Text("Status: \(viewModel.loginItemStatus.label)")
                            .font(.caption)
                            .foregroundStyle(loginItemCaptionColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    cardDivider

                    Toggle(
                        "Show Menu Bar Icon",
                        isOn: Binding(
                            get: { viewModel.showMenuBarIcon },
                            set: { newValue in
                                Task {
                                    await viewModel.setShowMenuBarIcon(newValue)
                                }
                            }
                        )
                    )
                    .toggleStyle(.switch)
                    .tint(WallspaceTheme.accent)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pointingHandCursor()

                    cardDivider

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(
                            "Keep Running in Menu Bar",
                            isOn: Binding(
                                get: { viewModel.keepRunningInMenuBar },
                                set: { newValue in
                                    Task {
                                        await viewModel.setKeepRunningInMenuBar(newValue)
                                    }
                                }
                            )
                        )
                        .toggleStyle(.switch)
                        .tint(WallspaceTheme.accent)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pointingHandCursor()

                        Text("Closing the main window keeps desktop wallpapers and the Menu Bar controller active. Hiding the Menu Bar icon still keeps the Dock icon visible.")
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            settingsCard(title: "Watched Folders") {
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 10) {
                            Text(watchedFolderSummaryText)
                                .font(.caption)
                                .foregroundStyle(WallspaceTheme.textSecondary)

                            Spacer(minLength: 8)

                            watchedFolderToolbarButtons
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text(watchedFolderSummaryText)
                                .font(.caption)
                                .foregroundStyle(WallspaceTheme.textSecondary)

                            watchedFolderToolbarButtons
                        }
                    }

                    if viewModel.watchedFolders.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No watched folders configured yet.")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(WallspaceTheme.textPrimary)

                            Text("Add a local folder to recursively import supported videos and images without copying files.")
                                .font(.caption)
                                .foregroundStyle(WallspaceTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(WallspaceTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(viewModel.watchedFolders, id: \.self) { path in
                                watchedFolderRow(path: path)
                            }
                        }
                    }
                }
            }
        }
    }

    private var watchedFolderToolbarButtons: some View {
        HStack(spacing: 8) {
            Button {
                Task {
                    await ImportPanelCoordinator.presentAddWatchedFolderPanel(using: viewModel)
                }
            } label: {
                Label("Add Folder", systemImage: "folder.badge.plus")
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .disabled(viewModel.loadingState != .ready)
            .fixedSize(horizontal: true, vertical: false)

            Button {
                Task {
                    await rescanWatchedFolders()
                }
            } label: {
                Label(
                    isRescanningFolders ? "Rescanning..." : "Rescan Folders",
                    systemImage: "arrow.clockwise"
                )
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(viewModel.loadingState != .ready || viewModel.watchedFolders.isEmpty || isRescanningFolders)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func watchedFolderRow(path: String) -> some View {
        let folderURL = URL(fileURLWithPath: path, isDirectory: true)
        let folderName = folderURL.lastPathComponent.isEmpty ? path : folderURL.lastPathComponent
        var isDirectory: ObjCBool = false
        let existsOnDisk = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                watchedFolderInfo(folderName: folderName, path: path, existsOnDisk: existsOnDisk)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                watchedFolderRowButtons(folderURL: folderURL, folderName: folderName, path: path)
            }

            VStack(alignment: .leading, spacing: 10) {
                watchedFolderInfo(folderName: folderName, path: path, existsOnDisk: existsOnDisk)
                watchedFolderRowButtons(folderURL: folderURL, folderName: folderName, path: path)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private func watchedFolderInfo(folderName: String, path: String, existsOnDisk: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(folderName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .lineLimit(1)

                if !existsOnDisk {
                    statusBadge(title: "Missing", foreground: WallspaceTheme.warningText)
                }
            }

            Text(path)
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func watchedFolderRowButtons(folderURL: URL, folderName: String, path: String) -> some View {
        HStack(spacing: 8) {
            Button {
                revealDirectoryOrParent(at: folderURL)
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Reveal \(folderName) in Finder")

            Button {
                Task {
                    await viewModel.removeWatchedFolder(path)
                }
            } label: {
                Label("Remove", systemImage: "trash")
                    .foregroundStyle(WallspaceTheme.dangerText)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Remove \(folderName) from Watched Folders")
        }
    }

    // MARK: - Playback

    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            settingsCard(title: "Video & Quality") {
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 12) {
                            playbackSpeedLabelBlock

                            Spacer(minLength: 10)

                            playbackSpeedMenu
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            playbackSpeedLabelBlock
                                .fixedSize(horizontal: false, vertical: true)

                            playbackSpeedMenu
                        }
                    }

                    cardDivider

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(
                            "Prefer 4K Original Quality",
                            isOn: Binding(
                                get: { viewModel.preferOriginalQuality },
                                set: { enabled in
                                    Task {
                                        await viewModel.setPreferOriginalQuality(enabled)
                                    }
                                }
                            )
                        )
                        .toggleStyle(.switch)
                        .tint(WallspaceTheme.accent)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pointingHandCursor()

                        Text("Play imported and starter videos at original source resolution.")
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textSecondary)
                    }

                    cardDivider

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(
                            "Sync Static Desktop Image",
                            isOn: Binding(
                                get: { viewModel.syncStaticDesktopImage },
                                set: { enabled in
                                    Task {
                                        await viewModel.setSyncStaticDesktopImage(enabled)
                                    }
                                }
                            )
                        )
                        .toggleStyle(.switch)
                        .tint(WallspaceTheme.accent)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pointingHandCursor()

                        Text("Updates the macOS desktop image for Mission Control and login screens while preserving manual Lock Screen overrides.")
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    cardDivider

                    Button {
                        Task {
                            await viewModel.reapplyCurrentWallpaper()
                        }
                    } label: {
                        Label("Reapply Current Wallpaper", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }
            }

            settingsCard(title: "Connected Displays & Pins") {
                VStack(alignment: .leading, spacing: 12) {
                    if viewModel.displays.isEmpty {
                        HStack(alignment: .center, spacing: 12) {
                            Text("No active displays detected.")
                                .font(.subheadline)
                                .foregroundStyle(WallspaceTheme.textSecondary)

                            Spacer(minLength: 8)

                            Button {
                                viewModel.refreshDisplays()
                            } label: {
                                Label("Refresh Displays", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(SecondaryActionButtonStyle())
                        }
                    } else {
                        ForEach(viewModel.displays, id: \.displayID) { display in
                            displayStatusRow(for: display)
                        }
                    }

                    cardDivider

                    lockScreenStatusRow
                }
            }
        }
    }

    private var playbackSpeedLabelBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Playback Speed")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text("Controls live video frame rate speed across active desktop surfaces.")
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textSecondary)
        }
    }

    private var playbackSpeedMenu: some View {
        Menu {
            ForEach(PlaybackSpeed.allCases, id: \.self) { speed in
                Button {
                    Task {
                        await viewModel.setPlaybackSpeed(speed)
                    }
                } label: {
                    if viewModel.playbackSpeed == speed {
                        Label("\(speed.label) (Selected)", systemImage: "checkmark")
                    } else {
                        Text(speed.label)
                    }
                }
            }
        } label: {
            menuPillLabel(text: viewModel.playbackSpeed.label)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Playback Speed: \(viewModel.playbackSpeed.label)")
        .pointingHandCursor()
    }

    private func displayStatusRow(for display: DisplayDescriptor) -> some View {
        let assignedID = viewModel.activeAssignments[display.displayID]
        let assignedItem = viewModel.item(for: assignedID)
        let isPinned = viewModel.perMonitorOverrides[display.displayID] != nil
        let width = max(0, Int(display.frame.width.rounded()))
        let height = max(0, Int(display.frame.height.rounded()))

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                displayInfoBlock(
                    display: display,
                    resolutionText: "\(width) x \(height)",
                    assignedItem: assignedItem,
                    assignedID: assignedID,
                    isPinned: isPinned
                )
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                if isPinned {
                    clearPinButton(for: display)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                displayInfoBlock(
                    display: display,
                    resolutionText: "\(width) x \(height)",
                    assignedItem: assignedItem,
                    assignedID: assignedID,
                    isPinned: isPinned
                )

                if isPinned {
                    clearPinButton(for: display)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(
                    isPinned ? WallspaceTheme.accentReadable : WallspaceTheme.subtleBorder,
                    lineWidth: 1
                )
        }
    }

    private func displayInfoBlock(
        display: DisplayDescriptor,
        resolutionText: String,
        assignedItem: WallpaperItem?,
        assignedID: UUID?,
        isPinned: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(display.localizedName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .lineLimit(1)

                if display.isMain {
                    statusBadge(title: "Main", foreground: WallspaceTheme.textSecondary)
                }

                if isPinned {
                    statusBadge(title: "Pinned", foreground: WallspaceTheme.accentReadable)
                }
            }

            Text("\(resolutionText) | \(assignedWallpaperLabel(item: assignedItem, id: assignedID))")
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .lineLimit(2)
        }
    }

    private func clearPinButton(for display: DisplayDescriptor) -> some View {
        Button {
            Task {
                await viewModel.clearPerMonitorOverride(for: display.displayID)
            }
        } label: {
            Text("Clear Pin")
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Clear Pin for \(display.localizedName)")
    }

    private var lockScreenStatusRow: some View {
        let lockScreenID = viewModel.activeLockScreenWallpaperID
        let lockScreenItem = viewModel.item(for: lockScreenID)
        let statusTitle: String = if let lockScreenItem {
            lockScreenItem.title
        } else if lockScreenID != nil {
            "Assigned wallpaper"
        } else {
            "Matching Desktop"
        }

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                lockScreenInfoBlock(statusTitle: statusTitle, hasOverride: lockScreenID != nil)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                if lockScreenID != nil {
                    clearLockScreenButton
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                lockScreenInfoBlock(statusTitle: statusTitle, hasOverride: lockScreenID != nil)

                if lockScreenID != nil {
                    clearLockScreenButton
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(
                    lockScreenID != nil ? WallspaceTheme.accentReadable : WallspaceTheme.subtleBorder,
                    lineWidth: 1
                )
        }
    }

    private func lockScreenInfoBlock(statusTitle: String, hasOverride: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "lock.display")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.accentReadable)
                    .accessibilityHidden(true)

                Text("Lock Screen")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                if hasOverride {
                    statusBadge(title: "Override", foreground: WallspaceTheme.accentReadable)
                }
            }

            Text(statusTitle)
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .lineLimit(1)
        }
    }

    private var clearLockScreenButton: some View {
        Button {
            Task {
                await viewModel.clearLockScreenOverride()
            }
        } label: {
            Text("Clear Lock Screen Override")
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Power & Pause

    private var powerSection: some View {
        let settings = viewModel.autoPauseSettings
        let powerStatus = viewModel.autoPauseSnapshot.powerStatus
        let isPaused = viewModel.autoPauseSnapshot.isEffectivelyPausedAll
            || !viewModel.autoPauseSnapshot.fullscreenAutoPausedDisplays.isEmpty

        return VStack(alignment: .leading, spacing: 16) {
            settingsCard(title: "Live Status & Quick Controls") {
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 12) {
                            powerStatusSummary(powerStatus: powerStatus, isPaused: isPaused)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                            pauseResumeAllButton
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            powerStatusSummary(powerStatus: powerStatus, isPaused: isPaused)
                            pauseResumeAllButton
                        }
                    }
                }
            }

            settingsCard(title: "Fullscreen & Window Auto-Pause") {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(
                            "Pause on Fullscreen Apps",
                            isOn: Binding(
                                get: { settings.pauseOnFullscreen },
                                set: { enabled in
                                    var updated = settings
                                    updated.pauseOnFullscreen = enabled
                                    Task {
                                        await viewModel.updateAutoPauseSettings(updated)
                                    }
                                }
                            )
                        )
                        .toggleStyle(.switch)
                        .tint(WallspaceTheme.accent)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pointingHandCursor()

                        Text("Uses zero-permission CGWindowList detection. No Accessibility or Screen Recording prompt is needed.")
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    cardDivider

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(
                            "Also Pause on Maximized Windows",
                            isOn: Binding(
                                get: { settings.pauseOnMaximizedWindow },
                                set: { enabled in
                                    var updated = settings
                                    updated.pauseOnMaximizedWindow = enabled
                                    Task {
                                        await viewModel.updateAutoPauseSettings(updated)
                                    }
                                }
                            )
                        )
                        .toggleStyle(.switch)
                        .tint(WallspaceTheme.accent)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .disabled(!settings.pauseOnFullscreen)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pointingHandCursor()

                        Text("Pauses playback on a display when a window fills its visible screen frame.")
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            settingsCard(title: "Battery & Low Power Mode") {
                VStack(alignment: .leading, spacing: 14) {
                    Toggle(
                        "Pause in Low Power Mode",
                        isOn: Binding(
                            get: { settings.pauseOnLowPowerMode },
                            set: { enabled in
                                var updated = settings
                                updated.pauseOnLowPowerMode = enabled
                                Task {
                                    await viewModel.updateAutoPauseSettings(updated)
                                }
                            }
                        )
                    )
                    .toggleStyle(.switch)
                    .tint(WallspaceTheme.accent)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pointingHandCursor()

                    cardDivider

                    Toggle(
                        "Always Pause on Battery",
                        isOn: Binding(
                            get: { settings.alwaysPauseOnBattery },
                            set: { enabled in
                                var updated = settings
                                updated.alwaysPauseOnBattery = enabled
                                Task {
                                    await viewModel.updateAutoPauseSettings(updated)
                                }
                            }
                        )
                    )
                    .toggleStyle(.switch)
                    .tint(WallspaceTheme.accent)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pointingHandCursor()

                    cardDivider

                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 12) {
                            batteryThresholdLabelBlock

                            Spacer(minLength: 10)

                            batteryThresholdMenu(currentThreshold: settings.pauseBelowBatteryPercent, settings: settings)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            batteryThresholdLabelBlock
                                .fixedSize(horizontal: false, vertical: true)

                            batteryThresholdMenu(currentThreshold: settings.pauseBelowBatteryPercent, settings: settings)
                        }
                    }

                    cardDivider

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(
                            "Also Pause Playlist Rotation During Auto-Pause",
                            isOn: Binding(
                                get: { settings.pausePlaylistsOnAutoPause },
                                set: { enabled in
                                    var updated = settings
                                    updated.pausePlaylistsOnAutoPause = enabled
                                    Task {
                                        await viewModel.updateAutoPauseSettings(updated)
                                    }
                                }
                            )
                        )
                        .toggleStyle(.switch)
                        .tint(WallspaceTheme.accent)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pointingHandCursor()

                        Text("By default, playlists keep rotating on schedule while desktop video playback is paused.")
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func powerStatusSummary(powerStatus: PowerStatusSnapshot, isPaused: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: isPaused ? "pause.fill" : "play.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(isPaused ? WallspaceTheme.warningText : WallspaceTheme.successText)
                    .accessibilityHidden(true)

                Text(viewModel.activePauseSummaryLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isPaused ? WallspaceTheme.warningText : WallspaceTheme.successText)
            }

            HStack(spacing: 8) {
                statusBadge(
                    title: powerSourceLabel(for: powerStatus),
                    foreground: powerStatus.isOnBattery ? WallspaceTheme.warningText : WallspaceTheme.textSecondary
                )

                if powerStatus.isLowPowerModeEnabled {
                    statusBadge(title: "Low Power Mode", foreground: WallspaceTheme.warningText)
                }
            }
        }
    }

    @ViewBuilder
    private var pauseResumeAllButton: some View {
        if viewModel.isUserPausedAll {
            Button {
                Task {
                    await viewModel.toggleUserPause()
                }
            } label: {
                Label("Resume All", systemImage: "play.fill")
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
        } else {
            Button {
                Task {
                    await viewModel.toggleUserPause()
                }
            } label: {
                Label("Pause All", systemImage: "pause.fill")
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var batteryThresholdLabelBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Pause Below Battery Level")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text("Automatically pauses on battery when charge drops below this threshold.")
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textSecondary)
        }
    }

    private func batteryThresholdMenu(currentThreshold: Int, settings: AutoPauseSettings) -> some View {
        let baseOptions = [0, 10, 15, 20, 30, 40, 50]
        let options = baseOptions.contains(currentThreshold)
            ? baseOptions
            : (baseOptions + [max(0, currentThreshold)]).sorted()

        return Menu {
            ForEach(options, id: \.self) { threshold in
                Button {
                    var updated = settings
                    updated.pauseBelowBatteryPercent = threshold
                    Task {
                        await viewModel.updateAutoPauseSettings(updated)
                    }
                } label: {
                    let title = batteryThresholdLabel(threshold)
                    if currentThreshold == threshold {
                        Label("\(title) (Selected)", systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            menuPillLabel(text: batteryThresholdLabel(currentThreshold))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Pause Below Battery Level: \(batteryThresholdLabel(currentThreshold))")
        .pointingHandCursor()
    }

    // MARK: - Storage & Cache

    private var storageSection: some View {
        let stats = viewModel.systemStats

        return VStack(alignment: .leading, spacing: 16) {
            settingsCard(title: "Live System Usage") {
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            metricTile(title: "App CPU", value: formattedCPUPercent(stats.cpuPercent))
                            metricTile(title: "App Memory", value: formattedMemoryMB(stats.memoryMB))
                            metricTile(title: "Disk Cache", value: WallspaceTheme.formatFileSize(stats.cacheBytes))
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            metricTile(title: "App CPU", value: formattedCPUPercent(stats.cpuPercent))
                            metricTile(title: "App Memory", value: formattedMemoryMB(stats.memoryMB))
                            metricTile(title: "Disk Cache", value: WallspaceTheme.formatFileSize(stats.cacheBytes))
                        }
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 10) {
                            statsTimestampText(stats.sampledAt)

                            Spacer(minLength: 8)

                            refreshStatsButton
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            statsTimestampText(stats.sampledAt)
                            refreshStatsButton
                        }
                    }
                }
            }

            settingsCard(title: "Cache Maintenance") {
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 12) {
                            autoClearLabelBlock

                            Spacer(minLength: 10)

                            autoClearCacheMenu
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            autoClearLabelBlock
                            autoClearCacheMenu
                        }
                    }

                    cardDivider

                    VStack(alignment: .leading, spacing: 10) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                cacheActionButtons
                            }

                            VStack(alignment: .leading, spacing: 10) {
                                clearDiskAndRAMButtons
                                regenerateStarterPackButton
                            }
                        }

                        Text("Clear Disk Cache removes Thumbnails/, StaticFrames/, and PreparedLockScreen/. Imported wallpapers in Media/ and built-in Starters/ are preserved.")
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func metricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textSecondary)

            Text(value)
                .font(.headline.monospacedDigit().weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private func statsTimestampText(_ sampledAt: Date) -> some View {
        let label: String
        if isRefreshingStats {
            label = "Sampling process stats..."
        } else if sampledAt > .distantPast {
            label = "Last sampled: \(formattedDateTime(sampledAt))"
        } else {
            label = "Press Refresh Stats to sample live CPU, memory, and cache size."
        }

        return HStack(spacing: 6) {
            if isRefreshingStats {
                ProgressView()
                    .controlSize(.small)
                    .tint(WallspaceTheme.accentReadable)
            }
            Text(label)
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textMuted)
        }
    }

    private var refreshStatsButton: some View {
        Button {
            Task {
                await refreshStatsNow()
            }
        } label: {
            Label(
                isRefreshingStats ? "Refreshing..." : "Refresh Stats",
                systemImage: "arrow.clockwise"
            )
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .disabled(isRefreshingStats)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var autoClearLabelBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Auto-Clear Cache")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(WallspaceTheme.textPrimary)

            if let lastCleared = viewModel.lastCacheAutoClearAt {
                Text("Last cleared: \(formattedDateTime(lastCleared))")
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textSecondary)
            } else {
                Text("Automatically clears generated caches on launch after the selected interval.")
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textSecondary)
            }
        }
    }

    private var autoClearCacheMenu: some View {
        let baseOptions = [0, 1, 7, 30]
        let current = max(0, viewModel.cacheAutoClearIntervalDays)
        let options = baseOptions.contains(current) ? baseOptions : (baseOptions + [current]).sorted()

        return Menu {
            ForEach(options, id: \.self) { days in
                Button {
                    Task {
                        await viewModel.setCacheAutoClearIntervalDays(days)
                    }
                } label: {
                    let label = cacheIntervalLabel(days)
                    if current == days {
                        Label("\(label) (Selected)", systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        } label: {
            menuPillLabel(text: cacheIntervalLabel(current))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Auto-Clear Cache: \(cacheIntervalLabel(current))")
        .pointingHandCursor()
    }

    @ViewBuilder
    private var cacheActionButtons: some View {
        clearDiskAndRAMButtons
        regenerateStarterPackButton
    }

    @ViewBuilder
    private var clearDiskAndRAMButtons: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    await viewModel.clearDiskCache()
                }
            } label: {
                Label("Clear Disk Cache", systemImage: "trash")
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)

            Button {
                Task {
                    await viewModel.clearRAM()
                }
            } label: {
                Label("Clear RAM", systemImage: "eraser")
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var regenerateStarterPackButton: some View {
        Button {
            isRegenerateStartersAlertPresented = true
        } label: {
            HStack(spacing: 6) {
                if viewModel.isRegeneratingStarters {
                    ProgressView()
                        .controlSize(.small)
                        .tint(WallspaceTheme.accentReadable)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .accessibilityHidden(true)
                }

                Text(viewModel.isRegeneratingStarters ? "Regenerating..." : "Regenerate Starter Pack")
            }
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .disabled(viewModel.isRegeneratingStarters)
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Logs

    static let maxDisplayedLogLines = 1500
    private static let knownLogLevelTokens = ["[DEBUG]", "[INFO]", "[WARNING]", "[ERROR]"]

    static func filterLogLines(_ rawLog: String, level: LogFilterLevel) -> [String] {
        let lines = rawLog
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        guard let targetToken = level.tagToken else {
            return lines
        }

        var filtered: [String] = []
        var isIncludingCurrentEntry = false

        for line in lines {
            if let entryLevelToken = logEntryLevelToken(for: line) {
                isIncludingCurrentEntry = (entryLevelToken == targetToken)
            }
            if isIncludingCurrentEntry {
                filtered.append(line)
            }
        }
        return filtered
    }

    static func displayedLogTail(from matchingLines: [String]) -> (lines: [String], totalMatchingCount: Int) {
        if matchingLines.count > maxDisplayedLogLines {
            return (Array(matchingLines.suffix(maxDisplayedLogLines)), matchingLines.count)
        }
        return (matchingLines, matchingLines.count)
    }

    private static func logEntryLevelToken(for line: String) -> String? {
        guard line.hasPrefix("["),
              let timestampClose = line.firstIndex(of: "]") else {
            return nil
        }
        let timestamp = line[line.index(after: line.startIndex)..<timestampClose]
        guard !timestamp.isEmpty, !timestamp.contains(" ") else {
            return nil
        }
        let remainder = line[timestampClose...]
        for token in knownLogLevelTokens where remainder.hasPrefix("] \(token) [") {
            return token
        }
        return nil
    }

    private var filteredLogLines: [String] {
        Self.filterLogLines(viewModel.logText, level: logFilterLevel)
    }

    private var rawLogHasEntries: Bool {
        !viewModel.logText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var logsSection: some View {
        let matchingLines = filteredLogLines

        return VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 10) {
                    logFilterControl
                    Spacer(minLength: 8)
                    logActionButtons(matchingLines: matchingLines)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .bottom, spacing: 10) {
                        logFilterControl
                        Spacer(minLength: 8)
                        refreshLogsButton
                    }
                    HStack(spacing: 8) {
                        copyLogsButton(matchingLines: matchingLines)
                        revealLogsButton
                        clearLogsButton
                    }
                }
            }

            logViewerContainer(matchingLines: matchingLines)
                .frame(maxWidth: .infinity, minHeight: 220, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var logFilterControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Level")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textSecondary)

            Menu {
                ForEach(LogFilterLevel.allCases) { level in
                    Button {
                        logFilterLevel = level
                    } label: {
                        if logFilterLevel == level {
                            Label("\(level.title) (Selected)", systemImage: "checkmark")
                        } else {
                            Text(level.title)
                        }
                    }
                }
            } label: {
                menuPillLabel(text: logFilterLevel.title)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Log Level: \(logFilterLevel.title)")
            .pointingHandCursor()
        }
    }

    private func logActionButtons(matchingLines: [String]) -> some View {
        HStack(spacing: 8) {
            refreshLogsButton
            copyLogsButton(matchingLines: matchingLines)
            revealLogsButton
            clearLogsButton
        }
    }

    private var refreshLogsButton: some View {
        Button {
            Task {
                await refreshLogsNow()
            }
        } label: {
            Label(isRefreshingLogs ? "Refreshing..." : "Refresh", systemImage: "arrow.clockwise")
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .disabled(isRefreshingLogs)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func copyLogsButton(matchingLines: [String]) -> some View {
        Button {
            copyFilteredLogs(matchingLines)
        } label: {
            Label("Copy", systemImage: "doc.on.doc")
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .disabled(matchingLines.isEmpty)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var revealLogsButton: some View {
        Button {
            revealFileOrParent(at: viewModel.logFileURL)
        } label: {
            Label("Reveal in Finder", systemImage: "folder")
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
    }

    private var clearLogsButton: some View {
        Button {
            isClearLogsAlertPresented = true
        } label: {
            Label("Clear Logs", systemImage: "trash")
                .foregroundStyle(rawLogHasEntries ? WallspaceTheme.dangerText : WallspaceTheme.textMuted)
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .disabled(!rawLogHasEntries)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func logViewerContainer(matchingLines: [String]) -> some View {
        let tail = Self.displayedLogTail(from: matchingLines)
        let displayedText = tail.lines.joined(separator: "\n")
        let isTruncated = tail.totalMatchingCount > tail.lines.count

        Group {
            if isRefreshingLogs && !rawLogHasEntries {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(WallspaceTheme.accentReadable)
                    Text("Loading log entries...")
                        .font(.subheadline)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else if !rawLogHasEntries {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .font(.title2)
                        .foregroundStyle(WallspaceTheme.textMuted)
                        .accessibilityHidden(true)

                    Text("No log entries recorded yet.")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)

                    Text("Events from wallpaper playback, automation schedules, and folder scans appear here.")
                        .font(.caption)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else if tail.lines.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.title2)
                        .foregroundStyle(WallspaceTheme.textMuted)
                        .accessibilityHidden(true)

                    Text("No log entries match the selected filter.")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)

                    Button("Show All Levels") {
                        logFilterLevel = .all
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                VStack(spacing: 0) {
                    if isTruncated {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(WallspaceTheme.textSecondary)
                                .accessibilityHidden(true)

                            Text("Showing most recent \(Self.maxDisplayedLogLines) of \(tail.totalMatchingCount) matching lines. Copy exports all matching lines.")
                                .font(.caption)
                                .foregroundStyle(WallspaceTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(WallspaceTheme.surfaceElevated)

                        cardDivider
                    }

                    ScrollView(.vertical, showsIndicators: true) {
                        Text(displayedText)
                            .font(.caption.monospaced())
                            .foregroundStyle(WallspaceTheme.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                }
            }
        }
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"

        return VStack(alignment: .leading, spacing: 16) {
            settingsCard(title: WallspaceCoreInfo.appName) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Image(systemName: "display.2")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(WallspaceTheme.accentReadable)
                            .frame(width: 40, height: 40)
                            .background(WallspaceTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                                    .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
                            }
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(WallspaceCoreInfo.appName)
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(WallspaceTheme.textPrimary)

                            Text("Version \(version)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(WallspaceTheme.textSecondary)
                        }
                    }

                    Text("100% local offline macOS live wallpaper studio. All features run locally with zero cloud accounts, paywalls, or telemetry.")
                        .font(.subheadline)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            settingsCard(title: "Local Storage Paths") {
                VStack(alignment: .leading, spacing: 12) {
                    storagePathRow(title: "Application Support", path: viewModel.appSupportDirectoryURL.path)
                    cardDivider
                    storagePathRow(title: "Caches", path: viewModel.cachesDirectoryURL.path)
                    cardDivider
                    storagePathRow(title: "Log File", path: viewModel.logFileURL.path)

                    cardDivider

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            aboutPathActionButtons
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            aboutPathActionButtons
                        }
                    }
                }
            }
        }
    }

    private func storagePathRow(title: String, path: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textSecondary)

            Text(path)
                .font(.caption.monospaced())
                .foregroundStyle(WallspaceTheme.textPrimary)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var aboutPathActionButtons: some View {
        Button {
            ensureDirectoryAndOpen(viewModel.appSupportDirectoryURL)
        } label: {
            Label("Open Data Folder", systemImage: "folder")
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .fixedSize(horizontal: true, vertical: false)

        Button {
            revealFileOrParent(at: viewModel.logFileURL)
        } label: {
            Label("Reveal Log File", systemImage: "doc.text")
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Shared Card & Control Helpers

    private func settingsCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            cardDivider

            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(WallspaceTheme.subtleBorder)
            .frame(height: 1)
    }

    private func menuPillLabel(text: String) -> some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(WallspaceTheme.textPrimary)
                .lineLimit(1)

            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textSecondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
        }
    }

    private func statusBadge(title: String, foreground: Color) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(WallspaceTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                    .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
            }
            .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Formatting & Actions

    private var isLoginItemUnavailable: Bool {
        if case .unavailable = viewModel.loginItemStatus {
            return true
        }
        return false
    }

    private var loginItemBadgeTitle: String {
        switch viewModel.loginItemStatus {
        case .enabled: "Enabled"
        case .disabled: "Disabled"
        case .requiresApproval: "Needs Approval"
        case .unavailable: "Unavailable"
        }
    }

    private var loginItemStatusColor: Color {
        switch viewModel.loginItemStatus {
        case .enabled: WallspaceTheme.successText
        case .disabled: WallspaceTheme.textSecondary
        case .requiresApproval, .unavailable: WallspaceTheme.warningText
        }
    }

    private var loginItemCaptionColor: Color {
        switch viewModel.loginItemStatus {
        case .enabled, .disabled: WallspaceTheme.textSecondary
        case .requiresApproval, .unavailable: WallspaceTheme.warningText
        }
    }

    private var watchedFolderSummaryText: String {
        let count = viewModel.watchedFolders.count
        return count == 1 ? "1 watched folder configured" : "\(count) watched folders configured"
    }

    private func assignedWallpaperLabel(item: WallpaperItem?, id: UUID?) -> String {
        if let item {
            return "Active: \(item.title)"
        }
        return id == nil ? "No wallpaper assigned" : "Assigned wallpaper unavailable"
    }

    private func powerSourceLabel(for status: PowerStatusSnapshot) -> String {
        let source = status.isOnBattery ? "On Battery" : "AC Power"
        if let percent = status.batteryPercent {
            return "\(source) (\(percent)%)"
        }
        return source
    }

    private func batteryThresholdLabel(_ threshold: Int) -> String {
        threshold <= 0 ? "Off" : "\(threshold)%"
    }

    private func cacheIntervalLabel(_ days: Int) -> String {
        switch days {
        case ...0: "Never"
        case 1: "Daily"
        default: "Every \(days) Days"
        }
    }

    private func formattedCPUPercent(_ value: Double) -> String {
        let safe = value.isFinite ? max(0.0, value) : 0.0
        return "\(String(format: "%.1f", safe))%"
    }

    private func formattedMemoryMB(_ value: Double) -> String {
        let safe = value.isFinite ? max(0.0, value) : 0.0
        return "\(String(format: "%.1f", safe)) MB"
    }

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private func formattedDateTime(_ date: Date) -> String {
        Self.dateTimeFormatter.string(from: date)
    }

    private func refreshAllSettingsData() async {
        viewModel.refreshLoginItemStatus()
        isRefreshingStats = true
        isRefreshingLogs = true
        defer {
            isRefreshingStats = false
            isRefreshingLogs = false
        }
        async let statsTask: Void = viewModel.refreshSystemStats()
        async let logsTask: Void = viewModel.refreshLogs()
        _ = await (statsTask, logsTask)
    }

    private func refreshData(for section: SettingsSection) async {
        switch section {
        case .general:
            viewModel.refreshLoginItemStatus()
        case .playback:
            viewModel.refreshDisplays()
        case .storage:
            await refreshStatsNow()
        case .logs:
            await refreshLogsNow()
        case .automation, .power, .about:
            break
        }
    }

    private func refreshStatsNow() async {
        guard !isRefreshingStats else { return }
        isRefreshingStats = true
        defer { isRefreshingStats = false }
        await viewModel.refreshSystemStats()
    }

    private func refreshLogsNow() async {
        guard !isRefreshingLogs else { return }
        isRefreshingLogs = true
        defer { isRefreshingLogs = false }
        await viewModel.refreshLogs()
    }

    private func rescanWatchedFolders() async {
        guard !isRescanningFolders else { return }
        isRescanningFolders = true
        defer { isRescanningFolders = false }
        await viewModel.rescanWatchedFolders()
    }

    private func copyFilteredLogs(_ matchingLines: [String]) {
        let text = matchingLines.joined(separator: "\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let message = matchingLines.count > Self.maxDisplayedLogLines
            ? "Copied all \(matchingLines.count) matching log lines to clipboard."
            : "Copied logs to clipboard."
        viewModel.presentToast(kind: .info, message: message)
    }

    private func revealDirectoryOrParent(at url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let parent = url.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                NSWorkspace.shared.open(parent)
            } else {
                viewModel.presentToast(kind: .warning, message: "Folder not found on disk: \(url.path)")
            }
        }
    }

    private func revealFileOrParent(at url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            ensureDirectoryAndOpen(url.deletingLastPathComponent())
        }
    }

    private func ensureDirectoryAndOpen(_ directoryURL: URL) {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directoryURL)
    }
}

private struct SettingsSidebarTabButton: View {
    let section: SettingsSection
    let isSelected: Bool
    let action: () -> Void

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isHovered = State(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: section.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 18)
                    .accessibilityHidden(true)

                Text(section.title)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? Color.white : (isHovered ? WallspaceTheme.textPrimary : WallspaceTheme.textSecondary))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .pointingHandCursor()
        .accessibilityLabel(section.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var backgroundColor: Color {
        if isSelected {
            return WallspaceTheme.accent
        }
        if isHovered {
            return WallspaceTheme.surfaceElevated
        }
        return Color.clear
    }

    private var borderColor: Color {
        if isSelected {
            return WallspaceTheme.accentReadable
        }
        if isHovered {
            return WallspaceTheme.subtleBorder
        }
        return Color.clear
    }
}
