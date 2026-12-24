#!/usr/bin/env bash
# Tests for bin/release-lib.sh (the feed writers). Run by bin/check.sh.
# Prints "release-lib: N passed" and exits 0, or names each failure and exits 1.
# Meant to run through bin/check.sh, which colours and summarises it.
set -uo pipefail
cd "$(dirname "$0")/.."
source bin/release-lib.sh || { echo "release-lib: cannot load bin/release-lib.sh"; exit 1; }

PASSED=0; FAILED=0
pass() { PASSED=$((PASSED + 1)); }
fail_test() { FAILED=$((FAILED + 1)); echo "FAIL: $*"; }
check() { local name=$1; shift; if "$@"; then pass; else fail_test "$name"; fi; }
contains() { [[ "$1" == *"$2"* ]]; }

URL=https://sampleimages.com/download/SampleImages-1.0.0.dmg
XML=$(appcast_xml 1.0.0 412 "$URL" 5242880 'SIG==' 14.0 'Mon, 14 Dec 2026 12:00:00 +0000' 'Fixes & <tweaks>')

check "appcast is well-formed XML" bash -c 'xmllint --noout - <<<"$1"' _ "$XML"
check "appcast has the build as sparkle:version" contains "$XML" '<sparkle:version>412</sparkle:version>'
check "appcast has the short version" contains "$XML" '<sparkle:shortVersionString>1.0.0</sparkle:shortVersionString>'
check "appcast has the minimum system version" contains "$XML" '<sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>'
check "appcast enclosure carries the signature, length and url" contains "$XML" "url=\"$URL\" length=\"5242880\" type=\"application/octet-stream\" sparkle:edSignature=\"SIG==\""
check "appcast is titled SampleImages" contains "$XML" '<title>SampleImages</title>'
check "appcast item is titled SampleImages <version>" contains "$XML" '<title>SampleImages 1.0.0</title>'
check "appcast links to the download page on sampleimages.com" contains "$XML" '<link>https://sampleimages.com/download</link>'
check "the dmg is named SampleImages-<version>.dmg" [ "$(dmg_name 1.0.4)" = SampleImages-1.0.4.dmg ]
check "appcast escapes the notes" contains "$XML" '<p>Fixes &amp; &lt;tweaks&gt;</p>'

check "manifest has exactly the five fields, typed" bash -c '
    source bin/release-lib.sh
    manifest_json 1.0.0 412 "$1" 14.0 1797300000 | python3 -c "
import json, sys
m = json.load(sys.stdin)
assert m == {\"version\": \"1.0.0\", \"build\": 412, \"url\": sys.argv[1], \"minimumSystemVersion\": \"14.0\", \"publishedAt\": 1797300000}, m
" "$1"' _ "$URL"

check "a higher build is newer" build_gt 413 412
check "the same build is not newer" bash -c 'source bin/release-lib.sh; ! build_gt 412 412'
check "a lower build is not newer" bash -c 'source bin/release-lib.sh; ! build_gt 9 412'

check "404 means no release yet" [ "$(live_state 404 'text/html; charset=iso-8859-1')" = none ]
check "200 JSON means a live release" [ "$(live_state 200 application/json)" = live ]
check "200 HTML (a proxy page) is an error, not a first release" [ "$(live_state 200 text/html)" = error ]
check "a 5xx is an error, not a first release" [ "$(live_state 503 application/json)" = error ]
check "a timeout (code 000) is an error" [ "$(live_state 000 '')" = error ]

SIGNED='sparkle:edSignature="Ab+c/9==" length="1819504"'
check "sign_update output gives the signature and length" [ "$(parse_sign_update "$SIGNED")" = "Ab+c/9== 1819504" ]
check "unreadable sign_update output gives nothing" [ -z "$(parse_sign_update 'error: no key')" ]

# Release settings: the server, key and notary profile live in credentials/release.env, never in the repo.
SETTINGS_DIR=$(mktemp -d)
trap 'rm -rf "$SETTINGS_DIR"' EXIT
check "missing release settings stop the release" bash -c '
    source bin/release-lib.sh
    unset RELEASE_HOST RELEASE_DEST RELEASE_KEY NOTARY_PROFILE
    ! out=$(load_release_settings "$1/absent.env" 2>&1) && [[ "$out" == *"release settings missing"* ]]' _ "$SETTINGS_DIR"
check "a partial file names what is missing" bash -c '
    source bin/release-lib.sh
    unset RELEASE_HOST RELEASE_DEST RELEASE_KEY NOTARY_PROFILE
    printf "RELEASE_HOST=deploy@host.test\n" >"$1/partial.env"
    ! out=$(load_release_settings "$1/partial.env" 2>&1) && [[ "$out" == *RELEASE_DEST* && "$out" == *NOTARY_PROFILE* ]]' _ "$SETTINGS_DIR"
check "a complete file loads every setting" bash -c '
    source bin/release-lib.sh
    unset RELEASE_HOST RELEASE_DEST RELEASE_KEY NOTARY_PROFILE
    printf "RELEASE_HOST=deploy@host.test\nRELEASE_DEST=/srv/app/download\nRELEASE_KEY=/tmp/key\nNOTARY_PROFILE=profile\n" >"$1/full.env"
    load_release_settings "$1/full.env" && [ "$RELEASE_HOST" = deploy@host.test ] && [ "$RELEASE_DEST" = /srv/app/download ] \
        && [ "$RELEASE_KEY" = /tmp/key ] && [ "$NOTARY_PROFILE" = profile ]' _ "$SETTINGS_DIR"
check "the environment wins over the file" bash -c '
    source bin/release-lib.sh
    export RELEASE_HOST=other@host.test RELEASE_DEST=/d RELEASE_KEY=/k NOTARY_PROFILE=p
    load_release_settings "$1/absent.env" && [ "$RELEASE_HOST" = other@host.test ]' _ "$SETTINGS_DIR"

# The public repo step (../bin/public-hook.sh): updates sampleimages-<client> after a release, and a
# failure warns without failing the release.
HOOK_DIR=$(mktemp -d); trap 'rm -rf "$SETTINGS_DIR" "$HOOK_DIR"' EXIT
printf '#!/usr/bin/env bash\necho "$@" >"%s/args"; exit 0\n' "$HOOK_DIR" >"$HOOK_DIR/ok.sh"
printf '#!/usr/bin/env bash\necho "error: scan gate stopped mac"; exit 1\n' >"$HOOK_DIR/fails.sh"
chmod +x "$HOOK_DIR/ok.sh" "$HOOK_DIR/fails.sh"
check "the public hook pushes the client's export" bash -c '
    source ../bin/public-hook.sh || exit 1
    out=$(PUBLIC_EXPORT_SCRIPT="$1/ok.sh" public_repo_update mac) && [ "$(cat "$1/args")" = "mac --push" ] \
        && [[ "$out" == *"sampleimages-mac updated"* ]]' _ "$HOOK_DIR"
check "a failed export is reported with its error, not hidden" bash -c '
    source ../bin/public-hook.sh || exit 1
    ! out=$(PUBLIC_EXPORT_SCRIPT="$1/fails.sh" public_repo_update mac) && [[ "$out" == *"not updated: scan gate stopped mac"* ]]' _ "$HOOK_DIR"
check "release.sh updates the public repo after tagging" bash -c '
    tag=$(grep -n "^STAGE=tag" bin/release.sh | cut -d: -f1); hook=$(grep -n "public_repo_update mac" bin/release.sh | cut -d: -f1)
    [ -n "$tag" ] && [ -n "$hook" ] && [ "$hook" -gt "$tag" ]'
check "publish-windows.sh updates the public repo after its probes" bash -c '
    probes=$(grep -n "live probes failed" ../web/bin/publish-windows.sh | cut -d: -f1); hook=$(grep -n "public_repo_update windows" ../web/bin/publish-windows.sh | cut -d: -f1)
    [ -n "$probes" ] && [ -n "$hook" ] && [ "$hook" -gt "$probes" ]'

if [[ $FAILED -eq 0 ]]; then echo "release-lib: $PASSED passed"; exit 0; fi
echo "release-lib: $FAILED failed, $PASSED passed"; exit 1
