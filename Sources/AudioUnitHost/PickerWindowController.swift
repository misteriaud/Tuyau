import AppKit
import SwiftUI

/// Hosts `PluginPickerView` in a plain window, shown from the menu-bar icon when nothing is
/// currently loaded — same window-management pattern as `PluginWindowController`.
@MainActor
final class PickerWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let coordinator: AppCoordinator

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)

        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hostingView = NSHostingView(
            rootView: PluginPickerView(coordinator: coordinator, onLoaded: { [weak self] in self?.close() })
        )

        // Fixed, explicit size rather than deriving it from the view: a freshly-constructed
        // NSHostingView reports frame == .zero before it's ever laid out in a window, unlike a
        // real AU plugin's NSView (which sets its own frame directly) — see
        // PluginWindowController.naturalSize, which this deliberately does not reuse.
        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 340),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "AudioUnitHost"
        newWindow.contentView = hostingView
        newWindow.center()
        newWindow.delegate = self
        newWindow.isReleasedWhenClosed = false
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
