import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WallspaceCore

@MainActor
enum ImportPanelCoordinator {
    private(set) static var isPresenting = false

    @discardableResult
    static func presentImportFilesPanel(
        using viewModel: AppViewModel,
        onBeforeImport: (() -> Void)? = nil
    ) async -> Bool {
        guard viewModel.loadingState == .ready, !isPresenting else { return false }
        isPresenting = true
        defer { isPresenting = false }

        let panel = NSOpenPanel()
        panel.title = "Import Wallpapers"
        panel.message = "Choose local video or image files to copy into WallspaceLocal."
        panel.prompt = "Import"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.resolvesAliases = true

        let supportedExtensions = MediaFileSupport.supportedVideoExtensions
            .union(MediaFileSupport.supportedImageExtensions)
            .sorted()
        panel.allowedContentTypes = supportedExtensions.compactMap { UTType(filenameExtension: $0) }

        let response = await beginModalPanel(panel)
        guard response == .OK else { return false }
        let selectedURLs = panel.urls
        guard !selectedURLs.isEmpty else { return false }

        onBeforeImport?()
        await viewModel.importFiles(selectedURLs)
        return true
    }

    @discardableResult
    static func presentAddWatchedFolderPanel(
        using viewModel: AppViewModel,
        onBeforeWatch: (() -> Void)? = nil
    ) async -> Bool {
        guard viewModel.loadingState == .ready, !isPresenting else { return false }
        isPresenting = true
        defer { isPresenting = false }

        let panel = NSOpenPanel()
        panel.title = "Add Watched Folder"
        panel.message = "Choose a folder to monitor recursively for supported videos and images."
        panel.prompt = "Watch Folder"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.resolvesAliases = true

        let response = await beginModalPanel(panel)
        guard response == .OK, let folderURL = panel.url else { return false }

        onBeforeWatch?()
        await viewModel.addWatchedFolder(folderURL)
        return true
    }

    private static func beginModalPanel(_ panel: NSOpenPanel) async -> NSApplication.ModalResponse {
        if let window = NSApplication.shared.keyWindow ?? NSApplication.shared.mainWindow {
            return await panel.beginSheetModal(for: window)
        }
        return await panel.begin()
    }
}

struct RootShellView: View {
    let viewModel: AppViewModel
    var onImportRequested: (() -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil

    private var isAnyModalPresented: Bool {
        viewModel.isSearchOverlayPresented || viewModel.fullscreenItem != nil
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topNavigationBar

                Rectangle()
                    .fill(WallspaceTheme.subtleBorder)
                    .frame(height: 1)

                tabContentRouter
            }
            .disabled(isAnyModalPresented)
            .accessibilityHidden(isAnyModalPresented)

            if let fullscreenItem = viewModel.fullscreenItem {
                FullscreenPreviewView(item: fullscreenItem, viewModel: viewModel)
                    .disabled(viewModel.isSearchOverlayPresented)
                    .accessibilityHidden(viewModel.isSearchOverlayPresented)
                    .zIndex(1)
            }

            if viewModel.isSearchOverlayPresented {
                SearchOverlayView(viewModel: viewModel)
                    .zIndex(2)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = viewModel.activeToast {
                ToastBannerView(toast: toast, onDismiss: viewModel.dismissToast)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
                    .zIndex(3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WallspaceTheme.canvas)
        .environment(\.colorScheme, .dark)
        .onExitCommand {
            handleEscapeCommand()
        }
        .task {
            await viewModel.bootstrap()
        }
    }

    private var topNavigationBar: some View {
        ViewThatFits(in: .horizontal) {
            navigationBarRow(compact: false, showBrandTitle: true, compactActions: false)
            navigationBarRow(compact: true, showBrandTitle: true, compactActions: false)
            navigationBarRow(compact: true, showBrandTitle: false, compactActions: false)
            navigationBarRow(compact: true, showBrandTitle: false, compactActions: true)
        }
        .frame(height: 56)
        .frame(maxWidth: .infinity)
        .background(WallspaceTheme.surface)
    }

    private func navigationBarRow(compact: Bool, showBrandTitle: Bool, compactActions: Bool) -> some View {
        HStack(spacing: compact ? 10 : 16) {
            brandLockup(showTitle: showBrandTitle)

            HStack(spacing: compact ? 4 : 6) {
                ForEach(WallspaceTab.allCases) { tab in
                    RootNavTabButton(
                        tab: tab,
                        isSelected: viewModel.selectedTab == tab,
                        compact: compact,
                        action: {
                            viewModel.selectedTab = tab
                        }
                    )
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: compact ? 6 : 12)

            HStack(spacing: compact ? 8 : 10) {
                if viewModel.activeLockScreenWallpaperID != nil {
                    lockScreenStatusPill(compact: compact)
                }

                RootSearchTriggerButton(compact: compact, iconOnly: compactActions) {
                    viewModel.openSearchOverlay()
                }

                Button {
                    triggerImport()
                } label: {
                    if compactActions {
                        Image(systemName: "square.and.arrow.down")
                            .frame(width: 14, height: 14)
                    } else {
                        Label("Import", systemImage: "square.and.arrow.down")
                    }
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .disabled(viewModel.loadingState != .ready)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Import Wallpapers")
                .help("Import Wallpapers (Command+I)")

                if let onOpenSettings {
                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape")
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Open Settings")
                    .help("Settings (Command+,)")
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, 76)
        .padding(.trailing, compact ? 16 : 20)
    }

    private func brandLockup(showTitle: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "display.2")
                .font(.body.weight(.semibold))
                .foregroundStyle(WallspaceTheme.accentReadable)
                .accessibilityHidden(true)

            if showTitle {
                Text(WallspaceCoreInfo.appName)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .lineLimit(1)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(WallspaceCoreInfo.appName)
    }

    private func lockScreenStatusPill(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.display")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WallspaceTheme.accentReadable)
                .accessibilityHidden(true)

            Text("Lock Screen")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)
                .lineLimit(1)

            Button {
                Task {
                    await viewModel.clearLockScreenOverride()
                }
            } label: {
                if compact {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .padding(4)
                        .background(WallspaceTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
                } else {
                    Text("Clear")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(WallspaceTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
                }
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .accessibilityLabel("Clear Lock Screen Wallpaper")
            .help("Clear Lock Screen Wallpaper")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var tabContentRouter: some View {
        Group {
            switch viewModel.selectedTab {
            case .home:
                HomeView(viewModel: viewModel, onImportRequested: triggerImport)
            case .explore:
                ExploreView(viewModel: viewModel)
            case .popular:
                PopularView(viewModel: viewModel, onImportRequested: triggerImport)
            case .playlists:
                PlaylistsView(viewModel: viewModel)
            case .custom:
                CustomView(viewModel: viewModel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleEscapeCommand() {
        if viewModel.isSearchOverlayPresented {
            viewModel.closeSearchOverlay()
        } else if viewModel.fullscreenItem != nil {
            viewModel.closeFullscreen()
        } else if viewModel.activeToast != nil {
            viewModel.dismissToast()
        }
    }

    private func triggerImport() {
        guard viewModel.loadingState == .ready else { return }
        if let onImportRequested {
            onImportRequested()
        } else {
            Task {
                await ImportPanelCoordinator.presentImportFilesPanel(using: viewModel)
            }
        }
    }

    @MainActor
    static func presentImportFilesPanel(using viewModel: AppViewModel) async {
        await ImportPanelCoordinator.presentImportFilesPanel(using: viewModel)
    }
}

private struct RootNavTabButton: View {
    let tab: WallspaceTab
    let isSelected: Bool
    let compact: Bool
    let action: () -> Void

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isHovered = State(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 5 : 6) {
                Image(systemName: tab.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHidden(true)

                Text(tab.title)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? Color.white : (isHovered ? WallspaceTheme.textPrimary : WallspaceTheme.textSecondary))
            .padding(.horizontal, compact ? 9 : 12)
            .padding(.vertical, 7)
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovering in
            isHovered = hovering
        }
        .pointingHandCursor()
        .accessibilityLabel(tab.title)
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
}

private struct RootSearchTriggerButton: View {
    let compact: Bool
    var iconOnly: Bool = false
    let action: () -> Void

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isHovered = State(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .frame(width: iconOnly ? 14 : nil, height: iconOnly ? 14 : nil)
                    .accessibilityHidden(true)

                if !iconOnly {
                    Text("Search")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .lineLimit(1)
                }

                if !compact && !iconOnly {
                    Text("⌘K")
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(WallspaceTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
                        }
                }
            }
            .padding(.horizontal, iconOnly ? 11 : (compact ? 10 : 12))
            .padding(.vertical, iconOnly ? 8 : 7)
            .background(isHovered ? WallspaceTheme.color(hex: 0x262A35) : WallspaceTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                    .strokeBorder(
                        isHovered ? WallspaceTheme.textSecondary : WallspaceTheme.controlBorder,
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovering in
            isHovered = hovering
        }
        .pointingHandCursor()
        .accessibilityLabel("Search Wallpapers")
        .help("Search Wallpapers (Command+K)")
    }
}
