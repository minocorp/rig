import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import ImageIO
import Observation
@preconcurrency import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers
import os
import CoreKit
import CoreUI

public enum RecordingFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case mp4
    case gif

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .mp4: return "MP4"
        case .gif: return "GIF"
        }
    }

    public var fileExtension: String { rawValue }
}

public struct RecordingOptions: Sendable {
    public var format: RecordingFormat
    public var videoFPS: Int
    public var gifFPS: Int
    public var recordSystemAudio: Bool
    public var showCursor: Bool
    public var outputDirectory: URL

    public init(
        format: RecordingFormat = .mp4,
        videoFPS: Int = 30,
        gifFPS: Int = 12,
        recordSystemAudio: Bool = false,
        showCursor: Bool = true,
        outputDirectory: URL
    ) {
        self.format = format
        self.videoFPS = videoFPS
        self.gifFPS = gifFPS
        self.recordSystemAudio = recordSystemAudio
        self.showCursor = showCursor
        self.outputDirectory = outputDirectory
    }
}

public struct RecordingResult: Sendable {
    public let fileURL: URL
    public let format: RecordingFormat
    public let duration: TimeInterval
    /// Set when a GIF recording stopped by itself at its duration or memory limit (S3).
    let stoppedAtLimit: GIFRecordingBudget.Reason?
}

@MainActor
@Observable
public final class ScreenRecordingState {
    /// Between choosing the area and the stream running (S2).
    public var isStarting: Bool = false
    public var isRecording: Bool = false
    public var isFinalizing: Bool = false
    public var elapsedSeconds: TimeInterval = 0
    public var activeFormat: RecordingFormat = .mp4
    public var lastError: String?

    /// Whether the record action stops instead of starting a new recording.
    public var isActive: Bool { isStarting || isRecording }

    public var formattedElapsed: String {
        let total = Int(clamping: elapsedSeconds, in: 0...359_999, nanDefault: 0)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

@MainActor
public final class ScreenRecordingEngine {
    public let state = ScreenRecordingState()

    private var lifecycle = RecordingLifecycle()
    private weak var runtime: ModuleRuntime?
    private var activeStream: SCStream?
    private var recorderCore: StreamRecorderCore?
    private var timers: [RuntimeHandle] = []
    private var recordingStartDate: Date?
    private var pillPanel: NSPanel?
    private var borderPanel: NSPanel?
    private var onFinished: ((Result<RecordingResult, Error>) -> Void)?
    private var activeOutputURL: URL?
    private var activeFormat: RecordingFormat = .mp4
    private var stoppedAtLimit: GIFRecordingBudget.Reason?

    public init() {}

    /// Records `appKitRect`. Ignored while another recording starts, runs or finishes (S2).
    /// `settleDelay` lets the selection overlay disappear first; the engine already counts
    /// as starting during it, so a second record request cannot slip in.
    public func startRecording(
        appKitRect: NSRect,
        screen: NSScreen,
        options: RecordingOptions,
        runtime rt: ModuleRuntime,
        settleDelay: Duration = .zero,
        onFinished: @escaping (Result<RecordingResult, Error>) -> Void
    ) async {
        guard rt.isOpen, lifecycle.beginStart() else { return }
        syncState()
        runtime = rt
        self.onFinished = onFinished
        activeFormat = options.format
        state.activeFormat = options.format
        state.elapsedSeconds = 0
        state.lastError = nil
        stoppedAtLimit = nil

        var core: StreamRecorderCore?
        var stream: SCStream?
        var streamMayRun = false
        do {
            if settleDelay > .zero {
                try await Task.sleep(for: settleDelay)
            }
            try checkStillWanted(rt)

            let border = showRecordingBorder(for: appKitRect)
            let pill = showRecordingPill(near: appKitRect, screen: screen)
            let excludedWindowIDs: Set<CGWindowID> = Set([
                CGWindowID(clamping: border.windowNumber),
                CGWindowID(clamping: pill.windowNumber)
            ].filter { $0 > 0 })

            let shareable = try await CaptureDeadline.run(CaptureDeadline.standard) {
                CaptureObjectBox(value: try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true))
            }.value
            try checkStillWanted(rt)
            guard let matchedDisplay = Self.matchDisplay(for: screen, in: shareable.displays) else {
                throw RecordingEngineError.displayNotFound
            }

            let cgRect = Self.appKitToCGRect(appKitRect)
            let localRect = CGRect(
                x: max(0, cgRect.minX - matchedDisplay.frame.minX),
                y: max(0, cgRect.minY - matchedDisplay.frame.minY),
                width: min(cgRect.width, matchedDisplay.frame.width),
                height: min(cgRect.height, matchedDisplay.frame.height)
            )
            let clampedWidth = max(16, localRect.width)
            let clampedHeight = max(16, localRect.height)
            let sourceRect = CGRect(x: localRect.minX, y: localRect.minY, width: clampedWidth, height: clampedHeight)

            let scale = screen.backingScaleFactor
            let targetFPS = options.format == .mp4 ? max(15, min(60, options.videoFPS)) : max(5, min(20, options.gifFPS))

            var pixelWidth = Int(clamping: sourceRect.width * scale, in: 16...32_768, nanDefault: 16, rounding: .toNearestOrAwayFromZero)
            var pixelHeight = Int(clamping: sourceRect.height * scale, in: 16...32_768, nanDefault: 16, rounding: .toNearestOrAwayFromZero)
            if options.format == .gif {
                let maxDim: Double = 1080
                let longest = Double(max(pixelWidth, pixelHeight))
                if longest > maxDim {
                    let ratio = maxDim / longest
                    pixelWidth = Int(clamping: Double(pixelWidth) * ratio, in: 16...32_768, nanDefault: 16, rounding: .toNearestOrAwayFromZero)
                    pixelHeight = Int(clamping: Double(pixelHeight) * ratio, in: 16...32_768, nanDefault: 16, rounding: .toNearestOrAwayFromZero)
                }
            }
            pixelWidth = max(16, pixelWidth & ~1)
            pixelHeight = max(16, pixelHeight & ~1)

            let excludedSCWindows = shareable.windows.filter { excludedWindowIDs.contains($0.windowID) }
            let filter = SCContentFilter(display: matchedDisplay, excludingWindows: excludedSCWindows)

            let config = SCStreamConfiguration()
            config.sourceRect = sourceRect
            config.width = pixelWidth
            config.height = pixelHeight
            config.scalesToFit = true
            config.showsCursor = options.showCursor
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
            config.queueDepth = 5

            let includeAudio = (options.format == .mp4 && options.recordSystemAudio)
            config.capturesAudio = includeAudio
            if includeAudio {
                config.sampleRate = 48_000
                config.channelCount = 2
            }

            let gifLimit = options.format == .gif
                ? GIFRecordingBudget.limit(
                    width: pixelWidth,
                    height: pixelHeight,
                    fps: targetFPS,
                    physicalMemory: ProcessInfo.processInfo.physicalMemory
                )
                : nil
            let setup = StreamRecorderCore.Setup(
                directory: options.outputDirectory,
                stamp: Self.timestamp(),
                format: options.format,
                width: pixelWidth,
                height: pixelHeight,
                fps: targetFPS,
                includeAudio: includeAudio,
                gifLimit: gifLimit,
                onRuntimeError: { [weak self] error in
                    Task { @MainActor [weak self] in await self?.streamFailed(error) }
                },
                onLimitReached: { [weak self] reason in
                    Task { @MainActor [weak self] in self?.limitReached(reason) }
                }
            )
            let prepared = try await prepareCore(setup, rt)
            core = prepared
            activeOutputURL = prepared.outputURL
            try checkStillWanted(rt)

            let newStream = SCStream(filter: filter, configuration: config, delegate: prepared)
            stream = newStream
            try newStream.addStreamOutput(prepared, type: .screen, sampleHandlerQueue: prepared.videoQueue)
            if includeAudio {
                try newStream.addStreamOutput(prepared, type: .audio, sampleHandlerQueue: prepared.audioQueue)
            }
            // A start that times out may still complete later, so from here on the stream
            // is stopped on failure.
            streamMayRun = true
            let streamBox = CaptureObjectBox(value: newStream)
            try await CaptureDeadline.run(CaptureDeadline.standard) {
                try await streamBox.value.startCapture()
            }
            try checkStillWanted(rt)
        } catch {
            // S6: the writer is cancelled and its file removed, not left behind.
            await Self.abandon(core: core, stream: streamMayRun ? stream : nil)
            cleanupOverlays()
            let pending = lifecycle.startFailed()
            syncState()
            let callback = self.onFinished
            self.onFinished = nil
            activeOutputURL = nil
            if pending == .cancel || error is CancellationError {
                if rt.isOpen {
                    HUDController.shared.show(symbol: "xmark.circle", title: "Recording Cancelled")
                }
            } else {
                rt.log.error("recording did not start: \(error.localizedDescription, privacy: .public)")
                state.lastError = error.localizedDescription
                callback?(.failure(error))
            }
            return
        }

        recorderCore = core
        activeStream = stream
        recordingStartDate = Date()
        let pending = lifecycle.startSucceeded()
        syncState()
        startTimers(rt, format: options.format)
        if let pending {
            await finish(pending)
        }
    }

    public func stopRecording() async {
        await finish(.stop)
    }

    public func cancelRecording() async {
        await finish(.cancel)
    }

    /// For the module stopping: a running recording is saved, one still starting is cancelled.
    public func shutdown() async {
        switch lifecycle.phase {
        case .recording:
            await finish(.stop)
        case .starting:
            _ = lifecycle.request(.cancel)
            syncState()
        case .idle, .finishing:
            break
        }
    }

    private func finish(_ requested: RecordingLifecycle.StopKind) async {
        let decision = lifecycle.request(requested)
        syncState()
        guard case .finishNow(let kind) = decision else { return }
        stopTimers()

        let duration = recordingStartDate.map { Date().timeIntervalSince($0) } ?? state.elapsedSeconds
        let stream = activeStream
        let core = recorderCore
        let outputURL = activeOutputURL
        let format = activeFormat
        let callback = onFinished
        let limit = stoppedAtLimit

        activeStream = nil
        recorderCore = nil
        onFinished = nil
        activeOutputURL = nil
        recordingStartDate = nil
        stoppedAtLimit = nil

        if let stream {
            await Self.stop(stream)
        }
        cleanupOverlays()

        if let core, let outputURL {
            switch kind {
            case .cancel:
                await core.cancel(removingFile: true)
                HUDController.shared.show(symbol: "xmark.circle", title: "Recording Cancelled")
            case .stop:
                do {
                    try await core.finish()
                    callback?(.success(RecordingResult(fileURL: outputURL, format: format, duration: duration, stoppedAtLimit: limit)))
                } catch {
                    runtime?.log.error("recording could not be saved: \(error.localizedDescription, privacy: .public)")
                    state.lastError = error.localizedDescription
                    callback?(.failure(error))
                }
            }
        }
        lifecycle.finished()
        syncState()
    }

    /// Makes the recorder on the work queue (folder, file name, writer start are file IO).
    /// If the call times out, whichever side finishes second throws the late core away.
    private func prepareCore(_ setup: StreamRecorderCore.Setup, _ rt: ModuleRuntime) async throws -> StreamRecorderCore {
        let handoff = Handoff<StreamRecorderCore>()
        do {
            return try await rt.blocking("recording.prepare", timeout: .seconds(10)) {
                let core = try StreamRecorderCore(setup: setup)
                guard handoff.deliver(core) else {
                    core.discardUnused()
                    throw CancellationError()
                }
                return core
            }
        } catch {
            if let late = handoff.abandon() {
                await late.cancel(removingFile: true)
            }
            throw error
        }
    }

    private func checkStillWanted(_ rt: ModuleRuntime) throws {
        if Task.isCancelled || !rt.isOpen || lifecycle.pendingStop == .cancel {
            throw CancellationError()
        }
    }

    private static func abandon(core: StreamRecorderCore?, stream: SCStream?) async {
        if let stream {
            await stop(stream)
        }
        await core?.cancel(removingFile: true)
    }

    private static func stop(_ stream: SCStream) async {
        let box = CaptureObjectBox(value: stream)
        _ = try? await CaptureDeadline.run(CaptureDeadline.stopStream) {
            try await box.value.stopCapture()
        }
    }

    private func streamFailed(_ error: Error) async {
        guard lifecycle.phase == .recording else { return }
        runtime?.log.error("recording stream or writer failed: \(error.localizedDescription, privacy: .public)")
        await finish(.stop)
    }

    /// A GIF recording reached 60 seconds or its memory budget (S3): it stops and is saved.
    private func limitReached(_ reason: GIFRecordingBudget.Reason) {
        guard lifecycle.phase == .recording else { return }
        if stoppedAtLimit == nil {
            stoppedAtLimit = reason
        }
        runtime?.log.info("GIF recording stopped at its \(reason == .duration ? "duration" : "memory", privacy: .public) limit")
        runtime?.task("recording.limit") { [weak self] in
            await self?.finish(.stop)
        }
    }

    private func syncState() {
        state.isStarting = lifecycle.phase == .starting
        state.isRecording = lifecycle.phase == .recording
        state.isFinalizing = lifecycle.phase == .finishing
    }

    private func startTimers(_ rt: ModuleRuntime, format: RecordingFormat) {
        stopTimers()
        timers.append(rt.every(.milliseconds(250), "recording.elapsed", pauseWhileAsleep: false) { [weak self] in
            guard let self, let start = self.recordingStartDate else { return }
            self.state.elapsedSeconds = Date().timeIntervalSince(start)
        })
        if format == .gif {
            timers.append(rt.after(GIFRecordingBudget.maxDuration, "recording.gifLimit") { [weak self] in
                self?.limitReached(.duration)
            })
        }
    }

    private func stopTimers() {
        for timer in timers {
            timer.cancel()
        }
        timers.removeAll()
    }

    private func showRecordingBorder(for rect: NSRect) -> NSPanel {
        borderPanel?.orderOut(nil)
        let expanded = rect.insetBy(dx: -3, dy: -3)
        let panel = NSPanel(
            contentRect: expanded,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = RecordingBorderView(frame: NSRect(origin: .zero, size: expanded.size))
        panel.orderFrontRegardless()
        borderPanel = panel
        return panel
    }

    private func showRecordingPill(near rect: NSRect, screen: NSScreen) -> NSPanel {
        pillPanel?.orderOut(nil)
        let size = NSSize(width: 248, height: 42)
        let vf = screen.visibleFrame

        var originX = rect.midX - size.width / 2
        originX = max(vf.minX + 12, min(originX, vf.maxX - size.width - 12))
        let originY: CGFloat
        if rect.maxY + 12 + size.height <= vf.maxY {
            originY = rect.maxY + 12
        } else if rect.minY - 12 - size.height >= vf.minY {
            originY = rect.minY - 12 - size.height
        } else {
            originY = vf.maxY - size.height - 16
        }

        let panel = NSPanel(
            contentRect: NSRect(origin: NSPoint(x: originX, y: originY), size: size),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let pillView = RecordingStopPillView(
            state: state,
            onStop: { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.stopRecording()
                }
            },
            onCancel: { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.cancelRecording()
                }
            }
        )
        panel.contentView = NSHostingView(rootView: pillView)
        panel.orderFrontRegardless()
        pillPanel = panel
        return panel
    }

    private func cleanupOverlays() {
        borderPanel?.orderOut(nil)
        borderPanel = nil
        pillPanel?.orderOut(nil)
        pillPanel = nil
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: Date())
    }

    private static func matchDisplay(for screen: NSScreen, in displays: [SCDisplay]) -> SCDisplay? {
        if let screenID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
           let exact = displays.first(where: { $0.displayID == screenID }) {
            return exact
        }
        return displays.first
    }

    private static func appKitToCGRect(_ rect: NSRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height ?? 0
        return CGRect(
            x: rect.minX,
            y: primaryHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}

private enum RecordingEngineError: LocalizedError {
    case displayNotFound
    case writerSetupFailed(String)
    case writerFailed
    case gifDestinationFailed
    case noFramesCaptured

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return String(localized: "Could not match target display for screen recording.")
        case .writerSetupFailed(let msg):
            return String(localized: "The recording could not start (\(msg)).")
        case .writerFailed:
            return String(localized: "The recording could not be written. Check that the save folder is available and has free space.")
        case .gifDestinationFailed:
            return String(localized: "Failed to create animated GIF file.")
        case .noFramesCaptured:
            return String(localized: "No video frames were captured.")
        }
    }
}

final class StreamRecorderCore: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Setup: Sendable {
        let directory: URL
        let stamp: String
        let format: RecordingFormat
        let width: Int
        let height: Int
        let fps: Int
        let includeAudio: Bool
        let gifLimit: GIFRecordingBudget.Limit?
        let onRuntimeError: @Sendable (Error) -> Void
        let onLimitReached: @Sendable (GIFRecordingBudget.Reason) -> Void
    }

    let videoQueue = DispatchQueue(label: RigQueueLabel.module(RigModuleID.screenCapture, "recording.video"), qos: .userInitiated)
    let audioQueue = DispatchQueue(label: RigQueueLabel.module(RigModuleID.screenCapture, "recording.audio"), qos: .userInitiated)
    let outputURL: URL

    private let format: RecordingFormat
    private let width: Int
    private let height: Int
    private let fps: Int
    private let includeAudio: Bool
    private let gifLimit: GIFRecordingBudget.Limit?
    private let onRuntimeError: @Sendable (Error) -> Void
    private let onLimitReached: @Sendable (GIFRecordingBudget.Reason) -> Void

    // Everything below is touched only on writerQueue once the core is attached to a stream.
    private let writerQueue = DispatchQueue(label: RigQueueLabel.module(RigModuleID.screenCapture, "recording.writer"), qos: .userInitiated)
    private var isClosed = false
    private var finishStarted = false
    private var frameCount = 0
    private var failureReported = false
    private var limitReported = false

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var sessionStarted = false

    private var gifDestination: CGImageDestination?
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var lastGIFFrameTime: CMTime = .invalid

    /// Runs on the module's work queue: creates the folder, picks a file name no earlier
    /// capture uses (an existing file is never replaced), and starts the writer.
    init(setup: Setup) throws {
        try FileManager.default.createDirectory(at: setup.directory, withIntermediateDirectories: true)
        self.outputURL = CaptureFileNaming.uniqueURL(
            in: setup.directory,
            base: "Rig-Recording-\(setup.stamp)",
            ext: setup.format.fileExtension
        ) { FileManager.default.fileExists(atPath: $0.path) }
        self.format = setup.format
        self.width = setup.width
        self.height = setup.height
        self.fps = setup.fps
        self.includeAudio = setup.includeAudio
        self.gifLimit = setup.gifLimit
        self.onRuntimeError = setup.onRuntimeError
        self.onLimitReached = setup.onLimitReached
        super.init()

        do {
            switch format {
            case .mp4:
                try setupMP4Writer()
            case .gif:
                try setupGIFDestination()
            }
        } catch {
            // The name was free a moment ago, so whatever is there now is this writer's.
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

    private func setupMP4Writer() throws {
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let bitRate = max(2_500_000, width * height * 6)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: fps
            ]
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true

        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vInput, sourcePixelBufferAttributes: attrs)

        guard writer.canAdd(vInput) else {
            throw RecordingEngineError.writerSetupFailed("Cannot add video input.")
        }
        writer.add(vInput)

        if includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = true
            if writer.canAdd(aInput) {
                writer.add(aInput)
                self.audioInput = aInput
            }
        }

        guard writer.startWriting() else {
            throw RecordingEngineError.writerSetupFailed(writer.error?.localizedDescription ?? "Unknown startWriting failure.")
        }

        self.assetWriter = writer
        self.videoInput = vInput
        self.pixelBufferAdaptor = adaptor
    }

    private func setupGIFDestination() throws {
        guard let dest = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.gif.identifier as CFString,
            0,
            nil
        ) else {
            throw RecordingEngineError.gifDestinationFailed
        }
        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        CGImageDestinationSetProperties(dest, fileProperties as CFDictionary)
        self.gifDestination = dest
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else { return }

        if type == .screen {
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
               let statusRaw = attachments.first?[.status] as? Int,
               let status = SCFrameStatus(rawValue: statusRaw),
               status != .complete {
                return
            }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            nonisolated(unsafe) let pb = pixelBuffer
            writerQueue.sync {
                handleVideoFrame(pixelBuffer: pb, pts: pts)
            }
        } else if type == .audio, includeAudio, format == .mp4 {
            nonisolated(unsafe) let sb = sampleBuffer
            writerQueue.sync {
                handleAudioSample(sb)
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onRuntimeError(error)
    }

    private func handleVideoFrame(pixelBuffer: CVPixelBuffer, pts: CMTime) {
        guard !isClosed, pts.isNumeric else { return }

        switch format {
        case .mp4:
            guard let writer = assetWriter, let vInput = videoInput, let adaptor = pixelBufferAdaptor else { return }
            guard writer.status == .writing else {
                reportFailureIfNeeded(writer)
                return
            }
            if !sessionStarted {
                writer.startSession(atSourceTime: pts)
                sessionStarted = true
            }
            guard vInput.isReadyForMoreMediaData else { return }
            if adaptor.append(pixelBuffer, withPresentationTime: pts) {
                frameCount += 1
            } else {
                reportFailureIfNeeded(writer)
            }

        case .gif:
            guard let dest = gifDestination else { return }
            if let gifLimit, frameCount >= gifLimit.frames {
                if !limitReported {
                    limitReported = true
                    onLimitReached(gifLimit.reason)
                }
                return
            }
            let minDelay = 1.0 / Double(max(1, fps))
            if lastGIFFrameTime.isValid {
                let delta = CMTimeGetSeconds(CMTimeSubtract(pts, lastGIFFrameTime))
                if delta < minDelay * 0.85 {
                    return
                }
            }
            lastGIFFrameTime = pts

            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let extent = ciImage.extent
            guard let cgImage = ciContext.createCGImage(ciImage, from: extent) else { return }
            let frameProps: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: minDelay,
                    kCGImagePropertyGIFUnclampedDelayTime: minDelay
                ]
            ]
            CGImageDestinationAddImage(dest, cgImage, frameProps as CFDictionary)
            frameCount += 1
        }
    }

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        guard !isClosed, sessionStarted,
              let writer = assetWriter, writer.status == .writing,
              let aInput = audioInput, aInput.isReadyForMoreMediaData else { return }
        _ = aInput.append(sampleBuffer)
    }

    /// A writer that fails mid-recording (a full disk, a save folder that went away, an
    /// encoder error) is reported at once, so the recording stops instead of looking fine
    /// until Stop (S1).
    private func reportFailureIfNeeded(_ writer: AVAssetWriter) {
        guard writer.status == .failed, !failureReported else { return }
        failureReported = true
        onRuntimeError(writer.error ?? RecordingEngineError.writerFailed)
    }

    /// Finishes the file. A writer that is not writing is never finished (S1): its partial
    /// file is removed and its error thrown.
    func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            writerQueue.async { [self] in
                guard !isClosed else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                isClosed = true
                finishStarted = true
                switch format {
                case .mp4:
                    finishMP4(continuation)
                case .gif:
                    finishGIF(continuation)
                }
            }
        }
    }

    private func finishMP4(_ continuation: CheckedContinuation<Void, any Error>) {
        guard let writer = assetWriter else {
            continuation.resume(throwing: RecordingEngineError.noFramesCaptured)
            return
        }
        assetWriter = nil
        videoInput = nil
        audioInput = nil
        pixelBufferAdaptor = nil

        switch WriterFinishDecision.decide(status: writer.status, sessionStarted: sessionStarted, framesWritten: frameCount) {
        case .discardEmpty:
            writer.cancelWriting()
            removeOutputFile()
            continuation.resume(throwing: RecordingEngineError.noFramesCaptured)
        case .discardFailed:
            removeOutputFile()
            continuation.resume(throwing: writer.error ?? RecordingEngineError.writerFailed)
        case .finish:
            // finishWriting marks every input as finished itself, so markAsFinished is not
            // called separately on a writer that might have failed in between.
            let url = outputURL
            nonisolated(unsafe) let finishingWriter = writer
            finishingWriter.finishWriting {
                if finishingWriter.status == .completed {
                    continuation.resume()
                } else {
                    try? FileManager.default.removeItem(at: url)
                    continuation.resume(throwing: finishingWriter.error ?? RecordingEngineError.writerFailed)
                }
            }
        }
    }

    private func finishGIF(_ continuation: CheckedContinuation<Void, any Error>) {
        let destination = gifDestination
        gifDestination = nil
        guard let destination, frameCount > 0 else {
            removeOutputFile()
            continuation.resume(throwing: RecordingEngineError.noFramesCaptured)
            return
        }
        if CGImageDestinationFinalize(destination) {
            continuation.resume()
        } else {
            removeOutputFile()
            continuation.resume(throwing: RecordingEngineError.gifDestinationFailed)
        }
    }

    /// Stops writing. With `removingFile`, the partial file goes too (S6); a file that
    /// `finish()` already started saving is never removed here.
    func cancel(removingFile: Bool) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writerQueue.async { [self] in
                isClosed = true
                if let writer = assetWriter, WriterFinishDecision.mayCancel(writer.status) {
                    writer.cancelWriting()
                }
                assetWriter = nil
                videoInput = nil
                audioInput = nil
                pixelBufferAdaptor = nil
                gifDestination = nil
                if removingFile, !finishStarted {
                    removeOutputFile()
                }
                continuation.resume()
            }
        }
    }

    /// Throws away a core that was never attached to a stream (its start was abandoned).
    /// Runs on the work queue that made it, before anything else can reach it.
    func discardUnused() {
        isClosed = true
        if let writer = assetWriter, WriterFinishDecision.mayCancel(writer.status) {
            writer.cancelWriting()
        }
        assetWriter = nil
        videoInput = nil
        audioInput = nil
        pixelBufferAdaptor = nil
        gifDestination = nil
        removeOutputFile()
    }

    private func removeOutputFile() {
        try? FileManager.default.removeItem(at: outputURL)
    }
}

private final class RecordingBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()

        let strokeRect = bounds.insetBy(dx: 1.5, dy: 1.5)
        let path = NSBezierPath(roundedRect: strokeRect, xRadius: 4, yRadius: 4)
        path.lineWidth = 2.0
        let pattern: [CGFloat] = [6, 4]
        path.setLineDash(pattern, count: 2, phase: 0)
        NSColor.systemRed.withAlphaComponent(0.9).setStroke()
        path.stroke()
    }
}

private struct RecordingStopPillView: View {
    let state: ScreenRecordingState
    let onStop: () -> Void
    let onCancel: () -> Void

    @State private var pulse = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .opacity(pulse ? 0.35 : 1.0)
                .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)

            Text(state.formattedElapsed)
                .font(.callout.weight(.semibold).monospacedDigit())

            Spacer(minLength: 4)

            Button(action: onStop) {
                Label("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.small)

            Button(action: onCancel) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Cancel")
            .accessibilityLabel("Cancel")
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelSurface()
        .onAppear {
            pulse = true
        }
    }
}
