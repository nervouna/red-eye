import SwiftUI

struct MenuButton<Target> {
    let title: String
    let alternateTitle: (@MainActor (Target) -> String?)?
    let enabled: @MainActor (Target) -> Bool
    let action: @MainActor (Target) -> Void

    init(_ title: String, alternateTitle: (@MainActor (Target) -> String?)? = nil,
         enabled: @escaping @MainActor (Target) -> Bool = { _ in true }, action: @escaping @MainActor (Target) -> Void) {
        self.title = title
        self.alternateTitle = alternateTitle
        self.enabled = enabled
        self.action = action
    }
}

struct MenuButtons<Target>: View {
    private let buttons: [MenuButton<Target>]
    private let resolve: @MainActor () -> Target?

    init(_ buttons: [MenuButton<Target>], resolve: @escaping @MainActor () -> Target?) {
        self.buttons = buttons
        self.resolve = resolve
    }

    init(_ buttons: [MenuButton<WindowState>], window: WindowState?) where Target == WindowState {
        self.init(buttons) { [weak window] in window }
    }

    var body: some View {
        let target = resolve()
        let rows = buttons.map { button in
            let alternateTitle = target.flatMap { button.alternateTitle?($0) }
            return Row(button: button, title: alternateTitle ?? button.title, enabled: target.map(button.enabled) == true)
        }
        ForEach(rows) { row in
            Button(row.title) {
                guard let target = resolve(), row.button.enabled(target) else { return }
                row.button.action(target)
            }
            .disabled(!row.enabled)
        }
    }

    private struct Row: Identifiable {
        let button: MenuButton<Target>
        let title: String
        let enabled: Bool

        var id: String { button.title }
    }
}