import AppKit
import CoreKit
import CoreUI
import Observation
import PlatformCBridge
import RigIPC
import SwiftUI
import UniformTypeIdentifiers

public struct CustomMetricCard: Codable, Identifiable, Equatable, Sendable {
    public var id: String { label }
    public var label: String
    public var value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

public struct MonitorWidgetSelection: Equatable, Sendable {
    public var showCPU: Bool = true
    public var showGPU: Bool = false
    public var showRAM: Bool = true
    public var showNetwork: Bool = false
    public var showTemp: Bool = false
    public var showBattery: Bool = false
    public var showRunner: Bool = true

    public init(
        showCPU: Bool = true,
        showGPU: Bool = false,
        showRAM: Bool = true,
        showNetwork: Bool = false,
        showTemp: Bool = false,
        showBattery: Bool = false,
        showRunner: Bool = true
    ) {
        self.showCPU = showCPU
        self.showGPU = showGPU
        self.showRAM = showRAM
        self.showNetwork = showNetwork
        self.showTemp = showTemp
        self.showBattery = showBattery
        self.showRunner = showRunner
    }

    public var hasAnyReadout: Bool {
        showCPU || showGPU || showRAM || showNetwork || showTemp || showBattery || showRunner
    }
}

/// Fixed-capacity ring buffer for 60-sample sparkline histories.
public struct MetricRingBuffer: Equatable, Sendable {
    public let capacity: Int
    private var storage: [Double] = []

    public init(capacity: Int = 60) {
        self.capacity = max(2, capacity)
        self.storage.reserveCapacity(self.capacity)
    }

    public var values: [Double] { storage }

    public mutating func append(_ value: Double) {
        let clean = value.isFinite ? max(0, value) : 0
        if storage.count >= capacity {
            storage.removeFirst(storage.count - capacity + 1)
        }
        storage.append(clean)
    }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
    }
}

@MainActor
@Observable
public final class SystemMonitorState {
    public var metrics = SystemMetricsPayload()
    public var customCards: [CustomMetricCard] = []
    public var lastUpdated: Date?

    public var cpuHistory = MetricRingBuffer(capacity: 60)
    public var gpuHistory = MetricRingBuffer(capacity: 60)
    public var memoryHistory = MetricRingBuffer(capacity: 60)
    public var netRxHistory = MetricRingBuffer(capacity: 60)
    public var netTxHistory = MetricRingBuffer(capacity: 60)
    public var diskReadHistory = MetricRingBuffer(capacity: 60)
    public var diskWriteHistory = MetricRingBuffer(capacity: 60)

    public func recordSample(_ payload: SystemMetricsPayload) {
        metrics = payload
        lastUpdated = Date()
        cpuHistory.append(min(100, max(0, payload.cpuUsagePercent)))
        gpuHistory.append(min(100, max(0, payload.gpuUsagePercent)))
        memoryHistory.append(min(100, max(0, payload.memoryUsagePercent)))
        netRxHistory.append(Double(payload.netRxBytesPerSec))
        netTxHistory.append(Double(payload.netTxBytesPerSec))
        diskReadHistory.append(Double(payload.diskReadBytesPerSec))
        diskWriteHistory.append(Double(payload.diskWriteBytesPerSec))
    }
}

// MARK: - Formatting Helpers

private enum MonitorFormat {
    static func rateCompact(_ bytesPerSec: UInt64) -> String {
        let v = Double(bytesPerSec)
        if v >= 1_073_741_824 {
            return String(format: "%.1fG", v / 1_073_741_824)
        } else if v >= 1_048_576 {
            let mb = v / 1_048_576
            return mb >= 100 ? String(format: "%.0fM", mb) : String(format: "%.1fM", mb)
        } else if v >= 1024 {
            return String(format: "%.0fK", v / 1024)
        }
        return "\(bytesPerSec)B"
    }

    static func rateDetailed(_ bytesPerSec: UInt64) -> String {
        let v = Double(bytesPerSec)
        if v >= 1_073_741_824 {
            return String(format: "%.2f GB/s", v / 1_073_741_824)
        } else if v >= 1_048_576 {
            return String(format: "%.1f MB/s", v / 1_048_576)
        } else if v >= 1024 {
            return String(format: "%.0f KB/s", v / 1024)
        }
        return "\(bytesPerSec) B/s"
    }

    static func bytesGB(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        if gb >= 100 {
            return String(format: "%.0f GB", gb)
        } else if gb >= 10 {
            return String(format: "%.1f GB", gb)
        }
        return String(format: "%.2f GB", gb)
    }

    static func processMemory(_ bytes: UInt64) -> String {
        let v = Double(bytes)
        if v >= 1_073_741_824 {
            return String(format: "%.2f GB", v / 1_073_741_824)
        }
        return String(format: "%.0f MB", v / 1_048_576)
    }

    static func timeRemaining(_ minutes: Int) -> String {
        guard minutes > 0 else { return "Calculating" }
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 {
            return "\(h)h \(m)m"
        }
        return "\(m)m"
    }
}

// MARK: - Crisp Dynamic-Width Pure AppKit Menu Bar View

private final class MonitorMenuBarView: NSView {
    private var metrics = SystemMetricsPayload()
    private var widgets = MonitorWidgetSelection()
    private var runnerPhase: Int = 0
    private var cachedScale: CGFloat = 2.0

    private static let labelFont = NSFont.systemFont(ofSize: 7.5, weight: .semibold)
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
    private static let dualLineFont = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .medium)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Let NSStatusBarButton handle clicks and highlight state natively.
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBackingScale()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private func updateBackingScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        cachedScale = scale
        layer?.contentsScale = scale
    }

    func requiredWidth(for widgets: MonitorWidgetSelection, metrics: SystemMetricsPayload) -> CGFloat {
        var width: CGFloat = 8 // left + right padding
        var blocks = 0

        func addBlock(_ w: CGFloat) {
            if blocks > 0 { width += 5 }
            width += w
            blocks += 1
        }

        if widgets.showRunner { addBlock(10) }
        if widgets.showCPU { addBlock(30) }
        if widgets.showGPU { addBlock(30) }
        if widgets.showRAM { addBlock(30) }
        if widgets.showNetwork { addBlock(46) }
        if widgets.showTemp { addBlock(28) }
        if widgets.showBattery { addBlock(34) }

        if blocks == 0 {
            return 36
        }
        return ceil(width)
    }

    func update(metrics: SystemMetricsPayload, widgets: MonitorWidgetSelection) -> CGFloat {
        self.metrics = metrics
        self.widgets = widgets
        let w = requiredWidth(for: widgets, metrics: metrics)
        if abs(frame.width - w) > 0.5 {
            frame = NSRect(x: 0, y: 0, width: w, height: 22)
        }
        needsDisplay = true
        return w
    }

    func tickRunner() {
        guard widgets.showRunner else { return }
        runnerPhase = (runnerPhase + 1) % 4
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let primaryColor = NSColor.labelColor
        let secondaryColor = NSColor.labelColor.withAlphaComponent(0.65)

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.labelFont,
            .foregroundColor: secondaryColor
        ]
        let valueAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.valueFont,
            .foregroundColor: primaryColor
        ]
        let dualAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.dualLineFont,
            .foregroundColor: primaryColor
        ]

        var x: CGFloat = 4
        var drawnAny = false

        func advanceSpacing() {
            if drawnAny { x += 5 }
            drawnAny = true
        }

        if widgets.showRunner {
            advanceSpacing()
            let offsets: [CGFloat] = [0, 2.0, 0, -1.5]
            let dy = offsets[runnerPhase % offsets.count]
            let dotRect = NSRect(x: x + 2, y: (bounds.height - 5) / 2 + dy, width: 5, height: 5)
            let path = NSBezierPath(ovalIn: dotRect)
            primaryColor.setFill()
            path.fill()
            x += 10
        }

        if widgets.showCPU {
            advanceSpacing()
            let pct = min(100, max(0, Int(metrics.cpuUsagePercent.rounded())))
            drawStacked(top: "CPU", bottom: "\(pct)%", x: x, width: 30, topAttrs: labelAttrs, bottomAttrs: valueAttrs)
            x += 30
        }

        if widgets.showGPU {
            advanceSpacing()
            let pct = min(100, max(0, Int(metrics.gpuUsagePercent.rounded())))
            drawStacked(top: "GPU", bottom: "\(pct)%", x: x, width: 30, topAttrs: labelAttrs, bottomAttrs: valueAttrs)
            x += 30
        }

        if widgets.showRAM {
            advanceSpacing()
            let pct = min(100, max(0, Int(metrics.memoryUsagePercent.rounded())))
            drawStacked(top: "MEM", bottom: "\(pct)%", x: x, width: 30, topAttrs: labelAttrs, bottomAttrs: valueAttrs)
            x += 30
        }

        if widgets.showNetwork {
            advanceSpacing()
            let rx = "↓\(MonitorFormat.rateCompact(metrics.netRxBytesPerSec))"
            let tx = "↑\(MonitorFormat.rateCompact(metrics.netTxBytesPerSec))"
            drawDualLine(top: rx, bottom: tx, x: x, width: 46, attrs: dualAttrs)
            x += 46
        }

        if widgets.showTemp {
            advanceSpacing()
            let temp = metrics.cpuTemperatureC > 0 ? metrics.cpuTemperatureC : metrics.gpuTemperatureC
            let tempStr = temp > 0 ? String(format: "%.0f°", temp) : "--°"
            drawStacked(top: "TMP", bottom: tempStr, x: x, width: 28, topAttrs: labelAttrs, bottomAttrs: valueAttrs)
            x += 28
        }

        if widgets.showBattery {
            advanceSpacing()
            if metrics.hasBattery {
                let top = metrics.isCharging ? "⚡\(metrics.batteryPercent)%" : "\(metrics.batteryPercent)%"
                let watts = abs(metrics.batteryWatts) > 0.1
                    ? String(format: "%.0fW", abs(metrics.batteryWatts))
                    : (metrics.systemPowerWatts > 0.1 ? String(format: "%.0fW", metrics.systemPowerWatts) : (metrics.isPluggedIn ? "AC" : "BAT"))
                drawStacked(top: top, bottom: watts, x: x, width: 34, topAttrs: labelAttrs, bottomAttrs: valueAttrs)
            } else {
                let watts = metrics.systemPowerWatts > 0.1 ? String(format: "%.0fW", metrics.systemPowerWatts) : "--W"
                drawStacked(top: "PWR", bottom: watts, x: x, width: 34, topAttrs: labelAttrs, bottomAttrs: valueAttrs)
            }
            x += 34
        }

        if !drawnAny {
            let pct = min(100, max(0, Int(metrics.cpuUsagePercent.rounded())))
            drawStacked(top: "CPU", bottom: "\(pct)%", x: 3, width: 30, topAttrs: labelAttrs, bottomAttrs: valueAttrs)
        }
    }

    private func drawStacked(
        top: String,
        bottom: String,
        x: CGFloat,
        width: CGFloat,
        topAttrs: [NSAttributedString.Key: Any],
        bottomAttrs: [NSAttributedString.Key: Any]
    ) {
        let topNS = top as NSString
        let bottomNS = bottom as NSString
        let topSize = topNS.size(withAttributes: topAttrs)
        let bottomSize = bottomNS.size(withAttributes: bottomAttrs)

        let topX = x + max(0, (width - topSize.width) / 2)
        let bottomX = x + max(0, (width - bottomSize.width) / 2)

        topNS.draw(at: NSPoint(x: topX, y: 11.5), withAttributes: topAttrs)
        bottomNS.draw(at: NSPoint(x: bottomX, y: 1.5), withAttributes: bottomAttrs)
    }

    private func drawDualLine(
        top: String,
        bottom: String,
        x: CGFloat,
        width: CGFloat,
        attrs: [NSAttributedString.Key: Any]
    ) {
        let topNS = top as NSString
        let bottomNS = bottom as NSString
        let topSize = topNS.size(withAttributes: attrs)
        let bottomSize = bottomNS.size(withAttributes: attrs)

        let topX = x + max(0, width - topSize.width)
        let bottomX = x + max(0, width - bottomSize.width)

        topNS.draw(at: NSPoint(x: topX, y: 10.5), withAttributes: attrs)
        bottomNS.draw(at: NSPoint(x: bottomX, y: 1.0), withAttributes: attrs)
    }
}

// MARK: - XPC Client & Background Local Fallback Sampler

private final class MonitorXPCClient: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    func sample(completion: @escaping @Sendable (SystemMetricsPayload?) -> Void) {
        let conn = getOrCreateConnection()
        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in
            completion(nil)
        }) as? RigMonitorWorkerProtocol else {
            completion(nil)
            return
        }
        proxy.sampleMetrics { data in
            let payload = data.flatMap { try? JSONDecoder().decode(SystemMetricsPayload.self, from: $0) }
            completion(payload)
        }
    }

    func invalidate() {
        lock.lock()
        let conn = connection
        connection = nil
        lock.unlock()
        conn?.invalidate()
    }

    private func getOrCreateConnection() -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }
        if let connection {
            return connection
        }
        let conn = NSXPCConnection(serviceName: RigXPCServiceName.monitorWorker)
        conn.remoteObjectInterface = NSXPCInterface(with: RigMonitorWorkerProtocol.self)
        conn.invalidationHandler = { [weak self] in
            self?.clearConnection()
        }
        conn.resume()
        connection = conn
        return conn
    }

    private func clearConnection() {
        lock.lock()
        connection = nil
        lock.unlock()
    }
}

private final class LocalMetricsFallbackSampler: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ai.minocorp.rig.monitor.local-fallback", qos: .utility)
    private var previousRaw: RigRawMetrics?
    private var previousTime: TimeInterval = 0
    private var previousProcessCPUTimes: [Int32: UInt64] = [:]

    func sample(completion: @escaping @Sendable (SystemMetricsPayload?) -> Void) {
        queue.async {
            var current = RigRawMetrics()
            guard RigReadSystemMetrics(&current) else {
                completion(nil)
                return
            }

            let now = Date.timeIntervalSinceReferenceDate
            let dt = self.previousTime > 0 ? max(0.25, now - self.previousTime) : 2.0
            var cpuPercent: Double = 0
            var rxPerSec: UInt64 = 0
            var txPerSec: UInt64 = 0
            var diskReadPerSec: UInt64 = 0
            var diskWritePerSec: UInt64 = 0

            if let prev = self.previousRaw {
                let u = current.cpuUserTicks >= prev.cpuUserTicks ? current.cpuUserTicks - prev.cpuUserTicks : 0
                let s = current.cpuSystemTicks >= prev.cpuSystemTicks ? current.cpuSystemTicks - prev.cpuSystemTicks : 0
                let i = current.cpuIdleTicks >= prev.cpuIdleTicks ? current.cpuIdleTicks - prev.cpuIdleTicks : 0
                let n = current.cpuNiceTicks >= prev.cpuNiceTicks ? current.cpuNiceTicks - prev.cpuNiceTicks : 0
                let total = u + s + i + n
                if total > 0 {
                    cpuPercent = (Double(u + s + n) / Double(total)) * 100.0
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

            self.previousRaw = current
            self.previousTime = now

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
            completion(payload)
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
        for idx in 0..<count {
            let s = buffer[idx]
            nextMap[s.pid] = s.cpuTimeNs
            let procName = withUnsafeBytes(of: s.name) { raw -> String in
                let bytes = raw.prefix { $0 != 0 }
                return String(decoding: bytes, as: UTF8.self)
            }
            var cpuPct = 0.0
            if let prev = previousProcessCPUTimes[s.pid], s.cpuTimeNs >= prev, dtNs > 0 {
                cpuPct = (Double(s.cpuTimeNs - prev) / dtNs) * 100.0
            }
            infos.append(TopProcessInfo(
                pid: s.pid,
                name: procName,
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

// MARK: - Module

@MainActor
public final class SystemMonitorModule: UtilityModule {
    public let id = RigModuleID.systemMonitor
    public let name = "System Monitor"
    public let summary = "Live CPU, GPU, memory, disk, network, sensors, battery health, and top processes"
    public let category: ModuleCategory = .systemAndBar
    public let symbolName = "gauge.with.dots.needle.67percent"
    public let keywords = [
        "cpu", "gpu", "ram", "memory", "disk", "network", "temperature",
        "fan", "battery", "power", "watts", "processes", "istat", "stats", "monitor"
    ]
    public let requiredPermissions: Set<SystemPermission> = []
    public let supportsControlCenter = true
    public let defaultControlCenterPinned = true

    public let state = SystemMonitorState()

    private let xpcClient = MonitorXPCClient()
    private let localSampler = LocalMetricsFallbackSampler()
    private let telemetryPopover = FloatingPanelController<SystemTelemetryPopoverView>()

    private var pollTimer: Timer?
    private var runnerTimer: Timer?
    private var statusItem: NSStatusItem?
    private var barView: MonitorMenuBarView?

    private var sleepObservers: [NSObjectProtocol] = []
    private var isAsleep = false

    private var customDirSource: DispatchSourceFileSystemObject?
    private var customDirFD: Int32 = -1
    private var customReloadWorkItem: DispatchWorkItem?
    private var watchedParentPath: String = ""

    private var showInMenuBar: Bool = true
    private var widgets = MonitorWidgetSelection()
    private var pollIntervalSeconds: Double = 2.0
    private var customMetricsPath: String = "~/.config/rig/metrics.json"

    public init() {}

    public func start(context: ModuleContext) async throws {
        loadSettings(from: context.configStore)
        installSleepObservers()
        updateStatusItemVisibility()
        watchCustomMetricsDirectory()
        startPollTimer()
        rescheduleRunnerTimer()
        sampleOnce()
    }

    public func stop() async {
        stopTimers()
        removeSleepObservers()
        stopWatchingCustomMetrics()
        telemetryPopover.hide()
        removeStatusItem()
        xpcClient.invalidate()
    }

    public func reloadConfig(context: ModuleContext) async {
        let prevInterval = pollIntervalSeconds
        let prevCustomPath = customMetricsPath

        loadSettings(from: context.configStore)
        updateStatusItemVisibility()
        updateMenuBarView()

        if abs(prevInterval - pollIntervalSeconds) > 0.01 {
            startPollTimer()
        }
        rescheduleRunnerTimer()

        if prevCustomPath != customMetricsPath {
            watchCustomMetricsDirectory()
        }
    }

    private func loadSettings(from store: ConfigStore) {
        showInMenuBar = store.moduleValue(moduleID: id, key: "showInMenuBar")?.boolValue ?? true
        widgets = MonitorWidgetSelection(
            showCPU: store.moduleValue(moduleID: id, key: "widgetCPU")?.boolValue ?? true,
            showGPU: store.moduleValue(moduleID: id, key: "widgetGPU")?.boolValue ?? false,
            showRAM: store.moduleValue(moduleID: id, key: "widgetRAM")?.boolValue ?? true,
            showNetwork: store.moduleValue(moduleID: id, key: "widgetNetwork")?.boolValue ?? false,
            showTemp: store.moduleValue(moduleID: id, key: "widgetTemp")?.boolValue ?? false,
            showBattery: store.moduleValue(moduleID: id, key: "widgetBattery")?.boolValue ?? false,
            showRunner: store.moduleValue(moduleID: id, key: "showRunner")?.boolValue ?? true
        )
        let rawInterval = store.moduleValue(moduleID: id, key: "pollIntervalSeconds")?.doubleValue ?? 2.0
        pollIntervalSeconds = [1.0, 2.0, 3.0, 5.0].contains(rawInterval) ? rawInterval : 2.0
        customMetricsPath = store.moduleValue(moduleID: id, key: "customMetricsPath")?.stringValue ?? "~/.config/rig/metrics.json"
    }

    // MARK: - Polling & Runner Timers

    private func startPollTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
        guard !isAsleep else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: pollIntervalSeconds, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sampleOnce()
            }
        }
    }

    private func stopTimers() {
        pollTimer?.invalidate()
        pollTimer = nil
        runnerTimer?.invalidate()
        runnerTimer = nil
    }

    private func rescheduleRunnerTimer() {
        runnerTimer?.invalidate()
        runnerTimer = nil
        guard showInMenuBar && widgets.showRunner && !isAsleep else { return }
        let cpu = max(5, min(100, state.metrics.cpuUsagePercent))
        let interval = max(0.08, 0.52 - (cpu / 100.0) * 0.42)
        runnerTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.barView?.tickRunner()
            }
        }
    }

    public func sampleOnce() {
        guard !isAsleep else { return }
        let fallback = self.localSampler
        xpcClient.sample { [weak self] payload in
            if let payload {
                Task { @MainActor [weak self] in
                    self?.applyMetrics(payload)
                }
            } else {
                fallback.sample { [weak self] localPayload in
                    guard let localPayload else { return }
                    Task { @MainActor [weak self] in
                        self?.applyMetrics(localPayload)
                    }
                }
            }
        }
    }

    private func applyMetrics(_ payload: SystemMetricsPayload) {
        state.recordSample(payload)
        updateMenuBarView()
        rescheduleRunnerTimer()
    }

    // MARK: - Status Item & Interactive Telemetry Popover

    private func updateStatusItemVisibility() {
        if showInMenuBar {
            if statusItem == nil {
                let view = MonitorMenuBarView(frame: NSRect(x: 0, y: 0, width: 72, height: 22))
                let width = view.update(metrics: state.metrics, widgets: widgets)
                let item = NSStatusBar.system.statusItem(withLength: width)
                item.autosaveName = "ai.minocorp.rig.monitor.item"
                if let button = item.button {
                    button.target = self
                    button.action = #selector(statusItemClicked(_:))
                    button.toolTip = "System Monitor — Click for live telemetry"
                    view.frame = NSRect(x: 0, y: 0, width: width, height: 22)
                    button.addSubview(view)
                }
                self.statusItem = item
                self.barView = view
            }
            updateMenuBarView()
        } else {
            telemetryPopover.hide()
            removeStatusItem()
        }
    }

    private func updateMenuBarView() {
        guard let barView, let statusItem else { return }
        let requiredWidth = barView.update(metrics: state.metrics, widgets: widgets)
        if abs(statusItem.length - requiredWidth) > 0.5 {
            statusItem.length = requiredWidth
        }
    }

    private func removeStatusItem() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
            self.barView = nil
        }
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        toggleTelemetryPopover()
    }

    public func toggleTelemetryPopover() {
        let view = SystemTelemetryPopoverView(module: self, state: state)
        let height: CGFloat = state.metrics.hasBattery ? 580 : 495
        telemetryPopover.toggle(
            relativeTo: statusItem?.button,
            content: view,
            size: NSSize(width: 392, height: height)
        )
    }

    public func showTelemetryPopover() {
        let view = SystemTelemetryPopoverView(module: self, state: state)
        let height: CGFloat = state.metrics.hasBattery ? 580 : 495
        telemetryPopover.show(
            relativeTo: statusItem?.button,
            content: view,
            size: NSSize(width: 392, height: height),
            autoDismiss: true
        )
    }

    // MARK: - Sleep / Wake Management

    private func installSleepObservers() {
        removeSleepObservers()
        let nc = NSWorkspace.shared.notificationCenter

        let onSleep: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAsleep = true
                self.stopTimers()
            }
        }
        let onWake: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAsleep = false
                self.startPollTimer()
                self.sampleOnce()
                self.rescheduleRunnerTimer()
            }
        }

        sleepObservers = [
            nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: onSleep),
            nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: onSleep),
            nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: onWake),
            nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: onWake)
        ]
    }

    private func removeSleepObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        for obs in sleepObservers {
            nc.removeObserver(obs)
        }
        sleepObservers.removeAll()
    }

    // MARK: - Parent-Directory Custom Metrics Watcher (Survives Atomic Renames & Creation)

    private func watchCustomMetricsDirectory() {
        stopWatchingCustomMetrics()
        let expandedFile = (customMetricsPath as NSString).expandingTildeInPath
        let fileURL = URL(fileURLWithPath: expandedFile)
        let parentURL = fileURL.deletingLastPathComponent()

        // Ensure default ~/.config/rig directory exists so new metrics.json files are caught immediately.
        if customMetricsPath == "~/.config/rig/metrics.json" && !FileManager.default.fileExists(atPath: parentURL.path) {
            try? FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
        }

        loadCustomMetrics(from: expandedFile)

        guard FileManager.default.fileExists(atPath: parentURL.path) else { return }
        let fd = open(parentURL.path, O_EVTONLY)
        guard fd >= 0 else { return }

        customDirFD = fd
        watchedParentPath = parentURL.path

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleCustomMetricsReload(path: expandedFile)
            }
        }
        source.setCancelHandler { [fd] in
            close(fd)
        }
        customDirSource = source
        source.resume()
    }

    private func scheduleCustomMetricsReload(path: String) {
        customReloadWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.loadCustomMetrics(from: path)
            }
        }
        customReloadWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func stopWatchingCustomMetrics() {
        customReloadWorkItem?.cancel()
        customReloadWorkItem = nil
        customDirSource?.cancel()
        customDirSource = nil
        customDirFD = -1
        watchedParentPath = ""
    }

    private func loadCustomMetrics(from path: String) {
        guard FileManager.default.fileExists(atPath: path),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            state.customCards = []
            return
        }
        if let cards = try? JSONDecoder().decode([CustomMetricCard].self, from: data) {
            state.customCards = cards
        } else if let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            state.customCards = dict.keys.sorted().map { CustomMetricCard(label: $0, value: dict[$0] ?? "") }
        } else {
            state.customCards = []
        }
    }

    // MARK: - Views

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(SystemMonitorSettingsView(module: self, state: state, configStore: context.configStore))
    }

    public func makeControlCenterSection(context: ModuleContext) -> AnyView? {
        AnyView(SystemMonitorControlSection(module: self, state: state))
    }
}

// MARK: - Sparkline View

private struct SparklineView: View {
    let values: [Double]
    let secondaryValues: [Double]?
    let color: Color
    let secondaryColor: Color
    let maxValue: Double?

    init(
        values: [Double],
        secondaryValues: [Double]? = nil,
        color: Color,
        secondaryColor: Color = .purple,
        maxValue: Double? = nil
    ) {
        self.values = values
        self.secondaryValues = secondaryValues
        self.color = color
        self.secondaryColor = secondaryColor
        self.maxValue = maxValue
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let resolvedMax = computeMax()

            ZStack {
                if values.count >= 2 {
                    fillPath(series: values, width: w, height: h, peak: resolvedMax)
                        .fill(
                            LinearGradient(
                                colors: [color.opacity(0.28), color.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    linePath(series: values, width: w, height: h, peak: resolvedMax)
                        .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }

                if let secondaryValues, secondaryValues.count >= 2 {
                    linePath(series: secondaryValues, width: w, height: h, peak: resolvedMax)
                        .stroke(secondaryColor.opacity(0.85), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }

    private func computeMax() -> Double {
        if let maxValue { return max(1, maxValue) }
        let p1 = values.max() ?? 0
        let p2 = secondaryValues?.max() ?? 0
        return max(1, max(p1, p2) * 1.15)
    }

    private func linePath(series: [Double], width: CGFloat, height: CGFloat, peak: Double) -> Path {
        var path = Path()
        guard series.count >= 2, width > 0, height > 0 else { return path }
        let stepX = width / CGFloat(max(1, series.count - 1))
        for (idx, val) in series.enumerated() {
            let x = CGFloat(idx) * stepX
            let normalized = min(1, max(0, val / peak))
            let y = height - (CGFloat(normalized) * (height - 3)) - 1.5
            if idx == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }

    private func fillPath(series: [Double], width: CGFloat, height: CGFloat, peak: Double) -> Path {
        var path = linePath(series: series, width: width, height: height, peak: peak)
        guard !path.isEmpty else { return path }
        path.addLine(to: CGPoint(x: width, y: height))
        path.addLine(to: CGPoint(x: 0, y: height))
        path.closeSubpath()
        return path
    }
}

// MARK: - Interactive Telemetry Popover

private struct SystemTelemetryPopoverView: View {
    let module: SystemMonitorModule
    let state: SystemMonitorState
    @State private var processTab: ProcessTab = .cpu

    enum ProcessTab: String, CaseIterable, Identifiable {
        case cpu = "Top CPU"
        case memory = "Top Memory"
        var id: String { rawValue }
    }

    var body: some View {
        let m = state.metrics

        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("System Telemetry")
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                if m.systemPowerWatts > 0.1 {
                    StatusBadge(String(format: "%.1f W", m.systemPowerWatts), color: .orange)
                }
                if m.fanRPM > 0 {
                    StatusBadge("\(m.fanRPM) RPM", color: .cyan)
                }

                Button {
                    module.sampleOnce()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help("Sample Now")

                Button {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help("Open Activity Monitor")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(spacing: 10) {
                    // 2x2 Primary Sparkline Grid
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        sparkCard(
                            title: "CPU",
                            value: String(format: "%.0f%%", min(100, max(0, m.cpuUsagePercent))),
                            detail: m.cpuTemperatureC > 0 ? String(format: "%.0f°C", m.cpuTemperatureC) : "Load",
                            values: state.cpuHistory.values,
                            color: .blue,
                            maxValue: 100
                        )
                        sparkCard(
                            title: "GPU",
                            value: String(format: "%.0f%%", min(100, max(0, m.gpuUsagePercent))),
                            detail: m.gpuTemperatureC > 0 ? String(format: "%.0f°C", m.gpuTemperatureC) : "Active",
                            values: state.gpuHistory.values,
                            color: .purple,
                            maxValue: 100
                        )
                        sparkCard(
                            title: "Memory",
                            value: String(format: "%.0f%%", m.memoryUsagePercent),
                            detail: m.swapUsedBytes > 0
                                ? "\(MonitorFormat.bytesGB(m.memoryUsedBytes)) • Swap \(MonitorFormat.bytesGB(m.swapUsedBytes))"
                                : "\(MonitorFormat.bytesGB(m.memoryUsedBytes)) / \(MonitorFormat.bytesGB(m.memoryTotalBytes))",
                            values: state.memoryHistory.values,
                            color: .green,
                            maxValue: 100
                        )
                        sparkCard(
                            title: "Disk",
                            value: "\(MonitorFormat.bytesGB(m.diskFreeBytes)) free",
                            detail: "R \(MonitorFormat.rateCompact(m.diskReadBytesPerSec)) • W \(MonitorFormat.rateCompact(m.diskWriteBytesPerSec))",
                            values: state.diskReadHistory.values,
                            secondaryValues: state.diskWriteHistory.values,
                            color: .teal,
                            secondaryColor: .orange,
                            maxValue: nil
                        )
                    }

                    // Network Throughput Card
                    telemetryCard {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label("Network", systemImage: "network")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                HStack(spacing: 10) {
                                    Text("↓ \(MonitorFormat.rateDetailed(m.netRxBytesPerSec))")
                                        .font(.caption.weight(.medium).monospacedDigit())
                                        .foregroundStyle(.cyan)
                                    Text("↑ \(MonitorFormat.rateDetailed(m.netTxBytesPerSec))")
                                        .font(.caption.weight(.medium).monospacedDigit())
                                        .foregroundStyle(.pink)
                                }
                            }
                            SparklineView(
                                values: state.netRxHistory.values,
                                secondaryValues: state.netTxHistory.values,
                                color: .cyan,
                                secondaryColor: .pink
                            )
                            .frame(height: 30)
                        }
                    }

                    // Hardware Sensors Strip
                    if m.cpuTemperatureC > 0 || m.gpuTemperatureC > 0 || m.fanRPM > 0 || m.systemPowerWatts > 0 {
                        telemetryCard {
                            HStack(spacing: 0) {
                                sensorCell(label: "CPU Temp", value: m.cpuTemperatureC > 0 ? String(format: "%.1f°C", m.cpuTemperatureC) : "—")
                                Divider().frame(height: 24)
                                sensorCell(label: "GPU Temp", value: m.gpuTemperatureC > 0 ? String(format: "%.1f°C", m.gpuTemperatureC) : "—")
                                Divider().frame(height: 24)
                                sensorCell(label: "Fan", value: m.fanRPM > 0 ? "\(m.fanRPM) RPM" : "0 RPM")
                                Divider().frame(height: 24)
                                sensorCell(label: "Power", value: m.systemPowerWatts > 0 ? String(format: "%.1f W", m.systemPowerWatts) : "—")
                            }
                        }
                    }

                    // Battery Health Card
                    if m.hasBattery {
                        telemetryCard {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label(
                                        "Battery — \(m.batteryPercent)%",
                                        systemImage: m.isCharging ? "battery.100.bolt" : "battery.75"
                                    )
                                    .font(.caption.weight(.semibold))
                                    Spacer()
                                    StatusBadge(
                                        m.isCharging ? "Charging" : (m.isPluggedIn ? "Plugged In" : "On Battery"),
                                        color: m.isCharging ? .green : (m.isPluggedIn ? .blue : .orange)
                                    )
                                }

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(0.1))
                                        Capsule()
                                            .fill(m.batteryPercent <= 20 ? Color.red : (m.isCharging ? Color.green : Color.accentColor))
                                            .frame(width: max(4, geo.size.width * CGFloat(min(100, max(0, m.batteryPercent))) / 100.0))
                                    }
                                }
                                .frame(height: 5)

                                HStack(spacing: 0) {
                                    sensorCell(
                                        label: "Health",
                                        value: m.batteryHealthPercent > 0 ? String(format: "%.0f%%", m.batteryHealthPercent) : "—"
                                    )
                                    Divider().frame(height: 22)
                                    sensorCell(
                                        label: "Cycles",
                                        value: m.batteryCycleCount > 0 ? "\(m.batteryCycleCount)" : "—"
                                    )
                                    Divider().frame(height: 22)
                                    sensorCell(
                                        label: "Power",
                                        value: abs(m.batteryWatts) > 0.05 ? String(format: "%+.1f W", m.batteryWatts) : "0.0 W"
                                    )
                                    Divider().frame(height: 22)
                                    sensorCell(
                                        label: "Temp",
                                        value: m.batteryTemperatureC > 0 ? String(format: "%.1f°C", m.batteryTemperatureC) : "—"
                                    )
                                    Divider().frame(height: 22)
                                    sensorCell(
                                        label: "Time",
                                        value: m.batteryTimeRemainingMinutes > 0 ? MonitorFormat.timeRemaining(m.batteryTimeRemainingMinutes) : (m.isPluggedIn ? "AC" : "—")
                                    )
                                }
                            }
                        }
                    }

                    // Top Processes Card
                    telemetryCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Top Processes")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker("", selection: $processTab) {
                                    ForEach(ProcessTab.allCases) { tab in
                                        Text(tab.rawValue).tag(tab)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 170)
                            }

                            let list = processTab == .cpu ? m.topCPUProcesses : m.topMemoryProcesses
                            if list.isEmpty {
                                Text("Collecting process samples…")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.vertical, 8)
                            } else {
                                VStack(spacing: 4) {
                                    ForEach(list) { proc in
                                        HStack(spacing: 8) {
                                            Text(proc.name)
                                                .font(.caption.weight(.medium))
                                                .lineLimit(1)
                                            Text("#\(proc.pid)")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.tertiary)
                                            Spacer()
                                            Text(String(format: "%.1f%%", proc.cpuPercent))
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(processTab == .cpu ? .primary : .secondary)
                                                .frame(width: 48, alignment: .trailing)
                                            Text(MonitorFormat.processMemory(proc.memoryBytes))
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(processTab == .memory ? .primary : .secondary)
                                                .frame(width: 58, alignment: .trailing)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Custom JSON Metrics Card
                    if !state.customCards.isEmpty {
                        telemetryCard {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Custom Metrics")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(state.customCards) { card in
                                    HStack {
                                        Text(card.label)
                                            .font(.caption)
                                        Spacer()
                                        Text(card.value)
                                            .font(.caption.weight(.medium).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.75)
        )
    }

    private func sparkCard(
        title: String,
        value: String,
        detail: String,
        values: [Double],
        secondaryValues: [Double]? = nil,
        color: Color,
        secondaryColor: Color = .orange,
        maxValue: Double?
    ) -> some View {
        telemetryCard {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(value)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                }
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                SparklineView(
                    values: values,
                    secondaryValues: secondaryValues,
                    color: color,
                    secondaryColor: secondaryColor,
                    maxValue: maxValue
                )
                .frame(height: 28)
            }
        }
    }

    private func telemetryCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.75))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5)
            )
    }

    private func sensorCell(label: String, value: String) -> some View {
        VStack(spacing: 1) {
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption2.weight(.medium).monospacedDigit())
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Control Center Section

private struct SystemMonitorControlSection: View {
    let module: SystemMonitorModule
    let state: SystemMonitorState

    var body: some View {
        let m = state.metrics
        GroupedSection {
            HStack(spacing: 0) {
                metricCell(label: "CPU", value: String(format: "%.0f%%", min(100, max(0, m.cpuUsagePercent))))
                Divider().frame(height: 28)
                metricCell(label: "GPU", value: String(format: "%.0f%%", min(100, max(0, m.gpuUsagePercent))))
                Divider().frame(height: 28)
                metricCell(label: "RAM", value: String(format: "%.0f%%", m.memoryUsagePercent))
                if m.hasBattery {
                    Divider().frame(height: 28)
                    metricCell(label: m.isCharging ? "Chg" : "Bat", value: "\(m.batteryPercent)%")
                }
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .onTapGesture {
                module.showTelemetryPopover()
            }

            if !state.customCards.isEmpty {
                InsetDivider()
                ForEach(state.customCards) { card in
                    SettingsRow(card.label) {
                        Text(card.value)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func metricCell(label: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.medium).monospacedDigit())
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Settings View

private struct SystemMonitorSettingsView: View {
    let module: SystemMonitorModule
    let state: SystemMonitorState
    let configStore: ConfigStore

    private func boolValue(_ key: String, default def: Bool) -> Bool {
        configStore.moduleValue(moduleID: RigModuleID.systemMonitor, key: key)?.boolValue ?? def
    }

    private func boolBinding(_ key: String, default def: Bool) -> Binding<Bool> {
        Binding(
            get: { boolValue(key, default: def) },
            set: { configStore.setModuleValue(moduleID: RigModuleID.systemMonitor, key: key, value: .bool($0)) }
        )
    }

    private var pollInterval: Int {
        Int(configStore.moduleValue(moduleID: RigModuleID.systemMonitor, key: "pollIntervalSeconds")?.doubleValue ?? 2.0)
    }

    private var customPath: String {
        configStore.moduleValue(moduleID: RigModuleID.systemMonitor, key: "customMetricsPath")?.stringValue ?? "~/.config/rig/metrics.json"
    }

    var body: some View {
        let m = state.metrics

        VStack(alignment: .leading, spacing: 14) {
            GroupedSection("Menu Bar Widgets") {
                SettingsRow("Show System Monitor in menu bar", subtitle: "Click the menu bar item anytime to open live sparklines, sensors, battery health, and top processes.") {
                    Toggle("", isOn: boolBinding("showInMenuBar", default: true))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                if boolValue("showInMenuBar", default: true) {
                    InsetDivider()
                    SettingsRow("CPU Percentage") {
                        Toggle("", isOn: boolBinding("widgetCPU", default: true))
                            .labelsHidden().toggleStyle(.switch)
                    }
                    InsetDivider()
                    SettingsRow("GPU Percentage") {
                        Toggle("", isOn: boolBinding("widgetGPU", default: false))
                            .labelsHidden().toggleStyle(.switch)
                    }
                    InsetDivider()
                    SettingsRow("Memory Usage") {
                        Toggle("", isOn: boolBinding("widgetRAM", default: true))
                            .labelsHidden().toggleStyle(.switch)
                    }
                    InsetDivider()
                    SettingsRow("Network Throughput (↓ / ↑)") {
                        Toggle("", isOn: boolBinding("widgetNetwork", default: false))
                            .labelsHidden().toggleStyle(.switch)
                    }
                    InsetDivider()
                    SettingsRow("CPU / GPU Temperature") {
                        Toggle("", isOn: boolBinding("widgetTemp", default: false))
                            .labelsHidden().toggleStyle(.switch)
                    }
                    InsetDivider()
                    SettingsRow("Battery & Power Watts") {
                        Toggle("", isOn: boolBinding("widgetBattery", default: false))
                            .labelsHidden().toggleStyle(.switch)
                    }
                    InsetDivider()
                    SettingsRow("Animated CPU Runner Dot", subtitle: "Bounces faster under higher CPU load; pauses automatically during sleep.") {
                        Toggle("", isOn: boolBinding("showRunner", default: true))
                            .labelsHidden().toggleStyle(.switch)
                    }
                }
            }

            GroupedSection("Sampling & Custom Metrics") {
                SettingsRow("Polling Interval", subtitle: "Automatically pauses during display and system sleep.") {
                    Picker("", selection: Binding(
                        get: { pollInterval },
                        set: { configStore.setModuleValue(moduleID: RigModuleID.systemMonitor, key: "pollIntervalSeconds", value: .number(Double($0))) }
                    )) {
                        Text("1 second").tag(1)
                        Text("2 seconds").tag(2)
                        Text("3 seconds").tag(3)
                        Text("5 seconds").tag(5)
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }
                InsetDivider()
                SettingsRow("Custom metrics JSON", subtitle: customPath) {
                    Button("Choose") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.json]
                        panel.canChooseDirectories = false
                        if panel.runModal() == .OK, let url = panel.url {
                            configStore.setModuleValue(moduleID: RigModuleID.systemMonitor, key: "customMetricsPath", value: .string(url.path))
                        }
                    }
                    .controlSize(.small)
                }
            }

            GroupedSection("Live Telemetry") {
                SettingsRow("CPU & GPU") {
                    Text(String(format: "CPU %.1f%%  •  GPU %.1f%%", m.cpuUsagePercent, m.gpuUsagePercent))
                        .monospacedDigit()
                }
                InsetDivider()
                SettingsRow("Memory & Swap") {
                    Text("\(MonitorFormat.bytesGB(m.memoryUsedBytes)) / \(MonitorFormat.bytesGB(m.memoryTotalBytes))  (Swap \(MonitorFormat.bytesGB(m.swapUsedBytes)))")
                        .font(.callout.monospacedDigit())
                }
                InsetDivider()
                SettingsRow("Disk Storage & I/O") {
                    Text("\(MonitorFormat.bytesGB(m.diskFreeBytes)) free  •  R \(MonitorFormat.rateCompact(m.diskReadBytesPerSec)) / W \(MonitorFormat.rateCompact(m.diskWriteBytesPerSec))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                InsetDivider()
                SettingsRow("Network") {
                    Text("↓ \(MonitorFormat.rateDetailed(m.netRxBytesPerSec))   ↑ \(MonitorFormat.rateDetailed(m.netTxBytesPerSec))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if m.cpuTemperatureC > 0 || m.fanRPM > 0 || m.systemPowerWatts > 0 {
                    InsetDivider()
                    SettingsRow("Hardware Sensors") {
                        HStack(spacing: 8) {
                            if m.cpuTemperatureC > 0 {
                                Text(String(format: "CPU %.0f°C", m.cpuTemperatureC))
                            }
                            if m.gpuTemperatureC > 0 {
                                Text(String(format: "GPU %.0f°C", m.gpuTemperatureC))
                            }
                            if m.fanRPM > 0 {
                                Text("\(m.fanRPM) RPM")
                            }
                            if m.systemPowerWatts > 0 {
                                Text(String(format: "%.1f W", m.systemPowerWatts))
                            }
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
                if m.hasBattery {
                    InsetDivider()
                    SettingsRow(
                        "Battery Health",
                        subtitle: "Cycles: \(m.batteryCycleCount) • Temp: \(String(format: "%.1f°C", m.batteryTemperatureC))"
                    ) {
                        Text(String(format: "%d%%  •  Health %.0f%%  •  %+.1f W", m.batteryPercent, m.batteryHealthPercent, m.batteryWatts))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                InsetDivider()
                SettingsRow("Telemetry Popover") {
                    Button("Open Popover") {
                        module.showTelemetryPopover()
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}
