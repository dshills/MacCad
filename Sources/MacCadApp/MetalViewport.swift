import MacCadCore
import MetalKit
import SwiftUI

struct MetalViewport: NSViewRepresentable {
    @ObservedObject var document: SceneDocument

    func makeNSView(context: Context) -> NSView {
        do {
            return try DrawableViewport(document: document)
        } catch {
            let label = NSTextField(wrappingLabelWithString: error.localizedDescription)
            label.alignment = .center
            return label
        }
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? DrawableViewport)?.update()
    }
}

private final class DrawableViewport: MTKView, MTKViewDelegate {
    private weak var document: SceneDocument?
    private let renderer: ViewportRenderer
    private var displayedEntry: UUID?
    private var renderingFailed = false

    init(document: SceneDocument) throws {
        let renderer = try ViewportRenderer()
        self.renderer = renderer
        self.document = document
        super.init(frame: .zero, device: renderer.device)
        delegate = self
        colorPixelFormat = .bgra8Unorm
        depthStencilPixelFormat = .depth32Float
        clearColor = ViewportRenderer.background
        enableSetNeedsDisplay = true
        isPaused = true
        setAccessibilityLabel("Solid viewport")
    }

    required init(coder: NSCoder) {
        fatalError("Create the viewport with a document.")
    }

    func update() {
        let entry = document?.entry
        if displayedEntry != entry?.id {
            do {
                try renderer.setMesh(entry?.scene.mesh)
                renderingFailed = false
                setAccessibilityValue(entry == nil ? "Empty" : "Solid displayed")
            } catch {
                try? renderer.setMesh(nil)
                renderingFailed = true
                setAccessibilityValue(error.localizedDescription)
            }
            displayedEntry = entry?.id
        }
        needsDisplay = true
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsDisplay = true }

    func draw(in view: MTKView) {
        guard let document, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let command = renderer.queue.makeCommandBuffer(),
              drawableSize.width > 0, drawableSize.height > 0 else { return }
        if renderingFailed { pass.colorAttachments[0].clearColor = MTLClearColorMake(0.19, 0.08, 0.09, 1) }
        let aspect = Float(drawableSize.width / drawableSize.height)
        guard renderer.encode(on: command, pass: pass, camera: document.camera, aspect: aspect) else { return }
        command.present(drawable)
        command.commit()
    }

    override func mouseDragged(with event: NSEvent) {
        if event.modifierFlags.contains(.shift) {
            rightMouseDragged(with: event)
        } else {
            document?.camera.orbit(horizontal: Float(event.deltaX), vertical: Float(event.deltaY))
        }
    }

    override func rightMouseDragged(with event: NSEvent) {
        document?.camera.pan(horizontal: Float(event.deltaX), vertical: Float(event.deltaY), viewport: bounds.size)
    }

    override func scrollWheel(with event: NSEvent) {
        document?.camera.zoom(Float(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.012 : 0.08))
    }

    override func magnify(with event: NSEvent) {
        document?.camera.zoom(Float(event.magnification))
    }
}
