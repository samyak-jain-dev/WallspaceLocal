import AppKit
import CoreGraphics
import Foundation
import ImageIO
import QuartzCore
import WallspaceCore

enum MenuBarStyle {
    static let itemWidth: CGFloat = 268
    static let thumbnailHeight: CGFloat = 156
    static let controlsHeight: CGFloat = 48
    static let horizontalInset: CGFloat = 12
    static let verticalInset: CGFloat = 6

    // Verified WCAG AA obsidian palette matching WallspaceTheme.
    static let canvas = nsColor(hex: 0x0B0C0F)
    static let surface = nsColor(hex: 0x14161B)
    static let surfaceElevated = nsColor(hex: 0x1E212A)
    static let surfaceHover = nsColor(hex: 0x262A35)
    static let subtleBorder = nsColor(hex: 0x2A2E38)
    static let controlBorder = nsColor(hex: 0x687084)

    static let textPrimary = nsColor(hex: 0xF5F6F8)
    static let textSecondary = nsColor(hex: 0xA7AEBC)
    static let textMuted = nsColor(hex: 0x949CAE)

    static let accent = nsColor(hex: 0x5B3DF5)
    static let accentReadable = nsColor(hex: 0xA896FF)
    static let successText = nsColor(hex: 0x5CE0A0)
    static let warningText = nsColor(hex: 0xF5C26B)

    static func nsColor(hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let red = CGFloat((hex >> 16) & 0xFF) / 255.0
        let green = CGFloat((hex >> 8) & 0xFF) / 255.0
        let blue = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    static func symbolImage(
        _ name: String,
        pointSize: CGFloat = 13,
        weight: NSFont.Weight = .semibold,
        accessibilityDescription: String? = nil
    ) -> NSImage? {
        guard let image = NSImage(
            systemSymbolName: name,
            accessibilityDescription: accessibilityDescription
        ) else {
            return nil
        }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        return image.withSymbolConfiguration(config) ?? image
    }
}

private struct ThumbnailRequestKey: Equatable {
    let id: UUID
    let filePath: String
    let availability: WallpaperAvailability
}

private final class ThumbnailLoadState: @unchecked Sendable {
    private let lock = NSLock()
    private var activeToken: UUID?
    private var activeTask: Task<Void, Never>?

    var hasActiveTask: Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeTask != nil
    }

    func replaceTask(_ task: Task<Void, Never>, token: UUID) {
        let staleTask: Task<Void, Never>?
        lock.lock()
        staleTask = activeTask
        activeTask = task
        activeToken = token
        lock.unlock()
        staleTask?.cancel()
    }

    func clearIfMatching(token: UUID) {
        lock.lock()
        if activeToken == token {
            activeToken = nil
            activeTask = nil
        }
        lock.unlock()
    }

    func cancelAll() {
        let staleTask: Task<Void, Never>?
        lock.lock()
        staleTask = activeTask
        activeToken = nil
        activeTask = nil
        lock.unlock()
        staleTask?.cancel()
    }
}

@MainActor
private final class ThumbnailArtworkLayerView: NSView {
    private var currentCGImage: CGImage?

    var hasImage: Bool {
        currentCGImage != nil
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = MenuBarStyle.canvas.cgColor
        layer?.contentsGravity = .resizeAspectFill
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeBackingLayer() -> CALayer {
        let layer = CALayer()
        layer.contentsGravity = .resizeAspectFill
        layer.masksToBounds = true
        return layer
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layer?.contentsScale = window?.backingScaleFactor ?? 2.0
    }

    func setImage(_ cgImage: CGImage?) {
        currentCGImage = cgImage
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = window?.backingScaleFactor ?? 2.0
        layer?.contents = cgImage
        CATransaction.commit()
    }
}

@MainActor
private final class ThumbnailBottomScrimView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        if let gradient = layer as? CAGradientLayer {
            configureGradient(gradient)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeBackingLayer() -> CALayer {
        let gradient = CAGradientLayer()
        configureGradient(gradient)
        return gradient
    }

    private func configureGradient(_ gradient: CAGradientLayer) {
        gradient.colors = [
            MenuBarStyle.canvas.withAlphaComponent(0.92).cgColor,
            MenuBarStyle.canvas.withAlphaComponent(0.56).cgColor,
            NSColor.clear.cgColor
        ]
        gradient.locations = [0.0, 0.45, 1.0]
        gradient.startPoint = CGPoint(x: 0.5, y: 0.0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1.0)
    }
}

@MainActor
final class ThumbnailMenuItemView: NSView {
    var onActivate: (@MainActor () -> Void)?

    private let cardContainer = NSView()
    private let artworkView = ThumbnailArtworkLayerView()
    private let scrimView = ThumbnailBottomScrimView()
    private let loadingPlaceholderView = NSImageView()

    private let statusPillContainer = NSView()
    private let statusIconView = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")

    private let textStack = NSStackView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let metadataLabel = NSTextField(labelWithString: "")

    private let emptyStateStack = NSStackView()
    private let emptyIconView = NSImageView()
    private let emptyTitleLabel = NSTextField(labelWithString: "No Active Wallpaper")
    private let emptySubtitleLabel = NSTextField(labelWithString: "Open WallspaceLocal to pick one")

    private let loadState = ThumbnailLoadState()
    private var activeRequestID: UUID?
    private var activeRequestKey: ThumbnailRequestKey?
    private var loadedRequestKey: ThumbnailRequestKey?

    private var hoverTrackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    var displayedTitleText: String { titleLabel.stringValue }
    var displayedMetadataText: String { metadataLabel.stringValue }
    var displayedStatusText: String { statusLabel.stringValue }
    var isShowingEmptyFallback: Bool { !emptyStateStack.isHidden }
    var hasLoadedArtwork: Bool { artworkView.hasImage }
    var hasPendingLoad: Bool { loadState.hasActiveTask }

    override var intrinsicContentSize: NSSize {
        NSSize(width: MenuBarStyle.itemWidth, height: MenuBarStyle.thumbnailHeight)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViewHierarchy()
        applyEmptyState(pauseLabel: "Playing", isPaused: false)
    }

    convenience init() {
        self.init(frame: NSRect(x: 0, y: 0, width: MenuBarStyle.itemWidth, height: MenuBarStyle.thumbnailHeight))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadState.cancelAll()
    }

    private var interactiveCardRect: NSRect {
        bounds.insetBy(dx: MenuBarStyle.horizontalInset, dy: MenuBarStyle.verticalInset)
    }

    override func layout() {
        super.layout()
        updateTrackingAreas()
        window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
            self.hoverTrackingArea = nil
        }
        let cardRect = interactiveCardRect
        guard !cardRect.isEmpty else { return }
        let area = NSTrackingArea(
            rect: cardRect,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let cardRect = interactiveCardRect
        guard !cardRect.isEmpty else { return }
        addCursorRect(cardRect, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateCardBorderAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateCardBorderAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        let pointInCard = cardContainer.convert(event.locationInWindow, from: nil)
        guard cardContainer.bounds.contains(pointInCard) else { return }
        isPressed = true
        updateCardBorderAppearance()
    }

    override func mouseDragged(with event: NSEvent) {
        let pointInCard = cardContainer.convert(event.locationInWindow, from: nil)
        let inside = cardContainer.bounds.contains(pointInCard)
        if isPressed != inside {
            isPressed = inside
            updateCardBorderAppearance()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateCardBorderAppearance()
        let pointInCard = cardContainer.convert(event.locationInWindow, from: nil)
        if wasPressed && cardContainer.bounds.contains(pointInCard) {
            performActivation()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        performActivation()
        return true
    }

    func performActivation() {
        enclosingMenuItem?.menu?.cancelTracking()
        onActivate?()
    }

    func update(with viewModel: AppViewModel) {
        let pauseLabel = viewModel.activePauseSummaryLabel
        let isPaused = viewModel.autoPauseSnapshot.isEffectivelyPausedAll
            || !viewModel.autoPauseSnapshot.fullscreenAutoPausedDisplays.isEmpty

        guard let item = viewModel.currentPreviewWallpaperItem else {
            cancelLoading()
            loadedRequestKey = nil
            artworkView.setImage(nil)
            applyEmptyState(pauseLabel: pauseLabel, isPaused: isPaused)
            return
        }

        emptyStateStack.isHidden = true
        artworkView.isHidden = false
        scrimView.isHidden = false
        textStack.isHidden = false
        statusPillContainer.isHidden = false

        titleLabel.stringValue = item.title
        metadataLabel.stringValue = Self.metadataLine(for: item)
        applyStatusBadge(label: pauseLabel, isPaused: isPaused)

        loadingPlaceholderView.image = MenuBarStyle.symbolImage(
            item.mediaKind == .video ? "film" : "photo",
            pointSize: 20,
            weight: .medium
        )
        loadingPlaceholderView.contentTintColor = MenuBarStyle.controlBorder
        loadingPlaceholderView.isHidden = artworkView.hasImage

        setAccessibilityLabel("\(item.title), \(metadataLabel.stringValue), \(pauseLabel)")
        toolTip = "Open \(item.title) in WallspaceLocal"

        let nextKey = ThumbnailRequestKey(
            id: item.id,
            filePath: item.filePath,
            availability: item.availability
        )

        guard item.availability == .available else {
            cancelLoading()
            loadedRequestKey = nil
            artworkView.setImage(nil)
            loadingPlaceholderView.isHidden = false
            return
        }

        if loadedRequestKey == nextKey && artworkView.hasImage {
            return
        }

        if activeRequestKey == nextKey && loadState.hasActiveTask {
            return
        }

        if loadedRequestKey != nextKey {
            artworkView.setImage(nil)
            loadedRequestKey = nil
            loadingPlaceholderView.isHidden = false
        }

        let token = UUID()
        activeRequestID = token
        activeRequestKey = nextKey

        let task = Task { @MainActor [weak self] in
            guard let self,
                  !Task.isCancelled,
                  self.activeRequestID == token else {
                return
            }

            guard let thumbURL = await viewModel.thumbnailURL(for: item, maxDimension: 520),
                  !Task.isCancelled,
                  self.activeRequestID == token else {
                self.finishFailedOrCancelledLoad(token: token)
                return
            }

            let decodedCGImage: CGImage? = await Task.detached(priority: .utility) {
                guard !Task.isCancelled,
                      let source = CGImageSourceCreateWithURL(thumbURL as CFURL, nil),
                      CGImageSourceGetCount(source) > 0 else {
                    return nil
                }
                let options: [CFString: Any] = [
                    kCGImageSourceShouldCacheImmediately: true
                ]
                return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
            }.value

            guard !Task.isCancelled,
                  self.activeRequestID == token else {
                return
            }

            if let decodedCGImage {
                self.artworkView.setImage(decodedCGImage)
                self.loadingPlaceholderView.isHidden = true
                self.loadedRequestKey = nextKey
            }
            self.activeRequestID = nil
            self.activeRequestKey = nil
            self.loadState.clearIfMatching(token: token)
        }

        loadState.replaceTask(task, token: token)
    }

    func cancelLoading() {
        activeRequestID = nil
        activeRequestKey = nil
        loadState.cancelAll()
    }

    private func finishFailedOrCancelledLoad(token: UUID) {
        if activeRequestID == token {
            activeRequestID = nil
            activeRequestKey = nil
        }
        loadState.clearIfMatching(token: token)
    }

    private func applyEmptyState(pauseLabel: String, isPaused: Bool) {
        emptyStateStack.isHidden = false
        artworkView.isHidden = true
        scrimView.isHidden = true
        textStack.isHidden = true
        loadingPlaceholderView.isHidden = true
        statusPillContainer.isHidden = true

        titleLabel.stringValue = ""
        metadataLabel.stringValue = ""
        applyStatusBadge(label: pauseLabel, isPaused: isPaused)
        setAccessibilityLabel("No Active Wallpaper. Open WallspaceLocal to pick one.")
        toolTip = "Open WallspaceLocal to pick a wallpaper"
    }

    private func applyStatusBadge(label: String, isPaused: Bool) {
        let color = isPaused ? MenuBarStyle.warningText : MenuBarStyle.successText
        let symbolName = isPaused ? "pause.fill" : "play.fill"
        statusIconView.image = MenuBarStyle.symbolImage(symbolName, pointSize: 9, weight: .bold)
        statusIconView.contentTintColor = color
        statusLabel.stringValue = label
        statusLabel.textColor = color
        statusPillContainer.toolTip = label
    }

    private func updateCardBorderAppearance() {
        if isPressed {
            cardContainer.layer?.borderColor = MenuBarStyle.accentReadable.cgColor
        } else if isHovered {
            cardContainer.layer?.borderColor = MenuBarStyle.controlBorder.cgColor
        } else {
            cardContainer.layer?.borderColor = MenuBarStyle.subtleBorder.cgColor
        }
    }

    private static func metadataLine(for item: WallpaperItem) -> String {
        var parts = [
            item.category,
            item.mediaKind == .video ? "Live" : "Static"
        ]
        let resolution = WallspaceTheme.formatResolution(item.metadata)
        if resolution != "Unknown" {
            parts.append(resolution)
        }
        if item.metadata.is4K {
            parts.append("4K")
        }
        return parts.joined(separator: " | ")
    }

    private func setupViewHierarchy() {
        appearance = NSAppearance(named: .darkAqua)
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.button)

        cardContainer.translatesAutoresizingMaskIntoConstraints = false
        cardContainer.wantsLayer = true
        cardContainer.layer?.backgroundColor = MenuBarStyle.surface.cgColor
        cardContainer.layer?.cornerRadius = WallspaceTheme.cardRadius
        cardContainer.layer?.borderWidth = 1
        cardContainer.layer?.borderColor = MenuBarStyle.subtleBorder.cgColor
        cardContainer.layer?.masksToBounds = true
        addSubview(cardContainer)

        artworkView.translatesAutoresizingMaskIntoConstraints = false
        cardContainer.addSubview(artworkView)

        loadingPlaceholderView.translatesAutoresizingMaskIntoConstraints = false
        loadingPlaceholderView.imageScaling = .scaleProportionallyDown
        cardContainer.addSubview(loadingPlaceholderView)

        scrimView.translatesAutoresizingMaskIntoConstraints = false
        cardContainer.addSubview(scrimView)

        statusPillContainer.translatesAutoresizingMaskIntoConstraints = false
        statusPillContainer.wantsLayer = true
        statusPillContainer.layer?.backgroundColor = MenuBarStyle.surface.withAlphaComponent(0.92).cgColor
        statusPillContainer.layer?.cornerRadius = WallspaceTheme.badgeRadius
        statusPillContainer.layer?.borderWidth = 1
        statusPillContainer.layer?.borderColor = MenuBarStyle.subtleBorder.cgColor
        statusPillContainer.layer?.masksToBounds = true
        cardContainer.addSubview(statusPillContainer)

        statusIconView.translatesAutoresizingMaskIntoConstraints = false
        statusIconView.imageScaling = .scaleProportionallyDown
        statusPillContainer.addSubview(statusIconView)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 1
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusPillContainer.addSubview(statusLabel)

        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        cardContainer.addSubview(textStack)

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = MenuBarStyle.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.addArrangedSubview(titleLabel)

        metadataLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        metadataLabel.textColor = MenuBarStyle.textSecondary
        metadataLabel.lineBreakMode = .byTruncatingTail
        metadataLabel.maximumNumberOfLines = 1
        metadataLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.addArrangedSubview(metadataLabel)

        emptyStateStack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateStack.orientation = .vertical
        emptyStateStack.alignment = .centerX
        emptyStateStack.spacing = 4
        cardContainer.addSubview(emptyStateStack)

        emptyIconView.image = MenuBarStyle.symbolImage("display", pointSize: 22, weight: .regular)
        emptyIconView.contentTintColor = MenuBarStyle.textMuted
        emptyIconView.imageScaling = .scaleProportionallyDown
        emptyStateStack.addArrangedSubview(emptyIconView)

        emptyTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        emptyTitleLabel.textColor = MenuBarStyle.textPrimary
        emptyTitleLabel.alignment = .center
        emptyTitleLabel.lineBreakMode = .byTruncatingTail
        emptyTitleLabel.maximumNumberOfLines = 1
        emptyStateStack.addArrangedSubview(emptyTitleLabel)

        emptySubtitleLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        emptySubtitleLabel.textColor = MenuBarStyle.textSecondary
        emptySubtitleLabel.alignment = .center
        emptySubtitleLabel.lineBreakMode = .byTruncatingTail
        emptySubtitleLabel.maximumNumberOfLines = 1
        emptyStateStack.addArrangedSubview(emptySubtitleLabel)

        NSLayoutConstraint.activate([
            cardContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: MenuBarStyle.horizontalInset),
            cardContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -MenuBarStyle.horizontalInset),
            cardContainer.topAnchor.constraint(equalTo: topAnchor, constant: MenuBarStyle.verticalInset),
            cardContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -MenuBarStyle.verticalInset),

            artworkView.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            artworkView.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            artworkView.topAnchor.constraint(equalTo: cardContainer.topAnchor),
            artworkView.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor),

            loadingPlaceholderView.centerXAnchor.constraint(equalTo: cardContainer.centerXAnchor),
            loadingPlaceholderView.centerYAnchor.constraint(equalTo: cardContainer.centerYAnchor, constant: -10),

            scrimView.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            scrimView.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            scrimView.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor),
            scrimView.heightAnchor.constraint(equalTo: cardContainer.heightAnchor, multiplier: 0.65),

            statusPillContainer.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 10),
            statusPillContainer.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: 10),
            statusPillContainer.trailingAnchor.constraint(lessThanOrEqualTo: cardContainer.trailingAnchor, constant: -10),

            statusIconView.leadingAnchor.constraint(equalTo: statusPillContainer.leadingAnchor, constant: 7),
            statusIconView.centerYAnchor.constraint(equalTo: statusPillContainer.centerYAnchor),
            statusIconView.widthAnchor.constraint(equalToConstant: 10),
            statusIconView.heightAnchor.constraint(equalToConstant: 10),

            statusLabel.leadingAnchor.constraint(equalTo: statusIconView.trailingAnchor, constant: 5),
            statusLabel.trailingAnchor.constraint(equalTo: statusPillContainer.trailingAnchor, constant: -7),
            statusLabel.topAnchor.constraint(equalTo: statusPillContainer.topAnchor, constant: 3),
            statusLabel.bottomAnchor.constraint(equalTo: statusPillContainer.bottomAnchor, constant: -3),

            textStack.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 10),
            textStack.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -10),
            textStack.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor, constant: -10),

            emptyStateStack.centerXAnchor.constraint(equalTo: cardContainer.centerXAnchor),
            emptyStateStack.centerYAnchor.constraint(equalTo: cardContainer.centerYAnchor),
            emptyStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: cardContainer.leadingAnchor, constant: 12),
            emptyStateStack.trailingAnchor.constraint(lessThanOrEqualTo: cardContainer.trailingAnchor, constant: -12)
        ])
    }
}
