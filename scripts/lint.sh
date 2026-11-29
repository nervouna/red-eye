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

echo "==> Checking Swift 6.1.2 bound-method guard in UI/ and Sources/RedEye/"
if ! bound_method_output="$(python3 - <<'PYEOF'
import pathlib
import re
import sys

def strip_comments_and_strings(src: str) -> str:
    out = []
    i = 0
    n = len(src)
    while i < n:
        c = src[i]
        if c == '/' and i + 1 < n and src[i + 1] == '/':
            while i < n and src[i] != '\n':
                out.append(' ')
                i += 1
        elif c == '/' and i + 1 < n and src[i + 1] == '*':
            depth = 1
            out.extend('  ')
            i += 2
            while i < n and depth > 0:
                if src[i] == '/' and i + 1 < n and src[i + 1] == '*':
                    depth += 1
                    out.extend('  ')
                    i += 2
                elif src[i] == '*' and i + 1 < n and src[i + 1] == '/':
                    depth -= 1
                    out.extend('  ')
                    i += 2
                else:
                    out.append('\n' if src[i] == '\n' else ' ')
                    i += 1
        elif src[i:i+3] == '"""':
            out.extend('   ')
            i += 3
            while i < n:
                if src[i] == '\\' and i + 1 < n:
                    out.append(' ')
                    out.append('\n' if src[i + 1] == '\n' else ' ')
                    i += 2
                elif src[i:i+3] == '"""':
                    out.extend('   ')
                    i += 3
                    break
                else:
                    out.append('\n' if src[i] == '\n' else ' ')
                    i += 1
        elif c == '"':
            out.append(' ')
            i += 1
            while i < n:
                if src[i] == '\\' and i + 1 < n:
                    out.append(' ')
                    out.append('\n' if src[i + 1] == '\n' else ' ')
                    i += 2
                elif src[i] == '"':
                    out.append(' ')
                    i += 1
                    break
                else:
                    out.append('\n' if src[i] == '\n' else ' ')
                    i += 1
        else:
            out.append(c)
            i += 1
    return ''.join(out)

def split_top_level_args(arg_str: str):
    args = []
    start = 0
    paren = brace = bracket = 0
    for idx, ch in enumerate(arg_str):
        if ch == '(':
            paren += 1
        elif ch == ')':
            paren -= 1
        elif ch == '{':
            brace += 1
        elif ch == '}':
            brace -= 1
        elif ch == '[':
            bracket += 1
        elif ch == ']':
            bracket -= 1
        elif ch == ',' and paren == 0 and brace == 0 and bracket == 0:
            args.append((start, arg_str[start:idx]))
            start = idx + 1
    args.append((start, arg_str[start:]))
    return args

CHAIN_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)+$')
CALL_RE = re.compile(r'\b(Binding|Button)\s*\(')

violations = []
for root in ("Sources/RedEyeKit/UI", "Sources/RedEye"):
    for path in sorted(pathlib.Path(root).rglob("*.swift")):
        raw = path.read_text(encoding="utf-8")
        cleaned = strip_comments_and_strings(raw)
        for m in CALL_RE.finditer(cleaned):
            kind = m.group(1)
            open_idx = m.end() - 1
            depth = 0
            i = open_idx
            while i < len(cleaned):
                if cleaned[i] == '(':
                    depth += 1
                elif cleaned[i] == ')':
                    depth -= 1
                    if depth == 0:
                        break
                i += 1
            if depth != 0:
                continue
            inner = cleaned[open_idx + 1:i]
            allowed_labels = ("get", "set") if kind == "Binding" else ("action",)
            for rel_offset, arg in split_top_level_args(inner):
                label_match = re.match(r'^\s*([A-Za-z_][A-Za-z0-9_]*)\s*:(.*)$', arg, re.DOTALL)
                if not label_match:
                    continue
                label = label_match.group(1)
                if label not in allowed_labels:
                    continue
                expr = label_match.group(2).strip()
                if CHAIN_RE.match(expr):
                    abs_pos = open_idx + 1 + rel_offset + label_match.start(2)
                    line = cleaned[:abs_pos].count('\n') + 1
                    violations.append(f"{path}:{line}: {kind}({label}: {expr}) must use an explicit closure {{ ... }}")

if violations:
    print("\n".join(violations))
    sys.exit(1)
PYEOF
)"; then
    fail_with_output "Bound method reference passed to Binding/Button instead of explicit closure { ... }" "$bound_method_output"
fi

echo "==> Checking test environment-leak guard in Tests/"
if ! env_leak_output="$(python3 - <<'PYEOF'
import pathlib
import re
import sys

def mask_comments(src: str) -> str:
    out = []
    i = 0
    n = len(src)
    while i < n:
        c = src[i]
        if c == '/' and i + 1 < n and src[i + 1] == '/':
            while i < n and src[i] != '\n':
                out.append(' ')
                i += 1
        elif c == '/' and i + 1 < n and src[i + 1] == '*':
            depth = 1
            out.extend('  ')
            i += 2
            while i < n and depth > 0:
                if src[i] == '/' and i + 1 < n and src[i + 1] == '*':
                    depth += 1
                    out.extend('  ')
                    i += 2
                elif src[i] == '*' and i + 1 < n and src[i + 1] == '/':
                    depth -= 1
                    out.extend('  ')
                    i += 2
                else:
                    out.append('\n' if src[i] == '\n' else ' ')
                    i += 1
        elif src[i:i+3] == '"""':
            out.extend('"""')
            i += 3
            while i < n:
                if src[i] == '\\' and i + 1 < n:
                    out.append(src[i])
                    out.append(src[i + 1])
                    i += 2
                elif src[i:i+3] == '"""':
                    out.extend('"""')
                    i += 3
                    break
                else:
                    out.append(src[i])
                    i += 1
        elif c == '"':
            out.append('"')
            i += 1
            while i < n:
                if src[i] == '\\' and i + 1 < n:
                    out.append(src[i])
                    out.append(src[i + 1])
                    i += 2
                elif src[i] == '"':
                    out.append('"')
                    i += 1
                    break
                else:
                    out.append(src[i])
                    i += 1
        else:
            out.append(c)
            i += 1
    return ''.join(out)

def find_call_end(src: str, open_paren_idx: int) -> int:
    depth = 0
    i = open_paren_idx
    n = len(src)
    while i < n:
        c = src[i]
        if src[i:i+3] == '"""':
            i += 3
            while i < n:
                if src[i] == '\\' and i + 1 < n:
                    i += 2
                elif src[i:i+3] == '"""':
                    i += 3
                    break
                else:
                    i += 1
            continue
        elif c == '"':
            i += 1
            while i < n:
                if src[i] == '\\' and i + 1 < n:
                    i += 2
                elif src[i] == '"':
                    i += 1
                    break
                else:
                    i += 1
            continue
        elif c == '(':
            depth += 1
        elif c == ')':
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1

def string_ranges(src: str):
    ranges = []
    i = 0
    n = len(src)
    while i < n:
        if src[i:i+3] == '"""':
            start = i
            i += 3
            while i < n:
                if src[i] == '\\' and i + 1 < n:
                    i += 2
                elif src[i:i+3] == '"""':
                    i += 3
                    break
                else:
                    i += 1
            ranges.append((start, i))
        elif src[i] == '"':
            start = i
            i += 1
            while i < n:
                if src[i] == '\\' and i + 1 < n:
                    i += 2
                elif src[i] == '"':
                    i += 1
                    break
                else:
                    i += 1
            ranges.append((start, i))
        else:
            i += 1
    return ranges

def in_ranges(pos: int, ranges) -> bool:
    for s, e in ranges:
        if s <= pos < e:
            return True
    return False

CALL_RE = re.compile(r'(?<![A-Za-z0-9_])(#expect|#require|Issue\.record|print)\s*\(')
ENV_RE = re.compile(r'ProcessInfo\.processInfo\.environment(?![A-Za-z0-9_])')

violations = []
for path in sorted(pathlib.Path("Tests").rglob("*.swift")):
    raw = path.read_text(encoding="utf-8")
    masked = mask_comments(raw)
    str_spans = string_ranges(masked)
    for m in CALL_RE.finditer(masked):
        if in_ranges(m.start(), str_spans):
            continue
        fn_name = m.group(1)
        open_idx = m.end() - 1
        close_idx = find_call_end(masked, open_idx)
        if close_idx == -1:
            continue
        args_slice = masked[open_idx + 1:close_idx]
        for em in ENV_RE.finditer(args_slice):
            abs_pos = open_idx + 1 + em.start()
            line = masked[:abs_pos].count('\n') + 1
            if fn_name in ("print", "Issue.record"):
                violations.append(f"{path}:{line}: ProcessInfo.processInfo.environment is forbidden inside {fn_name}(")
            else:
                if in_ranges(abs_pos, str_spans):
                    violations.append(f"{path}:{line}: ProcessInfo.processInfo.environment interpolation is forbidden inside {fn_name}(")
                else:
                    after = args_slice[em.end():].lstrip()
                    if not after.startswith('['):
                        violations.append(f"{path}:{line}: Whole ProcessInfo.processInfo.environment dictionary is forbidden inside {fn_name}(")

if violations:
    print("\n".join(violations))
    sys.exit(1)
PYEOF
)"; then
    fail_with_output "Test environment-leak guard failed in Tests/" "$env_leak_output"
fi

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
