import XCTest
import AudioToolbox
@testable import Tuyau

/// Records what `LiveEffectHost` asks of the default-output-device monitor, without changing the
/// Mac's real default output device — switching it during a test run would hijack real system
/// audio on whatever machine happens to be running the suite. Not `@MainActor` itself, matching
/// the real `DefaultOutputDeviceMonitor`: a main-actor-isolated conformer to the nonisolated
/// protocol trips cross-actor errors under Swift 6 strict concurrency.
private final class FakeOutputDeviceMonitor: DefaultOutputDeviceChangeMonitoring {
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private var action: (@MainActor @Sendable () -> Void)?

    func startObserving(onChange: @escaping @MainActor @Sendable () -> Void) {
        startCallCount += 1
        action = onChange
    }

    func stopObserving() {
        stopCallCount += 1
        action = nil
    }

    func trigger() {
        guard let action else { return }
        MainActor.assumeIsolated { action() }
    }
}

/// Exercises the single-IOProc live-processing path end-to-end with the real tap and a real
/// AudioUnit, headlessly. This replaced an AVAudioEngine + ring buffer design after measuring a
/// clock-drift sawtooth pattern in the ring buffer's fill level (see git history) — these tests
/// exist to catch crashes/render errors in the raw AudioUnitRender hosting, not to re-derive that
/// measurement (there's no ring buffer to sample here by design).
final class LiveEffectHostTests: XCTestCase {
    private let auDelay = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: kAudioUnitSubType_Delay,
        componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0,
        componentFlagsMask: 0
    )

    override func tearDownWithError() throws {
        let settle = expectation(description: "settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { settle.fulfill() }
        wait(for: [settle], timeout: 2)
    }

    func testStartSurvivesRealTimeRenderCallbacksWithoutCrashing() {
        let host = LiveEffectHost()
        host.start(effect: auDelay)

        XCTAssertNil(host.errorMessage, host.errorMessage ?? "")
        XCTAssertTrue(host.isRunning)

        // Without something actually playing, a genuinely silent system doesn't drive the
        // aggregate device's IOProc at all (0 callbacks observed) — not what this test means to
        // check, so give the tap real content the same way the other real-audio tests do.
        let soundProcess = Process()
        soundProcess.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        soundProcess.arguments = ["/System/Library/Sounds/Ping.aiff"]
        try? soundProcess.run()

        let ranForAWhile = expectation(description: "process for a bit without crashing")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { ranForAWhile.fulfill() }
        wait(for: [ranForAWhile], timeout: 5)

        XCTAssertTrue(host.isRunning, "a crash on the render thread would have killed the test process")
        XCTAssertNil(host.errorMessage)
        XCTAssertGreaterThan(host.renderCallCount, 0, "AudioUnitRender should have been called")
        XCTAssertEqual(host.renderErrorCount, 0, "AudioUnitRender should not report errors")

        host.stop()
        XCTAssertFalse(host.isRunning)
    }

    func testStopIsIdempotent() {
        let host = LiveEffectHost()
        host.start(effect: auDelay)
        XCTAssertTrue(host.isRunning)

        host.stop()
        XCTAssertFalse(host.isRunning)

        host.stop() // should be a no-op, not a crash/hang
        XCTAssertFalse(host.isRunning)
    }

    func testStartObservesDefaultOutputDeviceChangesAndStopStopsObserving() {
        let monitor = FakeOutputDeviceMonitor()
        let host = LiveEffectHost(outputDeviceMonitor: monitor)
        host.start(effect: auDelay)

        XCTAssertTrue(host.isRunning)
        XCTAssertNotNil(host.outputDeviceUID)
        XCTAssertEqual(monitor.startCallCount, 1)

        host.stop()

        XCTAssertEqual(monitor.stopCallCount, 1)
        XCTAssertNil(host.outputDeviceUID)
    }

    /// A notification that resolves to the same output device we're already routed to (a
    /// duplicate notification, or a property change that didn't actually move the output) must
    /// not tear down and rebuild working routing.
    func testDuplicateDefaultOutputDeviceNotificationDoesNotRebuildRouting() {
        let monitor = FakeOutputDeviceMonitor()
        let host = LiveEffectHost(outputDeviceMonitor: monitor)
        host.start(effect: auDelay)
        XCTAssertTrue(host.isRunning)

        monitor.trigger()

        XCTAssertTrue(host.isRunning)
        XCTAssertEqual(host.routingRebuildCount, 0)
        host.stop()
    }

    /// The rebuild performed when following an output device change must keep the same AudioUnit
    /// instance (so plugin parameters and an open plugin UI window survive) while replacing the
    /// aggregate device/tap routing around it.
    func testRebuildRoutingPreservesAudioUnitAndPluginState() throws {
        let host = LiveEffectHost(outputDeviceMonitor: FakeOutputDeviceMonitor())
        host.start(effect: auDelay)
        XCTAssertTrue(host.isRunning)
        let unitBefore = try XCTUnwrap(host.audioUnit)
        let outputUIDBefore = host.outputDeviceUID

        // Parameter 0 on Apple's Delay AU is Wet/Dry Mix — set a non-default value to prove the
        // same AudioUnit instance (and its state) survives the rebuild, not a fresh one.
        let configuredValue: AudioUnitParameterValue = 42
        XCTAssertEqual(AudioUnitSetParameter(unitBefore, 0, kAudioUnitScope_Global, 0, configuredValue, 0), noErr)

        try host.rebuildRoutingForDeviceSwitch()

        XCTAssertTrue(host.isRunning)
        XCTAssertEqual(host.routingRebuildCount, 1)
        XCTAssertEqual(host.outputDeviceUID, outputUIDBefore)
        let unitAfter = try XCTUnwrap(host.audioUnit)
        XCTAssertEqual(unitAfter, unitBefore, "the hosted AudioUnit should survive a device switch")
        var readBack: AudioUnitParameterValue = 0
        XCTAssertEqual(AudioUnitGetParameter(unitAfter, 0, kAudioUnitScope_Global, 0, &readBack), noErr)
        XCTAssertEqual(readBack, configuredValue, accuracy: 0.01, "plugin parameters should survive a device switch")

        host.stop()
        XCTAssertFalse(host.isRunning)
    }

    func testSwitchingPluginWhileRunningRestartsCleanly() {
        let auHighpass = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_HighPassFilter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        let host = LiveEffectHost()
        host.start(effect: auDelay)
        XCTAssertTrue(host.isRunning)

        host.stop()
        host.start(effect: auHighpass)
        XCTAssertNil(host.errorMessage)
        XCTAssertTrue(host.isRunning)

        host.stop()
    }

    func testUnknownComponentFailsCleanlyRatherThanCrashing() {
        let bogus = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: 0xDEAD_BEEF,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        let host = LiveEffectHost()
        host.start(effect: bogus)

        XCTAssertFalse(host.isRunning)
        XCTAssertNotNil(host.errorMessage)
    }

    /// Runs with real, continuous audio (`say`) flowing through the AU for several seconds and
    /// confirms AudioUnitRender keeps succeeding throughout — the direct analog of the old
    /// ring-buffer underrun measurement, but for this architecture: render errors here are the
    /// equivalent failure mode (there's no separate reader/writer to desync in the first place).
    func testRendersCleanlyWithRealAudioPlaying() throws {
        let host = LiveEffectHost()
        host.start(effect: auDelay)
        XCTAssertTrue(host.isRunning)

        let sayProcess = Process()
        sayProcess.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        sayProcess.arguments = ["This is a test of the single callback live effect host, checking for render errors while real audio plays."]
        try sayProcess.run()

        let done = expectation(description: "say finishes")
        sayProcess.terminationHandler = { _ in done.fulfill() }
        wait(for: [done], timeout: 15)

        let calls = host.renderCallCount
        let errors = host.renderErrorCount
        let rawTapPeak = host.maxRawTapPeak
        let inputCallbackCount = host.inputCallbackInvocationCount
        let inputPeak = host.maxInputPeak
        let auOutputPeak = host.maxAUOutputPeak
        let writtenPeak = host.maxWrittenOutputPeak
        host.stop()

        print("""
            LiveEffectHost render calls: \(calls), errors: \(errors)
              max raw tap peak (inInputData, before any of our code touches it): \(rawTapPeak)
              input callback invocation count: \(inputCallbackCount)
              max input peak (after deinterleave, AU's actual input):            \(inputPeak)
              max AU output peak (post-AudioUnitRender):                        \(auOutputPeak)
              max written output peak (post-reinterleave, -> outOutputData):     \(writtenPeak)
            """)
        XCTAssertGreaterThan(calls, 0)
        XCTAssertEqual(errors, 0, "AudioUnitRender reported errors during real audio playback")
        XCTAssertGreaterThan(rawTapPeak, 0, "Tap should have captured real (non-silent) audio from `say`")
        XCTAssertGreaterThan(writtenPeak, 0, "Real audio should have ended up in outOutputData, not silence")
    }
}
