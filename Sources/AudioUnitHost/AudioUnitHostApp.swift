import SwiftUI

@main
struct AudioUnitHostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// No window scene of our own — MenuBarController/PickerWindowController/PluginWindowController
    /// manage everything via plain NSWindow, driven from AppDelegate. `Settings` is the standard
    /// way to satisfy `some Scene` without ever showing a window at launch (paired with
    /// LSUIElement in Info.plist, which also hides the Dock icon).
    var body: some Scene {
        Settings { EmptyView() }
    }
}
