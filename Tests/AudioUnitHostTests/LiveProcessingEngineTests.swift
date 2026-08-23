import XCTest
import AVFoundation
import AudioToolbox
@testable import AudioUnitHost

/// Exercises the real tap -> ring buffer -> AVAudioSourceNode -> AU effect -> speakers path
/// end-to-end, headlessly. This is deliberately NOT an offline/mocked test: the actor-isolation
/// bug this catches (`dispatch_assert_queue` crash the moment Core Audio's real-time render
/// thread called into a closure that had been inferred as @MainActor-isolated) only reproduces
/// once the real engine actually starts rendering, which `OfflinePluginRenderer`'s manual-mode
/// tests don't exercise.
@MainActor
final class LiveProcessingEngineTests: XCTestCase {
    private let auDelay = DiscoveredAudioUnit(
        name: "Delay",
        manufacturerName: "Apple",
        componentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_Delay,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
    )

    override func tearDownWithError() throws {
        // Nothing to do — each test owns and stops its own engine — but Core Audio taps/aggregate
        // devices are real system objects, so give a moment for teardown to settle between tests.
        let settle = expectation(description: "settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { settle.fulfill() }
        wait(for: [settle], timeout: 2)
    }

    func testStartSurvivesRealTimeRenderCallbacksWithoutCrashing() {
        let engine = LiveProcessingEngine()
        engine.start(with: auDelay)

        XCTAssertNil(engine.errorMessage, "start() should not report an error")
        XCTAssertTrue(engine.isRunning)

        // The crash this guards against happens the moment Core Audio's render thread calls
        // into the source node's render block — i.e. almost immediately, but give it real wall
        // time on the actual render thread rather than asserting instantaneously.
        let ranForAWhile = expectation(description: "process for a bit without crashing")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { ranForAWhile.fulfill() }
        wait(for: [ranForAWhile], timeout: 5)

        XCTAssertTrue(engine.isRunning, "engine should still be running — a crash on the render thread would have killed the test process")
        XCTAssertNil(engine.errorMessage)

        engine.stop()
        XCTAssertFalse(engine.isRunning)
    }

    func testStopIsIdempotent() {
        let engine = LiveProcessingEngine()
        engine.start(with: auDelay)
        XCTAssertTrue(engine.isRunning)

        engine.stop()
        XCTAssertFalse(engine.isRunning)

        engine.stop() // should be a no-op, not a crash/hang
        XCTAssertFalse(engine.isRunning)
    }

    func testSwitchingPluginWhileRunningRestartsCleanly() {
        let auHighpass = DiscoveredAudioUnit(
            name: "High Pass",
            manufacturerName: "Apple",
            componentDescription: AudioComponentDescription(
                componentType: kAudioUnitType_Effect,
                componentSubType: kAudioUnitSubType_HighPassFilter,
                componentManufacturer: kAudioUnitManufacturer_Apple,
                componentFlags: 0,
                componentFlagsMask: 0
            )
        )

        let engine = LiveProcessingEngine()
        engine.start(with: auDelay)
        XCTAssertTrue(engine.isRunning)

        engine.start(with: auHighpass) // start() calls stop() internally first
        XCTAssertNil(engine.errorMessage)
        XCTAssertTrue(engine.isRunning)

        engine.stop()
    }

    /// Measures actual ring-buffer underruns with real audio flowing through the tap, to answer
    /// "is the buffer big enough" with data instead of guessing. `say` gives ~4s of real,
    /// continuous system audio for the tap to capture — closer to what a user hears than silence.
    /// Returns the underrun fraction (0...1) so callers can compare across buffer sizes.
    @discardableResult
    private func measureUnderruns(bufferFrameSize: UInt32?, label: String) throws -> Double {
        let engine = LiveProcessingEngine()
        engine.start(with: auDelay, bufferFrameSize: bufferFrameSize)
        XCTAssertTrue(engine.isRunning, "\(label): engine should start")
        XCTAssertNil(engine.errorMessage, "\(label): \(engine.errorMessage ?? "")")

        let sayProcess = Process()
        sayProcess.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        sayProcess.arguments = ["This is a test of the live audio processing buffer, checking for underruns while real audio plays."]
        try sayProcess.run()

        let done = expectation(description: "say finishes")
        sayProcess.terminationHandler = { _ in done.fulfill() }
        wait(for: [done], timeout: 15)

        let diagnostics = engine.ringBufferDiagnostics
        let frameCounts = engine.pipelineFrameCounts
        let timing = engine.pipelineCallbackTiming
        engine.stop()

        let d = try XCTUnwrap(diagnostics)
        let f = try XCTUnwrap(frameCounts)
        let t = try XCTUnwrap(timing)
        let underrunMs = Double(d.underrunFrameCount) / 48.0 // 48 frames/ms at 48kHz
        let wallSpan = t.last.timeIntervalSince(t.first)
        let expectedFramesForSpan = wallSpan * 48000
        let underrunFraction = expectedFramesForSpan > 0 ? Double(d.underrunFrameCount) / expectedFramesForSpan : 0
        print("""
            [\(label)] Ring buffer diagnostics over the `say` run:
              requested buffer frame size: \(bufferFrameSize.map(String.init) ?? "default")
              underrun calls: \(d.underrunCallCount)
              underrun frames: \(d.underrunFrameCount) (~\(String(format: "%.1f", underrunMs)) ms of silence-filled audio)
              overflow frames: \(d.overflowFrameCount)
            Pipeline frame counts (should all be ~equal if nothing is losing data):
              input (from tap):      \(f.input)
              converted (post-AVAudioConverter): \(f.converted)
              written (into ring buffer):        \(f.written)
            Callback timing:
              callback count: \(t.count)
              wall time first->last callback: \(String(format: "%.3f", wallSpan))s
              expected frames for that span @48kHz: \(Int(expectedFramesForSpan))
              actual input frames: \(f.input) (\(String(format: "%.1f", 100 * Double(f.input) / expectedFramesForSpan))% of expected)
              avg frames/callback: \(f.input / max(t.count, 1))
              underrun fraction: \(String(format: "%.1f", underrunFraction * 100))%
            """)

        XCTAssertLessThan(d.overflowFrameCount, 48_000, "\(label): buffer should never be overflowing by more than ~1s of frames")
        return underrunFraction
    }

    func testUnderrunsWithRealAudioPlaying() throws {
        try measureUnderruns(bufferFrameSize: nil, label: "default buffer size")
    }

    func testUnderrunsWithLargerBufferFrameSize() throws {
        try measureUnderruns(bufferFrameSize: 4096, label: "4096-frame buffer")
    }

    /// Samples the ring buffer's fill level over a longer window with continuous audio playing,
    /// to distinguish clock drift (a systematic upward/downward trend in fill level over time —
    /// the tap and AVAudioEngine's output are two independent Core Audio connections to the same
    /// device, which can run at very slightly different actual rates) from ordinary scheduling
    /// jitter (noise around a roughly constant fill level, no trend).
    func testRingBufferFillLevelTrendOverTime() throws {
        let engine = LiveProcessingEngine()
        engine.start(with: auDelay)
        XCTAssertTrue(engine.isRunning)

        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/bin/bash")
        player.arguments = ["-c", "for i in $(seq 1 30); do afplay /System/Library/Sounds/Ping.aiff; done"]
        try player.run()
        defer { if player.isRunning { player.terminate() } }

        var samples: [Int] = []
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 1.0)
            if let frames = engine.ringBufferFramesAvailable {
                samples.append(frames)
            }
        }

        player.terminate()
        engine.stop()

        // Simple linear regression slope (frames of fill-level change per second sampled).
        let n = Double(samples.count)
        let xs = (0..<samples.count).map(Double.init)
        let ys = samples.map(Double.init)
        let xMean = xs.reduce(0, +) / n
        let yMean = ys.reduce(0, +) / n
        let numerator = zip(xs, ys).reduce(0.0) { $0 + ($1.0 - xMean) * ($1.1 - yMean) }
        let denominator = xs.reduce(0.0) { $0 + ($1 - xMean) * ($1 - xMean) }
        let slope = denominator != 0 ? numerator / denominator : 0

        print("""
            Ring buffer fill level over ~\(samples.count)s (1 sample/sec): \(samples)
              linear trend: \(String(format: "%.1f", slope)) frames/sec (\(String(format: "%.3f", slope / 44100 * 1000)) ms/sec)
              a large, consistent non-zero slope indicates clock drift between the tap's aggregate
              device and AVAudioEngine's own output connection; noise around a flat line indicates
              ordinary scheduling jitter instead.
            """)
    }
}
