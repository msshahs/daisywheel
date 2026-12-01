#!/bin/zsh
# Verifies Daisywheel's privacy guarantees on the signed bundle (adapted from LocalConvert's
# Scripts/verify-privacy.sh, MIT; see THIRD_PARTY.md):
#   1. Signature valid, hardened runtime, App Sandbox on, exactly the 4 expected entitlements.
#   2. No network entitlement; no networking framework linked; no URLSession/socket/DNS symbols imported.
#   3. No bundled frameworks, dylibs, XPC services or helper tools; the only plug-in is our Finder Quick Action,
#      sandboxed with nothing but app-sandbox, and it has no network symbols either.
# Usage: scripts/verify-privacy.sh [path/to/Daisywheel.app]
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/Daisywheel.app}"
BIN="$APP/Contents/MacOS/Daisywheel"
fail=0
pass() { print -P "%F{green}PASS%f $1"; }
bad()  { print -P "%F{red}FAIL%f $1"; fail=1; }

echo "Architectures: $(lipo -archs "$BIN")"
codesign --verify --deep --strict "$APP" 2>/dev/null && pass "code signature valid (deep, strict)" || bad "code signature invalid"
SIGNING="$(codesign -dvvv "$APP" 2>&1 || true)"
FLAGS="$(sed -nE 's/^CodeDirectory.*flags=([^ ]+).*/\1/p' <<<"$SIGNING" | head -n1)"
[[ "$FLAGS" == *runtime* ]] && pass "hardened runtime ($FLAGS)" || bad "hardened runtime missing ($FLAGS)"

ENT="$(codesign -d --entitlements :- "$APP" 2>/dev/null)"
JSON="$(plutil -convert json -o - - <<<"$ENT")"
echo "--- entitlements ---"; echo "$JSON" | tr ',{}' '\n\n\n' | sed '/^$/d; s/^/  /'; echo "--------------------"
KEYS="$(echo "$JSON" | grep -oE '"[^"]+":' | tr -d '":' | sort | tr '\n' ' ')"
EXPECTED="com.apple.security.app-sandbox com.apple.security.files.bookmarks.app-scope com.apple.security.files.downloads.read-write com.apple.security.files.user-selected.read-write "
[[ "$KEYS" == "$EXPECTED" ]] && pass "exactly the 4 planned entitlements" || bad "entitlements differ from plan: $KEYS"
grep -q "network" <<<"$ENT" && bad "a network entitlement is present" || pass "no network entitlement (sandbox blocks all networking)"
grep -qE "get-task-allow|com.apple.security.cs\.|temporary-exception" <<<"$ENT" && bad "debug / runtime-exception / temporary-exception entitlement present" || pass "no get-task-allow, cs.* or temporary exceptions"

if otool -L "$BIN" | grep -Eq "/Network.framework|/CFNetwork.framework|Sparkle|Firebase|Sentry"; then
  bad "networking / telemetry framework linked:"; otool -L "$BIN" | grep -E "Network|Sparkle|Firebase|Sentry"
else
  pass "no Network/CFNetwork/Sparkle/telemetry framework linked"
fi
APPEX="$APP/Contents/PlugIns/DaisywheelQuickAction.appex"
APPEXBIN="$APPEX/Contents/MacOS/DaisywheelQuickAction"
SYMBOLS="$(nm -u "$BIN" "$APPEXBIN" 2>/dev/null | grep -Ei "URLSession|NSURLConnection|nw_connection|nw_endpoint|_connect\$|_socket\$|_getaddrinfo|CFSocket|CFStreamCreatePairWithSocket|CFHTTP|WKWebView" || true)"
[[ -z "$SYMBOLS" ]] && pass "no URLSession / socket / DNS / web symbols imported (app and extension)" || { bad "network symbols imported:"; echo "$SYMBOLS"; }

EXTRA="$(find "$APP/Contents" \( -name "*.framework" -o -name "*.dylib" -o -name "*.xpc" -o -name "*.appex" \) ! -path "$APPEX" | head || true)"
EXES="$(ls "$APP/Contents/MacOS" | grep -v '^Daisywheel$' || true)"
[[ -z "$EXTRA$EXES" ]] && pass "no bundled frameworks, dylibs, XPC services or helpers (only the Quick Action)" || { bad "bundled code found:"; echo "$EXTRA$EXES"; }
if [[ -d "$APPEX" ]]; then
  XENT="$(codesign -d --entitlements :- "$APPEX" 2>/dev/null | plutil -convert json -o - - | grep -oE '"[^"]+":' | tr -d '":' | sort | tr '\n' ' ')"
  [[ "$XENT" == "com.apple.security.app-sandbox " ]] && pass "Quick Action: sandboxed, no other entitlement" || bad "Quick Action entitlements: $XENT"
  [[ "$(codesign -dvvv "$APPEX" 2>&1 | sed -nE 's/^CodeDirectory.*flags=([^ ]+).*/\1/p')" == *runtime* ]] && pass "Quick Action: hardened runtime" || bad "Quick Action: no hardened runtime"
  otool -L "$APPEXBIN" | grep -Eq "/Network.framework|/CFNetwork.framework" && bad "Quick Action links a network framework" || pass "Quick Action: no network framework"
else
  bad "Quick Action extension missing"
fi

echo "--- linked libraries ---"; otool -L "$BIN" | tail -n +2 | awk '{print "  "$1}'
echo
(( fail == 0 )) && print -P "%F{green}All privacy checks passed.%f" || { print -P "%F{red}Privacy checks FAILED.%f"; exit 1; }
