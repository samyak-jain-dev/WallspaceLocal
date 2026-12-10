# WallspaceLocal — PR 4 (Unlimited Playlists, Day/Night & Light/Dark Schedulers, Automation Arbiter) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver unlimited local Playlists (Combined, Desktop-only, and Lock Screen-only slots with shuffle, rotation intervals, and full UI management), Day/Night Time Wallpaper Scheduler, Light/Dark Mode Wallpaper Switcher, and the central `AutomationArbiter` coordinating all automations with `DesktopWallpaperEngine` and `LockScreenWallpaperBridge`.

**Architecture:**
- `WallspaceCore`: `PlaylistsStore` (`playlists.json`, FIFO actor lock, unlimited playlists, slot exclusivity), `DayNightScheduler` (pure deterministic phase/boundary math + wake/timer loop), `LightDarkController` (`AppleInterfaceThemeChangedNotification` observer), `PlaylistPlaybackController` (3 slots, Fisher-Yates non-repeat shuffle bag, offline skipping, injectable timer), and `AutomationArbiter` (Spec 5.4 per-target mutual exclusion, combined/split playlist pausing, manual apply semantics, and `AutomationApplyHandling` delivery protocol).
- `WallspaceEngine`: `DesktopWallpaperEngine.applyToUnifiedDisplays(_:)` preserving pinned single-display `perMonitorOverrides` while updating unpinned displays.
- `WallspaceApp`: `AppViewModel` integration + `WallspaceTab.playlists`, `PlaylistsView` (`Playlists` + `Schedules` sub-tabs), `CreatePlaylistSheet`, `AddToPlaylistPopover`, `WallpaperPickerSheet`, `AutomationSchedulesSection` (reusable in PR 5 Settings), plus playlist/schedule quick actions in `HomeView`, `WallpaperCardView`, `FullscreenPreviewView`, `RootShellView`, and `WallspaceAppMain`.

**Tech Stack:** Swift 6.4 (SwiftPM, macOS 15.0+), `SwiftUI`, `AppKit`, `Foundation`, `WallspaceCore`, `WallspaceEngine`, Apple Swift `Testing`.

**Spec:** `/Users/samyakjain/Desktop/WallspaceLocal/docs/superpowers/specs/2026-12-08-wallspacelocal-design.md`

## Global Constraints & Antislop Rules (DURING Mode Active)

- Host toolchain: macOS 27.2.1 (`arm64`), Apple Swift 6.4.2 CLI, no `Xcode.app`.
- **CRITICAL Toolchain Rule:** `MacOSX27.2.sdk` omits `libSwiftUIMacros.dylib`, so NEVER use `@State` or `@Bindable` macros in `Sources/WallspaceApp/`. Use direct `State<Value>` storage (`private var _x = State(initialValue: ...)`) and explicit `Binding(get:set:)`.
- Minimum deployment target: `.macOS(.v15)` (macOS 15.0+).
- Zero third-party SwiftPM dependencies; Apple system frameworks only.
- Test framework: Apple Swift Testing (`import Testing`, `@Suite`, `@Test`, `#expect`).
- Antislop Hard Gates:
  - ZERO em dashes (`—`) in UI copy, placeholders, alerts, accessibility labels, or code comments (R-02).
  - ZERO decorative emoji in UI copy or code comments (R-04).
  - ZERO dead navigation links or placeholder buttons (R-24, R-26): top bar now exposes all 5 working tabs (`Home`, `Explore`, `Popular`, `Playlists`, `Custom`). Settings arrives in PR 5.
  - `.ultraThinMaterial` remains strictly limited to `SearchOverlayView` (1 element total in the app, R-10); zero decorative glows (R-13); shadows only on floating overlays (R-12).
  - Exact verified WCAG AA `WallspaceTheme` tokens (`#0B0C0F`, `#14161B`, `#1E212A`, `#2A2E38`, `#687084`, `#F5F6F8`, `#A7AEBC`, `#949CAE`, `#5B3DF5`, `#A896FF`, `#FF7B86`, `#C93545`, `#5CE0A0`, `#F5C26B`).
  - Radius hierarchy (`heroRadius = 16`, `cardRadius = 12`, `controlRadius = 8`, `badgeRadius = 6`), visible labels on every form field, `.accessibilityLabel(...)` on icon-only controls, `.pointingHandCursor()` on interactive controls, explicit Loading/Empty/Error states, real data only.
- Git approval gate: commit locally ONLY on `feat/playlists-and-schedulers`; NEVER push or open PR without explicit user approval.

## Review Focus

1. **Multi-monitor single-display override preservation during automation** — `DesktopWallpaperEngine.applyToUnifiedDisplays(_:)` MUST update unpinned displays and `globalDesktopWallpaperID` WITHOUT clearing `perMonitorOverrides`, whereas manual `applyToAllDisplays(_:)` clears `perMonitorOverrides` (pinned in Tasks 1 & 4).
2. **Day/Night boundary & wake-from-sleep accuracy** — `DayNightScheduler` MUST handle normal (`07:00`/`19:00`) AND inverted/overnight (`20:00`/`06:00`) ranges, reject/guard equal times (`dayStart == nightStart`), compute exact next boundary dates across midnight/DST, and re-evaluate immediately on wake (pinned in Task 2).
3. **AutomationArbiter Spec 5.4 invariants** — per-target mutual exclusion between Day/Night and Light/Dark (allowing split targets simultaneously), partial pausing of a `combined` playlist when only Desktop (or only Lock Screen) is claimed by a scheduler, manual Apply to All pausing Desktop rotation without discarding the active playlist, Next/Previous resuming manual pause, and safe skipping of `.offlineMissing` / deleted wallpapers without infinite loops (pinned in Task 3).
4. **Concurrency & lifecycle teardown** — zero leaked timers, `NotificationCenter` / `DistributedNotificationCenter` observers, or uncancelled `Task`s after `shutdown()` / `stopAll()`, and serialized actor persistence in `PlaylistsStore` (pinned in Tasks 1, 2, 3, & 4).
5. **Responsive UI & Antislop compliance at `900x620` and `1240x820`** — 5-tab `RootShellView` header wraps cleanly, `PlaylistsView` + `AutomationSchedulesSection` + sheets/popovers have zero clipping, zero dead controls, zero `@State`/`@Bindable` macros, zero em dashes, zero emoji (pinned in Tasks 4 & 5).

---

### Task 1: `PlaylistsStore` (`WallspaceCore`) + `DesktopWallpaperEngine.applyToUnifiedDisplays(_:)` (`WallspaceEngine`) + Unit Tests

**Files:**
- Create: `Sources/WallspaceCore/Services/PlaylistsStore.swift`
- Modify: `Sources/WallspaceEngine/DesktopWallpaperEngine.swift`
- Create: `Tests/WallspaceCoreTests/PlaylistsStoreTests.swift`
- Modify: `Tests/WallspaceEngineTests/DesktopWallpaperEngineTests.swift`

**Steps:**
- [ ] Step 1: Write failing tests in `Tests/WallspaceCoreTests/PlaylistsStoreTests.swift` and `Tests/WallspaceEngineTests/DesktopWallpaperEngineTests.swift` (TDD RED).
- [ ] Step 2: Run focused tests to confirm RED.
- [ ] Step 3: Implement `PlaylistsStore` (FIFO continuation lock, atomic `persistence.save`, unlimited playlists, name validation, CRUD, reorder/move, slot exclusivity, deleted wallpaper pruning) and `DesktopWallpaperEngine.applyToUnifiedDisplays(_:)` (preserves playable `perMonitorOverrides`, updates unpinned displays + `globalDesktopWallpaperID`, respects Lock Screen static-sync arbitration, rolls back on failure/cancellation).
- [ ] Step 4: Run `swift test` to confirm GREEN with 0 Swift warnings.
- [ ] Step 5: Commit locally on `feat/playlists-and-schedulers`.

---

### Task 2: `DayNightScheduler` & `LightDarkController` (`WallspaceCore/Automation`) + Unit Tests

**Files:**
- Create: `Sources/WallspaceCore/Automation/DayNightScheduler.swift`
- Create: `Sources/WallspaceCore/Automation/LightDarkController.swift`
- Create: `Tests/WallspaceCoreTests/SchedulersTests.swift`

**Steps:**
- [ ] Step 1: Write failing tests in `Tests/WallspaceCoreTests/SchedulersTests.swift` (normal & inverted Day/Night ranges, midnight wrap, equal-time rejection, exact next boundary calculation, wake re-evaluation, Light/Dark observer delivery, deduplication, and clean stop) (TDD RED).
- [ ] Step 2: Run focused tests to confirm RED.
- [ ] Step 3: Implement `DayNightScheduler` and `LightDarkController` with injectable clocks, sleep/wake observers, and appearance observers (zero leaked observers/tasks on `stop()`).
- [ ] Step 4: Run `swift test` to confirm GREEN with 0 Swift warnings.
- [ ] Step 5: Commit locally on `feat/playlists-and-schedulers`.

---

### Task 3: `PlaylistPlaybackController` & `AutomationArbiter` (`WallspaceCore/Automation`) + Unit Tests

**Files:**
- Create: `Sources/WallspaceCore/Automation/PlaylistPlaybackController.swift`
- Create: `Sources/WallspaceCore/Automation/AutomationArbiter.swift`
- Create: `Tests/WallspaceCoreTests/PlaylistAndArbiterTests.swift`

**Steps:**
- [ ] Step 1: Write failing tests in `Tests/WallspaceCoreTests/PlaylistAndArbiterTests.swift` covering 3 playlist slots, shuffle non-repeat bag, offline skipping, timed rotation with fake sleeper, Next/Previous resuming manual pause, Day/Night vs Light/Dark per-target mutual exclusion (including split-target simultaneous operation), partial pause of `combined` playlist when one target is scheduler-claimed, manual Apply to All / Single Display / Lock Screen rules, and clean `stopAll()` (TDD RED).
- [ ] Step 2: Run focused tests to confirm RED.
- [ ] Step 3: Implement `PlaylistPlaybackController` and `AutomationArbiter` with `AutomationApplyHandling` delivery seam.
- [ ] Step 4: Run `swift test` to confirm GREEN with 0 Swift warnings.
- [ ] Step 5: Commit locally on `feat/playlists-and-schedulers`.

---

### Task 4: `AppViewModel` PR 4 Integration + Reusable Playlist & Automation UI Components + `WallspaceAppTests`

**Files:**
- Modify: `Sources/WallspaceApp/Theme/WallspaceTheme.swift` (add `WallspaceTab.playlists`)
- Modify: `Sources/WallspaceApp/AppViewModel.swift` (wire `PlaylistsStore`, `PlaylistPlaybackController`, `DayNightScheduler`, `LightDarkController`, `AutomationArbiter`, expose playlist/scheduler state & actions, prune deleted wallpapers from playlists/schedules, clean `shutdown()`)
- Create: `Sources/WallspaceApp/Views/Components/CreatePlaylistSheet.swift`
- Create: `Sources/WallspaceApp/Views/Components/AddToPlaylistPopover.swift`
- Create: `Sources/WallspaceApp/Views/Components/WallpaperPickerSheet.swift`
- Create: `Sources/WallspaceApp/Views/Components/AutomationSchedulesSection.swift`
- Modify: `Tests/WallspaceAppTests/AppViewModelTests.swift` (add PR 4 integration tests for playlist CRUD/slots, Day/Night & Light/Dark mutual exclusion & unified apply preserving per-monitor override, deleted-item pruning, and clean shutdown)

**Steps:**
- [ ] Step 1: Add failing PR 4 integration tests in `Tests/WallspaceAppTests/AppViewModelTests.swift` (TDD RED).
- [ ] Step 2: Implement `WallspaceTab.playlists`, `AppViewModel` integration, and the 4 reusable UI components (strictly macro-free `State<Value>`, verified WCAG AA tokens, zero em dashes/emoji, zero extra blur/glows).
- [ ] Step 3: Run `swift build` and `swift test` to confirm GREEN with 0 Swift warnings.
- [ ] Step 4: Commit locally on `feat/playlists-and-schedulers`.

---

### Task 5: `PlaylistsView` + Shell & Quick-Action Integration + Live Verification

**Files:**
- Create: `Sources/WallspaceApp/Views/PlaylistsView.swift`
- Modify: `Sources/WallspaceApp/Views/RootShellView.swift`
- Modify: `Sources/WallspaceApp/WallspaceAppMain.swift`
- Modify: `Sources/WallspaceApp/Views/HomeView.swift`
- Modify: `Sources/WallspaceApp/Views/Components/WallpaperCardView.swift`
- Modify: `Sources/WallspaceApp/Views/FullscreenPreviewView.swift`
- Modify: `Tests/WallspaceAppTests/AppViewModelTests.swift` (extend `NSHostingView` mount smoke test to cover `PlaylistsView`, `CreatePlaylistSheet`, `AddToPlaylistPopover`, `WallpaperPickerSheet`, and `AutomationSchedulesSection` at `900x620` and `1240x820`)
- Commit plan file `docs/superpowers/plans/2026-12-09-pr4-playlists-and-schedulers.md`

**Steps:**
- [ ] Step 1: Implement `PlaylistsView` and integrate playlist/schedule controls into `RootShellView`, `WallspaceAppMain`, `HomeView`, `WallpaperCardView`, and `FullscreenPreviewView`.
- [ ] Step 2: Extend `NSHostingView` smoke test in `AppViewModelTests.swift`.
- [ ] Step 3: Run full `swift build`, `swift test`, antislop scan, and `.app` bundle/codesign check.
- [ ] Step 4: Commit locally on `feat/playlists-and-schedulers`, run Whole-Branch Final Review + single fix wave (if needed) + Antislop Delivery Gate, then STOP and present PR #4 for user approval before pushing.
