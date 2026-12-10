import MacCadCore
import MacCadSketch
import SwiftUI
import simd

struct SolidViewportWorkspace: View {
    private struct SectionRequest: Equatable {
        struct Source: Equatable {
            let body: BodyVersion
            let solid: ObjectIdentifier
        }

        let plane: ViewportSection.Plane
        let offset: Double
        let sources: [Source]
    }

    private struct SectionResult {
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
        let mesh: UUID
    }

    private struct BlueprintResult: Sendable {
        let anchors: BlueprintAnchors?
    }

    private struct BlueprintAnnotation: Sendable {
        let source: BlueprintRequest.Source
        let feature: BlueprintFeature

        var request: BlueprintRequest { BlueprintRequest(source: source, mesh: feature.mesh.id) }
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
    @State private var blueprintResults: [BlueprintRequest: BlueprintResult] = [:]
    @State private var blueprintPins: [BlueprintPin] = []
    @State private var showBlueprintDimensions = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let bodies = document.visibleGeometry
        let bounds = bodies.map(\.scene.properties)
        let activeSection = !document.showsSketchCanvas && !bodies.isEmpty ? section : nil
        let dimensionBodies = split != nil && activeSection == nil ? document.blueprintDimensionBodies : []
        let dimensions = BlueprintDimensions(bounds: dimensionBodies.map(\.scene.properties))
        let showsCallouts = split != nil && activeSection == nil && document.measurementMode == nil
        let selected = showsCallouts ? blueprintAnnotation(in: bodies) : nil
        let currentPin = !document.editing ? selected.flatMap(pin(for:)) : nil
        let annotations = showsCallouts ? blueprintAnnotations(selected: selected, in: bodies) : []
        let blueprintRequests = annotations.map(\.request)
        let labels = annotations.compactMap { annotation in
            blueprintResults[annotation.request]?.anchors.flatMap { blueprintLabel(annotation.feature, anchors: $0, bodies: bodies) }
        }
        let sampledBodies = activeSection.map { plane in bodies.filter { plane.intersects($0.scene.properties) } } ?? []
        let request = activeSection.map {
            SectionRequest(plane: $0.plane, offset: $0.offset,
                           sources: sampledBodies.map { .init(body: $0.version, solid: ObjectIdentifier($0.scene.solid)) })
        }
        let result = sectionResult.flatMap { $0.request == request ? $0 : nil }
        let focusedSlice = result?.geometry?.surfaces.first { $0.body.bodyId == sectionFocus }
        GeometryReader { geometry in
            ZStack(alignment: .topTrailing) {
                MetalViewport(document: document, blueprintSplit: split, section: activeSection, sectionGeometry: result?.geometry,
                              focusedSectionBody: focusedSlice?.body,
                              changeSplit: { split = $0 }, toggleFeatureTrail: { showHistory.toggle() })
                if !document.editing, let reading = viewportReading, let span = reading.span {
                    MeasurementSpanOverlay(span: span, annotation: reading.formatted(in: document.unit),
                                           camera: document.camera, split: split, section: activeSection, style: style,
                                           marksCenters: document.measuresCircleCenters,
                                           tint: reading.mode == .wallThickness ? style.linear : nil)
                }
                if !document.editing, let centroid = document.viewportMassCentroid {
                    massCenterGuide(at: centroid, section: activeSection)
                }
                if !document.editing, let pitchCircle = document.viewportPitchCircle {
                    PitchCircleOverlay(measurement: pitchCircle, unit: document.unit, camera: document.camera,
                                       split: split, section: activeSection, style: style)
                }
                if let guide = document.viewportBodyPatternGuide {
                    bodyPatternGuide(guide, section: activeSection)
                }
                let alignmentAxes = document.circularAlignmentGuides
                if !alignmentAxes.isEmpty {
                    circularAlignmentGuide(alignmentAxes, section: activeSection)
                }
                if document.showsVariableFilletGuide, let ends = document.orientedVariableFilletEndpoints {
                    variableFilletGuide(start: ends.start.point, end: ends.end.point, section: activeSection)
                }
                if let split {
                    if showBlueprintDimensions, let dimensions {
                        BlueprintDimensionsOverlay(dimensions: dimensions, scope: dimensionScope(dimensionBodies),
                                                   camera: document.camera, split: split, unit: document.unit, style: style,
                                                   topClearance: dimensionTopClearance)
                    }
                    if !labels.isEmpty {
                        BlueprintCallouts(camera: document.camera, split: split, style: style, labels: labels,
                                          obstruction: sectionControlsFrame)
                    }
                    divider(width: geometry.size.width, height: geometry.size.height, fraction: split)
                    HStack {
                        lensLabel("Shaded")
                        Spacer()
                        lensLabel(activeSection == nil ? "Blueprint" : "Section")
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .allowsHitTesting(false)
                }
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .trailing, spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                split = split == nil ? 0.5 : nil
                            } label: {
                                HStack(spacing: 4) {
                                    Label("Blueprint", systemImage: "rectangle.split.2x1")
                                    if split != nil {
                                        Image(systemName: "checkmark")
                                            .font(.caption2.weight(.semibold))
                                            .accessibilityHidden(true)
                                    }
                                }
                                .foregroundStyle(split == nil ? Color.primary : style.linear)
                            }
                            .accessibilityLabel("Blueprint")
                            .accessibilityAddTraits(split == nil ? [] : .isSelected)
                            .help(split == nil ? "Open the Blueprint comparison" : "Close the Blueprint comparison")
                            Button {
                                if section != nil {
                                    section = nil
                                } else if let extent = ViewportSection.Axis.y.extent(of: bounds) {
                                    section = ViewportSection(offset: (extent.lowerBound + extent.upperBound) / 2,
                                                              keepPositive: document.camera.eyeDirection.y <= 0)
                                }
                            } label: {
                                Label("Section", systemImage: "square.split.bottomrightquarter")
                                    .foregroundStyle(activeSection == nil ? Color.primary : style.linear)
                            }
                            .accessibilityLabel(section == nil ? "Show Section" : "Hide Section")
                            .help("Inspect an interior section through visible bodies")
                            .disabled(section == nil && bodies.isEmpty)
                            if let split {
                                dimensionControls(dimensions, split: split, sectionActive: activeSection != nil,
                                                  viewport: geometry.size)
                                blueprintPinControls(current: currentPin)
                            }
                        }
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        if let activeSection {
                            SectionControls(section: activeSection, bounds: bounds, unit: document.unit,
                                            geometry: result?.geometry, error: sectionAlignmentError ?? result?.error,
                                            bodyNames: BodyDisplayNames(document.displayPart.package.manifest.bodies),
                                            focusedBody: focusedSlice?.body.bodyId,
                                            eyeDirection: document.camera.eyeDirection,
                                            canAlignToFace: document.sectionAlignmentPick != nil,
                                            isAligningToFace: sectionAlignment != nil, alignToFace: {
                                                sectionAlignmentError = nil
                                                sectionAlignment = document.sectionAlignmentPick
                                            }, update: {
                                                sectionAlignment = nil
                                                sectionAlignmentError = nil
                                                section = $0
                                            },
                                            lookAtSection: { document.lookAtSection(activeSection, animated: !reduceMotion) },
                                            focusCut: { sectionFocus = $0 }, fitCut: {
                                                if let focusedSlice { fitSectionCut(focusedSlice, plane: activeSection, size: geometry.size) }
                                            })
                        }
                    }
                    ViewOrientationControl(camera: document.camera, style: style) {
                        document.orient($0, animated: !reduceMotion)
                    }
                }
                .padding(.trailing, 12)
                .padding(.top, split == nil ? 12 : 40)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named("Solid viewport"))
                } action: { sectionControlsFrame = $0 }
            }
            .overlay(alignment: .topLeading) {
                if document.showsBodyIsolation {
                    Button("Exit Isolation", systemImage: "scope", action: document.exitBodyIsolation)
                        .help("Restore the previous view and saved visibility")
                        .padding(6)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.leading, 12)
                        .padding(.top, split == nil ? 58 : 86)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let prompt = document.patternCenterPickPrompt {
                    pickPrompt(prompt, icon: "scope", tint: style.count)
                } else if let plane = document.vertexPlane, !plane.ready {
                    pickPrompt(plane.focus.prompt, icon: "scope", tint: style.count)
                } else if document.isPickingProfileContour {
                    pickPrompt("Click an outline to toggle its contour. Choose Done Picking to finish.",
                               icon: "cursorarrow", tint: style.linear)
                } else if document.isPickingRevolveAxisEdge {
                    pickPrompt("Click a straight edge in the profile plane.", icon: "cursorarrow", tint: style.count)
                } else if document.isPickingDraftWalls {
                    pickPrompt("Click a wall to toggle it. Choose Done Picking Walls to finish.", icon: "cursorarrow", tint: style.linear)
                } else if document.isPickingModelPlaneFace, let command = document.command {
                    let prompt = if let alignment = document.alignmentReferencePickPrompt { alignment }
                        else if command.kind == .shell { "Click the start or end cap to open." }
                        else if command.kind == .draft { "Click the planar face that stays fixed." }
                        else if command.kind == .chamfer { "Click a planar face shared by the selected edges." }
                        else if command.isToFace { "Click a planar end face." }
                        else { "Click a planar face to define the \(command.kind.solidPlaneTitle.lowercased())." }
                    pickPrompt(prompt, icon: "cursorarrow", tint: style.linear)
                } else if document.isPickingHoleOmissions {
                    pickPrompt("Click a hole center to omit or restore it. Choose Done Picking to finish.",
                               icon: "scope", tint: style.count)
                } else if let pick = document.holePatternPick {
                    pickPrompt(pick.prompt, icon: "scope", tint: style.count)
                } else if document.isPickingBooleanTools {
                    pickPrompt("Click a body to include or remove it. Choose Done Picking to finish.",
                               icon: "cursorarrow", tint: style.count)
                } else if let role = document.bodyPickRole {
                    let name = document.command?.bodyRoleTitle(role) ?? role.rawValue
                    pickPrompt("Click a visible body for the \(name.lowercased()).", icon: "cursorarrow",
                               tint: role == .target ? style.linear : style.count)
                } else if document.showsModelInputs, let command = document.command, command.kind == .loft {
                    pickPrompt("Pick a sketch for Section \(command.loftSectionIndex + 1).", icon: "cursorarrow", tint: style.linear)
                } else if document.showsModelInputs, let command = document.command, command.kind == .sweep {
                    let prompt = command.sweep.picking == .section
                        ? "Pick a circle, rectangle, or rounded rectangle section."
                        : "Pick the first path segment at the section center."
                    pickPrompt(prompt, icon: "cursorarrow", tint: command.sweep.picking == .section ? style.linear : style.count)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                let availableWidth = geometry.size.width - 24
                if !trail.isEmpty, availableWidth >= 38 {
                    featureRail(trail, maxWidth: min(availableWidth, 480))
                        .padding(12)
                }
            }
            .coordinateSpace(name: "Solid viewport")
        }
        .task(id: request) {
            guard let request, let activeSection else { return }
            await sample(request, plane: activeSection, bodies: sampledBodies)
        }
        .task(id: sectionAlignment) {
            guard let pick = sectionAlignment, section != nil else { return }
            do {
                if let aligned = try await document.sectionAligned(to: pick), !Task.isCancelled,
                   sectionAlignment == pick, section != nil {
                    section = aligned
                }
            } catch {
                if !Task.isCancelled, sectionAlignment == pick { sectionAlignmentError = error.localizedDescription }
            }
            if !Task.isCancelled, sectionAlignment == pick { sectionAlignment = nil }
        }
        .onChange(of: section == nil) { _, closed in
            if closed {
                sectionFocus = nil
                sectionAlignment = nil
                sectionAlignmentError = nil
            }
        }
        .onChange(of: result?.geometry?.id) { _, id in
            if id != nil && focusedSlice == nil { sectionFocus = nil }
        }
        .task(id: blueprintRequests) {
            await buildBlueprintAnchors(annotations)
        }
        .onChange(of: document.part.package.manifest.documentId) {
            blueprintPins.removeAll()
        }
    }

    private var dimensionTopClearance: CGFloat { max(98, sectionControlsFrame.maxY + 8) }

    private func dimensionScope(_ bodies: [EvaluatedBody]) -> String {
        guard bodies.count == 1, let body = bodies.first else { return "\(bodies.count) visible bodies" }
        let names = BodyDisplayNames(document.displayPart.package.manifest.bodies)
        return names.label(for: body.id)
    }

    @ViewBuilder private func dimensionControls(_ dimensions: BlueprintDimensions?, split: Double, sectionActive: Bool,
                                                viewport: CGSize) -> some View {
        Button {
            showBlueprintDimensions.toggle()
        } label: {
            HStack(spacing: 4) {
                Label("Dimensions", systemImage: "ruler")
                if showBlueprintDimensions && !sectionActive {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(showBlueprintDimensions && !sectionActive ? style.linear : Color.primary)
        }
        .accessibilityAddTraits(showBlueprintDimensions && !sectionActive ? .isSelected : [])
        .help(sectionActive ? "Close Section to see Blueprint dimensions."
              : showBlueprintDimensions ? "Hide overall Blueprint dimensions." : "Show overall Blueprint dimensions.")
        .disabled(sectionActive || (dimensions == nil && !showBlueprintDimensions))
        if showBlueprintDimensions, let dimensions {
            let region = dimensionFitRegion(split: split, viewport: viewport)
            Button {
                if let region { document.fitBlueprintDimensions(dimensions, viewport: viewport, region: region) }
            } label: {
                Image(systemName: "viewfinder")
            }
            .accessibilityLabel("Fit Dimensions in Blueprint")
            .help(region == nil ? "Widen the Blueprint pane to fit the model." : "Frame the dimensioned geometry in Blueprint.")
            .disabled(region == nil)
        }
    }

    private func dimensionFitRegion(split: Double, viewport: CGSize) -> CGRect? {
        guard let projection = BlueprintProjection(camera: document.camera, split: split, size: viewport,
                                                    displayScale: displayScale) else { return nil }
        let pane = projection.pane
        let top = dimensionTopClearance + 20
        let width = pane.width - 82, height = pane.maxY - top - 108
        guard width >= 52, height >= 52 else { return nil }
        return CGRect(x: pane.minX + 32, y: top, width: width, height: height)
    }

    private var viewportReading: MeasurementReading? {
        if case .reading(let reading) = document.measurement { return reading }
        guard let clearance = document.viewportClearance, clearance.overlapVolume == 0 else { return nil }
        return clearance.distanceReading
    }

    private func fitSectionCut(_ slice: ViewportSectionGeometry.Slice, plane: ViewportSection, size: CGSize) {
        let viewport = CGRect(origin: .zero, size: size)
        let pixelWidth = Int((size.width * displayScale).rounded())
        let pane = ViewportDivider(split, drawableWidth: pixelWidth).map { divider in
            viewport.divided(atDistance: CGFloat(divider.fraction) * size.width, from: .minXEdge).remainder
        } ?? viewport
        let region = ViewportSection.framingRegion(in: pane, avoiding: sectionControlsFrame)
        document.fitSectionCut(slice, plane: plane, viewport: size, region: region)
    }

    private enum BlueprintAnchors: Sendable {
        case hole(BlueprintHoleAnchors)
        case face(BlueprintFaceAnchors)
        case diameter(BlueprintDiameterCallout)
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
                                                  mesh: path.body.scene.mesh, sketchCenters: path.sketchCenters,
                                                  diagnostics: diagnostics))
            case .fillet(_, _, let path):
                return try await .face(path.filletAnchors(using: geometry))
            case .chamfer(_, let path):
                return try await .face(path.chamferAnchors(using: geometry))
            case .draft(_, let path, let walls):
                return try await .face(path.draftAnchors(walls: walls, using: geometry))
            case .diameter(let selection):
                return await selection.callout(using: geometry).map(BlueprintAnchors.diameter)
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

        if let command = document.command, [.draft, .hole, .fillet, .chamfer].contains(command.kind),
           let preview = document.preview,
           document.confirmation == nil, document.showsUncommittedGeometry {
            // Keep the callout synchronized with the displayed mesh when a draft leaves an earlier preview visible.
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
              let feature = part.package.manifest.features.first(where: { $0.id == id }),
              let output = feature.outputs.first,
              let body = bodies.first(where: { $0.id == output.bodyId }) else { return nil }
        let source = BodyVersion(body.id, id)
        let annotation: BlueprintFeature
        switch feature.parameters {
        case .hole(let parameters):
            guard let path = BlueprintHolePath(from: source, to: body, in: part) else { return nil }
            annotation = .hole(parameters, path, part.patternCutDiagnostics[id])
        case .fillet(let radius):
            guard let path = BlueprintFacePath(from: source, to: body, in: part) else { return nil }
            annotation = .fillet(radius, nil, path)
        case .variableFillet(let parameters):
            guard let path = BlueprintFacePath(from: source, to: body, in: part) else { return nil }
            annotation = .fillet(parameters.startRadius, parameters.endRadius, path)
        case .chamfer, .twoDistanceChamfer, .distanceAngleChamfer:
            guard let chamfer = BlueprintChamferAnnotation(feature.parameters),
                  let path = BlueprintFacePath(from: source, to: body, in: part) else { return nil }
            annotation = .chamfer(chamfer, path)
        case .draft(let parameters):
            guard let path = BlueprintFacePath(from: source, to: body, in: part) else { return nil }
            let walls = Set(feature.inputs.dropFirst(2).compactMap { input in
                if case .face(_, let key) = input { return key }
                return nil
            })
            annotation = .draft(parameters.angle, path, walls: walls)
        default:
            return nil
        }
        return BlueprintAnnotation(source: .feature(id), feature: annotation)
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
        case .hole(let hole, let path, let diagnostics):
            if case .hole(let anchors) = anchors {
                let annotation = BlueprintHoleAnnotation(hole: hole, unit: unit, diagnostics: diagnostics)
                return BlueprintCalloutLabel(tint: style.linear, lines: annotation.lines) { projection in
                    guard simd_dot(path.placement.direction(path.outward), SIMD3<Double>(projection.camera.eyeDirection)) > 0.05
                    else { return nil }
                    return anchors.visiblePoint(in: projection, on: path.body.version, bodies: bodies)
                }
            }
        case .fillet(let radius, let endRadius, let path):
            if case .face(let anchors) = anchors {
                let value = Dimensions.format(radius, unit: unit)
                let annotation = endRadius.map { end in
                    String(localized: "R \(value) → \(Dimensions.format(end, unit: unit)) \(unit.rawValue)")
                } ?? String(localized: "R \(value) \(unit.rawValue)")
                return BlueprintCalloutLabel(tint: style.linear, lines: [annotation]) { projection in
                    anchors.visiblePoint(in: projection, on: path.body.version, bodies: bodies)
                }
            }
        case .chamfer(let annotation, let path):
            if case .face(let anchors) = anchors {
                return BlueprintCalloutLabel(tint: annotation.usesAngle ? style.count : style.linear,
                                             lines: [annotation.label(unit: unit)]) { projection in
                    anchors.visiblePoint(in: projection, on: path.body.version, bodies: bodies)
                }
            }
        case .draft(let angle, let path, _):
            if case .face(let anchors) = anchors {
                let value = Dimensions.formatAngle(angle)
                return BlueprintCalloutLabel(tint: style.count, lines: [String(localized: "Draft \(value)°")]) { projection in
                    anchors.visiblePoint(in: projection, on: path.body.version, bodies: bodies)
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
            // Clipping itself follows the slider on the GPU. Coalesce intermediate
            // positions so a drag does not queue several Boolean jobs per body.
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
        Text(title)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
    }

    private func massCenterGuide(at centroid: SIMD3<Double>, section: ViewportSection?) -> some View {
        let camera = document.camera
        return ViewportGuideCanvas(camera: camera, split: split, section: section) { canvas, size, matrix, pane, section in
            guard section?.retains(centroid, relativeTo: .zero) != false,
                  let point = camera.screenPoint(centroid, matrix: matrix, size: size), pane.contains(point) else { return }
            var context = canvas
            context.clip(to: Path(pane))
            let circle = Path(ellipseIn: CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12))
            context.fill(circle, with: .color(style.paper))
            var marker = circle
            marker.move(to: CGPoint(x: point.x - 9, y: point.y))
            marker.addLine(to: CGPoint(x: point.x + 9, y: point.y))
            marker.move(to: CGPoint(x: point.x, y: point.y - 9))
            marker.addLine(to: CGPoint(x: point.x, y: point.y + 9))
            context.stroke(marker, with: .color(style.paper), lineWidth: 3.5)
            context.stroke(marker, with: .color(style.count), lineWidth: 1.5)

            let label = context.resolve(Text("Center of mass").font(.caption.weight(.semibold)).foregroundStyle(style.count))
            let labelSize = label.measure(in: size)
            let width = labelSize.width + 10
            let height = labelSize.height + 6
            let x = point.x + 12 + width < pane.maxX ? point.x + 12 : point.x - width - 12
            let rect = CGRect(x: x, y: point.y - height / 2, width: width, height: height)
            guard pane.contains(rect) else { return }
            context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(style.paper.opacity(0.96)))
            context.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
        }
    }

    private func bodyPatternGuide(_ guide: BodyPatternGuide, section: ViewportSection?) -> some View {
        let camera = document.camera
        let frame = guide.frame
        return ViewportGuideCanvas(camera: camera, split: split, section: section) { canvas, size, matrix, pane, section in
            var context = canvas
            context.clip(to: Path(pane))
            func project(_ world: SIMD3<Double>) -> CGPoint? {
                guard section?.retains(world, relativeTo: .zero) != false,
                      let point = camera.screenPoint(world, matrix: matrix, size: size), pane.contains(point) else { return nil }
                return point
            }
            if guide.showsOrigin, let origin = project(frame.origin) {
                if guide.showsAxes {
                    let extent = Double(camera.radius * camera.scale) * 0.22
                    for (axis, direction, tint) in [("X", frame.xDirection, style.linear), ("Y", frame.yDirection, style.count)] {
                        if let end = project(frame.origin + direction * extent) {
                            let dx = end.x - origin.x, dy = end.y - origin.y
                            let length = hypot(dx, dy)
                            guard length > 12 else { continue }
                            var arm = Path()
                            arm.move(to: origin)
                            arm.addLine(to: end)
                            context.stroke(arm, with: .color(style.paper), lineWidth: 3)
                            context.stroke(arm, with: .color(tint), lineWidth: 1.5)
                            let offset = CGPoint(x: end.x + 9 * dx / length, y: end.y + 9 * dy / length)
                            let label = CGRect(x: offset.x - 7, y: offset.y - 7, width: 14, height: 14)
                            context.fill(Path(roundedRect: label, cornerRadius: 3), with: .color(style.paper))
                            context.draw(Text(axis).font(.caption2.monospaced().bold()).foregroundColor(tint), at: offset)
                        }
                    }
                }
                var diamond = Path()
                diamond.move(to: CGPoint(x: origin.x, y: origin.y - 6))
                diamond.addLine(to: CGPoint(x: origin.x + 6, y: origin.y))
                diamond.addLine(to: CGPoint(x: origin.x, y: origin.y + 6))
                diamond.addLine(to: CGPoint(x: origin.x - 6, y: origin.y))
                diamond.closeSubpath()
                context.fill(diamond, with: .color(style.paper))
                context.stroke(diamond, with: .color(style.linear), lineWidth: 1.5)
            }
            if let center = guide.center, let point = project(frame.world(center)) {
                var marker = Path(ellipseIn: CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14))
                marker.move(to: CGPoint(x: point.x - 10, y: point.y))
                marker.addLine(to: CGPoint(x: point.x + 10, y: point.y))
                marker.move(to: CGPoint(x: point.x, y: point.y - 10))
                marker.addLine(to: CGPoint(x: point.x, y: point.y + 10))
                context.stroke(marker, with: .color(style.paper), lineWidth: 4)
                context.stroke(marker, with: .color(style.count), lineWidth: 1.5)
            }
        }
    }

    private func circularAlignmentGuide(_ guides: [SceneDocument.CircularAlignmentGuide], section: ViewportSection?) -> some View {
        let camera = document.camera
        return ViewportGuideCanvas(camera: camera, split: split, section: section) { canvas, size, matrix, pane, section in
            var context = canvas
            context.clip(to: Path(pane))
            for guide in guides {
                let tint = guide.role == .moving ? style.linear : style.count
                let extent = guide.normal * (2 * guide.radius)
                let span = MeasurementReading.Span(first: guide.center - extent, second: guide.center + extent)
                guard let axis = span.projected(camera: camera, matrix: matrix, size: size, section: section) else { continue }
                var line = Path()
                line.move(to: axis.start)
                line.addLine(to: axis.end)
                context.stroke(line, with: .color(style.paper.opacity(0.9)), lineWidth: 3)
                context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                if section?.retains(guide.center, relativeTo: .zero) != false,
                   let center = camera.screenPoint(guide.center, matrix: matrix, size: size), pane.contains(center) {
                    let point = Path(ellipseIn: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6))
                    context.fill(point, with: .color(style.paper))
                    context.stroke(point, with: .color(tint), lineWidth: 1.5)
                }
                let dx = axis.end.x - axis.start.x, dy = axis.end.y - axis.start.y
                let length = hypot(dx, dy)
                if length > 8, axis.visibleVertices.contains(axis.end) {
                    let x = dx / length, y = dy / length
                    var arrow = Path()
                    arrow.move(to: CGPoint(x: axis.end.x - 7 * x + 3 * y, y: axis.end.y - 7 * y - 3 * x))
                    arrow.addLine(to: axis.end)
                    arrow.addLine(to: CGPoint(x: axis.end.x - 7 * x - 3 * y, y: axis.end.y - 7 * y + 3 * x))
                    context.stroke(arrow, with: .color(tint), lineWidth: 1.5)
                }
            }
        }
    }

    private func variableFilletGuide(start: SIMD3<Double>, end: SIMD3<Double>, section: ViewportSection?) -> some View {
        let camera = document.camera
        return ViewportGuideCanvas(camera: camera, split: split, section: section) { canvas, size, matrix, pane, section in
            let ends: [(SIMD3<Double>, String, Color, CGFloat)] = [
                (start, "Start", style.linear, -1), (end, "End", style.count, 1)
            ]
            var context = canvas
            context.clip(to: Path(pane))
            for (world, title, tint, direction) in ends {
                guard section?.retains(world, relativeTo: .zero) != false,
                      let point = camera.screenPoint(world, matrix: matrix, size: size), pane.contains(point) else { continue }
                let marker = Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
                context.fill(marker, with: .color(style.paper))
                context.stroke(marker, with: .color(tint), lineWidth: 1.5)

                let label = context.resolve(Text(title).font(.caption2.weight(.semibold)).foregroundStyle(tint))
                let labelSize = label.measure(in: size)
                let width = labelSize.width + 10, height = labelSize.height + 4
                let x = max(pane.minX, min(point.x - width / 2, pane.maxX - width))
                let y = point.y + direction * (height / 2 + 8) - height / 2
                let rect = CGRect(x: x, y: y, width: width, height: height)
                guard pane.contains(rect) else { continue }
                context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(style.paper))
                context.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
            }
        }
    }

    private func pickPrompt(_ message: String, icon: String, tint: Color) -> some View {
        Label(message, systemImage: icon)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
            .padding(12)
            .allowsHitTesting(false)
    }

    private func divider(width: CGFloat, height: CGFloat, fraction: Double) -> some View {
        ZStack {
            Rectangle().fill(style.ink.opacity(0.34)).frame(width: 1)
            Image(systemName: "arrow.left.and.right")
                .font(.caption.weight(.medium))
                .frame(width: 27, height: 24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
        }
        .frame(width: 29, height: height)
        .contentShape(Rectangle())
        .position(x: width * fraction, y: height / 2)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("Solid viewport"))
            .onChanged { value in
                guard width > 0 else { return }
                split = bounded(value.location.x / width)
            })
        .accessibilityElement()
        .accessibilityLabel("Blueprint divider")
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
                            }
                            .id(feature.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .frame(height: 32)
                .scrollIndicators(.hidden)
                .defaultScrollAnchor(.trailing, for: .initialOffset)
                .scrollPosition(id: $trailPosition, anchor: .trailing)
                .onAppear { trailPosition = document.selectedFeature ?? trail.last?.id }
                .onChange(of: document.selectedFeature) { _, id in if let id { trailPosition = id } }
                .onChange(of: trail.last?.id) { _, id in if let id { trailPosition = id } }
            }
            Button { showHistory.toggle() } label: {
                Image(systemName: showHistory ? "chevron.right" : "point.3.connected.trianglepath.dotted")
                    .frame(width: 28, height: 27)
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
        let selected = feature.id == document.selectedFeature
        let state = document.part.states[feature.id]
        let icon = switch state {
        case .failed, .blocked: "exclamationmark.triangle"
        case .suppressed: "minus.circle"
        default: feature.parameters.workspaceIcon
        }
        return Button { document.selectFeature(feature.id) } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                Text(feature.name).lineLimit(1)
            }
            .font(.caption2)
            .foregroundStyle(selected ? style.linear : style.ink)
            .frame(width: 72, height: 32)
            .background(selected ? style.linear.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .help("\(feature.name) · \(state?.title ?? "Pending")")
        .accessibilityLabel("\(feature.name) in feature trail, \(state?.title ?? "Pending")")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

fileprivate struct BlueprintBodyPath: Sendable {
    struct Step: Sendable {
        let feature: Feature
        let body: EvaluatedBody

        var isRigid: Bool {
            if case .transform = feature.parameters { return true }
            return false
        }
    }

    let source: EvaluatedBody
    let steps: [Step]

    init?(from source: BodyVersion, to body: EvaluatedBody, in part: PartEvaluation) {
        guard source.bodyId == body.id, let original = part.versions[source] else { return nil }
        var current = body
        var steps: [Step] = []
        for feature in part.package.manifest.features.reversed() {
            if current.version == source { break }
            guard feature.id == current.version.featureId else { continue }
            let target = feature.inputs.compactMap { input -> BodyVersion? in
                if case .target(let version) = input { return version }
                return nil
            }.first
            guard part.states[feature.id] == .valid, let target, target.bodyId == body.id,
                  let previous = part.versions[target] else { return nil }
            steps.append(Step(feature: feature, body: current))
            current = previous
        }
        guard current.version == source else { return nil }
        self.source = original
        self.steps = Array(steps.reversed())
    }
}

struct BlueprintRigidPlacement: Sendable {
    private let rotation: simd_quatd
    private let translation: SIMD3<Double>

    init?(from source: BodyVersion, to destination: BodyVersion, in part: PartEvaluation) {
        guard let body = part.versions[destination],
              let path = BlueprintBodyPath(from: source, to: body, in: part),
              path.steps.allSatisfy(\.isRigid) else { return nil }
        self.init(movesAlong: path, in: part)
    }

    fileprivate init?(movesAlong path: BlueprintBodyPath, in part: PartEvaluation) {
        var rotation = simd_quatd(real: 1, imag: .zero)
        var translation = SIMD3<Double>.zero
        for step in path.steps.reversed() {
            guard case .transform(let move) = step.feature.parameters else { continue }
            if move.faceAlignment != nil {
                guard let alignment = part.resolvedFaceMoves[step.feature.id] else { return nil }
                translation += rotation.act(alignment.translation)
                rotation = simd_normalize(rotation * alignment.rotation)
            } else {
                let x = simd_quatd(angle: move.rotation.x, axis: SIMD3(1, 0, 0))
                let y = simd_quatd(angle: move.rotation.y, axis: SIMD3(0, 1, 0))
                let z = simd_quatd(angle: move.rotation.z, axis: SIMD3(0, 0, 1))
                translation += rotation.act(move.translation)
                rotation = simd_normalize(rotation * (z * y * x))
            }
        }
        self.rotation = rotation
        self.translation = translation
    }

    func direction(_ vector: SIMD3<Double>) -> SIMD3<Double> { rotation.act(vector) }

    func frame(_ sketch: SketchFrame) -> SketchFrame {
        SketchFrame(origin: direction(sketch.origin) + translation,
                    xDirection: direction(sketch.xDirection), yDirection: direction(sketch.yDirection))
    }
}

struct BlueprintHolePath: Sendable {
    private struct CavityEvidence: Sendable {
        let stock: Solid
        let drilled: Solid
        let centers: [SIMD3<Double>]
        let entranceRadius: Double
        let transitions: [GeometryService.HoleFaceTransition]
    }

    let body: EvaluatedBody
    let placement: BlueprintRigidPlacement
    let frame: SketchFrame
    let outward: SIMD3<Double>
    let sketchCenters: [Point2]?
    private let evidence: CavityEvidence?

    @MainActor
    init?(from source: BodyVersion, to body: EvaluatedBody, in part: PartEvaluation) {
        guard let path = BlueprintBodyPath(from: source, to: body, in: part),
              let feature = part.package.manifest.features.first(where: { $0.id == source.featureId }),
              case .hole(let hole) = feature.parameters,
              let frame = part.holeLayoutFrames[source.featureId], let outward = part.holeOutwardNormals[source.featureId],
              path.steps.allSatisfy({ Self.canInspectCavityAfter($0.feature.parameters) }),
              let placement = BlueprintRigidPlacement(movesAlong: path, in: part) else { return nil }
        self.body = body
        self.placement = placement
        self.frame = frame
        self.outward = outward
        if let ids = hole.sketchCenters {
            guard case .profile(let sketchID)? = feature.inputs.last, let sketch = part.sketches[sketchID] else { return nil }
            let centers = SceneDocument.projectedHoleCenters(ids, from: sketch, onto: frame)
            guard centers.count == ids.count else { return nil }
            sketchCenters = centers
        } else {
            sketchCenters = nil
        }
        if path.steps.allSatisfy(\.isRigid) {
            evidence = nil
            return
        }
        guard case .target(let target)? = feature.inputs.first,
              let stock = part.versions[target] else { return nil }
        let guide = HolePlacementGuide(parameters: hole, frame: frame, sketchCenters: sketchCenters)
        let positions = BlueprintHolePositions(hole: hole, diagnostics: part.patternCutDiagnostics[source.featureId])
        let centers = positions.centers(in: guide).map(frame.world)
        guard !centers.isEmpty, let entranceRadius = guide.radii.last else { return nil }
        let transitions = path.steps.map {
            GeometryService.HoleFaceTransition(solid: $0.body.scene.solid, isRigidPlacement: $0.isRigid)
        }
        evidence = CavityEvidence(stock: stock.scene.solid, drilled: path.source.scene.solid, centers: centers,
                                  entranceRadius: entranceRadius, transitions: transitions)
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
        case .extrude(let extrusion): extrusion.mode == .cut
        case .revolve(let revolution): revolution.mode == .cut
        case .sweep(let sweep): sweep.mode == .cut
        default: false
        }
    }
}

struct BlueprintFacePath: Sendable {
    let body: EvaluatedBody
    private let source: EvaluatedBody
    private let downstream: [Solid]
    private let onlyRigidMoves: Bool

    init?(from source: BodyVersion, to body: EvaluatedBody, in part: PartEvaluation) {
        guard let path = BlueprintBodyPath(from: source, to: body, in: part) else { return nil }
        self.body = body
        self.source = path.source
        downstream = path.steps.map { $0.body.scene.solid }
        onlyRigidMoves = path.steps.allSatisfy(\.isRigid)
    }

    func filletAnchors(using geometry: GeometryService) async throws -> BlueprintFaceAnchors {
        try await finishAnchors(\.filletFaceKeys, using: geometry)
    }

    func chamferAnchors(using geometry: GeometryService) async throws -> BlueprintFaceAnchors {
        try await finishAnchors(\.chamferFaceKeys, using: geometry)
    }

    private func finishAnchors(_ faceKeys: KeyPath<DisplayMesh, Set<UInt32>>,
                               using geometry: GeometryService) async throws -> BlueprintFaceAnchors {
        if onlyRigidMoves {
            let mesh = body.scene.mesh
            return BlueprintFaceAnchors(mesh: mesh, faces: mesh[keyPath: faceKeys])
        }
        let original = source.scene.mesh
        let keys = Set(original[keyPath: faceKeys].compactMap { original.faceReferences[$0] })
        let surviving = try await geometry.survivingFaceKeys(keys, through: downstream)
        return anchors(for: surviving)
    }

    func draftAnchors(walls: Set<String>, using geometry: GeometryService) async throws -> BlueprintFaceAnchors {
        let surviving = try await geometry.survivingFaceKeys(walls, through: [source.scene.solid] + downstream)
        return anchors(for: surviving)
    }

    private func anchors(for surviving: Set<String>) -> BlueprintFaceAnchors {
        let mesh = body.scene.mesh
        let faces = Set(mesh.faceReferences.compactMap { surviving.contains($0.value) ? $0.key : nil })
        return BlueprintFaceAnchors(mesh: mesh, faces: faces)
    }
}

struct BlueprintProjection {
    let camera: Camera
    let split: Double
    let size: CGSize
    let drawableSize: CGSize
    let pane: CGRect
    private let transform: simd_double4x4
    private let clipPlanes: [SIMD4<Double>]

    init?(camera: Camera, split: Double, size: CGSize, displayScale: CGFloat) {
        let pixelWidth = Int((size.width * displayScale).rounded())
        let pixelHeight = Int((size.height * displayScale).rounded())
        guard pixelHeight > 0, let divider = ViewportDivider(split, drawableWidth: pixelWidth) else { return nil }
        self.camera = camera
        self.split = split
        self.size = size
        drawableSize = CGSize(width: pixelWidth, height: pixelHeight)
        let rect = CGRect(origin: .zero, size: size)
        pane = rect.divided(atDistance: size.width * divider.fraction, from: .minXEdge).remainder
        let matrix = camera.matrix(aspect: Float(pixelWidth) / Float(pixelHeight), projection: .orthographic,
                                   relativeTo: camera.center)
        transform = ViewportClip.preciseTransform(matrix)
        clipPlanes = ViewportClip.frustum + [SIMD4(1, 0, 0, 1 - 2 * divider.fraction)]
    }

    func projectedPoint(_ world: SIMD3<Double>) -> CGPoint? {
        let clip = transform * SIMD4(world - camera.center, 1)
        guard clip.w > 0, clip.z >= 0, clip.z <= clip.w else { return nil }
        return screenPoint(clip)
    }

    func clippedCenter(of triangle: [SIMD3<Double>], relativeTo origin: SIMD3<Double>) -> CGPoint? {
        let offset = origin - camera.center
        let polygon = ViewportClip.polygon(triangle.map { transform * SIMD4($0 + offset, 1) }, against: clipPlanes)
        guard polygon.count >= 3 else { return nil }
        let center = polygon.reduce(SIMD4<Double>.zero, +) / Double(polygon.count)
        let point = screenPoint(center)
        return pane.contains(point) ? point : nil
    }

    func clippedMidpoint(from start: SIMD3<Double>, to end: SIMD3<Double>, relativeTo origin: SIMD3<Double>) -> CGPoint? {
        let offset = origin - camera.center
        let a = transform * SIMD4(start + offset, 1), b = transform * SIMD4(end + offset, 1)
        guard let (first, last) = ViewportClip.segment(a, b, against: clipPlanes), first != last else { return nil }
        let midpoint = (first + last) / 2
        let point = screenPoint(midpoint)
        return pane.contains(point) ? point : nil
    }

    private func screenPoint(_ clip: SIMD4<Double>) -> CGPoint {
        CGPoint(x: (clip.x / clip.w + 1) * size.width / 2,
                y: (1 - clip.y / clip.w) * size.height / 2)
    }

    func pick(at point: CGPoint, kind: SceneDocument.Pick.Kind, in bodies: [EvaluatedBody], radius: Double = 0)
        -> SceneDocument.Pick? {
        let cursor = SIMD2(Float(point.x), Float(size.height - point.y))
        guard case .solid(let hit)? = ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                                                bodies: bodies, kind: kind, split: split,
                                                                drawableSize: drawableSize, radius: radius) else { return nil }
        return hit
    }
}

struct BlueprintDiameterSelection: Sendable {
    private enum Subshape: Sendable {
        case edge(DisplayMesh.Edge, radius: Double)
        case face(UInt32)
    }

    let body: EvaluatedBody
    private let subshape: Subshape

    var source: GeometryService.DiameterSource {
        switch subshape {
        case .edge: .edge
        case .face: .face
        }
    }

    var ordinal: UInt32 {
        switch subshape {
        case .edge(let edge, _): edge.key
        case .face(let face): face
        }
    }

    init?(pick: SceneDocument.Pick, body: EvaluatedBody) {
        guard pick.version == body.version else { return nil }
        let mesh = body.scene.mesh
        let key: String
        let references: [UInt32: String]
        switch pick.kind {
        case .edge:
            key = mesh.preferredEdgeReference(pick.key)
            references = mesh.edgeReferences
        case .face:
            key = mesh.preferredFaceReference(pick.key)
            references = mesh.faceReferences
        default:
            return nil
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
            let mesh = body.scene.mesh
            return BlueprintDiameterCallout(diameter: 2 * radius, anchor: .edge(.init(mesh: mesh, edges: [edge])))
        case .face(let ordinal):
            guard let diameter = try? await geometry.diameter(of: body.scene.solid, key: "", source: .face,
                                                               meshOrdinal: ordinal) else { return nil }
            return BlueprintDiameterCallout(diameter: diameter,
                                            anchor: .face(.init(mesh: body.scene.mesh, faces: [ordinal])))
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
    fileprivate enum Anchor: Sendable {
        case edge(BlueprintEdgeAnchors)
        case face(BlueprintFaceAnchors)
    }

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
        // Match real circular result edges to the entrance plane and positions.
        // A buried shaft rim or a pattern position outside the stock has no leader.
        let matching = mesh.circularEdges.compactMap { circle -> (index: Int, edge: DisplayMesh.Edge)? in
            guard abs(circle.radius - radius) <= 1e-6,
                  abs(simd_dot(frame.normal, circle.normal)) >= 1 - 1e-10,
                  let index = centers.firstIndex(where: { simd_distance($0, circle.center) <= 1e-6 }),
                  let edge = edges[circle.key] else { return nil }
            return (index, edge)
        }
        let rims = matching.sorted {
            $0.index != $1.index ? $0.index < $1.index : $0.edge.key < $1.edge.key
        }.map(\.edge)
        anchors = BlueprintEdgeAnchors(mesh: mesh, edges: rims)
    }

    func visiblePoint(in projection: BlueprintProjection, on version: BodyVersion, bodies: [EvaluatedBody]) -> CGPoint? {
        anchors.visiblePoint(in: projection, on: version, bodies: bodies)
    }
}

fileprivate struct BlueprintEdgeAnchors: Sendable {
    let mesh: DisplayMesh
    let edges: [DisplayMesh.Edge]

    func visiblePoint(in projection: BlueprintProjection, on version: BodyVersion, bodies: [EvaluatedBody]) -> CGPoint? {
        let samplesPerEdge = 6
        let projected = edges.compactMap { edge -> (edge: UInt32, points: [CGPoint])? in
            let points = mesh.edgePoints[edge.points]
            let clipped = zip(points, points.dropFirst()).compactMap {
                projection.clippedMidpoint(from: $0, to: $1, relativeTo: mesh.origin)
            }
            let count = min(samplesPerEdge, clipped.count)
            guard count > 0 else { return nil }
            return (edge.key, (0..<count).map { clipped[$0 * clipped.count / count] })
        }
        // Try every visible instance before spending more samples on one rim.
        for sample in 0..<samplesPerEdge {
            for edge in projected where edge.points.indices.contains(sample) {
                let point = edge.points[sample]
                if let hit = projection.pick(at: point, kind: .edge, in: bodies, radius: 0.05),
                   hit.version == version, hit.meshOrdinal == edge.edge {
                    return point
                }
            }
        }
        return nil
    }
}

struct BlueprintFaceAnchors: Sendable {
    private struct Candidate: Sendable {
        let face: UInt32
        let triangle: [SIMD3<Double>]
        let normal: SIMD3<Float>
    }

    private let candidates: [Candidate]
    private let origin: SIMD3<Double>

    init(mesh: DisplayMesh, faces: Set<UInt32>) {
        origin = mesh.origin
        let faces = faces.sorted()
        let faceCount = min(faces.count, 8)
        guard faceCount > 0 else { candidates = []; return }
        let sampledFaces = (0..<faceCount).map { faces[$0 * faces.count / faceCount] }
        var triangles = Dictionary(uniqueKeysWithValues: sampledFaces.map { ($0, [Int]()) })
        for (index, face) in mesh.faceKeys.enumerated() {
            if index.isMultiple(of: 1024), Task.isCancelled { candidates = []; return }
            triangles[face]?.append(index)
        }
        let samplesPerFace = 32 / faceCount
        candidates = sampledFaces.flatMap { face -> [Candidate] in
            let indices = triangles[face] ?? []
            let count = min(indices.count, samplesPerFace)
            return (0..<count).compactMap { sample in
                let triangle = indices[sample * indices.count / count] * 3
                let a = mesh.vertices[Int(mesh.indices[triangle])]
                let b = mesh.vertices[Int(mesh.indices[triangle + 1])]
                let c = mesh.vertices[Int(mesh.indices[triangle + 2])]
                let normal = a.normal + b.normal + c.normal
                guard simd_length_squared(normal) > 1e-6 else { return nil }
                return Candidate(face: face, triangle: [a.position, b.position, c.position],
                                 normal: simd_normalize(normal))
            }
        }
    }

    func visiblePoint(in projection: BlueprintProjection, on version: BodyVersion, bodies: [EvaluatedBody]) -> CGPoint? {
        let camera = projection.camera
        let projected = candidates.compactMap { candidate -> (face: UInt32, point: CGPoint, facing: Float)? in
            let facing = simd_dot(candidate.normal, camera.eyeDirection)
            guard facing > 0.05, let point = projection.clippedCenter(of: candidate.triangle, relativeTo: origin) else { return nil }
            return (candidate.face, point, facing)
        }.sorted { $0.facing > $1.facing }
        for candidate in projected.prefix(8) {
            if let hit = projection.pick(at: candidate.point, kind: .face, in: bodies),
               hit.version == version, hit.meshOrdinal == candidate.face {
                return candidate.point
            }
        }
        return nil
    }
}

struct BlueprintCalloutPlacement {
    static let margin: CGFloat = 8
    let box: CGRect
    let contact: CGPoint

    static func wrappedLines(_ lines: [String], width: CGFloat, measure: (String) -> CGFloat) -> [String] {
        lines.flatMap { line -> [String] in
            let groups = line.components(separatedBy: " · ")
            guard groups.count > 1 else { return [line] }
            var result: [String] = []
            var row = groups[0]
            for group in groups.dropFirst() {
                let combined = "\(row) · \(group)"
                if measure(combined) <= width {
                    row = combined
                } else {
                    result.append(row)
                    row = group
                }
            }
            result.append(row)
            return result
        }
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
        let occupied = boxes.filter { !$0.isEmpty }.map { $0.insetBy(dx: -4, dy: -4) }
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
    let lines: [String]
    let anchorPoint: (BlueprintProjection) -> CGPoint?
}

private struct BlueprintCallouts: View {
    let camera: Camera
    let split: Double
    let style: WorkspaceStyle
    let labels: [BlueprintCalloutLabel]
    let obstruction: CGRect
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { context, size in
            guard let projection = BlueprintProjection(camera: camera, split: split, size: size, displayScale: displayScale)
            else { return }
            let pane = projection.pane
            let padding = CGSize(width: 6, height: 4)
            let width = pane.width - 2 * (BlueprintCalloutPlacement.margin + padding.width)
            guard width > 0 else { return }

            let font = Font.system(.caption, design: .monospaced)
            let ideal = CGFloat.greatestFiniteMagnitude
            let idealSize = CGSize(width: ideal, height: ideal)
            let projected = labels.compactMap { label in label.anchorPoint(projection).map { (label, $0) } }
            let anchors = projected.map(\.1)
            var occupied = obstruction.isEmpty ? [] : [obstruction]
            var leaders: [(anchor: CGPoint, contact: CGPoint)] = []
            var ink = context
            ink.clip(to: Path(pane))
            for (label, anchor) in projected {
                let wrapped = BlueprintCalloutPlacement.wrappedLines(label.lines, width: width) { line in
                    ink.resolve(Text(line).font(font)).measure(in: idealSize).width
                }
                let text = ink.resolve(Text(wrapped.joined(separator: "\n")).font(font).foregroundStyle(label.tint))
                let textSize = text.measure(in: CGSize(width: width, height: .greatestFiniteMagnitude))
                let boxSize = CGSize(width: min(width, ceil(textSize.width)) + 2 * padding.width,
                                     height: ceil(textSize.height) + 2 * padding.height)
                guard let placement = BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: boxSize, in: pane,
                                                                          avoiding: occupied, leavingVisible: anchors,
                                                                          leavingLeadersVisible: leaders) else { continue }
                occupied.append(placement.box)
                leaders.append((anchor, placement.contact))
                var leader = Path()
                leader.move(to: anchor)
                leader.addLine(to: placement.contact)
                ink.stroke(leader, with: .color(label.tint.opacity(0.8)), lineWidth: 1)
                ink.fill(Path(roundedRect: placement.box, cornerRadius: 4), with: .color(style.paper.opacity(0.96)))
                ink.draw(text, in: placement.box.insetBy(dx: padding.width, dy: padding.height))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum BlueprintChamferAnnotation: Sendable {
    case symmetric(Double)
    case twoDistances(Double, Double)
    case distanceAngle(Double, Double)

    init?(_ parameters: Feature.Parameters) {
        switch parameters {
        case .chamfer(let distance): self = .symmetric(distance)
        case .twoDistanceChamfer(let parameters): self = .twoDistances(parameters.distance, parameters.otherDistance)
        case .distanceAngleChamfer(let parameters): self = .distanceAngle(parameters.distance, parameters.angle)
        default: return nil
        }
    }

    var usesAngle: Bool {
        if case .distanceAngle = self { return true }
        return false
    }

    func label(unit: LengthUnit) -> String {
        func length(_ value: Double) -> String { Dimensions.format(value, unit: unit) }
        switch self {
        case .symmetric(let distance):
            return String(localized: "Chamfer \(length(distance)) \(unit.rawValue)")
        case .twoDistances(let first, let second):
            return String(localized: "Chamfer \(length(first)) × \(length(second)) \(unit.rawValue)")
        case .distanceAngle(let distance, let angle):
            return String(localized: "Chamfer \(length(distance)) \(unit.rawValue) × \(Dimensions.formatAngle(angle))°")
        }
    }
}

extension SceneDocument {
    var featureTrail: [Feature] {
        let features = part.package.manifest.features
        let records = Dictionary(uniqueKeysWithValues: features.map { ($0.id, $0) })
        func upstream(from root: CADID?) -> Set<CADID> {
            var identifiers: Set<CADID> = []
            var pending = root.map { [$0] } ?? []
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
        case .extrude(let parameters): parameters.mode == .cut ? "scissors" : "cube"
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
