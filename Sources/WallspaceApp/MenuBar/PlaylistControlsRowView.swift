import AppKit
import Foundation
import WallspaceCore

@MainActor
final class ControlRowIconButton: NSButton {
    var isToggledOn: Bool = false {
        didSet {
            if isToggledOn != oldValue {
                refreshAppearance()
            }
        }
    }

    private var hoverTrackingArea: NSTrackingArea?
    private var isHovered: Bool = false {
        didSet {
            if isHovered != oldValue {
                refreshAppearance()
            }
        }
    }

    override var isEnabled: Bool {
        didSet {
            if isEnabled != oldValue {
                if !isEnabled {
                    isHovered = false
                }
                refreshAppearance()
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    override var isHighlighted: Bool {
        didSet {
            if isHighlighted != oldValue {
                refreshAppearance()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        focusRingType = .default
        wantsLayer = true
        layer?.cornerRadius = WallspaceTheme.controlRadius
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        if isEnabled {
            isHovered = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    func refreshAppearance() {
        guard let layer else { return }

        if !isEnabled {
            layer.backgroundColor = MenuBarStyle.surface.cgColor
            layer.borderColor = MenuBarStyle.subtleBorder.cgColor
            layer.borderWidth = 1
            contentTintColor = MenuBarStyle.textMuted
            alphaValue = 0.65
            return
        }

        alphaValue = 1.0

        if isToggledOn {
            if isHighlighted {
                layer.backgroundColor = MenuBarStyle.accent.withAlphaComponent(0.36).cgColor
            } else if isHovered {
                layer.backgroundColor = MenuBarStyle.accent.withAlphaComponent(0.28).cgColor
            } else {
                layer.backgroundColor = MenuBarStyle.accent.withAlphaComponent(0.20).cgColor
            }
            layer.borderColor = MenuBarStyle.accentReadable.cgColor
            layer.borderWidth = 1.5
            contentTintColor = MenuBarStyle.accentReadable
            return
        }

        layer.borderWidth = 1
        if isHighlighted {
            layer.backgroundColor = MenuBarStyle.subtleBorder.cgColor
            layer.borderColor = MenuBarStyle.textSecondary.cgColor
        } else if isHovered {
            layer.backgroundColor = MenuBarStyle.surfaceHover.cgColor
            layer.borderColor = MenuBarStyle.textSecondary.cgColor
        } else {
            layer.backgroundColor = MenuBarStyle.surfaceElevated.cgColor
            layer.borderColor = MenuBarStyle.controlBorder.cgColor
        }
        contentTintColor = MenuBarStyle.textPrimary
    }
}

@MainActor
final class PlaylistControlsRowView: NSView {
    struct Actions {
        var onReapply: @MainActor () -> Void
        var onPrevious: @MainActor () -> Void
        var onTogglePlayPause: @MainActor () -> Void
        var onNext: @MainActor () -> Void
        var onToggleShuffle: @MainActor () -> Void

        init(
            onReapply: @MainActor @escaping () -> Void = {},
            onPrevious: @MainActor @escaping () -> Void = {},
            onTogglePlayPause: @MainActor @escaping () -> Void = {},
            onNext: @MainActor @escaping () -> Void = {},
            onToggleShuffle: @MainActor @escaping () -> Void = {}
        ) {
            self.onReapply = onReapply
            self.onPrevious = onPrevious
            self.onTogglePlayPause = onTogglePlayPause
            self.onNext = onNext
            self.onToggleShuffle = onToggleShuffle
        }
    }

    var actions: Actions

    let reapplyButton = ControlRowIconButton()
    let previousButton = ControlRowIconButton()
    let playPauseButton = ControlRowIconButton()
    let nextButton = ControlRowIconButton()
    let shuffleButton = ControlRowIconButton()

    private let stackView = NSStackView()

    override var intrinsicContentSize: NSSize {
        NSSize(width: MenuBarStyle.itemWidth, height: MenuBarStyle.controlsHeight)
    }

    init(frame frameRect: NSRect, actions: Actions = Actions()) {
        self.actions = actions
        super.init(frame: frameRect)
        setupViewHierarchy()
    }

    convenience init(actions: Actions = Actions()) {
        self.init(
            frame: NSRect(x: 0, y: 0, width: MenuBarStyle.itemWidth, height: MenuBarStyle.controlsHeight),
            actions: actions
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(with viewModel: AppViewModel) {
        reapplyButton.isEnabled = true
        reapplyButton.image = MenuBarStyle.symbolImage("arrow.clockwise", accessibilityDescription: "Reapply Current Wallpaper")
        reapplyButton.toolTip = "Reapply Current Wallpaper"
        reapplyButton.setAccessibilityLabel("Reapply Current Wallpaper")

        let isPausedByUser = viewModel.isUserPausedAll
        let playPauseTitle = isPausedByUser ? "Resume Wallpaper Playback" : "Pause Wallpaper Playback"
        playPauseButton.isEnabled = true
        playPauseButton.image = MenuBarStyle.symbolImage(
            isPausedByUser ? "play.fill" : "pause.fill",
            accessibilityDescription: playPauseTitle
        )
        playPauseButton.toolTip = playPauseTitle
        playPauseButton.setAccessibilityLabel(playPauseTitle)

        let activeSlot = viewModel.primaryActivePlaylistSlot
        let activePlaylist = viewModel.primaryActivePlaylist
        let stepDisabledReason = Self.stepDisabledReason(
            for: activeSlot,
            playlist: activePlaylist,
            viewModel: viewModel
        )
        let canStep = stepDisabledReason == nil

        previousButton.isEnabled = canStep
        previousButton.image = MenuBarStyle.symbolImage("backward.fill", accessibilityDescription: "Previous Wallpaper")
        previousButton.toolTip = stepDisabledReason ?? "Previous Wallpaper in Playlist"
        previousButton.setAccessibilityLabel("Previous Wallpaper")

        nextButton.isEnabled = canStep
        nextButton.image = MenuBarStyle.symbolImage("forward.fill", accessibilityDescription: "Next Wallpaper")
        nextButton.toolTip = stepDisabledReason ?? "Next Wallpaper in Playlist"
        nextButton.setAccessibilityLabel("Next Wallpaper")

        let hasActivePlaylist = activePlaylist != nil
        let isShuffleEnabled = activePlaylist?.isShuffleEnabled == true
        shuffleButton.isEnabled = hasActivePlaylist
        shuffleButton.isToggledOn = isShuffleEnabled
        shuffleButton.image = MenuBarStyle.symbolImage("shuffle", accessibilityDescription: "Toggle Playlist Shuffle")
        shuffleButton.toolTip = hasActivePlaylist
            ? "Toggle Playlist Shuffle"
            : "No active playlist is currently running."
        shuffleButton.setAccessibilityLabel("Toggle Playlist Shuffle")
        shuffleButton.setAccessibilityValue(isShuffleEnabled ? "On" : "Off")
    }

    private static func stepDisabledReason(
        for slot: PlaylistSlot?,
        playlist: WallpaperPlaylist?,
        viewModel: AppViewModel
    ) -> String? {
        guard let slot, let playlist else {
            return "No active playlist is currently running."
        }

        if let runtime = viewModel.activePlaylistSlots[slot] {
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

        let playableCount = playlist.wallpaperIDs.reduce(into: 0) { count, id in
            if let item = viewModel.item(for: id), item.availability == .available {
                count += 1
            }
        }
        guard playableCount > 0 else {
            return "No playable wallpapers in this playlist."
        }
        guard !viewModel.autoPauseSnapshot.shouldPausePlaylists else {
            return "Paused while Auto-Pause is active."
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

    private func setupViewHierarchy() {
        appearance = NSAppearance(named: .darkAqua)
        autoresizingMask = [.width]

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.distribution = .fillEqually
        stackView.spacing = 8
        addSubview(stackView)

        let buttons: [(ControlRowIconButton, Selector)] = [
            (reapplyButton, #selector(handleReapply)),
            (previousButton, #selector(handlePrevious)),
            (playPauseButton, #selector(handleTogglePlayPause)),
            (nextButton, #selector(handleNext)),
            (shuffleButton, #selector(handleToggleShuffle))
        ]

        for (button, selector) in buttons {
            button.translatesAutoresizingMaskIntoConstraints = false
            button.target = self
            button.action = selector
            button.setContentHuggingPriority(.defaultLow, for: .horizontal)
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            stackView.addArrangedSubview(button)
            button.heightAnchor.constraint(equalTo: stackView.heightAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: MenuBarStyle.horizontalInset),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -MenuBarStyle.horizontalInset),
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: MenuBarStyle.verticalInset),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -MenuBarStyle.verticalInset)
        ])
    }

    @objc private func handleReapply() {
        actions.onReapply()
    }

    @objc private func handlePrevious() {
        actions.onPrevious()
    }

    @objc private func handleTogglePlayPause() {
        actions.onTogglePlayPause()
    }

    @objc private func handleNext() {
        actions.onNext()
    }

    @objc private func handleToggleShuffle() {
        actions.onToggleShuffle()
    }
}
