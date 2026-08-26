import Foundation
import AudioToolbox

public enum SystemMixMode: Sendable {
    /// Observe the mix while macOS continues to send original audio to the output device.
    case observe
    /// Mute original output; the render handler must write replacement audio to output.
    case intercept
}

public struct SystemMixCaptureConfiguration: Sendable {
    public let mode: SystemMixMode
    public let aggregateDeviceName: String
    public let bufferFrameSize: UInt32?
    public let excludeOwnProcess: Bool

    public init(
        mode: SystemMixMode,
        aggregateDeviceName: String,
        bufferFrameSize: UInt32? = nil,
        excludeOwnProcess: Bool = true
    ) {
        self.mode = mode
        self.aggregateDeviceName = aggregateDeviceName
        self.bufferFrameSize = bufferFrameSize
        self.excludeOwnProcess = excludeOwnProcess
    }
}

public struct SystemMixCaptureDiagnostics: Sendable, Equatable {
    public fileprivate(set) var callbackCount: UInt64 = 0
    public fileprivate(set) var callbackErrorCount: UInt64 = 0
    public fileprivate(set) var capturedFrameCount: UInt64 = 0
    public fileprivate(set) var lastStatus: Int32 = Int32(noErr)

    public init() {}
}

public enum SystemMixCaptureError: Error, LocalizedError, Equatable {
    case alreadyRunning
    case invalidFormat
    case coreAudio(operation: String, status: OSStatus)

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            "System mix capture is already running."
        case .invalidFormat:
            "Core Audio returned an invalid tap stream format."
        case let .coreAudio(operation, status):
            "Core Audio failed to \(operation) (status \(status))."
        }
    }
}

/// The audio-buffer pointers passed to this handler are borrowed and valid only until it returns.
/// The handler runs on Core Audio's real-time thread. It must not allocate, block, write files,
/// invoke Swift concurrency, or retain either buffer pointer.
public typealias SystemMixRenderHandler = @Sendable (
    _ input: UnsafePointer<AudioBufferList>,
    _ output: UnsafeMutablePointer<AudioBufferList>,
    _ frameCount: UInt32,
    _ format: AudioStreamBasicDescription,
    _ inputTime: AudioTimeStamp
) -> OSStatus

/// Owns one temporary macOS process tap and aggregate device. It has no archive, UI, persistence,
/// or transcription policy. A session is stateful only for the lifetime of the OS audio resources.
public final class SystemMixCaptureSession: @unchecked Sendable {
    private let configuration: SystemMixCaptureConfiguration
    private var tapID: AudioObjectID = .unknown
    private var aggregateDeviceID: AudioObjectID = .unknown
    private var deviceProcID: AudioDeviceIOProcID?
    private var renderHandler: SystemMixRenderHandler?

    public private(set) var isRunning = false
    public private(set) var format: AudioStreamBasicDescription?
    public private(set) var diagnostics = SystemMixCaptureDiagnostics()

    public init(configuration: SystemMixCaptureConfiguration) {
        self.configuration = configuration
    }

    /// Creates the private tap and aggregate device but does not start the I/O callback. Apps that
    /// must configure an in-callback processor from the native stream format (Tuyau's Audio Unit
    /// host) call this before `start(handler:)`.
    public func prepare() throws {
        guard !isRunning, !aggregateDeviceID.isValid else { throw SystemMixCaptureError.alreadyRunning }
        diagnostics = SystemMixCaptureDiagnostics()
        do {
            try prepareOrThrow()
        } catch {
            stop()
            throw error
        }
    }

    public func start(handler: @escaping SystemMixRenderHandler) throws {
        guard !isRunning else { throw SystemMixCaptureError.alreadyRunning }
        do {
            if !aggregateDeviceID.isValid { try prepare() }
            renderHandler = handler
            try startIOProc()
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    private func prepareOrThrow() throws {
        let excluded: [AudioObjectID]
        if configuration.excludeOwnProcess {
            excluded = [try AudioObjectID.translatePIDToProcessObject(pid: ProcessInfo.processInfo.processIdentifier)]
        } else {
            excluded = []
        }

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = configuration.mode == .intercept ? .muted : .unmuted

        var newTapID: AudioObjectID = .unknown
        var status = AudioHardwareCreateProcessTap(description, &newTapID)
        guard status == noErr else {
            throw SystemMixCaptureError.coreAudio(operation: "create process tap", status: status)
        }
        tapID = newTapID

        let streamFormat = try newTapID.readTapStreamBasicDescription()
        guard streamFormat.mBytesPerFrame > 0, streamFormat.mChannelsPerFrame > 0 else {
            throw SystemMixCaptureError.invalidFormat
        }
        format = streamFormat

        let outputDevice = try AudioObjectID.readDefaultSystemOutputDevice()
        let outputUID = try outputDevice.readDeviceUID()
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: configuration.aggregateDeviceName,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString
            ]]
        ]

        var newAggregateID: AudioObjectID = .unknown
        status = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &newAggregateID)
        guard status == noErr else {
            throw SystemMixCaptureError.coreAudio(operation: "create aggregate device", status: status)
        }
        aggregateDeviceID = newAggregateID

        if let frames = configuration.bufferFrameSize {
            try newAggregateID.setBufferFrameSize(frames)
        }

    }

    private func startIOProc() throws {
        var newProcID: AudioDeviceIOProcID?
        var status = AudioDeviceCreateIOProcID(aggregateDeviceID, systemMixCaptureIOProc, Unmanaged.passUnretained(self).toOpaque(), &newProcID)
        guard status == noErr, let newProcID else {
            throw SystemMixCaptureError.coreAudio(operation: "create device I/O procedure", status: status)
        }
        deviceProcID = newProcID
        status = AudioDeviceStart(aggregateDeviceID, newProcID)
        guard status == noErr else {
            throw SystemMixCaptureError.coreAudio(operation: "start aggregate device", status: status)
        }
    }

    public func stop() {
        isRunning = false
        if aggregateDeviceID.isValid {
            if let deviceProcID {
                _ = AudioDeviceStop(aggregateDeviceID, deviceProcID)
                _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, deviceProcID)
                self.deviceProcID = nil
            }
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = .unknown
        }
        if tapID.isValid {
            _ = AudioHardwareDestroyProcessTap(tapID)
            tapID = .unknown
        }
        renderHandler = nil
        format = nil
    }

    deinit { stop() }

    fileprivate func render(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>,
        frameCount: UInt32,
        inputTime: AudioTimeStamp
    ) -> OSStatus {
        diagnostics.callbackCount += 1
        diagnostics.capturedFrameCount += UInt64(frameCount)
        guard let format, let renderHandler else { return noErr }
        let status = renderHandler(input, output, frameCount, format, inputTime)
        diagnostics.lastStatus = Int32(status)
        if status != noErr { diagnostics.callbackErrorCount += 1 }
        return status
    }
}

private func systemMixCaptureIOProc(
    inDevice: AudioObjectID,
    inNow: UnsafePointer<AudioTimeStamp>,
    inInputData: UnsafePointer<AudioBufferList>,
    inInputTime: UnsafePointer<AudioTimeStamp>,
    outOutputData: UnsafeMutablePointer<AudioBufferList>,
    inOutputTime: UnsafePointer<AudioTimeStamp>,
    inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inClientData else { return noErr }
    let session = Unmanaged<SystemMixCaptureSession>.fromOpaque(inClientData).takeUnretainedValue()
    guard let format = session.format, format.mBytesPerFrame > 0 else { return noErr }
    let frameCount = inInputData.pointee.mBuffers.mDataByteSize / format.mBytesPerFrame
    guard frameCount > 0 else { return noErr }
    return session.render(input: inInputData, output: outOutputData, frameCount: frameCount, inputTime: inInputTime.pointee)
}
