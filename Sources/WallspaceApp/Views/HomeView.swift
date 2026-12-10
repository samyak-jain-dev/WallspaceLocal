import AppKit
import ImageIO
import SwiftUI
import WallspaceCore

@MainActor
private final class HeroThumbnailToken {
    var currentID: UUID?
}

private struct HeroThumbnailTaskKey: Equatable {
    let id: UUID?
    let filePath: String?
}

private struct HeroAutoAdvanceKey: Equatable {
    let canAdvance: Bool
    let currentIndex: Int
    let heroIDs: [UUID]
}

struct HomeView: View {
    let viewModel: AppViewModel
    var onImportRequested: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _heroIndex = State(initialValue: 0)
    private var _isCarouselPaused = State(initialValue: false)
    private var _heroThumbnail = State<NSImage?>(initialValue: nil)
    private var _loadedHeroItemID = State<UUID?>(initialValue: nil)
    private var _heroRequestToken = State(initialValue: HeroThumbnailToken())

    private var heroIndex: Int {
        get { _heroIndex.wrappedValue }
        nonmutating set { _heroIndex.wrappedValue = newValue }
    }

    private var isCarouselPaused: Bool {
        get { _isCarouselPaused.wrappedValue }
        nonmutating set { _isCarouselPaused.wrappedValue = newValue }
    }

    private var heroThumbnail: NSImage? {
        get { _heroThumbnail.wrappedValue }
        nonmutating set { _heroThumbnail.wrappedValue = newValue }
    }

    private var loadedHeroItemID: UUID? {
        get { _loadedHeroItemID.wrappedValue }
        nonmutating set { _loadedHeroItemID.wrappedValue = newValue }
    }

    private var heroRequestToken: HeroThumbnailToken {
        _heroRequestToken.wrappedValue
    }

    private var heroItems: [WallpaperItem] {
        viewModel.heroItems
    }

    private var safeHeroIndex: Int {
        guard !heroItems.isEmpty else { return 0 }
        return min(max(0, heroIndex), heroItems.count - 1)
    }

    private var currentHeroItem: WallpaperItem? {
        guard !heroItems.isEmpty else { return nil }
        return heroItems[safeHeroIndex]
    }

    private var canAutoAdvance: Bool {
        viewModel.loadingState == .ready
            && !reduceMotion
            && !isCarouselPaused
            && heroItems.count > 1
            && viewModel.fullscreenItemID == nil
            && !viewModel.isSearchOverlayPresented
    }

    private var autoAdvanceKey: HeroAutoAdvanceKey {
        HeroAutoAdvanceKey(
            canAdvance: canAutoAdvance,
            currentIndex: safeHeroIndex,
            heroIDs: heroItems.map(\.id)
        )
    }

    private var thumbnailTaskKey: HeroThumbnailTaskKey {
        HeroThumbnailTaskKey(
            id: currentHeroItem?.id,
            filePath: currentHeroItem?.filePath
        )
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
                    emptyStateView
                } else {
                    loadedContentView
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WallspaceTheme.canvas)
        .onChange(of: heroItems.count) { _, newCount in
            if newCount == 0 {
                heroIndex = 0
            } else if heroIndex >= newCount {
                heroIndex = newCount - 1
            }
        }
        .task(id: thumbnailTaskKey) {
            await loadHeroThumbnail()
        }
        .task(id: autoAdvanceKey) {
            await runAutoAdvanceLoop()
        }
    }

    private var loadedContentView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: WallspaceTheme.sectionSpacing) {
                if let hero = currentHeroItem {
                    heroStage(for: hero)
                }

                if !viewModel.recentItems.isEmpty {
                    carouselSection(
                        title: "Continue / Recents",
                        items: viewModel.recentItems
                    )
                }

                if !viewModel.playlists.isEmpty {
                    playlistsSection
                }

                if !viewModel.favoriteItems.isEmpty {
                    carouselSection(
                        title: "Favorites",
                        items: viewModel.favoriteItems
                    )
                }

                if !viewModel.exclusiveItems.isEmpty {
                    carouselSection(
                        title: "Exclusive",
                        items: viewModel.exclusiveItems
                    )
                }

                if !viewModel.lockscreenExclusiveItems.isEmpty {
                    carouselSection(
                        title: "Lock Screen Exclusive",
                        items: viewModel.lockscreenExclusiveItems
                    )
                }

                if !viewModel.customImportedItems.isEmpty {
                    carouselSection(
                        title: "Custom Imports",
                        items: viewModel.customImportedItems
                    )
                }

                ForEach(viewModel.categorySections, id: \.category) { section in
                    if !section.items.isEmpty {
                        carouselSection(
                            title: section.category,
                            items: section.items,
                            seeAllCategory: section.category
                        )
                    }
                }
            }
            .padding(.horizontal, WallspaceTheme.heroPadding)
            .padding(.vertical, 20)
        }
    }

    private func heroStage(for hero: WallpaperItem) -> some View {
        let isActiveOnDesktop = viewModel.activeAssignments.values.contains(hero.id)
        let isActiveOnLockScreen = viewModel.activeLockScreenWallpaperID == hero.id

        return VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 32)

            VStack(alignment: .leading, spacing: 10) {
                heroBadgesRow(
                    for: hero,
                    isActiveOnDesktop: isActiveOnDesktop,
                    isActiveOnLockScreen: isActiveOnLockScreen
                )

                Text(hero.title)
                    .font(.title.bold())
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .lineLimit(2)

                Text(heroMetadataLine(for: hero))
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .lineLimit(2)

                heroBottomControls(for: hero)
                    .padding(.top, 4)
            }
            .padding(WallspaceTheme.heroPadding)
        }
        .frame(maxWidth: .infinity, minHeight: 400, idealHeight: 440, maxHeight: 480, alignment: .bottomLeading)
        .background {
            heroMediaLayer(for: hero)
        }
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.heroRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.heroRadius, style: .continuous)
                .strokeBorder(
                    (isActiveOnDesktop || isActiveOnLockScreen)
                        ? WallspaceTheme.accentReadable
                        : WallspaceTheme.subtleBorder,
                    lineWidth: (isActiveOnDesktop || isActiveOnLockScreen) ? 1.5 : 1
                )
        }
    }

    private func heroMediaLayer(for hero: WallpaperItem) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                WallspaceTheme.surface

                if let heroThumbnail, loadedHeroItemID == hero.id {
                    Image(nsImage: heroThumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                } else {
                    VStack {
                        Image(systemName: hero.mediaKind == .video ? "film" : "photo")
                            .font(.largeTitle)
                            .foregroundStyle(WallspaceTheme.textMuted)
                            .accessibilityHidden(true)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height * 0.55)
                    .frame(maxHeight: .infinity, alignment: .top)
                }

                if shouldPlayHeroVideo(for: hero) {
                    HoverVideoPreviewView(
                        url: URL(fileURLWithPath: hero.filePath),
                        isPlaying: true,
                        playbackRate: viewModel.playbackSpeed.rate,
                        isMuted: true,
                        volume: 0.0
                    )
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .allowsHitTesting(false)
                }

                // Layer scrim gradients across the lower hero so text and secondary metadata stay >= 4.5:1 over bright frames.
                WallspaceTheme.heroScrimGradient
                    .frame(height: max(0, min(proxy.size.height, 340)))
                    .allowsHitTesting(false)

                WallspaceTheme.heroScrimGradient
                    .frame(height: max(0, min(proxy.size.height, 240)))
                    .allowsHitTesting(false)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private func heroBadgesRow(
        for hero: WallpaperItem,
        isActiveOnDesktop: Bool,
        isActiveOnLockScreen: Bool
    ) -> some View {
        HStack(spacing: 6) {
            heroBadge(
                title: hero.mediaKind == .video ? "Live" : "Static",
                systemImage: hero.mediaKind == .video ? "play.fill" : "photo",
                foreground: WallspaceTheme.textPrimary
            )

            if hero.metadata.is4K {
                heroBadge(
                    title: "4K",
                    systemImage: nil,
                    foreground: WallspaceTheme.accentReadable
                )
            }

            if hero.isExclusive {
                heroBadge(
                    title: "Exclusive",
                    systemImage: nil,
                    foreground: WallspaceTheme.accentReadable
                )
            }

            if hero.isLockscreenExclusive {
                heroBadge(
                    title: "Lock Screen",
                    systemImage: "lock.fill",
                    foreground: WallspaceTheme.textPrimary
                )
            }

            if !hero.category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                heroBadge(
                    title: hero.category,
                    systemImage: nil,
                    foreground: WallspaceTheme.textSecondary
                )
            }

            if isActiveOnDesktop {
                heroBadge(
                    title: "Active",
                    systemImage: "checkmark.circle.fill",
                    foreground: WallspaceTheme.successText
                )
            } else if isActiveOnLockScreen {
                heroBadge(
                    title: "Lock Screen Active",
                    systemImage: "checkmark.circle.fill",
                    foreground: WallspaceTheme.successText
                )
            }
        }
    }

    private func heroBadge(title: String, systemImage: String?, foreground: Color) -> some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(WallspaceTheme.surface.opacity(0.92))
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private func heroActionBar(for hero: WallpaperItem) -> some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    await viewModel.apply(hero)
                }
            } label: {
                Label("Apply Wallpaper", systemImage: "display")
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .disabled(hero.availability != .available)
            .fixedSize(horizontal: true, vertical: false)

            ApplyTargetPicker(
                selection: Binding(
                    get: { viewModel.selectedApplyTarget },
                    set: { viewModel.selectedApplyTarget = $0 }
                ),
                displays: viewModel.displays
            )

            Button {
                viewModel.openFullscreen(hero)
            } label: {
                Label("Preview", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Preview \(hero.title)")

            Button {
                Task {
                    await viewModel.toggleLike(hero)
                }
            } label: {
                Image(systemName: hero.isLiked ? "heart.fill" : "heart")
                    .foregroundStyle(hero.isLiked ? WallspaceTheme.dangerText : WallspaceTheme.textSecondary)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .accessibilityLabel(hero.isLiked ? "Remove from Favorites" : "Add to Favorites")
            .help(hero.isLiked ? "Remove from Favorites" : "Add to Favorites")

            AddToPlaylistPopover(item: hero, viewModel: viewModel, iconOnly: true)
        }
    }

    @ViewBuilder
    private func heroBottomControls(for hero: WallpaperItem) -> some View {
        if heroItems.count > 1 {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 20) {
                    heroActionBar(for: hero)
                    Spacer(minLength: 16)
                    heroCarouselControls(alignment: .trailing)
                }

                VStack(alignment: .leading, spacing: 12) {
                    heroActionBar(for: hero)
                    heroCarouselControls(alignment: .leading)
                }
            }
        } else {
            heroActionBar(for: hero)
        }
    }

    private func heroCarouselControls(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    ForEach(Array(heroItems.enumerated()), id: \.element.id) { index, _ in
                        let isCurrent = index == safeHeroIndex
                        Button {
                            selectHeroSlide(index)
                        } label: {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(isCurrent ? WallspaceTheme.accentReadable : WallspaceTheme.textMuted.opacity(0.65))
                                .frame(width: isCurrent ? 20 : 10, height: 4)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .accessibilityLabel("Show slide \(index + 1) of \(heroItems.count)")
                        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
                    }
                }

                Text("\(safeHeroIndex + 1) of \(heroItems.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(WallspaceTheme.textSecondary)
            }

            HStack(spacing: 8) {
                Button {
                    showPreviousHero()
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .accessibilityLabel("Previous hero wallpaper")
                .help("Previous")

                Button {
                    isCarouselPaused.toggle()
                } label: {
                    Image(systemName: isCarouselPaused ? "play.fill" : "pause.fill")
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .accessibilityLabel(isCarouselPaused ? "Resume Auto-Advance" : "Pause Auto-Advance")
                .help(isCarouselPaused ? "Resume Auto-Advance" : "Pause Auto-Advance")

                Button {
                    showNextHero()
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .accessibilityLabel("Next hero wallpaper")
                .help("Next")
            }
        }
    }

    private func carouselSection(
        title: String,
        items: [WallpaperItem],
        seeAllCategory: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                Text(items.count == 1 ? "1 wallpaper" : "\(items.count) wallpapers")
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textMuted)

                Spacer(minLength: 8)

                if let seeAllCategory {
                    Button {
                        viewModel.resetExploreFilters()
                        viewModel.exploreSelectedCategory = seeAllCategory
                        viewModel.selectedTab = .explore
                    } label: {
                        Text("See All")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                    .accessibilityLabel("See all \(seeAllCategory) wallpapers")
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: WallspaceTheme.cardSpacing) {
                    ForEach(items) { item in
                        WallpaperCardView(item: item, viewModel: viewModel)
                            .frame(width: 280)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var playlistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Playlists")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                Text(viewModel.playlists.count == 1 ? "1 playlist" : "\(viewModel.playlists.count) playlists")
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textMuted)

                Spacer(minLength: 8)

                Button {
                    viewModel.selectedTab = .playlists
                } label: {
                    Text("See All")
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .accessibilityLabel("See all playlists")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: WallspaceTheme.cardSpacing) {
                    ForEach(viewModel.playlists) { playlist in
                        HomePlaylistCard(playlist: playlist, viewModel: viewModel)
                            .frame(width: 280)
                    }
                }
                .padding(.vertical, 2)
            }
        }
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

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.largeTitle)
                .foregroundStyle(WallspaceTheme.textMuted)
                .accessibilityHidden(true)

            Text("No local wallpapers available")
                .font(.title3.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text(emptyStateDescription)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 10) {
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

                if !viewModel.items.isEmpty {
                    Button {
                        viewModel.selectedTab = .custom
                    } label: {
                        Text("Manage Watched Folders")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }
            }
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

    private var emptyStateDescription: String {
        if viewModel.items.isEmpty {
            return "No local wallpapers are available yet. Import videos or images to start building your desktop collection."
        }
        let offlineCount = viewModel.items.count
        let noun = offlineCount == 1 ? "wallpaper is" : "wallpapers are"
        return "No local wallpapers are available yet. \(offlineCount) cataloged \(noun) currently offline."
    }

    private func shouldPlayHeroVideo(for hero: WallpaperItem) -> Bool {
        hero.mediaKind == .video
            && hero.availability == .available
            && !reduceMotion
            && !isCarouselPaused
            && viewModel.fullscreenItemID == nil
            && !viewModel.isSearchOverlayPresented
    }

    private func heroMetadataLine(for hero: WallpaperItem) -> String {
        var parts: [String] = []
        let resolution = WallspaceTheme.formatResolution(hero.metadata)
        if resolution != "Unknown" {
            parts.append(resolution)
        }
        if let fps = hero.metadata.fps, fps > 0 {
            if fps.rounded() == fps {
                parts.append("\(Int(fps)) fps")
            } else {
                parts.append(String(format: "%.1f fps", fps))
            }
        }
        if hero.mediaKind == .video,
           let duration = hero.metadata.durationSeconds,
           duration > 0 {
            parts.append(WallspaceTheme.formatDuration(duration))
        }
        if hero.metadata.fileSizeBytes > 0 {
            parts.append(WallspaceTheme.formatFileSize(hero.metadata.fileSizeBytes))
        }
        if parts.isEmpty {
            return hero.category
        }
        return parts.joined(separator: " | ")
    }

    private func selectHeroSlide(_ index: Int) {
        guard !heroItems.isEmpty else { return }
        let clamped = min(max(0, index), heroItems.count - 1)
        if reduceMotion {
            heroIndex = clamped
        } else {
            withAnimation(.easeInOut(duration: 0.25)) {
                heroIndex = clamped
            }
        }
    }

    private func showPreviousHero() {
        guard heroItems.count > 1 else { return }
        let previous = (safeHeroIndex - 1 + heroItems.count) % heroItems.count
        selectHeroSlide(previous)
    }

    private func showNextHero() {
        guard heroItems.count > 1 else { return }
        let next = (safeHeroIndex + 1) % heroItems.count
        selectHeroSlide(next)
    }

    private func runAutoAdvanceLoop() async {
        guard canAutoAdvance else { return }
        do {
            try await Task.sleep(for: .seconds(8))
        } catch {
            return
        }
        guard !Task.isCancelled, canAutoAdvance else { return }
        showNextHero()
    }

    private func loadHeroThumbnail() async {
        guard let hero = currentHeroItem else {
            heroRequestToken.currentID = nil
            heroThumbnail = nil
            loadedHeroItemID = nil
            return
        }

        let requestedID = hero.id
        heroRequestToken.currentID = requestedID
        if loadedHeroItemID != requestedID {
            heroThumbnail = nil
            loadedHeroItemID = nil
        }

        guard let url = await viewModel.thumbnailURL(for: hero, maxDimension: 1600),
              !Task.isCancelled else {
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
              heroRequestToken.currentID == requestedID,
              currentHeroItem?.id == requestedID else {
            return
        }

        heroThumbnail = decodedCGImage.map {
            NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
        }
        loadedHeroItemID = requestedID
    }
}

private struct HomePlaylistCard: View {
    let playlist: WallpaperPlaylist
    let viewModel: AppViewModel

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isHovered = State(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    private var activeSlot: PlaylistSlot? {
        viewModel.activeSlot(for: playlist.id)
    }

    private var resolvedPreviewItems: [WallpaperItem] {
        let resolved = playlist.wallpaperIDs.compactMap { viewModel.item(for: $0) }
        let availableFirst = resolved.filter { $0.availability == .available }
        let fallbackOffline = resolved.filter { $0.availability != .available }
        return Array((availableFirst + fallbackOffline).prefix(4))
    }

    private var itemCountLabel: String {
        playlist.wallpaperIDs.count == 1 ? "1 item" : "\(playlist.wallpaperIDs.count) items"
    }

    private var activeSlotTitle: String? {
        switch activeSlot {
        case .combined: "Combined"
        case .desktopOnly: "Desktop"
        case .lockScreenOnly: "Lock Screen"
        case nil: nil
        }
    }

    var body: some View {
        Button {
            viewModel.selectedPlaylistID = playlist.id
            viewModel.selectedTab = .playlists
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topLeading) {
                    previewVisual
                        .frame(width: 280, height: 158)
                        .clipped()

                    HStack(spacing: 6) {
                        if let activeSlotTitle {
                            cardBadge(
                                title: activeSlotTitle,
                                systemImage: "play.circle.fill",
                                foreground: WallspaceTheme.successText
                            )
                        }

                        Spacer(minLength: 4)

                        if playlist.isShuffleEnabled {
                            cardBadge(
                                title: "Shuffle",
                                systemImage: "shuffle",
                                foreground: WallspaceTheme.accentReadable
                            )
                        }
                    }
                    .padding(8)
                    .allowsHitTesting(false)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(playlist.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .lineLimit(1)

                    Text("\(itemCountLabel) | \(playlist.rotationInterval.label)")
                        .font(.caption)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .lineLimit(1)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(WallspaceTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: activeSlot != nil ? 1.5 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .pointingHandCursor()
        .accessibilityLabel(accessibilityDescription)
    }

    @ViewBuilder
    private var previewVisual: some View {
        let items = resolvedPreviewItems
        if items.count >= 4 {
            VStack(spacing: 2) {
                HStack(spacing: 2) {
                    collageThumbnail(for: items[0], size: CGSize(width: 139, height: 78))
                    collageThumbnail(for: items[1], size: CGSize(width: 139, height: 78))
                }
                HStack(spacing: 2) {
                    collageThumbnail(for: items[2], size: CGSize(width: 139, height: 78))
                    collageThumbnail(for: items[3], size: CGSize(width: 139, height: 78))
                }
            }
            .background(WallspaceTheme.canvas)
        } else if items.count >= 2 {
            HStack(spacing: 2) {
                collageThumbnail(for: items[0], size: CGSize(width: 139, height: 158))
                collageThumbnail(for: items[1], size: CGSize(width: 139, height: 158))
            }
            .background(WallspaceTheme.canvas)
        } else if let first = items.first {
            CachedWallpaperThumbnailView(
                item: first,
                viewModel: viewModel,
                maxDimension: 360,
                emptyPlaceholderSymbol: "rectangle.stack",
                placeholderFont: .title2,
                fixedSize: CGSize(width: 280, height: 158)
            )
        } else {
            ZStack {
                WallspaceTheme.canvas
                Image(systemName: "rectangle.stack")
                    .font(.title2)
                    .foregroundStyle(WallspaceTheme.textMuted)
                    .accessibilityHidden(true)
            }
        }
    }

    private func collageThumbnail(for item: WallpaperItem, size: CGSize) -> some View {
        CachedWallpaperThumbnailView(
            item: item,
            viewModel: viewModel,
            maxDimension: 240,
            emptyPlaceholderSymbol: "photo",
            placeholderFont: .subheadline,
            fixedSize: size
        )
    }

    private func cardBadge(title: String, systemImage: String?, foreground: Color) -> some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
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

    private var borderColor: Color {
        if activeSlot != nil {
            return WallspaceTheme.accentReadable
        }
        return isHovered ? WallspaceTheme.controlBorder : WallspaceTheme.subtleBorder
    }

    private var accessibilityDescription: String {
        var parts = [playlist.name, itemCountLabel, playlist.rotationInterval.label]
        if playlist.isShuffleEnabled {
            parts.append("Shuffle enabled")
        }
        if let activeSlotTitle {
            parts.append("Active on \(activeSlotTitle)")
        }
        return parts.joined(separator: ", ")
    }
}
