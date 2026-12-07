import Testing
@testable import WallspaceEngine
@testable import WallspaceCore

@Suite("WallspaceEngine Smoke Tests")
struct SmokeTests {
    @Test("Engine identity and core module linkage")
    func testEngineIdentityAndCoreLinkage() {
        #expect(WallspaceEngineInfo.engineVersion == "0.1.0")
        #expect(WallspaceCoreInfo.bundleIdentifier == "com.local.wallspacelocal")
    }
}
