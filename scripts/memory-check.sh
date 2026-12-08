#!/bin/zsh
# Memory self-check: peak memory of one Compress job stays under its JobGate estimate, and a 20-photo batch on a
# simulated 8 GB Mac stays under that Mac's budget (1 GB). Synthetic photos only, off screen, every run capped at 2 GB.
# Runs with MallocLargeCache=0, as the app does (Info.plist LSEnvironment).
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} MallocLargeCache=0
B=.build/memcheck; BIN=$B/memcheck; IMG=$B/photos
mkdir -p "$B/webp" "$IMG"
OBJ=$B/webp
for c in Sources/CWebP/**/*.c; do o="$OBJ/${${c//\//_}%.c}.o"; [[ -f $o ]] || xcrun clang -O2 -w -I Sources/CWebP -target arm64-apple-macos26.0 -c "$c" -o "$o"; done
print "module CWebP { header \"$PWD/Sources/CWebP/include/CWebP.h\"\n export * }" > "$OBJ/module.modulemap"
xcrun swiftc -O -swift-version 5 -enable-bare-slash-regex -module-name memcheck -I "$OBJ" Sources/DaisywheelCore/*.swift scripts/memcheck/main.swift "$OBJ"/*.o -o "$BIN" 2>&1 | grep -E "error" || true
[[ -x $BIN ]] || { echo "build failed"; exit 1; }
[[ -f $IMG/photo48.heic ]] || "$BIN" make "$IMG"

# Runs the check with a hard 2 GB cap: killed (and FAIL) if it ever passes it.
capped() {
  "$@" > "$B/last.txt" & local pid=$!
  while kill -0 $pid 2>/dev/null; do
    local rss=$(ps -o rss= -p $pid 2>/dev/null | tr -d ' ')
    [[ -n $rss && $rss -gt 2000000 ]] && { kill -9 $pid; echo "peak=99999 KILLED"; return; }
    sleep 0.05
  done
  wait $pid; cat "$B/last.txt"
}
fails=0
check() { # label, limit MB, command…
  local label=$1 limit=$2; shift 2
  local line=$(capped "$@") peak
  peak=${${line#peak=}%% *}
  if (( peak <= limit )) && [[ $line == *"failed=0"* ]]; then echo "PASS $label: $line (limit $limit MB)"; else echo "FAIL $label: $line (limit $limit MB)"; fails=$((fails + 1)); fi
}
for f in photo24.jpg photo48.jpg photo48.heic; do
  px=$(sips -g pixelWidth -g pixelHeight "$IMG/$f" | awk '/pixel/{p = p ? p * $2 : $2} END {print p}')
  budget=$(( px * 12 / 1048576 + 32 )) # JobGate.cost + the harness itself
  for t in smaller smallest fit5 fit2 fit1; do check "one job $f $t" $budget "$BIN" job "$IMG/$f" $t; done
done
for f in photo24.jpg photo48.heic; do check "20 × $f fit5 on an 8 GB Mac" $((1024 + 64)) "$BIN" batch "$IMG/$f" fit5 20 8; done
echo; (( fails == 0 )) && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
