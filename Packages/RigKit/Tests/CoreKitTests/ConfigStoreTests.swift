import Foundation
import Testing
@testable import CoreKit

private struct SampleConfig: ModuleConfig {
    var interval: Double = 2
    var count: Int = 3
    var name: String = "a"
    var enabled: Bool = true

    func sanitized() -> SampleConfig {
        var copy = self
        copy.interval = interval.clamped(to: 0.5...60, nanDefault: 2)
        copy.count = count.clamped(to: 1...10)
        return copy
    }
}

@Suite("Module config")
struct ModuleConfigTests {
    @Test func intValueIsNilForNumbersThatAreNotWholeInts() {
        #expect(JSONValue.number(3).intValue == 3)
        #expect(JSONValue.number(3.5).intValue == nil)
        #expect(JSONValue.number(1e30).intValue == nil)
        #expect(JSONValue.number(.nan).intValue == nil)
        #expect(JSONValue.number(.infinity).intValue == nil)
    }

    @Test func nonFiniteValuesAreNotEncodable() {
        #expect(JSONValue.number(1).isEncodable)
        #expect(!JSONValue.number(.nan).isEncodable)
        #expect(!JSONValue.array([.number(1), .number(.infinity)]).isEncodable)
        #expect(!JSONValue.object(["a": .number(-.infinity)]).isEncodable)
    }

    @Test func aMalformedFieldFallsBackAloneToItsDefault() {
        let stored: [String: JSONValue] = [
            "interval": .string("fast"),
            "count": .number(7),
            "name": .number(5),
            "enabled": .bool(false),
        ]
        let decoded = LenientConfigDecoder.decode(SampleConfig.self, from: stored, default: SampleConfig())
        #expect(decoded == SampleConfig(interval: 2, count: 7, name: "a", enabled: false))
    }

    @Test func missingKeysTakeDefaults() {
        let decoded = LenientConfigDecoder.decode(SampleConfig.self, from: ["count": .number(4)], default: SampleConfig())
        #expect(decoded == SampleConfig(interval: 2, count: 4, name: "a", enabled: true))
    }

    @Test func aFractionalIntFallsBackInsteadOfTrapping() {
        let decoded = LenientConfigDecoder.decode(SampleConfig.self, from: ["count": .number(1e30)], default: SampleConfig())
        #expect(decoded.count == 3)
    }

    @Test @MainActor func sanitizedClampsOnLoadAndSave() async {
        let store = ConfigStore(configFileURL: ConfigStoreTests.tempURL())
        await store.load()
        store.setModuleValue(moduleID: "sample", key: "interval", value: .number(1e9))
        store.setModuleValue(moduleID: "sample", key: "count", value: .number(-4))
        let loaded = store.moduleConfig(SampleConfig.self, moduleID: "sample")
        #expect(loaded.interval == 60)
        #expect(loaded.count == 1)

        store.setModuleConfig(SampleConfig(interval: 0, count: 99), moduleID: "sample")
        #expect(store.moduleValue(moduleID: "sample", key: "interval") == .number(0.5))
        #expect(store.moduleValue(moduleID: "sample", key: "count") == .number(10))
    }

    @Test @MainActor func nonFiniteNumbersAreRefused() async {
        let store = ConfigStore(configFileURL: ConfigStoreTests.tempURL())
        await store.load()
        store.setModuleValue(moduleID: "sample", key: "interval", value: .number(.nan))
        #expect(store.moduleValue(moduleID: "sample", key: "interval") == nil)
    }
}

@Suite("Config store files")
@MainActor
struct ConfigStoreTests {
    nonisolated static func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("rig-config-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("config.json")
    }

    func contents(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    @Test func aCorruptFileIsKeptAndNeverOverwritten() async throws {
        let url = Self.tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let broken = "{\"enabledModules\": [\"clipboard\", "
        try broken.write(to: url, atomically: true, encoding: .utf8)

        let store = ConfigStore(configFileURL: url, debounce: .milliseconds(1))
        await store.load()
        guard case .corrupt(let backup?, _) = store.loadIssue else {
            Issue.record("expected a corrupt load issue, got \(String(describing: store.loadIssue))")
            return
        }
        #expect(backup.lastPathComponent.hasPrefix("config.corrupt-"))
        #expect(backup.pathExtension == "json")
        #expect(contents(backup) == broken)
        #expect(store.config.enabledModules.isEmpty)

        store.setModuleEnabled("clipboard", enabled: true)
        await store.flush()
        #expect(contents(url) == broken)

        store.startFresh()
        await store.flush()
        #expect(store.loadIssue == nil)
        #expect(contents(url)?.contains("clipboard") == true)
    }

    /// An edit written into the same file (`echo > config.json`, editors that save in
    /// place) changes nothing in the folder, so the file itself is watched too.
    @Test func aCorruptingEditInPlaceIsNoticed() async throws {
        let url = Self.tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"enabledModules": ["display"]}"#.write(to: url, atomically: true, encoding: .utf8)
        let store = ConfigStore(configFileURL: url, debounce: .milliseconds(1))
        await store.load()
        #expect(store.loadIssue == nil)
        // The watchers arm on their queue after load returns; edit only once they have.
        try await Task.sleep(for: .milliseconds(300))

        let broken = #"{"enabledModules": ["#
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(broken.utf8))
        try handle.close()

        #expect(await eventually { store.loadIssue != nil })
        guard case .corrupt(let backup?, _) = store.loadIssue else {
            Issue.record("expected a corrupt load issue, got \(String(describing: store.loadIssue))")
            return
        }
        #expect(contents(backup) == broken)
        #expect(contents(url) == broken)
        // The copy lands in the watched folder; it must not lead to more copies.
        try await Task.sleep(for: .milliseconds(1500))
        let copies = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            .filter { $0.hasPrefix("config.corrupt-") }
        #expect(copies.count == 1)
    }

    @Test func aFileLeftBrokenKeepsOneCopyAcrossLaunches() async throws {
        let url = Self.tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"enabledModules": ["#.write(to: url, atomically: true, encoding: .utf8)
        let io = ConfigFileIO()
        let first = await io.preserveCorrupt(url, now: Date(timeIntervalSince1970: 1_000_000))
        let second = await io.preserveCorrupt(url, now: Date(timeIntervalSince1970: 2_000_000))
        #expect(first != nil)
        #expect(second == first)
        let copies = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            .filter { $0.hasPrefix("config.corrupt-") }
        #expect(copies.count == 1)
    }

    @Test func malformedFieldsDoNotMakeTheFileCorrupt() async throws {
        let url = Self.tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"enabledModules": 7, "launchAtLogin": true, "modules": {"clipboard": {"maxItems": 50}}}"#
            .write(to: url, atomically: true, encoding: .utf8)
        let store = ConfigStore(configFileURL: url)
        await store.load()
        #expect(store.loadIssue == nil)
        #expect(store.config.enabledModules.isEmpty)
        #expect(store.config.launchAtLogin)
        #expect(store.moduleValue(moduleID: "clipboard", key: "maxItems") == .number(50))
    }

    @Test func writesWaitForTheLoad() async throws {
        let url = Self.tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"enabledModules": ["display"]}"#.write(to: url, atomically: true, encoding: .utf8)
        let store = ConfigStore(configFileURL: url, debounce: .milliseconds(1))
        store.setLaunchAtLogin(true)
        await store.flush()
        #expect(contents(url) == #"{"enabledModules": ["display"]}"#)
        await store.load()
        #expect(store.config.enabledModules == ["display"])
    }

    @Test func savesAreDebouncedAndAtomic() async throws {
        let url = Self.tempURL()
        let store = ConfigStore(configFileURL: url, debounce: .milliseconds(50))
        await store.load()
        store.setModuleEnabled("a", enabled: true)
        store.setModuleEnabled("b", enabled: true)
        #expect(contents(url) == nil)
        // Poll rather than sleep a fixed time: under load the write can land later.
        #expect(await eventually { contents(url) != nil })
        let written = try #require(contents(url))
        #expect(written.contains("\"a\"") && written.contains("\"b\""))
    }

    @Test func flushWritesWhatIsPending() async throws {
        let url = Self.tempURL()
        let store = ConfigStore(configFileURL: url, debounce: .seconds(60))
        await store.load()
        store.setModuleEnabled("keepAwake", enabled: true)
        await store.flush()
        #expect(contents(url)?.contains("keepAwake") == true)
    }

    @Test func aMissingFileStartsWithDefaults() async {
        let store = ConfigStore(configFileURL: Self.tempURL())
        await store.load()
        #expect(store.loadIssue == nil)
        #expect(store.config == RigConfig())
    }
}
