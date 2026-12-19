import Foundation

/// A module's typed settings (§7). Decoding absorbs failures field by field (a missing or
/// malformed key becomes its default), then `sanitized()` clamps every number into range,
/// so values from a hand-edited or imported config never reach `Int(_:)` unchecked
/// (W6, A6, M13, K11).
public protocol ModuleConfig: Codable, Sendable, Equatable {
    init()
    func sanitized() -> Self
}

public extension ModuleConfig {
    func sanitized() -> Self { self }
}

public enum LenientConfigDecoder {
    /// Decodes `T` from a module's stored keys. If the whole dictionary does not decode,
    /// each stored key is tried on top of the defaults and kept only if it still decodes.
    public static func decode<T: Codable>(_ type: T.Type, from stored: [String: JSONValue], default defaultValue: T) -> T {
        if let full = try? decode(T.self, stored) {
            return full
        }
        guard var base = try? dictionary(from: defaultValue) else { return defaultValue }
        for key in stored.keys.sorted() {
            var trial = base
            trial[key] = stored[key]
            if (try? decode(T.self, trial)) != nil {
                base = trial
            }
        }
        return (try? decode(T.self, base)) ?? defaultValue
    }

    static func decode<T: Decodable>(_ type: T.Type, _ dictionary: [String: JSONValue]) throws -> T {
        let data = try JSONEncoder().encode(dictionary)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func dictionary<T: Encodable>(from value: T) throws -> [String: JSONValue] {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode([String: JSONValue].self, from: data)
    }
}

/// A module's view of the config store (`rt.config`).
@MainActor
public final class ModuleConfigStore {
    public let moduleID: String
    private let store: ConfigStore

    public init(moduleID: String, store: ConfigStore) {
        self.moduleID = moduleID
        self.store = store
    }

    public func load<C: ModuleConfig>(_ type: C.Type = C.self) -> C {
        store.moduleConfig(C.self, moduleID: moduleID)
    }

    public func save<C: ModuleConfig>(_ value: C) {
        store.setModuleConfig(value, moduleID: moduleID)
    }

    public func value(_ key: String) -> JSONValue? {
        store.moduleValue(moduleID: moduleID, key: key)
    }

    public func set(_ key: String, _ value: JSONValue) {
        store.setModuleValue(moduleID: moduleID, key: key, value: value)
    }
}
