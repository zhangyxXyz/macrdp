// Core Audio process-tap boundary. No system default-device, volume or mute writes.
// The private tap mutes its sources only while its private aggregate is read.
#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#include <pthread.h>
#include <stdatomic.h>
#include <math.h>

#define CAPACITY 8192
// The stream index for CATapDescription is relative to the output scope, not
// an AudioStreamID. Refuse ambiguous multi-stream devices rather than muting
// one stream while playing another locally.
struct Output {
    AudioDeviceID id;
    AudioStreamID stream;
    Float64 rate;
    UInt32 channels;
};
struct Tap {
    AudioObjectID tap, device;
    struct Output output; // zero for the explicit all-outputs mix
    bool follow_default;
    CFStringRef output_uid;
    AudioDeviceIOProcID proc;
    pthread_mutex_t mutex;
    float left[CAPACITY], right[CAPACITY];
    size_t head, count;
    double rate;
    _Atomic bool invalid;
};

// Neither allocates nor waits on the realtime callback. If the reader holds
// the ring, drop this callback rather than delaying coreaudiod.
static OSStatus receive(AudioObjectID device, const AudioTimeStamp *now,
                        const AudioBufferList *input, const AudioTimeStamp *at,
                        AudioBufferList *output, const AudioTimeStamp *outAt, void *context) {
    (void)device; (void)now; (void)at; (void)output; (void)outAt;
    struct Tap *t = context;
    if (!input || !input->mNumberBuffers) return noErr;
    const AudioBuffer *a = &input->mBuffers[0];
    const AudioBuffer *b = input->mNumberBuffers == 2 ? &input->mBuffers[1] : a;
    bool planar = input->mNumberBuffers == 2 && a->mNumberChannels == 1 && b->mNumberChannels == 1;
    bool interleaved = input->mNumberBuffers == 1 && a->mNumberChannels == 2;
    bool mono = input->mNumberBuffers == 1 && a->mNumberChannels == 1;
    if ((!planar && !interleaved && !mono) || a->mDataByteSize % (sizeof(float) * a->mNumberChannels) ||
        (planar && b->mDataByteSize != a->mDataByteSize)) {
        atomic_store(&t->invalid, true); return noErr;
    }
    if (!a->mData || !b->mData) return noErr;
    size_t frames = a->mDataByteSize / (sizeof(float) * a->mNumberChannels);
    if (pthread_mutex_trylock(&t->mutex)) return noErr;
    const float *l = a->mData, *r = b->mData;
    // Retain freshest audio, with bounded memory even after a stalled reader.
    size_t start = frames > CAPACITY ? frames - CAPACITY : 0;
    for (size_t i = start; i < frames; i++) {
        if (t->count == CAPACITY) { t->head = (t->head + 1) % CAPACITY; t->count--; }
        size_t dst = (t->head + t->count++) % CAPACITY;
        t->left[dst] = l[interleaved ? 2*i : i];
        t->right[dst] = r[interleaved ? 2*i+1 : i];
    }
    pthread_mutex_unlock(&t->mutex);
    return noErr;
}

static bool supported_format(AudioStreamBasicDescription f) {
    return f.mFormatID == kAudioFormatLinearPCM &&
        (f.mFormatFlags & kAudioFormatFlagIsFloat) &&
        !(f.mFormatFlags & kAudioFormatFlagIsBigEndian) &&
        f.mBitsPerChannel == 32 && (f.mChannelsPerFrame == 1 || f.mChannelsPerFrame == 2) &&
        f.mBytesPerFrame == ((f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) ? 4 : 4*f.mChannelsPerFrame) &&
        isfinite(f.mSampleRate) && f.mSampleRate >= 8000 && f.mSampleRate <= 192000 &&
        floor(f.mSampleRate) == f.mSampleRate;
}

static OSStatus property(AudioObjectID object, UInt32 selector, UInt32 scope, UInt32 size, void *value) {
    AudioObjectPropertyAddress address = {selector, scope, kAudioObjectPropertyElementMain};
    UInt32 actual = size;
    OSStatus status = AudioObjectGetPropertyData(object, &address, 0, NULL, &actual, value);
    if (status) return status;
    return actual == size ? noErr : kAudioHardwareBadPropertySizeError;
}

// Query only. No tap is created until an output is available, so an offline
// pinned device may safely be polled without triggering a permission prompt.
static OSStatus resolve_output(CFStringRef uid, struct Output *output) {
    const UInt32 global = kAudioObjectPropertyScopeGlobal;
    AudioDeviceID id = kAudioObjectUnknown;
    OSStatus status;
    if (uid) {
        AudioObjectPropertyAddress address = {kAudioHardwarePropertyTranslateUIDToDevice, global, 0};
        UInt32 size = sizeof(id);
        status = AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, sizeof(uid),
                                            &uid, &size, &id);
    } else {
        status = property(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice,
                          global, sizeof(id), &id);
    }
    if (status) return status;
    UInt32 alive = 0;
    if (!id || property(id, kAudioDevicePropertyDeviceIsAlive, global, sizeof(alive), &alive) || !alive)
        return kAudioHardwareBadDeviceError;
    AudioStreamID stream = kAudioObjectUnknown;
    AudioObjectPropertyAddress streams = {kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, 0};
    UInt32 bytes = 0;
    if (AudioObjectGetPropertyDataSize(id, &streams, 0, NULL, &bytes) || bytes != sizeof(stream))
        return kAudioDeviceUnsupportedFormatError;
    status = property(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput,
                      sizeof(stream), &stream);
    if (status || !stream) return kAudioDeviceUnsupportedFormatError;
    AudioStreamBasicDescription format = {0};
    status = property(stream, kAudioStreamPropertyVirtualFormat, global, sizeof(format), &format);
    if (status) return status;
    if (!supported_format(format)) return kAudioDeviceUnsupportedFormatError;
    *output = (struct Output){id, stream, format.mSampleRate, format.mChannelsPerFrame};
    return noErr;
}

static bool same_output(struct Output a, struct Output b) {
    return a.id == b.id && a.stream == b.stream && a.rate == b.rate && a.channels == b.channels;
}

bool macrdp_tap_route_unchanged(void *handle) {
    struct Tap *t = handle;
    if (!t->output.id) return true;
    @autoreleasepool {
        struct Output current;
        return resolve_output(t->follow_default ? NULL : t->output_uid, &current) == noErr &&
            same_output(t->output, current);
    }
}

static OSStatus close_tap(struct Tap *t) {
    if (!t) return noErr;
    OSStatus failure = noErr;
    bool callback_removed = true;
    if (t->proc) {
        AudioDeviceStop(t->device, t->proc);
        OSStatus status = AudioDeviceDestroyIOProcID(t->device, t->proc);
        // Still attempt aggregate/tap teardown to release source muting even
        // when HAL rejects IOProc destruction. Retain context in that rare
        // failure case; freeing a possibly live callback would be unsafe.
        if (status) { failure = status; callback_removed = false; }
    }
    if (t->device) { OSStatus status = AudioHardwareDestroyAggregateDevice(t->device); if (status) failure = status; }
    if (@available(macOS 14.2, *)) {
        if (t->tap) {
            OSStatus status = AudioHardwareDestroyProcessTap(t->tap);
            if (status) failure = status;
        }
    }
    if (t->output_uid) CFRelease(t->output_uid);
    if (callback_removed) { pthread_mutex_destroy(&t->mutex); free(t); }
    return failure;
}

// Only an explicit all_outputs request can create a global tap. A null UID
// otherwise means follow the current system default, even on older configs.
void *macrdp_tap_open(bool all_outputs, const char *uid, double *rate, int32_t *error, bool *unavailable) {
    *error = kAudioHardwareUnsupportedOperationError;
    *unavailable = false;
    if (@available(macOS 14.2, *)) {
        @autoreleasepool {
            NSString *selected = uid ? [NSString stringWithUTF8String:uid] : nil;
            if (uid && (all_outputs || !selected.length)) return NULL;
            struct Tap *t = calloc(1, sizeof(*t));
            if (!t) { *error = -108; return NULL; }
            pthread_mutex_init(&t->mutex, NULL);
            atomic_init(&t->invalid, false);
            CATapDescription *description;
            if (all_outputs) {
                description = [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:@[]];
            } else {
                t->follow_default = !uid;
                OSStatus result = resolve_output((__bridge CFStringRef)selected, &t->output);
                if (!result) {
                    result = property(t->output.id, kAudioDevicePropertyDeviceUID,
                                      kAudioObjectPropertyScopeGlobal, sizeof(t->output_uid), &t->output_uid);
                }
                NSString *resolved = (__bridge NSString *)t->output_uid;
                if (result || !resolved.length || (selected && ![selected isEqualToString:resolved])) {
                    *unavailable = true;
                    *error = result ?: kAudioHardwareBadDeviceError;
                    close_tap(t);
                    return NULL;
                }
                description = [[CATapDescription alloc] initExcludingProcesses:@[]
                                                                  andDeviceUID:resolved withStream:0];
            }
            description.name = @"macrdp remote audio";
            description.privateTap = YES;
            description.muteBehavior = CATapMutedWhenTapped;
            OSStatus status = AudioHardwareCreateProcessTap(description, &t->tap);
            AudioStreamBasicDescription format = {0};
            AudioObjectPropertyAddress address = {kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal, 0};
            UInt32 size = sizeof(format);
            if (!status) status = AudioObjectGetPropertyData(t->tap, &address, 0, NULL, &size, &format);
            if (!status && !supported_format(format))
                status = kAudioDeviceUnsupportedFormatError;
            if (!status) {
                t->rate = format.mSampleRate;
                NSDictionary *aggregate = @{
                    @kAudioAggregateDeviceNameKey: @"macrdp private audio capture",
                    @kAudioAggregateDeviceUIDKey: NSUUID.UUID.UUIDString,
                    @kAudioAggregateDeviceIsPrivateKey: @YES,
                    @kAudioAggregateDeviceTapAutoStartKey: @NO,
                    @kAudioAggregateDeviceTapListKey: @[@{
                        @kAudioSubTapUIDKey: description.UUID.UUIDString,
                        @kAudioSubTapDriftCompensationKey: @YES
                    }]
                };
                status = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)aggregate, &t->device);
            }
            if (!status) status = AudioDeviceCreateIOProcID(t->device, receive, t, &t->proc);
            if (!status && !macrdp_tap_route_unchanged(t)) {
                status = kAudioHardwareBadDeviceError;
                *unavailable = true;
            }
            if (!status) status = AudioDeviceStart(t->device, t->proc);
            if (status) { OSStatus cleanup = close_tap(t); if (cleanup) NSLog(@"macrdp audio tap initialization cleanup failed: %d", cleanup); *error = status; return NULL; }
            *rate = t->rate; *error = 0;
            return t;
        }
    }
    return NULL;
}

// Called by the capture worker, never on the RDP/network thread.
int32_t macrdp_tap_read(void *handle, float *left, float *right, uint32_t capacity) {
    struct Tap *t = handle;
    if (atomic_load(&t->invalid)) return -1;
    pthread_mutex_lock(&t->mutex);
    size_t n = MIN(t->count, capacity);
    for (size_t i = 0; i < n; i++) {
        size_t index = (t->head + i) % CAPACITY;
        left[i] = t->left[index]; right[i] = t->right[index];
    }
    t->head = (t->head + n) % CAPACITY; t->count -= n;
    pthread_mutex_unlock(&t->mutex);
    return (int32_t)n;
}

// A format change must rebuild the resampler; never decode a new rate/layout
// using the old ASBD. Called at low frequency outside the realtime callback.
bool macrdp_tap_format_unchanged(void *handle) {
    struct Tap *t = handle;
    AudioStreamBasicDescription format = {0};
    AudioObjectPropertyAddress address = {kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal, 0};
    UInt32 size = sizeof(format);
    return AudioObjectGetPropertyData(t->tap, &address, 0, NULL, &size, &format) == noErr &&
        supported_format(format) && format.mSampleRate == t->rate;
}
int32_t macrdp_tap_close(void *handle) { return close_tap(handle); }
