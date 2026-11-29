# Dormant presentation candidate: first review

**Changes requested** on PR #86 at `f9e3ca9a96dd362a57e17bff50f97f08052c0298`. Base: `db65946d6831db1dbc1b1323efff29366460a33f`, using the source-identical measured #84 arm64 Release executable. SHA-256 (executable): base `72d3083a16e62295f6e62e6ae4086f2fa27475b4736e21f0b398e24deaa307ab`; candidate `46684d01de3bddee73d524005a79d1a157cadd007a39916e2aa349acfffb7f6b`. The regression below is in the signed product, not inferred from a state model or unit test.

## Regression: reopening a completion without editing the token

Same fixture and steps with both signed apps, in isolation, via headless accessibility on exact owned windows:

1. Preview a saved session without starting Pi. Create a new conversation, select its recent synthetic project and click **Commands (/)**. The editor shows `/`; the command list and its separate transient window are present.
2. Without editing, open the model picker and select the already configured offline model. Independently verify the model picker and command list have closed. The draft still reads `/`.
3. Click **Commands (/)** again. **Base:** a new transient window, 10 accessible command options. **Candidate:** no transient window, no command options. The draft stays `/` in both.
4. Repeat with **Run shell (!)**. **Base:** both prefix choices reappear. **Candidate:** neither choice nor transient window returns. No shell command was executed, Return was never sent and no Pi started.

[Base screenshot after step 3](base-reopened.jpg), [candidate screenshot at the same point](candidate-not-reopened.jpg), [structured observations](starter-reopen.json). The initial `@` path, slash and shell panels were present on both builds. The OS refused a separate scoped Escape attempt because exact focus could not be confirmed; that is **not** physical-key evidence. The completed reproduction used only model selection and semantic starter actions, with no activation.

The optional controller in `ComposerPopoversView.swift` is created only when the **completion value** changes. Dismissal resets the controller and records the ignored value. Requesting the same starter clears the ignored value but intentionally preserves the draft and caret, so there is no new completion value to trigger creation.

A separate signed **diagnostic** built from the candidate replaced only the completion modifier and its four controller call sites with the last working #84 behavior. The same 10/2 options and new transient windows returned in both cases. It is not a new PR head or a requested acceptance shortcut.

## Product baselines

Apple M1 Pro, arm64, macOS 27.0.1, Xcode 27.1 / Swift 6.4. Strictly signed Release apps in sibling directories. Default 1280 × 800 pt @2x, library shown and Inspector collapsed. Verified an actual focused native editor and text readback at the existing readiness marker. One independent [base smoke](base-smoke.json) and [candidate smoke](candidate-smoke.json) preceded the full runs. Unmodified `./scripts/measure-baseline.sh --mode full --app "<bundle>" --json-out report.json`: 30 warm fresh-process launches and 60 s of physical-footprint/CPU sampling per report, new isolated HOME, CF preferences, Pi agent and sessions per invocation. No concurrent debugger, GUI audit or build. Not a cold boot.

| Run | Launch p50 | Launch p95 | Mean physical footprint | Mean CPU | Children |
| --- | ---: | ---: | ---: | ---: | ---: |
| [A1, #84 base](A1.json) | 281.53 ms | 288.17 ms | 43.59 MiB | 0.0512% | 0 |
| [B1, candidate](B1.json) | 279.19 ms | 287.75 ms | 43.05 MiB | 0.0512% | 0 |
| [B2, candidate](B2.json) | 279.72 ms | 290.34 ms | 47.08 MiB | 0.0527% | 0 |
| [A2, #84 base](A2.json) | 280.76 ms | 288.47 ms | 47.56 MiB | 0.0695% | 0 |

All four full `jq -e '.budgets_passed'` checks exited 1. The two candidate mean footprints were 0.54 / 0.48 MiB lower in their respective pairs; the higher absolute pair occurred on **both** builds. No time series was collected during these full runs, so its cause is not asserted. All launch/CPU/children/bundle gates passed. Candidate bundle 6,735,117 bytes (6.42 MiB). Both 3-second smoke gates passed; neither replaces the formal runs. #83, #75 and M8 remain open.

Separate 24-second traces ([base](trace-base.json), [candidate](trace-candidate.json), [diagnostic](trace-stable.json)) retain the stock restoration step. At +15 / +18 s: base 31.94 / 47.70 MiB; candidate 31.64 / 47.50 MiB; diagnostic 31.86 / 47.61 MiB. All three showed one 15.6 MiB dirty empty large allocation at +24 s. A [separate full run of the diagnostic](stable-completion-control.json) produced 290.95 ms p95 / 43.49 MiB. These controls are not product passes and do not justify removing completion features.

## Other acceptance on this head

- Independently passed `./scripts/lint.sh`, `swift build`, 69 focused tests, 276 reported tests in 24 suites, `./scripts/build-app.sh --configuration release`, strict signature, `git diff --check`, and the opt-in real `openai/gpt-6-luna` streaming/persist/reopen E2E. Release `./scripts/measure-streaming.sh`: 0.0003 ms reducer-only p95 on 10,000 rows / 1,000 deltas, not GUI paint. [macOS 15 CI on this exact head](https://github.com/nervouna/red-eye/actions/runs/46312810644/job/141502834315).
- In Light and Dark the signed candidate kept the real middle viewport at row 14 through resizing (1280, 720, 480 and back), sidebar and Inspector changes. Disclosures, actual changed lines and draft persisted, and only explicit Jump to Latest returned to rows 34–45. Offscreen native tests also exercised caret/selection/marked text and queue/dialog arrival and removal with the same focused native editor.
- The attempted background AX set-value on the sidebar filter changed the displayed field value on both builds but did not prove committed filtering. No claim is made for this input path. Real preferences retained their checksum; zero remaining Red Eye or Pi RPC processes.
