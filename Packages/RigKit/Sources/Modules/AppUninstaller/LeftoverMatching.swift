import Foundation

/// How sure Rig is that a leftover belongs to the app being removed (§8, M4).
public enum LeftoverConfidence: String, Sendable, Hashable {
    /// Named exactly after the bundle ID: `<id>`, `<id>.plist`, `<id>.savedState`,
    /// `<id>.binarycookies`, or the group container `<team>.<id>`. Checked by default.
    case exact
    /// Matched by a prefix of the bundle ID or by the app's name. Never checked by default.
    case estimated
}

/// Matching rules for leftovers, free of file system access so they can be tested.
enum LeftoverMatcher {
    /// Suffixes that turn a bundle ID into a file name.
    static let fileSuffixes = [".plist", ".savedstate", ".binarycookies"]

    /// Matches one entry of a Library folder against a bundle ID, case-insensitively.
    static func match(entryName: String, bundleID: String, isGroupContainers: Bool) -> LeftoverConfidence? {
        let entry = entryName.lowercased()
        let id = bundleID.lowercased()
        guard id.count >= 4 else { return nil }

        if entry == id || fileSuffixes.contains(where: { entry == id + $0 }) {
            return .exact
        }
        if isGroupContainers {
            if entry.hasSuffix("." + id) {
                let prefix = String(entry.dropLast(id.count + 1))
                return isTeamIdentifier(prefix) ? .exact : .estimated
            }
            if entry.contains("." + id + ".") {
                return .estimated
            }
        }
        if entry.hasPrefix(id + ".") || entry.hasPrefix(id + "-") || entry.hasPrefix(id + "_") {
            return .estimated
        }
        return nil
    }

    /// A ten-character Apple Developer team ID, such as `UBF8T346G9`.
    static func isTeamIdentifier(_ value: String) -> Bool {
        value.count == 10 && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func matchesAppName(entryName: String, appName: String) -> Bool {
        let entry = entryName.lowercased()
        let name = appName.lowercased()
        return entry == name || entry == name + ".plist"
    }

    /// Bundle IDs an estimated entry may belong to instead: the entry's own ID and each
    /// longer dotted prefix of it beyond `bundleID`. For `com.jetbrains.intellij.ce.plist`
    /// and `com.jetbrains.intellij` that is `com.jetbrains.intellij.ce`; for a group
    /// container the team or `group.` part is dropped first.
    static func siblingCandidates(entryName: String, bundleID: String) -> [String] {
        var name = entryName
        for suffix in fileSuffixes where name.lowercased().hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        guard !bundleID.isEmpty, let range = name.range(of: bundleID, options: .caseInsensitive) else { return [] }
        name = String(name[range.lowerBound...])
        guard let idEnd = name.index(name.startIndex, offsetBy: bundleID.count, limitedBy: name.endIndex),
              idEnd < name.endIndex else { return [] }
        var candidates: [String] = []
        var cursor = idEnd
        while cursor < name.endIndex, let dot = name[name.index(after: cursor)...].firstIndex(of: ".") {
            candidates.append(String(name[..<dot]))
            cursor = dot
        }
        candidates.append(name)
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.lowercased()).inserted }
    }

    /// Paths inside a Trash folder do not count as installed.
    static func isInTrash(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.contains("/.Trash/") || path.contains("/.Trashes/")
    }

    /// Installed copies of an app other than `excluding`, from LaunchServices' answer.
    static func otherInstalls(_ urls: [URL], excluding: URL?) -> [URL] {
        let excluded = excluding.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        return urls.filter { url in
            !isInTrash(url) && url.resolvingSymlinksInPath().standardizedFileURL.path != excluded
        }
    }
}

/// When Smart Delete may offer to remove leftovers of an app that was just trashed (M5).
enum SmartDeletePolicy {
    /// Only for an app with a bundle ID that no other copy still uses, and only when
    /// there is something to offer.
    static func shouldOffer(bundleID: String?, otherInstalls: [URL], leftoverCount: Int) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        return otherInstalls.isEmpty && leftoverCount > 0
    }
}
