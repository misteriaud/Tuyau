import Foundation

/// Persists the "Pin Plugin Window" toggle from the menu-bar context menu. Mirrors
/// `PluginSelectionStore`/`BufferSizeStore`'s shape.
enum PinPluginWindowStore {
    private static let key = "Tuyau.pinPluginWindow"

    static func save(_ value: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: key)
    }

    static func load(from defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }
}
