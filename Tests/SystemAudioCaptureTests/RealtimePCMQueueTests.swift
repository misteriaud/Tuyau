import XCTest
@testable import SystemAudioCapture

final class RealtimePCMQueueTests: XCTestCase {
    func testDequeuesCopiedPacketInFIFOOrder() {
        let queue = RealtimePCMQueue(capacity: 3, maximumFramesPerPacket: 4, maximumChannels: 2)
        let first: [Float] = [0.1, 0.2, 0.3, 0.4]
        let second: [Float] = [0.5, 0.6]

        first.withUnsafeBufferPointer {
            XCTAssertTrue(queue.tryEnqueue(interleaved: $0.baseAddress!, frameCount: 2, channelCount: 2, sampleRate: 48_000, sampleTime: 10))
        }
        second.withUnsafeBufferPointer {
            XCTAssertTrue(queue.tryEnqueue(interleaved: $0.baseAddress!, frameCount: 1, channelCount: 2, sampleRate: 48_000, sampleTime: 12))
        }

        XCTAssertEqual(queue.dequeue()?.samples, first)
        XCTAssertEqual(queue.dequeue()?.samples, second)
        XCTAssertNil(queue.dequeue())
        XCTAssertEqual(queue.diagnostics.enqueuedPacketCount, 2)
        XCTAssertEqual(queue.diagnostics.dequeuedPacketCount, 2)
    }

    func testFullQueueDropsInsteadOfBlocking() {
        let queue = RealtimePCMQueue(capacity: 2, maximumFramesPerPacket: 2, maximumChannels: 1)
        let samples: [Float] = [0.1, 0.2]
        samples.withUnsafeBufferPointer {
            XCTAssertTrue(queue.tryEnqueue(interleaved: $0.baseAddress!, frameCount: 2, channelCount: 1, sampleRate: 16_000, sampleTime: 0))
            XCTAssertFalse(queue.tryEnqueue(interleaved: $0.baseAddress!, frameCount: 2, channelCount: 1, sampleRate: 16_000, sampleTime: 2))
        }
        XCTAssertEqual(queue.diagnostics.droppedPacketCount, 1)
        XCTAssertEqual(queue.diagnostics.droppedFrameCount, 2)
    }

    func testOversizedPacketDropsWithoutWritingPastPreallocatedStorage() {
        let queue = RealtimePCMQueue(capacity: 3, maximumFramesPerPacket: 1, maximumChannels: 1)
        let samples: [Float] = [0.1, 0.2]
        samples.withUnsafeBufferPointer {
            XCTAssertFalse(queue.tryEnqueue(interleaved: $0.baseAddress!, frameCount: 2, channelCount: 1, sampleRate: 16_000, sampleTime: 0))
        }
        XCTAssertNil(queue.dequeue())
        XCTAssertEqual(queue.diagnostics.droppedFrameCount, 2)
    }
}
