#!/bin/zsh
# Adds App Intents metadata (Contents/Resources/Metadata.appintents) to the built app, so its Shortcuts actions
# appear in the Shortcuts app. Xcode does this itself; SwiftPM doesn't, so this runs the same two steps:
#   1. compile Sources/Daisywheel/Intents.swift once more, asking swiftc for the constant values App Intents reads;
#   2. run Xcode's appintentsmetadataprocessor over them, the binary and a linker dependency record.
# Adapted from OpenShelf's scripts/appintents-metadata.sh (MIT, see THIRD_PARTY.md).
# Usage: scripts/appintents-metadata.sh <Daisywheel.app> <SwiftPM bin dir (holds DaisywheelCore.swiftmodule)>
set -euo pipefail
cd "$(dirname "$0")/.."
APP="$1"; MODS="$2"
SDK="$(xcrun --show-sdk-path)"; TRIPLE="arm64-apple-macos26.0"
WORK=.build/appintents; rm -rf "$WORK"; mkdir -p "$WORK"
BIN="$APP/Contents/MacOS/Daisywheel"
otool -L "$BIN" | grep -q '/AppIntents.framework/' || { echo "appintents: the binary doesn't link AppIntents"; exit 1; }
PROCESSOR="$(xcrun --find appintentsmetadataprocessor)"
TOOLCHAIN="$(cd "$(dirname "$PROCESSOR")/../.." && pwd)"

cat > "$WORK/protocols.json" <<'EOF'
["AppIntent","AppEntity","AppEnum","TransientEntity","EntityQuery","DynamicOptionsProvider","AppShortcutsProvider",
 "AppShortcutProviding","AnyResolverProviding","AppIntentsPackage","IntentValueQuery","_IntentValueRepresentable"]
EOF
SRC="$PWD/Sources/Daisywheel/Intents.swift"
echo "$SRC" > "$WORK/Daisywheel.SwiftFileList"
echo "$PWD/$WORK/Daisywheel.swiftconstvalues" > "$WORK/Daisywheel.SwiftConstValuesFileList"
: > "$WORK/Daisywheel.DependencyMetadataFileList"; : > "$WORK/Daisywheel.DependencyStaticMetadataFileList"

# The Core's swiftmodule refers to the CWebP C module: point swiftc at its header.
print "module CWebP { header \"$PWD/Sources/CWebP/include/CWebP.h\"\n export * }" > "$WORK/module.modulemap"
# Step 1: only the constant values are kept (Intents.swift depends on DaisywheelCore alone, so it compiles by itself).
xcrun swiftc -sdk "$SDK" -target "$TRIPLE" -swift-version 6 -parse-as-library -Onone -module-name Daisywheel -wmo -c "$SRC" \
  -I "$MODS" -I "$WORK" -o "$WORK/Daisywheel.o" \
  -emit-const-values-path "$WORK/Daisywheel.swiftconstvalues" -Xfrontend -const-gather-protocols-file -Xfrontend "$WORK/protocols.json"
[[ -s "$WORK/Daisywheel.swiftconstvalues" ]] || { echo "appintents: swiftc wrote no constant values"; exit 1; }

# The processor learns that AppIntents is linked from a linker dependency record: 0x00 version, 0x10 input, 0x40 output.
printf '\000ld\000\020%s\000\100%s\000' "$SDK/System/Library/Frameworks/AppIntents.framework/AppIntents.tbd" "$BIN" > "$WORK/dependency_info.dat"

HELP="$("$PROCESSOR" --help 2>&1 || true)"
ARGS=(--toolchain-dir "$TOOLCHAIN" --module-name Daisywheel --sdk-root "$SDK" --platform-family macOS --deployment-target 26.0
      --bundle-identifier "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist")"
      --output "$APP/Contents/Resources" --target-triple "$TRIPLE" --binary-file "$BIN" --dependency-file "$WORK/dependency_info.dat"
      --stringsdata-file "$WORK/ExtractedAppShortcutsMetadata.stringsdata" --source-file-list "$WORK/Daisywheel.SwiftFileList"
      --metadata-file-list "$WORK/Daisywheel.DependencyMetadataFileList" --swift-const-vals-list "$WORK/Daisywheel.SwiftConstValuesFileList")
grep -q -- --xcode-version <<<"$HELP" && ARGS+=(--xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')")
grep -q -- --static-metadata-file-list <<<"$HELP" && ARGS+=(--static-metadata-file-list "$WORK/Daisywheel.DependencyStaticMetadataFileList")
for flag in --compile-time-extraction --deployment-aware-processing --no-app-shortcuts-localization; do grep -q -- $flag <<<"$HELP" && ARGS+=($flag); done
rm -rf "$APP/Contents/Resources/Metadata.appintents"
"$PROCESSOR" "${ARGS[@]}" >"$WORK/processor.log" 2>&1 || { cat "$WORK/processor.log"; echo "appintents: processor failed"; exit 1; }
[[ -d "$APP/Contents/Resources/Metadata.appintents" ]] || { cat "$WORK/processor.log"; echo "appintents: no metadata written"; exit 1; }
echo "App Intents metadata: $(ls "$APP/Contents/Resources/Metadata.appintents" | tr '\n' ' ')"
