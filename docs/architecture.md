# Red Eye desktop architecture

Red Eye is a local desktop client for an installed Pi CLI. Pi owns the agent: credentials, models, prompts, tools, extensions, queues, compaction and session history. Red Eye owns the windows, child processes and the information a person needs to decide what to do next. A user should be able to leave session A running, answer an extension in session B, then return to A without interrupting either one.

**Decision: build the macOS client in Swift with SwiftUI and Foundation.** The [UI design](ui-design.md) specifies a native three-column window, one full-width toolbar and a macOS command menu. Cold launch, CPU time, physical memory footprint and installed size take precedence over sharing UI code across operating systems. Ship one native `.app`, with no WebView, bundled Node, Pi distribution or always-on helper. An empty window starts no helpers. Pi and its runtime remain external; optional Git and PR reads are separate, short-lived operations.

| Alternative | Trade-off for Red Eye |
|---|---|
| SwiftUI (selected) | Native window, independent side panels, transcript, composer and menu commands. Give message blocks stable identities and measure invalidation under streaming. |
| AppKit interop | Native `NSMenu` commands (see [macOS menu bar](ui-design.md#6-macos-menu-bar-command-map)) avoid the measured SwiftUI `.commands` launch/idle memory bottleneck while keeping window and view layout in SwiftUI. A targeted `NSTableView` or `NSTextView` bridge remains an option only for a measured bottleneck or demonstrated input/accessibility gap. |
| Tauri with a system WebView | Avoids distributing Chromium and shares a web UI across platforms. On macOS it still starts WebKit content processes and pays HTML layout and JavaScript costs. A small installer is not a measurement of runtime memory. |
| Electron | Bundles Chromium and Node and starts a separate renderer before displaying chat. Its web ecosystem does not justify that baseline for a macOS-first client. |

If Windows or Linux becomes a first-release requirement, compare a compiled cross-platform UI such as Rust/Slint with Tauri on the same transcript, including IME, selectable text, accessibility and all helper processes. Do not add Rust FFI to the Mac client in anticipation of that decision.

## Process boundary

```text
Red Eye.app (one process)
  SwiftUI window, transcript and composer  (@MainActor)
          ↕ typed intents / changed rows
  Session registry and per-session state
          ├── Pi adapter A  ↔  pi --mode rpc  (workspace X, session A)
          └── Pi adapter B  ↔  pi --mode rpc  (only if B runs concurrently)
                               stdin/stdout: JSONL; stderr: diagnostics
```

Use one application target. `UI/` owns the SwiftUI views and menu commands; `Sessions/` owns lifecycle policy, drafts and the per-session reducer; `PiRPC/` owns `Foundation.Process`, `Pipe` and Swift wire types for the supported records. Read chunks, frame records and decode them on a serial I/O path per worker, off the main thread. Only changed display data crosses to the main actor. No UI IPC, HTTP service, PTY or embedded agent SDK is needed.

Views call typed operations such as `submit`, `stopRun` and `answerDialog`. Mutations carry a session handle and expected worker generation, never just the selected library row. The host validates outstanding dialog IDs. Recreating a window does not stop a worker; quitting the app does. A native UI crash is an app crash, not an independently recoverable renderer crash.

## Session and process lifetime

A **workspace** is a canonical directory. A **saved session** has a Pi `sessionId`, a `sessionFile` and a recorded working directory. A **worker** is one live child with private pipes. A conversation can be displayed without a worker. Give each spawn a new generation so late output, button clicks and dialog answers from a dead child cannot affect its replacement.

1. **Show the window.** Present an editable composer and a workspace choice without starting Pi. Restore lightweight window preferences and recent references asynchronously. No executable probes, directory scans, transcript decoding or network access on the first-window path. Restored conversations are dormant; typing a draft does not wake them.
2. **Start or resume.** On an explicit send or resume, resolve Pi from a user-selected executable or trusted PATH. Probe `pi --version` on first use and cache it for the unchanged executable; 1.7.0 is the initial baseline. Use an executable URL, an argument array, piped stdio and explicit `cwd`, without a shell. New sessions use `pi --mode rpc` with persistence; resume uses `--session <absolute-file>` and the recorded workspace. Do not silently replace a missing session. Attach both readers immediately, including the extension UI handler. `get_state` supplies identity and RPC readiness; it is not a window-launch milestone. Keep drafts editable while binding the session. Show missing CLI, Node, model or unsupported-version errors at the point of use.
3. **Switch or park.** Deferring startup costs time on the first send or resume. Keep the foreground worker warm so later turns do not pay again. Selecting an already live conversation never sends `switch_session`. Reuse the child for the same session file. When starting a different session, release a parkable previous worker first; use a second slot for explicit concurrency, not prewarming. Park a background child after a one-shot idle grace period, or sooner under memory pressure, only if its session is saved and it has no active run, queue, tool, unresolved request or dialog. Parking closes the child and releases its buffers; resuming starts another generation. Label this as restoring history, not preserving extension runtime state; allow a user to keep a worker live when that state matters. Never evict active work. Two sessions editing the same working tree still share files; warn before concurrent runs there.
4. **Close.** Detaching a view keeps its worker in the sidebar. Stopping a run leaves the worker usable. Explicitly ending a session or quitting the app asks about active work. On confirmed shutdown, reject new sends, cancel pending dialogs, stop active work with a deadline, then close stdin. Drain both pipes through process close. After bounded grace periods, escalate to TERM and then KILL only for the owned child/process group. Never kill by a PID saved from an earlier launch.
5. **Recover.** On unexpected exit, settle outstanding requests locally, mark unfinished work interrupted, and preserve the draft. A command written without a reply has an **unknown outcome**: a tool may already have changed files. Never replay it automatically. Offer to reopen the saved file in a new child and read Pi's history. Private stdio, partial tokens, queued inputs and pending dialogs cannot be reattached after child death. Only offer resume if the backing file exists.

## Wire contract and backpressure

Write one UTF-8 JSON object plus LF per record. Split stdout on LF only, accept an optional preceding CR, and handle split code points and multiple records per chunk. Find delimiters in bytes before UTF-8 decoding; Unicode separators inside strings are not record boundaries. Drain stdout independently of rendering. Use an ordered, backpressured writer off the main thread so a full stdin pipe cannot block typing. Bound record, outbound queue and diagnostic buffer sizes. If a record exceeds the supported size, report the limit rather than parsing a truncated message.

Assign each command a unique string `id` and match `response` by ID, not arrival order. Session events generally have no command ID. Install handlers before the first command. Serialize dependent **actions**, not whole request/response exchanges: an extension may need an answer before the original `prompt` can return. Dialog replies and cancellation must still get through. Read deadlines and human-input waits are different; a timeout is neither a rejection by Pi nor permission to retry a mutation.

Validate required fields at the adapter. Ignore additive fields; record the type of an unfamiliar informational event without logging its payload. A malformed stream or unsupported blocking interaction needs a visible compatibility error and a way to end the worker, not an infinite spinner. Stderr is never protocol input.

## Interaction model

Keep the following state independent. A healthy process can be running tools and waiting for a person at the same time. A false `get_state.isStreaming` alone does not mean the session is idle during retry or compaction.

| Dimension | What drives it | What the user sees |
|---|---|---|
| Worker | Spawn, `get_state`, close, exit | Starting, ready, stopping, closed or failed; restart is a process action. |
| Run | `agent_start`, retry and compaction events, `agent_settled` | Idle or working, with retry and compaction shown explicitly. Keep Stop pending while cancellation is in flight. `agent_end` only ends one low-level run. Settled does not imply success; show the final error or abort separately. |
| Submission | Local send and its `response` | Sending, rejected, accepted (`started`, `queued`, `handled`), or unknown. A receipt cannot finish or reopen a run. `handled` starts no run for that input; do not wait for `agent_settled`. |
| Queue | `queue_update` with complete `steering` and `followUp` lists | Replace both lists. Queued text lives above the composer, not in the transcript as a delivered message. |
| Tools | Execution start, update and end keyed by `toolCallId` | Parallel calls get separate cards. Join the final tool-result message to the same card. A partial result is tool-specific, not necessarily an append-only delta. |
| Extension UI | `extension_ui_request` keyed by generation and request ID | A session-local dialog or passive update. A waiting background session gets a “Needs input” badge without stealing focus. |

**Composer.** See [Composer](ui-design.md#composer) for interaction and copy. After presenting the editor, read the agent directory and project settings and the optional agent-directory `models.json` asynchronously. These reads never resolve the Pi executable, probe credentials, or start a worker. Conversation-local model and thinking choices wait until the `get_state` handshake, then apply in order before dispatching an initial prompt. Skip choices already confirmed by the worker. If a selection cannot be applied or its result is unknown, keep the prompt editable and do not dispatch it or replay the selection. While working, the primary action sends `streamingBehavior: "followUp"`; steering uses `"steer"`. Render delivered messages from Pi events, not from command receipts. Source Pi slash completions from `get_commands`; built-in TUI actions such as `/login` are not RPC commands.

**Stop run.** Block new GUI submissions, send `clear_queue`, preserve its returned text separately from the current draft, then send `abort`. An `abort` by itself can leave queued work to run. If clearing fails, distinguish aborting the current operation from stopping the queue. A successful `abort` response confirms idle even if the run had already settled before the click arrived. It does not undo tool effects. Escape inside a dialog cancels that dialog, not the whole run.

**Dialogs.** Render `select`, `confirm`, `input` and `editor` in the requesting session. Answer once using Pi's original ID and `value`, `confirmed`, or `cancelled: true`; no normal command receipt follows. Allow these answers even during startup or another pending command. Respect Pi's timeout, discard expired dialogs and reject old-generation answers. `notify`, `setStatus`, text `setWidget`, `setTitle` and `set_editor_text` need no reply. Offer prefill instead of overwriting a dirty draft. Terminal-only `custom()` components are out of scope. A tool-start event is observational, not an approval hook.

**Timeline.** Build the partial assistant message from `message_update.assistantMessageEvent` by `contentIndex`. Replace partial blocks with their completed content and the whole message with `message_end.message`. Keep tool details collapsed by default, show failures inline, and do not move the scroll position while the user reads earlier messages. Use a lazy list with stable row identities and limit invalidation to the changed blocks. Append streaming text to the changed block; do Markdown styling or code highlighting once a block is stable and visible, not on every token. Allow at most one pending paint for a burst of updates. A hidden session still drains every record, but only its sidebar badge needs painting. No idle refresh timer. Keep terminal events, queue changes and dialogs lossless.

## History, window lifetime and local data

Pi is the only writer of its session files. The sidebar lists all conversations in the profile's known session roots, not just recents; Pi 1.7.0 has no list-all-sessions RPC. Use recent and pinned references for the first view. After the window accepts typing, discover session metadata in batches only while the library is visible. Support additional roots and explicit file open through native pickers. Store root, pin and recent references, executable choice and UI preferences in a small atomically replaced file under Application Support. Keep drafts in app memory, keyed by session: they survive window recreation or a worker crash, not an app crash. Warn before quitting with unsent text. No second transcript database, disk cache of rendered rows, or persisted RPC event log. Nothing is written per token.

- **Explicit history open:** use `get_entries` and walk `parentId` from `leafId` for the active branch. `get_messages` is the current agent context, not the full history. The initial `get_entries` response is one record, not a paged API. Request it off the launch path; discard raw JSON after projection and bound the retained rendered-text/image cache. If history exceeds the record budget, drain through LF, show that older history is unavailable in this view, and keep live interaction usable. Do not retry the same oversized full read at each settlement. Row reuse alone cannot bound an initial decode.
- **Live reconciliation:** keep streamed rows as a temporary layer over entries keyed by entry ID. At settlement, refresh entries using `since` with the last **appended** entry ID, not the active leaf. Rebuild from scratch if the cursor is invalid. Replace the temporary layer with the authoritative branch, not a second copy of its messages. Gate new GUI sends during this read; if activity races the read, keep the live view and reconcile again when quiet. Recheck `get_state` after extension commands and on settlement; if the session identity changed, invalidate the old generation and hydrate the new binding instead of merging histories.
- **Reopen a view while Pi is alive:** bind it to the session's current rows, draft and open dialogs. Use a generation and view revision to reject stale callbacks. There is no serialized copy of the transcript per window. Once a session is parked, retain its references and draft, not its full transcript.

## Trust and diagnostics

Display model text, tool output and extension strings as data in native text views. Parse a limited Markdown subset into attributed text; do not interpret HTML, fetch remote resources automatically or dispatch arbitrary URL schemes. Require a user action for external web links. Keep executable and file selection in native pickers.

Pi runs with the permissions of its launch environment; neither a native UI nor `cwd` confines its tools. Follow Pi's project trust policy; never silently add `--approve`. RPC cannot show the TUI's built-in trust prompt. Make any one-run trust override explicit. Keep provider setup in Pi, not a second key store. Diagnostics default to command/event types, timings, exit status and bounded, redacted error summaries. Do not log prompts, environment values, raw tool output or dialog answers.

## Performance acceptance

Measure the first native window before adding agent features, then rerun the same scenarios as features land. Use a stripped, signed arm64 Release build on the M1 Pro reference machine with no debugger attached. The following are **initial budgets, not measured GUI results**. Keep traces for the empty window, one live session and two concurrent sessions; report Red Eye and the Pi process tree separately and together.

| Scenario | Measurement and initial budget |
|---|---|
| Cold launch | LaunchServices request to first presented window that accepts typing, not just `applicationDidFinishLaunching`. Target 500 ms for the first normal launch after reboot; record raw samples across boots. Separately target p95 ≤ 300 ms over 30 fresh-process launches with warm filesystem caches. Report first-ever Gatekeeper assessment separately. Measure with Instruments App Launch and signposts; do not start the clock after `main`. |
| Idle | Empty window, zero Pi workers: target ≤ 40 MiB physical footprint and ≤ 0.5% of one logical core averaged over 60 seconds at rest. Inspect `ri_phys_footprint`, CPU time and wakeups, not a sum of RSS. Repeat after a long session is parked to catch retained buffers. |
| Streaming | Replay the same 10,000-row conversation and 100 small text deltas/s for 60 seconds. Record CPU time per 1,000 deltas, peak footprint and p95 event-to-paint latency (target ≤ 50 ms for the visible row). Repeat with the session hidden; its transcript should do no layout. Verify identical final text. |
| Storage | Target ≤ 8 MiB installed for the single-architecture `.app` without developer symbols. Measure the installed bundle, not the compressed download. Report growth of app data, the external Pi/runtime installation and Pi-owned sessions as separate line items. Reopening the same session must not create another disk copy. |
| First use | Measure send/resume to successful `get_state`, and send to first visible model text separately from window launch. Report with minimal settings and with a representative extension set. Do not attribute provider/network delay to the GUI. |

**Measured worker baseline.** On an Apple M1 Pro, macOS 27.0.1, npm-installed Pi 1.7.0 with Node 24.22.3, an isolated empty workspace and agent directory were used for one warm-up and ten fresh launches: `pi --mode rpc --offline --no-session --no-approve --no-context-files --no-extensions --no-tools --no-skills --no-prompt-templates --no-themes`. No prompt was sent. Spawn to parsed `get_state` was **205.2 ms median** (201.3 to 209.0); `proc_pid_rusage` one second later gave **77.5 MiB median physical footprint** (76.6 to 80.2, one process in each sampled tree). These are warm-cache worker measurements, not cold app launch numbers or a framework comparison. They are why the first window starts zero workers.

**Measured M4 baseline (`a28ba45`).** Distinct from the initial budgets above, the measured M4 Release baseline at commit `a28ba45` recorded:

| Metric | Measured M4 value (`a28ba45`) | Notes |
|---|---|---|
| Release `.app` size | 3.60 MiB (3,773,796 bytes) | Stripped, ad-hoc signed arm64 Release bundle |
| Empty launch child processes | 0 | Zero `pi --mode rpc` or helper processes |
| Warm-cache interactive launch | p50 463.13 ms / p95 475.20 ms | 30 runs (`REDEYE_LAUNCH_READY_FILE`) |
| 60s idle CPU | 0.081% | Averaged over 60s at rest |
| 60s idle `ri_phys_footprint` | 58.15 MiB | Empty window physical footprint at rest |
| Release 10,000-row streaming microbenchmark | p95 0.0003 ms | Reducer-only (`StreamingBenchmarkTests`), not GUI event-to-paint |

## Delivery and acceptance

| Slice | Acceptance at the user boundary |
|---|---|
| One conversation | In a chosen workspace, send a prompt, see streaming text and a tool result, stop, quit, and reopen the saved conversation without duplicate rows. A missing CLI or model has an actionable setup message. |
| Concurrent interaction | While A is working, open B and answer its extension dialog. Returning to A shows its progress. Steering and follow-up are distinguishable; stopping returns undelivered queue text without overwriting the draft. |
| Failure and recovery | Recreate the window mid-dialog and answer it once. Terminate one worker between sending and receiving a receipt: the other worker continues, the UI shows uncertainty, and resume sends nothing. Quitting leaves no owned Pi child running. |

Use the real local CLI for lifecycle and dialog checks, deterministic wire traces for retry/compaction and response-order races, and a desktop end-to-end run for focus and window recreation. These slices are delivery order, not the limit of the product. The [Pi 1.7.0 feature scope](feature-scope.md) covers the full RPC surface, on-demand tree and search workflows, and where exact TUI behavior needs a handoff. Embedded terminal UIs and remote worker orchestration are outside the Mac client's scope.

**Protocol evidence.** Baseline: `@earendil-works/pi-coding-agent@1.7.0`, packaged `docs/rpc.md`, `docs/rpc-commands.md`, `docs/json.md`, `docs/rpc-extension-ui.md`, `docs/sessions.md` and `docs/security.md`. A local offline probe with an isolated agent directory and `examples/extensions/rpc-demo.ts` checked `get_state`, `get_messages`, `get_entries` with a cursor, `/rpc-input` returning `handled` after a dialog, a vetoed `new_session` retaining its session ID, and clean exit on stdin EOF. It made no model call. The desktop flows above are acceptance criteria, not implemented features.
