import XCTest
import AVFoundation
import AudioToolbox
@testable import AudioUnitHost

final class OfflinePluginRendererTests: XCTestCase {
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!

    /// Apple's Peak Limiter ships on every Mac, so this proves real AU instantiation +
    /// processing end-to-end without depending on any third-party plugin being installed.
    private let peakLimiter = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: kAudioUnitSubType_PeakLimiter,
        componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0,
        componentFlagsMask: 0
    )

    func testHotSignalGetsLimited() throws {
        let input = ToneGenerator.makeSineBuffer(format: format, frequency: 440, amplitude: 0.5, duration: 0.5)
        // Unprocessed, +40dB of pre-gain would push this to a peak of ~50 (0.5 * 10^(40/20)).
        let unlimitedPeakIfBypassed: Float = 50

        // Force a large pre-gain so the signal is driven far past the limiter's ceiling regardless
        // of its default threshold, making the fact that it *does* limit deterministic to assert on.
        let output = try OfflinePluginRenderer.render(input, through: peakLimiter) { effect in
            AudioUnitSetParameter(effect.audioUnit, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, 40, 0)
        }

        XCTAssertGreaterThan(output.frameLength, 0)
        XCTAssertGreaterThan(output.peakAmplitude, 0, "Some audio should have come through")
        XCTAssertLessThan(output.peakAmplitude, unlimitedPeakIfBypassed / 2, "A +40dB-boosted signal should be clamped near unity, not left at its unlimited gain")
    }

    func testUnknownComponentThrows() {
        let bogus = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: 0xDEAD_BEEF,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        let input = ToneGenerator.makeSineBuffer(format: format, frequency: 440, amplitude: 0.5, duration: 0.1)

        XCTAssertThrowsError(try OfflinePluginRenderer.render(input, through: bogus)) { error in
            XCTAssertEqual(error as? PluginHostError, .componentNotFound)
        }
    }
}
