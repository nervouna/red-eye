# M8 empty-window comparisons

Source: `d8ec94c99e3cfa4f6906235cb6ed54f0ac287b77` (same source tree as PR #82 head `89f4f8b`). Apple M1 Pro, macOS 27.0.1, Swift 6.4, Xcode 27.1. All windows used 1280 × 800 pt on a 2× display. Runs were serial, using a fresh empty HOME, CF preferences and Pi profile per mode and variant. The release bundles were signed and strictly verified. No debugger or concurrent GUI audit was attached to a full run. No real preferences, credentials or history were used.

## Full runs

Each JSON retains the original 30 fresh-process launch samples and 60-second mean physical footprint. These are warm-cache launches to the editor readiness marker, not reboot or Gatekeeper measurements. The unmodified production baseline used the saved PR #82 executable, SHA-256 `7e672916f6dd4334472bd538cea4ec9487740193cd63e1a3bdae7eba20d20baa`.

| Program (unmodified baseline harness) | Launch p50 | Launch p95 | Mean footprint | Mean CPU | Children |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Red Eye, shipping configuration](product-full.json) | 303.55 ms | 308.05 ms | 50.77 MiB | 0.0438% | 0 |
| [Minimal native editor, system restoration bitmap enabled](stock-full.json) | 185.82 ms | 196.84 ms | 35.55 MiB | 0.0565% | 0 |
| [Same minimal editor, restoration bitmap disabled](no-restore-bitmap-full.json) | 175.57 ms | 181.69 ms | 23.78 MiB | 0.0202% | 0 |
| [Red Eye, three secondary menu registrations omitted](no-three-menus-full.json) | 279.52 ms | 285.20 ms | 43.57 MiB | 0.0627% | 0 |
| [Red Eye, all app-specific command registration omitted](no-app-menus-full.json) | 264.73 ms | 274.03 ms | 41.11 MiB | 0.0596% | 0 |
| [Unmodified Red Eye with the library hidden by isolated preference](product-no-sidebar-full.json) | 291.36 ms | 300.44 ms | 45.96 MiB | 0.0592% | 0 |

Only the first row is product acceptance. Its `jq -e '.budgets_passed'` exits 1. The other five rows are counterfactuals, not proposed defaults or evidence of a product fix. In particular, do not infer a startup saving from disabling a bitmap that is captured many seconds after launch. The preceding production run on the same executable measured 325.42 ms p95 and 47.47 MiB; small differences between separate runs are not generalizable.

## Editor control and attribution

[Control source](control/EditorControl.swift) and [build script](control/build-controls.sh). To rebuild, copy those files to `build/m8-control/` in a checkout at the source revision above and run `bash build/m8-control/build-controls.sh`. The two arm64 control builds differ only in the `OMIT_RESTORE_BITMAP` compiler definition. The original experimental control required a key window; the unmodified harness timed out after 10 seconds while it was backgrounded. In these copies only, both variants omit that extra foreground precondition. They still require a visible window and editable, nonempty native editor, a successful `makeFirstResponder`, and exact first-responder identity before writing the marker. Headless window geometry, focused-field input/readback, and zero children were verified in each variant. No change was made to Red Eye or to its readiness marker.

Run `./scripts/measure-baseline.sh --mode full --app "<absolute bundle path>" --json-out report.json` with fresh `HOME`, `CFFIXED_USER_HOME`, `PI_CODING_AGENT_DIR` and `PI_CODING_AGENT_SESSION_DIR` each time. The diagnostic menu binaries were built with the repository's normal Release builder. The secondary-menu variant omits only the three top-level `CommandMenu` registrations for Conversation, Workspace and Pi in `RedEyeCommands.body`; the all-custom-commands variant omits only `.commands { RedEyeCommands() }` on the main scene. The library-only comparison uses the unmodified binary and synthetic preferences `showConversations: false, showSessionInfo: false`. No diagnostic variant was installed, merged or distributed.

Separate process-local [idle traces](traces/) sampled physical footprint and child count from readiness to +24 s; these are not the 60-second reports. At +15 s / +18 s, the stock minimal editor was 24.17 / 39.91 MiB, the no-bitmap editor 23.97 / 24.06 MiB, and shipping Red Eye 39.08 / 54.86 MiB. At +24 s `vmmap -summary -wide` showed a single dirty 15.6 MiB `Malloc Large (empty)` region in stock and shipping, none in the no-bitmap control. This confirms the origin of the late step; it does not establish an unavoidable >40 MiB platform floor. The menu experiments isolate measurable production work that is independent of the bitmap. Menu removal and hiding the default sidebar are **not** acceptable fixes.
