import AVFoundation
import Foundation
import UniformTypeIdentifiers

public actor VideoConversionService {
    private let paths: StoragePaths
    private let logger: AppLogger?

    public init(paths: StoragePaths, logger: AppLogger? = nil) {
        self.paths = paths
        self.logger = logger
    }

    public func prepareLockScreenAsset(for item: WallpaperItem) async throws -> URL {
        let sourceURL = URL(fileURLWithPath: item.filePath)

        switch item.mediaKind {
        case .video:
            let destinationURL = paths.preparedLockScreenDirectory.appendingPathComponent(
                "\(item.id.uuidString).mov",
                isDirectory: false
            )
            if MediaImageIO.cachedFileExists(at: destinationURL) {
                return destinationURL
            }
            return try await exportVideoToMov(sourceURL: sourceURL, destinationURL: destinationURL)

        case .image:
            let destinationURL = paths.preparedLockScreenDirectory.appendingPathComponent(
                "\(item.id.uuidString).png",
                isDirectory: false
            )
            if MediaImageIO.cachedFileExists(at: destinationURL) {
                return destinationURL
            }
            return try await exportImageToPNG(sourceURL: sourceURL, destinationURL: destinationURL)
        }
    }

    private func exportImageToPNG(sourceURL: URL, destinationURL: URL) async throws -> URL {
        let resolvedURL = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        guard let cgImage = MediaImageIO.loadCGImage(from: resolvedURL, maxDimension: nil) else {
            let error = MediaPipelineError.unreadableImage(sourceURL)
            await logger?.log(
                .error,
                category: "VideoConversionService",
                "Failed to prepare lock screen image for \(sourceURL.lastPathComponent): \(error.localizedDescription)"
            )
            throw error
        }

        do {
            try MediaImageIO.writeCGImageAtomically(
                cgImage,
                to: destinationURL,
                type: .png,
                sourceURL: sourceURL
            )
            return destinationURL
        } catch {
            let wrapped = MediaPipelineError.exportFailed(sourceURL, error.localizedDescription)
            await logger?.log(
                .error,
                category: "VideoConversionService",
                "Failed to write lock screen PNG for \(sourceURL.lastPathComponent): \(error.localizedDescription)"
            )
            throw wrapped
        }
    }

    private func exportVideoToMov(sourceURL: URL, destinationURL: URL) async throws -> URL {
        let resolvedURL = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
            throw MediaPipelineError.missingVideoTrack(sourceURL)
        }

        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        do {
            try await runVideoExport(sourceURL: sourceURL, resolvedURL: resolvedURL, destinationURL: destinationURL)
            return destinationURL
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            await logger?.log(
                .error,
                category: "VideoConversionService",
                "Failed to prepare lock screen asset for \(sourceURL.lastPathComponent): \(error.localizedDescription)"
            )
            throw error
        }
    }

    private nonisolated func runVideoExport(
        sourceURL: URL,
        resolvedURL: URL,
        destinationURL: URL
    ) async throws {
        let asset = AVURLAsset(url: resolvedURL)
        let tracks: [AVAssetTrack]
        do {
            tracks = try await asset.load(.tracks)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MediaPipelineError.missingVideoTrack(sourceURL)
        }
        guard tracks.contains(where: { $0.mediaType == .video }) else {
            throw MediaPipelineError.missingVideoTrack(sourceURL)
        }

        let candidatePresets = [AVAssetExportPresetHEVCHighestQuality, AVAssetExportPresetHighestQuality]
        var compatiblePresets: [String] = []
        for preset in candidatePresets {
            try Task.checkCancellation()
            if await AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: .mov) {
                compatiblePresets.append(preset)
            }
        }
        guard !compatiblePresets.isEmpty else {
            throw MediaPipelineError.exportSessionUnavailable(sourceURL)
        }

        var lastError: Error?
        for preset in compatiblePresets {
            try Task.checkCancellation()
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
                continue
            }
            session.shouldOptimizeForNetworkUse = true

            let tempURL = MediaImageIO.makeTempSiblingURL(for: destinationURL)
            defer { try? FileManager.default.removeItem(at: tempURL) }

            do {
                try await session.export(to: tempURL, as: .mov)
                try MediaImageIO.commitTempFile(tempURL, to: destinationURL)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        if let lastError {
            throw MediaPipelineError.exportFailed(sourceURL, lastError.localizedDescription)
        }
        throw MediaPipelineError.exportSessionUnavailable(sourceURL)
    }
}
