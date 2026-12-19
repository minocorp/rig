import Foundation

public enum RigXPCServiceName {
    public static let monitorWorker = "ai.minocorp.rig.monitor-worker"
    public static let displayWorker = "ai.minocorp.rig.display-worker"
    public static let systemHelper = "ai.minocorp.rig.system-helper"
    public static let systemHelperPlist = "ai.minocorp.rig.system-helper.plist"
    public static let appBundleID = "ai.minocorp.rig"
    public static let teamID = "6M2785TSD2"
}

public struct TopProcessInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: Int32 { pid }
    public var pid: Int32
    public var name: String
    public var cpuPercent: Double
    public var memoryBytes: UInt64

    public init(pid: Int32, name: String, cpuPercent: Double, memoryBytes: UInt64) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
    }
}

public struct SystemMetricsPayload: Codable, Sendable, Equatable {
    public var cpuUsagePercent: Double
    public var gpuUsagePercent: Double
    public var memoryUsedBytes: UInt64
    public var memoryTotalBytes: UInt64
    public var swapUsedBytes: UInt64
    public var diskFreeBytes: UInt64
    public var diskTotalBytes: UInt64
    public var diskReadBytesPerSec: UInt64
    public var diskWriteBytesPerSec: UInt64
    public var netRxBytesPerSec: UInt64
    public var netTxBytesPerSec: UInt64
    public var batteryPercent: Int
    public var hasBattery: Bool
    public var isCharging: Bool
    public var isPluggedIn: Bool
    public var batteryCycleCount: Int
    public var batteryHealthPercent: Double
    public var batteryWatts: Double
    public var batteryTemperatureC: Double
    public var batteryTimeRemainingMinutes: Int
    public var cpuTemperatureC: Double
    public var gpuTemperatureC: Double
    public var systemPowerWatts: Double
    public var fanRPM: Int
    public var topCPUProcesses: [TopProcessInfo]
    public var topMemoryProcesses: [TopProcessInfo]

    public init(
        cpuUsagePercent: Double = 0,
        gpuUsagePercent: Double = 0,
        memoryUsedBytes: UInt64 = 0,
        memoryTotalBytes: UInt64 = 0,
        swapUsedBytes: UInt64 = 0,
        diskFreeBytes: UInt64 = 0,
        diskTotalBytes: UInt64 = 0,
        diskReadBytesPerSec: UInt64 = 0,
        diskWriteBytesPerSec: UInt64 = 0,
        netRxBytesPerSec: UInt64 = 0,
        netTxBytesPerSec: UInt64 = 0,
        batteryPercent: Int = 0,
        hasBattery: Bool = false,
        isCharging: Bool = false,
        isPluggedIn: Bool = false,
        batteryCycleCount: Int = 0,
        batteryHealthPercent: Double = 0,
        batteryWatts: Double = 0,
        batteryTemperatureC: Double = 0,
        batteryTimeRemainingMinutes: Int = -1,
        cpuTemperatureC: Double = 0,
        gpuTemperatureC: Double = 0,
        systemPowerWatts: Double = 0,
        fanRPM: Int = 0,
        topCPUProcesses: [TopProcessInfo] = [],
        topMemoryProcesses: [TopProcessInfo] = []
    ) {
        self.cpuUsagePercent = cpuUsagePercent
        self.gpuUsagePercent = gpuUsagePercent
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.swapUsedBytes = swapUsedBytes
        self.diskFreeBytes = diskFreeBytes
        self.diskTotalBytes = diskTotalBytes
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.netRxBytesPerSec = netRxBytesPerSec
        self.netTxBytesPerSec = netTxBytesPerSec
        self.batteryPercent = batteryPercent
        self.hasBattery = hasBattery
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.batteryCycleCount = batteryCycleCount
        self.batteryHealthPercent = batteryHealthPercent
        self.batteryWatts = batteryWatts
        self.batteryTemperatureC = batteryTemperatureC
        self.batteryTimeRemainingMinutes = batteryTimeRemainingMinutes
        self.cpuTemperatureC = cpuTemperatureC
        self.gpuTemperatureC = gpuTemperatureC
        self.systemPowerWatts = systemPowerWatts
        self.fanRPM = fanRPM
        self.topCPUProcesses = topCPUProcesses
        self.topMemoryProcesses = topMemoryProcesses
    }

    public var memoryUsagePercent: Double {
        guard memoryTotalBytes > 0 else { return 0 }
        return (Double(memoryUsedBytes) / Double(memoryTotalBytes)) * 100.0
    }

    public var diskUsedBytes: UInt64 {
        diskTotalBytes >= diskFreeBytes ? diskTotalBytes - diskFreeBytes : 0
    }

    public var diskUsagePercent: Double {
        guard diskTotalBytes > 0 else { return 0 }
        return (Double(diskUsedBytes) / Double(diskTotalBytes)) * 100.0
    }
}

public struct ExternalDisplayDescriptor: Codable, Sendable, Equatable, Identifiable {
    public var id: UInt32 { index }
    public var index: UInt32
    public var cgDisplayID: UInt32
    public var vendorID: UInt32
    public var productID: UInt32
    public var name: String
    public var supportsDDC: Bool
    public var brightness: Int
    public var brightnessMax: Int
    public var volume: Int
    public var volumeMax: Int
    public var isMuted: Bool
    public var inputSource: Int

    public init(
        index: UInt32,
        cgDisplayID: UInt32 = 0,
        vendorID: UInt32 = 0,
        productID: UInt32 = 0,
        name: String,
        supportsDDC: Bool,
        brightness: Int = 75,
        brightnessMax: Int = 100,
        volume: Int = 50,
        volumeMax: Int = 100,
        isMuted: Bool = false,
        inputSource: Int = 0
    ) {
        self.index = index
        self.cgDisplayID = cgDisplayID
        self.vendorID = vendorID
        self.productID = productID
        self.name = name
        self.supportsDDC = supportsDDC
        self.brightness = brightness
        self.brightnessMax = brightnessMax
        self.volume = volume
        self.volumeMax = volumeMax
        self.isMuted = isMuted
        self.inputSource = inputSource
    }
}

public struct DisplayInputSource: Identifiable, Hashable, Sendable {
    public let id: UInt16
    public let name: String

    public init(id: UInt16, name: String) {
        self.id = id
        self.name = name
    }

    public static let common: [DisplayInputSource] = [
        DisplayInputSource(id: 0x0F, name: "DisplayPort 1"),
        DisplayInputSource(id: 0x10, name: "DisplayPort 2"),
        DisplayInputSource(id: 0x11, name: "HDMI 1"),
        DisplayInputSource(id: 0x12, name: "HDMI 2"),
        DisplayInputSource(id: 0x1B, name: "USB-C / DP Alt")
    ]
}

@objc public protocol RigMonitorWorkerProtocol {
    func sampleMetrics(reply: @escaping @Sendable (Data?) -> Void)
}

@objc public protocol RigDisplayWorkerProtocol {
    func listExternalDisplays(reply: @escaping @Sendable (Data?) -> Void)
    func setBrightness(displayIndex: UInt32, percent: Int, maxValue: Int, reply: @escaping @Sendable (Bool) -> Void)
    func setVolume(displayIndex: UInt32, percent: Int, maxValue: Int, reply: @escaping @Sendable (Bool) -> Void)
    func setMuted(displayIndex: UInt32, muted: Bool, reply: @escaping @Sendable (Bool) -> Void)
    func setInputSource(displayIndex: UInt32, sourceCode: UInt16, reply: @escaping @Sendable (Bool) -> Void)
}

@objc public protocol RigSystemHelperProtocol {
    func ping(reply: @escaping @Sendable (Bool, String) -> Void)
    /// Since helper 2.1 this is a hold scoped to the calling connection: true holds
    /// `pmset disablesleep 1`, false releases it, and the helper reverts to 0 as soon as no
    /// connection holds it, including when the app crashes. Keep the connection open while holding.
    func setClamshellSleepDisabled(_ disabled: Bool, reply: @escaping @Sendable (Bool, String?) -> Void)
    func getClamshellSleepDisabled(reply: @escaping @Sendable (Bool) -> Void)
}
