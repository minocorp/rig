#if DEBUG
import AppKit
import CoreGraphics
import CoreKit
import CoreUI
import SwiftUI

/// What Crash Lab can do to Rig (§11.3, §14 E2E). Raw values are the names the debug
/// triggers accept.
public enum CrashLabAction: String, CaseIterable, Identifiable, Sendable {
    case timerTrap
    case queueTrap
    case objcException
    case mainHang5s
    case slowKeyHandler
    case effectThenTrap

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .timerTrap: return "Trap in a timer callback"
        case .queueTrap: return "Trap on the work queue"
        case .objcException: return "Objective-C exception in a callback"
        case .mainHang5s: return "Hang the main thread for 5 seconds"
        case .slowKeyHandler: return "Slow keyboard handler"
        case .effectThenTrap: return "Hold an effect, then trap"
        }
    }

    var detail: String {
        switch self {
        case .timerTrap:
            return "An rt.every callback builds a dictionary with duplicate keys, like the 2.2 crash. Rig quits."
        case .queueTrap:
            return "An rt.blocking call traps on ai.minocorp.rig.crashLab.work. Rig quits."
        case .objcException:
            return "An rt.after callback raises NSInternalInconsistencyException. Rig quits."
        case .mainHang5s:
            return "An rt.after callback sleeps on the main thread for 5 seconds. Rig stops responding, then records a hang."
        case .slowKeyHandler:
            return "Adds a keyboard handler that sleeps 2 seconds on every key press until Crash Lab stops. The input router should pause it."
        case .effectThenTrap:
            // rig-allow: hidutil description text only; the mapping goes through rt.effects
            return "Holds an identity mapping of F24 through hidutil, then traps. The supervisor should remove the mapping."
        }
    }

    var buttonTitle: String {
        switch self {
        case .mainHang5s: return "Hang"
        case .slowKeyHandler: return "Add Handler"
        default: return "Crash"
        }
    }
}

/// A Debug-only module that breaks Rig on purpose through the real runtime paths, so the
/// supervisor, attribution, quarantine, the watchdog and the input router can be tested
/// end to end. Triggered from its settings (after a confirmation) or, without UI, by the
/// app's debug triggers.
@MainActor
public final class CrashLabModule: UtilityModule, CrashLabActionPerforming {
    public static let descriptor = ModuleDescriptor(
        id: "crashLab",
        name: "Crash Lab",
        symbolName: "ladybug",
        inputLanes: [.keyboard],
        effects: [.hidKeyMapping]
    )

    /// F24 to F24: visible in `hidutil property --get UserKeyMapping`, changes nothing.
    static let harmlessMapping = HIDKeyMapping(src: 0x7_0000_0073, dst: 0x7_0000_0073)

    public static var crashLabActionNames: [String] { CrashLabAction.allCases.map(\.rawValue) }

    private var runtime: ModuleRuntime?

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        runtime = rt
        rt.log.notice("Crash Lab is ready")
    }

    public func willStop(_ rt: ModuleRuntime) async {
        runtime = nil
    }

    public func makeSettingsView(_ ctx: ModuleSettingsContext) -> AnyView {
        AnyView(CrashLabSettingsView(module: self, isRunning: { [weak ctx] in
            ctx?.host?.state(for: Self.descriptor.id).isRunning ?? false
        }))
    }

    public func performCrashLabAction(named name: String) async -> Bool {
        guard let action = CrashLabAction(rawValue: name) else { return false }
        return await perform(action)
    }

    /// Runs `action` through the module's runtime. False when Crash Lab is not running.
    @discardableResult
    public func perform(_ action: CrashLabAction) async -> Bool {
        guard let rt = runtime, rt.isOpen else {
            RigLog.logger("crashLab").error("Crash Lab is not running; turn it on first")
            return false
        }
        rt.log.notice("Crash Lab action \(action.rawValue, privacy: .public)")
        switch action {
        case .timerTrap:
            rt.every(.milliseconds(250), "crashlab.timerTrap") {
                CrashLabTraps.duplicateKeys()
            }
        case .queueTrap:
            rt.task("crashlab.queueTrap") { [weak rt] in
                _ = try? await rt?.blocking("crashlab.queueTrap", timeout: .seconds(5)) { () -> Int in
                    CrashLabTraps.trap("work queue")
                }
            }
        case .objcException:
            rt.after(.milliseconds(250), "crashlab.objcException") {
                CrashLabTraps.raiseException()
            }
        case .mainHang5s:
            rt.after(.milliseconds(250), "crashlab.mainHang5s") {
                Thread.sleep(forTimeInterval: 5)
            }
        case .slowKeyHandler:
            rt.input.key("crashlab.slowKey", onReset: { _ in }) { type, _, _, _ in
                if type == .keyDown {
                    Thread.sleep(forTimeInterval: 2)
                }
                return .passThrough
            }
        case .effectThenTrap:
            do {
                try await rt.effects.hold(.hidKeyMapping(Self.harmlessMapping))
            } catch {
                rt.log.error("could not hold the F24 mapping: \(String(describing: error), privacy: .public)")
                return false
            }
            rt.log.notice("holding \(Self.harmlessMapping.description, privacy: .public); trapping in 0.5 s")
            rt.after(.milliseconds(500), "crashlab.effectThenTrap") {
                CrashLabTraps.trap("after holding a persistent effect")
            }
        }
        return true
    }
}

/// Kept out of line so the faulting frame is Crash Lab code, as in a real module crash.
enum CrashLabTraps {
    /// The 2.0–2.2 crash (A0): two running apps with pid -1 in one dictionary.
    @inline(never)
    static func duplicateKeys() {
        let pid: Int32 = ProcessInfo.processInfo.processIdentifier > 0 ? -1 : -2
        // rig-allow: unique-keys Crash Lab reproduces the A0 crash on purpose
        let byPID = Dictionary(uniqueKeysWithValues: [(pid, "first"), (pid, "second")])
        withExtendedLifetime(byPID) {}
    }

    @inline(never)
    static func trap(_ what: String) -> Never {
        preconditionFailure("Crash Lab: \(what)")
    }

    /// Uncaught on the main thread; Rig sets NSApplicationCrashOnExceptions so AppKit does
    /// not swallow it.
    @inline(never)
    static func raiseException() {
        NSException(
            name: .internalInconsistencyException,
            reason: "Crash Lab: Objective-C exception from a module callback",
            userInfo: nil
        ).raise()
    }
}

private struct CrashLabSettingsView: View {
    let module: CrashLabModule
    let isRunning: () -> Bool

    @State private var pending: CrashLabAction?

    var body: some View {
        Section {
            Text("Debug builds only. Each action crashes, hangs or slows Rig on purpose to test automatic recovery. The same actions can be triggered with the ai.minocorp.rig.crashlab distributed notification or --crash-lab <action>.")
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(CrashLabAction.allCases) { action in
                LabeledContent {
                    Button(action.buttonTitle) { pending = action }
                        .disabled(!isRunning())
                } label: {
                    Text(action.title)
                    Text(action.detail)
                }
            }
        } header: {
            Text("Crash Lab")
        }
        .confirmationDialog(
            pending?.title ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { action in
            Button(action.buttonTitle, role: .destructive) {
                Task { await module.perform(action) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            Text(action.detail)
        }
    }
}
#endif
