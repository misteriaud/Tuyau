import Foundation
import AVFoundation
import OSLog

/// M1 proof-of-capture: drives `SystemAudioTap` and writes the captured audio straight to a
/// WAV file, so the tap + permission flow can be verified before any plugin hosting exists.
@Observable
final class SystemAudioCaptureRecorder: @unchecked Sendable {

    private let logger = Logger(subsystem: "AudioUnitHost", category: "SystemAudioCaptureRecorder")
    private let tap = SystemAudioTap()

    private(set) var isRecording = false
    private(set) var errorMessage: String?
    private(set) var lastRecordingURL: URL?

    private var file: AVAudioFile?

    func start() {
        guard !isRecording else { return }
        errorMessage = nil

        let url = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AudioUnitHost-Capture-\(Int(Date().timeIntervalSince1970)).wav")

        do {
            try tap.start { [weak self] buffer in
                guard let self else { return }
                do {
                    if self.file == nil {
                        let settings: [String: Any] = [
                            AVFormatIDKey: buffer.format.streamDescription.pointee.mFormatID,
                            AVSampleRateKey: buffer.format.sampleRate,
                            AVNumberOfChannelsKey: buffer.format.channelCount
                        ]
                        self.file = try AVAudioFile(
                            forWriting: url,
                            settings: settings,
                            commonFormat: .pcmFormatFloat32,
                            interleaved: buffer.format.isInterleaved
                        )
                    }
                    try self.file?.write(from: buffer)
                } catch {
                    self.logger.error("Write failed: \(error, privacy: .public)")
                }
            }
            lastRecordingURL = url
            isRecording = true
        } catch {
            errorMessage = error.localizedDescription
            logger.error("Failed to start capture: \(error, privacy: .public)")
        }
    }

    func stop() {
        guard isRecording else { return }
        tap.stop()
        file = nil
        isRecording = false
    }
}
