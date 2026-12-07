# WallspaceLocal

A standalone, offline-first macOS live wallpaper application built with SwiftUI and AppKit using Swift Package Manager and Apple system frameworks only.

## Requirements

- macOS 15.0 or later (`arm64` / Apple Silicon or Universal)
- Apple Swift 6.0+ Command Line Tools (`swift build`, `swift test`, `iconutil`, `codesign`)
- Zero third-party SwiftPM dependencies

## Identity

- **App Name:** `WallspaceLocal`
- **Bundle Identifier:** `com.local.wallspacelocal`
- **URL Scheme:** `wallspace-local://`

## Module Layout

- `Sources/WallspaceCore`: Domain models, local persistence, media pipeline, and automation logic.
- `Sources/WallspaceEngine`: Desktop live-wallpaper window engine, monitor management, and system observers.
- `Sources/WallspaceApp`: macOS SwiftUI and AppKit application entry point.
- `Tests/WallspaceCoreTests` & `Tests/WallspaceEngineTests`: Unit test suites.

## Building & Testing

Run the modular SwiftPM build and unit tests:

```bash
swift build
swift test
```

## Packaging `WallspaceLocal.app`

Build and ad-hoc sign the `.app` bundle into `dist/WallspaceLocal.app`:

```bash
./scripts/build-app.sh debug
codesign --verify --deep --strict dist/WallspaceLocal.app
```

Pass `release` instead of `debug` for an optimized release bundle:

```bash
./scripts/build-app.sh release
```
