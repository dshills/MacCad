import MacCadCore
import MetalKit
import SwiftUI
import simd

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
    private var displayedGeneration: UUID?
    private var renderingFailed = false
    private var mouseDownPoint: NSPoint?
    private var didDrag = false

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
        setAccessibilityElement(true)
        setAccessibilityLabel("Solid viewport")
    }

    required init(coder: NSCoder) {
        fatalError("Create the viewport with a document.")
    }

    func update() {
        if let document, displayedGeneration != document.viewportGeneration {
            let parts = document.visibleGeometry
            let legacy = document.displayPart.bodies.isEmpty ? document.entry?.scene.mesh : nil
            let meshes = parts.isEmpty ? (legacy.map { [$0] } ?? []) : parts.map(\.scene.mesh)
            do {
                let colors = parts.map { body -> SIMD3<Float>? in
                    guard let rgba = body.rgba, rgba.count == 4 else { return nil }
                    return SIMD3(Float(rgba[0]), Float(rgba[1]), Float(rgba[2]))
                }
                let selection = parts.firstIndex { $0.id == document.selectedBody }
                try renderer.setMeshes(meshes, colors: colors, selected: selection, preview: document.preview != nil)
                var outlines: [SIMD3<Float>] = []
                let displayed = document.displayPart
                for feature in displayed.package.manifest.features where displayed.sketchVisible(feature.id) {
                    guard let sketch = displayed.sketches[feature.id] else { continue }
                    for entity in sketch.solution.sketch.entities where !entity.construction {
                        let points = entity.curve.points
                        for (first, last) in zip(points, points.dropFirst()) {
                            outlines.append(SIMD3<Float>(sketch.frame.world(first)))
                            outlines.append(SIMD3<Float>(sketch.frame.world(last)))
                        }
                    }
                }
                try renderer.setSketchLines(outlines)
                renderingFailed = false
                setAccessibilityValue(!meshes.isEmpty ? "Solid displayed" : outlines.isEmpty ? "Empty" : "Sketch displayed")
            } catch {
                try? renderer.setMesh(nil)
                try? renderer.setSketchLines([])
                renderingFailed = true
                setAccessibilityValue(error.localizedDescription)
            }
            displayedGeneration = document.viewportGeneration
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

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        didDrag = true
        if event.modifierFlags.contains(.shift) {
            rightMouseDragged(with: event)
        } else {
            document?.camera.orbit(horizontal: Float(event.deltaX), vertical: Float(event.deltaY))
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil }
        guard let point = mouseDownPoint, !didDrag, let document,
              bounds.width > 0, bounds.height > 0 else { return }
        let generation = document.viewportGeneration
        let hit = ViewportPick.find(point: SIMD2(Float(point.x), Float(isFlipped ? bounds.height - point.y : point.y)),
                                    size: bounds.size, camera: document.camera, bodies: document.visibleGeometry,
                                    kind: document.command?.kind == .fillet ? .edge : nil,
                                    target: document.command?.kind == .fillet ? document.command?.target : nil)
        document.select(hit, additive: event.modifierFlags.contains(.shift), generation: generation)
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
