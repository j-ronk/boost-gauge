#!/bin/bash
# Usage: Tests/Scripts/release-tests.sh
# The appcast generator against a fixture, and release.sh's Sparkle key checks against stub tools. Nothing here
# reads the Keychain or the network: each stub generate_keys only prints what the test gives it.
set -euo pipefail
cd "$(dirname "$0")/../.."
here=Tests/Scripts
passed=0 failed=0
pass() { passed=$((passed + 1)); }
flunk() { failed=$((failed + 1)); echo "  FAILED $*"; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# --- appcast.py
args=(--version 1.2.0 --build 321 --min-system 26.0 --length 4815162 --signature 'c2lnbmF0dXJlK2Zvci90ZXN0cw=='
      --url https://github.com/example/boost-gauge/releases/download/v1.2.0/BoostGauge-1.2.0.dmg
      --notes-url https://github.com/example/boost-gauge/releases/tag/v1.2.0 --date 1797379200)
/usr/bin/python3 scripts/appcast.py "${args[@]}" > "$work/appcast.xml"
if diff -u "$here/appcast-expected.xml" "$work/appcast.xml"; then pass; else flunk "appcast differs from fixture"; fi
if xmllint --noout "$work/appcast.xml" 2>/dev/null; then pass; else flunk "appcast is not well-formed"; fi

# Characters XML reserves are escaped, in text and in attributes.
/usr/bin/python3 scripts/appcast.py --version 1.0 --build 1 --min-system 26.0 --length 1 --signature 'a"b' \
  --url 'https://example.com/x?a=1&b=2' --notes-url 'https://example.com/<n>' --date 0 > "$work/escaped.xml"
if xmllint --noout "$work/escaped.xml" 2>/dev/null \
  && grep -q 'url="https://example.com/x?a=1&amp;b=2"' "$work/escaped.xml" \
  && grep -q '&lt;n&gt;' "$work/escaped.xml"; then pass; else flunk "appcast escaping"; fi

if /usr/bin/python3 scripts/appcast.py --version 1.0 --build 1 --min-system 26.0 --length 0 --signature x \
     --url u --notes-url n >/dev/null 2>&1; then flunk "appcast accepted a zero length"; else pass; fi

# --- release.sh early Sparkle checks. Each must stop with exactly one line on stderr and nothing slow.
# $1: what the stub generate_keys -p prints (empty = no key, exits 1). $2: expected text in the line.
stub() {
  local dir="$work/bin-$1"
  mkdir -p "$dir"
  printf '#!/bin/bash\nexit 0\n' > "$dir/sign_update"
  if [ "$1" = none ]; then
    printf '#!/bin/bash\necho "ERROR! Failed to find keys in the keychain." >&2\nexit 1\n' > "$dir/generate_keys"
  else
    printf '#!/bin/bash\n[ "$1" = -p ] && echo %q\n' "$1" > "$dir/generate_keys"
  fi
  chmod +x "$dir/sign_update" "$dir/generate_keys"
  echo "$dir"
}

expect_one_line_failure() {
  local name=$1 bin=$2 want=$3 status=0 err
  err=$(BOOSTGAUGE_SPARKLE_BIN="$bin" scripts/release.sh 9.9.9 2>&1 >/dev/null) || status=$?
  if [ $status -ne 1 ]; then flunk "$name: exit $status, expected 1 ($err)"; return; fi
  if [ "$(printf '%s\n' "$err" | wc -l | tr -d ' ')" != 1 ]; then flunk "$name: more than one line: $err"; return; fi
  if ! grep -qF -- "$want" <<<"$err"; then flunk "$name: '$err' lacks '$want'"; return; fi
  pass
}

expect_one_line_failure "missing key" "$(stub none)" "no Sparkle signing key in the login Keychain; create it once with: "
# A Keychain key that isn't the one the build is configured with.
expect_one_line_failure "key mismatch" "$(stub 'not-the-configured-key')" "BOOSTGAUGE_UPDATE_PUBLIC_KEY"
mkdir -p "$work/empty"
expect_one_line_failure "missing tools" "$work/empty" "sign_update and generate_keys not found"

# Both ways of publishing upload the appcast with the DMG; without it the app's feed URL is a 404.
if grep -q '^  gh release create "v$version" "$dmg" "$out/appcast.xml" ' scripts/release.sh \
  && grep -q '^echo "gh release create v$version build/release/BoostGauge-$version.dmg build/release/appcast.xml ' scripts/release.sh
then pass; else flunk "a gh release create line does not upload appcast.xml"; fi

echo "release script tests: $passed passed, $failed failed"
[ $failed -eq 0 ]
