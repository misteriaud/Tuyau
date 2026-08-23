import Foundation
import os

/// A small SPSC ring buffer handing audio frames from the tap's IOProc thread to the
/// `AVAudioEngine` render thread. Protected by `os_unfair_lock` rather than true lock-free
/// atomics — the critical sections are a few memcpys, short enough that this is a reasonable
/// tradeoff of simplicity/correctness for a personal tool over pro-audio-grade wait-freedom.
final class AudioRingBuffer: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var channels: [[Float]]
    private let capacity: Int
    private var readIndex = 0
    private var writeIndex = 0
    private var count = 0

    init(channelCount: Int, capacity: Int) {
        self.capacity = capacity
        self.channels = Array(repeating: [Float](repeating: 0, count: capacity), count: channelCount)
    }

    /// Writes as many frames as fit; excess frames are dropped (the reader has fallen behind).
    /// Returns the number of frames actually written.
    @discardableResult
    func write(_ source: UnsafePointer<UnsafeMutablePointer<Float>>, frameCount: Int) -> Int {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        let framesToWrite = min(frameCount, capacity - count)
        guard framesToWrite > 0 else { return 0 }

        for channel in 0..<channels.count {
            let src = source[channel]
            for i in 0..<framesToWrite {
                channels[channel][(writeIndex + i) % capacity] = src[i]
            }
        }
        writeIndex = (writeIndex + framesToWrite) % capacity
        count += framesToWrite
        return framesToWrite
    }

    /// Reads up to `frameCount` frames into `destination`, zero-filling any shortfall (underrun).
    /// Returns the number of real (non-zero-filled) frames read.
    @discardableResult
    func read(into destination: UnsafePointer<UnsafeMutablePointer<Float>>, frameCount: Int) -> Int {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        let framesToRead = min(frameCount, count)

        for channel in 0..<channels.count {
            let dest = destination[channel]
            for i in 0..<framesToRead {
                dest[i] = channels[channel][(readIndex + i) % capacity]
            }
            for i in framesToRead..<frameCount {
                dest[i] = 0
            }
        }
        readIndex = (readIndex + framesToRead) % capacity
        count -= framesToRead
        return framesToRead
    }

    var framesAvailable: Int {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return count
    }
}
