// No HAL calls, permission prompts or changes to the user's audio devices.
#include <assert.h>
#include <stdio.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>

// Two outputs with identical sample rates. Mock only HAL discovery and the
// final create call so tests also exercise construction of CATapDescription.
static AudioDeviceID systemOutput = 10, pinnedOutput = 20;
static UInt32 streamCount = 1;
static unsigned creations;
static NSString *expectedUID;
static OSStatus deviceData(AudioObjectID id, const AudioObjectPropertyAddress *address,
                           UInt32 qualifierSize, const void *qualifier, UInt32 *size, void *value) {
    switch (address->mSelector) {
        case kAudioHardwarePropertyDefaultOutputDevice:
            *(AudioDeviceID *)value = systemOutput;
            break;
        case kAudioHardwarePropertyTranslateUIDToDevice:
            assert(qualifierSize == sizeof(CFStringRef));
            assert(CFEqual(*(CFStringRef const *)qualifier, CFSTR("pinned")));
            *(AudioDeviceID *)value = pinnedOutput;
            break;
        case kAudioDevicePropertyDeviceIsAlive:
            *(UInt32 *)value = 1;
            break;
        case kAudioDevicePropertyDeviceUID:
            *(CFStringRef *)value = CFRetain(id == 10 ? CFSTR("speaker") : CFSTR("pinned"));
            break;
        case kAudioDevicePropertyStreams:
            assert(address->mScope == kAudioObjectPropertyScopeOutput);
            *(AudioStreamID *)value = id + 1;
            break;
        case kAudioStreamPropertyVirtualFormat:
            assert(*size == sizeof(AudioStreamBasicDescription));
            *(AudioStreamBasicDescription *)value = (AudioStreamBasicDescription){
                .mSampleRate=48000, .mFormatID=kAudioFormatLinearPCM, .mFormatFlags=kAudioFormatFlagIsFloat,
                .mBitsPerChannel=32, .mChannelsPerFrame=2, .mBytesPerFrame=8};
            break;
        default: assert(false);
    }
    return noErr;
}
static OSStatus deviceSize(AudioObjectID id, const AudioObjectPropertyAddress *address,
                          UInt32 qualifierSize, const void *qualifier, UInt32 *size) {
    assert(id && address->mSelector == kAudioDevicePropertyStreams &&
           address->mScope == kAudioObjectPropertyScopeOutput && !qualifierSize && !qualifier);
    *size = streamCount * sizeof(AudioStreamID);
    return noErr;
}
static OSStatus inspectTap(CATapDescription *desc, AudioObjectID *object) API_AVAILABLE(macos(14.2)) {
    assert(!*object && desc.privateTap && desc.muteBehavior == CATapMutedWhenTapped);
    assert(desc.exclusive && desc.processes.count == 0);
    if (expectedUID) {
        assert([desc.deviceUID isEqualToString:expectedUID] && [desc.stream isEqual:@0]);
    } else {
        assert(desc.deviceUID == nil && desc.mixdown);
    }
    creations++;
    return kAudioHardwareUnspecifiedError; // simulate denial before opening any hardware
}
#define AudioObjectGetPropertyData deviceData
#define AudioObjectGetPropertyDataSize deviceSize
#define AudioHardwareCreateProcessTap inspectTap
#include "native.m"

static void route_tests(void) {
    struct Tap current = {.follow_default=true};
    struct Tap fixed = {.output_uid=CFSTR("pinned")};
    assert(resolve_output(NULL, &current.output) == noErr);
    assert(resolve_output(fixed.output_uid, &fixed.output) == noErr);
    assert(macrdp_tap_route_unchanged(&current) && macrdp_tap_route_unchanged(&fixed));
    systemOutput = 30;
    assert(!macrdp_tap_route_unchanged(&current) && macrdp_tap_route_unchanged(&fixed));
    systemOutput = 10;
    pinnedOutput = 0;
    assert(!macrdp_tap_route_unchanged(&fixed));
    double rate = 0;
    int32_t error = 0;
    bool unavailable = false;
    assert(!macrdp_tap_open(false, "pinned", &rate, &error, &unavailable) && unavailable);
    assert(creations == 0);
    pinnedOutput = 42; // replug restores the UID with a new transient ID
    assert(!macrdp_tap_route_unchanged(&fixed));
    assert(resolve_output(fixed.output_uid, &fixed.output) == noErr && fixed.output.id == 42);
    assert(macrdp_tap_route_unchanged(&fixed));
    streamCount = 2;
    assert(!macrdp_tap_route_unchanged(&current));
    streamCount = 1;
    expectedUID = @"speaker";
    assert(!macrdp_tap_open(false, NULL, &rate, &error, &unavailable) && !unavailable);
    expectedUID = @"pinned";
    assert(!macrdp_tap_open(false, "pinned", &rate, &error, &unavailable) && !unavailable);
    expectedUID = nil;
    assert(!macrdp_tap_open(true, NULL, &rate, &error, &unavailable) && !unavailable);
    assert(creations == 3);
    puts("native audio routes: default, same-rate switch, pinned, offline, replug, all passed");
}

int main(void) {
    if (@available(macOS 14.2, *)) route_tests();
    AudioStreamBasicDescription format = {.mSampleRate=48000, .mFormatID=kAudioFormatLinearPCM,
        .mFormatFlags=kAudioFormatFlagIsFloat, .mBitsPerChannel=32, .mChannelsPerFrame=2, .mBytesPerFrame=8};
    assert(supported_format(format));
    format.mBytesPerFrame=16; assert(!supported_format(format));
    format.mBytesPerFrame=4; format.mFormatFlags |= kAudioFormatFlagIsNonInterleaved;
    assert(supported_format(format));
    format.mSampleRate=NAN; assert(!supported_format(format));
    format.mSampleRate=48000.5; assert(!supported_format(format));
    format.mSampleRate=48000; format.mBitsPerChannel=16; assert(!supported_format(format));
    struct Tap t = {0}; pthread_mutex_init(&t.mutex, NULL); atomic_init(&t.invalid, false);
    float l[CAPACITY], r[CAPACITY];
    float interleaved[] = {0.1, 0.2, 0.3, 0.4};
    AudioBufferList mono = {.mNumberBuffers=1, .mBuffers={{1, sizeof(interleaved), interleaved}}};
    receive(0, NULL, &mono, NULL, NULL, NULL, &t);
    assert(macrdp_tap_read(&t, l, r, CAPACITY) == 4);
    assert(l[3] == interleaved[3] && r[3] == l[3]);
    AudioBufferList input = {.mNumberBuffers=1, .mBuffers={{2, sizeof(interleaved), interleaved}}};
    receive(0, NULL, &input, NULL, NULL, NULL, &t);
    assert(macrdp_tap_read(&t, l, r, CAPACITY) == 2);
    assert(l[0] == interleaved[0] && r[0] == interleaved[1]);
    assert(l[1] == interleaved[2] && r[1] == interleaved[3]);
    assert(macrdp_tap_read(&t, l, r, CAPACITY) == 0);
    struct { UInt32 count; AudioBuffer buffers[2]; } planar = {2, {{1, 8, interleaved}, {1, 8, interleaved+2}}};
    receive(0, NULL, (AudioBufferList *)&planar, NULL, NULL, NULL, &t);
    assert(macrdp_tap_read(&t, l, r, 1) == 1);
    assert(l[0] == interleaved[0] && r[0] == interleaved[2]);
    assert(macrdp_tap_read(&t, l, r, CAPACITY) == 1);
    // Realtime callback never waits for a slow reader.
    pthread_mutex_lock(&t.mutex);
    receive(0, NULL, &input, NULL, NULL, NULL, &t);
    pthread_mutex_unlock(&t.mutex);
    assert(t.count == 0);
    float *large = calloc(2 * (CAPACITY+7), sizeof(float));
    for (size_t i=0; i<CAPACITY+7; i++) { large[2*i] = i; large[2*i+1] = -((float)i); }
    input.mBuffers[0] = (AudioBuffer){2, 2*(CAPACITY+7)*sizeof(float), large};
    receive(0, NULL, &input, NULL, NULL, NULL, &t);
    assert(macrdp_tap_read(&t, l, r, CAPACITY) == CAPACITY);
    assert(l[0] == 7 && r[CAPACITY-1] == -(CAPACITY+6));
    free(large);
    input.mBuffers[0].mNumberChannels = 0;
    receive(0, NULL, &input, NULL, NULL, NULL, &t);
    assert(macrdp_tap_read(&t, l, r, CAPACITY) == -1);
    pthread_mutex_destroy(&t.mutex);
    puts("native audio ring: interleaved, planar, partial read, empty, contention, overflow, invalid layout passed");
}
