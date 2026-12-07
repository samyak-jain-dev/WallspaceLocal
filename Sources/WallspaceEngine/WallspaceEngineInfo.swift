import Foundation
import WallspaceCore

public enum WallspaceEngineInfo: Sendable {
    public static let engineVersion = "0.1.0"
    public static var coreBundleIdentifier: String {
        WallspaceCoreInfo.bundleIdentifier
    }
}
