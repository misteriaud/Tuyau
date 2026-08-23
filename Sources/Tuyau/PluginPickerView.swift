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
    @State private var bufferFrameSize: UInt32
    @State private var isRecordingShortcut = false
    @State private var shortcutRecordingMonitor: Any?

    private let allUnits = AudioUnitDiscovery.discoverEffects()

    /// Favorites first (starred via the row's star button), alphabetical within each group.
    private var filteredUnits: [DiscoveredAudioUnit] {
        allUnits.filter { $0.matches(query) }.sorted { lhs, rhs in
            let lhsFavorite = coordinator.favoritePluginIDs.contains(lhs.id)
            let rhsFavorite = coordinator.favoritePluginIDs.contains(rhs.id)
            if lhsFavorite != rhsFavorite { return lhsFavorite }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// `List(selection:)` is keyed by `Identifiable.id`, not the element itself — tagging rows
    /// with the full element instead is unreliable for real mouse clicks on macOS, so selection
    /// is tracked by ID and the element looked up from it.
    private var selected: DiscoveredAudioUnit? {
        selectedID.flatMap { id in allUnits.first { $0.id == id } }
    }

    init(coordinator: AppCoordinator, onLoaded: @escaping () -> Void) {
        self.coordinator = coordinator
        self.onLoaded = onLoaded
        _bufferFrameSize = State(initialValue: coordinator.bufferFrameSize)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(allUnits.count) AU effect(s) installed.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("Search", text: $query)
                .textFieldStyle(.roundedBorder)

            List(filteredUnits, selection: $selectedID) { unit in
                HStack(spacing: 8) {
                    Button {
                        coordinator.toggleFavorite(unit)
                    } label: {
                        Image(systemName: coordinator.favoritePluginIDs.contains(unit.id) ? "star.fill" : "star")
                            .foregroundStyle(coordinator.favoritePluginIDs.contains(unit.id) ? .yellow : .secondary)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading) {
                        Text(unit.name)
                        Text(unit.manufacturerName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(height: 240)

            Picker("Buffer size", selection: $bufferFrameSize) {
                ForEach(BufferSizeStore.allowedValues, id: \.self) { size in
                    Text("\(size) frames").tag(size)
                }
            }
            .pickerStyle(.menu)

            HStack {
                Text("Toggle plugin window")
                Spacer()
                Button(isRecordingShortcut ? "Press a key…" : (coordinator.pluginWindowShortcut?.displayString ?? "Set Shortcut…")) {
                    startRecordingShortcut()
                }
                .disabled(isRecordingShortcut)

                if coordinator.pluginWindowShortcut != nil {
                    Button {
                        coordinator.setPluginWindowShortcut(nil)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }

            Button("Load Plugin") {
                guard let selected else { return }
                coordinator.setBufferFrameSize(bufferFrameSize)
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
        .frame(width: 420, height: 400)
        .onDisappear { stopRecordingShortcut() }
    }

    /// Records the very next key-down as the "toggle plugin window" shortcut. A local monitor is
    /// enough here (unlike the actual global shortcut, which needs Carbon — see GlobalHotKey):
    /// this only needs to see keys while the picker window is key.
    private func startRecordingShortcut() {
        isRecordingShortcut = true
        shortcutRecordingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            defer { stopRecordingShortcut() }
            if event.keyCode == 53 { return nil } // Escape cancels without changing anything.
            if let shortcut = PluginWindowShortcut(event: event) {
                coordinator.setPluginWindowShortcut(shortcut)
            }
            return nil // Swallow the event so it doesn't also type into the search field.
        }
    }

    private func stopRecordingShortcut() {
        isRecordingShortcut = false
        if let shortcutRecordingMonitor {
            NSEvent.removeMonitor(shortcutRecordingMonitor)
        }
        shortcutRecordingMonitor = nil
    }
}
