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
        guard minutes > 0 else { return String(localized: "Calculating") }
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 {
            return String(localized: "\(h)h \(m)m")
        }
        return String(localized: "\(m)m")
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
            let pct = Int(clamping: metrics.cpuUsagePercent, in: 0...100, nanDefault: 0, rounding: .toNearestOrAwayFromZero)
            drawStacked(top: "CPU", bottom: "\(pct)%", x: x, width: 30, topAttrs: labelAttrs, bottomAttrs: valueAttrs)
            x += 30
        }

        if widgets.showGPU {
            advanceSpacing()
            let pct = Int(clamping: metrics.gpuUsagePercent, in: 0...100, nanDefault: 0, rounding: .toNearestOrAwayFromZero)
            drawStacked(top: "GPU", bottom: "\(pct)%", x: x, width: 30, topAttrs: labelAttrs, bottomAttrs: valueAttrs)
            x += 30
        }

        if widgets.showRAM {
            advanceSpacing()
            let pct = Int(clamping: metrics.memoryUsagePercent, in: 0...100, nanDefault: 0, rounding: .toNearestOrAwayFromZero)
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
            let pct = Int(clamping: metrics.cpuUsagePercent, in: 0...100, nanDefault: 0, rounding: .toNearestOrAwayFromZero)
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


@MainActor
public final class SystemMonitorModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.systemMonitor,
        name: "System Monitor",
        summary: "See CPU, memory and network use",
        symbolName: "gauge.with.dots.needle.33percent",
        supportsControlCenter: true
    )

    public let state = SystemMonitorState()

    private let telemetryPopover = FloatingPanelController<SystemTelemetryPopoverView>()

    private var rt: ModuleRuntime?
    private var worker: XPCClient<any RigMonitorWorkerProtocol>?
    private var localSampler: LocalMetricsSampler?
    private var config = SystemMonitorConfig()

    private var pollTimer: RuntimeHandle?
    private var runnerTimer: RuntimeHandle?
    private var runnerInterval: TimeInterval?
    private var customMetricsWatches: [RuntimeHandle] = []
    private var customMetricsURL: URL?
    private var screensAsleep = false
    private var sampleInFlight = false

    private var statusItem: NSStatusItem?
    private var barView: MonitorMenuBarView?

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        self.rt = rt
        sampleInFlight = false
        screensAsleep = false
        runnerTimer = nil
        runnerInterval = nil
        config = rt.config.load(SystemMonitorConfig.self)
        // Timeout, one sample in flight, backoff and the connection's identity checks are
        // XPCClient's (A4, A5); the runtime invalidates it when it closes.
        let worker: XPCClient<any RigMonitorWorkerProtocol> = rt.services.xpcService(RigXPCServiceName.monitorWorker) {
            NSXPCInterface(with: RigMonitorWorkerProtocol.self)
        }
        self.worker = worker
        localSampler = LocalMetricsSampler()
        rt.onClose { [weak self, weak rt] in
            // The status item and the popover have no runtime API.
            guard let self, let rt else { return }
            self.close(rt)
        }

        // The runtime pauses timers while the Mac sleeps; the display sleeping on its own
        // pauses sampling too, as before.
        rt.observe(.workspace, NSWorkspace.screensDidSleepNotification, "screensDidSleep") { [weak self] _ in
            self?.setScreensAsleep(true)
        }
        rt.observe(.workspace, NSWorkspace.screensDidWakeNotification, "screensDidWake") { [weak self] _ in
            self?.setScreensAsleep(false)
        }
        rt.observe(.workspace, NSWorkspace.didWakeNotification, "didWake") { [weak self] _ in
            self?.setScreensAsleep(false)
        }

        updateStatusItemVisibility()
        watchCustomMetrics()
        startPollTimer()
        rescheduleRunnerTimer()
        sampleOnce()
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        guard self.rt === rt else { return }
        let next = rt.config.load(SystemMonitorConfig.self)
        guard next != config else { return }
        let previous = config
        config = next
        updateStatusItemVisibility()
        updateMenuBarView()
        if previous.pollIntervalSeconds != next.pollIntervalSeconds {
            startPollTimer()
        }
        rescheduleRunnerTimer()
        if previous.customMetricsPath != next.customMetricsPath {
            watchCustomMetrics()
        }
    }

    private func close(_ rt: ModuleRuntime) {
        guard self.rt === rt else { return }
        telemetryPopover.hide()
        removeStatusItem()
        self.rt = nil
        worker = nil
        localSampler = nil
        pollTimer = nil
        runnerTimer = nil
        runnerInterval = nil
        customMetricsWatches = []
        customMetricsURL = nil
    }

    private func setScreensAsleep(_ asleep: Bool) {
        guard screensAsleep != asleep else {
            if !asleep { sampleOnce() }
            return
        }
        screensAsleep = asleep
        rescheduleRunnerTimer()
        if !asleep {
            sampleOnce()
        }
    }

    // MARK: Sampling

    private func startPollTimer() {
        guard let rt else { return }
        pollTimer?.cancel()
        pollTimer = rt.every(.seconds(config.pollIntervalSeconds), "sample") { [weak self] in
            self?.sampleOnce()
        }
    }

    /// One sample at a time: a tick while a sample is still running is skipped, so a worker
    /// that stopped answering cannot pile up requests (A4).
    private func sampleOnce() {
        guard let rt, rt.isOpen, let worker, let localSampler, !screensAsleep, !sampleInFlight else { return }
        sampleInFlight = true
        rt.task("sample") { [weak self] in
            let payload = await Self.fetchSample(rt: rt, worker: worker, localSampler: localSampler)
            guard let self, self.rt === rt else { return }
            self.sampleInFlight = false
            if let payload {
                self.applyMetrics(payload)
            }
        }
    }

    /// The worker first. If it times out, fails, is backing off after failures, or has no
    /// data, the in-process sampler answers instead (A4).
    private static func fetchSample(
        rt: ModuleRuntime,
        worker: XPCClient<any RigMonitorWorkerProtocol>,
        localSampler: LocalMetricsSampler
    ) async -> SystemMetricsPayload? {
        do {
            let payload: SystemMetricsPayload? = try await worker.call("sampleMetrics") { proxy, reply in
                proxy.sampleMetrics { data in
                    reply(SystemMetricsPayload.decodeWorkerReply(data))
                }
            }
            if let payload {
                return payload
            }
            rt.log.debug("monitor worker had no sample; sampling in process")
        } catch {
            rt.log.debug("monitor worker: \(String(describing: error), privacy: .public); sampling in process")
        }
        return try? await rt.blocking("localSample", timeout: .seconds(3), coalesce: true) {
            localSampler.sample()
        }
    }

    private func applyMetrics(_ payload: SystemMetricsPayload) {
        state.recordSample(payload.sanitized())
        updateMenuBarView()
        rescheduleRunnerTimer()
    }

    private func rescheduleRunnerTimer() {
        guard let rt, config.showInMenuBar, config.showRunner, !screensAsleep else {
            runnerTimer?.cancel()
            runnerTimer = nil
            runnerInterval = nil
            return
        }
        let next = RunnerCadence.interval(cpuPercent: state.metrics.cpuUsagePercent)
        guard runnerTimer == nil || RunnerCadence.needsReschedule(current: runnerInterval, next: next) else { return }
        runnerTimer?.cancel()
        runnerInterval = next
        runnerTimer = rt.every(.seconds(next), "runner") { [weak self] in
            self?.barView?.tickRunner()
        }
    }

    // MARK: Menu bar

    private func updateStatusItemVisibility() {
        if config.showInMenuBar {
            if statusItem == nil {
                let view = MonitorMenuBarView(frame: NSRect(x: 0, y: 0, width: 72, height: 22))
                let width = view.update(metrics: state.metrics, widgets: config.widgets)
                let item = NSStatusBar.system.statusItem(withLength: width)
                item.autosaveName = "ai.minocorp.rig.monitor.item"
                if let button = item.button {
                    button.target = self
                    button.action = #selector(statusItemClicked(_:))
                    button.toolTip = String(localized: "System Monitor")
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
        let requiredWidth = barView.update(metrics: state.metrics, widgets: config.widgets)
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

    // MARK: Custom metrics

    /// Watches the metrics file and its folder. The runtime re-arms both watches when they
    /// are deleted, renamed or created later, and the file is read on the work queue (A7).
    private func watchCustomMetrics() {
        guard let rt else { return }
        for watch in customMetricsWatches {
            watch.cancel()
        }
        customMetricsWatches = []
        guard let fileURL = CustomMetricsSource.fileURL(forPath: config.customMetricsPath) else {
            customMetricsURL = nil
            state.customCards = []
            return
        }
        customMetricsURL = fileURL
        let folder = fileURL.deletingLastPathComponent()
        let createFolder = config.customMetricsPath == SystemMonitorConfig.defaultMetricsPath

        rt.task("customMetrics.prepare") { [weak self] in
            if createFolder {
                _ = try? await rt.blocking("customMetrics.folder") {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                }
            }
            self?.reloadCustomMetrics(fileURL)
        }
        customMetricsWatches = [
            rt.watch(fileURL, "customMetrics.file") { [weak self] in
                self?.reloadCustomMetrics(fileURL)
            },
            rt.watch(folder, "customMetrics.folder") { [weak self] in
                self?.reloadCustomMetrics(fileURL)
            }
        ]
    }

    private func reloadCustomMetrics(_ url: URL) {
        guard let rt, rt.isOpen, customMetricsURL == url else { return }
        rt.task("customMetrics.read") { [weak self] in
            guard let cards = try? await rt.blocking("customMetrics.read", coalesce: true, {
                CustomMetricsSource.read(url)
            }) else { return }
            guard let self, self.rt === rt, self.customMetricsURL == url else { return }
            if self.state.customCards != cards {
                self.state.customCards = cards
            }
        }
    }

    // MARK: Views

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(SystemMonitorSettingsView(store: ModuleConfigStore(moduleID: id, store: context.configStore)))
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
        case cpu
        case memory
        var id: String { rawValue }
        var title: LocalizedStringResource { self == .cpu ? "CPU" : "Memory" }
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
                .accessibilityLabel("Open Activity Monitor")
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
                                ? String(localized: "\(MonitorFormat.bytesGB(m.memoryUsedBytes)) · Swap \(MonitorFormat.bytesGB(m.swapUsedBytes))")
                                : String(localized: "\(MonitorFormat.bytesGB(m.memoryUsedBytes)) of \(MonitorFormat.bytesGB(m.memoryTotalBytes))"),
                            values: state.memoryHistory.values,
                            color: MonitorPalette.memory,
                            maxValue: 100
                        )
                        sparkCard(
                            title: "Disk",
                            value: String(localized: "\(MonitorFormat.bytesGB(m.diskFreeBytes)) free"),
                            detail: String(localized: "Read \(MonitorFormat.rateCompact(m.diskReadBytesPerSec)) · Write \(MonitorFormat.rateCompact(m.diskWriteBytesPerSec))"),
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
                                        Text(tab.title).tag(tab)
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
                                // Labels come from the user's file and may repeat (A8).
                                ForEach(Array(state.customCards.enumerated()), id: \.offset) { _, custom in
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
        title: LocalizedStringResource,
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

    private func sensorCell(label: LocalizedStringResource, value: String) -> some View {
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
    let store: ModuleConfigStore

    private var config: SystemMonitorConfig {
        store.load(SystemMonitorConfig.self)
    }

    private func update(_ change: (inout SystemMonitorConfig) -> Void) {
        var next = config
        change(&next)
        store.save(next)
    }

    private func binding(_ keyPath: WritableKeyPath<SystemMonitorConfig, Bool>) -> Binding<Bool> {
        Binding(
            get: { config[keyPath: keyPath] },
            set: { value in update { $0[keyPath: keyPath] = value } }
        )
    }

    var body: some View {
        Group {
            Section {
                SettingsToggle("Show in menu bar", isOn: binding(\.showInMenuBar))
            }

            Section("Menu bar shows") {
                SettingsToggle("CPU", isOn: binding(\.widgetCPU))
                SettingsToggle("GPU", isOn: binding(\.widgetGPU))
                SettingsToggle("Memory", isOn: binding(\.widgetRAM))
                SettingsToggle("Network", isOn: binding(\.widgetNetwork))
                SettingsToggle("Temperature", isOn: binding(\.widgetTemp))
                SettingsToggle("Battery", isOn: binding(\.widgetBattery))
            }
            .disabled(!config.showInMenuBar)

            Section {
                DisclosureGroup("Advanced") {
                    Picker("Update interval", selection: Binding(
                        get: { config.pollIntervalChoice },
                        set: { value in update { $0.pollIntervalSeconds = Double(value) } }
                    )) {
                        Text("1 second").tag(1)
                        Text("2 seconds").tag(2)
                        Text("3 seconds").tag(3)
                        Text("5 seconds").tag(5)
                    }
                    SettingsToggle("CPU runner animation", isOn: binding(\.showRunner))
                        .disabled(!config.showInMenuBar)
                    LabeledContent("Metrics file") {
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [.json]
                            panel.canChooseDirectories = false
                            if panel.runModal() == .OK, let url = panel.url {
                                update { $0.customMetricsPath = url.path }
                            }
                        }
                    }
                }
            }
        }
    }
}
