import Testing
@testable import WallspaceCore

@Suite("WallspaceCore Smoke Tests")
struct SmokeTests {
    @Test("App identity constants match specification")
    func testAppIdentityConstants() {
        #expect(WallspaceCoreInfo.appName == "WallspaceLocal")
        #expect(WallspaceCoreInfo.bundleIdentifier == "com.local.wallspacelocal")
        #expect(WallspaceCoreInfo.urlScheme == "wallspace-local")
    }
}
