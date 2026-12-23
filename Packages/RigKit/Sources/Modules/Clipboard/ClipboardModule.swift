import AppKit
import Carbon
import CoreGraphics
import Observation
import SwiftUI
import CoreKit
import CoreUI
import PlatformCBridge

public struct ClipboardConfig: ModuleConfig {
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

    public init() {
        self.init(maxHistoryCount: 200)
    }

    /// The Settings picker offers 50 to 1000 items; anything else is clamped (§7).
    public static let historyCountRange = 10...1000

    public func sanitized() -> ClipboardConfig {
        var copy = self
        copy.maxHistoryCount = maxHistoryCount.clamped(to: Self.historyCountRange)
        return copy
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
        case .all: return String(localized: "All")
        case .pinned: return String(localized: "Pinned")
        case .images: return String(localized: "Images")
        case .files: return String(localized: "Files")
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
            return singleLine.isEmpty ? String(localized: "(Whitespace)") : String(singleLine.prefix(160))
        case .color:
            return colorHex ?? text ?? "#000000"
        case .image:
            guard let imageWidth, let imageHeight else { return String(localized: "Image") }
            return String(localized: "Image · \("\(imageWidth) × \(imageHeight) px")")
        case .files:
            let paths = filePaths ?? []
            if paths.count == 1, let first = paths.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            if let first = paths.first {
                return String(localized: "\(URL(fileURLWithPath: first).lastPathComponent) +\(paths.count - 1) more")
            }
            return String(localized: "Files")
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
public final class ClipboardUIState {
    public var config: ClipboardConfig = ClipboardConfig()
    public var searchQuery: String = ""
    public var selectedFilter: ClipboardFilter = .all
    public var selectedItemID: UUID?
    public var totalStrippedCount: Int = 0
    /// Why recent copies were not recorded, for Settings (C2).
    public var readIssue: String?
}

@MainActor
public final class ClipboardModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.clipboard,
        name: "Clipboard",
        summary: "Find and paste what you copied earlier",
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

    private var runtime: ModuleRuntime?
    /// Settings can change the configuration while the module is off.
    private var settingsConfig: ModuleConfigStore?
    private let popupController = FloatingPanelController<ClipboardPopupView>()
    private var lastChangeCount: Int = 0
    private var readHealth = PasteboardReadHealth()
    private var previousFrontmostApp: NSRunningApplication?
    private var popupKeyMonitor: Any?

    private static let pollInterval: Duration = .milliseconds(400)
    private static let readHealthKey = "pasteboard.read"
    private static let saveHealthKey = "history.write"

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
        runtime = rt
        readHealth = PasteboardReadHealth()
        uiState.readIssue = nil
        loadConfig(rt.config)

        store.onSaveResult = { [weak rt] failure in
            guard let rt else { return }
            if let failure {
                rt.degrade(.verbatim(failure), key: Self.saveHealthKey)
            } else {
                rt.recover(key: Self.saveHealthKey)
            }
        }

        rt.hotkeys.bind(ActionID.togglePopup) { [weak self] in
            self?.togglePopup()
        }
        rt.hotkeys.bind(ActionID.pastePlainText) { [weak self] in
            self?.pasteCurrentClipboardAsPlainText()
        }

        popupController.onDismiss = { [weak self] in
            self?.removePopupKeyMonitor()
        }
        // The panel and its local key monitor are AppKit objects with no runtime API.
        rt.onClose { [weak self] in
            self?.hidePopup()
        }

        lastChangeCount = NSPasteboard.general.changeCount
        if NSPasteboard.general.accessBehavior == .alwaysDeny {
            reportReadIssue(rt)
        }

        // History loads off the main actor; polling starts once it is in, so nothing
        // copied meanwhile is lost (the first tick sees the changed count).
        rt.task("history.load") { [weak self] in
            guard let self else { return }
            await self.store.load()
            rt.every(Self.pollInterval, "pasteboard.poll") { [weak self] in
                self?.pollPasteboard()
            }
        }
    }

    public func willStop(_ rt: ModuleRuntime) async {
        hidePopup()
        await store.flush()
        store.onSaveResult = nil
        runtime = nil
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        loadConfig(rt.config)
    }

    private func loadConfig(_ config: ModuleConfigStore) {
        uiState.config = config.load(ClipboardConfig.self)
        store.setMaxHistoryCount(uiState.config.maxHistoryCount)
    }

    private var configAccess: ModuleConfigStore? {
        runtime?.config ?? settingsConfig
    }

    public func updateConfig(_ mutate: (inout ClipboardConfig) -> Void) {
        var next = uiState.config
        mutate(&next)
        next = next.sanitized()
        uiState.config = next
        configAccess?.save(next)
        store.setMaxHistoryCount(next.maxHistoryCount)
    }

    // MARK: Recording

    private func pollPasteboard() {
        let pb = NSPasteboard.general
        let currentCount = pb.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount
        noteCapture(capture(pb))
    }

    /// Feeds the read-failure counter into module health (C2).
    private func noteCapture(_ outcome: PasteboardCaptureOutcome) {
        guard let rt = runtime else { return }
        readHealth.record(outcome)
        if readHealth.isDegraded {
            if readHealth.consecutiveFailures == PasteboardReadHealth.threshold {
                rt.log.error("\(self.readHealth.consecutiveFailures) clipboard changes in a row could not be read (access: \(NSPasteboard.general.accessBehavior.rawValue))")
            }
            reportReadIssue(rt)
        } else if outcome == .recorded, uiState.readIssue != nil {
            uiState.readIssue = nil
            rt.recover(key: Self.readHealthKey)
        }
    }

    private func reportReadIssue(_ rt: ModuleRuntime) {
        let message: LocalizedStringResource
        if NSPasteboard.general.accessBehavior == .alwaysDeny {
            message = "Rig is not allowed to read the clipboard. Allow it in System Settings > Privacy & Security > Paste from Other Apps."
        } else {
            message = "The last \(readHealth.consecutiveFailures) clipboard changes could not be read, so they are not in the history."
        }
        uiState.readIssue = String(localized: message)
        rt.degrade(message, key: Self.readHealthKey)
    }

    private func capture(_ pb: NSPasteboard) -> PasteboardCaptureOutcome {
        guard let types = pb.types else { return .unreadable }
        if types.isEmpty || isSensitivePasteboard(pb) {
            return .ignored
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleID = frontApp?.bundleIdentifier
        let appName = frontApp?.localizedName
        if let bundleID, uiState.config.excludedBundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            return .ignored
        }

        let typeSet = Set(types)
        let offersImage = typeSet.contains(.png) || typeSet.contains(.tiff)
        let offersSupported = offersImage || typeSet.contains(.string) || typeSet.contains(.fileURL)

        if let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            let paths = fileURLs.map(\.path)
            let hash = ClipboardHash.fnv1a64Hex("files:" + paths.joined(separator: "\0"))
            let item = ClipboardItem(
                kind: .files,
                contentHash: hash,
                filePaths: paths,
                sourceBundleID: bundleID,
                sourceAppName: appName
            )
            store.addOrPromote(item)
            return .recorded
        }

        let string = pb.string(forType: .string)
        let hasString = string?.isEmpty == false
        if offersImage && !hasString {
            return captureImage(pb, bundleID: bundleID, appName: appName)
        }

        guard var rawString = string, !rawString.isEmpty else {
            return .classify(typesListed: true, offersSupportedType: offersSupported, readSomething: false)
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

        let hasRichFormatting = !typeSet.isDisjoint(with: Self.richTextTypes)
        if uiState.config.purePasteEnabled && hasRichFormatting {
            shouldRewritePasteboard = true
            uiState.totalStrippedCount += 1
        }

        if shouldRewritePasteboard {
            pb.clearContents()
            pb.setString(rawString, forType: .string)
            lastChangeCount = pb.changeCount
        }

        let byteCount = rawString.utf8.count
        guard ClipboardBudget.admitsText(byteCount: byteCount) else {
            runtime?.log.info("not recording a \(byteCount)-byte text copy (limit \(ClipboardBudget.maxTextBytes) bytes)")
            return .tooLarge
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

        let hash = ClipboardHash.fnv1a64Hex("\(kind.rawValue):" + rawString)
        let item = ClipboardItem(
            kind: kind,
            contentHash: hash,
            text: rawString,
            colorHex: colorHex,
            sourceBundleID: bundleID,
            sourceAppName: appName
        )
        store.addOrPromote(item)
        return .recorded
    }

    /// Reads the image data here; checking, converting, hashing and writing it happen off
    /// the main actor (§9, C3).
    private func captureImage(_ pb: NSPasteboard, bundleID: String?, appName: String?) -> PasteboardCaptureOutcome {
        guard let rt = runtime else { return .ignored }
        let raw: Data
        let isPNG: Bool
        if let png = pb.data(forType: .png), !png.isEmpty {
            raw = png
            isPNG = true
        } else if let tiff = pb.data(forType: .tiff), !tiff.isEmpty {
            raw = tiff
            isPNG = false
        } else {
            return .unreadable
        }
        if isPNG, !ClipboardBudget.admitsImage(byteCount: raw.count) {
            rt.log.info("not recording a \(raw.count)-byte image (limit \(ClipboardBudget.maxImageBytes) bytes)")
            return .tooLarge
        }

        rt.task("pasteboard.image") { [weak self] in
            do {
                let prepared = try await rt.blocking("image.prepare", timeout: .seconds(10)) {
                    try ClipboardImagePrep.prepare(raw, isPNG: isPNG)
                }
                await self?.recordImage(prepared, bundleID: bundleID, appName: appName)
            } catch let failure as ClipboardImagePrep.Failure {
                if failure.isOverBudget {
                    rt.log.info("not recording an image: \(failure.description, privacy: .public)")
                } else {
                    rt.log.error("could not record an image: \(failure.description, privacy: .public)")
                }
            } catch {
                rt.log.error("could not record an image: \(String(describing: error), privacy: .public)")
            }
        }
        return .recorded
    }

    private func recordImage(_ prepared: ClipboardImagePrep.Prepared, bundleID: String?, appName: String?) async {
        // Re-copying an image already in history only moves it up; nothing is written.
        if store.promoteExisting(kind: .image, contentHash: prepared.hash, sourceBundleID: bundleID, sourceAppName: appName) {
            return
        }
        guard let blobFilename = await store.saveImageBlob(prepared.png) else { return }
        let item = ClipboardItem(
            kind: .image,
            contentHash: prepared.hash,
            imageBlobFilename: blobFilename,
            imageWidth: prepared.width,
            imageHeight: prepared.height,
            imageByteCount: prepared.png.count,
            sourceBundleID: bundleID,
            sourceAppName: appName
        )
        store.addOrPromote(item)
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

    // MARK: Popup

    public func togglePopup() {
        if popupController.isVisible {
            hidePopup()
        } else {
            showPopup()
        }
    }

    public func showPopup() {
        guard runtime != nil else { return }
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

    // MARK: Pasting

    public func selectAndPaste(_ item: ClipboardItem, plainTextOnly: Bool) {
        let target = previousFrontmostApp
        hidePopup()
        guard let rt = runtime else { return }
        rt.task("paste.item") { [weak self] in
            guard let self else { return }
            guard await self.writeItemToPasteboard(item, plainTextOnly: plainTextOnly) else {
                NoticeController.shared.show(title: "Couldn’t Copy", detail: "The image file could not be read.")
                return
            }

            let canPaste = Self.canAutoPaste(into: target)
            if self.uiState.config.autoPasteEnabled && canPaste, let target, !target.isTerminated {
                target.activate()
                let pasted = await self.pasteWhenFrontmost(target, minimumDelay: AutoPastePolicy.minimumDelayAfterActivation)
                if !pasted {
                    self.showNotPastedHUD(target, plainTextOnly: plainTextOnly)
                }
            } else {
                HUDController.shared.show(
                    symbol: "doc.on.clipboard",
                    title: plainTextOnly ? "Copied Plain Text" : "Copied",
                    subtitle: self.uiState.config.autoPasteEnabled && !canPaste
                        ? "Allow Accessibility to paste automatically"
                        : nil
                )
            }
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

        let target = NSWorkspace.shared.frontmostApplication
        pb.clearContents()
        pb.setString(text, forType: .string)
        lastChangeCount = pb.changeCount
        uiState.totalStrippedCount += 1

        if uiState.config.autoPasteEnabled, Self.canAutoPaste(into: target), let target, let rt = runtime {
            rt.task("paste.plain") { [weak self] in
                guard let self else { return }
                if !(await self.pasteWhenFrontmost(target, minimumDelay: AutoPastePolicy.minimumDelayInPlace)) {
                    self.showNotPastedHUD(target, plainTextOnly: true)
                }
            }
        } else {
            HUDController.shared.show(symbol: "text.alignleft", title: "Copied Plain Text")
        }
    }

    /// Sends ⌘V only once `target` is the frontmost app, so the paste cannot land in
    /// another app (§8, C10).
    private func pasteWhenFrontmost(_ target: NSRunningApplication, minimumDelay: Duration) async -> Bool {
        let clock = ContinuousClock()
        let start = clock.now
        while !Task.isCancelled {
            let step = AutoPastePolicy.step(
                targetPID: target.processIdentifier,
                frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                targetTerminated: target.isTerminated,
                elapsed: clock.now - start,
                minimumDelay: minimumDelay
            )
            switch step {
            case .paste:
                Self.synthesizeCommandV()
                return true
            case .giveUp:
                runtime?.log.info("not pasting: \(target.bundleIdentifier ?? "the target app", privacy: .public) is not frontmost")
                return false
            case .wait:
                try? await Task.sleep(for: AutoPastePolicy.pollInterval)
            }
        }
        return false
    }

    private func showNotPastedHUD(_ target: NSRunningApplication, plainTextOnly: Bool) {
        let reason: LocalizedStringResource = if let app = target.localizedName {
            "\(app) was not in front. Press ⌘V to paste."
        } else {
            "The app was not in front. Press ⌘V to paste."
        }
        NoticeController.shared.show(symbol: "doc.on.clipboard", title: "Copied, Not Pasted", detail: reason, duration: .seconds(8))
    }

    /// Puts an item on the pasteboard. Images are read and converted off the main actor.
    private func writeItemToPasteboard(_ item: ClipboardItem, plainTextOnly: Bool) async -> Bool {
        let pb = NSPasteboard.general

        switch item.kind {
        case .text, .url, .color:
            var value = item.text ?? item.colorHex ?? ""
            if plainTextOnly && uiState.config.stripTrackingParameters {
                value = URLTrackingStripper.stripTrackingIfURL(value).cleaned
            }
            pb.clearContents()
            pb.setString(value, forType: .string)

        case .files:
            let paths = item.filePaths ?? []
            pb.clearContents()
            if plainTextOnly {
                pb.setString(paths.joined(separator: "\n"), forType: .string)
            } else {
                let urls = paths.map { URL(fileURLWithPath: $0) as NSURL }
                pb.writeObjects(urls)
            }

        case .image:
            guard let blob = item.imageBlobFilename, let rt = runtime else { return false }
            let png: Data
            do {
                png = try await store.readImageBlob(blob)
            } catch {
                rt.log.error("could not read an image from history: \(error.localizedDescription, privacy: .public)")
                return false
            }
            let tiff = try? await rt.blocking("image.tiff", timeout: .seconds(10)) {
                ClipboardImagePrep.tiff(fromPNG: png)
            }
            pb.clearContents()
            pb.setData(png, forType: .png)
            if let tiff = tiff ?? nil {
                pb.setData(tiff, forType: .tiff)
            }
        }

        lastChangeCount = pb.changeCount
        return true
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

    // MARK: Views

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        let config = ModuleConfigStore(moduleID: id, store: context.configStore)
        settingsConfig = config
        if runtime == nil {
            uiState.config = config.load(ClipboardConfig.self)
        }
        return AnyView(ClipboardSettingsView(module: self, context: context))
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
                        Text(item.sourceAppName ?? String(localized: "Unknown App"))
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
            return String(localized: "\(count) characters")
        case .image:
            let dims = (item.imageWidth != nil && item.imageHeight != nil) ? "\(item.imageWidth!)×\(item.imageHeight!)" : String(localized: "Image")
            if let bytes = item.imageByteCount {
                let kb = max(1, bytes / 1024)
                return "\(dims) · \(kb) KB"
            }
            return dims
        case .files:
            let n = item.filePaths?.count ?? 0
            return String(localized: "\(n) files")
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
    let context: ModuleSettingsContext

    var body: some View {
        let cfg = module.uiState.config
        let store = module.store

        if let readIssue = module.uiState.readIssue {
            Section {
                SettingsNotice(.verbatim(readIssue), severity: .error)
            }
        }

        if store.loadIssue != nil || store.writeError != nil || store.pinnedImagesOverBudget {
            Section {
                if let loadIssue = store.loadIssue {
                    if store.isSavingBlocked {
                        SettingsNotice(.verbatim(loadIssue), severity: .error, actionTitle: "Start Fresh") {
                            Task { await store.startFresh() }
                        }
                    } else {
                        SettingsNotice(.verbatim(loadIssue))
                    }
                }
                if let writeError = store.writeError {
                    SettingsNotice(.verbatim(writeError), severity: .error)
                }
                if store.pinnedImagesOverBudget {
                    SettingsNotice("Pinned images use more than 1 GB, so new images are not kept. Unpin some images to make room.")
                }
            }
        }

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

        Section("When Copying") {
            SettingsToggle("Remove formatting", isOn: Binding(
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
            Text("Passwords and other private items are always ignored. Text over 1 MB and images over 40 megapixels or 50 MB are not kept.")
        }
    }
}
