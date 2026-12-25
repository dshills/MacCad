import MacCadCore
import MacCadSketch
import SwiftUI

struct InlineSolidDimension: Identifiable, Equatable {
    struct Scope: Equatable {
        let document: CADID, revision: UInt64, evaluation: UUID, feature: CADID?, body: CADID?, picks: UUID
    }

    enum Target: Hashable { case featureFormula, parameter(String) }

    let featureID: CADID, featureName: String, field: ModelInputError.Field, title: String
    let value: Double, kind: ParameterKind, formula: ParameterFormula?, scope: Scope
    // A circle swept from a sketch stores a radius, while the solid editor presents a diameter.
    var circleID: CADID? = nil
    var id: ModelInputError.Field { field }

    private static func gridFields(_ pattern: CutPattern?) -> [(ModelInputError.Field, String, Double)] {
        if case .rectangular(let grid) = pattern { return [(.gridAngle, "Grid Angle", grid.angle)] }
        return []
    }

    static func fields(of parameters: Feature.Parameters) -> [(ModelInputError.Field, String, Double)] {
        switch parameters {
        case .extrude(let p):
            guard p.extent == .distance else { return gridFields(p.pattern) }
            let depths: [(ModelInputError.Field, String, Double)] = p.reverseDistance.map {
                [(.amount, "Forward Depth", p.distance), (.reverseDistance, "Reverse Depth", $0)]
            } ?? [(.amount, "Depth", p.distance)]
            return depths + gridFields(p.pattern)
        case .sweep(let p): return p.wallThickness.map { [(.amount, "Wall Thickness", $0)] } ?? []
        case .revolve(let p):
            var fields: [(ModelInputError.Field, String, Double)] = [(.amount, ModelCommand.RevolveDirection(p).angleLabel, p.angle)]
            if let reverse = p.reverseAngle { fields.append((.reverseAngle, "Reverse Angle", reverse)) }
            if let thickness = p.thinWallThickness { fields.append((.thinWallThickness, "Wall Thickness", thickness)) }
            return fields + gridFields(p.pattern)
        case .shell(let p) where p.method?.isThickening == true:
            if let outward = p.outwardThickness { return [(.amount, "Inward Thickness", p.thickness), (.outwardThickness, "Outward Thickness", outward)] }
            return [(.amount, p.method == .thickenSymmetric ? "Total Thickness" : "Wall Thickness", p.thickness)]
        case .hole(let p):
            var fields: [(ModelInputError.Field, String, Double)] = p.preset == nil ? [(.diameter, "Diameter", p.diameter)] : []
            if p.preset == nil, case .counterbore(let d, let depth) = p.entrance {
                fields += [(.entranceDiameter, "Counterbore Diameter", d), (.entranceDepth, "Counterbore Depth", depth)]
            }
            if case .blind(let depth) = p.depth { fields.append((.blindDepth, "Blind Depth", depth)) }
            return fields + gridFields(p.pattern)
        case .fillet(let radius): return [(.amount, "Radius", radius)]
        case .pathPattern(let p):
            var fields: [(ModelInputError.Field, String, Double)] = [(.instances, "Instances", Double(p.count))]
            if let pitch = p.pitch { fields.append((.pathDistance, p.endPitch == nil ? "Pitch" : "Start Pitch", pitch)) }
            if let end = p.endPitch { fields.append((.pathEndPitch, "End Pitch", end)) }
            return fields
        case .repeatFeature(let p): return gridFields(p.cutPattern)
        case .bodyPattern(let p):
            guard let step = p.axialStep, case .circular(let circle) = p.pattern else { return gridFields(p.pattern) }
            return [(.instances, "Instances", Double(circle.count)), (.sweep, "Angle per Step", circle.sweep), (.axialStep, "Axial Step", step)]
        case .spurGear(let p):
            var fields: [(ModelInputError.Field, String, Double)] = [
                (.gearTeeth, "Teeth", Double(p.teeth)), (.gearModule, "Module", p.module), (.amount, "Face Width", p.faceWidth),
                p.rimThickness.map { (.gearRim, "Rim Thickness", $0) } ?? (.gearBore, "Bore Diameter", p.boreDiameter),
                (.gearThinning, "Tooth Thinning", p.toothThinning), (.gearPhase, "Phase", p.phase),
                (.gearPressure, "Pressure Angle", p.pressureAngleRadians)
            ]
            if !p.isInternal {
                fields.append((.gearProfileShift, "Profile Shift", p.profileShift))
                if let s = p.spokes {
                    fields += [(.gearSpokeCount, "Spokes", Double(s.count)), (.gearSpokeWidth, "Spoke Width", s.width),
                               (.gearSpokeInner, "Window Inner Diameter", s.innerDiameter), (.gearSpokeOuter, "Window Outer Diameter", s.outerDiameter),
                               (.gearSpokeRadius, "Corner Radius", s.cornerRadius), (.gearSpokeAngle, "Spoke Angle", s.angle)]
                }
                if let hub = p.hub {
                    fields += [(.gearHubDiameter, "Hub Diameter", hub.diameter), (.gearHubStart, "Start Extension", hub.start),
                               (.gearHubEnd, "End Extension", hub.end)]
                }
                if let key = p.keyway {
                    fields += [(.gearKeyWidth, "Keyway Width", key.width), (.gearKeyDepth, "Keyway Depth", key.depth),
                               (.gearKeyAngle, "Keyway Angle", key.angle)]
                }
            }
            return fields + [(.gearHelix, "Helix Angle", p.helixAngle)]
        case .gearRack(let p):
            return [(.gearTeeth, "Teeth", Double(p.teeth)), (.gearModule, "Module", p.module),
                    (.amount, "Face Width", p.faceWidth), (.rackBase, "Base Thickness", p.baseThickness),
                    (.gearThinning, "Tooth Thinning", p.toothThinning), (.rackTravel, "Travel", p.travel),
                    (.gearPressure, "Pressure Angle", p.pressureAngleRadians),
                    (.rackLeftExtension, "Left Extension", p.leftExtension),
                    (.rackRightExtension, "Right Extension", p.rightExtension), (.gearHelix, "Helix Angle", p.helixAngle)]
        case .helicalCoil(let p):
            var fields: [(ModelInputError.Field, String, Double)] = [(.coilDiameter, p.endMeanDiameter == nil ? "Mean Diameter" : "Start Mean Diameter", p.meanDiameter)]
            if let end = p.endMeanDiameter { fields.append((.coilEndDiameter, "End Mean Diameter", end)) }
            fields.append((.coilWire, ModelCommand.CoilSection(p).sizeLabel, p.wireDiameter))
            if let thickness = p.stripThickness { fields.append((.coilStripThickness, "Strip Thickness", thickness)) }
            if let wall = p.wallThickness { fields.append((.coilWall, "Wall Thickness", wall)) }
            fields.append((.coilPitch, p.endPitch == nil ? "Pitch" : "Start Pitch", p.pitch))
            if let end = p.endPitch { fields.append((.coilEndPitch, "End Pitch", end)) }
            return fields + [(.coilTurns, "Turns", p.turns), (.coilPhase, "Phase", p.phase)]
        case .cornerFillet(let p):
            return [(.amount, "Corner Radius", p.radius)] + p.arms.enumerated().flatMap { i, arm in
                [(.cornerRadius(i), "Edge \(i + 1) Radius", arm.radius), (.cornerSetback(i), "Edge \(i + 1) Setback", arm.setback)]
            }
        case .variableFillet(let p):
            var fields: [(ModelInputError.Field, String, Double)] = [(.amount, "Start Radius", p.startRadius)]
            for (index, station) in p.stations.enumerated() {
                let single = p.stations.count == 1
                fields += [(.filletRadius(at: index), single ? "Middle Radius" : "Radius \(index + 1)", station.radius),
                           (.filletPercent(at: index), single ? "Position (%)" : "Position \(index + 1) (%)", station.percent)]
            }
            return fields + [(.filletEndRadius, "End Radius", p.endRadius)]
        case .chamfer(let distance): return [(.amount, "Distance", distance)]
        case .twoDistanceChamfer(let p): return [(.amount, "Distance", p.distance), (.otherChamferDistance, "Second Distance", p.otherDistance)]
        case .distanceAngleChamfer(let p): return [(.amount, "Distance", p.distance), (.chamferAngle, "Angle", p.angle)]
        default: return []
        }
    }

    func label(in unit: LengthUnit) -> String {
        switch kind {
        case .angle: "\(Dimensions.formatAngle(value))°"
        case .length: "\(Dimensions.format(value, unit: unit)) \(unit.rawValue)"
        case .number: ModelCommand.numberText(value)
        }
    }
}

struct InlineSolidDimensionDraft {
    let id = UUID()
    let dimension: InlineSolidDimension
    let referencedParameters: [String], editableParameters: [DocumentParameter], usage: [String: ParameterUsage]
    let defaultText: String, displayUnit: LengthUnit
    private(set) var target: InlineSolidDimension.Target?, text = "", initialText = ""
    var ruler: FaceDepthRuler?
    private(set) var snapped: FaceDepthRuler.Stop?

    mutating func align(to stop: FaceDepthRuler.Stop) {
        guard target == .featureFormula, ruler != nil else { return }
        snapped = stop
        let amount = (stop.depth / displayUnit.multiplier).formatted(.number.grouping(.never).precision(.fractionLength(0...10)))
        text = "\(amount) \(displayUnit.rawValue)"
    }

    init(dimension: InlineSolidDimension, manifest: PartManifest) throws {
        self.dimension = dimension
        displayUnit = manifest.displayLengthUnit
        let names = try dimension.formula?.references() ?? []
        referencedParameters = names.sorted()
        editableParameters = try (manifest.parameters ?? []).filter {
            guard names.contains($0.name), !manifest.isParameterLocked($0.name) else { return false }
            return try $0.formula.references().isEmpty
        }
        usage = names.isEmpty ? [:] : try manifest.parameterUsage()
        defaultText = dimension.formula?.localized() ?? {
            switch dimension.kind {
            case .length: manifest.displayLengthUnit.formatEditableLength(dimension.value)
            case .angle: Dimensions.formatAngle(dimension.value)
            case .number: ModelCommand.numberText(dimension.value)
            }
        }()
        if names.isEmpty { setTarget(.featureFormula) }
    }

    var parameter: DocumentParameter? {
        guard case .parameter(let name) = target else { return nil }
        return editableParameters.first { $0.name == name }
    }

    var hasChanges: Bool {
        target != nil && text != initialText && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // Nudge literals only. Never replace a formula or a shared parameter with its evaluated value.
    var lengthStep: Double { displayUnit == .inch ? 1.0 / 16 * displayUnit.multiplier : 1 }

    func nudgedLength(increasing: Bool) -> String? {
        let unit = dimension.formula?.lengthUnit ?? displayUnit
        guard target == .featureFormula, dimension.kind == .length,
              Dimensions.isDimensionLiteral(text, kind: .length, unit: unit),
              let current = try? Dimensions.length(text, unit: unit) else { return nil }
        let next = current + (increasing ? lengthStep : -lengthStep)
        return displayUnit.formatEditableLength(next)
    }

    mutating func setTarget(_ target: InlineSolidDimension.Target?) {
        if case .parameter(let name) = target, !editableParameters.contains(where: { $0.name == name }) { return }
        self.target = target
        snapped = nil
        initialText = target == nil ? "" : parameter?.formula.localized() ?? defaultText
        text = initialText
    }

    mutating func setText(_ text: String) { if target != nil { self.text = text; snapped = nil } }

    func package(from source: PartPackage) throws -> PartPackage {
        guard hasChanges, let target else { throw ModelInputError("Enter a changed expression to preview.") }
        var package = source
        switch target {
        case .featureFormula:
            guard let index = package.manifest.features.firstIndex(where: { $0.id == dimension.featureID }) else {
                throw ModelInputError("The selected feature is no longer available.")
            }
            let formula = try ParameterFormula(text, unit: dimension.formula?.lengthUnit ?? displayUnit)
            if let id = dimension.circleID {
                guard case .sketch(var sketch) = package.manifest.features[index].parameters,
                      let entity = sketch.entities.firstIndex(where: { $0.id == id }),
                      case .circle(let center, _) = sketch.entities[entity].curve,
                      try formula.references().isEmpty else {
                    throw ModelInputError("Use a literal diameter or edit the sketch to link a parameter.")
                }
                let radius = try formula.evaluate(as: .length, parameters: [:], namesByID: [:]) / 2
                guard radius > 0, radius.isFinite else { throw ModelInputError("Enter a positive diameter.") }
                sketch.entities[entity].curve = .circle(center: center, radius: radius)
                if let constraint = sketch.constraints.firstIndex(where: { $0.kind == .radius && $0.refs.first?.entityId == id }) {
                    sketch.constraints[constraint].value = .scalar(radius)
                }
                package.manifest.features[index].parameters = .sketch(sketch)
                return package
            }
            var expressions = package.manifest.features[index].expressions.filter { $0.field != dimension.field }
            expressions.append(.init(field: dimension.field, formula: formula))
            package.manifest.features[index].expressions = expressions
        case .parameter:
            guard let parameter else { throw ModelInputError("Choose an editable parameter.") }
            let formula = try ParameterFormula(text, unit: parameter.formula.lengthUnit)
            package.manifest.setParameters((package.manifest.parameters ?? []).map {
                $0.name == parameter.name ? DocumentParameter(name: $0.name, kind: $0.kind, formula: formula) : $0
            })
        }
        return package
    }

    func rebuiltValue(in result: PartEvaluation) -> Double? {
        if let id = dimension.circleID {
            guard let entity = result.sketches[dimension.featureID]?.solution.sketch.entities.first(where: { $0.id == id }),
                  case .circle(_, let radius) = entity.curve else { return nil }
            return 2 * radius
        }
        guard let updated = result.package.manifest.features.first(where: { $0.id == dimension.featureID }) else { return nil }
        return InlineSolidDimension.fields(of: updated.parameters).first(where: { $0.0 == dimension.field })?.2
    }

    func validate(_ proposed: PartHistory.Candidate, against current: PartEvaluation) throws {
        if let problem = proposed.downstreamProblems.first(where: \.isFailure) {
            throw ModelInputError("\(problem.name): \(problem.message)")
        }
        let result = proposed.result
        guard result.states[dimension.featureID] == .valid,
              let value = rebuiltValue(in: result) else {
            throw ModelInputError("The selected dimension did not rebuild.")
        }
        let tolerance = 8 * max(1, abs(dimension.value), abs(value)).ulp
        if let ruler, let snapped { try ruler.validate(snapped, in: result) }
        guard abs(value - dimension.value) > tolerance else { throw ModelInputError("The expression leaves this dimension unchanged.") }
        // Keep the original proof of the intermediate feature as well as
        // verifying all changed final solids, including dependent outputs.
        func valid(_ body: EvaluatedBody?) -> Bool {
            guard let properties = body?.scene.properties else { return false }
            return properties.solidCount == 1 && properties.volume.isFinite && properties.volume > 0
                && (0..<3).allSatisfy { properties.minimum[$0].isFinite && properties.maximum[$0].isFinite }
        }
        if dimension.circleID == nil {
            guard let feature = result.package.manifest.features.first(where: { $0.id == dimension.featureID }),
                  !feature.outputs.isEmpty, feature.outputs.allSatisfy({ valid(result.versions[BodyVersion($0.bodyId, feature.id)]) })
            else { throw ModelInputError("The driving feature no longer produces valid solids.") }
        }
        guard Set(current.active.keys) == Set(result.active.keys),
              current.active.keys.allSatisfy({ id in
                  guard let version = result.active[id], let body = result.versions[version] else { return false }
                  if let old = current.active[id], current.versions[old]?.scene.solid === body.scene.solid { return true }
                  return valid(body)
              }) else {
            throw ModelInputError("The selected dimension changes which solids are available. Use Edit Feature to review the full operation.")
        }
        let old = current.assembly, new = result.assembly
        for (before, after) in [(old.diagnostics, new.diagnostics), (old.fittedDiagnostics, new.fittedDiagnostics),
                                (old.screwDriveDiagnostics, new.screwDriveDiagnostics)] {
            if let issue = after.first(where: { before[$0.key] != $0.value })?.value { throw ModelInputError(issue) }
        }
    }
}

struct InlineSolidDimensionReadout: View {
    @ObservedObject var document: SceneDocument
    let dimensions: [InlineSolidDimension]
    let style: WorkspaceStyle

    var body: some View {
        if let feature = dimensions.first {
            VStack(alignment: .leading, spacing: 5) {
                Text(feature.featureName).font(.caption.weight(.semibold)).lineLimit(1)
                if dimensions.count > 6 {
                    ScrollView { dimensionButtons }.frame(maxHeight: 170).fixedSize(horizontal: true, vertical: false)
                } else { dimensionButtons }
            }
            .controlSize(.small)
            .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var dimensionButtons: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(dimensions) { dimension in
                Button { document.beginInlineSolidDimension(dimension) } label: {
                    HStack(spacing: 6) {
                        Text(dimension.title).foregroundStyle(.secondary)
                        Text(dimension.label(in: document.unit)).monospacedDigit()
                        Image(systemName: dimension.formula == nil ? "pencil" : "function").foregroundStyle(style.linear)
                    }.font(.caption)
                }
                .help("Edit the driving \(dimension.title.lowercased()) of \(dimension.featureName)")
                .accessibilityLabel("Edit \(dimension.title.lowercased()), \(dimension.label(in: document.unit))")
            }
        }
    }
}

struct InlineSolidDimensionEditor: View {
    @ObservedObject var document: SceneDocument
    let draft: InlineSolidDimensionDraft
    let style: WorkspaceStyle
    @FocusState private var expressionFocused: Bool
    @State private var showsUses = false
    @State private var live = true
    @State private var pendingText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(draft.dimension.title).font(.headline)
                Spacer()
                Text(draft.dimension.label(in: document.unit)).monospacedDigit().foregroundStyle(style.linear)
            }
            Text(draft.dimension.featureName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if let formula = draft.dimension.formula, !draft.referencedParameters.isEmpty {
                Text(formula.localized()).font(.system(.caption, design: .monospaced)).lineLimit(2)
                targetPicker
                if draft.referencedParameters.count > draft.editableParameters.count {
                    Text("Edit locked or derived inputs in Parameters.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if draft.target != nil {
                HStack {
                    expressionInput
                    if let less = draft.nudgedLength(increasing: false), let more = draft.nudgedLength(increasing: true) {
                        let step = draft.displayUnit.formatEditableLength(draft.lengthStep)
                        Button { update(less) } label: { Image(systemName: "minus").frame(width: 16, height: 18) }
                            .accessibilityLabel("Decrease by " + step).help("Decrease by " + step)
                        Button { update(more) } label: { Image(systemName: "plus").frame(width: 16, height: 18) }
                            .accessibilityLabel("Increase by " + step).help("Increase by " + step)
                    }
                }
                if let ruler = draft.ruler, !ruler.stops.isEmpty {
                    Menu {
                        ForEach(ruler.stops, id: \.depth) { stop in
                            Button("\(stop.name)  ·  \(draft.displayUnit.formatEditableLength(stop.depth))") {
                                document.snapInlineDimension(to: stop)
                                pendingText = live ? document.inlineSolidDimensionDraft?.text : nil
                            }
                        }
                    } label: {
                        Label(draft.snapped?.name ?? "Align to parallel face", systemImage: "align.vertical.center")
                            .lineLimit(1)
                    }
                    .help("Set this depth flush with a nearby plane once. Hold Option while dragging for free movement.")
                }
                Toggle("Live preview", isOn: $live).toggleStyle(.switch)
                    .onChange(of: live) { _, on in pendingText = on ? draft.text : nil }
            }
            if let parameter = draft.parameter, let usage = draft.usage[parameter.name] { affectedItems(usage) }
            if let message = !document.inlineSolidDimensionIsCurrent
                ? "The selection changed. Close this editor to choose another dimension." : document.error {
                ErrorBanner(message: message, tint: style.invalid).font(.caption)
            }
            if document.preview != nil {
                if document.canApplyInlineSolidDimension, let result = document.preview?.result {
                    InlineRebuildSummary(document: document, draft: draft, result: result)
                }
                ReviewGeometryPicker(title: "Show geometry", document: document)
            }
            if document.isPreviewing {
                Label("Checking native geometry…", systemImage: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
            } else if document.preview != nil && !document.canApplyInlineSolidDimension {
                Label("Previous preview", systemImage: "eye").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Preview", action: previewNow).disabled(!document.canPreviewInlineSolidDimension)
                Button("Apply", action: document.applyInlineSolidDimension).buttonStyle(.borderedProminent)
                    .disabled(!document.canApplyInlineSolidDimension)
            }
            Button("Edit Feature Details…", action: document.openInlineDimensionFeatureDetails)
                .buttonStyle(.link).font(.caption).disabled(!document.inlineSolidDimensionIsCurrent)
        }
        .controlSize(.small).padding(12).frame(width: 306)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .defaultFocus($expressionFocused, draft.target != nil)
        .onChange(of: draft.target) { _, target in pendingText = nil; expressionFocused = target != nil }
        .task(id: pendingText) {
            guard let pendingText else { return }
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, live, document.inlineSolidDimensionDraft?.id == draft.id,
                  document.inlineSolidDimensionDraft?.text == pendingText, !document.canApplyInlineSolidDimension else { return }
            previewNow()
        }
    }

    private func update(_ text: String) {
        document.setInlineDimensionText(text)
        pendingText = live ? text : nil
    }

    private func previewNow() {
        pendingText = nil
        document.previewInlineSolidDimension()
    }

    private var targetPicker: some View {
        Picker("Change", selection: Binding(get: { draft.target }, set: { @MainActor in document.setInlineDimensionTarget($0) })) {
            Text("Choose what to edit").tag(nil as InlineSolidDimension.Target?)
            Text("Feature formula").tag(InlineSolidDimension.Target.featureFormula as InlineSolidDimension.Target?)
            ForEach(draft.editableParameters) { p in
                Text("Parameter · \(p.name)").tag(InlineSolidDimension.Target.parameter(p.name) as InlineSolidDimension.Target?)
            }
        }
    }

    private var expressionInput: some View {
        let kind = draft.parameter?.kind ?? draft.dimension.kind
        let unit = draft.parameter?.formula.lengthUnit ?? draft.dimension.formula?.lengthUnit ?? draft.displayUnit
        let title = switch kind { case .length: "Expression (\(unit.rawValue))"; case .angle: "Expression (degrees)"; case .number: "Expression" }
        return TextField(title, text: Binding(get: { draft.text }, set: { @MainActor in update($0) }))
            .textFieldStyle(.roundedBorder).focused($expressionFocused).accessibilityLabel(title)
            .onSubmit(previewNow)
    }

    private func affectedItems(_ usage: ParameterUsage) -> some View {
        let count = usage.parameters.count + usage.features.count + usage.drawings.count + usage.flexibleComponents.count
        return DisclosureGroup("Affects \(count) model items", isExpanded: $showsUses) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(usage.parameters, id: \.self) { Label($0, systemImage: "function") }
                    ForEach(usage.features) { Label($0.name, systemImage: $0.isLinked ? "link" : "arrow.turn.down.right") }
                    ForEach(usage.drawings) { Label($0.name, systemImage: "doc") }
                    ForEach(usage.flexibleComponents, id: \.self) { Label($0, systemImage: "waveform.path") }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: min(110, CGFloat(count) * 18))
        }.font(.caption).foregroundStyle(.secondary)
    }
}

private struct InlineRebuildSummary: View {
    @ObservedObject var document: SceneDocument
    let draft: InlineSolidDimensionDraft
    let result: PartEvaluation
    @State private var expanded = false

    private var changes: [String] {
        let before = document.part
        var names: [String] = []
        for f in result.package.manifest.features where f.id != draft.dimension.featureID && result.states[f.id] == .valid {
            if f.outputs.contains(where: { output in
                let v = BodyVersion(output.bodyId, f.id)
                guard let next = result.versions[v] else { return false }
                return next.scene.solid !== before.versions[v]?.scene.solid
            }) { names.append(f.name) }
        }
        for joint in result.package.manifest.assemblyJoints {
            let id = joint.child.bodyID
            let old = before.assembly.placements[id], new = result.assembly.placements[id]
            if old?.translation != new?.translation || old?.rotation.vector != new?.rotation.vector { names.append(joint.name) }
        }
        return names
    }

    var body: some View {
        let affected = changes
        VStack(alignment: .leading, spacing: 7) {
            if let value = draft.rebuiltValue(in: result), draft.dimension.kind == .length {
                Label("\(draft.dimension.label(in: document.unit)) → \(Dimensions.format(value, unit: document.unit)) \(document.unit.rawValue)",
                      systemImage: "checkmark.circle.fill").monospacedDigit()
            }
            if !affected.isEmpty {
                DisclosureGroup("Rebuilt with this edit (\(affected.count))", isExpanded: $expanded) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(affected.indices, id: \.self) { i in
                                Label(affected[i], systemImage: "arrow.turn.down.right")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: min(88, CGFloat(affected.count) * 21))
                }
            }
            if document.reviewView == .proposed, document.supportsInlineOverlay, document.blueprintSplit == nil,
               document.viewportSection == nil {
                Toggle(isOn: $document.comparesInlineGeometry) {
                    Label("Overlay original", systemImage: "square.on.square").foregroundStyle(.orange)
                }.toggleStyle(.switch)
            }
        }.font(.caption)
    }
}
