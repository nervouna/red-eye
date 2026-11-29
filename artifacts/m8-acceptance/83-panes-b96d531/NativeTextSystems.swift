import AppKit

@main @MainActor
struct NativeTextSystems {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        let size = NSRect(x: 0, y: 0, width: 740, height: 44)
        let defaultEditor = NSTextView(frame: size)
        let explicit = NSTextView(usingTextLayoutManager: true)
        for (name, view) in [("default", defaultEditor), ("requested-modern", explicit)] {
            print(name, "fresh TextKit 2:", view.textLayoutManager != nil)
            view.isRichText = false
            view.allowsUndo = true
            view.font = .systemFont(ofSize: 14)
            view.textContainer?.widthTracksTextView = true
            print(name, "after production container settings:", view.textLayoutManager != nil)
            let manager = view.layoutManager
            if let container = view.textContainer { manager?.ensureLayout(for: container) }
            print(name, "after legacy measurement:", view.textLayoutManager != nil, "legacy available:", manager != nil)
        }
    }
}
