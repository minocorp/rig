import AppKit
import CoreGraphics
import SwiftUI
import Observation
import CoreKit
import CoreUI
import PlatformCBridge

@MainActor
@Observable
public final class DisplayControlState {
    public var displays: [ExternalDisplayDescriptor] = []
}

private final class DisplayXPCClient: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    func listExternalDisplays(completion: @escaping @Sendable ([ExternalDisplayDescriptor]?) -> Void) {
        let conn = getOrCreateConnection()
        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in
            completion(nil)
        }) as? RigDisplayWorkerProtocol else {
            completion(nil)
            return
        }
        proxy.listExternalDisplays { data in
            let decoded = data.flatMap { try? JSONDecoder().decode([ExternalDisplayDescriptor].self, from: $0) }
            completion(decoded)
        }
    }

    func setBrightness(displayIndex: UInt32, value: Int, completion: @escaping @Sendable (Bool) -> Void) {
        let conn = getOrCreateConnection()
        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in
            completion(false)
        }) as? RigDisplayWorkerProtocol else {
            completion(false)
            return
        }
        proxy.setBrightness(displayIndex: displayIndex, value: value) { ok in
            completion(ok)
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
        let conn = NSXPCConnection(serviceName: RigXPCServiceName.displayWorker)
        conn.remoteObjectInterface = NSXPCInterface(with: RigDisplayWorkerProtocol.self)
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
public final class DisplayControlModule: UtilityModule {
    public let id = RigModuleID.display
    public let name = "External Display"
    public let summary = "Adjust external monitor brightness with keyboard keys"
    public let requiredPermissions: Set<SystemPermission> = [.accessibility]

    public let state = DisplayControlState()

    private let xpcClient = DisplayXPCClient()
    private var brightnessStep: Int = 6
    private var softwareFallback: Bool = true
    private var screenObserver: NSObjectProtocol?
    private weak var moduleContext: ModuleContext?

    public init() {}

    public func start(context: ModuleContext) async throws {
        moduleContext = context
        loadSettings(from: context.configStore)
        refreshDisplays()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshDisplays()
            }
        }

        context.scopedTap.setMediaKeyHandler(id: id) { [weak self] info in
            guard info.isKeyDown else { return .passThrough }
            // NX_KEYTYPE_BRIGHTNESS_UP = 2, NX_KEYTYPE_BRIGHTNESS_DOWN = 3
            guard info.keyCode == 2 || info.keyCode == 3 else { return .passThrough }
            guard let self else { return .passThrough }
            let delta = info.keyCode == 2 ? 1 : -1
            let shouldIntercept = self.cursorIsOnExternalDisplay()
            if shouldIntercept {
                Task { @MainActor [weak self] in
                    self?.adjustFocusedExternalBrightness(direction: delta)
                }
                return .swallow
            }
            return .passThrough
        }
    }

    public func stop() async {
        moduleContext?.scopedTap.setMediaKeyHandler(id: id, handler: nil)
        if let o = screenObserver {
            NotificationCenter.default.removeObserver(o)
            screenObserver = nil
        }
        CGDisplayRestoreColorSyncSettings()
        xpcClient.invalidate()
    }

    public func reloadConfig(context: ModuleContext) async {
        loadSettings(from: context.configStore)
    }

    private func loadSettings(from store: ConfigStore) {
        brightnessStep = store.moduleValue(moduleID: id, key: "brightnessStep")?.intValue ?? 6
        softwareFallback = store.moduleValue(moduleID: id, key: "softwareFallback")?.boolValue ?? true
    }

    public func refreshDisplays() {
        let externalCGDisplays = Self.externalCGDisplayIDs()
        xpcClient.listExternalDisplays { [weak self] decoded in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let decoded, !decoded.isEmpty {
                    self.state.displays = decoded
                } else {
                    self.populateFallbackDisplays(externalCGDisplays)
                }
            }
        }
    }

    private func populateFallbackDisplays(_ cgIDs: [CGDirectDisplayID]) {
        state.displays = cgIDs.enumerated().map { idx, _ in
            let existing = state.displays.first(where: { $0.index == UInt32(idx) })
            return ExternalDisplayDescriptor(
                index: UInt32(idx),
                name: "External Display \(idx + 1)",
                supportsDDC: false,
                brightness: existing?.brightness ?? 100
            )
        }
    }

    private nonisolated func cursorIsOnExternalDisplay() -> Bool {
        guard let event = CGEvent(source: nil) else { return false }
        let loc = event.location
        var count: UInt32 = 0
        var displayIDs = Array(repeating: CGDirectDisplayID(0), count: 8)
        guard CGGetActiveDisplayList(UInt32(displayIDs.count), &displayIDs, &count) == .success else {
            return false
        }
        for i in 0..<Int(count) {
            let id = displayIDs[i]
            if CGDisplayBounds(id).contains(loc) {
                return CGDisplayIsBuiltin(id) == 0
            }
        }
        return false
    }

    private static func externalCGDisplayIDs() -> [CGDirectDisplayID] {
        NSScreen.screens.compactMap { screen -> CGDirectDisplayID? in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let id = CGDirectDisplayID(num.uint32Value)
            return CGDisplayIsBuiltin(id) == 0 ? id : nil
        }
    }

    private func adjustFocusedExternalBrightness(direction: Int) {
        guard !state.displays.isEmpty else { return }
        let idx = state.displays[0].index
        let nextVal = max(0, min(100, state.displays[0].brightness + direction * brightnessStep))
        setBrightness(displayIndex: idx, value: nextVal)
    }

    public func setBrightness(displayIndex: UInt32, value: Int) {
        let clamped = max(0, min(100, value))
        if let pos = state.displays.firstIndex(where: { $0.index == displayIndex }) {
            state.displays[pos].brightness = clamped
        }

        let allowFallback = softwareFallback
        xpcClient.setBrightness(displayIndex: displayIndex, value: clamped) { [weak self] ok in
            if !ok && allowFallback {
                Task { @MainActor [weak self] in
                    self?.applySoftwareGamma(displayIndex: displayIndex, brightness: clamped)
                }
            }
        }
    }

    private func applySoftwareGamma(displayIndex: UInt32, brightness: Int) {
        let externals = Self.externalCGDisplayIDs()
        let idx = Int(displayIndex)
        guard externals.indices.contains(idx) else { return }
        let displayID = externals[idx]
        let maxVal = CGGammaValue(max(0.15, Double(brightness) / 100.0))
        CGSetDisplayTransferByFormula(displayID, 0, maxVal, 1.0, 0, maxVal, 1.0, 0, maxVal, 1.0)
    }

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(DisplayControlSettingsView(module: self, state: state, configStore: context.configStore))
    }

    public func makeControlCenterSection(context: ModuleContext) -> AnyView? {
        guard !state.displays.isEmpty else { return nil }
        return AnyView(DisplayControlCenterSection(module: self, state: state))
    }
}

private struct DisplayControlCenterSection: View {
    let module: DisplayControlModule
    let state: DisplayControlState

    var body: some View {
        GroupedSection {
            ForEach(Array(state.displays.enumerated()), id: \.element.id) { idx, display in
                if idx > 0 { InsetDivider() }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(display.name)
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text("\(display.brightness)%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(display.brightness) },
                            set: { module.setBrightness(displayIndex: display.index, value: Int($0)) }
                        ),
                        in: 0...100
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }
}

private struct DisplayControlSettingsView: View {
    let module: DisplayControlModule
    let state: DisplayControlState
    let configStore: ConfigStore

    private var step: Int {
        configStore.moduleValue(moduleID: RigModuleID.display, key: "brightnessStep")?.intValue ?? 6
    }

    private var softwareFallback: Bool {
        configStore.moduleValue(moduleID: RigModuleID.display, key: "softwareFallback")?.boolValue ?? true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupedSection {
                SettingsRow("Software dimming fallback", subtitle: "Use gamma dimming when a display or hub blocks DDC/CI.") {
                    Toggle("", isOn: Binding(
                        get: { softwareFallback },
                        set: { configStore.setModuleValue(moduleID: RigModuleID.display, key: "softwareFallback", value: .bool($0)) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow("Brightness step per key press") {
                    Stepper("\(step)%", value: Binding(
                        get: { step },
                        set: { configStore.setModuleValue(moduleID: RigModuleID.display, key: "brightnessStep", value: .number(Double($0))) }
                    ), in: 2...20, step: 2)
                    .monospacedDigit()
                }
            }

            GroupedSection("Connected External Displays") {
                if state.displays.isEmpty {
                    SettingsRow("No external displays detected") {
                        Button("Refresh") { module.refreshDisplays() }
                    }
                } else {
                    ForEach(Array(state.displays.enumerated()), id: \.element.id) { idx, display in
                        if idx > 0 { InsetDivider() }
                        SettingsRow(display.name) {
                            HStack(spacing: 10) {
                                Slider(
                                    value: Binding(
                                        get: { Double(display.brightness) },
                                        set: { module.setBrightness(displayIndex: display.index, value: Int($0)) }
                                    ),
                                    in: 0...100
                                )
                                .frame(width: 120)
                                Text("\(display.brightness)%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, alignment: .trailing)
                            }
                        }
                    }
                }
            }
        }
    }
}
