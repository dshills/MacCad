import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI
import simd

extension SketchEntity {
    var pointHandles: [(reference: SketchRef, position: Point2)] {
        [SketchRef.Role.point, .start, .end, .center, .control1, .control2].compactMap { role in
            curve.point(role).map { (SketchRef(id, role), $0) }
        }
    }
}

private extension Point2 {
    func formattedCoordinates(in unit: LengthUnit) -> String {
        "X \(Dimensions.format(x, unit: unit)) · Y \(Dimensions.format(y, unit: unit)) \(unit.rawValue)"
    }
}

private extension SketchRef.Role {
    var isSplineControl: Bool { self == .control1 || self == .control2 }

    var pointLabel: String {
        switch self {
        case .control1: "Control 1"
        case .control2: "Control 2"
        default: rawValue.capitalized
        }
    }
}

private struct SketchDownstreamWarning: View {
    let problems: [PartHistory.DownstreamProblem], style: WorkspaceStyle
    var limit: Int? = nil

    var body: some View {
        if !problems.isEmpty {
            Label("Finish Sketch will ask you to review changes to downstream features.", systemImage: "exclamationmark.link")
                .font(.caption).foregroundStyle(style.count)
            let shown = limit.map { Array(problems.prefix($0)) } ?? problems
            ForEach(shown) { problem in
                LabeledContent(problem.name, value: problem.state.title).font(.caption).help(problem.message)
            }
            if let limit, problems.count > limit {
                Text("And \(problems.count - limit) more").font(.caption).foregroundStyle(style.secondary)
            }
        }
    }
}

private struct SketchOperationStatus: View {
    let working: Bool, workingTitle: String, error: String?, style: WorkspaceStyle

    var body: some View {
        if working { ProgressView(workingTitle).controlSize(.small) }
        else if let error { ErrorBanner(message: error, icon: "exclamationmark.circle.fill", tint: style.invalid) }
    }
}

private struct AutomaticSketchPreviewStatus: View {
    @ObservedObject var document: SceneDocument
    let workingTitle: String
    let preview: SketchGeometryPreview?
    let isCurrent: Bool
    let style: WorkspaceStyle
    var isPicking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if document.sketchPreviewIsQueued {
                ProgressView("Updating Preview…").controlSize(.small)
            } else {
                SketchOperationStatus(working: document.isWorking, workingTitle: workingTitle, error: document.error, style: style)
            }
            if let preview {
                if !isCurrent {
                    Text("Showing the last valid preview.").font(.caption).foregroundStyle(style.secondary)
                } else if !isPicking && !document.isWorking && !document.sketchPreviewIsQueued && document.error == nil {
                    Label(readyTitle(for: preview), systemImage: "checkmark.circle").font(.caption).foregroundStyle(style.valid)
                }
            }
            let showingSolid = document.isShowingSketchSolidPreview
            if document.canShowSketchSolidPreview || showingSolid {
                Button(showingSolid ? "Back to Sketch" : "Show Solid Preview",
                       systemImage: showingSolid ? "arrow.uturn.backward" : "cube",
                       action: document.toggleSketchSolidPreview)
                    .controlSize(.small)
            }
        }
    }

    private func readyTitle(for preview: SketchGeometryPreview) -> LocalizedStringKey {
        switch preview.rebuiltBodyCount {
        case nil: "Preview ready"
        case 0: "Preview ready · sketch only"
        case 1: "Preview ready · 1 solid rebuilt"
        case let count?: "Preview ready · \(count.formatted()) solids rebuilt"
        }
    }
}

private struct AutomaticSketchPreviewFooter: View {
    let applyTitle: LocalizedStringKey
    let canPreview: Bool, canApply: Bool
    let cancel: () -> Void, preview: () -> Void, apply: () -> Void

    var body: some View {
        HStack {
            Button("Cancel", action: cancel)
            Spacer()
            Button("Preview", action: preview).disabled(!canPreview)
            Button(applyTitle, action: apply).buttonStyle(.borderedProminent).disabled(!canApply)
        }
    }
}

struct SketchRelationInspector: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let relation: SketchRelationDraft
    let style: WorkspaceStyle

    var body: some View {
        let current = tools.selectionRevision == relation.scope.selection && document.sketchRelationIsCurrent
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(relation.kind.title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                LearningHelpButton("constraints")
            }
            if relation.constraints.count > 1 {
                LabeledContent("Lines to constrain", value: relation.constraints.count.formatted())
            }
            if current {
                if let count = relation.preview?.session.degreesOfFreedom {
                    LabeledContent("Degrees of freedom", value: count.formatted())
                }
                AutomaticSketchPreviewStatus(document: document, workingTitle: "Checking Relation…",
                                             preview: relation.preview, isCurrent: current, style: style)
            } else {
                ErrorBanner(message: "The sketch or selection changed. Cancel and choose the relation again.", tint: style.invalid)
            }
            AutomaticSketchPreviewFooter(applyTitle: "Apply Constraint", canPreview: current && document.canPreviewSketchRelation,
                                         canApply: current && document.canApplySketchRelation, cancel: document.cancelSketchRelation,
                                         preview: { document.previewSketchRelation() }, apply: document.applySketchRelation)
        }.padding(14)
    }
}

struct SketchRectangleResizeInspector: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let resize: SketchRectangleResizeDraft
    let style: WorkspaceStyle
    @FocusState private var focusedField: Field?

    private enum Field { case width, height }

    var body: some View {
        let current = tools.selectionRevision == resize.scope.selection && document.sketchRectangleResizeIsCurrent
        let unit = resize.unit.rawValue
        VStack(alignment: .leading, spacing: 12) {
            Text("Resize Rectangle").font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 8) {
                dimension("Width (\(unit))", field: .width, text: resize.width) { document.updateSketchRectangleResize(width: $0) }
                dimension("Height (\(unit))", field: .height, text: resize.height) { document.updateSketchRectangleResize(height: $0) }
            }.disabled(!current || !document.canChangeAutomaticSketchPreviewInputs)
            if current {
                AutomaticSketchPreviewStatus(document: document, workingTitle: "Checking Rectangle…",
                                             preview: resize.preview, isCurrent: resize.previewIsCurrent, style: style)
                if let bodies = resize.preview?.rebuiltBodies, bodies.count == 1, let body = bodies.first {
                    let scale = pow(resize.unit.multiplier, 3)
                    let volume = Dimensions.formatMeasurement(body.scene.properties.volume / scale, fractionDigits: 3)
                    LabeledContent("Proposed volume", value: "\(volume) \(unit)³").font(.caption).monospacedDigit()
                }
            } else {
                ErrorBanner(message: "The sketch or selection changed. Cancel and select the rectangle again.", tint: style.invalid)
            }
            AutomaticSketchPreviewFooter(applyTitle: "Apply Resize", canPreview: current && document.canPreviewSketchRectangleResize,
                                         canApply: current && document.canApplySketchRectangleResize,
                                         cancel: document.cancelSketchRectangleResize, preview: document.previewSketchRectangleResize,
                                         apply: document.applySketchRectangleResize)
        }
        .padding(14)
        .task { focusedField = .width }
    }

    private func dimension(_ label: String, field: Field, text: String, set: @escaping (String) -> Void) -> some View {
        LabeledContent(label) {
            TextField(label, text: Binding(get: { text }, set: { @MainActor in set($0) }))
                .labelsHidden().frame(maxWidth: 120).focused($focusedField, equals: field)
                .onSubmit { document.previewSketchRectangleResize() }
        }
    }
}

struct SketchEdgeProjectionInspector: View {
    @ObservedObject var document: SceneDocument
    let projection: SketchEdgeProjectionDraft
    let style: WorkspaceStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(projection.faceBoundary ? (projection.replacing ? "Replace Linked Boundary" : "Project Face Boundary")
                 : projection.replacing ? "Replace Projected Edge" : "Project Edge").font(.headline)
            Text(projection.faceBoundary
                 ? (projection.replacing ? "Choose a parallel face with the same projected outline and openings."
                    : "Pick a face parallel to the sketch plane. Its outer boundary and openings project together.")
                 : "Pick a straight edge, circular edge, or single-span spline. Circular edges must be parallel to the sketch plane.")
                .font(.callout).foregroundStyle(style.secondary)
            Picker("Source body", selection: Binding(get: { projection.body }, set: { if let body = $0 { document.chooseSketchProjectionBody(body) } })) {
                ForEach(document.sketchProjectionBodies, id: \.version) { body in
                    Text(document.bodyDisplayNames.label(for: body.id)).tag(Optional(body.version))
                }
            }.disabled(document.isWorking)
            if let body = projection.body {
                let choices = projection.faceBoundary
                    ? document.sketchProjectionFaceOptions(for: body) : document.sketchProjectionEdgeOptions(for: body)
                Menu {
                    ForEach(choices, id: \.key) { source in
                        Button(document.sketchProjectionSourceLabel(source)) {
                            document.previewSketchProjection(source, generation: document.viewportGeneration)
                        }
                    }
                } label: {
                    Text(projection.source.map { document.sketchProjectionSourceLabel($0) }
                         ?? (projection.faceBoundary ? "Choose Face" : "Choose Edge"))
                }.disabled(document.isWorking || choices.isEmpty)
            }
            if !projection.replacing {
                Picker("Use As", selection: Binding(get: { projection.construction }, set: { @MainActor in document.setSketchProjectionConstruction($0) })) {
                    Text("Profile").tag(false); Text("Construction").tag(true)
                }
                .help("Profile curves can form solids. Construction curves guide the sketch.").disabled(document.isWorking)
            }
            if let solution = projection.solution {
                if projection.faceBoundary {
                    LabeledContent("Boundary Curves", value: projection.projectedEntities.count.formatted())
                } else if let curve = solution.sketch.entities.first(where: { $0.id == projection.entity })?.curve {
                    if let center = curve.point(.center), let radius = curve.radius {
                        LabeledContent("Projected center", value: center.formattedCoordinates(in: document.unit))
                        LabeledContent("Radius", value: document.unit.formatEditableLength(radius))
                    }
                    if let start = curve.point(.start), let end = curve.point(.end) {
                        LabeledContent("Projected start", value: start.formattedCoordinates(in: document.unit))
                        if case .spline(_, let first, let second, _) = curve {
                            LabeledContent("Control 1", value: first.formattedCoordinates(in: document.unit))
                            LabeledContent("Control 2", value: second.formattedCoordinates(in: document.unit))
                        }
                        LabeledContent("Projected end", value: end.formattedCoordinates(in: document.unit))
                    }
                }
                Button("Look at Projection", systemImage: "viewfinder") { document.lookAtSketchProjection() }
            }
            if let message = document.error { ErrorBanner(message: message, icon: "exclamationmark.circle.fill", tint: style.invalid) }
            InspectorFooter(cancel: document.cancelSketchProjection,
                            primaryTitle: projection.faceBoundary ? (projection.replacing ? "Replace Boundary" : "Add Linked Boundary")
                                : projection.replacing ? "Replace Edge" : "Add Linked Edge",
                            primaryShortcut: false, primaryDisabled: projection.solution == nil || document.isWorking,
                            primary: document.applySketchProjection)
        }.padding(14)
    }
}

struct SketchMirrorInspector: View {
    @ObservedObject var document: SceneDocument
    let mirror: SketchMirrorDraft
    let session: SketchSession
    let style: WorkspaceStyle

    private var copyCount: Int { mirror.selection.subtracting([mirror.axis].compactMap { $0 }).count }

    var body: some View {
        let availableAxes = Set(document.sketchMirrorAxes.map(\.id))
        VStack(alignment: .leading, spacing: 12) {
            Text(mirror.editingLink == nil ? "Mirror Sketch" : "Edit Linked Mirror").font(.headline)
            if mirror.editingLink == nil {
                Toggle("Link to Source", isOn: Binding(get: { mirror.linked }, set: { @MainActor in document.setSketchMirrorLinked($0) }))
                    .help("Keep the copies linked to their source curves and mirror line")
                    .disabled(!document.canChangeAutomaticSketchPreviewInputs)
            }
            Picker("Mirror axis", selection: Binding(get: { mirror.axis }, set: { @MainActor in document.chooseSketchMirrorAxis($0) })) {
                Text("Choose a line").tag(nil as CADID?)
                if let axis = mirror.axis, !availableAxes.contains(axis) { Text("Unavailable line").tag(Optional(axis)).disabled(true) }
                ForEach(Array(session.draft.entities.enumerated()), id: \.element.id) { index, entity in
                    if availableAxes.contains(entity.id) {
                        Text(entity.construction ? "Line \(index + 1) · Construction" : "Line \(index + 1)").tag(Optional(entity.id))
                    }
                }
            }.disabled(!document.canChangeAutomaticSketchPreviewInputs)
            if mirror.axis == nil {
                Text("Pick a line in the sketch or choose it above.").font(.caption).foregroundStyle(style.secondary)
            } else if copyCount == 0 {
                Text("Choose a different axis to mirror the selected line.").font(.caption).foregroundStyle(style.secondary)
            } else {
                LabeledContent("Curves to copy", value: "\(copyCount)")
            }
            if mirror.previewIsCurrent { SketchDownstreamWarning(problems: mirror.downstreamProblems, style: style) }
            AutomaticSketchPreviewStatus(document: document, workingTitle: "Checking Mirror…",
                                         preview: mirror.preview, isCurrent: document.sketchSolidPreviewIsCurrent, style: style)
            AutomaticSketchPreviewFooter(applyTitle: "Apply Mirror", canPreview: document.canPreviewSketchMirror,
                                         canApply: document.canApplySketchMirror, cancel: document.cancelSketchMirror,
                                         preview: document.previewSketchMirror, apply: document.applySketchMirror)
        }.padding(14)
    }
}

struct SketchOutlineInspector: View {
    @ObservedObject var document: SceneDocument
    let outline: SketchOutlineDraft
    let session: SketchSession
    let style: WorkspaceStyle

    var body: some View {
        let available = Set(document.sketchOutlineOptions.map(\.id))
        VStack(alignment: .leading, spacing: 12) {
            Text(outline.editingLink == nil ? "Offset Outline" : "Edit Outline Offset").font(.headline)
            Group {
                if outline.editingLink == nil {
                    Picker("Boundary", selection: Binding(get: { outline.boundary }, set: { document.setSketchOutlineBoundary($0) })) {
                        Text("Choose a curve").tag(nil as CADID?)
                        ForEach(Array(session.draft.entities.enumerated()), id: \.element.id) { index, entity in
                            if available.contains(entity.id) {
                                Text("\(entity.curve.kind.rawValue.capitalized) \(index + 1)").tag(Optional(entity.id))
                            }
                        }
                    }
                    if outline.boundary == nil {
                        Text("Pick a curve on the closed boundary.").font(.caption).foregroundStyle(style.secondary)
                    }
                    Toggle("Link to Source", isOn: Binding(get: { outline.linked }, set: { document.setSketchOutlineLinked($0) }))
                        .help("Rebuild the offset when the source or distance changes")
                }
                enumPicker("Direction", selection: Binding(get: { outline.direction }, set: { document.setSketchOutlineDirection($0) }))
                    .pickerStyle(.segmented)
                HStack(spacing: 8) {
                    let label = "Distance (\(document.unit.rawValue))"
                    Text(label)
                    TextField(label, text: Binding(get: { outline.distance }, set: { document.setSketchOutlineDistance($0) }))
                        .labelsHidden().accessibilityLabel(label)
                        .onSubmit { if !document.canApplySketchOutline { document.previewSketchOutline() } }
                }
            }.disabled(!document.canChangeAutomaticSketchPreviewInputs)
            AutomaticSketchPreviewStatus(document: document, workingTitle: "Checking Offset…",
                                         preview: outline.preview, isCurrent: document.sketchSolidPreviewIsCurrent, style: style)
            AutomaticSketchPreviewFooter(applyTitle: "Apply Offset", canPreview: document.canPreviewSketchOutline,
                                         canApply: document.canApplySketchOutline, cancel: document.cancelSketchOutline,
                                         preview: document.previewSketchOutline, apply: document.applySketchOutline)
        }.padding(14)
    }
}

struct GridStepSummary: View {
    let unit: LengthUnit
    let angle: Double
    let column: Point2?
    let row: Point2?
    var axes = ("X", "Y")

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent("Grid rotation", value: LengthUnit.formatAngle(angle))
            if let column { step("Column step", column) }
            if let row { step("Row step", row) }
        }.font(.caption).monospacedDigit()
    }

    private func step(_ label: String, _ delta: Point2) -> some View {
        LabeledContent(label, value: "\(axes.0) \(Dimensions.format(delta.x, unit: unit)) · \(axes.1) \(unit.formatEditableLength(delta.y))")
    }
}

struct SketchPatternInspector: View {
    @ObservedObject var document: SceneDocument
    let pattern: SketchPatternDraft
    let style: WorkspaceStyle
    @FocusState private var focused: SketchPatternDimension?

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(pattern.editing ? "Edit Sketch Pattern" : "\(pattern.kind.rawValue) Sketch Pattern")
                .font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    if !pattern.editing {
                        enumPicker("Layout", selection: Binding(get: { pattern.kind }, set: { document.setSketchPatternKind($0) }))
                            .pickerStyle(.segmented).disabled(!document.canChangeAutomaticSketchPreviewInputs || pattern.pickingCenter)
                    }
                    LabeledContent("Source curves", value: pattern.sources.count.formatted())
                    Text(pattern.kind == .rectangular ? "Counts include the original. Negative spacing reverses a direction. Positive angles turn the grid counterclockwise from +X. Copies stay parallel to the source."
                         : "Instances include the original. A partial sweep places the last copy at the entered angle.")
                        .font(.caption).foregroundStyle(style.secondary)
                    ForEach(pattern.kind.dimensions, id: \.self) { patternField($0) }
                    if pattern.kind == .rectangular {
                        Text("Enter −360° to 360° or an angle parameter.").font(.caption).foregroundStyle(style.secondary)
                    }
                    if pattern.kind == .circular {
                        PickToggleButton(active: pattern.pickingCenter, title: "Pick Center",
                                         activeTitle: "Cancel Center Pick", icon: "scope", activeIcon: "scope") {
                            focused = nil; document.toggleSketchPatternCenterPicking()
                        }.disabled(!document.canChangeAutomaticSketchPreviewInputs)
                        if pattern.pickingCenter {
                            Text("Click the sketch to place the center. It snaps to nearby points or line midpoints.")
                                .font(.caption).foregroundStyle(style.secondary)
                        }
                    }
                    if document.sketchSolidPreviewIsCurrent {
                        placementSummary
                        SketchDownstreamWarning(problems: pattern.downstreamProblems, style: style)
                    }
                }
            }
            AutomaticSketchPreviewStatus(document: document, workingTitle: "Checking Pattern…", preview: pattern.preview,
                                         isCurrent: document.sketchSolidPreviewIsCurrent, style: style, isPicking: pattern.pickingCenter)
            AutomaticSketchPreviewFooter(applyTitle: "Apply Pattern", canPreview: document.canPreviewSketchPattern,
                                         canApply: document.canApplySketchPattern, cancel: document.cancelSketchPattern,
                                         preview: document.previewSketchPattern, apply: document.applySketchPattern)
        }.padding(14)
    }

    @ViewBuilder private var placementSummary: some View {
        if let draft = pattern.preview?.session.draft {
            if let grid = draft.rectangularPatterns.first(where: { $0.id == pattern.linkID }) {
                LabeledContent("Positions", value: (grid.columns * grid.rows).formatted()).monospacedDigit()
                if grid.angle != 0 || pattern.preview?.session.dimensionFormulas[.pattern(grid.id, .gridAngle)] != nil {
                    GridStepSummary(unit: document.unit, angle: grid.angle,
                                    column: grid.columns > 1 ? grid.offset(row: 0, column: 1) : nil,
                                    row: grid.rows > 1 ? grid.offset(row: 1, column: 0) : nil)
                }
            } else if let circle = draft.circularPatterns.first(where: { $0.id == pattern.linkID }) {
                LabeledContent("Positions", value: circle.count.formatted()).monospacedDigit()
            }
        }
    }

    private func patternField(_ field: SketchPatternDimension) -> some View {
        let label = switch field.parameterKind {
        case .length: "\(field.label) (\(document.unit.rawValue))"
        case .angle: "\(field.label) (°)"
        case .number: field.label
        }
        return LabeledContent(label) {
            TextField(label, text: Binding(get: { pattern.fields[field, default: ""] }, set: { document.setSketchPatternField(field, text: $0) }))
                .labelsHidden().accessibilityLabel(field.label).focused($focused, equals: field).frame(maxWidth: 145)
                .onSubmit { if !document.canApplySketchPattern { document.previewSketchPattern() } }
        }.disabled(!document.canChangeAutomaticSketchPreviewInputs || pattern.pickingCenter)
    }
}

struct SketchCornerInspector: View {
    private enum Field: Hashable { case radius, firstSetback, secondSetback }

    @ObservedObject var document: SceneDocument
    let corner: SketchFilletDraft
    let session: SketchSession
    let style: WorkspaceStyle
    @FocusState private var focusedField: Field?

    var body: some View {
        let released = corner.previewMatchesInputs ? corner.review?.releasedConstraints ?? [] : []
        let downstream = corner.previewMatchesInputs ? corner.review?.downstreamProblems ?? [] : []
        let action = corner.kind == .chamfer ? "Chamfer" : "Fillet"
        VStack(alignment: .leading, spacing: 12) {
            Text("Sketch \(action)").font(.headline)
            Group {
                linePicker(first: true); linePicker(first: false)
                if corner.lines.count < 2 {
                    Text("Pick two straight sides of the same corner.").font(.caption).foregroundStyle(style.secondary)
                }
                if corner.kind == .chamfer {
                    Picker("Setbacks", selection: Binding(get: { corner.usesTwoSetbacks }, set: { @MainActor in document.setSketchChamferUsesTwoSetbacks($0) })) {
                        Text("Equal").tag(false); Text("Two Distances").tag(true)
                    }.pickerStyle(.segmented)
                    dimensionField(corner.usesTwoSetbacks ? "First setback" : "Setback", value: corner.firstSetback,
                                   field: .firstSetback) { document.setSketchChamferSetbacks($0, first: true) }
                    if corner.usesTwoSetbacks {
                        dimensionField("Second setback", value: corner.secondSetback, field: .secondSetback) {
                            document.setSketchChamferSetbacks($0, first: false)
                        }
                    }
                } else {
                    dimensionField("Radius", value: corner.radius, field: .radius, set: document.setSketchFilletRadius)
                }
            }.disabled(document.isWorking)
            if document.isWorking || document.error != nil {
                SketchOperationStatus(working: document.isWorking, workingTitle: "Checking \(action)…", error: document.error, style: style)
            } else if !released.isEmpty {
                ErrorBanner(message: "Applying removes \(released.map(constraintLabel).joined(separator: ", ")).",
                            icon: "exclamationmark.triangle", tint: style.count)
            }
            SketchDownstreamWarning(problems: downstream, style: style, limit: 3)
            if corner.review != nil, !corner.previewMatchesInputs {
                Text("Previous preview").font(.caption).foregroundStyle(style.secondary)
            }
            InspectorFooter(cancelShortcut: false, cancel: document.cancelSketchFillet,
                            primaryTitle: corner.previewMatchesInputs ? (released.isEmpty ? "Apply \(action)" : "Apply and Remove Constraints") : "Preview",
                            primaryShortcut: corner.previewMatchesInputs ? (focusedField == nil && released.isEmpty) : focusedField == nil,
                            primaryDisabled: corner.previewMatchesInputs ? !document.canApplySketchFillet : (corner.lines.count != 2 || document.isWorking),
                            primary: corner.previewMatchesInputs ? document.applySketchFillet : document.previewSketchFillet)
        }.padding(14)
    }

    private func dimensionField(_ title: String, value: String, field: Field, set: @escaping (String) -> Void) -> some View {
        let label = "\(title) (\(document.unit.rawValue))"
        return LabeledContent(label) {
            TextField(label, text: Binding(get: { value }, set: { @MainActor in set($0) }))
                .labelsHidden().accessibilityLabel(label).frame(maxWidth: 115).focused($focusedField, equals: field)
                .onSubmit { Task { @MainActor in await Task.yield(); if !document.canApplySketchFillet { document.previewSketchFillet() } } }
        }
    }

    private func linePicker(first: Bool) -> some View {
        let options = Set(document.sketchFilletOptions.map(\.id)), other = first ? corner.second : corner.first
        return Picker(first ? "First Line" : "Second Line",
                      selection: Binding(get: { first ? corner.first : corner.second }, set: { document.setSketchFilletLine($0, first: first) })) {
            Text("Choose a line").tag(nil as CADID?)
            ForEach(Array(session.draft.entities.enumerated()), id: \.element.id) { index, entity in
                if options.contains(entity.id), entity.id != other { Text("Line \(index + 1)").tag(Optional(entity.id)) }
            }
        }
    }

    private func constraintLabel(_ constraint: SketchConstraint) -> String {
        let title = constraint.kind.title.lowercased()
        if let formula = session.dimensionFormulas[.scalar(constraint.id)] { return "\(title) (\(formula.localized()))" }
        if case .scalar(let value) = constraint.value {
            return constraint.kind == .angle ? "\(title) (\(Dimensions.formatAngle(value))°)"
                : "\(title) (\(document.unit.formatEditableLength(value)))"
        }
        return title
    }
}

struct SketchPasteInspector: View {
    @ObservedObject var document: SceneDocument
    let paste: SketchPasteDraft
    let style: WorkspaceStyle
    @FocusState private var coordinateFocus: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste Sketch").font(.headline)
            Text("Click the sketch to place the anchor, or enter exact coordinates.")
                .font(.callout).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
            LabeledContent("Curves to paste", value: paste.payload.geometry.entities.count.formatted())
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                coordinate("X", axis: 0, value: paste.x)
                coordinate("Y", axis: 1, value: paste.y)
            }.disabled(document.isWorking)
            if !clipboardChanges.isEmpty {
                Label(clipboardChanges.joined(separator: " · "), systemImage: "info.circle")
                    .font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !paste.formulasKept {
                Text("Formula-driven dimensions use their copied values in this document.")
                    .font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
            }
            SketchOperationStatus(working: document.isWorking, workingTitle: "Checking Placement…", error: document.error, style: style)
            InspectorFooter(cancelShortcut: false, cancel: document.cancelSketchPaste,
                            primaryTitle: document.canApplySketchPaste ? "Apply Paste" : "Preview",
                            primaryShortcut: coordinateFocus == nil,
                            primaryDisabled: !document.canApplySketchPaste && document.isWorking,
                            primary: document.canApplySketchPaste ? document.applySketchPaste : document.previewSketchPaste)
        }.padding(14)
    }

    private var clipboardChanges: [String] {
        let p = paste.payload
        return [(p.omittedConstraints, "constraint", "omitted"), (p.detachedOffsets, "offset", "detached"),
                (p.detachedProjections, "projection", "detached"), (p.detachedPatterns ?? 0, "pattern", "detached"),
                (p.detachedMirrors ?? 0, "mirror", "detached")].compactMap { count, noun, action in
            count > 0 ? "\(count.formatted()) \(noun)\(count == 1 ? "" : "s") \(action)" : nil
        }
    }

    private func coordinate(_ title: String, axis: Int, value: String) -> some View {
        let label = "\(title) (\(document.unit.rawValue))"
        return GridRow {
            Text(label)
            TextField(label, text: Binding(get: { value }, set: { document.setSketchPasteCoordinate($0, axis: axis) }))
                .labelsHidden().accessibilityLabel("Paste anchor \(title)").focused($coordinateFocus, equals: axis)
                .onSubmit { Task { @MainActor in await Task.yield(); if !document.canApplySketchPaste { document.previewSketchPaste() } } }
        }
    }
}

struct SketchMoveInspector: View {
    @ObservedObject var document: SceneDocument
    let move: SketchMoveDraft
    let style: WorkspaceStyle
    @FocusState private var coordinateFocus: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(move.mode.title).font(.headline)
            LabeledContent("Curves to \(move.mode.verb)", value: move.selection.count.formatted())
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                if move.mode == .rotate {
                    input("Angle", unit: "°", accessibility: "Rotation angle", index: 2,
                          value: move.amount, update: document.setSketchTransformAmount)
                } else if move.mode == .scale {
                    input("Scale Factor", unit: nil, accessibility: "Scale factor", index: 2,
                          value: move.amount, update: document.setSketchTransformAmount)
                }
                coordinate(move.mode.usesPivot ? "Pivot X" : "Horizontal", axis: 0, value: move.x)
                coordinate(move.mode.usesPivot ? "Pivot Y" : "Vertical", axis: 1, value: move.y)
            }.disabled(document.isWorking || move.pickingPivot)
            if move.mode.usesPivot {
                PickToggleButton(active: move.pickingPivot, title: "Pick Pivot", activeTitle: "Cancel Pivot Pick", icon: "scope") {
                    coordinateFocus = nil
                    document.toggleSketchPivotPicking()
                }.disabled(document.isWorking)
            }
            Text(transformHint)
                .font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
            if let preview = move.presentedPreview {
                HStack(spacing: 14) {
                    legend("Current", color: style.secondary.opacity(0.65), dashed: false)
                    legend(move.previewIsCurrent ? "Proposed" : "Previous preview", color: style.linear.opacity(move.previewIsCurrent ? 1 : 0.65), dashed: true)
                }
                let linkedCount = preview.source.subtracting(move.selection).count
                if linkedCount > 0 {
                    Text("\(linkedCount.formatted()) linked \(linkedCount == 1 ? "curve updates" : "curves update").")
                        .font(.caption).foregroundStyle(style.secondary)
                }
            }
            if move.presentedPreview != nil, !move.volumeChanges.isEmpty {
                Label("Solid volume changes", systemImage: "cube").font(.caption.weight(.semibold)).foregroundStyle(style.count)
                ViewThatFits(in: .vertical) {
                    volumeChanges.fixedSize(horizontal: false, vertical: true)
                    ScrollView { volumeChanges }.frame(height: 106)
                }.frame(maxHeight: 106, alignment: .topLeading)
            }
            SketchOperationStatus(working: document.isWorking, workingTitle: "Checking \(move.mode.action.capitalized)…",
                                  error: document.error, style: style)
            InspectorFooter(cancelShortcut: false, cancel: document.cancelSketchMove,
                            primaryTitle: document.canApplySketchMove ? "Apply \(move.mode.action.capitalized)" : "Preview",
                            primaryShortcut: coordinateFocus == nil,
                            primaryDisabled: move.pickingPivot || (!document.canApplySketchMove && document.isWorking),
                            primary: document.canApplySketchMove ? document.applySketchMove : document.previewSketchMove)
        }.padding(14)
    }

    private var transformHint: String {
        if move.pickingPivot { return "Click a point on the original sketch to set the pivot." }
        switch move.mode {
        case .translate: return "Positive distances move right and up."
        case .rotate: return "Positive angles turn counterclockwise."
        case .scale: return "A factor of 2 doubles lengths. A factor of 0.5 halves them."
        }
    }

    private var volumeChanges: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(move.volumeChanges) { change in
                VStack(alignment: .leading, spacing: 2) {
                    Text(change.name).fontWeight(.medium).lineLimit(1)
                    Text(volumeChangeLabel(change)).monospacedDigit()
                }.font(.caption).foregroundStyle(style.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func volumeChangeLabel(_ change: SketchMoveVolumeChange) -> String {
        let unit = document.unit, scale = pow(unit.multiplier, 3)
        let current = Dimensions.formatMeasurement(change.current / scale, fractionDigits: 3)
        let proposed = Dimensions.formatMeasurement(change.proposed / scale, fractionDigits: 3)
        if current != proposed { return "\(current) → \(proposed) \(unit.rawValue)³" }
        return "\(Dimensions.formatMeasurement(change.current, fractionDigits: 6)) → \(Dimensions.formatMeasurement(change.proposed, fractionDigits: 6)) mm³"
    }

    private func legend(_ title: String, color: Color, dashed: Bool) -> some View {
        HStack(spacing: 5) {
            Path { $0.move(to: CGPoint(x: 0, y: 3)); $0.addLine(to: CGPoint(x: 19, y: 3)) }
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [4, 3] : [])).frame(width: 19, height: 6)
            Text(title).font(.caption).foregroundStyle(style.secondary)
        }
    }

    private func coordinate(_ title: String, axis: Int, value: String) -> some View {
        input(title, unit: document.unit.rawValue, accessibility: move.mode.usesPivot ? title : "\(title) move",
              index: axis, value: value) { document.setSketchMoveCoordinate($0, axis: axis) }
    }

    private func input(_ title: String, unit: String?, accessibility: String, index: Int,
                       value: String, update: @escaping (String) -> Void) -> some View {
        let label = unit.map { "\(title) (\($0))" } ?? title
        return GridRow {
            Text(label)
            TextField(label, text: Binding(get: { value }, set: { @MainActor in update($0) }))
                .labelsHidden().accessibilityLabel(accessibility).focused($coordinateFocus, equals: index)
                .onSubmit { Task { @MainActor in await Task.yield(); if !document.canApplySketchMove { document.previewSketchMove() } } }
        }
    }
}

@MainActor
final class SketchTools: ObservableObject {
    private struct PendingCurveSpan {
        let id: CADID
        let continuesFromEnd: Bool
    }

    struct DimensionRequest: Identifiable {
        let choice: SketchDraft.ConstraintChoice
        let menu: UUID
        let id = UUID()
    }

    struct Marquee {
        let start: Point2
        var end: Point2
        let toggling: Bool
        let baseSelection: [SketchRef]
        var hits: [SketchRef] = []

        var mode: SketchSelectionBox.Mode { end.x < start.x ? .crossing : .window }

        var prospectiveSelection: [SketchRef] {
            guard toggling else { return hits }
            let hitCurves = Set(hits.compactMap(\.entityId)), selected = Set(baseSelection)
            let untouched = baseSelection.filter { $0.entityId.map { !hitCurves.contains($0) } ?? true }
            return untouched + hits.filter { !selected.contains($0) }
        }
    }

    enum PrecisionInput: Hashable {
        case dimensionedRectangle, angledRectangle, dimensionedSlot, dimensionedKeyhole, dimensionedBelt, dimensionedArc, dimensionedArcSlot
        case dimensionedShaft, dimensionedKeyway, angledKeyway, dimensionedSplinedShaft, indexedSplinedShaft
        case regularPolygon, angledPolygon, roundedRectangle, angledRoundedRectangle, dogbonePocket, tBonePocket

        var panel: Self {
            switch self {
            case .angledRectangle: .dimensionedRectangle
            case .angledKeyway: .dimensionedKeyway
            case .indexedSplinedShaft: .dimensionedSplinedShaft
            case .angledPolygon: .regularPolygon
            case .angledRoundedRectangle: .roundedRectangle
            case .tBonePocket: .dogbonePocket
            default: self
            }
        }
    }

    struct PrecisionInputRequest: Equatable {
        let input: PrecisionInput
        let id = UUID()
    }

    struct PrimitivePress {
        let location: CGPoint
        let anchor: SketchDrawingInference
        var didDrag = false
    }

    enum Tool: String, CaseIterable {
        case select = "Select", point = "Point", line = "Line", rectangle = "Rectangle", circle = "Circle"
        case slot = "Slot"
        case arc = "Arc", spline = "Spline", trim = "Trim", extend = "Extend", translate = "Translate", deform = "Deform"

        var needsGeometry: Bool {
            switch self {
            case .trim, .extend, .translate, .deform: true
            default: false
            }
        }

        var icon: String {
            switch self {
            case .select: "cursorarrow"; case .point: "diamond"; case .line: "line.diagonal"; case .rectangle: "rectangle"; case .circle: "circle"
            case .slot: "capsule"
            case .arc: "point.topleft.down.to.point.bottomright.curvepath"; case .spline: "scribble"
            case .trim: "scissors"; case .extend: "arrow.right.to.line"
            case .translate: "arrow.up.and.down.and.arrow.left.and.right"
            case .deform: "arrow.up.right"
            }
        }

        var prompts: [String] {
            switch self {
            case .select: ["Select geometry or drag a point"]
            case .point: ["Place a sketch point"]
            case .line: ["Place the start point", "Place the end point"]
            case .rectangle: ["Drag between corners or click the first corner", "Place the opposite corner"]
            case .circle: ["Drag from the center or click to place it", "Click the rim or enter a diameter"]
            case .slot: ["Drag between slot centers or click the first center", "Place the second center", "Click or drag to set the slot width"]
            case .arc: ["Place the start point", "Place a point on the arc", "Place the end point"]
            case .spline: ["Place the start point", "Place control point 1", "Place control point 2", "Place the end point"]
            case .trim: ["Click the span to remove"]
            case .extend: ["Click a line or arc endpoint"]
            case .translate: ["Drag a point to move its connected geometry"]
            case .deform: ["Drag a point to reshape its connected lines"]
            }
        }

        var pointCount: Int {
            switch self {
            case .point: 1; case .line, .rectangle, .circle: 2; case .arc, .slot: 3; case .spline: 4
            case .select, .trim, .extend, .translate, .deform: 0
            }
        }

        var usesPrimitivePointer: Bool { self == .line || self == .rectangle || self == .circle || self == .slot }

        var directTransform: SketchDirectTransformKind? {
            switch self { case .translate: .translate; case .deform: .deform; default: nil }
        }
    }

    @Published var tool = Tool.select
    @Published var selection: [SketchRef] = [] {
        didSet { if oldValue != selection { selectionRevision = UUID() } }
    }
    private(set) var selectionRevision = UUID()
    @Published var guides: [Point2] = []
    @Published var pendingTrim: SketchTrim?
    @Published var pendingExtend: SketchExtend?
    @Published var dimensionRequest: DimensionRequest?
    @Published var highlightedConstraint: CADID?
    @Published var highlightedReference: SketchRef?
    @Published var focusedConstraint: CADID?
    @Published private(set) var focusRequest = UUID()
    @Published private(set) var toolActivation = UUID()
    @Published private(set) var cancellation = UUID()
    @Published private(set) var precisionInputRequest: PrecisionInputRequest?
    @Published private(set) var marquee: Marquee?
    @Published var usesTangentSplineJoin = false
    @Published var usesTangentArcJoin = false
    @Published var keepsLineSnapConstraints = true
    @Published var snapsToGrid = false
    @Published var referenceDimensions: SketchReferenceDimension.Visibility = .selected
    @Published var positionsReferenceLabels = false
    @Published private var pendingCurveSpan: PendingCurveSpan?
    @Published var primitivePress: PrimitivePress?
    @Published var primitiveWidth = ""
    @Published var primitiveHeight = ""
    var guideSnaps: [SketchSnap?] = []
    var placingCurveSpan: Bool { pendingCurveSpan != nil }

    func choose(_ tool: Tool) {
        cancelMarquee(); self.tool = tool; pendingTrim = nil; pendingExtend = nil; usesTangentSplineJoin = false
        resetDrawingPoints()
    }

    func resetDrawingPoints() {
        cancelPrimitivePress()
        guides = []; guideSnaps = []; pendingCurveSpan = nil; usesTangentArcJoin = false; toolActivation = UUID()
        if !primitiveWidth.isEmpty { primitiveWidth = "" }
        if !primitiveHeight.isEmpty { primitiveHeight = "" }
    }

    func cancelInteraction() {
        if primitivePress != nil || marquee != nil { cancelGesture(); return }
        else if dimensionRequest != nil { dimensionRequest = nil }
        else if pendingTrim != nil { pendingTrim = nil }
        else if pendingExtend != nil { pendingExtend = nil }
        else if tool.usesPrimitivePointer, !guides.isEmpty { resetDrawingPoints() }
        else if tool != .select { choose(.select) }
        else { clearSelection() }
        cancelGesture()
    }

    func cancelGesture() { cancelMarquee(); cancelPrimitivePress(); cancellation = UUID() }
    func cancelPrimitivePress() { if primitivePress != nil { primitivePress = nil } }
    func beginMarquee(at start: Point2, toggling: Bool) { marquee = Marquee(start: start, end: start, toggling: toggling, baseSelection: selection) }

    func updateMarquee(to end: Point2, in entities: [SketchEntity]) {
        guard var updated = marquee else { return }
        updated.end = end
        let box = SketchSelectionBox(minimum: simd_min(updated.start, end), maximum: simd_max(updated.start, end))
        updated.hits = box.hits(in: entities, mode: updated.mode)
        marquee = updated
    }

    func finishMarquee() { guard let marquee else { return }; replaceSelection(marquee.prospectiveSelection); cancelMarquee() }
    func cancelMarquee() { if marquee != nil { marquee = nil } }
    func reset() {
        choose(.select); dimensionRequest = nil; clearSelection()
        keepsLineSnapConstraints = true; snapsToGrid = false
        referenceDimensions = .selected; positionsReferenceLabels = false
    }
    func clearSelection() { replaceSelection([]) }

    func replaceSelection(_ references: [SketchRef]) {
        selection = references; focusedConstraint = nil; highlightedConstraint = nil; highlightedReference = nil
    }

    func select(_ ref: SketchRef, additive: Bool) {
        focusedConstraint = nil
        if additive {
            if let index = selection.firstIndex(of: ref) { selection.remove(at: index) }
            else { selection.append(ref) }
        } else { selection = [ref] }
    }

    func focus(_ constraint: CADID) { focusedConstraint = constraint; focusRequest = UUID() }
    func openPrecisionInput(_ input: PrecisionInput) { choose(.select); precisionInputRequest = .init(input: input) }

    func splineJoin(in draft: SketchDraft) -> (anchor: Point2, direction: Point2)? {
        guard tool == .spline, case .point(let start)? = guideSnaps.first.flatMap({ $0 }) else { return nil }
        return Self.endpointContinuation(from: start, in: draft)
    }

    var requestsSplineTangent: Bool {
        guard tool == .spline, usesTangentSplineJoin, case .point(let start)? = guideSnaps.first ?? nil else { return false }
        return start.role == .start || start.role == .end
    }

    private static func endpointContinuation(from start: SketchRef, in draft: SketchDraft) -> (anchor: Point2, direction: Point2)? {
        guard let curve = draft.entities.first(where: { $0.id == start.entityId })?.curve,
              let anchor = curve.point(start.role), let tangent = curve.tangentAwayFromEndpoint(start.role) else { return nil }
        return (anchor, -tangent)
    }

    func arcJoin(in draft: SketchDraft) -> (anchor: Point2, direction: Point2)? {
        guard tool == .arc, case .point(let start)? = guideSnaps.first ?? nil else { return nil }
        return Self.endpointContinuation(from: start, in: draft)
    }

    func startTangentArc(at reference: SketchRef, in document: SceneDocument) {
        guard guides.isEmpty, let draft = document.sketch?.draft,
              let join = Self.endpointContinuation(from: reference, in: draft) else { return }
        placeArcPoint(join.anchor, snap: .point(reference), in: document)
        if !guides.isEmpty { usesTangentArcJoin = true }
    }

    func placeArcPoint(_ point: Point2, snap: SketchSnap?, in document: SceneDocument) {
        guard tool == .arc, document.canChooseSketchTool, !document.isSolvingSketchDraft,
              let draft = document.sketch?.draft else { return }
        resolveCurveSpan(in: draft)
        guard guides.count < Tool.arc.pointCount else { return }
        if usesTangentArcJoin, guides.count == 1, case .point(let start)? = guideSnaps.first ?? nil {
            do { _ = try Self.tangentArc(from: start, to: point, in: draft) }
            catch { document.report(error); return }
            let id = CADID()
            guides.append(point); guideSnaps.append(snap)
            pendingCurveSpan = PendingCurveSpan(id: id, continuesFromEnd: snap == nil)
            document.editSketch { draft in
                let end: Point2
                if let snap {
                    guard let position = snap.position(in: draft) else {
                        throw SketchError.invalid("The arc endpoint snap is no longer available.")
                    }
                    end = position
                } else { end = point }
                let curve = try Self.tangentArc(from: start, to: end, in: draft)
                Self.add(curve, id: id, attachments: [(.start, .point(start)), (.end, snap)], to: &draft)
                draft.constraints.append(.init(.tangentAtJoin, [start, SketchRef(id, .start)]))
            }
            return
        }
        guides.append(point); guideSnaps.append(snap)
        guard guides.count == Tool.arc.pointCount else { return }
        let id = CADID(), points = guides, snaps = guideSnaps
        pendingCurveSpan = PendingCurveSpan(id: id, continuesFromEnd: false)
        document.editSketch { try Self.draw(.arc, guides: points, snaps: snaps, in: &$0, curveID: id) }
    }

    func tangentArcPreview(to point: Point2, in draft: SketchDraft) -> Curve? {
        guard usesTangentArcJoin, case .point(let start)? = guideSnaps.first ?? nil else { return nil }
        let end = placingCurveSpan && guides.count == 2 ? guides[1] : point
        return try? Self.tangentArc(from: start, to: end, in: draft)
    }

    private static func tangentArc(from start: SketchRef, to end: Point2, in draft: SketchDraft) throws -> Curve {
        guard let join = endpointContinuation(from: start, in: draft) else {
            throw SketchError.invalid("Choose a start endpoint with a defined tangent.")
        }
        let arc = try Curve.tangentArc(from: join.anchor, toward: join.direction, to: end)
        guard draft.coordinateSpace.contains(end), arc.isValid(in: draft.coordinateSpace) else {
            throw SketchError.invalid("Keep the tangent arc endpoint and center within the sketch bounds.")
        }
        return arc
    }

    func refreshCurveStart(in draft: SketchDraft) {
        guard tool == .line || tool == .arc || (tool == .spline && usesTangentSplineJoin),
              !placingCurveSpan, let start = guideSnaps.first ?? nil, !guides.isEmpty else { return }
        if tool != .line, case .midpoint = start { return }
        guard let position = start.position(in: draft) else { resetDrawingPoints(); return }
        if guides[0] != position { guides[0] = position }
    }

    func placeLinePoint(_ inference: SketchDrawingInference, in document: SceneDocument) {
        guard tool == .line, let session = document.sketch, document.canChooseSketchTool, !document.isSolvingSketchDraft else { return }
        resolveCurveSpan(in: session.draft)
        refreshCurveStart(in: session.draft)
        let snap = inference.target?.attachment
        if guides.isEmpty {
            guides = [inference.point]; guideSnaps = [snap]
            return
        }
        guard guides.count == 1, let start = guides.first else { return }
        let points = [start, inference.point], snaps = [guideSnaps.first ?? nil, snap]
        let axis: SketchLineAxis? = if case .alignment(let value)? = inference.target { value } else { nil }
        let intent = LineSnapIntent(axis: axis, keepConstraints: keepsLineSnapConstraints,
                                    projectedPoints: session.projectedEntities)
        let id = CADID()
        guides.append(inference.point); guideSnaps.append(snap)
        pendingCurveSpan = PendingCurveSpan(id: id, continuesFromEnd: true)
        document.editSketch { try Self.draw(.line, guides: points, snaps: snaps, in: &$0, curveID: id, lineIntent: intent) }
    }

    private static func projectSplineHandle(_ point: Point2, from join: (anchor: Point2, direction: Point2)) -> Point2 {
        join.anchor + max(0, simd_dot(point - join.anchor, join.direction)) * join.direction
    }

    func constrainedSplineHandle(_ point: Point2, in draft: SketchDraft) -> Point2? {
        guard requestsSplineTangent, guides.count == 1, let join = splineJoin(in: draft) else { return nil }
        return Self.projectSplineHandle(point, from: join)
    }

    func drawingPreviewGuides(in draft: SketchDraft) -> [Point2] {
        var points = zip(guides, guideSnaps).map { point, snap in snap?.position(in: draft) ?? point }
        if requestsSplineTangent, points.count > 1, let join = splineJoin(in: draft) {
            points[1] = Self.projectSplineHandle(points[1], from: join)
        }
        return points
    }

    func placeSplinePoint(_ point: Point2, snap: SketchSnap?, in document: SceneDocument) {
        guard tool == .spline, document.canChooseSketchTool, let draft = document.sketch?.draft else { return }
        if !document.isSolvingSketchDraft { resolveCurveSpan(in: draft) }
        refreshCurveStart(in: draft)
        guard !placingCurveSpan, guides.count < Tool.spline.pointCount else { return }
        let tangent = requestsSplineTangent, join = tangent ? splineJoin(in: draft) : nil
        if tangent && join == nil {
            document.report(SketchError.invalid("The start endpoint no longer has a defined tangent.")); return
        }
        if let join, guides.count > 1,
           !Curve.line(join.anchor, Self.projectSplineHandle(guides[1], from: join)).isValid(in: draft.coordinateSpace) {
            guides = [join.anchor]; guideSnaps = Array(guideSnaps.prefix(1)); toolActivation = UUID()
            document.report(SketchError.invalid("The source tangent changed. Place the first handle forward along the tangent guide."))
            return
        }
        if guides.count == 1, let join {
            let handle = Self.projectSplineHandle(point, from: join)
            guard Curve.line(join.anchor, handle).isValid(in: draft.coordinateSpace) else {
                document.report(SketchError.invalid("Place the first handle forward along the tangent guide.")); return
            }
            guides.append(handle); guideSnaps.append(nil)
        } else {
            guides.append(point); guideSnaps.append(snap)
        }
        guard guides.count == Tool.spline.pointCount else { return }
        let id = CADID(), points = guides, snaps = guideSnaps
        pendingCurveSpan = PendingCurveSpan(id: id, continuesFromEnd: snap == nil)
        document.editSketch { try Self.draw(.spline, guides: points, snaps: snaps, in: &$0, curveID: id, tangentAtStart: tangent) }
    }

    func resolveCurveSpan(in draft: SketchDraft) {
        guard let pending = pendingCurveSpan else { return }
        pendingCurveSpan = nil
        let end = SketchRef(pending.id, .end)
        if let position = draft.point(end) {
            guides = pending.continuesFromEnd ? [position] : []
            guideSnaps = pending.continuesFromEnd ? [.point(end)] : []
            if !pending.continuesFromEnd { usesTangentArcJoin = false }
        } else {
            guides.removeLast(); guideSnaps.removeLast()
        }
        toolActivation = UUID()
    }

    func placePoint(at position: Point2, snap: SketchSnap? = nil, in document: SceneDocument) {
        guard tool == .point, document.canChooseSketchTool, let sketch = document.sketch else { return }
        if let resolved = snap.map({ $0.position(in: sketch.draft) }) ?? position,
           let existing = Self.reusablePoint(at: resolved, in: sketch.draft) {
            select(existing, additive: false)
            return
        }
        document.editSketch { try Self.draw(.point, guides: [position], snaps: [snap], in: &$0) }
    }

    private static func reusablePoint(at position: Point2, in draft: SketchDraft) -> SketchRef? {
        draft.entities.first { entity in
            if case .point(let point) = entity.curve { return simd_distance(position, point) <= SketchSolver.linearTolerance }
            return false
        }?.wholeReference
    }

    struct LineSnapIntent {
        var axis: SketchLineAxis? = nil
        var keepConstraints = true
        var projectedPoints: Set<CADID> = []

        func attachment(_ snap: SketchSnap?) -> SketchSnap? {
            guard keepConstraints else { return nil }
            if case .point(let reference)? = snap, reference.entityId.map(projectedPoints.contains) == true { return nil }
            return snap
        }
    }

    static func draw(_ tool: Tool, guides: [Point2], snaps: [SketchSnap?], in draft: inout SketchDraft,
                     curveID: CADID = CADID(), tangentAtStart: Bool = false, lineIntent: LineSnapIntent = .init()) throws {
        guard tool.pointCount > 0, guides.count == tool.pointCount, guides.count == snaps.count else { return }
        let points = try Self.resolvedPoints(guides, snaps: snaps, in: draft)
        let first = points[0]
        if tool == .point {
            guard reusablePoint(at: first, in: draft) == nil else { return }
            let id = try draft.addPoint(first, id: curveID)
            if let snap = snaps[0] { draft.constraints.append(snap.constraint(for: SketchRef(id, .point))) }
            return
        }
        let second = points[1]
        switch tool {
        case .select, .point, .trim, .extend, .translate, .deform: return
        case .slot: _ = try addSlot(points, anchor: snaps[0], in: &draft)
        case .rectangle: try draft.rectangle(first, second, attachingFirst: snaps[0], attachingOpposite: snaps[1])
        case .line:
            let endpoint = lineIntent.axis?.aligning(second, to: first) ?? second
            let curve = Curve.line(first, endpoint)
            guard curve.isValid(in: draft.coordinateSpace) else {
                throw SketchError.invalid("Place the line endpoint at least 0.001 mm from its start and inside the sketch bounds.")
            }
            add(curve, id: curveID,
                attachments: [(.start, lineIntent.attachment(snaps[0])), (.end, lineIntent.attachment(snaps[1]))], to: &draft)
            if lineIntent.keepConstraints, let axis = lineIntent.axis {
                draft.constraints.append(SketchConstraint(axis.constraint, [SketchRef(curveID, .entity)]))
            }
        case .circle:
            let curve = Curve.circle(center: first, radius: simd_distance(first, second))
            guard curve.isValid(in: draft.coordinateSpace) else { throw SketchError.invalid("Choose a valid circle center and diameter.") }
            add(curve, attachments: [(.center, snaps[0])], to: &draft)
        case .arc: add(try Curve.through(first, second, points[2]), id: curveID, attachments: [(.start, snaps[0]), (.end, snaps[2])], to: &draft)
        case .spline:
            var firstHandle = second
            var tangent: SketchConstraint?
            if tangentAtStart {
                guard case .point(let start)? = snaps[0], let join = endpointContinuation(from: start, in: draft) else {
                    throw SketchError.invalid("Choose a start endpoint with a defined tangent.")
                }
                firstHandle = Self.projectSplineHandle(second, from: join)
                tangent = SketchConstraint(.tangentAtJoin, [start, SketchRef(curveID, .start)])
            }
            let curve = Curve.spline(start: first, control1: firstHandle, control2: points[2], end: points[3])
            guard curve.isValid(in: draft.coordinateSpace) else {
                throw SketchError.invalid("Place distinct spline endpoints and keep each handle within the sketch bounds.")
            }
            guard Curve.line(first, firstHandle).isValid(in: draft.coordinateSpace),
                  Curve.line(points[2], points[3]).isValid(in: draft.coordinateSpace) else {
                throw SketchError.invalid("Keep each spline handle at least 0.001 mm from its endpoint.")
            }
            add(curve, id: curveID, attachments: [(.start, snaps[0]), (.control1, tangent == nil ? snaps[1] : nil),
                                            (.control2, snaps[2]), (.end, snaps[3])], to: &draft)
            if let tangent { draft.constraints.append(tangent) }
        }
    }

    private static func resolvedPoints(_ guides: [Point2], snaps: [SketchSnap?], in draft: SketchDraft) throws -> [Point2] {
        try zip(guides, snaps).map { point, snap in
            guard let snap else { return point }
            guard let position = snap.position(in: draft) else { throw SketchError.invalid("A drawing snap is no longer available.") }
            return position
        }
    }

    private static func add(_ curve: Curve, id: CADID = CADID(), attachments: [(SketchRef.Role, SketchSnap?)], to draft: inout SketchDraft) {
        let entity = SketchEntity(curve, id: id)
        draft.entities.append(entity)
        for (role, snap) in attachments { if let snap { draft.constraints.append(snap.constraint(for: SketchRef(entity.id, role))) } }
    }
}

extension SketchTools {
    struct PrimitiveSize {
        let width: SketchDimensionInput
        var height: SketchDimensionInput?
    }

    func placePrimitivePoint(_ inference: SketchDrawingInference, fromDrag anchor: SketchDrawingInference? = nil,
                             in document: SceneDocument) {
        guard tool.usesPrimitivePointer, document.canChooseSketchTool, !document.isSolvingSketchDraft else { return }
        if tool == .line {
            placeLinePoint(inference, in: document)
            return
        }
        var points = guides, snaps = guideSnaps
        if points.isEmpty, let anchor {
            points.append(anchor.point)
            snaps.append(anchor.target?.attachment)
        }
        points.append(inference.point)
        snaps.append(inference.target?.attachment)
        if points.count < tool.pointCount {
            if tool == .slot, points.count == 2, let draft = document.sketch?.draft,
               !Curve.line(points[0], points[1]).isValid(in: draft.coordinateSpace) {
                document.report(SketchError.invalid("Choose two distinct slot centers within the sketch bounds."))
                return
            }
            guides = points
            guideSnaps = snaps
        } else {
            let tool = tool, placed = points, attachments = snaps
            resetDrawingPoints()
            document.editSketch { try Self.draw(tool, guides: placed, snaps: attachments, in: &$0) }
        }
    }

    var canEnterPrimitiveSize: Bool {
        switch tool {
        case .rectangle, .circle: guides.count == 1
        case .slot: guides.count == 2
        default: false
        }
    }

    var hasPrimitiveSizeInput: Bool {
        [primitiveWidth, primitiveHeight].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func primitiveSize(unit: LengthUnit, parameters: [String: ParameterValue]) throws -> PrimitiveSize {
        func length(_ input: String, name: String, range: ClosedRange<Double>) throws -> SketchDimensionInput {
            let value = try SketchDimensionInput(input, kind: .length, unit: unit, parameters: parameters)
            guard range.contains(value.value) else { throw SketchError.invalid("Enter a supported positive \(name).") }
            return value
        }
        let radiusRange = Curve.supportedRadiusRange
        let diameterRange = (2 * radiusRange.lowerBound)...(2 * radiusRange.upperBound)
        let lengthRange = SketchConstraint.linearDimensionRange
        switch tool {
        case .rectangle:
            return PrimitiveSize(width: try length(primitiveWidth, name: "width", range: lengthRange),
                                 height: try length(primitiveHeight, name: "height", range: lengthRange))
        case .circle, .slot:
            let width = try length(primitiveWidth, name: tool == .circle ? "diameter" : "width", range: diameterRange)
            let distance = if tool == .slot, !primitiveHeight.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try length(primitiveHeight, name: "center distance", range: lengthRange)
            } else { nil as SketchDimensionInput? }
            return PrimitiveSize(width: width, height: distance)
        default: throw SketchError.invalid("Place a rectangle corner, circle center, or slot axis first.")
        }
    }

    func placeExactPrimitive(toward aim: Point2?, in document: SceneDocument) {
        guard canEnterPrimitiveSize, document.canChooseSketchTool, !document.isSolvingSketchDraft,
              let draft = document.sketch?.draft else { return }
        do {
            let size = try primitiveSize(unit: document.unit, parameters: document.parameterValues)
            let tool = tool, points = guides, snaps = guideSnaps
            // Reject invalid dimensions before clearing the editable fields or draft anchor.
            var validation = draft, formulas: [SketchDimensionField: ParameterFormula] = [:]
            try Self.drawExactPrimitive(tool, points: points, snaps: snaps, aim: aim, size: size, draft: &validation, formulas: &formulas)
            resetDrawingPoints()
            document.editSketchWithFormulas { draft, formulas in
                try Self.drawExactPrimitive(tool, points: points, snaps: snaps, aim: aim, size: size, draft: &draft, formulas: &formulas)
            }
        } catch { document.report(error) }
    }

    static func rectangleOpposite(from first: Point2, toward aim: Point2?, width: Double, height: Double) -> Point2 {
        let direction = (aim ?? first) - first
        return first + Point2(direction.x < 0 ? -width : width, direction.y < 0 ? -height : height)
    }

    static func slotRadius(at point: Point2, first: Point2, second: Point2) -> Double {
        let axis = second - first, length = simd_length(axis)
        guard length > 0 else { return 0 }
        let across = Point2(-axis.y, axis.x) / length
        return abs(simd_dot(point - first, across))
    }

    private static func drawExactPrimitive(_ tool: Tool, points: [Point2], snaps: [SketchSnap?], aim: Point2?,
                                           size: PrimitiveSize, draft: inout SketchDraft,
                                           formulas: inout [SketchDimensionField: ParameterFormula]) throws {
        let resolved = try resolvedPoints(points, snaps: snaps, in: draft)
        let first = resolved[0]
        switch tool {
        case .rectangle:
            guard let height = size.height else { return }
            // Keep the chosen quadrant relative to the authored first corner if a snap has since resolved.
            let direction = aim.map { first + ($0 - points[0]) }
            let opposite = rectangleOpposite(from: first, toward: direction, width: size.width.value, height: height.value)
            let edges = try draft.rectangle(first, opposite, attachingFirst: snaps[0], attachingOpposite: nil)
            if snaps[0] == nil {
                let corner = first.y < opposite.y
                    ? (first.x < opposite.x ? edges[0] : edges[1])
                    : (first.x < opposite.x ? edges[3] : edges[2])
                draft.constraints.append(.init(.fixPoint, [SketchRef(corner, .start)], .point(first)))
            }
            let width = SketchConstraint(.length, [SketchRef(edges[0], .entity)], .scalar(size.width.value))
            let vertical = SketchConstraint(.length, [SketchRef(edges[1], .entity)], .scalar(height.value))
            draft.constraints += [width, vertical]
            formulas[.scalar(width.id)] = size.width.formula
            formulas[.scalar(vertical.id)] = height.formula
        case .circle:
            let radius = try size.width.asRadius()
            let id: CADID
            if let snap = snaps[0] {
                let curve = Curve.circle(center: first, radius: radius.value)
                guard curve.isValid(in: draft.coordinateSpace) else { throw SketchError.invalid("Choose a valid circle center and diameter.") }
                id = CADID()
                add(curve, id: id, attachments: [(.center, snap)], to: &draft)
                draft.constraints.append(.init(.radius, [SketchRef(id, .entity)], .scalar(radius.value)))
            } else { id = try draft.positionedCircle(center: first, radius: radius.value) }
            if let dimension = draft.constraints.last { formulas[.scalar(dimension.id)] = radius.formula }
        case .slot:
            let radius = try size.width.asRadius()
            let dimensions = try addSlot(resolved, anchor: snaps[0], distance: size.height?.value, radius: radius.value, in: &draft)
            formulas[.scalar(dimensions.centerDistance)] = size.height?.formula
            formulas[.scalar(dimensions.radius)] = radius.formula
        default: break
        }
    }

    private static func addSlot(_ points: [Point2], anchor: SketchSnap?, distance: Double? = nil, radius: Double? = nil,
                                in draft: inout SketchDraft) throws -> SketchDraft.SlotDimensions {
        let first = points[0], second = points[1], delta = second - first
        let tracedDistance = simd_length(delta)
        guard SketchConstraint.linearDimensionRange.contains(tracedDistance) else {
            throw SketchError.invalid("Choose two distinct slot centers within the sketch bounds.")
        }
        let radius = radius ?? Self.slotRadius(at: points[2], first: first, second: second)
        let bearing = Curve.positiveAngle(atan2(delta.y, delta.x))
        let distance = distance ?? tracedDistance
        let dimensions: SketchDraft.SlotDimensions
        if bearing == 0 || bearing == .pi / 2 {
            dimensions = try draft.positionedSlot(firstCenter: first, centerDistance: distance, radius: radius,
                                                   axis: bearing == 0 ? .horizontal : .vertical)
        } else {
            dimensions = try draft.positionedSlot(firstCenter: first, centerDistance: distance, radius: radius, angle: bearing)
        }
        if let anchor, let index = draft.constraints.firstIndex(where: { $0.id == dimensions.anchor }),
           let reference = draft.constraints[index].refs.first {
            draft.constraints[index] = anchor.constraint(for: reference)
        }
        return dimensions
    }
}

struct SketchDirectDrag {
    let gesture: SketchDirectGesture
    let grabOffset: Point2
    var location: CGPoint?
    var target: Point2?
    var edit: SketchDirectTransformEdit?
    var diagnostic: String?
    var snapBypassed = false

    mutating func update(at location: CGPoint, in plane: Paper, stationary snapEntities: [SketchEntity],
                         snapToGrid: Bool, bypassSnaps: Bool) {
        guard self.location != location || snapBypassed != bypassSnaps else { return }
        self.location = location
        snapBypassed = bypassSnaps
        let raw = plane.world(location) + grabOffset
        var proposed = raw
        if !bypassSnaps {
            let handles = [(SketchRef.origin, Point2.zero)] + snapEntities.flatMap { $0.pointHandles
                .filter { !$0.reference.role.isSplineControl }
            }
            proposed = plane.inferDrawingSnap(at: plane.screen(raw), handles: handles, entities: snapEntities,
                                               lineStart: nil, gridStep: snapToGrid ? plane.gridInterval : nil).point
            let anchor = gesture.plan.anchorPosition
            let tolerance = 4 / plane.scale
            if gesture.plan.lockedX, abs(raw.x - anchor.x) <= tolerance { proposed.x = anchor.x }
            if gesture.plan.lockedY, abs(raw.y - anchor.y) <= tolerance { proposed.y = anchor.y }
        }
        target = nil; edit = nil; diagnostic = nil
        do {
            edit = try gesture.plan.edit(to: proposed)
            if edit != nil { target = proposed }
        } catch { diagnostic = error.localizedDescription }
    }
}

@MainActor
@Observable
private final class SketchHoverState {
    enum CanvasDrag { case pan(Point2), point(Paper.PointDrag), direct(SketchDirectDrag), marquee, ignored }
    struct Trim { let draft: SketchDraft, curve: CADID, plan: Result<SketchTrimPlan, Error>, span: SketchTrim? }
    struct Extend { let draft: SketchDraft, reference: SketchRef, preview: Result<SketchExtend, Error> }

    var hover: SketchRef?
    var hoveredSpline: CADID?
    var pastePointer: CGPoint?
    var patternCenterPointer: Point2?
    var trim: Trim?
    var extend: Extend?
    var guidePoint: Point2?
    var inference: SketchDrawingInference?
    var snapBypassed = false
    var isDraggingCanvas = false
    var directDrag: SketchDirectDrag?
    var primitiveAim: Point2?
    @ObservationIgnored var drawingPointer: CGPoint?
    @ObservationIgnored private var _canvasDrag: CanvasDrag?

    var canvasDrag: CanvasDrag? {
        get { _canvasDrag }
        set {
            _canvasDrag = newValue
            let dragging = newValue != nil
            if isDraggingCanvas != dragging { isDraggingCanvas = dragging }
            if case .direct(let drag)? = newValue { directDrag = drag }
            else if directDrag != nil { directDrag = nil }
        }
    }

    var hasHover: Bool {
        hover != nil || pastePointer != nil || patternCenterPointer != nil
            || trim != nil || extend != nil || guidePoint != nil || drawingPointer != nil || inference != nil
    }
    func clearHover() {
        if hover != nil { hover = nil }
        if hoveredSpline != nil { hoveredSpline = nil }
        if pastePointer != nil { pastePointer = nil }
        if patternCenterPointer != nil { patternCenterPointer = nil }
        if trim != nil { trim = nil }
        if extend != nil { extend = nil }
        if guidePoint != nil { guidePoint = nil }
        if inference != nil { inference = nil }
        drawingPointer = nil
        if snapBypassed { snapBypassed = false }
    }
    func clearTransientPointers() {
        if pastePointer != nil { pastePointer = nil }
        if hover != nil { hover = nil }
        if hoveredSpline != nil { hoveredSpline = nil }
        if guidePoint != nil { guidePoint = nil }
        if inference != nil { inference = nil }
        drawingPointer = nil
        if snapBypassed { snapBypassed = false }
    }
}

@MainActor
private final class SketchCanvasCache {
    struct MarkKey: Equatable {
        let draft: SketchDraft, projected: Set<CADID>, framing: Paper.Framing, size: CGSize, unit: LengthUnit, active: CADID?
        let overlays: [CGRect], manualPositions: [SketchAnnotationID: Point2]
        let references: SketchReferenceDimension.Visibility, selected: Set<CADID>, includesConstraints: Bool
    }
    struct HandlesKey: Equatable { let entities: [SketchEntity], tool: SketchTools.Tool, revealed: Set<CADID> }
    private struct AuthoredKey: Equatable { let entities: [SketchEntity], linked: Set<CADID> }

    private var markKey: MarkKey?, cachedMarks = SketchDimensionMark.Layout()
    private var handlesKey: HandlesKey?, cachedHandles: [(SketchRef, Point2)] = []
    private var authoredKey: AuthoredKey?, cachedAuthored: [SketchEntity] = []
    private var authoredHandlesKey: HandlesKey?, cachedAuthoredHandles: [(SketchRef, Point2)] = []

    func marks(for session: SketchSession, framing: Paper.Framing, plane: Paper,
               unit: LengthUnit, active: CADID?, avoiding overlays: [CGRect],
               manualPositions: [SketchAnnotationID: Point2], references: SketchReferenceDimension.Visibility,
               selected: Set<CADID>, includesConstraints: Bool) -> SketchDimensionMark.Layout {
        let key = MarkKey(draft: session.draft, projected: session.projectedEntities,
                          framing: framing, size: plane.size, unit: unit, active: active, overlays: overlays,
                          manualPositions: manualPositions, references: references,
                          selected: references == .selected ? selected : [], includesConstraints: includesConstraints)
        if markKey != key {
            let display = SketchDraft(entities: session.draft.entities, constraints: session.visibleConstraints,
                                      coordinateSpace: session.draft.coordinateSpace)
            let measurements = SketchReferenceDimension.measure(in: session.draft, visibility: references, selection: selected)
            cachedMarks = SketchDimensionMark.canvasLayout(for: display, in: plane, unit: unit, active: active,
                                                            avoiding: overlays, manualPositions: manualPositions,
                                                            references: measurements, includesConstraints: includesConstraints)
            markKey = key
        }
        return cachedMarks
    }

    func authoredEntities(for session: SketchSession) -> [SketchEntity] {
        let linked = session.linkedEntities
        let key = AuthoredKey(entities: session.draft.entities, linked: linked)
        if authoredKey != key {
            cachedAuthored = linked.isEmpty ? session.draft.entities : session.draft.entities.filter { !linked.contains($0.id) }
            authoredKey = key
        }
        return cachedAuthored
    }

    func handles(for draft: SketchDraft, tool: SketchTools.Tool, selection: [SketchRef],
                 activeConstraint: CADID?, hoveredSpline: CADID?, highlighted: SketchRef?) -> [(SketchRef, Point2)] {
        let revealed = Self.revealedSplines(in: draft, tool: tool, selection: selection,
                                            activeConstraint: activeConstraint, hoveredSpline: hoveredSpline, highlighted: highlighted)
        let key = HandlesKey(entities: draft.entities, tool: tool, revealed: revealed)
        if handlesKey != key {
            cachedHandles = Self.computeHandles(in: draft.entities, tool: tool, revealed: revealed)
            handlesKey = key
        }
        return cachedHandles
    }

    func authoredHandles(for session: SketchSession, tool: SketchTools.Tool, selection: [SketchRef],
                         activeConstraint: CADID?, hoveredSpline: CADID?, highlighted: SketchRef?) -> (entities: [SketchEntity], handles: [(SketchRef, Point2)]) {
        let editable = authoredEntities(for: session)
        let revealed = Self.revealedSplines(in: session.draft, tool: tool, selection: selection,
                                            activeConstraint: activeConstraint, hoveredSpline: hoveredSpline, highlighted: highlighted)
        let key = HandlesKey(entities: editable, tool: tool, revealed: revealed)
        if authoredHandlesKey != key {
            cachedAuthoredHandles = Self.computeHandles(in: editable, tool: tool, revealed: revealed)
            authoredHandlesKey = key
        }
        return (editable, cachedAuthoredHandles)
    }

    static func handles(in entities: [SketchEntity], draft: SketchDraft, tool: SketchTools.Tool,
                        selection: [SketchRef], activeConstraint: CADID?, hoveredSpline: CADID?,
                        highlighted: SketchRef?) -> [(SketchRef, Point2)] {
        let revealed = revealedSplines(in: draft, tool: tool, selection: selection,
                                       activeConstraint: activeConstraint, hoveredSpline: hoveredSpline, highlighted: highlighted)
        return computeHandles(in: entities, tool: tool, revealed: revealed)
    }

    private static func revealedSplines(in draft: SketchDraft, tool: SketchTools.Tool, selection: [SketchRef],
                                        activeConstraint: CADID?, hoveredSpline: CADID?, highlighted: SketchRef?) -> Set<CADID> {
        guard tool == .select, draft.entities.contains(where: { $0.curve.kind == .spline }) else { return [] }
        let related = draft.constraints.first { $0.id == activeConstraint }?.refs ?? []
        var ids = Set((selection + related + [highlighted].compactMap { $0 }).compactMap(\.entityId))
        if let hoveredSpline { ids.insert(hoveredSpline) }
        return ids
    }

    private static func computeHandles(in entities: [SketchEntity], tool: SketchTools.Tool, revealed: Set<CADID>) -> [(SketchRef, Point2)] {
        [(.origin, .zero)] + entities.flatMap { entity in
            entity.pointHandles.filter { !$0.reference.role.isSplineControl || (tool == .select && revealed.contains(entity.id)) }
        }
    }
}

extension SketchSession {
    var extensionSources: Set<CADID> {
        let locked = projectedEntities.union(linkedEntities)
        return Set(draft.entities.lazy.filter { entity in
            !locked.contains(entity.id) && (entity.curve.kind == .line || entity.curve.kind == .arc)
        }.map(\.id))
    }
}

@MainActor
private final class SketchMenuCommand: NSObject {
    let run: () -> Void

    init(_ run: @escaping () -> Void) { self.run = run }

    @objc func invoke(_: NSMenuItem) { run() }
}

struct SketchCanvas: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let session: SketchSession
    let active: Bool
    @State private var interaction = SketchHoverState()
    @State private var releasedDirectPreview: SketchDirectTransformEdit?
    @GestureState private var trackingDrag = false
    @State private var framing = Paper.Framing.initial
    @State private var heldPanStart: Paper.Framing?
    @State private var panInvalidation = UUID()
    @State private var cache = SketchCanvasCache()
    @State private var toolPillFrame = CGRect.null
    @State private var navigationFrame = CGRect.null
    @State private var selectionActionsFrame = CGRect.null
    @State private var referenceActionsFrame = CGRect.null
    @State private var sketchHeaderFrame = CGRect.null
    @State private var annotationPlacement = SketchLabelPlacement()
    @State private var annotationPointerFocus: SketchAnnotationID?
    @State private var newDrivingConstraint: CADID?
    @FocusState private var focusedAnnotation: SketchAnnotationID?
    @CurrentWorkspaceStyle private var style

    var body: some View {
        GeometryReader { proxy in
            let plane = framing.paper(in: proxy.size)
            let showsMarks = tools.tool == .select && !document.hasSketchPreviewCommand
            let referenceVisibility = visibleReferenceDimensions
            let labelLayout = showsMarks || referenceVisibility != .hidden
                ? cache.marks(for: session, framing: framing, plane: plane, unit: document.unit, active: activeConstraint,
                              avoiding: annotationOverlays, manualPositions: annotationPlacement.displayedPositions,
                              references: referenceVisibility, selected: selectedReferenceEntities, includesConstraints: showsMarks)
                : .init()
            let marks = labelLayout.marks
            let currentHandles = cache.handles(for: session.draft, tool: tools.tool, selection: tools.selection,
                                               activeConstraint: activeConstraint, hoveredSpline: interaction.hoveredSpline,
                                               highlighted: tools.highlightedReference)
            let rejection = document.rejectedSketchEdit
            let refinement = refinementPreview
            let refinementChanges = changedCurves(in: refinement)
            ZStack(alignment: .topLeading) {
                drawing(plane, handles: currentHandles, marks: marks, pendingTrim: tools.pendingTrim,
                        pendingExtend: tools.pendingExtend, rejection: rejection, refinement: refinement,
                        refinementChanges: refinementChanges)
                SketchHoverOverlay(interaction: interaction, document: document, tools: tools, session: session,
                                   plane: plane, handles: currentHandles, style: style)
                annotations(marks, rejection: rejection)
            }
            .background {
                if active {
                    SketchNavigationInput(pan: { updateViewport(framing.paper(in: plane.size).panned(by: $0)) },
                                          magnify: { updateViewport(framing.paper(in: plane.size).magnified(by: $0, around: $1)) },
                                          deleteSelection: {
                                              guard document.canDeleteSketchSelection else { return false }
                                              document.deleteSelectedSketchCurves(); return true
                                          }, sketchContextMenu: makeSelectionMenu, optionChanged: { bypass in
                                              if let location = interaction.directDrag?.location {
                                                  updateDirectDrag(at: location, plane: plane, bypassSnaps: bypass)
                                                  return
                                              }
                                              guard let location = interaction.drawingPointer else { return }
                                              updateDrawingInference(at: location, plane: plane, bypassing: bypass)
                                          }, interactionInterrupted: {
                                              cancelDirectCanvasDrag()
                                              cancelMarqueeDrag()
                                              tools.cancelPrimitivePress()
                                              interaction.clearHover()
                                              annotationPlacement.cancel()
                                              annotationPointerFocus = nil
                                          }, annotationPointer: { event, point in
                                              handleAnnotationPointer(event, at: point, in: plane, marks: marks)
                                          }, primitivePointer: { event, point, modifiers in
                                              handlePrimitivePointer(event, at: point, in: plane, bypassingSnaps: modifiers.contains(.option))
                                          }, beginHeldPan: {
                                              guard active, document.showsSketchCanvas, !document.commandSearch,
                                                    !document.fileFinalizing, !document.saving, !document.isExporting else { return false }
                                              heldPanStart = framing
                                              return true
                                          }, updateHeldPan: { translation in
                                              if let start = heldPanStart {
                                                  updateViewport(start.paper(in: plane.size).panned(by: translation))
                                              }
                                          }, endHeldPan: { cancelled in
                                              endHeldPan(cancelled: cancelled)
                                          }, panInvalidation: panInvalidation, moveAnnotation: { direction, largeStep in
                                              moveFocusedAnnotation(direction, largeStep: largeStep, in: plane, marks: marks)
                                          }, clearAnnotationPointerFocus: { annotationPointerFocus = nil },
                                          cancelAnnotationPlacement: { annotationPlacement.cancel() }).accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        if session.startsNamedPart,
                           let component = document.componentRows.first(where: { $0.id == document.componentOwner(ofFeature: session.id) }) {
                            Text(component.name).fontWeight(.medium)
                        }
                        Text("\(session.name) · \(supportLabel)").foregroundStyle(style.secondary)
                        if labelLayout.hasCrowding {
                            Label("Crowded labels", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(style.count)
                        }
                        if labelLayout.hiddenCount > 0 {
                            Text("\(labelLayout.hiddenCount) labels hidden").foregroundStyle(style.secondary)
                        }
                    }.lineLimit(1).allowsHitTesting(false)
                    if !refinementChanges.isEmpty {
                        Text("Proposed shape · original dashed").foregroundStyle(style.linear).allowsHitTesting(false)
                    } else if let pendingTrim = tools.pendingTrim {
                        let labels = pendingTrim.releasedConstraints.map(\.kind.title).joined(separator: ", ")
                        let message = ["This trim removes \(labels).", retainedTrimMessage(pendingTrim)].compactMap { $0 }.joined(separator: " ")
                        constraintReleaseReview(message, cancelTitle: "Keep Span",
                                                confirmTitle: "Trim and Remove Constraints", tint: style.invalid,
                                                confirmDisabled: document.isSolvingSketchDraft || !document.canChooseSketchTool,
                                                cancel: { tools.pendingTrim = nil; interaction.trim = nil },
                                                confirm: {
                            interaction.trim = nil
                            document.confirmSketchTrim(pendingTrim)
                        })
                    } else if let pendingExtend = tools.pendingExtend {
                        let removes = !pendingExtend.releasedConstraints.isEmpty
                        let labels = pendingExtend.releasedConstraints.map(\.kind.title).joined(separator: ", ")
                        let endpointNote = pendingExtend.boundaryCurve == nil ? "Extend to the previewed intersection."
                            : "A Point on Curve constraint can keep the endpoint on the highlighted boundary."
                        constraintReleaseReview(removes ? "Extending this endpoint removes \(labels)." : endpointNote,
                                                cancelTitle: "Cancel",
                                                confirmTitle: removes ? "Extend and Remove Constraints" : "Extend Endpoint",
                                                tint: removes ? style.invalid : style.linear,
                                                confirmDisabled: document.isSolvingSketchDraft || !document.canChooseSketchTool,
                                                cancel: { tools.pendingExtend = nil; interaction.extend = nil; interaction.hover = nil },
                                                confirm: {
                            interaction.extend = nil; interaction.hover = nil
                            document.confirmSketchExtension(pendingExtend)
                        })
                    } else if let marquee = tools.marquee {
                        let mode = marquee.mode == .window ? "Window" : "Crossing", count = marquee.hits.count
                        Text("\(mode) · \(marquee.toggling ? "Toggle " : "")\(count) \(count == 1 ? "curve" : "curves")")
                            .foregroundStyle(marqueeColor(marquee))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(style.paper, in: RoundedRectangle(cornerRadius: 4)).allowsHitTesting(false)
                    } else if tools.tool == .extend, let endpoint = selectedExtendEndpoint {
                        Button("Preview Selected Endpoint") { stageExtension(at: endpoint) }.disabled(document.isSolvingSketchDraft)
                    } else if tools.tool == .spline {
                        splineControls
                    } else if tools.tool == .arc {
                        arcControls
                    } else if tools.tool.usesPrimitivePointer {
                        primitiveControls
                    } else if tools.tool.directTransform != nil {
                        SketchDirectTransformStatusView(interaction: interaction, document: document, tools: tools, style: style)
                    } else if tools.tool != .select {
                        SketchToolPromptView(interaction: interaction, tools: tools, session: session, style: style)
                    } else if allowsSelectionActions, let target = document.canvasSketchTarget {
                        selectionActions(target)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("Sketch canvas")) } action: { selectionActionsFrame = $0 }
                            .onDisappear { selectionActionsFrame = .null }
                            .frame(maxWidth: max(44, proxy.size.width - (proxy.size.width < 800 ? 162 : 24)), alignment: .leading)
                    }
                    if (tools.tool.pointCount > 0 || tools.tool.directTransform != nil), !document.hasSketchPreviewCommand {
                        drawingSnapControls
                    }
                    if showsMarks, let reference = selectedReferenceDimension {
                        referenceInspector(reference)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("Sketch canvas")) } action: { referenceActionsFrame = $0 }
                            .onDisappear { referenceActionsFrame = .null }
                    }
                }
                .font(.caption.weight(.medium))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("Sketch canvas")) } action: { sketchHeaderFrame = $0 }
                .padding(12)
            }
            .overlay(alignment: .bottom) {
                ViewThatFits(in: .horizontal) {
                    toolPill(showsLabels: true).fixedSize(horizontal: true, vertical: false)
                    toolPill(showsLabels: true, wraps: true).fixedSize(horizontal: true, vertical: false)
                    toolPill(showsLabels: false).fixedSize(horizontal: true, vertical: false)
                    toolPill(showsLabels: false, wraps: true)
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("Sketch canvas")) } action: { toolPillFrame = $0 }
                .padding(.horizontal, 10).padding(.bottom, 11)
            }
            .overlay(alignment: proxy.size.width < 800 ? .topTrailing : .bottomTrailing) {
                HStack(spacing: 8) {
                    let midpoint = CGPoint(x: plane.size.width / 2, y: plane.size.height / 2)
                    Button { updateViewport(plane.magnified(by: 1 / 1.25, around: midpoint)) } label: { Image(systemName: "minus.magnifyingglass") }
                        .accessibilityLabel("Zoom sketch out")
                    Button { updateViewport(plane.magnified(by: 1.25, around: midpoint)) } label: { Image(systemName: "plus.magnifyingglass") }
                        .accessibilityLabel("Zoom sketch in")
                    Button("Fit", action: fitAll).accessibilityLabel("Fit sketch").help("Fit all displayed sketch geometry")
                    if showsMarks { referenceDimensionMenu }
                    if showsMarks && !annotationPlacement.positions.isEmpty { annotationResetMenu }
                }
                .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("Sketch canvas")) } action: { navigationFrame = $0 }
                .padding(.bottom, proxy.size.width >= 800 ? (toolPillFrame.isNull ? 42 : toolPillFrame.height + 11) : 0)
                .padding(10)
            }
            .coordinateSpace(name: "Sketch canvas")
            .onChange(of: tools.snapsToGrid) {
                guard let location = interaction.drawingPointer else { return }
                updateDrawingInference(at: location, plane: plane, bypassing: interaction.snapBypassed)
            }
            .onChange(of: session.draft) {
                guard let location = interaction.drawingPointer else { return }
                updateDrawingInference(at: location, plane: plane, bypassing: interaction.snapBypassed)
            }
            .onChange(of: document.sketchFitRequest) { _, request in
                invalidateHeldPan()
                switch request {
                case .all: fitAll()
                case .selection(let bounds, _):
                    setFraming(bounds.minimum == bounds.maximum ? .manual(center: bounds.minimum, zoom: plane.zoom) : .fitted(bounds))
                case .reveal(let bounds, _):
                    if let reveal = plane.framingToReveal(bounds) { setFraming(reveal) }
                }
            }
            .onChange(of: proxy.size) { _, _ in
                invalidateHeldPan(); cancelDirectCanvasDrag(); tools.cancelPrimitivePress(); annotationPlacement.cancel()
            }
            .onChange(of: movedCurveBounds) { _, bounds in
                if let bounds, let reveal = plane.framingToReveal(bounds) { setFraming(reveal) }
            }
            .onChange(of: arrangementBounds) { _, bounds in
                guard let bounds else { return }
                let proposed = plane.screenRect(bounds)
                if !CGRect(origin: .zero, size: proxy.size).insetBy(dx: 12, dy: 12).contains(proposed) { setFraming(.fitted(bounds)) }
            }
        }
        .onAppear(perform: fitAll)
        .onChange(of: tools.toolActivation) { _, _ in
            interaction.clearHover(); cancelCanvasDrag(); releasedDirectPreview = nil; annotationPlacement.cancel()
            interaction.primitiveAim = nil
            annotationPointerFocus = nil; focusedAnnotation = nil
        }
        .onChange(of: tools.cancellation) { _, _ in
            interaction.clearHover(); cancelCanvasDrag(); releasedDirectPreview = nil; annotationPlacement.cancel()
        }
        .onChange(of: tools.placingCurveSpan && !document.isSolvingSketchDraft, initial: true) { _, ready in
            if ready, let draft = document.sketch?.draft { tools.resolveCurveSpan(in: draft) }
        }
        .onChange(of: session.draft) { _, draft in
            invalidateHeldPan()
            interaction.trim = nil; interaction.extend = nil; cancelMarqueeDrag(); cancelDirectCanvasDrag()
            tools.cancelPrimitivePress()
            releasedDirectPreview = nil
            annotationPlacement.retain(annotationIDs(in: draft))
            if let id = newDrivingConstraint, draft.constraints.contains(where: { $0.id == id }) {
                newDrivingConstraint = nil
                tools.focus(id)
            }
            tools.refreshCurveStart(in: draft)
        }
        .onChange(of: tools.referenceDimensions) { _, _ in cancelReferencePlacement() }
        .onChange(of: tools.positionsReferenceLabels) { _, _ in cancelReferencePlacement() }
        .onChange(of: selectedReferenceEntities) { _, _ in
            if tools.referenceDimensions == .selected { cancelReferencePlacement() }
        }
        .onChange(of: document.hasSketchPreviewCommand) { _, previewing in
            if previewing {
                invalidateHeldPan(); cancelMarqueeDrag(); cancelDirectCanvasDrag(); tools.cancelPrimitivePress()
                interaction.clearHover(); annotationPlacement.cancel()
            }
        }
        .onChange(of: document.part.package.manifest.revision) { _, _ in invalidateHeldPan(); annotationPlacement.cancel() }
        .onChange(of: document.saving || document.isExporting || document.fileFinalizing || document.commandSearch) { _, busy in
            if busy { invalidateHeldPan(); tools.cancelPrimitivePress(); annotationPlacement.cancel() }
        }
        .onChange(of: document.sketchPaste != nil || document.sketchMove != nil) { _, _ in interaction.clearTransientPointers() }
        .onChange(of: document.sketchPattern?.pickingCenter) { _, _ in interaction.patternCenterPointer = nil; interaction.hover = nil }
        .onChange(of: document.sketchMove?.pickingPivot) { _, _ in interaction.patternCenterPointer = nil; interaction.hover = nil }
        .onChange(of: document.isWorking) { _, working in if !working { releasedDirectPreview = nil } }
        .onChange(of: trackingDrag) { _, dragging in if !dragging { interaction.canvasDrag = nil; tools.cancelMarquee() } }
        .onChange(of: active) { _, active in
            guard !active else { return }
            invalidateHeldPan(); tools.cancelPrimitivePress()
            interaction.clearHover(); cancelCanvasDrag()
            annotationPlacement.cancel(); annotationPointerFocus = nil; focusedAnnotation = nil
            tools.pendingTrim = nil; tools.pendingExtend = nil
            tools.highlightedConstraint = nil; tools.highlightedReference = nil
        }
        .onDisappear { invalidateHeldPan(); tools.cancelPrimitivePress() }
    }

    private var activeConstraint: CADID? { tools.highlightedConstraint ?? tools.focusedConstraint }

    private var annotationOverlays: [CGRect] { [toolPillFrame, navigationFrame, selectionActionsFrame, referenceActionsFrame] }
    private var annotationFocus: SketchAnnotationID? { focusedAnnotation ?? annotationPointerFocus }
    private var selectedReferenceEntities: Set<CADID> { Set(tools.selection.compactMap(\.entityId)) }

    private var visibleReferenceDimensions: SketchReferenceDimension.Visibility {
        guard session.status?.accepted == true, !document.isSolvingSketchDraft,
              !document.isWorking, !document.hasSketchPreviewCommand else { return .hidden }
        return tools.referenceDimensions
    }

    private var selectedReferenceDimension: SketchReferenceDimension? {
        let selected = selectedReferenceEntities
        guard visibleReferenceDimensions != .hidden, selected.count == 1 else { return nil }
        return SketchReferenceDimension.measure(in: session.draft, visibility: .selected, selection: selected).first
    }

    private var referenceDimensionMenu: some View {
        Menu("References") {
            Picker("Reference Dimensions", selection: $tools.referenceDimensions) {
                ForEach(SketchReferenceDimension.Visibility.allCases, id: \.self) { visibility in
                    Text(visibility.title).tag(visibility)
                }
            }
            Toggle("Position Reference Labels", isOn: $tools.positionsReferenceLabels)
                .disabled(tools.referenceDimensions == .hidden)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Show measured sketch lengths and radii")
    }

    private func referenceInspector(_ reference: SketchReferenceDimension) -> some View {
        HStack(spacing: 8) {
            Text("\(reference.label(in: document.unit)) · Reference")
                .foregroundStyle(style.secondary)
            if reference.drivingChoice(in: session) != nil {
                Button("Make Driving") { newDrivingConstraint = reference.makeDriving(in: document) }
                    .controlSize(.small)
                    .disabled(!canPlaceAnnotations)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(style.paper.opacity(0.96), in: RoundedRectangle(cornerRadius: 5))
    }

    private var canPlaceAnnotations: Bool {
        active && tools.tool == .select && document.canChooseSketchTool && !document.isSolvingSketchDraft
            && !document.saving && !document.isExporting && !document.commandSearch
    }

    private var annotationResetMenu: some View {
        Menu("Labels") {
            ForEach(SketchLabelPlacement.Family.allCases, id: \.self) { family in
                if family != .references || annotationPlacement.positions.keys.contains(where: {
                    if case .reference = $0 { true } else { false }
                }) {
                    let ids = positionedAnnotationIDs(in: family)
                    Button(family.resetTitle) { annotationPlacement.reset(ids) }.disabled(ids.isEmpty)
                }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Restore automatic sketch label placement")
    }

    private func positionedAnnotationIDs(in family: SketchLabelPlacement.Family) -> Set<SketchAnnotationID> {
        let constraintIDs = Set(session.visibleConstraints.filter {
            SketchDimensionMark.family(for: $0.kind) == family
        }.map { SketchAnnotationID.constraint($0.id) })
        return Set(annotationPlacement.positions.keys.filter { id in
            if case .reference = id { return family == .references }
            return constraintIDs.contains(id)
        })
    }

    private func annotationIDs(in draft: SketchDraft) -> Set<SketchAnnotationID> {
        var ids = Set(draft.constraints.map { SketchAnnotationID.constraint($0.id) })
        for entity in draft.entities {
            switch entity.curve {
            case .line: ids.insert(.reference(entity.id, .length))
            case .circle, .arc: ids.insert(.reference(entity.id, .radius))
            default: break
            }
        }
        return ids
    }

    private func cancelReferencePlacement() {
        if case .reference? = annotationFocus {
            annotationPlacement.cancel(); annotationPointerFocus = nil; focusedAnnotation = nil
        }
    }

    private func annotationPriority(_ mark: SketchDimensionMark) -> Double {
        if annotationFocus == mark.annotationID { return 3 }
        if annotationPlacement.isPositioned(mark.annotationID) { return 2 }
        return 1
    }

    private func annotations(_ marks: [SketchDimensionMark], rejection: RejectedSketchEdit?) -> some View {
        ForEach(marks, id: \.annotationID) { mark in
            annotationLabel(mark, rejected: mark.reference == nil && rejection?.constraints.contains(mark.id) == true)
                .position(mark.labelPosition)
                .zIndex(annotationPriority(mark))
        }
    }

    @ViewBuilder
    private func annotationLabel(_ mark: SketchDimensionMark, rejected: Bool) -> some View {
        if mark.reference != nil, !positionsReferenceLabels {
            annotationText(mark, rejected: rejected)
                .accessibilityLabel("\(mark.label), reference measurement")
                .allowsHitTesting(false)
        } else {
            Button { inspectAnnotation(mark) } label: { annotationText(mark, rejected: rejected) }
                .buttonStyle(.plain)
                .focusable(interactions: .activate)
                .focused($focusedAnnotation, equals: mark.annotationID)
                .help("Click to inspect. Drag to reposition. Arrow keys move the focused label, Shift takes larger steps, and Home resets it.")
                .accessibilityLabel(mark.fixedPoint ? "Edit fixed point coordinates"
                                     : mark.reference != nil ? "\(mark.label), reference measurement"
                                     : mark.kind.hasScalar ? mark.label : mark.kind.title)
                .onHover { hovering in
                    guard mark.reference == nil else { return }
                    if hovering { tools.highlightedConstraint = mark.id }
                    else if tools.highlightedConstraint == mark.id { tools.highlightedConstraint = nil }
                }
        }
    }

    private func annotationText(_ mark: SketchDimensionMark, rejected: Bool) -> some View {
        let emphasized = mark.annotationID == annotationFocus || mark.annotationID == activeConstraint.map(SketchAnnotationID.constraint)
        return Group {
            if mark.fixedPoint { Image(systemName: "lock") }
            else { Text(mark.label).lineLimit(1).padding(.horizontal, 5).padding(.vertical, 3) }
        }
        .font(.system(.caption, design: .monospaced).weight(emphasized ? .semibold : .regular))
        .foregroundStyle(rejected ? style.invalid : annotationColor(mark, active: emphasized))
        .frame(width: mark.labelSize.width, height: mark.labelSize.height)
        .background(emphasized ? style.window : style.paper.opacity(0.96), in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(mark.crowded ? style.count.opacity(0.6) : .clear))
        .contentShape(Rectangle())
    }

    private func annotationColor(_ mark: SketchDimensionMark, active: Bool) -> Color {
        if mark.reference != nil { return active ? style.count : style.secondary }
        return mark.angular ? style.count : style.linear
    }

    private func inspectAnnotation(_ mark: SketchDimensionMark) {
        if let reference = mark.reference {
            let target = SketchRef(reference.entity, .entity)
            if tools.selection != [target] { tools.replaceSelection([target]) }
        } else {
            tools.focus(mark.id)
        }
    }

    private var positionsReferenceLabels: Bool { tools.tool == .select && tools.positionsReferenceLabels }

    private func moveFocusedAnnotation(_ direction: SketchLabelPlacement.KeyMove, largeStep: Bool,
                                       in plane: Paper, marks: [SketchDimensionMark]) -> Bool {
        guard canPlaceAnnotations, let mark = marks.first(where: { $0.annotationID == annotationFocus }),
              mark.reference == nil || positionsReferenceLabels else { return false }
        annotationPlacement.move(mark, by: direction, largeStep: largeStep, in: plane, avoiding: annotationOverlays)
        return true
    }

    private func handleAnnotationPointer(_ event: NSEvent.EventType, at point: CGPoint, in plane: Paper,
                                         marks: [SketchDimensionMark]) -> Bool {
        guard canPlaceAnnotations else { annotationPlacement.cancel(); return false }
        switch event {
        case .leftMouseDown:
            let hit = marks.reversed().filter { ($0.reference == nil || positionsReferenceLabels) && $0.labelFrame.contains(point) }
                .max { annotationPriority($0) < annotationPriority($1) }
            guard let hit else { focusedAnnotation = nil; return false }
            annotationPointerFocus = hit.annotationID
            focusedAnnotation = hit.annotationID
            annotationPlacement.begin(hit, at: point)
            return true
        case .leftMouseDragged:
            guard annotationPlacement.isDragging else { return false }
            annotationPlacement.update(to: point, in: plane, avoiding: annotationOverlays)
            return true
        case .leftMouseUp:
            guard annotationPlacement.isDragging else { return false }
            if let clicked = annotationPlacement.finish(at: point, in: plane, avoiding: annotationOverlays) { inspectAnnotation(clicked) }
            return true
        default: return false
        }
    }

    private var drawingSnapControls: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                if tools.tool == .line { Toggle("Keep snap constraints", isOn: $tools.keepsLineSnapConstraints) }
                Toggle("Snap to grid", isOn: $tools.snapsToGrid)
            }.toggleStyle(.checkbox).controlSize(.small)
            SketchSnapStatusView(interaction: interaction, tools: tools, session: session, style: style)
        }
    }
    private var refinementPreview: SketchGeometryPreview? {
        guard document.sketchRelation != nil || document.sketchRectangleResize != nil else { return nil }
        return document.sketchGeometryPreview
    }

    private func changedCurves(in preview: SketchGeometryPreview?) -> Set<CADID> {
        guard let preview else { return [] }
        let prior = Dictionary(uniqueKeysWithValues: session.draft.entities.map { ($0.id, $0.curve) })
        return Set(preview.session.draft.entities.compactMap { entity in
            prior[entity.id] == entity.curve ? nil : entity.id
        })
    }
    private func marqueeColor(_ marquee: SketchTools.Marquee) -> Color { marquee.mode == .window ? style.linear : style.valid }

    private var allowsSelectionActions: Bool {
        active && !trackingDrag && !interaction.isDraggingCanvas && !ViewportNavigation.spaceHeld
    }

    private func selectionActions(_ target: SceneDocument.CanvasSketchTarget) -> some View {
        ViewThatFits(in: .horizontal) {
            selectionActionRow(target, showsLabels: true).fixedSize(horizontal: true, vertical: false)
            selectionActionRow(target, showsLabels: false).fixedSize(horizontal: true, vertical: false)
            Menu {
                ForEach(Array(target.actions.enumerated()), id: \.offset) { _, action in
                    Button(role: action == .delete ? .destructive : nil) { runSelectionAction(action, on: target) } label: {
                        Label(action.title, systemImage: action.icon)
                    }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .accessibilityLabel("Selected Sketch Actions")
            .padding(5)
        }
        .controlSize(.small)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
    }

    private func selectionActionRow(_ target: SceneDocument.CanvasSketchTarget, showsLabels: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(target.actions.enumerated()), id: \.offset) { _, action in
                Button(role: action == .delete ? .destructive : nil) { runSelectionAction(action, on: target) } label: {
                    if showsLabels { Label(action.title, systemImage: action.icon) }
                    else { Image(systemName: action.icon) }
                }
                .help(action.title).accessibilityLabel(action.title)
            }
        }.padding(5)
    }

    private func makeSelectionMenu() -> NSMenu? {
        guard allowsSelectionActions, let target = document.canvasSketchTarget else { return nil }
        let menu = NSMenu(title: "Selected Sketch Actions")
        for action in target.actions {
            if action == .delete && menu.numberOfItems > 0 { menu.addItem(.separator()) }
            let command = SketchMenuCommand { runSelectionAction(action, on: target) }
            let item = NSMenuItem(title: action.title, action: #selector(SketchMenuCommand.invoke(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: action.icon, accessibilityDescription: nil)
            item.target = command; item.representedObject = command
            menu.addItem(item)
        }
        return menu
    }

    private func runSelectionAction(_ action: SceneDocument.CanvasSketchAction, on target: SceneDocument.CanvasSketchTarget) {
        if allowsSelectionActions { document.runCanvasSketchAction(action, on: target) }
    }

    private var splineControls: some View {
        let canJoin = tools.splineJoin(in: session.draft) != nil
        let tangentHandle = canJoin && tools.usesTangentSplineJoin && tools.guides.count == 1
        let prompt = tools.placingCurveSpan ? "Solving spline span…" : tangentHandle ? "Place the first handle along the tangent guide"
            : SketchTools.Tool.spline.prompts[min(tools.guides.count, 3)]
        return VStack(alignment: .leading, spacing: 6) {
            Text(prompt).foregroundStyle(style.ink)
            if !tools.guides.isEmpty {
                HStack(spacing: 8) {
                    if canJoin || tools.requestsSplineTangent {
                        Toggle("Tangent Join", isOn: $tools.usesTangentSplineJoin).toggleStyle(.checkbox)
                            .disabled(tools.guides.count != 1)
                            .help("Match the tangent of the curve at the shared start point")
                    }
                    Button("New Start", action: tools.resetDrawingPoints).disabled(tools.placingCurveSpan)
                        .help("Start a separate spline")
                }
            }
        }.controlSize(.small)
    }

    private var arcControls: some View {
        let step = tools.guides.count
        let canJoin = tools.arcJoin(in: session.draft) != nil
        let prompt = tools.placingCurveSpan ? "Solving arc…" : canJoin && tools.usesTangentArcJoin ? "Place the tangent arc endpoint"
            : SketchTools.Tool.arc.prompts[min(step, 2)]
        return VStack(alignment: .leading, spacing: 6) {
            Text(prompt).foregroundStyle(style.ink).allowsHitTesting(false)
            if step == 0 {
                if let reference = selectedArcEndpoint {
                    Button("Start Tangent Arc at Selection") { tools.startTangentArc(at: reference, in: document) }
                }
            } else {
                HStack(spacing: 8) {
                    if canJoin && step == 1 {
                        Toggle("Tangent Join", isOn: $tools.usesTangentArcJoin).toggleStyle(.checkbox)
                            .help("Set the arc from the start tangent and the new endpoint")
                    }
                    Button("New Start", action: tools.resetDrawingPoints).help("Choose a different arc start point")
                }.disabled(tools.placingCurveSpan)
            }
        }.controlSize(.small)
    }

    private var primitiveControls: some View {
        let tool = tools.tool
        let step = tools.guides.count
        let draggingFromStart = step == 0 && tools.primitivePress?.didDrag == true
        let prompt = if tool == .line, tools.placingCurveSpan { "Solving line segment…" }
            else if tool == .line, step == 1 { "Click to continue the line. Esc starts a new line." }
            else { tool.prompts[min(draggingFromStart ? 1 : step, tool.prompts.count - 1)] }
        return VStack(alignment: .leading, spacing: 6) {
            Text(prompt).foregroundStyle(style.ink).allowsHitTesting(false)
            if tools.primitivePress == nil, step > 0 {
                HStack(alignment: .bottom, spacing: 8) {
                    if tools.canEnterPrimitiveSize {
                        let widthLabel = tool == .circle ? "Diameter" : tool == .slot ? "Slot width" : "Width"
                        primitiveSizeField(widthLabel, text: $tools.primitiveWidth)
                        if tool == .rectangle {
                            primitiveSizeField("Height", text: $tools.primitiveHeight)
                        } else if tool == .slot {
                            primitiveSizeField("Center distance", text: $tools.primitiveHeight)
                        }
                        Button("Place") { tools.placeExactPrimitive(toward: interaction.primitiveAim, in: document) }
                            .disabled(document.isSolvingSketchDraft || tools.primitiveWidth.isEmpty ||
                                      (tool == .rectangle && tools.primitiveHeight.isEmpty))
                    }
                    Button(tool == .line ? "New Line" : "New Start", action: tools.resetDrawingPoints)
                        .disabled(tools.placingCurveSpan)
                }
                .padding(6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            }
        }.controlSize(.small)
    }

    private func primitiveSizeField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption2).foregroundStyle(style.secondary).accessibilityHidden(true)
            TextField("", text: text)
                .accessibilityLabel(label)
                .help("Enter a length using document units, explicit units, or a named parameter.")
                .onSubmit { tools.placeExactPrimitive(toward: interaction.primitiveAim, in: document) }
        }.frame(width: label == "Center distance" ? 91 : 76)
    }

    private var selectedArcEndpoint: SketchRef? {
        guard tools.selection.count == 1, let ref = tools.selection.first,
              authoredSketchEntities.contains(where: { $0.id == ref.entityId && $0.curve.tangentAwayFromEndpoint(ref.role) != nil })
        else { return nil }
        return ref
    }

    private func constraintReleaseReview(_ message: String, cancelTitle: String, confirmTitle: String, tint: Color,
                                         confirmDisabled: Bool = false, cancel: @escaping () -> Void,
                                         confirm: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(message)
            HStack(spacing: 8) {
                Button(cancelTitle, action: cancel)
                Button(confirmTitle, action: confirm).buttonStyle(.borderedProminent).tint(tint).disabled(confirmDisabled)
            }
        }.padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
    }

    private func toolPill(showsLabels: Bool, wraps: Bool = false) -> some View {
        let drawingOnly = session.draft.entities.isEmpty && !tools.tool.needsGeometry
        let layout = wraps ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 3))
        return layout {
            HStack(spacing: 3) {
                let choices = SketchTools.Tool.allCases.filter { !drawingOnly || !$0.needsGeometry }
                ForEach(choices, id: \.self) { tool in
                    let selected = tools.tool == tool
                    Button { tools.choose(tool) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tool.icon)
                            if showsLabels || tool.directTransform != nil { Text(tool.rawValue) }
                        }
                            .font(.caption.weight(.medium)).frame(minWidth: 30, minHeight: 26).padding(.horizontal, showsLabels ? 6 : 0)
                            .foregroundStyle(selected ? style.linear : style.ink)
                            .background(selected ? style.linear.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain).disabled(!document.canChooseSketchTool)
                    .help(tool == .select
                          ? "Drag a point to move it. Drag empty space left to right to select enclosed geometry, or right to left to include touched curves. Hold Command to toggle."
                          : tool.rawValue + " · " + tool.prompts[0])
                    .accessibilityLabel(tool.rawValue).accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }
            if !drawingOnly { modificationTools(showsLabels: showsLabels) }
        }
        .padding(5).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(style.ink.opacity(0.08)))
    }

    private func modificationTools(showsLabels: Bool) -> some View {
        HStack(spacing: 3) {
            actionToolButton("Move", icon: "arrow.up.and.down.and.arrow.left.and.right", alwaysShowLabel: true,
                             showsLabels: showsLabels, enabled: document.canBeginSketchMove,
                             help: "Move selected sketch curves by exact distances", accessibility: "Move Sketch Curves", action: document.beginSketchMove)
            actionToolButton("Rotate", icon: "rotate.right", showsLabels: showsLabels, enabled: document.canBeginSketchMove,
                             help: "Rotate selected sketch curves around a pivot", accessibility: "Rotate Sketch Curves",
                             action: document.beginSketchRotation)
            actionToolButton("Scale", icon: "arrow.up.left.and.arrow.down.right", showsLabels: showsLabels, enabled: document.canBeginSketchMove,
                             help: "Scale selected sketch curves around a pivot", accessibility: "Scale Sketch Curves",
                             action: document.beginSketchScale)
            actionToolButton("Mirror", icon: "arrow.left.and.right", showsLabels: showsLabels, enabled: document.canBeginSketchMirror,
                             help: "Mirror selected sketch curves across a line", accessibility: "Mirror Sketch", action: document.beginSketchMirror)
            actionToolButton("Pattern", icon: "square.grid.2x2", showsLabels: showsLabels, enabled: document.canBeginSketchPattern,
                             help: "Repeat selected curves in rows and columns at a grid angle", accessibility: "Rectangular Sketch Pattern", action: document.beginSketchPattern)
            actionToolButton("Offset", icon: "square.inset.filled", showsLabels: showsLabels, enabled: document.canBeginSketchOutline,
                             help: "Offset a closed sketch boundary", accessibility: "Offset Outline", action: document.beginSketchOutline)
            actionToolButton("Fillet", icon: "point.topleft.down.to.point.bottomright.curvepath", showsLabels: showsLabels, enabled: document.canBeginSketchFillet,
                             help: "Round the corner where two sketch lines meet", accessibility: "Sketch Fillet", action: document.beginSketchFillet)
            actionToolButton("Chamfer", icon: "angle", showsLabels: showsLabels, enabled: document.canBeginSketchChamfer,
                             help: "Bevel the corner between two sketch lines", accessibility: "Sketch Chamfer", action: document.beginSketchChamfer)
            Divider().frame(height: 18).padding(.horizontal, 3)
            SketchConstraintMenu(document: document, tools: tools, session: session).controlSize(.small).padding(.leading, 3)
        }
    }

    private func actionToolButton(_ title: String, icon: String, alwaysShowLabel: Bool = false, showsLabels: Bool,
                                  enabled: Bool, help: String, accessibility: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if !alwaysShowLabel || showsLabels { Image(systemName: icon) }
                if alwaysShowLabel || showsLabels { Text(title) }
            }
            .font(.caption.weight(.medium))
            .frame(minWidth: alwaysShowLabel ? 34 : 30, minHeight: 26)
            .padding(.horizontal, showsLabels ? 6 : (alwaysShowLabel ? 3 : 0))
        }
        .buttonStyle(.plain).disabled(!enabled).help(help).accessibilityLabel(accessibility)
    }

    private func drawing(_ plane: Paper, handles: [(SketchRef, Point2)], marks: [SketchDimensionMark],
                         pendingTrim: SketchTrim?, pendingExtend: SketchExtend?, rejection: RejectedSketchEdit?,
                         refinement: SketchGeometryPreview?, refinementChanges: Set<CADID>) -> some View {
        let style = style, marquee = tools.marquee, selection = marquee?.prospectiveSelection ?? tools.selection
        let marqueeHits = Set(marquee?.hits.compactMap(\.entityId) ?? []), marqueeInk = marquee.map(marqueeColor)
        let selectedEntities = Set(selection.compactMap(\.entityId))
        let related = marquee == nil ? session.draft.constraints.first { $0.id == activeConstraint }?.refs ?? [] : []
        let emphasized = Set(selection + related + [tools.highlightedReference].compactMap { $0 })
        let relatedEntities = Set(related.compactMap(\.entityId)), projected = session.projectedEntities, linked = session.linkedEntities
        let mirror = document.sketchMirror, outline = document.sketchOutline, corner = document.sketchFillet
        let paste = document.sketchPaste, pasted = paste?.preview, move = document.sketchMove, movePreview = move?.presentedPreview
        let pivot = document.sketchTransformPivot
        let cornerLines = corner?.lines ?? [], cornerReview = corner?.review, patternPreview = document.sketchPattern?.preview
        let circular = circularPatternPreview
        let geometryPreview = mirror?.preview ?? outline?.preview ?? pasted ?? patternPreview
        let editingMirror = mirror?.editingLink == nil ? nil : mirror?.preview
        let editingOffset = outline?.editingLink == nil ? nil : outline?.preview
        let directEdit = document.isWorking ? releasedDirectPreview : nil
        let proposedChanges = directEdit?.entityIDs ?? refinementChanges
        let previewDraft: SketchDraft? = directEdit?.draft ?? refinement?.session.draft ?? cornerReview?.preview.session.draft ?? editingMirror?.session.draft ?? editingOffset?.session.draft
            ?? pasted?.session.draft ?? movePreview?.session.draft ?? patternPreview?.session.draft
        let previewCurves = editingMirror?.created ?? editingOffset?.created ?? pasted?.created ?? movePreview?.source ?? patternPreview?.created ?? []
        let extendBoundary = pendingExtend?.boundaryCurve?.entityId ?? pendingExtend?.boundaryEndpoint?.entityId
        let closingEdge = active && directEdit == nil && marquee == nil ? document.sketchClosingEdgeProposal : nil
        let closingInk = document.sketchClosingEdgeReady ? style.linear : style.count
        return Canvas { context, _ in
            drawGrid(context, plane)
            if let circular, let draft = patternPreview?.session.draft { drawCircularPatternGuide(circular, in: draft, plane: plane, context: context) }
            if let pattern = document.sketchPattern, pattern.kind == .rectangular, let draft = patternPreview?.session.draft,
               let grid = draft.rectangularPatterns.first(where: { $0.id == pattern.linkID }), grid.angle != 0 {
                drawGridSteps(grid, in: draft, plane: plane, context: context)
            }
            if let pivot, move?.pickingPivot == false { SketchCanvasDraw.patternCenter(plane.screen(pivot), color: style.count, in: context) }
            if let marquee, let marqueeInk {
                let box = Path(plane.screenRect(.init(minimum: marquee.start, maximum: marquee.end)))
                context.fill(box, with: .color(marqueeInk.opacity(0.13)))
                context.stroke(box, with: .color(marqueeInk), style: StrokeStyle(lineWidth: 1.25, dash: marquee.mode == .crossing ? [5, 3] : []))
            }
            if let support = session.supportOutline {
                let path = Path { p in for s in support.segments { p.move(to: plane.screen(s.start)); p.addLine(to: plane.screen(s.end)) } }
                context.stroke(path, with: .color(style.secondary.opacity(0.68)), lineWidth: 1)
            }
            for entity in session.draft.entities where proposedChanges.contains(entity.id) {
                SketchCanvasDraw.previewGeometry(entity.curve, color: style.secondary.opacity(0.7),
                                                 stroke: StrokeStyle(lineWidth: 1.5, dash: [4, 5]), in: plane, style: style, context: context)
            }
            for entity in previewDraft?.entities ?? session.draft.entities where !previewCurves.contains(entity.id) {
                let chosen = selectedEntities.contains(entity.id) || tools.highlightedReference?.entityId == entity.id
                    || relatedEntities.contains(entity.id) || extendBoundary == entity.id
                let invalid = document.profileIssues.contains(entity.id.description) || rejection?.entities.contains(entity.id) == true
                let isMirrorAxis = mirror?.axis == entity.id
                let isOutline = outline?.boundary == entity.id || outline?.preview?.source.contains(entity.id) == true
                let isCornerLine = cornerLines.contains(entity.id), isCornerJoin = cornerReview?.preview.created.contains(entity.id) == true
                let isProjected = projected.contains(entity.id)
                let geometryChanged = proposedChanges.contains(entity.id)
                let ink = isMirrorAxis ? style.count : invalid ? style.invalid : geometryChanged ? style.linear
                    : isCornerJoin ? (corner?.previewMatchesInputs == true ? style.count : style.secondary)
                    : isCornerLine ? style.linear : isOutline ? style.linear.opacity(0.75)
                    : chosen ? (marqueeHits.contains(entity.id) ? marqueeInk ?? style.linear : style.linear)
                    : (isProjected || linked.contains(entity.id)) ? style.linear.opacity(0.75) : style.ink
                context.stroke(plane.path(for: entity.curve), with: .color(ink),
                               style: StrokeStyle(lineWidth: invalid || geometryChanged || chosen || isMirrorAxis || isOutline || isCornerLine || isCornerJoin ? 2.4 : 1.6,
                                                  dash: isProjected ? [7, 3] : entity.construction ? [5, 4] : []))
                if isCornerLine, let corner, corner.kind == .chamfer, corner.usesTwoSetbacks, case .line(let start, let end) = entity.curve {
                    let a = plane.screen(start), b = plane.screen(end), dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy)
                    if length > 42 {
                        let label = entity.id == corner.first ? "First" : "Second"
                        let pos = CGPoint(x: (a.x + b.x) / 2 + 12 * dy / length, y: (a.y + b.y) / 2 - 12 * dx / length)
                        context.draw(Text(label).font(.caption2.weight(.semibold)).foregroundColor(style.linear), at: pos)
                    }
                }
                if chosen && tools.tool == .select, case .spline(let start, let c1, let c2, let end) = entity.curve {
                    SketchCanvasDraw.splineArms(start: start, c1: c1, c2: c2, end: end, in: plane, style: style, context: context)
                }
            }
            if let cornerReview {
                for removed in cornerReview.removed {
                    context.stroke(plane.path(for: removed), with: .color(style.invalid.opacity(0.8)), style: StrokeStyle(lineWidth: 1.8, dash: [4, 4]))
                }
            }
            if let pendingTrim { context.stroke(plane.path(for: pendingTrim.removed), with: .color(style.invalid), style: StrokeStyle(lineWidth: 3, lineCap: .round)) }
            if let pendingExtend {
                context.stroke(plane.path(for: pendingExtend.added), with: .color(style.linear), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 4]))
            }
            if let preview = geometryPreview {
                let previousPreview = document.sketchPattern?.previewIsCurrent == false
                    || mirror?.previewIsCurrent == false || outline?.previewIsCurrent == false
                let previewInk = previousPreview ? style.secondary : style.linear
                for entity in preview.session.draft.entities where preview.created.contains(entity.id) {
                    SketchCanvasDraw.previewGeometry(entity.curve, color: previewInk, stroke: StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [5, 4]),
                                                     in: plane, style: style, context: context)
                }
            }
            if let move, let preview = movePreview { drawMovePreview(preview, current: move.previewIsCurrent, in: plane, context: context) }
            if let paste, let anchor = paste.placement {
                SketchCanvasDraw.pastePlacement(paste, at: anchor, in: plane, style: style, context: context)
            }
            @MainActor func drawHandle(_ ref: SketchRef, _ point: Point2, emphasized: Bool) {
                let loc = plane.screen(point)
                if ref.role == .point, let id = ref.entityId {
                    guard !previewCurves.contains(id) else { return }
                    let invalid = document.profileIssues.contains(id.description) || rejection?.entities.contains(id) == true
                    let ink = invalid ? style.invalid
                        : proposedChanges.contains(id) ? style.linear
                        : emphasized ? (marqueeHits.contains(id) ? marqueeInk ?? style.linear : style.linear)
                        : linked.contains(id) ? style.linear.opacity(0.75) : style.ink
                    SketchCanvasDraw.standalonePoint(loc, color: ink, emphasized: emphasized || invalid, style: style, in: context)
                    return
                }
                let r = emphasized ? 4.0 : 2.7, marker = CGRect(x: loc.x - r, y: loc.y - r, width: 2 * r, height: 2 * r)
                context.fill(ref.role.isSplineControl ? Path(marker) : Path(ellipseIn: marker),
                             with: .color(emphasized ? style.linear : style.ink.opacity(0.72)))
            }
            let markers = previewDraft.map {
                SketchCanvasCache.handles(in: $0.entities, draft: session.draft, tool: tools.tool, selection: tools.selection,
                                          activeConstraint: activeConstraint, hoveredSpline: interaction.hoveredSpline, highlighted: tools.highlightedReference)
            } ?? handles
            for (ref, point) in markers where !emphasized.contains(ref) { drawHandle(ref, point, emphasized: false) }
            for (ref, point) in markers where emphasized.contains(ref) { drawHandle(ref, point, emphasized: true) }
            if let closingEdge {
                let start = plane.screen(closingEdge.start), end = plane.screen(closingEdge.end)
                context.stroke(Path { $0.move(to: start); $0.addLine(to: end) },
                               with: .color(closingInk), style: StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [5, 4]))
                let radius = min(6, max(2, hypot(end.x - start.x, end.y - start.y) / 4))
                for point in [start, end] {
                    context.stroke(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)),
                                   with: .color(closingInk), lineWidth: 1.6)
                }
            }
            for mark in marks {
                let active = mark.annotationID == annotationFocus || mark.annotationID == activeConstraint.map(SketchAnnotationID.constraint)
                let rejected = mark.reference == nil && rejection?.constraints.contains(mark.id) == true
                let color = rejected ? style.invalid : annotationColor(mark, active: active)
                let stroke = StrokeStyle(lineWidth: active ? 1.5 : 1, dash: mark.reference == nil ? [] : [3, 3])
                context.stroke(mark.path, with: .color(color.opacity(active ? 1 : 0.68)), style: stroke)
            }
            let tangentGuide: (anchor: Point2, direction: Point2)? = if tools.usesTangentArcJoin { tools.arcJoin(in: session.draft) }
                else if tools.usesTangentSplineJoin { tools.splineJoin(in: session.draft) }
                else { nil }
            if tools.guides.count == 1, let join = tangentGuide {
                let directionMark = Path {
                    $0.move(to: plane.screen(join.anchor))
                    $0.addLine(to: plane.screen(join.anchor + (40 / plane.scale) * join.direction))
                }
                context.stroke(directionMark, with: .color(style.linear), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
            }
        }
        .contentShape(Rectangle())
        .background { PhotoSketchUnderlay(document: document, session: session, paper: plane) }
        .background(style.paper)
        .gesture(DragGesture(minimumDistance: 3)
            .updating($trackingDrag) { _, tracking, _ in tracking = true }
            .onChanged { value in
                guard active, document.showsSketchCanvas else { return }
                if interaction.canvasDrag == nil { beginCanvasDrag(at: value.startLocation, plane: plane, handles: handles) }
                updateCanvasDrag(at: value.location, translation: value.translation, plane: plane)
            }
            .onEnded { value in
                finishCanvasDrag(at: value.location, translation: value.translation, plane: plane)
            }
            .exclusively(before: SpatialTapGesture().onEnded {
                if active, document.showsSketchCanvas, !ViewportNavigation.spaceHeld { click($0.location, plane: plane, handles: handles) }
            }))
        .onContinuousHover { phase in
            guard tools.marquee == nil, !document.isReviewingSketchClosingEdge else { return }
            switch phase {
            case .active(let location):
                if document.sketchRelation != nil || document.sketchRectangleResize != nil { return }
                if document.sketchPattern != nil || document.sketchMove != nil {
                    if document.sketchPattern?.pickingCenter == true || document.sketchMove?.pickingPivot == true {
                        let next = drawingSnap(at: location, plane: plane)?.point ?? plane.world(location)
                        if interaction.patternCenterPointer != next { interaction.patternCenterPointer = next }
                    }
                    return
                }
                if let paste = document.sketchPaste {
                    if paste.placement == nil, interaction.pastePointer != location { interaction.pastePointer = location }
                    return
                }
                if document.sketchMirror != nil { updateHover(copyReference(at: location, plane: plane, candidates: document.sketchMirrorAxes)); return }
                if let outline = document.sketchOutline {
                    updateHover(outline.editingLink == nil ? copyReference(at: location, plane: plane, candidates: document.sketchOutlineOptions) : nil); return
                }
                if document.sketchFillet != nil { updateHover(copyReference(at: location, plane: plane, candidates: document.sketchFilletOptions)); return }
                if tools.tool == .trim { if tools.pendingTrim == nil { _ = try? previewTrim(at: location, plane: plane, fromHover: true) }; return }
                if tools.tool == .extend { if tools.pendingExtend == nil { hoverExtension(at: location, plane: plane, handles: handles) }; return }
                if tools.tool.directTransform != nil {
                    updateHover(plane.directPointDrag(at: location, handles: handles, preferred: tools.selection.last)?.reference)
                    return
                }
                if tools.tool == .select {
                    updateHover(plane.selectionHit(at: location, handles: handles, entities: session.draft.entities)?.reference)
                } else { updateDrawingInference(at: location, plane: plane, bypassing: optionHeld) }
            case .ended:
                if interaction.hasHover { interaction.clearHover() }
            }
        }
        .accessibilityLabel("Sketch drawing area")
    }

    private func updateHover(_ next: SketchRef?) {
        if interaction.hover != next { interaction.hover = next }
        let spline: CADID? = if tools.tool == .select, let id = next?.entityId,
            session.draft.entities.contains(where: { $0.id == id && $0.curve.kind == .spline }) { id } else { nil }
        if interaction.hoveredSpline != spline { interaction.hoveredSpline = spline }
    }

    private var optionHeld: Bool {
        ((NSApp.currentEvent?.modifierFlags ?? []).union(NSEvent.modifierFlags)).contains(.option)
    }

    private func updateDrawingInference(at location: CGPoint, plane: Paper, bypassing: Bool) {
        guard tools.tool.pointCount > 0, !document.hasSketchPreviewCommand else { return }
        let world = plane.world(location)
        let projected = tools.constrainedSplineHandle(world, in: session.draft)
        let inference = projected.map { SketchDrawingInference(point: $0) }
            ?? primitiveDrawingSnap(at: location, plane: plane, bypassing: bypassing)
        interaction.drawingPointer = location
        if interaction.snapBypassed != bypassing { interaction.snapBypassed = bypassing }
        if interaction.inference != inference { interaction.inference = inference }
        let nextHover: SketchRef? = if case .point(let ref)? = inference.target { ref } else { nil }
        updateHover(nextHover)
        let guide: Point2? = tools.tool == .point || !tools.guides.isEmpty || tools.primitivePress?.didDrag == true ? inference.point : nil
        if tools.canEnterPrimitiveSize, !isSketchControl(at: location), interaction.primitiveAim != inference.point {
            interaction.primitiveAim = inference.point
        }
        if interaction.guidePoint != guide { interaction.guidePoint = guide }
    }

    private func drawGridSteps(_ grid: SketchRectangularPattern, in draft: SketchDraft, plane: Paper, context: GraphicsContext) {
        guard let bounds = Paper.Bounds(draft: draft, selection: grid.sourceIDs.map { SketchRef($0, .entity) }) else { return }
        let origin = (bounds.minimum + bounds.maximum) / 2
        let color = style.count.opacity(document.sketchPattern?.previewIsCurrent == true ? 0.85 : 0.4)
        func arrow(_ delta: Point2) {
            let length = simd_length(delta)
            guard length * plane.scale > 18 else { return }
            let axis = delta / length, normal = Point2(-axis.y, axis.x)
            let tip = origin + delta / 2, base = tip - axis * (6 / plane.scale), wing = normal * (4 / plane.scale)
            context.stroke(Path { $0.addLines([plane.screen(origin), plane.screen(origin + delta)]) },
                           with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            context.stroke(Path { $0.addLines([plane.screen(base + wing), plane.screen(tip), plane.screen(base - wing)]) },
                           with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
        if grid.columns > 1 { arrow(grid.offset(row: 0, column: 1)) }
        if grid.rows > 1 { arrow(grid.offset(row: 1, column: 0)) }
    }

    private func drawCircularPatternGuide(_ pattern: SketchCircularPattern, in draft: SketchDraft, plane: Paper, context: GraphicsContext) {
        let point = plane.screen(pattern.center), color = style.count.opacity(document.sketchPattern?.previewIsCurrent == true ? 0.8 : 0.4)
        if let bounds = Paper.Bounds(draft: draft, selection: pattern.sourceIDs.map { SketchRef($0, .entity) }) {
            let first = (bounds.minimum + bounds.maximum) / 2, direction = first - pattern.center, radius = simd_length(direction)
            if radius * plane.scale >= 1 {
                let orbit: Curve = abs(pattern.sweep) == 2 * .pi ? .circle(center: pattern.center, radius: radius)
                    : .arc(center: pattern.center, radius: radius, startAngle: atan2(direction.y, direction.x), sweep: pattern.sweep)
                context.stroke(plane.path(for: orbit), with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
                context.stroke(Path { $0.move(to: point); $0.addLine(to: plane.screen(first)) },
                               with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
            }
        }
        SketchCanvasDraw.patternCenter(point, color: color, in: context)
    }

    private func drawMovePreview(_ preview: SketchGeometryPreview, current: Bool, in plane: Paper, context: GraphicsContext) {
        for entity in session.draft.entities where preview.source.contains(entity.id) {
            SketchCanvasDraw.previewGeometry(entity.curve, color: style.secondary.opacity(0.65),
                                             stroke: StrokeStyle(lineWidth: 1.6, dash: entity.construction ? [5, 4] : []),
                                             in: plane, style: style, context: context)
        }
        for entity in preview.session.draft.entities where preview.source.contains(entity.id) {
            SketchCanvasDraw.previewGeometry(entity.curve, color: style.linear.opacity(current ? 1 : 0.65),
                                             stroke: StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [5, 4]),
                                             in: plane, style: style, context: context)
        }
    }

    private var supportLabel: String {
        let support: String = switch (session.support, session.secondSupport) {
        case (.vertex, _): "Three Vertices"
        case (_, .edge): "Angled plane"
        case (_, .some): "Midplane"
        case (.datum(let plane), nil): plane.rawValue
        case (.pathNormal(let path, let segment, let endpoint), nil):
            "Normal to path · \(endpoint.positionTitle(on: document.sweepPathSegments(in: path).first { $0.id == segment }?.curve, angle: session.pathAngle?.value, distance: session.pathDistance?.value, unit: document.unit))"
        default: "Planar face"
        }
        guard session.planeOffset.value != 0 else { return support }
        return "\(support) · Offset \(document.unit.formatEditableLength(session.planeOffset.value))"
    }

    private var authoredSketchEntities: [SketchEntity] { cache.authoredEntities(for: session) }

    private func drawingSnap(at location: CGPoint, plane: Paper) -> Paper.SnapHit? {
        let cached = cache.authoredHandles(for: session, tool: tools.tool, selection: tools.selection,
                                           activeConstraint: activeConstraint, hoveredSpline: interaction.hoveredSpline,
                                           highlighted: tools.highlightedReference)
        return plane.drawingSnap(at: location, handles: cached.handles, entities: cached.entities, preferExistingPoint: tools.tool == .point)
    }

    private func primitiveDrawingSnap(at location: CGPoint, plane: Paper, bypassing: Bool) -> SketchDrawingInference {
        if bypassing { return .init(point: plane.world(location)) }
        let cached = cache.authoredHandles(for: session, tool: tools.tool, selection: tools.selection,
                                           activeConstraint: activeConstraint, hoveredSpline: interaction.hoveredSpline,
                                           highlighted: tools.highlightedReference)
        return plane.inferDrawingSnap(at: location, handles: cached.handles, entities: cached.entities,
                                      lineStart: tools.tool == .line ? tools.drawingPreviewGuides(in: session.draft).first : nil,
                                      gridStep: tools.snapsToGrid ? plane.gridInterval : nil)
    }

    private var movedCurveBounds: Paper.Bounds? {
        if let preview = refinementPreview { return Paper.Bounds(draft: preview.session.draft) }
        guard let preview = document.sketchMove?.presentedPreview else { return nil }
        return Paper.Bounds(draft: preview.session.draft, selection: preview.source.map { SketchRef($0, .entity) })
    }

    private var arrangementBounds: Paper.Bounds? {
        guard let preview = document.sketchPattern?.preview ?? document.sketchMirror?.preview,
              let bounds = Paper.Bounds(draft: preview.session.draft) else { return nil }
        guard let center = circularPatternPreview?.center else { return bounds }
        return Paper.Bounds(minimum: simd_min(bounds.minimum, center), maximum: simd_max(bounds.maximum, center))
    }

    private var circularPatternPreview: SketchCircularPattern? {
        guard let pattern = document.sketchPattern, pattern.kind == .circular else { return nil }
        return pattern.preview?.session.draft.circularPatterns.first { $0.id == pattern.linkID }
    }

    private func fitAll() {
        invalidateHeldPan()
        let draft = document.sketchPaste?.preview?.session.draft ?? session.draft
        let bounds = arrangementBounds ?? Paper.Bounds(draft: draft)
            ?? session.supportOutline.map { Paper.Bounds(minimum: $0.minimum, maximum: $0.maximum) }
        if let bounds, let proposal = movedCurveBounds {
            setFraming(.fitted(.init(minimum: simd_min(bounds.minimum, proposal.minimum), maximum: simd_max(bounds.maximum, proposal.maximum))))
            return
        }
        setFraming(bounds.map(Paper.Framing.fitted) ?? .initial)
    }

    private func updateViewport(_ paper: Paper) { setFraming(.manual(center: paper.center, zoom: paper.zoom)) }
    private func setFraming(_ value: Paper.Framing) {
        cancelMarqueeDrag(); cancelDirectCanvasDrag(); tools.cancelPrimitivePress()
        annotationPlacement.cancel(); framing = value; interaction.clearHover()
    }

    private func endHeldPan(cancelled: Bool) {
        guard let start = heldPanStart else { return }
        heldPanStart = nil
        if cancelled { setFraming(start) }
    }

    private func invalidateHeldPan() {
        guard heldPanStart != nil else { return }
        endHeldPan(cancelled: true)
        panInvalidation = UUID()
    }

    private func beginCanvasDrag(at location: CGPoint, plane: Paper, handles: [(SketchRef, Point2)]) {
        let modifiers = (NSApp.currentEvent?.modifierFlags ?? []).union(NSEvent.modifierFlags)
        if modifiers.contains(.shift) {
            interaction.canvasDrag = .pan(plane.center)
        } else if let kind = tools.tool.directTransform, !document.hasSketchPreviewCommand {
            interaction.canvasDrag = .ignored
            guard let point = plane.directPointDrag(at: location, handles: handles, preferred: tools.selection.last) else {
                document.report(SketchError.invalid("Start the drag on a sketch point, endpoint, or center."))
                return
            }
            do {
                if let gesture = try document.beginSketchDirectGesture(kind, at: point.reference) {
                    interaction.canvasDrag = .direct(SketchDirectDrag(gesture: gesture, grabOffset: point.grabOffset))
                }
            } catch { document.report(error) }
        } else if tools.tool == .select, !document.hasSketchPreviewCommand {
            let lockedCurves = session.projectedEntities.union(session.linkedEntities)
            if let point = plane.pointDrag(at: location, handles: handles, entities: session.draft.entities,
                                           selectedPoint: tools.selection.last, lockedCurves: lockedCurves) {
                interaction.canvasDrag = .point(point)
            } else if document.canChooseSketchTool, !document.isSolvingSketchDraft,
                      plane.selectionHit(at: location, handles: handles, entities: session.draft.entities) == nil {
                interaction.hover = nil
                tools.beginMarquee(at: plane.world(location), toggling: modifiers.contains(.command))
                interaction.canvasDrag = .marquee
            } else { interaction.canvasDrag = .ignored }
        } else { interaction.canvasDrag = .ignored }
    }

    private func updateCanvasDrag(at location: CGPoint, translation: CGSize, plane: Paper) {
        switch interaction.canvasDrag {
        case .pan(let center):
            updateViewport(Paper(size: plane.size, center: center, zoom: plane.zoom).panned(by: translation))
        case .point(let point):
            // Allow one macOS point of cursor quantization at any sketch zoom.
            document.dragSketchPoint(point.reference, to: point.target(at: location, in: plane),
                                     cursorTolerance: 1 / plane.scale, gesture: point.id)
        case .direct:
            updateDirectDrag(at: location, plane: plane, bypassSnaps: optionHeld)
        case .marquee:
            guard tools.tool == .select, !document.hasSketchPreviewCommand else { cancelMarqueeDrag(); return }
            tools.updateMarquee(to: plane.world(location), in: session.draft.entities)
        case .ignored, nil: break
        }
    }

    private func finishCanvasDrag(at location: CGPoint, translation: CGSize, plane: Paper) {
        defer { interaction.canvasDrag = nil }
        guard active, document.showsSketchCanvas else { tools.cancelMarquee(); return }
        updateCanvasDrag(at: location, translation: translation, plane: plane)
        if case .marquee? = interaction.canvasDrag { tools.finishMarquee() }
        guard let drag = interaction.directDrag, document.sketchDirectGestureIsCurrent(drag.gesture) else { return }
        if let target = drag.target {
            if document.finishSketchDirectGesture(drag.gesture, to: target) { releasedDirectPreview = drag.edit }
        } else if let diagnostic = drag.diagnostic {
            document.report(SketchError.invalid(diagnostic))
        }
    }

    private func updateDirectDrag(at location: CGPoint, plane: Paper, bypassSnaps: Bool) {
        guard var drag = interaction.directDrag, document.sketchDirectGestureIsCurrent(drag.gesture),
              !ViewportNavigation.spaceHeld else { cancelDirectCanvasDrag(); return }
        let moving = drag.gesture.plan.entityIDs
        let stationary = bypassSnaps ? [] : session.draft.entities.filter { !moving.contains($0.id) }
        drag.update(at: location, in: plane, stationary: stationary, snapToGrid: tools.snapsToGrid, bypassSnaps: bypassSnaps)
        interaction.canvasDrag = .direct(drag)
    }

    private func cancelCanvasDrag() { if interaction.canvasDrag != nil { interaction.canvasDrag = .ignored }; tools.cancelMarquee() }
    private func cancelMarqueeDrag() { if case .marquee? = interaction.canvasDrag { cancelCanvasDrag() } }
    private func cancelDirectCanvasDrag() { if interaction.directDrag != nil { cancelCanvasDrag() } }

    private func isSketchControl(at point: CGPoint) -> Bool {
        [sketchHeaderFrame, toolPillFrame, navigationFrame].contains { $0.contains(point) }
    }

    private func handlePrimitivePointer(_ event: NSEvent.EventType, at location: CGPoint, in plane: Paper,
                                        bypassingSnaps: Bool) -> Bool {
        guard tools.tool.usesPrimitivePointer, active, document.canChooseSketchTool, !document.isSolvingSketchDraft,
              !document.commandSearch, !document.saving, !document.isExporting else {
            tools.cancelPrimitivePress()
            return false
        }
        if event == .leftMouseDown {
            guard !isSketchControl(at: location) else { return false }
            let anchor = primitiveDrawingSnap(at: location, plane: plane, bypassing: bypassingSnaps)
            tools.primitivePress = .init(location: location, anchor: anchor)
            return true
        }
        guard var press = tools.primitivePress else { return false }
        let didDrag = press.didDrag || hypot(location.x - press.location.x, location.y - press.location.y) >= 6
        if event == .leftMouseDragged {
            if didDrag != press.didDrag {
                press.didDrag = didDrag
                tools.primitivePress = press
            }
            if tools.tool != .line { updateDrawingInference(at: location, plane: plane, bypassing: bypassingSnaps) }
            return true
        }
        tools.cancelPrimitivePress()
        guard CGRect(origin: .zero, size: plane.size).contains(location), !isSketchControl(at: location),
              !didDrag || tools.tool != .line else {
            interaction.clearHover()
            return true
        }
        let point = primitiveDrawingSnap(at: location, plane: plane, bypassing: bypassingSnaps)
        if tools.canEnterPrimitiveSize, tools.hasPrimitiveSizeInput {
            tools.placeExactPrimitive(toward: point.point, in: document)
        } else {
            tools.placePrimitivePoint(point, fromDrag: didDrag ? press.anchor : nil, in: document)
        }
        if tools.canEnterPrimitiveSize { interaction.primitiveAim = point.point }
        updateDrawingInference(at: location, plane: plane, bypassing: bypassingSnaps)
        return true
    }

    private func click(_ location: CGPoint, plane: Paper, handles: [(SketchRef, Point2)]) {
        if document.sketchRelation != nil || document.sketchRectangleResize != nil || document.isReviewingSketchClosingEdge { return }
        if let pattern = document.sketchPattern {
            if pattern.pickingCenter { document.setSketchPatternCenter(drawingSnap(at: location, plane: plane)?.point ?? plane.world(location)) }
            return
        }
        if let move = document.sketchMove {
            if move.pickingPivot { document.setSketchTransformPivot(drawingSnap(at: location, plane: plane)?.point ?? plane.world(location)) }
            return
        }
        if document.sketchPaste != nil { document.placeSketchPaste(at: plane.world(location)); return }
        if document.sketchMirror != nil {
            if let axis = copyReference(at: location, plane: plane, candidates: document.sketchMirrorAxes)?.entityId { document.chooseSketchMirrorAxis(axis) }
            return
        }
        if document.sketchOutline != nil {
            if let boundary = copyReference(at: location, plane: plane, candidates: document.sketchOutlineOptions)?.entityId { document.setSketchOutlineBoundary(boundary) }
            return
        }
        if document.sketchFillet != nil {
            if let line = copyReference(at: location, plane: plane, candidates: document.sketchFilletOptions)?.entityId { document.pickSketchFilletLine(line) }
            return
        }
        if tools.tool == .extend {
            guard tools.pendingExtend == nil else { return }
            do { stageExtension(at: try extendEndpoint(at: location, plane: plane, handles: handles)) } catch { document.report(error) }
            return
        }
        if tools.tool == .trim {
            do {
                let trim = try previewTrim(at: location, plane: plane)
                document.stageSketchTrim(trim, from: session.draft)
            } catch { tools.pendingTrim = nil; document.report(error) }
            return
        }
        if tools.tool == .select { select(at: location, plane: plane, handles: handles); return }
        if tools.tool.directTransform != nil || tools.tool.usesPrimitivePointer { return }
        placePrimitive(at: location, plane: plane, bypassingSnaps: optionHeld)
    }

    private func placePrimitive(at location: CGPoint, plane: Paper, bypassingSnaps: Bool) {
        let inference = primitiveDrawingSnap(at: location, plane: plane, bypassing: bypassingSnaps)
        let snap = inference.target?.attachment
        if tools.tool == .point {
            tools.placePoint(at: inference.point, snap: snap, in: document)
            return
        }
        if tools.tool == .spline {
            let world = plane.world(location)
            let constrained = tools.constrainedSplineHandle(world, in: session.draft) != nil
            tools.placeSplinePoint(constrained ? world : inference.point, snap: constrained ? nil : snap, in: document)
            return
        }
        if tools.tool == .arc {
            tools.placeArcPoint(inference.point, snap: snap, in: document)
            return
        }
    }

    private func previewTrim(at location: CGPoint, plane: Paper, fromHover: Bool = false) throws -> SketchTrim {
        guard let curve = plane.closestCurve(at: location, entities: session.draft.entities) else {
            if fromHover { interaction.trim = nil }; throw SketchError.invalid("Click a sketch curve to trim.")
        }
        guard !session.projectedEntities.contains(curve.id) else {
            if fromHover { interaction.trim = nil }; throw SketchError.invalid("Make the projected edge independent before trimming it.")
        }
        guard !session.linkedEntities.contains(curve.id) else {
            if fromHover { interaction.trim = nil }; throw SketchError.invalid("Make the linked curve independent before trimming it.")
        }
        let draft = session.draft
        let plan = if let cached = interaction.trim, cached.draft == draft, cached.curve == curve.id { cached.plan }
            else { Result { try draft.trimPlan(for: curve.id) } }
        let preview = Result { try plan.get().preview(near: curve.point) }
        if fromHover { interaction.trim = .init(draft: draft, curve: curve.id, plan: plan, span: try? preview.get()) }
        return try preview.get()
    }

    private func retainedTrimMessage(_ trim: SketchTrim) -> String? {
        SketchCanvasDraw.retainedTrimMessage(trim)
    }

    private var selectedExtendEndpoint: SketchRef? {
        guard tools.selection.count == 1, let ref = tools.selection.first, ref.role == .start || ref.role == .end,
              let id = ref.entityId, session.extensionSources.contains(id) else { return nil }
        return ref
    }

    private func extendEndpoint(at location: CGPoint, plane: Paper, handles: [(SketchRef, Point2)]) throws -> SketchRef {
        try plane.extensionEndpoint(at: location, handles: handles, sources: session.extensionSources,
                                    selected: tools.selection.count == 1 ? tools.selection.first : nil)
    }

    private func hoverExtension(at location: CGPoint, plane: Paper, handles: [(SketchRef, Point2)]) {
        guard !document.isSolvingSketchDraft, let endpoint = try? extendEndpoint(at: location, plane: plane, handles: handles) else {
            if interaction.hover != nil || interaction.extend != nil { interaction.hover = nil; interaction.extend = nil }
            return
        }
        updateHover(endpoint)
        if interaction.extend?.reference != endpoint || interaction.extend?.draft != session.draft {
            interaction.extend = .init(draft: session.draft, reference: endpoint,
                                       preview: Result { try document.previewSketchExtension(at: endpoint) })
        }
    }

    private func stageExtension(at endpoint: SketchRef) {
        do { try document.stageSketchExtension(at: endpoint); interaction.extend = nil; interaction.hover = endpoint }
        catch { document.report(error) }
    }

    private func select(at location: CGPoint, plane: Paper, handles: [(SketchRef, Point2)]) {
        let additive = (NSApp.currentEvent?.modifierFlags ?? []).union(NSEvent.modifierFlags).contains(.shift)
        guard let hit = plane.selectionHit(at: location, handles: handles, entities: session.draft.entities) else {
            if !additive { tools.clearSelection() }; return
        }
        if !additive, let point = hit.point, let selected = tools.selection.last {
            let coincident = plane.pointHits(handles, at: location, preferOrigin: false).filter { simd_distance($0.1, point) * plane.scale <= 1 }
            if let index = coincident.firstIndex(where: { $0.0 == selected }) {
                tools.select(coincident[(index + 1) % coincident.count].0, additive: false); return
            }
        }
        tools.select(hit.reference, additive: additive)
    }

    private func copyReference(at location: CGPoint, plane: Paper, candidates: [SketchEntity]) -> SketchRef? {
        plane.closestCurve(at: location, entities: candidates).map { SketchRef($0.id, .entity) }
    }

    private func drawGrid(_ context: GraphicsContext, _ plane: Paper) {
        let interval = plane.gridInterval
        func grid(vertical: Bool) {
            let size = vertical ? plane.size.width : plane.size.height
            let origin = vertical ? plane.screen(.zero).x : plane.screen(.zero).y, step = interval * plane.scale
            let path = Path { p in
                for value in stride(from: origin.truncatingRemainder(dividingBy: step), through: size, by: step) {
                    p.move(to: vertical ? CGPoint(x: value, y: 0) : CGPoint(x: 0, y: value))
                    p.addLine(to: vertical ? CGPoint(x: value, y: plane.size.height) : CGPoint(x: plane.size.width, y: value))
                }
            }
            context.stroke(path, with: .color(style.ink.opacity(style.theme == .highContrast ? 0.20 : 0.085)), lineWidth: 1)
        }
        grid(vertical: true); grid(vertical: false)
        let origin = plane.screen(.zero)
        let axes = Path {
            $0.move(to: CGPoint(x: 0, y: origin.y)); $0.addLine(to: CGPoint(x: plane.size.width, y: origin.y))
            $0.move(to: CGPoint(x: origin.x, y: 0)); $0.addLine(to: CGPoint(x: origin.x, y: plane.size.height))
        }
        context.stroke(axes, with: .color(style.ink.opacity(style.theme == .highContrast ? 0.65 : 0.32)), lineWidth: 1)
    }
}

@MainActor
private enum SketchCanvasDraw {
    static func retainedTrimMessage(_ trim: SketchTrim) -> String? {
        switch trim.retainedPointOnCurveCount {
        case 0: nil
        case 1: "Keeps the Point on Curve constraint on the retained span."
        case let count: "Keeps \(count) Point on Curve constraints on their retained spans."
        }
    }

    static func splineArms(start: Point2, c1: Point2, c2: Point2, end: Point2, in plane: Paper, style: WorkspaceStyle, context: GraphicsContext) {
        let controls = Path { $0.move(to: plane.screen(start)); $0.addLine(to: plane.screen(c1)); $0.move(to: plane.screen(end)); $0.addLine(to: plane.screen(c2)) }
        context.stroke(controls, with: .color(style.linear.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
    }

    static func patternCenter(_ center: CGPoint, color: Color, in context: GraphicsContext) {
        let mark = Path {
            $0.move(to: CGPoint(x: center.x - 8, y: center.y)); $0.addLine(to: CGPoint(x: center.x + 8, y: center.y))
            $0.move(to: CGPoint(x: center.x, y: center.y - 8)); $0.addLine(to: CGPoint(x: center.x, y: center.y + 8))
        }
        context.stroke(mark, with: .color(color), lineWidth: 1.5)
    }

    static func standalonePoint(_ center: CGPoint, color: Color, emphasized: Bool, style: WorkspaceStyle, in context: GraphicsContext) {
        let r: CGFloat = emphasized ? 6 : 4.5
        let marker = Path {
            $0.addLines([CGPoint(x: center.x, y: center.y - r), CGPoint(x: center.x + r, y: center.y),
                         CGPoint(x: center.x, y: center.y + r), CGPoint(x: center.x - r, y: center.y)])
            $0.closeSubpath()
        }
        context.fill(marker, with: .color(emphasized ? color : style.paper))
        context.stroke(marker, with: .color(color), lineWidth: emphasized ? 1.6 : 1.3)
    }

    static func previewGeometry(_ curve: Curve, color: Color, stroke: StrokeStyle, in plane: Paper, style: WorkspaceStyle, context: GraphicsContext) {
        if case .point(let position) = curve { standalonePoint(plane.screen(position), color: color, emphasized: false, style: style, in: context) }
        else { context.stroke(plane.path(for: curve), with: .color(color), style: stroke) }
    }

    static func pastePlacement(_ paste: SketchPasteDraft, at anchor: Point2, in plane: Paper, style: WorkspaceStyle, context: GraphicsContext) {
        if paste.preview == nil {
            let geometry = paste.payload.geometry, offset = anchor - geometry.anchor
            for entity in geometry.entities {
                previewGeometry(entity.curve.translated(by: offset), color: style.linear.opacity(0.75),
                                stroke: StrokeStyle(lineWidth: 1.6, dash: [5, 4]), in: plane, style: style, context: context)
            }
        }
        let s = plane.screen(anchor)
        let mark = Path {
            $0.addEllipse(in: CGRect(x: s.x - 4, y: s.y - 4, width: 8, height: 8))
            $0.move(to: CGPoint(x: s.x - 8, y: s.y)); $0.addLine(to: CGPoint(x: s.x + 8, y: s.y))
            $0.move(to: CGPoint(x: s.x, y: s.y - 8)); $0.addLine(to: CGPoint(x: s.x, y: s.y + 8))
        }
        context.stroke(mark, with: .color(paste.preview == nil ? style.linear : style.valid), lineWidth: 1.5)
    }
}

private struct SketchHoverOverlay: View {
    let interaction: SketchHoverState
    let document: SceneDocument
    let tools: SketchTools
    let session: SketchSession
    let plane: Paper
    let handles: [(SketchRef, Point2)]
    let style: WorkspaceStyle

    var body: some View {
        let hover = interaction.hover
        let hoveredHandle = hover?.role == .entity ? nil : hover
        let trim = tools.pendingTrim == nil ? interaction.trim.flatMap { $0.draft == session.draft ? $0.span : nil } : nil
        let extensionPreview = tools.pendingExtend == nil ? interaction.extend.flatMap { $0.draft == session.draft ? try? $0.preview.get() : nil } : nil
        let directEdit = interaction.directDrag?.edit
        let patternPointer = interaction.patternCenterPointer
        let pastePointer = interaction.pastePointer
        let inference = interaction.inference
        let guidePoint = interaction.guidePoint
        let primitiveAim = interaction.primitiveAim
        let guidePoints: [Point2] = if let press = tools.primitivePress, press.didDrag, tools.guides.isEmpty, tools.tool != .line {
            [press.anchor.target?.attachment?.position(in: session.draft) ?? press.anchor.point]
        } else { tools.drawingPreviewGuides(in: session.draft) }
        Canvas { context, _ in
            if let center = patternPointer { SketchCanvasDraw.patternCenter(plane.screen(center), color: style.count, in: context) }
            if let directEdit {
                for entity in session.draft.entities where directEdit.entityIDs.contains(entity.id) {
                    SketchCanvasDraw.previewGeometry(entity.curve, color: style.secondary.opacity(0.7),
                                                     stroke: StrokeStyle(lineWidth: 1.5, dash: [4, 5]), in: plane, style: style, context: context)
                }
                for entity in directEdit.draft.entities where directEdit.entityIDs.contains(entity.id) {
                    SketchCanvasDraw.previewGeometry(entity.curve, color: style.linear,
                                                     stroke: StrokeStyle(lineWidth: 2.4, dash: entity.construction ? [5, 4] : []),
                                                     in: plane, style: style, context: context)
                }
            }
            let extendBoundary = extensionPreview?.boundaryCurve?.entityId ?? extensionPreview?.boundaryEndpoint?.entityId
            if let id = hover?.role == .entity ? hover?.entityId : nil,
               let entity = session.draft.entities.first(where: { $0.id == id }) {
                let isProjected = session.projectedEntities.contains(entity.id)
                context.stroke(plane.path(for: entity.curve), with: .color(style.linear),
                               style: StrokeStyle(lineWidth: 2.4, dash: isProjected ? [7, 3] : entity.construction ? [5, 4] : []))
                if tools.tool == .select, case .spline(let s, let c1, let c2, let e) = entity.curve {
                    SketchCanvasDraw.splineArms(start: s, c1: c1, c2: c2, end: e, in: plane, style: style, context: context)
                }
            }
            if let extendBoundary, let entity = session.draft.entities.first(where: { $0.id == extendBoundary }) {
                context.stroke(plane.path(for: entity.curve), with: .color(style.linear),
                               style: StrokeStyle(lineWidth: 2.4, dash: entity.construction ? [5, 4] : []))
            }
            if let trim { context.stroke(plane.path(for: trim.removed), with: .color(style.invalid), style: StrokeStyle(lineWidth: 3, lineCap: .round)) }
            if let extensionPreview {
                context.stroke(plane.path(for: extensionPreview.added), with: .color(style.linear),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 4]))
            }
            if let paste = document.sketchPaste, paste.placement == nil, let pointer = pastePointer {
                SketchCanvasDraw.pastePlacement(paste, at: plane.world(pointer), in: plane, style: style, context: context)
            }
            if let hoveredHandle, let point = handles.first(where: { $0.0 == hoveredHandle })?.1 {
                let loc = plane.screen(point)
                if hoveredHandle.role == .point {
                    SketchCanvasDraw.standalonePoint(loc, color: style.linear, emphasized: true, style: style, in: context)
                } else {
                    if tools.tool != .select {
                        context.stroke(Path(ellipseIn: CGRect(x: loc.x - 7, y: loc.y - 7, width: 14, height: 14)),
                                       with: .color(style.linear), lineWidth: 1.5)
                    }
                    let marker = CGRect(x: loc.x - 4, y: loc.y - 4, width: 8, height: 8)
                    context.fill(hoveredHandle.role.isSplineControl ? Path(marker) : Path(ellipseIn: marker), with: .color(style.linear))
                }
            }
            if let inference, let target = inference.target {
                drawSnapMarker(target, at: inference.point, context: context)
            }
            if tools.tool == .point, let point = guidePoint, hoveredHandle?.role != .point {
                SketchCanvasDraw.standalonePoint(plane.screen(point), color: style.count, emphasized: false, style: style, in: context)
            }
            if !guidePoints.isEmpty {
                context.stroke(guidePath(guidePoints, guidePoint: guidePoint, primitiveAim: primitiveAim),
                               with: .color(style.count), style: StrokeStyle(lineWidth: 1, dash: [4]))
                for point in guidePoints {
                    let p = plane.screen(point)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(style.count))
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func drawSnapMarker(_ target: SketchDrawingTarget, at point: Point2, context: GraphicsContext) {
        let p = plane.screen(point)
        let marker: Path
        switch target {
        case .point: return
        case .midpoint:
            marker = Path {
                $0.addLines([CGPoint(x: p.x, y: p.y - 7), CGPoint(x: p.x + 7, y: p.y + 5), CGPoint(x: p.x - 7, y: p.y + 5)])
                $0.closeSubpath()
            }
            context.fill(marker, with: .color(style.paper))
        case .intersection:
            marker = Path {
                $0.move(to: CGPoint(x: p.x - 6, y: p.y - 6)); $0.addLine(to: CGPoint(x: p.x + 6, y: p.y + 6))
                $0.move(to: CGPoint(x: p.x - 6, y: p.y + 6)); $0.addLine(to: CGPoint(x: p.x + 6, y: p.y - 6))
            }
        case .tangent: marker = Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
        case .alignment:
            guard let start = tools.drawingPreviewGuides(in: session.draft).first else { return }
            context.stroke(Path { $0.addLines([plane.screen(start), p]) },
                           with: .color(style.linear), style: StrokeStyle(lineWidth: 1.5, dash: [2, 5]))
            return
        case .grid: marker = Path(CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
        }
        context.stroke(marker, with: .color(style.linear), lineWidth: 1.5)
    }

    private func guidePath(_ guidePoints: [Point2], guidePoint: Point2?, primitiveAim: Point2?) -> Path {
        var points = guidePoints
        if tools.tool == .spline, points.count == 4 {
            return plane.path(for: .spline(start: points[0], control1: points[1], control2: points[2], end: points[3]))
        }
        guard let anchor = points.first else { return Path() }
        let size = if tools.canEnterPrimitiveSize, tools.hasPrimitiveSizeInput {
            try? tools.primitiveSize(unit: document.unit, parameters: document.parameterValues)
        } else { nil as SketchTools.PrimitiveSize? }
        switch tools.tool {
        case .rectangle:
            if let size, let height = size.height {
                return Path(plane.screenRect(.init(minimum: anchor, maximum: SketchTools.rectangleOpposite(from: anchor, toward: primitiveAim, width: size.width.value, height: height.value))))
            }
            if let guidePoint { return Path(plane.screenRect(.init(minimum: anchor, maximum: guidePoint))) }
        case .circle:
            if let radius = size.map({ $0.width.value / 2 }) ?? guidePoint.map({ simd_distance(anchor, $0) }) {
                return plane.path(for: .circle(center: anchor, radius: radius))
            }
        case .slot:
            if points.count == 2 {
                let second = points[1], delta = second - anchor, distance = simd_length(delta)
                if distance > 0, let radius = size.map({ $0.width.value / 2 })
                    ?? guidePoint.map({ SketchTools.slotRadius(at: $0, first: anchor, second: second) }) {
                    let end = size?.height.map { anchor + $0.value * delta / distance } ?? second
                    let line = Path { $0.addLines([anchor, end].map(plane.screen)) }
                    return radius > 0 ? line.strokedPath(StrokeStyle(lineWidth: 2 * radius * plane.scale, lineCap: .round)) : line
                }
            } else if let guidePoint { points.append(guidePoint) }
        default: break
        }
        guard let guidePoint else { return Path { $0.addLines(points.map(plane.screen)) } }
        switch tools.tool {
        case .point: return Path()
        case .select, .trim, .extend, .translate, .deform: points = [anchor, guidePoint]
        case .line: if !tools.placingCurveSpan { points = [anchor, guidePoint] }
        case .rectangle, .circle, .slot: break
        case .arc:
            if tools.usesTangentArcJoin { return tools.tangentArcPreview(to: guidePoint, in: session.draft).map(plane.path) ?? Path() }
            if points.count == 2, let arc = try? Curve.through(anchor, points[1], guidePoint),
               arc.isValid(in: session.draft.coordinateSpace) { return plane.path(for: arc) }
            points.append(guidePoint)
        case .spline:
            if points.count == 3 { return plane.path(for: .spline(start: anchor, control1: points[1], control2: points[2], end: guidePoint)) }
            points.append(guidePoint)
        }
        return Path { $0.addLines(points.map(plane.screen)) }
    }
}

private struct SketchDirectTransformStatusView: View {
    let interaction: SketchHoverState
    let document: SceneDocument
    let tools: SketchTools
    let style: WorkspaceStyle

    var body: some View {
        if document.isWorking {
            ProgressView("Checking Sketch…").controlSize(.small)
        } else if let error = interaction.directDrag?.diagnostic ?? document.error {
            Text(error).foregroundStyle(style.invalid)
        } else if let drag = interaction.directDrag, drag.edit != nil {
            Text("Proposed shape · original dashed").foregroundStyle(style.linear)
            if let target = drag.edit?.draft.point(drag.gesture.anchor) {
                Text(target.formattedCoordinates(in: document.unit)).monospacedDigit().foregroundStyle(style.secondary)
            }
        } else {
            Text(tools.tool.prompts[0]).foregroundStyle(style.ink)
        }
    }
}

private struct SketchSnapStatusView: View {
    let interaction: SketchHoverState
    let tools: SketchTools
    let session: SketchSession
    let style: WorkspaceStyle

    var body: some View {
        if interaction.snapBypassed || interaction.directDrag?.snapBypassed == true {
            Text("Snaps off while holding Option").foregroundStyle(style.secondary)
        } else if let inference = interaction.inference {
            if let target = inference.target { Text(snapTitle(target)).foregroundStyle(style.linear) }
            if inference.skippedDenseCurves {
                Text("Zoom in for intersections and tangents").foregroundStyle(style.secondary)
            }
        }
    }

    private func snapTitle(_ target: SketchDrawingTarget) -> String {
        switch target {
        case .point(let reference):
            if tools.tool == .line, tools.keepsLineSnapConstraints,
               reference.entityId.map(session.projectedEntities.contains) != true { return "Point · will add coincidence" }
            return reference.role == .center ? "Center" : "Point"
        case .midpoint: return "Midpoint"
        case .intersection: return "Intersection"
        case .tangent: return "Tangent"
        case .alignment(let axis): return tools.keepsLineSnapConstraints ? "\(axis.title) · will constrain" : axis.title
        case .grid: return "Grid"
        }
    }
}

private struct SketchToolPromptView: View {
    let interaction: SketchHoverState
    let tools: SketchTools
    let session: SketchSession
    let style: WorkspaceStyle

    var body: some View {
        let trim = tools.pendingTrim ?? interaction.trim.flatMap { $0.draft == session.draft ? $0.span : nil }
        let prompt = trim.flatMap { $0.releasedConstraints.isEmpty ? SketchCanvasDraw.retainedTrimMessage($0) : "Click to review the affected constraints." }
            ?? tools.tool.prompts[min(tools.guides.count, tools.tool.prompts.count - 1)]
        Text(prompt).foregroundStyle(style.ink).allowsHitTesting(false)
    }
}

struct Paper {
    static let pointHitRadius: CGFloat = 8

    struct Bounds: Equatable {
        let minimum: Point2, maximum: Point2

        init(minimum: Point2, maximum: Point2) { self.minimum = minimum; self.maximum = maximum }

        init?(draft: SketchDraft, selection: [SketchRef]? = nil) {
            var points: [Point2]
            if let selection {
                let curves = Set(selection.filter { $0.role == .entity }.compactMap(\.entityId))
                points = draft.entities.filter { curves.contains($0.id) }.flatMap { Self.extrema(of: $0.curve) }
                points += selection.filter { $0.role != .entity }.compactMap(draft.point)
            } else {
                points = draft.entities.flatMap { Self.extrema(of: $0.curve) }
            }
            guard let first = points.first else { return nil }
            self.init(minimum: points.reduce(first, simd_min), maximum: points.reduce(first, simd_max))
        }

        private static func extrema(of curve: Curve) -> [Point2] {
            switch curve {
            case .point(let position): return [position]
            case .line(let first, let second): return [first, second]
            case .circle(let center, let radius): return [center - Point2(repeating: radius), center + Point2(repeating: radius)]
            case .arc(let center, let radius, let start, let sweep):
                var angles = [start, start + sweep]
                for angle in [0, Double.pi / 2, .pi, 3 * .pi / 2] where Curve.positiveAngle(sweep > 0 ? angle - start : start - angle) <= abs(sweep) {
                    angles.append(angle)
                }
                return angles.map { center + radius * Point2(cos($0), sin($0)) }
            case .spline(let start, let control1, let control2, let end): return [start, control1, control2, end]
            }
        }
    }

    enum Framing: Equatable {
        case manual(center: Point2, zoom: Double)
        case fitted(Bounds)

        static let initial = Self.manual(center: Point2(30, 20), zoom: 1)

        func paper(in size: CGSize) -> Paper {
            switch self {
            case .manual(let center, let zoom): return Paper(size: size, center: center, zoom: zoom)
            case .fitted(let bounds):
                // Leave room around the outline for handles, dimensions, and canvas controls.
                let horizontalInset = min(52, size.width / 5), verticalInset = min(56, size.height / 5)
                let span = bounds.maximum - bounds.minimum
                let widthScale = max(1, size.width - 2 * horizontalInset) / max(0.001, span.x)
                let heightScale = max(1, size.height - 2 * verticalInset) / max(0.001, span.y)
                let baseScale = max(1, min(size.width, size.height)) / 90
                return Paper(size: size, center: (bounds.minimum + bounds.maximum) / 2,
                             zoom: Paper.clampedZoom(min(widthScale, heightScale) / baseScale))
            }
        }
    }

    struct SelectionHit { let reference: SketchRef; let point: Point2? }
    struct SnapHit { let anchor: SketchSnap; let point: Point2 }
    struct CurveHit { let id: CADID; let distance: Double; let point: Point2 }

    struct PointDrag {
        let id = UUID()
        let reference: SketchRef
        let grabOffset: Point2
        func target(at location: CGPoint, in paper: Paper) -> Point2 { paper.world(location) + grabOffset }
    }

    let size: CGSize, center: Point2, zoom: Double
    var scale: Double { max(1, min(size.width, size.height)) / 90 * zoom }
    func screen(_ p: Point2) -> CGPoint {
        CGPoint(x: size.width / 2 + (p.x - center.x) * scale, y: size.height / 2 - (p.y - center.y) * scale)
    }
    func world(_ p: CGPoint) -> Point2 {
        center + Point2((p.x - size.width / 2) / scale, (size.height / 2 - p.y) / scale)
    }

    func screenRect(_ bounds: Bounds) -> CGRect {
        let a = screen(bounds.minimum), b = screen(bounds.maximum)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    func framingToReveal(_ bounds: Bounds) -> Framing? {
        guard size.width > 0, size.height > 0 else { return nil }
        // Include the drawn stroke so an on-screen line still counts when its bounds have zero width or height.
        let strokeBounds = screenRect(bounds).insetBy(dx: -5, dy: -5)
        return CGRect(origin: .zero, size: size).intersects(strokeBounds) ? nil : .fitted(bounds)
    }

    func pointHits(_ handles: [(SketchRef, Point2)], at cursor: CGPoint, preferOrigin: Bool) -> [(SketchRef, Point2)] {
        let visible = CGRect(origin: .zero, size: size)
        return handles.compactMap { handle -> (ref: SketchRef, point: Point2, distance: CGFloat)? in
            let point = screen(handle.1)
            guard visible.contains(point) else { return nil }
            let distance = hypot(point.x - cursor.x, point.y - cursor.y)
            return distance <= Self.pointHitRadius ? (handle.0, handle.1, distance) : nil
        }.sorted {
            $0.distance != $1.distance ? $0.distance < $1.distance : Self.pointPrecedes($0.ref, $1.ref, preferOrigin: preferOrigin)
        }.map { ($0.ref, $0.point) }
    }

    func extensionEndpoint(at location: CGPoint, handles: [(SketchRef, Point2)], sources: Set<CADID>,
                           selected: SketchRef?) throws -> SketchRef {
        let endpoints = handles.filter { ref, _ in
            (ref.role == .start || ref.role == .end) && ref.entityId.map(sources.contains) == true
        }
        let hits = pointHits(endpoints, at: location, preferOrigin: false)
        guard let nearest = hits.first else { throw SketchError.invalid("Click the endpoint of an editable line or arc to extend.") }
        func distance(_ position: Point2) -> CGFloat {
            let point = screen(position)
            return hypot(point.x - location.x, point.y - location.y)
        }
        let limit = distance(nearest.1) + 1
        let tied = hits.prefix { distance($0.1) <= limit }
        if let selected, tied.contains(where: { $0.0 == selected }) { return selected }
        guard tied.count == 1 else { throw SketchError.invalid("Several endpoints are here. Select the intended endpoint in Entities.") }
        return nearest.0
    }

    func drawingSnap(at cursor: CGPoint, handles: [(SketchRef, Point2)], entities: [SketchEntity],
                     preferExistingPoint: Bool = false) -> SnapHit? {
        var best = pointHits(handles, at: cursor, preferOrigin: !preferExistingPoint).first.map { SnapHit(anchor: .point($0.0), point: $0.1) }
        func distance(to p: CGPoint) -> CGFloat { hypot(p.x - cursor.x, p.y - cursor.y) }
        var bestDistance = best.map { distance(to: screen($0.point)) } ?? .infinity
        let visible = CGRect(origin: .zero, size: size)
        for entity in entities {
            guard let midpoint = entity.curve.lineMidpoint else { continue }
            let position = screen(midpoint), separation = distance(to: position)
            if visible.contains(position), separation <= Self.pointHitRadius, separation < bestDistance {
                best = SnapHit(anchor: .midpoint(entity.id), point: midpoint); bestDistance = separation
            }
        }
        return best
    }

    func closestCurve(at location: CGPoint, entities: [SketchEntity]) -> CurveHit? {
        curveHits(at: location, entities: entities).min { $0.distance < $1.distance }
    }

    private func curveHits(at location: CGPoint, entities: [SketchEntity]) -> [CurveHit] {
        let viewport = CGRect(origin: .zero, size: size)
        guard viewport.contains(location) else { return [] }
        let cursor = world(location), radius = Self.pointHitRadius
        let interior = viewport.insetBy(dx: radius, dy: radius)
        // Only a pick search that reaches the edge of the canvas needs clipping.
        let visible: SketchSelectionBox? = interior.contains(location) && size.width > 2 * radius && size.height > 2 * radius
            ? nil : SketchSelectionBox(minimum: world(.zero), maximum: world(CGPoint(x: size.width, y: size.height)))
        let deviation = 0.25 / scale
        return entities.compactMap { entity in
            guard entity.curve.isProfileEdge else { return nil }
            let point: Point2, distance: Double
            if let visible {
                guard let clipped = visible.closestVisiblePoint(on: entity.curve, to: cursor, splineDeviation: deviation) else { return nil }
                point = clipped
                distance = simd_distance(cursor, point) * scale
            } else {
                point = cursor
                distance = entity.curve.distance(to: cursor, splineDeviation: deviation) * scale
            }
            return distance <= radius ? CurveHit(id: entity.id, distance: distance, point: point) : nil
        }
    }

    func selectionHit(at location: CGPoint, handles: [(SketchRef, Point2)], entities: [SketchEntity],
                      preferredPoint: SketchRef? = nil) -> SelectionHit? {
        let cursor = world(location), points = pointHits(handles, at: location, preferOrigin: false)
        let curves = curveHits(at: location, entities: entities)
        let nearestPoint = points.first.map { simd_distance($0.1, cursor) * scale } ?? .infinity
        let tieLimit = min(nearestPoint, curves.map(\.distance).min() ?? .infinity) + 1
        let tiedPoints = points.lazy.filter { simd_distance($0.1, cursor) * scale <= tieLimit }
        if let point = tiedPoints.min(by: {
            Self.pointPrecedes($0.0, $1.0, preferOrigin: false)
        }) {
            if let preferredPoint, point.0 != .origin,
               let preferred = tiedPoints.first(where: { $0.0 == preferredPoint && simd_distance($0.1, point.1) * scale <= 1 }) {
                return SelectionHit(reference: preferred.0, point: preferred.1)
            }
            return SelectionHit(reference: point.0, point: point.1)
        }
        return curves.first { $0.distance <= tieLimit }.map { SelectionHit(reference: SketchRef($0.id, .entity), point: nil) }
    }

    func pointDrag(at location: CGPoint, handles: [(SketchRef, Point2)], entities: [SketchEntity],
                   selectedPoint: SketchRef? = nil, lockedCurves: Set<CADID> = []) -> PointDrag? {
        guard let hit = selectionHit(at: location, handles: handles, entities: entities, preferredPoint: selectedPoint),
              let entity = hit.reference.entityId, !lockedCurves.contains(entity), let point = hit.point else { return nil }
        return PointDrag(reference: hit.reference, grabOffset: point - world(location))
    }

    func directPointDrag(at location: CGPoint, handles: [(SketchRef, Point2)], preferred: SketchRef?) -> PointDrag? {
        let hits = pointHits(handles.filter { $0.0.entityId != nil }, at: location, preferOrigin: false)
        guard let nearest = hits.first else { return nil }
        let hit = hits.first { $0.0 == preferred && simd_distance($0.1, nearest.1) * scale <= 1 } ?? nearest
        return PointDrag(reference: hit.0, grabOffset: hit.1 - world(location))
    }

    private static func pointPrecedes(_ first: SketchRef, _ second: SketchRef, preferOrigin: Bool) -> Bool {
        if (first == .origin) != (second == .origin) { return preferOrigin ? first == .origin : second == .origin }
        if (first.role == .point) != (second.role == .point) { return first.role == .point }
        if first.entityId != second.entityId { return (first.entityId?.description ?? "") < (second.entityId?.description ?? "") }
        return first.role.rawValue < second.role.rawValue
    }

    static func clampedZoom(_ value: Double) -> Double { min(65_000, max(0.00001, value)) }
    func panned(by delta: CGSize) -> Paper { Paper(size: size, center: center + Point2(-delta.width, delta.height) / scale, zoom: zoom) }

    func magnified(by factor: Double, around anchor: CGPoint) -> Paper {
        let changed = Paper(size: size, center: center, zoom: Self.clampedZoom(zoom * factor))
        return Paper(size: size, center: center + world(anchor) - changed.world(anchor), zoom: changed.zoom)
    }

    func path(for curve: Curve) -> Path {
        if case .spline(let start, let c1, let c2, let end) = curve {
            return Path { $0.move(to: screen(start)); $0.addCurve(to: screen(end), control1: screen(c1), control2: screen(c2)) }
        }
        return Path { path in
            for span in curveSpans(for: curve) {
                guard let first = span.first else { continue }
                path.move(to: first)
                for point in span.dropFirst() { path.addLine(to: point) }
            }
        }
    }

    func curveSpans(for curve: Curve) -> [[CGPoint]] {
        let center: Point2, radius: Double, start: Double, sweep: Double
        switch curve {
        case .point: return []
        case .line(let a, let b): return [[screen(a), screen(b)]]
        case .circle(let c, let r): (center, radius, start, sweep) = (c, r, 0, 2 * .pi)
        case .arc(let c, let r, let a, let s): (center, radius, start, sweep) = (c, r, a, s)
        case .spline: return curve.splinePoints(maximumDeviation: 0.25 / scale).map { [$0.map(screen)] } ?? []
        }
        let origin = screen(center), projectedRadius = radius * scale, length = abs(sweep)
        guard projectedRadius > 0, projectedRadius.isFinite, length > 0, length.isFinite else { return [] }
        let direction = sweep > 0 ? 1.0 : -1.0, visible = CGRect(origin: .zero, size: size).insetBy(dx: -3, dy: -3)
        func point(at progress: Double) -> CGPoint {
            let angle = start + direction * progress
            return CGPoint(x: origin.x + projectedRadius * cos(angle), y: origin.y - projectedRadius * sin(angle))
        }
        // Clip the analytic curve first so close inspection never samples an entire offscreen circle.
        var stops = [0.0, length]
        func addStop(at angle: Double) {
            let progress = Curve.positiveAngle(direction * (angle - start))
            if progress > 0, progress < length { stops.append(progress) }
        }
        for edge in [visible.minX, visible.maxX] {
            let cosine = (edge - origin.x) / projectedRadius
            if (-1...1).contains(cosine) { let angle = acos(cosine); addStop(at: angle); addStop(at: -angle) }
        }
        for edge in [visible.minY, visible.maxY] {
            let sine = (origin.y - edge) / projectedRadius
            if (-1...1).contains(sine) { let angle = asin(sine); addStop(at: angle); addStop(at: .pi - angle) }
        }
        stops.sort()
        var runs: [ClosedRange<Double>] = []
        for (lower, upper) in zip(stops, stops.dropFirst()) where upper > lower {
            guard visible.contains(point(at: (lower + upper) / 2)) else { continue }
            if let last = runs.last, last.upperBound == lower { runs[runs.count - 1] = last.lowerBound...upper }
            else { runs.append(lower...upper) }
        }
        // Sagitta = 2R sin²(step/4), evaluated without subtracting nearly equal numbers.
        let step = min(.pi / 2, 4 * asin(sqrt(min(1, 0.25 / (2 * projectedRadius)))))
        return runs.map { run in
            let extent = run.upperBound - run.lowerBound, segments = max(1, Int(ceil(extent / step)))
            return (0...segments).map { point(at: run.lowerBound + extent * Double($0) / Double(segments)) }
        }
    }
}

private extension Dictionary where Key == SketchDimensionField, Value == ParameterFormula {
    mutating func linkPoint(_ id: CADID, x: SketchDimensionInput, y: SketchDimensionInput) {
        self[.coordinate(id, 0)] = x.formula
        self[.coordinate(id, 1)] = y.formula
    }
}

extension SceneDocument {
    enum PolygonDirection {
        case preset(SketchDraft.PolygonOrientation), vertexAngle(SketchDimensionInput)
    }

    func addRegularPolygon(centerX: SketchDimensionInput, centerY: SketchDimensionInput,
                            radius: SketchDimensionInput, sides: Int, direction: PolygonDirection) {
        editSketchWithFormulas(selectAddedProfile: true) { draft, formulas in
            let center = Point2(centerX.value, centerY.value)
            let dims: SketchDraft.PolygonDimensions
            switch direction {
            case .preset(let orientation):
                dims = try draft.positionedRegularPolygon(center: center, radius: radius.value, sides: sides, orientation: orientation)
            case .vertexAngle(let angle):
                dims = try draft.positionedRegularPolygon(center: center, radius: radius.value, sides: sides, angle: angle.value)
                if let id = dims.angle { formulas[.scalar(id)] = angle.formula }
            }
            formulas.linkPoint(dims.anchor, x: centerX, y: centerY)
            formulas[.scalar(dims.radius)] = radius.formula
        }
    }

    func addDimensionedRectangle(anchorX: SketchDimensionInput, anchorY: SketchDimensionInput,
                                 placement: SketchDraft.RectanglePlacement, width: SketchDimensionInput,
                                 height: SketchDimensionInput, angle: SketchDimensionInput? = nil) {
        editSketchWithFormulas(selectAddedProfile: angle != nil) { draft, formulas in
            let dims = try draft.positionedRectangle(anchor: Point2(anchorX.value, anchorY.value), placement: placement,
                                                     width: width.value, height: height.value, angle: angle?.value)
            formulas.linkPoint(dims.anchor, x: anchorX, y: anchorY)
            formulas[.scalar(dims.width)] = width.formula
            formulas[.scalar(dims.height)] = height.formula
            if let id = dims.angle { formulas[.scalar(id)] = angle?.formula }
        }
    }

    func addDimensionedRoundedRectangle(anchorX: SketchDimensionInput, anchorY: SketchDimensionInput,
                                        placement: SketchDraft.RectanglePlacement, width: SketchDimensionInput,
                                        height: SketchDimensionInput, radius: SketchDimensionInput,
                                        angle: SketchDimensionInput? = nil) {
        editSketchWithFormulas(selectAddedProfile: true) { draft, formulas in
            let dims = try draft.positionedRoundedRectangle(anchor: Point2(anchorX.value, anchorY.value), placement: placement,
                                                            width: width.value, height: height.value, radius: radius.value,
                                                            angle: angle?.value)
            formulas.linkPoint(dims.anchor, x: anchorX, y: anchorY)
            formulas[.scalar(dims.width)] = width.formula
            formulas[.scalar(dims.height)] = height.formula
            formulas[.scalar(dims.radius)] = radius.formula
            if let id = dims.angle { formulas[.scalar(id)] = angle?.formula }
        }
    }

    func addDogbonePocket(anchorX: SketchDimensionInput, anchorY: SketchDimensionInput,
                          placement: SketchDraft.RectanglePlacement, width: SketchDimensionInput,
                          height: SketchDimensionInput, cutterDiameter: SketchDimensionInput,
                          tBoneAxis: SketchDraft.SlotAxis? = nil) {
        editSketchWithFormulas(selectAddedProfile: true) { draft, formulas in
            let radius = try cutterDiameter.asRadius()
            let anchor = Point2(anchorX.value, anchorY.value)
            let dims = if let tBoneAxis {
                try draft.positionedTBoneRectangle(anchor: anchor, placement: placement, width: width.value,
                                                    height: height.value, radius: radius.value, axis: tBoneAxis)
            } else {
                try draft.positionedDogboneRectangle(anchor: anchor, placement: placement, width: width.value,
                                                     height: height.value, radius: radius.value)
            }
            formulas.linkPoint(dims.anchor, x: anchorX, y: anchorY)
            formulas[.scalar(dims.width)] = width.formula
            formulas[.scalar(dims.height)] = height.formula
            formulas[.scalar(dims.radius)] = radius.formula
        }
    }

    func addDimensionedSplinedShaft(centerX: SketchDimensionInput, centerY: SketchDimensionInput,
                                    rootRadius: SketchDimensionInput, tipRadius: SketchDimensionInput,
                                    width: SketchDimensionInput, teeth: Int, angle: SketchDimensionInput? = nil) {
        editSketchWithFormulas(selectAddedProfile: true) { draft, formulas in
            let dims = try draft.positionedSplinedShaft(center: Point2(centerX.value, centerY.value),
                                                        rootRadius: rootRadius.value, tipRadius: tipRadius.value,
                                                        width: width.value, teeth: teeth, angle: angle?.value)
            formulas.linkPoint(dims.anchor, x: centerX, y: centerY)
            formulas[.scalar(dims.rootRadius)] = rootRadius.formula
            formulas[.scalar(dims.tipRadius)] = tipRadius.formula
            formulas[.scalar(dims.width)] = width.formula
            if let id = dims.angle { formulas[.scalar(id)] = angle?.formula }
        }
    }

    func addDimensionedKeyhole(centerX: SketchDimensionInput, centerY: SketchDimensionInput,
                               diameter: SketchDimensionInput, width: SketchDimensionInput,
                               centerDistance: SketchDimensionInput, side: SketchDraft.ShaftFlat = .top) {
        editSketchWithFormulas(selectAddedProfile: true) { draft, formulas in
            let radius = try diameter.asRadius()
            let dims = try draft.positionedKeyhole(center: Point2(centerX.value, centerY.value), radius: radius.value,
                                                   width: width.value, centerDistance: centerDistance.value, side: side)
            formulas.linkPoint(dims.anchor, x: centerX, y: centerY)
            formulas[.scalar(dims.radius)] = radius.formula
            formulas[.scalar(dims.width)] = width.formula
            formulas[.scalar(dims.centerDistance)] = centerDistance.formula
        }
    }

    func addDimensionedBelt(centerX: SketchDimensionInput, centerY: SketchDimensionInput,
                            firstDiameter: SketchDimensionInput, secondDiameter: SketchDimensionInput,
                            centerDistance: SketchDimensionInput, side: SketchDraft.ShaftFlat = .right) {
        editSketchWithFormulas(selectAddedProfile: true) { draft, formulas in
            let first = try firstDiameter.asRadius(), second = try secondDiameter.asRadius()
            let dims = try draft.positionedBelt(center: Point2(centerX.value, centerY.value), firstRadius: first.value,
                                                secondRadius: second.value, centerDistance: centerDistance.value, side: side)
            formulas.linkPoint(dims.anchor, x: centerX, y: centerY)
            formulas[.scalar(dims.firstRadius)] = first.formula
            formulas[.scalar(dims.secondRadius)] = second.formula
            formulas[.scalar(dims.centerDistance)] = centerDistance.formula
        }
    }

    func addDimensionedKeyway(centerX: SketchDimensionInput, centerY: SketchDimensionInput,
                              diameter: SketchDimensionInput, width: SketchDimensionInput,
                              offset: SketchDimensionInput, side: SketchDraft.ShaftFlat = .top,
                              angle: SketchDimensionInput? = nil) {
        editSketchWithFormulas(selectAddedProfile: true) { draft, formulas in
            let radius = try diameter.asRadius(), center = Point2(centerX.value, centerY.value)
            let dims: SketchDraft.KeywayDimensions
            if let angle {
                dims = try draft.positionedKeyway(center: center, radius: radius.value, width: width.value,
                                                  offset: offset.value, angle: angle.value)
                if let id = dims.angle { formulas[.scalar(id)] = angle.formula }
            } else {
                dims = try draft.positionedKeyway(center: center, radius: radius.value, width: width.value,
                                                  offset: offset.value, side: side)
            }
            formulas.linkPoint(dims.anchor, x: centerX, y: centerY)
            formulas[.scalar(dims.radius)] = radius.formula
            formulas[.scalar(dims.width)] = width.formula
            formulas[.scalar(dims.offset)] = offset.formula
        }
    }

    func addDimensionedShaft(centerX: SketchDimensionInput, centerY: SketchDimensionInput,
                             diameter: SketchDimensionInput, flatOffset: SketchDimensionInput,
                             flat: SketchDraft.ShaftFlat, doubleFlat: Bool = false) {
        editSketchWithFormulas(selectAddedProfile: true) { draft, formulas in
            let radius = try diameter.asRadius()
            let dims = try draft.positionedShaft(center: Point2(centerX.value, centerY.value), radius: radius.value,
                                                 flatOffset: flatOffset.value, flat: flat, doubleFlat: doubleFlat)
            formulas.linkPoint(dims.anchor, x: centerX, y: centerY)
            formulas[.scalar(dims.radius)] = radius.formula
            formulas[.scalar(dims.flatOffset)] = flatOffset.formula
        }
    }

    func addDimensionedArc(centerX: SketchDimensionInput, centerY: SketchDimensionInput,
                           radius: SketchDimensionInput, startAngle: SketchDimensionInput, sweep: SketchDimensionInput) {
        editSketchWithFormulas(selectAddedProfile: true) { draft, formulas in
            let dims = try draft.positionedArc(center: Point2(centerX.value, centerY.value), radius: radius.value,
                                               startAngle: startAngle.value, sweep: sweep.value)
            formulas.linkPoint(dims.anchor, x: centerX, y: centerY)
            formulas[.scalar(dims.radius)] = radius.formula
            formulas[.scalar(dims.startAngle)] = startAngle.formula
            formulas[.scalar(dims.sweep)] = sweep.formula
        }
    }

    func addDimensionedArcSlot(centerX: SketchDimensionInput, centerY: SketchDimensionInput,
                               pathRadius: SketchDimensionInput, width: SketchDimensionInput,
                               startAngle: SketchDimensionInput, sweep: SketchDimensionInput) {
        editSketchWithFormulas(selectAddedProfile: true) { draft, formulas in
            let radius = try width.asRadius()
            let dims = try draft.positionedArcSlot(center: Point2(centerX.value, centerY.value), pathRadius: pathRadius.value,
                                                   radius: radius.value, startAngle: startAngle.value, sweep: sweep.value)
            formulas.linkPoint(dims.anchor, x: centerX, y: centerY)
            formulas[.scalar(dims.pathRadius)] = pathRadius.formula
            formulas[.scalar(dims.radius)] = radius.formula
            formulas[.scalar(dims.startAngle)] = startAngle.formula
            formulas[.scalar(dims.sweep)] = sweep.formula
        }
    }
}

private extension Set {
    subscript(includes element: Element) -> Bool {
        get { contains(element) }
        set {
            if newValue { insert(element) } else { remove(element) }
        }
    }
}

@MainActor
private final class SketchDimensionLabelCache {
    typealias Labels = (belts: [SketchDraft.BeltDimensions], titles: [CADID: String])
    private var draft: SketchDraft?, cached: Labels = ([], [:])

    func labels(for current: SketchDraft, compute: () -> Labels) -> Labels {
        if draft != current { cached = compute(); draft = current }
        return cached
    }
}

struct SketchInspector: View {
    enum Input: Hashable {
        case rectangleX, rectangleY, width, height, rectangleAngle
        case centeredDiameter, centerX, centerY, positionedDiameter
        case slotX, slotY, slotDistance, slotWidth, slotAngle
        case keyholeX, keyholeY, keyholeDiameter, keyholeWidth, keyholeDistance
        case beltX, beltY, beltFirstDiameter, beltSecondDiameter, beltDistance
        case arcX, arcY, arcRadius, arcStart, arcSweep
        case arcSlotX, arcSlotY, arcSlotRadius, arcSlotWidth, arcSlotStart, arcSlotSweep
        case shaftX, shaftY, shaftDiameter, shaftOffset
        case keywayX, keywayY, keywayDiameter, keywayWidth, keywayOffset, keywayAngle
        case splinedX, splinedY, splinedRoot, splinedTip, splinedWidth, splinedAngle
        case polygonX, polygonY, polygonDiameter, polygonAngle
        case roundedX, roundedY, roundedWidth, roundedHeight, roundedRadius, roundedAngle
        case dogboneX, dogboneY, dogboneWidth, dogboneHeight, dogboneCutter
    }
    enum SplineOrientation: String, CaseIterable {
        case toothRight = "Tooth Right", toothAngle = "Tooth Angle"
    }
    enum PolygonOrientation: String, CaseIterable {
        case flatBottom = "Flat Bottom", vertexRight = "Vertex Right", vertexAngle = "Vertex Angle"
    }
    enum PolygonSize: String, CaseIterable {
        case inscribed = "Inscribed diameter", circumscribed = "Circumscribed diameter"
        func diameterFactor(sides: Int) -> Double { self == .inscribed ? 2 * cos(.pi / Double(sides)) : 2 }
    }
    enum SlotDirection: String, CaseIterable {
        case horizontal = "Horizontal", vertical = "Vertical", atAngle = "At Angle"
    }
    private struct InputIssue: LocalizedError {
        let field: Input, message: String
        var errorDescription: String? { message }
    }

    private struct PointCoordinateRequest: Identifiable {
        let reference: SketchRef
        let position: Point2
        var id: SketchRef { reference }
    }

    struct PrecisionInputs {
        private let unit: LengthUnit
        private var edits: [Input: String] = [:]
        var rectanglePlacement, roundedPlacement, dogbonePlacement: SketchDraft.RectanglePlacement
        var rectangleAngled = false, roundedAngled = false
        var slotDirection = SlotDirection.horizontal
        var keyholeSide = SketchDraft.ShaftFlat.top
        var beltSide = SketchDraft.ShaftFlat.right
        var shaftFlat = SketchDraft.ShaftFlat.top, shaftDouble = false
        var keywaySide: SketchDraft.ShaftFlat? = .top
        var splinedTeeth = 8, splinedOrientation = SplineOrientation.toothRight
        var polygonSides = 6, polygonOrientation = PolygonOrientation.flatBottom, polygonSize = PolygonSize.inscribed
        var tBoneAxis: SketchDraft.SlotAxis?

        var shaftDirection: SketchDraft.ShaftFlat {
            guard shaftDouble else { return shaftFlat }
            return shaftFlat == .top || shaftFlat == .bottom ? .top : .right
        }

        init(unit: LengthUnit, defaultPlacement: SketchDraft.RectanglePlacement) {
            self.unit = unit
            rectanglePlacement = defaultPlacement
            roundedPlacement = defaultPlacement
            dogbonePlacement = defaultPlacement
        }

        // Only format defaults for fields the inspector actually displays.
        subscript(field: Input) -> String {
            get {
                if let edit = edits[field] { return edit }
                switch field {
                case .rectangleX, .rectangleY, .keyholeX, .keyholeY, .beltX, .beltY,
                     .arcX, .arcY, .arcSlotX, .arcSlotY, .shaftX, .shaftY,
                     .keywayX, .keywayY, .splinedX, .splinedY, .polygonX, .polygonY,
                     .roundedX, .roundedY, .dogboneX, .dogboneY:
                    return "0"
                case .rectangleAngle, .arcStart, .arcSlotStart, .keywayAngle, .roundedAngle: return "30"
                case .slotAngle: return "45"
                case .arcSweep: return "270"
                case .arcSlotSweep: return "90"
                case .splinedAngle, .polygonAngle: return "15"
                case .slotX, .centeredDiameter, .centerX, .centerY: return Dimensions.format(10, unit: unit)
                case .slotY, .shaftDiameter, .keywayDiameter: return Dimensions.format(20, unit: unit)
                case .slotDistance: return Dimensions.format(25, unit: unit)
                case .slotWidth, .arcSlotWidth: return Dimensions.format(8, unit: unit)
                case .keyholeDiameter, .splinedRoot: return Dimensions.format(12, unit: unit)
                case .keyholeWidth, .keywayWidth, .roundedRadius, .dogboneCutter, .positionedDiameter: return Dimensions.format(6, unit: unit)
                case .keyholeDistance, .splinedTip: return Dimensions.format(15, unit: unit)
                case .beltFirstDiameter, .roundedHeight, .height: return Dimensions.format(40, unit: unit)
                case .beltSecondDiameter, .arcRadius, .arcSlotRadius, .polygonDiameter: return Dimensions.format(24, unit: unit)
                case .beltDistance, .roundedWidth, .width: return Dimensions.format(60, unit: unit)
                case .shaftOffset, .keywayOffset: return Dimensions.format(7, unit: unit)
                case .splinedWidth: return Dimensions.format(4, unit: unit)
                case .dogboneWidth: return Dimensions.format(30, unit: unit)
                case .dogboneHeight: return Dimensions.format(16, unit: unit)
                }
            }
            set { edits[field] = newValue }
        }
    }

    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let session: SketchSession
    let planeOffsetFocus: UUID?
    @State private var inputs: PrecisionInputs
    @State private var labelCache = SketchDimensionLabelCache()
    @State private var expandedInputs: Set<SketchTools.PrecisionInput> = []
    @State private var inputIssue: InputIssue?
    @State private var dimensionDrafts: [CADID: SketchDimensionDraft] = [:]
    @State private var dimensionFailure: SketchDimensionDraft.Failure?
    @State private var expandedPoints: Set<CADID> = []
    @State private var pointCoordinateRequest: PointCoordinateRequest?
    @State private var pendingPointConstraint: CADID?
    @State private var constraintsExpanded = false
    @State private var planeOffsetDraft: String?
    @State private var planeOffsetIssue: String?
    @FocusState private var precisionFocus: Input?
    @CurrentWorkspaceStyle private var style

    init(document: SceneDocument, tools: SketchTools, session: SketchSession, planeOffsetFocus: UUID? = nil) {
        self.document = document; self.tools = tools; self.session = session; self.planeOffsetFocus = planeOffsetFocus
        let placement: SketchDraft.RectanglePlacement = if case .pathNormal = session.support { .center } else { .lowerLeft }
        _inputs = State(initialValue: PrecisionInputs(unit: document.unit, defaultPlacement: placement))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Edit Sketch", systemImage: "square.and.pencil").font(.headline).foregroundStyle(style.linear)
                Spacer()
                LearningHelpButton("sketch")
            }
            if document.sketchClosingEdgeProposal != nil { closingEdgeAction }
            if !document.isReviewingSketchClosingEdge, let deletion = document.sketchSelectionDeletion {
                selectedCurveDeletion(deletion)
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        planeOffsetEditor
                        projectedEdges
                        outlineOffsets
                        linkedMirrors
                        sketchPatterns
                        drivingDimensions
                        precision
                        DisclosureGroup("Entities") { entities }
                        if !session.draft.entities.isEmpty {
                            DisclosureGroup("Constraints", isExpanded: $constraintsExpanded) { constraints }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: tools.focusRequest) { _, _ in
                    guard let id = tools.focusedConstraint, let constraint = session.draft.constraints.first(where: { $0.id == id }) else { return }
                    if !constraint.kind.hasScalar, constraint.kind != .fixPoint {
                        constraintsExpanded = true
                        Task { @MainActor in await Task.yield(); scroll.scrollTo(id) }
                    } else { scroll.scrollTo(id, anchor: .top) }
                }
                .onChange(of: session.draft.constraints.map(\.id)) { _, constraints in
                    if let id = pendingPointConstraint, constraints.contains(id) {
                        pendingPointConstraint = nil
                        tools.focus(id)
                    }
                }
                .onChange(of: tools.precisionInputRequest) { _, request in
                    guard let request else { return }
                    if request.input.panel != .dimensionedRectangle { expandedInputs.insert(request.input.panel) }
                    let field: Input
                    switch request.input {
                    case .dimensionedRectangle, .angledRectangle:
                        inputs.rectangleAngled = request.input == .angledRectangle
                        field = inputs.rectangleAngled ? .rectangleAngle : .rectangleX
                    case .dimensionedSlot: field = .slotX
                    case .dimensionedKeyhole: field = .keyholeX
                    case .dimensionedBelt: field = .beltX
                    case .dimensionedArc: field = .arcX
                    case .dimensionedArcSlot: field = .arcSlotX
                    case .dimensionedShaft: field = .shaftX
                    case .dimensionedKeyway, .angledKeyway:
                        if request.input == .angledKeyway { inputs.keywaySide = nil }
                        field = request.input == .angledKeyway ? .keywayAngle : .keywayX
                    case .dimensionedSplinedShaft, .indexedSplinedShaft:
                        if request.input == .indexedSplinedShaft { inputs.splinedOrientation = .toothAngle }
                        field = request.input == .indexedSplinedShaft ? .splinedAngle : .splinedX
                    case .regularPolygon, .angledPolygon:
                        if request.input == .angledPolygon { inputs.polygonOrientation = .vertexAngle }
                        field = request.input == .angledPolygon ? .polygonAngle : .polygonX
                    case .roundedRectangle, .angledRoundedRectangle:
                        inputs.roundedAngled = request.input == .angledRoundedRectangle
                        field = inputs.roundedAngled ? .roundedAngle : .roundedX
                    case .dogbonePocket, .tBonePocket:
                        inputs.tBoneAxis = request.input == .tBonePocket ? .horizontal : nil
                        field = .dogboneX
                    }
                    Task { @MainActor in
                        await Task.yield()
                        guard tools.precisionInputRequest == request, document.showsSketchCanvas else { return }
                        scroll.scrollTo(request.input.panel, anchor: .top)
                        precisionFocus = field
                    }
                }
                .onChange(of: precisionFocus) { _, field in
                    guard let field, field == inputIssue?.field else { return }
                    scroll.scrollTo(field)
                }
            }.disabled(document.isReviewingSketchClosingEdge)
            if let message = inputIssue?.message ?? document.error ?? document.rejectedSketchEdit?.message {
                ErrorBanner(message: message, icon: "exclamationmark.circle.fill", tint: style.invalid)
            }
            if document.canFinishSketchAndModel && !session.startsNamedPart {
                Divider()
                HStack {
                    Label("Extrusion preview", systemImage: "cube").font(.callout).foregroundStyle(style.secondary)
                    Spacer(minLength: 4)
                    Button("Finish & Model") { finish(startModeling: true) }
                        .disabled(document.isWorking || document.isReviewingSketchClosingEdge)
                        .help("Finish this sketch and open an extrusion preview or choose a region.")
                        .accessibilityIdentifier("finish-sketch-and-model")
                }
            }
            InspectorFooter(cancelTitle: "Cancel Sketch", cancelShortcut: false, cancel: document.cancelSketchEditing,
                            primaryTitle: "Finish Sketch", primaryShortcut: false, primaryDisabled: document.isWorking) { finish() }
                .disabled(document.isReviewingSketchClosingEdge)
        }
        .padding(13)
        .onChange(of: session.draft.constraints) { reconcileDimensions() }
        .onChange(of: session.dimensionFormulas) { reconcileDimensions() }
        .onChange(of: document.unit) { _, _ in dimensionDrafts = [:]; dimensionFailure = nil; resetPlaneOffsetDraft() }
        .onChange(of: document.sketchDraftRestore) { _, _ in
            dimensionDrafts = [:]; dimensionFailure = nil; inputIssue = nil; resetPlaneOffsetDraft()
        }
    }

    private var closingEdgeAction: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Missing Closing Edge", systemImage: "line.diagonal").font(.callout.weight(.medium))
            HStack(spacing: 8) {
                if document.isPreparingSketchClosingEdge {
                    ProgressView("Checking closing edge…")
                } else if document.sketchClosingEdgeReady {
                    Button("Add Missing Closing Edge", action: document.applySketchClosingEdge)
                        .buttonStyle(.borderedProminent).disabled(document.isWorking)
                        .accessibilityIdentifier("sketch-closing-edge-apply")
                } else {
                    Button("Preview", action: document.previewSketchClosingEdge)
                        .buttonStyle(.borderedProminent).disabled(document.isWorking || document.isSolvingSketchDraft)
                        .help("Check that the dashed segment closes this sketch profile.")
                        .accessibilityLabel("Preview Missing Closing Edge")
                        .accessibilityIdentifier("sketch-closing-edge-preview")
                }
                if document.isReviewingSketchClosingEdge {
                    Button("Cancel", action: document.cancelSketchClosingEdge)
                        .accessibilityLabel("Cancel Missing Closing Edge")
                        .accessibilityIdentifier("sketch-closing-edge-cancel")
                }
            }
            .controlSize(.small)
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(style.paper, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityIdentifier("sketch-closing-edge-action")
    }

    private func selectedCurveDeletion(_ deletion: SketchDeletion) -> some View {
        func count(_ n: Int, _ singular: String) -> String { "\(n.formatted()) \(singular)\(n == 1 ? "" : "s")" }
        let points = session.draft.entities.lazy.filter { $0.curve.kind == .point && deletion.entityIDs.contains($0.id) }.count
        let curves = deletion.entityIDs.count - points
        let title = points == 0 ? "Delete Selected Curves" : curves == 0 ? "Delete Selected Points" : "Delete Selected Geometry"
        var impact: [String] = []
        if points > 0 { impact.append(count(points, "point")) }
        if curves > 0 { impact.append(count(curves, "curve")) }
        if !deletion.outlineIDs.isEmpty { impact.append(count(deletion.outlineIDs.count, "linked offset")) }
        if !deletion.patternIDs.isEmpty { impact.append(count(deletion.patternIDs.count, "sketch pattern")) }
        if !deletion.mirrorIDs.isEmpty { impact.append(count(deletion.mirrorIDs.count, "linked mirror")) }
        if !deletion.constraintIDs.isEmpty { impact.append(count(deletion.constraintIDs.count, "constraint")) }
        return VStack(alignment: .leading, spacing: 4) {
            Button(role: .destructive, action: document.deleteSelectedSketchCurves) { Label(title, systemImage: "trash") }
                .buttonStyle(.borderless).disabled(!document.canDeleteSketchSelection)
            Text("Removes \(impact.formatted(.list(type: .and))).")
                .font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
        .background(style.window, in: RoundedRectangle(cornerRadius: 6))
    }

    private func reconcileDimensions() {
        let current = Dictionary(uniqueKeysWithValues: session.draft.constraints.map { ($0.id, $0) })
        dimensionDrafts = dimensionDrafts.filter { id, draft in
            guard let constraint = current[id] else { return false }
            do {
                guard let edit = try dimensionEdit(draft, for: constraint) else { return false }
                return edit.applying(to: constraint.value) != constraint.value
                    || edit.fields(of: id).contains { session.dimensionFormulas[$0] != edit.formula(for: $0) }
            } catch { return true }
        }
        if let dimensionFailure, dimensionDrafts[dimensionFailure.constraint] == nil { self.dimensionFailure = nil }
    }

    private func dimensionEdit(_ draft: SketchDimensionDraft, for constraint: SketchConstraint) throws -> SketchDimensionEdit? {
        try draft.edit(for: constraint, unit: document.unit, formulas: session.dimensionFormulas, parameters: document.parameterValues)
    }

    private func finish(startModeling: Bool = false, editingSourceOf linkedEntity: CADID? = nil) {
        let offset: SketchDimensionInput?
        do { offset = try readPlaneOffset(); planeOffsetIssue = nil }
        catch { planeOffsetIssue = error.localizedDescription; return }
        do {
            var changes: [CADID: SketchDimensionEdit] = [:]
            for constraint in session.draft.constraints {
                if let draft = dimensionDrafts[constraint.id], let edit = try dimensionEdit(draft, for: constraint) { changes[constraint.id] = edit }
            }
            dimensionFailure = nil
            document.finishSketch(applying: changes, planeOffset: offset, startModeling: startModeling, editingSourceOf: linkedEntity)
        } catch let failure as SketchDimensionDraft.Failure {
            dimensionFailure = failure; tools.focus(failure.constraint)
        } catch { document.report(error) }
    }

    private var planeOffsetText: String {
        session.planeOffset.formula?.localized() ?? Dimensions.format(session.planeOffset.value, unit: document.unit)
    }

    private var planeOffsetEditor: some View {
        let text = Binding(get: { planeOffsetDraft ?? planeOffsetText }, set: {
            planeOffsetDraft = $0 == planeOffsetText ? nil : $0; planeOffsetIssue = nil
        })
        let scrub = ModelDimensionField.Scrub(value: session.planeOffset.value, step: 1, bounds: SketchParameters.planeOffsetRange) { value, gesture in
            resetPlaneOffsetDraft(); document.scrubSketchPlaneOffset(to: value, gesture: gesture)
        }
        let canScrub = planeOffsetDraft == nil && !document.isWorking
        let issue = planeOffsetIssue ?? (session.placedFrame == nil && planeOffsetDraft == nil ? "Adjust the offset to fit the current sketch plane." : nil)
        let direction = if case .datum(let plane) = session.support { plane.normalAxisLabel }
            else if case .pathNormal = session.support { "the selected segment" } else { "the sketch normal" }
        let controls = HStack(spacing: 5) {
            ModelDimensionField(label: "Plane offset", value: text, submit: applyPlaneOffset,
                                cancel: resetPlaneOffsetDraft, scrub: canScrub ? scrub : nil,
                                textColor: style.linear, focusRequest: planeOffsetFocus,
                                restoredValueOnEscape: planeOffsetText)
                .frame(height: 21).inputFeedback(issue, tint: style.invalid)
            if let formula = session.planeOffset.formula, planeOffsetDraft == nil {
                Label(document.unit.formatEditableLength(session.planeOffset.value), systemImage: "function")
                    .font(.caption.monospacedDigit()).foregroundStyle(style.linear).help(formula.localized())
            }
            if canScrub {
                DimensionScrubber(label: "Plane offset", value: scrub.value, step: scrub.step,
                                  bounds: scrub.bounds, color: style.linear, change: scrub.change)
            } else {
                Button("Apply plane offset", systemImage: "checkmark.circle", action: applyPlaneOffset)
                    .labelStyle(.iconOnly).disabled(planeOffsetDraft == nil || document.isWorking)
            }
        }
        let title = "Plane offset (\(document.unit.rawValue))"
        return VStack(alignment: .leading, spacing: 4) {
            if session.planeOffset.formula != nil {
                Text(title)
                controls
            } else {
                LabeledContent(title) { controls.frame(maxWidth: 170) }
            }
            if let issue { Label(issue, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(style.invalid) }
            else { Text("Positive offset follows \(direction).").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func readPlaneOffset() throws -> SketchDimensionInput? {
        guard let planeOffsetDraft, planeOffsetDraft != planeOffsetText else {
            _ = try session.frame.placed(atSketchOffset: session.planeOffset.value); return nil
        }
        let offset = try SketchDimensionInput(planeOffsetDraft, kind: .length, unit: document.unit, parameters: document.parameterValues)
        _ = try session.frame.placed(atSketchOffset: offset.value)
        return offset
    }

    private func applyPlaneOffset() {
        guard !document.isWorking else { return }
        do { if let offset = try readPlaneOffset() { document.setSketchPlaneOffset(offset) }; resetPlaneOffsetDraft() }
        catch { planeOffsetIssue = error.localizedDescription }
    }

    private func resetPlaneOffsetDraft() { planeOffsetDraft = nil; planeOffsetIssue = nil }

    private var precision: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Precision tools").font(.headline).accessibilityAddTraits(.isHeader)
            Label("Dimensioned Rectangle", systemImage: "rectangle")
                .font(.subheadline.weight(.semibold)).foregroundStyle(style.linear)
            VStack(alignment: .leading, spacing: 7) {
                rectangleDirectionPicker("Rectangle", angled: $inputs.rectangleAngled)
                rectangleAnchorPicker("Rectangle", selection: $inputs.rectanglePlacement)
                precisionGrid {
                    rectangleAnchorRows("Rectangle", placement: inputs.rectanglePlacement, x: .rectangleX, y: .rectangleY)
                    precisionRows([("Width", "Rectangle width", .width), ("Height", "Rectangle height", .height)])
                    if inputs.rectangleAngled { rectangleAngleRow("Rectangle", field: .rectangleAngle) }
                }
                if inputs.rectangleAngled { rectangleAnglePreview(placement: inputs.rectanglePlacement, dimensions: Result { try rectangleGeometry() }) }
                Button("Add Dimensioned Rectangle", action: positionedRectangle).disabled(document.isSolvingSketchDraft)
            }.id(SketchTools.PrecisionInput.dimensionedRectangle).onSubmit(positionedRectangle)
            if document.canBeginSketchRectangleResize {
                Button("Resize Rectangle…", systemImage: "arrow.up.left.and.arrow.down.right", action: document.beginSketchRectangleResize)
                    .help("Resize one closed rectangle and preview its rebuilt solids.")
            }
            if tools.selection.filter({ session.draft.point($0) != nil }).count == 2 || session.draft.dimensionedRectangleDiagonal != nil {
                HStack {
                    numericField("Diameter", input: .centeredDiameter).accessibilityLabel("Centered circle diameter")
                    Button("Centered Circle", action: centeredCircle)
                }.onSubmit(centeredCircle)
                Text("Uses two selected points or the opposite corners of the first dimensioned rectangle.").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Positioned Circle") {
                precisionGrid {
                    precisionRows([("Center X", "Center X", .centerX), ("Center Y", "Center Y", .centerY),
                                   ("Diameter", "Circle diameter", .positionedDiameter)])
                }
                Button("Add Positioned Circle", action: positionedCircle)
            }.onSubmit(positionedCircle)
            DisclosureGroup("Dimensioned Slot", isExpanded: $expandedInputs[includes: .dimensionedSlot]) {
                precisionGrid {
                    GridRow { Text("Direction"); enumPicker("Slot direction", selection: $inputs.slotDirection).labelsHidden() }
                    if inputs.slotDirection == .atAngle {
                        GridRow {
                            Text("Angle from +X")
                            numericField("Angle (°)", input: .slotAngle).accessibilityLabel("Slot angle")
                                .help("Counterclockwise from sketch +X. Accepts angle expressions.")
                        }
                    }
                    precisionRows([("First center X", "Slot first center X", .slotX), ("First center Y", "Slot first center Y", .slotY),
                                   ("Center distance", "Slot center distance", .slotDistance), ("Width", "Slot width", .slotWidth)])
                }
                Button("Add Dimensioned Slot", action: positionedSlot)
            }.id(SketchTools.PrecisionInput.dimensionedSlot).onSubmit(positionedSlot)
            keyholeInputs; beltInputs; arcInputs; arcSlotInputs; shaftInputs
            keywayInputs; splinedShaftInputs; polygonInputs; roundedRectangleInputs; dogboneInputs
        }
    }

    private func precisionGrid<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6, content: content)
    }

    @ViewBuilder
    private func precisionRows(_ rows: [(String, String, Input)]) -> some View {
        ForEach(rows.indices, id: \.self) { index in
            precisionRow(rows[index].0, label: rows[index].1, input: rows[index].2)
        }
    }

    private func captionNote(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func sidePicker(_ title: LocalizedStringKey, selection: Binding<SketchDraft.ShaftFlat>) -> some View {
        Picker(title, selection: selection) {
            ForEach(SketchDraft.ShaftFlat.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }
    }

    private func diagramSummary<D: View>(width: CGFloat = 84, height: CGFloat? = nil, heading: String? = nil,
                                         rows: [(String, String, String?)], @ViewBuilder diagram: () -> D) -> some View {
        HStack(spacing: 10) {
            diagram().frame(width: width, height: height).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if let heading { Text(heading).fontWeight(.semibold) }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    if let help = row.2 { LabeledContent(row.0, value: row.1).help(help) }
                    else { LabeledContent(row.0, value: row.1) }
                }
            }.font(.caption).monospacedDigit()
        }
    }

    private func precisionPanel<Content: View>(_ panel: SketchTools.PrecisionInput, _ title: LocalizedStringKey,
                                               action: @escaping () -> Void,
                                               @ViewBuilder content: @escaping () -> Content) -> some View {
        let expanded = $expandedInputs[includes: panel]
        return DisclosureGroup(title, isExpanded: expanded) {
            if expanded.wrappedValue { VStack(alignment: .leading, spacing: 7, content: content) }
        }.id(panel).onSubmit(action)
    }

    private var roundedRectangleInputs: some View {
        precisionPanel(.roundedRectangle, "Rounded Rectangle", action: positionedRoundedRectangle) {
            rectangleDirectionPicker("Rounded rectangle", angled: $inputs.roundedAngled)
            rectangleAnchorPicker("Rounded rectangle", selection: $inputs.roundedPlacement)
            precisionGrid {
                rectangleAnchorRows("Rounded rectangle", placement: inputs.roundedPlacement, x: .roundedX, y: .roundedY)
                precisionRows([("Overall width", "Rounded rectangle width", .roundedWidth),
                               ("Overall height", "Rounded rectangle height", .roundedHeight),
                               ("Corner radius", "Rounded rectangle radius", .roundedRadius)])
                if inputs.roundedAngled { rectangleAngleRow("Rounded rectangle", field: .roundedAngle) }
            }
            if inputs.roundedAngled { rectangleAnglePreview(placement: inputs.roundedPlacement, dimensions: Result { try roundedRectangleGeometry() }) }
            Button("Add Rounded Rectangle", action: positionedRoundedRectangle).disabled(document.isSolvingSketchDraft)
        }
    }

    private var pocketReliefPicker: some View {
        Picker("Relief", selection: $inputs.tBoneAxis) {
            Text("Dogbone").tag(nil as SketchDraft.SlotAxis?)
            Text("T-bone X").tag(Optional(SketchDraft.SlotAxis.horizontal))
            Text("T-bone Y").tag(Optional(SketchDraft.SlotAxis.vertical))
        }
    }

    private var dogboneInputs: some View {
        let name = inputs.tBoneAxis == nil ? "Dogbone" : "T-Bone"
        return precisionPanel(.dogbonePocket, "Dogbone & T-Bone Pockets", action: positionedDogbonePocket) {
            ViewThatFits(in: .horizontal) {
                pocketReliefPicker.pickerStyle(.segmented).labelsHidden().fixedSize()
                pocketReliefPicker.pickerStyle(.menu)
            }
            .help("Dogbone cuts diagonally at each corner. T-bone X extends left and right, and T-bone Y extends up and down.")
            .onChange(of: inputs.tBoneAxis) { _, _ in if inputIssue?.field == .dogboneCutter { inputIssue = nil } }
            rectangleAnchorPicker("\(name) pocket", selection: $inputs.dogbonePlacement)
            precisionGrid {
                rectangleAnchorRows("\(name) pocket", placement: inputs.dogbonePlacement, x: .dogboneX, y: .dogboneY)
                precisionRows([("Nominal width", "\(name) pocket width", .dogboneWidth),
                               ("Nominal height", "\(name) pocket height", .dogboneHeight)])
                precisionRow("Cutter diameter", label: "\(name) cutter diameter", input: .dogboneCutter)
                    .help("Sets the radius of each corner relief to half the cutter diameter.")
            }
            .onChange(of: [inputs[.dogboneWidth], inputs[.dogboneHeight]]) { _, _ in if inputIssue?.field == .dogboneCutter { inputIssue = nil } }
            dogbonePreview
            Button("Add \(name) Pocket", action: positionedDogbonePocket).disabled(document.isSolvingSketchDraft)
        }
    }

    @ViewBuilder private var dogbonePreview: some View {
        switch Result(catching: { try dogboneGeometry() }) {
        case .success(let pocket):
            let width = pocket.width.value, height = pocket.height.value, radius = pocket.cutter.value / 2, axis = inputs.tBoneAxis
            let relief: Point2 = switch axis { case .horizontal: Point2(radius, 0); case .vertical: Point2(0, radius); case nil: Point2(repeating: radius - radius / sqrt(2.0)) }
            let sides = switch axis { case .horizontal: "left and right"; case .vertical: "top and bottom"; case nil: "all four sides" }
            HStack(spacing: 10) {
                dogboneDiagram(width: width, height: height, radius: radius, relief: relief, axis: axis, placement: inputs.dogbonePlacement)
                    .frame(width: 88, height: 88).accessibilityHidden(true)
                Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 5) {
                    GridRow { Text(document.unit.rawValue); Text("Nominal"); Text("Overall") }.foregroundStyle(.secondary)
                    GridRow { Text("X"); Text(Dimensions.format(width, unit: document.unit)); Text(Dimensions.format(width + 2 * relief.x, unit: document.unit)).fontWeight(.medium) }
                    GridRow { Text("Y"); Text(Dimensions.format(height, unit: document.unit)); Text(Dimensions.format(height + 2 * relief.y, unit: document.unit)).fontWeight(.medium) }
                }.font(.caption).monospacedDigit()
            }
            captionNote("The arcs extend \(document.unit.formatEditableLength(max(relief.x, relief.y))) past the nominal rectangle on \(sides). Finish the sketch and use Extrude → Cut.")
        case .failure(let error): previewError(error)
        }
    }

    private func dogboneDiagram(width: Double, height: Double, radius: Double, relief: Point2,
                                axis: SketchDraft.SlotAxis?, placement: SketchDraft.RectanglePlacement) -> some View {
        let ink = style.linear, highlight = style.count, guide = style.secondary
        return Canvas { context, size in
            let scale = (Double(min(size.width, size.height)) - 10) / max(width + 2 * relief.x, height + 2 * relief.y)
            guard scale > 0 else { return }
            context.translateBy(x: size.width / 2, y: size.height / 2); context.scaleBy(x: 1, y: -1)
            let w = width * scale / 2, h = height * scale / 2, r = radius * scale
            let box = CGRect(x: -w, y: -h, width: 2 * w, height: 2 * h)
            let x = w - r + relief.x * scale, y = h - r + relief.y * scale
            let centers = [CGPoint(x: x, y: -y), CGPoint(x: x, y: y), CGPoint(x: -x, y: y), CGPoint(x: -x, y: -y)]
            var profile = Path(), arcs = Path()
            for (index, center) in centers.enumerated() {
                let start: Double = switch axis {
                case .horizontal: index < 2 ? -.pi / 2 : .pi / 2
                case .vertical: index == 0 || index == 3 ? .pi : 0
                case nil: (Double(index) * 2 - 3) * .pi / 4
                }
                profile.addRelativeArc(center: center, radius: r, startAngle: .radians(start), delta: .radians(.pi))
                arcs.addPath(Path { $0.addRelativeArc(center: center, radius: r, startAngle: .radians(start), delta: .radians(.pi)) })
            }
            profile.closeSubpath()
            context.fill(profile, with: .color(ink.opacity(0.2)))
            context.stroke(Path(box), with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            context.stroke(profile, with: .color(ink), lineWidth: 1.25)
            context.stroke(arcs, with: .color(highlight), lineWidth: 2)
            let anchor = placement == .center ? CGPoint.zero : box.origin
            context.fill(Path(ellipseIn: CGRect(x: anchor.x - 2.5, y: anchor.y - 2.5, width: 5, height: 5)), with: .color(ink))
        }
    }

    private var shaftInputs: some View {
        precisionPanel(.dimensionedShaft, "Dimensioned D Shaft", action: positionedShaft) {
            Picker("Profile", selection: $inputs.shaftDouble) { Text("One Flat").tag(false); Text("Two Flats").tag(true) }.pickerStyle(.segmented)
            if inputs.shaftDouble {
                Picker("Flats", selection: Binding(get: { inputs.shaftDirection }, set: { inputs.shaftFlat = $0 })) {
                    Text("Horizontal").tag(SketchDraft.ShaftFlat.top); Text("Vertical").tag(SketchDraft.ShaftFlat.right)
                }.pickerStyle(.segmented)
            } else { sidePicker("Flat on", selection: $inputs.shaftFlat) }
            precisionGrid {
                precisionRows([("Center X", "Shaft center X", .shaftX), ("Center Y", "Shaft center Y", .shaftY),
                               ("Diameter", "Shaft diameter", .shaftDiameter), ("Center to flat", "Distance from shaft center to flat", .shaftOffset)])
            }
            shaftPreview.frame(height: 84)
            captionNote(inputs.shaftDouble ? "Both flats sit the same distance from the center." : "Measure from the shaft center perpendicular to the flat.")
            Button(inputs.shaftDouble ? "Add Double-D Shaft" : "Add D Shaft", action: positionedShaft).disabled(document.isSolvingSketchDraft)
        }
    }

    @ViewBuilder private var shaftPreview: some View {
        if let shaft = try? shaftGeometry() {
            let radius = shaft.diameter.value / 2, offset = shaft.offset.value
            let span = inputs.shaftDouble ? 2 * offset : radius + offset, chord = 2 * sqrt((radius - offset) * (radius + offset))
            diagramSummary(rows: [(inputs.shaftDouble ? "Across flats" : "Overall span", document.unit.formatEditableLength(span), nil),
                                  ("Flat length", document.unit.formatEditableLength(chord), nil),
                                  ("Cut depth", document.unit.formatEditableLength(radius - offset), nil)]) {
                shaftDiagram(offsetRatio: offset / radius, flat: inputs.shaftDirection, doubleFlat: inputs.shaftDouble)
            }
        } else {
            Text("Enter a positive center-to-flat distance smaller than the shaft radius.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func profileRotation(_ side: SketchDraft.ShaftFlat) -> Double {
        switch side { case .right: 0; case .bottom: .pi / 2; case .left: .pi; case .top: -.pi / 2 }
    }

    private func shaftDiagram(offsetRatio: Double, flat: SketchDraft.ShaftFlat, doubleFlat: Bool) -> some View {
        let ink = style.linear, highlight = style.count, guide = style.secondary, rotation = profileRotation(flat)
        return Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2); context.rotate(by: .radians(rotation))
            let radius = (Double(min(size.width, size.height)) - 8) / 2
            let a = acos(offsetRatio), x = radius * offsetRatio, y = radius * sin(a)
            context.stroke(Path(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)),
                           with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            var profile = Path()
            if doubleFlat {
                profile.addRelativeArc(center: .zero, radius: radius, startAngle: .radians(a), delta: .radians(.pi - 2 * a))
                profile.addLine(to: CGPoint(x: -x, y: -y))
                profile.addRelativeArc(center: .zero, radius: radius, startAngle: .radians(.pi + a), delta: .radians(.pi - 2 * a))
            } else { profile.addRelativeArc(center: .zero, radius: radius, startAngle: .radians(a), delta: .radians(2 * .pi - 2 * a)) }
            profile.closeSubpath()
            context.fill(profile, with: .color(ink.opacity(0.2))); context.stroke(profile, with: .color(ink), lineWidth: 1.25)
            let flats = Path { for side in doubleFlat ? [x, -x] : [x] { $0.move(to: CGPoint(x: side, y: -y)); $0.addLine(to: CGPoint(x: side, y: y)) } }
            context.stroke(flats, with: .color(highlight), lineWidth: 2)
            context.stroke(Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: x, y: 0)) }, with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            context.fill(Path(ellipseIn: CGRect(x: -2, y: -2, width: 4, height: 4)), with: .color(guide))
        }
    }

    private var keyholeInputs: some View {
        precisionPanel(.dimensionedKeyhole, "Dimensioned Keyhole", action: positionedKeyhole) {
            sidePicker("Slot toward", selection: $inputs.keyholeSide).help("Direction from the head opening to the round end of the slot.")
            precisionGrid {
                precisionRows([("Head center X", "Keyhole head center X", .keyholeX), ("Head center Y", "Keyhole head center Y", .keyholeY),
                               ("Head diameter", "Keyhole head diameter", .keyholeDiameter), ("Neck width", "Keyhole neck width", .keyholeWidth),
                               ("Center distance", "Keyhole center distance", .keyholeDistance)])
            }
            keyholePreview
            Button("Add Dimensioned Keyhole", action: positionedKeyhole).disabled(document.isSolvingSketchDraft)
        }
        .onChange(of: inputs[.keyholeDiameter]) { _, _ in
            if inputIssue?.field == .keyholeWidth || inputIssue?.field == .keyholeDistance { inputIssue = nil }
        }
    }

    @ViewBuilder private var keyholePreview: some View {
        switch Result(catching: { try keyholeGeometry() }) {
        case .success(let hole):
            let radius = hole.diameter.value / 2, endRadius = hole.width.value / 2
            diagramSummary(height: 84, heading: "Mounting Slot",
                           rows: [("End radius", document.unit.formatEditableLength(endRadius), nil),
                                  ("Overall length", document.unit.formatEditableLength(radius + hole.distance.value + endRadius), nil)]) {
                keyedProfileDiagram(radius: radius, width: hole.width.value, offset: hole.distance.value, side: inputs.keyholeSide, roundedEnd: true)
            }
            captionNote("Size the opening for the screw head and the neck for the shank. Center distance runs from the head center to the center of the round end.")
        case .failure(let error): previewError(error)
        }
    }

    private var beltInputs: some View {
        precisionPanel(.dimensionedBelt, "Dimensioned Belt Path", action: positionedBelt) {
            sidePicker("Pulley 2 toward", selection: $inputs.beltSide).help("Direction from the first pulley center to the second.")
            precisionGrid {
                precisionRows([("First center X", "First pulley center X", .beltX), ("First center Y", "First pulley center Y", .beltY),
                               ("Diameter 1", "First pulley diameter", .beltFirstDiameter), ("Diameter 2", "Second pulley diameter", .beltSecondDiameter),
                               ("Center distance", "Pulley center distance", .beltDistance)])
            }
            beltPreview
            Button("Add Dimensioned Belt Path", action: positionedBelt).disabled(document.isSolvingSketchDraft)
        }
        .onChange(of: [inputs[.beltFirstDiameter], inputs[.beltSecondDiameter]]) { _, _ in if inputIssue?.field == .beltDistance { inputIssue = nil } }
    }

    @ViewBuilder private var beltPreview: some View {
        switch Result(catching: { try beltGeometry() }) {
        case .success(let belt):
            beltDiagram(first: belt.first.value / 2, second: belt.second.value / 2, distance: belt.distance.value, side: inputs.beltSide)
                .frame(height: inputs.beltSide == .top || inputs.beltSide == .bottom ? 124 : 86).accessibilityHidden(true)
            LabeledContent("Path length", value: document.unit.formatEditableLength(belt.pathLength)).font(.callout.weight(.medium)).monospacedDigit()
            captionNote("The closed path follows the pulley surfaces. To add belt stock, finish the sketch and use Extrude with Thin Wall set to Outside.")
        case .failure(let error): previewError(error, includeGeneralErrors: true)
        }
    }

    private func beltDiagram(first: Double, second: Double, distance: Double, side: SketchDraft.ShaftFlat) -> some View {
        let ink = style.linear, highlight = style.count, guide = style.secondary
        let rotation = profileRotation(side), vertical = side == .top || side == .bottom
        return Canvas { context, size in
            guard min(size.width, size.height) > 8 else { return }
            let length = distance + first + second
            let scale = min(((vertical ? size.height : size.width) - 8) / length,
                            ((vertical ? size.width : size.height) - 8) / (2 * max(first, second)))
            let r1 = first * scale, r2 = second * scale, span = distance * scale
            context.translateBy(x: size.width / 2, y: size.height / 2); context.rotate(by: .radians(rotation))
            context.translateBy(x: r1 - length * scale / 2, y: 0)
            context.stroke(Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: span, y: 0)) },
                           with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            for (index, radius) in [r1, r2].enumerated() {
                var pulley = context
                pulley.translateBy(x: index == 0 ? 0 : span, y: 0); pulley.rotate(by: .radians(-rotation))
                let disk = Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
                pulley.fill(disk, with: .color(ink.opacity(0.14))); pulley.stroke(disk, with: .color(ink), lineWidth: 1)
                if radius >= 9 { pulley.draw(Text(String(index + 1)).font(.caption.bold()).foregroundColor(ink), at: .zero) }
                else { pulley.fill(Path(ellipseIn: CGRect(x: -1.5, y: -1.5, width: 3, height: 3)), with: .color(ink)) }
            }
            let angle = acos((first - second) / distance)
            var belt = Path()
            belt.move(to: CGPoint(x: r1 * cos(angle), y: -r1 * sin(angle)))
            belt.addLine(to: CGPoint(x: span + r2 * cos(angle), y: -r2 * sin(angle)))
            belt.addRelativeArc(center: CGPoint(x: span, y: 0), radius: r2, startAngle: .radians(-angle), delta: .radians(2 * angle))
            belt.addLine(to: CGPoint(x: r1 * cos(angle), y: r1 * sin(angle)))
            belt.addRelativeArc(center: .zero, radius: r1, startAngle: .radians(angle), delta: .radians(2 * (.pi - angle)))
            belt.closeSubpath()
            context.stroke(belt, with: .color(highlight), lineWidth: 2)
        }
    }

    private var keywayInputs: some View {
        precisionPanel(.dimensionedKeyway, "Dimensioned Keyway", action: positionedKeyway) {
            Picker("Keyway on", selection: $inputs.keywaySide) {
                ForEach(SketchDraft.ShaftFlat.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                Text("At Angle").tag(nil as SketchDraft.ShaftFlat?)
            }.onChange(of: inputs.keywaySide) { _, _ in if inputIssue?.field == .keywayAngle { inputIssue = nil } }
            precisionGrid {
                precisionRows([("Center X", "Keyway center X", .keywayX), ("Center Y", "Keyway center Y", .keywayY),
                               ("Diameter", "Shaft or bore diameter", .keywayDiameter), ("Key width", "Keyway width", .keywayWidth),
                               ("Center to floor", "Keyway center to floor", .keywayOffset)])
                if inputs.keywaySide == nil {
                    precisionRow("Key angle (°)", label: "Keyway angle", input: .keywayAngle)
                        .help("Measure counterclockwise from +X to the floor midpoint. Choose Right for 0°.")
                }
            }
            keywayPreview
            Button("Add Dimensioned Keyway", action: positionedKeyway).disabled(document.isSolvingSketchDraft)
        }
    }

    @ViewBuilder private var keywayPreview: some View {
        let unit = document.unit
        switch Result(catching: { try keywayGeometry() }) {
        case .success(let key):
            let radius = key.diameter.value / 2, offset = key.offset.value, bore = offset > radius
            let rows: [(String, String, String?)] = [
                ("Depth", unit.formatEditableLength(abs(radius - offset)), nil),
                (bore ? "Overall span" : "Thickness", unit.formatEditableLength(radius + offset), "From the floor through the center to the opposite edge.")
            ] + (key.angle.map { [("From +X", "\(Dimensions.formatAngle($0.value))°", nil as String?)] } ?? [])
            diagramSummary(height: 84, heading: bore ? "Bore Keyway" : "Shaft Keyseat", rows: rows) {
                keyedProfileDiagram(radius: radius, width: key.width.value, offset: offset,
                                    side: inputs.keywaySide ?? .right, roundedEnd: false, bearing: key.angle?.value)
            }
            captionNote(key.angle != nil ? "Measure counterclockwise from +X to the floor midpoint. Choose Right for 0°."
                        : bore ? "Cut this profile through a hub. For a shaft, move the floor inside the circle until both sides are recessed."
                        : "Extrude this profile for a keyed shaft. For a bore cut, set Center to floor above \(unit.formatEditableLength(radius)).")
        case .failure(let error): previewError(error)
        }
    }

    private func keyedProfileDiagram(radius: Double, width: Double, offset: Double,
                                     side: SketchDraft.ShaftFlat, roundedEnd: Bool, bearing: Double? = nil) -> some View {
        let ink = style.linear, highlight = style.count, guide = style.secondary, rotation = profileRotation(side)
        return Canvas { context, size in
            guard min(size.width, size.height) > 8 else { return }
            context.translateBy(x: size.width / 2, y: size.height / 2); context.scaleBy(x: 1, y: -1)
            let reach = max(radius, offset + (roundedEnd ? width / 2 : 0))
            let span = bearing == nil ? radius + reach : 2 * max(radius, hypot(offset, width / 2))
            let scale = (Double(min(size.width, size.height)) - 8) / span
            let r = radius * scale, half = width * scale / 2, end = offset * scale
            if let bearing {
                context.stroke(Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: r + 3, y: 0)) },
                               with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                context.stroke(Path { $0.addRelativeArc(center: .zero, radius: min(r, end) * 0.55, startAngle: .radians(0), delta: .radians(bearing)) },
                               with: .color(highlight), lineWidth: 1.5)
                context.rotate(by: .radians(bearing))
            } else {
                context.rotate(by: .radians(-rotation)); context.translateBy(x: (radius - reach) * scale / 2, y: 0)
            }
            let angle = asin(half / r), lip = r * cos(angle)
            context.stroke(Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)),
                           with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            var slot = Path()
            slot.move(to: CGPoint(x: lip, y: -half)); slot.addLine(to: CGPoint(x: end, y: -half))
            if roundedEnd { slot.addRelativeArc(center: CGPoint(x: end, y: 0), radius: half, startAngle: .radians(-.pi / 2), delta: .radians(.pi)) }
            else { slot.addLine(to: CGPoint(x: end, y: half)) }
            slot.addLine(to: CGPoint(x: lip, y: half))
            var profile = slot
            profile.addRelativeArc(center: .zero, radius: r, startAngle: .radians(angle), delta: .radians(2 * .pi - 2 * angle))
            profile.closeSubpath()
            context.fill(profile, with: .color(ink.opacity(0.2))); context.stroke(profile, with: .color(ink), lineWidth: 1.25)
            context.stroke(slot, with: .color(highlight), lineWidth: 2)
            let axis = Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: end, y: 0)) }
            if bearing != nil { context.stroke(axis, with: .color(highlight), lineWidth: 1.5) }
            else { context.stroke(axis, with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
            context.fill(Path(ellipseIn: CGRect(x: -2, y: -2, width: 4, height: 4)), with: .color(guide))
            if roundedEnd { context.fill(Path(ellipseIn: CGRect(x: end - 2, y: -2, width: 4, height: 4)), with: .color(guide)) }
        }
    }

    private var splinedShaftInputs: some View {
        precisionPanel(.dimensionedSplinedShaft, "Dimensioned Splined Shaft", action: positionedSplinedShaft) {
            Picker("Teeth", selection: $inputs.splinedTeeth) {
                ForEach(SketchDraft.splinedShaftTeethRange, id: \.self) { Text(String($0)).tag($0) }
            }.onChange(of: inputs.splinedTeeth) { _, _ in if inputIssue?.field == .splinedWidth || inputIssue?.field == .splinedRoot { inputIssue = nil } }
            enumPicker("Orientation", selection: $inputs.splinedOrientation)
                .onChange(of: inputs.splinedOrientation) { _, _ in if inputIssue?.field == .splinedAngle { inputIssue = nil } }
            precisionGrid {
                precisionRows([("Center X", "Splined shaft center X", .splinedX), ("Center Y", "Splined shaft center Y", .splinedY),
                               ("Root radius", "Spline root radius", .splinedRoot), ("Tip radius", "Spline tip radius", .splinedTip)])
                precisionRow("Tooth width", label: "Spline tooth width", input: .splinedWidth)
                    .help("Distance between the two parallel sides of each tooth.")
                if inputs.splinedOrientation == .toothAngle {
                    precisionRow("Tooth angle (°)", label: "Spline first tooth angle", input: .splinedAngle)
                        .help("Measure counterclockwise from +X to the first tooth centerline. Choose Tooth Right for 0°.")
                }
            }.onChange(of: inputs[.splinedRoot]) { _, _ in if inputIssue?.field == .splinedTip || inputIssue?.field == .splinedWidth { inputIssue = nil } }
            splinedShaftPreview
            captionNote("Tooth count is fixed at creation. Extrude for a shaft or cut through a hub for a matching bore.")
            Button("Add Splined Shaft", action: positionedSplinedShaft).disabled(document.isSolvingSketchDraft)
        }
    }

    @ViewBuilder private var splinedShaftPreview: some View {
        let unit = document.unit
        switch Result(catching: { try splinedShaftGeometry() }) {
        case .success(let shaft):
            let root = shaft.root.value, tip = shaft.tip.value
            let rows: [(String, String, String?)] = [
                ("Root Ø", unit.formatEditableLength(2 * root), nil), ("Tip Ø", unit.formatEditableLength(2 * tip), nil),
                ("Tooth depth", unit.formatEditableLength(tip - root), nil),
                ("Pitch angle", "\(Dimensions.formatAngle(2 * .pi / Double(inputs.splinedTeeth)))°", nil)
            ] + (shaft.angle.map { [("From +X", "\(Dimensions.formatAngle($0.value))°", nil as String?)] } ?? [])
            diagramSummary(width: 88, height: 88, rows: rows) {
                splineDiagram(root: root, tip: tip, width: shaft.width.value, teeth: inputs.splinedTeeth, angle: shaft.angle?.value ?? 0)
            }
            if shaft.angle != nil { captionNote("The highlighted tooth turns counterclockwise from +X. Choose Tooth Right for 0°.") }
        case .failure(let error): previewError(error)
        }
    }

    private func splineDiagram(root: Double, tip: Double, width: Double, teeth: Int, angle: Double) -> some View {
        let ink = style.linear, highlight = style.count, guide = style.secondary
        let pitch = 2 * Double.pi / Double(teeth), halfTip = asin(width / (2 * tip)), halfRoot = asin(width / (2 * root))
        return Canvas { context, size in
            let outer = Double(min(size.width, size.height)) / 2 - 4
            guard outer > 0 else { return }
            let inner = outer * root / tip
            context.translateBy(x: size.width / 2, y: size.height / 2); context.scaleBy(x: 1, y: -1)
            for radius in [inner, outer] {
                context.stroke(Path(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)),
                               with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            if angle > 0 {
                context.stroke(Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: outer + 3, y: 0)) },
                               with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                context.stroke(Path { $0.addRelativeArc(center: .zero, radius: inner * 0.55, startAngle: .radians(0), delta: .radians(angle)) },
                               with: .color(highlight), lineWidth: 1.5)
                context.rotate(by: .radians(angle))
            }
            var profile = Path()
            for i in 0..<teeth {
                let a = Double(i) * pitch
                profile.addRelativeArc(center: .zero, radius: outer, startAngle: .radians(a - halfTip), delta: .radians(2 * halfTip))
                profile.addRelativeArc(center: .zero, radius: inner, startAngle: .radians(a + halfRoot), delta: .radians(pitch - 2 * halfRoot))
            }
            profile.closeSubpath()
            context.fill(profile, with: .color(ink.opacity(0.2))); context.stroke(profile, with: .color(ink), lineWidth: 1.25)
            let lip = inner * cos(halfRoot), half = inner * sin(halfRoot)
            let firstTooth = Path {
                $0.move(to: CGPoint(x: lip, y: -half))
                $0.addRelativeArc(center: .zero, radius: outer, startAngle: .radians(-halfTip), delta: .radians(2 * halfTip))
                $0.addLine(to: CGPoint(x: lip, y: half)); $0.move(to: .zero); $0.addLine(to: CGPoint(x: outer, y: 0))
            }
            context.stroke(firstTooth, with: .color(highlight), lineWidth: 2)
            context.fill(Path(ellipseIn: CGRect(x: -2, y: -2, width: 4, height: 4)), with: .color(guide))
        }
    }

    private var arcInputs: some View {
        precisionPanel(.dimensionedArc, "Dimensioned Arc", action: positionedArc) {
            precisionGrid {
                precisionRows([("Center X", "Arc center X", .arcX), ("Center Y", "Arc center Y", .arcY),
                               ("Radius", "Arc radius", .arcRadius), ("Start angle (°)", "Arc start angle", .arcStart),
                               ("Sweep (°)", "Arc sweep", .arcSweep)])
            }
            arcPreview.frame(height: 84)
            captionNote("Measure from +X and sweep counterclockwise. Enter angles greater than 0° and less than 360°. Use 330° for −30°.")
            Button("Add Dimensioned Arc", action: positionedArc).disabled(document.isSolvingSketchDraft)
                .help("Add an editable center, radius and two angles. The arc can guide a Sweep or Path Pattern.")
        }
    }

    @ViewBuilder private var arcPreview: some View {
        if let arc = try? arcGeometry() {
            let radius = arc.radius.value, start = arc.start.value, sweep = arc.sweep.value
            diagramSummary(rows: [("End angle", "\(Dimensions.formatAngle(Curve.positiveAngle(start + sweep)))°", nil),
                                  ("Chord", document.unit.formatEditableLength(2 * radius * sin(sweep / 2)), nil),
                                  ("Arc length", document.unit.formatEditableLength(radius * sweep), nil)]) {
                arcDiagram(radius: radius, start: start, sweep: sweep)
            }
        } else { Text("Enter valid dimensions to preview the arc.").font(.caption).foregroundStyle(.secondary) }
    }

    private func arcDiagram(radius: Double, start: Double, sweep: Double, width: Double? = nil) -> some View {
        let ink = style.linear, guide = style.secondary, marker = style.count
        return Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let scale = (Double(min(size.width, size.height)) - 10) / (2 * radius + (width ?? 0)), r = radius * scale
            func point(_ angle: Double) -> CGPoint { CGPoint(x: center.x + r * cos(angle), y: center.y - r * sin(angle)) }
            let guides = Path { for angle in [0, start, start + sweep] { $0.move(to: center); $0.addLine(to: point(angle)) } }
            context.stroke(guides, with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            var path = Path(); path.addRelativeArc(center: center, radius: r, startAngle: .radians(-start), delta: .radians(-sweep))
            if let width {
                let outline = path.strokedPath(StrokeStyle(lineWidth: max(1, width * scale), lineCap: .round))
                context.fill(outline, with: .color(ink.opacity(0.2))); context.stroke(outline, with: .color(ink), lineWidth: 1.25)
                context.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            } else {
                context.stroke(path, with: .color(ink), lineWidth: 2.5)
                let first = point(start), angle = start + sweep, end = point(angle)
                context.fill(Path(ellipseIn: CGRect(x: first.x - 3, y: first.y - 3, width: 6, height: 6)), with: .color(marker))
                let arrow = Path { for d in [-0.5, 0.5] { $0.move(to: end); $0.addLine(to: CGPoint(x: end.x + 7 * sin(angle + d), y: end.y + 7 * cos(angle + d))) } }
                context.stroke(arrow, with: .color(ink), lineWidth: 2)
            }
        }
    }

    private var arcSlotInputs: some View {
        precisionPanel(.dimensionedArcSlot, "Dimensioned Arc Slot", action: positionedArcSlot) {
            precisionGrid {
                precisionRows([("Center X", "Arc slot center X", .arcSlotX), ("Center Y", "Arc slot center Y", .arcSlotY),
                               ("Path radius", "Arc slot path radius", .arcSlotRadius), ("Width", "Arc slot width", .arcSlotWidth),
                               ("Start angle (°)", "Arc slot start angle", .arcSlotStart), ("Sweep (°)", "Arc slot sweep", .arcSlotSweep)])
            }
            arcSlotPreview.frame(height: 84)
            captionNote("Start from +X and sweep counterclockwise. Both angles must be between 0° and 360°, excluding the endpoints. Use 330° for −30°.")
            Button("Add Dimensioned Arc Slot", action: positionedArcSlot).disabled(document.isSolvingSketchDraft)
        }
    }

    @ViewBuilder private var arcSlotPreview: some View {
        if let slot = try? arcSlotGeometry() {
            let radius = slot.path.value, width = slot.width.value, start = slot.start.value, sweep = slot.sweep.value
            diagramSummary(rows: [("Inner R", document.unit.formatEditableLength(radius - width / 2), nil),
                                  ("Outer R", document.unit.formatEditableLength(radius + width / 2), nil),
                                  ("Arc length", document.unit.formatEditableLength(radius * sweep), "Length along the centerline between the rounded ends.")]) {
                arcDiagram(radius: radius, start: start, sweep: sweep, width: width)
            }
        } else { Text("Enter valid dimensions to preview the slot.").font(.caption).foregroundStyle(.secondary) }
    }

    private var polygonInputs: some View {
        precisionPanel(.regularPolygon, "Regular Polygon", action: positionedRegularPolygon) {
            let acrossFlats = inputs.polygonSize == .inscribed && inputs.polygonSides.isMultiple(of: 2)
            let diameterLabel = acrossFlats ? "Across flats" : "Diameter"
            Picker("Sides", selection: $inputs.polygonSides) { ForEach(SketchDraft.polygonSideRange, id: \.self) { Text(String($0)).tag($0) } }
            enumPicker("Orientation", selection: $inputs.polygonOrientation)
                .onChange(of: inputs.polygonOrientation) { _, _ in if inputIssue?.field == .polygonAngle { inputIssue = nil } }
            enumPicker("Size by", selection: $inputs.polygonSize)
            precisionGrid {
                precisionRows([("Center X", "Polygon center X", .polygonX), ("Center Y", "Polygon center Y", .polygonY),
                               (diameterLabel, "Polygon \(diameterLabel.lowercased())", .polygonDiameter)])
                if inputs.polygonOrientation == .vertexAngle {
                    precisionRow("Vertex angle (°)", label: "Polygon first vertex angle", input: .polygonAngle)
                        .help("Measure counterclockwise from +X. Choose Vertex Right for 0°.")
                }
            }
            if inputs.polygonOrientation == .vertexAngle { polygonAnglePreview }
            Button("Add Regular Polygon", action: positionedRegularPolygon).disabled(document.isSolvingSketchDraft)
        }
    }

    @ViewBuilder private var polygonAnglePreview: some View {
        switch Result(catching: { try polygonGeometry() }) {
        case .success(let shape):
            if case .vertexAngle(let angle) = shape.direction {
                let radius = shape.radius.value, side = 2 * radius * sin(.pi / Double(inputs.polygonSides))
                diagramSummary(width: 88, height: 88,
                               rows: [("From +X", "\(Dimensions.formatAngle(angle.value))°", nil),
                                      ("Vertex radius", document.unit.formatEditableLength(radius), nil),
                                      ("Side length", document.unit.formatEditableLength(side), nil)]) {
                    polygonDiagram(sides: inputs.polygonSides, angle: angle.value)
                }
                captionNote("The highlighted vertex turns counterclockwise from +X. Choose Vertex Right for 0°.")
            }
        case .failure(let error): previewError(error, includeGeneralErrors: true)
        }
    }

    private func polygonDiagram(sides: Int, angle: Double) -> some View {
        let ink = style.linear, highlight = style.count, guide = style.secondary
        return Canvas { context, size in
            let radius = Double(min(size.width, size.height)) / 2 - 6
            guard radius > 0 else { return }
            context.translateBy(x: size.width / 2, y: size.height / 2); context.scaleBy(x: 1, y: -1)
            let vertices = (0..<sides).map { i -> CGPoint in
                let b = angle + 2 * .pi * Double(i) / Double(sides); return CGPoint(x: radius * cos(b), y: radius * sin(b))
            }
            let boundary = Path { $0.addLines(vertices); $0.closeSubpath() }
            context.fill(boundary, with: .color(ink.opacity(0.14))); context.stroke(boundary, with: .color(ink), lineWidth: 1.4)
            context.stroke(Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: radius + 5, y: 0)) },
                           with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            let bearing = Path {
                $0.addRelativeArc(center: .zero, radius: radius * 0.4, startAngle: .radians(0), delta: .radians(angle))
                $0.move(to: .zero); $0.addLine(to: vertices[0])
            }
            context.stroke(bearing, with: .color(highlight), lineWidth: 1.7)
            let tip = vertices[0]
            context.fill(Path(ellipseIn: CGRect(x: tip.x - 3, y: tip.y - 3, width: 6, height: 6)), with: .color(highlight))
        }
    }

    private func rectangleDirectionPicker(_ name: String, angled: Binding<Bool>) -> some View {
        Picker("\(name) orientation", selection: angled) { Text("Axis Aligned").tag(false); Text("At Angle").tag(true) }
            .pickerStyle(.segmented).labelsHidden().onChange(of: angled.wrappedValue) { _, _ in inputIssue = nil }
    }

    private func rectangleAngleRow(_ name: String, field: Input) -> some View {
        precisionRow("Width angle (°)", label: "\(name) width angle", input: field)
            .help("Turn the width counterclockwise from +X. Use Axis Aligned for 0° or enter 330° for −30°.")
    }

    nonisolated static func rectangleSpans(width: Double, height: Double, radius: Double, angle: Double) -> Point2 {
        let c = abs(cos(angle)), s = abs(sin(angle)), diameter = 2 * radius
        let w = width - diameter, h = height - diameter
        return Point2(w * c + h * s + diameter, h * c + w * s + diameter)
    }

    @ViewBuilder private func rectangleAnglePreview(placement: SketchDraft.RectanglePlacement,
                                                    dimensions: Result<RectangleGeometry, Error>) -> some View {
        switch dimensions {
        case .success(let size):
            if let angle = size.angle?.value {
                let width = size.width.value, height = size.height.value, radius = size.radius.value
                let spans = Self.rectangleSpans(width: width, height: height, radius: radius, angle: angle)
                diagramSummary(width: 88, height: 88,
                               rows: [("From +X", "\(Dimensions.formatAngle(angle))°", nil),
                                      ("X span", document.unit.formatEditableLength(spans.x), nil),
                                      ("Y span", document.unit.formatEditableLength(spans.y), nil)]) {
                    rectangleDiagram(width: width, height: height, radius: radius, angle: angle, placement: placement, spans: spans)
                }
                captionNote(placement == .center ? "Width turns counterclockwise from +X about the center."
                            : "Width turns counterclockwise from +X about the original lower-left corner.")
            }
        case .failure(let error): previewError(error)
        }
    }

    private func rectangleDiagram(width: Double, height: Double, radius: Double, angle: Double,
                                  placement: SketchDraft.RectanglePlacement, spans: Point2) -> some View {
        let ink = style.linear, highlight = style.count, guide = style.secondary
        let frame = placement == .center ? spans : Self.rectangleSpans(width: width, height: height, radius: 0, angle: angle)
        return Canvas { context, size in
            let scale = (Double(min(size.width, size.height)) - 12) / max(frame.x, frame.y)
            guard scale > 0 else { return }
            let w = width * scale, h = height * scale, projected = spans * scale
            context.translateBy(x: size.width / 2, y: size.height / 2); context.scaleBy(x: 1, y: -1)
            context.stroke(Path(CGRect(x: -projected.x / 2, y: -projected.y / 2, width: projected.x, height: projected.y)),
                           with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            context.rotate(by: .radians(angle))
            let box = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
            let profile = Path(roundedRect: box, cornerRadius: radius * scale)
            context.fill(profile, with: .color(ink.opacity(0.2))); context.stroke(profile, with: .color(ink), lineWidth: 1.25)
            let anchor = placement == .center ? CGPoint.zero : box.origin, end = CGPoint(x: w / 2, y: anchor.y)
            let length = min(5, (end.x - anchor.x) / 2)
            let arrow = Path {
                $0.move(to: anchor); $0.addLine(to: end)
                for sign in [CGFloat(-1), 1] { $0.move(to: end); $0.addLine(to: CGPoint(x: end.x - length, y: end.y + sign * length * 0.75)) }
            }
            context.stroke(arrow, with: .color(highlight), lineWidth: 2)
            context.fill(Path(ellipseIn: CGRect(x: anchor.x - 3, y: anchor.y - 3, width: 6, height: 6)), with: .color(highlight))
        }
    }

    private func rectangleAnchorPicker(_ name: String, selection: Binding<SketchDraft.RectanglePlacement>) -> some View {
        enumPicker("Anchor", selection: selection)
            .pickerStyle(.segmented).accessibilityLabel("\(name) anchor")
            .onChange(of: selection.wrappedValue) { _, _ in inputIssue = nil }
    }

    @ViewBuilder private func rectangleAnchorRows(_ name: String, placement: SketchDraft.RectanglePlacement,
                                                  x: Input, y: Input) -> some View {
        let prefix = placement == .center ? "Center" : "Lower-left"
        precisionRow("\(prefix) X", label: "\(name) \(prefix.lowercased()) X", input: x)
        precisionRow("\(prefix) Y", label: "\(name) \(prefix.lowercased()) Y", input: y)
    }

    private func precisionRow(_ title: String, label: String, input: Input) -> some View {
        GridRow { Text(title); numericField(label, input: input).labelsHidden() }
    }

    @ViewBuilder private var drivingDimensions: some View {
        let dimensions = session.visibleConstraints.filter { $0.kind.hasScalar || $0.kind == .fixPoint }
        if !dimensions.isEmpty {
            let cached = labelCache.labels(for: session.draft) { drivingDimensionLabels() }
            let belts = cached.belts, labels = cached.titles
            let lengths = beltLengths(belts, dimensions: dimensions)
            VStack(alignment: .leading, spacing: 7) {
                Text("Driving dimensions").font(.subheadline.weight(.semibold))
                ForEach(dimensions) { constraintLine($0, title: labels[$0.id]).id($0.id) }
                ForEach(Array(belts.enumerated()), id: \.element.centerDistance) { index, belt in
                    if let length = lengths[belt.centerDistance] {
                        LabeledContent("Belt \(index + 1) path length", value: document.unit.formatEditableLength(length))
                            .font(.callout).monospacedDigit()
                    }
                }
                Divider()
            }
        }
    }

    private func drivingDimensionLabels() -> SketchDimensionLabelCache.Labels {
        let belts = session.draft.dimensionedBelts()
        var titles = precisionDimensionLabels(belts: belts)
        for constraint in session.draft.constraints where constraint.kind.hasScalar || constraint.kind == .fixPoint {
            if titles[constraint.id] == nil { titles[constraint.id] = label(constraint) }
        }
        return (belts, titles)
    }

    private func beltLengths(_ belts: [SketchDraft.BeltDimensions], dimensions: [SketchConstraint]) -> [CADID: Double] {
        guard !belts.isEmpty else { return [:] }
        var values: [CADID: Double] = [:], lengths: [CADID: Double] = [:]
        for dimension in dimensions {
            if case .scalar(let value) = dimension.value { values[dimension.id] = value }
        }
        for belt in belts {
            guard let first = values[belt.firstRadius], let second = values[belt.secondRadius],
                  let distance = values[belt.centerDistance] else { continue }
            lengths[belt.centerDistance] = try? SketchDraft.beltPathLength(firstRadius: first, secondRadius: second,
                                                                          centerDistance: distance)
        }
        return lengths
    }

    private func precisionDimensionLabels(belts: [SketchDraft.BeltDimensions]) -> [CADID: String] {
        var labels: [CADID: String] = [:]
        func assign(_ prefix: String, _ pairs: [(CADID?, String)]) {
            for (id, suffix) in pairs { if let id { labels[id] = "\(prefix) \(suffix)" } }
        }
        for (kind, pockets) in [("Dogbone", session.draft.dimensionedDogboneRectangles()), ("T-bone", session.draft.dimensionedTBoneRectangles())] {
            for (i, p) in pockets.enumerated() {
                assign("\(kind) \(i + 1)", [(p.anchor, "anchor"), (p.width, "nominal width"), (p.height, "nominal height"), (p.radius, "cutter radius")])
            }
        }
        for (i, r) in session.draft.angledRoundedRectangles().enumerated() {
            assign("Rounded rectangle \(i + 1)", [(r.anchor, "anchor"), (r.width, "width"), (r.height, "height"), (r.radius, "radius"), (r.angle, "width angle")])
        }
        for (i, r) in session.draft.angledRectangles().enumerated() {
            assign("Rectangle \(i + 1)", [(r.anchor, "anchor"), (r.width, "width"), (r.height, "height"), (r.angle, "width angle")])
        }
        for (i, p) in session.draft.angledRegularPolygons().enumerated() {
            assign("Polygon \(i + 1)", [(p.anchor, "center"), (p.radius, "vertex radius"), (p.angle, "vertex angle")])
        }
        for (i, s) in session.draft.dimensionedSplinedShafts().enumerated() {
            assign("Spline \(i + 1)", [(s.anchor, "center (\(s.teeth) teeth)"), (s.rootRadius, "root radius"), (s.tipRadius, "tip radius"), (s.width, "tooth width"), (s.angle, "tooth angle")])
        }
        for (i, h) in session.draft.dimensionedKeyholes().enumerated() {
            assign("Keyhole \(i + 1)", [(h.anchor, "head center"), (h.radius, "head radius"), (h.width, "neck width"), (h.centerDistance, "center distance")])
        }
        for (i, b) in belts.enumerated() {
            assign("Belt \(i + 1)", [(b.anchor, "first center"), (b.firstRadius, "pulley 1 radius"), (b.secondRadius, "pulley 2 radius"), (b.centerDistance, "center distance")])
        }
        for (i, k) in session.draft.dimensionedKeyways().enumerated() {
            assign("Keyway \(i + 1)", [(k.anchor, "center"), (k.radius, "radius"), (k.width, "width"), (k.offset, "center to floor"), (k.angle, "angle")])
        }
        let arcs = session.draft.dimensionedArcs()
        if !arcs.isEmpty {
            let numbers = Dictionary(uniqueKeysWithValues: session.draft.entities.enumerated().map { ($1.id, $0 + 1) })
            for a in arcs {
                if let n = numbers[a.arc] {
                    assign("Arc \(n)", [(a.anchor, "center"), (a.radius, "radius"), (a.startAngle, "start angle"), (a.sweep, "sweep")])
                }
            }
        }
        return labels
    }

    @ViewBuilder private var projectedEdges: some View {
        if !session.projectedEdges.isEmpty {
            let sources = document.sketchProjectionSources(for: session)
            VStack(alignment: .leading, spacing: 6) {
                let linked = session.projectedEntities
                let selected = linked.intersection(tools.selection.compactMap(\.entityId))
                let group = selected.isEmpty ? linked : selected
                HStack {
                    Text("Projected Edges").font(.subheadline.weight(.semibold))
                    Spacer()
                    Menu(selected.isEmpty ? "All (\(linked.count))" : "Selected (\(group.count))") {
                        Button("Replace Boundary…") { document.beginSketchProjection(replacing: group, faceBoundary: true) }
                            .disabled(!document.canProjectSketchFaceBoundary)
                        Button("Make Independent") { document.makeSketchProjectionsIndependent(group) }
                            .disabled(!document.canVisitSketchProjectionSource)
                    }.fixedSize().help("Select linked curves in the sketch or clear the selection to work on all links.")
                }
                ForEach(session.projectedEdges.indices, id: \.self) { index in
                    if case .projectedEdge(let body, let key, let entity) = session.projectedEdges[index] {
                        projectedEdgeRow(body, key: key, entity: entity, source: sources[entity], number: index + 1)
                    }
                }
            }
        }
    }

    private func projectedEdgeRow(_ body: BodyVersion, key: String, entity: CADID,
                                  source: SceneDocument.SketchProjectionSource?, number: Int) -> some View {
        let edgeLabel = document.projectedEdgeLabel(body, key: key)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button { tools.select(SketchRef(entity, .entity), additive: false) } label: {
                    Text(edgeLabel).foregroundStyle(style.linear).lineLimit(1)
                }.buttonStyle(.plain).help(edgeLabel)
                Spacer(minLength: 4)
                Label("Linked", systemImage: "link")
                    .font(.caption2.weight(.medium)).foregroundStyle(style.linear).fixedSize()
                Menu {
                    Button("Finish & Edit Source Sketch…") { finish(editingSourceOf: entity) }
                        .disabled(source?.sketch == nil || !document.canEditSketchProjectionSource)
                        .help("Finish this sketch through the normal checks before editing the source sketch.")
                    Divider()
                    Button("Replace Edge…") { document.beginSketchProjection(replacing: entity) }.disabled(!document.canProjectSketchEdge)
                    Button("Make Independent") { document.makeSketchProjectionIndependent(entity) }
                    Button("Remove Projection", role: .destructive) { document.deleteSketchCurves([entity]) }
                        .disabled(!document.canDeleteSketchCurves)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuIndicator(.hidden).fixedSize().accessibilityLabel("Projected edge actions \(number)").disabled(document.isWorking)
            }
            HStack(spacing: 6) {
                if let source {
                    let origin = source.sketch.map { "\(source.featureName) · \($0.name)" } ?? source.featureName
                    Text(origin).foregroundStyle(.secondary).lineLimit(1).help(origin)
                    Spacer(minLength: 4)
                    Button("Show Source", systemImage: "scope") { document.showSketchProjectionSource(entity) }
                        .fixedSize().disabled(!document.canVisitSketchProjectionSource)
                } else {
                    Text("Replace the edge to repair this link.").foregroundStyle(style.invalid)
                }
            }.font(.caption)
        }
    }

    @ViewBuilder private var outlineOffsets: some View {
        if !session.draft.outlineOffsets.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text("Outline Offsets").font(.subheadline.weight(.semibold))
                ForEach(Array(session.draft.outlineOffsets.enumerated()), id: \.element.id) { index, link in
                    let length = document.unit.formatEditableLength(link.distance), dir = link.outward ? "Outward" : "Inward"
                    linkedOperationRow("\(dir) · \(length)", icon: "link", editHelp: "Edit the linked offset’s distance or direction",
                                       editAccessibility: "Edit offset \(index + 1), \(dir), \(length)",
                                       editDisabled: !document.canBeginSketchOutline,
                                       menuAccessibility: "Outline offset actions \(index + 1)",
                                       menuDisabled: document.isWorking || document.isSolvingSketchDraft,
                                       removeTitle: "Remove Offset", removeHelp: "Remove this offset and any offsets based on it.",
                                       removeDisabled: !document.canDeleteSketchCurves,
                                       edit: { document.editSketchOutline(link.id) },
                                       detach: { document.makeSketchOutlineIndependent(link.id) },
                                       remove: { document.removeSketchOutline(link.id) })
                    if let formula = session.dimensionFormulas[.outlineOffset(link.id)] {
                        Text(formula.localized()).font(.caption.monospaced()).foregroundStyle(style.secondary).lineLimit(2)
                    }
                }
                Divider()
            }
        }
    }

    @ViewBuilder private var linkedMirrors: some View {
        let links = session.draft.mirrorLinks
        if !links.isEmpty {
            let active = Set(session.draft.entities.map(\.id))
            VStack(alignment: .leading, spacing: 7) {
                Text("Linked Mirrors").font(.subheadline.weight(.semibold))
                ForEach(Array(links.enumerated()), id: \.element.id) { index, link in
                    let axisLabel = session.draft.entities.firstIndex { $0.id == link.axisID }.map { "Line \($0 + 1)" } ?? "Unavailable axis"
                    let count = link.sourceIDs.count, detail = count == 1 ? "1 curve" : "\(count) curves"
                    linkedOperationRow("\(axisLabel) · \(detail)", icon: "arrow.left.and.right", editHelp: "Change the linked mirror axis",
                                       editAccessibility: "Edit Linked Mirror \(index + 1), \(axisLabel), \(detail)",
                                       editDisabled: !document.canEditSketchMirror,
                                       menuAccessibility: "Linked mirror actions \(index + 1)", menuDisabled: !document.canEditSketchMirror,
                                       detachDisabled: !link.outputIDs.isSubset(of: active),
                                       removeTitle: "Remove Mirror", removeHelp: "Keep the source and remove its reflected copies.",
                                       edit: { document.editSketchMirror(link.id) },
                                       detach: { document.makeSketchMirrorIndependent(link.id) },
                                       remove: { document.removeSketchMirror(link.id) })
                }
                Divider()
            }
        }
    }

    @ViewBuilder private var sketchPatterns: some View {
        let rectangular = session.draft.rectangularPatterns, circular = session.draft.circularPatterns
        if !rectangular.isEmpty || !circular.isEmpty {
            let active = Set(session.draft.entities.map(\.id))
            VStack(alignment: .leading, spacing: 7) {
                Text("Sketch Patterns").font(.subheadline.weight(.semibold))
                ForEach(Array(rectangular.enumerated()), id: \.element.id) { index, link in
                    let angle = link.angle == 0 && session.dimensionFormulas[.pattern(link.id, .gridAngle)] == nil
                        ? "" : " · \(LengthUnit.formatAngle(link.angle))"
                    sketchPatternRow(id: link.id, number: index + 1, title: "\(link.columns) × \(link.rows) Rectangular\(angle)",
                                     kind: .rectangular, detail: "\(link.columns) columns, \(link.rows) rows\(angle)",
                                     outputs: link.outputIDs, active: active)
                }
                ForEach(Array(circular.enumerated()), id: \.element.id) { index, link in
                    let sweep = Dimensions.formatAngle(link.sweep)
                    sketchPatternRow(id: link.id, number: rectangular.count + index + 1, title: "\(link.count) Circular · \(sweep)°",
                                     kind: .circular, detail: "\(link.count) circular instances, \(sweep) degrees",
                                     outputs: link.outputIDs, active: active)
                }
                Divider()
            }
        }
    }

    private func sketchPatternRow(id: CADID, number: Int, title: String, kind: SketchPatternDraft.Kind,
                                  detail: String, outputs: Set<CADID>, active: Set<CADID>) -> some View {
        linkedOperationRow(title, icon: kind.symbol, editHelp: "Edit the sketch pattern",
                           editAccessibility: "Edit Pattern \(number), \(detail)", editDisabled: !document.canEditSketchPattern,
                           menuAccessibility: "Pattern actions \(number)", menuDisabled: !document.canEditSketchPattern,
                           detachDisabled: !outputs.isSubset(of: active), removeTitle: "Remove Pattern",
                           removeHelp: "Keep the source and remove all of this pattern’s copies.",
                           edit: { document.editSketchPattern(id) }, detach: { document.makeSketchPatternIndependent(id) },
                           remove: { document.removeSketchPattern(id) })
    }

    private func linkedOperationRow(_ title: String, icon: String, editHelp: String, editAccessibility: String,
                                    editDisabled: Bool, menuAccessibility: String, menuDisabled: Bool,
                                    detachDisabled: Bool = false, removeTitle: String, removeHelp: String,
                                    removeDisabled: Bool = false, edit: @escaping () -> Void,
                                    detach: @escaping () -> Void, remove: @escaping () -> Void) -> some View {
        HStack {
            Button(action: edit) { Label(title, systemImage: icon).foregroundStyle(style.linear) }
                .buttonStyle(.plain).help(editHelp).accessibilityLabel(editAccessibility).disabled(editDisabled)
            Spacer(minLength: 4)
            Menu {
                Button("Make Independent", action: detach).disabled(detachDisabled)
                Button(removeTitle, role: .destructive, action: remove).disabled(removeDisabled).help(removeHelp)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuIndicator(.hidden).fixedSize().accessibilityLabel(menuAccessibility).disabled(menuDisabled)
        }
    }

    private var entities: some View {
        let projected = session.projectedEntities, linked = session.linkedEntities
        let linkedSources = Set(session.draft.outlineOffsets.flatMap(\.sourceIDs) + session.draft.rectangularPatterns.flatMap(\.sourceIDs)
                                + session.draft.circularPatterns.flatMap(\.sourceIDs)
                                + session.draft.mirrorLinks.flatMap { $0.sourceIDs + [$0.axisID] })
        return VStack(alignment: .leading, spacing: 5) {
            HStack { referenceSelection("Origin", reference: .origin, highlighted: tools.selection.contains(.origin)) }
                .onHover { highlight(.origin, hovering: $0) }
            ForEach(Array(session.draft.entities.enumerated()), id: \.element.id) { index, entity in
                let title = "\(entity.curve.kind.rawValue.capitalized) \(index + 1)", reference = entity.wholeReference
                if case .point(let position) = entity.curve {
                    pointEntityRow(title, reference: reference, position: position, linked: linked.contains(entity.id),
                                   hasLinkedCopies: linkedSources.contains(entity.id))
                } else {
                    curveEntityRow(title, entity: entity, index: index, projected: projected.contains(entity.id),
                                   linked: linked.contains(entity.id), hasLinkedCopies: linkedSources.contains(entity.id))
                }
            }
        }
        .onChange(of: tools.selection, initial: true) { _, selection in
            expandedPoints.formUnion(selection.filter { $0.role != .entity && $0.role != .point }.compactMap(\.entityId))
        }
        .popover(item: $pointCoordinateRequest) { request in
            SketchPointCoordinateEditor(position: request.position, unit: document.unit, parameters: document.parameterValues,
                                        limit: session.draft.coordinateSpace.coordinateLimit) { x, y in
                fixPointCoordinates(request, x: x, y: y)
            } cancel: { pointCoordinateRequest = nil }
        }
    }

    private func curveEntityRow(_ title: String, entity: SketchEntity, index: Int, projected: Bool,
                                linked: Bool, hasLinkedCopies: Bool) -> some View {
        let reference = entity.wholeReference
        let expanded = $expandedPoints[includes: entity.id]
        return DisclosureGroup(isExpanded: expanded) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(entity.pointHandles, id: \.reference) { handle in
                    let role = handle.reference.role.pointLabel
                    HStack(spacing: 6) {
                        referenceSelection(role, reference: handle.reference,
                                           highlighted: tools.selection.contains(handle.reference),
                                           name: "\(title) \(role)", detail: handle.position.formattedCoordinates(in: document.unit))
                    }.onHover { highlight(handle.reference, hovering: $0) }
                }
            }.padding(.leading, 8)
        } label: {
            HStack {
                referenceSelection(title, reference: reference, highlighted: tools.selection.contains { $0.entityId == entity.id })
                if projected || linked {
                    Image(systemName: "link").foregroundStyle(style.linear)
                        .help(linked ? "Edit the linked operation to change this copy."
                              : entity.construction ? "Linked construction geometry" : "Linked profile geometry")
                }
                if !linked {
                    Button {
                        document.editSketch { draft in
                            if let match = draft.entities.firstIndex(where: { $0.id == entity.id }) {
                                draft.entities[match].construction.toggle()
                            }
                        }
                    } label: { Image(systemName: entity.construction ? "line.diagonal" : "pencil.line") }
                    .help("Toggle construction geometry").accessibilityLabel("Construction for \(entity.curve.kind.rawValue) \(index + 1)")
                    Button(role: .destructive) { document.deleteSketchCurves([entity.id]) } label: { Image(systemName: "trash") }
                        .disabled(!document.canDeleteSketchCurves)
                        .help(hasLinkedCopies ? "Delete this curve and the linked copies that depend on it."
                              : "Delete this curve and any attached constraints.")
                        .accessibilityLabel("Delete \(entity.curve.kind.rawValue) \(index + 1)")
                }
            }.onHover { highlight(reference, hovering: $0) }
        }
    }

    private func pointEntityRow(_ title: String, reference: SketchRef, position: Point2, linked: Bool,
                                hasLinkedCopies: Bool) -> some View {
        let fix = session.draft.constraints.first { $0.kind == .fixPoint && $0.refs == [reference] }
        return HStack(spacing: 6) {
            Image(systemName: "diamond").foregroundStyle(style.secondary).accessibilityHidden(true)
            referenceSelection(title, reference: reference, highlighted: tools.selection.contains(reference),
                               detail: position.formattedCoordinates(in: document.unit))
            if linked {
                Image(systemName: "link").foregroundStyle(style.linear).help("Edit the linked operation to change this copy.")
            } else if let id = reference.entityId {
                Button {
                    tools.select(reference, additive: false)
                    if let fix { tools.focus(fix.id) }
                    else { pointCoordinateRequest = PointCoordinateRequest(reference: reference, position: position) }
                } label: { Image(systemName: "scope") }
                    .buttonStyle(.borderless).disabled(document.isWorking || document.isSolvingSketchDraft)
                    .help(fix == nil ? "Fix point coordinates" : "Edit fixed point coordinates")
                    .accessibilityLabel(fix == nil ? "Fix coordinates for \(title)" : "Edit coordinates for \(title)")
                Button(role: .destructive) { document.deleteSketchCurves([id]) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).disabled(!document.canDeleteSketchCurves)
                    .help(hasLinkedCopies ? "Delete this point and its linked copies." : "Delete this point and any attached constraints.")
                    .accessibilityLabel("Delete \(title)")
            }
        }.onHover { highlight(reference, hovering: $0) }
    }

    private func fixPointCoordinates(_ request: PointCoordinateRequest, x: SketchDimensionInput, y: SketchDimensionInput) {
        pointCoordinateRequest = nil
        let point = request.reference
        let constraint = SketchConstraint(.fixPoint, [point], .point(Point2(x.value, y.value)))
        pendingPointConstraint = constraint.id
        document.editSketchWithFormulas { draft, formulas in
            guard draft.point(point) == request.position,
                  !draft.constraints.contains(where: { $0.kind == .fixPoint && $0.refs == [point] }) else {
                throw SketchError.invalid("The point changed. Reopen its coordinates.")
            }
            draft.constraints.append(constraint)
            formulas.linkPoint(constraint.id, x: x, y: y)
        }
    }

    private func highlight(_ reference: SketchRef, hovering: Bool) {
        if hovering { tools.highlightedReference = reference }
        else if tools.highlightedReference == reference { tools.highlightedReference = nil }
    }

    @ViewBuilder private func referenceSelection(_ title: String, reference: SketchRef, highlighted: Bool,
                                                  name: String? = nil, detail: String? = nil) -> some View {
        let selected = tools.selection.contains(reference), name = name ?? title
        Button(title) { tools.select(reference, additive: NSEvent.modifierFlags.contains(.shift)) }
            .buttonStyle(.borderless).foregroundStyle(highlighted ? Color.accentColor : Color.primary)
            .accessibilityLabel(name).accessibilityAddTraits(selected ? .isSelected : [])
        Spacer()
        if let detail { Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1) }
        Button { tools.select(reference, additive: true) } label: {
            Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle")
        }
        .buttonStyle(.borderless)
        .help(selected ? "Remove \(name) from selection" : "Add \(name) to selection")
        .accessibilityLabel(selected ? "Deselect \(name)" : "Add \(name) to selection")
    }

    private var constraints: some View {
        VStack(alignment: .leading, spacing: 7) {
            SketchConstraintMenu(document: document, tools: tools, session: session)
            ForEach(session.visibleConstraints.filter { !$0.kind.hasScalar && $0.kind != .fixPoint }) {
                constraintLine($0).id($0.id)
            }
        }
    }

    private func constraintLine(_ constraint: SketchConstraint, title: String? = nil) -> some View {
        let id = constraint.id
        let draft = Binding(get: { dimensionDrafts[id] ?? SketchDimensionDraft() }, set: { update in
            if let failure = dimensionFailure, failure.constraint == id,
               dimensionDrafts[id]?[failure.field] != update[failure.field] { dimensionFailure = nil }
            dimensionDrafts[id] = update.isEmpty ? nil : update
        })
        return ConstraintLine(constraint: constraint, label: title ?? label(constraint), unit: document.unit,
                              draft: draft, failure: dimensionFailure?.constraint == id ? dimensionFailure : nil,
                              formulas: session.dimensionFormulas,
                              coordinateLimit: session.draft.coordinateSpace.coordinateLimit,
                              color: constraint.kind == .angle ? style.count : style.linear,
                              invalidColor: style.invalid,
                              rejection: { field in
            if case .point = constraint.value { return document.sketchEditFeedback.message(for: .coordinate(id, field == .first ? 0 : 1)) }
            return field == .first ? document.sketchEditFeedback.message(for: .scalar(id)) : nil
        },
                              focused: tools.focusedConstraint == id, highlighted: tools.highlightedConstraint == id,
                              focusRequest: tools.focusRequest, select: { tools.focus(id) }, cancel: document.cancelCommand,
                              commit: { commitDimension(constraint, submittedField: $0) },
                              scrubCoordinate: { axis, value, gesture in
            inputIssue = nil; draft.wrappedValue[axis == 0 ? .first : .second] = nil
            document.scrubSketchCoordinate(id, axis: axis, to: value, gesture: gesture)
        }) { replacement, scrubbing, gesture in
            inputIssue = nil; draft.wrappedValue = .init()
            document.replaceSketchConstraint(id, with: replacement, scrubbing: scrubbing, gesture: gesture)
        }
        .onHover { hovering in
            if hovering { tools.highlightedConstraint = id }
            else if tools.highlightedConstraint == id { tools.highlightedConstraint = nil }
        }
    }

    private func commitDimension(_ constraint: SketchConstraint, submittedField: SketchDimensionDraft.Field?) {
        inputIssue = nil
        if dimensionFailure?.constraint == constraint.id { dimensionFailure = nil }
        do {
            guard let draft = dimensionDrafts[constraint.id], let edit = try dimensionEdit(draft, for: constraint) else {
                dimensionDrafts[constraint.id] = nil
                document.clearRejectedSketchEdit(for: constraint.id, field: submittedField.map { $0.address(in: constraint) })
                return
            }
            document.applySketchDimension(constraint.id, edit: edit)
        } catch let failure as SketchDimensionDraft.Failure { dimensionFailure = failure }
        catch { document.report(error) }
    }

    private func label(_ constraint: SketchConstraint) -> String {
        if constraint.kind == .length, let id = constraint.refs.first?.entityId,
           let entity = session.draft.entities.first(where: { $0.id == id }), case .line(let a, let b) = entity.curve {
            if entity.construction { return "Construction length" }
            if abs(a.y - b.y) < 1e-6 { return "Width" }
            if abs(a.x - b.x) < 1e-6 { return "Height" }
        }
        if let ref = constraint.refs.first, let id = ref.entityId,
           let index = session.draft.entities.firstIndex(where: { $0.id == id }) {
            switch session.draft.entities[index].curve.kind {
            case .line where constraint.kind == .fixPoint && ref.role == .entity: return "Midpoint"
            case .point where constraint.kind == .fixPoint: return "Point \(index + 1) Coordinates"
            case .circle:
                if constraint.kind == .fixPoint { return "Circle \(index + 1) center" }
                if constraint.kind == .radius { return "Circle \(index + 1) radius" }
            case .spline where constraint.kind == .fixPoint: return "Spline \(index + 1) · \(ref.role.pointLabel)"
            default: break
            }
        }
        return constraint.kind == .fixPoint ? "Anchor" : constraint.kind.title
    }

    private struct RectangleGeometry {
        let width, height: SketchDimensionInput
        let angle: SketchDimensionInput?
        var radius = SketchDimensionInput(value: 0)
    }

    private func rectangleGeometry() throws -> RectangleGeometry {
        let width = try length(.width, label: "width", range: SketchConstraint.linearDimensionRange)
        let height = try length(.height, label: "height", range: SketchConstraint.linearDimensionRange)
        let angle = inputs.rectangleAngled ? try precisionAngle(.rectangleAngle) : nil
        return RectangleGeometry(width: width, height: height, angle: angle)
    }

    private func position(_ xField: Input, _ yField: Input, label: String = "center",
                          perform: (SketchDimensionInput, SketchDimensionInput) throws -> Void) {
        guard !document.isSolvingSketchDraft else { return }
        attempt {
            let limit = session.draft.coordinateSpace.coordinateLimit
            let x = try length(xField, label: "\(label) X", range: -limit...limit)
            let y = try length(yField, label: "\(label) Y", range: -limit...limit)
            try perform(x, y)
        }
    }

    private func positionedRectangle() {
        let placement = inputs.rectanglePlacement
        position(.rectangleX, .rectangleY, label: placement == .center ? "center" : "lower-left") { x, y in
            let size = try rectangleGeometry()
            document.addDimensionedRectangle(anchorX: x, anchorY: y, placement: placement, width: size.width,
                                             height: size.height, angle: size.angle)
        }
    }

    private func roundedRectangleGeometry() throws -> RectangleGeometry {
        let width = try length(.roundedWidth, label: "width", range: SketchConstraint.linearDimensionRange)
        let height = try length(.roundedHeight, label: "height", range: SketchConstraint.linearDimensionRange)
        let radius = try length(.roundedRadius, label: "corner radius", range: Curve.supportedRadiusRange)
        guard 2 * radius.value + SketchConstraint.linearDimensionRange.lowerBound <= min(width.value, height.value) else {
            throw InputIssue(field: .roundedRadius, message: "Leave at least 0.001 mm of straight edge between rounded corners.")
        }
        let angle = inputs.roundedAngled ? try precisionAngle(.roundedAngle) : nil
        return RectangleGeometry(width: width, height: height, angle: angle, radius: radius)
    }

    private func positionedRoundedRectangle() {
        let placement = inputs.roundedPlacement
        position(.roundedX, .roundedY, label: placement == .center ? "center" : "lower-left") { x, y in
            let size = try roundedRectangleGeometry()
            document.addDimensionedRoundedRectangle(anchorX: x, anchorY: y, placement: placement, width: size.width,
                                                    height: size.height, radius: size.radius, angle: size.angle)
        }
    }

    private func dogboneGeometry() throws -> (width: SketchDimensionInput, height: SketchDimensionInput, cutter: SketchDimensionInput) {
        let lengths = SketchConstraint.linearDimensionRange, radii = Curve.supportedRadiusRange
        let width = try length(.dogboneWidth, label: "width", range: lengths)
        let height = try length(.dogboneHeight, label: "height", range: lengths)
        let cutter = try length(.dogboneCutter, label: "cutter diameter",
                                range: (2 * radii.lowerBound)...((lengths.upperBound - lengths.lowerBound) / sqrt(2.0)))
        let axis = inputs.tBoneAxis
        let minimum = (axis == nil ? sqrt(2.0) : 2) * cutter.value + lengths.lowerBound
        let wallLength = switch axis {
        case .horizontal: height.value
        case .vertical: width.value
        case nil: min(width.value, height.value)
        }
        guard wallLength >= minimum else {
            let step = document.unit.multiplier / 1_000_000
            let size = document.unit.formatEditableLength(ceil(minimum / step) * step)
            let side = axis == nil ? "each side" : (axis == .horizontal ? "the height" : "the width")
            throw InputIssue(field: .dogboneCutter, message: "Use a smaller cutter or keep \(side) at least \(size) long to separate the reliefs.")
        }
        if let axis, (axis == .horizontal ? width.value : height.value) < cutter.value {
            let side = axis == .horizontal ? "width" : "height"
            throw InputIssue(field: .dogboneCutter, message: "The cutter diameter must fit within the nominal \(side).")
        }
        return (width, height, cutter)
    }

    private func positionedDogbonePocket() {
        let placement = inputs.dogbonePlacement
        position(.dogboneX, .dogboneY, label: placement == .center ? "center" : "lower-left") { x, y in
            let pocket = try dogboneGeometry()
            document.addDogbonePocket(anchorX: x, anchorY: y, placement: placement,
                                      width: pocket.width, height: pocket.height, cutterDiameter: pocket.cutter,
                                      tBoneAxis: inputs.tBoneAxis)
        }
    }

    private func polygonGeometry() throws -> (radius: SketchDimensionInput, direction: SceneDocument.PolygonDirection) {
        let divisor = inputs.polygonSize.diameterFactor(sides: inputs.polygonSides), r = Curve.supportedRadiusRange
        let diameter = try length(.polygonDiameter, label: "polygon diameter",
                                  range: (divisor * r.lowerBound)...(divisor * r.upperBound))
        let direction: SceneDocument.PolygonDirection
        switch inputs.polygonOrientation {
        case .flatBottom: direction = .preset(.flatBottom)
        case .vertexRight: direction = .preset(.vertexRight)
        case .vertexAngle: direction = .vertexAngle(try precisionAngle(.polygonAngle))
        }
        return (try diameter.divided(by: divisor), direction)
    }

    private func positionedRegularPolygon() {
        position(.polygonX, .polygonY) { x, y in
            let shape = try polygonGeometry()
            document.addRegularPolygon(centerX: x, centerY: y, radius: shape.radius, sides: inputs.polygonSides,
                                       direction: shape.direction)
        }
    }

    private func positionedCircle() {
        attempt {
            let space = session.draft.coordinateSpace, limit = space.coordinateLimit
            let x = try length(.centerX, label: "center X", range: -limit...limit)
            let y = try length(.centerY, label: "center Y", range: -limit...limit)
            let radius = try length(.positionedDiameter, label: "diameter", range: 0.002...200_000).asRadius()
            var addition = SketchDraft(coordinateSpace: space)
            let id = try addition.positionedCircle(center: Point2(x.value, y.value), radius: radius.value)
            appendDraft(addition) { formulas in
                for constraint in addition.constraints {
                    if constraint.kind == .fixPoint {
                        formulas.linkPoint(constraint.id, x: x, y: y)
                    }
                    if constraint.kind == .radius { formulas[.scalar(constraint.id)] = radius.formula }
                }
            }
            tools.select(SketchRef(id, .entity), additive: false)
        }
    }

    private func centeredCircle() {
        attempt {
            let radius = try length(.centeredDiameter, label: "diameter", range: 0.002...200_000).asRadius()
            let points = tools.selection.filter { session.draft.point($0) != nil }
            document.editSketchWithFormulas { draft, formulas in
                let start = draft.constraints.count
                if points.count == 2 { try draft.centeredCircle(between: points[0], and: points[1], radius: radius.value) }
                else {
                    guard let (first, opposite) = draft.dimensionedRectangleDiagonal else { throw SketchError.invalid("Select two opposite sketch points.") }
                    try draft.centeredCircle(between: first, and: opposite, radius: radius.value)
                }
                if let linked = draft.constraints[start...].first(where: { $0.kind == .radius }) { formulas[.scalar(linked.id)] = radius.formula }
            }
        }
    }

    private func precisionAngle(_ field: Input) throws -> SketchDimensionInput {
        let input: SketchDimensionInput
        do { input = try SketchDimensionInput(inputs[field], kind: .angle, unit: document.unit, parameters: document.parameterValues) }
        catch { throw InputIssue(field: field, message: error.localizedDescription) }
        guard SketchConstraint.Kind.angle.acceptsScalar(input.value) else {
            throw InputIssue(field: field, message: SketchConstraint.Kind.angle.scalarRangeMessage)
        }
        return input
    }

    private func shaftGeometry() throws -> (diameter: SketchDimensionInput, offset: SketchDimensionInput) {
        let r = Curve.supportedRadiusRange
        let diameter = try length(.shaftDiameter, label: "shaft diameter",
                                  range: (4 * r.lowerBound)...(2 * r.upperBound))
        let offset = try length(.shaftOffset, label: "center-to-flat distance",
                                range: r.lowerBound...(diameter.value / 2 - r.lowerBound))
        return (diameter, offset)
    }

    private func positionedShaft() {
        position(.shaftX, .shaftY) { x, y in
            let shaft = try shaftGeometry()
            document.addDimensionedShaft(centerX: x, centerY: y, diameter: shaft.diameter, flatOffset: shaft.offset,
                                         flat: inputs.shaftDirection, doubleFlat: inputs.shaftDouble)
        }
    }

    private func keyholeGeometry() throws -> (diameter: SketchDimensionInput, width: SketchDimensionInput, distance: SketchDimensionInput) {
        let radii = Curve.supportedRadiusRange, lengths = SketchConstraint.linearDimensionRange
        let minWidth = 2 * radii.lowerBound
        let diameter = try length(.keyholeDiameter, label: "head diameter",
                                  range: (minWidth + lengths.lowerBound)...(2 * radii.upperBound))
        let width = try length(.keyholeWidth, label: "neck width",
                               range: minWidth...(diameter.value - lengths.lowerBound))
        let distance = try length(.keyholeDistance, label: "center distance",
                                  range: (diameter.value / 2 + lengths.lowerBound)...lengths.upperBound)
        return (diameter, width, distance)
    }

    private func positionedKeyhole() {
        position(.keyholeX, .keyholeY, label: "head center") { x, y in
            let hole = try keyholeGeometry()
            document.addDimensionedKeyhole(centerX: x, centerY: y, diameter: hole.diameter, width: hole.width,
                                           centerDistance: hole.distance, side: inputs.keyholeSide)
        }
    }

    private func beltGeometry() throws -> (first: SketchDimensionInput, second: SketchDimensionInput,
                                           distance: SketchDimensionInput, pathLength: Double) {
        let radii = Curve.supportedRadiusRange, lengths = SketchConstraint.linearDimensionRange
        let diameters = (2 * radii.lowerBound)...(2 * radii.upperBound)
        let first = try length(.beltFirstDiameter, label: "first pulley diameter", range: diameters)
        let second = try length(.beltSecondDiameter, label: "second pulley diameter", range: diameters)
        let distance = try length(.beltDistance, label: "center distance", range: lengths)
        let pathLength: Double
        do {
            pathLength = try SketchDraft.beltPathLength(firstRadius: first.value / 2, secondRadius: second.value / 2,
                                                         centerDistance: distance.value)
        } catch {
            throw InputIssue(field: .beltDistance, message: error.localizedDescription)
        }
        return (first, second, distance, pathLength)
    }

    private func positionedBelt() {
        position(.beltX, .beltY, label: "first center") { x, y in
            let belt = try beltGeometry()
            document.addDimensionedBelt(centerX: x, centerY: y, firstDiameter: belt.first, secondDiameter: belt.second,
                                        centerDistance: belt.distance, side: inputs.beltSide)
        }
    }

    private func keywayGeometry() throws -> (diameter: SketchDimensionInput, width: SketchDimensionInput,
                                             offset: SketchDimensionInput, angle: SketchDimensionInput?) {
        let r = Curve.supportedRadiusRange, minimum = SketchConstraint.linearDimensionRange.lowerBound
        let diameter = try length(.keywayDiameter, label: "diameter",
                                  range: (2 * r.lowerBound)...(2 * r.upperBound))
        let width = try length(.keywayWidth, label: "key width",
                               range: minimum...(diameter.value - minimum))
        let offset = try length(.keywayOffset, label: "center-to-floor distance",
                                range: SketchConstraint.linearDimensionRange)
        let radius = diameter.value / 2, half = width.value / 2
        let mouth = sqrt((radius - half) * (radius + half))
        guard offset.value <= mouth - minimum || offset.value >= radius + minimum else {
            // Round the suggested bounds into the permitted range at the editor's precision.
            let step = document.unit.multiplier / 1_000_000
            let bore = document.unit.formatEditableLength(ceil((radius + minimum) / step) * step)
            let maxOffset = floor((mouth - minimum) / step) * step
            let shaft = document.unit.formatEditableLength(maxOffset)
            let hint = maxOffset >= minimum
                ? "Use a center-to-floor distance up to \(shaft) for a shaft or at least \(bore) for a bore."
                : "Use at least \(bore) for a bore. Increase the diameter or reduce the width for a shaft."
            throw InputIssue(field: .keywayOffset, message: hint)
        }
        let angle = inputs.keywaySide == nil ? try precisionAngle(.keywayAngle) : nil
        return (diameter, width, offset, angle)
    }

    private func positionedKeyway() {
        position(.keywayX, .keywayY) { x, y in
            let key = try keywayGeometry()
            document.addDimensionedKeyway(centerX: x, centerY: y, diameter: key.diameter, width: key.width,
                                          offset: key.offset, side: inputs.keywaySide ?? .right, angle: key.angle)
        }
    }

    private func splinedShaftGeometry() throws -> (root: SketchDimensionInput, tip: SketchDimensionInput,
                                                   width: SketchDimensionInput, angle: SketchDimensionInput?) {
        let radii = Curve.supportedRadiusRange, minimum = SketchConstraint.linearDimensionRange.lowerBound
        let root = try length(.splinedRoot, label: "root radius",
                              range: radii.lowerBound...(radii.upperBound - minimum))
        let tip = try length(.splinedTip, label: "tip radius",
                             range: (root.value + minimum)...radii.upperBound)
        let limit = SketchDraft.maximumSplineWidth(rootRadius: root.value, teeth: inputs.splinedTeeth)
        guard limit >= minimum else {
            throw InputIssue(field: .splinedRoot, message: "Increase the root radius to fit \(inputs.splinedTeeth) teeth.")
        }
        let width = try length(.splinedWidth, label: "tooth width",
                               range: SketchConstraint.linearDimensionRange)
        guard width.value <= limit else {
            let unit = document.unit, step = unit.multiplier / 1_000_000
            let maximum = unit.formatEditableLength(floor(limit / step) * step)
            throw InputIssue(field: .splinedWidth, message: "Use a width up to \(maximum), increase the root radius or choose fewer teeth.")
        }
        let angle = inputs.splinedOrientation == .toothAngle ? try precisionAngle(.splinedAngle) : nil
        return (root, tip, width, angle)
    }

    private func positionedSplinedShaft() {
        position(.splinedX, .splinedY) { x, y in
            let shaft = try splinedShaftGeometry()
            document.addDimensionedSplinedShaft(centerX: x, centerY: y, rootRadius: shaft.root,
                                                tipRadius: shaft.tip, width: shaft.width, teeth: inputs.splinedTeeth, angle: shaft.angle)
        }
    }

    private func arcGeometry() throws -> (radius: SketchDimensionInput, start: SketchDimensionInput, sweep: SketchDimensionInput) {
        let radius = try length(.arcRadius, label: "radius", range: Curve.supportedRadiusRange)
        let start = try precisionAngle(.arcStart)
        let sweep = try precisionAngle(.arcSweep)
        guard 2 * radius.value * sin(sweep.value / 2) > SketchSolver.linearTolerance else {
            throw InputIssue(field: .arcSweep, message: "Increase the radius or separate the arc endpoints.")
        }
        return (radius, start, sweep)
    }

    private func positionedArc() {
        position(.arcX, .arcY) { x, y in
            let arc = try arcGeometry()
            document.addDimensionedArc(centerX: x, centerY: y, radius: arc.radius, startAngle: arc.start, sweep: arc.sweep)
        }
    }

    private func arcSlotGeometry() throws -> (path: SketchDimensionInput, width: SketchDimensionInput,
                                              start: SketchDimensionInput, sweep: SketchDimensionInput) {
        let r = Curve.supportedRadiusRange
        let path = try length(.arcSlotRadius, label: "path radius", range: r)
        let width = try length(.arcSlotWidth, label: "slot width", range: (2 * r.lowerBound)...(2 * r.upperBound))
        let start = try precisionAngle(.arcSlotStart)
        let sweep = try precisionAngle(.arcSlotSweep)
        guard path.value - width.value / 2 >= r.lowerBound else {
            throw InputIssue(field: .arcSlotWidth, message: "Reduce the width or increase the path radius to leave room for the inner arc.")
        }
        guard path.value + width.value / 2 <= r.upperBound else {
            throw InputIssue(field: .arcSlotRadius, message: "Reduce the path radius or width to keep the outer arc within the modeling limit.")
        }
        let chord = 2 * sin(sweep.value / 2)
        if (path.value - width.value / 2) * chord <= SketchSolver.linearTolerance {
            throw InputIssue(field: .arcSlotSweep, message: "Keep the ends of the inner arc farther apart.")
        }
        if sweep.value > .pi, path.value * chord - width.value <= SketchSolver.linearTolerance {
            throw InputIssue(field: .arcSlotSweep, message: "Reduce the sweep or width to keep the rounded ends apart.")
        }
        return (path, width, start, sweep)
    }

    private func positionedArcSlot() {
        position(.arcSlotX, .arcSlotY) { x, y in
            let slot = try arcSlotGeometry()
            document.addDimensionedArcSlot(centerX: x, centerY: y, pathRadius: slot.path, width: slot.width,
                                           startAngle: slot.start, sweep: slot.sweep)
        }
    }

    private func positionedSlot() {
        attempt {
            let space = session.draft.coordinateSpace, limit = space.coordinateLimit
            let x = try length(.slotX, label: "first center X", range: -limit...limit)
            let y = try length(.slotY, label: "first center Y", range: -limit...limit)
            let distance = try length(.slotDistance, label: "center distance", range: SketchConstraint.linearDimensionRange)
            let r = Curve.supportedRadiusRange
            let radius = try length(.slotWidth, label: "slot width", range: (2 * r.lowerBound)...(2 * r.upperBound)).asRadius()
            var addition = SketchDraft(coordinateSpace: space)
            let center = Point2(x.value, y.value)
            let angle: SketchDimensionInput?
            let dims: SketchDraft.SlotDimensions
            if inputs.slotDirection == .atAngle {
                let input = try precisionAngle(.slotAngle)
                angle = input
                dims = try addition.positionedSlot(firstCenter: center, centerDistance: distance.value, radius: radius.value,
                                                   angle: input.value)
            } else {
                angle = nil
                dims = try addition.positionedSlot(firstCenter: center, centerDistance: distance.value, radius: radius.value,
                                                   axis: inputs.slotDirection == .horizontal ? .horizontal : .vertical)
            }
            appendDraft(addition) { formulas in
                formulas.linkPoint(dims.anchor, x: x, y: y)
                formulas[.scalar(dims.centerDistance)] = distance.formula; formulas[.scalar(dims.radius)] = radius.formula
                if let id = dims.angle, let angle { formulas[.scalar(id)] = angle.formula }
            }
        }
    }

    private func appendDraft(_ addition: SketchDraft, link: @escaping (inout [SketchDimensionField: ParameterFormula]) -> Void) {
        document.editSketchWithFormulas { draft, formulas in
            draft.entities.append(contentsOf: addition.entities)
            draft.constraints.append(contentsOf: addition.constraints)
            link(&formulas)
        }
    }

    private func attempt(_ action: () throws -> Void) {
        inputIssue = nil
        do { try action(); precisionFocus = nil }
        catch let issue as InputIssue { inputIssue = issue; precisionFocus = issue.field }
        catch { document.report(error) }
    }

    @ViewBuilder
    private func previewError(_ error: Error, includeGeneralErrors: Bool = false) -> some View {
        if (includeGeneralErrors && inputIssue == nil) || inputIssue?.field != (error as? InputIssue)?.field {
            Text(error.localizedDescription).font(.caption).foregroundStyle(style.invalid)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func numericField(_ title: String, input: Input) -> some View {
        TextField(title, text: $inputs[input])
            .focused($precisionFocus, equals: input)
            .id(input)
            .inputFeedback(inputIssue?.field == input ? inputIssue?.message : nil, tint: style.invalid)
            .onChange(of: inputs[input]) { _, _ in if inputIssue?.field == input { inputIssue = nil } }
    }

    private func length(_ field: Input, label: String, range: ClosedRange<Double>) throws -> SketchDimensionInput {
        let input: SketchDimensionInput
        do { input = try SketchDimensionInput(inputs[field], kind: .length, unit: document.unit, parameters: document.parameterValues) }
        catch { throw InputIssue(field: field, message: error.localizedDescription) }
        guard range.contains(input.value) else {
            throw InputIssue(field: field,
                             message: "Enter a \(label) from \(Dimensions.format(range.lowerBound, unit: .mm)) to \(Dimensions.format(range.upperBound, unit: .mm)) mm.")
        }
        return input
    }
}

private struct SketchPointCoordinateEditor: View {
    private enum Axis: Hashable { case x, y }

    let position: Point2, unit: LengthUnit, parameters: [String: ParameterValue], limit: Double
    let apply: (SketchDimensionInput, SketchDimensionInput) -> Void
    let cancel: () -> Void
    @State private var x: String
    @State private var y: String
    @State private var issue: (axis: Axis, message: String)?
    @FocusState private var focus: Axis?
    @CurrentWorkspaceStyle private var style

    init(position: Point2, unit: LengthUnit, parameters: [String: ParameterValue], limit: Double,
         apply: @escaping (SketchDimensionInput, SketchDimensionInput) -> Void, cancel: @escaping () -> Void) {
        self.position = position; self.unit = unit; self.parameters = parameters; self.limit = limit
        self.apply = apply; self.cancel = cancel
        _x = State(initialValue: Dimensions.format(position.x, unit: unit))
        _y = State(initialValue: Dimensions.format(position.y, unit: unit))
    }

    var body: some View {
        let tint = style.invalid
        VStack(alignment: .leading, spacing: 8) {
            Text("Fix Point Coordinates").font(.headline)
            TextField("X (\(unit.rawValue))", text: $x).focused($focus, equals: .x)
                .inputFeedback(issue?.axis == .x ? issue?.message : nil, tint: tint)
                .onChange(of: x) { _, _ in if issue?.axis == .x { issue = nil } }
            TextField("Y (\(unit.rawValue))", text: $y).focused($focus, equals: .y)
                .inputFeedback(issue?.axis == .y ? issue?.message : nil, tint: tint)
                .onChange(of: y) { _, _ in if issue?.axis == .y { issue = nil } }
            InspectorFooter(cancel: cancel, primaryTitle: "Fix Coordinates", primaryShortcut: false, primary: submit)
        }
        .frame(width: 245).padding(13).defaultFocus($focus, .x).onSubmit(submit)
    }

    private func submit() {
        var axis = Axis.x
        do {
            let horizontal = try coordinate(x, keeping: position.x)
            axis = .y
            let vertical = try coordinate(y, keeping: position.y)
            apply(horizontal, vertical)
        } catch {
            issue = (axis, error.localizedDescription)
            focus = axis
        }
    }

    private func coordinate(_ text: String, keeping initial: Double) throws -> SketchDimensionInput {
        if text == Dimensions.format(initial, unit: unit) { return SketchDimensionInput(value: initial) }
        let result = try SketchDimensionInput(text, kind: .length, unit: unit, parameters: parameters)
        guard (-limit...limit).contains(result.value) else {
            throw SketchError.invalid("Enter a coordinate within ±\(Dimensions.format(limit, unit: unit)) \(unit.rawValue).")
        }
        return result
    }
}

extension SketchConstraint.Kind {
    var scrubBounds: ClosedRange<Double>? {
        switch self {
        case .length, .distance: SketchConstraint.linearDimensionRange
        case .horizontalDistance, .verticalDistance: SketchConstraint.axisDistanceRange
        case .radius: Curve.supportedRadiusRange
        case .angle: 1e-6...(2 * .pi - 1e-6)
        default: nil
        }
    }

    var dimensionKind: ParameterKind { self == .angle ? .angle : .length }

    func formatScalar(_ value: Double, unit: LengthUnit) -> String {
        self == .angle ? ModelCommand.angleText(value) : Dimensions.format(value, unit: unit)
    }

    func acceptsScalar(_ amount: Double) -> Bool {
        switch self {
        case .angle: amount > 0 && amount < 2 * .pi
        case .radius: Curve.supportedRadiusRange.contains(amount)
        case .horizontalDistance, .verticalDistance: SketchConstraint.axisDistanceRange.contains(amount)
        default: SketchConstraint.linearDimensionRange.contains(amount)
        }
    }

    var scalarRangeMessage: String {
        switch self {
        case .angle: "Enter an angle greater than 0° and less than 360°."
        case .radius: "Enter a radius from 0.001 to 100,000 mm."
        case .horizontalDistance, .verticalDistance: "Enter a signed distance from −200,000 to 200,000 mm."
        default: "Enter a value from 0.001 to 200,000 mm."
        }
    }
}

private struct SketchDimensionDraft {
    enum Field: Hashable {
        case first, second

        func address(in constraint: SketchConstraint) -> SketchDimensionField {
            if case .point = constraint.value { return .coordinate(constraint.id, self == .first ? 0 : 1) }
            return .scalar(constraint.id)
        }
    }

    struct Failure: LocalizedError {
        let constraint: CADID, field: Field, message: String
        var errorDescription: String? { message }
    }

    private var inputs: [Field: String] = [:]
    var isEmpty: Bool { inputs.isEmpty }
    subscript(_ field: Field) -> String? { get { inputs[field] } set { inputs[field] = newValue } }

    func edit(for constraint: SketchConstraint, unit: LengthUnit, formulas: [SketchDimensionField: ParameterFormula],
              parameters: [String: ParameterValue]) throws -> SketchDimensionEdit? {
        func read(_ field: Field, _ old: Double) throws -> SketchDimensionInput? {
            let committed = formulas[field.address(in: constraint)]?.localized() ?? constraint.kind.formatScalar(old, unit: unit)
            guard let input = inputs[field], input != committed else { return nil }
            do { return try SketchDimensionInput(input, kind: constraint.kind.dimensionKind, unit: unit, parameters: parameters) }
            catch { throw Failure(constraint: constraint.id, field: field, message: error.localizedDescription) }
        }
        switch constraint.value {
        case .scalar(let amount): return try read(.first, amount).map { .scalar($0.value, formula: $0.formula) }
        case .point(let point):
            let x = try read(.first, point.x), y = try read(.second, point.y)
            return x == nil && y == nil ? nil : .point(x: x?.value, y: y?.value, xFormula: x?.formula, yFormula: y?.formula)
        case nil: return nil
        }
    }
}

private struct ConstraintLine: View {
    let constraint: SketchConstraint, label: String, unit: LengthUnit
    @Binding var draft: SketchDimensionDraft
    let failure: SketchDimensionDraft.Failure?
    let formulas: [SketchDimensionField: ParameterFormula]
    let coordinateLimit: Double, color: Color, invalidColor: Color
    let rejection: (SketchDimensionDraft.Field) -> String?
    let focused: Bool, highlighted: Bool, focusRequest: UUID
    let select: () -> Void, cancel: () -> Void, commit: (SketchDimensionDraft.Field?) -> Void
    let scrubCoordinate: (Int, Double, UUID?) -> Void
    let apply: (SketchConstraint?, Bool, UUID?) -> Void

    private var isRejected: Bool { rejection(.first) != nil || rejection(.second) != nil }
    private var isLinked: Bool { SketchDimensionField.fields(of: constraint).contains { formulas[$0] != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if isLinked {
                VStack(alignment: .leading, spacing: 4) {
                    HStack { title; Spacer(); actions }
                    HStack { editors }
                }
            } else {
                HStack { title; Spacer(); editors; actions }
            }
            if let failure { ErrorBanner(message: failure.message, icon: "exclamationmark.circle.fill", tint: invalidColor) }
        }.font(.caption)
    }

    private var title: some View {
        Button(label, action: select).buttonStyle(.plain).lineLimit(1)
            .foregroundStyle(isRejected ? invalidColor : focused || highlighted ? color : Color.primary)
    }

    @ViewBuilder private var actions: some View {
        if constraint.value != nil {
            let action = isRejected && draft.isEmpty ? "Keep current \(label.lowercased())" : "Apply \(label.lowercased())"
            Button { commit(nil) } label: { Image(systemName: "checkmark.circle") }.help(action).accessibilityLabel(action)
        }
        Button { apply(nil, false, nil) } label: { Image(systemName: "xmark.circle") }
            .help("Remove constraint").accessibilityLabel("Remove \(label.lowercased()) constraint")
    }

    @ViewBuilder private var editors: some View {
        if case .scalar(let value) = constraint.value, let bounds = constraint.kind.scrubBounds {
            let formula = formulas[.scalar(constraint.id)]
            let scrub = ModelDimensionField.Scrub(value: value, step: constraint.kind == .angle ? .pi / 180 : 1, bounds: bounds) { amount, gesture in
                var proposed = constraint; proposed.value = .scalar(amount); apply(proposed, true, gesture)
            }
            ModelDimensionField(label: label, value: text(.first, amount: value), submit: { commit(.first) }, cancel: cancel,
                                scrub: scrub, textColor: color, focusRequest: focused ? focusRequest : nil,
                                restoredValueOnEscape: fieldText(.first, value))
                .accessibilityIdentifier("dimension-\(label.lowercased())")
                .frame(width: isLinked ? nil : 68, height: 21).frame(maxWidth: isLinked ? .infinity : nil)
                .inputFeedback(failure?.message ?? rejection(.first), tint: invalidColor)
            if let formula { formulaIndicator(formula, value: value) }
            DimensionScrubber(label: label, value: scrub.value, step: scrub.step, bounds: scrub.bounds,
                              color: color, change: scrub.change)
        } else if case .point(let point) = constraint.value {
            coordinate("X", field: .first, amount: point.x)
            coordinate("Y", field: .second, amount: point.y)
        }
    }

    private func coordinate(_ name: String, field: SketchDimensionDraft.Field, amount: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let formula = formulas[field.address(in: constraint)]
            HStack(spacing: 3) {
                Text(name).foregroundStyle(.secondary)
                if let formula { formulaIndicator(formula, value: amount) }
            }
            let scrub = ModelDimensionField.Scrub(value: amount, step: 1, bounds: -coordinateLimit...coordinateLimit) { value, gesture in
                scrubCoordinate(field == .first ? 0 : 1, value, gesture)
            }
            let focusedField = failure?.field ?? .first
            ModelDimensionField(label: "\(label) \(name)", value: text(field, amount: amount), submit: { commit(field) }, cancel: cancel,
                                scrub: scrub, textColor: color,
                                focusRequest: focused && field == focusedField ? focusRequest : nil,
                                restoredValueOnEscape: fieldText(field, amount))
                .frame(width: isLinked ? nil : 62, height: 21).frame(maxWidth: isLinked ? .infinity : nil)
                .inputFeedback((failure?.field == field ? failure?.message : nil) ?? rejection(field), tint: invalidColor)
        }
    }

    private func text(_ field: SketchDimensionDraft.Field, amount: Double) -> Binding<String> {
        let committed = fieldText(field, amount)
        return Binding(get: { draft[field] ?? committed }, set: { draft[field] = $0 == committed ? nil : $0 })
    }

    private func fieldText(_ field: SketchDimensionDraft.Field, _ amount: Double) -> String {
        formulas[field.address(in: constraint)]?.localized() ?? constraint.kind.formatScalar(amount, unit: unit)
    }

    private func formulaIndicator(_ formula: ParameterFormula, value: Double) -> some View {
        let amount = constraint.kind.formatScalar(value, unit: unit)
        let suffix = constraint.kind == .angle ? "°" : " " + unit.rawValue
        return Label(amount + suffix, systemImage: "function")
            .monospacedDigit().lineLimit(1).fixedSize(horizontal: true, vertical: false).foregroundStyle(color)
            .help("\(formula.localized()) = \(amount)\(suffix)").accessibilityLabel("Linked value \(amount)\(suffix)")
    }
}
