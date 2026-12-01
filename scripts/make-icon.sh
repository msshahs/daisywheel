#!/bin/zsh
# Draws the app icon from code (AppIconArt in Sources/Daisywheel/Snapshot.swift, the same petals and sun as the wheel)
# and writes: Resources/AppIcon.icns (bundled by make-app.sh), Resources/AppIcon/AppIcon-1024.png,
# Resources/AppIcon/layers/{1-background,2-petals,3-centre}.png (unmasked 1024 px layers for Icon Composer),
# and the 18 pt menu bar glyph preview. Reproducible: rerun after changing AppIconArt.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
OUT=Resources/AppIcon
swift build -c debug --product Daisywheel >/dev/null
rm -rf "$OUT"; mkdir -p "$OUT"
"$(swift build --show-bin-path)/Daisywheel" --snapshots "$OUT" --icon
iconutil -c icns "$OUT/AppIcon.iconset" -o Resources/AppIcon.icns
rm -rf "$OUT/AppIcon.iconset"
echo "icon: $PWD/Resources/AppIcon.icns"
