#!/bin/zsh
# Builds Daisywheel (release, arm64), assembles build/Daisywheel.app with its Finder Quick Action extension and
# App Intents metadata, and signs both with the hardened runtime + sandbox entitlements. Local use only: no
# notarization, no timestamp server. SIGN_ID="-" forces ad-hoc. Default: the first "Developer ID Application" identity.
# SwiftPM + scripts, no Xcode project: the extension is one small file compiled with swiftc.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}

swift build -c release --arch arm64
BINDIR="$(swift build -c release --arch arm64 --show-bin-path)"
APP=build/Daisywheel.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/PlugIns"
cp "$BINDIR/Daisywheel" "$APP/Contents/MacOS/Daisywheel"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/PrivacyInfo.xcprivacy "$APP/Contents/Resources/"
cp THIRD_PARTY.md "$APP/Contents/Resources/"   # shown in Settings › About › Licences
cp Resources/AppIcon.icns "$APP/Contents/Resources/"   # drawn by scripts/make-icon.sh
cp Resources/AppIcon/Daisy.png "$APP/Contents/Resources/" # the tour's practice photo, also drawn by make-icon.sh

# Finder Quick Action: an app extension (NSExtensionMain entry point), sandboxed on its own.
APPEX="$APP/Contents/PlugIns/DaisywheelQuickAction.appex"
mkdir -p "$APPEX/Contents/MacOS"
cp QuickAction/Info.plist "$APPEX/Contents/Info.plist"
xcrun swiftc -O -swift-version 6 -target arm64-apple-macos26.0 -sdk "$(xcrun --show-sdk-path)" -application-extension \
  -module-name DaisywheelQuickAction QuickAction/ActionRequestHandler.swift \
  -Xlinker -e -Xlinker _NSExtensionMain -o "$APPEX/Contents/MacOS/DaisywheelQuickAction"

# Shortcuts actions: the metadata Xcode would generate.
scripts/appintents-metadata.sh "$APP" "$BINDIR"

ID="${SIGN_ID:-$(security find-identity -v -p codesigning | sed -nE 's/.*"(Developer ID Application: [^"]+)".*/\1/p' | head -n1)}"
[[ -n "$ID" ]] || ID="-"
# Inside out: the extension first, then the app. --timestamp=none: a secure timestamp needs Apple's server.
codesign --force --options runtime --timestamp=none --entitlements QuickAction/QuickAction.entitlements --sign "$ID" "$APPEX"
codesign --force --options runtime --timestamp=none --entitlements Resources/Daisywheel.entitlements --sign "$ID" "$APP"
codesign --verify --deep --strict "$APP"
echo "built + signed (${ID%%\(*}): $PWD/$APP"
