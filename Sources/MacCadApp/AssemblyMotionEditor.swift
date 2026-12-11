import MacCadCore
import MacCadSketch
import SwiftUI

struct AssemblyMotionEditor: View {
    private enum Side: String {
        case parent = "Fixed", child = "Moving"

        var bodyTitle: String { rawValue + " Body" }
        var faceTitle: String { rawValue + " Face" }
        var viewportRole: SceneDocument.AssemblyMotionFaceRole { self == .parent ? .parent : .child }
    }

    private enum TextInput: Hashable { case name, minimum, maximum, position }

    private struct AnchorDraft: Equatable {
        var bodyID: CADID?
        var faceKey: String?
        var original: AssemblyJoint.Anchor?

        init(_ anchor: AssemblyJoint.Anchor? = nil, body: CADID? = nil) {
            bodyID = anchor?.bodyID ?? body
            faceKey = anchor?.faceKey
            original = anchor
        }

        func anchor(for side: Side) throws -> AssemblyJoint.Anchor {
            guard let bodyID, let faceKey else {
                throw SketchError.invalid("Choose a planar face on the \(side.rawValue.lowercased()) body.")
            }
            if let original, original.bodyID == bodyID, original.faceKey == faceKey { return original }
            return try AssemblyJoint.Anchor(bodyID: bodyID, faceKey: faceKey)
        }

        var isComplete: Bool { bodyID != nil && faceKey != nil }
    }

    private struct NumberDraft: Equatable {
        var text: String
        private let initialText: String
        private let initialValue: Double

        init(_ value: Double, kind: AssemblyJoint.Kind, unit: LengthUnit) {
            let formatted = kind == .hinge ? Dimensions.formatAngle(value) : Dimensions.format(value, unit: unit)
            text = formatted
            initialText = formatted
            initialValue = value
        }

        func value(kind: AssemblyJoint.Kind, unit: LengthUnit) throws -> Double {
            if text == initialText { return initialValue }
            if kind == .hinge { return try Dimensions.angle(text) }
            return try Dimensions.length(text, unit: unit)
        }
    }

    private struct JointDraft: Identifiable, Equatable {
        let id: CADID
        var name: String
        var kind: AssemblyJoint.Kind
        var parent: AnchorDraft
        var child: AnchorDraft
        var position: NumberDraft
        var minimum: NumberDraft
        var maximum: NumberDraft

        init(_ joint: AssemblyJoint, unit: LengthUnit) {
            id = joint.id
            name = joint.name
            kind = joint.kind
            parent = AnchorDraft(joint.parent)
            child = AnchorDraft(joint.child)
            position = NumberDraft(joint.position, kind: kind, unit: unit)
            minimum = NumberDraft(joint.minimum, kind: kind, unit: unit)
            maximum = NumberDraft(joint.maximum, kind: kind, unit: unit)
        }

        init(name: String, kind: AssemblyJoint.Kind, fixed: CADID?, moving: CADID?, unit: LengthUnit) {
            id = CADID()
            self.name = name
            self.kind = kind
            parent = AnchorDraft(body: fixed)
            child = AnchorDraft(body: moving)
            let range = Self.defaultRange(kind)
            position = NumberDraft(0, kind: kind, unit: unit)
            minimum = NumberDraft(range.lowerBound, kind: kind, unit: unit)
            maximum = NumberDraft(range.upperBound, kind: kind, unit: unit)
        }

        private static func defaultRange(_ kind: AssemblyJoint.Kind) -> ClosedRange<Double> {
            switch kind {
            case .fixed: 0...0
            case .hinge: -.pi ... .pi
            case .slider: -10...10
            }
        }

        mutating func setKind(_ kind: AssemblyJoint.Kind, unit: LengthUnit) {
            guard self.kind != kind else { return }
            self.kind = kind
            let range = Self.defaultRange(kind)
            position = NumberDraft(0, kind: kind, unit: unit)
            minimum = NumberDraft(range.lowerBound, kind: kind, unit: unit)
            maximum = NumberDraft(range.upperBound, kind: kind, unit: unit)
        }

        func anchor(for side: Side) -> AnchorDraft { side == .parent ? parent : child }
        mutating func setAnchor(_ anchor: AnchorDraft, for side: Side) {
            if side == .parent { parent = anchor } else { child = anchor }
        }

        func joint(unit: LengthUnit) throws -> AssemblyJoint {
            let parent = try self.parent.anchor(for: .parent)
            let child = try self.child.anchor(for: .child)
            return try AssemblyJoint(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind,
                                     parent: parent, child: child, position: position.value(kind: kind, unit: unit),
                                     minimum: minimum.value(kind: kind, unit: unit), maximum: maximum.value(kind: kind, unit: unit))
        }

        func sliderRange(unit: LengthUnit) -> ClosedRange<Double>? {
            guard kind != .fixed, let lower = try? minimum.value(kind: kind, unit: unit),
                  let upper = try? maximum.value(kind: kind, unit: unit), lower < upper,
                  kind.positionRange.contains(lower), kind.positionRange.contains(upper) else { return nil }
            return lower...upper
        }
    }

    private struct FaceChoice: Identifiable {
        let ordinal: UInt32
        let key: String
        var id: String { key }
    }

    private struct TravelRequest: Equatable {
        let joint: CADID
        let layout: [AssemblyJoint]
    }

    @ObservedObject var document: SceneDocument
    @State private var drafts: [JointDraft]
    @State private var selectedID: CADID?
    @State private var travelRequest: TravelRequest?
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var editingText: TextInput?

    init(document: SceneDocument) {
        self.document = document
        _drafts = State(initialValue: document.assemblyMotionJoints.map { JointDraft($0, unit: document.unit) })
        _selectedID = State(initialValue: document.assemblyMotionJoints.first?.id)
    }

    private var style: WorkspaceStyle { WorkspaceStyle(light: colorScheme == .light) }
    private var unit: LengthUnit { document.unit }
    private var selectedDraft: JointDraft? { drafts.first { $0.id == selectedID } }
    private var bodyNames: BodyDisplayNames { document.bodyDisplayNames }
    private var eligibleBodies: [EvaluatedBody] { document.part.bodies.filter { !faceChoices(on: $0.id).isEmpty } }
    private var isPickingFace: Bool { document.assemblyMotionFaceRole != nil }

    var body: some View {
        let validation = Result { try drafts.map { try $0.joint(unit: unit) } }
        let layout = try? validation.get()
        let hasChanges = layout != document.assemblyMotionJoints
        let canApply = layout.map { hasChanges && document.canApplyAssemblyMotion($0) } ?? false
        return VStack(alignment: .leading, spacing: 10) {
            Text("Assembly Motion").font(.headline).accessibilityAddTraits(.isHeader)
            jointPicker
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let draft = selectedDraft {
                        jointFields(draft)
                        jointActions(draft, layout: layout, hasChanges: hasChanges)
                        if let travelRequest, travelRequest.joint == draft.id, travelRequest.layout == layout {
                            travelResults(kind: draft.kind)
                        }
                    } else if eligibleBodies.count < 2 {
                        Text("Add two bodies with planar faces to create a joint.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Add a Fixed, Hinge, or Slider joint to connect two bodies.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if let report = document.assemblyMotionInterference { overlapSummary(report) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            }
            if let error = document.error {
                ErrorBanner(message: error).font(.caption)
            } else if case .failure(let error) = validation {
                let missingFaces = drafts.first { !$0.parent.isComplete || !$0.child.isComplete }
                if let missingFaces {
                    Text("Choose the fixed and moving faces for \(jointTitle(missingFaces)).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    ErrorBanner(message: error.localizedDescription).font(.caption)
                }
            }
            HStack(spacing: 8) {
                Button("Cancel", action: document.cancelAssemblyMotion)
                    .keyboardShortcut(isPickingFace ? nil : .cancelAction)
                Spacer(minLength: 4)
                if document.isWorking {
                    ProgressView().controlSize(.small).accessibilityLabel("Evaluating assembly motion")
                }
                Button("Preview") {
                    if let layout {
                        travelRequest = nil
                        document.previewAssemblyMotion(layout)
                    }
                }
                .disabled(layout == nil || document.isWorking || isPickingFace)
                Button("Apply", action: document.applyAssemblyMotion)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(editingText == nil ? .defaultAction : nil)
                    .disabled(!canApply || document.isWorking || isPickingFace)
            }
            .controlSize(.small)
        }
        .padding(14)
        .onChange(of: document.assemblyMotionJoints) { _, joints in
            drafts = joints.map { JointDraft($0, unit: unit) }
            if !drafts.contains(where: { $0.id == selectedID }) { selectedID = drafts.first?.id }
            travelRequest = nil
        }
        .onChange(of: document.assemblyMotionFaceSelection) { _, selection in
            guard let selection else { return }
            let side: Side = selection.role == .parent ? .parent : .child
            adoptPickedFace(selection.faceKey, body: selection.bodyID, side: side, joint: selection.jointID)
        }
    }

    private var jointPicker: some View {
        HStack(spacing: 8) {
            Picker("Joint", selection: $selectedID) {
                if drafts.isEmpty { Text("No joints").tag(nil as CADID?) }
                ForEach(drafts) { draft in
                    let title = jointTitle(draft)
                    Text(document.assemblyMotionDiagnostics[draft.id] == nil ? title : "Unavailable · " + title)
                        .tag(Optional(draft.id))
                }
            }
            Menu {
                ForEach(AssemblyJoint.Kind.allCases, id: \.self) { kind in
                    Button(kindTitle(kind)) { addJoint(kind) }
                }
            } label: {
                Label("Add Joint", systemImage: "plus")
            }
            .fixedSize()
            .disabled(eligibleBodies.count < 2 || drafts.count >= AssemblyJoint.maximumCount)
        }
        .disabled(isPickingFace)
    }

    private func jointFields(_ draft: JointDraft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Name") {
                TextField("Joint name", text: draftBinding(draft, \.name))
                    .labelsHidden().accessibilityLabel("Joint name").focused($editingText, equals: .name)
                    .frame(maxWidth: 180)
            }
            Picker("Type", selection: Binding(get: { draft.kind }, set: { kind in update(draft.id) { $0.setKind(kind, unit: unit) } })) {
                ForEach(AssemblyJoint.Kind.allCases, id: \.self) { kind in Text(kindTitle(kind)).tag(kind) }
            }
            anchorFields(draft, side: .parent)
            anchorFields(draft, side: .child)
            if draft.kind == .fixed {
                Text("The joint aligns the face centers with opposing normals.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                motionFields(draft).disabled(isPickingFace)
            }
            if let message = document.assemblyMotionDiagnostics[draft.id] {
                Label(message, systemImage: "exclamationmark.link")
                    .font(.caption).foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func anchorFields(_ draft: JointDraft, side: Side) -> some View {
        let anchor = draft.anchor(for: side)
        let other = draft.anchor(for: side == .parent ? .child : .parent).bodyID
        let bodies = eligibleBodies.filter { $0.id != other }
        let choices = anchor.bodyID.map(faceChoices(on:)) ?? []
        let active = document.assemblyMotionFaceRole == side.viewportRole
        let visible = Set(document.part.visibleBodies.map(\.id))
        let faceKey = anchor.faceKey.map { key in
            anchor.bodyID.flatMap { document.part.active[$0] }.flatMap { document.part.versions[$0] }?
                .scene.mesh.preferredFaceReference(key) ?? key
        }
        return VStack(alignment: .leading, spacing: 6) {
            Picker(side.bodyTitle, selection: Binding(get: { anchor.bodyID }, set: { bodyID in
                guard anchor.bodyID != bodyID else { return }
                update(draft.id) { $0.setAnchor(AnchorDraft(body: bodyID), for: side) }
            })) {
                Text("Choose a body").tag(nil as CADID?)
                if let bodyID = anchor.bodyID, !bodies.contains(where: { $0.id == bodyID }) {
                    Text("Unavailable · " + bodyNames.label(for: bodyID)).tag(Optional(bodyID)).disabled(true)
                }
                ForEach(bodies) { body in
                    Text(bodyNames.label(for: body.id, includingVisibility: true)).tag(Optional(body.id))
                }
            }
            .disabled(isPickingFace)
            HStack(spacing: 6) {
                Picker(side.faceTitle, selection: Binding(get: { faceKey }, set: { key in
                    guard faceKey != key else { return }
                    var next = anchor
                    next.faceKey = key
                    next.original = nil
                    update(draft.id) { $0.setAnchor(next, for: side) }
                })) {
                    Text("Choose a planar face").tag(nil as String?)
                    if let faceKey, !choices.contains(where: { $0.key == faceKey }) {
                        Text("Unavailable face").tag(Optional(faceKey)).disabled(true)
                    }
                    ForEach(choices) { face in Text("Face \(face.ordinal)").tag(Optional(face.key)) }
                }
                .disabled(choices.isEmpty || isPickingFace)
                let label = active ? "Cancel \(side.faceTitle) Pick" : "Pick \(side.faceTitle) in Viewport"
                Button {
                    document.pickAssemblyMotionFace(side.viewportRole, jointID: draft.id, excluding: other)
                } label: {
                    Image(systemName: active ? "xmark" : "cursorarrow")
                        .frame(minWidth: 16)
                        .foregroundStyle(active ? style.linear : Color.primary)
                }
                .accessibilityLabel(label)
                .help(label)
                .accessibilityAddTraits(active ? .isSelected : [])
                .keyboardShortcut(active ? .cancelAction : nil)
                .disabled(!active && (document.isWorking || !bodies.contains(where: { visible.contains($0.id) })))
            }
            if active {
                Text("Click the \(side.faceTitle.lowercased()) in the viewport.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if document.assemblyMotionDiagnostics[draft.id] != nil,
               let faceKey, choices.contains(where: { $0.key == faceKey }), anchor.original?.clockingEdgeKey != nil {
                Button("Reattach \(side.faceTitle)", systemImage: "link") {
                    var replacement = anchor
                    replacement.original = nil
                    update(draft.id) { $0.setAnchor(replacement, for: side) }
                }
                .controlSize(.small)
                .disabled(isPickingFace)
                .help("Choose a current boundary edge for this face on the next preview")
            }
        }
    }

    private func motionFields(_ draft: JointDraft) -> some View {
        let symbol = draft.kind == .hinge ? "°" : unit.rawValue
        let title = draft.kind == .hinge ? "Angle" : "Distance"
        let value = try? draft.position.value(kind: draft.kind, unit: unit)
        return VStack(alignment: .leading, spacing: 7) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                GridRow {
                    Text("Minimum (\(symbol))")
                    Text("Maximum (\(symbol))")
                }.font(.caption).foregroundStyle(.secondary)
                GridRow {
                    TextField("Minimum", text: draftBinding(draft, \.minimum.text)).accessibilityLabel("Minimum joint travel")
                        .focused($editingText, equals: .minimum)
                    TextField("Maximum", text: draftBinding(draft, \.maximum.text)).accessibilityLabel("Maximum joint travel")
                        .focused($editingText, equals: .maximum)
                }
            }
            LabeledContent("\(title) (\(symbol))") {
                TextField(title, text: draftBinding(draft, \.position.text))
                    .labelsHidden().accessibilityLabel("Joint " + title.lowercased()).focused($editingText, equals: .position)
                    .frame(maxWidth: 120)
            }
            if let range = draft.sliderRange(unit: unit) {
                let sliderValue = min(range.upperBound, max(range.lowerBound, value ?? 0))
                Slider(value: Binding(get: { sliderValue }, set: { position in
                    update(draft.id, livePreview: true) { joint in
                        joint.position = NumberDraft(position, kind: joint.kind, unit: unit)
                    }
                }), in: range)
                .accessibilityLabel("Joint " + title.lowercased())
                .accessibilityValue(amount(sliderValue, kind: draft.kind))
            }
            if let axis = document.assemblyMotionAxis(for: draft.id) {
                let direction = [axis.x, axis.y, axis.z].map { Dimensions.formatMeasurement($0, fractionDigits: 4, grouped: false) }
                LabeledContent("Axis X, Y, Z", value: direction.joined(separator: ", "))
                    .font(.caption).monospacedDigit()
            } else {
                Text("The fixed face’s outward normal sets the positive axis.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func jointActions(_ draft: JointDraft, layout: [AssemblyJoint]?, hasChanges: Bool) -> some View {
        let travel = layout.flatMap { joints -> (start: Double, end: Double)? in
            guard let current = joints.first(where: { $0.id == draft.id }) else { return nil }
            let saved = document.assemblyMotionJoints.first { $0.id == draft.id }?.position ?? 0
            return (min(current.maximum, max(current.minimum, saved)), current.position)
        }
        let hasTravel = travel.map { $0.start != $0.end } ?? false
        return VStack(alignment: .leading, spacing: 7) {
            if draft.kind != .fixed {
                Button("Check Travel", systemImage: "ruler") {
                    guard let layout else { return }
                    travelRequest = TravelRequest(joint: draft.id, layout: layout)
                    document.checkAssemblyTravel(draft.id, joints: layout)
                }
                .disabled(!hasTravel || document.isWorking)
                .help(hasTravel ? "Check overlap from the saved position to the proposed position"
                      : "Change the joint position to check travel")
                if let travel, hasTravel {
                    Text("Sample from \(amount(travel.start, kind: draft.kind)) to \(amount(travel.end, kind: draft.kind)).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Menu("Joint Actions") {
                if document.assemblyMotionJoints.contains(where: { $0.id == draft.id }) {
                    Button("Detach at Current Pose") { document.detachAssemblyJoint(draft.id) }
                        .disabled(hasChanges || document.isWorking || document.assemblyMotionDiagnostics[draft.id] != nil)
                        .help(hasChanges ? "Apply the draft before detaching its new position"
                              : "Remove the joint and keep the current body placement")
                }
                Button("Remove Joint", role: .destructive) { removeJoint(draft.id) }
                    .help("Remove the joint and return the body to its authored placement")
            }
        }
        .controlSize(.small)
        .disabled(isPickingFace)
    }

    private func overlapSummary(_ report: AssemblyInterference.Report) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(overlapTitle(report), systemImage: overlapIcon(report))
                .font(.caption.weight(.medium)).foregroundStyle(overlapColor(report))
            ForEach(Array(report.overlaps.enumerated()), id: \.offset) { _, overlap in
                let first = bodyNames.label(for: overlap.firstBodyID)
                let second = bodyNames.label(for: overlap.secondBodyID)
                LabeledContent("\(first) and \(second)", value: volume(overlap.volume))
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            if !report.isComplete && !report.overlaps.isEmpty {
                Text("Overlap check incomplete.").font(.caption).foregroundStyle(style.count)
            }
            if !report.issues.isEmpty {
                DisclosureGroup("Unverified Checks") {
                    ForEach(Array(report.issues.enumerated()), id: \.offset) { _, issue in
                        Text(issueText(issue)).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(style.window, in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private func travelResults(kind: AssemblyJoint.Kind) -> some View {
        let samples = document.assemblyMotionTravel
        if !samples.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text("Travel Check").font(.caption.weight(.semibold))
                ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in
                    LabeledContent(amount(sample.value, kind: kind)) {
                        Label(overlapTitle(sample.report), systemImage: overlapIcon(sample.report))
                            .foregroundStyle(overlapColor(sample.report))
                    }
                    .font(.caption).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                }
                if samples.count < AssemblyInterference.travelSampleCount || samples.contains(where: { !$0.report.isComplete }) {
                    Text("Travel check incomplete.").font(.caption).foregroundStyle(style.count)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(style.window, in: RoundedRectangle(cornerRadius: 6))
        } else if document.isWorking {
            ProgressView("Checking travel…").controlSize(.small)
        }
    }

    private func issueText(_ issue: AssemblyInterference.Issue) -> String {
        switch issue {
        case .unavailableBody(let id): "\(bodyNames.label(for: id)) is unavailable."
        case .pairUnverified(let first, let second, let reason):
            "\(bodyNames.label(for: first)) and \(bodyNames.label(for: second)). \(reason)"
        case .probeLimit: "The overlap check reached its pair limit."
        case .poseUnavailable(let reason): reason
        }
    }

    private func overlapTitle(_ report: AssemblyInterference.Report) -> String {
        if report.overlaps.isEmpty { return report.isComplete ? "No overlaps" : "Overlap check incomplete" }
        let count = report.overlaps.count
        return "\(count) \(count == 1 ? "overlap" : "overlaps")"
    }

    private func overlapIcon(_ report: AssemblyInterference.Report) -> String {
        report.isComplete && report.overlaps.isEmpty ? "checkmark.circle" : "exclamationmark.triangle"
    }

    private func overlapColor(_ report: AssemblyInterference.Report) -> Color {
        report.overlaps.isEmpty ? (report.isComplete ? style.valid : style.count) : style.invalid
    }

    private func volume(_ cubicMillimeters: Double) -> String {
        let scale = unit.multiplier
        let formatted = Dimensions.formatMeasurement(cubicMillimeters / (scale * scale * scale), fractionDigits: 4)
        return "\(formatted) \(unit.rawValue)³"
    }

    private func amount(_ value: Double, kind: AssemblyJoint.Kind) -> String {
        kind == .hinge ? Dimensions.formatAngle(value) + "°" : Dimensions.format(value, unit: unit) + " " + unit.rawValue
    }

    private func kindTitle(_ kind: AssemblyJoint.Kind) -> String { kind.rawValue.capitalized }
    private func jointTitle(_ draft: JointDraft) -> String {
        draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? kindTitle(draft.kind) : draft.name
    }

    private func faceChoices(on body: CADID) -> [FaceChoice] {
        guard let version = document.part.active[body], let mesh = document.part.versions[version]?.scene.mesh else { return [] }
        var keys: Set<String> = []
        return mesh.planarFaceKeys.sorted().compactMap { ordinal in
            guard let key = mesh.faceReferences[ordinal], key.isProvenanceKey, keys.insert(key).inserted else { return nil }
            return FaceChoice(ordinal: ordinal, key: key)
        }
    }

    private func draftBinding<Value>(_ draft: JointDraft, _ path: WritableKeyPath<JointDraft, Value>) -> Binding<Value> {
        Binding(get: { (drafts.first { $0.id == draft.id } ?? draft)[keyPath: path] },
                set: { value in update(draft.id) { $0[keyPath: path] = value } })
    }

    private func adoptPickedFace(_ key: String, body: CADID, side: Side, joint: CADID) {
        guard let draft = drafts.first(where: { $0.id == joint }) else { return }
        let other = draft.anchor(for: side == .parent ? .child : .parent).bodyID
        guard body != other, faceChoices(on: body).contains(where: { $0.key == key }) else {
            document.report(SketchError.invalid("Choose a persistent planar face on a different body."))
            return
        }
        var replacement = AnchorDraft(body: body)
        replacement.faceKey = key
        update(joint) { $0.setAnchor(replacement, for: side) }
    }

    private func addJoint(_ kind: AssemblyJoint.Kind) {
        let bodies = eligibleBodies
        guard bodies.count >= 2, drafts.count < AssemblyJoint.maximumCount else { return }
        let selectedBody = document.selectedBody.flatMap { selected in bodies.first { $0.id == selected }?.id }
        let moving = selectedBody ?? (bodies.count == 2 ? bodies[1].id : nil)
        let fixed = bodies.count == 2 ? bodies.first { $0.id != moving }?.id : nil
        let names = Set(drafts.map(\.name))
        var suffix = 1
        let title = kindTitle(kind)
        while names.contains("\(title) \(suffix)") { suffix += 1 }
        let draft = JointDraft(name: "\(title) \(suffix)", kind: kind, fixed: fixed, moving: moving, unit: unit)
        drafts.append(draft)
        selectedID = draft.id
        invalidatePreview()
    }

    private func removeJoint(_ id: CADID) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts.remove(at: index)
        selectedID = drafts.isEmpty ? nil : drafts[min(index, drafts.count - 1)].id
        invalidatePreview()
    }

    private func update(_ id: CADID, livePreview: Bool = false, change: (inout JointDraft) -> Void) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        var draft = drafts[index]
        change(&draft)
        guard draft != drafts[index] else { return }
        drafts[index] = draft
        if livePreview, let layout = try? drafts.map({ try $0.joint(unit: unit) }) {
            travelRequest = nil
            document.previewAssemblyMotion(layout)
        } else {
            invalidatePreview()
        }
    }

    private func invalidatePreview() {
        travelRequest = nil
        document.assemblyMotionDraftChanged()
    }
}
