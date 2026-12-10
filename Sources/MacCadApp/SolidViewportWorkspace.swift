import MacCadCore
import MacCadSketch
import SwiftUI
import simd

struct SolidViewportWorkspace: View {
    private struct SectionRequest: Equatable {
        struct Source: Equatable { let body: BodyVersion; let solid: ObjectIdentifier }
        let plane: ViewportSection.Plane; let offset: Double; let sources: [Source]
    }
    private struct SectionResult { let request: SectionRequest; var geometry: ViewportSectionGeometry?; var error: String? }
    private struct BlueprintRequest: Equatable {
        enum Source: Equatable { case feature(CADID), diameter(BodyVersion, GeometryService.DiameterSource, UInt32) }
        let source: Source; let mesh: UUID
    }
    private struct BlueprintResult { let request: BlueprintRequest; let anchors: BlueprintAnchors }

    @ObservedObject var document: SceneDocument
    @ObservedObject var viewportCamera: ViewportCamera
    @Binding var split: Double?
    @Binding var section: ViewportSection?
    let style: WorkspaceStyle
    let trail: [Feature]
    @State private var showHistory = true
    @State private var trailPosition: CADID?
    @State private var sectionResult: SectionResult?
    @State private var sectionAlignment: SceneDocument.Pick?
    @State private var sectionAlignmentError: String?
    @State private var sectionFocus: CADID?
    @State private var sectionControlsFrame = CGRect.zero
    @State private var blueprintResult: BlueprintResult?
    @State private var showBlueprintDimensions = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let bodies = document.visibleGeometry, bounds = bodies.map(\.scene.properties)
        let activeSection = !document.showsSketchCanvas && !bodies.isEmpty ? section : nil
        let dimensionBodies = split != nil && activeSection == nil ? document.blueprintDimensionBodies : []
        let dimensions = BlueprintDimensions(bounds: dimensionBodies.map(\.scene.properties))
        let blueprint = split != nil && activeSection == nil ? blueprintAnnotation(in: bodies) : nil
        let blueprintFeature = blueprint?.feature
        let blueprintRequest = blueprint.map { BlueprintRequest(source: $0.source, mesh: $0.feature.mesh.id) }
        let sampledBodies = activeSection.map { plane in bodies.filter { plane.intersects($0.scene.properties) } } ?? []
        let request = activeSection.map {
            SectionRequest(plane: $0.plane, offset: $0.offset,
                           sources: sampledBodies.map { .init(body: $0.version, solid: ObjectIdentifier($0.scene.solid)) })
        }
        let result = sectionResult.flatMap { $0.request == request ? $0 : nil }
        let focusedSlice = result?.geometry?.surfaces.first { $0.body.bodyId == sectionFocus }
        GeometryReader { geometry in
            ZStack(alignment: .topTrailing) {
                MetalViewport(document: document, viewportCamera: viewportCamera, blueprintSplit: split, section: activeSection, sectionGeometry: result?.geometry,
                              focusedSectionBody: focusedSlice?.body, changeSplit: { split = $0 },
                              toggleFeatureTrail: { showHistory.toggle() })
                if !document.editing, let reading = viewportReading, let span = reading.span {
                    MeasurementSpanOverlay(span: span, annotation: reading.formatted(in: document.unit),
                                           camera: viewportCamera.value, split: split, section: activeSection, style: style,
                                           marksCenters: document.measuresCircleCenters,
                                           tint: reading.mode == .wallThickness ? style.linear : nil)
                }
                if !document.editing, let centroid = document.viewportMassCentroid { massCenterGuide(at: centroid, section: activeSection) }
                if !document.editing, let pitchCircle = document.viewportPitchCircle {
                    PitchCircleOverlay(measurement: pitchCircle, unit: document.unit, camera: viewportCamera.value,
                                       split: split, section: activeSection, style: style)
                }
                if let guide = document.viewportBodyPatternGuide { bodyPatternGuide(guide, section: activeSection) }
                let alignmentAxes = document.circularAlignmentGuides
                if !alignmentAxes.isEmpty { circularAlignmentGuide(alignmentAxes, section: activeSection) }
                if document.showsVariableFilletGuide, let ends = document.orientedVariableFilletEndpoints {
                    variableFilletGuide(start: ends.start.point, end: ends.end.point, section: activeSection)
                }
                if let split {
                    if showBlueprintDimensions, let dimensions {
                        BlueprintDimensionsOverlay(dimensions: dimensions, scope: dimensionScope(dimensionBodies),
                                                   camera: viewportCamera.value, split: split, unit: document.unit, style: style,
                                                   topClearance: dimensionTopClearance)
                    }
                    if let blueprintFeature, let blueprintResult, blueprintResult.request == blueprintRequest {
                        blueprintCallout(blueprintFeature, anchors: blueprintResult.anchors, split: split, bodies: bodies)
                    }
                    divider(width: geometry.size.width, height: geometry.size.height, fraction: split)
                    HStack { lensLabel("Shaded"); Spacer(); lensLabel(activeSection == nil ? "Blueprint" : "Section") }
                        .padding(.horizontal, 12).padding(.top, 12).allowsHitTesting(false)
                }
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .trailing, spacing: 8) {
                        HStack(spacing: 8) {
                            Button { split = split == nil ? 0.5 : nil } label: {
                                toggleLabel("Blueprint", systemImage: "rectangle.split.2x1", active: split != nil)
                            }
                            .accessibilityLabel("Blueprint")
                            .accessibilityAddTraits(split == nil ? [] : .isSelected)
                            .help(split == nil ? "Open the Blueprint comparison" : "Close the Blueprint comparison")
                            Button {
                                if section != nil { section = nil }
                                else if let extent = ViewportSection.Axis.y.extent(of: bounds) {
                                    section = ViewportSection(offset: (extent.lowerBound + extent.upperBound) / 2,
                                                              keepPositive: viewportCamera.value.eyeDirection.y <= 0)
                                }
                            } label: {
                                Label("Section", systemImage: "square.split.bottomrightquarter")
                                    .foregroundStyle(activeSection == nil ? Color.primary : style.linear)
                            }
                            .accessibilityLabel(section == nil ? "Show Section" : "Hide Section")
                            .help("Inspect an interior section through visible bodies")
                            .disabled(section == nil && bodies.isEmpty)
                            if let split { dimensionControls(dimensions, split: split, sectionActive: activeSection != nil, viewport: geometry.size) }
                        }
                        .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        if let activeSection {
                            SectionControls(section: activeSection, bounds: bounds, unit: document.unit,
                                            geometry: result?.geometry, error: sectionAlignmentError ?? result?.error,
                                            bodyNames: BodyDisplayNames(document.displayPart.package.manifest.bodies),
                                            focusedBody: focusedSlice?.body.bodyId, eyeDirection: viewportCamera.value.eyeDirection,
                                            canAlignToFace: document.sectionAlignmentPick != nil,
                                            isAligningToFace: sectionAlignment != nil,
                                            alignToFace: { sectionAlignmentError = nil; sectionAlignment = document.sectionAlignmentPick },
                                            update: { sectionAlignment = nil; sectionAlignmentError = nil; section = $0 },
                                            lookAtSection: { document.lookAtSection(activeSection, animated: !reduceMotion) },
                                            focusCut: { sectionFocus = $0 }, fitCut: {
                                                if let focusedSlice { fitSectionCut(focusedSlice, plane: activeSection, size: geometry.size) }
                                            })
                        }
                    }
                    ViewOrientationControl(camera: viewportCamera.value, style: style) { document.orient($0, animated: !reduceMotion) }
                }
                .padding(.trailing, 12).padding(.top, split == nil ? 12 : 40)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("Solid viewport")) } action: { sectionControlsFrame = $0 }
            }
            .overlay(alignment: .topLeading) {
                if document.showsBodyIsolation {
                    Button("Exit Isolation", systemImage: "scope", action: document.exitBodyIsolation)
                        .help("Restore the previous view and saved visibility")
                        .padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.leading, 12).padding(.top, split == nil ? 58 : 86)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let prompt = activePickPrompt { pickPrompt(prompt.message, icon: prompt.icon, tint: prompt.tint) }
            }
            .overlay(alignment: .bottomTrailing) {
                let availableWidth = geometry.size.width - 24
                if !trail.isEmpty, availableWidth >= 38 { featureRail(trail, maxWidth: min(availableWidth, 480)).padding(12) }
            }
            .coordinateSpace(name: "Solid viewport")
        }
        .task(id: request) { guard let request, let activeSection else { return }; await sample(request, plane: activeSection, bodies: sampledBodies) }
        .task(id: sectionAlignment) {
            guard let pick = sectionAlignment, section != nil else { return }
            do {
                if let aligned = try await document.sectionAligned(to: pick), !Task.isCancelled,
                   sectionAlignment == pick, section != nil { section = aligned }
            } catch {
                if !Task.isCancelled, sectionAlignment == pick { sectionAlignmentError = error.localizedDescription }
            }
            if !Task.isCancelled, sectionAlignment == pick { sectionAlignment = nil }
        }
        .onChange(of: section == nil) { _, closed in if closed { sectionFocus = nil; sectionAlignment = nil; sectionAlignmentError = nil } }
        .onChange(of: result?.geometry?.id) { _, id in if id != nil && focusedSlice == nil { sectionFocus = nil } }
        .task(id: blueprintRequest) {
            guard let blueprintFeature, let blueprintRequest else { blueprintResult = nil; return }
            let geometry = document.geometry
            let worker = Task.detached(priority: .userInitiated) { try? await blueprintFeature.makeAnchors(using: geometry) }
            let anchors = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { blueprintResult = anchors.map { BlueprintResult(request: blueprintRequest, anchors: $0) } }
        }
    }

    private func toggleLabel(_ title: String, systemImage: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Label(title, systemImage: systemImage)
            if active { Image(systemName: "checkmark").font(.caption2.weight(.semibold)).accessibilityHidden(true) }
        }
        .foregroundStyle(active ? style.linear : Color.primary)
    }

    private var activePickPrompt: (message: String, icon: String, tint: Color)? {
        if let prompt = document.patternCenterPickPrompt { return (prompt, "scope", style.count) }
        if let plane = document.vertexPlane, !plane.ready { return (plane.focus.prompt, "scope", style.count) }
        if document.isPickingProfileContour { return ("Click an outline to toggle its contour. Choose Done Picking to finish.", "cursorarrow", style.linear) }
        if document.isPickingRevolveAxisEdge { return ("Click a straight edge in the profile plane.", "cursorarrow", style.count) }
        if document.isPickingDraftWalls { return ("Click a wall to toggle it. Choose Done Picking Walls to finish.", "cursorarrow", style.linear) }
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
        if let role = document.bodyPickRole {
            let name = document.command?.bodyRoleTitle(role) ?? role.rawValue
            return ("Click a visible body for the \(name.lowercased()).", "cursorarrow", role == .target ? style.linear : style.count)
        }
        if document.showsModelInputs, let command = document.command, command.kind == .loft {
            return ("Pick a sketch for Section \(command.loftSectionIndex + 1).", "cursorarrow", style.linear)
        }
        if document.showsModelInputs, let command = document.command, command.kind == .sweep {
            let isSection = command.sweep.picking == .section
            return (isSection ? "Pick a circle, rectangle, or rounded rectangle section." : "Pick the first path segment at the section center.",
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
            } label: { Image(systemName: "viewfinder") }
            .accessibilityLabel("Fit Dimensions in Blueprint")
            .help(region == nil ? "Widen the Blueprint pane to fit the model." : "Frame the dimensioned geometry in Blueprint.")
            .disabled(region == nil)
        }
    }

    private func dimensionFitRegion(split: Double, viewport: CGSize) -> CGRect? {
        guard let pane = BlueprintProjection(camera: viewportCamera.value, split: split, size: viewport, displayScale: displayScale)?.pane else { return nil }
        let top = dimensionTopClearance + 20, width = pane.width - 82, height = pane.maxY - top - 108
        return width >= 52 && height >= 52 ? CGRect(x: pane.minX + 32, y: top, width: width, height: height) : nil
    }

    private var viewportReading: MeasurementReading? {
        if case .reading(let reading) = document.measurement { return reading }
        guard let clearance = document.viewportClearance, clearance.overlapVolume == 0 else { return nil }
        return clearance.distanceReading
    }

    private func fitSectionCut(_ slice: ViewportSectionGeometry.Slice, plane: ViewportSection, size: CGSize) {
        let viewport = CGRect(origin: .zero, size: size), pixelWidth = Int((size.width * displayScale).rounded())
        let pane = ViewportDivider(split, drawableWidth: pixelWidth)?.pane(in: viewport, blueprint: true) ?? viewport
        document.fitSectionCut(slice, plane: plane, viewport: size,
                               region: ViewportSection.framingRegion(in: pane, avoiding: sectionControlsFrame))
    }

    private enum BlueprintAnchors: Sendable {
        case hole(BlueprintHoleAnchors), face(BlueprintFaceAnchors), diameter(BlueprintDiameterCallout)
    }

    private enum BlueprintFeature: Sendable {
        case hole(HoleParameters, BlueprintHolePath, CutPatternDiagnostics?)
        case fillet(Double, Double?, BlueprintFacePath)
        case chamfer(BlueprintChamferAnnotation, BlueprintFacePath)
        case draft(Double, BlueprintFacePath, walls: Set<String>)
        case diameter(BlueprintDiameterSelection)

        var mesh: DisplayMesh {
            switch self {
            case .hole(_, let path, _): path.body.scene.mesh
            case .fillet(_, _, let path), .chamfer(_, let path), .draft(_, let path, _): path.body.scene.mesh
            case .diameter(let selection): selection.body.scene.mesh
            }
        }

        func makeAnchors(using geometry: GeometryService) async throws -> BlueprintAnchors? {
            switch self {
            case .hole(let parameters, let path, let diagnostics):
                guard try await path.retainsCavity(using: geometry) else { return nil }
                return .hole(BlueprintHoleAnchors(parameters: parameters, frame: path.placement.frame(path.frame),
                                                  mesh: path.body.scene.mesh, sketchCenters: path.sketchCenters, diagnostics: diagnostics))
            case .fillet(_, _, let path): return try await .face(path.filletAnchors(using: geometry))
            case .chamfer(_, let path): return try await .face(path.chamferAnchors(using: geometry))
            case .draft(_, let path, let walls): return try await .face(path.draftAnchors(walls: walls, using: geometry))
            case .diameter(let selection): return await selection.callout(using: geometry).map(BlueprintAnchors.diameter)
            }
        }
    }

    private func blueprintAnnotation(in bodies: [EvaluatedBody])
        -> (source: BlueprintRequest.Source, feature: BlueprintFeature)? {
        guard document.measurementMode == nil else { return nil }
        if !document.editing, document.picks.count == 1, let pick = document.picks.first,
           let body = bodies.first(where: { $0.version == pick.version }),
           let selection = BlueprintDiameterSelection(pick: pick, body: body),
           selection.isShown(withTangentEdges: document.viewportShowsTangentEdges) {
            return (.diameter(body.version, selection.source, selection.ordinal), .diameter(selection))
        }
        return selectedBlueprintFeature(in: bodies).map { (.feature($0.id), $0.feature) }
    }

    private func selectedBlueprintFeature(in bodies: [EvaluatedBody]) -> (id: CADID, feature: BlueprintFeature)? {
        let part: PartEvaluation, id: CADID
        if let command = document.command, [.draft, .hole, .fillet, .chamfer].contains(command.kind),
           let preview = document.preview, document.confirmation == nil, document.showsUncommittedGeometry {
            part = preview.result; id = command.id
        } else if !document.editing, let selected = document.selectedFeature {
            part = document.part; id = selected
        } else { return nil }
        guard part.states[id] == .valid, let feature = part.package.manifest.features.first(where: { $0.id == id }),
              let output = feature.outputs.first, let body = bodies.first(where: { $0.id == output.bodyId }) else { return nil }
        let source = BodyVersion(body.id, id)
        switch feature.parameters {
        case .hole(let parameters):
            guard let path = BlueprintHolePath(from: source, to: body, in: part),
                  simd_dot(path.placement.direction(path.outward), SIMD3<Double>(viewportCamera.value.eyeDirection)) > 0.05 else { return nil }
            return (id, .hole(parameters, path, part.patternCutDiagnostics[id]))
        case .fillet(let radius):
            return BlueprintFacePath(from: source, to: body, in: part).map { (id, .fillet(radius, nil, $0)) }
        case .variableFillet(let p):
            return BlueprintFacePath(from: source, to: body, in: part).map { (id, .fillet(p.startRadius, p.endRadius, $0)) }
        case .chamfer, .twoDistanceChamfer, .distanceAngleChamfer:
            guard let annotation = BlueprintChamferAnnotation(feature.parameters),
                  let path = BlueprintFacePath(from: source, to: body, in: part) else { return nil }
            return (id, .chamfer(annotation, path))
        case .draft(let parameters):
            guard let path = BlueprintFacePath(from: source, to: body, in: part) else { return nil }
            let walls = Set(feature.inputs.dropFirst(2).compactMap { if case .face(_, let k) = $0 { return k }; return nil })
            return (id, .draft(parameters.angle, path, walls: walls))
        default: return nil
        }
    }

    @ViewBuilder private func blueprintCallout(_ feature: BlueprintFeature, anchors: BlueprintAnchors,
                                                split: Double, bodies: [EvaluatedBody]) -> some View {
        let unit = document.unit
        let spec: (tint: Color, lines: [String], resolve: (BlueprintProjection) -> CGPoint?)? = {
            switch (feature, anchors) {
            case (.hole(let hole, let path, let diagnostics), .hole(let anchors)):
                return (style.linear, BlueprintHoleAnnotation(hole: hole, unit: unit, diagnostics: diagnostics).lines,
                        { anchors.visiblePoint(in: $0, on: path.body.version, bodies: bodies) })
            case (.fillet(let radius, let endRadius, let path), .face(let anchors)):
                let value = Dimensions.format(radius, unit: unit)
                let label = endRadius.map { String(localized: "R \(value) → \(Dimensions.format($0, unit: unit)) \(unit.rawValue)") }
                    ?? String(localized: "R \(value) \(unit.rawValue)")
                return (style.linear, [label], { anchors.visiblePoint(in: $0, on: path.body.version, bodies: bodies) })
            case (.chamfer(let annotation, let path), .face(let anchors)):
                return (annotation.usesAngle ? style.count : style.linear, [annotation.label(unit: unit)],
                        { anchors.visiblePoint(in: $0, on: path.body.version, bodies: bodies) })
            case (.draft(let angle, let path, _), .face(let anchors)):
                return (style.count, [String(localized: "Draft \(Dimensions.formatAngle(angle))°")],
                        { anchors.visiblePoint(in: $0, on: path.body.version, bodies: bodies) })
            case (.diameter(let selection), .diameter(let callout)):
                return (style.linear, [String(localized: "Ø\(Dimensions.format(callout.diameter, unit: unit)) \(unit.rawValue)")],
                        { callout.visiblePoint(in: $0, on: selection.body.version, bodies: bodies) })
            default:
                return nil
            }
        }()
        if let spec {
            BlueprintCallout(camera: viewportCamera.value, split: split, style: style, tint: spec.tint,
                             lines: spec.lines, anchorPoint: spec.resolve)
        }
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
            sectionResult = SectionResult(request: request, geometry: ViewportSectionGeometry(surfaces: surfaces))
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { sectionResult = SectionResult(request: request, error: error.localizedDescription) }
        }
    }

    private func lensLabel(_ title: String) -> some View {
        Text(title).font(.caption.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 4)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
    }

    private func guideCanvas(section: ViewportSection?,
                             draw: @escaping (inout GraphicsContext, CGSize, simd_float4x4, CGRect, ViewportSection?,
                                              (SIMD3<Double>) -> CGPoint?) -> Void) -> some View {
        let camera = viewportCamera.value
        return ViewportGuideCanvas(camera: camera, split: split, section: section) { canvas, size, matrix, pane, section in
            var context = canvas; context.clip(to: Path(pane))
            draw(&context, size, matrix, pane, section) { world in
                guard section?.retains(world, relativeTo: .zero) != false,
                      let point = camera.screenPoint(world, matrix: matrix, size: size), pane.contains(point) else { return nil }
                return point
            }
        }
    }

    private func strokeCrosshair(at point: CGPoint, radius: CGFloat, arm: CGFloat, filled: Bool,
                                 haloWidth: CGFloat, tint: Color, in context: inout GraphicsContext) {
        let circle = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
        if filled { context.fill(circle, with: .color(style.paper)) }
        var marker = circle
        marker.move(to: CGPoint(x: point.x - arm, y: point.y)); marker.addLine(to: CGPoint(x: point.x + arm, y: point.y))
        marker.move(to: CGPoint(x: point.x, y: point.y - arm)); marker.addLine(to: CGPoint(x: point.x, y: point.y + arm))
        context.stroke(marker, with: .color(style.paper), lineWidth: haloWidth)
        context.stroke(marker, with: .color(tint), lineWidth: 1.5)
    }

    private func drawPill(_ title: String, font: Font, tint: Color, opacity: Double = 1,
                          in rect: CGRect, pane: CGRect, context: inout GraphicsContext) {
        guard pane.contains(rect) else { return }
        let label = context.resolve(Text(title).font(font).foregroundStyle(tint))
        context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(style.paper.opacity(opacity)))
        context.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
    }

    private func massCenterGuide(at centroid: SIMD3<Double>, section: ViewportSection?) -> some View {
        guideCanvas(section: section) { context, size, _, pane, _, project in
            guard let point = project(centroid) else { return }
            strokeCrosshair(at: point, radius: 6, arm: 9, filled: true, haloWidth: 3.5, tint: style.count, in: &context)
            let font = Font.caption.weight(.semibold)
            let labelSize = context.resolve(Text("Center of mass").font(font)).measure(in: size)
            let w = labelSize.width + 10, h = labelSize.height + 6
            let x = point.x + 12 + w < pane.maxX ? point.x + 12 : point.x - w - 12
            drawPill("Center of mass", font: font, tint: style.count, opacity: 0.96,
                     in: CGRect(x: x, y: point.y - h / 2, width: w, height: h), pane: pane, context: &context)
        }
    }

    private func bodyPatternGuide(_ guide: BodyPatternGuide, section: ViewportSection?) -> some View {
        let camera = viewportCamera.value, frame = guide.frame
        return guideCanvas(section: section) { context, _, _, _, _, project in
            if guide.showsOrigin, let origin = project(frame.origin) {
                if guide.showsAxes {
                    let extent = Double(camera.radius * camera.scale) * 0.22
                    for (axis, direction, tint) in [("X", frame.xDirection, style.linear), ("Y", frame.yDirection, style.count)] {
                        guard let end = project(frame.origin + direction * extent) else { continue }
                        let dx = end.x - origin.x, dy = end.y - origin.y, length = hypot(dx, dy)
                        guard length > 12 else { continue }
                        var arm = Path(); arm.move(to: origin); arm.addLine(to: end)
                        context.stroke(arm, with: .color(style.paper), lineWidth: 3)
                        context.stroke(arm, with: .color(tint), lineWidth: 1.5)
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
                strokeCrosshair(at: point, radius: 7, arm: 10, filled: false, haloWidth: 4, tint: style.count, in: &context)
            }
        }
    }

    private func circularAlignmentGuide(_ guides: [SceneDocument.CircularAlignmentGuide], section: ViewportSection?) -> some View {
        let camera = viewportCamera.value
        return guideCanvas(section: section) { context, size, matrix, _, section, project in
            for guide in guides {
                let tint = guide.role == .moving ? style.linear : style.count, extent = guide.normal * (2 * guide.radius)
                let span = MeasurementReading.Span(first: guide.center - extent, second: guide.center + extent)
                guard let axis = span.projected(camera: camera, matrix: matrix, size: size, section: section) else { continue }
                var line = Path(); line.move(to: axis.start); line.addLine(to: axis.end)
                context.stroke(line, with: .color(style.paper.opacity(0.9)), lineWidth: 3)
                context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                if let center = project(guide.center) {
                    let dot = Path(ellipseIn: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6))
                    context.fill(dot, with: .color(style.paper)); context.stroke(dot, with: .color(tint), lineWidth: 1.5)
                }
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

    private func variableFilletGuide(start: SIMD3<Double>, end: SIMD3<Double>, section: ViewportSection?) -> some View {
        guideCanvas(section: section) { context, size, _, pane, _, project in
            let font = Font.caption2.weight(.semibold)
            for (world, title, tint, direction) in [(start, "Start", style.linear, CGFloat(-1)), (end, "End", style.count, CGFloat(1))] {
                guard let point = project(world) else { continue }
                let marker = Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
                context.fill(marker, with: .color(style.paper)); context.stroke(marker, with: .color(tint), lineWidth: 1.5)
                let labelSize = context.resolve(Text(title).font(font)).measure(in: size)
                let w = labelSize.width + 10, h = labelSize.height + 4
                let rect = CGRect(x: max(pane.minX, min(point.x - w / 2, pane.maxX - w)),
                                  y: point.y + direction * (h / 2 + 8) - h / 2, width: w, height: h)
                drawPill(title, font: font, tint: tint, in: rect, pane: pane, context: &context)
            }
        }
    }

    private func pickPrompt(_ message: String, icon: String, tint: Color) -> some View {
        Label(message, systemImage: icon).font(.caption.weight(.medium)).foregroundStyle(tint)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7)).padding(12).allowsHitTesting(false)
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

    private func featureRail(_ trail: [Feature], maxWidth: CGFloat) -> some View {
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
            }
            Button { showHistory.toggle() } label: {
                Image(systemName: showHistory ? "chevron.right" : "point.3.connected.trianglepath.dotted").frame(width: 28, height: 27)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showHistory ? "Collapse feature trail" : "Expand feature trail")
            .help(showHistory ? "Collapse feature trail (Tab in the viewport)" : "Expand feature trail (Tab in the viewport)")
        }
        .padding(5)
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
        .accessibilityLabel("\(feature.name) in feature trail, \(state?.title ?? "Pending")")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private extension Feature {
    var isRigidTransform: Bool { if case .transform = parameters { return true }; return false }
}

private extension PartEvaluation {
    func targetChain(from source: BodyVersion, to body: EvaluatedBody) -> [(feature: Feature, body: EvaluatedBody)]? {
        guard source.bodyId == body.id, versions[source] != nil else { return nil }
        var current = body, steps: [(Feature, EvaluatedBody)] = []
        for feature in package.manifest.features.reversed() {
            if current.version == source { break }
            guard feature.id == current.version.featureId else { continue }
            let target = feature.inputs.compactMap { if case .target(let v) = $0 { return v }; return nil }.first
            guard states[feature.id] == .valid, let target, target.bodyId == body.id,
                  let previous = versions[target] else { return nil }
            steps.append((feature, current))
            current = previous
        }
        return current.version == source ? Array(steps.reversed()) : nil
    }
}

struct BlueprintRigidPlacement: Sendable {
    private let rotation: simd_quatd
    private let translation: SIMD3<Double>

    init?(from source: BodyVersion, to destination: BodyVersion, in part: PartEvaluation) {
        guard let body = part.versions[destination], let steps = part.targetChain(from: source, to: body),
              steps.allSatisfy(\.feature.isRigidTransform) else { return nil }
        self.init(movesAlong: steps, in: part)
    }

    fileprivate init?(movesAlong steps: [(feature: Feature, body: EvaluatedBody)], in part: PartEvaluation) {
        var rotation = simd_quatd(real: 1, imag: .zero), translation = SIMD3<Double>.zero
        for step in steps.reversed() {
            guard case .transform(let move) = step.feature.parameters else { continue }
            let delta: (t: SIMD3<Double>, r: simd_quatd)
            if move.faceAlignment != nil {
                guard let a = part.resolvedFaceMoves[step.feature.id] else { return nil }
                delta = (a.translation, a.rotation)
            } else {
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

    func frame(_ sketch: SketchFrame) -> SketchFrame {
        SketchFrame(origin: direction(sketch.origin) + translation,
                    xDirection: direction(sketch.xDirection), yDirection: direction(sketch.yDirection))
    }
}

struct BlueprintHolePath: Sendable {
    private struct CavityEvidence: Sendable {
        let stock: Solid; let drilled: Solid; let centers: [SIMD3<Double>]
        let entranceRadius: Double; let transitions: [GeometryService.HoleFaceTransition]
    }

    let body: EvaluatedBody; let placement: BlueprintRigidPlacement; let frame: SketchFrame
    let outward: SIMD3<Double>; let sketchCenters: [Point2]?
    private let evidence: CavityEvidence?

    @MainActor
    init?(from source: BodyVersion, to body: EvaluatedBody, in part: PartEvaluation) {
        guard let drilled = part.versions[source], let steps = part.targetChain(from: source, to: body),
              let feature = part.package.manifest.features.first(where: { $0.id == source.featureId }),
              case .hole(let hole) = feature.parameters,
              let frame = part.holeLayoutFrames[source.featureId], let outward = part.holeOutwardNormals[source.featureId],
              steps.allSatisfy({ Self.canInspectCavityAfter($0.feature.parameters) }),
              let placement = BlueprintRigidPlacement(movesAlong: steps, in: part) else { return nil }
        self.body = body; self.placement = placement; self.frame = frame; self.outward = outward
        if let ids = hole.sketchCenters {
            guard case .profile(let sketchID)? = feature.inputs.last, let sketch = part.sketches[sketchID] else { return nil }
            let centers = SceneDocument.projectedHoleCenters(ids, from: sketch, onto: frame)
            guard centers.count == ids.count else { return nil }
            sketchCenters = centers
        } else {
            sketchCenters = nil
        }
        if steps.allSatisfy(\.feature.isRigidTransform) { evidence = nil; return }
        guard case .target(let target)? = feature.inputs.first, let stock = part.versions[target] else { return nil }
        let guide = HolePlacementGuide(parameters: hole, frame: frame, sketchCenters: sketchCenters)
        let positions = BlueprintHolePositions(hole: hole, diagnostics: part.patternCutDiagnostics[source.featureId])
        let centers = positions.centers(in: guide).map(frame.world)
        guard !centers.isEmpty, let entranceRadius = guide.radii.last else { return nil }
        evidence = CavityEvidence(stock: stock.scene.solid, drilled: drilled.scene.solid, centers: centers,
                                  entranceRadius: entranceRadius,
                                  transitions: steps.map { .init(solid: $0.body.scene.solid, isRigidPlacement: $0.feature.isRigidTransform) })
    }

    func retainsCavity(using geometry: GeometryService) async throws -> Bool {
        guard let evidence else { return true }
        return try await geometry.holeFacesRemainUnchanged(stock: evidence.stock, drilled: evidence.drilled,
                                                           centers: evidence.centers, outward: outward,
                                                           entranceRadius: evidence.entranceRadius,
                                                           transitions: evidence.transitions)
    }

    private static func canInspectCavityAfter(_ parameters: Feature.Parameters) -> Bool {
        switch parameters {
        case .transform, .hole, .boolean(.cut, _), .fillet, .variableFillet,
             .chamfer, .twoDistanceChamfer, .distanceAngleChamfer: true
        case .extrude(let e): e.mode == .cut
        case .revolve(let r): r.mode == .cut
        case .sweep(let s): s.mode == .cut
        default: false
        }
    }
}

struct BlueprintFacePath: Sendable {
    let body: EvaluatedBody
    private let source: EvaluatedBody; private let downstream: [Solid]; private let onlyRigidMoves: Bool

    init?(from source: BodyVersion, to body: EvaluatedBody, in part: PartEvaluation) {
        guard let original = part.versions[source], let steps = part.targetChain(from: source, to: body) else { return nil }
        self.body = body; self.source = original
        downstream = steps.map(\.body.scene.solid); onlyRigidMoves = steps.allSatisfy(\.feature.isRigidTransform)
    }

    func filletAnchors(using geometry: GeometryService) async throws -> BlueprintFaceAnchors { try await finishAnchors(\.filletFaceKeys, using: geometry) }
    func chamferAnchors(using geometry: GeometryService) async throws -> BlueprintFaceAnchors { try await finishAnchors(\.chamferFaceKeys, using: geometry) }
    func draftAnchors(walls: Set<String>, using geometry: GeometryService) async throws -> BlueprintFaceAnchors {
        anchors(for: try await geometry.survivingFaceKeys(walls, through: [source.scene.solid] + downstream))
    }

    private func finishAnchors(_ faceKeys: KeyPath<DisplayMesh, Set<UInt32>>,
                               using geometry: GeometryService) async throws -> BlueprintFaceAnchors {
        if onlyRigidMoves { return BlueprintFaceAnchors(mesh: body.scene.mesh, faces: body.scene.mesh[keyPath: faceKeys]) }
        let original = source.scene.mesh
        let keys = Set(original[keyPath: faceKeys].compactMap { original.faceReferences[$0] })
        return anchors(for: try await geometry.survivingFaceKeys(keys, through: downstream))
    }

    private func anchors(for surviving: Set<String>) -> BlueprintFaceAnchors {
        let mesh = body.scene.mesh
        return BlueprintFaceAnchors(mesh: mesh, faces: Set(mesh.faceReferences.compactMap { surviving.contains($0.value) ? $0.key : nil }))
    }
}

struct BlueprintProjection {
    let camera: Camera; let split: Double; let size: CGSize; let drawableSize: CGSize; let pane: CGRect
    private let transform: simd_double4x4
    private let clipPlanes: [SIMD4<Double>]

    init?(camera: Camera, split: Double, size: CGSize, displayScale: CGFloat) {
        let pixelWidth = Int((size.width * displayScale).rounded()), pixelHeight = Int((size.height * displayScale).rounded())
        guard pixelHeight > 0, let divider = ViewportDivider(split, drawableWidth: pixelWidth) else { return nil }
        self.camera = camera; self.split = split; self.size = size
        drawableSize = CGSize(width: pixelWidth, height: pixelHeight)
        pane = divider.pane(in: CGRect(origin: .zero, size: size), blueprint: true)
        transform = ViewportClip.preciseTransform(camera.matrix(aspect: Float(pixelWidth) / Float(pixelHeight),
                                                                projection: .orthographic, relativeTo: camera.center))
        clipPlanes = ViewportClip.frustum + [SIMD4(1, 0, 0, 1 - 2 * divider.fraction)]
    }

    func projectedPoint(_ world: SIMD3<Double>) -> CGPoint? {
        ViewportClip.screenPoint(transform * SIMD4(world - camera.center, 1), size: size, clipDepth: true)
    }

    private func panePoint(for clip: SIMD4<Double>) -> CGPoint? {
        guard let point = ViewportClip.screenPoint(clip, size: size), pane.contains(point) else { return nil }
        return point
    }

    func clippedCenter(of triangle: [SIMD3<Double>], relativeTo origin: SIMD3<Double>) -> CGPoint? {
        let offset = origin - camera.center
        let polygon = ViewportClip.polygon(triangle.map { transform * SIMD4($0 + offset, 1) }, against: clipPlanes)
        guard polygon.count >= 3 else { return nil }
        return panePoint(for: polygon.reduce(.zero, +) / Double(polygon.count))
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

struct BlueprintHoleAnchors: Sendable {
    private let anchors: BlueprintEdgeAnchors

    init(parameters: HoleParameters, frame: SketchFrame, mesh: DisplayMesh, sketchCenters: [Point2]? = nil,
         diagnostics: CutPatternDiagnostics? = nil) {
        let guide = HolePlacementGuide(parameters: parameters, frame: frame, sketchCenters: sketchCenters)
        let positions = BlueprintHolePositions(hole: parameters, diagnostics: diagnostics)
        let centers = positions.centers(in: guide).map { frame.world($0) - mesh.origin }
        let radius = guide.radii.last ?? parameters.diameter / 2
        let edges = Dictionary(uniqueKeysWithValues: mesh.edges.map { ($0.key, $0) })
        let matching = mesh.circularEdges.compactMap { circle -> (index: Int, edge: DisplayMesh.Edge)? in
            guard abs(circle.radius - radius) <= 1e-6, abs(simd_dot(frame.normal, circle.normal)) >= 1 - 1e-10,
                  let index = centers.firstIndex(where: { simd_distance($0, circle.center) <= 1e-6 }),
                  let edge = edges[circle.key] else { return nil }
            return (index, edge)
        }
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
        let samplesPerEdge = 6
        let projected = edges.compactMap { edge -> (edge: UInt32, points: [CGPoint])? in
            let points = mesh.edgePoints[edge.points]
            let sampled = zip(points, points.dropFirst()).compactMap {
                projection.clippedMidpoint(from: $0, to: $1, relativeTo: mesh.origin)
            }.evenlySampled(upTo: samplesPerEdge)
            return sampled.isEmpty ? nil : (edge.key, sampled)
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
}

struct BlueprintFaceAnchors: Sendable {
    private struct Candidate: Sendable { let face: UInt32; let triangle: [SIMD3<Double>]; let normal: SIMD3<Float> }
    private let candidates: [Candidate]
    private let origin: SIMD3<Double>

    init(mesh: DisplayMesh, faces: Set<UInt32>) {
        origin = mesh.origin
        let sampledFaces = faces.sorted().evenlySampled(upTo: 8)
        guard !sampledFaces.isEmpty else { candidates = []; return }
        var triangles = Dictionary(uniqueKeysWithValues: sampledFaces.map { ($0, [Int]()) })
        for (index, face) in mesh.faceKeys.enumerated() {
            if index.isMultiple(of: 1024), Task.isCancelled { candidates = []; return }
            triangles[face]?.append(index)
        }
        let samplesPerFace = 32 / sampledFaces.count
        candidates = sampledFaces.flatMap { face -> [Candidate] in
            (triangles[face] ?? []).evenlySampled(upTo: samplesPerFace).compactMap { index in
                let t = index * 3
                let a = mesh.vertices[Int(mesh.indices[t])], b = mesh.vertices[Int(mesh.indices[t + 1])], c = mesh.vertices[Int(mesh.indices[t + 2])]
                let normal = a.normal + b.normal + c.normal
                guard simd_length_squared(normal) > 1e-6 else { return nil }
                return Candidate(face: face, triangle: [a.position, b.position, c.position], normal: simd_normalize(normal))
            }
        }
    }

    func visiblePoint(in projection: BlueprintProjection, on version: BodyVersion, bodies: [EvaluatedBody]) -> CGPoint? {
        let eye = projection.camera.eyeDirection
        let projected = candidates.compactMap { c -> (face: UInt32, point: CGPoint, facing: Float)? in
            let facing = simd_dot(c.normal, eye)
            guard facing > 0.05, let point = projection.clippedCenter(of: c.triangle, relativeTo: origin) else { return nil }
            return (c.face, point, facing)
        }.sorted { $0.facing > $1.facing }
        for c in projected.prefix(8) {
            if let hit = projection.pick(at: c.point, kind: .face, in: bodies),
               hit.version == version, hit.meshOrdinal == c.face { return c.point }
        }
        return nil
    }
}

struct BlueprintCalloutPlacement {
    static let margin: CGFloat = 8
    let box: CGRect; let contact: CGPoint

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

    static func resolve(anchor: CGPoint, boxSize: CGSize, in pane: CGRect) -> Self? {
        let available = pane.insetBy(dx: margin, dy: margin)
        guard pane.contains(anchor), boxSize.width > 0, boxSize.height > 0,
              boxSize.width <= available.width, boxSize.height <= available.height else { return nil }
        let clearance: CGFloat = 16
        for y in [anchor.y - boxSize.height - clearance, anchor.y + clearance] {
            for x in [anchor.x + clearance, anchor.x - boxSize.width - clearance] {
                let box = CGRect(origin: CGPoint(x: min(available.maxX - boxSize.width, max(available.minX, x)),
                                                 y: min(available.maxY - boxSize.height, max(available.minY, y))),
                                 size: boxSize)
                guard !box.insetBy(dx: -3, dy: -3).contains(anchor) else { continue }
                let straight = box.insetBy(dx: min(4, box.width / 2), dy: min(4, box.height / 2))
                let contact = anchor.x < box.minX || anchor.x > box.maxX
                    ? CGPoint(x: anchor.x < box.minX ? box.minX : box.maxX, y: min(straight.maxY, max(straight.minY, anchor.y)))
                    : CGPoint(x: min(straight.maxX, max(straight.minX, anchor.x)), y: anchor.y < box.minY ? box.minY : box.maxY)
                return Self(box: box, contact: contact)
            }
        }
        return nil
    }
}

private struct BlueprintCallout: View {
    let camera: Camera; let split: Double; let style: WorkspaceStyle; let tint: Color
    let lines: [String]; let anchorPoint: (BlueprintProjection) -> CGPoint?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { context, size in
            guard let projection = BlueprintProjection(camera: camera, split: split, size: size, displayScale: displayScale),
                  let anchor = anchorPoint(projection) else { return }
            let pane = projection.pane, padding = CGSize(width: 6, height: 4)
            let width = pane.width - 2 * (BlueprintCalloutPlacement.margin + padding.width)
            guard width > 0 else { return }
            let font = Font.system(.caption, design: .monospaced)
            let idealSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            let wrapped = BlueprintCalloutPlacement.wrappedLines(lines, width: width) {
                context.resolve(Text($0).font(font)).measure(in: idealSize).width
            }
            let text = context.resolve(Text(wrapped.joined(separator: "\n")).font(font).foregroundStyle(tint))
            let textSize = text.measure(in: CGSize(width: width, height: .greatestFiniteMagnitude))
            let boxSize = CGSize(width: min(width, ceil(textSize.width)) + 2 * padding.width,
                                 height: ceil(textSize.height) + 2 * padding.height)
            guard let placement = BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: boxSize, in: pane) else { return }
            var leader = Path(); leader.move(to: anchor); leader.addLine(to: placement.contact)
            var ink = context; ink.clip(to: Path(pane))
            ink.stroke(leader, with: .color(tint.opacity(0.8)), lineWidth: 1)
            ink.fill(Path(roundedRect: placement.box, cornerRadius: 4), with: .color(style.paper.opacity(0.96)))
            ink.draw(text, in: placement.box.insetBy(dx: padding.width, dy: padding.height))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

enum BlueprintChamferAnnotation: Sendable {
    case symmetric(Double), twoDistances(Double, Double), distanceAngle(Double, Double)

    init?(_ parameters: Feature.Parameters) {
        switch parameters {
        case .chamfer(let d): self = .symmetric(d)
        case .twoDistanceChamfer(let p): self = .twoDistances(p.distance, p.otherDistance)
        case .distanceAngleChamfer(let p): self = .distanceAngle(p.distance, p.angle)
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
        case .boolean: "square.on.square"
        case .chamfer, .twoDistanceChamfer, .distanceAngleChamfer: "triangle"
        case .transform: "move.3d"
        case .bodyPattern: "square.grid.2x2"
        case .bodyMirror: "rectangle.split.2x1"
        case .bodySplit: "square.split.2x1"
        case .shell: "cube.transparent"
        case .draft: "angle"
        case .loft, .hollowLoft: "square.stack.3d.up"
        case .sweep: "point.topleft.down.to.point.bottomright.curvepath"
        case .fillet, .variableFillet: "link"
        case .importSTEP: "square.and.arrow.down"
        }
    }
}
