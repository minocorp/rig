import SwiftUI
import AppKit
import CoreKit

public struct KeycapRecorder: View {
    @Binding private var spec: HotkeySpec?
    @State private var isRecording = false
    @State private var monitor: Any?

    public init(spec: Binding<HotkeySpec?>) {
        self._spec = spec
    }

    public var body: some View {
        HStack(spacing: 6) {
            Button(action: toggleRecording) {
                Text(buttonLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isRecording ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.14) : Color(nsColor: .quaternaryLabelColor).opacity(0.35))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(isRecording ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: 0.75)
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
        if isRecording { return "Press shortcut" }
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
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc cancels recording
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var mods: [String] = []
            if flags.contains(.control) { mods.append("control") }
            if flags.contains(.option) { mods.append("option") }
            if flags.contains(.shift) { mods.append("shift") }
            if flags.contains(.command) { mods.append("command") }
            guard !mods.isEmpty else { return nil }

            spec = HotkeySpec(keyCode: UInt32(event.keyCode), modifiers: mods)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        isRecording = false
    }
}
