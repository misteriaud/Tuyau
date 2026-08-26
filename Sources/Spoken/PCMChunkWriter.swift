import AVFoundation
import Foundation
import SystemAudioCapture

/// Normal-thread chunk assembler. Packets are already safely copied out of the real-time callback.
/// It downmixes to mono and uses linear interpolation to produce Handy-compatible 16 kHz mono 16-bit PCM WAV.
final class PCMChunkWriter: @unchecked Sendable {
    static let targetSampleRate = 16_000.0
    private let chunkDuration: TimeInterval
    private let stagingDirectory: URL
    private let archiveDirectory: URL
    private var samples: [Float] = []
    private var chunkStart: Date?
    private var sequence = 0

    init(stagingDirectory: URL, archiveDirectory: URL, chunkDuration: TimeInterval = 10) throws {
        self.stagingDirectory = stagingDirectory
        self.archiveDirectory = archiveDirectory
        self.chunkDuration = chunkDuration
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)
        samples.reserveCapacity(Int(chunkDuration * Self.targetSampleRate))
    }

    func append(_ packet: RealtimePCMQueuePacket, observedAt: Date) throws -> [WrittenChunk] {
        if chunkStart == nil { chunkStart = observedAt }
        samples.append(contentsOf: downmixAndResample(packet))
        var written: [WrittenChunk] = []
        let targetCount = Int(chunkDuration * Self.targetSampleRate)
        while samples.count >= targetCount, let chunkStart {
            let chunkSamples = Array(samples.prefix(targetCount))
            samples.removeFirst(targetCount)
            written.append(try write(chunkSamples, startedAt: chunkStart, duration: chunkDuration))
            self.chunkStart = chunkStart.addingTimeInterval(chunkDuration)
        }
        return written
    }

    func finish() throws -> WrittenChunk? {
        guard !samples.isEmpty, let chunkStart else { return nil }
        let duration = Double(samples.count) / Self.targetSampleRate
        let result = try write(samples, startedAt: chunkStart, duration: duration)
        samples.removeAll(keepingCapacity: true)
        self.chunkStart = nil
        return result
    }

    private func write(_ monoSamples: [Float], startedAt: Date, duration: TimeInterval) throws -> WrittenChunk {
        let id = UUID()
        let partialURL = stagingDirectory.appendingPathComponent("\(sequence).partial.wav")
        let finalURL = archiveDirectory.appendingPathComponent("\(sequence).wav")
        sequence += 1
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.targetSampleRate, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(monoSamples.count))!
        buffer.frameLength = AVAudioFrameCount(monoSamples.count)
        let destination = buffer.int16ChannelData![0]
        for (index, sample) in monoSamples.enumerated() {
            destination[index] = Int16((max(-1, min(1, sample)) * Float(Int16.max)).rounded())
        }
        let file = try AVAudioFile(forWriting: partialURL, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: false)
        try file.write(from: buffer)
        try FileManager.default.moveItem(at: partialURL, to: finalURL)
        return WrittenChunk(id: id, sequence: sequence - 1, startedAt: startedAt, endedAt: startedAt.addingTimeInterval(duration), url: finalURL)
    }

    private func downmixAndResample(_ packet: RealtimePCMQueuePacket) -> [Float] {
        let channels = max(1, Int(packet.channelCount))
        let inputFrames = Int(packet.frameCount)
        guard inputFrames > 0, packet.sampleRate > 0 else { return [] }
        var mono = [Float](repeating: 0, count: inputFrames)
        for frame in 0..<inputFrames {
            var value: Float = 0
            for channel in 0..<channels { value += packet.samples[frame * channels + channel] }
            mono[frame] = value / Float(channels)
        }
        let outputFrames = max(1, Int((Double(inputFrames) * Self.targetSampleRate / packet.sampleRate).rounded()))
        if packet.sampleRate == Self.targetSampleRate { return mono }
        return (0..<outputFrames).map { outputFrame in
            let position = Double(outputFrame) * packet.sampleRate / Self.targetSampleRate
            let lower = min(Int(position), inputFrames - 1)
            let upper = min(lower + 1, inputFrames - 1)
            let fraction = Float(position - Double(lower))
            return mono[lower] + (mono[upper] - mono[lower]) * fraction
        }
    }
}

struct WrittenChunk: Sendable {
    let id: UUID
    let sequence: Int
    let startedAt: Date
    let endedAt: Date
    let url: URL
}
