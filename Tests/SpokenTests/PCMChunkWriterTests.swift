import AVFoundation
import XCTest
import SystemAudioCapture
@testable import Spoken

final class PCMChunkWriterTests: XCTestCase {
    private var rootURL: URL!

    override func setUpWithError() throws {
        rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: rootURL)
    }

    func testDownmixesAndWritesHandyCompatibleWAV() throws {
        let staging = rootURL.appendingPathComponent("staging")
        let archive = rootURL.appendingPathComponent("sessions/chunks")
        let writer = try PCMChunkWriter(stagingDirectory: staging, archiveDirectory: archive, chunkDuration: 0.001)
        let packet = RealtimePCMQueuePacket(frameCount: 48, channelCount: 2, sampleRate: 48_000, sampleTime: 0, samples: Array(repeating: 0.25, count: 96))
        let chunks = try writer.append(packet, observedAt: Date())
        XCTAssertEqual(chunks.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: chunks[0].url.path))
        XCTAssertEqual(chunks[0].url.pathExtension, "wav")
        XCTAssertFalse(chunks[0].url.lastPathComponent.contains("partial"))
        let file = try AVAudioFile(forReading: chunks[0].url)
        XCTAssertEqual(file.processingFormat.sampleRate, 16_000)
        XCTAssertEqual(file.processingFormat.channelCount, 1)
        XCTAssertEqual(file.fileFormat.commonFormat, .pcmFormatInt16)
        XCTAssertTrue(chunks[0].url.path.contains("sessions/chunks"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.appendingPathComponent("0.partial.wav").path))
    }
}
