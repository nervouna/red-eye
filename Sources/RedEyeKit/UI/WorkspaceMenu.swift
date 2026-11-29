import AppKit
import SwiftUI

struct WorkspaceMenu: View {
    let window: WindowState?

    var body: some View {
        MenuButtons(Self.workspaceActions) { [weak window] in window.map(WorkspaceSelection.init) }
        Divider()
        Menu("Git Commits") { MenuButtons(Self.gitActions, window: window) }
        Menu("Pull Requests") { MenuButtons(Self.pullRequestActions, window: window) }
    }

    private struct WorkspaceSelection {
        let window: WindowState
        let exists: Bool

        @MainActor init(window: WindowState) {
            self.window = window
            exists = window.workspaceExists
        }
    }

    private static let workspaceActions: [MenuButton<WorkspaceSelection>] = [
        MenuButton("Choose Folder…", enabled: { $0.window.canChooseWorkspace }) { $0.window.chooseWorkspace() },
        MenuButton("Locate Missing Folder…", enabled: { selection in
            selection.window.selectedWorkspacePath != nil && !selection.exists && selection.window.session.controls.sessionFile != nil
        }) {
            if let file = $0.window.session.controls.sessionFile { $0.window.forkInAnotherDirectory(file: file, locating: true) }
        },
        MenuButton("Copy Path", enabled: { $0.window.selectedWorkspacePath != nil }) {
            if let path = $0.window.selectedWorkspacePath { copyToPasteboard(path) }
        },
        MenuButton("Reveal in Finder", enabled: { $0.exists }) {
            if let directory = $0.window.session.controls.workingDirectory { NSWorkspace.shared.activateFileViewerSelecting([directory]) }
        },
        MenuButton("Open Repository", enabled: { $0.window.presentedInspector?.repository != nil }) { $0.window.openRepository() }
    ]

    private static let gitActions: [MenuButton<WindowState>] = [
        MenuButton("Show Recent Commits") { $0.revealInspector(.git) },
        MenuButton("Refresh Git Commits", enabled: { $0.inspectorContext != nil }) { $0.refreshGitFromMenu() },
        MenuButton("Load More", enabled: { $0.presentedInspector?.canLoadMore == true }) { $0.refreshGitFromMenu(more: true) },
        MenuButton("Copy Selected SHA", enabled: { $0.presentedInspector?.selectedCommit != nil }) {
            if let commit = $0.presentedInspector?.selectedCommit { copyToPasteboard(commit.sha) }
        },
        MenuButton("Open Selected Commit", enabled: { $0.presentedInspector?.selectedCommit?.commitURL != nil }) {
            if let url = $0.presentedInspector?.selectedCommit?.commitURL { openSafeHTTPS(url) }
        }
    ]

    private static let pullRequestActions: [MenuButton<WindowState>] = [
        MenuButton("Show Pull Requests") { $0.revealInspector(.pullRequests) },
        MenuButton("Look Up Pull Requests", enabled: { $0.inspectorContext != nil }) { $0.lookupPullRequestsFromMenu() },
        MenuButton("Open Selected Pull Request", enabled: { $0.presentedInspector?.selectedPR?.url?.scheme == "https" }) {
            if let url = $0.presentedInspector?.selectedPR?.url { openSafeHTTPS(url) }
        }
    ]
}
