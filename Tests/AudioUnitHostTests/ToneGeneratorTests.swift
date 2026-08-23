import XCTest
import AVFoundation
@testable import AudioUnitHost

final class ToneGeneratorTests: XCTestCase {
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!

    func testFrameCountMatchesDuration() {
        let buffer = ToneGenerator.makeSineBuffer(format: format, frequency: 440, amplitude: 0.5, duration: 1.0)
        XCTAssertEqual(buffer.frameLength, 48000)
    }

    func testAmplitudeIsRespected() {
        let buffer = ToneGenerator.makeSineBuffer(format: format, frequency: 440, amplitude: 0.5, duration: 0.1)
        XCTAssertEqual(buffer.peakAmplitude, 0.5, accuracy: 0.001)
    }

    func testZeroFrequencyProducesSilence() {
        let buffer = ToneGenerator.makeSineBuffer(format: format, frequency: 0, amplitude: 0.5, duration: 0.1)
        XCTAssertEqual(buffer.peakAmplitude, 0, accuracy: 0.0001)
    }
}
