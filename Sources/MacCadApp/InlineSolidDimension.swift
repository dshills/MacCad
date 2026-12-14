import MacCadCore
import MacCadSketch
import SwiftUI

struct InlineSolidDimension: Identifiable, Equatable {
    struct Scope: Equatable {
        let document: CADID
        let revision: UInt64
        let evaluation: UUID
        let feature: CADID?
        let body: CADID?
        let picks: UUID
    }

    enum Target: Hashable { case featureFormula, parameter(String) }

    let featureID: CADID
    let featureName: String
    let field: ModelInputError.Field
    let title: String
    let value: Double
    let kind: ParameterKind
    let formula: ParameterFormula?
    let scope: Scope
    var id: ModelInputError.Field { field }

    private static func gridFields(_ pattern: CutPattern?) -> [(ModelInputError.Field, String, Double)] {
        guard case .rectangular(let grid) = pattern else { return [] }
        return [(.gridAngle, "Grid Angle", grid.angle)]
    }

    static func fields(of parameters: Feature.Parameters) -> [(ModelInputError.Field, String, Double)] {
        switch parameters {
        case .extrude(let p):
            guard p.extent == .distance else { return gridFields(p.pattern) }
            if let reverse = p.reverseDistance {
                return [(.amount, "Forward Depth", p.distance), (.reverseDistance, "Reverse Depth", reverse)] + gridFields(p.pattern)
            }
            return [(.amount, "Depth", p.distance)] + gridFields(p.pattern)
        case .sweep(let p):
            guard let thickness = p.wallThickness else { return [] }
            return [(.amount, "Wall Thickness", thickness)]
        case .revolve(let p):
            var fields: [(ModelInputError.Field, String, Double)] = [(.amount, ModelCommand.RevolveDirection(p).angleLabel, p.angle)]
            if let reverse = p.reverseAngle { fields.append((.reverseAngle, "Reverse Angle", reverse)) }
            if let thickness = p.thinWallThickness { fields.append((.thinWallThickness, "Wall Thickness", thickness)) }
            return fields + gridFields(p.pattern)
        case .shell(let p) where p.method?.isThickening == true:
            if let outward = p.outwardThickness {
                return [(.amount, "Inward Thickness", p.thickness), (.outwardThickness, "Outward Thickness", outward)]
            }
            return [(.amount, p.method == .thickenSymmetric ? "Total Thickness" : "Wall Thickness", p.thickness)]
        case .hole(let p):
            var fields: [(ModelInputError.Field, String, Double)] = p.preset == nil ? [(.diameter, "Diameter", p.diameter)] : []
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
            return [(.instances, "Instances", Double(circle.count)), (.sweep, "Angle per Step", circle.sweep),
                    (.axialStep, "Axial Step", step)]
        case .spurGear(let p):
            let radial: (ModelInputError.Field, String, Double) = if let rim = p.rimThickness {
                (.gearRim, "Rim Thickness", rim)
            } else {
                (.gearBore, "Bore Diameter", p.boreDiameter)
            }
            var fields: [(ModelInputError.Field, String, Double)] = [
                (.gearTeeth, "Teeth", Double(p.teeth)), (.gearModule, "Module", p.module),
                (.amount, "Face Width", p.faceWidth), radial,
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
            fields.append((.gearHelix, "Helix Angle", p.helixAngle))
            return fields
        case .gearRack(let p):
            return [(.gearTeeth, "Teeth", Double(p.teeth)), (.gearModule, "Module", p.module),
                    (.amount, "Face Width", p.faceWidth), (.rackBase, "Base Thickness", p.baseThickness),
                    (.gearThinning, "Tooth Thinning", p.toothThinning), (.rackTravel, "Travel", p.travel),
                    (.gearPressure, "Pressure Angle", p.pressureAngleRadians),
                    (.rackLeftExtension, "Left Extension", p.leftExtension),
                    (.rackRightExtension, "Right Extension", p.rightExtension),
                    (.gearHelix, "Helix Angle", p.helixAngle)]
        case .helicalCoil(let p):
            var fields: [(ModelInputError.Field, String, Double)] = [
                (.coilDiameter, p.endMeanDiameter == nil ? "Mean Diameter" : "Start Mean Diameter", p.meanDiameter)
            ]
            if let end = p.endMeanDiameter { fields.append((.coilEndDiameter, "End Mean Diameter", end)) }
            fields.append((.coilWire, ModelCommand.CoilSection(p).sizeLabel, p.wireDiameter))
            if let thickness = p.stripThickness { fields.append((.coilStripThickness, "Strip Thickness", thickness)) }
            if let wall = p.wallThickness { fields.append((.coilWall, "Wall Thickness", wall)) }
            fields.append((.coilPitch, p.endPitch == nil ? "Pitch" : "Start Pitch", p.pitch))
            if let end = p.endPitch { fields.append((.coilEndPitch, "End Pitch", end)) }
            fields += [(.coilTurns, "Turns", p.turns), (.coilPhase, "Phase", p.phase)]
            return fields
        case .variableFillet(let p):
            var fields: [(ModelInputError.Field, String, Double)] = [(.amount, "Start Radius", p.startRadius)]
            for (index, station) in p.stations.enumerated() {
                let single = p.stations.count == 1
                fields.append((.filletRadius(at: index), single ? "Middle Radius" : "Radius \(index + 1)", station.radius))
                fields.append((.filletPercent(at: index), single ? "Position (%)" : "Position \(index + 1) (%)", station.percent))
            }
            fields.append((.filletEndRadius, "End Radius", p.endRadius))
            return fields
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
    let referencedParameters: [String]
    let editableParameters: [DocumentParameter]
    let usage: [String: ParameterUsage]
    let defaultText: String
    let displayUnit: LengthUnit
    private(set) var target: InlineSolidDimension.Target?
    private(set) var text = ""
    private(set) var initialText = ""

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

    mutating func setTarget(_ target: InlineSolidDimension.Target?) {
        if case .parameter(let name) = target, !editableParameters.contains(where: { $0.name == name }) { return }
        self.target = target
        initialText = target == nil ? "" : parameter?.formula.localized() ?? defaultText
        text = initialText
    }

    mutating func setText(_ text: String) { if target != nil { self.text = text } }

    func package(from source: PartPackage) throws -> PartPackage {
        guard hasChanges, let target else { throw ModelInputError("Enter a changed expression to preview.") }
        var package = source
        switch target {
        case .featureFormula:
            guard let index = package.manifest.features.firstIndex(where: { $0.id == dimension.featureID }) else {
                throw ModelInputError("The selected feature is no longer available.")
            }
            let formula = try ParameterFormula(text, unit: dimension.formula?.lengthUnit ?? displayUnit)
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

    func validate(_ proposed: PartHistory.Candidate, against current: PartEvaluation) throws {
        if let problem = proposed.downstreamProblems.first(where: \.isFailure) {
            throw ModelInputError("\(problem.name): \(problem.message)")
        }
        let result = proposed.result
        guard result.states[dimension.featureID] == .valid,
              let updated = result.package.manifest.features.first(where: { $0.id == dimension.featureID }),
              let value = InlineSolidDimension.fields(of: updated.parameters).first(where: { $0.0 == dimension.field })?.2 else {
            throw ModelInputError("The selected dimension did not rebuild.")
        }
        let tolerance = 8 * max(1, abs(dimension.value), abs(value)).ulp
        guard abs(value - dimension.value) > tolerance else { throw ModelInputError("The expression leaves this dimension unchanged.") }
        guard Set(current.active.keys) == Set(result.active.keys),
              !updated.outputs.isEmpty, updated.outputs.allSatisfy({ output in
                  guard let body = result.versions[BodyVersion(output.bodyId, dimension.featureID)] else { return false }
                  let properties = body.scene.properties
                  return properties.solidCount == 1 && properties.volume.isFinite && properties.volume > 0
                      && (0..<3).allSatisfy { properties.minimum[$0].isFinite && properties.maximum[$0].isFinite }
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
            if draft.target != nil { expressionInput }
            if let parameter = draft.parameter, let usage = draft.usage[parameter.name] { affectedItems(usage) }
            if !document.inlineSolidDimensionIsCurrent {
                ErrorBanner(message: "The selection changed. Close this editor to choose another dimension.", tint: style.invalid)
                    .font(.caption)
            } else if let error = document.error {
                ErrorBanner(message: error, tint: style.invalid).font(.caption)
            }
            if document.preview != nil {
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
                Button("Preview") { document.previewInlineSolidDimension() }
                    .disabled(!document.canPreviewInlineSolidDimension)
                Button("Apply", action: document.applyInlineSolidDimension).buttonStyle(.borderedProminent)
                    .disabled(!document.canApplyInlineSolidDimension)
            }
            Button("Edit Feature Details…", action: document.openInlineDimensionFeatureDetails)
                .buttonStyle(.link).font(.caption).disabled(!document.inlineSolidDimensionIsCurrent)
        }
        .controlSize(.small)
        .padding(12).frame(width: 306)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .defaultFocus($expressionFocused, draft.target != nil)
        .onChange(of: draft.target) { _, target in expressionFocused = target != nil }
    }

    private var targetPicker: some View {
        Picker("Change", selection: Binding(get: { draft.target }, set: document.setInlineDimensionTarget)) {
            Text("Choose what to edit").tag(nil as InlineSolidDimension.Target?)
            Text("Feature formula").tag(InlineSolidDimension.Target.featureFormula as InlineSolidDimension.Target?)
            ForEach(draft.editableParameters) { parameter in
                Text("Parameter · \(parameter.name)").tag(InlineSolidDimension.Target.parameter(parameter.name) as InlineSolidDimension.Target?)
            }
        }
    }

    private var expressionInput: some View {
        let kind = draft.parameter?.kind ?? draft.dimension.kind
        let unit = draft.parameter?.formula.lengthUnit ?? draft.dimension.formula?.lengthUnit ?? draft.displayUnit
        let title = switch kind {
        case .length: "Expression (\(unit.rawValue))"
        case .angle: "Expression (degrees)"
        case .number: "Expression"
        }
        return TextField(title, text: Binding(get: { draft.text }, set: document.setInlineDimensionText))
            .textFieldStyle(.roundedBorder).focused($expressionFocused).accessibilityLabel(title)
            .onSubmit { document.previewInlineSolidDimension() }
    }

    private func affectedItems(_ usage: ParameterUsage) -> some View {
        let count = usage.parameters.count + usage.features.count + usage.drawings.count
        return DisclosureGroup("Affects \(count) model items", isExpanded: $showsUses) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(usage.parameters, id: \.self) { Label($0, systemImage: "function") }
                    ForEach(usage.features) { Label($0.name, systemImage: $0.isLinked ? "link" : "arrow.turn.down.right") }
                    ForEach(usage.drawings) { Label($0.name, systemImage: "doc") }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: min(110, CGFloat(count) * 18))
        }.font(.caption).foregroundStyle(.secondary)
    }
}
