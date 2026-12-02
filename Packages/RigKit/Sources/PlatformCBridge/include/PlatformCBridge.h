#ifndef PLATFORM_C_BRIDGE_H
#define PLATFORM_C_BRIDGE_H

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ApplicationServices/ApplicationServices.h>

NS_ASSUME_NONNULL_BEGIN

// MARK: - Carbon Global Hotkeys

typedef void (*RigCarbonHotKeyCallback)(uint32_t hotkeyID, void * _Nullable userData);

bool RigCarbonInstallHandler(RigCarbonHotKeyCallback callback, void * _Nullable userData);
void * _Nullable RigCarbonRegisterHotKey(uint32_t hotkeyID, uint32_t keyCode, uint32_t carbonModifiers);
void RigCarbonUnregisterHotKey(void * _Nullable hotKeyRef);

// MARK: - Accessibility Helpers

bool RigAXGetWindowID(AXUIElementRef element, CGWindowID *outWindowID);

// MARK: - Media Key Parsing (NX_SYSDEFINED)

typedef struct {
    int32_t keyCode;
    bool isKeyDown;
    bool isRepeat;
} RigMediaKeyInfo;

bool RigParseMediaKeyEvent(CGEventRef event, RigMediaKeyInfo *outInfo);

// MARK: - Appearance (Zero-TCC SkyLight dlsym + fallback)

bool RigIsDarkMode(void);
bool RigSetDarkMode(bool dark);

// MARK: - Mouse Acceleration (IOHID)

bool RigGetMouseScaling(double *outScaling);
bool RigSetMouseScaling(double scaling);

// MARK: - System Metrics (Zero-TCC Mach / IOKit / BSD)

typedef struct {
    uint64_t cpuUserTicks;
    uint64_t cpuSystemTicks;
    uint64_t cpuIdleTicks;
    uint64_t cpuNiceTicks;
    uint64_t memoryUsedBytes;
    uint64_t memoryTotalBytes;
    uint64_t diskFreeBytes;
    uint64_t diskTotalBytes;
    uint64_t netRxBytes;
    uint64_t netTxBytes;
    int32_t batteryPercent;
    bool hasBattery;
    bool isCharging;
} RigRawMetrics;

bool RigReadSystemMetrics(RigRawMetrics *outMetrics);

// MARK: - External Display DDC/CI (Apple Silicon IOAVService dlsym)

typedef struct {
    uint32_t index;
    uint32_t vendorID;
    uint32_t productID;
    bool supportsDDC;
    char name[128];
} RigDDCDisplayInfo;

int32_t RigDDCEnumerateExternalDisplays(RigDDCDisplayInfo *buffer, int32_t maxCount);
bool RigDDCWriteVCP(uint32_t displayIndex, uint8_t vcpCode, uint16_t value);
bool RigDDCReadVCP(uint32_t displayIndex, uint8_t vcpCode, uint16_t *outCurrent, uint16_t *outMax);

NS_ASSUME_NONNULL_END

#endif
