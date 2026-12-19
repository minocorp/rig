import CoreGraphics
import CoreKit
import Foundation
import Observation
import RigIPC

public struct AppleDisplayInfo: Identifiable, Equatable, Sendable {
    public var id: CGDirectDisplayID { cgDisplayID }
    public let cgDisplayID: CGDirectDisplayID
    public let name: String
    public let isBuiltin: Bool
    public var brightness: Double
    public let supportsEDR: Bool
    public let maxEDRHeadroom: Double
    public var edrBoost: Double
}

public struct DisplayModeOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let width: Int
    public let height: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let isHiDPI: Bool
    public let isCurrent: Bool
    public let ioDisplayModeID: Int32

    public var label: String {
        let hz = refreshRate > 1 ? " · \(Int(clamping: refreshRate, in: 0...10_000, nanDefault: 0, rounding: .toNearestOrAwayFromZero)) Hz" : ""
        let tag = isHiDPI ? " HiDPI" : ""
        return "\(width) × \(height)\(tag)\(hz)"
    }
}

public struct ManagedDisplaySummary: Identifiable, Equatable, Sendable {
    public var id: CGDirectDisplayID { cgDisplayID }
    public let cgDisplayID: CGDirectDisplayID
    public let name: String
    public let isBuiltin: Bool
    public let isVirtual: Bool
    public let supportsEDR: Bool
    public let maxEDRHeadroom: Double
    public let hiDPIModes: [DisplayModeOption]
    public let standardModes: [DisplayModeOption]
}

public struct VirtualDisplayEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let width: UInt32
    public let height: UInt32
    public let ppi: UInt32
    public let hiDPI: Bool
    public let cgDisplayID: CGDirectDisplayID
    public let serialNumber: UInt32
}

/// The module's settings (§7). Keys are the same as before the runtime port.
struct DisplayControlConfig: ModuleConfig {
    static let stepRange = 2...20

    var brightnessStep: Int = 6
    var volumeStep: Int = 6
    var softwareFallback: Bool = true
    var interceptBrightnessKeys: Bool = true
    var interceptExternalVolumeKeys: Bool = false

    func sanitized() -> DisplayControlConfig {
        var copy = self
        copy.brightnessStep = brightnessStep.clamped(to: Self.stepRange)
        copy.volumeStep = volumeStep.clamped(to: Self.stepRange)
        return copy
    }
}

@MainActor
@Observable
public final class DisplayControlState {
    public var appleDisplays: [AppleDisplayInfo] = []
    public var externalDisplays: [ExternalDisplayDescriptor] = []
    public var allDisplays: [ManagedDisplaySummary] = []
    public var edrBoostByDisplay: [CGDirectDisplayID: Double] = [:]
    public var virtualDisplays: [VirtualDisplayEntry] = []
    public var isRefreshing: Bool = false
    public var lastVirtualDisplayError: String?

    public var brightnessStep: Int = 6
    public var volumeStep: Int = 6
    public var softwareFallback: Bool = true
    public var interceptBrightnessKeys: Bool = true
    public var interceptExternalVolumeKeys: Bool = false
}
