#import "PlatformCBridge.h"

#import <Carbon/Carbon.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import <IOKit/hidsystem/event_status_driver.h>
#import <Security/Security.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach/mach.h>
#import <mach/processor_info.h>
#import <sys/sysctl.h>
#import <sys/socket.h>
#import <sys/mount.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <net/route.h>
#import <libproc.h>
#import <string.h>

// MARK: - Carbon Global Hotkeys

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

void RigCarbonUninstallHandler(void) {
    gHotKeyCallback = NULL;
    gHotKeyUserData = NULL;
    if (gHotKeyHandlerRef != NULL) {
        RemoveEventHandler(gHotKeyHandlerRef);
        gHotKeyHandlerRef = NULL;
    }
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

// MARK: - Thread-Safe Media Key Parsing (Pure CoreGraphics TLV, Zero AppKit)

static uint32_t RigReadBE32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

bool RigParseMediaKeyEvent(CGEventRef event, RigMediaKeyInfo *outInfo) {
    if (!event || !outInfo) {
        return false;
    }
    if ((uint32_t)CGEventGetType(event) != 14) { // NX_SYSDEFINED
        return false;
    }

    CFDataRef data = CGEventCreateData(kCFAllocatorDefault, event);
    if (!data) {
        return false;
    }

    const uint8_t *bytes = CFDataGetBytePtr(data);
    CFIndex len = CFDataGetLength(data);
    bool foundSubtype = false;
    uint32_t subtype = 0;
    bool foundData1 = false;
    uint32_t data1 = 0;

    // CGEventCreateData wire format: 4-byte version header followed by big-endian TLV records
    // [wordCount: 2B][flags: 1B][fieldID: 1B][payload: wordCount * 4 bytes]
    CFIndex offset = 4;
    while (offset + 4 <= len) {
        uint16_t wordCount = (uint16_t)(((uint16_t)bytes[offset] << 8) | (uint16_t)bytes[offset + 1]);
        uint8_t fieldID = bytes[offset + 3];
        CFIndex payloadOffset = offset + 4;
        CFIndex payloadBytes = (CFIndex)wordCount * 4;
        if (payloadBytes <= 0 || payloadOffset + payloadBytes > len) {
            break;
        }

        if (fieldID == 0x53 && payloadBytes >= 4) { // subtype
            subtype = RigReadBE32(bytes + payloadOffset);
            foundSubtype = true;
        } else if (fieldID == 0x54 && payloadBytes >= 4) { // compound data1
            data1 = RigReadBE32(bytes + payloadOffset);
            foundData1 = true;
        }
        offset = payloadOffset + payloadBytes;
    }

    CFRelease(data);

    if (!foundSubtype || subtype != 8 || !foundData1) {
        return false;
    }

    int32_t keyCode = (int32_t)((data1 & 0xFFFF0000u) >> 16);
    int32_t keyFlags = (int32_t)(data1 & 0x0000FFFFu);
    int32_t keyState = (keyFlags & 0xFF00) >> 8;
    outInfo->keyCode = keyCode;
    outInfo->isKeyDown = (keyState == 0x0A);
    outInfo->isRepeat = (keyFlags & 0x1) != 0;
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

bool RigSetPointerLinear(bool linear) {
    CFPreferencesSetAppValue(
        CFSTR("com.apple.mouse.linear"),
        linear ? kCFBooleanTrue : kCFBooleanFalse,
        kCFPreferencesAnyApplication
    );
    CFPreferencesAppSynchronize(kCFPreferencesAnyApplication);
    if (linear) {
        return RigSetMouseScaling(-1.0);
    }
    return true;
}

// MARK: - SMC & IOHID Hardware Sensors (Apple Silicon Read-Only)

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    uint16_t release;
} RigSMCKeyDataVers;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} RigSMCKeyDataPLimit;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t dataAttributes;
} RigSMCKeyDataKeyInfo;

typedef struct {
    uint32_t key;
    RigSMCKeyDataVers vers;
    RigSMCKeyDataPLimit pLimitData;
    RigSMCKeyDataKeyInfo keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    uint8_t bytes[32];
} RigSMCKeyData;

static uint32_t RigFourCC(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24)
         | ((uint32_t)(uint8_t)s[1] << 16)
         | ((uint32_t)(uint8_t)s[2] << 8)
         | (uint32_t)(uint8_t)s[3];
}

static bool RigSMCReadDouble(io_connect_t conn, const char *keyStr, double *outVal) {
    if (!conn || !keyStr || !outVal) return false;
    RigSMCKeyData input;
    RigSMCKeyData output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));

    input.key = RigFourCC(keyStr);
    input.data8 = 9; // kSMCGetKeyInfo
    size_t outSize = sizeof(output);
    kern_return_t kr = IOConnectCallStructMethod(conn, 2, &input, sizeof(input), &output, &outSize);
    if (kr != KERN_SUCCESS || output.keyInfo.dataSize == 0) return false;

    uint32_t dataType = output.keyInfo.dataType;
    uint32_t dataSize = output.keyInfo.dataSize;

    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));
    input.key = RigFourCC(keyStr);
    input.keyInfo.dataSize = dataSize;
    input.data8 = 5; // kSMCReadKey
    outSize = sizeof(output);
    kr = IOConnectCallStructMethod(conn, 2, &input, sizeof(input), &output, &outSize);
    if (kr != KERN_SUCCESS) return false;

    if (dataType == RigFourCC("flt ") && dataSize == 4) {
        float f = 0;
        memcpy(&f, output.bytes, 4);
        *outVal = (double)f;
        return isfinite(*outVal);
    }
    if (dataType == RigFourCC("sp78") && dataSize == 2) {
        int16_t raw = (int16_t)((output.bytes[0] << 8) | output.bytes[1]);
        *outVal = (double)raw / 256.0;
        return true;
    }
    if (dataType == RigFourCC("fpe2") && dataSize == 2) {
        uint16_t raw = (uint16_t)((output.bytes[0] << 8) | output.bytes[1]);
        *outVal = (double)raw / 4.0;
        return true;
    }
    if (dataType == RigFourCC("ui16") && dataSize == 2) {
        uint16_t raw = (uint16_t)((output.bytes[0] << 8) | output.bytes[1]);
        *outVal = (double)raw;
        return true;
    }
    if (dataType == RigFourCC("ui8 ") && dataSize == 1) {
        *outVal = (double)output.bytes[0];
        return true;
    }
    return false;
}

static void RigPopulateHardwareSensors(RigRawMetrics *outMetrics) {
    io_service_t smc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (smc) {
        io_connect_t conn = 0;
        if (IOServiceOpen(smc, mach_task_self(), 0, &conn) == KERN_SUCCESS) {
            // Try common Apple Silicon CPU/GPU thermal & power keys
            const char *cpuKeys[] = { "Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tc0c", "TC0P", NULL };
            double cpuSum = 0;
            int cpuCount = 0;
            for (int i = 0; cpuKeys[i] != NULL; i++) {
                double v = 0;
                if (RigSMCReadDouble(conn, cpuKeys[i], &v) && v > 10.0 && v < 125.0) {
                    cpuSum += v;
                    cpuCount++;
                }
            }
            if (cpuCount > 0) {
                outMetrics->cpuTemperatureC = cpuSum / (double)cpuCount;
            }

            const char *gpuKeys[] = { "Tg05", "Tg0D", "Tg0L", "Tg0T", "TG0P", NULL };
            double gpuSum = 0;
            int gpuCount = 0;
            for (int i = 0; gpuKeys[i] != NULL; i++) {
                double v = 0;
                if (RigSMCReadDouble(conn, gpuKeys[i], &v) && v > 10.0 && v < 125.0) {
                    gpuSum += v;
                    gpuCount++;
                }
            }
            if (gpuCount > 0) {
                outMetrics->gpuTemperatureC = gpuSum / (double)gpuCount;
            }

            double pwr = 0;
            if (RigSMCReadDouble(conn, "PSTR", &pwr) && pwr > 0.0 && pwr < 500.0) {
                outMetrics->systemPowerWatts = pwr;
            }

            double fan0 = 0;
            if (RigSMCReadDouble(conn, "F0Ac", &fan0) && fan0 >= 0.0 && fan0 < 15000.0) {
                outMetrics->fanRPM = (int32_t)llround(fan0);
            }

            IOServiceClose(conn);
        }
        IOObjectRelease(smc);
    }

    // GPU utilization via IOAccelerator PerformanceStatistics
    io_iterator_t accelIter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelIter) == KERN_SUCCESS) {
        io_service_t accel = 0;
        while ((accel = IOIteratorNext(accelIter)) != 0) {
            CFTypeRef statsRef = IORegistryEntryCreateCFProperty(accel, CFSTR("PerformanceStatistics"), kCFAllocatorDefault, 0);
            if (statsRef && CFGetTypeID(statsRef) == CFDictionaryGetTypeID()) {
                CFDictionaryRef stats = (CFDictionaryRef)statsRef;
                CFNumberRef util = CFDictionaryGetValue(stats, CFSTR("Device Utilization %"));
                if (!util) util = CFDictionaryGetValue(stats, CFSTR("Renderer Utilization %"));
                if (util) {
                    double pct = 0;
                    if (CFNumberGetValue(util, kCFNumberDoubleType, &pct) && pct >= 0 && pct <= 100) {
                        outMetrics->gpuUsagePercent = pct;
                    }
                }
            }
            if (statsRef) CFRelease(statsRef);
            IOObjectRelease(accel);
            if (outMetrics->gpuUsagePercent > 0) break;
        }
        IOObjectRelease(accelIter);
    }
}

static void RigPopulateDiskIO(RigRawMetrics *outMetrics) {
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) != KERN_SUCCESS) {
        return;
    }
    io_service_t driver = 0;
    while ((driver = IOIteratorNext(iter)) != 0) {
        CFTypeRef statsRef = IORegistryEntryCreateCFProperty(driver, CFSTR("Statistics"), kCFAllocatorDefault, 0);
        if (statsRef && CFGetTypeID(statsRef) == CFDictionaryGetTypeID()) {
            CFDictionaryRef stats = (CFDictionaryRef)statsRef;
            CFNumberRef readNum = CFDictionaryGetValue(stats, CFSTR("Bytes (Read)"));
            CFNumberRef writeNum = CFDictionaryGetValue(stats, CFSTR("Bytes (Write)"));
            int64_t r = 0, w = 0;
            if (readNum && CFNumberGetValue(readNum, kCFNumberSInt64Type, &r) && r > 0) {
                outMetrics->diskReadBytes += (uint64_t)r;
            }
            if (writeNum && CFNumberGetValue(writeNum, kCFNumberSInt64Type, &w) && w > 0) {
                outMetrics->diskWriteBytes += (uint64_t)w;
            }
        }
        if (statsRef) CFRelease(statsRef);
        IOObjectRelease(driver);
    }
    IOObjectRelease(iter);
}

static void RigPopulateNetwork64(RigRawMetrics *outMetrics) {
    int mib[6] = { CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0 };
    size_t len = 0;
    if (sysctl(mib, 6, NULL, &len, NULL, 0) != 0 || len == 0) {
        return;
    }
    uint8_t *buf = (uint8_t *)malloc(len);
    if (!buf) return;

    if (sysctl(mib, 6, buf, &len, NULL, 0) == 0) {
        uint8_t *next = buf;
        uint8_t *lim = buf + len;
        while (next < lim) {
            struct if_msghdr *ifm = (struct if_msghdr *)next;
            if (ifm->ifm_msglen == 0) break;
            if (ifm->ifm_type == RTM_IFINFO2) {
                struct if_msghdr2 *if2m = (struct if_msghdr2 *)ifm;
                struct sockaddr_dl *sdl = (struct sockaddr_dl *)(if2m + 1);
                if (sdl && sdl->sdl_family == AF_LINK && sdl->sdl_nlen > 0 && sdl->sdl_nlen < IFNAMSIZ) {
                    char name[IFNAMSIZ];
                    memcpy(name, sdl->sdl_data, sdl->sdl_nlen);
                    name[sdl->sdl_nlen] = '\0';
                    // Count only primary physical interfaces (en*) to prevent VPN/utun/awdl double-counting
                    if (strncmp(name, "en", 2) == 0 && (if2m->ifm_flags & IFF_UP) && !(if2m->ifm_flags & IFF_LOOPBACK)) {
                        outMetrics->netRxBytes += if2m->ifm_data.ifi_ibytes;
                        outMetrics->netTxBytes += if2m->ifm_data.ifi_obytes;
                    }
                }
            }
            next += ifm->ifm_msglen;
        }
    }
    free(buf);
}

static void RigPopulateBatteryDetails(RigRawMetrics *outMetrics) {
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
                    CFStringRef state = CFDictionaryGetValue(desc, CFSTR(kIOPSPowerSourceStateKey));
                    outMetrics->isPluggedIn = (state && CFEqual(state, CFSTR(kIOPSACPowerValue)));
                    CFNumberRef timeRem = CFDictionaryGetValue(desc, CFSTR(kIOPSTimeToEmptyKey));
                    if (outMetrics->isCharging) {
                        timeRem = CFDictionaryGetValue(desc, CFSTR(kIOPSTimeToFullChargeKey));
                    }
                    int32_t mins = -1;
                    if (timeRem) CFNumberGetValue(timeRem, kCFNumberSInt32Type, &mins);
                    outMetrics->batteryTimeRemainingMinutes = mins;
                    break;
                }
            }
            CFRelease(sources);
        }
        CFRelease(blob);
    }

    // AppleSmartBattery IORegistry telemetry (cycles, health %, watts, temperature)
    io_service_t batt = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (batt) {
        CFMutableDictionaryRef props = NULL;
        if (IORegistryEntryCreateCFProperties(batt, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
            int32_t cycles = 0;
            CFNumberRef cycleRef = CFDictionaryGetValue(props, CFSTR("CycleCount"));
            if (cycleRef && CFNumberGetValue(cycleRef, kCFNumberSInt32Type, &cycles)) {
                outMetrics->batteryCycleCount = cycles;
            }

            int32_t rawMax = 0, designCap = 0;
            CFNumberRef rawMaxRef = CFDictionaryGetValue(props, CFSTR("AppleRawMaxCapacity"));
            if (!rawMaxRef) rawMaxRef = CFDictionaryGetValue(props, CFSTR("NominalChargeCapacity"));
            CFNumberRef designRef = CFDictionaryGetValue(props, CFSTR("DesignCapacity"));
            if (rawMaxRef) CFNumberGetValue(rawMaxRef, kCFNumberSInt32Type, &rawMax);
            if (designRef) CFNumberGetValue(designRef, kCFNumberSInt32Type, &designCap);
            if (rawMax > 0 && designCap > 0) {
                double health = ((double)rawMax / (double)designCap) * 100.0;
                outMetrics->batteryHealthPercent = fmin(100.0, fmax(0.0, health));
            }

            int32_t voltageMv = 0, amperageMa = 0;
            CFNumberRef vRef = CFDictionaryGetValue(props, CFSTR("Voltage"));
            CFNumberRef aRef = CFDictionaryGetValue(props, CFSTR("InstantAmperage"));
            if (!aRef) aRef = CFDictionaryGetValue(props, CFSTR("Amperage"));
            if (vRef) CFNumberGetValue(vRef, kCFNumberSInt32Type, &voltageMv);
            if (aRef) CFNumberGetValue(aRef, kCFNumberSInt32Type, &amperageMa);
            if (voltageMv > 0) {
                outMetrics->batteryWatts = ((double)voltageMv * (double)amperageMa) / 1000000.0;
            }

            int32_t tempCenti = 0;
            CFNumberRef tempRef = CFDictionaryGetValue(props, CFSTR("Temperature"));
            if (tempRef && CFNumberGetValue(tempRef, kCFNumberSInt32Type, &tempCenti) && tempCenti > 0) {
                outMetrics->batteryTemperatureC = (double)tempCenti / 100.0;
            }

            CFRelease(props);
        }
        IOObjectRelease(batt);
    }
}

bool RigReadSystemMetrics(RigRawMetrics *outMetrics) {
    if (!outMetrics) return false;
    memset(outMetrics, 0, sizeof(RigRawMetrics));
    outMetrics->batteryTimeRemainingMinutes = -1;

    // CPU ticks
    host_cpu_load_info_data_t cpuInfo;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, (host_info_t)&cpuInfo, &count) == KERN_SUCCESS) {
        outMetrics->cpuUserTicks = cpuInfo.cpu_ticks[CPU_STATE_USER];
        outMetrics->cpuSystemTicks = cpuInfo.cpu_ticks[CPU_STATE_SYSTEM];
        outMetrics->cpuIdleTicks = cpuInfo.cpu_ticks[CPU_STATE_IDLE];
        outMetrics->cpuNiceTicks = cpuInfo.cpu_ticks[CPU_STATE_NICE];
    }

    // Physical memory & swap
    uint64_t totalMem = 0;
    size_t memLen = sizeof(totalMem);
    if (sysctlbyname("hw.memsize", &totalMem, &memLen, NULL, 0) == 0) {
        outMetrics->memoryTotalBytes = totalMem;
    }

    struct xsw_usage swapInfo;
    size_t swapLen = sizeof(swapInfo);
    if (sysctlbyname("vm.swapusage", &swapInfo, &swapLen, NULL, 0) == 0) {
        outMetrics->swapUsedBytes = swapInfo.xsu_used;
    }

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

    // Root volume disk space
    struct statfs fsStats;
    if (statfs("/", &fsStats) == 0) {
        outMetrics->diskTotalBytes = (uint64_t)fsStats.f_blocks * (uint64_t)fsStats.f_bsize;
        outMetrics->diskFreeBytes = (uint64_t)fsStats.f_bavail * (uint64_t)fsStats.f_bsize;
    }

    RigPopulateDiskIO(outMetrics);
    RigPopulateNetwork64(outMetrics);
    RigPopulateBatteryDetails(outMetrics);
    RigPopulateHardwareSensors(outMetrics);

    return true;
}

int32_t RigReadProcesses(RigProcessSample *buffer, int32_t maxCount) {
    if (!buffer || maxCount <= 0) return 0;
    int numPids = proc_listallpids(NULL, 0);
    if (numPids <= 0) return 0;

    int32_t capacity = numPids + 64;
    pid_t *pids = (pid_t *)calloc((size_t)capacity, sizeof(pid_t));
    if (!pids) return 0;

    int actual = proc_listallpids(pids, capacity * (int)sizeof(pid_t));
    int32_t written = 0;
    for (int i = 0; i < actual && written < maxCount; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct proc_taskinfo taskInfo;
        int ret = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, (int)sizeof(taskInfo));
        if (ret != (int)sizeof(taskInfo)) continue;

        char pname[128];
        memset(pname, 0, sizeof(pname));
        proc_name(pid, pname, sizeof(pname));
        if (pname[0] == '\0') continue;

        RigProcessSample *sample = &buffer[written++];
        sample->pid = pid;
        strlcpy(sample->name, pname, sizeof(sample->name));
        sample->residentBytes = taskInfo.pti_resident_size;
        sample->cpuTimeNs = taskInfo.pti_total_user + taskInfo.pti_total_system;
    }

    free(pids);
    return written;
}

// MARK: - Apple Silicon DDC/CI (IOAVService + EDID/ProductAttributes)

typedef CFTypeRef (*IOAVServiceCreateWithServiceFn)(CFAllocatorRef, io_service_t);
typedef IOReturn (*IOAVServiceWriteI2CFn)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
typedef IOReturn (*IOAVServiceReadI2CFn)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);

static IOAVServiceCreateWithServiceFn gIOAVCreate = NULL;
static IOAVServiceWriteI2CFn gIOAVWrite = NULL;
static IOAVServiceReadI2CFn gIOAVRead = NULL;

/// Rig's virtual displays use these IDs (see RigCreateVirtualDisplay). The index fallback
/// in RigDDCAssignDisplayIDs never hands one of them to a monitor.
static const uint32_t kRigVirtualDisplayVendorID = 0x5678;
static const uint32_t kRigVirtualDisplayProductID = 0x1234;

/// More external proxies than any Mac drives; extra ones are ignored, never leaked.
#define RIG_DDC_MAX_PROXIES 16
#define RIG_DDC_MAX_ONLINE_DISPLAYS 32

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

/// One external DCPAVServiceProxy. The service is retained; release it with
/// RigDDCReleaseProxies.
typedef struct {
    io_service_t service;
    RigDDCDisplayKey key;
    uint32_t handle;
    char name[128];
} RigDDCProxy;

static bool RigDDCCopyUInt32(CFTypeRef value, uint32_t *out) {
    if (!value || !out || CFGetTypeID(value) != CFNumberGetTypeID()) return false;
    int64_t wide = 0;
    if (!CFNumberGetValue((CFNumberRef)value, kCFNumberSInt64Type, &wide)) return false;
    if (wide < 0 || wide > (int64_t)UINT32_MAX) return false;
    *out = (uint32_t)wide;
    return true;
}

static void RigExtractDisplayMetadata(io_service_t avProxyService, RigDDCProxy *proxy) {
    // Walk up the IORegistry parents to find AppleCLCD2 / IOMFB DisplayAttributes / ProductAttributes
    io_registry_entry_t current = avProxyService;
    IOObjectRetain(current);
    for (int depth = 0; depth < 6; depth++) {
        CFTypeRef attrsRef = IORegistryEntryCreateCFProperty(current, CFSTR("DisplayAttributes"), kCFAllocatorDefault, 0);
        if (attrsRef && CFGetTypeID(attrsRef) == CFDictionaryGetTypeID()) {
            CFDictionaryRef attrs = (CFDictionaryRef)attrsRef;
            CFDictionaryRef prod = CFDictionaryGetValue(attrs, CFSTR("ProductAttributes"));
            if (prod && CFGetTypeID(prod) == CFDictionaryGetTypeID()) {
                CFStringRef name = CFDictionaryGetValue(prod, CFSTR("ProductName"));
                if (name && CFGetTypeID(name) == CFStringGetTypeID()) {
                    CFStringGetCString(name, proxy->name, sizeof(proxy->name), kCFStringEncodingUTF8);
                }
                RigDDCCopyUInt32(CFDictionaryGetValue(prod, CFSTR("LegacyManufacturerID")), &proxy->key.vendorID);
                RigDDCCopyUInt32(CFDictionaryGetValue(prod, CFSTR("ProductID")), &proxy->key.productID);
                RigDDCCopyUInt32(CFDictionaryGetValue(prod, CFSTR("SerialNumber")), &proxy->key.serialNumber);
            }
            CFRelease(attrsRef);
            if (proxy->name[0] != '\0') {
                IOObjectRelease(current);
                return;
            }
        } else if (attrsRef) {
            CFRelease(attrsRef);
        }

        io_registry_entry_t parent = 0;
        if (IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) != KERN_SUCCESS || parent == 0) {
            break;
        }
        IOObjectRelease(current);
        current = parent;
    }
    IOObjectRelease(current);
}

static uint32_t RigFNV1a(uint32_t hash, const void *bytes, size_t length) {
    const uint8_t *p = (const uint8_t *)bytes;
    for (size_t i = 0; i < length; i++) {
        hash ^= p[i];
        hash *= 16777619u;
    }
    return hash;
}

uint32_t RigDDCDisplayHandle(RigDDCDisplayKey key, const char *location) {
    uint32_t hash = 2166136261u;
    hash = RigFNV1a(hash, &key.vendorID, sizeof(key.vendorID));
    hash = RigFNV1a(hash, &key.productID, sizeof(key.productID));
    hash = RigFNV1a(hash, &key.serialNumber, sizeof(key.serialNumber));
    if (location) {
        hash = RigFNV1a(hash, location, strlen(location));
    }
    return hash & 0x7FFFFFFFu;
}

static bool RigDDCHasModel(RigDDCDisplayKey key) {
    return key.vendorID != 0 && key.productID != 0;
}

static bool RigDDCSameModel(RigDDCDisplayKey key, const RigDDCOnlineDisplay *display) {
    return display->vendorID == key.vendorID && display->productID == key.productID;
}

/// Serial numbers rule a display out only when both sides know theirs and they differ.
static bool RigDDCSerialCompatible(uint32_t a, uint32_t b) {
    return a == 0 || b == 0 || a == b;
}

void RigDDCAssignDisplayIDs(
    const RigDDCDisplayKey *keys,
    int32_t keyCount,
    const RigDDCOnlineDisplay *displays,
    int32_t displayCount,
    uint32_t *outDisplayIDs
) {
    if (!outDisplayIDs || keyCount <= 0) return;
    for (int32_t i = 0; i < keyCount; i++) outDisplayIDs[i] = 0;
    if (!keys || !displays || displayCount <= 0) return;
    if (displayCount > RIG_DDC_MAX_ONLINE_DISPLAYS) displayCount = RIG_DDC_MAX_ONLINE_DISPLAYS;
    bool claimed[RIG_DDC_MAX_ONLINE_DISPLAYS] = { false };

    // 1. Same model and the same serial number.
    for (int32_t i = 0; i < keyCount; i++) {
        if (!RigDDCHasModel(keys[i]) || keys[i].serialNumber == 0) continue;
        for (int32_t j = 0; j < displayCount; j++) {
            if (!claimed[j] && RigDDCSameModel(keys[i], &displays[j]) && displays[j].serialNumber == keys[i].serialNumber) {
                outDisplayIDs[i] = displays[j].displayID;
                claimed[j] = true;
                break;
            }
        }
    }
    // 2. Same model, serial unknown on one side: the next one not taken, so two identical
    //    monitors get one each instead of both getting the first.
    for (int32_t i = 0; i < keyCount; i++) {
        if (outDisplayIDs[i] != 0 || !RigDDCHasModel(keys[i])) continue;
        for (int32_t j = 0; j < displayCount; j++) {
            if (!claimed[j] && RigDDCSameModel(keys[i], &displays[j]) && RigDDCSerialCompatible(keys[i].serialNumber, displays[j].serialNumber)) {
                outDisplayIDs[i] = displays[j].displayID;
                claimed[j] = true;
                break;
            }
        }
    }
    // 3. A second proxy for a display that is already taken (some docks expose two).
    for (int32_t i = 0; i < keyCount; i++) {
        if (outDisplayIDs[i] != 0 || !RigDDCHasModel(keys[i])) continue;
        for (int32_t j = 0; j < displayCount; j++) {
            if (claimed[j] && RigDDCSameModel(keys[i], &displays[j]) && RigDDCSerialCompatible(keys[i].serialNumber, displays[j].serialNumber)) {
                outDisplayIDs[i] = displays[j].displayID;
                break;
            }
        }
    }
    // 4. Nothing matched: the next external display not taken. Never one of Rig's virtual
    //    displays, and never a monitor of the same model with another serial number.
    for (int32_t i = 0; i < keyCount; i++) {
        if (outDisplayIDs[i] != 0) continue;
        for (int32_t j = 0; j < displayCount; j++) {
            bool isRigVirtual = displays[j].vendorID == kRigVirtualDisplayVendorID && displays[j].productID == kRigVirtualDisplayProductID;
            bool isOtherUnit = RigDDCHasModel(keys[i]) && RigDDCSameModel(keys[i], &displays[j])
                && !RigDDCSerialCompatible(keys[i].serialNumber, displays[j].serialNumber);
            if (!claimed[j] && !isRigVirtual && !isOtherUnit) {
                outDisplayIDs[i] = displays[j].displayID;
                claimed[j] = true;
                break;
            }
        }
    }
}

uint16_t RigDDCScaledValue(int64_t percent, int64_t maxValue) {
    if (percent < 0) percent = 0;
    if (percent > 100) percent = 100;
    if (maxValue < 1) maxValue = 1;
    if (maxValue > UINT16_MAX) maxValue = UINT16_MAX;
    // Rounds half up; the result is at most maxValue, so it always fits.
    return (uint16_t)((percent * maxValue + 50) / 100);
}

int32_t RigDDCPercent(uint16_t current, uint16_t maxValue) {
    if (maxValue == 0) return 0;
    uint32_t value = current > maxValue ? maxValue : current;
    return (int32_t)(((uint64_t)value * 100u) / maxValue);
}

static void RigDDCReleaseProxies(RigDDCProxy *proxies, int32_t count) {
    for (int32_t i = 0; i < count; i++) {
        if (proxies[i].service) {
            IOObjectRelease(proxies[i].service);
            proxies[i].service = 0;
        }
    }
}

/// Collects the external proxies and gives each a handle from its model, serial number and
/// IORegistry path (the port it hangs off). A handle stays the same across calls and worker
/// restarts while the same monitor sits on the same port, and never resolves to a different
/// monitor after a hot-plug (D11).
static int32_t RigDDCCollectProxies(RigDDCProxy *out, int32_t maxCount) {
    RigLoadIOAVSymbols();
    if (!out || maxCount <= 0) return 0;

    io_iterator_t iter = 0;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter);
    if (kr != KERN_SUCCESS) return 0;

    int32_t found = 0;
    io_service_t service = 0;
    // Test the count before taking the next entry, so no entry is left unreleased.
    while (found < maxCount && (service = IOIteratorNext(iter)) != 0) {
        CFTypeRef loc = IORegistryEntryCreateCFProperty(service, CFSTR("Location"), kCFAllocatorDefault, 0);
        BOOL isExternal = NO;
        if (loc) {
            if (CFGetTypeID(loc) == CFStringGetTypeID()) {
                isExternal = CFEqual((CFStringRef)loc, CFSTR("External"));
            }
            CFRelease(loc);
        }
        if (!isExternal) {
            IOObjectRelease(service);
            continue;
        }

        RigDDCProxy *proxy = &out[found];
        memset(proxy, 0, sizeof(*proxy));
        proxy->service = service;
        RigExtractDisplayMetadata(service, proxy);

        io_string_t path;
        char location[sizeof(io_string_t)];
        if (IORegistryEntryGetPath(service, kIOServicePlane, path) == KERN_SUCCESS) {
            strlcpy(location, path, sizeof(location));
        } else {
            snprintf(location, sizeof(location), "external#%d", found);
        }
        uint32_t handle = RigDDCDisplayHandle(proxy->key, location);
        // Unique within one enumeration. The registry order is the same for every caller,
        // so a collision resolves the same way each time.
        bool clash = true;
        while (clash) {
            clash = false;
            for (int32_t i = 0; i < found; i++) {
                if (out[i].handle == handle) {
                    handle = (handle + 1) & 0x7FFFFFFFu;
                    clash = true;
                    break;
                }
            }
        }
        proxy->handle = handle;
        found++;
    }
    IOObjectRelease(iter);
    return found;
}

static int32_t RigDDCCopyOnlineExternalDisplays(RigDDCOnlineDisplay *out, int32_t maxCount) {
    CGDirectDisplayID online[RIG_DDC_MAX_ONLINE_DISPLAYS];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(RIG_DDC_MAX_ONLINE_DISPLAYS, online, &count) != kCGErrorSuccess) {
        return 0;
    }
    int32_t written = 0;
    for (uint32_t i = 0; i < count && written < maxCount; i++) {
        CGDirectDisplayID did = online[i];
        if (CGDisplayIsBuiltin(did)) continue;
        out[written].displayID = did;
        out[written].vendorID = CGDisplayVendorNumber(did);
        out[written].productID = CGDisplayModelNumber(did);
        out[written].serialNumber = CGDisplaySerialNumber(did);
        written++;
    }
    return written;
}

/// The IOAVService of the proxy with this handle, or NULL when that monitor is gone.
static CFTypeRef RigCopyAVServiceForHandle(uint32_t handle) {
    RigDDCProxy proxies[RIG_DDC_MAX_PROXIES];
    int32_t count = RigDDCCollectProxies(proxies, RIG_DDC_MAX_PROXIES);
    CFTypeRef result = NULL;
    if (gIOAVCreate) {
        for (int32_t i = 0; i < count; i++) {
            if (proxies[i].handle == handle) {
                result = gIOAVCreate(kCFAllocatorDefault, proxies[i].service);
                break;
            }
        }
    }
    RigDDCReleaseProxies(proxies, count);
    return result;
}

int32_t RigDDCEnumerateExternalDisplays(RigDDCDisplayInfo *buffer, int32_t maxCount) {
    if (!buffer || maxCount <= 0) return 0;

    RigDDCProxy proxies[RIG_DDC_MAX_PROXIES];
    int32_t count = RigDDCCollectProxies(proxies, RIG_DDC_MAX_PROXIES);

    RigDDCDisplayKey keys[RIG_DDC_MAX_PROXIES];
    for (int32_t i = 0; i < count; i++) {
        keys[i] = proxies[i].key;
    }
    RigDDCOnlineDisplay online[RIG_DDC_MAX_ONLINE_DISPLAYS];
    int32_t onlineCount = RigDDCCopyOnlineExternalDisplays(online, RIG_DDC_MAX_ONLINE_DISPLAYS);
    uint32_t displayIDs[RIG_DDC_MAX_PROXIES] = { 0 };
    RigDDCAssignDisplayIDs(keys, count, online, onlineCount, displayIDs);

    bool canWrite = gIOAVCreate != NULL && gIOAVWrite != NULL;
    int32_t written = 0;
    for (int32_t i = 0; i < count && written < maxCount; i++) {
        RigDDCDisplayInfo *info = &buffer[written];
        memset(info, 0, sizeof(RigDDCDisplayInfo));
        info->index = proxies[i].handle;
        info->cgDisplayID = displayIDs[i];
        info->vendorID = proxies[i].key.vendorID;
        info->productID = proxies[i].key.productID;
        info->serialNumber = proxies[i].key.serialNumber;
        info->supportsDDC = canWrite;
        strlcpy(info->name, proxies[i].name, sizeof(info->name));
        if (info->name[0] == '\0') {
            snprintf(info->name, sizeof(info->name), "External Display %d", written + 1);
        }
        written++;
    }
    RigDDCReleaseProxies(proxies, count);
    return written;
}

bool RigDDCWriteVCP(uint32_t displayHandle, uint8_t vcpCode, uint16_t value) {
    RigLoadIOAVSymbols();
    if (!gIOAVCreate || !gIOAVWrite) return false;

    CFTypeRef avService = RigCopyAVServiceForHandle(displayHandle);
    if (!avService) return false;

    uint8_t packet[6];
    packet[0] = 0x84;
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
    for (int attempt = 0; attempt < 3; attempt++) {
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

bool RigDDCReadVCP(uint32_t displayHandle, uint8_t vcpCode, uint16_t *outCurrent, uint16_t *outMax) {
    RigLoadIOAVSymbols();
    if (!gIOAVCreate || !gIOAVWrite || !gIOAVRead) return false;

    CFTypeRef avService = RigCopyAVServiceForHandle(displayHandle);
    if (!avService) return false;

    uint8_t request[4];
    request[0] = 0x82;
    request[1] = 0x01; // Get VCP Feature
    request[2] = vcpCode;
    request[3] = (uint8_t)(0x6E ^ 0x51 ^ request[0] ^ request[1] ^ request[2]);

    bool ok = false;
    for (int attempt = 0; attempt < 3; attempt++) {
        IOReturn wr = gIOAVWrite(avService, 0x37, 0x51, request, sizeof(request));
        if (wr != kIOReturnSuccess) {
            usleep(15000);
            continue;
        }

        usleep(45000);

        uint8_t reply[12];
        memset(reply, 0, sizeof(reply));
        IOReturn rd = gIOAVRead(avService, 0x37, 0x00, reply, sizeof(reply));
        if (rd != kIOReturnSuccess) {
            usleep(15000);
            continue;
        }

        // Reply: [0x6E, 0x88, 0x02, result, vcp, type, maxHi, maxLo, curHi, curLo, checksum]
        uint8_t expectedChecksum = 0x50;
        for (int i = 0; i < 10; i++) {
            expectedChecksum ^= reply[i];
        }
        if (reply[2] == 0x02 && reply[3] == 0x00 && reply[4] == vcpCode && reply[10] == expectedChecksum) {
            if (outMax) *outMax = (uint16_t)((reply[6] << 8) | reply[7]);
            if (outCurrent) *outCurrent = (uint16_t)((reply[8] << 8) | reply[9]);
            ok = true;
            break;
        }
        usleep(20000);
    }

    CFRelease(avService);
    return ok;
}

// MARK: - Apple DisplayServices (Studio Display / Pro Display XDR / Built-in)

typedef int (*DisplayServicesGetBrightnessFn)(CGDirectDisplayID, float *);
typedef int (*DisplayServicesSetBrightnessFn)(CGDirectDisplayID, float);

static DisplayServicesGetBrightnessFn gDSGetBrightness = NULL;
static DisplayServicesSetBrightnessFn gDSSetBrightness = NULL;

static void RigLoadDisplayServices(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY);
        if (handle) {
            gDSGetBrightness = (DisplayServicesGetBrightnessFn)dlsym(handle, "DisplayServicesGetBrightness");
            gDSSetBrightness = (DisplayServicesSetBrightnessFn)dlsym(handle, "DisplayServicesSetBrightness");
        }
    });
}

bool RigAppleDisplayGetBrightness(uint32_t displayID, float *outBrightness) {
    RigLoadDisplayServices();
    if (!gDSGetBrightness || !outBrightness) return false;
    return gDSGetBrightness((CGDirectDisplayID)displayID, outBrightness) == 0;
}

bool RigAppleDisplaySetBrightness(uint32_t displayID, float brightness) {
    RigLoadDisplayServices();
    if (!gDSSetBrightness) return false;
    float clamped = fminf(1.0f, fmaxf(0.0f, brightness));
    return gDSSetBrightness((CGDirectDisplayID)displayID, clamped) == 0;
}

// MARK: - Accessibility trust for all apps (macOS 27.3 option keys via runtime lookup)

static CFStringRef RigAXTargetKey = NULL;
static CFStringRef RigAXAllApplications = NULL;

// False before macOS 27.3, where trust always covers every app.
static bool RigAXLoadTargetKeys(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFStringRef *key = (CFStringRef *)dlsym(RTLD_DEFAULT, "kAXTrustedCheckOptionTargetBundleIdentifier");
        CFStringRef *all = (CFStringRef *)dlsym(RTLD_DEFAULT, "kAXTrustedCheckTargetAllApplications");
        if (key && all && *key && *all) {
            RigAXTargetKey = *key;
            RigAXAllApplications = *all;
        }
    });
    return RigAXTargetKey != NULL;
}

static bool RigAXCheckTarget(id _Nullable target, bool prompt) {
    NSMutableDictionary *options = [NSMutableDictionary dictionary];
    if (prompt) {
        options[(__bridge NSString *)kAXTrustedCheckOptionPrompt] = @YES;
    }
    if (target && RigAXLoadTargetKeys()) {
        options[(__bridge NSString *)RigAXTargetKey] = target;
    }
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
}

bool RigAXIsTrustedForAllApplications(void) {
    if (!RigAXLoadTargetKeys()) {
        return AXIsProcessTrusted();
    }
    return RigAXCheckTarget((__bridge id)RigAXAllApplications, false);
}

bool RigAXIsTrustedForApplication(NSString *bundleIdentifier) {
    if (!RigAXLoadTargetKeys()) {
        return AXIsProcessTrusted();
    }
    if (bundleIdentifier.length == 0) {
        return RigAXIsTrustedForAllApplications();
    }
    return RigAXCheckTarget(bundleIdentifier, false);
}

void RigAXPromptForAllApplications(void) {
    id target = RigAXLoadTargetKeys() ? (__bridge id)RigAXAllApplications : nil;
    (void)RigAXCheckTarget(target, true);
}

// MARK: - Menu Bar Visibility (MenuBarClientCore runtime bridge)

// macOS 27 draws every status item in MenuBarAgent, and the status-item length trick no
// longer hides anything there. The assessment-mode assertion in MenuBarClientCore keeps
// only the allowed apps and system items in the menu bar. Everything is looked up at
// runtime so a release that drops it reports "unavailable" instead of failing to launch.

static NSString *const kRigMenuBarClientCorePath =
    @"/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore";

static NSError *RigMenuBarVisibilityError(NSString *reason) {
    return [NSError errorWithDomain:@"ai.minocorp.rig.menubar-visibility"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: reason}];
}

bool RigMenuBarVisibilityIsAvailable(void) {
    static dispatch_once_t once;
    static bool available = false;
    dispatch_once(&once, ^{
        if (!dlopen(kRigMenuBarClientCorePath.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL)) {
            return;
        }
        Class configurationClass = NSClassFromString(@"MBAssessmentModeConfiguration");
        Class assertionClass = NSClassFromString(@"MBAssessmentModeAssertion");
        available = configurationClass && assertionClass
            && [configurationClass instancesRespondToSelector:NSSelectorFromString(@"initWithAllowedSystemItems:allowedBundleIdentifiers:")]
            && [assertionClass instancesRespondToSelector:NSSelectorFromString(@"activateWithConfiguration:completionHandler:")]
            && [assertionClass instancesRespondToSelector:NSSelectorFromString(@"invalidate")];
    });
    return available;
}

void RigMenuBarVisibilityActivate(
    NSArray<NSNumber *> *allowedSystemItems,
    NSArray<NSString *> *allowedBundleIdentifiers,
    void (^completion)(id _Nullable assertion, NSError * _Nullable error)
) {
    void (^finish)(id, NSError *) = ^(id assertion, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(assertion, error);
        });
    };
    if (!RigMenuBarVisibilityIsAvailable()) {
        finish(nil, RigMenuBarVisibilityError(@"MenuBarClientCore is not available on this macOS"));
        return;
    }
    @try {
        SEL initSel = NSSelectorFromString(@"initWithAllowedSystemItems:allowedBundleIdentifiers:");
        SEL activateSel = NSSelectorFromString(@"activateWithConfiguration:completionHandler:");
        // The framework indexes into both lists, so they must be NSArrays.
        id configuration = ((id (*)(id, SEL, NSArray *, NSArray *))objc_msgSend)(
            [NSClassFromString(@"MBAssessmentModeConfiguration") alloc], initSel,
            [allowedSystemItems copy], [allowedBundleIdentifiers copy]
        );
        id assertion = [[NSClassFromString(@"MBAssessmentModeAssertion") alloc] init];
        if (!configuration || !assertion) {
            finish(nil, RigMenuBarVisibilityError(@"Could not create the menu bar visibility assertion"));
            return;
        }
        ((void (*)(id, SEL, id, void (^)(NSError *)))objc_msgSend)(
            assertion, activateSel, configuration, ^(NSError *error) {
                finish(error ? nil : assertion, error);
            }
        );
    } @catch (NSException *exception) {
        finish(nil, RigMenuBarVisibilityError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]));
    }
}

void RigMenuBarVisibilityInvalidate(id assertion) {
    if (!assertion) return;
    SEL invalidateSel = NSSelectorFromString(@"invalidate");
    @try {
        if ([assertion respondsToSelector:invalidateSel]) {
            ((void (*)(id, SEL))objc_msgSend)(assertion, invalidateSel);
        }
    } @catch (NSException *exception) {
        NSLog(@"Rig: menu bar visibility invalidate raised %@: %@", exception.name, exception.reason);
    }
}

// MARK: - Virtual Display (CGVirtualDisplay runtime bridge)

#import <os/log.h>

id RigCreateVirtualDisplay(
    const char *name,
    uint32_t width,
    uint32_t height,
    uint32_t ppi,
    bool hiDPI,
    uint32_t serialNumber,
    uint32_t *outDisplayID
) {
    if (outDisplayID) *outDisplayID = 0;

    Class descClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    if (!descClass || !displayClass || !settingsClass || !modeClass) {
        return nil;
    }
    SEL initDescSel = NSSelectorFromString(@"initWithDescriptor:");
    SEL modeInitSel = NSSelectorFromString(@"initWithWidth:height:refreshRate:");
    SEL applySel = NSSelectorFromString(@"applySettings:");
    if (![displayClass instancesRespondToSelector:initDescSel]
        || ![modeClass instancesRespondToSelector:modeInitSel]
        || ![displayClass instancesRespondToSelector:applySel]) {
        return nil;
    }

    // Declared outside @try so that ARC releases them normally after a caught exception:
    // a display that failed must not stay alive (D7).
    id desc = nil;
    id display = nil;
    id mode = nil;
    id settings = nil;
    uint32_t displayID = 0;
    @try {
        desc = [[descClass alloc] init];
        if (!desc) return nil;

        NSString *nsName = name ? [NSString stringWithUTF8String:name] : nil;
        [desc setValue:(nsName ?: @"Rig Virtual Display") forKey:@"name"];
        [desc setValue:@(width * (hiDPI ? 2 : 1)) forKey:@"maxPixelsWide"];
        [desc setValue:@(height * (hiDPI ? 2 : 1)) forKey:@"maxPixelsHigh"];

        double mmPerInch = 25.4;
        double physW = (double)width / (double)MAX(ppi, 72u) * mmPerInch;
        double physH = (double)height / (double)MAX(ppi, 72u) * mmPerInch;
        [desc setValue:[NSValue valueWithSize:NSMakeSize(physW, physH)] forKey:@"sizeInMillimeters"];
        [desc setValue:@(kRigVirtualDisplayProductID) forKey:@"productID"];
        [desc setValue:@(kRigVirtualDisplayVendorID) forKey:@"vendorID"];
        // A serial number per display, so macOS keeps their arrangements apart.
        [desc setValue:@(serialNumber == 0 ? 1u : serialNumber) forKey:@"serialNum"];
        [desc setValue:dispatch_get_main_queue() forKey:@"queue"];

        display = ((id (*)(id, SEL, id))objc_msgSend)([displayClass alloc], initDescSel, desc);
        if (!display) return nil;

        mode = ((id (*)(id, SEL, NSUInteger, NSUInteger, double))objc_msgSend)(
            [modeClass alloc], modeInitSel, (NSUInteger)width, (NSUInteger)height, 60.0
        );
        settings = [[settingsClass alloc] init];
        if (!mode || !settings) {
            display = nil;
            return nil;
        }
        [settings setValue:@(hiDPI ? 1 : 0) forKey:@"hiDPI"];
        [settings setValue:@[mode] forKey:@"modes"];

        BOOL applied = ((BOOL (*)(id, SEL, id))objc_msgSend)(display, applySel, settings);
        if (!applied) {
            os_log_error(OS_LOG_DEFAULT, "Rig: CGVirtualDisplay applySettings failed");
            display = nil;
            return nil;
        }

        id did = [display valueForKey:@"displayID"];
        displayID = [did isKindOfClass:[NSNumber class]] ? [(NSNumber *)did unsignedIntValue] : 0;
    } @catch (NSException *exception) {
        os_log_error(OS_LOG_DEFAULT, "Rig: CGVirtualDisplay raised %{public}@: %{public}@", exception.name, exception.reason);
        display = nil;
        return nil;
    }

    if (displayID == 0) {
        display = nil;
        return nil;
    }
    if (outDisplayID) *outDisplayID = displayID;
    return display;
}
