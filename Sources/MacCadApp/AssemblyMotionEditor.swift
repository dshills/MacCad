import MacCadCore
import MacCadSketch
import SwiftUI

extension AssemblyJoint.Kind {
    func axisLabel(_ coordinate: AssemblyJoint.Axis?) -> String {
        if let coordinate { return coordinate == .v ? "V" : coordinate.rawValue.capitalized }
        switch self {
        case .cylindrical: return "Slide"
        case .pinSlot, .planar: return "U"
        case .ball: return "Yaw"
        default: return "Primary"
        }
    }

    var defaultTravelRange: ClosedRange<Double> {
        switch self {
        case .fixed, .parallel, .coincident, .concentric, .tangent, .gearMesh, .fastener: 0...0
        case .distance: positionRange
        case .hinge, .ball: -.pi ... .pi
        case .slider, .pinSlot, .cylindrical, .planar: -10...10
        case .helical: 0...(2 * .pi)
        }
    }
}

struct AssemblyMotionEditor: View {
    private enum Side: String {
        case parent = "Fixed", child = "Moving"

        var bodyTitle: String { rawValue + " Body" }
        var faceTitle: String { rawValue + " Face" }
        var viewportRole: SceneDocument.AssemblyMotionFaceRole { self == .parent ? .parent : .child }
    }

    private enum TextInput: Hashable { case name, minimum, maximum, position, lead, offset, axis(AssemblyJoint.Axis, String), follower(String) }

    private struct AnchorDraft: Equatable {
        var bodyID: CADID?, faceKey: String?, original: AssemblyJoint.Anchor?

        init(_ anchor: AssemblyJoint.Anchor? = nil, body: CADID? = nil) {
            bodyID = anchor?.bodyID ?? body; faceKey = anchor?.faceKey; original = anchor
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
        private let initialText: String, initialValue: Double

        init(_ value: Double, kind: AssemblyJoint.Kind, unit: LengthUnit) {
            let formatted = kind.isAngular ? Dimensions.formatAngle(value) : Dimensions.format(value, unit: unit)
            text = formatted; initialText = formatted; initialValue = value
        }

        func value(kind: AssemblyJoint.Kind, unit: LengthUnit) throws -> Double {
            if text == initialText { return initialValue }
            return kind.isAngular ? try Dimensions.angle(text) : try Dimensions.length(text, unit: unit)
        }
    }

    private struct CoordinateDraft: Equatable, Identifiable {
        let id: AssemblyJoint.Axis, format: AssemblyJoint.Kind
        var position, minimum, maximum: NumberDraft

        init(_ axis: AssemblyJoint.Axis, saved: AssemblyJoint.Coordinate? = nil, unit: LengthUnit) {
            id = axis; format = axis.isAngular ? .hinge : .slider
            let v = saved ?? axis.initial
            position = NumberDraft(v.position, kind: format, unit: unit)
            minimum = NumberDraft(v.minimum, kind: format, unit: unit)
            maximum = NumberDraft(v.maximum, kind: format, unit: unit)
        }

        func coordinate(unit: LengthUnit) throws -> AssemblyJoint.Coordinate {
            try .init(position: position.value(kind: format, unit: unit),
                      minimum: minimum.value(kind: format, unit: unit),
                      maximum: maximum.value(kind: format, unit: unit))
        }
    }

    private struct FollowerDraft: Equatable {
        var cam = false, spring = false
        var rise = "120", dwell = "60", fall = "120", rate = "5", neutral = "0", angle = "0", load = "0"

        init(_ saved: AssemblyJoint? = nil) {
            if let p = saved?.cam { cam = true; rise = String(p.riseDegrees); dwell = String(p.highDwellDegrees); fall = String(p.returnDegrees) }
            if let v = saved?.spring { spring = true; rate = String(v.rateNPerMM); neutral = String(v.neutralMM) }
        }

        func number(_ text: String) throws -> Double {
            guard let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), value.isFinite else {
                throw SketchError.invalid("Enter a finite number in each active cam or spring field.")
            }
            return value
        }
        func profile() throws -> AssemblyJoint.Cam? {
            try cam ? .init(riseDegrees: number(rise), highDwellDegrees: number(dwell), returnDegrees: number(fall)) : nil
        }
        func restoringSpring() throws -> AssemblyJoint.Spring? {
            try spring ? .init(rateNPerMM: number(rate), neutralMM: number(neutral)) : nil
        }
    }

    private struct JointDraft: Identifiable, Equatable {
        let id: CADID
        var name: String, kind: AssemblyJoint.Kind
        var parent, child: AnchorDraft
        var position, minimum, maximum, lead, offset: NumberDraft
        var suggestKind = false
        var coordinates: [CoordinateDraft]
        var follower = FollowerDraft()

        init(_ joint: AssemblyJoint, unit: LengthUnit) {
            id = joint.id; name = joint.name; kind = joint.kind; follower = FollowerDraft(joint)
            coordinates = joint.kind.secondaryAxes.map { CoordinateDraft($0, saved: joint.axes?[$0.rawValue], unit: unit) }
            parent = AnchorDraft(joint.parent); child = AnchorDraft(joint.child)
            position = NumberDraft(joint.position, kind: kind, unit: unit)
            minimum = NumberDraft(joint.minimum, kind: kind, unit: unit)
            maximum = NumberDraft(joint.maximum, kind: kind, unit: unit)
            offset = NumberDraft(joint.parent.rim?.offsetMM ?? 0, kind: .slider, unit: unit)
            lead = NumberDraft(joint.leadMMPerTurn ?? 1, kind: .slider, unit: unit)
        }

        init(name: String, kind: AssemblyJoint.Kind, fixed: CADID?, moving: CADID?, unit: LengthUnit) {
            id = CADID(); self.name = name; self.kind = kind
            coordinates = kind.secondaryAxes.map { CoordinateDraft($0, unit: unit) }
            parent = AnchorDraft(body: fixed); child = AnchorDraft(body: moving)
            offset = NumberDraft(0, kind: .slider, unit: unit); lead = NumberDraft(1, kind: .slider, unit: unit)
            position = NumberDraft(0, kind: kind, unit: unit)
            minimum = NumberDraft(kind.defaultTravelRange.lowerBound, kind: kind, unit: unit)
            maximum = NumberDraft(kind.defaultTravelRange.upperBound, kind: kind, unit: unit)
        }

        mutating func setKind(_ kind: AssemblyJoint.Kind, unit: LengthUnit) {
            guard self.kind != kind else { return }
            follower = FollowerDraft(); self.kind = kind
            coordinates = kind.secondaryAxes.map { CoordinateDraft($0, unit: unit) }
            if kind.usesPlanes || kind == .gearMesh { parent.original = nil; child.original = nil }
            let range = kind.defaultTravelRange
            position = NumberDraft(0, kind: kind, unit: unit)
            minimum = NumberDraft(range.lowerBound, kind: kind, unit: unit)
            maximum = NumberDraft(range.upperBound, kind: kind, unit: unit)
        }

        func anchor(for side: Side) -> AnchorDraft { side == .parent ? parent : child }
        mutating func setAnchor(_ anchor: AnchorDraft, for side: Side) {
            if parent.original?.rim != nil { parent.original = nil; child.original = nil }
            if side == .parent { parent = anchor } else { child = anchor }
        }

        func joint(unit: LengthUnit) throws -> AssemblyJoint {
            var parent = try self.parent.anchor(for: .parent)
            if let rim = parent.rim {
                let distance = try offset.value(kind: .slider, unit: unit)
                parent = try AssemblyJoint.Anchor(bodyID: parent.bodyID, faceKey: parent.faceKey,
                    rim: .init(edgeKey: rim.edgeKey, inner: rim.inner, offsetMM: distance, phase: rim.phase))
            }
            let child = try self.child.anchor(for: .child)
            return try AssemblyJoint(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind,
                                     parent: parent, child: child, position: position.value(kind: kind, unit: unit),
                                     minimum: minimum.value(kind: kind, unit: unit), maximum: maximum.value(kind: kind, unit: unit),
                                     leadMMPerTurn: kind == .helical ? lead.value(kind: .slider, unit: unit) : nil,
                                     axes: Dictionary(uniqueKeysWithValues: coordinates.map { ($0.id.rawValue, try $0.coordinate(unit: unit)) }),
                                     cam: follower.profile(), spring: follower.restoringSpring())
        }

        func sliderRange(unit: LengthUnit) -> ClosedRange<Double>? {
            guard kind.hasTravel, let lower = try? minimum.value(kind: kind, unit: unit),
                  let upper = try? maximum.value(kind: kind, unit: unit), lower < upper,
                  kind.positionRange.contains(lower), kind.positionRange.contains(upper) else { return nil }
            return lower...upper
        }
    }

    private struct DriveDraft: Identifiable, Equatable {
        let id: CADID
        var name: String
        var shaft, nut: ScrewDrive.Endpoint?
        var angle: NumberDraft

        init(_ drive: ScrewDrive, unit: LengthUnit) {
            id = drive.id; name = drive.name; shaft = drive.shaft; nut = drive.nut
            angle = NumberDraft(drive.angle, kind: .hinge, unit: unit)
        }

        init(name: String, pair: ScrewDrive.Pair?, unit: LengthUnit) {
            id = CADID(); self.name = name; shaft = pair?.shaft; nut = pair?.nut
            angle = NumberDraft(0, kind: .hinge, unit: unit)
        }

        var hasPair: Bool { shaft != nil && nut != nil }

        func drive(unit: LengthUnit) throws -> ScrewDrive {
            guard let shaft, let nut else { throw SketchError.invalid("Choose a matching nut for the screw drive.") }
            return try ScrewDrive(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), shaft: shaft, nut: nut,
                                  angle: angle.value(kind: .hinge, unit: unit))
        }
    }

    private struct FaceChoice: Identifiable {
        let ordinal: UInt32
        let key: String
        var id: String { key }
    }

    private struct TravelRequest: Equatable {
        let joint: CADID
        let layout: AssemblyConfiguration
    }

    @ObservedObject var document: SceneDocument
    @State private var drafts: [JointDraft]
    @State private var driveDrafts: [DriveDraft]
    @State private var selectedID: CADID?
    @State private var travelRequest: TravelRequest?
    @State private var travelAxis: AssemblyJoint.Axis?
    private var checkedAxis: AssemblyJoint.Axis? {
        guard let draft = selectedDraft, let travelAxis, draft.kind.secondaryAxes.contains(travelAxis) else { return nil }
        return travelAxis
    }

    @State private var adaptiveTravel = true
    @State private var minimumGapText = "0"
    @State private var clearanceBodyID: CADID?
    @CurrentWorkspaceStyle private var style
    @FocusState private var editingText: TextInput?

    init(document: SceneDocument) {
        self.document = document
        let saved = document.assemblyMotionConfiguration, unit = document.unit
        var drives = saved.drives.map { DriveDraft($0, unit: unit) }
        let selected: CADID?
        switch document.assemblyMotionStart {
        case .standard:
            selected = saved.joints.first?.id ?? saved.drives.first?.id
        case .selectDrive(let id):
            selected = id
        case .createDrive(let preferredNut):
            let unavailable = Set(saved.joints.map(\.child.bodyID) + saved.drives.flatMap { [$0.shaft.bodyID, $0.nut.bodyID] })
            let pairs = document.screwDrivePairs(excluding: unavailable)
            let pair = pairs.first { $0.nut.bodyID == preferredNut } ?? (pairs.count == 1 ? pairs.first : nil)
            let name = Self.availableName("Screw Drive", used: saved.joints.map(\.name) + saved.drives.map(\.name))
            let draft = DriveDraft(name: name, pair: pair, unit: unit)
            drives.append(draft)
            selected = draft.id
        }
        _drafts = State(initialValue: saved.joints.map { JointDraft($0, unit: unit) })
        _driveDrafts = State(initialValue: drives)
        _selectedID = State(initialValue: selected)
    }

    private var unit: LengthUnit { document.unit }
    private var selectedDraft: JointDraft? { drafts.first { $0.id == selectedID } }
    private var selectedDrive: DriveDraft? { driveDrafts.first { $0.id == selectedID } }
    private var bodyNames: BodyDisplayNames { document.bodyDisplayNames }
    private var eligibleBodies: [EvaluatedBody] { document.part.bodies.filter { hasFaceChoice(on: $0.id) } }
    private var driveBodyIDs: Set<CADID> {
        Set(driveDrafts.flatMap { [$0.shaft?.bodyID, $0.nut?.bodyID].compactMap { $0 } })
    }
    private var canAddPlanarJoint: Bool { eligibleBodies.count >= 2 && eligibleBodies.contains { !driveBodyIDs.contains($0.id) } }
    private var isPickingFace: Bool { document.assemblyMotionFaceRole != nil }
    private var jointIDs: [CADID] { drafts.map(\.id) + driveDrafts.map(\.id) }
    private var hasJointCapacity: Bool { jointIDs.count < AssemblyJoint.maximumCount }

    private func draftConfiguration() throws -> AssemblyConfiguration {
        try AssemblyConfiguration(joints: drafts.map { try $0.joint(unit: unit) },
                                  drives: driveDrafts.map { try $0.drive(unit: unit) })
    }

    var body: some View {
        let validation = Result { try draftConfiguration() }
        let layout = try? validation.get()
        let hasChanges = layout != document.assemblyMotionConfiguration
        let canApply = layout.map { hasChanges && document.canApplyAssemblyMotion($0) } ?? false
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Assembly Motion").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                LearningHelpButton("joint")
            }
            jointPicker
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let draft = selectedDraft {
                        jointFields(draft)
                        jointActions(draft, layout: layout, hasChanges: hasChanges)
                        if let travelRequest, travelRequest.joint == draft.id, travelRequest.layout == layout {
                            travelResults(kind: checkedAxis.map { $0.isAngular ? .hinge : .slider } ?? draft.kind)
                        }
                    } else if let draft = selectedDrive {
                        driveFields(draft)
                        driveActions(draft, layout: layout, hasChanges: hasChanges)
                        if let travelRequest, travelRequest.joint == draft.id, travelRequest.layout == layout {
                            travelResults(kind: .hinge, signed: true)
                        }
                    } else if eligibleBodies.count < 2 && availableDrivePairs().isEmpty {
                        Text("Add two bodies with planar faces or build a lead screw and matching nut.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Button("Smart Joint", systemImage: "sparkles") { addJoint(.fixed, smart: true) }
                            .disabled(!canAddPlanarJoint || !hasJointCapacity)
                        Text("Choose two bodies to find matching rims and opposing faces.")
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
                if let missingFaces = drafts.first(where: { !$0.parent.isComplete || !$0.child.isComplete }) {
                    note("Choose the fixed and moving faces for \(jointTitle(missingFaces)).")
                } else if driveDrafts.contains(where: { !$0.hasPair }) {
                    note("Choose a matching nut for the screw drive.")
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
                Button("Preview") { if let layout { travelRequest = nil; document.previewAssemblyMotion(layout) } }
                    .disabled(layout == nil || document.isWorking || isPickingFace)
                Button("Apply", action: document.applyAssemblyMotion)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(editingText == nil ? .defaultAction : nil)
                    .disabled(!canApply || document.isWorking || isPickingFace)
            }.controlSize(.small)
        }
        .padding(14)
        .onChange(of: document.assemblyMotionConfiguration) { _, configuration in
            drafts = configuration.joints.map { JointDraft($0, unit: unit) }
            driveDrafts = configuration.drives.map { DriveDraft($0, unit: unit) }
            if !jointIDs.contains(where: { $0 == selectedID }) { selectedID = jointIDs.first }
            travelRequest = nil
        }
        .onChange(of: document.assemblyMotionFaceSelection) { _, selection in
            guard let selection else { return }
            adoptPickedFace(selection.faceKey, body: selection.bodyID, side: selection.role == .parent ? .parent : .child, joint: selection.jointID)
        }
    }

    private var jointPicker: some View {
        HStack(spacing: 8) {
            Picker("Joint", selection: $selectedID) {
                if jointIDs.isEmpty { Text("No joints").tag(nil as CADID?) }
                ForEach(drafts) { d in pickerTag(d.id, title: jointTitle(d)) }
                ForEach(driveDrafts) { d in pickerTag(d.id, title: d.name.isEmpty ? "Screw Drive" : d.name) }
            }
            Menu {
                Button("Smart Joint", systemImage: "sparkles") { addJoint(.fixed, smart: true) }.disabled(!canAddPlanarJoint)
                Divider()
                ForEach(AssemblyJoint.Kind.allCases, id: \.self) { kind in
                    Button(kindTitle(kind)) { addJoint(kind) }.disabled(!canAddPlanarJoint)
                }
                Button("Screw Drive", action: addDrive)
                    .disabled(availableDrivePairs().isEmpty)
                    .help("Connect an original lead screw and its matching nut")
            } label: { Label("Add Joint", systemImage: "plus") }
            .fixedSize()
            .disabled(!hasJointCapacity || !canAddPlanarJoint && availableDrivePairs().isEmpty)
        }.disabled(isPickingFace)
    }

    private func pickerTag(_ id: CADID, title: String) -> some View {
        Text(document.assemblyMotionDiagnostics[id] == nil ? title : "Unavailable · " + title).tag(Optional(id))
    }

    private func textFieldRow(_ label: String, placeholder: String? = nil, text: Binding<String>,
                              focus: TextInput, width: CGFloat = 120, accessibility: String? = nil) -> some View {
        LabeledContent(label) {
            TextField(placeholder ?? label, text: text)
                .labelsHidden().accessibilityLabel(accessibility ?? placeholder ?? label)
                .focused($editingText, equals: focus).frame(maxWidth: width)
        }
    }

    private func travelSlider(_ value: Double, in range: ClosedRange<Double>, label: String,
                              accessibilityValue: String, onChange: @escaping @MainActor @Sendable (Double) -> Void) -> some View {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        return Slider(value: Binding(get: { clamped }, set: onChange), in: range)
            .accessibilityLabel(label).accessibilityValue(accessibilityValue)
    }

    private func jointFields(_ draft: JointDraft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            textFieldRow("Name", placeholder: "Joint name", text: draftBinding(draft, \.name), focus: .name, width: 180)
            Picker("Type", selection: Binding<AssemblyJoint.Kind?>(get: { draft.suggestKind ? nil : draft.kind }, set: { kind in
                guard let kind else { return }
                update(draft.id) { $0.suggestKind = false; $0.setKind(kind, unit: unit) }
            })) {
                if draft.suggestKind { Text("Automatic").tag(nil as AssemblyJoint.Kind?) }
                ForEach(AssemblyJoint.Kind.allCases, id: \.self) { Text(kindTitle($0)).tag(Optional($0)) }
            }
            anchorFields(draft, side: .parent)
            anchorFields(draft, side: .child)
            if let parent = draft.parent.bodyID, let child = draft.child.bodyID {
                let otherJoints = drafts.filter { $0.id != draft.id }.compactMap { try? $0.joint(unit: unit) }
                let layout = AssemblyConfiguration(joints: otherJoints, drives: driveDrafts.compactMap { try? $0.drive(unit: unit) })
                JointSuggestions(part: document.part, geometry: document.geometry, parent: parent, child: child,
                                 layout: layout, unit: unit, filter: draft.suggestKind ? nil : draft.kind,
                                 hasFaces: draft.parent.isComplete && draft.child.isComplete) { fit in
                    update(draft.id, livePreview: true) { joint in
                        if joint.suggestKind {
                            joint.suggestKind = false; joint.setKind(fit.kind, unit: unit)
                            if joint.name.hasPrefix("Smart Joint") {
                                joint.name = Self.availableName(fit.kind == .hinge ? "Concentric hinge" : kindTitle(fit.kind),
                                                                used: drafts.map(\.name) + driveDrafts.map(\.name))
                            }
                        }
                        joint.parent = AnchorDraft(fit.parent); joint.child = AnchorDraft(fit.child)
                        joint.offset = NumberDraft(fit.parent.rim?.offsetMM ?? 0, kind: .slider, unit: unit)
                    }
                }.id("\(draft.id)-\(parent)-\(child)").disabled(isPickingFace || document.isWorking)
            } else { note("Choose two bodies to see suggested joints. You can also pick faces in the viewport.") }
            if !draft.suggestKind { JointFreedomIndicator(kind: draft.kind) }
            if draft.parent.original?.rim != nil && !draft.kind.isConstraint {
                textFieldRow("Axial offset (\(unit.rawValue))", placeholder: "Offset", text: draftBinding(draft, \.offset.text), focus: .offset, width: 110)
                note("Concentric · Negative offsets insert the shaft. Review the preview for interference.")
            }
            if draft.suggestKind {
                note("Choose a suggestion to preview a hinge or fixed joint. Manual face pairs default to Fixed.")
            } else if draft.kind == .distance {
                textFieldRow("Separation (\(unit.rawValue))", placeholder: "Separation", text: draftBinding(draft, \.position.text), focus: .position, width: 110)
                note("Measured along the fixed face normal. A negative value reverses the side.")
            } else if draft.kind == .gearMesh {
                note("Pitch diameters set the centers. Tooth alignment is recalculated at the middle of the gear faces.")
            } else if draft.kind == .fixed {
                note(draft.parent.original?.rim == nil ? "The joint aligns the face centers with opposing normals." : "Fixed · No relative motion.")
            } else if draft.kind.hasTravel {
                motionFields(draft).disabled(isPickingFace)
            }
            diagnosticBanner(for: draft.id)
        }
    }

    private func anchorFields(_ draft: JointDraft, side: Side) -> some View {
        let anchor = draft.anchor(for: side)
        let other = draft.anchor(for: side == .parent ? .child : .parent).bodyID
        let bodies = eligibleBodies.filter { $0.id != other && (side == .parent || !driveBodyIDs.contains($0.id)) }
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
                ForEach(bodies) { Text(bodyNames.label(for: $0.id, includingVisibility: true)).tag(Optional($0.id)) }
            }.disabled(isPickingFace)
            HStack(spacing: 6) {
                Picker(side.faceTitle, selection: Binding(get: { faceKey }, set: { key in
                    guard faceKey != key else { return }
                    var next = anchor; next.faceKey = key; next.original = nil
                    update(draft.id) { $0.setAnchor(next, for: side) }
                })) {
                    Text("Choose a planar face").tag(nil as String?)
                    if let faceKey, !choices.contains(where: { $0.key == faceKey }) {
                        Text("Unavailable face").tag(Optional(faceKey)).disabled(true)
                    }
                    ForEach(choices) { Text("Face \($0.ordinal)").tag(Optional($0.key)) }
                }.disabled(choices.isEmpty || isPickingFace)
                let label = active ? "Cancel \(side.faceTitle) Pick" : "Pick \(side.faceTitle) in Viewport"
                Button { document.pickAssemblyMotionFace(side.viewportRole, jointID: draft.id, excluding: other) } label: {
                    Image(systemName: active ? "xmark" : "cursorarrow")
                        .frame(minWidth: 16).foregroundStyle(active ? style.linear : Color.primary)
                }
                .accessibilityLabel(label).help(label).accessibilityAddTraits(active ? .isSelected : [])
                .keyboardShortcut(active ? .cancelAction : nil)
                .disabled(!active && (document.isWorking || !bodies.contains(where: { visible.contains($0.id) })))
            }
            if active { note("Click the \(side.faceTitle.lowercased()) in the viewport.") }
            if let rim = anchor.original?.rim {
                Label(rim.inner ? "Bore center" : "Shaft center", systemImage: "scope").font(.caption).foregroundStyle(style.linear)
            } else if !draft.kind.isConstraint, let bodyID = anchor.bodyID, let version = document.part.active[bodyID],
                      let body = document.part.versions[version], let faceKey, choices.contains(where: { $0.key == faceKey }) {
                JointEdgePicker(title: side.rawValue + " Edge", stock: body, faceKey: faceKey,
                                geometry: document.geometry, selected: anchor.original?.clockingEdgeKey) { edge in
                    do {
                        var next = anchor
                        next.original = try AssemblyJoint.Anchor(bodyID: bodyID, faceKey: faceKey, clockingEdgeKey: edge)
                        next.faceKey = faceKey
                        update(draft.id) { $0.setAnchor(next, for: side) }
                    } catch { document.report(error) }
                }
                .id("\(version.featureId)-\(bodyID)-\(faceKey)-\(document.part.package.manifest.revision)")
                .disabled(isPickingFace || document.isWorking)
            }
            if document.assemblyMotionDiagnostics[draft.id] != nil,
               let faceKey, choices.contains(where: { $0.key == faceKey }), anchor.original?.clockingEdgeKey != nil {
                Button("Reattach \(side.faceTitle)", systemImage: "link") {
                    var replacement = anchor; replacement.original = nil
                    update(draft.id) { $0.setAnchor(replacement, for: side) }
                }
                .controlSize(.small).disabled(isPickingFace)
                .help("Choose a current boundary edge for this face on the next preview")
            }
        }
    }

    private func coordinateFields(_ coordinate: CoordinateDraft, for draft: JointDraft) -> some View {
        let axis = coordinate.id, symbol = axis.isAngular ? "°" : unit.rawValue
        let title = axis == .v ? "V travel" : axis.rawValue.capitalized
        func change(_ value: NumberDraft, at path: WritableKeyPath<CoordinateDraft, NumberDraft>, live: Bool) {
            update(draft.id, livePreview: live) { joint in
                guard let index = joint.coordinates.firstIndex(where: { $0.id == axis }) else { return }
                joint.coordinates[index][keyPath: path] = value
            }
        }
        func field(_ label: String, _ path: WritableKeyPath<CoordinateDraft, NumberDraft>) -> some View {
            TextField(label, text: Binding(get: { coordinate[keyPath: path].text }, set: { text in
                var value = coordinate[keyPath: path]; value.text = text
                change(value, at: path, live: false)
            }))
            .focused($editingText, equals: .axis(axis, label))
            .accessibilityLabel(title + " " + label)
        }
        return VStack(alignment: .leading, spacing: 5) {
            LabeledContent("\(title) (\(symbol))") { field("Position", \.position).frame(maxWidth: 120) }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow { Text("Minimum"); Text("Maximum") }.font(.caption).foregroundStyle(.secondary)
                GridRow { field("Minimum", \.minimum); field("Maximum", \.maximum) }
            }
            if let current = try? coordinate.coordinate(unit: unit), current.minimum < current.maximum,
               coordinate.format.positionRange.contains(current.minimum), coordinate.format.positionRange.contains(current.maximum) {
                travelSlider(current.position, in: current.minimum...current.maximum, label: title,
                             accessibilityValue: amount(current.position, kind: coordinate.format)) {
                    change(NumberDraft($0, kind: coordinate.format, unit: unit), at: \.position, live: true)
                }
            }
        }
    }

    private func followerFields(_ draft: JointDraft) -> some View {
        let fields = draft.follower, limits = draft.sliderRange(unit: unit)
        func field(_ title: String, _ path: WritableKeyPath<FollowerDraft, String>) -> some View {
            textFieldRow(title, text: draftBinding(draft, (\JointDraft.follower).appending(path: path)),
                         focus: .follower(title), width: 90)
        }
        func preview(_ value: Double) {
            update(draft.id, livePreview: true) { $0.position = NumberDraft(value, kind: draft.kind, unit: unit) }
        }
        return VStack(alignment: .leading, spacing: 7) {
            Toggle("Cam follower", isOn: draftBinding(draft, \.follower.cam))
            if fields.cam {
                Text("One revolution lifts the follower between both stops. Unused degrees hold it at the lower stop.")
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
                field("Rise (°)", \.rise); field("High dwell (°)", \.dwell); field("Return (°)", \.fall)
                if let cam = try? fields.profile(), let limits {
                    field("Cam angle (°)", \.angle)
                    let angle = try? fields.number(fields.angle)
                    Button("Set from angle") { if let angle { preview(cam.position(atDegrees: angle, limits: limits)) } }
                        .disabled(angle == nil)
                    Text("Apply and use Move Joint → Cycle to play the profile.").foregroundStyle(.secondary)
                }
            }
            Toggle("Return spring", isOn: draftBinding(draft, \.follower.spring))
            if fields.spring {
                field("Rate (N/mm)", \.rate); field("Neutral (mm)", \.neutral)
                if let spring = try? fields.restoringSpring(), let limits {
                    field("External load (N)", \.load)
                    if let balance = try? spring.equilibrium(loadN: fields.number(fields.load), limits: limits) {
                        LabeledContent("Balanced position", value: amount(balance.position, kind: .slider))
                        LabeledContent("Stop reaction", value: Dimensions.formatMeasurement(balance.reactionN, fractionDigits: 4) + " N")
                        Button("Set from load") { preview(balance.position) }
                        Text("This static check releases the cam and ignores friction.").foregroundStyle(.secondary)
                    } else { Text("Enter a load within ±10¹² N.").foregroundStyle(.orange) }
                }
            }
        }.font(.callout)
    }

    private func motionFields(_ draft: JointDraft) -> some View {
        let symbol = draft.kind.isAngular ? "°" : unit.rawValue
        let title = switch draft.kind {
        case .pinSlot, .planar: "U travel"
        case .cylindrical: "Axial slide"
        case .ball: "Yaw"
        default: draft.kind.isAngular ? "Angle" : "Distance"
        }
        let value = try? draft.position.value(kind: draft.kind, unit: unit)
        return VStack(alignment: .leading, spacing: 7) {
            if draft.kind == .helical {
                textFieldRow("Lead (\(unit.rawValue)/turn)", placeholder: "Lead", text: draftBinding(draft, \.lead.text),
                             focus: .lead, accessibility: "Helical lead in \(unit.rawValue) per turn")
                note("A positive turn advances along the fixed face normal. Use a negative lead to reverse travel.")
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                GridRow { Text("Minimum (\(symbol))"); Text("Maximum (\(symbol))") }.font(.caption).foregroundStyle(.secondary)
                GridRow {
                    TextField("Minimum", text: draftBinding(draft, \.minimum.text))
                        .accessibilityLabel("Minimum joint travel").focused($editingText, equals: .minimum)
                    TextField("Maximum", text: draftBinding(draft, \.maximum.text))
                        .accessibilityLabel("Maximum joint travel").focused($editingText, equals: .maximum)
                }
            }
            textFieldRow("\(title) (\(symbol))", placeholder: title, text: draftBinding(draft, \.position.text),
                         focus: .position, accessibility: "Joint " + title.lowercased())
            if let range = draft.sliderRange(unit: unit) {
                let sliderValue = min(range.upperBound, max(range.lowerBound, value ?? 0))
                travelSlider(sliderValue, in: range, label: "Joint " + title.lowercased(),
                             accessibilityValue: amount(sliderValue, kind: draft.kind)) { position in
                    update(draft.id, livePreview: true) { $0.position = NumberDraft(position, kind: $0.kind, unit: unit) }
                }
            }
            ForEach(draft.coordinates) { Divider(); coordinateFields($0, for: draft) }
            if !draft.coordinates.isEmpty {
                let hint = switch draft.kind {
                case .pinSlot: "U follows the fixed edge. Set limits to the pin center’s usable stroke."
                case .planar: "U follows the fixed edge. V is perpendicular in the same plane."
                case .ball: "Turn around the fixed normal, then tilt about local V and roll about local U."
                default: "Slide along the normal and spin independently around it."
                }
                note(hint + " Check one axis at a time with the other settings held at their proposed values.")
            }
            if draft.kind == .helical, let joint = try? draft.joint(unit: unit) {
                LabeledContent("Axial offset", value: amount(joint.axialOffset(at: joint.position), kind: .slider)).monospacedDigit()
            }
            if draft.kind.acceptsFollower { Divider(); followerFields(draft) }
            if let axis = axisText(for: draft.id) {
                LabeledContent("Axis X, Y, Z", value: axis).font(.caption).monospacedDigit()
            } else {
                note(draft.kind.slidesInPlane ? "The fixed edge sets the positive axis." : "The fixed face’s outward normal sets the positive axis.")
            }
        }
    }

    private func jointActions(_ draft: JointDraft, layout: AssemblyConfiguration?, hasChanges: Bool) -> some View {
        let travel = layout.flatMap { configuration -> (start: Double, end: Double)? in
            guard let current = configuration.joints.first(where: { $0.id == draft.id }),
                  let value = try? current.coordinate(checkedAxis) else { return nil }
            let saved = document.assemblyMotionJoints.first { $0.id == draft.id && $0.kind == draft.kind }
            let origin = (try? saved?.coordinate(checkedAxis).position) ?? 0
            return (min(value.maximum, max(value.minimum, origin)), value.position)
        }
        let hasTravel = travel.map { $0.start != $0.end } ?? false
        return VStack(alignment: .leading, spacing: 7) {
            if draft.kind.hasTravel {
                if !draft.kind.secondaryAxes.isEmpty {
                    Picker("Check axis", selection: Binding(get: { checkedAxis }, set: { travelAxis = $0; travelRequest = nil })) {
                        Text(draft.kind.axisLabel(nil)).tag(nil as AssemblyJoint.Axis?)
                        ForEach(draft.kind.secondaryAxes, id: \.self) { Text(draft.kind.axisLabel($0)).tag(Optional($0)) }
                    }.pickerStyle(.segmented).disabled(document.isWorking)
                }
                travelControls(draft.id, layout: layout, enabled: hasTravel)
                if let travel, hasTravel {
                    let format = checkedAxis.map { $0.isAngular ? AssemblyJoint.Kind.hinge : .slider } ?? draft.kind
                    Text("Check from \(amount(travel.start, kind: format)) to \(amount(travel.end, kind: format)).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            connectionActions(draft.id, isDrive: false, hasChanges: hasChanges)
        }.controlSize(.small).disabled(isPickingFace)
    }

    private func driveFields(_ draft: DriveDraft) -> some View {
        let pairs = availableDrivePairs(excluding: draft.id)
        let currentPair = pairs.first { $0.nut == draft.nut && $0.shaft == draft.shaft }
        return VStack(alignment: .leading, spacing: 8) {
            textFieldRow("Name", placeholder: "Screw drive name", text: driveBinding(draft, \.name), focus: .name, width: 180)
            LabeledContent("Type", value: "Screw Drive")
            Picker("Matching Nut", selection: Binding(get: { draft.nut }, set: { endpoint in
                guard let endpoint, let pair = pairs.first(where: { $0.nut == endpoint }) else { return }
                updateDrive(draft.id) { $0.shaft = pair.shaft; $0.nut = pair.nut }
            })) {
                Text("Choose a matching nut").tag(nil as ScrewDrive.Endpoint?).disabled(draft.nut != nil)
                if let nut = draft.nut, currentPair == nil {
                    Text("Unavailable · " + bodyNames.label(for: nut.bodyID)).tag(Optional(nut)).disabled(true)
                }
                ForEach(pairs, id: \.nut) { Text(bodyNames.label(for: $0.nut.bodyID, includingVisibility: true)).tag(Optional($0.nut)) }
            }.disabled(pairs.isEmpty || isPickingFace)
            if let shaft = draft.shaft {
                LabeledContent("Lead Screw", value: bodyNames.label(for: shaft.bodyID, includingVisibility: true))
            }
            if let pair = currentPair {
                screwDriveMotion(draft, pair: pair)
            } else if draft.hasPair {
                note("Choose an available matching nut to repair this drive. You can also remove the joint to restore the authored positions.")
            }
            diagnosticBanner(for: draft.id)
        }
    }

    private func screwDriveMotion(_ draft: DriveDraft, pair: ScrewDrive.Pair) -> some View {
        let travel = pair.travel, range = travel.minimumAngle...travel.maximumAngle
        let angle = try? draft.angle.value(kind: .hinge, unit: unit)
        let nutPosition = angle.flatMap { try? travel.nutPosition(for: $0) }
        let screw = document.leadScrewParameters(for: pair.shaft.version)
        return VStack(alignment: .leading, spacing: 7) {
            if let screw {
                LabeledContent("Thread Profile", value: "\(screw.family.title) · \(travel.hand.title)").font(.caption)
            } else {
                LabeledContent("Hand", value: travel.hand.title).font(.caption)
            }
            LabeledContent("Lead per Turn", value: unit.formatEditableLength(travel.lead)).font(.caption).monospacedDigit()
            LabeledContent("Angle Limits", value: "\(signedAngle(range.lowerBound)) to \(signedAngle(range.upperBound))")
                .font(.caption).monospacedDigit()
            textFieldRow("Screw Angle (°)", placeholder: "Screw Angle", text: driveBinding(draft, \.angle.text),
                         focus: .position, accessibility: "Screw angle")
            if range.lowerBound < range.upperBound {
                let sliderValue = min(range.upperBound, max(range.lowerBound, angle ?? 0))
                travelSlider(sliderValue, in: range, label: "Screw angle", accessibilityValue: signedAngle(sliderValue)) { value in
                    updateDrive(draft.id, livePreview: true) { $0.angle = NumberDraft(value, kind: .hinge, unit: unit) }
                }
            }
            if let nutPosition {
                LabeledContent("Nut Position", value: unit.formatEditableLength(nutPosition))
                    .font(.caption).monospacedDigit().help("Distance from the start of the lead screw")
            } else if angle != nil {
                Text("The angle must keep the nut on the threaded shaft.").font(.caption).foregroundStyle(style.invalid)
                Button("Reset Angle to 0°") {
                    updateDrive(draft.id) { $0.angle = NumberDraft(0, kind: .hinge, unit: unit) }
                }.controlSize(.small)
            }
            if let axis = axisText(for: draft.id) {
                LabeledContent("Axis X, Y, Z", value: axis).font(.caption).monospacedDigit()
            }
            let direction = travel.hand == .right ? "toward" : "away from"
            note("A positive angle turns the screw about its positive axis and moves the nut \(direction) the shaft start.")
        }.disabled(isPickingFace)
    }

    private func driveActions(_ draft: DriveDraft, layout: AssemblyConfiguration?, hasChanges: Bool) -> some View {
        let current = layout?.drives.first { $0.id == draft.id }
        let saved = document.assemblyMotionScrewDrives.first { $0.id == draft.id }?.angle ?? 0
        let travel = availableDrivePairs(excluding: draft.id).first { $0.shaft == draft.shaft && $0.nut == draft.nut }?.travel
        let validTravel = current.flatMap { drive -> Double? in
            guard let travel, (try? travel.nutPosition(for: drive.angle)) != nil,
                  drive.angle != saved else { return nil }
            return drive.angle
        }
        return VStack(alignment: .leading, spacing: 7) {
            travelControls(draft.id, layout: layout, enabled: validTravel != nil)
            if let validTravel {
                Text("Check from \(signedAngle(saved)) to \(signedAngle(validTravel)).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            connectionActions(draft.id, isDrive: true, hasChanges: hasChanges)
        }
        .controlSize(.small)
        .disabled(isPickingFace)
    }

    private var minimumGap: Double? {
        guard let value = try? Dimensions.length(minimumGapText, unit: unit), value >= 0, value.isFinite else { return nil }
        return value
    }

    private func travelControls(_ id: CADID, layout: AssemblyConfiguration?, enabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Travel check", selection: $adaptiveTravel) {
                Text("Quick · 5 poses").tag(false)
                Text("Adaptive").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            .disabled(document.isWorking)
            .onChange(of: adaptiveTravel) { travelRequest = nil }
            LabeledContent("Minimum gap (\(unit.rawValue))") {
                TextField("Minimum gap", text: $minimumGapText).labelsHidden().frame(width: 74)
                    .multilineTextAlignment(.trailing)
                    .disabled(document.isWorking)
                    .onChange(of: minimumGapText) { travelRequest = nil }
            }
            .help("Zero checks for volume overlap. A positive value also checks for contact and smaller gaps.")
            if let minimumGap, minimumGap > 0 {
                Picker("Gap against", selection: $clearanceBodyID) {
                    Text("All moving pairs").tag(nil as CADID?)
                    ForEach(document.part.bodies) { body in
                        Text(bodyNames.label(for: body.id, includingVisibility: true)).tag(Optional(body.id))
                    }
                }
                .disabled(document.isWorking)
                .onChange(of: clearanceBodyID) { travelRequest = nil }
                .help("Limit the gap requirement to pairs involving this body. All moving pairs are still checked for overlap.")
            } else if minimumGap == nil {
                Text("Enter a nonnegative gap.").font(.caption).foregroundStyle(style.invalid)
            }
            Button("Check Travel", systemImage: "ruler") {
                guard let layout, let minimumGap else { return }
                travelRequest = TravelRequest(joint: id, layout: layout)
                document.checkAssemblyTravel(id, configuration: layout, adaptive: adaptiveTravel, coordinate: checkedAxis,
                                             minimumClearance: minimumGap, clearanceBodyID: minimumGap > 0 ? clearanceBodyID : nil)
            }
            .disabled(!enabled || document.isWorking || minimumGap == nil)
            .help(enabled ? "Test for overlaps and clearance along the motion from the saved to the proposed position"
                  : "Change the position to check travel")
        }
    }

    private func connectionActions(_ id: CADID, isDrive: Bool, hasChanges: Bool) -> some View {
        let saved = isDrive ? document.assemblyMotionScrewDrives.contains { $0.id == id }
            : document.assemblyMotionJoints.contains { $0.id == id }
        return Menu("Joint Actions") {
            if saved {
                Button("Detach at Current Pose") { document.detachAssemblyJoint(id) }
                    .disabled(hasChanges || document.isWorking || document.assemblyMotionDiagnostics[id] != nil)
                    .help(hasChanges ? "Apply the draft before detaching its new position"
                          : isDrive ? "Keep the current screw and nut positions" : "Keep the current body placement")
            }
            Button("Remove Joint", role: .destructive) { removeJoint(id) }
                .help(isDrive ? "Return the screw and nut to their authored positions" : "Return the body to its authored placement")
        }
    }

    private func resultBox<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            .background(style.window, in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private func issueDisclosure(_ title: String, _ issues: [AssemblyInterference.Issue]) -> some View {
        if !issues.isEmpty {
            DisclosureGroup(title) {
                ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
                    Text(issueText(issue)).fixedSize(horizontal: false, vertical: true)
                }
            }.font(.caption)
        }
    }

    private func overlapSummary(_ report: AssemblyInterference.Report) -> some View {
        resultBox {
            Label(overlapTitle(report), systemImage: overlapIcon(report))
                .font(.caption.weight(.medium)).foregroundStyle(overlapColor(report))
            ForEach(Array(report.overlaps.enumerated()), id: \.offset) { _, overlap in
                LabeledContent("\(bodyNames.label(for: overlap.firstBodyID)) and \(bodyNames.label(for: overlap.secondBodyID))",
                               value: volume(overlap.volume)).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(report.shortfalls.enumerated()), id: \.offset) { _, gap in
                let pair = "\(bodyNames.label(for: gap.firstBodyID)) and \(bodyNames.label(for: gap.secondBodyID))"
                LabeledContent(pair, value: gap.distance == 0 ? "Contact" : amount(gap.distance, kind: .slider))
                    .accessibilityLabel(pair).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            if !report.isComplete && report.hasViolation {
                Text("Check incomplete.").font(.caption).foregroundStyle(style.count)
            }
            issueDisclosure("Unverified Checks", report.issues)
        }
    }

    @ViewBuilder private func travelResults(kind: AssemblyJoint.Kind, signed: Bool = false) -> some View {
        let samples = document.assemblyMotionTravel
        if !samples.isEmpty {
            resultBox {
                Text("Travel Check").font(.caption.weight(.semibold))
                let coverage = AssemblyInterference.travelCoverage(samples)
                if coverage == nil {
                    note("\(samples.count) positions sampled. Gaps and overlaps between samples are unverified.")
                } else {
                    Text("\(samples.filter { $0.toNext == .clear }.count) of \(samples.count - 1) intervals verified clear.")
                        .font(.caption).foregroundStyle(.secondary)
                    if samples.contains(where: { $0.toNext == .unresolved }) {
                        Label("Unresolved intervals may contain smaller gaps or overlaps. Try a shorter range.", systemImage: "questionmark.diamond")
                            .font(.caption).foregroundStyle(style.count).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let first = samples.first(where: { $0.report.hasViolation }) {
                    let position = travelPosition(first.value, kind: kind, signed: signed)
                    let issue = first.report.overlaps.isEmpty ? "gap below minimum" : "overlap"
                    Label("First observed \(issue) at \(position)", systemImage: "exclamationmark.triangle")
                        .font(.caption.weight(.medium)).foregroundStyle(style.invalid)
                    overlapSummary(first.report)
                    if first.report.overlaps.isEmpty, let collision = samples.first(where: { !$0.report.overlaps.isEmpty }) {
                        Label("Also observed overlap at \(travelPosition(collision.value, kind: kind, signed: signed))",
                              systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(style.invalid)
                    }
                    Button("Preview This Position", systemImage: "eye") {
                        if let draft = selectedDrive {
                            updateDrive(draft.id, livePreview: true) { $0.angle = NumberDraft(first.value, kind: .hinge, unit: unit) }
                        } else if let draft = selectedDraft {
                            let axis = checkedAxis
                            update(draft.id, livePreview: true) { item in
                                let value = NumberDraft(first.value, kind: kind, unit: unit)
                                if let axis, let i = item.coordinates.firstIndex(where: { $0.id == axis }) {
                                    item.coordinates[i].position = value
                                } else { item.position = value }
                            }
                        }
                    }
                    .disabled(document.isWorking || isPickingFace || first.value == samples.last?.value)
                    .help("Replace the draft position with this sample and preview the assembly")
                } else if coverage == .clear {
                    Label(minimumGap == 0 ? "No volume overlap throughout travel" : "Minimum gap verified throughout travel", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(style.valid)
                } else if coverage == nil && samples.allSatisfy({ $0.report.isComplete }) {
                    Label(minimumGap == 0 ? "No overlaps at sampled positions" : "Gap met at sampled positions", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(style.valid)
                }
                if samples.count > AssemblyInterference.travelSampleCount {
                    DisclosureGroup("Sampled Positions") { travelRows(samples, kind: kind, signed: signed) }.font(.caption)
                } else {
                    travelRows(samples, kind: kind, signed: signed)
                }
                if samples.count < AssemblyInterference.travelSampleCount || samples.contains(where: { !$0.report.isComplete }) {
                    Text("Travel check incomplete.").font(.caption).foregroundStyle(style.count)
                }
            }
        } else if document.isWorking {
            ProgressView("Checking travel…").controlSize(.small)
        }
    }

    private func travelPosition(_ value: Double, kind: AssemblyJoint.Kind, signed: Bool) -> String {
        let position = signed ? signedAngle(value) : amount(value, kind: kind)
        guard kind == .helical, let request = travelRequest,
              let joint = request.layout.joints.first(where: { $0.id == request.joint }) else { return position }
        return position + " · " + amount(joint.axialOffset(at: value), kind: .slider)
    }

    private func travelRows(_ samples: [AssemblyInterference.Sample], kind: AssemblyJoint.Kind, signed: Bool) -> some View {
        ForEach(Array(samples.enumerated()), id: \.offset) { index, sample in
            let position = travelPosition(sample.value, kind: kind, signed: signed)
            LabeledContent(position) {
                Label(overlapTitle(sample.report), systemImage: overlapIcon(sample.report))
                    .foregroundStyle(overlapColor(sample.report))
            }.font(.caption).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            issueDisclosure("Unverified at \(position)", sample.report.issues)
            if sample.report.hasViolation {
                DisclosureGroup("Body pairs") { overlapSummary(sample.report) }.font(.caption)
            }
            if sample.toNext == .unresolved, index + 1 < samples.count {
                let next = travelPosition(samples[index + 1].value, kind: kind, signed: signed)
                Text("Unresolved from \(position) to \(next)").font(.caption).foregroundStyle(style.count)
            }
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
        if !report.shortfalls.isEmpty {
            let gaps = "\(report.shortfalls.count) below minimum"
            return report.overlaps.isEmpty ? gaps : "\(report.overlaps.count) overlap · " + gaps
        }
        if report.overlaps.isEmpty { return report.isComplete ? "No overlaps" : "Overlap check incomplete" }
        let count = report.overlaps.count
        return "\(count) \(count == 1 ? "overlap" : "overlaps")"
    }

    private func overlapIcon(_ report: AssemblyInterference.Report) -> String {
        report.isComplete && !report.hasViolation ? "checkmark.circle" : "exclamationmark.triangle"
    }

    private func overlapColor(_ report: AssemblyInterference.Report) -> Color {
        report.hasViolation ? style.invalid : (report.isComplete ? style.valid : style.count)
    }

    private func volume(_ cubicMillimeters: Double) -> String {
        let scale = unit.multiplier
        let formatted = Dimensions.formatMeasurement(cubicMillimeters / (scale * scale * scale), fractionDigits: 4)
        return "\(formatted) \(unit.rawValue)³"
    }

    private func amount(_ value: Double, kind: AssemblyJoint.Kind) -> String {
        kind.isAngular ? Dimensions.formatAngle(value) + "°" : Dimensions.format(value, unit: unit) + " " + unit.rawValue
    }

    private func signedAngle(_ value: Double) -> String { (value > 0 ? "+" : "") + amount(value, kind: .hinge) }

    private func axisText(for id: CADID) -> String? {
        guard let axis = document.assemblyMotionAxis(for: id) else { return nil }
        return [axis.x, axis.y, axis.z].map { Dimensions.formatMeasurement($0, fractionDigits: 4, grouped: false) }
            .joined(separator: ", ")
    }

    private func kindTitle(_ kind: AssemblyJoint.Kind) -> String { kind == .gearMesh ? "Gear Mesh" : kind == .pinSlot ? "Pin-Slot" : kind.rawValue.capitalized }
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

    private func hasFaceChoice(on body: CADID) -> Bool {
        guard let version = document.part.active[body], let mesh = document.part.versions[version]?.scene.mesh else { return false }
        return mesh.planarFaceKeys.contains { mesh.faceReferences[$0]?.isProvenanceKey == true }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func diagnosticBanner(for id: CADID) -> some View {
        Group {
            if let message = document.assemblyMotionDiagnostics[id] {
                Label(message, systemImage: "exclamationmark.link")
                    .font(.caption).foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func draftBinding<Value>(_ draft: JointDraft, _ path: WritableKeyPath<JointDraft, Value>) -> Binding<Value> {
        Binding(get: { (drafts.first { $0.id == draft.id } ?? draft)[keyPath: path] },
                set: { value in update(draft.id) { $0[keyPath: path] = value } })
    }

    private func driveBinding<Value>(_ draft: DriveDraft, _ path: WritableKeyPath<DriveDraft, Value>) -> Binding<Value> {
        Binding(get: { (driveDrafts.first { $0.id == draft.id } ?? draft)[keyPath: path] },
                set: { value in updateDrive(draft.id) { $0[keyPath: path] = value } })
    }

    private func adoptPickedFace(_ key: String, body: CADID, side: Side, joint: CADID) {
        guard let draft = drafts.first(where: { $0.id == joint }) else { return }
        guard side == .parent || !driveBodyIDs.contains(body) else {
            document.report(SketchError.invalid("The moving body already belongs to a screw drive."))
            return
        }
        let other = draft.anchor(for: side == .parent ? .child : .parent).bodyID
        guard body != other, faceChoices(on: body).contains(where: { $0.key == key }) else {
            document.report(SketchError.invalid("Choose a persistent planar face on a different body."))
            return
        }
        var replacement = AnchorDraft(body: body)
        replacement.faceKey = key
        update(joint) { $0.setAnchor(replacement, for: side) }
    }

    private func addJoint(_ kind: AssemblyJoint.Kind, smart: Bool = false) {
        let bodies = eligibleBodies
        guard canAddPlanarJoint, hasJointCapacity else { return }
        let movingOptions = bodies.filter { !driveBodyIDs.contains($0.id) }
        let selectedBody = document.selectedBody.flatMap { selected in movingOptions.first { $0.id == selected }?.id }
        let moving = selectedBody ?? (bodies.count == 2 ? movingOptions.last?.id : nil)
        let fixed = bodies.count == 2 ? bodies.first { $0.id != moving }?.id : nil
        let name = Self.availableName(smart ? "Smart Joint" : kindTitle(kind), used: drafts.map(\.name) + driveDrafts.map(\.name))
        var draft = JointDraft(name: name, kind: kind, fixed: fixed, moving: moving, unit: unit)
        draft.suggestKind = smart
        drafts.append(draft)
        selectedID = draft.id
        invalidatePreview()
    }

    private func availableDrivePairs(excluding driveID: CADID? = nil) -> [ScrewDrive.Pair] {
        guard document.featureInsertion == nil else { return [] }
        let claimed = driveDrafts.filter { $0.id != driveID }.flatMap { [$0.shaft?.bodyID, $0.nut?.bodyID].compactMap { $0 } }
            + drafts.compactMap(\.child.bodyID)
        return document.screwDrivePairs(excluding: Set(claimed))
    }

    private func addDrive() {
        let pairs = availableDrivePairs()
        guard hasJointCapacity, !pairs.isEmpty else { return }
        let selection = document.selectedBody ?? document.selectedRecord?.outputs.first?.bodyId
        let matching = pairs.filter { $0.shaft.bodyID == selection || $0.nut.bodyID == selection }
        let pair = matching.count == 1 ? matching.first : (pairs.count == 1 ? pairs.first : nil)
        let name = Self.availableName("Screw Drive", used: drafts.map(\.name) + driveDrafts.map(\.name))
        let draft = DriveDraft(name: name, pair: pair, unit: unit)
        driveDrafts.append(draft)
        selectedID = draft.id
        invalidatePreview()
    }

    private static func availableName(_ title: String, used: [String]) -> String {
        let names = Set(used)
        var suffix = 1
        while names.contains("\(title) \(suffix)") { suffix += 1 }
        return "\(title) \(suffix)"
    }

    private func removeJoint(_ id: CADID) {
        guard let index = jointIDs.firstIndex(of: id) else { return }
        drafts.removeAll { $0.id == id }
        driveDrafts.removeAll { $0.id == id }
        let remaining = jointIDs
        selectedID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)]
        invalidatePreview()
    }

    /// State is written back when this returns. Preview only after that, or the previous draft is solved.
    private func update<Item: Identifiable & Equatable>(_ id: CADID, in list: inout [Item],
                                                        change: (inout Item) -> Void) -> Bool where Item.ID == CADID {
        guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
        var item = list[index]
        change(&item)
        guard item != list[index] else { return false }
        list[index] = item
        return true
    }

    private func update(_ id: CADID, livePreview: Bool = false, change: (inout JointDraft) -> Void) {
        if update(id, in: &drafts, change: change) { updatePreview(livePreview: livePreview) }
    }

    private func updateDrive(_ id: CADID, livePreview: Bool = false, change: (inout DriveDraft) -> Void) {
        if update(id, in: &driveDrafts, change: change) { updatePreview(livePreview: livePreview) }
    }

    private func updatePreview(livePreview: Bool) {
        if livePreview, let layout = try? draftConfiguration() {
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

private struct JointEdgePicker: View {
    let title: String
    let stock: EvaluatedBody
    let faceKey: String
    let geometry: GeometryService
    let selected: String?
    let select: (String?) -> Void
    @State private var choices: [AssemblyJoint.Anchor.ClockingChoice] = []
    @State private var message: String?

    var body: some View {
        let current = selected.map { stock.scene.mesh.preferredEdgeReference($0) }
        return VStack(alignment: .leading, spacing: 4) {
            Picker(title, selection: Binding(get: { current }, set: { select($0) })) {
                Text("Automatic").tag(nil as String?)
                if let current, !choices.contains(where: { $0.id == current }) {
                    Text(message == nil && choices.isEmpty ? "Saved edge" : "Unavailable edge")
                        .tag(Optional(current)).disabled(true)
                }
                ForEach(choices) { edge in
                    Text("Edge \(edge.ordinal) · \(directionLabel(edge.direction))").tag(Optional(edge.id))
                }
            }
            .help("Align this outer edge with the other face’s edge at zero. Directions use the original part coordinates.")
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .task {
            do {
                let anchor = try AssemblyJoint.Anchor(bodyID: stock.id, faceKey: faceKey)
                let result = try await anchor.clockingChoices(for: stock, using: geometry)
                try Task.checkCancellation()
                choices = result
                message = result.isEmpty ? "No usable outer edge. Choose another face." : nil
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private func directionLabel(_ direction: SIMD3<Double>) -> String {
        for (index, axis) in ["X", "Y", "Z"].enumerated() where abs(direction[index]) > 1 - 1e-10 {
            return (direction[index] > 0 ? "+" : "−") + axis
        }
        return String(format: "(%.2f, %.2f, %.2f)", direction.x, direction.y, direction.z)
    }
}

private struct JointSuggestions: View {
    let part: PartEvaluation
    let geometry: GeometryService
    let parent, child: CADID
    let layout: AssemblyConfiguration
    let unit: LengthUnit
    let filter: AssemblyJoint.Kind?
    let hasFaces: Bool
    let choose: (AssemblyJoint.Suggestion) -> Void
    @State private var expanded = false
    @State private var choices: [AssemblyJoint.Suggestion] = []
    @State private var status: String?
    @CurrentWorkspaceStyle private var style

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(choices.indices, id: \.self) { index in
                        let fit = choices[index]
                        Button {
                            expanded = false
                            choose(fit)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: fit.parent.rim == nil ? "square.stack.3d.up" : "scope")
                                    .foregroundStyle(style.linear)
                                VStack(alignment: .leading, spacing: 3) {
                                    if filter == nil {
                                        Text(fit.kind == .hinge ? "Concentric hinge" : fit.kind == .fixed ? "Fixed face mate" : title(fit))
                                            .font(.caption.weight(.semibold)).foregroundStyle(style.linear)
                                    }
                                    if filter != nil || fit.kind == .hinge || fit.kind == .fixed {
                                        Text(title(fit)).font(.callout.weight(.medium))
                                    }
                                    Text(detail(fit)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            .padding(8).background(style.linear.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help("Preview these anchors. Apply to keep the joint.")
                    }
                }
            }.padding(.top, 4)
        } label: {
            Label("Suggested joints", systemImage: "sparkles").font(.callout.weight(.medium))
        }
        .onAppear { expanded = !hasFaces }
        .task(id: Request(layout: layout, expanded: expanded, filter: filter)) {
            guard expanded else { return }
            status = "Comparing circular rims and planes…"
            do {
                let result = try await AssemblyJoint.suggestions(parent: parent, child: child, in: part,
                                                                 using: geometry, configuration: layout)
                try Task.checkCancellation()
                choices = result.filter { item in
                    guard let filter else { return true }
                    if filter.usesPlanes { return item.kind == .fixed }
                    if filter == .concentric { return item.kind == .hinge || item.kind == .concentric }
                    if filter.isConstraint { return item.kind == filter }
                    return item.kind == .hinge || item.kind == .fixed
                }
                if choices.isEmpty {
                    switch filter {
                    case .gearMesh: status = "Select two native gears with matching modules."
                    case .concentric: status = "No compatible circular rims. Check diameters and select parallel end faces."
                    case .tangent: status = "Choose two outside circular rims with parallel, distinct axes."
                    case .fastener: status = "Choose a hole and a socket head screw with a matching shank."
                    default: status = "No opposing planes found. Pick the faces manually."
                    }
                } else { status = nil }
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }

    private struct Request: Equatable {
        let layout: AssemblyConfiguration
        let expanded: Bool
        let filter: AssemblyJoint.Kind?
    }

    private func length(_ value: Double) -> String {
        Dimensions.format(value, unit: unit) + " " + unit.rawValue
    }

    private func title(_ fit: AssemblyJoint.Suggestion) -> String {
        if fit.kind == .gearMesh { return "Gear Mesh" }
        if fit.kind == .concentric { return fit.parent.rim?.inner == true ? "Concentric bores" : "Concentric shafts" }
        if fit.kind == .tangent { return "External tangent" }
        if fit.kind == .fastener { return "Seat fastener" }
        if let shaft = fit.shaftRadius, let bore = fit.boreRadius {
            return "Ø\(length(2 * shaft)) shaft · Ø\(length(2 * bore)) bore"
        }
        return "Face \(fit.parentFace) ↔ Face \(fit.childFace)"
    }

    private func detail(_ fit: AssemblyJoint.Suggestion) -> String {
        if let pitch = fit.pitchDistance { return "\(length(pitch)) centers · Align teeth" }
        if fit.kind == .tangent || fit.kind == .concentric { return "Faces \(fit.parentFace), \(fit.childFace) · Move \(length(fit.travelMM))" }
        if let gap = fit.radialClearance {
            let offset = fit.parent.rim?.offsetMM ?? 0
            let point = fit.seatCenter.map { p in
                let xyz = [p.x, p.y, p.z].map { Dimensions.format($0, unit: unit) }.joined(separator: ", ")
                return "Seat (\(xyz)) \(unit.rawValue)"
            } ?? ""
            return "\(length(gap)) radial clearance · \(length(offset)) axial offset\n\(point) · Faces \(fit.parentFace), \(fit.childFace)"
        }
        return "Opposed planes · Centers \(length(fit.travelMM)) apart"
    }
}

private struct JointFreedomIndicator: View {
    let kind: AssemblyJoint.Kind
    @CurrentWorkspaceStyle private var style

    var body: some View {
        let free = kind.freedoms
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(free.isEmpty ? "Fully constrained" : "\(free.count) of 6 DOF free",
                      systemImage: free.isEmpty ? "lock.fill" : "move.3d")
                Spacer()
                HStack(spacing: 3) {
                    ForEach(0..<6, id: \.self) { index in
                        Capsule().fill(index < free.count ? style.linear : Color.secondary.opacity(0.25))
                            .frame(width: 9, height: 5)
                    }
                }.accessibilityHidden(true)
            }
            if !free.isEmpty {
                Text(free.joined(separator: "  ·  ")).foregroundStyle(style.linear)
            }
        }
        .font(.caption.weight(.medium)).padding(8)
        .background(style.linear.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .help("Local degrees of freedom relative to the parent. U and V lie in the fixed plane.")
    }
}
