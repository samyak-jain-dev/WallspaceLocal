import SwiftUI
import WallspaceCore

struct CreatePlaylistSheet: View {
    let viewModel: AppViewModel
    var existingPlaylist: WallpaperPlaylist? = nil
    var initialWallpaperIDs: [UUID] = []
    var onSaved: ((WallpaperPlaylist) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isNameFocused: Bool

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _nameText: State<String>
    private var _rotationInterval: State<PlaylistRotationInterval>
    private var _isShuffleEnabled: State<Bool>
    private var _isSaving = State(initialValue: false)

    init(
        viewModel: AppViewModel,
        existingPlaylist: WallpaperPlaylist? = nil,
        initialWallpaperIDs: [UUID] = [],
        onSaved: ((WallpaperPlaylist) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.existingPlaylist = existingPlaylist
        self.initialWallpaperIDs = initialWallpaperIDs
        self.onSaved = onSaved
        self._nameText = State(initialValue: existingPlaylist?.name ?? "")
        self._rotationInterval = State(initialValue: existingPlaylist?.rotationInterval ?? .thirtyMinutes)
        self._isShuffleEnabled = State(initialValue: existingPlaylist?.isShuffleEnabled ?? false)
    }

    private var nameText: String {
        get { _nameText.wrappedValue }
        nonmutating set { _nameText.wrappedValue = newValue }
    }

    private var rotationInterval: PlaylistRotationInterval {
        get { _rotationInterval.wrappedValue }
        nonmutating set { _rotationInterval.wrappedValue = newValue }
    }

    private var isShuffleEnabled: Bool {
        get { _isShuffleEnabled.wrappedValue }
        nonmutating set { _isShuffleEnabled.wrappedValue = newValue }
    }

    private var isSaving: Bool {
        get { _isSaving.wrappedValue }
        nonmutating set { _isSaving.wrappedValue = newValue }
    }

    private var isRenameMode: Bool {
        existingPlaylist != nil
    }

    private var trimmedName: String {
        nameText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        !trimmedName.isEmpty && !isSaving
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sheetHeader

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            formFields

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            sheetFooter
        }
        .frame(width: 420)
        .background(WallspaceTheme.surface)
        .environment(\.colorScheme, .dark)
        .onAppear {
            isNameFocused = true
        }
        .onExitCommand {
            dismiss()
        }
    }

    private var sheetHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(isRenameMode ? "Rename Playlist" : "Create Playlist")
                .font(.headline.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Text(headerSubtitle)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headerSubtitle: String {
        if isRenameMode {
            return "Update the name shown in playlists and the menu bar."
        }
        if initialWallpaperIDs.isEmpty {
            return "Group local wallpapers into an auto-rotating playlist."
        }
        let noun = initialWallpaperIDs.count == 1 ? "wallpaper" : "wallpapers"
        return "Starts with \(initialWallpaperIDs.count) selected \(noun)."
    }

    private var formFields: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Name")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)

                TextField(
                    "",
                    text: Binding(
                        get: { nameText },
                        set: { nameText = $0 }
                    ),
                    prompt: Text("Enter playlist name")
                        .foregroundStyle(WallspaceTheme.textMuted)
                )
                .textFieldStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textPrimary)
                .focused($isNameFocused)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(WallspaceTheme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                        .strokeBorder(
                            trimmedName.isEmpty ? WallspaceTheme.warningText : WallspaceTheme.controlBorder,
                            lineWidth: 1
                        )
                }
                .onSubmit {
                    if canSubmit {
                        Task {
                            await submit()
                        }
                    }
                }
                .accessibilityLabel("Name")

                if trimmedName.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .accessibilityHidden(true)
                        Text("Playlist name cannot be empty.")
                            .font(.caption)
                    }
                    .foregroundStyle(WallspaceTheme.warningText)
                }
            }

            if !isRenameMode {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Rotation Interval")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WallspaceTheme.textSecondary)

                    Menu {
                        ForEach(PlaylistRotationInterval.allCases, id: \.self) { interval in
                            Button {
                                rotationInterval = interval
                            } label: {
                                if rotationInterval == interval {
                                    Label("\(interval.label) (Selected)", systemImage: "checkmark")
                                } else {
                                    Text(interval.label)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(rotationInterval.label)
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
                    .accessibilityLabel("Rotation Interval: \(rotationInterval.label)")
                    .pointingHandCursor()
                }

                Toggle(
                    "Shuffle Order",
                    isOn: Binding(
                        get: { isShuffleEnabled },
                        set: { isShuffleEnabled = $0 }
                    )
                )
                .toggleStyle(.switch)
                .tint(WallspaceTheme.accent)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textPrimary)
                .pointingHandCursor()
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sheetFooter: some View {
        HStack(spacing: 10) {
            Button("Cancel") {
                dismiss()
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .keyboardShortcut(.cancelAction)

            Spacer(minLength: 8)

            Button {
                Task {
                    await submit()
                }
            } label: {
                Text(submitButtonTitle)
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .disabled(!canSubmit)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var submitButtonTitle: String {
        if isSaving {
            return "Saving..."
        }
        return isRenameMode ? "Save Name" : "Create Playlist"
    }

    private func submit() async {
        guard canSubmit else { return }
        isSaving = true
        defer { isSaving = false }

        if let existingPlaylist {
            let success = await viewModel.renamePlaylist(id: existingPlaylist.id, name: trimmedName)
            if success {
                if let updated = viewModel.playlists.first(where: { $0.id == existingPlaylist.id }) {
                    onSaved?(updated)
                }
                dismiss()
            }
        } else {
            if let created = await viewModel.createPlaylist(
                name: trimmedName,
                wallpaperIDs: initialWallpaperIDs,
                rotationInterval: rotationInterval,
                isShuffleEnabled: isShuffleEnabled
            ) {
                onSaved?(created)
                dismiss()
            }
        }
    }
}
