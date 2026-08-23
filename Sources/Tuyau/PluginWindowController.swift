import AppKit

/// Hosts a plugin's UI view (from `PluginUIPresenter`) in a plain floating window — matching how
/// real hosts show plugin UIs, as a separate window rather than embedded in the main SwiftUI view.
@MainActor
final class PluginWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    /// Some plugins (e.g. ValhallaFutureVerb) resize their own view at runtime — in response to a
    /// preset change, an expandable panel, etc. — after the window has already been sized for
    /// their original frame. Observing frameDidChange and following it is how real hosts keep the
    /// window matching the plugin's actual content instead of leaving stale blank space.
    private weak var observedView: NSView?

    var isShowing: Bool { window != nil }

    /// "Pin Plugin Window" from the menu-bar context menu: keeps the window afloat above other
    /// apps' windows (instead of macOS's normal behavior of letting it fall behind whatever you
    /// click next) so you can keep tweaking a plugin's controls while working in other apps.
    var isPinned: Bool = false {
        didSet { applyPinnedState() }
    }

    func show(view: NSView, title: String) {
        let size = naturalSize(of: view)
        observeFrameChanges(of: view)

        if let window {
            window.contentView = view
            window.title = title
            window.setContentSize(size)
            window.makeKeyAndOrderFront(nil)
            return
        }

        // Not .resizable: plugin UIs (custom or the generic fallback) come with a fixed size
        // they set themselves, not a layout that makes sense to stretch — matching how plugin
        // windows behave in real hosts. (They can still resize themselves; see the frame
        // observer above — this just blocks the user from dragging the window's edges.)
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
        // Normal windows already default to staying visible (not hiding) when the app
        // deactivates — what actually happens on click-away is they fall behind whatever you
        // clicked, since they share the same window level as everything else. isPinned (below)
        // is what actually keeps this on top; this is just belt-and-suspenders.
        newWindow.hidesOnDeactivate = false
        newWindow.makeKeyAndOrderFront(nil)
        window = newWindow
        applyPinnedState()
    }

    private func applyPinnedState() {
        window?.level = isPinned ? .floating : .normal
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

    private func observeFrameChanges(of view: NSView) {
        stopObservingFrameChanges()
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(viewFrameDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: view
        )
        observedView = view
    }

    private func stopObservingFrameChanges() {
        guard let observedView else { return }
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: observedView)
        self.observedView = nil
    }

    @objc private func viewFrameDidChange(_ notification: Notification) {
        guard let view = notification.object as? NSView else { return }
        window?.setContentSize(view.frame.size)
    }

    func close() {
        stopObservingFrameChanges()
        window?.close()
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        stopObservingFrameChanges()
        window = nil
    }
}
