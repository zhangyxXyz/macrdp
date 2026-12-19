import CoreAudio
import CoreMediaIO
import DeviceNameSupport
import Foundation

/// Address only our virtual devices, even if another device has the same name.
/// Commands go directly through Core Audio / CMIO and never edit config.env.
enum RedirectedDevice: Equatable {
    case camera, microphone

    var defaultName: String {
        self == .camera ? RedirectedDeviceName.cameraDefault : RedirectedDeviceName.microphoneDefault
    }

    func currentName() async throws -> String {
        switch self {
        case .camera: return try Camera.name()
        case .microphone: return try Microphone.name()
        }
    }

    func rename(to raw: String) async throws -> String {
        let name = try RedirectedDeviceName.validated(raw)
        if try await currentName() == name { return name }
        switch self {
        case .camera: try Camera.rename(name)
        case .microphone: try Microphone.rename(name)
        }
        // CMIO recreates the idle device. Never retain its transient object ID
        // across a rename, or report success just because the write was queued.
        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if let actual = try? await currentName(), actual == name { return actual }
        }
        throw DeviceError(self == .camera
            ? "Camera name not confirmed. Close apps using the camera, stop any redirected video and try again."
            : "Microphone name not confirmed. Refresh the name and check the installed driver.")
    }
}

private struct DeviceError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
    static func check(_ status: OSStatus, _ operation: String) throws {
        if status != noErr { throw DeviceError("\(operation) (OSStatus \(status)).") }
    }
}

private let stringSize = UInt32(MemoryLayout<Unmanaged<CFString>>.size)

private enum Camera {
    static func address(_ selector: UInt32) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector, mScope: UInt32(kCMIOObjectPropertyScopeGlobal),
                                  mElement: UInt32(kCMIOObjectPropertyElementMain))
    }

    static func string(_ device: CMIOObjectID, _ selector: UInt32) throws -> String {
        var key = address(selector)
        var value: Unmanaged<CFString>?
        var used: UInt32 = 0
        try DeviceError.check(CMIOObjectGetPropertyData(device, &key, 0, nil, stringSize, &used, &value),
                              "Could not read camera information")
        guard let value else { throw DeviceError("Camera information is unavailable.") }
        return value.takeRetainedValue() as String
    }

    static func device() throws -> CMIOObjectID {
        var key = address(UInt32(kCMIOHardwarePropertyDevices))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        try DeviceError.check(CMIOObjectGetPropertyDataSize(system, &key, 0, nil, &size),
                              "Could not list cameras")
        let stride = MemoryLayout<CMIOObjectID>.stride
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / stride)
        var used: UInt32 = 0
        if !devices.isEmpty {
            let status = devices.withUnsafeMutableBytes {
                CMIOObjectGetPropertyData(system, &key, 0, nil, UInt32($0.count), &used, $0.baseAddress!)
            }
            try DeviceError.check(status, "Could not list cameras")
        }
        for id in devices.prefix(Int(used) / stride) {
            if let uid = try? string(id, UInt32(kCMIODevicePropertyDeviceUID)),
               uid.caseInsensitiveCompare(RedirectedDeviceName.cameraUID) == .orderedSame { return id }
        }
        throw DeviceError("Enable the macrdp Camera extension first.")
    }

    static func name() throws -> String {
        try string(device(), UInt32(kCMIOObjectPropertyName))
    }

    static func rename(_ name: String) throws {
        let id = try device()
        var key = address(RedirectedDeviceName.nameSelector)
        var writable = DarwinBoolean(false)
        guard CMIOObjectHasProperty(id, &key),
              CMIOObjectIsPropertySettable(id, &key, &writable) == noErr, writable.boolValue else {
            throw DeviceError("Update and enable the camera extension to change its name.")
        }
        let text = name as CFString
        var value = Unmanaged.passUnretained(text)
        let status = withExtendedLifetime(text) {
            CMIOObjectSetPropertyData(id, &key, 0, nil, stringSize, &value)
        }
        try DeviceError.check(status, "Could not rename the camera. Close apps using it and stop any redirected video")
    }
}

private enum Microphone {
    static func address(_ selector: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func device() throws -> AudioDeviceID {
        var key = address(kAudioHardwarePropertyTranslateUIDToDevice)
        let uid = RedirectedDeviceName.microphoneUID as CFString
        var qualifier = Unmanaged.passUnretained(uid)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: id))
        let status = withExtendedLifetime(uid) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &key,
                                       stringSize, &qualifier, &size, &id)
        }
        try DeviceError.check(status, "Could not find the microphone")
        guard id != kAudioObjectUnknown else { throw DeviceError("Install the macrdp Microphone driver first.") }
        return id
    }

    /// A session-only driver can hide its device while idle. The plug-in
    /// remains addressable via its bundle ID and exposes the same name.
    /// Older drivers expose the custom property on the device only.
    static func nameTarget() throws -> (id: AudioObjectID, selector: UInt32) {
        var key = address(RedirectedDeviceName.nameSelector)
        if let plugIn = AppController.micPlugInObject(), AudioObjectHasProperty(plugIn, &key) {
            return (plugIn, RedirectedDeviceName.nameSelector)
        }
        return (try device(), kAudioObjectPropertyName)
    }

    static func name() throws -> String {
        let target = try nameTarget()
        var key = address(target.selector)
        var value: Unmanaged<CFString>?
        var size = stringSize
        try DeviceError.check(AudioObjectGetPropertyData(target.id, &key, 0, nil, &size, &value),
                              "Could not read the microphone name")
        guard let value else { throw DeviceError("Microphone name is unavailable.") }
        return value.takeRetainedValue() as String
    }

    static func rename(_ name: String) throws {
        let id = try nameTarget().id
        // The HAL exposes the standard name as read-only to clients.
        var key = address(RedirectedDeviceName.nameSelector)
        var writable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(id, &key, &writable) == noErr, writable.boolValue else {
            throw DeviceError("Update the macrdp Microphone driver to change its name.")
        }
        let text = name as CFString
        var value = Unmanaged.passUnretained(text)
        let status = withExtendedLifetime(text) {
            AudioObjectSetPropertyData(id, &key, 0, nil, stringSize, &value)
        }
        try DeviceError.check(status, "Could not rename the microphone")
    }
}
