import XCTest
@testable import AudioUnitHost

final class AudioRingBufferTests: XCTestCase {
    @discardableResult
    private func write(_ buffer: AudioRingBuffer, _ samples: [[Float]]) -> Int {
        let frameCount = samples[0].count
        let buffers: [UnsafeMutableBufferPointer<Float>] = samples.map { channel in
            let b = UnsafeMutableBufferPointer<Float>.allocate(capacity: frameCount)
            _ = b.initialize(from: channel)
            return b
        }
        defer { buffers.forEach { $0.deallocate() } }

        var pointers = buffers.map { $0.baseAddress! }
        return pointers.withUnsafeMutableBufferPointer { ptr in
            buffer.write(ptr.baseAddress!, frameCount: frameCount)
        }
    }

    private func read(_ buffer: AudioRingBuffer, channels: Int, frameCount: Int) -> [[Float]] {
        let buffers = (0..<channels).map { _ in UnsafeMutableBufferPointer<Float>.allocate(capacity: frameCount) }
        defer { buffers.forEach { $0.deallocate() } }

        var pointers = buffers.map { $0.baseAddress! }
        pointers.withUnsafeMutableBufferPointer { ptr in
            _ = buffer.read(into: ptr.baseAddress!, frameCount: frameCount)
        }

        return buffers.map { Array($0) }
    }

    func testReadWriteExactValues() {
        let buffer = AudioRingBuffer(channelCount: 2, capacity: 8)
        write(buffer, [[1, 2, 3], [10, 20, 30]])

        let output = read(buffer, channels: 2, frameCount: 3)
        XCTAssertEqual(output[0], [1, 2, 3])
        XCTAssertEqual(output[1], [10, 20, 30])
    }

    func testUnderrunZeroFills() {
        let buffer = AudioRingBuffer(channelCount: 1, capacity: 8)
        write(buffer, [[5, 6]])

        let output = read(buffer, channels: 1, frameCount: 4)
        XCTAssertEqual(output[0], [5, 6, 0, 0])
    }

    func testOverflowDropsExcessRatherThanCorrupting() {
        let buffer = AudioRingBuffer(channelCount: 1, capacity: 4)
        let written = write(buffer, [[1, 2, 3, 4, 5, 6]])

        XCTAssertEqual(written, 4, "Only capacity frames should be accepted")
        XCTAssertEqual(buffer.framesAvailable, 4)
    }

    func testFramesAvailableTracksState() {
        let buffer = AudioRingBuffer(channelCount: 1, capacity: 8)
        XCTAssertEqual(buffer.framesAvailable, 0)

        write(buffer, [[1, 2, 3]])
        XCTAssertEqual(buffer.framesAvailable, 3)

        read(buffer, channels: 1, frameCount: 2)
        XCTAssertEqual(buffer.framesAvailable, 1)
    }

    func testWrapAroundPreservesOrder() {
        let buffer = AudioRingBuffer(channelCount: 1, capacity: 4)
        write(buffer, [[1, 2, 3]])
        _ = read(buffer, channels: 1, frameCount: 2) // consume 2, leaving 1 in the buffer at a non-zero readIndex
        write(buffer, [[4, 5, 6]]) // wraps past the end of the backing array

        let output = read(buffer, channels: 1, frameCount: 4)
        XCTAssertEqual(output[0], [3, 4, 5, 6])
    }
}
