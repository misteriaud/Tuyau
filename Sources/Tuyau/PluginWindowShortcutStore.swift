import Foundation

/// Persists the "toggle plugin window" global shortcut. Unlike the other stores this holds a
/// `Codable` struct rather than a primitive, so it goes through JSON rather than a raw
/// `UserDefaults` type.
enum PluginWindowShortcutStore {
    private static let key = "Tuyau.pluginWindowShortcut"

    static func save(_ shortcut: PluginWindowShortcut?, in defaults: UserDefaults = .standard) {
        guard let shortcut, let data = try? JSONEncoder().encode(shortcut) else {
            defaults.removeObject(forKey: key)
            return
        }
        defaults.set(data, forKey: key)
    }

    static func load(from defaults: UserDefaults = .standard) -> PluginWindowShortcut? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(PluginWindowShortcut.self, from: data)
    }
}
