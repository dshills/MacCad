import Foundation
import MacCadCore
import MacCadSketch
import simd

private extension ModelInputError {
    static func parsing<T>(_ field: Field, _ value: @autoclosure () throws -> T) throws -> T {
        do { return try value() }
        catch { throw ModelInputError(error.localizedDescription, fields: field) }
    }
}

private func evaluateSketchFormula(_ text: String, kind: ParameterKind, unit: LengthUnit,
                                   parameters: [String: ParameterValue],
                                   missingByName: [String: MissingParameterBinding] = [:]) throws -> (value: Double, usesParameters: Bool) {
    try Dimensions.evaluateFormula(text, kind: kind, unit: unit) { name in
        if let missing = missingByName[name] { throw missing }
        guard let value = parameters[name] else { throw SketchError.invalid("Unknown parameter “\(name)”.") }
        return value
    }
}

private func evaluateRetainedFormula(_ formula: ParameterFormula, as kind: ParameterKind,
                                     parameters: [String: ParameterValue], namesByID: [CADID: String]?,
                                     missingByName: [String: MissingParameterBinding]) throws -> Double {
    try Dimensions.evaluateFormula(formula.text, kind: kind, unit: formula.lengthUnit, locale: Locale(identifier: "en_US_POSIX")) { symbol in
        let name = try namesByID.map { try formula.resolvingParameterName(symbol, namesByID: $0) } ?? symbol
        if let missing = missingByName[name] { throw missing }
        guard let value = parameters[name] else { throw SketchError.invalid("Unknown parameter “\(name)”.") }
        return value
    }.value
}

private extension ModelInputError.Field {
    var isHoleDimension: Bool {
        switch self {
        case .centerX, .centerY, .pitchDiameter, .seedAngle, .diameter, .blindDepth,
             .drillPointAngle, .entranceDiameter, .entranceDepth, .entranceAngle: true
        default: false
        }
    }

    var isCommandDimension: Bool {
        switch self {
        case .amount, .cornerRadius, .cornerSetback, .filletEndRadius, .filletMiddleRadius, .filletStationRadius, .thinWallThickness, .startOffset, .endOffset, .reverseDistance, .reverseAngle, .extrudeDraftAngle, .otherChamferDistance,
             .chamferAngle, .floorThickness, .shellWall, .outwardThickness, .rimWidth, .rimHeight, .rimClearance, .rimEndClearance, .rotation, .translation, .pivot, .alignmentGap, .alignmentTwist,
             .columnSpacing, .rowSpacing, .gridAngle, .patternCenterX, .patternCenterY, .sweep, .axialStep, .pathDistance, .pathEndPitch,
             .threadDiameter, .threadPitch, .threadLength, .threadStartOffset, .fitClearance, .nutClearance,
             .gearModule, .gearBore, .gearRim, .gearThinning, .gearPhase, .gearPressure, .gearHelix,
             .gearKeyWidth, .gearKeyDepth, .gearKeyAngle,
             .gearHubDiameter, .gearHubStart, .gearHubEnd,
             .gearSpokeWidth, .gearSpokeInner, .gearSpokeOuter, .gearSpokeRadius, .gearSpokeAngle,
             .rackBase, .rackTravel, .rackLeftExtension, .rackRightExtension,
             .coilDiameter, .coilEndDiameter, .coilWire, .coilWall, .coilStripThickness, .coilPitch, .coilEndPitch, .coilPhase: true
        default: false
        }
    }
}

struct NumericFieldStore: Equatable {
    var texts: [ModelInputError.Field: String]
    var originals: [ModelInputError.Field: Double] = [:]
    private var exactValues: [ModelInputError.Field: Double] = [:]
    var parameters: [String: ParameterValue] = [:]
    var formulas: [ModelInputError.Field: ParameterFormula] = [:]
    var parameterNamesByID: [CADID: String]?
    var missingParameters: [String: MissingParameterBinding] = [:]

    init(_ defaults: [ModelInputError.Field: String], originals: [ModelInputError.Field: Double] = [:]) {
        self.texts = defaults; self.originals = originals
    }

    subscript(_ field: ModelInputError.Field) -> String {
        get { texts[field] ?? "" }
        set { texts[field] = newValue }
    }

    mutating func setParameters(_ values: [String: ParameterValue], formulas: [ModelInputError.Field: ParameterFormula],
                                namesByID: [CADID: String]? = nil, missingByName: [String: MissingParameterBinding] = [:]) {
        self.parameters = values; self.formulas = formulas
        parameterNamesByID = namesByID; missingParameters = missingByName
    }

    func formula(for text: String, field: ModelInputError.Field) -> ParameterFormula? {
        formulas[field].flatMap { $0.localized() == text ? $0 : nil }
    }

    func evaluate(_ text: String, field: ModelInputError.Field, kind: ParameterKind, unit: LengthUnit) throws -> (value: Double, usesParameters: Bool) {
        if let formula = formula(for: text, field: field) {
            let value = try ModelInputError.parsing(field, evaluateRetainedFormula(formula, as: kind, parameters: parameters,
                                                                                   namesByID: parameterNamesByID, missingByName: missingParameters))
            return (value, try !formula.references().isEmpty)
        }
        return try ModelInputError.parsing(field, evaluateSketchFormula(text, kind: kind, unit: unit,
                                                                       parameters: parameters, missingByName: missingParameters))
    }

    func count(_ text: String, field: ModelInputError.Field, unit: LengthUnit) throws -> Int {
        if parameters.isEmpty, missingParameters.isEmpty, formula(for: text, field: field) == nil {
            return try ModelInputError.parsing(field, Dimensions.count(text))
        }
        let value = try evaluate(text, field: field, kind: .number, unit: unit)
        if !value.usesParameters { return try ModelInputError.parsing(field, Dimensions.count(text)) }
        guard let integer = Dimensions.wholeCount(value.value) else {
            let message = switch field {
            case .leadStarts: "Thread starts must give a whole number."
            case .gearTeeth: "Tooth count must give a whole number."
            case .gearSpokeCount: "Spoke count must give a whole number."
            default: "A pattern count must give a whole number."
            }
            throw ModelInputError(message, fields: field)
        }
        return integer
    }

    func linksParameter(_ text: String, field: ModelInputError.Field, kind: ParameterKind, unit: LengthUnit) -> Bool {
        !parameters.isEmpty && (try? evaluate(text, field: field, kind: kind, unit: unit).usesParameters) == true
    }

    func value(for field: ModelInputError.Field, ofAngle: Bool, unit: LengthUnit) throws -> Double {
        let text = self[field]
        if let exact = exactValues[field] ?? originals[field], format(exact, ofAngle: ofAngle, unit: unit) == text { return exact }
        return try evaluate(text, field: field, kind: ofAngle ? .angle : .length, unit: unit).value
    }

    mutating func type(_ field: ModelInputError.Field) { exactValues[field] = nil }
    mutating func setExact(_ value: Double, for field: ModelInputError.Field, ofAngle: Bool, unit: LengthUnit) -> String {
        exactValues[field] = value; return format(value, ofAngle: ofAngle, unit: unit)
    }
    mutating func setLoaded(_ value: Double, for field: ModelInputError.Field, ofAngle: Bool = false, unit: LengthUnit) {
        originals[field] = value; texts[field] = format(value, ofAngle: ofAngle, unit: unit)
    }
    mutating func load(_ items: [(ModelInputError.Field, Double)], ofAngle: Bool = false, unit: LengthUnit) {
        for (field, value) in items { setLoaded(value, for: field, ofAngle: ofAngle, unit: unit) }
    }
    mutating func loadOptional(_ value: Double?, for field: ModelInputError.Field, unit: LengthUnit) {
        if let value { setLoaded(value, for: field, unit: unit) } else { texts[field] = "" }
    }
    mutating func replace(_ field: ModelInputError.Field, with value: Double, ofAngle: Bool = false, unit: LengthUnit) {
        formulas[field] = nil; reset([field]); setLoaded(value, for: field, ofAngle: ofAngle, unit: unit)
    }
    mutating func clear(_ fields: [ModelInputError.Field]) {
        for field in fields { exactValues[field] = nil; originals[field] = nil; formulas[field] = nil; texts[field] = nil }
    }
    mutating func copy(_ source: ModelInputError.Field, to destination: ModelInputError.Field) {
        texts[destination] = texts[source]; formulas[destination] = formulas[source]
        originals[destination] = originals[source]; exactValues[destination] = exactValues[source]
    }
    struct SavedValue: Equatable {
        let text: String
        let original: Double?, exact: Double?
        let formula: ParameterFormula?
    }
    func savedValue(_ field: ModelInputError.Field) -> SavedValue {
        .init(text: self[field], original: originals[field], exact: exactValues[field], formula: formulas[field])
    }
    mutating func restore(_ value: SavedValue, for field: ModelInputError.Field) {
        self[field] = value.text; originals[field] = value.original
        exactValues[field] = value.exact; formulas[field] = value.formula
    }
    mutating func reset(_ fields: [ModelInputError.Field]) { for field in fields { exactValues[field] = nil; originals[field] = nil } }
    private func format(_ value: Double, ofAngle: Bool, unit: LengthUnit) -> String {
        ofAngle ? ModelCommand.angleText(value) : Dimensions.format(value, unit: unit)
    }
}

struct SketchSession {
    var id = CADID(), name = "Sketch"
    // The stored frame lies on the support. Apply the offset after resolving it.
    let frame: SketchFrame
    let support: FeatureInput
    var secondSupport: FeatureInput?
    var thirdSupport: FeatureInput?
    var supports: [FeatureInput] { [support] + [secondSupport, thirdSupport].compactMap { $0 } }
    var projectedEdges: [FeatureInput] = []
    var worldProjectedEdgeIDs: Set<CADID> = []
    var draft = SketchDraft()
    var status: SketchSolution.Status?
    var degreesOfFreedom: Int?
    var enabled = true
    var supportOutline: SketchSupportOutline?
    var dimensionFormulas: [SketchDimensionField: ParameterFormula] = [:]
    var planeOffset = SketchDimensionInput(value: 0)
    var planeAngle: SketchDimensionInput?
    var pathAngle: SketchDimensionInput?
    var pathDistance: SketchDimensionInput?
    var placedFaceAnchor: SketchFrame?
    var startsNamedPart = false
    var placedFrame: SketchFrame? { try? frame.placed(atSketchOffset: planeOffset.value) }

    var projectedEntities: Set<CADID> {
        Set(projectedEdges.projectedEntityIDs)
    }
    var linkedEntities: Set<CADID> { draft.linkedGeneratedEntities }
    var visibleConstraints: [SketchConstraint] {
        let links = projectedEntities
        return draft.constraints.filter { !$0.anchorsProjectedCurve(in: links) }
    }
}

struct ShellOpeningChoice {
    let key: String, label: String
    let area: Double?
    let normal: SIMD3<Double>
    let depth: Double
}

extension SketchConstraint {
    func anchorsProjectedCurve(in entities: Set<CADID>) -> Bool {
        (kind == .fixPoint || kind == .lockCurve) && refs.first?.entityId.map(entities.contains) == true
    }
}

struct SketchGeometryPreview {
    let session: SketchSession
    let source: Set<CADID>, created: Set<CADID>
    let documentID: CADID
    let documentRevision: UInt64
    let rebuiltBodies: [EvaluatedBody]?
    var rebuiltBodyCount: Int? { rebuiltBodies?.count }
    var selectionAfterApply: Set<CADID>? = nil
}

struct SketchRelationDraft {
    struct Scope: Equatable {
        let documentID: CADID
        let documentRevision: UInt64
        let evaluation: UUID
        let canvas: UUID
        let selection: UUID
    }

    let id = UUID()
    let kind: SketchConstraint.Kind
    let constraints: [SketchConstraint]
    let scope: Scope
    var preview: SketchGeometryPreview?
}

struct SketchRectangleChange: Sendable {
    let rectangle: SketchRectangleResize
    let requested: Point2

    func apply(to baseline: SketchDraft, projected: Set<CADID>, formulas: [SketchDimensionField: ParameterFormula]) throws
        -> (draft: SketchDraft, changedLengths: Set<CADID>) {
        guard requested != rectangle.size else { throw SketchError.invalid("Change the width or height to preview a resize.") }
        let bound = try Set(formulas.compactMap { field, formula in
            try formula.references().isEmpty ? nil : field.constraint
        })
        let changed = try rectangle.resized(baseline, to: requested, parameterBound: bound, unavailable: projected)
        let prior = Dictionary(uniqueKeysWithValues: baseline.constraints.map { ($0.id, $0) })
        let lengths = changed.constraints.filter { $0.kind == .length && prior[$0.id] != $0 }.map(\.id)
        return (changed, Set(lengths))
    }

    func validate(before: SketchDraft, after: SketchDraft) throws {
        try SceneDocument.validateSketchProfiles(before: before, after: after, action: "rectangle resize")
        let selection = rectangle.edgeIDs.map { SketchRef($0, .entity) }
        let actual = try SketchRectangleResize.find(in: after, selection: selection)
        guard actual.edgeIDs == rectangle.edgeIDs,
              abs(actual.size.x - requested.x) <= SketchSolver.linearTolerance,
              abs(actual.size.y - requested.y) <= SketchSolver.linearTolerance else {
            throw SketchError.invalid("The resized rectangle could not reach the requested dimensions.")
        }
    }
}

struct SketchRectangleResizeDraft {
    let id = UUID()
    let rectangle: SketchRectangleResize
    let scope: SketchRelationDraft.Scope
    let unit: LengthUnit
    var width: String, height: String
    var inputRevision = UUID()
    var preview: SketchGeometryPreview?
    var previewIsCurrent = false

    init(rectangle: SketchRectangleResize, scope: SketchRelationDraft.Scope, unit: LengthUnit) {
        self.rectangle = rectangle
        self.scope = scope
        self.unit = unit
        width = Dimensions.format(rectangle.size.x, unit: unit)
        height = Dimensions.format(rectangle.size.y, unit: unit)
    }

    func requestedSize() throws -> Point2 {
        let width = try readLength(width, axis: "width", original: rectangle.size.x)
        let height = try readLength(height, axis: "height", original: rectangle.size.y)
        return Point2(width, height)
    }

    private func readLength(_ text: String, axis: String, original: Double) throws -> Double {
        if text == Dimensions.format(original, unit: unit) { return original }
        let value: Double
        do { value = try Dimensions.length(text, unit: unit) }
        catch { throw SketchError.invalid("Enter a valid rectangle \(axis). \(error.localizedDescription)") }
        guard SketchConstraint.linearDimensionRange.contains(value) else {
            throw SketchError.invalid("Rectangle \(axis) must be from 0.001 to 200,000 mm.")
        }
        return value
    }
}

struct FeatureMoveDraft {
    let featureID: CADID
    let bounds: FeatureMoveBounds
    var destination: Int?
}

struct FeatureInsertionDraft {
    let anchor: CADID
    let prefix: PartEvaluation
    var continuingBody = true
}

struct SketchMirrorDraft {
    let id = UUID()
    let linkID = CADID()
    let selection: Set<CADID>
    var axis: CADID?, linked = false, editingLink: CADID?
    var preview: SketchGeometryPreview?, previewIsCurrent = false
    var downstreamProblems: [PartHistory.DownstreamProblem] = []
}

struct SketchDirectGesture {
    let kind: SketchDirectTransformKind
    let anchor: SketchRef
    let plan: SketchDirectTransformPlan
    let canvas: UUID
    let activation: UUID
    let cancellation: UUID
    let document: CADID
    let revision: UInt64
}

extension SketchDraft {
    func validateClosedProfile() throws {
        let profile = Set(entities.filter(\.contributesToProfile).map(\.id))
        let contours = ProfileContour.closed(in: self)
        let regions = try SketchRegions.find(in: self)
        guard contours.count == 1, Set(contours[0].entities) == profile, regions.count == 1 else {
            throw SketchError.invalid("The proposed edge does not form one closed profile.")
        }
    }

    func validateClosingSolid(using geometry: GeometryService) async throws {
        // A standalone profile still needs an OCCT check before the sketch edit can be applied.
        let proof = try await geometry.extrude(self, frame: SketchFrame(.xy), distance: 1)
        guard proof.count == 1, let solid = proof.first?.solid else {
            throw SketchError.invalid("The closed profile could not form one valid native solid.")
        }
        let properties = try await geometry.properties(of: solid)
        guard properties.solidCount == 1, properties.volume.isFinite, properties.volume > 0 else {
            throw SketchError.invalid("The closed profile could not form one valid native solid.")
        }
    }
}

extension SketchSolver {
    func solve(_ draft: SketchDraft, drag: Drag? = nil, suggestedJoints: [SketchConstraint]) throws -> SketchSolution {
        var solution = try solve(draft, drag: drag)
        guard solution.status.accepted else { return solution }
        // Keep automatic joints only when each adds an independent relation.
        for joint in suggestedJoints {
            try Task.checkCancellation()
            var joined = solution.sketch; joined.constraints.append(joint)
            let attempt = try solve(joined)
            if attempt.status.accepted { solution = attempt }
        }
        return solution
    }
}

extension SketchTranslation {
    /// Keep the same named dimensions when transforming curves in either sketch editor.
    func transportingSketchFormulas(_ originals: [SketchDimensionField: ParameterFormula], from source: SketchDraft,
                                     parameters: [String: ParameterValue], parameterIdentities: [String: CADID]) throws
        -> [SketchDimensionField: ParameterFormula] {
        if rotation != nil {
            return try transportingRotationFormulas(originals, from: source, parameters: parameters,
                                                   parameterIdentities: parameterIdentities)
        }
        if scale != nil {
            return try transportingScaleFormulas(originals, from: source, parameters: parameters,
                                                parameterIdentities: parameterIdentities)
        }
        guard !originals.isEmpty, !translatedFixedConstraints.isEmpty else { return originals }
        var updated = originals
        let destinations = Dictionary(uniqueKeysWithValues: draft.constraints.map { ($0.id, $0.value) })
        for constraint in source.constraints where translatedFixedConstraints.contains(constraint.id) {
            guard case .point(let before) = constraint.value, case .point(let after)? = destinations[constraint.id] else { continue }
            for axis in 0..<2 {
                let field = SketchDimensionField.coordinate(constraint.id, axis)
                if let formula = originals[field] {
                    updated[field] = try formula.adjusted(from: before[axis], to: after[axis], as: .length)
                }
            }
        }
        return updated
    }
}

struct SketchMoveDraft {
    enum Mode: Sendable {
        case translate, rotate, scale

        var title: String {
            switch self { case .translate: "Move Sketch Curves"; case .rotate: "Rotate Sketch Curves"; case .scale: "Scale Sketch Curves" }
        }
        var action: String { switch self { case .translate: "move"; case .rotate: "rotation"; case .scale: "scale" } }
        var verb: String { switch self { case .translate: "move"; case .rotate: "rotate"; case .scale: "scale" } }
        var usesPivot: Bool { self != .translate }
    }

    let id = UUID()
    let selection: Set<CADID>
    let mode: Mode
    var x = "0", y = "0"
    var amount: String
    var pickingPivot = false
    var preview: SketchGeometryPreview?, previewIsCurrent = false
    var volumeChanges: [SketchMoveVolumeChange] = []
    var presentedPreview: SketchGeometryPreview? { pickingPivot ? nil : preview }

    init(selection: Set<CADID>, mode: Mode) {
        self.selection = selection; self.mode = mode
        amount = switch mode { case .translate: ""; case .rotate: "90"; case .scale: "2" }
    }

    func displacement(unit: LengthUnit, parameters: [String: ParameterValue]) throws -> Point2 {
        try Point2(evaluateSketchFormula(x, kind: .length, unit: unit, parameters: parameters).value,
                   evaluateSketchFormula(y, kind: .length, unit: unit, parameters: parameters).value)
    }

    func transformAmount(unit: LengthUnit, parameters: [String: ParameterValue]) throws -> Double {
        guard mode.usesPivot else { return 0 }
        return try evaluateSketchFormula(amount, kind: mode == .rotate ? .angle : .number, unit: unit, parameters: parameters).value
    }
}

struct SketchPatternDraft {
    enum Kind: String, CaseIterable, Sendable {
        case rectangular = "Rectangular", circular = "Circular"
        var dimensions: [SketchPatternDimension] { self == .rectangular ? SketchPatternDimension.rectangularFields : SketchPatternDimension.circularFields }
        var symbol: String { self == .rectangular ? "square.grid.2x2" : "circle.dotted" }
    }

    let id = UUID()
    let linkID: CADID
    let sources: [CADID]
    let editing: Bool
    var kind = Kind.rectangular
    var fields: [SketchPatternDimension: String]
    var pickingCenter = false, preview: SketchGeometryPreview?, previewIsCurrent = false
    var downstreamProblems: [PartHistory.DownstreamProblem] = []
}

extension SketchPatternDimension {
    var label: String {
        switch self {
        case .columns: "Columns"; case .rows: "Rows"
        case .columnSpacing: "Column spacing"; case .rowSpacing: "Row spacing"; case .gridAngle: "Grid Angle"
        case .instances: "Instances"; case .centerX: "Center X"; case .centerY: "Center Y"; case .sweep: "Sweep"
        }
    }

    func storedValue(in draft: SketchDraft, patternID: CADID) -> Double? {
        switch self {
        case .columns, .rows, .columnSpacing, .rowSpacing, .gridAngle:
            guard let link = draft.rectangularPatterns.first(where: { $0.id == patternID }) else { return nil }
            return ([.columns: Double(link.columns), .rows: Double(link.rows),
                     .columnSpacing: link.columnSpacing, .rowSpacing: link.rowSpacing, .gridAngle: link.angle] as [Self: Double])[self]
        case .instances, .centerX, .centerY, .sweep:
            guard let link = draft.circularPatterns.first(where: { $0.id == patternID }) else { return nil }
            return ([.instances: Double(link.count), .centerX: link.center.x,
                     .centerY: link.center.y, .sweep: link.sweep] as [Self: Double])[self]
        }
    }

    func text(_ value: Double, unit: LengthUnit) -> String {
        switch parameterKind {
        case .number: value.formatted(.number.grouping(.never))
        case .length: Dimensions.format(value, unit: unit)
        case .angle: Dimensions.formatAngle(value)
        }
    }
}

struct SketchMoveVolumeChange: Identifiable {
    let id: CADID, name: String
    let current: Double, proposed: Double
}

struct SketchClipboardPayload: Codable, Sendable {
    static let currentVersion = 1
    let formatVersion: Int
    let sourceDocument: CADID
    let geometry: SketchClipboardGeometry
    let dimensionFormulas: [SketchDimensionField: ParameterFormula]
    let omittedConstraints: Int, detachedOffsets: Int, detachedProjections: Int
    var detachedPatterns: Int? = nil, detachedMirrors: Int? = nil

    static func capture(_ selected: Set<CADID>, from draft: SketchDraft, projected: Set<CADID>,
                        dimensionFormulas: [SketchDimensionField: ParameterFormula],
                        in manifest: PartManifest) throws -> Self {
        let projectionAnchors = Set(draft.constraints.filter { $0.anchorsProjectedCurve(in: projected) }.map(\.id))
        let geometry = try draft.clipboardGeometry(for: selected, excludingConstraints: projectionAnchors)
        let constraints = Set(geometry.constraints.map(\.id)), outlines = Set(geometry.outlineOffsets.map(\.id))
        let omitted = draft.constraints.filter {
            !projectionAnchors.contains($0.id) && !constraints.contains($0.id) && $0.refs.contains { $0.entityId.map(selected.contains) == true }
        }
        let detached = draft.outlineOffsets.filter { !outlines.contains($0.id) && !selected.isDisjoint(with: $0.outputIDs) }
        let parameterIDs = manifest.parameterIDsByName
        let formulas = try dimensionFormulas.filter { field, _ in
            if case .outlineOffset(let id) = field { return outlines.contains(id) }
            return constraints.contains(field.constraint)
        }.mapValues { try $0.bindingParameters(to: parameterIDs) }
        let detachedPatterns = draft.rectangularPatterns.filter { !selected.isDisjoint(with: $0.outputIDs) }.count
            + draft.circularPatterns.filter { !selected.isDisjoint(with: $0.outputIDs) }.count
        let detachedMirrors = draft.mirrorLinks.filter { !selected.isDisjoint(with: $0.outputIDs) }.count
        return SketchClipboardPayload(formatVersion: SketchClipboardPayload.currentVersion,
                                      sourceDocument: manifest.documentId, geometry: geometry,
                                      dimensionFormulas: formulas, omittedConstraints: omitted.count, detachedOffsets: detached.count,
                                      detachedProjections: selected.intersection(projected).count,
                                      detachedPatterns: detachedPatterns, detachedMirrors: detachedMirrors)
    }

    func formulas(for paste: SketchPaste, in manifest: PartManifest) throws -> [SketchDimensionField: ParameterFormula] {
        let constraints = Dictionary(uniqueKeysWithValues: geometry.constraints.map { ($0.id, $0) })
        var result: [SketchDimensionField: ParameterFormula] = [:]
        for (field, formula) in dimensionFormulas {
            let formula = try formula.bindingParameters(to: manifest.parameterIDsByName)
            let names = try formula.references().reduce(into: [String: String]()) { names, symbol in
                names[symbol] = try formula.resolvingParameterName(symbol, namesByID: manifest.parameterNamesByID)
            }
            let relabeled = try formula.remappingReferences(names)
            switch field {
            case .scalar(let original):
                if let id = paste.constraintIDs[original], constraints[original]?.kind.hasScalar == true { result[.scalar(id)] = relabeled }
            case .coordinate(let original, let axis):
                if (0..<2).contains(axis), let id = paste.constraintIDs[original], case .point(let point)? = constraints[original]?.value {
                    let placedCoordinate = point[axis] + paste.translation[axis]
                    let currentCoordinate = try manifest.evaluateParameterFormula(relabeled, as: .length)
                    result[.coordinate(id, axis)] = try relabeled.adjusted(from: currentCoordinate, to: placedCoordinate, as: .length)
                }
            case .outlineOffset(let original):
                if let id = paste.outlineIDs[original] { result[.outlineOffset(id)] = relabeled }
            case .pattern: break
            }
        }
        return result
    }
}

struct SketchPasteDraft {
    let id = UUID()
    let payload: SketchClipboardPayload
    let formulasKept: Bool
    var x: String, y: String
    var placement: Point2?, exactPlacement: Point2?
    var preview: SketchGeometryPreview?
    var hasPreviewed = false

    init(payload: SketchClipboardPayload, in document: CADID, unit: LengthUnit) {
        self.payload = payload
        formulasKept = payload.sourceDocument == document || payload.dimensionFormulas.isEmpty
        let suggested = payload.geometry.anchor + Point2(10, 10)
        x = Dimensions.format(suggested.x, unit: unit); y = Dimensions.format(suggested.y, unit: unit)
    }

    mutating func place(at point: Point2, unit: LengthUnit) {
        placement = point; exactPlacement = point
        x = Dimensions.format(point.x, unit: unit); y = Dimensions.format(point.y, unit: unit)
        preview = nil
    }

    func target(unit: LengthUnit, parameters: [String: ParameterValue]) throws -> Point2 {
        func coordinate(_ text: String, axis: Int) throws -> Double {
            if let exactPlacement, Dimensions.format(exactPlacement[axis], unit: unit) == text { return exactPlacement[axis] }
            return try evaluateSketchFormula(text, kind: .length, unit: unit, parameters: parameters).value
        }
        return try Point2(coordinate(x, axis: 0), coordinate(y, axis: 1))
    }
}

struct SketchOutlineDraft {
    enum Direction: String, CaseIterable { case inward = "Inward", outward = "Outward" }
    let id = UUID()
    var boundary: CADID?
    var distance: String
    var direction = Direction.inward
    var linked = true
    var editingLink: CADID?
    var preview: SketchGeometryPreview?, previewIsCurrent = false
}

struct SketchFilletDraft {
    enum Kind: String { case fillet, chamfer }
    struct Review {
        let preview: SketchGeometryPreview
        let removed: [Curve]
        let releasedConstraints: [SketchConstraint]
        let downstreamProblems: [PartHistory.DownstreamProblem]
    }

    let id = UUID()
    let kind: Kind
    var first: CADID?, second: CADID?
    var radius: String, firstSetback: String
    var usesTwoSetbacks = false
    private var independentSetback: String?
    var secondSetback: String { get { independentSetback ?? firstSetback } set { independentSetback = newValue } }
    var review: Review?, reviewIsCurrent = false
    var lines: Set<CADID> { Set([first, second].compactMap { $0 }) }
    var previewMatchesInputs: Bool { review != nil && reviewIsCurrent }

    init(kind: Kind, first: CADID?, second: CADID?, defaultDistance: String) {
        self.kind = kind; self.first = first; self.second = second
        radius = defaultDistance; firstSetback = defaultDistance
    }
}

struct SketchEdgeProjectionDraft {
    let id = UUID()
    let entity: CADID
    let replacementIDs: Set<CADID>, faceBoundary: Bool
    var replacing: Bool { !replacementIDs.isEmpty }
    let returnCamera: Camera
    var construction: Bool
    var body: BodyVersion? = nil
    var source: SceneDocument.Pick? = nil
    var solution: SketchSolution? = nil
    var links: [FeatureInput] = []
    var projectedEntities: [CADID] { links.projectedEntityIDs }
}

struct PathPlaneDraft: Equatable {
    var sketchToReplace: CADID?, path: CADID?, segment: CADID?
    var endpoint = SketchPathEndpoint.start
    var angle = SketchDimensionInput(value: .pi / 4), angleText = "45", angleIssue: String?
    var distance: SketchDimensionInput?, distanceText = "", distanceIssue: String?
    var distanceFrame: SketchFrame?, segmentLength: Double?
    var circleAngle: SketchDimensionInput? { endpoint == .customAngle ? angle : nil }
    var currentAngleIssue: String? { circleAngle == nil ? nil : angleIssue }
    var stationDistance: SketchDimensionInput? { endpoint.usesPathDistance ? distance : nil }
    var currentDistanceIssue: String? { endpoint.usesPathDistance ? distanceIssue : nil }
}

extension SketchPathEndpoint {
    func positionTitle(on curve: Curve?, angle: Double? = nil, distance: Double? = nil, unit: LengthUnit = .mm) -> String {
        switch self {
        case .start: curve?.kind == .circle ? "0°" : "Start"
        case .end: "End"
        case .quarterTurn: "90°"
        case .halfTurn: "180°"
        case .threeQuarterTurn: "270°"
        case .customAngle: angle.map { "\(Dimensions.formatAngle($0))°" } ?? "Custom"
        case .distanceFromStart:
            distance.map { "\(Dimensions.format($0, unit: unit)) \(unit.rawValue) from start" } ?? "From Start"
        case .distanceFromEnd:
            distance.map { "\(Dimensions.format($0, unit: unit)) \(unit.rawValue) from end" } ?? "From End"
        }
    }
}

struct ConstructionReferenceRepair {
    enum Guide {
        case face(BodyVersion, SketchFrame)
        case edge(BodyVersion, [SIMD3<Double>])
    }

    struct Preview {
        var candidate: PartHistory.Candidate
        let replacement: [Guide]
        let pickingCamera: Camera
    }

    let id = UUID()
    let evaluationID: UUID
    var original: [Guide] = []
    var preview: Preview?
}

struct MidplaneDraft {
    enum Slot: String, CaseIterable { case first = "First", second = "Second" }
    struct Side: Equatable {
        var body: BodyVersion?, face: String?
        var support: FeatureInput? { body.flatMap { b in face.map { .face(b, $0) } } }
    }
    var sketchToReplace: CADID?, first = Side(), second = Side(), focus = Slot.first
    var frame: SketchFrame?, spacing: Double?
    var repair: ConstructionReferenceRepair?
    subscript(_ slot: Slot) -> Side {
        get { slot == .first ? first : second }
        set { if slot == .first { first = newValue } else { second = newValue } }
    }
}

struct AngledPlaneDraft {
    enum Picking: String, CaseIterable { case face = "Face", edge = "Hinge edge" }
    var sketchToReplace: CADID?, body: BodyVersion?, face: String?, edge: String?
    var picking = Picking.face, eligibleEdges: [UInt32] = [], hinge: SketchHinge?
    var angle = SketchDimensionInput(value: 0), angleText = "0", angleIssue: String?
    var repair: ConstructionReferenceRepair?
    var frame: SketchFrame? { try? hinge?.frame(angle: angle.value) }
}

struct VertexPlaneDraft {
    enum Slot: Int, CaseIterable {
        case origin, xDirection, planeSide
        var label: String {
            switch self { case .origin: "Origin"; case .xDirection: "+X direction"; case .planeSide: "+Y side" }
        }
        var prompt: String {
            switch self {
            case .origin: "Pick the sketch origin."
            case .xDirection: "Pick a second vertex in the direction of +X."
            case .planeSide: "Pick a third vertex on the +Y side of the plane."
            }
        }
    }
    struct Point {
        var body: BodyVersion?, key: String?
        var support: FeatureInput? { body.flatMap { b in key.map { .vertex(b, $0) } } }
    }
    var sketchToReplace: CADID?, offset: Double = 0, focus: Slot = .origin
    var frame: SketchFrame?, ready = false
    private var points = Array(repeating: Point(), count: Slot.allCases.count)
    var supports: [FeatureInput] { points.compactMap(\.support) }
    var bodies: Set<BodyVersion> { Set(points.compactMap(\.body)) }
    var placedFrame: SketchFrame? { try? frame?.placed(atSketchOffset: offset) }
    subscript(_ slot: Slot) -> Point { get { points[slot.rawValue] } set { points[slot.rawValue] = newValue } }
}

struct SketchDraftHistory {
    private var past: [SketchSession] = [], future: [SketchSession] = []
    private var lastGesture: UUID?

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    func start(of gesture: UUID?) -> SketchSession? {
        guard let gesture, gesture == lastGesture else { return nil }
        return past.last
    }

    mutating func record(_ previous: SketchSession, gesture: UUID?) {
        if gesture == nil || gesture != lastGesture { past.append(previous) }
        future.removeAll(); lastGesture = gesture
    }

    mutating func undo(from current: SketchSession) -> SketchSession? {
        guard let previous = past.popLast() else { return nil }
        future.append(current); lastGesture = nil; return previous
    }

    mutating func redo(from current: SketchSession) -> SketchSession? {
        guard let next = future.popLast() else { return nil }
        past.append(current); lastGesture = nil; return next
    }
}

enum SketchDimensionEdit {
    case scalar(Double, formula: ParameterFormula? = nil)
    case point(x: Double?, y: Double?, xFormula: ParameterFormula? = nil, yFormula: ParameterFormula? = nil)

    func fields(of constraint: CADID) -> [SketchDimensionField] {
        switch self {
        case .scalar: [.scalar(constraint)]
        case .point(let x, let y, _, _):
            [x == nil ? nil : .coordinate(constraint, 0), y == nil ? nil : .coordinate(constraint, 1)].compactMap { $0 }
        }
    }

    func applying(to value: SketchConstraint.Value?) -> SketchConstraint.Value? {
        switch (self, value) {
        case (.scalar(let amount, _), .scalar): .scalar(amount)
        case (.point(let x, let y, _, _), .point(let point)): .point(Point2(x ?? point.x, y ?? point.y))
        default: nil
        }
    }

    func formula(for field: SketchDimensionField) -> ParameterFormula? {
        switch (self, field) {
        case (.scalar(_, let formula), .scalar): formula
        case (.point(_, _, let x, let y), .coordinate(_, let axis)): axis == 0 ? x : y
        default: nil
        }
    }
}

struct SketchDimensionInput: Equatable {
    let value: Double
    let formula: ParameterFormula?

    init(value: Double, formula: ParameterFormula? = nil) { self.value = value; self.formula = formula }

    init(_ text: String, kind: ParameterKind, unit: LengthUnit, parameters: [String: ParameterValue]) throws {
        let result = try evaluateSketchFormula(text, kind: kind, unit: unit, parameters: parameters)
        value = result.value
        formula = result.usesParameters ? try ParameterFormula(text, unit: unit) : nil
    }

    func scrubbed(to target: Double, kind: ParameterKind, parameters: [String: ParameterValue],
                  namesByID: [CADID: String]? = nil, missingByName: [String: MissingParameterBinding] = [:]) throws -> Self {
        guard target.isFinite else { throw SketchError.invalid("Enter a finite dimension.") }
        guard let formula else { return Self(value: target) }
        let tolerance = 4 * max(1, abs(target), abs(value)).ulp
        let destination = abs(target - value) <= tolerance ? value : target
        let adjusted = try formula.adjusted(from: value, to: destination, as: kind)
        let resolved = try evaluateRetainedFormula(adjusted, as: kind, parameters: parameters, namesByID: namesByID,
                                                   missingByName: missingByName)
        return Self(value: resolved, formula: adjusted)
    }

    func asRadius() throws -> Self { try divided(by: 2) }

    func divided(by divisor: Double) throws -> Self {
        let scaledFormula = try formula.map {
            let scale = divisor == 2 ? "2" : String(divisor)
            let scaled = try ParameterFormula("(\($0.text)) / \(scale)", unit: $0.lengthUnit, locale: Locale(identifier: "en_US_POSIX"))
            return try $0.parameterBindings.map { try scaled.bindingParameters(to: $0) } ?? scaled
        }
        return Self(value: value / divisor, formula: scaledFormula)
    }
}

struct SketchSupportOutline {
    struct Segment { let start: Point2, end: Point2 }

    let segments: [Segment]
    let minimum: Point2, maximum: Point2

    init?(mesh: DisplayMesh, face key: String, frame: SketchFrame) {
        let matches = mesh.planarFaceKeys.filter { mesh.faceReferences[$0] == key }
        guard matches.count == 1, let face = matches.first else { return nil }
        var boundary: Set<SIMD2<UInt32>> = []
        // A triangulation edge shared by two triangles is interior to the face.
        for triangle in mesh.faceKeys.indices where mesh.faceKeys[triangle] == face {
            let corners = triangle * 3
            var previous = mesh.indices[corners + 2]
            for index in corners..<(corners + 3) {
                let current = mesh.indices[index]
                if current != previous {
                    let edge = SIMD2(min(previous, current), max(previous, current))
                    if !boundary.insert(edge).inserted { boundary.remove(edge) }
                }
                previous = current
            }
        }
        let offset = mesh.origin - frame.origin
        func project(_ vertex: UInt32) -> Point2 {
            let position = offset + mesh.vertices[Int(vertex)].position
            return Point2(simd_dot(position, frame.xDirection), simd_dot(position, frame.yDirection))
        }
        let outline = boundary.map { Segment(start: project($0.x), end: project($0.y)) }
        guard let first = outline.first?.start else { return nil }
        segments = outline
        minimum = outline.reduce(first) { simd_min($0, simd_min($1.start, $1.end)) }
        maximum = outline.reduce(first) { simd_max($0, simd_max($1.start, $1.end)) }
    }
}

struct RejectedSketchEdit {
    let constraints: Set<CADID>, entities: Set<CADID>
    let message: String

    init(constraints: Set<CADID>, entities: Set<CADID>, message: String) {
        self.constraints = constraints; self.entities = entities; self.message = message
    }

    init(from before: SketchDraft, to after: SketchDraft, message: String) {
        func changed<Item: Identifiable & Equatable>(_ old: [Item], _ new: [Item]) -> [Item] {
            let previous = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let current = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return new.filter { previous[$0.id] != $0 } + old.filter { current[$0.id] == nil }
        }
        let changes = changed(before.constraints, after.constraints)
        constraints = Set(changes.map(\.id))
        entities = Set(changes.flatMap(\.refs).compactMap(\.entityId) + changed(before.entities, after.entities).map(\.id))
        self.message = message
    }
}

struct SketchEditFeedback {
    var dimensions: [SketchDimensionField: RejectedSketchEdit] = [:]
    var other: RejectedSketchEdit?

    var summary: RejectedSketchEdit? {
        let reports = Array(dimensions.values) + [other].compactMap { $0 }
        guard let message = other?.message ?? reports.first?.message else { return nil }
        return RejectedSketchEdit(constraints: Set(reports.flatMap(\.constraints)),
                                  entities: Set(reports.flatMap(\.entities)), message: message)
    }

    func message(for field: SketchDimensionField) -> String? {
        dimensions[field]?.message ?? other.flatMap { $0.constraints.contains(field.constraint) ? $0.message : nil }
    }
}

struct FaceReferenceRepair {
    enum Support: Hashable { case body(BodyVersion), datum(DatumPlane) }
    struct HoleEdit {
        let command: ModelCommand
        let camera: Camera
        let patternPick: HolePatternPick?
        var preview: PartHistory.Candidate?
        let previewMatchesInputs: Bool
        let automaticPreview: Bool, resumePreview: Bool
        let error: String?
        let inputIssue: ModelInputError?
    }
    enum Source { case feature(Feature), hole(HoleEdit) }
    struct FaceDetails { let plane: SketchFrame; let properties: (area: Double, centroid: SIMD3<Double>)? }

    let id = UUID()
    var source: Source
    let bodies: [EvaluatedBody]
    let evaluationID: UUID
    var support: Support?, faceKey: String?, frame: SketchFrame?, holeLayoutFrame: SketchFrame? = nil, faceDetails: FaceDetails?
    var placedFaceAnchor: SketchFrame?
    var originalGuide: SketchFrame?
    var preview: PartHistory.Candidate?
    var pickingCamera: Camera?

    var replacementInput: FeatureInput? {
        switch support {
        case .datum(let datum): .datum(datum)
        case .body(let version): faceKey.map { .face(version, $0) }
        case nil: nil
        }
    }

    var originalInput: FeatureInput? {
        switch source {
        case .feature(let feature): feature.inputs.first { if case .face = $0 { true } else { false } }
        case .hole(let edit): edit.command.hole?.support
        }
    }

    var usesPlacedFaceSupport: Bool {
        if case .feature(let feature) = source, case .sketch(let sketch) = feature.parameters { sketch.usesPlacedFaceSupport } else { false }
    }

    var allowsDatum: Bool { if case .feature(let f) = source, case .sketch = f.parameters { true } else { false } }
    var returnsToHoleEditor: Bool { if case .hole = source { true } else { false } }
    var name: String {
        switch source {
        case .feature(let f): f.name
        case .hole(let edit): edit.command.name ?? edit.command.kind.rawValue
        }
    }
    var body: EvaluatedBody? {
        guard case .body(let version) = support else { return nil }
        return bodies.first { $0.version == version }
    }
    var originalFrame: SketchFrame? {
        switch source {
        case .hole(let edit): edit.command.hole?.layoutFrame
        case .feature(let feature):
            switch feature.parameters { case .sketch(let p): p.frame; case .hole(let p): p.frame; default: nil }
        }
    }
}

enum HolePatternPick: Equatable {
    case center, columnStep, rowStep

    private var copy: (action: String, cancel: String, prompt: String) {
        switch self {
        case .center: ("Pick Center on Face", "Cancel Center Pick", "Click the selected face to place the pattern center.")
        case .columnStep: ("Pick Column", "Cancel Pick", "Click the face to set the spacing from the seed hole along the grid’s column direction.")
        case .rowStep: ("Pick Row", "Cancel Pick", "Click the face to set the spacing from the seed hole along the grid’s row direction.")
        }
    }

    var action: String { copy.action }
    var cancelAction: String { copy.cancel }
    var prompt: String { copy.prompt }

    func isAvailable(in command: ModelCommand) -> Bool {
        guard command.hole != nil, command.supportsPattern else { return false }
        switch self {
        case .center: return command.patternKind == .circular
        case .columnStep: return command.patternKind == .rectangular && (try? command.patternCount(command.patternColumns, field: .columns)).map { $0 > 1 } == true
        case .rowStep: return command.patternKind == .rectangular && (try? command.patternCount(command.patternRows, field: .rows)).map { $0 > 1 } == true
        }
    }
}

struct SweepCommandDraft: Equatable {
    enum Route: String, CaseIterable { case single = "Single Segment", connected = "Connected Path" }
    enum Picking: String, CaseIterable { case section = "Section", path = "Path" }
    var pathSketch: CADID?, pathEntities: [CADID] = [], closesAtStation = false
    var route = Route.single, picking = Picking.section, routeIssue: ModelInputError?
    var wallPlacement = SweepParameters.WallPlacement.inward
    var hollow = false {
        didSet { if !hollow { wallPlacement = .inward } }
    }

    func replacementOptions(from segments: [SketchEntity]) -> [SketchEntity] {
        guard route == .connected else { return [] }
        let selected = Set(pathEntities)
        return segments.filter { $0.curve.kind != .circle && !selected.contains($0.id) }
    }
}

/// Section-only dimensions for the wall controls. Preview also checks clearance along the route.
struct SweepWallSection {
    let profile: SweepParameters.SectionProfile
    private let polygonEdges: [(length: Double, trim: Double)]

    init?(sketch: SketchDraft) {
        guard let profile = SweepParameters.sectionProfile(in: sketch) else { return nil }
        self.profile = profile
        guard case .polygon = profile else { polygonEdges = []; return }
        // Sweep accepts unordered, independently oriented sides. Walk them in the same
        // order as the section classifier to measure the opening at each corner.
        var edges = sketch.entities.filter(\.contributesToProfile).compactMap { entity -> (Point2, Point2)? in
            guard case .line(let a, let b) = entity.curve else { return nil }
            return (a, b)
        }
        guard let first = edges.popLast() else { return nil }
        var vertices = [first.0], current = first.1
        func near(_ p: Point2) -> Bool { simd_distance(p, current) <= SketchSolver.linearTolerance }
        while !edges.isEmpty {
            guard let index = edges.firstIndex(where: { near($0.0) || near($0.1) }) else { return nil }
            vertices.append(current)
            let edge = edges.remove(at: index)
            current = near(edge.0) ? edge.1 : edge.0
        }
        let count = vertices.count
        let vectors = vertices.indices.map { vertices[($0 + 1) % count] - vertices[$0] }
        // Each corner shortens both adjacent edges by inset × tan(turn / 2).
        let trims = vertices.indices.map { i in
            let a = vectors[(i + count - 1) % count], b = vectors[i]
            return tan(atan2(abs(a.x * b.y - a.y * b.x), simd_dot(a, b)) / 2)
        }
        polygonEdges = vertices.indices.map { (simd_length(vectors[$0]), trims[$0] + trims[($0 + 1) % count]) }
    }

    func shortestEdge(atOffset offset: Double) -> Double? {
        polygonEdges.map { $0.length + offset * $0.trim }.min()
    }

    func wallLimit(for placement: SweepParameters.WallPlacement) -> Double? {
        let inward = placement.inwardThickness(for: 1), outward = placement.outwardThickness(for: 1)
        let minimum = SweepParameters.wallThicknessRange.lowerBound
        let inset: Double, outset: Double
        switch profile {
        case .circle(_, let radius):
            inset = radius - minimum
            outset = Curve.supportedRadiusRange.upperBound - radius
        case .rectangle(_, let width, let height):
            inset = (min(width, height) - minimum) / 2
            outset = SketchCoordinateSpace.worldLimit - max(width, height) / 2
        case .roundedRectangle(_, let width, let height, let radius):
            inset = min(radius - minimum, (min(width, height) - minimum) / 2)
            outset = SketchCoordinateSpace.worldLimit - max(width, height) / 2
        case .polygon:
            guard let limit = polygonEdges.map({ ($0.length - minimum) / $0.trim }).min() else { return nil }
            inset = limit
            // The path and its world-space orientation determine the outside corner limit.
            outset = .infinity
        }
        let limit = min(inward > 0 ? inset / inward : .infinity, outward > 0 ? outset / outward : .infinity)
        return limit.isFinite ? max(0, limit) : nil
    }
}

struct ProfileContour: Identifiable, Sendable {
    let entities: [CADID]
    let kindLabel: String
    var id: CADID { entities[0] }

    static func closed(in draft: SketchDraft) -> [Self] {
        let geometry = draft.entities.enumerated().filter { !$0.element.construction }
        let curves = geometry.compactMap { index, entity -> (offset: Int, id: CADID, start: Point2, end: Point2)? in
            guard let start = entity.curve.point(.start), let end = entity.curve.point(.end) else { return nil }
            return (index, entity.id, start, end)
        }
        let endpoints = curves.flatMap { [$0.start, $0.end] }
        var contours = geometry.compactMap { index, entity -> (Int, Self)? in
            guard case .circle = entity.curve else { return nil }
            return (index, Self(entities: [entity.id], kindLabel: "Circle"))
        }
        var blocks = curveBlocks(junction: endpointJunctions(endpoints))
        nextBlock: while let component = blocks.popLast() {
            let tolerance = SketchSolver.linearTolerance
            guard let seed = component.indices.min(by: { component[$0] < component[$1] }) else { continue }
            let componentEnds = component.flatMap { [endpoints[$0 * 2], endpoints[$0 * 2 + 1]] }
            if component.count == 1, simd_distance(componentEnds[0], componentEnds[1]) > tolerance { continue }
            // Recapture junctions from this block's own curves. An omitted spur
            // can otherwise link two distinct corners through its endpoint.
            let junction = endpointJunctions(componentEnds)
            let separated = curveBlocks(junction: junction)
            if separated.count > 1 {
                blocks += separated.map { block in block.map { component[$0] } }
                continue
            }
            var ends: [Int: [Int]] = [:]
            for (end, vertex) in junction.enumerated() { ends[vertex, default: []].append(end) }
            // A shared edge can leave several traversals in one block.
            guard ends.values.allSatisfy({ $0.count == 2 }) else { continue }
            let first = seed * 2
            var entry = first, ids: [CADID] = []
            for _ in component {
                ids.append(curves[component[entry / 2]].id)
                let exit = entry ^ 1
                guard let pair = ends[junction[exit]] else { continue nextBlock }
                let next = pair[0] == exit ? pair[1] : pair[0]
                // Junctions can include a chain of nearby endpoints. Check each
                // actual join so the chain cannot close a gap outside tolerance.
                guard simd_distance(componentEnds[exit], componentEnds[next]) <= tolerance else { continue nextBlock }
                entry = next
            }
            if entry == first {
                contours.append((curves[component[seed]].offset, Self(entities: ids, kindLabel: ids.count == 1 ? "1 curve" : "\(ids.count) curves")))
            }
        }
        return contours.sorted { $0.0 < $1.0 }.map(\.1)
    }

    private static func endpointJunctions(_ endpoints: [Point2]) -> [Int] {
        let tolerance = SketchSolver.linearTolerance
        let cells = endpoints.map { SIMD2(Int64(floor($0.x / tolerance)), Int64(floor($0.y / tolerance))) }
        var remaining: [SIMD2<Int64>: [Int]] = [:]
        for (index, cell) in cells.enumerated() { remaining[cell, default: []].append(index) }
        var junction = Array(repeating: -1, count: endpoints.count)
        var count = 0
        for seed in endpoints.indices where junction[seed] == -1 {
            junction[seed] = count
            var pending = [seed]
            while let end = pending.popLast() {
                for row in -1...1 as ClosedRange<Int64> {
                    for column in -1...1 as ClosedRange<Int64> {
                        let cell = cells[end] &+ SIMD2(column, row)
                        guard var candidates = remaining.removeValue(forKey: cell) else { continue }
                        candidates.removeAll { candidate in
                            guard junction[candidate] == -1 else { return true }
                            guard simd_distance(endpoints[candidate], endpoints[end]) <= tolerance else { return false }
                            junction[candidate] = count
                            pending.append(candidate)
                            return true
                        }
                        if !candidates.isEmpty { remaining[cell] = candidates }
                    }
                }
            }
            count += 1
        }
        return junction
    }

    // Biconnected blocks separate a loop from branches, bridges, and loops
    // sharing only one junction. Open edges fall into blocks of their own.
    private static func curveBlocks(junction: [Int]) -> [[Int]] {
        guard let largestJunction = junction.max() else { return [] }
        var incident = Array(repeating: [Int](), count: largestJunction + 1)
        for (end, vertex) in junction.enumerated() { incident[vertex].append(end) }
        var order = Array(repeating: -1, count: incident.count)
        var low = order, parentEnd = order
        var nextEnd = Array(repeating: 0, count: incident.count)
        var blocks: [[Int]] = [], activeEdges: [Int] = []
        var clock = 0
        for root in incident.indices where order[root] == -1 {
            order[root] = clock
            low[root] = clock
            clock += 1
            var path = [root]
            while let vertex = path.last {
                if nextEnd[vertex] == incident[vertex].count {
                    path.removeLast()
                    let end = parentEnd[vertex]
                    guard end >= 0 else { continue }
                    let parent = junction[end ^ 1]
                    low[parent] = min(low[parent], low[vertex])
                    if low[vertex] >= order[parent] {
                        var block: [Int] = []
                        while let edge = activeEdges.popLast() {
                            block.append(edge)
                            if edge == end / 2 { break }
                        }
                        blocks.append(block)
                    }
                    continue
                }
                let end = incident[vertex][nextEnd[vertex]]
                nextEnd[vertex] += 1
                if end == parentEnd[vertex] { continue }
                let next = junction[end ^ 1]
                if next == vertex {
                    if end.isMultiple(of: 2) { blocks.append([end / 2]) }
                } else if order[next] == -1 {
                    activeEdges.append(end / 2)
                    parentEnd[next] = end ^ 1
                    order[next] = clock
                    low[next] = clock
                    clock += 1
                    path.append(next)
                } else if order[next] < order[vertex] {
                    activeEdges.append(end / 2)
                    low[vertex] = min(low[vertex], order[next])
                }
            }
        }
        return blocks
    }
}

struct PathPatternMetrics {
    let length: Double
    let closed: Bool
    let spacing: Double
    let travel: Double
    let remaining: Double
    let maximumPitch: Double
    var remainingLabel: String { closed ? "Seam Gap" : "Unused Length" }

    init(_ path: BodyPathPatternParameters, in sketch: SketchDraft) throws {
        length = try path.pathLength(in: sketch)
        closed = try path.isClosed(in: sketch)
        let step = try path.spacing(in: sketch)
        spacing = step
        let intervals = Double(path.count - 1)
        travel = path.travel ?? step * intervals
        remaining = max(0, length - travel)
        let available = length - (closed ? SketchParameters.pathDistanceRange.lowerBound : 0)
        let limit = available / intervals
        // A rounded-up quotient can put the last position just past the end.
        maximumPitch = limit * intervals > available ? limit.nextDown : limit
    }
}

struct ModelCommand: Equatable {
    enum Kind: String, CaseIterable {
        case extrude = "Extrude", cut = "Cut", hole = "Hole", thread = "Thread", revolve = "Revolve", boolean = "Boolean"
        case fillet = "Fillet", chamfer = "Chamfer", transform = "Move / Rotate"
        case bodyScale = "Scale Body", bodyPattern = "Body Pattern", pathPattern = "Path Pattern"
        case pointPattern = "Sketch Point Pattern"
        case bodyMirror = "Mirror Body", bodySplit = "Split Body"
        case repeatFeature = "Repeat Feature"
        case bodyInstance = "Linked Instance", fittedPart = "Build Fitted Part"
        case shell = "Shell", draft = "Draft Faces", loft = "Loft", sweep = "Sweep"
        case leadScrew = "Lead Screw", matchingNut = "Matching Nut"
        case spurGear = "Spur Gear", gearRack = "Gear Rack"
        case helicalCoil = "Helical Coil"
        case sheetMetal = "Sheet Metal"
        case fastenerBlank = "Socket Head Fastener Blank"

        var usesProfile: Bool { self == .extrude || self == .cut || self == .revolve || self == .loft || self == .sweep || self == .pathPattern || self == .pointPattern }
        var patternsBodies: Bool { self == .bodyPattern || self == .pathPattern || self == .pointPattern }
        var usesEdges: Bool { self == .fillet || self == .chamfer }
        var usesGearDimensions: Bool { self == .spurGear || self == .gearRack }
        var createsCopies: Bool {
            patternsBodies || self == .bodyMirror || self == .bodyInstance || self == .fittedPart || self == .matchingNut
        }
        var usesRigidPlacement: Bool { self == .transform || self == .bodyInstance }
        var usesSolidPlane: Bool { self == .bodyMirror || self == .bodySplit }
        var solidPlaneTitle: String {
            switch self { case .bodyPattern: "Pattern plane"; case .bodySplit: "Split plane"; default: "Mirror plane" }
        }
    }

    enum PatternKind: String, CaseIterable, Hashable { case none = "None", rectangular = "Rectangular", circular = "Circular" }
    enum BodyLayout: String, CaseIterable, Hashable { case rectangular = "Rectangular", circular = "Circular", helical = "Helical" }
    enum ChamferMethod: String, CaseIterable { case symmetric = "Symmetric", twoDistances = "Two Distances", distanceAngle = "Distance and Angle" }
    enum BodyRole: String { case target = "Target", tool = "Tool" }
    enum RevolveDirection: String, CaseIterable {
        case oneSide = "One Side", symmetric = "Symmetric", twoSides = "Two Sides"
        init(_ parameters: RevolveParameters) {
            self = parameters.reverseAngle != nil ? .twoSides : parameters.symmetric ? .symmetric : .oneSide
        }
        var angleLabel: String {
            switch self { case .oneSide: "Angle"; case .symmetric: "Total Angle"; case .twoSides: "Forward Angle" }
        }
    }
    enum ThreadReference: Hashable { case wall, rim }
    enum RevolveAxisSource: String, CaseIterable {
        case constructionLine = "Construction Line", sketchX = "Sketch X", sketchY = "Sketch Y", referenceEdge = "Reference Edge"
        init(_ axis: RevolveParameters.Axis) {
            switch axis {
            case .constructionLine: self = .constructionLine; case .sketchX: self = .sketchX
            case .sketchY: self = .sketchY; case .referenceEdge: self = .referenceEdge
            }
        }
    }
    enum TransformMode: String, CaseIterable { case axes = "By Axes", faces = "Align Faces", circularEdges = "Align Circular Edges" }
    enum TransformPivot: String, CaseIterable {
        case origin = "World Origin", centroid = "Body Centroid", custom = "World Point"

        init(_ pivot: RigidTransform.Pivot?) {
            switch pivot {
            case .none: self = .origin
            case .bodyCentroid: self = .centroid
            case .custom: self = .custom
            }
        }
    }
    enum AlignmentRole: CaseIterable, Hashable {
        case moving, fixed
        func title(for mode: TransformMode) -> String {
            "\(self == .moving ? "Moving" : "Fixed") \(mode == .circularEdges ? "Rim" : "Face")"
        }
        func inputField(for mode: TransformMode) -> ModelInputError.Field {
            self == .fixed ? .support : (mode == .circularEdges ? .edges : .faces)
        }
    }
    struct EdgeSlot: Hashable { let body: BodyVersion; let key: String }

    private static let defaultPatternStep = 15.0

    var id = CADID(), name: String?, enabled = true
    let kind: Kind
    var profile: CADID? {
        didSet {
            if profile != oldValue {
                thinWallPlacement = .centered
                thinWallAnchor = nil
            }
        }
    }
    var profileCurveIDs: [CADID]?, sweep = SweepCommandDraft()
    var usesProfileRegion = false
    var profileRegion: SketchRegionReference?
    enum SketchHandoff: Equatable { case plane, face(BodyVersion) }
    var sketchHandoff: SketchHandoff?
    var loftGuide: CADID?
    var loftProfiles: [CADID?] = [nil, nil], loftSectionIndex = 0, loftHollow = false
    var target: BodyVersion?, direction = ExtrudeParameters.Direction.normal
    var usesMultipleCutTargets = false, profileCutTargets: [BodyVersion] = []
    var usesMultipleJoinTargets = false, profileJoinTargets: [BodyVersion] = []
    var usesMultipleHoleTargets = false, additionalHoleTargets: [BodyVersion] = []
    var sketchHoleTargets: [BodyVersion] = []
    var repeatSource: CADID?, repeatTargets: [BodyVersion] = []
    var repeatMode = FeatureRepeatParameters.Mode.cut
    var repeatArrangement = FeatureRepeatParameters.Arrangement.linearX
    var allowsRepeatLiteralPlacement = false
    private var displacedSweepDirection: ExtrudeParameters.Direction?
    var usesThinWall = false, usesStartOffset = false
    var thinWallPlacement = ThinWallPlacement.centered
    var thinWallAnchor: CADID?
    private var activeThinWallPlacement: ThinWallPlacement { usesThinWall ? thinWallPlacement : .centered }
    private var activeThinWallAnchor: CADID? {
        activeThinWallPlacement == .left || activeThinWallPlacement == .right ? thinWallAnchor : nil
    }
    var edgeSlots: [EdgeSlot] = [], replacingEdgeIndex: Int?
    var cornerFillet = false
    mutating func setCornerFillet(_ enabled: Bool, unit: LengthUnit, arms: [CornerFilletParameters.Arm]? = nil) {
        cornerFillet = enabled
        guard enabled else { return }
        variableFillet = false
        let radius = (try? dimensionValue(.amount, unit: unit)) ?? 1
        for i in 0..<3 {
            if let arms {
                fields.setLoaded(arms[i].radius, for: .cornerRadius(i), unit: unit)
                fields.setLoaded(arms[i].setback, for: .cornerSetback(i), unit: unit)
            } else if fields[.cornerRadius(i)].isEmpty {
                fields.copy(.amount, to: .cornerRadius(i))
                fields.setLoaded(radius * 4, for: .cornerSetback(i), unit: unit)
            }
        }
    }
    var variableFillet = false, filletStartVertex: String?, filletEndVertex: String?
    private(set) var filletStationCount = 0
    var hasMiddleRadius: Bool { filletStationCount > 0 }
    var chamferMethod = ChamferMethod.symmetric, chamferReferenceFace: String?
    var mode = ExtrudeParameters.Mode.newBody, extent = ExtrudeParameters.Extent.distance, endFace: FeatureInput?
    var requiresEndFaceCoverage = false
    var keepPatternOrientation = false
    var pointPatternCenters: [CADID] = []
    var pathPatternEntity: CADID?
    var connectedPathPattern = false
    var pathPatternContinuation: [CADID] = []
    var pathPatternIssue: String?
    var pathPatternRoute: [CADID] {
        guard let pathPatternEntity else { return [] }
        return [pathPatternEntity] + (connectedPathPattern ? pathPatternContinuation : [])
    }
    var reversePathPattern = false
    var fixedPathPitch = false
    var variablePathPitch = false
    var usesVariablePathPitch: Bool { kind == .pathPattern && fixedPathPitch && variablePathPitch }
    var pathPitch: String { get { fields[.pathDistance] } set { fields[.pathDistance] = newValue } }
    var pathEndPitch: String { get { fields[.pathEndPitch] } set { fields[.pathEndPitch] = newValue } }
    var omittedPathInstances: Set<Int> = []
    var samePurchase = false
    var omittedBodyPositions: Set<HolePatternPosition> = []
    var patternKind = PatternKind.none, patternPlane: DatumPlane = .xy, patternFace: FeatureInput?
    var helicalPattern = false
    var usesHelicalPattern: Bool { kind == .bodyPattern && patternKind == .circular && helicalPattern }
    var bodyLayout: BodyLayout { usesHelicalPattern ? .helical : patternKind == .circular ? .circular : .rectangular }
    private var inactivePatternAngle: NumericFieldStore.SavedValue?
    var patternFaceFrame: SketchFrame?, authoredPatternFaceFrame: SketchFrame?, patternResult = BodyCopyResult.newBody
    fileprivate var fields: NumericFieldStore
    var axis: CADID?, revolveAxisSource = RevolveAxisSource.constructionLine, revolveAxisEdge: EdgeSlot?
    private(set) var revolveDirection = RevolveDirection.oneSide
    var revolveSymmetric: Bool {
        get { revolveDirection == .symmetric }
        set { setRevolveDirection(newValue ? .symmetric : .oneSide, unit: .mm) }
    }
    var usesTwoSidedRevolve: Bool { kind == .revolve && revolveDirection == .twoSides }
    private struct SplitRevolveAngle: Equatable {
        let original: String, value: Double, formula: ParameterFormula?
        let forward: String, reverse: String
    }
    private var splitRevolveAngle: SplitRevolveAngle?
    var booleanTools: [BodyVersion] = [], operation = BooleanOperation.union, keepBooleanTool = false, partitionBoolean = false
    var storedTransform: RigidTransform? {
        didSet {
            for i in 0..<3 {
                fields.originals[.rotation(i)] = storedTransform?.rotation[i]
                fields.originals[.translation(i)] = storedTransform?.translation[i]
            }
            fields.originals[.alignmentGap] = storedTransform?.faceAlignment?.gap
            fields.originals[.alignmentTwist] = storedTransform?.faceAlignment?.twist
        }
    }
    var transformMode = TransformMode.axes, alignmentMovingReference: FeatureInput?, alignmentFixedReference: FeatureInput?
    var transformPivot = TransformPivot.origin
    var usesTransformPivot: Bool { kind == .bodyScale || (kind.usesRigidPlacement && !alignsReferences) }
    var alignmentNormalRelation = RigidTransform.FaceAlignment.NormalRelation.opposed
    var extraShellOpenings: [String] = []
    private(set) var shellWalls: [String] = []
    mutating func addShellWall(_ key: String, thickness: Double? = nil, unit: LengthUnit) {
        guard shellWalls.count < ShellParameters.maxWalls, !shellWalls.contains(key) else { return }
        let field = ModelInputError.Field.shellWall(shellWalls.count)
        if let thickness { fields.setLoaded(thickness, for: field, unit: unit) }
        else { fields.copy(.amount, to: field) }
        shellWalls.append(key)
    }
    mutating func removeShellWall(_ key: String) {
        guard let index = shellWalls.firstIndex(of: key) else { return }
        shellWalls.remove(at: index)
        for i in index..<shellWalls.count { fields.copy(.shellWall(i + 1), to: .shellWall(i)) }
        fields.clear([.shellWall(shellWalls.count)])
    }
    mutating func clearShellWalls() {
        for key in shellWalls.reversed() { removeShellWall(key) }
    }
    var thickenFace = false, roundedShell = false
    enum ShellMode: String, CaseIterable {
        case enclosure = "Enclosure", general = "General Offset", surface = "Thicken Face"
    }
    enum ShellDirection: String, CaseIterable {
        case inward = "Inward", outward = "Outward", symmetric = "Symmetric", twoSided = "Two Sides"

        init(_ method: ShellParameters.Method?) {
            if method == .thickenSymmetric { self = .symmetric }
            else if method == .thickenTwoSided { self = .twoSided }
            else { self = method?.isOutward == true ? .outward : .inward }
        }
    }
    var shellDirection = ShellDirection.inward
    private struct SplitShellFormula: Equatable {
        let total: ParameterFormula
        let half: ParameterFormula
    }
    private var splitShellFormula: SplitShellFormula?
    var outwardShell: Bool {
        get { shellDirection == .outward }
        set { shellDirection = newValue ? .outward : .inward }
    }
    var shellMode: ShellMode { !offsetShell ? .enclosure : thickenFace ? .surface : .general }
    var shellMethod: ShellParameters.Method? {
        guard offsetShell else { return nil }
        if thickenFace {
            switch shellDirection {
            case .inward: return .thickenInward
            case .outward: return .thickenOutward
            case .symmetric: return .thickenSymmetric
            case .twoSided: return .thickenTwoSided
            }
        }
        if sealedShell { return outwardShell ? .sealedOutward : .sealedInward }
        if outwardShell && roundedShell { return .roundedOutward }
        return outwardShell ? .outward : .offset
    }
    var rimEnabled = false
    var rimKind = ShellParameters.Rim.Kind.lip
    mutating func loadRim(_ value: ShellParameters.Rim, unit: LengthUnit) {
        rimEnabled = true
        rimKind = value.kind
        fields.load([(.rimWidth, value.width), (.rimHeight, value.height),
                     (.rimClearance, value.kind == .lip ? 0.2 : value.clearance),
                     (.rimEndClearance, value.kind == .lip ? 0.2 : value.endClearance)], unit: unit)
    }
    mutating func setRimEnabled(_ enabled: Bool, unit: LengthUnit) {
        if enabled && fields[.rimWidth].isEmpty {
            let wall = (try? dimensionValue(.amount, unit: unit)) ?? 2
            loadRim(.init(kind: .lip, width: max(0.01, wall * 0.4), height: 1.5), unit: unit)
        }
        rimEnabled = enabled
    }
    var mountsEnabled = false
    private(set) var mountsConfigured = false
    var mounts = ShellParameters.Mounts()

    mutating func loadMounts(_ value: ShellParameters.Mounts, unit: LengthUnit) {
        mounts = value
        mountsEnabled = true
        mountsConfigured = true
        fields.setLoaded(value.pitchX, for: .columnSpacing, unit: unit)
        fields.setLoaded(value.pitchY, for: .rowSpacing, unit: unit)
    }

    var hole: HoleCommandDraft?, shellOpening: String?, hasIndependentShellFloor = false, offsetShell = false, sealedShell = false
    private var inactivePatternOmissions: [PatternKind: Set<HolePatternPosition>] = [:]
    private var retainsInactiveHoleOrbit = false
    private var restoresPitchCircle = false
    var threadWall: String?, threadRim: String?
    private(set) var threadSize: HolePreset.Size?
    var threadHand = ThreadParameters.Hand.right
    fileprivate var hasThreadStartOffset = false
    var threadReliefRequired: Bool { threadSize != nil || threadHand == .left }
    var usesThreadEntryRelief: Bool { threadReliefRequired || hasThreadStartOffset }
    var sheet = SheetMetalDraft()
    var leadScrewFamily = LeadScrewFamily.trapezoidal, leadScrewHand = LeadScrewHand.right
    var internalGear = false
    var bevelMateTeeth: Int?
    var wormStarts: Int?
    var crossAxisGear: Bool { bevelMateTeeth != nil || wormStarts != nil }
    var gearKeyway = false
    var gearHub = false
    private(set) var gearSpokes = false
    private(set) var herringbone = false
    private var suggestedHelix: String?
    private struct RingSeed: Equatable {
        let externalTeeth, ringTeeth: String
    }
    private var ringSeed: RingSeed?
    enum CoilSection: String, CaseIterable {
        case wire = "Solid Wire", tube = "Hollow Tube", strip = "Rectangular Strip"

        init(_ coil: HelicalCoilParameters) {
            self = coil.stripThickness != nil ? .strip : coil.wallThickness != nil ? .tube : .wire
        }

        var sizeLabel: String {
            switch self { case .wire: "Wire Diameter"; case .tube: "Tube Outer Diameter"; case .strip: "Strip Width" }
        }
        var lengthLabel: String {
            switch self { case .wire: "Wire Length"; case .tube: "Tube Length"; case .strip: "Strip Length" }
        }
    }
    var coilHand = LeadScrewHand.right
    private(set) var coilSection = CoilSection.wire
    private var inactiveCoilSize: NumericFieldStore.SavedValue?
    private var roundCoilTapered = false, roundCoilVariablePitch = false
    var coilHollow: Bool { coilSection == .tube }
    var coilTapered: Bool { coilSection != .strip && roundCoilTapered }
    var coilVariablePitch: Bool { coilSection != .strip && roundCoilVariablePitch }
    var fastenerSize = HolePreset.Size.m3
    var draftNeutral: String?, draftWalls: [String] = [], draftWallChoices: [String] = []
    var solidPlane: FeatureInput = .datum(.yz), mirrorResult = BodyCopyResult.newBody
    var splitResult = BodySplitParameters.Result.both
    var fittedPartKind = FittedPartKind.enclosure
    var fittedPartFollowsSource = true
    var fittedPartFixedPlacement: FittedPartPlacement?

    init(id: CADID = CADID(), name: String? = nil, enabled: Bool = true, kind: Kind,
         profile: CADID? = nil, target: BodyVersion? = nil, amount: String,
         storedAmount: Double? = nil, axis: CADID? = nil, booleanTools: [BodyVersion] = []) {
        self.id = id; self.name = name; self.enabled = enabled; self.kind = kind
        self.profile = profile; self.target = target; self.axis = axis; self.booleanTools = booleanTools
        var originals: [ModelInputError.Field: Double] = [.columnSpacing: Self.defaultPatternStep, .rowSpacing: Self.defaultPatternStep]
        if let storedAmount { originals[.amount] = storedAmount }
        self.fields = NumericFieldStore([
            .amount: amount, .chamferAngle: "45", .extrudeDraftAngle: "0", .endOffset: "0", .columns: "2", .rows: "1",
            .columnSpacing: "15", .rowSpacing: "15", .gridAngle: "0", .instances: "6",
            .patternCenterX: "0", .patternCenterY: "0", .sweep: "360",
            .rotation(0): "0", .rotation(1): "0", .rotation(2): "0",
            .translation(0): "0", .translation(1): "0", .translation(2): "0",
            .pivot(0): "0", .pivot(1): "0", .pivot(2): "0",
            .alignmentGap: "0", .alignmentTwist: "0", .threadStartOffset: "0",
        ], originals: originals)
        if kind == .repeatFeature { fields[.rows] = "2" }
    }

    var storedAmount: Double? { get { fields.originals[.amount] } set { fields.originals[.amount] = newValue } }
    mutating func loadFittedPart(_ parameters: FittedPartParameters?, unit: LengthUnit) {
        fittedPartKind = parameters?.kind ?? .enclosure; fittedPartFollowsSource = parameters?.followsSource ?? true
        fittedPartFixedPlacement = parameters?.fixedPlacement
        fields.load([(.fitClearance, parameters?.clearance ?? 1), (.amount, parameters?.thickness ?? 2)], unit: unit)
    }
    mutating func loadThreadDimensions(_ values: ThreadParameters?, unit: LengthUnit) {
        threadSize = values?.size; threadHand = values?.hand ?? .right; hasThreadStartOffset = values?.startOffset != nil
        fields.load([(.threadDiameter, values?.nominalDiameter ?? 10), (.threadPitch, values?.pitch ?? 1.5),
                     (.threadLength, values?.length ?? 6), (.threadStartOffset, values?.startOffset ?? 0)], unit: unit)
    }
    mutating func setThreadSize(_ size: HolePreset.Size?, unit: LengthUnit) {
        guard threadSize != size else { return }
        threadSize = size
        guard let size else { return }
        hasThreadStartOffset = true
        fields.replace(.threadDiameter, with: size.nominalDiameter, unit: unit)
        fields.replace(.threadPitch, with: size.pitch, unit: unit)
    }
    mutating func setThreadEntryRelief(_ enabled: Bool, unit: LengthUnit) {
        guard enabled || !threadReliefRequired else { return }
        hasThreadStartOffset = enabled
        if !enabled { fields.replace(.threadStartOffset, with: 0, unit: unit) }
    }
    mutating func loadLeadScrew(_ parameters: LeadScrewParameters?, unit: LengthUnit) {
        leadScrewFamily = parameters?.family ?? .trapezoidal; leadScrewHand = parameters?.hand ?? .right
        fields[.leadStarts] = String(parameters?.starts ?? 1)
        fields.load([(.threadDiameter, parameters?.nominalDiameter ?? 8), (.threadPitch, parameters?.pitch ?? 2),
                     (.threadLength, parameters?.length ?? 18)], unit: unit)
    }
    mutating func loadFastenerBlank(_ parameters: SocketHeadFastenerParameters?, unit: LengthUnit, seat: FeatureInput? = nil) {
        fastenerSize = parameters?.size ?? .m3; transformMode = .circularEdges; alignmentFixedReference = seat
        alignmentNormalRelation = parameters?.seatAlignment?.normalRelation ?? .opposed
        fields.load([(.amount, parameters?.length ?? 12), (.alignmentGap, parameters?.seatAlignment?.gap ?? 0)], unit: unit)
        fields.setLoaded(parameters?.seatAlignment?.twist ?? 0, for: .alignmentTwist, ofAngle: true, unit: unit)
    }

    var gearTeeth: String { get { fields[.gearTeeth] } set { fields[.gearTeeth] = newValue } }
    var gearModule: String { get { fields[.gearModule] } set { fields[.gearModule] = newValue } }
    var gearBore: String { get { fields[.gearBore] } set { fields[.gearBore] = newValue } }
    var gearRim: String { get { fields[.gearRim] } set { fields[.gearRim] = newValue } }
    var gearThinning: String { get { fields[.gearThinning] } set { fields[.gearThinning] = newValue } }
    var gearPhase: String { get { fields[.gearPhase] } set { fields[.gearPhase] = newValue } }
    var gearPressure: String { get { fields[.gearPressure] } set { fields[.gearPressure] = newValue } }
    var gearProfileShift: String { get { fields[.gearProfileShift] } set { fields[.gearProfileShift] = newValue } }
    var gearHelix: String { get { fields[.gearHelix] } set { fields[.gearHelix] = newValue } }
    var rackBase: String { get { fields[.rackBase] } set { fields[.rackBase] = newValue } }
    var rackTravel: String { get { fields[.rackTravel] } set { fields[.rackTravel] = newValue } }
    var rackLeftExtension: String { get { fields[.rackLeftExtension] } set { fields[.rackLeftExtension] = newValue } }
    var rackRightExtension: String { get { fields[.rackRightExtension] } set { fields[.rackRightExtension] = newValue } }

    var gearTeethRange: ClosedRange<Int> {
        if kind == .gearRack { return GearRackParameters.teethRange }
        return internalGear ? SpurGearParameters.internalTeethRange : SpurGearParameters.teethRange
    }

    var gearPressureRange: ClosedRange<Double> {
        kind == .gearRack ? GearRackParameters.pressureAngleRange : SpurGearParameters.pressureAngleRange
    }

    func gearHelixLimit(unit: LengthUnit) -> Double {
        if kind == .gearRack { return GearRackParameters.helixAngleRange.upperBound }
        guard let teeth = try? fields.count(gearTeeth, field: .gearTeeth, unit: unit), gearTeethRange.contains(teeth),
              let module = try? dimensionValue(.gearModule, unit: unit), SpurGearParameters.moduleRange.contains(module),
              let width = try? dimensionValue(.amount, unit: unit), SpurGearParameters.faceWidthRange.contains(width)
        else { return SpurGearParameters.helixAngleRange.upperBound }
        return SpurGearParameters.maximumHelixAngle(pitchDiameter: Double(teeth) * module, faceWidth: width,
                                                     herringbone: herringbone,
                                                     apexDistance: bevelMateTeeth.map { Double($0) * module / 2 })
    }

    mutating func loadSpurGear(_ parameters: SpurGearParameters?, unit: LengthUnit) {
        internalGear = parameters?.isInternal ?? false; bevelMateTeeth = parameters?.bevelMateTeeth
        wormStarts = parameters?.wormStarts; gearKeyway = parameters?.keyway != nil
        gearHub = parameters?.hub != nil; gearSpokes = parameters?.spokes != nil
        if let spokes = parameters?.spokes { loadSpokes(spokes, unit: unit) }
        herringbone = parameters?.herringbone ?? false; suggestedHelix = nil; ringSeed = nil
        gearTeeth = String(parameters?.teeth ?? 24); gearProfileShift = Self.numberText(parameters?.profileShift ?? 0)
        fields.load([(.gearHubDiameter, parameters?.hub?.diameter ?? 20), (.gearHubStart, parameters?.hub?.start ?? 0),
                     (.gearHubEnd, parameters?.hub?.end ?? 5), (.gearKeyWidth, parameters?.keyway?.width ?? 3),
                     (.gearKeyDepth, parameters?.keyway?.depth ?? 1.5), (.gearModule, parameters?.module ?? 2),
                     (.amount, parameters?.faceWidth ?? 8), (.gearBore, parameters?.boreDiameter ?? 10),
                     (.gearRim, parameters?.rimThickness ?? 5), (.gearThinning, parameters?.toothThinning ?? 0)], unit: unit)
        fields.load([(.gearKeyAngle, parameters?.keyway?.angle ?? 0), (.gearPhase, parameters?.phase ?? 0),
                     (.gearHelix, parameters?.helixAngle ?? 0),
                     (.gearPressure, parameters?.pressureAngleRadians ?? SpurGearParameters.pressureAngle)], ofAngle: true, unit: unit)
    }

    private mutating func loadSpokes(_ spokes: SpurGearParameters.Spokes, unit: LengthUnit) {
        fields[.gearSpokeCount] = String(spokes.count)
        fields.load([(.gearSpokeWidth, spokes.width), (.gearSpokeInner, spokes.innerDiameter),
                     (.gearSpokeOuter, spokes.outerDiameter), (.gearSpokeRadius, spokes.cornerRadius)], unit: unit)
        fields.setLoaded(spokes.angle, for: .gearSpokeAngle, ofAngle: true, unit: unit)
    }

    mutating func setGearSpokes(_ enabled: Bool, unit: LengthUnit) {
        if enabled && fields[.gearSpokeCount].isEmpty {
            let blank = try? resolvedSpurGear(unit: unit), root = blank?.rootDiameter ?? 43, bore = blank?.boreDiameter ?? 0
            let seat = blank?.keyway.map { hypot(bore + 2 * $0.depth, $0.width) } ?? bore
            let inner = max(root * 0.45, (blank?.hub?.diameter ?? seat) + max(0.3, root * 0.04)), outer = root * 0.88
            fields[.gearSpokeCount] = "6"
            fields.load([(.gearSpokeWidth, max(0.1, root * 0.08)), (.gearSpokeInner, inner), (.gearSpokeOuter, outer),
                         (.gearSpokeRadius, max(0.1, min(root * 0.03, (outer - inner) / 8)))], unit: unit)
            fields.setLoaded(0, for: .gearSpokeAngle, ofAngle: true, unit: unit)
        }
        gearSpokes = enabled
    }

    mutating func setHerringbone(_ enabled: Bool, unit: LengthUnit) {
        guard kind.usesGearDimensions, enabled != herringbone else { return }
        herringbone = enabled
        if enabled {
            // Only seed a literal zero. A driving expression can pass through straight teeth.
            guard fields.formula(for: gearHelix, field: .gearHelix) == nil,
                  Dimensions.isDimensionLiteral(gearHelix, kind: .angle, unit: unit),
                  (try? dimensionValue(.gearHelix, unit: unit)) == 0 else { return }
            let degrees = min(20, (gearHelixLimit(unit: unit) * 1800 / .pi).rounded(.down) / 10)
            gearHelix = Self.angleText(degrees * .pi / 180)
            suggestedHelix = gearHelix
        } else {
            if gearHelix == suggestedHelix { gearHelix = Self.angleText(0) }
            suggestedHelix = nil
        }
    }

    mutating func setInternalGear(_ enabled: Bool, unit: LengthUnit) {
        guard kind == .spurGear, enabled != internalGear else { return }
        internalGear = enabled
        if enabled {
            bevelMateTeeth = nil
            wormStarts = nil
            guard fields.formula(for: gearTeeth, field: .gearTeeth) == nil,
                  Dimensions.isDimensionLiteral(gearTeeth, kind: .number, unit: unit),
                  let count = Dimensions.integer(gearTeeth), SpurGearParameters.teethRange.contains(count) else { return }
            // A shallow pressure angle needs more teeth. Ask the same validator as the preview.
            let lower = max(count, gearTeethRange.lowerBound)
            var candidate = self
            let seed = (lower...gearTeethRange.upperBound).first { teeth in
                candidate.gearTeeth = String(teeth)
                return (try? candidate.resolvedSpurGear(unit: unit)) != nil
            } ?? lower
            guard seed != count else { return }
            ringSeed = RingSeed(externalTeeth: gearTeeth, ringTeeth: String(seed))
            gearTeeth = String(seed)
        } else {
            if let ringSeed, gearTeeth == ringSeed.ringTeeth { gearTeeth = ringSeed.externalTeeth }
            ringSeed = nil
        }
    }

    func resolvedSpurGear(unit: LengthUnit, includeBore: Bool = true) throws -> SpurGearParameters {
        var spokes: SpurGearParameters.Spokes?
        if !internalGear && gearSpokes {
            spokes = try .init(count: fields.count(fields[.gearSpokeCount], field: .gearSpokeCount, unit: unit),
                               width: dimensionValue(.gearSpokeWidth, unit: unit),
                               innerDiameter: dimensionValue(.gearSpokeInner, unit: unit),
                               outerDiameter: dimensionValue(.gearSpokeOuter, unit: unit),
                               cornerRadius: dimensionValue(.gearSpokeRadius, unit: unit),
                               angle: dimensionValue(.gearSpokeAngle, unit: unit))
        }
        var hub: SpurGearParameters.Hub?
        if !internalGear && gearHub {
            hub = try .init(diameter: dimensionValue(.gearHubDiameter, unit: unit),
                            start: dimensionValue(.gearHubStart, unit: unit),
                            end: dimensionValue(.gearHubEnd, unit: unit))
        }
        var keyway: SpurGearParameters.Keyway?
        if includeBore && !internalGear && gearKeyway {
            keyway = try .init(width: dimensionValue(.gearKeyWidth, unit: unit),
                               depth: dimensionValue(.gearKeyDepth, unit: unit),
                               angle: dimensionValue(.gearKeyAngle, unit: unit))
        }
        return try SpurGearParameters(teeth: fields.count(gearTeeth, field: .gearTeeth, unit: unit),
                               module: dimensionValue(.gearModule, unit: unit),
                               faceWidth: dimensionValue(.amount, unit: unit),
                               boreDiameter: includeBore && !internalGear ? dimensionValue(.gearBore, unit: unit) : 0,
                               toothThinning: dimensionValue(.gearThinning, unit: unit),
                               phase: dimensionValue(.gearPhase, unit: unit),
                               rimThickness: internalGear ? dimensionValue(.gearRim, unit: unit) : nil,
                               pressureAngleRadians: dimensionValue(.gearPressure, unit: unit),
                               profileShift: internalGear ? 0 : fields.evaluate(gearProfileShift, field: .gearProfileShift,
                                                                              kind: .number, unit: unit).value,
                               helixAngle: dimensionValue(.gearHelix, unit: unit), herringbone: herringbone,
                               keyway: keyway, hub: hub, spokes: spokes,
                               bevelMateTeeth: bevelMateTeeth, wormStarts: wormStarts)
    }

    mutating func loadGearRack(_ parameters: GearRackParameters?, unit: LengthUnit) {
        herringbone = parameters?.herringbone ?? false; suggestedHelix = nil; gearTeeth = String(parameters?.teeth ?? 20)
        fields.load([(.gearModule, parameters?.module ?? 2), (.amount, parameters?.faceWidth ?? 8),
                     (.rackBase, parameters?.baseThickness ?? 6), (.gearThinning, parameters?.toothThinning ?? 0),
                     (.rackTravel, parameters?.travel ?? 0), (.rackLeftExtension, parameters?.leftExtension ?? 0),
                     (.rackRightExtension, parameters?.rightExtension ?? 0)], unit: unit)
        fields.load([(.gearHelix, parameters?.helixAngle ?? 0),
                     (.gearPressure, parameters?.pressureAngleRadians ?? GearRackParameters.pressureAngle)], ofAngle: true, unit: unit)
    }

    func resolvedGearRack(unit: LengthUnit) throws -> GearRackParameters {
        try GearRackParameters(teeth: fields.count(gearTeeth, field: .gearTeeth, unit: unit),
                               module: dimensionValue(.gearModule, unit: unit),
                               faceWidth: dimensionValue(.amount, unit: unit),
                               baseThickness: dimensionValue(.rackBase, unit: unit),
                               toothThinning: dimensionValue(.gearThinning, unit: unit),
                               travel: dimensionValue(.rackTravel, unit: unit),
                               pressureAngleRadians: dimensionValue(.gearPressure, unit: unit),
                               leftExtension: dimensionValue(.rackLeftExtension, unit: unit),
                               rightExtension: dimensionValue(.rackRightExtension, unit: unit),
                               helixAngle: dimensionValue(.gearHelix, unit: unit), herringbone: herringbone)
    }

    var coilDiameter: String { get { fields[.coilDiameter] } set { fields[.coilDiameter] = newValue } }
    var coilEndDiameter: String { get { fields[.coilEndDiameter] } set { fields[.coilEndDiameter] = newValue } }
    var coilWire: String { get { fields[.coilWire] } set { fields[.coilWire] = newValue } }
    var coilWall: String { get { fields[.coilWall] } set { fields[.coilWall] = newValue } }
    var coilStripThickness: String { get { fields[.coilStripThickness] } set { fields[.coilStripThickness] = newValue } }
    var coilPitch: String { get { fields[.coilPitch] } set { fields[.coilPitch] = newValue } }
    var coilEndPitch: String { get { fields[.coilEndPitch] } set { fields[.coilEndPitch] = newValue } }
    var coilTurns: String { get { fields[.coilTurns] } set { fields[.coilTurns] = newValue } }
    var coilPhase: String { get { fields[.coilPhase] } set { fields[.coilPhase] = newValue } }

    mutating func loadHelicalCoil(_ parameters: HelicalCoilParameters?, unit: LengthUnit) {
        let diameter = parameters?.wireDiameter ?? 3
        coilSection = parameters.map(CoilSection.init) ?? .wire; inactiveCoilSize = nil
        roundCoilTapered = parameters?.endMeanDiameter != nil; roundCoilVariablePitch = parameters?.endPitch != nil
        fields.load([(.coilDiameter, parameters?.meanDiameter ?? 24), (.coilWire, diameter),
                     (.coilWall, parameters?.wallThickness ?? min(0.5, diameter / 4)), (.coilPitch, parameters?.pitch ?? 6)], unit: unit)
        fields.loadOptional(parameters?.endMeanDiameter, for: .coilEndDiameter, unit: unit)
        fields.loadOptional(parameters?.stripThickness, for: .coilStripThickness, unit: unit)
        fields.loadOptional(parameters?.endPitch, for: .coilEndPitch, unit: unit)
        coilTurns = Self.numberText(parameters?.turns ?? 6); coilHand = parameters?.hand ?? .right
        fields.setLoaded(parameters?.phase ?? 0, for: .coilPhase, ofAngle: true, unit: unit)
    }

    mutating func setCoilTapered(_ enabled: Bool, unit: LengthUnit) {
        guard kind == .helicalCoil, coilSection != .strip, enabled != coilTapered else { return }
        roundCoilTapered = enabled
        // Seed only once. Comparing cylindrical and tapered shapes must preserve an edited end formula.
        guard enabled, coilEndDiameter.isEmpty else { return }
        let range = HelicalCoilParameters.meanDiameterRange
        let start = (try? dimensionValue(.coilDiameter, unit: unit)).flatMap { range.contains($0) ? $0 : nil } ?? 24
        let wire = (try? dimensionValue(.coilWire, unit: unit)) ?? 0
        let minimum = max(range.lowerBound, 2 * wire)
        let end = start * 2 / 3
        fields.setLoaded(end >= minimum ? end : min(start * 1.5, range.upperBound), for: .coilEndDiameter, unit: unit)
    }

    mutating func setCoilVariablePitch(_ enabled: Bool, unit: LengthUnit) {
        guard kind == .helicalCoil, coilSection != .strip, enabled != coilVariablePitch else { return }
        roundCoilVariablePitch = enabled
        guard enabled, coilEndPitch.isEmpty else { return }
        let range = HelicalCoilParameters.pitchRange
        let start = (try? dimensionValue(.coilPitch, unit: unit)).flatMap { range.contains($0) ? $0 : nil } ?? 6
        // Prefer opening the winding. Try closing it near the rise limit, then keep the
        // existing shape if either change would exceed the slope or clearance limits.
        for end in [min(start * 1.5, range.upperBound), max(start * 2 / 3, range.lowerBound)] where end != start {
            fields.setLoaded(end, for: .coilEndPitch, unit: unit)
            if (try? resolvedHelicalCoil(unit: unit)) != nil { return }
        }
        fields.setLoaded(start, for: .coilEndPitch, unit: unit)
    }

    mutating func setCoilHollow(_ enabled: Bool, unit: LengthUnit) {
        setCoilSection(enabled ? .tube : .wire, unit: unit)
    }

    mutating func setCoilSection(_ section: CoilSection, unit: LengthUnit) {
        guard kind == .helicalCoil, section != coilSection else { return }
        if (section == .strip) != (coilSection == .strip) {
            // Width and diameter share a feature field. Keep separate values and formulas while comparing sections.
            let previous = fields.savedValue(.coilWire)
            if let inactiveCoilSize {
                fields.restore(inactiveCoilSize, for: .coilWire)
            } else {
                let source = (try? dimensionValue(.coilWire, unit: unit)) ?? 3
                let pitch = (try? dimensionValue(.coilPitch, unit: unit)) ?? 6
                let mean = (try? dimensionValue(.coilDiameter, unit: unit)) ?? 24
                let range = HelicalCoilParameters.wireDiameterRange
                let upper = min(range.upperBound, mean / 2, section == .strip ? source : min(source, pitch / 2))
                let size = max(range.lowerBound, upper)
                fields.restore(.init(text: Dimensions.format(size, unit: unit), original: size, exact: nil, formula: nil),
                               for: .coilWire)
                if section == .strip {
                    let thickness = max(range.lowerBound, min(size / 3, pitch / 3, 1))
                    fields.setLoaded(thickness, for: .coilStripThickness, unit: unit)
                }
            }
            inactiveCoilSize = previous
        }
        coilSection = section
        // Keep edits while comparing sections. Only Hollow Tube saves the wall and its formula.
        guard coilHollow, fields.formula(for: coilWall, field: .coilWall) == nil,
              Dimensions.isDimensionLiteral(coilWall, kind: .length, unit: unit),
              let diameter = try? dimensionValue(.coilWire, unit: unit),
              HelicalCoilParameters.wireDiameterRange.contains(diameter) else { return }
        let range = HelicalCoilParameters.wallThicknessRange(wireDiameter: diameter)
        if let current = try? dimensionValue(.coilWall, unit: unit), range.contains(current) { return }
        fields.reset([.coilWall])
        fields.setLoaded(min(0.5, diameter / 4), for: .coilWall, unit: unit)
    }

    func coilTurnCount(unit: LengthUnit) throws -> Double {
        try fields.evaluate(coilTurns, field: .coilTurns, kind: .number, unit: unit).value
    }

    func resolvedHelicalCoil(unit: LengthUnit) throws -> HelicalCoilParameters {
        try HelicalCoilParameters(meanDiameter: dimensionValue(.coilDiameter, unit: unit),
                                  wireDiameter: dimensionValue(.coilWire, unit: unit),
                                  pitch: dimensionValue(.coilPitch, unit: unit),
                                  turns: coilTurnCount(unit: unit), hand: coilHand,
                                  phase: dimensionValue(.coilPhase, unit: unit),
                                  wallThickness: coilHollow ? dimensionValue(.coilWall, unit: unit) : nil,
                                  endMeanDiameter: coilTapered ? dimensionValue(.coilEndDiameter, unit: unit) : nil,
                                  endPitch: coilVariablePitch ? dimensionValue(.coilEndPitch, unit: unit) : nil,
                                  stripThickness: coilSection == .strip ? dimensionValue(.coilStripThickness, unit: unit) : nil)
    }

    mutating func setHolePreset(_ preset: HolePreset?, unit: LengthUnit) {
        guard let current = hole, current.preset != preset else { return }
        if let preset {
            let driven: [ModelInputError.Field] = preset.socketHeadEntrance == nil
                ? [.diameter] : [.diameter, .entranceDiameter, .entranceDepth, .entranceAngle]
            for field in driven {
                fields.formulas[field] = nil
                hole?.fields.formulas[field] = nil
            }
            hole?.fields.reset(driven)
            hole?.applyPreset(preset, unit: unit)
        } else { clearHolePreset() }
    }

    fileprivate mutating func clearHolePreset() {
        guard hole?.preset != nil else { return }
        fields.formulas[.diameter] = nil
        hole?.clearPreset()
    }
    mutating func loadMatchingNut(_ parameters: MatchingNutParameters, unit: LengthUnit) {
        fields.setLoaded(parameters.length, for: .threadLength, unit: unit)
        fields.setLoaded(parameters.radialClearance, for: .nutClearance, unit: unit)
    }
    mutating func suggestMatchingNutDimensions(for screw: LeadScrewParameters, unit: LengthUnit) {
        let length = min(5 * screw.pitch, max(4.75 * screw.pitch, screw.length - screw.pitch))
        let suggestions: [(ModelInputError.Field, Double)] = [(.threadLength, length), (.nutClearance, 0.05 * screw.pitch)]
        for (field, value) in suggestions {
            if let original = fields.originals[field] {
                guard fields[field] == Dimensions.format(original, unit: unit) else { continue }
            } else if !fields[field].isEmpty { continue }
            fields.reset([field])
            fields.setLoaded(value, for: field, unit: unit)
        }
    }
    var storedThinWallThickness: Double? { get { fields.originals[.thinWallThickness] } set { fields.originals[.thinWallThickness] = newValue } }
    var storedStartOffset: Double? { get { fields.originals[.startOffset] } set { fields.originals[.startOffset] = newValue } }
    mutating func loadEndOffset(_ offset: Double, unit: LengthUnit) {
        fields.setLoaded(offset, for: .endOffset, unit: unit)
    }
    var storedReverseDistance: Double? { get { fields.originals[.reverseDistance] } set { fields.originals[.reverseDistance] = newValue } }
    mutating func loadExtrudeDraftAngle(_ angle: Double, unit: LengthUnit) {
        fields.setLoaded(angle, for: .extrudeDraftAngle, ofAngle: true, unit: unit)
    }
    var storedFilletEndRadius: Double? { get { fields.originals[.filletEndRadius] } set { fields.originals[.filletEndRadius] = newValue } }
    var storedOtherChamferDistance: Double? { get { fields.originals[.otherChamferDistance] } set { fields.originals[.otherChamferDistance] = newValue } }
    var storedChamferAngle: Double? { get { fields.originals[.chamferAngle] } set { fields.originals[.chamferAngle] = newValue } }
    var amount: String { get { fields[.amount] } set { fields[.amount] = newValue } }
    var thinWallThickness: String { get { fields[.thinWallThickness] } set { fields[.thinWallThickness] = newValue } }
    var startOffset: String { get { fields[.startOffset] } set { fields[.startOffset] = newValue } }
    var endOffset: String { get { fields[.endOffset] } set { fields[.endOffset] = newValue } }
    var reverseDistance: String { get { fields[.reverseDistance] } set { fields[.reverseDistance] = newValue } }
    var reverseAngle: String { get { fields[.reverseAngle] } set { fields[.reverseAngle] = newValue } }
    var filletEndRadius: String { get { fields[.filletEndRadius] } set { fields[.filletEndRadius] = newValue } }
    var filletMiddleRadius: String { get { fields[.filletMiddleRadius] } set { fields[.filletMiddleRadius] = newValue } }
    var filletMiddlePercent: String { get { fields[.filletMiddlePercent] } set { fields[.filletMiddlePercent] = newValue } }
    mutating func loadFilletStations(_ stations: [VariableFilletParameters.Middle], unit: LengthUnit) {
        for index in 0..<filletStationCount { clearFilletStation(at: index) }
        filletStationCount = stations.count
        for (index, station) in stations.enumerated() {
            setFilletStation(station, at: index, unit: unit)
        }
    }

    private func filletStation(at index: Int, unit: LengthUnit) throws -> VariableFilletParameters.Middle {
        let field = ModelInputError.Field.filletPercent(at: index)
        return try .init(radius: dimensionValue(.filletRadius(at: index), unit: unit),
                         percent: fields.evaluate(fields[field], field: field, kind: .number, unit: unit).value)
    }

    func suggestedFilletStation(at index: Int, unit: LengthUnit) -> VariableFilletParameters.Middle? {
        guard kind == .fillet, variableFillet, (0...filletStationCount).contains(index),
              filletStationCount < VariableFilletParameters.maxStations else { return nil }
        let left: VariableFilletParameters.Middle
        let right: VariableFilletParameters.Middle
        do {
            left = index == 0 ? .init(radius: try dimensionValue(.amount, unit: unit), percent: 0)
                : try filletStation(at: index - 1, unit: unit)
            right = index == filletStationCount ? .init(radius: try dimensionValue(.filletEndRadius, unit: unit), percent: 100)
                : try filletStation(at: index, unit: unit)
        } catch { return nil }
        let range = VariableFilletParameters.percentRange
        var percent = (left.percent + right.percent) / 2
        if percent > range.upperBound { percent = (left.percent + range.upperBound) / 2 }
        if percent < range.lowerBound { percent = (range.lowerBound + right.percent) / 2 }
        guard range.contains(percent), left.percent < percent, percent < right.percent else { return nil }
        let fraction = (percent - left.percent) / (right.percent - left.percent)
        return .init(radius: left.radius + (right.radius - left.radius) * fraction, percent: percent)
    }

    mutating func insertFilletStation(at index: Int, unit: LengthUnit) {
        guard let station = suggestedFilletStation(at: index, unit: unit) else { return }
        for source in (index..<filletStationCount).reversed() {
            copyFilletStation(from: source, to: source + 1)
        }
        clearFilletStation(at: index)
        setFilletStation(station, at: index, unit: unit)
        filletStationCount += 1
    }

    mutating func removeFilletStation(at index: Int) {
        guard (0..<filletStationCount).contains(index) else { return }
        for source in (index + 1)..<filletStationCount {
            copyFilletStation(from: source, to: source - 1)
        }
        filletStationCount -= 1
        clearFilletStation(at: filletStationCount)
    }

    private mutating func setFilletStation(_ station: VariableFilletParameters.Middle, at index: Int, unit: LengthUnit) {
        fields.setLoaded(station.radius, for: .filletRadius(at: index), unit: unit)
        fields[.filletPercent(at: index)] = Self.numberText(station.percent)
    }

    private mutating func copyFilletStation(from source: Int, to destination: Int) {
        // Move the authored units, parameter bindings and unrounded values with both fields.
        fields.copy(.filletRadius(at: source), to: .filletRadius(at: destination))
        fields.copy(.filletPercent(at: source), to: .filletPercent(at: destination))
    }

    private mutating func clearFilletStation(at index: Int) {
        fields.clear([.filletRadius(at: index), .filletPercent(at: index)])
    }
    var otherChamferDistance: String { get { fields[.otherChamferDistance] } set { fields[.otherChamferDistance] = newValue } }
    var chamferAngle: String { get { fields[.chamferAngle] } set { fields[.chamferAngle] = newValue } }
    var shellFloorThickness: String { get { fields[.floorThickness] } set { fields[.floorThickness] = newValue } }
    var shellOutwardThickness: String { get { fields[.outwardThickness] } set { fields[.outwardThickness] = newValue } }
    var patternColumns: String { get { fields[.columns] } set { fields[.columns] = newValue } }
    var patternRows: String { get { fields[.rows] } set { fields[.rows] = newValue } }
    var columnSpacing: String { get { fields[.columnSpacing] } set { fields[.columnSpacing] = newValue } }
    var rowSpacing: String { get { fields[.rowSpacing] } set { fields[.rowSpacing] = newValue } }
    var gridAngle: String { get { fields[.gridAngle] } set { fields[.gridAngle] = newValue } }
    var circularCount: String { get { fields[.instances] } set { fields[.instances] = newValue } }
    var circularCenterX: String { get { fields[.patternCenterX] } set { fields[.patternCenterX] = newValue } }
    var circularCenterY: String { get { fields[.patternCenterY] } set { fields[.patternCenterY] = newValue } }
    var circularSweep: String { get { fields[.sweep] } set { fields[.sweep] = newValue } }
    var axialStep: String { get { fields[.axialStep] } set { fields[.axialStep] = newValue } }
    var alignmentGap: String { get { fields[.alignmentGap] } set { fields[.alignmentGap] = newValue } }
    var alignmentTwist: String { get { fields[.alignmentTwist] } set { fields[.alignmentTwist] = newValue } }
    var rotation: [String] {
        get { (0..<3).map { fields[.rotation($0)] } }
        set { for i in 0..<min(3, newValue.count) { fields[.rotation(i)] = newValue[i] } }
    }
    var translation: [String] {
        get { (0..<3).map { fields[.translation($0)] } }
        set { for i in 0..<min(3, newValue.count) { fields[.translation(i)] = newValue[i] } }
    }

    mutating func loadTransformPivot(_ pivot: RigidTransform.Pivot?, unit: LengthUnit) {
        transformPivot = TransformPivot(pivot)
        if case .custom(let point)? = pivot {
            for axis in 0..<3 { fields.setLoaded(point[axis], for: .pivot(axis), unit: unit) }
        }
    }

    func customTransformPivot(unit: LengthUnit) throws -> SIMD3<Double> {
        try SIMD3((0..<3).map { axis in
            let coordinate = try dimensionValue(.pivot(axis), unit: unit)
            guard RigidTransform.pivotRange.contains(coordinate) else {
                throw ModelInputError("Enter a pivot coordinate from −100,000 to 100,000 mm.", fields: .pivot(axis))
            }
            return coordinate
        })
    }
    var tool: BodyVersion? {
        get { booleanTools.first }
        set {
            if let newValue { if booleanTools.isEmpty { booleanTools.append(newValue) } else { booleanTools[0] = newValue } }
            else if !booleanTools.isEmpty { booleanTools.removeFirst() }
        }
    }

    var editingProfile: CADID? {
        if kind == .sweep, sweep.picking == .path { return sweep.pathSketch }
        return kind == .loft ? (loftProfiles.indices.contains(loftSectionIndex) ? loftProfiles[loftSectionIndex] : nil) : profile
    }
    var edges: [String] {
        get { edgeSlots.map(\.key) }
        set { edgeSlots = target.map { body in newValue.map { EdgeSlot(body: body, key: $0) } } ?? [] }
    }
    var usesChamferReferenceFace: Bool { kind == .chamfer && chamferMethod != .symmetric }
    var bodyPatternFrame: SketchFrame? { patternFace == nil ? SketchFrame(patternPlane) : patternFaceFrame }
    var bodyPatternCoordinateSpace: SketchCoordinateSpace { patternFace == nil ? .datum : .planarFace }
    var joinsPatternSource: Bool { kind.patternsBodies && patternResult == .joinSource }
    var joinsMirrorSource: Bool { kind == .bodyMirror && mirrorResult == .joinSource }
    var joinsCopySource: Bool { joinsMirrorSource || joinsPatternSource }
    var alignsReferences: Bool { transformMode != .axes }
    var usesAlignmentControls: Bool { alignsReferences && (kind == .transform || kind == .fastenerBlank) }
    var solidPlaneDatum: DatumPlane? { if case .datum(let plane) = solidPlane { plane } else { nil } }
    var splitSketchPlane: CADID? {
        guard kind == .bodySplit, case .profile(let sketch) = solidPlane else { return nil }
        return sketch
    }

    var modelFaceSupport: FeatureInput? {
        if kind.usesSolidPlane { return solidPlane }
        if kind == .bodyPattern { return patternFace }
        if kind == .shell, !sealedShell, let target, let shellOpening { return .face(target, shellOpening) }
        if kind == .draft, let target, let draftNeutral { return .face(target, draftNeutral) }
        if usesChamferReferenceFace, let target, let chamferReferenceFace { return .face(target, chamferReferenceFace) }
        return isToFace ? endFace : hole?.support
    }

    var acceptsSweepExtent: Bool { kind == .extrude || kind == .cut }
    var acceptsThinWall: Bool { acceptsSweepExtent || kind == .revolve }
    var acceptsSelectedContours: Bool { acceptsThinWall && !usesThinWall }
    enum ProfileGeometryMode: String { case whole = "Whole Sketch", contours = "Selected Contours", region = "Selected Region" }
    var sketchHandoffFaceTarget: BodyVersion? {
        if case .face(let target) = sketchHandoff { return target }
        return nil
    }
    var awaitsSketchHandoffChoice: Bool {
        guard sketchHandoff != nil else { return false }
        return (usesProfileRegion && profileRegion == nil) || profileCurveIDs?.isEmpty == true
            || (sketchHandoffFaceTarget != nil && mode == .newBody)
    }
    var profileGeometryMode: ProfileGeometryMode {
        if usesProfileRegion { return .region }
        return profileCurveIDs != nil ? .contours : .whole
    }
    var isExtrudedCut: Bool { kind == .cut || (kind == .extrude && mode == .cut) }
    var isProfileCut: Bool { isExtrudedCut || (kind == .revolve && mode == .cut) }
    var isScopedProfileCut: Bool { isProfileCut && usesMultipleCutTargets }
    var isProfileJoin: Bool { (kind == .extrude || kind == .revolve) && mode == .join }
    var isScopedProfileJoin: Bool { isProfileJoin && usesMultipleJoinTargets }
    var isScopedProfileOperation: Bool { isScopedProfileCut || isScopedProfileJoin }
    var profileOperationTargets: [BodyVersion] {
        if isScopedProfileJoin { return profileJoinTargets }
        return isScopedProfileCut ? profileCutTargets : []
    }
    var supportsMultipleProfileCutTargets: Bool { isProfileCut && (kind == .revolve || sweepExtent != .toFace) }
    var supportsMultipleProfileJoinTargets: Bool { isProfileJoin && (kind == .revolve || sweepExtent == .distance) }
    var canCaptureProfileCutTargets: Bool { supportsMultipleProfileCutTargets && hasProfileCaptureInputs }
    var canCaptureProfileJoinTargets: Bool { supportsMultipleProfileJoinTargets && hasProfileCaptureInputs }
    var canCaptureSketchHoleTargets: Bool {
        enabled && isSketchPlaneHole && hole?.layoutSketch != nil && hole?.usesSketchCenters == true
            && hole?.sketchCenters.isEmpty == false && hole?.depthKind != .toFace
    }
    private var hasProfileCaptureInputs: Bool {
        guard enabled, profile != nil,
              !acceptsSelectedContours || (profileCurveIDs?.isEmpty != true && (!usesProfileRegion || profileRegion != nil)) else { return false }
        if kind == .revolve {
            if revolveAxisSource == .constructionLine { return axis != nil }
            if revolveAxisSource == .referenceEdge { return revolveAxisEdge != nil }
        }
        return true
    }
    var supportsProfilePattern: Bool { kind == .cut || ((kind == .extrude || kind == .revolve) && mode != .newBody) }
    var sweepExtent: ExtrudeParameters.Extent { extent == .throughAll && !isExtrudedCut ? .distance : extent }
    var usesTwoSidedDepth: Bool { acceptsSweepExtent && sweepExtent == .distance && direction == .twoSides }
    var acceptsExtrudeDraftAngle: Bool {
        acceptsSweepExtent && sweepExtent == .distance && direction.supportsDraftAngle && !usesThinWall
    }
    var hasInactiveExtrudeDraftAngle: Bool { acceptsSweepExtent && !acceptsExtrudeDraftAngle && fields[.extrudeDraftAngle] != "0" }
    var isThroughCut: Bool { sweepExtent == .throughAll }
    var isToFace: Bool { (acceptsSweepExtent && sweepExtent == .toFace) || (!isSketchPlaneHole && hole?.depthKind == .toFace) }
    var endFaceField: ModelInputError.Field { kind == .hole ? .endFace : .support }
    var picksModelFace: Bool {
        kind.usesSolidPlane || kind == .bodyPattern || (kind == .shell && !sealedShell) || kind == .draft || isToFace
            || usesAlignmentControls || usesChamferReferenceFace
    }
    var usesHoleSketchCenters: Bool { kind == .hole && hole?.usesSketchCenters == true }
    var isSketchPlaneHole: Bool { kind == .hole && hole?.sketchDirection != nil }
    var supportsMultipleHoleTargets: Bool { kind == .hole && !isSketchPlaneHole && hole.map { $0.depthKind != .toFace } == true }
    var isScopedHole: Bool { supportsMultipleHoleTargets && usesMultipleHoleTargets }
    var holeTargetVersions: [BodyVersion] {
        if isSketchPlaneHole { return sketchHoleTargets }
        guard kind == .hole, let target else { return [] }
        return [target] + (isScopedHole ? additionalHoleTargets : [])
    }
    var supportsPattern: Bool { supportsProfilePattern || (kind == .hole && !usesHoleSketchCenters) || kind == .bodyPattern }
    var usesPitchCircle: Bool { supportsPattern && patternKind == .circular && hole?.seedPlacement == .pitchCircle }
    var needsTarget: Bool {
        kind != .leadScrew && kind != .fastenerBlank && kind != .sheetMetal && !kind.usesGearDimensions && kind != .helicalCoil
            && (!kind.usesProfile || kind == .cut || kind.patternsBodies || mode != .newBody)
    }

    func accepts(_ role: BodyRole) -> Bool {
        role == .target ? needsTarget && kind != .hole && kind != .repeatFeature && !isScopedProfileOperation : kind == .boolean
    }

    mutating func loadProfileCutScope(_ feature: Feature) {
        usesMultipleCutTargets = feature.isScopedProfileCut
        profileCutTargets = usesMultipleCutTargets ? feature.profileCutTargets : []
    }

    mutating func loadProfileJoinScope(_ feature: Feature) {
        usesMultipleJoinTargets = feature.isScopedProfileJoin
        profileJoinTargets = usesMultipleJoinTargets ? feature.profileJoinTargets : []
    }

    mutating func loadHoleScope(_ feature: Feature) {
        sketchHoleTargets = feature.isSketchPlaneHole ? feature.holeTargets : []
        if feature.isSketchPlaneHole {
            usesMultipleHoleTargets = false
            additionalHoleTargets = []
            return
        }
        usesMultipleHoleTargets = feature.isScopedHole
        additionalHoleTargets = usesMultipleHoleTargets ? Array(feature.holeTargets.dropFirst()) : []
    }

    mutating func loadFeatureRepeat(_ feature: Feature, unit: LengthUnit) {
        guard case .repeatFeature(let parameters) = feature.parameters else { return }
        repeatSource = feature.repeatSourceID
        repeatTargets = feature.repeatTargets
        repeatMode = parameters.mode
        repeatArrangement = parameters.arrangement
        fields.setLoaded(parameters.gridAngle, for: .gridAngle, ofAngle: true, unit: unit)
        let count = String(parameters.count)
        switch parameters.arrangement {
        case .linearX:
            patternColumns = count
            fields.setLoaded(parameters.spacing, for: .columnSpacing, unit: unit)
        case .linearY:
            patternRows = count
            fields.setLoaded(parameters.spacing, for: .rowSpacing, unit: unit)
        case .circular:
            circularCount = count
            fields.setLoaded(parameters.center.x, for: .patternCenterX, unit: unit)
            fields.setLoaded(parameters.center.y, for: .patternCenterY, unit: unit)
            fields.setLoaded(parameters.sweep, for: .sweep, ofAngle: true, unit: unit)
        }
    }

    var repeatCountField: ModelInputError.Field {
        switch repeatArrangement { case .linearX: .columns; case .linearY: .rows; case .circular: .instances }
    }

    var repeatCenterHasExpressions: Bool { repeatHandleHasFormula(.center, unit: .mm) }

    var repeatSpacingField: ModelInputError.Field { repeatArrangement == .linearY ? .rowSpacing : .columnSpacing }

    func repeatHandleHasFormula(_ handle: RepeatArrangementHandle, unit: LengthUnit) -> Bool {
        handle.fields(in: self).contains { field in
            let text = fields[field]
            return fields.formula(for: text, field: field) != nil
                || !Dimensions.isDimensionLiteral(text, kind: isAngle(field) ? .angle : .length, unit: unit)
        }
    }

    mutating func placeRepeatArrangement(_ edit: RepeatArrangementEdit, unit: LengthUnit) {
        guard kind == .repeatFeature, edit.handle.isAvailable(in: repeatArrangement),
              allowsRepeatLiteralPlacement || !repeatHandleHasFormula(edit.handle, unit: unit) else { return }
        let dimensions = edit.handle.fields(in: self)
        var changed = false
        for (field, value) in zip(dimensions, edit.values) {
            guard value.isFinite, let previous = try? dimensionValue(field, unit: unit),
                  abs(previous - value) > 8 * max(1, abs(previous), abs(value)).ulp else { continue }
            fields.type(field)
            fields.formulas[field] = nil
            fields[field] = isAngle(field) ? "\(Self.numberText(value / .pi * 180)) deg" : "\(Self.numberText(value)) mm"
            changed = true
        }
        if changed { allowsRepeatLiteralPlacement = false }
    }

    mutating func placeRepeatCenter(_ center: Point2, unit: LengthUnit) {
        guard kind == .repeatFeature, repeatArrangement == .circular,
              !repeatCenterHasExpressions || allowsRepeatLiteralPlacement,
              SketchCoordinateSpace.planarFace.contains(center) else { return }
        let coordinates: [(ModelInputError.Field, Double)] = [(.patternCenterX, center.x), (.patternCenterY, center.y)]
        for (field, value) in coordinates {
            if let previous = try? dimensionValue(field, unit: unit),
               abs(previous - value) <= 4 * max(1, abs(previous), abs(value)).ulp { continue }
            fields.formulas[field] = nil
            fields[field] = fields.setExact(value, for: field, ofAngle: false, unit: unit)
        }
        allowsRepeatLiteralPlacement = false
    }

    mutating func setRepeatArrangement(_ arrangement: FeatureRepeatParameters.Arrangement) {
        guard arrangement != repeatArrangement else { return }
        let previousCount = repeatCountField
        if repeatArrangement == .linearX && arrangement == .linearY { fields.copy(.columnSpacing, to: .rowSpacing) }
        if repeatArrangement == .linearY && arrangement == .linearX { fields.copy(.rowSpacing, to: .columnSpacing) }
        repeatArrangement = arrangement
        fields.copy(previousCount, to: repeatCountField)
        allowsRepeatLiteralPlacement = false
    }

    func featureRepeatParameters(unit: LengthUnit) throws -> FeatureRepeatParameters {
        let field = repeatCountField
        let count = try patternCount(fields[field], field: field, unit: unit)
        switch repeatArrangement {
        case .linearX, .linearY:
            return try .init(mode: repeatMode, arrangement: repeatArrangement, count: count,
                             spacing: dimensionValue(repeatSpacingField, unit: unit),
                             gridAngle: dimensionValue(.gridAngle, unit: unit))
        case .circular:
            return try .init(mode: repeatMode, arrangement: .circular, count: count,
                             center: patternCenter(unit: unit), sweep: dimensionValue(.sweep, unit: unit))
        }
    }

    func body(in role: BodyRole) -> BodyVersion? { role == .target ? target : tool }
    func bodyRoleTitle(_ role: BodyRole) -> String {
        guard role == .target else { return role.rawValue }
        if kind == .matchingNut { return "Screw" }
        if kind.createsCopies { return "Source" }
        return kind == .transform && alignsReferences ? "Moving" : role.rawValue
    }
    func alignmentReference(for role: AlignmentRole) -> FeatureInput? { role == .moving ? alignmentMovingReference : alignmentFixedReference }
    func alignmentSelection(_ input: FeatureInput?) -> (body: BodyVersion, key: String)? {
        switch (transformMode, input) {
        case (.faces, .face(let body, let key)?), (.circularEdges, .edge(let body, let key)?): key.isProvenanceKey ? (body, key) : nil
        default: nil
        }
    }

    func missingEdgeIndices(in body: EvaluatedBody) -> [Int] {
        let mesh = body.scene.mesh, available = Set(mesh.edgeReferences.values)
        return edgeSlots.indices.filter {
            edgeSlots[$0].body != body.version || !available.contains(mesh.preferredEdgeReference(edgeSlots[$0].key))
        }
    }

    func resolvedEdgeKeys(in body: EvaluatedBody) -> [String] {
        let missing = Set(missingEdgeIndices(in: body))
        return edgeSlots.indices.filter { !missing.contains($0) }.map { edgeSlots[$0].key }
    }

    var amountLabel: String {
        switch kind {
        case .fillet where variableFillet: "Start Radius"
        case .fillet: "Radius"
        case .chamfer where usesChamferReferenceFace: "Reference face distance"
        case .revolve where revolveSymmetric: "Total angle (degrees)"
        case .revolve where usesTwoSidedRevolve: "Forward angle (degrees)"
        case .revolve, .draft: "Angle (degrees)"
        case .bodyMirror, .bodySplit: "Plane offset"
        case .bodyScale: "Scale factor"
        case .shell where shellMethod == .thickenSymmetric: "Total thickness"
        case .shell where shellMethod == .thickenTwoSided: "Inward thickness"
        case .shell, .sweep, .fittedPart: "Wall thickness"
        case .fastenerBlank: "Length below head"
        case .spurGear, .gearRack: "Face width"
        case .loft: "Section wall thickness"
        case .extrude where sketchHandoff != nil && !usesTwoSidedDepth: mode == .cut ? "Depth" : "Thickness"
        case .extrude, .cut: usesTwoSidedDepth ? "Forward depth" : "Distance"
        default: "Distance"
        }
    }

    func feature(unit: LengthUnit) throws -> Feature {
        try feature(unit: unit, capturingProfileTargets: false)
    }

    /// A transient tool recipe. The native probe supplies upstream candidate stock separately.
    func profileCutCaptureFeature(unit: LengthUnit) throws -> Feature {
        guard enabled, isProfileCut else { throw ModelInputError("Choose an enabled profile cut.", fields: .target) }
        guard supportsMultipleProfileCutTargets else {
            throw ModelInputError("Choose Fixed Depth or Through All to capture intersecting bodies.", fields: .support)
        }
        return try feature(unit: unit, capturingProfileTargets: true)
    }

    func profileJoinCaptureFeature(unit: LengthUnit) throws -> Feature {
        guard enabled, isProfileJoin else { throw ModelInputError("Choose an enabled profile Join.", fields: .target) }
        guard supportsMultipleProfileJoinTargets else {
            throw ModelInputError("Choose Fixed Depth to capture intersecting bodies for this Join.", fields: .support)
        }
        return try feature(unit: unit, capturingProfileTargets: true)
    }

    func sketchHoleCaptureFeature(unit: LengthUnit) throws -> Feature {
        guard canCaptureSketchHoleTargets else {
            throw ModelInputError("Choose sketch centers and a Blind or Through All hole before capturing stock.", fields: .profile)
        }
        return try feature(unit: unit, capturingProfileTargets: true)
    }

    private func requireDistinctBodies(_ versions: [BodyVersion], initial: Set<CADID> = [], message: String) throws {
        var seen = initial
        for version in versions where !seen.insert(version.bodyId).inserted {
            throw ModelInputError(message, fields: [.target], subshapeKey: version.bodyId.description)
        }
    }

    private func feature(unit: LengthUnit, capturingProfileTargets: Bool) throws -> Feature {
        var inputs: [FeatureInput] = []
        if kind == .loft {
            let sections = loftProfiles.compactMap { $0 }
            guard Feature.loftSectionCount.contains(sections.count), sections.count == loftProfiles.count,
                  Set(sections).count == sections.count else {
                throw ModelInputError("Choose a different sketch for each loft section.", fields: .profile)
            }
            inputs = sections.map(FeatureInput.profile)
            if let loftGuide {
                guard !sections.contains(loftGuide) else {
                    throw ModelInputError("Choose a guide sketch separate from the loft sections.", fields: .path)
                }
                inputs.append(.featureSource(loftGuide))
            }
        } else if kind.usesProfile {
            guard let profile else {
                if kind == .pathPattern { throw ModelInputError("Select a path sketch.", fields: .profile) }
                if kind == .pointPattern { throw ModelInputError("Select a layout sketch.", fields: .profile) }
                throw ModelInputError(usesThinWall ? "Select a sketch path or circle." : "Select a closed sketch profile.", fields: .profile)
            }
            inputs.append(.profile(profile))
        }
        let selectedCurves = acceptsSelectedContours ? profileCurveIDs : nil
        if selectedCurves?.isEmpty == true { throw ModelInputError("Choose at least one closed contour.", fields: .profile) }
        let selectedRegion = acceptsSelectedContours && usesProfileRegion ? profileRegion : nil
        if acceptsSelectedContours, usesProfileRegion, selectedRegion == nil {
            throw ModelInputError("Choose a closed sketch region.", fields: .profile)
        }
        let multipleTargets = isScopedProfileOperation && !capturingProfileTargets
        let targetInput: FeatureInput?
        if capturingProfileTargets || kind == .repeatFeature || isSketchPlaneHole {
            targetInput = nil
        } else if multipleTargets {
            let targets = profileOperationTargets
            let count = Feature.profileCutTargetCount
            guard count.contains(targets.count) else {
                if isScopedProfileJoin {
                    throw ModelInputError("Choose a primary body and 1 to \(count.upperBound - 1) bodies to absorb.", fields: .target)
                }
                throw ModelInputError("Choose \(count.lowerBound) to \(count.upperBound) target bodies.", fields: .target)
            }
            try requireDistinctBodies(targets, message: "Each target body can appear once.")
            targetInput = nil; inputs += targets.map(FeatureInput.target)
        } else if needsTarget {
            guard let target else { throw ModelInputError("Select a \(bodyRoleTitle(.target).lowercased()) body.", fields: .target) }
            targetInput = .target(target)
        } else { targetInput = nil }
        if let targetInput {
            if kind == .loft || kind.patternsBodies { inputs.insert(targetInput, at: 0) }
            else if kind != .sweep { inputs.append(targetInput) }
        }
        var expressions = [FeatureExpression]()
        let parameters = try buildParameters(inputs: &inputs, expressions: &expressions, targetInput: targetInput, selectedCurves: selectedCurves,
                                             selectedRegion: selectedRegion, multipleTargets: multipleTargets,
                                             capturingProfileTargets: capturingProfileTargets, unit: unit)
        expressions += try buildExpressions(for: parameters, unit: unit)
        return Feature(parameters, inputs: inputs, name: name, id: id, enabled: enabled, expressions: expressions)
    }

    private func buildParameters(inputs: inout [FeatureInput], expressions: inout [FeatureExpression], targetInput: FeatureInput?,
                                 selectedCurves: [CADID]?, selectedRegion: SketchRegionReference?,
                                 multipleTargets: Bool, capturingProfileTargets: Bool, unit: LengthUnit) throws -> Feature.Parameters {
        switch kind {
        case .extrude, .cut:
            let mode = kind == .cut ? .cut : self.mode
            if multipleTargets, sweepExtent == .toFace {
                let message = mode == .join ? "A Join across multiple bodies uses Fixed Depth."
                    : "A cut across multiple bodies uses Fixed Depth or Through All."
                throw ModelInputError(message, fields: .target)
            }
            if isToFace {
                guard case .face? = endFace, let endFace else { throw ModelInputError("Select a planar end face.", fields: .support) }
                guard direction.supports(.toFace) else { throw ModelInputError("Choose Normal or Reverse for an extrusion to one face.", fields: .support) }
                inputs.append(endFace)
            }
            let distance = sweepExtent == .distance ? try length(unit) : (try? length(unit)) ?? storedAmount ?? 8
            let reverse = try extrusionReverseDistance(forward: distance, unit: unit)
            let thickness = try resolvedThinWallThickness(unit: unit)
            return .extrude(.init(distance: distance, direction: direction, mode: mode, extent: sweepExtent,
                                  pattern: try repetitionPattern(unit: unit), thinWallThickness: thickness,
                                  startOffset: try extrusionStartOffset(unit: unit), reverseDistance: reverse,
                                  profileCurveIDs: selectedCurves, draftAngle: try extrusionDraftAngle(unit: unit),
                                  endOffset: try resolvedEndOffset(unit: unit), multipleTargets: multipleTargets, profileRegion: selectedRegion,
                                  requiresEndFaceCoverage: sweepExtent == .toFace && requiresEndFaceCoverage,
                                  thinWallPlacement: activeThinWallPlacement, thinWallAnchor: activeThinWallAnchor))
        case .hole:
            guard let hole else { throw ModelInputError("Select a planar face to place the hole.", fields: .support) }
            if isSketchPlaneHole {
                guard hole.usesSketchCenters, let layout = hole.layoutSketch else {
                    throw ModelInputError("Choose a finished sketch with circles or arcs.", fields: .profile)
                }
                if capturingProfileTargets {
                    inputs = [.profile(layout)]
                    return .hole(try hole.parameters(unit: unit, pattern: nil))
                }
                let limit = HoleParameters.sketchTargetCount
                guard limit.contains(sketchHoleTargets.count) else {
                    throw ModelInputError("Choose 1 to \(limit.upperBound) stock bodies.", fields: .target)
                }
                try requireDistinctBodies(sketchHoleTargets, message: "Choose each stock body once.")
                inputs = sketchHoleTargets.map(FeatureInput.target) + [.profile(layout)]
                return .hole(try hole.parameters(unit: unit, pattern: nil, multipleTargets: sketchHoleTargets.count > 1))
            }
            inputs.append(hole.support)
            if isScopedHole {
                guard let target, case .face(let owner, let key) = hole.support, owner == target, key.isProvenanceKey else {
                    throw ModelInputError("Select a planar entry face on the entry body.", fields: .support)
                }
                let limit = HoleParameters.targetCount
                guard limit.contains(holeTargetVersions.count) else {
                    throw ModelInputError("Choose 1 to \(limit.upperBound - 1) additional stock bodies.", fields: .target)
                }
                try requireDistinctBodies(additionalHoleTargets, initial: [target.bodyId],
                                          message: "Choose each stock body once, apart from the entry body.")
                inputs += additionalHoleTargets.map(FeatureInput.target)
            }
            if isToFace {
                guard case .face? = endFace, let endFace else {
                    throw ModelInputError("Choose a planar end face for the hole.", fields: .endFace)
                }
                inputs.append(endFace)
            }
            if hole.usesSketchCenters {
                guard let layoutSketch = hole.layoutSketch else {
                    throw ModelInputError("Choose a sketch with circles or arcs to place the holes.", fields: .profile)
                }
                inputs.append(.profile(layoutSketch))
            }
            return .hole(try hole.parameters(unit: unit, pattern: repetitionPattern(unit: unit),
                                             endOffset: resolvedEndOffset(unit: unit), multipleTargets: isScopedHole))
        case .revolve:
            let revolveAxis: RevolveParameters.Axis
            switch revolveAxisSource {
            case .constructionLine:
                guard let axis else { throw ModelInputError("Select a construction line as the axis.", fields: .axis) }
                revolveAxis = .constructionLine(axis)
            case .sketchX: revolveAxis = .sketchX
            case .sketchY: revolveAxis = .sketchY
            case .referenceEdge:
                guard let edge = revolveAxisEdge else {
                    throw ModelInputError("Choose a straight edge in the profile's sketch plane.", fields: .axis)
                }
                inputs.append(.edge(edge.body, edge.key)); revolveAxis = .referenceEdge
            }
            let angles = try revolveAngles(unit: unit)
            return .revolve(.init(angle: angles.angle, mode: mode, axis: revolveAxis, profileCurveIDs: selectedCurves,
                                  pattern: try repetitionPattern(unit: unit), multipleTargets: multipleTargets, profileRegion: selectedRegion,
                                  thinWallThickness: try resolvedThinWallThickness(unit: unit),
                                  thinWallPlacement: activeThinWallPlacement, thinWallAnchor: activeThinWallAnchor,
                                  symmetric: revolveSymmetric, reverseAngle: angles.reverse))
        case .fillet, .chamfer:
            guard let target, !edgeSlots.isEmpty else { throw ModelInputError("Select at least one edge.", fields: .edges) }
            guard edgeSlots.allSatisfy({ $0.body == target }) else {
                throw ModelInputError("Replace or remove the edges from the previous target.", fields: .edges)
            }
            let distance = try length(unit)
            let params: Feature.Parameters
            if variableFillet {
                guard edgeSlots.count == 1 else { throw ModelInputError("Choose one edge to start the variable-radius fillet.", fields: .edges) }
                guard let start = filletStartVertex, let end = filletEndVertex else {
                    throw ModelInputError("Choose an open fillet path with two available endpoints.", fields: .support)
                }
                let endRadius = try dimensionValue(.filletEndRadius, unit: unit)
                let stations = try (0..<filletStationCount).map { try filletStation(at: $0, unit: unit) }
                params = .variableFillet(try .init(startRadius: distance, endRadius: endRadius,
                                                   startVertexKey: start, endVertexKey: end, stations: stations))
            } else if cornerFillet {
                guard edgeSlots.count == 3 else { throw ModelInputError("Select exactly three edges meeting at one corner.", fields: .edges) }
                params = .cornerFillet(try .init(radius: distance, arms: (0..<3).map { i in
                    try .init(radius: dimensionValue(.cornerRadius(i), unit: unit), setback: dimensionValue(.cornerSetback(i), unit: unit))
                }))
            } else if usesChamferReferenceFace {
                guard let chamferReferenceFace, chamferReferenceFace.isProvenanceKey else {
                    throw ModelInputError("Choose a planar reference face shared by the selected edges.", fields: .support)
                }
                inputs.append(.face(target, chamferReferenceFace))
                params = chamferMethod == .distanceAngle
                    ? .distanceAngleChamfer(try .init(distance: distance, angle: dimensionValue(.chamferAngle, unit: unit)))
                    : .twoDistanceChamfer(try .init(distance: distance, otherDistance: dimensionValue(.otherChamferDistance, unit: unit)))
            } else {
                params = kind == .fillet ? .fillet(distance) : .chamfer(distance)
            }
            inputs += edgeSlots.map { .edge($0.body, $0.key) }
            return params
        case .boolean:
            guard !booleanTools.isEmpty else { throw ModelInputError("Select a tool body.", fields: .tool) }
            guard booleanTools.count <= Feature.booleanToolLimit else {
                throw ModelInputError("Select at most \(Feature.booleanToolLimit) tool bodies.", fields: .tool)
            }
            let ids = Set(booleanTools.map(\.bodyId))
            guard ids.count == booleanTools.count, target.map({ !ids.contains($0.bodyId) }) == true else {
                throw ModelInputError("Select distinct tool bodies other than the target.", fields: .tool)
            }
            inputs += booleanTools.map(FeatureInput.tool)
            return .boolean(operation, keepTool: keepBooleanTool, partition: partitionBoolean)
        case .transform, .bodyInstance:
            if kind == .transform && alignsReferences {
                let circular = transformMode == .circularEdges, reference = circular ? "circular edge" : "planar face"
                guard let target, let moving = alignmentMovingReference, alignmentSelection(moving)?.body == target else {
                    throw ModelInputError("Choose a \(reference) on the body to move.",
                                          fields: AlignmentRole.moving.inputField(for: transformMode))
                }
                guard let fixed = alignmentFixedReference, let fixedBody = alignmentSelection(fixed)?.body,
                      fixedBody.bodyId != target.bodyId else {
                    throw ModelInputError("Choose a \(reference) on a different body to keep fixed.", fields: .support)
                }
                inputs += [moving, fixed]
                return .transform(.init(faceAlignment: try .init(gap: dimensionValue(.alignmentGap, unit: unit),
                                                                 twist: dimensionValue(.alignmentTwist, unit: unit),
                                                                 normalRelation: alignmentNormalRelation,
                                                                 referenceKind: circular ? .circularEdge : .planarFace)))
            }
            let angles = try (0..<3).map { try dimensionValue(.rotation($0), unit: unit) }
            let offsets = try (0..<3).map { try dimensionValue(.translation($0), unit: unit) }
            let placement = RigidTransform(rotation: SIMD3(angles), translation: SIMD3(offsets), pivot: try pivotValue(unit: unit))
            return kind == .bodyInstance ? .bodyInstance(placement) : .transform(placement)
        case .fittedPart:
            return .fittedPart(try .init(kind: fittedPartKind,
                                         clearance: dimensionValue(.fitClearance, unit: unit),
                                         thickness: dimensionValue(.amount, unit: unit),
                                         followsSource: fittedPartFollowsSource, fixedPlacement: fittedPartFixedPlacement))
        case .bodyScale:
            return .bodyScale(try .init(factor: scaleFactor(unit: unit), pivot: pivotValue(unit: unit)))
        case .repeatFeature:
            guard let repeatSource, repeatSource != id else {
                throw ModelInputError("Choose an earlier feature to repeat.", fields: .profile)
            }
            guard !repeatTargets.isEmpty else {
                throw ModelInputError("Choose a source with available target stock.", fields: .target)
            }
            try requireDistinctBodies(repeatTargets, message: "Each target body can appear once.")
            inputs = [.featureSource(repeatSource)] + repeatTargets.map(FeatureInput.target)
            return .repeatFeature(try featureRepeatParameters(unit: unit))
        case .pathPattern:
            return .pathPattern(try pathPatternParameters(unit: unit))
        case .pointPattern:
            return .pointPattern(try BodyPointPatternParameters(centers: pointPatternCenters, result: patternResult, samePurchase: samePurchase))
        case .bodyPattern:
            guard let pattern = try repetitionPattern(unit: unit) else { throw ModelInputError("Choose a rectangular, circular or helical pattern.") }
            let parallel = patternKind == .circular && keepPatternOrientation
            let step = usesHelicalPattern ? try dimensionValue(.axialStep, unit: unit) : nil
            if let patternFace {
                guard let patternFaceFrame else { throw ModelInputError("Replace the unavailable pattern face.", fields: .support) }
                inputs.append(patternFace)
                return .bodyPattern(try .init(faceFrame: authoredPatternFaceFrame ?? patternFaceFrame, pattern: pattern,
                                              result: patternResult, keepOrientation: parallel, axialStep: step, omittedPositions: omittedBodyPositions, samePurchase: samePurchase))
            }
            return .bodyPattern(try .init(plane: patternPlane, pattern: pattern, result: patternResult,
                                          keepOrientation: parallel, axialStep: step, omittedPositions: omittedBodyPositions, samePurchase: samePurchase))
        case .bodyMirror, .bodySplit:
            inputs.append(solidPlane)
            let offset = try dimensionValue(.amount, unit: unit)
            return kind == .bodyMirror ? .bodyMirror(try .init(offset: offset, result: mirrorResult))
                : .bodySplit(try .init(offset: offset, result: splitResult))
        case .shell:
            guard !rimEnabled || !offsetShell else {
                throw ModelInputError("Turn off lip and groove before switching shell methods.", fields: .support)
            }
            guard !mountsEnabled || !offsetShell else {
                throw ModelInputError("Turn off mounting bosses before switching shell methods.", fields: .support)
            }
            guard shellWalls.isEmpty || shellMethod?.allowsWallOverrides == true else {
                throw ModelInputError("Remove independent walls before changing the shell method.", fields: .support)
            }
            let walls = shellWalls.isEmpty ? nil : try shellWalls.indices.map { try dimensionValue(.shellWall($0), unit: unit) }
            if shellMethod?.isSealed == true {
                guard let target else { throw ModelInputError("Choose a body to shell.", fields: .target) }
                inputs += shellWalls.map { .face(target, $0) }
                return .shell(try .init(thickness: dimensionValue(.amount, unit: unit), method: shellMethod, wallThicknesses: walls))
            }
            guard let support = modelFaceSupport else {
                throw ModelInputError(thickenFace ? "Choose a face to thicken." : "Choose an opening face.", fields: .support)
            }
            inputs.append(support)
            if shellMode == .general, let target {
                guard extraShellOpenings.count < ShellParameters.maxOpenings, Set(extraShellOpenings).count == extraShellOpenings.count,
                      !extraShellOpenings.contains(where: { $0 == shellOpening }) else {
                    throw ModelInputError("Choose up to 16 distinct opening faces.", fields: .support)
                }
                guard !shellWalls.contains(where: { $0 == shellOpening || extraShellOpenings.contains($0) }) else {
                    throw ModelInputError("Choose different faces for walls and openings.", fields: .support)
                }
                inputs += (extraShellOpenings + shellWalls).map { .face(target, $0) }
            }
            let floor = hasIndependentShellFloor ? try dimensionValue(.floorThickness, unit: unit) : nil
            let outward = shellMethod == .thickenTwoSided ? try dimensionValue(.outwardThickness, unit: unit) : nil
            var layout = mounts
            if mountsEnabled {
                if layout.columns > 1 { layout.pitchX = try dimensionValue(.columnSpacing, unit: unit) }
                if layout.rows > 1 { layout.pitchY = try dimensionValue(.rowSpacing, unit: unit) }
            }
            let rim = rimEnabled ? try ShellParameters.Rim(kind: rimKind, width: dimensionValue(.rimWidth, unit: unit),
                height: dimensionValue(.rimHeight, unit: unit),
                clearance: rimKind == .groove ? dimensionValue(.rimClearance, unit: unit) : 0,
                endClearance: rimKind == .groove ? dimensionValue(.rimEndClearance, unit: unit) : 0) : nil
            return .shell(try .init(thickness: dimensionValue(.amount, unit: unit), floorThickness: floor,
                                    method: shellMethod, outwardThickness: outward, mounts: mountsEnabled ? layout : nil, rim: rim,
                                    wallThicknesses: walls))
        case .draft:
            guard let target, let support = modelFaceSupport else { throw ModelInputError("Choose a planar draft reference face.", fields: .support) }
            guard !draftWalls.isEmpty else { throw ModelInputError("Choose at least one wall to taper.", fields: .faces) }
            inputs.append(support); inputs += draftWalls.map { .face(target, $0) }
            return .draft(try .init(angle: dimensionValue(.amount, unit: unit),
                                    partingDepth: usesStartOffset ? dimensionValue(.startOffset, unit: unit) : nil))
        case .thread:
            guard let target, let threadWall else { throw ModelInputError("Choose a cylindrical wall.", fields: .faces) }
            guard let threadRim else { throw ModelInputError("Choose a circular start rim on the wall.", fields: .edges) }
            inputs += [.face(target, threadWall), .edge(target, threadRim)]
            let offset = usesThreadEntryRelief ? try dimensionValue(.threadStartOffset, unit: unit) : nil
            return .thread(try .init(nominalDiameter: threadSize?.nominalDiameter ?? dimensionValue(.threadDiameter, unit: unit),
                                     pitch: threadSize?.pitch ?? dimensionValue(.threadPitch, unit: unit),
                                     length: dimensionValue(.threadLength, unit: unit), size: threadSize, hand: threadHand,
                                     startOffset: offset))
        case .sheetMetal:
            let result = try resolvedSheet(unit: unit)
            expressions += result.expressions
            return .sheetMetal(result.sheet)
        case .spurGear:
            return .spurGear(try resolvedSpurGear(unit: unit))
        case .gearRack:
            return .gearRack(try resolvedGearRack(unit: unit))
        case .helicalCoil:
            return .helicalCoil(try resolvedHelicalCoil(unit: unit))
        case .leadScrew:
            let starts = try leadScrewStarts(unit: unit)
            return .leadScrew(try .init(family: leadScrewFamily, nominalDiameter: dimensionValue(.threadDiameter, unit: unit),
                                       pitch: dimensionValue(.threadPitch, unit: unit), starts: starts, hand: leadScrewHand,
                                       length: dimensionValue(.threadLength, unit: unit)))
        case .matchingNut:
            return .matchingNut(try .init(length: dimensionValue(.threadLength, unit: unit),
                                         radialClearance: dimensionValue(.nutClearance, unit: unit)))
        case .fastenerBlank:
            var seat: RigidTransform.FaceAlignment?
            if let rim = alignmentFixedReference {
                guard case .edge = rim, alignmentSelection(rim) != nil else {
                    throw ModelInputError("Choose a persistent circular rim for the fastener seat.", fields: .support)
                }
                inputs.append(rim)
                seat = try .init(gap: dimensionValue(.alignmentGap, unit: unit),
                                 twist: dimensionValue(.alignmentTwist, unit: unit),
                                 normalRelation: alignmentNormalRelation, referenceKind: .circularEdge)
            }
            return .socketHeadFastener(try .init(size: fastenerSize, length: dimensionValue(.amount, unit: unit),
                                                seatAlignment: seat))
        case .loft:
            let wall = loftHollow ? try length(unit) : nil
            if mode != .newBody { return .loftOnBody(try .init(mode: mode, wallThickness: wall)) }
            if let wall { return .hollowLoft(wallThickness: wall) }
            return .loft
        case .sweep:
            guard let path = sweep.pathSketch, path != profile else { throw ModelInputError("Choose a separate sketch for the sweep path.", fields: .path) }
            if let issue = sweep.routeIssue { throw issue }
            guard !sweep.pathEntities.isEmpty else { throw ModelInputError("Choose the first path segment at the section center.", fields: .path) }
            let wall = sweep.hollow ? try dimensionValue(.amount, unit: unit) : nil
            inputs.append(.profile(path))
            if let targetInput { inputs.append(targetInput) }
            return .sweep(try .init(pathEntityIds: sweep.pathEntities, wallThickness: wall, mode: mode,
                                    closesAtStation: sweep.closesAtStation, wallPlacement: sweep.hollow ? sweep.wallPlacement : .inward))
        }
    }

    func resolvedSheet(unit: LengthUnit) throws -> (sheet: SheetMetalParameters, expressions: [FeatureExpression]) {
        try sheet.resolve(thickness: dimensionValue(.amount, unit: unit), unit: unit, fields: fields)
    }

    private func buildExpressions(for parameters: Feature.Parameters, unit: LengthUnit) throws -> [FeatureExpression] {
        var expressions: [FeatureExpression] = []
        for (field, type) in parameters.expressionFields {
            guard let text = ModelNumericInput(field, for: self, sketchSpace: .datum, unit: unit)?.text(in: self) else { continue }
            let preserveArithmetic = kind == .repeatFeature || kind.usesGearDimensions || kind == .helicalCoil
                || usesHelicalPattern || kind == .pathPattern || field == .gridAngle
                || (usesTwoSidedRevolve && (field == .amount || field == .reverseAngle))
            if let previous = fields.formula(for: text, field: field) {
                expressions.append(.init(field: field, formula: previous))
            } else if fields.linksParameter(text, field: field, kind: type, unit: unit)
                        || preserveArithmetic && !Dimensions.isDimensionLiteral(text, kind: type, unit: unit) {
                expressions.append(.init(field: field, formula: try ParameterFormula(text, unit: unit)))
            }
        }
        let pattern: CutPattern? = switch parameters {
        case .extrude(let p): p.pattern; case .revolve(let p): p.pattern
        case .hole(let p): p.pattern; case .bodyPattern(let p): p.pattern; default: nil
        }
        if case .rectangular(let grid) = pattern {
            let axes: [(ModelInputError.Field, ModelInputError.Field, Double)] = [
                (.columns, .columnSpacing, grid.columns > 1 ? grid.columnSpacing : Self.defaultPatternStep),
                (.rows, .rowSpacing, grid.rows > 1 ? grid.rowSpacing : Self.defaultPatternStep)
            ]
            for (count, spacing, exact) in axes where expressions.contains(where: { $0.field == count })
                && !expressions.contains(where: { $0.field == spacing }) {
                let draftStep = (try? dimensionValue(spacing, unit: unit))
                    .flatMap { RectangularCutPattern.spacingMagnitude.contains(abs($0)) ? $0 : nil }
                let formula = try ParameterFormula("\(draftStep ?? exact) mm", unit: .mm, locale: Locale(identifier: "en_US_POSIX"))
                expressions.append(.init(field: spacing, formula: formula))
            }
        }
        return expressions
    }

    func usingParameters(_ values: [String: ParameterValue], expressions: [FeatureExpression] = [],
                         namesByID: [CADID: String]? = nil, missingByName: [String: MissingParameterBinding] = [:]) -> Self {
        var command = self
        let formulas = Dictionary(uniqueKeysWithValues: expressions.map { ($0.field, $0.formula) })
        if kind == .sheetMetal { command.sheet.restore(expressions) }
        command.fields.setParameters(values, formulas: formulas, namesByID: namesByID, missingByName: missingByName)
        command.hole?.fields.setParameters(values, formulas: formulas, namesByID: namesByID, missingByName: missingByName)
        for expression in expressions {
            ModelNumericInput(expression.field, for: command, sketchSpace: .datum)?.setText(expression.formula.localized(), in: &command)
        }
        return command
    }

    func patternCount(_ text: String, field: ModelInputError.Field, unit: LengthUnit = .mm) throws -> Int {
        try fields.count(text, field: field, unit: unit)
    }

    mutating func loadPathPitch(_ pitch: Double, endPitch: Double? = nil, unit: LengthUnit) {
        fixedPathPitch = true
        fields.setLoaded(pitch, for: .pathDistance, unit: unit)
        variablePathPitch = endPitch != nil
        if let endPitch { fields.setLoaded(endPitch, for: .pathEndPitch, unit: unit) }
    }

    func pathPatternParameters(unit: LengthUnit) throws -> BodyPathPatternParameters {
        guard let pathPatternEntity else {
            throw ModelInputError("Choose a line, arc, spline or circle as the path.", fields: .path)
        }
        if connectedPathPattern {
            if let pathPatternIssue { throw ModelInputError(pathPatternIssue, fields: .path) }
            guard !pathPatternContinuation.isEmpty else {
                throw ModelInputError("Choose a chain of 2 to 16 connected curves.", fields: .path)
            }
        }
        return try .init(entity: pathPatternEntity, count: patternCount(circularCount, field: .instances, unit: unit),
                         reverse: reversePathPattern, keepOrientation: keepPatternOrientation,
                         result: patternResult, omittedInstances: omittedPathInstances,
                         continuation: connectedPathPattern ? pathPatternContinuation : [],
                         pitch: fixedPathPitch ? dimensionValue(.pathDistance, unit: unit) : nil,
                         endPitch: usesVariablePathPitch ? dimensionValue(.pathEndPitch, unit: unit) : nil)
    }

    mutating func loadPattern(_ pattern: CutPattern?, unit: LengthUnit, axialStep: Double? = nil) {
        if kind == .bodyPattern {
            helicalPattern = axialStep != nil
            inactivePatternAngle = nil
            fields.reset([.axialStep])
            fields.setLoaded(axialStep ?? Self.defaultPatternStep, for: .axialStep, unit: unit)
        }
        fields.reset([.columnSpacing, .rowSpacing, .gridAngle, .patternCenterX, .patternCenterY, .sweep])
        fields.setLoaded(Self.defaultPatternStep, for: .columnSpacing, unit: unit)
        fields.setLoaded(Self.defaultPatternStep, for: .rowSpacing, unit: unit)
        fields.setLoaded(0, for: .gridAngle, ofAngle: true, unit: unit)
        switch pattern {
        case nil: patternKind = .none
        case .rectangular(let grid):
            patternKind = .rectangular
            patternColumns = String(grid.columns); patternRows = String(grid.rows)
            fields.setLoaded(grid.angle, for: .gridAngle, ofAngle: true, unit: unit)
            if grid.columns > 1 { fields.setLoaded(grid.columnSpacing, for: .columnSpacing, unit: unit) }
            if grid.rows > 1 { fields.setLoaded(grid.rowSpacing, for: .rowSpacing, unit: unit) }
        case .circular(let circle):
            patternKind = .circular; circularCount = String(circle.count)
            fields.setLoaded(circle.center.x, for: .patternCenterX, unit: unit)
            fields.setLoaded(circle.center.y, for: .patternCenterY, unit: unit)
            fields.setLoaded(circle.sweep, for: .sweep, ofAngle: true, unit: unit)
        }
    }

    mutating func placePattern(_ pick: HolePatternPick, at location: SIMD3<Double>, unit: LengthUnit) throws {
        guard let hole, !hole.usesSketchCenters else { return }
        let local = hole.placementCoordinates(at: location)
        switch pick {
        case .center:
            circularCenterX = exactDimensionText(local.x, for: .patternCenterX, unit: unit)
            circularCenterY = exactDimensionText(local.y, for: .patternCenterY, unit: unit)
        case .columnStep, .rowStep:
            let column = pick == .columnStep
            let field: ModelInputError.Field = column ? .columnSpacing : .rowSpacing
            // Project onto the grid, independent of the old spacing being repaired.
            let angle = try dimensionValue(.gridAngle, unit: unit)
            guard RectangularCutPattern.angleRange.contains(angle) else {
                throw ModelInputError("Enter a grid angle from −360° to 360°.", fields: .gridAngle)
            }
            let axes = RectangularCutPattern.axes(angle: angle)
            let step = simd_dot(local - (try hole.cartesianCenter(unit: unit)), column ? axes.column : axes.row)
            guard RectangularCutPattern.spacingMagnitude.contains(abs(step)) else {
                throw ModelInputError("Pick a step from 0.001 to 100,000 mm from the seed along this axis.", fields: field)
            }
            fields[field] = exactDimensionText(step, for: field, unit: unit)
        }
    }

    private func patternCenter(unit: LengthUnit) throws -> Point2 {
        Point2(try dimensionValue(.patternCenterX, unit: unit), try dimensionValue(.patternCenterY, unit: unit))
    }

    mutating func setHolePlacementOrigin(_ origin: HoleParameters.PlacementOrigin, layoutFrame: SketchFrame, unit: LengthUnit) throws {
        guard let hole, !hole.usesSketchCenters, hole.placementOrigin != origin else { return }
        try translateHoleCenters(by: -hole.placementCoordinates(at: layoutFrame.origin), unit: unit)
        self.hole?.setPlacementOrigin(origin, layoutFrame: layoutFrame)
    }

    mutating func centerHoleOnPlacementOrigin(unit: LengthUnit) throws {
        guard let hole, !hole.usesSketchCenters, hole.placementOrigin == .faceCentroid else { return }
        let anchor = try (patternKind == .circular ? patternCenter(unit: unit) : hole.cartesianCenter(unit: unit))
        try translateHoleCenters(by: -anchor, unit: unit, centering: true)
    }

    private mutating func translateHoleCenters(by shift: Point2, unit: LengthUnit, centering: Bool = false) throws {
        guard let hole else { return }
        var updated = self
        let circular = patternKind == .circular
        if !usesPitchCircle {
            let seed = try hole.cartesianCenter(unit: unit)
            try updateHoleCenterCoordinate(.centerX, original: seed.x, value: seed.x + shift.x, unit: unit, resetting: centering && !circular, in: &updated)
            try updateHoleCenterCoordinate(.centerY, original: seed.y, value: seed.y + shift.y, unit: unit, resetting: centering && !circular, in: &updated)
        }
        if circular || (!centering && retainsInactiveHoleOrbit) {
            for (field, offset) in [(ModelInputError.Field.patternCenterX, shift.x), (.patternCenterY, shift.y)] {
                // An invalid hidden field has no physical coordinate to rebase. Keep its text for later repair.
                let original: Double? = if circular { try dimensionValue(field, unit: unit) }
                    else { try? dimensionValue(field, unit: unit) }
                if let original {
                    try updateHoleCenterCoordinate(field, original: original, value: original + offset, unit: unit,
                                                   resetting: centering, checkingBounds: circular, in: &updated)
                }
            }
            if usesPitchCircle {
                let seed = try hole.pitchCircle(unit: unit).center(around: updated.patternCenter(unit: unit))
                guard SketchCoordinateSpace.planarFace.contains(seed) else {
                    throw ModelInputError("The seed center would fall outside the supported coordinates.", fields: .pitchDiameter, .seedAngle)
                }
            }
        }
        updated.hole?.fields.setParameters(updated.fields.parameters, formulas: updated.fields.formulas,
                                           namesByID: updated.fields.parameterNamesByID, missingByName: updated.fields.missingParameters)
        self = updated
    }

    private func updateHoleCenterCoordinate(_ field: ModelInputError.Field, original: Double, value: Double,
                                            unit: LengthUnit, resetting: Bool, checkingBounds: Bool = true,
                                            in updated: inout ModelCommand) throws {
        guard let input = ModelNumericInput(field, for: self, sketchSpace: .planarFace),
              (!checkingBounds || input.bounds(at: value).contains(value)), let text = input.text(in: self) else {
            throw ModelInputError("The center would fall outside the supported coordinates.", fields: field)
        }
        if resetting {
            updated.fields.formulas[field] = nil
            input.setExact(value, unit: unit, in: &updated)
        } else if original != value {
            var formula = fields.formula(for: text, field: field)
            if formula == nil, fields.linksParameter(text, field: field, kind: .length, unit: unit) {
                formula = try ParameterFormula(text, unit: unit)
            }
            let adjusted = try formula?.adjusted(from: original, to: value, as: .length)
            updated.fields.formulas[field] = adjusted
            if let adjusted { input.setText(adjusted.localized(), in: &updated) }
            else { input.setExact(value, unit: unit, in: &updated) }
        }
    }

    mutating func setHoleSeedPlacement(_ placement: HoleCommandDraft.SeedPlacement, unit: LengthUnit) {
        guard var hole, !hole.usesSketchCenters, hole.seedPlacement != placement else { return }
        if let orbit = try? patternCenter(unit: unit) {
            let cartesian = try? hole.cartesianCenter(unit: unit)
            let polar = (try? hole.pitchCircle(unit: unit))?.center(around: orbit)
            if !Self.sameHoleSeed(cartesian, polar, around: orbit) {
                switch placement {
                case .pitchCircle: if let cartesian { hole.setPitchLocation(cartesian - orbit, unit: unit) }
                case .cartesian: if let polar { hole.setCartesianCenter(polar, unit: unit) }
                }
            }
        }
        hole.seedPlacement = placement; self.hole = hole
    }

    private static func sameHoleSeed(_ cartesian: Point2?, _ polar: Point2?, around orbit: Point2) -> Bool {
        guard let cartesian, let polar, SketchCoordinateSpace.planarFace.contains(cartesian),
              SketchCoordinateSpace.planarFace.contains(polar), SketchCoordinateSpace.planarFace.contains(orbit) else { return false }
        // Keep authored inputs only when the two placements differ by conversion roundoff.
        let scale = max(1, simd_reduce_max(simd_max(simd_abs(orbit), simd_max(simd_abs(cartesian), simd_abs(polar)))))
        return simd_reduce_max(simd_abs(cartesian - polar)) <= 8 * scale.ulp
    }

    mutating func setHelicalPattern(_ enabled: Bool, unit: LengthUnit) {
        guard kind == .bodyPattern else { return }
        if enabled, patternKind != .circular { setPatternKind(.circular, unit: unit) }
        guard helicalPattern != enabled else { return }
        // The two layouts share instance addresses and center coordinates, but one
        // angle is a total sweep and the other is a step. Retain each independently.
        let previous = fields.savedValue(.sweep)
        if let inactivePatternAngle {
            fields.restore(inactivePatternAngle, for: .sweep)
        } else if !enabled {
            fields.restore(.init(text: "360", original: nil, exact: nil, formula: nil), for: .sweep)
        } else if case .circular(let circle)? = try? repetitionPattern(unit: unit), abs(circle.angularStep) >= 1e-6 {
            // A linked total sweep must not become the per-position rotation.
            let step = circle.angularStep
            fields.restore(.init(text: Self.angleText(step), original: nil, exact: step, formula: nil), for: .sweep)
        } else {
            fields.restore(.init(text: "60", original: nil, exact: nil, formula: nil), for: .sweep)
        }
        if enabled, axialStep.isEmpty { fields.setLoaded(Self.defaultPatternStep, for: .axialStep, unit: unit) }
        inactivePatternAngle = previous
        helicalPattern = enabled
    }

    func helicalPatternSpan(unit: LengthUnit) -> (instance: Int, angle: Double, rise: Double)? {
        guard usesHelicalPattern, case .circular(let circle)? = try? repetitionPattern(unit: unit),
              let step = try? dimensionValue(.axialStep, unit: unit),
              BodyPatternParameters.axialStepMagnitude.contains(abs(step)),
              let last = (2...circle.count).last(where: { !omittedBodyPositions.contains(.circular(instance: $0)) }) else { return nil }
        let intervals = Double(last - 1)
        return (last, circle.sweep * intervals, step * intervals)
    }

    mutating func setPatternKind(_ pattern: PatternKind, unit: LengthUnit) {
        if usesHelicalPattern { setHelicalPattern(false, unit: unit) }
        guard patternKind != pattern else { return }
        if usesPitchCircle, pattern != .circular {
            setHoleSeedPlacement(.cartesian, unit: unit)
            restoresPitchCircle = true
        }
        if kind == .bodyPattern {
            if patternKind != .none { inactivePatternOmissions[patternKind] = omittedBodyPositions }
            omittedBodyPositions = inactivePatternOmissions.removeValue(forKey: pattern) ?? []
        }
        if let omissions = hole?.omittedPositions {
            if patternKind != .none { inactivePatternOmissions[patternKind] = omissions.isEmpty ? nil : omissions }
            hole?.omittedPositions = inactivePatternOmissions.removeValue(forKey: pattern) ?? []
            if patternKind == .circular || pattern == .circular { retainsInactiveHoleOrbit = pattern != .circular }
        }
        patternKind = pattern
        if pattern == .circular, restoresPitchCircle {
            restoresPitchCircle = false
            guard let cartesian = hole, let seed = try? cartesian.cartesianCenter(unit: unit),
                  let orbit = try? patternCenter(unit: unit) else { return }
            setHoleSeedPlacement(.pitchCircle, unit: unit)
            let pitch = try? hole?.pitchCircle(unit: unit)
            if !Self.sameHoleSeed(seed, pitch?.center(around: orbit), around: orbit) { hole = cartesian }
        }
    }

    mutating func placeHole(at location: SIMD3<Double>, unit: LengthUnit) throws {
        guard var hole, !hole.usesSketchCenters else { return }
        let center = hole.placementCoordinates(at: location)
        if usesPitchCircle { hole.setPitchLocation(center - (try patternCenter(unit: unit)), unit: unit) }
        else { hole.setCartesianCenter(center, unit: unit) }
        self.hole = hole
    }

    func repetitionPattern(unit: LengthUnit) throws -> CutPattern? {
        guard supportsPattern else { return nil }
        switch patternKind {
        case .none: return nil
        case .rectangular:
            let columns = try patternCount(patternColumns, field: .columns, unit: unit)
            let rows = try patternCount(patternRows, field: .rows, unit: unit)
            return .rectangular(try RectangularCutPattern(
                columns: columns, rows: rows,
                columnSpacing: columns == 1 ? 0 : dimensionValue(.columnSpacing, unit: unit),
                rowSpacing: rows == 1 ? 0 : dimensionValue(.rowSpacing, unit: unit),
                angle: dimensionValue(.gridAngle, unit: unit)))
        case .circular:
            return .circular(try CircularCutPattern(count: patternCount(circularCount, field: .instances, unit: unit),
                                                    center: patternCenter(unit: unit), sweep: dimensionValue(.sweep, unit: unit)))
        }
    }

    func holePlacementGuide(unit: LengthUnit, sketchCenters: [Point2]? = nil) -> HolePlacementGuide? {
        guard let hole else { return nil }
        func value(_ field: ModelInputError.Field) -> Double? {
            guard let input = ModelNumericInput(field, for: self, sketchSpace: .planarFace),
                  let v = input.value(in: self, unit: unit), input.bounds(at: v).contains(v) else { return nil }
            return v
        }
        guard let shaft = value(.diameter) else { return nil }
        let entrance: Double?
        if case .counterbore(let diameter, _)? = hole.preset?.socketHeadEntrance {
            entrance = diameter
        } else {
            entrance = hole.entrance == .standard ? nil : value(.entranceDiameter).flatMap {
                HoleParameters.acceptsEntranceDiameter($0, forShaft: shaft) ? $0 : nil
            }
        }
        if hole.usesSketchCenters {
            guard let sketchCenters, !sketchCenters.isEmpty else { return nil }
            return HolePlacementGuide(center: .zero, diameter: shaft, entranceDiameter: entrance, pattern: nil,
                                      frame: hole.layoutFrame, placementOrigin: .authoredFrame, explicitCenters: sketchCenters,
                                      sketchDirection: hole.sketchDirection)
        }
        let center: Point2
        if usesPitchCircle {
            guard let pitch = try? hole.pitchCircle(unit: unit),
                  let x = value(.patternCenterX), let y = value(.patternCenterY) else { return nil }
            center = pitch.center(around: Point2(x, y))
        } else {
            guard let x = value(.centerX), let y = value(.centerY) else { return nil }
            center = Point2(x, y)
        }
        // Depth and included angle do not change the openings on the support plane.
        return HolePlacementGuide(center: center, diameter: shaft, entranceDiameter: entrance,
                                  pattern: try? repetitionPattern(unit: unit), frame: hole.layoutFrame,
                                  placementOrigin: hole.placementOrigin, omittedPositions: hole.omittedPositions)
    }

    func dimensionValue(_ field: ModelInputError.Field, unit: LengthUnit) throws -> Double {
        guard field.isCommandDimension else { throw ModelInputError("This dimension is unavailable.", fields: field) }
        return try fields.value(for: field, ofAngle: isAngle(field), unit: unit)
    }
    func leadScrewStarts(unit: LengthUnit) throws -> Int {
        try fields.count(fields[.leadStarts], field: .leadStarts, unit: unit)
    }
    func scaleFactor(unit: LengthUnit) throws -> Double {
        try fields.evaluate(amount, field: .amount, kind: .number, unit: unit).value
    }

    private func pivotValue(unit: LengthUnit) throws -> RigidTransform.Pivot? {
        switch transformPivot {
        case .origin: nil
        case .centroid: .bodyCentroid
        case .custom: .custom(try customTransformPivot(unit: unit))
        }
    }
    mutating func dimensionWasTyped(_ field: ModelInputError.Field) { fields.type(field) }

    mutating func setUsesThinWall(_ enabled: Bool, unit: LengthUnit) {
        guard acceptsThinWall else { return }
        usesThinWall = enabled
        guard enabled, storedThinWallThickness == nil, thinWallThickness.isEmpty else { return }
        fields.setLoaded(2, for: .thinWallThickness, unit: unit)
    }

    mutating func loadThinWall(_ thickness: Double?, placement: ThinWallPlacement, anchor: CADID?, unit: LengthUnit) {
        guard let thickness else { return }
        usesThinWall = true
        thinWallPlacement = placement
        thinWallAnchor = anchor
        fields.setLoaded(thickness, for: .thinWallThickness, unit: unit)
    }

    private func resolvedThinWallThickness(unit: LengthUnit) throws -> Double? {
        guard usesThinWall else { return nil }
        let thickness = try dimensionValue(.thinWallThickness, unit: unit)
        guard SketchDraft.thinWallThicknessRange.contains(thickness) else {
            throw ModelInputError("Enter a wall thickness from 0.002 to 100,000 mm.", fields: .thinWallThickness)
        }
        return thickness
    }

    mutating func setUsesStartOffset(_ enabled: Bool, unit: LengthUnit) {
        usesStartOffset = enabled
        guard enabled, storedStartOffset == nil, startOffset.isEmpty else { return }
        storedStartOffset = 5.0
        startOffset = exactDimensionText(5.0, for: .startOffset, unit: unit)
    }

    func extrusionStartOffset(unit: LengthUnit) throws -> Double? {
        guard acceptsSweepExtent, usesStartOffset else { return nil }
        let offset = try dimensionValue(.startOffset, unit: unit)
        try ExtrudeParameters.validateStartOffset(offset)
        return offset
    }

    private func resolvedEndOffset(unit: LengthUnit) throws -> Double? {
        guard isToFace else { return nil }
        let offset = try dimensionValue(.endOffset, unit: unit)
        try ExtrudeParameters.validateEndOffset(offset)
        if offset == 0, !fields.linksParameter(endOffset, field: .endOffset, kind: .length, unit: unit) { return nil }
        return offset
    }

    mutating func setSweepHollow(_ enabled: Bool, unit: LengthUnit) {
        guard kind == .sweep, sweep.hollow != enabled else { return }
        sweep.hollow = enabled
        if !enabled { fields.replace(.amount, with: 1, unit: unit) }
    }

    mutating func setSweepExtent(_ extent: ExtrudeParameters.Extent, unit: LengthUnit) {
        self.extent = extent
        if let displacedSweepDirection, displacedSweepDirection.supports(extent) {
            setSweepDirection(displacedSweepDirection, unit: unit)
        } else if !direction.supports(extent) {
            displacedSweepDirection = displacedSweepDirection ?? direction
            direction = extent == .throughAll ? .symmetric : .normal
        }
    }

    func revolveAngles(unit: LengthUnit) throws -> (angle: Double, reverse: Double?, start: Double, end: Double) {
        let angle = try dimensionValue(.amount, unit: unit)
        let reverse = usesTwoSidedRevolve ? try dimensionValue(.reverseAngle, unit: unit) : nil
        let limits = try RevolveParameters.angularLimits(angle: angle, symmetric: revolveSymmetric, reverseAngle: reverse)
        return (angle, reverse, limits.start, limits.end)
    }

    mutating func loadRevolveDirection(_ parameters: RevolveParameters, unit: LengthUnit) {
        revolveDirection = .init(parameters)
        if let reverse = parameters.reverseAngle {
            fields.setLoaded(reverse, for: .reverseAngle, ofAngle: true, unit: unit)
        }
    }

    mutating func setRevolveDirection(_ direction: RevolveDirection, unit: LengthUnit) {
        guard kind == .revolve, revolveDirection != direction else { return }
        if direction == .twoSides {
            let angle = try? dimensionValue(.amount, unit: unit)
            let magnitude = abs(angle ?? .pi / 2)
            if let angle, magnitude >= 2e-6, (revolveSymmetric || magnitude > 2 * .pi - 1e-6) {
                splitRevolveSweep(angle, unit: unit)
            } else {
                let reverse = max(1e-6, min(magnitude, 2 * .pi - magnitude))
                fields.setLoaded(reverse, for: .reverseAngle, ofAngle: true, unit: unit)
            }
        } else if usesTwoSidedRevolve {
            if let split = splitRevolveAngle, amount == split.forward, reverseAngle == split.reverse {
                fields.reset([.amount])
                fields.originals[.amount] = split.value
                fields.formulas[.amount] = split.formula
                amount = split.original
            } else if direction == .symmetric, let angles = try? revolveAngles(unit: unit),
                      [.amount, .reverseAngle].allSatisfy({ (field: ModelInputError.Field) in
                          fields.formula(for: fields[field], field: field) == nil
                              && Dimensions.isDimensionLiteral(fields[field], kind: .angle, unit: unit)
                      }) {
                amount = exactDimensionText(angles.end - angles.start, for: .amount, unit: unit)
            }
            splitRevolveAngle = nil; fields.clear([.reverseAngle])
        }
        revolveDirection = direction
    }

    private static func halfFormula(_ original: String, saved: ParameterFormula?, negate: Bool = false,
                                    unit: LengthUnit) -> ParameterFormula? {
        guard var half = try? ParameterFormula((negate ? "-" : "") + "(\(original)) / 2", unit: saved?.lengthUnit ?? unit) else { return nil }
        if let bindings = saved?.parameterBindings {
            guard let bound = try? half.bindingParameters(to: bindings) else { return nil }
            half = bound
        }
        return half
    }

    private mutating func splitRevolveSweep(_ angle: Double, unit: LengthUnit) {
        let original = amount, saved = fields.formula(for: original, field: .amount)
        if saved == nil && Dimensions.isDimensionLiteral(original, kind: .angle, unit: unit) {
            amount = exactDimensionText(angle / 2, for: .amount, unit: unit)
            reverseAngle = exactDimensionText(abs(angle) / 2, for: .reverseAngle, unit: unit)
        } else {
            guard let forward = Self.halfFormula(original, saved: saved, unit: unit),
                  let reverse = Self.halfFormula(original, saved: saved, negate: angle < 0, unit: unit) else { return }
            fields.formulas[.amount] = forward; fields.formulas[.reverseAngle] = reverse
            amount = forward.localized(); reverseAngle = reverse.localized()
        }
        splitRevolveAngle = .init(original: original, value: angle, formula: saved, forward: amount, reverse: reverseAngle)
    }

    mutating func setSweepDirection(_ direction: ExtrudeParameters.Direction, unit: LengthUnit) {
        displacedSweepDirection = nil
        self.direction = direction
        guard direction == .twoSides, reverseDistance.isEmpty else { return }
        reverseDistance = exactDimensionText(4, for: .reverseDistance, unit: unit)
    }

    func extrusionReverseDistance(forward: Double, unit: LengthUnit) throws -> Double? {
        guard direction == .twoSides else { return nil }
        guard usesTwoSidedDepth else { throw ModelInputError("Two Sides requires Fixed Depth.", fields: .reverseDistance) }
        let reverse = try dimensionValue(.reverseDistance, unit: unit)
        try ExtrudeParameters.validateTwoSides(forward: forward, reverse: reverse)
        return reverse
    }

    private func extrusionDraftAngle(unit: LengthUnit) throws -> Double? {
        guard acceptsExtrudeDraftAngle else { return nil }
        let angle = try dimensionValue(.extrudeDraftAngle, unit: unit)
        try ExtrudeParameters.validateDraftAngle(angle)
        // An expression that evaluates to zero still drives the wall angle on replay.
        if angle == 0, !fields.linksParameter(fields[.extrudeDraftAngle], field: .extrudeDraftAngle, kind: .angle, unit: unit) {
            return nil
        }
        return angle
    }

    mutating func setChamferMethod(_ method: ChamferMethod, unit: LengthUnit) {
        chamferMethod = method
        guard method == .twoDistances, otherChamferDistance.isEmpty else { return }
        otherChamferDistance = exactDimensionText((try? length(unit)) ?? 1, for: .otherChamferDistance, unit: unit)
    }

    mutating func setShellDirection(_ direction: ShellDirection, unit: LengthUnit) {
        guard shellDirection != direction else { return }
        if direction == .twoSided {
            let value = try? dimensionValue(.amount, unit: unit)
            if shellDirection == .symmetric, let value {
                splitSymmetricThickness(value, unit: unit)
            } else {
                let newField: ModelInputError.Field = shellDirection == .outward ? .amount : .outwardThickness
                if shellDirection == .outward { fields.copy(.amount, to: .outwardThickness) }
                fields.replace(newField, with: value ?? 1, unit: unit)
            }
        } else if shellDirection == .twoSided {
            if direction == .outward { fields.copy(.outwardThickness, to: .amount) }
            if direction == .symmetric {
                if let split = splitShellFormula, fields.formula(for: amount, field: .amount) == split.half,
                   fields.formula(for: shellOutwardThickness, field: .outwardThickness) == split.half {
                    fields.formulas[.amount] = split.total
                    amount = split.total.localized()
                } else if hasLiteralLength(.amount, unit: unit), hasLiteralLength(.outwardThickness, unit: unit),
                          let inside = try? dimensionValue(.amount, unit: unit), let outside = try? dimensionValue(.outwardThickness, unit: unit) {
                    amount = exactDimensionText(inside + outside, for: .amount, unit: unit)
                }
            }
            splitShellFormula = nil; fields.clear([.outwardThickness])
        }
        shellDirection = direction
    }

    private mutating func splitSymmetricThickness(_ total: Double, unit: LengthUnit) {
        let original = fields.formula(for: amount, field: .amount)
        if original != nil || fields.linksParameter(amount, field: .amount, kind: .length, unit: unit) {
            guard let source = original ?? (try? ParameterFormula(amount, unit: unit)),
                  let half = Self.halfFormula(amount, saved: source, unit: unit) else { return }
            splitShellFormula = SplitShellFormula(total: source, half: half)
            fields.formulas[.amount] = half; amount = half.localized()
        } else {
            amount = exactDimensionText(total / 2, for: .amount, unit: unit)
        }
        fields.copy(.amount, to: .outwardThickness)
    }

    mutating func setIndependentShellFloor(_ enabled: Bool, unit: LengthUnit) {
        hasIndependentShellFloor = enabled
        guard enabled, shellFloorThickness.isEmpty else { return }
        if !fields.linksParameter(amount, field: .amount, kind: .length, unit: unit),
           let wall = try? dimensionValue(.amount, unit: unit) {
            shellFloorThickness = exactDimensionText(wall, for: .floorThickness, unit: unit)
        } else { shellFloorThickness = amount }
    }

    mutating func exactDimensionText(_ value: Double, for field: ModelInputError.Field, unit: LengthUnit) -> String {
        fields.setExact(value, for: field, ofAngle: isAngle(field), unit: unit)
    }

    func hasLiteralLength(_ field: ModelInputError.Field, unit: LengthUnit) -> Bool {
        let text = fields[field]
        return fields.formula(for: text, field: field) == nil && Dimensions.isDimensionLiteral(text, kind: .length, unit: unit)
    }
    fileprivate mutating func editStore(for field: ModelInputError.Field, _ body: (inout NumericFieldStore) -> Void) {
        if field.isHoleDimension { if var hole { body(&hole.fields); self.hole = hole } } else { body(&fields) }
    }
    private func isAngle(_ field: ModelInputError.Field) -> Bool {
        switch field {
        case .rotation, .alignmentTwist, .chamferAngle, .extrudeDraftAngle, .gridAngle, .sweep, .gearPhase, .gearKeyAngle, .gearSpokeAngle, .gearPressure, .gearHelix, .coilPhase, .reverseAngle: true
        case .amount: kind == .revolve || kind == .draft
        default: false
        }
    }
    static func angleText(_ radians: Double) -> String { Dimensions.formatAngle(radians) }
    static func numberText(_ value: Double) -> String {
        value.formatted(.number.precision(.significantDigits(1...17)).grouping(.never))
    }
    private func length(_ unit: LengthUnit) throws -> Double {
        let value = try dimensionValue(.amount, unit: unit)
        guard (0.001...100_000).contains(value) else { throw ModelInputError("Enter a \(amountLabel.lowercased()) from 0.001 to 100,000 mm.", fields: .amount) }
        return value
    }
}

extension Feature.Parameters {
    var solidPlaneCommand: (kind: ModelCommand.Kind, offset: Double)? {
        switch self {
        case .bodyMirror(let value): (.bodyMirror, value.offset)
        case .bodySplit(let value): (.bodySplit, value.offset)
        default: nil
        }
    }
}

struct ModelNumericInput {
    enum Kind: Equatable {
        case length, angle, count, number
        var parameterKind: ParameterKind { switch self { case .length: .length; case .angle: .angle; case .count, .number: .number } }
    }

    struct LinkedScrub {
        let gesture: UUID, command: CADID, field: ModelInputError.Field
        let formula: ParameterFormula, value: Double
        let adjusted: ParameterFormula
    }

    let field: ModelInputError.Field
    let kind: Kind
    private let range: ClosedRange<Double>
    private let keepSign: Bool

    private init(_ field: ModelInputError.Field, _ kind: Kind, _ range: ClosedRange<Double>, keepSign: Bool = false) {
        self.field = field; self.kind = kind; self.range = range; self.keepSign = keepSign
    }

    init?(_ field: ModelInputError.Field, for command: ModelCommand, sketchSpace: SketchCoordinateSpace, unit: LengthUnit = .mm,
          sweepSection: SweepWallSection? = nil, pathPitchLimit: Double? = nil) {
        if command.hole?.preset?.socketHeadEntrance != nil,
           field == .entranceDiameter || field == .entranceDepth || field == .entranceAngle { return nil }
        func countRange(_ r: ClosedRange<Int>) -> ClosedRange<Double> { Double(r.lowerBound)...Double(r.upperBound) }
        func valid(_ v: Double?, in r: ClosedRange<Double>) -> Double? { v.flatMap { r.contains($0) ? $0 : nil } }
        if command.kind == .helicalCoil {
            typealias Coil = HelicalCoilParameters
            switch field {
            case .coilDiameter, .coilEndDiameter:
                guard field == .coilDiameter || command.coilTapered else { return nil }
                let wire = valid(try? command.dimensionValue(.coilWire, unit: unit), in: Coil.wireDiameterRange)
                let thick = command.coilSection == .strip ? valid(try? command.dimensionValue(.coilStripThickness, unit: unit), in: Coil.wireDiameterRange) : nil
                self.init(field, .length, max(Coil.meanDiameterRange.lowerBound, 2 * max(wire ?? 0, thick ?? 0))...Coil.meanDiameterRange.upperBound)
            case .coilWire, .coilStripThickness:
                guard field == .coilWire || command.coilSection == .strip else { return nil }
                let mean = valid(try? command.dimensionValue(.coilDiameter, unit: unit), in: Coil.meanDiameterRange)
                let end = command.coilTapered ? valid(try? command.dimensionValue(.coilEndDiameter, unit: unit), in: Coil.meanDiameterRange) : nil
                let range = Coil.wireDiameterRange, upper = min(range.upperBound, min(mean ?? .infinity, end ?? .infinity) / 2)
                let wall = command.coilHollow ? valid(try? command.dimensionValue(.coilWall, unit: unit), in: Coil.wallThicknessRange(wireDiameter: upper)) : nil
                let lower = max(range.lowerBound, 2 * (wall ?? 0) + 0.02)
                self.init(field, .length, min(lower, upper)...upper)
            case .coilWall:
                guard command.coilHollow else { return nil }
                let d = valid(try? command.dimensionValue(.coilWire, unit: unit), in: Coil.wireDiameterRange)
                self.init(field, .length, Coil.wallThicknessRange(wireDiameter: d ?? Coil.wireDiameterRange.upperBound))
            case .coilPitch, .coilEndPitch:
                guard field == .coilPitch || command.coilVariablePitch else { return nil }
                let turns = valid(try? command.coilTurnCount(unit: unit), in: Coil.turnsRange) ?? Coil.turnsRange.lowerBound, range = Coil.pitchRange
                var upper = Coil.maximumRise / turns
                if command.coilVariablePitch {
                    let other = valid(try? command.dimensionValue(field == .coilPitch ? .coilEndPitch : .coilPitch, unit: unit), in: range) ?? range.lowerBound
                    upper = 2 * upper - other
                }
                self.init(field, .length, range.lowerBound...max(range.lowerBound, min(range.upperBound, upper)))
            case .coilTurns:
                let pitch = valid(try? command.dimensionValue(.coilPitch, unit: unit), in: Coil.pitchRange) ?? Coil.pitchRange.lowerBound
                let end = command.coilVariablePitch ? valid(try? command.dimensionValue(.coilEndPitch, unit: unit), in: Coil.pitchRange) : nil
                self.init(field, .number, Coil.turnsRange.lowerBound...min(Coil.turnsRange.upperBound, Coil.maximumRise / (end.map { (pitch + $0) / 2 } ?? pitch)))
            case .coilPhase: self.init(field, .angle, Coil.phaseRange)
            default: return nil
            }
            return
        }
        let length = 0.001...100_000.0, diameter = 0.002...100_000.0, sweep = 1e-6...(2 * Double.pi)
        let faceLimit = SketchCoordinateSpace.planarFace.coordinateLimit
        let patternLimit = switch command.kind {
        case .hole, .repeatFeature: faceLimit
        case .bodyPattern: command.bodyPatternCoordinateSpace.coordinateLimit
        default: sketchSpace.coordinateLimit
        }
        let unrestricted = -Double.greatestFiniteMagnitude...Double.greatestFiniteMagnitude
        if command.usesTwoSidedRevolve, field == .amount || field == .reverseAngle {
            let other = abs((try? command.dimensionValue(field == .amount ? .reverseAngle : .amount, unit: unit)) ?? 0)
            self.init(field, .angle, sweep.lowerBound...max(sweep.lowerBound, sweep.upperBound - max(sweep.lowerBound, other)), keepSign: field == .amount)
            return
        }
        func pairedCount(_ pairedWith: String) -> ClosedRange<Double> {
            let paired = min(CutPattern.maximumInstances, max(1, (try? command.patternCount(pairedWith, field: field == .columns ? .rows : .columns)) ?? 1))
            return Double(paired == 1 ? 2 : 1)...Double(CutPattern.maximumInstances / paired)
        }
        if command.kind == .repeatFeature, [.columns, .rows, .instances].contains(field) {
            guard field == command.repeatCountField else { return nil }
            self.init(field, .count, countRange(FeatureRepeatParameters.instanceCount)); return
        }
        switch field {
        case .amount:
            if command.kind == .sweep {
                guard command.sweep.hollow else { return nil }
                let range = SweepParameters.wallThicknessRange, limit = sweepSection?.wallLimit(for: command.sweep.wallPlacement) ?? range.upperBound
                self.init(field, .length, range.lowerBound...max(range.lowerBound, min(range.upperBound, limit))); return
            }
            if command.kind == .bodyScale { self.init(field, .number, Double.leastNonzeroMagnitude...Double.greatestFiniteMagnitude); return }
            let angle = command.kind == .revolve || command.kind == .draft
            let range: ClosedRange<Double> = switch command.kind {
            case .revolve: sweep; case .draft: DraftParameters.angleMagnitude
            case .bodyMirror: BodyMirrorParameters.offsetRange; case .bodySplit: BodySplitParameters.offsetRange
            case .shell: ShellParameters.thicknessRange; case .loft: Feature.loftWallThicknessRange
            case .fittedPart: FittedPartParameters.thicknessRange; case .sheetMetal: 0.01...1000
            case .fastenerBlank: SocketHeadFastenerParameters.lengthRange
            case .spurGear: SpurGearParameters.faceWidthRange; case .gearRack: GearRackParameters.faceWidthRange
            default: length
            }
            self.init(field, angle ? .angle : .length, range, keepSign: angle)
        case .cornerRadius(let i), .cornerSetback(let i):
            guard command.kind == .fillet, command.cornerFillet, (0..<3).contains(i) else { return nil }
            self.init(field, .length, VariableFilletParameters.radiusRange)
        case .filletEndRadius where command.kind == .fillet && command.variableFillet: self.init(field, .length, VariableFilletParameters.radiusRange)
        case .filletMiddleRadius, .filletMiddlePercent, .filletStationRadius, .filletStationPercent:
            guard command.kind == .fillet, command.variableFillet else { return nil }
            let indices = 0..<command.filletStationCount
            if indices.contains(where: { field == .filletPercent(at: $0) }) { self.init(field, .number, VariableFilletParameters.percentRange) }
            else if indices.contains(where: { field == .filletRadius(at: $0) }) { self.init(field, .length, VariableFilletParameters.radiusRange) }
            else { return nil }
        case .thinWallThickness where command.acceptsThinWall && command.usesThinWall: self.init(field, .length, SketchDraft.thinWallThicknessRange)
        case .startOffset where command.kind == .draft && command.usesStartOffset: self.init(field, .length, DraftParameters.partingDepthRange)
        case .startOffset where command.acceptsSweepExtent && command.usesStartOffset: self.init(field, .length, ExtrudeParameters.startOffsetRange)
        case .endOffset where command.isToFace: self.init(field, .length, ExtrudeParameters.endOffsetRange)
        case .reverseDistance where command.usesTwoSidedDepth: self.init(field, .length, length)
        case .extrudeDraftAngle where command.acceptsExtrudeDraftAngle: self.init(field, .angle, ExtrudeParameters.draftAngleRange)
        case .threadDiameter, .threadPitch, .threadLength:
            let limits: ClosedRange<Double>? = switch (command.kind, field) {
            case (.thread, .threadDiameter) where command.threadSize == nil: ThreadParameters.diameterRange
            case (.thread, .threadPitch) where command.threadSize == nil: ThreadParameters.pitchRange
            case (.thread, .threadLength):
                (command.threadSize?.pitch ?? ThreadParameters.pitchRange.lowerBound)...((command.usesThreadEntryRelief ? ThreadParameters.advancedMaximumTurns : ThreadParameters.maximumTurns) * (command.threadSize?.pitch ?? ThreadParameters.pitchRange.upperBound))
            case (.leadScrew, .threadDiameter): LeadScrewParameters.diameterRange
            case (.leadScrew, .threadPitch): LeadScrewParameters.pitchRange
            case (.leadScrew, .threadLength): LeadScrewParameters.lengthRange
            case (.matchingNut, .threadLength): MatchingNutParameters.lengthRange
            default: nil
            }
            guard let limits else { return nil }
            self.init(field, .length, limits)
        case .threadStartOffset where command.kind == .thread && command.usesThreadEntryRelief: self.init(field, .length, ThreadParameters.startOffsetRange)
        case .leadStarts where command.kind == .leadScrew: self.init(field, .count, countRange(LeadScrewParameters.startsRange))
        case .gearTeeth where command.kind.usesGearDimensions: self.init(field, .count, countRange(command.gearTeethRange))
        case .gearModule where command.kind.usesGearDimensions:
            self.init(field, .length, command.kind == .gearRack ? GearRackParameters.moduleRange : SpurGearParameters.moduleRange)
        case .gearBore where command.kind == .spurGear && !command.internalGear:
            self.init(field, .length, 0...((try? command.resolvedSpurGear(unit: unit, includeBore: false))?.maximumBoreDiameter ?? diameter.upperBound))
        case .gearSpokeCount, .gearSpokeWidth, .gearSpokeInner, .gearSpokeOuter, .gearSpokeRadius, .gearSpokeAngle:
            guard command.kind == .spurGear, !command.internalGear, command.gearSpokes else { return nil }
            if field == .gearSpokeCount { self.init(field, .count, countRange(SpurGearParameters.Spokes.countRange)) }
            else if field == .gearSpokeAngle { self.init(field, .angle, SpurGearParameters.phaseRange) }
            else { self.init(field, .length, 0.1...diameter.upperBound) }
        case .gearHubDiameter, .gearHubStart, .gearHubEnd:
            guard command.kind == .spurGear, !command.internalGear, command.gearHub else { return nil }
            self.init(field, .length, field == .gearHubDiameter ? 0.2...diameter.upperBound : 0...SpurGearParameters.faceWidthRange.upperBound)
        case .gearKeyWidth, .gearKeyDepth, .gearKeyAngle:
            guard command.kind == .spurGear, !command.internalGear, command.gearKeyway else { return nil }
            if field == .gearKeyAngle { self.init(field, .angle, SpurGearParameters.phaseRange) } else { self.init(field, .length, 0.001...diameter.upperBound) }
        case .gearRim where command.kind == .spurGear && command.internalGear: self.init(field, .length, SpurGearParameters.rimThicknessRange)
        case .gearThinning where command.kind.usesGearDimensions:
            let range = command.kind == .gearRack ? GearRackParameters.moduleRange : SpurGearParameters.moduleRange
            self.init(field, .length, SpurGearParameters.toothThinningRange(module: valid(try? command.dimensionValue(.gearModule, unit: unit), in: range) ?? range.upperBound))
        case .gearPhase where command.kind == .spurGear: self.init(field, .angle, SpurGearParameters.phaseRange)
        case .gearHelix where command.kind.usesGearDimensions && command.wormStarts == nil:
            let limit = command.gearHelixLimit(unit: unit); self.init(field, .angle, -limit...limit)
        case .gearPressure where command.kind.usesGearDimensions: self.init(field, .angle, command.gearPressureRange)
        case .gearProfileShift where command.kind == .spurGear && !command.internalGear && !command.crossAxisGear: self.init(field, .number, SpurGearParameters.profileShiftRange)
        case .rackBase where command.kind == .gearRack: self.init(field, .length, GearRackParameters.baseThicknessRange)
        case .rackTravel where command.kind == .gearRack: self.init(field, .length, GearRackParameters.travelRange)
        case .rackLeftExtension, .rackRightExtension:
            guard command.kind == .gearRack else { return nil }
            self.init(field, .length, GearRackParameters.extensionRange)
        case .nutClearance where command.kind == .matchingNut: self.init(field, .length, MatchingNutParameters.clearanceRange)
        case .otherChamferDistance where command.kind == .chamfer && command.chamferMethod == .twoDistances: self.init(field, .length, length)
        case .chamferAngle where command.kind == .chamfer && command.chamferMethod == .distanceAngle: self.init(field, .angle, DistanceAngleChamferParameters.angleRange)
        case .shellWall(let i) where command.kind == .shell && command.shellWalls.indices.contains(i):
            self.init(field, .length, ShellParameters.thicknessRange)
        case .floorThickness where command.kind == .shell && command.hasIndependentShellFloor: self.init(field, .length, ShellParameters.thicknessRange)
        case .rimWidth, .rimHeight:
            guard command.kind == .shell && command.rimEnabled else { return nil }
            self.init(field, .length, 0.01...100_000)
        case .rimClearance, .rimEndClearance:
            guard command.kind == .shell && command.rimEnabled && command.rimKind == .groove else { return nil }
            self.init(field, .length, 0...100_000)
        case .outwardThickness where command.kind == .shell && command.shellMethod == .thickenTwoSided: self.init(field, .length, ShellParameters.thicknessRange)
        case .centerX, .centerY: self.init(field, .length, -faceLimit...faceLimit)
        case .pitchDiameter where command.usesPitchCircle: self.init(field, .length, HoleParameters.PitchCircle.diameterRange)
        case .seedAngle where command.usesPitchCircle: self.init(field, .angle, HoleParameters.PitchCircle.seedAngleRange)
        case .diameter, .entranceDiameter: self.init(field, .length, diameter)
        case .blindDepth, .entranceDepth: self.init(field, .length, length)
        case .drillPointAngle where command.hole?.hasActiveDrillPoint == true: self.init(field, .angle, HoleParameters.drillPointAngleRange)
        case .entranceAngle: self.init(field, .angle, 1e-6...(.pi - 1e-6))
        case .columns: self.init(field, .count, pairedCount(command.patternRows))
        case .rows: self.init(field, .count, pairedCount(command.patternColumns))
        case .columnSpacing, .rowSpacing: self.init(field, .length, RectangularCutPattern.spacingMagnitude, keepSign: true)
        case .gridAngle where (command.supportsPattern && command.patternKind == .rectangular) || (command.kind == .repeatFeature && command.repeatArrangement != .circular):
            self.init(field, .angle, RectangularCutPattern.angleRange)
        case .axialStep where command.usesHelicalPattern: self.init(field, .length, BodyPatternParameters.axialStepMagnitude, keepSign: true)
        case .instances: self.init(field, .count, (command.usesVariablePathPitch ? 3.0 : 2.0)...Double(CutPattern.maximumInstances))
        case .pathDistance, .pathEndPitch:
            guard command.kind == .pathPattern, command.fixedPathPitch, field == .pathDistance || command.usesVariablePathPitch else { return nil }
            let minimum = SketchParameters.pathDistanceRange.lowerBound
            var upper = pathPitchLimit ?? .greatestFiniteMagnitude
            if command.usesVariablePathPitch, let pathPitchLimit {
                let other = (try? command.dimensionValue(field == .pathDistance ? .pathEndPitch : .pathDistance, unit: unit)) ?? minimum
                upper = 2 * pathPitchLimit - max(minimum, other)
            }
            self.init(field, .length, minimum...max(minimum, upper))
        case .patternCenterX, .patternCenterY: self.init(field, .length, -patternLimit...patternLimit)
        case .sweep: self.init(field, .angle, sweep, keepSign: true)
        case .rotation: self.init(field, .angle, unrestricted)
        case .translation: self.init(field, .length, unrestricted)
        case .pivot where command.usesTransformPivot && command.transformPivot == .custom: self.init(field, .length, RigidTransform.pivotRange)
        case .alignmentGap, .alignmentTwist:
            guard command.usesAlignmentControls, command.kind != .fastenerBlank || command.alignmentFixedReference != nil else { return nil }
            if field == .alignmentGap { self.init(field, .length, RigidTransform.FaceAlignment.gapRange) }
            else { self.init(field, .angle, RigidTransform.FaceAlignment.twistRange) }
        case .fitClearance where command.kind == .fittedPart: self.init(field, .length, FittedPartParameters.clearanceRange)
        default: return nil
        }
    }

    var step: Double {
        switch field {
        case .filletMiddlePercent, .filletStationPercent: 1
        case .coilTurns: 0.25
        case .gearPressure: .pi / 360
        case .coilWall, .coilStripThickness, .gearProfileShift, .nutClearance, .gearThinning: 0.01
        case .coilPitch, .coilEndPitch, .coilWire, .pathDistance, .pathEndPitch, .gearRim, .threadPitch, .fitClearance, .gearModule: 0.1
        default: switch kind { case .angle: .pi / 180; case .number: 0.05; case .length, .count: 1 }
        }
    }
    func bounds(at value: Double) -> ClosedRange<Double> { keepSign && value < 0 ? -range.upperBound ... -range.lowerBound : range }
    func text(in command: ModelCommand) -> String? { field.isHoleDimension ? command.hole?.fields[field] : command.fields[field] }

    func value(in command: ModelCommand, unit: LengthUnit) -> Double? {
        if field == .leadStarts { return (try? command.leadScrewStarts(unit: unit)).map(Double.init) }
        if kind == .count, let text = text(in: command) {
            return (try? command.patternCount(text, field: field, unit: unit)).map(Double.init)
        }
        if kind == .number { return try? command.fields.evaluate(command.fields[field], field: field, kind: .number, unit: unit).value }
        return field.isHoleDimension ? (try? command.hole?.dimensionValue(field, unit: unit))
            : (try? command.dimensionValue(field, unit: unit))
    }

    func linkedExpression(in command: ModelCommand, unit: LengthUnit) -> String? {
        guard let text = text(in: command),
              command.fields.linksParameter(text, field: field, kind: kind.parameterKind, unit: unit) else { return nil }
        return text
    }

    func scrub(to next: Double, unit: LengthUnit, gesture: UUID?, previous: LinkedScrub?,
               in command: inout ModelCommand) throws -> LinkedScrub? {
        guard next.isFinite, kind != .count || Int(exactly: next) != nil else {
            throw ModelInputError("Enter a valid value for this dimension.", fields: field)
        }
        guard let currentValue = value(in: command, unit: unit) else { return nil }
        guard let text = linkedExpression(in: command, unit: unit) else {
            setExact(next, unit: unit, in: &command)
            return nil
        }
        let current = try command.fields.formula(for: text, field: field) ?? ParameterFormula(text, unit: unit)
        let start: (formula: ParameterFormula, value: Double)
        if let previous, gesture == previous.gesture, previous.command == command.id,
           previous.field == field, previous.adjusted == current {
            start = (previous.formula, previous.value)
        } else {
            start = (current, currentValue)
        }
        let tolerance = 4 * max(1, abs(next), abs(start.value)).ulp
        let destination = abs(next - start.value) <= tolerance ? start.value : next
        let adjusted = try start.formula.adjusted(from: start.value, to: destination, as: kind.parameterKind)
        // The command owns the persisted expression, while Hole fields also evaluate in their own store.
        command.fields.formulas[field] = adjusted
        if field.isHoleDimension { command.hole?.fields.formulas[field] = adjusted }
        setText(adjusted.localized(), in: &command)
        guard let gesture else { return nil }
        return LinkedScrub(gesture: gesture, command: command.id, field: field,
                           formula: start.formula, value: start.value, adjusted: adjusted)
    }

    func setText(_ text: String, in command: inout ModelCommand) {
        guard text != self.text(in: command) else { return }
        if field == .diameter { command.clearHolePreset() }
        if field == .threadStartOffset { command.hasThreadStartOffset = true }
        command.editStore(for: field) { $0[field] = text; if kind != .count { $0.type(field) } }
    }

    func setExact(_ value: Double, unit: LengthUnit, in command: inout ModelCommand) {
        if field == .diameter { command.clearHolePreset() }
        if field == .threadStartOffset { command.hasThreadStartOffset = true }
        command.editStore(for: field) {
            switch kind {
            case .count: $0[field] = String(Int(value))
            case .number: $0[field] = ModelCommand.numberText(value)
            case .length, .angle: $0[field] = $0.setExact(value, for: field, ofAngle: kind == .angle, unit: unit)
            }
        }
    }
}

struct HoleCommandDraft: Equatable {
    enum SeedPlacement: String, CaseIterable { case cartesian = "Coordinates", pitchCircle = "Pitch Circle" }
    enum Depth: String, CaseIterable { case blind = "Blind", throughAll = "Through All", toFace = "To Face" }
    enum Entrance: String, CaseIterable { case standard = "Standard", counterbore = "Counterbore", countersink = "Countersink" }

    private(set) var frame: SketchFrame, layoutFrame: SketchFrame
    private(set) var support: FeatureInput
    private(set) var placementOrigin = HoleParameters.PlacementOrigin.authoredFrame
    private(set) var preset: HolePreset?
    private var stored: HoleParameters?
    private var preservesLegacyPlacement = false
    fileprivate var fields: NumericFieldStore
    var usesSketchCenters = false, layoutSketch: CADID?, sketchCenters: [CADID] = []
    var sketchDirection: HoleParameters.SketchDirection?
    var seedPlacement = SeedPlacement.cartesian, depthKind = Depth.blind, usesDrillPoint = false
    var hasActiveDrillPoint: Bool { depthKind == .blind && usesDrillPoint }
    var entrance = Entrance.standard, omittedPositions: Set<HolePatternPosition> = []

    var centerX: String { get { fields[.centerX] } set { fields[.centerX] = newValue } }
    var centerY: String { get { fields[.centerY] } set { fields[.centerY] = newValue } }
    var pitchDiameter: String { get { fields[.pitchDiameter] } set { fields[.pitchDiameter] = newValue } }
    var seedAngle: String { get { fields[.seedAngle] } set { fields[.seedAngle] = newValue } }
    var diameter: String {
        get { fields[.diameter] }
        set {
            guard fields[.diameter] != newValue else { return }
            clearPreset()
            fields[.diameter] = newValue
        }
    }
    var depth: String { get { fields[.blindDepth] } set { fields[.blindDepth] = newValue } }
    var drillPointAngle: String { get { fields[.drillPointAngle] } set { fields[.drillPointAngle] = newValue } }
    var entranceDiameter: String { get { fields[.entranceDiameter] } set { fields[.entranceDiameter] = newValue } }
    var entranceDepth: String { get { fields[.entranceDepth] } set { fields[.entranceDepth] = newValue } }
    var entranceAngle: String { get { fields[.entranceAngle] } set { fields[.entranceAngle] = newValue } }

    init(frame: SketchFrame, layoutFrame: SketchFrame? = nil, support: FeatureInput, unit: LengthUnit) {
        self.frame = frame; self.layoutFrame = layoutFrame ?? frame; self.support = support
        self.fields = NumericFieldStore([
            .centerX: "0", .centerY: "0", .pitchDiameter: "0", .seedAngle: "0",
            .diameter: Dimensions.format(5, unit: unit), .blindDepth: Dimensions.format(5, unit: unit),
            .drillPointAngle: "118", .entranceDiameter: Dimensions.format(8, unit: unit),
            .entranceDepth: Dimensions.format(2.5, unit: unit), .entranceAngle: "90",
        ])
    }

    init(_ parameters: HoleParameters, frame: SketchFrame? = nil, layoutFrame: SketchFrame? = nil,
         support: FeatureInput, unit: LengthUnit, layoutSketch: CADID? = nil) {
        self.init(frame: frame ?? parameters.frame, layoutFrame: layoutFrame, support: support, unit: unit)
        stored = parameters; preservesLegacyPlacement = frame == nil
        preset = parameters.preset
        placementOrigin = parameters.placementOrigin; omittedPositions = parameters.omittedPositions
        usesSketchCenters = parameters.sketchCenters != nil
        sketchDirection = parameters.sketchDirection
        self.layoutSketch = layoutSketch; sketchCenters = parameters.sketchCenters ?? []
        fields.setLoaded(parameters.center.x, for: .centerX, unit: unit)
        fields.setLoaded(parameters.center.y, for: .centerY, unit: unit)
        if let pitch = parameters.pitchCircle {
            seedPlacement = .pitchCircle
            fields.setLoaded(pitch.diameter, for: .pitchDiameter, unit: unit)
            fields.setLoaded(pitch.seedAngle, for: .seedAngle, ofAngle: true, unit: unit)
        }
        fields.setLoaded(parameters.diameter, for: .diameter, unit: unit)
        switch parameters.depth {
        case .blind(let depth): fields.setLoaded(depth, for: .blindDepth, unit: unit)
        case .throughAll: depthKind = .throughAll
        case .toFace: depthKind = .toFace
        }
        if let angle = parameters.drillPointAngle {
            usesDrillPoint = true; fields.setLoaded(angle, for: .drillPointAngle, ofAngle: true, unit: unit)
        }
        switch parameters.entrance {
        case .standard: break
        case .counterbore(let diameter, let depth):
            entrance = .counterbore
            fields.setLoaded(diameter, for: .entranceDiameter, unit: unit)
            fields.setLoaded(depth, for: .entranceDepth, unit: unit)
        case .countersink(let diameter, let angle):
            entrance = .countersink
            fields.setLoaded(diameter, for: .entranceDiameter, unit: unit)
            fields.setLoaded(angle, for: .entranceAngle, ofAngle: true, unit: unit)
        }
    }

    init(sketchLayout: CADID, frame: SketchFrame, direction: HoleParameters.SketchDirection = .normal, unit: LengthUnit) {
        self.init(frame: frame, support: .profile(sketchLayout), unit: unit)
        usesSketchCenters = true
        layoutSketch = sketchLayout
        sketchDirection = direction
    }

    mutating func setSketchPlaneLayout(_ id: CADID?, frame: SketchFrame?) {
        guard sketchDirection != nil else { return }
        if layoutSketch != id { sketchCenters = [] }
        layoutSketch = id
        if let id { support = .profile(id) }
        if let frame {
            self.frame = frame
            layoutFrame = frame
        }
    }

    fileprivate mutating func applyPreset(_ preset: HolePreset, unit: LengthUnit) {
        if case .counterbore(let diameter, let depth)? = preset.socketHeadEntrance {
            entrance = .counterbore
            fields.setLoaded(diameter, for: .entranceDiameter, unit: unit)
            fields.setLoaded(depth, for: .entranceDepth, unit: unit)
            fields.setLoaded(.pi / 2, for: .entranceAngle, ofAngle: true, unit: unit)
        } else if self.preset?.socketHeadEntrance != nil && preset.kind == .tapDrill {
            entrance = .standard
        }
        self.preset = preset
        fields.setLoaded(preset.diameter, for: .diameter, unit: unit)
    }

    fileprivate mutating func clearPreset() {
        guard preset != nil else { return }
        preset = nil; fields.formulas[.diameter] = nil
    }

    func placementCoordinates(at location: SIMD3<Double>) -> Point2 {
        let offset = location - layoutFrame.origin
        return Point2(simd_dot(offset, layoutFrame.xDirection), simd_dot(offset, layoutFrame.yDirection))
    }

    mutating func reattach(to frame: SketchFrame, layoutFrame: SketchFrame? = nil, support: FeatureInput) {
        guard support != self.support else { return }
        self.frame = frame; self.layoutFrame = layoutFrame ?? frame; self.support = support; preservesLegacyPlacement = false
    }

    mutating func setPlacementOrigin(_ origin: HoleParameters.PlacementOrigin, layoutFrame: SketchFrame) {
        placementOrigin = origin; self.layoutFrame = layoutFrame
    }

    mutating func setCartesianCenter(_ center: Point2, unit: LengthUnit) {
        centerX = exactDimensionText(center.x, for: .centerX, unit: unit)
        centerY = exactDimensionText(center.y, for: .centerY, unit: unit)
    }

    mutating func setPitchLocation(_ offset: Point2, unit: LengthUnit) {
        pitchDiameter = exactDimensionText(2 * simd_length(offset), for: .pitchDiameter, unit: unit)
        seedAngle = exactDimensionText(atan2(offset.y, offset.x), for: .seedAngle, unit: unit)
    }

    func cartesianCenter(unit: LengthUnit) throws -> Point2 {
        Point2(try dimensionValue(.centerX, unit: unit), try dimensionValue(.centerY, unit: unit))
    }

    func pitchCircle(unit: LengthUnit) throws -> HoleParameters.PitchCircle {
        try .init(diameter: dimensionValue(.pitchDiameter, unit: unit), seedAngle: dimensionValue(.seedAngle, unit: unit))
    }

    func dimensionValue(_ field: ModelInputError.Field, unit: LengthUnit) throws -> Double {
        guard field.isHoleDimension else { throw ModelInputError("This dimension is unavailable.", fields: field) }
        return try fields.value(for: field, ofAngle: isAngle(field), unit: unit)
    }
    mutating func dimensionWasTyped(_ field: ModelInputError.Field) { fields.type(field) }
    mutating func exactDimensionText(_ value: Double, for field: ModelInputError.Field, unit: LengthUnit) -> String {
        fields.setExact(value, for: field, ofAngle: isAngle(field), unit: unit)
    }
    private func isAngle(_ field: ModelInputError.Field) -> Bool {
        field == .entranceAngle || field == .seedAngle || field == .drillPointAngle
    }

    func depthToDrillPoint(unit: LengthUnit) -> Double? {
        guard hasActiveDrillPoint, let length = try? dimensionValue(.blindDepth, unit: unit), length > 0,
              let diameter = try? dimensionValue(.diameter, unit: unit), diameter > 0,
              let angle = try? dimensionValue(.drillPointAngle, unit: unit),
              HoleParameters.drillPointAngleRange.contains(angle) else { return nil }
        let total = length + HoleParameters.drillPointDepth(diameter: diameter, angle: angle)
        return total.isFinite ? total : nil
    }

    func parameters(unit: LengthUnit, pattern: CutPattern?, endOffset: Double? = nil,
                    multipleTargets: Bool = false) throws -> HoleParameters {
        if sketchDirection != nil {
            guard usesSketchCenters else { throw ModelInputError("Select sketch centers for the hole.", fields: .profile) }
            guard depthKind != .toFace else { throw ModelInputError("Choose Blind or Through All from a sketch plane.", fields: .endFace) }
        }
        let depth: HoleParameters.Depth = switch depthKind {
        case .blind: .blind(try dimensionValue(.blindDepth, unit: unit))
        case .throughAll: .throughAll; case .toFace: .toFace
        }
        let entrance: HoleParameters.Entrance
        if let linked = preset?.socketHeadEntrance {
            entrance = linked
        } else {
            entrance = switch self.entrance {
            case .standard: .standard
            case .counterbore: .counterbore(diameter: try dimensionValue(.entranceDiameter, unit: unit),
                                            depth: try dimensionValue(.entranceDepth, unit: unit))
            case .countersink: .countersink(diameter: try dimensionValue(.entranceDiameter, unit: unit),
                                            angle: try dimensionValue(.entranceAngle, unit: unit))
            }
        }
        let diameter = try preset?.diameter ?? dimensionValue(.diameter, unit: unit)
        let pointAngle = hasActiveDrillPoint ? try dimensionValue(.drillPointAngle, unit: unit) : nil
        if usesSketchCenters {
            return try HoleParameters(frame: frame, center: .zero, diameter: diameter, depth: depth, entrance: entrance,
                                      drillPointAngle: pointAngle, sketchCenters: sketchCenters, endOffset: endOffset, preset: preset,
                                      multipleTargets: multipleTargets, sketchDirection: sketchDirection)
        }
        if seedPlacement == .pitchCircle, case .circular(let circular)? = pattern {
            return try HoleParameters(frame: frame, pitchCircle: pitchCircle(unit: unit), diameter: diameter,
                                      depth: depth, entrance: entrance, circularPattern: circular,
                                      placementOrigin: placementOrigin, omittedPositions: omittedPositions,
                                      drillPointAngle: pointAngle, endOffset: endOffset, preset: preset, multipleTargets: multipleTargets)
        }
        return try HoleParameters(frame: frame, center: cartesianCenter(unit: unit), diameter: diameter,
                                  depth: depth, entrance: entrance, pattern: pattern, placementOrigin: placementOrigin,
                                  omittedPositions: omittedPositions, drillPointAngle: pointAngle, endOffset: endOffset, preset: preset,
                                  multipleTargets: multipleTargets)
            .preservingLegacyPlacement(from: preservesLegacyPlacement && stored?.placementOrigin == placementOrigin ? stored : nil)
    }
}

struct HolePlacementGuide: Equatable {
    let centers: [Point2]
    let radii: [Double]
    let frame: SketchFrame
    let placementOrigin: HoleParameters.PlacementOrigin
    private let patternCenter: Point2?
    private let orbit: Curve?
    private let positions: [HolePatternPosition]
    private let omittedPositions: Set<HolePatternPosition>
    private let sketchDirection: HoleParameters.SketchDirection?

    init(parameters: HoleParameters, frame: SketchFrame, sketchCenters: [Point2]? = nil) {
        let entrance: Double? = switch parameters.entrance {
        case .standard: nil
        case .counterbore(let d, _), .countersink(let d, _): d
        }
        self.init(center: parameters.center, diameter: parameters.diameter, entranceDiameter: entrance,
                  pattern: parameters.pattern, frame: frame, placementOrigin: parameters.placementOrigin,
                  omittedPositions: parameters.omittedPositions,
                  explicitCenters: parameters.sketchCenters == nil ? nil : sketchCenters ?? [], sketchDirection: parameters.sketchDirection)
    }

    fileprivate init(center: Point2, diameter: Double, entranceDiameter: Double?, pattern: CutPattern?, frame: SketchFrame,
                     placementOrigin: HoleParameters.PlacementOrigin, omittedPositions: Set<HolePatternPosition> = [],
                     explicitCenters: [Point2]? = nil, sketchDirection: HoleParameters.SketchDirection? = nil) {
        centers = pattern?.instanceTransforms.map { $0.apply(to: center) } ?? explicitCenters ?? [center]
        if case .circular(let circle)? = pattern {
            let offset = center - circle.center, radius = simd_length(offset)
            patternCenter = circle.center
            orbit = radius == 0 ? nil : .arc(center: circle.center, radius: radius, startAngle: atan2(offset.y, offset.x), sweep: circle.sweep)
        } else {
            patternCenter = nil; orbit = nil
        }
        radii = [diameter / 2] + (entranceDiameter.map { [$0 / 2] } ?? [])
        self.frame = frame; self.placementOrigin = placementOrigin
        self.sketchDirection = sketchDirection
        positions = pattern?.holePositions ?? []; self.omittedPositions = omittedPositions
    }

    var patternedCenters: [(position: HolePatternPosition, center: Point2)] { zip(positions, centers).map { ($0, $1) } }

    var includedCenters: [Point2] {
        guard !positions.isEmpty else { return centers }
        return patternedCenters.compactMap { omittedPositions.contains($0.position) ? nil : $0.center }
    }

    private func crossLines(around center: Point2, span: Double) -> [SIMD3<Double>] {
        let rising = Point2(span, span), falling = Point2(span, -span)
        return [frame.world(center - rising), frame.world(center + rising), frame.world(center - falling), frame.world(center + falling)]
    }

    var referenceOriginLines: [SIMD3<Double>] { placementOrigin == .faceCentroid ? crossLines(around: .zero, span: radii[0] * 0.65) : [] }

    var directionLines: [SIMD3<Double>] {
        guard let sketchDirection else { return [] }
        let axis = sketchDirection == .normal ? frame.normal : -frame.normal
        let length = min(24, max(2, radii[0] * 4))
        let wingX = frame.xDirection * (length * 0.14), wingY = frame.yDirection * (length * 0.14)
        return includedCenters.flatMap { center in
            let origin = frame.world(center), tip = origin + axis * length
            let head = tip - axis * (length * 0.28)
            return [origin, tip, tip, head + wingX, tip, head - wingX, tip, head + wingY, tip, head - wingY]
        }
    }

    var orbitLines: [SIMD3<Double>] {
        guard let patternCenter else { return [] }
        let size = radii[0] * 0.7
        let corners = [Point2(size, 0), Point2(0, size), Point2(-size, 0), Point2(0, -size), Point2(size, 0)]
        func segments(_ points: [Point2]) -> [SIMD3<Double>] {
            zip(points, points.dropFirst()).flatMap { [frame.world($0), frame.world($1)] }
        }
        return segments(corners.map { patternCenter + $0 }) + segments(orbit?.points ?? [])
    }

    var lines: [SIMD3<Double>] {
        let halfTick = radii[0] * 0.45, horizontal = Point2(halfTick, 0), vertical = Point2(0, halfTick)
        var result: [SIMD3<Double>] = []
        func line(_ a: Point2, _ b: Point2) { result.append(frame.world(a)); result.append(frame.world(b)) }
        for center in includedCenters {
            line(center - horizontal, center + horizontal); line(center - vertical, center + vertical)
            for radius in radii {
                let points = Curve.circle(center: center, radius: radius).points
                for (a, b) in zip(points, points.dropFirst()) { line(a, b) }
            }
        }
        return result
    }

    var omittedLines: [SIMD3<Double>] {
        let span = (radii.last ?? radii[0]) * 0.65
        return patternedCenters.filter { omittedPositions.contains($0.position) }.flatMap { crossLines(around: $1, span: span) }
    }
}
