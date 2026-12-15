import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreKit
import CoreUI

@MainActor
final class OnboardingWindowController {
    private let host: ModuleHost
    private let onComplete: () -> Void
    private var window: NSWindow?

    init(host: ModuleHost, onComplete: @escaping () -> Void) {
        self.host = host
        self.onComplete = onComplete
    }

    func show() {
        let view = OnboardingView(host: host) { [weak self] in
            self?.window?.close()
            self?.window = nil
            self?.onComplete()
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Welcome to Rig"
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

private struct OnboardingView: View {
    let host: ModuleHost
    let onFinish: () -> Void

    @State private var selection: Set<String> = [
        RigModuleID.windowManager,
        RigModuleID.windowSwitcher,
        RigModuleID.clipboard,
        RigModuleID.audioControl,
        RigModuleID.keepAwake,
        RigModuleID.menuBar
    ]
    @State private var importError: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text("Welcome to Rig")
                    .font(.largeTitle.bold())
                Text("Choose the tools you want. You can change this anytime in Settings.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 36)
            .padding(.horizontal, 32)

            Form {
                Section {
                    ForEach(host.modules, id: \.id) { module in
                        Toggle(isOn: Binding(
                            get: { selection.contains(module.id) },
                            set: { if $0 { selection.insert(module.id) } else { selection.remove(module.id) } }
                        )) {
                            Label(module.name, systemImage: module.symbolName)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Button("Import Settings…", action: importConfig)
                Spacer()
                Button("Continue", action: finish)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: 460, height: 620)
        .alert("Couldn’t Import Settings", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try host.configStore.importConfig(from: url)
            complete()
        } catch {
            importError = error.localizedDescription
        }
    }

    private func finish() {
        for module in host.modules {
            host.configStore.setModuleEnabled(module.id, enabled: selection.contains(module.id))
        }
        complete()
    }

    private func complete() {
        host.configStore.setOnboardingCompleted(true)
        host.configStore.flushNow()
        Task {
            await host.reconcileAll()
            onFinish()
        }
    }
}
