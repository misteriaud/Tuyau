import AVFoundation
import OSLog

/// Everything touched from the tap's IO queue and the real-time Core Audio render thread —
/// deliberately NOT part of `LiveProcessingEngine` (which is `@MainActor`), because those
/// callbacks are synchronous, non-async C callbacks that cannot hop actors. Mixing MainActor
/// isolation into this path crashes at runtime the moment Core Audio calls in
/// (`dispatch_assert_queue` failure) — see the fix history in `LiveProcessingEngine`.
private final class LiveProcessingPipeline: @unchecked Sendable {
    let ringBuffer: AudioRingBuffer
    let engineFormat: AVAudioFormat

    private let converter: AVAudioConverter?
    private var conversionBuffer: AVAudioPCMBuffer?
    private let logger = Logger(subsystem: "AudioUnitHost", category: "LiveProcessingPipeline")

    /// Diagnostics only touched from the IO queue (single writer), so no lock needed.
    private(set) var totalInputFrames = 0
    private(set) var totalConvertedFrames = 0
    private(set) var totalWrittenFrames = 0
    private(set) var callbackCount = 0
    private(set) var firstCallbackTime: Date?
    private(set) var lastCallbackTime: Date?

    init(engineFormat: AVAudioFormat, converter: AVAudioConverter?, ringBufferCapacity: Int) {
        self.engineFormat = engineFormat
        self.converter = converter
        self.ringBuffer = AudioRingBuffer(channelCount: Int(engineFormat.channelCount), capacity: ringBufferCapacity)
    }

    /// Called on the tap's IO queue for every captured chunk.
    func handleTapBuffer(_ buffer: AVAudioPCMBuffer) {
        let now = Date()
        if firstCallbackTime == nil { firstCallbackTime = now }
        lastCallbackTime = now
        callbackCount += 1

        totalInputFrames += Int(buffer.frameLength)
        guard let converted = convert(buffer) else { return }
        totalConvertedFrames += Int(converted.frameLength)
        guard let channelData = converted.floatChannelData else { return }
        let written = ringBuffer.write(channelData, frameCount: Int(converted.frameLength))
        totalWrittenFrames += written
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }

        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * engineFormat.sampleRate / buffer.format.sampleRate) + 32
        if conversionBuffer == nil || conversionBuffer!.frameCapacity < capacity {
            conversionBuffer = AVAudioPCMBuffer(pcmFormat: engineFormat, frameCapacity: capacity)
        }
        guard let output = conversionBuffer else { return nil }
        output.frameLength = 0

        var error: NSError?
        var suppliedInput = false
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if suppliedInput {
                inputStatus.pointee = .noDataNow
                return nil
            }
            suppliedInput = true
            inputStatus.pointee = .haveData
            return buffer
        }

        guard status != .error else {
            logger.error("Format conversion failed: \(error?.localizedDescription ?? "unknown", privacy: .public)")
            return nil
        }
        return output
    }
}

/// Plain mutable box so the tap's onBuffer closure can reach the current pipeline without
/// capturing `self` (a @MainActor instance it can't safely touch from a background queue).
/// `pipeline` is written once from the main actor during `start`/`stop` and read from the tap's
/// IO queue; a torn read just sees a stale/nil value for at most one callback, which is dropped
/// safely — the same pragmatic tradeoff as `AudioRingBuffer`'s lock elsewhere in this file.
private final class PipelineBox: @unchecked Sendable {
    var pipeline: LiveProcessingPipeline?
}

/// M3: wires the M1 system-audio tap into the M2 plugin-hosting graph for real-time processing —
/// tap IOProc -> ring buffer -> AVAudioSourceNode -> chosen AU effect -> speakers. The tap excludes
/// this process's own output (see `SystemAudioTap`), which is what keeps this from feeding back
/// into itself despite capturing and re-emitting through the same system output device.
@Observable
@MainActor
final class LiveProcessingEngine {
    private let logger = Logger(subsystem: "AudioUnitHost", category: "LiveProcessingEngine")
    private let tap = SystemAudioTap()
    private let engine = AVAudioEngine()
    private let pipelineBox = PipelineBox()

    private var sourceNode: AVAudioSourceNode?
    private var effect: AVAudioUnitEffect?

    private(set) var isRunning = false
    private(set) var errorMessage: String?

    var ringBufferDiagnostics: AudioRingBuffer.Diagnostics? {
        pipelineBox.pipeline?.ringBuffer.diagnostics
    }

    var ringBufferFramesAvailable: Int? {
        pipelineBox.pipeline?.ringBuffer.framesAvailable
    }

    var pipelineFrameCounts: (input: Int, converted: Int, written: Int)? {
        guard let pipeline = pipelineBox.pipeline else { return nil }
        return (pipeline.totalInputFrames, pipeline.totalConvertedFrames, pipeline.totalWrittenFrames)
    }

    var pipelineCallbackTiming: (count: Int, first: Date, last: Date)? {
        guard let pipeline = pipelineBox.pipeline,
              let first = pipeline.firstCallbackTime,
              let last = pipeline.lastCallbackTime
        else { return nil }
        return (pipeline.callbackCount, first, last)
    }

    /// Default of 4096 frames (~93ms @ 44.1kHz) trades added latency for IO scheduling slack —
    /// a live A/B comparison (the two `say`-driven tests in LiveProcessingEngineTests, run
    /// back to back with different buffer sizes) confirmed the larger buffer sounds cleaner,
    /// even though the crude underrun-fraction metric alone didn't show a large difference.
    func start(with unit: DiscoveredAudioUnit, bufferFrameSize: UInt32? = 4096) {
        stop()
        errorMessage = nil

        do {
            try tap.start(muteBehavior: .muted, bufferFrameSize: bufferFrameSize) { [pipelineBox] buffer in
                pipelineBox.pipeline?.handleTapBuffer(buffer)
            }
        } catch {
            errorMessage = error.localizedDescription
            logger.error("Failed to start tap: \(error, privacy: .public)")
            return
        }

        // Build the whole chain at the hardware's actual output rate, not the tap's native rate —
        // they can differ (measured 48kHz tap vs 44.1kHz output on this machine), and resolving
        // that mismatch here, in the one converter this pipeline already needs for interleaving,
        // avoids stacking a second implicit sample-rate conversion inside AVAudioEngine's mixer.
        let outputFormat = engine.outputNode.inputFormat(forBus: 0)
        guard let tapFormat = tap.format,
              let engineFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: outputFormat.sampleRate,
                channels: tapFormat.channelCount,
                interleaved: false
              )
        else {
            errorMessage = "Tap format unavailable"
            tap.stop()
            return
        }

        logger.info("Tap format: \(tapFormat, privacy: .public), output format: \(outputFormat, privacy: .public) -> engine format: \(engineFormat, privacy: .public)")
        let converter = tapFormat.isEqual(engineFormat) ? nil : AVAudioConverter(from: tapFormat, to: engineFormat)
        let pipeline = LiveProcessingPipeline(engineFormat: engineFormat, converter: converter, ringBufferCapacity: 96_000) // ~2s at 48kHz stereo
        pipelineBox.pipeline = pipeline

        let ringBuffer = pipeline.ringBuffer
        let renderBlock: @Sendable (
            UnsafeMutablePointer<ObjCBool>,
            UnsafePointer<AudioTimeStamp>,
            AVAudioFrameCount,
            UnsafeMutablePointer<AudioBufferList>
        ) -> OSStatus = { _, _, frameCount, audioBufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            var pointers: [UnsafeMutablePointer<Float>] = buffers.map { $0.mData!.assumingMemoryBound(to: Float.self) }
            pointers.withUnsafeMutableBufferPointer { ptr in
                _ = ringBuffer.read(into: ptr.baseAddress!, frameCount: Int(frameCount))
            }
            return noErr
        }
        let source = AVAudioSourceNode(format: engineFormat, renderBlock: renderBlock)
        sourceNode = source

        let newEffect = AVAudioUnitEffect(audioComponentDescription: unit.componentDescription)
        effect = newEffect

        engine.attach(source)
        engine.attach(newEffect)
        engine.connect(source, to: newEffect, format: engineFormat)
        engine.connect(newEffect, to: engine.mainMixerNode, format: engineFormat)
        // engineFormat == outputFormat, so this is a same-format pass-through — explicit rather
        // than relying on AVAudioEngine's implicit connection, for clarity.
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: outputFormat)

        do {
            try engine.start()
            isRunning = true
            logger.info("Live processing started through \(unit.name, privacy: .public)")
        } catch {
            errorMessage = error.localizedDescription
            logger.error("Failed to start engine: \(error, privacy: .public)")
            tap.stop()
            pipelineBox.pipeline = nil
        }
    }

    func stop() {
        guard isRunning else { return }

        engine.stop()
        if let effect {
            engine.disconnectNodeInput(effect)
            engine.detach(effect)
        }
        if let sourceNode {
            engine.disconnectNodeInput(sourceNode)
            engine.detach(sourceNode)
        }
        effect = nil
        sourceNode = nil
        pipelineBox.pipeline = nil

        tap.stop()
        isRunning = false
    }

    deinit {
        MainActor.assumeIsolated { stop() }
    }
}
