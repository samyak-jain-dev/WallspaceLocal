# WallspaceLocal — PR 0 (Bootstrap) & PR 1 (Core Library & Starters) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bootstrap the standalone modular SwiftPM repository at `/Users/samyakjain/Desktop/WallspaceLocal` (PR 0 on `main`) and implement the complete offline-first `WallspaceCore` library, persistence, media pipeline, recursive `FSEvents` folder watcher, procedural starter live-wallpaper generator, cache manager, logger, and deep-link parser (PR 1 on `feat/core-library-and-starters`).

**Architecture:** Three SwiftPM targets (`WallspaceCore`, `WallspaceEngine`, `WallspaceApp`) plus `WallspaceCoreTests` and `WallspaceEngineTests`, using Apple system frameworks only so the project builds 100% offline with Swift 6.4.2 Command Line Tools (`swift build` / `swift test` / `./scripts/build-app.sh`). Subsequent PRs (PR 2 Engine, PR 3 Browser UI, PR 4 Playlists & Schedulers, PR 5 Auto-Pause, Menu Bar & Settings) will each get their own focused plan and PR after PR 1 is reviewed.

**Tech Stack:** Swift 6.4 (SwiftPM, macOS 15.0+), `Foundation`, `AVFoundation`, `CoreGraphics`, `CoreMedia`, `CoreVideo`, `ImageIO`, `CoreServices` (`FSEvents`), `UniformTypeIdentifiers`, `AppKit` (stub in PR 0), `XCTest` / `Testing`.

**Spec:** `/Users/samyakjain/Desktop/WallspaceLocal/docs/superpowers/specs/2026-12-08-wallspacelocal-design.md`

## Global Constraints

- Host toolchain: macOS 27.2.1 (`arm64`), Apple Swift 6.4.2 CLI (`/Library/Developer/CommandLineTools`), no `Xcode.app` / `xcodebuild`.
- Minimum deployment target: `.macOS(.v15)` (macOS 15.0+).
- Project location: `/Users/samyakjain/Desktop/WallspaceLocal` (standalone git repo separate from `/Users/samyakjain/Desktop/llm pipline`).
- Zero third-party SwiftPM dependencies; Apple system frameworks only.
- Bundle ID: `com.local.wallspacelocal`; App & repo name: `WallspaceLocal`; URL scheme: `wallspace-local://`.
- Storage roots (injectable via `StoragePaths` for tests):
  - Application Support: `~/Library/Application Support/WallspaceLocal/` (`library.json`, `playlists.json`, `state.json`, `Media/`, `Starters/`)
  - Caches: `~/Library/Caches/WallspaceLocal/` (`Thumbnails/`, `StaticFrames/`, `PreparedLockScreen/`)
  - Logs: `~/Library/Logs/WallspaceLocal.log` (5 MB rotation cap)
- Git & GitHub approval gate: commit locally per task, NEVER push code, create repos, or open PRs without explicit user approval; NEVER push all features in one dump; NEVER post GitHub comments/replies on the user's behalf.

## Review Focus

1. **Corrupt or truncated JSON files on startup** (`library.json` / `state.json`) — must back up the corrupt file as `<name>.corrupt.<timestamp>` and recover with clean defaults instead of crashing or silently wiping data (pinned in Task 3).
2. **Dirty watched folders** (non-media files, hidden dot-files, 0-byte or corrupt `.mp4` files) — must skip unsupported/hidden entries and log + skip corrupt media without aborting valid siblings (pinned in Task 4 & Task 5).
3. **Deleted watched-folder item resurrection** — deleting a watched item must leave the original disk file untouched, persist its canonical path in `excludedWatchedPaths`, and never re-import it on subsequent scans or `FSEvents` triggers (pinned in Task 4).
4. **Unmounted external drive / temporarily missing watched files** — reconciliation must transition missing files to `.offlineMissing` while preserving ID, `isLiked`, `applyCount`, tags, and playlist links, then restore `.available` when the file returns (pinned in Task 4).
5. **Malformed or hostile `wallspace-local://` deep-link URLs** (missing UUID, path traversal `../`, unknown host/action, extra path components) — `DeepLinkParser` must strictly reject and return `nil` (pinned in Task 6).

---

## File Structure

### PR 0 (`main` bootstrap)
- `Package.swift` — SwiftPM manifest declaring `WallspaceCore`, `WallspaceEngine`, `WallspaceApp`, `WallspaceCoreTests`, `WallspaceEngineTests` (`.macOS(.v15)`, Swift 6).
- `.gitignore` — Ignores `.build/`, `dist/`, `.swiftpm/`, `.DS_Store`, `*.xcuserdata`.
- `README.md` — Local build, test, and `.app` packaging instructions.
- `scripts/build-app.sh` — Builds release/debug binary via `swift build`, emits `dist/WallspaceLocal.app` with `Info.plist` (`com.local.wallspacelocal`, `wallspace-local://`, `LSMinimumSystemVersion: 15.0`), generates a clean programmatic `AppIcon.icns`, and ad-hoc signs (`codesign --force --deep -s -`).
- `Sources/WallspaceCore/WallspaceCoreInfo.swift` — Version/identity constants (`bundleIdentifier`, `urlScheme`, `appName`).
- `Sources/WallspaceEngine/WallspaceEngineInfo.swift` — Engine module anchor depending on `WallspaceCore`.
- `Sources/WallspaceApp/WallspaceAppMain.swift` — Minimal runnable SwiftUI/AppKit entry anchor verified by `swift build` and `build-app.sh`.
- `Tests/WallspaceCoreTests/SmokeTests.swift` & `Tests/WallspaceEngineTests/SmokeTests.swift` — Baseline module linkage checks.

### PR 1 (`feat/core-library-and-starters`)
- `Sources/WallspaceCore/Models/WallpaperModels.swift` — `WallpaperItem`, `WallpaperMediaKind`, `WallpaperSourceKind`, `WallpaperAvailability`, `WallpaperMetadata`, `SortOption`, `PlaybackSpeed`.
- `Sources/WallspaceCore/Models/AutomationModels.swift` — `WallpaperPlaylist`, `PlaylistRotationInterval`, `PlaylistSlot`, `DayNightConfig`, `LightDarkConfig`, `AutoPauseSettings`.
- `Sources/WallspaceCore/Models/AppStateModels.swift` — `LibraryDocument`, `PlaylistsDocument`, `AppStateDocument` with spec defaults.
- `Sources/WallspaceCore/Services/StoragePaths.swift` — Injectable filesystem layout for App Support, Caches, Logs, and subdirectories.
- `Sources/WallspaceCore/Services/PersistenceStore.swift` — Atomic JSON read/write with corrupt-file backup recovery.
- `Sources/WallspaceCore/Services/AppLogger.swift` — Actor-isolated thread-safe file logger (`WallspaceLocal.log`) with 5 MB rotation, read-all, and clear.
- `Sources/WallspaceCore/Library/MediaFileSupport.swift` — Supported video/image extension classification and default title/category inference.
- `Sources/WallspaceCore/Library/LocalLibraryStore.swift` — Catalog CRUD, copy-on-import (`Media/`), recursive watched-folder sync, tombstoned catalog-only delete vs internal-copy delete, offline reconciliation, editable metadata & custom categories, search/filter/sort queries.
- `Sources/WallspaceCore/Services/UserCollectionStores.swift` — `LikesManager`, `RecentsManager` (max 25, deduped most-recent-first), and usage/apply counter helpers operating on persisted state.
- `Sources/WallspaceCore/Library/FolderWatcher.swift` — Multi-folder recursive `FSEvents` watcher with debounced change stream.
- `Sources/WallspaceCore/Library/MediaMetadataInspector.swift` — Async `AVURLAsset` / `CGImageSource` probe returning width, height, fps, duration, fileSizeBytes, codec.
- `Sources/WallspaceCore/Library/ThumbnailGenerator.swift` — Async thumbnail (`Thumbnails/`) & full-res static frame (`StaticFrames/`) generator via `AVAssetImageGenerator` / `ImageIO`.
- `Sources/WallspaceCore/Library/VideoConversionService.swift` — Async `AVAssetExportSession` HEVC `.mov` preparation into `PreparedLockScreen/` with static fallback frame output.
- `Sources/WallspaceCore/Library/StarterWallpaperGenerator.swift` — Procedural CoreGraphics + `AVAssetWriter` generator producing 6 looping ambient `.mp4` starter wallpapers on first launch.
- `Sources/WallspaceCore/Services/CacheManager.swift` — Computes total disk cache bytes and clears `Thumbnails/`, `StaticFrames/`, `PreparedLockScreen/` while preserving `Media/` and `Starters/`.
- `Sources/WallspaceCore/Services/DeepLinkParser.swift` — Strict `wallspace-local://wallpaper/<uuid>` and `wallspace-local://apply/<uuid>` parser.
- `Tests/WallspaceCoreTests/` — Dedicated test files per task.

---

### Task 1 (PR 0): Repository Bootstrap, SwiftPM Skeleton & `.app` Bundler

**Files:**
- Create: `Package.swift`
- Create: `.gitignore`
- Create: `README.md`
- Create: `scripts/build-app.sh`
- Create: `Sources/WallspaceCore/WallspaceCoreInfo.swift`
- Create: `Sources/WallspaceEngine/WallspaceEngineInfo.swift`
- Create: `Sources/WallspaceApp/WallspaceAppMain.swift`
- Test: `Tests/WallspaceCoreTests/SmokeTests.swift`
- Test: `Tests/WallspaceEngineTests/SmokeTests.swift`

**Interfaces:**
- Consumes: None
- Produces:
  - `WallspaceCoreInfo.appName: String` (`"WallspaceLocal"`)
  - `WallspaceCoreInfo.bundleIdentifier: String` (`"com.local.wallspacelocal"`)
  - `WallspaceCoreInfo.urlScheme: String` (`"wallspace-local"`)
  - `WallspaceEngineInfo.engineVersion: String` (`"0.1.0"`)
  - Executable CLI/app target `WallspaceApp` and runnable bundler `./scripts/build-app.sh`

- [ ] **Step 1: Initialize standalone git repository in `/Users/samyakjain/Desktop/WallspaceLocal` on branch `main`**

Run: `git init -b main /Users/samyakjain/Desktop/WallspaceLocal`
Expected: Initialized empty Git repository with `main` branch (do NOT add remotes or push yet).

- [ ] **Step 2: Create `Package.swift`, `.gitignore`, `README.md`, and module anchors**

Declare Swift tools version `6.0`, platform `.macOS(.v15)`, products `.executable(name: "WallspaceLocal", targets: ["WallspaceApp"])`, libraries `WallspaceCore` and `WallspaceEngine`, and test targets `WallspaceCoreTests` and `WallspaceEngineTests` with zero external dependencies. Define `WallspaceCoreInfo`, `WallspaceEngineInfo`, and minimal `@main struct WallspaceAppMain` entry.

- [ ] **Step 3: Write baseline smoke tests in `Tests/WallspaceCoreTests/SmokeTests.swift` and `Tests/WallspaceEngineTests/SmokeTests.swift`**

```swift
import XCTest
@testable import WallspaceCore

final class SmokeTests: XCTestCase {
    func testAppIdentityConstants() {
        XCTAssertEqual(WallspaceCoreInfo.appName, "WallspaceLocal")
        XCTAssertEqual(WallspaceCoreInfo.bundleIdentifier, "com.local.wallspacelocal")
        XCTAssertEqual(WallspaceCoreInfo.urlScheme, "wallspace-local")
    }
}
```

And in `WallspaceEngineTests`: assert `WallspaceEngineInfo.engineVersion == "0.1.0"` and `WallspaceCoreInfo.bundleIdentifier == "com.local.wallspacelocal"`.

- [ ] **Step 4: Run `swift test` to verify modular build and tests pass**

Run: `swift test` (in `/Users/samyakjain/Desktop/WallspaceLocal`)
Expected: `Test Suite 'All tests' passed` with 0 errors.

- [ ] **Step 5: Create and verify `scripts/build-app.sh`**

Make `scripts/build-app.sh` executable (`chmod +x`). Script runs `swift build -c "${1:-debug}"`, constructs `dist/WallspaceLocal.app/Contents/{MacOS,Resources}`, writes `Info.plist` (`CFBundleIdentifier: com.local.wallspacelocal`, `CFBundleURLSchemes: ["wallspace-local"]`, `LSMinimumSystemVersion: 15.0`, `NSHighResolutionCapable: true`), generates a simple vector/raster `AppIcon.icns` via `iconutil` or Swift/CoreGraphics PNGs if missing, copies the built binary to `Contents/MacOS/WallspaceLocal`, and runs `codesign --force --deep -s - dist/WallspaceLocal.app`.

Run: `./scripts/build-app.sh debug && codesign --verify --deep --strict dist/WallspaceLocal.app`
Expected: `dist/WallspaceLocal.app` created and `codesign --verify` exits `0`.

- [ ] **Step 6: Local commit for PR 0 baseline and PAUSE for user approval**

Run:
```bash
git add docs/ Package.swift .gitignore README.md scripts/build-app.sh Sources/ Tests/
git commit -m "chore: bootstrap WallspaceLocal modular SwiftPM app"
```
**GATE:** Stop, explain every file added in PR 0, and ask the user before creating the GitHub repo and pushing `main`. Do NOT begin PR 1 until approved.

---

### Task 2 (PR 1): Domain Models & Spec-Pinned Defaults

**Files:**
- Create: `Sources/WallspaceCore/Models/WallpaperModels.swift`
- Create: `Sources/WallspaceCore/Models/AutomationModels.swift`
- Create: `Sources/WallspaceCore/Models/AppStateModels.swift`
- Test: `Tests/WallspaceCoreTests/ModelCodableTests.swift`

**Interfaces:**
- Consumes: `WallspaceCoreInfo`
- Produces:
  - `WallpaperMediaKind`: `.video`, `.image`
  - `WallpaperSourceKind`: `.starter`, `.copiedImport`, `.watchedFolder`
  - `WallpaperAvailability`: `.available`, `.offlineMissing`
  - `WallpaperMetadata`: `width: Int`, `height: Int`, `fps: Double?`, `durationSeconds: Double?`, `fileSizeBytes: Int64`, `codec: String?`, computed `is4K: Bool` (`width >= 3840 || height >= 2160`)
  - `WallpaperItem`: `id: UUID`, `title: String`, `category: String`, `tags: [String]`, `isExclusive: Bool`, `isLockscreenExclusive: Bool`, `mediaKind: WallpaperMediaKind`, `sourceKind: WallpaperSourceKind`, `filePath: String`, `metadata: WallpaperMetadata`, `likesCount: Int`, `applyCount: Int`, `createdAt: Date`, `isLiked: Bool`, `availability: WallpaperAvailability`
  - `PlaybackSpeed`: enum `CaseIterable` (`.quarter` = `0.25`, `.half` = `0.5`, `.threeQuarters` = `0.75`, `.normal` = `1.0`, `.onePointTwoFive` = `1.25`, `.onePointFive` = `1.5`, `.double` = `2.0`) with `rate: Float` & `label: String`
  - `SortOption`: `.mostApplied`, `.mostLiked`, `.recentlyAdded`, `.nameAscending`
  - `PlaylistRotationInterval`: `.fiveMinutes`, `.fifteenMinutes`, `.thirtyMinutes`, `.oneHour`, `.threeHours`, `.daily` (`seconds: TimeInterval`)
  - `PlaylistSlot`: `.combined`, `.desktopOnly`, `.lockScreenOnly`
  - `WallpaperPlaylist`: `id: UUID`, `name: String`, `wallpaperIDs: [UUID]`, `rotationInterval: PlaylistRotationInterval`, `isShuffleEnabled: Bool`, `createdAt: Date`
  - `DayNightConfig`: `isEnabled: Bool`, `dayWallpaperID: UUID?`, `nightWallpaperID: UUID?`, `dayStartMinutes: Int` (default `420`), `nightStartMinutes: Int` (default `1140`), `applyToDesktop: Bool` (default `true`), `applyToLockScreen: Bool` (default `false`)
  - `LightDarkConfig`: `isEnabled: Bool`, `lightWallpaperID: UUID?`, `darkWallpaperID: UUID?`, `applyToDesktop: Bool` (default `true`), `applyToLockScreen: Bool` (default `false`)
  - `AutoPauseSettings`: `pauseOnFullscreen: Bool` (`true`), `pauseOnMaximizedWindow: Bool` (`false`), `pauseOnLowPowerMode: Bool` (`true`), `alwaysPauseOnBattery: Bool` (`false`), `pauseBelowBatteryPercent: Int` (`20`), `pausePlaylistsOnAutoPause: Bool` (`false`)
  - `LibraryDocument`: `schemaVersion: Int` (`1`), `items: [WallpaperItem]`, `customCategories: [String]`, `excludedWatchedPaths: [String]`
  - `PlaylistsDocument`: `schemaVersion: Int` (`1`), `playlists: [WallpaperPlaylist]`, `activeCombinedPlaylistID: UUID?`, `activeDesktopOnlyPlaylistID: UUID?`, `activeLockScreenOnlyPlaylistID: UUID?`
  - `AppStateDocument`: `schemaVersion: Int` (`1`), `globalDesktopWallpaperID: UUID?`, `perMonitorOverrides: [String: UUID]`, `lockScreenWallpaperID: UUID?`, `recentsIDs: [UUID]`, `playbackSpeed: PlaybackSpeed` (`.normal`), `preferOriginalQuality: Bool` (`true`), `syncStaticDesktopImage: Bool` (`true`), `showMenuBarIcon: Bool` (`true`), `keepRunningInMenuBar: Bool` (`true`), `cacheAutoClearIntervalDays: Int` (`0`), `dayNight: DayNightConfig`, `lightDark: LightDarkConfig`, `autoPause: AutoPauseSettings`, `watchedFolders: [String]`

- [ ] **Step 1: Create feature branch `feat/core-library-and-starters` from `main`**

Run: `git checkout -b feat/core-library-and-starters`

- [ ] **Step 2: Write failing Codable & default-value tests in `Tests/WallspaceCoreTests/ModelCodableTests.swift`**

```swift
func testSpecDefaultsAndCodableRoundTrip() throws {
    let state = AppStateDocument.default
    XCTAssertEqual(state.dayNight.dayStartMinutes, 420)
    XCTAssertEqual(state.dayNight.nightStartMinutes, 1140)
    XCTAssertEqual(state.autoPause.pauseBelowBatteryPercent, 20)
    XCTAssertFalse(state.autoPause.pausePlaylistsOnAutoPause)
    XCTAssertFalse(state.autoPause.pauseOnMaximizedWindow)
    XCTAssertTrue(state.preferOriginalQuality)
    XCTAssertTrue(state.syncStaticDesktopImage)
    XCTAssertEqual(PlaybackSpeed.allCases.map(\.rate), [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0])

    let meta4K = WallpaperMetadata(width: 3840, height: 2160, fps: 60, durationSeconds: 10, fileSizeBytes: 1024, codec: "hvc1")
    XCTAssertTrue(meta4K.is4K)
    let encoded = try JSONEncoder().encode(state)
    let decoded = try JSONDecoder().decode(AppStateDocument.self, from: encoded)
    XCTAssertEqual(decoded, state)
}
```

- [ ] **Step 3: Run test to verify it fails**

Run: `swift test --filter ModelCodableTests`
Expected: FAIL (missing model types).

- [ ] **Step 4: Implement `WallpaperModels.swift`, `AutomationModels.swift`, and `AppStateModels.swift`**

All structs/enums conform to `Sendable, Codable, Equatable` (and `Identifiable` where they carry `id: UUID`). Provide `.default` static factories on `DayNightConfig`, `LightDarkConfig`, `AutoPauseSettings`, `LibraryDocument`, `PlaylistsDocument`, and `AppStateDocument`.

- [ ] **Step 5: Run test to verify it passes and commit**

Run: `swift test --filter ModelCodableTests`
Expected: PASS.
Commit: `git add Sources/WallspaceCore/Models Tests/WallspaceCoreTests/ModelCodableTests.swift && git commit -m "feat(core): add WallspaceCore domain and settings models"`

---

### Task 3 (PR 1): StoragePaths, Atomic PersistenceStore & Rotating AppLogger

**Files:**
- Create: `Sources/WallspaceCore/Services/StoragePaths.swift`
- Create: `Sources/WallspaceCore/Services/PersistenceStore.swift`
- Create: `Sources/WallspaceCore/Services/AppLogger.swift`
- Test: `Tests/WallspaceCoreTests/PersistenceAndLoggerTests.swift`

**Interfaces:**
- Consumes: `LibraryDocument`, `PlaylistsDocument`, `AppStateDocument`
- Produces:
  - `StoragePaths`: `appSupportDirectory`, `cachesDirectory`, `logFileURL`, `libraryFileURL`, `playlistsFileURL`, `stateFileURL`, `mediaDirectory`, `startersDirectory`, `thumbnailsDirectory`, `staticFramesDirectory`, `preparedLockScreenDirectory`, `static var live: StoragePaths`, `static func temporary(baseURL: URL) -> StoragePaths`, `func ensureDirectoriesExist() throws`
  - `PersistenceStore` (`actor`): `init(paths: StoragePaths, logger: AppLogger?)`, `func load<T: Codable & Sendable>(_ type: T.Type, from url: URL, default defaultValue: @autoclosure () -> T) async -> T`, `func save<T: Codable & Sendable>(_ value: T, to url: URL) async throws`
  - `AppLogger` (`actor`): `enum Level: String, Sendable { case debug, info, warning, error }`, `init(logFileURL: URL, maxBytes: Int = 5 * 1024 * 1024)`, `func log(_ level: Level, category: String, _ message: String)`, `func readLogs() -> String`, `func clearLogs() throws`

- [ ] **Step 1: Write failing tests in `Tests/WallspaceCoreTests/PersistenceAndLoggerTests.swift`**

Include:
- `testAtomicSaveAndLoadRoundTrip`: saves `AppStateDocument`, reloads, asserts equality.
- `testCorruptJSONRecoveryCreatesBackup` (**Review Focus #1**): writes `"{broken json"` to `stateFileURL`, calls `load(AppStateDocument.self, from: ..., default: .default)`, asserts default returned AND a sibling `state.json.corrupt.*` backup file exists.
- `testLoggerWritesRotatesAtCapAndClears`: uses `maxBytes: 512`, logs 20 lines, asserts file size stays `<= 512` (or rotated cleanly), `readLogs()` contains latest entry, `clearLogs()` empties the file.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PersistenceAndLoggerTests`
Expected: FAIL.

- [ ] **Step 3: Implement `StoragePaths.swift`, `PersistenceStore.swift`, and `AppLogger.swift`**

`PersistenceStore.save` encodes with pretty-printed sorted keys and ISO-8601 dates, writes to a sibling temporary file, and atomically replaces `url` via `FileManager.replaceItemAt` (or `.atomic` write). On `JSONDecoder` failure in `load`, copies the corrupt file to `<filename>.corrupt.<unixTimestamp>`, logs an `.error` to `AppLogger`, and returns `defaultValue()`. `AppLogger` appends UTC ISO-8601 timestamped lines `[timestamp] [LEVEL] [category] message\n` and truncates/rotates to the newest half when exceeding `maxBytes`.

- [ ] **Step 4: Run test to verify it passes and commit**

Run: `swift test --filter PersistenceAndLoggerTests`
Expected: PASS.
Commit: `git add Sources/WallspaceCore/Services Tests/WallspaceCoreTests/PersistenceAndLoggerTests.swift && git commit -m "feat(core): add StoragePaths, atomic PersistenceStore, and rotating AppLogger"`

---

### Task 4 (PR 1): LocalLibraryStore, Editable Metadata, Watched-Folder Sync & User Collections

**Files:**
- Create: `Sources/WallspaceCore/Library/MediaFileSupport.swift`
- Create: `Sources/WallspaceCore/Library/LocalLibraryStore.swift`
- Create: `Sources/WallspaceCore/Services/UserCollectionStores.swift`
- Test: `Tests/WallspaceCoreTests/LocalLibraryStoreTests.swift`

**Interfaces:**
- Consumes: `WallpaperItem`, `LibraryDocument`, `AppStateDocument`, `StoragePaths`, `PersistenceStore`, `AppLogger`
- Produces:
  - `MediaFileSupport`: `static let supportedVideoExtensions: Set<String>` (`["mp4", "mov", "m4v"]`), `static let supportedImageExtensions: Set<String>` (`["png", "jpg", "jpeg", "heic", "webp"]`), `static func mediaKind(for url: URL) -> WallpaperMediaKind?`, `static func defaultTitle(for url: URL) -> String`, `static func inferredCategory(for fileURL: URL, watchedRoot: URL) -> String`
  - `MediaMetadataProbing` protocol: `func probe(url: URL) async throws -> WallpaperMetadata` (allows fast mock in Task 4 tests and real `AVFoundation` inspector in Task 5)
  - `LocalLibraryStore` (`actor`):
    - `init(paths: StoragePaths, persistence: PersistenceStore, metadataProbe: any MediaMetadataProbing, logger: AppLogger?)`
    - `func load() async -> LibraryDocument`
    - `func allItems() async -> [WallpaperItem]`
    - `func importCopy(from sourceURL: URL, category: String?, tags: [String]) async throws -> WallpaperItem`
    - `func registerStarter(fileURL: URL, title: String, category: String, tags: [String], isExclusive: Bool, isLockscreenExclusive: Bool) async throws -> WallpaperItem`
    - `func scanWatchedFolders(_ roots: [URL]) async -> [WallpaperItem]`
    - `func updateMetadata(id: UUID, title: String?, category: String?, tags: [String]?, isExclusive: Bool?, isLockscreenExclusive: Bool?) async throws -> WallpaperItem`
    - `func setLiked(id: UUID, isLiked: Bool) async throws -> WallpaperItem`
    - `func incrementApplyCount(id: UUID) async throws -> WallpaperItem`
    - `func addCustomCategory(_ name: String) async throws`
    - `func deleteItem(id: UUID) async throws`
    - `func query(search: String?, category: String?, mediaKind: WallpaperMediaKind?, onlyExclusive: Bool, onlyLockscreenExclusive: Bool, sort: SortOption, includeOffline: Bool) async -> [WallpaperItem]`
  - `UserCollectionStores` (`actor`):
    - `init(paths: StoragePaths, persistence: PersistenceStore)`
    - `func toggleLike(wallpaperID: UUID, library: LocalLibraryStore) async throws -> Bool`
    - `func recordApply(wallpaperID: UUID, library: LocalLibraryStore) async throws` (calls `library.incrementApplyCount`, prepends to `recentsIDs`, deduplicates, caps at 25, saves `state.json`)
    - `func recents() async -> [UUID]`

- [ ] **Step 1: Write failing tests in `Tests/WallspaceCoreTests/LocalLibraryStoreTests.swift`**

Include:
- `testCopyImportCopiesIntoManagedMediaAndDeleteRemovesOnlyInternalCopy`: imports a temp `.mp4` with `importCopy`, verifies a new file exists in `paths.mediaDirectory`, original still exists, `deleteItem` deletes the managed copy while original stays intact.
- `testWatchedFolderScanSkipsHiddenAndUnsupportedAndCorruptFiles` (**Review Focus #2**): creates a temp watched folder with `.DS_Store`, `notes.txt`, `SubNature/forest.mp4`, and a corrupt video where mock `metadataProbe` throws; asserts only `forest.mp4` is imported with category `"SubNature"` and title `"Forest"`.
- `testDeleteWatchedItemHidesWithoutTouchingDiskAndSurvivesRescan` (**Review Focus #3**): scans watched folder, deletes item, verifies disk file still exists, path is in `excludedWatchedPaths`, and calling `scanWatchedFolders` again does NOT re-import it.
- `testMissingWatchedFileBecomesOfflineAndRecoversPreservingLikes` (**Review Focus #4**): scans watched file, toggles like + records apply, removes file from disk, re-scans → asserts item stays in library with `availability == .offlineMissing`, `isLiked == true`, `applyCount == 1`; recreates file, re-scans → asserts `availability == .available` with same UUID and counters.
- `testMetadataEditAndQueryFilteringSorting`: edits title/category/tags/isExclusive, adds custom category, verifies search, category, exclusive, and `SortOption` queries.
- `testRecentsDedupAndCapAt25`: records 30 applies (with repeats), verifies count `== 25` and most-recent-first order.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter LocalLibraryStoreTests`
Expected: FAIL.

- [ ] **Step 3: Implement `MediaFileSupport.swift`, `LocalLibraryStore.swift`, and `UserCollectionStores.swift`**

Ensure `scanWatchedFolders` enumerates recursively skipping hidden files (`[.skipsHiddenFiles]`), resolves canonical paths (`standardizedFileURL.resolvingSymlinksInPath().path`), checks `excludedWatchedPaths`, transitions missing watched entries to `.offlineMissing`, and restores `.available` when found again.

- [ ] **Step 4: Run test to verify it passes and commit**

Run: `swift test --filter LocalLibraryStoreTests`
Expected: PASS.
Commit: `git add Sources/WallspaceCore/Library Sources/WallspaceCore/Services/UserCollectionStores.swift Tests/WallspaceCoreTests/LocalLibraryStoreTests.swift && git commit -m "feat(core): add LocalLibraryStore, watched reconciliation, and user collections"`

---

### Task 5 (PR 1): `FSEvents` Multi-Folder Watcher, MediaMetadataInspector, ThumbnailGenerator & VideoConversionService

**Files:**
- Create: `Sources/WallspaceCore/Library/FolderWatcher.swift`
- Create: `Sources/WallspaceCore/Library/MediaMetadataInspector.swift`
- Create: `Sources/WallspaceCore/Library/ThumbnailGenerator.swift`
- Create: `Sources/WallspaceCore/Library/VideoConversionService.swift`
- Test: `Tests/WallspaceCoreTests/MediaPipelineTests.swift`

**Interfaces:**
- Consumes: `MediaMetadataProbing`, `WallpaperMetadata`, `StoragePaths`, `AppLogger`
- Produces:
  - `FolderWatcher`: `init(debounceSeconds: TimeInterval = 0.4, onChange: @escaping @Sendable ([URL]) -> Void)`, `func watch(folders: [URL])`, `func stop()`
  - `MediaMetadataInspector: MediaMetadataProbing`: real `AVURLAsset` (video track naturalSize + preferredTransform, nominalFrameRate, duration, codec FourCC) + `CGImageSource` (image pixel width/height) + file size probe
  - `ThumbnailGenerator`: `init(paths: StoragePaths)`, `func thumbnailURL(for item: WallpaperItem, maxDimension: CGFloat = 640) async throws -> URL`, `func staticFrameURL(for item: WallpaperItem) async throws -> URL`
  - `VideoConversionService`: `init(paths: StoragePaths)`, `func prepareLockScreenAsset(for item: WallpaperItem) async throws -> URL` (exports HEVC `.mov` into `paths.preparedLockScreenDirectory` or returns cached converted URL)

- [ ] **Step 1: Write failing tests in `Tests/WallspaceCoreTests/MediaPipelineTests.swift`**

Write a tiny test helper that generates a 0.3s 320×180 `.mp4` via `AVAssetWriter` and a 64×64 `.png` via `CGImageDestination`, plus a 0-byte corrupt `.mp4`:
- `testMetadataInspectorProbesRealVideoAndImageAndRejectsCorruptFile` (**Review Focus #2**): verifies real video dimensions `320x180`, duration `> 0.1`, image dimensions `64x64`, and error thrown on 0-byte `.mp4`.
- `testThumbnailAndStaticFrameGenerationCachesOnDisk`: generates JPEG thumbnail & PNG static frame for the real video, asserts files exist in `thumbnailsDirectory` and `staticFramesDirectory` and second call returns cached path without rewriting.
- `testVideoConversionProducesHEVCMov`: converts the test `.mp4` via `prepareLockScreenAsset`, asserts output `.mov` exists in `preparedLockScreenDirectory` and is readable by `MediaMetadataInspector`.
- `testFolderWatcherDetectsNestedSubdirectoryCreation`: watches two temp directories, creates a file inside a nested subdirectory of folder #2, awaits debounced callback within 3 seconds, calls `stop()`.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter MediaPipelineTests`
Expected: FAIL.

- [ ] **Step 3: Implement `FolderWatcher.swift`, `MediaMetadataInspector.swift`, `ThumbnailGenerator.swift`, and `VideoConversionService.swift`**

Use CoreServices `FSEventStreamCreate` with `kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes` scheduled on a dedicated serial `DispatchQueue` (never main queue). Use `AVAssetImageGenerator` with `appliesPreferredTrackTransform = true` for thumbnails/static frames. Use `AVAssetExportSession(asset:presetName: AVAssetExportPresetHEVCHighestQuality)` (falling back to `AVAssetExportPresetHighestQuality` if unavailable on a clip) with `.mov` output in `VideoConversionService`.

- [ ] **Step 4: Run test to verify it passes and commit**

Run: `swift test --filter MediaPipelineTests`
Expected: PASS.
Commit: `git add Sources/WallspaceCore/Library Tests/WallspaceCoreTests/MediaPipelineTests.swift && git commit -m "feat(core): add FSEvents FolderWatcher, metadata inspector, thumbnails, and video conversion"`

---

### Task 6 (PR 1): Procedural Starter Pack Generator, CacheManager & DeepLinkParser

**Files:**
- Create: `Sources/WallspaceCore/Library/StarterWallpaperGenerator.swift`
- Create: `Sources/WallspaceCore/Services/CacheManager.swift`
- Create: `Sources/WallspaceCore/Services/DeepLinkParser.swift`
- Test: `Tests/WallspaceCoreTests/StarterCacheDeepLinkTests.swift`

**Interfaces:**
- Consumes: `StoragePaths`, `WallpaperItem`, `LocalLibraryStore`, `MediaMetadataProbing`, `AppLogger`
- Produces:
  - `StarterWallpaperSpec`: `slug`, `title`, `category`, `tags`, `isExclusive`, `isLockscreenExclusive`, `palette`
  - `StarterWallpaperGenerator`: `static let defaultSpecs: [StarterWallpaperSpec]` (6 specs: Abstract, Nature, Minimal, Space, Urban, Monochrome; at least 2 `isExclusive`, 2 `isLockscreenExclusive`), `init(paths: StoragePaths, metadataProbe: any MediaMetadataProbing = MediaMetadataInspector(), width: Int = 1280, height: Int = 720, fps: Int = 24, durationSeconds: Double = 4.0)`, `func ensureStartersExist(registerIn library: LocalLibraryStore) async throws -> [WallpaperItem]` (idempotent: skips existing files/registered paths)
  - `CacheManager`: `init(paths: StoragePaths)`, `func cacheSizeBytes() -> Int64`, `func clearCaches() throws` (deletes contents of `thumbnailsDirectory`, `staticFramesDirectory`, `preparedLockScreenDirectory` ONLY — strictly preserves `mediaDirectory` and `startersDirectory`)
  - `DeepLinkAction: Equatable, Sendable`: `.openWallpaper(UUID)`, `.applyWallpaper(UUID)`
  - `DeepLinkParser`: `static func parse(_ url: URL) -> DeepLinkAction?`

- [ ] **Step 1: Write failing tests in `Tests/WallspaceCoreTests/StarterCacheDeepLinkTests.swift`**

Include:
- `testStarterGeneratorCreatesSixPlayableLoopingMP4sAndIsIdempotent`: uses compact test dimensions (`320x180`, `fps: 10`, `durationSeconds: 0.4`), runs `ensureStartersExist` twice, asserts 6 `.mp4` files exist in `startersDirectory`, 6 `.starter` items exist in library (no duplicates on second run), and at least one is `isExclusive` and `isLockscreenExclusive`.
- `testCacheManagerClearsCachesButPreservesCustomMediaAndStarters`: places files in `thumbnailsDirectory`, `staticFramesDirectory`, `preparedLockScreenDirectory`, `mediaDirectory`, and `startersDirectory`; asserts `cacheSizeBytes() > 0`; calls `clearCaches()`; asserts `cacheSizeBytes() == 0` while `mediaDirectory` and `startersDirectory` files remain untouched.
- `testDeepLinkParserAcceptsValidAndRejectsMalformedURLs` (**Review Focus #5**): verifies `wallspace-local://wallpaper/<uuid>` → `.openWallpaper(uuid)` and `wallspace-local://apply/<uuid>` → `.applyWallpaper(uuid)`, and asserts `nil` for wrong scheme, unknown host, missing ID, non-UUID string, `wallspace-local://wallpaper/../../etc/passwd`, and extra trailing path segments.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter StarterCacheDeepLinkTests`
Expected: FAIL.

- [ ] **Step 3: Implement `StarterWallpaperGenerator.swift`, `CacheManager.swift`, and `DeepLinkParser.swift`**

Render smooth seamless looping animations (phase `t ∈ [0, 2π)` using `sin(t)`/`cos(t)` so frame 0 == frame N with zero seam) via CoreGraphics `CGContext` into `CVPixelBufferPool` + `AVAssetWriter` (`.h264` or `.hevc` `.mp4`).

- [ ] **Step 4: Run full test suite & build verification**

Run: `swift build && swift test`
Expected: All unit tests in `WallspaceCoreTests` and `WallspaceEngineTests` pass with 0 failures and 0 warnings on Swift 6 concurrency checks.

- [ ] **Step 5: Local commit for PR 1 and PAUSE for user review before push/PR**

Run:
```bash
git add Sources/WallspaceCore/ Tests/WallspaceCoreTests/
git commit -m "feat(core): add starter wallpaper generator, CacheManager, and DeepLinkParser"
```
**GATE:** Stop, summarize every file and capability added in PR 1, and ask the user for approval before pushing `feat/core-library-and-starters` and opening PR 1.
