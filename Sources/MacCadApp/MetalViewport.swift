import AppKit
import Carbon.HIToolbox
import MacCadCore
import MacCadSketch
import MetalKit
import OSLog
import SwiftUI
import simd

enum ViewportDetailLevel: Int, CaseIterable, Comparable, Sendable {
    case medium, fine, extraFine, closeUp

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    init?(pixelsPerMillimeter: Double) {
        guard pixelsPerMillimeter.isFinite else { return nil }
        switch pixelsPerMillimeter {
        case ..<12: return nil
        case ..<40: self = .medium
        case ..<160: self = .fine
        case ..<640: self = .extraFine
        default: self = .closeUp
        }
    }

    var tolerances: (linear: Double, angular: Double) {
        switch self {
        case .medium: (0.025, 0.14); case .fine: (0.00625, 0.075); case .extraFine: (0.0015625, 0.04)
        // Keep chord error below a pixel at high magnification. The cache
        // falls back to the previous level if the body hits its triangle cap.
        case .closeUp: (0.000390625, 0.02)
        }
    }
}

struct ViewportDetailCache: Sendable {
    struct Request: Equatable, Sendable { let sources: [UUID]; let active: Bool; let level: ViewportDetailLevel? }

    private struct Entry: Sendable {
        var attemptedBudgets: [ViewportDetailLevel: Int] = [:]
        var result: (level: ViewportDetailLevel, mesh: DisplayMesh)?
    }

    private static let maximumBodies = 8, maximumSourceTriangles = 40_000
    private static let maximumTrianglesPerBody = 160_000, maximumTriangles = 320_000
    private var entries: [UUID: Entry] = [:]

    static func request(for bodies: [EvaluatedBody], enabled: Bool, canRefine: Bool,
                        pixelsPerMillimeter: Double) -> Request {
        let active = enabled && !bodies.isEmpty && bodies.count <= maximumBodies
        return Request(sources: active ? bodies.map(\.scene.mesh.id) : [], active: active,
                       level: active && canRefine ? ViewportDetailLevel(pixelsPerMillimeter: pixelsPerMillimeter) : nil)
    }

    var meshes: [UUID: DisplayMesh] { entries.compactMapValues { $0.result?.mesh } }
    mutating func retain(sources: [UUID]) { let active = Set(sources); entries = entries.filter { active.contains($0.key) } }

    func refining(_ bodies: [EvaluatedBody], to level: ViewportDetailLevel, using service: GeometryService) async throws -> Self? {
        var refined = self, changed = false
        var remainingTriangles = Self.maximumTriangles - meshes.values.reduce(0) { $0 + $1.indices.count / 3 }
        for body in bodies {
            try Task.checkCancellation()
            let source = body.scene.mesh
            guard source.indices.count / 3 <= Self.maximumSourceTriangles,
                  source.faceKeys.contains(where: { !source.planarFaceKeys.contains($0) })
                    || source.edges.contains(where: { $0.role != .seam && !$0.isStraight }) else { continue }
            var entry = refined.entries[source.id] ?? Entry()
            let replacementBudget = remainingTriangles + (entry.result?.mesh.indices.count ?? 0) / 3
            let limit = min(Self.maximumTrianglesPerBody, replacementBudget)
            guard limit > source.indices.count / 3 else { continue }
            let candidates = ViewportDetailLevel.allCases.reversed().filter { candidate in
                candidate <= level && (entry.result.map { candidate > $0.level } ?? true) && limit > entry.attemptedBudgets[candidate, default: 0]
            }
            guard !candidates.isEmpty else { continue }
            for candidate in candidates {
                entry.attemptedBudgets[candidate] = limit
                let tolerance = candidate.tolerances
                do {
                    if let mesh = try await service.refinedDisplayMesh(for: body.scene.solid, linear: tolerance.linear,
                                                                       angular: tolerance.angular, maximumTriangleCount: limit) {
                        remainingTriangles = replacementBudget - mesh.indices.count / 3
                        entry.result = (candidate, mesh); break
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { continue }
            }
            try Task.checkCancellation()
            refined.entries[source.id] = entry; changed = true
        }
        return changed ? refined : nil
    }
}

extension EvaluatedBody {
    func usingDisplayMesh(in refinements: [UUID: DisplayMesh]) -> Self {
        refinements[scene.mesh.id].map { Self(version: version, scene: scene.replacingDisplayMesh(with: $0), rgba: rgba) } ?? self
    }
}

/// An optional camera-motion mesh is never installed in the model or pick index.
/// Spend the budget first on buffers that account for the most drawn triangles.
struct NavigationMesh: Sendable {
    let sourceOrigin: SIMD3<Double>, mesh: DisplayMesh

    static func prepare(_ bodies: [EvaluatedBody], using geometry: GeometryService) async throws -> [UUID: Self] {
        let candidates = Dictionary(grouping: bodies, by: \.scene.mesh.bufferID).values.compactMap { group -> (body: EvaluatedBody, cost: Int)? in
            guard let body = group.first else { return nil }
            let source = body.scene.mesh, cost = group.count * source.faceKeys.count
            guard cost >= 1_000, source.faceKeys.count <= 100_000,
                  !source.cylindricalFaceKeys.isEmpty || !source.toroidalFaceKeys.isEmpty ||
                  !source.sphericalFaceKeys.isEmpty || !source.conicalFaceKeys.isEmpty ||
                  !source.freeformFaceKeys.isEmpty else { return nil }
            return (body, cost)
        }.sorted { $0.cost == $1.cost ? $0.body.id < $1.body.id : $0.cost > $1.cost }
        var result: [UUID: Self] = [:], remaining = 64_000
        for (body, _) in candidates.prefix(16) {
            try Task.checkCancellation()
            let original = body.scene.mesh
            // Skip expensive buffers that would save less than 20%.
            let budget = min(remaining, original.faceKeys.count * 4 / 5)
            guard budget > 0 else { break }
            do {
                if let mesh = try await geometry.refinedDisplayMesh(for: body.scene.solid, linear: 0.25,
                                                                      angular: 0.5, maximumTriangleCount: budget),
                   Set(mesh.faceKeys) == Set(original.faceKeys) {
                    result[original.bufferID] = Self(sourceOrigin: original.origin, mesh: mesh)
                    remaining -= mesh.faceKeys.count
                }
            } catch is CancellationError { throw CancellationError() }
            catch { continue } // A small feature may require the original tolerance.
        }
        try Task.checkCancellation()
        return result
    }
}

struct ComponentViewportHandle: Equatable {
    let axis: BodyPlacementHandles.Axis, rotating: Bool
}

struct MetalViewport: NSViewRepresentable {
    @ObservedObject var document: SceneDocument
    @ObservedObject var viewportCamera: ViewportCamera
    var blueprintSplit: Double? = nil, section: ViewportSection? = nil, sectionGeometry: ViewportSectionGeometry? = nil
    var focusedSectionBody: BodyVersion? = nil, refinements: [UUID: DisplayMesh] = [:]
    var changeSplit: ((Double?) -> Void)? = nil, toggleFeatureTrail: (() -> Void)? = nil
    var dropLibraryPart: ((UUID, SIMD3<Double>) -> Bool)? = nil
    var selectComponentHandle: ((ComponentViewportHandle?) -> Void)? = nil
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(WorkspaceTheme.defaultsKey) private var theme: WorkspaceTheme = .system

    func makeNSView(context: Context) -> NSView {
        do { return try DrawableViewport(document: document) } catch {
            let label = NSTextField(wrappingLabelWithString: error.localizedDescription)
            label.alignment = .center; return label
        }
    }

    func updateNSView(_ view: NSView, context: Context) {
        _ = viewportCamera.value
        guard let viewport = view as? DrawableViewport else { return }
        viewport.changeSplit = changeSplit; viewport.toggleFeatureTrail = toggleFeatureTrail
        viewport.dropLibraryPart = dropLibraryPart; viewport.selectComponentHandle = selectComponentHandle
        let systemLight = theme == .system ? colorScheme == .light : WorkspaceTheme.systemIsLight
        let systemContrast = theme == .system ? contrast == .increased : NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        viewport.update(increasedContrast: systemContrast, light: systemLight, theme: theme,
                        blueprintSplit: blueprintSplit, section: section, sectionGeometry: sectionGeometry,
                        focusedSectionBody: focusedSectionBody, refinements: refinements)
    }
}

final class DrawableViewport: MTKView, MTKViewDelegate {
    private struct MeshSource: Equatable { let id: UUID; let color: SIMD3<Float>? }
    private struct PendingPlacement {
        let command: ModelCommand, bodyID: CADID, meshID: UUID
        let offset: SIMD3<Double>, rotation: ViewportRenderer.BodyRotation?
    }
    private enum PlacementDrag {
        case translation(BodyPlacementHandles.Drag), rotation(BodyRotationHandles.Drag)
        case componentTranslation(BodyPlacementHandles.Drag), componentRotation(BodyRotationHandles.Drag)
        case extrusion(UUID, ExtrusionDepthHandles.Drag)

        var movesComponent: Bool {
            switch self { case .componentTranslation, .componentRotation: true; default: false }
        }
    }
    private struct AuxiliaryGesture { let button: Int, start: NSPoint; var location: NSPoint, dragged = false }
    private struct CanvasPartMenuCommand { let action: SceneDocument.CanvasPartAction, target: SceneDocument.CanvasPartTarget }

    var changeSplit: ((Double?) -> Void)?, toggleFeatureTrail: (() -> Void)?
    var dropLibraryPart: ((UUID, SIMD3<Double>) -> Bool)?
    var selectComponentHandle: ((ComponentViewportHandle?) -> Void)?
    var presentCanvasPartMenu: ((NSMenu, NSPoint) -> Void)?
    private weak var document: SceneDocument?
    private let renderer: ViewportRenderer
    private var meshSources: [MeshSource] = [], displayedBodies: [EvaluatedBody] = []
    private var firstClickFace: SceneDocument.Pick?, faceDrag: DirectFaceDrag?, faceDraftID: UUID?, facePreviewTask: Task<Void, Never>?
    private var displayedRefinements: [UUID: UUID] = [:], displayedExplodedView = false
    private var displayedBodyOffsets: [CADID: SIMD3<Double>] = [:], displayedBodyTranslations: [SIMD3<Double>] = []
    private var displayedMotion = CompoundMotion.Frame()
    private var displayedCut: Double?
    private var displayedStock: UUID?
    private var hiddenMachineBodies = Set<CADID>()
    private var machineDrag: (id: CADID, x: CGFloat, wheel: Bool, moved: Bool)?
    private var inkPhase: Double?, displayedInk: StudioDecal?
    private var lastDrawnPose: (generation: UUID?, camera: Camera, offsets: [CADID: SIMD3<Double>],
                                motions: CompoundMotion.Frame, ink: StudioDecal?)?
    private(set) var meshUploadCount = 0
    var highlightedBodyIndices: IndexSet { renderer.bodyAppearance.selectedBodies }
    var displayedFinishes: [Int: BodyAppearancePreset] { renderer.bodyAppearance.presets }
    private var committedFinishes: [Int: BodyAppearancePreset] = [:], previewedBody: CADID?
    private var displayedHoleSelectionGuide = false, displayedGeneration: UUID?, displayedInterference: UUID?
    private var displayedPicks: [SceneDocument.Pick] = [], displayedInspectedEdge: SceneDocument.Pick?
    private var displayedMeasurementSubshapes = false, increasedContrast = false, light = false, renderingFailed = false
    private var outputLight = false, displayedTheme = WorkspaceTheme.system
    private var displayedHole: ModelCommand?, displayedHoleGuide: HolePlacementGuide?
    private var displayedDatums: [ViewportDatum] = [], displayedPathPlane: ViewportPlaneGuide?
    private var displayedReferenceRepairOverlay: ViewportReferenceRepairOverlay?
    private var sketches: [ViewportSketch] = [], spatialRoutes: [SceneDocument.SpatialRoute] = []
    private(set) var sketchPaths: [ViewportSketchPath] = []
    private(set) var sketchPathUploadCount = 0
    private var sketchPatternLayout: SketchPatternLayout?, extrusionGuides: [ViewportSketch] = []
    private var sketchProjection: ViewportSketchProjection?, sketchCurvesCulled = false
    private var blueprintSplit: Double?, section: ViewportSection?, sectionGeometry: ViewportSectionGeometry?
    var fittingSection: ViewportSection? { blueprintSplit == nil ? section : nil }
    var fittingSectionSurfaces: [ViewportSectionGeometry.Slice] {
        guard fittingSection != nil, displayedGeneration == document?.viewportGeneration else { return [] }
        return sectionGeometry?.surfaces ?? []
    }
    private var mouseDownPoint: NSPoint?, previousDragLocation: NSPoint?, placementDrag: PlacementDrag?
    private var jointDrag: JointPointerDrag?, crankDragPoint: CGPoint?, wheelDrag: SuspensionWheelDrag?
    private var keyboardComponentHandle: (draft: UUID, handle: ComponentViewportHandle)?
    private var keyboardDepth: (command: CADID, field: ModelInputError.Field)?
    private var pendingPlacement: PendingPlacement?, auxiliaryDrag: AuxiliaryGesture?
    private var didDrag = false, orbitOnly = false, scrollMode: ViewportScrollMode?, scrollDivider: Double?
    private var orbit: (camera: Camera, started: TimeInterval?, presentations: ViewportPresentations)?
    private var navigationPreparation: Task<Void, Never>?, navigationCamera: Camera?, navigationSettle: Task<Void, Never>?
    private var pickPreparation: Task<Void, Never>?
    private(set) var usingNavigationMeshes = false
    var navigationTriangleCount: Int { renderer.navigationTriangleCount }
    private var refinementEpoch: UInt64 = 0
    private(set) var completedSamples = 0
    private(set) var refinementPaused = false
    private func interruptRefinement() {
        refinementEpoch &+= 1
        completedSamples = 0
        refinementPaused = false
    }

    private var studioOcclusionCamera: Camera?, pendingStudioOcclusion: Task<Void, Never>?
    private var deferredRig: StudioSettings?
    private var deferredSize = CGSize.zero
    private var tracingFrame = false, redrawAfterTrace = false
    private static let signposts = OSSignposter(subsystem: "org.maccad.app", category: "performance")

    private var drawableAspect: Float? {
        drawableSize.width > 0 && drawableSize.height > 0 ? Float(drawableSize.width / drawableSize.height) : nil
    }
    private func cursor(for event: NSEvent) -> CGPoint { viewportPoint(convert(event.locationInWindow, from: nil)) }
    private func pickPoint(_ cursor: CGPoint) -> SIMD2<Float> { SIMD2(Float(cursor.x), Float(bounds.height - cursor.y)) }
    private static func hasNoModifiers(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty
    }
    private static func arrowDirection(_ event: NSEvent) -> Int {
        switch Int(event.keyCode) { case kVK_UpArrow, kVK_RightArrow: 1; case kVK_DownArrow, kVK_LeftArrow: -1; default: 0 }
    }
    private func clearMouseTracking() { mouseDownPoint = nil; previousDragLocation = nil }

    private func projectionContext(atX x: CGFloat, camera: Camera)
        -> (divider: ViewportDivider?, isBlueprint: Bool, matrix: simd_float4x4, cut: ViewportSection?)? {
        guard let aspect = drawableAspect else { return nil }
        let divider = ViewportDivider(blueprintSplit, drawableWidth: Int(drawableSize.width))
        let isBlueprint = divider?.isBlueprint(atX: Double(x), width: Double(bounds.width)) == true
        let matrix = camera.matrix(aspect: aspect, projection: isBlueprint ? .orthographic : nil, relativeTo: camera.center)
        return (divider, isBlueprint, matrix, divider == nil || isBlueprint ? section : nil)
    }

    private func findSolidPick(at cursor: CGPoint, kind: SceneDocument.Pick.Kind, split: Double?, section: ViewportSection?,
                               surfaces: [ViewportSectionGeometry.Slice], persistentEdgesOnly: Bool = false,
                               featureEdgesOnly: Bool = false, radius: Double = 8,
                               motions: [CADID: MotorDrive.Motion] = [:]) -> SceneDocument.Pick? {
        guard let document,
              case .solid(let pick)? = ViewportPick.findSelection(
                point: pickPoint(cursor), size: bounds.size, camera: document.camera, bodies: displayedBodies,
                kind: kind, split: split, section: section, sectionSurfaces: surfaces,
                persistentEdgesOnly: persistentEdgesOnly, drawableSize: drawableSize, radius: radius,
                featureEdgesOnly: featureEdgesOnly, motions: motions) else { return nil }
        return pick
    }

    init(document: SceneDocument) throws {
        let renderer = try ViewportRenderer()
        self.renderer = renderer; self.document = document
        super.init(frame: .zero, device: renderer.device)
        delegate = self
        colorPixelFormat = .bgra8Unorm; depthStencilPixelFormat = .depth32Float
        depthStencilAttachmentTextureUsage = [.renderTarget, .shaderRead]
        clearColor = ViewportRenderer.background
        enableSetNeedsDisplay = true; isPaused = true
        setAccessibilityElement(true); setAccessibilityLabel("Solid viewport")
        registerForDraggedTypes([PartLibraryWindow.entryDragType, SolidOperationDrop.pasteboardType])
        document.solidViewport = self
    }

    deinit { navigationPreparation?.cancel(); pickPreparation?.cancel(); navigationSettle?.cancel(); pendingStudioOcclusion?.cancel() }
    required init(coder: NSCoder) { fatalError("Create the viewport with a document.") }

    /// Capture the same camera and transforms together, even if a playback tick
    /// has advanced the document since the last frame was drawn.
    func collaborationSnapshot() throws -> (ViewportPNG.Snapshot, [EvaluatedBody]) {
        (try pngSnapshot(freezePose: true), displayedBodies)
    }

    func pngSnapshot(selected body: EvaluatedBody? = nil, freezePose: Bool = false) throws -> ViewportPNG.Snapshot {
        guard let document, !renderingFailed, orbit == nil, displayedGeneration == document.viewportGeneration,
              !document.isDirectBodyPlacementActive, !document.isComponentPlacementHandleActive,
              document.componentPlacementVisual == nil, pendingPlacement == nil,
              drawableSize.width > 0, drawableSize.height > 0 else {
            throw SketchError.invalid("Wait for the current viewport to finish updating before exporting.")
        }
        let scale = max(1, Int(convertToBacking(NSSize(width: 1, height: 1)).width.rounded()))
        var studio = document.viewportLighting(light: outputLight, increasedContrast: increasedContrast)
        let faceFinishes = document.viewportFaceFinishes
        let presets = document.viewportAppearancePresets
        // Offscreen hosts can have an old initial drawable but no presentation
        // loop. In that case the latest uploaded pose is the frame to export.
        let frozen = freezePose && window?.isVisible == true && lastDrawnPose?.generation == displayedGeneration
            ? lastDrawnPose : nil
        let motions = frozen?.motions ?? (freezePose ? displayedMotion : document.viewportFrame)
        let offsets = frozen?.offsets ?? displayedBodyOffsets
        if studio?.decal == nil, document.effectiveStudioSettings != nil {
            if let frozen { studio?.decal = frozen.ink }
            else if freezePose { studio?.decal = displayedInk }
            else if let angle = document.compoundState?.angle, let bank = document.part.package.manifest.compoundMotion?.writingBank {
                studio?.decal = .writingInk(bank, through: angle, on: displayedBodies)
            }
        }
        func imageBody(_ body: EvaluatedBody, offset: SIMD3<Double>) -> ViewportPNG.Body {
            let rgb = body.rgba.flatMap { values in
                values.count >= 3 ? SIMD3(Float(values[0]), Float(values[1]), Float(values[2])) : nil
            }
            return .init(mesh: body.scene.mesh, color: rgb, preset: presets[body.id] ?? .default, offset: offset, motion: motions[body.id], id: body.id, coatings: faceFinishes[body.id] ?? [:])
        }
        var camera = frozen?.camera ?? document.camera
        if let body {
            let bounds = body.scene.properties
            camera.fit(minimum: bounds.minimum, maximum: bounds.maximum)
            return .init(bodies: [imageBody(body, offset: .zero)], camera: camera, viewportSize: drawableSize,
                         light: outputLight, increasedContrast: increasedContrast, showsTangentEdges: document.viewportShowsTangentEdges,
                         backingScale: scale, preservesViewportFraming: false, studio: studio)
        }
        let split = document.isShowingExplodedView || studio != nil ? nil : document.blueprintSplit
        let activeSection = document.isShowingExplodedView || document.showsStudioExplosion || displayedBodies.isEmpty ? nil : document.viewportSection
        guard split == blueprintSplit, activeSection == section,
              activeSection == nil || sectionGeometry != nil || !displayedBodies.contains(where: {
                  activeSection?.intersects($0.scene.properties) == true
              }) else {
            throw SketchError.invalid("Wait for the Blueprint or section preview before exporting.")
        }
        var bodies = displayedBodies.map {
            imageBody($0, offset: (offsets[$0.id] ?? .zero) + (motions[$0.id]?.translation ?? .zero))
        }
        if bodies.isEmpty, let mesh = document.legacyViewportScene?.mesh { bodies = [.init(mesh: mesh)] }
        guard !bodies.isEmpty else { throw SketchError.invalid("Show at least one solid before exporting the viewport.") }
        return .init(bodies: bodies, camera: camera, viewportSize: drawableSize, blueprintSplit: split,
                     section: activeSection, sectionGeometry: sectionGeometry,
                     centroidMarker: document.marksSectionCentroid ? sectionGeometry?.centroid(focusing: document.sectionFocus) : nil,
                     principalMarker: document.marksSectionAxes ? sectionGeometry?.principalMarker(focusing: document.sectionFocus) : nil,
                     light: outputLight, increasedContrast: increasedContrast,
                     showsTangentEdges: document.viewportShowsTangentEdges, backingScale: scale,
                     preservesViewportFraming: studio?.framesForHD != true, studio: studio, flexibleScene: FlexibleScene(document.part, robot: document.robotPlayback),
                     contextMeshes: document.assemblyContextMeshes)
    }

    func placementHandles(camera: Camera, size: CGSize) -> BodyPlacementHandles? {
        guard let document else { return nil }
        let center: SIMD3<Double>
        if let guide = document.componentPlacementHandleGuide {
            guard showsDirectPlacement else { return nil }
            center = guide.pivot
        } else if let guide = document.directBodyPlacementGuide {
            center = guide.origin + document.directBodyPlacementDelta
        } else { return nil }
        return BodyPlacementHandles(camera: camera, center: center, size: size, aspect: drawableAspect)
    }

    func rotationHandles(camera: Camera, size: CGSize) -> BodyRotationHandles? {
        guard let document else { return nil }
        let pivot: SIMD3<Double>, axes: [SIMD3<Double>], translationTips: [CGPoint]
        if let guide = document.componentPlacementHandleGuide {
            guard showsDirectPlacement else { return nil }
            pivot = guide.pivot; axes = guide.rotationAxes
            translationTips = placementHandles(camera: camera, size: size)?.handles.map(\.tip) ?? []
        } else if let guide = document.directBodyPlacementGuide, let point = guide.rotationPivot {
            pivot = point + document.directBodyPlacementDelta; axes = guide.rotationAxes; translationTips = []
        } else { return nil }
        return BodyRotationHandles(camera: camera, viewportSize: size, pivot: pivot, axes: axes,
                                   aspect: drawableAspect, avoiding: translationTips)
    }

    func extrusionDepthHandles(camera: Camera, size: CGSize) -> ExtrusionDepthHandles? {
        guard let document, !document.extrusionDepthGuides.isEmpty else { return nil }
        let projected = ExtrusionDepthHandles(camera: camera, guides: document.extrusionDepthGuides, size: size, aspect: drawableAspect)
        return projected.handles.isEmpty ? nil : projected
    }

    private var showsDirectPlacement: Bool {
        blueprintSplit == nil && section == nil && document?.effectiveStudioSettings == nil && document?.isShowingExplodedView == false
    }

    private var activePlacementRotation: ViewportRenderer.BodyRotation? {
        document?.directBodyPlacementWorldRotation.map { .init(pivot: $0.pivot, axis: $0.axis, angle: $0.angle) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let source = (sender.draggingSource as? SolidOperationDragButton)?.operationSource {
            return updateSolidOperationDrop(source, at: viewportPoint(convert(sender.draggingLocation, from: nil))) ? .copy : []
        }
        return libraryDrop(sender) == nil ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { document?.solidOperationDropIndicator.clear() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let source = (sender.draggingSource as? SolidOperationDragButton)?.operationSource {
            return performSolidOperationDrop(source, at: viewportPoint(convert(sender.draggingLocation, from: nil)))
        }
        return libraryDrop(sender).map { dropLibraryPart?($0.id, $0.point) == true } ?? false
    }

    @discardableResult
    func updateSolidOperationDrop(_ source: SolidOperationDrop.Source, at cursor: CGPoint) -> Bool {
        guard let document, let hit = solidOperationDropHit(source, at: cursor) else {
            document?.solidOperationDropIndicator.clear(); return false
        }
        document.solidOperationDropIndicator.update(tool: source.tool, hit: hit); return true
    }

    @discardableResult
    func performSolidOperationDrop(_ source: SolidOperationDrop.Source, at cursor: CGPoint) -> Bool {
        guard let document else { return false }
        defer { document.solidOperationDropIndicator.clear() }
        guard let hit = solidOperationDropHit(source, at: cursor) else { return false }
        return document.beginSolidOperationDrop(source, on: hit.target)
    }

    private func solidOperationDropHit(_ source: SolidOperationDrop.Source, at cursor: CGPoint) -> SolidOperationDrop.Hit? {
        guard let document, document.acceptsSolidOperationSource(source), displayedGeneration == source.generation,
              !renderingFailed, orbit == nil, window?.attachedSheet == nil, bounds.contains(cursor),
              sectionAllowsPicking(atX: cursor.x),
              let proj = projectionContext(atX: cursor.x, camera: document.camera) else { return nil }
        let camera = document.camera, surfaces = sectionGeometry?.surfaces ?? []
        if source.tool != .extrude {
            guard let pick = findSolidPick(at: cursor, kind: .edge, split: blueprintSplit, section: section,
                                           surfaces: surfaces, persistentEdgesOnly: true, featureEdgesOnly: true),
                  document.canDropSolidOperation(on: pick.version.bodyId) else { return nil }
            let marker = pick.location.flatMap { camera.screenPoint($0, matrix: proj.matrix, size: bounds.size) } ?? cursor
            return .init(target: .edge(body: pick.version, key: pick.key),
                         description: document.bodyDisplayNames.label(for: pick.version.bodyId), point: marker)
        }
        let profiles = document.solidOperationProfiles
        guard !profiles.isEmpty else { return nil }
        let transform = ViewportClip.preciseTransform(proj.matrix)
        func depth(at world: SIMD3<Double>) -> Double { let c = transform * SIMD4(world - camera.center, 1); return c.z / c.w }
        let obstruction = findSolidPick(at: cursor, kind: .body, split: blueprintSplit, section: section,
                                        surfaces: surfaces, radius: 0)?.location.map(depth)
        var nearest: (profile: SolidOperationDrop.Profile, region: SketchRegion, depth: Double)?, overlapsNearest = false
        for profile in profiles {
            let frame = profile.frame
            guard let world = camera.point(onPlaneAt: frame.origin, normal: frame.normal, under: cursor,
                                           size: bounds.size, matrix: proj.matrix),
                  proj.cut?.retains(world, relativeTo: .zero) != false else { continue }
            let distance = depth(at: world)
            guard obstruction.map({ distance <= $0 + 1e-6 }) ?? true,
                  nearest.map({ distance <= $0.depth + 1e-8 }) ?? true else { continue }
            let offset = world - frame.origin
            let coordinate = Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection))
            if let region = profile.regions.first(where: { $0.contains(coordinate) }) {
                if let nearest, abs(distance - nearest.depth) <= 1e-8 { overlapsNearest = true }
                else { nearest = (profile, region, distance); overlapsNearest = false }
            }
        }
        guard let nearest, !overlapsNearest else { return nil }
        let profile = nearest.profile, region = nearest.region
        var hit = SolidOperationDrop.Hit(target: .region(sketch: profile.sketch, boundary: region.reference),
                                         description: profile.name, point: cursor)
        if displayedBodies.isEmpty, proj.divider == nil {
            let frame = profile.frame
            hit.outline = region.boundaries.map {
                $0.compactMap { camera.screenPoint(frame.origin + frame.xDirection * $0.x + frame.yDirection * $0.y,
                                                   matrix: proj.matrix, size: bounds.size) }
            }
        }
        return hit
    }

    private func libraryDrop(_ sender: NSDraggingInfo) -> (id: UUID, point: SIMD3<Double>)? {
        guard let document, document.canInsertReusablePart, !document.showsSketchCanvas,
              document.effectiveStudioSettings == nil, sender.draggingSource != nil, dropLibraryPart != nil,
              let id = PartLibraryWindow.draggedEntryID(sender.draggingPasteboard.data(forType: PartLibraryWindow.entryDragType)) else { return nil }
        let cursor = viewportPoint(convert(sender.draggingLocation, from: nil))
        return Self.libraryGroundPoint(under: cursor, size: bounds.size, drawableSize: drawableSize,
                                       split: blueprintSplit, camera: document.camera).map { (id, $0) }
    }

    static func libraryGroundPoint(under point: CGPoint, size: CGSize, drawableSize: CGSize,
                                   split: Double?, camera: Camera) -> SIMD3<Double>? {
        guard size.width > 0, size.height > 0, drawableSize.width > 0, drawableSize.height > 0 else { return nil }
        let divider = ViewportDivider(split, drawableWidth: Int(drawableSize.width))
        let blueprint = divider?.isBlueprint(atX: Double(point.x), width: Double(size.width)) == true
        let matrix = camera.matrix(aspect: Float(drawableSize.width / drawableSize.height),
                                   projection: blueprint ? .orthographic : nil, relativeTo: camera.center)
        return camera.point(onPlaneAt: .zero, normal: SIMD3(0, 0, 1), under: point, size: size, matrix: matrix)
    }

    func update(increasedContrast: Bool, light systemLight: Bool, theme: WorkspaceTheme = .system, blueprintSplit: Double? = nil,
                section: ViewportSection? = nil, sectionGeometry: ViewportSectionGeometry? = nil,
                focusedSectionBody: BodyVersion? = nil, refinements: [UUID: DisplayMesh] = [:]) {
        guard let document else { return }
        let exploded = document.isShowingExplodedView || document.showsStudioExplosion
        self.blueprintSplit = exploded ? nil : blueprintSplit; self.section = exploded ? nil : section
        if placementDrag?.movesComponent == true {
            if !document.isComponentPlacementHandleActive {
                placementDrag = nil
            } else if !showsDirectPlacement {
                placementDrag = nil
                // updateNSView may be publishing a new presentation. Cancel the document gesture after that update.
                Task { @MainActor [weak self, weak document] in
                    guard self?.placementDrag?.movesComponent != true else { return }
                    _ = document?.cancelComponentPlacementHandle()
                }
            }
        }
        let sectionGeometry = exploded ? nil : sectionGeometry
        renderer.focusedSectionBody = exploded ? nil : focusedSectionBody
        if self.sectionGeometry?.id != sectionGeometry?.id {
            do { try renderer.setSection(sectionGeometry); self.sectionGeometry = sectionGeometry }
            catch { self.sectionGeometry = nil }
        }
        let measureSubshapes = !exploded && document.measurementMode != nil && !document.picks.isEmpty
        // Keep Studio, Blueprint and PNGs on their original light/dark palette. Only
        // the interactive model uses workspace colors, including in Section and Exploded.
        outputLight = systemLight
        let modelTheme: WorkspaceTheme = self.blueprintSplit == nil && document.effectiveStudioSettings == nil ? theme : .system
        let style = WorkspaceStyle(theme: modelTheme, light: systemLight), light = style.light, lightChanged = light != self.light
        let refinements = exploded ? [:] : refinements, refinementIDs = refinements.mapValues(\.id)
        let explodedChanged = displayedExplodedView != exploded
        if explodedChanged { scrollMode = nil; scrollDivider = nil; displayedExplodedView = exploded }
        let holeSelectionGuide = document.showsHoleSelectionGuide
        let rose=document.part.package.manifest.compoundMotion?.roseEngine
        let cutting = rose == nil ? nil : document.connectedStudy?.spindleDegrees ?? document.compoundState?.angle
        let stock = document.factorySession?.mesh ?? document.toolroomSession?.frame?.mesh
        let hidden = document.toolroomSession?.hidden ?? []
        let rebuild = stock?.id != displayedStock || hidden != hiddenMachineBodies
            || cutting != displayedCut || displayedGeneration != document.viewportGeneration || increasedContrast != self.increasedContrast
            || displayedHoleSelectionGuide != holeSelectionGuide || displayedTheme != modelTheme
            || lightChanged || measureSubshapes != displayedMeasurementSubshapes || refinementIDs != displayedRefinements || explodedChanged
        let layout = exploded ? nil : document.viewportSketchPatternLayout
        let guides = exploded ? [] : (layout == nil ? document.viewportExtrusionStartGuide : [])
            + document.viewportExtrusionEndGuides + document.viewportRevolveEndGuides
        if layout != sketchPatternLayout || guides != extrusionGuides {
            sketchPatternLayout = layout; extrusionGuides = guides; sketchProjection = nil
        }
        if rebuild {
            let span = Self.signposts.beginInterval("Viewport buffers")
            defer { Self.signposts.endInterval("Viewport buffers", span) }
            self.increasedContrast = increasedContrast; self.light = light
            displayedTheme = modelTheme; displayedMeasurementSubshapes = measureSubshapes
            displayedHoleSelectionGuide = holeSelectionGuide
            let interactionColors: ViewportRenderer.InteractionColors?
            switch modelTheme {
            case .system, .light, .dark:
                clearColor = StudioSettings.clearColor(nil, light: light, increasedContrast: increasedContrast)
                interactionColors = nil
            default:
                let paper = style.paperRGB
                clearColor = MTLClearColorMake(Double(paper.x), Double(paper.y), Double(paper.z), 1)
                interactionColors = .init(accent: style.linearRGB, alternate: style.countRGB, ink: style.inkRGB)
            }
            displayedCut = cutting
            displayedStock = stock?.id
            hiddenMachineBodies = hidden
            let baseParts = document.visibleGeometry
            var parts = refinements.isEmpty ? baseParts : baseParts.map { $0.usingDisplayMesh(in: refinements) }
            if let rose, let cutting { parts = rose.displaying(parts,through:cutting) }
            if let stock, let id = document.factorySession?.program.body ?? document.part.package.manifest.compoundMotion?.turning?.stock,
               let index = parts.firstIndex(where: { $0.id == id }) {
                let blank = parts[index]
                parts[index] = EvaluatedBody(version: blank.version, scene: blank.scene.replacingDisplayMesh(with: stock), rgba: blank.rgba)
            }
            let highlighted = (document.assemblyMotionInterference?.collidingBodyIDs ?? []).union(document.manufacturingHighlightedBodyIDs)
            let colors = baseParts.map { body -> SIMD3<Float>? in
                if highlighted.contains(body.id) { return SIMD3(0.96, 0.41, 0.14) }
                guard let rgba = body.rgba, rgba.count == 4 else { return nil }
                return SIMD3(Float(rgba[0]), Float(rgba[1]), Float(rgba[2]))
            }
            func upload(_ bodies: [EvaluatedBody]) throws -> [DisplayMesh] {
                let meshes = bodies.isEmpty ? (document.legacyViewportScene.map { [$0.mesh] } ?? []) : bodies.map(\.scene.mesh)
                let sources = meshes.enumerated().map { MeshSource(id: $1.id, color: colors.indices.contains($0) ? colors[$0] : nil) }
                if sources != meshSources {
                    try renderer.setMeshes(meshes, colors: colors, light: light,
                                           isolationBudget: document.showsBodyIsolation ? ViewportRenderer.isolationBufferBudget : 0)
                    navigationPreparation?.cancel(); navigationPreparation = nil
                    meshSources = sources; meshUploadCount += 1
                    pickPreparation?.cancel()
                    pickPreparation = Task.detached(priority: .utility) {
                        // Skip meshes that a live preview replaces immediately.
                        try? await Task.sleep(for: .milliseconds(100))
                        for mesh in meshes {
                            guard !Task.isCancelled else { return }
                            _ = mesh.pickIndex
                        }
                    }
                }
                return meshes
            }
            do {
                let meshes: [DisplayMesh]
                do { meshes = try upload(parts) }
                catch where !refinements.isEmpty && stock == nil { parts = baseParts; meshes = try upload(parts) }
                func indices(_ match: (EvaluatedBody) -> Bool) -> IndexSet { IndexSet(parts.indices.filter { match(parts[$0]) }) }
                let checkingInterference = !exploded && document.measurementMode == .clearance
                let showingRoles = checkingInterference || (!exploded && document.showsModelInputs
                    && (document.command?.accepts(.target) == true || document.command?.isScopedProfileOperation == true
                        || document.command?.isScopedHole == true || document.command?.isSketchPlaneHole == true
                        || document.command?.kind == .repeatFeature))
                let modelTargets = showingRoles ? document.modelTargetVersions : []
                let modelOperands = showingRoles ? document.modelOperandVersions : []
                func focusedIndices() -> IndexSet {
                    // Resolve the selected feature once, even when it produces many bodies.
                    let focused = Set(document.focusedBodies.map(\.id))
                    return focused.isEmpty ? [] : indices { focused.contains($0.id) }
                }
                let selection: IndexSet = if checkingInterference { indices { $0.id == document.clearanceBodies.first } }
                    else if showingRoles { indices { modelTargets.contains($0.version) } }
                    else if holeSelectionGuide || measureSubshapes || document.confirmation != nil || document.showsUncommittedGeometry
                                || document.isChoosingSketchPlane || document.pathPlane != nil || document.midplane != nil
                                || document.angledPlane != nil || document.vertexPlane != nil || document.assemblyMotionEditorID != nil
                                || document.manufacturingChecksEditorID != nil || document.editingGear != nil || document.motorEditorID != nil { IndexSet() }
                    else if document.showsComponentSelection { indices { document.componentOwner(ofBody: $0.id) == document.activeComponentID } }
                    else { focusedIndices() }
                let tools: IndexSet = if checkingInterference { indices { $0.id == document.clearanceBodies.second } }
                    else if showingRoles { indices { modelOperands.contains($0.version) } }
                    else { IndexSet() }
                let presets = document.viewportAppearancePresets
                committedFinishes = presets.isEmpty ? [:] : Dictionary(uniqueKeysWithValues: parts.enumerated().compactMap { index, body in
                    highlighted.contains(body.id) ? nil : presets[body.id].map { (index, $0) }
                })
                // The comparison picker already distinguishes the edited gear.
                // Keep its finish, but retain warning colors for downstream review.
                let keepGearFinish = document.editingGear != nil && document.confirmation == nil
                let changed = document.changedBodyIndices(in: parts).subtracting(indices {
                    highlighted.contains($0.id) || (keepGearFinish && $0.version.featureId == document.command?.id)
                })
                let cues = document.previewHighlights
                renderer.bodyAppearance = .init(previewHighlights: cues.isEmpty ? [] : indices { cues.contains($0.id) },
                                                selectedBodies: selection, tools: tools, showingRoles: showingRoles,
                                                checkingInterference: checkingInterference, changedBodies: changed,
                                                increasedContrast: increasedContrast, light: light, presets: committedFinishes,
                                                sources: parts.map { ($0.id, $0.scene.mesh) }, coatings: document.viewportFaceFinishes, interactionColors: interactionColors)
                spatialRoutes = exploded ? [] : document.viewportSpatialRoutes
                sketches = exploded ? [] : document.viewportSketches; sketchProjection = nil
                try updateSketchPaths(for: document)
                displayedBodies = parts; renderingFailed = false
                setAccessibilityValue(!meshes.isEmpty ? (exploded ? "Exploded view displayed" : "Solid displayed")
                                      : sketches.isEmpty && spatialRoutes.isEmpty ? "Empty" : "Sketch displayed")
            } catch {
                try? renderer.setMesh(nil); try? renderer.setSketchPaths([])
                sketches = []; spatialRoutes = []; sketchPaths = []; meshSources = []; displayedBodies = []; renderingFailed = true
                setAccessibilityValue(error.localizedDescription)
            }
            displayedGeneration = document.viewportGeneration; displayedRefinements = refinementIDs
        }
        renderer.setDirectComparison(document.inlineComparisonMeshes(in: displayedBodies), context: document.assemblyContextMeshes)
        // Slider edits only affect shading. Avoid rebuilding geometry or the sketch paths.
        if let draft = document.finishPreview {
            if rebuild || previewedBody != draft.body { renderer.bodyAppearance.presets = committedFinishes }
            if let index = displayedBodies.firstIndex(where: { $0.id == draft.body }) {
                renderer.bodyAppearance.presets[index] = .custom(draft.finish)
            }
            previewedBody = draft.body
        } else if previewedBody != nil {
            renderer.bodyAppearance.presets = committedFinishes; previewedBody = nil
        }
        var bodyOffsets = exploded ? document.studioOffsets(document.effectiveStudioSettings) : [:]
        var rotation: ViewportRenderer.BodyRotation?, rotatedBodies: Set<CADID> = []
        if showsDirectPlacement, let visual = document.componentPlacementVisual {
            if visual.translation != .zero { for id in visual.bodyIDs { bodyOffsets[id] = visual.translation } }
            if let pose = visual.rotation, pose.angle != 0 {
                rotation = .init(pivot: pose.pivot, axis: pose.axis, angle: pose.angle); rotatedBodies = visual.bodyIDs
            }
        } else if showsDirectPlacement, document.isDirectBodyPlacementActive, let guide = document.directBodyPlacementGuide {
            bodyOffsets[guide.bodyID] = document.directBodyPlacementDelta
            rotation = activePlacementRotation; rotatedBodies = [guide.bodyID]
        } else if let pendingPlacement {
            if showsDirectPlacement, document.command == pendingPlacement.command, !document.canApplyPreview, document.error == nil,
               displayedBodies.contains(where: { $0.id == pendingPlacement.bodyID && $0.scene.mesh.id == pendingPlacement.meshID }) {
                bodyOffsets[pendingPlacement.bodyID] = pendingPlacement.offset
                rotation = pendingPlacement.rotation; rotatedBodies = [pendingPlacement.bodyID]
            } else { self.pendingPlacement = nil }
        }
        let motionByBody = document.viewportFrame
        if let angle = document.compoundState?.angle, let studio = document.effectiveStudioSettings, studio.decal == nil,
           let bank = document.part.package.manifest.compoundMotion?.writingBank {
            let phase = max(-360, min(angle, 360))
            if rebuild || phase != inkPhase {
                displayedInk = .writingInk(bank, through: phase, on: displayedBodies)
                inkPhase = phase
            }
        } else { displayedInk = nil; inkPhase = nil }
        // Combine placement and motion directly in draw order. Frozen frames keep
        // their base offsets separately so PNG export can reconstruct the same pose.
        var bodyRotations: [Int: ViewportRenderer.BodyRotation] = [:]
        if !motionByBody.isEmpty {
            displayedBodyTranslations.removeAll(keepingCapacity: true)
            displayedBodyTranslations.reserveCapacity(displayedBodies.count)
            for (index, body) in displayedBodies.enumerated() {
                let pose = motionByBody[body.id]
                let base = bodyOffsets.isEmpty ? .zero : bodyOffsets[body.id] ?? SIMD3<Double>.zero
                displayedBodyTranslations.append(base + (pose?.translation ?? .zero))
                if let pose, pose.angle != 0 {
                    bodyRotations[index] = .init(pivot: pose.pivot, axis: pose.axis, angle: pose.angle)
                }
            }
        } else if rebuild || !displayedMotion.isEmpty || bodyOffsets != displayedBodyOffsets {
            displayedBodyTranslations = bodyOffsets.isEmpty ? [] : displayedBodies.map { bodyOffsets[$0.id] ?? .zero }
        }
        displayedMotion = motionByBody
        displayedBodyOffsets = bodyOffsets
        if motionByBody.isEmpty, let rotation {
            for (index, body) in displayedBodies.enumerated() where rotatedBodies.contains(body.id) {
                bodyRotations[index] = rotation
            }
        }
        renderer.flexibleScene = FlexibleScene(document.part, robot: document.robotPlayback)
        renderer.setBodyTransforms(offsets: displayedBodyTranslations, rotations: bodyRotations)
        if renderer.bodyAppearance.showsTangentEdges != document.viewportShowsTangentEdges {
            renderer.bodyAppearance.showsTangentEdges = document.viewportShowsTangentEdges
        }
        let holeCommand = !exploded && document.showsModelInputs && document.command?.hole != nil ? document.command : nil
        let picks: [SceneDocument.Pick] = if exploded || renderingFailed { [] }
            else if showsDirectPlacement && document.componentPlacementVisual == nil {
                document.viewportSubshapePicks + document.componentAlignmentHighlights
            } else if let previewedBody { document.viewportSubshapePicks.filter { $0.version.bodyId != previewedBody } }
            else { document.viewportSubshapePicks }
        let inspectedEdge = exploded || renderingFailed ? nil : document.edgeInspection?.pick
        if rebuild || picks != displayedPicks || inspectedEdge != displayedInspectedEdge {
            do {
                try renderer.setSelection(picks, in: displayedBodies, light: light,
                                          increasedContrast: increasedContrast, inspectedEdge: inspectedEdge)
                displayedPicks = picks; displayedInspectedEdge = inspectedEdge
            } catch {
                try? renderer.setSelection([], in: [], light: light, increasedContrast: increasedContrast)
                displayedPicks = []; displayedInspectedEdge = nil
            }
        }
        if rebuild || holeCommand != displayedHole {
            let guide = renderingFailed ? nil : holeCommand.flatMap { document.holeGuide(for: $0) }
            if guide != displayedHoleGuide || (rebuild && guide != nil) {
                renderer.setHolePlacementGuide(guide, light: light)
                displayedHoleGuide = guide
            }
            displayedHole = holeCommand
        }
        let datums = exploded || renderingFailed ? [] : document.sketchSupportDatums
        let pathPlane = exploded || renderingFailed ? nil : document.viewportPathPlane ?? document.viewportMidplane
            ?? document.viewportAngledPlane ?? document.viewportVertexPlane ?? document.viewportSplitSketchPlane
        if datums != displayedDatums || pathPlane != displayedPathPlane || lightChanged {
            renderer.setDatums(datums, guide: pathPlane, light: light)
            displayedDatums = datums; displayedPathPlane = pathPlane
        }
        let referenceRepair = exploded || renderingFailed || document.effectiveStudioSettings != nil
            ? nil : document.viewportReferenceRepairOverlay
        if referenceRepair != displayedReferenceRepairOverlay || lightChanged {
            renderer.setReferenceRepairOverlay(referenceRepair, light: light); displayedReferenceRepairOverlay = referenceRepair
        }
        let interference = exploded || renderingFailed ? nil : document.viewportClearance?.overlapMesh
        if interference?.id != displayedInterference || lightChanged {
            renderer.setInterference(interference, light: light); displayedInterference = interference?.id
        }
        interruptRefinement()
        updateNavigationDetail(document); needsDisplay = true
    }

    private func updateNavigationDetail(_ document: SceneDocument) {
        let camera = document.camera
        defer { navigationCamera = camera }
        guard document.adaptiveDetail, !renderingFailed, !displayedExplodedView,
              !document.editing, !document.showsSketchCanvas, !document.showsStudio,
              blueprintSplit == nil, section == nil, document.measurementMode == nil else {
            if !document.adaptiveDetail {
                navigationPreparation?.cancel(); navigationPreparation = nil; renderer.clearNavigationMeshes()
            }
            stopNavigationDetail(); return
        }
        if navigationPreparation == nil {
            let bodies = displayedBodies, refined = !displayedRefinements.isEmpty
            let originals = refined ? document.visibleGeometry : [], service = document.geometry
            navigationPreparation = Task(priority: .utility) { [weak self] in
                let replacements: [UUID: NavigationMesh]
                if refined {
                    replacements = Dictionary(zip(bodies, originals).compactMap { body, base in
                        let source = body.scene.mesh
                        guard body.id == base.id, base.scene.mesh.indices.count < source.indices.count else { return nil }
                        return (source.bufferID, NavigationMesh(sourceOrigin: source.origin, mesh: base.scene.mesh))
                    }, uniquingKeysWith: { first, _ in first })
                } else {
                    guard bodies.reduce(0, { $0 + $1.scene.mesh.faceKeys.count }) >= 24_000 else { return }
                    do {
                        try await Task.sleep(for: .milliseconds(400))
                        replacements = try await NavigationMesh.prepare(bodies, using: service)
                    } catch { return }
                }
                guard !Task.isCancelled, let self else { return }
                await self.renderer.prepareNavigationMeshes(replacements)
            }
        }
        guard renderer.hasNavigationMeshes, let aspect = drawableAspect,
              displayedPicks.isEmpty, displayedInspectedEdge == nil else { stopNavigationDetail(); return }
        let density = camera.orthographicPointsPerMillimeter(in: drawableSize, aspect: aspect)
        // At assembly scale the additional chord error stays around two pixels.
        // A close-up can always fall back from its refinement to the normal CAD mesh.
        guard density <= 8 || !displayedRefinements.isEmpty else { stopNavigationDetail(); return }
        guard let previous = navigationCamera, previous != camera else { return }
        navigationSettle?.cancel()
        usingNavigationMeshes = true
        navigationSettle = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(140))) != nil else { return }
            self?.usingNavigationMeshes = false; self?.navigationSettle = nil; self?.needsDisplay = true
        }
    }

    private func stopNavigationDetail() { navigationSettle?.cancel(); navigationSettle = nil; usingNavigationMeshes = false }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { cancelViewportPlacementDrag(); interruptRefinement(); needsDisplay = true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        if newWindow !== window { cancelViewportPlacementDrag(); clearComponentHandleFocus() }
        super.viewWillMove(toWindow: newWindow)
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(placementWindowDidResignKey(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: newWindow)
            NotificationCenter.default.addObserver(self, selector: #selector(windowDidChangeOcclusionState(_:)),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: newWindow)
        }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        // Focusing the inline value field during a face drag is expected.
        if resigned && faceDraftID == nil { cancelViewportPlacementDrag(); clearComponentHandleFocus() }
        return resigned
    }

    @objc private func placementWindowDidResignKey(_ notification: Notification) {
        cancelViewportPlacementDrag(); clearComponentHandleFocus()
    }

    @objc private func windowDidChangeOcclusionState(_ notification: Notification) {
        guard refinementPaused, window?.occlusionState.contains(.visible) == true else { return }
        refinementPaused = false; needsDisplay = true
    }

    @discardableResult
    private func cancelViewportPlacementDrag() -> Bool {
        if let drag = wheelDrag {
            wheelDrag = nil
            if document?.suspensionOpen == true { document?.suspensionControls = drag.start }
            return true
        }
        if let drag = jointDrag {
            jointDrag = nil
            if drag.matches(document?.jointPlayback) { document?.scrubJoint(to: drag.startValue, finish: true) }
            return true
        }
        if faceDrag != nil {
            facePreviewTask?.cancel(); faceDrag = nil
            if let id = faceDraftID, document?.inlineSolidDimensionDraft?.id == id { document?.cancelEditing() }
            faceDraftID = nil; clearMouseTracking(); return true
        }
        if placementDrag?.movesComponent == true {
            placementDrag = nil; _ = document?.cancelComponentPlacementHandle(); return true
        }
        return cancelViewportExtrusionDepthDrag()
    }

    @discardableResult
    private func cancelViewportExtrusionDepthDrag() -> Bool {
        guard case .extrusion(let token, _) = placementDrag else { return false }
        placementDrag = nil; document?.cancelExtrusionDepthDrag(token); return true
    }

    func requestQualificationFrame() {
        guard let window else { return }
        window.orderFrontRegardless()
        update(increasedContrast: increasedContrast, light: outputLight, theme: displayedTheme)
        draw()
    }

    func startOrbit(_ fixture: OrbitFixture, presentations: ViewportPresentations) throws {
        try renderer.setOrbitFixture(fixture)
        var camera = Camera()
        camera.fit(minimum: SIMD3(-10, -10, -10), maximum: SIMD3(185, 185, 10))
        camera.angles = SIMD2(0, .pi / 6)
        orbit = (camera, nil, presentations)
        preferredFramesPerSecond = 60; enableSetNeedsDisplay = false; isPaused = false
    }

    private func updateSketchPaths(for document: SceneDocument) throws {
        guard bounds.width > 0, bounds.height > 0, let aspect = drawableAspect else { return }
        let camera = document.camera, size = bounds.size, comparesBlueprint = blueprintSplit != nil
        let hasLayout = sketchPatternLayout != nil || !extrusionGuides.isEmpty || !spatialRoutes.isEmpty
        if let previous = sketchProjection {
            let sameViewport = size == previous.size && aspect == previous.aspect && comparesBlueprint == previous.comparesBlueprint
            if sameViewport && camera == previous.camera { return }
            if !hasLayout {
                if sameViewport, !sketchCurvesCulled, camera.perspectiveAmount == 0, previous.camera.perspectiveAmount == 0,
                   camera.scale == previous.camera.scale, camera.radius == previous.camera.radius,
                   !sketchPaths.contains(where: \.isPoint) { return }
                if sketches.allSatisfy({ $0.curve.kind == .line }) { return }
            }
        }
        let projection = ViewportSketchProjection(camera: camera, size: size, aspect: aspect, comparesBlueprint: comparesBlueprint,
                                                  reusingOrthographicPaths: !hasLayout)
        var paths = sketches.map { $0.tessellated(in: projection) }
        let layout = (sketchPatternLayout?.outlines(in: projection) ?? []) + extrusionGuides.map { $0.tessellated(in: projection) }
        var selectedPath = document.viewportSweepPath
        // Reproject the station diamonds at constant screen size while orbiting.
        // Keep their samples in the same pick path as the route itself.
        for route in spatialRoutes {
            var spans = [route.samples]
            if document.selectedFeature == route.reference.profile {
                spans += route.stations.compactMap { projection.pointMarker(at: $0) }
                selectedPath.insert(route.reference)
            }
            paths.append(.init(reference: route.reference, spans: spans))
        }
        if let segment = document.viewportPathPlaneSegment { selectedPath.insert(segment) }
        selectedPath.formUnion(document.viewportSketchProjections.map(\.reference))
        let diagnostic = document.viewportProfileDiagnostic
        let pickableCurves = document.viewportPickableProfileContours.union(document.viewportSweepPathReplacements ?? [])
        let measuredPoints = document.measuresSketchPoints && !document.editing && !document.isWorking
            ? Set(document.sketchPointMeasurementSelection) : []
        try renderer.setSketchPaths(paths, profile: document.viewportHighlightedProfile,
                                    axis: document.viewportRevolveAxis, invalid: diagnostic.curves, invalidSketch: diagnostic.sketch,
                                    sweepPath: selectedPath, selectedContours: document.viewportSelectedProfileContours,
                                    pickableContours: pickableCurves, measuredPoints: measuredPoints,
                                    loftSectionOutline: document.viewportLoftSectionOutline, layout: layout, light: light)
        sketchPaths = paths; sketchCurvesCulled = paths.contains(where: \.hasCulledSpans)
        sketchProjection = projection; sketchPathUploadCount += 1
    }

    func draw(in view: MTKView) {
        // Don't wait for a drawable or queue obsolete camera poses behind a
        // long ray pass. The next draw reads the most recent document state.
        if tracingFrame { redrawAfterTrace = true; return }
        guard let document, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let command = renderer.queue.makeCommandBuffer(), let aspect = drawableAspect else { return }
        if !renderingFailed && orbit == nil {
            do { try updateSketchPaths(for: document) } catch {
                try? renderer.setSketchPaths([]); sketchPaths = []; renderingFailed = true
                renderer.setReferenceRepairOverlay(nil, light: light); displayedReferenceRepairOverlay = nil
                setAccessibilityValue(error.localizedDescription)
            }
        }
        let paper = renderer.bodyAppearance.interactionColors == nil ? nil : WorkspaceStyle(theme: displayedTheme, light: light).paperRGB
        let studio = orbit == nil && !renderingFailed
            ? document.viewportLighting(light: light, increasedContrast: increasedContrast, paper: paper) : nil
        if renderingFailed { pass.colorAttachments[0].clearColor = MTLClearColorMake(0.19, 0.08, 0.09, 1) }
        else if studio != nil {
            pass.colorAttachments[0].clearColor = StudioSettings.clearColor(studio, light: light, increasedContrast: increasedContrast)
        }
        var camera = document.camera
        if var playback = orbit {
            let now = CACurrentMediaTime(), started = playback.started ?? now
            playback.started = started; playback.camera.angles.x = Float(min(10, now - started)) * .pi / 5
            camera = playback.camera; orbit = playback
            playback.presentations.track(drawable, command: command)
        } else if !renderingFailed, let tracker = document.qualificationPresentations, let generation = displayedGeneration {
            tracker.track(drawable, command: command, generation: generation)
        }
        let settled = studioSettled(studio, camera: camera)
        var preview = settled ? studio : studio?.movingPreview(visibleBodies: displayedBodies.count)
        if preview?.decal == nil, let displayedInk { preview?.decal = displayedInk }
        let samples = settled && blueprintSplit == nil && preview?.rayTracing == true &&
            preview?.inspectingSurface == false ? (preview?.pathSamples ?? 0) : 0
        if lastDrawnPose?.camera != camera || samples == 0 { interruptRefinement() }
        if studio?.rayTracing != true || studio?.pathSamples == 0 { renderer.discardRefinement() }
        let output = samples > 0 ? renderer.beginRefining(pass) : nil
        defer { if let output { pass.colorAttachments[0].texture = output } }
        let step = min(samples, completedSamples + 1)
        if output != nil { preview?.pathPass = step }
        guard renderer.encode(on: command, pass: pass, camera: camera, aspect: aspect,
                              blueprintSplit: orbit == nil ? blueprintSplit : nil, section: orbit == nil ? section : nil,
                              light: light, contourWidth: Int(view.convertToBacking(NSSize(width: 1, height: 1)).width.rounded()),
                              studio: preview, allowsStudioAmbientOcclusion: settled,
                              navigating: orbit == nil && usingNavigationMeshes) else {
            if studio?.rayTracing == true, studio?.inspectingSurface != true {
                Task { @MainActor [weak document] in
                    guard let document, document.effectiveStudioSettings == studio else { return }
                    document.studioSettings.rayTracing = false; document.report(ViewportRenderer.Failure.rayTracing)
                }
            }
            return
        }
        if let output {
            guard renderer.refine(step, on: command, into: output) else { interruptRefinement(); return }
            completedSamples = step; refinementPaused = false
            // Never queue a backlog of samples while the user is trying to navigate.
            if step < samples {
                let epoch = refinementEpoch
                command.addCompletedHandler { [weak self] buffer in
                    guard buffer.status == .completed else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.refinementEpoch == epoch, self.completedSamples == step else { return }
                        if self.window?.occlusionState.contains(.visible) == true { self.needsDisplay = true }
                        else { self.refinementPaused = true }
                    }
                }
            }
        }
        if settled && deferredRig != nil {
            tracingFrame = true
            command.addCompletedHandler { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.tracingFrame = false
                    if self.redrawAfterTrace { self.redrawAfterTrace = false; self.needsDisplay = true }
                }
            }
        }
        lastDrawnPose = (displayedGeneration, camera, displayedBodyOffsets, displayedMotion, displayedInk)
        command.present(drawable); command.commit()
    }

    private func studioSettled(_ studio: StudioSettings?, camera: Camera) -> Bool {
        let deferTrace = studio?.defersTracing(visibleBodies: displayedBodies.count) == true
        let newShot = deferTrace && (deferredRig != studio || deferredSize != drawableSize ||
            lastDrawnPose?.generation != displayedGeneration)
        deferredRig = deferTrace ? studio : nil
        deferredSize = drawableSize
        guard studio?.showsAmbientOcclusion == true || studio?.rayTracing == true, studio?.inspectingSurface != true else {
            pendingStudioOcclusion?.cancel(); pendingStudioOcclusion = nil; studioOcclusionCamera = nil; return false
        }
        // A paused mechanism keeps its nonempty transform map. Defer expensive lighting
        // while its pose changes, then allow the final pose to refine like an ordinary model.
        if newShot || (studioOcclusionCamera != nil && (studioOcclusionCamera != camera ||
            lastDrawnPose?.motions != displayedMotion || lastDrawnPose?.offsets != displayedBodyOffsets)) {
            pendingStudioOcclusion?.cancel()
            pendingStudioOcclusion = Task { [weak self] in
                guard (try? await Task.sleep(for: .milliseconds(deferTrace ? 240 : 120))) != nil else { return }
                self?.pendingStudioOcclusion = nil; self?.needsDisplay = true
            }
        }
        studioOcclusionCamera = camera
        return pendingStudioOcclusion == nil
    }

    override var acceptsFirstResponder: Bool { document?.showsSketchCanvas != true }
    override func hitTest(_ point: NSPoint) -> NSView? { document?.showsSketchCanvas == true ? nil : super.hitTest(point) }

    override func mouseDown(with event: NSEvent) {
        machineDrag = nil
        if event.clickCount != 2 { firstClickFace = nil }
        cancelViewportPlacementDrag()
        window?.makeFirstResponder(self); document?.stopCameraTurn()
        let point = convert(event.locationInWindow, from: nil), cursor = viewportPoint(point)
        crankDragPoint = nil; faceDrag = nil
        let plainPointer = !ViewportNavigation.spaceHeld && Self.hasNoModifiers(event)
        if let document, !ViewportNavigation.spaceHeld,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           document.assemblyEditingContext?.picking == nil, !renderingFailed,
           let session = document.toolroomSession, session.position == nil,
           let rig = document.part.package.manifest.compoundMotion,
           let face = findSolidPick(at: cursor, kind: .face, split: nil, section: nil, surfaces: [],
                                    radius: 0, motions: document.compoundPose.byBody),
           let channel = rig.toolroom?.channel(for: face.version.bodyId, joints: rig.joints),
           ToolroomSession.isWheel(channel) || [.gear, .feed, .thread, .lever, .clutch, .halfNut, .engagement].contains(channel) {
            machineDrag = (face.version.bodyId, event.locationInWindow.x, ToolroomSession.isWheel(channel), false)
            clearMouseTracking()
            return
        }
        if let document, plainPointer, document.assemblyEditingContext?.picking == nil {
            if !renderingFailed, document.suspensionOpen, !document.suspensionControls.staged,
               let face = faceAtCursor(cursor), let hit = face.location,
               let side = document.part.package.manifest.suspension?.bindings.first(where: {
                   $0.member == .upright && $0.bodies.contains(face.version.bodyId)
               })?.side,
               let drag = SuspensionWheelDrag(controls: document.suspensionControls, side: side, origin: hit,
                                              cursor: cursor, camera: document.camera, size: bounds.size) {
                wheelDrag = drag; document.suspensionControls.playing = false; clearMouseTracking(); return
            }
            if !renderingFailed, let state = document.jointPlayback,
               var drag = JointPointerDrag(state: state, cursor: cursor, camera: document.camera, size: bounds.size,
                                           picked: { self.faceAtCursor(cursor)?.version.bodyId }) {
                _ = drag.releaseSpeed(at: event.timestamp)
                jointDrag = drag
                if state.playing { document.scrubJoint(to: drag.startValue) }
                clearMouseTracking(); return
            }
            if let crank = document.handCrank, crank.hitTest(cursor, camera: document.camera, size: bounds.size) {
                crankDragPoint = cursor; clearMouseTracking(); return
            }
            if !renderingFailed, showsDirectPlacement, document.componentAlignmentPicking == nil,
               displayedGeneration == document.viewportGeneration {
                if let handles = extrusionDepthHandles(camera: document.camera, size: bounds.size),
                   let handle = handles.hitTest(cursor), let command = document.command {
                    keyboardDepth = (command.id, handle.guide.field)
                    if let drag = handles.beginDrag(on: handle.guide.field, at: cursor),
                       let token = document.beginExtrusionDepthDrag(handle.guide.field) {
                        placementDrag = .extrusion(token, drag)
                    }
                    clearMouseTracking(); return
                }
                let component = document.componentPlacementHandleGuide != nil
                if let handles = placementHandles(camera: document.camera, size: bounds.size), let axis = handles.axis(at: cursor),
                   let drag = handles.beginDrag(on: axis, at: cursor),
                   component ? document.beginComponentPlacementHandle(axis: axis.rawValue, rotating: false)
                       : document.beginDirectBodyPlacement(axis: axis.rawValue) {
                    placementDrag = component ? .componentTranslation(drag) : .translation(drag)
                    if component { focusComponentHandle(axis, rotating: false, in: document) }
                } else if let handles = rotationHandles(camera: document.camera, size: bounds.size), let axis = handles.hitTest(cursor),
                          let drag = handles.beginDrag(on: axis, at: cursor),
                          component ? document.beginComponentPlacementHandle(axis: axis.rawValue, rotating: true)
                              : document.beginDirectBodyRotation(axis: axis.rawValue) {
                    placementDrag = component ? .componentRotation(drag) : .rotation(drag)
                    if component { focusComponentHandle(axis, rotating: true, in: document) }
                }
                if placementDrag != nil { clearMouseTracking(); return }
            }
            if !renderingFailed, let edit = document.selectedFaceEdit, edit.axis != nil, faceAtCursor(cursor) == edit.pick {
                faceDrag = DirectFaceDrag(edit: edit, camera: document.camera, start: cursor, size: bounds.size)
            }
        }
        mouseDownPoint = point; previousDragLocation = event.locationInWindow
        didDrag = false; orbitOnly = ViewportNavigation.spaceHeld
    }

    private func updateWheelDrag(_ event: NSEvent, finishing: Bool) {
        guard let drag = wheelDrag, let document, document.suspensionOpen,
              !document.suspensionControls.staged else { wheelDrag = nil; return }
        if finishing { wheelDrag = nil }
        document.suspensionControls = drag.update(at: cursor(for: event))
    }

    private func updateJointDrag(_ event: NSEvent, finishing: Bool) {
        guard var drag = jointDrag else { return }
        guard let document, drag.matches(document.jointPlayback) else { jointDrag = nil; return }
        let value = drag.update(at: cursor(for: event))
        let speed = drag.releaseSpeed(at: event.timestamp)
        jointDrag = finishing ? nil : drag
        document.scrubJoint(to: value, finish: finishing)
        if finishing, document.jointPlayback?.physics != nil {
            document.playPhysics(velocity: speed)
        }
    }

    private func updateCrank(_ event: NSEvent) {
        let point = cursor(for: event)
        defer { crankDragPoint = point }
        guard let previous = crankDragPoint, let document, let motion = document.playbackDrive, let crank = document.handCrank,
              let delta = crank.angle(from: previous, to: point, camera: document.camera, size: bounds.size) else { return }
        document.turnMotor(motion, radians: delta)
    }

    private func faceAtCursor(_ cursor: CGPoint) -> SceneDocument.Pick? {
        guard let document, displayedGeneration == document.viewportGeneration, section == nil, blueprintSplit == nil else { return nil }
        return findSolidPick(at: cursor, kind: .face, split: nil, section: nil, surfaces: [], radius: 0,
                             motions: document.jointPlayback?.pose ?? document.suspensionPose)
    }

    private func updateFaceDrag(_ event: NSEvent, finishing: Bool) {
        guard let drag = faceDrag, let document, let depth = drag.depth(at: cursor(for: event)) else { return }
        if faceDraftID == nil {
            guard abs(depth - drag.edit.dimension.value) * drag.pixelsPerUnit >= 3,
                  document.beginInlineSolidDimension(drag.edit.dimension) else { return }
            faceDraftID = document.inlineSolidDimensionDraft?.id; didDrag = true
        }
        guard let id = faceDraftID, document.inlineSolidDimensionDraft?.id == id else { return }
        if !event.modifierFlags.contains(.option),
           let stop = document.inlineSolidDimensionDraft?.ruler?.snap(depth, pixelsPerUnit: drag.pixelsPerUnit) {
            document.snapInlineDimension(to: stop)
        } else {
            document.setInlineDimensionText(document.unit.formatEditableLength(max(0.001, (depth * 100).rounded() / 100)))
        }
        facePreviewTask?.cancel()
        if finishing {
            if !document.canApplyInlineSolidDimension { document.previewInlineSolidDimension() }
        } else {
            facePreviewTask = Task { @MainActor [weak document] in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, let document, document.inlineSolidDimensionDraft?.id == id else { return }
                document.previewInlineSolidDimension()
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if var handle = machineDrag {
            let dx = event.locationInWindow.x - handle.x
            if handle.wheel && abs(dx) >= (handle.moved ? 0.5 : 3) {
                handle.moved = true
                handle.x = event.locationInWindow.x
                machineDrag = handle
                document?.updateToolroom { try $0.touch(handle.id, turns: Double(dx) / (event.modifierFlags.contains(.shift) ? 1600 : 160), rig: $1) }
            } else if !handle.wheel && abs(dx) > 4 { machineDrag?.moved = true }
            return
        }
        if wheelDrag != nil { updateWheelDrag(event, finishing: false); return }
        if jointDrag != nil { updateJointDrag(event, finishing: false); return }
        if faceDrag != nil { updateFaceDrag(event, finishing: false); return }
        if crankDragPoint != nil { updateCrank(event); return }
        if placementDrag != nil { updatePlacementDrag(at: cursor(for: event)); return }
        guard let previousDragLocation else { return }
        didDrag = true
        let delta = ViewportNavigation.dragDelta(for: event, from: previousDragLocation)
        self.previousDragLocation = event.locationInWindow
        if event.modifierFlags.contains(.shift) { pan(horizontal: delta.x, vertical: delta.y) }
        else { document?.camera.orbit(horizontal: Float(delta.x), vertical: Float(delta.y)) }
    }

    override func mouseUp(with event: NSEvent) {
        if let handle = machineDrag {
            machineDrag = nil
            if !handle.moved, document?.toolroomSession != nil {
                document?.updateToolroom { try $0.touch(handle.id, turns: nil, rig: $1) }
            }
            return
        }
        if wheelDrag != nil { updateWheelDrag(event, finishing: true); return }
        if jointDrag != nil { updateJointDrag(event, finishing: true); return }
        if faceDrag != nil {
            if faceDraftID != nil { updateFaceDrag(event, finishing: true) }
            faceDrag = nil; faceDraftID = nil
        }
        if crankDragPoint != nil { updateCrank(event); crankDragPoint = nil; return }
        defer { clearMouseTracking(); orbitOnly = false; placementDrag = nil }
        if case .extrusion(let token, _) = placementDrag {
            if updatePlacementDrag(at: cursor(for: event)) { document?.finishExtrusionDepthDrag(token) }
            else { cancelViewportExtrusionDepthDrag() }
            return
        }
        if placementDrag?.movesComponent == true {
            if updatePlacementDrag(at: cursor(for: event)) { placementDrag = nil; document?.finishComponentPlacementHandle() }
            else { cancelViewportPlacementDrag() }
            return
        }
        if let placementDrag {
            if let document, updatePlacementDrag(at: cursor(for: event)) {
                let guide = document.directBodyPlacementGuide, delta = document.directBodyPlacementDelta
                let rotation = activePlacementRotation, before = document.command
                switch placementDrag {
                case .translation: document.finishDirectBodyPlacement()
                case .rotation: document.finishDirectBodyRotation()
                case .componentTranslation, .componentRotation, .extrusion: break
                }
                if delta != .zero || rotation != nil, let guide, let command = document.command, command != before,
                   let body = displayedBodies.first(where: { $0.id == guide.bodyID }) {
                    // Keep the final drag position visible only until its exact native preview replaces this mesh.
                    pendingPlacement = PendingPlacement(command: command, bodyID: body.id, meshID: body.scene.mesh.id,
                                                        offset: delta, rotation: rotation)
                }
            } else { document?.cancelDirectBodyPlacement() }
            return
        }
        guard let point = mouseDownPoint, !didDrag, !orbitOnly, !renderingFailed, let document,
              !document.isShowingExplodedView, document.effectiveStudioSettings == nil,
              bounds.width > 0, bounds.height > 0,
              let generation = displayedGeneration, generation == document.viewportGeneration else { return }
        let cursor = viewportPoint(point)
        if let picking = document.componentAlignmentPicking {
            if showsDirectPlacement, document.componentPlacementVisual == nil,
               let pick = ViewportPick.findComponentAlignmentReference(
                point: pickPoint(cursor), size: bounds.size, camera: document.camera, bodies: displayedBodies,
                kind: picking.kind, selectableBodies: picking.selectableBodies,
                showsTangentEdges: document.viewportShowsTangentEdges, drawableSize: drawableSize
               ) { document.pickComponentAlignment(pick) }
            return
        }
        guard document.canPickInViewport else { return }
        if let context = document.assemblyEditingContext, let kind = context.picking,
           document.canReviewDesign, document.canDisplayAssemblyContext, context.failure == nil {
            if case .solid(let pick)? = ViewportPick.findSelection(
                point: pickPoint(cursor), size: bounds.size, camera: document.camera, bodies: context.neighbors, kind: kind,
                planarFacesOnly: true, persistentEdgesOnly: true, projectableEdgesOnly: true, persistentFacesOnly: true,
                drawableSize: drawableSize
            ), pick.meshOrdinal != nil {
                context.picking = nil; context.picked = pick
                document.assemblyEditingContext = context
            } else {
                document.report(MCPFailure("Choose a supported edge or planar face on a translucent neighbor."))
            }
            return
        }
        if let frame = document.pickedProfileRegionFrame {
            guard sectionAllowsPicking(atX: point.x), let proj = projectionContext(atX: cursor.x, camera: document.camera) else { return }
            if let picked = document.camera.point(onPlaneAt: frame.origin, normal: frame.normal, under: cursor,
                                                  size: bounds.size, matrix: proj.matrix),
               proj.cut?.retains(picked, relativeTo: .zero) != false {
                document.selectProfileRegion(at: picked, generation: generation)
            }
            return
        }
        if document.isPickingPatternCenter || document.isPickingHoleOmissions {
            guard let proj = projectionContext(atX: cursor.x, camera: document.camera) else { return }
            let viewport = CGRect(origin: .zero, size: bounds.size)
            let pane = proj.divider?.pane(in: viewport, blueprint: proj.isBlueprint) ?? viewport
            if document.isPickingHoleOmissions { pickHoleOmission(at: cursor, matrix: proj.matrix, pane: pane, section: proj.cut, in: document) }
            else { document.pickPatternCenter(at: cursor, size: bounds.size, matrix: proj.matrix, pane: pane, section: proj.cut, generation: generation) }
            return
        }
        guard sectionAllowsPicking(atX: point.x) else { return }
        if !document.measuresSketchPoints, event.clickCount == 2, Self.hasNoModifiers(event) {
            // Opening the inspector after the first click can resize the viewport.
            if let firstClickFace, document.picks == [firstClickFace],
               document.beginLinkedEdit(on: firstClickFace.version.bodyId) { return }
            if let firstClickFace, document.picks == [firstClickFace], let selected = document.selectedCanvasPartTarget {
                if selected.face != nil { if document.runCanvasPartAction(.editBaseFeature, on: selected) { return } }
                else if document.resolveFaceEdit(open: true) != nil { return }
            }
            if let target = canvasPartTarget(at: point) {
                if target.face == nil, let pick = faceAtCursor(cursor) {
                    document.select(pick, additive: false, generation: generation)
                    if document.resolveFaceEdit(open: true) != nil { return }
                }
                if document.runCanvasPartAction(.editBaseFeature, on: target) { return }
            }
        }
        do { try updateSketchPaths(for: document) } catch { needsDisplay = true; return }
        performPick(at: cursor, event: event, document: document, generation: generation)
        firstClickFace = event.clickCount == 1 && document.picks.count == 1 && document.picks.first?.kind == .face ? document.picks.first : nil
    }

    @discardableResult
    private func updatePlacementDrag(at cursor: CGPoint) -> Bool {
        guard let document, showsDirectPlacement, let placementDrag else { return false }
        switch placementDrag {
        case .translation(let drag):
            guard document.isDirectBodyPlacementActive, let distance = drag.distance(to: cursor) else { return false }
            document.updateDirectBodyPlacement(offset: distance)
        case .rotation(var drag):
            guard document.isDirectBodyPlacementActive else { return false }
            if let angle = drag.angle(to: cursor) { document.updateDirectBodyRotation(angle: angle) }
            self.placementDrag = .rotation(drag)
        case .componentTranslation(let drag):
            guard document.isComponentPlacementHandleActive, let distance = drag.distance(to: cursor) else { return false }
            document.updateComponentPlacementHandle(distance)
        case .componentRotation(var drag):
            guard document.isComponentPlacementHandleActive else { return false }
            if let angle = drag.angle(to: cursor) { document.updateComponentPlacementHandle(angle) }
            self.placementDrag = .componentRotation(drag)
        case .extrusion(let token, let drag):
            guard let depth = drag.depth(at: cursor) else { return false }
            return document.updateExtrusionDepthDrag(token, to: depth)
        }
        return true
    }

    private func viewportPoint(_ point: CGPoint) -> CGPoint {
        let y = point.y - bounds.minY
        return CGPoint(x: point.x - bounds.minX, y: isFlipped ? y : bounds.height - y)
    }

    private func performPick(at cursor: CGPoint, event: NSEvent, document: SceneDocument, generation: UUID) {
        let point = pickPoint(cursor)
        if document.measuresSketchPoints {
            let available = Set(document.sketchPointMeasurementOptions.map(\.reference))
            let points = sketchPaths.filter { $0.isPoint && available.contains($0.reference) }
            guard !points.isEmpty,
                  case .sketch(let reference)? = ViewportPick.findSelection(
                    point: point, size: bounds.size, camera: document.camera, bodies: displayedBodies, sketches: points, sketchesOnly: true,
                    split: blueprintSplit, section: section, sectionSurfaces: sectionGeometry?.surfaces ?? [], drawableSize: drawableSize
                  ) else { return }
            document.selectSketchPointForMeasurement(reference, additive: event.modifierFlags.contains(.shift), generation: generation)
            return
        }
        let command = document.command, angled = document.angledPlane, pathPlane = document.pathPlane
        let sketchPlane = document.isChoosingSketchPlane, midplane = document.midplane != nil
        let vertexPlane = document.vertexPlane != nil, modelPlane = document.isPickingModelPlaneFace
        let circularEdges = document.circularAlignmentPickEdges, revolveEdges = document.revolveAxisPickEdges
        let threadReference = document.threadReferencePick
        let threadRims = threadReference == .rim ? Set(document.threadRimChoices.map(\.key)) : nil
        let holeEntry = document.viewportHolePlacementFace, draftWalls = document.isPickingDraftWalls
        let repair = document.faceRepair != nil, finishFace = document.finishFaceEdgeScope != nil
        let projectFace = document.sketchEdgeProjection?.faceBoundary == true
        let projectEdge = document.sketchEdgeProjection?.faceBoundary == false
        let assemblyFace = document.assemblyMotionFaceRole != nil, seekingFace = document.faceStart != nil

        let kind: SceneDocument.Pick.Kind? = if document.bodyPickRole != nil || document.isPickingBooleanTools || document.isPickingStockTargets { .body }
            else if vertexPlane { .vertex }
            else if let angled { angled.picking == .face ? .face : .edge }
            else if let threadReference { threadReference == .wall ? .face : .edge }
            else if circularEdges != nil || revolveEdges != nil { .edge }
            else if seekingFace || assemblyFace || sketchPlane || midplane || repair || modelPlane || draftWalls || finishFace || projectFace || command?.hole != nil { .face }
            else if projectEdge || command?.kind.usesEdges == true { .edge }
            else { document.measurementPickKind }
        let target: BodyVersion? = if angled?.picking == .edge { angled?.body }
            else if revolveEdges != nil { nil }
            else if modelPlane {
                command?.kind == .shell || command?.kind == .draft || command?.kind == .chamfer
                    || document.isPickingAlignmentReference(.moving) ? command?.target : nil
            } else { document.faceRepair?.body?.version ?? holeEntry?.version ?? (kind == .edge || kind == .face ? command?.target : nil) }
        let allowedFaces: Set<String>? = if threadReference == .wall, let target { Set(document.threadWallChoices(on: target).map(\.key)) }
            else if let holeEntry { [holeEntry.key] }
            else if modelPlane, command?.kind == .shell, let target { Set(document.shellOpeningChoices(for: target).map(\.key)) }
            else if modelPlane, command?.kind == .chamfer { Set(document.chamferReferenceFaces.map(\.key)) }
            else if draftWalls, let command { Set(command.draftWallChoices) } else { nil }
        let choosingProfile = kind == nil && command?.kind.usesProfile == true, choosingContours = document.isPickingProfileContour

        func pathSegments(in profileIDs: some Sequence<CADID>, pattern: ModelCommand.Kind? = nil) -> [ViewportSketchPath] {
            let refs = Set(profileIDs.flatMap { id in
                let entities = switch pattern {
                case .pointPattern: document.pointPatternChoices(in: id)
                case .pathPattern: document.pathPatternCurves(in: id)
                default: document.sweepPathSegments(in: id)
                }
                return entities.map { ViewportSketchPath.Reference(profile: id, entity: $0.id, isAxis: false) }
            })
            return sketchPaths.filter { refs.contains($0.reference) }
        }
        let selectableSketches: [ViewportSketchPath] = if choosingContours {
            sketchPaths.filter { document.viewportPickableProfileContours.contains($0.reference) }
        } else if let refs = document.viewportSweepPathReplacements {
            sketchPaths.filter { refs.contains($0.reference) }
        } else if let pathPlane {
            pathSegments(in: document.pathPlaneOptions(before: pathPlane.sketchToReplace).map(\.id))
        } else if choosingProfile, let command {
            (command.kind.patternsBodies || (command.kind == .sweep && command.sweep.picking == .path))
                ? pathSegments(in: Set(sketchPaths.map(\.reference.profile)).filter { document.profileAvailableInViewport($0, for: command) }, pattern: command.kind)
                : sketchPaths.filter { !$0.isPoint && document.profileAvailableInViewport($0.reference.profile, for: command) && $0.reference.entity != command.id }
        } else if document.editing || document.measurementMode != nil { [] }
        else if let diagnosticSketch = document.viewportProfileDiagnostic.sketch, !document.authoringPart.sketchVisible(diagnosticSketch) {
            sketchPaths.filter { $0.reference.profile != diagnosticSketch }
        } else { sketchPaths }

        let hit = ViewportPick.findSelection(
            point: point, size: bounds.size, camera: document.camera,
            bodies: choosingContours ? [] : displayedBodies, sketches: selectableSketches,
            sketchesOnly: choosingProfile || pathPlane != nil, datums: displayedDatums,
            kind: kind, additionalKind: document.additionalMeasurementViewportPickKind,
            target: target, split: blueprintSplit, section: section,
            sectionSurfaces: choosingContours ? [] : sectionGeometry?.surfaces ?? [],
            planarFacesOnly: seekingFace || assemblyFace || sketchPlane || midplane || angled != nil || repair
                || (modelPlane && circularEdges == nil && command?.offsetShell != true) || finishFace || projectFace || (kind == .face && command?.hole != nil),
            persistentEdgesOnly: projectEdge || command?.kind.usesEdges == true || circularEdges != nil || revolveEdges != nil || threadRims != nil,
            projectableEdgesOnly: projectEdge, circularEdgesOnly: circularEdges != nil || threadRims != nil,
            persistentVerticesOnly: vertexPlane,
            persistentFacesOnly: seekingFace || assemblyFace || document.startingPartName != nil || midplane || angled != nil || draftWalls || finishFace || projectFace || threadReference == .wall
                || document.alignmentReferencePick != nil || (modelPlane && (command?.kind == .draft || command?.kind == .shell || command?.isToFace == true)),
            analyticFilter: document.measurementAnalyticFilter, allowedFaceKeys: allowedFaces,
            allowedEdgeKeys: threadRims ?? (angled == nil ? document.variableFilletEdgeKeys : document.angledPlaneEdgeKeys),
            allowedEdges: circularEdges ?? revolveEdges,
            excludingBody: assemblyFace ? document.assemblyMotionExcludedBody.flatMap { document.part.active[$0] }
                : (document.isPickingAlignmentReference(.fixed) ? command?.target : nil),
            showsTangentEdges: document.viewportShowsTangentEdges, drawableSize: drawableSize
        )
        if sketchPlane { if let hit { document.selectSketchSupport(hit, generation: generation) } }
        else if pathPlane != nil { if case .sketch(let ref)? = hit { document.selectPathPlaneSegment(ref, generation: generation) } }
        else if let action: (SceneDocument.Pick, UUID) -> Void = midplane ? document.selectMidplaneFace
            : angled != nil ? document.selectAngledPlaneSupport
            : vertexPlane ? document.selectVertexPlanePoint
            : projectEdge || projectFace ? document.previewSketchProjection : nil {
            if case .solid(let pick)? = hit { action(pick, generation) }
        } else if kind == .edge, command?.kind.usesEdges == true, event.modifierFlags.contains(.option) {
            if case .solid(let pick)? = hit { document.inspectCommandEdge(pick.key, generation: generation) }
            else { document.clearEdgeInspection() }
        } else {
            let additive = event.modifierFlags.contains(.shift)
            switch hit {
            case .solid(let pick): document.select(pick, additive: additive, generation: generation)
            case .sketch(let ref): document.selectSketchPath(ref, additive: additive, generation: generation)
            case .datum: break
            case nil:
                if !additive, kind == nil, let target = canvasPartTarget(atViewportPoint: cursor), document.selectCanvasPart(target) { return }
                if !choosingProfile { document.select(nil, additive: additive, generation: generation) }
            }
        }
    }

    private func canvasPartTarget(at point: NSPoint) -> SceneDocument.CanvasPartTarget? {
        bounds.contains(point) ? canvasPartTarget(atViewportPoint: viewportPoint(point)) : nil
    }

    private func canvasPartTarget(atViewportPoint cursor: CGPoint) -> SceneDocument.CanvasPartTarget? {
        guard let document, !renderingFailed, !displayedBodies.isEmpty, window?.attachedSheet == nil,
              let generation = displayedGeneration, generation == document.viewportGeneration,
              sectionAllowsPicking(atX: cursor.x) else { return nil }
        let surfaces = sectionGeometry?.surfaces ?? []
        func hit(_ kind: SceneDocument.Pick.Kind) -> SceneDocument.Pick? {
            findSolidPick(at: cursor, kind: kind, split: blueprintSplit, section: section, surfaces: surfaces, radius: 0)
        }
        guard let body = hit(.body) else { return nil }
        // Use a separate frontmost face query so a section cap cannot become a sketch reference.
        let face = hit(.face).flatMap { $0.version == body.version ? $0 : nil }
        return document.canvasPartTarget(for: body.version, face: face, generation: generation)
    }

    private func showCanvasPartMenu(for target: SceneDocument.CanvasPartTarget, at point: NSPoint) {
        let menu = NSMenu(); menu.autoenablesItems = false
        let heading = NSMenuItem(title: target.bodyName, action: nil, keyEquivalent: ""); heading.isEnabled = false
        menu.addItem(heading); menu.addItem(.separator())
        for action in target.actions {
            if action == .deleteBaseFeature { menu.addItem(.separator()) }
            let item = NSMenuItem(title: action.title, action: #selector(invokeCanvasPartMenuItem(_:)), keyEquivalent: "")
            item.target = self; item.image = NSImage(systemSymbolName: action.icon, accessibilityDescription: nil)
            item.representedObject = CanvasPartMenuCommand(action: action, target: target)
            menu.addItem(item)
        }
        if let presentCanvasPartMenu { presentCanvasPartMenu(menu, point) }
        else { menu.popUp(positioning: nil, at: point, in: self) }
    }

    @objc private func invokeCanvasPartMenuItem(_ item: NSMenuItem) {
        guard let command = item.representedObject as? CanvasPartMenuCommand, let document else { return }
        let action = command.action, target = command.target
        guard action == .deleteBaseFeature else { document.runCanvasPartAction(action, on: target); return }
        guard document.canRunCanvasPartAction(action, on: target), let name = target.baseFeatureName,
              let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Delete \(name)?"
        alert.informativeText = "This removes the \(target.createdBodyCount) \(target.createdBodyCount == 1 ? "body" : "bodies") created by this feature. The source sketch stays in the timeline. Downstream features may need reference repair."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Delete Base Feature").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak document] response in
            if response == .alertSecondButtonReturn { document?.runCanvasPartAction(action, on: target, confirmingDeletion: true) }
        }
    }

    private func pickHoleOmission(at cursor: CGPoint, matrix: simd_float4x4, pane: CGRect,
                                  section: ViewportSection?, in document: SceneDocument) {
        guard pane.contains(cursor), sectionAllowsPicking(atX: cursor.x),
              let guide = document.command?.holePlacementGuide(unit: document.unit) else { return }
        let camera = document.camera
        let nearby = guide.patternedCenters.compactMap { center -> (HolePatternPosition, SIMD3<Double>, CGPoint, CGFloat)? in
            let world = guide.frame.world(center.center)
            guard !center.position.isSeed, section?.retains(world, relativeTo: .zero) != false,
                  let screen = camera.screenPoint(world, matrix: matrix, size: bounds.size), pane.contains(screen) else { return nil }
            let d = hypot(screen.x - cursor.x, screen.y - cursor.y)
            return d <= 8 ? (center.position, world, screen, d) : nil
        }.sorted { $0.3 < $1.3 }
        guard let (position, world, center, distance) = nearby.first,
              nearby.count == 1 || nearby[1].3 - distance > 1 else { return }
        // Test occlusion at the center itself and include section caps.
        if let location = findSolidPick(at: center, kind: .body, split: blueprintSplit, section: self.section,
                                        surfaces: sectionGeometry?.surfaces ?? [], radius: 0)?.location {
            let transform = ViewportClip.preciseTransform(matrix)
            let front = transform * SIMD4(location - camera.center, 1), marker = transform * SIMD4(world - camera.center, 1)
            if front.w > 0, marker.w > 0, front.z / front.w < marker.z / marker.w - 1e-6 { return }
        }
        document.toggleHolePatternPosition(position)
    }

    func sectionAllowsPicking(atX x: CGFloat) -> Bool {
        guard section != nil, sectionGeometry == nil else { return true }
        guard let divider = ViewportDivider(blueprintSplit, drawableWidth: Int(drawableSize.width)) else { return false }
        return !divider.isBlueprint(atX: Double(x), width: Double(bounds.width))
    }

    override func rightMouseDown(with event: NSEvent) { beginAuxiliaryPan(with: event) }
    override func rightMouseDragged(with event: NSEvent) { updateAuxiliaryPan(with: event) }
    override func rightMouseUp(with event: NSEvent) {
        guard let gesture = endAuxiliaryPan(with: event), !gesture.dragged, placementDrag == nil,
              hypot(event.locationInWindow.x - gesture.start.x, event.locationInWindow.y - gesture.start.y) <= 3 else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let target = canvasPartTarget(at: point) { showCanvasPartMenu(for: target, at: point) }
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { beginAuxiliaryPan(with: event) } else { super.otherMouseDown(with: event) }
    }
    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { updateAuxiliaryPan(with: event) } else { super.otherMouseDragged(with: event) }
    }
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { endAuxiliaryPan(with: event) } else { super.otherMouseUp(with: event) }
    }

    private func beginAuxiliaryPan(with event: NSEvent) {
        auxiliaryDrag = AuxiliaryGesture(button: event.buttonNumber, start: event.locationInWindow, location: event.locationInWindow)
    }

    private func updateAuxiliaryPan(with event: NSEvent) {
        guard let drag = auxiliaryDrag, drag.button == event.buttonNumber else { return }
        let delta = ViewportNavigation.dragDelta(for: event, from: drag.location)
        auxiliaryDrag?.dragged = true; auxiliaryDrag?.location = event.locationInWindow
        pan(horizontal: delta.x, vertical: delta.y)
    }

    @discardableResult
    private func endAuxiliaryPan(with event: NSEvent) -> AuxiliaryGesture? {
        guard let gesture = auxiliaryDrag, gesture.button == event.buttonNumber else { return nil }
        auxiliaryDrag = nil; return gesture
    }

    private func pan(horizontal: CGFloat, vertical: CGFloat) {
        guard placementDrag == nil, horizontal != 0 || vertical != 0 else { return }
        document?.stopCameraTurn()
        document?.camera.pan(horizontal: Float(horizontal), vertical: Float(vertical), viewport: bounds.size)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.shift, .command, .control, .option])
        if event.keyCode == kVK_Escape, modifiers.isEmpty, cancelViewportPlacementDrag() { return }
        if handleComponentPlacementKey(event, modifiers: modifiers) { return }
        if !renderingFailed, window?.attachedSheet == nil, modifiers.isEmpty || modifiers == .shift,
           let document, let command = document.command, case let direction = Double(Self.arrowDirection(event)), direction != 0 {
            let field = keyboardDepth.flatMap { $0.command == command.id ? $0.field : nil }
                ?? document.extrusionDepthGuides.first { !$0.isLinked }?.field
            if let field, document.nudgeExtrusionDepth(field, by: direction * (modifiers == .shift ? 10 : 1)) { return }
        }
        if event.keyCode == kVK_F10, modifiers == .shift, !event.isARepeat,
           let document, !renderingFailed, window?.attachedSheet == nil,
           let generation = displayedGeneration, generation == document.viewportGeneration,
           let target = document.canvasPartTarget(generation: generation), displayedBodies.contains(where: { $0.version == target.version }) {
            showCanvasPartMenu(for: target, at: NSPoint(x: bounds.midX, y: bounds.midY))
        } else if event.charactersIgnoringModifiers == "\t", modifiers.isEmpty,
           let document, !document.editing, !document.featureTrail.isEmpty, let toggleFeatureTrail {
            toggleFeatureTrail()
        } else { super.keyDown(with: event) }
    }

    private func handleComponentPlacementKey(_ event: NSEvent, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let document, let draft = document.componentPlacementDraft, !document.hasComponentPlacementReview,
              placementDrag == nil, showsDirectPlacement, !renderingFailed, window?.attachedSheet == nil,
              modifiers.isEmpty || modifiers == .shift else { return false }
        if let key = event.charactersIgnoringModifiers?.uppercased(),
           let axis = BodyPlacementHandles.Axis.allCases.first(where: { $0.label == key }),
           document.componentPlacementHandleGuide != nil {
            focusComponentHandle(axis, rotating: modifiers == .shift, in: document); return true
        }
        guard let selected = keyboardComponentHandle, selected.draft == draft.id,
              case let direction = Self.arrowDirection(event), direction != 0 else { return false }
        _ = document.stepComponentPlacementHandle(axis: selected.handle.axis.rawValue, rotating: selected.handle.rotating,
                                                  direction: direction, coarse: modifiers == .shift)
        return true
    }

    private func focusComponentHandle(_ axis: BodyPlacementHandles.Axis, rotating: Bool, in document: SceneDocument) {
        guard let draft = document.componentPlacementDraft else { return }
        let handle = ComponentViewportHandle(axis: axis, rotating: rotating)
        keyboardComponentHandle = (draft.id, handle); selectComponentHandle?(handle)
    }

    private func clearComponentHandleFocus() {
        guard keyboardComponentHandle != nil else { return }
        keyboardComponentHandle = nil; selectComponentHandle?(nil)
    }

    override func scrollWheel(with event: NSEvent) {
        guard placementDrag == nil else { return }
        let precise = event.hasPreciseScrollingDeltas && (!event.phase.isEmpty || !event.momentumPhase.isEmpty)
        guard precise else {
            zoom(-Float(ViewportScrollMode.zoomAmount(for: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)),
                 at: event.locationInWindow)
            return
        }
        if event.phase.contains(.began) { scrollMode = nil; scrollDivider = nil }
        let wantsPan = event.modifierFlags.contains(.shift), wantsZoom = event.modifierFlags.contains(.option)
        let direct = event.momentumPhase.isEmpty
        if scrollMode == nil {
            let point = convert(event.locationInWindow, from: nil)
            scrollMode = ViewportScrollMode.begin(atX: point.x - bounds.minX, width: bounds.width,
                                                 pan: wantsPan, zoom: wantsZoom, canCompare: changeSplit != nil && direct)
        }
        let direction: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        var x = event.scrollingDeltaX, y = event.scrollingDeltaY
        guard x != 0 || y != 0 else { return }
        if case .pendingComparison(let prior) = scrollMode {
            guard direct else { return }
            let delta = CGPoint(x: prior.x + x * direction, y: prior.y + y)
            scrollMode = ViewportScrollMode.edgeIntent(delta, pan: wantsPan, zoom: wantsZoom)
            x = delta.x * direction; y = delta.y
        }
        switch scrollMode {
        case .comparison:
            guard direct, bounds.width > 0 else { return }
            let raw = ViewportScrollMode.movedDivider(scrollDivider ?? blueprintSplit ?? 1, by: x * direction, width: bounds.width)
            scrollDivider = raw; changeSplit?(raw >= 0.97 ? nil : min(0.9, raw))
        case .orbit:
            document?.stopCameraTurn(); document?.camera.orbit(horizontal: Float(x) * 0.7, vertical: Float(-y) * 0.7)
        case .pan:
            document?.stopCameraTurn(); document?.camera.pan(horizontal: Float(x), vertical: Float(-y), viewport: bounds.size)
        case .zoom:
            zoom(-Float(ViewportScrollMode.zoomAmount(for: y, precise: true)), at: event.locationInWindow)
        case .pendingComparison, nil: break
        }
    }

    override func magnify(with event: NSEvent) { zoom(Float(event.magnification), at: event.locationInWindow) }

    private func zoom(_ amount: Float, at windowPoint: NSPoint) {
        let point = convert(windowPoint, from: nil)
        let x = point.x - bounds.minX, y = point.y - bounds.minY
        zoom(amount, atViewportPoint: CGPoint(x: x, y: isFlipped ? bounds.height - y : y))
    }

    func zoom(_ amount: Float, atViewportPoint anchor: CGPoint) {
        guard placementDrag == nil, let document, amount != 0, bounds.width > 0, bounds.height > 0 else { return }
        document.stopCameraTurn()
        let size = bounds.size, projectionSize = drawableSize.width > 0 && drawableSize.height > 0 ? drawableSize : size
        let divider = ViewportDivider(blueprintSplit, drawableWidth: Int(projectionSize.width))
        let isBlueprint = divider?.isBlueprint(atX: Double(anchor.x), width: Double(size.width)) ?? false
        var camera = document.camera, surface: SIMD3<Double>?
        if !isBlueprint, camera.perspectiveAmount > 0, !renderingFailed,
           displayedGeneration == document.viewportGeneration, sectionAllowsPicking(atX: anchor.x),
           case .solid(let hit)? = ViewportPick.findSelection(
            point: SIMD2(Float(anchor.x), Float(anchor.y)), size: size, camera: camera,
            bodies: displayedBodies, kind: .body, split: blueprintSplit, section: section,
            sectionSurfaces: sectionGeometry?.surfaces ?? [], drawableSize: projectionSize, radius: 0
           ) { surface = hit.location }
        camera.zoom(amount, anchoredAt: anchor, in: size, aspect: Float(projectionSize.width / projectionSize.height),
                    projection: isBlueprint ? .orthographic : nil, surface: surface)
        if camera != document.camera { document.camera = camera }
    }
}

enum ViewportScrollMode: Equatable {
    case orbit, pan, zoom, comparison, pendingComparison(CGPoint)

    static func edgeIntent(_ delta: CGPoint, pan: Bool, zoom: Bool) -> Self {
        if pan { return .pan }; if zoom { return .zoom }
        if max(abs(delta.x), abs(delta.y)) < 4 { return .pendingComparison(delta) }
        return delta.x < -1.4 * abs(delta.y) ? .comparison : .orbit
    }

    static func begin(atX x: CGFloat, width: CGFloat, pan: Bool, zoom: Bool, canCompare: Bool) -> Self {
        if pan { return .pan }; if zoom { return .zoom }
        return canCompare && width > 0 && x >= max(0, width - 36) && x <= width ? .pendingComparison(.zero) : .orbit
    }

    static func movedDivider(_ fraction: Double, by distance: CGFloat, width: CGFloat) -> Double {
        width > 0 ? max(0.1, min(1, fraction + distance / width)) : fraction
    }

    static func zoomAmount(for delta: CGFloat, precise: Bool) -> Double {
        min(0.25, max(-0.25, Double(delta) * (precise ? 0.003 : 0.08)))
    }
}
