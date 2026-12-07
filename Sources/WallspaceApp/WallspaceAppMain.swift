import SwiftUI
import WallspaceCore
import WallspaceEngine

@main
struct WallspaceAppMain: App {
    var body: some Scene {
        WindowGroup(WallspaceCoreInfo.appName) {
            VStack(spacing: 12) {
                Text(WallspaceCoreInfo.appName)
                    .font(.title2.bold())
                Text("Engine v\(WallspaceEngineInfo.engineVersion)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(32)
            .frame(minWidth: 360, minHeight: 220)
        }
    }
}
