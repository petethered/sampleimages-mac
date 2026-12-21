#!/usr/bin/env bash
# Builds SampleImages.app (release, arm64) and signs it with the MEEZER Developer ID.
# Usage: bin/build.sh [--install]   --install replaces /Applications/SampleImages.app (and any old Capture.app) and opens it.
#
# Every build is signed with the same identity, dev builds included: macOS ties the
# Keychain token and the Screen Recording / Automation permissions to the signature,
# so an ad-hoc build would lose them on every rebuild.
set -uo pipefail
cd "$(dirname "$0")/.."
source bin/lib.sh

IDENTITY="Developer ID Application: MEEZER LLC (9D9QLD669R)"
VERSION=$(tr -d '[:space:]' < VERSION)
SPARKLE_KEY=$(tr -d '[:space:]' < Resources/sparkle-public-key.txt)
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 0)
APP=build/SampleImages.app
# The executable inside keeps its old name, Capture: nothing outside the bundle sees it.
INSTALL=0; [[ "${1:-}" == "--install" ]] && INSTALL=1

banner "SampleImages build"
step "version $VERSION ($BUILD), identity: $IDENTITY"
note "version: $VERSION ($BUILD)"

step "swift build -c release --arch arm64 --product Capture"
# Only the app product: the test-support target imports CaptureCore @testable, which a release build refuses.
mkdir -p build
if ! swift build -c release --arch arm64 --product Capture >build/build.log 2>&1; then
    grep -E 'error:' build/build.log | head -20
    fail "release build failed, see build/build.log"; summary FAIL; exit 1
fi
BINDIR=$(swift build -c release --arch arm64 --show-bin-path)
BIN=$BINDIR/Capture
ok "compiled $(du -h "$BIN" | cut -f1 | tr -d ' ') binary"

step "assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Capture"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # from Resources/art/AppIcon.svg via bin/make-art.sh
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" -e "s#__SPARKLE_KEY__#$SPARKLE_KEY#" Resources/Info.plist >"$APP/Contents/Info.plist"
# Sparkle: copy the framework (keeping its symlinks), point the binary at Contents/Frameworks,
# and drop the XPC services, which only sandboxed apps need.
ditto "$BINDIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/XPCServices"
otool -l "$APP/Contents/MacOS/Capture" | grep -q '@executable_path/../Frameworks' \
    || install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Capture"
ok "bundle assembled (Sparkle $(defaults read "$PWD/$APP/Contents/Frameworks/Sparkle.framework/Resources/Info.plist" CFBundleShortVersionString 2>/dev/null) embedded)"

step "signing (hardened runtime, timestamp): Sparkle's parts first, inside out"
SPK="$APP/Contents/Frameworks/Sparkle.framework"; : >build/sign.log
for part in "$SPK/Versions/B/Autoupdate" "$SPK/Versions/B/Updater.app" "$SPK"; do
    if ! codesign --force --options runtime --timestamp --sign "$IDENTITY" "$part" 2>>build/sign.log; then
        cat build/sign.log; fail "codesign failed on ${part#$APP/}"; summary FAIL; exit 1
    fi
done
if ! codesign --force --options runtime --timestamp \
        --entitlements Resources/Capture.entitlements --sign "$IDENTITY" "$APP" 2>>build/sign.log; then
    cat build/sign.log; fail "codesign failed"; summary FAIL; exit 1
fi
if codesign --verify --deep --strict "$APP" 2>>build/sign.log; then
    ok "signature verified"; note "signature: verified ($IDENTITY)"
else
    cat build/sign.log; fail "signature did not verify"; summary FAIL; exit 1
fi
GATE=$(spctl -a -vv "$APP" 2>&1 | grep -E 'source=' | sed 's/^[[:space:]]*//')
step "Gatekeeper: ${GATE:-no source line}"
note "gatekeeper: ${GATE:-unknown} (bin/release.sh notarizes)"

if [[ $INSTALL -eq 1 ]]; then
    step "installing to /Applications"
    if pgrep -xq Capture; then
        osascript -e 'quit app id "com.meezer.capturesampleimages"' >/dev/null 2>&1
        for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -xq Capture || break; sleep 0.5; done
        pgrep -xq Capture && warn "Capture still running after quit request"
    fi
    # Builds before 1.0.4 were Capture.app; same bundle ID, so remove it rather than keep two.
    rm -rf /Applications/Capture.app /Applications/SampleImages.app && cp -R "$APP" /Applications/SampleImages.app
    open /Applications/SampleImages.app
    ok "installed and launched /Applications/SampleImages.app"; note "installed: /Applications/SampleImages.app"
fi
summary OK
