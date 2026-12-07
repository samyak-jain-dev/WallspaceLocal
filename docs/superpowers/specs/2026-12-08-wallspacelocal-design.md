# WallspaceLocal — Design Specification

Date: 2026-12-08  
Status: Ready for User Approval (builder-reviewed)  
Target Directory: `/Users/samyakjain/Desktop/WallspaceLocal`

---

## 1. Intent & Why

Build **WallspaceLocal**, a 100% local, offline-first macOS live wallpaper application delivering full feature parity with `/Applications/Wallspace.app` (v1.7.2) **including every Wallspace Pro premium feature unlocked locally** (statically verified via REA: `ev_38a4dd24`, `ev_05618e4d`, `ev_3c31470b`, `ev_14f91caf`, `ev_5530f241`, `ev_7fd189da`, `Products.storekit`, and binary feature inspection).

The user wants every free and Pro capability of Wallspace running solely on their local Mac—with zero cloud servers, zero accounts, zero paywalls, zero analytics, and zero external updaters—hosted in a brand-new standalone GitHub repository and built incrementally through small, reviewable feature pull requests.

---

## 2. Wallspace Pro & Core Feature Parity (All Unlocked Locally)

Every Wallspace free and **Wallspace Pro** feature is included and permanently unlocked:

### 2.1 Wallspace Pro Premium Features (Unlocked)
1. **Unlimited Playlists & Scoped Slots**:
   - Create, rename, reorder, and delete unlimited playlists (no free-tier cap).
   - Dedicated `CreatePlaylistSheet` + wallpaper picker + add-to-playlist popover on every card/preview.
   - Independent active playlist slots matching Wallspace.app: **Combined**, **Desktop-only**, and **Lock Screen-only**, plus shuffle toggle and configurable rotation interval (`5m`, `15m`, `30m`, `1h`, `3h`, `Daily`).
2. **Lock Screen Wallpaper Support & Conversion Pipeline**:
   - Independent Lock Screen apply target, **Lockscreen Exclusive** filter chip/collection, and `VideoConversionService` (HEVC `.mov` export/frame preparation).
   - Active `LockScreenWallpaperBridge` using `NSWorkspace.shared.setDesktopImageURL` static-frame sync on this CLI toolchain, plus an isolated ExtensionKit (`com.apple.wallpaper`) `.appex` source/protocol seam ready to compile and sign if Xcode.app is installed later.
3. **Per-Monitor Independent Wallpapers**:
   - Assign distinct live or static wallpapers to each connected `NSScreen` (persisted by `CGDirectDisplayID`), auto-reapplied at priority #1 on app launch and monitor hotplug/reconfiguration.
4. **Day/Night Time Wallpaper Scheduler**:
   - Single scheduler configuration with distinct Day & Night wallpapers, configurable start times (minutes since midnight, default `07:00` Day / `19:00` Night), independent `applyToDesktop` and `applyToLockScreen` toggles, and exact boundary + sleep-wake fallback timers.
5. **Light/Dark Mode Wallpaper Switcher**:
   - Single configuration with distinct Light & Dark wallpapers observing macOS `AppleInterfaceThemeChangedNotification`, with independent `applyToDesktop` and `applyToLockScreen` toggles.
6. **4K Original Quality & Curated Exclusive Collections**:
   - Original-quality / 4K (`3840x2160+`) playback toggle (`fullscreenPrefersOriginalQuality`), resolution/FPS badges (`4K`, `HD`), and unlocked curated sections (**Exclusive**, **Lockscreen Exclusive**, **Monochrome**, **Discover**, **Popular**, **Latest**).
7. **Custom Wallpaper Studio & Recursive Watched Folders**:
   - Dedicated **Custom** view with drag-and-drop & file picker import (`.mp4`, `.mov`, `.m4v`, `.png`, `.jpg`, `.jpeg`, `.heic`, `.webp`), editable title/category/tags, custom categories, and **multiple recursive watched folders** monitored via CoreServices `FSEvents`.
   - Custom imports are preserved when clearing caches.
8. **Variable Playback Speed**:
   - `0.25x`, `0.5x`, `0.75x`, `1.0x`, `1.25x`, `1.5x`, `2.0x` adjustable from Menu Bar, Fullscreen Preview, and Settings.
9. **Smart Power & Fullscreen Auto-Pause**:
   - Per-display fullscreen app auto-pause (plus optional maximized-window toggle).
   - Low Power Mode auto-pause (`ProcessInfo.isLowPowerModeEnabled`).
   - Always pause when on battery (`IOKit` `IOPSCopyPowerSourcesInfo`).
   - Auto-pause below battery threshold (default `< 20%`).

### 2.2 Core App Experience
- **Cinematic Dark Browser UI**:
  - **Home**: Full-width hero carousel (featured live preview, metadata, Apply/Play, Target Chip: All Displays / Specific Display / Lock Screen, Like, Add to Playlist) + horizontal carousels (Recents, Favorites, Exclusive, Playlists, Categories, Custom).
  - **Explore**: Search bar + quick search overlay (`⌘K`), category filter chips (including Monochrome & Lockscreen Exclusive), media-type filter (All / Live Video / Static), Discover/Latest rows, and responsive 3–4 column grid with hover video previews.
  - **Popular**: Sortable grid (Most Applied, Most Liked, Recently Added, Name) backed by local counters.
  - **Fullscreen Preview**: Full-window/fullscreen live video or image preview with dark gradient HUD, apply target chip, playback speed, optional preview-only audio toggle, Like, Add to Playlist, quick assign to Day/Night or Light/Dark, **editable Metadata Inspector** (title, category, tags, Exclusive/Lockscreen flags), Reveal in Finder, and Delete.
  - **Playlists & Library/Custom Views**: Full playlist management, Favorites, Recents (up to 25), and Custom import studio.
  - **Settings Window**: Tabbed settings for General & Watched Folders, Playback & Displays, Automation (Day/Night & Light/Dark), Power & Auto-Pause, Storage & Cache (with auto-clear interval, Clear Cache, Clear RAM, Regenerate Starter Pack), Live Log Viewer (`~/Library/Logs/WallspaceLocal.log`), and About.
- **Desktop Live Wallpaper Engine**:
  - Borderless, shadowless, mouse-transparent `NSWindow` at `CGWindowLevelForKey(.desktopWindow)` per active `NSScreen` behind desktop icons (`collectionBehavior: [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]`).
  - Hardware-accelerated `AVQueuePlayer` + `AVPlayerLooper` + `AVPlayerLayer` (`.resizeAspectFill`).
  - Safe static fallback if any video fails to load or decode.
- **Menu Bar Controller (`NSStatusItem`)**:
  - Live current-wallpaper thumbnail (`ThumbnailMenuItemView`).
  - Inline controls row (`PlaylistControlsRowView`: Reapply, Previous, Play/Pause, Next, Shuffle).
  - Submenus for Recents, Playlists, and Playback Speed.
  - Live system stats: App CPU %, App RAM (MB), Disk Cache (MB), plus Clear Cache & Clear RAM.
  - Start on Login (`SMAppService.mainApp` with clear unsigned-dev fallback), Open App, Open Settings, Hide/Show Menu Bar Icon setting, and Quit.
- **Deep Links & Offline Starter Pack**:
  - Custom URL scheme `wallspace-local://wallpaper/<id>` and `wallspace-local://apply/<id>`.
  - Locally generated procedural starter pack (6+ looping ambient `.mp4` wallpapers across Abstract, Nature, Minimal, Space, Urban, Monochrome categories via CoreGraphics + `AVAssetWriter` on first launch) so every view is populated offline on day one with zero external downloads or copyrighted files.

### Non-Goals
- No remote backend API, cloud CDN, accounts, OAuth, or web scraping.
- No StoreKit IAP, paywall/license gates, giveaway popups, TelemetryDeck analytics, or Sparkle remote auto-updater.
- No compiled/signed macOS Lock Screen live video `.appex` binary until full Xcode.app + Apple Developer signing is installed on the host.
- No Windows or Linux targets.

### Anti-Goals
- Requiring Xcode.app to build or run — MUST compile, test, and bundle strictly via Swift 6.4.2 Command Line Tools (`swift build`, `swift test`, `./scripts/build-app.sh`).
- Blocking the main thread during thumbnail generation, video probing, starter generation, or folder scanning.
- Desktop windows capturing clicks, stealing focus, appearing above desktop icons, or breaking across Spaces/display hotplug.
- Leaking `AVPlayer` decoders on wallpaper switches or pauses.
- Making unapproved changes, pushing all code at once, pushing/creating PRs without asking the user first, or posting GitHub comments/replies on the user's behalf.

---

## 3. Constraints & Workflow Rules

- **Host Toolchain**: macOS 27.2.1 (`arm64`), Apple Swift 6.4.2 CLI (`/Library/Developer/CommandLineTools`), no `Xcode.app`.
- **Minimum macOS Target**: macOS 15.0+.
- **Project Location**: `/Users/samyakjain/Desktop/WallspaceLocal` (completely separate from `/Users/samyakjain/Desktop/llm pipline`).
- **Zero Third-Party Dependencies**: Apple system frameworks only (`SwiftUI`, `AppKit`, `AVFoundation`, `CoreGraphics`, `CoreImage`, `CoreMedia`, `CoreVideo`, `ImageIO`, `IOKit`, `CoreServices`, `UniformTypeIdentifiers`, `ServiceManagement`, `Combine`, `OSLog`).
- **Strict User-Approval Git & PR Gate**:
  - **Before starting changes** for each milestone/feature, ask the user for go-ahead.
  - Build one small, focused feature branch (`feat/...`) at a time, verified locally with `swift build` and `swift test`.
  - **Before creating the GitHub repo, pushing any branch, or opening any PR**, ask the user explicitly.
  - **Never push all code in one dump**; keep PRs incremental so the user can review each PR themselves.
  - Never post comments or replies on GitHub on the user's behalf.

---

## 4. Approaches Considered & Selected

### Approach 1 (Selected): Native SwiftUI + AppKit as a Modular SwiftPM App
- **Structure**: Three SwiftPM targets (`WallspaceCore`, `WallspaceEngine`, `WallspaceApp`) + unit test targets (`WallspaceCoreTests`, `WallspaceEngineTests`) + `./scripts/build-app.sh` `.app` bundler (generates `Info.plist`, programmatic `AppIcon.icns`, ad-hoc codesign).
- **Why selected**: Matches Wallspace.app's real native stack, gives lowest CPU/RAM overhead during live 4K video playback, builds 100% offline with Swift CLI tools alone, and gives clean module boundaries so every feature PR is focused and verified by `swift test`.
- **Tradeoffs**: Slightly more upfront target wiring than a flat target; Lock Screen live `.appex` remains a static-sync bridge + ready extension source until Xcode is installed.

### Approach 2 (Rejected): Native SwiftUI + AppKit in a Single Flat Target
- Simpler initial file layout, but mixes domain/scheduler logic with AppKit windows, hurts isolated testing, and causes cross-PR merge friction.

### Approach 3 (Rejected): Web UI (Electron/Tauri) + Native Swift Wallpaper Helper
- Familiar web styling, but adds Chromium/WebKit memory overhead, dual toolchains, and fragile IPC between UI, previews, menu bar, and desktop video windows.

---

## 5. Architecture & Resolved Mechanics

### 5.1 Package & Directory Layout
```text
/Users/samyakjain/Desktop/WallspaceLocal/
├── Package.swift
├── README.md
├── .gitignore
├── scripts/
│   └── build-app.sh
├── docs/
│   └── superpowers/specs/
│       └── 2026-12-08-wallspacelocal-design.md
├── Sources/
│   ├── WallspaceCore/
│   │   ├── Models/                   # WallpaperItem, Playlist, Schedules, AutoPausePolicy, Settings
│   │   ├── Library/                  # LocalLibraryStore, FolderWatcher (FSEvents), MediaMetadataInspector,
│   │   │                             # ThumbnailGenerator, StarterWallpaperGenerator, VideoConversionService
│   │   ├── Services/                 # LikesStore, RecentsStore, PlaylistsStore, UsageCounterStore,
│   │   │                             # PersistenceStore, CacheManager, DeepLinkParser, AppLogger
│   │   └── Automation/               # PlaylistPlaybackController, DayNightScheduler,
│   │                                 # LightDarkController, AutoPauseCoordinator, AutomationArbiter
│   ├── WallspaceEngine/
│   │   ├── DesktopWallpaperEngine.swift
│   │   ├── DesktopWallpaperWindow.swift
│   │   ├── StaticWallpaperApplier.swift
│   │   ├── LockScreenWallpaperBridge.swift
│   │   ├── MonitorObserver.swift
│   │   ├── SystemFullscreenMonitor.swift
│   │   ├── PowerStateMonitor.swift
│   │   ├── SystemStatsMonitor.swift
│   │   └── LoginItemController.swift
│   └── WallspaceApp/
│       ├── WallspaceAppMain.swift
│       ├── AppDelegate.swift
│       ├── AppViewModel.swift
│       ├── Theme/
│       ├── Views/
│       │   ├── RootShellView.swift
│       │   ├── HomeView.swift
│       │   ├── ExploreView.swift
│       │   ├── PopularView.swift
│       │   ├── PlaylistsView.swift
│       │   ├── CustomView.swift      # Favorites, Recents, Custom Studio & Watched Folders
│       │   ├── FullscreenPreviewView.swift
│       │   ├── SettingsView.swift
│       │   └── Components/
│       └── MenuBar/
│           ├── MenuBarController.swift
│           ├── ThumbnailMenuItemView.swift
│           └── PlaylistControlsRowView.swift
└── Tests/
    ├── WallspaceCoreTests/
    └── WallspaceEngineTests/
```

### 5.2 Storage, Watched Folders & Deletion Semantics
- **Application Support (`~/Library/Application Support/WallspaceLocal/`)**:
  - `library.json`: wallpaper items (ID, title, category, custom tags, `isExclusive`, `isLockscreenExclusive`, media kind, source kind: `starter | copiedImport | watchedFolder`, file path, width/height/fps/duration, likes, applyCount, createdAt, `isLiked`, `availability: available | offlineMissing`), custom categories list, and `excludedWatchedPaths` tombstones.
  - `playlists.json`: unlimited playlists (ID, name, ordered wallpaper IDs, rotation interval, shuffle, `activeCombinedPlaylistId`, `activeDesktopOnlyPlaylistId`, `activeLockScreenOnlyPlaylistId`).
  - `state.json`: `globalDesktopWallpaperId`, `perMonitorOverrides: [DisplayID: WallpaperID]`, `lockScreenWallpaperId`, `recentsIds`, `playbackRate`, `preferOriginalQuality`, `syncStaticDesktopImage`, `dayNightConfig` (single config with `applyToDesktop` / `applyToLockScreen`), `lightDarkConfig` (single config with `applyToDesktop` / `applyToLockScreen`), `autoPauseSettings`, `watchedFolders: [String]`.
  - `Media/`: internal copies for drag-and-drop / picker imports (copy-on-import default, preserved across cache clears).
  - `Starters/`: generated procedural starter `.mp4` videos.
- **Caches (`~/Library/Caches/WallspaceLocal/`)**: `Thumbnails/`, `StaticFrames/`, `PreparedLockScreen/`.
- **Logs**: `~/Library/Logs/WallspaceLocal.log` (capped at 5 MB rotation).
- **Watched Folders & Deletion Rules** *(Designer Call)*:
  - Supports **multiple recursive watched folders** via CoreServices `FSEvents` (`FSEventStreamCreate`).
  - Initial title is derived from filename; initial category is inferred from immediate watched subfolder name (defaulting to `"Custom"`). Title, category, tags, and Exclusive flags are editable in Fullscreen Preview's Metadata Inspector.
  - If a watched file temporarily disappears (e.g., unmounted external drive or moved file), its catalog item is marked `offlineMissing` (skipped safely during playback/playlists) instead of purging likes, counters, or playlist links; when it returns, it seamlessly re-activates.
  - **Delete behavior**: Deleting a **watched-folder** item removes it from the catalog and records its path in `excludedWatchedPaths` so `FSEvents` won't re-import it—**never touching or trashing the user's original file on disk**. Deleting a **copy-imported** item deletes only the app's managed internal copy in `Application Support/WallspaceLocal/Media/`.

### 5.3 Lock Screen vs. Desktop `setDesktopImageURL` Arbitration *(Designer Call)*
Because macOS 15+ exposes one `NSWorkspace.shared.setDesktopImageURL` slot without a signed `.appex`:
- `DesktopWallpaperWindow` renders **both** live videos (`AVPlayerLayer`) and static Desktop wallpapers (`CALayer`/`NSImageView`) behind desktop icons on every screen.
- When an independent **Lock Screen** wallpaper or Lock Screen automation (`lockScreenOnly` playlist, or Day/Night / Light/Dark with `applyToLockScreen: true`) is active, `LockScreenWallpaperBridge` takes exclusive ownership of `NSWorkspace.shared.setDesktopImageURL` (extracting/applying a high-res static frame via `StaticFrames/`), and Desktop automatically suppresses `syncStaticDesktopImage` so they never collide (matching Wallspace.app's observed behavior: *"Lock screen wallpaper active, skipping static wallpaper"*).
- When no separate Lock Screen wallpaper is active and `syncStaticDesktopImage` is enabled, Desktop writes its current static frame to `setDesktopImageURL` so Mission Control / Lock Screen / login screen match seamlessly.

### 5.4 Multi-Monitor, Automation & Pause State Machine *(Designer Call)*
- **Automation Scopes**:
  - `DayNightScheduler` and `LightDarkController` each hold one config with `applyToDesktop: Bool` and `applyToLockScreen: Bool`. Enabling Day/Night and Light/Dark on the **same** target (`Desktop` or `Lock Screen`) is mutually exclusive per target (e.g., Day/Night can run on Desktop while Light/Dark runs on Lock Screen, or enabling Day/Night on Desktop turns off Light/Dark on Desktop).
  - `PlaylistPlaybackController` supports three slots matching Wallspace.app: `combined`, `desktopOnly`, and `lockScreenOnly`. Enabling Day/Night or Light/Dark on Desktop pauses Desktop rotation from a `desktopOnly` or `combined` playlist (if `combined`, Lock Screen rotation continues unless Lock Screen is also claimed by a scheduler).
- **Multi-Monitor Precedence**:
  - Automations apply across all unified displays.
  - Manually applying a wallpaper to a **single display** ("Pick Display") sets `perMonitorOverrides[displayID]`, pinning only that display while automations continue on unpinned displays.
  - Manually applying to **All Displays** clears `perMonitorOverrides`, pauses active Desktop playlist rotation without discarding the playlist, and temporarily overrides Day/Night or Light/Dark until the next boundary/theme event.
- **Video Playback Pause vs. Playlist Rotation Pause**:
  - `AutoPauseCoordinator` tracks `userPausedAll`, `powerAutoPausedAll`, and `fullscreenAutoPausedDisplays: Set<DisplayID>`. A display plays iff `!userPausedAll && !powerAutoPausedAll && !fullscreenAutoPausedDisplays.contains(displayID)`.
  - Inline Menu Bar **Play/Pause** toggles `userPausedAll` (freezing/resuming desktop video playback). Clicking **Next** or **Previous** in the Menu Bar steps and resumes the active playlist if it was paused by a manual apply.
  - When **Auto-Pause** triggers (fullscreen, Low Power Mode, battery), desktop video playback pauses immediately while playlists keep rotating on schedule by default (matching Wallspace.app's *"Stays still on battery; playlists keep rotating"*), with an optional Settings toggle *"Also pause playlist rotation during Auto-Pause"*.

### 5.5 Fullscreen Detection & Desktop Audio *(Designer Calls)*
- **Zero-Permission Fullscreen Detection**: Because `./scripts/build-app.sh` ad-hoc signs the app (`codesign -s -`), TCC permissions (Accessibility/Screen Recording) reset on every local rebuild. `SystemFullscreenMonitor` therefore uses strictly **zero-permission** `CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)` + `NSWorkspace` space/frontmost-app notifications to detect true fullscreen windows per `NSScreen` (matching `screen.frame`, excluding system chrome/dock/menu bar/wallpaper windows), plus an optional Settings toggle to also pause on maximized windows covering `screen.visibleFrame`—zero permission prompts across rebuilds.
- **Desktop Audio**: Desktop looping video wallpapers are **always muted** (`AVQueuePlayer.isMuted = true`) to keep background CPU/focus clean and prevent multi-monitor audio conflicts; optional unmute + volume control is available inside **Fullscreen Preview** only.

### 5.6 Incremental PR Delivery Plan
Each stage requires user go-ahead before changes and before any git push / PR creation:

1. **PR 0 — Repo Bootstrap (`main` initial upload)**:
   - Design spec, `Package.swift`, empty module targets (`WallspaceCore`, `WallspaceEngine`, `WallspaceApp`, tests), `.gitignore`, `README.md`, `scripts/build-app.sh` skeleton.
2. **PR 1 — `feat/core-library-and-starters`**:
   - `WallspaceCore` models, JSON persistence, copy/reference import, `FSEvents` recursive multi-folder watcher, metadata inspector, thumbnail generator, `VideoConversionService`, procedural starter `.mp4` generator, logger, deep-link parser, unit tests.
3. **PR 2 — `feat/desktop-wallpaper-engine`**:
   - `WallspaceEngine` multi-monitor desktop `NSWindow` + `AVPlayerLayer` looping engine (and static layer rendering), playback speed, 4K quality option, per-monitor persistence & hotplug recovery, `StaticWallpaperApplier`, `LockScreenWallpaperBridge`, unit tests.
4. **PR 3 — `feat/cinematic-browser-ui`**:
   - `WallspaceApp` dark streaming UI: custom titlebar/nav, Home (hero carousel + curated/Exclusive rows), Explore (search + `⌘K` overlay + category/Lockscreen Exclusive/media filters + Discover/Latest + grid), Popular (sortable grid), Custom studio (Favorites, Recents, drag-drop import, watched folders), Fullscreen Preview (live preview + preview-only audio + editable Metadata Inspector), deep-link routing.
5. **PR 4 — `feat/playlists-and-schedulers`**:
   - Unlimited Playlists UI (`CreatePlaylistSheet`, picker, popovers) & `PlaylistPlaybackController` (Combined/Desktop/Lock Screen slots, shuffle, rotation), `DayNightScheduler`, `LightDarkController`, `AutomationArbiter`, unit tests.
6. **PR 5 — `feat/autopause-and-menubar`**:
   - Zero-permission `SystemFullscreenMonitor`, `PowerStateMonitor` (Low Power Mode, battery, `<20%`), `AutoPauseCoordinator`, `SystemStatsMonitor` (CPU/RAM/cache), AppKit `MenuBarController` (live thumbnail, inline controls row, submenus, stats, Clear Cache/RAM), tabbed Settings window + Live Log Viewer, `LoginItemController`, cache auto-clear, and unit tests.

---

## 6. Decisions Summary

### Decided by User
- Every Wallspace free + **Wallspace Pro** feature unlocked and running 100% locally.
- Standalone folder (`/Users/samyakjain/Desktop/WallspaceLocal`) + new GitHub repository.
- Approach 1: Modular native SwiftUI + AppKit SwiftPM app (`WallspaceCore`, `WallspaceEngine`, `WallspaceApp`).
- Strict incremental PR workflow: ask before making changes, ask before pushing/opening each PR, never push all code at once.

### Designer Calls (Please check these while reviewing)
1. **App & repo identity**: `WallspaceLocal`, bundle ID `com.local.wallspacelocal`, URL scheme `wallspace-local://`, zero external SwiftPM dependencies.
2. **Lock Screen static arbitration**: Desktop renders static wallpapers inside `DesktopWallpaperWindow` when a separate Lock Screen wallpaper is active so Lock Screen exclusively owns `NSWorkspace.setDesktopImageURL` without colliding (matching Wallspace.app), plus a ready `.appex` bridge seam if Xcode is installed later.
3. **Multi-monitor + Automations**: Automations apply to all unified displays; picking one monitor pins only that display; Apply to All resets unified mode.
4. **Menu Bar Play/Pause & Auto-Pause**: Inline Play/Pause pauses/resumes video playback; Auto-Pause freezes video while playlists keep rotating (matching Wallspace.app), with a Settings toggle to also pause playlist rotation during Auto-Pause.
5. **Zero-permission fullscreen detection**: Uses `CGWindowListCopyWindowInfo` heuristics (no Accessibility/Screen Recording re-prompts after local rebuilds) + optional maximized-window toggle.
6. **Desktop audio**: Always muted on desktop; optional audio only in Fullscreen Preview.
7. **Watched folders, deletion & metadata**: Multiple recursive watched folders via `FSEvents`; missing watched files marked offline (not purged); deleting a watched item hides it in catalog only without trashing your original file; title, category, custom categories, and tags are editable in Fullscreen Preview.

### Left to Builder
- Exact SwiftUI subview decomposition, animation curves, and dark-mode color hex palette (within the Netflix/Disney+ dark cinematic + neon-violet accent direction).
- Procedural visual designs for the 6 locally generated starter `.mp4` wallpapers.
- Exact JSON key naming, log line formatting, programmatic `.icns` icon artwork in `build-app.sh`, and unit test fixtures.
