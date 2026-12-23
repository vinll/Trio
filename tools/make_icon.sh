#!/bin/zsh
# Compiles design/AppIcon.icon (edit it with Icon Composer) into Resources. Needs Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
xcrun actool design/AppIcon.icon --compile "$OUT" --app-icon AppIcon --platform macosx \
    --minimum-deployment-target 14.2 --output-partial-info-plist "$OUT/info.plist" >/dev/null
cp "$OUT/Assets.car" "$OUT/AppIcon.icns" Resources/
rm -rf "$OUT"
