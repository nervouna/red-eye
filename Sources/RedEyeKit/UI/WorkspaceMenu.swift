import AppKit

extension NativeCommandMenus {
    func makeWorkspaceMenu() -> NSMenu {
        let menu = NSMenu(title: "Workspace")
        add("Choose Folder…", to: menu, enabled: { $0.canChooseWorkspace }) { $0.chooseWorkspace() }
        add("Locate Missing Folder…", to: menu, enabled: { window in
            window.selectedWorkspacePath != nil && !window.workspaceExists && window.session.controls.sessionFile != nil
        }) { window in
            if let file = window.session.controls.sessionFile { window.forkInAnotherDirectory(file: file, locating: true) }
        }
        add("Copy Path", to: menu, enabled: { $0.selectedWorkspacePath != nil }) {
            if let path = $0.selectedWorkspacePath { copyToPasteboard(path) }
        }
        add("Reveal in Finder", to: menu, enabled: { $0.workspaceExists }) {
            if let directory = $0.session.controls.workingDirectory { NSWorkspace.shared.activateFileViewerSelecting([directory]) }
        }
        add("Open Repository", to: menu, enabled: { $0.presentedInspector?.repository != nil }) { $0.openRepository() }
        menu.addItem(.separator())
        addGitCommands(to: submenu("Git Commits", in: menu))
        addPullRequestCommands(to: submenu("Pull Requests", in: menu))
        return menu
    }

    private func addGitCommands(to menu: NSMenu) {
        add("Show Recent Commits", to: menu) { $0.revealInspector(.git) }
        add("Refresh Git Commits", to: menu, enabled: { $0.inspectorContext != nil }) { $0.refreshGitFromMenu() }
        add("Load More", to: menu, enabled: { $0.presentedInspector?.canLoadMore == true }) { $0.refreshGitFromMenu(more: true) }
        add("Copy Selected SHA", to: menu, enabled: { $0.presentedInspector?.selectedCommit != nil }) {
            if let commit = $0.presentedInspector?.selectedCommit { copyToPasteboard(commit.sha) }
        }
        add("Open Selected Commit", to: menu, enabled: { $0.presentedInspector?.selectedCommit?.commitURL != nil }) {
            if let url = $0.presentedInspector?.selectedCommit?.commitURL { openSafeHTTPS(url) }
        }
    }

    private func addPullRequestCommands(to menu: NSMenu) {
        add("Show Pull Requests", to: menu) { $0.revealInspector(.pullRequests) }
        add("Look Up Pull Requests", to: menu, enabled: { $0.inspectorContext != nil }) { $0.lookupPullRequestsFromMenu() }
        add("Open Selected Pull Request", to: menu, enabled: { $0.presentedInspector?.selectedPR?.url?.scheme == "https" }) {
            if let url = $0.presentedInspector?.selectedPR?.url { openSafeHTTPS(url) }
        }
    }
}
