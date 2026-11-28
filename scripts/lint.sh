#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

FAILURES=0

fail_with_output() {
    local message="$1"
    local output="$2"
    echo "ERROR: $message" >&2
    if [[ -n "$output" ]]; then
        echo "$output" >&2
    fi
    FAILURES=$((FAILURES + 1))
}

check_forbidden_pattern() {
    local description="$1"
    local pattern="$2"
    shift 2
    local paths=("$@")

    local matches
    matches="$(grep -rnE --include='*.swift' "$pattern" "${paths[@]}" || true)"
    if [[ -n "$matches" ]]; then
        fail_with_output "$description" "$matches"
    fi
}

echo "==> Checking zero-warning Swift 6 build (targets)"
swift build -Xswiftc -warnings-as-errors

echo "==> Checking zero-warning Swift 6 build (tests)"
swift build --build-tests -Xswiftc -warnings-as-errors

echo "==> Checking architectural boundaries"
check_forbidden_pattern \
    "WebKit / WKWebView is forbidden in Sources/" \
    '(^|[^[:alnum:]_])(import[[:space:]]+WebKit|WKWebView)([^[:alnum:]_]|$)' \
    "Sources"

check_forbidden_pattern \
    "Direct Process spawning is forbidden in Sources/RedEyeKit/UI/ and Sources/RedEye/" \
    '(^|[^[:alnum:]_])(Process[[:space:]]*\(|Foundation\.Process)' \
    "Sources/RedEyeKit/UI" "Sources/RedEye"

check_forbidden_pattern \
    "NSAppleScript is forbidden in Sources/" \
    '(^|[^[:alnum:]_])NSAppleScript([^[:alnum:]_]|$)' \
    "Sources"

echo "==> Checking code hygiene in Sources/"
check_forbidden_pattern \
    "TODO:, FIXME:, and fatalError( are forbidden in Sources/" \
    'TODO:|FIXME:|(^|[^[:alnum:]_])fatalError[[:space:]]*\(' \
    "Sources"

echo "==> Checking shell scripts (bash -n and executable bit)"
shopt -s nullglob
SH_SCRIPTS=(scripts/*.sh)
for script in "${SH_SCRIPTS[@]}"; do
    if [[ ! -x "$script" ]]; then
        fail_with_output "$script:1: script is not executable (+x required)" ""
    fi
    if ! bash_output="$(bash -n "$script" 2>&1)"; then
        fail_with_output "$script: bash syntax check failed" "$bash_output"
    fi
done

echo "==> Checking Python scripts (py_compile)"
PY_SCRIPTS=(scripts/*.py)
if [[ ${#PY_SCRIPTS[@]} -gt 0 ]]; then
    TMP_PYCACHE="$(mktemp -d)"
    trap 'rm -rf "$TMP_PYCACHE"' EXIT
    for script in "${PY_SCRIPTS[@]}"; do
        if ! py_output="$(PYTHONPYCACHEPREFIX="$TMP_PYCACHE" python3 -m py_compile "$script" 2>&1)"; then
            fail_with_output "$script: python3 py_compile failed" "$py_output"
        fi
    done
fi

if [[ "$FAILURES" -gt 0 ]]; then
    echo "Lint failed with $FAILURES error(s)." >&2
    exit 1
fi

echo "All lint checks passed."
