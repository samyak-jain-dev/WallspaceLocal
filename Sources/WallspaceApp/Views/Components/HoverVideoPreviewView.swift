import AppKit
import AVFoundation
import QuartzCore
import SwiftUI

struct HoverVideoPreviewView: NSViewRepresentable {
    let url: URL
    let isPlaying: Bool
    var playbackRate: Float = 1.0
    var isMuted: Bool = true
    var volume: Float = 0.0
    var videoGravity: AVLayerVideoGravity = .resizeAspectFill

    func makeNSView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView(frame: .zero)
        view.update(
            url: url,
            isPlaying: isPlaying,
            playbackRate: playbackRate,
            isMuted: isMuted,
            volume: volume,
            videoGravity: videoGravity
        )
        return view
    }

    func updateNSView(_ nsView: PreviewContainerView, context: Context) {
        nsView.update(
            url: url,
            isPlaying: isPlaying,
            playbackRate: playbackRate,
            isMuted: isMuted,
            volume: volume,
            videoGravity: videoGravity
        )
    }

    static func dismantleNSView(_ nsView: PreviewContainerView, coordinator: ()) {
        nsView.teardownPlayer()
    }
}

@MainActor
final class PreviewContainerView: NSView {
    private let playerLayer = AVPlayerLayer()
    private var queuePlayer: AVQueuePlayer?
    private var playerLooper: AVPlayerLooper?
    private var activeURL: URL?

    var hasActivePlayer: Bool {
        queuePlayer != nil && playerLooper != nil
    }

    var activePlayerRate: Float? {
        queuePlayer?.rate
    }

    var isPlayerMuted: Bool? {
        queuePlayer?.isMuted
    }

    var playerVolume: Float? {
        queuePlayer?.volume
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let rootLayer = CALayer()
        rootLayer.backgroundColor = NSColor.black.cgColor
        self.layer = rootLayer
        self.wantsLayer = true

        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.masksToBounds = true
        playerLayer.isHidden = true
        rootLayer.addSublayer(playerLayer)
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

    func update(
        url: URL,
        isPlaying: Bool,
        playbackRate: Float,
        isMuted: Bool,
        volume: Float,
        videoGravity: AVLayerVideoGravity
    ) {
        playerLayer.videoGravity = videoGravity

        guard isPlaying else {
            teardownPlayer()
            return
        }

        guard let resolvedURL = validatedReadableVideoURL(at: url) else {
            teardownPlayer()
            return
        }

        let rate = sanitizeRate(playbackRate)
        let clampedVolume = sanitizeVolume(volume)

        if activeURL != resolvedURL || queuePlayer == nil {
            teardownPlayer()

            let asset = AVURLAsset(url: resolvedURL)
            let templateItem = AVPlayerItem(asset: asset)
            let player = AVQueuePlayer()
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.actionAtItemEnd = .none
            player.isMuted = isMuted
            player.volume = clampedVolume

            let looper = AVPlayerLooper(player: player, templateItem: templateItem)

            self.queuePlayer = player
            self.playerLooper = looper
            self.activeURL = resolvedURL

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.player = player
            playerLayer.isHidden = false
            CATransaction.commit()

            player.rate = rate
        } else if let player = queuePlayer {
            player.isMuted = isMuted
            player.volume = clampedVolume
            if abs(player.rate - rate) > 0.001 {
                player.rate = rate
            }
        }
    }

    func teardownPlayer() {
        playerLooper?.disableLooping()
        playerLooper = nil

        queuePlayer?.pause()
        queuePlayer?.removeAllItems()
        queuePlayer = nil
        activeURL = nil

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.player = nil
        playerLayer.isHidden = true
        CATransaction.commit()
    }

    private func synchronizeLayerGeometry() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        playerLayer.contentsScale = window?.backingScaleFactor ?? 2.0
        CATransaction.commit()
    }

    private func sanitizeRate(_ rate: Float) -> Float {
        guard rate.isFinite else { return 1.0 }
        return max(0.1, rate)
    }

    private func sanitizeVolume(_ volume: Float) -> Float {
        guard volume.isFinite else { return 0.0 }
        return max(0.0, min(1.0, volume))
    }

    private func validatedReadableVideoURL(at url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              ((attrs[.size] as? NSNumber)?.int64Value ?? 0) > 0 else {
            return nil
        }
        return resolvedURL
    }
}
