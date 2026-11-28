# Red Eye

Red Eye is a planned native macOS app for the Pi coding agent. It will use your existing Pi installation, with the same tools, extensions, credentials and saved conversations. This repository contains the design; there is no app to build or install yet.

The [window sketch](docs/ui-design.md#1-window-layout) shows the conversation between two optional sidebars: history on the left, workspace, Git and context details on the right. You can draft a message without starting Pi. Red Eye will start it when you send the first message or resume a saved conversation.

The [architecture](docs/architecture.md#performance-acceptance) sets launch time and idle memory targets. The [Pi 1.7.0 support plan](docs/feature-scope.md) lists which actions need the terminal.
