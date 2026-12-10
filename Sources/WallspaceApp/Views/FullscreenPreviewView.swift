import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import WallspaceCore
import WallspaceEngine

@MainActor
private final class FullscreenMediaToken {
    var currentKey: PreviewMediaTaskKey?
}

private struct PreviewMediaTaskKey: Equatable {
    let id: UUID
    let filePath: String
    let availability: WallpaperAvailability
    let mediaKind: WallpaperMediaKind
    let retryCount: Int
}

private struct TagChipFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let constrainedWidth = maxWidth.isFinite ? max(1, maxWidth) : CGFloat.infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let naturalSize = subview.sizeThatFits(.unspecified)
            let clampedWidth = constrainedWidth.isFinite ? min(naturalSize.width, constrainedWidth) : naturalSize.width
            let size = CGSize(width: clampedWidth, height: naturalSize.height)
            if currentX > 0, currentX + size.width > constrainedWidth {
                maxRowWidth = max(maxRowWidth, currentX - horizontalSpacing)
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        if currentX > 0 {
            maxRowWidth = max(maxRowWidth, currentX - horizontalSpacing)
        }
        let totalHeight = subviews.isEmpty ? 0 : currentY + rowHeight
        return CGSize(
            width: constrainedWidth.isFinite ? constrainedWidth : maxRowWidth,
            height: totalHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0
        let availableWidth = max(1, bounds.width)

        for subview in subviews {
            let naturalSize = subview.sizeThatFits(.unspecified)
            let clampedWidth = min(naturalSize.width, availableWidth)
            let size = CGSize(width: clampedWidth, height: naturalSize.height)
            if currentX > bounds.minX, currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct FullscreenPreviewView: View {
    let item: WallpaperItem
    let viewModel: AppViewModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isInspectorVisible = State(initialValue: false)
    private var _userPausedOverride = State<Bool?>(initialValue: nil)
    private var _isAudioMuted = State(initialValue: true)
    private var _previewVolume = State<Float>(initialValue: 0.8)
    private var _isShowingDeleteConfirmation = State(initialValue: false)
    private var _previewImage = State<NSImage?>(initialValue: nil)
    private var _loadedMediaKey = State<PreviewMediaTaskKey?>(initialValue: nil)
    private var _isLoadingMedia = State(initialValue: false)
    private var _mediaLoadError = State<String?>(initialValue: nil)
    private var _mediaRetryCount = State(initialValue: 0)
    private var _mediaRequestToken = State(initialValue: FullscreenMediaToken())

    private var _draftTitle: State<String>
    private var _draftCategory: State<String>
    private var _draftTagsText: State<String>
    private var _draftIsExclusive: State<Bool>
    private var _draftIsLockscreenExclusive: State<Bool>
    private var _newCategoryName = State(initialValue: "")
    private var _isSavingMetadata = State(initialValue: false)
    private var _isAddingCategory = State(initialValue: false)
    private var _loadedDraftItemID: State<UUID?>
    private var _lastSyncedItemSnapshot: State<WallpaperItem?>

    init(item: WallpaperItem, viewModel: AppViewModel) {
        self.item = item
        self.viewModel = viewModel
        self._draftTitle = State(initialValue: item.title)
        self._draftCategory = State(initialValue: item.category)
        self._draftTagsText = State(initialValue: item.tags.joined(separator: ", "))
        self._draftIsExclusive = State(initialValue: item.isExclusive)
        self._draftIsLockscreenExclusive = State(initialValue: item.isLockscreenExclusive)
        self._loadedDraftItemID = State(initialValue: item.id)
        self._lastSyncedItemSnapshot = State(initialValue: item)
    }

    private var isInspectorVisible: Bool {
        get { _isInspectorVisible.wrappedValue }
        nonmutating set { _isInspectorVisible.wrappedValue = newValue }
    }

    private var userPausedOverride: Bool? {
        get { _userPausedOverride.wrappedValue }
        nonmutating set { _userPausedOverride.wrappedValue = newValue }
    }

    private var isAudioMuted: Bool {
        get { _isAudioMuted.wrappedValue }
        nonmutating set { _isAudioMuted.wrappedValue = newValue }
    }

    private var previewVolume: Float {
        get { _previewVolume.wrappedValue }
        nonmutating set { _previewVolume.wrappedValue = newValue }
    }

    private var isShowingDeleteConfirmation: Bool {
        get { _isShowingDeleteConfirmation.wrappedValue }
        nonmutating set { _isShowingDeleteConfirmation.wrappedValue = newValue }
    }

    private var previewImage: NSImage? {
        get { _previewImage.wrappedValue }
        nonmutating set { _previewImage.wrappedValue = newValue }
    }

    private var loadedMediaKey: PreviewMediaTaskKey? {
        get { _loadedMediaKey.wrappedValue }
        nonmutating set { _loadedMediaKey.wrappedValue = newValue }
    }

    private var isLoadingMedia: Bool {
        get { _isLoadingMedia.wrappedValue }
        nonmutating set { _isLoadingMedia.wrappedValue = newValue }
    }

    private var mediaLoadError: String? {
        get { _mediaLoadError.wrappedValue }
        nonmutating set { _mediaLoadError.wrappedValue = newValue }
    }

    private var mediaRetryCount: Int {
        get { _mediaRetryCount.wrappedValue }
        nonmutating set { _mediaRetryCount.wrappedValue = newValue }
    }

    private var mediaRequestToken: FullscreenMediaToken {
        _mediaRequestToken.wrappedValue
    }

    private var draftTitle: String {
        get { _draftTitle.wrappedValue }
        nonmutating set { _draftTitle.wrappedValue = newValue }
    }

    private var draftCategory: String {
        get { _draftCategory.wrappedValue }
        nonmutating set { _draftCategory.wrappedValue = newValue }
    }

    private var draftTagsText: String {
        get { _draftTagsText.wrappedValue }
        nonmutating set { _draftTagsText.wrappedValue = newValue }
    }

    private var draftIsExclusive: Bool {
        get { _draftIsExclusive.wrappedValue }
        nonmutating set { _draftIsExclusive.wrappedValue = newValue }
    }

    private var draftIsLockscreenExclusive: Bool {
        get { _draftIsLockscreenExclusive.wrappedValue }
        nonmutating set { _draftIsLockscreenExclusive.wrappedValue = newValue }
    }

    private var newCategoryName: String {
        get { _newCategoryName.wrappedValue }
        nonmutating set { _newCategoryName.wrappedValue = newValue }
    }

    private var isSavingMetadata: Bool {
        get { _isSavingMetadata.wrappedValue }
        nonmutating set { _isSavingMetadata.wrappedValue = newValue }
    }

    private var isAddingCategory: Bool {
        get { _isAddingCategory.wrappedValue }
        nonmutating set { _isAddingCategory.wrappedValue = newValue }
    }

    private var loadedDraftItemID: UUID? {
        get { _loadedDraftItemID.wrappedValue }
        nonmutating set { _loadedDraftItemID.wrappedValue = newValue }
    }

    private var lastSyncedItemSnapshot: WallpaperItem? {
        get { _lastSyncedItemSnapshot.wrappedValue }
        nonmutating set { _lastSyncedItemSnapshot.wrappedValue = newValue }
    }

    private var effectiveIsAudioMuted: Bool {
        loadedDraftItemID == item.id ? isAudioMuted : true
    }

    private var effectiveUserPausedOverride: Bool? {
        loadedDraftItemID == item.id ? userPausedOverride : nil
    }

    private var isPreviewPaused: Bool {
        effectiveUserPausedOverride ?? reduceMotion
    }

    private var shouldPlayLiveVideo: Bool {
        item.availability == .available
            && item.mediaKind == .video
            && !isPreviewPaused
            && !viewModel.isSearchOverlayPresented
    }

    private var itemFileURL: URL {
        URL(fileURLWithPath: item.filePath)
    }

    private var isActiveOnDesktop: Bool {
        viewModel.activeAssignments.values.contains(item.id)
    }

    private var isActiveOnLockScreen: Bool {
        viewModel.activeLockScreenWallpaperID == item.id
    }

    private var mediaTaskKey: PreviewMediaTaskKey {
        PreviewMediaTaskKey(
            id: item.id,
            filePath: item.filePath,
            availability: item.availability,
            mediaKind: item.mediaKind,
            retryCount: mediaRetryCount
        )
    }

    private var trimmedDraftTitle: String {
        draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedDraftCategory: String {
        let trimmed = draftCategory.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Custom" : trimmed
    }

    private var normalizedDraftTags: [String] {
        Self.parseTags(from: draftTagsText)
    }

    private var trimmedNewCategoryName: String {
        newCategoryName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var availableCategories: [String] {
        var seenLower = Set<String>()
        var result: [String] = []
        for raw in viewModel.allCategories + [draftCategory, item.category] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seenLower.insert(key).inserted {
                result.append(trimmed)
            }
        }
        if result.isEmpty {
            result.append("Custom")
        }
        return result.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var isDuplicateNewCategory: Bool {
        guard !trimmedNewCategoryName.isEmpty else { return false }
        return availableCategories.contains {
            $0.caseInsensitiveCompare(trimmedNewCategoryName) == .orderedSame
        }
    }

    private var hasUnsavedMetadataChanges: Bool {
        trimmedDraftTitle != item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            || trimmedDraftCategory != item.category.trimmingCharacters(in: .whitespacesAndNewlines)
            || normalizedDraftTags != item.tags
            || draftIsExclusive != item.isExclusive
            || draftIsLockscreenExclusive != item.isLockscreenExclusive
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    previewStage
                    bottomHUDBar
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isInspectorVisible {
                    Rectangle()
                        .fill(WallspaceTheme.subtleBorder)
                        .frame(width: 1)

                    metadataInspector
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WallspaceTheme.canvas)
        .onAppear {
            if loadedDraftItemID != item.id {
                handleItemTransition(to: item)
            }
        }
        .onChange(of: item) { _, updatedItem in
            handleItemUpdate(updatedItem)
        }
        .onExitCommand {
            if !isShowingDeleteConfirmation {
                viewModel.closeFullscreen()
            }
        }
        .task(id: mediaTaskKey) {
            await loadPreviewMedia(for: mediaTaskKey)
        }
        .alert(
            deleteAlertTitle,
            isPresented: Binding(
                get: { isShowingDeleteConfirmation },
                set: { isShowingDeleteConfirmation = $0 }
            )
        ) {
            Button(deleteConfirmButtonTitle, role: .destructive) {
                Task {
                    await viewModel.deleteWallpaper(item)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteAlertMessage)
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                viewModel.closeFullscreen()
            } label: {
                Label("Close", systemImage: "xmark")
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .keyboardShortcut(.cancelAction)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Close Fullscreen Preview")
            .help("Close (Escape)")

            HStack(spacing: 8) {
                Text(item.title)
                    .font(.headline)
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .lineLimit(1)

                statusBadge(
                    title: sourceKindLabel,
                    systemImage: nil,
                    foreground: WallspaceTheme.textSecondary
                )

                if isActiveOnDesktop {
                    statusBadge(
                        title: "Active",
                        systemImage: "checkmark.circle.fill",
                        foreground: WallspaceTheme.successText
                    )
                } else if isActiveOnLockScreen {
                    statusBadge(
                        title: "Lock Screen Active",
                        systemImage: "checkmark.circle.fill",
                        foreground: WallspaceTheme.successText
                    )
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            InspectorToggleButton(isOpen: isInspectorVisible) {
                isInspectorVisible.toggle()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(WallspaceTheme.surface)
    }

    private var previewStage: some View {
        ZStack(alignment: .topLeading) {
            WallspaceTheme.canvas

            if item.availability == .offlineMissing {
                offlineStateView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if item.mediaKind == .video {
                videoPreviewStage
            } else {
                imagePreviewStage
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    @ViewBuilder
    private var videoPreviewStage: some View {
        ZStack(alignment: .topLeading) {
            if let previewImage, loadedMediaKey == mediaTaskKey {
                Image(nsImage: previewImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isLoadingMedia || loadedMediaKey != mediaTaskKey {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(WallspaceTheme.accentReadable)

                    Text("Loading video preview...")
                        .font(.subheadline)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "film")
                        .font(.largeTitle)
                        .foregroundStyle(WallspaceTheme.textMuted)
                        .accessibilityHidden(true)

                    Text("Preview frame unavailable")
                        .font(.subheadline)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Unmounting HoverVideoPreviewView on pause triggers dismantleNSView and releases AVPlayer decoders immediately.
            if shouldPlayLiveVideo {
                HoverVideoPreviewView(
                    url: itemFileURL,
                    isPlaying: true,
                    playbackRate: viewModel.playbackSpeed.rate,
                    isMuted: effectiveIsAudioMuted,
                    volume: effectiveIsAudioMuted ? 0.0 : previewVolume,
                    videoGravity: .resizeAspect
                )
                .id(item.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if isPreviewPaused {
                statusBadge(
                    title: (reduceMotion && effectiveUserPausedOverride == nil)
                        ? "Paused (Reduced Motion)"
                        : "Preview Paused",
                    systemImage: "pause.fill",
                    foreground: WallspaceTheme.textPrimary
                )
                .padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var imagePreviewStage: some View {
        if let previewImage, loadedMediaKey == mediaTaskKey {
            Image(nsImage: previewImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(12)
        } else if isLoadingMedia || loadedMediaKey != mediaTaskKey {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                    .tint(WallspaceTheme.accentReadable)

                Text("Loading full-resolution image...")
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(WallspaceTheme.warningText)
                    .accessibilityHidden(true)

                Text("Unable to display image")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                Text(mediaLoadError ?? "The image file at \(item.filePath) could not be decoded.")
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)

                HStack(spacing: 10) {
                    Button {
                        mediaRetryCount += 1
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryActionButtonStyle())

                    Button {
                        revealParentFolder()
                    } label: {
                        Label("Reveal Parent Folder", systemImage: "folder")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }
            }
            .padding(24)
            .frame(maxWidth: 520)
            .background(WallspaceTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                    .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var offlineStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(WallspaceTheme.warningText)
                .accessibilityHidden(true)

            Text("Wallpaper file is offline")
                .font(.title3.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text("The source file is currently unavailable at \(item.filePath).")
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 500)

            if item.sourceKind == .watchedFolder {
                Text("Restore the file or reconnect its volume, then rescan watched folders in Custom Studio.")
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            HStack(spacing: 10) {
                Button {
                    revealParentFolder()
                } label: {
                    Label("Reveal Parent Folder", systemImage: "folder")
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .accessibilityLabel("Reveal parent folder in Finder")

                Button {
                    isShowingDeleteConfirmation = true
                } label: {
                    Label(deleteConfirmButtonTitle, systemImage: "trash")
                        .foregroundStyle(WallspaceTheme.dangerText)
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .accessibilityLabel(deleteConfirmButtonTitle)
            }
        }
        .padding(24)
        .frame(maxWidth: 540)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
        .padding(20)
    }

    private var bottomHUDBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 16) {
                    hudInfoBlock
                        .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)
                    hudSingleRowControls
                }

                VStack(alignment: .leading, spacing: 12) {
                    hudInfoBlock
                    hudSingleRowControls
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 10) {
                    hudInfoBlock
                    hudSplitRowControls
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 10) {
                    hudInfoBlock
                    hudCompactStackedControls
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(WallspaceTheme.surface)
        }
    }

    private var hudInfoBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(item.title)
                    .font(.title3.bold())
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .lineLimit(1)

                statusBadge(
                    title: item.mediaKind == .video ? "Live" : "Static",
                    systemImage: item.mediaKind == .video ? "play.fill" : "photo",
                    foreground: WallspaceTheme.textPrimary
                )

                if item.metadata.is4K {
                    statusBadge(
                        title: "4K",
                        systemImage: nil,
                        foreground: WallspaceTheme.accentReadable
                    )
                }

                statusBadge(
                    title: sourceKindLabel,
                    systemImage: nil,
                    foreground: WallspaceTheme.textSecondary
                )

                if item.availability == .offlineMissing {
                    statusBadge(
                        title: "Offline",
                        systemImage: "exclamationmark.triangle.fill",
                        foreground: WallspaceTheme.warningText
                    )
                }
            }

            Text(technicalSummaryLine)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .lineLimit(2)
        }
    }

    private var hudSingleRowControls: some View {
        HStack(alignment: .center, spacing: 8) {
            applyTargetAndButton
            videoPlaybackControls
            utilityActionButtons
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var hudSplitRowControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            applyTargetAndButton
            HStack(alignment: .center, spacing: 8) {
                videoPlaybackControls
                utilityActionButtons
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var hudCompactStackedControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            applyTargetAndButton
            if item.mediaKind == .video {
                HStack(alignment: .center, spacing: 8) {
                    videoPlaybackControls
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            utilityActionButtons
        }
    }

    private var applyTargetAndButton: some View {
        HStack(spacing: 8) {
            ApplyTargetPicker(
                selection: Binding(
                    get: { viewModel.selectedApplyTarget },
                    set: { viewModel.selectedApplyTarget = $0 }
                ),
                displays: viewModel.displays
            )

            Button {
                Task {
                    await viewModel.apply(item)
                }
            } label: {
                Label("Apply", systemImage: "display")
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .disabled(item.availability != .available)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Apply \(item.title)")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var videoPlaybackControls: some View {
        if item.mediaKind == .video {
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
                HStack(spacing: 5) {
                    Image(systemName: "speedometer")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.accentReadable)
                        .accessibilityHidden(true)

                    Text(viewModel.playbackSpeed.label)
                        .font(.subheadline.monospacedDigit().weight(.medium))
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .lineLimit(1)

                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textSecondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 10)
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
            .accessibilityLabel("Playback speed: \(viewModel.playbackSpeed.label)")
            .help("Playback Speed")
            .pointingHandCursor()

            Button {
                userPausedOverride = !isPreviewPaused
            } label: {
                Image(systemName: isPreviewPaused ? "play.fill" : "pause.fill")
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(item.availability != .available)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(isPreviewPaused ? "Play Preview" : "Pause Preview")
            .help(isPreviewPaused ? "Play Preview" : "Pause Preview")

            Button {
                isAudioMuted = !effectiveIsAudioMuted
            } label: {
                Image(systemName: effectiveIsAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .foregroundStyle(effectiveIsAudioMuted ? WallspaceTheme.textSecondary : WallspaceTheme.accentReadable)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(item.availability != .available)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(effectiveIsAudioMuted ? "Unmute Preview Audio" : "Mute Preview Audio")
            .help("Preview audio only. Desktop wallpapers always stay muted.")

            if !effectiveIsAudioMuted && item.availability == .available {
                Slider(
                    value: Binding(
                        get: { Double(previewVolume) },
                        set: { previewVolume = Float($0) }
                    ),
                    in: 0...1
                )
                .frame(width: 84)
                .tint(WallspaceTheme.accentReadable)
                .accessibilityLabel("Preview Audio Volume")
                .help("Preview Audio Volume (Desktop wallpapers always stay muted)")
                .pointingHandCursor()
            }
        }
    }

    private var isAssignedToAnyScheduleSlot: Bool {
        viewModel.dayNightConfig.dayWallpaperID == item.id
            || viewModel.dayNightConfig.nightWallpaperID == item.id
            || viewModel.lightDarkConfig.lightWallpaperID == item.id
            || viewModel.lightDarkConfig.darkWallpaperID == item.id
    }

    private var utilityActionButtons: some View {
        HStack(spacing: 8) {
            AddToPlaylistPopover(item: item, viewModel: viewModel, iconOnly: true)
                .disabled(item.availability != .available)

            Menu {
                Button {
                    Task {
                        await viewModel.assignWallpaperToDayNight(item, phase: .day)
                    }
                } label: {
                    scheduleMenuOptionLabel(
                        title: "Set as Day Wallpaper",
                        isAssigned: viewModel.dayNightConfig.dayWallpaperID == item.id
                    )
                }

                Button {
                    Task {
                        await viewModel.assignWallpaperToDayNight(item, phase: .night)
                    }
                } label: {
                    scheduleMenuOptionLabel(
                        title: "Set as Night Wallpaper",
                        isAssigned: viewModel.dayNightConfig.nightWallpaperID == item.id
                    )
                }

                Divider()

                Button {
                    Task {
                        await viewModel.assignWallpaperToLightDark(item, mode: .light)
                    }
                } label: {
                    scheduleMenuOptionLabel(
                        title: "Set as Light Mode Wallpaper",
                        isAssigned: viewModel.lightDarkConfig.lightWallpaperID == item.id
                    )
                }

                Button {
                    Task {
                        await viewModel.assignWallpaperToLightDark(item, mode: .dark)
                    }
                } label: {
                    scheduleMenuOptionLabel(
                        title: "Set as Dark Mode Wallpaper",
                        isAssigned: viewModel.lightDarkConfig.darkWallpaperID == item.id
                    )
                }
            } label: {
                Image(systemName: "calendar.badge.clock")
                    .foregroundStyle(
                        item.availability != .available
                            ? WallspaceTheme.textMuted
                            : (isAssignedToAnyScheduleSlot ? WallspaceTheme.accentReadable : WallspaceTheme.textSecondary)
                    )
                    .frame(width: 14, height: 14)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(item.availability == .available ? WallspaceTheme.surfaceElevated : WallspaceTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                            .strokeBorder(
                                item.availability == .available ? WallspaceTheme.controlBorder : WallspaceTheme.subtleBorder,
                                lineWidth: 1
                            )
                    }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(item.availability != .available)
            .accessibilityLabel("Assign to Schedule")
            .help("Assign to Schedule")
            .pointingHandCursor()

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
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(item.isLiked ? "Remove from Favorites" : "Add to Favorites")
            .help(item.isLiked ? "Remove from Favorites" : "Add to Favorites")

            Button {
                revealInFinder()
            } label: {
                Image(systemName: "folder")
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(item.availability != .available)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Reveal in Finder")
            .help("Reveal in Finder")

            Button {
                isShowingDeleteConfirmation = true
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(WallspaceTheme.dangerText)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Delete Wallpaper")
            .help("Delete Wallpaper")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func scheduleMenuOptionLabel(title: String, isAssigned: Bool) -> some View {
        if isAssigned {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private var metadataInspector: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 8) {
                    Text("Metadata Inspector")
                        .font(.headline)
                        .foregroundStyle(WallspaceTheme.textPrimary)

                    Spacer(minLength: 4)

                    if hasUnsavedMetadataChanges {
                        statusBadge(
                            title: "Unsaved",
                            systemImage: nil,
                            foreground: WallspaceTheme.warningText
                        )
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Title")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textSecondary)

                    TextField(
                        "",
                        text: Binding(
                            get: { draftTitle },
                            set: { draftTitle = $0 }
                        ),
                        prompt: Text("Enter wallpaper title")
                            .foregroundStyle(WallspaceTheme.textMuted)
                    )
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(WallspaceTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                            .strokeBorder(
                                trimmedDraftTitle.isEmpty ? WallspaceTheme.warningText : WallspaceTheme.controlBorder,
                                lineWidth: 1
                            )
                    }
                    .accessibilityLabel("Title")

                    if trimmedDraftTitle.isEmpty {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .accessibilityHidden(true)
                            Text("Title cannot be empty.")
                                .font(.caption)
                        }
                        .foregroundStyle(WallspaceTheme.warningText)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Category")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textSecondary)

                    Menu {
                        ForEach(availableCategories, id: \.self) { category in
                            Button {
                                draftCategory = category
                            } label: {
                                if trimmedDraftCategory.caseInsensitiveCompare(category) == .orderedSame {
                                    Label("\(category) (Selected)", systemImage: "checkmark")
                                } else {
                                    Text(category)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(trimmedDraftCategory)
                                .font(.subheadline)
                                .foregroundStyle(WallspaceTheme.textPrimary)
                                .lineLimit(1)

                            Spacer(minLength: 8)

                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(WallspaceTheme.textSecondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(WallspaceTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                                .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .accessibilityLabel("Category: \(trimmedDraftCategory)")
                    .pointingHandCursor()
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("New Category")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textSecondary)

                    HStack(spacing: 8) {
                        TextField(
                            "",
                            text: Binding(
                                get: { newCategoryName },
                                set: { newCategoryName = $0 }
                            ),
                            prompt: Text("Category name")
                                .foregroundStyle(WallspaceTheme.textMuted)
                        )
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(WallspaceTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                                .strokeBorder(
                                    isDuplicateNewCategory ? WallspaceTheme.warningText : WallspaceTheme.controlBorder,
                                    lineWidth: 1
                                )
                        }
                        .onSubmit {
                            Task {
                                await addNewCategory()
                            }
                        }
                        .accessibilityLabel("New Category")

                        Button {
                            Task {
                                await addNewCategory()
                            }
                        } label: {
                            Text(isAddingCategory ? "Adding..." : "Add")
                        }
                        .buttonStyle(SecondaryActionButtonStyle())
                        .disabled(trimmedNewCategoryName.isEmpty || isDuplicateNewCategory || isAddingCategory)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    if isDuplicateNewCategory {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .accessibilityHidden(true)
                            Text("Category \"\(trimmedNewCategoryName)\" already exists.")
                                .font(.caption)
                        }
                        .foregroundStyle(WallspaceTheme.warningText)
                    } else if !newCategoryName.isEmpty && trimmedNewCategoryName.isEmpty {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .accessibilityHidden(true)
                            Text("Category name cannot be empty.")
                                .font(.caption)
                        }
                        .foregroundStyle(WallspaceTheme.warningText)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Tags (comma-separated)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textSecondary)

                    TextField(
                        "",
                        text: Binding(
                            get: { draftTagsText },
                            set: { draftTagsText = $0 }
                        ),
                        prompt: Text("calm, minimal, night")
                            .foregroundStyle(WallspaceTheme.textMuted)
                    )
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(WallspaceTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                            .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
                    }
                    .accessibilityLabel("Tags (comma-separated)")

                    if !normalizedDraftTags.isEmpty {
                        TagChipFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                            ForEach(normalizedDraftTags, id: \.self) { tag in
                                Text(tag)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(WallspaceTheme.textSecondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(WallspaceTheme.surfaceElevated)
                                    .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                                            .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
                                    }
                            }
                        }
                        .padding(.top, 2)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Toggle(
                        "Exclusive",
                        isOn: Binding(
                            get: { draftIsExclusive },
                            set: { draftIsExclusive = $0 }
                        )
                    )
                    .toggleStyle(.switch)
                    .tint(WallspaceTheme.accent)
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .pointingHandCursor()

                    Toggle(
                        "Lock Screen Exclusive",
                        isOn: Binding(
                            get: { draftIsLockscreenExclusive },
                            set: { draftIsLockscreenExclusive = $0 }
                        )
                    )
                    .toggleStyle(.switch)
                    .tint(WallspaceTheme.accent)
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .pointingHandCursor()
                }

                HStack(spacing: 8) {
                    Button {
                        Task {
                            await saveMetadataChanges()
                        }
                    } label: {
                        Text(isSavingMetadata ? "Saving..." : "Save Changes")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryActionButtonStyle())
                    .disabled(
                        trimmedDraftTitle.isEmpty
                            || trimmedDraftCategory.isEmpty
                            || !hasUnsavedMetadataChanges
                            || isSavingMetadata
                    )

                    if hasUnsavedMetadataChanges {
                        Button("Revert") {
                            syncDraftFromItem(item)
                        }
                        .buttonStyle(SecondaryActionButtonStyle())
                        .disabled(isSavingMetadata)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }

                Rectangle()
                    .fill(WallspaceTheme.subtleBorder)
                    .frame(height: 1)

                technicalDetailsSection
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 320)
        .frame(maxHeight: .infinity)
        .background(WallspaceTheme.surface)
    }

    private var technicalDetailsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Technical Details")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            detailRow(label: "Path", value: item.filePath, isSelectable: true)
            detailRow(label: "Source", value: sourceKindLabel)
            detailRow(label: "Media Type", value: item.mediaKind == .video ? "Live Video" : "Static Image")
            detailRow(label: "Resolution", value: WallspaceTheme.formatResolution(item.metadata))
            detailRow(label: "Codec", value: codecDisplayValue)
            detailRow(label: "Frame Rate", value: frameRateDisplayValue)
            detailRow(label: "Duration", value: durationDisplayValue)
            detailRow(label: "File Size", value: fileSizeDisplayValue)
            detailRow(label: "Local Applies", value: "\(item.applyCount)")
            detailRow(label: "Local Likes", value: "\(item.likesCount)")
        }
    }

    private func detailRow(label: String, value: String, isSelectable: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textMuted)

            if isSelectable {
                Text(value)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(value)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func statusBadge(title: String, systemImage: String?, foreground: Color) -> some View {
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
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var sourceKindLabel: String {
        switch item.sourceKind {
        case .starter: "Starter"
        case .copiedImport: "Imported"
        case .watchedFolder: "Watched Folder"
        }
    }

    private var technicalSummaryLine: String {
        var parts: [String] = []
        let resolution = WallspaceTheme.formatResolution(item.metadata)
        if resolution != "Unknown" {
            parts.append(resolution)
        }
        if let fps = item.metadata.fps, fps > 0 {
            parts.append(Self.formatFPS(fps))
        }
        if item.mediaKind == .video,
           let duration = item.metadata.durationSeconds,
           duration > 0 {
            parts.append(WallspaceTheme.formatDuration(duration))
        }
        if item.metadata.fileSizeBytes > 0 {
            parts.append(WallspaceTheme.formatFileSize(item.metadata.fileSizeBytes))
        }
        if parts.isEmpty {
            return sourceKindLabel
        }
        return parts.joined(separator: " | ")
    }

    private var codecDisplayValue: String {
        if let codec = item.metadata.codec?.trimmingCharacters(in: .whitespacesAndNewlines), !codec.isEmpty {
            return codec
        }
        return "Unavailable"
    }

    private var frameRateDisplayValue: String {
        if let fps = item.metadata.fps, fps > 0 {
            return Self.formatFPS(fps)
        }
        return item.mediaKind == .video ? "Unavailable" : "Not applicable"
    }

    private var durationDisplayValue: String {
        if item.mediaKind == .video,
           let duration = item.metadata.durationSeconds,
           duration > 0 {
            return WallspaceTheme.formatDuration(duration)
        }
        return item.mediaKind == .video ? "Unavailable" : "Not applicable"
    }

    private var fileSizeDisplayValue: String {
        item.metadata.fileSizeBytes > 0
            ? WallspaceTheme.formatFileSize(item.metadata.fileSizeBytes)
            : "Unavailable"
    }

    private var deleteAlertTitle: String {
        switch item.sourceKind {
        case .watchedFolder: "Remove from Catalog?"
        case .copiedImport: "Delete Imported Copy?"
        case .starter: "Remove Starter Wallpaper?"
        }
    }

    private var deleteConfirmButtonTitle: String {
        switch item.sourceKind {
        case .watchedFolder: "Remove from Catalog"
        case .copiedImport: "Delete Copy"
        case .starter: "Remove Starter"
        }
    }

    private var deleteAlertMessage: String {
        switch item.sourceKind {
        case .watchedFolder:
            return "This hides \"\(item.title)\" from WallspaceLocal. Your original file on disk will not be deleted."
        case .copiedImport:
            return "This removes \"\(item.title)\" and deletes WallspaceLocal's internal copy. Your original source file elsewhere on disk is not touched."
        case .starter:
            return "This removes the starter wallpaper \"\(item.title)\" from your library."
        }
    }

    private func handleItemTransition(to newItem: WallpaperItem) {
        syncDraftFromItem(newItem)
        isAudioMuted = true
        previewVolume = 0.8
        userPausedOverride = nil
        newCategoryName = ""
        mediaRetryCount = 0
        isShowingDeleteConfirmation = false
    }

    private func handleItemUpdate(_ updatedItem: WallpaperItem) {
        if loadedDraftItemID != updatedItem.id {
            handleItemTransition(to: updatedItem)
            return
        }

        if let snapshot = lastSyncedItemSnapshot,
           snapshot.title != updatedItem.title
            || snapshot.category != updatedItem.category
            || snapshot.tags != updatedItem.tags
            || snapshot.isExclusive != updatedItem.isExclusive
            || snapshot.isLockscreenExclusive != updatedItem.isLockscreenExclusive {
            syncDraftFromItem(updatedItem)
        } else {
            lastSyncedItemSnapshot = updatedItem
        }
    }

    private func syncDraftFromItem(_ targetItem: WallpaperItem) {
        draftTitle = targetItem.title
        draftCategory = targetItem.category
        draftTagsText = targetItem.tags.joined(separator: ", ")
        draftIsExclusive = targetItem.isExclusive
        draftIsLockscreenExclusive = targetItem.isLockscreenExclusive
        loadedDraftItemID = targetItem.id
        lastSyncedItemSnapshot = targetItem
    }

    private func saveMetadataChanges() async {
        guard !isSavingMetadata, !trimmedDraftTitle.isEmpty, !trimmedDraftCategory.isEmpty else {
            return
        }
        isSavingMetadata = true
        defer { isSavingMetadata = false }

        let targetItemID = item.id
        let didSave = await viewModel.updateMetadata(
            for: targetItemID,
            title: trimmedDraftTitle,
            category: trimmedDraftCategory,
            tags: normalizedDraftTags,
            isExclusive: draftIsExclusive,
            isLockscreenExclusive: draftIsLockscreenExclusive
        )
        if didSave,
           loadedDraftItemID == targetItemID,
           let latestItem = viewModel.items.first(where: { $0.id == targetItemID }) {
            syncDraftFromItem(latestItem)
        }
    }

    private func addNewCategory() async {
        let candidate = trimmedNewCategoryName
        guard !isAddingCategory, !candidate.isEmpty, !isDuplicateNewCategory else {
            return
        }
        isAddingCategory = true
        defer { isAddingCategory = false }

        let targetItemID = item.id
        let added = await viewModel.addCustomCategory(candidate)
        if added, loadedDraftItemID == targetItemID {
            draftCategory = candidate
            newCategoryName = ""
        }
    }

    private func revealInFinder() {
        guard item.availability == .available else { return }
        NSWorkspace.shared.activateFileViewerSelecting([itemFileURL])
    }

    private func revealParentFolder() {
        let fileManager = FileManager.default
        var candidate = itemFileURL.deletingLastPathComponent()
        while candidate.path != "/" {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue {
                NSWorkspace.shared.open(candidate)
                return
            }
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path {
                break
            }
            candidate = parent
        }
    }

    private func loadPreviewMedia(for key: PreviewMediaTaskKey) async {
        mediaRequestToken.currentKey = key
        if loadedMediaKey != key {
            previewImage = nil
            mediaLoadError = nil
        }

        guard key.availability == .available else {
            isLoadingMedia = false
            previewImage = nil
            mediaLoadError = nil
            loadedMediaKey = key
            return
        }

        isLoadingMedia = true
        mediaLoadError = nil

        let sourceURL: URL?
        switch key.mediaKind {
        case .image:
            sourceURL = URL(fileURLWithPath: key.filePath)
        case .video:
            sourceURL = await viewModel.thumbnailURL(for: item, maxDimension: 1600)
        }

        guard !Task.isCancelled,
              mediaRequestToken.currentKey == key,
              mediaTaskKey == key else {
            return
        }

        guard let targetURL = sourceURL else {
            isLoadingMedia = false
            previewImage = nil
            mediaLoadError = key.mediaKind == .image
                ? "The image file at \(key.filePath) could not be read."
                : nil
            loadedMediaKey = key
            return
        }

        let decodedCGImage = await Task.detached(priority: .userInitiated) {
            Self.decodeCGImage(at: targetURL)
        }.value

        guard !Task.isCancelled,
              mediaRequestToken.currentKey == key,
              mediaTaskKey == key else {
            return
        }

        isLoadingMedia = false
        if let decodedCGImage {
            previewImage = NSImage(
                cgImage: decodedCGImage,
                size: NSSize(width: decodedCGImage.width, height: decodedCGImage.height)
            )
            mediaLoadError = nil
        } else {
            previewImage = nil
            mediaLoadError = key.mediaKind == .image
                ? "The image file at \(key.filePath) could not be decoded."
                : nil
        }
        loadedMediaKey = key
    }

    private nonisolated static func decodeCGImage(at url: URL) -> CGImage? {
        let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let source = CGImageSourceCreateWithURL(resolvedURL as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if orientation != 1,
           let rawWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let rawHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           max(rawWidth, rawHeight) > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(rawWidth, rawHeight)
            ]
            if let oriented = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return oriented
            }
        }

        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    private nonisolated static func parseTags(from raw: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for piece in raw.split(separator: ",", omittingEmptySubsequences: false) {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private nonisolated static func formatFPS(_ fps: Double) -> String {
        if fps.rounded() == fps {
            return "\(Int(fps)) fps"
        }
        return String(format: "%.1f fps", fps)
    }
}

private struct InspectorToggleButton: View {
    let isOpen: Bool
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
                Image(systemName: "sidebar.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isOpen ? WallspaceTheme.accentReadable : WallspaceTheme.textSecondary)
                    .accessibilityHidden(true)

                Text("Inspector")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isOpen ? 1.5 : 1)
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovering in
            isHovered = hovering
        }
        .pointingHandCursor()
        .accessibilityLabel(isOpen ? "Hide Metadata Inspector" : "Show Metadata Inspector")
        .accessibilityAddTraits(isOpen ? [.isSelected] : [])
        .help(isOpen ? "Hide Metadata Inspector" : "Show Metadata Inspector")
    }

    private var backgroundColor: Color {
        if isHovered {
            return WallspaceTheme.color(hex: 0x262A35)
        }
        return WallspaceTheme.surfaceElevated
    }

    private var borderColor: Color {
        if isOpen {
            return WallspaceTheme.accentReadable
        }
        return isHovered ? WallspaceTheme.textSecondary : WallspaceTheme.controlBorder
    }
}
