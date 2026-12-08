import AppKit
import CoreGraphics
import Foundation

public struct DisplayDescriptor: Sendable, Equatable, Hashable {
    public let displayID: String
    public let cgDisplayID: UInt32
    public let frame: CGRect
    public let visibleFrame: CGRect
    public let scaleFactor: CGFloat
    public let localizedName: String
    public let isMain: Bool

    public init(
        displayID: String,
        cgDisplayID: UInt32,
        frame: CGRect,
        visibleFrame: CGRect,
        scaleFactor: CGFloat = 2.0,
        localizedName: String = "Display",
        isMain: Bool = false
    ) {
        self.displayID = displayID
        self.cgDisplayID = cgDisplayID
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.scaleFactor = scaleFactor
        self.localizedName = localizedName
        self.isMain = isMain
    }
}

public protocol ScreenProviding: Sendable {
    @MainActor func currentDisplays() -> [DisplayDescriptor]
}

public struct SystemScreenProvider: ScreenProviding, Sendable {
    public init() {}

    @MainActor
    public func currentDisplays() -> [DisplayDescriptor] {
        let mainScreen = NSScreen.main
        let mainDisplayID = mainScreen?.wallspaceCGDisplayID

        return NSScreen.screens.compactMap { screen in
            guard let cgDisplayID = screen.wallspaceCGDisplayID else {
                return nil
            }
            let isMain: Bool
            if let mainDisplayID {
                isMain = cgDisplayID == mainDisplayID
            } else {
                isMain = screen === mainScreen
            }
            let name = screen.localizedName.isEmpty ? "Display" : screen.localizedName
            return DisplayDescriptor(
                displayID: String(cgDisplayID),
                cgDisplayID: cgDisplayID,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame,
                scaleFactor: screen.backingScaleFactor,
                localizedName: name,
                isMain: isMain
            )
        }
    }
}

extension NSScreen {
    @MainActor
    var wallspaceCGDisplayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    @MainActor
    var wallspaceDisplayID: String? {
        wallspaceCGDisplayID.map { String($0) }
    }
}
