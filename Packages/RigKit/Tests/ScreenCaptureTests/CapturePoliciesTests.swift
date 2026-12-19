import CoreGraphics
import CoreKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import ScreenCapture

struct ScrollingSessionTests {
    @Test func lateCleanupOfACancelledSessionLeavesTheNewOneAlone() {
        var session = ScrollingSession()
        let old = session.begin()
        let r19 = session.end(old)
        #expect(r19)
        let current = session.begin()
        let r20 = session.end(old)
        #expect(!r20)
        #expect(session.isActive)
        #expect(session.owns(current))
        let r21 = session.end(current)
        #expect(r21)
        #expect(!session.isActive)
    }

    @Test func aNewSessionInvalidatesTheOldToken() {
        var session = ScrollingSession()
        let old = session.begin()
        let current = session.begin()
        #expect(!session.owns(old))
        #expect(!session.shouldContinue(old))
        let r22 = session.end(old)
        #expect(!r22)
        #expect(session.owns(current))
    }

    @Test func hotkeyStartsThenStopsThenForceCancels() {
        var session = ScrollingSession()
        #expect(session.hotkeyAction == .start)
        let token = session.begin()
        #expect(session.hotkeyAction == .requestStop)
        session.requestStop()
        #expect(session.hotkeyAction == .forceCancel)
        #expect(!session.shouldContinue(token))
        #expect(session.owns(token))
        let r23 = session.end(token)
        #expect(r23)
        #expect(session.hotkeyAction == .start)
    }

    @Test func stopRequestWithoutASessionIsIgnored() {
        var session = ScrollingSession()
        session.requestStop()
        #expect(!session.stopRequested)
        let token = session.begin()
        #expect(session.shouldContinue(token))
    }
}

struct CaptureClipboardPolicyTests {
    @Test func displaySizedCapturesKeepTIFF() {
        #expect(CaptureClipboardPolicy.includesTIFF(width: 5120, height: 2880))
        #expect(CaptureClipboardPolicy.includesTIFF(width: 6016, height: 3384))
        #expect(CaptureClipboardPolicy.includesTIFF(width: 1, height: 1))
    }

    @Test func tallOrHugeCapturesArePNGOnly() {
        #expect(!CaptureClipboardPolicy.includesTIFF(width: 5120, height: 16_384))
        #expect(!CaptureClipboardPolicy.includesTIFF(width: 1200, height: 9000))
        #expect(!CaptureClipboardPolicy.includesTIFF(width: 6000, height: 4100))
    }

    @Test func emptyImagesArePNGOnly() {
        #expect(!CaptureClipboardPolicy.includesTIFF(width: 0, height: 100))
        #expect(!CaptureClipboardPolicy.includesTIFF(width: 100, height: -1))
    }
}

struct CaptureFileNamingTests {
    private let directory = URL(fileURLWithPath: "/Volumes/Test/Captures", isDirectory: true)

    @Test func freeNameIsKept() {
        let url = CaptureFileNaming.uniqueURL(in: directory, base: "Rig-Capture-2026", ext: "png") { _ in false }
        #expect(url.lastPathComponent == "Rig-Capture-2026.png")
    }

    @Test func takenNamesGetANumber() {
        let taken: Set<String> = ["Rig-Capture-2026.png", "Rig-Capture-2026-2.png"]
        let url = CaptureFileNaming.uniqueURL(in: directory, base: "Rig-Capture-2026", ext: "png") {
            taken.contains($0.lastPathComponent)
        }
        #expect(url.lastPathComponent == "Rig-Capture-2026-3.png")
        #expect(url.deletingLastPathComponent().path == directory.path)
    }

    @Test func neverReturnsAnExistingFile() {
        let url = CaptureFileNaming.uniqueURL(in: directory, base: "Rig-Recording", ext: "mp4") {
            $0.lastPathComponent != "never"
        }
        #expect(url.lastPathComponent.hasPrefix("Rig-Recording-"))
        #expect(url.pathExtension == "mp4")
        #expect(url.lastPathComponent != "Rig-Recording-999.mp4")
    }
}

struct QuickAccessTempFilesTests {
    private let directory = URL(fileURLWithPath: "/private/var/folders/xy/T/RigQuickAccess", isDirectory: true)

    @Test func captureFilesInTheFolderAreOurs() {
        #expect(QuickAccessTempFiles.isOwned(directory.appendingPathComponent("Capture-20261219-120000.png"), directory: directory))
        #expect(QuickAccessTempFiles.isOwned(directory.appendingPathComponent("Capture-20261219-120000-2.PNG"), directory: directory))
    }

    @Test func anythingElseIsLeftAlone() {
        #expect(!QuickAccessTempFiles.isOwned(directory.appendingPathComponent("Notes.png"), directory: directory))
        #expect(!QuickAccessTempFiles.isOwned(directory.appendingPathComponent("Capture-1.txt"), directory: directory))
        #expect(!QuickAccessTempFiles.isOwned(directory.appendingPathComponent("sub/Capture-1.png"), directory: directory))
        #expect(!QuickAccessTempFiles.isOwned(directory.appendingPathComponent("../Capture-1.png"), directory: directory))
        #expect(!QuickAccessTempFiles.isOwned(URL(fileURLWithPath: "/Users/someone/Desktop/Capture-1.png"), directory: directory))
    }
}

struct CaptureImageCodecTests {
    private func image(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    @Test func encodesPNGAndTIFF() throws {
        let source = try image(width: 4, height: 3)
        let png = try CaptureImageCodec.png(source)
        #expect(png.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        let tiff = try #require(CaptureImageCodec.data(source, type: .tiff))
        let magic = String(decoding: tiff.prefix(2), as: UTF8.self)
        #expect(magic == "MM" || magic == "II")
    }
}

struct ScreenCaptureConfigTests {
    @Test func defaultsSurviveSanitizing() {
        #expect(ScreenCaptureConfig().sanitized() == ScreenCaptureConfig())
    }

    @Test func sanitizedClampsEveryNumber() {
        var config = ScreenCaptureConfig()
        config.quickAccessAutoDismissSeconds = Int.max
        config.recordingFPS = 1000
        config.gifFPS = -3
        config.scrollingMaxFrames = 0
        config.scrollingStepPixels = 1_000_000
        config.saveDirectoryPath = "   "
        let clean = config.sanitized()
        #expect(clean.quickAccessAutoDismissSeconds == 600)
        #expect(clean.recordingFPS == 60)
        #expect(clean.gifFPS == 5)
        #expect(clean.scrollingMaxFrames == 3)
        #expect(clean.scrollingStepPixels == 1200)
        #expect(clean.saveDirectoryPath == "~/Desktop")
    }

    @Test func malformedStoredValuesFallBackFieldByField() {
        let stored: [String: JSONValue] = [
            "gifFPS": .string("fast"),
            "recordingFPS": .number(60),
            "quickAccessAutoDismissSeconds": .number(1e300),
            "saveDirectoryPath": .string("~/Pictures/Shots"),
            "recordingFormat": .string("webm"),
        ]
        let config = LenientConfigDecoder.decode(ScreenCaptureConfig.self, from: stored, default: ScreenCaptureConfig()).sanitized()
        #expect(config.gifFPS == 12)
        #expect(config.recordingFPS == 60)
        #expect(config.quickAccessAutoDismissSeconds == 8)
        #expect(config.saveDirectoryPath == "~/Pictures/Shots")
        #expect(config.recordingFormat == .mp4)
    }

    @MainActor
    @Test func storedKeysStayCompatible() {
        let store = ConfigStore(configFileURL: URL(fileURLWithPath: "/nonexistent/rig-tests/config.json"))
        var config = ScreenCaptureConfig()
        config.gifFPS = 15
        config.recordingFormat = .gif
        store.setModuleConfig(config, moduleID: RigModuleID.screenCapture)
        let keys = Set(store.config.modules[RigModuleID.screenCapture]?.keys.map { $0 } ?? [])
        #expect(keys == [
            "saveDirectoryPath", "copyScreenshotToClipboard", "showQuickAccessOverlay",
            "quickAccessAutoDismissSeconds", "showCursorInScreenshots", "recordingFormat",
            "recordingFPS", "gifFPS", "recordSystemAudio", "colorFormat",
            "scrollingMaxFrames", "scrollingStepPixels",
        ])
        #expect(store.moduleValue(moduleID: RigModuleID.screenCapture, key: "recordingFormat") == .string("gif"))
        #expect(store.moduleConfig(ScreenCaptureConfig.self, moduleID: RigModuleID.screenCapture) == config)
    }
}
