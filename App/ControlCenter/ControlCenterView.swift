import SwiftUI
import CoreKit
import CoreUI

struct ControlCenterView: View {
    let host: ModuleHost
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    @State private var isEditingPins = false

    var body: some View {
        let sections = activePinnedSections

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Rig")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(isEditingPins ? "Done" : "Customize") {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isEditingPins.toggle()
                    }
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)

            if isEditingPins {
                pinEditorView
            } else if sections.isEmpty {
                GroupedSection {
                    SettingsRow(
                        "No pinned quick controls",
                        subtitle: "Enable modules in Settings or tap Customize to pin controls here."
                    ) {
                        EmptyView()
                    }
                }
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(sections, id: \.id) { entry in
                            entry.view
                        }
                    }
                    .padding(.vertical, 1)
                }
                .frame(maxHeight: 500)
            }

            Divider()

            HStack {
                Button("Settings...", action: onOpenSettings)
                    .buttonStyle(.plain)
                    .font(.body)
                Spacer()
                Button("Quit Rig", action: onQuit)
                    .buttonStyle(.plain)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
        }
        .padding(12)
        .frame(width: 320)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.5)
        )
    }

    private var pinEditorView: some View {
        let eligible = host.modules.filter { $0.supportsControlCenter }
        return ScrollView(.vertical, showsIndicators: true) {
            GroupedSection("Pinned in Control Center") {
                ForEach(Array(eligible.enumerated()), id: \.element.id) { idx, mod in
                    if idx > 0 { InsetDivider() }
                    SettingsRow(
                        mod.name,
                        subtitle: host.state(for: mod.id).isRunning ? "Running" : "Module disabled"
                    ) {
                        Toggle("", isOn: Binding(
                            get: { host.configStore.isPinnedInControlCenter(mod.id) },
                            set: { host.configStore.setPinnedInControlCenter(mod.id, pinned: $0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }
            }
        }
        .frame(maxHeight: 340)
    }

    private var activePinnedSections: [(id: String, view: AnyView)] {
        let pinnedOrder = host.configStore.config.pinnedControlCenterModules
        var ordered: [any UtilityModule] = []
        for id in pinnedOrder {
            if let mod = host.module(id: id), mod.supportsControlCenter {
                ordered.append(mod)
            }
        }
        return ordered.compactMap { mod in
            guard host.state(for: mod.id).isRunning,
                  let section = mod.makeControlCenterSection(context: host.context) else {
                return nil
            }
            return (mod.id, section)
        }
    }
}
