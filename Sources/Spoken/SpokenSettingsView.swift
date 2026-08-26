import SwiftUI

struct SpokenSettingsView: View {
    @AppStorage("Spoken.handyExecutablePath") private var executablePath = ""
    /// Blank means “use the model currently selected in Handy.”
    @AppStorage("Spoken.handyModelID") private var modelID = ""

    var body: some View {
        Form {
            Text("Handy local ASR").font(.headline)
            Text("Spoken uses Handy’s offline `--transcribe-file` command. If Handy is installed in /Applications, leave the executable path empty. Each V1 chunk starts a short-lived Handy process, so its Parakeet model loads fresh for now.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("Handy executable path (optional)", text: $executablePath)
            TextField("Model override (optional)", text: $modelID)

            Text("Leave the override blank to use Handy’s current selected model, including future defaults such as Parakeet Unified. Set an override only to pin Spoken to a specific installed Handy model. Spoken requires 16 kHz mono 16-bit WAV and writes that format automatically. Handy returns chunk-level text; word timestamps are not available in this first integration.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
