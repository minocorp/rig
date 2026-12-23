import CoreGraphics
import CoreKit
import Foundation
import RigIPC
import Synchronization

// Pure decisions of the Displays module, kept apart from AppKit and XPC so tests can drive them.

// MARK: - External display list (D4, D11)

/// Builds the external display list after a worker refresh.
///
/// - A failed refresh keeps the last known displays instead of dropping every monitor to
///   software dimming (D4).
/// - A monitor whose DDC proxy is briefly missing after a wake or hot-plug, while the display
///   itself is still online, keeps its last entry.
/// - Displays the worker could not match get a free external display, never one another entry
///   already uses.
enum ExternalDisplayPlan {
    /// Entries made without the worker (software dimming only) have this bit set in `index`.
    /// Worker handles never do, so the two cannot collide.
    static let fallbackIndexBit: UInt32 = 0x8000_0000

    static func fallbackIndex(for cgDisplayID: CGDirectDisplayID) -> UInt32 {
        fallbackIndexBit | (cgDisplayID & ~fallbackIndexBit)
    }

    struct Context {
        /// External displays a monitor entry may use: online, not built in, not managed as an
        /// Apple display and not virtual, in screen order.
        var externalIDs: [CGDirectDisplayID]
        /// Every online display.
        var onlineIDs: Set<CGDirectDisplayID>
        var appleIDs: Set<CGDirectDisplayID> = []
        var screenNames: [CGDirectDisplayID: String] = [:]
        var model: (CGDirectDisplayID) -> (vendor: UInt32, product: UInt32) = { _ in (0, 0) }
    }

    struct Outcome: Equatable {
        var displays: [ExternalDisplayDescriptor]
        /// Refresh again soon: the worker failed, or an online external display has no DDC entry yet.
        var needsRetry: Bool
    }

    /// `fetched` is nil when the worker call failed.
    static func plan(
        previous: [ExternalDisplayDescriptor],
        fetched: [ExternalDisplayDescriptor]?,
        context: Context
    ) -> Outcome {
        guard let fetched else {
            var kept = previous.filter { $0.cgDisplayID == 0 || context.onlineIDs.contains($0.cgDisplayID) }
            if kept.isEmpty {
                kept = fallback(context: context, previous: previous)
            }
            return Outcome(displays: kept, needsRetry: true)
        }

        var displays = merge(fetched, context: context)
        let coveredIDs = Set(displays.map(\.cgDisplayID))
        let usedIndexes = Set(displays.map(\.index))
        let carried = previous.filter { entry in
            entry.supportsDDC
                && entry.cgDisplayID != 0
                && context.onlineIDs.contains(entry.cgDisplayID)
                && !coveredIDs.contains(entry.cgDisplayID)
                && !usedIndexes.contains(entry.index)
        }
        displays += carried
        if displays.isEmpty {
            displays = fallback(context: context, previous: previous)
        }
        let ddcIDs = Set(displays.filter(\.supportsDDC).map(\.cgDisplayID))
        let missingDDC = context.externalIDs.contains { !ddcIDs.contains($0) }
        return Outcome(displays: displays, needsRetry: !carried.isEmpty || missingDDC)
    }

    static func merge(_ fetched: [ExternalDisplayDescriptor], context: Context) -> [ExternalDisplayDescriptor] {
        let matched = Set(fetched.map(\.cgDisplayID).filter { $0 != 0 })
        var spare = context.externalIDs.filter { !matched.contains($0) }
        var result: [ExternalDisplayDescriptor] = []
        for descriptor in fetched {
            if context.appleIDs.contains(descriptor.cgDisplayID) && !descriptor.supportsDDC {
                continue
            }
            var copy = descriptor
            if copy.cgDisplayID == 0, !spare.isEmpty {
                copy.cgDisplayID = spare.removeFirst()
            }
            if copy.name.hasPrefix("External Display"),
               let localized = context.screenNames[copy.cgDisplayID],
               !localized.isEmpty {
                copy.name = localized
            }
            result.append(copy)
        }
        return result
    }

    /// Software-dimming entries for every external display, keeping known values.
    static func fallback(context: Context, previous: [ExternalDisplayDescriptor]) -> [ExternalDisplayDescriptor] {
        context.externalIDs.enumerated().map { position, cgID in
            let existing = previous.first { $0.cgDisplayID == cgID }
            let model = context.model(cgID)
            return ExternalDisplayDescriptor(
                index: fallbackIndex(for: cgID),
                cgDisplayID: cgID,
                vendorID: model.vendor,
                productID: model.product,
                name: context.screenNames[cgID] ?? String(localized: "External Display \(position + 1)"),
                supportsDDC: false,
                brightness: existing?.brightness ?? 100,
                brightnessMax: existing?.brightnessMax ?? 100,
                volume: existing?.volume ?? 50,
                volumeMax: existing?.volumeMax ?? 100,
                isMuted: existing?.isMuted ?? false,
                inputSource: existing?.inputSource ?? 0
            )
        }
    }
}

/// Delays between refreshes after one that needs a retry (D4): a few tries 1–2 s apart,
/// then nothing until the screens change again.
struct RefreshRetry: Equatable {
    static let delays: [Duration] = [.milliseconds(1500), .milliseconds(1500), .seconds(2), .seconds(2)]

    private(set) var attempts = 0

    mutating func next() -> Duration? {
        guard attempts < Self.delays.count else { return nil }
        defer { attempts += 1 }
        return Self.delays[attempts]
    }

    mutating func reset() {
        attempts = 0
    }
}

// MARK: - Software dimming (D3)

enum DDCWriteOutcome: Equatable, Sendable {
    /// The monitor took the value.
    case applied
    /// The write failed, timed out, or the display has no DDC.
    case failed
    /// A newer write replaced this one before it ran.
    case superseded
}

/// Which displays Rig dims with a gamma ramp because hardware control failed. A dimmed
/// display is restored as soon as a hardware write succeeds or the fallback is turned off;
/// before, one transient failure left it dim until Rig quit.
struct SoftwareGammaBook: Equatable {
    enum Step: Equatable {
        case apply(CGDirectDisplayID, percent: Int)
        /// Restore the ColorSync settings of every display, then dim these again. Restoring
        /// keeps calibration, which a flat 1.0 ramp would lose.
        case restore(reapply: [CGDirectDisplayID: Int])
    }

    private(set) var dimmed: [CGDirectDisplayID: Int] = [:]

    mutating func record(
        _ outcome: DDCWriteOutcome,
        display: CGDirectDisplayID,
        percent: Int,
        fallbackEnabled: Bool
    ) -> Step? {
        switch outcome {
        case .applied:
            return hardwareApplied(display)
        case .failed:
            return fallbackEnabled ? dim(display, percent: percent) : nil
        case .superseded:
            return nil
        }
    }

    mutating func dim(_ display: CGDirectDisplayID, percent: Int) -> Step? {
        guard display != 0 else { return nil }
        let clamped = percent.clamped(to: 0...100)
        dimmed[display] = clamped
        return .apply(display, percent: clamped)
    }

    mutating func hardwareApplied(_ display: CGDirectDisplayID) -> Step? {
        guard dimmed.removeValue(forKey: display) != nil else { return nil }
        return .restore(reapply: dimmed)
    }

    mutating func restoreAll() -> Step? {
        guard !dimmed.isEmpty else { return nil }
        dimmed.removeAll()
        return .restore(reapply: [:])
    }

    /// The gamma ramp's maximum for a brightness percentage; never fully black.
    static func gammaMax(percent: Int) -> Double {
        max(0.15, Double(percent.clamped(to: 0...100)) / 100.0)
    }
}

// MARK: - Media keys

/// What a media key asks of the display under the pointer.
enum MediaKeyCommand: Equatable, Sendable {
    case brightness(delta: Int)
    case volume(delta: Int)
    case toggleMute

    /// NX_KEYTYPE codes: 0 sound up, 1 sound down, 2 brightness up, 3 brightness down, 7 mute.
    init?(keyCode: Int32) {
        switch keyCode {
        case 0: self = .volume(delta: 1)
        case 1: self = .volume(delta: -1)
        case 2: self = .brightness(delta: 1)
        case 3: self = .brightness(delta: -1)
        case 7: self = .toggleMute
        default: return nil
        }
    }
}

/// What the media key handler reads on the tap thread. The main actor updates it after every
/// refresh and settings change; the handler never calls out of the process.
final class MediaKeyRoutingSnapshot: Sendable {
    private struct Routes {
        var externalIDs: Set<CGDirectDisplayID> = []
        var ddcIDs: Set<CGDirectDisplayID> = []
        var appleIDs: Set<CGDirectDisplayID> = []
        var interceptBrightness = true
        var interceptVolume = false
    }

    private let routes = Mutex(Routes())

    func update(
        externalDisplays: [ExternalDisplayDescriptor],
        appleDisplayIDs: Set<CGDirectDisplayID>,
        interceptBrightness: Bool,
        interceptVolume: Bool
    ) {
        var next = Routes()
        for display in externalDisplays where display.cgDisplayID != 0 {
            next.externalIDs.insert(display.cgDisplayID)
            if display.supportsDDC {
                next.ddcIDs.insert(display.cgDisplayID)
            }
        }
        next.appleIDs = appleDisplayIDs
        next.interceptBrightness = interceptBrightness
        next.interceptVolume = interceptVolume
        routes.withLock { $0 = next }
    }

    /// Whether Rig takes this key for the display, or lets macOS have it.
    func handles(_ command: MediaKeyCommand, on display: CGDirectDisplayID) -> Bool {
        routes.withLock { routes in
            switch command {
            case .brightness:
                guard routes.interceptBrightness, !routes.appleIDs.contains(display) else { return false }
                return routes.externalIDs.contains(display)
            case .volume, .toggleMute:
                return routes.interceptVolume && routes.ddcIDs.contains(display)
            }
        }
    }
}

// MARK: - Virtual displays (D7)

enum VirtualDisplaySerial {
    /// A serial number for a new virtual display: stable for the same name and size, so macOS
    /// can remember where it was arranged, and different from every one in use, so two
    /// displays are never taken for one.
    static func make(name: String, width: UInt32, height: UInt32, hiDPI: Bool, inUse: Set<UInt32>) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in "\(name)|\(width)x\(height)|\(hiDPI ? 1 : 0)".utf8 {
            hash = (hash ^ UInt32(byte)) &* 16_777_619
        }
        var serial = max(1, hash & 0x7FFF_FFFF)
        while inUse.contains(serial) {
            serial = serial >= 0x7FFF_FFFF ? 1 : serial + 1
        }
        return serial
    }
}

// MARK: - Latest values

/// The newest value per key, handed to blocking work that runs later. Work that starts after
/// several updates applies only the last one, so coalesced writes never apply a stale value.
final class LatestValues<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    private let values = Mutex<[Key: Value]>([:])

    func set(_ key: Key, _ value: Value) {
        values.withLock { $0[key] = value }
    }

    func drain() -> [Key: Value] {
        values.withLock { current in
            let taken = current
            current.removeAll()
            return taken
        }
    }
}
