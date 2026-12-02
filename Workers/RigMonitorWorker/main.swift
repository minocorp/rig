import Foundation
import RigIPC
import PlatformCBridge

final class MonitorWorkerService: NSObject, RigMonitorWorkerProtocol, @unchecked Sendable {
    private let queue = DispatchQueue(label: "ai.minocorp.rig.monitor-worker.sample", qos: .utility)
    private var previousMetrics: RigRawMetrics?
    private var previousTimestamp: TimeInterval = 0
    private var previousProcessCPUTimes: [Int32: UInt64] = [:]

    func sampleMetrics(reply: @escaping @Sendable (Data?) -> Void) {
        queue.async {
            var current = RigRawMetrics()
            guard RigReadSystemMetrics(&current) else {
                reply(nil)
                return
            }

            let now = Date.timeIntervalSinceReferenceDate
            let dt = self.previousTimestamp > 0 ? max(0.25, now - self.previousTimestamp) : 2.0
            var cpuPercent: Double = 0
            var rxPerSec: UInt64 = 0
            var txPerSec: UInt64 = 0
            var diskReadPerSec: UInt64 = 0
            var diskWritePerSec: UInt64 = 0

            if let prev = self.previousMetrics {
                let userDelta = current.cpuUserTicks >= prev.cpuUserTicks ? current.cpuUserTicks - prev.cpuUserTicks : 0
                let sysDelta = current.cpuSystemTicks >= prev.cpuSystemTicks ? current.cpuSystemTicks - prev.cpuSystemTicks : 0
                let idleDelta = current.cpuIdleTicks >= prev.cpuIdleTicks ? current.cpuIdleTicks - prev.cpuIdleTicks : 0
                let niceDelta = current.cpuNiceTicks >= prev.cpuNiceTicks ? current.cpuNiceTicks - prev.cpuNiceTicks : 0
                let total = userDelta + sysDelta + idleDelta + niceDelta
                if total > 0 {
                    cpuPercent = (Double(userDelta + sysDelta + niceDelta) / Double(total)) * 100.0
                }
                if current.netRxBytes >= prev.netRxBytes {
                    rxPerSec = UInt64(Double(current.netRxBytes - prev.netRxBytes) / dt)
                }
                if current.netTxBytes >= prev.netTxBytes {
                    txPerSec = UInt64(Double(current.netTxBytes - prev.netTxBytes) / dt)
                }
                if current.diskReadBytes >= prev.diskReadBytes {
                    diskReadPerSec = UInt64(Double(current.diskReadBytes - prev.diskReadBytes) / dt)
                }
                if current.diskWriteBytes >= prev.diskWriteBytes {
                    diskWritePerSec = UInt64(Double(current.diskWriteBytes - prev.diskWriteBytes) / dt)
                }
            }

            self.previousMetrics = current
            self.previousTimestamp = now

            let (topCPU, topMem) = self.sampleTopProcesses(dt: dt)

            let payload = SystemMetricsPayload(
                cpuUsagePercent: cpuPercent,
                gpuUsagePercent: current.gpuUsagePercent,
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
                batteryHealthPercent: current.batteryHealthPercent,
                batteryWatts: current.batteryWatts,
                batteryTemperatureC: current.batteryTemperatureC,
                batteryTimeRemainingMinutes: Int(current.batteryTimeRemainingMinutes),
                cpuTemperatureC: current.cpuTemperatureC,
                gpuTemperatureC: current.gpuTemperatureC,
                systemPowerWatts: current.systemPowerWatts,
                fanRPM: Int(current.fanRPM),
                topCPUProcesses: topCPU,
                topMemoryProcesses: topMem
            )
            reply(try? JSONEncoder().encode(payload))
        }
    }

    private func sampleTopProcesses(dt: TimeInterval) -> ([TopProcessInfo], [TopProcessInfo]) {
        var buffer = Array(repeating: RigProcessSample(), count: 1024)
        let count = Int(RigReadProcesses(&buffer, Int32(buffer.count)))
        guard count > 0 else { return ([], []) }

        var nextMap: [Int32: UInt64] = [:]
        nextMap.reserveCapacity(count)
        var infos: [TopProcessInfo] = []
        infos.reserveCapacity(count)

        let dtNs = dt * 1_000_000_000.0
        for i in 0..<count {
            let s = buffer[i]
            nextMap[s.pid] = s.cpuTimeNs
            let name = withUnsafeBytes(of: s.name) { raw -> String in
                let bytes = raw.prefix { $0 != 0 }
                return String(decoding: bytes, as: UTF8.self)
            }
            var cpuPct = 0.0
            if let prev = previousProcessCPUTimes[s.pid], s.cpuTimeNs >= prev, dtNs > 0 {
                cpuPct = (Double(s.cpuTimeNs - prev) / dtNs) * 100.0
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
