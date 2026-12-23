import AppKit
import CoreKit
import CoreUI
import Observation
import SwiftUI

public struct InstalledAppItem: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let name: String
    public let bundleIdentifier: String?
    public let version: String
    public var sizeBytes: UInt64?

    public init(
        url: URL,
        name: String,
        bundleIdentifier: String?,
        version: String,
        sizeBytes: UInt64? = nil
    ) {
        self.url = url
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.sizeBytes = sizeBytes
    }
}

public struct LeftoverItem: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let category: String
    public let displayName: String
    public let relativePath: String
    public let sizeBytes: UInt64
    public let isAppBundle: Bool
    public let derivedBundleID: String?
    /// Exact matches start checked; estimated ones never do (§8).
    public let confidence: LeftoverConfidence
    /// Containers and support folders can hold the user's documents and data.
    public let mayHoldUserData: Bool

    public init(
        url: URL,
        category: String,
        displayName: String,
        relativePath: String,
        sizeBytes: UInt64,
        isAppBundle: Bool = false,
        derivedBundleID: String? = nil,
        confidence: LeftoverConfidence = .estimated,
        mayHoldUserData: Bool = false
    ) {
        self.url = url
        self.category = category
        self.displayName = displayName
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
        self.isAppBundle = isAppBundle
        self.derivedBundleID = derivedBundleID
        self.confidence = confidence
        self.mayHoldUserData = mayHoldUserData
    }
}

public struct SmartDeleteSession: Identifiable, Sendable {
    public let id = UUID()
    public let appName: String
    public let appPath: String
    public let leftovers: [LeftoverItem]
}

public struct TrashOperationSummary: Sendable {
    public let trashedCount: Int
    public let freedBytes: UInt64
    public let failedPaths: [String]
    /// Where each item came from and where it is in the Trash, for undo.
    public let trashed: [TrashedItem]
}

public struct TrashedItem: Sendable, Equatable {
    public let original: URL
    public let inTrash: URL
}

struct AppUninstallerConfig: ModuleConfig {
    var smartDeleteEnabled = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        smartDeleteEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .smartDeleteEnabled)) ?? true
    }
}

/// File system and LaunchServices work. Everything here runs on the module's work queue.
enum AppLeftoverScanner {
    struct ScanLocation: Sendable {
        let category: String
        let relativeDirectory: String
        let allowAppNameMatch: Bool
    }

    static let allLocations: [ScanLocation] = [
        ScanLocation(category: String(localized: "Application Support"), relativeDirectory: "Library/Application Support", allowAppNameMatch: true),
        ScanLocation(category: String(localized: "Caches"), relativeDirectory: "Library/Caches", allowAppNameMatch: true),
        ScanLocation(category: String(localized: "Preferences"), relativeDirectory: "Library/Preferences", allowAppNameMatch: true),
        ScanLocation(category: String(localized: "Containers"), relativeDirectory: "Library/Containers", allowAppNameMatch: false),
        ScanLocation(category: String(localized: "Group Containers"), relativeDirectory: "Library/Group Containers", allowAppNameMatch: false),
        ScanLocation(category: String(localized: "Saved State"), relativeDirectory: "Library/Saved Application State", allowAppNameMatch: false),
        ScanLocation(category: String(localized: "Logs"), relativeDirectory: "Library/Logs", allowAppNameMatch: true),
        ScanLocation(category: String(localized: "Launch Agents"), relativeDirectory: "Library/LaunchAgents", allowAppNameMatch: false),
        ScanLocation(category: String(localized: "HTTP Storages"), relativeDirectory: "Library/HTTPStorages", allowAppNameMatch: false),
        ScanLocation(category: String(localized: "WebKit"), relativeDirectory: "Library/WebKit", allowAppNameMatch: true),
        ScanLocation(category: String(localized: "Application Scripts"), relativeDirectory: "Library/Application Scripts", allowAppNameMatch: false)
    ]

    static let orphanLocations: [ScanLocation] = [
        ScanLocation(category: String(localized: "Application Support"), relativeDirectory: "Library/Application Support", allowAppNameMatch: false),
        ScanLocation(category: String(localized: "Caches"), relativeDirectory: "Library/Caches", allowAppNameMatch: false),
        ScanLocation(category: String(localized: "Preferences"), relativeDirectory: "Library/Preferences", allowAppNameMatch: false),
        ScanLocation(category: String(localized: "Containers"), relativeDirectory: "Library/Containers", allowAppNameMatch: false),
        ScanLocation(category: String(localized: "Saved State"), relativeDirectory: "Library/Saved Application State", allowAppNameMatch: false)
    ]

    static let userDataDirectories: Set<String> = [
        "Library/Application Support", "Library/Containers", "Library/Group Containers"
    ]

    private static let genericAppNames: Set<String> = [
        "app", "application", "helper", "launcher", "updater", "installer",
        "settings", "preferences", "system", "utilities", "utility", "agent",
        "daemon", "service", "tools", "client", "server", "player", "viewer",
        "editor", "manager", "monitor", "browser", "mail", "notes", "music"
    ]

    private static let protectedReverseDNSPrefixes: [String] = [
        "com.apple.",
        "org.cups.",
        "com.openssh.",
        "com.vix.",
        "ai.minocorp.rig"
    ]

    private static let orphanReverseDNSPrefixes: [String] = [
        "com.", "org.", "io.", "ai."
    ]

    /// Folders searched for installed apps, with how deep to look (M6).
    private static var appRoots: [(URL, Int)] {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        return [
            (URL(fileURLWithPath: "/Applications", isDirectory: true), 4),
            (home.appendingPathComponent("Applications", isDirectory: true), 4),
            (URL(fileURLWithPath: "/System/Applications", isDirectory: true), 3),
            (URL(fileURLWithPath: "/System/Library/CoreServices", isDirectory: true), 2),
            (URL(fileURLWithPath: "/Library/Application Support", isDirectory: true), 3)
        ]
    }

    /// Where LaunchServices knows an app with this bundle ID, on any volume.
    static func installedAppURLs(_ bundleID: String) -> [URL] {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
    }

    static func readAppMetadata(at appURL: URL, computeSize: Bool) -> InstalledAppItem {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        var bundleID: String?
        var name = appURL.deletingPathExtension().lastPathComponent
        var version = ""

        if let data = try? Data(contentsOf: plistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            if let bid = plist["CFBundleIdentifier"] as? String, !bid.isEmpty {
                bundleID = bid
            }
            if let displayName = plist["CFBundleDisplayName"] as? String, !displayName.isEmpty {
                name = displayName
            } else if let bundleName = plist["CFBundleName"] as? String, !bundleName.isEmpty {
                name = bundleName
            }
            if let shortVer = plist["CFBundleShortVersionString"] as? String, !shortVer.isEmpty {
                version = shortVer
            } else if let buildVer = plist["CFBundleVersion"] as? String, !buildVer.isEmpty {
                version = buildVer
            }
        }

        let size: UInt64? = computeSize ? directorySizeBytes(at: appURL) : nil
        return InstalledAppItem(
            url: appURL.standardizedFileURL,
            name: name,
            bundleIdentifier: bundleID,
            version: version,
            sizeBytes: size
        )
    }

    static func discoverInstalledApps() -> [InstalledAppItem] {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true)
        ]

        var seenPaths = Set<String>()
        var apps: [InstalledAppItem] = []

        for root in roots {
            guard let contents = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in contents where item.pathExtension.lowercased() == "app" {
                let std = item.standardizedFileURL
                guard seenPaths.insert(std.path).inserted else { continue }
                let meta = readAppMetadata(at: std, computeSize: false)
                if meta.bundleIdentifier == RigXPCServiceName.appBundleID { continue }
                apps.append(meta)
            }
        }

        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return apps
    }

    /// Leftovers of one app (M4). Exact bundle-ID names are `.exact`; prefix and name
    /// matches are `.estimated`; an entry whose longer ID belongs to another installed app
    /// (`com.jetbrains.intellij.ce` when removing `com.jetbrains.intellij`) is left out.
    /// If another copy of the same app is installed, nothing is exact: the files are shared.
    static func scanLeftovers(
        appName: String,
        bundleIdentifier: String?,
        appURL: URL? = nil,
        installedApps: (String) -> [URL] = installedAppURLs
    ) -> [LeftoverItem] {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let bundleID = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let bid = bundleID?.lowercased() {
            if bid.hasPrefix("com.apple.") || bid == RigXPCServiceName.appBundleID.lowercased() {
                return []
            }
        }

        var lookups: [String: Bool] = [:]
        func isInstalledElsewhere(_ id: String) -> Bool {
            let key = id.lowercased()
            if let known = lookups[key] { return known }
            let found = !LeftoverMatcher.otherInstalls(installedApps(id), excluding: appURL).isEmpty
            lookups[key] = found
            return found
        }
        let sharedWithAnotherCopy = bundleID.map(isInstalledElsewhere) ?? false

        let cleanAppName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerAppName = cleanAppName.lowercased()
        let allowNameMatch = cleanAppName.count >= 4 && !genericAppNames.contains(lowerAppName)

        let fileStem = appURL?.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerStem = fileStem?.lowercased()
        let allowStemMatch = (fileStem?.count ?? 0) >= 4
            && lowerStem != lowerAppName
            && !(lowerStem.map { genericAppNames.contains($0) } ?? true)

        var seen = Set<String>()
        var results: [LeftoverItem] = []

        for loc in allLocations {
            let dirURL = home.appendingPathComponent(loc.relativeDirectory, isDirectory: true)
            guard let entries = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for entry in entries {
                let entryName = entry.lastPathComponent
                let lowerEntry = entryName.lowercased()

                if lowerEntry.hasPrefix("com.apple.") || lowerEntry.contains(RigXPCServiceName.appBundleID.lowercased()) {
                    continue
                }

                var confidence: LeftoverConfidence?
                if let bid = bundleID {
                    confidence = LeftoverMatcher.match(
                        entryName: entryName,
                        bundleID: bid,
                        isGroupContainers: loc.relativeDirectory == "Library/Group Containers"
                    )
                    if confidence == .estimated,
                       LeftoverMatcher.siblingCandidates(entryName: entryName, bundleID: bid).contains(where: isInstalledElsewhere) {
                        // Belongs to a sibling app that is still installed.
                        continue
                    }
                }

                if confidence == nil && loc.allowAppNameMatch {
                    if allowNameMatch && LeftoverMatcher.matchesAppName(entryName: entryName, appName: cleanAppName) {
                        confidence = .estimated
                    } else if allowStemMatch, let stem = fileStem, LeftoverMatcher.matchesAppName(entryName: entryName, appName: stem) {
                        confidence = .estimated
                    }
                }

                guard var match = confidence else { continue }
                if sharedWithAnotherCopy {
                    match = .estimated
                }
                let std = entry.standardizedFileURL
                guard seen.insert(std.path).inserted else { continue }
                let size = directorySizeBytes(at: std)
                results.append(LeftoverItem(
                    url: std,
                    category: loc.category,
                    displayName: entryName,
                    relativePath: "~/\(loc.relativeDirectory)/\(entryName)",
                    sizeBytes: size,
                    isAppBundle: false,
                    derivedBundleID: bundleID?.lowercased(),
                    confidence: match,
                    mayHoldUserData: userDataDirectories.contains(loc.relativeDirectory)
                ))
            }
        }

        results.sort { lhs, rhs in
            if lhs.confidence != rhs.confidence { return lhs.confidence == .exact }
            return lhs.sizeBytes > rhs.sizeBytes
        }
        return results
    }

    /// Bundle IDs of apps found in the usual folders and their subfolders (Setapp,
    /// vendor folders, Utilities), without descending into app bundles (M6).
    static func installedBundleIDs() -> Set<String> {
        let fm = FileManager.default
        var ids = Set<String>()
        for (root, maxDepth) in appRoots {
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            while let url = enumerator.nextObject() as? URL {
                if url.pathExtension.lowercased() == "app" {
                    if let bid = readAppMetadata(at: url, computeSize: false).bundleIdentifier?.lowercased(), !bid.isEmpty {
                        ids.insert(bid)
                    }
                    enumerator.skipDescendants()
                } else if enumerator.level >= maxDepth {
                    enumerator.skipDescendants()
                }
            }
        }
        return ids
    }

    /// Entries in ~/Library whose app Rig cannot find anywhere (M6): not running, not in
    /// any app folder or subfolder, and unknown to LaunchServices, which also knows apps
    /// on other volumes and in Downloads. Every result is a guess and starts unchecked.
    static func scanOrphanedLeftovers(
        runningBundleIDs: Set<String>,
        installedApps: (String) -> [URL] = installedAppURLs
    ) -> [LeftoverItem] {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)

        var installedBundleIDs = Set(runningBundleIDs.map { $0.lowercased() })
        installedBundleIDs.formUnion(Self.installedBundleIDs())

        var lookups: [String: Bool] = [:]
        func knownToLaunchServices(_ id: String) -> Bool {
            let key = id.lowercased()
            if let known = lookups[key] { return known }
            let found = !LeftoverMatcher.otherInstalls(installedApps(id), excluding: nil).isEmpty
            lookups[key] = found
            return found
        }

        var seen = Set<String>()
        var orphans: [LeftoverItem] = []

        for loc in orphanLocations {
            let dirURL = home.appendingPathComponent(loc.relativeDirectory, isDirectory: true)
            guard let entries = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for entry in entries {
                let entryName = entry.lastPathComponent
                let lower = entryName.lowercased()

                guard orphanReverseDNSPrefixes.contains(where: { lower.hasPrefix($0) }) else { continue }
                guard !protectedReverseDNSPrefixes.contains(where: { lower.hasPrefix($0) }) else { continue }

                let candidateID = stripKnownSuffixes(entryName)
                let segments = candidateID.split(separator: ".")
                guard segments.count >= 3 else { continue }

                if isOwnedByInstalledApp(candidateID: candidateID.lowercased(), installedBundleIDs: installedBundleIDs) {
                    continue
                }
                // The ID itself, or any shorter ID it extends (com.foo.app for
                // com.foo.app.helper), belonging to an app LaunchServices knows.
                let prefixes = (3...segments.count).map { segments.prefix($0).joined(separator: ".") }
                if prefixes.contains(where: knownToLaunchServices) {
                    continue
                }

                let std = entry.standardizedFileURL
                guard seen.insert(std.path).inserted else { continue }
                let size = directorySizeBytes(at: std)
                orphans.append(LeftoverItem(
                    url: std,
                    category: loc.category,
                    displayName: entryName,
                    relativePath: "~/\(loc.relativeDirectory)/\(entryName)",
                    sizeBytes: size,
                    isAppBundle: false,
                    derivedBundleID: candidateID.lowercased(),
                    confidence: .estimated,
                    mayHoldUserData: userDataDirectories.contains(loc.relativeDirectory)
                ))
            }
        }

        orphans.sort { $0.sizeBytes > $1.sizeBytes }
        return orphans
    }

    static func moveItemsToTrash(_ items: [LeftoverItem]) -> TrashOperationSummary {
        let fm = FileManager.default
        var trashedCount = 0
        var freedBytes: UInt64 = 0
        var failedPaths: [String] = []
        var trashed: [TrashedItem] = []

        for item in items {
            guard fm.fileExists(atPath: item.url.path) else { continue }
            do {
                var destination: NSURL?
                try fm.trashItem(at: item.url, resultingItemURL: &destination)
                if let destination {
                    trashed.append(TrashedItem(original: item.url, inTrash: destination as URL))
                }
                trashedCount += 1
                freedBytes &+= item.sizeBytes
            } catch {
                failedPaths.append(item.relativePath)
            }
        }
        return TrashOperationSummary(trashedCount: trashedCount, freedBytes: freedBytes, failedPaths: failedPaths, trashed: trashed)
    }

    /// Puts trashed items back where they were. Returns the ones that could not be: gone
    /// from the Trash, or something new is in their place, which is never overwritten.
    static func putBack(_ items: [TrashedItem]) -> [TrashedItem] {
        let fm = FileManager.default
        return items.filter { item in
            do {
                try fm.createDirectory(at: item.original.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: item.inTrash, to: item.original)
                return false
            } catch {
                return true
            }
        }
    }

    static func directorySizeBytes(at url: URL) -> UInt64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }

        if !isDir.boolValue {
            let vals = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            return UInt64(clamping: vals?.totalFileAllocatedSize ?? vals?.fileSize ?? 0)
        }

        guard let deepEnum = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey],
            options: []
        ) else {
            return 0
        }

        var total: UInt64 = 0
        while let fileURL = deepEnum.nextObject() as? URL {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            total &+= UInt64(clamping: vals.totalFileAllocatedSize ?? vals.fileSize ?? 0)
        }
        return total
    }

    /// Names of the apps in the Trash, or nil when the Trash cannot be read (usually no
    /// Full Disk Access).
    static func trashedAppNames(in trashURL: URL) -> Set<String>? {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: trashURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return Set(contents.filter { $0.pathExtension.lowercased() == "app" }.map { $0.lastPathComponent })
    }

    /// What Smart Delete would offer for an app that just landed in the Trash, or nil when
    /// it must stay quiet (M5).
    static func smartDeleteSession(forTrashedApp trashedAppURL: URL) -> SmartDeleteSession? {
        let meta = readAppMetadata(at: trashedAppURL, computeSize: false)
        guard let bundleID = meta.bundleIdentifier else { return nil }
        let others = LeftoverMatcher.otherInstalls(installedAppURLs(bundleID), excluding: trashedAppURL)
        guard others.isEmpty else { return nil }
        let leftovers = scanLeftovers(appName: meta.name, bundleIdentifier: bundleID, appURL: trashedAppURL)
        guard SmartDeletePolicy.shouldOffer(bundleID: bundleID, otherInstalls: others, leftoverCount: leftovers.count) else {
            return nil
        }
        return SmartDeleteSession(appName: meta.name, appPath: trashedAppURL.path, leftovers: leftovers)
    }

    /// Strips file suffixes and helper suffixes, keeping the original case.
    private static func stripKnownSuffixes(_ name: String) -> String {
        let suffixes = [".plist", ".savedstate", ".binarycookies", ".lssfile", ".helper", ".shipit", ".updater", ".agent"]
        var s = name
        for suffix in suffixes where s.lowercased().hasSuffix(suffix) {
            s.removeLast(suffix.count)
        }
        return s
    }

    private static func isOwnedByInstalledApp(candidateID: String, installedBundleIDs: Set<String>) -> Bool {
        if installedBundleIDs.contains(candidateID) { return true }
        for installed in installedBundleIDs {
            if candidateID.hasPrefix("\(installed).") || candidateID.hasPrefix("\(installed)-") || candidateID.hasPrefix("\(installed)_") {
                return true
            }
            if installed.hasPrefix("\(candidateID).") {
                return true
            }
        }
        return false
    }
}

@MainActor
@Observable
public final class AppUninstallerState {
    public var installedApps: [InstalledAppItem] = []
    public var isLoadingApps: Bool = false
    public var searchQuery: String = ""

    public var selectedApp: InstalledAppItem?
    public var isScanningSelectedApp: Bool = false
    public var selectedAppItems: [LeftoverItem] = []
    public var checkedItemIDs: Set<String> = []
    public var selectedAppIsRunning: Bool = false

    public var orphanedItems: [LeftoverItem] = []
    public var checkedOrphanIDs: Set<String> = []
    public var isScanningOrphans: Bool = false
    public var hasScannedOrphans: Bool = false

    public var showsOrphans: Bool = false

    /// What the last "Move to Trash" moved, while it can still be put back.
    public var undoable: [TrashedItem] = []

    public var filteredApps: [InstalledAppItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return installedApps }
        return installedApps.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }
}

@MainActor
public final class AppUninstallerModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.appUninstaller,
        name: "App Uninstaller",
        summary: "Remove apps together with the files they leave behind",
        symbolName: "trash",
        optionalPermissions: [.fullDiskAccess],
        supportsControlCenter: true
    )

    public static let openActionID = "appUninstaller.open"

    public var hotkeyDescriptors: [HotkeyDescriptor] {
        [
            HotkeyDescriptor(
                id: Self.openActionID,
                moduleID: id,
                moduleName: name,
                actionTitle: "Open App Uninstaller"
            )
        ]
    }

    public let state = AppUninstallerState()

    private var rt: ModuleRuntime?
    private var config = AppUninstallerConfig()
    private var trashWatch: RuntimeHandle?
    private var trashAccessRetry: RuntimeHandle?
    /// Apps in the Trash when it was last read; nil until it could be read.
    private var trashBaseline: Set<String>?
    private var recentlyUninstalledAppNames: Set<String> = []

    private let smartDeletePanel = FloatingPanelController<SmartDeleteDialogView>()
    private var sizeCalculationTask: RuntimeHandle?
    private var window: NSWindow?

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        self.rt = rt
        config = rt.config.load()
        // The window and the panel have no runtime API; they go when the runtime closes.
        rt.onClose { [weak self] in self?.tearDown() }
        rt.hotkeys.bind(Self.openActionID) { [weak self] in
            self?.showWindow()
        }
        if config.smartDeleteEnabled {
            startTrashWatcher()
        }
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        guard rt === self.rt else { return }
        let wasEnabled = config.smartDeleteEnabled
        config = rt.config.load()
        if wasEnabled != config.smartDeleteEnabled {
            if config.smartDeleteEnabled {
                startTrashWatcher()
            } else {
                stopTrashWatcher()
            }
        }
    }

    private func tearDown() {
        stopTrashWatcher()
        sizeCalculationTask?.cancel()
        sizeCalculationTask = nil
        smartDeletePanel.hide()
        window?.close()
        window = nil
        rt = nil
    }

    private var trashDirectoryURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent(".Trash", isDirectory: true)
    }

    // MARK: Smart Delete (M5, M9)

    /// The watch re-arms by itself when the Trash is replaced or becomes readable (M9).
    private func startTrashWatcher() {
        guard let rt, trashWatch == nil else { return }
        trashBaseline = nil
        trashWatch = rt.watch(trashDirectoryURL, "uninstaller.trash", debounce: .milliseconds(350)) { [weak self] in
            self?.inspectTrashChanges()
        }
        inspectTrashChanges()
    }

    private func stopTrashWatcher() {
        trashWatch?.cancel()
        trashWatch = nil
        trashAccessRetry?.cancel()
        trashAccessRetry = nil
        trashBaseline = nil
        rt?.recover(key: "trash")
    }

    private func inspectTrashChanges() {
        guard let rt, trashWatch != nil else { return }
        let trashURL = trashDirectoryURL
        rt.task("uninstaller.inspectTrash") { [weak self] in
            let listing: Set<String>?
            do {
                listing = try await rt.blocking("uninstaller.listTrash", timeout: .seconds(30), coalesce: true) {
                    AppLeftoverScanner.trashedAppNames(in: trashURL)
                }
            } catch {
                // Timed out behind other work; the next change or retry reads again.
                return
            }
            guard let self, self.trashWatch != nil, self.config.smartDeleteEnabled else { return }
            self.handleTrashListing(listing)
        }
    }

    private func handleTrashListing(_ listing: Set<String>?) {
        guard let rt else { return }
        guard let current = listing else {
            // Without Full Disk Access the Trash cannot be read. Say so, and look again
            // every 30 s so access granted later takes effect without a restart.
            trashBaseline = nil
            rt.degrade("Smart Delete can't read the Trash. Allow Full Disk Access.", key: "trash")
            if trashAccessRetry == nil {
                trashAccessRetry = rt.every(.seconds(30), "uninstaller.trashAccess") { [weak self] in
                    self?.inspectTrashChanges()
                }
            }
            return
        }
        rt.recover(key: "trash")
        trashAccessRetry?.cancel()
        trashAccessRetry = nil

        guard let baseline = trashBaseline else {
            // First readable listing: what is already in the Trash is not new.
            trashBaseline = current
            return
        }
        trashBaseline = current
        let newlyTrashed = current.subtracting(baseline)
        for appFileName in newlyTrashed.sorted() where !recentlyUninstalledAppNames.contains(appFileName) {
            offerSmartDelete(for: trashDirectoryURL.appendingPathComponent(appFileName))
        }
    }

    private func offerSmartDelete(for trashedAppURL: URL) {
        guard let rt else { return }
        rt.task("uninstaller.smartDelete") { [weak self] in
            let session = try? await rt.blocking("uninstaller.smartDeleteScan", timeout: .seconds(60)) {
                AppLeftoverScanner.smartDeleteSession(forTrashedApp: trashedAppURL)
            }
            guard let self, let session = session ?? nil, self.config.smartDeleteEnabled else { return }
            self.presentSmartDeleteDialog(session: session)
        }
    }

    private func presentSmartDeleteDialog(session: SmartDeleteSession) {
        let view = SmartDeleteDialogView(
            session: session,
            onDismiss: { [weak self] in
                self?.smartDeletePanel.hide()
            },
            onTrashSelected: { [weak self] selectedItems in
                guard let self else { return }
                self.smartDeletePanel.hide()
                self.moveToTrash(selectedItems) { [weak self] summary in
                    self?.showTrashed(summary)
                }
            }
        )
        let size = NSSize(width: 460, height: 400)
        // It appears while the user works in another app: it must not take the keyboard.
        smartDeletePanel.showCentered(content: view, size: size, autoDismiss: false, becomeKey: false)
    }

    private func moveToTrash(_ items: [LeftoverItem], then finish: @escaping @MainActor (TrashOperationSummary) -> Void) {
        guard let rt else { return }
        rt.task("uninstaller.moveToTrash") {
            do {
                let summary = try await rt.blocking("uninstaller.moveToTrash", timeout: .seconds(120)) {
                    AppLeftoverScanner.moveItemsToTrash(items)
                }
                finish(summary)
            } catch {
                HUDController.shared.show(symbol: "trash", title: "Still Moving Items to Trash", duration: 1.6)
            }
        }
    }

    /// Says what moved and offers to put it back. The notice goes away after a while; the
    /// App Uninstaller window keeps the button until the next removal.
    private func showTrashed(_ summary: TrashOperationSummary) {
        if !summary.trashed.isEmpty {
            state.undoable = summary.trashed
        }
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: summary.freedBytes), countStyle: .file)
        let failed = summary.failedPaths.count
        let undo = NoticeController.Action("Undo") { [weak self] in self?.undoLastTrash() }
        NoticeController.shared.show(
            symbol: failed == 0 ? "trash" : "exclamationmark.triangle.fill",
            title: summary.trashedCount == 0 ? "Nothing Moved to Trash" : "Moved \(summary.trashedCount) Items to Trash",
            detail: failed == 0 ? .verbatim(size) : "\(failed) items could not be moved.",
            action: summary.trashed.isEmpty ? nil : undo,
            duration: failed == 0 ? .seconds(12) : nil
        )
    }

    public func undoLastTrash() {
        let items = state.undoable
        guard let rt, !items.isEmpty else { return }
        state.undoable = []
        rt.task("uninstaller.undo") { [weak self] in
            let failed: [TrashedItem], stillInTrash: [TrashedItem]
            do {
                (failed, stillInTrash) = try await rt.blocking("uninstaller.undo", timeout: .seconds(120)) {
                    let failed = AppLeftoverScanner.putBack(items)
                    return (failed, failed.filter { FileManager.default.fileExists(atPath: $0.inTrash.path) })
                }
            } catch {
                // It may not have reached all of them, so they can be tried again.
                self?.state.undoable = items
                NoticeController.shared.showFailure("Couldn’t Put Items Back", error)
                return
            }
            if failed.isEmpty {
                HUDController.shared.show(symbol: "arrow.uturn.backward", title: "Put Back \(items.count) Items")
            } else {
                self?.state.undoable = stillInTrash
                let detail: LocalizedStringResource = if stillInTrash.isEmpty {
                    "No longer in the Trash."
                } else if stillInTrash.count < failed.count {
                    "Some are no longer in the Trash."
                } else {
                    "Still in the Trash."
                }
                NoticeController.shared.show(
                    title: "Couldn’t Put Back \(failed.count) Items",
                    detail: detail,
                    action: stillInTrash.isEmpty ? nil : .init("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(stillInTrash.map(\.inTrash))
                    }
                )
            }
            self?.refreshInstalledApps()
        }
    }

    // MARK: Window

    public func refreshInstalledApps() {
        guard let rt else { return }
        state.isLoadingApps = true
        sizeCalculationTask?.cancel()
        sizeCalculationTask = rt.task("uninstaller.listApps") { [weak self] in
            let apps = (try? await rt.blocking("uninstaller.listApps", timeout: .seconds(30)) {
                AppLeftoverScanner.discoverInstalledApps()
            }) ?? []
            guard let self, !Task.isCancelled else { return }
            self.state.installedApps = apps
            self.state.isLoadingApps = false

            for app in apps {
                if Task.isCancelled { return }
                let url = app.url
                guard let bytes = try? await rt.blocking("uninstaller.appSize", timeout: .seconds(60), {
                    AppLeftoverScanner.directorySizeBytes(at: url)
                }) else { continue }
                if Task.isCancelled { return }
                if let idx = self.state.installedApps.firstIndex(where: { $0.id == app.id }) {
                    self.state.installedApps[idx].sizeBytes = bytes
                }
            }
        }
    }

    /// Running copies of exactly this app: same bundle ID and, when known, same bundle.
    private static func runningInstances(of app: InstalledAppItem) -> [NSRunningApplication] {
        guard let bid = app.bundleIdentifier else { return [] }
        let target = app.url.resolvingSymlinksInPath().standardizedFileURL.path
        return RunningApps.byPID().values.filter { running in
            guard running.bundleIdentifier == bid, !running.isTerminated else { return false }
            guard let url = running.bundleURL else { return true }
            return url.resolvingSymlinksInPath().standardizedFileURL.path == target
        }
    }

    public func selectAppForInspection(_ app: InstalledAppItem) {
        state.selectedApp = app
        state.isScanningSelectedApp = true
        state.selectedAppItems = []
        state.checkedItemIDs = []
        state.selectedAppIsRunning = !Self.runningInstances(of: app).isEmpty

        guard let rt else { return }
        let appURL = app.url
        let appName = app.name
        let bundleID = app.bundleIdentifier

        rt.task("uninstaller.inspectApp") { [weak self] in
            let items = (try? await rt.blocking("uninstaller.scanLeftovers", timeout: .seconds(120)) { () -> [LeftoverItem] in
                let appSize = AppLeftoverScanner.directorySizeBytes(at: appURL)
                let appItem = LeftoverItem(
                    url: appURL,
                    category: String(localized: "Application"),
                    displayName: appURL.lastPathComponent,
                    relativePath: appURL.path,
                    sizeBytes: appSize,
                    isAppBundle: true,
                    derivedBundleID: bundleID,
                    confidence: .exact
                )
                let leftovers = AppLeftoverScanner.scanLeftovers(
                    appName: appName,
                    bundleIdentifier: bundleID,
                    appURL: appURL
                )
                return [appItem] + leftovers
            }) ?? []

            guard let self, self.state.selectedApp?.id == app.id else { return }
            self.state.selectedAppItems = items
            // The app and exact matches start checked; estimated items never do (§8).
            self.state.checkedItemIDs = Set(items.filter { $0.isAppBundle || $0.confidence == .exact }.map(\.id))
            self.state.isScanningSelectedApp = false
        }
    }

    public func inspectDroppedApp(at url: URL) {
        guard url.pathExtension.lowercased() == "app" else {
            NoticeController.shared.show(title: "Not an App", detail: "Drop an app to see its files.", duration: .seconds(8))
            return
        }
        guard let rt else { return }
        rt.task("uninstaller.inspectDropped") { [weak self] in
            guard let meta = try? await rt.blocking("uninstaller.readApp", timeout: .seconds(60), {
                AppLeftoverScanner.readAppMetadata(at: url, computeSize: true)
            }) else { return }
            if meta.bundleIdentifier == RigXPCServiceName.appBundleID {
                NoticeController.shared.show(
                    title: "Rig Can’t Remove Itself",
                    detail: "Quit Rig, then move it to the Trash in Finder."
                )
                return
            }
            self?.selectAppForInspection(meta)
        }
    }

    public func quitSelectedApp() {
        guard let app = state.selectedApp else { return }
        // The user asked to quit this app; only its own running copies are asked to quit.
        for running in Self.runningInstances(of: app) {
            running.terminate()
        }
        rt?.after(.milliseconds(500), "uninstaller.recheckRunning") { [weak self] in
            guard let self, let current = self.state.selectedApp else { return }
            self.state.selectedAppIsRunning = !Self.runningInstances(of: current).isEmpty
        }
    }

    public func trashCheckedSelectedAppItems() {
        let targets = state.selectedAppItems.filter { state.checkedItemIDs.contains($0.id) }
        guard !targets.isEmpty else { return }

        let trashedAppFileNames = targets.filter(\.isAppBundle).map { $0.url.lastPathComponent }
        for name in trashedAppFileNames {
            recentlyUninstalledAppNames.insert(name)
        }

        moveToTrash(targets) { [weak self] summary in
            guard let self else { return }
            self.showTrashed(summary)

            self.state.selectedApp = nil
            self.state.selectedAppItems = []
            self.state.checkedItemIDs = []
            self.refreshInstalledApps()

            self.rt?.after(.seconds(3), "uninstaller.forgetUninstalled") { [weak self] in
                for name in trashedAppFileNames {
                    self?.recentlyUninstalledAppNames.remove(name)
                }
            }
        }
    }

    public func scanOrphanedLeftovers() {
        guard let rt else { return }
        state.isScanningOrphans = true
        let runningIDs = Set(RunningApps.byPID().values.compactMap(\.bundleIdentifier))

        rt.task("uninstaller.scanOrphans") { [weak self] in
            let found = (try? await rt.blocking("uninstaller.scanOrphans", timeout: .seconds(180)) {
                AppLeftoverScanner.scanOrphanedLeftovers(runningBundleIDs: runningIDs)
            }) ?? []
            guard let self else { return }
            self.state.orphanedItems = found
            self.state.checkedOrphanIDs = []
            self.state.isScanningOrphans = false
            self.state.hasScannedOrphans = true
        }
    }

    public func trashCheckedOrphans() {
        let targets = state.orphanedItems.filter { state.checkedOrphanIDs.contains($0.id) }
        guard !targets.isEmpty else { return }

        moveToTrash(targets) { [weak self] summary in
            guard let self else { return }
            let trashedSet = Set(targets.map(\.id))
            let failedSet = Set(summary.failedPaths)
            self.state.orphanedItems.removeAll { trashedSet.contains($0.id) && !failedSet.contains($0.relativePath) }
            self.state.checkedOrphanIDs.subtract(trashedSet)
            self.showTrashed(summary)
        }
    }

    public func showWindow() {
        guard rt != nil else {
            NoticeController.shared.show(title: "App Uninstaller Is Off", detail: "Turn it on in Settings first.")
            return
        }
        if window == nil {
            let controller = NSHostingController(rootView: AppUninstallerWindowView(module: self, state: state))
            let newWindow = NSWindow(contentViewController: controller)
            newWindow.title = String(localized: "App Uninstaller")
            newWindow.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            newWindow.setContentSize(NSSize(width: 760, height: 520))
            newWindow.minSize = NSSize(width: 620, height: 400)
            newWindow.isReleasedWhenClosed = false
            newWindow.center()
            window = newWindow
        }
        if state.installedApps.isEmpty && !state.isLoadingApps {
            refreshInstalledApps()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(AppUninstallerSettingsView(module: self, context: context))
    }

    public func makeControls(_ context: ModuleSettingsContext) -> [ControlCenterItem] {
        [ControlCenterItem(id: "appUninstaller") {
            ControlTile(
                "Uninstaller",
                status: "Remove apps",
                symbolName: "trash",
                isOn: false,
                action: { [weak self] in self?.showWindow() }
            )
        }]
    }
}

private struct SmartDeleteDialogView: View {
    let session: SmartDeleteSession
    let onDismiss: () -> Void
    let onTrashSelected: ([LeftoverItem]) -> Void

    @State private var checkedIDs: Set<String>

    init(
        session: SmartDeleteSession,
        onDismiss: @escaping () -> Void,
        onTrashSelected: @escaping ([LeftoverItem]) -> Void
    ) {
        self.session = session
        self.onDismiss = onDismiss
        self.onTrashSelected = onTrashSelected
        // Only exact matches start checked (§8); estimated ones are the user's call.
        self._checkedIDs = State(initialValue: Set(session.leftovers.filter { $0.confidence == .exact }.map(\.id)))
    }

    private var selectedItems: [LeftoverItem] {
        session.leftovers.filter { checkedIDs.contains($0.id) }
    }

    private var selectedBytes: UInt64 {
        selectedItems.reduce(0) { $0 + $1.sizeBytes }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: session.appPath))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(session.appName) was moved to Trash")
                        .font(.headline)
                        .lineLimit(1)
                    Text("\(session.leftovers.count) leftover items found")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button(checkedIDs.count == session.leftovers.count ? "Deselect All" : "Select All") {
                    if checkedIDs.count == session.leftovers.count {
                        checkedIDs.removeAll()
                    } else {
                        checkedIDs = Set(session.leftovers.map(\.id))
                    }
                }
                .buttonStyle(.borderless)
            }
            .padding(16)

            Divider()

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(session.leftovers) { item in
                        LeftoverChecklistRow(
                            item: item,
                            isChecked: Binding(
                                get: { checkedIDs.contains(item.id) },
                                set: { isOn in
                                    if isOn { checkedIDs.insert(item.id) } else { checkedIDs.remove(item.id) }
                                }
                            )
                        )
                    }
                }
                .padding(10)
            }

            Divider()

            HStack {
                Text(ByteCountFormatter.string(fromByteCount: Int64(selectedBytes), countStyle: .file))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Keep Files") {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                // Not the default button: a stray Return must never trash files (M5).
                Button("Move to Trash") {
                    onTrashSelected(selectedItems)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedItems.isEmpty)
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelSurface()
    }
}

private struct AppUninstallerSettingsView: View {
    let module: AppUninstallerModule
    let context: ModuleSettingsContext

    private var config: AppUninstallerConfig {
        context.configStore.moduleConfig(AppUninstallerConfig.self, moduleID: RigModuleID.appUninstaller)
    }

    private var smartDeleteEnabled: Bool { config.smartDeleteEnabled }

    var body: some View {
        Section {
            LabeledContent("Uninstall apps and their leftover files") {
                Button("Open App Uninstaller…") { module.showWindow() }
            }
        }
        Section {
            SettingsToggle("Offer to remove leftovers when apps are trashed", isOn: Binding(
                get: { smartDeleteEnabled },
                set: { value in
                    var copy = config
                    copy.smartDeleteEnabled = value
                    context.configStore.setModuleConfig(copy, moduleID: RigModuleID.appUninstaller)
                }
            ))
            if smartDeleteEnabled && !context.permissionCenter.fullDiskAccessGranted {
                PermissionNotice(.fullDiskAccess, center: context.permissionCenter)
            }
        }
    }
}

private enum UninstallerSelection: Hashable {
    case orphans
    case app(String)
}

private struct AppUninstallerWindowView: View {
    let module: AppUninstallerModule
    @Bindable var state: AppUninstallerState

    @State private var isDropTargeted = false

    private var selection: Binding<UninstallerSelection?> {
        Binding(
            get: {
                if state.showsOrphans { return .orphans }
                return state.selectedApp.map { .app($0.id) }
            },
            set: { newValue in
                switch newValue {
                case .orphans:
                    state.selectedApp = nil
                    state.showsOrphans = true
                    if !state.hasScannedOrphans && !state.isScanningOrphans {
                        module.scanOrphanedLeftovers()
                    }
                case .app(let id):
                    state.showsOrphans = false
                    if let app = state.installedApps.first(where: { $0.id == id }) {
                        module.selectAppForInspection(app)
                    }
                case nil:
                    state.showsOrphans = false
                    state.selectedApp = nil
                }
            }
        )
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            detail
        }
        .searchable(text: $state.searchQuery, placement: .sidebar, prompt: "Search")
        .toolbar {
            Button("Undo Move to Trash", systemImage: "arrow.uturn.backward") {
                module.undoLastTrash()
            }
            .help("Put the last removed items back")
            .disabled(state.undoable.isEmpty)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            module.inspectDroppedApp(at: url)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
    }

    private var sidebar: some View {
        List(selection: selection) {
            Section("Applications") {
                if state.isLoadingApps && state.installedApps.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                } else {
                    ForEach(state.filteredApps) { app in
                        HStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                .resizable()
                                .frame(width: 20, height: 20)
                            Text(app.name)
                                .lineLimit(1)
                            Spacer()
                            if let bytes = app.sizeBytes {
                                Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tag(UninstallerSelection.app(app.id))
                    }
                }
            }
            Section {
                Label("Leftovers from Removed Apps", systemImage: "shippingbox")
                    .tag(UninstallerSelection.orphans)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if state.showsOrphans {
            OrphansDetailView(module: module, state: state)
        } else if let app = state.selectedApp {
            AppDetailView(module: module, state: state, app: app)
        } else {
            ContentUnavailableView(
                "Select an App",
                systemImage: "trash",
                description: Text("Choose an app from the list or drop one here.")
            )
        }
    }
}

private struct AppDetailView: View {
    let module: AppUninstallerModule
    @Bindable var state: AppUninstallerState
    let app: InstalledAppItem

    private var checkedItems: [LeftoverItem] {
        state.selectedAppItems.filter { state.checkedItemIDs.contains($0.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                    .resizable()
                    .frame(width: 40, height: 40)
                Text(app.name)
                    .font(.title3.weight(.semibold))
                Spacer()
                if state.selectedAppIsRunning {
                    Button("Quit App") {
                        module.quitSelectedApp()
                    }
                }
            }
            .padding(16)

            if state.isScanningSelectedApp {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(state.selectedAppItems) { item in
                    LeftoverChecklistRow(
                        item: item,
                        isChecked: Binding(
                            get: { state.checkedItemIDs.contains(item.id) },
                            set: { isOn in
                                if isOn { state.checkedItemIDs.insert(item.id) } else { state.checkedItemIDs.remove(item.id) }
                            }
                        )
                    )
                }
            }

            TrashBar(
                bytes: checkedItems.reduce(0) { $0 + $1.sizeBytes },
                isDisabled: checkedItems.isEmpty || state.isScanningSelectedApp
            ) {
                module.trashCheckedSelectedAppItems()
            }
        }
    }
}

private struct OrphansDetailView: View {
    let module: AppUninstallerModule
    @Bindable var state: AppUninstallerState

    private var checkedOrphans: [LeftoverItem] {
        state.orphanedItems.filter { state.checkedOrphanIDs.contains($0.id) }
    }

    var body: some View {
        if state.isScanningOrphans {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.orphanedItems.isEmpty {
            ContentUnavailableView("No Leftovers Found", systemImage: "checkmark.circle")
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text("Leftovers from Removed Apps")
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Button(state.checkedOrphanIDs.count == state.orphanedItems.count ? "Deselect All" : "Select All") {
                        if state.checkedOrphanIDs.count == state.orphanedItems.count {
                            state.checkedOrphanIDs.removeAll()
                        } else {
                            state.checkedOrphanIDs = Set(state.orphanedItems.map(\.id))
                        }
                    }
                    Button("Rescan") {
                        module.scanOrphanedLeftovers()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)

                Text("Rig could not find the apps these belong to. Check each item: containers and support folders can hold documents and data.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)

                List(state.orphanedItems) { item in
                    LeftoverChecklistRow(
                        item: item,
                        isChecked: Binding(
                            get: { state.checkedOrphanIDs.contains(item.id) },
                            set: { isOn in
                                if isOn { state.checkedOrphanIDs.insert(item.id) } else { state.checkedOrphanIDs.remove(item.id) }
                            }
                        )
                    )
                }

                TrashBar(
                    bytes: checkedOrphans.reduce(0) { $0 + $1.sizeBytes },
                    isDisabled: checkedOrphans.isEmpty
                ) {
                    module.trashCheckedOrphans()
                }
            }
        }
    }
}

private struct TrashBar: View {
    let bytes: UInt64
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            // Not the default button: Return must never trash files.
            Button("Move to Trash", action: action)
                .buttonStyle(.borderedProminent)
                .disabled(isDisabled)
        }
        .padding(16)
    }
}

private struct LeftoverChecklistRow: View {
    let item: LeftoverItem
    @Binding var isChecked: Bool

    var body: some View {
        Toggle(isOn: $isChecked) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(item.displayName)
                            .lineLimit(1)
                        if item.confidence == .estimated && !item.isAppBundle {
                            Text("Estimated")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: .capsule)
                                .help("Matched by name or a longer bundle ID, so it may belong to another app")
                        }
                    }
                    Text(item.mayHoldUserData && !item.isAppBundle ? String(localized: "\(item.category) · may hold documents and data") : item.category)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(item.sizeBytes), countStyle: .file))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
        .contextMenu {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
        }
    }
}
