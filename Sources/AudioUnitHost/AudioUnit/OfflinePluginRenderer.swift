import AVFoundation
import Foundation

enum PluginHostError: Error, LocalizedError, Equatable {
    case componentNotFound
    case bufferAllocationFailed
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .componentNotFound: "No installed Audio Unit matches that component description."
        case .bufferAllocationFailed: "Failed to allocate an audio buffer."
        case .renderFailed: "Offline render failed."
        }
    }
}

/// Instantiates an AU effect inside a standalone, offline `AVAudioEngine` graph and renders a
/// buffer through it. No speaker output involved, so this is fully deterministic and used both
/// as the app's M2 hosting proof and as the basis for the unit tests below.
enum OfflinePluginRenderer {
    /// Whether an installed component actually matches this description, checked up front since
    /// `AVAudioUnitEffect`'s initializer is non-throwing and otherwise fails via an uncatchable
    /// internal assertion deep in AVFoundation rather than a Swift error.
    static func componentExists(_ description: AudioComponentDescription) -> Bool {
        var mutableDescription = description
        return AudioComponentFindNext(nil, &mutableDescription) != nil
    }

    static func render(
        _ input: AVAudioPCMBuffer,
        through description: AudioComponentDescription,
        configure: ((AVAudioUnitEffect) -> Void)? = nil
    ) throws -> AVAudioPCMBuffer {
        guard componentExists(description) else { throw PluginHostError.componentNotFound }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let effect = AVAudioUnitEffect(audioComponentDescription: description)
        configure?(effect)

        engine.attach(player)
        engine.attach(effect)
        engine.connect(player, to: effect, format: input.format)
        engine.connect(effect, to: engine.mainMixerNode, format: input.format)

        let maxFrames: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: input.format, maximumFrameCount: maxFrames)
        try engine.start()

        player.scheduleBuffer(input, completionHandler: nil)
        player.play()

        // Render the input plus a little extra, to flush out any effect tail (reverb/delay/limiter lookahead).
        let framesToRender = input.frameLength + maxFrames
        var framesRendered: AVAudioFrameCount = 0
        var collected = [Float]()
        collected.reserveCapacity(Int(framesToRender))

        guard let scratch = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: maxFrames) else {
            throw PluginHostError.bufferAllocationFailed
        }

        while framesRendered < framesToRender {
            let framesThisPass = min(maxFrames, framesToRender - framesRendered)
            scratch.frameLength = 0

            let status = try engine.renderOffline(framesThisPass, to: scratch)
            switch status {
            case .success:
                if let channelData = scratch.floatChannelData {
                    collected.append(contentsOf: UnsafeBufferPointer(start: channelData[0], count: Int(scratch.frameLength)))
                }
                framesRendered += scratch.frameLength
            case .insufficientDataFromInputNode:
                // No new audio this call (e.g. the player node hasn't started producing yet) —
                // retry rather than treating this as progress, or we'd silently drop real frames.
                continue
            case .cannotDoInCurrentContext:
                continue
            case .error:
                throw PluginHostError.renderFailed
            @unknown default:
                throw PluginHostError.renderFailed
            }
        }

        engine.stop()

        guard let result = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: AVAudioFrameCount(collected.count)) else {
            throw PluginHostError.bufferAllocationFailed
        }
        result.frameLength = AVAudioFrameCount(collected.count)
        if let destination = result.floatChannelData {
            collected.withUnsafeBufferPointer { source in
                destination[0].update(from: source.baseAddress!, count: collected.count)
            }
        }
        return result
    }
}

extension AVAudioPCMBuffer {
    var peakAmplitude: Float {
        guard let channelData = floatChannelData else { return 0 }
        let samples = UnsafeBufferPointer(start: channelData[0], count: Int(frameLength))
        return samples.reduce(0) { max($0, abs($1)) }
    }
}
