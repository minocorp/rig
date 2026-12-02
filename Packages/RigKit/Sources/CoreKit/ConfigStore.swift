import Foundation
import Observation

@MainActor
@Observable
public final class ConfigStore {
    private static let customFolderKey = "rig.customConfigFolderPath"

    public private(set) var config: RigConfig
    public private(set) var configFileURL: URL
    public private(set) var lastError: String?

    public var onConfigChanged: (() -> Void)?

    public init() {
        let url = Self.resolveConfigURL()
        self.configFileURL = url
        self.config = Self.loadFromDisk(url: url) ?? RigConfig()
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

    public func setConfigFolder(_ folderURL: URL?) {
        if let folderURL {
            UserDefaults.standard.set(folderURL.path, forKey: Self.customFolderKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.customFolderKey)
        }
        let nextURL = Self.resolveConfigURL()
        self.configFileURL = nextURL
        if let existing = Self.loadFromDisk(url: nextURL) {
            self.config = existing
            onConfigChanged?()
        } else {
            save()
        }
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
        save()
    }

    public func moduleValue(moduleID: String, key: String) -> JSONValue? {
        config.modules[moduleID]?[key]
    }

    public func setModuleValue(moduleID: String, key: String, value: JSONValue) {
        var dict = config.modules[moduleID] ?? [:]
        dict[key] = value
        config.modules[moduleID] = dict
        save()
    }

    public func hotkey(for actionID: String) -> HotkeySpec? {
        config.hotkeys[actionID]
    }

    public func setHotkey(_ spec: HotkeySpec?, for actionID: String) {
        config.hotkeys[actionID] = spec
        save()
    }

    public func setOnboardingCompleted(_ completed: Bool) {
        config.hasCompletedOnboarding = completed
        save()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        config.launchAtLogin = enabled
        save()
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

    public func save() {
        do {
            let dir = configFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try data.write(to: configFileURL, options: .atomic)
            lastError = nil
            onConfigChanged?()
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
        let decoded = try JSONDecoder().decode(RigConfig.self, from: data)
        var merged = decoded
        for (key, value) in RigConfig.defaultHotkeys where merged.hotkeys[key] == nil {
            merged.hotkeys[key] = value
        }
        merged.hasCompletedOnboarding = true
        self.config = merged
        save()
    }

    private static func loadFromDisk(url: URL) -> RigConfig? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode(RigConfig.self, from: data) else {
            return nil
        }
        for (key, value) in RigConfig.defaultHotkeys where decoded.hotkeys[key] == nil {
            decoded.hotkeys[key] = value
        }
        return decoded
    }
}
