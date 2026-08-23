import Foundation
import AudioToolbox
import AVFoundation
import OSLog

/// Captures the full system audio mix (macOS 14.2+ Core Audio process tap API),
/// excluding this process's own output so playing the captured/processed audio
/// back through the system output doesn't feed into the next capture cycle.
@Observable
final class SystemAudioTap {

    private let logger = Logger(subsystem: "AudioUnitHost", category: "SystemAudioTap")

    private(set) var errorMessage: String?
    private(set) var isRunning = false

    private var tapID: AudioObjectID = .unknown
    private var aggregateDeviceID: AudioObjectID = .unknown
    private var deviceProcID: AudioDeviceIOProcID?
    private var tapStreamDescription: AudioStreamBasicDescription?

    private let ioQueue = DispatchQueue(label: "AudioUnitHost.SystemAudioTap.io", qos: .userInitiated)

    /// Sets up the tap + aggregate device and starts pulling audio, invoking `onBuffer` for
    /// every buffer delivered on the IO queue. Throws if any step of setup fails.
    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        guard !isRunning else { return }
        errorMessage = nil

        let ownProcessObjectID = try AudioObjectID.translatePIDToProcessObject(pid: ProcessInfo.processInfo.processIdentifier)

        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcessObjectID])
        tapDescription.uuid = UUID()
        tapDescription.muteBehavior = .unmuted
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

        guard var mutableStreamDescription = tapStreamDescription,
              let format = AVAudioFormat(streamDescription: &mutableStreamDescription) else {
            throw "Failed to build AVAudioFormat from tap stream description"
        }

        var newDeviceProcID: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&newDeviceProcID, aggregateDeviceID, ioQueue) { [weak self] _, inputData, _, _, _ in
            guard let self else { return }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil) else { return }
            onBuffer(buffer)
        }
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
    }

    deinit { stop() }
}
