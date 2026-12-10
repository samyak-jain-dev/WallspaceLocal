import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MediaImageIO {
    static func cachedFileExists(at url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attrs[.type] as? FileAttributeType,
              type == .typeRegular else {
            return false
        }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return size > 0
    }

    static func loadCGImage(from imageURL: URL, maxDimension: Int?) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }

        if let maxDimension {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, maxDimension)
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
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

        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func writeCGImageAtomically(
        _ cgImage: CGImage,
        to destinationURL: URL,
        type: UTType,
        jpegQuality: CGFloat = 0.85,
        sourceURL: URL
    ) throws {
        let fileManager = FileManager.default
        let directory = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let tempURL = makeTempSiblingURL(for: destinationURL)
        defer { try? fileManager.removeItem(at: tempURL) }

        guard let destination = CGImageDestinationCreateWithURL(
            tempURL as CFURL,
            type.identifier as CFString,
            1,
            nil
        ) else {
            throw MediaPipelineError.thumbnailGenerationFailed(sourceURL)
        }

        let properties: CFDictionary? = (type == .jpeg)
            ? ([kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
            : nil
        CGImageDestinationAddImage(destination, cgImage, properties)
        guard CGImageDestinationFinalize(destination) else {
            throw MediaPipelineError.thumbnailGenerationFailed(sourceURL)
        }

        try commitTempFile(tempURL, to: destinationURL)
    }

    static func makeTempSiblingURL(for destinationURL: URL) -> URL {
        let ext = destinationURL.pathExtension
        let suffix = ext.isEmpty ? "tmp" : "tmp.\(ext)"
        return destinationURL.deletingLastPathComponent().appendingPathComponent(
            ".\(destinationURL.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).\(suffix)",
            isDirectory: false
        )
    }

    static func commitTempFile(_ tempURL: URL, to destinationURL: URL, overwrite: Bool = false) throws {
        let fileManager = FileManager.default
        if let attrs = try? fileManager.attributesOfItem(atPath: destinationURL.path) {
            let type = attrs[.type] as? FileAttributeType
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            if !overwrite, type == .typeRegular, size > 0 {
                return
            }
            if type != .typeRegular {
                try fileManager.removeItem(at: destinationURL)
            } else {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: tempURL)
                return
            }
        }

        do {
            try fileManager.moveItem(at: tempURL, to: destinationURL)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            if !overwrite, cachedFileExists(at: destinationURL) {
                return
            }
            if let attrs = try? fileManager.attributesOfItem(atPath: destinationURL.path),
               (attrs[.type] as? FileAttributeType) != .typeRegular {
                try fileManager.removeItem(at: destinationURL)
                try fileManager.moveItem(at: tempURL, to: destinationURL)
            } else {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: tempURL)
            }
        }
    }
}

public actor ThumbnailGenerator {
    private let paths: StoragePaths

    public init(paths: StoragePaths) {
        self.paths = paths
    }

    public func thumbnailURL(for item: WallpaperItem, maxDimension: CGFloat = 640) async throws -> URL {
        let sourceURL = URL(fileURLWithPath: item.filePath)
        guard maxDimension.isFinite,
              maxDimension > 0,
              maxDimension < CGFloat(Int.max) else {
            throw MediaPipelineError.thumbnailGenerationFailed(sourceURL)
        }

        let clampedDimension = max(1, Int(maxDimension))
        let destinationURL = paths.thumbnailsDirectory.appendingPathComponent(
            "\(item.id.uuidString)-\(clampedDimension).jpg",
            isDirectory: false
        )

        if MediaImageIO.cachedFileExists(at: destinationURL) {
            return destinationURL
        }

        let cgImage = try await extractCGImage(
            for: item.mediaKind,
            sourceURL: sourceURL,
            maxDimension: clampedDimension
        )
        try MediaImageIO.writeCGImageAtomically(
            cgImage,
            to: destinationURL,
            type: .jpeg,
            sourceURL: sourceURL
        )
        return destinationURL
    }

    public func staticFrameURL(for item: WallpaperItem) async throws -> URL {
        let destinationURL = paths.staticFramesDirectory.appendingPathComponent(
            "\(item.id.uuidString).png",
            isDirectory: false
        )

        if MediaImageIO.cachedFileExists(at: destinationURL) {
            return destinationURL
        }

        let sourceURL = URL(fileURLWithPath: item.filePath)
        let cgImage = try await extractCGImage(
            for: item.mediaKind,
            sourceURL: sourceURL,
            maxDimension: nil
        )
        try MediaImageIO.writeCGImageAtomically(
            cgImage,
            to: destinationURL,
            type: .png,
            sourceURL: sourceURL
        )
        return destinationURL
    }

    private nonisolated func extractCGImage(
        for mediaKind: WallpaperMediaKind,
        sourceURL: URL,
        maxDimension: Int?
    ) async throws -> CGImage {
        let resolvedURL = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
            throw MediaPipelineError.thumbnailGenerationFailed(sourceURL)
        }

        switch mediaKind {
        case .image:
            guard let image = MediaImageIO.loadCGImage(from: resolvedURL, maxDimension: maxDimension) else {
                throw MediaPipelineError.thumbnailGenerationFailed(sourceURL)
            }
            return image

        case .video:
            let asset = AVURLAsset(url: resolvedURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .positiveInfinity
            generator.requestedTimeToleranceAfter = .positiveInfinity
            if let maxDimension {
                let dimension = CGFloat(maxDimension)
                generator.maximumSize = CGSize(width: dimension, height: dimension)
            }
            do {
                let (cgImage, _) = try await generator.image(at: .zero)
                return cgImage
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw MediaPipelineError.thumbnailGenerationFailed(sourceURL)
            }
        }
    }
}
