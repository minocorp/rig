import SwiftUI
import AppKit
import CoreKit

public struct KeycapRecorder: View {
    @Binding private var spec: HotkeySpec?
    private let host: ModuleHost?
    private let conflictText: String?

    @State private var isRecording = false
    @State private var monitor: Any?

    public init(
        spec: Binding<HotkeySpec?>,
        host: ModuleHost? = nil,
        conflictText: String? = nil
    ) {
        self._spec = spec
        self.host = host
        self.conflictText = conflictText
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let conflictText, !isRecording {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help(conflictText)
            }

            Button(action: toggleRecording) {
                Text(buttonLabel)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(isRecording ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.14) : Color(nsColor: .quaternaryLabelColor).opacity(0.35))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(
                                isRecording
                                    ? Color.accentColor
                                    : (conflictText != nil ? Color.orange.opacity(0.8) : Color(nsColor: .separatorColor)),
                                lineWidth: 0.75
                            )
                    )
            }
            .buttonStyle(.plain)

            if spec != nil && !isRecording {
                Button("Clear") {
                    spec = nil
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private var buttonLabel: String {
        if isRecording { return "Press shortcut..." }
        return spec?.displayString ?? "Record"
    }

    private func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        isRecording = true
        host?.suspendHotkeysForRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc cancels recording
                stopRecording()
                return nil
            }
            let keyCode = UInt32(event.keyCode)
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var mods: [String] = []
            if flags.contains(.control) { mods.append("control") }
            if flags.contains(.option) { mods.append("option") }
            if flags.contains(.shift) { mods.append("shift") }
            if flags.contains(.command) { mods.append("command") }

            // Allow function keys without modifiers; require at least one modifier for regular keys
            guard !mods.isEmpty || KeyCodeTable.isFunctionKey(keyCode) else { return nil }

            spec = HotkeySpec(keyCode: keyCode, modifiers: mods)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if isRecording {
            isRecording = false
            host?.suspendHotkeysForRecording(false)
        }
    }
}
