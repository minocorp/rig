import Foundation
import Synchronization

/// Watches a file or directory and survives its target being deleted, renamed, replaced
/// atomically or made unreadable (A7, M9). When the target goes away, or cannot be opened
/// (it does not exist yet, or Full Disk Access is missing), the watch re-arms itself with
/// back-off from 0.5 s to 30 s. `onChange` is debounced and runs on `queue`.
public final class FileWatcher: Sendable {
    private struct State {
        var source: (any DispatchSourceFileSystemObject)?
        var cancelled = false
        var rearmAttempt = 0
        var fireGeneration: UInt64 = 0
    }

    public let url: URL
    private let queue: DispatchQueue
    private let debounce: Double
    private let onChange: @Sendable () -> Void
    private let state = Mutex(State())

    public init(url: URL, queue: DispatchQueue, debounce: Duration = .milliseconds(300), onChange: @escaping @Sendable () -> Void) {
        self.url = url
        self.queue = queue
        self.debounce = Double(debounce.components.seconds) + Double(debounce.components.attoseconds) / 1e18
        self.onChange = onChange
    }

    deinit {
        cancel()
    }

    public func start() {
        queue.async { [self] in arm() }
    }

    public func cancel() {
        let source = state.withLock { s -> (any DispatchSourceFileSystemObject)? in
            s.cancelled = true
            let value = s.source
            s.source = nil
            return value
        }
        source?.cancel()
    }

    private func arm() {
        guard !state.withLock({ $0.cancelled }) else { return }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else {
            scheduleRearm()
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend, .attrib, .link, .revoke],
            queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            let events = source.data
            if events.contains(.delete) || events.contains(.rename) || events.contains(.revoke) {
                // The inode we watch is gone or replaced; watch whatever is at the path now.
                let current = self.state.withLock { s -> (any DispatchSourceFileSystemObject)? in
                    let value = s.source
                    s.source = nil
                    return value
                }
                current?.cancel()
                self.scheduleFire()
                self.scheduleRearm(immediate: true)
            } else {
                self.scheduleFire()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        let keep = state.withLock { s -> Bool in
            guard !s.cancelled else { return false }
            s.source = source
            s.rearmAttempt = 0
            return true
        }
        source.resume()
        if !keep {
            source.cancel()
        }
    }

    private func scheduleRearm(immediate: Bool = false) {
        let delay = state.withLock { s -> Double? in
            guard !s.cancelled else { return nil }
            let delay = immediate ? 0.5 : min(0.5 * pow(2, Double(min(s.rearmAttempt, 6))), 30)
            s.rearmAttempt += 1
            return delay
        }
        guard let delay else { return }
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.arm() }
    }

    private func scheduleFire() {
        let generation = state.withLock { s -> UInt64 in
            s.fireGeneration &+= 1
            return s.fireGeneration
        }
        queue.asyncAfter(deadline: .now() + debounce) { [weak self] in
            guard let self else { return }
            let current = self.state.withLock { !$0.cancelled && $0.fireGeneration == generation }
            if current {
                self.onChange()
            }
        }
    }
}
