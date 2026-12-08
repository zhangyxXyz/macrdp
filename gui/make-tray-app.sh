#!/bin/bash
# Build the macrdp Controller menu-bar app: `swift build` the SwiftPM
# executable, wrap it in macrdpController.app (LSUIElement, signed), install it.
#
# Env overrides:
#   APP_DIR=/Applications              # install location (default /Applications)
#   CODESIGN_IDENTITY="-"             # "-" = ad-hoc; or a Developer ID name
#   SWIFT_SDK=/path/to/MacOSX.sdk     # optional per-build SDK override
#   MACRDP_TARGET=aarch64-apple-darwin # optional ARM64 cross-build (unset: native)
#   CONTROLLER_BUNDLE_PREFIX          # signing team's prefix; defaults to BUNDLE_PREFIX
#   CONTROLLER_STAGE_DIR              # intermediate output (default: target/)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUI_DIR="$REPO_ROOT/gui"
APP_DIR="${APP_DIR:-/Applications}"
IDENTITY="${CODESIGN_IDENTITY:--}"
APP_NAME="macrdpController.app"
# BUNDLE_PREFIX identifies the paired server and its existing launchd job.
BUNDLE_PREFIX="${BUNDLE_PREFIX:-com.clintcan}"
CONTROLLER_BUNDLE_PREFIX="${CONTROLLER_BUNDLE_PREFIX:-$BUNDLE_PREFIX}"
CONTROLLER_ID="$CONTROLLER_BUNDLE_PREFIX.macrdp.controller"
STAGE_DIR="${CONTROLLER_STAGE_DIR:-$REPO_ROOT/target}"
if [ "${CAMERA_EXTENSION:-0}" = "1" ] && [ "$IDENTITY" != "-" ]; then
    [ -f "${PROVISION_PROFILE:-}" ] || { echo "Set PROVISION_PROFILE to the controller's System Extension provisioning profile." >&2; exit 1; }
fi
if [ "${NOTARIZE:-0}" = "1" ]; then
    [ "$IDENTITY" != "-" ] || { echo "NOTARIZE=1 requires a Developer ID Application identity" >&2; exit 1; }
    : "${NOTARY_PROFILE:?set NOTARY_PROFILE to the notarytool Keychain profile name}"
fi

VERSION="$(grep -m1 '^version' "$REPO_ROOT/Cargo.toml" | cut -d'"' -f2)"
[ -n "$VERSION" ] || { echo "could not read version from Cargo.toml" >&2; exit 1; }
SOURCE_COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD)"

echo "==> macrdpController v$VERSION  (id: $CONTROLLER_ID, identity: $IDENTITY, install: $APP_DIR)"

echo "==> swift build -c release"
SWIFT_ARGS=(--package-path "$GUI_DIR" --scratch-path "$GUI_DIR/.build" -c release --product macrdptray)
case "${MACRDP_TARGET:-}" in
    "") ;;
    aarch64-apple-darwin) SWIFT_ARGS+=(--triple arm64-apple-macosx) ;;
    *) echo "unsupported MACRDP_TARGET: $MACRDP_TARGET" >&2; exit 1 ;;
esac
if [ -n "${SWIFT_SDK:-}" ]; then SWIFT_ARGS+=(--sdk "$SWIFT_SDK"); fi
swift build "${SWIFT_ARGS[@]}"
BIN="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)/macrdptray"
[ -x "$BIN" ] || { echo "build produced no binary at $BIN" >&2; exit 1; }

STAGE="$STAGE_DIR/$APP_NAME"
echo "==> staging $STAGE"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"

cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>macrdp Controller</string>
    <key>CFBundleDisplayName</key><string>macrdp Controller</string>
    <key>CFBundleIdentifier</key><string>$CONTROLLER_ID</string>
    <key>MacrdpServerLaunchAgentLabel</key><string>$BUNDLE_PREFIX.macrdp</string>
    <key>CFBundleExecutable</key><string>macrdptray</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>${VERSION%-dev}</string>
    <key>MacrdpReleaseVersion</key><string>$VERSION</string>
    <key>MacrdpSourceCommit</key><string>$SOURCE_COMMIT</string>
    <key>CFBundleShortVersionString</key><string>${VERSION%-dev}</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

cp "$BIN" "$STAGE/Contents/MacOS/macrdptray"
chmod +x "$STAGE/Contents/MacOS/macrdptray"

# App icon (optional): packaging/macrdpController.png or packaging/icon.png.
ICON_SRC=""
for c in "$REPO_ROOT/packaging/macrdpController.png" "$REPO_ROOT/packaging/icon.png"; do
    [ -f "$c" ] && { ICON_SRC="$c"; break; }
done
if [ -n "$ICON_SRC" ]; then
    "$REPO_ROOT/packaging/make-icns.sh" "$ICON_SRC" "$STAGE/Contents/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon' "$STAGE/Contents/Info.plist" \
        2>/dev/null || /usr/libexec/PlistBuddy -c 'Set :CFBundleIconFile AppIcon' "$STAGE/Contents/Info.plist"
    echo "==> app icon: $(basename "$ICON_SRC")"
fi

# Ad-hoc ("-") can't use a secure timestamp; a real Developer ID must
# (notarization requires it).
if [ "$IDENTITY" = "-" ]; then TS="--timestamp=none"; else TS="--timestamp"; fi

# Optional: embed + activate the macrdp Camera CoreMediaIO system extension
# (camera redirection Phase 3). CAMERA_EXTENSION=1 builds the extension via
# packaging/make-camera-extension.sh, embeds it in Contents/Library/
# SystemExtensions/, and signs THIS controller with the system-extension.install
# entitlement + a provisioning profile so OSSystemExtensionRequest can activate it.
# Unset (the normal controller build) → no extension, no entitlements, unchanged.
SIGN_ARGS=(--force --options runtime "$TS" -s "$IDENTITY")
if [ "${CAMERA_EXTENSION:-0}" = "1" ]; then
    [ "$IDENTITY" != "-" ] || echo "==> WARNING: ad-hoc camera-extension build won't activate (Developer ID + profiles needed)" >&2
    TEAM_ID="${TEAM_ID:-$(printf '%s' "$IDENTITY" | sed -n 's/.*(\([A-Z0-9]\{10\}\)).*/\1/p')}"
    APP_GROUP="${APP_GROUP:-${TEAM_ID:-TEAMIDXXXX}.$CONTROLLER_BUNDLE_PREFIX.macrdp}"
    # Build + sign the extension bundle (its own entitlements/profile).
    OUT_DIR="$STAGE_DIR" TEAM_ID="${TEAM_ID:-}" APP_GROUP="$APP_GROUP" \
        CODESIGN_IDENTITY="$IDENTITY" BUNDLE_PREFIX="$CONTROLLER_BUNDLE_PREFIX" \
        "$REPO_ROOT/packaging/make-camera-extension.sh"
    # The extension bundle is named after its CFBundleIdentifier (required — see
    # make-camera-extension.sh); mirror that here.
    EXT_SRC="$STAGE_DIR/$CONTROLLER_ID.camera.systemextension"
    [ -d "$EXT_SRC" ] || { echo "extension not built at $EXT_SRC" >&2; exit 1; }
    mkdir -p "$STAGE/Contents/Library/SystemExtensions"
    cp -R "$EXT_SRC" "$STAGE/Contents/Library/SystemExtensions/"
    echo "==> embedded $(basename "$EXT_SRC")"
    # The controller can be upgraded independently of the existing RDP server.
    # Keep a matching name-aware HAL driver and its installer in that same app.
    CODESIGN_IDENTITY="$IDENTITY" OUT_DIR="$STAGE/Contents/Resources" \
        "$REPO_ROOT/packaging/make-audio-plugin.sh"
    cp "$REPO_ROOT/packaging/install-audio-plugin.sh" "$STAGE/Contents/Resources/"
    # Controller entitlements: just system-extension.install (unsandboxed, no App
    # Group — the group lives only on the extension; see macrdp-controller.entitlements).
    SIGN_ARGS+=(--entitlements "$REPO_ROOT/packaging/macrdp-controller.entitlements")
    # Embed the controller's own provisioning profile (system-extension capability).
    if [ -n "${PROVISION_PROFILE:-}" ]; then
        [ -f "$PROVISION_PROFILE" ] || { echo "PROVISION_PROFILE not found: $PROVISION_PROFILE" >&2; exit 1; }
        cp "$PROVISION_PROFILE" "$STAGE/Contents/embedded.provisionprofile"
        echo "==> embedded controller provisioning profile"
    fi
fi

echo "==> codesign (hardened runtime, ts: $TS)"
codesign "${SIGN_ARGS[@]}" "$STAGE/Contents/MacOS/macrdptray"
# NOTE: no --deep on the sign — the embedded .systemextension is already signed
# with its OWN entitlements; a --deep re-sign would strip them. Signing the outer
# bundle seals the pre-signed extension by reference.
codesign "${SIGN_ARGS[@]}" "$STAGE"
codesign --verify --strict "$STAGE"

# Optional notarization (NOTARIZE=1, real Developer ID + NOTARY_PROFILE).
if [ "${NOTARIZE:-0}" = "1" ]; then
    if [ "${CAMERA_EXTENSION:-0}" = "1" ]; then
        camera_arch="$(uname -m)"
        if [ "${MACRDP_TARGET:-}" = "aarch64-apple-darwin" ]; then camera_arch=arm64; fi
        python3 "$REPO_ROOT/scripts/check-camera-bundle.py" "$STAGE" --arch "$camera_arch" --mode signed
    fi
    "$REPO_ROOT/packaging/notarize.sh" "$STAGE"
    if [ "${CAMERA_EXTENSION:-0}" = "1" ]; then
        python3 "$REPO_ROOT/scripts/check-camera-bundle.py" "$STAGE" --arch "$camera_arch" --mode distribution
    fi
fi

echo "==> installing to $APP_DIR/$APP_NAME"
if ! mkdir -p "$APP_DIR" 2>/dev/null || [ ! -w "$APP_DIR" ]; then
    echo "    $APP_DIR not writable — re-run with sudo or set APP_DIR=\$HOME/Applications" >&2
    exit 1
fi
if ! [ "$STAGE_DIR" -ef "$APP_DIR" ]; then
    rm -rf "$APP_DIR/$APP_NAME"
    cp -R "$STAGE" "$APP_DIR/$APP_NAME"
fi
codesign --verify --strict "$APP_DIR/$APP_NAME"

echo
echo "Done. Installed: $APP_DIR/$APP_NAME"
echo "Launch it:  open \"$APP_DIR/$APP_NAME\"   (a display icon appears in the menu bar)"
echo "Note: it controls the LaunchAgent from packaging/ — run make-app.sh +"
echo "      install-launchagent.sh first if you haven't."
