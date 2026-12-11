#!/bin/bash
# Usage: scripts/release.sh <version> [--publish]      e.g. scripts/release.sh 1.1.0 --publish
# Builds a Developer ID-signed, notarised, stapled build/release/BoostGauge-<version>.dmg. Without --publish
# it prints the gh release command; with it, it pushes the current branch and creates the GitHub release. Needs a "Developer ID Application" certificate for the team in
# Config/Signing.local.xcconfig and a notarytool keychain profile (default boostgauge-notary, or set
# BOOSTGAUGE_NOTARY_PROFILE), created once with `xcrun notarytool store-credentials boostgauge-notary`.
# Updates: the DMG is signed with the Sparkle EdDSA key in the login Keychain (made once with Sparkle's
# generate_keys) and build/release/appcast.xml goes up with it, since the app's feed is the latest release's appcast.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(pwd)

fail() { echo "release: $*" >&2; exit 1; }

usage() { echo "usage: scripts/release.sh <version> [--publish]" >&2; exit 2; }
version="" publish=0
for arg in "$@"; do
  case "$arg" in
    --publish) publish=1 ;;
    -*) usage ;;
    *) [ -z "$version" ] || usage; version=$arg ;;
  esac
done
[ -n "$version" ] || usage
printf '%s' "$version" | grep -Eqx '[0-9]+\.[0-9]+(\.[0-9]+)?' || fail "version must look like 1.0.0, got '$version'"

profile=${BOOSTGAUGE_NOTARY_PROFILE:-boostgauge-notary}
local_config=Config/Signing.local.xcconfig

# --- Early checks: each stops with one line before anything slow runs.
command -v xcodegen >/dev/null || fail "xcodegen not found (brew install xcodegen)"
# Sparkle's tools ship in its package. BOOSTGAUGE_SPARKLE_BIN can point at another copy of its bin folder.
packages="$root/build/SourcePackages"
sparkle_bin=${BOOSTGAUGE_SPARKLE_BIN:-$packages/artifacts/sparkle/Sparkle/bin}
if [ -z "${BOOSTGAUGE_SPARKLE_BIN:-}" ] && [ ! -x "$sparkle_bin/sign_update" ]; then
  xcodegen generate --quiet
  if ! said=$(xcodebuild -resolvePackageDependencies -project BoostGauge.xcodeproj -scheme BoostGauge \
      -clonedSourcePackagesDirPath "$packages" -quiet 2>&1); then
    echo "$said" | tail -n 5 >&2
    fail "could not fetch the Sparkle package"
  fi
fi
{ [ -x "$sparkle_bin/sign_update" ] && [ -x "$sparkle_bin/generate_keys" ]; } \
  || fail "Sparkle's sign_update and generate_keys not found in $sparkle_bin"
update_key=$("$sparkle_bin/generate_keys" -p 2>/dev/null) && [ -n "$update_key" ] \
  || fail "no Sparkle signing key in the login Keychain; create it once with: $sparkle_bin/generate_keys"
# The local config is read last, as Xcode does, so a value there wins. In an xcconfig // starts a comment, so a key
# with // in it is written /$()/ there.
configured_key=$(cat Config/Signing.xcconfig "$local_config" 2>/dev/null \
  | sed -nE 's/^[[:space:]]*BOOSTGAUGE_UPDATE_PUBLIC_KEY[[:space:]]*=[[:space:]]*([^[:space:]]*)[[:space:]]*$/\1/p' \
  | sed 's|/[$]()/|//|g' | tail -n 1)
[ "$configured_key" = "$update_key" ] \
  || fail "set BOOSTGAUGE_UPDATE_PUBLIC_KEY in Config/Signing.xcconfig to the Keychain's Sparkle public key, any // written /\$()/: $update_key"
[ -f "$local_config" ] || fail "$local_config is missing; create it with DEVELOPMENT_TEAM and BOOSTGAUGE_BUNDLE_PREFIX (see README)"
team=$(sed -nE 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*([A-Z0-9]{10})[[:space:]]*$/\1/p' "$local_config" | tail -n 1)
[ -n "$team" ] || fail "no 10-character DEVELOPMENT_TEAM in $local_config"
identity=$(security find-identity -v -p codesigning \
  | sed -nE 's/^[[:space:]]*[0-9]+\) [0-9A-F]{40} "(Developer ID Application: .* \('"$team"'\))"$/\1/p' | head -n 1)
[ -n "$identity" ] || fail "no 'Developer ID Application' identity for team $team in the keychain; create one in Xcode > Settings > Accounts > Manage Certificates"
xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1 \
  || fail "notary keychain profile '$profile' not found or not working; run: xcrun notarytool store-credentials $profile"
[ -z "$(git status --porcelain)" ] || fail "git tree is dirty; commit or stash first so the release matches a commit"
if [ $publish -eq 1 ]; then
  command -v gh >/dev/null || fail "gh not found (brew install gh)"
  gh auth status >/dev/null 2>&1 || fail "gh is not logged in; run: gh auth login"
  git symbolic-ref -q HEAD >/dev/null || fail "HEAD is detached; check out the branch to release from"
  if gh release view "v$version" >/dev/null 2>&1; then fail "release v$version already exists on GitHub"; fi
fi

commit=$(git rev-parse HEAD)
build_number=$(git rev-list --count HEAD)
out="$root/build/release"
derived="$out/DerivedData"
app="$derived/Build/Products/Release/BoostGauge.app"
zip="$out/BoostGauge-$version.zip"   # scratch upload for the app notarisation
dmg="$out/BoostGauge-$version.dmg"

hdiutil detach -force -quiet "$out/mnt" >/dev/null 2>&1 || true   # leftover from an interrupted run
rm -rf "$out"
mkdir -p "$out"

# --- Build. Command-line settings override project.yml for every target, including the embedded
# helper and framework. Base entitlements are off because notarisation rejects get-task-allow.
echo "Building Boost Gauge $version ($build_number)..."
xcodegen generate --quiet
xcodebuild build \
  -scheme BoostGauge \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$derived" \
  -clonedSourcePackagesDirPath "$packages" \
  -quiet \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$identity" \
  DEVELOPMENT_TEAM="$team" \
  OTHER_CODE_SIGN_FLAGS=--timestamp \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  ENABLE_HARDENED_RUNTIME=YES \
  MARKETING_VERSION="$version" \
  CURRENT_PROJECT_VERSION="$build_number"
[ -d "$app" ] || fail "build finished but $app is missing"

# --- Sparkle's package ships its helpers ad hoc signed, and a build (unlike an Xcode archive export) leaves them
# that way. Notarisation needs Developer ID on every executable, so sign them inside out as Sparkle's docs do, which
# also drops their ad hoc entitlements, then the framework and the app again so each seal covers the new signatures.
sparkle_helpers=(Versions/B/XPCServices/Installer.xpc Versions/B/XPCServices/Downloader.xpc
                 Versions/B/Autoupdate Versions/B/Updater.app)
resign() {
  local said
  said=$(codesign --force --timestamp --options runtime --sign "$identity" "$@" 2>&1) \
    || { echo "$said" >&2; fail "could not sign ${*: -1}"; }
}
for helper in "${sparkle_helpers[@]}"; do resign "$app/Contents/Frameworks/Sparkle.framework/$helper"; done
resign "$app/Contents/Frameworks/Sparkle.framework"
resign --preserve-metadata=entitlements "$app"

# --- Verify the signature before spending time on notarisation.
shown=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
[ "$shown" = "$version" ] || fail "built app says version $shown, expected $version"
plist_key=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$app/Contents/Info.plist" 2>/dev/null || true)
[ "$plist_key" = "$update_key" ] || fail "built app's SUPublicEDKey '$plist_key' is not the Keychain's Sparkle key"
feed=$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$app/Contents/Info.plist" 2>/dev/null || true)
releases=${feed%/latest/download/appcast.xml}
[ "$releases" != "$feed" ] || fail "SUFeedURL '$feed' should end in /latest/download/appcast.xml"
if ! verify=$(codesign --verify --deep --strict --verbose=2 "$app" 2>&1); then
  echo "$verify" >&2
  fail "codesign --verify --deep --strict failed"
fi
echo "$verify" | sed 's/^/  /'

check_signed() {
  local info
  info=$(codesign -dvv "$1" 2>&1) || fail "codesign could not read $1"
  grep -q '^Authority=Developer ID Application: ' <<<"$info" || fail "$1 is not signed with Developer ID Application"
  grep -qx "TeamIdentifier=$team" <<<"$info" || fail "$1 is not signed by team $team"
  grep -q '^Timestamp=' <<<"$info" || fail "$1 has no secure timestamp"
  grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\(.*runtime' <<<"$info" || fail "$1 is missing the hardened runtime"
  local ents
  ents=$(codesign -d --entitlements - --xml "$1" 2>/dev/null || true)
  if grep -q 'get-task-allow' <<<"$ents"; then
    fail "$1 has the get-task-allow entitlement, which notarisation rejects"
  fi
  echo "  signed ok: ${1#"$derived/Build/Products/Release/"}"
}
check_signed "$app"
check_signed "$app/Contents/MacOS/BoostGaugeHelper"
check_signed "$app/Contents/Frameworks/BoostGaugeKit.framework"
check_signed "$app/Contents/Frameworks/Sparkle.framework"
for helper in "${sparkle_helpers[@]}"; do check_signed "$app/Contents/Frameworks/Sparkle.framework/$helper"; done

# --- Notarise and staple. The app is notarised and stapled on its own first so it still passes
# Gatekeeper offline after being dragged out of the DMG; the DMG then gets its own submission.
notarise() {
  local file=$1 json="$out/notary-${1##*.}.json" st id state
  set +e
  xcrun notarytool submit "$file" --keychain-profile "$profile" --wait --timeout 30m --output-format json > "$json"
  st=$?
  set -e
  read -r id state < <(/usr/bin/python3 -c '
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    d = {}
print(d.get("id", "-"), d.get("status", "unknown"))
' "$json")
  if [ "$state" != "Accepted" ]; then
    echo "Notarisation ended as '$state' (notarytool exit $st, submission $id)." >&2
    cat "$json" >&2
    if [ "$id" != "-" ]; then xcrun notarytool log "$id" --keychain-profile "$profile" >&2 || true; fi
    fail "notarisation failed"
  fi
  echo "  notarised ${file##*/}: submission $id (check later with: xcrun notarytool info $id --keychain-profile $profile)"
}
# The ticket can take a minute or two to reach Apple's CDN after Accepted, so retry before failing.
staple() {
  local i=0
  until xcrun stapler staple "$1" >/dev/null 2>&1 || [ $i -ge 8 ]; do sleep 15; i=$((i + 1)); done
  xcrun stapler staple "$1"
  xcrun stapler validate "$1"
}

ditto -c -k --keepParent "$app" "$zip"
echo "Submitting the app to the notary service (can take several minutes)..."
notarise "$zip"
staple "$app"
rm -f "$zip"

# --- Build the DMG: the app plus an Applications shortcut. No Finder layout script, so no
# automation permission prompts.
echo "Building the DMG..."
stage="$out/dmg-stage"
mkdir -p "$stage"
ditto "$app" "$stage/BoostGauge.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "Boost Gauge" -srcfolder "$stage" -fs HFS+ -format UDZO -ov -quiet "$dmg"
rm -rf "$stage"
codesign --force --timestamp --sign "$identity" "$dmg"
echo "Submitting the DMG to the notary service..."
notarise "$dmg"
staple "$dmg"

# Check what ships: assess the DMG itself, then the app copy inside it.
assessment=$(spctl -a -vv -t open --context context:primary-signature "$dmg" 2>&1) || { echo "$assessment" >&2; fail "spctl rejected the DMG"; }
echo "$assessment" | sed 's/^/  /'
grep -q 'source=Notarized Developer ID' <<<"$assessment" || fail "spctl accepted the DMG but not as Notarized Developer ID"
mnt="$out/mnt"
mkdir -p "$mnt"
detach() { hdiutil detach -quiet "$mnt" 2>/dev/null || hdiutil detach -force -quiet "$mnt" 2>/dev/null || true; }
trap detach EXIT
hdiutil attach -nobrowse -readonly -quiet -mountpoint "$mnt" "$dmg" || fail "could not mount the DMG"
[ -L "$mnt/Applications" ] && [ "$(readlink "$mnt/Applications")" = "/Applications" ] || { detach; fail "DMG has no Applications link"; }
xcrun stapler validate "$mnt/BoostGauge.app" || { detach; fail "app inside the DMG is not stapled"; }
assessment=$(spctl -a -vv -t exec "$mnt/BoostGauge.app" 2>&1) || { echo "$assessment" >&2; detach; fail "spctl rejected the app in the DMG"; }
detach
trap - EXIT
echo "$assessment" | sed 's/^/  /'
grep -q 'source=Notarized Developer ID' <<<"$assessment" || fail "spctl accepted the app but not as Notarized Developer ID"
rmdir "$mnt"

# --- Sign the DMG for Sparkle and write the appcast. The DMG isn't changed by this, so its notarisation stands.
echo "Signing the DMG for Sparkle..."
# sign_update reports its errors (a denied Keychain prompt, say) on stdout.
signature=$("$sparkle_bin/sign_update" -p "$dmg" 2>&1) && [ -n "$signature" ] \
  || { echo "$signature" >&2; fail "sign_update could not sign the DMG"; }
said=$("$sparkle_bin/sign_update" --verify "$dmg" "$signature" 2>&1) \
  || { echo "$said" >&2; fail "the DMG's Sparkle signature does not verify"; }
min_system=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app/Contents/Info.plist")
/usr/bin/python3 scripts/appcast.py --version "$version" --build "$build_number" --min-system "$min_system" \
  --url "$releases/download/v$version/BoostGauge-$version.dmg" --notes-url "$releases/tag/v$version" \
  --length "$(stat -f %z "$dmg")" --signature "$signature" > "$out/appcast.xml"
xmllint --noout "$out/appcast.xml" || fail "appcast.xml is not well-formed"
echo "  wrote build/release/appcast.xml"

# --- Hand over, or publish when asked to with --publish.
sha=$(shasum -a 256 "$dmg" | awk '{print $1}')
notes="Needs macOS 27 on Apple Silicon. Open the DMG and drag Boost Gauge to Applications. The first time you switch Energy Mode, allow the Boost Gauge helper once in System Settings > General > Login Items. SHA-256: $sha"
echo
echo "Built $dmg"
echo "Appcast $out/appcast.xml"
echo "SHA-256: $sha"
echo
if [ $publish -eq 1 ]; then
  echo "Publishing v$version..."
  git push origin HEAD
  gh release create "v$version" "$dmg" "$out/appcast.xml" --target "$commit" --title "Boost Gauge $version" --notes "$notes"
  git fetch -q --tags origin
  exit 0
fi
echo "To publish, rerun with --publish, or push $commit and run:"
# Plain single quotes are safe: version is digits and dots, and the notes contain no single quote.
echo "gh release create v$version build/release/BoostGauge-$version.dmg build/release/appcast.xml --target $commit --title 'Boost Gauge $version' --notes '$notes'"
