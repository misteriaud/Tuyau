import SwiftUI

struct PluginPickerView: View {
    @State private var player = PluginAuditionPlayer()
    @State private var liveEngine = LiveEffectHost()
    @State private var pluginWindowController = PluginWindowController()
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
            Text("M2: discovered \(allUnits.count) AU effect(s).")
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

            Divider()

            Text("M3: process live system audio through the selected plugin.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button(liveEngine.isRunning ? "Stop Live Processing" : "Start Live Processing") {
                    if liveEngine.isRunning {
                        // Close the window (releasing its view, which holds a reference to the
                        // AudioUnit) before stop() disposes that AudioUnit — otherwise the view's
                        // own deallocation touches already-freed memory, crashing later during
                        // unrelated cleanup rather than at the obvious point of misuse.
                        pluginWindowController.close()
                        liveEngine.stop()
                    } else if let selected {
                        liveEngine.start(effect: selected.componentDescription)
                    }
                }
                .disabled(selected == nil && !liveEngine.isRunning)

                if liveEngine.isRunning {
                    Label("Live", systemImage: "waveform.circle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                }
            }

            if let error = liveEngine.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if liveEngine.isRunning {
                Button("Show Plugin UI") {
                    guard let audioUnit = liveEngine.audioUnit else { return }
                    let view = PluginUIPresenter.makeView(for: audioUnit)
                    pluginWindowController.show(view: view, title: selected?.name ?? "Plugin")
                }
                .font(.caption)
            }
        }
        .frame(width: 420)
    }
}

#Preview {
    PluginPickerView()
}
