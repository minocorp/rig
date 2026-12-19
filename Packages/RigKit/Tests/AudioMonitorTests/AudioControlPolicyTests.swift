import CoreAudio
import CoreKit
import Foundation
import Testing
@testable import AudioControl

private func process(_ objectID: AudioObjectID, pid: pid_t, bundle: String?, playing: Bool) -> AudioProcessSnapshot {
    AudioProcessSnapshot(objectID: objectID, pid: pid, bundleID: bundle, isRunningOutput: playing)
}

private func resolve(_ processes: [AudioProcessSnapshot], tapped: Set<AudioObjectID> = [], bundles: [pid_t: String] = [:]) -> [AudioProcessCandidate] {
    AudioAppResolver.resolve(processes, bundleIDForPID: { bundles[$0] }, tappedProcessIDs: tapped)
}

private func app(_ key: String, object: AudioObjectID = 1, playing: Bool = true, profile: AudioAppProfile) -> ActiveAudioApp {
    ActiveAudioApp(id: key, pid: 100, processObjectID: object, name: key, bundleID: key, isRunningOutput: playing, profile: profile)
}

private let louder = AudioAppProfile(volume: 1.5)

@Suite("AudioAppResolver (A2)")
struct AudioAppResolverTests {
    @Test func idleProcessListedFirstDoesNotTakeTheTapFromThePlayingOne() {
        // The audit's case: idle A comes first and shares the key of tapped, playing B.
        let idle = process(10, pid: 100, bundle: "com.example.browser", playing: false)
        let playing = process(11, pid: 101, bundle: "com.example.browser", playing: true)
        let result = resolve([idle, playing], tapped: [11])
        #expect(result.map(\.process.objectID) == [11])
        #expect(result.first?.key == "com.example.browser")
    }

    @Test func playingProcessWinsOverAnIdleTappedOne() {
        let idleTapped = process(10, pid: 100, bundle: "com.example.player", playing: false)
        let playing = process(11, pid: 101, bundle: "com.example.player", playing: true)
        #expect(resolve([idleTapped, playing], tapped: [10]).map(\.process.objectID) == [11])
    }

    @Test func tappedProcessKeepsTheTapWhenSeveralPlay() {
        let first = process(10, pid: 100, bundle: "com.example.app", playing: true)
        let tapped = process(11, pid: 101, bundle: "com.example.app", playing: true)
        #expect(resolve([first, tapped], tapped: [11]).map(\.process.objectID) == [11])
    }

    @Test func firstPlayingProcessWinsWhenNoneIsTapped() {
        let a = process(10, pid: 100, bundle: "com.example.app", playing: true)
        let b = process(11, pid: 101, bundle: "com.example.app", playing: true)
        #expect(resolve([a, b]).map(\.process.objectID) == [10])
    }

    @Test func idleUntappedAppsAreNotListed() {
        let idle = process(10, pid: 100, bundle: "com.example.idle", playing: false)
        #expect(resolve([idle]).isEmpty)
    }

    @Test func idleTappedProcessStaysListedSoAPauseKeepsTheTap() {
        let paused = process(10, pid: 100, bundle: "com.example.video", playing: false)
        #expect(resolve([paused], tapped: [10]).map(\.process.objectID) == [10])
    }

    @Test func bundleIDFallsBackToTheRunningAppThenToThePID() {
        let fromHAL = process(1, pid: 100, bundle: "com.example.hal", playing: true)
        let fromRunningApp = process(2, pid: 200, bundle: nil, playing: true)
        let bare = process(3, pid: 300, bundle: nil, playing: true)
        let result = resolve([fromHAL, fromRunningApp, bare], bundles: [100: "ignored", 200: "com.example.running"])
        #expect(result.map(\.key) == ["com.example.hal", "com.example.running", "pid:300"])
    }

    @Test func emptyBundleIDUsesThePID() {
        #expect(AudioAppResolver.key(bundleID: "", pid: 42) == "pid:42")
    }

    @Test func keysAreUniqueEvenWhenProcessesRepeat() {
        let processes = (0..<5).map { process(AudioObjectID($0), pid: 7, bundle: nil, playing: true) }
        let result = resolve(processes)
        #expect(result.count == 1)
        #expect(Set(result.map(\.key)).count == result.count)
    }
}

@Suite("TapBackoff (A1)")
struct TapBackoffTests {
    private let identity = TapIdentity(processObjectID: 5, outputUID: "out")

    @Test func delaysDoubleFromThreeSecondsUpToFiveMinutes() {
        let delays = (1...10).map { TapBackoff.delay(afterFailures: $0) }
        #expect(delays == [3, 6, 12, 24, 48, 96, 192, 300, 300, 300])
        #expect(TapBackoff.delay(afterFailures: 0) == 0)
        #expect(TapBackoff.delay(afterFailures: 10_000) == 300)
    }

    @Test func failedAppWaitsUntilItsRetryTime() {
        var backoff = TapBackoff()
        #expect(backoff.allows("app", identity: identity, now: 0))
        #expect(backoff.recordFailure("app", identity: identity, now: 100) == 3)
        #expect(!backoff.allows("app", identity: identity, now: 102.9))
        #expect(backoff.allows("app", identity: identity, now: 103))
        #expect(backoff.recordFailure("app", identity: identity, now: 103) == 6)
        #expect(!backoff.allows("app", identity: identity, now: 108))
        #expect(backoff.failures(for: "app") == 2)
    }

    @Test func otherAppsAreNotHeldBack() {
        var backoff = TapBackoff()
        backoff.recordFailure("app", identity: identity, now: 0)
        #expect(backoff.allows("other", identity: identity, now: 0))
    }

    @Test func aNewProcessOrOutputIsTriedAtOnceAndCountsFromOne() {
        var backoff = TapBackoff()
        backoff.recordFailure("app", identity: identity, now: 0)
        backoff.recordFailure("app", identity: identity, now: 3)
        let relaunched = TapIdentity(processObjectID: 6, outputUID: "out")
        #expect(backoff.allows("app", identity: relaunched, now: 4))
        #expect(backoff.recordFailure("app", identity: relaunched, now: 4) == 3)
        #expect(backoff.failures(for: "app") == 1)
    }

    @Test func healthyTapClearsItsFailures() {
        var backoff = TapBackoff()
        backoff.recordFailure("app", identity: identity, now: 0)
        backoff.recordHealthy("app")
        #expect(backoff.allows("app", identity: identity, now: 0))
        #expect(backoff.maxFailures == 0)
    }

    @Test func pruneForgetsAppsThatAreGone() {
        var backoff = TapBackoff()
        backoff.recordFailure("gone", identity: identity, now: 0)
        backoff.recordFailure("kept", identity: identity, now: 0)
        backoff.prune(keeping: ["kept"])
        #expect(backoff.entries.keys.sorted() == ["kept"])
    }
}

@Suite("TapPlanner")
struct TapPlannerTests {
    private func plan(
        enabled: Bool = true,
        apps: [ActiveAudioApp],
        outputs: Set<String> = ["speakers", "headphones"],
        defaultOutput: String? = "speakers",
        backoff: TapBackoff = TapBackoff(),
        now: TimeInterval = 0
    ) -> [String: TapRequest] {
        TapPlanner.desired(enabled: enabled, apps: apps, outputUIDs: outputs, defaultOutputUID: defaultOutput, backoff: backoff, now: now)
    }

    @Test func mixerOffWantsNoTaps() {
        #expect(plan(enabled: false, apps: [app("a", profile: louder)]).isEmpty)
    }

    @Test func appsAtDefaultSettingsAreNotTapped() {
        #expect(plan(apps: [app("a", profile: AudioAppProfile())]).isEmpty)
    }

    @Test func tapFollowsTheChosenOutputOrTheDefault() {
        var custom = louder
        custom.outputDeviceUID = "headphones"
        var gone = louder
        gone.outputDeviceUID = "unplugged"
        let wanted = plan(apps: [app("a", object: 1, profile: custom), app("b", object: 2, profile: gone)])
        #expect(wanted["a"]?.identity == TapIdentity(processObjectID: 1, outputUID: "headphones"))
        #expect(wanted["b"]?.identity == TapIdentity(processObjectID: 2, outputUID: "speakers"))
    }

    @Test func noOutputMeansNoTap() {
        #expect(plan(apps: [app("a", profile: louder)], outputs: [], defaultOutput: nil).isEmpty)
        #expect(plan(apps: [app("a", profile: louder)], outputs: [], defaultOutput: "").isEmpty)
    }

    @Test func backedOffAppIsLeftOutUntilItsRetryTime() {
        var backoff = TapBackoff()
        backoff.recordFailure("a", identity: TapIdentity(processObjectID: 1, outputUID: "speakers"), now: 0)
        #expect(plan(apps: [app("a", object: 1, profile: louder)], backoff: backoff, now: 1).isEmpty)
        #expect(plan(apps: [app("a", object: 1, profile: louder)], backoff: backoff, now: 3)["a"] != nil)
    }
}

@Suite("TapDiff")
struct TapDiffTests {
    @Test func stopsChangedAndRemovedTapsAndStartsNewAndChangedOnes() {
        let current = [
            "same": TapIdentity(processObjectID: 1, outputUID: "out"),
            "moved": TapIdentity(processObjectID: 2, outputUID: "out"),
            "gone": TapIdentity(processObjectID: 3, outputUID: "out")
        ]
        let desired = [
            "same": TapIdentity(processObjectID: 1, outputUID: "out"),
            "moved": TapIdentity(processObjectID: 2, outputUID: "headphones"),
            "new": TapIdentity(processObjectID: 4, outputUID: "out")
        ]
        let diff = TapDiff.compute(current: current, desired: desired)
        #expect(diff.stop == ["gone", "moved"])
        #expect(diff.start == ["moved", "new"])
    }
}

@Suite("TapFailureKind (A3)")
struct TapFailureKindTests {
    @Test func onlyThePermissionStatusMeansCaptureIsBlocked() {
        #expect(TapFailureKind.classify(kAudioDevicePermissionsError) == .permissionDenied)
        #expect(TapFailureKind.classify(OSStatus(EPERM)) == .permissionDenied)
        #expect(TapFailureKind.classify(kAudioHardwareBadObjectError) == .processGone)
        #expect(TapFailureKind.classify(kAudioHardwareBadDeviceError) == .deviceUnavailable)
        #expect(TapFailureKind.classify(kAudioHardwareNotRunningError) == .deviceUnavailable)
        #expect(TapFailureKind.classify(kAudioHardwareUnspecifiedError) == .other(kAudioHardwareUnspecifiedError))
        #expect(TapFailureKind.classify(kAudioHardwareIllegalOperationError) == .other(kAudioHardwareIllegalOperationError))
    }

    @Test func tapErrorsAreClassifiedByTheirStatus() {
        #expect(TapFailureKind.classify(ProcessTapError.tapCreationFailed(kAudioDevicePermissionsError)) == .permissionDenied)
        #expect(TapFailureKind.classify(ProcessTapError.aggregateCreationFailed(kAudioHardwareBadDeviceError)) == .deviceUnavailable)
        #expect(TapFailureKind.classify(ProcessTapError.tapUIDUnavailable) == .other(nil))
    }

    @Test func messagesDoNotBlamePermissionForOtherFailures() {
        for kind: TapFailureKind in [.processGone, .deviceUnavailable, .notRunning, .silent, .other(1), .other(nil)] {
            #expect(!kind.message.contains("Recording"))
        }
        #expect(TapFailureKind.permissionDenied.message.contains("System Audio Recording"))
    }
}

@Suite("TapCheck (A3)")
struct TapCheckTests {
    private func check(
        callbacks: UInt64 = 100,
        nonSilent: UInt64 = 0,
        playing: Bool = true,
        muted: Bool = false,
        worked: Bool = false,
        last: Bool = false
    ) -> TapCheckVerdict {
        TapCheck.evaluate(
            callbacks: callbacks,
            nonSilentCallbacks: nonSilent,
            appIsPlaying: playing,
            appIsMuted: muted,
            captureHasWorked: worked,
            isLastCheck: last
        )
    }

    @Test func soundMeansCaptureWorks() {
        #expect(check(nonSilent: 1) == .working)
        #expect(check(nonSilent: 1, playing: false, last: true) == .working)
    }

    @Test func silenceOfAnIdleOrMutedAppIsNotAFailure() {
        #expect(check(playing: false, last: true) == .idle)
        #expect(check(muted: true, last: true) == .idle)
    }

    @Test func silenceAfterCaptureWorkedIsJustSilence() {
        #expect(check(worked: true, last: true) == .idle)
    }

    @Test func silenceWhilePlayingIsCheckedTwiceBeforeItCounts() {
        #expect(check(last: false) == .checkAgain)
        #expect(check(last: true) == .failed(.silent))
    }

    @Test func tooFewCallbacksCannotJudgeSilence() {
        #expect(check(callbacks: TapCheck.minimumCallbacks, last: false) == .checkAgain)
        #expect(check(callbacks: TapCheck.minimumCallbacks, last: true) == .idle)
    }

    @Test func noCallbacksAtAllMeansTheDeviceDidNotRun() {
        #expect(check(callbacks: 0, last: false) == .checkAgain)
        #expect(check(callbacks: 0, playing: false, last: true) == .failed(.notRunning))
    }
}

@Suite("AudioControlConfig (A8)")
struct AudioControlConfigTests {
    @Test func sanitizeClampsNumbersAndDropsDefaultProfiles() {
        var config = AudioControlConfig()
        config.appProfiles = [
            "loud": AudioAppProfile(volume: 9, bassDB: -40, midDB: .nan, trebleDB: .infinity),
            "plain": AudioAppProfile(),
            "": AudioAppProfile(volume: 0.5),
            "emptyOutput": AudioAppProfile(outputDeviceUID: "")
        ]
        let clean = config.sanitized()
        #expect(clean.appProfiles.keys.sorted() == ["loud"])
        let loud = clean.appProfiles["loud"]
        #expect(loud?.volume == 2)
        #expect(loud?.bassDB == -12)
        #expect(loud?.midDB == 0)
        #expect(loud?.trebleDB == 12)
    }

    @Test func settingADefaultProfileRemovesIt() {
        var config = AudioControlConfig()
        config.setProfile(AudioAppProfile(volume: 0.4), for: "app")
        #expect(config.appProfiles["app"]?.volume == 0.4)
        config.setProfile(AudioAppProfile(), for: "app")
        #expect(config.appProfiles.isEmpty)
        #expect(config.profile(for: "app") == AudioAppProfile())
    }

    @Test func aMalformedFieldDoesNotLoseTheOtherProfiles() {
        let stored: [String: JSONValue] = [
            "perAppMixerEnabled": .bool(true),
            "appProfiles": .object([
                "a": .object(["volume": .string("loud"), "bassDB": .number(3)]),
                "b": .object(["volume": .number(0.5)])
            ])
        ]
        let config = LenientConfigDecoder.decode(AudioControlConfig.self, from: stored, default: AudioControlConfig()).sanitized()
        #expect(config.perAppMixerEnabled)
        #expect(config.appProfiles["a"]?.volume == 1)
        #expect(config.appProfiles["a"]?.bassDB == 3)
        #expect(config.appProfiles["b"]?.volume == 0.5)
    }

    @Test func storedKeysAreUnchanged() throws {
        var config = AudioControlConfig()
        config.appProfiles = ["app": AudioAppProfile(volume: 0.5, outputDeviceUID: "out")]
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any]
        #expect(object.map { Set($0.keys) } == [
            "bluetoothMicLockEnabled", "preferredInputDeviceUID", "showMicMenuBarIcon", "perAppMixerEnabled", "appProfiles"
        ])
        let profile = (object?["appProfiles"] as? [String: Any])?["app"] as? [String: Any]
        #expect(profile.map { Set($0.keys) } == ["volume", "isMuted", "bassDB", "midDB", "trebleDB", "outputDeviceUID"])
    }
}

@Suite("LatestValue")
struct LatestValueTests {
    @Test func aCoalescedJobTakesTheNewestValueOnce() {
        let box = LatestValue<Int>()
        box.set(1)
        box.set(2)
        #expect(box.take() == 2)
        #expect(box.take() == nil)
    }
}
