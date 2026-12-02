import SwiftUI
import CoreKit
import CoreUI
import PlatformCBridge

@MainActor
public final class InputControlModule: UtilityModule {
    public let id = RigModuleID.input
    public let name = "Mouse"
    public let summary = "Reverse mouse wheel scroll, disable acceleration, and map side buttons"
    public let requiredPermissions: Set<SystemPermission> = [.accessibility]

    private var savedMouseScaling: Double?
    private weak var moduleContext: ModuleContext?

    public init() {}

    public func start(context: ModuleContext) async throws {
        moduleContext = context
        applyConfiguration(from: context)
    }

    public func stop() async {
        moduleContext?.inputTap.update(configuration: InputTapConfiguration(enabled: false))
        if let original = savedMouseScaling {
            _ = RigSetMouseScaling(original)
            savedMouseScaling = nil
        }
    }

    public func reloadConfig(context: ModuleContext) async {
        applyConfiguration(from: context)
    }

    private func applyConfiguration(from context: ModuleContext) {
        let store = context.configStore
        let reverse = store.moduleValue(moduleID: id, key: "reverseMouseScroll")?.boolValue ?? true
        let mult = store.moduleValue(moduleID: id, key: "scrollMultiplier")?.doubleValue ?? 1.0
        let sideNav = store.moduleValue(moduleID: id, key: "sideButtonNavigation")?.boolValue ?? true
        let linear = store.moduleValue(moduleID: id, key: "linearPointer")?.boolValue ?? false

        context.inputTap.update(configuration: InputTapConfiguration(
            enabled: true,
            reverseMouseScroll: reverse,
            scrollMultiplier: mult,
            sideButtonNavigation: sideNav
        ))

        if linear {
            if savedMouseScaling == nil {
                var current = 0.0
                if RigGetMouseScaling(&current), current >= 0 {
                    savedMouseScaling = current
                }
            }
            _ = RigSetMouseScaling(-1.0)
        } else if let original = savedMouseScaling {
            _ = RigSetMouseScaling(original)
            savedMouseScaling = nil
        }
    }

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(InputControlSettingsView(configStore: context.configStore))
    }
}

private struct InputControlSettingsView: View {
    let configStore: ConfigStore

    private var reverseScroll: Bool {
        configStore.moduleValue(moduleID: RigModuleID.input, key: "reverseMouseScroll")?.boolValue ?? true
    }

    private var scrollMultiplier: Double {
        configStore.moduleValue(moduleID: RigModuleID.input, key: "scrollMultiplier")?.doubleValue ?? 1.0
    }

    private var linearPointer: Bool {
        configStore.moduleValue(moduleID: RigModuleID.input, key: "linearPointer")?.boolValue ?? false
    }

    private var sideButtons: Bool {
        configStore.moduleValue(moduleID: RigModuleID.input, key: "sideButtonNavigation")?.boolValue ?? true
    }

    var body: some View {
        GroupedSection {
            SettingsRow("Reverse mouse wheel scroll only", subtitle: "Leaves trackpad natural scrolling unchanged.") {
                Toggle("", isOn: Binding(
                    get: { reverseScroll },
                    set: { configStore.setModuleValue(moduleID: RigModuleID.input, key: "reverseMouseScroll", value: .bool($0)) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            InsetDivider()
            SettingsRow("Mouse scroll speed") {
                HStack(spacing: 10) {
                    Slider(
                        value: Binding(
                            get: { scrollMultiplier },
                            set: { configStore.setModuleValue(moduleID: RigModuleID.input, key: "scrollMultiplier", value: .number(($0 * 4).rounded() / 4)) }
                        ),
                        in: 0.5...3.0,
                        step: 0.25
                    )
                    .frame(width: 120)
                    Text(String(format: "%.2gx", scrollMultiplier))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
            }
            InsetDivider()
            SettingsRow("Disable mouse pointer acceleration") {
                Toggle("", isOn: Binding(
                    get: { linearPointer },
                    set: { configStore.setModuleValue(moduleID: RigModuleID.input, key: "linearPointer", value: .bool($0)) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            InsetDivider()
            SettingsRow("Map mouse side buttons to Back and Forward") {
                Toggle("", isOn: Binding(
                    get: { sideButtons },
                    set: { configStore.setModuleValue(moduleID: RigModuleID.input, key: "sideButtonNavigation", value: .bool($0)) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
        }
    }
}
