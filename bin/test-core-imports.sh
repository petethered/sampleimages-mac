#!/usr/bin/env bash
# Tests core_ui_imports (bin/lib.sh): CaptureCore must not import a UI framework. Run by bin/check.sh.
# Prints "core-imports: N passed" and exits 0, or names each failure and exits 1.
set -uo pipefail
cd "$(dirname "$0")/.."
source bin/lib.sh || { echo "core-imports: cannot load bin/lib.sh"; exit 1; }
type core_ui_imports >/dev/null 2>&1 || { echo "core-imports: core_ui_imports is missing from bin/lib.sh"; exit 1; }
export -f core_ui_imports

PASSED=0; FAILED=0
check() { local name=$1; shift; if "$@"; then PASSED=$((PASSED + 1)); else FAILED=$((FAILED + 1)); echo "FAIL: $name"; fi; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
tree() { rm -rf "$TMP/core"; mkdir -p "$TMP/core/Sub"; printf '%s\n' "$@" >"$TMP/core/Sub/X.swift"; }

tree "import Foundation" "import CoreGraphics" "import UniformTypeIdentifiers"
check "a core with no UI imports passes" bash -c '[ -z "$(core_ui_imports "$1")" ]' _ "$TMP/core"
for fw in AppKit Carbon SwiftUI Cocoa Carbon.HIToolbox; do
    tree "import Foundation" "import $fw"
    check "import $fw is caught" bash -c '[ "$(core_ui_imports "$1")" = "$1/Sub/X.swift" ]' _ "$TMP/core"
done
tree "@preconcurrency import AppKit"
check "@preconcurrency import AppKit is caught" bash -c '[ -n "$(core_ui_imports "$1")" ]' _ "$TMP/core"
tree "// import AppKit is not needed here" "import Foundation"
check "a comment naming AppKit passes" bash -c '[ -z "$(core_ui_imports "$1")" ]' _ "$TMP/core"
tree "import AppKitLike"
check "a module whose name starts with AppKit passes" bash -c '[ -z "$(core_ui_imports "$1")" ]' _ "$TMP/core"

if [[ $FAILED -eq 0 ]]; then echo "core-imports: $PASSED passed"; exit 0; fi
echo "core-imports: $FAILED failed, $PASSED passed"; exit 1
