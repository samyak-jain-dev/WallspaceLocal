# WallspaceLocal — PR 2 (Desktop Wallpaper Engine) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement the complete `WallspaceEngine` multi-monitor desktop live video & static wallpaper engine (and shared `AppStateStore` in `WallspaceCore`), including borderless desktop-level `NSWindow` + looping `AVPlayerLayer` playback, variable playback speed, per-monitor persistence & hotplug/Space recovery, corrupt-video static fallback, and `LockScreenWallpaperBridge` `NSWorkspace.setDesktopImageURL` arbitration.

**Architecture:** Add a FIFO-serialized `AppStateStore` actor in `WallspaceCore` as the single owner of `state.json` (routing `UserCollectionStores` through it), then build `WallspaceEngine` around protocol-abstracted display discovery (`ScreenProviding`), surface control (`WallpaperSurfaceControlling` implemented by `@MainActor DesktopWallpaperWindow`), `MonitorObserver`, `StaticWallpaperApplier`, `LockScreenWallpaperBridge`, and `@MainActor DesktopWallpaperEngine` so multi-monitor, hotplug, Lock Screen arbitration, pause, and fallback mechanics are 100% unit-testable without physical multi-monitor hardware while running real `NSWindow` + `AVQueuePlayer`/`AVPlayerLooper` on macOS.

**Tech Stack:** Swift 6.4 (SwiftPM, macOS 15.0+), `Foundation`, `AppKit`, `AVFoundation`, `CoreGraphics`, `QuartzCore`, Apple Swift `Testing`.

**Spec:** `/Users/samyakjain/Desktop/WallspaceLocal/docs/superpowers/specs/2026-12-08-wallspacelocal-design.md`

## Global Constraints

- Host toolchain: macOS 27.2.1 (`arm64`), Apple Swift 6.4.2 CLI, no `Xcode.app` / `xcodebuild`.
- Minimum deployment target: `.macOS(.v15)` (macOS 15.0+).
- Zero third-party SwiftPM dependencies; Apple system frameworks only.
- Test framework: Apple Swift Testing (`import Testing`, `@Suite`, `@Test`, `#expect`) — NOT `XCTest`.
- Desktop windows must sit at `CGWindowLevelForKey(.desktopWindow)`, join all Spaces (`[.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]`), ignore mouse events (`ignoresMouseEvents = true`), never become key/main, have `hasShadow = false`, and always mute desktop video (`isMuted = true`, `preventsDisplaySleepDuringVideoPlayback = false`).
- Lock Screen arbitration: when `lockScreenWallpaperID != nil`, `LockScreenWallpaperBridge` exclusively owns `NSWorkspace.shared.setDesktopImageURL`, and Desktop skips writing to `setDesktopImageURL` while rendering both live and static Desktop wallpapers inside `DesktopWallpaperWindow`.
- Git approval gate: commit locally ONLY on `feat/desktop-wallpaper-engine`; NEVER push or open PR without explicit user approval.

## Review Focus

1. **Changing `PlaybackSpeed` while paused must NOT unpause playback** — setting `AVPlayer.rate = speed.rate` directly auto-resumes a paused `AVPlayer`; surfaces and engine must store `desiredPlaybackRate` and only apply it to `player.rate` when unpaused / upon resume (pinned in Tasks 3 & 4).
2. **Lock Screen active suppresses Desktop `setDesktopImageURL` without breaking static Desktop rendering** — when Lock Screen override is set, Desktop applies both live video and static image wallpapers inside `DesktopWallpaperWindow` and makes zero `setDesktopImageURL` calls (pinned in Tasks 2 & 4).
3. **Disconnected monitor tears down its surface/decoder cleanly while preserving `perMonitorOverrides`** — unplugging a screen calls `clearAndClose()` (releasing `AVQueuePlayer`/`AVPlayerLooper`) while keeping its override in `state.json` so replugging restores its assigned wallpaper automatically (pinned in Task 4).
4. **Offline/missing persisted wallpaper or corrupt video playback failure falls back cleanly** — missing/offline items log `.warning` and skip safely without crashing; video failure tears down the broken player, reveals the fallback static layer, logs `.error`, and triggers `onWarning` (pinned in Tasks 3 & 4).
5. **Concurrent `state.json` mutations across `AppStateStore` and `UserCollectionStores`** — serialized via `AppStateStore`'s FIFO lock so parallel `setPerMonitorOverride`, `setPlaybackSpeed`, and `recordApply` calls never drop updates (pinned in Task 1).

---

## File Structure

### `WallspaceCore` (shared `state.json` coordinator)
- Create: `Sources/WallspaceCore/Services/AppStateStore.swift` — FIFO-serialized actor owning `state.json` load/update/save.
- Modify: `Sources/WallspaceCore/Services/UserCollectionStores.swift` — delegate `state.json` read/write to `AppStateStore` while preserving existing `init(paths:persistence:)` API.
- Test: `Tests/WallspaceCoreTests/AppStateStoreTests.swift`

### `WallspaceEngine`
- Create: `Sources/WallspaceEngine/DisplayDescriptor.swift` — `DisplayDescriptor`, `ScreenProviding`, `SystemScreenProvider`.
- Create: `Sources/WallspaceEngine/MonitorObserver.swift` — `MonitorObserving` protocol + `MonitorObserver` (`didChangeScreenParameters`, `activeSpaceDidChange`, `didWake`, debounced & clean teardown).
- Create: `Sources/WallspaceEngine/StaticWallpaperApplier.swift` — `DesktopImageApplying`, `SystemDesktopImageApplier`, `StaticWallpaperApplier`.
- Create: `Sources/WallspaceEngine/LockScreenWallpaperBridge.swift` — `LockScreenWallpaperControlling` protocol (`.appex` seam) + `LockScreenWallpaperBridge` actor.
- Create: `Sources/WallspaceEngine/DesktopWallpaperWindow.swift` — `WallpaperSurfaceControlling` protocol + `@MainActor DesktopWallpaperWindow` (`NSWindow` + `AVQueuePlayer`/`AVPlayerLooper`/`AVPlayerLayer` + static fallback `CALayer`).
- Create: `Sources/WallspaceEngine/DesktopWallpaperEngine.swift` — `@MainActor DesktopWallpaperEngine` multi-monitor coordinator, priority #1 per-monitor restoration, hotplug/Space/wake reconciliation, speed/pause controls, and failure fallback.
- Test: `Tests/WallspaceEngineTests/LockScreenAndStaticApplierTests.swift`
- Test: `Tests/WallspaceEngineTests/DesktopWallpaperWindowTests.swift`
- Test: `Tests/WallspaceEngineTests/DesktopWallpaperEngineTests.swift`

---

### Task 1: Shared `AppStateStore` Actor & `UserCollectionStores` Integration

**Files:**
- Create: `Sources/WallspaceCore/Services/AppStateStore.swift`
- Modify: `Sources/WallspaceCore/Services/UserCollectionStores.swift`
- Test: `Tests/WallspaceCoreTests/AppStateStoreTests.swift`

**Interfaces:**
- Consumes: `StoragePaths`, `PersistenceStore`, `AppStateDocument`, `PlaybackSpeed`
- Produces:
  - `public actor AppStateStore`:
    - `public init(paths: StoragePaths, persistence: PersistenceStore)`
    - `public func load() async -> AppStateDocument`
    - `public func currentState() async -> AppStateDocument`
    - `public func update(_ transform: @Sendable (inout AppStateDocument) -> Void) async throws -> AppStateDocument`
    - `public func setGlobalDesktopWallpaper(_ id: UUID?) async throws -> AppStateDocument`
    - `public func setPerMonitorOverride(displayID: String, wallpaperID: UUID?) async throws -> AppStateDocument`
    - `public func clearPerMonitorOverrides() async throws -> AppStateDocument`
    - `public func setLockScreenWallpaper(_ id: UUID?) async throws -> AppStateDocument`
    - `public func setPlaybackSpeed(_ speed: PlaybackSpeed) async throws -> AppStateDocument`
    - `public func setPreferOriginalQuality(_ enabled: Bool) async throws -> AppStateDocument`
    - `public func setSyncStaticDesktopImage(_ enabled: Bool) async throws -> AppStateDocument`
    - `public func recordRecent(_ id: UUID, maxRecents: Int = 25) async throws -> AppStateDocument`
  - `UserCollectionStores`: add `public init(stateStore: AppStateStore)` alongside existing `public init(paths: StoragePaths, persistence: PersistenceStore)`.

- [ ] **Step 1: Write failing Swift Testing tests in `Tests/WallspaceCoreTests/AppStateStoreTests.swift`**
Verify:
- `setGlobalDesktopWallpaper`, `setPerMonitorOverride`, `clearPerMonitorOverrides`, `setLockScreenWallpaper`, `setPlaybackSpeed`, `setPreferOriginalQuality`, `setSyncStaticDesktopImage` persist cleanly across fresh `AppStateStore` instances.
- Concurrent mixed mutations (`setPerMonitorOverride` on 6 display IDs + `setPlaybackSpeed` + `UserCollectionStores(stateStore:).recordApply(...)`) serialize cleanly via FIFO lock without dropping any update (**Review Focus #5**).
- Failed save leaves cached in-memory `currentState()` rolled back to last committed document.

- [ ] **Step 2: Run focused test to verify RED**
Run: `swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal --filter AppStateStoreTests`
Expected: FAIL.

- [ ] **Step 3: Implement `AppStateStore.swift` and update `UserCollectionStores.swift`**
Use the same FIFO continuation lock + commit-in-memory-after-`persistence.save`-succeeds pattern established in `LocalLibraryStore`.

- [ ] **Step 4: Run full `swift test` to verify GREEN (including all existing `LocalLibraryStoreTests`)**
Run: `swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal`
Expected: All tests pass, 0 Swift compiler warnings/errors.

- [ ] **Step 5: Commit locally on `feat/desktop-wallpaper-engine`**
`git add Sources/WallspaceCore/Services/AppStateStore.swift Sources/WallspaceCore/Services/UserCollectionStores.swift Tests/WallspaceCoreTests/AppStateStoreTests.swift && git commit -m "feat(core): add shared FIFO-serialized AppStateStore for state.json"`

---

### Task 2: `DisplayDescriptor`, `MonitorObserver`, `StaticWallpaperApplier` & `LockScreenWallpaperBridge`

**Files:**
- Create: `Sources/WallspaceEngine/DisplayDescriptor.swift`
- Create: `Sources/WallspaceEngine/MonitorObserver.swift`
- Create: `Sources/WallspaceEngine/StaticWallpaperApplier.swift`
- Create: `Sources/WallspaceEngine/LockScreenWallpaperBridge.swift`
- Test: `Tests/WallspaceEngineTests/LockScreenAndStaticApplierTests.swift`

**Interfaces:**
- Consumes: `WallpaperItem`, `WallpaperMediaKind`, `ThumbnailGenerator`, `VideoConversionService`, `AppStateStore`, `AppLogger`
- Produces (all `public`):
  - `public struct DisplayDescriptor: Sendable, Equatable, Hashable`: `displayID: String`, `cgDisplayID: UInt32`, `frame: CGRect`, `visibleFrame: CGRect`, `scaleFactor: CGFloat`, `localizedName: String`, `isMain: Bool`
  - `public protocol ScreenProviding: Sendable`: `@MainActor func currentDisplays() -> [DisplayDescriptor]`
  - `public struct SystemScreenProvider: ScreenProviding, Sendable`
  - `public enum MonitorEvent: Sendable, Equatable`: `.screensChanged`, `.activeSpaceChanged`, `.systemDidWake`
  - `public protocol MonitorObserving: AnyObject, Sendable`: `func start(onEvent: @escaping @Sendable (MonitorEvent) -> Void)`, `func stop()`
  - `public final class MonitorObserver: MonitorObserving, @unchecked Sendable` (observes `NSApplication.didChangeScreenParametersNotification`, `NSWorkspace.activeSpaceDidChangeNotification`, `NSWorkspace.didWakeNotification`, coalesces rapid bursts via debounce, cleanly removes all observers on `stop()` and `deinit`)
  - `public protocol DesktopImageApplying: Sendable`: `@MainActor func setDesktopImage(url: URL, forDisplayID displayID: String?) throws`
  - `public struct SystemDesktopImageApplier: DesktopImageApplying, Sendable` (applies via `NSWorkspace.shared.setDesktopImageURL(_:for:options:)` to matching `NSScreen` or all screens when `displayID == nil`)
  - `public enum WallpaperEngineError: Error, Sendable, Equatable`: `case wallpaperOffline(UUID)`, `case sourceFileMissing(String)`, `case displayNotFound(String)`, `case staticFrameUnavailable(UUID)`, `case playbackFailed(String)`
  - `public actor StaticWallpaperApplier`:
    - `public init(thumbnailGenerator: ThumbnailGenerator, imageApplier: any DesktopImageApplying = SystemDesktopImageApplier(), logger: AppLogger? = nil)`
    - `public func resolveStaticImageURL(for item: WallpaperItem) async throws -> URL` (returns original file URL for `.image` if regular file exists; otherwise extracts/returns `ThumbnailGenerator.staticFrameURL(for:)`)
    - `public func applyDesktopStaticImage(for item: WallpaperItem, displayID: String? = nil) async throws -> URL`
  - `public protocol LockScreenWallpaperControlling: Sendable`:
    - `var isLiveExtensionAvailable: Bool { get }`
    - `func applyLockScreen(wallpaper: WallpaperItem) async throws -> URL`
    - `func clearLockScreenOverride() async throws`
    - `func activeLockScreenWallpaperID() async -> UUID?`
    - `func shouldSuppressDesktopStaticSync() async -> Bool`
  - `public actor LockScreenWallpaperBridge: LockScreenWallpaperControlling`:
    - `public nonisolated var isLiveExtensionAvailable: Bool { false }`
    - `public init(stateStore: AppStateStore, staticApplier: StaticWallpaperApplier, videoConverter: VideoConversionService, logger: AppLogger? = nil)`
    - `applyLockScreen(wallpaper:)`: validates `.available` & file exists, prepares Lock Screen asset via `videoConverter.prepareLockScreenAsset(for:)` (best-effort/logged if video conversion fails so static sync still succeeds), extracts & applies static frame via `staticApplier.applyDesktopStaticImage(for: wallpaper, displayID: nil)` across all screens, persists `stateStore.setLockScreenWallpaper(wallpaper.id)`, returns applied static image URL.
    - `clearLockScreenOverride()`: persists `stateStore.setLockScreenWallpaper(nil)`.
    - `shouldSuppressDesktopStaticSync()`: returns `await stateStore.currentState().lockScreenWallpaperID != nil`.

- [ ] **Step 1: Write failing Swift Testing tests in `Tests/WallspaceEngineTests/LockScreenAndStaticApplierTests.swift`**
Use a mock `DesktopImageApplying` recording `(URL, displayID?)` calls + real `ThumbnailGenerator` / `VideoConversionService` / temp real `.mp4` & `.png`:
- `testStaticApplierResolvesImageDirectlyAndExtractsVideoFrame`: verifies `.image` uses source path, `.video` writes PNG static frame and passes it to `DesktopImageApplying`, and `.offlineMissing` throws `WallpaperEngineError.wallpaperOffline`.
- `testLockScreenBridgeArbitratesStaticSyncAndPreparesAsset` (**Review Focus #2**): verifies `isLiveExtensionAvailable == false`, `shouldSuppressDesktopStaticSync()` is `false` initially, becomes `true` after `applyLockScreen(wallpaper:)`, records `setDesktopImage` call with valid static frame + creates prepared Lock Screen `.mov` in `PreparedLockScreen/`, persists `lockScreenWallpaperID` in `state.json`, and resets `shouldSuppressDesktopStaticSync()` to `false` after `clearLockScreenOverride()`.
- `testMonitorObserverDeliversNotificationsAndStopsCleanly`: injects a private `NotificationCenter` into `MonitorObserver`, posts `didChangeScreenParameters`, `activeSpaceDidChange`, and `didWake`, asserts callbacks fire, calls `stop()`, posts again, asserts no further callbacks fire.

- [ ] **Step 2: Run focused test to verify RED**
Run: `swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal --filter LockScreenAndStaticApplierTests`
Expected: FAIL.

- [ ] **Step 3: Implement `DisplayDescriptor.swift`, `MonitorObserver.swift`, `StaticWallpaperApplier.swift`, and `LockScreenWallpaperBridge.swift`**
Keep `MonitorObserver` injectable with `appCenter: NotificationCenter = .default` and `workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter` for deterministic unit tests without triggering real OS notifications.

- [ ] **Step 4: Run full `swift test` to verify GREEN**
Run: `swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal`
Expected: All tests pass, 0 Swift compiler warnings/errors.

- [ ] **Step 5: Commit locally on `feat/desktop-wallpaper-engine`**
`git add Sources/WallspaceEngine/ Tests/WallspaceEngineTests/LockScreenAndStaticApplierTests.swift && git commit -m "feat(engine): add DisplayDescriptor, MonitorObserver, StaticWallpaperApplier, and LockScreenWallpaperBridge"`

---

### Task 3: `DesktopWallpaperWindow` & `WallpaperSurfaceControlling`

**Files:**
- Create: `Sources/WallspaceEngine/DesktopWallpaperWindow.swift`
- Test: `Tests/WallspaceEngineTests/DesktopWallpaperWindowTests.swift`

**Interfaces:**
- Consumes: `DisplayDescriptor`, `WallpaperEngineError`
- Produces:
  - `public enum WallpaperSurfaceContent: Equatable, Sendable`: `.none`, `.video(URL)`, `.staticImage(URL)`
  - `@MainActor public protocol WallpaperSurfaceControlling: AnyObject`:
    - `var displayID: String { get }`
    - `var currentFrame: CGRect { get }`
    - `var currentContent: WallpaperSurfaceContent { get }`
    - `var isPaused: Bool { get }`
    - `var desiredPlaybackRate: Float { get }`
    - `func updateFrame(_ frame: CGRect)`
    - `func displayVideo(url: URL, playbackRate: Float, paused: Bool, fallbackImageURL: URL?, onPlaybackFailure: @escaping @Sendable (String) -> Void)`
    - `func displayStaticImage(url: URL) throws`
    - `func setPlaybackRate(_ rate: Float)`
    - `func setPaused(_ paused: Bool)`
    - `func ensureDesktopOrder()`
    - `func clearAndClose()`
  - `@MainActor public final class DesktopWallpaperWindow: NSWindow, WallpaperSurfaceControlling`:
    - `public init(display: DisplayDescriptor)`
    - Overrides `canBecomeKey -> false`, `canBecomeMain -> false`
    - Configures `styleMask: [.borderless]`, `level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))`, `collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]`, `ignoresMouseEvents = true`, `hasShadow = false`, `isOpaque = true`, `backgroundColor = .black`, `isReleasedWhenClosed = false`
    - Hosts a root `NSView` with two sublayers resized in layout: bottom `staticImageLayer: CALayer` (`.resizeAspectFill`) and top `playerLayer: AVPlayerLayer` (`.resizeAspectFill`).
    - Drives looping via `AVQueuePlayer` + `AVPlayerLooper` (`isMuted = true`, `volume = 0`, `preventsDisplaySleepDuringVideoPlayback = false`, `actionAtItemEnd = .none`).
    - **Critical rate/pause invariant (Review Focus #1)**: stores `desiredPlaybackRate` separately; when `isPaused == true`, calling `setPlaybackRate(_ rate:)` updates `desiredPlaybackRate` WITHOUT calling `player.rate = rate` (which would auto-start playback); calling `setPaused(false)` resumes via `player.playImmediately(atRate: desiredPlaybackRate)` (or `player.rate = desiredPlaybackRate`).
    - **Failure fallback invariant (Review Focus #4)**: observes `AVPlayerItem.status` & `AVPlayer.status` KVO cleanly (`NSKeyValueObservation` stored and invalidated on every media change / `clearAndClose()`); on `.failed`, tears down `player`/`looper`, hides `playerLayer`, reveals `staticImageLayer` (loaded from `fallbackImageURL` if available), and fires `onPlaybackFailure(message)` once.

- [ ] **Step 1: Write failing Swift Testing tests in `Tests/WallspaceEngineTests/DesktopWallpaperWindowTests.swift`**
Run `@MainActor` unit tests (initializing `NSApplication.shared` cleanly in headless test helper if needed, without showing app dock windows or stealing focus):
- `testDesktopWindowPropertiesMatchDesktopLevelSpec`: creates `DesktopWallpaperWindow(display: ...)` and verifies `styleMask == [.borderless]`, `level.rawValue == Int(CGWindowLevelForKey(.desktopWindow))`, `ignoresMouseEvents == true`, `hasShadow == false`, `canBecomeKey == false`, `canBecomeMain == false`, and `collectionBehavior.contains([.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary])`.
- `testPlaybackRateChangeWhilePausedDoesNotUnpauseVideo` (**Review Focus #1**): loads a real tiny `.mp4` with `paused: true`, verifies `isPaused == true`, calls `setPlaybackRate(1.5)`, verifies `isPaused == true`, `desiredPlaybackRate == 1.5`, and underlying `player?.rate == 0`, then calls `setPaused(false)` and verifies `isPaused == false` and `player?.rate == 1.5`; confirms `player?.isMuted == true`.
- `testCorruptVideoFailsOverToStaticFallbackAndCallsHandler` (**Review Focus #4**): passes a 0-byte corrupt `.mp4` with a real `.png` `fallbackImageURL`, awaits `onPlaybackFailure` callback within 3 seconds, verifies callback fired, `player == nil`, and `staticImageLayer.contents != nil`.
- `testStaticImageDisplayAndClearAndClose`: displays a real `.png`, verifies `currentContent == .staticImage(url)` and `staticImageLayer.contents != nil`, then calls `clearAndClose()` and verifies `currentContent == .none` and player/looper/observations cleared.

- [ ] **Step 2: Run focused test to verify RED**
Run: `swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal --filter DesktopWallpaperWindowTests`
Expected: FAIL.

- [ ] **Step 3: Implement `DesktopWallpaperWindow.swift`**
Ensure `clearAndClose()` is idempotent, invalidates all `NSKeyValueObservation`s, stops/clears `AVPlayerLooper` and `AVQueuePlayer`, clears `playerLayer.player = nil`, clears `staticImageLayer.contents = nil`, and orders the window out (`orderOut(nil)`). Never call `orderFront` — use `orderBack(nil)` so the window strictly stays behind desktop icons.

- [ ] **Step 4: Run full `swift test` to verify GREEN**
Run: `swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal`
Expected: All tests pass, 0 Swift compiler warnings/errors.

- [ ] **Step 5: Commit locally on `feat/desktop-wallpaper-engine`**
`git add Sources/WallspaceEngine/DesktopWallpaperWindow.swift Tests/WallspaceEngineTests/DesktopWallpaperWindowTests.swift && git commit -m "feat(engine): add DesktopWallpaperWindow with looping AVPlayerLayer and static fallback"`

---

### Task 4: `DesktopWallpaperEngine` Multi-Monitor Coordinator & Persistence Recovery

**Files:**
- Create: `Sources/WallspaceEngine/DesktopWallpaperEngine.swift`
- Modify: `Sources/WallspaceEngine/WallspaceEngineInfo.swift` (bump/expose clean module info if needed, or keep `0.1.0` so existing smoke test stays green)
- Test: `Tests/WallspaceEngineTests/DesktopWallpaperEngineTests.swift`

**Interfaces:**
- Consumes: `AppStateStore`, `LocalLibraryStore`, `ThumbnailGenerator`, `StaticWallpaperApplier`, `LockScreenWallpaperControlling`, `ScreenProviding`, `MonitorObserving`, `WallpaperSurfaceControlling`, `WallpaperItem`, `PlaybackSpeed`, `AppLogger`
- Produces:
  - `@MainActor public final class DesktopWallpaperEngine`:
    - `public typealias SurfaceFactory = @MainActor (DisplayDescriptor) -> any WallpaperSurfaceControlling`
    - `public private(set) var activeAssignments: [String: UUID]` (`displayID -> wallpaperID`)
    - `public private(set) var currentPlaybackSpeed: PlaybackSpeed`
    - `public private(set) var isGlobalPaused: Bool`
    - `public private(set) var pausedDisplayIDs: Set<String>`
    - `public var onWarning: (@Sendable (String) -> Void)?`
    - `public init(stateStore: AppStateStore, library: LocalLibraryStore, thumbnailGenerator: ThumbnailGenerator, staticApplier: StaticWallpaperApplier, lockScreenBridge: any LockScreenWallpaperControlling, screenProvider: any ScreenProviding = SystemScreenProvider(), monitorObserver: any MonitorObserving = MonitorObserver(), surfaceFactory: @escaping SurfaceFactory = { DesktopWallpaperWindow(display: $0) }, logger: AppLogger? = nil)`
    - `public func startAndRestore() async` (starts `monitorObserver`, loads persisted speed & wallpaper assignments, applies per-monitor overrides at priority #1 and global wallpaper to remaining displays; skips offline/missing items safely with `.warning`)
    - `public func applyToAllDisplays(_ item: WallpaperItem) async throws` (clears `perMonitorOverrides`, sets `globalDesktopWallpaperID`, renders on all connected surfaces, syncs static desktop image iff `syncStaticDesktopImage && !lockScreenBridge.shouldSuppressDesktopStaticSync()`)
    - `public func apply(_ item: WallpaperItem, toDisplay displayID: String) async throws` (validates display exists & item available, sets `perMonitorOverrides[displayID]`, updates ONLY that display's surface, syncs static image for that display iff allowed)
    - `public func setPlaybackSpeed(_ speed: PlaybackSpeed) async throws` (persists via `AppStateStore`, updates all active surfaces without unpausing paused surfaces)
    - `public func setPaused(_ paused: Bool, forDisplay displayID: String? = nil)` (tracks `isGlobalPaused` and per-display `pausedDisplayIDs`; effective display pause is `isGlobalPaused || pausedDisplayIDs.contains(displayID)`)
    - `public func reconcileDisplays() async` (tears down & removes disconnected surfaces, resizes changed frames, creates surfaces & restores per-monitor or global wallpapers for newly connected screens)
    - `public func reapplyAll() async` (re-applies active assignments cleanly across all connected displays)
    - `public func stopAll()` (stops `monitorObserver`, calls `clearAndClose()` on all surfaces, clears in-memory surfaces)

- [ ] **Step 1: Write failing Swift Testing tests in `Tests/WallspaceEngineTests/DesktopWallpaperEngineTests.swift`**
Use a fake `@MainActor MockWallpaperSurface` + `MockScreenProvider` (2–3 simulated displays that can be added/resized/removed dynamically!) + `MockMonitorObserver` + `MockDesktopImageApplier` + real `AppStateStore` & `LocalLibraryStore`:
1. `testStartAndRestorePrioritizesPerMonitorOverridesOverGlobalAndSkipsOffline` (**Review Focus #4**): persists `globalDesktopWallpaperID = A`, `perMonitorOverrides["2"] = B`, `perMonitorOverrides["3"] = offlineItem`, `playbackSpeed = .onePointFive`; runs `startAndRestore()` across displays `1, 2, 3`; verifies display `1` gets `A`, display `2` gets `B`, display `3` falls back to `A` (or skips offline cleanly without crashing), and all surfaces get `1.5x`.
2. `testApplyToSingleDisplayPinsOnlyThatDisplayAndApplyToAllResetsOverrides`: applies `A` to all displays, then `B` to display `2` only -> asserts display `1` still plays `A`, display `2` plays `B`, `state.perMonitorOverrides == ["2": B.id]`; then applies `C` to all -> asserts `perMonitorOverrides.isEmpty` and both displays play `C`.
3. `testLockScreenOverrideSuppressesDesktopStaticSyncWhileRenderingStaticDesktopInWindow` (**Review Focus #2**): sets Lock Screen wallpaper via `LockScreenWallpaperBridge`, resets mock `DesktopImageApplying` call count, applies BOTH a live video wallpaper AND a static image wallpaper to Desktop -> asserts `DesktopWallpaperWindow` surface renders `.video(...)` and `.staticImage(...)` respectively while `DesktopImageApplying` receives **0** calls; clears Lock Screen override, reapplies Desktop wallpaper -> asserts `DesktopImageApplying` receives static sync call.
4. `testMonitorDisconnectTearsDownSurfaceAndReconnectRestoresPersistedOverride` (**Review Focus #3**): displays `1` & `2` running (`2` pinned to `B`); removes display `2` from `MockScreenProvider` and fires `.screensChanged` -> asserts display `2`'s surface had `clearAndClose()` called and is removed from active surfaces while `state.perMonitorOverrides["2"] == B.id` stays persisted; re-adds display `2` and fires `.screensChanged` -> asserts a fresh surface is created for display `2` playing `B`! Also verifies frame updates on resize and `ensureDesktopOrder()` on `.activeSpaceChanged` / `.systemDidWake`.
5. `testPlaybackSpeedChangeWhilePausedRespectsPauseStateAndPerDisplayPause` (**Review Focus #1**): pauses display `2` only, changes global playback speed to `.half` -> asserts display `1` stays unpaused at `0.5x`, display `2` stays paused with `desiredPlaybackRate == 0.5`; pauses globally, changes speed to `.double` -> both remain paused; unpauses globally -> display `1` plays at `2.0x` while display `2` remains paused until per-display pause clears.
6. `testPlaybackFailureTriggersStaticFallbackWarningAndLogsError` (**Review Focus #4**): triggers `onPlaybackFailure` on display `1`'s mock surface -> verifies `onWarning` fires, `[ERROR]` is written to `AppLogger`, and fallback static image is displayed/applied safely.

- [ ] **Step 2: Run focused test to verify RED**
Run: `swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal --filter DesktopWallpaperEngineTests`
Expected: FAIL.

- [ ] **Step 3: Implement `DesktopWallpaperEngine.swift`**
Ensure `Task` handles spawned by `MonitorObserver` callbacks cancel cleanly on `stopAll()` and hold `[weak self]` so `DesktopWallpaperEngine` never leaks. Guard stale video failure callbacks using a per-display generation token so a failure from an already-replaced wallpaper cannot overwrite a newly applied wallpaper!

- [ ] **Step 4: Run full verification (`swift build && swift test && ./scripts/build-app.sh debug && codesign --verify`)**
Run:
```bash
swift build --package-path /Users/samyakjain/Desktop/WallspaceLocal
swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal
/Users/samyakjain/Desktop/WallspaceLocal/scripts/build-app.sh debug && codesign --verify --deep --strict /Users/samyakjain/Desktop/WallspaceLocal/dist/WallspaceLocal.app
```
Expected: All tests across `WallspaceCoreTests` and `WallspaceEngineTests` pass with 0 Swift compiler warnings/errors and signed `.app` passes verification.

- [ ] **Step 5: Commit locally on `feat/desktop-wallpaper-engine` and proceed to Whole-Branch Final Review**
`git add docs/superpowers/plans/2026-12-08-pr2-desktop-wallpaper-engine.md Sources/WallspaceEngine/ Tests/WallspaceEngineTests/ && git commit -m "feat(engine): add DesktopWallpaperEngine multi-monitor coordinator and recovery"`
**GATE:** After whole-branch final review is clean, STOP, explain every file added in PR 2, and ask the user before pushing `feat/desktop-wallpaper-engine` and opening PR #2.
