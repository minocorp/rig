import AppKit
import CoreKit
import CoreUI
import SwiftUI

/// VoiceOver's own commands start with Control-Option, like most of Rig's default
/// shortcuts, so whoever uses both needs to move one of them.
@MainActor
private enum VoiceOverShortcuts {
    static func overlap(in host: ModuleHost) -> Bool {
        host.hotkeyRegistry.descriptors.contains { descriptor in
            host.configStore.isModuleEnabled(descriptor.moduleID)
                && host.configStore.hotkey(for: descriptor.id)?.usesVoiceOverModifiers == true
        }
    }

    static func openVoiceOverUtility() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.VoiceOverUtility") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// In the panel: shown until dismissed.
struct VoiceOverShortcutCard: View {
    let host: ModuleHost

    @AppStorage("VoiceOverShortcutCardDismissed") private var isDismissed = false
    @State private var isVoiceOverOn = NSWorkspace.shared.isVoiceOverEnabled

    var body: some View {
        Group {
            if isVoiceOverOn, !isDismissed, VoiceOverShortcuts.overlap(in: host) {
                AttentionCard(
                    title: "VoiceOver uses Control-Option too",
                    detail: "In VoiceOver Utility, choose Caps Lock as the VoiceOver modifier. Or change Rig\u{2019}s shortcuts in Settings.",
                    actionTitle: "Open VoiceOver Utility",
                    onDismiss: { isDismissed = true },
                    action: VoiceOverShortcuts.openVoiceOverUtility
                )
            }
        }
        .onReceive(NSWorkspace.shared.publisher(for: \.isVoiceOverEnabled)) { isVoiceOverOn = $0 }
    }
}

/// In Settings > Shortcuts: shown as long as the shortcuts overlap.
struct VoiceOverShortcutNotice: View {
    let host: ModuleHost

    @State private var isVoiceOverOn = NSWorkspace.shared.isVoiceOverEnabled

    var body: some View {
        Group {
            if isVoiceOverOn, VoiceOverShortcuts.overlap(in: host) {
                Section {
                    SettingsNotice(
                        "VoiceOver also uses Control-Option. Choose Caps Lock as the VoiceOver modifier in VoiceOver Utility, or change the shortcuts below.",
                        actionTitle: "Open VoiceOver Utility",
                        action: VoiceOverShortcuts.openVoiceOverUtility
                    )
                }
            }
        }
        .onReceive(NSWorkspace.shared.publisher(for: \.isVoiceOverEnabled)) { isVoiceOverOn = $0 }
    }
}
