import AppKit
import Carbon
import CoreGraphics
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers
import CoreKit
import CoreUI

// MARK: - Config & Data Models

public struct ClipboardConfig: Codable, Equatable, Sendable {
    public var maxHistoryCount: Int
    public var purePasteEnabled: Bool
    public var stripTrackingParameters: Bool
    public var autoPasteEnabled: Bool
    public var excludedBundleIDs: [String]

    public static let defaultExcludedBundleIDs: [String] = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.dashlane.Dashlane"
    ]

    public init(
        maxHistoryCount: Int = 200,
        purePasteEnabled: Bool = false,
        stripTrackingParameters: Bool = true,
        autoPasteEnabled: Bool = true,
        excludedBundleIDs: [String] = ClipboardConfig.defaultExcludedBundleIDs
    ) {
        self.maxHistoryCount = maxHistoryCount
        self.purePasteEnabled = purePasteEnabled
        self.stripTrackingParameters = stripTrackingParameters
        self.autoPasteEnabled = autoPasteEnabled
        self.excludedBundleIDs = excludedBundleIDs
    }
}

public enum ClipboardItemKind: String, Codable, Sendable, Equatable {
    case text
    case url
    case color
    case image
    case files
}

public enum ClipboardFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case pinned
    case images
    case files

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .pinned: return "Pinned"
        case .images: return "Images"
        case .files: return "Files"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: return "tray.full"
        case .pinned: return "pin.fill"
        case .images: return "photo"
        case .files: return "doc"
        }
    }

    public var next: ClipboardFilter {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .all }
        return all[(idx + 1) % all.count]
    }
}

public struct ClipboardItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var kind: ClipboardItemKind
    public var contentHash: String
    public var text: String?
    public var colorHex: String?
    public var imageBlobFilename: String?
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var imageByteCount: Int?
    public var filePaths: [String]?
    public var sourceBundleID: String?
    public var sourceAppName: String?
    public var copiedAt: Date
    public var isPinned: Bool

    public init(
        id: UUID = UUID(),
        kind: ClipboardItemKind,
        contentHash: String,
        text: String? = nil,
        colorHex: String? = nil,
        imageBlobFilename: String? = nil,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        imageByteCount: Int? = nil,
        filePaths: [String]? = nil,
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        copiedAt: Date = Date(),
        isPinned: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.contentHash = contentHash
        self.text = text
        self.colorHex = colorHex
        self.imageBlobFilename = imageBlobFilename
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.imageByteCount = imageByteCount
        self.filePaths = filePaths
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.copiedAt = copiedAt
        self.isPinned = isPinned
    }

    public var listTitle: String {
        switch kind {
        case .text, .url:
            let raw = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let singleLine = raw.replacingOccurrences(of: "\n", with: " ↵ ")
            return singleLine.isEmpty ? "(Whitespace)" : String(singleLine.prefix(160))
        case .color:
            return colorHex ?? text ?? "#000000"
        case .image:
            let dims = (imageWidth != nil && imageHeight != nil) ? "\(imageWidth!) × \(imageHeight!) px" : "Image"
            return "Image · \(dims)"
        case .files:
            let paths = filePaths ?? []
            if paths.count == 1, let first = paths.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            if let first = paths.first {
                return "\(URL(fileURLWithPath: first).lastPathComponent) +\(paths.count - 1) more"
            }
            return "Files"
        }
    }

    public var plainTextRepresentation: String? {
        switch kind {
        case .text, .url, .color:
            return text ?? colorHex
        case .files:
            return filePaths?.joined(separator: "\n")
        case .image:
            return nil
        }
    }

    public func matches(query: String, filter: ClipboardFilter) -> Bool {
        switch filter {
        case .all: break
        case .pinned:
            guard isPinned else { return false }
        case .images:
            guard kind == .image else { return false }
        case .files:
            guard kind == .files else { return false }
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let needle = trimmed.lowercased()

        if let t = text, t.lowercased().contains(needle) { return true }
        if let hex = colorHex, hex.lowercased().contains(needle) { return true }
        if let app = sourceAppName, app.lowercased().contains(needle) { return true }
        if let paths = filePaths, paths.contains(where: { $0.lowercased().contains(needle) }) { return true }
        if kind == .image, "image screenshot png".contains(needle) { return true }
        return false
    }
}

// MARK: - URL Tracking Parameter Stripper & Color Detector

public enum URLTrackingStripper {
    private static let exactBlockedParams: Set<String> = [
        "fbclid", "gclid", "gbraid", "wbraid", "dclid", "msclkid", "twclid",
        "mc_cid", "mc_eid", "igshid", "igsh", "si", "ref_src", "ref_url",
        "yclid", "_hsenc", "_hsmi", "mkt_tok", "vero_id", "oly_enc_id",
        "oly_anon_id", "s_cid", "spm", "scid", "ck_subscriber_id",
        "rb_clickid", "wickedid", "epik", "pp", "feature"
    ]

    public static func stripTrackingIfURL(_ input: String) -> (cleaned: String, changed: Bool) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("\n"), !trimmed.contains(" "),
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.host != nil else {
            return (input, false)
        }

        guard let queryItems = components.queryItems, !queryItems.isEmpty else {
            return (input, false)
        }

        let filtered = queryItems.filter { item in
            let lower = item.name.lowercased()
            if lower.hasPrefix("utm_") { return false }
            if exactBlockedParams.contains(lower) { return false }
            return true
        }

        guard filtered.count != queryItems.count else {
            return (input, false)
        }

        components.queryItems = filtered.isEmpty ? nil : filtered
        guard let result = components.string else {
            return (input, false)
        }
        return (result, result != trimmed)
    }

    public static func isWebURL(_ input: String) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("\n"), !trimmed.contains(" "),
              let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = comps.host, !host.isEmpty else {
            return false
        }
        return true
    }

    public static func detectHexColor(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let hexPart = String(trimmed.dropFirst())
        guard hexPart.count == 3 || hexPart.count == 6 || hexPart.count == 8 else { return nil }
        let isHex = hexPart.allSatisfy { $0.isHexDigit }
        guard isHex else { return nil }
        if hexPart.count == 3 {
            let expanded = hexPart.map { "\($0)\($0)" }.joined().uppercased()
            return "#\(expanded)"
        }
        return "#\(hexPart.uppercased())"
    }

    public static func parseColor(_ hex: String) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8)? {
        let cleaned = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard cleaned.count == 6 || cleaned.count == 8,
              let val = UInt64(cleaned, radix: 16) else { return nil }
        if cleaned.count == 6 {
            return (UInt8((val >> 16) & 0xFF), UInt8((val >> 8) & 0xFF), UInt8(val & 0xFF), 255)
        } else {
            return (UInt8((val >> 24) & 0xFF), UInt8((val >> 16) & 0xFF), UInt8((val >> 8) & 0xFF), UInt8(val & 0xFF))
        }
    }
}

// MARK: - Disk-Backed Clipboard Store

@MainActor
@Observable
public final class ClipboardStore {
    public private(set) var items: [ClipboardItem] = []

    public let baseDirectory: URL
    public let blobsDirectory: URL
    public let historyFileURL: URL

    private let thumbnailCache = NSCache<NSString, NSImage>()
    private let appIconCache = NSCache<NSString, NSImage>()
    private var saveWorkItem: DispatchWorkItem?

    public init() {
        let appSupport = ConfigStore.defaultConfigDirectory()
        self.baseDirectory = appSupport.appendingPathComponent("clipboard", isDirectory: true)
        self.blobsDirectory = baseDirectory.appendingPathComponent("blobs", isDirectory: true)
        self.historyFileURL = baseDirectory.appendingPathComponent("history.json")

        thumbnailCache.countLimit = 48
        thumbnailCache.totalCostLimit = 24 * 1024 * 1024 // 24 MB cap
        appIconCache.countLimit = 64

        loadFromDisk()
    }

    public func addOrPromote(_ newItem: ClipboardItem, maxHistoryCount: Int) {
        if let existingIdx = items.firstIndex(where: { $0.contentHash == newItem.contentHash && $0.kind == newItem.kind }) {
            var existing = items.remove(at: existingIdx)
            existing.copiedAt = newItem.copiedAt
            existing.sourceBundleID = newItem.sourceBundleID ?? existing.sourceBundleID
            existing.sourceAppName = newItem.sourceAppName ?? existing.sourceAppName
            // Remove duplicate newly-written blob if we kept the original blob filename
            if let dupBlob = newItem.imageBlobFilename, dupBlob != existing.imageBlobFilename {
                deleteBlob(filename: dupBlob)
            }
            items.insert(existing, at: 0)
        } else {
            items.insert(newItem, at: 0)
        }

        enforceLimit(maxHistoryCount: maxHistoryCount)
        scheduleSave()
    }

    public func togglePin(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isPinned.toggle()
        scheduleSave()
    }

    public func delete(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: idx)
        if let blob = removed.imageBlobFilename {
            deleteBlob(filename: blob)
            thumbnailCache.removeObject(forKey: blob as NSString)
        }
        scheduleSave()
    }

    public func clearUnpinned() {
        let toRemove = items.filter { !$0.isPinned }
        for item in toRemove {
            if let blob = item.imageBlobFilename {
                deleteBlob(filename: blob)
                thumbnailCache.removeObject(forKey: blob as NSString)
            }
        }
        items.removeAll { !$0.isPinned }
        scheduleSave()
    }

    public func clearAll() {
        for item in items {
            if let blob = item.imageBlobFilename {
                deleteBlob(filename: blob)
            }
        }
        thumbnailCache.removeAllObjects()
        items.removeAll()
        scheduleSave()
    }

    public func enforceLimit(maxHistoryCount: Int) {
        let limit = max(10, maxHistoryCount)
        var unpinnedSeen = 0
        var kept: [ClipboardItem] = []
        var evictedBlobs: [String] = []

        for item in items {
            if item.isPinned {
                kept.append(item)
            } else if unpinnedSeen < limit {
                unpinnedSeen += 1
                kept.append(item)
            } else if let blob = item.imageBlobFilename {
                evictedBlobs.append(blob)
            }
        }

        if evictedBlobs.count > 0 || kept.count != items.count {
            items = kept
            for blob in evictedBlobs {
                deleteBlob(filename: blob)
                thumbnailCache.removeObject(forKey: blob as NSString)
            }
            scheduleSave()
        }
    }

    public func saveImageBlob(_ pngData: Data) -> String? {
        do {
            try FileManager.default.createDirectory(at: blobsDirectory, withIntermediateDirectories: true)
            let filename = "\(UUID().uuidString).png"
            let url = blobsDirectory.appendingPathComponent(filename)
            try pngData.write(to: url, options: .atomic)
            return filename
        } catch {
            return nil
        }
    }

    public func blobURL(for filename: String) -> URL {
        blobsDirectory.appendingPathComponent(filename)
    }

    public func loadFullImage(for item: ClipboardItem) -> NSImage? {
        guard let filename = item.imageBlobFilename else { return nil }
        let url = blobURL(for: filename)
        return NSImage(contentsOf: url)
    }

    public func thumbnailImage(for item: ClipboardItem, maxPixelSize: Int = 360) -> NSImage? {
        guard let filename = item.imageBlobFilename else { return nil }
        let cacheKey = "\(filename)_\(maxPixelSize)" as NSString
        if let cached = thumbnailCache.object(forKey: cacheKey) {
            return cached
        }
        let url = blobURL(for: filename)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let nsImage = NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
        let cost = cgThumb.width * cgThumb.height * 4
        thumbnailCache.setObject(nsImage, forKey: cacheKey, cost: cost)
        return nsImage
    }

    public func appIcon(forBundleID bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        let key = bundleID as NSString
        if let cached = appIconCache.object(forKey: key) {
            return cached
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        appIconCache.setObject(icon, forKey: key)
        return icon
    }

    public func flushNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        writeHistoryToDisk()
    }

    private func deleteBlob(filename: String) {
        let url = blobURL(for: filename)
        try? FileManager.default.removeItem(at: url)
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.writeHistoryToDisk()
            }
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func writeHistoryToDisk() {
        do {
            try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted]
            let data = try encoder.encode(items)
            try data.write(to: historyFileURL, options: .atomic)
        } catch {
            // Non-fatal persistence error; keep in-memory items intact.
        }
    }

    private func loadFromDisk() {
        guard FileManager.default.fileExists(atPath: historyFileURL.path),
              let data = try? Data(contentsOf: historyFileURL) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([ClipboardItem].self, from: data) {
            items = decoded
            pruneOrphanedBlobs()
        }
    }

    private func pruneOrphanedBlobs() {
        let validBlobs = Set(items.compactMap(\.imageBlobFilename))
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: blobsDirectory.path) else { return }
        for file in files where !validBlobs.contains(file) {
            deleteBlob(filename: file)
        }
    }
}

// MARK: - Popup UI State

@MainActor
@Observable
public final class ClipboardUIState {
    public var config: ClipboardConfig = ClipboardConfig()
    public var searchQuery: String = ""
    public var selectedFilter: ClipboardFilter = .all
    public var selectedItemID: UUID?
    public var isPollingPausedForSleep: Bool = false
    public var totalStrippedCount: Int = 0
}

// MARK: - Clipboard Module

@MainActor
public final class ClipboardModule: UtilityModule {
    public let id = RigModuleID.clipboard
    public let name = "Clipboard & Pure Paste"
    public let summary = "Searchable clipboard history with image previews, pinning, excluded password managers, and Pure Paste formatting & tracker stripping"
    public let category: ModuleCategory = .captureAndClipboard
    public let symbolName = "doc.on.clipboard"
    public let keywords: [String] = [
        "clipboard", "paste", "history", "pure paste", "plain text", "copy", "maccy",
        "utm", "tracking", "strip", "pin", "image", "snippet"
    ]
    public let requiredPermissions: Set<SystemPermission> = []
    public let optionalPermissions: Set<SystemPermission> = [.accessibility]
    public let supportsControlCenter: Bool = true
    public let defaultControlCenterPinned: Bool = false

    public enum ActionID {
        public static let togglePopup = "clipboard.togglePopup"
        public static let pastePlainText = "clipboard.pastePlainText"
    }

    public var defaultHotkeys: [String: HotkeySpec] {
        [
            ActionID.togglePopup: HotkeySpec(keyCode: UInt32(kVK_ANSI_V), modifiers: ["control", "option"]),
            ActionID.pastePlainText: HotkeySpec(keyCode: UInt32(kVK_ANSI_P), modifiers: ["control", "option"])
        ]
    }

    public var hotkeyDescriptors: [HotkeyDescriptor] {
        [
            HotkeyDescriptor(id: ActionID.togglePopup, moduleID: id, moduleName: name, actionTitle: "Open Clipboard History"),
            HotkeyDescriptor(id: ActionID.pastePlainText, moduleID: id, moduleName: name, actionTitle: "Paste as Plain Text")
        ]
    }

    public let store = ClipboardStore()
    public let uiState = ClipboardUIState()

    private weak var moduleContext: ModuleContext?
    private let popupController = FloatingPanelController<ClipboardPopupView>()
    private var pollTimer: Timer?
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var previousFrontmostApp: NSRunningApplication?
    private var popupKeyMonitor: Any?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    private static let concealedPasteboardTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword"
    ]

    private static let richTextTypes: Set<NSPasteboard.PasteboardType> = [
        .rtf,
        .rtfd,
        .html,
        NSPasteboard.PasteboardType("com.apple.webarchive"),
        NSPasteboard.PasteboardType("public.rtf"),
        NSPasteboard.PasteboardType("public.html")
    ]

    public init() {}

    public func start(context: ModuleContext) async throws {
        self.moduleContext = context
        loadConfig(from: context.configStore)

        context.hotkeyRegistry.bindCarbonAction(id: ActionID.togglePopup) { [weak self] in
            self?.togglePopup()
        }
        context.hotkeyRegistry.bindCarbonAction(id: ActionID.pastePlainText) { [weak self] in
            self?.pasteCurrentClipboardAsPlainText()
        }

        popupController.onDismiss = { [weak self] in
            self?.removePopupKeyMonitor()
        }

        lastChangeCount = NSPasteboard.general.changeCount
        installSleepWakeObservers()
        startPollingTimer()
    }

    public func stop() async {
        stopPollingTimer()
        removeSleepWakeObservers()
        hidePopup()
        store.flushNow()
        moduleContext = nil
    }

    public func reloadConfig(context: ModuleContext) async {
        loadConfig(from: context.configStore)
        store.enforceLimit(maxHistoryCount: uiState.config.maxHistoryCount)
    }

    private func loadConfig(from configStore: ConfigStore) {
        uiState.config = configStore.decodeModuleConfig(ClipboardConfig.self, moduleID: id, default: ClipboardConfig())
    }

    public func updateConfig(_ mutate: (inout ClipboardConfig) -> Void) {
        var next = uiState.config
        mutate(&next)
        uiState.config = next
        moduleContext?.configStore.encodeModuleConfig(next, moduleID: id)
        store.enforceLimit(maxHistoryCount: next.maxHistoryCount)
    }

    // MARK: - Sleep-Aware 400ms Polling

    private func startPollingTimer() {
        stopPollingTimer()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollPasteboard()
            }
        }
    }

    private func stopPollingTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func installSleepWakeObservers() {
        removeSleepWakeObservers()
        let nc = NSWorkspace.shared.notificationCenter
        sleepObserver = nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.uiState.isPollingPausedForSleep = true
                self?.stopPollingTimer()
            }
        }
        wakeObserver = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.uiState.isPollingPausedForSleep = false
                self.lastChangeCount = NSPasteboard.general.changeCount
                self.startPollingTimer()
            }
        }
    }

    private func removeSleepWakeObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        if let obs = sleepObserver {
            nc.removeObserver(obs)
            sleepObserver = nil
        }
        if let obs = wakeObserver {
            nc.removeObserver(obs)
            wakeObserver = nil
        }
    }

    private func pollPasteboard() {
        let pb = NSPasteboard.general
        let currentCount = pb.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        // 1. Check concealed / transient / auto-generated pasteboard markers
        if isSensitivePasteboard(pb) {
            return
        }

        // 2. Check excluded source applications (password managers)
        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleID = frontApp?.bundleIdentifier
        let appName = frontApp?.localizedName
        if let bundleID, uiState.config.excludedBundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            return
        }

        // 3. File URLs take precedence over their filename string
        if let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            let paths = fileURLs.map(\.path)
            let hash = Self.fnv1a64Hex("files:" + paths.joined(separator: "\0"))
            let item = ClipboardItem(
                kind: .files,
                contentHash: hash,
                filePaths: paths,
                sourceBundleID: bundleID,
                sourceAppName: appName
            )
            store.addOrPromote(item, maxHistoryCount: uiState.config.maxHistoryCount)
            return
        }

        // 4. Image data (only if there isn't plain text alongside a tiny icon, or explicit PNG/TIFF image copy)
        let types = Set(pb.types ?? [])
        let hasString = (pb.string(forType: .string)?.isEmpty == false)
        let hasImageType = types.contains(.png) || types.contains(.tiff)
        if hasImageType && !hasString {
            if let pngData = extractPNGData(from: pb),
               let dims = Self.pngPixelDimensions(from: pngData),
               let blobFilename = store.saveImageBlob(pngData) {
                let hash = Self.fnv1a64Hex(data: pngData)
                let item = ClipboardItem(
                    kind: .image,
                    contentHash: hash,
                    imageBlobFilename: blobFilename,
                    imageWidth: dims.width,
                    imageHeight: dims.height,
                    imageByteCount: pngData.count,
                    sourceBundleID: bundleID,
                    sourceAppName: appName
                )
                store.addOrPromote(item, maxHistoryCount: uiState.config.maxHistoryCount)
            }
            return
        }

        // 5. Text / URL / Hex Color (+ Pure Paste stripping)
        guard var rawString = pb.string(forType: .string), !rawString.isEmpty else {
            // Fallback for image copied together with empty string
            if hasImageType,
               let pngData = extractPNGData(from: pb),
               let dims = Self.pngPixelDimensions(from: pngData),
               let blobFilename = store.saveImageBlob(pngData) {
                let hash = Self.fnv1a64Hex(data: pngData)
                let item = ClipboardItem(
                    kind: .image,
                    contentHash: hash,
                    imageBlobFilename: blobFilename,
                    imageWidth: dims.width,
                    imageHeight: dims.height,
                    imageByteCount: pngData.count,
                    sourceBundleID: bundleID,
                    sourceAppName: appName
                )
                store.addOrPromote(item, maxHistoryCount: uiState.config.maxHistoryCount)
            }
            return
        }

        var shouldRewritePasteboard = false

        // Strip URL tracking parameters if configured
        if uiState.config.stripTrackingParameters {
            let (cleaned, changed) = URLTrackingStripper.stripTrackingIfURL(rawString)
            if changed {
                rawString = cleaned
                shouldRewritePasteboard = true
                uiState.totalStrippedCount += 1
            }
        }

        // Pure Paste: rewrite rich text to clean plain text
        let hasRichFormatting = !types.isDisjoint(with: Self.richTextTypes)
        if uiState.config.purePasteEnabled && hasRichFormatting {
            shouldRewritePasteboard = true
            uiState.totalStrippedCount += 1
        }

        if shouldRewritePasteboard {
            pb.clearContents()
            pb.setString(rawString, forType: .string)
            lastChangeCount = pb.changeCount
        }

        let kind: ClipboardItemKind
        var colorHex: String?
        if let hex = URLTrackingStripper.detectHexColor(rawString) {
            kind = .color
            colorHex = hex
        } else if URLTrackingStripper.isWebURL(rawString) {
            kind = .url
        } else {
            kind = .text
        }

        let hash = Self.fnv1a64Hex("\(kind.rawValue):" + rawString)
        let item = ClipboardItem(
            kind: kind,
            contentHash: hash,
            text: rawString,
            colorHex: colorHex,
            sourceBundleID: bundleID,
            sourceAppName: appName
        )
        store.addOrPromote(item, maxHistoryCount: uiState.config.maxHistoryCount)
    }

    private func isSensitivePasteboard(_ pb: NSPasteboard) -> Bool {
        if let types = pb.types {
            for t in types where Self.concealedPasteboardTypes.contains(t.rawValue) {
                return true
            }
        }
        if let items = pb.pasteboardItems {
            for item in items {
                for t in item.types where Self.concealedPasteboardTypes.contains(t.rawValue) {
                    return true
                }
            }
        }
        return false
    }

    private func extractPNGData(from pb: NSPasteboard) -> Data? {
        if let png = pb.data(forType: .png), !png.isEmpty {
            return png
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return png
        }
        return nil
    }

    // MARK: - Popup & Keyboard Navigation

    public func togglePopup() {
        if popupController.isVisible {
            hidePopup()
        } else {
            showPopup()
        }
    }

    public func showPopup() {
        let currentFront = NSWorkspace.shared.frontmostApplication
        if currentFront?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousFrontmostApp = currentFront
        }

        uiState.searchQuery = ""
        uiState.selectedFilter = .all
        uiState.selectedItemID = filteredItems().first?.id

        let view = ClipboardPopupView(module: self)
        popupController.showCentered(
            content: view,
            size: NSSize(width: 700, height: 470),
            autoDismiss: true,
            becomeKey: true
        )
        installPopupKeyMonitor()
    }

    public func hidePopup() {
        removePopupKeyMonitor()
        popupController.hide()
    }

    public func filteredItems() -> [ClipboardItem] {
        let matched = store.items.filter { $0.matches(query: uiState.searchQuery, filter: uiState.selectedFilter) }
        // Keep pinned items first when viewing All with no search query, preserving recency inside each group.
        if uiState.selectedFilter == .all && uiState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let pinned = matched.filter(\.isPinned)
            let unpinned = matched.filter { !$0.isPinned }
            return pinned + unpinned
        }
        return matched
    }

    public func selectedItem() -> ClipboardItem? {
        let list = filteredItems()
        if let id = uiState.selectedItemID, let found = list.first(where: { $0.id == id }) {
            return found
        }
        return list.first
    }

    private func moveSelection(delta: Int) {
        let list = filteredItems()
        guard !list.isEmpty else {
            uiState.selectedItemID = nil
            return
        }
        guard let currentID = uiState.selectedItemID,
              let idx = list.firstIndex(where: { $0.id == currentID }) else {
            uiState.selectedItemID = list.first?.id
            return
        }
        let nextIdx = max(0, min(list.count - 1, idx + delta))
        uiState.selectedItemID = list[nextIdx].id
    }

    private func installPopupKeyMonitor() {
        removePopupKeyMonitor()
        popupKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.popupController.isVisible else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            switch Int(event.keyCode) {
            case kVK_Escape:
                self.hidePopup()
                return nil

            case kVK_UpArrow:
                self.moveSelection(delta: -1)
                return nil

            case kVK_DownArrow:
                self.moveSelection(delta: 1)
                return nil

            case kVK_Return, kVK_ANSI_KeypadEnter:
                if let item = self.selectedItem() {
                    let asPlain = flags.contains(.shift)
                    self.selectAndPaste(item, plainTextOnly: asPlain)
                }
                return nil

            case kVK_Tab:
                self.uiState.selectedFilter = self.uiState.selectedFilter.next
                self.uiState.selectedItemID = self.filteredItems().first?.id
                return nil

            case kVK_ANSI_P where flags.contains(.command):
                if let item = self.selectedItem() {
                    self.store.togglePin(id: item.id)
                }
                return nil

            case kVK_Delete where flags.contains(.command):
                if let item = self.selectedItem() {
                    let list = self.filteredItems()
                    let oldIdx = list.firstIndex(where: { $0.id == item.id }) ?? 0
                    self.store.delete(id: item.id)
                    let updated = self.filteredItems()
                    if !updated.isEmpty {
                        self.uiState.selectedItemID = updated[min(oldIdx, updated.count - 1)].id
                    } else {
                        self.uiState.selectedItemID = nil
                    }
                }
                return nil

            default:
                return event
            }
        }
    }

    private func removePopupKeyMonitor() {
        if let m = popupKeyMonitor {
            NSEvent.removeMonitor(m)
            popupKeyMonitor = nil
        }
    }

    // MARK: - Paste & Pure Paste Actions

    public func selectAndPaste(_ item: ClipboardItem, plainTextOnly: Bool) {
        writeItemToPasteboard(item, plainTextOnly: plainTextOnly)
        hidePopup()

        let shouldAutoPaste = uiState.config.autoPasteEnabled && AXIsProcessTrusted()
        if shouldAutoPaste, let targetApp = previousFrontmostApp, !targetApp.isTerminated {
            targetApp.activate()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(95))
                Self.synthesizeCommandV()
            }
        } else {
            HUDController.shared.show(
                symbol: "doc.on.clipboard",
                title: plainTextOnly ? "Copied Plain Text" : "Copied",
                subtitle: uiState.config.autoPasteEnabled && !AXIsProcessTrusted()
                    ? "Grant Accessibility for auto-paste"
                    : nil
            )
        }
    }

    public func pasteCurrentClipboardAsPlainText() {
        let pb = NSPasteboard.general
        guard var text = pb.string(forType: .string), !text.isEmpty else {
            HUDController.shared.show(symbol: "text.alignleft", title: "No Text on Clipboard")
            return
        }

        if uiState.config.stripTrackingParameters {
            let (cleaned, _) = URLTrackingStripper.stripTrackingIfURL(text)
            text = cleaned
        }

        pb.clearContents()
        pb.setString(text, forType: .string)
        lastChangeCount = pb.changeCount
        uiState.totalStrippedCount += 1

        if uiState.config.autoPasteEnabled && AXIsProcessTrusted() {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                Self.synthesizeCommandV()
            }
        } else {
            HUDController.shared.show(symbol: "text.alignleft", title: "Copied Plain Text")
        }
    }

    private func writeItemToPasteboard(_ item: ClipboardItem, plainTextOnly: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()

        switch item.kind {
        case .text, .url, .color:
            var value = item.text ?? item.colorHex ?? ""
            if plainTextOnly && uiState.config.stripTrackingParameters {
                value = URLTrackingStripper.stripTrackingIfURL(value).cleaned
            }
            pb.setString(value, forType: .string)

        case .files:
            let paths = item.filePaths ?? []
            if plainTextOnly {
                pb.setString(paths.joined(separator: "\n"), forType: .string)
            } else {
                let urls = paths.map { URL(fileURLWithPath: $0) as NSURL }
                pb.writeObjects(urls)
            }

        case .image:
            if let blob = item.imageBlobFilename {
                let url = store.blobURL(for: blob)
                if let pngData = try? Data(contentsOf: url) {
                    pb.setData(pngData, forType: .png)
                    if let nsImage = NSImage(data: pngData), let tiff = nsImage.tiffRepresentation {
                        pb.setData(tiff, forType: .tiff)
                    }
                }
            }
        }

        lastChangeCount = pb.changeCount
    }

    private static func synthesizeCommandV() {
        let src = CGEventSource(stateID: .combinedSessionState)
        if let keyDown = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true) {
            keyDown.flags = .maskCommand
            keyDown.post(tap: .cghidEventTap)
        }
        if let keyUp = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) {
            keyUp.flags = .maskCommand
            keyUp.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Helpers

    private static func pngPixelDimensions(from data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return (w, h)
    }

    private static func fnv1a64Hex(_ string: String) -> String {
        fnv1a64Hex(data: Data(string.utf8))
    }

    private static func fnv1a64Hex(data: Data) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    // MARK: - Settings & Control Center Views

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(ClipboardSettingsView(module: self, context: context))
    }

    public func makeControlCenterSection(context: ModuleContext) -> AnyView? {
        AnyView(ClipboardControlCenterSection(module: self))
    }
}

// MARK: - Instant Clipboard Popup View

private struct ClipboardPopupView: View {
    let module: ClipboardModule
    @FocusState private var searchFocused: Bool

    private var filtered: [ClipboardItem] {
        module.filteredItems()
    }

    private var activeItem: ClipboardItem? {
        module.selectedItem()
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            HStack(spacing: 0) {
                itemListPane
                    .frame(width: 344)
                Divider()
                previewPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footerHintBar
        }
        .frame(width: 700, height: 470)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.75)
        )
        .onAppear {
            searchFocused = true
        }
        .onChange(of: module.uiState.searchQuery) { _, _ in
            let list = module.filteredItems()
            if let sel = module.uiState.selectedItemID, !list.contains(where: { $0.id == sel }) {
                module.uiState.selectedItemID = list.first?.id
            } else if module.uiState.selectedItemID == nil {
                module.uiState.selectedItemID = list.first?.id
            }
        }
    }

    private var headerBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 14, weight: .medium))

                TextField(
                    "Search clipboard history…",
                    text: Binding(
                        get: { module.uiState.searchQuery },
                        set: { module.uiState.searchQuery = $0 }
                    )
                )
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($searchFocused)

                if !module.uiState.searchQuery.isEmpty {
                    Button {
                        module.uiState.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                // Pure Paste live toggle badge
                Button {
                    module.updateConfig { $0.purePasteEnabled.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.caption2.weight(.semibold))
                        Text("Pure Paste")
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundStyle(module.uiState.config.purePasteEnabled ? Color.white : Color.secondary)
                    .background(
                        module.uiState.config.purePasteEnabled
                            ? Color.accentColor
                            : Color.primary.opacity(0.08),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .help("Always strip rich formatting on copy")
            }

            HStack(spacing: 6) {
                ForEach(ClipboardFilter.allCases) { filter in
                    let isSelected = module.uiState.selectedFilter == filter
                    Button {
                        module.uiState.selectedFilter = filter
                        module.uiState.selectedItemID = module.filteredItems().first?.id
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: filter.symbolName)
                                .font(.system(size: 10, weight: .semibold))
                            Text(filter.title)
                                .font(.caption.weight(.medium))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("\(filtered.count) item\(filtered.count == 1 ? "" : "s")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var itemListPane: some View {
        Group {
            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text(module.uiState.searchQuery.isEmpty ? "Clipboard history is empty" : "No matching items")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(filtered) { item in
                                let isSelected = item.id == activeItem?.id
                                ClipboardListRow(
                                    item: item,
                                    isSelected: isSelected,
                                    thumbnail: item.kind == .image ? module.store.thumbnailImage(for: item, maxPixelSize: 80) : nil,
                                    appIcon: module.store.appIcon(forBundleID: item.sourceBundleID)
                                )
                                .id(item.id)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    module.selectAndPaste(item, plainTextOnly: false)
                                }
                                .onTapGesture {
                                    module.uiState.selectedItemID = item.id
                                }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: module.uiState.selectedItemID) { _, nextID in
                        if let nextID {
                            withAnimation(.easeOut(duration: 0.1)) {
                                proxy.scrollTo(nextID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    private var previewPane: some View {
        Group {
            if let item = activeItem {
                VStack(alignment: .leading, spacing: 0) {
                    // Main preview body
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            switch item.kind {
                            case .text:
                                Text(item.text ?? "")
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                            case .url:
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "link")
                                            .foregroundStyle(Color.accentColor)
                                        Text("URL")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(item.text ?? "")
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .foregroundStyle(Color.accentColor)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }

                            case .color:
                                colorPreviewContent(hex: item.colorHex ?? item.text ?? "#000000")

                            case .image:
                                if let img = module.store.thumbnailImage(for: item, maxPixelSize: 640) {
                                    Image(nsImage: img)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(maxWidth: .infinity, maxHeight: 250)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                                        )
                                } else {
                                    Text("Image preview unavailable")
                                        .foregroundStyle(.secondary)
                                }

                            case .files:
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(item.filePaths ?? [], id: \.self) { path in
                                        HStack(spacing: 8) {
                                            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                                .resizable()
                                                .frame(width: 22, height: 22)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(URL(fileURLWithPath: path).lastPathComponent)
                                                    .font(.system(size: 12, weight: .medium))
                                                    .lineLimit(1)
                                                Text((path as NSString).abbreviatingWithTildeInPath)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .padding(6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                }
                            }
                        }
                        .padding(12)
                    }

                    Divider()

                    // Metadata & Quick Actions
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            if let icon = module.store.appIcon(forBundleID: item.sourceBundleID) {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 15, height: 15)
                            }
                            Text(item.sourceAppName ?? "Unknown App")
                                .font(.caption.weight(.medium))
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(item.copiedAt, style: .relative)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(metadataSummary(for: item))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 6) {
                            Button {
                                module.selectAndPaste(item, plainTextOnly: false)
                            } label: {
                                Label("Paste", systemImage: "doc.on.clipboard")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            if item.plainTextRepresentation != nil {
                                Button {
                                    module.selectAndPaste(item, plainTextOnly: true)
                                } label: {
                                    Text("Plain")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            Spacer()

                            Button {
                                module.store.togglePin(id: item.id)
                            } label: {
                                Image(systemName: item.isPinned ? "pin.slash.fill" : "pin")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(item.isPinned ? "Unpin (⌘P)" : "Pin (⌘P)")

                            Button {
                                module.store.delete(id: item.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Delete (⌘⌫)")
                        }
                    }
                    .padding(10)
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text("Select an item to preview")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func colorPreviewContent(hex: String) -> some View {
        if let rgba = URLTrackingStripper.parseColor(hex) {
            let swiftColor = Color(
                .sRGB,
                red: Double(rgba.r) / 255.0,
                green: Double(rgba.g) / 255.0,
                blue: Double(rgba.b) / 255.0,
                opacity: Double(rgba.a) / 255.0
            )
            VStack(alignment: .leading, spacing: 10) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(swiftColor)
                    .frame(height: 110)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75)
                    )
                VStack(alignment: .leading, spacing: 4) {
                    Text(hex)
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                    Text("rgb(\(rgba.r), \(rgba.g), \(rgba.b))")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            Text(hex)
                .font(.system(size: 14, design: .monospaced))
        }
    }

    private func metadataSummary(for item: ClipboardItem) -> String {
        switch item.kind {
        case .text, .url, .color:
            let count = item.text?.count ?? 0
            return "\(count) char\(count == 1 ? "" : "s")"
        case .image:
            let dims = (item.imageWidth != nil && item.imageHeight != nil) ? "\(item.imageWidth!)×\(item.imageHeight!)" : "Image"
            if let bytes = item.imageByteCount {
                let kb = max(1, bytes / 1024)
                return "\(dims) · \(kb) KB"
            }
            return dims
        case .files:
            let n = item.filePaths?.count ?? 0
            return "\(n) file\(n == 1 ? "" : "s")"
        }
    }

    private var footerHintBar: some View {
        HStack(spacing: 12) {
            hintChip("↑↓", "Navigate")
            hintChip("↩", "Paste")
            hintChip("⇧↩", "Plain")
            hintChip("⌘P", "Pin")
            hintChip("⌘⌫", "Delete")
            hintChip("Tab", "Filter")
            Spacer()
            hintChip("Esc", "Close")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03))
    }

    private func hintChip(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(keys)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct ClipboardListRow: View {
    let item: ClipboardItem
    let isSelected: Bool
    let thumbnail: NSImage?
    let appIcon: NSImage?

    var body: some View {
        HStack(spacing: 8) {
            leadingBadge
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                    }
                    Text(item.listTitle)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                }

                HStack(spacing: 5) {
                    if let appName = item.sourceAppName {
                        Text(appName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Text(item.copiedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            isSelected ? Color.accentColor.opacity(0.18) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    @ViewBuilder
    private var leadingBadge: some View {
        switch item.kind {
        case .color:
            if let hex = item.colorHex, let rgba = URLTrackingStripper.parseColor(hex) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(.sRGB, red: Double(rgba.r) / 255, green: Double(rgba.g) / 255, blue: Double(rgba.b) / 255, opacity: Double(rgba.a) / 255))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5)
                    )
            } else {
                Image(systemName: "paintpalette")
            }

        case .image:
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }

        case .files:
            Image(systemName: "doc.on.doc")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

        case .url:
            if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 22, height: 22)
            } else {
                Image(systemName: "link")
                    .foregroundStyle(Color.accentColor)
            }

        case .text:
            if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 22, height: 22)
            } else {
                Image(systemName: "text.alignleft")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
    }
}

// MARK: - Settings View

private struct ClipboardSettingsView: View {
    let module: ClipboardModule
    let context: ModuleContext

    @State private var newExcludedBundleID: String = ""

    var body: some View {
        let cfg = module.uiState.config

        VStack(alignment: .leading, spacing: 18) {
            GroupedSection("Clipboard History") {
                SettingsRow("History Panel", subtitle: "\(module.store.items.count) stored (\(module.store.items.filter(\.isPinned).count) pinned)") {
                    HStack(spacing: 8) {
                        Button("Open History") {
                            module.showPopup()
                        }
                        .controlSize(.small)

                        Button("Clear Unpinned") {
                            module.store.clearUnpinned()
                        }
                        .controlSize(.small)
                    }
                }
                InsetDivider()

                SettingsRow("Max History Items", subtitle: "Pinned items are never evicted") {
                    Picker("", selection: Binding(
                        get: { cfg.maxHistoryCount },
                        set: { val in module.updateConfig { $0.maxHistoryCount = val } }
                    )) {
                        Text("50").tag(50)
                        Text("100").tag(100)
                        Text("200").tag(200)
                        Text("500").tag(500)
                        Text("1,000").tag(1000)
                    }
                    .labelsHidden()
                    .frame(width: 100)
                }
                InsetDivider()

                SettingsRow(
                    "Auto-Paste on Selection",
                    subtitle: context.permissionCenter.accessibilityGranted
                        ? "Automatically restores the previous app and sends ⌘V"
                        : "Requires Accessibility permission (otherwise copies to pasteboard)"
                ) {
                    Toggle("", isOn: Binding(
                        get: { cfg.autoPasteEnabled },
                        set: { val in module.updateConfig { $0.autoPasteEnabled = val } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            GroupedSection("Pure Paste") {
                SettingsRow("Always Strip Formatting", subtitle: "Convert copied rich text to plain text automatically while preserving images and files") {
                    Toggle("", isOn: Binding(
                        get: { cfg.purePasteEnabled },
                        set: { val in module.updateConfig { $0.purePasteEnabled = val } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()

                SettingsRow("Strip URL Tracking Parameters", subtitle: "Removes utm_*, fbclid, gclid, mc_cid, igshid, si, ref_src, and similar trackers") {
                    Toggle("", isOn: Binding(
                        get: { cfg.stripTrackingParameters },
                        set: { val in module.updateConfig { $0.stripTrackingParameters = val } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            GroupedSection("Privacy & Excluded Apps") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Concealed, transient, and auto-generated pasteboard items are always ignored. Copies from these bundle IDs are also skipped:")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ForEach(cfg.excludedBundleIDs, id: \.self) { bundleID in
                        HStack {
                            Text(bundleID)
                                .font(.system(size: 12, design: .monospaced))
                            Spacer()
                            Button {
                                module.updateConfig { $0.excludedBundleIDs.removeAll { $0 == bundleID } }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }

                    HStack(spacing: 8) {
                        TextField("Add bundle ID (e.g. com.example.vault)", text: $newExcludedBundleID)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                        Button("Add") {
                            let trimmed = newExcludedBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            module.updateConfig {
                                if !$0.excludedBundleIDs.contains(trimmed) {
                                    $0.excludedBundleIDs.append(trimmed)
                                }
                            }
                            newExcludedBundleID = ""
                        }
                        .controlSize(.small)
                    }
                }
                .padding(12)
            }

            GroupedSection("Shortcuts") {
                ForEach(Array(module.hotkeyDescriptors.enumerated()), id: \.element.id) { idx, desc in
                    if idx > 0 {
                        InsetDivider()
                    }
                    SettingsRow(desc.actionTitle) {
                        KeycapRecorder(
                            spec: Binding(
                                get: { context.configStore.hotkey(for: desc.id) },
                                set: { context.hotkeyRegistry.updateShortcut($0, for: desc.id) }
                            ),
                            host: context.host,
                            conflictText: context.hotkeyRegistry.conflictDescription(for: desc.id)
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Control Center Section

private struct ClipboardControlCenterSection: View {
    let module: ClipboardModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    module.showPopup()
                } label: {
                    Label("History (\(module.store.items.count))", systemImage: "doc.on.clipboard")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    module.updateConfig { $0.purePasteEnabled.toggle() }
                } label: {
                    Label("Pure Paste", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(module.uiState.config.purePasteEnabled ? Color.white : Color.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            module.uiState.config.purePasteEnabled
                                ? Color.accentColor
                                : Color.primary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }

            if !module.store.items.isEmpty {
                VStack(spacing: 3) {
                    ForEach(module.store.items.prefix(3)) { item in
                        Button {
                            module.selectAndPaste(item, plainTextOnly: false)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: item.isPinned ? "pin.fill" : iconName(for: item.kind))
                                    .font(.caption2)
                                    .foregroundStyle(item.isPinned ? .orange : .secondary)
                                    .frame(width: 14)
                                Text(item.listTitle)
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func iconName(for kind: ClipboardItemKind) -> String {
        switch kind {
        case .text: return "text.alignleft"
        case .url: return "link"
        case .color: return "paintpalette"
        case .image: return "photo"
        case .files: return "doc"
        }
    }
}
