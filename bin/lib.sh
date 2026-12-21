# Shared output helpers for mac/bin scripts. Source it; don't run it.
# cyan = progress, green = success, yellow = warning, red = error.
CYAN=$'\033[36m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RED=$'\033[31m'; BOLD=$'\033[1m'; RESET=$'\033[0m'
SUMMARY=()
STARTED=$(date +%s)

banner() {
    if command -v figlet >/dev/null 2>&1; then printf '%s' "$CYAN"; figlet -w 120 "$1"; printf '%s' "$RESET"
    else printf '%s==== %s ====%s\n' "$CYAN$BOLD" "$1" "$RESET"; fi
}
step()  { printf '%s▸ %s%s\n' "$CYAN" "$*" "$RESET"; }
ok()    { printf '%s✓ %s%s\n' "$GREEN" "$*" "$RESET"; }
warn()  { printf '%s⚠ %s%s\n' "$YELLOW" "$*" "$RESET"; SUMMARY+=("warning: $*"); }
fail()  { printf '%s✗ %s%s\n' "$RED" "$*" "$RESET"; SUMMARY+=("error: $*"); }
note()  { SUMMARY+=("$*"); }

# Prints the plain block the user pastes back to Claude.
summary() {
    local status=$1
    printf '\n===== SUMMARY (paste back to Claude) =====\n'
    printf 'result: %s\n' "$status"
    printf 'took: %ss\n' "$(( $(date +%s) - STARTED ))"
    # bash 3.2 (macOS) treats an empty array as unbound under set -u.
    [[ ${#SUMMARY[@]} -gt 0 ]] && printf '%s\n' "${SUMMARY[@]}"
    return 0
}

# Files under $1 that import a UI framework (AppKit, Carbon, SwiftUI, Cocoa), one per line.
# CaptureCore must have none: its AppKit adapters live in CapturePlatform.
core_ui_imports() {
    grep -rlE '^[[:space:]]*(@preconcurrency[[:space:]]+)?import[[:space:]]+(AppKit|Carbon|SwiftUI|Cocoa)([^[:alnum:]_]|$)' "$1" || true
}
