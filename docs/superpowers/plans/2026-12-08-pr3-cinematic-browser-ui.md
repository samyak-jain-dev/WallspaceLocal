# WallspaceLocal — PR 3 (Cinematic Dark Browser UI) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the PR 0 placeholder window in `WallspaceApp` with the complete dark cinematic macOS wallpaper browser UI (`Home`, `Explore`, `Popular`, `Custom Studio`, `Fullscreen Preview` with editable Metadata Inspector & preview-only audio, `⌘K` Search Overlay, drag-and-drop/folder import, and `wallspace-local://` deep-link routing) wired live to `WallspaceCore` and `WallspaceEngine`.

**Architecture:** One `@MainActor @Observable AppViewModel` orchestrates `WallspaceCore` (`LocalLibraryStore`, `AppStateStore`, `UserCollectionStores`, `ThumbnailGenerator`, `StarterWallpaperGenerator`, `FolderWatcher`, `DeepLinkParser`) and `WallspaceEngine` (`DesktopWallpaperEngine`, `LockScreenWallpaperBridge`, `SystemScreenProvider`), driving focused SwiftUI views styled with a WCAG-AA-verified obsidian cinema token system (`WallspaceTheme`) and lightweight `NSViewRepresentable` `AVPlayerLayer` previews.

**Tech Stack:** Swift 6.4 (SwiftPM, macOS 15.0+), `SwiftUI`, `AppKit`, `AVFoundation`, `UniformTypeIdentifiers`, `WallspaceCore`, `WallspaceEngine`, Apple Swift `Testing`.

**Spec:** `/Users/samyakjain/Desktop/WallspaceLocal/docs/superpowers/specs/2026-12-08-wallspacelocal-design.md`

## Design Read & Antislop Constraints (DURING Mode Active)

> Reading this as: native macOS live-wallpaper media browser for desktop aesthetics enthusiasts and creators, in a dark cinema screening-room visual language (requested Wallspace parity), dial **ENERGY 2 / RHYTHM 2 / MOTION 2**.

- **Verified WCAG AA Palette (`WallspaceTheme`, checked via `contrast-check.py`)**:
  - `canvas`: `#0B0C0F` (deep obsidian — dark mode is required because live video/photo wallpapers are washed out by bright chrome, R-21)
  - `surface`: `#14161B` | `surfaceElevated`: `#1E212A`
  - `subtleBorder`: `#2A2E38` (decorative hairline) | `controlBorder`: `#687084` (3.65:1 on `#14161B`, 3.95:1 on `#0B0C0F` — passes WCAG 1.4.11 non-text 3:1)
  - `textPrimary`: `#F5F6F8` (18.09:1 / 16.74:1 / 14.87:1) | `textSecondary`: `#A7AEBC` (8.78:1 / 8.12:1 / 7.21:1) | `textMuted`: `#949CAE` (6.57:1 on `#14161B`)
  - Single deliberate accent: `accent`: `#5B3DF5` (`#FFFFFF` on `#5B3DF5` = 6.12:1) and `accentReadable`: `#A896FF` (7.30:1 on `#14161B`) — reserved ONLY for primary Apply CTA, active tab underline/indicator, and keyboard focus ring.
  - Status colors: `dangerText` `#FF7B86` (7.26:1), `dangerFill` `#C93545` (`#FFFFFF` = 5.15:1), `successText` `#5CE0A0` (10.88:1), `warningText` `#F5C26B` (11.04:1).
  - Hero scrim: linear bottom-to-top gradient from `rgba(11,12,15,0.92)` to `rgba(11,12,15,0.0)` behind hero text & controls so white text holds >= 4.5:1 over bright video frames.
- **Hard-Gate & Purpose-Gate Rules**:
  - **Zero em dashes (`—`)** in any UI copy, placeholder, toast, or code comment (R-02).
  - **Zero decorative emoji** anywhere in UI copy or headings (R-04). Use relevant macOS SF Symbols with explicit `.accessibilityLabel(...)` on every icon-only control (R-39).
  - **Zero dead navigation or dead buttons**: top bar contains ONLY implemented PR 3 destinations (`Home`, `Explore`, `Popular`, `Custom`, `Search ⌘K`, `Import`). Playlists and Settings arrive in PR 4 and PR 5 (R-24, R-26).
  - **Glassmorphism & Glow caps**: blur material used ONLY on `SearchOverlayView` backdrop (1 element, R-10); zero decorative glows (R-13); shadows ONLY on floating overlays (`SearchOverlayView`, `ToastBannerView`, R-12).
  - **Radius scale**: Hero `16pt`, cards `12pt`, buttons & inputs `8pt`, functional metadata badges `6pt` (no uniform pill-everything, R-11).
  - **Three UI states on every data view**: explicit Loading (named progress text), Empty (specific cause + action button), and Error (actionable toast/banner) (R-27).
  - **Keyboard & Reduced Motion**: `⌘K` Search, `Escape` closes overlays/Fullscreen Preview, `⌘1`–`⌘4` tabs, `⌘I` import, visible focus rings, pointing-hand cursor on interactive elements, hero carousel pause/prev/next controls, and disabling auto-advance + hover video under `accessibilityReduceMotion` (R-19, R-32, R-39).
  - **Real data only**: show ONLY real observed metadata (`width x height`, `fps`, `duration`, `is4K`, local `applyCount`, `likesCount`, real display names). Never invent statistics (R-17, R-36, R-38).

## Global Constraints

- Host toolchain: macOS 27.2.1 (`arm64`), Apple Swift 6.4.2 CLI, no `Xcode.app`.
- Minimum deployment target: `.macOS(.v15)` (macOS 15.0+).
- Zero third-party SwiftPM dependencies; Apple system frameworks only.
- Test framework: Apple Swift Testing (`import Testing`, `@Suite`, `@Test`, `#expect`).
- Desktop engine remains strictly muted; audio toggle/volume is ONLY inside `FullscreenPreviewView`.
- Git approval gate: commit locally ONLY on `feat/cinematic-browser-ui`; NEVER push or open PR without explicit user approval.

## Review Focus

1. **Preview `AVPlayer` decoder leaks** — `HoverVideoPreviewView` and `FullscreenPreviewView` must tear down `AVQueuePlayer` / `AVPlayerLooper` on unhover, tab switch, and `dismantleNSView` so zero decoders linger (pinned in Tasks 1 & 4).
2. **Stale async thumbnail assignment on recycled cells** — `WallpaperCardView` uses `.task(id: item.id)` and verifies `item.id` before updating image state (pinned in Task 1).
3. **Dirty drag-and-drop / file-picker batches** — `AppViewModel.importFiles(_:)` imports all valid siblings and reports a clear error toast for rejected directories/unsupported/corrupt files without aborting valid ones (pinned in Tasks 1 & 3).
4. **Early or invalid `wallspace-local://` deep links** — `AppViewModel` queues deep links arriving before `bootstrap()` finishes and shows a warning toast for unknown or offline UUIDs (pinned in Tasks 1 & 5).
5. **Metadata editor validation & live refresh** — trims whitespace, rejects empty titles cleanly, prevents duplicate custom categories, and refreshes filtered lists immediately after save (pinned in Tasks 1 & 4).

---

## File Structure

- Modify: `Package.swift` — add `WallspaceAppTests` target (with CLT testing plugin path) to test `AppViewModel` directly.
- Create: `Sources/WallspaceApp/Theme/WallspaceTheme.swift` — verified WCAG AA palette, typography, spacing, radii, button styles, cursor & focus helpers.
- Create: `Sources/WallspaceApp/AppViewModel.swift` — `@MainActor @Observable` app state & command coordinator wiring `WallspaceCore` + `WallspaceEngine`.
- Create: `Sources/WallspaceApp/Views/Components/HoverVideoPreviewView.swift` — `NSViewRepresentable` looping `AVPlayerLayer` with optional preview-only audio and strict teardown.
- Create: `Sources/WallspaceApp/Views/Components/WallpaperCardView.swift` — 16:9 card with async cached thumbnail, hover preview, real badges, quick Apply/Like, offline indicator.
- Create: `Sources/WallspaceApp/Views/Components/ApplyTargetPicker.swift` — target selector (`All Displays`, specific display names, `Lock Screen`).
- Create: `Sources/WallspaceApp/Views/Components/ToastBannerView.swift` — non-blocking info/warning/error toast with dismiss button.
- Create: `Sources/WallspaceApp/Views/Components/SearchOverlayView.swift` — floating `⌘K` spotlight search modal with Escape close.
- Create: `Sources/WallspaceApp/Views/HomeView.swift` — hero carousel with live preview + scrim + pause/prev/next controls and curated horizontal rows.
- Create: `Sources/WallspaceApp/Views/ExploreView.swift` — search bar, category/media filter chips, Discover/Latest strips, and responsive 3–4 column grid.
- Create: `Sources/WallspaceApp/Views/PopularView.swift` — sortable grid (`Most Applied`, `Most Liked`, `Recently Added`, `Name`) backed by local counters.
- Create: `Sources/WallspaceApp/Views/CustomView.swift` — Favorites, Recents, Custom Imports with drag-drop + `NSOpenPanel`, and multi-folder watched-folder manager.
- Create: `Sources/WallspaceApp/Views/FullscreenPreviewView.swift` — full-window live video/image preview, preview-only audio toggle + volume, playback speed picker, Apply target, editable Metadata Inspector, Reveal in Finder, safe Delete.
- Create: `Sources/WallspaceApp/Views/RootShellView.swift` — custom dark top navigation bar, tab content router, keyboard shortcuts, and modal overlays.
- Create: `Sources/WallspaceApp/AppDelegate.swift` — `NSApplicationDelegate` handling `wallspace-local://` deep links, window configuration, and reopen behavior.
- Modify: `Sources/WallspaceApp/WallspaceAppMain.swift` — wire `AppDelegate`, `AppViewModel`, dark window chrome, and keyboard menu commands.
- Test: `Tests/WallspaceAppTests/AppViewModelTests.swift`

---

### Task 1: `WallspaceTheme`, `AppViewModel`, Shared UI Components & `WallspaceAppTests`

**Files:**
- Modify: `Package.swift`
- Create: `Sources/WallspaceApp/Theme/WallspaceTheme.swift`
- Create: `Sources/WallspaceApp/AppViewModel.swift`
- Create: `Sources/WallspaceApp/Views/Components/HoverVideoPreviewView.swift`
- Create: `Sources/WallspaceApp/Views/Components/WallpaperCardView.swift`
- Create: `Sources/WallspaceApp/Views/Components/ApplyTargetPicker.swift`
- Create: `Sources/WallspaceApp/Views/Components/ToastBannerView.swift`
- Test: `Tests/WallspaceAppTests/AppViewModelTests.swift`

**Interfaces:**
- Consumes: `WallspaceCore` (`StoragePaths`, `PersistenceStore`, `AppLogger`, `AppStateStore`, `LocalLibraryStore`, `UserCollectionStores`, `ThumbnailGenerator`, `VideoConversionService`, `StarterWallpaperGenerator`, `FolderWatcher`, `DeepLinkParser`, all models) and `WallspaceEngine` (`DisplayDescriptor`, `ScreenProviding`, `MonitorObserving`, `StaticWallpaperApplier`, `LockScreenWallpaperControlling`, `LockScreenWallpaperBridge`, `DesktopWallpaperEngine`)
- Produces:
  - `WallspaceTab`: `.home`, `.explore`, `.popular`, `.custom` (`CaseIterable, Identifiable, Sendable`)
  - `ApplyTarget`: `.allDisplays`, `.display(String)`, `.lockScreen` (`Equatable, Hashable, Sendable`)
  - `AppToast`: `id: UUID`, `kind: Kind` (`.info`, `.success`, `.warning`, `.error`), `message: String`
  - `AppLoadingState`: `.idle`, `.loading(String)`, `.ready`, `.failed(String)`
  - `@MainActor @Observable final class AppViewModel`:
    - Injectable `init(...)` for tests (accepting temporary `StoragePaths`, `ScreenProviding`, `MonitorObserving`, `DesktopImageApplying`, `DesktopWallpaperEngine.SurfaceFactory`, custom starter generator dimensions) + `static func makeLive() -> AppViewModel`
    - State: `selectedTab: WallspaceTab`, `loadingState: AppLoadingState`, `items: [WallpaperItem]`, `customCategories: [String]`, `watchedFolders: [String]`, `recentsIDs: [UUID]`, `displays: [DisplayDescriptor]`, `activeAssignments: [String: UUID]`, `activeLockScreenWallpaperID: UUID?`, `selectedApplyTarget: ApplyTarget`, `playbackSpeed: PlaybackSpeed`, `isSearchOverlayPresented: Bool`, `searchOverlayQuery: String`, `exploreSearchQuery: String`, `exploreSelectedCategory: String?`, `exploreMediaFilter: WallpaperMediaKind?`, `exploreOnlyExclusive: Bool`, `exploreOnlyLockscreenExclusive: Bool`, `popularSortOption: SortOption`, `popularMediaFilter: WallpaperMediaKind?`, `fullscreenItemID: UUID?`, `activeToast: AppToast?`, `discoverOrderSeed: UInt64`
    - Derived collections: `availableItems`, `heroItems`, `recentItems`, `favoriteItems`, `exclusiveItems`, `lockscreenExclusiveItems`, `customImportedItems`, `categorySections`, `exploreFilteredItems`, `discoverItems`, `latestItems`, `popularItems`, `searchOverlayResults`, `fullscreenItem`, `allCategories`
    - Actions: `bootstrap() async`, `refreshDisplays()`, `apply(_ item: WallpaperItem, target: ApplyTarget? = nil) async`, `clearLockScreenOverride() async`, `setPlaybackSpeed(_ speed: PlaybackSpeed) async`, `toggleLike(_ item: WallpaperItem) async`, `importFiles(_ urls: [URL]) async`, `addWatchedFolder(_ url: URL) async`, `removeWatchedFolder(_ path: String) async`, `rescanWatchedFolders() async`, `updateMetadata(for id: UUID, title: String, category: String, tags: [String], isExclusive: Bool, isLockscreenExclusive: Bool) async -> Bool`, `addCustomCategory(_ name: String) async -> Bool`, `deleteWallpaper(_ item: WallpaperItem) async`, `openFullscreen(_ item: WallpaperItem)`, `closeFullscreen()`, `openSearchOverlay()`, `closeSearchOverlay()`, `handleDeepLink(_ url: URL) async`, `reshuffleDiscover()`, `dismissToast()`, `thumbnailURL(for item: WallpaperItem, maxDimension: CGFloat) async -> URL?`, `shutdown()`
  - `WallspaceTheme`, `HoverVideoPreviewView`, `WallpaperCardView`, `ApplyTargetPicker`, `ToastBannerView`.

- [ ] **Step 1: Add `WallspaceAppTests` target in `Package.swift` and write failing `Tests/WallspaceAppTests/AppViewModelTests.swift`**
Cover:
1. `testBootstrapGeneratesStartersAndPopulatesHomeRows`: boots `AppViewModel` with compact starter dimensions (`320x180`, `0.2s`), verifies `loadingState == .ready`, 6 starter items loaded, `heroItems`, `exclusiveItems`, `lockscreenExclusiveItems`, and `categorySections` populated.
2. `testApplyTargetsRecordRecentsAndRespectLockScreenArbitration`: applies to `.allDisplays`, `.display("2")`, and `.lockScreen`, asserting `activeAssignments`, `recentsIDs`, `activeLockScreenWallpaperID`, and zero Desktop `setDesktopImage` collisions when Lock Screen is active.
3. `testExploreFilteringPopularSortingAndSearchOverlay`: verifies category chip filtering, Monochrome & Lockscreen Exclusive filters, media-type filter, case-insensitive search, `discoverItems` reshuffle, and all 4 `SortOption` orderings on `popularItems`.
4. `testImportBatchHandlesMixedValidAndInvalidFiles` (**Review Focus #3**): passes a valid `.png`, a directory named `fake.mp4/`, and an unsupported `.txt` file to `importFiles(_:)`; asserts the `.png` is imported cleanly AND `activeToast?.kind == .warning` or `.error` reports the skipped entries without crashing.
5. `testMetadataUpdateValidationAndCustomCategories` (**Review Focus #5**): rejects blank title (returns `false` + warning toast), accepts valid edited title/category/tags/flags (returns `true` + refreshes `items`), adds custom category without duplicates.
6. `testDeepLinkQueuedBeforeBootstrapAndRejectsInvalidOrUnknown` (**Review Focus #4**): calls `handleDeepLink(wallspace-local://wallpaper/<validID>)` BEFORE `bootstrap()`, runs `bootstrap()`, verifies `fullscreenItemID == validID`; calls `handleDeepLink(wallspace-local://apply/<validID>)`, verifies wallpaper applied; calls with unknown UUID & traversal URL, verifies warning toast and no crash.
7. `testWatchedFolderAddScanAndDeleteCatalogOnly`: adds watched folder, verifies item appears, deletes item, verifies original disk file remains intact and catalog drops it.

- [ ] **Step 2: Run focused test to verify RED**
Run: `swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal --filter AppViewModelTests`
Expected: FAIL.

- [ ] **Step 3: Implement `WallspaceTheme.swift`, `AppViewModel.swift`, `HoverVideoPreviewView.swift`, `WallpaperCardView.swift`, `ApplyTargetPicker.swift`, and `ToastBannerView.swift`**
Pay careful attention to:
- `HoverVideoPreviewView` (`NSViewRepresentable`): uses `AVQueuePlayer` + `AVPlayerLooper` + `AVPlayerLayer` (`.resizeAspectFill`), supports `isMuted: Bool` and `volume: Float` (always muted on cards/hero, optionally unmuted ONLY when `FullscreenPreviewView` passes `isMuted: false`), and tears down player/looper cleanly in `dismantleNSView` and when `isPlaying == false` (**Review Focus #1**).
- `WallpaperCardView`: uses `.task(id: item.id)` for async thumbnail loading, guards against stale IDs (**Review Focus #2**), respects `accessibilityReduceMotion` before starting hover playback, applies verified WCAG AA tokens from `WallspaceTheme`, and gives every icon-only button `.accessibilityLabel(...)`.
- Note: in `Package.swift`, if testing an executable target directly hits a SwiftPM `@main` linkage issue on Swift 6.4 CLT, verify during Step 2/4 and if needed keep `@main` in a minimal `WallspaceAppLauncher` or verify SwiftPM executable-target testability cleanly!

- [ ] **Step 4: Run full `swift test` to verify GREEN**
Run: `swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal`
Expected: All tests across `WallspaceCoreTests`, `WallspaceEngineTests`, and `WallspaceAppTests` pass with 0 Swift compiler warnings/errors.

- [ ] **Step 5: Commit locally on `feat/cinematic-browser-ui`**
`git add Package.swift Sources/WallspaceApp/Theme Sources/WallspaceApp/AppViewModel.swift Sources/WallspaceApp/Views/Components Tests/WallspaceAppTests/AppViewModelTests.swift && git commit -m "feat(ui): add WallspaceTheme, AppViewModel, and reusable media card components"`

---

### Task 2: `HomeView` & `ExploreView`

**Files:**
- Create: `Sources/WallspaceApp/Views/HomeView.swift`
- Create: `Sources/WallspaceApp/Views/ExploreView.swift`

**Interfaces:**
- Consumes: `AppViewModel`, `WallspaceTheme`, `WallpaperCardView`, `HoverVideoPreviewView`, `ApplyTargetPicker`
- Produces:
  - `HomeView(viewModel: AppViewModel)`
  - `ExploreView(viewModel: AppViewModel)`

- [ ] **Step 1: Implement `HomeView.swift`**
- Loading state (`AppLoadingState.loading(message)`), Error state (with `Retry` button), Empty state (with `Import Wallpaper` button).
- Full-width hero stage (rounded `16pt`, min height `400pt`, max `480pt`) displaying the featured wallpaper with live `HoverVideoPreviewView` (muted, disabled under `accessibilityReduceMotion` or when carousel paused), bottom dark scrim gradient (`rgba(11,12,15,0.92)` -> transparent) guaranteeing >= 4.5:1 contrast across the entire hero text area, real resolution/`4K`/FPS/duration metadata line, primary `Apply Wallpaper` button (`#5B3DF5`), inline `ApplyTargetPicker`, `Like` toggle button, `Preview` button, and explicit `Previous` / `Pause Auto-Advance` / `Next` hero carousel controls (auto-advance every 8s ONLY when `!reduceMotion && !isCarouselPaused && heroItems.count > 1`).
- Horizontal scrolling carousels (rendered only when non-empty): `Continue / Recents`, `Favorites`, `Exclusive`, `Lock Screen Exclusive`, `Custom Imports`, and per-category sections (`categorySections`). Vary hero vs row visual hierarchy (RHYTHM 2).

- [ ] **Step 2: Implement `ExploreView.swift`**
- Search input with `Clear` button, Category filter chip strip (`All`, `Exclusive`, `Lock Screen`, `Monochrome`, plus all built-in & custom categories), Media-type filter (`All`, `Live Video`, `Static`), active-filter reset button.
- When unfiltered: compact `Discover` horizontal strip (with real `Shuffle` action button calling `viewModel.reshuffleDiscover()`) and `Latest` horizontal strip above the main grid (varied rhythm, R-05).
- Responsive 3–4 column `LazyVGrid` (`GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 16)`) of `WallpaperCardView`s.
- Explicit filtered-empty state ("No wallpapers match your current search or filters" + `Reset Filters` button) and Loading/Error states.

- [ ] **Step 3: Build & run full `swift test`**
Run: `swift build --package-path /Users/samyakjain/Desktop/WallspaceLocal && swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal`
Expected: 0 Swift compiler warnings/errors, all tests pass.

- [ ] **Step 4: Commit locally on `feat/cinematic-browser-ui`**
`git add Sources/WallspaceApp/Views/HomeView.swift Sources/WallspaceApp/Views/ExploreView.swift && git commit -m "feat(ui): add HomeView hero carousel and ExploreView search and filter grid"`

---

### Task 3: `PopularView` & `CustomView` (Custom Studio, Favorites, Recents, Import, Watched Folders)

**Files:**
- Create: `Sources/WallspaceApp/Views/PopularView.swift`
- Create: `Sources/WallspaceApp/Views/CustomView.swift`

**Interfaces:**
- Consumes: `AppViewModel`, `WallspaceTheme`, `WallpaperCardView`
- Produces:
  - `PopularView(viewModel: AppViewModel)`
  - `CustomView(viewModel: AppViewModel)`

- [ ] **Step 1: Implement `PopularView.swift`**
- Header bar with sort picker (`Most Applied`, `Most Liked`, `Recently Added`, `Name A to Z`) and media-type filter (`All`, `Live Video`, `Static`).
- Responsive 3–4 column `LazyVGrid` of `WallpaperCardView`s displaying real local apply count and like count badges when `> 0` (zero invented metrics, R-17).
- Explicit Loading, Empty (with `Reset Filters` or `Import Wallpaper` action), and Error states.

- [ ] **Step 2: Implement `CustomView.swift`**
- Sub-navigation segmented tabs inside Custom Studio: `My Imports`, `Favorites`, `Recents`, `Watched Folders`.
- Drag-and-drop import zone (`.onDrop(of: [.fileURL], isTargeted: $isDropTargeted)`) with clear visual border feedback + native `NSOpenPanel` `Import Files` button (filtered to `supportedVideoExtensions` + `supportedImageExtensions`, allowing multiple file selection).
- `Watched Folders` panel: lists every configured watched folder path, `Add Folder` button (`NSOpenPanel` directories only), `Rescan Folders` button, `Reveal in Finder`, and `Remove` button, plus plain-English note explaining that deleting a watched wallpaper hides it from the catalog without deleting the original file on disk.
- Clear empty states for each sub-tab (`My Imports`: "No imported wallpapers yet. Drop videos or images here, or click Import Files."; `Favorites`: "No favorites yet. Click the heart on any wallpaper to save it here."; `Recents`: "No recently applied wallpapers yet. Apply a wallpaper to build your history."; `Watched Folders`: "No watched folders yet. Add a folder to automatically keep its videos and images synced.").

- [ ] **Step 3: Build & run full `swift test`**
Run: `swift build --package-path /Users/samyakjain/Desktop/WallspaceLocal && swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal`
Expected: 0 Swift compiler warnings/errors, all tests pass.

- [ ] **Step 4: Commit locally on `feat/cinematic-browser-ui`**
`git add Sources/WallspaceApp/Views/PopularView.swift Sources/WallspaceApp/Views/CustomView.swift && git commit -m "feat(ui): add PopularView sortable grid and CustomView import studio"`

---

### Task 4: `FullscreenPreviewView` (Live Preview, Preview Audio, Playback Speed & Editable Metadata Inspector)

**Files:**
- Create: `Sources/WallspaceApp/Views/FullscreenPreviewView.swift`

**Interfaces:**
- Consumes: `AppViewModel`, `WallspaceTheme`, `HoverVideoPreviewView`, `ApplyTargetPicker`
- Produces:
  - `FullscreenPreviewView(item: WallpaperItem, viewModel: AppViewModel)`

- [ ] **Step 1: Implement `FullscreenPreviewView.swift`**
- Full-window dark cinema overlay covering the main window (dismissable via `Close` button or `Escape` key via `.onExitCommand` / `.keyboardShortcut(.cancelAction)`).
- Center stage renders live looping `HoverVideoPreviewView` (for `.video`, honoring `viewModel.playbackSpeed.rate`, local `isPreviewPaused` play/pause control, and **preview-only** `isAudioMuted` toggle + volume slider `0...1` — desktop wallpapers stay muted!) or full-resolution `NSImage` (for `.image`).
- Bottom HUD bar over a dark contrast scrim:
  - Left: Wallpaper title, real technical metadata (`3840x2160` + `4K` badge when `is4K`, fps, duration, file size, source kind).
  - Right: `ApplyTargetPicker`, primary `Apply` button (`#5B3DF5`), `PlaybackSpeed` menu (`0.25x`–`2.0x`), preview play/pause button, preview-only audio mute/volume control (video only), `Like` button, `Reveal in Finder` (`NSWorkspace.shared.activateFileViewerSelecting`), `Inspector` toggle button, and `Delete` button (opens confirmation alert clearly stating whether it removes the internal copy or only hides the watched file without touching disk!).
- Collapsible right-hand **Editable Metadata Inspector** (`320pt` width):
  - Visible labels on every form field (R-39): `Title`, `Category` picker (plus inline `New Category` text field + `Add` button), `Tags (comma-separated)`, `Exclusive` toggle, `Lock Screen Exclusive` toggle, `Save Changes` button (disabled while title is empty/blank or unchanged), and read-only technical details (path, resolution, codec, fps, duration, applies, likes).
  - Resyncs draft form state cleanly whenever `item.id` changes.

- [ ] **Step 2: Build & run full `swift test`**
Run: `swift build --package-path /Users/samyakjain/Desktop/WallspaceLocal && swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal`
Expected: 0 Swift compiler warnings/errors, all tests pass.

- [ ] **Step 3: Commit locally on `feat/cinematic-browser-ui`**
`git add Sources/WallspaceApp/Views/FullscreenPreviewView.swift && git commit -m "feat(ui): add FullscreenPreviewView with preview audio and editable metadata inspector"`

---

### Task 5: `SearchOverlayView`, `RootShellView`, `AppDelegate` & `WallspaceAppMain` Live App Wiring

**Files:**
- Create: `Sources/WallspaceApp/Views/Components/SearchOverlayView.swift`
- Create: `Sources/WallspaceApp/Views/RootShellView.swift`
- Create: `Sources/WallspaceApp/AppDelegate.swift`
- Modify: `Sources/WallspaceApp/WallspaceAppMain.swift`

**Interfaces:**
- Consumes: `AppViewModel`, `WallspaceTheme`, `HomeView`, `ExploreView`, `PopularView`, `CustomView`, `FullscreenPreviewView`, `ToastBannerView`
- Produces:
  - `SearchOverlayView(viewModel: AppViewModel)` (the sole frosted-glass surface in the app, R-10; instant search across title/category/tags, `Escape` closes, row click opens preview, quick `Apply` button on each result)
  - `RootShellView(viewModel: AppViewModel)` (custom dark titlebar top bar with `WallspaceLocal` brand text, 4 working nav tabs `Home`, `Explore`, `Popular`, `Custom`, `Search ⌘K` button, `Import` button, active Lock Screen indicator/clear pill when set, tab content router, `FullscreenPreviewView` overlay, `SearchOverlayView` overlay, `ToastBannerView`)
  - `AppDelegate: NSObject, NSApplicationDelegate` (receives `application(_:open:)` URLs for `wallspace-local://` deep links and forwards to `viewModel.handleDeepLink(_:)`, configures dark titlebar chrome, keeps `.regular` activation policy & clean window reopen on Dock click, calls `viewModel.shutdown()` on `applicationWillTerminate`)
  - `WallspaceAppMain`: live `@main struct WallspaceAppMain: App` wiring `@NSApplicationDelegateAdaptor(AppDelegate.self)`, `.preferredColorScheme(.dark)`, `.windowStyle(.hiddenTitleBar)`, default window size `1240x820` (min `900x620`), and keyboard menu commands (`⌘K` Search, `⌘1`–`⌘4` Tabs, `⌘I` Import).

- [ ] **Step 1: Implement `SearchOverlayView.swift`, `RootShellView.swift`, `AppDelegate.swift`, and update `WallspaceAppMain.swift`**
Keep zero dead links, zero em dashes, zero decorative emoji, and clean Swift 6 `@MainActor` isolation.

- [ ] **Step 2: Run full build, full test suite, and `.app` bundle verification**
Run:
```bash
swift build --package-path /Users/samyakjain/Desktop/WallspaceLocal
swift test --package-path /Users/samyakjain/Desktop/WallspaceLocal
/Users/samyakjain/Desktop/WallspaceLocal/scripts/build-app.sh debug && codesign --verify --deep --strict /Users/samyakjain/Desktop/WallspaceLocal/dist/WallspaceLocal.app
```
Expected: 0 Swift compiler warnings/errors, all tests pass, `dist/WallspaceLocal.app` builds and verifies cleanly.

- [ ] **Step 3: Commit locally on `feat/cinematic-browser-ui` and proceed to Whole-Branch Final Review + Antislop Delivery Gate**
`git add docs/superpowers/plans/2026-12-08-pr3-cinematic-browser-ui.md Sources/WallspaceApp/ && git commit -m "feat(ui): wire RootShellView, SearchOverlayView, AppDelegate, and live WallspaceAppMain"`
**GATE:** Run whole-branch final review AND run the complete **antislop Delivery Gate** (including launching `dist/WallspaceLocal.app` to verify live rendering & behavior!), then STOP, explain every file added in PR 3, and ask the user before pushing `feat/cinematic-browser-ui` and opening PR #3.
