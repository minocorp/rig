import Foundation
import Synchronization
import Testing
@testable import RecoveryKit

private func tempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("rig-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Crash report locator")
struct CrashReportLocatorTests {
    @Test func findsTheReportWithTheSamePidAlsoInRetired() throws {
        let root = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let retired = root.appendingPathComponent("Retired", isDirectory: true)
        try FileManager.default.createDirectory(at: retired, withIntermediateDirectories: true)
        let start = Date()
        let mainThread = IPSFixture.Thread(queue: "com.apple.main-thread", triggered: true, frames: [(0, 0x1234)])
        try IPSFixture.make(pid: 100, threads: [mainThread]).write(to: root.appendingPathComponent("Rig-2026-12-17-152634.ips"))
        try IPSFixture.make(pid: 200, threads: [mainThread]).write(to: retired.appendingPathComponent("Rig-2026-12-17-152635.ips"))
        try IPSFixture.make(pid: 300, threads: [mainThread]).write(to: root.appendingPathComponent("Other-2026-12-17-152636.ips"))
        try Data("garbage".utf8).write(to: root.appendingPathComponent("Rig-2026-12-17-152637.ips"))

        let locator = CrashReportLocator(directories: [root, retired])
        #expect(locator.findCrashReport(pid: 100, notBefore: start)?.report.pid == 100)
        #expect(locator.findCrashReport(pid: 200, notBefore: start)?.url.lastPathComponent == "Rig-2026-12-17-152635.ips")
        #expect(locator.findCrashReport(pid: 300, notBefore: start) == nil, "only Rig-*.ips")
        #expect(locator.findCrashReport(pid: 999, notBefore: start) == nil)
        #expect(locator.findCrashReport(pid: 100, notBefore: start.addingTimeInterval(3600)) == nil, "older files are ignored")
    }

    @Test func findsReadableJetsamEvents() throws {
        let root = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = "{\"bug_type\":\"298\"}\n{\"processes\":[{\"pid\":77,\"name\":\"Rig\",\"reason\":\"per-process-limit\"},{\"pid\":78,\"name\":\"Rig\"}],\"largestProcess\":\"Rig\"}"
        try Data(text.utf8).write(to: root.appendingPathComponent("JetsamEvent-2026-12-17-152634.ips"))
        let locator = CrashReportLocator(directories: [root])
        #expect(locator.findJetsamEvent(pid: 77, notBefore: Date()) != nil)
        #expect(locator.findJetsamEvent(pid: 78, notBefore: Date()) == nil, "listed but not killed: a kill -9 after a jetsam event is not jetsam")
        #expect(locator.findJetsamEvent(pid: 79, notBefore: Date()) == nil)
    }

    @Test func jetsamEventsAreReadFromTheSystemFolder() throws {
        let root = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let user = root.appendingPathComponent("user", isDirectory: true)
        let system = root.appendingPathComponent("system", isDirectory: true)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        let text = "{\"bug_type\":\"298\"}\n{\"processes\":[{\"pid\":77,\"name\":\"Rig\",\"reason\":\"vm-pageshortage\"}]}"
        try Data(text.utf8).write(to: system.appendingPathComponent("JetsamEvent-2026-12-17-152634.ips"))

        let locator = CrashReportLocator(directories: [user], jetsamDirectories: [system, user])
        #expect(locator.findJetsamEvent(pid: 77, notBefore: Date()) != nil)
        #expect(CrashReportLocator(directories: [user]).findJetsamEvent(pid: 77, notBefore: Date()) == nil)
        // JetsamEvent reports are system-wide; crash reports of a user process are not.
        #expect(CrashReportLocator.standard().jetsamDirectories.map(\.path).contains("/Library/Logs/DiagnosticReports"))
        #expect(!CrashReportLocator.standard().directories.map(\.path).contains("/Library/Logs/DiagnosticReports"))
    }

    @Test func diagnosticsKeepTheNewestCopies() throws {
        let root = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("src", isDirectory: true)
        let diagnostics = root.appendingPathComponent("diagnostics", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for i in 0..<5 {
            let url = source.appendingPathComponent("Rig-\(i).ips")
            try Data("{}".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1_000 + i))], ofItemAtPath: url.path)
            #expect(DiagnosticsArchive.store(report: url, in: diagnostics, keep: 3) == "Rig-\(i).ips")
        }
        try Data("{}".utf8).write(to: diagnostics.appendingPathComponent("hangs.jsonl"))
        DiagnosticsArchive.prune(diagnostics, keep: 3)
        let names = try FileManager.default.contentsOfDirectory(atPath: diagnostics.path).sorted()
        #expect(names == ["Rig-2.ips", "Rig-3.ips", "Rig-4.ips", "hangs.jsonl"])
    }
}

/// A system that remembers what was written, like the fakes in CoreKitTests.
final class FakeEffectsBackend: SystemEffectsBackend, Sendable {
    let hid: Mutex<[HIDKeyMapping]?>
    let pointer: Mutex<PointerSettings?>
    let writes = Mutex(0)

    init(hid: [HIDKeyMapping]?, pointer: PointerSettings?) {
        self.hid = Mutex(hid)
        self.pointer = Mutex(pointer)
    }

    func readHIDMapping() -> [HIDKeyMapping]? { hid.withLock { $0 } }
    func writeHIDMapping(_ mapping: [HIDKeyMapping]) -> Bool {
        writes.withLock { $0 += 1 }
        hid.withLock { $0 = mapping }
        return true
    }
    func readPointer() -> PointerSettings? { pointer.withLock { $0 } }
    func applyLinearPointer() -> Bool {
        pointer.withLock { $0 = PointerSettings(linear: true, scaling: -1) }
        return true
    }
    func restorePointer(_ original: PointerSettings) -> Bool {
        pointer.withLock { $0 = original }
        return true
    }
}

@Suite("Supervisor effect revert")
struct EffectRevertTests {
    let userPair = HIDKeyMapping(src: 0x7_0000_00E3, dst: 0x7_0000_00E4)

    @Test func revertsRigsChangesAndKeepsTheUsers() throws {
        let root = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("effects.json")
        let now = Date()
        try EffectJournalIO.save([
            EffectJournalEntry(effect: .hidKeyMapping(.capsLockToF18), original: .hidKeyMapping(wasPresent: false), owner: "input", build: "7", appliedAt: now),
            EffectJournalEntry(effect: .pointerLinear, original: .pointer(PointerSettings(linear: false, scaling: 0.6875)), owner: "input", build: "7", appliedAt: now),
        ], to: url)
        let backend = FakeEffectsBackend(hid: [userPair, .capsLockToF18], pointer: PointerSettings(linear: true, scaling: -1))

        let reports = EffectReverter.revertJournal(at: url, backend: backend)
        #expect(reports.count == 2)
        #expect(reports.allSatisfy { $0.reverted })
        #expect(backend.readHIDMapping() == [userPair])
        #expect(backend.readPointer() == PointerSettings(linear: false, scaling: 0.6875))
        #expect(EffectJournalIO.load(url) == .loaded([]))
    }

    @Test func leavesPairsTheUserHadAndKeepsWhatItCouldNotRead() throws {
        let root = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("effects.json")
        let entry = EffectJournalEntry(effect: .hidKeyMapping(.capsLockToF18), original: .hidKeyMapping(wasPresent: true), owner: "input", build: "7", appliedAt: Date())
        try EffectJournalIO.save([entry], to: url)
        let backend = FakeEffectsBackend(hid: [.capsLockToF18], pointer: nil)
        _ = EffectReverter.revertJournal(at: url, backend: backend)
        #expect(backend.readHIDMapping() == [.capsLockToF18])
        #expect(backend.writes.withLock { $0 } == 0)

        // Whole seconds: the journal stores ISO 8601 dates.
        let unreadable = EffectJournalEntry(effect: .hidKeyMapping(.capsLockToF18), original: .hidKeyMapping(wasPresent: false), owner: "input", build: "7", appliedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try EffectJournalIO.save([unreadable], to: url)
        let blind = FakeEffectsBackend(hid: nil, pointer: nil)
        let reports = EffectReverter.revertJournal(at: url, backend: blind)
        #expect(reports.map(\.reverted) == [false])
        #expect(EffectJournalIO.load(url) == .loaded([unreadable]))
    }

    @Test func missingOrCorruptJournalsAreLeftAlone() throws {
        let root = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("effects.json")
        let backend = FakeEffectsBackend(hid: [], pointer: nil)
        #expect(EffectReverter.revertJournal(at: url, backend: backend).isEmpty)
        try Data("nope".utf8).write(to: url)
        #expect(EffectReverter.revertJournal(at: url, backend: backend).isEmpty)
        #expect(EffectJournalIO.load(url) == .corrupt)
    }
}
