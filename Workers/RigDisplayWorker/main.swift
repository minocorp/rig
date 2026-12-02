import Foundation
import RigIPC
import PlatformCBridge

final class DisplayWorkerService: NSObject, RigDisplayWorkerProtocol, @unchecked Sendable {
    private let queue = DispatchQueue(label: "ai.minocorp.rig.display-worker.ddc", qos: .userInitiated)
    private var cachedBrightness: [UInt32: (percent: Int, maxVal: Int)] = [:]
    private var cachedVolume: [UInt32: (percent: Int, maxVal: Int)] = [:]

    func listExternalDisplays(reply: @escaping @Sendable (Data?) -> Void) {
        queue.async {
            var buffer = Array(repeating: RigDDCDisplayInfo(), count: 8)
            let count = RigDDCEnumerateExternalDisplays(&buffer, Int32(buffer.count))
            var result: [ExternalDisplayDescriptor] = []

            for i in 0..<Int(count) {
                let raw = buffer[i]
                let name = withUnsafeBytes(of: raw.name) { bytes -> String in
                    let trimmed = bytes.prefix { $0 != 0 }
                    return String(decoding: trimmed, as: UTF8.self)
                }

                var brightness = self.cachedBrightness[raw.index]?.percent ?? 75
                var brightnessMax = self.cachedBrightness[raw.index]?.maxVal ?? 100
                var volume = self.cachedVolume[raw.index]?.percent ?? 50
                var volumeMax = self.cachedVolume[raw.index]?.maxVal ?? 100
                var isMuted = false
                var inputSource = 0

                if raw.supportsDDC {
                    var cur: UInt16 = 0
                    var maxVal: UInt16 = 100
                    if RigDDCReadVCP(raw.index, 0x10, &cur, &maxVal), maxVal > 0 {
                        brightnessMax = Int(maxVal)
                        brightness = Int((Double(cur) / Double(maxVal)) * 100.0)
                        self.cachedBrightness[raw.index] = (brightness, brightnessMax)
                    }

                    cur = 0; maxVal = 100
                    if RigDDCReadVCP(raw.index, 0x62, &cur, &maxVal), maxVal > 0 {
                        volumeMax = Int(maxVal)
                        volume = Int((Double(cur) / Double(maxVal)) * 100.0)
                        self.cachedVolume[raw.index] = (volume, volumeMax)
                    }

                    cur = 0; maxVal = 0
                    if RigDDCReadVCP(raw.index, 0x8D, &cur, &maxVal) {
                        isMuted = (cur == 1)
                    }

                    cur = 0; maxVal = 0
                    if RigDDCReadVCP(raw.index, 0x60, &cur, &maxVal) {
                        inputSource = Int(cur & 0xFF)
                    }
                }

                result.append(ExternalDisplayDescriptor(
                    index: raw.index,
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

            reply(try? JSONEncoder().encode(result))
        }
    }

    func setBrightness(displayIndex: UInt32, percent: Int, maxValue: Int, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let clamped = max(0, min(100, percent))
            let effectiveMax = max(1, maxValue > 0 ? maxValue : (self.cachedBrightness[displayIndex]?.maxVal ?? 100))
            self.cachedBrightness[displayIndex] = (clamped, effectiveMax)
            let scaled = UInt16(round((Double(clamped) / 100.0) * Double(effectiveMax)))
            let ok = RigDDCWriteVCP(displayIndex, 0x10, scaled)
            reply(ok)
        }
    }

    func setVolume(displayIndex: UInt32, percent: Int, maxValue: Int, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let clamped = max(0, min(100, percent))
            let effectiveMax = max(1, maxValue > 0 ? maxValue : (self.cachedVolume[displayIndex]?.maxVal ?? 100))
            self.cachedVolume[displayIndex] = (clamped, effectiveMax)
            let scaled = UInt16(round((Double(clamped) / 100.0) * Double(effectiveMax)))
            let ok = RigDDCWriteVCP(displayIndex, 0x62, scaled)
            reply(ok)
        }
    }

    func setMuted(displayIndex: UInt32, muted: Bool, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let ok = RigDDCWriteVCP(displayIndex, 0x8D, muted ? 1 : 2)
            reply(ok)
        }
    }

    func setInputSource(displayIndex: UInt32, sourceCode: UInt16, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let ok = RigDDCWriteVCP(displayIndex, 0x60, sourceCode)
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
