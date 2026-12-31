#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

BUILD_DMG=0
for arg in "$@"; do
    case "$arg" in
        --dmg)
            BUILD_DMG=1
            ;;
        -h|--help)
            cat <<'EOF'
Usage: ./scripts/build-app.sh [--dmg]

Environment variables:
  BUILD_CONFIG       Swift build configuration (default: release)
  DIST_DIR           Output directory (default: dist)
  CODESIGN_IDENTITY  Codesign identity, '-' for ad-hoc (default: -)
  ENTITLEMENTS_PATH  Optional entitlements plist for Developer ID signing
EOF
            exit 0
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            exit 1
            ;;
    esac
done

CONFIG="${BUILD_CONFIG:-release}"
APP_NAME="EarpodsVoice"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
IDENTITY="${CODESIGN_IDENTITY:--}"
ENTITLEMENTS_PATH="${ENTITLEMENTS_PATH:-}"

mkdir -p "$ROOT_DIR/.build/cache"
export CLANG_MODULE_CACHE_PATH="$ROOT_DIR/.build/cache/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT_DIR/.build/cache/swiftpm"

echo "==> Building $APP_NAME ($CONFIG)..."
swift build --disable-sandbox -c "$CONFIG" --product "$APP_NAME"

BIN_DIR="$(swift build --disable-sandbox -c "$CONFIG" --show-bin-path)"
BIN_PATH="$BIN_DIR/$APP_NAME"

if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: executable not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

# Copy cleanly without resource forks / Finder metadata that can break code sealing
cp -X "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod 755 "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp -X "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    cp -X "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
if [[ -d "$ROOT_DIR/Resources/AppIcon.icon" ]]; then
    ditto --norsrc --noextattr --noqtn "$ROOT_DIR/Resources/AppIcon.icon" "$APP_BUNDLE/Contents/Resources/AppIcon.icon"
fi
printf "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

if [[ -d "$ROOT_DIR/Resources/i18n" ]]; then
    echo "==> Copying i18n resources..."
    mkdir -p "$APP_BUNDLE/Contents/Resources/i18n"
    cp -X "$ROOT_DIR/Resources/i18n/"*.json "$APP_BUNDLE/Contents/Resources/i18n/"
fi

# Strip stray metadata before signing so Gatekeeper sees a clean sealed bundle
# (prevents "App is damaged" and allows Privacy & Security -> Open Anyway / Allow).
find "$APP_BUNDLE" -name ".DS_Store" -delete
xattr -cr "$APP_BUNDLE" 2>/dev/null || true

echo "==> Codesigning with identity '$IDENTITY'..."
if [[ "$IDENTITY" == "-" ]]; then
    # Ad-hoc signature: required on Apple Silicon and compatible with Gatekeeper's
    # "Privacy & Security -> Open Anyway / Allow" as well as "Anywhere".
    codesign --force --deep --sign - "$APP_BUNDLE"
else
    CODESIGN_ARGS=(--force --deep --options runtime --timestamp --sign "$IDENTITY")
    if [[ -n "$ENTITLEMENTS_PATH" ]]; then
        if [[ ! -f "$ENTITLEMENTS_PATH" ]]; then
            echo "Error: entitlements file not found at $ENTITLEMENTS_PATH" >&2
            exit 1
        fi
        CODESIGN_ARGS+=(--entitlements "$ENTITLEMENTS_PATH")
    fi
    codesign "${CODESIGN_ARGS[@]}" "$APP_BUNDLE"
fi

echo "==> Verifying signature..."
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

echo "==> Done: $APP_BUNDLE"

if [[ "$BUILD_DMG" -eq 1 ]]; then
    "$ROOT_DIR/scripts/build-dmg.sh"
fi
