import Foundation
@testable import RecoveryKit

/// Synthetic crash reports. Shapes follow macOS 26–27 `.ips` files (bug_type 309): one
/// JSON header line, then the body JSON. Paths and identifiers are made up.
enum IPSFixture {
    static let rigUUID = "0a1b2c3d-4e5f-3a6b-8c7d-9e0f1a2b3c4d"
    static let otherUUID = "ffffffff-0000-3000-8000-000000000001"
    static let swiftCoreUUID = "11111111-2222-3333-4444-555555555555"

    /// Header and body exactly as ReportCrash lays them out (header on one line, body
    /// pretty-printed), trimmed to the fields recovery reads.
    static let mainThreadTrap = """
    {"app_name":"Rig","timestamp":"2026-12-17 15:26:34.00 +0900","app_version":"2.3.0","slice_uuid":"\(rigUUID)","build_version":"7","platform":1,"bundleID":"ai.minocorp.rig","share_with_app_devs":0,"is_first_party":0,"bug_type":"309","os_version":"macOS 27.3 (27D50)","roots_installed":0,"name":"Rig","incident_id":"6B1D7E8F-0000-4000-8000-00000000ABCD"}
    {
      "uptime" : 170000,
      "procRole" : "Default",
      "version" : 2,
      "userID" : 501,
      "deployVersion" : 210,
      "modelCode" : "Mac16,1",
      "procStartAbsTime" : 1,
      "procExitAbsTime" : 2,
      "procName" : "Rig",
      "procPath" : "\\/Applications\\/Rig.app\\/Contents\\/MacOS\\/Rig",
      "bundleInfo" : {"CFBundleShortVersionString":"2.3.0","CFBundleVersion":"7","CFBundleIdentifier":"ai.minocorp.rig"},
      "parentPid" : 1,
      "pid" : 4242,
      "procLaunch" : "2026-12-17 15:20:00.0000 +0900",
      "captureTime" : "2026-12-17 15:26:33.1745 +0900",
      "exception" : {"codes":"0x0000000000000001, 0x000000018af96d4c","rawCodes":[1,6626569548],"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},
      "termination" : {"flags":0,"code":5,"namespace":"SIGNAL","indicator":"Trace\\/BPT trap: 5","byProc":"exc handler","byPid":4242},
      "faultingThread" : 0,
      "threads" : [
        {"triggered":true,"id":1,"queue":"com.apple.main-thread","frames":[
          {"imageOffset":1449292,"symbol":"_assertionFailure(_:_:file:line:flags:)","symbolLocation":180,"imageIndex":1},
          {"imageOffset":4096,"imageIndex":0},
          {"imageOffset":20500,"imageIndex":0},
          {"imageOffset":30000,"imageIndex":0}
        ]},
        {"id":2,"name":"com.apple.NSEventThread","frames":[{"imageOffset":100,"imageIndex":1}]}
      ],
      "usedImages" : [
        {"source":"P","arch":"arm64","base":4344594432,"CFBundleShortVersionString":"2.3.0","CFBundleIdentifier":"ai.minocorp.rig","size":2539520,"uuid":"\(rigUUID)","path":"\\/Applications\\/Rig.app\\/Contents\\/MacOS\\/Rig","name":"Rig","CFBundleVersion":"7"},
        {"source":"P","arch":"arm64e","base":6000000000,"size":5000000,"uuid":"\(swiftCoreUUID)","path":"\\/usr\\/lib\\/swift\\/libswiftCore.dylib","name":"libswiftCore.dylib"}
      ]
    }
    """

    /// Address map for the fixtures: 0x1000..<0x5000 is audioControl, 0x5000..<0x6000
    /// is core, 0x6000..<0x9000 is clipboard.
    static func map(uuid: String = rigUUID.uppercased()) -> CrashAttributionMap {
        CrashAttributionMap(
            uuid: uuid,
            imageBase: 0x1_0000_0000,
            ranges: [
                .init(module: "clipboard", start: 0x6000, end: 0x9000),
                .init(module: "audioControl", start: 0x1000, end: 0x5000),
            ],
            modules: ["audioControl", "clipboard", "windowSwitcher", "crashLab"]
        )
    }

    struct Thread {
        var queue: String? = nil
        var name: String? = nil
        var triggered = false
        /// (imageIndex, imageOffset)
        var frames: [(Int, UInt64)]
    }

    /// Builds a report from parts, for the attribution cases.
    static func make(
        pid: Int32 = 4242,
        build: String = "7",
        rigImageUUID: String = rigUUID,
        exceptionType: String = "EXC_BREAKPOINT",
        signal: String = "SIGTRAP",
        faultingThread: Int = 0,
        threads: [Thread],
        lastExceptionBacktrace: [(Int, UInt64)]? = nil,
        asiBacktraces: [String]? = nil
    ) -> Data {
        let header: [String: Any] = [
            "app_name": "Rig", "bug_type": "309", "build_version": build, "app_version": "2.3.0",
            "slice_uuid": rigImageUUID, "bundleID": "ai.minocorp.rig", "name": "Rig",
            "incident_id": UUID().uuidString,
        ]
        func frames(_ list: [(Int, UInt64)]) -> [[String: Any]] {
            list.map { ["imageIndex": $0.0, "imageOffset": NSNumber(value: $0.1)] }
        }
        var body: [String: Any] = [
            "pid": Int(pid),
            "procName": "Rig",
            "procLaunch": "2026-12-17 15:20:00.0000 +0900",
            "captureTime": "2026-12-17 15:21:40.5000 +0900",
            "exception": ["type": exceptionType, "signal": signal],
            "faultingThread": faultingThread,
            "threads": threads.enumerated().map { index, thread -> [String: Any] in
                var item: [String: Any] = ["id": index + 1, "frames": frames(thread.frames)]
                if thread.triggered { item["triggered"] = true }
                if let queue = thread.queue { item["queue"] = queue }
                if let name = thread.name { item["name"] = name }
                return item
            },
            "usedImages": [
                ["uuid": rigImageUUID, "name": "Rig", "base": 4344594432, "CFBundleIdentifier": "ai.minocorp.rig"],
                ["uuid": swiftCoreUUID, "name": "libswiftCore.dylib", "base": 6000000000],
                ["uuid": "22222222-3333-4444-5555-666666666666", "name": "libobjc.A.dylib", "base": 6100000000],
            ],
        ]
        if let lastExceptionBacktrace {
            body["lastExceptionBacktrace"] = frames(lastExceptionBacktrace)
        }
        if let asiBacktraces {
            body["asiBacktraces"] = asiBacktraces
        }
        let headerData = (try? JSONSerialization.data(withJSONObject: header)) ?? Data()
        let bodyData = (try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted])) ?? Data()
        return headerData + Data("\n".utf8) + bodyData
    }

    static func parse(_ data: Data) -> CrashReport? {
        CrashReportParser.parse(data)
    }
}
