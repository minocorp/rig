import AppKit
import CoreGraphics
import CoreKit
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// Where clipboard history lives: `<config folder default>/clipboard/`.
public struct ClipboardPaths: Sendable, Equatable {
    public let baseDirectory: URL
    public let blobsDirectory: URL
    public let historyFileURL: URL

    public init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
        self.blobsDirectory = baseDirectory.appendingPathComponent("blobs", isDirectory: true)
        self.historyFileURL = baseDirectory.appendingPathComponent("history.json")
    }

    public static var standard: ClipboardPaths {
        ClipboardPaths(baseDirectory: ConfigStore.defaultConfigDirectory().appendingPathComponent("clipboard", isDirectory: true))
    }
}

/// The result of reading history.json.
public enum ClipboardHistoryLoad: Sendable, Equatable {
    case missing
    /// `dropped` items could not be decoded; the original file was kept at `backup`.
    case loaded([ClipboardItem], dropped: Int, backup: URL?)
    /// The file is not a history list. It was kept at `backup`; history starts empty.
    case corrupt(backup: URL?, detail: String)
    /// The file could not be opened; history starts empty and is not saved over it.
    case unreadable(String)
}

/// A CGImage made off the main actor. CGImage is immutable, so handing it over is safe.
struct ClipboardThumbnail: @unchecked Sendable {
    let image: CGImage
}

/// File IO for clipboard history, off the main actor (§7, C5): compact JSON, atomic
/// writes that report their errors, and a `.bak` copy before an unreadable file is replaced.
public actor ClipboardHistoryIO {
    public let paths: ClipboardPaths
    /// After a failed load the file is not overwritten until `allowOverwrite()`.
    private var mayOverwriteHistory = true

    public init(paths: ClipboardPaths) {
        self.paths = paths
    }

    public func load(now: Date = Date()) -> ClipboardHistoryLoad {
        let url = paths.historyFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            mayOverwriteHistory = false
            return .unreadable(error.localizedDescription)
        }
        guard let decoded = Self.decodeHistory(data) else {
            let backup = keepBackup(now: now)
            return .corrupt(backup: backup, detail: "history.json is not a list of clipboard items")
        }
        var items = decoded.items
        let backup = decoded.dropped > 0 ? keepBackup(now: now) : nil
        // Items from before image sizes were recorded count toward the budget too.
        for index in items.indices where items[index].kind == .image && items[index].imageByteCount == nil {
            if let name = items[index].imageBlobFilename {
                items[index].imageByteCount = fileSize(blobURL(name))
            }
        }
        if decoded.dropped == 0 {
            pruneOrphanedBlobs(keeping: Set(items.compactMap(\.imageBlobFilename)))
        }
        return .loaded(items, dropped: decoded.dropped, backup: backup)
    }

    /// Lets `save` replace a history file that could not be read, once the user chose to.
    public func allowOverwrite() {
        mayOverwriteHistory = true
    }

    public func save(_ items: [ClipboardItem]) throws {
        guard mayOverwriteHistory else { return }
        let data = try Self.encodeHistory(items)
        try FileManager.default.createDirectory(at: paths.baseDirectory, withIntermediateDirectories: true)
        try data.write(to: paths.historyFileURL, options: .atomic)
    }

    /// Writes a PNG and returns its file name.
    public func writeBlob(_ data: Data) throws -> String {
        try FileManager.default.createDirectory(at: paths.blobsDirectory, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).png"
        try data.write(to: blobURL(name), options: .atomic)
        return name
    }

    public func readBlob(_ name: String) throws -> Data {
        try Data(contentsOf: blobURL(name))
    }

    public func deleteBlobs(_ names: [String]) {
        for name in names {
            try? FileManager.default.removeItem(at: blobURL(name))
        }
    }

    func thumbnail(_ name: String, maxPixelSize: Int) -> ClipboardThumbnail? {
        guard let source = CGImageSourceCreateWithURL(blobURL(name) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return ClipboardThumbnail(image: image)
    }

    private func blobURL(_ name: String) -> URL {
        // Names come from history.json; never let one point outside the blobs folder.
        paths.blobsDirectory.appendingPathComponent((name as NSString).lastPathComponent)
    }

    private func fileSize(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
    }

    private func pruneOrphanedBlobs(keeping valid: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: paths.blobsDirectory.path) else { return }
        deleteBlobs(files.filter { !valid.contains($0) })
    }

    /// Copies history.json to `history.json.bak`, or a dated name when that exists.
    private func keepBackup(now: Date) -> URL? {
        let source = paths.historyFileURL
        var backup = source.appendingPathExtension("bak")
        if FileManager.default.fileExists(atPath: backup.path) {
            backup = paths.baseDirectory.appendingPathComponent("history.\(Int(now.timeIntervalSince1970)).json.bak")
        }
        do {
            if !FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.copyItem(at: source, to: backup)
            }
            return backup
        } catch {
            // Without a copy the original must not be replaced.
            mayOverwriteHistory = false
            return nil
        }
    }

    // MARK: Coding (pure)

    /// Decodes history, skipping items that do not decode. nil when the file is not a list.
    public nonisolated static func decodeHistory(_ data: Data) -> (items: [ClipboardItem], dropped: Int)? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let entries = try? decoder.decode([LenientItem].self, from: data) else { return nil }
        let items = entries.compactMap(\.item)
        return (items, entries.count - items.count)
    }

    /// Compact JSON; earlier versions wrote it pretty-printed, which decodes the same.
    public nonisolated static func encodeHistory(_ items: [ClipboardItem]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(items)
    }

    private struct LenientItem: Decodable {
        let item: ClipboardItem?

        init(from decoder: Decoder) throws {
            item = try? ClipboardItem(from: decoder)
        }
    }
}

/// Image work for the module's work queue (§9: never on main).
enum ClipboardImagePrep {
    struct Prepared: Sendable {
        let png: Data
        let width: Int
        let height: Int
        let hash: String
    }

    enum Failure: Error, CustomStringConvertible {
        case unreadable
        case tooManyPixels(Int, Int)
        case tooManyBytes(Int)
        case encodeFailed

        var isOverBudget: Bool {
            switch self {
            case .tooManyPixels, .tooManyBytes: return true
            case .unreadable, .encodeFailed: return false
            }
        }

        var description: String {
            switch self {
            case .unreadable: return "the image could not be read"
            case .tooManyPixels(let w, let h): return "\(w) × \(h) px is over the \(ClipboardBudget.maxImagePixels / 1_000_000) MP limit"
            case .tooManyBytes(let bytes): return "\(bytes / (1 << 20)) MiB is over the \(ClipboardBudget.maxImageBytes / (1 << 20)) MiB limit"
            case .encodeFailed: return String(localized: "PNG conversion failed")
            }
        }
    }

    /// Checks the size from the header, converts to PNG when needed, and hashes the PNG.
    static func prepare(_ data: Data, isPNG: Bool) throws -> Prepared {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else {
            throw Failure.unreadable
        }
        guard ClipboardBudget.admitsImage(width: width, height: height) else {
            throw Failure.tooManyPixels(width, height)
        }
        let png: Data
        if isPNG {
            png = data
        } else {
            guard let encoded = encode(source, type: .png) else { throw Failure.encodeFailed }
            png = encoded
        }
        guard ClipboardBudget.admitsImage(byteCount: png.count) else {
            throw Failure.tooManyBytes(png.count)
        }
        return Prepared(png: png, width: width, height: height, hash: ClipboardHash.fnv1a64Hex(data: png))
    }

    /// A TIFF copy of a stored PNG, for apps that only read TIFF from the pasteboard.
    static func tiff(fromPNG png: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return encode(source, type: .tiff)
    }

    private static func encode(_ source: CGImageSource, type: UTType) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, type.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

/// Clipboard history for the UI. Items live on the main actor; every file operation goes
/// through `ClipboardHistoryIO`. Saves are debounced and chained so they land in order.
@MainActor
@Observable
public final class ClipboardStore {
    public private(set) var items: [ClipboardItem] = []
    public private(set) var isLoaded = false
    /// Why history.json could not be used at load, for Settings.
    public private(set) var loadIssue: String?
    /// The last save error, cleared by the next successful save (C5).
    public private(set) var writeError: String?
    /// Pinned images alone exceed the storage budget (§9).
    public private(set) var pinnedImagesOverBudget = false
    /// history.json could not be read or backed up, so it is not overwritten until the
    /// user chooses `startFresh()`.
    public private(set) var isSavingBlocked = false
    private var thumbnailRevision = 0

    @ObservationIgnored public let io: ClipboardHistoryIO
    /// Reports every save: nil on success, the error message otherwise.
    @ObservationIgnored public var onSaveResult: ((String?) -> Void)?
    @ObservationIgnored private let thumbnailCache = NSCache<NSString, NSImage>()
    @ObservationIgnored private let appIconCache = NSCache<NSString, NSImage>()
    @ObservationIgnored private var loadingThumbnails: Set<String> = []
    @ObservationIgnored private var failedThumbnails: Set<String> = []
    @ObservationIgnored private var maxUnpinned = 200
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var writeChain: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    private static let saveDebounce: Duration = .milliseconds(250)

    public init(paths: ClipboardPaths = .standard) {
        self.io = ClipboardHistoryIO(paths: paths)
        thumbnailCache.countLimit = 48
        thumbnailCache.totalCostLimit = 24 * 1024 * 1024
        appIconCache.countLimit = 64
    }

    public var paths: ClipboardPaths { io.paths }

    /// Reads history.json once; later calls wait for the first.
    public func load() async {
        if let loadTask {
            await loadTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.io.load()
            self.apply(result)
        }
        loadTask = task
        await task.value
    }

    private func apply(_ result: ClipboardHistoryLoad) {
        isLoaded = true
        switch result {
        case .missing:
            loadIssue = nil
        case .loaded(let loaded, let dropped, let backup):
            items = loaded
            if dropped > 0 {
                loadIssue = String(localized: "\(dropped) items in the history could not be read and were skipped.")
                if let backup {
                    loadIssue? += " " + String(localized: "A copy of the file was kept as \(backup.lastPathComponent).")
                }
                RigLog.logger(RigModuleID.clipboard).error("skipped \(dropped) unreadable history items")
            } else {
                loadIssue = nil
            }
            applyLimits()
        case .corrupt(let backup, let detail):
            if let backup {
                loadIssue = String(localized: "Clipboard history could not be read, so it started empty. A copy was kept as \(backup.lastPathComponent).")
            } else {
                loadIssue = String(localized: "Clipboard history could not be read and no copy could be made, so Rig will not save over it.")
                isSavingBlocked = true
            }
            RigLog.logger(RigModuleID.clipboard).error("history unreadable (\(detail, privacy: .public)); started empty")
        case .unreadable(let detail):
            loadIssue = String(localized: "Clipboard history could not be opened (\(detail)). New copies are kept until Rig quits but not saved.")
            isSavingBlocked = true
            RigLog.logger(RigModuleID.clipboard).error("history could not be opened: \(detail, privacy: .public)")
        }
    }

    // MARK: Changes

    /// Set before `load()` so the first trim uses the user's limit, not the default.
    public func setMaxHistoryCount(_ count: Int) {
        maxUnpinned = max(10, count)
        guard isLoaded else { return }
        applyLimits()
    }

    /// The existing item with this content, moved to the top; false if there is none.
    public func promoteExisting(kind: ClipboardItemKind, contentHash: String, sourceBundleID: String?, sourceAppName: String?) -> Bool {
        guard let index = items.firstIndex(where: { $0.contentHash == contentHash && $0.kind == kind }) else { return false }
        var existing = items.remove(at: index)
        existing.copiedAt = Date()
        existing.sourceBundleID = sourceBundleID ?? existing.sourceBundleID
        existing.sourceAppName = sourceAppName ?? existing.sourceAppName
        items.insert(existing, at: 0)
        scheduleSave()
        return true
    }

    public func addOrPromote(_ newItem: ClipboardItem) {
        if let existingIdx = items.firstIndex(where: { $0.contentHash == newItem.contentHash && $0.kind == newItem.kind }) {
            var existing = items.remove(at: existingIdx)
            existing.copiedAt = newItem.copiedAt
            existing.sourceBundleID = newItem.sourceBundleID ?? existing.sourceBundleID
            existing.sourceAppName = newItem.sourceAppName ?? existing.sourceAppName
            if let dupBlob = newItem.imageBlobFilename, dupBlob != existing.imageBlobFilename {
                deleteBlobs([dupBlob])
            }
            items.insert(existing, at: 0)
        } else {
            items.insert(newItem, at: 0)
        }
        applyLimits()
        scheduleSave()
    }

    public func togglePin(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isPinned.toggle()
        applyLimits()
        scheduleSave()
    }

    public func delete(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: idx)
        discardBlobs(of: [removed])
        refreshBudgetFlag()
        scheduleSave()
    }

    public func clearUnpinned() {
        let toRemove = items.filter { !$0.isPinned }
        items.removeAll { !$0.isPinned }
        discardBlobs(of: toRemove)
        refreshBudgetFlag()
        scheduleSave()
    }

    public func clearAll() {
        let toRemove = items
        items.removeAll()
        discardBlobs(of: toRemove)
        thumbnailCache.removeAllObjects()
        pinnedImagesOverBudget = false
        scheduleSave()
    }

    /// Lets a history file that could not be opened be replaced from now on.
    public func startFresh() async {
        await io.allowOverwrite()
        loadIssue = nil
        isSavingBlocked = false
        scheduleSave()
    }

    private func applyLimits() {
        let result = ClipboardBudget.trim(items, maxUnpinned: maxUnpinned)
        pinnedImagesOverBudget = result.pinnedImagesOverBudget
        guard !result.removed.isEmpty else { return }
        items = result.kept
        discardBlobs(of: result.removed)
        scheduleSave()
    }

    private func refreshBudgetFlag() {
        pinnedImagesOverBudget = ClipboardBudget.trim(items, maxUnpinned: Int.max).pinnedImagesOverBudget
    }

    private func discardBlobs(of removed: [ClipboardItem]) {
        let names = removed.compactMap(\.imageBlobFilename)
        guard !names.isEmpty else { return }
        for name in names {
            forgetThumbnails(name)
        }
        deleteBlobs(names)
    }

    private func deleteBlobs(_ names: [String]) {
        let io = io
        let previous = writeChain
        writeChain = Task {
            await previous?.value
            await io.deleteBlobs(names)
        }
    }

    // MARK: Blobs and images

    /// Stores a PNG; nil (and logged) when the write fails.
    public func saveImageBlob(_ png: Data) async -> String? {
        do {
            return try await io.writeBlob(png)
        } catch {
            RigLog.logger(RigModuleID.clipboard).error("could not save an image: \(error.localizedDescription, privacy: .public)")
            onSaveResult?(String(localized: "Could not save an image (\(error.localizedDescription))."))
            return nil
        }
    }

    public func readImageBlob(_ name: String) async throws -> Data {
        try await io.readBlob(name)
    }

    public func blobURL(for filename: String) -> URL {
        paths.blobsDirectory.appendingPathComponent(filename)
    }

    /// The cached thumbnail, or nil while it loads off the main actor. Views redraw when it
    /// arrives.
    public func thumbnailImage(for item: ClipboardItem, maxPixelSize: Int = 360) -> NSImage? {
        guard let filename = item.imageBlobFilename else { return nil }
        _ = thumbnailRevision
        let key = "\(filename)_\(maxPixelSize)"
        if let cached = thumbnailCache.object(forKey: key as NSString) {
            return cached
        }
        guard !loadingThumbnails.contains(key), !failedThumbnails.contains(key) else { return nil }
        loadingThumbnails.insert(key)
        let io = io
        Task { @MainActor [weak self] in
            let made = await io.thumbnail(filename, maxPixelSize: maxPixelSize)
            guard let self else { return }
            self.loadingThumbnails.remove(key)
            guard let made else {
                self.failedThumbnails.insert(key)
                return
            }
            let image = NSImage(cgImage: made.image, size: NSSize(width: made.image.width, height: made.image.height))
            let (cost, overflow) = made.image.width.multipliedReportingOverflow(by: made.image.height)
            self.thumbnailCache.setObject(image, forKey: key as NSString, cost: overflow ? Int.max / 4 : cost * 4)
            self.thumbnailRevision &+= 1
        }
        return nil
    }

    private func forgetThumbnails(_ filename: String) {
        for size in [80, 360, 640] {
            thumbnailCache.removeObject(forKey: "\(filename)_\(size)" as NSString)
        }
        failedThumbnails = failedThumbnails.filter { !$0.hasPrefix(filename) }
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

    // MARK: Saving

    private func scheduleSave() {
        guard isLoaded else { return }
        dirty = true
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.saveDebounce)
            guard !Task.isCancelled else { return }
            self?.writePending()
        }
    }

    private func writePending() {
        guard dirty, isLoaded else { return }
        dirty = false
        let snapshot = items
        let io = io
        let previous = writeChain
        writeChain = Task { @MainActor [weak self] in
            await previous?.value
            let failure: String?
            do {
                try await io.save(snapshot)
                failure = nil
            } catch {
                failure = error.localizedDescription
                RigLog.logger(RigModuleID.clipboard).error("could not save history: \(error.localizedDescription, privacy: .public)")
            }
            guard let self else { return }
            self.writeError = failure.map { String(localized: "Clipboard history could not be saved (\($0)).") }
            self.onSaveResult?(self.writeError)
        }
    }

    /// Writes pending changes and waits for every queued file operation.
    public func flush() async {
        saveTask?.cancel()
        saveTask = nil
        writePending()
        await writeChain?.value
    }
}
