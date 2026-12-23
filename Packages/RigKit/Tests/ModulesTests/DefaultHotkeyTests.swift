import CoreKit
import Modules
import Testing

/// Carbon refuses a second registration of the same keys in one process, so of two
/// defaults that collide only one ever works.
@MainActor
struct DefaultHotkeyTests {
    @Test func noTwoDefaultsUseTheSameKeys() {
        var actions: [HotkeySpec: [String]] = [:]
        for module in RigModules.all() {
            for (actionID, spec) in module.defaultHotkeys {
                actions[spec, default: []].append(actionID)
            }
        }
        #expect(!actions.isEmpty)
        for (spec, ids) in actions where ids.count > 1 {
            Issue.record("\(spec.displayString) is the default of \(ids.sorted().joined(separator: ", "))")
        }
    }

    /// The config migration tells which module owns a shortcut by the ID's prefix.
    @Test func actionIDsStartWithTheModuleID() {
        for module in RigModules.all() {
            for descriptor in module.hotkeyDescriptors {
                #expect(descriptor.id.hasPrefix("\(module.id)."))
            }
        }
    }

    /// Onboarding shows the summary, and the first shortcut in the list as the main one.
    @Test func everyModuleSaysWhatItDoes() {
        for module in RigModules.all() {
            #expect(!module.summary.isEmpty, "\(module.id)")
        }
    }
}
