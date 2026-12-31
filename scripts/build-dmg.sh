#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

FORCE_BUILD=0
for arg in "$@"; do
    case "$arg" in
        --build)
            FORCE_BUILD=1
            ;;
        -h|--help)
            cat <<'EOF'
Usage: ./scripts/build-dmg.sh [--build]

Creates a drag-in macOS installer DMG containing EarpodsVoice.app and an
Applications symlink, preserving the app's code signature so Gatekeeper
supports both:
  - "App Store and Identified Developers" (System Settings -> Privacy & Security -> Allow / Open Anyway)
  - "Anywhere" (允许未知来源)

Environment variables:
  DIST_DIR           Output directory (default: dist)
  APP_BUNDLE         Path to built .app bundle (default: dist/EarpodsVoice.app)
  DMG_PATH           Output DMG path (default: dist/EarpodsVoice-<version>-<arch>.dmg)
  VOLUME_NAME        Mounted DMG volume name (default: EarpodsVoice)
  CODESIGN_IDENTITY  Codesign identity; '-' skips DMG signing (default: -)
  NOTARY_PROFILE     Optional notarytool keychain profile (requires Developer ID)
  SKIP_DMG_UI        Set to 1 to skip Finder layout customization (osascript)
EOF
            exit 0
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            exit 1
            ;;
    esac
done

APP_NAME="EarpodsVoice"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
APP_BUNDLE="${APP_BUNDLE:-$DIST_DIR/$APP_NAME.app}"
VOLUME_NAME="${VOLUME_NAME:-$APP_NAME}"
IDENTITY="${CODESIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
SKIP_DMG_UI="${SKIP_DMG_UI:-0}"

if [[ "$FORCE_BUILD" -eq 1 || ! -d "$APP_BUNDLE" ]]; then
    "$ROOT_DIR/scripts/build-app.sh"
fi

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "Error: app bundle not found at $APP_BUNDLE" >&2
    exit 1
fi

INFO_PLIST="$APP_BUNDLE/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$INFO_PLIST" 2>/dev/null || echo "1.0.0")"

BIN_PATH="$APP_BUNDLE/Contents/MacOS/$APP_NAME"
ARCH_RAW="$(lipo -archs "$BIN_PATH" 2>/dev/null || uname -m)"
if [[ "$ARCH_RAW" == *"arm64"* && "$ARCH_RAW" == *"x86_64"* ]]; then
    ARCH="universal"
else
    ARCH="${ARCH_RAW%% *}"
fi

DMG_PATH="${DMG_PATH:-$DIST_DIR/$APP_NAME-$VERSION-$ARCH.dmg}"
mkdir -p "$(dirname "$DMG_PATH")"

echo "==> Verifying app bundle signature before packaging..."
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/earpodsvoice-dmg.XXXXXX")"
STAGING_DIR="$WORK_DIR/staging"
BG_DIR="$STAGING_DIR/.background"
RW_DMG="$WORK_DIR/$APP_NAME-rw.dmg"
MOUNT_DIR=""

cleanup() {
    if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
        hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

mkdir -p "$STAGING_DIR" "$BG_DIR"

echo "==> Staging $APP_NAME.app and Applications symlink..."
ditto --norsrc --noextattr --noqtn "$APP_BUNDLE" "$STAGING_DIR/$APP_NAME.app"
ln -s /Applications "$STAGING_DIR/Applications"

# Verify staged copy has an intact signature (no tampering or broken sealed resources)
codesign --verify --deep --strict "$STAGING_DIR/$APP_NAME.app"

# Generate clean drag-in background image (560x360 @2x = 1120x720)
BG_PNG="$BG_DIR/background.png"
if [[ "$SKIP_DMG_UI" != "1" ]]; then
    echo "==> Generating DMG drag-in background..."
    cat > "$WORK_DIR/gen_bg.swift" <<'SWIFT'
import AppKit
import Foundation

let args = CommandLine.arguments
let outPath = args[1]

let width = 560
let height = 360
let scale = 2
let pixelW = width * scale
let pixelH = height * scale

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: pixelW,
    pixelsHigh: pixelH,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("Failed to allocate bitmap\n", stderr)
    exit(1)
}
rep.size = NSSize(width: width, height: height)

NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
let cg = ctx.cgContext

// Subtle vertical light background gradient
let bgColors = [
    NSColor(calibratedRed: 0.96, green: 0.965, blue: 0.98, alpha: 1.0).cgColor,
    NSColor(calibratedRed: 0.91, green: 0.925, blue: 0.95, alpha: 1.0).cgColor
] as CFArray
let colorSpace = CGColorSpaceCreateDeviceRGB()
let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0])!
cg.drawLinearGradient(
    gradient,
    start: CGPoint(x: 0, y: CGFloat(height)),
    end: CGPoint(x: 0, y: 0),
    options: []
)

// Subtle top hairline glow
cg.setStrokeColor(NSColor.white.withAlphaComponent(0.8).cgColor)
cg.setLineWidth(1.0)
cg.move(to: CGPoint(x: 0, y: CGFloat(height) - 0.5))
cg.addLine(to: CGPoint(x: CGFloat(width), y: CGFloat(height) - 0.5))
cg.strokePath()

// Finder coordinates are top-down (y=175 -> flipped in CoreGraphics: 360 - 175 = 185)
let iconCenterY: CGFloat = CGFloat(height) - 168
let leftX: CGFloat = 155
let rightX: CGFloat = 405

// Subtle rounded drop hint ring around Applications folder
let dropRect = NSRect(x: rightX - 72, y: iconCenterY - 72, width: 144, height: 144)
let dropPath = NSBezierPath(roundedRect: dropRect, xRadius: 24, yRadius: 24)
dropPath.setLineDash([6, 5], count: 2, phase: 0)
dropPath.lineWidth = 1.5
NSColor(calibratedRed: 0.25, green: 0.45, blue: 0.85, alpha: 0.30).setStroke()
dropPath.stroke()
NSColor(calibratedRed: 0.25, green: 0.45, blue: 0.85, alpha: 0.05).setFill()
dropPath.fill()

// Crisp directional arrow pointing left -> right
let arrowStartX: CGFloat = leftX + 78
let arrowEndX: CGFloat = rightX - 88
let arrowY: CGFloat = iconCenterY + 6

let shaft = NSBezierPath()
shaft.move(to: NSPoint(x: arrowStartX, y: arrowY))
shaft.line(to: NSPoint(x: arrowEndX, y: arrowY))
shaft.lineWidth = 3.0
shaft.lineCapStyle = .round
NSColor(calibratedRed: 0.22, green: 0.36, blue: 0.62, alpha: 0.65).setStroke()
shaft.stroke()

let head = NSBezierPath()
head.move(to: NSPoint(x: arrowEndX - 11, y: arrowY + 10))
head.line(to: NSPoint(x: arrowEndX + 2, y: arrowY))
head.line(to: NSPoint(x: arrowEndX - 11, y: arrowY - 10))
head.lineWidth = 3.0
head.lineCapStyle = .round
head.lineJoinStyle = .round
NSColor(calibratedRed: 0.22, green: 0.36, blue: 0.62, alpha: 0.65).setStroke()
head.stroke()

// Subtle bottom helper text
let hint = "Drag EarpodsVoice to Applications"
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 13, weight: .medium),
    .foregroundColor: NSColor(calibratedRed: 0.28, green: 0.33, blue: 0.42, alpha: 0.78)
]
let size = (hint as NSString).size(withAttributes: attrs)
(hint as NSString).draw(
    at: NSPoint(x: (CGFloat(width) - size.width) / 2.0, y: 38),
    withAttributes: attrs
)

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try png.write(to: URL(fileURLWithPath: outPath))
SWIFT

    mkdir -p "$ROOT_DIR/.build/cache/clang"
    if ! swift -module-cache-path "$ROOT_DIR/.build/cache/clang" "$WORK_DIR/gen_bg.swift" "$BG_PNG"; then
        echo "Warning: failed to generate background image; continuing without custom background." >&2
        rm -f "$BG_PNG"
    fi
fi

# Calculate generous RW image size so Finder has space for .DS_Store & icon
APP_SIZE_KB="$(du -sk "$STAGING_DIR" | awk '{print $1}')"
IMAGE_SIZE_MB="$(( (APP_SIZE_KB / 1024) + 40 ))"

echo "==> Creating temporary read-write DMG (${IMAGE_SIZE_MB}MB)..."
hdiutil create \
    -srcfolder "$STAGING_DIR" \
    -volname "$VOLUME_NAME" \
    -fs HFS+ \
    -fsargs "-c c=64,a=16,e=16" \
    -format UDRW \
    -size "${IMAGE_SIZE_MB}m" \
    -ov \
    "$RW_DMG" >/dev/null

echo "==> Mounting temporary DMG..."
ATTACH_OUTPUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
MOUNT_DIR="$(printf "%s\n" "$ATTACH_OUTPUT" | grep -E '/Volumes/' | sed -E 's/^.*(\/Volumes\/.*)$/\1/' | tail -n1)"
DEVICE="$(printf "%s\n" "$ATTACH_OUTPUT" | awk 'NR==1{print $1}')"

if [[ -z "$MOUNT_DIR" || ! -d "$MOUNT_DIR" ]]; then
    echo "Error: failed to mount temporary DMG." >&2
    exit 1
fi

# Set custom volume icon using AppIcon.icns
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    cp -X "$ROOT_DIR/Resources/AppIcon.icns" "$MOUNT_DIR/.VolumeIcon.icns"
    if command -v SetFile >/dev/null 2>&1; then
        SetFile -c icnC "$MOUNT_DIR/.VolumeIcon.icns" 2>/dev/null || true
        SetFile -a C "$MOUNT_DIR" 2>/dev/null || true
    fi
fi

# Configure Finder drag-in layout
if [[ "$SKIP_DMG_UI" != "1" ]]; then
    echo "==> Applying Finder drag-in layout..."
    BG_SCRIPT_LINE=""
    if [[ -f "$MOUNT_DIR/.background/background.png" ]]; then
        BG_SCRIPT_LINE="set background picture of viewOptions to file \".background:background.png\""
    fi

    if ! osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOLUME_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {220, 160, 780, 520}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set text size of viewOptions to 13
        $BG_SCRIPT_LINE
        set position of item "$APP_NAME.app" of container window to {155, 168}
        set position of item "Applications" of container window to {405, 168}
        close
        open
        update without registering applications
        delay 2
        close
    end tell
end tell
APPLESCRIPT
    then
        echo "Warning: could not customize Finder window layout (e.g. headless/no Finder permission). Continuing with valid drag-in DMG." >&2
    fi
fi

# Hide background folder if SetFile is available
if [[ -d "$MOUNT_DIR/.background" ]] && command -v SetFile >/dev/null 2>&1; then
    SetFile -a V "$MOUNT_DIR/.background" 2>/dev/null || true
fi

# Remove extra Finder fsevents metadata and flush writes
rm -rf "$MOUNT_DIR/.fseventsd" "$MOUNT_DIR/.Trashes" 2>/dev/null || true
sync

echo "==> Detaching temporary DMG..."
DETACHED=0
for _ in 1 2 3 4 5; do
    if hdiutil detach "$DEVICE" >/dev/null 2>&1; then
        DETACHED=1
        break
    fi
    sleep 1
done
if [[ "$DETACHED" -ne 1 ]]; then
    hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
fi
MOUNT_DIR=""

echo "==> Converting to compressed read-only DMG: $DMG_PATH"
rm -f "$DMG_PATH"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG_PATH" >/dev/null

# Optional Developer ID signing & notarization of the DMG
if [[ "$IDENTITY" != "-" ]]; then
    echo "==> Signing DMG with identity '$IDENTITY'..."
    codesign --force --timestamp --sign "$IDENTITY" "$DMG_PATH"

    if [[ -n "$NOTARY_PROFILE" ]]; then
        echo "==> Submitting DMG for notarization (profile: $NOTARY_PROFILE)..."
        xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
        echo "==> Stapling notarization ticket..."
        xcrun stapler staple "$DMG_PATH"
    fi
fi

echo "==> Verifying DMG integrity..."
hdiutil verify "$DMG_PATH" >/dev/null

DMG_SIZE="$(du -sh "$DMG_PATH" | awk '{print $1}')"
DMG_SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"

cat <<EOF
==> Done: $DMG_PATH
    Size:   $DMG_SIZE
    SHA256: $DMG_SHA256
    App signing: $(if [[ "$IDENTITY" == "-" ]]; then echo "ad-hoc (no Developer ID)"; else echo "$IDENTITY"; fi)

Opening instructions on macOS:
  1. Open the DMG and drag EarpodsVoice.app into Applications.
  2. Under "App Store and Identified Developers":
     Launch once -> click Done -> System Settings -> Privacy & Security -> Allow / Open Anyway.
  3. Under "Anywhere" (允许未知来源):
     Launch directly.
EOF
