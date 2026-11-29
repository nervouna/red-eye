---
name: orchestrate
description: >-
  Run a project as orchestrator through GitHub in Pi Agent (`pi`) or
  Antigravity (`agy`). The orchestrator plans milestones as issues, writes each
  issue as a spec, dispatches isolated implementers (in `pi`: async
  `orchestrate-worker` extension tools `dispatch_worker`/`resume_worker` or
  `git worktree` + `pi -p` fallback running Gemini 4 Hydrogen or GPT Sol; in
  `agy`: `invoke_subagent` with `Workspace: "share"` running Gemini 4 Hydrogen
  or Neon) to implement and open PRs, reviews by re-running the acceptance
  commands, merges and releases; the user only files issues and makes product
  decisions. Use when the user asks for this mode
  (你只负责规划派活审核、你当总包/编排者、用 issue 追踪里程碑通过 PR 交付、子代理写代码你来审;
  orchestrate subagents through issues and PRs, act as orchestrator) or when a
  project's `AGENTS.md` says it is developed with this skill. Not for ordinary
  coding in a session, one-off subagent tasks, scripted fan-outs
  (`run_workflow`), or shared-board swarms (`/swarm`).
---

# orchestrate: plan, dispatch, review, merge through GitHub

**Roles.** The user files issues, makes product decisions and owns everything outside the standing grants. The orchestrator (this conversation, typically a frontier reasoning model such as Gemini 4 Carbon/Neon or `agy` `Orchestrator` mode) plans, writes specs, dispatches, reviews, merges and releases; it writes no implementation code. Implementers are isolated worker agents, one per issue, each delivering one PR:

- **In Pi Agent (`pi`)**: isolated `pi -p` worker subprocesses in dedicated `git worktree` workspaces, dispatched asynchronously via the project-local `orchestrate-worker` extension (`dispatch_worker`, `resume_worker`, `list_workers`, `kill_worker`, `cleanup_worktree`; raw `git worktree` + `pi -p` as fallback), running **Gemini 4 Hydrogen** (`google/gemini-4-hydrogen`) by default or **GPT Sol** (`openai/gpt-6.2-sol`; verify the current `gpt-*-sol` ID with `pi --list-models sol`) for complex work.
- **In Antigravity (`agy`)**: subagents (`invoke_subagent` with `TypeName: "self"`, `Workspace: "share"`), running Gemini 4 Hydrogen by default or Gemini 4 Neon for complex work.

**State lives in GitHub and the repo**: milestones, issues (specs), PRs (delivery records), review comments, `AGENTS.md`. Nothing that matters lives only in a conversation.

Templates and helpers (relative to this `SKILL.md`): [templates/issue.md](templates/issue.md), [templates/brief.md](templates/brief.md), [templates/review.md](templates/review.md), [templates/pull_request_template.md](templates/pull_request_template.md), [scripts/usage.py](scripts/usage.py).

## Setup (once per project)

1. **Grants.** Ask which standing permissions the user gives for this repo, explicitly: push, create issues and comments, dispatch without showing each spec, merge, tag and publish releases (for example only while the repo is private). Record them in `AGENTS.md` (or `.agents/rules/` if kept separate from contributor docs) so later conversations and subagents see them. Without a grant, show and ask. Making a repo public stays with the user.
2. **Repo docs.** `AGENTS.md` holds what implementers need about this project only (architecture, build and test commands, environment findings, project rules) and one line saying it is developed with the `orchestrate` skill. Copy [templates/pull_request_template.md](templates/pull_request_template.md) to `.github/pull_request_template.md`.
3. **Manual steps and sandbox permissions first.** Before the user leaves, list and get done every step that needs them at the machine: `gh auth status`, OS permission grants, keychain prompts, signing setup, logins.
   - **In `pi`**: verify `pi auth check` and `pi --list-models` for both `google/gemini-4-hydrogen` and the current `openai/gpt-*-sol` ID; pick a worktree parent directory outside the repo (such as `../<repo>-worktrees`) so workers never pollute the main checkout.
   - **In `agy`**: verify `/settings` permission grants and command/network allowlists for `git` and `gh` (standard sandbox mode has no network access, and an unapproved `BypassSandbox` prompt blocks background subagents).
   Check that the environment can run the tests (a locked screen blocks desktop tests: implementers open draft PRs with those items marked pending, and they are run later).
4. **Milestones** are GitHub milestones, each with a tracking issue (a checklist). At a release or milestone end, post a status comment there: done items with evidence and links, open items with whose call they are.

## Orchestrator context

The orchestrator is the expensive part (44% of the cost in the first project: one 20-hour session grew to 765k tokens).

- One orchestrator conversation per milestone. A new conversation starts from the tracking issue, open issues and PRs, and `AGENTS.md`. At milestone end, post the status comment and tell the user to start a new conversation.
- Keep big output out of this context: no full logs, full diffs or images except for a UI check; ask implementers for one line of evidence per item.
- Do mechanical work directly (merging `main` into a PR branch, a doc fix). Dispatch only work that needs reading lots of code or making decisions.

## Plan and spec

- A feature that needs a product or design decision gets a design issue for the user first; the spec then references the agreed design by number instead of repeating it.
- Every unit of work is an issue whose body is the spec ([templates/issue.md](templates/issue.md)): Goal, Context, Scope, Out of scope, Acceptance. Acceptance items are commands with expected results wherever possible. Size: one implementer, one sitting.
- One issue, one branch `<number>-<slug>`, one PR with `Closes #N`.

## Dispatch

### In Pi Agent (`pi`)

| Target model | `model` / `--model` argument | Use for |
|---|---|---|
| Gemini 4 Hydrogen | `google/gemini-4-hydrogen` | Default. Well-specified work, single-subsystem features, tests, docs |
| GPT Sol | `openai/gpt-6.2-sol` (check `pi --list-models sol` for the current ID) | Work that crosses several subsystems, drives a real desktop heavily, or has tricky concurrency or an ambiguous spec |
| Read-only second opinion | `tools: "read,grep,find,ls"` (or `--tools read,grep,find,ls --no-session`) | High-risk PR review or codebase survey on local files or a saved diff |
| Image / asset generation | `codemode` `models.generateImages()` | Image or asset generation from a brief (when configured) |

- **Primary async path (`orchestrate-worker` extension)**: when `.pi/extensions/orchestrate-worker/index.ts` is loaded (requires the project to be trusted in Pi), run `git fetch origin` first so `origin/main` is current, then call `dispatch_worker` with `issue`, `branch` (`<N>-<slug>`), `model` (`google/gemini-4-hydrogen` default or `openai/gpt-6.2-sol`), optional `thinking` / `baseRef` / `sessionId`, and the filled [templates/brief.md](templates/brief.md) as `prompt`.
  - `dispatch_worker` creates or reuses the isolated worktree (default `../<repo>-worktrees/<branch>`), starts `pi -p --model <model> --session-id <sessionId>` in the background, and returns immediately with `jobId`, `sessionId`, `worktreePath`, `pid`, and `logFile`.
  - Record `jobId`, `sessionId`, and `worktreePath`, then end the turn (or dispatch another worker on disjoint files, or review another PR) without polling. When a worker exits, `worker-result` wakes up this conversation with available usage metrics, its open PR number, and whether it is behind the local `origin/main` ref.
  - Use `list_workers` to inspect active or finished workers and `kill_worker` to terminate a stuck worker (worktree is preserved until `cleanup_worktree` is called explicitly).
- **Zero-extension fallback (`git worktree` + `pi -p`)**: if the extension is not loaded, create the worktree from `origin/main` outside the repo, write the filled [templates/brief.md](templates/brief.md) to a temp file outside the git tree (for example `/tmp/brief-<N>.md`), and run `pi -p` with a deterministic `--session-id` so the session is persisted for rework and `scripts/usage.py`:
  ```sh
  git fetch origin
  git worktree add -b <N>-<slug> "../<repo>-worktrees/<N>-<slug>" origin/main
  (cd "../<repo>-worktrees/<N>-<slug>" && pi -p --model google/gemini-4-hydrogen --session-id "issue-<N>-r1" < /tmp/brief-<N>.md)
  ```
  Record the worktree path and session ID (or session `.jsonl` path under `$PI_CODING_AGENT_DIR/sessions/`). Pass `--thinking` if a task needs a non-default reasoning level. For parallel workers without the extension, run independent `tools.bash(...)` calls concurrently via `codemode` (`Promise.allSettled`), each in its own worktree and with its own `--session-id`; never let two workers share a worktree.

### In Antigravity (`agy`)

| Target model | `TypeName` | `Model` argument | `Workspace` | Use for |
|---|---|---|---|---|
| Gemini 4 Hydrogen | `self` | `flash` (or `hydrogen` if in enum) | `share` | Default. Well-specified work, including moderate desktop work (`flash_lite` is too small for PR delivery) |
| Gemini 4 Neon | `self` | `pro` (or `neon` if in enum; `inherit` when parent is Neon) | `share` | Work that crosses several subsystems, drives a real desktop heavily, or has an ambiguous spec |
| Built-in image model | `image-generator` | `inherit` | `inherit` | Image or asset generation from a brief (saves files and replies with their paths) |
| Gemini 4 Hydrogen or Neon | `research` | `flash` or `pro` | `inherit` | Read-only second opinion on a high-risk PR or codebase survey (sandboxed with no network access; pass local files or a saved diff, not `gh` commands) |

`agy` 1.5's `invoke_subagent` schema still uses legacy tier enum names (`inherit`, `flash_lite`, `flash`, `pro`) and maps `flash` and `pro` via `ModelTierConfig` to the account's fast and strong tiers (Gemini 4 Hydrogen and Neon), rejecting literal `"hydrogen"` or `"neon"` unless `SubagentModelOptions` exposes them in the tool's `Model` enum. Check `invoke_subagent`'s `Model` enum before calling.

- Brief: fill in [templates/brief.md](templates/brief.md) and pass it as `Prompt` to `invoke_subagent` with `Role: "Issue #<N> implementer"`, `TypeName: "self"`, `Model`, and `Workspace: "share"` (`"share"` creates a separate working copy sharing the parent's `.git` store like a git worktree; use `"branch"` only when `.git` storage itself must be cloned separately). `invoke_subagent` runs in the background and returns `conversationId`; record `conversationId` and end the turn (or continue independent work) without polling, since `agy` resumes this conversation automatically when the subagent replies.
- In `agy`, split network commands (`git fetch`, `git push`, `gh`) from sandboxed local build/test commands (`BypassSandbox: false`) with literal prefix-matchable arguments. Dispatch separate `invoke_subagent` calls rather than `run_workflow(parallel(...))`, which cancels every sibling agent if one fails and closes agents on exit so they cannot be resumed for rework.

### Shared dispatch rules

- **Brief invariants**: every brief must keep: branch from `origin/main`; never rebase or force-push; stop and report when the spec is wrong or you are blocked (workers caught about six spec errors this way; two stopped instead of bending a check); no scope expansion; stop every background task and child process before reporting (a forgotten `log stream` once ran 17 hours); report in the fixed structure.
- **No report question that needs an extra run.** Ask only what the code or the acceptance output answers. A check worth running becomes a named acceptance item in the issue (a test with its expected result); anything else the orchestrator checks in review (Review steps 4–5). Implementers add no verification runs beyond the acceptance and say in Deviations what they could not check (two report questions once cost 13 minutes of scratch UI tests and screenshots).
- **Parallel only on disjoint files.** Tell each parallel implementer which files belong to the other and exactly where shared registrations go (a separate file each, one call line at an agreed spot). Machine-wide resources (a desktop test lock, the installed app) run one at a time.
- When the user is at the machine, ask before runs that take over the screen, or batch them for when they leave. Never repeat a run whose result cannot differ.
- Never perform an action an implementer was refused by a permission or sandbox check (screenshots, input events, permission changes, denied network or file access); surface it to the user.

## Review

In order:

1. Read the report and the PR's Acceptance and Deviations.
2. Check out `<N>-<slug>` (or a temporary worktree). If `main` moved, use `sync_pr_branch(jobId=...)` (or pass `worktreePath` or `branch`) to fetch, merge `origin/main` without rebasing, and push. The tool reports the resulting SHA or aborts and lists conflicting files. Resolve conflicts that need no decision yourself; send conflicts that need a choice back to the implementer.
3. **Re-run every acceptance command yourself on the merged result**, then switch the orchestrator workspace back to `main`. In the first project all three defects were found this way, while every implementer report said "all pass".
4. Spot-check the key diffs (`gh pr diff <PR> --name-only`, then the risky files only).
5. UI: implementers cannot see the screen. Look yourself at a capture of the app's own window, not the whole desktop.
6. Leftover tasks and processes: check `ps -axo pid,ppid,etime,command` (and `manage_task(Action="list")` in `agy`); stop what the implementer left running.
7. Each deviation: accept with a reason, or send back. A deviation caused by a wrong spec is the orchestrator's error; say so.
8. Post a review comment ([templates/review.md](templates/review.md)): commit, evidence, verdict.

In Pi, start `watch_pr(prNumber=..., commitSha=...)` on the reviewed head and continue other work. It returns a watch ID immediately and wakes the session with `pr-gate-result`. CI and Codex are both watched by default; set `requestCodexReview=true` to post `@codex review` when a new round needs it. Rewatching the same SHA does not spend a round; by default the session tracks up to two distinct heads per PR. A settled watch with findings is not approval. If the head changes, start a new watch for the new SHA.

**Rework.** Write a precise defect brief: what failed, the command and its output, what is asked. Run [scripts/usage.py](scripts/usage.py) on the implementer's session ID or `.jsonl` path (`<conversationId>` in `agy`, `<session-id>` or session file in `pi`) to check `last_context_tokens`:

- If its context is still small, resume the implementer:
  - In `pi`: call `resume_worker(jobId="<jobId>", message="<defect brief>")` (or pass `sessionId` and `worktreePath` directly); fallback without the extension: `(cd "<worktree>" && pi --session "<session-id-or-path>" -p "<defect brief>")`.
  - In `agy`: `send_message(Recipient="<conversationId>", Message="<defect brief>")`.
- Otherwise, dispatch a fresh implementer with the defect brief and the PR branch, since a resumed large context is re-read on every turn:
  - In `pi`: call `dispatch_worker` targeting the existing PR `worktreePath` and `branch` with a fresh `sessionId` (for example `<repo>-issue-<N>-r2`) after `git fetch origin` and fast-forwarding if needed; fallback without the extension: run `pi -p --session-id "issue-<N>-r2"` in the PR worktree.
  - In `agy`: dispatch a fresh `invoke_subagent`; once the superseded subagent's commits are confirmed on `origin`, run `manage_subagents(Action="kill", ConversationIds=["<oldConversationId>"])` to delete its `share`/`branch` workspace (`transcript.jsonl` is preserved).

If rework keeps failing, ask the user before writing the code yourself.

## Merge

- In Pi, once acceptance and the PR gates pass on the current head, use `finalize_pr(prNumber=..., expectedHeadSha=..., jobIds=[...])` (or pass `sessionIds`). `expectedHeadSha` verifies the live PR head matches the expected/accepted commit SHA before merging (and defaults to the last `watch_pr` accepted SHA for that PR when available). It fills available Delivery record metrics without overwriting manual entries, optionally posts `reviewBody`, confirms the merge, then updates local `main` and cleans up safe local worktrees and branches. By default it squash-merges, deletes the branch, and pulls `main`.
- For manual delivery after an "accepted" review, merge with a method the repository allows. Before the first merge check `gh api repos/<owner>/<repo> --jq '{squash:.allow_squash_merge,merge:.allow_merge_commit,rebase:.allow_rebase_merge}'`. Use the method the project's `AGENTS.md` names; otherwise squash if allowed, else a merge commit (`gh pr merge --merge`).
- Run `python3 <skill-dir>/scripts/usage.py <session-or-conversation-id> [...]` (pass every implementer session used for the PR; add `--pi-agent-dir <dir>` for Pi if not using `$PI_CODING_AGENT_DIR` / default locations, or `--app-data-dir <appDataDir>` for `agy`) and fill the delivery record in the PR body: resolved implementer model(s) from the session log (such as `gemini-4-hydrogen`, `gpt-6.2-sol`, or `gemini-4-neon`, not tier aliases), total tokens and tool calls, rework rounds, dispatch-to-merge time (with implementation duration from the script), defects found in review and in acceptance.
- Clean up the implementer workspace after the PR is merged (never before its work is pushed or merged):
  - In `pi`: call `cleanup_worktree(jobId="<jobId>", deleteBranch=true)` (or `worktreePath`); fallback without the extension: `git worktree remove "<worktree>"` (and delete any temporary brief file).
  - In `agy`: `manage_subagents(Action="kill", ConversationIds=[...])`.

## Release

1. On the exact commit to tag: unit tests and the release build.
2. Heavy acceptance (desktop, end to end) only if code changed since its last full pass on `main` or on a merged PR result; a docs-only delta needs no re-run.
3. Tag and publish (a pre-release while unfinished), then download the published artifact again and verify it (checksum, signature, contents).
4. Post the status comment on the tracking issue.

## Metrics

Per PR in the delivery record; per milestone in the status comment (run [scripts/usage.py](scripts/usage.py) on the milestone's implementer sessions and the orchestrator's own session: `$PI_SESSION_FILE` or `$PI_SESSION_ID` in `pi`, or `Conversation ID` in `agy`): tokens (and optional API list-price equivalent) per PR by model, rework rate, escaped defects (found after merge), orchestrator share of tokens/cost (target below 30%).

Baseline from the first project (32 PRs, API list-price equivalents): fast-tier workers averaged about $0.15 per task with no visible quality gap on well-specified tasks; mid-tier about $6 per task; the hardest task with two rework rounds about $27. Total $122, orchestrator $54 (44%) of it; running the same worker tokens on the top-tier model would have made it $195.
