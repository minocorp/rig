import CoreKit
import CoreUI
import RigIPC
import SwiftUI

struct DisplayControlCard: View {
    let module: DisplayControlModule
    let state: DisplayControlState

    /// With one display the symbols say enough; with more, each slider needs a name.
    private func caption(_ name: String) -> String? {
        state.appleDisplays.count + state.externalDisplays.count > 1 ? name : nil
    }

    var body: some View {
        ControlCard("Display", accessory: { inputMenu }) {
            ForEach(state.appleDisplays) { display in
                ControlSlider(
                    "Brightness of \(display.name)",
                    caption: caption(display.name),
                    symbolName: "sun.max.fill",
                    value: Binding(
                        get: { display.brightness },
                        set: { module.setAppleDisplayBrightness(cgDisplayID: display.cgDisplayID, value: $0) }
                    )
                )
            }
            ForEach(state.externalDisplays) { display in
                ControlSlider(
                    "Brightness of \(display.name)",
                    caption: caption(display.name),
                    symbolName: "sun.max.fill",
                    value: Binding(
                        get: { Double(display.brightness) / 100 },
                        set: { module.setExternalBrightness(displayIndex: display.index, percent: Self.percent($0)) }
                    )
                )
                if display.supportsDDC {
                    ControlSlider(
                        "Volume of \(display.name)",
                        symbolName: display.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        value: Binding(
                            get: { Double(display.volume) / 100 },
                            set: { module.setExternalVolume(displayIndex: display.index, percent: Self.percent($0)) }
                        )
                    )
                }
            }
        }
    }

    /// A slider fraction as a percentage, without trapping on NaN (§6.5).
    private static func percent(_ fraction: Double) -> Int {
        Int(clamping: fraction * 100, in: 0...100, nanDefault: 0, rounding: .toNearestOrAwayFromZero)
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
            .help("Input Source")
            .accessibilityLabel("Input Source")
        }
    }
}

struct DisplayControlSettingsView: View {
    let module: DisplayControlModule
    let state: DisplayControlState
    let context: ModuleSettingsContext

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
    @State private var customName = String(localized: "Virtual Display")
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
                            name: customName.isEmpty ? String(localized: "Virtual Display") : customName,
                            width: UInt32(max(640, min(7680, customWidth))),
                            height: UInt32(max(480, min(4320, customHeight))),
                            ppi: customHiDPI ? 184 : 110,
                            hiDPI: customHiDPI
                        )
                    }
                    if let error = state.lastVirtualDisplayError {
                        SettingsNotice(.verbatim(error))
                    }
                }

                if !state.virtualDisplays.isEmpty {
                    Section("Active") {
                        ForEach(state.virtualDisplays) { display in
                            LabeledContent(display.name) {
                                HStack {
                                    Text(verbatim: "\(display.width) × \(display.height)")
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
