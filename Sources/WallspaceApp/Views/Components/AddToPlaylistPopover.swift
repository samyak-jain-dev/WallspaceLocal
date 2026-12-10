import SwiftUI
import WallspaceCore

struct AddToPlaylistPopover: View {
    let item: WallpaperItem
    let viewModel: AppViewModel
    var iconOnly: Bool = false
    var onCreateNew: (() -> Void)? = nil

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isPopoverPresented = State(initialValue: false)
    private var _isCreateSheetPresented = State(initialValue: false)

    private var isPopoverPresented: Bool {
        get { _isPopoverPresented.wrappedValue }
        nonmutating set { _isPopoverPresented.wrappedValue = newValue }
    }

    private var isCreateSheetPresented: Bool {
        get { _isCreateSheetPresented.wrappedValue }
        nonmutating set { _isCreateSheetPresented.wrappedValue = newValue }
    }

    private var containingPlaylistCount: Int {
        viewModel.playlistsContaining(wallpaperID: item.id).count
    }

    private var hasMembership: Bool {
        containingPlaylistCount > 0
    }

    var body: some View {
        Button {
            isPopoverPresented.toggle()
        } label: {
            triggerLabel
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Add \(item.title) to Playlist")
        .help("Add to Playlist")
        .popover(
            isPresented: Binding(
                get: { isPopoverPresented },
                set: { isPopoverPresented = $0 }
            ),
            arrowEdge: .bottom
        ) {
            popoverContent
        }
        .sheet(
            isPresented: Binding(
                get: { isCreateSheetPresented },
                set: { isCreateSheetPresented = $0 }
            )
        ) {
            CreatePlaylistSheet(
                viewModel: viewModel,
                initialWallpaperIDs: [item.id]
            )
        }
    }

    @ViewBuilder
    private var triggerLabel: some View {
        if iconOnly {
            Image(systemName: hasMembership ? "text.badge.checkmark" : "text.badge.plus")
                .foregroundStyle(hasMembership ? WallspaceTheme.accentReadable : WallspaceTheme.textSecondary)
                .frame(width: 14, height: 14)
        } else {
            Label(
                containingPlaylistCount > 0 ? "Playlists (\(containingPlaylistCount))" : "Add to Playlist",
                systemImage: hasMembership ? "text.badge.checkmark" : "text.badge.plus"
            )
        }
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Text("Add to Playlist")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                Spacer(minLength: 4)

                if containingPlaylistCount > 0 {
                    Text("\(containingPlaylistCount) selected")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(WallspaceTheme.accentReadable)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            if viewModel.playlists.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No playlists yet.")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)

                    Text("Create a playlist to save wallpapers for rotation.")
                        .font(.caption)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 4) {
                        ForEach(viewModel.playlists) { playlist in
                            PlaylistMembershipRow(
                                playlist: playlist,
                                isMember: playlist.wallpaperIDs.contains(item.id),
                                action: {
                                    Task {
                                        await viewModel.toggleWallpaper(item.id, inPlaylist: playlist.id)
                                    }
                                }
                            )
                        }
                    }
                    .padding(8)
                }
                .frame(height: min(220, max(56, CGFloat(viewModel.playlists.count) * 42 + 16)))
            }

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            Button {
                isPopoverPresented = false
                if let onCreateNew {
                    onCreateNew()
                } else {
                    isCreateSheetPresented = true
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.accentReadable)
                        .accessibilityHidden(true)

                    Text("New Playlist...")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)

                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .accessibilityLabel("Create New Playlist with \(item.title)")
        }
        .frame(width: 280)
        .background(WallspaceTheme.surface)
        .environment(\.colorScheme, .dark)
        .onExitCommand {
            isPopoverPresented = false
        }
    }
}

private struct PlaylistMembershipRow: View {
    let playlist: WallpaperPlaylist
    let isMember: Bool
    let action: () -> Void

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isHovered = State(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    private var itemCountLabel: String {
        playlist.wallpaperIDs.count == 1 ? "1 item" : "\(playlist.wallpaperIDs.count) items"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isMember ? "checkmark.square.fill" : "square")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isMember ? WallspaceTheme.accentReadable : WallspaceTheme.controlBorder)
                    .accessibilityHidden(true)

                Text(playlist.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text(itemCountLabel)
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textMuted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isHovered ? WallspaceTheme.surfaceElevated : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .pointingHandCursor()
        .accessibilityLabel("\(playlist.name), \(itemCountLabel), \(isMember ? "included" : "not included")")
    }
}
