import MacCadCore
import MetalKit
import OSLog
import SwiftUI
import simd

struct MetalViewport: NSViewRepresentable {
    @ObservedObject var document: SceneDocument
    @Environment(\.colorSchemeContrast) private var contrast

    func makeNSView(context: Context) -> NSView {
        do {
            let viewport = try DrawableViewport(document: document)
            if document.qualificationPresentations != nil { document.qualificationViewport = viewport }
            return viewport
        } catch {
            let label = NSTextField(wrappingLabelWithString: error.localizedDescription)
            label.alignment = .center
            return label
        }
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? DrawableViewport)?.update(increasedContrast: contrast == .increased)
    }
}

final class DrawableViewport: MTKView, MTKViewDelegate {
    private weak var document: SceneDocument?
    private let renderer: ViewportRenderer
    private var displayedGeneration: UUID?
    private var increasedContrast = false
    private var renderingFailed = false
    private var mouseDownPoint: NSPoint?
    private var didDrag = false
    private var orbit: (camera: Camera, started: TimeInterval?, presentations: ViewportPresentations)?
    private static let signposts = OSSignposter(subsystem: "org.maccad.app", category: "performance")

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

    func update(increasedContrast: Bool) {
        if let document, displayedGeneration != document.viewportGeneration || increasedContrast != self.increasedContrast {
            let span = Self.signposts.beginInterval("Viewport buffers")
            defer { Self.signposts.endInterval("Viewport buffers", span) }
            self.increasedContrast = increasedContrast
            clearColor = increasedContrast ? MTLClearColorMake(0.015, 0.02, 0.03, 1) : ViewportRenderer.background
            let parts = document.visibleGeometry
            let legacy = document.displayPart.bodies.isEmpty ? document.entry?.scene.mesh : nil
            let meshes = parts.isEmpty ? (legacy.map { [$0] } ?? []) : parts.map(\.scene.mesh)
            do {
                let colors = parts.map { body -> SIMD3<Float>? in
                    guard let rgba = body.rgba, rgba.count == 4 else { return nil }
                    return SIMD3(Float(rgba[0]), Float(rgba[1]), Float(rgba[2]))
                }
                let selection = parts.firstIndex { $0.id == document.selectedBody }
                try renderer.setMeshes(meshes, colors: colors, selected: selection, preview: document.preview != nil, increasedContrast: increasedContrast)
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

    func requestQualificationFrame() {
        guard let window else { return }
        window.orderFrontRegardless()
        update(increasedContrast: increasedContrast)
        draw()
    }

    func startOrbit(_ fixture: OrbitFixture, presentations: ViewportPresentations) throws {
        try renderer.setOrbitFixture(fixture)
        var camera = Camera()
        camera.fit(minimum: SIMD3(-10, -10, -10), maximum: SIMD3(185, 185, 10))
        camera.angles = SIMD2(0, .pi / 6)
        orbit = (camera, nil, presentations)
        preferredFramesPerSecond = 60
        enableSetNeedsDisplay = false
        isPaused = false
    }

    func draw(in view: MTKView) {
        guard let document, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let command = renderer.queue.makeCommandBuffer(),
              drawableSize.width > 0, drawableSize.height > 0 else { return }
        if renderingFailed { pass.colorAttachments[0].clearColor = MTLClearColorMake(0.19, 0.08, 0.09, 1) }
        let aspect = Float(drawableSize.width / drawableSize.height)
        var camera = document.camera
        if var playback = orbit {
            let now = CACurrentMediaTime()
            let started = playback.started ?? now
            playback.started = started
            playback.camera.angles.x = Float(min(10, now - started)) * .pi / 5
            camera = playback.camera
            orbit = playback
            let presentations = playback.presentations
            drawable.addPresentedHandler { presentations.recordOrbit(presented: $0.presentedTime) }
        } else if !renderingFailed, let tracker = document.qualificationPresentations, let generation = displayedGeneration {
            drawable.addPresentedHandler { tracker.record(generation: generation, presented: $0.presentedTime) }
        }
        guard renderer.encode(on: command, pass: pass, camera: camera, aspect: aspect) else { return }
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
                                    kind: document.command?.kind.usesEdges == true ? .edge : nil,
                                    target: document.command?.kind.usesEdges == true ? document.command?.target : nil)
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
