import AppKit

/// Hosts a plugin's UI view (from `PluginUIPresenter`) in a plain floating window — matching how
/// real hosts show plugin UIs, as a separate window rather than embedded in the main SwiftUI view.
@MainActor
final class PluginWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    var isShowing: Bool { window != nil }

    func show(view: NSView, title: String) {
        let size = naturalSize(of: view)

        if let window {
            window.contentView = view
            window.title = title
            window.setContentSize(size)
            window.makeKeyAndOrderFront(nil)
            return
        }

        // Not .resizable: plugin UIs (custom or the generic fallback) come with a fixed size
        // they set themselves, not a layout that makes sense to stretch — matching how plugin
        // windows behave in real hosts.
        let newWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = title
        newWindow.contentView = view
        newWindow.center()
        newWindow.delegate = self
        // Programmatically-created windows default to isReleasedWhenClosed = true, meaning
        // AppKit releases its own strong reference to the window when it closes. Since this
        // controller also holds a strong reference (`window`, below), that's a double release —
        // AppKit's own dealloc racing this class's — which crashes later, during unrelated
        // cleanup, not at the obvious point of misuse.
        newWindow.isReleasedWhenClosed = false
        newWindow.makeKeyAndOrderFront(nil)
        window = newWindow
    }

    /// Custom AU plugin views conventionally come with a fixed `frame` size set directly by the
    /// plugin's own factory (they predate, and mostly don't use, Auto Layout), so that's checked
    /// first; `fittingSize` (an Auto Layout concept) is what actually has a real value for
    /// AUGenericView, the fallback path. A fixed default only applies if neither has anything.
    private func naturalSize(of view: NSView) -> NSSize {
        if view.frame.width > 0, view.frame.height > 0 {
            return view.frame.size
        }
        if view.fittingSize.width > 0, view.fittingSize.height > 0 {
            return view.fittingSize
        }
        return NSSize(width: 480, height: 320)
    }

    func close() {
        window?.close()
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}
