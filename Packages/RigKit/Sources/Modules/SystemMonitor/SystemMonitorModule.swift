import AppKit
import SwiftUI
import Observation
import CoreKit
import CoreUI
import PlatformCBridge

public struct CustomMetricCard: Codable, Identifiable, Equatable, Sendable {
    public var id: String { label }
    public var label: String
    public var value: String
}

/// Lightweight pure-AppKit menu bar view (no NSHostingView overhead).
private final class MonitorMenuBarView: NSView {
    private let textLayer = CATextLayer()
    private let dotLayer = CALayer()
    private var showRunner: Bool = true
    private var phase: Int = 0
    private var lastCPU: Double = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        dotLayer.cornerRadius = 2.5
        dotLayer.backgroundColor = NSColor.labelColor.cgColor
        layer?.addSublayer(dotLayer)

        textLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        textLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        textLayer.fontSize = 11
        textLayer.alignmentMode = .right
        textLayer.foregroundColor = NSColor.labelColor.cgColor
        layer?.addSublayer(textLayer)

        update(cpuPercent: 0, showRunner: true)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let yOffset: CGFloat = (phase % 2 == 0) ? 0 : 2
        dotLayer.frame = CGRect(x: 6, y: (bounds.height - 5) / 2 + yOffset, width: 5, height: 5)
        textLayer.frame = CGRect(x: showRunner ? 14 : 4, y: (bounds.height - 14) / 2, width: bounds.width - (showRunner ? 18 : 8), height: 14)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dotLayer.backgroundColor = NSColor.labelColor.cgColor
            textLayer.foregroundColor = NSColor.labelColor.cgColor
        }
    }

    func update(cpuPercent: Double, showRunner: Bool) {
        self.lastCPU = cpuPercent
        self.showRunner = showRunner
        dotLayer.isHidden = !showRunner
        textLayer.string = String(format: "%2.0f%%", min(99, max(0, cpuPercent)))
        needsLayout = true
    }

    func tickRunner() {
        guard showRunner else { return }
        phase = (phase + 1) % 4
        let yOffset: CGFloat = [0, 2, 0, -1][phase]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotLayer.frame.origin.y = (bounds.height - 5) / 2 + yOffset
        CATransaction.commit()
    }
}

@MainActor
@Observable
public final class SystemMonitorState {
    public var metrics = SystemMetricsPayload()
    public var customCards: [CustomMetricCard] = []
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

@MainActor
public final class SystemMonitorModule: UtilityModule {
    public let id = RigModuleID.systemMonitor
    public let name = "System Monitor"
    public let summary = "Show CPU, memory, battery, network, and custom JSON metrics"
    public let requiredPermissions: Set<SystemPermission> = []

    public let state = SystemMonitorState()

    private let xpcClient = MonitorXPCClient()
    private var pollTimer: Timer?
    private var runnerTimer: Timer?
    private var statusItem: NSStatusItem?
    private var barView: MonitorMenuBarView?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var customFileSource: DispatchSourceFileSystemObject?
    private var customFileFD: Int32 = -1
    private var isDisplayAsleep = false
    private var previousLocalRaw: RigRawMetrics?
    private var previousLocalTime: TimeInterval = 0

    private var showInMenuBar: Bool = true
    private var showRunner: Bool = true
    private var customMetricsPath: String = "~/.config/rig/metrics.json"

    public init() {}

    public func start(context: ModuleContext) async throws {
        loadSettings(from: context.configStore)
        installSleepObservers()
        updateStatusItemVisibility()
        watchCustomMetricsFile()
        startTimers()
        sampleOnce()
    }

    public func stop() async {
        stopTimers()
        removeSleepObservers()
        stopWatchingCustomMetrics()
        removeStatusItem()
        xpcClient.invalidate()
    }

    public func reloadConfig(context: ModuleContext) async {
        loadSettings(from: context.configStore)
        updateStatusItemVisibility()
        watchCustomMetricsFile()
        barView?.update(cpuPercent: state.metrics.cpuUsagePercent, showRunner: showRunner)
    }

    private func loadSettings(from store: ConfigStore) {
        showInMenuBar = store.moduleValue(moduleID: id, key: "showInMenuBar")?.boolValue ?? true
        showRunner = store.moduleValue(moduleID: id, key: "showRunner")?.boolValue ?? true
        customMetricsPath = store.moduleValue(moduleID: id, key: "customMetricsPath")?.stringValue ?? "~/.config/rig/metrics.json"
    }

    private func startTimers() {
        stopTimers()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sampleOnce()
            }
        }
        rescheduleRunnerTimer()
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
        guard showInMenuBar && showRunner && !isDisplayAsleep else { return }
        let cpu = max(5, min(100, state.metrics.cpuUsagePercent))
        let interval = max(0.08, 0.55 - (cpu / 100.0) * 0.45)
        runnerTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.barView?.tickRunner()
            }
        }
    }

    private func sampleOnce() {
        guard !isDisplayAsleep else { return }
        xpcClient.sample { [weak self] payload in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let payload {
                    self.applyMetrics(payload)
                } else {
                    self.sampleLocally()
                }
            }
        }
    }

    private func sampleLocally() {
        var current = RigRawMetrics()
        guard RigReadSystemMetrics(&current) else { return }
        let now = Date.timeIntervalSinceReferenceDate
        var cpu: Double = 0
        var rx: UInt64 = 0
        var tx: UInt64 = 0

        if let prev = previousLocalRaw {
            let dt = max(0.25, now - previousLocalTime)
            let u = current.cpuUserTicks >= prev.cpuUserTicks ? current.cpuUserTicks - prev.cpuUserTicks : 0
            let s = current.cpuSystemTicks >= prev.cpuSystemTicks ? current.cpuSystemTicks - prev.cpuSystemTicks : 0
            let i = current.cpuIdleTicks >= prev.cpuIdleTicks ? current.cpuIdleTicks - prev.cpuIdleTicks : 0
            let n = current.cpuNiceTicks >= prev.cpuNiceTicks ? current.cpuNiceTicks - prev.cpuNiceTicks : 0
            let total = u + s + i + n
            if total > 0 { cpu = (Double(u + s + n) / Double(total)) * 100.0 }
            if current.netRxBytes >= prev.netRxBytes { rx = UInt64(Double(current.netRxBytes - prev.netRxBytes) / dt) }
            if current.netTxBytes >= prev.netTxBytes { tx = UInt64(Double(current.netTxBytes - prev.netTxBytes) / dt) }
        }
        previousLocalRaw = current
        previousLocalTime = now

        applyMetrics(SystemMetricsPayload(
            cpuUsagePercent: cpu,
            memoryUsedBytes: current.memoryUsedBytes,
            memoryTotalBytes: current.memoryTotalBytes,
            diskFreeBytes: current.diskFreeBytes,
            diskTotalBytes: current.diskTotalBytes,
            netRxBytesPerSec: rx,
            netTxBytesPerSec: tx,
            batteryPercent: Int(current.batteryPercent),
            hasBattery: current.hasBattery,
            isCharging: current.isCharging
        ))
    }

    private func applyMetrics(_ payload: SystemMetricsPayload) {
        state.metrics = payload
        barView?.update(cpuPercent: payload.cpuUsagePercent, showRunner: showRunner)
        rescheduleRunnerTimer()
    }

    private func updateStatusItemVisibility() {
        if showInMenuBar {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: 48)
                item.autosaveName = "ai.minocorp.rig.monitor.item"
                let view = MonitorMenuBarView(frame: NSRect(x: 0, y: 0, width: 48, height: 22))
                item.button?.addSubview(view)
                self.statusItem = item
                self.barView = view
            }
            barView?.update(cpuPercent: state.metrics.cpuUsagePercent, showRunner: showRunner)
        } else {
            removeStatusItem()
        }
    }

    private func removeStatusItem() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
            self.barView = nil
        }
    }

    private func installSleepObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        sleepObserver = nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplayAsleep = true
                self?.runnerTimer?.invalidate()
                self?.runnerTimer = nil
            }
        }
        wakeObserver = nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplayAsleep = false
                self?.sampleOnce()
                self?.rescheduleRunnerTimer()
            }
        }
    }

    private func removeSleepObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        if let o = sleepObserver { nc.removeObserver(o); sleepObserver = nil }
        if let o = wakeObserver { nc.removeObserver(o); wakeObserver = nil }
    }

    private func watchCustomMetricsFile() {
        stopWatchingCustomMetrics()
        let expanded = (customMetricsPath as NSString).expandingTildeInPath
        loadCustomMetrics(from: expanded)

        let fd = open(expanded, O_EVTONLY)
        guard fd >= 0 else { return }
        customFileFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .extend], queue: .main)
        source.setEventHandler { [weak self] in
            self?.loadCustomMetrics(from: expanded)
        }
        source.setCancelHandler {
            close(fd)
        }
        customFileSource = source
        source.resume()
    }

    private func stopWatchingCustomMetrics() {
        customFileSource?.cancel()
        customFileSource = nil
        customFileFD = -1
    }

    private func loadCustomMetrics(from path: String) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let cards = try? JSONDecoder().decode([CustomMetricCard].self, from: data) else {
            state.customCards = []
            return
        }
        state.customCards = cards
    }

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(SystemMonitorSettingsView(state: state, configStore: context.configStore))
    }

    public func makeControlCenterSection(context: ModuleContext) -> AnyView? {
        AnyView(SystemMonitorControlSection(state: state))
    }
}

private struct SystemMonitorControlSection: View {
    let state: SystemMonitorState

    var body: some View {
        GroupedSection {
            HStack(spacing: 0) {
                metricCell(label: "CPU", value: String(format: "%.0f%%", state.metrics.cpuUsagePercent))
                Divider().frame(height: 28)
                metricCell(label: "Memory", value: String(format: "%.0f%%", state.metrics.memoryUsagePercent))
                if state.metrics.hasBattery {
                    Divider().frame(height: 28)
                    metricCell(label: state.metrics.isCharging ? "Charging" : "Battery", value: "\(state.metrics.batteryPercent)%")
                }
            }
            .padding(.vertical, 8)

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

private struct SystemMonitorSettingsView: View {
    let state: SystemMonitorState
    let configStore: ConfigStore

    private var showInMenuBar: Bool {
        configStore.moduleValue(moduleID: RigModuleID.systemMonitor, key: "showInMenuBar")?.boolValue ?? true
    }

    private var showRunner: Bool {
        configStore.moduleValue(moduleID: RigModuleID.systemMonitor, key: "showRunner")?.boolValue ?? true
    }

    private var customPath: String {
        configStore.moduleValue(moduleID: RigModuleID.systemMonitor, key: "customMetricsPath")?.stringValue ?? "~/.config/rig/metrics.json"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupedSection {
                SettingsRow("Show CPU usage in menu bar") {
                    Toggle("", isOn: Binding(
                        get: { showInMenuBar },
                        set: { configStore.setModuleValue(moduleID: RigModuleID.systemMonitor, key: "showInMenuBar", value: .bool($0)) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow("Animate activity indicator with CPU load") {
                    Toggle("", isOn: Binding(
                        get: { showRunner },
                        set: { configStore.setModuleValue(moduleID: RigModuleID.systemMonitor, key: "showRunner", value: .bool($0)) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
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
                }
            }

            GroupedSection("Live") {
                SettingsRow("CPU") {
                    Text(String(format: "%.1f%%", state.metrics.cpuUsagePercent)).monospacedDigit()
                }
                InsetDivider()
                SettingsRow("Memory") {
                    let usedGB = Double(state.metrics.memoryUsedBytes) / 1_073_741_824
                    let totalGB = Double(state.metrics.memoryTotalBytes) / 1_073_741_824
                    Text(String(format: "%.1f / %.0f GB", usedGB, totalGB)).monospacedDigit()
                }
                InsetDivider()
                SettingsRow("Network") {
                    Text("↓ \(formatBytes(state.metrics.netRxBytesPerSec))/s  ↑ \(formatBytes(state.metrics.netTxBytesPerSec))/s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        if bytes >= 1_048_576 {
            return String(format: "%.1f MB", Double(bytes) / 1_048_576)
        } else if bytes >= 1024 {
            return String(format: "%.0f KB", Double(bytes) / 1024)
        }
        return "\(bytes) B"
    }
}
