import CoreKit
import Foundation
import RigIPC

/// Calls to RigDisplayWorker through XPCClient (§6.2, D5). Every call has a timeout, at most
/// one enumeration is in flight and later callers share it, and writes are latest-wins per
/// display and control, so a stuck or slow worker cannot pile up requests.
final class DisplayWorkerClient: Sendable {
    /// Enumeration reads four VCP codes per monitor with retries; give it room.
    static let listTimeout: Duration = .seconds(10)
    /// Writes may wait behind an enumeration on the worker's serial queue.
    static let writeTimeout: Duration = .seconds(5)

    private let client: XPCClient<any RigDisplayWorkerProtocol>

    init(client: XPCClient<any RigDisplayWorkerProtocol>) {
        self.client = client
    }

    func listDisplays() async throws -> [ExternalDisplayDescriptor] {
        let list: DisplayList = try await client.call("listExternalDisplays", timeout: Self.listTimeout, policy: .shareInFlight) { proxy, reply in
            proxy.listExternalDisplays { data in
                reply(DisplayList(data))
            }
        }
        guard let displays = list.displays else {
            throw XPCCallError.remote("the display worker sent no readable display list")
        }
        return displays
    }

    func setBrightness(handle: UInt32, percent: Int, maxValue: Int) async throws -> Bool {
        try await client.call("brightness.\(handle)", timeout: Self.writeTimeout, policy: .latestWins) { proxy, reply in
            proxy.setBrightness(displayIndex: handle, percent: percent, maxValue: maxValue) { reply($0) }
        }
    }

    func setVolume(handle: UInt32, percent: Int, maxValue: Int) async throws -> Bool {
        try await client.call("volume.\(handle)", timeout: Self.writeTimeout, policy: .latestWins) { proxy, reply in
            proxy.setVolume(displayIndex: handle, percent: percent, maxValue: maxValue) { reply($0) }
        }
    }

    func setMuted(handle: UInt32, muted: Bool) async throws -> Bool {
        try await client.call("mute.\(handle)", timeout: Self.writeTimeout, policy: .latestWins) { proxy, reply in
            proxy.setMuted(displayIndex: handle, muted: muted) { reply($0) }
        }
    }

    func setInputSource(handle: UInt32, sourceCode: UInt16) async throws -> Bool {
        try await client.call("input.\(handle)", timeout: Self.writeTimeout, policy: .latestWins) { proxy, reply in
            proxy.setInputSource(displayIndex: handle, sourceCode: sourceCode) { reply($0) }
        }
    }
}

/// Decoded on the XPC reply queue, not on main.
private struct DisplayList: Sendable {
    let displays: [ExternalDisplayDescriptor]?

    init(_ data: Data?) {
        displays = data.flatMap { try? JSONDecoder().decode([ExternalDisplayDescriptor].self, from: $0) }
    }
}
