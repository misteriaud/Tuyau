import Foundation
import AudioToolbox
import OSLog

/// Captures system audio and processes it through a hosted AudioUnit effect, writing the result
/// directly back to the output device — all within a single Core Audio IOProc callback on the
/// aggregate device that already combines the tap and the real output device as its main
/// sub-device. Deliberately NOT built on AVAudioEngine + a ring buffer: that would mean two
/// independent Core Audio connections to the same physical device (the aggregate device's own,
/// and AVAudioEngine's separate AUHAL connection) — two independent, uncorrelated clock domains.
/// Measured directly in this project as a periodic ~4-5s sawtooth in ring-buffer fill level
/// (steady drift, then a bulk correction), audible as click/dropout artifacts. Processing input
/// directly into output within one hardware-clocked IOProc cycle removes the clock-drift problem
/// by construction, matching how real shipped system-audio-mixer projects solve this exact problem.
@Observable
final class LiveEffectHost: @unchecked Sendable {
    private let logger = Logger(subsystem: "AudioUnitHost", category: "LiveEffectHost")

    private(set) var errorMessage: String?
    private(set) var isRunning = false

    /// Touched only from the real-time IO thread (single-threaded per cycle, no lock needed) —
    /// read from tests/diagnostics after stopping.
    private(set) var renderCallCount = 0
    private(set) var renderErrorCount = 0
    /// Peak sample magnitude actually observed at each stage — the direct answer to "is there
    /// real, non-silent audio here", as opposed to just "did the call return noErr".
    private(set) var maxInputPeak: Float = 0
    private(set) var maxAUOutputPeak: Float = 0
    private(set) var maxWrittenOutputPeak: Float = 0
    /// Setter needs to be reachable from the free-function IOProc below (same file, outside the
    /// class), hence fileprivate rather than private.
    fileprivate(set) var maxRawTapPeak: Float = 0
    fileprivate(set) var inputCallbackInvocationCount = 0
    /// Must strictly increase call to call, by frameCount each time — AudioUnitRender uses this
    /// to detect a genuinely new render pass. Left at a constant/default value, the AU we're
    /// hosting only pulled fresh input once (confirmed via inputCallbackInvocationCount) and
    /// silently reused/cached whatever it had after that, producing convincing-looking but silent
    /// output (noErr, no crash, just nothing in the buffer) from the second call onward.
    private var renderSampleTime: Float64 = 0
    private var loggedOutputLayout = false

    private var tapID: AudioObjectID = .unknown
    private var aggregateDeviceID: AudioObjectID = .unknown
    private var deviceProcID: AudioDeviceIOProcID?
    /// Exposed so a plugin UI window can be shown for whatever's currently hosted (see
    /// PluginUIPresenter) — the same AudioUnit instance doing the live processing, not a
    /// separate one, so tweaking a control there audibly affects what's playing immediately.
    private(set) var audioUnit: AudioUnit?

    /// Non-interleaved scratch buffers the AU renders into/reads from — AVFoundation/AudioUnit's
    /// conventional format, whereas the tap's own format is interleaved (confirmed empirically),
    /// so these exist purely to relay/deinterleave within a single I/O cycle, not to convert
    /// sample rate or bridge across threads (that's all still handled below, in-line, no locks
    /// needed: the whole render path runs synchronously on one thread per cycle).
    private var auInputBuffers: UnsafeMutableAudioBufferListPointer?
    private var auOutputBuffers: UnsafeMutableAudioBufferListPointer?
    private var channelStorage: [UnsafeMutablePointer<Float>] = []
    private var maxFrameCount: Int = 0

    fileprivate var tapFormat = AudioStreamBasicDescription()
    fileprivate var pendingInput: UnsafePointer<AudioBufferList>?
    fileprivate var pendingFrameCount: UInt32 = 0

    func start(effect componentDescription: AudioComponentDescription, bufferFrameSize: UInt32 = 4096) {
        guard !isRunning else { return }
        errorMessage = nil
        renderCallCount = 0
        renderErrorCount = 0
        maxInputPeak = 0
        maxAUOutputPeak = 0
        maxWrittenOutputPeak = 0
        maxRawTapPeak = 0
        inputCallbackInvocationCount = 0
        renderSampleTime = 0
        loggedOutputLayout = false

        do {
            try startOrThrow(effect: componentDescription, bufferFrameSize: bufferFrameSize)
        } catch {
            errorMessage = error.localizedDescription
            logger.error("Failed to start live effect host: \(error, privacy: .public)")
            stop()
        }
    }

    private func startOrThrow(effect componentDescription: AudioComponentDescription, bufferFrameSize: UInt32) throws {
        let ownProcessObjectID = try AudioObjectID.translatePIDToProcessObject(pid: ProcessInfo.processInfo.processIdentifier)

        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcessObjectID])
        tapDescription.uuid = UUID()
        tapDescription.muteBehavior = .muted
        tapDescription.isPrivate = true

        var newTapID: AudioObjectID = .unknown
        var err = AudioHardwareCreateProcessTap(tapDescription, &newTapID)
        guard err == noErr else { throw "Failed to create process tap (status \(err))" }
        tapID = newTapID

        let streamDescription = try newTapID.readTapStreamBasicDescription()
        tapFormat = streamDescription

        let systemOutputID = try AudioObjectID.readDefaultSystemOutputDevice()
        let outputUID = try systemOutputID.readDeviceUID()

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AudioUnitHost-LiveEffect",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapDescription.uuid.uuidString
                ]
            ]
        ]

        var newAggregateDeviceID: AudioObjectID = .unknown
        err = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &newAggregateDeviceID)
        guard err == noErr else { throw "Failed to create aggregate device (status \(err))" }
        aggregateDeviceID = newAggregateDeviceID

        try newAggregateDeviceID.setBufferFrameSize(bufferFrameSize)

        // Scratch buffers sized generously above the requested IO buffer size — the actual
        // per-cycle frame count is read from inInputData each callback, never assumed.
        maxFrameCount = Int(bufferFrameSize) * 2
        let channelCount = Int(streamDescription.mChannelsPerFrame)
        channelStorage = (0..<channelCount).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: maxFrameCount) }

        let inputList = AudioBufferList.allocate(maximumBuffers: channelCount)
        let outputList = AudioBufferList.allocate(maximumBuffers: channelCount)
        for i in 0..<channelCount {
            let byteCapacity = UInt32(maxFrameCount * MemoryLayout<Float>.size)
            inputList[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: byteCapacity, mData: UnsafeMutableRawPointer(channelStorage[i]))
            outputList[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: byteCapacity, mData: UnsafeMutableRawPointer.allocate(byteCount: Int(byteCapacity), alignment: MemoryLayout<Float>.alignment))
        }
        auInputBuffers = inputList
        auOutputBuffers = outputList

        // Non-interleaved Float32 is the conventional AudioUnit-facing format; the tap's own
        // format is interleaved, so this is what the (de)interleaving above bridges to/from.
        var auFormat = AudioStreamBasicDescription(
            mSampleRate: streamDescription.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: streamDescription.mChannelsPerFrame,
            mBitsPerChannel: 32,
            mReserved: 0
        )

        var searchDescription = componentDescription
        guard let component = AudioComponentFindNext(nil, &searchDescription) else {
            throw "Audio component not found"
        }
        var unit: AudioUnit?
        err = AudioComponentInstanceNew(component, &unit)
        guard err == noErr, let unit else { throw "Failed to instantiate audio unit (status \(err))" }

        err = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &auFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        guard err == noErr else { AudioComponentInstanceDispose(unit); throw "Failed to set AU input format (status \(err))" }
        err = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &auFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        guard err == noErr else { AudioComponentInstanceDispose(unit); throw "Failed to set AU output format (status \(err))" }

        var renderCallback = AURenderCallbackStruct(
            inputProc: liveEffectHostInputCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        err = AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &renderCallback, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        guard err == noErr else { AudioComponentInstanceDispose(unit); throw "Failed to set AU render callback (status \(err))" }

        // Must be set before AudioUnitInitialize, or the AU defaults to a much smaller slice
        // size (observed 1156 frames) and rejects any AudioUnitRender call asking for more —
        // kAudioUnitErr_TooManyFramesToProcess.
        var maxFrames = UInt32(maxFrameCount)
        err = AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, UInt32(MemoryLayout<UInt32>.size))
        guard err == noErr else { AudioComponentInstanceDispose(unit); throw "Failed to set max frames per slice (status \(err))" }

        err = AudioUnitInitialize(unit)
        guard err == noErr else { AudioComponentInstanceDispose(unit); throw "Failed to initialize audio unit (status \(err))" }
        audioUnit = unit

        var newDeviceProcID: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcID(aggregateDeviceID, liveEffectHostIOProc, Unmanaged.passUnretained(self).toOpaque(), &newDeviceProcID)
        guard err == noErr, let procID = newDeviceProcID else { throw "Failed to create device IO proc (status \(err))" }
        deviceProcID = procID

        err = AudioDeviceStart(aggregateDeviceID, procID)
        guard err == noErr else { throw "Failed to start aggregate device (status \(err))" }

        isRunning = true
        logger.info("Live effect host started (tap #\(newTapID), aggregate #\(newAggregateDeviceID), format \(String(describing: streamDescription)))")
    }

    fileprivate func render(frameCount: UInt32, into outOutputData: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        renderCallCount += 1
        guard let audioUnit, let auOutputBuffers else { return noErr }

        if !loggedOutputLayout {
            loggedOutputLayout = true
            let out = UnsafeMutableAudioBufferListPointer(outOutputData)
            let description = out.map { "channels=\($0.mNumberChannels) bytes=\($0.mDataByteSize)" }.joined(separator: ", ")
            logger.info("outOutputData layout: \(out.count) buffer(s): [\(description, privacy: .public)]")
        }

        for i in 0..<auOutputBuffers.count {
            auOutputBuffers[i].mDataByteSize = frameCount * UInt32(MemoryLayout<Float>.size)
        }

        var flags = AudioUnitRenderActionFlags()
        var timeStamp = AudioTimeStamp()
        timeStamp.mFlags = .sampleTimeValid
        timeStamp.mSampleTime = renderSampleTime
        renderSampleTime += Float64(frameCount)
        let status = AudioUnitRender(audioUnit, &flags, &timeStamp, 0, frameCount, auOutputBuffers.unsafeMutablePointer)
        guard status == noErr else {
            renderErrorCount += 1
            return status
        }

        var auOutputPeak: Float = 0
        for channel in 0..<auOutputBuffers.count {
            guard let src = auOutputBuffers[channel].mData?.assumingMemoryBound(to: Float.self) else { continue }
            for frame in 0..<Int(frameCount) {
                auOutputPeak = max(auOutputPeak, abs(src[frame]))
            }
        }
        maxAUOutputPeak = max(maxAUOutputPeak, auOutputPeak)

        // Re-interleave the AU's non-interleaved output into outOutputData's interleaved layout.
        let out = UnsafeMutableAudioBufferListPointer(outOutputData)
        guard let dst = out[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
        let channelCount = auOutputBuffers.count
        for channel in 0..<channelCount {
            guard let src = auOutputBuffers[channel].mData?.assumingMemoryBound(to: Float.self) else { continue }
            for frame in 0..<Int(frameCount) {
                dst[frame * channelCount + channel] = src[frame]
            }
        }

        var writtenPeak: Float = 0
        for i in 0..<(Int(frameCount) * channelCount) {
            writtenPeak = max(writtenPeak, abs(dst[i]))
        }
        maxWrittenOutputPeak = max(maxWrittenOutputPeak, writtenPeak)
        return noErr
    }

    fileprivate func supplyInput(frameCount: UInt32, into ioData: UnsafeMutablePointer<AudioBufferList>) {
        inputCallbackInvocationCount += 1
        guard let pendingInput, let auInputBuffers else { return }
        let src = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: pendingInput))
        guard let srcData = src[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let channelCount = auInputBuffers.count

        // Deinterleave the tap's captured buffer into per-channel scratch storage, then hand
        // that to whatever buffer list the AU actually provided in `ioData`.
        var inputPeak: Float = 0
        for channel in 0..<channelCount {
            guard let scratch = auInputBuffers[channel].mData?.assumingMemoryBound(to: Float.self) else { continue }
            for frame in 0..<Int(frameCount) {
                let sample = srcData[frame * channelCount + channel]
                scratch[frame] = sample
                inputPeak = max(inputPeak, abs(sample))
            }
        }
        maxInputPeak = max(maxInputPeak, inputPeak)

        let dst = UnsafeMutableAudioBufferListPointer(ioData)
        for channel in 0..<min(channelCount, dst.count) {
            guard let scratch = auInputBuffers[channel].mData, let dstData = dst[channel].mData else { continue }
            let byteCount = Int(frameCount) * MemoryLayout<Float>.size
            memcpy(dstData, scratch, byteCount)
            dst[channel].mDataByteSize = UInt32(byteCount)
        }
    }

    func stop() {
        // No early "guard isRunning" here: this must also clean up a partially-initialized
        // instance after a failed start() (isRunning is only set true on full success), or
        // whatever got created before the failure point — tap, aggregate device, AudioUnit,
        // scratch buffers — would leak. Every step below is individually guarded by validity
        // checks, so calling this on an already-clean instance is still a safe no-op.
        isRunning = false

        if aggregateDeviceID.isValid {
            if let deviceProcID {
                var err = AudioDeviceStop(aggregateDeviceID, deviceProcID)
                if err != noErr { logger.warning("Failed to stop aggregate device (status \(err))") }
                err = AudioDeviceDestroyIOProcID(aggregateDeviceID, deviceProcID)
                if err != noErr { logger.warning("Failed to destroy IO proc (status \(err))") }
                self.deviceProcID = nil
            }
            let err = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            if err != noErr { logger.warning("Failed to destroy aggregate device (status \(err))") }
            aggregateDeviceID = .unknown
        }

        if tapID.isValid {
            let err = AudioHardwareDestroyProcessTap(tapID)
            if err != noErr { logger.warning("Failed to destroy process tap (status \(err))") }
            tapID = .unknown
        }

        if let audioUnit {
            AudioUnitUninitialize(audioUnit)
            AudioComponentInstanceDispose(audioUnit)
        }
        audioUnit = nil

        if let auOutputBuffers {
            for buffer in auOutputBuffers {
                buffer.mData?.deallocate()
            }
            auOutputBuffers.unsafeMutablePointer.deallocate()
        }
        if let auInputBuffers {
            auInputBuffers.unsafeMutablePointer.deallocate()
        }
        auInputBuffers = nil
        auOutputBuffers = nil
        channelStorage.forEach { $0.deallocate() }
        channelStorage = []
    }

    deinit { stop() }
}

private func liveEffectHostInputCallback(
    inRefCon: UnsafeMutableRawPointer,
    ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    inTimeStamp: UnsafePointer<AudioTimeStamp>,
    inBusNumber: UInt32,
    inNumberFrames: UInt32,
    ioData: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    guard let ioData else { return noErr }
    let host = Unmanaged<LiveEffectHost>.fromOpaque(inRefCon).takeUnretainedValue()
    host.supplyInput(frameCount: inNumberFrames, into: ioData)
    return noErr
}

/// Raw Core Audio IO proc: runs directly on Core Audio's dedicated real-time thread. Must be a
/// context-free C function (no captures) — state reaches it only via `inClientData`.
private func liveEffectHostIOProc(
    inDevice: AudioObjectID,
    inNow: UnsafePointer<AudioTimeStamp>,
    inInputData: UnsafePointer<AudioBufferList>,
    inInputTime: UnsafePointer<AudioTimeStamp>,
    outOutputData: UnsafeMutablePointer<AudioBufferList>,
    inOutputTime: UnsafePointer<AudioTimeStamp>,
    inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inClientData else { return noErr }
    let host = Unmanaged<LiveEffectHost>.fromOpaque(inClientData).takeUnretainedValue()

    let bytesPerFrame = host.tapFormat.mBytesPerFrame
    guard bytesPerFrame > 0 else { return noErr }
    let frameCount = inInputData.pointee.mBuffers.mDataByteSize / bytesPerFrame
    guard frameCount > 0 else { return noErr }

    // Raw peak straight off inInputData, before any of our own deinterleave/AU-hosting code
    // touches it — isolates "the tap captured silence" from "our relay code lost the audio".
    if let raw = inInputData.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) {
        let sampleCount = Int(inInputData.pointee.mBuffers.mDataByteSize) / MemoryLayout<Float>.size
        var rawPeak: Float = 0
        for i in 0..<sampleCount { rawPeak = max(rawPeak, abs(raw[i])) }
        host.maxRawTapPeak = max(host.maxRawTapPeak, rawPeak)
    }

    host.pendingInput = inInputData
    let status = host.render(frameCount: frameCount, into: outOutputData)
    host.pendingInput = nil
    return status
}
