import MacCadCore
import MetalKit
import OSLog
import SwiftUI
import simd

struct MetalViewport: NSViewRepresentable {
    @ObservedObject var document: SceneDocument
    var blueprintSplit: Double? = nil
    var section: ViewportSection? = nil
    var sectionGeometry: ViewportSectionGeometry? = nil
    var changeSplit: ((Double?) -> Void)? = nil
    var toggleFeatureTrail: (() -> Void)? = nil
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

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
        guard let viewport = view as? DrawableViewport else { return }
        viewport.changeSplit = changeSplit
        viewport.toggleFeatureTrail = toggleFeatureTrail
        viewport.update(increasedContrast: contrast == .increased, light: colorScheme == .light,
                        blueprintSplit: blueprintSplit, section: section, sectionGeometry: sectionGeometry)
    }
}

final class DrawableViewport: MTKView, MTKViewDelegate {
    private struct MeshSource: Equatable {
        let id: UUID
        let color: SIMD3<Float>?
    }

    var changeSplit: ((Double?) -> Void)?
    var toggleFeatureTrail: (() -> Void)?
    private weak var document: SceneDocument?
    private let renderer: ViewportRenderer
    private var meshSources: [MeshSource] = []
    private(set) var meshUploadCount = 0
    private var displayedGeneration: UUID?
    private var displayedPicks: [SceneDocument.Pick] = []
    private var displayedMeasurementSubshapes = false
    private var displayedHole: ModelCommand?
    private var displayedHoleGuide: HolePlacementGuide?
    private var displayedDatums: [ViewportDatum] = []
    private var sketches: [ViewportSketch] = []
    private var sketchPaths: [ViewportSketchPath] = []
    private var sketchProjection: ViewportSketchProjection?
    private var increasedContrast = false
    private var light = false
    private var blueprintSplit: Double?
    private var section: ViewportSection?
    private var sectionGeometry: ViewportSectionGeometry?
    var fittingSection: ViewportSection? { blueprintSplit == nil ? section : nil }
    var fittingSectionSurfaces: [ViewportSectionGeometry.Slice] {
        guard fittingSection != nil, displayedGeneration == document?.viewportGeneration else { return [] }
        return sectionGeometry?.surfaces ?? []
    }
    private var renderingFailed = false
    private var mouseDownPoint: NSPoint?
    private var didDrag = false
    private var orbitOnly = false
    private var scrollMode: ViewportScrollMode?
    private var scrollDivider: Double?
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
        document.solidViewport = self
    }

    required init(coder: NSCoder) {
        fatalError("Create the viewport with a document.")
    }

    func update(increasedContrast: Bool, light: Bool, blueprintSplit: Double? = nil,
                section: ViewportSection? = nil, sectionGeometry: ViewportSectionGeometry? = nil) {
        guard let document else { return }
        self.blueprintSplit = blueprintSplit
        self.section = section
        if self.sectionGeometry?.id != sectionGeometry?.id {
            do {
                try renderer.setSection(sectionGeometry)
                self.sectionGeometry = sectionGeometry
            } catch {
                self.sectionGeometry = nil
            }
        }
        let measureSubshapes = document.measurementMode != nil && !document.picks.isEmpty
        let lightChanged = light != self.light
        let rebuild = displayedGeneration != document.viewportGeneration || increasedContrast != self.increasedContrast
            || lightChanged || measureSubshapes != displayedMeasurementSubshapes
        if rebuild {
            let span = Self.signposts.beginInterval("Viewport buffers")
            defer { Self.signposts.endInterval("Viewport buffers", span) }
            self.increasedContrast = increasedContrast
            self.light = light
            displayedMeasurementSubshapes = measureSubshapes
            if light { clearColor = MTLClearColorMake(0.933, 0.945, 0.961, 1) }
            else { clearColor = increasedContrast ? MTLClearColorMake(0.015, 0.02, 0.03, 1) : ViewportRenderer.background }
            let parts = document.visibleGeometry
            let legacy = document.legacyViewportScene?.mesh
            let meshes = parts.isEmpty ? (legacy.map { [$0] } ?? []) : parts.map(\.scene.mesh)
            do {
                let colors = parts.map { body -> SIMD3<Float>? in
                    guard let rgba = body.rgba, rgba.count == 4 else { return nil }
                    return SIMD3(Float(rgba[0]), Float(rgba[1]), Float(rgba[2]))
                }
                let sources = meshes.enumerated().map { index, mesh in
                    MeshSource(id: mesh.id, color: colors.indices.contains(index) ? colors[index] : nil)
                }
                if sources != meshSources || lightChanged {
                    try renderer.setMeshes(meshes, colors: colors, light: light)
                    meshSources = sources
                    meshUploadCount += 1
                }
                let showingRoles = document.showsModelInputs && document.command?.accepts(.target) == true
                let selection: IndexSet
                if showingRoles {
                    selection = IndexSet(parts.indices.filter { parts[$0].version == document.command?.target })
                } else if measureSubshapes || document.confirmation != nil || document.showsUncommittedGeometry
                            || document.isChoosingSketchPlane {
                    selection = IndexSet()
                } else {
                    let focused = Set(document.focusedBodies.map(\.id))
                    selection = IndexSet(parts.indices.filter { focused.contains(parts[$0].id) })
                }
                let tool = showingRoles ? parts.firstIndex { $0.version == document.command?.tool } : nil
                renderer.bodyAppearance = .init(selectedBodies: selection, tool: tool, showingRoles: showingRoles,
                                                changedBodies: document.changedBodyIndices(in: parts),
                                                increasedContrast: increasedContrast, light: light)
                sketches = document.viewportSketches
                sketchProjection = nil
                try updateSketchPaths(for: document)
                renderingFailed = false
                setAccessibilityValue(!meshes.isEmpty ? "Solid displayed"
                    : sketches.isEmpty ? "Empty" : "Sketch displayed")
            } catch {
                try? renderer.setMesh(nil)
                try? renderer.setSketchPaths([])
                sketches = []
                sketchPaths = []
                meshSources = []
                renderingFailed = true
                setAccessibilityValue(error.localizedDescription)
            }
            displayedGeneration = document.viewportGeneration
        }
        let holeCommand = document.showsModelInputs && document.command?.hole != nil ? document.command : nil
        let picks = renderingFailed ? [] : document.viewportSubshapePicks
        if rebuild || picks != displayedPicks {
            do {
                try renderer.setSelection(picks, in: document.visibleGeometry, light: light, increasedContrast: increasedContrast)
                displayedPicks = picks
            } catch {
                try? renderer.setSelection([], in: [], light: light, increasedContrast: increasedContrast)
                displayedPicks = []
            }
        }
        if rebuild || holeCommand != displayedHole {
            let guide = renderingFailed ? nil : holeCommand?.holePlacementGuide(unit: document.unit)
            if lightChanged || guide != displayedHoleGuide {
                renderer.setHolePlacementGuide(guide, light: light)
                displayedHoleGuide = guide
            }
            displayedHole = holeCommand
        }
        let datums = renderingFailed ? [] : document.sketchSupportDatums
        if datums != displayedDatums || lightChanged {
            renderer.setDatums(datums, light: light)
            displayedDatums = datums
        }
        needsDisplay = true
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsDisplay = true }

    func requestQualificationFrame() {
        guard let window else { return }
        window.orderFrontRegardless()
        update(increasedContrast: increasedContrast, light: light)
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

    private func updateSketchPaths(for document: SceneDocument) throws {
        guard bounds.width > 0, bounds.height > 0, drawableSize.width > 0, drawableSize.height > 0 else { return }
        let projection = ViewportSketchProjection(camera: document.camera, size: bounds.size,
                                                   aspect: Float(drawableSize.width / drawableSize.height),
                                                   comparesBlueprint: blueprintSplit != nil)
        guard projection != sketchProjection else { return }
        if sketches.isEmpty && sketchPaths.isEmpty { return }
        let paths = sketches.map { $0.tessellated(in: projection) }
        try renderer.setSketchPaths(paths, profile: document.viewportHighlightedProfile,
                                    axis: document.command?.axis, invalid: document.profileIssues, light: light)
        sketchPaths = paths
        sketchProjection = projection
    }

    func draw(in view: MTKView) {
        guard let document, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let command = renderer.queue.makeCommandBuffer(),
              drawableSize.width > 0, drawableSize.height > 0 else { return }
        if !renderingFailed && orbit == nil {
            do {
                try updateSketchPaths(for: document)
            } catch {
                try? renderer.setSketchPaths([])
                sketchPaths = []
                renderingFailed = true
                setAccessibilityValue(error.localizedDescription)
            }
        }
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
        guard renderer.encode(on: command, pass: pass, camera: camera, aspect: aspect,
                              blueprintSplit: orbit == nil ? blueprintSplit : nil,
                              section: orbit == nil ? section : nil, light: light) else { return }
        command.present(drawable)
        command.commit()
    }

    override var acceptsFirstResponder: Bool { document?.showsSketchCanvas != true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard document?.showsSketchCanvas != true else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        document?.stopCameraTurn()
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didDrag = false
        orbitOnly = ViewportNavigation.spaceHeld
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
        defer { mouseDownPoint = nil; orbitOnly = false }
        guard let point = mouseDownPoint, !didDrag, !orbitOnly, !renderingFailed, let document,
              document.canPickInViewport, bounds.width > 0, bounds.height > 0,
              let generation = displayedGeneration, generation == document.viewportGeneration,
              sectionAllowsPicking(atX: point.x) else { return }
        do {
            try updateSketchPaths(for: document)
        } catch {
            needsDisplay = true
            return
        }
        let command = document.command
        let repairingFace = document.faceRepair != nil
        let choosingSketchPlane = document.isChoosingSketchPlane
        let selectionKind: SceneDocument.Pick.Kind? = if document.bodyPickRole != nil { .body }
        else if choosingSketchPlane || repairingFace || command?.hole != nil { .face }
        else if command?.kind.usesEdges == true { .edge }
        else { document.measurementMode?.pickKind }
        let target = document.faceRepair?.body?.version
            ?? (selectionKind == .edge || selectionKind == .face ? command?.target : nil)
        let choosingProfile = selectionKind == nil && command?.kind.usesProfile == true
        let selectableSketches: [ViewportSketchPath]
        if choosingProfile, let command {
            let profiles = Set(sketchPaths.map(\.reference.profile)).filter { document.profileAvailableInViewport($0, for: command) }
            selectableSketches = sketchPaths.filter { profiles.contains($0.reference.profile) }
        } else {
            selectableSketches = !document.editing && document.measurementMode == nil ? sketchPaths : []
        }
        let hit = ViewportPick.findSelection(point: SIMD2(Float(point.x), Float(isFlipped ? bounds.height - point.y : point.y)),
                                             size: bounds.size, camera: document.camera, bodies: document.visibleGeometry,
                                             sketches: selectableSketches, sketchesOnly: choosingProfile,
                                             datums: displayedDatums,
                                             kind: selectionKind, target: target, split: blueprintSplit, section: section,
                                             sectionSurfaces: sectionGeometry?.surfaces ?? [],
                                             planarFacesOnly: choosingSketchPlane || repairingFace || command?.hole != nil,
                                             persistentEdgesOnly: command?.kind.usesEdges == true,
                                             drawableSize: drawableSize)
        if choosingSketchPlane {
            if let hit { document.selectSketchSupport(hit, generation: generation) }
            return
        }
        let additive = event.modifierFlags.contains(.shift)
        switch hit {
        case .solid(let pick): document.select(pick, additive: additive, generation: generation)
        case .sketch(let reference): document.selectSketchPath(reference, additive: additive, generation: generation)
        case .datum: break
        case nil:
            if !choosingProfile { document.select(nil, additive: additive, generation: generation) }
        }
    }

    func sectionAllowsPicking(atX x: CGFloat) -> Bool {
        guard section != nil, sectionGeometry == nil else { return true }
        // The uncapped clipping preview can expose geometry the exact section will occlude.
        // Keep that pane out of picking until it has a result, including an empty section.
        guard let divider = ViewportDivider(blueprintSplit, drawableWidth: Int(drawableSize.width)) else { return false }
        return !divider.isBlueprint(atX: Double(x), width: Double(bounds.width))
    }

    override func rightMouseDragged(with event: NSEvent) {
        document?.stopCameraTurn()
        document?.camera.pan(horizontal: Float(event.deltaX), vertical: Float(event.deltaY), viewport: bounds.size)
    }

    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { rightMouseDragged(with: event) }
        else { super.otherMouseDragged(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\t", event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty,
           let document, !document.editing, !document.featureTrail.isEmpty, let toggleFeatureTrail {
            toggleFeatureTrail()
        } else {
            super.keyDown(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let precise = event.hasPreciseScrollingDeltas && (!event.phase.isEmpty || !event.momentumPhase.isEmpty)
        guard precise else {
            let amount = ViewportScrollMode.zoomAmount(for: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
            zoom(-Float(amount), at: event.locationInWindow)
            return
        }
        if event.phase.contains(.began) {
            scrollMode = nil
            scrollDivider = nil
        }
        let wantsPan = event.modifierFlags.contains(.shift)
        let wantsZoom = event.modifierFlags.contains(.option)
        let direct = event.momentumPhase.isEmpty
        if scrollMode == nil {
            let point = convert(event.locationInWindow, from: nil)
            scrollMode = ViewportScrollMode.begin(atX: point.x - bounds.minX, width: bounds.width,
                                                 pan: wantsPan, zoom: wantsZoom, canCompare: changeSplit != nil && direct)
        }
        let direction: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        var x = event.scrollingDeltaX
        var y = event.scrollingDeltaY
        guard x != 0 || y != 0 else { return }
        if case .pendingComparison(let prior) = scrollMode {
            guard direct else { return }
            let delta = CGPoint(x: prior.x + x * direction, y: prior.y + y)
            scrollMode = ViewportScrollMode.edgeIntent(delta, pan: wantsPan, zoom: wantsZoom)
            x = delta.x * direction
            y = delta.y
        }
        switch scrollMode {
        case .comparison:
            guard direct, bounds.width > 0 else { return }
            let raw = ViewportScrollMode.movedDivider(scrollDivider ?? blueprintSplit ?? 1, by: x * direction, width: bounds.width)
            scrollDivider = raw
            changeSplit?(raw >= 0.97 ? nil : min(0.9, raw))
        case .orbit:
            document?.stopCameraTurn()
            document?.camera.orbit(horizontal: Float(x) * 0.7, vertical: Float(-y) * 0.7)
        case .pan:
            document?.stopCameraTurn()
            document?.camera.pan(horizontal: Float(x), vertical: Float(-y), viewport: bounds.size)
        case .zoom:
            zoom(-Float(ViewportScrollMode.zoomAmount(for: y, precise: true)), at: event.locationInWindow)
        case .pendingComparison, nil:
            break
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(Float(event.magnification), at: event.locationInWindow)
    }

    private func zoom(_ amount: Float, at windowPoint: NSPoint) {
        let point = convert(windowPoint, from: nil)
        let x = point.x - bounds.minX, y = point.y - bounds.minY
        zoom(amount, atViewportPoint: CGPoint(x: x, y: isFlipped ? bounds.height - y : y))
    }

    func zoom(_ amount: Float, atViewportPoint anchor: CGPoint) {
        guard let document, amount != 0, bounds.width > 0, bounds.height > 0 else { return }
        document.stopCameraTurn()
        let size = bounds.size
        let projectionSize = drawableSize.width > 0 && drawableSize.height > 0 ? drawableSize : size
        let divider = ViewportDivider(blueprintSplit, drawableWidth: Int(projectionSize.width))
        let isBlueprint = divider?.isBlueprint(atX: Double(anchor.x), width: Double(size.width)) ?? false
        let projection: Camera.Projection? = isBlueprint ? .orthographic : nil
        var camera = document.camera
        var surface: SIMD3<Double>?
        if !isBlueprint, camera.perspectiveAmount > 0, !renderingFailed,
           displayedGeneration == document.viewportGeneration, sectionAllowsPicking(atX: anchor.x),
           case .solid(let hit)? = ViewportPick.findSelection(
            point: SIMD2(Float(anchor.x), Float(anchor.y)), size: size, camera: camera,
            bodies: document.visibleGeometry, kind: .body, split: blueprintSplit, section: section,
            sectionSurfaces: sectionGeometry?.surfaces ?? [], drawableSize: projectionSize, radius: 0
           ) {
            surface = hit.location
        }
        camera.zoom(amount, anchoredAt: anchor, in: size, aspect: Float(projectionSize.width / projectionSize.height),
                    projection: projection, surface: surface)
        if camera != document.camera { document.camera = camera }
    }
}

enum ViewportScrollMode: Equatable {
    case orbit, pan, zoom, comparison
    case pendingComparison(CGPoint)

    static func edgeIntent(_ delta: CGPoint, pan: Bool, zoom: Bool) -> Self {
        if pan { return .pan }
        if zoom { return .zoom }
        // A phased gesture can begin with a small diagonal sample before either axis is intentional.
        if max(abs(delta.x), abs(delta.y)) < 4 { return .pendingComparison(delta) }
        return delta.x < -1.4 * abs(delta.y) ? .comparison : .orbit
    }

    static func begin(atX x: CGFloat, width: CGFloat, pan: Bool, zoom: Bool, canCompare: Bool) -> Self {
        if pan { return .pan }
        if zoom { return .zoom }
        if canCompare, width > 0, x >= max(0, width - 36), x <= width { return .pendingComparison(.zero) }
        return .orbit
    }

    static func movedDivider(_ fraction: Double, by distance: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return fraction }
        return max(0.1, min(1, fraction + distance / width))
    }

    static func zoomAmount(for delta: CGFloat, precise: Bool) -> Double {
        let gain = precise ? 0.003 : 0.08
        return min(0.25, max(-0.25, Double(delta) * gain))
    }
}
