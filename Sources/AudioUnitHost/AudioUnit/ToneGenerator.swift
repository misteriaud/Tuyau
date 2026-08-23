import AVFoundation
import Foundation

enum ToneGenerator {
    /// Generates a mono sine tone buffer, used both to drive the plugin-test engine and as
    /// deterministic input for offline-render unit tests.
    static func makeSineBuffer(format: AVAudioFormat, frequency: Double, amplitude: Float, duration: Double) -> AVAudioPCMBuffer {
        let frameCount = AVAudioFrameCount(duration * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            fatalError("Failed to allocate PCM buffer for tone generation")
        }
        buffer.frameLength = frameCount

        guard let channelData = buffer.floatChannelData else { return buffer }

        let sampleRate = Float(format.sampleRate)
        let angularFrequency = 2.0 * Float.pi * Float(frequency)

        for channel in 0..<Int(format.channelCount) {
            for frame in 0..<Int(frameCount) {
                channelData[channel][frame] = amplitude * sin(angularFrequency * Float(frame) / sampleRate)
            }
        }

        return buffer
    }
}
