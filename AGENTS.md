# Working on Red Eye

- Use SwiftUI and Foundation for the macOS client. Run the user's installed `pi --mode rpc`; leave agent execution, credentials and session files with Pi.
- Let the user type before scanning history. Start a Pi worker only on an explicit send or resume.
- Never automatically resend a state-changing command after losing its reply.

## Read for the task

- Worker lifecycle, RPC and performance budgets: [architecture](docs/architecture.md).
- Layout, interaction and menu commands: [UI design](docs/ui-design.md).
- Pi compatibility: [1.7.0 feature scope](docs/feature-scope.md). For flags, settings or shortcuts, consult the [controls inventory](docs/pi-1.7.0-controls.md).

Update the spec that owns a decision and link to it elsewhere. Discuss changes in Chinese; write code and repository documents in English.

## Workflow

Red Eye is developed with the [orchestrate](.agents/skills/orchestrate/SKILL.md) skill.

Ownership: the orchestrator owns this repository's codebase, architecture, product/technical decisions and ongoing maintenance. The user acts as product requester and should not be interrupted for implementation or design choices; any task requiring human action (OS permissions, signing, cold-boot/Gatekeeper checks, releases or repo visibility) is tracked in a dedicated issue without blocking development.

Orchestrator standing grants: push, create issues and comments, dispatch without showing each spec and merge accepted pull requests. Ask the user before tagging or publishing releases, making the repository public or taking any action outside these grants.

PR review gate: before merging any PR, check automated Codex review comments (\`chatgpt-codex-connector[bot]\`) on the PR and fix valid P1/P2 findings first.

## Verification

Run the static lint gate, Swift package build, unit tests, and `.app` bundle builder:

- `./scripts/lint.sh`
- `swift build`
- `swift test`
- `./scripts/build-app.sh --configuration release`

For documentation changes, render the Markdown and check relative links and heading anchors. Report the checks you ran. GUI performance budgets are targets, not measured results.
