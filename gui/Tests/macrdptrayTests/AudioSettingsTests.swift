import ConfigSupport
import CoreAudio
import XCTest
@testable import macrdptray

final class AudioSettingsTests: XCTestCase {
    func testExistingRemoteOnlyConfigFollowsSystemWithoutDirtyingDraft() {
        let controller = AppController()
        let model = SettingsModel(controller: controller, sample: ["AUDIO_REMOTE_ONLY": "yes"])
        XCTAssertTrue(model.audioRoute.remoteOnly)
        XCTAssertEqual(model.audioRoute.scope, "default")
        XCTAssertFalse(model.audioRoute.needsDevice)
        XCTAssertFalse(model.isDirty)
        XCTAssertNil(model.draft["AUDIO_CAPTURE_SCOPE"])
    }

    func testDeviceSelectionRequiredOnlyWhileEnabled() {
        let controller = AppController()
        let model = SettingsModel(controller: controller, sample: [:])
        model.setBool("AUDIO_REMOTE_ONLY", true)
        model.setString("AUDIO_CAPTURE_SCOPE", "device")
        XCTAssertTrue(model.audioRoute.needsDevice)
        model.apply()
        XCTAssertNotNil(model.applyError)
        model.setBool("AUDIO_REMOTE_ONLY", false)
        XCTAssertFalse(model.audioRoute.needsDevice)
        model.setBool("AUDIO_REMOTE_ONLY", true)
        model.setString("AUDIO_OUTPUT_UID", "speaker-uid")
        XCTAssertFalse(model.audioRoute.needsDevice)
        for scope in ["all", "default", "device"] {
            model.setString("AUDIO_CAPTURE_SCOPE", scope)
            XCTAssertEqual(model.audioRoute.scope, scope)
            XCTAssertEqual(model.audioRoute.uid, "speaker-uid")
            XCTAssertTrue(model.audioRoute.remoteOnly)
        }
    }

    func testUnpluggedSpecificOutputDoesNotFollowAnotherDevice() {
        let controller = AppController()
        let model = SettingsModel(controller: controller, sample: [
            "AUDIO_REMOTE_ONLY": "1", "AUDIO_CAPTURE_SCOPE": "device", "AUDIO_OUTPUT_UID": "monitor",
        ])
        var outputs = AudioOutputs(devices: [.init(uid: "internal", name: "Speakers")], defaultUID: "internal")
        XCTAssertNil(outputs.label(for: model.audioRoute.uid))
        XCTAssertFalse(model.audioRoute.needsDevice)
        outputs.devices.append(.init(uid: "monitor", name: "Display"))
        XCTAssertEqual(outputs.label(for: model.audioRoute.uid), "Display")
        XCTAssertFalse(model.isDirty)
    }

    func testDuplicateNamesAndUIDSuffixesRemainDistinct() {
        let outputs = AudioOutputs(devices: [
            .init(uid: "first-12345678", name: "Display"),
            .init(uid: "second-12345678", name: "Display"),
            .init(uid: "another", name: "Display"),
        ])
        let labels = outputs.devices.compactMap { outputs.label(for: $0.uid) }
        XCTAssertEqual(Set(labels).count, outputs.devices.count)
        XCTAssertFalse(labels.contains { $0.contains("12345678") })
        let resorted = AudioOutputs(devices: outputs.devices.reversed())
        XCTAssertEqual(outputs.label(for: "another"), resorted.label(for: "another"))
    }

    func testMissingDefaultDoesNotSubstituteAnotherOutput() {
        var outputs = AudioOutputs(devices: [.init(uid: "loopback", name: "Virtual")])
        XCTAssertNil(outputs.defaultLabel)
        outputs.defaultUID = "unsupported"
        XCTAssertNil(outputs.defaultLabel)
        outputs.defaultUID = "loopback"
        XCTAssertEqual(outputs.defaultLabel, "Virtual")
    }

    func testOnlyOneAvailableOutputStreamIsSupported() {
        var pcm = AudioStreamBasicDescription()
        pcm.mFormatID = kAudioFormatLinearPCM
        pcm.mFormatFlags = kAudioFormatFlagIsFloat
        pcm.mBitsPerChannel = 32
        pcm.mChannelsPerFrame = 2
        pcm.mBytesPerFrame = 8
        pcm.mSampleRate = 48000
        XCTAssertTrue(AudioOutputs.canCapture([1]) { _ in pcm })
        XCTAssertFalse(AudioOutputs.canCapture([1]) { _ in nil })
        for streams: [AudioStreamID] in [[], [0], [1, 2]] {
            XCTAssertFalse(AudioOutputs.canCapture(streams) { _ in pcm })
        }
    }

    func testScopedCaptureMatchesTapFormats() {
        func accepts(_ channels: UInt32, _ bytes: UInt32, rate: Double = 48000,
                     flags: UInt32 = kAudioFormatFlagIsFloat, bits: UInt32 = 32,
                     format: UInt32 = kAudioFormatLinearPCM) -> Bool {
            var pcm = AudioStreamBasicDescription()
            pcm.mFormatID = format
            pcm.mFormatFlags = flags
            pcm.mBitsPerChannel = bits
            pcm.mChannelsPerFrame = channels
            pcm.mBytesPerFrame = bytes
            pcm.mSampleRate = rate
            return AudioOutputs.canCapture([1]) { _ in pcm }
        }
        let planar = kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved
        XCTAssertTrue(accepts(1, 4, rate: 8000))
        XCTAssertTrue(accepts(2, 8, rate: 192000))
        XCTAssertTrue(accepts(2, 4, flags: planar))
        XCTAssertFalse(accepts(2, 8, flags: planar))
        XCTAssertFalse(accepts(2, 4))
        XCTAssertFalse(accepts(6, 24))
        XCTAssertFalse(accepts(1, 4, bits: 16))
        XCTAssertFalse(accepts(1, 4, flags: kAudioFormatFlagIsSignedInteger))
        XCTAssertFalse(accepts(1, 4, flags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsBigEndian))
        XCTAssertFalse(accepts(2, 8, format: kAudioFormatMPEG4AAC))
        for rate: Double in [.nan, .infinity, 7999, 44100.5, 192001] {
            XCTAssertFalse(accepts(2, 8, rate: rate))
        }
    }

    func testExtraFlagsDisplayTheirRouteWithoutAddingDedicatedKeys() {
        let controller = AppController()
        let model = SettingsModel(controller: controller, sample: [
            "EXTRA_FLAGS": "--audio-remote-only --audio-capture-scope=device --audio-output-uid 'USB DAC'",
        ])
        let route = model.audioRoute
        XCTAssertTrue(route.remoteOnly)
        XCTAssertTrue(route.forcedRemote)
        XCTAssertTrue(route.forcedRoute)
        XCTAssertEqual(route.scope, "device")
        XCTAssertEqual(route.uid, "USB DAC")
        XCTAssertFalse(model.isDirty)
    }

    func testOpaqueUIDRoundTripsAndCannotAddConfigLines() throws {
        let config = try ConfigDocument(data: Data("AUDIO_REMOTE_ONLY=1\n".utf8))
        for uid in ["BuiltInSpeaker", "Device = 3 #2", "Amy's USB DAC #3", " 音频 \"1\" #2 ", "a=b"] {
            let data = try config.replacing(["AUDIO_OUTPUT_UID": uid])
            let written = try ConfigDocument(data: data)
            XCTAssertEqual(written.values["AUDIO_OUTPUT_UID"], uid)
        }
        XCTAssertThrowsError(try config.replacing(["AUDIO_OUTPUT_UID": "speaker\r\nUSE_KEYCHAIN=0"]))
    }
}
