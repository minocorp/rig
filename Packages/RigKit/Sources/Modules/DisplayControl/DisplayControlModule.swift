import AppKit
import CoreGraphics
import CoreKit
import CoreUI
import Foundation
import PlatformCBridge
import RigIPC
import SwiftUI

@MainActor
public final class DisplayControlModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.display,
        name: "Displays",
        summary: "Control the brightness and resolution of external displays",
        symbolName: "display",
        optionalPermissions: [.accessibility],
        inputLanes: [.media],
        supportsControlCenter: true
    )

    public let state = DisplayControlState()

    private var runtime: ModuleRuntime?
    private var worker: DisplayWorkerClient?
    /// `rt.config` while running; made from the settings context otherwise, so settings
    /// changed while the module is stopped are still saved.
    private var configStore: ModuleConfigStore?
    private var config = DisplayControlConfig()

    private var mediaKeyRegistration: InputRegistration?
    private let routingSnapshot = MediaKeyRoutingSnapshot()
    private let appleBrightnessTargets = LatestValues<CGDirectDisplayID, Float>()

    private var screenChangeDebounce: RuntimeHandle?
    private var refreshRetryHandle: RuntimeHandle?
    private var refreshRetry = RefreshRetry()
    private var refreshGeneration: UInt64 = 0

    private enum DDCWriteKind: Hashable {
        case brightness
        case volume
    }
    private struct DDCWriteKey: Hashable {
        let displayIndex: UInt32
        let kind: DDCWriteKind
    }
    private var pendingDDCWrites: [DDCWriteKey: RuntimeHandle] = [:]
    private var gamma = SoftwareGammaBook()

    private var edrOverlays: [CGDirectDisplayID: EDROverlayWindow] = [:]
    private var virtualDisplayHandles: [UUID: AnyObject] = [:]

    /// Screen changes come in bursts; one refresh after they settle (D5).
    static let screenChangeDebounceDelay: Duration = .milliseconds(500)

    public init() {}

    // MARK: Lifecycle

    public func start(_ rt: ModuleRuntime) async throws {
        runtime = rt
        configStore = rt.config
        worker = DisplayWorkerClient(client: rt.services.xpcService(
            RigXPCServiceName.displayWorker,
            defaultTimeout: DisplayWorkerClient.writeTimeout,
            interface: { NSXPCInterface(with: RigDisplayWorkerProtocol.self) }
        ))
        applyConfig(rt.config.load(DisplayControlConfig.self))

        // Overlay windows, gamma ramps and virtual displays are not runtime resources; undo
        // them when the runtime closes, whether or not willStop ran.
        rt.onClose { [weak self, weak rt] in
            guard let self, self.runtime == nil || self.runtime === rt else { return }
            self.teardown()
        }
        rt.observe(.default, NSApplication.didChangeScreenParametersNotification, "screens.changed") { [weak self] _ in
            self?.screenParametersChanged()
        }
        reconcileMediaKeyHandler()
        refreshDisplays()
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        applyConfig(rt.config.load(DisplayControlConfig.self))
        if !config.softwareFallback {
            perform(gamma.restoreAll())
        }
        syncRoutingSnapshot()
        reconcileMediaKeyHandler()
    }

    private func teardown() {
        runtime = nil
        worker = nil
        mediaKeyRegistration = nil
        pendingDDCWrites.removeAll()
        screenChangeDebounce = nil
        refreshRetryHandle = nil
        refreshRetry.reset()
        refreshGeneration &+= 1
        state.isRefreshing = false

        for overlay in edrOverlays.values {
            overlay.close()
        }
        edrOverlays.removeAll()
        state.edrBoostByDisplay.removeAll()

        virtualDisplayHandles.removeAll()
        state.virtualDisplays.removeAll()

        perform(gamma.restoreAll())
    }

    // MARK: Settings

    private func applyConfig(_ loaded: DisplayControlConfig) {
        config = loaded
        state.brightnessStep = config.brightnessStep
        state.volumeStep = config.volumeStep
        state.softwareFallback = config.softwareFallback
        state.interceptBrightnessKeys = config.interceptBrightnessKeys
        state.interceptExternalVolumeKeys = config.interceptExternalVolumeKeys
    }

    private func persistConfig() {
        config = DisplayControlConfig(
            brightnessStep: state.brightnessStep,
            volumeStep: state.volumeStep,
            softwareFallback: state.softwareFallback,
            interceptBrightnessKeys: state.interceptBrightnessKeys,
            interceptExternalVolumeKeys: state.interceptExternalVolumeKeys
        ).sanitized()
        (runtime?.config ?? configStore)?.save(config)
        syncRoutingSnapshot()
        reconcileMediaKeyHandler()
    }

    public func setBrightnessStep(_ step: Int) {
        state.brightnessStep = step.clamped(to: DisplayControlConfig.stepRange)
        persistConfig()
    }

    public func setVolumeStep(_ step: Int) {
        state.volumeStep = step.clamped(to: DisplayControlConfig.stepRange)
        persistConfig()
    }

    public func setKeyStep(_ step: Int) {
        state.brightnessStep = step.clamped(to: DisplayControlConfig.stepRange)
        state.volumeStep = step.clamped(to: DisplayControlConfig.stepRange)
        persistConfig()
    }

    public func setSoftwareFallback(_ enabled: Bool) {
        state.softwareFallback = enabled
        if !enabled {
            // Turning the fallback off undoes the dimming it did (D3).
            perform(gamma.restoreAll())
        }
        persistConfig()
    }

    public func setInterceptBrightnessKeys(_ enabled: Bool) {
        state.interceptBrightnessKeys = enabled
        persistConfig()
    }

    public func setInterceptExternalVolumeKeys(_ enabled: Bool) {
        state.interceptExternalVolumeKeys = enabled
        persistConfig()
    }

    // MARK: Refresh

    private func screenParametersChanged() {
        guard let rt = runtime else { return }
        screenChangeDebounce?.cancel()
        screenChangeDebounce = rt.after(Self.screenChangeDebounceDelay, "screens.settled") { [weak self] in
            guard let self else { return }
            self.screenChangeDebounce = nil
            self.refreshRetry.reset()
            self.refreshDisplays()
        }
    }

    /// Reads Apple displays and modes on the work queue and external monitors from the
    /// worker. While a refresh runs, a newer one replaces it.
    public func refreshDisplays() {
        guard let rt = runtime else { return }
        refreshRetryHandle?.cancel()
        refreshRetryHandle = nil
        refreshGeneration &+= 1
        let generation = refreshGeneration
        state.isRefreshing = true
        rt.task("displays.refresh") { [weak self] in
            await self?.performRefresh(rt, generation: generation)
        }
    }

    private func isCurrent(_ rt: ModuleRuntime, _ generation: UInt64) -> Bool {
        runtime === rt && rt.isOpen && generation == refreshGeneration
    }

    private func performRefresh(_ rt: ModuleRuntime, generation: UInt64) async {
        await refreshLocalDisplays(rt)
        guard isCurrent(rt, generation) else { return }
        // Overlays follow the screens; they need not wait for the worker.
        reconcileEDROverlays()

        var fetched: [ExternalDisplayDescriptor]?
        if let worker {
            do {
                fetched = try await worker.listDisplays()
            } catch {
                rt.log.error("display list failed: \(String(describing: error), privacy: .public); keeping the last known displays")
            }
        }
        guard isCurrent(rt, generation) else { return }

        let outcome = ExternalDisplayPlan.plan(
            previous: state.externalDisplays,
            fetched: fetched,
            context: externalDisplayContext()
        )
        state.externalDisplays = outcome.displays
        state.isRefreshing = false
        syncRoutingSnapshot()
        scheduleRetry(outcome.needsRetry, rt)
    }

    private func scheduleRetry(_ needed: Bool, _ rt: ModuleRuntime) {
        guard needed else {
            refreshRetry.reset()
            return
        }
        guard let delay = refreshRetry.next() else {
            rt.log.info("displays still incomplete after \(RefreshRetry.delays.count) retries; waiting for the next screen change")
            return
        }
        refreshRetryHandle = rt.after(delay, "displays.retry") { [weak self] in
            self?.refreshRetryHandle = nil
            self?.refreshDisplays()
        }
    }

    /// Apple display brightness and display modes. A probe that fails or times out keeps
    /// what is shown.
    private func refreshLocalDisplays(_ rt: ModuleRuntime) async {
        let probe: DisplayProbe.Result
        do {
            probe = try await rt.blocking("displays.probe", timeout: .seconds(4), coalesce: true) {
                DisplayProbe.run()
            }
        } catch {
            rt.log.error("display probe failed: \(String(describing: error), privacy: .public)")
            return
        }
        guard runtime === rt else { return }

        let virtualIDs = Set(state.virtualDisplays.map(\.cgDisplayID))
        var appleList: [AppleDisplayInfo] = []
        var summaries: [ManagedDisplaySummary] = []
        for screen in NSScreen.screens {
            guard let cgID = Self.cgDisplayID(for: screen) else { continue }
            let isBuiltin = CGDisplayIsBuiltin(cgID) != 0
            let isVirtual = virtualIDs.contains(cgID)
            let name = screen.localizedName.isEmpty ? (isBuiltin ? String(localized: "Built-in Display") : String(localized: "Display \(cgID)")) : screen.localizedName
            let maxEDR = Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
            let supportsEDR = maxEDR > 1.01

            if !isVirtual, let brightness = probe.appleBrightness[cgID] {
                appleList.append(AppleDisplayInfo(
                    cgDisplayID: cgID,
                    name: name,
                    isBuiltin: isBuiltin,
                    brightness: brightness,
                    supportsEDR: supportsEDR,
                    maxEDRHeadroom: maxEDR,
                    edrBoost: state.edrBoostByDisplay[cgID] ?? 1.0
                ))
            }

            let modes = probe.modes[cgID] ?? DisplayProbe.Modes()
            summaries.append(ManagedDisplaySummary(
                cgDisplayID: cgID,
                name: name,
                isBuiltin: isBuiltin,
                isVirtual: isVirtual,
                supportsEDR: supportsEDR,
                maxEDRHeadroom: maxEDR,
                hiDPIModes: modes.hiDPI,
                standardModes: modes.standard
            ))
        }

        state.appleDisplays = appleList
        state.allDisplays = summaries
        syncRoutingSnapshot()
    }

    private func externalDisplayContext() -> ExternalDisplayPlan.Context {
        let appleIDs = Set(state.appleDisplays.map(\.cgDisplayID))
        let virtualIDs = Set(state.virtualDisplays.map(\.cgDisplayID))
        var names: [CGDirectDisplayID: String] = [:]
        var external: [CGDirectDisplayID] = []
        var online: Set<CGDirectDisplayID> = []
        for screen in NSScreen.screens {
            guard let cgID = Self.cgDisplayID(for: screen) else { continue }
            online.insert(cgID)
            names[cgID] = screen.localizedName
            if CGDisplayIsBuiltin(cgID) == 0, !appleIDs.contains(cgID), !virtualIDs.contains(cgID) {
                external.append(cgID)
            }
        }
        return ExternalDisplayPlan.Context(
            externalIDs: external,
            onlineIDs: online,
            appleIDs: appleIDs,
            screenNames: names,
            model: { (CGDisplayVendorNumber($0), CGDisplayModelNumber($0)) }
        )
    }

    // MARK: Media keys

    /// The handler stays registered while either key option is on. Without Accessibility the
    /// InputRouter keeps it and starts the lane when the permission comes back (K2).
    public func reconcileMediaKeyHandler() {
        guard let rt = runtime, state.interceptBrightnessKeys || state.interceptExternalVolumeKeys else {
            mediaKeyRegistration?.cancel()
            mediaKeyRegistration = nil
            return
        }
        guard mediaKeyRegistration == nil else { return }

        let snapshot = routingSnapshot
        // Stateless: each key is routed on its own, so a lane reset has nothing to clear.
        mediaKeyRegistration = rt.input.media("mediaKeys", priority: 50, onReset: { _ in }) { [weak self] keyCode, isKeyDown, _ in
            guard let command = MediaKeyCommand(keyCode: keyCode),
                  let target = Self.cgDisplayUnderCursor(),
                  snapshot.handles(command, on: target) else {
                return .passThrough
            }
            if isKeyDown {
                Task { @MainActor [weak self] in
                    self?.perform(command, on: target)
                }
            }
            return .swallow
        }
    }

    private func perform(_ command: MediaKeyCommand, on cgDisplayID: CGDirectDisplayID) {
        guard runtime != nil else { return }
        switch command {
        case .brightness(let delta):
            adjustExternalBrightness(cgDisplayID: cgDisplayID, direction: delta)
        case .volume(let delta):
            adjustExternalVolume(cgDisplayID: cgDisplayID, direction: delta)
        case .toggleMute:
            toggleExternalMute(cgDisplayID: cgDisplayID, showHUD: true)
        }
    }

    private func syncRoutingSnapshot() {
        routingSnapshot.update(
            externalDisplays: state.externalDisplays,
            appleDisplayIDs: Set(state.appleDisplays.map(\.cgDisplayID)),
            interceptBrightness: state.interceptBrightnessKeys,
            interceptVolume: state.interceptExternalVolumeKeys
        )
    }

    private nonisolated static func cgDisplayUnderCursor() -> CGDirectDisplayID? {
        guard let event = CGEvent(source: nil) else { return nil }
        let loc = event.location
        var count: UInt32 = 0
        var displayIDs = Array(repeating: CGDirectDisplayID(0), count: 16)
        guard CGGetActiveDisplayList(UInt32(displayIDs.count), &displayIDs, &count) == .success else {
            return nil
        }
        for did in displayIDs.prefix(min(Int(count), displayIDs.count)) where CGDisplayBounds(did).contains(loc) {
            return did
        }
        return nil
    }

    // MARK: Apple displays

    public func setAppleDisplayBrightness(cgDisplayID: CGDirectDisplayID, value: Double) {
        let clamped = value.clamped(to: 0...1, nanDefault: 1)
        if let idx = state.appleDisplays.firstIndex(where: { $0.cgDisplayID == cgDisplayID }) {
            state.appleDisplays[idx].brightness = clamped
        }
        guard let rt = runtime else { return }
        // DisplayServices talks to the display; keep it off main. Queued work applies the
        // newest value per display, so slider drags cannot pile up.
        appleBrightnessTargets.set(cgDisplayID, Float(clamped))
        let targets = appleBrightnessTargets
        rt.task("appleBrightness") {
            do {
                try await rt.blocking("appleBrightness.set", coalesce: true) {
                    DisplayProbe.setAppleBrightness(targets.drain())
                }
            } catch {
                rt.log.error("setting Apple display brightness failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: External displays

    public func adjustExternalBrightness(cgDisplayID: CGDirectDisplayID, direction: Int) {
        guard let display = state.externalDisplays.first(where: { $0.cgDisplayID == cgDisplayID }) else { return }
        let nextVal = (display.brightness + direction * state.brightnessStep).clamped(to: 0...100)
        setExternalBrightness(displayIndex: display.index, percent: nextVal, showHUD: true)
    }

    public func setExternalBrightness(displayIndex: UInt32, percent: Int, showHUD: Bool = false) {
        let clamped = percent.clamped(to: 0...100)
        guard let pos = state.externalDisplays.firstIndex(where: { $0.index == displayIndex }) else { return }
        state.externalDisplays[pos].brightness = clamped
        let display = state.externalDisplays[pos]

        if showHUD {
            HUDController.shared.show(
                symbol: "sun.max.fill",
                title: .verbatim(display.name),
                value: Double(clamped) / 100.0,
                subtitle: .verbatim("\(clamped)%")
            )
        }

        guard let rt = runtime else { return }
        let key = DDCWriteKey(displayIndex: displayIndex, kind: .brightness)
        pendingDDCWrites[key]?.cancel()
        pendingDDCWrites[key] = rt.after(.milliseconds(50), "ddc.brightness") { [weak self] in
            guard let self else { return }
            self.pendingDDCWrites.removeValue(forKey: key)
            self.writeBrightness(display, percent: clamped)
        }
    }

    private func writeBrightness(_ display: ExternalDisplayDescriptor, percent: Int) {
        guard let rt = runtime else { return }
        let cgID = display.cgDisplayID
        guard display.supportsDDC, let worker else {
            recordBrightness(.failed, cgID: cgID, percent: percent)
            return
        }
        let handle = display.index
        let maxValue = max(1, display.brightnessMax)
        rt.task("ddc.brightness.write") { [weak self] in
            let outcome: DDCWriteOutcome
            do {
                outcome = try await worker.setBrightness(handle: handle, percent: percent, maxValue: maxValue) ? .applied : .failed
            } catch let error as XPCCallError where error == .superseded {
                outcome = .superseded
            } catch {
                rt.log.error("brightness write failed: \(String(describing: error), privacy: .public)")
                outcome = .failed
            }
            guard let self, self.runtime === rt else { return }
            self.recordBrightness(outcome, cgID: cgID, percent: percent)
        }
    }

    private func recordBrightness(_ outcome: DDCWriteOutcome, cgID: CGDirectDisplayID, percent: Int) {
        perform(gamma.record(outcome, display: cgID, percent: percent, fallbackEnabled: state.softwareFallback))
    }

    public func adjustExternalVolume(cgDisplayID: CGDirectDisplayID, direction: Int) {
        guard let display = state.externalDisplays.first(where: { $0.cgDisplayID == cgDisplayID }) else { return }
        let nextVal = (display.volume + direction * state.volumeStep).clamped(to: 0...100)
        if display.isMuted && nextVal > 0 {
            setExternalMuted(displayIndex: display.index, muted: false, showHUD: false)
        }
        setExternalVolume(displayIndex: display.index, percent: nextVal, showHUD: true)
    }

    public func setExternalVolume(displayIndex: UInt32, percent: Int, showHUD: Bool = false) {
        let clamped = percent.clamped(to: 0...100)
        guard let pos = state.externalDisplays.firstIndex(where: { $0.index == displayIndex }) else { return }
        state.externalDisplays[pos].volume = clamped
        let display = state.externalDisplays[pos]

        if showHUD {
            HUDController.shared.show(
                symbol: clamped == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                title: .verbatim(display.name),
                value: Double(clamped) / 100.0,
                subtitle: "Volume \(clamped)%"
            )
        }

        guard display.supportsDDC, let rt = runtime else { return }
        let key = DDCWriteKey(displayIndex: displayIndex, kind: .volume)
        let maxValue = max(1, display.volumeMax)
        pendingDDCWrites[key]?.cancel()
        pendingDDCWrites[key] = rt.after(.milliseconds(50), "ddc.volume") { [weak self] in
            guard let self else { return }
            self.pendingDDCWrites.removeValue(forKey: key)
            self.sendToWorker("ddc.volume.write", "volume") { worker in
                try await worker.setVolume(handle: displayIndex, percent: clamped, maxValue: maxValue)
            }
        }
    }

    public func toggleExternalMute(cgDisplayID: CGDirectDisplayID, showHUD: Bool = true) {
        guard let display = state.externalDisplays.first(where: { $0.cgDisplayID == cgDisplayID }) else { return }
        setExternalMuted(displayIndex: display.index, muted: !display.isMuted, showHUD: showHUD)
    }

    public func setExternalMuted(displayIndex: UInt32, muted: Bool, showHUD: Bool = false) {
        guard let pos = state.externalDisplays.firstIndex(where: { $0.index == displayIndex }) else { return }
        state.externalDisplays[pos].isMuted = muted
        let display = state.externalDisplays[pos]

        if showHUD {
            let status: LocalizedStringResource = muted ? "Muted" : "Sound On"
            HUDController.shared.show(
                symbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                title: .verbatim(display.name),
                subtitle: status
            )
        }
        guard display.supportsDDC else { return }
        sendToWorker("ddc.mute.write", "mute") { worker in
            try await worker.setMuted(handle: displayIndex, muted: muted)
        }
    }

    public func setExternalInputSource(displayIndex: UInt32, source: DisplayInputSource) {
        guard let pos = state.externalDisplays.firstIndex(where: { $0.index == displayIndex }) else { return }
        state.externalDisplays[pos].inputSource = Int(source.id)
        let display = state.externalDisplays[pos]

        HUDController.shared.show(
            symbol: "rectangle.connected.to.line.below",
            title: .verbatim(display.name),
            subtitle: .verbatim(source.name)
        )
        guard display.supportsDDC else { return }
        sendToWorker("ddc.input.write", "input source") { worker in
            try await worker.setInputSource(handle: displayIndex, sourceCode: source.id)
        }
    }

    /// A write whose failure only gets logged.
    private func sendToWorker(
        _ label: StaticString,
        _ what: String,
        _ call: @escaping @Sendable (DisplayWorkerClient) async throws -> Bool
    ) {
        guard let rt = runtime, let worker else { return }
        rt.task(label) {
            do {
                if try await call(worker) == false {
                    rt.log.info("the monitor refused the \(what, privacy: .public) change")
                }
            } catch let error as XPCCallError where error == .superseded {
                // A newer value replaced this one.
            } catch {
                rt.log.error("\(what, privacy: .public) write failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: Software dimming

    private func perform(_ step: SoftwareGammaBook.Step?) {
        switch step {
        case .apply(let cgID, let percent):
            Self.setGamma(cgID, percent: percent)
        case .restore(let reapply):
            CGDisplayRestoreColorSyncSettings()
            for (cgID, percent) in reapply {
                Self.setGamma(cgID, percent: percent)
            }
        case nil:
            break
        }
    }

    private static func setGamma(_ cgID: CGDirectDisplayID, percent: Int) {
        let maxVal = CGGammaValue(SoftwareGammaBook.gammaMax(percent: percent))
        CGSetDisplayTransferByFormula(cgID, 0, maxVal, 1.0, 0, maxVal, 1.0, 0, maxVal, 1.0)
    }

    // MARK: Display modes

    public func switchDisplayMode(cgDisplayID: CGDirectDisplayID, option: DisplayModeOption) {
        guard let rt = runtime else { return }
        rt.task("displays.switchMode") { [weak self] in
            let switched: Bool
            do {
                switched = try await rt.blocking("displays.switchMode", timeout: .seconds(10)) {
                    DisplayProbe.switchMode(cgDisplayID, to: option)
                }
            } catch {
                rt.log.error("switching display mode failed: \(String(describing: error), privacy: .public)")
                return
            }
            guard switched, let self, self.runtime === rt else { return }
            let displayName = self.state.allDisplays.first(where: { $0.cgDisplayID == cgDisplayID })?.name ?? String(localized: "Display")
            HUDController.shared.show(
                symbol: "display",
                title: .verbatim(displayName),
                subtitle: .verbatim(option.label)
            )
            await self.refreshLocalDisplays(rt)
        }
    }

    // MARK: EDR

    public func setEDRBoost(cgDisplayID: CGDirectDisplayID, boost: Double) {
        let clamped = EDRRenderPolicy.clamp(boost)
        state.edrBoostByDisplay[cgDisplayID] = clamped
        if let idx = state.appleDisplays.firstIndex(where: { $0.cgDisplayID == cgDisplayID }) {
            state.appleDisplays[idx].edrBoost = clamped
        }
        reconcileEDROverlays()
    }

    public func setEDRBoostEnabled(cgDisplayID: CGDirectDisplayID, enabled: Bool) {
        let headroom = state.appleDisplays.first { $0.cgDisplayID == cgDisplayID }?.maxEDRHeadroom ?? 2.0
        setEDRBoost(cgDisplayID: cgDisplayID, boost: enabled ? min(2.0, headroom) : 1.0)
    }

    private func reconcileEDROverlays() {
        guard runtime != nil else { return }
        var activeScreensByID: [CGDirectDisplayID: NSScreen] = [:]
        for screen in NSScreen.screens {
            if let cgID = Self.cgDisplayID(for: screen) {
                activeScreensByID[cgID] = screen
            }
        }

        for (did, overlay) in Array(edrOverlays) {
            let boost = state.edrBoostByDisplay[did] ?? 1.0
            if boost <= 1.01 || activeScreensByID[did] == nil {
                overlay.close()
                edrOverlays.removeValue(forKey: did)
            }
        }

        for (did, boost) in state.edrBoostByDisplay where boost > 1.01 {
            guard let screen = activeScreensByID[did],
                  screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.01 else {
                continue
            }
            if let existing = edrOverlays[did] {
                existing.update(screen: screen, boost: boost)
            } else if let created = EDROverlayWindow(screen: screen) {
                created.update(screen: screen, boost: boost)
                edrOverlays[did] = created
            }
        }
    }

    // MARK: Virtual displays

    public func createVirtualDisplay(name: String, width: UInt32, height: UInt32, ppi: UInt32, hiDPI: Bool) {
        guard let rt = runtime else {
            state.lastVirtualDisplayError = String(localized: "Turn on Displays to add a virtual display.")
            return
        }
        let serial = VirtualDisplaySerial.make(
            name: name,
            width: width,
            height: height,
            hiDPI: hiDPI,
            inUse: Set(state.virtualDisplays.map(\.serialNumber))
        )
        var displayID: UInt32 = 0
        // Not moved to the work queue: CGVirtualDisplay is private and its thread rules are
        // unknown. The bridge catches its exceptions and returns nil on any failure (D7).
        let handle = name.withCString { cName in
            RigCreateVirtualDisplay(cName, width, height, ppi, hiDPI, serial, &displayID)
        }
        guard let handle, displayID != 0 else {
            rt.log.error("virtual display \(width)x\(height) could not be created")
            state.lastVirtualDisplayError = String(localized: "Could not create the virtual display. The Virtual Display API may be unavailable on this macOS build.")
            return
        }
        state.lastVirtualDisplayError = nil
        let entry = VirtualDisplayEntry(
            id: UUID(),
            name: name,
            width: width,
            height: height,
            ppi: ppi,
            hiDPI: hiDPI,
            cgDisplayID: displayID,
            serialNumber: serial
        )
        virtualDisplayHandles[entry.id] = handle as AnyObject
        state.virtualDisplays.append(entry)

        HUDController.shared.show(
            symbol: "display.2",
            title: "Virtual Display Added",
            subtitle: .verbatim("\(width) × \(height)\(hiDPI ? " HiDPI" : "")")
        )
        rt.after(.milliseconds(350), "virtualDisplay.added") { [weak self] in
            self?.refreshDisplays()
        }
    }

    public func removeVirtualDisplay(id: UUID) {
        virtualDisplayHandles.removeValue(forKey: id)
        state.virtualDisplays.removeAll { $0.id == id }
        runtime?.after(.milliseconds(250), "virtualDisplay.removed") { [weak self] in
            self?.refreshDisplays()
        }
    }

    // MARK: Helpers

    private static func cgDisplayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(num.uint32Value)
    }

    // MARK: UI

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        if configStore == nil {
            configStore = ModuleConfigStore(moduleID: id, store: context.configStore)
        }
        return AnyView(DisplayControlSettingsView(module: self, state: state, context: context))
    }

    public func makeControls(_ context: ModuleSettingsContext) -> [ControlCenterItem] {
        guard !state.appleDisplays.isEmpty || !state.externalDisplays.isEmpty else { return [] }
        return [
            ControlCenterItem(id: "display", width: .full) {
                DisplayControlCard(module: self, state: state)
            }
        ]
    }
}
