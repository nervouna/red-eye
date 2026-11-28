#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

echo "==> Running release reducer streaming microbenchmark and behavioral gates"
OUTPUT="$(swift test -c release --filter StreamingBenchmarkTests 2>&1)"
echo "$OUTPUT"

BENCH_LINE="$(echo "$OUTPUT" | grep "REDUCER_STREAMING_MICROBENCHMARK" || true)"
if [[ -n "$BENCH_LINE" ]]; then
    echo "==> Summary (reducer-only, not GUI event-to-paint): $BENCH_LINE"
fi

LEFTOVER_PIDS="$(pgrep -f "pi --mode rpc" || true)"
if [[ -n "$LEFTOVER_PIDS" ]]; then
    echo "ERROR: Leftover pi --mode rpc processes detected: $LEFTOVER_PIDS" >&2
    exit 1
fi

echo "==> Confirmed zero leftover pi --mode rpc processes."
