import CoreKit
import CoreUI
import SwiftUI

struct WindowManagerSettingsView: View {
    let module: WindowManagerModule
    let context: ModuleSettingsContext

    @State private var isNamingLayout = false
    @State private var newLayoutName = ""

    private var config: WindowManagerConfig {
        context.configStore.moduleConfig(WindowManagerConfig.self, moduleID: RigModuleID.windowManager)
    }

    private func updateConfig(_ mutate: (inout WindowManagerConfig) -> Void) {
        var copy = config
        mutate(&copy)
        context.configStore.setModuleConfig(copy, moduleID: RigModuleID.windowManager)
    }

    var body: some View {
        Section {
            SettingsToggle("Snap when dragging to screen edges", isOn: Binding(
                get: { config.snapOnDrag },
                set: { enabled in updateConfig { $0.snapOnDrag = enabled } }
            ))
            SettingsToggle("Repeat half or quarter shortcut to cycle sizes", isOn: Binding(
                get: { config.repeatedHotkeyCycling },
                set: { enabled in updateConfig { $0.repeatedHotkeyCycling = enabled } }
            ))
            LabeledContent("Gap between windows") {
                HStack(spacing: 10) {
                    Slider(
                        value: Binding(
                            get: { config.gap },
                            set: { value in updateConfig { $0.gap = value.rounded() } }
                        ),
                        in: WindowManagerConfig.gapRange,
                        step: 2
                    )
                    .frame(width: 140)
                    Text("\(Int(clamping: config.gap, in: 0...100, nanDefault: 0)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }

        Section("Layouts") {
            ForEach(config.savedLayouts) { preset in
                HStack {
                    Text(preset.name)
                    Spacer()
                    Button("Restore") {
                        module.restoreWorkspaceLayout(preset)
                    }
                    RemoveButton {
                        updateConfig { $0.savedLayouts.removeAll { $0.id == preset.id } }
                    }
                }
            }
            Button("Save Current Layout…") {
                newLayoutName = ""
                isNamingLayout = true
            }
            .alert("Save Layout", isPresented: $isNamingLayout) {
                TextField("Name", text: $newLayoutName)
                Button("Save") {
                    module.captureWorkspaceLayout(named: newLayoutName)
                }
                Button("Cancel", role: .cancel) {}
            }
        }

        Section("Don't snap") {
            AppListEditor(
                config.excludedBundleIDs.map { AppReference(bundleID: $0) },
                onAdd: { app in updateConfig { $0.addExcludedBundleID(app.bundleID) } },
                onRemove: { app in updateConfig { $0.excludedBundleIDs.removeAll { $0 == app.bundleID } } }
            )
        }
    }
}
