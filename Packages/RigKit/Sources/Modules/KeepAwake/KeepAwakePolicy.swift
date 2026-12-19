import Foundation
import IOKit.pwr_mgt
import Synchronization

// MARK: - Power assertion

public enum PowerAssertionKind: String, Sendable, Equatable {
    case preventDisplaySleep
    case preventSystemSleep

    var assertionType: String {
        switch self {
        case .preventDisplaySleep: return kIOPMAssertionTypePreventUserIdleDisplaySleep
        case .preventSystemSleep: return kIOPMAssertionTypePreventUserIdleSystemSleep
        }
    }
}

public struct PowerAssertionError: Error, Sendable, Equatable, CustomStringConvertible {
    public let code: Int32

    public var description: String {
        "IOReturn 0x\(String(UInt32(bitPattern: code), radix: 16))"
    }
}

public enum PowerAssertionOutcome: Sendable, Equatable {
    case unchanged
    case created
    case released
    /// The new assertion could not be made; whatever was held before is still held.
    case failed(PowerAssertionError)
}

/// The IOPM assertion that keeps the Mac awake. Creating and releasing it is IPC to
/// powerd, so `apply` runs on the module's work queue (§3.2). The box always knows what
/// is really held, even when the caller gave up waiting, so nothing leaks (C7).
final class PowerAssertionBox: Sendable {
    typealias Create = @Sendable (PowerAssertionKind) -> Result<UInt32, PowerAssertionError>
    typealias Release = @Sendable (UInt32) -> Void

    private struct Held: Sendable {
        let id: UInt32
        let kind: PowerAssertionKind
    }

    private let held = Mutex<Held?>(nil)
    private let create: Create
    private let release: Release

    init(create: @escaping Create = PowerAssertionBox.liveCreate, release: @escaping Release = PowerAssertionBox.liveRelease) {
        self.create = create
        self.release = release
    }

    var current: PowerAssertionKind? {
        held.withLock { $0?.kind }
    }

    /// Makes the held assertion match `want`. A replacement is created before the old one
    /// is released, so the Mac is never left without one in between.
    func apply(_ want: PowerAssertionKind?) -> PowerAssertionOutcome {
        let old = held.withLock { $0 }
        if old?.kind == want { return .unchanged }
        guard let want else {
            if let old {
                release(old.id)
            }
            held.withLock { $0 = nil }
            return .released
        }
        switch create(want) {
        case .success(let id):
            held.withLock { $0 = Held(id: id, kind: want) }
            if let old {
                release(old.id)
            }
            return .created
        case .failure(let error):
            return .failed(error)
        }
    }

    static let liveCreate: Create = { kind in
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kind.assertionType as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Rig Keep Awake" as CFString,
            &id
        )
        return result == kIOReturnSuccess ? .success(id) : .failure(PowerAssertionError(code: result))
    }

    static let liveRelease: Release = { id in
        IOPMAssertionRelease(id)
    }
}

// MARK: - Smart triggers

/// What the automatic triggers want, given the current session.
enum SmartTriggerDecision: Equatable, Sendable {
    case keep
    case stopForLowBattery(Int)
    case activate(KeepAwakeReason)
    case deactivate
}

struct SmartTriggerInput: Sendable {
    var power: PowerSourceSnapshot
    var stopOnLowBattery: Bool
    var lowBatteryPercent: Int
    var autoActivateOnAC: Bool
    var manualACOverride: Bool
    /// The current session, on or turning on.
    var reason: KeepAwakeReason?
    var watchedApps: [WatchedAppItem]
    var snoozedBundleIDs: Set<String>
    /// Running apps by bundle ID, with their names.
    var runningApps: [String: String]
}

enum SmartTriggers {
    static func decide(_ input: SmartTriggerInput) -> SmartTriggerDecision {
        let power = input.power
        let isActive = input.reason != nil

        if input.stopOnLowBattery && power.hasBattery && !power.isPluggedIn && power.batteryPercent <= input.lowBatteryPercent {
            return isActive ? .stopForLowBattery(power.batteryPercent) : .keep
        }

        if input.reason == .manual {
            return .keep
        }

        if let watched = input.watchedApps.first(where: { input.runningApps[$0.bundleID] != nil && !input.snoozedBundleIDs.contains($0.bundleID) }) {
            let runningName = input.runningApps[watched.bundleID] ?? ""
            let name = runningName.isEmpty ? watched.name : runningName
            return input.reason == .watchedApp(name) ? .keep : .activate(.watchedApp(name))
        }

        // A session for a watched app that is gone ends here, unless power takes over.
        var reason = input.reason
        if case .watchedApp = reason {
            reason = nil
        }

        if input.autoActivateOnAC && power.isPluggedIn && !input.manualACOverride {
            return reason == nil ? .activate(.acPower) : .keep
        }
        if reason == .acPower {
            return .deactivate
        }
        return reason == input.reason ? .keep : .deactivate
    }
}

// MARK: - Stale disablesleep (§13)

/// Rig 2.2 and earlier could leave `pmset disablesleep 1` behind after a crash. Rig cannot
/// tell whether it set it, so it only offers, once, to undo it; it never reverts it alone.
enum StaleSleepOffer {
    /// Written by RigSystemHelper while it holds disablesleep (see Workers/RigSystemHelper).
    static let helperMarkerPath = "/Library/Application Support/Rig/helper-state.json"

    static func shouldOffer(
        alreadyAnswered: Bool,
        helperEnabled: Bool,
        sleepDisabled: Bool,
        helperMarkerExists: Bool,
        clamshellEnabled: Bool,
        clamshellApplied: Bool
    ) -> Bool {
        !alreadyAnswered
            && helperEnabled
            && sleepDisabled
            && !helperMarkerExists
            && !clamshellEnabled
            && !clamshellApplied
    }
}

// MARK: - Serial lane

/// Runs async operations one at a time, in the order they were asked for, so power
/// changes and helper calls never overlap (C7). A request whose key is already waiting
/// (not yet started) joins it instead of queueing again.
@MainActor
final class SerialLane {
    private var tail: Task<Void, Never>?
    private var waiting: [String: (serial: Int, task: Task<Void, Never>)] = [:]
    private var nextSerial = 0

    @discardableResult
    func enqueue(_ key: String? = nil, _ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        if let key, let joined = waiting[key] {
            return joined.task
        }
        let serial = nextSerial
        nextSerial += 1
        let previous = tail
        let task = Task { @MainActor [weak self] in
            await previous?.value
            if let key, self?.waiting[key]?.serial == serial {
                self?.waiting[key] = nil
            }
            await operation()
        }
        if let key {
            waiting[key] = (serial, task)
        }
        tail = task
        return task
    }

    func run(_ key: String? = nil, _ operation: @escaping @MainActor () async -> Void) async {
        await enqueue(key, operation).value
    }

    /// Waits for everything queued so far.
    func idle() async {
        await tail?.value
    }
}
