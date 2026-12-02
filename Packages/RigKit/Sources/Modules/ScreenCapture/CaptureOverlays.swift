import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import CoreUI

// MARK: - Color Formatting

public enum CaptureColorFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case hex
    case rgb
    case hsl
    case swiftUI

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hex: return "HEX (#RRGGBB)"
        case .rgb: return "RGB (r, g, b)"
        case .hsl: return "HSL (h, s%, l%)"
        case .swiftUI: return "SwiftUI Color"
        }
    }

    public var shortName: String {
        switch self {
        case .hex: return "HEX"
        case .rgb: return "RGB"
        case .hsl: return "HSL"
        case .swiftUI: return "SwiftUI"
        }
    }

    public var next: CaptureColorFormat {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .hex }
        return all[(idx + 1) % all.count]
    }
}

public struct PickedColor: Equatable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    public var rgbString: String {
        "rgb(\(r), \(g), \(b))"
    }

    public var hslString: String {
        let rf = Double(r) / 255.0
        let gf = Double(g) / 255.0
        let bf = Double(b) / 255.0
        let maxC = max(rf, gf, bf)
        let minC = min(rf, gf, bf)
        let delta = maxC - minC
        let l = (maxC + minC) / 2.0

        var h: Double = 0
        var s: Double = 0
        if delta > 0.0001 {
            s = delta / (1.0 - abs(2.0 * l - 1.0))
            if maxC == rf {
                h = 60.0 * (((gf - bf) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == gf {
                h = 60.0 * (((bf - rf) / delta) + 2.0)
            } else {
                h = 60.0 * (((rf - gf) / delta) + 4.0)
            }
            if h < 0 { h += 360.0 }
        }
        return "hsl(\(Int(h.rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
    }

    public var swiftUIString: String {
        String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", Double(r) / 255.0, Double(g) / 255.0, Double(b) / 255.0)
    }

    public func formatted(as format: CaptureColorFormat) -> String {
        switch format {
        case .hex: return hexString
        case .rgb: return rgbString
        case .hsl: return hslString
        case .swiftUI: return swiftUIString
        }
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1.0)
    }

    public var swiftUIColor: Color {
        Color(.sRGB, red: Double(r) / 255.0, green: Double(g) / 255.0, blue: Double(b) / 255.0, opacity: 1.0)
    }

    public static func parseHex(_ hex: String) -> PickedColor? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        if cleaned.count == 3 {
            cleaned = cleaned.map { "\($0)\($0)" }.joined()
        }
        guard cleaned.count == 6 || cleaned.count == 8,
              let val = UInt64(cleaned, radix: 16) else { return nil }
        if cleaned.count == 6 {
            return PickedColor(
                r: UInt8((val >> 16) & 0xFF),
                g: UInt8((val >> 8) & 0xFF),
                b: UInt8(val & 0xFF)
            )
        } else {
            return PickedColor(
                r: UInt8((val >> 24) & 0xFF),
                g: UInt8((val >> 16) & 0xFF),
                b: UInt8((val >> 8) & 0xFF)
            )
        }
    }
}

// MARK: - Overlay Keyable Panel

private final class OverlayKeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Interactive Area Selection Overlay

public struct AreaSelectionResult: Sendable {
    public let appKitRect: NSRect
    public let displayID: CGDirectDisplayID
}

@MainActor
public final class AreaSelectionOverlayController {
    private var panels: [NSPanel] = []
    private var keyMonitor: Any?
    private var completion: ((AreaSelectionResult?) -> Void)?

    public init() {}

    public func beginSelection(modeTitle: String, completion: @escaping (AreaSelectionResult?) -> Void) {
        cancel()
        self.completion = completion

        let cursorScreen = FloatingPanelController<AnyView>.screenUnderCursor() ?? NSScreen.main

        for screen in NSScreen.screens {
            let panel = OverlayKeyPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

            let view = AreaSelectionView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                screen: screen,
                modeTitle: modeTitle,
                onComplete: { [weak self] localRect in
                    let globalRect = NSRect(
                        x: screen.frame.minX + localRect.minX,
                        y: screen.frame.minY + localRect.minY,
                        width: localRect.width,
                        height: localRect.height
                    )
                    let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
                    self?.finish(with: AreaSelectionResult(appKitRect: globalRect, displayID: displayID))
                },
                onCancel: { [weak self] in
                    self?.finish(with: nil)
                }
            )
            panel.contentView = view
            if screen == cursorScreen {
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFrontRegardless()
            }
            panels.append(panel)
        }

        NSApp.activate(ignoringOtherApps: true)
        NSCursor.crosshair.push()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.finish(with: nil)
                return nil
            }
            return event
        }
    }

    public func cancel() {
        finish(with: nil)
    }

    private func finish(with result: AreaSelectionResult?) {
        let cb = completion
        completion = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if !panels.isEmpty {
            NSCursor.pop()
        }
        for p in panels {
            p.orderOut(nil)
        }
        panels.removeAll()
        cb?(result)
    }
}

private final class AreaSelectionView: NSView {
    private let targetScreen: NSScreen
    private let modeTitle: String
    private let onComplete: (NSRect) -> Void
    private let onCancel: () -> Void

    private var currentMouse: NSPoint?
    private var dragStart: NSPoint?
    private var dragCurrent: NSPoint?
    private var trackingAreaRef: NSTrackingArea?

    init(
        frame: NSRect,
        screen: NSScreen,
        modeTitle: String,
        onComplete: @escaping (NSRect) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.targetScreen = screen
        self.modeTitle = modeTitle
        self.onComplete = onComplete
        self.onCancel = onCancel
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseMoved(with event: NSEvent) {
        currentMouse = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragStart = pt
        dragCurrent = pt
        currentMouse = pt
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragCurrent = pt
        currentMouse = pt
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragCurrent = pt
        guard let start = dragStart else {
            onCancel()
            return
        }
        let rect = normalizedRect(from: start, to: pt)
        if rect.width >= 6 && rect.height >= 6 {
            onComplete(rect)
        } else {
            onCancel()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel()
        }
    }

    private func normalizedRect(from a: NSPoint, to b: NSPoint) -> NSRect {
        NSRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(b.x - a.x),
            height: abs(b.y - a.y)
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let dimColor = NSColor.black.withAlphaComponent(0.32)
        if let start = dragStart, let end = dragCurrent {
            let selection = normalizedRect(from: start, to: end)

            // Even-odd path punches a crisp clear hole for the selected area.
            let maskPath = NSBezierPath(rect: bounds)
            maskPath.appendRect(selection)
            maskPath.windingRule = .evenOdd
            dimColor.setFill()
            maskPath.fill()

            // Selection border
            NSColor.white.withAlphaComponent(0.95).setStroke()
            let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1.25
            border.stroke()

            // Corner ticks
            let tickLen: CGFloat = min(10, selection.width / 3, selection.height / 3)
            if tickLen >= 4 {
                NSColor.controlAccentColor.setStroke()
                let ticks = NSBezierPath()
                ticks.lineWidth = 2.2
                // Bottom-left
                ticks.move(to: NSPoint(x: selection.minX, y: selection.minY + tickLen))
                ticks.line(to: NSPoint(x: selection.minX, y: selection.minY))
                ticks.line(to: NSPoint(x: selection.minX + tickLen, y: selection.minY))
                // Bottom-right
                ticks.move(to: NSPoint(x: selection.maxX - tickLen, y: selection.minY))
                ticks.line(to: NSPoint(x: selection.maxX, y: selection.minY))
                ticks.line(to: NSPoint(x: selection.maxX, y: selection.minY + tickLen))
                // Top-left
                ticks.move(to: NSPoint(x: selection.minX, y: selection.maxY - tickLen))
                ticks.line(to: NSPoint(x: selection.minX, y: selection.maxY))
                ticks.line(to: NSPoint(x: selection.minX + tickLen, y: selection.maxY))
                // Top-right
                ticks.move(to: NSPoint(x: selection.maxX - tickLen, y: selection.maxY))
                ticks.line(to: NSPoint(x: selection.maxX, y: selection.maxY))
                ticks.line(to: NSPoint(x: selection.maxX, y: selection.maxY - tickLen))
                ticks.stroke()
            }

            let scale = targetScreen.backingScaleFactor
            let pxW = Int((selection.width * scale).rounded())
            let pxH = Int((selection.height * scale).rounded())
            let hudText = "\(modeTitle)  ·  \(Int(selection.width.rounded())) × \(Int(selection.height.rounded())) pt (\(pxW) × \(pxH) px)"
            drawHUDLabel(hudText, near: NSPoint(x: selection.minX, y: selection.maxY + 8))
        } else {
            dimColor.setFill()
            bounds.fill()

            if let pt = currentMouse {
                // Subtle crosshair guide lines
                NSColor.white.withAlphaComponent(0.32).setStroke()
                let guides = NSBezierPath()
                guides.lineWidth = 0.75
                guides.move(to: NSPoint(x: pt.x, y: 0))
                guides.line(to: NSPoint(x: pt.x, y: bounds.height))
                guides.move(to: NSPoint(x: 0, y: pt.y))
                guides.line(to: NSPoint(x: bounds.width, y: pt.y))
                guides.stroke()

                let hudText = "\(modeTitle)  ·  Drag to select · Esc to cancel"
                drawHUDLabel(hudText, near: NSPoint(x: pt.x + 14, y: pt.y - 34))
            }
        }
    }

    private func drawHUDLabel(_ text: String, near point: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let ns = text as NSString
        let size = ns.size(withAttributes: attrs)
        let padX: CGFloat = 10
        let padY: CGFloat = 5
        let boxW = size.width + padX * 2
        let boxH = size.height + padY * 2

        let x = max(10, min(point.x, bounds.width - boxW - 10))
        let y = max(10, min(point.y, bounds.height - boxH - 10))
        let rect = NSRect(x: x, y: y, width: boxW, height: boxH)

        let bg = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        NSColor.black.withAlphaComponent(0.76).setFill()
        bg.fill()
        NSColor.white.withAlphaComponent(0.22).setStroke()
        bg.lineWidth = 0.75
        bg.stroke()

        ns.draw(at: NSPoint(x: x + padX, y: y + padY), withAttributes: attrs)
    }
}

// MARK: - Color Picker Loupe Overlay

@MainActor
public final class ColorPickerOverlayController {
    private var panels: [NSPanel] = []
    private var keyMonitor: Any?
    private var completion: ((PickedColor?, CaptureColorFormat) -> Void)?
    private var activeFormat: CaptureColorFormat = .hex
    private var views: [ColorPickerLoupeView] = []

    public init() {}

    public func beginPicking(
        snapshots: [CGDirectDisplayID: CGImage],
        initialFormat: CaptureColorFormat,
        completion: @escaping (PickedColor?, CaptureColorFormat) -> Void
    ) {
        cancel()
        self.activeFormat = initialFormat
        self.completion = completion

        let cursorScreen = FloatingPanelController<AnyView>.screenUnderCursor() ?? NSScreen.main

        for screen in NSScreen.screens {
            let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            guard let cgImage = snapshots[displayID] else { continue }

            let panel = OverlayKeyPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

            let view = ColorPickerLoupeView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                snapshot: cgImage,
                format: initialFormat,
                onPick: { [weak self] color in
                    guard let self else { return }
                    self.finish(color: color)
                },
                onCancel: { [weak self] in
                    self?.finish(color: nil)
                }
            )
            panel.contentView = view
            views.append(view)
            if screen == cursorScreen {
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFrontRegardless()
            }
            panels.append(panel)
        }

        NSApp.activate(ignoringOtherApps: true)
        NSCursor.crosshair.push()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            switch event.keyCode {
            case 53: // Esc
                self.finish(color: nil)
                return nil
            case 48: // Tab cycles format
                self.setFormat(self.activeFormat.next)
                return nil
            case 18: // 1 -> HEX
                self.setFormat(.hex)
                return nil
            case 19: // 2 -> RGB
                self.setFormat(.rgb)
                return nil
            case 20: // 3 -> HSL
                self.setFormat(.hsl)
                return nil
            case 21: // 4 -> SwiftUI
                self.setFormat(.swiftUI)
                return nil
            default:
                return event
            }
        }
    }

    private func setFormat(_ format: CaptureColorFormat) {
        activeFormat = format
        for v in views {
            v.format = format
            v.needsDisplay = true
        }
    }

    public func cancel() {
        finish(color: nil)
    }

    private func finish(color: PickedColor?) {
        let cb = completion
        let fmt = activeFormat
        completion = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if !panels.isEmpty {
            NSCursor.pop()
        }
        for p in panels {
            p.orderOut(nil)
        }
        panels.removeAll()
        views.removeAll()
        cb?(color, fmt)
    }
}

private final class ColorPickerLoupeView: NSView {
    private let snapshot: CGImage
    private let pixelData: [UInt8]
    private let imgWidth: Int
    private let imgHeight: Int
    var format: CaptureColorFormat
    private let onPick: (PickedColor) -> Void
    private let onCancel: () -> Void

    private var mouseLocation: NSPoint?
    private var trackingAreaRef: NSTrackingArea?

    init(
        frame: NSRect,
        snapshot: CGImage,
        format: CaptureColorFormat,
        onPick: @escaping (PickedColor) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.snapshot = snapshot
        self.imgWidth = snapshot.width
        self.imgHeight = snapshot.height
        self.format = format
        self.onPick = onPick
        self.onCancel = onCancel
        self.pixelData = Self.extractRGBA(from: snapshot)
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseMoved(with event: NSEvent) {
        mouseLocation = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        mouseLocation = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let color = sampleColor(atViewPoint: pt)
        onPick(color)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel()
    }

    private func pixelCoords(for viewPoint: NSPoint) -> (x: Int, y: Int) {
        let nx = max(0, min(1, viewPoint.x / max(1, bounds.width)))
        let ny = max(0, min(1, 1.0 - (viewPoint.y / max(1, bounds.height))))
        let px = min(imgWidth - 1, max(0, Int((nx * CGFloat(imgWidth)).rounded(.down))))
        let py = min(imgHeight - 1, max(0, Int((ny * CGFloat(imgHeight)).rounded(.down))))
        return (px, py)
    }

    private func sampleColor(atPixelX x: Int, y: Int) -> PickedColor {
        guard x >= 0, x < imgWidth, y >= 0, y < imgHeight else {
            return PickedColor(r: 0, g: 0, b: 0)
        }
        let offset = (y * imgWidth + x) * 4
        guard offset + 2 < pixelData.count else { return PickedColor(r: 0, g: 0, b: 0) }
        return PickedColor(r: pixelData[offset], g: pixelData[offset + 1], b: pixelData[offset + 2])
    }

    private func sampleColor(atViewPoint pt: NSPoint) -> PickedColor {
        let (px, py) = pixelCoords(for: pt)
        return sampleColor(atPixelX: px, y: py)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let pt = mouseLocation else { return }

        let (centerX, centerY) = pixelCoords(for: pt)
        let picked = sampleColor(atPixelX: centerX, y: centerY)

        let gridCount = 11
        let halfGrid = gridCount / 2
        let cellSize: CGFloat = 11
        let loupeDiameter: CGFloat = CGFloat(gridCount) * cellSize

        var cx = pt.x + loupeDiameter * 0.65
        var cy = pt.y + loupeDiameter * 0.45
        if cx + loupeDiameter / 2 + 16 > bounds.width {
            cx = pt.x - loupeDiameter * 0.65
        }
        if cy + loupeDiameter / 2 + 16 > bounds.height {
            cy = pt.y - loupeDiameter * 0.65
        }
        if cy - loupeDiameter / 2 - 58 < 0 {
            cy = loupeDiameter / 2 + 64
        }

        let loupeRect = NSRect(
            x: cx - loupeDiameter / 2,
            y: cy - loupeDiameter / 2,
            width: loupeDiameter,
            height: loupeDiameter
        )

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.shadowBlurRadius = 14
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.set()

        let circlePath = NSBezierPath(ovalIn: loupeRect)
        NSColor.black.setFill()
        circlePath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        circlePath.addClip()

        for dy in -halfGrid...halfGrid {
            for dx in -halfGrid...halfGrid {
                let c = sampleColor(atPixelX: centerX + dx, y: centerY + dy)
                let cellRect = NSRect(
                    x: loupeRect.minX + CGFloat(dx + halfGrid) * cellSize,
                    y: loupeRect.maxY - CGFloat(dy + halfGrid + 1) * cellSize,
                    width: cellSize,
                    height: cellSize
                )
                c.nsColor.setFill()
                cellRect.fill()

                NSColor.white.withAlphaComponent(0.14).setStroke()
                NSBezierPath(rect: cellRect).stroke()
            }
        }

        // Highlight center pixel reticle
        let centerCell = NSRect(
            x: loupeRect.minX + CGFloat(halfGrid) * cellSize,
            y: loupeRect.maxY - CGFloat(halfGrid + 1) * cellSize,
            width: cellSize,
            height: cellSize
        )
        NSColor.white.setStroke()
        let reticleOuter = NSBezierPath(rect: centerCell.insetBy(dx: -0.5, dy: -0.5))
        reticleOuter.lineWidth = 2.0
        reticleOuter.stroke()
        NSColor.black.withAlphaComponent(0.7).setStroke()
        let reticleInner = NSBezierPath(rect: centerCell.insetBy(dx: 0.75, dy: 0.75))
        reticleInner.lineWidth = 1.0
        reticleInner.stroke()

        NSGraphicsContext.restoreGraphicsState()

        // Loupe ring border
        picked.nsColor.setStroke()
        circlePath.lineWidth = 4.0
        circlePath.stroke()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let outerRing = NSBezierPath(ovalIn: loupeRect.insetBy(dx: -2, dy: -2))
        outerRing.lineWidth = 1.25
        outerRing.stroke()

        // Info pill below loupe
        let primaryLine = picked.formatted(as: format)
        let secondaryLine = format == .hex ? "\(picked.rgbString)  ·  Tab: format" : "\(picked.hexString)  ·  Tab: format"
        let pAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let sAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.75)
        ]
        let pSize = (primaryLine as NSString).size(withAttributes: pAttrs)
        let sSize = (secondaryLine as NSString).size(withAttributes: sAttrs)

        let swatchW: CGFloat = 14
        let pillW = max(pSize.width + swatchW + 26, sSize.width + 20)
        let pillH = pSize.height + sSize.height + 14
        let pillX = max(8, min(cx - pillW / 2, bounds.width - pillW - 8))
        let pillY = max(8, loupeRect.minY - pillH - 10)
        let pillRect = NSRect(x: pillX, y: pillY, width: pillW, height: pillH)

        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 8, yRadius: 8)
        NSColor.black.withAlphaComponent(0.84).setFill()
        pillPath.fill()
        NSColor.white.withAlphaComponent(0.2).setStroke()
        pillPath.lineWidth = 0.75
        pillPath.stroke()

        let swatchRect = NSRect(x: pillX + 9, y: pillRect.maxY - 6 - swatchW, width: swatchW, height: swatchW)
        let swatchPath = NSBezierPath(roundedRect: swatchRect, xRadius: 3, yRadius: 3)
        picked.nsColor.setFill()
        swatchPath.fill()
        NSColor.white.withAlphaComponent(0.6).setStroke()
        swatchPath.stroke()

        (primaryLine as NSString).draw(at: NSPoint(x: swatchRect.maxX + 7, y: pillRect.maxY - 6 - pSize.height), withAttributes: pAttrs)
        (secondaryLine as NSString).draw(at: NSPoint(x: pillX + 10, y: pillY + 5), withAttributes: sAttrs)
    }

    private static func extractRGBA(from cgImage: CGImage) -> [UInt8] {
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        buffer.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        return buffer
    }
}

// MARK: - Pixel Ruler Overlay

@MainActor
public final class PixelRulerOverlayController {
    private var panels: [NSPanel] = []
    private var views: [PixelRulerView] = []
    private var keyMonitor: Any?
    private var onCopyDimensions: ((String) -> Void)?

    public init() {}

    public func show(onCopyDimensions: @escaping (String) -> Void) {
        dismiss()
        self.onCopyDimensions = onCopyDimensions

        let cursorScreen = FloatingPanelController<AnyView>.screenUnderCursor() ?? NSScreen.main

        for screen in NSScreen.screens {
            let panel = OverlayKeyPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

            let view = PixelRulerView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                scaleFactor: screen.backingScaleFactor,
                onDismiss: { [weak self] in
                    self?.dismiss()
                }
            )
            panel.contentView = view
            views.append(view)
            if screen == cursorScreen {
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFrontRegardless()
            }
            panels.append(panel)
        }

        NSApp.activate(ignoringOtherApps: true)
        NSCursor.crosshair.push()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Esc
                self.dismiss()
                return nil
            }
            if event.keyCode == 8 { // C -> Copy active measurement
                if let summary = self.views.compactMap(\.activeMeasurementText).first {
                    self.onCopyDimensions?(summary)
                }
                return nil
            }
            return event
        }
    }

    public func dismiss() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if !panels.isEmpty {
            NSCursor.pop()
        }
        for p in panels {
            p.orderOut(nil)
        }
        panels.removeAll()
        views.removeAll()
    }
}

private final class PixelRulerView: NSView {
    private let scaleFactor: CGFloat
    private let onDismiss: () -> Void

    private var currentMouse: NSPoint?
    private var dragStart: NSPoint?
    private var dragEnd: NSPoint?
    private var trackingAreaRef: NSTrackingArea?

    var activeMeasurementText: String? {
        guard let start = dragStart, let end = dragEnd else { return nil }
        let w = Int(abs(end.x - start.x).rounded())
        let h = Int(abs(end.y - start.y).rounded())
        return "\(w) × \(h)"
    }

    init(frame: NSRect, scaleFactor: CGFloat, onDismiss: @escaping () -> Void) {
        self.scaleFactor = scaleFactor
        self.onDismiss = onDismiss
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseMoved(with event: NSEvent) {
        currentMouse = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        currentMouse = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragStart = pt
        dragEnd = pt
        currentMouse = pt
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragEnd = pt
        currentMouse = pt
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        onDismiss()
    }

    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor.systemCyan
        if let pt = currentMouse {
            // Horizontal & vertical laser guides across screen
            accent.withAlphaComponent(0.75).setStroke()
            let guides = NSBezierPath()
            guides.lineWidth = 1.0
            guides.move(to: NSPoint(x: 0, y: pt.y))
            guides.line(to: NSPoint(x: bounds.width, y: pt.y))
            guides.move(to: NSPoint(x: pt.x, y: 0))
            guides.line(to: NSPoint(x: pt.x, y: bounds.height))
            guides.stroke()

            let leftDist = Int(pt.x.rounded())
            let rightDist = Int((bounds.width - pt.x).rounded())
            let topDist = Int((bounds.height - pt.y).rounded())
            let bottomDist = Int(pt.y.rounded())

            if dragStart == nil {
                drawBadge("X: \(leftDist) pt · Y: \(topDist) pt  (L:\(leftDist) R:\(rightDist) T:\(topDist) B:\(bottomDist))  ·  Drag to measure · Esc exit", at: NSPoint(x: pt.x + 14, y: pt.y + 14))
            }
        }

        if let start = dragStart, let end = dragEnd {
            let rect = NSRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            )

            accent.withAlphaComponent(0.14).setFill()
            rect.fill()

            accent.withAlphaComponent(0.95).setStroke()
            let box = NSBezierPath(rect: rect)
            box.lineWidth = 1.5
            box.stroke()

            // Diagonal line
            let diag = NSBezierPath()
            diag.move(to: start)
            diag.line(to: end)
            let pattern: [CGFloat] = [4, 4]
            diag.setLineDash(pattern, count: 2, phase: 0)
            diag.lineWidth = 1.0
            NSColor.white.withAlphaComponent(0.8).setStroke()
            diag.stroke()

            let wPt = Int(rect.width.rounded())
            let hPt = Int(rect.height.rounded())
            let wPx = Int((rect.width * scaleFactor).rounded())
            let hPx = Int((rect.height * scaleFactor).rounded())
            let dPt = Int(hypot(rect.width, rect.height).rounded())

            let summary = "\(wPt) × \(hPt) pt  (\(wPx) × \(hPx) px)  ·  diag \(dPt) pt  ·  C copy · Esc exit"
            drawBadge(summary, at: NSPoint(x: rect.minX, y: rect.maxY + 10))
        }
    }

    private func drawBadge(_ text: String, at origin: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let ns = text as NSString
        let size = ns.size(withAttributes: attrs)
        let padX: CGFloat = 10
        let padY: CGFloat = 5
        let w = size.width + padX * 2
        let h = size.height + padY * 2
        let x = max(10, min(origin.x, bounds.width - w - 10))
        let y = max(10, min(origin.y, bounds.height - h - 10))
        let rect = NSRect(x: x, y: y, width: w, height: h)

        let bg = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        NSColor.black.withAlphaComponent(0.82).setFill()
        bg.fill()
        NSColor.systemCyan.withAlphaComponent(0.6).setStroke()
        bg.lineWidth = 1.0
        bg.stroke()

        ns.draw(at: NSPoint(x: x + padX, y: y + padY), withAttributes: attrs)
    }
}

// MARK: - Floating Quick Access Overlay

@MainActor
public final class QuickAccessOverlayController {
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?
    private var isHovered: Bool = false
    private var autoDismissSeconds: TimeInterval = 0
    private var dragTempFileURL: URL?

    public init() {}

    public func show(
        image: CGImage,
        autoDismissSeconds: TimeInterval,
        onCopy: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onAnnotate: @escaping () -> Void,
        onPin: @escaping () -> Void,
        onOCR: @escaping () -> Void
    ) {
        dismiss()
        self.autoDismissSeconds = autoDismissSeconds
        self.isHovered = false

        // Pre-write a temporary PNG so drag-and-drop into Slack/Finder/Messages works immediately.
        let tempURL = Self.writeTempPNG(image)
        self.dragTempFileURL = tempURL

        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        let cardSize = NSSize(width: 312, height: 226)

        let screen = FloatingPanelController<AnyView>.screenUnderCursor() ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: vf.minX + 18, y: vf.minY + 18)

        let p = NSPanel(
            contentRect: NSRect(origin: origin, size: cardSize),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let view = QuickAccessCardView(
            image: nsImage,
            pixelWidth: image.width,
            pixelHeight: image.height,
            dragFileURL: tempURL,
            onCopy: { [weak self] in
                onCopy()
                self?.dismiss()
            },
            onSave: { [weak self] in
                onSave()
                self?.dismiss()
            },
            onAnnotate: { [weak self] in
                self?.dismiss()
                onAnnotate()
            },
            onPin: { [weak self] in
                self?.dismiss()
                onPin()
            },
            onOCR: {
                onOCR()
            },
            onClose: { [weak self] in
                self?.dismiss()
            },
            onHoverChanged: { [weak self] hovering in
                self?.handleHoverChanged(hovering)
            }
        )
        p.contentView = NSHostingView(rootView: view)
        p.orderFrontRegardless()
        self.panel = p

        scheduleAutoDismissIfNeeded()
    }

    public func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func handleHoverChanged(_ hovering: Bool) {
        isHovered = hovering
        if hovering {
            dismissTask?.cancel()
            dismissTask = nil
        } else {
            scheduleAutoDismissIfNeeded()
        }
    }

    private func scheduleAutoDismissIfNeeded() {
        dismissTask?.cancel()
        guard autoDismissSeconds > 0, !isHovered else { return }
        let seconds = autoDismissSeconds
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private static func writeTempPNG(_ image: CGImage) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("RigQuickAccess", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("Capture-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(4)).png")
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return url
    }
}

private struct QuickAccessCardView: View {
    let image: NSImage
    let pixelWidth: Int
    let pixelHeight: Int
    let dragFileURL: URL?
    let onCopy: () -> Void
    let onSave: () -> Void
    let onAnnotate: () -> Void
    let onPin: () -> Void
    let onOCR: () -> Void
    let onClose: () -> Void
    let onHoverChanged: (Bool) -> Void

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 152)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    )
                    .onDrag {
                        if let dragFileURL, let provider = NSItemProvider(contentsOf: dragFileURL) {
                            provider.suggestedName = dragFileURL.lastPathComponent
                            return provider
                        }
                        return NSItemProvider(object: image)
                    }
                    .help("Drag into Slack, Finder, Messages, or any app")

                HStack(spacing: 6) {
                    Text("\(pixelWidth) × \(pixelHeight)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.65), in: Capsule())

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(Color.black.opacity(0.65), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                }
                .padding(6)
            }

            HStack(spacing: 5) {
                quickActionButton("Copy", symbol: "doc.on.doc", action: onCopy)
                quickActionButton("Save", symbol: "square.and.arrow.down", action: onSave)
                quickActionButton("Edit", symbol: "pencil.tip.crop.circle", action: onAnnotate)
                quickActionButton("Pin", symbol: "pin", action: onPin)
                quickActionButton("OCR", symbol: "text.viewfinder", action: onOCR)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.75)
        )
        .onHover { hovering in
            onHoverChanged(hovering)
        }
    }

    private func quickActionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Pin-on-Top Floating Image Panel

@MainActor
public final class PinnedCaptureWindow {
    private let panel: PinnedImagePanel
    private let image: CGImage
    private let logicalSize: NSSize
    private let onClose: (PinnedCaptureWindow) -> Void

    public init(
        image: CGImage,
        onCopy: @escaping (CGImage) -> Void,
        onSave: @escaping (CGImage) -> Void,
        onAnnotate: @escaping (CGImage) -> Void,
        onClose: @escaping (PinnedCaptureWindow) -> Void
    ) {
        self.image = image
        self.onClose = onClose

        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let baseW = max(120, min(720, CGFloat(image.width) / scale))
        let aspect = CGFloat(image.height) / max(1, CGFloat(image.width))
        let baseH = max(80, baseW * aspect)
        self.logicalSize = NSSize(width: baseW, height: baseH)

        let screen = FloatingPanelController<AnyView>.screenUnderCursor() ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: vf.midX - baseW / 2, y: vf.midY - baseH / 2)

        let p = PinnedImagePanel(
            contentRect: NSRect(origin: origin, size: logicalSize),
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.contentAspectRatio = NSSize(width: max(1, image.width), height: max(1, image.height))
        p.minSize = NSSize(width: 100, height: 60)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        self.panel = p

        let contentView = PinnedImageContentView(
            image: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)),
            onDoubleClick: { onCopy(image) },
            onCopy: { onCopy(image) },
            onSave: { onSave(image) },
            onAnnotate: { onAnnotate(image) },
            onResetOpacity: { [weak p] in p?.alphaValue = 1.0 },
            onActualSize: { [weak p] in
                guard let p else { return }
                let s = p.screen?.backingScaleFactor ?? 2.0
                let targetSize = NSSize(width: CGFloat(image.width) / s, height: CGFloat(image.height) / s)
                p.setContentSize(targetSize)
            },
            onClose: { [weak self] in
                self?.close()
            }
        )
        p.contentView = contentView
        p.onEscape = { [weak self] in
            self?.close()
        }
    }

    public func show() {
        panel.orderFrontRegardless()
    }

    public func close() {
        panel.orderOut(nil)
        onClose(self)
    }
}

private final class PinnedImagePanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.004 : 0.04)
        let next = max(0.2, min(1.0, alphaValue + delta))
        alphaValue = next
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class PinnedImageContentView: NSView {
    private let nsImage: NSImage
    private let onDoubleClick: () -> Void
    private let onCopy: () -> Void
    private let onSave: () -> Void
    private let onAnnotate: () -> Void
    private let onResetOpacity: () -> Void
    private let onActualSize: () -> Void
    private let onClose: () -> Void

    init(
        image: NSImage,
        onDoubleClick: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onAnnotate: @escaping () -> Void,
        onResetOpacity: @escaping () -> Void,
        onActualSize: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.nsImage = image
        self.onDoubleClick = onDoubleClick
        self.onCopy = onCopy
        self.onSave = onSave
        self.onAnnotate = onAnnotate
        self.onResetOpacity = onResetOpacity
        self.onActualSize = onActualSize
        self.onClose = onClose
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        nsImage.draw(in: bounds)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: "Pinned Capture")
        menu.addItem(makeItem("Copy Image", action: #selector(handleCopy)))
        menu.addItem(makeItem("Save PNG…", action: #selector(handleSave)))
        menu.addItem(makeItem("Annotate…", action: #selector(handleAnnotate)))
        menu.addItem(.separator())
        menu.addItem(makeItem("Reset Opacity (100%)", action: #selector(handleResetOpacity)))
        menu.addItem(makeItem("Actual Size", action: #selector(handleActualSize)))
        menu.addItem(.separator())
        menu.addItem(makeItem("Close Pin", action: #selector(handleClose)))
        return menu
    }

    private func makeItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func handleCopy() { onCopy() }
    @objc private func handleSave() { onSave() }
    @objc private func handleAnnotate() { onAnnotate() }
    @objc private func handleResetOpacity() { onResetOpacity() }
    @objc private func handleActualSize() { onActualSize() }
    @objc private func handleClose() { onClose() }
}

// MARK: - Scrolling Capture Stitcher

public enum ScrollingStitcher {
    private struct FrameSignature {
        let width: Int
        let height: Int
        let rowHashes: [UInt64]
        let rowUniform: [Bool]
        let rowSamples: [[UInt8]] // 32 RGB triples (96 bytes) per row
    }

    public nonisolated static func areFramesNearlyIdentical(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        let sigA = signature(for: a)
        let sigB = signature(for: b)
        let margin = max(1, sigA.height / 10)
        guard sigA.height > margin * 2 else { return true }
        var totalDiff = 0
        var count = 0
        for y in margin..<(sigA.height - margin) {
            totalDiff += rowMAD(sigA.rowSamples[y], sigB.rowSamples[y])
            count += 1
        }
        guard count > 0 else { return true }
        return Double(totalDiff) / Double(count) < 2.0
    }

    /// Computes vertical overlap and stitches sequential frames into a single tall `CGImage`.
    public nonisolated static func stitch(frames: [CGImage], maxTotalHeight: Int = 16_384) -> CGImage? {
        guard let first = frames.first else { return nil }
        if frames.count == 1 { return first }

        let width = first.width
        let sigs: [FrameSignature] = frames.map { signature(for: $0) }
        // Each slice is (frameIndex, cropStartRowInFrame, rowCountToAppend)
        var slices: [(frameIndex: Int, startRow: Int, rowCount: Int)] = [
            (0, 0, first.height)
        ]
        var totalHeight = first.height

        for i in 1..<frames.count {
            let prev = sigs[i - 1]
            let curr = sigs[i]
            guard curr.width == width else { continue }

            let shift = detectVerticalShift(previous: prev, current: curr)
            guard shift > 4 else { continue }

            let appendStart = max(0, curr.height - shift)
            let appendRows = min(curr.height - appendStart, max(0, maxTotalHeight - totalHeight))
            guard appendRows > 0 else { break }

            slices.append((i, appendStart, appendRows))
            totalHeight += appendRows
            if totalHeight >= maxTotalHeight { break }
        }

        let colorSpace = first.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return first
        }

        // CoreGraphics origin is bottom-left; draw top-most slice near totalHeight.
        var topCursorY = totalHeight
        for slice in slices {
            let frame = frames[slice.frameIndex]
            let cropRect = CGRect(x: 0, y: slice.startRow, width: width, height: slice.rowCount)
            guard let cropped = frame.cropping(to: cropRect) else { continue }
            topCursorY -= slice.rowCount
            ctx.draw(cropped, in: CGRect(x: 0, y: topCursorY, width: width, height: slice.rowCount))
        }

        return ctx.makeImage() ?? first
    }

    /// Returns how many new vertical pixel rows `current` scrolled down relative to `previous`.
    private nonisolated static func detectVerticalShift(previous: FrameSignature, current: FrameSignature) -> Int {
        let h = min(previous.height, current.height)
        guard h > 24 else { return 0 }

        // Build row-hash index on `current` (skip uniform solid-color rows).
        var indexB: [UInt64: [Int]] = [:]
        indexB.reserveCapacity(h)
        let headerSkip = h / 12
        let footerSkip = h / 12
        let startY = headerSkip
        let endY = h - footerSkip

        for yB in startY..<endY where !current.rowUniform[yB] {
            indexB[current.rowHashes[yB], default: []].append(yB)
        }

        // Vote for shift `dy = yA - yB` across non-uniform rows of `previous`.
        var votes: [Int: Int] = [:]
        let maxShift = Int(Double(h) * 0.88)
        for yA in startY..<endY where !previous.rowUniform[yA] {
            guard let matches = indexB[previous.rowHashes[yA]] else { continue }
            for yB in matches {
                let dy = yA - yB
                if dy >= 4 && dy <= maxShift {
                    votes[dy, default: 0] += 1
                }
            }
        }

        // Verify top candidate shifts using exact sampled-pixel MAD.
        let topCandidates = votes.sorted { $0.value > $1.value }.prefix(8).map(\.key)
        var bestShift = 0
        var bestError = Double.greatestFiniteMagnitude

        for dy in topCandidates {
            let err = overlapError(previous: previous, current: current, shift: dy, margin: headerSkip)
            if err < bestError {
                bestError = err
                bestShift = dy
            }
        }

        if bestShift > 0 && bestError < 14.0 {
            return bestShift
        }

        // Fallback coarse search if hashing missed due to subpixel antialiasing.
        var fallbackBest = 0
        var fallbackErr = Double.greatestFiniteMagnitude
        let step = max(2, h / 120)
        var dy = 8
        while dy <= maxShift {
            let err = overlapError(previous: previous, current: current, shift: dy, margin: headerSkip)
            if err < fallbackErr {
                fallbackErr = err
                fallbackBest = dy
            }
            dy += step
        }
        // Refine around fallbackBest
        if fallbackBest > 0 && fallbackErr < 18.0 {
            let lo = max(4, fallbackBest - step)
            let hi = min(maxShift, fallbackBest + step)
            for candidate in lo...hi {
                let err = overlapError(previous: previous, current: current, shift: candidate, margin: headerSkip)
                if err < fallbackErr {
                    fallbackErr = err
                    fallbackBest = candidate
                }
            }
            if fallbackErr < 14.0 {
                return fallbackBest
            }
        }

        return 0
    }

    private nonisolated static func overlapError(previous: FrameSignature, current: FrameSignature, shift dy: Int, margin: Int) -> Double {
        let h = min(previous.height, current.height)
        let overlapStartA = max(margin, dy)
        let overlapEndA = h - margin
        guard overlapEndA > overlapStartA + 8 else { return Double.greatestFiniteMagnitude }

        let stride = max(1, (overlapEndA - overlapStartA) / 48)
        var total = 0
        var count = 0
        var yA = overlapStartA
        while yA < overlapEndA {
            let yB = yA - dy
            if yB >= 0 && yB < current.height {
                total += rowMAD(previous.rowSamples[yA], current.rowSamples[yB])
                count += 1
            }
            yA += stride
        }
        guard count >= 6 else { return Double.greatestFiniteMagnitude }
        return Double(total) / Double(count)
    }

    private nonisolated static func rowMAD(_ a: [UInt8], _ b: [UInt8]) -> Int {
        let n = min(a.count, b.count)
        guard n > 0 else { return 255 }
        var sum = 0
        for i in 0..<n {
            sum += abs(Int(a[i]) - Int(b[i]))
        }
        return sum / n
    }

    private nonisolated static func signature(for image: CGImage) -> FrameSignature {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let cs = CGColorSpaceCreateDeviceRGB()
        pixels.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }

        // Sample 32 columns in [8% .. 90%] width to avoid moving scrollbars on the right edge.
        let sampleCols = 32
        let minCol = max(0, Int(Double(width) * 0.08))
        let maxCol = max(minCol + 1, Int(Double(width) * 0.90))
        let colSpan = max(1, maxCol - minCol)

        var rowHashes = [UInt64](repeating: 0, count: height)
        var rowUniform = [Bool](repeating: true, count: height)
        var rowSamples = [[UInt8]](repeating: [], count: height)

        for y in 0..<height {
            let rowBase = y * bytesPerRow
            var hash: UInt64 = 14695981039346656037 // FNV-1a offset basis
            var samples = [UInt8]()
            samples.reserveCapacity(sampleCols * 3)

            var firstR: UInt8 = 0
            var firstG: UInt8 = 0
            var firstB: UInt8 = 0
            var isUniform = true

            for s in 0..<sampleCols {
                let x = min(width - 1, minCol + (s * colSpan) / max(1, sampleCols - 1))
                let idx = rowBase + x * 4
                let r = pixels[idx]
                let g = pixels[idx + 1]
                let b = pixels[idx + 2]
                samples.append(r)
                samples.append(g)
                samples.append(b)

                if s == 0 {
                    firstR = r; firstG = g; firstB = b
                } else if abs(Int(r) - Int(firstR)) > 6 || abs(Int(g) - Int(firstG)) > 6 || abs(Int(b) - Int(firstB)) > 6 {
                    isUniform = false
                }

                // Quantize top 4 bits per channel to tolerate subpixel jitter.
                let q = UInt64((r >> 4)) | (UInt64(g >> 4) << 4) | (UInt64(b >> 4) << 8)
                hash ^= q
                hash &*= 1099511628211
            }

            rowHashes[y] = hash
            rowUniform[y] = isUniform
            rowSamples[y] = samples
        }

        return FrameSignature(
            width: width,
            height: height,
            rowHashes: rowHashes,
            rowUniform: rowUniform,
            rowSamples: rowSamples
        )
    }
}
