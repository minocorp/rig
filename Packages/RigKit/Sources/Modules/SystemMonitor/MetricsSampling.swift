import CoreKit
import Foundation
import PlatformCBridge
import RigIPC
import Synchronization

/// Arithmetic shared by the in-process sampler. It never traps: counter deltas are checked,
/// sums are done in floating point and conversions clamp.
enum MetricsMath {
    /// Seconds since the previous sample; 2 s for the first one, at least 0.25 s.
    static func elapsed(now: TimeInterval, previous: TimeInterval) -> TimeInterval {
        guard previous > 0, now.isFinite, previous.isFinite else { return 2.0 }
        return max(0.25, now - previous)
    }

    static func delta(_ previous: UInt64, _ current: UInt64) -> UInt64 {
        current >= previous ? current - previous : 0
    }

    /// Busy share of CPU ticks between two samples, 0–100.
    static func cpuPercent(previous: RigRawMetrics, current: RigRawMetrics) -> Double {
        let user = Double(delta(previous.cpuUserTicks, current.cpuUserTicks))
        let system = Double(delta(previous.cpuSystemTicks, current.cpuSystemTicks))
        let idle = Double(delta(previous.cpuIdleTicks, current.cpuIdleTicks))
        let nice = Double(delta(previous.cpuNiceTicks, current.cpuNiceTicks))
        let total = user + system + idle + nice
        guard total > 0 else { return 0 }
        return ((user + system + nice) / total * 100).clamped(to: 0...100, nanDefault: 0)
    }

    /// Bytes per second between two counter readings; 0 if the counter went backwards.
    static func rate(from previous: UInt64, to current: UInt64, over seconds: TimeInterval) -> UInt64 {
        guard current >= previous, seconds > 0, seconds.isFinite else { return 0 }
        return UInt64(clamping: Double(current - previous) / seconds, nanDefault: 0)
    }
}

/// The process list is read into a fixed buffer. A full buffer may mean the list was cut
/// short (it was capped at 1024, A8), so the sampler reads again with a bigger one.
enum ProcessListCapacity {
    static let initial = 1024
    static let maximum = 16_384

    /// A bigger capacity to read again with, or nil when the list fit (or the cap is hit).
    static func grown(after written: Int, capacity: Int) -> Int? {
        guard written >= capacity, capacity < maximum else { return nil }
        return min(capacity * 2, maximum)
    }

    static func read(capacity: inout Int) -> [RigProcessSample] {
        while true {
            var buffer = Array(repeating: RigProcessSample(), count: capacity)
            let written = Int(RigReadProcesses(&buffer, Int32(clamping: capacity)))
            if let bigger = grown(after: written, capacity: capacity) {
                capacity = bigger
                continue
            }
            return Array(buffer.prefix(max(0, min(written, buffer.count))))
        }
    }
}

enum TopProcesses {
    static let count = 5

    static func rank(
        _ samples: [RigProcessSample],
        previousCPUTimes: [Int32: UInt64],
        elapsed: TimeInterval
    ) -> (cpu: [TopProcessInfo], memory: [TopProcessInfo], cpuTimes: [Int32: UInt64]) {
        var cpuTimes: [Int32: UInt64] = [:]
        cpuTimes.reserveCapacity(samples.count)
        var infos: [TopProcessInfo] = []
        infos.reserveCapacity(samples.count)
        let elapsedNs = elapsed * 1_000_000_000.0
        for sample in samples {
            cpuTimes[sample.pid] = sample.cpuTimeNs
            let name = withUnsafeBytes(of: sample.name) { raw -> String in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            var cpuPercent = 0.0
            if let previous = previousCPUTimes[sample.pid], sample.cpuTimeNs >= previous, elapsedNs > 0 {
                cpuPercent = (Double(sample.cpuTimeNs - previous) / elapsedNs * 100).finiteOr(0)
            }
            infos.append(TopProcessInfo(pid: sample.pid, name: name, cpuPercent: cpuPercent, memoryBytes: sample.residentBytes))
        }
        let topCPU = Array(infos.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(count))
        let topMemory = Array(infos.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(count))
        return (topCPU, topMemory, cpuTimes)
    }
}

/// Samples metrics in this process when the monitor worker does not answer (A4). It runs on
/// the module's work queue through `rt.blocking`; the state is behind a mutex so a sample
/// from an old runtime generation cannot race a new one.
final class LocalMetricsSampler: Sendable {
    private struct State {
        var previousRaw: RigRawMetrics?
        var previousTime: TimeInterval = 0
        var previousCPUTimes: [Int32: UInt64] = [:]
        var processCapacity = ProcessListCapacity.initial
    }

    private let state = Mutex(State())

    init() {}

    func sample() -> SystemMetricsPayload? {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        var current = RigRawMetrics()
        guard RigReadSystemMetrics(&current) else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        return state.withLock { s -> SystemMetricsPayload in
            let dt = MetricsMath.elapsed(now: now, previous: s.previousTime)
            var cpu = 0.0
            var rx: UInt64 = 0
            var tx: UInt64 = 0
            var diskRead: UInt64 = 0
            var diskWrite: UInt64 = 0
            if let previous = s.previousRaw {
                cpu = MetricsMath.cpuPercent(previous: previous, current: current)
                rx = MetricsMath.rate(from: previous.netRxBytes, to: current.netRxBytes, over: dt)
                tx = MetricsMath.rate(from: previous.netTxBytes, to: current.netTxBytes, over: dt)
                diskRead = MetricsMath.rate(from: previous.diskReadBytes, to: current.diskReadBytes, over: dt)
                diskWrite = MetricsMath.rate(from: previous.diskWriteBytes, to: current.diskWriteBytes, over: dt)
            }
            s.previousRaw = current
            s.previousTime = now

            let processes = ProcessListCapacity.read(capacity: &s.processCapacity)
            let top = TopProcesses.rank(processes, previousCPUTimes: s.previousCPUTimes, elapsed: dt)
            s.previousCPUTimes = top.cpuTimes

            return SystemMetricsPayload(
                cpuUsagePercent: cpu,
                gpuUsagePercent: current.gpuUsagePercent,
                memoryUsedBytes: current.memoryUsedBytes,
                memoryTotalBytes: current.memoryTotalBytes,
                swapUsedBytes: current.swapUsedBytes,
                diskFreeBytes: current.diskFreeBytes,
                diskTotalBytes: current.diskTotalBytes,
                diskReadBytesPerSec: diskRead,
                diskWriteBytesPerSec: diskWrite,
                netRxBytesPerSec: rx,
                netTxBytesPerSec: tx,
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
                topCPUProcesses: top.cpu,
                topMemoryProcesses: top.memory
            ).sanitized()
        }
    }
}

extension SystemMetricsPayload {
    /// Non-finite sensor values become 0 and percentages are kept in 0–100, so drawing
    /// code that rounds them to Int cannot trap.
    func sanitized() -> SystemMetricsPayload {
        var copy = self
        copy.cpuUsagePercent = cpuUsagePercent.clamped(to: 0...100, nanDefault: 0)
        copy.gpuUsagePercent = gpuUsagePercent.clamped(to: 0...100, nanDefault: 0)
        copy.batteryPercent = batteryPercent.clamped(to: 0...100)
        copy.batteryHealthPercent = batteryHealthPercent.finiteOr(0)
        copy.batteryWatts = batteryWatts.finiteOr(0)
        copy.batteryTemperatureC = batteryTemperatureC.finiteOr(0)
        copy.cpuTemperatureC = cpuTemperatureC.finiteOr(0)
        copy.gpuTemperatureC = gpuTemperatureC.finiteOr(0)
        copy.systemPowerWatts = systemPowerWatts.finiteOr(0)
        copy.topCPUProcesses = topCPUProcesses.map(Self.sanitized)
        copy.topMemoryProcesses = topMemoryProcesses.map(Self.sanitized)
        return copy
    }

    private static func sanitized(_ info: TopProcessInfo) -> TopProcessInfo {
        var copy = info
        copy.cpuPercent = info.cpuPercent.finiteOr(0)
        return copy
    }

    /// The worker's reply. nil for no data or data that does not decode.
    static func decodeWorkerReply(_ data: Data?) -> SystemMetricsPayload? {
        guard let data, let payload = try? JSONDecoder().decode(SystemMetricsPayload.self, from: data) else { return nil }
        return payload.sanitized()
    }
}

/// The CPU runner's tick interval follows CPU load. The timer is made again only when the
/// interval moves by a visible step, not on every sample (A8: it was rebuilt every sample).
enum RunnerCadence {
    static let step: TimeInterval = 0.04

    static func interval(cpuPercent: Double) -> TimeInterval {
        let cpu = cpuPercent.clamped(to: 5...100, nanDefault: 5)
        return max(0.08, 0.52 - (cpu / 100.0) * 0.42)
    }

    static func needsReschedule(current: TimeInterval?, next: TimeInterval) -> Bool {
        guard let current else { return true }
        return abs(current - next) >= step
    }
}

/// The user's custom metrics file (A7). Read off the main actor; files that are not
/// regular (a FIFO would block the read forever) or larger than 1 MiB are not read.
enum CustomMetricsSource {
    static let maxBytes = 1 << 20
    static let maxCards = 64

    static func fileURL(forPath path: String) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
    }

    static func read(_ url: URL) -> [CustomMetricCard] {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        let resolved = url.resolvingSymlinksInPath()
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              (values.fileSize ?? 0) <= maxBytes,
              let data = try? Data(contentsOf: resolved) else {
            return []
        }
        return decode(data)
    }

    /// An array of `{label, value}` objects, or an object of label to value.
    static func decode(_ data: Data) -> [CustomMetricCard] {
        let decoder = JSONDecoder()
        if let cards = try? decoder.decode([CustomMetricCard].self, from: data) {
            return Array(cards.prefix(maxCards))
        }
        if let dict = try? decoder.decode([String: String].self, from: data) {
            return dict.keys.sorted().prefix(maxCards).map { CustomMetricCard(label: $0, value: dict[$0] ?? "") }
        }
        return []
    }
}
