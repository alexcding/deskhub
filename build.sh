#!/bin/zsh
# Builds build/DeskHub.app.
#   ./build.sh            build and sign
#   ./build.sh install    also copy to /Applications and launch it
#
# Signs with the first "Apple Development" identity so the microphone permission survives
# rebuilds; set SIGN_IDENTITY to choose another, or SIGN_IDENTITY=- for an ad-hoc signature.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/DeskHub.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp ".build/release/DeskHub" "$APP/Contents/MacOS/DeskHub"
cp Info.plist "$APP/Contents/Info.plist"
# The app icon, made by scripts/make-icon.swift.
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
echo "built $APP (signed: ${IDENTITY:-ad-hoc})"

if [[ "${1:-}" == "install" ]]; then
    DEST="/Applications/DeskHub.app"
    # Asks DeskHub to quit, so it first gives headphones playing L2HC back to macOS; a killed
    # DeskHub leaves them disconnected.
    osascript -l JavaScript -e 'ObjC.import("AppKit");
        $.NSRunningApplication.runningApplicationsWithBundleIdentifier("local.deskhub.app").js.forEach(app => app.terminate)' >/dev/null || true
    for _ in $(seq 150); do pgrep -x DeskHub >/dev/null || break; sleep 0.2; done
    pkill -x DeskHub || true
    rm -rf "$DEST"
    ditto "$APP" "$DEST"
    open "$DEST"
    echo "installed and launched $DEST"
fi
