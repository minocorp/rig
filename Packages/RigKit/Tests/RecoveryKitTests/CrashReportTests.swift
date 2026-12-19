import Foundation
import Testing
@testable import RecoveryKit

@Suite("Crash report parser")
struct CrashReportParserTests {
    @Test func readsHeaderAndBody() throws {
        let report = try #require(CrashReportParser.parse(Data(IPSFixture.mainThreadTrap.utf8)))
        #expect(report.bugType == "309")
        #expect(report.pid == 4242)
        #expect(report.build == "7")
        #expect(report.appVersion == "2.3.0")
        #expect(report.bundleID == "ai.minocorp.rig")
        #expect(report.sliceUUID == CrashReportParser.normalizeUUID(IPSFixture.rigUUID))
        #expect(report.exceptionType == "EXC_BREAKPOINT")
        #expect(report.signal == "SIGTRAP")
        #expect(report.crashedThread?.queue == "com.apple.main-thread")
        #expect(report.crashedThread?.frames.count == 4)
        #expect(report.crashedThread?.frames[1] == CrashReport.Frame(imageIndex: 0, imageOffset: 4096))
        #expect(report.images.count == 2)
        #expect(report.images[0].uuid == "0a1b2c3d4e5f3a6b8c7d9e0f1a2b3c4d")
        #expect(report.images[0].base == 4344594432)
        let uptime = try #require(report.processUptime)
        #expect(abs(uptime - 393.1745) < 0.01)
        #expect(report.lastExceptionBacktrace.isEmpty)
    }

    @Test func unreadableInputGivesNil() {
        #expect(CrashReportParser.parse(Data()) == nil)
        #expect(CrashReportParser.parse(Data("not json\nstill not json".utf8)) == nil)
        #expect(CrashReportParser.parse(Data("{\"bug_type\":\"309\"}\n[1,2,3]".utf8)) == nil)
    }

    @Test func toleratesMissingAndOddFields() throws {
        let text = """
        {"bug_type":"309"}
        {"pid":"12","faultingThread":7,"threads":[{"frames":[{"imageIndex":-1,"imageOffset":-5},"junk"]},42],"usedImages":["junk",{"uuid":5}],"exception":"junk"}
        """
        let report = try #require(CrashReportParser.parse(Data(text.utf8)))
        #expect(report.pid == nil)
        #expect(report.crashedThread == nil)
        #expect(report.threads.count == 1)
        #expect(report.threads[0].frames == [CrashReport.Frame(imageIndex: -1, imageOffset: nil)])
        #expect(report.images.count == 2)
        #expect(report.exceptionType == nil)
        // Attribution of a report like this never traps and says unknown.
        let result = CrashAttributor.attribute(report, map: IPSFixture.map())
        #expect(result.module == CrashCulprit.unknown)
    }

    @Test func singleObjectReportsAreRead() throws {
        let text = "{\"pid\":9,\"threads\":[]}\n"
        let report = try #require(CrashReportParser.parse(Data(text.utf8)))
        #expect(report.pid == 9)
    }

    @Test func jetsamEventsAreMatchedByPid() {
        let text = """
        {"bug_type":"298","name":"JetsamEvent"}
        {"processes":[{"pid":10,"name":"Safari"},{"pid":4242,"name":"Rig","reason":"per-process-limit"}],"largestProcess":"Rig"}
        """
        #expect(CrashReportParser.jetsamEventMentions(pid: 4242, in: Data(text.utf8)))
        // Every running process is listed; only the killed ones have a reason.
        #expect(!CrashReportParser.jetsamEventMentions(pid: 10, in: Data(text.utf8)))
        #expect(!CrashReportParser.jetsamEventMentions(pid: 11, in: Data(text.utf8)))
        #expect(!CrashReportParser.jetsamEventMentions(pid: 11, in: Data("garbage".utf8)))
    }
}

@Suite("Crash attribution")
struct CrashAttributionTests {
    @Test func mapLookupRespectsBoundaries() {
        let map = IPSFixture.map()
        #expect(map.module(atOffset: 0x0FFF) == nil)
        #expect(map.module(atOffset: 0x1000) == "audioControl")
        #expect(map.module(atOffset: 0x4FFF) == "audioControl")
        #expect(map.module(atOffset: 0x5000) == nil)
        #expect(map.module(atOffset: 0x6000) == "clipboard")
        #expect(map.module(atOffset: 0x9000) == nil)
        #expect(CrashAttributionMap(uuid: "x", imageBase: 0, ranges: []).module(atOffset: 1) == nil)
    }

    @Test func mainThreadTrapInAModuleIsHighConfidence() throws {
        let report = try #require(CrashReportParser.parse(Data(IPSFixture.mainThreadTrap.utf8)))
        let result = CrashAttributor.attribute(report, map: IPSFixture.map())
        #expect(result == CrashAttributionResult(module: "audioControl", confidence: .high, evidence: .crashedThread, queue: "com.apple.main-thread"))
    }

    @Test func coreFramesAboveTheModuleFrameAreSkipped() throws {
        // Trap in core code (0x5100) called from clipboard code (0x6100).
        let data = IPSFixture.make(threads: [
            .init(queue: "com.apple.main-thread", triggered: true, frames: [(1, 10), (0, 0x5100), (0, 0x6100), (0, 0x5200)]),
        ])
        let report = try #require(IPSFixture.parse(data))
        #expect(CrashAttributor.attribute(report, map: IPSFixture.map()).module == "clipboard")
    }

    @Test func onlyCoreFramesMeanCore() throws {
        let data = IPSFixture.make(threads: [
            .init(queue: "com.apple.main-thread", triggered: true, frames: [(1, 10), (0, 0x5100), (0, 0x0010)]),
        ])
        let report = try #require(IPSFixture.parse(data))
        let result = CrashAttributor.attribute(report, map: IPSFixture.map())
        #expect(result.module == CrashCulprit.core)
        #expect(result.confidence == .high)
        #expect(result.evidence == .coreFrames)
    }

    @Test func backgroundQueueTrapWithoutRigFramesUsesTheQueueLabel() throws {
        let data = IPSFixture.make(faultingThread: 1, threads: [
            .init(queue: "com.apple.main-thread", frames: [(1, 10)]),
            .init(queue: "ai.minocorp.rig.clipboard.work", triggered: true, frames: [(1, 20), (2, 30)]),
        ])
        let report = try #require(IPSFixture.parse(data))
        let result = CrashAttributor.attribute(report, map: IPSFixture.map())
        #expect(result == CrashAttributionResult(module: "clipboard", confidence: .medium, evidence: .queueLabel, queue: "ai.minocorp.rig.clipboard.work"))
    }

    @Test func backgroundQueueTrapWithModuleFramesIsHigh() throws {
        let data = IPSFixture.make(faultingThread: 1, threads: [
            .init(queue: "com.apple.main-thread", frames: [(1, 10)]),
            .init(queue: "ai.minocorp.rig.clipboard.work", frames: [(1, 20), (0, 0x1234)]),
        ])
        let report = try #require(IPSFixture.parse(data))
        // The frame wins over the label.
        let result = CrashAttributor.attribute(report, map: IPSFixture.map())
        #expect(result.module == "audioControl")
        #expect(result.confidence == .high)
    }

    @Test func objcExceptionUsesTheExceptionBacktraceFirst() throws {
        let data = IPSFixture.make(
            exceptionType: "EXC_CRASH",
            signal: "SIGABRT",
            threads: [
                .init(queue: "com.apple.main-thread", triggered: true, frames: [(2, 1), (2, 2), (0, 0x5100), (0, 0x6100)]),
            ],
            lastExceptionBacktrace: [(2, 5), (2, 6), (0, 0x2000), (0, 0x5100)]
        )
        let report = try #require(IPSFixture.parse(data))
        let result = CrashAttributor.attribute(report, map: IPSFixture.map())
        #expect(result.module == "audioControl")
        #expect(result.evidence == .exceptionBacktrace)
        #expect(report.signal == "SIGABRT")
    }

    /// NSApplicationCrashOnExceptions: AppKit catches the exception in -[NSApplication run]
    /// and traps in _crashOnException:, so the crashed thread has only core frames and the
    /// exception's stack is text in `asiBacktraces` (seen on macOS 27.2).
    @Test func appKitCrashOnExceptionUsesTheTextBacktrace() throws {
        // The Rig image's base is 4344594432 (0x102F54000).
        let text = """
        0   CoreFoundation                      0x000000018c8557b0 __exceptionPreprocess + 176
        1   libobjc.A.dylib                     0x00000001884b065c objc_exception_throw + 88
        2   Rig                                 0x0000000102f59100 core + 4
        3   Rig                                 0x0000000102f56000 $s8CrashLab0aB5TrapsO14raiseExceptionyyFZ + 128
        4   Rig                                 0x0000000102f59200 core + 8
        5   not a frame
        """
        let data = IPSFixture.make(
            threads: [
                .init(queue: "com.apple.main-thread", triggered: true, frames: [(2, 1), (0, 0x5100), (0, 0x10)]),
            ],
            asiBacktraces: [text]
        )
        let report = try #require(IPSFixture.parse(data))
        #expect(report.lastExceptionBacktrace == [
            CrashReport.Frame(imageIndex: 2, imageOffset: 0x1_884b_065c - 6_100_000_000),
            CrashReport.Frame(imageIndex: 0, imageOffset: 0x5100),
            CrashReport.Frame(imageIndex: 0, imageOffset: 0x2000),
            CrashReport.Frame(imageIndex: 0, imageOffset: 0x5200),
        ])
        let result = CrashAttributor.attribute(report, map: IPSFixture.map())
        #expect(result.module == "audioControl")
        #expect(result.confidence == .high)
        #expect(result.evidence == .exceptionBacktrace)
    }

    @Test func uuidMismatchSkipsFramesAndFallsBackToLabels() throws {
        let data = IPSFixture.make(rigImageUUID: IPSFixture.otherUUID, threads: [
            .init(queue: "ai.minocorp.rig.windowSwitcher.work", triggered: true, frames: [(0, 0x1234)]),
        ])
        let report = try #require(IPSFixture.parse(data))
        let result = CrashAttributor.attribute(report, map: IPSFixture.map())
        #expect(result.module == "windowSwitcher")
        #expect(result.confidence == .medium)

        let mainThread = IPSFixture.make(rigImageUUID: IPSFixture.otherUUID, threads: [
            .init(queue: "com.apple.main-thread", triggered: true, frames: [(0, 0x1234)]),
        ])
        let unknown = CrashAttributor.attribute(try #require(IPSFixture.parse(mainThread)), map: IPSFixture.map())
        #expect(unknown == CrashAttributionResult(module: CrashCulprit.unknown, confidence: .low, evidence: .none, queue: "com.apple.main-thread"))
    }

    @Test func labelsOfCoreAndForeignThreadsAreNotModules() throws {
        for label in ["ai.minocorp.rig.core.input.keyboard", "ai.minocorp.rig.tap.keyboard", "com.apple.root.default-qos", "ai.minocorp.rig."] {
            let data = IPSFixture.make(threads: [.init(name: label, triggered: true, frames: [(1, 1)])])
            let result = CrashAttributor.attribute(try #require(IPSFixture.parse(data)), map: IPSFixture.map())
            #expect(result.module == CrashCulprit.unknown, "label \(label)")
        }
    }

    @Test func withoutAMapAnyModuleLabelCounts() throws {
        let data = IPSFixture.make(threads: [.init(queue: "ai.minocorp.rig.display.work", triggered: true, frames: [(0, 0x1234)])])
        let result = CrashAttributor.attribute(try #require(IPSFixture.parse(data)), map: nil)
        #expect(result.module == "display")
        #expect(result.confidence == .medium)
    }

    @Test func mapFileRoundTrips() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(CrashAttributionMap.fileName)
        let json = """
        {"uuid":"0A1B2C3D-4E5F-3A6B-8C7D-9E0F1A2B3C4D","imageBase":4294967296,"modules":["audioControl"],
         "ranges":[{"module":"audioControl","start":8192,"end":12288},{"module":"audioControl","start":4096,"end":6144}]}
        """
        try Data(json.utf8).write(to: url)
        let map = try #require(CrashAttributionMap.load(from: url))
        #expect(map.ranges.map(\.start) == [4096, 8192])
        #expect(map.module(atOffset: 9000) == "audioControl")
        #expect(map.normalizedUUID == CrashReportParser.normalizeUUID(IPSFixture.rigUUID))
        #expect(CrashAttributionMap.load(from: directory.appendingPathComponent("missing.json")) == nil)
    }
}
