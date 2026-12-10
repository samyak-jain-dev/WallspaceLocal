# WallspaceLocal — PR 5 (Smart Auto-Pause, Native Menu Bar Controller, Tabbed Settings & Live Log Viewer) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver the complete Wallspace Pro runtime and utility experience locally: zero-permission Fullscreen & Power Auto-Pause (`SystemFullscreenMonitor`, `PowerStateMonitor`, `AutoPauseCoordinator`), native AppKit Menu Bar app (`MenuBarController`, `ThumbnailMenuItemView`, `PlaylistControlsRowView`), live `SystemStatsMonitor`, `LoginItemController` (`SMAppService.mainApp`), automatic cache clearing, and a 7-tab dark `SettingsView` with Live Log Viewer.

**Architecture:**
- `WallspaceCore` (strictly AppKit-free): `AutoPauseCoordinator` (pure power/fullscreen/user-pause state machine + `AutoPauseApplying` seam), `CacheManager` scheduled auto-clear helpers, `AppStateDocument.lastCacheAutoClearAt`, and `StarterWallpaperGenerator.ensureStartersExist(..., forceRegenerate:)`.
- `WallspaceEngine`: Zero-permission `SystemFullscreenMonitor` (`CGWindowListCopyWindowInfo` + Quartz/Cocoa screen math + `NSWorkspace` notifications), `PowerStateMonitor` (`ProcessInfo.isLowPowerModeEnabled` + `IOKit.ps` battery state), `SystemStatsMonitor` (Mach `task_info` real RAM/CPU + `CacheManager` size), and `LoginItemController` (`SMAppService.mainApp` with unsigned-build fallback).
- `WallspaceApp`: `AppViewModel` integration + `clearRAM`/`clearDiskCache`/`regenerateStarterPack`/log management, native AppKit `MenuBarController` (`NSStatusItem`, `ThumbnailMenuItemView`, `PlaylistControlsRowView`, Recents/Playlists/Speed submenus, live stats), `AppDelegate` keep-running-in-menu-bar lifecycle, 7-tab `SettingsView` (reusing `AutomationSchedulesSection` + Live Log Viewer), and `Window("Settings", id: "settings")` (`⌘,`) + top-bar Settings button.

**Tech Stack:** Swift 6.4 (SwiftPM, macOS 15.0+), `SwiftUI`, `AppKit`, `Foundation`, `CoreGraphics`, `IOKit`, `ServiceManagement`, `Darwin.Mach`, `WallspaceCore`, `WallspaceEngine`, Apple Swift `Testing`.

**Spec:** `/Users/samyakjain/Desktop/WallspaceLocal/docs/superpowers/specs/2026-12-08-wallspacelocal-design.md`

## Global Constraints & Antislop Rules (DURING Mode Active)

- Host toolchain: macOS 27.2.1 (`arm64`), Apple Swift 6.4.2 CLI, no `Xcode.app`.
- **CRITICAL Toolchain Rule:** `MacOSX27.2.sdk` omits `libSwiftUIMacros.dylib`, so NEVER use `@State` or `@Bindable` macros anywhere in `Sources/WallspaceApp/`. Use direct `State<Value>` storage and explicit `Binding(get:set:)`.
- Minimum deployment target: `.macOS(.v15)` (macOS 15.0+).
- Keep `WallspaceCore` strictly AppKit-free (`Foundation` / media / CoreServices only).
- Zero third-party SwiftPM dependencies; Apple system frameworks only.
- Test framework: Apple Swift Testing (`import Testing`, `@Suite`, `@Test`, `#expect`).
- Antislop Hard Gates:
  - ZERO em dashes (`—`) anywhere in `Sources/` or `Tests/` (R-02).
  - ZERO decorative emoji anywhere in `Sources/` or `Tests/` (R-04).
  - ZERO dead navigation links or placeholder buttons (R-24, R-26).
  - `.ultraThinMaterial` remains strictly limited to `SearchOverlayView` (1 element total across the whole app, R-10); `.shadow(` strictly on floating overlays (`SearchOverlayView`, `ToastBannerView`, R-12); zero decorative glows (R-13).
  - Verified WCAG AA `WallspaceTheme` tokens only (`accentReadable` on active borders >= 3:1), radius scale (`16`/`12`/`8`/`6`), visible labels on every form field, `.accessibilityLabel(...)` on every icon-only control, `.pointingHandCursor()` on interactive controls, explicit Loading/Empty/Error states, real observed stats only (zero invented metrics!).
- Git approval gate: commit locally ONLY on `feat/autopause-and-menubar`; NEVER push or open PR without explicit user approval.

## Review Focus

1. **Zero-permission fullscreen detection accuracy (Spec 5.5)** — `SystemFullscreenMonitor` MUST use ONLY `CGWindowListCopyWindowInfo` + `NSWorkspace` notifications (ZERO Accessibility/Screen Recording TCC prompts), accurately convert Cocoa bottom-left `NSScreen.frame`/`visibleFrame` to Quartz top-left global coordinates across multi-monitor arrangements, exclude own PID and system chrome (`Dock`, `WindowManager`, `Wallpaper`, etc.), and support optional maximized-window pausing (pinned in Task 2).
2. **Power & battery edge cases** — `PowerStateMonitor` MUST safely handle desktop Macs (0 batteries -> never battery-paused), AC vs battery discharge, Low Power Mode, threshold `< pauseBelowBatteryPercent`, and clean IOKit/NotificationCenter teardown in `stop()` / `deinit` (pinned in Tasks 1 & 2).
3. **Auto-Pause vs Playlist Rotation & User Play/Pause semantics (Spec 5.4)** — A display plays iff `!userPausedAll && !powerAutoPausedAll && !fullscreenAutoPausedDisplays.contains(displayID)`. Auto-Pause freezes desktop video immediately while playlists keep rotating by default (`pausePlaylistsOnAutoPause == false`), and pauses playlists ONLY when `pausePlaylistsOnAutoPause == true` (pinned in Tasks 1 & 3).
4. **Menu Bar & Keep-Running-in-Menu-Bar safety** — Never strand the user in a hidden headless process (if `showMenuBarIcon == false`, keep `.regular` Dock activation policy); closing browser window with `keepRunningInMenuBar == true` keeps desktop wallpaper and menu bar alive cleanly; `MenuBarController` tears down `NSStatusItem` cleanly on hide/quit with zero retain cycles (pinned in Task 4).
5. **Settings & Live Log Viewer completeness + Antislop compliance** — All 7 Settings tabs (`General`, `Playback`, `Automation` reusing `AutomationSchedulesSection`, `Power & Pause`, `Storage & Cache`, `Logs`, `About`) fit cleanly at `680x500` & `760x580` with zero `@State`/`@Bindable` macros, zero em dashes/emoji, zero extra blur/shadow, and real observed stats/logs (pinned in Task 5).

---

### Task 1: `AutoPauseCoordinator`, `CacheManager` Auto-Clear, `AppStateDocument.lastCacheAutoClearAt`, `StarterWallpaperGenerator` `forceRegenerate` (`WallspaceCore`) + Unit Tests

**Files:**
- Create: `Sources/WallspaceCore/Automation/AutoPauseCoordinator.swift`
- Modify: `Sources/WallspaceCore/Services/CacheManager.swift`
- Modify: `Sources/WallspaceCore/Models/AppStateModels.swift`
- Modify: `Sources/WallspaceCore/Library/StarterWallpaperGenerator.swift`
- Create: `Tests/WallspaceCoreTests/AutoPauseAndCacheTests.swift`

---

### Task 2: `SystemFullscreenMonitor`, `PowerStateMonitor`, `SystemStatsMonitor`, `LoginItemController` (`WallspaceEngine`) + Unit Tests

**Files:**
- Create: `Sources/WallspaceEngine/SystemFullscreenMonitor.swift`
- Create: `Sources/WallspaceEngine/PowerStateMonitor.swift`
- Create: `Sources/WallspaceEngine/SystemStatsMonitor.swift`
- Create: `Sources/WallspaceEngine/LoginItemController.swift`
- Create: `Tests/WallspaceEngineTests/SystemMonitorsTests.swift`

---

### Task 3: `AppViewModel` PR 5 Integration (Auto-Pause, Power/Fullscreen Monitors, Stats, Cache Auto-Clear, Clear RAM, Regenerate Starters, Logs, Login Item) + `AppViewModelTests`

**Files:**
- Modify: `Sources/WallspaceApp/AppViewModel.swift`
- Modify: `Tests/WallspaceAppTests/AppViewModelTests.swift`

---

### Task 4: Native AppKit `MenuBarController` (`ThumbnailMenuItemView`, `PlaylistControlsRowView`) & `AppDelegate` Keep-Running Lifecycle

**Files:**
- Create: `Sources/WallspaceApp/MenuBar/ThumbnailMenuItemView.swift`
- Create: `Sources/WallspaceApp/MenuBar/PlaylistControlsRowView.swift`
- Create: `Sources/WallspaceApp/MenuBar/MenuBarController.swift`
- Modify: `Sources/WallspaceApp/AppDelegate.swift`
- Modify: `Tests/WallspaceAppTests/AppViewModelTests.swift` (add Menu Bar & keep-running lifecycle tests)

---

### Task 5: 7-Tab `SettingsView` + Live Log Viewer + `RootShellView` & `WallspaceAppMain` (`Settings` Window `⌘,`) + Smoke Tests & Final Verification

**Files:**
- Create: `Sources/WallspaceApp/Views/SettingsView.swift`
- Modify: `Sources/WallspaceApp/Views/RootShellView.swift`
- Modify: `Sources/WallspaceApp/WallspaceAppMain.swift`
- Modify: `Tests/WallspaceAppTests/AppViewModelTests.swift` (extend `NSHostingView` smoke test across all 7 `SettingsView` tabs at `680x500` & `760x580` plus updated `RootShellView`)
- Stage & commit plan doc: `docs/superpowers/plans/2026-12-10-pr5-autopause-and-menubar.md`
