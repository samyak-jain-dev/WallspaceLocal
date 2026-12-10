import SwiftUI
import UniformTypeIdentifiers
import WallspaceCore

enum PlaylistsWorkspaceSection: String, CaseIterable, Identifiable, Sendable {
    case playlists
    case schedules

    var id: String { rawValue }

    var title: String {
        switch self {
        case .playlists: "Playlists"
        case .schedules: "Schedules"
        }
    }

    var systemImage: String {
        switch self {
        case .playlists: "rectangle.stack"
        case .schedules: "calendar.badge.clock"
        }
    }
}

struct PlaylistsView: View {
    let viewModel: AppViewModel

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _selectedSection: State<PlaylistsWorkspaceSection>
    private var _isCreateSheetPresented = State(initialValue: false)
    private var _playlistToRename = State<WallpaperPlaylist?>(initialValue: nil)
    private var _playlistPendingDeletion = State<WallpaperPlaylist?>(initialValue: nil)
    private var _playlistForAddingWallpapers = State<WallpaperPlaylist?>(initialValue: nil)

    init(
        viewModel: AppViewModel,
        initialSection: PlaylistsWorkspaceSection = .playlists
    ) {
        self.viewModel = viewModel
        self._selectedSection = State(initialValue: initialSection)
    }

    private var selectedSection: PlaylistsWorkspaceSection {
        get { _selectedSection.wrappedValue }
        nonmutating set { _selectedSection.wrappedValue = newValue }
    }

    private var isCreateSheetPresented: Bool {
        get { _isCreateSheetPresented.wrappedValue }
        nonmutating set { _isCreateSheetPresented.wrappedValue = newValue }
    }

    private var playlistToRename: WallpaperPlaylist? {
        get { _playlistToRename.wrappedValue }
        nonmutating set { _playlistToRename.wrappedValue = newValue }
    }

    private var playlistPendingDeletion: WallpaperPlaylist? {
        get { _playlistPendingDeletion.wrappedValue }
        nonmutating set { _playlistPendingDeletion.wrappedValue = newValue }
    }

    private var playlistForAddingWallpapers: WallpaperPlaylist? {
        get { _playlistForAddingWallpapers.wrappedValue }
        nonmutating set { _playlistForAddingWallpapers.wrappedValue = newValue }
    }

    private var effectiveSelectedPlaylist: WallpaperPlaylist? {
        viewModel.selectedPlaylist ?? viewModel.playlists.first
    }

    private var activeSlotEntries: [(slot: PlaylistSlot, playlistID: UUID)] {
        PlaylistSlot.allCases.compactMap { slot in
            let id: UUID?
            switch slot {
            case .combined:
                id = viewModel.activeCombinedPlaylistID ?? viewModel.activePlaylistSlots[.combined]?.playlistID
            case .desktopOnly:
                id = viewModel.activeDesktopOnlyPlaylistID ?? viewModel.activePlaylistSlots[.desktopOnly]?.playlistID
            case .lockScreenOnly:
                id = viewModel.activeLockScreenOnlyPlaylistID ?? viewModel.activePlaylistSlots[.lockScreenOnly]?.playlistID
            }
            guard let id else { return nil }
            return (slot: slot, playlistID: id)
        }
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
                loadedContentView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WallspaceTheme.canvas)
        .sheet(
            isPresented: Binding(
                get: { isCreateSheetPresented },
                set: { isCreateSheetPresented = $0 }
            )
        ) {
            CreatePlaylistSheet(viewModel: viewModel)
        }
        .sheet(
            item: Binding(
                get: { playlistToRename },
                set: { playlistToRename = $0 }
            )
        ) { target in
            CreatePlaylistSheet(
                viewModel: viewModel,
                existingPlaylist: latestPlaylist(for: target)
            )
        }
        .sheet(
            item: Binding(
                get: { playlistForAddingWallpapers },
                set: { playlistForAddingWallpapers = $0 }
            )
        ) { target in
            let currentTarget = latestPlaylist(for: target)
            WallpaperPickerSheet(
                viewModel: viewModel,
                title: "Add Wallpapers to \"\(currentTarget.name)\"",
                subtitle: "Select one or more wallpapers to add to this playlist.",
                mode: .multiple(
                    excludedIDs: Set(currentTarget.wallpaperIDs),
                    onConfirm: { selectedIDs in
                        Task {
                            await viewModel.addWallpapers(selectedIDs, toPlaylist: currentTarget.id)
                        }
                    }
                )
            )
        }
        .alert(
            "Delete Playlist?",
            isPresented: Binding(
                get: { playlistPendingDeletion != nil },
                set: { isPresented in
                    if !isPresented {
                        playlistPendingDeletion = nil
                    }
                }
            ),
            presenting: playlistPendingDeletion
        ) { target in
            Button("Delete Playlist", role: .destructive) {
                playlistPendingDeletion = nil
                Task {
                    await viewModel.deletePlaylist(id: target.id)
                }
            }
            Button("Cancel", role: .cancel) {
                playlistPendingDeletion = nil
            }
        } message: { target in
            Text("Delete \"\(target.name)\"? Your wallpapers in the library will not be deleted.")
        }
    }

    private var loadedContentView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: WallspaceTheme.sectionSpacing) {
                headerBar
                subNavigationBar

                switch selectedSection {
                case .playlists:
                    playlistsWorkspaceBody
                case .schedules:
                    AutomationSchedulesSection(viewModel: viewModel)
                }
            }
            .padding(.horizontal, WallspaceTheme.heroPadding)
            .padding(.vertical, 20)
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Playlists & Schedules")
                .font(.title2.bold())
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text("Manage rotating wallpaper playlists and automatic Day/Night or Light/Dark schedules.")
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .lineLimit(2)
        }
    }

    private var subNavigationBar: some View {
        ViewThatFits(in: .horizontal) {
            subNavigationStrip

            ScrollView(.horizontal, showsIndicators: false) {
                subNavigationStrip
                    .padding(.vertical, 2)
            }
        }
    }

    private var subNavigationStrip: some View {
        HStack(spacing: 4) {
            ForEach(PlaylistsWorkspaceSection.allCases) { section in
                PlaylistsSectionTabButton(
                    section: section,
                    count: sectionCount(for: section),
                    isSelected: selectedSection == section,
                    action: {
                        selectedSection = section
                    }
                )
            }
        }
        .padding(4)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
        }
    }

    @ViewBuilder
    private var playlistsWorkspaceBody: some View {
        VStack(alignment: .leading, spacing: WallspaceTheme.sectionSpacing) {
            if viewModel.hasAnyActivePlaylist && !activeSlotEntries.isEmpty {
                activeSlotsControlStrip
            }

            if viewModel.playlists.isEmpty {
                emptyPlaylistsView
            } else {
                playlistsMasterDetailWorkspace
            }
        }
    }

    private var activeSlotsControlStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Active Rotation")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                Text(activeSlotEntries.count == 1 ? "1 active slot" : "\(activeSlotEntries.count) active slots")
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textMuted)
            }

            VStack(spacing: 8) {
                ForEach(activeSlotEntries, id: \.slot) { entry in
                    activeSlotRow(slot: entry.slot, playlistID: entry.playlistID)
                }
            }
        }
    }

    private func activeSlotRow(slot: PlaylistSlot, playlistID: UUID) -> some View {
        let playlist = viewModel.playlists.first(where: { $0.id == playlistID })
        let runtime = viewModel.activePlaylistSlots[slot]
        let status = slotRuntimeStatus(slot: slot, playlist: playlist, runtime: runtime)
        let currentItem = viewModel.item(for: runtime?.currentWallpaperID)
        let playableCount = runtime?.playableCount ?? playableWallpaperCount(for: playlist)
        let canResume = canResumeManualPause(for: slot, runtime: runtime)
        let disabledStepReason = stepDisabledReason(
            for: slot,
            playableCount: playableCount,
            runtime: runtime
        )
        let canStep = canStepSlot(for: slot, playableCount: playableCount, runtime: runtime)

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 14) {
                activeSlotInfo(
                    slot: slot,
                    playlistName: playlist?.name ?? "Playlist",
                    status: status,
                    currentItemTitle: currentItem?.title
                )
                .frame(minWidth: 280, maxWidth: .infinity, alignment: .leading)

                activeSlotControls(
                    slot: slot,
                    canStep: canStep,
                    disabledStepReason: disabledStepReason,
                    canResume: canResume
                )
            }

            VStack(alignment: .leading, spacing: 10) {
                activeSlotInfo(
                    slot: slot,
                    playlistName: playlist?.name ?? "Playlist",
                    status: status,
                    currentItemTitle: currentItem?.title
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                activeSlotControls(
                    slot: slot,
                    canStep: canStep,
                    disabledStepReason: disabledStepReason,
                    canResume: canResume
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.accentReadable, lineWidth: 1)
        }
    }

    private func activeSlotInfo(
        slot: PlaylistSlot,
        playlistName: String,
        status: SlotStatusPresentation,
        currentItemTitle: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    slotHeaderIdentity(slot: slot, playlistName: playlistName)

                    statusBadge(
                        title: status.title,
                        foreground: status.color,
                        background: WallspaceTheme.surfaceElevated,
                        border: WallspaceTheme.subtleBorder
                    )
                }

                VStack(alignment: .leading, spacing: 5) {
                    slotHeaderIdentity(slot: slot, playlistName: playlistName)

                    statusBadge(
                        title: status.title,
                        foreground: status.color,
                        background: WallspaceTheme.surfaceElevated,
                        border: WallspaceTheme.subtleBorder,
                        allowsHorizontalCompression: true
                    )
                }
            }

            if let currentItemTitle {
                Text("Current wallpaper: \(currentItemTitle)")
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    private func slotHeaderIdentity(slot: PlaylistSlot, playlistName: String) -> some View {
        HStack(spacing: 8) {
            statusBadge(
                title: slotDisplayTitle(for: slot),
                foreground: WallspaceTheme.accentReadable,
                background: WallspaceTheme.surfaceElevated,
                border: WallspaceTheme.controlBorder
            )

            Text(playlistName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)
                .lineLimit(1)
                .layoutPriority(1)
        }
    }

    private func activeSlotControls(
        slot: PlaylistSlot,
        canStep: Bool,
        disabledStepReason: String?,
        canResume: Bool
    ) -> some View {
        let slotName = slotDisplayTitle(for: slot)
        let previousHelp = disabledStepReason ?? "Previous"
        let nextHelp = disabledStepReason ?? "Next"

        return HStack(spacing: 8) {
            Button {
                Task {
                    await viewModel.stepPreviousPlaylist(slot: slot)
                }
            } label: {
                Image(systemName: "backward.fill")
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(!canStep)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Previous wallpaper in \(slotName) playlist")
            .help(previousHelp)

            Button {
                Task {
                    await viewModel.stepNextPlaylist(slot: slot)
                }
            } label: {
                Image(systemName: "forward.fill")
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(!canStep)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Next wallpaper in \(slotName) playlist")
            .help(nextHelp)

            if canResume {
                Button {
                    Task {
                        await viewModel.resumeManualPlaylistPause(slot: slot)
                    }
                } label: {
                    Label("Resume", systemImage: "play.fill")
                }
                .buttonStyle(PrimaryActionButtonStyle())
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Resume \(slotName) playlist rotation")
                .help("Resume")
            }

            Button {
                Task {
                    await viewModel.stopPlaylistSlot(slot)
                }
            } label: {
                Label("Stop", systemImage: "stop.fill")
                    .foregroundStyle(WallspaceTheme.dangerText)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Stop \(slotName) playlist")
            .help("Stop")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var emptyPlaylistsView: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack.badge.plus")
                .font(.largeTitle)
                .foregroundStyle(WallspaceTheme.textMuted)
                .accessibilityHidden(true)

            Text("No playlists yet")
                .font(.title3.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text("Create a playlist to rotate wallpapers automatically.")
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

            Button {
                isCreateSheetPresented = true
            } label: {
                Label("Create Playlist", systemImage: "plus")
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

    private var playlistsMasterDetailWorkspace: some View {
        let selected = effectiveSelectedPlaylist

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                playlistsRail(
                    isCompactStacked: false,
                    selectedPlaylistID: selected?.id
                )
                .frame(width: 270)

                if let selected {
                    playlistDetailEditor(for: selected)
                        .frame(minWidth: 646, idealWidth: 646, maxWidth: .infinity, alignment: .topLeading)
                }
            }

            VStack(alignment: .leading, spacing: 16) {
                playlistsRail(
                    isCompactStacked: true,
                    selectedPlaylistID: selected?.id
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                if let selected {
                    playlistDetailEditor(for: selected)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
    }

    private func playlistsRail(
        isCompactStacked: Bool,
        selectedPlaylistID: UUID?
    ) -> some View {
        let maxScrollHeight: CGFloat = isCompactStacked ? 210 : 520
        let scrollHeight = min(maxScrollHeight, max(78, CGFloat(viewModel.playlists.count) * 76 + 8))

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text("Playlists")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                Text("\(viewModel.playlists.count)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(WallspaceTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))

                Spacer(minLength: 4)

                Button {
                    isCreateSheetPresented = true
                } label: {
                    Label("New Playlist", systemImage: "plus")
                }
                .buttonStyle(PrimaryActionButtonStyle())
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("New Playlist")
            }

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 8) {
                    ForEach(viewModel.playlists) { playlist in
                        PlaylistRailRow(
                            playlist: playlist,
                            isSelected: playlist.id == selectedPlaylistID,
                            activeSlot: viewModel.activeSlot(for: playlist.id),
                            onSelect: {
                                viewModel.selectedPlaylistID = playlist.id
                            }
                        )
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: scrollHeight)
        }
        .padding(14)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private func playlistDetailEditor(for playlist: WallpaperPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            detailHeader(for: playlist)

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            activationSlotBar(for: playlist)

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            playbackSettingsStrip(for: playlist)

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            orderedWallpaperList(for: playlist)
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

    private func detailHeader(for playlist: WallpaperPlaylist) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                detailTitleBlock(for: playlist)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                detailHeaderActions(for: playlist)
            }

            VStack(alignment: .leading, spacing: 10) {
                detailTitleBlock(for: playlist)
                detailHeaderActions(for: playlist)
            }
        }
    }

    private func detailTitleBlock(for playlist: WallpaperPlaylist) -> some View {
        let countLabel = itemCountLabel(for: playlist.wallpaperIDs.count)
        let activeSlot = viewModel.activeSlot(for: playlist.id)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(playlist.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .lineLimit(1)

                if let activeSlot {
                    statusBadge(
                        title: slotDisplayTitle(for: activeSlot),
                        foreground: WallspaceTheme.successText,
                        background: WallspaceTheme.surfaceElevated,
                        border: WallspaceTheme.subtleBorder
                    )
                }
            }

            Text(detailSummaryText(countLabel: countLabel, playlist: playlist))
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .lineLimit(1)
        }
    }

    private func detailHeaderActions(for playlist: WallpaperPlaylist) -> some View {
        HStack(spacing: 8) {
            Button {
                playlistToRename = playlist
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Rename \(playlist.name)")

            Button {
                playlistPendingDeletion = playlist
            } label: {
                Label("Delete", systemImage: "trash")
                    .foregroundStyle(WallspaceTheme.dangerText)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Delete \(playlist.name)")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func activationSlotBar(for playlist: WallpaperPlaylist) -> some View {
        let currentSlot = viewModel.activeSlot(for: playlist.id)

        return VStack(alignment: .leading, spacing: 8) {
            Text("Activation Slot")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textSecondary)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    slotButtonsRow(for: playlist, activeSlot: currentSlot)
                }
                .fixedSize(horizontal: true, vertical: false)

                VStack(alignment: .leading, spacing: 8) {
                    slotButtonsRow(for: playlist, activeSlot: currentSlot)
                }
            }

            if playlist.wallpaperIDs.isEmpty {
                Text("Add at least one wallpaper to activate this playlist.")
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textMuted)
            }
        }
    }

    @ViewBuilder
    private func slotButtonsRow(for playlist: WallpaperPlaylist, activeSlot: PlaylistSlot?) -> some View {
        ForEach(PlaylistSlot.allCases, id: \.self) { slot in
            let isActive = activeSlot == slot
            PlaylistSlotToggleButton(
                slot: slot,
                isActive: isActive,
                isDisabled: !isActive && playlist.wallpaperIDs.isEmpty,
                action: {
                    Task {
                        if isActive {
                            await viewModel.stopPlaylistSlot(slot)
                        } else {
                            await viewModel.activatePlaylist(playlist.id, for: slot)
                        }
                    }
                }
            )
        }
    }

    private func playbackSettingsStrip(for playlist: WallpaperPlaylist) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: 16) {
                rotationIntervalControl(for: playlist)
                shuffleToggleControl(for: playlist)
                Spacer(minLength: 8)
                addWallpapersButton(for: playlist)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .bottom, spacing: 16) {
                    rotationIntervalControl(for: playlist)
                    shuffleToggleControl(for: playlist)
                }
                addWallpapersButton(for: playlist)
            }
        }
    }

    private func rotationIntervalControl(for playlist: WallpaperPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Rotation Interval")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textSecondary)

            Menu {
                ForEach(PlaylistRotationInterval.allCases, id: \.self) { interval in
                    Button {
                        Task {
                            await viewModel.setPlaylistRotationInterval(interval, for: playlist.id)
                        }
                    } label: {
                        if playlist.rotationInterval == interval {
                            Label("\(interval.label) (Selected)", systemImage: "checkmark")
                        } else {
                            Text(interval.label)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.accentReadable)
                        .accessibilityHidden(true)

                    Text(playlist.rotationInterval.label)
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
            .accessibilityLabel("Rotation Interval: \(playlist.rotationInterval.label)")
            .pointingHandCursor()
        }
    }

    private func shuffleToggleControl(for playlist: WallpaperPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Playback Order")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textSecondary)

            Toggle(
                "Shuffle",
                isOn: Binding(
                    get: { playlist.isShuffleEnabled },
                    set: { enabled in
                        Task {
                            await viewModel.setPlaylistShuffleEnabled(enabled, for: playlist.id)
                        }
                    }
                )
            )
            .toggleStyle(.switch)
            .tint(WallspaceTheme.accent)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(WallspaceTheme.textPrimary)
            .padding(.vertical, 5)
            .pointingHandCursor()
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func addWallpapersButton(for playlist: WallpaperPlaylist) -> some View {
        Button {
            playlistForAddingWallpapers = playlist
        } label: {
            Label("Add Wallpapers", systemImage: "plus")
        }
        .buttonStyle(PrimaryActionButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Add Wallpapers to \(playlist.name)")
    }

    private func orderedWallpaperList(for playlist: WallpaperPlaylist) -> some View {
        let totalCount = playlist.wallpaperIDs.count

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Wallpapers")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                Text(itemCountLabel(for: totalCount))
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textMuted)

                Spacer(minLength: 8)

                if totalCount > 1 {
                    Text("Drag rows or use arrows to reorder")
                        .font(.caption)
                        .foregroundStyle(WallspaceTheme.textMuted)
                }
            }

            if playlist.wallpaperIDs.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.title2)
                        .foregroundStyle(WallspaceTheme.textMuted)
                        .accessibilityHidden(true)

                    Text("This playlist has no wallpapers yet.")
                        .font(.subheadline)
                        .foregroundStyle(WallspaceTheme.textSecondary)

                    Button {
                        playlistForAddingWallpapers = playlist
                    } label: {
                        Label("Add Wallpapers", systemImage: "plus")
                    }
                    .buttonStyle(PrimaryActionButtonStyle())
                }
                .padding(24)
                .frame(maxWidth: .infinity)
                .background(WallspaceTheme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                        .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
                }
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(Array(playlist.wallpaperIDs.enumerated()), id: \.element) { index, wallpaperID in
                        PlaylistWallpaperRow(
                            index: index,
                            totalCount: totalCount,
                            wallpaperID: wallpaperID,
                            item: viewModel.item(for: wallpaperID),
                            viewModel: viewModel,
                            onPreview: { item in
                                viewModel.openFullscreen(item)
                            },
                            onMoveUp: {
                                Task {
                                    await viewModel.moveWallpaper(
                                        inPlaylist: playlist.id,
                                        fromIndex: index,
                                        toIndex: index - 1
                                    )
                                }
                            },
                            onMoveDown: {
                                Task {
                                    await viewModel.moveWallpaper(
                                        inPlaylist: playlist.id,
                                        fromIndex: index,
                                        toIndex: index + 1
                                    )
                                }
                            },
                            onRemove: {
                                Task {
                                    await viewModel.removeWallpaper(wallpaperID, fromPlaylist: playlist.id)
                                }
                            },
                            onDropReorder: { sourceID in
                                Task {
                                    await moveDraggedWallpaper(
                                        sourceID: sourceID,
                                        targetID: wallpaperID,
                                        inPlaylist: playlist.id
                                    )
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    private func moveDraggedWallpaper(
        sourceID: UUID,
        targetID: UUID,
        inPlaylist playlistID: UUID
    ) async {
        guard sourceID != targetID,
              let currentPlaylist = viewModel.playlists.first(where: { $0.id == playlistID }),
              let fromIndex = currentPlaylist.wallpaperIDs.firstIndex(of: sourceID),
              let toIndex = currentPlaylist.wallpaperIDs.firstIndex(of: targetID),
              fromIndex != toIndex else {
            return
        }
        await viewModel.moveWallpaper(inPlaylist: playlistID, fromIndex: fromIndex, toIndex: toIndex)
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

    @ViewBuilder
    private func statusBadge(
        title: String,
        foreground: Color,
        background: Color,
        border: Color,
        allowsHorizontalCompression: Bool = false
    ) -> some View {
        let badge = Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
            }

        if allowsHorizontalCompression {
            badge
        } else {
            badge.fixedSize(horizontal: true, vertical: false)
        }
    }

    private func latestPlaylist(for playlist: WallpaperPlaylist) -> WallpaperPlaylist {
        viewModel.playlists.first(where: { $0.id == playlist.id }) ?? playlist
    }

    private func sectionCount(for section: PlaylistsWorkspaceSection) -> Int {
        switch section {
        case .playlists: viewModel.playlists.count
        case .schedules: viewModel.activeScheduleCount
        }
    }

    private func slotDisplayTitle(for slot: PlaylistSlot) -> String {
        switch slot {
        case .combined: "Combined"
        case .desktopOnly: "Desktop Only"
        case .lockScreenOnly: "Lock Screen Only"
        }
    }

    private func itemCountLabel(for count: Int) -> String {
        count == 1 ? "1 item" : "\(count) items"
    }

    private func detailSummaryText(countLabel: String, playlist: WallpaperPlaylist) -> String {
        var parts = [countLabel, playlist.rotationInterval.label]
        if playlist.isShuffleEnabled {
            parts.append("Shuffle On")
        }
        return parts.joined(separator: " | ")
    }

    private func playableWallpaperCount(for playlist: WallpaperPlaylist?) -> Int {
        guard let playlist else { return 0 }
        return playlist.wallpaperIDs.reduce(into: 0) { count, wallpaperID in
            if let item = viewModel.item(for: wallpaperID), item.availability == .available {
                count += 1
            }
        }
    }

    private func canResumeManualPause(
        for slot: PlaylistSlot,
        runtime: PlaylistSlotRuntimeState?
    ) -> Bool {
        guard let runtime, runtime.playableCount > 0, !runtime.isPausedByAutoPause else {
            return false
        }
        switch slot {
        case .combined:
            let desktopResumable = runtime.isDesktopPausedByManualApply && !runtime.isDesktopPausedByScheduler
            let lockResumable = runtime.isLockScreenPausedByManualApply && !runtime.isLockScreenPausedByScheduler
            return desktopResumable || lockResumable
        case .desktopOnly:
            return runtime.isDesktopPausedByManualApply && !runtime.isDesktopPausedByScheduler
        case .lockScreenOnly:
            return runtime.isLockScreenPausedByManualApply && !runtime.isLockScreenPausedByScheduler
        }
    }

    private func canStepSlot(
        for slot: PlaylistSlot,
        playableCount: Int? = nil,
        runtime: PlaylistSlotRuntimeState?
    ) -> Bool {
        let resolvedPlayableCount = playableCount ?? runtime?.playableCount ?? 0
        return stepDisabledReason(
            for: slot,
            playableCount: resolvedPlayableCount,
            runtime: runtime
        ) == nil
    }

    private func stepDisabledReason(
        for slot: PlaylistSlot,
        playableCount: Int,
        runtime: PlaylistSlotRuntimeState?
    ) -> String? {
        guard let runtime else {
            guard playableCount > 0 else {
                return "No playable wallpapers in this playlist."
            }
            let hasUnclaimedTarget: Bool
            switch slot {
            case .combined:
                hasUnclaimedTarget = viewModel.desktopClaimedByScheduler == nil
                    || viewModel.lockScreenClaimedByScheduler == nil
            case .desktopOnly:
                hasUnclaimedTarget = viewModel.desktopClaimedByScheduler == nil
            case .lockScreenOnly:
                hasUnclaimedTarget = viewModel.lockScreenClaimedByScheduler == nil
            }
            return hasUnclaimedTarget ? nil : "Paused while an active schedule controls this target."
        }

        guard runtime.playableCount > 0 else {
            return "No playable wallpapers in this playlist."
        }

        guard !runtime.isPausedByAutoPause else {
            return "Paused while Auto-Pause is active."
        }

        let hasUnclaimedTarget: Bool
        switch slot {
        case .combined:
            hasUnclaimedTarget = !runtime.isDesktopPausedByScheduler || !runtime.isLockScreenPausedByScheduler
        case .desktopOnly:
            hasUnclaimedTarget = !runtime.isDesktopPausedByScheduler
        case .lockScreenOnly:
            hasUnclaimedTarget = !runtime.isLockScreenPausedByScheduler
        }

        return hasUnclaimedTarget ? nil : "Paused while an active schedule controls this target."
    }

    private struct SlotStatusPresentation {
        let title: String
        let color: Color
    }

    private func slotRuntimeStatus(
        slot: PlaylistSlot,
        playlist: WallpaperPlaylist?,
        runtime: PlaylistSlotRuntimeState?
    ) -> SlotStatusPresentation {
        guard let runtime else {
            let playable = playableWallpaperCount(for: playlist)
            if playable == 0 {
                return SlotStatusPresentation(title: "No Playable Items", color: WallspaceTheme.warningText)
            }
            return SlotStatusPresentation(title: "Active", color: WallspaceTheme.accentReadable)
        }

        if runtime.playableCount == 0 {
            return SlotStatusPresentation(title: "No Playable Items", color: WallspaceTheme.warningText)
        }

        switch slot {
        case .desktopOnly:
            if runtime.isEffectivelyRotatingDesktop {
                return SlotStatusPresentation(title: "Rotating", color: WallspaceTheme.successText)
            }
            if runtime.isPausedByAutoPause {
                return SlotStatusPresentation(title: "Auto-Paused", color: WallspaceTheme.warningText)
            }
            if runtime.isDesktopPausedByScheduler {
                return SlotStatusPresentation(title: "Paused by Schedule", color: WallspaceTheme.warningText)
            }
            if runtime.isDesktopPausedByManualApply {
                return SlotStatusPresentation(title: "Paused by Manual Apply", color: WallspaceTheme.warningText)
            }
            return SlotStatusPresentation(title: "Paused", color: WallspaceTheme.warningText)

        case .lockScreenOnly:
            if runtime.isEffectivelyRotatingLockScreen {
                return SlotStatusPresentation(title: "Rotating", color: WallspaceTheme.successText)
            }
            if runtime.isPausedByAutoPause {
                return SlotStatusPresentation(title: "Auto-Paused", color: WallspaceTheme.warningText)
            }
            if runtime.isLockScreenPausedByScheduler {
                return SlotStatusPresentation(title: "Paused by Schedule", color: WallspaceTheme.warningText)
            }
            if runtime.isLockScreenPausedByManualApply {
                return SlotStatusPresentation(title: "Paused by Manual Apply", color: WallspaceTheme.warningText)
            }
            return SlotStatusPresentation(title: "Paused", color: WallspaceTheme.warningText)

        case .combined:
            let desktopRotating = runtime.isEffectivelyRotatingDesktop
            let lockRotating = runtime.isEffectivelyRotatingLockScreen
            if desktopRotating && lockRotating {
                return SlotStatusPresentation(title: "Rotating", color: WallspaceTheme.successText)
            }
            if !desktopRotating && !lockRotating {
                if runtime.isPausedByAutoPause {
                    return SlotStatusPresentation(title: "Auto-Paused", color: WallspaceTheme.warningText)
                }
                if runtime.isDesktopPausedByScheduler && runtime.isLockScreenPausedByScheduler {
                    return SlotStatusPresentation(title: "Paused by Schedule", color: WallspaceTheme.warningText)
                }
                if runtime.isDesktopPausedByManualApply
                    && !runtime.isDesktopPausedByScheduler
                    && runtime.isLockScreenPausedByManualApply
                    && !runtime.isLockScreenPausedByScheduler {
                    return SlotStatusPresentation(title: "Paused by Manual Apply", color: WallspaceTheme.warningText)
                }
                let lockText = combinedTargetStatusLabel(
                    targetName: "Lock Screen",
                    isRotating: false,
                    pausedByManualApply: runtime.isLockScreenPausedByManualApply,
                    pausedByScheduler: runtime.isLockScreenPausedByScheduler,
                    pausedByAutoPause: runtime.isPausedByAutoPause
                )
                let desktopText = combinedTargetStatusLabel(
                    targetName: "Desktop",
                    isRotating: false,
                    pausedByManualApply: runtime.isDesktopPausedByManualApply,
                    pausedByScheduler: runtime.isDesktopPausedByScheduler,
                    pausedByAutoPause: runtime.isPausedByAutoPause
                )
                return SlotStatusPresentation(title: "\(lockText), \(desktopText)", color: WallspaceTheme.warningText)
            }

            let desktopText = combinedTargetStatusLabel(
                targetName: "Desktop",
                isRotating: desktopRotating,
                pausedByManualApply: runtime.isDesktopPausedByManualApply,
                pausedByScheduler: runtime.isDesktopPausedByScheduler,
                pausedByAutoPause: runtime.isPausedByAutoPause
            )
            let lockText = combinedTargetStatusLabel(
                targetName: "Lock Screen",
                isRotating: lockRotating,
                pausedByManualApply: runtime.isLockScreenPausedByManualApply,
                pausedByScheduler: runtime.isLockScreenPausedByScheduler,
                pausedByAutoPause: runtime.isPausedByAutoPause
            )
            let ordered = lockRotating ? "\(lockText), \(desktopText)" : "\(desktopText), \(lockText)"
            return SlotStatusPresentation(title: ordered, color: WallspaceTheme.warningText)
        }
    }

    private func combinedTargetStatusLabel(
        targetName: String,
        isRotating: Bool,
        pausedByManualApply: Bool,
        pausedByScheduler: Bool,
        pausedByAutoPause: Bool
    ) -> String {
        if isRotating {
            return "\(targetName) Rotating"
        }
        if pausedByAutoPause {
            return "\(targetName) Auto-Paused"
        }
        if pausedByScheduler {
            return "\(targetName) Paused by Schedule"
        }
        if pausedByManualApply {
            return "\(targetName) Paused by Manual Apply"
        }
        return "\(targetName) Paused"
    }
}

private struct PlaylistsSectionTabButton: View {
    let section: PlaylistsWorkspaceSection
    let count: Int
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
            HStack(spacing: 6) {
                Image(systemName: section.systemImage)
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)

                Text(section.title)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)

                Text("\(count)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(isSelected ? Color.white : WallspaceTheme.textPrimary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(badgeBackgroundColor)
                    .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
            }
            .foregroundStyle(isSelected ? Color.white : WallspaceTheme.textSecondary)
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
        .accessibilityLabel("\(section.title), \(count) \(count == 1 ? "item" : "items")")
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

    private var badgeBackgroundColor: Color {
        if isSelected {
            return Color.black.opacity(0.28)
        }
        return isHovered ? WallspaceTheme.surface : WallspaceTheme.surfaceElevated
    }
}

private struct PlaylistRailRow: View {
    let playlist: WallpaperPlaylist
    let isSelected: Bool
    let activeSlot: PlaylistSlot?
    let onSelect: () -> Void

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isHovered = State(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    private var itemCountLabel: String {
        playlist.wallpaperIDs.count == 1 ? "1 item" : "\(playlist.wallpaperIDs.count) items"
    }

    private var activeSlotBadgeTitle: String? {
        switch activeSlot {
        case .combined: "Combined"
        case .desktopOnly: "Desktop"
        case .lockScreenOnly: "Lock Screen"
        case nil: nil
        }
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Text(playlist.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if let activeSlotBadgeTitle {
                        Text(activeSlotBadgeTitle)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(WallspaceTheme.successText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(WallspaceTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                                    .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                HStack(spacing: 6) {
                    Text("\(itemCountLabel) | \(playlist.rotationInterval.label)")
                        .font(.caption)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if playlist.isShuffleEnabled {
                        HStack(spacing: 3) {
                            Image(systemName: "shuffle")
                                .font(.caption2.weight(.semibold))
                                .accessibilityHidden(true)
                            Text("Shuffle")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(WallspaceTheme.accentReadable)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isSelected ? 1.5 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .pointingHandCursor()
        .accessibilityLabel(accessibilityDescription)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var backgroundColor: Color {
        if isSelected || isHovered {
            return WallspaceTheme.surfaceElevated
        }
        return WallspaceTheme.canvas
    }

    private var borderColor: Color {
        if isSelected {
            return WallspaceTheme.accentReadable
        }
        return isHovered ? WallspaceTheme.controlBorder : WallspaceTheme.subtleBorder
    }

    private var accessibilityDescription: String {
        var parts = [playlist.name, itemCountLabel, playlist.rotationInterval.label]
        if playlist.isShuffleEnabled {
            parts.append("Shuffle enabled")
        }
        if let activeSlotBadgeTitle {
            parts.append("Active on \(activeSlotBadgeTitle)")
        }
        return parts.joined(separator: ", ")
    }
}

private struct PlaylistSlotToggleButton: View {
    let slot: PlaylistSlot
    let isActive: Bool
    let isDisabled: Bool
    let action: () -> Void

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isHovered = State(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    private var title: String {
        switch slot {
        case .combined: "Combined"
        case .desktopOnly: "Desktop Only"
        case .lockScreenOnly: "Lock Screen Only"
        }
    }

    private var systemImage: String {
        switch slot {
        case .combined: "display.2"
        case .desktopOnly: "display"
        case .lockScreenOnly: "lock.display"
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isActive ? "checkmark.circle.fill" : systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(iconColor)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.subheadline.weight(isActive ? .semibold : .medium))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isActive ? 1.5 : 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovering in
            isHovered = hovering
        }
        .pointingHandCursor()
        .accessibilityLabel(isActive ? "Stop \(title)" : "Activate on \(title)")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    private var iconColor: Color {
        if isDisabled {
            return WallspaceTheme.textMuted
        }
        return isActive ? Color.white : WallspaceTheme.accentReadable
    }

    private var textColor: Color {
        if isDisabled {
            return WallspaceTheme.textMuted
        }
        return isActive ? Color.white : WallspaceTheme.textPrimary
    }

    private var backgroundColor: Color {
        if isDisabled {
            return WallspaceTheme.surface
        }
        if isActive {
            return isHovered ? WallspaceTheme.accentHover : WallspaceTheme.accent
        }
        return isHovered ? WallspaceTheme.color(hex: 0x262A35) : WallspaceTheme.surfaceElevated
    }

    private var borderColor: Color {
        if isDisabled {
            return WallspaceTheme.subtleBorder
        }
        if isActive {
            return WallspaceTheme.accentReadable
        }
        return isHovered ? WallspaceTheme.textSecondary : WallspaceTheme.controlBorder
    }
}

private struct PlaylistWallpaperRow: View {
    let index: Int
    let totalCount: Int
    let wallpaperID: UUID
    let item: WallpaperItem?
    let viewModel: AppViewModel
    let onPreview: (WallpaperItem) -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onRemove: () -> Void
    let onDropReorder: (UUID) -> Void

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isHovered = State(initialValue: false)
    private var _isDropTargeted = State(initialValue: false)

    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    private var isDropTargeted: Bool {
        get { _isDropTargeted.wrappedValue }
        nonmutating set { _isDropTargeted.wrappedValue = newValue }
    }

    private var displayTitle: String {
        item?.title ?? "Missing wallpaper"
    }

    private var isOfflineOrMissing: Bool {
        guard let item else { return true }
        return item.availability != .available
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                rowIdentityContent
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                rowActionButtons
            }

            VStack(alignment: .leading, spacing: 10) {
                rowIdentityContent
                rowActionButtons
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isDropTargeted || isHovered ? WallspaceTheme.color(hex: 0x242833) : WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(rowBorderColor, lineWidth: isDropTargeted ? 1.5 : 1)
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .onDrag {
            NSItemProvider(object: wallpaperID.uuidString as NSString)
        }
        .onDrop(
            of: [UTType.text],
            isTargeted: Binding(
                get: { isDropTargeted },
                set: { isDropTargeted = $0 }
            )
        ) { providers in
            handleDrop(providers: providers)
        }
    }

    private var rowIdentityContent: some View {
        HStack(spacing: 12) {
            Text("\(index + 1)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(WallspaceTheme.textMuted)
                .frame(width: 24, alignment: .trailing)

            CachedWallpaperThumbnailView(
                item: item,
                viewModel: viewModel,
                maxDimension: 200,
                emptyPlaceholderSymbol: "exclamationmark.triangle",
                placeholderFont: .subheadline,
                fixedSize: CGSize(width: 72, height: 40)
            )
            .frame(width: 72, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                    .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(displayTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(item == nil ? WallspaceTheme.warningText : WallspaceTheme.textPrimary)
                        .lineLimit(1)

                    if isOfflineOrMissing {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .accessibilityHidden(true)
                            Text("Offline")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(WallspaceTheme.warningText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(WallspaceTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }

                Text(rowMetadataText)
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }

    private var rowActionButtons: some View {
        HStack(spacing: 6) {
            if let item, item.availability == .available {
                Button {
                    onPreview(item)
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Preview \(item.title)")
                .help("Preview")
            }

            Button(action: onMoveUp) {
                Image(systemName: "chevron.up")
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(index == 0)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Move \(displayTitle) up")
            .help("Move Up")

            Button(action: onMoveDown) {
                Image(systemName: "chevron.down")
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(index >= totalCount - 1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Move \(displayTitle) down")
            .help("Move Down")

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .foregroundStyle(WallspaceTheme.dangerText)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Remove \(displayTitle) from playlist")
            .help("Remove from Playlist")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var rowMetadataText: String {
        guard let item else {
            return "File no longer in local catalog"
        }
        let kindLabel = item.mediaKind == .video ? "Live" : "Static"
        return "\(item.category) | \(kindLabel) | \(WallspaceTheme.formatResolution(item.metadata))"
    }

    private var rowBorderColor: Color {
        if isDropTargeted {
            return WallspaceTheme.accentReadable
        }
        return isHovered ? WallspaceTheme.controlBorder : WallspaceTheme.subtleBorder
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.text.identifier)
        }) else {
            return false
        }

        provider.loadItem(forTypeIdentifier: UTType.text.identifier, options: nil) { droppedItem, _ in
            guard let sourceID = Self.extractDroppedUUID(from: droppedItem) else { return }
            Task { @MainActor in
                onDropReorder(sourceID)
            }
        }
        return true
    }

    private nonisolated static func extractDroppedUUID(from item: (any NSSecureCoding)?) -> UUID? {
        if let text = item as? String {
            return UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let nsText = item as? NSString {
            return UUID(uuidString: (nsText as String).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let data = item as? Data, let text = String(data: data, encoding: .utf8) {
            return UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}
