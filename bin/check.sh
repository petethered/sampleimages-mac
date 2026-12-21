#!/usr/bin/env bash
# Builds the package, runs the release helper tests (bin/test-release.sh) and the unit tests. Usage: bin/check.sh [--filter <regex>]
set -uo pipefail
cd "$(dirname "$0")/.."
source bin/lib.sh
LOG_DIR=.build/check-logs; mkdir -p "$LOG_DIR"

banner "SampleImages check"
FILTER=()
[[ "${1:-}" == "--filter" && -n "${2:-}" ]] && FILTER=(--filter "$2") && step "filter: $2"

step "swift build (debug)"
if swift build >"$LOG_DIR/build.log" 2>&1; then
    WARNINGS=$(grep -c 'warning:' "$LOG_DIR/build.log" || true)
    ok "build ok"; note "build: ok"
    [[ "$WARNINGS" -gt 0 ]] && warn "$WARNINGS compiler warning(s), see $LOG_DIR/build.log"
else
    grep -E 'error:' "$LOG_DIR/build.log" | head -20
    fail "build failed, see $LOG_DIR/build.log"; summary FAIL; exit 1
fi

step "privacy check: log calls must not make user-derived text public"
# Error descriptions carry paths, file names and URLs; window titles, OCR text, URLs and tokens are user data.
# Log an error with LogText.describe(error). Mark a reviewed false positive with  // privacy-check: allow
PRIVACY=$(grep -rniE '(localizedDescription|describing: error|title|ocr|url|token|path)[^,]*, privacy: \.public' Sources \
    | grep -v 'privacy-check: allow' || true)
if [[ -n "$PRIVACY" ]]; then
    echo "$PRIVACY"
    fail "$(echo "$PRIVACY" | wc -l | tr -d ' ') log call(s) make user-derived text public"; summary FAIL; exit 1
fi
ok "no log call makes user data public"; note "privacy check: ok"

step "core imports: CaptureCore uses no UI framework"
# Its AppKit and Carbon adapters live in CapturePlatform (bin/test-core-imports.sh tests the rule itself).
if ! CORE_LINE=$(bin/test-core-imports.sh 2>&1); then
    echo "$CORE_LINE"; fail "core-imports tests failed"; summary FAIL; exit 1
fi
UI_IMPORTS=$(core_ui_imports Sources/CaptureCore; core_ui_imports Tests/CaptureCoreTests)
if [[ -n "$UI_IMPORTS" ]]; then
    echo "$UI_IMPORTS"
    fail "$(echo "$UI_IMPORTS" | wc -l | tr -d ' ') CaptureCore or CaptureCoreTests file(s) import AppKit, Carbon, SwiftUI or Cocoa: move that code to CapturePlatform"
    summary FAIL; exit 1
fi
ok "CaptureCore and its tests import no AppKit, Carbon, SwiftUI or Cocoa ($CORE_LINE)"; note "core imports: ok ($CORE_LINE)"

step "release helpers (bin/test-release.sh)"
if RELEASE_LINE=$(bin/test-release.sh 2>&1); then
    ok "$RELEASE_LINE"; note "$RELEASE_LINE"
else
    echo "$RELEASE_LINE"
    fail "release helper tests failed"; summary FAIL; exit 1
fi

step "swift test ${FILTER[*]+${FILTER[*]}}"
swift test ${FILTER[@]+"${FILTER[@]}"} >"$LOG_DIR/test.log" 2>&1
STATUS=$?
grep -E '✘|error:' "$LOG_DIR/test.log" | head -30
RESULT_LINE=$(grep -E 'Test run with' "$LOG_DIR/test.log" | tail -1 | sed 's/^[^T]*//')
if [[ $STATUS -eq 0 ]]; then
    ok "${RESULT_LINE:-tests passed}"; note "tests: ${RESULT_LINE:-passed}"
    summary OK
else
    fail "${RESULT_LINE:-tests failed}, see $LOG_DIR/test.log"
    summary FAIL; exit 1
fi
