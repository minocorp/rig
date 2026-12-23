import CoreKit
import SwiftUI

/// One action with its shortcut, used in a module's settings and in the list of all
/// shortcuts.
public struct ShortcutRow: View {
    private let host: ModuleHost
    private let module: any UtilityModule
    private let descriptor: HotkeyDescriptor

    public init(host: ModuleHost, module: any UtilityModule, descriptor: HotkeyDescriptor) {
        self.host = host
        self.module = module
        self.descriptor = descriptor
    }

    public var body: some View {
        let current = host.configStore.hotkey(for: descriptor.id)
        LabeledContent {
            KeycapRecorder(
                spec: Binding(
                    get: { current },
                    set: { host.hotkeyRegistry.updateShortcut($0, for: descriptor.id) }
                ),
                host: host,
                conflictText: host.hotkeyRegistry.conflictDescription(for: descriptor.id)
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel(descriptor.actionTitle)
        } label: {
            HStack(spacing: 8) {
                if let region = descriptor.region {
                    RegionGlyph(region: region)
                }
                Text(descriptor.actionTitle)
            }
        }
        .contextMenu {
            Button("Clear Shortcut") {
                host.hotkeyRegistry.updateShortcut(nil, for: descriptor.id)
            }
            .disabled(current == nil)
            Button("Reset to Default") {
                host.hotkeyRegistry.resetShortcutToDefault(for: descriptor.id)
            }
            .disabled(module.defaultHotkeys[descriptor.id] == current)
        }
    }
}

/// A small screen with the part a window layout fills.
private struct RegionGlyph: View {
    let region: CGRect

    var body: some View {
        Canvas { context, size in
            let screen = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
            context.stroke(Path(roundedRect: screen, cornerRadius: 2.5), with: .style(.tertiary))
            let inner = screen.insetBy(dx: 2, dy: 2)
            let window = CGRect(
                x: inner.minX + region.minX * inner.width,
                y: inner.minY + region.minY * inner.height,
                width: region.width * inner.width,
                height: region.height * inner.height
            )
            context.fill(Path(roundedRect: window, cornerRadius: 1), with: .style(.secondary))
        }
        .frame(width: 24, height: 16)
        .accessibilityHidden(true)
    }
}
