import CoreGraphics
import CoreKit
import Foundation
import PlatformCBridge
import RigIPC
import Testing
@testable import DisplayControl

// MARK: - External display list (D4, D11)

struct ExternalDisplayPlanTests {
    private func monitor(
        _ handle: UInt32,
        cg: CGDirectDisplayID,
        name: String = "Monitor",
        ddc: Bool = true,
        brightness: Int = 40
    ) -> ExternalDisplayDescriptor {
        ExternalDisplayDescriptor(index: handle, cgDisplayID: cg, name: name, supportsDDC: ddc, brightness: brightness)
    }

    private func context(
        external: [CGDirectDisplayID],
        online: Set<CGDirectDisplayID>? = nil,
        apple: Set<CGDirectDisplayID> = [],
        names: [CGDirectDisplayID: String] = [:]
    ) -> ExternalDisplayPlan.Context {
        ExternalDisplayPlan.Context(
            externalIDs: external,
            onlineIDs: online ?? Set(external).union(apple),
            appleIDs: apple,
            screenNames: names
        )
    }

    @Test func failedRefreshKeepsTheLastKnownMonitors() {
        let previous = [monitor(11, cg: 2), monitor(12, cg: 3)]
        let outcome = ExternalDisplayPlan.plan(previous: previous, fetched: nil, context: context(external: [2, 3]))
        #expect(outcome.displays == previous)
        #expect(outcome.needsRetry)
    }

    @Test func failedRefreshDropsMonitorsThatWentOffline() {
        let previous = [monitor(11, cg: 2), monitor(12, cg: 3)]
        let outcome = ExternalDisplayPlan.plan(previous: previous, fetched: nil, context: context(external: [2]))
        #expect(outcome.displays.map(\.index) == [11])
    }

    @Test func firstFailedRefreshFallsBackToSoftwareDimming() {
        let outcome = ExternalDisplayPlan.plan(previous: [], fetched: nil, context: context(external: [5], names: [5: "LG"]))
        #expect(outcome.displays.count == 1)
        #expect(outcome.displays[0].supportsDDC == false)
        #expect(outcome.displays[0].cgDisplayID == 5)
        #expect(outcome.displays[0].name == "LG")
        #expect(outcome.displays[0].index & ExternalDisplayPlan.fallbackIndexBit != 0)
        #expect(outcome.needsRetry)
    }

    @Test func proxyMissingAfterWakeKeepsItsEntry() {
        let previous = [monitor(11, cg: 2), monitor(12, cg: 3, brightness: 70)]
        let fetched = [monitor(11, cg: 2, brightness: 55)]
        let outcome = ExternalDisplayPlan.plan(previous: previous, fetched: fetched, context: context(external: [2, 3]))
        #expect(outcome.displays == [monitor(11, cg: 2, brightness: 55), monitor(12, cg: 3, brightness: 70)])
        #expect(outcome.needsRetry)
    }

    @Test func completeRefreshReplacesTheListAndNeedsNoRetry() {
        let previous = [monitor(11, cg: 2, brightness: 10)]
        let fetched = [monitor(11, cg: 2, brightness: 90)]
        let outcome = ExternalDisplayPlan.plan(previous: previous, fetched: fetched, context: context(external: [2]))
        #expect(outcome.displays == fetched)
        #expect(!outcome.needsRetry)
    }

    @Test func emptyListUsesSoftwareDimmingAndRetries() {
        let outcome = ExternalDisplayPlan.plan(previous: [], fetched: [], context: context(external: [4]))
        #expect(outcome.displays.map(\.supportsDDC) == [false])
        #expect(outcome.needsRetry)
    }

    @Test func noExternalDisplaysNeedsNoRetry() {
        let outcome = ExternalDisplayPlan.plan(previous: [], fetched: [], context: context(external: []))
        #expect(outcome.displays.isEmpty)
        #expect(!outcome.needsRetry)
    }

    @Test func unmatchedMonitorGetsAFreeDisplayNotOneInUse() {
        let fetched = [monitor(11, cg: 0), monitor(12, cg: 7)]
        let merged = ExternalDisplayPlan.merge(fetched, context: context(external: [7, 9]))
        #expect(merged.map(\.cgDisplayID) == [9, 7])
    }

    @Test func appleDisplayWithoutDDCIsDropped() {
        let fetched = [monitor(11, cg: 1, ddc: false), monitor(12, cg: 2)]
        let merged = ExternalDisplayPlan.merge(fetched, context: context(external: [2], apple: [1]))
        #expect(merged.map(\.index) == [12])
    }

    @Test func genericNameIsReplacedByTheScreenName() {
        let fetched = [monitor(11, cg: 2, name: "External Display 1")]
        let merged = ExternalDisplayPlan.merge(fetched, context: context(external: [2], names: [2: "DELL U2720Q"]))
        #expect(merged[0].name == "DELL U2720Q")
    }

    @Test func carriedEntryNeverDuplicatesAHandle() {
        // The worker matched handle 11 to another display this time.
        let previous = [monitor(11, cg: 3)]
        let fetched = [monitor(11, cg: 2)]
        let outcome = ExternalDisplayPlan.plan(previous: previous, fetched: fetched, context: context(external: [2, 3]))
        #expect(outcome.displays.map(\.index) == [11])
    }

    @Test func fallbackIndexesAndWorkerHandlesNeverCollide() {
        let handle = RigDDCDisplayHandle(RigDDCDisplayKey(vendorID: 0x10AC, productID: 0xA0C4, serialNumber: 0x4C4C), "IOService:/dispext0")
        #expect(handle & ExternalDisplayPlan.fallbackIndexBit == 0)
        #expect(ExternalDisplayPlan.fallbackIndex(for: handle) != handle)
    }
}

struct RefreshRetryTests {
    @Test func retriesAFewTimesOneToTwoSecondsApart() {
        var retry = RefreshRetry()
        var delays: [Duration] = []
        while let delay = retry.next() {
            delays.append(delay)
        }
        #expect(delays.count == 4)
        #expect(delays.allSatisfy { $0 >= .seconds(1) && $0 <= .seconds(2) })
        retry.reset()
        #expect(retry.next() != nil)
    }
}

// MARK: - Software dimming (D3)

struct SoftwareGammaBookTests {
    @Test func failedWriteDimsWhenTheFallbackIsOn() {
        var book = SoftwareGammaBook()
        #expect(book.record(.failed, display: 2, percent: 30, fallbackEnabled: true) == .apply(2, percent: 30))
        #expect(book.dimmed == [2: 30])
    }

    @Test func failedWriteLeavesGammaAloneWhenTheFallbackIsOff() {
        var book = SoftwareGammaBook()
        #expect(book.record(.failed, display: 2, percent: 30, fallbackEnabled: false) == nil)
        #expect(book.dimmed.isEmpty)
    }

    @Test func laterHardwareSuccessRestoresAndKeepsOthersDimmed() {
        var book = SoftwareGammaBook()
        _ = book.record(.failed, display: 2, percent: 30, fallbackEnabled: true)
        _ = book.record(.failed, display: 3, percent: 60, fallbackEnabled: true)
        #expect(book.record(.applied, display: 2, percent: 100, fallbackEnabled: true) == .restore(reapply: [3: 60]))
        #expect(book.dimmed == [3: 60])
    }

    @Test func hardwareSuccessWithoutDimmingDoesNothing() {
        var book = SoftwareGammaBook()
        #expect(book.record(.applied, display: 2, percent: 50, fallbackEnabled: true) == nil)
    }

    @Test func supersededWriteDoesNothing() {
        var book = SoftwareGammaBook()
        #expect(book.record(.superseded, display: 2, percent: 50, fallbackEnabled: true) == nil)
        #expect(book.dimmed.isEmpty)
    }

    @Test func turningTheFallbackOffRestoresEverything() {
        var book = SoftwareGammaBook()
        #expect(book.restoreAll() == nil)
        _ = book.dim(2, percent: 20)
        #expect(book.restoreAll() == .restore(reapply: [:]))
        #expect(book.dimmed.isEmpty)
    }

    @Test func unknownDisplayIsNeverDimmed() {
        var book = SoftwareGammaBook()
        #expect(book.dim(0, percent: 20) == nil)
    }

    @Test func gammaNeverGoesBlack() {
        #expect(SoftwareGammaBook.gammaMax(percent: 0) == 0.15)
        #expect(SoftwareGammaBook.gammaMax(percent: 50) == 0.5)
        #expect(SoftwareGammaBook.gammaMax(percent: 250) == 1.0)
    }
}

// MARK: - Media keys

struct MediaKeyRoutingTests {
    @Test func keyCodesMapToCommands() {
        #expect(MediaKeyCommand(keyCode: 0) == .volume(delta: 1))
        #expect(MediaKeyCommand(keyCode: 1) == .volume(delta: -1))
        #expect(MediaKeyCommand(keyCode: 2) == .brightness(delta: 1))
        #expect(MediaKeyCommand(keyCode: 3) == .brightness(delta: -1))
        #expect(MediaKeyCommand(keyCode: 7) == .toggleMute)
        #expect(MediaKeyCommand(keyCode: 16) == nil)
    }

    @Test func routesBrightnessToExternalDisplaysOnly() {
        let snapshot = MediaKeyRoutingSnapshot()
        snapshot.update(
            externalDisplays: [
                ExternalDisplayDescriptor(index: 1, cgDisplayID: 2, name: "A", supportsDDC: true),
                ExternalDisplayDescriptor(index: 2, cgDisplayID: 3, name: "B", supportsDDC: false)
            ],
            appleDisplayIDs: [1],
            interceptBrightness: true,
            interceptVolume: true
        )
        #expect(snapshot.handles(.brightness(delta: 1), on: 2))
        #expect(snapshot.handles(.brightness(delta: 1), on: 3))
        #expect(!snapshot.handles(.brightness(delta: 1), on: 1))
        #expect(snapshot.handles(.volume(delta: 1), on: 2))
        #expect(!snapshot.handles(.volume(delta: 1), on: 3))
        #expect(!snapshot.handles(.toggleMute, on: 9))
    }

    @Test func turnedOffOptionsPassKeysThrough() {
        let snapshot = MediaKeyRoutingSnapshot()
        snapshot.update(
            externalDisplays: [ExternalDisplayDescriptor(index: 1, cgDisplayID: 2, name: "A", supportsDDC: true)],
            appleDisplayIDs: [],
            interceptBrightness: false,
            interceptVolume: false
        )
        #expect(!snapshot.handles(.brightness(delta: -1), on: 2))
        #expect(!snapshot.handles(.toggleMute, on: 2))
    }
}

// MARK: - Virtual displays, values, config, EDR

struct DisplayHelpersTests {
    @Test func virtualDisplaySerialIsStableAndUnique() {
        let first = VirtualDisplaySerial.make(name: "4K HiDPI", width: 3840, height: 2160, hiDPI: true, inUse: [])
        #expect(first == VirtualDisplaySerial.make(name: "4K HiDPI", width: 3840, height: 2160, hiDPI: true, inUse: []))
        #expect(first != 0)
        #expect(first & 0x8000_0000 == 0)
        let second = VirtualDisplaySerial.make(name: "4K HiDPI", width: 3840, height: 2160, hiDPI: true, inUse: [first])
        #expect(second != first)
        #expect(VirtualDisplaySerial.make(name: "1080p", width: 1920, height: 1080, hiDPI: true, inUse: []) != first)
    }

    @Test func latestValuesKeepsOnlyTheNewestPerKey() {
        let values = LatestValues<UInt32, Float>()
        values.set(1, 0.2)
        values.set(1, 0.7)
        values.set(2, 0.5)
        #expect(values.drain() == [1: 0.7, 2: 0.5])
        #expect(values.drain().isEmpty)
    }

    @Test func configClampsStepsAndAbsorbsBadValues() {
        let stored: [String: JSONValue] = [
            "brightnessStep": .number(99),
            "volumeStep": .number(0),
            "softwareFallback": .string("yes"),
            "interceptExternalVolumeKeys": .bool(true)
        ]
        let config = LenientConfigDecoder.decode(DisplayControlConfig.self, from: stored, default: DisplayControlConfig()).sanitized()
        #expect(config.brightnessStep == 20)
        #expect(config.volumeStep == 2)
        #expect(config.softwareFallback)
        #expect(config.interceptBrightnessKeys)
        #expect(config.interceptExternalVolumeKeys)
    }

    @Test func edrRendersOnlyWhenTheBoostChanges() {
        #expect(EDRRenderPolicy.needsRender(rendered: nil, requested: 1.5))
        #expect(!EDRRenderPolicy.needsRender(rendered: 1.5, requested: 1.5))
        #expect(!EDRRenderPolicy.needsRender(rendered: 2.0, requested: 3.0))
        #expect(EDRRenderPolicy.needsRender(rendered: 1.5, requested: 1.8))
        #expect(EDRRenderPolicy.clamp(.nan) == 1.0)
    }
}

// MARK: - DDC bridge (D10, D11)

struct DDCBridgeTests {
    @Test func scaledValueAlwaysFitsAVCPWord() {
        #expect(RigDDCScaledValue(100, 70_000) == 65_535)
        #expect(RigDDCScaledValue(100, Int64.max) == 65_535)
        #expect(RigDDCScaledValue(50, 100) == 50)
        #expect(RigDDCScaledValue(50, 255) == 128)
        #expect(RigDDCScaledValue(-5, 100) == 0)
        #expect(RigDDCScaledValue(150, 100) == 100)
        #expect(RigDDCScaledValue(100, 0) == 1)
    }

    @Test func percentIsBoundedAndSafeForAZeroMaximum() {
        #expect(RigDDCPercent(50, 100) == 50)
        #expect(RigDDCPercent(200, 100) == 100)
        #expect(RigDDCPercent(7, 0) == 0)
    }

    @Test func handleDependsOnMonitorAndPort() {
        let key = RigDDCDisplayKey(vendorID: 0x10AC, productID: 0xA0C4, serialNumber: 1)
        let a = RigDDCDisplayHandle(key, "IOService:/dispext0/DCPAVServiceProxy")
        #expect(a == RigDDCDisplayHandle(key, "IOService:/dispext0/DCPAVServiceProxy"))
        #expect(a != RigDDCDisplayHandle(key, "IOService:/dispext1/DCPAVServiceProxy"))
        let other = RigDDCDisplayKey(vendorID: 0x10AC, productID: 0xA0C4, serialNumber: 2)
        #expect(a != RigDDCDisplayHandle(other, "IOService:/dispext0/DCPAVServiceProxy"))
        #expect(a & 0x8000_0000 == 0)
    }

    private func assign(_ keys: [RigDDCDisplayKey], _ displays: [RigDDCOnlineDisplay]) -> [UInt32] {
        var out = Array(repeating: UInt32(0), count: keys.count)
        RigDDCAssignDisplayIDs(keys, Int32(keys.count), displays, Int32(displays.count), &out)
        return out
    }

    @Test func identicalMonitorsMatchBySerialNumber() {
        let keys = [
            RigDDCDisplayKey(vendorID: 1, productID: 2, serialNumber: 200),
            RigDDCDisplayKey(vendorID: 1, productID: 2, serialNumber: 100)
        ]
        let displays = [
            RigDDCOnlineDisplay(displayID: 10, vendorID: 1, productID: 2, serialNumber: 100),
            RigDDCOnlineDisplay(displayID: 20, vendorID: 1, productID: 2, serialNumber: 200)
        ]
        #expect(assign(keys, displays) == [20, 10])
    }

    @Test func identicalMonitorsWithoutSerialsGetOneEach() {
        let key = RigDDCDisplayKey(vendorID: 1, productID: 2, serialNumber: 0)
        let displays = [
            RigDDCOnlineDisplay(displayID: 10, vendorID: 1, productID: 2, serialNumber: 0),
            RigDDCOnlineDisplay(displayID: 20, vendorID: 1, productID: 2, serialNumber: 0)
        ]
        #expect(assign([key, key], displays) == [10, 20])
    }

    @Test func secondProxyForOneMonitorSharesItsDisplay() {
        let key = RigDDCDisplayKey(vendorID: 1, productID: 2, serialNumber: 5)
        let displays = [
            RigDDCOnlineDisplay(displayID: 10, vendorID: 1, productID: 2, serialNumber: 5),
            RigDDCOnlineDisplay(displayID: 20, vendorID: 3, productID: 4, serialNumber: 9)
        ]
        #expect(assign([key, key], displays) == [10, 10])
    }

    @Test func differentSerialNumbersNeverMatch() {
        let key = RigDDCDisplayKey(vendorID: 1, productID: 2, serialNumber: 5)
        let displays = [
            RigDDCOnlineDisplay(displayID: 10, vendorID: 1, productID: 2, serialNumber: 6),
            RigDDCOnlineDisplay(displayID: 20, vendorID: 3, productID: 4, serialNumber: 0)
        ]
        // Falls through to the next free display, not the other monitor of the same model.
        #expect(assign([key], displays) == [20])
        #expect(assign([key, RigDDCDisplayKey(vendorID: 1, productID: 2, serialNumber: 6)], displays) == [20, 10])
    }

    @Test func monitorWithoutMetadataSkipsRigVirtualDisplays() {
        let unknown = RigDDCDisplayKey(vendorID: 0, productID: 0, serialNumber: 0)
        let displays = [
            RigDDCOnlineDisplay(displayID: 10, vendorID: 0x5678, productID: 0x1234, serialNumber: 7),
            RigDDCOnlineDisplay(displayID: 20, vendorID: 3, productID: 4, serialNumber: 0)
        ]
        #expect(assign([unknown], displays) == [20])
        #expect(assign([unknown, unknown], displays) == [20, 0])
    }
}
