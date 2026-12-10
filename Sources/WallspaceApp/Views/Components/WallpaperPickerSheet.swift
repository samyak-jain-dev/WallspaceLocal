import AppKit
import ImageIO
import SwiftUI
import WallspaceCore

enum WallpaperPickerMode {
    case multiple(excludedIDs: Set<UUID>, onConfirm: ([UUID]) -> Void)
    case single(selectedID: UUID?, onSelect: (WallpaperItem) -> Void)
}

struct WallpaperPickerSheet: View {
    let viewModel: AppViewModel
    let title: String
    var subtitle: String? = nil
    let mode: WallpaperPickerMode

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isSearchFocused: Bool

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _searchQuery = State(initialValue: "")
    private var _mediaFilter = State<WallpaperMediaKind?>(initialValue: nil)
    private var _selectedIDs = State<Set<UUID>>(initialValue: [])
    private var _orderedSelectedIDs = State<[UUID]>(initialValue: [])

    private var searchQuery: String {
        get { _searchQuery.wrappedValue }
        nonmutating set { _searchQuery.wrappedValue = newValue }
    }

    private var mediaFilter: WallpaperMediaKind? {
        get { _mediaFilter.wrappedValue }
        nonmutating set { _mediaFilter.wrappedValue = newValue }
    }

    private var selectedIDs: Set<UUID> {
        get { _selectedIDs.wrappedValue }
        nonmutating set { _selectedIDs.wrappedValue = newValue }
    }

    private var orderedSelectedIDs: [UUID] {
        get { _orderedSelectedIDs.wrappedValue }
        nonmutating set { _orderedSelectedIDs.wrappedValue = newValue }
    }

    private let gridColumns = [
        GridItem(.adaptive(minimum: 176, maximum: 220), spacing: 12)
    ]

    private var candidateItems: [WallpaperItem] {
        let base = viewModel.availableItems
        switch mode {
        case .multiple(let excludedIDs, _):
            return base.filter { !excludedIDs.contains($0.id) }
        case .single:
            return base
        }
    }

    private var filteredItems: [WallpaperItem] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidateItems.filter { item in
            if let mediaFilter, item.mediaKind != mediaFilter {
                return false
            }
            if !trimmed.isEmpty {
                let matches = item.title.localizedCaseInsensitiveContains(trimmed)
                    || item.category.localizedCaseInsensitiveContains(trimmed)
                    || item.tags.contains { $0.localizedCaseInsensitiveContains(trimmed) }
                if !matches {
                    return false
                }
            }
            return true
        }
    }

    private var hasActiveFilters: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || mediaFilter != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            filterBar

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            gridBody

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            footerBar
        }
        .frame(width: 640, height: 540)
        .background(WallspaceTheme.canvas)
        .environment(\.colorScheme, .dark)
        .onAppear {
            isSearchFocused = true
        }
        .onExitCommand {
            dismiss()
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                }
            }

            Spacer(minLength: 8)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .padding(6)
                    .background(WallspaceTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                            .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .accessibilityLabel("Close Picker")
            .help("Close")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(WallspaceTheme.surface)
    }

    private var filterBar: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Search")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .accessibilityHidden(true)

                    TextField(
                        "",
                        text: Binding(
                            get: { searchQuery },
                            set: { searchQuery = $0 }
                        ),
                        prompt: Text("Filter by title, category, or tag")
                            .foregroundStyle(WallspaceTheme.textMuted)
                    )
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .focused($isSearchFocused)
                    .accessibilityLabel("Search wallpapers")

                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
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
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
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
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 5) {
                Text("Media Type")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)

                HStack(spacing: 4) {
                    mediaSegmentButton(title: "All", filter: nil)
                    mediaSegmentButton(title: "Live Video", filter: .video)
                    mediaSegmentButton(title: "Static", filter: .image)
                }
                .padding(3)
                .background(WallspaceTheme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                        .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(WallspaceTheme.surface)
    }

    private func mediaSegmentButton(title: String, filter: WallpaperMediaKind?) -> some View {
        let isSelected = mediaFilter == filter
        return PickerSegmentButton(
            title: title,
            isSelected: isSelected,
            action: {
                mediaFilter = filter
            }
        )
    }

    @ViewBuilder
    private var gridBody: some View {
        if filteredItems.isEmpty {
            emptyStateView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(filteredItems) { item in
                        PickerWallpaperTile(
                            item: item,
                            viewModel: viewModel,
                            isSelected: isTileSelected(item),
                            selectionBadgeTitle: selectionBadgeTitle(for: item),
                            action: {
                                handleTileTap(item)
                            }
                        )
                    }
                }
                .padding(18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: hasActiveFilters ? "magnifyingglass" : "photo.on.rectangle")
                .font(.title)
                .foregroundStyle(WallspaceTheme.textMuted)
                .accessibilityHidden(true)

            Text(emptyStateTitle)
                .font(.headline)
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text(emptyStateMessage)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            if hasActiveFilters {
                Button {
                    searchQuery = ""
                    mediaFilter = nil
                } label: {
                    Label("Reset Filters", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(SecondaryActionButtonStyle())
            }
        }
        .padding(24)
    }

    private var emptyStateTitle: String {
        if viewModel.availableItems.isEmpty {
            return "No wallpapers available"
        }
        if candidateItems.isEmpty {
            return "All wallpapers already added"
        }
        return "No matching wallpapers"
    }

    private var emptyStateMessage: String {
        if viewModel.availableItems.isEmpty {
            return "Import videos or images in Custom Studio first."
        }
        if candidateItems.isEmpty {
            return "Every available wallpaper in your library is already in this playlist."
        }
        return "No wallpapers match your current search or media filter."
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            switch mode {
            case .multiple(_, let onConfirm):
                Text(selectionSummaryText)
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textSecondary)

                Spacer(minLength: 8)

                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .keyboardShortcut(.cancelAction)

                Button {
                    onConfirm(orderedSelectedIDs)
                    dismiss()
                } label: {
                    Text(confirmMultipleTitle)
                }
                .buttonStyle(PrimaryActionButtonStyle())
                .disabled(selectedIDs.isEmpty)

            case .single(let selectedID, _):
                Text(singleFooterText(selectedID: selectedID))
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(WallspaceTheme.surface)
    }

    private var selectionSummaryText: String {
        if selectedIDs.isEmpty {
            return "Select one or more wallpapers to add."
        }
        return selectedIDs.count == 1 ? "1 wallpaper selected" : "\(selectedIDs.count) wallpapers selected"
    }

    private var confirmMultipleTitle: String {
        let count = selectedIDs.count
        if count <= 1 {
            return count == 1 ? "Add 1 Wallpaper" : "Add Wallpapers"
        }
        return "Add \(count) Wallpapers"
    }

    private func singleFooterText(selectedID: UUID?) -> String {
        if let selectedID, let current = viewModel.item(for: selectedID) {
            return "Current: \(current.title). Click any wallpaper to switch."
        }
        return "Click any wallpaper to select it."
    }

    private func isTileSelected(_ item: WallpaperItem) -> Bool {
        switch mode {
        case .multiple:
            return selectedIDs.contains(item.id)
        case .single(let selectedID, _):
            return selectedID == item.id
        }
    }

    private func selectionBadgeTitle(for item: WallpaperItem) -> String? {
        switch mode {
        case .multiple:
            return selectedIDs.contains(item.id) ? "Selected" : nil
        case .single(let selectedID, _):
            return selectedID == item.id ? "Current" : nil
        }
    }

    private func handleTileTap(_ item: WallpaperItem) {
        switch mode {
        case .multiple:
            if selectedIDs.contains(item.id) {
                selectedIDs.remove(item.id)
                orderedSelectedIDs.removeAll { $0 == item.id }
            } else {
                selectedIDs.insert(item.id)
                orderedSelectedIDs.append(item.id)
            }
        case .single(_, let onSelect):
            onSelect(item)
            dismiss()
        }
    }
}

private struct PickerSegmentButton: View {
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
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.white : WallspaceTheme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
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
            return WallspaceTheme.surface
        }
        return Color.clear
    }
}

struct CachedWallpaperThumbnailView: View {
    private struct TaskKey: Equatable {
        let id: UUID?
        let availability: WallpaperAvailability?
        let filePath: String?
    }

    @MainActor
    private final class RequestToken {
        var currentKey: TaskKey?
    }

    let item: WallpaperItem?
    let viewModel: AppViewModel
    var maxDimension: CGFloat = 360
    var emptyPlaceholderSymbol: String = "photo"
    var placeholderFont: Font = .title3
    var fixedSize: CGSize? = nil

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _thumbnailImage = State<NSImage?>(initialValue: nil)
    private var _loadedThumbnailKey = State<TaskKey?>(initialValue: nil)
    private var _requestToken = State(initialValue: RequestToken())

    private var thumbnailImage: NSImage? {
        get { _thumbnailImage.wrappedValue }
        nonmutating set { _thumbnailImage.wrappedValue = newValue }
    }

    private var loadedThumbnailKey: TaskKey? {
        get { _loadedThumbnailKey.wrappedValue }
        nonmutating set { _loadedThumbnailKey.wrappedValue = newValue }
    }

    private var requestToken: RequestToken {
        _requestToken.wrappedValue
    }

    private var thumbnailTaskKey: TaskKey {
        TaskKey(
            id: item?.id,
            availability: item?.availability,
            filePath: item?.filePath
        )
    }

    var body: some View {
        Group {
            if let fixedSize {
                thumbnailLayer
                    .frame(width: fixedSize.width, height: fixedSize.height)
                    .clipped()
            } else {
                Color.clear
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay {
                        thumbnailLayer
                    }
                    .clipped()
            }
        }
        .task(id: thumbnailTaskKey) {
            let requestedKey = thumbnailTaskKey
            requestToken.currentKey = requestedKey
            if loadedThumbnailKey != requestedKey {
                thumbnailImage = nil
                loadedThumbnailKey = nil
            }
            guard let item,
                  item.availability == .available,
                  let url = await viewModel.thumbnailURL(for: item, maxDimension: maxDimension),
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

    private var thumbnailLayer: some View {
        ZStack {
            WallspaceTheme.canvas

            if let thumbnailImage, loadedThumbnailKey == thumbnailTaskKey {
                Image(nsImage: thumbnailImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: placeholderSymbol)
                    .font(placeholderFont)
                    .foregroundStyle(WallspaceTheme.textMuted)
                    .accessibilityHidden(true)
            }
        }
    }

    private var placeholderSymbol: String {
        guard let item else { return emptyPlaceholderSymbol }
        return item.mediaKind == .video ? "film" : "photo"
    }
}

private struct PickerWallpaperTile: View {
    let item: WallpaperItem
    let viewModel: AppViewModel
    let isSelected: Bool
    let selectionBadgeTitle: String?
    let action: () -> Void

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isHovered = State(initialValue: false)

    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topLeading) {
                    CachedWallpaperThumbnailView(
                        item: item,
                        viewModel: viewModel,
                        maxDimension: 360,
                        emptyPlaceholderSymbol: "photo",
                        placeholderFont: .title3
                    )

                    HStack(spacing: 4) {
                        tileBadge(
                            title: item.mediaKind == .video ? "Live" : "Static",
                            foreground: WallspaceTheme.textPrimary
                        )

                        if item.metadata.is4K {
                            tileBadge(title: "4K", foreground: WallspaceTheme.accentReadable)
                        }

                        Spacer(minLength: 4)

                        if let selectionBadgeTitle {
                            tileBadge(
                                title: selectionBadgeTitle,
                                foreground: WallspaceTheme.successText
                            )
                        }
                    }
                    .padding(6)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .lineLimit(1)

                    Text("\(item.category) | \(WallspaceTheme.formatResolution(item.metadata))")
                        .font(.caption)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .lineLimit(1)
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WallspaceTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .pointingHandCursor()
        .accessibilityLabel("\(item.title), \(item.category)\(isSelected ? ", selected" : "")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func tileBadge(title: String, foreground: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(WallspaceTheme.surface.opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                    .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
            }
    }

    private var borderColor: Color {
        if isSelected {
            return WallspaceTheme.accentReadable
        }
        return isHovered ? WallspaceTheme.controlBorder : WallspaceTheme.subtleBorder
    }
}
