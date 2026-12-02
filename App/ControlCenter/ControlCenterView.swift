import SwiftUI
import CoreKit
import CoreUI

struct ControlCenterView: View {
    let host: ModuleHost
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    var body: some View {
        let sections = activeSections

        VStack(alignment: .leading, spacing: 10) {
            if sections.isEmpty {
                GroupedSection {
                    SettingsRow("No quick controls enabled", subtitle: "Enable Keep Awake, System Monitor, External Display, Menu Bar, or System Toggles in Settings.") {
                        EmptyView()
                    }
                }
            } else {
                ForEach(sections, id: \.id) { entry in
                    entry.view
                }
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
        .frame(width: 292)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.5)
        )
    }

    private var activeSections: [(id: String, view: AnyView)] {
        host.modules.compactMap { mod in
            guard host.state(for: mod.id).isRunning,
                  let section = mod.makeControlCenterSection(context: host.context) else {
                return nil
            }
            return (mod.id, section)
        }
    }
}
