---
name: orchestrate
description: >-
  Run a project as orchestrator through GitHub in Antigravity (`agy`). The
  orchestrator (Gemini 4 Carbon or Neon) plans milestones as issues, writes
  each issue as a spec, dispatches isolated Gemini 4 Hydrogen or Neon
  subagents (`invoke_subagent`, `Workspace: "share"`) to implement and open
  PRs, reviews by re-running the acceptance commands, merges and releases; the
  user only files issues and makes product decisions. Use when the user asks
  for this mode (你只负责规划派活审核、你当总包/编排者、用 issue 追踪里程碑通过 PR 交付、子代理写代码你来审;
  orchestrate subagents through issues and PRs, act as orchestrator) or when a
  project's `AGENTS.md` says it is developed with this skill. Not for ordinary
  coding in a session, one-off subagent tasks, scripted fan-outs
  (`run_workflow`), or shared-board swarms (`/swarm`).
---

# orchestrate: plan, dispatch, review, merge through GitHub

**Roles.** The user files issues, makes product decisions and owns everything outside the standing grants. The orchestrator (this conversation, typically Gemini 4 Carbon or Neon, or `agy` `Orchestrator` mode) plans, writes specs, dispatches, reviews, merges and releases; it writes no implementation code. Implementers are Antigravity subagents (`invoke_subagent` with `TypeName: "self"`, `Workspace: "share"`), running Gemini 4 Hydrogen by default or Gemini 4 Neon for complex work, one per issue, each delivering one PR.

**State lives in GitHub and the repo**: milestones, issues (specs), PRs (delivery records), review comments, `AGENTS.md`. Nothing that matters lives only in a conversation.

Templates and helpers (relative to this `SKILL.md`): [templates/issue.md](templates/issue.md), [templates/brief.md](templates/brief.md), [templates/review.md](templates/review.md), [templates/pull_request_template.md](templates/pull_request_template.md), [scripts/usage.py](scripts/usage.py).

## Setup (once per project)

1. **Grants.** Ask which standing permissions the user gives for this repo, explicitly: push, create issues and comments, dispatch without showing each spec, merge, tag and publish releases (for example only while the repo is private). Record them in `AGENTS.md` (or `.agents/rules/` if kept separate from contributor docs) so later conversations and subagents see them. Without a grant, show and ask. Making a repo public stays with the user.
2. **Repo docs.** `AGENTS.md` holds what implementers need about this project only (architecture, build and test commands, environment findings, project rules) and one line saying it is developed with the `orchestrate` skill. Copy [templates/pull_request_template.md](templates/pull_request_template.md) to `.github/pull_request_template.md`.
3. **Manual steps and sandbox permissions first.** Before the user leaves, list and get done every step that needs them at the machine: `gh auth status`, `agy` `/settings` permission grants and command/network allowlists for `git` and `gh` (standard sandbox mode has no network access, and an unapproved `BypassSandbox` prompt blocks background subagents), OS permission grants, keychain prompts, signing setup, logins. Check that the environment can run the tests (a locked screen blocks desktop tests: implementers open draft PRs with those items marked pending, and they are run later).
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

| Target model | `TypeName` | `Model` argument | `Workspace` | Use for |
|---|---|---|---|---|
| Gemini 4 Hydrogen | `self` | `flash` (or `hydrogen` if in enum) | `share` | Default. Well-specified work, including moderate desktop work (`flash_lite` is too small for PR delivery) |
| Gemini 4 Neon | `self` | `pro` (or `neon` if in enum; `inherit` when parent is Neon) | `share` | Work that crosses several subsystems, drives a real desktop heavily, or has an ambiguous spec |
| Built-in image model | `image-generator` | `inherit` | `inherit` | Image or asset generation from a brief (saves files and replies with their paths) |
| Gemini 4 Hydrogen or Neon | `research` | `flash` or `pro` | `inherit` | Read-only second opinion on a high-risk PR or codebase survey (sandboxed with no network access; pass local files or a saved diff, not `gh` commands) |

`agy` 1.5's `invoke_subagent` schema still uses legacy tier enum names (`inherit`, `flash_lite`, `flash`, `pro`) and maps `flash` and `pro` via `ModelTierConfig` to the account's fast and strong tiers (Gemini 4 Hydrogen and Neon), rejecting literal `"hydrogen"` or `"neon"` unless `SubagentModelOptions` exposes them in the tool's `Model` enum. Check `invoke_subagent`'s `Model` enum before calling.

- Brief: fill in [templates/brief.md](templates/brief.md) and pass it as `Prompt` to `invoke_subagent` with `Role: "Issue #<N> implementer"`, `TypeName: "self"`, `Model`, and `Workspace: "share"` (`"share"` creates a separate working copy sharing the parent's `.git` store like a git worktree; use `"branch"` only when `.git` storage itself must be cloned separately). `invoke_subagent` runs in the background and returns `conversationId`; record `conversationId` and end the turn (or continue independent work) without polling — `agy` resumes this conversation automatically when the subagent replies. It must keep: branch from `origin/main`; never rebase or force-push; split network commands (`git fetch`, `git push`, `gh`) from sandboxed local build/test commands (`BypassSandbox: false`) with literal prefix-matchable arguments; stop and report when the spec is wrong or you are blocked (workers caught about six spec errors this way; two stopped instead of bending a check); no scope expansion; stop every background task (`manage_task`) and child process before reporting (a forgotten `log stream` once ran 17 hours); report in the fixed structure.
- **No report question that needs an extra run.** Ask only what the code or the acceptance output answers. A check worth running becomes a named acceptance item in the issue (a test with its expected result); anything else the orchestrator checks in review (Review steps 4–5). Implementers add no verification runs beyond the acceptance and say in Deviations what they could not check (two report questions once cost 13 minutes of scratch UI tests and screenshots).
- **Parallel only on disjoint files.** Dispatch separate `invoke_subagent` calls rather than `run_workflow(parallel(...))`, which cancels every sibling agent if one fails and closes agents on exit so they cannot be resumed for rework. Tell each parallel implementer which files belong to the other and exactly where shared registrations go (a separate file each, one call line at an agreed spot). Machine-wide resources (a desktop test lock, the installed app) run one at a time.
- When the user is at the machine, ask before runs that take over the screen, or batch them for when they leave. Never repeat a run whose result cannot differ.
- Never perform an action an implementer was refused by a permission or sandbox check (screenshots, input events, permission changes, denied network or file access); surface it to the user.

## Review

In order:

1. Read the report and the PR's Acceptance and Deviations.
2. Check out `<N>-<slug>` (or a temporary worktree). If `main` moved, merge `main` into the PR branch (never rebase). Conflicts that need no decision (keep both sides, combine docs): resolve yourself in that merge commit and push. Conflicts that need a choice: back to an implementer.
3. **Re-run every acceptance command yourself on the merged result**, then switch the orchestrator workspace back to `main`. In the first project all three defects were found this way, while every implementer report said "all pass".
4. Spot-check the key diffs (`gh pr diff <PR> --name-only`, then the risky files only).
5. UI: implementers cannot see the screen. Look yourself at a capture of the app's own window, not the whole desktop.
6. Leftover tasks and processes: check `manage_task(Action="list")` and `ps -axo pid,ppid,etime,command`; stop what the implementer left running.
7. Each deviation: accept with a reason, or send back. A deviation caused by a wrong spec is the orchestrator's error; say so.
8. Post a review comment ([templates/review.md](templates/review.md)): commit, evidence, verdict.

**Rework.** Write a precise defect brief: what failed, the command and its output, what is asked. Run [scripts/usage.py](scripts/usage.py) on `<conversationId>` to check `last_context_tokens`: resume the implementer with `send_message(Recipient="<conversationId>", Message="<defect brief>")` if its context is still small; otherwise dispatch a fresh `invoke_subagent` with the defect brief and the PR branch, since a resumed large context is re-read on every turn. Once a superseded subagent's commits are confirmed on `origin`, run `manage_subagents(Action="kill", ConversationIds=["<oldConversationId>"])` to delete its `share`/`branch` workspace (`transcript.jsonl` is preserved). If rework keeps failing, ask the user before writing the code yourself.

## Merge

- After an "accepted" review, merge with a method the repository allows. Before the first merge check `gh api repos/<owner>/<repo> --jq '{squash:.allow_squash_merge,merge:.allow_merge_commit,rebase:.allow_rebase_merge}'`. Use the method the project's `AGENTS.md` names; otherwise squash if allowed, else a merge commit (`gh pr merge --merge`).
- Run `python3 <skill-dir>/scripts/usage.py <conversationId> [...]` (pass every implementer `conversationId` used for the PR, adding `--app-data-dir <appDataDir>` if needed) and fill the delivery record in the PR body: resolved implementer model(s) from `transcript.jsonl` (such as Gemini 4 Hydrogen or Neon, not the `flash`/`pro` tier alias), total tokens and tool calls, rework rounds, dispatch-to-merge time (with implementation duration from the script), defects found in review and in acceptance.
- After the PR is merged, run `manage_subagents(Action="kill", ConversationIds=[...])` to clean up the implementer workspace. Never `kill` a subagent before its work is pushed or merged.

## Release

1. On the exact commit to tag: unit tests and the release build.
2. Heavy acceptance (desktop, end to end) only if code changed since its last full pass on `main` or on a merged PR result; a docs-only delta needs no re-run.
3. Tag and publish (a pre-release while unfinished), then download the published artifact again and verify it (checksum, signature, contents).
4. Post the status comment on the tracking issue.

## Metrics

Per PR in the delivery record; per milestone in the status comment (run [scripts/usage.py](scripts/usage.py) on the milestone's implementer `conversationId`s and the orchestrator's own `Conversation ID`): tokens (and optional API list-price equivalent) per PR by model, rework rate, escaped defects (found after merge), orchestrator share of tokens/cost (target below 30%).

Baseline from the first project (32 PRs, API list-price equivalents): fast-tier workers averaged about $0.15 per task with no visible quality gap on well-specified tasks; mid-tier about $6 per task; the hardest task with two rework rounds about $27. Total $122, orchestrator $54 (44%) of it; running the same worker tokens on the top-tier model would have made it $195.
