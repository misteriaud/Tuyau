import AppKit

/// Hosts a plugin's UI view (from `PluginUIPresenter`) in a plain floating window — matching how
/// real hosts show plugin UIs, as a separate window rather than embedded in the main SwiftUI view.
@MainActor
final class PluginWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    var isShowing: Bool { window != nil }

    func show(view: NSView, title: String) {
        if let window {
            window.contentView = view
            window.title = title
            window.makeKeyAndOrderFront(nil)
            return
        }

        let size = view.fittingSize.width > 0 && view.fittingSize.height > 0
            ? view.fittingSize
            : NSSize(width: 480, height: 320)

        let newWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = title
        newWindow.contentView = view
        newWindow.center()
        newWindow.delegate = self
        newWindow.makeKeyAndOrderFront(nil)
        window = newWindow
    }

    func close() {
        window?.close()
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}
