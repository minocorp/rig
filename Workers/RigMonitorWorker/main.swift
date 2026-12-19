import Foundation
import RigIPC
import PlatformCBridge

/// Samples system metrics for the app. One sample runs at a time on a serial queue; a
/// request that arrives while a sample is running waits for that sample and shares its
/// reply, so a stalled IOKit read cannot pile up work and reply blocks (A4). The app's
/// XPCClient times out after 3 s and falls back to sampling in process.
final class MonitorWorkerService: NSObject, RigMonitorWorkerProtocol, @unchecked Sendable {
    private static let maxWaiting = 16
    private static let initialProcessCapacity = 1024
    private static let maxProcessCapacity = 16_384

    private let queue = DispatchQueue(label: "ai.minocorp.rig.monitor-worker.sample", qos: .utility)

    // Guarded by `lock`.
    private let lock = NSLock()
    private var waiting: [@Sendable (Data?) -> Void] = []

    // Touched only on `queue`.
    private var previousMetrics: RigRawMetrics?
    private var previousTimestamp: TimeInterval = 0
    private var previousProcessCPUTimes: [Int32: UInt64] = [:]
    private var processCapacity = MonitorWorkerService.initialProcessCapacity

    func sampleMetrics(reply: @escaping @Sendable (Data?) -> Void) {
        let (startNow, accepted) = lock.withLock { () -> (Bool, Bool) in
            guard waiting.count < Self.maxWaiting else { return (false, false) }
            waiting.append(reply)
            return (waiting.count == 1, true)
        }
        guard accepted else {
            reply(nil)
            return
        }
        guard startNow else { return }
        queue.async {
            let data = self.sampleOnce()
            let replies = self.lock.withLock { () -> [@Sendable (Data?) -> Void] in
                let all = self.waiting
                self.waiting.removeAll()
                return all
            }
            for reply in replies {
                reply(data)
            }
        }
    }

    private func sampleOnce() -> Data? {
        var current = RigRawMetrics()
        guard RigReadSystemMetrics(&current) else { return nil }

        let now = ProcessInfo.processInfo.systemUptime
        let dt = previousTimestamp > 0 ? max(0.25, now - previousTimestamp) : 2.0
        var cpuPercent: Double = 0
        var rxPerSec: UInt64 = 0
        var txPerSec: UInt64 = 0
        var diskReadPerSec: UInt64 = 0
        var diskWritePerSec: UInt64 = 0

        if let prev = previousMetrics {
            // Sum in Double: four large deltas must not overflow UInt64.
            let userDelta = Double(Self.delta(prev.cpuUserTicks, current.cpuUserTicks))
            let sysDelta = Double(Self.delta(prev.cpuSystemTicks, current.cpuSystemTicks))
            let idleDelta = Double(Self.delta(prev.cpuIdleTicks, current.cpuIdleTicks))
            let niceDelta = Double(Self.delta(prev.cpuNiceTicks, current.cpuNiceTicks))
            let total = userDelta + sysDelta + idleDelta + niceDelta
            if total > 0 {
                cpuPercent = (userDelta + sysDelta + niceDelta) / total * 100.0
            }
            rxPerSec = Self.rate(prev.netRxBytes, current.netRxBytes, dt)
            txPerSec = Self.rate(prev.netTxBytes, current.netTxBytes, dt)
            diskReadPerSec = Self.rate(prev.diskReadBytes, current.diskReadBytes, dt)
            diskWritePerSec = Self.rate(prev.diskWriteBytes, current.diskWriteBytes, dt)
        }

        previousMetrics = current
        previousTimestamp = now

        let (topCPU, topMem) = sampleTopProcesses(dt: dt)

        // JSON has no NaN or infinity: one bad sensor value used to make every reply nil,
        // which left the app on its in-process sampler for good (A8).
        let payload = SystemMetricsPayload(
            cpuUsagePercent: Self.finite(cpuPercent),
            gpuUsagePercent: Self.finite(current.gpuUsagePercent),
            memoryUsedBytes: current.memoryUsedBytes,
            memoryTotalBytes: current.memoryTotalBytes,
            swapUsedBytes: current.swapUsedBytes,
            diskFreeBytes: current.diskFreeBytes,
            diskTotalBytes: current.diskTotalBytes,
            diskReadBytesPerSec: diskReadPerSec,
            diskWriteBytesPerSec: diskWritePerSec,
            netRxBytesPerSec: rxPerSec,
            netTxBytesPerSec: txPerSec,
            batteryPercent: Int(current.batteryPercent),
            hasBattery: current.hasBattery,
            isCharging: current.isCharging,
            isPluggedIn: current.isPluggedIn,
            batteryCycleCount: Int(current.batteryCycleCount),
            batteryHealthPercent: Self.finite(current.batteryHealthPercent),
            batteryWatts: Self.finite(current.batteryWatts),
            batteryTemperatureC: Self.finite(current.batteryTemperatureC),
            batteryTimeRemainingMinutes: Int(current.batteryTimeRemainingMinutes),
            cpuTemperatureC: Self.finite(current.cpuTemperatureC),
            gpuTemperatureC: Self.finite(current.gpuTemperatureC),
            systemPowerWatts: Self.finite(current.systemPowerWatts),
            fanRPM: Int(current.fanRPM),
            topCPUProcesses: topCPU,
            topMemoryProcesses: topMem
        )
        return try? JSONEncoder().encode(payload)
    }

    /// Reads the process list, growing the buffer while it comes back full: the list used
    /// to stop at 1024 processes without saying so (A8).
    private func readProcesses() -> [RigProcessSample] {
        while true {
            let capacity = processCapacity
            var buffer = Array(repeating: RigProcessSample(), count: capacity)
            let written = Int(RigReadProcesses(&buffer, Int32(clamping: capacity)))
            if written >= capacity, capacity < Self.maxProcessCapacity {
                processCapacity = min(capacity * 2, Self.maxProcessCapacity)
                continue
            }
            return Array(buffer.prefix(max(0, min(written, capacity))))
        }
    }

    private func sampleTopProcesses(dt: TimeInterval) -> ([TopProcessInfo], [TopProcessInfo]) {
        let samples = readProcesses()
        guard !samples.isEmpty else { return ([], []) }

        var nextMap: [Int32: UInt64] = [:]
        nextMap.reserveCapacity(samples.count)
        var infos: [TopProcessInfo] = []
        infos.reserveCapacity(samples.count)

        let dtNs = dt * 1_000_000_000.0
        for s in samples {
            nextMap[s.pid] = s.cpuTimeNs
            let name = withUnsafeBytes(of: s.name) { raw -> String in
                let bytes = raw.prefix { $0 != 0 }
                return String(decoding: bytes, as: UTF8.self)
            }
            var cpuPct = 0.0
            if let prev = previousProcessCPUTimes[s.pid], s.cpuTimeNs >= prev, dtNs > 0 {
                cpuPct = Self.finite((Double(s.cpuTimeNs - prev) / dtNs) * 100.0)
            }
            infos.append(TopProcessInfo(
                pid: s.pid,
                name: name,
                cpuPercent: cpuPct,
                memoryBytes: s.residentBytes
            ))
        }
        previousProcessCPUTimes = nextMap

        let topCPU = Array(infos.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(5))
        let topMem = Array(infos.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(5))
        return (topCPU, topMem)
    }

    private static func finite(_ value: Double) -> Double {
        value.isFinite ? value : 0
    }

    private static func delta(_ previous: UInt64, _ current: UInt64) -> UInt64 {
        current >= previous ? current - previous : 0
    }

    /// Bytes per second; clamped so a huge delta cannot trap the conversion.
    private static func rate(_ previous: UInt64, _ current: UInt64, _ seconds: TimeInterval) -> UInt64 {
        guard current >= previous, seconds > 0 else { return 0 }
        let value = Double(current - previous) / seconds
        guard value.isFinite, value > 0 else { return 0 }
        return value >= 18_446_744_073_709_549_568.0 ? UInt64.max : UInt64(value)
    }
}

final class MonitorWorkerDelegate: NSObject, NSXPCListenerDelegate {
    private let service = MonitorWorkerService()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: RigMonitorWorkerProtocol.self)
        newConnection.exportedObject = service
        newConnection.resume()
        return true
    }
}

let delegate = MonitorWorkerDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
