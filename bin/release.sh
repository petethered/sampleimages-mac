#!/usr/bin/env bash
# Releases the Mac app: builds, notarizes and staples the app, wraps it in a dmg, notarizes and
# staples that, signs it for Sparkle, writes the update feed and latest.json, uploads them to
# sampleimages.com/download/ (the folder capture.sampleimages.com/download/ also serves, where
# installed copies up to 1.0.3 read the feed), probes the live files and tags the release.
#
#   bin/release.sh --notes "What changed" [--no-upload]
#
# The server (RELEASE_HOST, RELEASE_DEST), its ssh key (RELEASE_KEY) and the notarytool keychain
# profile (NOTARY_PROFILE) come from ../credentials/release.env (gitignored) or the environment.
# Releases come from a clean, pushed main only: the build number is the commit count on main,
# and Sparkle ignores a release whose build number isn't higher than the installed one.
set -uo pipefail
cd "$(dirname "$0")/.."
source bin/lib.sh
source bin/release-lib.sh
# The public repo step (private repo only: the exported repo has no ../bin).
[[ -f ../bin/public-hook.sh ]] && source ../bin/public-hook.sh

load_release_settings ../credentials/release.env || { fail "release settings missing: see the comment at the top of bin/release.sh"; summary FAIL; exit 1; }
IDENTITY="Developer ID Application: MEEZER LLC (9D9QLD669R)"
SPARKLE_ACCOUNT=com.meezer.capturesampleimages   # the key's Keychain account; the bundle id by convention
SITE=https://sampleimages.com
LEGACY_SITE=https://capture.sampleimages.com   # installed 1.0.3 and older read the feed here
KEY=$RELEASE_KEY
HOST=$RELEASE_HOST
DEST=$RELEASE_DEST
SPARKLE_BIN=.build/artifacts/sparkle/Sparkle/bin
MIN_OS=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Resources/Info.plist)
OUT=release

NOTES=""; UPLOAD=1
while [[ $# -gt 0 ]]; do
    case $1 in
        --notes) NOTES=${2:-}; shift 2 ;;
        --no-upload) UPLOAD=0; shift ;;
        *) echo "usage: bin/release.sh --notes \"text\" [--no-upload]"; exit 2 ;;
    esac
done

stop() { fail "$1"; note "stage: $STAGE"; summary FAIL; exit 1; }
STAGE=preflight

banner "SampleImages release"

# --- 1. Preflight -------------------------------------------------------------------
step "preflight"
[[ -n "$NOTES" ]] || stop "--notes is required (shown in the update window)"
BRANCH=$(git rev-parse --abbrev-ref HEAD)
[[ "$BRANCH" == main ]] || stop "on branch $BRANCH: release from main only"
DIRTY=$(git status --porcelain --untracked-files=no)
[[ -z "$DIRTY" ]] || { echo "$DIRTY" | sed 's/^/  /'; stop "uncommitted changes: commit or stash them first"; }
git fetch -q origin main || stop "git fetch origin main failed"
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || stop "HEAD isn't origin/main: push (or pull) first"
ok "clean, pushed main at $(git rev-parse --short HEAD)"

VERSION=$(tr -d '[:space:]' < VERSION)
BUILD=$(git rev-list --count HEAD)
DMG_NAME=$(dmg_name "$VERSION")
DMG_URL=$SITE/download/$DMG_NAME
note "version: $VERSION ($BUILD)"

if xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then ok "notary profile $NOTARY_PROFILE works"
else stop "notary profile $NOTARY_PROFILE doesn't work: xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <Apple ID> --team-id <team ID>"; fi

[[ -x $SPARKLE_BIN/sign_update ]] || swift package resolve >/dev/null 2>&1
KEY_TEST_FILE=$(mktemp); echo key-test >"$KEY_TEST_FILE"
if "$SPARKLE_BIN/sign_update" --account "$SPARKLE_ACCOUNT" -p "$KEY_TEST_FILE" >/dev/null 2>&1; then ok "Sparkle signing key found (Keychain account $SPARKLE_ACCOUNT)"
else rm -f "$KEY_TEST_FILE"; stop "no Sparkle key in the Keychain: restore it with  $SPARKLE_BIN/generate_keys --account $SPARKLE_ACCOUNT -f ../credentials/sparkle-private-key.txt"; fi
rm -f "$KEY_TEST_FILE"

[[ -e /Volumes/SampleImages ]] && stop "a volume named SampleImages is mounted: eject it (the dmg's window is laid out by volume name)"
# A dmg name is never reused: browsers and Cloudflare keep dmgs for a year, so new bytes under an
# old name would fail Sparkle's signature check for everyone who got the cached copy.
# ssh's own failures exit 255: stop now rather than after notarizing, when the upload would fail.
ssh -i "$KEY" -o BatchMode=yes "$HOST" "test -e $DEST/$DMG_NAME" 2>/dev/null
case $? in
    0) stop "$DMG_NAME is already on the server: bump mac/VERSION, commit, push and release again" ;;
    1) ok "$DMG_NAME isn't on the server yet" ;;
    *) stop "can't reach the server over ssh (check RELEASE_HOST and RELEASE_KEY in credentials/release.env)" ;;
esac
LIVE=$(curl -s -m 15 -H 'Cache-Control: no-cache' -w '\n%{http_code} %{content_type}' "$SITE/download/latest.json")
LIVE_STATUS=$(tail -1 <<<"$LIVE"); LIVE_BODY=$(sed '$d' <<<"$LIVE")
case $(live_state "${LIVE_STATUS%% *}" "${LIVE_STATUS#* }") in
    none) ok "no live release yet"; note "replaces: nothing (first release)" ;;
    live)
        read -r LIVE_VERSION LIVE_BUILD < <(python3 -c 'import json,sys; m=json.loads(sys.argv[1]); print(m["version"], m["build"])' "$LIVE_BODY" 2>/dev/null)
        build_gt "$BUILD" "${LIVE_BUILD:-x}" || stop "build $BUILD isn't higher than the live build ${LIVE_BUILD:-?} (${LIVE_VERSION:-?})"
        [[ "$VERSION" != "$LIVE_VERSION" ]] || stop "version $VERSION is already live: bump mac/VERSION, commit and push"
        ok "live release is $LIVE_VERSION ($LIVE_BUILD); this one is newer"; note "replaces: $LIVE_VERSION ($LIVE_BUILD)" ;;
    *) stop "couldn't read the live latest.json (got: $LIVE_STATUS): not guessing whether this is a first release" ;;
esac

# --- 2. Build -------------------------------------------------------------------------
STAGE=build
step "bin/build.sh"
BUILD_OUT=$(bin/build.sh 2>&1)
grep -q '^result: OK' <<<"$BUILD_OUT" || { sed -n '/SUMMARY/,$p' <<<"$BUILD_OUT"; stop "build failed"; }
BUILT=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' build/SampleImages.app/Contents/Info.plist)
[[ "$BUILT" == "$BUILD" ]] || stop "the app was built as build $BUILT, expected $BUILD"
ok "built and signed build/SampleImages.app"
rm -rf "$OUT"; mkdir -p "$OUT"

# notarize <file> <label>: submits, waits, stops with Apple's log unless Accepted.
notarize() {
    local file=$1 label=$2 json id status
    step "notarizing $label (usually about a minute; Apple can take up to 10)"
    json=$(xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json 2>"$OUT/notary-$label.err" | grep '^{' | tail -1)
    id=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("id",""))' "$json" 2>/dev/null)
    status=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("status",""))' "$json" 2>/dev/null)
    note "notarization $label: ${status:-no answer} (${id:-no id})"
    if [[ "$status" != Accepted ]]; then
        cat "$OUT/notary-$label.err" 2>/dev/null | tail -5
        if [[ -n "$id" ]]; then
            xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" "$OUT/notary-$label.log" >/dev/null 2>&1
            python3 -c 'import json,sys
for i in (json.load(open(sys.argv[1])).get("issues") or [])[:10]: print("  ", i.get("path"), "-", i.get("message"))' "$OUT/notary-$label.log" 2>/dev/null
        fi
        stop "notarization of $label: ${status:-failed} (log: mac/$OUT/notary-$label.log)"
    fi
    ok "$label accepted ($id)"
}

# --- 3. Notarize and staple the app --------------------------------------------------------
STAGE=notarize-app
ditto -c -k --keepParent build/SampleImages.app "$OUT/SampleImages.zip"
notarize "$OUT/SampleImages.zip" app
xcrun stapler staple build/SampleImages.app >/dev/null 2>&1 && xcrun stapler validate build/SampleImages.app >/dev/null 2>&1 \
    || stop "stapling the app failed"
ok "app stapled"
rm -f "$OUT/SampleImages.zip"

# --- 4. Dmg ---------------------------------------------------------------------------------------
STAGE=dmg
step "making $DMG_NAME (bin/make-dmg.sh: the designed window)"
DMG_OUT=$(bin/make-dmg.sh build/SampleImages.app "$OUT/$DMG_NAME" 2>&1)
grep -q '^result: OK' <<<"$DMG_OUT" || { sed -n '/SUMMARY/,$p' <<<"$DMG_OUT"; stop "making the dmg failed"; }
codesign --sign "$IDENTITY" --timestamp "$OUT/$DMG_NAME" 2>"$OUT/sign.err" || { cat "$OUT/sign.err"; stop "signing the dmg failed"; }
ok "$DMG_NAME made and signed ($(du -h "$OUT/$DMG_NAME" | cut -f1 | tr -d ' '))"

# --- 5. Notarize and staple the dmg --------------------------------------------------------------
STAGE=notarize-dmg
notarize "$OUT/$DMG_NAME" dmg
xcrun stapler staple "$OUT/$DMG_NAME" >/dev/null 2>&1 && xcrun stapler validate "$OUT/$DMG_NAME" >/dev/null 2>&1 \
    || stop "stapling the dmg failed"
ok "dmg stapled"

# --- 6. Gatekeeper, as a downloader would see it -------------------------------------------------------
STAGE=gatekeeper
step "Gatekeeper checks"
gk() { spctl -a -vv "$@" 2>&1 | grep -o 'source=.*' | head -1; }
APP_GK=$(gk build/SampleImages.app); DMG_GK=$(gk -t install "$OUT/$DMG_NAME")
QDIR=$(mktemp -d); cp "$OUT/$DMG_NAME" "$QDIR/q.dmg"
xattr -w com.apple.quarantine "0081;$(printf %x "$(date +%s)");Safari;" "$QDIR/q.dmg"
hdiutil attach -readonly -nobrowse -mountpoint "$QDIR/mnt" "$QDIR/q.dmg" >/dev/null 2>&1 || stop "couldn't mount the quarantined dmg"
Q_GK=$(gk "$QDIR/mnt/SampleImages.app")
hdiutil detach "$QDIR/mnt" >/dev/null 2>&1; rm -rf "$QDIR"
for pair in "app:$APP_GK" "dmg:$DMG_GK" "downloaded app:$Q_GK"; do
    what=${pair%%:*}; result=${pair#*:}
    note "gatekeeper $what: ${result:-rejected}"
    [[ "$result" == "source=Notarized Developer ID" ]] || stop "Gatekeeper on the $what: ${result:-rejected}"
    ok "$what: $result"
done

# --- 7. Feed -------------------------------------------------------------------------------------------
STAGE=feed
step "signing for Sparkle and writing the feed"
SIGNED=$("$SPARKLE_BIN/sign_update" --account "$SPARKLE_ACCOUNT" "$OUT/$DMG_NAME") || stop "sign_update failed"
read -r ED_SIG LENGTH <<<"$(parse_sign_update "$SIGNED")"
[[ -n "${ED_SIG:-}" && -n "${LENGTH:-}" ]] || stop "couldn't read sign_update's output"
[[ "$LENGTH" == "$(stat -f%z "$OUT/$DMG_NAME")" ]] || stop "signed length $LENGTH doesn't match the file"
NOW=$(date +%s)
appcast_xml "$VERSION" "$BUILD" "$DMG_URL" "$LENGTH" "$ED_SIG" "$MIN_OS" "$(LC_ALL=C date -u -r "$NOW" '+%a, %d %b %Y %H:%M:%S +0000')" "$NOTES" >"$OUT/appcast.xml"
manifest_json "$VERSION" "$BUILD" "$DMG_URL" "$MIN_OS" "$NOW" >"$OUT/latest.json"
xmllint --noout "$OUT/appcast.xml" || stop "appcast.xml isn't valid XML"
python3 -m json.tool "$OUT/latest.json" >/dev/null || stop "latest.json isn't valid JSON"
ok "appcast.xml and latest.json written (length $LENGTH)"
note "dmg: $DMG_NAME, $LENGTH bytes"

if [[ $UPLOAD -eq 0 ]]; then
    ok "stopping before upload (--no-upload): files are in mac/$OUT/"
    summary "OK (not uploaded)"; exit 0
fi

# --- 8. Upload: the dmg first, the feed only once the dmg is live ---------------------------------------
STAGE=upload
SSH="ssh -i $KEY -o BatchMode=yes"
step "uploading $DMG_NAME"
$SSH "$HOST" "mkdir -p $DEST" || stop "couldn't make $DEST on the server"
rsync -az -e "$SSH" "$OUT/$DMG_NAME" "$HOST:$DEST/" || stop "rsync of the dmg failed"
GOT=$(curl -s -m 600 -o /dev/null -w '%{http_code} %{size_download}' "$DMG_URL")
[[ "$GOT" == "200 $LENGTH" ]] || stop "the live dmg answered '$GOT', expected '200 $LENGTH': feed not published"
ok "dmg live at $DMG_URL"; note "uploaded: $DMG_NAME"
step "publishing latest.json, then appcast.xml"
# latest.json first: the next release's preflight reads it, so it must never lag the feed.
rsync -az -e "$SSH" "$OUT/latest.json" "$HOST:$DEST/" || stop "rsync of latest.json failed"
rsync -az -e "$SSH" "$OUT/appcast.xml" "$HOST:$DEST/" || stop "rsync of appcast.xml failed (latest.json is already live: rerun just this upload by hand)"
ok "feed uploaded"; note "uploaded: appcast.xml, latest.json"

# --- 9. Probe ---------------------------------------------------------------------------------------
STAGE=probe
step "probing the live files"
PROBE_FAILED=0
probe() { if [[ $2 == 0 ]]; then ok "$1"; note "$1: ok"; else fail "$1"; PROBE_FAILED=1; fi; }
HDR=$(mktemp); BODY=$(mktemp)
curl -s -m 15 -D "$HDR" -o "$BODY" "$SITE/download/latest.json"
grep -qi '^content-type: application/json' "$HDR" && grep -qi '^cache-control: no-cache' "$HDR" \
    && [[ "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["build"])' "$BODY")" == "$BUILD" ]]
probe "latest.json is JSON, no-cache, build $BUILD" $?
curl -s -m 15 -D "$HDR" -o "$BODY" "$SITE/download/appcast.xml"
grep -qi '^cache-control: no-cache' "$HDR" && grep -q "<sparkle:version>$BUILD</sparkle:version>" "$BODY"
probe "appcast.xml is no-cache, build $BUILD" $?
curl -s -m 15 -o "$BODY" "$LEGACY_SITE/download/appcast.xml"; grep -q "<sparkle:version>$BUILD</sparkle:version>" "$BODY"
probe "the old feed address offers build $BUILD too, for installed copies up to 1.0.3" $?
CODE=$(curl -s -m 15 -o "$BODY" -w '%{http_code}' "$SITE/download"); grep -q '<div id="root">' "$BODY" && [[ $CODE == 200 ]]
probe "/download still loads the web app ($CODE)" $?
rm -f "$HDR" "$BODY"
[[ $PROBE_FAILED -eq 0 ]] || stop "live probes failed (the release is uploaded; check the server)"

# --- 10. Tag ------------------------------------------------------------------------------------------
STAGE=tag
TAG=mac-v$VERSION
git tag "$TAG" && git push -q origin "$TAG" || stop "tagging $TAG failed (the release is live: push the tag by hand with  git push origin $TAG)"
ok "tagged and pushed $TAG"; note "tag: $TAG"

# --- 11. Public repo ----------------------------------------------------------------------------------
# After the tag, so the export carries it (as v<version>). A failure warns: the release stands.
STAGE=public-repo
step "updating the public repo"
if ! type public_repo_update >/dev/null 2>&1; then
    note "public repo: no hook in this checkout (run from the private repo)"
elif PUBLIC_LINE=$(public_repo_update mac); then
    ok "$PUBLIC_LINE"; note "$PUBLIC_LINE"
else
    warn "$PUBLIC_LINE (run  bin/publish-public-repos.sh mac --push  from the repo root once fixed)"
fi

ok "SampleImages $VERSION ($BUILD) is released"
summary OK
