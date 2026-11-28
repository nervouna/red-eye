# Pi 1.7.0 controls inventory

Companion to the [feature and support matrix](feature-scope.md). These tables account for the less visible controls that a list of RPC methods would miss. They do not prescribe a preference pane with one checkbox per flag.

## Launch controls: 42 named long options

Names refer to the top-level `pi --help` in the installed release. `--` terminates option parsing and is not a 43rd named option. Short aliases have the same disposition. Build argv from explicit choices; the host owns the executable, working directory, pipes and RPC mode. No shell interpolation.

| Controls | Red Eye decision and reason |
|---|---|
| `--mode`, `--print`, `--export`, `--list-models` | Use `--mode rpc` for live sessions. Text/print, one-shot JSON, standalone HTML export and model listing remain valid on-demand CLI workflows, not alternate live transports. Do not mix CLI stdin prompts or `@file` arguments with RPC records. |
| `--provider`, `--model`, `--models`, `--thinking` | Support in launch profiles. Preserve qualified/fuzzy model lookup, scoped glob/order, optional thinking suffix and Pi's validation (`--provider` needs `--model`). Use RPC for available live changes. |
| `--api-key` | Pi supports a one-run override; no GUI field that stores a key in argv, preferences, logs or history. Use Pi-managed credentials, existing environment or explicit external CLI if the user requires that flag. |
| `--system-prompt`, `--append-system-prompt`, `--no-context-files` | Support explicit startup text/path, repeated additions and disabling instruction discovery. Let Pi resolve precedence and assemble context. |
| `--continue`, `--resume`, `--session`, `--session-id`, `--fork` | Support continue latest, native resume picker, open by path/full or partial ID, existing-or-create ID, fork to current directory. Resolve ambiguous choices explicitly; do not invoke the terminal picker inside RPC. Respect Pi's mutually exclusive combinations. |
| `--name`, `--session-dir`, `--agent-dir`, `--no-session` | Support name, alternate session storage, separate agent profile and memory-only runs. An ephemeral conversation must not offer disk restore or automatic parking. |
| `--tools`, `--exclude-tools`, `--no-builtin-tools`, `--no-tools`, `--no-mcp` | Support launch-time tool selection, add/remove and glob filters. Plain tool allowlists do not remove MCP tools unless an entry addresses `mcp__`; built-in-only and all-tools disable are distinct. `--no-mcp` disables the built-in MCP integration, not arbitrary third-party code. |
| `--extension`, `--no-extensions`, `--skill`, `--no-skills`, `--prompt-template`, `--no-prompt-templates`, `--theme`, `--no-themes` | Support explicit resources, temporary packages, repeated paths and disabling discovery. Pass through rather than duplicating Pi's loader. Preserve Pi's rules for explicitly named resources after disabling discovery. |
| `--use-theme`, `--tui-mode`, `--verbose` | Terminal appearance, fullscreen/regular mode and verbose startup are TUI controls. Offer native appearance and on-demand diagnostics instead; do not claim these configure the native window. |
| `--approve`, `--no-approve`, `--offline` | Support explicit one-run project trust and disabling Pi's automatic startup network operations. Offline is not a network sandbox or a guarantee about user-invoked providers/extensions. |
| `--help`, `--version` | On-demand installed help and executable compatibility check; cache the version for the unchanged executable. No first-window process. |

Extensions can add long-form flags: allow explicit user-supplied extension argv for a worker, separated from and unable to override host-owned transport/lifecycle flags. No need to run extensions just to discover flags at app launch. Positional prompt(s), redirected input, `@text`/`@image` and `--` are supported in the CLI; their GUI equivalents are the composer and explicit attachments.

## CLI management

| Installed CLI family | Support and boundary |
|---|---|
| `pi install`, `pi remove`, `pi uninstall`, `pi list` | User-invoked package management through Pi. Support npm/git/URL/local sources and scoped `--local` where accepted. `uninstall` aliases `remove`. Show scope/source and require intent before installing executable code or removing it. Listing configured packages is not listing all available extension commands. |
| `pi config` | External interactive resource selector, user/project scope and per-resource enable/disable, including built-ins. Allow opening the relevant config in an editor; do not embed its TUI or watch every package. |
| `pi update` | On demand only. Self (`self`, `pi`, `--self`), all packages (`--extensions`), a source or `--extension`, catalog (`--models`), combined `--all`, and `--force` when explicitly chosen. Respect installer restrictions/custom update command and recheck version before the next worker. No silent major-version upgrade or startup update service. |
| `pi auth login`, `pi auth logout`, `pi auth check` | Handoff for interactive login including `--api-key` (prompt, not a value) and `--no-browser`. Explicit logout removes the stored credential, not external credentials. On-demand status can use `--provider`/`--model`, `--json` and `--no-refresh` without secrets. Let Pi own browser/device flows, storage and refresh. |
| `pi auth print-api-key`, `pi auth print-bearer-token`, `pi auth check --credentials` | CLI integrations for obtaining actual secrets, including bearer minimum expiry (`--min-expiry`). **Outside the GUI:** do not invoke, capture, copy or log secrets for a connection-status view. The external CLI remains available independently. |
| `pi mcp add`, `pi mcp remove` | On-demand administration via Pi or external Terminal. File-configured servers, global or `--local`; add/replace stdio executable/args, `--env`, `--cwd`, or HTTP `--url`, `--header`, `--bearer-token-env-var`; OAuth client ID/secret, callback port, name and registration mode, exposure and description. Prefer credential references, never persist resolved values in Red Eye. |
| `pi mcp list`, `pi mcp login`, `pi mcp logout` | Explicit list/diagnose (`--json` connects to enabled servers), OAuth sign-in with optional `--timeout`, remove saved OAuth. Shell subcommands do not load extension-registered servers. Prefer a live session's `/mcp` status over starting another set of connections. |
| Install/start/upgrade/uninstall Pi itself | User-managed CLI (installer, npm or supported package manager); setup/help on demand. Preserve external node/runtime and wrapper requirements. No bundled installer, model catalog, providers, engines or first-run analytics in the app. |

Project approval overrides on applicable subcommands remain explicit. Any interactive-only operation gets an external terminal, never secret collection via redirected stdin. Reading/writing configs, connecting servers, downloading weights, contacting a provider or uploading data are not side effects of opening a settings window.

## Settings: every top-level key of `settings.schema.json`

60 non-schema keys, including internal bookkeeping and legacy keys. Nested fields below qualify their parent; per-model entries, provider options and arbitrary resource paths are dynamic. **Inherited** means Pi enforces a runtime setting; for terminal presentation the disposition is a native equivalent or TUI only. An advanced edit is explicit, scoped, preserves unknown content and distinguishes next-launch defaults from the live session. If safe merging is unavailable, open Pi's original file in the user's editor rather than rewriting it.

| Key or key family | Responsibility and decision |
|---|---|
| `defaultProvider`, `defaultModel`, `defaultThinkingLevel`, `modelThinkingLevels`, `enabledModels`, `thinkingBudgets` | Pi defaults, exact per-model levels, scoped cycling, budgets for `minimal`, `low`, `medium`, `high`. Native model/thinking actions; opt-in save to settings separately. |
| `cacheWarming`, `notices`, `warnings` | Inherit warming (`off`/`streaming`/`idle`), respect notice choices (`cacheMisses`, `cacheWarming`, `compactionCosts`, `reasoningDrops`) where data is exposed, and `anthropicExtraUsage` warnings. No false promise of a structured event for every TUI notice. |
| `steeringMode`, `followUpMode`, `doubleEscapeAction`, `treeFilterMode`, `externalEditor` | Live RPC queue modes; native Escape/tree/fork/filter actions; external editor on demand. Do not bind a destructive action to an IME or dialog dismissal. |
| `defaultTools`, `codemode` | Inherit tool selection, codemode `mode` (`on`/`only`) and `inlineBudget`; no independent tool loader. |
| `sessionDir`, `sessionShareDestination`, `defaultProjectTrust` | Pi owns storage, share target (`auto`/`radius`/`gist`) and trust fallback. Respect global-only settings; surface the effective workspace before starting work. |
| `compaction`, `branchSummary` | Inherit `enabled`, `reserveTokens`, `keepRecentTokens`, `modelOverrides` for compaction, and `reserveTokens`, `skipPrompt` for branch summaries. Live auto-compaction via RPC. |
| `transport`, `httpProxy`, `httpIdleTimeoutMs`, `websocketConnectTimeoutMs`, `retry` | Inherit auto/SSE/WebSocket/cached WebSocket, proxy, timeouts and retry (`enabled`, `maxRetries`, `baseDelayMs`, `maxAgentDelayMs`; `provider.timeoutMs`, `provider.maxRetries`, `provider.maxRetryDelayMs`). Legacy `retry.maxDelayMs` is Pi's migration. Do not mirror provider requests. |
| `shellPath`, `shellCommandPrefix`, `npmCommand`, `selfUpdateCommand` | Inherit shell selection/aliases/setup, package manager and self-update command. Pi executes these commands, not the GUI. |
| `packages`, `extensions`, `skills`, `prompts`, `themes`, `enableSkillCommands` | Pi discovers agent/project/package resources and applies inclusion/exclusion filters. Honor skill-command visibility in the palette when known; manually entered skill commands can still work. |
| `theme`, `hideThinkingBlock`, `editorPaddingX`, `outputPad`, `autocompleteMaxVisible`, `markdown`, `images` | Native equivalents for theme, thinking visibility, spacing, completion sizing, `codeBlockIndent`, and Mermaid source/optional preview. Inherit `autoResize`/`blockImages` for model inputs; enforce attachment guards at the GUI boundary too. No per-delta syntax/diagram engine. |
| `quietStartup`, `tuiMode`, `fullscreenExitOutput`, `fullscreenScrollbar`, `fullscreenCopyOnSelect`, `fullscreenWheelScrollLines`, `showHardwareCursor`, `terminal` | Startup header/resource list, scroll/selection, cells/cursor and terminal protocol tuning. Implement useful scroll/copy/image/link/progress semantics natively. TUI-only fields include `showImages`, `imageWidthCells`, `clearOnShrink`, `showTerminalProgress`, `hyperlinks`, `images`, `trueColor` under `terminal`; never probe a terminal palette from the native window. No stock RPC listing of all loaded resources; show discovered commands/diagnostics, clearly labeled, instead of inventing a complete startup header. |
| `collapseChangelog`, `lastChangelogVersion`, `extensionChangelogVersions`, `enableAnalytics`, `trackingId`, `deviceId` | Let Pi own release-note state, experimental first-run analytics consent and identifiers. Read changelogs on request. Do not reuse identities or opt users into GUI tracking. |
| `queueMode`, `websockets`, `showCacheMissNotices`, `$schema` | Legacy settings migrated by Pi and the schema hint; preserve as found, no additional GUI controls. |

**Other configuration surfaces:** `models.json` (provider definitions and overrides, protocol/compat, base URL/headers/auth, catalog, model metadata, reasoning maps, image resize/limits, cache lifetime, tiered costs, sampling per level); `mcp.json` (transports, auth, resource/tool exposure, per-tool and project overrides); Pi's auth, MCP auth and trust stores; `keybindings.json` below; and theme JSON (appearance, variables, role colors, export colors). These remain Pi's formats. No assumption that every advertised model limit is enforced by Pi. Semantic custom theme colors can be mapped on demand; terminal ANSI queries, live theme watchers and TUI renderer callbacks are not required. Resource manifests, system/context files and package filters are covered in the [runtime matrix](feature-scope.md#5-runtime-extensibility-and-deployment).

**Environment:** preserve the user's configured Pi profile where appropriate; do not harvest or display secrets. `PI_CODING_AGENT_DIR`, `PI_CODING_AGENT_SESSION_DIR`, `PI_PACKAGE_DIR`, `PI_OFFLINE`, `PI_SKIP_VERSION_CHECK`, `PI_SELF_UPDATE_COMMAND`, `PI_CODEMODE_MAX_WORKERS`, `PI_CACHE_RETENTION`, `PI_SHARE_VIEWER_URL`, `PI_RADIUS_GATEWAY`, provider/ambient credentials, `HTTP_PROXY`/`HTTPS_PROXY`, `EDITOR`/`VISUAL` belong to their documented consumers. Pi sets `AI_AGENT`, `PI_CODING_AGENT` and shell-tool session metadata (`PI_SESSION_ID`, `PI_SESSION_FILE`, `PI_PROVIDER`, `PI_MODEL`, `PI_REASONING_LEVEL`); the latter are not a contract of user-entered `!` commands. `PI_CLEAR_ON_SHRINK`, `PI_HARDWARE_CURSOR`, `PI_CLIPBOARD_OSC52`, `PI_HYPERLINKS`, `PI_PROGRAM_STATUS`, `OSC7577_TOKEN`, `PI_IMAGE_PROTOCOL`, `PI_TRUE_COLOR`, `PI_TUI_ESC_TIMEOUT` concern terminal integration, not the native window.

## All 90 named keybinding actions

Join prefix and suffix with a period to obtain the exact `keybindings.schema.json` action ID. This is coverage of **action semantics**, not a promise to capture every terminal byte sequence or OS-reserved chord. Offer Mac defaults, an on-demand import of representable Pi bindings (including disabled actions) and a shortcut/conflict inspector. Never overwrite the user's TUI keybindings to remap a Mac shortcut.

| Prefix | Suffixes | Red Eye decision |
|---|---|---|
| `tui.editor` | `cursorUp`, `cursorDown`, `historyPrevious`, `historyNext`, `cursorLeft`, `cursorRight`, `cursorWordLeft`, `cursorWordRight`, `cursorLineStart`, `cursorLineEnd`, `jumpForward`, `jumpBackward`, `pageUp`, `pageDown` | Native editor movement, prompt history, character jump and paging. Honor selection/focus and IME. |
| `tui.editor` | `deleteCharBackward`, `deleteCharForward`, `deleteWordBackward`, `deleteWordForward`, `deleteToLineStart`, `deleteToLineEnd`, `yank`, `yankPop`, `undo` | Native editing, bounded in-memory kill/yank history; no persistent clipboard collection. |
| `tui.input` | `newLine`, `submit`, `tab`, `copy` | Native multiline input, send, complete, copy selection. |
| `tui.select` | `up`, `down`, `pageUp`, `pageDown`, `confirm`, `cancel` | Native menus/dialogs/list navigation; cancellation belongs to the focused control. |
| `tui.altScreen` | `pageUp`, `pageDown`, `halfPageUp`, `halfPageDown`, `lineUp`, `lineDown`, `previousPrompt`, `nextPrompt`, `search`, `searchNext`, `searchPrevious`, `searchClose`, `top`, `bottom` | Native transcript scroll/jump/find/follow-tail; no alternate terminal screen. |
| `app` | `interrupt`, `clear`, `exit`, `suspend` | Stop/clear/end with appropriate safeguards. Hide/background the window instead of emulating Unix shell suspend and `fg`. |
| `app.editor` | `external` | External editor on request. |
| `app.clipboard` | `pasteImage` | Explicit paste/drop; native pasteboard, no polling. |
| `app.session` | `new`, `tree`, `fork`, `resume`, `togglePath`, `toggleSort`, `toggleNamedFilter`, `rename`, `delete`, `deleteNoninvasive` | Native session picker and scoped operations. Provide explicit trash for closed sessions, including the empty-query shortcut semantics; never delete a live file. |
| `app.model` | `select`, `cycleForward`, `cycleBackward` | Native picker/forward cycle. Backward only with known order; offer picker otherwise. |
| `app.models` | `save`, `enableAll`, `clearAll`, `toggleProvider`, `reorderUp`, `reorderDown` | On-demand scoped-model picker and explicit save; distinguish current worker vs future launches. |
| `app.thinking` | `cycle`, `save`, `toggle` | Live cycle, explicit persistent default, independent display toggle. |
| `app.tools` | `expand` | Native detail disclosure; allocate expensive output only when visible. |
| `app.message` | `copy`, `followUp`, `dequeue` | Native copy, queue follow-up, restore undelivered queue text. |
| `app.tree` | `foldOrUp`, `unfoldOrDown`, `editLabel`, `toggleLabelTimestamp` | Native tree navigation/display; writing a Pi label needs TUI or the optional extension. |
| `app.tree.filter` | `default`, `noTools`, `userOnly`, `labeledOnly`, `all`, `cycleForward`, `cycleBackward` | Filter the explicitly opened tree in memory; no background index. |

**Sources:** the installed `pi --help` and subcommand help; packaged `docs/cli.md`, `docs/settings.md`, `docs/keybindings.md`, `docs/configuration.md`, `docs/environment-variables.md`; `schemas/settings.schema.json`, `schemas/keybindings.schema.json`, `schemas/models.schema.json` and `schemas/theme.schema.json`. The version baseline is the local CLI/package, not a moving online manual.
