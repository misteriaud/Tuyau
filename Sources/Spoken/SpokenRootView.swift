import SwiftUI

struct SpokenRootView: View {
    let model: SpokenAppModel
    @State private var searchQuery = ""

    var body: some View {
        NavigationSplitView {
            List(model.sessions) { session in
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.startedAt, style: .date).font(.headline)
                    Text(session.startedAt, style: .time).foregroundStyle(.secondary)
                    if let transcript = session.transcript, !transcript.isEmpty {
                        Text(transcript).lineLimit(2).font(.caption)
                    } else {
                        Text(session.state.capitalized).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Archive")
            .task { await model.reloadSessions() }
        } detail: {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Spoken").font(.largeTitle.bold())
                        Text("Local system-audio transcription through Handy. Capture the system mix; Spoken does not identify the source app.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.coordinator.isRecording ? "Stop recording" : "Start recording") {
                        if model.coordinator.isRecording { model.coordinator.stop() } else { model.coordinator.start() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(model.coordinator.isRecording ? .red : .accentColor)
                    .disabled(model.coordinator.state == .finalizing)
                }

                GroupBox("Capture") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        GridRow { Text("State").foregroundStyle(.secondary); Text(model.coordinator.state.rawValue.capitalized) }
                        GridRow { Text("Elapsed").foregroundStyle(.secondary); Text("\(Int(model.coordinator.elapsed)) seconds") }
                        GridRow { Text("Dropped packets").foregroundStyle(.secondary); Text("\(model.coordinator.droppedPackets)") }
                        GridRow { Text("ASR backlog").foregroundStyle(.secondary); Text("\(model.coordinator.backlogCount)") }
                    }
                    .padding(.vertical, 4)
                }

                if !model.coordinator.latestTranscript.isEmpty {
                    GroupBox("Latest local transcript") { Text(model.coordinator.latestTranscript).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4) }
                }

                Divider()
                HStack {
                    TextField("Search words spoken in archived sessions", text: $searchQuery)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await model.search(searchQuery) } }
                    Button("Search") { Task { await model.search(searchQuery) } }
                }
                List(model.searchResults) { result in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(result.text)
                            Text(result.startedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Play") { model.play(result) }.disabled(result.audioURL == nil)
                    }
                }

                if let error = model.coordinator.errorMessage ?? model.archiveError {
                    Text(error).foregroundStyle(.red).font(.caption)
                }
                Spacer()
            }
            .padding(24)
            .navigationTitle("Spoken")
        }
    }
}
