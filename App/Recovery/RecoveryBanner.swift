import SwiftUI
import CoreKit
import CoreUI

/// The top of Control Center after a recovery, a quarantine or safe mode (§2.4).
struct RecoveryBanner: View {
    let recovery: RecoveryCenter
    let onDetails: () -> Void

    var body: some View {
        if let summary = recovery.quarantined.first {
            banner(
                symbol: "exclamationmark.triangle.fill",
                message: quarantineMessage(summary),
                primaryTitle: "Turn Back On",
                primary: { Task { await recovery.turnBackOn(summary.moduleID) } }
            )
        } else if recovery.isInSafeMode {
            banner(
                symbol: "exclamationmark.triangle.fill",
                message: "Rig started in safe mode after quitting unexpectedly several times. Modules are off.",
                primaryTitle: "Turn Back On",
                primary: { Task { await recovery.leaveSafeMode() } }
            )
        } else if recovery.showsRecoveryNotice {
            banner(
                symbol: "arrow.clockwise.circle.fill",
                message: recoveredMessage,
                primaryTitle: nil,
                primary: {}
            )
        }
    }

    private var recoveredMessage: String {
        guard let crash = recovery.recoveredCrash, CrashCulprit.isModule(crash.module) else {
            return "Rig quit unexpectedly and was reopened."
        }
        return "Rig quit unexpectedly in \(recovery.moduleName(crash.module)) and was reopened."
    }

    private func quarantineMessage(_ summary: CrashSummary) -> String {
        let name = recovery.moduleName(summary.moduleID)
        let others = recovery.quarantined.count - 1
        let base = "\(name) made Rig quit \(summary.crashCount) times, so it was turned off."
        return others > 0 ? base + " \(others) more \(others == 1 ? "module is" : "modules are") off too." : base
    }

    private func banner(symbol: String, message: String, primaryTitle: String?, primary: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if primaryTitle == nil {
                    Button {
                        recovery.dismissRecoveryNotice()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
                }
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Details", action: onDetails)
                if let primaryTitle {
                    Button(primaryTitle, action: primary)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.small)
        }
        .controlSurface()
    }
}
