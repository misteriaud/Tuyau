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
    func startObserving(onChange: @escaping @MainActor () -> Void)
    func stopObserving()
}

/// Wraps the Core Audio property listener for the default output device. The listener block is
/// registered on the main queue, so the callback lands on the main actor — matching how the rest
/// of the app touches the Core Audio session.
///
/// Marked `@unchecked Sendable` because the (sendable) listener block captures `self`; all
/// mutable state is only touched from the main queue.
final class DefaultOutputDeviceMonitor: DefaultOutputDeviceChangeMonitoring, @unchecked Sendable {
    private let logger = Logger(subsystem: "Tuyau", category: "DefaultOutputDeviceMonitor")
    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private var action: (@MainActor () -> Void)?

    private var propertyAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    func startObserving(onChange: @escaping @MainActor () -> Void) {
        stopObserving()
        action = onChange

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // Delivered on the main queue (registered on DispatchQueue.main below).
            MainActor.assumeIsolated {
                self?.action?()
            }
        }
        listenerBlock = block

        var address = propertyAddress
        let status = AudioObjectAddPropertyListenerBlock(.system, &address, DispatchQueue.main, block)
        if status != noErr {
            logger.warning("Failed to observe default output device changes (status \(status))")
            listenerBlock = nil
            action = nil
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
        action = nil
    }

    deinit { stopObserving() }
}
