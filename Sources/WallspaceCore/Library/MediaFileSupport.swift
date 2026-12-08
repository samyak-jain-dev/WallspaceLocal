import Foundation

public enum MediaFileSupport: Sendable {
    public static let supportedVideoExtensions: Set<String> = ["mp4", "mov", "m4v"]
    public static let supportedImageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "webp"]

    public static func mediaKind(for url: URL) -> WallpaperMediaKind? {
        let ext = url.pathExtension.lowercased()
        if supportedVideoExtensions.contains(ext) {
            return .video
        }
        if supportedImageExtensions.contains(ext) {
            return .image
        }
        return nil
    }

    public static func defaultTitle(for url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        let spaced = stem
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
        let words = spaced.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else {
            return "Untitled"
        }
        return words.joined(separator: " ").localizedCapitalized
    }

    public static func inferredCategory(for fileURL: URL, watchedRoot: URL) -> String {
        let canonicalRootComponents = URL(fileURLWithPath: canonicalPath(for: watchedRoot), isDirectory: true).pathComponents
        let canonicalFileComponents = URL(fileURLWithPath: canonicalPath(for: fileURL), isDirectory: false).pathComponents
        if let category = immediateSubfolder(
            fileComponents: canonicalFileComponents,
            rootComponents: canonicalRootComponents
        ) {
            return category
        }

        let standardizedRootComponents = watchedRoot.standardizedFileURL.pathComponents
        let standardizedFileComponents = fileURL.standardizedFileURL.pathComponents
        if let category = immediateSubfolder(
            fileComponents: standardizedFileComponents,
            rootComponents: standardizedRootComponents
        ) {
            return category
        }

        return "Custom"
    }

    public static func canonicalPath(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func immediateSubfolder(fileComponents: [String], rootComponents: [String]) -> String? {
        guard fileComponents.count >= rootComponents.count,
              Array(fileComponents.prefix(rootComponents.count)) == rootComponents else {
            return nil
        }
        let relative = fileComponents.dropFirst(rootComponents.count)
        guard relative.count >= 2, let first = relative.first, !first.isEmpty else {
            return "Custom"
        }
        return first
    }
}
