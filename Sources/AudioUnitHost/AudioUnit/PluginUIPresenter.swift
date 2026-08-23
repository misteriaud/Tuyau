import AppKit
import AudioToolbox
import CoreAudioKit
import OSLog

/// Apple declares this protocol in AudioToolbox/AUCocoaUIView.h, but it isn't actually exposed
/// through the framework's module map for `import AudioToolbox` to see in Swift. Redeclaring it
/// here works anyway — but only once every runtime-visible name matches Apple's real protocol
/// exactly: `@objc(AUCocoaUIBase)` on the protocol itself pins its Objective-C runtime name (a
/// `private` Swift protocol otherwise gets a mangled runtime name, which made `as? AUCocoaUIBase`
/// fail `-conformsToProtocol:` against real plugin bundles even though every method matched), and
/// the per-method `@objc(...)` pins the exact selectors those bundles actually implement.
@objc(AUCocoaUIBase) private protocol AUCocoaUIBase {
    @objc(interfaceVersion)
    func interfaceVersion() -> UInt32

    @objc(uiViewForAudioUnit:withSize:)
    func uiView(forAudioUnit inAudioUnit: AudioUnit, withSize inPreferredSize: NSSize) -> NSView?
}

/// Builds a view for a hosted AudioUnit's interface: its own custom Cocoa UI if it publishes one
/// (`kAudioUnitProperty_CocoaUI`), otherwise CoreAudioKit's `AUGenericView`, which auto-builds a
/// parameter-slider view and works for every AUv2 plugin unconditionally — used both as the
/// fallback here and as the M4 baseline while custom-view loading was being built.
@MainActor
enum PluginUIPresenter {
    private static let logger = Logger(subsystem: "AudioUnitHost", category: "PluginUIPresenter")

    static func makeView(for audioUnit: AudioUnit, preferredSize: NSSize = NSSize(width: 480, height: 320)) -> NSView {
        if let customView = makeCocoaUIView(for: audioUnit, preferredSize: preferredSize) {
            logger.info("Using plugin's custom Cocoa UI")
            return customView
        }
        logger.info("No custom Cocoa UI published; falling back to AUGenericView")
        let generic = AUGenericView(audioUnit: audioUnit)
        generic.showsExpertParameters = true
        return generic
    }

    private static func makeCocoaUIView(for audioUnit: AudioUnit, preferredSize: NSSize) -> NSView? {
        var dataSize: UInt32 = 0
        var writable: DarwinBoolean = false
        var status = AudioUnitGetPropertyInfo(audioUnit, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, &dataSize, &writable)
        let minimumSize = UInt32(MemoryLayout<Unmanaged<CFURL>>.size + MemoryLayout<Unmanaged<CFString>>.size)
        guard status == noErr, dataSize >= minimumSize else { return nil }

        let rawData = UnsafeMutableRawPointer.allocate(byteCount: Int(dataSize), alignment: MemoryLayout<Unmanaged<CFURL>>.alignment)
        defer { rawData.deallocate() }
        status = AudioUnitGetProperty(audioUnit, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, rawData, &dataSize)
        guard status == noErr else {
            logger.warning("AudioUnitGetProperty(kAudioUnitProperty_CocoaUI) failed (status \(status))")
            return nil
        }

        // AudioUnitCocoaViewInfo is a flexible-length C struct: one CFURLRef followed by one or
        // more CFStringRef class names. Read by raw offset rather than trust how Swift happens to
        // import the trailing `CFStringRef[1]` array field, since that's a fixed-size-1 C array
        // and this property can (rarely) publish more than one class name. Both are +1 references
        // the caller owns (takeRetainedValue), per this property's documented "get" semantics.
        let bundleURL = rawData.load(as: Unmanaged<CFURL>.self).takeRetainedValue() as URL

        let classNamePointer = (rawData + MemoryLayout<Unmanaged<CFURL>>.size).assumingMemoryBound(to: Unmanaged<CFString>.self)
        let className = classNamePointer.pointee.takeRetainedValue() as String

        guard let bundle = Bundle(url: bundleURL) else {
            logger.warning("Failed to load Cocoa UI bundle at \(bundleURL.path, privacy: .public)")
            return nil
        }
        guard let factoryClass = bundle.classNamed(className) as? NSObject.Type else {
            logger.warning("Cocoa UI bundle has no class named \(className, privacy: .public)")
            return nil
        }
        guard let factory = factoryClass.init() as? AUCocoaUIBase else {
            logger.warning("\(className, privacy: .public) does not conform to AUCocoaUIBase")
            return nil
        }
        return factory.uiView(forAudioUnit: audioUnit, withSize: preferredSize)
    }
}
