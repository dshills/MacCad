import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI
import simd

extension SketchEntity {
    var pointHandles: [(reference: SketchRef, position: Point2)] {
        [SketchRef.Role.start, .end, .center, .control1, .control2].compactMap { role in
            curve.point(role).map { (SketchRef(id, role), $0) }
        }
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

struct SketchEdgeProjectionInspector: View {
    @ObservedObject var document: SceneDocument
    let projection: SketchEdgeProjectionDraft
    let style: WorkspaceStyle

    private func coordinates(_ point: Point2) -> String {
        let unit = document.unit
        return "X \(Dimensions.format(point.x, unit: unit)) · Y \(Dimensions.format(point.y, unit: unit)) \(unit.rawValue)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(projection.faceBoundary ? "Project Face Boundary" : projection.replacing ? "Replace Projected Edge" : "Project Edge")
                .font(.headline)
            Text(projection.faceBoundary
                 ? "Pick a face parallel to the sketch plane. Its outer boundary and openings project together."
                 : "Pick a straight edge, circular edge, or single-span spline. Circular edges must be parallel to the sketch plane.")
                .font(.callout).foregroundStyle(style.secondary)
            Picker("Source body", selection: Binding(get: { projection.body }, set: { body in
                if let body { document.chooseSketchProjectionBody(body) }
            })) {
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
                Picker("Use As", selection: Binding(get: { projection.construction }, set: document.setSketchProjectionConstruction)) {
                    Text("Profile").tag(false)
                    Text("Construction").tag(true)
                }
                .help("Profile curves can form solids. Construction curves guide the sketch.")
                .disabled(document.isWorking)
            }
            if let solution = projection.solution {
                if projection.faceBoundary {
                    LabeledContent("Boundary Curves", value: projection.projectedEntities.count.formatted())
                } else if let curve = solution.sketch.entities.first(where: { $0.id == projection.entity })?.curve {
                    if let center = curve.point(.center), let radius = curve.radius {
                        LabeledContent("Projected center", value: coordinates(center))
                        LabeledContent("Radius", value: "\(Dimensions.format(radius, unit: document.unit)) \(document.unit.rawValue)")
                    }
                    if let start = curve.point(.start), let end = curve.point(.end) {
                        LabeledContent("Projected start", value: coordinates(start))
                        if case .spline(_, let first, let second, _) = curve {
                            LabeledContent("Control 1", value: coordinates(first))
                            LabeledContent("Control 2", value: coordinates(second))
                        }
                        LabeledContent("Projected end", value: coordinates(end))
                    }
                }
                Button("Look at Projection", systemImage: "viewfinder") {
                    document.lookAtSketchProjection()
                }
            }
            if let message = document.error {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", action: document.cancelSketchProjection).keyboardShortcut(.cancelAction)
                Spacer()
                Button(projection.faceBoundary ? "Add Linked Boundary" : projection.replacing ? "Replace Edge" : "Add Linked Edge",
                       action: document.applySketchProjection)
                    .buttonStyle(.borderedProminent)
                    .disabled(projection.solution == nil || document.isWorking)
            }
        }
        .padding(14)
    }
}

struct SketchMirrorInspector: View {
    @ObservedObject var document: SceneDocument
    let mirror: SketchMirrorDraft
    let session: SketchSession
    let style: WorkspaceStyle

    private var copyCount: Int {
        mirror.selection.subtracting([mirror.axis].compactMap { $0 }).count
    }

    var body: some View {
        let availableAxes = Set(document.sketchMirrorAxes.map(\.id))
        VStack(alignment: .leading, spacing: 12) {
            Text(mirror.editingLink == nil ? "Mirror Sketch" : "Edit Linked Mirror").font(.headline)
            if mirror.editingLink == nil {
                Toggle("Link to Source", isOn: Binding(get: { mirror.linked }, set: document.setSketchMirrorLinked))
                    .help("Keep the copies linked to their source curves and mirror line")
                    .disabled(document.isWorking)
            }
            Picker("Mirror axis", selection: Binding(get: { mirror.axis }, set: document.chooseSketchMirrorAxis)) {
                Text("Choose a line").tag(nil as CADID?)
                if let axis = mirror.axis, !availableAxes.contains(axis) {
                    Text("Unavailable line").tag(Optional(axis)).disabled(true)
                }
                ForEach(Array(session.draft.entities.enumerated()), id: \.element.id) { index, entity in
                    if availableAxes.contains(entity.id) {
                        Text(entity.construction ? "Line \(index + 1) · Construction" : "Line \(index + 1)")
                            .tag(Optional(entity.id))
                    }
                }
            }.disabled(document.isWorking)
            if mirror.axis == nil {
                Text("Pick a line in the sketch or choose it above.")
                    .font(.caption).foregroundStyle(style.secondary)
            } else if copyCount == 0 {
                Text("Choose a different axis to mirror the selected line.")
                    .font(.caption).foregroundStyle(style.secondary)
            } else {
                LabeledContent("Curves to copy", value: "\(copyCount)")
            }
            if mirror.previewIsCurrent && !mirror.downstreamProblems.isEmpty {
                Label("Finish Sketch will ask you to review changes to downstream features.",
                      systemImage: "exclamationmark.link")
                    .font(.caption).foregroundStyle(style.count)
                ForEach(mirror.downstreamProblems) { problem in
                    LabeledContent(problem.name, value: problem.state.title).font(.caption).help(problem.message)
                }
            }
            if document.isWorking {
                ProgressView("Checking Mirror…").controlSize(.small)
            } else if let message = document.error {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", action: document.cancelSketchMirror)
                Spacer()
                Button("Preview", action: document.previewSketchMirror)
                    .keyboardShortcut(mirror.previewIsCurrent ? nil : .defaultAction)
                    .disabled(mirror.previewIsCurrent || mirror.axis == nil || copyCount == 0 || document.isWorking)
                Button("Apply Mirror", action: document.applySketchMirror)
                    .buttonStyle(.borderedProminent).keyboardShortcut(mirror.previewIsCurrent ? .defaultAction : nil)
                    .disabled(!document.canApplySketchMirror)
            }
        }
        .padding(14)
    }
}

struct SketchOutlineInspector: View {
    @ObservedObject var document: SceneDocument
    let outline: SketchOutlineDraft
    let session: SketchSession
    let style: WorkspaceStyle
    @FocusState private var distanceFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(outline.editingLink == nil ? "Offset Outline" : "Edit Outline Offset").font(.headline)
            Group {
                if outline.editingLink == nil {
                    Picker("Boundary", selection: Binding(get: { outline.boundary }, set: { document.setSketchOutlineBoundary($0) })) {
                        Text("Choose a curve").tag(nil as CADID?)
                        ForEach(Array(session.draft.entities.enumerated()), id: \.element.id) { index, entity in
                            if !entity.construction && entity.curve.kind != .spline {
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
                Picker("Direction", selection: Binding(get: { outline.direction }, set: { document.setSketchOutlineDirection($0) })) {
                    ForEach(SketchOutlineDraft.Direction.allCases, id: \.self) { direction in
                        Text(direction.rawValue).tag(direction)
                    }
                }.pickerStyle(.segmented)
                HStack(spacing: 8) {
                    let label = "Distance (\(document.unit.rawValue))"
                    Text(label)
                    TextField(label, text: Binding(get: { outline.distance }, set: { document.setSketchOutlineDistance($0) }))
                        .labelsHidden()
                        .accessibilityLabel(label)
                        .focused($distanceFocused)
                        .onSubmit {
                            Task { @MainActor in
                                await Task.yield()
                                if !document.canApplySketchOutline { document.previewSketchOutline() }
                            }
                        }
                }
            }.disabled(document.isWorking)
            if document.isWorking {
                ProgressView("Checking Offset…").controlSize(.small)
            } else if let message = document.error {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", action: document.cancelSketchOutline)
                Spacer()
                if outline.preview != nil {
                    Button("Apply Offset", action: document.applySketchOutline)
                        .buttonStyle(.borderedProminent).keyboardShortcut(distanceFocused ? nil : .defaultAction)
                        .disabled(!document.canApplySketchOutline)
                } else {
                    Button("Preview", action: document.previewSketchOutline)
                        .buttonStyle(.borderedProminent).keyboardShortcut(distanceFocused ? nil : .defaultAction)
                        .disabled(outline.boundary == nil || document.isWorking)
                }
            }
        }
        .padding(14)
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
                        Picker("Layout", selection: Binding(get: { pattern.kind }, set: document.setSketchPatternKind)) {
                            ForEach(SketchPatternDraft.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .disabled(document.isWorking || pattern.pickingCenter)
                    }
                    LabeledContent("Source curves", value: pattern.sources.count.formatted())
                    Text(pattern.kind == .rectangular ? "Counts include the original. Use signed spacing along the sketch axes."
                         : "Instances include the original. A partial sweep places the last copy at the entered angle.")
                        .font(.caption).foregroundStyle(style.secondary)
                    ForEach(pattern.kind.dimensions, id: \.self) { field in
                        patternField(field)
                    }
                    if pattern.kind == .circular {
                        Button(pattern.pickingCenter ? "Cancel Center Pick" : "Pick Center", systemImage: "scope") {
                            focused = nil
                            document.toggleSketchPatternCenterPicking()
                        }
                        .disabled(document.isWorking)
                        if pattern.pickingCenter {
                            Text("Click the sketch to place the center. It snaps to nearby points or line midpoints.")
                                .font(.caption).foregroundStyle(style.secondary)
                        }
                    }
                    if let count = previewCount {
                        LabeledContent("Positions", value: count.formatted()).monospacedDigit()
                    }
                    if pattern.previewIsCurrent && !pattern.downstreamProblems.isEmpty {
                        Label("Finish Sketch will ask you to review changes to downstream features.",
                              systemImage: "exclamationmark.link")
                            .font(.caption).foregroundStyle(style.count)
                        ForEach(pattern.downstreamProblems) { problem in
                            LabeledContent(problem.name, value: problem.state.title)
                                .font(.caption).help(problem.message)
                        }
                    }
                    if document.isWorking {
                        ProgressView("Checking Pattern…").controlSize(.small)
                    } else if let message = document.error {
                        Label(message, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                Button("Cancel", action: document.cancelSketchPattern)
                Spacer()
                Button("Preview", action: document.previewSketchPattern)
                    .disabled(document.isWorking || pattern.pickingCenter)
                Button("Apply Pattern", action: document.applySketchPattern)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(focused == nil ? .defaultAction : nil)
                    .disabled(!document.canApplySketchPattern)
            }
        }
        .padding(14)
    }

    private var previewCount: Int? {
        guard let draft = pattern.preview?.session.draft else { return nil }
        switch pattern.kind {
        case .rectangular:
            return draft.rectangularPatterns.first { $0.id == pattern.linkID }.map { $0.columns * $0.rows }
        case .circular:
            return draft.circularPatterns.first { $0.id == pattern.linkID }?.count
        }
    }

    private func patternField(_ field: SketchPatternDimension) -> some View {
        let label = switch field.parameterKind {
        case .length: "\(field.label) (\(document.unit.rawValue))"
        case .angle: "\(field.label) (°)"
        case .number: field.label
        }
        let input = Binding(get: { pattern.fields[field, default: ""] },
                            set: { document.setSketchPatternField(field, text: $0) })
        return LabeledContent(label) {
            TextField(label, text: input).labelsHidden().accessibilityLabel(field.label)
                .focused($focused, equals: field)
                .frame(maxWidth: 145)
                .onSubmit { document.previewSketchPattern() }
        }
        .disabled(document.isWorking || pattern.pickingCenter)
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
                linePicker(first: true)
                linePicker(first: false)
                if corner.lines.count < 2 {
                    Text("Pick two straight sides of the same corner.")
                        .font(.caption).foregroundStyle(style.secondary)
                }
                if corner.kind == .chamfer {
                    Picker("Setbacks", selection: Binding(get: { corner.usesTwoSetbacks }, set: document.setSketchChamferUsesTwoSetbacks)) {
                        Text("Equal").tag(false)
                        Text("Two Distances").tag(true)
                    }
                    .pickerStyle(.segmented)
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
            if document.isWorking {
                ProgressView("Checking \(action)…").controlSize(.small)
            } else if let message = document.error {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            } else if !released.isEmpty {
                Label("Applying removes \(released.map(constraintLabel).joined(separator: ", ")).",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(style.count).fixedSize(horizontal: false, vertical: true)
            }
            if !downstream.isEmpty {
                Label("Finish Sketch will ask you to review changes to downstream features.",
                      systemImage: "exclamationmark.link")
                    .font(.caption).foregroundStyle(style.count)
                ForEach(downstream.prefix(3)) { problem in
                    LabeledContent(problem.name, value: problem.state.title).font(.caption).help(problem.message)
                }
                if downstream.count > 3 {
                    Text("And \(downstream.count - 3) more").font(.caption).foregroundStyle(style.secondary)
                }
            }
            if corner.review != nil, !corner.previewMatchesInputs {
                Text("Previous preview").font(.caption).foregroundStyle(style.secondary)
            }
            HStack {
                Button("Cancel", action: document.cancelSketchFillet)
                Spacer()
                if corner.previewMatchesInputs {
                    Button(released.isEmpty ? "Apply \(action)" : "Apply and Remove Constraints", action: document.applySketchFillet)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(focusedField != nil || !released.isEmpty ? nil : .defaultAction)
                        .disabled(!document.canApplySketchFillet)
                } else {
                    Button("Preview", action: document.previewSketchFillet)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(focusedField == nil ? .defaultAction : nil)
                        .disabled(corner.lines.count != 2 || document.isWorking)
                }
            }
        }
        .padding(14)
    }

    private func dimensionField(_ title: String, value: String, field: Field, set: @escaping (String) -> Void) -> some View {
        let label = "\(title) (\(document.unit.rawValue))"
        return LabeledContent(label) {
            TextField(label, text: Binding(get: { value }, set: set))
                .labelsHidden()
                .accessibilityLabel(label)
                .frame(maxWidth: 115)
                .focused($focusedField, equals: field)
                .onSubmit {
                    Task { @MainActor in
                        await Task.yield()
                        if !document.canApplySketchFillet { document.previewSketchFillet() }
                    }
                }
        }
    }

    private func linePicker(first: Bool) -> some View {
        let options = Set(document.sketchFilletOptions.map(\.id))
        let selection = Binding(get: { first ? corner.first : corner.second },
                                set: { document.setSketchFilletLine($0, first: first) })
        let other = first ? corner.second : corner.first
        return Picker(first ? "First Line" : "Second Line", selection: selection) {
            Text("Choose a line").tag(nil as CADID?)
            ForEach(Array(session.draft.entities.enumerated()), id: \.element.id) { index, entity in
                if options.contains(entity.id), entity.id != other {
                    Text("Line \(index + 1)").tag(Optional(entity.id))
                }
            }
        }
    }

    private func constraintLabel(_ constraint: SketchConstraint) -> String {
        let title = constraint.kind.title.lowercased()
        if let formula = session.dimensionFormulas[.scalar(constraint.id)] {
            return "\(title) (\(formula.localized()))"
        }
        if case .scalar(let value) = constraint.value {
            let unit = document.unit
            return constraint.kind == .angle ? "\(title) (\(Dimensions.formatAngle(value))°)"
                : "\(title) (\(Dimensions.format(value, unit: unit)) \(unit.rawValue))"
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
                .font(.callout).foregroundStyle(style.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent("Curves to paste", value: paste.payload.geometry.entities.count.formatted())
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                coordinate("X", axis: 0, value: paste.x)
                coordinate("Y", axis: 1, value: paste.y)
            }
            .disabled(document.isWorking)
            if !clipboardChanges.isEmpty {
                Label(clipboardChanges.joined(separator: " · "), systemImage: "info.circle")
                    .font(.caption).foregroundStyle(style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !paste.formulasKept {
                Text("Formula-driven dimensions use their copied values in this document.")
                    .font(.caption).foregroundStyle(style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if document.isWorking {
                ProgressView("Checking Placement…").controlSize(.small)
            } else if let error = document.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", action: document.cancelSketchPaste)
                Spacer()
                if document.canApplySketchPaste {
                    Button("Apply Paste", action: document.applySketchPaste)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(coordinateFocus == nil ? .defaultAction : nil)
                } else {
                    Button("Preview", action: document.previewSketchPaste)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(coordinateFocus == nil ? .defaultAction : nil)
                        .disabled(document.isWorking)
                }
            }
        }
        .padding(14)
    }

    private var clipboardChanges: [String] {
        let payload = paste.payload
        let changes = [(payload.omittedConstraints, "constraint", "omitted"),
                       (payload.detachedOffsets, "offset", "detached"),
                       (payload.detachedProjections, "projection", "detached"),
                       (payload.detachedPatterns ?? 0, "pattern", "detached"),
                       (payload.detachedMirrors ?? 0, "mirror", "detached")]
        return changes.compactMap { count, noun, action in
            guard count > 0 else { return nil }
            return "\(count.formatted()) \(noun)\(count == 1 ? "" : "s") \(action)"
        }
    }

    private func coordinate(_ title: String, axis: Int, value: String) -> some View {
        let label = "\(title) (\(document.unit.rawValue))"
        return GridRow {
            Text(label)
            TextField(label, text: Binding(get: { value }, set: { document.setSketchPasteCoordinate($0, axis: axis) }))
                .labelsHidden()
                .accessibilityLabel("Paste anchor \(title)")
                .focused($coordinateFocus, equals: axis)
                .onSubmit {
                    Task { @MainActor in
                        await Task.yield()
                        if !document.canApplySketchPaste { document.previewSketchPaste() }
                    }
                }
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
            Text("Move Sketch Curves").font(.headline)
            LabeledContent("Curves to move", value: move.selection.count.formatted())
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                coordinate("Horizontal", axis: 0, value: move.x)
                coordinate("Vertical", axis: 1, value: move.y)
            }
            .disabled(document.isWorking)
            Text("Positive distances move right and up.")
                .font(.caption).foregroundStyle(style.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let preview = move.preview {
                HStack(spacing: 14) {
                    legend("Current", color: style.secondary.opacity(0.65), dashed: false)
                    legend(move.previewIsCurrent ? "Proposed" : "Previous preview", color: previewColor, dashed: true)
                }
                let linkedCount = preview.source.subtracting(move.selection).count
                if linkedCount > 0 {
                    Text("\(linkedCount.formatted()) linked \(linkedCount == 1 ? "curve" : "curves") also move.")
                        .font(.caption).foregroundStyle(style.secondary)
                }
            }
            if !move.volumeChanges.isEmpty {
                Label("Solid volume changes", systemImage: "cube")
                    .font(.caption.weight(.semibold)).foregroundStyle(style.count)
                ViewThatFits(in: .vertical) {
                    volumeChanges.fixedSize(horizontal: false, vertical: true)
                    ScrollView { volumeChanges }.frame(height: 106)
                }
                .frame(maxHeight: 106, alignment: .topLeading)
            }
            if document.isWorking {
                ProgressView("Checking Move…").controlSize(.small)
            } else if let error = document.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", action: document.cancelSketchMove)
                Spacer()
                if document.canApplySketchMove {
                    Button("Apply Move", action: document.applySketchMove)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(coordinateFocus == nil ? .defaultAction : nil)
                } else {
                    Button("Preview", action: document.previewSketchMove)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(coordinateFocus == nil ? .defaultAction : nil)
                        .disabled(document.isWorking)
                }
            }
        }
        .padding(14)
    }

    private var previewColor: Color { style.linear.opacity(move.previewIsCurrent ? 1 : 0.65) }

    private var volumeChanges: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(move.volumeChanges) { change in
                VStack(alignment: .leading, spacing: 2) {
                    Text(change.name).fontWeight(.medium).lineLimit(1)
                    Text(volumeChangeLabel(change)).monospacedDigit()
                }
                .font(.caption).foregroundStyle(style.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func volumeChangeLabel(_ change: SketchMoveVolumeChange) -> String {
        let unit = document.unit
        let scale = pow(unit.multiplier, 3)
        let current = Dimensions.formatMeasurement(change.current / scale, fractionDigits: 3)
        let proposed = Dimensions.formatMeasurement(change.proposed / scale, fractionDigits: 3)
        if current != proposed { return "\(current) → \(proposed) \(unit.rawValue)³" }
        let millimetersBefore = Dimensions.formatMeasurement(change.current, fractionDigits: 6)
        let millimetersAfter = Dimensions.formatMeasurement(change.proposed, fractionDigits: 6)
        return "\(millimetersBefore) → \(millimetersAfter) mm³"
    }

    private func legend(_ title: String, color: Color, dashed: Bool) -> some View {
        HStack(spacing: 5) {
            Path { line in
                line.move(to: CGPoint(x: 0, y: 3))
                line.addLine(to: CGPoint(x: 19, y: 3))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [4, 3] : []))
            .frame(width: 19, height: 6)
            Text(title).font(.caption).foregroundStyle(style.secondary)
        }
    }

    private func coordinate(_ title: String, axis: Int, value: String) -> some View {
        let label = "\(title) (\(document.unit.rawValue))"
        return GridRow {
            Text(label)
            TextField(label, text: Binding(get: { value }, set: { document.setSketchMoveCoordinate($0, axis: axis) }))
                .labelsHidden()
                .accessibilityLabel("\(title) move")
                .focused($coordinateFocus, equals: axis)
                .onSubmit {
                    Task { @MainActor in
                        await Task.yield()
                        if !document.canApplySketchMove { document.previewSketchMove() }
                    }
                }
        }
    }
}

@MainActor
final class SketchTools: ObservableObject {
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
            let hitCurves = Set(hits.compactMap(\.entityId))
            let selected = Set(baseSelection)
            let untouched = baseSelection.filter { reference in
                reference.entityId.map { !hitCurves.contains($0) } ?? true
            }
            return untouched + hits.filter { !selected.contains($0) }
        }
    }

    enum Tool: String, CaseIterable {
        case select = "Select", line = "Line", rectangle = "Rectangle", circle = "Circle"
        case arc = "Arc", spline = "Spline", trim = "Trim", extend = "Extend"

        var icon: String {
            switch self {
            case .select: "cursorarrow"
            case .line: "line.diagonal"
            case .rectangle: "rectangle"
            case .circle: "circle"
            case .arc: "point.topleft.down.to.point.bottomright.curvepath"
            case .spline: "scribble"
            case .trim: "scissors"
            case .extend: "arrow.right.to.line"
            }
        }

        var prompts: [String] {
            switch self {
            case .select: ["Select geometry or drag a point"]
            case .line: ["Place the start point", "Place the end point"]
            case .rectangle: ["Place the first corner", "Place the opposite corner"]
            case .circle: ["Place the center", "Set the radius"]
            case .arc: ["Place the start point", "Place a point on the arc", "Place the end point"]
            case .spline: ["Place the start point", "Place control point 1", "Place control point 2", "Place the end point"]
            case .trim: ["Click the span to remove"]
            case .extend: ["Click a line or arc endpoint"]
            }
        }

        var pointCount: Int {
            switch self {
            case .line, .rectangle, .circle: 2
            case .arc: 3
            case .spline: 4
            case .select, .trim, .extend: 0
            }
        }
    }
    @Published var tool = Tool.select
    @Published var selection: [SketchRef] = []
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
    enum PrecisionInput: Hashable { case dimensionedRectangle, regularPolygon, roundedRectangle }

    struct PrecisionInputRequest: Equatable {
        let input: PrecisionInput
        let id = UUID()
    }

    @Published private(set) var precisionInputRequest: PrecisionInputRequest?
    @Published private(set) var marquee: Marquee?
    var guideSnaps: [SketchSnap?] = []

    func choose(_ tool: Tool) {
        cancelMarquee()
        self.tool = tool
        guides = []
        guideSnaps = []
        pendingTrim = nil
        pendingExtend = nil
        toolActivation = UUID()
    }

    func cancelInteraction() {
        if marquee != nil {
            cancelGesture()
            return
        } else if dimensionRequest != nil {
            dimensionRequest = nil
        } else if pendingTrim != nil {
            pendingTrim = nil
        } else if pendingExtend != nil {
            pendingExtend = nil
        } else if tool != .select {
            choose(.select)
        } else {
            clearSelection()
        }
        cancelGesture()
    }

    func cancelGesture() {
        cancelMarquee()
        cancellation = UUID()
    }

    func beginMarquee(at start: Point2, toggling: Bool) {
        marquee = Marquee(start: start, end: start, toggling: toggling, baseSelection: selection)
    }

    func updateMarquee(to end: Point2, in entities: [SketchEntity]) {
        guard var updated = marquee else { return }
        updated.end = end
        let box = SketchSelectionBox(minimum: simd_min(updated.start, end), maximum: simd_max(updated.start, end))
        updated.hits = box.hits(in: entities, mode: updated.mode)
        marquee = updated
    }

    func finishMarquee() {
        guard let marquee else { return }
        replaceSelection(marquee.prospectiveSelection)
        cancelMarquee()
    }

    func cancelMarquee() {
        if marquee != nil { marquee = nil }
    }

    func reset() {
        choose(.select)
        dimensionRequest = nil
        clearSelection()
    }

    func clearSelection() {
        replaceSelection([])
    }

    func replaceSelection(_ references: [SketchRef]) {
        selection = references
        focusedConstraint = nil
        highlightedConstraint = nil
        highlightedReference = nil
    }

    func select(_ ref: SketchRef, additive: Bool) {
        focusedConstraint = nil
        if additive {
            if let index = selection.firstIndex(of: ref) { selection.remove(at: index) }
            else { selection.append(ref) }
        } else { selection = [ref] }
    }

    func focus(_ constraint: CADID) {
        focusedConstraint = constraint
        focusRequest = UUID()
    }

    func openPrecisionInput(_ input: PrecisionInput) {
        choose(.select)
        precisionInputRequest = .init(input: input)
    }

    static func draw(_ tool: Tool, guides: [Point2], snaps: [SketchSnap?], in draft: inout SketchDraft) throws {
        guard tool.pointCount > 0, guides.count == tool.pointCount,
              guides.count == snaps.count else { return }
        let points = try zip(guides, snaps).map { point, snap in
            guard let snap else { return point }
            guard let position = snap.position(in: draft) else {
                throw SketchError.invalid("A drawing snap is no longer available.")
            }
            return position
        }
        let first = points[0], second = points[1]
        switch tool {
        case .select, .trim, .extend:
            return
        case .rectangle:
            try draft.rectangle(first, second, attachingFirst: snaps[0], attachingOpposite: snaps[1])
        case .line:
            add(.line(first, second), attachments: [(.start, snaps[0]), (.end, snaps[1])], to: &draft)
        case .circle:
            add(.circle(center: first, radius: simd_distance(first, second)), attachments: [(.center, snaps[0])], to: &draft)
        case .arc:
            add(try Curve.through(first, second, points[2]),
                attachments: [(.start, snaps[0]), (.end, snaps[2])], to: &draft)
        case .spline:
            let curve = Curve.spline(start: first, control1: second, control2: points[2], end: points[3])
            guard curve.isValid(in: draft.coordinateSpace) else {
                throw SketchError.invalid("Place distinct spline endpoints and keep each handle within the sketch bounds.")
            }
            add(curve, attachments: [(.start, snaps[0]), (.control1, snaps[1]), (.control2, snaps[2]), (.end, snaps[3])],
                to: &draft)
        }
    }

    private static func add(_ curve: Curve, attachments: [(SketchRef.Role, SketchSnap?)], to draft: inout SketchDraft) {
        let entity = SketchEntity(curve)
        draft.entities.append(entity)
        for (role, snap) in attachments {
            if let snap { draft.constraints.append(snap.constraint(for: SketchRef(entity.id, role))) }
        }
    }
}

struct SketchCanvas: View {
    private enum CanvasDrag {
        case pan(Point2)
        case point(Paper.PointDrag)
        case marquee
        case ignored
    }

    private struct TrimHover {
        let draft: SketchDraft
        let curve: CADID
        let plan: Result<SketchTrimPlan, Error>
        let span: SketchTrim?
    }

    private struct ExtendHover {
        let draft: SketchDraft
        let reference: SketchRef
        let preview: Result<SketchExtend, Error>
    }

    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let session: SketchSession
    let active: Bool
    @State private var hover: SketchRef?
    @State private var pastePointer: CGPoint?
    @State private var patternCenterPointer: Point2?
    @State private var trimHover: TrimHover?
    @State private var extendHover: ExtendHover?
    @State private var guidePoint: Point2?
    @State private var snapHit: Paper.SnapHit?
    @State private var canvasDrag: CanvasDrag?
    @GestureState private var trackingDrag = false
    @State private var framing = Paper.Framing.initial
    @Environment(\.colorScheme) private var colorScheme
    private var style: WorkspaceStyle { WorkspaceStyle(light: colorScheme == .light) }

    var body: some View {
        GeometryReader { proxy in
            let plane = framing.paper(in: proxy.size)
            let displayDraft = SketchDraft(entities: session.draft.entities, constraints: session.visibleConstraints,
                                          coordinateSpace: session.draft.coordinateSpace)
            let marks = SketchDimensionMark.layout(for: displayDraft, in: plane, unit: document.unit,
                                                   active: activeConstraint)
            let trim = tools.pendingTrim ?? trimHover.flatMap { $0.draft == session.draft ? $0.span : nil }
            let extensionPreview = tools.pendingExtend ?? extendHover.flatMap {
                $0.draft == session.draft ? try? $0.preview.get() : nil
            }
            let rejection = document.rejectedSketchEdit
            ZStack(alignment: .topLeading) {
                drawing(plane, marks: marks, trim: trim, extensionPreview: extensionPreview, rejection: rejection)
                if tools.tool == .select && !document.hasSketchPreviewCommand {
                    ForEach(marks) { mark in
                        let active = mark.id == activeConstraint
                        Button { tools.focus(mark.id) } label: {
                            Group {
                                if mark.fixedPoint {
                                    Image(systemName: "lock")
                                } else {
                                    Text(mark.label)
                                        .lineLimit(1)
                                        .padding(.horizontal, 5).padding(.vertical, 3)
                                }
                            }
                            .font(.system(.caption, design: .monospaced).weight(active ? .semibold : .regular))
                            .foregroundStyle(rejection?.constraints.contains(mark.id) == true
                                             ? style.invalid : mark.angular ? style.count : style.linear)
                            .frame(width: mark.labelSize.width, height: mark.labelSize.height)
                            .background(active ? style.window : style.paper.opacity(0.92), in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(mark.fixedPoint ? "Edit fixed point coordinates"
                              : mark.kind.hasScalar ? "Edit \(mark.kind.title.lowercased())" : "Show \(mark.kind.title.lowercased())")
                        .accessibilityLabel(mark.fixedPoint ? "Edit fixed point coordinates"
                                            : mark.kind.hasScalar ? mark.label : mark.kind.title)
                        .onHover { hovering in
                            if hovering { tools.highlightedConstraint = mark.id }
                            else if tools.highlightedConstraint == mark.id { tools.highlightedConstraint = nil }
                        }
                        .position(mark.labelPosition)
                    }
                }
            }
            .background {
                if active {
                    SketchNavigationInput(pan: { delta in
                        updateViewport(framing.paper(in: plane.size).panned(by: delta))
                    }, magnify: { factor, anchor in
                        updateViewport(framing.paper(in: plane.size).magnified(by: factor, around: anchor))
                    }, deleteSelection: {
                        guard document.canDeleteSketchSelection else { return false }
                        document.deleteSelectedSketchCurves()
                        return true
                    })
                    .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(session.name) · \(supportLabel)").foregroundStyle(style.secondary).allowsHitTesting(false)
                    if let pendingTrim = tools.pendingTrim {
                        trimReview(pendingTrim)
                    } else if let pendingExtend = tools.pendingExtend {
                        extendReview(pendingExtend)
                    } else if let marquee = tools.marquee {
                        marqueeReadout(marquee)
                    } else if tools.tool == .extend, let endpoint = selectedExtendEndpoint {
                        Button("Preview Selected Endpoint") { stageExtension(at: endpoint) }
                            .disabled(document.isSolvingSketchDraft)
                    } else if tools.tool != .select {
                        Text(trimPrompt(trim) ?? tools.tool.prompts[min(tools.guides.count, tools.tool.prompts.count - 1)])
                            .foregroundStyle(style.ink)
                            .allowsHitTesting(false)
                    }
                }
                .font(.caption.weight(.medium)).padding(12)
            }
            .overlay(alignment: .bottom) {
                ViewThatFits(in: .horizontal) {
                    toolPill(showsLabels: true).fixedSize(horizontal: true, vertical: false)
                    toolPill(showsLabels: false).fixedSize(horizontal: true, vertical: false)
                    toolPill(showsLabels: false, wraps: true)
                }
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
                }
                .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7)).padding(10)
            }
            .onChange(of: document.sketchFitRequest) { _, request in
                switch request {
                case .all:
                    fitAll()
                case .selection(let bounds, _):
                    let next: Paper.Framing = bounds.minimum == bounds.maximum
                        ? .manual(center: bounds.minimum, zoom: plane.zoom) : .fitted(bounds)
                    setFraming(next)
                }
            }
            .onChange(of: movedCurveBounds) { _, bounds in
                guard let bounds else { return }
                let first = plane.screen(bounds.minimum)
                let second = plane.screen(bounds.maximum)
                let moved = CGRect(x: min(first.x, second.x), y: min(first.y, second.y),
                                   width: abs(first.x - second.x), height: abs(first.y - second.y))
                    .insetBy(dx: -5, dy: -5)
                if !CGRect(origin: .zero, size: proxy.size).intersects(moved) {
                    setFraming(.fitted(bounds))
                }
            }
            .onChange(of: arrangementBounds) { _, bounds in
                guard let bounds else { return }
                let first = plane.screen(bounds.minimum)
                let second = plane.screen(bounds.maximum)
                let proposed = CGRect(x: min(first.x, second.x), y: min(first.y, second.y),
                                      width: abs(first.x - second.x), height: abs(first.y - second.y))
                if !CGRect(origin: .zero, size: proxy.size).insetBy(dx: 12, dy: 12).contains(proposed) {
                    setFraming(.fitted(bounds))
                }
            }
        }
        .onAppear(perform: fitAll)
        .onChange(of: tools.toolActivation) { _, _ in
            hover = nil
            guidePoint = nil
            snapHit = nil
            trimHover = nil
            extendHover = nil
            cancelCanvasDrag()
        }
        .onChange(of: tools.cancellation) { _, _ in
            hover = nil
            guidePoint = nil
            snapHit = nil
            trimHover = nil
            extendHover = nil
            cancelCanvasDrag()
        }
        .onChange(of: session.draft) { _, _ in
            extendHover = nil
            tools.pendingExtend = nil
            cancelMarqueeDrag()
        }
        .onChange(of: document.hasSketchPreviewCommand) { _, previewing in
            if previewing { cancelMarqueeDrag() }
        }
        .onChange(of: document.sketchPaste != nil || document.sketchMove != nil) { _, _ in
            pastePointer = nil
            hover = nil
            guidePoint = nil
            snapHit = nil
        }
        .onChange(of: document.sketchPattern?.pickingCenter) { _, _ in
            patternCenterPointer = nil
            hover = nil
        }
        .onChange(of: trackingDrag) { _, dragging in
            if !dragging {
                canvasDrag = nil
                tools.cancelMarquee()
            }
        }
        .onChange(of: active) { _, active in
            if !active {
                hover = nil
                pastePointer = nil
                guidePoint = nil
                snapHit = nil
                trimHover = nil
                extendHover = nil
                tools.pendingTrim = nil
                tools.pendingExtend = nil
                cancelCanvasDrag()
                tools.highlightedConstraint = nil
                tools.highlightedReference = nil
            }
        }
    }

    private var activeConstraint: CADID? { tools.highlightedConstraint ?? tools.focusedConstraint }

    private func marqueeReadout(_ marquee: SketchTools.Marquee) -> some View {
        let mode = marquee.mode == .window ? "Window" : "Crossing"
        let count = marquee.hits.count
        let action = marquee.toggling ? "Toggle " : ""
        return Text("\(mode) · \(action)\(count) \(count == 1 ? "curve" : "curves")")
            .foregroundStyle(marqueeColor(marquee))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(style.paper, in: RoundedRectangle(cornerRadius: 4))
            .allowsHitTesting(false)
    }

    private func marqueeColor(_ marquee: SketchTools.Marquee) -> Color {
        marquee.mode == .window ? style.linear : style.valid
    }

    private func toolPill(showsLabels: Bool, wraps: Bool = false) -> some View {
        let layout = wraps ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 3))
        return layout {
            HStack(spacing: 3) { drawingToolButtons(showsLabels: showsLabels) }
            HStack(spacing: 3) { editingToolButtons(showsLabels: showsLabels) }
        }
        .padding(5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(style.ink.opacity(0.08)))
    }

    @ViewBuilder
    private func drawingToolButtons(showsLabels: Bool) -> some View {
        ForEach(SketchTools.Tool.allCases, id: \.self) { tool in
            let selected = tools.tool == tool
            Button { tools.choose(tool) } label: {
                HStack(spacing: 5) {
                    Image(systemName: tool.icon)
                    if showsLabels { Text(tool.rawValue) }
                }
                .font(.caption.weight(.medium))
                .frame(minWidth: 30, minHeight: 26)
                .padding(.horizontal, showsLabels ? 6 : 0)
                .foregroundStyle(selected ? style.linear : style.ink)
                .background(selected ? style.linear.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .disabled(!document.canChooseSketchTool)
            .help(tool == .select
                  ? "Drag a point to move it. Drag empty space left to right to select enclosed curves, or right to left to include curves the box touches. Hold Command to toggle."
                  : tool.rawValue)
            .accessibilityLabel(tool.rawValue)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
        }
    }

    @ViewBuilder
    private func editingToolButtons(showsLabels: Bool) -> some View {
        Button(action: document.beginSketchMove) {
            HStack(spacing: 5) {
                if showsLabels { Image(systemName: "arrow.up.and.down.and.arrow.left.and.right") }
                Text("Move")
            }
            .font(.caption.weight(.medium))
            .frame(minWidth: 34, minHeight: 26)
            .padding(.horizontal, showsLabels ? 6 : 3)
        }
        .buttonStyle(.plain)
        .disabled(!document.canBeginSketchMove)
        .help("Move selected sketch curves by exact distances")
        .accessibilityLabel("Move Sketch Curves")
        Button(action: document.beginSketchMirror) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.left.and.right")
                if showsLabels { Text("Mirror") }
            }
            .font(.caption.weight(.medium))
            .frame(minWidth: 30, minHeight: 26)
            .padding(.horizontal, showsLabels ? 6 : 0)
        }
        .buttonStyle(.plain)
        .disabled(!document.canBeginSketchMirror)
        .help("Mirror selected sketch curves across a line")
        .accessibilityLabel("Mirror Sketch")
        Button(action: document.beginSketchPattern) {
            HStack(spacing: 5) {
                Image(systemName: "square.grid.2x2")
                if showsLabels { Text("Pattern") }
            }
            .font(.caption.weight(.medium))
            .frame(minWidth: 30, minHeight: 26)
            .padding(.horizontal, showsLabels ? 6 : 0)
        }
        .buttonStyle(.plain)
        .disabled(!document.canBeginSketchPattern)
        .help("Repeat selected curves in rows and columns")
        .accessibilityLabel("Rectangular Sketch Pattern")
        Button(action: document.beginSketchOutline) {
            HStack(spacing: 5) {
                Image(systemName: "square.inset.filled")
                if showsLabels { Text("Offset") }
            }
            .font(.caption.weight(.medium))
            .frame(minWidth: 30, minHeight: 26)
            .padding(.horizontal, showsLabels ? 6 : 0)
        }
        .buttonStyle(.plain)
        .disabled(!document.canBeginSketchOutline)
        .help("Offset a closed sketch boundary")
        .accessibilityLabel("Offset Outline")
        Button(action: document.beginSketchFillet) {
            HStack(spacing: 5) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                if showsLabels { Text("Fillet") }
            }
            .font(.caption.weight(.medium))
            .frame(minWidth: 30, minHeight: 26)
            .padding(.horizontal, showsLabels ? 6 : 0)
        }
        .buttonStyle(.plain)
        .disabled(!document.canBeginSketchFillet)
        .help("Round the corner where two sketch lines meet")
        .accessibilityLabel("Sketch Fillet")
        Button(action: document.beginSketchChamfer) {
            HStack(spacing: 5) {
                Image(systemName: "angle")
                if showsLabels { Text("Chamfer") }
            }
            .font(.caption.weight(.medium))
            .frame(minWidth: 30, minHeight: 26)
            .padding(.horizontal, showsLabels ? 6 : 0)
        }
        .buttonStyle(.plain)
        .disabled(!document.canBeginSketchChamfer)
        .help("Bevel the corner between two sketch lines")
        .accessibilityLabel("Sketch Chamfer")
        Divider().frame(height: 18).padding(.horizontal, 3)
        SketchConstraintMenu(document: document, tools: tools, session: session)
            .controlSize(.small)
            .padding(.leading, 3)
    }

    private func drawing(_ plane: Paper, marks: [SketchDimensionMark], trim: SketchTrim?,
                         extensionPreview: SketchExtend?, rejection: RejectedSketchEdit?) -> some View {
        let style = style
        let marquee = tools.marquee
        let selection = marquee?.prospectiveSelection ?? tools.selection
        let marqueeHits = Set(marquee?.hits.compactMap(\.entityId) ?? [])
        let marqueeInk = marquee.map(marqueeColor)
        let selectedEntities = Set(selection.compactMap(\.entityId))
        let related = marquee == nil ? session.draft.constraints.first { $0.id == activeConstraint }?.refs ?? [] : []
        let hoveredHandle = hover?.role == .entity ? nil : hover
        let drawingToolActive = tools.tool != .select
        let emphasized = Set(selection + related + [tools.highlightedReference, hoveredHandle].compactMap { $0 })
        let relatedEntities = Set(related.compactMap(\.entityId))
        let projected = session.projectedEntities
        let linked = session.linkedEntities
        let mirror = document.sketchMirror
        let outline = document.sketchOutline
        let corner = document.sketchFillet
        let paste = document.sketchPaste
        let pasted = paste?.preview
        let move = document.sketchMove
        let movePreview = move?.preview
        let cornerLines = corner?.lines ?? []
        let cornerReview = corner?.review
        let patternPreview = document.sketchPattern?.preview
        let circular = circularPatternPreview
        let geometryPreview = mirror?.preview ?? outline?.preview ?? pasted ?? patternPreview
        let editingMirror = mirror?.editingLink == nil ? nil : mirror?.preview
        let editingOffset = outline?.editingLink == nil ? nil : outline?.preview
        let previewDraft = cornerReview?.preview.session.draft ?? editingMirror?.session.draft ?? editingOffset?.session.draft ?? pasted?.session.draft
            ?? movePreview?.session.draft ?? patternPreview?.session.draft
        let previewCurves = editingMirror?.created ?? editingOffset?.created ?? pasted?.created ?? movePreview?.source ?? patternPreview?.created ?? []
        return Canvas { context, _ in
            drawGrid(context, plane)
            if let circular, let draft = patternPreview?.session.draft {
                drawCircularPatternGuide(circular, in: draft, plane: plane, context: context)
            }
            if let patternCenterPointer {
                drawPatternCenter(plane.screen(patternCenterPointer), color: style.count, in: context)
            }
            if let marquee, let marqueeInk {
                let start = plane.screen(marquee.start)
                let end = plane.screen(marquee.end)
                let box = Path(CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                                      width: abs(start.x - end.x), height: abs(start.y - end.y)))
                context.fill(box, with: .color(marqueeInk.opacity(0.13)))
                context.stroke(box, with: .color(marqueeInk),
                               style: StrokeStyle(lineWidth: 1.25, dash: marquee.mode == .crossing ? [5, 3] : []))
            }
            if let outline = session.supportOutline {
                var path = Path()
                for segment in outline.segments {
                    path.move(to: plane.screen(segment.start))
                    path.addLine(to: plane.screen(segment.end))
                }
                context.stroke(path, with: .color(style.secondary.opacity(0.68)), lineWidth: 1)
            }
            for entity in previewDraft?.entities ?? session.draft.entities where !previewCurves.contains(entity.id) {
                let chosen = selectedEntities.contains(entity.id)
                    || tools.highlightedReference?.entityId == entity.id || relatedEntities.contains(entity.id)
                    || hover == SketchRef(entity.id, .entity)
                let invalid = document.profileIssues.contains(entity.id.description)
                    || rejection?.entities.contains(entity.id) == true
                let isMirrorAxis = mirror?.axis == entity.id
                let isOutline = outline?.boundary == entity.id || outline?.preview?.source.contains(entity.id) == true
                let isCornerLine = cornerLines.contains(entity.id)
                let isCornerJoin = cornerReview?.preview.created.contains(entity.id) == true
                let ink = if isMirrorAxis { style.count }
                    else if invalid { style.invalid }
                    else if isCornerJoin { corner?.previewMatchesInputs == true ? style.count : style.secondary }
                    else if isCornerLine { style.linear }
                    else if isOutline { style.linear.opacity(0.75) }
                    else if chosen { marqueeHits.contains(entity.id) ? marqueeInk ?? style.linear : style.linear }
                    else if projected.contains(entity.id) || linked.contains(entity.id) { style.linear.opacity(0.75) }
                    else { style.ink }
                context.stroke(plane.path(for: entity.curve), with: .color(ink),
                               style: StrokeStyle(lineWidth: invalid || chosen || isMirrorAxis || isOutline || isCornerLine || isCornerJoin ? 2.4 : 1.6,
                                                  dash: entity.construction ? [5, 4] : []))
                if isCornerLine, let corner, corner.kind == .chamfer, corner.usesTwoSetbacks,
                   case .line(let start, let end) = entity.curve {
                    let a = plane.screen(start), b = plane.screen(end)
                    let dx = b.x - a.x, dy = b.y - a.y
                    let length = hypot(dx, dy)
                    if length > 42 {
                        let label = entity.id == corner.first ? "First" : "Second"
                        let position = CGPoint(x: (a.x + b.x) / 2 + 12 * dy / length,
                                               y: (a.y + b.y) / 2 - 12 * dx / length)
                        context.draw(Text(label).font(.caption2.weight(.semibold)).foregroundColor(style.linear), at: position)
                    }
                }
                if chosen && tools.tool == .select,
                   case .spline(let start, let control1, let control2, let end) = entity.curve {
                    let controls = Path {
                        $0.move(to: plane.screen(start))
                        $0.addLine(to: plane.screen(control1))
                        $0.move(to: plane.screen(end))
                        $0.addLine(to: plane.screen(control2))
                    }
                    context.stroke(controls, with: .color(style.linear.opacity(0.65)),
                                   style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            if let cornerReview {
                for removed in cornerReview.removed {
                    context.stroke(plane.path(for: removed), with: .color(style.invalid.opacity(0.8)),
                                   style: StrokeStyle(lineWidth: 1.8, dash: [4, 4]))
                }
            }
            if let trim {
                context.stroke(plane.path(for: trim.removed), with: .color(style.invalid),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
            if let extensionPreview {
                context.stroke(plane.path(for: extensionPreview.added), with: .color(style.linear),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 4]))
            }
            if let preview = geometryPreview {
                let previous = document.sketchPattern?.previewIsCurrent == false || mirror?.previewIsCurrent == false
                let previewInk = previous ? style.secondary : style.linear
                for entity in preview.session.draft.entities where preview.created.contains(entity.id) {
                    context.stroke(plane.path(for: entity.curve), with: .color(previewInk),
                                   style: StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [5, 4]))
                }
            }
            if let move, let preview = movePreview {
                drawMovePreview(preview, current: move.previewIsCurrent, in: plane, context: context)
            }
            if let paste, let anchor = paste.placement ?? pastePointer.map(plane.world) {
                drawPastePlacement(paste, at: anchor, in: plane, context: context)
            }
            func drawHandle(_ ref: SketchRef, _ point: Point2, emphasized: Bool) {
                let location = plane.screen(point)
                if drawingToolActive, hoveredHandle == ref {
                    let halo = CGRect(x: location.x - 7, y: location.y - 7, width: 14, height: 14)
                    context.stroke(Path(ellipseIn: halo), with: .color(style.linear), lineWidth: 1.5)
                }
                let radius = emphasized ? 4.0 : 2.7
                let marker = CGRect(x: location.x - radius, y: location.y - radius, width: 2 * radius, height: 2 * radius)
                let path = ref.role.isSplineControl ? Path(marker) : Path(ellipseIn: marker)
                context.fill(path, with: .color(emphasized ? style.linear : style.ink.opacity(0.72)))
            }
            let markers = previewDraft.map { handles(in: $0.entities) } ?? handles
            for (ref, point) in markers where !emphasized.contains(ref) { drawHandle(ref, point, emphasized: false) }
            for (ref, point) in markers where emphasized.contains(ref) { drawHandle(ref, point, emphasized: true) }
            if let snapHit, case .midpoint = snapHit.anchor {
                let center = plane.screen(snapHit.point)
                let marker = Path {
                    $0.move(to: CGPoint(x: center.x, y: center.y - 7))
                    $0.addLine(to: CGPoint(x: center.x + 7, y: center.y + 5))
                    $0.addLine(to: CGPoint(x: center.x - 7, y: center.y + 5))
                    $0.closeSubpath()
                }
                context.fill(marker, with: .color(style.paper))
                context.stroke(marker, with: .color(style.linear), lineWidth: 1.5)
            }
            if tools.tool == .select && !document.hasSketchPreviewCommand {
                for mark in marks {
                    let color = if rejection?.constraints.contains(mark.id) == true { style.invalid }
                    else { mark.angular ? style.count : style.linear }
                    let active = mark.id == activeConstraint
                    context.stroke(mark.path, with: .color(color.opacity(active ? 1 : 0.68)),
                                   lineWidth: active ? 1.5 : 1)
                }
            }
            if !tools.guides.isEmpty {
                context.stroke(guidePath(in: plane), with: .color(style.count), style: StrokeStyle(lineWidth: 1, dash: [4]))
                for point in tools.guides {
                    let p = plane.screen(point)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)),
                                 with: .color(style.count))
                }
            }
        }
            .contentShape(Rectangle())
            .background(style.paper)
            .gesture(DragGesture(minimumDistance: 3)
                .updating($trackingDrag) { _, tracking, _ in tracking = true }
                .onChanged { value in
                    guard active, document.showsSketchCanvas else { return }
                    if canvasDrag == nil { beginCanvasDrag(at: value.startLocation, plane: plane) }
                    updateCanvasDrag(value, plane: plane)
                }
                .onEnded { value in
                    defer { canvasDrag = nil }
                    guard active, document.showsSketchCanvas else { tools.cancelMarquee(); return }
                    updateCanvasDrag(value, plane: plane)
                    if case .marquee? = canvasDrag { tools.finishMarquee() }
                }
                .exclusively(before: SpatialTapGesture().onEnded {
                    if active, document.showsSketchCanvas, !ViewportNavigation.spaceHeld { click($0.location, plane: plane) }
                }))
            .onContinuousHover { phase in
                guard tools.marquee == nil else { return }
                switch phase {
                case .active(let location):
                    if let pattern = document.sketchPattern {
                        if pattern.pickingCenter {
                            patternCenterPointer = drawingSnap(at: location, plane: plane)?.point ?? plane.world(location)
                        }
                        return
                    }
                    if document.sketchMove != nil { return }
                    if let paste = document.sketchPaste {
                        if paste.placement == nil { pastePointer = location }
                        return
                    }
                    if document.sketchMirror != nil {
                        hover = copyReference(at: location, plane: plane, candidates: document.sketchMirrorAxes)
                        return
                    }
                    if document.sketchOutline != nil {
                        hover = document.sketchOutline?.editingLink == nil
                            ? copyReference(at: location, plane: plane, candidates: document.sketchOutlineOptions) : nil
                        return
                    }
                    if document.sketchFillet != nil {
                        hover = copyReference(at: location, plane: plane, candidates: document.sketchFilletOptions)
                        return
                    }
                    if tools.tool == .trim {
                        if tools.pendingTrim == nil {
                            _ = try? previewTrim(at: location, plane: plane, fromHover: true)
                        }
                        return
                    }
                    if tools.tool == .extend {
                        if tools.pendingExtend == nil { hoverExtension(at: location, plane: plane) }
                        return
                    }
                    if tools.tool == .select {
                        hover = plane.selectionHit(at: location, handles: handles, entities: session.draft.entities)?.reference
                    } else {
                        let hit = drawingSnap(at: location, plane: plane)
                        snapHit = hit
                        if let hit, case .point(let reference) = hit.anchor { hover = reference }
                        else { hover = nil }
                        guidePoint = hit?.point ?? plane.world(location)
                    }
                case .ended:
                    hover = nil
                    pastePointer = nil
                    patternCenterPointer = nil
                    guidePoint = nil
                    snapHit = nil
                    trimHover = nil
                    extendHover = nil
                }
            }
            .accessibilityLabel("Sketch drawing area")
    }

    private func drawCircularPatternGuide(_ pattern: SketchCircularPattern, in draft: SketchDraft, plane: Paper,
                                          context: GraphicsContext) {
        let source = pattern.sourceIDs.map { SketchRef($0, .entity) }
        let point = plane.screen(pattern.center)
        let color = style.count.opacity(document.sketchPattern?.previewIsCurrent == true ? 0.8 : 0.4)
        if let bounds = Paper.Bounds(draft: draft, selection: source) {
            let first = (bounds.minimum + bounds.maximum) / 2
            let direction = first - pattern.center
            let radius = simd_length(direction)
            if radius * plane.scale >= 1 {
                let orbit: Curve = abs(pattern.sweep) == 2 * .pi ? .circle(center: pattern.center, radius: radius)
                    : .arc(center: pattern.center, radius: radius, startAngle: atan2(direction.y, direction.x), sweep: pattern.sweep)
                context.stroke(plane.path(for: orbit), with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
                let radiusLine = Path {
                    $0.move(to: point)
                    $0.addLine(to: plane.screen(first))
                }
                context.stroke(radiusLine, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
            }
        }
        drawPatternCenter(point, color: color, in: context)
    }

    private func drawPatternCenter(_ center: CGPoint, color: Color, in context: GraphicsContext) {
        let mark = Path {
            $0.move(to: CGPoint(x: center.x - 8, y: center.y))
            $0.addLine(to: CGPoint(x: center.x + 8, y: center.y))
            $0.move(to: CGPoint(x: center.x, y: center.y - 8))
            $0.addLine(to: CGPoint(x: center.x, y: center.y + 8))
        }
        context.stroke(mark, with: .color(color), lineWidth: 1.5)
    }

    private func drawMovePreview(_ preview: SketchGeometryPreview, current: Bool, in plane: Paper, context: GraphicsContext) {
        for entity in session.draft.entities where preview.source.contains(entity.id) {
            context.stroke(plane.path(for: entity.curve), with: .color(style.secondary.opacity(0.65)),
                           style: StrokeStyle(lineWidth: 1.6, dash: entity.construction ? [5, 4] : []))
        }
        for entity in preview.session.draft.entities where preview.source.contains(entity.id) {
            context.stroke(plane.path(for: entity.curve), with: .color(style.linear.opacity(current ? 1 : 0.65)),
                           style: StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [5, 4]))
        }
    }

    private func drawPastePlacement(_ paste: SketchPasteDraft, at anchor: Point2, in plane: Paper, context: GraphicsContext) {
        if paste.preview == nil {
            let geometry = paste.payload.geometry
            let offset = anchor - geometry.anchor
            for entity in geometry.entities {
                let curve = entity.curve.translated(by: offset)
                context.stroke(plane.path(for: curve), with: .color(style.linear.opacity(0.75)),
                               style: StrokeStyle(lineWidth: 1.6, dash: [5, 4]))
            }
        }
        let screen = plane.screen(anchor)
        let mark = Path { path in
            path.addEllipse(in: CGRect(x: screen.x - 4, y: screen.y - 4, width: 8, height: 8))
            path.move(to: CGPoint(x: screen.x - 8, y: screen.y))
            path.addLine(to: CGPoint(x: screen.x + 8, y: screen.y))
            path.move(to: CGPoint(x: screen.x, y: screen.y - 8))
            path.addLine(to: CGPoint(x: screen.x, y: screen.y + 8))
        }
        context.stroke(mark, with: .color(paste.preview == nil ? style.linear : style.valid), lineWidth: 1.5)
    }

    private func guidePath(in plane: Paper) -> Path {
        var points = tools.guides
        guard let anchor = points.first, let guidePoint else {
            return Path { $0.addLines(points.map(plane.screen)) }
        }
        switch tools.tool {
        case .select, .line, .trim, .extend:
            points = [anchor, guidePoint]
        case .rectangle:
            points = [anchor, Point2(guidePoint.x, anchor.y), guidePoint, Point2(anchor.x, guidePoint.y), anchor]
        case .circle:
            return plane.path(for: .circle(center: anchor, radius: simd_distance(anchor, guidePoint)))
        case .arc:
            if points.count == 2, let arc = try? Curve.through(anchor, points[1], guidePoint),
               arc.isValid(in: session.draft.coordinateSpace) {
                return plane.path(for: arc)
            }
            points.append(guidePoint)
        case .spline:
            if points.count == 3 {
                return plane.path(for: .spline(start: anchor, control1: points[1], control2: points[2], end: guidePoint))
            }
            points.append(guidePoint)
        }
        return Path { $0.addLines(points.map(plane.screen)) }
    }

    private var supportLabel: String {
        let support: String
        switch (session.support, session.secondSupport) {
        case (.vertex, _): support = "Three Vertices"
        case (_, .edge): support = "Angled plane"
        case (_, .some): support = "Midplane"
        case (.datum(let plane), nil): support = plane.rawValue
        case (.pathNormal(let path, let segment, let endpoint), nil):
            let curve = document.sweepPathSegments(in: path).first { $0.id == segment }?.curve
            let position = endpoint.positionTitle(on: curve, angle: session.pathAngle?.value,
                                                  distance: session.pathDistance?.value, unit: document.unit)
            support = "Normal to path · \(position)"
        default: support = "Planar face"
        }
        guard session.planeOffset.value != 0 else { return support }
        let offset = Dimensions.format(session.planeOffset.value, unit: document.unit)
        return "\(support) · Offset \(offset) \(document.unit.rawValue)"
    }

    private var handles: [(SketchRef, Point2)] { handles(in: session.draft.entities) }

    private var authoredSketchEntities: [SketchEntity] {
        let linked = session.linkedEntities
        return session.draft.entities.filter { !linked.contains($0.id) }
    }

    private func drawingSnap(at location: CGPoint, plane: Paper) -> Paper.SnapHit? {
        let editable = authoredSketchEntities
        return plane.drawingSnap(at: location, handles: handles(in: editable), entities: editable)
    }

    private func handles(in entities: [SketchEntity]) -> [(SketchRef, Point2)] {
        let related = session.draft.constraints.first { $0.id == activeConstraint }?.refs ?? []
        let revealed = Set((tools.selection + related + [hover, tools.highlightedReference].compactMap { $0 }).compactMap(\.entityId))
        let points = entities.flatMap { entity in
            entity.pointHandles.filter { handle in
                !handle.reference.role.isSplineControl || (tools.tool == .select && revealed.contains(entity.id))
            }
        }
        return [(.origin, .zero)] + points
    }

    private var movedCurveBounds: Paper.Bounds? {
        guard let preview = document.sketchMove?.preview else { return nil }
        let moved = preview.source.map { SketchRef($0, .entity) }
        return Paper.Bounds(draft: preview.session.draft, selection: moved)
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
        let bounds = arrangementBounds ?? Paper.Bounds(draft: session.draft)
            ?? session.supportOutline.map { Paper.Bounds(minimum: $0.minimum, maximum: $0.maximum) }
        if let bounds, let proposal = movedCurveBounds {
            setFraming(.fitted(.init(minimum: simd_min(bounds.minimum, proposal.minimum),
                                     maximum: simd_max(bounds.maximum, proposal.maximum))))
            return
        }
        setFraming(bounds.map(Paper.Framing.fitted) ?? .initial)
    }

    private func updateViewport(_ paper: Paper) {
        setFraming(.manual(center: paper.center, zoom: paper.zoom))
    }

    private func setFraming(_ value: Paper.Framing) {
        cancelMarqueeDrag()
        framing = value
        hover = nil
        guidePoint = nil
        snapHit = nil
        trimHover = nil
        extendHover = nil
    }

    private func beginCanvasDrag(at location: CGPoint, plane: Paper) {
        let modifiers = (NSApp.currentEvent?.modifierFlags ?? []).union(NSEvent.modifierFlags)
        if ViewportNavigation.spaceHeld || modifiers.contains(.shift) {
            canvasDrag = .pan(plane.center)
        } else if tools.tool == .select, !document.hasSketchPreviewCommand {
            let editable = authoredSketchEntities
            if let point = plane.pointDrag(at: location, handles: handles(in: editable), entities: editable) {
                canvasDrag = .point(point)
            } else if document.canChooseSketchTool, !document.isSolvingSketchDraft,
                      plane.selectionHit(at: location, handles: handles, entities: session.draft.entities) == nil {
                hover = nil
                tools.beginMarquee(at: plane.world(location), toggling: modifiers.contains(.command))
                canvasDrag = .marquee
            } else {
                canvasDrag = .ignored
            }
        } else {
            canvasDrag = .ignored
        }
    }

    private func updateCanvasDrag(_ value: DragGesture.Value, plane: Paper) {
        switch canvasDrag {
        case .pan(let center):
            let start = Paper(size: plane.size, center: center, zoom: plane.zoom)
            updateViewport(start.panned(by: value.translation))
        case .point(let point):
            // Allow one macOS point of cursor quantization at any sketch zoom.
            document.dragSketchPoint(point.reference, to: point.target(at: value.location, in: plane),
                                     cursorTolerance: 1 / plane.scale, gesture: point.id)
        case .marquee:
            guard tools.tool == .select, !document.hasSketchPreviewCommand else { cancelMarqueeDrag(); return }
            tools.updateMarquee(to: plane.world(value.location), in: session.draft.entities)
        case .ignored, nil:
            break
        }
    }

    private func cancelCanvasDrag() {
        if canvasDrag != nil { canvasDrag = .ignored }
        tools.cancelMarquee()
    }

    private func cancelMarqueeDrag() {
        if case .marquee? = canvasDrag { cancelCanvasDrag() }
    }

    private func click(_ location: CGPoint, plane: Paper) {
        if let pattern = document.sketchPattern {
            if pattern.pickingCenter {
                document.setSketchPatternCenter(drawingSnap(at: location, plane: plane)?.point ?? plane.world(location))
            }
            return
        }
        if document.sketchMove != nil { return }
        if document.sketchPaste != nil {
            document.placeSketchPaste(at: plane.world(location))
            return
        }
        if document.sketchMirror != nil {
            if let axis = copyReference(at: location, plane: plane, candidates: document.sketchMirrorAxes)?.entityId {
                document.chooseSketchMirrorAxis(axis)
            }
            return
        }
        if document.sketchOutline != nil {
            if let boundary = copyReference(at: location, plane: plane, candidates: document.sketchOutlineOptions)?.entityId {
                document.setSketchOutlineBoundary(boundary)
            }
            return
        }
        if document.sketchFillet != nil {
            if let line = copyReference(at: location, plane: plane, candidates: document.sketchFilletOptions)?.entityId {
                document.pickSketchFilletLine(line)
            }
            return
        }
        if tools.tool == .extend {
            guard tools.pendingExtend == nil else { return }
            do { stageExtension(at: try extendEndpoint(at: location, plane: plane)) }
            catch { document.report(error) }
            return
        }
        if tools.tool == .trim {
            do {
                let trim = try previewTrim(at: location, plane: plane)
                if trim.releasedConstraints.isEmpty {
                    tools.pendingTrim = nil
                    document.trimSketch(trim, releasingConstraints: false)
                } else {
                    tools.pendingTrim = trim
                }
            } catch {
                tools.pendingTrim = nil
                document.report(error)
            }
            return
        }
        if tools.tool == .select {
            select(at: location, plane: plane)
            return
        }
        let nearest = drawingSnap(at: location, plane: plane)
        tools.guides.append(nearest?.point ?? plane.world(location))
        tools.guideSnaps.append(nearest?.anchor)
        let tool = tools.tool
        guard tools.guides.count == tool.pointCount else { return }
        let guides = tools.guides
        let snaps = tools.guideSnaps
        tools.choose(tool)
        document.editSketch { draft in
            try SketchTools.draw(tool, guides: guides, snaps: snaps, in: &draft)
        }
    }

    private func previewTrim(at location: CGPoint, plane: Paper, fromHover: Bool = false) throws -> SketchTrim {
        let point = plane.world(location)
        guard let curve = closestEntity(point, limit: 8 / plane.scale) else {
            if fromHover { trimHover = nil }
            throw SketchError.invalid("Click a sketch curve to trim.")
        }
        guard !session.projectedEntities.contains(curve.id) else {
            if fromHover { trimHover = nil }
            throw SketchError.invalid("Make the projected edge independent before trimming it.")
        }
        guard !session.linkedEntities.contains(curve.id) else {
            if fromHover { trimHover = nil }
            throw SketchError.invalid("Make the linked curve independent before trimming it.")
        }
        let draft = session.draft
        let plan: Result<SketchTrimPlan, Error>
        if let trimHover, trimHover.draft == draft, trimHover.curve == curve.id {
            plan = trimHover.plan
        } else {
            plan = Result { try draft.trimPlan(for: curve.id) }
        }
        let preview = Result { try plan.get().preview(near: point) }
        if fromHover {
            trimHover = TrimHover(draft: draft, curve: curve.id, plan: plan, span: try? preview.get())
        }
        return try preview.get()
    }

    private func trimPrompt(_ trim: SketchTrim?) -> String? {
        guard let trim, !trim.releasedConstraints.isEmpty else { return nil }
        return "Click to review the affected constraints."
    }

    private func trimReview(_ trim: SketchTrim) -> some View {
        let labels = trim.releasedConstraints.map(\.kind.title).joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 7) {
            Text("This trim removes \(labels).")
            HStack(spacing: 8) {
                Button("Keep Span") {
                    tools.pendingTrim = nil
                    trimHover = nil
                }
                Button("Trim and Remove Constraints") {
                    tools.pendingTrim = nil
                    trimHover = nil
                    document.trimSketch(trim, releasingConstraints: true)
                }
                .buttonStyle(.borderedProminent)
                .tint(style.invalid)
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
    }

    private var selectedExtendEndpoint: SketchRef? {
        guard tools.selection.count == 1, let reference = tools.selection.first,
              reference.role == .start || reference.role == .end else { return nil }
        return reference
    }

    private func extendEndpoint(at location: CGPoint, plane: Paper) throws -> SketchRef {
        let points = handles.filter { $0.0.role == .start || $0.0.role == .end }
        let hits = plane.pointHits(points, at: location, preferOrigin: false)
        guard let nearest = hits.first else { throw SketchError.invalid("Click a line or arc endpoint to extend.") }
        let tied = hits.filter { simd_distance($0.1, nearest.1) * plane.scale <= 1 }
        if let selectedExtendEndpoint, tied.contains(where: { $0.0 == selectedExtendEndpoint }) {
            return selectedExtendEndpoint
        }
        guard tied.count == 1 else {
            throw SketchError.invalid("Several endpoints are here. Select the intended endpoint in Entities.")
        }
        return nearest.0
    }

    private func hoverExtension(at location: CGPoint, plane: Paper) {
        guard !document.isSolvingSketchDraft, let endpoint = try? extendEndpoint(at: location, plane: plane) else {
            hover = nil
            extendHover = nil
            return
        }
        hover = endpoint
        if extendHover?.reference != endpoint || extendHover?.draft != session.draft {
            extendHover = ExtendHover(draft: session.draft, reference: endpoint,
                                      preview: Result { try document.previewSketchExtension(at: endpoint) })
        }
    }

    private func stageExtension(at endpoint: SketchRef) {
        do {
            try document.stageSketchExtension(at: endpoint)
            extendHover = nil
            hover = endpoint
        } catch {
            document.report(error)
        }
    }

    private func extendReview(_ preview: SketchExtend) -> some View {
        let removesConstraints = !preview.releasedConstraints.isEmpty
        let labels = preview.releasedConstraints.map(\.kind.title).joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 7) {
            Text(removesConstraints ? "Extending this endpoint removes \(labels)." : "Extend to the highlighted boundary.")
            HStack(spacing: 8) {
                Button("Cancel") {
                    tools.pendingExtend = nil
                    extendHover = nil
                    hover = nil
                }
                Button(removesConstraints ? "Extend and Remove Constraints" : "Extend Endpoint") {
                    extendHover = nil
                    hover = nil
                    document.extendSketch(preview, releasingConstraints: removesConstraints)
                }
                .buttonStyle(.borderedProminent)
                .tint(removesConstraints ? style.invalid : style.linear)
                .disabled(document.isSolvingSketchDraft || !document.canChooseSketchTool)
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
    }

    private func select(at location: CGPoint, plane: Paper) {
        let additive = (NSApp.currentEvent?.modifierFlags ?? []).union(NSEvent.modifierFlags).contains(.shift)
        let handles = handles
        guard let hit = plane.selectionHit(at: location, handles: handles, entities: session.draft.entities) else {
            if !additive { tools.clearSelection() }
            return
        }
        if !additive, let point = hit.point, let selected = tools.selection.last {
            let coincident = plane.pointHits(handles, at: location, preferOrigin: false).filter {
                simd_distance($0.1, point) * plane.scale <= 1
            }
            if let index = coincident.firstIndex(where: { $0.0 == selected }) {
                tools.select(coincident[(index + 1) % coincident.count].0, additive: false)
                return
            }
        }
        tools.select(hit.reference, additive: additive)
    }

    private func copyReference(at location: CGPoint, plane: Paper, candidates: [SketchEntity]) -> SketchRef? {
        closestEntity(plane.world(location), limit: Paper.pointHitRadius / plane.scale, among: candidates)
            .map { SketchRef($0.id, .entity) }
    }

    private func closestEntity(_ point: Point2, limit: Double,
                               among entities: [SketchEntity]? = nil) -> (id: CADID, distance: Double)? {
        var nearest: (CADID, Double)?
        for entity in entities ?? session.draft.entities {
            let distance = entity.curve.distance(to: point, splineDeviation: limit / 32)
            if distance <= limit, nearest.map({ distance < $0.1 }) ?? true {
                nearest = (entity.id, distance)
            }
        }
        return nearest
    }

    private func drawGrid(_ context: GraphicsContext, _ plane: Paper) {
        let interval = pow(10, ceil(log10(12 / plane.scale)))
        func grid(vertical: Bool) {
            let size = vertical ? plane.size.width : plane.size.height
            let origin = vertical ? plane.screen(.zero).x : plane.screen(.zero).y
            let step = interval * plane.scale
            let start = origin.truncatingRemainder(dividingBy: step)
            var path = Path()
            for value in stride(from: start, through: size, by: step) {
                path.move(to: vertical ? CGPoint(x: value, y: 0) : CGPoint(x: 0, y: value))
                path.addLine(to: vertical ? CGPoint(x: value, y: plane.size.height) : CGPoint(x: plane.size.width, y: value))
            }
            context.stroke(path, with: .color(style.ink.opacity(0.085)), lineWidth: 1)
        }
        grid(vertical: true); grid(vertical: false)
        let origin = plane.screen(.zero)
        var axes = Path()
        axes.move(to: CGPoint(x: 0, y: origin.y)); axes.addLine(to: CGPoint(x: plane.size.width, y: origin.y))
        axes.move(to: CGPoint(x: origin.x, y: 0)); axes.addLine(to: CGPoint(x: origin.x, y: plane.size.height))
        context.stroke(axes, with: .color(style.ink.opacity(0.32)), lineWidth: 1)
    }
}

struct Paper {
    static let pointHitRadius: CGFloat = 8

    struct Bounds: Equatable {
        let minimum: Point2
        let maximum: Point2

        init(minimum: Point2, maximum: Point2) {
            self.minimum = minimum
            self.maximum = maximum
        }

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
            case .line(let first, let second):
                return [first, second]
            case .circle(let center, let radius):
                return [center - Point2(repeating: radius), center + Point2(repeating: radius)]
            case .arc(let center, let radius, let start, let sweep):
                // Include exact cardinal extrema on the occupied sweep in addition to its endpoints.
                var angles = [start, start + sweep]
                for angle in [0, Double.pi / 2, .pi, 3 * .pi / 2] {
                    if Curve.positiveAngle(sweep > 0 ? angle - start : start - angle) <= abs(sweep) {
                        angles.append(angle)
                    }
                }
                return angles.map { center + radius * Point2(cos($0), sin($0)) }
            case .spline(let start, let control1, let control2, let end):
                return [start, control1, control2, end]
            }
        }
    }

    enum Framing {
        case manual(center: Point2, zoom: Double)
        case fitted(Bounds)

        static let initial = Self.manual(center: Point2(30, 20), zoom: 1)

        func paper(in size: CGSize) -> Paper {
            switch self {
            case .manual(let center, let zoom):
                return Paper(size: size, center: center, zoom: zoom)
            case .fitted(let bounds):
                // Leave room around the outline for handles, dimensions, and canvas controls.
                let horizontalInset = min(52, size.width / 5)
                let verticalInset = min(56, size.height / 5)
                let span = bounds.maximum - bounds.minimum
                let widthScale = max(1, size.width - 2 * horizontalInset) / max(0.001, span.x)
                let heightScale = max(1, size.height - 2 * verticalInset) / max(0.001, span.y)
                let baseScale = max(1, min(size.width, size.height)) / 90
                let zoom = Paper.clampedZoom(min(widthScale, heightScale) / baseScale)
                return Paper(size: size, center: (bounds.minimum + bounds.maximum) / 2, zoom: zoom)
            }
        }
    }

    struct SelectionHit {
        let reference: SketchRef
        let point: Point2?
    }

    struct SnapHit {
        let anchor: SketchSnap
        let point: Point2
    }

    struct PointDrag {
        let id = UUID()
        let reference: SketchRef
        let grabOffset: Point2

        func target(at location: CGPoint, in paper: Paper) -> Point2 {
            paper.world(location) + grabOffset
        }
    }

    let size: CGSize
    let center: Point2
    let zoom: Double
    var scale: Double { max(1, min(size.width, size.height)) / 90 * zoom }
    func screen(_ p: Point2) -> CGPoint {
        CGPoint(x: size.width / 2 + (p.x - center.x) * scale, y: size.height / 2 - (p.y - center.y) * scale)
    }
    func world(_ p: CGPoint) -> Point2 {
        center + Point2((p.x - size.width / 2) / scale, (size.height / 2 - p.y) / scale)
    }

    func pointHits(_ handles: [(SketchRef, Point2)], at cursor: CGPoint,
                   preferOrigin: Bool) -> [(SketchRef, Point2)] {
        let visible = CGRect(origin: .zero, size: size)
        return handles.compactMap { handle -> (ref: SketchRef, point: Point2, distance: CGFloat)? in
            let point = screen(handle.1)
            guard visible.contains(point) else { return nil }
            let distance = hypot(point.x - cursor.x, point.y - cursor.y)
            return distance <= Self.pointHitRadius ? (handle.0, handle.1, distance) : nil
        }.sorted {
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            return Self.pointPrecedes($0.ref, $1.ref, preferOrigin: preferOrigin)
        }.map { ($0.ref, $0.point) }
    }

    func drawingSnap(at cursor: CGPoint, handles: [(SketchRef, Point2)], entities: [SketchEntity]) -> SnapHit? {
        var best = pointHits(handles, at: cursor, preferOrigin: true).first.map {
            SnapHit(anchor: .point($0.0), point: $0.1)
        }
        func distance(to screenPoint: CGPoint) -> CGFloat {
            hypot(screenPoint.x - cursor.x, screenPoint.y - cursor.y)
        }
        var bestDistance = best.map { distance(to: screen($0.point)) } ?? .infinity
        let visible = CGRect(origin: .zero, size: size)
        for entity in entities {
            guard let midpoint = entity.curve.lineMidpoint else { continue }
            let position = screen(midpoint)
            let separation = distance(to: position)
            // Ordinary handles retain priority at equal distance. Equal midpoints follow sketch order.
            if visible.contains(position), separation <= Self.pointHitRadius, separation < bestDistance {
                best = SnapHit(anchor: .midpoint(entity.id), point: midpoint)
                bestDistance = separation
            }
        }
        return best
    }

    func selectionHit(at location: CGPoint, handles: [(SketchRef, Point2)], entities: [SketchEntity]) -> SelectionHit? {
        let cursor = world(location)
        let points = pointHits(handles, at: location, preferOrigin: false)
        let curves = entities.compactMap { entity -> (CADID, Double)? in
            let distance = entity.curve.distance(to: cursor, splineDeviation: 0.25 / scale) * scale
            return distance <= Self.pointHitRadius ? (entity.id, distance) : nil
        }
        let nearestPoint = points.first.map { simd_distance($0.1, cursor) * scale } ?? .infinity
        let nearestCurve = curves.map(\.1).min() ?? .infinity
        let tieLimit = min(nearestPoint, nearestCurve) + 1
        // All sketch hits share one plane. Prefer points in the tie group, then stable order.
        if let point = points.lazy.filter({ simd_distance($0.1, cursor) * scale <= tieLimit }).min(by: {
            Self.pointPrecedes($0.0, $1.0, preferOrigin: false)
        }) {
            return SelectionHit(reference: point.0, point: point.1)
        }
        return curves.first { $0.1 <= tieLimit }.map { SelectionHit(reference: SketchRef($0.0, .entity), point: nil) }
    }

    func pointDrag(at location: CGPoint, handles: [(SketchRef, Point2)], entities: [SketchEntity]) -> PointDrag? {
        guard let hit = selectionHit(at: location, handles: handles, entities: entities),
              hit.reference != .origin, let point = hit.point else { return nil }
        return PointDrag(reference: hit.reference, grabOffset: point - world(location))
    }

    private static func pointPrecedes(_ first: SketchRef, _ second: SketchRef, preferOrigin: Bool) -> Bool {
        if (first == .origin) != (second == .origin) {
            return preferOrigin ? first == .origin : second == .origin
        }
        if first.entityId != second.entityId {
            return (first.entityId?.description ?? "") < (second.entityId?.description ?? "")
        }
        return first.role.rawValue < second.role.rawValue
    }

    static func clampedZoom(_ value: Double) -> Double { min(65_000, max(0.00001, value)) }

    func panned(by delta: CGSize) -> Paper {
        Paper(size: size, center: center + Point2(-delta.width, delta.height) / scale, zoom: zoom)
    }

    func magnified(by factor: Double, around anchor: CGPoint) -> Paper {
        let changed = Paper(size: size, center: center, zoom: Self.clampedZoom(zoom * factor))
        return Paper(size: size, center: center + world(anchor) - changed.world(anchor), zoom: changed.zoom)
    }

    func path(for curve: Curve) -> Path {
        if case .spline(let start, let control1, let control2, let end) = curve {
            return Path { path in
                path.move(to: screen(start))
                path.addCurve(to: screen(end), control1: screen(control1), control2: screen(control2))
            }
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
        case .line(let a, let b): return [[screen(a), screen(b)]]
        case .circle(let c, let r): (center, radius, start, sweep) = (c, r, 0, 2 * .pi)
        case .arc(let c, let r, let a, let s): (center, radius, start, sweep) = (c, r, a, s)
        case .spline:
            return curve.splinePoints(maximumDeviation: 0.25 / scale).map { [$0.map(screen)] } ?? []
        }
        let origin = screen(center)
        let projectedRadius = radius * scale
        let length = abs(sweep)
        guard projectedRadius > 0, projectedRadius.isFinite, length > 0, length.isFinite else { return [] }
        let direction = sweep > 0 ? 1.0 : -1.0
        let visible = CGRect(origin: .zero, size: size).insetBy(dx: -3, dy: -3)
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
            if (-1...1).contains(cosine) {
                let angle = acos(cosine)
                addStop(at: angle)
                addStop(at: -angle)
            }
        }
        for edge in [visible.minY, visible.maxY] {
            let sine = (origin.y - edge) / projectedRadius
            if (-1...1).contains(sine) {
                let angle = asin(sine)
                addStop(at: angle)
                addStop(at: .pi - angle)
            }
        }
        stops.sort()
        var runs: [ClosedRange<Double>] = []
        for (lower, upper) in zip(stops, stops.dropFirst()) where upper > lower {
            guard visible.contains(point(at: (lower + upper) / 2)) else { continue }
            if let last = runs.last, last.upperBound == lower {
                runs[runs.count - 1] = last.lowerBound...upper
            } else {
                runs.append(lower...upper)
            }
        }

        // Sagitta = 2R sin²(step/4), evaluated without subtracting nearly equal numbers.
        let step = min(.pi / 2, 4 * asin(sqrt(min(1, 0.25 / (2 * projectedRadius)))))
        return runs.map { run in
            let extent = run.upperBound - run.lowerBound
            let segments = max(1, Int(ceil(extent / step)))
            return (0...segments).map { point(at: run.lowerBound + extent * Double($0) / Double(segments)) }
        }
    }
}

struct SketchInspector: View {
    private enum Input {
        case rectangleX, rectangleY, width, height
        case centeredDiameter, centerX, centerY, positionedDiameter
        case slotX, slotY, slotDistance, slotWidth
        case polygonX, polygonY, polygonDiameter
        case roundedX, roundedY, roundedWidth, roundedHeight, roundedRadius
    }

    private enum PolygonSize: String, CaseIterable {
        case inscribed = "Inscribed diameter"
        case circumscribed = "Circumscribed diameter"

        func diameterFactor(sides: Int) -> Double {
            self == .inscribed ? 2 * cos(.pi / Double(sides)) : 2
        }
    }

    private struct InputIssue: LocalizedError {
        let field: Input
        let message: String
        var errorDescription: String? { message }
    }

    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let session: SketchSession
    let planeOffsetFocus: UUID?
    @State private var rectanglePlacement: SketchDraft.RectanglePlacement
    @State private var rectangleX = "0"
    @State private var rectangleY = "0"
    @State private var width = "60"
    @State private var height = "40"
    @State private var diameter = "10"
    @State private var circleX = "10"
    @State private var circleY = "10"
    @State private var positionedDiameter = "6"
    @State private var slotAxis = SketchDraft.SlotAxis.horizontal
    @State private var slotX: String
    @State private var slotY: String
    @State private var slotDistance: String
    @State private var slotWidth: String
    @State private var polygonSides = 6
    @State private var polygonOrientation = SketchDraft.PolygonOrientation.flatBottom
    @State private var polygonSize = PolygonSize.inscribed
    @State private var polygonX = "0"
    @State private var polygonY = "0"
    @State private var polygonDiameter: String
    @State private var polygonInputsExpanded = false
    @State private var roundedInputsExpanded = false
    @State private var roundedPlacement: SketchDraft.RectanglePlacement
    @State private var roundedX = "0"
    @State private var roundedY = "0"
    @State private var roundedWidth: String
    @State private var roundedHeight: String
    @State private var roundedRadius: String
    @State private var inputIssue: InputIssue?
    @State private var dimensionDrafts: [CADID: SketchDimensionDraft] = [:]
    @State private var dimensionFailure: SketchDimensionDraft.Failure?
    @State private var expandedPoints: Set<CADID> = []
    @State private var constraintsExpanded = false
    @State private var planeOffsetDraft: String?
    @State private var planeOffsetIssue: String?
    @Environment(\.colorScheme) private var colorScheme
    private var style: WorkspaceStyle { WorkspaceStyle(light: colorScheme == .light) }

    init(document: SceneDocument, tools: SketchTools, session: SketchSession, planeOffsetFocus: UUID? = nil) {
        self.document = document
        self.tools = tools
        self.session = session
        self.planeOffsetFocus = planeOffsetFocus
        let rectanglePlacement: SketchDraft.RectanglePlacement = if case .pathNormal = session.support {
            .center
        } else {
            .lowerLeft
        }
        _rectanglePlacement = State(initialValue: rectanglePlacement)
        _roundedPlacement = State(initialValue: rectanglePlacement)
        _slotX = State(initialValue: Dimensions.format(10, unit: document.unit))
        _slotY = State(initialValue: Dimensions.format(20, unit: document.unit))
        _slotDistance = State(initialValue: Dimensions.format(25, unit: document.unit))
        _slotWidth = State(initialValue: Dimensions.format(8, unit: document.unit))
        _polygonDiameter = State(initialValue: Dimensions.format(24, unit: document.unit))
        _roundedWidth = State(initialValue: Dimensions.format(60, unit: document.unit))
        _roundedHeight = State(initialValue: Dimensions.format(40, unit: document.unit))
        _roundedRadius = State(initialValue: Dimensions.format(6, unit: document.unit))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Edit Sketch").font(.headline)
            if let deletion = document.sketchSelectionDeletion {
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
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: tools.focusRequest) { _, _ in
                    guard let id = tools.focusedConstraint,
                          let constraint = session.draft.constraints.first(where: { $0.id == id }) else { return }
                    if !constraint.kind.hasScalar, constraint.kind != .fixPoint {
                        constraintsExpanded = true
                        Task { @MainActor in
                            await Task.yield()
                            scroll.scrollTo(id)
                        }
                    } else {
                        scroll.scrollTo(id, anchor: .top)
                    }
                }
                .onChange(of: tools.precisionInputRequest) { _, request in
                    guard let request else { return }
                    switch request.input {
                    case .dimensionedRectangle: break
                    case .regularPolygon: polygonInputsExpanded = true
                    case .roundedRectangle: roundedInputsExpanded = true
                    }
                    Task { @MainActor in
                        await Task.yield()
                        scroll.scrollTo(request.input, anchor: .top)
                    }
                }
            }
            if let message = inputIssue?.message ?? document.error ?? document.rejectedSketchEdit?.message {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel Sketch", action: document.cancelSketchEditing)
                Spacer()
                Button("Finish Sketch", action: finish).buttonStyle(.borderedProminent)
                    .disabled(document.isWorking)
            }
        }
        .padding(13)
        .onChange(of: session.draft.constraints) { reconcileDimensions() }
        .onChange(of: session.dimensionFormulas) { reconcileDimensions() }
        .onChange(of: document.unit) { _, _ in
            dimensionDrafts = [:]
            dimensionFailure = nil
            resetPlaneOffsetDraft()
        }
        .onChange(of: document.sketchDraftRestore) { _, _ in
            dimensionDrafts = [:]
            dimensionFailure = nil
            inputIssue = nil
            resetPlaneOffsetDraft()
        }
    }

    private func selectedCurveDeletion(_ deletion: SketchDeletion) -> some View {
        func count(_ number: Int, _ singular: String) -> String {
            "\(number.formatted()) \(singular)\(number == 1 ? "" : "s")"
        }
        var impact = [count(deletion.entityIDs.count, "curve")]
        if !deletion.outlineIDs.isEmpty { impact.append(count(deletion.outlineIDs.count, "linked offset")) }
        if !deletion.patternIDs.isEmpty { impact.append(count(deletion.patternIDs.count, "sketch pattern")) }
        if !deletion.mirrorIDs.isEmpty { impact.append(count(deletion.mirrorIDs.count, "linked mirror")) }
        if !deletion.constraintIDs.isEmpty { impact.append(count(deletion.constraintIDs.count, "constraint")) }
        return VStack(alignment: .leading, spacing: 4) {
            Button(role: .destructive, action: document.deleteSelectedSketchCurves) {
                Label("Delete Selected Curves", systemImage: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(!document.canDeleteSketchSelection)
            Text("Removes \(impact.formatted(.list(type: .and))).")
                .font(.caption)
                .foregroundStyle(style.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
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
            } catch {
                return true
            }
        }
        if let dimensionFailure, dimensionDrafts[dimensionFailure.constraint] == nil { self.dimensionFailure = nil }
    }

    private func dimensionEdit(_ draft: SketchDimensionDraft, for constraint: SketchConstraint) throws -> SketchDimensionEdit? {
        try draft.edit(for: constraint, unit: document.unit, formulas: session.dimensionFormulas, parameters: document.parameterValues)
    }

    private func finish() {
        let offset: SketchDimensionInput?
        do {
            offset = try readPlaneOffset()
            planeOffsetIssue = nil
        } catch {
            planeOffsetIssue = error.localizedDescription
            return
        }
        do {
            var changes: [CADID: SketchDimensionEdit] = [:]
            for constraint in session.draft.constraints {
                guard let draft = dimensionDrafts[constraint.id],
                      let edit = try dimensionEdit(draft, for: constraint) else { continue }
                changes[constraint.id] = edit
            }
            dimensionFailure = nil
            document.finishSketch(applying: changes, planeOffset: offset)
        } catch let failure as SketchDimensionDraft.Failure {
            dimensionFailure = failure
            tools.focus(failure.constraint)
        } catch { document.report(error) }
    }

    private var planeOffsetText: String {
        session.planeOffset.formula?.localized() ?? Dimensions.format(session.planeOffset.value, unit: document.unit)
    }

    private var planeOffsetEditor: some View {
        let text = Binding(get: { planeOffsetDraft ?? planeOffsetText }, set: {
            planeOffsetDraft = $0 == planeOffsetText ? nil : $0
            planeOffsetIssue = nil
        })
        let scrub = ModelDimensionField.Scrub(value: session.planeOffset.value, step: 1, bounds: SketchParameters.planeOffsetRange) {
            value, gesture in
            resetPlaneOffsetDraft()
            document.setSketchPlaneOffset(.init(value: value), gesture: gesture)
        }
        let canScrub = session.planeOffset.formula == nil && planeOffsetDraft == nil && !document.isWorking
        let issue = planeOffsetIssue ?? (session.placedFrame == nil && planeOffsetDraft == nil
            ? "Adjust the offset to fit the current sketch plane." : nil)
        let direction: String = if case .datum(let plane) = session.support {
            switch plane {
            case .xy: "+Z"
            case .xz: "−Y"
            case .yz: "+X"
            }
        } else if case .pathNormal = session.support {
            "the selected segment"
        } else {
            "the sketch normal"
        }
        return VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Plane offset (\(document.unit.rawValue))") {
                HStack(spacing: 5) {
                    ModelDimensionField(label: "Plane offset", value: text, submit: applyPlaneOffset,
                                        cancel: resetPlaneOffsetDraft, scrub: canScrub ? scrub : nil,
                                        textColor: style.linear, focusRequest: planeOffsetFocus,
                                        restoredValueOnEscape: planeOffsetText)
                        .frame(height: 21)
                        .inputFeedback(issue, tint: style.invalid)
                    if let formula = session.planeOffset.formula, planeOffsetDraft == nil {
                        let value = Dimensions.format(session.planeOffset.value, unit: document.unit)
                        Label("\(value) \(document.unit.rawValue)", systemImage: "function")
                            .font(.caption.monospacedDigit()).foregroundStyle(style.linear)
                            .help(formula.localized())
                    } else if canScrub {
                        DimensionScrubber(label: "Plane offset", value: scrub.value, step: scrub.step,
                                          bounds: scrub.bounds, color: style.linear, change: scrub.change)
                    } else {
                        Button("Apply plane offset", systemImage: "checkmark.circle", action: applyPlaneOffset)
                            .labelStyle(.iconOnly)
                            .disabled(planeOffsetDraft == nil || document.isWorking)
                    }
                }
                .frame(maxWidth: 170)
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(style.invalid)
            } else {
                Text("Positive offset follows \(direction).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func readPlaneOffset() throws -> SketchDimensionInput? {
        guard let planeOffsetDraft, planeOffsetDraft != planeOffsetText else {
            _ = try session.frame.placed(atSketchOffset: session.planeOffset.value)
            return nil
        }
        let offset = try SketchDimensionInput(planeOffsetDraft, kind: .length, unit: document.unit,
                                              parameters: document.parameterValues)
        _ = try session.frame.placed(atSketchOffset: offset.value)
        return offset
    }

    private func applyPlaneOffset() {
        guard !document.isWorking else { return }
        do {
            if let offset = try readPlaneOffset() { document.setSketchPlaneOffset(offset) }
            resetPlaneOffsetDraft()
        } catch {
            planeOffsetIssue = error.localizedDescription
        }
    }

    private func resetPlaneOffsetDraft() {
        planeOffsetDraft = nil
        planeOffsetIssue = nil
    }

    private var precision: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Precision tools").font(.subheadline.weight(.semibold))
            dimensionedRectangleInputs.id(SketchTools.PrecisionInput.dimensionedRectangle)
            if tools.selection.filter({ session.draft.point($0) != nil }).count == 2
                || session.draft.dimensionedRectangleDiagonal != nil {
                HStack {
                    numericField("Diameter", value: $diameter, input: .centeredDiameter).accessibilityLabel("Centered circle diameter")
                    Button("Centered Circle") { centeredCircle() }
                }
                Text("Uses two selected points or the opposite corners of the first dimensioned rectangle.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Positioned Circle") {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow {
                        Text("Center X")
                        numericField("Center X", value: $circleX, input: .centerX).labelsHidden()
                    }
                    GridRow {
                        Text("Center Y")
                        numericField("Center Y", value: $circleY, input: .centerY).labelsHidden()
                    }
                    GridRow {
                        Text("Diameter")
                        numericField("Circle diameter", value: $positionedDiameter, input: .positionedDiameter).labelsHidden()
                    }
                }
                Button("Add Positioned Circle", action: positionedCircle)
            }
            DisclosureGroup("Dimensioned Slot") {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow {
                        Text("Direction")
                        Picker("Slot direction", selection: $slotAxis) {
                            ForEach(SketchDraft.SlotAxis.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    GridRow {
                        Text("First center X")
                        numericField("Slot first center X", value: $slotX, input: .slotX).labelsHidden()
                    }
                    GridRow {
                        Text("First center Y")
                        numericField("Slot first center Y", value: $slotY, input: .slotY).labelsHidden()
                    }
                    GridRow {
                        Text("Center distance")
                        numericField("Slot center distance", value: $slotDistance, input: .slotDistance).labelsHidden()
                    }
                    GridRow {
                        Text("Width")
                        numericField("Slot width", value: $slotWidth, input: .slotWidth).labelsHidden()
                    }
                }
                Button("Add Dimensioned Slot", action: positionedSlot)
            }
            DisclosureGroup("Regular Polygon", isExpanded: $polygonInputsExpanded) {
                regularPolygonInputs
            }
            .id(SketchTools.PrecisionInput.regularPolygon)
            DisclosureGroup("Rounded Rectangle", isExpanded: $roundedInputsExpanded) {
                roundedRectangleInputs
            }
            .id(SketchTools.PrecisionInput.roundedRectangle)
        }
    }

    private var dimensionedRectangleInputs: some View {
        VStack(alignment: .leading, spacing: 7) {
            rectangleAnchorPicker("Rectangle", selection: $rectanglePlacement)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                rectangleAnchorRows("Rectangle", placement: rectanglePlacement,
                                    x: $rectangleX, y: $rectangleY, xInput: .rectangleX, yInput: .rectangleY)
                GridRow {
                    Text("Width")
                    numericField("Rectangle width", value: $width, input: .width)
                }
                GridRow {
                    Text("Height")
                    numericField("Rectangle height", value: $height, input: .height)
                }
            }
            Button("Add Dimensioned Rectangle", action: positionedRectangle)
                .disabled(document.isSolvingSketchDraft)
        }
    }

    private var regularPolygonInputs: some View {
        let diameterLabel = polygonSize == .inscribed && polygonSides.isMultiple(of: 2) ? "Across flats" : "Diameter"
        return VStack(alignment: .leading, spacing: 7) {
            Picker("Sides", selection: $polygonSides) {
                ForEach(SketchDraft.polygonSideRange, id: \.self) { Text(String($0)).tag($0) }
            }
            Picker("Orientation", selection: $polygonOrientation) {
                ForEach(SketchDraft.PolygonOrientation.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Size by", selection: $polygonSize) {
                ForEach(PolygonSize.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Center X")
                    numericField("Polygon center X", value: $polygonX, input: .polygonX)
                }
                GridRow {
                    Text("Center Y")
                    numericField("Polygon center Y", value: $polygonY, input: .polygonY)
                }
                GridRow {
                    Text(diameterLabel)
                    numericField("Polygon \(diameterLabel.lowercased())", value: $polygonDiameter, input: .polygonDiameter)
                }
            }
            Button("Add Regular Polygon", action: positionedRegularPolygon)
        }
    }

    private var roundedRectangleInputs: some View {
        VStack(alignment: .leading, spacing: 7) {
            rectangleAnchorPicker("Rounded rectangle", selection: $roundedPlacement)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                rectangleAnchorRows("Rounded rectangle", placement: roundedPlacement,
                                    x: $roundedX, y: $roundedY, xInput: .roundedX, yInput: .roundedY)
                GridRow {
                    Text("Overall width")
                    numericField("Rounded rectangle width", value: $roundedWidth, input: .roundedWidth)
                }
                GridRow {
                    Text("Overall height")
                    numericField("Rounded rectangle height", value: $roundedHeight, input: .roundedHeight)
                }
                GridRow {
                    Text("Corner radius")
                    numericField("Rounded rectangle radius", value: $roundedRadius, input: .roundedRadius)
                }
            }
            Button("Add Rounded Rectangle", action: positionedRoundedRectangle)
                .disabled(document.isSolvingSketchDraft)
        }
    }

    private func rectangleAnchorPicker(_ name: String, selection: Binding<SketchDraft.RectanglePlacement>) -> some View {
        Picker("Anchor", selection: selection) {
            ForEach(SketchDraft.RectanglePlacement.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityLabel("\(name) anchor")
        .onChange(of: selection.wrappedValue) { _, _ in inputIssue = nil }
    }

    @ViewBuilder
    private func rectangleAnchorRows(_ name: String, placement: SketchDraft.RectanglePlacement,
                                     x: Binding<String>, y: Binding<String>, xInput: Input, yInput: Input) -> some View {
        let prefix = placement == .center ? "Center" : "Lower-left"
        GridRow {
            Text("\(prefix) X")
            numericField("\(name) \(prefix.lowercased()) X", value: x, input: xInput)
        }
        GridRow {
            Text("\(prefix) Y")
            numericField("\(name) \(prefix.lowercased()) Y", value: y, input: yInput)
        }
    }

    @ViewBuilder private var drivingDimensions: some View {
        let dimensions = session.visibleConstraints.filter { $0.kind.hasScalar || $0.kind == .fixPoint }
        if !dimensions.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text("Driving dimensions").font(.subheadline.weight(.semibold))
                ForEach(dimensions) { constraint in
                    constraintLine(constraint).id(constraint.id)
                }
                Divider()
            }
        }
    }

    @ViewBuilder private var projectedEdges: some View {
        if !session.projectedEdges.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Projected Edges").font(.subheadline.weight(.semibold))
                ForEach(session.projectedEdges.indices, id: \.self) { index in
                    if case .projectedEdge(let body, let key, let entity) = session.projectedEdges[index] {
                        HStack {
                            Button {
                                tools.select(SketchRef(entity, .entity), additive: false)
                            } label: {
                                Label(document.projectedEdgeLabel(body, key: key), systemImage: "link")
                                    .foregroundStyle(style.linear).lineLimit(1)
                            }.buttonStyle(.plain)
                            Spacer(minLength: 4)
                            Menu {
                                Button("Replace Edge…") { document.beginSketchProjection(replacing: entity) }
                                    .disabled(!document.canProjectSketchEdge)
                                Button("Make Independent") { document.makeSketchProjectionIndependent(entity) }
                                Button("Remove Projection", role: .destructive) {
                                    document.deleteSketchCurves([entity])
                                }
                                .disabled(!document.canDeleteSketchCurves)
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }.menuIndicator(.hidden).fixedSize().accessibilityLabel("Projected edge actions \(index + 1)")
                            .disabled(document.isWorking)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var outlineOffsets: some View {
        if !session.draft.outlineOffsets.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text("Outline Offsets").font(.subheadline.weight(.semibold))
                ForEach(Array(session.draft.outlineOffsets.enumerated()), id: \.element.id) { index, link in
                    let unit = document.unit
                    let length = "\(Dimensions.format(link.distance, unit: unit)) \(unit.rawValue)"
                    let direction = link.outward ? "Outward" : "Inward"
                    HStack {
                        Button { document.editSketchOutline(link.id) } label: {
                            Label("\(direction) · \(length)", systemImage: "link")
                                .foregroundStyle(style.linear)
                        }
                        .buttonStyle(.plain)
                        .help("Edit the linked offset’s distance or direction")
                        .accessibilityLabel("Edit offset \(index + 1), \(direction), \(length)")
                        .disabled(!document.canBeginSketchOutline)
                        Spacer(minLength: 4)
                        Menu {
                            Button("Make Independent") { document.makeSketchOutlineIndependent(link.id) }
                            Button("Remove Offset", role: .destructive) { document.removeSketchOutline(link.id) }
                                .disabled(!document.canDeleteSketchCurves)
                                .help("Remove this offset and any offsets based on it.")
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuIndicator(.hidden).fixedSize().accessibilityLabel("Outline offset actions \(index + 1)")
                        .disabled(document.isWorking || document.isSolvingSketchDraft)
                    }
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
                    let axis = session.draft.entities.firstIndex { $0.id == link.axisID }
                    let axisLabel = axis.map { "Line \($0 + 1)" } ?? "Unavailable axis"
                    let count = link.sourceIDs.count
                    let detail = count == 1 ? "1 curve" : "\(count) curves"
                    HStack {
                        Button { document.editSketchMirror(link.id) } label: {
                            Label("\(axisLabel) · \(detail)", systemImage: "arrow.left.and.right").foregroundStyle(style.linear)
                        }
                        .buttonStyle(.plain)
                        .help("Change the linked mirror axis")
                        .accessibilityLabel("Edit Linked Mirror \(index + 1), \(axisLabel), \(detail)")
                        .disabled(!document.canEditSketchMirror)
                        Spacer(minLength: 4)
                        Menu {
                            Button("Make Independent") { document.makeSketchMirrorIndependent(link.id) }
                                .disabled(!link.outputIDs.isSubset(of: active))
                            Button("Remove Mirror", role: .destructive) { document.removeSketchMirror(link.id) }
                                .help("Keep the source and remove its reflected copies.")
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuIndicator(.hidden).fixedSize().accessibilityLabel("Linked mirror actions \(index + 1)")
                        .disabled(!document.canEditSketchMirror)
                    }
                }
                Divider()
            }
        }
    }

    @ViewBuilder private var sketchPatterns: some View {
        let rectangular = session.draft.rectangularPatterns
        let circular = session.draft.circularPatterns
        if !rectangular.isEmpty || !circular.isEmpty {
            let active = Set(session.draft.entities.map(\.id))
            VStack(alignment: .leading, spacing: 7) {
                Text("Sketch Patterns").font(.subheadline.weight(.semibold))
                ForEach(Array(rectangular.enumerated()), id: \.element.id) { index, link in
                    patternRow(link.id, kind: .rectangular, title: "\(link.columns) × \(link.rows) Rectangular",
                               details: "\(link.columns) columns, \(link.rows) rows", number: index + 1,
                               canDetach: link.outputIDs.isSubset(of: active))
                }
                ForEach(Array(circular.enumerated()), id: \.element.id) { index, link in
                    let sweep = Dimensions.formatAngle(link.sweep)
                    patternRow(link.id, kind: .circular, title: "\(link.count) Circular · \(sweep)°",
                               details: "\(link.count) circular instances, \(sweep) degrees", number: rectangular.count + index + 1,
                               canDetach: link.outputIDs.isSubset(of: active))
                }
                Divider()
            }
        }
    }

    private func patternRow(_ id: CADID, kind: SketchPatternDraft.Kind, title: String, details: String, number: Int,
                            canDetach: Bool) -> some View {
        HStack {
            Button { document.editSketchPattern(id) } label: {
                Label(title, systemImage: kind.symbol).foregroundStyle(style.linear)
            }
            .buttonStyle(.plain)
            .help("Edit the sketch pattern")
            .accessibilityLabel("Edit Pattern \(number), \(details)")
            .disabled(!document.canEditSketchPattern)
            Spacer(minLength: 4)
            Menu {
                Button("Make Independent") { document.makeSketchPatternIndependent(id) }.disabled(!canDetach)
                Button("Remove Pattern", role: .destructive) { document.removeSketchPattern(id) }
                    .help("Keep the source and remove all of this pattern’s copies.")
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden).fixedSize().accessibilityLabel("Pattern actions \(number)")
            .disabled(!document.canEditSketchPattern)
        }
    }

    private var entities: some View {
        let projected = session.projectedEntities
        let linked = session.linkedEntities
        let linkedSources = Set(session.draft.outlineOffsets.flatMap(\.sourceIDs) + session.draft.rectangularPatterns.flatMap(\.sourceIDs)
                                + session.draft.circularPatterns.flatMap(\.sourceIDs)
                                + session.draft.mirrorLinks.flatMap { $0.sourceIDs + [$0.axisID] })
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                referenceSelection("Origin", reference: .origin, highlighted: tools.selection.contains(.origin))
            }
            .onHover { highlight(.origin, hovering: $0) }
            ForEach(Array(session.draft.entities.enumerated()), id: \.element.id) { index, entity in
                let title = "\(entity.curve.kind.rawValue.capitalized) \(index + 1)"
                let reference = SketchRef(entity.id, .entity)
                let expanded = Binding(get: { expandedPoints.contains(entity.id) }, set: { showing in
                    if showing { expandedPoints.insert(entity.id) }
                    else { expandedPoints.remove(entity.id) }
                })
                DisclosureGroup(isExpanded: expanded) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(entity.pointHandles, id: \.reference) { handle in
                            let role = handle.reference.role.pointLabel
                            HStack(spacing: 6) {
                                referenceSelection(role, reference: handle.reference,
                                                   highlighted: tools.selection.contains(handle.reference),
                                                   name: "\(title) \(role)", detail: coordinates(handle.position))
                            }
                            .onHover { highlight(handle.reference, hovering: $0) }
                        }
                    }
                    .padding(.leading, 8)
                } label: {
                    HStack {
                        referenceSelection(title, reference: reference,
                                           highlighted: tools.selection.contains { $0.entityId == entity.id })
                        if projected.contains(entity.id) || linked.contains(entity.id) {
                            Image(systemName: "link").foregroundStyle(style.linear)
                                .help(linked.contains(entity.id) ? "Edit the linked operation to change this copy."
                                      : entity.construction ? "Linked construction geometry" : "Linked profile geometry")
                        }
                        if !linked.contains(entity.id) {
                            Button {
                                document.editSketch { draft in
                                    if let match = draft.entities.firstIndex(where: { $0.id == entity.id }) {
                                        draft.entities[match].construction.toggle()
                                    }
                                }
                            } label: { Image(systemName: entity.construction ? "line.diagonal" : "pencil.line") }
                            .help("Toggle construction geometry").accessibilityLabel("Construction for \(entity.curve.kind.rawValue) \(index + 1)")
                            Button(role: .destructive) {
                                document.deleteSketchCurves([entity.id])
                            } label: { Image(systemName: "trash") }
                            .disabled(!document.canDeleteSketchCurves)
                            .help(linkedSources.contains(entity.id) ? "Delete this curve and the linked copies that depend on it."
                                  : "Delete this curve and any attached constraints.")
                            .accessibilityLabel("Delete \(entity.curve.kind.rawValue) \(index + 1)")
                        }
                    }
                    .onHover { highlight(reference, hovering: $0) }
                }
            }
        }
        .onChange(of: tools.selection, initial: true) { _, selection in
            expandedPoints.formUnion(selection.filter { $0.role != .entity }.compactMap(\.entityId))
        }
    }

    private func coordinates(_ point: Point2) -> String {
        let unit = document.unit
        return "X \(Dimensions.format(point.x, unit: unit)) · Y \(Dimensions.format(point.y, unit: unit)) \(unit.rawValue)"
    }

    private func highlight(_ reference: SketchRef, hovering: Bool) {
        if hovering { tools.highlightedReference = reference }
        else if tools.highlightedReference == reference { tools.highlightedReference = nil }
    }

    @ViewBuilder private func referenceSelection(_ title: String, reference: SketchRef, highlighted: Bool,
                                                  name: String? = nil, detail: String? = nil) -> some View {
        let selected = tools.selection.contains(reference)
        let name = name ?? title
        Button(title) {
            tools.select(reference, additive: NSEvent.modifierFlags.contains(.shift))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(highlighted ? Color.accentColor : Color.primary)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        Spacer()
        if let detail {
            Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        Button {
            tools.select(reference, additive: true)
        } label: {
            Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle")
        }
        .buttonStyle(.borderless)
        .help(selected ? "Remove \(name) from selection" : "Add \(name) to selection")
        .accessibilityLabel(selected ? "Deselect \(name)" : "Add \(name) to selection")
    }

    private var constraints: some View {
        VStack(alignment: .leading, spacing: 7) {
            SketchConstraintMenu(document: document, tools: tools, session: session)
            ForEach(session.visibleConstraints.filter { !$0.kind.hasScalar && $0.kind != .fixPoint }) { constraint in
                constraintLine(constraint).id(constraint.id)
            }
        }
    }

    private func constraintLine(_ constraint: SketchConstraint) -> some View {
        let id = constraint.id
        let draft = Binding(get: { dimensionDrafts[id] ?? SketchDimensionDraft() }, set: { update in
            if let failure = dimensionFailure, failure.constraint == id,
               dimensionDrafts[id]?[failure.field] != update[failure.field] {
                dimensionFailure = nil
            }
            dimensionDrafts[id] = update.isEmpty ? nil : update
        })
        return ConstraintLine(constraint: constraint, label: label(constraint), unit: document.unit,
                              draft: draft, failure: dimensionFailure?.constraint == id ? dimensionFailure : nil,
                              formulas: session.dimensionFormulas,
                              coordinateLimit: session.draft.coordinateSpace.coordinateLimit,
                              color: constraint.kind == .angle ? style.count : style.linear,
                              invalidColor: style.invalid,
                              rejection: { field in
            if case .point = constraint.value {
                return document.sketchEditFeedback.message(for: .coordinate(id, field == .first ? 0 : 1))
            }
            return field == .first ? document.sketchEditFeedback.message(for: .scalar(id)) : nil
        },
                              focused: tools.focusedConstraint == constraint.id,
                              highlighted: tools.highlightedConstraint == constraint.id,
                              focusRequest: tools.focusRequest,
                              select: { tools.focus(constraint.id) },
                              cancel: document.cancelCommand,
                              commit: { commitDimension(constraint, submittedField: $0) },
                              scrubCoordinate: { axis, value, gesture in
            inputIssue = nil
            draft.wrappedValue[axis == 0 ? .first : .second] = nil
            document.scrubSketchCoordinate(constraint.id, axis: axis, to: value, gesture: gesture)
        }) { replacement, scrubbing, gesture in
            inputIssue = nil
            draft.wrappedValue = .init()
            document.replaceSketchConstraint(constraint.id, with: replacement, scrubbing: scrubbing, gesture: gesture)
        }
        .onHover { hovering in
            if hovering { tools.highlightedConstraint = constraint.id }
            else if tools.highlightedConstraint == constraint.id { tools.highlightedConstraint = nil }
        }
    }

    private func commitDimension(_ constraint: SketchConstraint, submittedField: SketchDimensionDraft.Field?) {
        inputIssue = nil
        if dimensionFailure?.constraint == constraint.id { dimensionFailure = nil }
        do {
            guard let draft = dimensionDrafts[constraint.id],
                  let edit = try dimensionEdit(draft, for: constraint) else {
                dimensionDrafts[constraint.id] = nil
                let field = submittedField.map { field in
                    if case .point = constraint.value {
                        return SketchDimensionField.coordinate(constraint.id, field == .first ? 0 : 1)
                    }
                    return .scalar(constraint.id)
                }
                document.clearRejectedSketchEdit(for: constraint.id, field: field)
                return
            }
            document.applySketchDimension(constraint.id, edit: edit)
        } catch let failure as SketchDimensionDraft.Failure {
            dimensionFailure = failure
        } catch { document.report(error) }
    }

    private func label(_ constraint: SketchConstraint) -> String {
        if constraint.kind == .length,
           let id = constraint.refs.first?.entityId,
           let entity = session.draft.entities.first(where: { $0.id == id }),
           case .line(let a, let b) = entity.curve {
            if entity.construction { return "Construction length" }
            if abs(a.y - b.y) < 1e-6 { return "Width" }
            if abs(a.x - b.x) < 1e-6 { return "Height" }
        }
        if let ref = constraint.refs.first, let id = ref.entityId,
           let index = session.draft.entities.firstIndex(where: { $0.id == id }) {
            switch session.draft.entities[index].curve.kind {
            case .line where constraint.kind == .fixPoint && ref.role == .entity:
                return "Midpoint"
            case .circle:
                if constraint.kind == .fixPoint { return "Circle \(index + 1) center" }
                if constraint.kind == .radius { return "Circle \(index + 1) radius" }
            case .spline where constraint.kind == .fixPoint:
                return "Spline \(index + 1) · \(ref.role.pointLabel)"
            default: break
            }
        }
        if constraint.kind == .fixPoint { return "Anchor" }
        return constraint.kind.title
    }

    private func positionedCircle() {
        attempt {
            let space = session.draft.coordinateSpace
            let limit = space.coordinateLimit
            let x = try length(circleX, field: .centerX, label: "center X", range: -limit...limit)
            let y = try length(circleY, field: .centerY, label: "center Y", range: -limit...limit)
            let radius = try length(positionedDiameter, field: .positionedDiameter, label: "diameter", range: 0.002...200_000).asRadius()
            var circle = SketchDraft(coordinateSpace: space)
            let id = try circle.positionedCircle(center: Point2(x.value, y.value), radius: radius.value)
            let addition = circle
            document.editSketchWithFormulas { draft, formulas in
                draft.entities.append(contentsOf: addition.entities)
                draft.constraints.append(contentsOf: addition.constraints)
                for constraint in addition.constraints {
                    if constraint.kind == .fixPoint {
                        formulas[.coordinate(constraint.id, 0)] = x.formula
                        formulas[.coordinate(constraint.id, 1)] = y.formula
                    }
                    if constraint.kind == .radius { formulas[.scalar(constraint.id)] = radius.formula }
                }
            }
            tools.select(SketchRef(id, .entity), additive: false)
        }
    }

    private func centeredCircle() {
        attempt {
            let radius = try length(diameter, field: .centeredDiameter, label: "diameter", range: 0.002...200_000).asRadius()
            let points = tools.selection.filter { session.draft.point($0) != nil }
            document.editSketchWithFormulas { draft, formulas in
                let start = draft.constraints.count
                if points.count == 2 {
                    try draft.centeredCircle(between: points[0], and: points[1], radius: radius.value)
                } else {
                    guard let (first, opposite) = draft.dimensionedRectangleDiagonal else {
                        throw SketchError.invalid("Select two opposite sketch points.")
                    }
                    try draft.centeredCircle(between: first, and: opposite, radius: radius.value)
                }
                if let linked = draft.constraints[start...].first(where: { $0.kind == .radius }) {
                    formulas[.scalar(linked.id)] = radius.formula
                }
            }
        }
    }

    private func positionedSlot() {
        attempt {
            let space = session.draft.coordinateSpace
            let limit = space.coordinateLimit
            let x = try length(slotX, field: .slotX, label: "first center X", range: -limit...limit)
            let y = try length(slotY, field: .slotY, label: "first center Y", range: -limit...limit)
            let distance = try length(slotDistance, field: .slotDistance, label: "center distance",
                                      range: SketchConstraint.linearDimensionRange)
            let radiusRange = Curve.supportedRadiusRange
            let widthRange = (2 * radiusRange.lowerBound)...(2 * radiusRange.upperBound)
            let radius = try length(slotWidth, field: .slotWidth, label: "slot width", range: widthRange).asRadius()
            var slot = SketchDraft(coordinateSpace: space)
            let dimensions = try slot.positionedSlot(firstCenter: Point2(x.value, y.value), centerDistance: distance.value,
                                                    radius: radius.value, axis: slotAxis)
            let addition = slot
            document.editSketchWithFormulas { draft, formulas in
                draft.entities.append(contentsOf: addition.entities)
                draft.constraints.append(contentsOf: addition.constraints)
                formulas[.coordinate(dimensions.anchor, 0)] = x.formula
                formulas[.coordinate(dimensions.anchor, 1)] = y.formula
                formulas[.scalar(dimensions.centerDistance)] = distance.formula
                formulas[.scalar(dimensions.radius)] = radius.formula
            }
        }
    }

    private func positionedRegularPolygon() {
        attempt {
            let space = session.draft.coordinateSpace
            let limit = space.coordinateLimit
            let x = try length(polygonX, field: .polygonX, label: "center X", range: -limit...limit)
            let y = try length(polygonY, field: .polygonY, label: "center Y", range: -limit...limit)
            let divisor = polygonSize.diameterFactor(sides: polygonSides)
            let validRadii = Curve.supportedRadiusRange
            let range = (divisor * validRadii.lowerBound)...(divisor * validRadii.upperBound)
            let diameter = try length(polygonDiameter, field: .polygonDiameter, label: "polygon diameter", range: range)
            let radius = try diameter.divided(by: divisor)
            var polygon = SketchDraft(coordinateSpace: space)
            let dimensions = try polygon.positionedRegularPolygon(center: Point2(x.value, y.value), radius: radius.value,
                                                                   sides: polygonSides, orientation: polygonOrientation)
            let addition = polygon
            document.editSketchWithFormulas { draft, formulas in
                draft.entities.append(contentsOf: addition.entities)
                draft.constraints.append(contentsOf: addition.constraints)
                formulas[.coordinate(dimensions.anchor, 0)] = x.formula
                formulas[.coordinate(dimensions.anchor, 1)] = y.formula
                formulas[.scalar(dimensions.radius)] = radius.formula
            }
            tools.replaceSelection(dimensions.edgeIDs.map { SketchRef($0, .entity) })
        }
    }

    private func positionedRectangle() {
        attempt {
            let placement = rectanglePlacement
            let label = placement == .center ? "center" : "lower-left"
            let limit = session.draft.coordinateSpace.coordinateLimit
            let x = try length(rectangleX, field: .rectangleX, label: "\(label) X", range: -limit...limit)
            let y = try length(rectangleY, field: .rectangleY, label: "\(label) Y", range: -limit...limit)
            let w = try length(width, field: .width, label: "width", range: SketchConstraint.linearDimensionRange)
            let h = try length(height, field: .height, label: "height", range: SketchConstraint.linearDimensionRange)
            document.editSketchWithFormulas { draft, formulas in
                let dimensions = try draft.positionedRectangle(anchor: Point2(x.value, y.value), placement: placement,
                                                               width: w.value, height: h.value)
                formulas[.coordinate(dimensions.anchor, 0)] = x.formula
                formulas[.coordinate(dimensions.anchor, 1)] = y.formula
                formulas[.scalar(dimensions.width)] = w.formula
                formulas[.scalar(dimensions.height)] = h.formula
            }
        }
    }

    private func positionedRoundedRectangle() {
        attempt {
            let placement = roundedPlacement
            let label = placement == .center ? "center" : "lower-left"
            let limit = session.draft.coordinateSpace.coordinateLimit
            let x = try length(roundedX, field: .roundedX, label: "\(label) X", range: -limit...limit)
            let y = try length(roundedY, field: .roundedY, label: "\(label) Y", range: -limit...limit)
            let width = try length(roundedWidth, field: .roundedWidth, label: "width",
                                   range: SketchConstraint.linearDimensionRange)
            let height = try length(roundedHeight, field: .roundedHeight, label: "height",
                                    range: SketchConstraint.linearDimensionRange)
            let radius = try length(roundedRadius, field: .roundedRadius, label: "corner radius", range: Curve.supportedRadiusRange)
            guard 2 * radius.value < min(width.value, height.value) else {
                throw InputIssue(field: .roundedRadius, message: "Use a radius smaller than half the shorter side.")
            }
            document.editSketchWithFormulas(selectAddedProfile: true) { draft, formulas in
                let dimensions = try draft.positionedRoundedRectangle(anchor: Point2(x.value, y.value), placement: placement,
                    width: width.value, height: height.value, radius: radius.value)
                formulas[.coordinate(dimensions.anchor, 0)] = x.formula
                formulas[.coordinate(dimensions.anchor, 1)] = y.formula
                formulas[.scalar(dimensions.width)] = width.formula
                formulas[.scalar(dimensions.height)] = height.formula
                formulas[.scalar(dimensions.radius)] = radius.formula
            }
        }
    }

    private func attempt(_ action: () throws -> Void) {
        inputIssue = nil
        do { try action() }
        catch let issue as InputIssue { inputIssue = issue }
        catch { document.report(error) }
    }

    private func numericField(_ title: String, value: Binding<String>, input: Input) -> some View {
        TextField(title, text: value)
            .inputFeedback(inputIssue?.field == input ? inputIssue?.message : nil, tint: style.invalid)
            .onChange(of: value.wrappedValue) { _, _ in
                if inputIssue?.field == input { inputIssue = nil }
            }
    }

    private func read<T>(_ field: Input, _ parse: () throws -> T) throws -> T {
        do { return try parse() }
        catch { throw InputIssue(field: field, message: error.localizedDescription) }
    }

    private func length(_ text: String, field: Input, label: String, range: ClosedRange<Double>) throws -> SketchDimensionInput {
        let input = try read(field) {
            try SketchDimensionInput(text, kind: .length, unit: document.unit, parameters: document.parameterValues)
        }
        guard range.contains(input.value) else {
            let lower = Dimensions.format(range.lowerBound, unit: .mm)
            let upper = Dimensions.format(range.upperBound, unit: .mm)
            throw InputIssue(field: field, message: "Enter a \(label) from \(lower) to \(upper) mm.")
        }
        return input
    }
}

extension SketchConstraint.Kind {
    var scrubBounds: ClosedRange<Double>? {
        switch self {
        case .length, .distance: SketchConstraint.linearDimensionRange
        case .radius: Curve.supportedRadiusRange
        case .angle: 1e-6...(2 * .pi - 1e-6)
        default: nil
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
        let constraint: CADID
        let field: Field
        let message: String
        var errorDescription: String? { message }
    }

    private var inputs: [Field: String] = [:]
    var isEmpty: Bool { inputs.isEmpty }

    subscript(_ field: Field) -> String? {
        get { inputs[field] }
        set { inputs[field] = newValue }
    }

    static func text(_ value: Double, kind: SketchConstraint.Kind, unit: LengthUnit) -> String {
        kind == .angle ? ModelCommand.angleText(value) : Dimensions.format(value, unit: unit)
    }

    func edit(for constraint: SketchConstraint, unit: LengthUnit, formulas: [SketchDimensionField: ParameterFormula],
              parameters: [String: ParameterValue]) throws -> SketchDimensionEdit? {
        func read(_ field: Field, _ old: Double) throws -> SketchDimensionInput? {
            let committed = formulas[field.address(in: constraint)]?.localized()
                ?? Self.text(old, kind: constraint.kind, unit: unit)
            guard let input = inputs[field], input != committed else { return nil }
            do {
                return try SketchDimensionInput(input, kind: constraint.kind == .angle ? .angle : .length,
                                               unit: unit, parameters: parameters)
            }
            catch { throw Failure(constraint: constraint.id, field: field, message: error.localizedDescription) }
        }

        switch constraint.value {
        case .scalar(let amount): return try read(.first, amount).map { .scalar($0.value, formula: $0.formula) }
        case .point(let point):
            let x = try read(.first, point.x)
            let y = try read(.second, point.y)
            return x == nil && y == nil ? nil : .point(x: x?.value, y: y?.value, xFormula: x?.formula, yFormula: y?.formula)
        case nil: return nil
        }
    }
}

private struct ConstraintLine: View {
    let constraint: SketchConstraint
    let label: String
    let unit: LengthUnit
    @Binding var draft: SketchDimensionDraft
    let failure: SketchDimensionDraft.Failure?
    let formulas: [SketchDimensionField: ParameterFormula]
    let coordinateLimit: Double
    let color: Color
    let invalidColor: Color
    let rejection: (SketchDimensionDraft.Field) -> String?
    let focused: Bool
    let highlighted: Bool
    let focusRequest: UUID
    let select: () -> Void
    let cancel: () -> Void
    let commit: (SketchDimensionDraft.Field?) -> Void
    let scrubCoordinate: (Int, Double, UUID?) -> Void
    let apply: (SketchConstraint?, Bool, UUID?) -> Void

    private var isRejected: Bool { rejection(.first) != nil || rejection(.second) != nil }
    private var isLinked: Bool { SketchDimensionField.fields(of: constraint).contains { formulas[$0] != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            row
            if let failure {
                Label(failure.message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(invalidColor).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
    }

    @ViewBuilder private var row: some View {
        if isLinked {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    title
                    Spacer()
                    actions
                }
                HStack { editors }
            }
        } else {
            HStack {
                title
                Spacer()
                editors
                actions
            }
        }
    }

    private var title: some View {
        Button(label, action: select)
            .buttonStyle(.plain).lineLimit(1)
            .foregroundStyle(isRejected ? invalidColor : focused || highlighted ? color : Color.primary)
    }

    @ViewBuilder private var actions: some View {
        if constraint.value != nil {
            let action = isRejected && draft.isEmpty ? "Keep current \(label.lowercased())" : "Apply \(label.lowercased())"
            Button { commit(nil) } label: { Image(systemName: "checkmark.circle") }
                .help(action).accessibilityLabel(action)
        }
        Button { apply(nil, false, nil) } label: { Image(systemName: "xmark.circle") }
            .help("Remove constraint").accessibilityLabel("Remove \(label.lowercased()) constraint")
    }

    @ViewBuilder private var editors: some View {
        if case .scalar(let value) = constraint.value, let bounds = constraint.kind.scrubBounds {
            let formula = formulas[.scalar(constraint.id)]
            let step = constraint.kind == .angle ? Double.pi / 180 : 1
            let scrub = ModelDimensionField.Scrub(value: value, step: step, bounds: bounds) { amount, gesture in
                var proposed = constraint
                proposed.value = .scalar(amount)
                apply(proposed, true, gesture)
            }
            ModelDimensionField(label: label, value: text(.first, amount: value), submit: { commit(.first) }, cancel: cancel,
                scrub: formula == nil ? scrub : nil, textColor: color, focusRequest: focused ? focusRequest : nil,
                restoredValueOnEscape: fieldText(.first, value))
                .accessibilityIdentifier("dimension-\(label.lowercased())")
                .frame(width: isLinked ? nil : 68, height: 21)
                .frame(maxWidth: isLinked ? .infinity : nil)
                .inputFeedback(failure?.message ?? rejection(.first), tint: invalidColor)
            if let formula { formulaIndicator(formula, value: value) }
            else {
                DimensionScrubber(label: label, value: scrub.value, step: scrub.step, bounds: scrub.bounds,
                                  color: color, change: scrub.change)
            }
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
               scrub: formula == nil ? scrub : nil, textColor: color, focusRequest: focused && field == focusedField ? focusRequest : nil,
               restoredValueOnEscape: fieldText(field, amount))
                .frame(width: isLinked ? nil : 62, height: 21)
                .frame(maxWidth: isLinked ? .infinity : nil)
                .inputFeedback((failure?.field == field ? failure?.message : nil) ?? rejection(field), tint: invalidColor)
        }
    }

    private func text(_ field: SketchDimensionDraft.Field, amount: Double) -> Binding<String> {
        let committed = fieldText(field, amount)
        return Binding(get: { draft[field] ?? committed }, set: { draft[field] = $0 == committed ? nil : $0 })
    }

    private func fieldText(_ field: SketchDimensionDraft.Field, _ amount: Double) -> String {
        formulas[field.address(in: constraint)]?.localized() ?? SketchDimensionDraft.text(amount, kind: constraint.kind, unit: unit)
    }

    private func formulaIndicator(_ formula: ParameterFormula, value: Double) -> some View {
        let amount = SketchDimensionDraft.text(value, kind: constraint.kind, unit: unit)
        let suffix = constraint.kind == .angle ? "°" : " " + unit.rawValue
        return Label(amount + suffix, systemImage: "function")
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(color)
            .help("\(formula.localized()) = \(amount)\(suffix)")
            .accessibilityLabel("Linked value \(amount)\(suffix)")
    }
}
