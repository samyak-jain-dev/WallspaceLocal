import SwiftUI
import WallspaceCore

struct ExploreView: View {
    let viewModel: AppViewModel

    @FocusState private var isSearchFocused: Bool

    private let gridColumns = [
        GridItem(.adaptive(minimum: 250, maximum: 340), spacing: WallspaceTheme.cardSpacing)
    ]

    private var hasActiveFilters: Bool {
        let trimmedSearch = viewModel.exploreSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCategory = viewModel.exploreSelectedCategory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !trimmedSearch.isEmpty
            || !trimmedCategory.isEmpty
            || viewModel.exploreMediaFilter != nil
            || viewModel.exploreOnlyExclusive
            || viewModel.exploreOnlyLockscreenExclusive
    }

    private var isAllCategoriesAndFlagsReset: Bool {
        let trimmedCategory = viewModel.exploreSelectedCategory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedCategory.isEmpty
            && !viewModel.exploreOnlyExclusive
            && !viewModel.exploreOnlyLockscreenExclusive
    }

    private var orderedCategories: [String] {
        let existing = viewModel.allCategories
        let monochromeLabel = existing.first {
            $0.caseInsensitiveCompare("Monochrome") == .orderedSame
        } ?? "Monochrome"
        let remaining = existing.filter {
            $0.caseInsensitiveCompare("Monochrome") != .orderedSame
        }
        return [monochromeLabel] + remaining
    }

    private var filteredItems: [WallpaperItem] {
        viewModel.exploreFilteredItems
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
                searchAndFilterHeader

                if !hasActiveFilters {
                    discoveryStripsSection
                }

                mainGridSection
            }
            .padding(.horizontal, WallspaceTheme.heroPadding)
            .padding(.vertical, 20)
        }
    }

    private var searchAndFilterHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                searchField
                mediaTypeSegmentedControl
            }

            categoryAndFlagsStrip

            if hasActiveFilters {
                HStack(spacing: 12) {
                    Text(resultCountLabel(filteredItems.count))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textSecondary)

                    Button {
                        viewModel.resetExploreFilters()
                    } label: {
                        Label("Reset Filters", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())

                    Spacer(minLength: 8)
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(WallspaceTheme.textSecondary)
                .accessibilityHidden(true)

            TextField(
                "",
                text: Binding(
                    get: { viewModel.exploreSearchQuery },
                    set: { viewModel.exploreSearchQuery = $0 }
                ),
                prompt: Text("Search wallpapers by title, category, or tag")
                    .foregroundStyle(WallspaceTheme.textMuted)
            )
            .textFieldStyle(.plain)
            .font(.subheadline)
            .foregroundStyle(WallspaceTheme.textPrimary)
            .focused($isSearchFocused)
            .accessibilityLabel("Search wallpapers")

            if !viewModel.exploreSearchQuery.isEmpty {
                Button {
                    viewModel.exploreSearchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .accessibilityLabel("Clear Search")
                .help("Clear Search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(
                    isSearchFocused ? WallspaceTheme.accentReadable : WallspaceTheme.controlBorder,
                    lineWidth: isSearchFocused ? 1.5 : 1
                )
        }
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
    }

    private func mediaSegmentButton(title: String, filter: WallpaperMediaKind?) -> some View {
        let isSelected = viewModel.exploreMediaFilter == filter
        return ExploreSegmentButton(
            title: title,
            isSelected: isSelected,
            action: {
                viewModel.exploreMediaFilter = filter
            }
        )
    }

    private var categoryAndFlagsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ExploreFilterChip(
                    title: "All",
                    systemImage: nil,
                    isSelected: isAllCategoriesAndFlagsReset,
                    action: {
                        viewModel.exploreSelectedCategory = nil
                        viewModel.exploreOnlyExclusive = false
                        viewModel.exploreOnlyLockscreenExclusive = false
                    }
                )

                ExploreFilterChip(
                    title: "Exclusive",
                    systemImage: viewModel.exploreOnlyExclusive ? "checkmark" : nil,
                    isSelected: viewModel.exploreOnlyExclusive,
                    action: {
                        viewModel.exploreOnlyExclusive.toggle()
                    }
                )

                ExploreFilterChip(
                    title: "Lock Screen",
                    systemImage: "lock.fill",
                    isSelected: viewModel.exploreOnlyLockscreenExclusive,
                    action: {
                        viewModel.exploreOnlyLockscreenExclusive.toggle()
                    }
                )

                ForEach(orderedCategories, id: \.self) { category in
                    let isSelected = viewModel.exploreSelectedCategory?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .caseInsensitiveCompare(category) == .orderedSame
                    ExploreFilterChip(
                        title: category,
                        systemImage: isSelected ? "checkmark" : nil,
                        isSelected: isSelected,
                        action: {
                            if isSelected {
                                viewModel.exploreSelectedCategory = nil
                            } else {
                                viewModel.exploreSelectedCategory = category
                            }
                        }
                    )
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var discoveryStripsSection: some View {
        let discoverSlice = Array(viewModel.discoverItems.prefix(8))
        let latestSlice = Array(viewModel.latestItems.prefix(8))

        return VStack(alignment: .leading, spacing: WallspaceTheme.sectionSpacing) {
            if !discoverSlice.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 10) {
                        Text("Discover")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(WallspaceTheme.textPrimary)

                        Text(resultCountLabel(discoverSlice.count))
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textMuted)

                        Spacer(minLength: 8)

                        Button {
                            viewModel.reshuffleDiscover()
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .buttonStyle(SecondaryActionButtonStyle())
                        .disabled(viewModel.availableItems.count <= 1)
                        .accessibilityLabel("Shuffle Discover wallpapers")
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: WallspaceTheme.cardSpacing) {
                            ForEach(discoverSlice) { item in
                                WallpaperCardView(item: item, viewModel: viewModel)
                                    .frame(width: 280)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if !latestSlice.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("Latest")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(WallspaceTheme.textPrimary)

                        Text(resultCountLabel(latestSlice.count))
                            .font(.caption)
                            .foregroundStyle(WallspaceTheme.textMuted)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: WallspaceTheme.cardSpacing) {
                            ForEach(latestSlice) { item in
                                WallpaperCardView(item: item, viewModel: viewModel)
                                    .frame(width: 280)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private var mainGridSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(hasActiveFilters ? "Filtered Library" : "All Wallpapers")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                Text(resultCountLabel(filteredItems.count))
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textMuted)
            }

            if filteredItems.isEmpty {
                filteredEmptyView
            } else {
                LazyVGrid(columns: gridColumns, spacing: WallspaceTheme.cardSpacing) {
                    ForEach(filteredItems) { item in
                        WallpaperCardView(item: item, viewModel: viewModel)
                    }
                }
            }
        }
    }

    private var filteredEmptyView: some View {
        VStack(spacing: 14) {
            Image(systemName: "magnifyingglass")
                .font(.largeTitle)
                .foregroundStyle(WallspaceTheme.textMuted)
                .accessibilityHidden(true)

            Text("No matching wallpapers")
                .font(.title3.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text("No wallpapers match your current search or filters.")
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .multilineTextAlignment(.center)

            Button {
                viewModel.resetExploreFilters()
            } label: {
                Label("Reset Filters", systemImage: "arrow.counterclockwise")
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
            Image(systemName: "square.grid.2x2")
                .font(.largeTitle)
                .foregroundStyle(WallspaceTheme.textMuted)
                .accessibilityHidden(true)

            Text("No wallpapers in library")
                .font(.title3.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text(emptyLibraryDescription)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .multilineTextAlignment(.center)

            Button {
                viewModel.selectedTab = .custom
            } label: {
                Label("Go to Custom Studio", systemImage: "folder")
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
            return "Your library has no wallpapers yet."
        }
        let offlineCount = viewModel.items.count
        let noun = offlineCount == 1 ? "wallpaper is" : "wallpapers are"
        return "Your library has no wallpapers yet. \(offlineCount) cataloged \(noun) currently offline."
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

    private func resultCountLabel(_ count: Int) -> String {
        count == 1 ? "1 wallpaper" : "\(count) wallpapers"
    }
}

private struct ExploreSegmentButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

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
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(backgroundColor)
                .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
        }
        .buttonStyle(.plain)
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

private struct ExploreFilterChip: View {
    let title: String
    let systemImage: String?
    let isSelected: Bool
    let action: () -> Void

    private var _isHovered = State(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? Color.white : WallspaceTheme.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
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
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var backgroundColor: Color {
        if isSelected {
            return WallspaceTheme.accent
        }
        if isHovered {
            return WallspaceTheme.color(hex: 0x262A35)
        }
        return WallspaceTheme.surfaceElevated
    }

    private var borderColor: Color {
        if isSelected {
            return WallspaceTheme.accentReadable
        }
        return isHovered ? WallspaceTheme.textSecondary : WallspaceTheme.controlBorder
    }
}
