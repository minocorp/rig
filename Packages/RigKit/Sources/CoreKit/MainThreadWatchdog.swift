import Foundation
import Synchronization

/// A hang of the main thread (§10.3).
public struct HangEvent: Codable, Sendable, Equatable {
    public let time: Date
    /// How long the main thread had not answered when the hang was reported.
    public let durationMs: Int
    public let moduleID: String?
    public let label: String?

    public init(time: Date, durationMs: Int, moduleID: String?, label: String?) {
        self.time = time
        self.durationMs = durationMs
        self.moduleID = moduleID
        self.label = label
    }
}

/// Pings the main thread every `interval` from a background queue. When the main thread
/// does not answer within `threshold`, reports one `HangEvent` naming the callback that
/// `ActivityTracker.main` says is running. One hang is reported once, however long it lasts.
public final class MainThreadWatchdog: Sendable {
    private struct State {
        var timer: (any DispatchSourceTimer)?
        var pingSentAt: UInt64?
        var reported = false
    }

    private let queue = DispatchQueue(label: RigQueueLabel.core("watchdog"), qos: .utility)
    private let state = Mutex(State())
    private let tracker: ActivityTracker
    private let interval: Duration
    private let threshold: Duration
    private let onHang: @Sendable (HangEvent) -> Void

    public init(
        tracker: ActivityTracker = .main,
        interval: Duration = .milliseconds(500),
        threshold: Duration = .seconds(2),
        onHang: @escaping @Sendable (HangEvent) -> Void
    ) {
        self.tracker = tracker
        self.interval = interval
        self.threshold = threshold
        self.onHang = onHang
    }

    public func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let nanos = Int(clamping: interval.components.seconds * 1_000_000_000
            + interval.components.attoseconds / 1_000_000_000)
        timer.schedule(deadline: .now() + .nanoseconds(nanos), repeating: .nanoseconds(nanos), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.tick() }
        let previous = state.withLock { s -> (any DispatchSourceTimer)? in
            let old = s.timer
            s = State()
            s.timer = timer
            return old
        }
        previous?.cancel()
        timer.resume()
    }

    public func stop() {
        let timer = state.withLock { s -> (any DispatchSourceTimer)? in
            let old = s.timer
            s = State()
            return old
        }
        timer?.cancel()
    }

    private func tick() {
        let now = DispatchTime.now().uptimeNanoseconds
        let thresholdNanos = UInt64(clamping: threshold.components.seconds) * 1_000_000_000
            + UInt64(clamping: threshold.components.attoseconds / 1_000_000_000)
        enum Action { case ping, report(UInt64), none }
        let action: Action = state.withLock { s in
            guard let sent = s.pingSentAt else {
                s.pingSentAt = now
                return .ping
            }
            let waited = now &- sent
            if waited >= thresholdNanos, !s.reported {
                s.reported = true
                return .report(waited)
            }
            return .none
        }
        switch action {
        case .ping:
            DispatchQueue.main.async { [weak self] in
                self?.state.withLock { s in
                    s.pingSentAt = nil
                    s.reported = false
                }
            }
        case .report(let waited):
            let activity = tracker.snapshot
            let event = HangEvent(
                time: Date(),
                durationMs: Int(clamping: waited / 1_000_000),
                moduleID: activity?.moduleID,
                label: activity?.label
            )
            RigLog.watchdog.error("main thread hang \(event.durationMs)ms in \(event.moduleID ?? "core", privacy: .public).\(event.label ?? "?", privacy: .public)")
            onHang(event)
        case .none:
            break
        }
    }
}

/// Appends small JSON lines to a diagnostics file off the main thread, keeping the file
/// under `maxBytes` by dropping its older half.
public final class DiagnosticsLog: Sendable {
    private let url: URL
    private let maxBytes: Int
    private let queue: DispatchQueue

    public init(url: URL, maxBytes: Int = 256 * 1024) {
        self.url = url
        self.maxBytes = maxBytes
        self.queue = DispatchQueue(label: RigQueueLabel.core("diagnostics"), qos: .utility)
    }

    public func append<T: Encodable & Sendable>(_ record: T) {
        let url = url
        let maxBytes = maxBytes
        queue.async {
            guard var line = try? JSONEncoder.diagnostics.encode(record) else { return }
            line.append(0x0A)
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                let size = (try? handle.seekToEnd()) ?? 0
                if size + UInt64(line.count) > UInt64(maxBytes),
                   let existing = try? Data(contentsOf: url) {
                    let keep = existing.suffix(maxBytes / 2)
                    let trimmed = keep.firstIndex(of: 0x0A).map { keep[keep.index(after: $0)...] } ?? keep
                    try? (Data(trimmed) + line).write(to: url, options: .atomic)
                } else {
                    try? handle.write(contentsOf: line)
                }
            } else {
                try? line.write(to: url, options: .atomic)
            }
        }
    }
}

extension JSONEncoder {
    static var diagnostics: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
