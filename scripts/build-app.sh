#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CONFIGURATION="${1:-debug}"
if [[ "$CONFIGURATION" != "debug" && "$CONFIGURATION" != "release" ]]; then
    echo "Usage: $0 [debug|release]" >&2
    exit 1
fi

APP_NAME="WallspaceLocal"
BUNDLE_ID="com.local.wallspacelocal"
URL_SCHEME="wallspace-local"
APP_BUNDLE="$ROOT_DIR/dist/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
PLIST_PATH="$CONTENTS_DIR/Info.plist"
ICON_PATH="$RESOURCES_DIR/AppIcon.icns"

echo "Building ${APP_NAME} (${CONFIGURATION})..."
swift build -c "$CONFIGURATION"

BIN_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"
BUILT_BIN="$BIN_DIR/$APP_NAME"

if [[ ! -f "$BUILT_BIN" ]]; then
    echo "Error: Built binary not found at $BUILT_BIN" >&2
    exit 1
fi

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BUILT_BIN" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>${BUNDLE_ID}</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>${URL_SCHEME}</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

if [[ ! -f "$ICON_PATH" ]]; then
    ICONSET_DIR="$ROOT_DIR/.build/AppIcon.iconset"
    rm -rf "$ICONSET_DIR"
    mkdir -p "$ICONSET_DIR"

    swift - "$ICONSET_DIR" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let iconsetPath = CommandLine.arguments[1]
let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

let colorSpace = CGColorSpaceCreateDeviceRGB()

for (filename, size) in specs {
    let fSize = CGFloat(size)
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to create CGContext for \(filename)")
    }

    let rect = CGRect(x: 0, y: 0, width: fSize, height: fSize)
    let inset = fSize * 0.06
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let cornerRadius = fSize * 0.22
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    let bgColors = [
        CGColor(colorSpace: colorSpace, components: [0.05, 0.05, 0.09, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.12, 0.08, 0.24, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.24, 0.11, 0.42, 1.0])!,
    ] as CFArray
    if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            bgGradient,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: fSize, y: fSize),
            options: []
        )
    }

    let glowCenter = CGPoint(x: fSize * 0.56, y: fSize * 0.58)
    let glowColors = [
        CGColor(colorSpace: colorSpace, components: [0.56, 0.34, 0.98, 0.65])!,
        CGColor(colorSpace: colorSpace, components: [0.56, 0.34, 0.98, 0.0])!,
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: glowCenter,
            startRadius: 0,
            endCenter: glowCenter,
            endRadius: fSize * 0.48,
            options: []
        )
    }

    // Stylized layered display frame
    let frameRect = cardRect.insetBy(dx: fSize * 0.17, dy: fSize * 0.22)
    let framePath = CGPath(
        roundedRect: frameRect,
        cornerWidth: fSize * 0.06,
        cornerHeight: fSize * 0.06,
        transform: nil
    )
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.88, 0.85, 1.0, 0.92])!)
    ctx.setLineWidth(max(1.5, fSize * 0.035))
    ctx.addPath(framePath)
    ctx.strokePath()

    // Horizon wave inside frame
    ctx.beginPath()
    ctx.move(to: CGPoint(x: frameRect.minX + frameRect.width * 0.12, y: frameRect.minY + frameRect.height * 0.32))
    ctx.addCurve(
        to: CGPoint(x: frameRect.maxX - frameRect.width * 0.12, y: frameRect.minY + frameRect.height * 0.45),
        control1: CGPoint(x: frameRect.minX + frameRect.width * 0.38, y: frameRect.minY + frameRect.height * 0.68),
        control2: CGPoint(x: frameRect.minX + frameRect.width * 0.65, y: frameRect.minY + frameRect.height * 0.16)
    )
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.68, 0.48, 1.0, 1.0])!)
    ctx.setLineWidth(max(1.5, fSize * 0.04))
    ctx.setLineCap(.round)
    ctx.strokePath()

    ctx.restoreGState()

    guard let image = ctx.makeImage() else {
        fatalError("Failed to make CGImage for \(filename)")
    }
    let outputURL = URL(fileURLWithPath: iconsetPath).appendingPathComponent(filename)
    guard let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Failed to create image destination for \(filename)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        fatalError("Failed to write PNG for \(filename)")
    }
}
SWIFT

    iconutil -c icns "$ICONSET_DIR" -o "$ICON_PATH"
    rm -rf "$ICONSET_DIR"
fi

xattr -cr "$APP_BUNDLE"
codesign --force --deep -s - "$APP_BUNDLE"
echo "Packaged and signed: $APP_BUNDLE"
