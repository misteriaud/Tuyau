import AppKit
import Carbon.HIToolbox

/// Thin protocol over the global hot key mechanism so `AppCoordinator` can be exercised in tests
/// without registering a real, systemwide keyboard shortcut every time `xcodebuild test` runs.
protocol GlobalHotKeyRegistering: AnyObject {
    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void)
    func unregister()
}

/// Wraps the (still-functional) Carbon hot key APIs — the standard way for a macOS app to receive
/// a global keyboard shortcut without needing Input Monitoring permission, which is what
/// `NSEvent`'s global monitor would require for a menu-bar utility that isn't normally frontmost.
final class GlobalHotKey: GlobalHotKeyRegistering {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var action: (@MainActor () -> Void)?

    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void) {
        unregister()
        self.action = action

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            globalHotKeyEventHandler,
            1,
            &spec,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )

        let hotKeyID = EventHotKeyID(signature: OSType(0x4155_4854), id: 1) // 'AUHT'
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    /// Called from the free-function Carbon callback below — Carbon hot key events are delivered
    /// on the main run loop, so this is safe to assume-isolate rather than hop with a dispatch.
    fileprivate func invoke() {
        guard let action else { return }
        MainActor.assumeIsolated { action() }
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
        action = nil
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}

/// Context-free C callback: state reaches it only via `inUserData`, matching the same pattern
/// used for the raw Core Audio/AudioUnit callbacks elsewhere in this project.
private func globalHotKeyEventHandler(
    nextHandler: EventHandlerCallRef?,
    event: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData else { return noErr }
    Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue().invoke()
    return noErr
}
