import Carbon.HIToolbox
import Foundation
import Observation

/// Why the config file could not be used. While one is set, Rig runs on defaults, shows a
/// banner and does not write the file, so nothing the user wrote is overwritten (K9).
public enum ConfigLoadIssue: Equatable, Sendable {
    /// The file is not a JSON object. A copy was kept at `backup`.
    case corrupt(backup: URL?, detail: String)
    /// The file exists but could not be read (permissions, a sync folder that is offline).
    case unreadable(detail: String)

    public var message: String {
        switch self {
        case .corrupt(let backup, _):
            if let backup {
                return String(localized: "config.json could not be read, so Rig started with default settings. A copy was saved as \(backup.lastPathComponent).")
            }
            return String(localized: "config.json could not be read, so Rig started with default settings.")
        case .unreadable(let detail):
            return String(localized: "config.json could not be opened (\(detail)). Rig is using default settings and will not change the file.")
        }
    }
}

/// File IO for config.json, off the main actor (K12).
actor ConfigFileIO {
    enum ReadResult: Sendable {
        case missing
        case data(Data)
        case failed(String)
    }

    func read(_ url: URL) -> ReadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        do {
            return .data(try Data(contentsOf: url))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Copies the unusable file next to it as `config.corrupt-<time>.json`. A copy with the
    /// same bytes from an earlier launch is reused, so a file left broken does not gain a
    /// new copy on every launch.
    func preserveCorrupt(_ url: URL, now: Date = Date()) -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "config.corrupt-\(formatter.string(from: now)).json"
        let folder = url.deletingLastPathComponent()
        let backup = folder.appendingPathComponent(name)
        do {
            if FileManager.default.fileExists(atPath: backup.path) {
                return backup
            }
            if let existing = existingCopy(of: url, in: folder) {
                return existing
            }
            try FileManager.default.copyItem(at: url, to: backup)
            return backup
        } catch {
            RigLog.config.error("could not keep a copy of the corrupt config: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func existingCopy(of url: URL, in folder: URL) -> URL? {
        guard let data = try? Data(contentsOf: url),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        for name in names.sorted().reversed() where name.hasPrefix("config.corrupt-") && name.hasSuffix(".json") {
            let candidate = folder.appendingPathComponent(name)
            if (try? Data(contentsOf: candidate)) == data {
                return candidate
            }
        }
        return nil
    }
}

/// config.json (§7). Reads and writes happen on `ConfigFileIO`; writes are atomic and
/// debounced by 150 ms; `flush()` writes what is pending. `load()` must finish before
/// modules start: until then, and while `loadIssue` is set, nothing is written.
@MainActor
@Observable
public final class ConfigStore {
    private static let customFolderKey = "rig.customConfigFolderPath"

    public private(set) var config: RigConfig
    public private(set) var configFileURL: URL
    public private(set) var lastError: String?
    /// Set when config.json was corrupt or unreadable; the app shows a banner.
    public private(set) var loadIssue: ConfigLoadIssue?
    public private(set) var isLoaded = false

    /// Called with the module whose settings changed, or nil for a change that may affect
    /// any module (a reload, an import), which needs a full reconcile.
    @ObservationIgnored public var onConfigChanged: ((String?) -> Void)?

    @ObservationIgnored private var registeredDefaultHotkeys: [String: HotkeySpec] = [:]
    @ObservationIgnored private let io = ConfigFileIO()
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var writeChain: Task<Void, Never>?
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var writesInFlight = 0
    @ObservationIgnored private var lastWrittenData: Data?
    @ObservationIgnored private var lastCorruptData: Data?
    @ObservationIgnored private var watchers: [FileWatcher] = []
    @ObservationIgnored private let watchQueue = DispatchQueue(label: RigQueueLabel.core("config-watch"), qos: .utility)
    @ObservationIgnored private let debounce: Duration

    public init(configFileURL: URL? = nil, debounce: Duration = .milliseconds(150)) {
        self.configFileURL = configFileURL ?? Self.resolveConfigURL()
        self.config = RigConfig()
        self.debounce = debounce
    }

    public nonisolated static func defaultConfigDirectory() -> URL {
        RigPaths.defaultApplicationSupport()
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

    // MARK: Loading

    /// Reads config.json. Call once at launch, before modules start.
    public func load() async {
        await reload(notify: false)
        isLoaded = true
        startWatching()
    }

    /// Reads the file again; for the banner's Try Again and for external edits.
    public func reloadFromDisk() async {
        await reload(notify: true)
    }

    private func externalChange() async {
        // Rig's own pending or in-flight write wins (last writer wins); the write's own
        // event brings us back here once it lands.
        guard !dirty, writesInFlight == 0 else { return }
        await reload(notify: true)
    }

    /// Leaves the broken file behind (its copy stays) and writes the current settings.
    public func startFresh() {
        loadIssue = nil
        dirty = true
        flushNow()
    }

    private func reload(notify: Bool) async {
        let url = configFileURL
        switch await io.read(url) {
        case .missing:
            loadIssue = nil
            if !isLoaded {
                applyRegisteredDefaults()
            }
        case .failed(let detail):
            RigLog.config.error("config unreadable: \(detail, privacy: .public)")
            loadIssue = .unreadable(detail: detail)
        case .data(let data):
            if data == lastWrittenData, loadIssue == nil, isLoaded {
                return
            }
            switch Self.decode(data) {
            case .success(let decoded):
                lastWrittenData = data
                loadIssue = nil
                guard decoded != config || !isLoaded else { return }
                config = decoded
                applyRegisteredDefaults()
                if notify {
                    onConfigChanged?(nil)
                }
            case .failure(let error):
                // Keeping the copy changes the folder, which brings us back here; the same
                // bytes are already kept.
                if case .corrupt = loadIssue, data == lastCorruptData { return }
                lastCorruptData = data
                let backup = await io.preserveCorrupt(url)
                RigLog.config.error("config corrupt, started with defaults: \(String(describing: error), privacy: .public)")
                loadIssue = .corrupt(backup: backup, detail: String(describing: error))
            }
        }
    }

    /// Decodes config.json. Fails only when the top level is not a JSON object; fields are
    /// absorbed one by one (see `RigConfig.init(from:)`).
    nonisolated static func decode(_ data: Data) -> Result<RigConfig, Error> {
        Result {
            let decoded = try JSONDecoder().decode(RigConfig.self, from: data)
            return migrateIfNeeded(decoded)
        }
    }

    private func startWatching() {
        watchers.forEach { $0.cancel() }
        let dir = configFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The folder sees config.json created, deleted or replaced atomically; the file
        // itself sees edits written in place, which leave the folder unchanged.
        watchers = [dir, configFileURL].map { url in
            FileWatcher(url: url, queue: watchQueue) { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.externalChange()
                }
            }
        }
        watchers.forEach { $0.start() }
    }

    public func registerDefaultHotkeys(_ defaults: [String: HotkeySpec]) {
        for (actionID, spec) in defaults {
            registeredDefaultHotkeys[actionID] = spec
            if config.hotkeys[actionID] == nil {
                config.hotkeys[actionID] = .assigned(spec)
            }
        }
    }

    public func setConfigFolder(_ folderURL: URL?) async {
        await flush()
        if let folderURL {
            UserDefaults.standard.set(folderURL.path, forKey: Self.customFolderKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.customFolderKey)
        }
        configFileURL = Self.resolveConfigURL()
        lastWrittenData = nil
        switch await io.read(configFileURL) {
        case .missing:
            // Take the current settings to the new folder.
            loadIssue = nil
            dirty = true
            flushNow()
        default:
            await reload(notify: true)
        }
        startWatching()
    }

    // MARK: Values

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
        guard value.isEncodable else {
            RigLog.config.error("refused a non-finite value for \(moduleID, privacy: .public).\(key, privacy: .public)")
            return
        }
        var dict = config.modules[moduleID] ?? [:]
        dict[key] = value
        config.modules[moduleID] = dict
        scheduleSave(changedModuleID: moduleID)
    }

    /// Typed module settings: lenient decode, then `sanitized()`.
    public func moduleConfig<C: ModuleConfig>(_ type: C.Type, moduleID: String) -> C {
        LenientConfigDecoder.decode(C.self, from: config.modules[moduleID] ?? [:], default: C()).sanitized()
    }

    public func setModuleConfig<C: ModuleConfig>(_ value: C, moduleID: String) {
        encodeModuleConfig(value.sanitized(), moduleID: moduleID)
    }

    /// Decodes a module's settings, keeping every stored key that still decodes (§7).
    public func decodeModuleConfig<T: Codable>(_ type: T.Type, moduleID: String, default defaultValue: T) -> T {
        LenientConfigDecoder.decode(T.self, from: config.modules[moduleID] ?? [:], default: defaultValue)
    }

    public func encodeModuleConfig<T: Codable>(_ value: T, moduleID: String) {
        guard let dict = try? LenientConfigDecoder.dictionary(from: value) else {
            RigLog.config.error("could not encode settings for \(moduleID, privacy: .public)")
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
        guard let data = try? Self.encode(config),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    // MARK: Saving

    public func scheduleSave(changedModuleID: String?) {
        onConfigChanged?(changedModuleID)
        dirty = true
        saveTask?.cancel()
        let debounce = debounce
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            self?.writePending()
        }
    }

    /// Starts writing pending changes now, without waiting for the debounce.
    public func flushNow() {
        saveTask?.cancel()
        saveTask = nil
        writePending()
    }

    /// Writes pending changes and waits for every write to finish. Call before quitting.
    public func flush() async {
        flushNow()
        await writeChain?.value
    }

    private var writesAllowed: Bool { isLoaded && loadIssue == nil }

    private func writePending() {
        guard dirty else { return }
        guard writesAllowed else {
            // Kept dirty: written once the load finishes or the issue is resolved.
            return
        }
        dirty = false
        let data: Data
        do {
            data = try Self.encode(config)
        } catch {
            lastError = error.localizedDescription
            RigLog.config.error("could not encode config: \(error.localizedDescription, privacy: .public)")
            return
        }
        if data == lastWrittenData { return }
        lastWrittenData = data
        let url = configFileURL
        let previous = writeChain
        let io = io
        writesInFlight += 1
        writeChain = Task { @MainActor [weak self] in
            await previous?.value
            do {
                try await io.write(data, to: url)
                self?.lastError = nil
            } catch {
                RigLog.config.error("could not write config: \(error.localizedDescription, privacy: .public)")
                self?.lastError = error.localizedDescription
                self?.lastWrittenData = nil
            }
            self?.writesInFlight -= 1
        }
    }

    private nonisolated static func encode(_ config: RigConfig) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(config)
    }

    public func exportConfig(to destinationURL: URL) throws {
        let data = try Self.encode(config)
        try data.write(to: destinationURL, options: .atomic)
    }

    public func importConfig(from sourceURL: URL) throws {
        let data = try Data(contentsOf: sourceURL)
        var decoded = try Self.decode(data).get()
        decoded.hasCompletedOnboarding = true
        config = decoded
        applyRegisteredDefaults()
        loadIssue = nil
        dirty = true
        flushNow()
        onConfigChanged?(nil)
    }

    private func applyRegisteredDefaults() {
        for (actionID, spec) in registeredDefaultHotkeys where config.hotkeys[actionID] == nil {
            config.hotkeys[actionID] = .assigned(spec)
        }
    }

    // MARK: Migration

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
        if cfg.schemaVersion < 4 {
            keepOldSixthShortcuts(&cfg)
        }
        cfg.schemaVersion = max(cfg.schemaVersion, RigConfig.currentSchemaVersion)
        return cfg
    }

    /// The ⌃⌥⇧ defaults the six sixths had until 2.3.0.
    private nonisolated static let oldSixthDefaults = [
        "windowManager.topLeftSixth": kVK_ANSI_U,
        "windowManager.topCenterSixth": kVK_ANSI_I,
        "windowManager.topRightSixth": kVK_ANSI_O,
        "windowManager.bottomLeftSixth": kVK_ANSI_J,
        "windowManager.bottomCenterSixth": kVK_ANSI_K,
        "windowManager.bottomRightSixth": kVK_ANSI_L,
    ].mapValues { HotkeySpec(keyCode: UInt32($0), modifiers: ["control", "option", "shift"]) }

    /// The sixths have no default shortcut any more, because two of them collided with
    /// other Rig defaults and only one of the two worked. Existing users keep theirs,
    /// except where another module that is turned on uses the same keys.
    private nonisolated static func keepOldSixthShortcuts(_ cfg: inout RigConfig) {
        // Defaults reach the file only when it is next saved, so these may be missing.
        var hotkeys = cfg.hotkeys
        for (actionID, key) in [("keepAwake.toggle", kVK_ANSI_K), ("screenCapture.ocr", kVK_ANSI_O)] where hotkeys[actionID] == nil {
            hotkeys[actionID] = .assigned(HotkeySpec(keyCode: UInt32(key), modifiers: ["control", "option", "shift"]))
        }
        let enabled = Set(cfg.enabledModules)
        for (actionID, spec) in oldSixthDefaults {
            let binding = cfg.hotkeys[actionID] ?? .assigned(spec)
            guard binding == .assigned(spec) else { continue }
            let taken = hotkeys.contains { other, otherBinding in
                other != actionID
                    && otherBinding == .assigned(spec)
                    && enabled.contains(String(other.prefix { $0 != "." }))
            }
            cfg.hotkeys[actionID] = taken ? .cleared : binding
        }
    }

    private nonisolated static func pinIfMissing(_ cfg: inout RigConfig, moduleID: String, key: String, value: JSONValue) {
        var dict = cfg.modules[moduleID] ?? [:]
        guard dict[key] == nil else { return }
        dict[key] = value
        cfg.modules[moduleID] = dict
    }
}
