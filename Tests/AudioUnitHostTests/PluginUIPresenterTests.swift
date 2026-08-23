import XCTest
import AppKit
import CoreAudioKit
import AudioToolbox
@testable import AudioUnitHost

/// Surveys every installed AU effect for whether it actually publishes a custom Cocoa UI
/// (kAudioUnitProperty_CocoaUI) — used to confirm/deny "AUDelay shows the generic fallback" is
/// expected behavior (many of Apple's simple built-ins ship no custom UI bundle at all) rather
/// than a bug in the custom-view loading path.
final class PluginUIPresenterTests: XCTestCase {
    func testSurveyWhichInstalledEffectsPublishCustomCocoaUI() {
        let units = AudioUnitDiscovery.discoverEffects()
        var withCocoaUI: [String] = []
        var withoutCocoaUI: [String] = []

        for unit in units {
            var description = unit.componentDescription
            guard let component = AudioComponentFindNext(nil, &description) else { continue }
            var instance: AudioUnit?
            guard AudioComponentInstanceNew(component, &instance) == noErr, let instance else { continue }
            defer { AudioComponentInstanceDispose(instance) }

            var dataSize: UInt32 = 0
            var writable: DarwinBoolean = false
            let status = AudioUnitGetPropertyInfo(instance, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, &dataSize, &writable)
            if status == noErr, dataSize > 0 {
                withCocoaUI.append("\(unit.name) (\(unit.manufacturerName))")
            } else {
                withoutCocoaUI.append("\(unit.name) (\(unit.manufacturerName))")
            }
        }

        print("""
            Installed AU effects with a custom Cocoa UI (\(withCocoaUI.count)):
            \(withCocoaUI.map { "  - \($0)" }.joined(separator: "\n"))
            Installed AU effects WITHOUT one, i.e. generic fallback is correct/expected (\(withoutCocoaUI.count)):
            \(withoutCocoaUI.map { "  - \($0)" }.joined(separator: "\n"))
            """)
    }

    @MainActor
    func testAUDelayCustomCocoaUILoadsRatherThanFallingBack() throws {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_Delay,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        let component = try XCTUnwrap(AudioComponentFindNext(nil, &description))
        var instance: AudioUnit?
        XCTAssertEqual(AudioComponentInstanceNew(component, &instance), noErr)
        let unit = try XCTUnwrap(instance)
        defer { AudioComponentInstanceDispose(unit) }

        let view = PluginUIPresenter.makeView(for: unit)
        print("PluginUIPresenter.makeView(for: AUDelay) returned: \(type(of: view)), frame: \(view.frame), fittingSize: \(view.fittingSize)")
        XCTAssertFalse(view is AUGenericView, "AUDelay publishes a Cocoa UI (confirmed by the survey above) — expected its custom view, got the generic fallback")
    }
}
