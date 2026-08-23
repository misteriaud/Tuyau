import Foundation
import AudioToolbox

extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = kAudioObjectUnknown

    var isValid: Bool { self != .unknown }
}

extension String: @retroactive LocalizedError {
    public var errorDescription: String? { self }
}

extension AudioObjectID {
    /// `kAudioHardwarePropertyTranslatePIDToProcessObject`, called on the system object.
    static func translatePIDToProcessObject(pid: pid_t) throws -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var inPID = pid
        var objectID = AudioObjectID.unknown
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)

        let err = withUnsafeMutablePointer(to: &inPID) { pidPtr in
            AudioObjectGetPropertyData(.system, &address, UInt32(MemoryLayout<pid_t>.size), pidPtr, &dataSize, &objectID)
        }

        guard err == noErr, objectID.isValid else {
            throw "Failed to translate pid \(pid) to a process object (status \(err))"
        }

        return objectID
    }

    /// `kAudioHardwarePropertyDefaultSystemOutputDevice`, called on the system object.
    static func readDefaultSystemOutputDevice() throws -> AudioDeviceID {
        try AudioObjectID.system.read(kAudioHardwarePropertyDefaultSystemOutputDevice, defaultValue: AudioDeviceID.unknown)
    }

    func readDeviceUID() throws -> String {
        try readString(kAudioDevicePropertyDeviceUID)
    }

    func readTapStreamBasicDescription() throws -> AudioStreamBasicDescription {
        try read(kAudioTapPropertyFormat, defaultValue: AudioStreamBasicDescription())
    }

    private func readString(_ selector: AudioObjectPropertySelector) throws -> String {
        try read(selector, defaultValue: "" as CFString) as String
    }

    private func read<T>(_ selector: AudioObjectPropertySelector, defaultValue: T) throws -> T {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        var err = AudioObjectGetPropertyDataSize(self, &address, 0, nil, &dataSize)
        guard err == noErr else { throw "Failed to read size for property \(selector) (status \(err))" }

        var value = defaultValue
        err = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(self, &address, 0, nil, &dataSize, ptr)
        }
        guard err == noErr else { throw "Failed to read property \(selector) (status \(err))" }

        return value
    }
}
