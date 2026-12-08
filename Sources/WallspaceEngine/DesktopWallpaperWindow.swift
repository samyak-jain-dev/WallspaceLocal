import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import QuartzCore

public enum WallpaperSurfaceContent: Equatable, Sendable {
    case none
    case video(URL)
    case staticImage(URL)
}

@MainActor
public protocol WallpaperSurfaceControlling: AnyObject {
    var displayID: String { get }
    var currentFrame: CGRect { get }
    var currentContent: WallpaperSurfaceContent { get }
    var isPaused: Bool { get }
    var desiredPlaybackRate: Float { get }
    func updateFrame(_ frame: CGRect)
    func displayVideo(
        url: URL,
        playbackRate: Float,
        paused: Bool,
        fallbackImageURL: URL?,
        onPlaybackFailure: @escaping @Sendable (String) -> Void
    )
    func displayStaticImage(url: URL) throws
    func setPlaybackRate(_ rate: Float)
    func setPaused(_ paused: Bool)
    func ensureDesktopOrder()
    func clearAndClose()
}

@MainActor
final class DesktopSurfaceContainerView: NSView {
    let staticImageLayer = CALayer()
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        synchronizeLayerGeometry()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        synchronizeLayerGeometry()
    }

    private func configureLayers() {
        let rootLayer = CALayer()
        rootLayer.backgroundColor = NSColor.black.cgColor
        self.layer = rootLayer
        self.wantsLayer = true

        staticImageLayer.contentsGravity = .resizeAspectFill
        staticImageLayer.masksToBounds = true
        staticImageLayer.backgroundColor = NSColor.black.cgColor

        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.masksToBounds = true
        playerLayer.isHidden = true

        rootLayer.addSublayer(staticImageLayer)
        rootLayer.addSublayer(playerLayer)
        synchronizeLayerGeometry()
    }

    func synchronizeLayerGeometry() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = window?.backingScaleFactor ?? 2.0
        staticImageLayer.frame = bounds
        staticImageLayer.contentsScale = scale
        playerLayer.frame = bounds
        playerLayer.contentsScale = scale
        CATransaction.commit()
    }
}

private final class PlaybackObservationBag: @unchecked Sendable {
    private let lock = NSLock()
    private var observations: [NSKeyValueObservation] = []
    private var currentItemObservation: NSKeyValueObservation?
    private var currentItemNotificationToken: NSObjectProtocol?
    private var isInvalidated = false

    deinit {
        invalidateAll()
    }

    func addObservation(_ observation: NSKeyValueObservation) {
        var shouldInvalidateImmediately = false
        lock.lock()
        if isInvalidated {
            shouldInvalidateImmediately = true
        } else {
            observations.append(observation)
        }
        lock.unlock()

        if shouldInvalidateImmediately {
            observation.invalidate()
        }
    }

    func replaceCurrentItemObservers(
        observation: NSKeyValueObservation,
        notificationToken: NSObjectProtocol
    ) {
        var previousObservation: NSKeyValueObservation?
        var previousToken: NSObjectProtocol?
        var shouldInvalidateNew = false

        lock.lock()
        if isInvalidated {
            shouldInvalidateNew = true
        } else {
            previousObservation = currentItemObservation
            previousToken = currentItemNotificationToken
            currentItemObservation = observation
            currentItemNotificationToken = notificationToken
        }
        lock.unlock()

        previousObservation?.invalidate()
        if let previousToken {
            NotificationCenter.default.removeObserver(previousToken)
        }

        if shouldInvalidateNew {
            observation.invalidate()
            NotificationCenter.default.removeObserver(notificationToken)
        }
    }

    func invalidateAll() {
        let staleObservations: [NSKeyValueObservation]
        let staleItemObservation: NSKeyValueObservation?
        let staleNotificationToken: NSObjectProtocol?

        lock.lock()
        isInvalidated = true
        staleObservations = observations
        staleItemObservation = currentItemObservation
        staleNotificationToken = currentItemNotificationToken
        observations.removeAll()
        currentItemObservation = nil
        currentItemNotificationToken = nil
        lock.unlock()

        for observation in staleObservations {
            observation.invalidate()
        }
        staleItemObservation?.invalidate()
        if let staleNotificationToken {
            NotificationCenter.default.removeObserver(staleNotificationToken)
        }
    }
}

@MainActor
public final class DesktopWallpaperWindow: NSWindow, WallpaperSurfaceControlling {
    private static let desktopWindowLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
    private static let desktopCollectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces,
        .stationary,
        .ignoresCycle,
        .fullScreenAuxiliary
    ]

    public let displayID: String
    public private(set) var currentFrame: CGRect
    public private(set) var currentContent: WallpaperSurfaceContent = .none
    public private(set) var isPaused: Bool = false
    public private(set) var desiredPlaybackRate: Float = 1.0

    var activePlayer: AVQueuePlayer? { queuePlayer }
    var staticImageLayerHasContents: Bool { containerView.staticImageLayer.contents != nil }
    var isPlayerLayerHidden: Bool { containerView.playerLayer.isHidden }

    private let containerView: DesktopSurfaceContainerView
    private var queuePlayer: AVQueuePlayer?
    private var playerLooper: AVPlayerLooper?
    private weak var observedCurrentItem: AVPlayerItem?
    private var observationBag: PlaybackObservationBag?
    private var playbackToken: UInt64 = 0
    private var hasReportedFailureForActiveToken = false

    public init(display: DisplayDescriptor) {
        self.displayID = display.displayID
        self.currentFrame = display.frame
        self.containerView = DesktopSurfaceContainerView(
            frame: NSRect(origin: .zero, size: display.frame.size)
        )

        super.init(
            contentRect: display.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        level = Self.desktopWindowLevel
        collectionBehavior = Self.desktopCollectionBehavior
        ignoresMouseEvents = true
        hasShadow = false
        isOpaque = true
        backgroundColor = .black
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        contentView = containerView
        setFrame(display.frame, display: false)
        containerView.frame = NSRect(origin: .zero, size: display.frame.size)
        containerView.synchronizeLayerGeometry()
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    public func updateFrame(_ frame: CGRect) {
        currentFrame = frame
        setFrame(frame, display: true)
        containerView.frame = NSRect(origin: .zero, size: frame.size)
        containerView.layoutSubtreeIfNeeded()
        containerView.synchronizeLayerGeometry()
    }

    public func displayVideo(
        url: URL,
        playbackRate: Float,
        paused: Bool,
        fallbackImageURL: URL?,
        onPlaybackFailure: @escaping @Sendable (String) -> Void
    ) {
        let sanitizedRate = Self.sanitizePlaybackRate(playbackRate)
        desiredPlaybackRate = sanitizedRate
        isPaused = paused

        playbackToken &+= 1
        let token = playbackToken
        hasReportedFailureForActiveToken = false

        teardownVideoResources()
        setStaticImageContents(nil)

        guard let resolvedURL = Self.validatedReadableFileURL(at: url, requireNonEmpty: true) else {
            handlePlaybackFailure(
                reason: "Video file is missing, empty, or unreadable: \(url.path)",
                fallbackImageURL: fallbackImageURL,
                expectedToken: token,
                onPlaybackFailure: onPlaybackFailure
            )
            return
        }

        let asset = AVURLAsset(url: resolvedURL)
        let templateItem = AVPlayerItem(asset: asset)
        let player = AVQueuePlayer()
        player.isMuted = true
        player.volume = 0
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.actionAtItemEnd = .none

        let looper = AVPlayerLooper(player: player, templateItem: templateItem)

        queuePlayer = player
        playerLooper = looper

        let bag = PlaybackObservationBag()
        observationBag = bag

        let playerStatusObservation = player.observe(\.status, options: [.initial, .new]) { [weak self] observedPlayer, _ in
            guard observedPlayer.status == .failed else { return }
            let reason = observedPlayer.error?.localizedDescription ?? "AVQueuePlayer failed."
            Task { @MainActor [weak self] in
                self?.handlePlaybackFailure(
                    reason: reason,
                    fallbackImageURL: fallbackImageURL,
                    expectedToken: token,
                    onPlaybackFailure: onPlaybackFailure
                )
            }
        }
        bag.addObservation(playerStatusObservation)

        let looperStatusObservation = looper.observe(\.status, options: [.initial, .new]) { [weak self] observedLooper, _ in
            guard observedLooper.status == .failed else { return }
            let reason = observedLooper.error?.localizedDescription ?? "AVPlayerLooper failed."
            Task { @MainActor [weak self] in
                self?.handlePlaybackFailure(
                    reason: reason,
                    fallbackImageURL: fallbackImageURL,
                    expectedToken: token,
                    onPlaybackFailure: onPlaybackFailure
                )
            }
        }
        bag.addObservation(looperStatusObservation)

        let currentItemObservation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] observedPlayer, _ in
            if let item = observedPlayer.currentItem, item.status == .failed {
                let reason = item.error?.localizedDescription ?? "AVPlayerItem failed."
                Task { @MainActor [weak self] in
                    self?.handlePlaybackFailure(
                        reason: reason,
                        fallbackImageURL: fallbackImageURL,
                        expectedToken: token,
                        onPlaybackFailure: onPlaybackFailure
                    )
                }
                return
            }
            Task { @MainActor [weak self] in
                self?.attachCurrentItemObservers(
                    expectedToken: token,
                    fallbackImageURL: fallbackImageURL,
                    onPlaybackFailure: onPlaybackFailure
                )
            }
        }
        bag.addObservation(currentItemObservation)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerView.playerLayer.player = player
        containerView.playerLayer.isHidden = false
        CATransaction.commit()

        currentContent = .video(url)
        ensureDesktopOrder()

        // Never assign player.rate while paused because AVPlayer auto-starts on non-zero rate assignment.
        if paused {
            player.pause()
        } else {
            player.rate = sanitizedRate
        }
    }

    public func displayStaticImage(url: URL) throws {
        guard let resolvedURL = Self.validatedReadableFileURL(at: url, requireNonEmpty: false) else {
            throw WallpaperEngineError.sourceFileMissing(url.path)
        }
        guard let cgImage = Self.loadCGImage(from: resolvedURL) else {
            throw WallpaperEngineError.staticFrameUnavailable(UUID())
        }

        playbackToken &+= 1
        hasReportedFailureForActiveToken = false
        teardownVideoResources()

        setStaticImageContents(cgImage)
        currentContent = .staticImage(url)
        ensureDesktopOrder()
    }

    public func setPlaybackRate(_ rate: Float) {
        let sanitizedRate = Self.sanitizePlaybackRate(rate)
        desiredPlaybackRate = sanitizedRate

        // Guard against auto-unpausing AVPlayer when adjusting speed while paused.
        if !isPaused, let player = queuePlayer {
            player.rate = sanitizedRate
        }
    }

    public func setPaused(_ paused: Bool) {
        isPaused = paused
        guard let player = queuePlayer else { return }
        if paused {
            player.pause()
        } else {
            player.rate = desiredPlaybackRate
        }
    }

    public func ensureDesktopOrder() {
        level = Self.desktopWindowLevel
        collectionBehavior = Self.desktopCollectionBehavior
        orderBack(nil)
    }

    public func clearAndClose() {
        playbackToken &+= 1
        hasReportedFailureForActiveToken = false
        teardownVideoResources()
        setStaticImageContents(nil)
        currentContent = .none
        orderOut(nil)
    }

    private func attachCurrentItemObservers(
        expectedToken: UInt64,
        fallbackImageURL: URL?,
        onPlaybackFailure: @escaping @Sendable (String) -> Void
    ) {
        guard playbackToken == expectedToken,
              !hasReportedFailureForActiveToken,
              let bag = observationBag,
              let item = queuePlayer?.currentItem,
              item !== observedCurrentItem else {
            return
        }
        observedCurrentItem = item

        if item.status == .failed {
            let reason = item.error?.localizedDescription ?? "AVPlayerItem failed."
            handlePlaybackFailure(
                reason: reason,
                fallbackImageURL: fallbackImageURL,
                expectedToken: expectedToken,
                onPlaybackFailure: onPlaybackFailure
            )
            return
        }

        let itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            guard observedItem.status == .failed else { return }
            let reason = observedItem.error?.localizedDescription ?? "AVPlayerItem failed."
            Task { @MainActor [weak self] in
                self?.handlePlaybackFailure(
                    reason: reason,
                    fallbackImageURL: fallbackImageURL,
                    expectedToken: expectedToken,
                    onPlaybackFailure: onPlaybackFailure
                )
            }
        }

        let failedNotificationToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: nil
        ) { [weak self] notification in
            let reason = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?
                .localizedDescription ?? "Video item failed to play to end."
            Task { @MainActor [weak self] in
                self?.handlePlaybackFailure(
                    reason: reason,
                    fallbackImageURL: fallbackImageURL,
                    expectedToken: expectedToken,
                    onPlaybackFailure: onPlaybackFailure
                )
            }
        }

        bag.replaceCurrentItemObservers(
            observation: itemStatusObservation,
            notificationToken: failedNotificationToken
        )
    }

    private func handlePlaybackFailure(
        reason: String,
        fallbackImageURL: URL?,
        expectedToken: UInt64,
        onPlaybackFailure: @escaping @Sendable (String) -> Void
    ) {
        guard playbackToken == expectedToken, !hasReportedFailureForActiveToken else {
            return
        }
        hasReportedFailureForActiveToken = true
        playbackToken &+= 1
        teardownVideoResources()

        if let fallbackImageURL,
           let resolvedFallbackURL = Self.validatedReadableFileURL(at: fallbackImageURL, requireNonEmpty: false),
           let fallbackCGImage = Self.loadCGImage(from: resolvedFallbackURL) {
            setStaticImageContents(fallbackCGImage)
            currentContent = .staticImage(fallbackImageURL)
            ensureDesktopOrder()
        } else {
            setStaticImageContents(nil)
            currentContent = .none
            orderOut(nil)
        }

        onPlaybackFailure(reason)
    }

    private func teardownVideoResources() {
        observedCurrentItem = nil
        observationBag?.invalidateAll()
        observationBag = nil

        playerLooper?.disableLooping()
        playerLooper = nil

        queuePlayer?.pause()
        queuePlayer?.removeAllItems()
        queuePlayer = nil

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerView.playerLayer.player = nil
        containerView.playerLayer.isHidden = true
        CATransaction.commit()
    }

    private func setStaticImageContents(_ cgImage: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerView.staticImageLayer.contentsScale = backingScaleFactor
        containerView.staticImageLayer.contents = cgImage
        CATransaction.commit()
    }

    private static func sanitizePlaybackRate(_ rate: Float) -> Float {
        guard rate.isFinite else { return 1.0 }
        return max(0.1, rate)
    }

    private static func validatedReadableFileURL(at url: URL, requireNonEmpty: Bool) -> URL? {
        guard url.isFileURL else { return nil }
        let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
        guard !resolvedURL.path.isEmpty else { return nil }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              FileManager.default.isReadableFile(atPath: resolvedURL.path) else {
            return nil
        }

        if requireNonEmpty {
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else { return nil }
        }

        return resolvedURL
    }

    private static func loadCGImage(from resolvedURL: URL) -> CGImage? {
        if let source = CGImageSourceCreateWithURL(resolvedURL as CFURL, nil),
           CGImageSourceGetCount(source) > 0 {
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
            if let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                return cgImage
            }
        }

        return NSImage(contentsOf: resolvedURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
