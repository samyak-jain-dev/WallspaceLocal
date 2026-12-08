import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WallspaceCore

enum CustomStudioSection: String, CaseIterable, Identifiable, Sendable {
    case myImports
    case favorites
    case recents
    case watchedFolders

    var id: String { rawValue }

    var title: String {
        switch self {
        case .myImports: "My Imports"
        case .favorites: "Favorites"
        case .recents: "Recents"
        case .watchedFolders: "Watched Folders"
        }
    }

    var systemImage: String {
        switch self {
        case .myImports: "square.and.arrow.down"
        case .favorites: "heart"
        case .recents: "clock"
        case .watchedFolders: "folder"
        }
    }
}

struct DropURLBatchResult: Sendable {
    let urls: [URL]
    let unreadableCount: Int
}

final class DropURLBatch: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [URL?]
    private var recorded: [Bool]
    private var remaining: Int
    private var continuation: CheckedContinuation<DropURLBatchResult, Never>?
    private var completedResult: DropURLBatchResult?

    init(count: Int) {
        self.slots = Array(repeating: nil, count: count)
        self.recorded = Array(repeating: false, count: count)
        self.remaining = count
    }

    func record(_ url: URL?, at index: Int) {
        lock.lock()
        guard index >= 0 && index < slots.count, !recorded[index] else {
            lock.unlock()
            return
        }
        recorded[index] = true
        slots[index] = url
        remaining -= 1
        if remaining <= 0 {
            let urls = slots.compactMap { $0 }
            let unreadableCount = slots.count - urls.count
            let result = DropURLBatchResult(urls: urls, unreadableCount: unreadableCount)
            if let continuation {
                self.continuation = nil
                lock.unlock()
                continuation.resume(returning: result)
                return
            } else {
                self.completedResult = result
            }
        }
        lock.unlock()
    }

    func waitForResult() async -> DropURLBatchResult {
        if slots.isEmpty {
            return DropURLBatchResult(urls: [], unreadableCount: 0)
        }
        return await withCheckedContinuation { continuation in
            lock.lock()
            if let completedResult {
                self.completedResult = nil
                lock.unlock()
                continuation.resume(returning: completedResult)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }
}

struct CustomView: View {
    let viewModel: AppViewModel

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _selectedSection = State(initialValue: CustomStudioSection.myImports)
    private var _isDropTargeted = State(initialValue: false)
    private var _activeDropImportCount = State(initialValue: 0)
    private var _isRescanningFolders = State(initialValue: false)

    private var selectedSection: CustomStudioSection {
        get { _selectedSection.wrappedValue }
        nonmutating set { _selectedSection.wrappedValue = newValue }
    }

    private var isDropTargeted: Bool {
        get { _isDropTargeted.wrappedValue }
        nonmutating set { _isDropTargeted.wrappedValue = newValue }
    }

    private var activeDropImportCount: Int {
        get { _activeDropImportCount.wrappedValue }
        nonmutating set { _activeDropImportCount.wrappedValue = newValue }
    }

    private var isImportingDrop: Bool {
        activeDropImportCount > 0
    }

    private var isRescanningFolders: Bool {
        get { _isRescanningFolders.wrappedValue }
        nonmutating set { _isRescanningFolders.wrappedValue = newValue }
    }

    private let gridColumns = [
        GridItem(.adaptive(minimum: 250, maximum: 340), spacing: WallspaceTheme.cardSpacing)
    ]

    private var offlineCustomItems: [WallpaperItem] {
        viewModel.items.filter { $0.sourceKind != .starter && $0.availability == .offlineMissing }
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
    }

    private var loadedContentView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: WallspaceTheme.sectionSpacing) {
                headerBar
                subNavigationBar

                switch selectedSection {
                case .myImports:
                    myImportsSection
                case .favorites:
                    favoritesSection
                case .recents:
                    recentsSection
                case .watchedFolders:
                    watchedFoldersSection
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
                headerQuickActions
            }

            VStack(alignment: .leading, spacing: 12) {
                headerTitles
                headerQuickActions
            }
        }
    }

    private var headerTitles: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Custom Studio")
                .font(.title2.bold())
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text("Manage imported wallpapers, favorites, recent applies, and watched folders.")
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .lineLimit(2)
        }
    }

    private var headerQuickActions: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    await presentImportFilesPanel()
                }
            } label: {
                Label("Import Files", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .disabled(viewModel.loadingState != .ready)
            .fixedSize(horizontal: true, vertical: false)

            Button {
                Task {
                    await presentAddWatchedFolderPanel()
                }
            } label: {
                Label("Add Watched Folder", systemImage: "folder.badge.plus")
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(viewModel.loadingState != .ready)
            .fixedSize(horizontal: true, vertical: false)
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
            ForEach(CustomStudioSection.allCases) { section in
                CustomSectionTabButton(
                    section: section,
                    count: itemCount(for: section),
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

    private var myImportsSection: some View {
        let importedItems = viewModel.customImportedItems

        return VStack(alignment: .leading, spacing: WallspaceTheme.sectionSpacing) {
            dropImportZone

            if importedItems.isEmpty {
                emptySubTabView(
                    systemImage: "photo.on.rectangle",
                    title: "No imported wallpapers yet",
                    message: "No imported wallpapers yet. Drop videos or images here, or click Import Files.",
                    buttonTitle: "Import Files",
                    buttonSymbol: "square.and.arrow.down",
                    action: {
                        Task {
                            await presentImportFilesPanel()
                        }
                    }
                )
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    sectionHeader(
                        title: "Imported and Watched Wallpapers",
                        countLabel: resultCountLabel(importedItems.count)
                    )

                    LazyVGrid(columns: gridColumns, spacing: WallspaceTheme.cardSpacing) {
                        ForEach(importedItems) { item in
                            WallpaperCardView(item: item, viewModel: viewModel)
                        }
                    }
                }
            }

            if !offlineCustomItems.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("Offline Watched Wallpapers")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(WallspaceTheme.textPrimary)

                        Text("\(offlineCustomItems.count) offline")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(WallspaceTheme.warningText)
                    }

                    LazyVGrid(columns: gridColumns, spacing: WallspaceTheme.cardSpacing) {
                        ForEach(offlineCustomItems) { item in
                            WallpaperCardView(item: item, viewModel: viewModel)
                        }
                    }
                }
            }
        }
    }

    private var dropImportZone: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                dropZonePrompt
                Spacer(minLength: 12)
                dropZoneActions
            }

            VStack(alignment: .leading, spacing: 14) {
                dropZonePrompt
                dropZoneActions
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isDropTargeted ? WallspaceTheme.surfaceElevated : WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? WallspaceTheme.accentReadable : WallspaceTheme.controlBorder,
                    style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.5, dash: isDropTargeted ? [] : [7, 5])
                )
        }
        .onDrop(
            of: [UTType.fileURL],
            isTargeted: Binding(
                get: { isDropTargeted },
                set: { isDropTargeted = $0 }
            )
        ) { providers in
            handleDrop(providers: providers)
        }
    }

    private var dropZonePrompt: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: isDropTargeted ? "arrow.down.doc.fill" : "tray.and.arrow.down")
                .font(.title2)
                .foregroundStyle(isDropTargeted ? WallspaceTheme.accentReadable : WallspaceTheme.textSecondary)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(isDropTargeted ? "Release to import wallpapers" : "Drop videos or images to import")
                    .font(.headline)
                    .foregroundStyle(WallspaceTheme.textPrimary)

                Text("Supported formats: MP4, MOV, M4V, PNG, JPG, HEIC, WEBP")
                    .font(.subheadline)
                    .foregroundStyle(WallspaceTheme.textSecondary)
            }
        }
    }

    private var dropZoneActions: some View {
        HStack(spacing: 12) {
            if isImportingDrop {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(WallspaceTheme.accentReadable)

                    Text("Importing files...")
                        .font(.subheadline)
                        .foregroundStyle(WallspaceTheme.textSecondary)
                }
            }

            Button {
                Task {
                    await presentImportFilesPanel()
                }
            } label: {
                Label("Import Files", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .disabled(viewModel.loadingState != .ready)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var favoritesSection: some View {
        let favorites = viewModel.favoriteItems

        return Group {
            if favorites.isEmpty {
                emptySubTabView(
                    systemImage: "heart",
                    title: "No favorites yet",
                    message: "No favorites yet. Click the heart on any wallpaper to save it here.",
                    buttonTitle: "Browse Explore",
                    buttonSymbol: "square.grid.2x2",
                    action: {
                        viewModel.selectedTab = .explore
                    }
                )
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    sectionHeader(
                        title: "Favorites",
                        countLabel: resultCountLabel(favorites.count)
                    )

                    LazyVGrid(columns: gridColumns, spacing: WallspaceTheme.cardSpacing) {
                        ForEach(favorites) { item in
                            WallpaperCardView(item: item, viewModel: viewModel)
                        }
                    }
                }
            }
        }
    }

    private var recentsSection: some View {
        let recents = viewModel.recentItems

        return Group {
            if recents.isEmpty {
                emptySubTabView(
                    systemImage: "clock",
                    title: "No recently applied wallpapers",
                    message: "No recently applied wallpapers yet. Apply a wallpaper to build your history.",
                    buttonTitle: "Browse Home",
                    buttonSymbol: "house",
                    action: {
                        viewModel.selectedTab = .home
                    }
                )
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    sectionHeader(
                        title: "Recently Applied",
                        countLabel: resultCountLabel(recents.count)
                    )

                    LazyVGrid(columns: gridColumns, spacing: WallspaceTheme.cardSpacing) {
                        ForEach(recents) { item in
                            WallpaperCardView(item: item, viewModel: viewModel)
                        }
                    }
                }
            }
        }
    }

    private var watchedFoldersSection: some View {
        let statsByFolder = precomputeWatchedFolderStats()

        return VStack(alignment: .leading, spacing: 16) {
            watchedFoldersActionStrip
            watchedFoldersCallout

            if viewModel.watchedFolders.isEmpty {
                emptySubTabView(
                    systemImage: "folder",
                    title: "No watched folders yet",
                    message: "No watched folders yet. Add a folder to automatically keep its videos and images synced.",
                    buttonTitle: "Add Folder",
                    buttonSymbol: "folder.badge.plus",
                    action: {
                        Task {
                            await presentAddWatchedFolderPanel()
                        }
                    }
                )
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(viewModel.watchedFolders, id: \.self) { path in
                        watchedFolderRow(path: path, stats: statsByFolder[path, default: (0, 0)])
                    }
                }
            }
        }
    }

    private var watchedFoldersActionStrip: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                sectionHeader(
                    title: "Watched Folders",
                    countLabel: watchedFolderCountLabel(viewModel.watchedFolders.count)
                )

                Spacer(minLength: 12)

                watchedFolderButtons
            }

            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(
                    title: "Watched Folders",
                    countLabel: watchedFolderCountLabel(viewModel.watchedFolders.count)
                )

                watchedFolderButtons
            }
        }
    }

    private var watchedFolderButtons: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    await presentAddWatchedFolderPanel()
                }
            } label: {
                Label("Add Folder", systemImage: "folder.badge.plus")
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .disabled(viewModel.loadingState != .ready)
            .fixedSize(horizontal: true, vertical: false)

            Button {
                Task {
                    await rescanFolders()
                }
            } label: {
                Label(
                    isRescanningFolders ? "Rescanning..." : "Rescan Folders",
                    systemImage: "arrow.clockwise"
                )
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(viewModel.watchedFolders.isEmpty || isRescanningFolders)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var watchedFoldersCallout: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WallspaceTheme.accentReadable)
                .padding(.top, 1)
                .accessibilityHidden(true)

            Text(
                "Watched folders sync recursively for supported videos and images. Deleting a watched wallpaper hides it from the catalog without deleting the original file on disk."
            )
            .font(.subheadline)
            .foregroundStyle(WallspaceTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
        }
    }

    private func watchedFolderRow(path: String, stats: (available: Int, offline: Int)) -> some View {
        let folderName = displayFolderName(for: path)

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 14) {
                watchedFolderMetadata(path: path, folderName: folderName, stats: stats)
                    .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)

                watchedFolderRowActions(path: path, folderName: folderName)
            }

            VStack(alignment: .leading, spacing: 12) {
                watchedFolderMetadata(path: path, folderName: folderName, stats: stats)
                watchedFolderRowActions(path: path, folderName: folderName)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private func watchedFolderMetadata(
        path: String,
        folderName: String,
        stats: (available: Int, offline: Int)
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.title3)
                .foregroundStyle(WallspaceTheme.accentReadable)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(folderName)
                        .font(.headline)
                        .foregroundStyle(WallspaceTheme.textPrimary)
                        .lineLimit(1)

                    Text(folderCountSummary(available: stats.available, offline: stats.offline))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(stats.offline > 0 ? WallspaceTheme.warningText : WallspaceTheme.textMuted)
                        .lineLimit(1)
                        .layoutPriority(1)
                }

                Text(path)
                    .font(.caption)
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        }
    }

    private func watchedFolderRowActions(path: String, folderName: String) -> some View {
        HStack(spacing: 8) {
            Button {
                let folderURL = URL(fileURLWithPath: path, isDirectory: true)
                NSWorkspace.shared.activateFileViewerSelecting([folderURL])
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Reveal \(folderName) in Finder")

            Button {
                Task {
                    await viewModel.removeWatchedFolder(path)
                }
            } label: {
                Label("Remove", systemImage: "trash")
                    .foregroundStyle(WallspaceTheme.dangerText)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Remove \(folderName) from Watched Folders")
        }
    }

    private func sectionHeader(title: String, countLabel: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text(countLabel)
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textMuted)
        }
    }

    private func emptySubTabView(
        systemImage: String,
        title: String,
        message: String,
        buttonTitle: String,
        buttonSymbol: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(WallspaceTheme.textMuted)
                .accessibilityHidden(true)

            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

            Button(action: action) {
                Label(buttonTitle, systemImage: buttonSymbol)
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

    @MainActor
    private func presentImportFilesPanel() async {
        await ImportPanelCoordinator.presentImportFilesPanel(using: viewModel) {
            selectedSection = .myImports
        }
    }

    @MainActor
    private func presentAddWatchedFolderPanel() async {
        await ImportPanelCoordinator.presentAddWatchedFolderPanel(using: viewModel) {
            selectedSection = .watchedFolders
        }
    }

    @MainActor
    private func rescanFolders() async {
        guard !isRescanningFolders else { return }
        isRescanningFolders = true
        defer { isRescanningFolders = false }
        await viewModel.rescanWatchedFolders()
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard viewModel.loadingState == .ready else {
            return false
        }
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !fileProviders.isEmpty else {
            return false
        }

        activeDropImportCount += 1
        let batch = DropURLBatch(count: fileProviders.count)
        for (index, provider) in fileProviders.enumerated() {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let resolvedURL = Self.extractDroppedURL(from: item)
                batch.record(resolvedURL, at: index)
            }
        }

        Task { @MainActor in
            defer { activeDropImportCount = max(0, activeDropImportCount - 1) }
            let result = await batch.waitForResult()
            if result.urls.isEmpty {
                if result.unreadableCount > 0 {
                    let message = result.unreadableCount == 1
                        ? "Could not read dropped file URL."
                        : "Could not read \(result.unreadableCount) dropped file URLs."
                    viewModel.presentToast(kind: .error, message: message)
                }
                return
            }
            await viewModel.importFiles(result.urls, unreadableDropCount: result.unreadableCount)
        }
        return true
    }

    private nonisolated static func extractDroppedURL(from item: (any NSSecureCoding)?) -> URL? {
        if let url = item as? URL {
            return url.isFileURL ? url : nil
        }
        if let nsURL = item as? NSURL {
            let url = nsURL as URL
            return url.isFileURL ? url : nil
        }
        if let data = item as? Data {
            if let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
                return url
            }
            if let raw = String(data: data, encoding: .utf8) {
                return parseDroppedURLString(raw)
            }
            return nil
        }
        if let raw = item as? String {
            return parseDroppedURLString(raw)
        }
        return nil
    }

    private nonisolated static func parseDroppedURLString(_ raw: String) -> URL? {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))
        let trimmed = raw.trimmingCharacters(in: trimSet)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), url.isFileURL {
            return url
        }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed)
        }
        return nil
    }

    private func itemCount(for section: CustomStudioSection) -> Int {
        switch section {
        case .myImports: viewModel.customImportedItems.count
        case .favorites: viewModel.favoriteItems.count
        case .recents: viewModel.recentItems.count
        case .watchedFolders: viewModel.watchedFolders.count
        }
    }

    private func displayFolderName(for path: String) -> String {
        let component = URL(fileURLWithPath: path).lastPathComponent
        return component.isEmpty ? path : component
    }

    private func standardizedPath(for path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private func precomputeWatchedFolderStats() -> [String: (available: Int, offline: Int)] {
        let folderPrefixes: [(path: String, prefix: String)] = viewModel.watchedFolders.map { path in
            let standardized = standardizedPath(for: path)
            let prefix = standardized == "/"
                ? "/"
                : (standardized.hasSuffix("/") ? standardized : standardized + "/")
            return (path: path, prefix: prefix)
        }
        guard !folderPrefixes.isEmpty else { return [:] }

        var counts: [String: (available: Int, offline: Int)] = [:]
        for item in viewModel.items where item.sourceKind == .watchedFolder {
            let itemPath = standardizedPath(for: item.filePath)
            for entry in folderPrefixes where itemPath.hasPrefix(entry.prefix) {
                var stats = counts[entry.path, default: (0, 0)]
                if item.availability == .available {
                    stats.available += 1
                } else {
                    stats.offline += 1
                }
                counts[entry.path] = stats
            }
        }
        return counts
    }

    private func folderCountSummary(available: Int, offline: Int) -> String {
        let base = available == 1 ? "1 item" : "\(available) items"
        if offline > 0 {
            return "\(base), \(offline) offline"
        }
        return base
    }

    private func resultCountLabel(_ count: Int) -> String {
        count == 1 ? "1 wallpaper" : "\(count) wallpapers"
    }

    private func watchedFolderCountLabel(_ count: Int) -> String {
        count == 1 ? "1 folder" : "\(count) folders"
    }
}

private struct CustomSectionTabButton: View {
    let section: CustomStudioSection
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
