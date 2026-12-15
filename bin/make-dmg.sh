#!/usr/bin/env bash
# Makes the designed dmg: a 660×400 window with the background from Resources/dmg-background.tiff,
# SampleImages.app on the left, an Applications link on the right, and the app icon as the volume icon.
# Finder lays the window out (AppleScript), so macOS may ask once to let this terminal control Finder.
#   bin/make-dmg.sh <path/to/SampleImages.app> <out.dmg>
# Unsigned output: bin/release.sh signs and notarizes it.
set -uo pipefail
cd "$(dirname "$0")/.."
source bin/lib.sh

APP=${1:?usage: bin/make-dmg.sh <SampleImages.app> <out.dmg>}; OUTDMG=${2:?usage: bin/make-dmg.sh <SampleImages.app> <out.dmg>}
VOL=SampleImages
WORK=$(mktemp -d); RW=$WORK/rw.dmg; MNT=/Volumes/$VOL
cleanup() { [[ -d "$MNT" ]] && hdiutil detach "$MNT" -quiet -force 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT
die() { fail "$1"; summary FAIL; exit 1; }

banner "SampleImages dmg"
[[ -d "$APP" ]] || die "no app at $APP"
[[ -e "$MNT" ]] && die "$MNT is already mounted: eject it first (Finder lays out the window by volume name)"

step "making a writable image"
hdiutil create -volname "$VOL" -fs HFS+ -size 40m -type UDIF -layout SPUD -ov "$RW" >/dev/null || die "hdiutil create failed"
hdiutil attach "$RW" -readwrite -noverify -noautoopen -mountpoint "$MNT" >/dev/null || die "couldn't mount the writable image"
ditto "$APP" "$MNT/SampleImages.app" || die "copying the app failed"
ln -s /Applications "$MNT/Applications"
mkdir "$MNT/.background" && cp Resources/dmg-background.tiff "$MNT/.background/background.tiff"
cp Resources/AppIcon.icns "$MNT/.VolumeIcon.icns" && SetFile -a C "$MNT"
ok "contents copied"

step "laying out the window in Finder"
# bounds include the 28-point title bar; the icon spots match Resources/art/dmg-background.svg.
if ! osascript >"$WORK/osa.log" 2>&1 <<OSA
tell application "Finder"
    tell disk "$VOL"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set bounds of container window to {200, 120, 860, 548}
        set opts to icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 128
        set text size of opts to 13
        set background picture of opts to file ".background:background.tiff"
        set position of item "SampleImages.app" of container window to {165, 182}
        set position of item "Applications" of container window to {495, 182}
        update without registering applications
        delay 1
        close
    end tell
end tell
OSA
then cat "$WORK/osa.log"; die "Finder couldn't lay out the window (allow this terminal to control Finder in System Settings → Privacy & Security → Automation)"; fi
ok "window laid out"
chmod -Rf go-w "$MNT" 2>/dev/null; sync
hdiutil detach "$MNT" -quiet || die "couldn't eject the writable image"

step "compressing"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -ov -o "$OUTDMG" >/dev/null || die "hdiutil convert failed"
ok "$OUTDMG ($(du -h "$OUTDMG" | cut -f1 | tr -d ' '))"; note "dmg: $OUTDMG"
summary OK
