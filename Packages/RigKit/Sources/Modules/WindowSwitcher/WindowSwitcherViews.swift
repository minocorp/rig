import AppKit
import CoreKit
import CoreUI
import SwiftUI

struct WindowSwitcherHUDView: View {
    let windows: [SwitchableWindow]
    let selectedIndex: Int
    let showThumbnails: Bool
    let searchQuery: String
    /// The symbol of the modifier that W, M and Q need, such as ⌘. Nil when the shortcut
    /// holds every modifier, so nothing is left to tell them from search text.
    let actionModifier: String?
    let onSelect: (Int) -> Void

    private var selectedID: String? {
        windows.indices.contains(selectedIndex) ? windows[selectedIndex].id : nil
    }

    private var hints: [KeyHint] {
        let switchHint = KeyHint("↩", "Switch")
        guard let actionModifier else { return [switchHint] }
        return [
            switchHint,
            KeyHint("\(actionModifier)W", "Close"),
            KeyHint("\(actionModifier)M", "Minimize"),
            KeyHint("\(actionModifier)Q", "Quit")
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Divider()
            if windows.isEmpty {
                Text("No matching windows")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(20)
            } else {
                windowList
            }
            Divider()
            KeyHintBar(hints)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .frame(height: 28)
        }
        .panelSurface()
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            if searchQuery.isEmpty {
                Text("Type to filter windows")
                    .foregroundStyle(.secondary)
            } else {
                Text(searchQuery)
                    .lineLimit(1)
            }
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .frame(height: 38)
    }

    private var windowList: some View {
        ScrollViewReader { proxy in
            ScrollView(showThumbnails ? .horizontal : .vertical, showsIndicators: false) {
                if showThumbnails {
                    LazyHStack(spacing: 10) { rows }
                        .padding(10)
                } else {
                    LazyVStack(spacing: 2) { rows }
                        .padding(8)
                }
            }
            .onAppear { scroll(proxy) }
            .onChange(of: selectedID) { _, _ in scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        if let selectedID {
            proxy.scrollTo(selectedID, anchor: .center)
        }
    }

    @ViewBuilder
    private var rows: some View {
        ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
            let isSelected = index == selectedIndex
            Button { onSelect(index) } label: {
                Group {
                    if showThumbnails {
                        WindowCard(window: window, isSelected: isSelected)
                    } else {
                        WindowRow(window: window, isSelected: isSelected)
                    }
                }
                .background(isSelected ? Color.accentColor : Color.clear, in: .rect(cornerRadius: 8, style: .continuous))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
            }
            .buttonStyle(.plain)
            .id(window.id)
        }
    }
}

private struct MinimizedIndicator: View {
    var body: some View {
        Image(systemName: "arrow.down.right.and.arrow.up.left")
            .font(.caption2)
            .accessibilityLabel("Minimized")
    }
}

private struct WindowCard: View {
    let window: SwitchableWindow
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                Rectangle().fill(.quaternary)
                if let thumbnail = window.thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .clipped()
                } else if let icon = window.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 40, height: 40)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if window.isMinimized {
                    MinimizedIndicator()
                        .padding(4)
                        .background(.regularMaterial, in: .circle)
                        .padding(5)
                }
            }
            .frame(width: 156, height: 96)
            .clipShape(.rect(cornerRadius: 8, style: .continuous))

            HStack(spacing: 5) {
                if let icon = window.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 14, height: 14)
                }
                Text(window.appName)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            Text(window.title)
                .font(.caption2)
                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                .lineLimit(1)
        }
        .padding(8)
        .frame(width: 172)
    }
}

private struct WindowRow: View {
    let window: SwitchableWindow
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let icon = window.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 22, height: 22)
            }
            Text(window.title)
                .font(.body)
                .lineLimit(1)
            if window.isMinimized {
                MinimizedIndicator()
            }
            Spacer(minLength: 8)
            Text(window.appName)
                .font(.caption)
                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}


struct WindowSwitcherSettingsView: View {
    let context: ModuleSettingsContext

    private var config: WindowSwitcherConfig {
        context.configStore.moduleConfig(WindowSwitcherConfig.self, moduleID: RigModuleID.windowSwitcher)
    }

    private func updateConfig(_ mutate: (inout WindowSwitcherConfig) -> Void) {
        var copy = config
        mutate(&copy)
        context.configStore.setModuleConfig(copy, moduleID: RigModuleID.windowSwitcher)
    }

    var body: some View {
        Section {
            SettingsToggle("Show windows from current Space only", isOn: Binding(
                get: { config.currentSpaceOnly },
                set: { enabled in updateConfig { $0.currentSpaceOnly = enabled } }
            ))
            SettingsToggle("Include minimized windows", isOn: Binding(
                get: { config.showMinimized },
                set: { enabled in updateConfig { $0.showMinimized = enabled } }
            ))
            SettingsToggle("Show window previews", isOn: Binding(
                get: { config.liveThumbnails },
                set: { enabled in
                    updateConfig { $0.liveThumbnails = enabled }
                    if enabled && !context.permissionCenter.screenRecordingGranted {
                        context.permissionCenter.request(.screenRecording)
                    }
                }
            ))
            if config.liveThumbnails && !context.permissionCenter.screenRecordingGranted {
                PermissionNotice(.screenRecording, center: context.permissionCenter)
            }
        }
    }
}
