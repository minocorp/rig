#ifndef PLATFORM_C_BRIDGE_H
#define PLATFORM_C_BRIDGE_H

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ApplicationServices/ApplicationServices.h>

NS_ASSUME_NONNULL_BEGIN

// MARK: - Carbon Global Hotkeys

typedef void (*RigCarbonHotKeyCallback)(uint32_t hotkeyID, void * _Nullable userData);

bool RigCarbonInstallHandler(RigCarbonHotKeyCallback callback, void * _Nullable userData);
void RigCarbonUninstallHandler(void);
void * _Nullable RigCarbonRegisterHotKey(uint32_t hotkeyID, uint32_t keyCode, uint32_t carbonModifiers);
void RigCarbonUnregisterHotKey(void * _Nullable hotKeyRef);

// MARK: - Accessibility Helpers

bool RigAXGetWindowID(AXUIElementRef element, CGWindowID *outWindowID);

// MARK: - Thread-Safe Media Key Parsing (Zero AppKit)

typedef struct {
    int32_t keyCode;
    bool isKeyDown;
    bool isRepeat;
} RigMediaKeyInfo;

bool RigParseMediaKeyEvent(CGEventRef event, RigMediaKeyInfo *outInfo);

// MARK: - Keyboard Layout Translation

bool RigTranslateKeyCode(uint32_t keyCode, char *buffer, int32_t bufferLen);

// MARK: - Mouse Acceleration (IOHID)

bool RigGetMouseScaling(double *outScaling);
bool RigSetMouseScaling(double scaling);
bool RigSetPointerLinear(bool linear);

// MARK: - System Metrics & Hardware Telemetry (Zero-TCC Mach / IOKit / BSD)

typedef struct {
    uint64_t cpuUserTicks;
    uint64_t cpuSystemTicks;
    uint64_t cpuIdleTicks;
    uint64_t cpuNiceTicks;
    uint64_t memoryUsedBytes;
    uint64_t memoryTotalBytes;
    uint64_t swapUsedBytes;
    uint64_t diskFreeBytes;
    uint64_t diskTotalBytes;
    uint64_t diskReadBytes;
    uint64_t diskWriteBytes;
    uint64_t netRxBytes;
    uint64_t netTxBytes;
    int32_t batteryPercent;
    bool hasBattery;
    bool isCharging;
    bool isPluggedIn;
    int32_t batteryCycleCount;
    double batteryHealthPercent;
    double batteryWatts;
    double batteryTemperatureC;
    int32_t batteryTimeRemainingMinutes;
    double cpuTemperatureC;
    double gpuTemperatureC;
    double systemPowerWatts;
    int32_t fanRPM;
    double gpuUsagePercent;
} RigRawMetrics;

typedef struct {
    int32_t pid;
    char name[128];
    uint64_t residentBytes;
    uint64_t cpuTimeNs;
} RigProcessSample;

bool RigReadSystemMetrics(RigRawMetrics *outMetrics);
int32_t RigReadProcesses(RigProcessSample *buffer, int32_t maxCount);

// MARK: - Apple Silicon DDC/CI & Display Services

typedef struct {
    uint32_t index;
    uint32_t cgDisplayID;
    uint32_t vendorID;
    uint32_t productID;
    bool supportsDDC;
    char name[128];
} RigDDCDisplayInfo;

int32_t RigDDCEnumerateExternalDisplays(RigDDCDisplayInfo *buffer, int32_t maxCount);
bool RigDDCWriteVCP(uint32_t displayIndex, uint8_t vcpCode, uint16_t value);
bool RigDDCReadVCP(uint32_t displayIndex, uint8_t vcpCode, uint16_t *outCurrent, uint16_t *outMax);

bool RigAppleDisplayGetBrightness(uint32_t displayID, float *outBrightness);
bool RigAppleDisplaySetBrightness(uint32_t displayID, float brightness);

// MARK: - Virtual Display (CoreGraphics SPI via runtime lookup)

id _Nullable RigCreateVirtualDisplay(
    const char *name,
    uint32_t width,
    uint32_t height,
    uint32_t ppi,
    bool hiDPI,
    uint32_t *outDisplayID
);

/// Whether this process may use Accessibility with every app. From macOS 27.3 the user
/// can allow some apps only, and AXIsProcessTrusted is true then too; this asks about
/// all apps. The 27.3 option keys are looked up at runtime so older SDKs still build.
bool RigAXIsTrustedForAllApplications(void);

/// Whether this process may use Accessibility with the app that has this bundle
/// identifier. Before macOS 27.3 this is AXIsProcessTrusted. An empty identifier asks
/// about all apps.
bool RigAXIsTrustedForApplication(NSString *bundleIdentifier);

/// Shows the system prompt for Accessibility. From macOS 27.3 it asks the user to let
/// this process control all apps instead of one.
void RigAXPromptForAllApplications(void);

// MARK: - Menu Bar Visibility (macOS 27+, MenuBarClientCore SPI via runtime lookup)

/// True when the private MenuBarClientCore assessment-mode classes and selectors exist.
/// macOS 26 does not have the framework; a later release may remove or change it.
bool RigMenuBarVisibilityIsAvailable(void);

/// Limits the menu bar to the listed system items and apps until the assertion is
/// invalidated or this process exits. Both lists must be arrays. The completion runs
/// on the main queue with the assertion, or nil and an error.
void RigMenuBarVisibilityActivate(
    NSArray<NSNumber *> *allowedSystemItems,
    NSArray<NSString *> *allowedBundleIdentifiers,
    void (^completion)(id _Nullable assertion, NSError * _Nullable error)
);

void RigMenuBarVisibilityInvalidate(id _Nullable assertion);

// MARK: - XPC Audit Token Code Signing Verification

bool RigVerifyXPCConnection(NSXPCConnection *connection, const char *expectedTeamID, const char *expectedBundleID);

NS_ASSUME_NONNULL_END

#endif
