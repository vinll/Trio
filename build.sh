#!/bin/zsh
# Builds Trio.app into ./build
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/VolumeMixer"

APP=build/Trio.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# SwiftPM records the minimum macOS as the SDK version, and macOS then draws the app with the
# controls of that older system. Record the real SDK to get the current design.
vtool -set-build-version macos 14.2 "$(xcrun --sdk macosx --show-sdk-version)" -replace \
    -output "$APP/Contents/MacOS/Trio" "$BIN" 2>/dev/null
chmod +x "$APP/Contents/MacOS/Trio"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R Resources/AppIcon.icns Resources/Assets.car Resources/en.lproj Resources/zh-Hans.lproj "$APP/Contents/Resources/"

# macOS ties permissions (screen recording, audio) to the signature. A fixed certificate keeps
# them valid across updates; without one, every build is a new app to the system.
IDENTITY=$(security find-identity -p codesigning | awk '/"VolumeMixer Local Signing"/ {print $2; exit}')
[[ -n "$IDENTITY" ]] || echo "No local signing certificate: permissions must be granted again after each build"
codesign --force --sign "${IDENTITY:--}" --entitlements Resources/VolumeMixer.entitlements "$APP"
echo "Built $APP"
