import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import ImageIO
import Observation
@preconcurrency import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers
import CoreUI

public enum RecordingFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case mp4
    case gif

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mp4: return "MP4 Video"
        case .gif: return "Animated GIF"
        }
    }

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
}

@MainActor
@Observable
public final class ScreenRecordingState {
    public var isRecording: Bool = false
    public var isFinalizing: Bool = false
    public var elapsedSeconds: TimeInterval = 0
    public var activeFormat: RecordingFormat = .mp4
    public var lastError: String?

    public var formattedElapsed: String {
        let total = max(0, Int(elapsedSeconds))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

@MainActor
public final class ScreenRecordingEngine {
    public let state = ScreenRecordingState()

    private var activeStream: SCStream?
    private var recorderCore: StreamRecorderCore?
    private var elapsedTimer: Timer?
    private var recordingStartDate: Date?
    private var pillPanel: NSPanel?
    private var borderPanel: NSPanel?
    private var onFinished: ((Result<RecordingResult, Error>) -> Void)?
    private var activeOutputURL: URL?
    private var activeFormat: RecordingFormat = .mp4

    public init() {}

    public func startRecording(
        appKitRect: NSRect,
        screen: NSScreen,
        options: RecordingOptions,
        onFinished: @escaping (Result<RecordingResult, Error>) -> Void
    ) async {
        guard !state.isRecording, !state.isFinalizing else { return }

        self.onFinished = onFinished
        self.activeFormat = options.format
        state.activeFormat = options.format
        state.elapsedSeconds = 0
        state.lastError = nil

        do {
            try FileManager.default.createDirectory(at: options.outputDirectory, withIntermediateDirectories: true)
            let outputURL = Self.makeOutputURL(in: options.outputDirectory, format: options.format)
            self.activeOutputURL = outputURL

            // Show border outline and stop pill BEFORE querying SCShareableContent so we can exclude their window IDs.
            let border = showRecordingBorder(for: appKitRect)
            let pill = showRecordingPill(near: appKitRect, screen: screen)
            let excludedWindowIDs: Set<CGWindowID> = Set([
                CGWindowID(border.windowNumber),
                CGWindowID(pill.windowNumber)
            ].filter { $0 > 0 })

            // Instantiate SCShareableContent ONLY on explicit user capture trigger.
            let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let matchedDisplay = Self.matchDisplay(for: screen, in: shareable.displays) else {
                cleanupOverlays()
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

            var pixelWidth = Int((sourceRect.width * scale).rounded())
            var pixelHeight = Int((sourceRect.height * scale).rounded())
            if options.format == .gif {
                // Keep GIF dimensions sharp yet compact.
                let maxDim: Double = 1080
                let longest = Double(max(pixelWidth, pixelHeight))
                if longest > maxDim {
                    let ratio = maxDim / longest
                    pixelWidth = Int((Double(pixelWidth) * ratio).rounded())
                    pixelHeight = Int((Double(pixelHeight) * ratio).rounded())
                }
            }
            // H.264 encoders require even dimensions.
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

            let core = try StreamRecorderCore(
                outputURL: outputURL,
                format: options.format,
                width: pixelWidth,
                height: pixelHeight,
                fps: targetFPS,
                includeAudio: includeAudio
            ) { [weak self] streamError in
                Task { @MainActor [weak self] in
                    await self?.handleStreamRuntimeError(streamError)
                }
            }

            let stream = SCStream(filter: filter, configuration: config, delegate: core)
            try stream.addStreamOutput(core, type: .screen, sampleHandlerQueue: core.videoQueue)
            if includeAudio {
                try stream.addStreamOutput(core, type: .audio, sampleHandlerQueue: core.audioQueue)
            }

            try await stream.startCapture()

            self.recorderCore = core
            self.activeStream = stream
            self.recordingStartDate = Date()
            state.isRecording = true
            startElapsedTimer()
        } catch {
            cleanupOverlays()
            state.isRecording = false
            state.isFinalizing = false
            state.lastError = error.localizedDescription
            let callback = onFinished
            self.onFinished = nil
            callback(.failure(error))
        }
    }

    public func stopRecording() async {
        guard state.isRecording, !state.isFinalizing else { return }
        state.isFinalizing = true
        state.isRecording = false
        stopElapsedTimer()

        let duration = recordingStartDate.map { Date().timeIntervalSince($0) } ?? state.elapsedSeconds
        let stream = activeStream
        let core = recorderCore
        let outputURL = activeOutputURL
        let format = activeFormat
        let callback = onFinished

        activeStream = nil
        recorderCore = nil
        onFinished = nil
        activeOutputURL = nil
        recordingStartDate = nil

        if let stream {
            try? await stream.stopCapture()
        }

        cleanupOverlays()

        guard let core, let outputURL else {
            state.isFinalizing = false
            return
        }

        do {
            try await core.finish()
            state.isFinalizing = false
            callback?(.success(RecordingResult(fileURL: outputURL, format: format, duration: duration)))
        } catch {
            state.isFinalizing = false
            state.lastError = error.localizedDescription
            callback?(.failure(error))
        }
    }

    public func cancelRecording() async {
        guard state.isRecording || state.isFinalizing else { return }
        state.isRecording = false
        state.isFinalizing = false
        stopElapsedTimer()

        let stream = activeStream
        let core = recorderCore
        let outputURL = activeOutputURL

        activeStream = nil
        recorderCore = nil
        onFinished = nil
        activeOutputURL = nil
        recordingStartDate = nil

        if let stream {
            try? await stream.stopCapture()
        }
        core?.cancel()
        cleanupOverlays()

        if let outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
        HUDController.shared.show(symbol: "xmark.circle", title: "Recording Cancelled")
    }

    private func handleStreamRuntimeError(_ error: Error) async {
        guard state.isRecording else { return }
        await stopRecording()
        state.lastError = error.localizedDescription
    }

    private func startElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let start = self.recordingStartDate else { return }
                self.state.elapsedSeconds = Date().timeIntervalSince(start)
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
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

        // Position centered above capture rect if room, else below, else top-center of visible frame.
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

    private static func makeOutputURL(in dir: URL, format: RecordingFormat) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = formatter.string(from: Date())
        return dir.appendingPathComponent("Rig-Recording-\(stamp).\(format.fileExtension)")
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
    case gifDestinationFailed
    case noFramesCaptured

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return "Could not match target display for screen recording."
        case .writerSetupFailed(let msg):
            return "Failed to configure video writer: \(msg)"
        case .gifDestinationFailed:
            return "Failed to create animated GIF file."
        case .noFramesCaptured:
            return "No video frames were captured."
        }
    }
}

/// Serial-queue-isolated ScreenCaptureKit output consumer writing either MP4 (AVAssetWriter) or GIF (CGImageDestination).
private final class StreamRecorderCore: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let videoQueue = DispatchQueue(label: "ai.minocorp.rig.recording.video", qos: .userInitiated)
    let audioQueue = DispatchQueue(label: "ai.minocorp.rig.recording.audio", qos: .userInitiated)

    private let outputURL: URL
    private let format: RecordingFormat
    private let width: Int
    private let height: Int
    private let fps: Int
    private let includeAudio: Bool
    private let onRuntimeError: @Sendable (Error) -> Void

    // Synchronized strictly on `writerQueue`
    private let writerQueue = DispatchQueue(label: "ai.minocorp.rig.recording.writer", qos: .userInitiated)
    private var isClosed = false
    private var frameCount = 0

    // MP4 state
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var sessionStarted = false

    // GIF state
    private var gifDestination: CGImageDestination?
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var lastGIFFrameTime: CMTime = .invalid

    init(
        outputURL: URL,
        format: RecordingFormat,
        width: Int,
        height: Int,
        fps: Int,
        includeAudio: Bool,
        onRuntimeError: @escaping @Sendable (Error) -> Void
    ) throws {
        self.outputURL = outputURL
        self.format = format
        self.width = width
        self.height = height
        self.fps = fps
        self.includeAudio = includeAudio
        self.onRuntimeError = onRuntimeError
        super.init()

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        switch format {
        case .mp4:
            try setupMP4Writer()
        case .gif:
            try setupGIFDestination()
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
            // Check frame status attachment so idle/blank frames are skipped cleanly.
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
        guard !isClosed else { return }

        switch format {
        case .mp4:
            guard let writer = assetWriter, let vInput = videoInput, let adaptor = pixelBufferAdaptor else { return }
            if writer.status == .failed { return }
            if !sessionStarted {
                writer.startSession(atSourceTime: pts)
                sessionStarted = true
            }
            guard vInput.isReadyForMoreMediaData else { return }
            if adaptor.append(pixelBuffer, withPresentationTime: pts) {
                frameCount += 1
            }

        case .gif:
            guard let dest = gifDestination else { return }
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
        guard !isClosed, sessionStarted, let aInput = audioInput, aInput.isReadyForMoreMediaData else { return }
        _ = aInput.append(sampleBuffer)
    }

    func finish() async throws {
        try await withCheckedThrowingContinuation { continuation in
            writerQueue.async { [self] in
                if isClosed {
                    continuation.resume()
                    return
                }
                isClosed = true

                switch format {
                case .mp4:
                    guard let writer = assetWriter else {
                        continuation.resume(throwing: RecordingEngineError.noFramesCaptured)
                        return
                    }
                    guard frameCount > 0, sessionStarted else {
                        writer.cancelWriting()
                        try? FileManager.default.removeItem(at: outputURL)
                        continuation.resume(throwing: RecordingEngineError.noFramesCaptured)
                        return
                    }
                    videoInput?.markAsFinished()
                    audioInput?.markAsFinished()
                    nonisolated(unsafe) let finishingWriter = writer
                    finishingWriter.finishWriting {
                        if finishingWriter.status == .completed {
                            continuation.resume()
                        } else {
                            continuation.resume(throwing: finishingWriter.error ?? RecordingEngineError.writerSetupFailed("Finish writing failed."))
                        }
                    }

                case .gif:
                    guard let dest = gifDestination, frameCount > 0 else {
                        try? FileManager.default.removeItem(at: outputURL)
                        continuation.resume(throwing: RecordingEngineError.noFramesCaptured)
                        return
                    }
                    let ok = CGImageDestinationFinalize(dest)
                    gifDestination = nil
                    if ok {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: RecordingEngineError.gifDestinationFailed)
                    }
                }
            }
        }
    }

    func cancel() {
        writerQueue.async { [self] in
            isClosed = true
            assetWriter?.cancelWriting()
            assetWriter = nil
            videoInput = nil
            audioInput = nil
            pixelBufferAdaptor = nil
            gifDestination = nil
        }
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
            Circle()
                .fill(Color.red)
                .frame(width: 9, height: 9)
                .opacity(pulse ? 0.35 : 1.0)
                .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)

            Text(state.activeFormat.shortLabel)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))

            Text(state.formattedElapsed)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)

            Spacer(minLength: 4)

            Button(action: onStop) {
                Label("Stop", systemImage: "stop.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.red, in: Capsule())
            }
            .buttonStyle(.plain)

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.07), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Cancel Recording")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.5)
        )
        .onAppear {
            pulse = true
        }
    }
}
