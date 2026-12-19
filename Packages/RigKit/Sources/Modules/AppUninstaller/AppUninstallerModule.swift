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
    public let leftovers: [LeftoverItem]
}

public struct TrashOperationSummary: Sendable {
    public let trashedCount: Int
    public let freedBytes: UInt64
    public let failedPaths: [String]
}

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

        if let bid = normalizedBundleID {
            if bid.hasPrefix("com.apple.") || bid == RigXPCServiceName.appBundleID.lowercased() {
                return []
            }
        }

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

    private var smartDeleteEnabled: Bool = true
    private var trashDirSource: DispatchSourceFileSystemObject?
    private var trashDirFD: Int32 = -1
    private var trashDebounceWorkItem: DispatchWorkItem?
    private var knownTrashedAppNames: Set<String> = []
    private var recentlyUninstalledAppNames: Set<String> = []

    private let smartDeletePanel = FloatingPanelController<SmartDeleteDialogView>()
    private var sizeCalculationTask: Task<Void, Never>?
    private var window: NSWindow?
    private weak var context: ModuleContext?

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        let context = rt.context
        self.context = context
        loadSettings(from: context.configStore)
        context.hotkeyRegistry.bindCarbonAction(id: Self.openActionID) { [weak self] in
            self?.showWindow()
        }
        if smartDeleteEnabled {
            startTrashWatcher()
        }
    }

    public func willStop(_ rt: ModuleRuntime) async {
        stopTrashWatcher()
        sizeCalculationTask?.cancel()
        sizeCalculationTask = nil
        smartDeletePanel.hide()
        context?.hotkeyRegistry.unbindCarbonAction(id: Self.openActionID)
        window?.close()
        window = nil
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        let context = rt.context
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
                        title: "Moved \(summary.trashedCount) Item\(summary.trashedCount == 1 ? "" : "s") to Trash",
                        subtitle: bytesStr,
                        duration: 2.0
                    )
                }
            }
        )
        let size = NSSize(width: 460, height: 400)
        smartDeletePanel.showCentered(content: view, size: size, autoDismiss: false, becomeKey: true)
    }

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
            HUDController.shared.show(symbol: "questionmark.app", title: "Drop an App")
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let meta = await Task.detached(priority: .userInitiated) {
                AppLeftoverScanner.readAppMetadata(at: url, computeSize: true)
            }.value
            if meta.bundleIdentifier == RigXPCServiceName.appBundleID {
                HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Rig Can't Remove Itself")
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
            HUDController.shared.show(
                symbol: "trash",
                title: "Moved \(summary.trashedCount) Items to Trash",
                subtitle: summary.failedPaths.isEmpty ? bytesStr : "\(summary.failedPaths.count) could not be moved",
                duration: 2.0
            )

            self.state.selectedApp = nil
            self.state.selectedAppItems = []
            self.state.checkedItemIDs = []
            self.refreshInstalledApps()

            try? await Task.sleep(for: .seconds(3))
            for name in trashedAppFileNames {
                self.recentlyUninstalledAppNames.remove(name)
            }
        }
    }

    public func scanOrphanedLeftovers() {
        state.isScanningOrphans = true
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
            HUDController.shared.show(
                symbol: "trash",
                title: "Moved \(summary.trashedCount) Items to Trash",
                subtitle: bytesStr,
                duration: 2.0
            )
        }
    }

    public func showWindow() {
        if window == nil {
            let controller = NSHostingController(rootView: AppUninstallerWindowView(module: self, state: state))
            let newWindow = NSWindow(contentViewController: controller)
            newWindow.title = "App Uninstaller"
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
        AnyView(AppUninstallerSettingsView(context: context))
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
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: session.appPath))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(session.appName) was moved to Trash")
                        .font(.headline)
                        .lineLimit(1)
                    Text("\(session.leftovers.count) leftover item\(session.leftovers.count == 1 ? "" : "s") found")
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

                Button("Move to Trash") {
                    onTrashSelected(selectedItems)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedItems.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelSurface()
    }
}

private struct AppUninstallerSettingsView: View {
    let context: ModuleContext

    private var smartDeleteEnabled: Bool {
        context.configStore.moduleValue(moduleID: RigModuleID.appUninstaller, key: "smartDeleteEnabled")?.boolValue ?? true
    }

    var body: some View {
        Section {
            SettingsToggle("Offer to remove leftovers when apps are trashed", isOn: Binding(
                get: { smartDeleteEnabled },
                set: { context.configStore.setModuleValue(moduleID: RigModuleID.appUninstaller, key: "smartDeleteEnabled", value: .bool($0)) }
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
                .padding(16)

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
            Button("Move to Trash", action: action)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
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
                    Text(item.displayName)
                        .lineLimit(1)
                    Text(item.category)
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
