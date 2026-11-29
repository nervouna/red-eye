import AppKit
import SwiftUI

@main
struct EditorControl: App {
    var body: some Scene {
        WindowGroup("Editor Control", id: "main") {
            VStack {
                Spacer()
                NativeEditor()
                    .frame(maxWidth: 760)
                    .frame(height: 44)
                    .padding(16)
            }
            .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
    }
}

private struct NativeEditor: NSViewRepresentable {
    func makeNSView(context: Context) -> EditorScrollView {
        let scrollView = EditorScrollView()
        let editor = NSTextView(frame: scrollView.contentView.bounds)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.font = .systemFont(ofSize: 14)
        editor.drawsBackground = false
        editor.textContainerInset = NSSize(width: 2, height: 6)
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel("Message composer")
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = editor
        return scrollView
    }

    func updateNSView(_ scrollView: EditorScrollView, context: Context) {}
}

private final class EditorScrollView: NSScrollView {
    private static var didReport = false
    private weak var attachedWindow: NSWindow?
    private var didFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window !== attachedWindow else { return }
        if let attachedWindow {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: attachedWindow)
        }
        attachedWindow = window
        didFocus = false
        guard let window else { return }
#if OMIT_RESTORE_BITMAP
        window.disableSnapshotRestoration()
#endif
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: window
        )
        windowBecameKey()
    }

    @objc private func windowBecameKey() {
        DispatchQueue.main.async { [weak self] in self?.focusAndReport() }
    }

    private func focusAndReport() {
        guard !didFocus, let window, window.isVisible,
              let editor = documentView as? NSTextView, editor.isEditable, !editor.visibleRect.isEmpty,
              window.makeFirstResponder(editor), window.firstResponder === editor else { return }
        didFocus = true
        guard !Self.didReport,
              let path = ProcessInfo.processInfo.environment["REDEYE_LAUNCH_READY_FILE"], !path.isEmpty else { return }
        Self.didReport = true
        let timestamp = String(format: "%.6f", Date().timeIntervalSince1970)
        try? Data(timestamp.utf8).write(to: URL(fileURLWithPath: path), options: [.atomic])
    }
}
