import Foundation

/// Size limits for clipboard history (§9, C3).
public enum ClipboardBudget {
    /// A text item larger than this is not recorded.
    public static let maxTextBytes = 1 << 20
    /// An image with more pixels than this is not recorded.
    public static let maxImagePixels = 40_000_000
    /// An image whose PNG is larger than this is not recorded.
    public static let maxImageBytes = 50 << 20
    /// All stored images together, pinned ones included.
    public static let maxStoredImageBytes: Int64 = 1 << 30

    public static func admitsText(byteCount: Int) -> Bool {
        byteCount <= maxTextBytes
    }

    public static func admitsImage(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0 else { return false }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        return !overflow && pixels <= maxImagePixels
    }

    public static func admitsImage(byteCount: Int) -> Bool {
        byteCount <= maxImageBytes
    }

    public struct TrimResult: Equatable, Sendable {
        public var kept: [ClipboardItem]
        public var removed: [ClipboardItem]
        /// Pinned images alone are over the storage budget; Settings warns about it.
        public var pinnedImagesOverBudget: Bool
    }

    /// Applies the item limit and the image storage budget to newest-first `items`.
    ///
    /// Pinned items are always kept. Unpinned items past `maxUnpinned` are dropped, then
    /// the oldest unpinned images go until all stored images fit `maxImageBytes`.
    public static func trim(
        _ items: [ClipboardItem],
        maxUnpinned: Int,
        maxImageBytes: Int64 = maxStoredImageBytes
    ) -> TrimResult {
        let limit = max(0, maxUnpinned)
        var kept: [ClipboardItem] = []
        var removed: [ClipboardItem] = []
        var unpinnedSeen = 0
        for item in items {
            if item.isPinned {
                kept.append(item)
            } else if unpinnedSeen < limit {
                unpinnedSeen += 1
                kept.append(item)
            } else {
                removed.append(item)
            }
        }

        var total = kept.reduce(Int64(0)) { $0 + imageBytes($1) }
        let pinnedTotal = kept.filter(\.isPinned).reduce(Int64(0)) { $0 + imageBytes($1) }
        if total > maxImageBytes {
            var index = kept.count - 1
            while total > maxImageBytes, index >= 0 {
                let item = kept[index]
                if !item.isPinned, item.kind == .image {
                    total -= imageBytes(item)
                    removed.append(item)
                    kept.remove(at: index)
                }
                index -= 1
            }
        }
        return TrimResult(kept: kept, removed: removed, pinnedImagesOverBudget: pinnedTotal > maxImageBytes)
    }

    static func imageBytes(_ item: ClipboardItem) -> Int64 {
        guard item.kind == .image else { return 0 }
        return Int64(max(0, item.imageByteCount ?? 0))
    }
}

/// What one pasteboard change produced.
public enum PasteboardCaptureOutcome: Equatable, Sendable {
    /// An item was recorded, or is being prepared (images).
    case recorded
    /// Nothing to record by design: a private item, an excluded app, a cleared pasteboard,
    /// or only types Rig does not keep.
    case ignored
    /// Over the size budget (§9); logged, not a failure.
    case tooLarge
    /// The pasteboard changed and offered text, an image or files, but reading them gave
    /// nothing. Pasteboard privacy settings can do this (C2).
    case unreadable

    /// Classifies a change after the reads. `types` is nil when the pasteboard did not
    /// even list its types.
    public static func classify(typesListed: Bool, offersSupportedType: Bool, readSomething: Bool) -> PasteboardCaptureOutcome {
        guard typesListed else { return .unreadable }
        if readSomething { return .recorded }
        return offersSupportedType ? .unreadable : .ignored
    }
}

/// Counts pasteboard changes that could not be read, so a silent stop shows up as module
/// health instead of an unchanged history (C2).
public struct PasteboardReadHealth: Equatable, Sendable {
    /// Consecutive unreadable changes before the module reports itself degraded.
    public static let threshold = 3

    public private(set) var consecutiveFailures = 0
    public private(set) var totalFailures = 0

    public init() {}

    public var isDegraded: Bool { consecutiveFailures >= Self.threshold }

    public mutating func record(_ outcome: PasteboardCaptureOutcome) {
        switch outcome {
        case .unreadable:
            consecutiveFailures += 1
            totalFailures += 1
        case .recorded:
            consecutiveFailures = 0
        case .ignored, .tooLarge:
            break
        }
    }
}

/// When to send ⌘V after choosing an item: only once the app that should receive it is
/// frontmost (§8, C10).
public enum AutoPastePolicy {
    public enum Step: Equatable, Sendable {
        case wait
        case paste
        case giveUp
    }

    /// Before posting ⌘V, wait at least this long after activating the target app.
    public static let minimumDelayAfterActivation: Duration = .milliseconds(95)
    /// For the plain-text hotkey, where the target is already frontmost.
    public static let minimumDelayInPlace: Duration = .milliseconds(60)
    /// Give up if the target is not frontmost by then.
    public static let timeout: Duration = .milliseconds(800)
    public static let pollInterval: Duration = .milliseconds(15)

    public static func step(
        targetPID: pid_t,
        frontmostPID: pid_t?,
        targetTerminated: Bool,
        elapsed: Duration,
        minimumDelay: Duration,
        timeout: Duration = AutoPastePolicy.timeout
    ) -> Step {
        if targetTerminated || targetPID <= 0 { return .giveUp }
        if frontmostPID == targetPID, elapsed >= minimumDelay { return .paste }
        if elapsed >= timeout { return .giveUp }
        return .wait
    }
}

/// FNV-1a, the content hash history entries have always used, so dedupe keeps matching
/// items written by earlier versions.
public enum ClipboardHash {
    public static func fnv1a64Hex(_ string: String) -> String {
        var copy = string
        let hash = copy.withUTF8 { fnv1a64($0) }
        return hex(hash)
    }

    public static func fnv1a64Hex(data: Data) -> String {
        let hash = data.withUnsafeBytes { fnv1a64($0) }
        return hex(hash)
    }

    static func fnv1a64(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return hash
    }

    static func fnv1a64(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt64 {
        fnv1a64(UnsafeRawBufferPointer(bytes))
    }

    private static func hex(_ value: UInt64) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: max(0, 16 - digits.count)) + digits
    }
}
