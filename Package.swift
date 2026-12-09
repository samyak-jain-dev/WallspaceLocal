// swift-tools-version: 6.0

import Foundation
import PackageDescription

let cltTestingPluginDir = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPluginDir)
    ? [.unsafeFlags(["-plugin-path", cltTestingPluginDir])]
    : []

let package = Package(
    name: "WallspaceLocal",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "WallspaceLocal", targets: ["WallspaceApp"]),
        .library(name: "WallspaceCore", targets: ["WallspaceCore"]),
        .library(name: "WallspaceEngine", targets: ["WallspaceEngine"])
    ],
    targets: [
        .target(
            name: "WallspaceCore"
        ),
        .target(
            name: "WallspaceEngine",
            dependencies: ["WallspaceCore"]
        ),
        .executableTarget(
            name: "WallspaceApp",
            dependencies: ["WallspaceCore", "WallspaceEngine"]
        ),
        .testTarget(
            name: "WallspaceCoreTests",
            dependencies: ["WallspaceCore"],
            swiftSettings: testSwiftSettings
        ),
        .testTarget(
            name: "WallspaceEngineTests",
            dependencies: ["WallspaceEngine", "WallspaceCore"],
            swiftSettings: testSwiftSettings
        ),
        .testTarget(
            name: "WallspaceAppTests",
            dependencies: ["WallspaceApp", "WallspaceCore", "WallspaceEngine"],
            swiftSettings: testSwiftSettings
        )
    ]
)
