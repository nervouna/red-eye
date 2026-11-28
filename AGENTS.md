# Working on Red Eye

- Use SwiftUI and Foundation for the macOS client. Run the user's installed `pi --mode rpc`; leave agent execution, credentials and session files with Pi.
- Let the user type before scanning history. Start a Pi worker only on an explicit send or resume.
- Never automatically resend a state-changing command after losing its reply.

## Read for the task

- Worker lifecycle, RPC and performance budgets: [architecture](docs/architecture.md).
- Layout, interaction and menu commands: [UI design](docs/ui-design.md).
- Pi compatibility: [1.7.0 feature scope](docs/feature-scope.md). For flags, settings or shortcuts, consult the [controls inventory](docs/pi-1.7.0-controls.md).

Update the spec that owns a decision and link to it elsewhere. Discuss changes in Chinese; write code and repository documents in English.

## Verification

There is no app build or test target yet. For documentation changes, render the Markdown and check relative links and heading anchors. Report the checks you ran. GUI performance budgets are targets, not measured results.
