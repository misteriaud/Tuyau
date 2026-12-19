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
///
/// Follows the system default output device: an aggregate device is permanently bound to the
/// output device it was created with, so when the user switches output (speakers → headphones,
/// etc.) the tap + aggregate routing is rebuilt around the new device while the same AudioUnit
/// instance stays alive — preserving the plugin's parameters and any open plugin UI window.
@Observable
final class LiveEffectHost: @unchecked Sendable {
    private let logger = Logger(subsystem: "Tuyau", category: "LiveEffectHost")

    private(set) var errorMessage: String?
    private(set) var isRunning = false

    /// Touched only from the real-time IO thread (single-threaded per cycle, no lock needed) —
    /// read from tests/diagnostics after stopping.
    private(set) var renderCallCount = 0
    private(set) var renderErrorCount = 0
    /// Incremented every time the routing is rebuilt to follow a default-output-device change —
    /// lets tests/diagnostics confirm a device switch actually triggered a rebuild.
    private(set) var routingRebuildCount = 0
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

    /// UID of the output device the current aggregate device is routed to; updated when the
    /// host follows a change of the system's default output device.
    private(set) var outputDeviceUID: String?

    /// Remembered so a default-output-device change can rebuild the routing around the same
    /// AudioUnit (keeping the user's plugin parameters and open plugin UI window intact).
    private var currentEffect: AudioComponentDescription?
    private var currentBufferFrameSize: UInt32 = 4096
    private var tapUUID: UUID?
    private var auConfiguredFormat: AudioStreamBasicDescription?

    private let outputDeviceMonitor: DefaultOutputDeviceChangeMonitoring

    /// Called on the main actor immediately before the host disposes its AudioUnit. A plugin UI
    /// window's view holds a reference to that AudioUnit, so it must be closed first (the same
    /// ordering `AppCoordinator.loadPlugin`/`unloadPlugin` already follow). Needed because a
    /// failed device-switch rebuild is another path that disposes the AudioUnit while a window
    /// may still be open.
    var onWillDisposeAudioUnit: (@MainActor @Sendable () -> Void)?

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

    /// `outputDeviceMonitor` is injectable so tests can exercise the device-switch notification
    /// wiring without changing the Mac's real default output device.
    init(outputDeviceMonitor: DefaultOutputDeviceChangeMonitoring = DefaultOutputDeviceMonitor()) {
        self.outputDeviceMonitor = outputDeviceMonitor
    }

    func start(effect componentDescription: AudioComponentDescription, bufferFrameSize: UInt32 = 4096) {
        guard !isRunning else { return }
        errorMessage = nil
        renderCallCount = 0
        renderErrorCount = 0
        routingRebuildCount = 0
        maxInputPeak = 0
        maxAUOutputPeak = 0
        maxWrittenOutputPeak = 0
        maxRawTapPeak = 0
        inputCallbackInvocationCount = 0
        renderSampleTime = 0
        loggedOutputLayout = false
        currentEffect = componentDescription
        currentBufferFrameSize = bufferFrameSize

        do {
            try startOrThrow(effect: componentDescription, bufferFrameSize: bufferFrameSize)
        } catch {
            errorMessage = error.localizedDescription
            logger.error("Failed to start live effect host: \(error, privacy: .public)")
            stop()
        }
    }

    private func startOrThrow(effect componentDescription: AudioComponentDescription, bufferFrameSize: UInt32) throws {
        try createTap()
        let newOutputDeviceUID = try createAggregateDevice(bufferFrameSize: bufferFrameSize)
        allocateScratchBuffers(channelCount: Int(tapFormat.mChannelsPerFrame))

        var searchDescription = componentDescription
        guard let component = AudioComponentFindNext(nil, &searchDescription) else {
            throw "Audio component not found"
        }
        var unit: AudioUnit?
        let instantiateStatus = AudioComponentInstanceNew(component, &unit)
        guard instantiateStatus == noErr, let unit else {
            throw "Failed to instantiate audio unit (status \(instantiateStatus))"
        }

        let auFormat = Self.makeAUFormat(from: tapFormat)
        do {
            try configureAudioUnit(unit, format: auFormat)
            let initStatus = AudioUnitInitialize(unit)
            guard initStatus == noErr else { throw "Failed to initialize audio unit (status \(initStatus))" }
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
        audioUnit = unit
        auConfiguredFormat = auFormat

        try startDeviceIOProc()

        outputDeviceUID = newOutputDeviceUID
        isRunning = true
        logger.info("Live effect host started (tap #\(self.tapID), aggregate #\(self.aggregateDeviceID), output \(newOutputDeviceUID, privacy: .public), format \(String(describing: self.tapFormat)))")

        outputDeviceMonitor.startObserving { [weak self] in
            self?.defaultOutputDeviceDidChange()
        }
    }

    /// Creates the system-audio process tap (everything except this app's own output) and reads
    /// its stream format — the only source of the sample rate/channel layout the AU is configured
    /// for.
    private func createTap() throws {
        let ownProcessObjectID = try AudioObjectID.translatePIDToProcessObject(pid: ProcessInfo.processInfo.processIdentifier)

        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcessObjectID])
        let uuid = UUID()
        tapDescription.uuid = uuid
        tapDescription.muteBehavior = .muted
        tapDescription.isPrivate = true

        var newTapID: AudioObjectID = .unknown
        let err = AudioHardwareCreateProcessTap(tapDescription, &newTapID)
        guard err == noErr else { throw "Failed to create process tap (status \(err))" }
        tapID = newTapID
        tapUUID = uuid
        tapFormat = try newTapID.readTapStreamBasicDescription()
    }

    /// Creates the aggregate device that combines the current tap with the currently selected
    /// default output device as its main sub-device, and returns that device's UID.
    private func createAggregateDevice(bufferFrameSize: UInt32) throws -> String {
        guard let tapUUID else { throw "No tap UUID available for aggregate device" }

        let systemOutputID = try AudioObjectID.readDefaultOutputDevice()
        let outputUID = try systemOutputID.readDeviceUID()

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Tuyau-LiveEffect",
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
                    kAudioSubTapUIDKey: tapUUID.uuidString
                ]
            ]
        ]

        var newAggregateDeviceID: AudioObjectID = .unknown
        let err = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &newAggregateDeviceID)
        guard err == noErr else { throw "Failed to create aggregate device (status \(err))" }
        aggregateDeviceID = newAggregateDeviceID

        try newAggregateDeviceID.setBufferFrameSize(bufferFrameSize)
        return outputUID
    }

    /// Scratch buffers sized generously above the requested IO buffer size — the actual per-cycle
    /// frame count is read from inInputData each callback, never assumed.
    private func allocateScratchBuffers(channelCount: Int) {
        freeScratchBuffers()
        maxFrameCount = Int(currentBufferFrameSize) * 2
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
    }

    private func freeScratchBuffers() {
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

    /// Non-interleaved Float32 is the conventional AudioUnit-facing format; the tap's own format
    /// is interleaved (confirmed empirically), so this is what the (de)interleaving in
    /// `render`/`supplyInput` bridges to/from.
    private static func makeAUFormat(from tapFormat: AudioStreamBasicDescription) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: tapFormat.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: tapFormat.mChannelsPerFrame,
            mBitsPerChannel: 32,
            mReserved: 0
        )
    }

    private static func formatsMatch(_ lhs: AudioStreamBasicDescription?, _ rhs: AudioStreamBasicDescription) -> Bool {
        guard let lhs else { return false }
        return lhs.mSampleRate == rhs.mSampleRate
            && lhs.mChannelsPerFrame == rhs.mChannelsPerFrame
            && lhs.mFormatID == rhs.mFormatID
            && lhs.mFormatFlags == rhs.mFormatFlags
    }

    private func configureAudioUnit(_ unit: AudioUnit, format auFormat: AudioStreamBasicDescription) throws {
        var format = auFormat
        var err = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        guard err == noErr else { throw "Failed to set AU input format (status \(err))" }
        err = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        guard err == noErr else { throw "Failed to set AU output format (status \(err))" }

        var renderCallback = AURenderCallbackStruct(
            inputProc: liveEffectHostInputCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        err = AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &renderCallback, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        guard err == noErr else { throw "Failed to set AU render callback (status \(err))" }

        // Must be set before AudioUnitInitialize, or the AU defaults to a much smaller slice
        // size (observed 1156 frames) and rejects any AudioUnitRender call asking for more —
        // kAudioUnitErr_TooManyFramesToProcess.
        var maxFrames = UInt32(maxFrameCount)
        err = AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, UInt32(MemoryLayout<UInt32>.size))
        guard err == noErr else { throw "Failed to set max frames per slice (status \(err))" }
    }

    private func startDeviceIOProc() throws {
        var newDeviceProcID: AudioDeviceIOProcID?
        let err = AudioDeviceCreateIOProcID(aggregateDeviceID, liveEffectHostIOProc, Unmanaged.passUnretained(self).toOpaque(), &newDeviceProcID)
        guard err == noErr, let procID = newDeviceProcID else { throw "Failed to create device IO proc (status \(err))" }
        deviceProcID = procID

        let startErr = AudioDeviceStart(aggregateDeviceID, procID)
        guard startErr == noErr else { throw "Failed to start aggregate device (status \(startErr))" }
    }

    /// Stops and destroys the device IOProc, aggregate device and process tap — everything
    /// tied to the current output device + tap format — while leaving the AudioUnit, its
    /// configured state and scratch buffers alone for a rebuild around a new output device.
    private func tearDownRouting() {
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
        tapUUID = nil
    }

    /// Rebuilds the tap + aggregate routing against the currently selected default output
    /// device while keeping the same AudioUnit instance (so plugin parameters and an open plugin
    /// UI window survive the switch). Internal rather than private so tests can exercise the
    /// device-switch path without changing the Mac's real default output device.
    func rebuildRoutingForDeviceSwitch() throws {
        // An aggregate device is permanently bound to the output device it was created with, so
        // following a device switch means tearing the old routing down and creating new routing.
        tearDownRouting()

        try createTap()
        if channelStorage.count != Int(tapFormat.mChannelsPerFrame) {
            allocateScratchBuffers(channelCount: Int(tapFormat.mChannelsPerFrame))
        }
        let newOutputDeviceUID = try createAggregateDevice(bufferFrameSize: currentBufferFrameSize)

        // The new output device (seen through the tap's format) may run at a different sample
        // rate or channel count than the old one; the AU has to be told about the new format,
        // which needs an uninitialize/reinitialize cycle. It's the same instance, so the user's
        // plugin parameters and any open plugin view keep working.
        if let audioUnit {
            let newFormat = Self.makeAUFormat(from: tapFormat)
            if !Self.formatsMatch(auConfiguredFormat, newFormat) {
                AudioUnitUninitialize(audioUnit)
                try configureAudioUnit(audioUnit, format: newFormat)
                let status = AudioUnitInitialize(audioUnit)
                guard status == noErr else { throw "Failed to reinitialize audio unit (status \(status))" }
                auConfiguredFormat = newFormat
            }
        }

        try startDeviceIOProc()
        outputDeviceUID = newOutputDeviceUID
        // The new aggregate device starts a fresh stream time base; reset the render sample time
        // so the first render pass against it doesn't look like a continuation of the old one.
        renderSampleTime = 0
        routingRebuildCount += 1
        logger.info("Rebuilt live effect routing for output device \(newOutputDeviceUID, privacy: .public)")
    }

    /// System default output device changed while running: rebuild routing around the new device.
    /// Notifications that resolve to the same UID we're already routed to (duplicates, or a
    /// property notification that didn't actually change the output) are ignored.
    private func defaultOutputDeviceDidChange() {
        guard isRunning else { return }
        if let newUID = try? AudioObjectID.readDefaultOutputDevice().readDeviceUID(), newUID == outputDeviceUID {
            return
        }

        logger.info("Default output device changed; rebuilding live effect routing")
        do {
            try rebuildRoutingForDeviceSwitch()
        } catch {
            errorMessage = error.localizedDescription
            logger.error("Failed to follow default output device change: \(error, privacy: .public)")
            stop()
        }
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
        outputDeviceMonitor.stopObserving()

        tearDownRouting()

        if let audioUnit {
            notifyWillDisposeAudioUnit()
            AudioUnitUninitialize(audioUnit)
            AudioComponentInstanceDispose(audioUnit)
        }
        audioUnit = nil
        auConfiguredFormat = nil
        currentEffect = nil
        outputDeviceUID = nil

        freeScratchBuffers()
    }

    /// Notifies whoever owns the plugin UI window (see `AppCoordinator`) before the AudioUnit is
    /// disposed, since the window's view holds a reference to it. The host's own callers on the
    /// main actor run synchronously on the main thread; anything else (e.g. `deinit`) hops there
    /// synchronously so the window is guaranteed closed before disposal.
    private func notifyWillDisposeAudioUnit() {
        guard let callback = onWillDisposeAudioUnit else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { callback() }
        } else {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated { callback() }
            }
        }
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
