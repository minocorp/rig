import Foundation
import Testing
@testable import CoreKit

@Suite("OnceContinuation and timeouts")
struct ConcurrencyPrimitivesTests {
    @Test func onlyTheFirstResumeWins() async {
        let value: Int = await withCheckedContinuation { continuation in
            let once = OnceContinuation(continuation)
            #expect(once.resume(returning: 1))
            #expect(!once.resume(returning: 2))
            #expect(once.isResumed)
        }
        #expect(value == 1)
    }

    @Test func timeoutDoesNotWaitForAHungOperation() async {
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: TimeoutError.self) {
            try await withTimeout(.milliseconds(50)) {
                // Ignores cancellation on purpose, like a stuck module start.
                await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            }
        }
        #expect(clock.now - start < .seconds(2))
    }

    @Test func timeoutReturnsTheValueWhenFast() async throws {
        let value = try await withTimeout(.seconds(2)) { 42 }
        #expect(value == 42)
    }

    @Test func queueLabelsFollowTheAttributionRule() {
        #expect(RigQueueLabel.module("audioControl", "work") == "ai.minocorp.rig.audioControl.work")
        #expect(RigQueueLabel.moduleID(fromLabel: "ai.minocorp.rig.audioControl.work") == "audioControl")
        #expect(RigQueueLabel.moduleID(fromLabel: RigQueueLabel.core("input.keyboard")) == nil)
        #expect(RigQueueLabel.moduleID(fromLabel: "com.apple.main-thread") == nil)
    }

    @Test func activityTrackerRestoresThePreviousActivity() {
        let tracker = ActivityTracker()
        tracker.run(moduleID: "a", label: "outer") {
            #expect(tracker.snapshot?.label == "outer")
            tracker.run(moduleID: "b", label: "inner") {
                #expect(tracker.snapshot?.moduleID == "b")
            }
            #expect(tracker.snapshot?.moduleID == "a")
        }
        #expect(tracker.snapshot == nil)
    }
}
