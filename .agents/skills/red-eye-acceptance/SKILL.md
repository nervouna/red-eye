---
name: red-eye-acceptance
description: >
  Repeatable acceptance checklist for Red Eye: static lint, signed Release .app
  build, gated real-model E2E test, headless agent-desktop live window walkthrough,
  and Release streaming/baseline measurements with leftover process verification.
---

# Red Eye acceptance

Run these stages in order from the repository root. Stop on any non-zero exit code or leftover background process.

## 1. Static lint and signed Release bundle

```bash
./scripts/lint.sh
./scripts/build-app.sh --configuration release
codesign --verify --deep --strict "build/Red Eye.app"
```

Confirm `./scripts/build-app.sh` reports the bundle within the 8 MiB Release ceiling and `codesign` exits 0.

## 2. Gated real-model E2E test

```bash
REDEYE_REAL_MODEL_TEST=1 swift test --filter realModelGpt6LunaEndToEnd
```

Uses `openai/gpt-6-luna` via the installed Pi CLI, verifies streaming, persistence, reopen without duplicates, and zero leftover `pi --mode rpc` children.

## 3. Headless `agent-desktop` live window walkthrough

Keep all `agent-desktop` commands headless (never pass `--headed`).

```bash
agent-desktop launch "build/Red Eye.app"
pgrep -fl "pi --mode rpc" && exit 1 || true
agent-desktop snapshot -i --app "Red Eye"
```

Verify zero `pi --mode rpc` workers exist on empty launch. From the snapshot refs, locate the composer text field and verify draft input/readback without starting a worker:

```bash
agent-desktop set-value '@<composer_ref>' "Draft check"
agent-desktop get '@<composer_ref>' --property value
agent-desktop screenshot --app "Red Eye" /tmp/red-eye-acceptance.png
agent-desktop close-app "Red Eye"
```

## 4. Release streaming benchmark, baseline, and process check

```bash
./scripts/measure-streaming.sh
./scripts/measure-baseline.sh --mode smoke
# Use --mode full for 30 launches and 60s idle sampling
```

Verify zero leftover processes after all checks finish:

```bash
pgrep -fl "RedEye|pi --mode rpc" && exit 1 || true
```
