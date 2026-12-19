import AppKit
import Carbon
import CoreGraphics
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers
import CoreKit
import CoreUI
import PlatformCBridge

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
        thumbnailCache.totalCostLimit = 24 * 1024 * 1024
        appIconCache.countLimit = 64

        loadFromDisk()
    }

    public func addOrPromote(_ newItem: ClipboardItem, maxHistoryCount: Int) {
        if let existingIdx = items.firstIndex(where: { $0.contentHash == newItem.contentHash && $0.kind == newItem.kind }) {
            var existing = items.remove(at: existingIdx)
            existing.copiedAt = newItem.copiedAt
            existing.sourceBundleID = newItem.sourceBundleID ?? existing.sourceBundleID
            existing.sourceAppName = newItem.sourceAppName ?? existing.sourceAppName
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

@MainActor
public final class ClipboardModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.clipboard,
        name: "Clipboard",
        symbolName: "doc.on.clipboard",
        optionalPermissions: [.accessibility],
        supportsControlCenter: true
    )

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
            HotkeyDescriptor(id: ActionID.togglePopup, moduleID: id, moduleName: name, actionTitle: "Open history"),
            HotkeyDescriptor(id: ActionID.pastePlainText, moduleID: id, moduleName: name, actionTitle: "Paste as plain text")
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

    public func start(_ rt: ModuleRuntime) async throws {
        let context = rt.context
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

    public func willStop(_ rt: ModuleRuntime) async {
        stopPollingTimer()
        removeSleepWakeObservers()
        hidePopup()
        store.flushNow()
        moduleContext = nil
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        let context = rt.context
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

        if isSensitivePasteboard(pb) {
            return
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleID = frontApp?.bundleIdentifier
        let appName = frontApp?.localizedName
        if let bundleID, uiState.config.excludedBundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            return
        }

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

        guard var rawString = pb.string(forType: .string), !rawString.isEmpty else {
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

        if uiState.config.stripTrackingParameters {
            let (cleaned, changed) = URLTrackingStripper.stripTrackingIfURL(rawString)
            if changed {
                rawString = cleaned
                shouldRewritePasteboard = true
                uiState.totalStrippedCount += 1
            }
        }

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

    public func selectAndPaste(_ item: ClipboardItem, plainTextOnly: Bool) {
        writeItemToPasteboard(item, plainTextOnly: plainTextOnly)
        hidePopup()

        let canPaste = Self.canAutoPaste(into: previousFrontmostApp)
        let shouldAutoPaste = uiState.config.autoPasteEnabled && canPaste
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
                subtitle: uiState.config.autoPasteEnabled && !canPaste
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

        if uiState.config.autoPasteEnabled && Self.canAutoPaste(into: NSWorkspace.shared.frontmostApplication) {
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

    /// From macOS 27.3 Accessibility can be allowed per app, so ask about the app that gets ⌘V.
    private static func canAutoPaste(into app: NSRunningApplication?) -> Bool {
        RigAXIsTrustedForApplication(app?.bundleIdentifier ?? "")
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

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(ClipboardSettingsView(module: self, context: context))
    }

    public func makeControls(_ context: ModuleSettingsContext) -> [ControlCenterItem] {
        [
            ControlCenterItem(id: "clipboard.history") {
                ControlTile("Clipboard", status: "History", symbolName: "doc.on.clipboard", isOn: false) { [weak self] in
                    self?.showPopup()
                }
            }
        ]
    }
}

private struct ClipboardPopupView: View {
    let module: ClipboardModule
    @FocusState private var searchFocused: Bool
    @State private var confirmingClear = false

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
            KeyHintBar([
                KeyHint("↩", "Paste"),
                KeyHint("⇧↩", "Plain"),
                KeyHint("⌘P", "Pin"),
                KeyHint("⌘⌫", "Delete")
            ])
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 700, height: 470)
        .panelSurface()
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
        .confirmationDialog("Clear clipboard history?", isPresented: $confirmingClear) {
            Button("Clear History", role: .destructive) {
                module.store.clearUnpinned()
                module.uiState.selectedItemID = module.filteredItems().first?.id
            }
        } message: {
            Text("Pinned items are kept.")
        }
    }

    private var headerBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)

                TextField(
                    "Search clipboard history",
                    text: Binding(
                        get: { module.uiState.searchQuery },
                        set: { module.uiState.searchQuery = $0 }
                    )
                )
                .textFieldStyle(.plain)
                .focused($searchFocused)

                Toggle("Pure Paste", isOn: Binding(
                    get: { module.uiState.config.purePasteEnabled },
                    set: { value in module.updateConfig { $0.purePasteEnabled = value } }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            HStack(spacing: 12) {
                Picker("Filter", selection: Binding(
                    get: { module.uiState.selectedFilter },
                    set: { value in
                        module.uiState.selectedFilter = value
                        module.uiState.selectedItemID = module.filteredItems().first?.id
                    }
                )) {
                    ForEach(ClipboardFilter.allCases) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                Spacer()

                Button("Clear History…") {
                    confirmingClear = true
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(module.store.items.allSatisfy(\.isPinned))
            }
            .controlSize(.small)
        }
        .padding(14)
    }

    @ViewBuilder
    private var itemListPane: some View {
        if filtered.isEmpty {
            if module.uiState.searchQuery.isEmpty {
                ContentUnavailableView("No History", systemImage: "doc.on.clipboard")
            } else {
                ContentUnavailableView.search(text: module.uiState.searchQuery)
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filtered) { item in
                            ClipboardListRow(
                                item: item,
                                isSelected: item.id == activeItem?.id,
                                thumbnail: item.kind == .image ? module.store.thumbnailImage(for: item, maxPixelSize: 80) : nil,
                                appIcon: module.store.appIcon(forBundleID: item.sourceBundleID)
                            )
                            .id(item.id)
                            .contentShape(.rect)
                            .onTapGesture(count: 2) {
                                module.selectAndPaste(item, plainTextOnly: false)
                            }
                            .onTapGesture {
                                module.uiState.selectedItemID = item.id
                            }
                        }
                    }
                    .padding(8)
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

    @ViewBuilder
    private var previewPane: some View {
        if let item = activeItem {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    previewContent(for: item)
                        .padding(14)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        if let icon = module.store.appIcon(forBundleID: item.sourceBundleID) {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 16, height: 16)
                        }
                        Text(item.sourceAppName ?? "Unknown App")
                        Text(item.copiedAt, style: .relative)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(metadataSummary(for: item))
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)

                    HStack(spacing: 8) {
                        Button("Paste") {
                            module.selectAndPaste(item, plainTextOnly: false)
                        }
                        .buttonStyle(.borderedProminent)

                        if item.plainTextRepresentation != nil {
                            Button("Paste as Plain Text") {
                                module.selectAndPaste(item, plainTextOnly: true)
                            }
                        }

                        Spacer()

                        Button(item.isPinned ? "Unpin" : "Pin", systemImage: item.isPinned ? "pin.slash" : "pin") {
                            module.store.togglePin(id: item.id)
                        }
                        .labelStyle(.iconOnly)

                        Button("Delete", systemImage: "trash") {
                            module.store.delete(id: item.id)
                        }
                        .labelStyle(.iconOnly)
                    }
                    .controlSize(.small)
                }
                .padding(14)
            }
        } else {
            ContentUnavailableView("No Selection", systemImage: "doc.on.clipboard")
        }
    }

    @ViewBuilder
    private func previewContent(for item: ClipboardItem) -> some View {
        switch item.kind {
        case .text:
            Text(item.text ?? "")
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .url:
            Text(item.text ?? "")
                .font(.callout.monospaced())
                .foregroundStyle(.tint)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .color:
            colorPreviewContent(hex: item.colorHex ?? item.text ?? "#000000")

        case .image:
            if let img = module.store.thumbnailImage(for: item, maxPixelSize: 640) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 250)
                    .clipShape(.rect(cornerRadius: 8, style: .continuous))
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
                            .frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                .font(.callout)
                            Text((path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    @ViewBuilder
    private func colorPreviewContent(hex: String) -> some View {
        if let rgba = URLTrackingStripper.parseColor(hex) {
            VStack(alignment: .leading, spacing: 10) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(.sRGB, red: Double(rgba.r) / 255, green: Double(rgba.g) / 255, blue: Double(rgba.b) / 255, opacity: Double(rgba.a) / 255))
                    .frame(height: 110)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hex)
                        .font(.headline.monospaced())
                    Text("rgb(\(rgba.r), \(rgba.g), \(rgba.b))")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            Text(hex)
                .font(.callout.monospaced())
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
}

private struct ClipboardListRow: View {
    let item: ClipboardItem
    let isSelected: Bool
    let thumbnail: NSImage?
    let appIcon: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            leadingBadge
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    Text(item.listTitle)
                        .font(.callout)
                        .lineLimit(1)
                }

                HStack(spacing: 4) {
                    if let appName = item.sourceAppName {
                        Text(appName)
                        Text("·")
                    }
                    Text(item.copiedAt, style: .relative)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            isSelected ? Color.accentColor.opacity(0.18) : Color.clear,
            in: .rect(cornerRadius: 8, style: .continuous)
        )
    }

    @ViewBuilder
    private var leadingBadge: some View {
        switch item.kind {
        case .color:
            if let hex = item.colorHex, let rgba = URLTrackingStripper.parseColor(hex) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(.sRGB, red: Double(rgba.r) / 255, green: Double(rgba.g) / 255, blue: Double(rgba.b) / 255, opacity: Double(rgba.a) / 255))
            } else {
                Image(systemName: "paintpalette")
            }

        case .image:
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 28, height: 28)
                    .clipShape(.rect(cornerRadius: 8, style: .continuous))
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }

        case .files:
            symbolBadge("doc.on.doc")

        case .url, .text:
            if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 24, height: 24)
            } else {
                symbolBadge(item.kind == .url ? "link" : "text.alignleft")
            }
        }
    }

    private func symbolBadge(_ name: String) -> some View {
        Image(systemName: name)
            .foregroundStyle(.secondary)
            .frame(width: 28, height: 28)
            .background(.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
    }
}

private struct ClipboardSettingsView: View {
    let module: ClipboardModule
    let context: ModuleContext

    var body: some View {
        let cfg = module.uiState.config

        Section {
            Picker("Keep history", selection: Binding(
                get: { cfg.maxHistoryCount },
                set: { value in module.updateConfig { $0.maxHistoryCount = value } }
            )) {
                ForEach([50, 100, 200, 500, 1000], id: \.self) { count in
                    Text("\(count.formatted()) items").tag(count)
                }
            }

            SettingsToggle("Paste after choosing an item", isOn: Binding(
                get: { cfg.autoPasteEnabled },
                set: { value in module.updateConfig { $0.autoPasteEnabled = value } }
            ))

            if cfg.autoPasteEnabled && !context.permissionCenter.accessibilityGranted {
                PermissionNotice(.accessibility, center: context.permissionCenter)
            }
        }

        Section("Pure Paste") {
            SettingsToggle("Paste as plain text", isOn: Binding(
                get: { cfg.purePasteEnabled },
                set: { value in module.updateConfig { $0.purePasteEnabled = value } }
            ))

            SettingsToggle("Remove tracking from links", isOn: Binding(
                get: { cfg.stripTrackingParameters },
                set: { value in module.updateConfig { $0.stripTrackingParameters = value } }
            ))
        }

        Section {
            AppListEditor(
                cfg.excludedBundleIDs.map { AppReference(bundleID: $0) },
                onAdd: { app in
                    module.updateConfig {
                        if !$0.excludedBundleIDs.contains(app.bundleID) {
                            $0.excludedBundleIDs.append(app.bundleID)
                        }
                    }
                },
                onRemove: { app in
                    module.updateConfig { $0.excludedBundleIDs.removeAll { $0 == app.bundleID } }
                }
            )
        } header: {
            Text("Ignore copies from")
        } footer: {
            Text("Passwords and other private items are always ignored.")
        }
    }
}
