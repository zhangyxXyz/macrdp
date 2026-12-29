import CoreAudio
import Foundation

/// Keep the HAL's transient AudioObjectIDs out of both the draft and config.env.
struct AudioOutputs: Equatable {
    struct Device: Identifiable, Equatable {
        let uid: String
        let name: String
        var id: String { uid }
    }

    var devices: [Device] = []
    var defaultUID: String?
    var defaultLabel: String? { defaultUID.flatMap(label) }

    func label(for uid: String) -> String? {
        guard let device = devices.first(where: { $0.uid == uid }) else { return nil }
        // Number identical names in UID order even if HAL changes the list order.
        let peers = devices.filter { $0.name == device.name }
        guard peers.count > 1 else { return device.name }
        let index = 1 + peers.filter { $0.uid < uid }.count
        return "\(device.name) · \(index)"
    }

    // Match resolve_output and supported_format in src/audio_tap/native.m.
    static func canCapture(_ streams: [AudioStreamID],
                           format: (AudioStreamID) -> AudioStreamBasicDescription?) -> Bool {
        guard streams.count == 1, let stream = streams.first, stream != kAudioObjectUnknown,
              let f = format(stream), f.mFormatID == kAudioFormatLinearPCM,
              f.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              f.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              f.mBitsPerChannel == 32, (1...2).contains(f.mChannelsPerFrame),
              (8000...192000).contains(f.mSampleRate), f.mSampleRate.rounded() == f.mSampleRate else {
            return false
        }
        let planar = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        return f.mBytesPerFrame == (planar ? 4 : 4 * f.mChannelsPerFrame)
    }

    // Nonisolated async so that a slow audio driver can't stall the settings UI.
    static func read() async -> AudioOutputs {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let output = number(system, kAudioHardwarePropertyDefaultOutputDevice)
        var result = AudioOutputs()
        for id in identifiers(system, property(kAudioHardwarePropertyDevices)) {
            let streams = identifiers(id, property(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput))
            guard canCapture(streams, format: virtualFormat),
                  number(id, kAudioDevicePropertyDeviceIsAlive) == 1,
                  number(id, kAudioDevicePropertyIsHidden) != 1,
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  !uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let name = string(id, kAudioObjectPropertyName), !name.isEmpty,
                  !result.devices.contains(where: { $0.uid == uid }) else { continue }
            result.devices.append(Device(uid: uid, name: name))
            if id == output { result.defaultUID = uid }
        }
        return result
    }

    private static func property(_ selector: AudioObjectPropertySelector,
                                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func identifiers(_ id: AudioObjectID, _ property: AudioObjectPropertyAddress) -> [AudioObjectID] {
        var address = property
        var size: UInt32 = 0
        let stride = UInt32(MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr,
              size > 0, size % stride == 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size / stride))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &ids) == noErr,
              Int(size) == ids.count * Int(stride) else { return [] }
        return ids
    }

    private static func virtualFormat(_ stream: AudioStreamID) -> AudioStreamBasicDescription? {
        var address = property(kAudioStreamPropertyVirtualFormat)
        var value = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(stream, &address, 0, nil, &size, &value) == noErr,
              size == MemoryLayout.size(ofValue: value) else { return nil }
        return value
    }

    private static func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = property(selector)
        var value: UInt32 = 0, size: UInt32 = 4
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = property(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
