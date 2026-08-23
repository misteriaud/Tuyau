import Foundation

/// Persists the user's chosen IO buffer size (frames) — the latency/glitch-resistance tradeoff
/// `LiveEffectHost.start(bufferFrameSize:)` exposes. Mirrors `PluginSelectionStore`'s shape.
enum BufferSizeStore {
    private static let key = "Tuyau.bufferFrameSize"

    static let defaultValue: UInt32 = 4096
    /// Powers of two only — `LiveEffectHost` hands this straight to Core Audio's IO buffer frame
    /// size property, which expects one.
    static let allowedValues: [UInt32] = [64, 128, 256, 512, 1024, 2048, 4096, 8192]

    static func save(_ value: UInt32, in defaults: UserDefaults = .standard) {
        defaults.set(Int(value), forKey: key)
    }

    static func load(from defaults: UserDefaults = .standard) -> UInt32 {
        let raw = defaults.integer(forKey: key)
        guard raw > 0, allowedValues.contains(UInt32(raw)) else { return defaultValue }
        return UInt32(raw)
    }
}
