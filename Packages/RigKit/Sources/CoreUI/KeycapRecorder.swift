import SwiftUI
import AppKit
import Carbon
import CoreKit

public struct KeycapRecorder: View {
    @Binding private var spec: HotkeySpec?
    private let host: ModuleHost?
    private let conflictText: String?

    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var suspension: InputSuspension?

    public init(spec: Binding<HotkeySpec?>, host: ModuleHost? = nil, conflictText: String? = nil) {
        self._spec = spec
        self.host = host
        self.conflictText = conflictText
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let conflictText, !isRecording {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(conflictText)
                    .accessibilityLabel(conflictText)
            }
            Button(action: toggleRecording) {
                Text(title)
                    .monospacedDigit()
                    .foregroundStyle(isRecording ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .frame(minWidth: 64)
            }
        }
        .onDisappear(perform: stopRecording)
    }

    private var title: String {
        if isRecording { return String(localized: "Type Shortcut") }
        return spec?.displayString ?? String(localized: "Record Shortcut")
    }

    private func toggleRecording() {
        isRecording ? stopRecording() : startRecording()
    }

    private func startRecording() {
        isRecording = true
        // Ends by itself after 30 s or when the window closes, if stopRecording never runs (K6).
        suspension = host?.suspendInput(reason: "recording a shortcut", window: NSApp.keyWindow)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            if event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete) {
                spec = nil
                stopRecording()
                return nil
            }
            let keyCode = UInt32(event.keyCode)
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var modifiers: [String] = []
            if flags.contains(.control) { modifiers.append("control") }
            if flags.contains(.option) { modifiers.append("option") }
            if flags.contains(.shift) { modifiers.append("shift") }
            if flags.contains(.command) { modifiers.append("command") }
            guard !modifiers.isEmpty || KeyCodeTable.isFunctionKey(keyCode) else { return nil }
            spec = HotkeySpec(keyCode: keyCode, modifiers: modifiers)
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
        }
        suspension?.end()
        suspension = nil
    }
}
