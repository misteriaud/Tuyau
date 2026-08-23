import Foundation
import AVFoundation
import AudioToolbox

/// A single installed Audio Unit effect component, as surfaced to the plugin picker.
struct DiscoveredAudioUnit: Identifiable, Hashable {
    let name: String
    let manufacturerName: String
    let componentDescription: AudioComponentDescription

    var id: String {
        "\(componentDescription.componentType)-\(componentDescription.componentSubType)-\(componentDescription.componentManufacturer)"
    }

    static func == (lhs: DiscoveredAudioUnit, rhs: DiscoveredAudioUnit) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    /// Case-insensitive match against name or manufacturer, for the plugin picker's search field.
    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(query)
            || manufacturerName.localizedCaseInsensitiveContains(query)
    }
}

enum AudioUnitDiscovery {
    /// Enumerates every installed AUv2 effect component, sorted by name.
    static func discoverEffects() -> [DiscoveredAudioUnit] {
        let searchDescription = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: 0,
            componentManufacturer: 0,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        let components = AVAudioUnitComponentManager.shared().components(matching: searchDescription)

        return components
            .map {
                DiscoveredAudioUnit(
                    name: $0.name,
                    manufacturerName: $0.manufacturerName,
                    componentDescription: $0.audioComponentDescription
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
