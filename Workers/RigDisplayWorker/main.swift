import Foundation
import CoreKit
import PlatformCBridge

final class DisplayWorkerService: NSObject, RigDisplayWorkerProtocol, @unchecked Sendable {
    private let queue = DispatchQueue(label: "ai.minocorp.rig.display-worker.ddc", qos: .userInitiated)
    private var cachedBrightness: [UInt32: Int] = [:]

    func listExternalDisplays(reply: @escaping @Sendable (Data?) -> Void) {
        queue.async {
            var buffer = Array(repeating: RigDDCDisplayInfo(), count: 8)
            let count = RigDDCEnumerateExternalDisplays(&buffer, Int32(buffer.count))
            var result: [ExternalDisplayDescriptor] = []
            for i in 0..<Int(count) {
                let raw = buffer[i]
                let name = withUnsafePointer(to: raw.name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: 128) { cStr in
                        String(cString: cStr)
                    }
                }
                var brightness = self.cachedBrightness[raw.index] ?? 75
                if raw.supportsDDC {
                    var cur: UInt16 = 0
                    var maxVal: UInt16 = 100
                    if RigDDCReadVCP(raw.index, 0x10, &cur, &maxVal), maxVal > 0 {
                        brightness = Int((Double(cur) / Double(maxVal)) * 100.0)
                        self.cachedBrightness[raw.index] = brightness
                    }
                }
                result.append(ExternalDisplayDescriptor(
                    index: raw.index,
                    name: name,
                    supportsDDC: raw.supportsDDC,
                    brightness: max(0, min(100, brightness))
                ))
            }
            reply(try? JSONEncoder().encode(result))
        }
    }

    func setBrightness(displayIndex: UInt32, value: Int, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let clamped = max(0, min(100, value))
            self.cachedBrightness[displayIndex] = clamped
            let ok = RigDDCWriteVCP(displayIndex, 0x10, UInt16(clamped))
            reply(ok)
        }
    }

    func setVolume(displayIndex: UInt32, value: Int, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let clamped = max(0, min(100, value))
            let ok = RigDDCWriteVCP(displayIndex, 0x62, UInt16(clamped))
            reply(ok)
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
