import AppKit
import ImageIO
import SwiftUI
import WallspaceCore

private struct SearchThumbnailTaskKey: Equatable {
    let id: UUID
    let availability: WallpaperAvailability
    let filePath: String
}

@MainActor
private final class SearchThumbnailToken {
    var currentKey: SearchThumbnailTaskKey?
}

struct SearchOverlayView: View {
    let viewModel: AppViewModel

    @FocusState private var isSearchFieldFocused: Bool

    private var results: [WallpaperItem] {
        viewModel.searchOverlayResults
    }

    private var trimmedQuery: String {
        viewModel.searchOverlayQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.closeSearchOverlay()
                }

            modalCard
                .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .onAppear {
            isSearchFieldFocused = true
        }
        .task {
            await Task.yield()
            isSearchFieldFocused = true
        }
        .onExitCommand {
            viewModel.closeSearchOverlay()
        }
    }

    private var modalCard: some View {
        VStack(spacing: 0) {
            searchInputBar

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            resultsBody

            if !results.isEmpty {
                Rectangle()
                    .fill(WallspaceTheme.subtleBorder)
                    .frame(height: 1)

                resultsFooter
            }
        }
        .frame(maxWidth: 680)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: WallspaceTheme.heroRadius, style: .continuous)
                    .fill(.ultraThinMaterial)

                RoundedRectangle(cornerRadius: WallspaceTheme.heroRadius, style: .continuous)
                    .fill(WallspaceTheme.surface.opacity(0.56))
            }
            .onTapGesture {}
            .accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.heroRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.heroRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.55), radius: 24, x: 0, y: 12)
    }

    private var searchInputBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.semibold))
                .foregroundStyle(isSearchFieldFocused ? WallspaceTheme.accentReadable : WallspaceTheme.textSecondary)
                .accessibilityHidden(true)

            TextField(
                "",
                text: Binding(
                    get: { viewModel.searchOverlayQuery },
                    set: { viewModel.searchOverlayQuery = $0 }
                ),
                prompt: Text("Search wallpapers by title, category, or tag")
                    .foregroundStyle(WallspaceTheme.textMuted)
            )
            .textFieldStyle(.plain)
            .font(.body)
            .foregroundStyle(WallspaceTheme.textPrimary)
            .focused($isSearchFieldFocused)
            .onSubmit {
                if let first = results.first {
                    viewModel.closeSearchOverlay()
                    viewModel.openFullscreen(first)
                }
            }
            .accessibilityLabel("Search wallpapers by title, category, or tag")

            if !viewModel.searchOverlayQuery.isEmpty {
                Button {
                    viewModel.searchOverlayQuery = ""
                    isSearchFieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .accessibilityLabel("Clear Search")
                .help("Clear Search")
            }

            Button {
                viewModel.closeSearchOverlay()
            } label: {
                Text("Esc")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(WallspaceTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                            .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .pointingHandCursor()
            .accessibilityLabel("Close Search")
            .help("Close Search (Escape)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var resultsBody: some View {
        if results.isEmpty {
            emptyOrStateView
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 6) {
                    ForEach(results) { item in
                        SearchResultRow(item: item, viewModel: viewModel)
                    }
                }
                .padding(10)
            }
            .frame(height: min(380, max(78, CGFloat(results.count) * 68 + 16)))
        }
    }

    @ViewBuilder
    private var emptyOrStateView: some View {
        if !trimmedQuery.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(WallspaceTheme.textMuted)
                    .accessibilityHidden(true)

                Text("No wallpapers match \"\(trimmedQuery)\".")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .multilineTextAlignment(.center)

                Button("Clear Search") {
                    viewModel.searchOverlayQuery = ""
                    isSearchFieldFocused = true
                }
                .buttonStyle(SecondaryActionButtonStyle())
            }
            .padding(28)
            .frame(maxWidth: .infinity)
        } else {
            switch viewModel.loadingState {
            case .idle:
                loadingStateRow(message: "Preparing local wallpaper library...")
            case .loading(let message):
                loadingStateRow(message: message)
            case .failed(let message):
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(WallspaceTheme.warningText)
                        .accessibilityHidden(true)

                    Text("Unable to load wallpaper library")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textPrimary)

                    Text(message)
                        .font(.caption)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .multilineTextAlignment(.center)

                    Button {
                        Task {
                            await viewModel.bootstrap()
                        }
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryActionButtonStyle())
                }
                .padding(28)
                .frame(maxWidth: .infinity)
            case .ready:
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.title2)
                        .foregroundStyle(WallspaceTheme.textMuted)
                        .accessibilityHidden(true)

                    Text(emptyLibraryMessage)
                        .font(.subheadline)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .multilineTextAlignment(.center)

                    Button {
                        viewModel.closeSearchOverlay()
                        viewModel.selectedTab = .custom
                    } label: {
                        Label("Open Custom Studio", systemImage: "folder")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }
                .padding(28)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func loadingStateRow(message: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .tint(WallspaceTheme.accentReadable)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }

    private var emptyLibraryMessage: String {
        if viewModel.items.isEmpty {
            return "No local wallpapers are available yet. Import videos or images in Custom Studio."
        }
        let offlineCount = viewModel.items.count
        let noun = offlineCount == 1 ? "wallpaper is" : "wallpapers are"
        return "No local wallpapers are available. \(offlineCount) cataloged \(noun) currently offline."
    }

    private var resultsFooter: some View {
        HStack(spacing: 10) {
            Text(results.count == 1 ? "1 wallpaper" : "\(results.count) wallpapers")
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textMuted)

            Spacer(minLength: 8)

            Text("Click a result to preview")
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textMuted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

private struct SearchResultRow: View {
    let item: WallpaperItem
    let viewModel: AppViewModel

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _thumbnailImage = State<NSImage?>(initialValue: nil)
    private var _loadedThumbnailKey = State<SearchThumbnailTaskKey?>(initialValue: nil)
    private var _isHovered = State(initialValue: false)
    private var _requestToken = State(initialValue: SearchThumbnailToken())

    private var thumbnailImage: NSImage? {
        get { _thumbnailImage.wrappedValue }
        nonmutating set { _thumbnailImage.wrappedValue = newValue }
    }

    private var loadedThumbnailKey: SearchThumbnailTaskKey? {
        get { _loadedThumbnailKey.wrappedValue }
        nonmutating set { _loadedThumbnailKey.wrappedValue = newValue }
    }

    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    private var requestToken: SearchThumbnailToken {
        _requestToken.wrappedValue
    }

    private var isActiveOnDesktop: Bool {
        viewModel.activeAssignments.values.contains(item.id)
    }

    private var isActiveOnLockScreen: Bool {
        viewModel.activeLockScreenWallpaperID == item.id
    }

    private var thumbnailTaskKey: SearchThumbnailTaskKey {
        SearchThumbnailTaskKey(
            id: item.id,
            availability: item.availability,
            filePath: item.filePath
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                viewModel.closeSearchOverlay()
                viewModel.openFullscreen(item)
            } label: {
                HStack(spacing: 12) {
                    thumbnailView

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(WallspaceTheme.textPrimary)
                                .lineLimit(1)

                            if item.metadata.is4K {
                                resultBadge(title: "4K", foreground: WallspaceTheme.accentReadable)
                            }

                            if item.availability == .offlineMissing {
                                resultBadge(title: "Offline", foreground: WallspaceTheme.warningText)
                            } else if isActiveOnDesktop {
                                resultBadge(title: "Active", foreground: WallspaceTheme.successText)
                            } else if isActiveOnLockScreen {
                                resultBadge(title: "Lock Screen", foreground: WallspaceTheme.successText)
                            }
                        }

                        Text(metadataSummary)
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .accessibilityLabel("Preview \(item.title)")

            Button {
                Task {
                    await viewModel.apply(item)
                }
            } label: {
                Label(
                    isActiveOnDesktop ? "Reapply" : "Apply",
                    systemImage: isActiveOnDesktop ? "checkmark.circle" : "display"
                )
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(item.availability != .available)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Apply \(item.title)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(isHovered ? WallspaceTheme.surfaceElevated : WallspaceTheme.surface.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(
                    isHovered ? WallspaceTheme.controlBorder : WallspaceTheme.subtleBorder,
                    lineWidth: 1
                )
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .task(id: thumbnailTaskKey) {
            let requestedKey = thumbnailTaskKey
            requestToken.currentKey = requestedKey
            if loadedThumbnailKey != requestedKey {
                thumbnailImage = nil
                loadedThumbnailKey = nil
            }
            guard requestedKey.availability == .available else {
                if !Task.isCancelled,
                   requestToken.currentKey == requestedKey,
                   thumbnailTaskKey == requestedKey {
                    thumbnailImage = nil
                    loadedThumbnailKey = requestedKey
                }
                return
            }
            guard let url = await viewModel.thumbnailURL(for: item, maxDimension: 240),
                  !Task.isCancelled,
                  requestToken.currentKey == requestedKey,
                  thumbnailTaskKey == requestedKey else {
                return
            }
            let decodedCGImage: CGImage? = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      CGImageSourceGetCount(source) > 0 else {
                    return nil
                }
                let options: [CFString: Any] = [
                    kCGImageSourceShouldCacheImmediately: true
                ]
                return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
            }.value
            guard !Task.isCancelled,
                  requestToken.currentKey == requestedKey,
                  thumbnailTaskKey == requestedKey else {
                return
            }
            thumbnailImage = decodedCGImage.map {
                NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
            }
            loadedThumbnailKey = requestedKey
        }
    }

    private var thumbnailView: some View {
        ZStack {
            WallspaceTheme.canvas

            if let thumbnailImage, loadedThumbnailKey == thumbnailTaskKey {
                Image(nsImage: thumbnailImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 68, height: 38)
                    .clipped()
            } else {
                Image(systemName: item.mediaKind == .video ? "film" : "photo")
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textMuted)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 68, height: 38)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private func resultBadge(title: String, foreground: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(WallspaceTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                    .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
            }
            .fixedSize(horizontal: true, vertical: false)
    }

    private var metadataSummary: String {
        var parts = [
            item.category,
            item.mediaKind == .video ? "Live" : "Static"
        ]
        let resolution = WallspaceTheme.formatResolution(item.metadata)
        if resolution != "Unknown" {
            parts.append(resolution)
        }
        if item.mediaKind == .video, let duration = item.metadata.durationSeconds, duration > 0 {
            parts.append(WallspaceTheme.formatDuration(duration))
        }
        return parts.joined(separator: " | ")
    }
}
