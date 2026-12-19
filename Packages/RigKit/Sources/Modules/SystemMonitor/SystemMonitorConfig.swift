import CoreKit
import Foundation

/// System Monitor settings. Keys are unchanged from 2.2.
struct SystemMonitorConfig: ModuleConfig {
    static let defaultMetricsPath = "~/.config/rig/metrics.json"
    static let allowedIntervals: [Double] = [1, 2, 3, 5]

    var showInMenuBar = true
    var widgetCPU = true
    var widgetGPU = false
    var widgetRAM = true
    var widgetNetwork = false
    var widgetTemp = false
    var widgetBattery = false
    var showRunner = true
    var pollIntervalSeconds: Double = 2
    var customMetricsPath = SystemMonitorConfig.defaultMetricsPath

    init() {}

    /// The update interval is one of the choices in settings; anything else (a hand-edited
    /// `1e30`) becomes 2 s (A6).
    func sanitized() -> SystemMonitorConfig {
        var copy = self
        if !Self.allowedIntervals.contains(pollIntervalSeconds) {
            copy.pollIntervalSeconds = 2
        }
        return copy
    }

    var widgets: MonitorWidgetSelection {
        MonitorWidgetSelection(
            showCPU: widgetCPU,
            showGPU: widgetGPU,
            showRAM: widgetRAM,
            showNetwork: widgetNetwork,
            showTemp: widgetTemp,
            showBattery: widgetBattery,
            showRunner: showRunner
        )
    }

    /// For the picker in settings.
    var pollIntervalChoice: Int {
        Int(clamping: pollIntervalSeconds, in: 1...5, nanDefault: 2, rounding: .toNearestOrAwayFromZero)
    }
}
