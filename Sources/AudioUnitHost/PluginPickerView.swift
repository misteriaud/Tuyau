import SwiftUI

struct PluginPickerView: View {
    @State private var player = PluginAuditionPlayer()
    @State private var query = ""
    @State private var selected: DiscoveredAudioUnit?

    private let allUnits = AudioUnitDiscovery.discoverEffects()

    private var filteredUnits: [DiscoveredAudioUnit] {
        allUnits.filter { $0.matches(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("M2: discovered \(allUnits.count) AU effect(s).")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("Search", text: $query)
                .textFieldStyle(.roundedBorder)

            List(filteredUnits, selection: $selected) { unit in
                VStack(alignment: .leading) {
                    Text(unit.name)
                    Text(unit.manufacturerName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .tag(unit)
            }
            .frame(height: 160)

            HStack {
                Button(player.isPlaying ? "Playing…" : "Test Selected Plugin") {
                    if let selected {
                        player.play(selected)
                    }
                }
                .disabled(selected == nil || player.isPlaying)

                if player.isPlaying {
                    Button("Stop") { player.stop() }
                }
            }

            if let error = player.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(width: 420)
    }
}

#Preview {
    PluginPickerView()
}
