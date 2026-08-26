import AppKit
import AudioToolbox
import Foundation
import SystemAudioCapture

@MainActor
@Observable
final class SpokenSessionCoordinator {
    enum State: String { case ready, starting, recording, finalizing, failed }

    private let archive: ArchiveStore
    private let asr: any ASREngine
    private let preflight: (@Sendable () async throws -> Bool)?
    private var captureSession: SystemMixCaptureSession?
    private var pcmQueue: RealtimePCMQueue?
    private var drainTask: Task<Void, Never>?
    /// A deliberately serial local-ASR worker. Capture draining never awaits this task; when ASR
    /// is slower than real time, finalized WAV chunks accumulate as durable backlog instead.
    private var transcriptionTask: Task<Void, Never>?
    private var writer: PCMChunkWriter?
    private var sessionID: UUID?
    private var startedAt: Date?

    private(set) var state: State = .ready
    private(set) var errorMessage: String?
    private(set) var latestTranscript = ""
    private(set) var elapsed: TimeInterval = 0
    private(set) var droppedPackets: UInt64 = 0
    private(set) var backlogCount = 0

    init(archive: ArchiveStore, asr: any ASREngine = HandyASREngine(), preflight: (@Sendable () async throws -> Bool)? = nil) {
        self.archive = archive
        self.asr = asr
        if let preflight {
            self.preflight = preflight
        } else if let handy = asr as? HandyASREngine {
            self.preflight = { try await handy.isSelectedModelInstalled() }
        } else {
            self.preflight = nil
        }
    }

    var isRecording: Bool { state == .recording }

    func start() {
        guard state == .ready else { return }
        errorMessage = nil
        latestTranscript = ""
        state = .starting
        Task {
            do {
                if let preflight, !(try await preflight()) {
                    throw ASRError.selectedModelUnavailable((asr as? HandyASREngine)?.modelID ?? HandyASREngine.defaultModelID)
                }
                let id = UUID()
                let now = Date()
                let deviceName = try? AudioObjectID.readDefaultSystemOutputDevice().readDeviceName()
                let frontmostName = NSWorkspace.shared.frontmostApplication?.localizedName
                // Commit the session before creating a tap. A crash after this point remains
                // discoverable and is never mistaken for an unrecorded session.
                try await archive.createSession(id: id, startedAt: now, deviceName: deviceName, frontmostAppName: frontmostName)
                beginCapture(id: id, startedAt: now)
            } catch {
                state = .failed
                errorMessage = error.localizedDescription
            }
        }
    }

    private func beginCapture(id: UUID, startedAt: Date) {
        guard state == .starting else { return }
        do {
            let root = ArchiveStore.defaultRootURL
            let staging = root.appendingPathComponent("staging/\(id.uuidString)", isDirectory: true)
            let day = ISO8601DateFormatter().string(from: startedAt).prefix(10).replacingOccurrences(of: "-", with: "/")
            let archive = root.appendingPathComponent("sessions/\(day)/\(id.uuidString)/chunks", isDirectory: true)
            let queue = RealtimePCMQueue(capacity: 256, maximumFramesPerPacket: 16_384, maximumChannels: 2)
            let writer = try PCMChunkWriter(stagingDirectory: staging, archiveDirectory: archive)
            let capture = SystemMixCaptureSession(configuration: .init(mode: .observe, aggregateDeviceName: "Spoken-SystemMix", bufferFrameSize: 4_096))
            try capture.start { input, _, frameCount, format, timestamp in
                guard let audio = input.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
                _ = queue.tryEnqueue(interleaved: audio, frameCount: frameCount, channelCount: format.mChannelsPerFrame, sampleRate: format.mSampleRate, sampleTime: timestamp.mSampleTime)
                return noErr
            }
            captureSession = capture
            pcmQueue = queue
            self.writer = writer
            sessionID = id
            self.startedAt = startedAt
            state = .recording
            startDrainLoop()
        } catch {
            state = .failed
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        guard state == .recording else { return }
        state = .finalizing
        captureSession?.stop()
        captureSession = nil
        drainTask?.cancel()
        drainTask = nil
        // Stop producer first, then drain every packet it already copied into the bounded queue.
        drainAvailablePackets()
        let writer = writer
        let sessionID = sessionID
        let startedAt = startedAt
        Task {
            if let finalChunk = try? writer?.finish(), let sessionID, let startedAt {
                enqueueTranscription(finalChunk, sessionID: sessionID, sessionStart: startedAt)
            }
            await transcriptionTask?.value
            if let sessionID { try? await archive.finishSession(id: sessionID, endedAt: Date()) }
            await MainActor.run {
                self.writer = nil
                self.transcriptionTask = nil
                self.pcmQueue = nil
                self.sessionID = nil
                self.startedAt = nil
                self.state = .ready
            }
        }
    }

    private func startDrainLoop() {
        drainTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.drainAvailablePackets()
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    private func drainAvailablePackets() {
        guard let queue = pcmQueue, let writer, let sessionID, let startedAt else { return }
        droppedPackets = queue.diagnostics.droppedPacketCount
        elapsed = Date().timeIntervalSince(startedAt)
        while let packet = queue.dequeue() {
            do {
                for chunk in try writer.append(packet, observedAt: Date()) {
                    enqueueTranscription(chunk, sessionID: sessionID, sessionStart: startedAt)
                }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func enqueueTranscription(_ chunk: WrittenChunk, sessionID: UUID, sessionStart: Date) {
        backlogCount += 1
        let previous = transcriptionTask
        transcriptionTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await self.process(chunk, sessionID: sessionID, sessionStart: sessionStart)
        }
    }

    private func process(_ chunk: WrittenChunk, sessionID: UUID, sessionStart: Date) async {
        defer { backlogCount -= 1 }
        do {
            try await archive.stageChunk(id: chunk.id, sessionID: sessionID, sequence: chunk.sequence, startedAt: chunk.startedAt, endedAt: chunk.endedAt, url: chunk.url)
            try await archive.markChunk(id: chunk.id, state: .transcribing)
            let result = try await asr.transcribe(audioURL: chunk.url, duration: chunk.endedAt.timeIntervalSince(chunk.startedAt))
            try await archive.saveTranscript(chunkID: chunk.id, sessionID: sessionID, sessionStart: sessionStart, result: result)
            if !result.text.isEmpty { latestTranscript = result.text }
        } catch {
            try? await archive.markChunk(id: chunk.id, state: .failed, error: error.localizedDescription)
            errorMessage = error.localizedDescription
        }
    }
}
