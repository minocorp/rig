import Foundation

public enum RigXPCServiceName {
    public static let monitorWorker = "ai.minocorp.rig.monitor-worker"
    public static let displayWorker = "ai.minocorp.rig.display-worker"
}

public struct SystemMetricsPayload: Codable, Sendable, Equatable {
    public var cpuUsagePercent: Double
    public var memoryUsedBytes: UInt64
    public var memoryTotalBytes: UInt64
    public var diskFreeBytes: UInt64
    public var diskTotalBytes: UInt64
    public var netRxBytesPerSec: UInt64
    public var netTxBytesPerSec: UInt64
    public var batteryPercent: Int
    public var hasBattery: Bool
    public var isCharging: Bool

    public init(
        cpuUsagePercent: Double = 0,
        memoryUsedBytes: UInt64 = 0,
        memoryTotalBytes: UInt64 = 0,
        diskFreeBytes: UInt64 = 0,
        diskTotalBytes: UInt64 = 0,
        netRxBytesPerSec: UInt64 = 0,
        netTxBytesPerSec: UInt64 = 0,
        batteryPercent: Int = 0,
        hasBattery: Bool = false,
        isCharging: Bool = false
    ) {
        self.cpuUsagePercent = cpuUsagePercent
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.diskFreeBytes = diskFreeBytes
        self.diskTotalBytes = diskTotalBytes
        self.netRxBytesPerSec = netRxBytesPerSec
        self.netTxBytesPerSec = netTxBytesPerSec
        self.batteryPercent = batteryPercent
        self.hasBattery = hasBattery
        self.isCharging = isCharging
    }

    public var memoryUsagePercent: Double {
        guard memoryTotalBytes > 0 else { return 0 }
        return (Double(memoryUsedBytes) / Double(memoryTotalBytes)) * 100.0
    }
}

public struct ExternalDisplayDescriptor: Codable, Sendable, Equatable, Identifiable {
    public var id: UInt32 { index }
    public var index: UInt32
    public var name: String
    public var supportsDDC: Bool
    public var brightness: Int

    public init(index: UInt32, name: String, supportsDDC: Bool, brightness: Int) {
        self.index = index
        self.name = name
        self.supportsDDC = supportsDDC
        self.brightness = brightness
    }
}

@objc public protocol RigMonitorWorkerProtocol {
    func sampleMetrics(reply: @escaping @Sendable (Data?) -> Void)
}

@objc public protocol RigDisplayWorkerProtocol {
    func listExternalDisplays(reply: @escaping @Sendable (Data?) -> Void)
    func setBrightness(displayIndex: UInt32, value: Int, reply: @escaping @Sendable (Bool) -> Void)
    func setVolume(displayIndex: UInt32, value: Int, reply: @escaping @Sendable (Bool) -> Void)
}
