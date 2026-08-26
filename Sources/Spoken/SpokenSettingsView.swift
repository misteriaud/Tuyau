import SwiftUI

struct SpokenSettingsView: View {
    @AppStorage("Spoken.parakeetRunnerPath") private var runnerPath = ""

    var body: some View {
        Form {
            Text("Local ASR").font(.headline)
            Text("Spoken sends finalized local CAF files to this executable. The runner must use Parakeet locally and write the documented JSON result to standard output. Spoken makes no network request.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Parakeet runner path", text: $runnerPath)
            Text("Audio with no accepted transcript is kept as a failed or empty local chunk for recovery and review; it is not placed in normal search results.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
