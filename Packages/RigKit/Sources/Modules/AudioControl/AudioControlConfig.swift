import CoreKit
import Foundation

/// One app's per-app audio settings. Stored under `appProfiles` keyed by bundle ID (or
/// `pid:<n>` for processes without one).
public struct AudioAppProfile: Codable, Equatable, Sendable {
    public static let volumeRange: ClosedRange<Double> = 0...2
    public static let equalizerRange: ClosedRange<Double> = -12...12

    public var volume: Double
    public var isMuted: Bool
    public var bassDB: Double
    public var midDB: Double
    public var trebleDB: Double
    public var outputDeviceUID: String?

    public init(
        volume: Double = 1.0,
        isMuted: Bool = false,
        bassDB: Double = 0.0,
        midDB: Double = 0.0,
        trebleDB: Double = 0.0,
        outputDeviceUID: String? = nil
    ) {
        self.volume = volume
        self.isMuted = isMuted
        self.bassDB = bassDB
        self.midDB = midDB
        self.trebleDB = trebleDB
        self.outputDeviceUID = outputDeviceUID
    }

    private enum CodingKeys: String, CodingKey {
        case volume, isMuted, bassDB, midDB, trebleDB, outputDeviceUID
    }

    /// Field by field: a missing or malformed field becomes its default instead of failing
    /// the whole `appProfiles` dictionary (§7).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AudioAppProfile()
        volume = (try? container.decodeIfPresent(Double.self, forKey: .volume)) ?? defaults.volume
        isMuted = (try? container.decodeIfPresent(Bool.self, forKey: .isMuted)) ?? defaults.isMuted
        bassDB = (try? container.decodeIfPresent(Double.self, forKey: .bassDB)) ?? defaults.bassDB
        midDB = (try? container.decodeIfPresent(Double.self, forKey: .midDB)) ?? defaults.midDB
        trebleDB = (try? container.decodeIfPresent(Double.self, forKey: .trebleDB)) ?? defaults.trebleDB
        outputDeviceUID = (try? container.decodeIfPresent(String.self, forKey: .outputDeviceUID)) ?? nil
    }

    public var isDefault: Bool {
        abs(volume - 1.0) < 0.005
            && !isMuted
            && abs(bassDB) < 0.05
            && abs(midDB) < 0.05
            && abs(trebleDB) < 0.05
            && (outputDeviceUID == nil || outputDeviceUID?.isEmpty == true)
    }

    /// Every number in range; NaN becomes the default.
    public func sanitized() -> AudioAppProfile {
        AudioAppProfile(
            volume: volume.clamped(to: Self.volumeRange, nanDefault: 1),
            isMuted: isMuted,
            bassDB: bassDB.clamped(to: Self.equalizerRange, nanDefault: 0),
            midDB: midDB.clamped(to: Self.equalizerRange, nanDefault: 0),
            trebleDB: trebleDB.clamped(to: Self.equalizerRange, nanDefault: 0),
            outputDeviceUID: outputDeviceUID?.isEmpty == true ? nil : outputDeviceUID
        )
    }
}

/// AudioControl's settings. Keys are unchanged from 2.2.
struct AudioControlConfig: ModuleConfig {
    var bluetoothMicLockEnabled: Bool = false
    var preferredInputDeviceUID: String = ""
    var showMicMenuBarIcon: Bool = false
    var perAppMixerEnabled: Bool = false
    var appProfiles: [String: AudioAppProfile] = [:]

    init() {}

    /// Clamps every profile and drops profiles that are back at their defaults, which is
    /// the same as having none (A8: `appProfiles` was never pruned).
    func sanitized() -> AudioControlConfig {
        var copy = self
        var profiles: [String: AudioAppProfile] = [:]
        for (key, profile) in appProfiles where !key.isEmpty {
            let clean = profile.sanitized()
            if !clean.isDefault {
                profiles[key] = clean
            }
        }
        copy.appProfiles = profiles
        return copy
    }

    func profile(for key: String) -> AudioAppProfile {
        appProfiles[key] ?? AudioAppProfile()
    }

    mutating func setProfile(_ profile: AudioAppProfile, for key: String) {
        let clean = profile.sanitized()
        appProfiles[key] = clean.isDefault ? nil : clean
    }
}
