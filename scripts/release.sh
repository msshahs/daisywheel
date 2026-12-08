#!/bin/zsh
# Release build for Daisywheel, run on the maintainer's Mac. The Keychain holds every secret; this script never
# asks for or stores a password.
#   1. clean build from a snapshot of the source (git archive HEAD when this is a git repo), tests, make-app.sh
#   2. re-sign inside out (Quick Action and any helpers, then the app) with Developer ID + hardened runtime + secure timestamp
#   3. verify: deep/strict signature, timestamp, scripts/verify-privacy.sh (4 entitlements, no network)
#   4. notarize the app (notarytool --keychain-profile), staple it
#   5. DMG with a drag-to-Applications background (release/dmg/background.svg, dmgbuild), sign, notarize, staple
#   6. SHA-256 next to the DMG; optional App Store package (MAS=1, needs App Store certificates)
# Usage: scripts/release.sh [--dry-run]     DRY_RUN=1 also works. Dry run = everything except notarize + staple.
# Env: NOTARY_PROFILE (default mac-apps-notary), SIGN_ID (default: first Developer ID Application), SKIP_TESTS=1, MAS=1.
# Output: build/release/ (Daisywheel.app, Daisywheel-<version>.dmg, .sha256, notary logs).
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
NAME=Daisywheel
DRY=0; [[ "${1:-}" == --dry-run || "${DRY_RUN:-0}" == 1 ]] && DRY=1
PROFILE=${NOTARY_PROFILE:-mac-apps-notary}
VER=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
BUILDNO=$(plutil -extract CFBundleVersion raw Resources/Info.plist)
OUT=$PWD/build/release; SRC=$OUT/src; APP=$OUT/$NAME.app; DMG=$OUT/$NAME-$VER.dmg
step() { print -P "\n%F{cyan}== $1%f"; }
die() { print -P "%F{red}FAIL%f $1"; exit 1; }
warn() { (( DRY )) && print -P "%F{yellow}WARN%f $1 (dry run: continuing)" || die "$1"; }

step "preflight ($NAME $VER ($BUILDNO), $( ((DRY)) && echo dry run || echo release))"
ID="${SIGN_ID:-$(security find-identity -v -p codesigning | sed -nE 's/.*"(Developer ID Application: [^"]+)".*/\1/p' | head -n1)}"
[[ -n "$ID" ]] || die "no Developer ID Application certificate in the Keychain (Xcode › Settings › Accounts › Manage Certificates)"
echo "signing identity: ${ID%% \(*} (team ${${ID##*\(}%\)})"
STORE_CMD="xcrun notarytool store-credentials \"$PROFILE\" --apple-id \"<your Apple ID email>\" --team-id ${${ID##*\(}%\)}"
if (( DRY )); then
  echo "notary profile \"$PROFILE\": not checked in a dry run (checking contacts Apple). One-time setup if you haven't:"
  echo "  $STORE_CMD"
  echo "  (it asks for an app-specific password from account.apple.com and keeps it in your Keychain)"
elif ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
  die "no notarytool Keychain profile \"$PROFILE\". Create it once (it asks for an app-specific password from account.apple.com and stores it in your Keychain; nothing is saved in this repo):
  $STORE_CMD"
fi
CL=CHANGELOG.md; [[ -f $CL ]] || CL=release/repo-root/CHANGELOG.md
grep -q "^## \[$VER\]" "$CL" 2>/dev/null || warn "$CL has no '## [$VER]' entry: bump Info.plist or the changelog so they match"
[[ "$(plutil -extract CFBundleShortVersionString raw QuickAction/Info.plist)" == "$VER" ]] || warn "QuickAction/Info.plist version differs from the app's"
if git rev-parse --git-dir >/dev/null 2>&1; then
  [[ -z "$(git status --porcelain)" ]] || warn "git tree not clean"
  git describe --exact-match --tags HEAD 2>/dev/null | grep -x >/dev/null "v$VER" || warn "HEAD is not tagged v$VER"
else
  # ALLOW_SNAPSHOT=1: no repo yet (the public repo is made from export-public.sh), so build from the working folder.
  [[ "${ALLOW_SNAPSHOT:-0}" == 1 ]] && echo "note: not a git repo yet: building from a snapshot of the working folder (ALLOW_SNAPSHOT=1)" \
    || warn "not a git repo yet: building from a snapshot of the working folder (set ALLOW_SNAPSHOT=1 to release anyway)"
fi
echo "$(xcodebuild -version | tr '\n' ' ') · $(swift --version 2>&1 | head -1)"

step "clean snapshot → $SRC"
rm -rf "$OUT"; mkdir -p "$SRC"
if git rev-parse --git-dir >/dev/null 2>&1; then git archive HEAD | tar -x -C "$SRC"
else rsync -a --exclude build --exclude .build --exclude .swiftpm --exclude docs --exclude release --exclude .DS_Store ./ "$SRC/"; fi

if [[ "${SKIP_TESTS:-0}" != 1 ]]; then step "tests"; (cd "$SRC" && swift test 2>&1 | tail -3); fi

step "release build (make-app.sh)"
(cd "$SRC" && SIGN_ID="$ID" scripts/make-app.sh)
mv "$SRC/build/$NAME.app" "$APP"

step "sign inside out: Developer ID, hardened runtime, secure timestamp"
# Every nested piece (frameworks, extensions, helpers) keeps the identifier and entitlements make-app.sh gave it; this
# pass adds the secure timestamp notarization requires. Inside out: nested code first, then the app.
NESTED=( ${(f)"$(find "$APP/Contents" -mindepth 2 \( -name '*.framework' -o -name '*.appex' -o -name '*.xpc' \) -prune -print
  [[ -d "$APP/Contents/Helpers" ]] && find "$APP/Contents/Helpers" -type f -perm +111 || true)"} )
for c in $NESTED; do codesign --force --options runtime --timestamp --preserve-metadata=identifier,entitlements --sign "$ID" "$c"; done
codesign --force --options runtime --timestamp --entitlements Resources/$NAME.entitlements --sign "$ID" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
for c in $NESTED "$APP"; do [[ "$(codesign -dvv "$c" 2>&1)" == *$'\n'Timestamp=* ]] || die "no secure timestamp on $c"; done
echo "secure timestamp: yes (app + ${#NESTED} nested: ${(j:, :)NESTED:t})"
(cd "$SRC" && scripts/verify-privacy.sh "$APP") | grep -E 'PASS|FAIL|passed'

notarize() {   # $1: a .zip or .dmg. Saves Apple's log (read it even on success).
  if (( DRY )); then echo "DRY RUN skip: xcrun notarytool submit ${1:t} --keychain-profile $PROFILE --wait"; return; fi
  local out id; out=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait 2>&1) || true
  echo "$out"
  id=$(sed -nE 's/^ *id: ([0-9a-f-]{36}).*/\1/p' <<<"$out" | head -n1)
  [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" "$OUT/notary-${1:t}.json" >/dev/null 2>&1 || true
  grep -q 'status: Accepted' <<<"$out" || die "notarization of ${1:t} not accepted; log: $OUT/notary-${1:t}.json"
}
staple() {
  if (( DRY )); then echo "DRY RUN skip: xcrun stapler staple ${1:t}"; return; fi
  xcrun stapler staple "$1" && xcrun stapler validate "$1"
}

step "notarize + staple the app"
ditto -c -k --keepParent "$APP" "$OUT/$NAME-notarize.zip"
notarize "$OUT/$NAME-notarize.zip"; staple "$APP"; rm -f "$OUT/$NAME-notarize.zip"

step "DMG"
VENV=build/dmgbuild-venv   # dmgbuild (MIT) writes the Finder layout without driving Finder; pinned, outside the snapshot
[[ -x $VENV/bin/dmgbuild ]] || { python3 -m venv $VENV && $VENV/bin/pip install -q --disable-pip-version-check 'dmgbuild==2.0.0'; }
BG=$OUT/dmg; mkdir -p "$BG"
# background.svg is drawn at 2x (1320 × 800 px, 660 × 400 pt window); the 1x copy is scaled down from it.
sips -s format png release/dmg/background.svg --out "$BG/bg@2x.png" >/dev/null
sips -z 400 660 "$BG/bg@2x.png" --out "$BG/bg.png" >/dev/null
tiffutil -cathidpicheck "$BG/bg.png" "$BG/bg@2x.png" -out "$BG/background.tiff" >/dev/null 2>&1
$VENV/bin/dmgbuild -s release/dmg/settings.py -D app="$APP" -D background="$BG/background.tiff" "$NAME" "$DMG" >/dev/null
codesign --force --timestamp --sign "$ID" "$DMG"
notarize "$DMG"; staple "$DMG"

step "Gatekeeper"
if (( DRY )); then
  spctl -a -vv -t exec "$APP" 2>&1 | sed 's/^/  /' || true
  echo "  (expected in a dry run: 'Unnotarized Developer ID'. A real run must say 'Notarized Developer ID'.)"
else
  spctl -a -vv -t exec "$APP" 2>&1 | grep >/dev/null 'Notarized Developer ID' || die "spctl: app not accepted as Notarized Developer ID"
  spctl -a -vv -t open --context context:primary-signature "$DMG" 2>&1 | grep >/dev/null accepted || die "spctl: DMG rejected"
  echo "app + DMG accepted: Notarized Developer ID"
fi

step "SHA-256"
(cd "$OUT" && shasum -a 256 "${DMG:t}" | tee "${DMG:t}.sha256")
echo "size: $(du -h "$DMG" | cut -f1)"

if [[ "${MAS:-0}" == 1 ]]; then
  step "App Store package (same binary, Apple Distribution signature, provisioning profiles)"
  MID=$(security find-identity -v -p codesigning | sed -nE 's/.*"((Apple Distribution|3rd Party Mac Developer Application): [^"]+)".*/\1/p' | head -n1)
  INST=$(security find-identity -v | sed -nE 's/.*"((3rd Party Mac Developer Installer|Mac Installer Distribution): [^"]+)".*/\1/p' | head -n1)
  P=release/appstore/profiles
  if [[ -z "$MID" || -z "$INST" || ! -f $P/Daisywheel.provisionprofile || ! -f $P/QuickAction.provisionprofile ]]; then
    echo "skipped: needs an Apple Distribution + a Mac Installer Distribution certificate and $P/{Daisywheel,QuickAction}.provisionprofile"
  else
    TEAM=${${MID##*\(}%\)}; MAPP=$OUT/appstore/$NAME.app; mkdir -p "$OUT/appstore"
    (cd "$SRC" && SIGN_ID=- scripts/make-app.sh >/dev/null) && mv "$SRC/build/$NAME.app" "$MAPP"
    cp -X $P/Daisywheel.provisionprofile "$MAPP/Contents/embedded.provisionprofile"
    cp -X $P/QuickAction.provisionprofile "$MAPP/Contents/PlugIns/DaisywheelQuickAction.appex/Contents/embedded.provisionprofile"
    # App Store Connect rejects any file carrying com.apple.quarantine (error 91109): a profile downloaded in a browser has
    # it. Clear every extended attribute in the bundle before signing (the signature must be made after this).
    xattr -cr "$MAPP"
    ent() { cp "$1" "$2"; /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $TEAM.$3" \
      -c "Add :com.apple.developer.team-identifier string $TEAM" "$2" >/dev/null; }
    ent QuickAction/QuickAction.entitlements "$OUT/appstore/qa.entitlements" app.daisywheel.Daisywheel.QuickAction
    ent Resources/$NAME.entitlements "$OUT/appstore/app.entitlements" app.daisywheel.Daisywheel
    codesign --force --options runtime --entitlements "$OUT/appstore/qa.entitlements" --sign "$MID" "$MAPP/Contents/PlugIns/DaisywheelQuickAction.appex"
    codesign --force --options runtime --entitlements "$OUT/appstore/app.entitlements" --sign "$MID" "$MAPP"
    productbuild --component "$MAPP" /Applications --sign "$INST" "$OUT/appstore/$NAME-$VER.pkg"
    codesign --verify --deep --strict "$MAPP" || die "App Store app: signature invalid"
    X="$OUT/appstore/expanded"; rm -rf "$X"; pkgutil --expand-full "$OUT/appstore/$NAME-$VER.pkg" "$X" >/dev/null
    ! xattr -lr "$X" 2>/dev/null | grep -q com.apple.quarantine || die "com.apple.quarantine in the package payload"
    rm -rf "$X"; echo "payload: no com.apple.quarantine"
    echo "upload with Transporter: $OUT/appstore/$NAME-$VER.pkg"
  fi
fi

step "done"
(( DRY )) && echo "DRY RUN finished: signed + timestamped, NOT notarized. Re-run without --dry-run to notarize." \
          || echo "Release ready: attach the DMG and its .sha256 to the GitHub release, then update the website and the cask SHA."
echo "$DMG"
