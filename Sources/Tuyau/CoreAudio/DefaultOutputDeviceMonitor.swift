import Foundation
import AudioToolbox
import OSLog

/// Seam over `AudioObjectAddPropertyListenerBlock` for `kAudioHardwarePropertyDefaultOutputDevice`,
/// so `LiveEffectHost` can follow the Mac's currently selected output device at runtime. Exists
/// as a protocol so tests never have to change the actual system default output device (which
/// would hijack real audio on whatever Mac happens to be running the test suite).
protocol DefaultOutputDeviceChangeMonitoring: AnyObject {
    /// Starts observing; `onChange` is invoked on the main actor whenever the system's default
    /// output device changes.
    func startObserving(onChange: @escaping @MainActor @Sendable () -> Void)
    func stopObserving()
}

/// Wraps the Core Audio property listener for the default output device. The listener block is
/// registered on the main queue, so the callback lands on the main actor — matching how the rest
/// of the app touches the Core Audio session.
final class DefaultOutputDeviceMonitor: DefaultOutputDeviceChangeMonitoring {
    private let logger = Logger(subsystem: "Tuyau", category: "DefaultOutputDeviceMonitor")
    private var listenerBlock: AudioObjectPropertyListenerBlock?

    private var propertyAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    func startObserving(onChange: @escaping @MainActor @Sendable () -> Void) {
        stopObserving()

        // Capture `onChange` directly rather than `self`: the block is @Sendable, and capturing
        // the non-Sendable monitor object here trips Swift 6's region isolation on Xcode 16.4
        // ("sending 'self' risks causing data races") when used from the main-actor closure.
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            // Delivered on the main queue (registered on DispatchQueue.main below).
            MainActor.assumeIsolated {
                onChange()
            }
        }
        listenerBlock = block

        var address = propertyAddress
        let status = AudioObjectAddPropertyListenerBlock(.system, &address, DispatchQueue.main, block)
        if status != noErr {
            logger.warning("Failed to observe default output device changes (status \(status))")
            listenerBlock = nil
        }
    }

    func stopObserving() {
        guard let listenerBlock else { return }
        var address = propertyAddress
        let status = AudioObjectRemovePropertyListenerBlock(.system, &address, DispatchQueue.main, listenerBlock)
        if status != noErr {
            logger.warning("Failed to remove default output device listener (status \(status))")
        }
        self.listenerBlock = nil
    }

    deinit { stopObserving() }
}
