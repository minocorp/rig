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

private final class MonitorMenuBarView: NSView {
    private var metrics = SystemMetricsPayload()
    private var widgets = MonitorWidgetSelection()
    private var runnerPhase: Int = 0
    private var cachedScale: CGFloat = 2.0

    private static let baseSize = NSFont.systemFontSize(for: .small)
    private static let labelFont = NSFont.systemFont(ofSize: baseSize * 0.7, weight: .semibold)
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: baseSize * 0.86, weight: .medium)
    private static let dualLineFont = NSFont.monospacedDigitSystemFont(ofSize: baseSize * 0.77, weight: .medium)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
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
        var width: CGFloat = 8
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
    private let queue = DispatchQueue(label: RigQueueLabel.module(RigModuleID.systemMonitor, "local-fallback"), qos: .utility)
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

@MainActor
public final class SystemMonitorModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.systemMonitor,
        name: "System Monitor",
        symbolName: "gauge.with.dots.needle.33percent",
        supportsControlCenter: true
    )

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

    public func start(_ rt: ModuleRuntime) async throws {
        let context = rt.context
        loadSettings(from: context.configStore)
        installSleepObservers()
        updateStatusItemVisibility()
        watchCustomMetricsDirectory()
        startPollTimer()
        rescheduleRunnerTimer()
        sampleOnce()
    }

    public func willStop(_ rt: ModuleRuntime) async {
        stopTimers()
        removeSleepObservers()
        stopWatchingCustomMetrics()
        telemetryPopover.hide()
        removeStatusItem()
        xpcClient.invalidate()
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        let context = rt.context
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

    private func sampleOnce() {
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

    private var telemetryPopoverSize: NSSize {
        NSSize(width: 392, height: state.metrics.hasBattery ? 560 : 480)
    }

    public func toggleTelemetryPopover() {
        telemetryPopover.toggle(
            relativeTo: statusItem?.button,
            content: SystemTelemetryPopoverView(state: state),
            size: telemetryPopoverSize
        )
    }

    public func showTelemetryPopover() {
        telemetryPopover.show(
            relativeTo: statusItem?.button,
            content: SystemTelemetryPopoverView(state: state),
            size: telemetryPopoverSize,
            autoDismiss: true
        )
    }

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

    private func watchCustomMetricsDirectory() {
        stopWatchingCustomMetrics()
        let expandedFile = (customMetricsPath as NSString).expandingTildeInPath
        let fileURL = URL(fileURLWithPath: expandedFile)
        let parentURL = fileURL.deletingLastPathComponent()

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

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(SystemMonitorSettingsView(configStore: context.configStore))
    }

    public func makeControls(_ context: ModuleSettingsContext) -> [ControlCenterItem] {
        [
            ControlCenterItem(id: "system", width: .full) {
                SystemMonitorCard(module: self, state: state)
            }
        ]
    }
}

private enum MonitorPalette {
    static let cpu = Color.blue
    static let gpu = Color.purple
    static let memory = Color.green
    static let diskRead = Color.teal
    static let diskWrite = Color.orange
    static let netRx = Color.cyan
    static let netTx = Color.pink
}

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
        secondaryColor: Color = MonitorPalette.diskWrite,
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

private struct SystemTelemetryPopoverView: View {
    let state: SystemMonitorState
    @State private var processTab: ProcessTab = .cpu

    enum ProcessTab: String, CaseIterable, Identifiable {
        case cpu = "CPU"
        case memory = "Memory"
        var id: String { rawValue }
    }

    var body: some View {
        let m = state.metrics

        VStack(spacing: 0) {
            HStack {
                Label("System", systemImage: "gauge.with.dots.needle.33percent")
                    .font(.headline)
                Spacer()
                Button {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Image(systemName: "waveform.path.ecg")
                }
                .buttonStyle(.borderless)
                .help("Open Activity Monitor")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            ScrollView {
                VStack(spacing: 8) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        sparkCard(
                            title: "CPU",
                            value: String(format: "%.0f%%", min(100, max(0, m.cpuUsagePercent))),
                            detail: m.cpuTemperatureC > 0 ? String(format: "%.0f°C", m.cpuTemperatureC) : nil,
                            values: state.cpuHistory.values,
                            color: MonitorPalette.cpu,
                            maxValue: 100
                        )
                        sparkCard(
                            title: "GPU",
                            value: String(format: "%.0f%%", min(100, max(0, m.gpuUsagePercent))),
                            detail: m.gpuTemperatureC > 0 ? String(format: "%.0f°C", m.gpuTemperatureC) : nil,
                            values: state.gpuHistory.values,
                            color: MonitorPalette.gpu,
                            maxValue: 100
                        )
                        sparkCard(
                            title: "Memory",
                            value: String(format: "%.0f%%", m.memoryUsagePercent),
                            detail: m.swapUsedBytes > 0
                                ? "\(MonitorFormat.bytesGB(m.memoryUsedBytes)) · Swap \(MonitorFormat.bytesGB(m.swapUsedBytes))"
                                : "\(MonitorFormat.bytesGB(m.memoryUsedBytes)) of \(MonitorFormat.bytesGB(m.memoryTotalBytes))",
                            values: state.memoryHistory.values,
                            color: MonitorPalette.memory,
                            maxValue: 100
                        )
                        sparkCard(
                            title: "Disk",
                            value: "\(MonitorFormat.bytesGB(m.diskFreeBytes)) free",
                            detail: "Read \(MonitorFormat.rateCompact(m.diskReadBytesPerSec)) · Write \(MonitorFormat.rateCompact(m.diskWriteBytesPerSec))",
                            values: state.diskReadHistory.values,
                            secondaryValues: state.diskWriteHistory.values,
                            color: MonitorPalette.diskRead,
                            secondaryColor: MonitorPalette.diskWrite,
                            maxValue: nil
                        )
                    }

                    card {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Network")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("↓ \(MonitorFormat.rateDetailed(m.netRxBytesPerSec))")
                                    .foregroundStyle(MonitorPalette.netRx)
                                Text("↑ \(MonitorFormat.rateDetailed(m.netTxBytesPerSec))")
                                    .foregroundStyle(MonitorPalette.netTx)
                            }
                            .font(.caption.monospacedDigit())
                            SparklineView(
                                values: state.netRxHistory.values,
                                secondaryValues: state.netTxHistory.values,
                                color: MonitorPalette.netRx,
                                secondaryColor: MonitorPalette.netTx
                            )
                            .frame(height: 30)
                        }
                    }

                    if m.fanRPM > 0 || m.systemPowerWatts > 0 {
                        card {
                            HStack {
                                if m.systemPowerWatts > 0 {
                                    sensorCell(label: "Power", value: String(format: "%.1f W", m.systemPowerWatts))
                                }
                                if m.fanRPM > 0 {
                                    sensorCell(label: "Fan", value: "\(m.fanRPM) RPM")
                                }
                            }
                        }
                    }

                    if m.hasBattery {
                        card {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label(
                                        "Battery · \(m.batteryPercent)%",
                                        systemImage: m.isCharging ? "battery.100.bolt" : "battery.75"
                                    )
                                    .font(.caption)
                                    Spacer()
                                    Text(m.isCharging ? "Charging" : (m.isPluggedIn ? "Plugged in" : "On battery"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                ProgressView(value: Double(min(100, max(0, m.batteryPercent))), total: 100)
                                    .tint(m.batteryPercent <= 20 ? .red : (m.isCharging ? .green : .accentColor))
                                HStack {
                                    sensorCell(
                                        label: "Health",
                                        value: m.batteryHealthPercent > 0 ? String(format: "%.0f%%", m.batteryHealthPercent) : "—"
                                    )
                                    sensorCell(
                                        label: "Cycles",
                                        value: m.batteryCycleCount > 0 ? "\(m.batteryCycleCount)" : "—"
                                    )
                                    sensorCell(
                                        label: "Temperature",
                                        value: m.batteryTemperatureC > 0 ? String(format: "%.0f°C", m.batteryTemperatureC) : "—"
                                    )
                                    sensorCell(
                                        label: "Time left",
                                        value: m.batteryTimeRemainingMinutes > 0 ? MonitorFormat.timeRemaining(m.batteryTimeRemainingMinutes) : (m.isPluggedIn ? "AC" : "—")
                                    )
                                }
                            }
                        }
                    }

                    card {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Top processes")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker("Sort by", selection: $processTab) {
                                    ForEach(ProcessTab.allCases) { tab in
                                        Text(tab.rawValue).tag(tab)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 140)
                            }

                            let list = processTab == .cpu ? m.topCPUProcesses : m.topMemoryProcesses
                            if list.isEmpty {
                                Text("Collecting samples…")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                            } else {
                                ForEach(list) { proc in
                                    HStack {
                                        Text(proc.name)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(String(format: "%.1f%%", proc.cpuPercent))
                                            .foregroundStyle(processTab == .cpu ? .primary : .secondary)
                                            .frame(width: 52, alignment: .trailing)
                                        Text(MonitorFormat.processMemory(proc.memoryBytes))
                                            .foregroundStyle(processTab == .memory ? .primary : .secondary)
                                            .frame(width: 64, alignment: .trailing)
                                    }
                                    .font(.caption.monospacedDigit())
                                }
                            }
                        }
                    }

                    if !state.customCards.isEmpty {
                        card {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Custom metrics")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                ForEach(state.customCards) { custom in
                                    HStack {
                                        Text(custom.label)
                                        Spacer()
                                        Text(custom.value)
                                            .foregroundStyle(.secondary)
                                    }
                                    .font(.caption.monospacedDigit())
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelSurface()
    }

    private func sparkCard(
        title: String,
        value: String,
        detail: String?,
        values: [Double],
        secondaryValues: [Double]? = nil,
        color: Color,
        secondaryColor: Color = MonitorPalette.diskWrite,
        maxValue: Double?
    ) -> some View {
        card {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(value)
                        .font(.callout.weight(.semibold).monospacedDigit())
                }
                Text(detail ?? " ")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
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

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
    }

    private func sensorCell(label: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospacedDigit())
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct SystemMonitorCard: View {
    let module: SystemMonitorModule
    let state: SystemMonitorState

    var body: some View {
        let m = state.metrics
        let cpu = String(format: "%.0f%%", min(100, max(0, m.cpuUsagePercent)))
        let memory = String(format: "%.0f%%", min(100, max(0, m.memoryUsagePercent)))
        let network = "↓\(MonitorFormat.rateCompact(m.netRxBytesPerSec)) ↑\(MonitorFormat.rateCompact(m.netTxBytesPerSec))"

        ControlCard("System") {
            Button {
                module.showTelemetryPopover()
            } label: {
                Text("CPU \(cpu) · Memory \(memory) · \(network)")
                    .font(.callout.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct SystemMonitorSettingsView: View {
    let configStore: ConfigStore

    private func binding(_ key: String, default def: Bool) -> Binding<Bool> {
        Binding(
            get: { configStore.moduleValue(moduleID: RigModuleID.systemMonitor, key: key)?.boolValue ?? def },
            set: { configStore.setModuleValue(moduleID: RigModuleID.systemMonitor, key: key, value: .bool($0)) }
        )
    }

    private var showsInMenuBar: Bool {
        configStore.moduleValue(moduleID: RigModuleID.systemMonitor, key: "showInMenuBar")?.boolValue ?? true
    }

    var body: some View {
        Group {
            Section {
                SettingsToggle("Show in menu bar", isOn: binding("showInMenuBar", default: true))
            }

            Section("Menu bar shows") {
                SettingsToggle("CPU", isOn: binding("widgetCPU", default: true))
                SettingsToggle("GPU", isOn: binding("widgetGPU", default: false))
                SettingsToggle("Memory", isOn: binding("widgetRAM", default: true))
                SettingsToggle("Network", isOn: binding("widgetNetwork", default: false))
                SettingsToggle("Temperature", isOn: binding("widgetTemp", default: false))
                SettingsToggle("Battery", isOn: binding("widgetBattery", default: false))
            }
            .disabled(!showsInMenuBar)

            Section {
                DisclosureGroup("Advanced") {
                    Picker("Update interval", selection: Binding(
                        get: { Int(clamping: configStore.moduleValue(moduleID: RigModuleID.systemMonitor, key: "pollIntervalSeconds")?.doubleValue ?? 2.0, in: 1...3600, nanDefault: 2) },
                        set: { configStore.setModuleValue(moduleID: RigModuleID.systemMonitor, key: "pollIntervalSeconds", value: .number(Double($0))) }
                    )) {
                        Text("1 second").tag(1)
                        Text("2 seconds").tag(2)
                        Text("3 seconds").tag(3)
                        Text("5 seconds").tag(5)
                    }
                    SettingsToggle("CPU runner animation", isOn: binding("showRunner", default: true))
                        .disabled(!showsInMenuBar)
                    LabeledContent("Metrics file") {
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [.json]
                            panel.canChooseDirectories = false
                            if panel.runModal() == .OK, let url = panel.url {
                                configStore.setModuleValue(moduleID: RigModuleID.systemMonitor, key: "customMetricsPath", value: .string(url.path))
                            }
                        }
                    }
                }
            }
        }
    }
}
