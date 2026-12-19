import AppKit
import Carbon
import CoreGraphics
import ImageIO
import Observation
import os
@preconcurrency import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers
import Vision
import CoreKit
import CoreUI

public struct ScreenCaptureConfig: ModuleConfig {
    public var saveDirectoryPath: String
    public var copyScreenshotToClipboard: Bool
    public var showQuickAccessOverlay: Bool
    public var quickAccessAutoDismissSeconds: Int
    public var showCursorInScreenshots: Bool
    public var recordingFormat: RecordingFormat
    public var recordingFPS: Int
    public var gifFPS: Int
    public var recordSystemAudio: Bool
    public var colorFormat: CaptureColorFormat
    public var scrollingMaxFrames: Int
    public var scrollingStepPixels: Int

    public static let defaultSaveDirectoryPath = "~/Desktop"

    public init() {
        self.init(saveDirectoryPath: Self.defaultSaveDirectoryPath)
    }

    public init(
        saveDirectoryPath: String,
        copyScreenshotToClipboard: Bool = true,
        showQuickAccessOverlay: Bool = true,
        quickAccessAutoDismissSeconds: Int = 8,
        showCursorInScreenshots: Bool = false,
        recordingFormat: RecordingFormat = .mp4,
        recordingFPS: Int = 30,
        gifFPS: Int = 12,
        recordSystemAudio: Bool = false,
        colorFormat: CaptureColorFormat = .hex,
        scrollingMaxFrames: Int = 18,
        scrollingStepPixels: Int = 380
    ) {
        self.saveDirectoryPath = saveDirectoryPath
        self.copyScreenshotToClipboard = copyScreenshotToClipboard
        self.showQuickAccessOverlay = showQuickAccessOverlay
        self.quickAccessAutoDismissSeconds = quickAccessAutoDismissSeconds
        self.showCursorInScreenshots = showCursorInScreenshots
        self.recordingFormat = recordingFormat
        self.recordingFPS = recordingFPS
        self.gifFPS = gifFPS
        self.recordSystemAudio = recordSystemAudio
        self.colorFormat = colorFormat
        self.scrollingMaxFrames = scrollingMaxFrames
        self.scrollingStepPixels = scrollingStepPixels
    }

    /// Clamps every number into the range the module uses (§7). A hand-edited thumbnail
    /// delay no longer reaches the sleep duration unbounded.
    public func sanitized() -> ScreenCaptureConfig {
        var config = self
        if config.saveDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            config.saveDirectoryPath = Self.defaultSaveDirectoryPath
        }
        config.quickAccessAutoDismissSeconds = config.quickAccessAutoDismissSeconds.clamped(to: 0...600)
        config.recordingFPS = config.recordingFPS.clamped(to: 15...60)
        config.gifFPS = config.gifFPS.clamped(to: 5...20)
        config.scrollingMaxFrames = config.scrollingMaxFrames.clamped(to: 3...40)
        config.scrollingStepPixels = config.scrollingStepPixels.clamped(to: 80...1200)
        return config
    }

    public var resolvedSaveDirectoryURL: URL {
        let expanded = (saveDirectoryPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }
}

@MainActor
@Observable
public final class ScreenCaptureState {
    public var config: ScreenCaptureConfig = ScreenCaptureConfig()
    public var isScrollingCaptureActive: Bool = false
    public var scrollingFramesCaptured: Int = 0
    public var isRunningOCR: Bool = false
    public var lastSavedFileURL: URL?
    public var lastStatusMessage: String?
}

@MainActor
public final class ScreenCaptureModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.screenCapture,
        name: "Screen Capture",
        symbolName: "camera.viewfinder",
        requiredPermissions: [.screenRecording],
        optionalPermissions: [.accessibility],
        supportsControlCenter: true
    )

    public enum ActionID {
        public static let area = "screenCapture.area"
        public static let fullscreen = "screenCapture.fullscreen"
        public static let scrolling = "screenCapture.scrolling"
        public static let ocr = "screenCapture.ocr"
        public static let colorPicker = "screenCapture.colorPicker"
        public static let ruler = "screenCapture.ruler"
        public static let record = "screenCapture.record"
    }

    public var defaultHotkeys: [String: HotkeySpec] {
        [
            ActionID.area: HotkeySpec(keyCode: UInt32(kVK_ANSI_4), modifiers: ["control", "option", "shift"]),
            ActionID.fullscreen: HotkeySpec(keyCode: UInt32(kVK_ANSI_5), modifiers: ["control", "option", "shift"]),
            ActionID.scrolling: HotkeySpec(keyCode: UInt32(kVK_ANSI_6), modifiers: ["control", "option", "shift"]),
            ActionID.ocr: HotkeySpec(keyCode: UInt32(kVK_ANSI_O), modifiers: ["control", "option", "shift"]),
            ActionID.colorPicker: HotkeySpec(keyCode: UInt32(kVK_ANSI_C), modifiers: ["control", "option", "shift"]),
            ActionID.ruler: HotkeySpec(keyCode: UInt32(kVK_ANSI_R), modifiers: ["control", "option", "shift"]),
            ActionID.record: HotkeySpec(keyCode: UInt32(kVK_ANSI_V), modifiers: ["control", "option", "shift"])
        ]
    }

    public var hotkeyDescriptors: [HotkeyDescriptor] {
        [
            HotkeyDescriptor(id: ActionID.area, moduleID: id, moduleName: name, actionTitle: "Capture area"),
            HotkeyDescriptor(id: ActionID.fullscreen, moduleID: id, moduleName: name, actionTitle: "Capture screen"),
            HotkeyDescriptor(id: ActionID.scrolling, moduleID: id, moduleName: name, actionTitle: "Scrolling capture"),
            HotkeyDescriptor(id: ActionID.ocr, moduleID: id, moduleName: name, actionTitle: "Copy text from area"),
            HotkeyDescriptor(id: ActionID.colorPicker, moduleID: id, moduleName: name, actionTitle: "Pick color"),
            HotkeyDescriptor(id: ActionID.ruler, moduleID: id, moduleName: name, actionTitle: "Measure pixels"),
            HotkeyDescriptor(id: ActionID.record, moduleID: id, moduleName: name, actionTitle: "Record area")
        ]
    }

    public let state = ScreenCaptureState()
    public let recordingEngine = ScreenRecordingEngine()

    private var runtime: ModuleRuntime?
    private let areaSelector = AreaSelectionOverlayController()
    private let colorPicker = ColorPickerOverlayController()
    private let pixelRuler = PixelRulerOverlayController()
    private let quickAccess = QuickAccessOverlayController()
    private var annotationWindows: [CaptureAnnotationWindowController] = []
    private var pinnedWindows: [PinnedCaptureWindow] = []

    private var scrolling = ScrollingSession()
    private var scrollingTask: RuntimeHandle?
    private var scrollingPillPanel: NSPanel?
    private var scrollingKeyMonitor: Any?

    /// The PNG of the image on the Quick Access card, so Copy, Save and drag reuse one
    /// encode (S4). Cleared when the card goes away.
    private var cardPNG: (image: CGImage, data: Data)?

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        runtime = rt
        state.config = rt.config.load(ScreenCaptureConfig.self)

        rt.hotkeys.bind(ActionID.area) { [weak self] in self?.triggerAreaCapture() }
        rt.hotkeys.bind(ActionID.fullscreen) { [weak self] in self?.triggerFullscreenCapture() }
        rt.hotkeys.bind(ActionID.scrolling) { [weak self] in self?.triggerScrollingCapture() }
        rt.hotkeys.bind(ActionID.ocr) { [weak self] in self?.triggerAreaOCR() }
        rt.hotkeys.bind(ActionID.colorPicker) { [weak self] in self?.triggerColorPicker() }
        rt.hotkeys.bind(ActionID.ruler) { [weak self] in self?.triggerPixelRuler() }
        rt.hotkeys.bind(ActionID.record) { [weak self] in self?.triggerOrToggleRecording() }

        // Overlay panels, NSEvent monitors and the cursor stack have no runtime API. This
        // takes them down when the runtime closes, also when willStop ran out of time.
        rt.onClose { [weak self, weak rt] in
            guard let self else { return }
            self.tearDownUI()
            if self.runtime === rt {
                self.runtime = nil
            }
        }

        // Thumbnail files a previous run could not delete (S5).
        rt.task("quickAccess.sweep") { [weak self] in
            await self?.sweepQuickAccessFiles()
        }
    }

    public func willStop(_ rt: ModuleRuntime) async {
        tearDownUI()
        await recordingEngine.shutdown()
        await sweepQuickAccessFiles()
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        state.config = rt.config.load(ScreenCaptureConfig.self)
    }

    /// Changes a setting from the running module, for example the color picker's format.
    public func updateConfig(_ mutate: (inout ScreenCaptureConfig) -> Void) {
        var next = state.config
        mutate(&next)
        next = next.sanitized()
        state.config = next
        runtime?.config.save(next)
    }

    private var activeRuntime: ModuleRuntime? {
        guard let runtime, runtime.isOpen else { return nil }
        return runtime
    }

    /// Whether `rt` is still this module's open runtime, checked after every await before
    /// touching UI.
    private func isCurrent(_ rt: ModuleRuntime) -> Bool {
        runtime === rt && rt.isOpen
    }

    private func tearDownUI() {
        areaSelector.cancel()
        colorPicker.cancel()
        pixelRuler.dismiss()
        quickAccess.dismiss()
        cancelScrollingCapture()
        for window in annotationWindows {
            window.close()
        }
        annotationWindows.removeAll()
        for pin in pinnedWindows {
            pin.close()
        }
        pinnedWindows.removeAll()
        cardPNG = nil
    }

    // MARK: Captures

    public func triggerAreaCapture() {
        guard let rt = activeRuntime else { return }
        cancelTransientOverlays()
        areaSelector.beginSelection(modeTitle: "Area Capture") { [weak self] selection in
            guard let self, let selection else { return }
            rt.task("capture.area") { [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: .milliseconds(65))
                guard self.isCurrent(rt) else { return }
                do {
                    let image = try await CaptureDeadline.run(CaptureDeadline.standard) {
                        try await self.captureRegion(selection)
                    }
                    guard self.isCurrent(rt) else { return }
                    self.presentCapturedImage(image, label: "Screenshot")
                } catch {
                    HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Capture Failed", subtitle: error.localizedDescription)
                }
            }
        }
    }

    public func triggerFullscreenCapture() {
        guard let rt = activeRuntime else { return }
        cancelTransientOverlays()
        let screen = FloatingPanelController<AnyView>.screenUnderCursor() ?? NSScreen.main
        guard let screen else { return }
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        let scale = screen.backingScaleFactor

        rt.task("capture.fullscreen") { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(50))
            guard self.isCurrent(rt) else { return }
            do {
                let image = try await CaptureDeadline.run(CaptureDeadline.standard) {
                    try await self.captureDisplay(displayID: displayID, scale: scale)
                }
                guard self.isCurrent(rt) else { return }
                self.presentCapturedImage(image, label: "Fullscreen Capture")
            } catch {
                HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Capture Failed", subtitle: error.localizedDescription)
            }
        }
    }

    // MARK: Scrolling capture

    public func triggerScrollingCapture() {
        guard activeRuntime != nil else { return }
        switch scrolling.hotkeyAction {
        case .requestStop:
            scrolling.requestStop()
            return
        case .forceCancel:
            // A stop was already requested and the session still runs, so a capture call
            // is stuck. End the session now instead of waiting for it (S9).
            runtime?.log.info("scrolling capture did not stop after a stop request; cancelling it")
            cancelScrollingCapture()
            return
        case .start:
            break
        }
        cancelTransientOverlays()
        areaSelector.beginSelection(modeTitle: "Scrolling Capture") { [weak self] selection in
            guard let self, let selection else { return }
            self.runScrollingCapture(selection: selection)
        }
    }

    private func runScrollingCapture(selection: AreaSelectionResult) {
        guard let rt = activeRuntime else { return }
        cancelScrollingCapture()
        let token = scrolling.begin()
        state.isScrollingCaptureActive = true
        state.scrollingFramesCaptured = 0

        let pill = showScrollingPill(near: selection.appKitRect)
        let pillWindowID = CGWindowID(clamping: pill.windowNumber)
        let excludedWindowIDs: Set<CGWindowID> = pillWindowID > 0 ? [pillWindowID] : []

        scrollingKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor [weak self] in
                    self?.scrolling.requestStop()
                }
            }
        }

        let maxFrames = state.config.scrollingMaxFrames.clamped(to: 3...40)
        let stepPixels = Int32(state.config.scrollingStepPixels.clamped(to: 80...1200))

        scrollingTask = rt.task("scrolling.capture") { [weak self] in
            guard let self else { return }
            // Only ends the UI if this session is still the current one (S8).
            defer { self.endScrollingSession(token) }

            try? await Task.sleep(for: .milliseconds(90))
            var frames: [CGImage] = []

            let cgRect = Self.appKitToCGRect(selection.appKitRect)
            let scrollCenter = CGPoint(x: cgRect.midX, y: cgRect.midY)

            CGWarpMouseCursorPosition(scrollCenter)

            for index in 0..<maxFrames {
                if Task.isCancelled || !self.scrolling.shouldContinue(token) { break }
                do {
                    let frame = try await CaptureDeadline.run(CaptureDeadline.scrollingFrame) {
                        try await self.captureRegion(selection, excludingWindowIDs: excludedWindowIDs)
                    }
                    if let previous = frames.last {
                        let same = try await rt.blocking("scrolling.compare", timeout: .seconds(5)) {
                            ScrollingStitcher.areFramesNearlyIdentical(previous, frame)
                        }
                        if same {
                            break
                        }
                    }
                    frames.append(frame)
                    if self.scrolling.owns(token) {
                        self.state.scrollingFramesCaptured = frames.count
                    }
                } catch {
                    if frames.isEmpty {
                        if self.scrolling.owns(token) {
                            HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Scroll Capture Failed", subtitle: error.localizedDescription)
                        }
                        return
                    }
                    break
                }

                if index + 1 >= maxFrames || !self.scrolling.shouldContinue(token) || Task.isCancelled {
                    break
                }

                Self.postScrollDownEvent(at: scrollCenter, pixels: stepPixels)
                try? await Task.sleep(for: .milliseconds(340))
            }

            // A stop keeps what was captured; a forced cancel or the module stopping does not.
            guard !frames.isEmpty, !Task.isCancelled, self.scrolling.owns(token) else { return }
            let capturedFrames = frames
            let stitched: CGImage?
            do {
                stitched = try await rt.blocking("scrolling.stitch", timeout: .seconds(30)) {
                    ScrollingStitcher.stitch(frames: capturedFrames)
                }
            } catch {
                HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Scroll Capture Failed", subtitle: error.localizedDescription)
                return
            }
            guard let stitched, self.scrolling.owns(token), self.isCurrent(rt) else { return }
            self.endScrollingSession(token)
            self.presentCapturedImage(stitched, label: "Scrolling Capture (\(capturedFrames.count) frames)")
        }
    }

    /// Ends the session of `token` and its UI, unless a newer session replaced it (S8).
    private func endScrollingSession(_ token: UInt64) {
        guard scrolling.end(token) else { return }
        cleanupScrollingUI()
    }

    private func cancelScrollingCapture() {
        scrollingTask?.cancel()
        scrollingTask = nil
        endScrollingSession(scrolling.generation)
    }

    private func cleanupScrollingUI() {
        state.isScrollingCaptureActive = false
        if let monitor = scrollingKeyMonitor {
            NSEvent.removeMonitor(monitor)
            scrollingKeyMonitor = nil
        }
        scrollingPillPanel?.orderOut(nil)
        scrollingPillPanel = nil
    }

    private func showScrollingPill(near rect: NSRect) -> NSPanel {
        scrollingPillPanel?.orderOut(nil)
        let size = NSSize(width: 224, height: 38)
        let screen = FloatingPanelController<AnyView>.screenUnderCursor() ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = rect.midX - size.width / 2
        x = max(vf.minX + 12, min(x, vf.maxX - size.width - 12))
        let y = rect.maxY + 14 + size.height <= vf.maxY ? rect.maxY + 14 : max(vf.minY + 14, rect.minY - size.height - 14)

        let p = NSPanel(
            contentRect: NSRect(origin: NSPoint(x: x, y: y), size: size),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.contentView = NSHostingView(rootView: ScrollingProgressPillView(state: state) { [weak self] in
            self?.scrolling.requestStop()
        })
        p.orderFrontRegardless()
        scrollingPillPanel = p
        return p
    }

    private static func postScrollDownEvent(at cgPoint: CGPoint, pixels: Int32) {
        let steps = 4
        let perStep = -max(20, pixels / Int32(steps))
        for _ in 0..<steps {
            if let ev = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 1,
                wheel1: perStep,
                wheel2: 0,
                wheel3: 0
            ) {
                ev.location = cgPoint
                ev.post(tap: .cghidEventTap)
            }
        }
    }

    // MARK: OCR

    public func triggerAreaOCR() {
        guard let rt = activeRuntime else { return }
        cancelTransientOverlays()
        areaSelector.beginSelection(modeTitle: "Area OCR") { [weak self] selection in
            guard let self, let selection else { return }
            rt.task("capture.ocr") { [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: .milliseconds(65))
                guard self.isCurrent(rt) else { return }
                do {
                    let image = try await CaptureDeadline.run(CaptureDeadline.standard) {
                        try await self.captureRegion(selection)
                    }
                    await self.runOCROnImage(image)
                } catch {
                    HUDController.shared.show(symbol: "exclamationmark.triangle", title: "OCR Capture Failed", subtitle: error.localizedDescription)
                }
            }
        }
    }

    public func runOCROnImage(_ cgImage: CGImage) async {
        guard let rt = activeRuntime else { return }
        state.isRunningOCR = true
        defer { state.isRunningOCR = false }

        do {
            let text = try await rt.blocking("ocr", timeout: .seconds(30)) {
                try Self.recognizeText(in: cgImage)
            }
            guard isCurrent(rt) else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                HUDController.shared.show(symbol: "text.viewfinder", title: "No Text Found")
                return
            }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(trimmed, forType: .string)

            let lineCount = trimmed.components(separatedBy: .newlines).count
            let charCount = trimmed.count
            state.lastStatusMessage = "OCR copied \(charCount) chars (\(lineCount) lines)"
            HUDController.shared.show(
                symbol: "text.viewfinder",
                title: "Copied Text",
                subtitle: "\(charCount) chars · \(lineCount) line\(lineCount == 1 ? "" : "s")"
            )
        } catch {
            HUDController.shared.show(symbol: "exclamationmark.triangle", title: "OCR Failed", subtitle: error.localizedDescription)
        }
    }

    private func startOCR(_ image: CGImage) {
        activeRuntime?.task("ocr.image") { [weak self] in
            await self?.runOCROnImage(image)
        }
    }

    /// Runs on the work queue.
    private nonisolated static func recognizeText(in cgImage: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        let observations = request.results ?? []
        let lines = observations.compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }

    // MARK: Color picker and ruler

    public func triggerColorPicker() {
        guard let rt = activeRuntime else { return }
        cancelTransientOverlays()
        rt.task("capture.colorPicker") { [weak self] in
            guard let self else { return }
            do {
                let snapshots = try await CaptureDeadline.run(CaptureDeadline.standard) {
                    try await self.captureAllDisplaySnapshots()
                }
                guard self.isCurrent(rt) else { return }
                self.colorPicker.beginPicking(
                    snapshots: snapshots,
                    initialFormat: self.state.config.colorFormat
                ) { [weak self] picked, usedFormat in
                    guard let self, let picked else { return }
                    let formatted = picked.formatted(as: usedFormat)
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(formatted, forType: .string)

                    self.updateConfig { cfg in
                        cfg.colorFormat = usedFormat
                    }

                    HUDController.shared.show(
                        symbol: "eyedropper.halffull",
                        title: formatted,
                        subtitle: "Copied \(usedFormat.shortName) color"
                    )
                }
            } catch {
                HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Color picker failed", subtitle: error.localizedDescription)
            }
        }
    }

    public func triggerPixelRuler() {
        guard activeRuntime != nil else { return }
        cancelTransientOverlays()
        pixelRuler.show { dimensions in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(dimensions, forType: .string)
            HUDController.shared.show(symbol: "ruler", title: dimensions, subtitle: "Copied dimensions")
        }
    }

    // MARK: Recording

    public func triggerOrToggleRecording() {
        guard let rt = activeRuntime else { return }
        let recording = recordingEngine.state
        if recording.isActive {
            // While the stream is still starting the stop is applied once it runs (S2).
            rt.task("recording.stop") { [weak self] in
                await self?.recordingEngine.stopRecording()
            }
            return
        }
        guard !recording.isFinalizing else { return }

        cancelTransientOverlays()
        let formatLabel = state.config.recordingFormat.shortLabel
        areaSelector.beginSelection(modeTitle: "Record \(formatLabel)") { [weak self] selection in
            guard let self, let selection else { return }
            guard let screen = Self.screen(for: selection.displayID) ?? NSScreen.main else { return }
            let config = self.state.config
            let options = RecordingOptions(
                format: config.recordingFormat,
                videoFPS: config.recordingFPS,
                gifFPS: config.gifFPS,
                recordSystemAudio: config.recordSystemAudio,
                showCursor: true,
                outputDirectory: config.resolvedSaveDirectoryURL
            )
            rt.task("recording.start") { [weak self] in
                guard let self else { return }
                await self.recordingEngine.startRecording(
                    appKitRect: selection.appKitRect,
                    screen: screen,
                    options: options,
                    runtime: rt,
                    settleDelay: .milliseconds(70)
                ) { [weak self] result in
                    self?.recordingFinished(result)
                }
            }
        }
    }

    private func recordingFinished(_ result: Result<RecordingResult, Error>) {
        switch result {
        case .success(let rec):
            state.lastSavedFileURL = rec.fileURL
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([rec.fileURL as NSURL])
            if let limit = rec.stoppedAtLimit {
                let reason = limit == .duration
                    ? "GIF recordings stop after 60 seconds"
                    : "Stopped early to limit memory use"
                HUDController.shared.show(
                    symbol: "photo.stack",
                    title: "GIF Limit Reached",
                    subtitle: "\(reason) · Saved \(rec.fileURL.lastPathComponent)",
                    duration: 3
                )
            } else {
                HUDController.shared.show(
                    symbol: rec.format == .gif ? "photo.stack" : "video.fill",
                    title: "Saved \(rec.format.shortLabel)",
                    subtitle: rec.fileURL.lastPathComponent
                )
            }
        case .failure(let error):
            HUDController.shared.show(
                symbol: "exclamationmark.triangle",
                title: "Recording Failed",
                subtitle: error.localizedDescription
            )
        }
    }

    // MARK: Presenting, copying and saving

    /// Shows the thumbnail at once; encoding, the clipboard and files follow off the main
    /// thread with a single PNG encode (S4).
    private func presentCapturedImage(_ image: CGImage, label: String) {
        guard let rt = activeRuntime else { return }
        let config = state.config
        state.lastStatusMessage = "\(label): \(image.width) × \(image.height) px"

        var dragFile: QuickAccessDragFile?
        if config.showQuickAccessOverlay {
            let file = QuickAccessDragFile()
            dragFile = file
            let dismissDelay = TimeInterval(config.quickAccessAutoDismissSeconds.clamped(to: 0...600))
            quickAccess.show(
                image: image,
                autoDismissSeconds: dismissDelay,
                dragFile: file,
                onCopy: { [weak self] in
                    self?.copyImageToClipboard(image, showHUD: true)
                },
                onSave: { [weak self] in
                    self?.saveImageToDisk(image, showHUD: true)
                },
                onAnnotate: { [weak self] in
                    self?.openAnnotationEditor(for: image)
                },
                onPin: { [weak self] in
                    self?.pinImageOnTop(image)
                },
                onOCR: { [weak self] in
                    self?.startOCR(image)
                },
                onDismissed: { [weak self] in
                    self?.quickAccessDismissed(file, image: image)
                }
            )
        }

        rt.task("capture.present") { [weak self] in
            guard let self else { return }
            do {
                let png = try await self.pngData(for: image, rt)
                if let dragFile, !dragFile.isDiscarded {
                    self.cardPNG = (image, png)
                }
                guard self.isCurrent(rt) else { return }
                if config.copyScreenshotToClipboard {
                    await self.writeImageToPasteboard(image, png: png, rt, showHUD: !config.showQuickAccessOverlay)
                }
                if let dragFile {
                    await self.writeQuickAccessFile(png, into: dragFile, rt)
                } else if !config.copyScreenshotToClipboard {
                    await self.savePNG(png, rt, showHUD: true)
                }
            } catch {
                rt.log.error("could not encode a capture: \(error.localizedDescription, privacy: .public)")
                HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Capture Failed", subtitle: error.localizedDescription)
            }
        }
    }

    public func copyImageToClipboard(_ image: CGImage, showHUD: Bool = true) {
        guard let rt = activeRuntime else { return }
        // Read now: the card that asked is dismissed before the task runs.
        let cached = cachedPNG(for: image)
        rt.task("clipboard.copy") { [weak self] in
            guard let self else { return }
            do {
                let png: Data
                if let cached {
                    png = cached
                } else {
                    png = try await self.pngData(for: image, rt)
                }
                await self.writeImageToPasteboard(image, png: png, rt, showHUD: showHUD)
            } catch {
                HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Copy Failed", subtitle: error.localizedDescription)
            }
        }
    }

    public func saveImageToDisk(_ image: CGImage, showHUD: Bool = true) {
        guard let rt = activeRuntime else { return }
        let cached = cachedPNG(for: image)
        rt.task("capture.save") { [weak self] in
            guard let self else { return }
            do {
                let png: Data
                if let cached {
                    png = cached
                } else {
                    png = try await self.pngData(for: image, rt)
                }
                await self.savePNG(png, rt, showHUD: showHUD)
            } catch {
                HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Save Failed", subtitle: error.localizedDescription)
            }
        }
    }

    private func cachedPNG(for image: CGImage) -> Data? {
        guard let cardPNG, cardPNG.image === image else { return nil }
        return cardPNG.data
    }

    private func pngData(for image: CGImage, _ rt: ModuleRuntime) async throws -> Data {
        if let cached = cachedPNG(for: image) {
            return cached
        }
        return try await rt.blocking("capture.encode", timeout: .seconds(20)) {
            try CaptureImageCodec.png(image)
        }
    }

    /// PNG always; TIFF too unless the image is large (S4).
    private func writeImageToPasteboard(_ image: CGImage, png: Data, _ rt: ModuleRuntime, showHUD: Bool) async {
        var tiff: Data?
        if CaptureClipboardPolicy.includesTIFF(width: image.width, height: image.height) {
            tiff = try? await rt.blocking("capture.encodeTIFF", timeout: .seconds(20)) {
                CaptureImageCodec.data(image, type: .tiff)
            }
        }
        guard isCurrent(rt) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
        if let tiff {
            pb.setData(tiff, forType: .tiff)
        }
        if showHUD {
            HUDController.shared.show(symbol: "doc.on.clipboard", title: "Copied")
        }
    }

    private func savePNG(_ png: Data, _ rt: ModuleRuntime, showHUD: Bool) async {
        let directory = state.config.resolvedSaveDirectoryURL
        let stamp = Self.timestamp("yyyy-MM-dd-HHmmss")
        do {
            let url = try await rt.blocking("capture.write", timeout: .seconds(10)) {
                try CaptureFiles.writeCapture(png, to: directory, stamp: stamp)
            }
            state.lastSavedFileURL = url
            if showHUD {
                HUDController.shared.show(
                    symbol: "square.and.arrow.down",
                    title: "Saved",
                    subtitle: url.lastPathComponent
                )
            }
        } catch {
            HUDController.shared.show(
                symbol: "exclamationmark.triangle",
                title: "Save Failed",
                subtitle: error.localizedDescription
            )
        }
    }

    // MARK: Quick Access files (S5)

    private func writeQuickAccessFile(_ png: Data, into dragFile: QuickAccessDragFile, _ rt: ModuleRuntime) async {
        guard !dragFile.isDiscarded else { return }
        let stamp = Self.timestamp("yyyyMMdd-HHmmss")
        let written = try? await rt.blocking("quickAccess.write", timeout: .seconds(10)) {
            try QuickAccessTempStore.write(png, stamp: stamp)
        }
        guard let url = written else { return }
        if dragFile.isDiscarded {
            // The card went away while the file was written.
            _ = try? await rt.blocking("quickAccess.delete", timeout: .seconds(5)) {
                QuickAccessTempStore.remove(url)
            }
        } else {
            dragFile.url = url
        }
    }

    private func quickAccessDismissed(_ dragFile: QuickAccessDragFile, image: CGImage) {
        if cardPNG?.image === image {
            cardPNG = nil
        }
        guard let url = dragFile.discard(), let rt = activeRuntime else { return }
        rt.task("quickAccess.delete") {
            _ = try? await rt.blocking("quickAccess.delete", timeout: .seconds(5)) {
                QuickAccessTempStore.remove(url)
            }
        }
    }

    private func sweepQuickAccessFiles() async {
        guard let rt = activeRuntime else { return }
        _ = try? await rt.blocking("quickAccess.sweep", timeout: .seconds(5)) {
            QuickAccessTempStore.sweep()
        }
    }

    // MARK: Windows

    public func openAnnotationEditor(for image: CGImage) {
        let controller = CaptureAnnotationWindowController(
            image: image,
            onCopy: { [weak self] rendered in
                self?.copyImageToClipboard(rendered, showHUD: true)
            },
            onSave: { [weak self] rendered in
                self?.saveImageToDisk(rendered, showHUD: true)
            },
            onPin: { [weak self] rendered in
                self?.pinImageOnTop(rendered)
            },
            onOCR: { [weak self] rendered in
                self?.startOCR(rendered)
            },
            onClose: { [weak self] closing in
                self?.annotationWindows.removeAll { $0 === closing }
            }
        )
        annotationWindows.append(controller)
        controller.show()
    }

    public func pinImageOnTop(_ image: CGImage) {
        let pin = PinnedCaptureWindow(
            image: image,
            onCopy: { [weak self] img in
                self?.copyImageToClipboard(img, showHUD: true)
            },
            onSave: { [weak self] img in
                self?.saveImageToDisk(img, showHUD: true)
            },
            onAnnotate: { [weak self] img in
                self?.openAnnotationEditor(for: img)
            },
            onClose: { [weak self] closing in
                self?.pinnedWindows.removeAll { $0 === closing }
            }
        )
        pinnedWindows.append(pin)
        pin.show()
    }

    // MARK: ScreenCaptureKit

    private func captureRegion(_ selection: AreaSelectionResult, excludingWindowIDs: Set<CGWindowID> = []) async throws -> CGImage {
        let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = shareable.displays.first(where: { $0.displayID == selection.displayID }) ?? shareable.displays.first else {
            throw ScreenCaptureError.displayNotFound
        }

        let excludedWindows = excludingWindowIDs.isEmpty
            ? []
            : shareable.windows.filter { excludingWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)

        let cgRect = Self.appKitToCGRect(selection.appKitRect)
        let localRect = CGRect(
            x: max(0, cgRect.minX - scDisplay.frame.minX),
            y: max(0, cgRect.minY - scDisplay.frame.minY),
            width: min(cgRect.width, scDisplay.frame.width),
            height: min(cgRect.height, scDisplay.frame.height)
        )

        let scale = Self.screen(for: selection.displayID)?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let config = SCStreamConfiguration()
        config.sourceRect = localRect
        config.width = Self.pixels(localRect.width * scale)
        config.height = Self.pixels(localRect.height * scale)
        config.scalesToFit = true
        config.showsCursor = state.config.showCursorInScreenshots
        config.capturesAudio = false

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private func captureDisplay(displayID: CGDirectDisplayID, scale: CGFloat) async throws -> CGImage {
        let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = shareable.displays.first(where: { $0.displayID == displayID }) ?? shareable.displays.first else {
            throw ScreenCaptureError.displayNotFound
        }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(origin: .zero, size: scDisplay.frame.size)
        config.width = Self.pixels(scDisplay.frame.width * scale)
        config.height = Self.pixels(scDisplay.frame.height * scale)
        config.scalesToFit = true
        config.showsCursor = state.config.showCursorInScreenshots
        config.capturesAudio = false

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private func captureAllDisplaySnapshots() async throws -> [CGDirectDisplayID: CGImage] {
        let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var results: [CGDirectDisplayID: CGImage] = [:]
        for scDisplay in shareable.displays {
            let scale = Self.screen(for: scDisplay.displayID)?.backingScaleFactor ?? 2.0
            let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(origin: .zero, size: scDisplay.frame.size)
            config.width = Self.pixels(scDisplay.frame.width * scale)
            config.height = Self.pixels(scDisplay.frame.height * scale)
            config.scalesToFit = true
            config.showsCursor = false
            config.capturesAudio = false
            if let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                results[scDisplay.displayID] = img
            }
        }
        if results.isEmpty {
            throw ScreenCaptureError.displayNotFound
        }
        return results
    }

    private func cancelTransientOverlays() {
        areaSelector.cancel()
        colorPicker.cancel()
        pixelRuler.dismiss()
    }

    private static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            (($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value) == displayID
        }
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

    private static func pixels(_ points: CGFloat) -> Int {
        Int(clamping: points, in: 1...32_768, nanDefault: 1, rounding: .toNearestOrAwayFromZero)
    }

    private static func timestamp(_ format: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return formatter.string(from: Date())
    }

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(ScreenCaptureSettingsView(context: context))
    }

    public func makeControls(_ context: ModuleSettingsContext) -> [ControlCenterItem] {
        [
            ControlCenterItem(id: "screenCapture.actions", width: .full) {
                ScreenCaptureControlCard(module: self)
            }
        ]
    }
}

private struct ScrollingProgressPillView: View {
    let state: ScreenCaptureState
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Scrolling… \(state.scrollingFramesCaptured)")
                .font(.callout.weight(.semibold).monospacedDigit())
            Spacer(minLength: 4)
            Button(action: onStop) {
                Label("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelSurface()
    }
}

/// Reads and writes settings through the config store, so it works whether or not the
/// module runs; a running module picks changes up in `configDidChange`.
private struct ScreenCaptureSettingsView: View {
    let context: ModuleSettingsContext

    private var currentConfig: ScreenCaptureConfig {
        context.configStore.moduleConfig(ScreenCaptureConfig.self, moduleID: RigModuleID.screenCapture)
    }

    var body: some View {
        let config = currentConfig

        Section("Screenshots") {
            LabeledContent("Save to") {
                HStack {
                    Text(config.resolvedSaveDirectoryURL.lastPathComponent)
                        .foregroundStyle(.secondary)
                    Button("Choose…", action: chooseSaveFolder)
                }
            }
            SettingsToggle("Copy to clipboard", isOn: binding(\.copyScreenshotToClipboard))
            SettingsToggle("Show thumbnail after capture", isOn: binding(\.showQuickAccessOverlay))
            SettingsToggle("Include pointer", isOn: binding(\.showCursorInScreenshots))
        }

        Section("Recording") {
            Picker("Format", selection: binding(\.recordingFormat)) {
                ForEach(RecordingFormat.allCases) { format in
                    Text(format.shortLabel).tag(format)
                }
            }
            if config.recordingFormat == .mp4 {
                SettingsToggle("Record system audio", isOn: binding(\.recordSystemAudio))
                if config.recordSystemAudio && !context.permissionCenter.isGranted(.audioCapture) {
                    PermissionNotice(.audioCapture, center: context.permissionCenter)
                }
            } else {
                Picker("Frame rate", selection: binding(\.gifFPS)) {
                    Text("10 fps").tag(10)
                    Text("12 fps").tag(12)
                    Text("15 fps").tag(15)
                }
            }
        }

        Section {
            DisclosureGroup("Advanced") {
                Picker("Color format", selection: binding(\.colorFormat)) {
                    ForEach(CaptureColorFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                Picker("Thumbnail stays for", selection: binding(\.quickAccessAutoDismissSeconds)) {
                    Text("Until dismissed").tag(0)
                    Text("5 seconds").tag(5)
                    Text("8 seconds").tag(8)
                    Text("15 seconds").tag(15)
                    Text("30 seconds").tag(30)
                }
                if config.recordingFormat == .mp4 {
                    Picker("Video frame rate", selection: binding(\.recordingFPS)) {
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }
                }
            }
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ScreenCaptureConfig, Value>) -> Binding<Value> {
        Binding(
            get: { currentConfig[keyPath: keyPath] },
            set: { value in update { $0[keyPath: keyPath] = value } }
        )
    }

    private func update(_ mutate: (inout ScreenCaptureConfig) -> Void) {
        var next = currentConfig
        mutate(&next)
        context.configStore.setModuleConfig(next, moduleID: RigModuleID.screenCapture)
    }

    private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = currentConfig.resolvedSaveDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            let abbreviated = (url.path as NSString).abbreviatingWithTildeInPath
            update { $0.saveDirectoryPath = abbreviated }
        }
    }
}

private struct ScreenCaptureControlCard: View {
    let module: ScreenCaptureModule

    var body: some View {
        let isRecording = module.recordingEngine.state.isActive

        ControlCard("Screen Capture") {
            HStack {
                ControlActionButton("Area", symbolName: "crop") { module.triggerAreaCapture() }
                ControlActionButton("Screen", symbolName: "rectangle.dashed") { module.triggerFullscreenCapture() }
                ControlActionButton(
                    isRecording ? "Stop" : "Record",
                    symbolName: isRecording ? "stop.fill" : "record.circle"
                ) { module.triggerOrToggleRecording() }
                ControlActionButton("Color", symbolName: "eyedropper") { module.triggerColorPicker() }
            }
        }
    }
}
