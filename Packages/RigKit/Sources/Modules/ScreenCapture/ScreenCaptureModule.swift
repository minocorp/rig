import AppKit
import Carbon
import CoreGraphics
import ImageIO
import Observation
@preconcurrency import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers
import Vision
import CoreKit
import CoreUI

// MARK: - Configuration & State

public struct ScreenCaptureConfig: Codable, Equatable, Sendable {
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
    public var recentColors: [String]
    public var scrollingMaxFrames: Int
    public var scrollingStepPixels: Int

    public init(
        saveDirectoryPath: String = "~/Desktop",
        copyScreenshotToClipboard: Bool = true,
        showQuickAccessOverlay: Bool = true,
        quickAccessAutoDismissSeconds: Int = 8,
        showCursorInScreenshots: Bool = false,
        recordingFormat: RecordingFormat = .mp4,
        recordingFPS: Int = 30,
        gifFPS: Int = 12,
        recordSystemAudio: Bool = false,
        colorFormat: CaptureColorFormat = .hex,
        recentColors: [String] = [],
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
        self.recentColors = recentColors
        self.scrollingMaxFrames = scrollingMaxFrames
        self.scrollingStepPixels = scrollingStepPixels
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

// MARK: - Module

@MainActor
public final class ScreenCaptureModule: UtilityModule {
    public let id = RigModuleID.screenCapture
    public let name = "Screen Capture & Tools"
    public let summary = "Area & scrolling screenshots, instant OCR, color loupe, pixel ruler, annotations, pin-on-top, and MP4/GIF recording"
    public let category: ModuleCategory = .captureAndClipboard
    public let symbolName = "camera.viewfinder"
    public let keywords: [String] = [
        "screenshot", "capture", "screen", "ocr", "text", "color", "picker", "eyedropper",
        "ruler", "pixel", "annotate", "blur", "redact", "pin", "scroll", "record", "video", "gif"
    ]
    public let requiredPermissions: Set<SystemPermission> = [.screenRecording]
    public let optionalPermissions: Set<SystemPermission> = [.accessibility]
    public let supportsControlCenter: Bool = true
    public let defaultControlCenterPinned: Bool = false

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
            HotkeyDescriptor(id: ActionID.area, moduleID: id, moduleName: name, actionTitle: "Capture Area"),
            HotkeyDescriptor(id: ActionID.fullscreen, moduleID: id, moduleName: name, actionTitle: "Capture Fullscreen"),
            HotkeyDescriptor(id: ActionID.scrolling, moduleID: id, moduleName: name, actionTitle: "Scrolling Capture"),
            HotkeyDescriptor(id: ActionID.ocr, moduleID: id, moduleName: name, actionTitle: "Area OCR (Copy Text)"),
            HotkeyDescriptor(id: ActionID.colorPicker, moduleID: id, moduleName: name, actionTitle: "Color Picker Loupe"),
            HotkeyDescriptor(id: ActionID.ruler, moduleID: id, moduleName: name, actionTitle: "Pixel Ruler"),
            HotkeyDescriptor(id: ActionID.record, moduleID: id, moduleName: name, actionTitle: "Record Area (MP4 / GIF)")
        ]
    }

    public let state = ScreenCaptureState()
    public let recordingEngine = ScreenRecordingEngine()

    private weak var moduleContext: ModuleContext?
    private let areaSelector = AreaSelectionOverlayController()
    private let colorPicker = ColorPickerOverlayController()
    private let pixelRuler = PixelRulerOverlayController()
    private let quickAccess = QuickAccessOverlayController()
    private var annotationWindows: [CaptureAnnotationWindowController] = []
    private var pinnedWindows: [PinnedCaptureWindow] = []

    private var scrollingTask: Task<Void, Never>?
    private var scrollingStopRequested = false
    private var scrollingPillPanel: NSPanel?
    private var scrollingKeyMonitor: Any?

    public init() {}

    // IMPORTANT: Never touch ScreenCaptureKit at startup or idle.
    public func start(context: ModuleContext) async throws {
        self.moduleContext = context
        loadConfig(from: context.configStore)

        context.hotkeyRegistry.bindCarbonAction(id: ActionID.area) { [weak self] in
            self?.triggerAreaCapture()
        }
        context.hotkeyRegistry.bindCarbonAction(id: ActionID.fullscreen) { [weak self] in
            self?.triggerFullscreenCapture()
        }
        context.hotkeyRegistry.bindCarbonAction(id: ActionID.scrolling) { [weak self] in
            self?.triggerScrollingCapture()
        }
        context.hotkeyRegistry.bindCarbonAction(id: ActionID.ocr) { [weak self] in
            self?.triggerAreaOCR()
        }
        context.hotkeyRegistry.bindCarbonAction(id: ActionID.colorPicker) { [weak self] in
            self?.triggerColorPicker()
        }
        context.hotkeyRegistry.bindCarbonAction(id: ActionID.ruler) { [weak self] in
            self?.triggerPixelRuler()
        }
        context.hotkeyRegistry.bindCarbonAction(id: ActionID.record) { [weak self] in
            self?.triggerOrToggleRecording()
        }
    }

    public func stop() async {
        areaSelector.cancel()
        colorPicker.cancel()
        pixelRuler.dismiss()
        quickAccess.dismiss()
        cancelScrollingCapture()
        if recordingEngine.state.isRecording {
            await recordingEngine.stopRecording()
        }
        for win in annotationWindows {
            win.close()
        }
        annotationWindows.removeAll()
        for pin in pinnedWindows {
            pin.close()
        }
        pinnedWindows.removeAll()
        moduleContext = nil
    }

    public func reloadConfig(context: ModuleContext) async {
        loadConfig(from: context.configStore)
    }

    private func loadConfig(from store: ConfigStore) {
        state.config = store.decodeModuleConfig(ScreenCaptureConfig.self, moduleID: id, default: ScreenCaptureConfig())
    }

    public func updateConfig(_ mutate: (inout ScreenCaptureConfig) -> Void) {
        var next = state.config
        mutate(&next)
        state.config = next
        moduleContext?.configStore.encodeModuleConfig(next, moduleID: id)
    }

    // MARK: - 1. Area Capture

    public func triggerAreaCapture() {
        cancelTransientOverlays()
        areaSelector.beginSelection(modeTitle: "Area Capture") { [weak self] selection in
            guard let self, let selection else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: .milliseconds(65))
                do {
                    let image = try await self.captureRegion(selection)
                    self.presentCapturedImage(image, label: "Screenshot")
                } catch {
                    HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Capture Failed", subtitle: error.localizedDescription)
                }
            }
        }
    }

    // MARK: - 2. Fullscreen Capture

    public func triggerFullscreenCapture() {
        cancelTransientOverlays()
        let screen = FloatingPanelController<AnyView>.screenUnderCursor() ?? NSScreen.main
        guard let screen else { return }
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()

        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(50))
            do {
                let image = try await self.captureDisplay(displayID: displayID, scale: screen.backingScaleFactor)
                self.presentCapturedImage(image, label: "Fullscreen Capture")
            } catch {
                HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Capture Failed", subtitle: error.localizedDescription)
            }
        }
    }

    // MARK: - 3. Scrolling Capture

    public func triggerScrollingCapture() {
        if state.isScrollingCaptureActive {
            scrollingStopRequested = true
            return
        }
        cancelTransientOverlays()
        areaSelector.beginSelection(modeTitle: "Scrolling Capture") { [weak self] selection in
            guard let self, let selection else { return }
            self.runScrollingCapture(selection: selection)
        }
    }

    private func runScrollingCapture(selection: AreaSelectionResult) {
        scrollingTask?.cancel()
        scrollingStopRequested = false
        state.isScrollingCaptureActive = true
        state.scrollingFramesCaptured = 0

        let pill = showScrollingPill(near: selection.appKitRect)
        let pillWindowID = CGWindowID(pill.windowNumber)

        scrollingKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor [weak self] in
                    self?.scrollingStopRequested = true
                }
            }
        }

        let maxFrames = max(3, min(40, state.config.scrollingMaxFrames))
        let stepPixels = Int32(max(80, min(1200, state.config.scrollingStepPixels)))

        scrollingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.cleanupScrollingUI()
            }

            try? await Task.sleep(for: .milliseconds(90))
            var frames: [CGImage] = []

            let cgRect = Self.appKitToCGRect(selection.appKitRect)
            let scrollCenter = CGPoint(x: cgRect.midX, y: cgRect.midY)

            // Move cursor inside the target scroll region so macOS routes wheel events to the scrollable view.
            CGWarpMouseCursorPosition(scrollCenter)

            for index in 0..<maxFrames {
                if Task.isCancelled || self.scrollingStopRequested { break }
                do {
                    let frame = try await self.captureRegion(selection, excludingWindowIDs: pillWindowID > 0 ? [pillWindowID] : [])
                    if let previous = frames.last {
                        let same = await Task.detached(priority: .userInitiated) {
                            ScrollingStitcher.areFramesNearlyIdentical(previous, frame)
                        }.value
                        if same {
                            break
                        }
                    }
                    frames.append(frame)
                    self.state.scrollingFramesCaptured = frames.count
                } catch {
                    if frames.isEmpty {
                        HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Scroll Capture Failed", subtitle: error.localizedDescription)
                        return
                    }
                    break
                }

                if index + 1 >= maxFrames || self.scrollingStopRequested || Task.isCancelled {
                    break
                }

                // Synthesize smooth scroll-down wheel event at center of capture region.
                Self.postScrollDownEvent(at: scrollCenter, pixels: stepPixels)
                try? await Task.sleep(for: .milliseconds(340))
            }

            guard !frames.isEmpty else { return }
            let capturedFrames = frames
            let stitched = await Task.detached(priority: .userInitiated) {
                ScrollingStitcher.stitch(frames: capturedFrames)
            }.value

            if let stitched {
                self.presentCapturedImage(stitched, label: "Scrolling Capture (\(capturedFrames.count) frames)")
            }
        }
    }

    private func cancelScrollingCapture() {
        scrollingStopRequested = true
        scrollingTask?.cancel()
        scrollingTask = nil
        cleanupScrollingUI()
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
            self?.scrollingStopRequested = true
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

    // MARK: - 4. Instant Area OCR

    public func triggerAreaOCR() {
        cancelTransientOverlays()
        areaSelector.beginSelection(modeTitle: "Area OCR") { [weak self] selection in
            guard let self, let selection else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: .milliseconds(65))
                do {
                    let image = try await self.captureRegion(selection)
                    await self.runOCROnImage(image)
                } catch {
                    HUDController.shared.show(symbol: "exclamationmark.triangle", title: "OCR Capture Failed", subtitle: error.localizedDescription)
                }
            }
        }
    }

    public func runOCROnImage(_ cgImage: CGImage) async {
        state.isRunningOCR = true
        defer { state.isRunningOCR = false }

        do {
            let text = try await Self.recognizeTextAndUnloadVision(in: cgImage)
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

    /// Instantiates Vision objects strictly inside a detached local scope so they unload immediately on completion.
    private nonisolated static func recognizeTextAndUnloadVision(in cgImage: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])
            let observations = request.results ?? []
            let lines = observations.compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n")
        }.value
    }

    // MARK: - 5. Color Picker Loupe

    public func triggerColorPicker() {
        cancelTransientOverlays()
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let snapshots = try await self.captureAllDisplaySnapshots()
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
                        var recent = cfg.recentColors.filter { $0.caseInsensitiveCompare(picked.hexString) != .orderedSame }
                        recent.insert(picked.hexString, at: 0)
                        if recent.count > 16 {
                            recent = Array(recent.prefix(16))
                        }
                        cfg.recentColors = recent
                    }

                    HUDController.shared.show(
                        symbol: "eyedropper.halffull",
                        title: formatted,
                        subtitle: "Copied \(usedFormat.shortName) color"
                    )
                }
            } catch {
                HUDController.shared.show(symbol: "exclamationmark.triangle", title: "Color Picker Failed", subtitle: error.localizedDescription)
            }
        }
    }

    public func copyColorHex(_ hex: String) {
        guard let color = PickedColor.parseHex(hex) else { return }
        let formatted = color.formatted(as: state.config.colorFormat)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(formatted, forType: .string)
        HUDController.shared.show(symbol: "eyedropper.halffull", title: formatted, subtitle: "Copied color")
    }

    // MARK: - 6. Pixel Ruler

    public func triggerPixelRuler() {
        cancelTransientOverlays()
        pixelRuler.show { dimensions in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(dimensions, forType: .string)
            HUDController.shared.show(symbol: "ruler", title: dimensions, subtitle: "Copied dimensions")
        }
    }

    // MARK: - 7. Area Video / GIF Recording

    public func triggerOrToggleRecording() {
        if recordingEngine.state.isRecording {
            Task { @MainActor [weak self] in
                await self?.recordingEngine.stopRecording()
            }
            return
        }

        cancelTransientOverlays()
        let formatLabel = state.config.recordingFormat.shortLabel
        areaSelector.beginSelection(modeTitle: "Record \(formatLabel)") { [weak self] selection in
            guard let self, let selection else { return }
            guard let screen = Self.screen(for: selection.displayID) ?? NSScreen.main else { return }
            let options = RecordingOptions(
                format: self.state.config.recordingFormat,
                videoFPS: self.state.config.recordingFPS,
                gifFPS: self.state.config.gifFPS,
                recordSystemAudio: self.state.config.recordSystemAudio,
                showCursor: true,
                outputDirectory: self.state.config.resolvedSaveDirectoryURL
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: .milliseconds(70))
                await self.recordingEngine.startRecording(
                    appKitRect: selection.appKitRect,
                    screen: screen,
                    options: options
                ) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success(let rec):
                        self.state.lastSavedFileURL = rec.fileURL
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.writeObjects([rec.fileURL as NSURL])
                        HUDController.shared.show(
                            symbol: rec.format == .gif ? "photo.stack" : "video.fill",
                            title: "Saved \(rec.format.shortLabel)",
                            subtitle: rec.fileURL.lastPathComponent
                        )
                    case .failure(let error):
                        HUDController.shared.show(
                            symbol: "exclamationmark.triangle",
                            title: "Recording Failed",
                            subtitle: error.localizedDescription
                        )
                    }
                }
            }
        }
    }

    // MARK: - Capture Delivery, Copy, Save, Annotate, Pin

    private func presentCapturedImage(_ image: CGImage, label: String) {
        if state.config.copyScreenshotToClipboard {
            copyImageToClipboard(image, showHUD: !state.config.showQuickAccessOverlay)
        }

        if state.config.showQuickAccessOverlay {
            let dismissDelay = TimeInterval(max(0, state.config.quickAccessAutoDismissSeconds))
            quickAccess.show(
                image: image,
                autoDismissSeconds: dismissDelay,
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
                    Task { @MainActor [weak self] in
                        await self?.runOCROnImage(image)
                    }
                }
            )
        } else if !state.config.copyScreenshotToClipboard {
            saveImageToDisk(image, showHUD: true)
        }
        state.lastStatusMessage = "\(label): \(image.width) × \(image.height) px"
    }

    public func copyImageToClipboard(_ image: CGImage, showHUD: Bool = true) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        if let pngData = Self.encodePNG(image) {
            pb.setData(pngData, forType: .png)
        }
        if let tiffData = nsImage.tiffRepresentation {
            pb.setData(tiffData, forType: .tiff)
        }
        if showHUD {
            HUDController.shared.show(
                symbol: "doc.on.clipboard",
                title: "Copied Image",
                subtitle: "\(image.width) × \(image.height) px"
            )
        }
    }

    public func saveImageToDisk(_ image: CGImage, showHUD: Bool = true) {
        let dir = state.config.resolvedSaveDirectoryURL
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd-HHmmss"
            let filename = "Rig-Capture-\(formatter.string(from: Date())).png"
            let url = dir.appendingPathComponent(filename)
            guard let data = Self.encodePNG(image) else {
                throw ScreenCaptureError.pngEncodingFailed
            }
            try data.write(to: url, options: .atomic)
            state.lastSavedFileURL = url
            if showHUD {
                HUDController.shared.show(
                    symbol: "square.and.arrow.down",
                    title: "Saved PNG",
                    subtitle: filename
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
                Task { @MainActor [weak self] in
                    await self?.runOCROnImage(rendered)
                }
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

    // MARK: - On-Demand ScreenCaptureKit Capture (Never Called at Startup/Idle)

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
        config.width = max(1, Int((localRect.width * scale).rounded()))
        config.height = max(1, Int((localRect.height * scale).rounded()))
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
        config.width = max(1, Int((scDisplay.frame.width * scale).rounded()))
        config.height = max(1, Int((scDisplay.frame.height * scale).rounded()))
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
            config.width = max(1, Int((scDisplay.frame.width * scale).rounded()))
            config.height = max(1, Int((scDisplay.frame.height * scale).rounded()))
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

    private static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: - Settings & Control Center Views

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(ScreenCaptureSettingsView(module: self, context: context))
    }

    public func makeControlCenterSection(context: ModuleContext) -> AnyView? {
        AnyView(ScreenCaptureControlCenterSection(module: self))
    }
}

private enum ScreenCaptureError: LocalizedError {
    case displayNotFound
    case pngEncodingFailed

    var errorDescription: String? {
        switch self {
        case .displayNotFound: return "No matching display found."
        case .pngEncodingFailed: return "Could not encode screenshot as PNG."
        }
    }
}

// MARK: - Scrolling Progress Pill

private struct ScrollingProgressPillView: View {
    let state: ScreenCaptureState
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Scrolling… \(state.scrollingFramesCaptured)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
            Spacer(minLength: 4)
            Button("Done", action: onStop)
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
        )
    }
}

// MARK: - Settings View

private struct ScreenCaptureSettingsView: View {
    let module: ScreenCaptureModule
    let context: ModuleContext

    var body: some View {
        let cfg = module.state.config

        VStack(alignment: .leading, spacing: 18) {
            // Quick Launch Bar
            GroupedSection("Quick Tools") {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        toolLaunchButton("Area", symbol: "crop") { module.triggerAreaCapture() }
                        toolLaunchButton("Fullscreen", symbol: "rectangle.dashed") { module.triggerFullscreenCapture() }
                        toolLaunchButton("Scroll", symbol: "arrow.up.and.down.text.horizontal") { module.triggerScrollingCapture() }
                        toolLaunchButton("OCR", symbol: "text.viewfinder") { module.triggerAreaOCR() }
                    }
                    HStack(spacing: 8) {
                        toolLaunchButton("Color Picker", symbol: "eyedropper.halffull") { module.triggerColorPicker() }
                        toolLaunchButton("Pixel Ruler", symbol: "ruler") { module.triggerPixelRuler() }
                        toolLaunchButton(
                            module.recordingEngine.state.isRecording ? "Stop Recording" : "Record \(cfg.recordingFormat.shortLabel)",
                            symbol: module.recordingEngine.state.isRecording ? "stop.circle.fill" : "record.circle",
                            tint: module.recordingEngine.state.isRecording ? .red : nil
                        ) {
                            module.triggerOrToggleRecording()
                        }
                    }
                }
                .padding(12)
            }

            // Capture Behavior
            GroupedSection("Screenshots & Quick Access") {
                SettingsRow("Save Folder", subtitle: cfg.saveDirectoryPath) {
                    Button("Choose…") {
                        chooseSaveFolder()
                    }
                    .controlSize(.small)
                }
                InsetDivider()

                SettingsRow("Copy to Clipboard Automatically", subtitle: "Copy new screenshots to pasteboard immediately") {
                    Toggle("", isOn: Binding(
                        get: { cfg.copyScreenshotToClipboard },
                        set: { val in module.updateConfig { $0.copyScreenshotToClipboard = val } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()

                SettingsRow("Floating Quick Access Overlay", subtitle: "Show draggable thumbnail with Copy, Save, Annotate, Pin, and OCR") {
                    Toggle("", isOn: Binding(
                        get: { cfg.showQuickAccessOverlay },
                        set: { val in module.updateConfig { $0.showQuickAccessOverlay = val } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()

                SettingsRow("Quick Access Auto-Dismiss") {
                    Picker("", selection: Binding(
                        get: { cfg.quickAccessAutoDismissSeconds },
                        set: { val in module.updateConfig { $0.quickAccessAutoDismissSeconds = val } }
                    )) {
                        Text("Never").tag(0)
                        Text("5 seconds").tag(5)
                        Text("8 seconds").tag(8)
                        Text("15 seconds").tag(15)
                        Text("30 seconds").tag(30)
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }
                InsetDivider()

                SettingsRow("Include Mouse Cursor", subtitle: "Show cursor in area and fullscreen screenshots") {
                    Toggle("", isOn: Binding(
                        get: { cfg.showCursorInScreenshots },
                        set: { val in module.updateConfig { $0.showCursorInScreenshots = val } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            // Recording
            GroupedSection("Area Video & GIF Recording") {
                SettingsRow("Output Format") {
                    Picker("", selection: Binding(
                        get: { cfg.recordingFormat },
                        set: { val in module.updateConfig { $0.recordingFormat = val } }
                    )) {
                        ForEach(RecordingFormat.allCases) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 145)
                }
                InsetDivider()

                if cfg.recordingFormat == .mp4 {
                    SettingsRow("Video Frame Rate") {
                        Picker("", selection: Binding(
                            get: { cfg.recordingFPS },
                            set: { val in module.updateConfig { $0.recordingFPS = val } }
                        )) {
                            Text("30 fps").tag(30)
                            Text("60 fps").tag(60)
                        }
                        .labelsHidden()
                        .frame(width: 100)
                    }
                    InsetDivider()

                    SettingsRow("Record System Audio", subtitle: "Capture desktop audio alongside MP4 screen recordings") {
                        Toggle("", isOn: Binding(
                            get: { cfg.recordSystemAudio },
                            set: { val in module.updateConfig { $0.recordSystemAudio = val } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                } else {
                    SettingsRow("GIF Frame Rate", subtitle: "Lower FPS produces smaller GIF files") {
                        Picker("", selection: Binding(
                            get: { cfg.gifFPS },
                            set: { val in module.updateConfig { $0.gifFPS = val } }
                        )) {
                            Text("10 fps").tag(10)
                            Text("12 fps").tag(12)
                            Text("15 fps").tag(15)
                        }
                        .labelsHidden()
                        .frame(width: 100)
                    }
                }
            }

            // Color Picker & Swatches
            GroupedSection("Color Picker") {
                SettingsRow("Default Copy Format", subtitle: "Press Tab during picking to cycle formats") {
                    Picker("", selection: Binding(
                        get: { cfg.colorFormat },
                        set: { val in module.updateConfig { $0.colorFormat = val } }
                    )) {
                        ForEach(CaptureColorFormat.allCases) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 155)
                }

                if !cfg.recentColors.isEmpty {
                    InsetDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Recent Swatches")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Clear") {
                                module.updateConfig { $0.recentColors = [] }
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) {
                            ForEach(cfg.recentColors, id: \.self) { hex in
                                if let parsed = PickedColor.parseHex(hex) {
                                    Button {
                                        module.copyColorHex(hex)
                                    } label: {
                                        HStack(spacing: 6) {
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(parsed.swiftUIColor)
                                                .frame(width: 16, height: 16)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                        .strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5)
                                                )
                                            Text(parsed.hexString)
                                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        }
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .help("Click to copy \(parsed.formatted(as: cfg.colorFormat))")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }

            // Shortcuts
            GroupedSection("Shortcuts") {
                ForEach(Array(module.hotkeyDescriptors.enumerated()), id: \.element.id) { idx, desc in
                    if idx > 0 {
                        InsetDivider()
                    }
                    SettingsRow(desc.actionTitle) {
                        KeycapRecorder(
                            spec: Binding(
                                get: { context.configStore.hotkey(for: desc.id) },
                                set: { context.hotkeyRegistry.updateShortcut($0, for: desc.id) }
                            ),
                            host: context.host,
                            conflictText: context.hotkeyRegistry.conflictDescription(for: desc.id)
                        )
                    }
                }
            }
        }
    }

    private func toolLaunchButton(_ title: String, symbol: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint ?? .accentColor)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = module.state.config.resolvedSaveDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            let abbreviated = (url.path as NSString).abbreviatingWithTildeInPath
            module.updateConfig { $0.saveDirectoryPath = abbreviated }
        }
    }
}

// MARK: - Control Center Section

private struct ScreenCaptureControlCenterSection: View {
    let module: ScreenCaptureModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if module.recordingEngine.state.isRecording {
                HStack(spacing: 8) {
                    Circle().fill(Color.red).frame(width: 8, height: 8)
                    Text("Recording \(module.recordingEngine.state.activeFormat.shortLabel) · \(module.recordingEngine.state.formattedElapsed)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    Spacer()
                    Button("Stop") {
                        Task { @MainActor in
                            await module.recordingEngine.stopRecording()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ccTile("Area", symbol: "crop") { module.triggerAreaCapture() }
                ccTile("Full", symbol: "rectangle.dashed") { module.triggerFullscreenCapture() }
                ccTile("Scroll", symbol: "arrow.up.and.down.text.horizontal") { module.triggerScrollingCapture() }
                ccTile("OCR", symbol: "text.viewfinder") { module.triggerAreaOCR() }
                ccTile("Color", symbol: "eyedropper.halffull") { module.triggerColorPicker() }
                ccTile("Ruler", symbol: "ruler") { module.triggerPixelRuler() }
            }

            HStack(spacing: 6) {
                Button {
                    module.triggerOrToggleRecording()
                } label: {
                    Label(
                        module.recordingEngine.state.isRecording ? "Stop Recording" : "Record \(module.state.config.recordingFormat.shortLabel)",
                        systemImage: module.recordingEngine.state.isRecording ? "stop.fill" : "record.circle"
                    )
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)

                Picker("", selection: Binding(
                    get: { module.state.config.recordingFormat },
                    set: { val in module.updateConfig { $0.recordingFormat = val } }
                )) {
                    Text("MP4").tag(RecordingFormat.mp4)
                    Text("GIF").tag(RecordingFormat.gif)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 84)
            }

            if !module.state.config.recentColors.isEmpty {
                HStack(spacing: 5) {
                    ForEach(module.state.config.recentColors.prefix(8), id: \.self) { hex in
                        if let parsed = PickedColor.parseHex(hex) {
                            Button {
                                module.copyColorHex(hex)
                            } label: {
                                Circle()
                                    .fill(parsed.swiftUIColor)
                                    .frame(width: 16, height: 16)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                            .help(parsed.hexString)
                        }
                    }
                    Spacer()
                }
                .padding(.top, 2)
            }
        }
    }

    private func ccTile(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
