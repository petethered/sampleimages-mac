#!/usr/bin/env bash
# Renders the art in Resources/art/ into the files the build uses:
#   Resources/AppIcon.icns          (from AppIcon.svg, every size macOS asks for)
#   Resources/dmg-background.tiff   (from dmg-background.svg, 1x and 2x in one file)
# Run it after changing either SVG, then commit the outputs. Usage: bin/make-art.sh
set -uo pipefail
cd "$(dirname "$0")/.."
source bin/lib.sh

banner "SampleImages art"
WORK=build/art; rm -rf "$WORK"; mkdir -p "$WORK/AppIcon.iconset"
render() { swift bin/render-svg.swift "$@" 2>&1 || { fail "rendering $2 failed"; summary FAIL; exit 1; }; }

step "rendering the app icon (10 sizes)"
for size in 16 32 128 256 512; do
    render Resources/art/AppIcon.svg "$WORK/AppIcon.iconset/icon_${size}x${size}.png" "$size"
    render Resources/art/AppIcon.svg "$WORK/AppIcon.iconset/icon_${size}x${size}@2x.png" $((size * 2))
    printf '  %s px and %s px\n' "$size" $((size * 2))
done
iconutil -c icns "$WORK/AppIcon.iconset" -o Resources/AppIcon.icns || { fail "iconutil failed"; summary FAIL; exit 1; }
ok "Resources/AppIcon.icns ($(du -h Resources/AppIcon.icns | cut -f1 | tr -d ' '))"; note "icon: Resources/AppIcon.icns"

step "rendering the dmg background (660×400 at 1x and 2x)"
render Resources/art/dmg-background.svg "$WORK/bg.png" 660 400
render Resources/art/dmg-background.svg "$WORK/bg@2x.png" 1320 800
tiffutil -cathidpicheck "$WORK/bg.png" "$WORK/bg@2x.png" -out Resources/dmg-background.tiff >/dev/null 2>&1 \
    || { fail "tiffutil failed"; summary FAIL; exit 1; }
ok "Resources/dmg-background.tiff"; note "dmg background: Resources/dmg-background.tiff"
summary OK
