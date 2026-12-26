import MacCadCore
import MacCadSketch
import SwiftUI
import simd

@Observable final class SectionInspectorState {
    var result: SolidViewportWorkspace.SectionResult?
    var alignment: SceneDocument.Pick?
    var alignmentError: String?
    var fitRequest = UUID()
}

struct SectionInspector: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var viewportCamera: ViewportCamera
    let tools: SectionInspectorState
    let plane: ViewportSection
    var docked = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let bodies = document.visibleGeometry
        let request = SolidViewportWorkspace.SectionRequest(plane, bodies: bodies.filter { plane.intersects($0.scene.properties) })
        let result = tools.result.flatMap { $0.request == request ? $0 : nil }
        SectionControls(section: plane, bounds: bodies.map(\.scene.properties), unit: document.unit,
                        geometry: result?.geometry, error: tools.alignmentError ?? result?.error,
                        bodyNames: BodyDisplayNames(document.displayPart.package.manifest.bodies),
                        focusedBody: document.sectionFocus, eyeDirection: viewportCamera.value.eyeDirection,
                        canAlignToFace: document.sectionAlignmentPick != nil, isAligningToFace: tools.alignment != nil,
                        alignToFace: { tools.alignmentError = nil; tools.alignment = document.sectionAlignmentPick },
                        update: { tools.alignment = nil; tools.alignmentError = nil; document.viewportSection = $0 },
                        lookAtSection: { document.lookAtSection(plane, animated: !reduceMotion) },
                        focusCut: { document.sectionFocus = $0 }, fitCut: { tools.fitRequest = UUID() },
                        marksCentroid: $document.marksSectionCentroid, marksAxes: $document.marksSectionAxes, docked: docked)
    }
}

struct SolidViewportWorkspace: View {
    struct SectionRequest: Equatable {
        struct Source: Equatable { let body: BodyVersion; let solid: ObjectIdentifier }
        let plane: ViewportSection.Plane; let offset: Double; let sources: [Source]

        init(_ section: ViewportSection, bodies: [EvaluatedBody]) {
            plane = section.plane
            offset = section.offset
            sources = bodies.map { Source(body: $0.version, solid: ObjectIdentifier($0.scene.solid)) }
        }
    }
    struct SectionResult {
        let request: SectionRequest
        var geometry: ViewportSectionGeometry?
        var error: String?
    }

    private struct BlueprintRequest: Hashable, Sendable {
        enum Source: Hashable, Sendable {
            case feature(CADID)
            case diameter(BodyVersion, GeometryService.DiameterSource, UInt32)
        }

        let source: Source
        let meshes: [UUID]
    }

    private struct BlueprintResult: Sendable {
        let anchors: BlueprintAnchors?
    }

    private struct BlueprintAnnotation: Sendable {
        let source: BlueprintRequest.Source
        let feature: BlueprintFeature

        var request: BlueprintRequest { BlueprintRequest(source: source, meshes: feature.meshes) }
    }

    private enum BlueprintPinSource: Hashable {
        case feature(CADID)
        case diameter(BlueprintDiameterReference)
    }

    private struct BlueprintPin: Identifiable {
        let source: BlueprintPinSource
        let title: String

        var id: BlueprintPinSource { source }
    }

    @ObservedObject var document: SceneDocument
    let viewportCamera: ViewportCamera
    @Binding var split: Double?
    @Binding var section: ViewportSection?
    let style: WorkspaceStyle
    let trail: [Feature]
    let dropLibraryPart: (UUID, SIMD3<Double>) -> Bool
    let sectionTools: SectionInspectorState
    let dockSection: Bool
    let focusMode: Bool
    @State private var historyOverride: Bool?
    @State private var trailPosition: CADID?
    @FocusState private var focusedTrailFeature: CADID?
    @State private var sectionControlsFrame = CGRect.zero
    @State private var toolStripHeight: CGFloat = 34
    @State private var sectionPanelHeight: CGFloat?
    @State private var featureTrailFrame = CGRect.zero
    @State private var pickPromptFrame = CGRect.zero
    @State private var partActionsFrame = CGRect.zero
    @State private var dimensionFrames: [BlueprintDimensionsOverlay.Annotation: CGRect] = [:]
    @State private var blueprintResults: [BlueprintRequest: BlueprintResult] = [:]
    @State private var blueprintPins: [BlueprintPin] = []
    @State private var showBlueprintDimensions = false
    @State private var activeRefinements: [UUID: DisplayMesh] = [:]
    @State private var patternStations: (guide: PathPatternGuide, points: [SIMD3<Double>])?
    @State private var componentHandleSelection: ComponentViewportHandle?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let bodies = document.visibleGeometry
        let studio = document.effectiveStudioSettings != nil
        let exploded = document.isShowingExplodedView || document.showsStudioExplosion, sourceVisit = document.sketchProjectionVisit
        let solidPreview = document.isShowingSketchSolidPreview
        let inspectingSketchGeometry = sourceVisit != nil || solidPreview
        let comparesGeometry = !exploded && !studio && !inspectingSketchGeometry
        let comparison = comparesGeometry ? split : nil
        let activeSection = !exploded && !inspectingSketchGeometry && !document.showsSketchCanvas && !bodies.isEmpty ? section : nil
        let componentHandles = !exploded && !studio && !inspectingSketchGeometry && comparison == nil && activeSection == nil
            && document.componentPlacementHandleGuide != nil
        let dimensionBodies = comparison != nil && activeSection == nil ? document.blueprintDimensionBodies : []
        let dimensions = BlueprintDimensions(bounds: dimensionBodies.map(\.scene.properties))
        let showsCallouts = comparison != nil && activeSection == nil && document.measurementMode == nil
        let showRims = document.showsHoleSelectionGuide
        let selected = showsCallouts || showRims ? blueprintAnnotation(in: bodies) : nil
        let currentPin = !document.editing ? selected.flatMap(pin(for:)) : nil
        let annotations = showsCallouts ? blueprintAnnotations(selected: selected, in: bodies) : selected.map { [$0] } ?? []
        let blueprintRequests = annotations.map(\.request)
        let sampledBodies = activeSection.map { plane in bodies.filter { plane.intersects($0.scene.properties) } } ?? []
        let request = activeSection.map { SectionRequest($0, bodies: sampledBodies) }
        let result = sectionTools.result.flatMap { $0.request == request ? $0 : nil }
        let focusedSlice = result?.geometry?.surfaces.first { $0.body.bodyId == document.sectionFocus }
        let prompt = exploded || studio || solidPreview ? nil : activePickPrompt
        let partActions = !focusMode && !exploded && !studio && !inspectingSketchGeometry && prompt == nil ? document.selectedCanvasPartTarget : nil
        let dimensionDraft = document.inlineSolidDimensionDraft
        let drivingDimensions = comparison == nil && activeSection == nil && !inspectingSketchGeometry ? document.inlineSolidDimensions : []
        let modelDetail = document.adaptiveDetail && comparesGeometry && !document.editing && document.measurementMode == nil
        let refinementEnabled = (comparison != nil || modelDetail) && activeSection == nil && !document.showsSketchCanvas
        let refinements = refinementEnabled ? activeRefinements : [:]
        let displayed = refinements.isEmpty ? bodies : bodies.map { $0.usingDisplayMesh(in: refinements) }
        let labels = annotations.compactMap { annotation in
            blueprintResults[annotation.request]?.anchors.flatMap { blueprintLabel(annotation.feature, anchors: $0, bodies: displayed) }
        }
        GeometryReader { geometry in
            let availableTrailWidth = geometry.size.width - 24
            let showHistory = historyOverride ?? (geometry.size.width >= 800)
            let showsTrail = !focusMode && !exploded && !studio && !solidPreview && !trail.isEmpty && availableTrailWidth >= 38
            let controlsTopInset: CGFloat = comparison == nil ? 12 : 40
            let trailHeight = showsTrail ? featureTrailFrame.height : 0
            let collapsedTrail = showsTrail && !showHistory
            let partActionsHeight = partActions == nil ? 0 : partActionsFrame.height
            let stackedHeight = trailHeight + partActionsHeight + (showsTrail && partActions != nil ? 6 : 0)
            let bottomControlsHeight = max(collapsedTrail ? max(trailHeight, partActionsHeight) : stackedHeight,
                                           prompt == nil ? 0 : pickPromptFrame.height)
            let sectionPanelSpace = max(0, geometry.size.height - controlsTopInset - toolStripHeight - bottomControlsHeight - 28)
            ZStack(alignment: .topTrailing) {
                MetalViewport(document: document, viewportCamera: viewportCamera, blueprintSplit: comparison, section: activeSection,
                              sectionGeometry: result?.geometry, focusedSectionBody: focusedSlice?.body, refinements: refinements,
                              changeSplit: comparesGeometry && dimensionDraft == nil ? { split = $0 } : nil,
                              toggleFeatureTrail: exploded || studio || solidPreview || focusMode ? nil : { historyOverride = !showHistory },
                              dropLibraryPart: solidPreview ? nil : dropLibraryPart,
                              selectComponentHandle: { componentHandleSelection = $0 })
                SolidOperationDropOverlay(indicator: document.solidOperationDropIndicator)
                if let edit = document.selectedFaceEdit, !drivingDimensions.isEmpty {
                    CameraObserver(camera: viewportCamera) { camera in
                        DirectDimensionLabel(document: document, edit: edit, camera: camera, size: geometry.size, style: style)
                    }
                } else if let draft = dimensionDraft, let ruler = draft.ruler, draft.hasChanges,
                          document.inlineSolidDimensionIsCurrent, comparison == nil, activeSection == nil,
                          let depth = try? Dimensions.length(draft.text, unit: draft.dimension.formula?.lengthUnit ?? draft.displayUnit),
                          depth > 0, depth.isFinite {
                    CameraObserver(camera: viewportCamera) { camera in
                        FaceDepthGuide(ruler: ruler, depth: depth, stop: draft.snapped, camera: camera,
                                       size: geometry.size, style: style, unit: draft.displayUnit)
                    }
                }
                if showRims, let selected, case .hole(let callout)? = blueprintResults[selected.request]?.anchors {
                    holeSelectionOverlay(callout)
                }
                if !exploded, !studio, let reading = document.viewportReading, let span = reading.span {
                    CameraObserver(camera: viewportCamera) { camera in
                        MeasurementSpanOverlay(span: span, annotation: reading.formatted(in: document.unit),
                                               camera: camera, split: split, section: activeSection, style: style,
                                               marksCenters: document.measuresCircleCenters,
                                               tint: reading.mode == .wallThickness ? style.linear : nil)
                    }
                }
                if !studio, let activeSection, document.marksSectionCentroid || document.marksSectionAxes,
                   let point = result?.geometry?.centroid(focusing: document.sectionFocus) {
                    let axes = document.marksSectionAxes ? result?.geometry?.principalMarker(focusing: document.sectionFocus)?.axes : nil
                    centroidMarker(at: point, section: activeSection, axes: axes, reticle: document.marksSectionCentroid)
                } else if !exploded, !studio, !document.editing, let centroid = document.viewportMassCentroid {
                    pointGuide(at: centroid, title: "Center of mass", section: activeSection)
                }
                if !exploded, !studio, !document.isDirectBodyPlacementActive, let pivot = document.viewportTransformPivot {
                    pointGuide(at: pivot.point, title: pivot.title, section: activeSection)
                }
                if !exploded, !studio, comparison == nil, activeSection == nil,
                   document.componentPlacementHandleGuide != nil || document.directBodyPlacementGuide != nil
                    || (!inspectingSketchGeometry && !document.extrusionDepthGuides.isEmpty) {
                    CameraObserver(camera: viewportCamera) { camera in
                        handleOverlays(camera: camera, size: geometry.size, componentHandles: componentHandles,
                                       inspectingSketchGeometry: inspectingSketchGeometry)
                    }
                }
                if !exploded, !studio, !document.editing, let pitchCircle = document.viewportPitchCircle {
                    CameraObserver(camera: viewportCamera) { camera in
                        PitchCircleOverlay(measurement: pitchCircle, unit: document.unit, camera: camera,
                                           split: split, section: activeSection, style: style)
                    }
                }
                if !exploded, !studio, let guide = document.viewportBodyPatternGuide { bodyPatternGuide(guide, section: activeSection) }
                if !exploded, !studio, let guide = document.viewportPathPatternGuide { pathPatternGuide(guide, section: activeSection) }
                if !exploded, !studio, let guide = document.viewportPointPatternGuide {
                    pointPatternGuide(seed: guide.seed, copies: guide.copies, section: activeSection)
                }
                let alignmentAxes = exploded || studio ? [] : document.circularAlignmentGuides
                if !alignmentAxes.isEmpty { circularAlignmentGuide(alignmentAxes, section: activeSection) }
                if !exploded, !studio, document.showsVariableFilletGuide, let ends = document.orientedVariableFilletEndpoints {
                    variableFilletGuide(start: ends.start.point, end: ends.end.point, section: activeSection)
                }
                if !exploded, !studio, let guide = document.viewportThinWallGuide {
                    thinWallGuide(guide, section: activeSection)
                }
                if let split = comparison {
                    if showBlueprintDimensions, let dimensions {
                        CameraObserver(camera: viewportCamera) { camera in
                            BlueprintDimensionsOverlay(dimensions: dimensions, scope: dimensionScope(dimensionBodies),
                                                       camera: camera, split: split, unit: document.unit, style: style,
                                                       topClearance: dimensionTopClearance,
                                                       reportFrame: { dimensionFrames[$0] = $1 })
                        }
                    }
                    if !labels.isEmpty {
                        let obstructions = [sectionControlsFrame, showsTrail ? featureTrailFrame : .zero,
                                            prompt == nil ? .zero : pickPromptFrame, partActions == nil ? .zero : partActionsFrame]
                            + (showBlueprintDimensions && dimensions != nil
                               ? BlueprintDimensionsOverlay.Annotation.allCases.compactMap { dimensionFrames[$0] } : [])
                        BlueprintCallouts(viewportCamera: viewportCamera, split: split, style: style, labels: labels,
                                          labelSignature: BlueprintCalloutSignature(requests: blueprintRequests,
                                                                                    isResolved: { blueprintResults[$0]?.anchors != nil },
                                                                                    meshes: displayed.map(\.scene.mesh.id),
                                                                                    unit: document.unit),
                                          obstructions: obstructions)
                    }
                    divider(width: geometry.size.width, height: geometry.size.height, fraction: split)
                    HStack { lensLabel("Shaded"); Spacer(); lensLabel(activeSection == nil ? "Blueprint" : "Section") }
                        .padding(.horizontal, 12).padding(.top, 12).allowsHitTesting(false)
                }
                if !studio && !focusMode {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .trailing, spacing: 8) {
                            if comparison != nil || activeSection != nil || inspectingSketchGeometry {
                                SolidViewportToolRows(spacing: 8) {
                                    savedViewsButton
                                    if let split = comparison {
                                        HStack(spacing: 8) {
                                            dimensionControls(dimensions, split: split, sectionActive: activeSection != nil,
                                                              viewport: geometry.size)
                                        }
                                        blueprintPinControls(current: currentPin)
                                    }
                                }
                                .viewportCard()
                                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { toolStripHeight = $0 }
                            }
                            if let activeSection, !dockSection {
                                ScrollView {
                                    SectionInspector(document: document, viewportCamera: viewportCamera,
                                                     tools: sectionTools, plane: activeSection)
                                        .fixedSize(horizontal: true, vertical: true)
                                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { sectionPanelHeight = $0 }
                                }
                                .frame(height: min(sectionPanelSpace, sectionPanelHeight ?? sectionPanelSpace))
                                .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        CameraObserver(camera: viewportCamera) { camera in
                            ViewOrientationControl(camera: camera, style: style) { document.orient($0, animated: !reduceMotion) }
                        }
                    }
                    .padding(.trailing, 12).padding(.top, controlsTopInset)
                    .solidViewportFrame { sectionControlsFrame = $0 }
                    .padding(.leading, 12)
                }
            }
            .background {
                if refinementEnabled {
                    ViewportDetailRefiner(viewportCamera: viewportCamera, geometry: document.geometry, bodies: bodies,
                                          enabled: refinementEnabled, canRefine: !document.editing && !document.isWorking,
                                          size: geometry.size, activeRefinements: $activeRefinements)
                }
            }
            .overlay {
                if !studio, !exploded, let bank = document.part.package.manifest.compoundMotion?.writingBank, let angle = document.compoundState?.angle {
                    PenTrailOverlay(camera:viewportCamera,bank:bank,angle:angle)
                }
                if document.robotPlayback != nil { RobotGuides(document: document, camera: viewportCamera) }
                if let trace = document.sequenceStudy, let angle = document.compoundState?.angle {
                    SequenceTrailOverlay(camera:viewportCamera,study:trace,angle:angle,box:document.sequenceBox)
                } else if document.suspensionOpen && document.suspensionShowsTrails {
                    SuspensionTrailOverlay(document: document, camera: viewportCamera)
                } else if let drive = document.simulationDrive, let id = document.simulationTrail {
                    MotionTrailOverlay(document: document, camera: viewportCamera, drive: drive, bodyID: id)
                }
            }
            .overlay(alignment: .topLeading) {
                if document.jointPlayback != nil {
                    CameraObserver(camera: viewportCamera) { _ in
                        if let playback = document.jointPlayback {
                            JointPlaybackOverlay(document: document, camera: viewportCamera, playback: playback)
                        }
                    }
                } else if let drive = document.playbackDrive {
                    PlaybackControls(document: document, camera: viewportCamera, drive: drive)
                } else if !inspectingSketchGeometry, !studio, document.showsBodyIsolation || document.canRestoreCanvasParts {
                    VStack(alignment: .leading, spacing: 8) {
                        if document.showsBodyIsolation {
                            Button("Exit Isolation", systemImage: "scope", action: document.exitBodyIsolation)
                                .help("Restore the previous camera and leave isolation")
                        }
                        if document.canRestoreCanvasParts {
                            Button("Restore Hidden Parts", systemImage: "eye", action: document.restoreCanvasParts)
                                .help("Restore parts hidden from this viewport")
                        }
                    }
                    .viewportCard(padding: 6)
                    .padding(.leading, 12).padding(.top, comparison == nil ? 58 : 86)
                }
            }
            .overlay(alignment: .top) {
                if !focusMode && !studio && comparison == nil && activeSection == nil {
                    if document.editingGear != nil, document.preview != nil, document.confirmation == nil {
                        ReviewGeometryPicker(title: "Compare gear", document: document)
                            .fixedSize().viewportCard(padding: 5, radius: 9).padding(.top, 12)
                    } else if document.showsComponentSelection, let id = document.activeComponentID,
                              !document.showsBodyIsolation && !document.canRestoreCanvasParts {
                        CameraObserver(camera: viewportCamera) { camera in
                            componentActions(id: id, camera: camera, size: geometry.size, bodies: bodies)
                        }
                    }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let source = sourceVisit?.source {
                    projectionSourceBanner(source).padding(12)
                } else if solidPreview {
                    sketchSolidPreviewBanner.padding(12)
                } else if let prompt {
                    pickPrompt(prompt.message, icon: prompt.icon, tint: prompt.tint)
                        .solidViewportFrame { pickPromptFrame = $0 }
                        .padding(12)
                } else if componentHandles {
                    componentPlacementKeyboardHint.padding(12)
                } else if let partActions {
                    selectedPartControls(partActions)
                        .solidViewportFrame { partActionsFrame = $0 }
                        .padding(.horizontal, 12)
                        .padding(.trailing, collapsedTrail ? max(38, featureTrailFrame.width) + 6 : 0)
                        .padding(.bottom, showsTrail && showHistory ? trailHeight + 18 : 12)
                }
            }
            .overlay(alignment: .topLeading) {
                if let dimensionDraft {
                    InlineSolidDimensionEditor(document: document, draft: dimensionDraft, style: style)
                        .id(dimensionDraft.id).padding(.leading, 12).padding(.top, max(controlsTopInset, toolStripHeight + 20))
                } else if !drivingDimensions.isEmpty && document.selectedFaceEdit == nil {
                    InlineSolidDimensionReadout(document: document, dimensions: drivingDimensions, style: style)
                        .padding(.leading, 12).padding(.top, max(controlsTopInset, toolStripHeight + 20))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if showsTrail {
                    featureRail(trail, showHistory: showHistory, maxWidth: min(availableTrailWidth, 480))
                        .disabled(dimensionDraft != nil)
                        .solidViewportFrame { featureTrailFrame = $0 }
                        .padding(12)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                TimelineBuildStoryOverlay(controller: document.timelineBuildStory, evaluationID: document.part.evaluationID,
                                          available: document.canInspectTimelineChange, unit: document.unit, style: style)
                    .padding(.horizontal, 12).padding(.bottom, max(12, bottomControlsHeight + 20))
            }
            .onChange(of: sectionTools.fitRequest) {
                if let activeSection, let focusedSlice { fitSectionCut(focusedSlice, plane: activeSection, size: geometry.size) }
            }
            .coordinateSpace(name: "Solid viewport")
        }
        .onChange(of: document.componentPlacementDraft?.id) { _, _ in componentHandleSelection = nil }
        .onChange(of: refinementEnabled) { _, enabled in if !enabled && !activeRefinements.isEmpty { activeRefinements = [:] } }
        .task(id: request) { guard let request, let activeSection else { return }; await sample(request, plane: activeSection, bodies: sampledBodies) }
        .task(id: sectionTools.alignment) {
            guard let pick = sectionTools.alignment, section != nil, !exploded else { return }
            do {
                if let aligned = try await document.sectionAligned(to: pick), !Task.isCancelled,
                   sectionTools.alignment == pick, section != nil, !document.isShowingExplodedView { section = aligned }
            } catch {
                if !Task.isCancelled, sectionTools.alignment == pick { sectionTools.alignmentError = error.localizedDescription }
            }
            if !Task.isCancelled, sectionTools.alignment == pick { sectionTools.alignment = nil }
        }
        .onChange(of: exploded || section == nil) { _, reset in
            if reset { sectionTools.alignment = nil; sectionTools.alignmentError = nil }
        }
        .onChange(of: result?.geometry?.id) { _, id in if id != nil && focusedSlice == nil && document.sectionFocus != nil { document.sectionFocus = nil } }
        .task(id: blueprintRequests) { await buildBlueprintAnchors(annotations) }
        .onChange(of: document.part.package.manifest.documentId) { blueprintPins.removeAll() }
    }

    @ViewBuilder
    private func handleOverlays(camera: Camera, size: CGSize, componentHandles: Bool, inspectingSketchGeometry: Bool) -> some View {
        if let handles = document.solidViewport?.rotationHandles(camera: camera, size: size) {
            let focused = componentHandleSelection.flatMap { $0.rotating ? $0.axis : nil }
            let active = componentHandles ? document.componentRotationAxis : document.directBodyRotationActiveAxis
            BodyRotationHandleOverlay(handles: handles,
                                      activeAxis: active.flatMap(BodyPlacementHandles.Axis.init(rawValue:)) ?? (componentHandles ? focused : nil),
                                      activeAngle: componentHandles ? document.componentRotationAngle : document.directBodyRotationAngle)
        }
        if let handles = document.solidViewport?.placementHandles(camera: camera, size: size) {
            let focused = componentHandleSelection.flatMap { $0.rotating ? nil : $0.axis }
            let active = componentHandles ? document.componentTranslationAxis : document.directBodyPlacementActiveAxis
            BodyPlacementHandleOverlay(handles: handles,
                                       activeAxis: active.flatMap(BodyPlacementHandles.Axis.init(rawValue:)) ?? (componentHandles ? focused : nil))
        }
        if !inspectingSketchGeometry,
           let handles = document.solidViewport?.extrusionDepthHandles(camera: camera, size: size) {
            ExtrusionDepthHandleOverlay(handles: handles, activeField: document.activeExtrusionDepthField, unit: document.unit)
        }
    }

    private var componentPlacementKeyboardHint: some View {
        let instruction: String
        if let selection = componentHandleSelection {
            let action = selection.rotating ? "Rotate" : "Move"
            let unit = selection.rotating ? "°" : " mm"
            instruction = "\(action) \(selection.axis.label) · Arrow keys 1\(unit) · Shift 10\(unit)"
        } else {
            instruction = "Click viewport, then X/Y/Z to move or Shift-X/Y/Z to rotate"
        }
        return Text(instruction).font(.caption).lineLimit(2)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .allowsHitTesting(false).accessibilityIdentifier("component-placement-viewport-shortcuts")
    }

    @ViewBuilder private func selectedPartControls(_ target: SceneDocument.CanvasPartTarget) -> some View {
        if let tools = document.canvasFaceTools(for: target) {
            FaceToolShelf(document: document, tools: tools, style: style)
        } else {
            partControls(target)
        }
    }

    private func partControls(_ target: SceneDocument.CanvasPartTarget) -> some View {
        let actions = target.actions.filter { $0 != .deleteBaseFeature }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                selectedPartLabel(target.bodyName).frame(maxWidth: 160)
                ForEach(actions, id: \.self) { partActionButton($0, target: target).fixedSize() }
            }.fixedSize()
            HStack(spacing: 8) {
                selectedPartLabel(target.bodyName).frame(maxWidth: 110)
                ForEach(actions, id: \.self) { partActionButton($0, target: target, iconOnly: true) }
            }.fixedSize()
            Menu {
                ForEach(actions, id: \.self) { partActionButton($0, target: target) }
            } label: { selectedPartLabel(target.bodyName) }
            .accessibilityLabel("Part actions for \(target.bodyName)")
        }
        .controlSize(.small).viewportCard(padding: 6)
    }

    private func selectedPartLabel(_ name: String) -> some View {
        Label(name, systemImage: "cube").font(.caption.weight(.semibold)).lineLimit(1).help(name)
    }

    private func partActionButton(_ action: SceneDocument.CanvasPartAction, target: SceneDocument.CanvasPartTarget,
                                  iconOnly: Bool = false) -> some View {
        Button { document.runCanvasPartAction(action, on: target) } label: {
            if iconOnly { Label(action.title, systemImage: action.icon).labelStyle(.iconOnly) }
            else { Label(action.title, systemImage: action.icon) }
        }.help(action.title)
    }

    private func projectionSourceBanner(_ source: SceneDocument.SketchProjectionSource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Projection Source", systemImage: "link").font(.subheadline.weight(.semibold)).foregroundStyle(style.linear)
            Text(document.projectedEdgeLabel(source.pick.version, key: source.pick.key)).font(.callout)
            Text(source.featureName).font(.caption).foregroundStyle(.secondary)
            Button("Back to Sketch", systemImage: "arrow.uturn.backward", action: document.returnToProjectingSketch)
        }.viewportCard(padding: 10)
    }

    private var sketchSolidPreviewBanner: some View {
        let current = document.sketchSolidPreviewIsCurrent
        let title: LocalizedStringKey = current ? "Proposed Solid" : "Previous Solid Preview"
        return VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: current ? "cube" : "clock.arrow.circlepath")
                .font(.subheadline.weight(.semibold)).foregroundStyle(current ? style.linear : style.secondary)
            Button("Back to Sketch", systemImage: "arrow.uturn.backward", action: document.toggleSketchSolidPreview)
        }.viewportCard(padding: 10)
    }

    private func componentActions(id: CADID, camera: Camera, size: CGSize, bodies: [EvaluatedBody]) -> some View {
        let name = document.componentRows.first(where: { $0.id == id })?.name ?? "Component"
        let title = document.url?.deletingPathExtension().lastPathComponent ?? "Assembly"
        let matrix = camera.matrix(aspect: Float(size.width / max(size.height, 1)), relativeTo: camera.center)
        let points = bodies.filter { document.componentOwner(ofBody: $0.id) == id }.compactMap { body in
            let bounds = body.scene.properties
            return camera.screenPoint((bounds.minimum + bounds.maximum) / 2, matrix: matrix, size: size)
        }
        let center = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        let count = CGFloat(max(1, points.count))
        let anchor = CGPoint(x: center.x / count, y: center.y / count)
        let x = max(160, min(size.width - 160, anchor.x + (size.width > 700 ? 135 : 0)))
        let y = max(size.width < 600 ? 125 : 78, min(size.height - 110, anchor.y - 130))
        return ZStack(alignment: .topLeading) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.secondary)
                Text(name).fontWeight(.medium)
            }.lineLimit(1).padding(16).padding(.trailing, 96).allowsHitTesting(false)
            if anchor.y > y + 25 && CGRect(origin: .zero, size: size).contains(anchor) {
                Path { line in
                    line.move(to: CGPoint(x: max(x - 112, min(x + 112, anchor.x + 38)), y: y + 16))
                    line.addLine(to: anchor)
                }.stroke(style.ink.opacity(0.72), lineWidth: 1).allowsHitTesting(false)
                Circle().fill(style.linear).frame(width: 6, height: 6).position(anchor).allowsHitTesting(false)
            }
            HStack(spacing: 14) {
                Button("Isolate", systemImage: "scope") { document.isolateComponent(id) }.disabled(!document.canIsolateComponent(id))
                Button("Zoom To", systemImage: "viewfinder", action: document.zoomToActiveComponent).disabled(points.isEmpty)
                Button("Measure", systemImage: "ruler", action: document.measure)
                Menu {
                    Button("Move Component…") { document.beginComponentPlacement(id) }.disabled(!document.canBeginComponentPlacement(id))
                    Button("Hide Component") { document.setComponentVisible(false, for: id) }.disabled(!document.canManageComponents)
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .fixedSize().accessibilityLabel("Component actions")
            }
            .buttonStyle(.plain).font(.callout).fixedSize().padding(.horizontal, 12).padding(.vertical, 9)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).stroke(.primary.opacity(0.18)) }
            .position(x: x, y: y)
        }
    }

    private var savedViewsButton: some View {
        Button("Saved Views", systemImage: "bookmark") { document.showSavedCameraViews() }
            .disabled(!document.canManageSavedCameraViews)
            .popover(isPresented: $document.showsSavedCameraViews, arrowEdge: .top) { SavedCameraViews(document: document) }
    }

    private func toggleLabel(_ title: String, systemImage: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Label(title, systemImage: systemImage)
            if active { Image(systemName: "checkmark").font(.caption2.weight(.semibold)).accessibilityHidden(true) }
        }
        .foregroundStyle(active ? style.linear : Color.primary)
    }

    private var activePickPrompt: (message: String, icon: String, tint: Color)? {
        if let picking = document.componentAlignmentPicking, split == nil, section == nil {
            let reference: String = switch picking.kind {
            case .face: "a planar face"
            case .edge: "a straight edge"
            case .point: "a corner point"
            }
            let component = picking.choosingSource ? "the source component" : "a destination component"
            return ("Pick \(reference) on \(component).", "cursorarrow", picking.choosingSource ? style.linear : style.count)
        }
        if let prompt = document.patternCenterPickPrompt { return (prompt, "scope", style.count) }
        if let plane = document.vertexPlane, !plane.ready { return (plane.focus.prompt, "scope", style.count) }
        if document.isPickingProfileContour { return ("Click an outline to toggle its contour. Choose Done Picking to finish.", "cursorarrow", style.linear) }
        if document.isPickingRevolveAxisEdge { return ("Click a straight edge in the profile plane.", "cursorarrow", style.count) }
        if let index = document.sweepPathReplacementIndex {
            return ("Click an unused path curve to replace route segment \(index + 1).", "cursorarrow", style.count)
        }
        if let reference = document.threadReferencePick {
            let prompt = reference == .wall ? "Click a cylindrical shaft or bore wall." : "Click a circular end rim of the selected wall."
            return (prompt, "cursorarrow", style.count)
        }
        if document.isPickingDraftWalls { return ("Click a wall to toggle it. Choose Done Picking Walls to finish.", "cursorarrow", style.linear) }
        if let scope = document.finishFaceEdgeScope {
            let prompt = scope == .outer ? "Pick a planar face to add its outer perimeter." : "Pick a planar face to add its perimeter and hole rims."
            return (prompt, "cursorarrow", style.linear)
        }
        if document.isPickingModelPlaneFace, let command = document.command {
            let prompt = if let alignment = document.alignmentReferencePickPrompt { alignment }
                else if command.kind == .shell { "Click the start or end cap to open." }
                else if command.kind == .draft { "Click the planar face that stays fixed." }
                else if command.kind == .chamfer { "Click a planar face shared by the selected edges." }
                else if command.isToFace { "Click a planar end face." }
                else { "Click a planar face to define the \(command.kind.solidPlaneTitle.lowercased())." }
            return (prompt, "cursorarrow", style.linear)
        }
        if document.isPickingHoleOmissions { return ("Click a hole center to omit or restore it. Choose Done Picking to finish.", "scope", style.count) }
        if let pick = document.holePatternPick { return (pick.prompt, "scope", style.count) }
        if document.isPickingBooleanTools { return ("Click a body to include or remove it. Choose Done Picking to finish.", "cursorarrow", style.count) }
        if document.isPickingProfileCutTargets { return ("Click bodies to add or remove cut targets. Choose Done Picking to finish.", "cursorarrow", style.linear) }
        if document.isPickingHoleStock || document.isPickingSketchHoleStock {
            return ("Click bodies to add or remove stock. Choose Done Picking to finish.", "cursorarrow", style.linear)
        }
        if document.isPickingProfileJoinTargets {
            return ("Click stock to include or remove it. Choose the primary body in the inspector.", "cursorarrow", style.count)
        }
        if let role = document.bodyPickRole {
            if document.command?.kind == .matchingNut { return ("Click an original Lead Screw body.", "cursorarrow", style.linear) }
            let name = document.command?.bodyRoleTitle(role) ?? role.rawValue
            return ("Click a visible body for the \(name.lowercased()).", "cursorarrow", role == .target ? style.linear : style.count)
        }
        if let outline = document.viewportLoftSectionOutline, let command = document.command {
            return ("Section \(command.loftSectionIndex + 1) sketch outline", "scope", outline.invalid ? style.invalid : style.linear)
        }
        if document.showsModelInputs, let command = document.command, command.kind == .loft {
            return ("Pick a sketch for Section \(command.loftSectionIndex + 1).", "cursorarrow", style.linear)
        }
        if document.showsModelInputs, let command = document.command, command.kind == .sweep {
            let isSection = command.sweep.picking == .section
            return (isSection ? "Pick a circle, rectangle, rounded rectangle or convex polygon section." : "Pick the first path segment at the section center.",
                    "cursorarrow", isSection ? style.linear : style.count)
        }
        return nil
    }

    private var dimensionTopClearance: CGFloat { max(98, sectionControlsFrame.maxY + 8) }

    private func dimensionScope(_ bodies: [EvaluatedBody]) -> String {
        guard bodies.count == 1, let body = bodies.first else { return "\(bodies.count) visible bodies" }
        return BodyDisplayNames(document.displayPart.package.manifest.bodies).label(for: body.id)
    }

    @ViewBuilder private func dimensionControls(_ dimensions: BlueprintDimensions?, split: Double, sectionActive: Bool,
                                                viewport: CGSize) -> some View {
        let active = showBlueprintDimensions && !sectionActive
        Button { showBlueprintDimensions.toggle() } label: { toggleLabel("Dimensions", systemImage: "ruler", active: active) }
            .accessibilityAddTraits(active ? .isSelected : [])
            .help(sectionActive ? "Close Section to see Blueprint dimensions."
                  : showBlueprintDimensions ? "Hide overall Blueprint dimensions." : "Show overall Blueprint dimensions.")
            .disabled(sectionActive || (dimensions == nil && !showBlueprintDimensions))
        if showBlueprintDimensions, let dimensions {
            let region = dimensionFitRegion(split: split, viewport: viewport)
            Button {
                if let region { document.fitBlueprintDimensions(dimensions, viewport: viewport, region: region) }
            } label: { Label("Fit", systemImage: "viewfinder") }
            .accessibilityLabel("Fit Dimensions in Blueprint")
            .help(region == nil ? "Widen the Blueprint pane to fit the model." : "Frame the dimensioned geometry in Blueprint.")
            .disabled(region == nil)
        }
    }

    private func dimensionFitRegion(split: Double, viewport: CGSize) -> CGRect? {
        let pixelWidth = Int((viewport.width * displayScale).rounded()), pixelHeight = Int((viewport.height * displayScale).rounded())
        guard pixelHeight > 0,
              let pane = ViewportDivider(split, drawableWidth: pixelWidth)?.pane(in: CGRect(origin: .zero, size: viewport), blueprint: true) else { return nil }
        let top = dimensionTopClearance + 20, width = pane.width - 82, height = pane.maxY - top - 108
        return width >= 52 && height >= 52 ? CGRect(x: pane.minX + 32, y: top, width: width, height: height) : nil
    }

    private func fitSectionCut(_ slice: ViewportSectionGeometry.Slice, plane: ViewportSection, size: CGSize) {
        let viewport = CGRect(origin: .zero, size: size), pixelWidth = Int((size.width * displayScale).rounded())
        let pane = ViewportDivider(split, drawableWidth: pixelWidth)?.pane(in: viewport, blueprint: true) ?? viewport
        document.fitSectionCut(slice, plane: plane, viewport: size,
                               region: ViewportSection.framingRegion(in: pane, avoiding: sectionControlsFrame))
    }

    private enum BlueprintAnchors: Sendable {
        case hole(BlueprintHoleCallout), face(BlueprintFaceCallout), diameter(BlueprintDiameterCallout)
    }

    private enum BlueprintFeature: Sendable {
        case hole(BlueprintHoleCallout.Source)
        case face(BlueprintFaceCallout.Source)
        case diameter(BlueprintDiameterSelection)

        var meshes: [UUID] {
            switch self {
            case .hole(let source): source.meshes
            case .face(let source): source.meshes
            case .diameter(let selection): [selection.body.scene.mesh.id]
            }
        }

        func makeAnchors(using geometry: GeometryService) async throws -> BlueprintAnchors? {
            switch self {
            case .hole(let source): return try await source.verify(using: geometry).map(BlueprintAnchors.hole)
            case .face(let source): return try await source.verify(using: geometry).map(BlueprintAnchors.face)
            case .diameter(let selection): return await selection.callout(using: geometry).map(BlueprintAnchors.diameter)
            }
        }
    }

    private func blueprintAnnotation(in bodies: [EvaluatedBody]) -> BlueprintAnnotation? {
        if !document.editing, document.picks.count == 1, let pick = document.picks.first,
           let body = bodies.first(where: { $0.version == pick.version }),
           let selection = BlueprintDiameterSelection(pick: pick, body: body),
           selection.isShown(withTangentEdges: document.viewportShowsTangentEdges) {
            return diameterAnnotation(selection)
        }

        if let command = document.command, let preview = document.preview,
           document.confirmation == nil, document.showsUncommittedGeometry {
            // A rejected edit can leave an earlier preview and its parameters on screen.
            return featureAnnotation(command.id, in: preview.result, bodies: bodies)
        }
        guard !document.editing, let selected = document.selectedFeature else { return nil }
        return featureAnnotation(selected, in: document.part, bodies: bodies)
    }

    private func diameterAnnotation(_ selection: BlueprintDiameterSelection) -> BlueprintAnnotation {
        BlueprintAnnotation(source: .diameter(selection.body.version, selection.source, selection.ordinal),
                            feature: .diameter(selection))
    }

    private func featureAnnotation(_ id: CADID, in part: PartEvaluation, bodies: [EvaluatedBody]) -> BlueprintAnnotation? {
        guard part.states[id] == .valid,
              let feature = part.package.manifest.features.first(where: { $0.id == id }) else { return nil }
        if let parameters = part.drawingHoleParameters(for: feature) {
            let targets = feature.repeatSourceID == nil ? feature.holeTargets : feature.repeatTargets
            let versions = targets.map { BodyVersion($0.bodyId, id) }
            guard let source = BlueprintHoleCallout.Source(hole: parameters, from: versions, bodies: bodies, in: part,
                                                           includesExistingSeed: feature.repeatSourceID != nil) else { return nil }
            return BlueprintAnnotation(source: .feature(id), feature: .hole(source))
        }
        guard let source = BlueprintFaceCallout.Source(feature: feature, bodies: bodies, in: part) else { return nil }
        return BlueprintAnnotation(source: .feature(id), feature: .face(source))
    }

    private func blueprintAnnotations(selected: BlueprintAnnotation?, in bodies: [EvaluatedBody]) -> [BlueprintAnnotation] {
        var annotations = selected.map { [$0] } ?? []
        guard !document.editing else { return annotations }
        var seen = Set(annotations.map(\.request))
        for pin in blueprintPins {
            let resolved: BlueprintAnnotation?
            switch pin.source {
            case .feature(let id):
                resolved = featureAnnotation(id, in: document.part, bodies: bodies)
            case .diameter(let reference):
                resolved = reference.resolve(in: bodies).flatMap { selection in
                    selection.isShown(withTangentEdges: document.viewportShowsTangentEdges) ? diameterAnnotation(selection) : nil
                }
            }
            if let resolved, seen.insert(resolved.request).inserted { annotations.append(resolved) }
        }
        return annotations
    }

    private func buildBlueprintAnchors(_ annotations: [BlueprintAnnotation]) async {
        guard !Task.isCancelled else { return }
        let requests = Set(annotations.map(\.request))
        let cached = blueprintResults.filter { requests.contains($0.key) }
        let pending = annotations.filter { cached[$0.request] == nil }
        blueprintResults = cached
        guard !pending.isEmpty else { return }
        let geometry = document.geometry
        let worker = Task.detached(priority: .userInitiated) {
            var results: [BlueprintRequest: BlueprintResult] = [:]
            for annotation in pending {
                if Task.isCancelled { break }
                let anchors = try? await annotation.feature.makeAnchors(using: geometry)
                results[annotation.request] = BlueprintResult(anchors: anchors)
            }
            return results
        }
        let results = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        if !Task.isCancelled { blueprintResults = cached.merging(results) { _, new in new } }
    }

    private func pin(for annotation: BlueprintAnnotation) -> BlueprintPin? {
        guard blueprintResults[annotation.request]?.anchors != nil else { return nil }
        switch annotation.source {
        case .feature(let id):
            guard let feature = document.part.package.manifest.features.first(where: { $0.id == id }) else { return nil }
            return BlueprintPin(source: .feature(id), title: feature.name)
        case .diameter(let body, let source, let ordinal):
            guard case .diameter(let selection) = annotation.feature else { return nil }
            let name = document.bodyDisplayNames.label(for: body.bodyId)
            return BlueprintPin(source: .diameter(BlueprintDiameterReference(selection)),
                                title: String(localized: "\(name) · \(source.rawValue) \(ordinal)"))
        }
    }

    private func blueprintPinControls(current: BlueprintPin?) -> some View {
        let isPinned = current.map { pin in blueprintPins.contains { $0.id == pin.id } } ?? false
        return Menu {
            Button(isPinned ? "Unpin Selected Callout" : "Pin Selected Callout") {
                guard let current else { return }
                if isPinned { blueprintPins.removeAll { $0.id == current.id } }
                else { blueprintPins.append(current) }
            }
            .disabled(current == nil)
            if !blueprintPins.isEmpty {
                Menu("Remove Pin") {
                    ForEach(blueprintPins) { pin in
                        Button(pin.title) { blueprintPins.removeAll { $0.id == pin.id } }
                    }
                }
                Button("Clear Callout Pins") { blueprintPins.removeAll() }
            }
        } label: {
            Label("Callouts", systemImage: blueprintPins.isEmpty ? "pin" : "pin.fill")
                .foregroundStyle(blueprintPins.isEmpty ? Color.primary : style.linear)
        }
        .help("Select a feature or round subshape to pin its Blueprint callout.")
    }

    private func blueprintLabel(_ feature: BlueprintFeature, anchors: BlueprintAnchors,
                                bodies: [EvaluatedBody]) -> BlueprintCalloutLabel? {
        let unit = document.unit
        switch feature {
        case .hole:
            if case .hole(let callout) = anchors {
                return BlueprintCalloutLabel(tint: style.linear) { projection in
                    callout.label(in: projection, bodies: bodies, unit: unit)
                }
            }
        case .face:
            if case .face(let callout) = anchors {
                return BlueprintCalloutLabel(tint: callout.usesAngle ? style.count : style.linear) { projection in
                    callout.label(in: projection, bodies: bodies, unit: unit)
                }
            }
        case .diameter(let selection):
            if case .diameter(let callout) = anchors {
                let value = Dimensions.format(callout.diameter, unit: unit)
                return BlueprintCalloutLabel(tint: style.linear, lines: [String(localized: "Ø\(value) \(unit.rawValue)")]) { projection in
                    callout.visiblePoint(in: projection, on: selection.body.version, bodies: bodies)
                }
            }
        }
        return nil
    }

    private func sample(_ request: SectionRequest, plane: ViewportSection, bodies: [EvaluatedBody]) async {
        do {
            if !bodies.isEmpty { try await Task.sleep(for: .milliseconds(45)) }
            var surfaces: [ViewportSectionGeometry.Slice] = []
            for body in bodies {
                if let surface = try await document.geometry.section(of: body.scene.solid,
                                                                     origin: plane.sampleOrigin(in: body.scene.properties),
                                                                     normal: plane.normal) {
                    surfaces.append(.init(body: body.version, surface: surface))
                }
            }
            try Task.checkCancellation()
            sectionTools.result = SectionResult(request: request, geometry: ViewportSectionGeometry(surfaces: surfaces))
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { sectionTools.result = SectionResult(request: request, error: error.localizedDescription) }
        }
    }

    private func lensLabel(_ title: String) -> some View {
        Text(title).font(.caption.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 4)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
    }

    private func guideCanvas(section: ViewportSection?,
                             draw: @escaping (Camera, inout GraphicsContext, CGSize, simd_float4x4, CGRect, ViewportSection?,
                                              (SIMD3<Double>) -> CGPoint?) -> Void) -> some View {
        CameraObserver(camera: viewportCamera) { camera in
            ViewportGuideCanvas(camera: camera, split: split, section: section) { canvas, size, matrix, pane, section in
                var context = canvas; context.clip(to: Path(pane))
                draw(camera, &context, size, matrix, pane, section) { world in
                    guard section?.retains(world, relativeTo: .zero) != false,
                          let point = camera.screenPoint(world, matrix: matrix, size: size), pane.contains(point) else { return nil }
                    return point
                }
            }
        }
    }

    private func strokeHalo(_ path: Path, tint: Color, width: CGFloat = 1.5, halo: CGFloat = 3,
                            haloOpacity: Double = 1, dash: [CGFloat] = [], in context: inout GraphicsContext) {
        context.stroke(path, with: .color(style.paper.opacity(haloOpacity)), lineWidth: halo)
        context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: width, dash: dash))
    }

    private func strokeDot(at point: CGPoint, radius: CGFloat, fill: Color, stroke: Color,
                           lineWidth: CGFloat = 1.5, in context: inout GraphicsContext) {
        let dot = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
        context.fill(dot, with: .color(fill)); context.stroke(dot, with: .color(stroke), lineWidth: lineWidth)
    }

    private func strokeCrosshair(at point: CGPoint, radius: CGFloat, arm: CGFloat, filled: Bool,
                                 haloWidth: CGFloat, tint: Color, in context: inout GraphicsContext) {
        let circle = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
        if filled { context.fill(circle, with: .color(style.paper)) }
        var marker = circle
        marker.move(to: CGPoint(x: point.x - arm, y: point.y)); marker.addLine(to: CGPoint(x: point.x + arm, y: point.y))
        marker.move(to: CGPoint(x: point.x, y: point.y - arm)); marker.addLine(to: CGPoint(x: point.x, y: point.y + arm))
        strokeHalo(marker, tint: tint, halo: haloWidth, in: &context)
    }

    private func drawPill(_ title: String, font: Font, tint: Color, opacity: Double = 1,
                          in rect: CGRect, pane: CGRect, context: inout GraphicsContext) {
        guard pane.contains(rect) else { return }
        let label = context.resolve(Text(title).font(font).foregroundStyle(tint))
        context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(style.paper.opacity(opacity)))
        context.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
    }

    private func holeSelectionOverlay(_ callout: BlueprintHoleCallout) -> some View {
        guideCanvas(section: nil) { camera, context, _, _, pane, _, project in
            let eye = SIMD3<Double>(camera.eyeDirection)
            for rims in callout.selectionRims where simd_dot(rims.outward, eye) > 0.05 {
                var outline = Path()
                for edge in rims.edges {
                    rims.mesh.forEachDisplaySegment(of: edge) { a, b in
                        guard let start = project(a + rims.mesh.origin), let end = project(b + rims.mesh.origin) else { return }
                        outline.move(to: start); outline.addLine(to: end)
                    }
                }
                strokeHalo(outline, tint: style.linear, width: 2, halo: 4, haloOpacity: 0.9, in: &context)
                if let center = rims.pitchCenter, let first = rims.centers.first, rims.centers.count > 1 {
                    let x = first - center, y = simd_cross(rims.outward, x)
                    var circle = Path(), connected = false
                    for i in 0...96 {
                        let angle = Double(i) * .pi / 48
                        guard let point = project(center + x * cos(angle) + y * sin(angle)) else { connected = false; continue }
                        if connected { circle.addLine(to: point) } else { circle.move(to: point) }
                        connected = true
                    }
                    context.stroke(circle, with: .color(style.count), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                    if let point = project(center) { strokeCrosshair(at: point, radius: 4, arm: 8, filled: true, haloWidth: 3, tint: style.count, in: &context) }
                }
                if let seed = rims.seed, let point = project(seed) {
                    strokeCrosshair(at: point, radius: 3, arm: 6, filled: true, haloWidth: 3, tint: style.count, in: &context)
                    if rims.centers.count > 1 {
                        drawPill("Seed · \(rims.centers.count)×", font: .caption.monospaced().bold(), tint: style.count,
                                 in: CGRect(x: point.x + 12, y: point.y - 11, width: 88, height: 22), pane: pane, context: &context)
                    }
                }
            }
        }.allowsHitTesting(false)
    }

    private func centroidMarker(at location: SIMD3<Double>, section: ViewportSection,
                                axes: SectionMoments.PrincipalAxes?, reticle: Bool) -> some View {
        CameraObserver(camera: viewportCamera) { camera in
            ViewportGuideCanvas(camera: camera, split: split, section: section) { canvas, size, matrix, pane, plane in
                guard plane != nil, let point = camera.screenPoint(location, matrix: matrix, size: size),
                      pane.contains(point) else { return }
                var context = canvas; context.clip(to: Path(pane))
                context.withCGContext { cg in
                    if let axes {
                        SectionMarker.drawAxes(axes, in: cg, at: point, center: location, camera: camera, matrix: matrix,
                                               size: size, scale: 1, yUp: false, hasReticle: reticle)
                    }
                    if reticle { SectionMarker.draw(in: cg, at: point, scale: 1) }
                }
            }
        }
    }

    private func pointGuide(at location: SIMD3<Double>, title: String, section: ViewportSection?) -> some View {
        guideCanvas(section: section) { _, context, size, _, pane, _, project in
            guard let point = project(location) else { return }
            strokeCrosshair(at: point, radius: 6, arm: 9, filled: true, haloWidth: 3.5, tint: style.count, in: &context)
            let font = Font.caption.weight(.semibold), labelSize = context.resolve(Text(title).font(font)).measure(in: size)
            let w = labelSize.width + 10, h = labelSize.height + 6
            let x = point.x + 12 + w < pane.maxX ? point.x + 12 : point.x - w - 12
            drawPill(title, font: font, tint: style.count, opacity: 0.96,
                     in: CGRect(x: x, y: point.y - h / 2, width: w, height: h), pane: pane, context: &context)
        }
    }

    private func pointPatternGuide(seed: SIMD3<Double>, copies: [SIMD3<Double>], section: ViewportSection?) -> some View {
        guideCanvas(section: section) { _, context, _, _, pane, _, project in
            let points = ([seed] + copies).map(project)
            var reserved = points.compactMap { $0.map { CGRect(x: $0.x - 9, y: $0.y - 9, width: 18, height: 18) } }
            for (index, point) in points.enumerated() {
                guard let point else { continue }
                let width: CGFloat = index < 9 ? 18 : index < 99 ? 24 : 32
                let label = CGRect(x: point.x - width / 2, y: point.y - 29, width: width, height: 16)
                for box in [label, label.offsetBy(dx: 0, dy: 42)] {
                    guard pane.contains(box), !reserved.contains(where: { $0.intersects(box) }) else { continue }
                    drawPill(String(index + 1), font: .caption2.bold(), tint: index == 0 ? style.count : style.linear,
                             in: box, pane: pane, context: &context)
                    reserved.append(box.insetBy(dx: -2, dy: -2)); break
                }
            }
            for point in points.dropFirst().compactMap({ $0 }) {
                strokeCrosshair(at: point, radius: 4, arm: 6, filled: false, haloWidth: 3, tint: style.linear, in: &context)
            }
            if let point = points[0] { strokeCrosshair(at: point, radius: 7, arm: 10, filled: true, haloWidth: 4, tint: style.count, in: &context) }
        }
    }

    private func pathPatternGuide(_ guide: PathPatternGuide, section: ViewportSection?) -> some View {
        let points = patternStations?.guide == guide ? patternStations?.points ?? [] : []
        return guideCanvas(section: section) { _, context, _, _, pane, _, project in
            for (index, world) in points.enumerated().reversed() {
                guard let p = project(world) else { continue }
                if index == 0 {
                    strokeCrosshair(at: p, radius: 6, arm: 9, filled: true, haloWidth: 4, tint: style.count, in: &context)
                } else if guide.parameters.omittedInstances.contains(index + 1) {
                    var cross = Path()
                    for sign: CGFloat in [-1, 1] {
                        cross.move(to: CGPoint(x: p.x - 4, y: p.y - sign * 4)); cross.addLine(to: CGPoint(x: p.x + 4, y: p.y + sign * 4))
                    }
                    strokeHalo(cross, tint: style.secondary, width: 2, halo: 4, in: &context)
                } else {
                    strokeDot(at: p, radius: 3, fill: style.linear, stroke: style.paper, lineWidth: 1, in: &context)
                }
                if index < 2 && (index == 0 || project(points[0]).map({ hypot($0.x - p.x, $0.y - p.y) > 26 }) != false) {
                    drawPill("\(index + 1)", font: .caption2.bold(), tint: index == 0 ? style.count : style.linear,
                             in: CGRect(x: p.x - 9, y: p.y - 28, width: 18, height: 16), pane: pane, context: &context)
                }
            }
        }.task(id: guide) {
            if patternStations?.guide == guide { return }
            let points = await Task.detached(priority: .userInitiated) { (try? guide.points()) ?? [] }.value
            if !Task.isCancelled { patternStations = (guide, points) }
        }
    }

    private func bodyPatternGuide(_ guide: BodyPatternGuide, section: ViewportSection?) -> some View {
        let frame = guide.frame
        return guideCanvas(section: section) { camera, context, _, _, _, _, project in
            if guide.showsOrigin, let origin = project(frame.origin) {
                if guide.showsAxes {
                    let extent = Double(camera.radius * camera.scale) * 0.22
                    for (axis, direction, tint) in [("X", frame.xDirection, style.linear), ("Y", frame.yDirection, style.count)] {
                        guard let end = project(frame.origin + direction * extent) else { continue }
                        let dx = end.x - origin.x, dy = end.y - origin.y, length = hypot(dx, dy)
                        guard length > 12 else { continue }
                        var arm = Path(); arm.move(to: origin); arm.addLine(to: end)
                        strokeHalo(arm, tint: tint, in: &context)
                        let offset = CGPoint(x: end.x + 9 * dx / length, y: end.y + 9 * dy / length)
                        context.fill(Path(roundedRect: CGRect(x: offset.x - 7, y: offset.y - 7, width: 14, height: 14),
                                          cornerRadius: 3), with: .color(style.paper))
                        context.draw(Text(axis).font(.caption2.monospaced().bold()).foregroundColor(tint), at: offset)
                    }
                }
                var diamond = Path()
                diamond.addLines([CGPoint(x: origin.x, y: origin.y - 6), CGPoint(x: origin.x + 6, y: origin.y),
                                  CGPoint(x: origin.x, y: origin.y + 6), CGPoint(x: origin.x - 6, y: origin.y)])
                diamond.closeSubpath()
                context.fill(diamond, with: .color(style.paper)); context.stroke(diamond, with: .color(style.linear), lineWidth: 1.5)
            }
            if let center = guide.center, let point = project(frame.world(center)) {
                if let rise = guide.rise, let end = project(frame.world(center) + rise * frame.normal),
                   hypot(end.x - point.x, end.y - point.y) > 14 {
                    var axis = Path(); axis.move(to: point); axis.addLine(to: end)
                    strokeHalo(axis, tint: style.linear, dash: [5, 4], in: &context)
                    strokeCrosshair(at: end, radius: 5, arm: 7, filled: false, haloWidth: 3, tint: style.linear, in: &context)
                }
                strokeCrosshair(at: point, radius: 7, arm: 10, filled: false, haloWidth: 4, tint: style.count, in: &context)
            }
        }
    }

    private func circularAlignmentGuide(_ guides: [SceneDocument.CircularAlignmentGuide], section: ViewportSection?) -> some View {
        guideCanvas(section: section) { camera, context, size, matrix, _, section, project in
            for guide in guides {
                let tint = guide.role == .moving ? style.linear : style.count, extent = guide.normal * (2 * guide.radius)
                let span = MeasurementReading.Span(first: guide.center - extent, second: guide.center + extent)
                guard let axis = span.projected(camera: camera, matrix: matrix, size: size, section: section) else { continue }
                var line = Path(); line.move(to: axis.start); line.addLine(to: axis.end)
                strokeHalo(line, tint: tint, haloOpacity: 0.9, dash: [4, 3], in: &context)
                if let center = project(guide.center) { strokeDot(at: center, radius: 3, fill: style.paper, stroke: tint, in: &context) }
                let dx = axis.end.x - axis.start.x, dy = axis.end.y - axis.start.y, length = hypot(dx, dy)
                if length > 8, axis.visibleVertices.contains(axis.end) {
                    let x = dx / length, y = dy / length
                    var arrow = Path()
                    arrow.addLines([CGPoint(x: axis.end.x - 7 * x + 3 * y, y: axis.end.y - 7 * y - 3 * x),
                                    axis.end, CGPoint(x: axis.end.x - 7 * x - 3 * y, y: axis.end.y - 7 * y + 3 * x)])
                    context.stroke(arrow, with: .color(tint), lineWidth: 1.5)
                }
            }
        }
    }

    private func thinWallGuide(_ guide: SceneDocument.ThinWallGuide, section: ViewportSection?) -> some View {
        guideCanvas(section: section) { camera, context, size, matrix, pane, _, project in
            guard let point = project(guide.center) else { return }
            let p = matrix * SIMD4<Float>(SIMD3<Float>(guide.center - camera.center), 1)
            func direction(_ vector: SIMD3<Double>) -> SIMD2<Double> {
                let d = matrix * SIMD4<Float>(SIMD3<Float>(vector), 0)
                return SIMD2(Double(d.x * p.w - p.x * d.w) * size.width, Double(p.y * d.w - d.y * p.w) * size.height)
            }
            let tangent = direction(guide.tangent), left = direction(guide.left)
            guard simd_length(tangent) > 0 else { return }
            let along = simd_normalize(tangent)
            var across = SIMD2(along.y, -along.x)
            if simd_dot(across, left) < 0 { across = -across }
            func offset(_ x: Double, _ y: Double) -> CGPoint { let d = along * x + across * y; return CGPoint(x: point.x + d.x, y: point.y + d.y) }
            var arrow = Path()
            arrow.addLines([offset(-14, 0), offset(14, 0)])
            arrow.move(to: offset(6, 5)); arrow.addLine(to: offset(14, 0)); arrow.addLine(to: offset(6, -5))
            strokeHalo(arrow, tint: style.linear, width: 2, halo: 5, in: &context)
            guard simd_dot(across, left) > 0.05 * simd_length(tangent) else { return }
            for (side, title, y) in [(ThinWallPlacement.left, "L", 16.0), (.right, "R", -16.0)] {
                let center = offset(0, y)
                drawPill(title, font: .caption2.bold(), tint: guide.placement == side ? style.count : style.ink,
                         in: CGRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16), pane: pane, context: &context)
            }
        }.allowsHitTesting(false)
    }

    private func variableFilletGuide(start: SIMD3<Double>, end: SIMD3<Double>, section: ViewportSection?) -> some View {
        guideCanvas(section: section) { _, context, size, _, pane, _, project in
            let font = Font.caption2.weight(.semibold)
            for (world, title, tint, direction) in [(start, "Start", style.linear, CGFloat(-1)), (end, "End", style.count, CGFloat(1))] {
                guard let point = project(world) else { continue }
                strokeDot(at: point, radius: 4, fill: style.paper, stroke: tint, in: &context)
                let labelSize = context.resolve(Text(title).font(font)).measure(in: size)
                let w = labelSize.width + 10, h = labelSize.height + 4
                let rect = CGRect(x: max(pane.minX, min(point.x - w / 2, pane.maxX - w)),
                                  y: point.y + direction * (h / 2 + 8) - h / 2, width: w, height: h)
                drawPill(title, font: font, tint: tint, in: rect, pane: pane, context: &context)
            }
        }
    }

    private func pickPrompt(_ message: String, icon: String, tint: Color) -> some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: icon)
        }
            .font(.caption.weight(.medium)).foregroundStyle(tint)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7)).allowsHitTesting(false)
    }

    private func divider(width: CGFloat, height: CGFloat, fraction: Double) -> some View {
        ZStack {
            Rectangle().fill(style.ink.opacity(0.34)).frame(width: 1)
            Image(systemName: "arrow.left.and.right").font(.caption.weight(.medium)).frame(width: 27, height: 24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
        }
        .frame(width: 29, height: height).contentShape(Rectangle()).position(x: width * fraction, y: height / 2)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("Solid viewport")).onChanged { value in
            if width > 0 { split = bounded(value.location.x / width) }
        })
        .accessibilityElement().accessibilityLabel("Blueprint divider")
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent shaded")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: split = bounded(fraction + 0.05)
            case .decrement: split = bounded(fraction - 0.05)
            @unknown default: break
            }
        }
    }

    private func bounded(_ fraction: Double) -> Double { min(0.9, max(0.1, fraction)) }

    private func featureRail(_ trail: [Feature], showHistory: Bool, maxWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            if showHistory, let focusedTrailFeature, let feature = trail.first(where: { $0.id == focusedTrailFeature }) {
                Text(feature.name).font(.caption.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.top, 5).accessibilityHidden(true)
            }
            HStack(spacing: 3) {
                if showHistory {
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            ForEach(trail) { feature in
                                HStack(spacing: 0) {
                                    if feature.id != trail.first?.id {
                                        Image(systemName: "chevron.right").font(.system(size: 8))
                                            .foregroundStyle(style.secondary).accessibilityHidden(true)
                                    }
                                    railNode(feature)
                                }.id(feature.id)
                            }
                        }.scrollTargetLayout()
                    }
                    .frame(height: 32).scrollIndicators(.hidden)
                    .defaultScrollAnchor(.trailing, for: .initialOffset)
                    .scrollPosition(id: $trailPosition, anchor: .trailing)
                    .onAppear { trailPosition = document.selectedFeature ?? trail.last?.id }
                    .onChange(of: document.selectedFeature) { _, id in if let id { trailPosition = id } }
                    .onChange(of: trail.last?.id) { _, id in if let id { trailPosition = id } }
                    .onChange(of: focusedTrailFeature) { _, id in if let id { trailPosition = id } }
                }
                Button { historyOverride = !showHistory } label: {
                    Image(systemName: showHistory ? "chevron.right" : "point.3.connected.trianglepath.dotted").frame(width: 28, height: 27)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showHistory ? "Collapse feature trail" : "Expand feature trail")
                .help(showHistory ? "Collapse feature trail (Tab in the viewport)" : "Expand feature trail (Tab in the viewport)")
            }
            .padding(5)
        }
        .frame(maxWidth: showHistory ? min(maxWidth, CGFloat(trail.count) * 88 + 37) : nil)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(style.ink.opacity(0.08)))
    }

    private func railNode(_ feature: Feature) -> some View {
        let selected = feature.id == document.selectedFeature, state = document.part.states[feature.id]
        let icon = switch state {
        case .failed, .blocked: "exclamationmark.triangle"
        case .suppressed: "minus.circle"
        default: feature.parameters.workspaceIcon
        }
        return Button { document.selectFeature(feature.id) } label: {
            VStack(spacing: 4) { Image(systemName: icon); Text(feature.name).lineLimit(1) }
                .font(.caption2).foregroundStyle(selected ? style.linear : style.ink).frame(width: 72, height: 32)
                .background(selected ? style.linear.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain).help("\(feature.name) · \(state?.title ?? "Pending")")
        .focused($focusedTrailFeature, equals: feature.id)
        .onHover { document.timelineBuildStory.hover(feature, in: document, entered: $0) }
        .contextMenu {
            if document.canInspectTimelineChange, !feature.outputs.isEmpty {
                Button("Compare Before and After…", systemImage: "square.split.2x1") {
                    document.timelineBuildStory.pin(feature, in: document)
                }
            }
        }
        .accessibilityLabel("\(feature.name) in feature trail, \(state?.title ?? "Pending")")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct CameraObserver<Content: View>: View {
    @ObservedObject var camera: ViewportCamera
    @ViewBuilder let content: (Camera) -> Content
    var body: some View { content(camera.value) }
}

private struct ViewportDetailRefiner: View {
    private struct RefinementRequest: Equatable {
        let detail: ViewportDetailCache.Request
        let camera: Camera?
    }

    @ObservedObject var viewportCamera: ViewportCamera
    let geometry: GeometryService
    let bodies: [EvaluatedBody]
    let enabled: Bool
    let canRefine: Bool
    let size: CGSize
    @Binding var activeRefinements: [UUID: DisplayMesh]
    @State private var cache = ViewportDetailCache()
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let width = (size.width * displayScale).rounded(), height = (size.height * displayScale).rounded()
        let density = width > 0 && height > 0
            ? viewportCamera.value.orthographicPointsPerMillimeter(in: CGSize(width: width, height: height), aspect: Float(width / height)) : 0
        let detail = ViewportDetailCache.request(for: bodies, enabled: enabled, canRefine: canRefine, pixelsPerMillimeter: density)
        // Keep a cached mesh through small zoom changes around the first request threshold.
        let shouldShow = detail.active && density >= 10
        Color.clear
            .onChange(of: shouldShow) { _, shown in sync(shown ? cache.meshes : [:]) }
            .task(id: RefinementRequest(detail: detail, camera: detail.level == nil ? nil : viewportCamera.value)) {
                guard !Task.isCancelled else { return }
                if !cache.meshes.keys.allSatisfy(detail.sources.contains) || !detail.active {
                    cache.retain(sources: detail.sources)
                    sync(shouldShow ? cache.meshes : [:])
                }
                guard let level = detail.level else { return }
                do {
                    try await Task.sleep(for: .milliseconds(140))
                    if let refined = try await cache.refining(bodies, to: level, using: geometry) {
                        try Task.checkCancellation()
                        cache = refined
                        sync(shouldShow ? refined.meshes : [:])
                    }
                } catch { return }
            }
    }

    private func sync(_ next: [UUID: DisplayMesh]) {
        if activeRefinements.count != next.count || activeRefinements.contains(where: { next[$0.key]?.id != $0.value.id }) {
            activeRefinements = next
        }
    }
}

private extension View {
    func viewportCard(padding: CGFloat = 8, radius: CGFloat = 8) -> some View {
        self.padding(padding).background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius))
    }
    func solidViewportFrame(_ update: @escaping (CGRect) -> Void) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named("Solid viewport")) } action: { update($0) }
    }
}

private struct SolidViewportToolRows: Layout {
    let spacing: CGFloat

    private struct Row {
        var items: [CGSize]
        var width: CGFloat
        var height: CGFloat
    }

    private func rows(in width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if let index = rows.indices.last, rows[index].width + spacing + size.width <= width {
                rows[index].items.append(size)
                rows[index].width += spacing + size.width
                rows[index].height = max(rows[index].height, size.height)
            } else {
                rows.append(Row(items: [size], width: size.width, height: size.height))
            }
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(in: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var index = subviews.startIndex
        var y = bounds.minY
        for row in rows(in: bounds.width, subviews: subviews) {
            var x = bounds.maxX - row.width
            for size in row.items {
                let position = CGPoint(x: x, y: y + (row.height - size.height) / 2)
                subviews[index].place(at: position, anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width + spacing
                index = subviews.index(after: index)
            }
            y += row.height + spacing
        }
    }
}

extension Feature {
    var isRigidTransform: Bool { if case .transform = parameters { return true }; return false }

    func targetVersion(for bodyID: CADID) -> BodyVersion? {
        for case .target(let version) in inputs where version.bodyId == bodyID { return version }
        return nil
    }
}

extension PartEvaluation {
    func targetChain(from source: BodyVersion, to body: EvaluatedBody) -> [(feature: Feature, body: EvaluatedBody)]? {
        guard source.bodyId == body.id, versions[source] != nil else { return nil }
        var current = body, steps: [(Feature, EvaluatedBody)] = []
        for feature in package.manifest.features.reversed() {
            if current.version == source { break }
            guard feature.id == current.version.featureId else { continue }
            guard states[feature.id] == .valid, let target = feature.targetVersion(for: body.id),
                  let previous = versions[target] else { return nil }
            steps.append((feature, current))
            current = previous
        }
        return current.version == source ? Array(steps.reversed()) : nil
    }
}

struct BlueprintRigidPlacement: Sendable {
    let rotation: simd_quatd
    let translation: SIMD3<Double>

    static let identity = Self(rotation: simd_quatd(real: 1, imag: .zero), translation: .zero)

    fileprivate init(rotation: simd_quatd, translation: SIMD3<Double>) {
        self.rotation = rotation; self.translation = translation
    }

    init?(from source: BodyVersion, to destination: BodyVersion, in part: PartEvaluation) {
        guard let body = part.versions[destination], let steps = part.targetChain(from: source, to: body),
              steps.allSatisfy(\.feature.isRigidTransform) else { return nil }
        self.init(movesAlong: steps, in: part)
    }

    init?(movesAlong steps: [(feature: Feature, body: EvaluatedBody)], in part: PartEvaluation) {
        var rotation = simd_quatd(real: 1, imag: .zero), translation = SIMD3<Double>.zero
        for step in steps.reversed() {
            guard case .transform(let move) = step.feature.parameters else { continue }
            let delta: (t: SIMD3<Double>, r: simd_quatd)
            if move.faceAlignment != nil {
                guard let a = part.resolvedFaceMoves[step.feature.id] else { return nil }
                delta = (a.translation, a.rotation)
            } else if let placement = part.resolvedAxisMoves[step.feature.id] {
                delta = (placement.translation, placement.rotation)
            } else {
                guard move.pivot == nil else { return nil }
                let r = simd_quatd(angle: move.rotation.z, axis: SIMD3(0, 0, 1))
                    * simd_quatd(angle: move.rotation.y, axis: SIMD3(0, 1, 0))
                    * simd_quatd(angle: move.rotation.x, axis: SIMD3(1, 0, 0))
                delta = (move.translation, r)
            }
            translation += rotation.act(delta.t); rotation = simd_normalize(rotation * delta.r)
        }
        self.rotation = rotation; self.translation = translation
    }

    func direction(_ vector: SIMD3<Double>) -> SIMD3<Double> { rotation.act(vector) }
    func point(_ position: SIMD3<Double>) -> SIMD3<Double> { direction(position) + translation }

    func followed(by move: Self) -> Self {
        Self(rotation: simd_normalize(move.rotation * rotation), translation: move.point(translation))
    }

    func frame(_ sketch: SketchFrame) -> SketchFrame {
        SketchFrame(origin: point(sketch.origin),
                    xDirection: direction(sketch.xDirection), yDirection: direction(sketch.yDirection))
    }
}

struct BodyFeatureHistory: Sendable {
    struct PlacementStep: Hashable, Sendable {
        let version: BodyVersion
        let joinedCopy: String?
    }

    struct Step: Sendable {
        let feature: Feature
        let body: EvaluatedBody
        let copy: BodyCopyPlacement?
        let splitSide: (origin: SIMD3<Double>, inward: SIMD3<Double>)?
        var booleanTool: BodyVersion? = nil

        func booleanToolLabel(using names: BodyDisplayNames) -> String? {
            booleanTool.map {
                let name = names.label(for: $0.bodyId)
                return feature.isScopedProfileJoin ? "Joined \(name)" : "Tool \(name)"
            }
        }
    }

    /// Newest first so a copied body can continue along its source's history at the time it was copied.
    let steps: [Step]

    init(of body: EvaluatedBody, in part: PartEvaluation, followingSplitOutputs: Bool = false) {
        var current = body, steps: [Step] = []
        for feature in part.package.manifest.features.reversed() where feature.id == current.version.featureId {
            guard let (step, prior) = Self.step(of: current, producedBy: feature, in: part,
                                                followingSplitOutputs: followingSplitOutputs) else { break }
            steps.append(step)
            guard let prior, let previous = part.versions[prior] else { break }
            current = previous
        }
        self.steps = steps
    }

    fileprivate init(steps: [Step]) { self.steps = steps }

    static func placementKey(for steps: some Sequence<Step>, joinedCopies: [CADID: JoinedBodyCopy]) -> [PlacementStep] {
        steps.compactMap { step in
            let joined = joinedCopies[step.feature.id]?.key
            let scaled = if case .bodyScale = step.feature.parameters { true } else { false }
            guard joined != nil || step.copy != nil || scaled || step.feature.isRigidTransform else { return nil }
            return PlacementStep(version: step.body.version, joinedCopy: joined)
        }
    }

    fileprivate static func step(of body: EvaluatedBody, producedBy feature: Feature, in part: PartEvaluation,
                                 followingSplitOutputs: Bool) -> (Step, BodyVersion?)? {
        guard part.states[feature.id] == .valid,
              let output = feature.outputs.first(where: { $0.bodyId == body.id }) else { return nil }
        let isIndependentCopy: Bool = switch feature.parameters {
        case .bodyPattern(let parameters): parameters.result == .newBody && output.disposition == .create
        case .pathPattern(let parameters): parameters.result == .newBody && output.disposition == .create
        case .pointPattern(let parameters): parameters.result == .newBody && output.disposition == .create
        case .bodyMirror(let parameters): parameters.result == .newBody && output.disposition == .create
        case .bodyInstance: output.disposition == .create
        default: false
        }
        let copy = isIndependentCopy ? part.independentBodyCopy(body.version, producedBy: feature) : nil
        let split = followingSplitOutputs ? part.splitSide(body.version) : nil
        let step = Step(feature: feature, body: body, copy: copy?.placement, splitSide: split.map { ($0.origin, $0.inward) })
        let priorTarget = output.disposition == .update ? feature.targetVersion(for: body.id) : nil
        return (step, copy?.source ?? split?.source ?? priorTarget)
    }

    func joinedSelections(after sourceIndex: Int, in part: PartEvaluation) -> [[CADID: JoinedBodyCopy]]? {
        var selections: [[CADID: JoinedBodyCopy]] = [[:]]
        for step in steps[..<sourceIndex].reversed() {
            guard let copies = part.joinedBodyCopies[step.feature.id] else { continue }
            // Each join can multiply the number of occurrences to verify.
            guard selections.count <= CutPattern.maximumInstances / (copies.count + 1) else { return nil }
            let previous = selections
            for copy in copies {
                selections += previous.map { $0.merging([step.feature.id: copy]) { _, selected in selected } }
            }
        }
        return selections
    }
}

struct BodyFeatureGraph: Sendable {
    struct Occurrence: Sendable {
        let history: BodyFeatureHistory
        let joinedCopies: [CADID: JoinedBodyCopy]

        var subsequentSteps: ReversedCollection<ArraySlice<BodyFeatureHistory.Step>> { history.steps.dropLast().reversed() }
    }

    private struct Node: Sendable {
        let step: BodyFeatureHistory.Step
        let target: BodyVersion?
        let tools: [BodyVersion]

        var predecessors: [BodyVersion] { [target].compactMap { $0 } + tools }
    }

    private struct RouteStep {
        let step: BodyFeatureHistory.Step
        let downstream: Int?
    }

    private struct UnionVisit: Hashable {
        let version: BodyVersion
        let downstreamOfUnion: Int?
    }

    private let result: BodyVersion
    private let nodes: [BodyVersion: Node]
    private let successors: [BodyVersion: [BodyVersion]]

    init(of body: EvaluatedBody, in part: PartEvaluation) {
        result = body.version
        let features = Dictionary(uniqueKeysWithValues: part.package.manifest.features.map { ($0.id, $0) })
        var nodes: [BodyVersion: Node] = [:], successors: [BodyVersion: [BodyVersion]] = [:]
        var pending = [body]
        while let current = pending.popLast() {
            guard nodes[current.version] == nil, let feature = features[current.version.featureId],
                  let (step, target) = BodyFeatureHistory.step(of: current, producedBy: feature, in: part,
                                                              followingSplitOutputs: true) else { continue }
            let absorbed: [BodyVersion] = switch feature.parameters {
            case .boolean(.union, _, _), .boolean(.intersect, _, _): feature.booleanTools
            default: feature.isScopedProfileJoin ? Array(feature.profileOperationTargets.dropFirst()) : []
            }
            let tools = absorbed.sorted { $0.bodyId.description < $1.bodyId.description }
            let node = Node(step: step, target: target, tools: tools)
            nodes[current.version] = node
            for predecessor in node.predecessors {
                successors[predecessor, default: []].append(current.version)
                if let input = part.versions[predecessor] { pending.append(input) }
            }
        }
        self.nodes = nodes
        self.successors = successors
    }

    func contains(_ version: BodyVersion) -> Bool { nodes[version] != nil }

    func occurrences(from source: BodyVersion, in part: PartEvaluation) throws -> [Occurrence] {
        var occurrences: [Occurrence] = []
        for route in try routes(from: source) {
            guard let selections = route.joinedSelections(after: route.steps.count - 1, in: part),
                  selections.count <= CutPattern.maximumInstances - occurrences.count else {
                throw ModelInputError("There are too many joined copies to verify this feature.", fields: .target)
            }
            occurrences += selections.map { Occurrence(history: route, joinedCopies: $0) }
        }
        return occurrences
    }

    private func routes(from source: BodyVersion) throws -> [BodyFeatureHistory] {
        guard contains(source) else { return [] }
        // Exclude branches that cannot contribute this feature before enumerating its occurrences.
        var descendants: Set<BodyVersion> = [], remaining = [source]
        while let version = remaining.popLast() {
            if descendants.insert(version).inserted { remaining += successors[version] ?? [] }
        }

        var routes: [BodyFeatureHistory] = [], routeSteps: [RouteStep] = []
        var visited: Set<UnionVisit> = []
        var pending: [(version: BodyVersion, downstream: Int?, downstreamOfUnion: Int?)] = [(result, nil, nil)]
        while let (version, downstream, downstreamOfUnion) = pending.popLast() {
            try Task.checkCancellation()
            // Reusing the same solid within a chain of Unions cannot contribute another occurrence.
            // Visit the target's path first so a later redundant Union keeps earlier drawing references.
            guard visited.insert(.init(version: version, downstreamOfUnion: downstreamOfUnion)).inserted,
                  let node = nodes[version] else { continue }
            if version == source {
                guard routes.count < CutPattern.maximumInstances else {
                    throw ModelInputError("There are too many Boolean paths to verify this feature.", fields: .target)
                }
                var steps = [node.step], next = downstream
                while let index = next {
                    let entry = routeSteps[index]
                    steps.append(entry.step)
                    next = entry.downstream
                }
                routes.append(BodyFeatureHistory(steps: Array(steps.reversed())))
                continue
            }
            for prior in node.predecessors.reversed() where descendants.contains(prior) {
                var step = node.step
                if node.tools.contains(prior) { step.booleanTool = prior }
                let group: Int?
                if case .boolean(.union, _, _) = step.feature.parameters { group = downstreamOfUnion }
                else { group = routeSteps.count }
                pending.append((prior, routeSteps.count, group))
                routeSteps.append(.init(step: step, downstream: downstream))
            }
        }
        return routes
    }
}

struct BlueprintHolePath: Sendable {
    struct StackedMouth: Sendable {
        struct Style: Hashable, Sendable {
            let radius: Double
            let usesAuthoredDimensions: Bool

            func measuredLines(count: Int, unit: LengthUnit, label: String = "Stacked Hole") -> [String] {
                let diameter = Dimensions.format(2 * radius, unit: unit)
                return ["\(count > 1 ? "\(count)× " : "")Entry Ø\(diameter) \(unit.rawValue)", label]
            }
        }

        let position: Int
        let world: SIMD3<Double>
        let style: Style

        static func groups(_ mouths: [Self]) -> [[Self]] {
            let byStyle = Dictionary(grouping: mouths, by: \.style)
            return byStyle.values.sorted { ($0.first?.position ?? 0) < ($1.first?.position ?? 0) }
        }
    }

    struct ClippedPositions: Sendable {
        let retained: Set<Int>
        let damaged: Set<Int>
    }

    enum CavityRetention: Sendable {
        case unchanged, changed, clipped(ClippedPositions)
    }

    private struct CavityEvidence: Sendable {
        let stock: Solid; let drilled: Solid; let centers: [SIMD3<Double>]
        let positionOffsets: [Int]
        let outward: SIMD3<Double>; let parameters: HoleParameters
        let endPlane: (origin: SIMD3<Double>, normal: SIMD3<Double>)?
        let transitions: [GeometryService.HoleFaceTransition]
    }

    private struct StackedStock: Sendable {
        let original: DisplayMesh
        let drilled: DisplayMesh
    }

    let body: EvaluatedBody; let frame: SketchFrame; let outward: SIMD3<Double>
    let lengthScale: Double; let angularSense: Double; let sketchCenters: [Point2]?
    let copies: [ShopDrawingHoleCenter.Copy]; let copyLabels: [String]
    let placementKey: [BodyFeatureHistory.PlacementStep]
    let diagnostics: CutPatternDiagnostics?
    private let evidence: CavityEvidence?
    private let requiresCavityEvidence: Bool
    private let stackedStock: StackedStock?

    static func resolve(from source: BodyVersion, to body: EvaluatedBody, in part: PartEvaluation,
                        history: BodyFeatureGraph? = nil) throws -> [Self] {
        let history = history ?? BodyFeatureGraph(of: body, in: part)
        let unavailable = ModelInputError("The Hole cannot be verified on the current body.", fields: .target)
        let occurrences = try history.occurrences(from: source, in: part)
        guard !occurrences.isEmpty else { throw unavailable }
        return try occurrences.map { occurrence in
            try Task.checkCancellation()
            guard let path = Self(from: source, to: body, in: part, history: occurrence.history,
                                  joinedSelections: occurrence.joinedCopies) else { throw unavailable }
            return path
        }
    }

    init?(from source: BodyVersion, to body: EvaluatedBody, in part: PartEvaluation, history: BodyFeatureHistory? = nil,
          joinedSelections: [CADID: JoinedBodyCopy] = [:]) {
        let history = history ?? BodyFeatureHistory(of: body, in: part)
        guard let index = history.steps.firstIndex(where: { $0.body.version == source }) else { return nil }
        let drilled = history.steps[index].body, feature = history.steps[index].feature
        let steps = history.steps[..<index].reversed()
        guard let hole = part.drawingHoleParameters(for: feature) else { return nil }
        let frame: SketchFrame, outward: SIMD3<Double>
        if let seed = feature.repeatSourceID {
            guard let posedFrame = part.repeatSourceFrames[feature.id],
                  let layout = part.holeLayoutFrames[seed], let normal = part.holeOutwardNormals[seed] else { return nil }
            frame = posedFrame
            outward = simd_dot(layout.normal, normal) >= 0 ? frame.normal : -frame.normal
        } else {
            guard let layout = part.holeLayoutFrames[source.featureId], let normal = part.holeOutwardNormals[source.featureId] else { return nil }
            frame = layout
            outward = normal
        }
        let targets = feature.repeatSourceID == nil ? feature.holeTargets : feature.repeatTargets
        guard let target = targets.first(where: { $0.bodyId == source.bodyId }),
              let stock = part.versions[target] else { return nil }
        let requiresLocalMouth = hole.multipleTargets || feature.isSketchPlaneHole || feature.repeatSourceID != nil
        stackedStock = requiresLocalMouth ? StackedStock(original: stock.scene.mesh, drilled: drilled.scene.mesh) : nil
        diagnostics = part.drawingHoleDiagnostics(for: feature, on: target)
        self.body = body
        placementKey = BodyFeatureHistory.placementKey(for: steps, joinedCopies: joinedSelections)
        if let ids = hole.sketchCenters {
            guard case .profile(let sketchID)? = feature.inputs.last, let sketch = part.sketches[sketchID] else { return nil }
            let centers = SceneDocument.projectedHoleCenters(ids, from: sketch, onto: frame)
            guard centers.count == ids.count else { return nil }
            sketchCenters = centers
        } else {
            sketchCenters = nil
        }
        var placedFrame = frame, placedOutward = outward, scale = 1.0, sense = 1.0
        var requiresEvidence = false
        var transitions: [GeometryService.HoleFaceTransition] = []
        var copies: [ShopDrawingHoleCenter.Copy] = [], copyLabels: [String] = []
        if hole.multipleTargets {
            // An absorbed plate can contribute a different entry for this same feature and center.
            copies.append(.init(featureID: feature.id, key: "stock/\(source.bodyId.description)"))
        }
        var intersectionOperands: Set<BodyVersion> = []
        var trailingUnchangedIntersections = 0
        let bodyNames = BodyDisplayNames(part.package.manifest.bodies)
        func place(_ copy: BodyCopyPlacement, on solid: Solid) {
            requiresEvidence = true
            switch copy {
            case .reflection(let origin, let normal):
                func reflected(_ vector: SIMD3<Double>) -> SIMD3<Double> { vector - 2 * simd_dot(vector, normal) * normal }
                placedFrame = SketchFrame(origin: origin + reflected(placedFrame.origin - origin),
                                          xDirection: reflected(placedFrame.xDirection), yDirection: reflected(placedFrame.yDirection))
                placedOutward = reflected(placedOutward)
                sense.negate()
                transitions.append(.init(solid: solid, operation: .reflect(origin: origin, normal: normal)))
            case .move(let rotation, let translation):
                let move = BlueprintRigidPlacement(rotation: rotation, translation: translation)
                placedFrame = move.frame(placedFrame)
                placedOutward = move.direction(placedOutward)
                transitions.append(.init(solid: solid, operation: .move(rotation: rotation, translation: translation)))
            }
        }
        for step in steps {
            let solid = step.body.scene.solid
            if case .boolean(.intersect, _, _) = step.feature.parameters, case .target(let target)? = step.feature.inputs.first {
                let operands = [target] + step.feature.booleanTools
                let incoming = step.booleanTool ?? target
                let others = operands.filter { $0 != incoming }
                if !others.isEmpty, intersectionOperands.isSuperset(of: others) {
                    trailingUnchangedIntersections += 1
                } else {
                    trailingUnchangedIntersections = 0
                }
                intersectionOperands.formUnion(operands)
            } else {
                intersectionOperands.removeAll(keepingCapacity: true)
                trailingUnchangedIntersections = 0
            }
            if let copy = step.copy { place(copy, on: solid); continue }
            if let tool = step.booleanTool, let label = step.booleanToolLabel(using: bodyNames) {
                copies.append(.init(featureID: step.feature.id, key: "tool/\(tool.bodyId.description)"))
                copyLabels.append(label)
            }
            let operation: GeometryService.HoleFaceTransition.Operation
            if part.joinedBodyCopies[step.feature.id] != nil {
                if let copy = joinedSelections[step.feature.id] {
                    place(copy.placement, on: copy.solid)
                    copies.append(.init(featureID: step.feature.id, key: copy.key))
                    copyLabels.append(copy.label)
                }
                requiresEvidence = true
                operation = .join
            } else if case .bodyScale(let parameters) = step.feature.parameters {
                guard let pivot = part.resolvedBodyScalePivots[step.feature.id] else { return nil }
                let factor = parameters.factor
                let origin = pivot + factor * (placedFrame.origin - pivot)
                scale *= factor
                guard scale.isFinite, scale > 0, origin.x.isFinite, origin.y.isFinite, origin.z.isFinite else { return nil }
                placedFrame = SketchFrame(origin: origin, xDirection: placedFrame.xDirection, yDirection: placedFrame.yDirection)
                requiresEvidence = true
                operation = .scale(factor: factor, pivot: pivot)
            } else if step.feature.isRigidTransform, let move = BlueprintRigidPlacement(movesAlong: [(step.feature, step.body)], in: part) {
                placedFrame = move.frame(placedFrame)
                placedOutward = move.direction(placedOutward)
                operation = .move(rotation: move.rotation, translation: move.translation)
            } else if let split = step.splitSide {
                requiresEvidence = true
                operation = .split(origin: split.origin, inward: split.inward)
            } else if case .boolean(.union, _, _) = step.feature.parameters {
                requiresEvidence = true
                operation = .union
            } else if case .boolean(.intersect, _, _) = step.feature.parameters {
                requiresEvidence = true
                operation = .intersection
            } else {
                guard Self.canInspectCavityAfter(step.feature.parameters) else { return nil }
                requiresEvidence = true
                operation = Self.addsMaterial(step.feature.parameters) ? .join : .trim
            }
            transitions.append(.init(solid: solid, operation: operation))
        }
        // The final Common cannot remove material if these exact operands
        // already contained its incoming body. Keep the earlier cavity proof.
        transitions.removeLast(trailingUnchangedIntersections)
        self.frame = placedFrame; self.outward = placedOutward; lengthScale = scale; angularSense = sense
        self.copies = copies; self.copyLabels = copyLabels
        requiresCavityEvidence = requiresEvidence
        if !requiresEvidence && hole.preset == nil && !requiresLocalMouth { evidence = nil; return }
        let guide = HolePlacementGuide(parameters: hole, frame: frame, sketchCenters: sketchCenters)
        let positions = HoleCutPositions(hole: hole, diagnostics: diagnostics)
        let offsets: [Int]
        if feature.repeatSourceID != nil {
            guard let proved = part.repeatResults[feature.id]?.first(where: { $0.target == target })?.positions else { return nil }
            offsets = guide.centers.indices.filter(proved.contains)
        } else if hole.multipleTargets || feature.isSketchPlaneHole {
            guard let proved = part.holeCutPositionOffsets[source] else { return nil }
            offsets = guide.centers.indices.filter(proved.contains)
        } else {
            offsets = guide.centers.indices.filter { !positions.excluded.contains($0 + 1) }
        }
        let centers = offsets.map { frame.world(guide.centers[$0]) }
        let endPlane = part.holeEndPlanes[source.featureId]
        guard !centers.isEmpty, hole.depth != .toFace || endPlane != nil else { return nil }
        evidence = CavityEvidence(stock: stock.scene.solid, drilled: drilled.scene.solid, centers: centers, positionOffsets: offsets, outward: outward,
                                  parameters: hole, endPlane: endPlane, transitions: transitions)
    }

    var stackedPositions: Set<Int>? {
        guard stackedStock != nil, let evidence else { return nil }
        return Set(evidence.positionOffsets)
    }

    func verifiedStackedMouths(at positions: Set<Int>, using geometry: GeometryService) async throws -> [StackedMouth] {
        guard let stackedStock, let evidence else { return [] }
        let tolerance = SketchSolver.linearTolerance
        let angularTolerance = sin(SketchSolver.angularTolerance)
        let stock = stackedStock.original
        var faces: [(ordinal: UInt32, point: SIMD3<Double>)] = []
        var visited: Set<UInt32> = []
        for (triangle, face) in stock.faceKeys.enumerated() {
            if triangle.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard stock.planarFaceKeys.contains(face), visited.insert(face).inserted else { continue }
            let vertex = stock.vertices[Int(stock.indices[triangle * 3])]
            guard simd_dot(SIMD3<Double>(vertex.normal), evidence.outward) > 0,
                  simd_length(simd_cross(SIMD3<Double>(vertex.normal), evidence.outward)) <= angularTolerance else { continue }
            faces.append((face, stock.worldPoint(vertex.position)))
        }

        let mesh = stackedStock.drilled
        let edges = Dictionary(uniqueKeysWithValues: mesh.edges.map { ($0.key, $0) })
        let circles = mesh.circularEdges.filter { circle in
            // A counterbore ending flush with this stock can imprint a circular
            // split between coplanar faces. Only a crease marks the actual rim.
            guard simd_length(simd_cross(circle.normal, evidence.outward)) <= angularTolerance,
                  let edge = edges[circle.key], edge.role == .feature, edge.points.count >= 3,
                  let first = edge.points.first, let last = edge.points.last else { return false }
            return simd_distance(mesh.edgePoints[first], mesh.edgePoints[last]) <= min(tolerance, circle.radius * 1e-4)
        }
        let guide = HolePlacementGuide(parameters: evidence.parameters, frame: frame, sketchCenters: sketchCenters)
        let shaftRadius = evidence.parameters.diameter * 0.5, seatDepth = evidence.parameters.seatDepth()
        let openingRadius = guide.radii.last ?? shaftRadius
        func matchesCutter(_ radius: Double, at depth: Double) -> Bool {
            if case .blind(let length) = evidence.parameters.depth, depth > length + tolerance {
                guard let tipDepth = evidence.parameters.drillPointDepth, depth <= length + tipDepth else { return false }
                return abs(radius - shaftRadius * (1 - (depth - length) / tipDepth)) <= tolerance
            }
            switch evidence.parameters.entrance {
            case .standard: return abs(radius - shaftRadius) <= tolerance
            case .counterbore:
                return (depth <= seatDepth + tolerance && abs(radius - openingRadius) <= tolerance)
                    || (depth >= seatDepth - tolerance && abs(radius - shaftRadius) <= tolerance)
            case .countersink:
                let section = max(shaftRadius, openingRadius - max(0, depth) * (openingRadius - shaftRadius) / seatDepth)
                return abs(radius - section) <= tolerance
            }
        }
        var mouths: [StackedMouth] = []
        for (index, position) in evidence.positionOffsets.enumerated() where positions.contains(position) {
            try Task.checkCancellation()
            let origin = evidence.centers[index]
            let candidates = circles.compactMap { circle -> (center: SIMD3<Double>, depth: Double, radius: Double)? in
                let center = mesh.worldPoint(circle.center)
                let shift = center - origin
                let depth = -simd_dot(shift, evidence.outward)
                guard depth >= -tolerance, simd_length(shift + depth * evidence.outward) <= tolerance,
                      matchesCutter(circle.radius, at: depth) else { return nil }
                return (center, depth, circle.radius)
            }.sorted { $0.depth == $1.depth ? $0.radius > $1.radius : $0.depth < $1.depth }

            // A drilled rim must lie on an original outward stock face that covered the center.
            // Recess floors, exit rims and holes already open before this feature do not qualify.
            candidate: for candidate in candidates {
                for face in faces where abs(simd_dot(candidate.center - face.point, evidence.outward)) <= tolerance {
                    do {
                        // A previous cut can split the entry surface into unnamed faces.
                        // The ordinal is local to this exact stock snapshot, never persisted.
                        guard try await geometry.contains(candidate.center, onPlanarFace: stock.faceReferences[face.ordinal] ?? "",
                                                          of: evidence.stock, meshOrdinal: face.ordinal) else { continue }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        continue
                    }
                    let world = frame.world(guide.centers[position] * lengthScale) - candidate.depth * lengthScale * outward
                    // The commanded blind depth is measured across gaps. It is never a local depth claim.
                    let confirmsSeat = seatDepth == 0 || candidates.contains {
                        abs($0.depth - seatDepth) <= tolerance && abs($0.radius - shaftRadius) <= tolerance
                    }
                    let style = StackedMouth.Style(radius: candidate.radius * lengthScale,
                        usesAuthoredDimensions: evidence.parameters.depth == .throughAll && confirmsSeat
                            && abs(candidate.depth) <= tolerance && abs(candidate.radius - openingRadius) <= tolerance)
                    mouths.append(.init(position: position, world: world, style: style))
                    break candidate
                }
            }
        }
        return mouths
    }

    func retainsCavity(using geometry: GeometryService) async throws -> Bool {
        guard requiresCavityEvidence, let evidence else { return true }
        return try await geometry.holeFacesRemainUnchanged(stock: evidence.stock, drilled: evidence.drilled,
                                                           centers: evidence.centers, outward: evidence.outward,
                                                           hole: evidence.parameters, endPlane: evidence.endPlane,
                                                           transitions: evidence.transitions)
    }

    func positionsClearOfResult(_ positions: Set<Int>, using geometry: GeometryService) async throws -> Set<Int> {
        guard let evidence else { return [] }
        let indices = evidence.positionOffsets.indices.filter { positions.contains(evidence.positionOffsets[$0]) }
        guard !indices.isEmpty else { return [] }
        var transitions = evidence.transitions.filter {
            switch $0.operation {
            case .move, .reflect, .scale: true
            default: false
            }
        }
        transitions.append(.init(solid: body.scene.solid, operation: .intersection))
        let disjoint = try await geometry.holePositionsDiscardedByClipping(
            stock: evidence.stock, centers: indices.map { evidence.centers[$0] }, outward: evidence.outward,
            hole: evidence.parameters, endPlane: evidence.endPlane, transitions: transitions)
        return Set(disjoint.map { evidence.positionOffsets[indices[$0]] })
    }

    func cavityRetention(using geometry: GeometryService) async throws -> CavityRetention {
        guard requiresCavityEvidence, let evidence else { return .unchanged }
        let split = evidence.transitions.contains {
            if case .split = $0.operation { true } else { false }
        }
        if !split {
            if try await retainsCavity(using: geometry) { return .unchanged }
            guard evidence.transitions.contains(where: {
                if case .intersection = $0.operation { true } else { false }
            }) else { return .changed }
        }
        let discarded = try await geometry.holePositionsDiscardedByClipping(stock: evidence.stock, centers: evidence.centers,
                                                                            outward: evidence.outward, hole: evidence.parameters,
                                                                            endPlane: evidence.endPlane, transitions: evidence.transitions)
        let candidates = evidence.centers.indices.filter { !discarded.contains($0) }
        guard !candidates.isEmpty else { return .clipped(.init(retained: [], damaged: [])) }

        func unchanged(_ indices: [Int]) async throws -> Bool {
            try Task.checkCancellation()
            return try await geometry.holeFacesRemainUnchanged(stock: evidence.stock, drilled: evidence.drilled,
                                                               centers: indices.map { evidence.centers[$0] },
                                                               outward: evidence.outward, hole: evidence.parameters,
                                                               endPlane: evidence.endPlane, transitions: evidence.transitions,
                                                               verifySelectedPositionsOnly: true)
        }
        // Without a discarded position, a failed full-pattern proof must still report
        // any changed cavity face that the individual axis checks cannot associate.
        let canKeepAllCandidates = split || !discarded.isEmpty
        if canKeepAllCandidates, try await unchanged(candidates) {
            return .clipped(.init(retained: Set(candidates.map { evidence.positionOffsets[$0] }), damaged: []))
        }
        var retained: Set<Int> = [], damaged: Set<Int> = []
        for index in candidates {
            // Use authored offsets so saved centers keep their original identities.
            if (candidates.count > 1 || !canKeepAllCandidates), try await unchanged([index]) { retained.insert(evidence.positionOffsets[index]) }
            else { damaged.insert(evidence.positionOffsets[index]) }
        }
        if !canKeepAllCandidates, damaged.isEmpty { return .changed }
        return .clipped(.init(retained: retained, damaged: damaged))
    }

    func verifiesAllPresetPositions(_ retained: Set<Int>?, using geometry: GeometryService) async throws -> Bool {
        guard let evidence, evidence.parameters.preset != nil else { return false }
        let positions = retained ?? Set(evidence.positionOffsets)
        guard !positions.isEmpty else { return false }
        return try await verifiedPresetPositions(positions, using: geometry).isSuperset(of: positions)
    }

    func verifiedPresetPositions(_ positions: Set<Int>, using geometry: GeometryService) async throws -> Set<Int> {
        guard lengthScale == 1, let evidence, let preset = evidence.parameters.preset else { return [] }
        let indices = evidence.positionOffsets.indices.filter { positions.contains(evidence.positionOffsets[$0]) }
        guard let first = indices.first else { return [] }
        let guide = HolePlacementGuide(parameters: evidence.parameters, frame: frame, sketchCenters: sketchCenters)
        let offsets = indices.map { evidence.positionOffsets[$0] }
        guard offsets.allSatisfy({ guide.centers.indices.contains($0) }) else { return [] }
        let seatDepth = evidence.parameters.seatDepth(shaftDiameter: preset.diameter)
        let shaftLength: Double?
        switch evidence.parameters.depth {
        case .blind(let depth): shaftLength = depth - seatDepth
        case .throughAll: shaftLength = nil
        case .toFace:
            guard let end = evidence.endPlane,
                  simd_length(simd_cross(evidence.outward, end.normal)) <= sin(SketchSolver.angularTolerance) else { return [] }
            let direction = simd_dot(-evidence.outward, end.normal)
            shaftLength = simd_dot(end.origin - evidence.centers[first], end.normal) / direction - seatDepth
        }
        if let shaftLength, !shaftLength.isFinite || shaftLength <= 0 { return [] }
        do {
            let proof = try await geometry.authoredHoleShaftsProven(stock: evidence.stock, drilled: evidence.drilled,
                current: body.scene.solid, centers: indices.map { evidence.centers[$0] }, outward: evidence.outward,
                diameter: preset.diameter, seatDepth: seatDepth, shaftLength: shaftLength,
                currentCenters: offsets.map { frame.world(guide.centers[$0]) }, currentOutward: outward)
            return Set(zip(offsets, proof).compactMap { $0.1 ? $0.0 : nil })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return []
        }
    }

    private static func canInspectCavityAfter(_ parameters: Feature.Parameters) -> Bool {
        switch parameters {
        case .hole, .repeatFeature, .thread, .boolean(.cut, _, _), .fillet, .cornerFillet, .variableFillet,
             .chamfer, .twoDistanceChamfer, .distanceAngleChamfer: true
        case .extrude(let e): e.mode != .newBody
        case .revolve(let r): r.mode != .newBody
        case .sweep(let s): s.mode != .newBody
        case .loftOnBody: true
        default: false
        }
    }

    private static func addsMaterial(_ parameters: Feature.Parameters) -> Bool {
        switch parameters {
        case .extrude(let e): e.mode == .join
        case .revolve(let r): r.mode == .join
        case .sweep(let s): s.mode == .join
        case .loftOnBody(let p): p.mode == .join
        case .repeatFeature(let p): p.mode == .join
        default: false
        }
    }
}

struct BlueprintFacePath: Sendable {
    let body: EvaluatedBody
    let lengthScale: Double
    private let source: EvaluatedBody
    private let downstream: [GeometryService.FaceTransition]
    private let onlyRigidMoves: Bool

    init?(from source: BodyVersion, to body: EvaluatedBody, in part: PartEvaluation, history: BodyFeatureHistory? = nil) {
        let history = history ?? BodyFeatureHistory(of: body, in: part, followingSplitOutputs: true)
        guard let index = history.steps.firstIndex(where: { $0.body.version == source }) else { return nil }
        let steps = history.steps[..<index].reversed()
        let lengthScale = steps.reduce(1.0) { scale, step in
            if case .bodyScale(let parameters) = step.feature.parameters { return scale * parameters.factor }
            return scale
        }
        guard lengthScale.isFinite, lengthScale > 0 else { return nil }
        self.lengthScale = lengthScale
        self.body = body
        self.source = history.steps[index].body
        downstream = steps.map { step in
            let isPattern = switch step.feature.parameters { case .bodyPattern, .pathPattern, .pointPattern: true; default: false }
            return .init(solid: step.body.scene.solid, copies: part.joinedBodyCopies[step.feature.id] ?? [],
                         featureID: step.feature.id, isPattern: isPattern)
        }
        onlyRigidMoves = steps.allSatisfy { $0.copy == nil && $0.feature.isRigidTransform }
    }

    func filletAnchors(using geometry: GeometryService) async throws -> BlueprintFaceAnchors { try await finishAnchors(\.filletFaceKeys, using: geometry) }
    func chamferAnchors(using geometry: GeometryService) async throws -> BlueprintFaceAnchors { try await finishAnchors(\.chamferFaceKeys, using: geometry) }
    func draftAnchors(walls: Set<String>, using geometry: GeometryService) async throws -> BlueprintFaceAnchors {
        let steps = [.init(solid: source.scene.solid)] + downstream
        return anchors(for: try await geometry.survivingFaceKeys(walls, throughBodyHistory: steps), includeEveryFace: true)
    }

    func extrudeDraftAnchors(using geometry: GeometryService) async throws -> BlueprintFaceAnchors {
        let mesh = source.scene.mesh
        guard !downstream.isEmpty else {
            return BlueprintFaceAnchors(mesh: mesh, faces: mesh.taperWallFaceKeys, includeEveryFace: true)
        }
        let keys = Set(mesh.taperWallFaceKeys.compactMap { mesh.faceReferences[$0] })
        return anchors(for: try await geometry.survivingFaceKeys(keys, throughBodyHistory: downstream), includeEveryFace: true)
    }

    private func finishAnchors(_ faceKeys: KeyPath<DisplayMesh, Set<UInt32>>,
                               using geometry: GeometryService) async throws -> BlueprintFaceAnchors {
        if onlyRigidMoves { return BlueprintFaceAnchors(mesh: body.scene.mesh, faces: body.scene.mesh[keyPath: faceKeys]) }
        let original = source.scene.mesh
        let keys = Set(original[keyPath: faceKeys].compactMap { original.faceReferences[$0] })
        return anchors(for: try await geometry.survivingFaceKeys(keys, throughBodyHistory: downstream), includeEveryFace: true)
    }

    private func anchors(for surviving: Set<String>, includeEveryFace: Bool = false) -> BlueprintFaceAnchors {
        let mesh = body.scene.mesh
        let faces = Set(mesh.faceReferences.compactMap { surviving.contains($0.value) ? $0.key : nil })
        return BlueprintFaceAnchors(mesh: mesh, faces: faces, includeEveryFace: includeEveryFace)
    }
}

struct BlueprintFaceCallout: Sendable {
    struct Source: Sendable {
        private let definition: Definition
        private let versions: Set<BodyVersion>
        private let bodies: [EvaluatedBody]
        private let part: PartEvaluation

        var meshes: [UUID] { bodies.map { $0.scene.mesh.id } }

        init?(feature: Feature, bodies: [EvaluatedBody], in part: PartEvaluation) {
            switch feature.parameters {
            case .fillet(let radius): definition = .fillet(radius, nil)
            case .cornerFillet(let corner): definition = .corner(corner)
            case .variableFillet(let fillet): definition = .fillet(fillet.startRadius, fillet)
            case .chamfer, .twoDistanceChamfer, .distanceAngleChamfer: definition = .chamfer(feature.parameters)
            case .draft(let draft):
                let walls = feature.inputs.dropFirst(2).compactMap { if case .face(_, let key) = $0 { key } else { nil } }
                definition = .draft(draft.angle, walls: Set(walls))
            case .extrude(let extrude):
                guard let angle = extrude.draftAngle, angle != 0 else { return nil }
                definition = .draft(angle, walls: nil)
            default: return nil
            }
            guard !feature.outputs.isEmpty, !bodies.isEmpty else { return nil }
            versions = Set(feature.outputs.map { BodyVersion($0.bodyId, feature.id) })
            self.bodies = bodies
            self.part = part
        }

        func verify(using geometry: GeometryService) async throws -> BlueprintFaceCallout? {
            var faces: [VisibleFaces] = []
            for body in bodies {
                try Task.checkCancellation()
                let history = BodyFeatureHistory(of: body, in: part, followingSplitOutputs: true)
                guard let origin = history.steps.first(where: { versions.contains($0.body.version) }),
                      let path = BlueprintFacePath(from: origin.body.version, to: body, in: part, history: history) else { continue }
                let anchors: BlueprintFaceAnchors
                switch definition {
                case .fillet, .corner: anchors = try await path.filletAnchors(using: geometry)
                case .chamfer: anchors = try await path.chamferAnchors(using: geometry)
                case .draft(_, let walls?): anchors = try await path.draftAnchors(walls: walls, using: geometry)
                case .draft(_, nil): anchors = try await path.extrudeDraftAnchors(using: geometry)
                }
                if !anchors.isEmpty {
                    faces.append(VisibleFaces(version: path.body.version, anchors: anchors, lengthScale: path.lengthScale))
                }
            }
            return faces.isEmpty ? nil : BlueprintFaceCallout(definition: definition, faces: faces)
        }
    }

    private enum Definition: Sendable {
        case corner(CornerFilletParameters)
        case fillet(Double, VariableFilletParameters?), chamfer(Feature.Parameters), draft(Double, walls: Set<String>?)

        var usesAngle: Bool {
            switch self {
            case .fillet, .corner: false
            case .chamfer(let parameters): BlueprintChamferAnnotation(parameters)?.usesAngle == true
            case .draft: true
            }
        }

        func lines(unit: LengthUnit, scale: Double) -> [String]? {
            switch self {
            case .corner(let corner):
                func length(_ value: Double) -> String { Dimensions.format(value * scale, unit: unit) }
                return [String(localized: "Corner R \(length(corner.radius)) \(unit.rawValue)")] + corner.arms.enumerated().map { i, arm in
                    String(localized: "Edge \(i + 1) · R \(length(arm.radius)) at \(length(arm.setback))")
                }
            case .fillet(let radius, let profile):
                let value = Dimensions.format(radius * scale, unit: unit)
                guard let profile else { return [String(localized: "R \(value) \(unit.rawValue)")] }
                let end = Dimensions.format(profile.endRadius * scale, unit: unit)
                let stations = profile.stations.map { station in
                    let percent = Dimensions.formatMeasurement(station.percent, fractionDigits: 3)
                    let radius = Dimensions.format(station.radius * scale, unit: unit)
                    return String(localized: "\(radius) at \(percent)%")
                }
                if stations.count == 1 {
                    return [String(localized: "R \(value) → \(stations[0]) → \(end) \(unit.rawValue)")]
                }
                var rows = [String(localized: "R \(value) → \(end) \(unit.rawValue)")]
                for index in stride(from: 0, to: stations.count, by: 2) {
                    rows.append(stations[index...].prefix(2).map { "R \($0)" }.joined(separator: " · "))
                }
                return rows
            case .chamfer(let parameters):
                return BlueprintChamferAnnotation(parameters, lengthScale: scale).map { [$0.label(unit: unit)] }
            case .draft(let angle, _):
                return [String(localized: "Draft \(Dimensions.formatAngle(angle))°")]
            }
        }
    }

    private struct VisibleFaces: Sendable {
        let version: BodyVersion
        let anchors: BlueprintFaceAnchors
        let lengthScale: Double
    }

    private let definition: Definition
    private let faces: [VisibleFaces]
    var usesAngle: Bool { definition.usesAngle }

    func label(in projection: BlueprintProjection, bodies: [EvaluatedBody], unit: LengthUnit) -> (point: CGPoint, lines: [String])? {
        for face in faces {
            guard let point = face.anchors.visiblePoint(in: projection, on: face.version, bodies: bodies),
                  let lines = definition.lines(unit: unit, scale: face.lengthScale) else { continue }
            return (point, lines)
        }
        return nil
    }
}

private extension HoleParameters {
    func seatDepth(shaftDiameter: Double? = nil) -> Double {
        let shaft = shaftDiameter ?? diameter
        return switch entrance {
        case .standard: 0
        case .counterbore(_, let depth): depth
        case .countersink(let diameter, let angle): (diameter - shaft) / (2 * tan(angle * 0.5))
        }
    }

    func pitchCenter(in frame: SketchFrame, scale: Double) -> SIMD3<Double>? {
        if case .circular(let pattern)? = pattern { return frame.world(pattern.center * scale) }
        return nil
    }
}

struct BlueprintProjection: Sendable {
    let camera: Camera; let split: Double; let size: CGSize; let drawableSize: CGSize; let pane: CGRect
    private let transform: simd_double4x4
    private let clipPlanes: [SIMD4<Double>]
    private let faceClipPlanes: [SIMD4<Double>]
    private let anchorObstructions: [CGRect]

    init?(camera: Camera, split: Double, size: CGSize, displayScale: CGFloat, avoiding obstructions: [CGRect] = []) {
        let pixelWidth = Int((size.width * displayScale).rounded()), pixelHeight = Int((size.height * displayScale).rounded())
        guard pixelHeight > 0, let divider = ViewportDivider(split, drawableWidth: pixelWidth) else { return nil }
        self.camera = camera; self.split = split; self.size = size
        drawableSize = CGSize(width: pixelWidth, height: pixelHeight)
        pane = divider.pane(in: CGRect(origin: .zero, size: size), blueprint: true)
        transform = ViewportClip.preciseTransform(camera.matrix(aspect: Float(pixelWidth) / Float(pixelHeight),
                                                                projection: .orthographic, relativeTo: camera.center))
        let dividerPlane = 1 - 2 * divider.fraction
        clipPlanes = ViewportClip.frustum + [SIMD4(1, 0, 0, dividerPlane)]
        // A face that ends at the divider can touch its boundary without covering any Blueprint pixel.
        faceClipPlanes = ViewportClip.frustum + [SIMD4(1, 0, 0, dividerPlane - 1 / Double(pixelWidth))]
        anchorObstructions = BlueprintCalloutPlacement.obstructionClearances(obstructions)
    }

    func projectedPoint(_ world: SIMD3<Double>) -> CGPoint? {
        ViewportClip.screenPoint(transform * SIMD4(world - camera.center, 1), size: size, clipDepth: true)
    }

    private func panePoint(for clip: SIMD4<Double>) -> CGPoint? {
        guard let point = ViewportClip.screenPoint(clip, size: size), pane.contains(point),
              !anchorObstructions.contains(where: { $0.contains(point) }) else { return nil }
        return point
    }

    func clippedCenter(of triangle: [SIMD3<Double>], relativeTo origin: SIMD3<Double>) -> CGPoint? {
        let offset = origin - camera.center
        let polygon = ViewportClip.polygon(triangle.map { transform * SIMD4($0 + offset, 1) }, against: faceClipPlanes)
        guard polygon.count >= 3 else { return nil }
        return panePoint(for: polygon.reduce(.zero, +) / Double(polygon.count))
    }

    fileprivate func faceBoundsPlanes(relativeTo origin: SIMD3<Double>) -> [SIMD4<Double>] {
        let offset = SIMD4(origin - camera.center, 0), transpose = transform.transpose
        return faceClipPlanes.map { plane in
            var local = transpose * plane
            local.w += simd_dot(local, offset)
            return local
        }
    }

    func clippedMidpoint(from start: SIMD3<Double>, to end: SIMD3<Double>, relativeTo origin: SIMD3<Double>) -> CGPoint? {
        let offset = origin - camera.center
        guard let (first, last) = ViewportClip.segment(transform * SIMD4(start + offset, 1),
                                                       transform * SIMD4(end + offset, 1), against: clipPlanes),
              first != last else { return nil }
        return panePoint(for: (first + last) / 2)
    }

    func pick(at point: CGPoint, kind: SceneDocument.Pick.Kind, in bodies: [EvaluatedBody], radius: Double = 0) -> SceneDocument.Pick? {
        let cursor = SIMD2(Float(point.x), Float(size.height - point.y))
        guard case .solid(let hit)? = ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                                                bodies: bodies, kind: kind, split: split,
                                                                drawableSize: drawableSize, radius: radius) else { return nil }
        return hit
    }
}

struct BlueprintDiameterSelection: Sendable {
    private enum Subshape: Sendable { case edge(DisplayMesh.Edge, radius: Double), face(UInt32) }

    let body: EvaluatedBody
    private let subshape: Subshape

    var source: GeometryService.DiameterSource { if case .edge = subshape { .edge } else { .face } }
    var ordinal: UInt32 { switch subshape { case .edge(let edge, _): edge.key; case .face(let face): face } }

    init?(pick: SceneDocument.Pick, body: EvaluatedBody) {
        guard pick.version == body.version else { return nil }
        let mesh = body.scene.mesh
        let key: String, references: [UInt32: String]
        switch pick.kind {
        case .edge: key = mesh.preferredEdgeReference(pick.key); references = mesh.edgeReferences
        case .face: key = mesh.preferredFaceReference(pick.key); references = mesh.faceReferences
        default: return nil
        }
        guard let ordinal = key.isEmpty ? pick.meshOrdinal : references.first(where: { $0.value == key })?.key else { return nil }
        if pick.kind == .edge {
            guard let edge = mesh.edges.first(where: { $0.key == ordinal }), edge.role != .seam,
                  let circle = mesh.circularEdges.first(where: { $0.key == ordinal }) else { return nil }
            subshape = .edge(edge, radius: circle.radius)
        } else {
            guard !mesh.planarFaceKeys.contains(ordinal) else { return nil }
            subshape = .face(ordinal)
        }
        self.body = body
    }

    func isShown(withTangentEdges: Bool) -> Bool {
        if case .edge(let edge, _) = subshape, edge.role == .tangent { return withTangentEdges }
        return true
    }

    func callout(using geometry: GeometryService) async -> BlueprintDiameterCallout? {
        switch subshape {
        case .edge(let edge, let radius):
            return BlueprintDiameterCallout(diameter: 2 * radius, anchor: .edge(.init(mesh: body.scene.mesh, edges: [edge])))
        case .face(let ordinal):
            guard let diameter = try? await geometry.diameter(of: body.scene.solid, key: "", source: .face, meshOrdinal: ordinal) else { return nil }
            return BlueprintDiameterCallout(diameter: diameter, anchor: .face(.init(mesh: body.scene.mesh, faces: [ordinal])))
        }
    }
}

struct BlueprintDiameterReference: Hashable, Sendable {
    enum Reference: Hashable, Sendable {
        case key(String)
        case ordinal(UInt32, mesh: UUID)
    }

    let bodyID: CADID
    let source: GeometryService.DiameterSource
    let reference: Reference

    func resolve(in bodies: [EvaluatedBody]) -> BlueprintDiameterSelection? {
        guard let body = bodies.first(where: { $0.id == bodyID }) else { return nil }
        let pick: SceneDocument.Pick
        switch reference {
        case .key(let key):
            pick = .init(kind: source.pickKind, version: body.version, key: key)
        case .ordinal(let ordinal, let mesh):
            guard body.scene.mesh.id == mesh else { return nil }
            pick = .init(kind: source.pickKind, version: body.version, key: "", meshOrdinal: ordinal)
        }
        return BlueprintDiameterSelection(pick: pick, body: body)
    }
}

extension BlueprintDiameterReference {
    init(_ selection: BlueprintDiameterSelection) {
        let mesh = selection.body.scene.mesh
        let references = selection.source == .edge ? mesh.edgeReferences : mesh.faceReferences
        self.init(bodyID: selection.body.id, source: selection.source,
                  reference: references[selection.ordinal].map(Reference.key) ?? .ordinal(selection.ordinal, mesh: mesh.id))
    }
}

struct BlueprintDiameterCallout: Sendable {
    fileprivate enum Anchor: Sendable { case edge(BlueprintEdgeAnchors), face(BlueprintFaceAnchors) }
    let diameter: Double
    fileprivate let anchor: Anchor

    func visiblePoint(in projection: BlueprintProjection, on version: BodyVersion, bodies: [EvaluatedBody]) -> CGPoint? {
        switch anchor {
        case .edge(let edge): edge.visiblePoint(in: projection, on: version, bodies: bodies)
        case .face(let face): face.visiblePoint(in: projection, on: version, bodies: bodies)
        }
    }
}

struct BlueprintHoleCallout: Sendable {
    struct Source: Sendable {
        private let bodies: [EvaluatedBody]
        private let hole: HoleParameters
        private let part: PartEvaluation
        private let versions: [BodyVersion]
        private let includesExistingSeed: Bool

        var meshes: [UUID] { bodies.map { $0.scene.mesh.id } }

        init?(hole: HoleParameters, from version: BodyVersion, bodies: [EvaluatedBody], in part: PartEvaluation) {
            self.init(hole: hole, from: [version], bodies: bodies, in: part)
        }

        init?(hole: HoleParameters, from versions: [BodyVersion], bodies: [EvaluatedBody], in part: PartEvaluation,
              includesExistingSeed: Bool = false) {
            guard !bodies.isEmpty, let version = versions.first,
                  versions.allSatisfy({ part.versions[$0] != nil }) else { return nil }
            if let index = bodies.firstIndex(where: { $0.id == version.bodyId }), index > 0 {
                var ordered = bodies
                let original = ordered.remove(at: index)
                ordered.insert(original, at: 0)
                self.bodies = ordered
            } else {
                self.bodies = bodies
            }
            self.hole = hole
            self.part = part
            self.versions = versions
            self.includesExistingSeed = includesExistingSeed
        }

        func verify(using geometry: GeometryService) async throws -> BlueprintHoleCallout? {
            var openings: [Opening] = []
            for body in bodies {
                try Task.checkCancellation()
                var sourceBody = body
                var placement: BlueprintRigidPlacement?
                if let authored = part.versions[body.version], authored.scene.mesh.id != body.scene.mesh.id,
                   part.assembledBody(body.version)?.scene.mesh.id == body.scene.mesh.id,
                   let pose = part.assembly.placements[body.id] {
                    sourceBody = authored
                    placement = BlueprintRigidPlacement(rotation: pose.rotation, translation: pose.translation)
                }
                let history = BodyFeatureGraph(of: sourceBody, in: part)
                let paths = try versions.filter(history.contains).flatMap { version -> [BlueprintHolePath] in
                    do { return try BlueprintHolePath.resolve(from: version, to: sourceBody, in: part, history: history) }
                    catch is CancellationError { throw CancellationError() }
                    catch { return [] }
                }
                for path in paths {
                    let retainedOffsets: Set<Int>?
                    do {
                        try Task.checkCancellation()
                        switch try await path.cavityRetention(using: geometry) {
                        case .unchanged: retainedOffsets = nil
                        case .changed: continue
                        case .clipped(let positions):
                            guard !positions.retained.isEmpty else { continue }
                            retainedOffsets = positions.retained
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        continue
                    }
                    let frame = placement?.frame(path.frame) ?? path.frame
                    let outward = placement?.direction(path.outward) ?? path.outward
                    if let scoped = path.stackedPositions {
                        let mouths = try await path.verifiedStackedMouths(at: retainedOffsets ?? scoped, using: geometry)
                        for group in BlueprintHolePath.StackedMouth.groups(mouths) {
                            guard let style = group.first?.style else { continue }
                            let centers = group.map { placement?.point($0.world) ?? $0.world }
                            let anchors = BlueprintHoleAnchors(worldCenters: centers, radius: style.radius, outward: outward, mesh: body.scene.mesh)
                            guard !anchors.isEmpty else { continue }
                            // Drawing leaders belong to the new copies. Selection also marks the original
                            // seed if its entry rim still exists on the final mesh.
                            let seed = frame.world(hole.center * path.lengthScale)
                            let pitch = hole.pitchCenter(in: frame, scale: path.lengthScale)
                            let selection = BlueprintHoleAnchors(worldCenters: includesExistingSeed ? [seed] + centers : centers,
                                radius: style.radius, outward: outward, mesh: body.scene.mesh, pitchCenter: pitch, seed: seed)
                            let verified = style.usesAuthoredDimensions
                                ? try await path.verifiesAllPresetPositions(Set(group.map(\.position)), using: geometry) : false
                            openings.append(Opening(version: body.version, anchors: anchors, outward: outward, lengthScale: path.lengthScale,
                                                    angularSense: path.angularSense, copyLabels: path.copyLabels, retainedCount: group.count,
                                                    verifiedPreset: verified ? hole.preset : nil, stackedStyle: style, diagnostics: path.diagnostics, selection: selection))
                        }
                        continue
                    }
                    let anchors = BlueprintHoleAnchors(parameters: hole, frame: frame, mesh: body.scene.mesh,
                                                       sketchCenters: path.sketchCenters, diagnostics: path.diagnostics,
                                                       lengthScale: path.lengthScale, retainedOffsets: retainedOffsets)
                    guard !anchors.isEmpty else { continue }
                    let verifiedPreset = try await path.verifiesAllPresetPositions(retainedOffsets, using: geometry) ? hole.preset : nil
                    openings.append(Opening(version: body.version, anchors: anchors, outward: outward,
                                            lengthScale: path.lengthScale, angularSense: path.angularSense,
                                            copyLabels: path.copyLabels, retainedCount: retainedOffsets?.count, verifiedPreset: verifiedPreset,
                                            stackedStyle: nil, diagnostics: path.diagnostics))
                }
            }
            try Task.checkCancellation()
            guard !openings.isEmpty else { return nil }
            return BlueprintHoleCallout(hole: hole, openings: openings, includesExistingSeed: includesExistingSeed)
        }
    }

    private struct Opening: Sendable {
        let version: BodyVersion
        let anchors: BlueprintHoleAnchors
        let outward: SIMD3<Double>
        let lengthScale: Double
        let angularSense: Double
        let copyLabels: [String]
        let retainedCount: Int?
        let verifiedPreset: HolePreset?
        let stackedStyle: BlueprintHolePath.StackedMouth.Style?
        let diagnostics: CutPatternDiagnostics?
        var selection: BlueprintHoleAnchors? = nil
    }

    private let hole: HoleParameters
    private let openings: [Opening]
    var selectionRims: [BlueprintHoleAnchors] { openings.map { $0.selection ?? $0.anchors } }
    private let includesExistingSeed: Bool

    func label(in projection: BlueprintProjection, bodies: [EvaluatedBody], unit: LengthUnit) -> (point: CGPoint, lines: [String])? {
        let eye = SIMD3<Double>(projection.camera.eyeDirection)
        for opening in openings where simd_dot(opening.outward, eye) > 0.05 {
            guard let point = opening.anchors.visiblePoint(in: projection, on: opening.version, bodies: bodies) else { continue }
            let annotation = BlueprintHoleAnnotation(hole: hole, unit: unit, diagnostics: opening.diagnostics,
                                                     lengthScale: opening.lengthScale, angularSense: opening.angularSense,
                                                     retainedCount: opening.retainedCount, verifiedPreset: opening.verifiedPreset,
                                                     includesExistingSeed: includesExistingSeed)
            let measuredLines = if let style = opening.stackedStyle, !style.usesAuthoredDimensions {
                style.measuredLines(count: opening.retainedCount ?? 1, unit: unit,
                                    label: includesExistingSeed ? "Repeated Hole" : hole.sketchDirection == nil ? "Stacked Hole" : "Sketch Plane Hole")
            } else { annotation.lines }
            let lines = opening.copyLabels.isEmpty ? measuredLines
                : [opening.copyLabels.joined(separator: " · ")] + measuredLines
            return (point, lines)
        }
        return nil
    }
}

struct BlueprintHoleAnchors: Sendable {
    private let anchors: BlueprintEdgeAnchors
    var mesh: DisplayMesh { anchors.mesh }
    var edges: [DisplayMesh.Edge] { anchors.edges }
    let centers: [SIMD3<Double>]
    let outward: SIMD3<Double>
    let pitchCenter: SIMD3<Double>?
    let seed: SIMD3<Double>?
    var isEmpty: Bool { anchors.edges.isEmpty }

    init(parameters: HoleParameters, frame: SketchFrame, mesh: DisplayMesh, sketchCenters: [Point2]? = nil,
         diagnostics: CutPatternDiagnostics? = nil, lengthScale: Double = 1, retainedOffsets: Set<Int>? = nil) {
        let guide = HolePlacementGuide(parameters: parameters, frame: frame, sketchCenters: sketchCenters)
        let positions = HoleCutPositions(hole: parameters, diagnostics: diagnostics)
        let active = if let retainedOffsets {
            guide.centers.indices.filter(retainedOffsets.contains).map { guide.centers[$0] }
        } else { positions.centers(in: guide) }
        let centers = active.map { frame.world($0 * lengthScale) }
        let radius = (guide.radii.last ?? parameters.diameter / 2) * lengthScale
        let pitch = parameters.pitchCenter(in: frame, scale: lengthScale)
        self.init(worldCenters: centers, radius: radius, outward: frame.normal, mesh: mesh, pitchCenter: pitch,
                  seed: guide.centers.first.map { frame.world($0 * lengthScale) })
    }

    init(worldCenters: [SIMD3<Double>], radius: Double, outward: SIMD3<Double>, mesh: DisplayMesh,
         pitchCenter: SIMD3<Double>? = nil, seed: SIMD3<Double>? = nil) {
        let centers = worldCenters.map { $0 - mesh.origin }
        let edges = Dictionary(uniqueKeysWithValues: mesh.edges.map { ($0.key, $0) })
        let matching = mesh.circularEdges.compactMap { circle -> (index: Int, edge: DisplayMesh.Edge)? in
            guard abs(circle.radius - radius) <= 1e-6, abs(simd_dot(outward, circle.normal)) >= 1 - 1e-10,
                  let index = centers.firstIndex(where: { simd_distance($0, circle.center) <= 1e-6 }),
                  let edge = edges[circle.key] else { return nil }
            return (index, edge)
        }
        let retained = Set(matching.map(\.index))
        let verified = worldCenters.indices.filter(retained.contains).map { worldCenters[$0] }
        self.centers = verified
        self.outward = outward
        self.pitchCenter = pitchCenter
        self.seed = seed.flatMap { point in verified.contains(point) ? point : nil }
        anchors = BlueprintEdgeAnchors(mesh: mesh, edges: matching.sorted {
            $0.index != $1.index ? $0.index < $1.index : $0.edge.key < $1.edge.key
        }.map(\.edge))
    }

    func visiblePoint(in projection: BlueprintProjection, on version: BodyVersion, bodies: [EvaluatedBody]) -> CGPoint? {
        anchors.visiblePoint(in: projection, on: version, bodies: bodies)
    }
}

private extension Array {
    func evenlySampled(upTo limit: Int) -> [Element] {
        let n = Swift.min(count, limit)
        return n > 0 ? (0..<n).map { self[$0 * count / n] } : []
    }
}

fileprivate struct BlueprintEdgeAnchors: Sendable {
    let mesh: DisplayMesh; let edges: [DisplayMesh.Edge]

    func visiblePoint(in projection: BlueprintProjection, on version: BodyVersion, bodies: [EvaluatedBody]) -> CGPoint? {
        guard let displayed = bodies.first(where: { $0.version == version })?.scene.mesh else { return nil }
        let renderedEdges: [DisplayMesh.Edge]
        if displayed.id == mesh.id { renderedEdges = edges }
        else { renderedEdges = edges.compactMap { edge(withKey: $0.key, in: displayed.edges) } }
        let samplesPerEdge = 6
        let projected = renderedEdges.compactMap { edge -> (edge: UInt32, points: [CGPoint])? in
            var points: [CGPoint] = []
            displayed.forEachDisplaySegment(of: edge) { start, end in
                if let point = projection.clippedMidpoint(from: start, to: end, relativeTo: displayed.origin) { points.append(point) }
            }
            return points.isEmpty ? nil : (edge.key, points.evenlySampled(upTo: samplesPerEdge))
        }
        for sample in 0..<samplesPerEdge {
            for edge in projected where edge.points.indices.contains(sample) {
                let point = edge.points[sample]
                if let hit = projection.pick(at: point, kind: .edge, in: bodies, radius: 0.05),
                   hit.version == version, hit.meshOrdinal == edge.edge { return point }
            }
        }
        return nil
    }

    private func edge(withKey key: UInt32, in orderedEdges: [DisplayMesh.Edge]) -> DisplayMesh.Edge? {
        // The bridge packs display edges in ascending B-rep ordinal order.
        var start = 0, end = orderedEdges.count
        while start < end {
            let middle = start + (end - start) / 2
            if orderedEdges[middle].key < key { start = middle + 1 }
            else { end = middle }
        }
        guard start < orderedEdges.count, orderedEdges[start].key == key else { return nil }
        return orderedEdges[start]
    }
}

struct BlueprintFaceAnchors: Sendable {
    private struct Candidate: Sendable {
        let face: UInt32
        let triangle: [SIMD3<Double>]
        let normal: SIMD3<Float>

        init?(index: Int, in mesh: DisplayMesh) {
            let t = index * 3
            let a = mesh.vertices[Int(mesh.indices[t])], b = mesh.vertices[Int(mesh.indices[t + 1])], c = mesh.vertices[Int(mesh.indices[t + 2])]
            let sum = a.normal + b.normal + c.normal
            guard simd_length_squared(sum) > 1e-6 else { return nil }
            face = mesh.faceKeys[index]
            triangle = [a.position, b.position, c.position]
            normal = simd_normalize(sum)
        }
    }

    private struct Projected {
        let face: UInt32
        let point: CGPoint
        let facing: Float
    }

    private let candidates: [Candidate]
    private let faces: Set<UInt32>
    private let origin: SIMD3<Double>

    var isEmpty: Bool { candidates.isEmpty }

    init(mesh: DisplayMesh, faces: Set<UInt32>, includeEveryFace: Bool = false) {
        self.faces = faces
        origin = mesh.origin
        let orderedFaces = faces.sorted()
        // A close view can isolate any single copy of a patterned taper.
        let sampledFaces = includeEveryFace ? orderedFaces : orderedFaces.evenlySampled(upTo: 8)
        guard !sampledFaces.isEmpty else { candidates = []; return }
        var triangles = Dictionary(uniqueKeysWithValues: sampledFaces.map { ($0, [Int]()) })
        for (index, face) in mesh.faceKeys.enumerated() {
            if index.isMultiple(of: 1024), Task.isCancelled { candidates = []; return }
            triangles[face]?.append(index)
        }
        let samplesPerFace = max(2, 32 / sampledFaces.count)
        candidates = sampledFaces.flatMap { face -> [Candidate] in
            (triangles[face] ?? []).evenlySampled(upTo: samplesPerFace).compactMap { Candidate(index: $0, in: mesh) }
        }
    }

    func visiblePoint(in projection: BlueprintProjection, on version: BodyVersion, bodies: [EvaluatedBody]) -> CGPoint? {
        guard !candidates.isEmpty,
              let displayed = bodies.first(where: { $0.version == version })?.scene.mesh else { return nil }
        let eye = projection.camera.eyeDirection
        func project(_ candidate: Candidate, origin: SIMD3<Double>, minimumFacing: Float) -> Projected? {
            let facing = simd_dot(candidate.normal, eye)
            guard facing > minimumFacing,
                  let point = projection.clippedCenter(of: candidate.triangle, relativeTo: origin) else { return nil }
            return Projected(face: candidate.face, point: point, facing: facing)
        }
        func visible<S: Sequence>(_ candidates: S) -> CGPoint? where S.Element == Projected {
            for candidate in candidates {
                if let hit = projection.pick(at: candidate.point, kind: .face, in: bodies),
                   hit.version == version, hit.meshOrdinal == candidate.face { return candidate.point }
            }
            return nil
        }
        let projected = candidates.compactMap { project($0, origin: origin, minimumFacing: 0.05) }
                                  .sorted { $0.facing > $1.facing }
        if let point = visible(projected.prefix(8)) { return point }

        // A close-up or refined silhouette can expose triangles outside the cached sample.
        // Use the rendered mesh's bounds hierarchy and cap the exact visibility picks across the pane.
        let pane = projection.pane, side = 4
        var regions = [Projected?](repeating: nil, count: side * side)
        let boundsPlanes = projection.faceBoundsPlanes(relativeTo: displayed.origin)
        displayed.pickIndex.triangles.forEach(overlapping: boundsPlanes) { index in
            guard faces.contains(displayed.faceKeys[index]),
                  let triangle = Candidate(index: index, in: displayed),
                  let candidate = project(triangle, origin: displayed.origin, minimumFacing: 1e-6) else { return }
            let column = min(side - 1, Int((candidate.point.x - pane.minX) / pane.width * CGFloat(side)))
            let row = min(side - 1, Int((candidate.point.y - pane.minY) / pane.height * CGFloat(side)))
            let region = row * side + column
            if candidate.facing > (regions[region]?.facing ?? 0) { regions[region] = candidate }
        }
        return visible(regions.compactMap { $0 }.sorted { $0.facing > $1.facing })
    }
}

struct BlueprintCalloutPlacement {
    static let margin: CGFloat = 8
    let box: CGRect; let contact: CGPoint

    static func obstructionClearances(_ boxes: [CGRect]) -> [CGRect] {
        boxes.filter { !$0.isEmpty }.map { $0.insetBy(dx: -4, dy: -4) }
    }

    static func wrappedLines(_ lines: [String], width: CGFloat, measure: (String) -> CGFloat) -> [String] {
        lines.flatMap { line -> [String] in
            let groups = line.components(separatedBy: " · ")
            guard groups.count > 1 else { return [line] }
            var result: [String] = [], row = groups[0]
            for group in groups.dropFirst() {
                let combined = "\(row) · \(group)"
                if measure(combined) <= width { row = combined } else { result.append(row); row = group }
            }
            result.append(row)
            return result
        }
    }

    private static func leadersIntersect(from anchor: CGPoint, to contact: CGPoint,
                                         other: (anchor: CGPoint, contact: CGPoint)) -> Bool {
        func point(_ value: CGPoint) -> SIMD2<Double> { SIMD2(Double(value.x), Double(value.y)) }
        func cross(_ first: SIMD2<Double>, _ second: SIMD2<Double>) -> Double { first.x * second.y - first.y * second.x }
        func straddles(_ first: Double, _ second: Double) -> Bool { min(first, second) <= 0 && max(first, second) >= 0 }

        let a = point(anchor), b = point(contact), c = point(other.anchor), d = point(other.contact)
        let direction = b - a, otherDirection = d - c
        if a == c {
            // Shared anchors can branch, but two leaders along the same ray overlap.
            return cross(direction, otherDirection) == 0 && simd_dot(direction, otherDirection) > 0
        }
        let lower = simd_max(simd_min(a, b), simd_min(c, d))
        let upper = simd_min(simd_max(a, b), simd_max(c, d))
        guard lower.x <= upper.x, lower.y <= upper.y else { return false }
        return straddles(cross(direction, c - a), cross(direction, d - a))
            && straddles(cross(otherDirection, a - c), cross(otherDirection, b - c))
    }

    static func resolve(anchor: CGPoint, boxSize: CGSize, in pane: CGRect,
                        avoiding boxes: [CGRect] = [], leavingVisible anchors: [CGPoint] = [],
                        leavingLeadersVisible leaders: [(anchor: CGPoint, contact: CGPoint)] = []) -> Self? {
        let available = pane.insetBy(dx: margin, dy: margin)
        guard pane.contains(anchor), boxSize.width > 0, boxSize.height > 0,
              boxSize.width <= available.width, boxSize.height <= available.height else { return nil }
        func clipPlanes(_ box: CGRect) -> [SIMD4<Double>] {
            [SIMD4<Double>(1, 0, 0, -Double(box.minX)), SIMD4<Double>(-1, 0, 0, Double(box.maxX)),
             SIMD4<Double>(0, 1, 0, -Double(box.minY)), SIMD4<Double>(0, -1, 0, Double(box.maxY))]
        }
        let occupied = obstructionClearances(boxes)
        guard !occupied.contains(where: { $0.contains(anchor) }) else { return nil }
        let leaderObstructions = occupied.map(clipPlanes)
        let visibleLeaders = leaders.map {
            (SIMD4(Double($0.anchor.x), Double($0.anchor.y), 0, 1),
             SIMD4(Double($0.contact.x), Double($0.contact.y), 0, 1))
        }
        let leaderStart = SIMD4(Double(anchor.x), Double(anchor.y), 0, 1)
        func placement(x: CGFloat, y: CGFloat) -> Self? {
            let origin = CGPoint(x: min(available.maxX - boxSize.width, max(available.minX, x)),
                                 y: min(available.maxY - boxSize.height, max(available.minY, y)))
            let box = CGRect(origin: origin, size: boxSize)
            let markerClearance = box.insetBy(dx: -3, dy: -3)
            guard !markerClearance.contains(anchor), !anchors.contains(where: markerClearance.contains),
                  !occupied.contains(where: box.intersects) else { return nil }
            if !visibleLeaders.isEmpty {
                let planes = clipPlanes(markerClearance)
                guard !visibleLeaders.contains(where: { ViewportClip.segment($0.0, $0.1, against: planes) != nil }) else {
                    return nil
                }
            }

            let straightEdges = box.insetBy(dx: min(4, box.width / 2), dy: min(4, box.height / 2))
            let contact: CGPoint
            if anchor.x < box.minX || anchor.x > box.maxX {
                contact = CGPoint(x: anchor.x < box.minX ? box.minX : box.maxX,
                                  y: min(straightEdges.maxY, max(straightEdges.minY, anchor.y)))
            } else {
                contact = CGPoint(x: min(straightEdges.maxX, max(straightEdges.minX, anchor.x)),
                                  y: anchor.y < box.minY ? box.minY : box.maxY)
            }
            let leaderEnd = SIMD4(Double(contact.x), Double(contact.y), 0, 1)
            guard !leaderObstructions.contains(where: {
                ViewportClip.segment(leaderStart, leaderEnd, against: $0) != nil
            }), !leaders.contains(where: {
                leadersIntersect(from: anchor, to: contact, other: $0)
            }) else { return nil }
            return Self(box: box, contact: contact)
        }

        let clearance: CGFloat = 16
        let sideX = [anchor.x + clearance, anchor.x - boxSize.width - clearance]
        let sideY = [anchor.y - boxSize.height - clearance, anchor.y + clearance]
        for y in sideY {
            for x in sideX {
                if let result = placement(x: x, y: y) { return result }
            }
        }
        let centerX = anchor.x - boxSize.width / 2
        let centerY = anchor.y - boxSize.height / 2
        for x in sideX {
            if let result = placement(x: x, y: centerY) { return result }
        }
        for y in sideY {
            if let result = placement(x: centerX, y: y) { return result }
        }
        // In a narrow pane, both side preferences may clamp to the same column.
        // Try the free space beside each obstacle without searching a grid of the pane.
        for box in occupied {
            for y in [box.minY - boxSize.height - 1, box.maxY + 1] {
                for x in [centerX] + sideX {
                    if let result = placement(x: x, y: y) { return result }
                }
            }
            for x in [box.minX - boxSize.width - 1, box.maxX + 1] {
                for y in [centerY] + sideY {
                    if let result = placement(x: x, y: y) { return result }
                }
            }
        }
        return nil
    }
}

private struct BlueprintCalloutLabel {
    let tint: Color
    let resolve: @Sendable (BlueprintProjection) -> (point: CGPoint, lines: [String])?

    init(tint: Color, resolve: @escaping @Sendable (BlueprintProjection) -> (point: CGPoint, lines: [String])?) {
        self.tint = tint; self.resolve = resolve
    }

    init(tint: Color, lines: [String], anchorPoint: @escaping @Sendable (BlueprintProjection) -> CGPoint?) {
        self.init(tint: tint) { projection in anchorPoint(projection).map { ($0, lines) } }
    }
}

struct BlueprintCalloutSignature: Equatable {
    // Anchors arrive after their request. Only resolved requests have a label to place.
    let requests: [AnyHashable]
    let meshes: [UUID]
    let unit: LengthUnit

    init<R: Hashable>(requests: [R], isResolved: (R) -> Bool, meshes: [UUID], unit: LengthUnit) {
        self.requests = requests.filter(isResolved).map { AnyHashable($0) }
        self.meshes = meshes
        self.unit = unit
    }
}

private struct BlueprintCallouts: View {
    private struct SolveKey: Equatable {
        let camera: Camera
        let split: Double
        let size: CGSize
        let displayScale: CGFloat
        let signature: BlueprintCalloutSignature
        let obstructions: [CGRect]
    }
    private struct ResolvedCallout {
        let tint: Color
        let point: CGPoint
        let lines: [String]
    }

    @ObservedObject var viewportCamera: ViewportCamera
    let split: Double
    let style: WorkspaceStyle
    let labels: [BlueprintCalloutLabel]
    let labelSignature: BlueprintCalloutSignature
    let obstructions: [CGRect]
    @Environment(\.displayScale) private var displayScale
    @State private var canvasSize = CGSize.zero
    @State private var resolved: (key: SolveKey, pane: CGRect, items: [ResolvedCallout])?
    @State private var lastCamera: Camera?

    var body: some View {
        let camera = viewportCamera.value
        let key = SolveKey(camera: camera, split: split, size: canvasSize, displayScale: displayScale,
                           signature: labelSignature, obstructions: obstructions)
        Canvas { context, _ in
            guard let resolved, resolved.key.camera == camera, resolved.key.split == split else { return }
            let pane = resolved.pane, padding = CGSize(width: 6, height: 4)
            let width = pane.width - 2 * (BlueprintCalloutPlacement.margin + padding.width)
            guard width > 0 else { return }
            let font = Font.system(.caption, design: .monospaced)
            let idealSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            let anchors = resolved.items.map(\.point)
            var occupied = obstructions, leaders: [(anchor: CGPoint, contact: CGPoint)] = []
            var ink = context
            ink.clip(to: Path(pane))
            for item in resolved.items {
                let wrapped = BlueprintCalloutPlacement.wrappedLines(item.lines, width: width) {
                    ink.resolve(Text($0).font(font)).measure(in: idealSize).width
                }
                let text = ink.resolve(Text(wrapped.joined(separator: "\n")).font(font).foregroundStyle(item.tint))
                let textSize = text.measure(in: CGSize(width: width, height: .greatestFiniteMagnitude))
                let boxSize = CGSize(width: min(width, ceil(textSize.width)) + 2 * padding.width,
                                     height: ceil(textSize.height) + 2 * padding.height)
                guard let placement = BlueprintCalloutPlacement.resolve(anchor: item.point, boxSize: boxSize, in: pane,
                                                                        avoiding: occupied, leavingVisible: anchors,
                                                                        leavingLeadersVisible: leaders) else { continue }
                occupied.append(placement.box)
                leaders.append((item.point, placement.contact))
                var leader = Path(); leader.move(to: item.point); leader.addLine(to: placement.contact)
                ink.stroke(leader, with: .color(item.tint.opacity(0.8)), lineWidth: 1)
                ink.fill(Path(roundedRect: placement.box, cornerRadius: 4), with: .color(style.paper.opacity(0.96)))
                ink.draw(text, in: placement.box.insetBy(dx: padding.width, dy: padding.height))
            }
        }
        .onGeometryChange(for: CGSize.self, of: \.size) { canvasSize = $0 }
        .task(id: key) {
            guard canvasSize.width > 0, canvasSize.height > 0 else { return }
            let cameraMoved = lastCamera != nil && lastCamera != camera
            lastCamera = camera
            if cameraMoved {
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            }
            let resolvers = labels.map(\.resolve), tints = labels.map(\.tint)
            let scale = displayScale, size = canvasSize, split = split, obstructions = obstructions
            let worker = Task.detached(priority: .userInitiated) { () -> (CGRect, [(Int, CGPoint, [String])])? in
                guard !Task.isCancelled,
                      let projection = BlueprintProjection(camera: camera, split: split, size: size,
                                                           displayScale: scale, avoiding: obstructions) else { return nil }
                var found: [(Int, CGPoint, [String])] = []
                for (index, resolve) in resolvers.enumerated() {
                    if Task.isCancelled { return nil }
                    if let match = resolve(projection) { found.append((index, match.point, match.lines)) }
                }
                return (projection.pane, found)
            }
            let output = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            if let (pane, found) = output {
                resolved = (key, pane, found.map { ResolvedCallout(tint: tints[$0.0], point: $0.1, lines: $0.2) })
            } else {
                resolved = nil
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

enum BlueprintChamferAnnotation: Sendable {
    case symmetric(Double), twoDistances(Double, Double), distanceAngle(Double, Double)

    init?(_ parameters: Feature.Parameters, lengthScale: Double = 1) {
        switch parameters {
        case .chamfer(let d): self = .symmetric(d * lengthScale)
        case .twoDistanceChamfer(let p): self = .twoDistances(p.distance * lengthScale, p.otherDistance * lengthScale)
        case .distanceAngleChamfer(let p): self = .distanceAngle(p.distance * lengthScale, p.angle)
        default: return nil
        }
    }

    var usesAngle: Bool { if case .distanceAngle = self { return true }; return false }

    func label(unit: LengthUnit) -> String {
        func length(_ v: Double) -> String { Dimensions.format(v, unit: unit) }
        switch self {
        case .symmetric(let d): return String(localized: "Chamfer \(length(d)) \(unit.rawValue)")
        case .twoDistances(let a, let b): return String(localized: "Chamfer \(length(a)) × \(length(b)) \(unit.rawValue)")
        case .distanceAngle(let d, let a): return String(localized: "Chamfer \(length(d)) \(unit.rawValue) × \(Dimensions.formatAngle(a))°")
        }
    }
}

extension SceneDocument {
    var featureTrail: [Feature] {
        let features = part.package.manifest.features
        let records = Dictionary(uniqueKeysWithValues: features.map { ($0.id, $0) })
        func upstream(from root: CADID?) -> Set<CADID> {
            var identifiers: Set<CADID> = [], pending = root.map { [$0] } ?? []
            while let id = pending.popLast() {
                guard let feature = records[id], identifiers.insert(id).inserted else { continue }
                pending.append(contentsOf: feature.inputs.compactMap(\.producer))
            }
            return identifiers
        }
        let bodyRoot = focusedBody?.version.featureId ?? visibleGeometry.last?.version.featureId
        var included = upstream(from: bodyRoot)
        if let selectedFeature, !included.contains(selectedFeature) { included = upstream(from: selectedFeature) }
        return features.filter { included.contains($0.id) }
    }
}

extension Feature.Parameters {
    var workspaceIcon: String {
        switch self {
        case .sketch: "pencil.and.outline"
        case .extrude(let p): p.mode == .cut ? "scissors" : "cube"
        case .revolve: "arrow.trianglehead.clockwise.rotate.90"
        case .hole: "circle.dotted.circle"
        case .thread: "nut"
        case .leadScrew: "screw"
        case .spurGear: "gearshape"
        case .gearRack: "arrow.left.and.right"
        case .spatial(.path): "point.3.connected.trianglepath.dotted"
        case .spatial: "square.3.layers.3d"
        case .helicalCoil: "tornado"
        case .matchingNut: "nut"
        case .sheetMetal: "angle"
        case .socketHeadFastener: "wrench.and.screwdriver.fill"
        case .boolean: "square.on.square"
        case .chamfer, .twoDistanceChamfer, .distanceAngleChamfer: "triangle"
        case .transform: "move.3d"
        case .bodyScale: "arrow.up.left.and.arrow.down.right"
        case .bodyPattern: "square.grid.2x2"
        case .pathPattern: "point.topleft.down.to.point.bottomright.curvepath"
        case .pointPattern: "circle.grid.3x3"
        case .repeatFeature: "square.dashed.inset.filled"
        case .bodyMirror: "rectangle.split.2x1"
        case .bodyInstance: "link"
        case .fittedPart: "shippingbox"
        case .bodySplit: "square.split.2x1"
        case .shell: "cube.transparent"
        case .draft: "angle"
        case .loft, .hollowLoft, .loftOnBody: "square.stack.3d.up"
        case .sweep: "point.topleft.down.to.point.bottomright.curvepath"
        case .fillet, .cornerFillet, .variableFillet: "link"
        case .localFace(let edit) where edit.operation == .wrap: "textformat"
        case .localFace(let edit) where edit.operation == .diameter: "circle.dashed"
        case .localFace(let edit) where edit.operation == .tilt: "angle"
        case .localFace(let edit): edit.operation == .move ? "arrow.up.and.down.square" : "bandage"
        case .importSTEP: "square.and.arrow.down"
        }
    }
}
