import AppKit
import CoreGraphics
import Metal
import QuartzCore

/// A transparent window that presents extended-range content so macOS raises the display's
/// EDR headroom ("extra brightness").
@MainActor
final class EDROverlayWindow {
    private let window: NSWindow
    private let metalLayer: CAMetalLayer
    private let commandQueue: MTLCommandQueue?
    private var renderedBoost: Double?

    init?(screen: NSScreen) {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.commandQueue = device.makeCommandQueue()

        let w = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        w.level = .statusBar
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.sharingType = .none
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isReleasedWhenClosed = false

        let hostView = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        hostView.wantsLayer = true

        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        layer.wantsExtendedDynamicRangeContent = true
        layer.isOpaque = false
        layer.backgroundColor = NSColor.clear.cgColor
        layer.framebufferOnly = true
        layer.drawableSize = CGSize(width: 4, height: 4)
        // nextDrawable() gives up after a second instead of waiting for good.
        layer.allowsNextDrawableTimeout = true
        layer.frame = hostView.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]

        hostView.layer = layer
        w.contentView = hostView

        self.window = w
        self.metalLayer = layer
    }

    func update(screen: NSScreen, boost: Double) {
        if window.frame != screen.frame {
            window.setFrame(screen.frame, display: false)
            metalLayer.frame = NSRect(origin: .zero, size: screen.frame.size)
        }
        // The 4×4 content scales with the layer, so only a new boost needs a new frame.
        // nextDrawable() can block the main thread when no drawable is free (D8).
        if EDRRenderPolicy.needsRender(rendered: renderedBoost, requested: boost) {
            if renderHeadroom(boost: boost) {
                renderedBoost = EDRRenderPolicy.clamp(boost)
            }
        }
        window.orderFrontRegardless()
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }

    private func renderHeadroom(boost: Double) -> Bool {
        guard let queue = commandQueue,
              let drawable = metalLayer.nextDrawable(),
              let cmdBuffer = queue.makeCommandBuffer() else {
            return false
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let clamped = EDRRenderPolicy.clamp(boost)
        let alpha = 0.002
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: clamped * alpha,
            green: clamped * alpha,
            blue: clamped * alpha,
            alpha: alpha
        )
        if let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: pass) {
            encoder.endEncoding()
        }
        cmdBuffer.present(drawable)
        cmdBuffer.commit()
        return true
    }
}

enum EDRRenderPolicy {
    static func clamp(_ boost: Double) -> Double {
        boost.isNaN ? 1.0 : max(1.0, min(2.0, boost))
    }

    /// Renders only when the shown boost would change.
    static func needsRender(rendered: Double?, requested: Double) -> Bool {
        guard let rendered else { return true }
        return abs(rendered - clamp(requested)) > 0.0001
    }
}
