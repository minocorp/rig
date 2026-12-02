import Foundation
import CoreKit
import PlatformCBridge

final class MonitorWorkerService: NSObject, RigMonitorWorkerProtocol, @unchecked Sendable {
    private let queue = DispatchQueue(label: "ai.minocorp.rig.monitor-worker.sample", qos: .utility)
    private var previousMetrics: RigRawMetrics?
    private var previousTimestamp: TimeInterval = 0

    func sampleMetrics(reply: @escaping @Sendable (Data?) -> Void) {
        queue.async {
            var current = RigRawMetrics()
            guard RigReadSystemMetrics(&current) else {
                reply(nil)
                return
            }

            let now = Date.timeIntervalSinceReferenceDate
            var cpuPercent: Double = 0
            var rxPerSec: UInt64 = 0
            var txPerSec: UInt64 = 0

            if let prev = self.previousMetrics {
                let dt = max(0.25, now - self.previousTimestamp)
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
            }

            self.previousMetrics = current
            self.previousTimestamp = now

            let payload = SystemMetricsPayload(
                cpuUsagePercent: cpuPercent,
                memoryUsedBytes: current.memoryUsedBytes,
                memoryTotalBytes: current.memoryTotalBytes,
                diskFreeBytes: current.diskFreeBytes,
                diskTotalBytes: current.diskTotalBytes,
                netRxBytesPerSec: rxPerSec,
                netTxBytesPerSec: txPerSec,
                batteryPercent: Int(current.batteryPercent),
                hasBattery: current.hasBattery,
                isCharging: current.isCharging
            )
            let data = try? JSONEncoder().encode(payload)
            reply(data)
        }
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
