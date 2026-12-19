import Foundation
import Synchronization
import Testing
@testable import CoreKit

@Suite("FileWatcher")
struct FileWatcherTests {
    final class Hits: Sendable {
        let count = Mutex(0)
        func bump() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    func waitFor(_ condition: () -> Bool, timeout: Duration = .seconds(5)) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + timeout
        while clock.now < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test func survivesTheFileBeingReplacedAndRecreated() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rig-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("watched.json")
        try Data("1".utf8).write(to: url)

        let hits = Hits()
        let queue = DispatchQueue(label: RigQueueLabel.core("test.watch"))
        let watcher = FileWatcher(url: url, queue: queue, debounce: .milliseconds(20)) { hits.bump() }
        watcher.start()
        try await Task.sleep(for: .milliseconds(100))

        // An atomic write replaces the inode.
        try Data("2".utf8).write(to: url, options: .atomic)
        #expect(await waitFor { hits.value >= 1 })

        // Deleted, then created again later: the watch re-arms on the new file.
        try FileManager.default.removeItem(at: url)
        try await Task.sleep(for: .milliseconds(200))
        try Data("3".utf8).write(to: url)
        try await Task.sleep(for: .milliseconds(1200))
        let before = hits.value
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("4".utf8))
        try handle.close()
        #expect(await waitFor { hits.value > before })

        watcher.cancel()
        let afterCancel = hits.value
        try Data("5".utf8).write(to: url, options: .atomic)
        try await Task.sleep(for: .milliseconds(200))
        #expect(hits.value == afterCancel)
    }
}
