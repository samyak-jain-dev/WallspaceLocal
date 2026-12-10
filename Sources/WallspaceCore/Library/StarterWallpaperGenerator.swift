import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

public struct StarterColorRGB: Sendable, Equatable {
    public let r: CGFloat
    public let g: CGFloat
    public let b: CGFloat

    public init(r: CGFloat, g: CGFloat, b: CGFloat) {
        self.r = r
        self.g = g
        self.b = b
    }

    func cgColor(in colorSpace: CGColorSpace, alpha: CGFloat = 1.0) -> CGColor {
        CGColor(colorSpace: colorSpace, components: [r, g, b, alpha])
            ?? CGColor(red: r, green: g, blue: b, alpha: alpha)
    }

    func blended(with other: StarterColorRGB, factor: CGFloat) -> StarterColorRGB {
        let t = max(0, min(1, factor))
        return StarterColorRGB(
            r: r + (other.r - r) * t,
            g: g + (other.g - g) * t,
            b: b + (other.b - b) * t
        )
    }
}

public struct StarterWallpaperSpec: Sendable, Equatable {
    public let slug: String
    public let title: String
    public let category: String
    public let tags: [String]
    public let isExclusive: Bool
    public let isLockscreenExclusive: Bool
    public let palette: [StarterColorRGB]

    public init(
        slug: String,
        title: String,
        category: String,
        tags: [String],
        isExclusive: Bool,
        isLockscreenExclusive: Bool,
        palette: [StarterColorRGB]
    ) {
        self.slug = slug
        self.title = title
        self.category = category
        self.tags = tags
        self.isExclusive = isExclusive
        self.isLockscreenExclusive = isLockscreenExclusive
        self.palette = palette
    }
}

public enum StarterGeneratorError: Error, Sendable, Equatable, LocalizedError {
    case invalidConfiguration
    case writerSetupFailed(String)
    case pixelBufferAllocationFailed
    case renderingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration:
            return "Invalid starter wallpaper generator configuration."
        case .writerSetupFailed(let reason):
            return "Failed to configure video writer: \(reason)"
        case .pixelBufferAllocationFailed:
            return "Failed to allocate pixel buffer for starter frame."
        case .renderingFailed(let reason):
            return "Failed to render starter wallpaper: \(reason)"
        }
    }
}

public actor StarterWallpaperGenerator {
    public static let defaultSpecs: [StarterWallpaperSpec] = [
        StarterWallpaperSpec(
            slug: "abstract-aurora-prism",
            title: "Aurora Prism",
            category: "Abstract",
            tags: ["abstract", "aurora", "gradient", "loop"],
            isExclusive: true,
            isLockscreenExclusive: false,
            palette: [
                StarterColorRGB(r: 0.05, g: 0.06, b: 0.16),
                StarterColorRGB(r: 0.10, g: 0.72, b: 0.82),
                StarterColorRGB(r: 0.58, g: 0.24, b: 0.86),
                StarterColorRGB(r: 0.95, g: 0.42, b: 0.56)
            ]
        ),
        StarterWallpaperSpec(
            slug: "nature-emerald-canopy",
            title: "Emerald Canopy",
            category: "Nature",
            tags: ["nature", "forest", "calm", "organic"],
            isExclusive: false,
            isLockscreenExclusive: true,
            palette: [
                StarterColorRGB(r: 0.03, g: 0.12, b: 0.09),
                StarterColorRGB(r: 0.11, g: 0.42, b: 0.28),
                StarterColorRGB(r: 0.38, g: 0.72, b: 0.48),
                StarterColorRGB(r: 0.92, g: 0.84, b: 0.50)
            ]
        ),
        StarterWallpaperSpec(
            slug: "minimal-warm-horizon",
            title: "Warm Horizon",
            category: "Minimal",
            tags: ["minimal", "horizon", "clean", "gradient"],
            isExclusive: false,
            isLockscreenExclusive: false,
            palette: [
                StarterColorRGB(r: 0.11, g: 0.13, b: 0.18),
                StarterColorRGB(r: 0.76, g: 0.41, b: 0.31),
                StarterColorRGB(r: 0.93, g: 0.78, b: 0.62),
                StarterColorRGB(r: 0.98, g: 0.94, b: 0.88)
            ]
        ),
        StarterWallpaperSpec(
            slug: "space-orbital-nebula",
            title: "Orbital Nebula",
            category: "Space",
            tags: ["space", "nebula", "cosmos", "stars"],
            isExclusive: true,
            isLockscreenExclusive: true,
            palette: [
                StarterColorRGB(r: 0.02, g: 0.02, b: 0.07),
                StarterColorRGB(r: 0.12, g: 0.25, b: 0.68),
                StarterColorRGB(r: 0.68, g: 0.18, b: 0.62),
                StarterColorRGB(r: 0.85, g: 0.93, b: 1.00)
            ]
        ),
        StarterWallpaperSpec(
            slug: "urban-neon-skyline",
            title: "Neon Skyline",
            category: "Urban",
            tags: ["urban", "city", "neon", "night"],
            isExclusive: true,
            isLockscreenExclusive: false,
            palette: [
                StarterColorRGB(r: 0.04, g: 0.05, b: 0.09),
                StarterColorRGB(r: 0.12, g: 0.22, b: 0.36),
                StarterColorRGB(r: 0.98, g: 0.64, b: 0.14),
                StarterColorRGB(r: 0.92, g: 0.18, b: 0.52)
            ]
        ),
        StarterWallpaperSpec(
            slug: "monochrome-kinetic-rings",
            title: "Kinetic Rings",
            category: "Monochrome",
            tags: ["monochrome", "geometric", "minimal", "contrast"],
            isExclusive: false,
            isLockscreenExclusive: true,
            palette: [
                StarterColorRGB(r: 0.04, g: 0.04, b: 0.05),
                StarterColorRGB(r: 0.18, g: 0.18, b: 0.20),
                StarterColorRGB(r: 0.62, g: 0.63, b: 0.66),
                StarterColorRGB(r: 0.94, g: 0.94, b: 0.96)
            ]
        )
    ]

    private let paths: StoragePaths
    private let metadataProbe: any MediaMetadataProbing
    private let specs: [StarterWallpaperSpec]
    private let width: Int
    private let height: Int
    private let fps: Int
    private let durationSeconds: Double
    private let logger: AppLogger?

    private var isGenerating = false
    private var generationWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        paths: StoragePaths,
        metadataProbe: any MediaMetadataProbing = MediaMetadataInspector(),
        specs: [StarterWallpaperSpec] = StarterWallpaperGenerator.defaultSpecs,
        width: Int = 1280,
        height: Int = 720,
        fps: Int = 24,
        durationSeconds: Double = 4.0,
        logger: AppLogger? = nil
    ) {
        self.paths = paths
        self.metadataProbe = metadataProbe
        self.specs = specs
        self.width = width
        self.height = height
        self.fps = fps
        self.durationSeconds = durationSeconds
        self.logger = logger
    }

    public func ensureStartersExist(
        registerIn library: LocalLibraryStore,
        forceRegenerate: Bool = false
    ) async throws -> [WallpaperItem] {
        try validateConfiguration()

        await acquireGenerationLock()
        defer { releaseGenerationLock() }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: paths.startersDirectory, withIntermediateDirectories: true)

        let timescale = Int32(fps)
        let totalFrames = max(1, Int((durationSeconds * Double(fps)).rounded()))
        var registeredItems: [WallpaperItem] = []
        registeredItems.reserveCapacity(specs.count)

        for (index, spec) in specs.enumerated() {
            try Task.checkCancellation()
            let destinationURL = paths.startersDirectory.appendingPathComponent(
                "\(spec.slug).mp4",
                isDirectory: false
            )

            if forceRegenerate || !MediaImageIO.cachedFileExists(at: destinationURL) {
                let tempURL = MediaImageIO.makeTempSiblingURL(for: destinationURL)
                defer { try? fileManager.removeItem(at: tempURL) }

                do {
                    try await renderLoopingMP4(
                        spec: spec,
                        specIndex: index,
                        to: tempURL,
                        width: width,
                        height: height,
                        timescale: timescale,
                        totalFrames: totalFrames
                    )
                    _ = try await metadataProbe.probe(url: tempURL)
                    try MediaImageIO.commitTempFile(tempURL, to: destinationURL, overwrite: forceRegenerate)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let generatorError as StarterGeneratorError {
                    await logger?.log(
                        .error,
                        category: "StarterWallpaperGenerator",
                        "Failed to generate starter \(spec.slug): \(generatorError.localizedDescription)"
                    )
                    throw generatorError
                } catch {
                    let wrapped = StarterGeneratorError.renderingFailed(error.localizedDescription)
                    await logger?.log(
                        .error,
                        category: "StarterWallpaperGenerator",
                        "Failed to generate starter \(spec.slug): \(error.localizedDescription)"
                    )
                    throw wrapped
                }
            }

            let item = try await library.registerStarter(
                fileURL: destinationURL,
                title: spec.title,
                category: spec.category,
                tags: spec.tags,
                isExclusive: spec.isExclusive,
                isLockscreenExclusive: spec.isLockscreenExclusive,
                refreshMetadata: forceRegenerate
            )
            registeredItems.append(item)
        }

        return registeredItems
    }

    private func validateConfiguration() throws {
        guard width > 0,
              height > 0,
              fps > 0,
              Int32(exactly: fps) != nil,
              durationSeconds.isFinite,
              durationSeconds > 0,
              durationSeconds * Double(fps) <= Double(Int.max) else {
            throw StarterGeneratorError.invalidConfiguration
        }

        var seenSlugs = Set<String>()
        for spec in specs {
            let slug = spec.slug
            guard !slug.isEmpty,
                  slug == slug.trimmingCharacters(in: .whitespacesAndNewlines),
                  !slug.hasPrefix("."),
                  !slug.contains("/"),
                  !slug.contains("\\"),
                  !slug.contains(".."),
                  !slug.contains("\0"),
                  !spec.palette.isEmpty,
                  seenSlugs.insert(slug).inserted else {
                throw StarterGeneratorError.invalidConfiguration
            }
        }
    }

    private func acquireGenerationLock() async {
        if isGenerating {
            await withCheckedContinuation { continuation in
                generationWaiters.append(continuation)
            }
        }
        isGenerating = true
    }

    private func releaseGenerationLock() {
        if !generationWaiters.isEmpty {
            let next = generationWaiters.removeFirst()
            next.resume()
        } else {
            isGenerating = false
        }
    }

    private nonisolated func renderLoopingMP4(
        spec: StarterWallpaperSpec,
        specIndex: Int,
        to outputURL: URL,
        width: Int,
        height: Int,
        timescale: Int32,
        totalFrames: Int
    ) async throws {
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        } catch {
            throw StarterGeneratorError.writerSetupFailed(error.localizedDescription)
        }

        let outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false

        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelBufferAttributes
        )

        guard writer.canAdd(input) else {
            throw StarterGeneratorError.writerSetupFailed("Cannot add H.264 video input to AVAssetWriter.")
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw StarterGeneratorError.writerSetupFailed(
                writer.error?.localizedDescription ?? "AVAssetWriter failed to start writing."
            )
        }
        writer.startSession(atSourceTime: .zero)

        var didFinishWriting = false
        defer {
            if !didFinishWriting, writer.status == .writing {
                writer.cancelWriting()
            }
        }

        guard let pixelBufferPool = adaptor.pixelBufferPool else {
            throw StarterGeneratorError.pixelBufferAllocationFailed
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let style = StarterGeometryStyle(category: spec.category, fallbackIndex: specIndex)

        for frameIndex in 0..<totalFrames {
            try Task.checkCancellation()

            if writer.status != .writing {
                throw StarterGeneratorError.renderingFailed(
                    writer.error?.localizedDescription ?? "AVAssetWriter stopped accepting media data."
                )
            }

            while !input.isReadyForMoreMediaData {
                if writer.status != .writing {
                    throw StarterGeneratorError.renderingFailed(
                        writer.error?.localizedDescription ?? "AVAssetWriter stopped accepting media data."
                    )
                }
                try await Task.sleep(for: .milliseconds(5))
            }

            var maybeBuffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pixelBufferPool, &maybeBuffer)
            guard status == kCVReturnSuccess, let buffer = maybeBuffer else {
                throw StarterGeneratorError.pixelBufferAllocationFailed
            }

            let phase = Double(frameIndex) / Double(totalFrames)
            let angle = 2.0 * .pi * phase

            try renderFrame(
                into: buffer,
                width: width,
                height: height,
                colorSpace: colorSpace,
                bitmapInfo: bitmapInfo,
                palette: spec.palette,
                style: style,
                phase: phase,
                angle: angle
            )

            let presentationTime = CMTime(value: Int64(frameIndex), timescale: timescale)
            guard adaptor.append(buffer, withPresentationTime: presentationTime) else {
                throw StarterGeneratorError.renderingFailed(
                    writer.error?.localizedDescription ?? "Failed to append frame \(frameIndex)."
                )
            }
        }

        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(totalFrames), timescale: timescale))
        await writer.finishWriting()
        didFinishWriting = true

        guard writer.status == .completed else {
            throw StarterGeneratorError.renderingFailed(
                writer.error?.localizedDescription ?? "AVAssetWriter finished with status \(writer.status.rawValue)."
            )
        }
    }

    private nonisolated func renderFrame(
        into pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace,
        bitmapInfo: UInt32,
        palette: [StarterColorRGB],
        style: StarterGeometryStyle,
        phase: Double,
        angle: Double
    ) throws {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
            throw StarterGeneratorError.pixelBufferAllocationFailed
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer),
              let context = CGContext(
                  data: baseAddress,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                  space: colorSpace,
                  bitmapInfo: bitmapInfo
              ) else {
            throw StarterGeneratorError.renderingFailed("Unable to create CGContext for CVPixelBuffer.")
        }

        let bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        StarterSceneRenderer.draw(
            in: context,
            bounds: bounds,
            colorSpace: colorSpace,
            palette: palette,
            style: style,
            phase: phase,
            angle: angle
        )
    }
}

private enum StarterGeometryStyle {
    case abstract
    case nature
    case minimal
    case space
    case urban
    case monochrome

    init(category: String, fallbackIndex: Int) {
        switch category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "abstract": self = .abstract
        case "nature": self = .nature
        case "minimal": self = .minimal
        case "space": self = .space
        case "urban": self = .urban
        case "monochrome": self = .monochrome
        default:
            let all: [StarterGeometryStyle] = [.abstract, .nature, .minimal, .space, .urban, .monochrome]
            self = all[abs(fallbackIndex) % all.count]
        }
    }
}

private enum StarterSceneRenderer {
    static func draw(
        in context: CGContext,
        bounds: CGRect,
        colorSpace: CGColorSpace,
        palette: [StarterColorRGB],
        style: StarterGeometryStyle,
        phase: Double,
        angle: Double
    ) {
        let c0 = color(at: 0, in: palette)
        let c1 = color(at: 1, in: palette)
        let c2 = color(at: 2, in: palette)
        let c3 = color(at: 3, in: palette)

        switch style {
        case .abstract:
            drawLinearBackdrop(in: context, bounds: bounds, colorSpace: colorSpace, top: c0, bottom: c2.blended(with: c0, factor: 0.6), angle: angle)
            drawGlowOrb(in: context, bounds: bounds, colorSpace: colorSpace, color: c1, center: CGPoint(x: bounds.width * (0.35 + 0.18 * CGFloat(cos(angle))), y: bounds.height * (0.62 + 0.15 * CGFloat(sin(angle)))), radius: bounds.width * 0.42, alpha: 0.48)
            drawGlowOrb(in: context, bounds: bounds, colorSpace: colorSpace, color: c3, center: CGPoint(x: bounds.width * (0.68 - 0.16 * CGFloat(sin(angle))), y: bounds.height * (0.38 + 0.14 * CGFloat(cos(angle)))), radius: bounds.width * 0.36, alpha: 0.42)
            for layer in 0..<3 {
                let harmonic = Double(layer + 1)
                let waveColor = layer % 2 == 0 ? c1 : c3
                drawSinusoidalWave(
                    in: context,
                    bounds: bounds,
                    colorSpace: colorSpace,
                    color: waveColor,
                    alpha: 0.24 - CGFloat(layer) * 0.04,
                    baselineRatio: 0.34 + CGFloat(layer) * 0.16,
                    amplitudeRatio: 0.09,
                    cycles: 1.5 + CGFloat(layer) * 0.5,
                    phaseAngle: angle * harmonic + Double(layer) * 1.1
                )
            }

        case .nature:
            drawLinearBackdrop(in: context, bounds: bounds, colorSpace: colorSpace, top: c0, bottom: c1, angle: angle)
            drawGlowOrb(in: context, bounds: bounds, colorSpace: colorSpace, color: c3, center: CGPoint(x: bounds.width * (0.5 + 0.08 * CGFloat(sin(angle))), y: bounds.height * 0.82), radius: bounds.width * 0.5, alpha: 0.26 + 0.08 * CGFloat(cos(angle)))
            for ray in 0..<4 {
                let sway = CGFloat(sin(angle + Double(ray) * 0.9)) * bounds.width * 0.04
                let xTop = bounds.width * (0.18 + CGFloat(ray) * 0.22) + sway
                let path = CGMutablePath()
                path.move(to: CGPoint(x: xTop, y: bounds.height))
                path.addLine(to: CGPoint(x: xTop + bounds.width * 0.08, y: bounds.height))
                path.addLine(to: CGPoint(x: xTop + bounds.width * 0.24, y: 0))
                path.addLine(to: CGPoint(x: xTop + bounds.width * 0.04, y: 0))
                path.closeSubpath()
                let pulse = 0.06 + 0.04 * CGFloat(0.5 + 0.5 * sin(angle * 2.0 + Double(ray)))
                context.setFillColor(c3.cgColor(in: colorSpace, alpha: pulse))
                context.addPath(path)
                context.fillPath()
            }
            for ridge in 0..<3 {
                let shade = ridge == 0 ? c2 : (ridge == 1 ? c1 : c0)
                drawSinusoidalWave(
                    in: context,
                    bounds: bounds,
                    colorSpace: colorSpace,
                    color: shade,
                    alpha: 0.72,
                    baselineRatio: 0.42 - CGFloat(ridge) * 0.11,
                    amplitudeRatio: 0.055,
                    cycles: 1.0 + CGFloat(ridge) * 0.6,
                    phaseAngle: angle + Double(ridge) * 1.7
                )
            }
            for idx in 0..<12 {
                let seed = Double(idx) * 1.37
                let cx = bounds.width * (0.1 + 0.8 * CGFloat(0.5 + 0.5 * sin(seed * 2.1 + angle)))
                let cy = bounds.height * (0.15 + 0.7 * CGFloat(0.5 + 0.5 * cos(seed * 1.7 + angle * 2.0)))
                let alpha = 0.25 + 0.45 * CGFloat(0.5 + 0.5 * sin(angle * 2.0 + seed))
                drawGlowOrb(in: context, bounds: bounds, colorSpace: colorSpace, color: c3, center: CGPoint(x: cx, y: cy), radius: bounds.height * 0.025, alpha: alpha)
            }

        case .minimal:
            let shift = 0.08 * CGFloat(sin(angle))
            drawLinearBackdrop(in: context, bounds: bounds, colorSpace: colorSpace, top: c0, bottom: c2, angle: angle)
            let center = CGPoint(x: bounds.midX, y: bounds.height * (0.44 + shift * 0.4))
            drawGlowOrb(in: context, bounds: bounds, colorSpace: colorSpace, color: c1, center: center, radius: bounds.width * (0.42 + 0.05 * CGFloat(cos(angle))), alpha: 0.68)
            drawGlowOrb(in: context, bounds: bounds, colorSpace: colorSpace, color: c3, center: center, radius: bounds.height * (0.28 + 0.03 * CGFloat(sin(angle))), alpha: 0.46)
            for ring in 1...3 {
                let radius = bounds.height * (0.18 + CGFloat(ring) * 0.11 + 0.02 * CGFloat(sin(angle + Double(ring))))
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                context.setStrokeColor(c3.cgColor(in: colorSpace, alpha: 0.22 - CGFloat(ring) * 0.04))
                context.setLineWidth(max(1.5, bounds.height * 0.004))
                context.strokeEllipse(in: rect)
            }
            context.setFillColor(c0.cgColor(in: colorSpace, alpha: 0.82))
            context.fill(CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height * (0.28 + shift * 0.25)))

        case .space:
            drawRadialBackdrop(in: context, bounds: bounds, colorSpace: colorSpace, inner: c1.blended(with: c0, factor: 0.45), outer: c0)
            drawGlowOrb(in: context, bounds: bounds, colorSpace: colorSpace, color: c2, center: CGPoint(x: bounds.width * (0.45 + 0.12 * CGFloat(cos(angle))), y: bounds.height * (0.55 + 0.10 * CGFloat(sin(angle)))), radius: bounds.width * 0.44, alpha: 0.42)
            drawGlowOrb(in: context, bounds: bounds, colorSpace: colorSpace, color: c1, center: CGPoint(x: bounds.width * (0.62 - 0.10 * CGFloat(sin(angle))), y: bounds.height * (0.42 + 0.08 * CGFloat(cos(angle)))), radius: bounds.width * 0.34, alpha: 0.36)

            for idx in 0..<32 {
                let seed = Double(idx + 1) * 2.13
                let baseX = sin(seed * 12.9898) * 0.5 + 0.5
                let baseY = cos(seed * 78.233) * 0.5 + 0.5
                let x = bounds.width * CGFloat(baseX) + CGFloat(cos(angle + seed)) * 2.5
                let y = bounds.height * CGFloat(baseY) + CGFloat(sin(angle + seed)) * 2.5
                let scaleFactor = 0.6 + 0.6 * CGFloat(idx % 3)
                let size = max(1.2, bounds.height * 0.005 * scaleFactor)
                let alpha = 0.25 + 0.7 * CGFloat(0.5 + 0.5 * sin(angle * 2.0 + seed))
                context.setFillColor(c3.cgColor(in: colorSpace, alpha: alpha))
                context.fillEllipse(in: CGRect(x: x, y: y, width: size, height: size))
            }

            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            for ring in 0..<2 {
                context.saveGState()
                context.translateBy(x: center.x, y: center.y)
                let tilt = (ring == 0 ? 0.32 : -0.28) + 0.08 * sin(angle)
                context.rotate(by: CGFloat(tilt))
                let rx = bounds.width * (ring == 0 ? 0.34 : 0.26)
                let ry = bounds.height * (ring == 0 ? 0.18 : 0.13)
                context.setStrokeColor(c3.cgColor(in: colorSpace, alpha: 0.32))
                context.setLineWidth(max(1.5, bounds.height * 0.004))
                context.strokeEllipse(in: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2))

                let nodeAngle = ring == 0 ? angle : -angle
                let nx = rx * CGFloat(cos(nodeAngle))
                let ny = ry * CGFloat(sin(nodeAngle))
                drawGlowOrb(in: context, bounds: bounds, colorSpace: colorSpace, color: c3, center: CGPoint(x: nx, y: ny), radius: bounds.height * 0.045, alpha: 0.85)
                context.restoreGState()
            }

        case .urban:
            drawLinearBackdrop(in: context, bounds: bounds, colorSpace: colorSpace, top: c0, bottom: c1, angle: angle)
            let horizonY = bounds.height * 0.34
            let towerCount = 14
            let towerWidth = bounds.width / CGFloat(towerCount)
            for idx in 0..<towerCount {
                let heightRatio = 0.20 + 0.38 * CGFloat(0.5 + 0.5 * sin(Double(idx) * 1.45))
                let rect = CGRect(
                    x: CGFloat(idx) * towerWidth + 1,
                    y: horizonY,
                    width: max(2, towerWidth - 2),
                    height: bounds.height * heightRatio
                )
                context.setFillColor(c0.blended(with: c1, factor: 0.3).cgColor(in: colorSpace, alpha: 0.92))
                context.fill(rect)

                let accent = idx % 2 == 0 ? c2 : c3
                let glowAlpha = 0.35 + 0.45 * CGFloat(0.5 + 0.5 * sin(angle * 2.0 + Double(idx) * 0.7))
                context.setFillColor(accent.cgColor(in: colorSpace, alpha: glowAlpha))
                context.fill(CGRect(x: rect.minX + 2, y: rect.maxY - max(2, bounds.height * 0.015), width: max(1, rect.width - 4), height: max(2, bounds.height * 0.012)))
            }

            context.setFillColor(c0.cgColor(in: colorSpace, alpha: 0.96))
            context.fill(CGRect(x: 0, y: 0, width: bounds.width, height: horizonY))

            for lane in 0..<5 {
                let wrap = (phase + Double(lane) * 0.21).truncatingRemainder(dividingBy: 1.0)
                let streakWidth = bounds.width * 0.24
                let x = CGFloat(wrap) * (bounds.width + streakWidth) - streakWidth
                let y = horizonY * (0.18 + CGFloat(lane) * 0.16)
                let laneColor = lane % 2 == 0 ? c2 : c3
                context.setFillColor(laneColor.cgColor(in: colorSpace, alpha: 0.75))
                context.fill(CGRect(x: x, y: y, width: streakWidth, height: max(2, bounds.height * 0.012)))
            }

        case .monochrome:
            drawRadialBackdrop(in: context, bounds: bounds, colorSpace: colorSpace, inner: c1, outer: c0)
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let maxRadius = min(bounds.width, bounds.height) * 0.46
            for ring in 0..<7 {
                let ratio = CGFloat(ring + 1) / 7.0
                let pulse = 1.0 + 0.03 * CGFloat(sin(angle + Double(ring) * 0.6))
                let radius = maxRadius * ratio * pulse
                let lineWidth = max(1.5, bounds.height * 0.008 * (1.1 - ratio * 0.5))
                let ringColor = ring % 2 == 0 ? c3 : c2
                let start = CGFloat(angle * (ring % 2 == 0 ? 1.0 : -1.0) + Double(ring) * 0.8)
                let end = start + .pi * (1.2 + 0.25 * CGFloat(cos(angle + Double(ring))))
                context.setStrokeColor(ringColor.cgColor(in: colorSpace, alpha: 0.78 - ratio * 0.28))
                context.setLineWidth(lineWidth)
                context.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
                context.strokePath()
            }
            drawGlowOrb(in: context, bounds: bounds, colorSpace: colorSpace, color: c3, center: center, radius: maxRadius * 0.22, alpha: 0.25 + 0.12 * CGFloat(cos(angle)))
        }
    }

    private static func color(at index: Int, in palette: [StarterColorRGB]) -> StarterColorRGB {
        palette[index % palette.count]
    }

    private static func drawLinearBackdrop(
        in context: CGContext,
        bounds: CGRect,
        colorSpace: CGColorSpace,
        top: StarterColorRGB,
        bottom: StarterColorRGB,
        angle: Double
    ) {
        let colors = [top.cgColor(in: colorSpace), bottom.cgColor(in: colorSpace)] as CFArray
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) else {
            context.setFillColor(top.cgColor(in: colorSpace))
            context.fill(bounds)
            return
        }
        let drift = bounds.width * 0.15 * CGFloat(sin(angle))
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: bounds.midX + drift, y: bounds.maxY),
            end: CGPoint(x: bounds.midX - drift, y: bounds.minY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    private static func drawRadialBackdrop(
        in context: CGContext,
        bounds: CGRect,
        colorSpace: CGColorSpace,
        inner: StarterColorRGB,
        outer: StarterColorRGB
    ) {
        let colors = [inner.cgColor(in: colorSpace), outer.cgColor(in: colorSpace)] as CFArray
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) else {
            context.setFillColor(outer.cgColor(in: colorSpace))
            context.fill(bounds)
            return
        }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = hypot(bounds.width, bounds.height) * 0.55
        context.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: radius,
            options: [.drawsAfterEndLocation]
        )
    }

    private static func drawGlowOrb(
        in context: CGContext,
        bounds: CGRect,
        colorSpace: CGColorSpace,
        color: StarterColorRGB,
        center: CGPoint,
        radius: CGFloat,
        alpha: CGFloat
    ) {
        let colors = [
            color.cgColor(in: colorSpace, alpha: alpha),
            color.cgColor(in: colorSpace, alpha: 0)
        ] as CFArray
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) else {
            return
        }
        context.saveGState()
        context.clip(to: bounds)
        context.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: max(1, radius),
            options: []
        )
        context.restoreGState()
    }

    private static func drawSinusoidalWave(
        in context: CGContext,
        bounds: CGRect,
        colorSpace: CGColorSpace,
        color: StarterColorRGB,
        alpha: CGFloat,
        baselineRatio: CGFloat,
        amplitudeRatio: CGFloat,
        cycles: CGFloat,
        phaseAngle: Double
    ) {
        let path = CGMutablePath()
        let steps = 28
        let baseline = bounds.height * baselineRatio
        let amplitude = bounds.height * amplitudeRatio

        path.move(to: CGPoint(x: 0, y: 0))
        for step in 0...steps {
            let progress = CGFloat(step) / CGFloat(steps)
            let x = bounds.width * progress
            let theta = Double(progress * cycles) * 2.0 * .pi + phaseAngle
            let y = baseline + amplitude * CGFloat(sin(theta))
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addLine(to: CGPoint(x: bounds.width, y: 0))
        path.closeSubpath()

        context.setFillColor(color.cgColor(in: colorSpace, alpha: alpha))
        context.addPath(path)
        context.fillPath()
    }
}
