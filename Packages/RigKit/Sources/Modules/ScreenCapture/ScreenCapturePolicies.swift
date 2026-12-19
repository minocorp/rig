import AVFoundation
import CoreKit
import Foundation

// Pure decisions of the ScreenCapture module, kept free of AppKit and ScreenCaptureKit so
// they can be unit tested.

// MARK: - Recording lifecycle (S2)

/// Where the recording engine is. Only `idle` may start a recording, so a second start
/// while the first one still waits for ScreenCaptureKit is refused instead of running two
/// streams (S2). A stop or cancel that arrives while the stream starts is kept and applied
/// as soon as it runs.
struct RecordingLifecycle: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case starting
        case recording
        case finishing
    }

    enum StopKind: Equatable, Sendable {
        /// Finish the file and keep it.
        case stop
        /// Discard the file.
        case cancel
    }

    enum StopDecision: Equatable, Sendable {
        /// The recording ran; it is now finishing and the caller tears it down.
        case finishNow(StopKind)
        /// The recording is still starting; the request is applied once it runs.
        case deferred
        case ignored
    }

    private(set) var phase: Phase = .idle
    private(set) var pendingStop: StopKind?

    /// Claims the engine for a new recording. False while another one starts, runs or finishes.
    mutating func beginStart() -> Bool {
        guard phase == .idle else { return false }
        phase = .starting
        pendingStop = nil
        return true
    }

    mutating func request(_ kind: StopKind) -> StopDecision {
        switch phase {
        case .idle, .finishing:
            return .ignored
        case .starting:
            // A cancel is never downgraded to a stop.
            if pendingStop != .cancel {
                pendingStop = kind
            }
            return .deferred
        case .recording:
            phase = .finishing
            return .finishNow(kind)
        }
    }

    /// The stream runs. Returns a stop or cancel that arrived while it started.
    mutating func startSucceeded() -> StopKind? {
        guard phase == .starting else { return nil }
        phase = .recording
        let pending = pendingStop
        pendingStop = nil
        return pending
    }

    /// The start failed or was abandoned. Returns what was pending; a cancel means the
    /// user asked for it, so the failure is not an error to report.
    @discardableResult
    mutating func startFailed() -> StopKind? {
        guard phase == .starting else { return nil }
        phase = .idle
        let pending = pendingStop
        pendingStop = nil
        return pending
    }

    mutating func finished() {
        guard phase == .finishing else { return }
        phase = .idle
    }
}

// MARK: - Finishing the MP4 writer (S1)

/// What to do with the MP4 writer at Stop. AVFoundation raises an Objective-C exception,
/// which nothing catches on a GCD queue, when `finishWriting` or `markAsFinished` runs on a
/// writer whose status is not `.writing` (S1). A failed writer is never finished: its
/// partial file is unplayable, so it is removed and the writer's error is reported.
enum WriterFinishDecision: Equatable, Sendable {
    case finish
    /// Writing works but nothing was appended.
    case discardEmpty
    /// The writer failed or was already finished or cancelled.
    case discardFailed

    static func decide(status: AVAssetWriter.Status, sessionStarted: Bool, framesWritten: Int) -> WriterFinishDecision {
        guard status == .writing else { return .discardFailed }
        guard sessionStarted, framesWritten > 0 else { return .discardEmpty }
        return .finish
    }

    /// `cancelWriting()` is only called on a writer that is writing; for the other states
    /// it is a no-op at best.
    static func mayCancel(_ status: AVAssetWriter.Status) -> Bool {
        status == .writing
    }
}

// MARK: - GIF budget (S3)

/// Limits of a GIF recording (§9, S3). Every GIF frame stays in memory until the file is
/// finalized, and finalizing needs about 2.8 times the raw frame bytes at once (measured
/// with ImageIO on macOS 27.3: 300 frames of 1080 × 608 px peaked at 2.1 GB). So besides
/// the 60-second cap, the frame count is limited by an estimated finalize peak.
enum GIFRecordingBudget {
    enum Reason: Equatable, Sendable {
        case duration
        case memory
    }

    struct Limit: Equatable, Sendable {
        let frames: Int
        let reason: Reason
    }

    static let maxDuration: Duration = .seconds(60)
    static let maxDurationSeconds = 60
    /// Estimated finalize peak per raw frame byte, rounded up from the measured 2.8.
    static let finalizePeakFactor = 3
    static let minimumMemoryBudget = 1 << 30
    static let maximumMemoryBudget = 4 << 30

    /// A quarter of the Mac's memory, between 1 and 4 GiB.
    static func memoryBudget(physicalMemory: UInt64) -> Int {
        let quarter = physicalMemory / 4
        let clamped = min(max(quarter, UInt64(minimumMemoryBudget)), UInt64(maximumMemoryBudget))
        return Int(clamped)
    }

    static func limit(width: Int, height: Int, fps: Int, physicalMemory: UInt64) -> Limit {
        let byDuration = maxDurationSeconds * fps.clamped(to: 1...120)
        let w = width.clamped(to: 1...65_536)
        let h = height.clamped(to: 1...65_536)
        let peakPerFrame = w * h * 4 * finalizePeakFactor
        let byMemory = max(1, memoryBudget(physicalMemory: physicalMemory) / peakPerFrame)
        if byMemory < byDuration {
            return Limit(frames: byMemory, reason: .memory)
        }
        return Limit(frames: byDuration, reason: .duration)
    }
}

// MARK: - Scrolling capture session (S8, S9)

/// One scrolling capture at a time. Each session gets a token; cleanup from an older
/// session (a cancelled task that resumes late) cannot end a newer one (S8). Pressing the
/// hotkey while a stop is already pending force-cancels a session whose capture call is
/// stuck (S9).
struct ScrollingSession: Equatable, Sendable {
    enum HotkeyAction: Equatable, Sendable {
        case start
        case requestStop
        case forceCancel
    }

    private(set) var generation: UInt64 = 0
    private(set) var isActive = false
    private(set) var stopRequested = false

    var hotkeyAction: HotkeyAction {
        guard isActive else { return .start }
        return stopRequested ? .forceCancel : .requestStop
    }

    mutating func begin() -> UInt64 {
        generation &+= 1
        isActive = true
        stopRequested = false
        return generation
    }

    mutating func requestStop() {
        guard isActive else { return }
        stopRequested = true
    }

    /// Whether `token` is the running session.
    func owns(_ token: UInt64) -> Bool {
        isActive && token == generation
    }

    /// Whether the session of `token` should capture another frame.
    func shouldContinue(_ token: UInt64) -> Bool {
        owns(token) && !stopRequested
    }

    /// Ends the session of `token`. False when it already ended or a newer one replaced
    /// it; the caller must then leave the UI alone.
    mutating func end(_ token: UInt64) -> Bool {
        guard owns(token) else { return false }
        isActive = false
        stopRequested = false
        return true
    }
}

// MARK: - Clipboard (S4)

enum CaptureClipboardPolicy {
    static let maxTIFFEdge = 8_192
    static let maxTIFFPixels = 24_000_000

    /// The clipboard gets PNG always and TIFF only for images up to 24 MP and 8192 px a side.
    /// TIFF is uncompressed: a 5120 × 16384 scrolling capture would be 335 MB (S4).
    static func includesTIFF(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0, width <= maxTIFFEdge, height <= maxTIFFEdge else { return false }
        return width * height <= maxTIFFPixels
    }
}

// MARK: - Files

enum CaptureFileNaming {
    /// `<base>.<ext>`, or `<base>-2.<ext>`, `-3`… when taken, so a new capture or
    /// recording never replaces one made in the same second.
    static func uniqueURL(in directory: URL, base: String, ext: String, exists: (URL) -> Bool) -> URL {
        let first = directory.appendingPathComponent("\(base).\(ext)")
        if !exists(first) { return first }
        for index in 2...999 {
            let candidate = directory.appendingPathComponent("\(base)-\(index).\(ext)")
            if !exists(candidate) { return candidate }
        }
        return directory.appendingPathComponent("\(base)-\(UUID().uuidString).\(ext)")
    }
}

/// Quick Access thumbnails write a PNG for dragging (S5). Only files that are positively
/// ours are deleted: a `Capture-*.png` directly inside the RigQuickAccess temp folder.
enum QuickAccessTempFiles {
    static let folderName = "RigQuickAccess"
    static let filePrefix = "Capture-"

    static func isOwned(_ url: URL, directory: URL) -> Bool {
        let file = url.standardizedFileURL
        guard file.deletingLastPathComponent().path == directory.standardizedFileURL.path else { return false }
        let name = file.lastPathComponent
        return name.hasPrefix(filePrefix) && file.pathExtension.lowercased() == "png"
    }
}
