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
}
