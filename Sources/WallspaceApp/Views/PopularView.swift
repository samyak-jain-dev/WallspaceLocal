import SwiftUI
import WallspaceCore

struct PopularView: View {
    let viewModel: AppViewModel
    var onImportRequested: (() -> Void)? = nil

    private let gridColumns = [
        GridItem(.adaptive(minimum: 250, maximum: 340), spacing: WallspaceTheme.cardSpacing)
    ]

    private var popularItems: [WallpaperItem] {
        viewModel.popularItems
    }

    var body: some View {
        Group {
            switch viewModel.loadingState {
            case .idle:
                loadingStateView(message: "Preparing local wallpaper library...")
            case .loading(let message):
                loadingStateView(message: message)
            case .failed(let message):
                errorStateView(message: message)
            case .ready:
                if viewModel.availableItems.isEmpty {
                    emptyLibraryView
                } else {
                    loadedContentView
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WallspaceTheme.canvas)
    }

    private var loadedContentView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: WallspaceTheme.sectionSpacing) {
                headerBar

                if popularItems.isEmpty {
                    filteredEmptyView
                } else {
                    LazyVGrid(columns: gridColumns, spacing: WallspaceTheme.cardSpacing) {
                        ForEach(popularItems) { item in
                            WallpaperCardView(
                                item: item,
                                viewModel: viewModel,
                                showPopularityCounters: true
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, WallspaceTheme.heroPadding)
            .padding(.vertical, 20)
        }
    }

    private var headerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                headerTitles
                Spacer(minLength: 12)
                headerControls
            }

            VStack(alignment: .leading, spacing: 12) {
                headerTitles
                headerControls
            }
        }
    }

    private var headerTitles: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Popular")
                .font(.title2.bold())
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text(subtitleText)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .lineLimit(2)
        }
    }

    private var headerControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                sortPicker
                mediaTypeSegmentedControl
            }

            VStack(alignment: .leading, spacing: 10) {
                sortPicker
                mediaTypeSegmentedControl
            }
        }
    }

    private var sortPicker: some View {
        Menu {
            ForEach(SortOption.allCases, id: \.self) { option in
                Button {
                    viewModel.popularSortOption = option
                } label: {
                    if viewModel.popularSortOption == option {
                        Label("\(sortTitle(for: option)) (Selected)", systemImage: "checkmark")
                    } else {
                        Label(sortTitle(for: option), systemImage: sortSymbol(for: option))
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.accentReadable)
                    .accessibilityHidden(true)

                Text("Sort: \(sortTitle(for: viewModel.popularSortOption))")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .lineLimit(1)

                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(WallspaceTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                    .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Sort wallpapers: \(sortTitle(for: viewModel.popularSortOption))")
        .pointingHandCursor()
    }

    private var mediaTypeSegmentedControl: some View {
        HStack(spacing: 4) {
            mediaSegmentButton(title: "All", filter: nil)
            mediaSegmentButton(title: "Live Video", filter: .video)
            mediaSegmentButton(title: "Static", filter: .image)
        }
        .padding(3)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
        }
        .fixedSize()
    }

    private func mediaSegmentButton(title: String, filter: WallpaperMediaKind?) -> some View {
        let isSelected = viewModel.popularMediaFilter == filter
        return PopularSegmentButton(
            title: title,
            isSelected: isSelected,
            action: {
                viewModel.popularMediaFilter = filter
            }
        )
    }

    private var subtitleText: String {
        let count = popularItems.count
        return count == 1
            ? "1 wallpaper sorted by local activity"
            : "\(count) wallpapers sorted by local activity"
    }

    private var filteredEmptyView: some View {
        VStack(spacing: 14) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.largeTitle)
                .foregroundStyle(WallspaceTheme.textMuted)
                .accessibilityHidden(true)

            Text("No matching wallpapers")
                .font(.title3.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text("No wallpapers match the selected media filter.")
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .multilineTextAlignment(.center)

            Button {
                viewModel.popularMediaFilter = nil
            } label: {
                Label("Reset Filter", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(PrimaryActionButtonStyle())
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private var emptyLibraryView: some View {
        VStack(spacing: 14) {
            Image(systemName: "flame")
                .font(.largeTitle)
                .foregroundStyle(WallspaceTheme.textMuted)
                .accessibilityHidden(true)

            Text("No local wallpapers")
                .font(.title3.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text(emptyLibraryDescription)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .multilineTextAlignment(.center)

            Button {
                if let onImportRequested {
                    onImportRequested()
                } else {
                    viewModel.selectedTab = .custom
                }
            } label: {
                Label("Import Wallpaper", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(PrimaryActionButtonStyle())
        }
        .padding(32)
        .frame(maxWidth: 500)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private var emptyLibraryDescription: String {
        if viewModel.items.isEmpty {
            return "No local wallpapers are available yet."
        }
        let offlineCount = viewModel.items.count
        let noun = offlineCount == 1 ? "wallpaper is" : "wallpapers are"
        return "No local wallpapers are available yet. \(offlineCount) cataloged \(noun) currently offline."
    }

    private func loadingStateView(message: String) -> some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(WallspaceTheme.accentReadable)

            Text(message)
                .font(.headline)
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text("Scanning local catalog and display configuration")
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
        }
        .padding(32)
        .frame(maxWidth: 460)
    }

    private func errorStateView(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(WallspaceTheme.warningText)
                .accessibilityHidden(true)

            Text("Unable to load wallpaper library")
                .font(.title3.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text(message)
                .font(.subheadline)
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
        .padding(32)
        .frame(maxWidth: 480)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private func sortTitle(for option: SortOption) -> String {
        switch option {
        case .mostApplied: "Most Applied"
        case .mostLiked: "Most Liked"
        case .recentlyAdded: "Recently Added"
        case .nameAscending: "Name A to Z"
        }
    }

    private func sortSymbol(for option: SortOption) -> String {
        switch option {
        case .mostApplied: "display"
        case .mostLiked: "heart"
        case .recentlyAdded: "clock"
        case .nameAscending: "textformat.abc"
        }
    }
}

private struct PopularSegmentButton: View {
    let title: String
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
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.white : WallspaceTheme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(backgroundColor)
                .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovering in
            isHovered = hovering
        }
        .pointingHandCursor()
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
