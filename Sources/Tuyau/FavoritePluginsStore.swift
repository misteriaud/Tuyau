import Foundation

/// Persists which plugins the user has starred as favorites, by `DiscoveredAudioUnit.id`.
/// Mirrors `PluginSelectionStore`'s shape.
enum FavoritePluginsStore {
    private static let key = "Tuyau.favoritePluginIDs"

    static func save(_ ids: Set<String>, in defaults: UserDefaults = .standard) {
        defaults.set(Array(ids), forKey: key)
    }

    static func load(from defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }
}
