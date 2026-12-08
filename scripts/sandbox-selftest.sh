#!/bin/zsh
# Compiles scripts/selftest/main.swift together with DaisywheelCore, signs it with the app's sandbox
# entitlements, and runs it. Every engine then converts synthetic files inside the self-test's own
# sandbox container. No UI, no user files. The binary lives in .build/ and is never shipped.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
# A sandboxed tool must live in a bundle (a bare one is killed with SIGTRAP), so wrap it in a background-only .app.
APP=.build/selftest/DaisywheelSelftest.app
OUT=$APP/Contents/MacOS/selftest
rm -rf "$APP"; mkdir -p "${OUT:h}"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.daisywheel.selftest</string>
  <key>CFBundleName</key><string>Daisywheel Selftest</string>
  <key>CFBundleExecutable</key><string>selftest</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSBackgroundOnly</key><true/>
</dict></plist>
PLIST
# libwebp (C) first, then the Core + self-test with a module map for it.
OBJ=.build/selftest/webp; rm -rf "$OBJ"; mkdir -p "$OBJ"
for c in Sources/CWebP/**/*.c; do xcrun clang -O2 -w -I Sources/CWebP -target arm64-apple-macos26.0 -c "$c" -o "$OBJ/${${c//\//_}%.c}.o"; done
print "module CWebP { header \"$PWD/Sources/CWebP/include/CWebP.h\"\n export * }" > "$OBJ/module.modulemap"
xcrun swiftc -O -swift-version 5 -enable-bare-slash-regex -module-name selftest -I "$OBJ" Sources/DaisywheelCore/*.swift scripts/selftest/main.swift "$OBJ"/*.o -o "$OUT" 2>&1 | grep -v warning || true
[[ -x "$OUT" ]] || { echo "build failed"; exit 1; }
# Always the same Developer ID: the sandbox container belongs to the signer, and a run signed any other way (ad-hoc,
# another certificate) makes macOS ask on screen whether it may use the container ("differs from previously opened versions").
ID=$(security find-identity -v -p codesigning | sed -nE 's/.*"(Developer ID Application: [^"]+)".*/\1/p' | head -n1)
[[ -n "$ID" && -z "${SIGN_ID:-}" ]] || { echo "refusing to run: needs the Developer ID certificate (SIGN_ID overrides are not allowed)"; exit 1; }
codesign --force --options runtime --timestamp=none --entitlements Resources/Daisywheel.entitlements --sign "$ID" "$APP"
"$OUT"
