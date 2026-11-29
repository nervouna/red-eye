# Red Eye macOS UI design

A window shows one conversation. The left panel answers **which conversation**, the center answers **what happened and what can I send**, and the right panel answers **where is this session running and how much context is it using**. The center stays usable with either or both side panels hidden. A conversation starts as a local draft; once bound, its messages and history belong to a Pi session.

This is a design specification, not an implemented window. It assigns the [Pi 1.7.0 feature scope](feature-scope.md) and [configuration controls](pi-1.7.0-controls.md) to macOS surfaces. The [architecture](architecture.md) defines the process and performance constraints.

## 1. Window layout

```text
macOS menu bar: Red Eye   File   Edit   View   Conversation   Workspace   Pi   Window   Help

+---------------------------------------------------------------------------------------+
| (o)(o)(o) [Sidebar] [+]  +----------------------------------+  Context                |
|                          | Fix login timeout  ~/Projects/web|    (20%)  25.6k / 128k  |
| Pinned  1                |                                  |                         |
|   Release checklist  2d  | Why does the login time out?     |  Usage                  |
|                          |                                  |    459k     $0.18       |
| Today  2   1 needs you   | I'll check the retry path.       |    Tokens   Cost        |
| [ Fix login timeout 1m ] |   ● Read(auth/retry.swift)       |                         |
|   Update fixtures  now ◎ |                                  |  Workspace              |
|                          |                                  |    ~/Projects/web       |
| Yesterday  1             | +------------------------------+ |                         |
|   Trace slow startup 1d  | | Add a follow-up...           | |  Git Commits            |
|                          | | [Attach] [Model]    (20%) [↑]| |    main  9c21ab4        |
| [ Filter...  ⇧⌘F  [⚙] ]  +----------------------------------+                         |
+---------------------------------------------------------------------------------------+
```

Use native SwiftUI with a hidden titlebar window (`WindowGroup` + `.windowStyle(.hiddenTitleBar)`) backed by a full-height translucent sidebar material (`NSVisualEffectView`, `.sidebar`, `.behindWindow`) and an `HSplitView` hosting independently optional leading and trailing panels. The center conversation column renders as a single **inset floating paper sheet** (crisp white in Light mode, calm graphite in Dark mode) with a subtle hairline edge and soft shadow, avoiding nested cards and horizontal divider clutter inside the panels. Use native controls tinted with Red Eye's warm vermilion-crimson brand accent (`#C83E2B` Light / `#E55A45` Dark), calm forest green for active/completed indicators, and warm amber for waiting-for-input states. Prefer layout, micro-charts, tabular numbers and SF Symbols with text alternatives over explanatory prose; errors and input requests remain distinguishable by symbol and accessible text, not color alone. No embedded web or terminal view.

| Region | Initial sizing and resize behavior |
|---|---|
| Window | Design at 1280 × 800 pt with both panels visible on first use when space permits. Dividers are draggable. Restore preferred widths and visibility per window. |
| Conversations | Start at 250 pt; allow roughly 200–360 pt. Truncate long titles visually, not the accessible name or full path. |
| Conversation | Takes remaining width; protect about 480 pt for reading and typing. Cap prose line length on a wide display; code can scroll horizontally. The transcript scrolls independently of the bottom-anchored composer. |
| Session Info | Start at 290 pt; allow roughly 240–400 pt. It scrolls independently and is not a second transcript. |

On narrowing, give up the inspector first, then the library, before squeezing the editor. This temporary collapse does not overwrite the user's visibility choices. Explicitly showing a panel takes priority over the other side; if even one panel will not fit beside the editor, present that panel as a dismissible overlay on its own edge. Growing the window restores the requested layout. A toggle does not change conversation, draft, transcript anchor, worker or run. If focus was inside a panel being hidden, return it to the composer.

## 2. Window chrome and paper header

Surface only the highest-frequency window actions in chrome; keep lower-frequency actions in the macOS menu bar and keyboard shortcuts. Window traffic lights sit cleanly on the translucent leading chrome with no horizontal titlebar divider:

| Position | Control | Behavior and menu equivalent |
|---|---|---|
| Leading chrome (next to traffic lights) | Show/Hide Conversations | Independent toggle with pressed state; `View > Show/Hide Conversations`. When the library is hidden and another session needs input, display an amber attention dot here plus an adjacent **Needs Input (N)** quick-jump button without switching sessions. |
| Leading chrome | New Conversation (`+`) | Create and focus a local draft; choose or confirm the workspace before the first send. Do not replace a running session. `File > New Conversation`. |
| Center paper header (leading) | Conversation title and workspace path | Show the session name (or fallback title) followed by the abbreviated workspace path (`~/…`) on a single clean line with no dividing rule below. An extension window title is temporary and does not rename the saved session. |
| Center paper header (trailing) | Activity indicator, Stop Run, Show/Hide Session Info | Show a compact semantic status symbol when active or waiting, and show **Stop Run** only during an active run (disabled while stopping; `Conversation > Stop Run`). Keep **Show/Hide Session Info** on the trailing edge (`View > Show/Hide Session Info`), available even when the left panel is hidden. **Find in Conversation** remains accessible via `⌘F` and `Edit > Find in Conversation` without occupying permanent header chrome. |

At narrow widths, truncate the title and path before displacing panel toggles or an active Stop control. Every chrome action has a menu-bar equivalent; management, sharing and destructive actions stay out of permanent chrome.

## 3. Left panel: conversation library

**Contents.** Show all saved conversations from the active Pi profile's known session directories, across workspaces, including files never opened in Red Eye. Merge live sessions and local drafts into that same list. Allow adding a nonstandard history folder or opening a single session file. Do not crawl the whole disk to discover unknown profiles. The first window takes keyboard input before discovery: show live rows and bounded recent/pinned references first; once the library is visible and the editor is ready, enumerate the configured roots off the main thread in cancellable batches. Pi 1.7.0 has no list-all RPC. Discovery reads file metadata and bounded header/title data, not every transcript. Use a fallback title if metadata is incomplete. No Pi worker or permanent search index is needed.

Start the sidebar directly with the conversation sections beneath the traffic-light chrome so the list begins immediately with zero top clutter. Group headers show the section title and count (e.g. `Today 4`) on the left and a warm amber `N needs you` counter on the right when any row in that section needs input. Each row uses a clean single-line layout by default: title on the left, compact relative timestamp (`now`, `1m`, `2h`, `3d`, `2w`, or short date) and a 14×14 semantic status symbol on the right (amber double-ring for Needs Input, crimson exclamation for Interrupted, dotted ring for Working, hollow circle for Draft, filled check for idle Ready, quiet muted check/moon for Saved — no verbose status words). Show a compact secondary line only when workspace disambiguation, “Unsaved”, or missing-file recovery actions (Locate / Unpin) are needed. Style the active displayed conversation with a single subtle elevated pill card on the translucent sidebar surface. Keep selection by identity, not by row number: use the profile and canonical session file for saved rows, and a local handle until binding. Two files with the same Pi ID are not interchangeable.

Place a quiet, borderless filter field at the bottom of the sidebar (`Filter…` with `⇧⌘F` shortcut hint) paired with a single trailing options menu (`slider.horizontal.3`) housing **Group by** (Day / Working Directory / Status), Named Only, Current Directory, Sort Order, Content Search, Open Pi Conversation, Add History Folder, and Refresh History. Default to **Day**, sorted by **last updated, newest first**; remember the user's grouping choice per profile. Use the last observed session activity for live rows and the saved file modification time for dormant rows; use creation time for a new draft. A completed message, run outcome or explicit rename can update recency. Typing, focusing, pinning and individual token deltas cannot. Break timestamp ties by stable identity.

| Section or grouping | Membership and order |
|---|---|
| Pinned | Always first in every mode when nonempty. Extract matching pins **before** forming other groups: a conversation appears once. Pins also sort by last update. Unpin returns the row to its ordinary group without changing selection or timestamp. Persist saved pin references per profile, not in Pi history; a draft pin is in memory until the draft becomes a saved session. |
| Day | One section per local calendar date, newest date first. Label the current date “Today” and the preceding date “Yesterday”; use localized dates for older groups. Rebucket on day or time-zone change; do not group by rolling 24-hour windows. |
| Working Directory | Group by the **recorded canonical working directory**, not repository name. Sort groups by their newest row. Show enough path to distinguish two folders named `web`; use “No workspace yet” for unbound drafts and “Unknown directory” for unreadable metadata. |
| Status | In order: **Needs Input**, **Interrupted**, **Working**, **Ready**, **Draft**, **Saved**. An outstanding blocking dialog wins over working; unresolved failure or unknown outcome wins over ordinary activity. Working includes starting, running tools/shell, queued work, retrying, compacting and stopping. Ready is a live idle session; Draft has not bound to Pi; Saved is a known file with no Red Eye worker. Do not infer that another process is running from an old file. Keep finer state on the row even when pinned. |

Within each ordinary group use the same recency order. Collapse/expand a group without changing selection. Search filters pins and ordinary rows alike. Name/path search uses discovered metadata. Search options include named-only, current-directory, alternative result orders (thread or relevance) and explicit content search across files. Incomplete discovery reads “Loading history…” or “Some folders unavailable,” with Continue/Retry as appropriate; distinguish “No conversations yet” from “No matches.” A missing pinned file offers Locate or Unpin, never silent recreation. When no window shows the library, pause unfinished discovery. Showing or refreshing it resumes discovery without duplicating rows.

Click a row, or focus it with the arrow keys and press Return, to open it. Opening a dormant saved row is an explicit resume; merely moving keyboard focus, restoring selection at launch or changing grouping is not. Switching to a live conversation reuses its worker. Keep the previous draft and scroll anchor. If an open fails or a Pi extension vetoes replacement, keep the original binding and show why the requested change did not take effect. Pin/Unpin, Rename, Reveal Session File and Move to Trash have row context actions and menu equivalents. Trash requires a closed saved file and confirmation; a running conversation is not closed by removing a view.

## 4. Center: transcript and composer

### Transcript

In the center column, omit any permanent workspace header bar when the active conversation already has a valid workspace. Render a compact, on-demand contextual banner at the top of the center column only when user attention or action is needed: an unbound draft with no workspace chosen yet (**Choose Workspace…**), a dormant saved session awaiting resume (**Resume Conversation**), a missing recorded workspace (**Locate Missing Workspace…**), a temporary/ephemeral conversation indicator, or an actively starting worker (`ProgressView`). A missing CLI or model shows a setup action without clearing the draft.

Use a chronological list of selectable messages on the active branch. Give user turns a **You** label and a lightly tinted, inset background; assistant replies have an **Assistant** label and a wider reading column. Neither role depends on color or alignment alone. Render Markdown, code, diffs and bounded image previews inline. Give tool calls compact disclosure rows with tool name, target and outcome; join partial and final results to the same row, including nested/parallel calls. Unknown tools get a generic text card. Show visible custom messages, branch/compaction summaries and failures in place, not as assistant prose.

Follow the tail only while the reader is already there. If they scroll up, preserve their position and selection; show **Jump to Latest**. Find, previous/next user turn, copy, show thinking, tool expansion and fork from a selected user message belong to this surface. The session tree and abandoned branches open in a separate, on-demand browser; they do not replace the flat library or silently change the live leaf. A token delta invalidates only the changed visible block, not the library sort or the inspector. Reconcile streamed rows with Pi's saved entries without appending a second copy. If a history read exceeds the supported limit, label the missing history and offer a terminal handoff; do not call the visible rows a complete export.

### Composer

Keep a multiline editor fixed below the transcript. It grows to a bounded height, then scrolls internally. It can take a draft immediately, even with no workspace, CLI or worker yet. Keep these controls with the editor, not in the window toolbar:

| Control | Behavior |
|---|---|
| Attach and editor completions | Paste/drop or choose local images and text files. Distinguish inserting a path from sending file content; show removable attachment chips. Search `@` paths only while invoked. `/` lists native actions and Pi-discovered extensions, skills and templates with their source; TUI-only actions are labeled as handoffs. |
| Model and thinking | Two compact pickers show the selected model and effective thinking level. While unbound, show launch choices or “Pi default,” not an invented effective model. On a live session, load options on demand and offer only supported levels. Saving a default is separate from changing the current session. |
| Context ring | Always show a small ring with a numeric percent when known; its value means **estimated tokens used / effective context window**, not remaining capacity, spend or run progress. Its accessible label gives both counts. Unknown is an unfilled outline with a dash and “Context not available,” never 0%. Activating it opens Session Info at Context. Both surfaces use the same snapshot. |
| Primary send control | Idle: **Send**. During a run: **Queue after Run**, with **Steer Next Turn** as a separate choice. Return invokes the current primary action, Shift-Return inserts a newline, and Return while the input method has marked text or an open candidate list only confirms composition; it never also sends. A session without a usable workspace prompts for one without losing the draft. |

Show pending submissions, Pi's steering/follow-up queues and undelivered local drafts separately above the editor. A queue item is not a delivered user message. A handled slash command may never start a run. Keep rejected text editable; do not automatically replay an unknown outcome. Stop Run clears the queues before aborting and offers recovered queue text separately from the current draft. During compaction keep typing available even if delivery is blocked. User-entered `!` and `!!` use direct shell execution; label output excluded from model context, and offer Stop Shell Command only for the currently running direct shell in that session, not for an arbitrary tool card.

**Extension interaction belongs to the requesting conversation.** Present select, confirm, input and multiline editor requests in a card above its composer, not in an application-modal alert. Show one active request and the count remaining; answer or cancel by request ID and worker generation, including when the original send is still waiting for its receipt. Escape dismisses the focused request/completion, not the run. Use inline notices, keyed status text and widgets above/below the editor for nonblocking UI. Offer extension-prefilled text as an insertion when the draft is dirty. Background requests get a badge and a menu route; they do not take focus.

## 5. Right panel: Session Info

The inspector follows the **displayed conversation**, never a hovered library row or the app process's working directory. Sections disclose independently using open vertical whitespace and crisp typography rather than nested cards or horizontal divider lines. Prefer circular gauges, proportional bars, compact tabular metrics and trailing header icon menus over explanatory prose and stacked push buttons. Show inexpensive known values first. A restored, dormant selection does not start Pi, Git or a PR client to fill a panel.

| Section | What the user sees | Source, refresh and unavailable states |
|---|---|---|
| Workspace | Folder name, abbreviated path, inline Copy Path and Reveal in Finder icon buttons, and a compact action menu for Choose/Locate/Fork/Open Repository when applicable. | Use the launch choice or Pi session header. If the directory moved, offer Locate/Fork in Another Directory; do not rewrite the saved cwd. |
| Git Commits | Branch label (or detached HEAD) and a scannable list of recent commits (subject, trailing monospaced short SHA, compact relative time) with a header refresh icon and explicit Load More. | Read the selected worktree locally when this section is visible for an explicitly opened workspace. Bound the initial log to ten commits; More/Refresh is explicit. Distinguish non-repo, empty repo and unavailable Git succinctly. No fetch, full diff or repo watcher. |
| Pull Requests | Associated PR `#number`, title, base/head and colored state pill (`Open`, `Merged`, `Draft`, `Closed`) with a single header refresh/lookup icon. | PRs are host data, not Pi events. Start with cached results or explicit lookup via authenticated `gh` for GitHub. Show host and compact check time. Distinguish unchecked, no match, offline, sign-in required, missing client and unsupported remote succinctly. No auto-install, token store, polling or network lookup on launch. |
| Context | Circular gauge ring paired with bold percentage (`20%` or `—`) and compact token ratio (`25.6k / 128k`), selected/answering model, compact Auto-Compaction toggle, and a trailing action menu (`Refresh`, `Compact…`, `Inspect Messages`). | Use `contextUsage` from `get_session_stats` when available. For a known small foreground history, share one query on binding and coalesce refreshes at settlement. For large/unknown-size histories use an explicit refresh, not repeated full scans. Mark stale estimates via a compact indicator; invalidate on model/branch change or compaction. No reliable estimate means no percentage. |
| Session & Usage | Compact key-value metadata (session ID, saved/temporary, worker/run state) plus a flat 2×2 tabular metric grid (Tokens, Cost, Messages/Tools, Cache %) and a slim horizontal token-proportion bar. | Use known state and the shared stats snapshot. Lifetime usage, including compacted history, is **not** the current context numerator. No stats timer. |

Git commits and PRs describe the **workspace and branch at lookup time**. They are not evidence that this conversation created a commit or PR. Keep this inspector read-only with respect to Git and the host; commit, push and merge are not implicit GUI actions. Refresh only the requested section. Cancel obsolete local lookups where possible and discard late results for a different session, directory, HEAD or remote. Never display credentials embedded in a remote URL. Closing the inspector cancels panel-only reads and releases its views; a shared request for the context ring or a live run continues.

## 6. macOS menu bar: command map

Every user-invokable app action has a menu-bar route, including toolbar buttons, row/context actions and actions on attachments, messages, requests, commits and PRs. Standard typing, dragging a divider and scrolling retain their native direct interaction. The menus below group commands; a group ending in “…” may open a picker, browser or settings pane instead of building a permanent submenu with thousands of items. Installed Pi resources appear on demand through **Run Command…**. Internal RPC messages and unsupported TUI controls are not fake menu actions.

| Menu or submenu | Actions grouped here |
|---|---|
| **Red Eye** | About, Settings… (appearance, Pi executable/profile, defaults, launch/trust choices, shortcuts, advanced configuration), Services, Hide and Quit. Confirm quit if it would lose work or unsent text. |
| **File** | New Conversation, New Temporary Conversation, New Window, Open Session File…, Continue Latest, Add History Folder…, Locate Missing Session…, Reveal Session File, Close Window. Import in Pi Terminal…, Export HTML…, Export Active Branch JSONL…, Share in Pi Terminal… are low-frequency items; distinguish opening from copying or uploading. |
| **Edit** | System Undo/Redo, Cut/Copy/Paste, Select All and editor movement. Find in Conversation, Find Next/Previous, Search Conversations, Copy Selected Message, Copy Last Reply, Attach File…, Insert Path…, Paste Image, Remove Selected Attachment, Edit Draft in External Editor…, accept/dismiss draft prefill. |
| **View** | Show/Hide Conversations, Show/Hide Session Info, Show Context Details, Focus Composer. **Library**: Group by Day / Working Directory / Status, search filters and sort, expand/collapse sections, Refresh History/Continue Loading. **Transcript**: Jump to Latest, previous/next prompt, show thinking, expand/collapse tool results, inspect selected output or preview. Full Screen. |
| **Conversation** | Open/Resume, Rename, Pin/Unpin, Move to Trash…, Keep Worker Live and End Worker…. Use **Replace Session in This Worker…** for an explicit replacement, distinct from focusing a library row. **Send & Queue**: Send, Queue after Run, Steer Next Turn, delivery modes, retrieve/clear queued text, Run Shell Command, Stop Shell Command. Stop Run; cancel retry; auto-retry. **Requests**: Go to Next Needing Input, focus, answer or cancel the current request using its native controls. |
| **Conversation > Model & Context** | Choose/cycle model or thinking level, manage scoped models and save defaults, Refresh Context, Compact with Instructions…, Auto-Compaction, Inspect Current Messages, Show Usage. Never show a provider's unsupported level as selectable. |
| **Conversation > History** | Browse Session Tree… (find/filter/fold/copy/show label time), fork from a user message or into another workspace, clone current branch, open parent. Move the live leaf or edit a label in Pi Terminal, not by changing the library selection. |
| **Workspace** | Choose Workspace for Draft…, Locate Missing Workspace…, Copy Path, Reveal in Finder, Open Repository in Browser. **Git Commits**: Show/Refresh Recent Commits, Load More, Copy Selected SHA, Open Selected Commit. **Pull Requests**: Look Up/Refresh, choose and open selected PR. These routes can reveal the inspector directly at the relevant section. |
| **Pi** | Run Command… (extensions, skills, templates), Manage Resources/Packages…, MCP status and management, provider sign-in/out and readiness, local model management, project trust, open configuration, catalog/package/CLI updates. Explicit restart/reload or Open in Pi Terminal… for operations without RPC equivalents. Use Pi's credentials; do not start helpers just to populate a menu. |
| **Window** | Minimize, Zoom, arrange and switch windows. Closing a window detaches its views; it does not stop work in other conversations. |
| **Help** | Keyboard Shortcuts, Pi Help, Installed Release Notes, redacted Diagnostics…, Report a Bug…. Sharing or uploading a report always requires an explicit choice. |

Use one set of SwiftUI `Commands` with focused scene values. Menus, shortcuts, toolbar and contextual copies share command validation. Run/Send always targets the key window's **displayed session**. Library organization targets the explicitly focused row (otherwise the displayed row); a context click can pin that row without redirecting the composer. Selection-specific commands use the focused message, attachment, commit or PR and are disabled without a valid target. Menu access to a hidden panel reveals it; navigation and inspection must not perform a mutation. Confirm destructive actions with the target name and reject stale worker/dialog actions. A handoff that can modify a session file must release its GUI writer first; never silently abandon an ephemeral session.

Use standard shortcuts: Command-N for a conversation, Shift-Command-N for a window, Command-O for a session file, Command-F for the transcript, Shift-Command-F for the library, Control-Command-S for Conversations, Option-Command-0 for Session Info, Command-comma for Settings and Command-W to close the window. Show shortcuts in their menus. Keyboard-only users can move focus between panels, traverse and activate rows, inspect the ring and answer a dialog. VoiceOver gets pane headings, role and status labels, toggle states and meaningful progress values; announce a completed turn or request, not each token. Honor system contrast, text sizing and Reduce Motion.

## 7. Acceptance walkthroughs

| Scenario | Observable result |
|---|---|
| Cold launch with extensive history | Type a draft before session discovery; zero Pi workers, no Git/PR lookup or model probe on the launch path. With the library visible, an old session never opened in Red Eye eventually appears. Partial/unreadable roots are labeled. |
| Pin and regroup | Pin a yesterday row in `client/web`; it appears only in Pinned in all three modes. Another `server/web` remains a distinct directory group. Unpin restores membership and original recency. Selection and draft survive regrouping and a local date change. |
| Work with both panels hidden | With a partially composed input, toggle each panel, hide both and resize narrow then wide. The same draft, selected session and reading position remain. Toolbar and menu commands can restore either panel independently. |
| Background session needs input | While reading A, B receives a dialog and moves to Needs Input (or retains its pin with a badge). No focus theft. Navigate by menu with the sidebar hidden, answer once, return to A. A receipt marked `handled` leaves no phantom assistant turn. |
| Workspace and context switch | Switch between two worktrees during a PR lookup. No late commit/PR result appears in the wrong inspector. A non-repo, a repo with no PR, and an offline lookup look different. Model change or compaction never leaves the old percentage looking current; ring and inspector agree. |
| Keyboard, failure and load | Use only the menu bar and keyboard to find, open, compose with an IME, queue, steer, stop, fork and export. Lose a worker after send: show “Outcome unknown,” preserve draft, never resend. Run the [performance scenarios](architecture.md#performance-acceptance) with panels open and hidden; unopened features must not add idle polling or hidden transcript layout. |
