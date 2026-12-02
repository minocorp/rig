#import "PlatformCBridge.h"

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import <IOKit/hidsystem/event_status_driver.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <mach/processor_info.h>
#import <sys/sysctl.h>
#import <sys/mount.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <net/if_dl.h>

// MARK: - Carbon Hotkeys

static EventHandlerRef gHotKeyHandlerRef = NULL;
static RigCarbonHotKeyCallback gHotKeyCallback = NULL;
static void *gHotKeyUserData = NULL;
static const OSType kRigHotKeySignature = 'RIGK';

static OSStatus RigHotKeyEventProc(EventHandlerCallRef nextHandler, EventRef theEvent, void *userData) {
    (void)nextHandler;
    (void)userData;
    EventHotKeyID hotKeyID;
    OSStatus status = GetEventParameter(
        theEvent,
        kEventParamDirectObject,
        typeEventHotKeyID,
        NULL,
        sizeof(hotKeyID),
        NULL,
        &hotKeyID
    );
    if (status == noErr && hotKeyID.signature == kRigHotKeySignature && gHotKeyCallback != NULL) {
        gHotKeyCallback(hotKeyID.id, gHotKeyUserData);
    }
    return noErr;
}

bool RigCarbonInstallHandler(RigCarbonHotKeyCallback callback, void *userData) {
    gHotKeyCallback = callback;
    gHotKeyUserData = userData;
    if (gHotKeyHandlerRef != NULL) {
        return true;
    }
    EventTypeSpec eventType;
    eventType.eventClass = kEventClassKeyboard;
    eventType.eventKind = kEventHotKeyPressed;
    OSStatus status = InstallEventHandler(
        GetApplicationEventTarget(),
        NewEventHandlerUPP(RigHotKeyEventProc),
        1,
        &eventType,
        NULL,
        &gHotKeyHandlerRef
    );
    return status == noErr;
}

void *RigCarbonRegisterHotKey(uint32_t hotkeyID, uint32_t keyCode, uint32_t carbonModifiers) {
    EventHotKeyRef hotKeyRef = NULL;
    EventHotKeyID idStruct;
    idStruct.signature = kRigHotKeySignature;
    idStruct.id = hotkeyID;
    OSStatus status = RegisterEventHotKey(
        keyCode,
        carbonModifiers,
        idStruct,
        GetApplicationEventTarget(),
        0,
        &hotKeyRef
    );
    if (status != noErr) {
        return NULL;
    }
    return (void *)hotKeyRef;
}

void RigCarbonUnregisterHotKey(void *hotKeyRef) {
    if (hotKeyRef != NULL) {
        UnregisterEventHotKey((EventHotKeyRef)hotKeyRef);
    }
}

// MARK: - Accessibility Helpers

typedef AXError (*AXUIElementGetWindowFn)(AXUIElementRef, CGWindowID *);

bool RigAXGetWindowID(AXUIElementRef element, CGWindowID *outWindowID) {
    static AXUIElementGetWindowFn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (AXUIElementGetWindowFn)dlsym(RTLD_DEFAULT, "_AXUIElementGetWindow");
    });
    if (!fn || !element || !outWindowID) {
        return false;
    }
    CGWindowID wid = kCGNullWindowID;
    if (fn(element, &wid) == kAXErrorSuccess && wid != kCGNullWindowID) {
        *outWindowID = wid;
        return true;
    }
    return false;
}

// MARK: - Media Key Parsing

bool RigParseMediaKeyEvent(CGEventRef event, RigMediaKeyInfo *outInfo) {
    if (!event || !outInfo) {
        return false;
    }
    if ((uint32_t)CGEventGetType(event) != 14) { // NX_SYSDEFINED
        return false;
    }
    @autoreleasepool {
        NSEvent *nsEvent = [NSEvent eventWithCGEvent:event];
        if (!nsEvent || nsEvent.subtype != 8) {
            return false;
        }
        NSInteger data1 = nsEvent.data1;
        int32_t keyCode = (int32_t)((data1 & 0xFFFF0000) >> 16);
        int32_t keyFlags = (int32_t)(data1 & 0x0000FFFF);
        int32_t keyState = (keyFlags & 0xFF00) >> 8;
        outInfo->keyCode = keyCode;
        outInfo->isKeyDown = (keyState == 0x0A);
        outInfo->isRepeat = (keyFlags & 0x1) != 0;
        return true;
    }
}

// MARK: - Appearance (Zero-TCC SkyLight dlsym)

typedef BOOL (*SLSGetAppearanceThemeLegacyFn)(void);
typedef void (*SLSSetAppearanceThemeLegacyFn)(BOOL);

static void *RigSkyLightHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
    });
    return handle;
}

bool RigIsDarkMode(void) {
    void *handle = RigSkyLightHandle();
    if (handle) {
        SLSGetAppearanceThemeLegacyFn fn = (SLSGetAppearanceThemeLegacyFn)dlsym(handle, "SLSGetAppearanceThemeLegacy");
        if (fn) {
            return fn() ? true : false;
        }
    }
    NSString *style = [[NSUserDefaults standardUserDefaults] stringForKey:@"AppleInterfaceStyle"];
    return [style isEqualToString:@"Dark"];
}

bool RigSetDarkMode(bool dark) {
    void *handle = RigSkyLightHandle();
    if (handle) {
        SLSSetAppearanceThemeLegacyFn fn = (SLSSetAppearanceThemeLegacyFn)dlsym(handle, "SLSSetAppearanceThemeLegacy");
        if (fn) {
            fn(dark ? YES : NO);
            return true;
        }
    }
    if (dark) {
        CFPreferencesSetAppValue(CFSTR("AppleInterfaceStyle"), CFSTR("Dark"), kCFPreferencesAnyApplication);
    } else {
        CFPreferencesSetAppValue(CFSTR("AppleInterfaceStyle"), NULL, kCFPreferencesAnyApplication);
    }
    CFPreferencesAppSynchronize(kCFPreferencesAnyApplication);
    [[NSDistributedNotificationCenter defaultCenter]
        postNotificationName:@"AppleInterfaceThemeChangedNotification"
                      object:nil
                    userInfo:nil
          deliverImmediately:YES];
    return true;
}

// MARK: - Mouse Acceleration

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
bool RigGetMouseScaling(double *outScaling) {
    if (!outScaling) return false;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass));
    if (!service) return false;
    io_connect_t connect = 0;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), kIOHIDParamConnectType, &connect);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS) return false;

    double scaling = 0.0;
    kr = IOHIDGetAccelerationWithKey(connect, CFSTR(kIOHIDMouseAccelerationType), &scaling);
    IOServiceClose(connect);
    if (kr != KERN_SUCCESS) return false;
    *outScaling = scaling;
    return true;
}

bool RigSetMouseScaling(double scaling) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass));
    if (!service) return false;
    io_connect_t connect = 0;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), kIOHIDParamConnectType, &connect);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS) return false;

    kr = IOHIDSetAccelerationWithKey(connect, CFSTR(kIOHIDMouseAccelerationType), scaling);
    IOServiceClose(connect);
    return kr == KERN_SUCCESS;
}
#pragma clang diagnostic pop

// MARK: - System Metrics

bool RigReadSystemMetrics(RigRawMetrics *outMetrics) {
    if (!outMetrics) return false;
    memset(outMetrics, 0, sizeof(RigRawMetrics));

    // CPU ticks
    host_cpu_load_info_data_t cpuInfo;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, (host_info_t)&cpuInfo, &count) == KERN_SUCCESS) {
        outMetrics->cpuUserTicks = cpuInfo.cpu_ticks[CPU_STATE_USER];
        outMetrics->cpuSystemTicks = cpuInfo.cpu_ticks[CPU_STATE_SYSTEM];
        outMetrics->cpuIdleTicks = cpuInfo.cpu_ticks[CPU_STATE_IDLE];
        outMetrics->cpuNiceTicks = cpuInfo.cpu_ticks[CPU_STATE_NICE];
    }

    // Total physical memory
    uint64_t totalMem = 0;
    size_t memLen = sizeof(totalMem);
    if (sysctlbyname("hw.memsize", &totalMem, &memLen, NULL, 0) == 0) {
        outMetrics->memoryTotalBytes = totalMem;
    }

    // Used memory (active + wired + compressed)
    vm_statistics64_data_t vmStats;
    mach_msg_type_number_t vmCount = HOST_VM_INFO64_COUNT;
    vm_size_t pageSize = 0;
    host_page_size(mach_host_self(), &pageSize);
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vmStats, &vmCount) == KERN_SUCCESS) {
        uint64_t usedPages = (uint64_t)vmStats.active_count
            + (uint64_t)vmStats.wire_count
            + (uint64_t)vmStats.compressor_page_count;
        outMetrics->memoryUsedBytes = usedPages * (uint64_t)pageSize;
    }

    // Disk usage (root volume)
    struct statfs fsStats;
    if (statfs("/", &fsStats) == 0) {
        outMetrics->diskTotalBytes = (uint64_t)fsStats.f_blocks * (uint64_t)fsStats.f_bsize;
        outMetrics->diskFreeBytes = (uint64_t)fsStats.f_bavail * (uint64_t)fsStats.f_bsize;
    }

    // Network cumulative bytes across active non-loopback interfaces
    struct ifaddrs *ifaddr = NULL;
    if (getifaddrs(&ifaddr) == 0 && ifaddr != NULL) {
        for (struct ifaddrs *ifa = ifaddr; ifa != NULL; ifa = ifa->ifa_next) {
            if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_LINK) continue;
            if ((ifa->ifa_flags & IFF_LOOPBACK) != 0) continue;
            if ((ifa->ifa_flags & IFF_UP) == 0) continue;
            struct if_data *data = (struct if_data *)ifa->ifa_data;
            if (data) {
                outMetrics->netRxBytes += data->ifi_ibytes;
                outMetrics->netTxBytes += data->ifi_obytes;
            }
        }
        freeifaddrs(ifaddr);
    }

    // Battery
    CFTypeRef blob = IOPSCopyPowerSourcesInfo();
    if (blob) {
        CFArrayRef sources = IOPSCopyPowerSourcesList(blob);
        if (sources) {
            CFIndex num = CFArrayGetCount(sources);
            for (CFIndex i = 0; i < num; i++) {
                CFTypeRef ps = CFArrayGetValueAtIndex(sources, i);
                CFDictionaryRef desc = IOPSGetPowerSourceDescription(blob, ps);
                if (!desc) continue;
                CFStringRef type = CFDictionaryGetValue(desc, CFSTR(kIOPSTypeKey));
                if (type && CFEqual(type, CFSTR(kIOPSInternalBatteryType))) {
                    outMetrics->hasBattery = true;
                    CFNumberRef cap = CFDictionaryGetValue(desc, CFSTR(kIOPSCurrentCapacityKey));
                    CFNumberRef maxCap = CFDictionaryGetValue(desc, CFSTR(kIOPSMaxCapacityKey));
                    int32_t cur = 0, maxv = 100;
                    if (cap) CFNumberGetValue(cap, kCFNumberSInt32Type, &cur);
                    if (maxCap) CFNumberGetValue(maxCap, kCFNumberSInt32Type, &maxv);
                    outMetrics->batteryPercent = maxv > 0 ? (cur * 100 / maxv) : cur;
                    CFBooleanRef charging = CFDictionaryGetValue(desc, CFSTR(kIOPSIsChargingKey));
                    outMetrics->isCharging = (charging && CFBooleanGetValue(charging));
                    break;
                }
            }
            CFRelease(sources);
        }
        CFRelease(blob);
    }

    return true;
}

// MARK: - Apple Silicon DDC/CI (IOAVService via dlsym)

typedef CFTypeRef (*IOAVServiceCreateWithServiceFn)(CFAllocatorRef, io_service_t);
typedef IOReturn (*IOAVServiceWriteI2CFn)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
typedef IOReturn (*IOAVServiceReadI2CFn)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);

static IOAVServiceCreateWithServiceFn gIOAVCreate = NULL;
static IOAVServiceWriteI2CFn gIOAVWrite = NULL;
static IOAVServiceReadI2CFn gIOAVRead = NULL;

static void RigLoadIOAVSymbols(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (!handle) handle = RTLD_DEFAULT;
        gIOAVCreate = (IOAVServiceCreateWithServiceFn)dlsym(handle, "IOAVServiceCreateWithService");
        gIOAVWrite = (IOAVServiceWriteI2CFn)dlsym(handle, "IOAVServiceWriteI2C");
        gIOAVRead = (IOAVServiceReadI2CFn)dlsym(handle, "IOAVServiceReadI2C");
    });
}

static CFTypeRef RigCopyAVServiceAtIndex(uint32_t targetIndex) {
    RigLoadIOAVSymbols();
    if (!gIOAVCreate) return NULL;

    io_iterator_t iter = 0;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter);
    if (kr != KERN_SUCCESS) return NULL;

    uint32_t idx = 0;
    CFTypeRef result = NULL;
    io_service_t service = 0;
    while ((service = IOIteratorNext(iter)) != 0) {
        CFTypeRef loc = IORegistryEntryCreateCFProperty(service, CFSTR("Location"), kCFAllocatorDefault, 0);
        BOOL isExternal = NO;
        if (loc) {
            if (CFGetTypeID(loc) == CFStringGetTypeID()) {
                isExternal = CFEqual((CFStringRef)loc, CFSTR("External"));
            }
            CFRelease(loc);
        }
        if (isExternal) {
            if (idx == targetIndex) {
                result = gIOAVCreate(kCFAllocatorDefault, service);
                IOObjectRelease(service);
                break;
            }
            idx++;
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iter);
    return result;
}

int32_t RigDDCEnumerateExternalDisplays(RigDDCDisplayInfo *buffer, int32_t maxCount) {
    RigLoadIOAVSymbols();
    if (!buffer || maxCount <= 0) return 0;

    io_iterator_t iter = 0;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter);
    if (kr != KERN_SUCCESS) return 0;

    int32_t found = 0;
    io_service_t service = 0;
    while ((service = IOIteratorNext(iter)) != 0 && found < maxCount) {
        CFTypeRef loc = IORegistryEntryCreateCFProperty(service, CFSTR("Location"), kCFAllocatorDefault, 0);
        BOOL isExternal = NO;
        if (loc) {
            if (CFGetTypeID(loc) == CFStringGetTypeID()) {
                isExternal = CFEqual((CFStringRef)loc, CFSTR("External"));
            }
            CFRelease(loc);
        }
        if (isExternal) {
            RigDDCDisplayInfo *info = &buffer[found];
            memset(info, 0, sizeof(RigDDCDisplayInfo));
            info->index = (uint32_t)found;
            info->supportsDDC = (gIOAVCreate != NULL && gIOAVWrite != NULL);
            snprintf(info->name, sizeof(info->name), "External Display %d", found + 1);
            found++;
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iter);
    return found;
}

bool RigDDCWriteVCP(uint32_t displayIndex, uint8_t vcpCode, uint16_t value) {
    RigLoadIOAVSymbols();
    if (!gIOAVCreate || !gIOAVWrite) return false;

    CFTypeRef avService = RigCopyAVServiceAtIndex(displayIndex);
    if (!avService) return false;

    uint8_t packet[6];
    packet[0] = 0x84; // length = 4 | 0x80
    packet[1] = 0x03; // Set VCP Feature
    packet[2] = vcpCode;
    packet[3] = (uint8_t)((value >> 8) & 0xFF);
    packet[4] = (uint8_t)(value & 0xFF);
    uint8_t checksum = 0x6E ^ 0x51;
    for (int i = 0; i < 5; i++) {
        checksum ^= packet[i];
    }
    packet[5] = checksum;

    bool ok = false;
    for (int attempt = 0; attempt < 2; attempt++) {
        IOReturn ret = gIOAVWrite(avService, 0x37, 0x51, packet, sizeof(packet));
        if (ret == kIOReturnSuccess) {
            ok = true;
            break;
        }
        usleep(12000);
    }
    CFRelease(avService);
    return ok;
}

bool RigDDCReadVCP(uint32_t displayIndex, uint8_t vcpCode, uint16_t *outCurrent, uint16_t *outMax) {
    RigLoadIOAVSymbols();
    if (!gIOAVCreate || !gIOAVWrite || !gIOAVRead) return false;

    CFTypeRef avService = RigCopyAVServiceAtIndex(displayIndex);
    if (!avService) return false;

    uint8_t request[4];
    request[0] = 0x82;
    request[1] = 0x01; // Get VCP Feature
    request[2] = vcpCode;
    request[3] = (uint8_t)(0x6E ^ 0x51 ^ request[0] ^ request[1] ^ request[2]);

    IOReturn wr = gIOAVWrite(avService, 0x37, 0x51, request, sizeof(request));
    if (wr != kIOReturnSuccess) {
        CFRelease(avService);
        return false;
    }

    usleep(40000);

    uint8_t reply[12];
    memset(reply, 0, sizeof(reply));
    IOReturn rd = gIOAVRead(avService, 0x37, 0x00, reply, sizeof(reply));
    CFRelease(avService);
    if (rd != kIOReturnSuccess) return false;

    // Reply: [0x6E, len, 0x02, result, vcp, type, maxHi, maxLo, curHi, curLo, checksum]
    if (reply[2] == 0x02 && reply[3] == 0x00 && reply[4] == vcpCode) {
        if (outMax) *outMax = (uint16_t)((reply[6] << 8) | reply[7]);
        if (outCurrent) *outCurrent = (uint16_t)((reply[8] << 8) | reply[9]);
        return true;
    }
    return false;
}
