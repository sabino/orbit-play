#include "diagnostics.hpp"

extern "C" {
#include <peer.h>
#include <peer_connection.h>
}

#include <cstring>
#include <dlfcn.h>

bool XboxCloudCheckWebRTC() {
    if (peer_init() != 0) return false;
    PeerConfiguration config{};
    config.video_codec = CODEC_H264;
    config.audio_codec = CODEC_OPUS;
    config.datachannel = DATA_CHANNEL_BINARY;
    auto *peer = peer_connection_create(&config);
    bool ready = false;
    if (peer) {
        const char *offer = peer_connection_create_offer(peer);
        ready = offer && std::strstr(offer, "a=fingerprint:") &&
            std::strstr(offer, "a=ice-ufrag:") && std::strstr(offer, "m=video");
        peer_connection_destroy(peer);
    }
    peer_deinit();
    return ready;
}

NSNumber *OrbitWiFiRSSI() {
    static void *framework = dlopen("/System/Library/PrivateFrameworks/MobileWiFi.framework/MobileWiFi",
                                    RTLD_LAZY | RTLD_LOCAL);
    if (!framework) return nil;
    static auto create = reinterpret_cast<CFTypeRef (*)(CFAllocatorRef, int)>(
        dlsym(framework, "WiFiManagerClientCreate"));
    static auto copyDevices = reinterpret_cast<CFArrayRef (*)(CFTypeRef)>(
        dlsym(framework, "WiFiManagerClientCopyDevices"));
    static auto copyProperty = reinterpret_cast<CFTypeRef (*)(CFTypeRef, CFStringRef)>(
        dlsym(framework, "WiFiDeviceClientCopyProperty"));
    if (!create || !copyDevices || !copyProperty) return nil;

    CFTypeRef manager = create(kCFAllocatorDefault, 0);
    if (!manager) return nil;
    CFArrayRef devices = copyDevices(manager);
    NSNumber *reading = nil;
    if (devices && CFArrayGetCount(devices)) {
        CFTypeRef data = copyProperty(CFArrayGetValueAtIndex(devices, 0), CFSTR("RSSI"));
        if (data && CFGetTypeID(data) == CFDictionaryGetTypeID()) {
            CFTypeRef value = CFDictionaryGetValue((CFDictionaryRef)data, CFSTR("RSSI_CTL_AGR"));
            int dbm = 0;
            if (value && CFGetTypeID(value) == CFNumberGetTypeID())
                CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &dbm);
            else if (value && CFGetTypeID(value) == CFStringGetTypeID())
                dbm = CFStringGetIntValue((CFStringRef)value);
            if (dbm < 0 && dbm >= -127) reading = @(dbm);
        }
        if (data) CFRelease(data);
    }
    if (devices) CFRelease(devices);
    CFRelease(manager);
    return reading;
}
