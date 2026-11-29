# Dormant presentation: repaired same-token completion

PR #86 at `b96d531c61573715a03b3816c208850326f8abe7`, compared with merged #84 (`db65946d6831db1dbc1b1323efff29366460a33f`, retained source-identical signed executable). The earlier [failing candidate and stable-completion diagnostic](../86-f9e3ca9/README.md) are not this head's result. Accepted as the #85 slice of #83, **not a pass for the 40 MiB gate**.

## Actual behavior

In isolated signed macOS windows: pick the synthetic recent project, show Commands (/), open the offline model picker, select the already configured model, and verify the old panel closes without changing the draft. Click Commands (/) again. Both baseline and repair opened a **new native transient window**, with the same 10 accessible command rows and draft `/`. Repeat with Run shell (!): both reopened both options, still `!`. The rejected head reopened zero options in both cases. No physical Return, shell execution or prompt. [Measured observations](starter-reopen.json), [reopened command window](reopened.jpg).

In a separate real-window check, headless option clicks on the background popup's offscreen-qualified rows were refused on **both** builds; native Escape also refused because exact focus could not be confirmed. No foreground activation or alternative physical event injection. [Scoped background results](headless-options.json). Do not claim these as physical keyboard or mouse delivery.

Independent local tests hosted the production completion owner and panel in a never-ordered window. Both the presentation-binding dismissal and Escape-handler routes were sticky, then semantic move/accept after the explicit same-token starter chose the intended option with the UTF-16 suffix preserved. An old presentation's dismissal did not close the new one. The session stayed dormant. As a negative control in a temporary copy, changing **only** the effective trigger back to raw completion-value changes failed both parameter cases at the *second* navigation (exit 1); both passed on the product head.

A [separate native sidebar fixture](CaptureLibrary.swift) hosted the production sidebar in a never-ordered window, populated it with synthetic rows, and used its actual `NSTextField` field editor to change the query. The [rendered frames](sidebar-stages.jpg) showed No conversations yet → populated → No matches → one matching row → all rows. The same native search control survived. This is offscreen native input, not a physical keystroke into the signed app.

Light and Dark signed windows retained the actual reading row through toggling panes, 720/480 pt and regrowth to 1280 pt (14–26), returning to 34–45 only on Jump to Latest. Disclosures, changed diff lines, draft and controls held. Recent folders, offline selection, starter, all Settings tabs and a non-executing Terminal handoff passed. No child on empty launch/passive preview, real preferences unchanged, no Red Eye/Pi RPC left.

## Serial product comparison

Apple M1 Pro, arm64, macOS 27.0.1, Xcode 27.1 / Swift 6.4. Signed Release bundles in sibling directories; fresh isolated HOME, CF preferences, Pi agent and session directories per invocation. One default 1280 × 800 pt @2x window, sidebar visible, Inspector collapsed; first-responder native editor confirmed by real value write/readback at the existing marker. Standard restoration enabled. No concurrent GUI audit, sampler, debugger or build during these full runs. SHA-256 of executables: base `72d3083a16e62295f6e62e6ae4086f2fa27475b4736e21f0b398e24deaa307ab`, repair `d462c700037e4efb54fc32c00236d4b82662077b789c5163b4dbf90c941b7d9c`.

Unmodified `./scripts/measure-baseline.sh --mode full --app "<bundle>" --json-out report.json`; two warm-up smokes ([base](base-smoke.json), [candidate](candidate-smoke.json)). Each reported full percentile is from **30 fresh processes**; each memory/CPU average spans **60 s**. No pooling of percentiles or replacement of a full run with smoke.

| Run | Launch p50 | Launch p95 | Mean physical footprint | Mean CPU | Children |
| --- | ---: | ---: | ---: | ---: | ---: |
| [A1 base](A1.json) | 282.78 ms | 289.58 ms | 43.94 MiB | 0.0520% | 0 |
| [B1 repair](B1.json) | 279.57 ms | 283.81 ms | 43.34 MiB | 0.0477% | 0 |
| [B2 repair](B2.json) | 278.94 ms | 288.33 ms | 43.29 MiB | 0.0553% | 0 |
| [A2 base](A2.json) | 282.95 ms | 293.87 ms | 43.75 MiB | 0.0504% | 0 |

A1/B1 and A2/B2 footprint savings: **0.60 / 0.46 MiB**; launch p95 improved 5.77 / 5.54 ms in those pairs. CPU, child count, signed 6,735,245-byte bundle and startup passed; **all four** `jq -e '.budgets_passed'` checks exited 1 for memory. Repair still exceeded the budget by 3.34 / 3.29 MiB in these runs. These are warm fresh-process results, not post-reboot or Gatekeeper.

## Verification

Independently passed `./scripts/lint.sh`, `swift build`, 70 focused tests, `swift test` (277 reported in 24 suites), `./scripts/build-app.sh --configuration release`, `codesign --verify --deep --strict`, `git diff --check`, and the opt-in `realModelGpt6LunaEndToEnd` with live streaming, persistence, reopen and zero remaining workers. `./scripts/measure-streaming.sh`: 10,000 rows/1,000 deltas, reducer-only p95 0.0003 ms, not UI paint. [macOS 15 arm64 CI](https://github.com/nervouna/red-eye/actions/runs/46317184386/job/141516662569) passed the exact head. No change to the measurement harness, menu ownership or snapshot policy.
