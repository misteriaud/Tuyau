import SwiftUI

struct ContentView: View {
    @State private var recorder = SystemAudioCaptureRecorder()

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 40))
            Text("AudioUnitHost")
                .font(.title2)

            Text("M1: system audio capture proof of concept.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button(recorder.isRecording ? "Stop Capture" : "Start Capture") {
                if recorder.isRecording {
                    recorder.stop()
                } else {
                    recorder.start()
                }
            }
            .keyboardShortcut(.defaultAction)

            if recorder.isRecording {
                Label("Capturing system audio…", systemImage: "waveform.circle.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
            }

            if let error = recorder.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            if let url = recorder.lastRecordingURL {
                Button("Reveal Last Recording") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .font(.caption)
            }

            Divider()

            PluginPickerView()
        }
        .padding(40)
        .frame(width: 420)
    }
}

#Preview {
    ContentView()
}
