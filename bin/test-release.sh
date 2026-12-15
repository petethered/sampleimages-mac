#!/usr/bin/env bash
# Tests for bin/release-lib.sh (the feed writers). Run by bin/check.sh.
# Prints "release-lib: N passed" and exits 0, or names each failure and exits 1.
set -uo pipefail
cd "$(dirname "$0")/.."
source bin/release-lib.sh || { echo "release-lib: cannot load bin/release-lib.sh"; exit 1; }

PASSED=0; FAILED=0
pass() { PASSED=$((PASSED + 1)); }
failt() { FAILED=$((FAILED + 1)); echo "FAIL: $*"; }
check() { local name=$1; shift; if "$@"; then pass; else failt "$name"; fi; }
contains() { [[ "$1" == *"$2"* ]]; }

URL=https://capture.sampleimages.com/download/Capture-1.0.0.dmg
XML=$(appcast_xml 1.0.0 412 "$URL" 5242880 'SIG==' 14.0 'Mon, 14 Dec 2026 12:00:00 +0000' 'Fixes & <tweaks>')

check "appcast is well-formed XML" bash -c 'xmllint --noout - <<<"$1"' _ "$XML"
check "appcast has the build as sparkle:version" contains "$XML" '<sparkle:version>412</sparkle:version>'
check "appcast has the short version" contains "$XML" '<sparkle:shortVersionString>1.0.0</sparkle:shortVersionString>'
check "appcast has the minimum system version" contains "$XML" '<sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>'
check "appcast enclosure carries the signature, length and url" contains "$XML" "url=\"$URL\" length=\"5242880\" type=\"application/octet-stream\" sparkle:edSignature=\"SIG==\""
check "appcast escapes the notes" contains "$XML" '<p>Fixes &amp; &lt;tweaks&gt;</p>'

check "manifest has exactly the five fields, typed" bash -c '
    source bin/release-lib.sh
    manifest_json 1.0.0 412 "$1" 14.0 1797300000 | python3 -c "
import json, sys
m = json.load(sys.stdin)
assert m == {\"version\": \"1.0.0\", \"build\": 412, \"url\": sys.argv[1], \"minimumSystemVersion\": \"14.0\", \"publishedAt\": 1797300000}, m
" "$1"' _ "$URL"

check "a higher build is newer" version_gt 413 412
check "the same build is not newer" bash -c 'source bin/release-lib.sh; ! version_gt 412 412'
check "a lower build is not newer" bash -c 'source bin/release-lib.sh; ! version_gt 9 412'

if [[ $FAILED -eq 0 ]]; then echo "release-lib: $PASSED passed"; exit 0; fi
echo "release-lib: $FAILED failed, $PASSED passed"; exit 1
