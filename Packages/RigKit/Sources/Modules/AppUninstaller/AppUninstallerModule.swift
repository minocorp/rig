import AppKit
import CoreKit
import CoreUI
import Observation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Models (100% Sendable)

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

    public init(
        url: URL,
        category: String,
        displayName: String,
        relativePath: String,
        sizeBytes: UInt64,
        isAppBundle: Bool = false,
        derivedBundleID: String? = nil
    ) {
        self.url = url
        self.category = category
        self.displayName = displayName
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
        self.isAppBundle = isAppBundle
        self.derivedBundleID = derivedBundleID
    }
}

public struct SmartDeleteSession: Identifiable, Sendable {
    public let id = UUID()
    public let appName: String
    public let appPath: String
    public let bundleIdentifier: String?
    public let leftovers: [LeftoverItem]
}

public struct TrashOperationSummary: Sendable {
    public let trashedCount: Int
    public let freedBytes: UInt64
    public let failedPaths: [String]
}

// MARK: - Background Scanner Engine

private enum AppLeftoverScanner {
    struct ScanLocation: Sendable {
        let category: String
        let relativeDirectory: String
        let allowAppNameMatch: Bool
    }

    static let allLocations: [ScanLocation] = [
        ScanLocation(category: "Application Support", relativeDirectory: "Library/Application Support", allowAppNameMatch: true),
        ScanLocation(category: "Caches", relativeDirectory: "Library/Caches", allowAppNameMatch: true),
        ScanLocation(category: "Preferences", relativeDirectory: "Library/Preferences", allowAppNameMatch: true),
        ScanLocation(category: "Containers", relativeDirectory: "Library/Containers", allowAppNameMatch: false),
        ScanLocation(category: "Group Containers", relativeDirectory: "Library/Group Containers", allowAppNameMatch: false),
        ScanLocation(category: "Saved State", relativeDirectory: "Library/Saved Application State", allowAppNameMatch: false),
        ScanLocation(category: "Logs", relativeDirectory: "Library/Logs", allowAppNameMatch: true),
        ScanLocation(category: "Launch Agents", relativeDirectory: "Library/LaunchAgents", allowAppNameMatch: false),
        ScanLocation(category: "HTTP Storages", relativeDirectory: "Library/HTTPStorages", allowAppNameMatch: false),
        ScanLocation(category: "WebKit", relativeDirectory: "Library/WebKit", allowAppNameMatch: true),
        ScanLocation(category: "Application Scripts", relativeDirectory: "Library/Application Scripts", allowAppNameMatch: false)
    ]

    static let orphanLocations: [ScanLocation] = [
        ScanLocation(category: "Application Support", relativeDirectory: "Library/Application Support", allowAppNameMatch: false),
        ScanLocation(category: "Caches", relativeDirectory: "Library/Caches", allowAppNameMatch: false),
        ScanLocation(category: "Preferences", relativeDirectory: "Library/Preferences", allowAppNameMatch: false),
        ScanLocation(category: "Containers", relativeDirectory: "Library/Containers", allowAppNameMatch: false),
        ScanLocation(category: "Saved State", relativeDirectory: "Library/Saved Application State", allowAppNameMatch: false)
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
                // Do not list Rig itself as an uninstall target to prevent self-deletion mistakes
                if meta.bundleIdentifier == RigXPCServiceName.appBundleID { continue }
                apps.append(meta)
            }
        }

        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return apps
    }

    static func scanLeftovers(appName: String, bundleIdentifier: String?, appURL: URL? = nil) -> [LeftoverItem] {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let normalizedBundleID = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Guard against scanning Apple system bundles or Rig itself
        if let bid = normalizedBundleID {
            if bid.hasPrefix("com.apple.") || bid == RigXPCServiceName.appBundleID.lowercased() {
                return []
            }
        }

        let cleanAppName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerAppName = cleanAppName.lowercased()
        let allowNameMatch = cleanAppName.count >= 4 && !genericAppNames.contains(lowerAppName)

        // Also match bundle filename stem if different from CFBundleName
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

                // Never touch Apple or Rig files
                if lowerEntry.hasPrefix("com.apple.") || lowerEntry.contains(RigXPCServiceName.appBundleID.lowercased()) {
                    continue
                }

                var matched = false

                if let bid = normalizedBundleID, bid.count >= 4 {
                    if matchesBundleID(entryNameLower: lowerEntry, bundleIDLower: bid, category: loc.category) {
                        matched = true
                    }
                }

                if !matched && loc.allowAppNameMatch {
                    if allowNameMatch && matchesAppName(entryNameLower: lowerEntry, appNameLower: lowerAppName) {
                        matched = true
                    } else if allowStemMatch, let stem = lowerStem, matchesAppName(entryNameLower: lowerEntry, appNameLower: stem) {
                        matched = true
                    }
                }

                if matched {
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
                        derivedBundleID: normalizedBundleID
                    ))
                }
            }
        }

        results.sort { $0.sizeBytes > $1.sizeBytes }
        return results
    }

    static func scanOrphanedLeftovers(runningBundleIDs: Set<String>) -> [LeftoverItem] {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)

        var installedBundleIDs = Set(runningBundleIDs.map { $0.lowercased() })
        let appRoots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/CoreServices", isDirectory: true)
        ]

        for root in appRoots {
            guard let entries = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for entry in entries where entry.pathExtension.lowercased() == "app" {
                let meta = readAppMetadata(at: entry, computeSize: false)
                if let bid = meta.bundleIdentifier?.lowercased(), !bid.isEmpty {
                    installedBundleIDs.insert(bid)
                }
            }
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

                let candidateID = stripKnownSuffixes(lower)
                // Require at least 3 reverse-DNS segments (e.g. com.vendor.app) to avoid touching broad vendor folders
                let segments = candidateID.split(separator: ".")
                guard segments.count >= 3 else { continue }

                if isOwnedByInstalledApp(candidateID: candidateID, installedBundleIDs: installedBundleIDs) {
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
                    derivedBundleID: candidateID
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

        for item in items {
            guard fm.fileExists(atPath: item.url.path) else { continue }
            do {
                try fm.trashItem(at: item.url, resultingItemURL: nil)
                trashedCount += 1
                freedBytes += item.sizeBytes
            } catch {
                failedPaths.append(item.relativePath)
            }
        }
        return TrashOperationSummary(trashedCount: trashedCount, freedBytes: freedBytes, failedPaths: failedPaths)
    }

    static func directorySizeBytes(at url: URL) -> UInt64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }

        if !isDir.boolValue {
            let vals = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            return UInt64(vals?.totalFileAllocatedSize ?? vals?.fileSize ?? 0)
        }

        guard let deepEnum = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey],
            options: []
        ) else {
            return 0
        }

        var total: UInt64 = 0
        for case let fileURL as URL in deepEnum {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            total += UInt64(vals.totalFileAllocatedSize ?? vals.fileSize ?? 0)
        }
        return total
    }

    private static func matchesBundleID(entryNameLower: String, bundleIDLower: String, category: String) -> Bool {
        if entryNameLower == bundleIDLower { return true }
        if entryNameLower == "\(bundleIDLower).plist" { return true }
        if entryNameLower == "\(bundleIDLower).savedstate" { return true }
        if entryNameLower == "\(bundleIDLower).binarycookies" { return true }
        if entryNameLower.hasPrefix("\(bundleIDLower).") { return true }
        if entryNameLower.hasPrefix("\(bundleIDLower)-") { return true }
        if entryNameLower.hasPrefix("\(bundleIDLower)_") { return true }
        if category == "Group Containers" {
            if entryNameLower.hasSuffix(".\(bundleIDLower)") || entryNameLower.contains(".\(bundleIDLower).") {
                return true
            }
        }
        return false
    }

    private static func matchesAppName(entryNameLower: String, appNameLower: String) -> Bool {
        if entryNameLower == appNameLower { return true }
        if entryNameLower == "\(appNameLower).plist" { return true }
        return false
    }

    private static func stripKnownSuffixes(_ lower: String) -> String {
        let suffixes = [".plist", ".savedstate", ".binarycookies", ".lssfile", ".helper", ".shipit", ".updater", ".agent"]
        var s = lower
        for suffix in suffixes where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count))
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

// MARK: - Observable State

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

    public var lastStatusMessage: String?

    public var filteredApps: [InstalledAppItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return installedApps }
        return installedApps.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || ($0.bundleIdentifier?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }
}

// MARK: - Module

@MainActor
public final class AppUninstallerModule: UtilityModule {
    public let id = RigModuleID.appUninstaller
    public let name = "App Uninstaller"
    public let summary = "SmartDelete Trash watcher, deep interactive app uninstaller, and orphaned Library debris scanner"
    public let category: ModuleCategory = .systemAndBar
    public let symbolName = "trash.slash"
    public let keywords = [
        "uninstall", "appcleaner", "pearcleaner", "trash", "smartdelete",
        "leftovers", "clean", "orphans", "library", "apps"
    ]
    public let requiredPermissions: Set<SystemPermission> = []
    public let optionalPermissions: Set<SystemPermission> = [.fullDiskAccess]
    public let supportsControlCenter = false
    public let defaultControlCenterPinned = false

    public let state = AppUninstallerState()

    private var smartDeleteEnabled: Bool = true
    private var trashDirSource: DispatchSourceFileSystemObject?
    private var trashDirFD: Int32 = -1
    private var trashDebounceWorkItem: DispatchWorkItem?
    private var knownTrashedAppNames: Set<String> = []
    private var recentlyUninstalledAppNames: Set<String> = []

    private let smartDeletePanel = FloatingPanelController<SmartDeleteDialogView>()
    private var sizeCalculationTask: Task<Void, Never>?

    public init() {}

    public func start(context: ModuleContext) async throws {
        loadSettings(from: context.configStore)
        if smartDeleteEnabled {
            startTrashWatcher()
        }
    }

    public func stop() async {
        stopTrashWatcher()
        sizeCalculationTask?.cancel()
        sizeCalculationTask = nil
        smartDeletePanel.hide()
    }

    public func reloadConfig(context: ModuleContext) async {
        let prevEnabled = smartDeleteEnabled
        loadSettings(from: context.configStore)
        if prevEnabled != smartDeleteEnabled {
            if smartDeleteEnabled {
                startTrashWatcher()
            } else {
                stopTrashWatcher()
            }
        }
    }

    private func loadSettings(from store: ConfigStore) {
        smartDeleteEnabled = store.moduleValue(moduleID: id, key: "smartDeleteEnabled")?.boolValue ?? true
    }

    // MARK: - SmartDelete ~/.Trash Watcher

    private var trashDirectoryURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent(".Trash", isDirectory: true)
    }

    private func startTrashWatcher() {
        stopTrashWatcher()
        let trashURL = trashDirectoryURL
        knownTrashedAppNames = currentTrashedAppNames()

        let fd = open(trashURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        trashDirFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .extend],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleTrashInspection()
            }
        }
        source.setCancelHandler { [fd] in
            close(fd)
        }
        trashDirSource = source
        source.resume()
    }

    private func stopTrashWatcher() {
        trashDebounceWorkItem?.cancel()
        trashDebounceWorkItem = nil
        trashDirSource?.cancel()
        trashDirSource = nil
        trashDirFD = -1
    }

    private func currentTrashedAppNames() -> Set<String> {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: trashDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return Set(contents.filter { $0.pathExtension.lowercased() == "app" }.map { $0.lastPathComponent })
    }

    private func scheduleTrashInspection() {
        trashDebounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.inspectTrashChanges()
            }
        }
        trashDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func inspectTrashChanges() {
        let current = currentTrashedAppNames()
        let newlyTrashed = current.subtracting(knownTrashedAppNames)
        knownTrashedAppNames = current

        guard smartDeleteEnabled, !newlyTrashed.isEmpty else { return }

        for appFileName in newlyTrashed.sorted() {
            if recentlyUninstalledAppNames.contains(appFileName) {
                continue
            }
            let trashedAppURL = trashDirectoryURL.appendingPathComponent(appFileName)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let result: (InstalledAppItem, [LeftoverItem]) = await Task.detached(priority: .userInitiated) {
                    let meta = AppLeftoverScanner.readAppMetadata(at: trashedAppURL, computeSize: false)
                    let leftovers = AppLeftoverScanner.scanLeftovers(
                        appName: meta.name,
                        bundleIdentifier: meta.bundleIdentifier,
                        appURL: trashedAppURL
                    )
                    return (meta, leftovers)
                }.value

                let (meta, leftovers) = result
                guard !leftovers.isEmpty else { return }
                let session = SmartDeleteSession(
                    appName: meta.name,
                    appPath: trashedAppURL.path,
                    bundleIdentifier: meta.bundleIdentifier,
                    leftovers: leftovers
                )
                self.presentSmartDeleteDialog(session: session)
            }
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
                Task { @MainActor in
                    let summary = await Task.detached(priority: .userInitiated) {
                        AppLeftoverScanner.moveItemsToTrash(selectedItems)
                    }.value
                    let bytesStr = ByteCountFormatter.string(fromByteCount: Int64(summary.freedBytes), countStyle: .file)
                    HUDController.shared.show(
                        symbol: "trash",
                        title: "Moved \(summary.trashedCount) Leftover\(summary.trashedCount == 1 ? "" : "s") to Trash",
                        subtitle: bytesStr,
                        duration: 2.0
                    )
                }
            }
        )
        let size = NSSize(width: 480, height: 420)
        smartDeletePanel.showCentered(content: view, size: size, autoDismiss: false, becomeKey: true)
    }

    // MARK: - Interactive Uninstaller Actions

    public func refreshInstalledApps() {
        state.isLoadingApps = true
        sizeCalculationTask?.cancel()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let apps = await Task.detached(priority: .userInitiated) {
                AppLeftoverScanner.discoverInstalledApps()
            }.value
            self.state.installedApps = apps
            self.state.isLoadingApps = false

            // Compute bundle sizes asynchronously in the background so the list renders immediately
            self.sizeCalculationTask = Task { @MainActor [weak self] in
                for app in apps {
                    if Task.isCancelled { return }
                    let url = app.url
                    let bytes = await Task.detached(priority: .utility) {
                        AppLeftoverScanner.directorySizeBytes(at: url)
                    }.value
                    if Task.isCancelled { return }
                    if let idx = self?.state.installedApps.firstIndex(where: { $0.id == app.id }) {
                        self?.state.installedApps[idx].sizeBytes = bytes
                    }
                }
            }
        }
    }

    public func selectAppForInspection(_ app: InstalledAppItem) {
        state.selectedApp = app
        state.isScanningSelectedApp = true
        state.selectedAppItems = []
        state.checkedItemIDs = []
        state.lastStatusMessage = nil

        if let bid = app.bundleIdentifier {
            state.selectedAppIsRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bid).isEmpty
        } else {
            state.selectedAppIsRunning = false
        }

        let appURL = app.url
        let appName = app.name
        let bundleID = app.bundleIdentifier

        Task { @MainActor [weak self] in
            guard let self else { return }
            let items: [LeftoverItem] = await Task.detached(priority: .userInitiated) {
                let appSize = AppLeftoverScanner.directorySizeBytes(at: appURL)
                let appItem = LeftoverItem(
                    url: appURL,
                    category: "Application",
                    displayName: appURL.lastPathComponent,
                    relativePath: appURL.path,
                    sizeBytes: appSize,
                    isAppBundle: true,
                    derivedBundleID: bundleID
                )
                let leftovers = AppLeftoverScanner.scanLeftovers(
                    appName: appName,
                    bundleIdentifier: bundleID,
                    appURL: appURL
                )
                return [appItem] + leftovers
            }.value

            guard self.state.selectedApp?.id == app.id else { return }
            self.state.selectedAppItems = items
            self.state.checkedItemIDs = Set(items.map(\.id))
            self.state.isScanningSelectedApp = false
        }
    }

    public func inspectDroppedApp(at url: URL) {
        guard url.pathExtension.lowercased() == "app" else {
            state.lastStatusMessage = "Drop an .app bundle to inspect its leftover files."
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let meta = await Task.detached(priority: .userInitiated) {
                AppLeftoverScanner.readAppMetadata(at: url, computeSize: true)
            }.value
            if meta.bundleIdentifier == RigXPCServiceName.appBundleID {
                self.state.lastStatusMessage = "Rig cannot uninstall itself while running."
                return
            }
            self.selectAppForInspection(meta)
        }
    }

    public func quitSelectedApp() {
        guard let bid = state.selectedApp?.bundleIdentifier else { return }
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
            running.terminate()
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, let currentBID = self.state.selectedApp?.bundleIdentifier else { return }
            self.state.selectedAppIsRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: currentBID).isEmpty
        }
    }

    public func trashCheckedSelectedAppItems() {
        let targets = state.selectedAppItems.filter { state.checkedItemIDs.contains($0.id) }
        guard !targets.isEmpty else { return }

        // Prevent SmartDelete from double-prompting when Rig itself trashes the .app bundle
        let trashedAppFileNames = targets.filter(\.isAppBundle).map { $0.url.lastPathComponent }
        for name in trashedAppFileNames {
            recentlyUninstalledAppNames.insert(name)
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let summary = await Task.detached(priority: .userInitiated) {
                AppLeftoverScanner.moveItemsToTrash(targets)
            }.value

            let bytesStr = ByteCountFormatter.string(fromByteCount: Int64(summary.freedBytes), countStyle: .file)
            if summary.failedPaths.isEmpty {
                self.state.lastStatusMessage = "Moved \(summary.trashedCount) item\(summary.trashedCount == 1 ? "" : "s") (\(bytesStr)) to Trash."
            } else {
                self.state.lastStatusMessage = "Moved \(summary.trashedCount) items (\(bytesStr)) to Trash. \(summary.failedPaths.count) item(s) could not be moved (grant Full Disk Access if protected)."
            }

            HUDController.shared.show(
                symbol: "trash",
                title: "Moved \(summary.trashedCount) Items to Trash",
                subtitle: bytesStr,
                duration: 2.0
            )

            self.state.selectedApp = nil
            self.state.selectedAppItems = []
            self.state.checkedItemIDs = []
            self.refreshInstalledApps()

            // Clear SmartDelete suppression guard after debounce window passes
            try? await Task.sleep(for: .seconds(3))
            for name in trashedAppFileNames {
                self.recentlyUninstalledAppNames.remove(name)
            }
        }
    }

    // MARK: - Orphaned Leftovers Actions

    public func scanOrphanedLeftovers() {
        state.isScanningOrphans = true
        state.lastStatusMessage = nil
        let runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))

        Task { @MainActor [weak self] in
            guard let self else { return }
            let found = await Task.detached(priority: .userInitiated) {
                AppLeftoverScanner.scanOrphanedLeftovers(runningBundleIDs: runningIDs)
            }.value
            self.state.orphanedItems = found
            self.state.checkedOrphanIDs = []
            self.state.isScanningOrphans = false
            self.state.hasScannedOrphans = true
        }
    }

    public func trashCheckedOrphans() {
        let targets = state.orphanedItems.filter { state.checkedOrphanIDs.contains($0.id) }
        guard !targets.isEmpty else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let summary = await Task.detached(priority: .userInitiated) {
                AppLeftoverScanner.moveItemsToTrash(targets)
            }.value

            let trashedSet = Set(targets.map(\.id))
            let failedSet = Set(summary.failedPaths)
            self.state.orphanedItems.removeAll { trashedSet.contains($0.id) && !failedSet.contains($0.relativePath) }
            self.state.checkedOrphanIDs.subtract(trashedSet)

            let bytesStr = ByteCountFormatter.string(fromByteCount: Int64(summary.freedBytes), countStyle: .file)
            self.state.lastStatusMessage = "Moved \(summary.trashedCount) orphaned item\(summary.trashedCount == 1 ? "" : "s") (\(bytesStr)) to Trash."
            HUDController.shared.show(
                symbol: "trash",
                title: "Cleaned \(summary.trashedCount) Orphans",
                subtitle: bytesStr,
                duration: 2.0
            )
        }
    }

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(AppUninstallerSettingsView(module: self, state: state, context: context))
    }
}

// MARK: - SmartDelete Floating Confirmation Dialog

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
        self._checkedIDs = State(initialValue: Set(session.leftovers.map(\.id)))
    }

    private var selectedItems: [LeftoverItem] {
        session.leftovers.filter { checkedIDs.contains($0.id) }
    }

    private var selectedBytes: UInt64 {
        selectedItems.reduce(0) { $0 + $1.sizeBytes }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: session.appPath))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(session.appName) was moved to Trash")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text("Found \(session.leftovers.count) leftover item\(session.leftovers.count == 1 ? "" : "s")\(session.bundleIdentifier.map { " • \($0)" } ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()
            }
            .padding(16)

            Divider()

            // Selection Bar
            HStack {
                Button(checkedIDs.count == session.leftovers.count ? "Deselect All" : "Select All") {
                    if checkedIDs.count == session.leftovers.count {
                        checkedIDs.removeAll()
                    } else {
                        checkedIDs = Set(session.leftovers.map(\.id))
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption)

                Spacer()

                Text("Selected: \(ByteCountFormatter.string(fromByteCount: Int64(selectedBytes), countStyle: .file))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.03))

            Divider()

            // Leftovers Checklist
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

            // Footer Buttons
            HStack {
                Text("Files are safely moved to Trash.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Keep Files") {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Move Selected to Trash") {
                    onTrashSelected(selectedItems)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(selectedItems.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.75)
        )
    }
}

// MARK: - Settings View

private struct AppUninstallerSettingsView: View {
    let module: AppUninstallerModule
    @Bindable var state: AppUninstallerState
    let context: ModuleContext

    @State private var activeTab: UninstallerTab = .installed
    @State private var isDropTargeted: Bool = false

    enum UninstallerTab: String, CaseIterable, Identifiable {
        case installed = "Installed Apps"
        case orphans = "Orphaned Leftovers"
        var id: String { rawValue }
    }

    private var smartDeleteEnabled: Bool {
        context.configStore.moduleValue(moduleID: RigModuleID.appUninstaller, key: "smartDeleteEnabled")?.boolValue ?? true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // SmartDelete & FDA Permissions
            GroupedSection("SmartDelete") {
                SettingsRow(
                    "Watch ~/.Trash for deleted apps",
                    subtitle: "Automatically detects when you drag an app to Trash and offers to remove its Library leftovers."
                ) {
                    Toggle("", isOn: Binding(
                        get: { smartDeleteEnabled },
                        set: { context.configStore.setModuleValue(moduleID: RigModuleID.appUninstaller, key: "smartDeleteEnabled", value: .bool($0)) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow(
                    "Full Disk Access (Optional)",
                    subtitle: "Allows scanning protected Library containers for deeper leftover cleanup."
                ) {
                    if context.permissionCenter.fullDiskAccessGranted {
                        StatusBadge("Granted", color: .green)
                    } else {
                        Button("Open Settings") {
                            context.permissionCenter.request(.fullDiskAccess)
                        }
                        .controlSize(.small)
                    }
                }
            }

            if let message = state.lastStatusMessage {
                GroupedSection {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(message)
                            .font(.caption)
                        Spacer()
                        Button {
                            state.lastStatusMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                }
            }

            // Mode Picker
            Picker("", selection: $activeTab) {
                ForEach(UninstallerTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if activeTab == .installed {
                installedAppsSection
            } else {
                orphanedLeftoversSection
            }
        }
        .onAppear {
            if state.installedApps.isEmpty && !state.isLoadingApps {
                module.refreshInstalledApps()
            }
        }
    }

    // MARK: Installed Apps & Drag-Drop Inspector

    @ViewBuilder
    private var installedAppsSection: some View {
        // Drag-and-Drop .app Zone
        HStack(spacing: 10) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.title3)
                .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Drop any .app bundle here to inspect leftovers")
                    .font(.callout.weight(.medium))
                Text("Or pick an installed app below. Everything is moved safely to Trash.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.7),
                    style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1, dash: [5, 3])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
                return false
            }
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                guard let data else { return }
                let resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    ?? String(data: data, encoding: .utf8)
                        .flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                guard let url = resolvedURL else { return }
                Task { @MainActor in
                    module.inspectDroppedApp(at: url)
                }
            }
            return true
        }

        // Selected App Inspector (when an app is selected)
        if let app = state.selectedApp {
            selectedAppInspector(app: app)
        }

        // Installed Applications List
        GroupedSection("Installed Applications") {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Filter installed apps...", text: $state.searchQuery)
                    .textFieldStyle(.plain)
                if !state.searchQuery.isEmpty {
                    Button {
                        state.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    module.refreshInstalledApps()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh Applications")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if state.isLoadingApps {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Scanning /Applications and ~/Applications…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else if state.filteredApps.isEmpty {
                Text("No matching applications found.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(state.filteredApps) { app in
                            let isSelected = state.selectedApp?.id == app.id
                            HStack(spacing: 10) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 26, height: 26)

                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(app.name)
                                            .font(.callout.weight(.medium))
                                            .lineLimit(1)
                                        if !app.version.isEmpty {
                                            Text("v\(app.version)")
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    if let bid = app.bundleIdentifier {
                                        Text(bid)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer()

                                if let bytes = app.sizeBytes {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("…")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }

                                Button("Inspect") {
                                    module.selectAppForInspection(app)
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                module.selectAppForInspection(app)
                            }
                            InsetDivider()
                        }
                    }
                }
                .frame(height: 260)
            }
        }
    }

    private func selectedAppInspector(app: InstalledAppItem) -> some View {
        let checkedItems = state.selectedAppItems.filter { state.checkedItemIDs.contains($0.id) }
        let checkedBytes = checkedItems.reduce(UInt64(0)) { $0 + $1.sizeBytes }

        return GroupedSection("Uninstall \(app.name)") {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name)
                        .font(.callout.weight(.semibold))
                    Text(app.bundleIdentifier ?? app.url.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if state.selectedAppIsRunning {
                    StatusBadge("Running", color: .orange)
                    Button("Quit App") {
                        module.quitSelectedApp()
                    }
                    .controlSize(.small)
                }

                Button("Close") {
                    state.selectedApp = nil
                    state.selectedAppItems = []
                    state.checkedItemIDs = []
                }
                .controlSize(.small)
            }
            .padding(12)

            Divider()

            if state.isScanningSelectedApp {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Scanning Library locations for associated files…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(state.selectedAppItems) { item in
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
                    .padding(8)
                }
                .frame(maxHeight: 200)

                Divider()

                HStack {
                    Text("\(checkedItems.count) of \(state.selectedAppItems.count) selected • \(ByteCountFormatter.string(fromByteCount: Int64(checkedBytes), countStyle: .file))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Move Selected to Trash") {
                        module.trashCheckedSelectedAppItems()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                    .disabled(checkedItems.isEmpty)
                }
                .padding(10)
            }
        }
    }

    // MARK: Orphaned Leftovers Scanner

    @ViewBuilder
    private var orphanedLeftoversSection: some View {
        let checkedOrphans = state.orphanedItems.filter { state.checkedOrphanIDs.contains($0.id) }
        let checkedBytes = checkedOrphans.reduce(UInt64(0)) { $0 + $1.sizeBytes }
        let totalBytes = state.orphanedItems.reduce(UInt64(0)) { $0 + $1.sizeBytes }

        GroupedSection("Orphaned App Leftovers") {
            SettingsRow(
                "Scan ~/Library for old app debris",
                subtitle: "Finds reverse-DNS folders (com.*, org.*, io.*, ai.*) whose parent app is no longer installed, excluding com.apple.*."
            ) {
                Button(state.isScanningOrphans ? "Scanning…" : (state.hasScannedOrphans ? "Rescan" : "Scan Now")) {
                    module.scanOrphanedLeftovers()
                }
                .controlSize(.small)
                .disabled(state.isScanningOrphans)
            }

            if state.isScanningOrphans {
                Divider()
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Comparing ~/Library entries against installed applications…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else if state.hasScannedOrphans {
                Divider()

                if state.orphanedItems.isEmpty {
                    Text("No orphaned app leftovers detected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                } else {
                    HStack {
                        Button(state.checkedOrphanIDs.count == state.orphanedItems.count ? "Deselect All" : "Select All") {
                            if state.checkedOrphanIDs.count == state.orphanedItems.count {
                                state.checkedOrphanIDs.removeAll()
                            } else {
                                state.checkedOrphanIDs = Set(state.orphanedItems.map(\.id))
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)

                        Spacer()

                        Text("\(state.orphanedItems.count) items • Total \(ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.03))

                    Divider()

                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(state.orphanedItems) { item in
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
                        }
                        .padding(8)
                    }
                    .frame(height: 240)

                    Divider()

                    HStack {
                        Text("Selected: \(checkedOrphans.count) (\(ByteCountFormatter.string(fromByteCount: Int64(checkedBytes), countStyle: .file)))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Move Selected to Trash") {
                            module.trashCheckedOrphans()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                        .disabled(checkedOrphans.isEmpty)
                    }
                    .padding(10)
                }
            }
        }
    }
}

// MARK: - Shared Checklist Row

private struct LeftoverChecklistRow: View {
    let item: LeftoverItem
    @Binding var isChecked: Bool

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: $isChecked)
                .labelsHidden()
                .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.displayName)
                        .font(.caption.weight(item.isAppBundle ? .semibold : .medium))
                        .lineLimit(1)
                    StatusBadge(item.category, color: item.isAppBundle ? .red : .secondary)
                }
                Text(item.relativePath)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Text(ByteCountFormatter.string(fromByteCount: Int64(item.sizeBytes), countStyle: .file))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Reveal in Finder")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isChecked ? Color.primary.opacity(0.035) : Color.clear)
        )
    }
}
