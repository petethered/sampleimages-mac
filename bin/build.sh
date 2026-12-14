#!/usr/bin/env bash
# Builds Capture.app (release, arm64) and signs it with the MEEZER Developer ID.
# Usage: bin/build.sh [--install]   --install replaces /Applications/Capture.app and opens it.
#
# Every build is signed with the same identity, dev builds included: macOS ties the
# Keychain token and the Screen Recording / Automation permissions to the signature,
# so an ad-hoc build would lose them on every rebuild.
set -uo pipefail
cd "$(dirname "$0")/.."
source bin/lib.sh

IDENTITY="Developer ID Application: MEEZER LLC (9D9QLD669R)"
VERSION="0.1.0"
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 0)
APP=build/Capture.app
INSTALL=0; [[ "${1:-}" == "--install" ]] && INSTALL=1

banner "Capture build"
step "version $VERSION ($BUILD), identity: $IDENTITY"
note "version: $VERSION ($BUILD)"

step "swift build -c release --arch arm64"
mkdir -p build
if ! swift build -c release --arch arm64 >build/build.log 2>&1; then
    grep -E 'error:' build/build.log | head -20
    fail "release build failed, see build/build.log"; summary FAIL; exit 1
fi
BIN=$(swift build -c release --arch arm64 --show-bin-path)/Capture
ok "compiled $(du -h "$BIN" | cut -f1 | tr -d ' ') binary"

step "assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Capture"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist >"$APP/Contents/Info.plist"
ok "bundle assembled"

step "signing (hardened runtime, timestamp)"
if ! codesign --force --options runtime --timestamp \
        --entitlements Resources/Capture.entitlements --sign "$IDENTITY" "$APP" 2>build/sign.log; then
    cat build/sign.log; fail "codesign failed"; summary FAIL; exit 1
fi
if codesign --verify --deep --strict "$APP" 2>>build/sign.log; then
    ok "signature verified"; note "signature: verified ($IDENTITY)"
else
    cat build/sign.log; fail "signature did not verify"; summary FAIL; exit 1
fi
GATE=$(spctl -a -vv "$APP" 2>&1 | grep -E 'source=' | sed 's/^[[:space:]]*//')
step "Gatekeeper: ${GATE:-no source line}"
note "gatekeeper: ${GATE:-unknown} (notarization is Plan 4)"

if [[ $INSTALL -eq 1 ]]; then
    step "installing to /Applications"
    if pgrep -xq Capture; then
        osascript -e 'quit app id "com.meezer.capturesampleimages"' >/dev/null 2>&1
        for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -xq Capture || break; sleep 0.5; done
        pgrep -xq Capture && warn "Capture still running after quit request"
    fi
    rm -rf /Applications/Capture.app && cp -R "$APP" /Applications/Capture.app
    open /Applications/Capture.app
    ok "installed and launched /Applications/Capture.app"; note "installed: /Applications/Capture.app"
fi
summary OK
