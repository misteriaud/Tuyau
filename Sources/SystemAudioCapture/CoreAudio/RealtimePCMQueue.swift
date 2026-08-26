import Darwin
import Foundation

public struct RealtimePCMQueuePacket: Sendable {
    public let frameCount: UInt32
    public let channelCount: UInt32
    public let sampleRate: Double
    public let sampleTime: Float64
    public let samples: [Float]

    public init(frameCount: UInt32, channelCount: UInt32, sampleRate: Double, sampleTime: Float64, samples: [Float]) {
        self.frameCount = frameCount
        self.channelCount = channelCount
        self.sampleRate = sampleRate
        self.sampleTime = sampleTime
        self.samples = samples
    }
}

public struct RealtimePCMQueueDiagnostics: Sendable, Equatable {
    public fileprivate(set) var enqueuedPacketCount: UInt64 = 0
    public fileprivate(set) var droppedPacketCount: UInt64 = 0
    public fileprivate(set) var droppedFrameCount: UInt64 = 0
    public fileprivate(set) var dequeuedPacketCount: UInt64 = 0

    public init() {}

    fileprivate init(
        enqueuedPacketCount: UInt64,
        droppedPacketCount: UInt64,
        droppedFrameCount: UInt64,
        dequeuedPacketCount: UInt64
    ) {
        self.enqueuedPacketCount = enqueuedPacketCount
        self.droppedPacketCount = droppedPacketCount
        self.droppedFrameCount = droppedFrameCount
        self.dequeuedPacketCount = dequeuedPacketCount
    }
}

/// Fixed-storage single-producer/single-consumer queue for moving interleaved Float32 PCM out of
/// a real-time callback. `tryEnqueue` makes no allocation and takes no lock. `dequeue` allocates
/// its returned Swift array and therefore must never run on the Core Audio callback thread.
public final class RealtimePCMQueue: @unchecked Sendable {
    private struct Slot {
        let samples: UnsafeMutablePointer<Float>
        var frameCount: UInt32 = 0
        var channelCount: UInt32 = 0
        var sampleRate: Double = 0
        var sampleTime: Float64 = 0
    }

    private let capacity: Int32
    private let maximumSamplesPerPacket: Int
    private var slots: UnsafeMutablePointer<Slot>
    private var writeIndex: Int32 = 0
    private var readIndex: Int32 = 0
    private var enqueuedCount: Int64 = 0
    private var droppedCount: Int64 = 0
    private var droppedFrames: Int64 = 0
    private var dequeuedCount: Int64 = 0

    public init(capacity: Int, maximumFramesPerPacket: Int, maximumChannels: Int) {
        precondition(capacity > 1)
        precondition(maximumFramesPerPacket > 0)
        precondition(maximumChannels > 0)
        self.capacity = Int32(capacity)
        maximumSamplesPerPacket = maximumFramesPerPacket * maximumChannels
        slots = UnsafeMutablePointer<Slot>.allocate(capacity: capacity)
        for index in 0..<capacity {
            slots.advanced(by: index).initialize(to: Slot(samples: .allocate(capacity: maximumSamplesPerPacket)))
        }
    }

    deinit {
        for index in 0..<Int(capacity) {
            slots.advanced(by: index).pointee.samples.deallocate()
            slots.advanced(by: index).deinitialize(count: 1)
        }
        slots.deallocate()
    }

    /// Copies one interleaved Float32 packet. Returns false when the queue is full or the input is
    /// larger than preallocated storage. It is safe only for one producer and one consumer.
    @discardableResult
    public func tryEnqueue(
        interleaved samples: UnsafePointer<Float>,
        frameCount: UInt32,
        channelCount: UInt32,
        sampleRate: Double,
        sampleTime: Float64
    ) -> Bool {
        let sampleCount = Int(frameCount) * Int(channelCount)
        guard sampleCount <= maximumSamplesPerPacket else {
            _ = OSAtomicIncrement64Barrier(&droppedCount)
            _ = OSAtomicAdd64Barrier(Int64(frameCount), &droppedFrames)
            return false
        }
        let write = OSAtomicAdd32Barrier(0, &writeIndex)
        let next = (write + 1) % capacity
        if next == OSAtomicAdd32Barrier(0, &readIndex) {
            _ = OSAtomicIncrement64Barrier(&droppedCount)
            _ = OSAtomicAdd64Barrier(Int64(frameCount), &droppedFrames)
            return false
        }
        let slot = slots.advanced(by: Int(write))
        slot.pointee.samples.update(from: samples, count: sampleCount)
        slot.pointee.frameCount = frameCount
        slot.pointee.channelCount = channelCount
        slot.pointee.sampleRate = sampleRate
        slot.pointee.sampleTime = sampleTime
        OSAtomicCompareAndSwap32Barrier(write, next, &writeIndex)
        _ = OSAtomicIncrement64Barrier(&enqueuedCount)
        return true
    }

    /// Normal-thread consumer API. Do not call from a real-time callback.
    public func dequeue() -> RealtimePCMQueuePacket? {
        let read = OSAtomicAdd32Barrier(0, &readIndex)
        guard read != OSAtomicAdd32Barrier(0, &writeIndex) else { return nil }
        let slot = slots.advanced(by: Int(read)).pointee
        let sampleCount = Int(slot.frameCount) * Int(slot.channelCount)
        let packet = RealtimePCMQueuePacket(
            frameCount: slot.frameCount,
            channelCount: slot.channelCount,
            sampleRate: slot.sampleRate,
            sampleTime: slot.sampleTime,
            samples: Array(UnsafeBufferPointer(start: slot.samples, count: sampleCount))
        )
        let next = (read + 1) % capacity
        OSAtomicCompareAndSwap32Barrier(read, next, &readIndex)
        _ = OSAtomicIncrement64Barrier(&dequeuedCount)
        return packet
    }

    public var diagnostics: RealtimePCMQueueDiagnostics {
        RealtimePCMQueueDiagnostics(
            enqueuedPacketCount: UInt64(max(0, OSAtomicAdd64Barrier(0, &enqueuedCount))),
            droppedPacketCount: UInt64(max(0, OSAtomicAdd64Barrier(0, &droppedCount))),
            droppedFrameCount: UInt64(max(0, OSAtomicAdd64Barrier(0, &droppedFrames))),
            dequeuedPacketCount: UInt64(max(0, OSAtomicAdd64Barrier(0, &dequeuedCount)))
        )
    }
}
