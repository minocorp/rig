import CoreGraphics
import CoreKit
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

enum ScreenCaptureError: LocalizedError {
    case displayNotFound
    case pngEncodingFailed
    case timedOut
    case notRunning

    var errorDescription: String? {
        switch self {
        case .displayNotFound: return String(localized: "No matching display found.")
        case .pngEncodingFailed: return String(localized: "Could not encode screenshot as PNG.")
        case .timedOut: return String(localized: "Screen capture did not respond in time.")
        case .notRunning: return String(localized: "Screen Capture is not running.")
        }
    }
}

/// ScreenCaptureKit calls with a deadline (S9). The calls cannot be cancelled; past the
/// deadline the caller gets `ScreenCaptureError.timedOut` and the late result is dropped.
enum CaptureDeadline {
    static let standard: Duration = .seconds(10)
    static let scrollingFrame: Duration = .seconds(5)
    static let stopStream: Duration = .seconds(5)

    static func run<T: Sendable>(_ timeout: Duration, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        do {
            return try await withTimeout(timeout, operation)
        } catch is TimeoutError {
            throw ScreenCaptureError.timedOut
        }
    }
}

// Blocking image encoding and file IO. Everything here runs on the module's work queue
// through `rt.blocking` (§3.2, S4), or on the recorder's own writer queue; never on main.

struct EncodedCapture: Sendable {
    let png: Data
    let tiff: Data?
}

enum CaptureImageCodec {
    static func data(_ image: CGImage, type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func png(_ image: CGImage) throws -> Data {
        guard let png = data(image, type: .png) else { throw ScreenCaptureError.pngEncodingFailed }
        return png
    }
}

enum CaptureFiles {
    /// Writes a screenshot as `Rig-Capture-<stamp>.png` (or `-2`, `-3`… when taken).
    static func writeCapture(_ png: Data, to directory: URL, stamp: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = CaptureFileNaming.uniqueURL(in: directory, base: "Rig-Capture-\(stamp)", ext: "png") {
            FileManager.default.fileExists(atPath: $0.path)
        }
        try png.write(to: url, options: .atomic)
        return url
    }
}

/// The PNG files Quick Access hands to drag and drop (S5).
enum QuickAccessTempStore {
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(QuickAccessTempFiles.folderName, isDirectory: true)
    }

    static func write(_ png: Data, stamp: String) throws -> URL {
        let dir = directory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = CaptureFileNaming.uniqueURL(in: dir, base: "\(QuickAccessTempFiles.filePrefix)\(stamp)", ext: "png") {
            FileManager.default.fileExists(atPath: $0.path)
        }
        try png.write(to: url, options: .atomic)
        return url
    }

    static func remove(_ url: URL) {
        guard QuickAccessTempFiles.isOwned(url, directory: directory) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Deletes every thumbnail file left by an earlier run.
    static func sweep() {
        let dir = directory
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names {
            remove(dir.appendingPathComponent(name))
        }
    }
}

/// Hands a value made on the work queue to a caller that may have stopped waiting
/// (`rt.blocking` timed out). Whichever side comes second cleans up: `deliver` returns
/// false when the caller is gone, `abandon` returns a value that arrived anyway.
final class Handoff<Value: Sendable>: Sendable {
    private struct State {
        var value: Value?
        var abandoned = false
    }

    private let state = Mutex(State())

    init() {}

    func deliver(_ value: Value) -> Bool {
        state.withLock { state in
            guard !state.abandoned else { return false }
            state.value = value
            return true
        }
    }

    func abandon() -> Value? {
        state.withLock { state in
            state.abandoned = true
            let value = state.value
            state.value = nil
            return value
        }
    }
}

/// Carries a ScreenCaptureKit object, which is not marked Sendable, out of a timed call.
/// The objects carried (`SCShareableContent`) are immutable snapshots.
struct CaptureObjectBox<T>: @unchecked Sendable {
    let value: T
}
