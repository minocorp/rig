import CoreKit
import Foundation
import PlatformCBridge
import RigIPC
import Testing
@testable import SystemMonitor

@Suite("SystemMonitorConfig (A6)")
struct SystemMonitorConfigTests {
    @Test func outOfRangeIntervalFallsBackToTwoSeconds() {
        for raw in [1e30, -1, 0, 4, 2.5, 3600] {
            var config = SystemMonitorConfig()
            config.pollIntervalSeconds = raw
            #expect(config.sanitized().pollIntervalSeconds == 2)
        }
        for allowed in SystemMonitorConfig.allowedIntervals {
            var config = SystemMonitorConfig()
            config.pollIntervalSeconds = allowed
            #expect(config.sanitized().pollIntervalSeconds == allowed)
            #expect(config.pollIntervalChoice == Int(allowed))
        }
    }

    @Test func pickerValueNeverTraps() {
        var config = SystemMonitorConfig()
        config.pollIntervalSeconds = .nan
        #expect(config.pollIntervalChoice == 2)
        config.pollIntervalSeconds = 1e300
        #expect(config.pollIntervalChoice == 5)
    }

    @Test func handEditedValuesDecodeLeniently() {
        let stored: [String: JSONValue] = [
            "pollIntervalSeconds": .number(1e30),
            "widgetGPU": .bool(true),
            "showRunner": .string("yes")
        ]
        let config = LenientConfigDecoder.decode(SystemMonitorConfig.self, from: stored, default: SystemMonitorConfig()).sanitized()
        #expect(config.pollIntervalSeconds == 2)
        #expect(config.widgetGPU)
        #expect(config.showRunner)
        #expect(config.widgets.showGPU)
    }

    @Test func storedKeysAreUnchanged() throws {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SystemMonitorConfig())) as? [String: Any]
        #expect(object.map { Set($0.keys) } == [
            "showInMenuBar", "widgetCPU", "widgetGPU", "widgetRAM", "widgetNetwork", "widgetTemp",
            "widgetBattery", "showRunner", "pollIntervalSeconds", "customMetricsPath"
        ])
    }
}

@Suite("MetricsMath")
struct MetricsMathTests {
    @Test func ratesAreBytesPerSecondAndNeverTrap() {
        #expect(MetricsMath.rate(from: 1000, to: 3000, over: 2) == 1000)
        #expect(MetricsMath.rate(from: 3000, to: 1000, over: 2) == 0)
        #expect(MetricsMath.rate(from: 0, to: 10, over: 0) == 0)
        #expect(MetricsMath.rate(from: 0, to: 10, over: .nan) == 0)
        #expect(MetricsMath.rate(from: 0, to: .max, over: 0.25) == .max)
    }

    @Test func cpuShareSurvivesHugeTickDeltas() {
        var previous = RigRawMetrics()
        var current = RigRawMetrics()
        current.cpuUserTicks = .max
        current.cpuSystemTicks = .max
        current.cpuIdleTicks = .max
        current.cpuNiceTicks = 0
        let share = MetricsMath.cpuPercent(previous: previous, current: current)
        #expect(abs(share - 200.0 / 3.0) < 0.001)
        previous.cpuIdleTicks = 10
        current = previous
        #expect(MetricsMath.cpuPercent(previous: previous, current: current) == 0)
    }

    @Test func elapsedTimeIsBoundedBelow() {
        #expect(MetricsMath.elapsed(now: 10, previous: 0) == 2)
        #expect(MetricsMath.elapsed(now: 10, previous: 9.99) == 0.25)
        #expect(MetricsMath.elapsed(now: 12, previous: 10) == 2)
        #expect(MetricsMath.elapsed(now: .nan, previous: 10) == 2)
    }
}

@Suite("ProcessListCapacity (A8)")
struct ProcessListCapacityTests {
    @Test func aFullBufferIsReadAgainWithMoreRoom() {
        #expect(ProcessListCapacity.grown(after: 1024, capacity: 1024) == 2048)
        #expect(ProcessListCapacity.grown(after: 1023, capacity: 1024) == nil)
        #expect(ProcessListCapacity.grown(after: 0, capacity: 1024) == nil)
    }

    @Test func growthStopsAtTheCap() {
        #expect(ProcessListCapacity.grown(after: 12_000, capacity: 12_000) == ProcessListCapacity.maximum)
        #expect(ProcessListCapacity.grown(after: ProcessListCapacity.maximum, capacity: ProcessListCapacity.maximum) == nil)
    }

    @Test func topProcessesRankByCPUAndMemory() {
        func sample(_ pid: Int32, cpu: UInt64, memory: UInt64) -> RigProcessSample {
            var s = RigProcessSample()
            s.pid = pid
            s.cpuTimeNs = cpu
            s.residentBytes = memory
            return s
        }
        let previous: [Int32: UInt64] = [1: 0, 2: 0, 3: 500]
        let samples = [sample(1, cpu: 1_000_000_000, memory: 10), sample(2, cpu: 0, memory: 30), sample(3, cpu: 100, memory: 20), sample(3, cpu: 100, memory: 20)]
        let ranked = TopProcesses.rank(samples, previousCPUTimes: previous, elapsed: 1)
        #expect(ranked.cpu.first?.pid == 1)
        #expect(ranked.cpu.first.map { abs($0.cpuPercent - 100) < 0.001 } == true)
        #expect(ranked.memory.first?.pid == 2)
        #expect(ranked.cpuTimes[3] == 100)
    }
}

@Suite("RunnerCadence (A8)")
struct RunnerCadenceTests {
    @Test func intervalFollowsLoadWithinBounds() {
        #expect(abs(RunnerCadence.interval(cpuPercent: 0) - 0.499) < 0.001)
        #expect(abs(RunnerCadence.interval(cpuPercent: 100) - 0.1) < 0.001)
        #expect(RunnerCadence.interval(cpuPercent: .nan) == RunnerCadence.interval(cpuPercent: 5))
        #expect(RunnerCadence.interval(cpuPercent: 1e9) == RunnerCadence.interval(cpuPercent: 100))
    }

    @Test func timerIsRebuiltOnlyForAVisibleChange() {
        let base = RunnerCadence.interval(cpuPercent: 40)
        #expect(RunnerCadence.needsReschedule(current: nil, next: base))
        #expect(!RunnerCadence.needsReschedule(current: base, next: RunnerCadence.interval(cpuPercent: 42)))
        #expect(RunnerCadence.needsReschedule(current: base, next: RunnerCadence.interval(cpuPercent: 60)))
    }
}

@Suite("CustomMetricsSource (A7, A8)")
struct CustomMetricsSourceTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rig-metrics-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func decodesAnArrayOrAnObject() {
        let array = Data(#"[{"label":"Build","value":"green"},{"label":"Build","value":"red"}]"#.utf8)
        #expect(CustomMetricsSource.decode(array).map(\.value) == ["green", "red"])
        let object = Data(#"{"b":"2","a":"1"}"#.utf8)
        #expect(CustomMetricsSource.decode(object).map(\.label) == ["a", "b"])
        #expect(CustomMetricsSource.decode(Data("not json".utf8)).isEmpty)
    }

    @Test func cardCountIsCapped() throws {
        let many = (0..<500).map { CustomMetricCard(label: "m\($0)", value: "\($0)") }
        let data = try JSONEncoder().encode(many)
        #expect(CustomMetricsSource.decode(data).count == CustomMetricsSource.maxCards)
    }

    @Test func pathsExpandTildeAndEmptyMeansNone() {
        #expect(CustomMetricsSource.fileURL(forPath: "  ") == nil)
        #expect(CustomMetricsSource.fileURL(forPath: "~/x.json")?.path.hasPrefix("~") == false)
    }

    @Test func readsOnlyRegularFilesOfBoundedSize() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let good = folder.appendingPathComponent("metrics.json")
        try Data(#"{"a":"1"}"#.utf8).write(to: good)
        #expect(CustomMetricsSource.read(good).map(\.label) == ["a"])

        let link = folder.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: good)
        #expect(CustomMetricsSource.read(link).map(\.label) == ["a"])

        #expect(CustomMetricsSource.read(folder).isEmpty)
        #expect(CustomMetricsSource.read(folder.appendingPathComponent("missing.json")).isEmpty)

        let fifo = folder.appendingPathComponent("fifo.json")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        #expect(CustomMetricsSource.read(fifo).isEmpty)

        let big = folder.appendingPathComponent("big.json")
        try Data(repeating: 0x20, count: CustomMetricsSource.maxBytes + 1).write(to: big)
        #expect(CustomMetricsSource.read(big).isEmpty)
    }
}

@Suite("SystemMetricsPayload sanitizing")
struct MetricsPayloadTests {
    @Test func nonFiniteAndOutOfRangeValuesAreCleaned() {
        var payload = SystemMetricsPayload()
        payload.cpuUsagePercent = .nan
        payload.gpuUsagePercent = 250
        payload.batteryPercent = -4
        payload.cpuTemperatureC = .infinity
        payload.topCPUProcesses = [TopProcessInfo(pid: 1, name: "x", cpuPercent: .nan, memoryBytes: 1)]
        let clean = payload.sanitized()
        #expect(clean.cpuUsagePercent == 0)
        #expect(clean.gpuUsagePercent == 100)
        #expect(clean.batteryPercent == 0)
        #expect(clean.cpuTemperatureC == 0)
        #expect(clean.topCPUProcesses.first?.cpuPercent == 0)
    }

    @Test func workerRepliesThatDoNotDecodeAreNil() throws {
        #expect(SystemMetricsPayload.decodeWorkerReply(nil) == nil)
        #expect(SystemMetricsPayload.decodeWorkerReply(Data("{}".utf8)) == nil)
        var payload = SystemMetricsPayload()
        payload.cpuUsagePercent = 42
        let data = try JSONEncoder().encode(payload)
        #expect(SystemMetricsPayload.decodeWorkerReply(data)?.cpuUsagePercent == 42)
    }
}
