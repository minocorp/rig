import AppKit
import CoreGraphics
import CoreKit
import CoreUI
import Foundation
import Metal
import Observation
import PlatformCBridge
import QuartzCore
import RigIPC
import SwiftUI

public struct AppleDisplayInfo: Identifiable, Equatable, Sendable {
    public var id: CGDirectDisplayID { cgDisplayID }
    public let cgDisplayID: CGDirectDisplayID
    public let name: String
    public let isBuiltin: Bool
    public var brightness: Double
    public let supportsEDR: Bool
    public let maxEDRHeadroom: Double
    public var edrBoost: Double
}

public struct DisplayModeOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let width: Int
    public let height: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let isHiDPI: Bool
    public let isCurrent: Bool
    public let ioDisplayModeID: Int32

    public var label: String {
        let hz = refreshRate > 1 ? " · \(Int(refreshRate.rounded())) Hz" : ""
        let tag = isHiDPI ? " HiDPI" : ""
        return "\(width) × \(height)\(tag)\(hz)"
    }
}

public struct ManagedDisplaySummary: Identifiable, Equatable, Sendable {
    public var id: CGDirectDisplayID { cgDisplayID }
    public let cgDisplayID: CGDirectDisplayID
    public let name: String
    public let isBuiltin: Bool
    public let isVirtual: Bool
    public let supportsEDR: Bool
    public let maxEDRHeadroom: Double
    public let hiDPIModes: [DisplayModeOption]
    public let standardModes: [DisplayModeOption]
}

public struct VirtualDisplayEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let width: UInt32
    public let height: UInt32
    public let ppi: UInt32
    public let hiDPI: Bool
    public let cgDisplayID: CGDirectDisplayID
}

private struct DisplayControlConfig: Codable, Equatable, Sendable {
    var brightnessStep: Int = 6
    var volumeStep: Int = 6
    var softwareFallback: Bool = true
    var interceptBrightnessKeys: Bool = true
    var interceptExternalVolumeKeys: Bool = false
}

@MainActor
@Observable
public final class DisplayControlState {
    public var appleDisplays: [AppleDisplayInfo] = []
    public var externalDisplays: [ExternalDisplayDescriptor] = []
    public var allDisplays: [ManagedDisplaySummary] = []
    public var edrBoostByDisplay: [CGDirectDisplayID: Double] = [:]
    public var virtualDisplays: [VirtualDisplayEntry] = []
    public var isRefreshing: Bool = false
    public var lastVirtualDisplayError: String?

    public var brightnessStep: Int = 6
    public var volumeStep: Int = 6
    public var softwareFallback: Bool = true
    public var interceptBrightnessKeys: Bool = true
    public var interceptExternalVolumeKeys: Bool = false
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

    func setBrightness(displayIndex: UInt32, percent: Int, maxValue: Int, completion: @escaping @Sendable (Bool) -> Void) {
        let conn = getOrCreateConnection()
        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in
            completion(false)
        }) as? RigDisplayWorkerProtocol else {
            completion(false)
            return
        }
        proxy.setBrightness(displayIndex: displayIndex, percent: percent, maxValue: maxValue) { ok in
            completion(ok)
        }
    }

    func setVolume(displayIndex: UInt32, percent: Int, maxValue: Int, completion: @escaping @Sendable (Bool) -> Void) {
        let conn = getOrCreateConnection()
        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in
            completion(false)
        }) as? RigDisplayWorkerProtocol else {
            completion(false)
            return
        }
        proxy.setVolume(displayIndex: displayIndex, percent: percent, maxValue: maxValue) { ok in
            completion(ok)
        }
    }

    func setMuted(displayIndex: UInt32, muted: Bool, completion: @escaping @Sendable (Bool) -> Void) {
        let conn = getOrCreateConnection()
        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in
            completion(false)
        }) as? RigDisplayWorkerProtocol else {
            completion(false)
            return
        }
        proxy.setMuted(displayIndex: displayIndex, muted: muted) { ok in
            completion(ok)
        }
    }

    func setInputSource(displayIndex: UInt32, sourceCode: UInt16, completion: @escaping @Sendable (Bool) -> Void) {
        let conn = getOrCreateConnection()
        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in
            completion(false)
        }) as? RigDisplayWorkerProtocol else {
            completion(false)
            return
        }
        proxy.setInputSource(displayIndex: displayIndex, sourceCode: sourceCode) { ok in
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
        conn.interruptionHandler = { [weak self] in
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

private final class MediaKeyRoutingSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var externalDisplayByCGID: [CGDirectDisplayID: UInt32] = [:]
    private var ddcCapableCGIDs: Set<CGDirectDisplayID> = []
    private var appleManagedCGIDs: Set<CGDirectDisplayID> = []
    private var interceptBrightness: Bool = true
    private var interceptVolume: Bool = false

    func update(
        externalDisplays: [ExternalDisplayDescriptor],
        appleDisplayIDs: Set<CGDirectDisplayID>,
        interceptBrightness: Bool,
        interceptVolume: Bool
    ) {
        var map: [CGDirectDisplayID: UInt32] = [:]
        var ddcSet: Set<CGDirectDisplayID> = []
        for d in externalDisplays where d.cgDisplayID != 0 {
            map[d.cgDisplayID] = d.index
            if d.supportsDDC {
                ddcSet.insert(d.cgDisplayID)
            }
        }
        lock.lock()
        externalDisplayByCGID = map
        ddcCapableCGIDs = ddcSet
        appleManagedCGIDs = appleDisplayIDs
        self.interceptBrightness = interceptBrightness
        self.interceptVolume = interceptVolume
        lock.unlock()
    }

    func matchBrightnessTarget(_ cgID: CGDirectDisplayID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard interceptBrightness else { return false }
        if appleManagedCGIDs.contains(cgID) { return false }
        return externalDisplayByCGID[cgID] != nil
    }

    func matchVolumeTarget(_ cgID: CGDirectDisplayID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard interceptVolume else { return false }
        return ddcCapableCGIDs.contains(cgID)
    }
}

@MainActor
private final class EDROverlayWindow {
    private let displayID: CGDirectDisplayID
    private let window: NSWindow
    private let metalLayer: CAMetalLayer
    private let commandQueue: MTLCommandQueue?

    init?(screen: NSScreen, displayID: CGDirectDisplayID) {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.displayID = displayID
        self.commandQueue = device.makeCommandQueue()

        let w = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        w.level = .statusBar
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.sharingType = .none
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isReleasedWhenClosed = false

        let hostView = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        hostView.wantsLayer = true

        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        layer.wantsExtendedDynamicRangeContent = true
        layer.isOpaque = false
        layer.backgroundColor = NSColor.clear.cgColor
        layer.framebufferOnly = true
        layer.drawableSize = CGSize(width: 4, height: 4)
        layer.frame = hostView.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]

        hostView.layer = layer
        w.contentView = hostView

        self.window = w
        self.metalLayer = layer
    }

    func update(screen: NSScreen, boost: Double) {
        window.setFrame(screen.frame, display: false)
        metalLayer.frame = NSRect(origin: .zero, size: screen.frame.size)
        renderHeadroom(boost: boost)
        window.orderFrontRegardless()
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }

    private func renderHeadroom(boost: Double) {
        guard let queue = commandQueue,
              let drawable = metalLayer.nextDrawable(),
              let cmdBuffer = queue.makeCommandBuffer() else {
            return
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let clamped = max(1.0, min(2.0, boost))
        let alpha = 0.002
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: clamped * alpha,
            green: clamped * alpha,
            blue: clamped * alpha,
            alpha: alpha
        )
        if let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: pass) {
            encoder.endEncoding()
        }
        cmdBuffer.present(drawable)
        cmdBuffer.commit()
    }
}

@MainActor
public final class DisplayControlModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.display,
        name: "Displays",
        symbolName: "display",
        optionalPermissions: [.accessibility],
        inputLanes: [.media],
        supportsControlCenter: true
    )

    public let state = DisplayControlState()

    private weak var moduleContext: ModuleContext?
    private var runtime: ModuleRuntime?
    private var mediaKeyRegistration: InputRegistration?
    private let xpcClient = DisplayXPCClient()
    private let routingSnapshot = MediaKeyRoutingSnapshot()
    private var config = DisplayControlConfig()

    private var screenObserver: NSObjectProtocol?
    private var appActiveObserver: NSObjectProtocol?
    private var axDistributedObserver: NSObjectProtocol?

    private enum DDCWriteKind: Hashable {
        case brightness
        case volume
    }
    private struct DDCWriteKey: Hashable {
        let displayIndex: UInt32
        let kind: DDCWriteKind
    }
    private var pendingDDCWrites: [DDCWriteKey: Task<Void, Never>] = [:]
    private var appliedSoftwareGamma = false

    private var edrOverlays: [CGDirectDisplayID: EDROverlayWindow] = [:]

    private var virtualDisplayHandles: [UUID: AnyObject] = [:]

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        let context = rt.context
        moduleContext = context
        runtime = rt
        loadConfig(from: context.configStore)
        refreshDisplays()
        reconcileMediaKeyHandler()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshDisplays()
                self?.reconcileEDROverlays()
            }
        }

        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reconcileMediaKeyHandler()
            }
        }

        axDistributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                self?.reconcileMediaKeyHandler()
            }
        }
    }

    public func willStop(_ rt: ModuleRuntime) async {
        mediaKeyRegistration?.cancel()
        mediaKeyRegistration = nil
        runtime = nil

        if let o = screenObserver {
            NotificationCenter.default.removeObserver(o)
            screenObserver = nil
        }
        if let o = appActiveObserver {
            NotificationCenter.default.removeObserver(o)
            appActiveObserver = nil
        }
        if let o = axDistributedObserver {
            DistributedNotificationCenter.default().removeObserver(o)
            axDistributedObserver = nil
        }

        for task in pendingDDCWrites.values {
            task.cancel()
        }
        pendingDDCWrites.removeAll()

        for overlay in edrOverlays.values {
            overlay.close()
        }
        edrOverlays.removeAll()
        state.edrBoostByDisplay.removeAll()

        virtualDisplayHandles.removeAll()
        state.virtualDisplays.removeAll()

        if appliedSoftwareGamma {
            CGDisplayRestoreColorSyncSettings()
            appliedSoftwareGamma = false
        }

        xpcClient.invalidate()
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        let context = rt.context
        loadConfig(from: context.configStore)
        syncRoutingSnapshot()
        reconcileMediaKeyHandler()
    }

    private func loadConfig(from store: ConfigStore) {
        var loaded = store.decodeModuleConfig(DisplayControlConfig.self, moduleID: id, default: DisplayControlConfig())
        if let step = store.moduleValue(moduleID: id, key: "brightnessStep")?.intValue {
            loaded.brightnessStep = max(2, min(20, step))
        }
        if let fallback = store.moduleValue(moduleID: id, key: "softwareFallback")?.boolValue {
            loaded.softwareFallback = fallback
        }
        config = loaded
        state.brightnessStep = config.brightnessStep
        state.volumeStep = config.volumeStep
        state.softwareFallback = config.softwareFallback
        state.interceptBrightnessKeys = config.interceptBrightnessKeys
        state.interceptExternalVolumeKeys = config.interceptExternalVolumeKeys
    }

    private func persistConfig() {
        config.brightnessStep = state.brightnessStep
        config.volumeStep = state.volumeStep
        config.softwareFallback = state.softwareFallback
        config.interceptBrightnessKeys = state.interceptBrightnessKeys
        config.interceptExternalVolumeKeys = state.interceptExternalVolumeKeys
        moduleContext?.configStore.encodeModuleConfig(config, moduleID: id)
        syncRoutingSnapshot()
        reconcileMediaKeyHandler()
    }

    public func setBrightnessStep(_ step: Int) {
        state.brightnessStep = max(2, min(20, step))
        persistConfig()
    }

    public func setVolumeStep(_ step: Int) {
        state.volumeStep = max(2, min(20, step))
        persistConfig()
    }

    public func setSoftwareFallback(_ enabled: Bool) {
        state.softwareFallback = enabled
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

    public func refreshDisplays() {
        state.isRefreshing = true
        refreshAppleDisplaysAndModes()

        let appleIDs = Set(state.appleDisplays.map(\.cgDisplayID))
        let screenMap = Self.screenNameByCGDisplayID()
        let fallbackExternalIDs = Self.externalNonAppleCGDisplayIDs(excluding: appleIDs, excludingVirtual: Set(state.virtualDisplays.map(\.cgDisplayID)))

        xpcClient.listExternalDisplays { [weak self] decoded in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.state.isRefreshing = false
                if let decoded, !decoded.isEmpty {
                    let merged = decoded.compactMap { desc -> ExternalDisplayDescriptor? in
                        if appleIDs.contains(desc.cgDisplayID) && !desc.supportsDDC {
                            return nil
                        }
                        var copy = desc
                        if copy.cgDisplayID == 0, fallbackExternalIDs.indices.contains(Int(copy.index)) {
                            copy.cgDisplayID = fallbackExternalIDs[Int(copy.index)]
                        }
                        if copy.name.hasPrefix("External Display"),
                           let localized = screenMap[copy.cgDisplayID],
                           !localized.isEmpty {
                            copy.name = localized
                        }
                        return copy
                    }
                    self.state.externalDisplays = merged
                } else {
                    self.populateFallbackExternalDisplays(fallbackExternalIDs, screenNames: screenMap)
                }
                self.syncRoutingSnapshot()
                self.reconcileEDROverlays()
            }
        }
    }

    private func refreshAppleDisplaysAndModes() {
        let virtualIDs = Set(state.virtualDisplays.map(\.cgDisplayID))
        var appleList: [AppleDisplayInfo] = []
        var summaries: [ManagedDisplaySummary] = []

        for screen in NSScreen.screens {
            guard let cgID = Self.cgDisplayID(for: screen) else { continue }
            let isBuiltin = CGDisplayIsBuiltin(cgID) != 0
            let isVirtual = virtualIDs.contains(cgID)
            let name = screen.localizedName.isEmpty ? (isBuiltin ? "Built-in Display" : "Display \(cgID)") : screen.localizedName
            let maxEDR = Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
            let supportsEDR = maxEDR > 1.01

            var appleBright: Float = 0
            if !isVirtual && RigAppleDisplayGetBrightness(cgID, &appleBright) {
                let boost = state.edrBoostByDisplay[cgID] ?? 1.0
                appleList.append(AppleDisplayInfo(
                    cgDisplayID: cgID,
                    name: name,
                    isBuiltin: isBuiltin,
                    brightness: Double(max(0, min(1, appleBright))),
                    supportsEDR: supportsEDR,
                    maxEDRHeadroom: maxEDR,
                    edrBoost: boost
                ))
            }

            let modes = Self.enumerateModes(for: cgID)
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

    private func populateFallbackExternalDisplays(_ cgIDs: [CGDirectDisplayID], screenNames: [CGDirectDisplayID: String]) {
        state.externalDisplays = cgIDs.enumerated().map { idx, cgID in
            let existing = state.externalDisplays.first { $0.cgDisplayID == cgID }
            let name = screenNames[cgID] ?? "External Display \(idx + 1)"
            return ExternalDisplayDescriptor(
                index: UInt32(idx),
                cgDisplayID: cgID,
                vendorID: CGDisplayVendorNumber(cgID),
                productID: CGDisplayModelNumber(cgID),
                name: name,
                supportsDDC: false,
                brightness: existing?.brightness ?? 100,
                brightnessMax: existing?.brightnessMax ?? 100,
                volume: existing?.volume ?? 50,
                volumeMax: existing?.volumeMax ?? 100,
                isMuted: existing?.isMuted ?? false,
                inputSource: existing?.inputSource ?? 0
            )
        }
    }

    public func reconcileMediaKeyHandler() {
        guard let context = moduleContext else { return }
        let hasAX = context.permissionCenter.accessibilityGranted
        let wantsAny = state.interceptBrightnessKeys || state.interceptExternalVolumeKeys

        mediaKeyRegistration?.cancel()
        mediaKeyRegistration = nil
        guard hasAX && wantsAny, let runtime else {
            return
        }

        let snapshot = routingSnapshot
        // Stateless: each key is routed on its own, so a lane reset has nothing to clear.
        mediaKeyRegistration = runtime.input.media("mediaKeys", priority: 50, onReset: { _ in }) { [weak self] keyCode, isKeyDown, _ in
            guard keyCode == 0 || keyCode == 1 || keyCode == 2 || keyCode == 3 || keyCode == 7 else {
                return .passThrough
            }
            guard let targetCGID = Self.cgDisplayUnderCursorNonisolated() else {
                return .passThrough
            }

            if keyCode == 2 || keyCode == 3 {
                guard snapshot.matchBrightnessTarget(targetCGID) else {
                    return .passThrough
                }
                if isKeyDown {
                    let delta = keyCode == 2 ? 1 : -1
                    Task { @MainActor [weak self] in
                        self?.adjustExternalBrightness(cgDisplayID: targetCGID, direction: delta)
                    }
                }
                return .swallow
            }

            if keyCode == 0 || keyCode == 1 || keyCode == 7 {
                guard snapshot.matchVolumeTarget(targetCGID) else {
                    return .passThrough
                }
                if isKeyDown {
                    Task { @MainActor [weak self] in
                        if keyCode == 7 {
                            self?.toggleExternalMute(cgDisplayID: targetCGID, showHUD: true)
                        } else {
                            let delta = keyCode == 0 ? 1 : -1
                            self?.adjustExternalVolume(cgDisplayID: targetCGID, direction: delta)
                        }
                    }
                }
                return .swallow
            }

            return .passThrough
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

    private nonisolated static func cgDisplayUnderCursorNonisolated() -> CGDirectDisplayID? {
        guard let event = CGEvent(source: nil) else { return nil }
        let loc = event.location
        var count: UInt32 = 0
        var displayIDs = Array(repeating: CGDirectDisplayID(0), count: 16)
        guard CGGetActiveDisplayList(UInt32(displayIDs.count), &displayIDs, &count) == .success else {
            return nil
        }
        for i in 0..<Int(count) {
            let did = displayIDs[i]
            if CGDisplayBounds(did).contains(loc) {
                return did
            }
        }
        return nil
    }

    public func setAppleDisplayBrightness(cgDisplayID: CGDirectDisplayID, value: Double) {
        let clamped = max(0.0, min(1.0, value))
        if let idx = state.appleDisplays.firstIndex(where: { $0.cgDisplayID == cgDisplayID }) {
            state.appleDisplays[idx].brightness = clamped
        }
        _ = RigAppleDisplaySetBrightness(cgDisplayID, Float(clamped))
    }

    public func adjustExternalBrightness(cgDisplayID: CGDirectDisplayID, direction: Int) {
        guard let display = state.externalDisplays.first(where: { $0.cgDisplayID == cgDisplayID }) else { return }
        let nextVal = max(0, min(100, display.brightness + direction * state.brightnessStep))
        setExternalBrightness(displayIndex: display.index, percent: nextVal, showHUD: true)
    }

    public func setExternalBrightness(displayIndex: UInt32, percent: Int, showHUD: Bool = false) {
        let clamped = max(0, min(100, percent))
        guard let pos = state.externalDisplays.firstIndex(where: { $0.index == displayIndex }) else { return }
        state.externalDisplays[pos].brightness = clamped
        let display = state.externalDisplays[pos]

        if showHUD {
            HUDController.shared.show(
                symbol: "sun.max.fill",
                title: display.name,
                value: Double(clamped) / 100.0,
                subtitle: "\(clamped)%"
            )
        }

        let key = DDCWriteKey(displayIndex: displayIndex, kind: .brightness)
        pendingDDCWrites[key]?.cancel()
        let maxVal = max(1, display.brightnessMax)
        let cgID = display.cgDisplayID
        let allowFallback = state.softwareFallback
        let supportsDDC = display.supportsDDC

        pendingDDCWrites[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self else { return }
            self.pendingDDCWrites.removeValue(forKey: key)

            if supportsDDC {
                self.xpcClient.setBrightness(displayIndex: displayIndex, percent: clamped, maxValue: maxVal) { [weak self] ok in
                    if !ok && allowFallback {
                        Task { @MainActor [weak self] in
                            self?.applySoftwareGamma(cgDisplayID: cgID, percent: clamped)
                        }
                    }
                }
            } else if allowFallback {
                self.applySoftwareGamma(cgDisplayID: cgID, percent: clamped)
            }
        }
    }

    public func adjustExternalVolume(cgDisplayID: CGDirectDisplayID, direction: Int) {
        guard let display = state.externalDisplays.first(where: { $0.cgDisplayID == cgDisplayID }) else { return }
        let nextVal = max(0, min(100, display.volume + direction * state.volumeStep))
        if display.isMuted && nextVal > 0 {
            setExternalMuted(displayIndex: display.index, muted: false, showHUD: false)
        }
        setExternalVolume(displayIndex: display.index, percent: nextVal, showHUD: true)
    }

    public func setExternalVolume(displayIndex: UInt32, percent: Int, showHUD: Bool = false) {
        let clamped = max(0, min(100, percent))
        guard let pos = state.externalDisplays.firstIndex(where: { $0.index == displayIndex }) else { return }
        state.externalDisplays[pos].volume = clamped
        let display = state.externalDisplays[pos]

        if showHUD {
            HUDController.shared.show(
                symbol: clamped == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                title: display.name,
                value: Double(clamped) / 100.0,
                subtitle: "Volume \(clamped)%"
            )
        }

        let key = DDCWriteKey(displayIndex: displayIndex, kind: .volume)
        pendingDDCWrites[key]?.cancel()
        let maxVal = max(1, display.volumeMax)

        pendingDDCWrites[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self else { return }
            self.pendingDDCWrites.removeValue(forKey: key)
            self.xpcClient.setVolume(displayIndex: displayIndex, percent: clamped, maxValue: maxVal) { _ in }
        }
    }

    public func toggleExternalMute(cgDisplayID: CGDirectDisplayID, showHUD: Bool = true) {
        guard let display = state.externalDisplays.first(where: { $0.cgDisplayID == cgDisplayID }) else { return }
        setExternalMuted(displayIndex: display.index, muted: !display.isMuted, showHUD: showHUD)
    }

    public func setExternalMuted(displayIndex: UInt32, muted: Bool, showHUD: Bool = false) {
        guard let pos = state.externalDisplays.firstIndex(where: { $0.index == displayIndex }) else { return }
        state.externalDisplays[pos].isMuted = muted
        let name = state.externalDisplays[pos].name

        if showHUD {
            HUDController.shared.show(
                symbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                title: name,
                subtitle: muted ? "Monitor Muted" : "Monitor Unmuted"
            )
        }
        xpcClient.setMuted(displayIndex: displayIndex, muted: muted) { _ in }
    }

    public func setExternalInputSource(displayIndex: UInt32, source: DisplayInputSource) {
        guard let pos = state.externalDisplays.firstIndex(where: { $0.index == displayIndex }) else { return }
        state.externalDisplays[pos].inputSource = Int(source.id)
        let name = state.externalDisplays[pos].name

        HUDController.shared.show(
            symbol: "rectangle.connected.to.line.below",
            title: name,
            subtitle: source.name
        )
        xpcClient.setInputSource(displayIndex: displayIndex, sourceCode: source.id) { _ in }
    }

    private func applySoftwareGamma(cgDisplayID: CGDirectDisplayID, percent: Int) {
        guard cgDisplayID != 0 else { return }
        let maxVal = CGGammaValue(max(0.15, Double(percent) / 100.0))
        CGSetDisplayTransferByFormula(cgDisplayID, 0, maxVal, 1.0, 0, maxVal, 1.0, 0, maxVal, 1.0)
        appliedSoftwareGamma = true
    }

    public func switchDisplayMode(cgDisplayID: CGDirectDisplayID, option: DisplayModeOption) {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        guard let allModes = CGDisplayCopyAllDisplayModes(cgDisplayID, opts) as? [CGDisplayMode] else {
            return
        }
        guard let targetMode = allModes.first(where: {
            $0.ioDisplayModeID == option.ioDisplayModeID
                || ($0.width == option.width
                    && $0.height == option.height
                    && $0.pixelWidth == option.pixelWidth
                    && $0.pixelHeight == option.pixelHeight)
        }) else {
            return
        }

        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let configRef else { return }
        let status = CGConfigureDisplayWithDisplayMode(configRef, cgDisplayID, targetMode, nil)
        if status == .success {
            CGCompleteDisplayConfiguration(configRef, .permanently)
            let displayName = state.allDisplays.first(where: { $0.cgDisplayID == cgDisplayID })?.name ?? "Display"
            HUDController.shared.show(
                symbol: "display",
                title: displayName,
                subtitle: option.label
            )
            refreshAppleDisplaysAndModes()
        } else {
            CGCancelDisplayConfiguration(configRef)
        }
    }

    private static func enumerateModes(for displayID: CGDirectDisplayID) -> (hiDPI: [DisplayModeOption], standard: [DisplayModeOption]) {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        guard let rawModes = CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode] else {
            return ([], [])
        }
        let currentMode = CGDisplayCopyDisplayMode(displayID)
        let currentID = currentMode?.ioDisplayModeID

        struct ModeDedupKey: Hashable {
            let width: Int
            let height: Int
            let isHiDPI: Bool
        }

        var bestByKey: [ModeDedupKey: CGDisplayMode] = [:]
        for mode in rawModes {
            guard mode.isUsableForDesktopGUI(), mode.width >= 640, mode.height >= 480 else { continue }
            let isHiDPI = mode.pixelWidth > mode.width
            let key = ModeDedupKey(width: mode.width, height: mode.height, isHiDPI: isHiDPI)
            if let existing = bestByKey[key] {
                if mode.ioDisplayModeID == currentID {
                    bestByKey[key] = mode
                } else if existing.ioDisplayModeID != currentID && mode.refreshRate > existing.refreshRate {
                    bestByKey[key] = mode
                }
            } else {
                bestByKey[key] = mode
            }
        }

        var hiDPI: [DisplayModeOption] = []
        var standard: [DisplayModeOption] = []

        for (key, mode) in bestByKey {
            let isCurrent = (mode.ioDisplayModeID == currentID)
            let option = DisplayModeOption(
                id: "\(mode.width)x\(mode.height)_\(mode.pixelWidth)x\(mode.pixelHeight)_\(mode.ioDisplayModeID)",
                width: mode.width,
                height: mode.height,
                pixelWidth: mode.pixelWidth,
                pixelHeight: mode.pixelHeight,
                refreshRate: mode.refreshRate,
                isHiDPI: key.isHiDPI,
                isCurrent: isCurrent,
                ioDisplayModeID: mode.ioDisplayModeID
            )
            if key.isHiDPI {
                hiDPI.append(option)
            } else {
                standard.append(option)
            }
        }

        hiDPI.sort { ($0.width, $0.height) > ($1.width, $1.height) }
        standard.sort { ($0.width, $0.height) > ($1.width, $1.height) }

        return (hiDPI, standard)
    }

    public func setEDRBoost(cgDisplayID: CGDirectDisplayID, boost: Double) {
        let clamped = max(1.0, min(2.0, boost))
        state.edrBoostByDisplay[cgDisplayID] = clamped
        if let idx = state.appleDisplays.firstIndex(where: { $0.cgDisplayID == cgDisplayID }) {
            state.appleDisplays[idx].edrBoost = clamped
        }
        reconcileEDROverlays()
    }

    private func reconcileEDROverlays() {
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
            } else if let created = EDROverlayWindow(screen: screen, displayID: did) {
                created.update(screen: screen, boost: boost)
                edrOverlays[did] = created
            }
        }
    }

    public func createVirtualDisplay(name: String, width: UInt32, height: UInt32, ppi: UInt32, hiDPI: Bool) {
        var displayID: UInt32 = 0
        let handle = name.withCString { cName in
            RigCreateVirtualDisplay(cName, width, height, ppi, hiDPI, 0, &displayID)
        }
        guard let handle else {
            state.lastVirtualDisplayError = "Virtual Display API unavailable on this macOS build."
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
            cgDisplayID: displayID
        )
        virtualDisplayHandles[entry.id] = handle as AnyObject
        state.virtualDisplays.append(entry)

        HUDController.shared.show(
            symbol: "display.2",
            title: "Virtual Display Added",
            subtitle: "\(width) × \(height)\(hiDPI ? " HiDPI" : "")"
        )
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            self?.refreshDisplays()
        }
    }

    public func removeVirtualDisplay(id: UUID) {
        virtualDisplayHandles.removeValue(forKey: id)
        state.virtualDisplays.removeAll { $0.id == id }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.refreshDisplays()
        }
    }

    private static func cgDisplayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(num.uint32Value)
    }

    private static func screenNameByCGDisplayID() -> [CGDirectDisplayID: String] {
        var result: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let id = cgDisplayID(for: screen) {
                result[id] = screen.localizedName
            }
        }
        return result
    }

    private static func externalNonAppleCGDisplayIDs(
        excluding appleIDs: Set<CGDirectDisplayID>,
        excludingVirtual virtualIDs: Set<CGDirectDisplayID>
    ) -> [CGDirectDisplayID] {
        NSScreen.screens.compactMap { screen -> CGDirectDisplayID? in
            guard let id = cgDisplayID(for: screen) else { return nil }
            guard CGDisplayIsBuiltin(id) == 0,
                  !appleIDs.contains(id),
                  !virtualIDs.contains(id) else {
                return nil
            }
            return id
        }
    }

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(DisplayControlSettingsView(module: self, state: state, context: context))
    }

    public func makeControls(_ context: ModuleSettingsContext) -> [ControlCenterItem] {
        guard !state.appleDisplays.isEmpty || !state.externalDisplays.isEmpty else { return [] }
        return [
            ControlCenterItem(id: "display", width: .full) {
                DisplayControlCard(module: self, state: state)
            }
        ]
    }

    public func setKeyStep(_ step: Int) {
        setBrightnessStep(step)
        setVolumeStep(step)
    }

    public func setEDRBoostEnabled(cgDisplayID: CGDirectDisplayID, enabled: Bool) {
        let headroom = state.appleDisplays.first { $0.cgDisplayID == cgDisplayID }?.maxEDRHeadroom ?? 2.0
        setEDRBoost(cgDisplayID: cgDisplayID, boost: enabled ? min(2.0, headroom) : 1.0)
    }
}

private struct DisplayControlCard: View {
    let module: DisplayControlModule
    let state: DisplayControlState

    var body: some View {
        ControlCard("Display", accessory: { inputMenu }) {
            ForEach(state.appleDisplays) { display in
                ControlSlider(
                    symbolName: "sun.max.fill",
                    value: Binding(
                        get: { display.brightness },
                        set: { module.setAppleDisplayBrightness(cgDisplayID: display.cgDisplayID, value: $0) }
                    )
                )
            }
            ForEach(state.externalDisplays) { display in
                ControlSlider(
                    symbolName: "display",
                    value: Binding(
                        get: { Double(display.brightness) / 100 },
                        set: { module.setExternalBrightness(displayIndex: display.index, percent: Int(($0 * 100).rounded())) }
                    )
                )
                if display.supportsDDC {
                    ControlSlider(
                        symbolName: display.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        value: Binding(
                            get: { Double(display.volume) / 100 },
                            set: { module.setExternalVolume(displayIndex: display.index, percent: Int(($0 * 100).rounded())) }
                        )
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var inputMenu: some View {
        let switchable = state.externalDisplays.filter(\.supportsDDC)
        if !switchable.isEmpty {
            Menu {
                ForEach(switchable) { display in
                    Menu(display.name) {
                        ForEach(DisplayInputSource.common) { source in
                            Button(source.name) {
                                module.setExternalInputSource(displayIndex: display.index, source: source)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "rectangle.connected.to.line.below")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

private struct DisplayControlSettingsView: View {
    let module: DisplayControlModule
    let state: DisplayControlState
    let context: ModuleContext

    @State private var showsVirtualDisplays = false

    private var keysNeedAccessibility: Bool {
        (state.interceptBrightnessKeys || state.interceptExternalVolumeKeys) && !context.permissionCenter.accessibilityGranted
    }

    var body: some View {
        Group {
            Section("Keyboard keys") {
                SettingsToggle("Brightness keys control external displays", isOn: Binding(
                    get: { state.interceptBrightnessKeys },
                    set: { module.setInterceptBrightnessKeys($0) }
                ))
                SettingsToggle("Volume keys control external displays", isOn: Binding(
                    get: { state.interceptExternalVolumeKeys },
                    set: { module.setInterceptExternalVolumeKeys($0) }
                ))
                if keysNeedAccessibility {
                    PermissionNotice(.accessibility, center: context.permissionCenter)
                }
            }

            if state.allDisplays.contains(where: { !$0.hiDPIModes.isEmpty || !$0.standardModes.isEmpty }) {
                Section("Resolution") {
                    ForEach(state.allDisplays) { display in
                        ResolutionPicker(module: module, display: display)
                    }
                }
            }

            Section {
                DisclosureGroup("Advanced") {
                    Stepper(value: Binding(
                        get: { state.brightnessStep },
                        set: { module.setKeyStep($0) }
                    ), in: 2...20, step: 2) {
                        LabeledContent("Key step") {
                            Text("\(state.brightnessStep)%")
                                .monospacedDigit()
                        }
                    }
                    ForEach(state.appleDisplays.filter(\.supportsEDR)) { display in
                        SettingsToggle(
                            state.appleDisplays.filter(\.supportsEDR).count > 1
                                ? "Extra brightness on \(display.name)"
                                : "Extra brightness on XDR displays",
                            isOn: Binding(
                                get: { (state.edrBoostByDisplay[display.cgDisplayID] ?? 1.0) > 1.01 },
                                set: { module.setEDRBoostEnabled(cgDisplayID: display.cgDisplayID, enabled: $0) }
                            )
                        )
                    }
                    SettingsToggle("Dim in software when hardware control fails", isOn: Binding(
                        get: { state.softwareFallback },
                        set: { module.setSoftwareFallback($0) }
                    ))
                    LabeledContent("Virtual displays") {
                        Button("Manage…") { showsVirtualDisplays = true }
                    }
                }
            }
        }
        .sheet(isPresented: $showsVirtualDisplays) {
            VirtualDisplaysSheet(module: module, state: state)
        }
        .onAppear {
            module.refreshDisplays()
            module.reconcileMediaKeyHandler()
        }
    }
}

private struct ResolutionPicker: View {
    let module: DisplayControlModule
    let display: ManagedDisplaySummary

    var body: some View {
        Picker(display.name, selection: Binding(
            get: { (display.hiDPIModes + display.standardModes).first(where: \.isCurrent)?.id ?? "" },
            set: { id in
                if let mode = (display.hiDPIModes + display.standardModes).first(where: { $0.id == id }) {
                    module.switchDisplayMode(cgDisplayID: display.cgDisplayID, option: mode)
                }
            }
        )) {
            if !display.hiDPIModes.isEmpty {
                Section("Scaled") {
                    ForEach(display.hiDPIModes) { Text($0.label).tag($0.id) }
                }
            }
            if !display.standardModes.isEmpty {
                Section("Standard") {
                    ForEach(display.standardModes) { Text($0.label).tag($0.id) }
                }
            }
        }
    }
}

private struct VirtualDisplaysSheet: View {
    let module: DisplayControlModule
    let state: DisplayControlState

    @Environment(\.dismiss) private var dismiss
    @State private var customName = "Virtual Display"
    @State private var customWidth = 2560
    @State private var customHeight = 1440
    @State private var customHiDPI = true

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Presets") {
                    Button("1080p HiDPI") {
                        module.createVirtualDisplay(name: "1080p HiDPI", width: 1920, height: 1080, ppi: 144, hiDPI: true)
                    }
                    Button("1440p HiDPI") {
                        module.createVirtualDisplay(name: "1440p HiDPI", width: 2560, height: 1440, ppi: 184, hiDPI: true)
                    }
                    Button("4K HiDPI") {
                        module.createVirtualDisplay(name: "4K HiDPI", width: 3840, height: 2160, ppi: 218, hiDPI: true)
                    }
                }

                Section("Custom") {
                    TextField("Name", text: $customName)
                    TextField("Width", value: $customWidth, format: .number)
                    TextField("Height", value: $customHeight, format: .number)
                    SettingsToggle("HiDPI", isOn: $customHiDPI)
                    Button("Create") {
                        module.createVirtualDisplay(
                            name: customName.isEmpty ? "Virtual Display" : customName,
                            width: UInt32(max(640, min(7680, customWidth))),
                            height: UInt32(max(480, min(4320, customHeight))),
                            ppi: customHiDPI ? 184 : 110,
                            hiDPI: customHiDPI
                        )
                    }
                    if let error = state.lastVirtualDisplayError {
                        SettingsNotice(error)
                    }
                }

                if !state.virtualDisplays.isEmpty {
                    Section("Active") {
                        ForEach(state.virtualDisplays) { display in
                            LabeledContent(display.name) {
                                HStack {
                                    Text("\(display.width) × \(display.height)")
                                        .foregroundStyle(.secondary)
                                    RemoveButton { module.removeVirtualDisplay(id: display.id) }
                                }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 420, height: 520)
    }
}
