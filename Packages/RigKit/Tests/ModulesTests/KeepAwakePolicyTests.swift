import CoreKit
import Foundation
import Synchronization
import Testing
@testable import KeepAwake

/// Records what the fake powerd saw, in order.
private final class AssertionLog: Sendable {
    let events = Mutex<[String]>([])
    let failNext = Mutex(false)
    let nextID = Mutex<UInt32>(100)

    func box() -> PowerAssertionBox {
        PowerAssertionBox(
            create: { kind in
                if self.failNext.withLock({ value in defer { value = false }; return value }) {
                    self.events.withLock { $0.append("fail \(kind.rawValue)") }
                    return .failure(PowerAssertionError(code: -536_870_212))
                }
                let id = self.nextID.withLock { value -> UInt32 in
                    value += 1
                    return value
                }
                self.events.withLock { $0.append("create \(kind.rawValue) #\(id)") }
                return .success(id)
            },
            release: { id in
                self.events.withLock { $0.append("release #\(id)") }
            }
        )
    }

    var list: [String] { events.withLock { $0 } }
}

struct PowerAssertionBoxTests {
    @Test func createsReplacesAndReleases() {
        let log = AssertionLog()
        let box = log.box()
        #expect(box.current == nil)
        #expect(box.apply(.preventDisplaySleep) == .created)
        #expect(box.current == .preventDisplaySleep)
        #expect(box.apply(.preventDisplaySleep) == .unchanged)
        // The replacement exists before the old one goes, so there is no gap.
        #expect(box.apply(.preventSystemSleep) == .created)
        #expect(box.apply(nil) == .released)
        #expect(box.current == nil)
        #expect(box.apply(nil) == .unchanged)
        #expect(log.list == [
            "create preventDisplaySleep #101",
            "create preventSystemSleep #102",
            "release #101",
            "release #102"
        ])
    }

    @Test func aFailedCreateIsNotReportedAsHeld() {
        let log = AssertionLog()
        let box = log.box()
        log.failNext.withLock { $0 = true }
        guard case .failed = box.apply(.preventDisplaySleep) else {
            Issue.record("expected a failure")
            return
        }
        // "On" is shown only while this is non-nil (C7).
        #expect(box.current == nil)
    }

    @Test func aFailedReplacementKeepsTheOldAssertion() {
        let log = AssertionLog()
        let box = log.box()
        _ = box.apply(.preventSystemSleep)
        log.failNext.withLock { $0 = true }
        guard case .failed = box.apply(.preventDisplaySleep) else {
            Issue.record("expected a failure")
            return
        }
        #expect(box.current == .preventSystemSleep)
        #expect(!log.list.contains { $0.hasPrefix("release") })
    }
}

struct SmartTriggerTests {
    private func input(
        reason: KeepAwakeReason? = nil,
        power: PowerSourceSnapshot = PowerSourceSnapshot(hasBattery: true, batteryPercent: 80, isPluggedIn: false, isCharging: false),
        autoAC: Bool = false,
        override: Bool = false,
        watched: [WatchedAppItem] = [],
        snoozed: Set<String> = [],
        running: [String: String] = [:]
    ) -> SmartTriggerInput {
        SmartTriggerInput(
            power: power,
            stopOnLowBattery: true,
            lowBatteryPercent: 20,
            autoActivateOnAC: autoAC,
            manualACOverride: override,
            reason: reason,
            watchedApps: watched,
            snoozedBundleIDs: snoozed,
            runningApps: running
        )
    }

    private let plugged = PowerSourceSnapshot(hasBattery: true, batteryPercent: 80, isPluggedIn: true, isCharging: true)
    private let lowBattery = PowerSourceSnapshot(hasBattery: true, batteryPercent: 15, isPluggedIn: false, isCharging: false)
    private let keynote = WatchedAppItem(bundleID: "com.apple.iWork.Keynote", name: "Keynote")

    @Test func lowBatteryStopsAnActiveSessionOnly() {
        #expect(SmartTriggers.decide(input(reason: .manual, power: lowBattery)) == .stopForLowBattery(15))
        #expect(SmartTriggers.decide(input(reason: nil, power: lowBattery, autoAC: true)) == .keep)
    }

    @Test func manualSessionsAreLeftAlone() {
        #expect(SmartTriggers.decide(input(reason: .manual, autoAC: true, watched: [keynote], running: [keynote.bundleID: "Keynote"])) == .keep)
    }

    @Test func watchedAppStartsAndEndsItsSession() {
        let running = [keynote.bundleID: "Keynote"]
        #expect(SmartTriggers.decide(input(watched: [keynote], running: running)) == .activate(.watchedApp("Keynote")))
        #expect(SmartTriggers.decide(input(reason: .watchedApp("Keynote"), watched: [keynote], running: running)) == .keep)
        #expect(SmartTriggers.decide(input(watched: [keynote], snoozed: [keynote.bundleID], running: running)) == .keep)
        #expect(SmartTriggers.decide(input(reason: .watchedApp("Keynote"), watched: [keynote])) == .deactivate)
        // An app without a name falls back to the saved one.
        #expect(SmartTriggers.decide(input(watched: [keynote], running: [keynote.bundleID: ""])) == .activate(.watchedApp("Keynote")))
    }

    @Test func powerTakesOverWhenTheWatchedAppQuits() {
        #expect(SmartTriggers.decide(input(reason: .watchedApp("Keynote"), power: plugged, autoAC: true, watched: [keynote])) == .activate(.acPower))
    }

    @Test func acPowerSessionFollowsThePlug() {
        #expect(SmartTriggers.decide(input(power: plugged, autoAC: true)) == .activate(.acPower))
        #expect(SmartTriggers.decide(input(reason: .acPower, power: plugged, autoAC: true)) == .keep)
        #expect(SmartTriggers.decide(input(power: plugged, autoAC: true, override: true)) == .keep)
        #expect(SmartTriggers.decide(input(reason: .acPower, autoAC: true)) == .deactivate)
    }
}

struct StaleSleepOfferTests {
    @Test func offersOnlyForAStaleSystemWideDisableSleep() {
        func offer(answered: Bool = false, helper: Bool = true, disabled: Bool = true, marker: Bool = false, enabled: Bool = false, applied: Bool = false) -> Bool {
            StaleSleepOffer.shouldOffer(
                alreadyAnswered: answered,
                helperEnabled: helper,
                sleepDisabled: disabled,
                helperMarkerExists: marker,
                clamshellEnabled: enabled,
                clamshellApplied: applied
            )
        }
        #expect(offer())
        #expect(!offer(answered: true))
        #expect(!offer(helper: false))
        #expect(!offer(disabled: false))
        // The helper's own hold (marker present) or Rig's lid-closed mode is not stale.
        #expect(!offer(marker: true))
        #expect(!offer(enabled: true))
        #expect(!offer(applied: true))
    }
}

struct KeepAwakeConfigTests {
    @Test func clampsNumbers() {
        var config = KeepAwakeConfig()
        config.lowBatteryPercent = 95
        config.defaultDurationMinutes = Int.max
        let clean = config.sanitized()
        #expect(clean.lowBatteryPercent == 50)
        #expect(clean.defaultDurationMinutes == 24 * 60)
        config.lowBatteryPercent = -3
        config.defaultDurationMinutes = -1
        #expect(config.sanitized().lowBatteryPercent == 5)
        #expect(config.sanitized().defaultDurationMinutes == 0)
    }

    @Test func oldConfigsWithoutNewKeysKeepTheirValues() {
        let stored: [String: JSONValue] = [
            "defaultDurationMinutes": .number(30),
            "clamshellEnabled": .bool(true),
            "lowBatteryPercent": .number(35)
        ]
        let config = LenientConfigDecoder.decode(KeepAwakeConfig.self, from: stored, default: KeepAwakeConfig()).sanitized()
        #expect(config.defaultDurationMinutes == 30)
        #expect(config.clamshellEnabled)
        #expect(config.lowBatteryPercent == 35)
        #expect(!config.sleepRestoreOfferAnswered)
    }
}

@MainActor
struct SerialLaneTests {
    @Test func runsOperationsOneAtATimeInOrder() async {
        let lane = SerialLane()
        var log: [String] = []
        lane.enqueue {
            log.append("a start")
            try? await Task.sleep(for: .milliseconds(20))
            log.append("a end")
        }
        await lane.run {
            log.append("b")
        }
        #expect(log == ["a start", "a end", "b"])
    }

    @Test func aWaitingRequestWithTheSameKeyIsJoined() async {
        let lane = SerialLane()
        var runs = 0
        lane.enqueue {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let first = lane.enqueue("sync") { runs += 1 }
        let second = lane.enqueue("sync") { runs += 1 }
        await first.value
        await second.value
        #expect(runs == 1)
    }

    @Test func aRequestArrivingDuringARunQueuesOneMore() async {
        let lane = SerialLane()
        var runs = 0
        var gate: CheckedContinuation<Void, Never>?
        let first = lane.enqueue("sync") {
            runs += 1
            await withCheckedContinuation { gate = $0 }
        }
        while gate == nil {
            await Task.yield()
        }
        // The first run already read its state, so this must run again afterwards.
        let second = lane.enqueue("sync") { runs += 1 }
        gate?.resume()
        await first.value
        await second.value
        #expect(runs == 2)
    }
}
