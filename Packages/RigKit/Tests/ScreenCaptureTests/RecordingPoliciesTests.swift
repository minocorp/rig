import AVFoundation
import Foundation
import Testing
@testable import ScreenCapture

struct RecordingLifecycleTests {
    @Test func secondStartIsRefusedWhileTheFirstStarts() {
        var lifecycle = RecordingLifecycle()
        let r1 = lifecycle.beginStart()
        #expect(r1)
        let r2 = lifecycle.beginStart()
        #expect(!r2)
        #expect(lifecycle.phase == .starting)
    }

    @Test func noStartWhileRecordingOrFinishing() {
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart()
        _ = lifecycle.startSucceeded()
        let r3 = lifecycle.beginStart()
        #expect(!r3)
        let r4 = lifecycle.request(.stop)
        #expect(r4 == .finishNow(.stop))
        let r5 = lifecycle.beginStart()
        #expect(!r5)
        lifecycle.finished()
        let r6 = lifecycle.beginStart()
        #expect(r6)
    }

    @Test func stopDuringStartIsAppliedOnceTheStreamRuns() {
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart()
        let r7 = lifecycle.request(.stop)
        #expect(r7 == .deferred)
        let r8 = lifecycle.startSucceeded()
        #expect(r8 == .stop)
        #expect(lifecycle.phase == .recording)
        #expect(lifecycle.pendingStop == nil)
        let r9 = lifecycle.request(.stop)
        #expect(r9 == .finishNow(.stop))
        #expect(lifecycle.phase == .finishing)
    }

    @Test func cancelIsNotDowngradedByALaterStop() {
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart()
        _ = lifecycle.request(.cancel)
        _ = lifecycle.request(.stop)
        #expect(lifecycle.pendingStop == .cancel)
        let r10 = lifecycle.startFailed()
        #expect(r10 == .cancel)
        #expect(lifecycle.phase == .idle)
        #expect(lifecycle.pendingStop == nil)
    }

    @Test func requestsWithoutARecordingAreIgnored() {
        var lifecycle = RecordingLifecycle()
        let r11 = lifecycle.request(.stop)
        #expect(r11 == .ignored)
        let r12 = lifecycle.request(.cancel)
        #expect(r12 == .ignored)
        let r13 = lifecycle.startSucceeded()
        #expect(r13 == nil)
        let r14 = lifecycle.startFailed()
        #expect(r14 == nil)
        #expect(lifecycle.phase == .idle)
    }

    @Test func stopWhileFinishingIsIgnored() {
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart()
        let r15 = lifecycle.startSucceeded()
        #expect(r15 == nil)
        let r16 = lifecycle.request(.cancel)
        #expect(r16 == .finishNow(.cancel))
        let r17 = lifecycle.request(.stop)
        #expect(r17 == .ignored)
        let r18 = lifecycle.request(.cancel)
        #expect(r18 == .ignored)
    }

    @Test func finishedOnlyEndsAFinishingRecording() {
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart()
        lifecycle.finished()
        #expect(lifecycle.phase == .starting)
        _ = lifecycle.startSucceeded()
        lifecycle.finished()
        #expect(lifecycle.phase == .recording)
    }
}

struct WriterFinishDecisionTests {
    @Test func failedWriterIsNeverFinished() {
        #expect(WriterFinishDecision.decide(status: .failed, sessionStarted: true, framesWritten: 300) == .discardFailed)
    }

    @Test func writersThatAreNotWritingAreDiscarded() {
        for status in [AVAssetWriter.Status.unknown, .completed, .cancelled, .failed] {
            #expect(WriterFinishDecision.decide(status: status, sessionStarted: true, framesWritten: 10) == .discardFailed)
            #expect(WriterFinishDecision.decide(status: status, sessionStarted: false, framesWritten: 0) == .discardFailed)
        }
    }

    @Test func writingWriterWithFramesIsFinished() {
        #expect(WriterFinishDecision.decide(status: .writing, sessionStarted: true, framesWritten: 1) == .finish)
    }

    @Test func writingWriterWithoutFramesIsDiscardedAsEmpty() {
        #expect(WriterFinishDecision.decide(status: .writing, sessionStarted: false, framesWritten: 0) == .discardEmpty)
        #expect(WriterFinishDecision.decide(status: .writing, sessionStarted: true, framesWritten: 0) == .discardEmpty)
    }

    @Test func onlyAWritingWriterIsCancelled() {
        #expect(WriterFinishDecision.mayCancel(.writing))
        for status in [AVAssetWriter.Status.unknown, .completed, .cancelled, .failed] {
            #expect(!WriterFinishDecision.mayCancel(status))
        }
    }
}

struct GIFRecordingBudgetTests {
    @Test func memoryBudgetIsAQuarterOfMemoryBetweenOneAndFourGiB() {
        #expect(GIFRecordingBudget.memoryBudget(physicalMemory: 8 << 30) == 2 << 30)
        #expect(GIFRecordingBudget.memoryBudget(physicalMemory: 16 << 30) == 4 << 30)
        #expect(GIFRecordingBudget.memoryBudget(physicalMemory: 128 << 30) == 4 << 30)
        #expect(GIFRecordingBudget.memoryBudget(physicalMemory: 2 << 30) == 1 << 30)
        #expect(GIFRecordingBudget.memoryBudget(physicalMemory: 0) == 1 << 30)
    }

    @Test func smallAreaStopsAtSixtySeconds() {
        let limit = GIFRecordingBudget.limit(width: 320, height: 240, fps: 12, physicalMemory: 16 << 30)
        #expect(limit == GIFRecordingBudget.Limit(frames: 720, reason: .duration))
    }

    @Test func largeAreaStopsAtTheMemoryBudget() {
        // 2 GiB / (1080 × 608 × 4 bytes × 3) = 272 frames, less than 60 s at 20 fps.
        let limit = GIFRecordingBudget.limit(width: 1080, height: 608, fps: 20, physicalMemory: 8 << 30)
        #expect(limit == GIFRecordingBudget.Limit(frames: 272, reason: .memory))
    }

    @Test func degenerateInputsStillAllowFrames() {
        let limit = GIFRecordingBudget.limit(width: 0, height: -5, fps: 0, physicalMemory: 0)
        #expect(limit == GIFRecordingBudget.Limit(frames: 60, reason: .duration))
        let huge = GIFRecordingBudget.limit(width: Int.max, height: Int.max, fps: Int.max, physicalMemory: .max)
        #expect(huge.frames >= 1)
        #expect(huge.reason == .memory)
    }
}

struct HandoffTests {
    @Test func valueDeliveredAfterTheCallerLeftIsRefused() {
        let handoff = Handoff<Int>()
        #expect(handoff.abandon() == nil)
        #expect(!handoff.deliver(1))
    }

    @Test func valueDeliveredBeforeTheCallerLeftIsHandedBackForCleanup() {
        let handoff = Handoff<Int>()
        #expect(handoff.deliver(5))
        #expect(handoff.abandon() == 5)
        #expect(handoff.abandon() == nil)
    }
}
