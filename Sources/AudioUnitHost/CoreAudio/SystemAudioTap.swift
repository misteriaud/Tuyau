import Foundation
import AudioToolbox
import AVFoundation
import OSLog

/// Captures the full system audio mix (macOS 14.2+ Core Audio process tap API),
/// excluding this process's own output so playing the captured/processed audio
/// back through the system output doesn't feed into the next capture cycle.
///
/// Delivers buffers via `AudioDeviceCreateIOProcID` (a raw C callback running directly on Core
/// Audio's own dedicated real-time thread), not `AudioDeviceCreateIOProcIDWithBlock` (which
/// dispatches onto a plain `DispatchQueue`). Measured under real load: the DispatchQueue variant
/// only delivered ~60-75% of expected frames, since GCD scheduling isn't real-time-guaranteed and
/// Core Audio drops frames it can't hand off promptly rather than buffering them — audible as the
/// jitter/dropout artifacts this was built to fix.
@Observable
final class SystemAudioTap: @unchecked Sendable {

    private let logger = Logger(subsystem: "AudioUnitHost", category: "SystemAudioTap")

    private(set) var errorMessage: String?
    private(set) var isRunning = false
    private(set) var format: AVAudioFormat?

    private var tapID: AudioObjectID = .unknown
    private var aggregateDeviceID: AudioObjectID = .unknown
    private var deviceProcID: AudioDeviceIOProcID?
    private var tapStreamDescription: AudioStreamBasicDescription?

    /// Read on Core Audio's real-time IO thread by `systemAudioTapIOProc` below via the
    /// `inClientData` opaque pointer — set before `AudioDeviceStart` and cleared in `stop()`,
    /// both on whatever thread the caller uses (setup/teardown, not the hot path).
    fileprivate var onBufferHandler: (@Sendable (AVAudioPCMBuffer) -> Void)?
    fileprivate var renderFormat: AVAudioFormat?

    /// Sets up the tap + aggregate device and starts pulling audio, invoking `onBuffer` for
    /// every buffer delivered on Core Audio's real-time IO thread. Throws if any step of setup fails.
    ///
    /// - Parameter muteBehavior: `.unmuted` (the default) lets the tapped audio keep playing
    ///   through the hardware in addition to being captured — appropriate for recording, since it
    ///   doesn't interrupt what the user is listening to. `.muted` silences the original at the
    ///   hardware so only what the caller does with the captured audio is heard — required for
    ///   live insert processing, or the original plays back alongside (and usually drowns out)
    ///   whatever gets reintroduced after processing.
    /// - Parameter bufferFrameSize: IO buffer size in frames, `nil` to leave the system default
    ///   (typically 512, ~11ms). Larger trades added latency for more scheduling slack per callback.
    func start(
        muteBehavior: CATapMuteBehavior = .unmuted,
        bufferFrameSize: UInt32? = nil,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) throws {
        guard !isRunning else { return }
        errorMessage = nil
        onBufferHandler = onBuffer

        let ownProcessObjectID = try AudioObjectID.translatePIDToProcessObject(pid: ProcessInfo.processInfo.processIdentifier)

        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcessObjectID])
        tapDescription.uuid = UUID()
        tapDescription.muteBehavior = muteBehavior
        tapDescription.isPrivate = true

        var newTapID: AudioObjectID = .unknown
        var err = AudioHardwareCreateProcessTap(tapDescription, &newTapID)
        guard err == noErr else { throw "Failed to create process tap (status \(err))" }
        tapID = newTapID

        let streamDescription = try tapID.readTapStreamBasicDescription()
        tapStreamDescription = streamDescription

        let systemOutputID = try AudioObjectID.readDefaultSystemOutputDevice()
        let outputUID = try systemOutputID.readDeviceUID()

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AudioUnitHost-Tap",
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

        if let bufferFrameSize {
            try newAggregateDeviceID.setBufferFrameSize(bufferFrameSize)
        }
        logger.info("Aggregate device buffer frame size: \((try? newAggregateDeviceID.readBufferFrameSize()) ?? 0)")

        guard var mutableStreamDescription = tapStreamDescription,
              let format = AVAudioFormat(streamDescription: &mutableStreamDescription) else {
            throw "Failed to build AVAudioFormat from tap stream description"
        }
        self.format = format
        renderFormat = format

        var newDeviceProcID: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcID(aggregateDeviceID, systemAudioTapIOProc, Unmanaged.passUnretained(self).toOpaque(), &newDeviceProcID)
        guard err == noErr, let procID = newDeviceProcID else { throw "Failed to create device IO proc (status \(err))" }
        deviceProcID = procID

        err = AudioDeviceStart(aggregateDeviceID, procID)
        guard err == noErr else { throw "Failed to start aggregate device (status \(err))" }

        isRunning = true
        logger.info("System audio tap started (tap #\(newTapID), aggregate #\(newAggregateDeviceID))")
    }

    func stop() {
        guard isRunning else { return }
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

        onBufferHandler = nil
        renderFormat = nil
        format = nil
    }

    deinit { stop() }
}

/// Raw Core Audio IO proc: runs directly on Core Audio's dedicated real-time thread. Must be a
/// context-free C function (no captures) — state reaches it only via `inClientData`.
private func systemAudioTapIOProc(
    inDevice: AudioObjectID,
    inNow: UnsafePointer<AudioTimeStamp>,
    inInputData: UnsafePointer<AudioBufferList>,
    inInputTime: UnsafePointer<AudioTimeStamp>,
    outOutputData: UnsafeMutablePointer<AudioBufferList>,
    inOutputTime: UnsafePointer<AudioTimeStamp>,
    inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inClientData else { return noErr }
    let tap = Unmanaged<SystemAudioTap>.fromOpaque(inClientData).takeUnretainedValue()
    guard let format = tap.renderFormat,
          let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inInputData, deallocator: nil)
    else { return noErr }
    tap.onBufferHandler?(buffer)
    return noErr
}
