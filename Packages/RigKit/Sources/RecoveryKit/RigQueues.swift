import Foundation

/// Queue and thread labels. Crash attribution (§2.3) reads the `queue` or thread `name`
/// of a crashed thread and blames the module whose ID follows the prefix, so every label
/// must have the exact shape `ai.minocorp.rig.<moduleID>.<purpose>`. Core code uses the
/// reserved segment `core` so it never attributes to a module.
public enum RigQueueLabel {
    public static let prefix = "ai.minocorp.rig"
    public static let coreSegment = "core"

    public static func module(_ moduleID: String, _ purpose: String) -> String {
        "\(prefix).\(moduleID).\(purpose)"
    }

    public static func core(_ purpose: String) -> String {
        "\(prefix).\(coreSegment).\(purpose)"
    }

    /// The module ID inside a label, or nil for core and foreign labels.
    public static func moduleID(fromLabel label: String) -> String? {
        let head = prefix + "."
        guard label.hasPrefix(head) else { return nil }
        let rest = label.dropFirst(head.count)
        guard let dot = rest.firstIndex(of: "."), dot != rest.startIndex else { return nil }
        let id = String(rest[rest.startIndex..<dot])
        return id == coreSegment ? nil : id
    }
}
