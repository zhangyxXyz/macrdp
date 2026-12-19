// In-process HAL host double. No driver installation, audio I/O or live settings.
// clang -Wall -Wextra -Werror -framework CoreAudio -framework CoreFoundation \
//     audioplugin/mic_name_test.c -o /tmp/mic_name_test && /tmp/mic_name_test
#include <assert.h>
#include <stdio.h>
#include "macrdp_mic.c"

static const AudioObjectPropertyAddress nameAddress = {
    'mrnm', kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
};
static CFPropertyListRef stored;
static unsigned writes, notifications, pluginNotifications;
static Boolean failWrite;

static void expect_string(AudioObjectPropertySelector selector, CFStringRef expected) {
    AudioObjectPropertyAddress address = nameAddress;
    address.mSelector = selector;
    CFStringRef value = NULL;
    UInt32 size = 0;
    assert(MacRDPMic_GetPropertyData(gDriverRef, kObjectID_Device, 0, &address, 0, NULL,
                                    sizeof(value), &size, &value) == noErr);
    assert(size == sizeof(value) && CFEqual(value, expected));
    CFRelease(value);
}

static OSStatus copy_storage(AudioServerPlugInHostRef host, CFStringRef key, CFPropertyListRef* data) {
    assert(host == gHost && CFEqual(key, CFSTR(kNameStorageKey)));
    *data = stored ? CFRetain(stored) : NULL;
    return noErr;
}

static OSStatus write_storage(AudioServerPlugInHostRef host, CFStringRef key, CFPropertyListRef value) {
    assert(host == gHost && CFEqual(key, CFSTR(kNameStorageKey)));
    if (failWrite) return kAudioHardwareUnspecifiedError;
    if (stored) CFRelease(stored);
    stored = CFRetain(value);
    ++writes;
    return noErr;
}

static OSStatus changed(AudioServerPlugInHostRef host, AudioObjectID device, UInt32 count,
                        const AudioObjectPropertyAddress* address) {
    assert(host == gHost);
    if (device == kObjectID_PlugIn) {
        assert(count == 1 && address[0].mSelector == nameAddress.mSelector);
        ++pluginNotifications;
        return noErr;
    }
    assert(device == kObjectID_Device && count == 2);
    assert(address[0].mSelector == kAudioObjectPropertyName && address[1].mSelector == nameAddress.mSelector);
    for (UInt32 i = 0; i < count; ++i) {
        assert(address[i].mScope == nameAddress.mScope && address[i].mElement == nameAddress.mElement);
    }
    // Reentrant read must observe the committed value without a deadlock.
    expect_string(kAudioObjectPropertyName, stored);
    expect_string(nameAddress.mSelector, stored);
    ++notifications;
    return noErr;
}

static OSStatus rename_mic(CFTypeRef value) {
    return MacRDPMic_SetPropertyData(gDriverRef, kObjectID_Device, 0, &nameAddress,
                                     0, NULL, sizeof(value), &value);
}

int main(void) {
    AudioServerPlugInHostInterface host = {
        .CopyFromStorage = copy_storage, .WriteToStorage = write_storage, .PropertiesChanged = changed
    };
    gHost = &host;
    stored = kCFBooleanFalse;
    load_device_name(gHost);
    expect_string(kAudioObjectPropertyName, CFSTR(kDeviceName));
    assert(CFEqual(CFSTR(kDeviceName), CFSTR("Remote Microphone")));
    Boolean writable = false;
    assert(MacRDPMic_IsPropertySettable(gDriverRef, kObjectID_Device, 0, &nameAddress, &writable) == noErr && writable);
    AudioObjectPropertyAddress infoAddress = nameAddress;
    infoAddress.mSelector = kAudioObjectPropertyCustomPropertyInfoList;
    assert(MacRDPMic_HasProperty(gDriverRef, kObjectID_Device, 0, &infoAddress));
    assert(MacRDPMic_IsPropertySettable(gDriverRef, kObjectID_Device, 0, &infoAddress, &writable) == noErr && !writable);
    UInt32 size = 0;
    AudioServerPlugInCustomPropertyInfo info = {0};
    assert(MacRDPMic_GetPropertyDataSize(gDriverRef, kObjectID_Device, 0, &infoAddress, 0, NULL, &size) == noErr);
    assert(size == sizeof(info));
    assert(MacRDPMic_GetPropertyData(gDriverRef, kObjectID_Device, 0, &infoAddress, 0, NULL,
                                     sizeof(info), &size, &info) == noErr);
    assert(size == sizeof(info) && info.mSelector == 'mrnm' &&
           info.mPropertyDataType == kAudioServerPlugInCustomPropertyDataTypeCFString &&
           info.mQualifierDataType == kAudioServerPlugInCustomPropertyDataTypeNone);
    AudioObjectPropertyAddress standardName = nameAddress;
    standardName.mSelector = kAudioObjectPropertyName;
    assert(MacRDPMic_IsPropertySettable(gDriverRef, kObjectID_Device, 0, &standardName, &writable) == noErr && !writable);
    assert(MacRDPMic_SetPropertyData(gDriverRef, kObjectID_Device, 0, &standardName, 0, NULL, 0, NULL) ==
           kAudioHardwareUnsupportedOperationError);
    AudioObjectPropertyAddress scoped = nameAddress;
    scoped.mScope = kAudioObjectPropertyScopeInput;
    assert(!MacRDPMic_HasProperty(gDriverRef, kObjectID_Device, 0, &scoped));
    assert(!MacRDPMic_HasProperty(gDriverRef, kObjectID_Stream_Input, 0, &nameAddress));
    AudioObjectPropertyAddress uid = nameAddress;
    uid.mSelector = kAudioDevicePropertyDeviceUID;
    assert(MacRDPMic_IsPropertySettable(gDriverRef, kObjectID_Device, 0, &uid, &writable) == noErr && !writable);
    assert(MacRDPMic_SetPropertyData(gDriverRef, kObjectID_Device, 0, &uid, 0, NULL, 0, NULL) ==
           kAudioHardwareUnsupportedOperationError);
    assert(MacRDPMic_SetPropertyData(gDriverRef, kObjectID_Device, 0, &nameAddress, 0, NULL, 1, "x") ==
           kAudioHardwareBadPropertySizeError);
    assert(rename_mic(NULL) != noErr && rename_mic(kCFBooleanTrue) != noErr);
    assert(rename_mic(CFSTR("")) != noErr && rename_mic(CFSTR("   ")) != noErr);
    assert(rename_mic(CFSTR("a\nb")) != noErr && rename_mic(CFSTR("a\u2028b")) != noErr);
    assert(rename_mic(CFSTR("a\tb")) != noErr);
    assert(writes == 0 && notifications == 0);
    CFMutableStringRef input = CFStringCreateMutable(NULL, 0);
    CFStringAppend(input, CFSTR("  会议麦克风 🎤  "));
    assert(rename_mic(input) == noErr);
    CFStringReplaceAll(input, CFSTR("different"));
    expect_string(kAudioObjectPropertyName, CFSTR("会议麦克风 🎤"));
    assert(rename_mic(CFSTR("会议麦克风 🎤")) == noErr);
    assert(writes == 1 && notifications == 1);
    failWrite = true;
    assert(rename_mic(input) == kAudioHardwareUnspecifiedError);
    assert(writes == 1 && notifications == 1);
    expect_string(kAudioObjectPropertyName, CFSTR("会议麦克风 🎤"));
    failWrite = false;
    CFRelease(gDeviceName);
    gDeviceName = NULL;
    load_device_name(gHost);
    expect_string(kAudioObjectPropertyName, CFSTR("会议麦克风 🎤"));
    CFStringReplaceAll(input, CFSTR(""));
    for (int i = 0; i < 32; ++i) CFStringAppend(input, CFSTR("🎤"));
    assert(rename_mic(input) == noErr);
    CFStringAppend(input, CFSTR("x"));
    assert(rename_mic(input) != noErr);
    CFRelease(input);
    assert(rename_mic(CFSTR(kDeviceName)) == noErr);
    expect_string(kAudioObjectPropertyName, CFSTR(kDeviceName));
    expect_string(kAudioDevicePropertyDeviceUID, CFSTR(kDeviceUID));
    assert(writes == 3 && notifications == 3 && pluginNotifications == 3);

    // The plug-in remains available while the device is absent from the list.
    atomic_store(&gDeviceListed, false);
    AudioServerPlugInCustomPropertyInfo props[2] = {0};
    assert(MacRDPMic_GetPropertyData(gDriverRef, kObjectID_PlugIn, 0, &infoAddress, 0, NULL,
                                     sizeof(props), &size, props) == noErr);
    assert(size == sizeof(props) && props[0].mSelector == 'mrOS' && props[1].mSelector == 'mrnm');
    assert(props[0].mPropertyDataType == kAudioServerPlugInCustomPropertyDataTypeCFPropertyList);
    assert(props[1].mPropertyDataType == kAudioServerPlugInCustomPropertyDataTypeCFString);
    AudioObjectPropertyAddress mode = nameAddress;
    mode.mSelector = 'mrOS';
    assert(MacRDPMic_IsPropertySettable(gDriverRef, kObjectID_PlugIn, 0, &mode, &writable) == noErr && writable);
    assert(!MacRDPMic_HasProperty(gDriverRef, kObjectID_Device, 0, &mode));
    assert(!MacRDPMic_HasProperty(gDriverRef, kObjectID_PlugIn, 0, &scoped));
    CFStringRef hidden = CFSTR("Hidden mic");
    assert(MacRDPMic_SetPropertyData(gDriverRef, kObjectID_PlugIn, 0, &mode, 0, NULL,
                                     sizeof(hidden), &hidden) == kAudioHardwareIllegalOperationError);
    assert(MacRDPMic_SetPropertyData(gDriverRef, kObjectID_PlugIn, 0, &nameAddress, 0, NULL,
                                     sizeof(hidden), &hidden) == noErr);
    CFStringRef readBack = NULL;
    assert(MacRDPMic_GetPropertyData(gDriverRef, kObjectID_PlugIn, 0, &nameAddress, 0, NULL,
                                     sizeof(readBack), &size, &readBack) == noErr);
    assert(CFEqual(hidden, readBack) && !atomic_load(&gDeviceListed));
    CFRelease(readBack);
    assert(writes == 4 && notifications == 3 && pluginNotifications == 4);
    atomic_store(&gDeviceListed, true);
    expect_string(kAudioObjectPropertyName, hidden);
    CFRelease(gDeviceName);
    CFRelease(stored);
    puts("Microphone name tests passed");
    return 0;
}
