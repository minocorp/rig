import Foundation
import Testing
@testable import RecoveryKit

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func crash(_ module: String, at seconds: TimeInterval, build: String = "7", kind: ExitKind = .crash) -> CrashRecord {
    CrashRecord(time: t0.addingTimeInterval(seconds), build: build, kind: kind, module: module, confidence: .high)
}

@Suite("Recovery policy")
struct RecoveryPolicyTests {
    let policy = RecoveryPolicy.standard

    @Test func secondCrashOfAModuleInADayQuarantinesItForThatBuild() {
        var ledger = CrashLedger()
        let first = policy.apply(crash("audioControl", at: 0), to: &ledger)
        #expect(first.quarantined == nil)
        #expect(first.relaunch)
        let second = policy.apply(crash("audioControl", at: 3600), to: &ledger)
        #expect(second.quarantined?.module == "audioControl")
        #expect(second.quarantined?.crashCount == 2)
        #expect(second.relaunch, "the app is relaunched with the module off")
        #expect(policy.effectiveState(of: ledger, build: "7").quarantined.keys.sorted() == ["audioControl"])
        #expect(ledger.safeMode == nil)
    }

    @Test func crashesInDifferentBuildsOrADayApartDoNotQuarantine() {
        var ledger = CrashLedger()
        _ = policy.apply(crash("audioControl", at: 0, build: "6"), to: &ledger)
        #expect(policy.apply(crash("audioControl", at: 60, build: "7"), to: &ledger).quarantined == nil)
        #expect(policy.apply(crash("audioControl", at: 60 + 24 * 3600 + 1, build: "7"), to: &ledger).quarantined == nil)
        #expect(policy.apply(crash("clipboard", at: 90_000), to: &ledger).quarantined == nil)
    }

    @Test func anUpdateLiftsQuarantineAndItComesBackAfterTwoMoreCrashes() {
        var ledger = CrashLedger()
        _ = policy.apply(crash("audioControl", at: 0, build: "6"), to: &ledger)
        _ = policy.apply(crash("audioControl", at: 10, build: "6"), to: &ledger)
        #expect(policy.effectiveState(of: ledger, build: "6").quarantined["audioControl"] != nil)
        #expect(policy.effectiveState(of: ledger, build: "7").quarantined.isEmpty)

        #expect(policy.apply(crash("audioControl", at: 1000, build: "7"), to: &ledger).quarantined == nil)
        let again = policy.apply(crash("audioControl", at: 2000, build: "7"), to: &ledger)
        #expect(again.quarantined?.build == "7")
        #expect(policy.effectiveState(of: ledger, build: "7").quarantined["audioControl"]?.crashCount == 2)
    }

    @Test func turningAModuleBackOnStartsTheCountAgain() {
        var ledger = CrashLedger()
        _ = policy.apply(crash("audioControl", at: 0), to: &ledger)
        _ = policy.apply(crash("audioControl", at: 10), to: &ledger)
        policy.clearQuarantine("audioControl", in: &ledger, at: t0.addingTimeInterval(20))
        #expect(policy.effectiveState(of: ledger, build: "7").quarantined.isEmpty)
        #expect(policy.apply(crash("audioControl", at: 30), to: &ledger).quarantined == nil)
        #expect(policy.apply(crash("audioControl", at: 40), to: &ledger).quarantined != nil)
    }

    @Test func threeCoreOrUnknownCrashesInTenMinutesTurnOnSafeMode() {
        var ledger = CrashLedger()
        _ = policy.apply(crash(CrashCulprit.core, at: 0), to: &ledger)
        #expect(policy.apply(crash(CrashCulprit.unknown, at: 100), to: &ledger).enteredSafeMode == nil)
        let third = policy.apply(crash(CrashCulprit.unknown, at: 200), to: &ledger)
        #expect(third.enteredSafeMode?.reason == .repeatedCoreCrashes)
        #expect(third.enteredSafeMode?.crashIDs.count == 3)
        #expect(third.relaunch)
        #expect(policy.effectiveState(of: ledger, build: "7").safeMode != nil)
        // Module crashes never count toward safe mode.
        var other = CrashLedger()
        for i in 0..<3 {
            _ = policy.apply(crash("clipboard", at: Double(i) * 10, build: "b\(i)"), to: &other)
        }
        #expect(other.safeMode == nil)
    }

    @Test func coreCrashesSpreadOverMoreThanTenMinutesDoNot() {
        var ledger = CrashLedger()
        _ = policy.apply(crash(CrashCulprit.core, at: 0), to: &ledger)
        _ = policy.apply(crash(CrashCulprit.core, at: 400), to: &ledger)
        #expect(policy.apply(crash(CrashCulprit.core, at: 700), to: &ledger).enteredSafeMode == nil)
    }

    @Test func leavingSafeModeResetsItsCount() {
        var ledger = CrashLedger()
        for i in 0..<3 { _ = policy.apply(crash(CrashCulprit.unknown, at: Double(i)), to: &ledger) }
        #expect(ledger.safeMode != nil)
        policy.exitSafeMode(in: &ledger, at: t0.addingTimeInterval(5))
        #expect(ledger.safeMode == nil)
        _ = policy.apply(crash(CrashCulprit.unknown, at: 10), to: &ledger)
        #expect(policy.apply(crash(CrashCulprit.unknown, at: 11), to: &ledger).enteredSafeMode == nil)
    }

    @Test func relaunchBacksOffThenStopsAtTheFifthExitInTenMinutes() {
        var ledger = CrashLedger()
        var delays: [TimeInterval?] = []
        var relaunches: [Bool] = []
        for i in 0..<6 {
            let decision = policy.apply(crash("m\(i)", at: Double(i) * 30), to: &ledger)
            delays.append(decision.relaunchDelay)
            relaunches.append(decision.relaunch)
            if i == 4 {
                #expect(decision.stoppedRelaunching)
                #expect(decision.enteredSafeMode?.reason == .relaunchStopped)
            }
        }
        #expect(relaunches == [true, true, true, true, false, false])
        #expect(delays == [2, 10, 60, 60, nil, nil])
        #expect(ledger.safeMode?.reason == .relaunchStopped)
    }

    @Test func exitsOlderThanTheWindowDoNotStopRelaunching() {
        var ledger = CrashLedger()
        for i in 0..<4 { _ = policy.apply(crash("m\(i)", at: Double(i)), to: &ledger) }
        let later = policy.apply(crash("m9", at: 601 + 3), to: &ledger)
        #expect(later.relaunch)
        #expect(later.recentExits == 1)
        #expect(later.relaunchDelay == 2)
    }

    @Test func killedExitsAreRecordedButNeverRelaunchedOrCounted() {
        var ledger = CrashLedger()
        let killed = policy.apply(crash(CrashCulprit.unknown, at: 0, kind: .killed), to: &ledger)
        #expect(!killed.relaunch)
        #expect(killed.relaunchDelay == nil)
        #expect(ledger.records.count == 1)
        for i in 1...6 { _ = policy.apply(crash(CrashCulprit.unknown, at: Double(i), kind: .killed), to: &ledger) }
        #expect(ledger.safeMode == nil)
        let first = policy.apply(crash("audioControl", at: 10), to: &ledger)
        #expect(first.relaunch)
        #expect(first.relaunchDelay == 2)
    }

    @Test func jetsamExitsAreRelaunchedButDoNotQuarantine() {
        var ledger = CrashLedger()
        let decision = policy.apply(crash(CrashCulprit.unknown, at: 0, kind: .jetsam), to: &ledger)
        #expect(decision.relaunch)
        for i in 1...2 { _ = policy.apply(crash(CrashCulprit.unknown, at: Double(i), kind: .jetsam), to: &ledger) }
        #expect(ledger.safeMode == nil)
    }
}

@Suite("Crash ledger")
struct CrashLedgerTests {
    @Test func keepsTheLastFiftyRecords() {
        var ledger = CrashLedger()
        for i in 0..<60 {
            ledger.append(CrashRecord(id: "r\(i)", time: t0, build: "7", kind: .crash, module: "core", confidence: .high))
        }
        #expect(ledger.records.count == 50)
        #expect(ledger.records.first?.id == "r10")
        #expect(ledger.records.last?.id == "r59")
    }

    @Test func roundTripsAndKeepsCorruptFilesAside() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("crash-ledger.json")
        #expect(CrashLedgerStore.load(url) == CrashLedger())

        var ledger = CrashLedger()
        _ = RecoveryPolicy.standard.apply(crash("audioControl", at: 0), to: &ledger)
        _ = RecoveryPolicy.standard.apply(crash("audioControl", at: 5), to: &ledger)
        ledger.lastRecovery = RecoveryNote(crashID: "x", module: "audioControl", confidence: .high, exitedAt: t0, relaunchedAt: t0)
        try CrashLedgerStore.save(ledger, to: url)
        #expect(CrashLedgerStore.load(url) == ledger)

        try Data("{ not json".utf8).write(to: url)
        #expect(CrashLedgerStore.load(url) == CrashLedger())
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.contains { $0.hasPrefix("crash-ledger.corrupt-") })
    }

    @Test func aBadFieldDoesNotLoseTheRest() throws {
        let json = """
        {"version":1,"records":[{"id":"a","time":"2027-01-15T08:00:00Z","build":"7","kind":"crash","module":"core","confidence":"high"}],
         "quarantine":"oops","safeModeClearedAt":42}
        """
        let ledger = try CrashLedgerStore.decoder.decode(CrashLedger.self, from: Data(json.utf8))
        #expect(ledger.records.map(\.id) == ["a"])
        #expect(ledger.quarantine.isEmpty)
        #expect(ledger.safeModeClearedAt == nil)
    }

    @Test func supervisorPolicyDefaultsAndRoundTrips() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("supervisor-policy.json")
        #expect(SupervisorPolicyStore.load(url) == SupervisorPolicy())
        let policy = SupervisorPolicy(launchAtLogin: true, agentMigratedAt: t0, migratedAppPaths: ["/Applications/Rig.app"], migratedFromMainApp: true)
        try SupervisorPolicyStore.save(policy, to: url)
        #expect(SupervisorPolicyStore.load(url) == policy)
        try Data("{}".utf8).write(to: url)
        #expect(SupervisorPolicyStore.load(url).launchAtLogin == false)
    }

    @Test func theSupervisorOpensRigOnlyWhenStartedAtLogin() {
        #expect(SupervisorStartupAction.decide(heardFromRig: false, rigRunning: false, launchAtLogin: true) == .openRig)
        #expect(SupervisorStartupAction.decide(heardFromRig: false, rigRunning: false, launchAtLogin: false) == .exit)
        #expect(SupervisorStartupAction.decide(heardFromRig: false, rigRunning: true, launchAtLogin: true) == .waitForHello)
        // Started on demand by a hello, then Rig quit with a goodbye within the startup
        // grace: the quit was deliberate, so launch at login must not reopen it.
        #expect(SupervisorStartupAction.decide(heardFromRig: true, rigRunning: false, launchAtLogin: true) == .exit)
        #expect(SupervisorStartupAction.decide(heardFromRig: true, rigRunning: true, launchAtLogin: true) == .waitForHello)
    }

    @Test func theRelaunchStopCountsExitsWhileTheLedgerCannotBeWritten() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // A file where the runtime folder should be: every write fails.
        try Data("x".utf8).write(to: directory)
        let file = CrashLedgerFile(url: directory.appendingPathComponent("runtime/crash-ledger.json"))

        var decisions: [RecoveryPolicy.Decision] = []
        for i in 0..<5 {
            var ledger = file.load()
            decisions.append(RecoveryPolicy.standard.apply(crash("unknown", at: Double(i) * 30), to: &ledger))
            #expect(throws: (any Error).self) { try file.save(ledger) }
        }
        #expect(decisions.map(\.recentExits) == [1, 2, 3, 4, 5])
        #expect(decisions.last?.stoppedRelaunching == true)
        #expect(file.load().safeMode != nil)

        // Once writing works again the kept ledger goes to disk.
        try FileManager.default.removeItem(at: directory)
        var ledger = file.load()
        _ = RecoveryPolicy.standard.apply(crash("unknown", at: 200), to: &ledger)
        try file.save(ledger)
        #expect(CrashLedgerStore.load(file.url).records.count == 6)
    }

    @Test func flushWritesAKeptLedgerOnceWritingWorksAgain() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("x".utf8).write(to: directory)
        let file = CrashLedgerFile(url: directory.appendingPathComponent("runtime/crash-ledger.json"))
        #expect(file.flush())

        var ledger = file.load()
        _ = RecoveryPolicy.standard.apply(crash("unknown", at: 0), to: &ledger)
        #expect(throws: (any Error).self) { try file.save(ledger) }
        // The supervisor stays while this is false, so the next one does not start from
        // the old file and forget this exit.
        #expect(file.hasUnsavedLedger)
        #expect(!file.flush())
        #expect(file.hasUnsavedLedger)

        try FileManager.default.removeItem(at: directory)
        #expect(file.flush())
        #expect(!file.hasUnsavedLedger)
        #expect(CrashLedgerStore.load(file.url).records.count == 1)
    }
}
