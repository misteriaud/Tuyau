import AVFoundation
import OSLog

/// Plays a short generated tone through a chosen AU effect and out the speakers, live —
/// the interactive counterpart to `OfflinePluginRenderer`, for actually hearing a plugin work.
@Observable
@MainActor
final class PluginAuditionPlayer {
    private let logger = Logger(subsystem: "AudioUnitHost", category: "PluginAuditionPlayer")
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var effect: AVAudioUnitEffect?

    private(set) var isPlaying = false
    private(set) var errorMessage: String?

    func play(_ unit: DiscoveredAudioUnit) {
        stop()
        errorMessage = nil

        let format = engine.outputNode.inputFormat(forBus: 0)
        let tone = ToneGenerator.makeSineBuffer(format: format, frequency: 440, amplitude: 0.4, duration: 2.0)

        let newEffect = AVAudioUnitEffect(audioComponentDescription: unit.componentDescription)
        effect = newEffect

        engine.attach(player)
        engine.attach(newEffect)
        engine.connect(player, to: newEffect, format: format)
        engine.connect(newEffect, to: engine.mainMixerNode, format: format)

        do {
            try engine.start()
            player.scheduleBuffer(tone) { [weak self] in
                Task { @MainActor in self?.isPlaying = false }
            }
            player.play()
            isPlaying = true
        } catch {
            errorMessage = error.localizedDescription
            logger.error("Failed to audition plugin: \(error, privacy: .public)")
        }
    }

    func stop() {
        guard engine.isRunning || isPlaying else { return }
        player.stop()
        engine.stop()

        if let effect {
            engine.disconnectNodeInput(effect)
            engine.detach(effect)
        }
        engine.disconnectNodeInput(player)
        engine.detach(player)
        effect = nil
        isPlaying = false
    }
}
