import AppKit
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Observation
import SwiftUI
import UniformTypeIdentifiers
import CoreUI

public enum AnnotationTool: String, CaseIterable, Identifiable, Sendable {
    case arrow
    case rectangle
    case ellipse
    case freehand
    case highlight
    case text
    case stepCounter
    case redact

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .arrow: return "Arrow"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .freehand: return "Freehand"
        case .highlight: return "Highlight"
        case .text: return "Text"
        case .stepCounter: return "Step"
        case .redact: return "Redact"
        }
    }

    public var symbolName: String {
        switch self {
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .freehand: return "scribble"
        case .highlight: return "highlighter"
        case .text: return "textformat"
        case .stepCounter: return "1.circle.fill"
        case .redact: return "eye.slash.fill"
        }
    }
}

public enum RedactionStyle: String, CaseIterable, Identifiable, Sendable {
    case pixelate
    case blur

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .pixelate: return "Pixelate"
        case .blur: return "Blur"
        }
    }
}

public struct AnnotationRGBA: Equatable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public var swiftUIColor: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public static let red = AnnotationRGBA(r: 0.96, g: 0.24, b: 0.24)
    public static let orange = AnnotationRGBA(r: 0.98, g: 0.55, b: 0.12)
    public static let yellow = AnnotationRGBA(r: 0.98, g: 0.82, b: 0.10)
    public static let green = AnnotationRGBA(r: 0.18, g: 0.78, b: 0.38)
    public static let blue = AnnotationRGBA(r: 0.14, g: 0.52, b: 0.98)
    public static let purple = AnnotationRGBA(r: 0.65, g: 0.34, b: 0.96)
    public static let white = AnnotationRGBA(r: 1.0, g: 1.0, b: 1.0)
    public static let black = AnnotationRGBA(r: 0.10, g: 0.10, b: 0.12)

    public static let presets: [AnnotationRGBA] = [
        .red, .orange, .yellow, .green, .blue, .purple, .white, .black
    ]

    public static func from(_ color: Color) -> AnnotationRGBA {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .systemRed
        return AnnotationRGBA(
            r: Double(ns.redComponent),
            g: Double(ns.greenComponent),
            b: Double(ns.blueComponent),
            a: Double(ns.alphaComponent)
        )
    }
}

/// All coordinates are normalized in [0, 1] relative to the image bounds with top-left origin.
public struct AnnotationItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var tool: AnnotationTool
    public var start: CGPoint
    public var end: CGPoint
    public var points: [CGPoint]
    public var color: AnnotationRGBA
    public var strokeWidth: CGFloat
    public var text: String
    public var stepNumber: Int
    public var redactionStyle: RedactionStyle

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        start: CGPoint,
        end: CGPoint,
        points: [CGPoint] = [],
        color: AnnotationRGBA,
        strokeWidth: CGFloat,
        text: String = "",
        stepNumber: Int = 1,
        redactionStyle: RedactionStyle = .pixelate
    ) {
        self.id = id
        self.tool = tool
        self.start = start
        self.end = end
        self.points = points
        self.color = color
        self.strokeWidth = strokeWidth
        self.text = text
        self.stepNumber = stepNumber
        self.redactionStyle = redactionStyle
    }

    public var normalizedRect: CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }
}

@MainActor
@Observable
public final class AnnotationDocument {
    public let baseImage: CGImage
    public var items: [AnnotationItem] = []
    public var draftItem: AnnotationItem?

    public var selectedTool: AnnotationTool = .arrow
    public var selectedColor: AnnotationRGBA = .red
    public var strokeWidth: CGFloat = 4
    public var redactionStyle: RedactionStyle = .pixelate
    public var nextStepNumber: Int = 1

    public var pendingTextOrigin: CGPoint?
    public var pendingTextValue: String = ""

    public private(set) var redactedPreviewImage: NSImage

    private var undoStack: [[AnnotationItem]] = []
    private var redoStack: [[AnnotationItem]] = []

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public init(baseImage: CGImage) {
        self.baseImage = baseImage
        self.redactedPreviewImage = NSImage(
            cgImage: baseImage,
            size: NSSize(width: baseImage.width, height: baseImage.height)
        )
    }

    public func commit(_ item: AnnotationItem) {
        undoStack.append(items)
        redoStack.removeAll()
        items.append(item)
        if item.tool == .stepCounter {
            nextStepNumber = max(nextStepNumber + 1, item.stepNumber + 1)
        }
        if item.tool == .redact {
            rebuildRedactedPreview()
        }
    }

    public func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(items)
        items = prev
        recomputeNextStepNumber()
        rebuildRedactedPreview()
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(items)
        items = next
        recomputeNextStepNumber()
        rebuildRedactedPreview()
    }

    public func clearAll() {
        guard !items.isEmpty else { return }
        undoStack.append(items)
        redoStack.removeAll()
        items.removeAll()
        nextStepNumber = 1
        rebuildRedactedPreview()
    }

    public func resetStepCounter() {
        nextStepNumber = 1
    }

    public func commitPendingText() {
        guard let origin = pendingTextOrigin else { return }
        let trimmed = pendingTextValue.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingTextOrigin = nil
        pendingTextValue = ""
        guard !trimmed.isEmpty else { return }
        let item = AnnotationItem(
            tool: .text,
            start: origin,
            end: origin,
            color: selectedColor,
            strokeWidth: strokeWidth,
            text: trimmed
        )
        commit(item)
    }

    public func renderFlattenedImage() -> CGImage {
        AnnotationRenderer.render(baseImage: baseImage, items: items)
    }

    public func rebuildRedactedPreview() {
        let redactions = items.filter { $0.tool == .redact }
        let composed = AnnotationRenderer.applyRedactions(to: baseImage, redactions: redactions)
        redactedPreviewImage = NSImage(
            cgImage: composed,
            size: NSSize(width: composed.width, height: composed.height)
        )
    }

    private func recomputeNextStepNumber() {
        let maxExisting = items.filter { $0.tool == .stepCounter }.map(\.stepNumber).max() ?? 0
        nextStepNumber = maxExisting + 1
    }
}

public enum AnnotationRenderer {
    public static func applyRedactions(to baseImage: CGImage, redactions: [AnnotationItem]) -> CGImage {
        guard !redactions.isEmpty else { return baseImage }
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        var current = CIImage(cgImage: baseImage)
        let extent = current.extent

        for item in redactions where item.tool == .redact {
            let norm = item.normalizedRect
            guard norm.width > 0.002, norm.height > 0.002 else { continue }
            // Convert top-left normalized rect to CoreImage bottom-left pixel rect
            let rect = CGRect(
                x: norm.minX * extent.width,
                y: (1.0 - norm.maxY) * extent.height,
                width: norm.width * extent.width,
                height: norm.height * extent.height
            ).intersection(extent)
            guard rect.width >= 2, rect.height >= 2 else { continue }

            let filtered: CIImage?
            switch item.redactionStyle {
            case .pixelate:
                let filter = CIFilter.pixellate()
                filter.inputImage = current.clampedToExtent()
                filter.scale = Float(max(12, min(42, min(extent.width, extent.height) * 0.022)))
                filter.center = CGPoint(x: rect.midX, y: rect.midY)
                filtered = filter.outputImage?.cropped(to: rect)
            case .blur:
                let filter = CIFilter.gaussianBlur()
                filter.inputImage = current.clampedToExtent()
                filter.radius = Float(max(10, min(32, min(extent.width, extent.height) * 0.018)))
                filtered = filter.outputImage?.cropped(to: rect)
            }

            if let patched = filtered {
                current = patched.composited(over: current)
            }
        }

        return ciContext.createCGImage(current, from: extent) ?? baseImage
    }

    public static func render(baseImage: CGImage, items: [AnnotationItem]) -> CGImage {
        let redactions = items.filter { $0.tool == .redact }
        let redactedBase = applyRedactions(to: baseImage, redactions: redactions)

        let width = redactedBase.width
        let height = redactedBase.height
        let colorSpace = redactedBase.colorSpace ?? CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return redactedBase
        }

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(redactedBase, in: fullRect)

        // Flip into top-left coordinate space so vector math matches SwiftUI Canvas 1:1.
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        let canvasSize = CGSize(width: width, height: height)
        let resolutionScale = max(1.0, CGFloat(max(width, height)) / 900.0)

        for item in items where item.tool != .redact {
            draw(item: item, in: ctx, size: canvasSize, scale: resolutionScale)
        }

        ctx.restoreGState()
        return ctx.makeImage() ?? redactedBase
    }

    private static func draw(item: AnnotationItem, in ctx: CGContext, size: CGSize, scale: CGFloat) {
        let p1 = CGPoint(x: item.start.x * size.width, y: item.start.y * size.height)
        let p2 = CGPoint(x: item.end.x * size.width, y: item.end.y * size.height)
        let lineWidth = max(1.5, item.strokeWidth * scale)

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch item.tool {
        case .arrow:
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setFillColor(item.color.cgColor)
            ctx.setLineWidth(lineWidth)

            let dx = p2.x - p1.x
            let dy = p2.y - p1.y
            let length = hypot(dx, dy)
            guard length > 2 else { break }

            let headLength = min(length * 0.45, max(16 * scale, lineWidth * 4.2))
            let headAngle: CGFloat = .pi / 6.5
            let angle = atan2(dy, dx)
            let shaftEnd = CGPoint(
                x: p2.x - cos(angle) * (headLength * 0.65),
                y: p2.y - sin(angle) * (headLength * 0.65)
            )

            ctx.move(to: p1)
            ctx.addLine(to: shaftEnd)
            ctx.strokePath()

            let leftWing = CGPoint(
                x: p2.x - headLength * cos(angle - headAngle),
                y: p2.y - headLength * sin(angle - headAngle)
            )
            let rightWing = CGPoint(
                x: p2.x - headLength * cos(angle + headAngle),
                y: p2.y - headLength * sin(angle + headAngle)
            )
            ctx.move(to: p2)
            ctx.addLine(to: leftWing)
            ctx.addLine(to: rightWing)
            ctx.closePath()
            ctx.fillPath()

        case .rectangle:
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(lineWidth)
            let path = CGPath(roundedRect: rect, cornerWidth: 4 * scale, cornerHeight: 4 * scale, transform: nil)
            ctx.addPath(path)
            ctx.strokePath()

        case .ellipse:
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: rect)

        case .freehand, .highlight:
            guard item.points.count >= 2 else { break }
            let isHighlight = item.tool == .highlight
            if isHighlight {
                let c = item.color
                ctx.setStrokeColor(CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 0.36))
                ctx.setLineWidth(max(14 * scale, lineWidth * 3.8))
            } else {
                ctx.setStrokeColor(item.color.cgColor)
                ctx.setLineWidth(lineWidth)
            }
            let first = CGPoint(x: item.points[0].x * size.width, y: item.points[0].y * size.height)
            ctx.move(to: first)
            for pt in item.points.dropFirst() {
                ctx.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
            }
            ctx.strokePath()

        case .stepCounter:
            let radius = max(14 * scale, lineWidth * 3.5)
            let circleRect = CGRect(x: p1.x - radius, y: p1.y - radius, width: radius * 2, height: radius * 2)
            ctx.setShadow(offset: CGSize(width: 0, height: 2 * scale), blur: 5 * scale, color: CGColor(gray: 0, alpha: 0.35))
            ctx.setFillColor(item.color.cgColor)
            ctx.fillEllipse(in: circleRect)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
            ctx.setLineWidth(max(2 * scale, 2))
            ctx.strokeEllipse(in: circleRect)

            let label = "\(item.stepNumber)" as NSString
            let font = NSFont.systemFont(ofSize: radius * 1.15, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.white
            ]
            let textSize = label.size(withAttributes: attrs)
            let textOrigin = CGPoint(x: p1.x - textSize.width / 2, y: p1.y - textSize.height / 2)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            label.draw(at: textOrigin, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .text:
            let label = item.text as NSString
            let fontSize = max(15 * scale, lineWidth * 4.2)
            let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor(cgColor: item.color.cgColor) ?? .systemRed
            ]
            let textSize = label.size(withAttributes: attrs)
            let padX = 8 * scale
            let padY = 4 * scale
            let bgRect = CGRect(
                x: p1.x - padX,
                y: p1.y - padY,
                width: textSize.width + padX * 2,
                height: textSize.height + padY * 2
            )
            let bgPath = CGPath(roundedRect: bgRect, cornerWidth: 6 * scale, cornerHeight: 6 * scale, transform: nil)
            ctx.setFillColor(CGColor(gray: 0.08, alpha: 0.72))
            ctx.addPath(bgPath)
            ctx.fillPath()

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            label.draw(at: p1, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .redact:
            break
        }

        ctx.restoreGState()
    }
}

@MainActor
public final class CaptureAnnotationWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let document: AnnotationDocument
    private let onCopy: (CGImage) -> Void
    private let onSave: (CGImage) -> Void
    private let onPin: (CGImage) -> Void
    private let onOCR: (CGImage) -> Void
    private let onClose: (CaptureAnnotationWindowController) -> Void

    public init(
        image: CGImage,
        onCopy: @escaping (CGImage) -> Void,
        onSave: @escaping (CGImage) -> Void,
        onPin: @escaping (CGImage) -> Void,
        onOCR: @escaping (CGImage) -> Void,
        onClose: @escaping (CaptureAnnotationWindowController) -> Void
    ) {
        self.document = AnnotationDocument(baseImage: image)
        self.onCopy = onCopy
        self.onSave = onSave
        self.onPin = onPin
        self.onOCR = onOCR
        self.onClose = onClose
        super.init()
    }

    public func show() {
        let imgW = CGFloat(document.baseImage.width)
        let imgH = CGFloat(document.baseImage.height)
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let logicalW = imgW / scale
        let logicalH = imgH / scale
        let winW = max(760, min(1160, logicalW + 80))
        let winH = max(540, min(820, logicalH + 140))

        let view = CaptureAnnotationView(
            document: document,
            onCopy: { [weak self] in
                guard let self else { return }
                self.onCopy(self.document.renderFlattenedImage())
            },
            onSave: { [weak self] in
                guard let self else { return }
                self.onSave(self.document.renderFlattenedImage())
            },
            onPin: { [weak self] in
                guard let self else { return }
                self.onPin(self.document.renderFlattenedImage())
            },
            onOCR: { [weak self] in
                guard let self else { return }
                self.onOCR(self.document.renderFlattenedImage())
            }
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: winW, height: winH),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Annotate Capture — \(document.baseImage.width) × \(document.baseImage.height)"
        win.minSize = NSSize(width: 700, height: 480)
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentView = NSHostingView(rootView: view)
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }

    public func close() {
        window?.close()
        window = nil
    }

    public func windowWillClose(_ notification: Notification) {
        window = nil
        onClose(self)
    }
}

private struct CaptureAnnotationView: View {
    @Bindable var document: AnnotationDocument
    let onCopy: () -> Void
    let onSave: () -> Void
    let onPin: () -> Void
    let onOCR: () -> Void

    @State private var customColor: Color = .red
    @FocusState private var textFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            canvasArea
            Divider()
            footerBar
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            // Tool picker
            HStack(spacing: 3) {
                ForEach(AnnotationTool.allCases) { tool in
                    Button {
                        document.commitPendingText()
                        document.selectedTool = tool
                    } label: {
                        Image(systemName: tool.symbolName)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 26)
                            .background(
                                document.selectedTool == tool
                                    ? Color.accentColor.opacity(0.20)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .foregroundStyle(document.selectedTool == tool ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .help(tool.title)
                }
            }
            .padding(3)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Divider().frame(height: 20)

            // Context-specific options
            if document.selectedTool == .redact {
                Picker("", selection: $document.redactionStyle) {
                    ForEach(RedactionStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 140)
            } else {
                // Color swatches
                HStack(spacing: 4) {
                    ForEach(Array(AnnotationRGBA.presets.enumerated()), id: \.offset) { _, swatch in
                        Button {
                            document.selectedColor = swatch
                            customColor = swatch.swiftUIColor
                        } label: {
                            Circle()
                                .fill(swatch.swiftUIColor)
                                .frame(width: 16, height: 16)
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            document.selectedColor == swatch ? Color.accentColor : Color.primary.opacity(0.25),
                                            lineWidth: document.selectedColor == swatch ? 2 : 0.75
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    ColorPicker("", selection: $customColor, supportsOpacity: false)
                        .labelsHidden()
                        .frame(width: 22)
                        .onChange(of: customColor) { _, newValue in
                            document.selectedColor = AnnotationRGBA.from(newValue)
                        }
                }

                Divider().frame(height: 20)

                // Stroke widths
                HStack(spacing: 4) {
                    ForEach([CGFloat(2), CGFloat(4), CGFloat(7)], id: \.self) { width in
                        Button {
                            document.strokeWidth = width
                        } label: {
                            Circle()
                                .fill(document.strokeWidth == width ? Color.accentColor : Color.primary.opacity(0.65))
                                .frame(width: width + 4, height: width + 4)
                                .frame(width: 22, height: 22)
                                .background(
                                    document.strokeWidth == width
                                        ? Color.accentColor.opacity(0.15)
                                        : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Stroke \(Int(width))pt")
                    }
                }

                if document.selectedTool == .stepCounter {
                    Button("Next: \(document.nextStepNumber)") {
                        document.resetStepCounter()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Click to reset step counter to 1")
                }
            }

            Spacer(minLength: 8)

            // Undo / Redo / Clear
            HStack(spacing: 4) {
                Button(action: document.undo) {
                    Image(systemName: "arrow.uturn.backward")
                }
                .disabled(!document.canUndo)
                .keyboardShortcut("z", modifiers: .command)
                .help("Undo (⌘Z)")

                Button(action: document.redo) {
                    Image(systemName: "arrow.uturn.forward")
                }
                .disabled(!document.canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .help("Redo (⇧⌘Z)")

                Button(action: document.clearAll) {
                    Image(systemName: "trash")
                }
                .disabled(document.items.isEmpty)
                .help("Clear All Annotations")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var canvasArea: some View {
        GeometryReader { outer in
            let fitted = fittedImageSize(in: outer.size)
            ZStack {
                Color(nsColor: .underPageBackgroundColor)

                ZStack(alignment: .topLeading) {
                    Image(nsImage: document.redactedPreviewImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fitted.width, height: fitted.height)

                    Canvas { context, size in
                        let scale = max(0.75, size.width / 700.0)
                        for item in document.items where item.tool != .redact {
                            drawCanvasItem(item, in: &context, size: size, scale: scale)
                        }
                        if let draft = document.draftItem {
                            if draft.tool == .redact {
                                let nr = draft.normalizedRect
                                let r = CGRect(
                                    x: nr.minX * size.width,
                                    y: nr.minY * size.height,
                                    width: nr.width * size.width,
                                    height: nr.height * size.height
                                )
                                context.fill(Path(r), with: .color(Color.black.opacity(0.35)))
                                context.stroke(
                                    Path(r),
                                    with: .color(Color.white.opacity(0.9)),
                                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                                )
                            } else {
                                drawCanvasItem(draft, in: &context, size: size, scale: scale)
                            }
                        }
                    }
                    .frame(width: fitted.width, height: fitted.height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                handleDragChanged(value, in: fitted)
                            }
                            .onEnded { value in
                                handleDragEnded(value, in: fitted)
                            }
                    )

                    // Inline text editor overlay
                    if let origin = document.pendingTextOrigin {
                        HStack(spacing: 4) {
                            TextField("Label…", text: $document.pendingTextValue)
                                .textFieldStyle(.plain)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(document.selectedColor.swiftUIColor)
                                .frame(minWidth: 120, maxWidth: 260)
                                .focused($textFieldFocused)
                                .onSubmit {
                                    document.commitPendingText()
                                }
                            Button("Add") {
                                document.commitPendingText()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .position(
                            x: max(90, min(fitted.width - 90, origin.x * fitted.width)),
                            y: max(20, min(fitted.height - 20, origin.y * fitted.height))
                        )
                        .onAppear {
                            textFieldFocused = true
                        }
                    }
                }
                .frame(width: fitted.width, height: fitted.height)
                .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            Text("\(document.baseImage.width) × \(document.baseImage.height) px · \(document.items.count) annotation\(document.items.count == 1 ? "" : "s")")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            Button(action: onOCR) {
                Label("OCR", systemImage: "text.viewfinder")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            Button(action: onPin) {
                Label("Pin", systemImage: "pin")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .keyboardShortcut("p", modifiers: .command)

            Button(action: onSave) {
                Label("Save PNG", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .keyboardShortcut("s", modifiers: .command)

            Button(action: onCopy) {
                Label("Copy", systemImage: "doc.on.doc")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .keyboardShortcut("c", modifiers: .command)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func fittedImageSize(in container: CGSize) -> CGSize {
        let padding: CGFloat = 32
        let availW = max(120, container.width - padding)
        let availH = max(120, container.height - padding)
        let imgW = max(1, CGFloat(document.baseImage.width))
        let imgH = max(1, CGFloat(document.baseImage.height))
        let ratio = min(availW / imgW, availH / imgH)
        return CGSize(width: imgW * ratio, height: imgH * ratio)
    }

    private func normalize(_ pt: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: max(0, min(1, pt.x / max(1, size.width))),
            y: max(0, min(1, pt.y / max(1, size.height)))
        )
    }

    private func handleDragChanged(_ value: DragGesture.Value, in size: CGSize) {
        let start = normalize(value.startLocation, in: size)
        let current = normalize(value.location, in: size)

        switch document.selectedTool {
        case .stepCounter, .text:
            return
        case .freehand, .highlight:
            if var draft = document.draftItem {
                draft.end = current
                draft.points.append(current)
                document.draftItem = draft
            } else {
                document.draftItem = AnnotationItem(
                    tool: document.selectedTool,
                    start: start,
                    end: current,
                    points: [start, current],
                    color: document.selectedColor,
                    strokeWidth: document.strokeWidth
                )
            }
        case .arrow, .rectangle, .ellipse, .redact:
            document.draftItem = AnnotationItem(
                tool: document.selectedTool,
                start: start,
                end: current,
                color: document.selectedColor,
                strokeWidth: document.strokeWidth,
                redactionStyle: document.redactionStyle
            )
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value, in size: CGSize) {
        let loc = normalize(value.location, in: size)
        switch document.selectedTool {
        case .stepCounter:
            let item = AnnotationItem(
                tool: .stepCounter,
                start: loc,
                end: loc,
                color: document.selectedColor,
                strokeWidth: document.strokeWidth,
                stepNumber: document.nextStepNumber
            )
            document.commit(item)

        case .text:
            document.commitPendingText()
            document.pendingTextOrigin = loc
            document.pendingTextValue = ""

        case .freehand, .highlight:
            if let draft = document.draftItem, draft.points.count >= 2 {
                document.commit(draft)
            }
            document.draftItem = nil

        case .arrow, .rectangle, .ellipse, .redact:
            if let draft = document.draftItem {
                let dx = abs(draft.end.x - draft.start.x) * size.width
                let dy = abs(draft.end.y - draft.start.y) * size.height
                if hypot(dx, dy) >= 4 {
                    document.commit(draft)
                }
            }
            document.draftItem = nil
        }
    }

    private func drawCanvasItem(_ item: AnnotationItem, in context: inout GraphicsContext, size: CGSize, scale: CGFloat) {
        let p1 = CGPoint(x: item.start.x * size.width, y: item.start.y * size.height)
        let p2 = CGPoint(x: item.end.x * size.width, y: item.end.y * size.height)
        let lw = max(1.5, item.strokeWidth * scale)
        let color = item.color.swiftUIColor

        switch item.tool {
        case .arrow:
            let dx = p2.x - p1.x
            let dy = p2.y - p1.y
            let length = hypot(dx, dy)
            guard length > 2 else { return }
            let headLength = min(length * 0.45, max(16 * scale, lw * 4.2))
            let headAngle: CGFloat = .pi / 6.5
            let angle = atan2(dy, dx)
            let shaftEnd = CGPoint(
                x: p2.x - cos(angle) * (headLength * 0.65),
                y: p2.y - sin(angle) * (headLength * 0.65)
            )
            var shaft = Path()
            shaft.move(to: p1)
            shaft.addLine(to: shaftEnd)
            context.stroke(shaft, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round))

            var head = Path()
            head.move(to: p2)
            head.addLine(to: CGPoint(x: p2.x - headLength * cos(angle - headAngle), y: p2.y - headLength * sin(angle - headAngle)))
            head.addLine(to: CGPoint(x: p2.x - headLength * cos(angle + headAngle), y: p2.y - headLength * sin(angle + headAngle)))
            head.closeSubpath()
            context.fill(head, with: .color(color))

        case .rectangle:
            let rect = CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
            context.stroke(Path(roundedRect: rect, cornerRadius: 4 * scale), with: .color(color), lineWidth: lw)

        case .ellipse:
            let rect = CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
            context.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: lw)

        case .freehand, .highlight:
            guard item.points.count >= 2 else { return }
            var path = Path()
            path.move(to: CGPoint(x: item.points[0].x * size.width, y: item.points[0].y * size.height))
            for pt in item.points.dropFirst() {
                path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
            }
            if item.tool == .highlight {
                context.stroke(path, with: .color(color.opacity(0.36)), style: StrokeStyle(lineWidth: max(14 * scale, lw * 3.8), lineCap: .round, lineJoin: .round))
            } else {
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
            }

        case .stepCounter:
            let radius = max(14 * scale, lw * 3.5)
            let rect = CGRect(x: p1.x - radius, y: p1.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(color))
            context.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.95)), lineWidth: max(2 * scale, 2))
            let text = Text("\(item.stepNumber)")
                .font(.system(size: radius * 1.15, weight: .bold))
                .foregroundStyle(.white)
            context.draw(text, at: p1, anchor: .center)

        case .text:
            let fontSize = max(14 * scale, lw * 4.0)
            let resolved = context.resolve(
                Text(item.text)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(color)
            )
            let textSize = resolved.measure(in: size)
            let padX = 7 * scale
            let padY = 4 * scale
            let bgRect = CGRect(x: p1.x - padX, y: p1.y - padY, width: textSize.width + padX * 2, height: textSize.height + padY * 2)
            context.fill(Path(roundedRect: bgRect, cornerRadius: 6 * scale), with: .color(Color.black.opacity(0.72)))
            context.draw(resolved, at: p1, anchor: .topLeading)

        case .redact:
            break
        }
    }
}
