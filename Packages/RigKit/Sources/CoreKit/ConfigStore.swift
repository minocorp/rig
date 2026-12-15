import Foundation
import Observation

@MainActor
@Observable
public final class ConfigStore {
    private static let customFolderKey = "rig.customConfigFolderPath"

    public private(set) var config: RigConfig
    public private(set) var configFileURL: URL
    public private(set) var lastError: String?

    public var onConfigChanged: ((String?) -> Void)?

    private var registeredDefaultHotkeys: [String: HotkeySpec] = [:]
    private var saveWorkItem: DispatchWorkItem?
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var watchedDirectoryFD: Int32 = -1
    private var lastWriteDate: Date = .distantPast

    public init() {
        let url = Self.resolveConfigURL()
        self.configFileURL = url
        self.config = Self.loadFromDisk(url: url) ?? RigConfig()
        startExternalWatcherIfCustom()
    }

    public nonisolated static func defaultConfigDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Rig", isDirectory: true)
    }

    public static func resolveConfigURL() -> URL {
        if let customPath = UserDefaults.standard.string(forKey: customFolderKey), !customPath.isEmpty {
            let dir = URL(fileURLWithPath: (customPath as NSString).expandingTildeInPath, isDirectory: true)
            return dir.appendingPathComponent("config.json")
        }
        return defaultConfigDirectory().appendingPathComponent("config.json")
    }

    public var isUsingCustomLocation: Bool {
        if let customPath = UserDefaults.standard.string(forKey: Self.customFolderKey) {
            return !customPath.isEmpty
        }
        return false
    }

    public func registerDefaultHotkeys(_ defaults: [String: HotkeySpec]) {
        for (actionID, spec) in defaults {
            registeredDefaultHotkeys[actionID] = spec
            if config.hotkeys[actionID] == nil {
                config.hotkeys[actionID] = .assigned(spec)
            }
        }
    }

    public func setConfigFolder(_ folderURL: URL?) {
        if let folderURL {
            UserDefaults.standard.set(folderURL.path, forKey: Self.customFolderKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.customFolderKey)
        }
        let nextURL = Self.resolveConfigURL()
        self.configFileURL = nextURL
        stopExternalWatcher()
        if let existing = Self.loadFromDisk(url: nextURL) {
            self.config = existing
            applyRegisteredDefaults()
            onConfigChanged?(nil)
        } else {
            flushNow()
        }
        startExternalWatcherIfCustom()
    }

    public func isModuleEnabled(_ id: String) -> Bool {
        config.enabledModules.contains(id)
    }

    public func setModuleEnabled(_ id: String, enabled: Bool) {
        if enabled {
            if !config.enabledModules.contains(id) {
                config.enabledModules.append(id)
            }
        } else {
            config.enabledModules.removeAll { $0 == id }
        }
        scheduleSave(changedModuleID: id)
    }

    public func isPinnedInControlCenter(_ id: String) -> Bool {
        config.pinnedControlCenterModules.contains(id)
    }

    public func setPinnedInControlCenter(_ id: String, pinned: Bool) {
        if pinned {
            if !config.pinnedControlCenterModules.contains(id) {
                config.pinnedControlCenterModules.append(id)
            }
        } else {
            config.pinnedControlCenterModules.removeAll { $0 == id }
        }
        scheduleSave(changedModuleID: nil)
    }

    public func movePinnedControlCenterModule(from source: IndexSet, to destination: Int) {
        var list = config.pinnedControlCenterModules
        list.move(fromOffsets: source, toOffset: destination)
        config.pinnedControlCenterModules = list
        scheduleSave(changedModuleID: nil)
    }

    public func moduleValue(moduleID: String, key: String) -> JSONValue? {
        config.modules[moduleID]?[key]
    }

    public func setModuleValue(moduleID: String, key: String, value: JSONValue) {
        var dict = config.modules[moduleID] ?? [:]
        dict[key] = value
        config.modules[moduleID] = dict
        scheduleSave(changedModuleID: moduleID)
    }

    public func decodeModuleConfig<T: Codable>(_ type: T.Type, moduleID: String, default defaultValue: T) -> T {
        guard let dict = config.modules[moduleID],
              let data = try? JSONEncoder().encode(dict),
              let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            return defaultValue
        }
        return decoded
    }

    public func encodeModuleConfig<T: Codable>(_ value: T, moduleID: String) {
        guard let data = try? JSONEncoder().encode(value),
              let dict = try? JSONDecoder().decode([String: JSONValue].self, from: data) else {
            return
        }
        config.modules[moduleID] = dict
        scheduleSave(changedModuleID: moduleID)
    }

    public func hotkey(for actionID: String) -> HotkeySpec? {
        if let binding = config.hotkeys[actionID] {
            return binding.spec
        }
        return registeredDefaultHotkeys[actionID]
    }

    public func setHotkey(_ spec: HotkeySpec?, for actionID: String) {
        config.hotkeys[actionID] = spec.map { .assigned($0) } ?? .cleared
        scheduleSave(changedModuleID: nil)
    }

    public func resetHotkeyToDefault(for actionID: String) {
        if let def = registeredDefaultHotkeys[actionID] {
            config.hotkeys[actionID] = .assigned(def)
        } else {
            config.hotkeys[actionID] = .cleared
        }
        scheduleSave(changedModuleID: nil)
    }

    public func setOnboardingCompleted(_ completed: Bool) {
        config.hasCompletedOnboarding = completed
        scheduleSave(changedModuleID: nil)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        config.launchAtLogin = enabled
        scheduleSave(changedModuleID: nil)
    }

    public func prettyJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    public func scheduleSave(changedModuleID: String?) {
        onConfigChanged?(changedModuleID)
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.writeToDisk()
            }
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    public func flushNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        writeToDisk()
    }

    private func writeToDisk() {
        do {
            let dir = configFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            lastWriteDate = Date()
            try data.write(to: configFileURL, options: .atomic)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func exportConfig(to destinationURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: destinationURL, options: .atomic)
    }

    public func importConfig(from sourceURL: URL) throws {
        let data = try Data(contentsOf: sourceURL)
        var decoded = try JSONDecoder().decode(RigConfig.self, from: data)
        decoded = Self.migrateIfNeeded(decoded)
        decoded.hasCompletedOnboarding = true
        self.config = decoded
        applyRegisteredDefaults()
        flushNow()
        onConfigChanged?(nil)
    }

    private func applyRegisteredDefaults() {
        for (actionID, spec) in registeredDefaultHotkeys where config.hotkeys[actionID] == nil {
            config.hotkeys[actionID] = .assigned(spec)
        }
    }

    private func startExternalWatcherIfCustom() {
        guard isUsingCustomLocation else { return }
        let dirPath = configFileURL.deletingLastPathComponent().path
        try? FileManager.default.createDirectory(atPath: dirPath, withIntermediateDirectories: true)
        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedDirectoryFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if Date().timeIntervalSince(self.lastWriteDate) < 0.8 { return }
                if let reloaded = Self.loadFromDisk(url: self.configFileURL), reloaded != self.config {
                    self.config = reloaded
                    self.applyRegisteredDefaults()
                    self.onConfigChanged?(nil)
                }
            }
        }
        source.setCancelHandler { [fd] in
            close(fd)
        }
        directoryWatcher = source
        source.resume()
    }

    private func stopExternalWatcher() {
        directoryWatcher?.cancel()
        directoryWatcher = nil
        watchedDirectoryFD = -1
    }

    private static func loadFromDisk(url: URL) -> RigConfig? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(RigConfig.self, from: data) else {
            return nil
        }
        return migrateIfNeeded(decoded)
    }

    nonisolated static func migrateIfNeeded(_ input: RigConfig) -> RigConfig {
        var cfg = input
        if cfg.schemaVersion < 2 {
            if let idx = cfg.enabledModules.firstIndex(of: "quickToggles") {
                cfg.enabledModules[idx] = RigModuleID.macosTweaks
            }
            if let legacyToggles = cfg.modules.removeValue(forKey: "quickToggles") {
                cfg.modules[RigModuleID.macosTweaks] = legacyToggles
            }
        }
        if cfg.schemaVersion < 3 {
            // 2.2.0 turned these off for new installs because macOS has its own versions:
            // drag-to-tile, and ⌥⌘C "Copy as Pathname" (⇧⌘C opens the Computer window).
            // Keep the old defaults for everyone who installed Rig before that.
            pinIfMissing(&cfg, moduleID: RigModuleID.windowManager, key: "snapOnDrag", value: .bool(true))
            pinIfMissing(&cfg, moduleID: RigModuleID.macosTweaks, key: "finderCopyPathEnabled", value: .bool(true))
        }
        cfg.schemaVersion = max(cfg.schemaVersion, RigConfig.currentSchemaVersion)
        return cfg
    }

    private nonisolated static func pinIfMissing(_ cfg: inout RigConfig, moduleID: String, key: String, value: JSONValue) {
        var dict = cfg.modules[moduleID] ?? [:]
        guard dict[key] == nil else { return }
        dict[key] = value
        cfg.modules[moduleID] = dict
    }
}
