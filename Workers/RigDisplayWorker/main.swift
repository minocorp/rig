import Foundation
import os
import PlatformCBridge
import RigIPC
import Synchronization

private let log = Logger(subsystem: "ai.minocorp.rig", category: "display-worker")

/// Ends the worker when one DDC call hangs. `IOAVServiceReadI2C` can block for good on a
/// sleeping or unusual monitor, and every later call would wait behind it on the serial
/// queue (D5). launchd starts a fresh worker on the next message, and the app's XPCClient
/// retries a call that the exit interrupted once. A healthy call takes well under a second.
final class HangWatchdog: @unchecked Sendable {
    private struct Busy {
        let label: String
        let since: ContinuousClock.Instant
    }

    private let busy = Mutex<Busy?>(nil)
    private let limit: Duration
    private let timer: DispatchSourceTimer

    init(limit: Duration) {
        self.limit = limit
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "ai.minocorp.rig.display-worker.watchdog", qos: .utility))
        timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2), leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.check() }
        timer.resume()
    }

    func run<T>(_ label: String, _ body: () -> T) -> T {
        busy.withLock { $0 = Busy(label: label, since: .now) }
        defer { busy.withLock { $0 = nil } }
        return body()
    }

    private func check() {
        guard let current = busy.withLock({ $0 }) else { return }
        let elapsed = ContinuousClock.now - current.since
        guard elapsed > limit else { return }
        let seconds = elapsed.components.seconds
        log.fault("\(current.label, privacy: .public) has been running for \(seconds) s; exiting so launchd starts a fresh worker")
        // _exit, not exit: atexit work could wait on the thread that hangs.
        _exit(EXIT_FAILURE)
    }
}

final class DisplayWorkerService: NSObject, RigDisplayWorkerProtocol, @unchecked Sendable {
    private typealias ListReply = @Sendable (Data?) -> Void

    private let queue = DispatchQueue(label: "ai.minocorp.rig.display-worker.ddc", qos: .userInitiated)
    private let watchdog = HangWatchdog(limit: .seconds(10))
    /// Callers of the enumeration that has not started yet. At most one enumeration waits
    /// behind the running one; later requests join it instead of queueing their own (D5).
    private let waitingListReplies = Mutex<[ListReply]?>(nil)
    // Only touched on `queue`. Keyed by display handle.
    private var cachedBrightness: [UInt32: (percent: Int, maxVal: Int)] = [:]
    private var cachedVolume: [UInt32: (percent: Int, maxVal: Int)] = [:]

    func listExternalDisplays(reply: @escaping @Sendable (Data?) -> Void) {
        let schedule = waitingListReplies.withLock { waiting -> Bool in
            if waiting != nil {
                waiting?.append(reply)
                return false
            }
            waiting = [reply]
            return true
        }
        guard schedule else { return }
        queue.async {
            let replies = self.waitingListReplies.withLock { waiting -> [ListReply] in
                let all = waiting ?? []
                waiting = nil
                return all
            }
            let data = self.enumerate()
            for reply in replies {
                reply(data)
            }
        }
    }

    private func enumerate() -> Data? {
        var buffer = Array(repeating: RigDDCDisplayInfo(), count: 8)
        let capacity = buffer.count
        let reported = watchdog.run("enumerate") {
            RigDDCEnumerateExternalDisplays(&buffer, Int32(capacity))
        }
        let count = min(max(0, Int(reported)), capacity)
        var result: [ExternalDisplayDescriptor] = []

        for raw in buffer.prefix(count) {
            let name = withUnsafeBytes(of: raw.name) { bytes -> String in
                let trimmed = bytes.prefix { $0 != 0 }
                return String(decoding: trimmed, as: UTF8.self)
            }
            let handle = raw.index

            var brightness = cachedBrightness[handle]?.percent ?? 75
            var brightnessMax = cachedBrightness[handle]?.maxVal ?? 100
            var volume = cachedVolume[handle]?.percent ?? 50
            var volumeMax = cachedVolume[handle]?.maxVal ?? 100
            var isMuted = false
            var inputSource = 0

            if raw.supportsDDC {
                if let value = read(handle, 0x10), value.max > 0 {
                    brightnessMax = Int(value.max)
                    brightness = Int(RigDDCPercent(value.current, value.max))
                    cachedBrightness[handle] = (brightness, brightnessMax)
                }
                if let value = read(handle, 0x62), value.max > 0 {
                    volumeMax = Int(value.max)
                    volume = Int(RigDDCPercent(value.current, value.max))
                    cachedVolume[handle] = (volume, volumeMax)
                }
                if let value = read(handle, 0x8D) {
                    isMuted = value.current == 1
                }
                if let value = read(handle, 0x60) {
                    inputSource = Int(value.current & 0xFF)
                }
            }

            result.append(ExternalDisplayDescriptor(
                index: handle,
                cgDisplayID: raw.cgDisplayID,
                vendorID: raw.vendorID,
                productID: raw.productID,
                name: name,
                supportsDDC: raw.supportsDDC,
                brightness: max(0, min(100, brightness)),
                brightnessMax: max(1, brightnessMax),
                volume: max(0, min(100, volume)),
                volumeMax: max(1, volumeMax),
                isMuted: isMuted,
                inputSource: inputSource
            ))
        }

        do {
            return try JSONEncoder().encode(result)
        } catch {
            log.error("could not encode the display list: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func read(_ handle: UInt32, _ code: UInt8) -> (current: UInt16, max: UInt16)? {
        var current: UInt16 = 0
        var maximum: UInt16 = 0
        let ok = watchdog.run("read VCP \(code)") {
            RigDDCReadVCP(handle, code, &current, &maximum)
        }
        return ok ? (current, maximum) : nil
    }

    private func write(_ handle: UInt32, _ code: UInt8, _ value: UInt16) -> Bool {
        watchdog.run("write VCP \(code)") {
            RigDDCWriteVCP(handle, code, value)
        }
    }

    /// The maximum to scale against: the caller's, else the last one read, kept in 1...65535
    /// so the scaled value always fits a VCP word (D10).
    private static func effectiveMax(_ requested: Int, cached: Int?) -> Int {
        let candidate = requested > 0 ? requested : (cached ?? 100)
        return min(Int(UInt16.max), max(1, candidate))
    }

    func setBrightness(displayIndex: UInt32, percent: Int, maxValue: Int, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let clamped = max(0, min(100, percent))
            let effectiveMax = Self.effectiveMax(maxValue, cached: self.cachedBrightness[displayIndex]?.maxVal)
            self.cachedBrightness[displayIndex] = (clamped, effectiveMax)
            let value = RigDDCScaledValue(Int64(clamped), Int64(effectiveMax))
            reply(self.write(displayIndex, 0x10, value))
        }
    }

    func setVolume(displayIndex: UInt32, percent: Int, maxValue: Int, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let clamped = max(0, min(100, percent))
            let effectiveMax = Self.effectiveMax(maxValue, cached: self.cachedVolume[displayIndex]?.maxVal)
            self.cachedVolume[displayIndex] = (clamped, effectiveMax)
            let value = RigDDCScaledValue(Int64(clamped), Int64(effectiveMax))
            reply(self.write(displayIndex, 0x62, value))
        }
    }

    func setMuted(displayIndex: UInt32, muted: Bool, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            reply(self.write(displayIndex, 0x8D, muted ? 1 : 2))
        }
    }

    func setInputSource(displayIndex: UInt32, sourceCode: UInt16, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            reply(self.write(displayIndex, 0x60, sourceCode))
        }
    }
}

final class DisplayWorkerDelegate: NSObject, NSXPCListenerDelegate {
    private let service = DisplayWorkerService()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: RigDisplayWorkerProtocol.self)
        newConnection.exportedObject = service
        newConnection.resume()
        return true
    }
}

let delegate = DisplayWorkerDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
