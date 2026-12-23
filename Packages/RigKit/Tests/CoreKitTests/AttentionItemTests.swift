import Foundation
import Testing
@testable import CoreKit

struct AttentionItemTests {
    @Test func oneEntryPerPermissionNamesEveryModule() {
        let items = AttentionItem.items(for: [
            (id: "a", name: "A", state: .needsPermission([.accessibility])),
            (id: "b", name: "B", state: .needsPermission([.accessibility, .screenRecording])),
        ])
        #expect(items == [
            .permission(.accessibility, modules: ["A", "B"]),
            .permission(.screenRecording, modules: ["B"]),
        ])
    }

    @Test func aFailureShowsOnlyOnceRigGaveUp() {
        let items = AttentionItem.items(for: [
            (id: "retrying", name: "Retrying", state: .failed(reason: .startTimeout, nextRetry: Date())),
            (id: "gaveUp", name: "Gave Up", state: .failed(reason: .startTimeout, nextRetry: nil)),
        ])
        #expect(items == [.failed(moduleID: "gaveUp", name: "Gave Up")])
    }

    @Test func workingAndTurnedOffModulesNeedNothing() {
        let states: [ModuleState] = [.off, .starting, .running(.ok), .running(.degraded("slow")), .safeMode]
        #expect(AttentionItem.items(for: states.map { (id: "m", name: "M", state: $0) }).isEmpty)
    }
}
