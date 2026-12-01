#!/bin/zsh
# Makes the manual test corpus: photos, a transparent PNG, an animated GIF, PDFs,
# audio, a portrait video with sound, 10 JPGs for a batch, and a corrupt file. All synthetic, tagged "Red",
# dated 2020-01-01. System tools only (sips, say, afconvert, swift). Run by a person, not by the app.
# Usage: scripts/make-fixtures.sh [folder]   (default: ~/Desktop/Daisywheel Test)
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="${1:-$HOME/Desktop/Daisywheel Test}"
mkdir -p "$DIR/batch"
SRC="/System/Library/Desktop Pictures/Mac Blue.heic"
sips -Z 1600 "$SRC" --out "$DIR/photo.heic" >/dev/null
sips -s format jpeg "$DIR/photo.heic" --out "$DIR/pic.jpg" >/dev/null
sips -s format png "$DIR/photo.heic" --out "$DIR/shot.png" >/dev/null
sips -s format jpeg -s formatOptions 100 "/System/Library/Desktop Pictures/iMac Blue.heic" --out "$DIR/big.jpg" >/dev/null   # ~12 MB, for Compress
cp "/System/Library/Desktop Pictures/.wallpapers/Sonoma/Sonoma Graphic Dark Landscape.mov" "$DIR/wallpaper.mov" 2>/dev/null || true # 72 MB 4K, for Compress video
sips -s format png -Z 400 "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/FinderIcon.icns" --out "$DIR/icon-transparent.png" >/dev/null 2>&1 || true
for i in {1..10}; do sips -Z $((300 + i * 40)) -s format jpeg "$SRC" --out "$DIR/batch/batch-$i.jpg" >/dev/null; done
say -o "$DIR/voice.aiff" "Daisywheel test. One, two, three. This is a short recording for the converter."
afconvert -f WAVE -d LEI16 "$DIR/voice.aiff" "$DIR/voice.wav"
afconvert -f m4af -d aac "$DIR/voice.aiff" "$DIR/song.m4a"
DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} xcrun swift scripts/fixtures.swift "$DIR"
print -n "this is not really a picture" > "$DIR/broken.heic"
cp "$DIR/batch/batch-1.jpg" "$DIR/batch/zz-broken.jpg"; print -n "garbage" > "$DIR/batch/zz-broken.jpg"
TAG="$(plutil -convert binary1 -o - - <<<'<plist version="1.0"><array><string>Red</string></array></plist>' | xxd -p | tr -d '\n')"
for f in "$DIR"/*(.) "$DIR"/batch/*(.); do
  xattr -wx com.apple.metadata:_kMDItemUserTags "$TAG" "$f"
  touch -t 202001011200 "$f"   # an earlier mtime also moves the creation date back on APFS
done
shasum -a 256 "$DIR"/*(.) > "$DIR/../daisywheel-before.sha256"   # originals must still match at the end
ls -lT "$DIR"
