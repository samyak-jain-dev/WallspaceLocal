import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO

public enum MediaPipelineError: Error, Sendable, Equatable, LocalizedError {
    case unsupportedMediaType(URL)
    case missingVideoTrack(URL)
    case unreadableImage(URL)
    case thumbnailGenerationFailed(URL)
    case exportSessionUnavailable(URL)
    case exportFailed(URL, String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedMediaType(let url):
            return "Unsupported media type at \(url.path)"
        case .missingVideoTrack(let url):
            return "Missing or invalid video track at \(url.path)"
        case .unreadableImage(let url):
            return "Unreadable image at \(url.path)"
        case .thumbnailGenerationFailed(let url):
            return "Failed to generate thumbnail for \(url.path)"
        case .exportSessionUnavailable(let url):
            return "Export session unavailable for \(url.path)"
        case .exportFailed(let url, let message):
            return "Export failed for \(url.path): \(message)"
        }
    }
}

public struct MediaMetadataInspector: MediaMetadataProbing, Sendable {
    public init() {}

    public func probe(url: URL) async throws -> WallpaperMetadata {
        guard let mediaKind = MediaFileSupport.mediaKind(for: url) else {
            throw MediaPipelineError.unsupportedMediaType(url)
        }

        let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
        let fileSizeBytes = readFileSizeBytes(at: resolvedURL)

        switch mediaKind {
        case .video:
            return try await probeVideo(originalURL: url, resolvedURL: resolvedURL, fileSizeBytes: fileSizeBytes)
        case .image:
            return try probeImage(originalURL: url, resolvedURL: resolvedURL, fileSizeBytes: fileSizeBytes)
        }
    }

    private func probeVideo(
        originalURL: URL,
        resolvedURL: URL,
        fileSizeBytes: Int64
    ) async throws -> WallpaperMetadata {
        guard fileSizeBytes > 0, FileManager.default.fileExists(atPath: resolvedURL.path) else {
            throw MediaPipelineError.missingVideoTrack(originalURL)
        }

        let asset = AVURLAsset(url: resolvedURL)
        let tracks: [AVAssetTrack]
        let duration: CMTime
        do {
            (tracks, duration) = try await asset.load(.tracks, .duration)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MediaPipelineError.missingVideoTrack(originalURL)
        }

        guard let videoTrack = tracks.first(where: { $0.mediaType == .video }) else {
            throw MediaPipelineError.missingVideoTrack(originalURL)
        }

        let naturalSize: CGSize
        let preferredTransform: CGAffineTransform
        let nominalFrameRate: Float
        let minFrameDuration: CMTime
        let formatDescriptions: [CMFormatDescription]
        do {
            (naturalSize, preferredTransform, nominalFrameRate, minFrameDuration, formatDescriptions) = try await videoTrack.load(
                .naturalSize,
                .preferredTransform,
                .nominalFrameRate,
                .minFrameDuration,
                .formatDescriptions
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MediaPipelineError.missingVideoTrack(originalURL)
        }

        guard let (width, height) = Self.validatedDimensions(
            naturalSize: naturalSize,
            preferredTransform: preferredTransform
        ) else {
            throw MediaPipelineError.missingVideoTrack(originalURL)
        }

        let rawDuration = CMTimeGetSeconds(duration)
        let durationSeconds: Double? = (rawDuration.isFinite && rawDuration > 0) ? rawDuration : nil

        let rawFPS = Double(nominalFrameRate)
        let minFrameSeconds = CMTimeGetSeconds(minFrameDuration)
        let fps: Double?
        if rawFPS.isFinite && rawFPS > 0 {
            fps = rawFPS
        } else if minFrameDuration.isValid, minFrameSeconds.isFinite, minFrameSeconds > 0 {
            fps = 1.0 / minFrameSeconds
        } else {
            fps = nil
        }

        let codec: String? = formatDescriptions.first.flatMap { description in
            fourCCString(CMFormatDescriptionGetMediaSubType(description))
        }

        return WallpaperMetadata(
            width: width,
            height: height,
            fps: fps,
            durationSeconds: durationSeconds,
            fileSizeBytes: fileSizeBytes,
            codec: codec
        )
    }

    private func probeImage(
        originalURL: URL,
        resolvedURL: URL,
        fileSizeBytes: Int64
    ) throws -> WallpaperMetadata {
        guard fileSizeBytes > 0,
              FileManager.default.fileExists(atPath: resolvedURL.path),
              let source = CGImageSourceCreateWithURL(resolvedURL as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw MediaPipelineError.unreadableImage(originalURL)
        }

        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let rawWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let rawHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            if rawWidth > 0, rawHeight > 0 {
                let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                let swapsAxes = (5...8).contains(orientation)
                return WallpaperMetadata(
                    width: swapsAxes ? rawHeight : rawWidth,
                    height: swapsAxes ? rawWidth : rawHeight,
                    fps: nil,
                    durationSeconds: nil,
                    fileSizeBytes: fileSizeBytes,
                    codec: nil
                )
            }
        }

        if let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width > 0, image.height > 0 {
            return WallpaperMetadata(
                width: image.width,
                height: image.height,
                fps: nil,
                durationSeconds: nil,
                fileSizeBytes: fileSizeBytes,
                codec: nil
            )
        }

        throw MediaPipelineError.unreadableImage(originalURL)
    }

    static func validatedDimensions(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform
    ) -> (width: Int, height: Int)? {
        guard naturalSize.width.isFinite,
              naturalSize.height.isFinite,
              preferredTransform.a.isFinite,
              preferredTransform.b.isFinite,
              preferredTransform.c.isFinite,
              preferredTransform.d.isFinite else {
            return nil
        }

        let transformedRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let rawWidth = abs(transformedRect.width).rounded()
        let rawHeight = abs(transformedRect.height).rounded()
        guard transformedRect.width.isFinite,
              transformedRect.height.isFinite,
              rawWidth.isFinite,
              rawHeight.isFinite,
              rawWidth > 0,
              rawHeight > 0,
              rawWidth < CGFloat(Int.max),
              rawHeight < CGFloat(Int.max) else {
            return nil
        }

        return (Int(rawWidth), Int(rawHeight))
    }

    private func readFileSizeBytes(at url: URL) -> Int64 {
        if let resourceSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init),
           resourceSize > 0 {
            return resourceSize
        }
        if let attrSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value {
            return attrSize
        }
        return 0
    }

    private func fourCCString(_ code: FourCharCode) -> String? {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }),
              let raw = String(bytes: bytes, encoding: .ascii)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }
}
