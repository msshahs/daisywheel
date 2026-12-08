#!/bin/zsh
# Feature check: every format pair, tool, editor, recipe, watch preset, clipboard target, archive, batch size (1/5/20
# through the memory gate) and edge case (huge, tiny, empty, corrupt, emoji names, read-only folder, Downloads fallback,
# full disk, Stop and quit mid-batch). Synthetic files only, off screen, unsandboxed (the sandbox is
# scripts/sandbox-selftest.sh), every run capped at 2 GB. Writes .build/featurecheck/results.tsv.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} MallocLargeCache=0
B=.build/featurecheck; BIN=$B/featurecheck; WORK=$B/work; OBJ=$B/webp
mkdir -p "$OBJ" "$WORK"
for c in Sources/CWebP/**/*.c; do o="$OBJ/${${c//\//_}%.c}.o"; [[ -f $o ]] || xcrun clang -O2 -w -I Sources/CWebP -target arm64-apple-macos26.0 -c "$c" -o "$o"; done
print "module CWebP { header \"$PWD/Sources/CWebP/include/CWebP.h\"\n export * }" > "$OBJ/module.modulemap"
xcrun swiftc -O -swift-version 5 -enable-bare-slash-regex -module-name featurecheck -I "$OBJ" Sources/DaisywheelCore/*.swift scripts/featurecheck/main.swift "$OBJ"/*.o -o "$BIN" 2>&1 | grep -E "error" || true
[[ -x $BIN ]] || { echo "build failed"; exit 1; }

capped() { # runs "$@", killed if it passes 2 GB
  "$@" & local pid=$!
  while kill -0 $pid 2>/dev/null; do
    local rss=$(ps -o rss= -p $pid 2>/dev/null | tr -d ' ')
    [[ -n $rss && $rss -gt 2000000 ]] && { kill -9 $pid; print -u2 "KILLED at ${rss} KB"; }
    sleep 0.1
  done
  wait $pid
}
set +e
capped "$BIN" "$PWD/$WORK" > "$B/results.tsv"; rc=$?
set -e

# Quit mid-batch: kill a job half-way; nothing partial at the destination, and the launch-time sweep clears what it left.
# The destination is a small hidden disk image (-nobrowse: never in Finder), so its staging folder can be inspected.
Q=$PWD/$WORK/quit; rm -rf "$Q"; mkdir -p "$Q/vol" "$Q/temp/TemporaryItems"
hdiutil create -size 64m -fs APFS -volname DWQuit "$Q/q.dmg" >/dev/null && hdiutil attach -nobrowse -noautoopen -mountpoint "$Q/vol" "$Q/q.dmg" >/dev/null
mkdir -p "$Q/vol/out"
"$BIN" "$PWD/$WORK" quit "$PWD/$WORK/in/big.jpg" "$Q/vol/out" > "$Q/log" & qp=$!
for i in {1..100}; do grep -q "^done 0" "$Q/log" 2>/dev/null && break; sleep 0.1; done
sleep 0.3; kill -9 $qp 2>/dev/null; wait $qp 2>/dev/null || true
partial=$(ls -A "$Q/vol/out" | grep -c '^\.' || true)
left=( $Q/vol/**/(NSIRD_featurecheck_*|\(A Document Being Saved By featurecheck*)(N/) ) # on another disk macOS stages at its root
withfiles=0; for d in $left; do [[ -n $(ls -A "$d") ]] && withfiles=$((withfiles + 1)); cp -R "$d" "$Q/temp/TemporaryItems/"; done
for d in $Q/temp/TemporaryItems/*(N); do touch -t 202601010000 "$d"; done
swept=$("$BIN" "$PWD/$WORK" sweep "$Q/temp" | sed -n 's/^swept //p')
remain=$(ls -A "$Q/temp/TemporaryItems" | wc -l | tr -d ' ')
hdiutil detach "$Q/vol" -force >/dev/null; rm -f "$Q/q.dmg"
if (( partial == 0 && remain == 0 )); then st=PASS; else st=FAIL; rc=1; fi
print -r -- "Edge	quit mid-batch (killed during Under 1 MB)	big.jpg	$st	$(grep -c '^done' "$Q/log") finished copies, $partial partial at the destination; ${#left} staging folder(s) left (${withfiles} with a half-made file), $swept removed by the launch sweep (run on a copy), $remain remain" >> "$B/results.tsv"

grep -c "	PASS	" "$B/results.tsv" | xargs echo "PASS:"; grep "	FAIL	" "$B/results.tsv" || true
exit $rc
