import SwiftUI
import CoreKit
import CoreUI

struct ControlCenterView: View {
    let host: ModuleHost
    let recovery: RecoveryCenter
    let onOpenSettings: () -> Void
    let onShowRecovery: () -> Void
    let onSizeChange: (CGSize) -> Void

    @State private var isEditing = false

    var body: some View {
        VStack(spacing: 8) {
            RecoveryBanner(recovery: recovery, onDetails: onShowRecovery)
            AttentionCards(host: host)
            VoiceOverShortcutCard(host: host)
            if isEditing {
                editor
            } else {
                let rows = layoutRows
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label("No Controls", systemImage: "square.grid.2x2")
                    } description: {
                        Text("Turn on a module or edit controls to add some here.")
                    }
                    .padding(.vertical, 12)
                } else {
                    ForEach(rows, id: \.first?.id) { row in
                        HStack(spacing: 8) {
                            ForEach(row) { item in
                                item.view
                                    .frame(maxWidth: .infinity)
                            }
                            if row.count == 1, row[0].width == .half {
                                Color.clear
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }
            footer
        }
        .padding(10)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
        .panelSurface()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSizeChange($0) }
    }

    private var footer: some View {
        HStack {
            Button(isEditing ? "Done" : "Edit Controls…") {
                withAnimation(.snappy(duration: 0.2)) { isEditing.toggle() }
            }
            Spacer()
            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
            }
            .help("Settings")
            .accessibilityLabel("Settings")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(host.modules.filter(\.supportsControlCenter), id: \.id) { module in
                Toggle(isOn: Binding(
                    get: { host.configStore.isPinnedInControlCenter(module.id) },
                    set: { host.configStore.setPinnedInControlCenter(module.id, pinned: $0) }
                )) {
                    Label(module.name, systemImage: module.symbolName)
                }
                .toggleStyle(.checkbox)
                .disabled(!host.configStore.isModuleEnabled(module.id))
            }
        }
        .controlSurface()
    }

    private var layoutRows: [[ControlCenterItem]] {
        let items = host.configStore.config.pinnedControlCenterModules.flatMap { id -> [ControlCenterItem] in
            guard let module = host.module(id: id),
                  module.supportsControlCenter,
                  host.state(for: id).isRunning else { return [] }
            return module.makeControls(host.context)
        }
        var rows: [[ControlCenterItem]] = []
        var pendingHalf: ControlCenterItem?
        for item in items {
            switch item.width {
            case .full:
                if let half = pendingHalf {
                    rows.append([half])
                    pendingHalf = nil
                }
                rows.append([item])
            case .half:
                if let half = pendingHalf {
                    rows.append([half, item])
                    pendingHalf = nil
                } else {
                    pendingHalf = item
                }
            }
        }
        if let pendingHalf {
            rows.append([pendingHalf])
        }
        return rows
    }
}
