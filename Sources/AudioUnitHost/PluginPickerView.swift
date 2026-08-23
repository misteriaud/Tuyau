import SwiftUI

/// The menu-bar "nothing loaded yet" picker: search, pick, load. Everything else that
/// accumulated here while building/proving the engine (M1's capture-to-file demo, M2's
/// standalone audition button) has been stripped — this view now only does what the real
/// menu-bar flow needs.
struct PluginPickerView: View {
    let coordinator: AppCoordinator
    let onLoaded: () -> Void

    @State private var query = ""
    @State private var selectedID: DiscoveredAudioUnit.ID?

    private let allUnits = AudioUnitDiscovery.discoverEffects()

    private var filteredUnits: [DiscoveredAudioUnit] {
        allUnits.filter { $0.matches(query) }
    }

    /// `List(selection:)` is keyed by `Identifiable.id`, not the element itself — tagging rows
    /// with the full element instead is unreliable for real mouse clicks on macOS, so selection
    /// is tracked by ID and the element looked up from it.
    private var selected: DiscoveredAudioUnit? {
        selectedID.flatMap { id in allUnits.first { $0.id == id } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(allUnits.count) AU effect(s) installed.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("Search", text: $query)
                .textFieldStyle(.roundedBorder)

            List(filteredUnits, selection: $selectedID) { unit in
                VStack(alignment: .leading) {
                    Text(unit.name)
                    Text(unit.manufacturerName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 240)

            Button("Load Plugin") {
                guard let selected else { return }
                coordinator.loadPlugin(selected)
                onLoaded()
            }
            .disabled(selected == nil)
            .keyboardShortcut(.defaultAction)

            if let error = coordinator.liveEngine.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .frame(width: 420, height: 340)
    }
}
