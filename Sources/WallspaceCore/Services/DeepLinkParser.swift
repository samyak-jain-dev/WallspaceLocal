import Foundation

public enum DeepLinkAction: Equatable, Sendable {
    case openWallpaper(UUID)
    case applyWallpaper(UUID)
}

public enum DeepLinkParser: Sendable {
    public static func parse(_ url: URL) -> DeepLinkAction? {
        let rawString = url.absoluteString
        let lowerRaw = rawString.lowercased()
        if lowerRaw.contains("..")
            || lowerRaw.contains("%2e")
            || lowerRaw.contains("%2f")
            || lowerRaw.contains("%5c")
            || rawString.contains("\\") {
            return nil
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        guard let scheme = components.scheme?.lowercased(),
              scheme == WallspaceCoreInfo.urlScheme else {
            return nil
        }

        guard components.user == nil,
              components.password == nil,
              components.port == nil,
              components.percentEncodedQuery == nil,
              components.percentEncodedFragment == nil else {
            return nil
        }

        guard let host = components.host?.lowercased(),
              let encodedHost = components.percentEncodedHost?.lowercased(),
              host == encodedHost,
              host == "wallpaper" || host == "apply" else {
            return nil
        }

        let encodedPath = components.percentEncodedPath
        guard encodedPath.hasPrefix("/"), !encodedPath.contains("%") else {
            return nil
        }

        let segment = String(encodedPath.dropFirst())
        guard !segment.isEmpty,
              !segment.contains("/"),
              segment.count == 36,
              let uuid = UUID(uuidString: segment),
              uuid.uuidString.caseInsensitiveCompare(segment) == .orderedSame else {
            return nil
        }

        switch host {
        case "wallpaper":
            return .openWallpaper(uuid)
        case "apply":
            return .applyWallpaper(uuid)
        default:
            return nil
        }
    }
}
