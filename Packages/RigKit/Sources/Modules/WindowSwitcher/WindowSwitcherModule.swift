import AppKit
@preconcurrency import ApplicationServices
import ScreenCaptureKit
import SwiftUI
import CoreKit
import CoreUI
import PlatformCBridge
import os

public struct SwitchableWindow: Identifiable {
    public let id: String
    public let windowID: CGWindowID?
    public let pid: pid_t
    public let appName: String
    public let title: String
    public let appIcon: NSImage?
    public let axElement: AXUIElement
    public var thumbnail: NSImage?
}

@MainActor
public final class WindowSwitcherModule: UtilityModule {
    public let id = RigModuleID.windowSwitcher
    public let name = "Window Switcher"
    public let summary = "Switch between individual windows with Option-Tab"
    public let requiredPermissions: Set<SystemPermission> = [.accessibility]
    public let optionalPermissions: Set<SystemPermission> = [.screenRecording]

    private let axQueue = DispatchQueue(label: "ai.minocorp.rig.window-switcher.ax", qos: .userInteractive)
    private let panelController = FloatingPanelController<WindowSwitcherHUDView>()
    private let activeFlag = OSAllocatedUnfairLock(initialState: false)
    private var windows: [SwitchableWindow] = []
    private var selectedIndex: Int = 0
    private var liveThumbnails: Bool = false
    private weak var moduleContext: ModuleContext?

    public init() {}

    public func start(context: ModuleContext) async throws {
        moduleContext = context
        loadSettings(from: context.configStore)

        context.hotkeyRegistry.registerDescriptor(
            HotkeyDescriptor(
                id: "windowSwitcher.cycle",
                moduleID: id,
                moduleName: name,
                actionTitle: "Switch Windows",
                usesCarbonEngine: false
            )
        )

        context.scopedTap.setKeyHandler(id: id) { [weak self] type, keyCode, flags in
            guard let self else { return .passThrough }
            return self.handleTapEvent(type: type, keyCode: keyCode, flags: flags)
        }
    }

    public func stop() async {
        moduleContext?.scopedTap.setKeyHandler(id: id, handler: nil)
        dismiss(commit: false)
    }

    public func reloadConfig(context: ModuleContext) async {
        loadSettings(from: context.configStore)
    }

    private func loadSettings(from store: ConfigStore) {
        liveThumbnails = store.moduleValue(moduleID: id, key: "liveThumbnails")?.boolValue ?? false
    }

    private nonisolated func handleTapEvent(
        type: CGEventType,
        keyCode: UInt32,
        flags: CGEventFlags
    ) -> ScopedEventDecision {
        let isActive = activeFlag.withLock { $0 }

        if type == .flagsChanged {
            if isActive && !flags.contains(.maskAlternate) {
                activeFlag.withLock { $0 = false }
                Task { @MainActor [weak self] in
                    self?.dismiss(commit: true)
                }
                return .swallow
            }
            return .passThrough
        }

        if type == .keyDown {
            if keyCode == 48 && flags.contains(.maskAlternate) { // Option + Tab
                let reverse = flags.contains(.maskShift)
                if !isActive {
                    activeFlag.withLock { $0 = true }
                    Task { @MainActor [weak self] in
                        self?.beginCycle(reverse: reverse)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.stepSelection(reverse: reverse)
                    }
                }
                return .swallow
            }

            if isActive {
                if keyCode == 53 { // Escape
                    activeFlag.withLock { $0 = false }
                    Task { @MainActor [weak self] in
                        self?.dismiss(commit: false)
                    }
                    return .swallow
                }
                if keyCode == 125 || keyCode == 124 { // Down / Right
                    Task { @MainActor [weak self] in self?.stepSelection(reverse: false) }
                    return .swallow
                }
                if keyCode == 126 || keyCode == 123 { // Up / Left
                    Task { @MainActor [weak self] in self?.stepSelection(reverse: true) }
                    return .swallow
                }
                if keyCode == 36 { // Return
                    activeFlag.withLock { $0 = false }
                    Task { @MainActor [weak self] in self?.dismiss(commit: true) }
                    return .swallow
                }
            }
        }

        return .passThrough
    }

    private func beginCycle(reverse: Bool) {
        let wantThumbnails = liveThumbnails && (moduleContext?.permissionCenter.screenRecordingGranted ?? false)
        let myPID = getpid()
        let appSnapshots: [(pid: pid_t, name: String)] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular,
                  !app.isTerminated,
                  app.processIdentifier != myPID,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else {
                return nil
            }
            return (app.processIdentifier, app.localizedName ?? "App")
        }
        let iconsByPID: [pid_t: NSImage] = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.compactMap { app in
                guard let icon = app.icon else { return nil }
                return (app.processIdentifier, icon)
            }
        )

        axQueue.async { [weak self] in
            let rawWindows = Self.collectOpenWindows(apps: appSnapshots)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let discovered = rawWindows.map { item in
                    SwitchableWindow(
                        id: item.id,
                        windowID: item.windowID,
                        pid: item.pid,
                        appName: item.appName,
                        title: item.title,
                        appIcon: iconsByPID[item.pid],
                        axElement: item.axElement,
                        thumbnail: nil
                    )
                }
                guard !discovered.isEmpty else {
                    self.activeFlag.withLock { $0 = false }
                    return
                }
                self.windows = discovered
                self.selectedIndex = discovered.count > 1 ? (reverse ? discovered.count - 1 : 1) : 0
                self.renderHUD(thumbnails: wantThumbnails)

                if wantThumbnails {
                    await self.loadThumbnails()
                }
            }
        }
    }

    private func stepSelection(reverse: Bool) {
        guard !windows.isEmpty else { return }
        let delta = reverse ? -1 : 1
        selectedIndex = (selectedIndex + delta + windows.count) % windows.count
        let wantThumbnails = liveThumbnails && (moduleContext?.permissionCenter.screenRecordingGranted ?? false)
        renderHUD(thumbnails: wantThumbnails)
    }

    private func dismiss(commit: Bool) {
        activeFlag.withLock { $0 = false }
        panelController.hide()
        if commit, windows.indices.contains(selectedIndex) {
            let chosen = windows[selectedIndex]
            focusWindow(chosen)
        }
        windows.removeAll()
        selectedIndex = 0
    }

    private func renderHUD(thumbnails: Bool) {
        let view = WindowSwitcherHUDView(
            windows: windows,
            selectedIndex: selectedIndex,
            showThumbnails: thumbnails,
            onSelect: { [weak self] idx in
                self?.selectedIndex = idx
                self?.dismiss(commit: true)
            }
        )
        let width: CGFloat = thumbnails ? min(760, max(360, CGFloat(min(windows.count, 4)) * 184)) : 480
        let height: CGFloat = thumbnails ? 190 : min(440, CGFloat(windows.count) * 44 + 20)
        panelController.showCentered(content: view, size: NSSize(width: width, height: height))
    }

    private func focusWindow(_ item: SwitchableWindow) {
        if let app = NSRunningApplication(processIdentifier: item.pid) {
            app.activate(options: [.activateAllWindows])
        }
        let element = item.axElement
        axQueue.async {
            AXUIElementSetMessagingTimeout(element, 0.3)
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
    }

    private nonisolated static func collectOpenWindows(apps: [(pid: pid_t, name: String)]) -> [SwitchableWindow] {
        var list: [SwitchableWindow] = []
        for app in apps {
            let appEl = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(appEl, 0.25)

            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let axWindows = windowsRef as? [AXUIElement] else {
                continue
            }

            let appName = app.name

            for (index, winEl) in axWindows.enumerated() {
                AXUIElementSetMessagingTimeout(winEl, 0.2)

                var roleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(winEl, kAXRoleAttribute as CFString, &roleRef) == .success,
                   let role = roleRef as? String, role != (kAXWindowRole as String) {
                    continue
                }

                var minimizedRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(winEl, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
                   let minimized = minimizedRef as? Bool, minimized {
                    continue
                }

                var titleRef: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(winEl, kAXTitleAttribute as CFString, &titleRef)
                let title = (titleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedTitle = (title?.isEmpty == false) ? title! : appName

                var wid: CGWindowID = kCGNullWindowID
                let hasWid = RigAXGetWindowID(winEl, &wid)

                list.append(SwitchableWindow(
                    id: "\(app.pid)-\(hasWid ? Int(wid) : index)-\(index)",
                    windowID: hasWid ? wid : nil,
                    pid: app.pid,
                    appName: appName,
                    title: resolvedTitle,
                    appIcon: nil,
                    axElement: winEl,
                    thumbnail: nil
                ))
            }
        }
        return list
    }

    private func loadThumbnails() async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
            return
        }
        let scMap = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })
        for idx in windows.indices {
            guard let wid = windows[idx].windowID, let scWin = scMap[wid] else { continue }
            let filter = SCContentFilter(desktopIndependentWindow: scWin)
            let config = SCStreamConfiguration()
            config.width = 320
            config.height = 200
            config.showsCursor = false
            if let cgImg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                if windows.indices.contains(idx) {
                    windows[idx].thumbnail = NSImage(cgImage: cgImg, size: NSSize(width: 160, height: 100))
                }
            }
        }
        if activeFlag.withLock({ $0 }) {
            renderHUD(thumbnails: true)
        }
    }

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(WindowSwitcherSettingsView(configStore: context.configStore, permissionCenter: context.permissionCenter))
    }
}

private struct WindowSwitcherHUDView: View {
    let windows: [SwitchableWindow]
    let selectedIndex: Int
    let showThumbnails: Bool
    let onSelect: (Int) -> Void

    var body: some View {
        Group {
            if showThumbnails {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(windows.enumerated()), id: \.element.id) { idx, win in
                            Button { onSelect(idx) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(Color.primary.opacity(0.08))
                                        if let thumb = win.thumbnail {
                                            Image(nsImage: thumb)
                                                .resizable()
                                                .aspectRatio(contentMode: .fill)
                                                .clipped()
                                        } else if let icon = win.appIcon {
                                            Image(nsImage: icon)
                                                .resizable()
                                                .frame(width: 36, height: 36)
                                        }
                                    }
                                    .frame(width: 156, height: 96)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                                    Text(win.appName)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    Text(win.title)
                                        .font(.caption2)
                                        .foregroundStyle(idx == selectedIndex ? Color.white.opacity(0.85) : .secondary)
                                        .lineLimit(1)
                                }
                                .padding(8)
                                .frame(width: 172)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(idx == selectedIndex ? Color.accentColor : Color.clear)
                                )
                                .foregroundStyle(idx == selectedIndex ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                }
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(windows.enumerated()), id: \.element.id) { idx, win in
                            Button { onSelect(idx) } label: {
                                HStack(spacing: 10) {
                                    if let icon = win.appIcon {
                                        Image(nsImage: icon)
                                            .resizable()
                                            .frame(width: 22, height: 22)
                                    }
                                    Text(win.title)
                                        .font(.body)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(win.appName)
                                        .font(.caption)
                                        .foregroundStyle(idx == selectedIndex ? Color.white.opacity(0.85) : .secondary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(idx == selectedIndex ? Color.accentColor : Color.clear)
                                )
                                .foregroundStyle(idx == selectedIndex ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 0.5)
        )
    }
}

private struct WindowSwitcherSettingsView: View {
    let configStore: ConfigStore
    let permissionCenter: PermissionCenter

    private var liveThumbnails: Bool {
        configStore.moduleValue(moduleID: RigModuleID.windowSwitcher, key: "liveThumbnails")?.boolValue ?? false
    }

    var body: some View {
        GroupedSection {
            SettingsRow(
                "Live window thumbnails",
                subtitle: "Uses Screen Recording and requires relaunching Rig."
            ) {
                Toggle("", isOn: Binding(
                    get: { liveThumbnails },
                    set: { enabled in
                        configStore.setModuleValue(moduleID: RigModuleID.windowSwitcher, key: "liveThumbnails", value: .bool(enabled))
                        if enabled && !permissionCenter.screenRecordingGranted {
                            permissionCenter.request(.screenRecording)
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            if liveThumbnails && !permissionCenter.screenRecordingGranted {
                InsetDivider()
                SettingsRow("Screen Recording is required for thumbnails") {
                    Button("Relaunch Rig") {
                        permissionCenter.relaunchApplication()
                    }
                }
            }
        }
    }
}
