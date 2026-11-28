#!/usr/bin/env bash
set -euo pipefail

MODE="smoke"
APP_PATH="build/Red Eye.app"
REBUILD="false"
JSON_OUT=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for --mode" >&2
                exit 1
            fi
            MODE="$2"
            shift 2
            ;;
        --app)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for --app" >&2
                exit 1
            fi
            APP_PATH="$2"
            shift 2
            ;;
        --rebuild)
            REBUILD="true"
            shift
            ;;
        --json-out)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for --json-out" >&2
                exit 1
            fi
            JSON_OUT="$2"
            shift 2
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

case "$MODE" in
    smoke)
        LAUNCH_RUNS=3
        IDLE_DURATION=3
        ;;
    full)
        LAUNCH_RUNS=30
        IDLE_DURATION=60
        ;;
    *)
        echo "Invalid --mode: $MODE (expected smoke or full)" >&2
        exit 1
        ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

ACTIVE_PID=""

terminate_pid() {
    local pid="$1"
    if [[ -z "$pid" ]]; then
        return 0
    fi
    if kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid" 2>/dev/null || true
        local waited=0
        while kill -0 "$pid" 2>/dev/null && [[ $waited -lt 20 ]]; do
            sleep 0.1
            waited=$((waited + 1))
        done
        if kill -0 "$pid" 2>/dev/null; then
            kill -KILL "$pid" 2>/dev/null || true
        fi
        wait "$pid" 2>/dev/null || true
    fi
}

cleanup() {
    if [[ -n "$ACTIVE_PID" ]]; then
        terminate_pid "$ACTIVE_PID"
        ACTIVE_PID=""
    fi
}

trap cleanup EXIT INT TERM

if [[ ! -d "$APP_PATH" || "$REBUILD" == "true" ]]; then
    "$REPO_ROOT/scripts/build-app.sh" --configuration release >&2
fi

EXEC_PATH="$APP_PATH/Contents/MacOS/RedEye"
if [[ ! -x "$EXEC_PATH" ]]; then
    echo "Executable not found or not executable at $EXEC_PATH" >&2
    exit 1
fi

BUNDLE_BYTES="$(find "$APP_PATH" -type f -exec stat -f %z {} + | awk '{sum += $1} END {print sum + 0}')"

LAUNCH_SAMPLES_JSON="$(python3 - "$EXEC_PATH" "$LAUNCH_RUNS" <<'PYEOF'
import ctypes
import ctypes.util
import json
import subprocess
import sys
import time

exec_path = sys.argv[1]
runs = int(sys.argv[2])

class RUsageInfoV4(ctypes.Structure):
    _fields_ = [
        ("ri_uuid", ctypes.c_uint8 * 16),
        ("ri_user_time", ctypes.c_uint64),
        ("ri_system_time", ctypes.c_uint64),
        ("ri_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_interrupt_wkups", ctypes.c_uint64),
        ("ri_pageins", ctypes.c_uint64),
        ("ri_wired_size", ctypes.c_uint64),
        ("ri_resident_size", ctypes.c_uint64),
        ("ri_phys_footprint", ctypes.c_uint64),
        ("ri_reserved", ctypes.c_uint64 * 27),
    ]

libsystem = ctypes.CDLL(ctypes.util.find_library("System") or "/usr/lib/libSystem.B.dylib")
libsystem.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.POINTER(RUsageInfoV4)]
libsystem.proc_pid_rusage.restype = ctypes.c_int

samples = []
for _ in range(runs):
    t0 = time.monotonic_ns()
    proc = subprocess.Popen(
        [exec_path],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        info = RUsageInfoV4()
        deadline = t0 + 10_000_000_000
        while time.monotonic_ns() < deadline:
            if proc.poll() is not None:
                raise RuntimeError(f"RedEye exited prematurely with code {proc.returncode}")
            rc = libsystem.proc_pid_rusage(proc.pid, 4, ctypes.byref(info))
            if rc == 0 and info.ri_phys_footprint > 0:
                break
            time.sleep(0.002)
        t1 = time.monotonic_ns()
        samples.append(round((t1 - t0) / 1_000_000.0, 2))
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=3.0)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()

print(json.dumps(samples))
PYEOF
)"

"$EXEC_PATH" >/dev/null 2>&1 &
ACTIVE_PID=$!
sleep 0.5

RUSAGE_JSON="$(python3 "$SCRIPT_DIR/measure-rusage.py" --pid "$ACTIVE_PID" --duration "$IDLE_DURATION" --interval 0.5)"

terminate_pid "$ACTIVE_PID"
ACTIVE_PID=""

REPORT_JSON="$(python3 - "$MODE" "$APP_PATH" "$BUNDLE_BYTES" "$LAUNCH_RUNS" "$LAUNCH_SAMPLES_JSON" "$IDLE_DURATION" "$RUSAGE_JSON" <<'PYEOF'
import json
import math
import sys

mode = sys.argv[1]
app_path = sys.argv[2]
bundle_bytes = int(sys.argv[3])
launch_runs = int(sys.argv[4])
launch_samples = json.loads(sys.argv[5])
idle_duration = int(sys.argv[6])
rusage = json.loads(sys.argv[7])

def percentile(values, p):
    if not values:
        return 0.0
    s = sorted(values)
    if len(s) == 1:
        return float(s[0])
    rank = (p / 100.0) * (len(s) - 1)
    lo = int(math.floor(rank))
    hi = int(math.ceil(rank))
    w = rank - lo
    return float(s[lo] + w * (s[hi] - s[lo]))

launch_p50 = round(percentile(launch_samples, 50.0), 2)
launch_p95 = round(percentile(launch_samples, 95.0), 2)
bundle_mib = round(bundle_bytes / (1024 * 1024), 2)

idle_footprint_bytes = int(rusage["phys_footprint_bytes"])
idle_footprint_mib = float(rusage["phys_footprint_mib"])
idle_avg_cpu = float(rusage["avg_cpu_percent"])
idle_samples = int(rusage["samples"])
child_count = int(rusage["child_count"])

budgets_passed = (
    bundle_bytes <= 8 * 1024 * 1024
    and launch_p95 <= 300.0
    and idle_footprint_mib <= 40.0
    and idle_avg_cpu <= 0.5
    and child_count == 0
)

report = {
    "mode": mode,
    "app_path": app_path,
    "bundle_bytes": bundle_bytes,
    "bundle_mib": bundle_mib,
    "launch_runs": launch_runs,
    "launch_samples_ms": launch_samples,
    "launch_p50_ms": launch_p50,
    "launch_p95_ms": launch_p95,
    "idle_duration_seconds": idle_duration,
    "idle_samples": idle_samples,
    "idle_phys_footprint_bytes": idle_footprint_bytes,
    "idle_phys_footprint_mib": idle_footprint_mib,
    "idle_avg_cpu_percent": idle_avg_cpu,
    "child_count": child_count,
    "budgets_passed": budgets_passed,
}

print(json.dumps(report, indent=2))
PYEOF
)"

if [[ -n "$JSON_OUT" ]]; then
    mkdir -p "$(dirname "$JSON_OUT")"
    printf '%s\n' "$REPORT_JSON" > "$JSON_OUT"
fi

printf '%s\n' "$REPORT_JSON"
