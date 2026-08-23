import Foundation

/// Persists which plugin was loaded, across app launches — just `DiscoveredAudioUnit.id`
/// (already `"\(type)-\(subtype)-\(manufacturer)"`), matched back against a fresh
/// `AudioUnitDiscovery.discoverEffects()` on restore rather than storing anything richer.
enum PluginSelectionStore {
    private static let key = "AudioUnitHost.selectedPluginID"

    static func save(_ id: String, in defaults: UserDefaults = .standard) {
        defaults.set(id, forKey: key)
    }

    static func load(from defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key)
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}
