import CoreGraphics
import CoreKit
import Foundation
import PlatformCBridge

/// CoreGraphics and DisplayServices work that runs on the module's work queue through
/// `rt.blocking` (§3.2): brightness of Apple displays, display modes and mode switches.
enum DisplayProbe {
    struct Modes: Equatable, Sendable {
        var hiDPI: [DisplayModeOption] = []
        var standard: [DisplayModeOption] = []
    }

    struct Result: Sendable {
        /// Brightness of displays DisplayServices manages (Apple displays), 0...1.
        var appleBrightness: [CGDirectDisplayID: Double] = [:]
        var modes: [CGDirectDisplayID: Modes] = [:]
    }

    /// Probes every online display, so a coalesced call answers for the current set.
    static func run() -> Result {
        var result = Result()
        for displayID in onlineDisplayIDs() {
            var brightness: Float = 0
            if RigAppleDisplayGetBrightness(displayID, &brightness) {
                result.appleBrightness[displayID] = Double(brightness).clamped(to: 0...1, nanDefault: 1)
            }
            result.modes[displayID] = enumerateModes(for: displayID)
        }
        return result
    }

    static func setAppleBrightness(_ values: [CGDirectDisplayID: Float]) {
        for (displayID, value) in values {
            _ = RigAppleDisplaySetBrightness(displayID, value)
        }
    }

    /// Switches `displayID` to the mode `option` describes. Returns whether it took.
    static func switchMode(_ displayID: CGDirectDisplayID, to option: DisplayModeOption) -> Bool {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        guard let allModes = CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode] else {
            return false
        }
        guard let targetMode = allModes.first(where: {
            $0.ioDisplayModeID == option.ioDisplayModeID
                || ($0.width == option.width
                    && $0.height == option.height
                    && $0.pixelWidth == option.pixelWidth
                    && $0.pixelHeight == option.pixelHeight)
        }) else {
            return false
        }

        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let configRef else { return false }
        let status = CGConfigureDisplayWithDisplayMode(configRef, displayID, targetMode, nil)
        guard status == .success else {
            CGCancelDisplayConfiguration(configRef)
            return false
        }
        return CGCompleteDisplayConfiguration(configRef, .permanently) == .success
    }

    private static func onlineDisplayIDs() -> [CGDirectDisplayID] {
        var ids = Array(repeating: CGDirectDisplayID(0), count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return Array(ids.prefix(min(Int(count), ids.count)))
    }

    static func enumerateModes(for displayID: CGDirectDisplayID) -> Modes {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        guard let rawModes = CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode] else {
            return Modes()
        }
        let currentID = CGDisplayCopyDisplayMode(displayID)?.ioDisplayModeID

        struct ModeDedupKey: Hashable {
            let width: Int
            let height: Int
            let isHiDPI: Bool
        }

        var bestByKey: [ModeDedupKey: CGDisplayMode] = [:]
        for mode in rawModes {
            guard mode.isUsableForDesktopGUI(), mode.width >= 640, mode.height >= 480 else { continue }
            let isHiDPI = mode.pixelWidth > mode.width
            let key = ModeDedupKey(width: mode.width, height: mode.height, isHiDPI: isHiDPI)
            if let existing = bestByKey[key] {
                if mode.ioDisplayModeID == currentID {
                    bestByKey[key] = mode
                } else if existing.ioDisplayModeID != currentID && mode.refreshRate > existing.refreshRate {
                    bestByKey[key] = mode
                }
            } else {
                bestByKey[key] = mode
            }
        }

        var modes = Modes()
        for (key, mode) in bestByKey {
            let option = DisplayModeOption(
                id: "\(mode.width)x\(mode.height)_\(mode.pixelWidth)x\(mode.pixelHeight)_\(mode.ioDisplayModeID)",
                width: mode.width,
                height: mode.height,
                pixelWidth: mode.pixelWidth,
                pixelHeight: mode.pixelHeight,
                refreshRate: mode.refreshRate,
                isHiDPI: key.isHiDPI,
                isCurrent: mode.ioDisplayModeID == currentID,
                ioDisplayModeID: mode.ioDisplayModeID
            )
            if key.isHiDPI {
                modes.hiDPI.append(option)
            } else {
                modes.standard.append(option)
            }
        }
        modes.hiDPI.sort { ($0.width, $0.height) > ($1.width, $1.height) }
        modes.standard.sort { ($0.width, $0.height) > ($1.width, $1.height) }
        return modes
    }
}
