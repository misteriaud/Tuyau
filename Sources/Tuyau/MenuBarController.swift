import AppKit

/// Owns the single menu-bar status item. Left-click routes to either the plugin picker (nothing
/// loaded) or straight to the running plugin's UI (something loaded); right-click shows a context
/// menu with "Unload Plugin". Deliberately built on raw `NSStatusItem` rather than SwiftUI's
/// `MenuBarExtra`, which has no supported way to give left- and right-click different behavior on
/// the same item (`.menu` style shows its menu on any click; `.window` style has no independent
/// right-click affordance at all).
@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let coordinator: AppCoordinator
    private var pickerWindowController: PickerWindowController?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Tuyau")
            button.target = self
            button.action = #selector(statusItemClicked)
            // NSStatusBarButton only sends on left-click by default.
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else { return }

        if event.type == .rightMouseUp {
            showContextMenu()
        } else if coordinator.loadedPlugin != nil {
            // Same toggle the "toggle plugin window" keyboard shortcut uses.
            coordinator.toggleShowHidePluginWindow()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            showPicker()
        }
    }

    private func showPicker() {
        let controller = pickerWindowController ?? PickerWindowController(coordinator: coordinator)
        pickerWindowController = controller
        controller.show()
    }

    private func showContextMenu() {
        let menu = NSMenu()

        let unloadItem = NSMenuItem(title: "Unload Plugin", action: #selector(unloadPlugin), keyEquivalent: "")
        unloadItem.target = self
        unloadItem.isEnabled = coordinator.loadedPlugin != nil
        menu.addItem(unloadItem)

        let pinItem = NSMenuItem(title: "Pin Plugin Window", action: #selector(togglePinPluginWindow), keyEquivalent: "")
        pinItem.target = self
        pinItem.state = coordinator.isPluginWindowPinned ? .on : .off
        menu.addItem(pinItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        // NOT `statusItem.menu = menu` (even transiently) — that hijacks every future click,
        // left or right, into always showing the menu. popUp runs its own event loop and leaves
        // the button's target/action routing alone.
        guard let button = statusItem.button else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }

    @objc private func unloadPlugin() {
        coordinator.unloadPlugin()
    }

    @objc private func togglePinPluginWindow() {
        coordinator.toggleIsPluginWindowPinned()
    }
}
