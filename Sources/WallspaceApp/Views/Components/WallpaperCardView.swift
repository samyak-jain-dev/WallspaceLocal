import AppKit
import ImageIO
import SwiftUI
import WallspaceCore

private struct CardThumbnailTaskKey: Equatable {
    let id: UUID
    let availability: WallpaperAvailability
    let filePath: String
}

@MainActor
private final class CardRequestToken {
    var currentKey: CardThumbnailTaskKey?
}

struct WallpaperCardView: View {
    let item: WallpaperItem
    let viewModel: AppViewModel
    var showPopularityCounters: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _thumbnailImage = State<NSImage?>(initialValue: nil)
    private var _loadedThumbnailKey = State<CardThumbnailTaskKey?>(initialValue: nil)
    private var _isHovered = State(initialValue: false)
    private var _requestToken = State(initialValue: CardRequestToken())

    private var thumbnailImage: NSImage? {
        get { _thumbnailImage.wrappedValue }
        nonmutating set { _thumbnailImage.wrappedValue = newValue }
    }

    private var loadedThumbnailKey: CardThumbnailTaskKey? {
        get { _loadedThumbnailKey.wrappedValue }
        nonmutating set { _loadedThumbnailKey.wrappedValue = newValue }
    }

    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    private var requestToken: CardRequestToken {
        _requestToken.wrappedValue
    }

    private var isActiveOnDesktop: Bool {
        viewModel.activeAssignments.values.contains(item.id)
    }

    private var isActiveOnLockScreen: Bool {
        viewModel.activeLockScreenWallpaperID == item.id
    }

    private var isActiveAnywhere: Bool {
        isActiveOnDesktop || isActiveOnLockScreen
    }

    private var shouldPlayHoverVideo: Bool {
        isHovered
            && !reduceMotion
            && item.mediaKind == .video
            && item.availability == .available
            && viewModel.fullscreenItemID == nil
            && !viewModel.isSearchOverlayPresented
    }

    private var thumbnailTaskKey: CardThumbnailTaskKey {
        CardThumbnailTaskKey(
            id: item.id,
            availability: item.availability,
            filePath: item.filePath
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            mediaPreviewHeader
            cardFooter
        }
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: isActiveAnywhere ? 1.5 : 1)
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
            guard let url = await viewModel.thumbnailURL(for: item, maxDimension: 640),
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

    private var mediaPreviewHeader: some View {
        ZStack(alignment: .topLeading) {
            Button {
                viewModel.openFullscreen(item)
            } label: {
                ZStack {
                    WallspaceTheme.canvas

                    if let thumbnailImage, loadedThumbnailKey == thumbnailTaskKey {
                        Image(nsImage: thumbnailImage)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: item.mediaKind == .video ? "film" : "photo")
                            .font(.title2)
                            .foregroundStyle(WallspaceTheme.textMuted)
                            .accessibilityHidden(true)
                    }

                    if shouldPlayHoverVideo {
                        HoverVideoPreviewView(
                            url: URL(fileURLWithPath: item.filePath),
                            isPlaying: true,
                            playbackRate: viewModel.playbackSpeed.rate,
                            isMuted: true,
                            volume: 0.0
                        )
                        .allowsHitTesting(false)
                    }
                }
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .clipped()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Preview \(item.title)")
            .pointingHandCursor()

            badgeOverlay
                .padding(8)
                .allowsHitTesting(false)
        }
    }

    private var badgeOverlay: some View {
        HStack(alignment: .top, spacing: 6) {
            HStack(spacing: 4) {
                mediaBadge(
                    title: item.mediaKind == .video ? "Live" : "Static",
                    systemImage: item.mediaKind == .video ? "play.fill" : "photo",
                    foreground: WallspaceTheme.textPrimary
                )

                if item.metadata.is4K {
                    mediaBadge(title: "4K", systemImage: nil, foreground: WallspaceTheme.accentReadable)
                }

                if item.availability == .offlineMissing {
                    mediaBadge(
                        title: "Offline",
                        systemImage: "exclamationmark.triangle.fill",
                        foreground: WallspaceTheme.warningText
                    )
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                if item.isExclusive {
                    mediaBadge(title: "Exclusive", systemImage: nil, foreground: WallspaceTheme.accentReadable)
                }
                if item.isLockscreenExclusive {
                    mediaBadge(title: "Lock Screen", systemImage: "lock.fill", foreground: WallspaceTheme.textPrimary)
                }
            }
        }
    }

    private func mediaBadge(title: String, systemImage: String?, foreground: Color) -> some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(WallspaceTheme.surface.opacity(0.92))
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private var cardFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if isActiveAnywhere {
                        Text(isActiveOnDesktop ? "Active" : "Lock Screen")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(WallspaceTheme.successText)
                    }
                }

                Text(metadataSummary)
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .lineLimit(1)
            }

            if showPopularityCounters && (item.applyCount > 0 || item.likesCount > 0) {
                HStack(spacing: 12) {
                    if item.applyCount > 0 {
                        Label("\(item.applyCount) applied", systemImage: "display")
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textMuted)
                    }
                    if item.likesCount > 0 {
                        Label("\(item.likesCount) liked", systemImage: "heart")
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textMuted)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    Task {
                        await viewModel.apply(item)
                    }
                } label: {
                    Label(
                        isActiveOnDesktop ? "Reapply" : "Apply",
                        systemImage: isActiveOnDesktop ? "checkmark.circle" : "display"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .disabled(item.availability != .available)
                .accessibilityLabel("Apply \(item.title)")

                AddToPlaylistPopover(item: item, viewModel: viewModel, iconOnly: true)
                    .disabled(item.availability != .available)

                Button {
                    Task {
                        await viewModel.toggleLike(item)
                    }
                } label: {
                    Image(systemName: item.isLiked ? "heart.fill" : "heart")
                        .foregroundStyle(item.isLiked ? WallspaceTheme.dangerText : WallspaceTheme.textSecondary)
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .accessibilityLabel(item.isLiked ? "Unlike \(item.title)" : "Like \(item.title)")
            }
        }
        .padding(12)
    }

    private var metadataSummary: String {
        var parts = [item.category, WallspaceTheme.formatResolution(item.metadata)]
        if item.mediaKind == .video, let duration = item.metadata.durationSeconds {
            parts.append(WallspaceTheme.formatDuration(duration))
        }
        return parts.joined(separator: " | ")
    }

    private var cardBorderColor: Color {
        if isActiveAnywhere {
            return WallspaceTheme.accentReadable
        }
        return isHovered ? WallspaceTheme.controlBorder : WallspaceTheme.subtleBorder
    }
}
