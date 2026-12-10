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

private struct ModelParameterContext: Equatable {
    var values: [String: ParameterValue] = [:]
    var formulas: [ModelInputError.Field: ParameterFormula] = [:]

    func formula(for text: String, field: ModelInputError.Field) -> ParameterFormula? {
        guard let formula = formulas[field], formula.localized() == text else { return nil }
        return formula
    }

    func evaluate(_ text: String, field: ModelInputError.Field, kind: ParameterKind, unit: LengthUnit) throws
        -> (value: Double, usesParameters: Bool) {
        let known = values
        let unit = formula(for: text, field: field)?.lengthUnit ?? unit
        return try ModelInputError.parsing(field, Dimensions.evaluateFormula(text, kind: kind, unit: unit) { name in
            guard let value = known[name] else { throw SketchError.invalid("Unknown parameter “\(name)”.") }
            return value
        })
    }

    func count(_ text: String, field: ModelInputError.Field, unit: LengthUnit) throws -> Int {
        if values.isEmpty { return try ModelInputError.parsing(field, Dimensions.count(text)) }
        let value = try evaluate(text, field: field, kind: .number, unit: unit)
        if !value.usesParameters { return try ModelInputError.parsing(field, Dimensions.count(text)) }
        guard let integer = Int(exactly: value.value) else {
            throw ModelInputError("A pattern count must give a whole number.", fields: field)
        }
        return integer
    }
}

private struct DimensionEdits: Equatable {
    private var exactValues: [ModelInputError.Field: Double] = [:]

    func value(_ text: String, original: Double?, field: ModelInputError.Field, ofAngle: Bool, unit: LengthUnit,
               parameters: ModelParameterContext) throws -> Double {
        if let exact = exactValues[field] ?? original, format(exact, ofAngle: ofAngle, unit: unit) == text { return exact }
        return try parameters.evaluate(text, field: field, kind: ofAngle ? .angle : .length, unit: unit).value
    }

    mutating func type(_ field: ModelInputError.Field) { exactValues[field] = nil }

    mutating func setExact(_ value: Double, for field: ModelInputError.Field, ofAngle: Bool, unit: LengthUnit) -> String {
        exactValues[field] = value
        return format(value, ofAngle: ofAngle, unit: unit)
    }

    mutating func reset(_ fields: [ModelInputError.Field]) {
        for field in fields { exactValues[field] = nil }
    }

    private func format(_ value: Double, ofAngle: Bool, unit: LengthUnit) -> String {
        ofAngle ? ModelCommand.angleText(value) : Dimensions.format(value, unit: unit)
    }
}

struct SketchSession {
    var id = CADID()
    var name = "Sketch"
    // The stored frame lies on the support. Apply the offset after resolving it.
    let frame: SketchFrame
    let support: FeatureInput
    var secondSupport: FeatureInput?
    var thirdSupport: FeatureInput?
    var supports: [FeatureInput] { [support] + [secondSupport, thirdSupport].compactMap { $0 } }
    var projectedEdges: [FeatureInput] = []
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
    var placedFrame: SketchFrame? { try? frame.placed(atSketchOffset: planeOffset.value) }

    var projectedEntities: Set<CADID> {
        Set(projectedEdges.compactMap { if case .projectedEdge(_, _, let id) = $0 { id } else { nil } })
    }

    var linkedEntities: Set<CADID> { draft.linkedGeneratedEntities }

    var visibleConstraints: [SketchConstraint] {
        let links = projectedEntities
        return draft.constraints.filter { !$0.anchorsProjectedCurve(in: links) }
    }
}

struct ShellOpeningChoice {
    let key: String
    let label: String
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
    let source: Set<CADID>
    let created: Set<CADID>
    let documentRevision: UInt64
    var selectionAfterApply: Set<CADID>? = nil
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
    var axis: CADID?
    var linked = false
    var editingLink: CADID?
    var preview: SketchGeometryPreview?
    var previewIsCurrent = false
    var downstreamProblems: [PartHistory.DownstreamProblem] = []
}

struct SketchMoveDraft {
    let id = UUID()
    let selection: Set<CADID>
    var x = "0"
    var y = "0"
    var preview: SketchGeometryPreview?
    var previewIsCurrent = false
    var volumeChanges: [SketchMoveVolumeChange] = []

    func displacement(unit: LengthUnit, parameters: [String: ParameterValue]) throws -> Point2 {
        func length(_ expression: String) throws -> Double {
            try Dimensions.evaluateFormula(expression, kind: .length, unit: unit) { name in
                guard let value = parameters[name] else { throw SketchError.invalid("Unknown parameter “\(name)”.") }
                return value
            }.value
        }
        return try Point2(length(x), length(y))
    }
}

struct SketchPatternDraft {
    enum Kind: String, CaseIterable, Sendable {
        case rectangular = "Rectangular"
        case circular = "Circular"

        var dimensions: [SketchPatternDimension] {
            self == .rectangular ? SketchPatternDimension.rectangularFields : SketchPatternDimension.circularFields
        }

        var symbol: String { self == .rectangular ? "square.grid.2x2" : "circle.dotted" }
    }

    let id = UUID()
    let linkID: CADID
    let sources: [CADID]
    let editing: Bool
    var kind = Kind.rectangular
    var fields: [SketchPatternDimension: String]
    var pickingCenter = false
    var preview: SketchGeometryPreview?
    var previewIsCurrent = false
    var downstreamProblems: [PartHistory.DownstreamProblem] = []
}

extension SketchPatternDimension {
    var label: String {
        switch self {
        case .columns: "Columns"
        case .rows: "Rows"
        case .columnSpacing: "X spacing"
        case .rowSpacing: "Y spacing"
            case .instances: "Instances"
            case .centerX: "Center X"
            case .centerY: "Center Y"
            case .sweep: "Sweep"
        }
    }

    func storedValue(in draft: SketchDraft, patternID: CADID) -> Double? {
        switch self {
        case .columns, .rows, .columnSpacing, .rowSpacing:
            guard let link = draft.rectangularPatterns.first(where: { $0.id == patternID }) else { return nil }
            let values: [Self: Double] = [.columns: Double(link.columns), .rows: Double(link.rows),
                                          .columnSpacing: link.columnSpacing, .rowSpacing: link.rowSpacing]
            return values[self]
        case .instances, .centerX, .centerY, .sweep:
            guard let link = draft.circularPatterns.first(where: { $0.id == patternID }) else { return nil }
            let values: [Self: Double] = [.instances: Double(link.count), .centerX: link.center.x,
                                          .centerY: link.center.y, .sweep: link.sweep]
            return values[self]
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
    let id: CADID
    let name: String
    let current: Double
    let proposed: Double
}

struct SketchClipboardPayload: Codable, Sendable {
    static let currentVersion = 1
    let formatVersion: Int
    let sourceDocument: CADID
    let geometry: SketchClipboardGeometry
    let dimensionFormulas: [SketchDimensionField: ParameterFormula]
    let omittedConstraints: Int
    let detachedOffsets: Int
    let detachedProjections: Int
    var detachedPatterns: Int? = nil
    var detachedMirrors: Int? = nil

    func formulas(for paste: SketchPaste) throws -> [SketchDimensionField: ParameterFormula] {
        let constraints = Dictionary(uniqueKeysWithValues: geometry.constraints.map { ($0.id, $0) })
        var result: [SketchDimensionField: ParameterFormula] = [:]
        for (field, formula) in dimensionFormulas {
            switch field {
            case .scalar(let original):
                if let id = paste.constraintIDs[original], constraints[original]?.kind.hasScalar == true {
                    result[.scalar(id)] = formula
                }
            case .coordinate(let original, let axis):
                if (0..<2).contains(axis), let id = paste.constraintIDs[original],
                   case .point(let point)? = constraints[original]?.value {
                    result[.coordinate(id, axis)] = try formula.adjusted(
                        from: point[axis], to: point[axis] + paste.translation[axis], as: .length)
                }
            case .outlineOffset(let original):
                if let id = paste.outlineIDs[original] { result[.outlineOffset(id)] = formula }
            case .pattern:
                break
            }
        }
        return result
    }
}

struct SketchPasteDraft {
    let id = UUID()
    let payload: SketchClipboardPayload
    let formulasKept: Bool
    var x: String
    var y: String
    var placement: Point2?
    var exactPlacement: Point2?
    var preview: SketchGeometryPreview?

    init(payload: SketchClipboardPayload, in document: CADID, unit: LengthUnit) {
        self.payload = payload
        formulasKept = payload.sourceDocument == document || payload.dimensionFormulas.isEmpty
        let suggested = payload.geometry.anchor + Point2(10, 10)
        x = Dimensions.format(suggested.x, unit: unit)
        y = Dimensions.format(suggested.y, unit: unit)
    }

    mutating func place(at point: Point2, unit: LengthUnit) {
        placement = point
        exactPlacement = point
        x = Dimensions.format(point.x, unit: unit)
        y = Dimensions.format(point.y, unit: unit)
        preview = nil
    }

    func target(unit: LengthUnit, parameters: [String: ParameterValue]) throws -> Point2 {
        func coordinate(_ text: String, axis: Int) throws -> Double {
            if let exactPlacement, Dimensions.format(exactPlacement[axis], unit: unit) == text { return exactPlacement[axis] }
            return try Dimensions.evaluateFormula(text, kind: .length, unit: unit) { name in
                guard let value = parameters[name] else { throw SketchError.invalid("Unknown parameter “\(name)”.") }
                return value
            }.value
        }
        return try Point2(coordinate(x, axis: 0), coordinate(y, axis: 1))
    }
}

struct SketchOutlineDraft {
    enum Direction: String, CaseIterable {
        case inward = "Inward", outward = "Outward"
    }

    let id = UUID()
    var boundary: CADID?
    var distance: String
    var direction = Direction.inward
    var linked = true
    var editingLink: CADID?
    var preview: SketchGeometryPreview?
}

struct SketchFilletDraft {
    enum Kind: String {
        case fillet, chamfer
    }

    struct Review {
        let preview: SketchGeometryPreview
        let removed: [Curve]
        let releasedConstraints: [SketchConstraint]
        let downstreamProblems: [PartHistory.DownstreamProblem]
    }

    let id = UUID()
    let kind: Kind
    var first: CADID?
    var second: CADID?
    var radius: String
    var firstSetback: String
    var usesTwoSetbacks = false
    private var independentSetback: String?
    var secondSetback: String {
        get { independentSetback ?? firstSetback }
        set { independentSetback = newValue }
    }
    var review: Review?
    var reviewIsCurrent = false

    var lines: Set<CADID> { Set([first, second].compactMap { $0 }) }
    var previewMatchesInputs: Bool { review != nil && reviewIsCurrent }

    init(kind: Kind, first: CADID?, second: CADID?, defaultDistance: String) {
        self.kind = kind
        self.first = first
        self.second = second
        radius = defaultDistance
        firstSetback = defaultDistance
    }
}

struct SketchEdgeProjectionDraft {
    let id = UUID()
    let entity: CADID
    let replacing: Bool
    let faceBoundary: Bool
    let returnCamera: Camera
    var construction: Bool
    var body: BodyVersion?
    var source: SceneDocument.Pick?
    var solution: SketchSolution?
    var links: [FeatureInput] = []

    var projectedEntities: [CADID] {
        links.compactMap { if case .projectedEdge(_, _, let id) = $0 { id } else { nil } }
    }
}

struct PathPlaneDraft: Equatable {
    var sketchToReplace: CADID?
    var path: CADID?
    var segment: CADID?
    var endpoint = SketchPathEndpoint.start
    var angle = SketchDimensionInput(value: .pi / 4)
    var angleText = "45"
    var angleIssue: String?
    var distance: SketchDimensionInput?
    var distanceText = ""
    var distanceIssue: String?
    var distanceFrame: SketchFrame?
    var segmentLength: Double?

    var circleAngle: SketchDimensionInput? { endpoint == .customAngle ? angle : nil }
    var currentAngleIssue: String? { circleAngle == nil ? nil : angleIssue }
    var stationDistance: SketchDimensionInput? { endpoint.usesPathDistance ? distance : nil }
    var currentDistanceIssue: String? { endpoint.usesPathDistance ? distanceIssue : nil }
}

extension SketchPathEndpoint {
    func positionTitle(on curve: Curve?, angle: Double? = nil, distance: Double? = nil, unit: LengthUnit = .mm) -> String {
        switch self {
        case .start: return curve?.kind == .circle ? "0°" : "Start"
        case .end: return "End"
        case .quarterTurn: return "90°"
        case .halfTurn: return "180°"
        case .threeQuarterTurn: return "270°"
        case .customAngle: return angle.map { "\(Dimensions.formatAngle($0))°" } ?? "Custom"
        case .distanceFromStart:
            return distance.map { "\(Dimensions.format($0, unit: unit)) \(unit.rawValue) from start" } ?? "From Start"
        case .distanceFromEnd:
            return distance.map { "\(Dimensions.format($0, unit: unit)) \(unit.rawValue) from end" } ?? "From End"
        }
    }
}

struct MidplaneDraft {
    enum Slot: String, CaseIterable {
        case first = "First"
        case second = "Second"
    }

    struct Side: Equatable {
        var body: BodyVersion?
        var face: String?

        var support: FeatureInput? {
            guard let body, let face else { return nil }
            return .face(body, face)
        }
    }

    var sketchToReplace: CADID?
    var first = Side()
    var second = Side()
    var focus = Slot.first
    var frame: SketchFrame?
    var spacing: Double?

    subscript(_ slot: Slot) -> Side {
        get { slot == .first ? first : second }
        set {
            if slot == .first { first = newValue }
            else { second = newValue }
        }
    }
}

struct AngledPlaneDraft {
    enum Picking: String, CaseIterable {
        case face = "Face"
        case edge = "Hinge edge"
    }

    var sketchToReplace: CADID?
    var body: BodyVersion?
    var face: String?
    var edge: String?
    var picking = Picking.face
    var eligibleEdges: [UInt32] = []
    var hinge: SketchHinge?
    var angle = SketchDimensionInput(value: 0)
    var angleText = "0"
    var angleIssue: String?

    var frame: SketchFrame? { try? hinge?.frame(angle: angle.value) }
}

struct VertexPlaneDraft {
    enum Slot: Int, CaseIterable {
        case origin, xDirection, planeSide

        var label: String {
            switch self {
            case .origin: "Origin"
            case .xDirection: "+X direction"
            case .planeSide: "+Y side"
            }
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
        var body: BodyVersion?
        var key: String?

        var support: FeatureInput? {
            guard let body, let key else { return nil }
            return .vertex(body, key)
        }
    }

    var sketchToReplace: CADID?
    var offset: Double = 0
    var focus: Slot = .origin
    var frame: SketchFrame?
    var ready = false
    private var points = Array(repeating: Point(), count: Slot.allCases.count)

    var supports: [FeatureInput] { points.compactMap(\.support) }
    var bodies: Set<BodyVersion> { Set(points.compactMap(\.body)) }
    var placedFrame: SketchFrame? { try? frame?.placed(atSketchOffset: offset) }

    subscript(_ slot: Slot) -> Point {
        get { points[slot.rawValue] }
        set { points[slot.rawValue] = newValue }
    }
}

struct SketchDraftHistory {
    private var past: [SketchSession] = []
    private var future: [SketchSession] = []
    private var lastGesture: UUID?

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func record(_ previous: SketchSession, gesture: UUID?) {
        if gesture == nil || gesture != lastGesture { past.append(previous) }
        future.removeAll()
        lastGesture = gesture
    }

    mutating func undo(from current: SketchSession) -> SketchSession? {
        guard let previous = past.popLast() else { return nil }
        future.append(current)
        lastGesture = nil
        return previous
    }

    mutating func redo(from current: SketchSession) -> SketchSession? {
        guard let next = future.popLast() else { return nil }
        past.append(current)
        lastGesture = nil
        return next
    }
}

enum SketchDimensionEdit {
    case scalar(Double, formula: ParameterFormula? = nil)
    case point(x: Double?, y: Double?, xFormula: ParameterFormula? = nil, yFormula: ParameterFormula? = nil)

    func fields(of constraint: CADID) -> [SketchDimensionField] {
        switch self {
        case .scalar:
            return [.scalar(constraint)]
        case .point(let x, let y, _, _):
            return [x == nil ? nil : .coordinate(constraint, 0),
                    y == nil ? nil : .coordinate(constraint, 1)].compactMap { $0 }
        }
    }

    func applying(to value: SketchConstraint.Value?) -> SketchConstraint.Value? {
        switch (self, value) {
        case (.scalar(let amount, _), .scalar):
            return .scalar(amount)
        case (.point(let x, let y, _, _), .point(let point)):
            return .point(Point2(x ?? point.x, y ?? point.y))
        default:
            return nil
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

    init(value: Double, formula: ParameterFormula? = nil) {
        self.value = value
        self.formula = formula
    }

    init(_ text: String, kind: ParameterKind, unit: LengthUnit, parameters: [String: ParameterValue]) throws {
        let result = try Dimensions.evaluateFormula(text, kind: kind, unit: unit) { name in
            guard let value = parameters[name] else { throw SketchError.invalid("Unknown parameter “\(name)”.") }
            return value
        }
        value = result.value
        formula = result.usesParameters ? try ParameterFormula(text, unit: unit) : nil
    }

    func asRadius() throws -> Self {
        try divided(by: 2)
    }

    func divided(by divisor: Double) throws -> Self {
        let scaledFormula = try formula.map {
            let scale = divisor == 2 ? "2" : String(divisor)
            return try ParameterFormula("(\($0.text)) / \(scale)", unit: $0.lengthUnit, locale: Locale(identifier: "en_US_POSIX"))
        }
        return Self(value: value / divisor, formula: scaledFormula)
    }
}

struct SketchSupportOutline {
    struct Segment {
        let start: Point2
        let end: Point2
    }

    let segments: [Segment]
    let minimum: Point2
    let maximum: Point2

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
    let constraints: Set<CADID>
    let entities: Set<CADID>
    let message: String
}

extension RejectedSketchEdit {
    init(from before: SketchDraft, to after: SketchDraft, message: String) {
        func changed<Item: Identifiable & Equatable>(_ old: [Item], _ new: [Item]) -> [Item] {
            let previous = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let current = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return new.filter { previous[$0.id] != $0 } + old.filter { current[$0.id] == nil }
        }
        let changes = changed(before.constraints, after.constraints)
        constraints = Set(changes.map(\.id))
        let affectedGeometry = changes.flatMap(\.refs).compactMap(\.entityId)
        entities = Set(affectedGeometry + changed(before.entities, after.entities).map(\.id))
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
    enum Support: Hashable {
        case body(BodyVersion)
        case datum(DatumPlane)
    }

    struct HoleEdit {
        let command: ModelCommand
        let camera: Camera
        let patternPick: HolePatternPick?
        let automaticPreview: Bool
        let resumePreview: Bool
        let error: String?
        let inputIssue: ModelInputError?
    }

    enum Source {
        case feature(Feature)
        case hole(HoleEdit)
    }

    struct FaceDetails {
        let plane: SketchFrame
        let properties: (area: Double, centroid: SIMD3<Double>)?
    }

    let source: Source
    let bodies: [EvaluatedBody]
    var support: Support?
    var faceKey: String?
    var frame: SketchFrame?
    var holeLayoutFrame: SketchFrame? = nil
    var faceDetails: FaceDetails?

    var allowsDatum: Bool {
        if case .feature(let feature) = source, case .sketch = feature.parameters { return true }
        return false
    }

    var name: String {
        switch source {
        case .feature(let feature): feature.name
        case .hole(let edit): edit.command.name ?? edit.command.kind.rawValue
        }
    }

    var returnsToHoleEditor: Bool {
        if case .hole = source { return true }
        return false
    }

    var body: EvaluatedBody? {
        guard case .body(let version) = support else { return nil }
        return bodies.first { $0.version == version }
    }

    var originalFrame: SketchFrame? {
        switch source {
        case .hole(let edit): return edit.command.hole?.layoutFrame
        case .feature(let feature):
            return switch feature.parameters {
            case .sketch(let parameters): parameters.frame
            case .hole(let parameters): parameters.frame
            default: nil
            }
        }
    }
}

enum HolePatternPick: Equatable {
    case center, columnStep, rowStep

    var action: String {
        switch self {
        case .center: "Pick Center on Face"
        case .columnStep: "Pick X Step"
        case .rowStep: "Pick Y Step"
        }
    }

    var cancelAction: String {
        switch self {
        case .center: "Cancel Center Pick"
        case .columnStep: "Cancel X Pick"
        case .rowStep: "Cancel Y Pick"
        }
    }

    var prompt: String {
        switch self {
        case .center: "Click the selected face to place the pattern center."
        case .columnStep: "Click the selected face to set the X step from the seed hole."
        case .rowStep: "Click the selected face to set the Y step from the seed hole."
        }
    }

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
    enum Route: String, CaseIterable {
        case single = "Single Segment"
        case connected = "Connected Path"
    }

    enum Picking: String, CaseIterable {
        case section = "Section"
        case path = "Path"
    }

    var pathSketch: CADID?
    var pathEntities: [CADID] = []
    var closesAtStation = false
    var route = Route.single
    var picking = Picking.section
    var hollow = false
    var routeIssue: ModelInputError?
}

struct ProfileContour: Identifiable {
    let entities: [CADID]
    let kindLabel: String
    var id: CADID { entities[0] }

    static func closed(in draft: SketchDraft) -> [Self] {
        let tolerance = SketchSolver.linearTolerance
        let geometry = draft.entities.enumerated().filter { !$0.element.construction }
        let curves = geometry.compactMap { index, entity -> (Int, CADID, Point2, Point2)? in
            guard let start = entity.curve.point(.start), let end = entity.curve.point(.end) else { return nil }
            return (index, entity.id, start, end)
        }
        let endpoints = curves.flatMap { [$0.2, $0.3] }
        let cells = endpoints.map { point in
            SIMD2(Int64(floor(point.x / tolerance)), Int64(floor(point.y / tolerance)))
        }
        var byCell: [SIMD2<Int64>: [Int]] = [:]
        for (index, cell) in cells.enumerated() { byCell[cell, default: []].append(index) }

        // Only a unique, mutual endpoint match can join two ends of a contour.
        func mate(of index: Int) -> Int? {
            let cell = cells[index]
            var mate: Int?
            for row in -1...1 as ClosedRange<Int64> {
                for column in -1...1 as ClosedRange<Int64> {
                    for candidate in byCell[cell &+ SIMD2(column, row)] ?? [] where candidate != index {
                        guard simd_distance(endpoints[candidate], endpoints[index]) <= tolerance else { continue }
                        if mate != nil { return nil }
                        mate = candidate
                    }
                }
            }
            return mate
        }

        let mates = endpoints.indices.map(mate(of:))
        var contours = geometry.compactMap { index, entity -> (Int, Self)? in
            guard case .circle = entity.curve else { return nil }
            return (index, Self(entities: [entity.id], kindLabel: "Circle"))
        }
        var visited: Set<Int> = []
        for seed in curves.indices where !visited.contains(seed) {
            let first = seed * 2
            var entry = first
            var ids: [CADID] = []
            while visited.insert(entry / 2).inserted {
                ids.append(curves[entry / 2].1)
                let exit = entry ^ 1
                guard let next = mates[exit], mates[next] == exit else { break }
                entry = next
                if entry == first {
                    let label = ids.count == 1 ? "1 curve" : "\(ids.count) curves"
                    contours.append((curves[seed].0, Self(entities: ids, kindLabel: label)))
                    break
                }
            }
        }
        return contours.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

struct ModelCommand: Equatable {
    enum Kind: String, CaseIterable {
        case extrude = "Extrude"
        case cut = "Cut"
        case hole = "Hole"
        case revolve = "Revolve"
        case boolean = "Boolean"
        case fillet = "Fillet"
        case chamfer = "Chamfer"
        case transform = "Move / Rotate"
        case bodyPattern = "Body Pattern"
        case bodyMirror = "Mirror Body"
        case bodySplit = "Split Body"
        case shell = "Shell"
        case draft = "Draft Faces"
        case loft = "Loft"
        case sweep = "Sweep"

        var usesProfile: Bool { self == .extrude || self == .cut || self == .revolve || self == .loft || self == .sweep }
        var usesEdges: Bool { self == .fillet || self == .chamfer }
        var createsCopies: Bool { self == .bodyPattern || self == .bodyMirror }
        var usesSolidPlane: Bool { self == .bodyMirror || self == .bodySplit }
        var solidPlaneTitle: String {
            switch self {
            case .bodyPattern: "Pattern plane"
            case .bodySplit: "Split plane"
            default: "Mirror plane"
            }
        }
    }

    enum PatternKind: String, CaseIterable {
        case none = "None"
        case rectangular = "Rectangular"
        case circular = "Circular"
    }

    enum ChamferMethod: String, CaseIterable {
        case symmetric = "Symmetric"
        case twoDistances = "Two Distances"
        case distanceAngle = "Distance and Angle"
    }

    enum BodyRole: String {
        case target = "Target"
        case tool = "Tool"
    }

    enum RevolveAxisSource: String, CaseIterable {
        case constructionLine = "Construction Line"
        case sketchX = "Sketch X"
        case sketchY = "Sketch Y"
        case referenceEdge = "Reference Edge"

        init(_ axis: RevolveParameters.Axis) {
            switch axis {
            case .constructionLine: self = .constructionLine
            case .sketchX: self = .sketchX
            case .sketchY: self = .sketchY
            case .referenceEdge: self = .referenceEdge
            }
        }
    }

    enum TransformMode: String, CaseIterable {
        case axes = "By Axes"
        case faces = "Align Faces"
        case circularEdges = "Align Circular Edges"
    }

    enum AlignmentRole: CaseIterable, Hashable {
        case moving, fixed

        func title(for mode: TransformMode) -> String {
            let role = self == .moving ? "Moving" : "Fixed"
            return mode == .circularEdges ? "\(role) Rim" : "\(role) Face"
        }

        func inputField(for mode: TransformMode) -> ModelInputError.Field {
            if self == .fixed { return .support }
            return mode == .circularEdges ? .edges : .faces
        }
    }

    struct EdgeSlot: Hashable {
        let body: BodyVersion
        let key: String
    }

    private static let defaultPatternStep = 15.0

    var id = CADID()
    var name: String?
    var enabled = true
    let kind: Kind
    var profile: CADID?
    var profileCurveIDs: [CADID]?
    var sweep = SweepCommandDraft()
    var loftProfiles: [CADID?] = [nil, nil]
    var loftSectionIndex = 0
    var loftHollow = false
    var editingProfile: CADID? {
        if kind == .sweep, sweep.picking == .path { return sweep.pathSketch }
        guard kind == .loft else { return profile }
        return loftProfiles.indices.contains(loftSectionIndex) ? loftProfiles[loftSectionIndex] : nil
    }
    var target: BodyVersion?
    var amount: String
    var storedAmount: Double?
    var usesThinWall = false
    var thinWallThickness = ""
    var storedThinWallThickness: Double?
    var usesStartOffset = false
    var startOffset = ""
    var storedStartOffset: Double?
    var direction = ExtrudeParameters.Direction.normal
    var edgeSlots: [EdgeSlot] = []
    var replacingEdgeIndex: Int?
    var variableFillet = false
    var filletEndRadius = ""
    var storedFilletEndRadius: Double?
    var filletStartVertex: String?
    var filletEndVertex: String?
    var chamferMethod = ChamferMethod.symmetric
    var usesChamferReferenceFace: Bool { kind == .chamfer && chamferMethod != .symmetric }
    var chamferReferenceFace: String?
    var otherChamferDistance = ""
    var storedOtherChamferDistance: Double?
    var chamferAngle = "45"
    var storedChamferAngle: Double?
    var edges: [String] {
        get { edgeSlots.map(\.key) }
        set { edgeSlots = target.map { body in newValue.map { EdgeSlot(body: body, key: $0) } } ?? [] }
    }
    var mode = ExtrudeParameters.Mode.newBody
    var extent = ExtrudeParameters.Extent.distance
    var endFace: FeatureInput?
    var patternKind = PatternKind.none
    var patternColumns = "2"
    var patternRows = "1"
    var columnSpacing = "15"
    var rowSpacing = "15"
    var circularCount = "6"
    var circularCenterX = "0"
    var circularCenterY = "0"
    var circularSweep = "360"
    var patternPlane: DatumPlane = .xy
    var patternFace: FeatureInput?
    var patternFaceFrame: SketchFrame?
    var authoredPatternFaceFrame: SketchFrame?
    var bodyPatternFrame: SketchFrame? { patternFace == nil ? SketchFrame(patternPlane) : patternFaceFrame }
    var bodyPatternCoordinateSpace: SketchCoordinateSpace { patternFace == nil ? .datum : .planarFace }
    var storedPattern: CutPattern?
    var patternResult = BodyCopyResult.newBody
    var joinsPatternSource: Bool { kind == .bodyPattern && patternResult == .joinSource }
    private var dimensionEdits = DimensionEdits()
    private var parameterContext = ModelParameterContext()
    var axis: CADID?
    var revolveAxisSource = RevolveAxisSource.constructionLine
    var revolveAxisEdge: EdgeSlot?
    var booleanTools: [BodyVersion] = []
    var tool: BodyVersion? {
        get { booleanTools.first }
        set {
            if let newValue {
                if booleanTools.isEmpty { booleanTools.append(newValue) }
                else { booleanTools[0] = newValue }
            } else if !booleanTools.isEmpty {
                booleanTools.removeFirst()
            }
        }
    }
    var operation = BooleanOperation.union
    var keepBooleanTool = false
    var rotation = ["0", "0", "0"]
    var translation = ["0", "0", "0"]
    var storedTransform: RigidTransform?
    var transformMode = TransformMode.axes
    var alignsReferences: Bool { transformMode != .axes }
    var alignmentMovingReference: FeatureInput?
    var alignmentFixedReference: FeatureInput?
    var alignmentGap = "0"
    var alignmentTwist = "0"
    var alignmentNormalRelation = RigidTransform.FaceAlignment.NormalRelation.opposed
    var hole: HoleCommandDraft?
    var shellOpening: String?
    var hasIndependentShellFloor = false
    var shellFloorThickness = ""
    var draftNeutral: String?
    var draftWalls: [String] = []
    var draftWallChoices: [String] = []
    var solidPlane: FeatureInput = .datum(.yz)
    var mirrorResult = BodyCopyResult.newBody
    var joinsMirrorSource: Bool { kind == .bodyMirror && mirrorResult == .joinSource }
    var joinsCopySource: Bool { joinsMirrorSource || joinsPatternSource }
    var solidPlaneDatum: DatumPlane? {
        if case .datum(let plane) = solidPlane { return plane }
        return nil
    }

    var modelFaceSupport: FeatureInput? {
        if kind.usesSolidPlane { return solidPlane }
        if kind == .bodyPattern { return patternFace }
        if kind == .shell, let target, let shellOpening { return .face(target, shellOpening) }
        if kind == .draft, let target, let draftNeutral { return .face(target, draftNeutral) }
        if usesChamferReferenceFace, let target, let chamferReferenceFace {
            return .face(target, chamferReferenceFace)
        }
        if isToFace { return endFace }
        return hole?.support
    }

    var acceptsSweepExtent: Bool { kind == .extrude || kind == .cut }
    var acceptsSelectedContours: Bool { kind == .revolve || (acceptsSweepExtent && !usesThinWall) }
    var isExtrudedCut: Bool { kind == .cut || (kind == .extrude && mode == .cut) }
    var supportsProfilePattern: Bool { kind == .cut || ((kind == .extrude || kind == .revolve) && mode != .newBody) }
    var sweepExtent: ExtrudeParameters.Extent { extent == .throughAll && !isExtrudedCut ? .distance : extent }
    var isThroughCut: Bool { sweepExtent == .throughAll }
    var isToFace: Bool { (acceptsSweepExtent && sweepExtent == .toFace) || hole?.depthKind == .toFace }
    var endFaceField: ModelInputError.Field { kind == .hole ? .endFace : .support }
    var picksModelFace: Bool {
        kind.usesSolidPlane || kind == .bodyPattern || kind == .shell || kind == .draft || isToFace
            || (kind == .transform && alignsReferences)
            || usesChamferReferenceFace
    }
    var usesHoleSketchCenters: Bool { kind == .hole && hole?.usesSketchCenters == true }
    var supportsPattern: Bool { supportsProfilePattern || (kind == .hole && !usesHoleSketchCenters) || kind == .bodyPattern }
    var usesPitchCircle: Bool { supportsPattern && patternKind == .circular && hole?.seedPlacement == .pitchCircle }

    var needsTarget: Bool {
        kind != .loft && (!kind.usesProfile || kind == .cut || mode != .newBody)
    }

    func accepts(_ role: BodyRole) -> Bool {
        switch role {
        case .target: needsTarget && kind != .hole
        case .tool: kind == .boolean
        }
    }

    func body(in role: BodyRole) -> BodyVersion? {
        role == .target ? target : tool
    }

    func bodyRoleTitle(_ role: BodyRole) -> String {
        if role == .target {
            if kind.createsCopies { return "Source" }
            if kind == .transform && alignsReferences { return "Moving" }
        }
        return role.rawValue
    }

    func alignmentReference(for role: AlignmentRole) -> FeatureInput? {
        role == .moving ? alignmentMovingReference : alignmentFixedReference
    }

    func alignmentSelection(_ input: FeatureInput?) -> (body: BodyVersion, key: String)? {
        switch (transformMode, input) {
        case (.faces, .face(let body, let key)?), (.circularEdges, .edge(let body, let key)?):
            return key.isProvenanceKey ? (body, key) : nil
        default:
            return nil
        }
    }

    func missingEdgeIndices(in body: EvaluatedBody) -> [Int] {
        let mesh = body.scene.mesh
        let available = Set(mesh.edgeReferences.values)
        return edgeSlots.indices.filter { index in
            let slot = edgeSlots[index]
            return slot.body != body.version || !available.contains(mesh.preferredEdgeReference(slot.key))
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
        case .revolve, .draft: "Angle (degrees)"
        case .bodyMirror, .bodySplit: "Plane offset"
        case .shell: "Wall thickness"
        case .loft: "Section wall thickness"
        case .sweep: "Wall thickness"
        default: "Distance"
        }
    }

    func feature(unit: LengthUnit) throws -> Feature {
        var inputs: [FeatureInput] = []
        if kind == .loft {
            let sections = loftProfiles.compactMap { $0 }
            guard Feature.loftSectionCount.contains(sections.count), sections.count == loftProfiles.count,
                  Set(sections).count == sections.count else {
                throw ModelInputError("Choose a different sketch for each loft section.", fields: .profile)
            }
            inputs = sections.map(FeatureInput.profile)
        } else if kind.usesProfile {
            guard let profile else {
                let prompt = usesThinWall ? "Select a sketch path or circle." : "Select a closed sketch profile."
                throw ModelInputError(prompt, fields: .profile)
            }
            inputs.append(.profile(profile))
        }
        let selectedCurves = acceptsSelectedContours ? profileCurveIDs : nil
        if selectedCurves?.isEmpty == true {
            throw ModelInputError("Choose at least one closed contour.", fields: .profile)
        }
        let targetInput: FeatureInput?
        if needsTarget {
            guard let target else {
                throw ModelInputError("Select a \(bodyRoleTitle(.target).lowercased()) body.", fields: .target)
            }
            targetInput = .target(target)
        } else {
            targetInput = nil
        }
        if kind != .sweep, let targetInput { inputs.append(targetInput) }
        let parameters: Feature.Parameters
        switch kind {
        case .extrude, .cut:
            let mode = kind == .cut ? .cut : self.mode
            if isToFace {
                guard case .face? = endFace, let endFace else {
                    throw ModelInputError("Select a planar end face.", fields: .support)
                }
                guard direction != .symmetric else {
                    throw ModelInputError("Choose Normal or Reverse for an extrusion to one face.", fields: .support)
                }
                inputs.append(endFace)
            }
            let distance = sweepExtent == .distance ? try length(unit) : (try? length(unit)) ?? storedAmount ?? 8
            let thickness = usesThinWall ? try dimensionValue(.thinWallThickness, unit: unit) : nil
            if let thickness, !SketchDraft.thinWallThicknessRange.contains(thickness) {
                throw ModelInputError("Enter a wall thickness from 0.002 to 100,000 mm.", fields: .thinWallThickness)
            }
            parameters = .extrude(.init(distance: distance, direction: direction, mode: mode,
                                        extent: sweepExtent, pattern: try repetitionPattern(unit: unit),
                                        thinWallThickness: thickness, startOffset: try extrusionStartOffset(unit: unit),
                                        profileCurveIDs: selectedCurves))
        case .hole:
            guard let hole else { throw ModelInputError("Select a planar face to place the hole.", fields: .support) }
            inputs.append(hole.support)
            if isToFace {
                guard case .face? = endFace, let endFace, endFace != hole.support else {
                    throw ModelInputError("Choose a planar end face distinct from the hole entry.", fields: .endFace)
                }
                inputs.append(endFace)
            }
            if hole.usesSketchCenters {
                guard let layoutSketch = hole.layoutSketch else {
                    throw ModelInputError("Choose a sketch with circles or arcs to place the holes.", fields: .profile)
                }
                inputs.append(.profile(layoutSketch))
            }
            parameters = .hole(try hole.parameters(unit: unit, pattern: repetitionPattern(unit: unit)))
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
                inputs.append(.edge(edge.body, edge.key))
                revolveAxis = .referenceEdge
            }
            let angle = try dimensionValue(.amount, unit: unit)
            guard (1e-6...2 * Double.pi).contains(abs(angle)) else {
                throw ModelInputError("Enter a nonzero angle up to 360°.", fields: .amount)
            }
            parameters = .revolve(.init(angle: angle, mode: mode, axis: revolveAxis, profileCurveIDs: selectedCurves,
                                        pattern: try repetitionPattern(unit: unit)))
        case .fillet, .chamfer:
            guard let target, !edgeSlots.isEmpty else { throw ModelInputError("Select at least one edge.", fields: .edges) }
            guard edgeSlots.allSatisfy({ $0.body == target }) else {
                throw ModelInputError("Replace or remove the edges from the previous target.", fields: .edges)
            }
            let distance = try length(unit)
            if variableFillet {
                guard edgeSlots.count == 1 else {
                    throw ModelInputError("Choose one edge to start the variable-radius fillet.", fields: .edges)
                }
                guard let start = filletStartVertex, let end = filletEndVertex else {
                    throw ModelInputError("Choose an open fillet path with two available endpoints.", fields: .support)
                }
                parameters = .variableFillet(try .init(startRadius: distance,
                                                      endRadius: dimensionValue(.filletEndRadius, unit: unit),
                                                      startVertexKey: start, endVertexKey: end))
            } else if usesChamferReferenceFace {
                guard let chamferReferenceFace, chamferReferenceFace.isProvenanceKey else {
                    throw ModelInputError("Choose a planar reference face shared by the selected edges.", fields: .support)
                }
                inputs.append(.face(target, chamferReferenceFace))
                if chamferMethod == .distanceAngle {
                    parameters = .distanceAngleChamfer(try .init(distance: distance,
                                                                 angle: dimensionValue(.chamferAngle, unit: unit)))
                } else {
                    parameters = .twoDistanceChamfer(try .init(distance: distance,
                                                               otherDistance: dimensionValue(.otherChamferDistance, unit: unit)))
                }
            } else {
                parameters = kind == .fillet ? .fillet(distance) : .chamfer(distance)
            }
            inputs += edgeSlots.map { .edge($0.body, $0.key) }
        case .boolean:
            guard !booleanTools.isEmpty else {
                throw ModelInputError("Select a tool body.", fields: .tool)
            }
            guard booleanTools.count <= Feature.booleanToolLimit else {
                throw ModelInputError("Select at most \(Feature.booleanToolLimit) tool bodies.", fields: .tool)
            }
            let ids = Set(booleanTools.map(\.bodyId))
            guard ids.count == booleanTools.count, target.map({ !ids.contains($0.bodyId) }) == true else {
                throw ModelInputError("Select distinct tool bodies other than the target.", fields: .tool)
            }
            inputs += booleanTools.map(FeatureInput.tool)
            parameters = .boolean(operation, keepTool: keepBooleanTool)
        case .transform:
            if alignsReferences {
                let circular = transformMode == .circularEdges
                let reference = circular ? "circular edge" : "planar face"
                guard let target, let moving = alignmentMovingReference, alignmentSelection(moving)?.body == target else {
                    throw ModelInputError("Choose a \(reference) on the body to move.",
                                          fields: AlignmentRole.moving.inputField(for: transformMode))
                }
                guard let fixed = alignmentFixedReference, let fixedBody = alignmentSelection(fixed)?.body,
                      fixedBody.bodyId != target.bodyId else {
                    throw ModelInputError("Choose a \(reference) on a different body to keep fixed.", fields: .support)
                }
                inputs += [moving, fixed]
                let alignment = try RigidTransform.FaceAlignment(gap: dimensionValue(.alignmentGap, unit: unit),
                                                                 twist: dimensionValue(.alignmentTwist, unit: unit),
                                                                 normalRelation: alignmentNormalRelation,
                                                                 referenceKind: circular ? .circularEdge : .planarFace)
                parameters = .transform(.init(faceAlignment: alignment))
            } else {
                let angles = try (0..<3).map { try dimensionValue(.rotation($0), unit: unit) }
                let offsets = try (0..<3).map { try dimensionValue(.translation($0), unit: unit) }
                parameters = .transform(.init(rotation: SIMD3(angles), translation: SIMD3(offsets)))
            }
        case .bodyPattern:
            guard let pattern = try repetitionPattern(unit: unit) else {
                throw ModelInputError("Choose a rectangular or circular pattern.")
            }
            if let patternFace {
                guard let patternFaceFrame else {
                    throw ModelInputError("Replace the unavailable pattern face.", fields: .support)
                }
                inputs.append(patternFace)
                parameters = .bodyPattern(try .init(faceFrame: authoredPatternFaceFrame ?? patternFaceFrame, pattern: pattern,
                                                     result: patternResult))
            } else {
                parameters = .bodyPattern(try .init(plane: patternPlane, pattern: pattern, result: patternResult))
            }
        case .bodyMirror:
            inputs.append(solidPlane)
            parameters = .bodyMirror(try .init(offset: dimensionValue(.amount, unit: unit), result: mirrorResult))
        case .bodySplit:
            inputs.append(solidPlane)
            parameters = .bodySplit(try .init(offset: dimensionValue(.amount, unit: unit)))
        case .shell:
            guard let support = modelFaceSupport else {
                throw ModelInputError("Choose a planar opening face.", fields: .support)
            }
            inputs.append(support)
            let floor = hasIndependentShellFloor ? try dimensionValue(.floorThickness, unit: unit) : nil
            parameters = .shell(try .init(thickness: dimensionValue(.amount, unit: unit), floorThickness: floor))
        case .draft:
            guard let target, let support = modelFaceSupport else {
                throw ModelInputError("Choose the planar face that stays fixed.", fields: .support)
            }
            guard !draftWalls.isEmpty else {
                throw ModelInputError("Choose at least one wall to taper.", fields: .faces)
            }
            inputs.append(support)
            inputs += draftWalls.map { .face(target, $0) }
            parameters = .draft(try .init(angle: dimensionValue(.amount, unit: unit)))
        case .loft:
            parameters = loftHollow ? .hollowLoft(wallThickness: try length(unit)) : .loft
        case .sweep:
            guard let path = sweep.pathSketch, path != profile else {
                throw ModelInputError("Choose a separate sketch for the sweep path.", fields: .path)
            }
            if let issue = sweep.routeIssue { throw issue }
            guard !sweep.pathEntities.isEmpty else {
                throw ModelInputError("Choose the first path segment at the section center.", fields: .path)
            }
            let wall = sweep.hollow ? try dimensionValue(.amount, unit: unit) : nil
            inputs.append(.profile(path))
            if let targetInput { inputs.append(targetInput) }
            parameters = .sweep(try .init(pathEntityIds: sweep.pathEntities, wallThickness: wall, mode: mode,
                                          closesAtStation: sweep.closesAtStation))
        }
        let fields = parameters.expressionFields
        var expressions: [FeatureExpression] = []
        for (field, type) in fields {
            guard let input = ModelNumericInput(field, for: self, sketchSpace: .datum),
                  let text = input.text(in: self) else { continue }
            if let previous = parameterContext.formula(for: text, field: field) {
                expressions.append(.init(field: field, formula: previous))
            } else if !parameterContext.values.isEmpty,
                      (try? parameterContext.evaluate(text, field: field, kind: type, unit: unit).usesParameters) == true {
                expressions.append(.init(field: field, formula: try ParameterFormula(text, unit: unit)))
            }
        }
        let pattern: CutPattern? = switch parameters {
        case .extrude(let p): p.pattern
        case .revolve(let p): p.pattern
        case .hole(let p): p.pattern
        case .bodyPattern(let p): p.pattern
        default: nil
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
        return Feature(parameters, inputs: inputs, name: name, id: id, enabled: enabled, expressions: expressions)
    }

    func usingParameters(_ values: [String: ParameterValue], expressions: [FeatureExpression] = []) -> Self {
        var command = self
        let context = ModelParameterContext(values: values, formulas: Dictionary(uniqueKeysWithValues: expressions.map { ($0.field, $0.formula) }))
        command.parameterContext = context
        command.hole?.parameterContext = context
        for expression in expressions {
            let input = ModelNumericInput(expression.field, for: command, sketchSpace: .datum)
            input?.setText(expression.formula.localized(), in: &command)
        }
        return command
    }

    func patternCount(_ text: String, field: ModelInputError.Field, unit: LengthUnit = .mm) throws -> Int {
        try parameterContext.count(text, field: field, unit: unit)
    }

    fileprivate func linksParameter(_ text: String, field: ModelInputError.Field, kind: ParameterKind,
                                    unit: LengthUnit) -> Bool {
        guard !parameterContext.values.isEmpty else { return false }
        return (try? parameterContext.evaluate(text, field: field, kind: kind, unit: unit).usesParameters) == true
    }

    mutating func loadPattern(_ pattern: CutPattern?, unit: LengthUnit) {
        storedPattern = pattern
        dimensionEdits.reset([.columnSpacing, .rowSpacing, .patternCenterX, .patternCenterY, .sweep])
        columnSpacing = Dimensions.format(Self.defaultPatternStep, unit: unit)
        rowSpacing = columnSpacing
        switch pattern {
        case nil:
            patternKind = .none
        case .rectangular(let grid):
            patternKind = .rectangular
            patternColumns = String(grid.columns)
            patternRows = String(grid.rows)
            if grid.columns > 1 { columnSpacing = Dimensions.format(grid.columnSpacing, unit: unit) }
            if grid.rows > 1 { rowSpacing = Dimensions.format(grid.rowSpacing, unit: unit) }
        case .circular(let circle):
            patternKind = .circular
            circularCount = String(circle.count)
            circularCenterX = Dimensions.format(circle.center.x, unit: unit)
            circularCenterY = Dimensions.format(circle.center.y, unit: unit)
            circularSweep = Self.angleText(circle.sweep)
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
            let coordinate = column ? local.x : local.y
            let field: ModelInputError.Field = column ? .columnSpacing : .rowSpacing
            let seed = try hole.dimensionValue(column ? .centerX : .centerY, unit: unit)
            let step = coordinate - seed
            guard RectangularCutPattern.spacingMagnitude.contains(abs(step)) else {
                throw ModelInputError("Pick a step from 0.001 to 100,000 mm from the seed along this axis.", fields: field)
            }
            let text = exactDimensionText(step, for: field, unit: unit)
            if column { columnSpacing = text }
            else { rowSpacing = text }
        }
    }

    private func patternCenter(unit: LengthUnit) throws -> Point2 {
        Point2(try dimensionValue(.patternCenterX, unit: unit), try dimensionValue(.patternCenterY, unit: unit))
    }

    mutating func setHolePlacementOrigin(_ origin: HoleParameters.PlacementOrigin, layoutFrame: SketchFrame,
                                         unit: LengthUnit) throws {
        guard let hole, !hole.usesSketchCenters, hole.placementOrigin != origin else { return }
        let shift = hole.placementCoordinates(at: layoutFrame.origin)
        try translateHoleCenters(by: -shift, unit: unit)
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
            try updateHoleCenterCoordinate(.centerX, original: seed.x, value: seed.x + shift.x,
                                           unit: unit, resetting: centering && !circular, in: &updated)
            try updateHoleCenterCoordinate(.centerY, original: seed.y, value: seed.y + shift.y,
                                           unit: unit, resetting: centering && !circular, in: &updated)
        }
        if circular {
            let center = try patternCenter(unit: unit)
            let next = center + shift
            try updateHoleCenterCoordinate(.patternCenterX, original: center.x, value: next.x,
                                           unit: unit, resetting: centering, in: &updated)
            try updateHoleCenterCoordinate(.patternCenterY, original: center.y, value: next.y,
                                           unit: unit, resetting: centering, in: &updated)
            if usesPitchCircle {
                let seed = try hole.pitchCircle(unit: unit).center(around: next)
                guard SketchCoordinateSpace.planarFace.contains(seed) else {
                    throw ModelInputError("The seed center would fall outside the supported coordinates.",
                                          fields: .pitchDiameter, .seedAngle)
                }
            }
        }
        updated.hole?.parameterContext = updated.parameterContext
        self = updated
    }

    private func updateHoleCenterCoordinate(_ field: ModelInputError.Field, original: Double, value: Double,
                                            unit: LengthUnit, resetting: Bool, in updated: inout ModelCommand) throws {
        guard let input = ModelNumericInput(field, for: self, sketchSpace: .planarFace),
              input.bounds(at: value).contains(value), let text = input.text(in: self) else {
            throw ModelInputError("The center would fall outside the supported coordinates.", fields: field)
        }
        if resetting {
            updated.parameterContext.formulas[field] = nil
            input.setExact(value, unit: unit, in: &updated)
        } else if original != value {
            var formula = parameterContext.formula(for: text, field: field)
            if formula == nil, linksParameter(text, field: field, kind: .length, unit: unit) {
                formula = try ParameterFormula(text, unit: unit)
            }
            let adjusted = try formula?.adjusted(from: original, to: value, as: .length)
            updated.parameterContext.formulas[field] = adjusted
            if let adjusted {
                input.setText(adjusted.localized(), in: &updated)
            } else {
                input.setExact(value, unit: unit, in: &updated)
            }
        }
    }

    mutating func setHoleSeedPlacement(_ placement: HoleCommandDraft.SeedPlacement, unit: LengthUnit) {
        guard var hole, !hole.usesSketchCenters, hole.seedPlacement != placement else { return }
        if let orbit = try? patternCenter(unit: unit) {
            switch placement {
            case .pitchCircle:
                if let seed = try? hole.cartesianCenter(unit: unit) { hole.setPitchLocation(seed - orbit, unit: unit) }
            case .cartesian:
                if let pitch = try? hole.pitchCircle(unit: unit) {
                    hole.setCartesianCenter(pitch.center(around: orbit), unit: unit)
                }
            }
        }
        hole.seedPlacement = placement
        self.hole = hole
    }

    mutating func setPatternKind(_ pattern: PatternKind, unit: LengthUnit) {
        if usesPitchCircle, pattern != .circular { setHoleSeedPlacement(.cartesian, unit: unit) }
        if patternKind != pattern { hole?.omittedPositions = [] }
        patternKind = pattern
    }

    mutating func placeHole(at location: SIMD3<Double>, unit: LengthUnit) throws {
        guard var hole, !hole.usesSketchCenters else { return }
        let center = hole.placementCoordinates(at: location)
        if usesPitchCircle {
            hole.setPitchLocation(center - (try patternCenter(unit: unit)), unit: unit)
        } else {
            hole.setCartesianCenter(center, unit: unit)
        }
        self.hole = hole
    }

    func repetitionPattern(unit: LengthUnit) throws -> CutPattern? {
        guard supportsPattern else { return nil }
        func count(_ text: String, field: ModelInputError.Field) throws -> Int {
            try patternCount(text, field: field, unit: unit)
        }
        switch patternKind {
        case .none:
            return nil
        case .rectangular:
            let columns = try count(patternColumns, field: .columns), rows = try count(patternRows, field: .rows)
            return .rectangular(try RectangularCutPattern(
                columns: columns, rows: rows,
                columnSpacing: columns == 1 ? 0 : dimensionValue(.columnSpacing, unit: unit),
                rowSpacing: rows == 1 ? 0 : dimensionValue(.rowSpacing, unit: unit)
            ))
        case .circular:
            let center = try patternCenter(unit: unit)
            let sweep = try dimensionValue(.sweep, unit: unit)
            return .circular(try CircularCutPattern(count: count(circularCount, field: .instances), center: center, sweep: sweep))
        }
    }

    func holePlacementGuide(unit: LengthUnit, sketchCenters: [Point2]? = nil) -> HolePlacementGuide? {
        guard let hole else { return nil }
        func placementValue(_ field: ModelInputError.Field) -> Double? {
            guard let input = ModelNumericInput(field, for: self, sketchSpace: .planarFace),
                  let value = input.value(in: self, unit: unit), input.bounds(at: value).contains(value) else { return nil }
            return value
        }
        guard let shaft = placementValue(.diameter) else { return nil }
        let entrance: Double? = if hole.entrance != .standard,
                                    let diameter = placementValue(.entranceDiameter),
                                    HoleParameters.acceptsEntranceDiameter(diameter, forShaft: shaft) {
            diameter
        } else {
            nil
        }
        if hole.usesSketchCenters {
            guard let sketchCenters, !sketchCenters.isEmpty else { return nil }
            return HolePlacementGuide(center: .zero, diameter: shaft, entranceDiameter: entrance, pattern: nil,
                                      frame: hole.layoutFrame, placementOrigin: .authoredFrame,
                                      explicitCenters: sketchCenters)
        }
        let center: Point2
        if usesPitchCircle {
            guard let pitch = try? hole.pitchCircle(unit: unit),
                  let x = placementValue(.patternCenterX), let y = placementValue(.patternCenterY) else { return nil }
            center = pitch.center(around: Point2(x, y))
        } else {
            guard let x = placementValue(.centerX), let y = placementValue(.centerY) else { return nil }
            center = Point2(x, y)
        }
        // Depth and included angle do not change the openings on the support plane.
        return HolePlacementGuide(center: center, diameter: shaft, entranceDiameter: entrance,
                                  pattern: try? repetitionPattern(unit: unit), frame: hole.layoutFrame,
                                  placementOrigin: hole.placementOrigin, omittedPositions: hole.omittedPositions)
    }

    func dimensionValue(_ field: ModelInputError.Field, unit: LengthUnit) throws -> Double {
        let grid: RectangularCutPattern? = if case .rectangular(let value)? = storedPattern { value } else { nil }
        let circle: CircularCutPattern? = if case .circular(let value)? = storedPattern { value } else { nil }
        let text: String
        let original: Double?
        switch field {
        case .amount: (text, original) = (amount, storedAmount)
        case .filletEndRadius: (text, original) = (filletEndRadius, storedFilletEndRadius)
        case .thinWallThickness: (text, original) = (thinWallThickness, storedThinWallThickness)
        case .startOffset: (text, original) = (startOffset, storedStartOffset)
        case .otherChamferDistance: (text, original) = (otherChamferDistance, storedOtherChamferDistance)
        case .chamferAngle: (text, original) = (chamferAngle, storedChamferAngle)
        case .floorThickness: (text, original) = (shellFloorThickness, nil)
        case .rotation(let index): (text, original) = (rotation[index], storedTransform?.rotation[index])
        case .translation(let index): (text, original) = (translation[index], storedTransform?.translation[index])
        case .alignmentGap: (text, original) = (alignmentGap, storedTransform?.faceAlignment?.gap)
        case .alignmentTwist: (text, original) = (alignmentTwist, storedTransform?.faceAlignment?.twist)
        case .columnSpacing:
            (text, original) = (columnSpacing, grid.flatMap { $0.columns > 1 ? $0.columnSpacing : nil } ?? Self.defaultPatternStep)
        case .rowSpacing:
            (text, original) = (rowSpacing, grid.flatMap { $0.rows > 1 ? $0.rowSpacing : nil } ?? Self.defaultPatternStep)
        case .patternCenterX: (text, original) = (circularCenterX, circle?.center.x)
        case .patternCenterY: (text, original) = (circularCenterY, circle?.center.y)
        case .sweep: (text, original) = (circularSweep, circle?.sweep)
        default: throw ModelInputError("This dimension is unavailable.", fields: field)
        }
        return try dimensionEdits.value(text, original: original, field: field, ofAngle: isAngle(field), unit: unit,
                                        parameters: parameterContext)
    }

    mutating func dimensionWasTyped(_ field: ModelInputError.Field) { dimensionEdits.type(field) }

    mutating func setUsesThinWall(_ enabled: Bool, unit: LengthUnit) {
        usesThinWall = enabled
        guard enabled, storedThinWallThickness == nil, thinWallThickness.isEmpty else { return }
        let thickness = 2.0
        storedThinWallThickness = thickness
        thinWallThickness = exactDimensionText(thickness, for: .thinWallThickness, unit: unit)
    }

    mutating func setUsesStartOffset(_ enabled: Bool, unit: LengthUnit) {
        usesStartOffset = enabled
        guard enabled, storedStartOffset == nil, startOffset.isEmpty else { return }
        let offset = 5.0
        storedStartOffset = offset
        startOffset = exactDimensionText(offset, for: .startOffset, unit: unit)
    }

    func extrusionStartOffset(unit: LengthUnit) throws -> Double? {
        guard acceptsSweepExtent, usesStartOffset else { return nil }
        let offset = try dimensionValue(.startOffset, unit: unit)
        try ExtrudeParameters.validateStartOffset(offset)
        return offset
    }

    mutating func setChamferMethod(_ method: ChamferMethod, unit: LengthUnit) {
        chamferMethod = method
        guard method == .twoDistances, otherChamferDistance.isEmpty else { return }
        let distance = (try? length(unit)) ?? 1
        otherChamferDistance = exactDimensionText(distance, for: .otherChamferDistance, unit: unit)
    }

    mutating func setIndependentShellFloor(_ enabled: Bool, unit: LengthUnit) {
        hasIndependentShellFloor = enabled
        guard enabled, shellFloorThickness.isEmpty else { return }
        if !linksParameter(amount, field: .amount, kind: .length, unit: unit),
           let wall = try? dimensionValue(.amount, unit: unit) {
            shellFloorThickness = exactDimensionText(wall, for: .floorThickness, unit: unit)
        } else {
            shellFloorThickness = amount
        }
    }

    mutating func exactDimensionText(_ value: Double, for field: ModelInputError.Field, unit: LengthUnit) -> String {
        let ofAngle = isAngle(field)
        return dimensionEdits.setExact(value, for: field, ofAngle: ofAngle, unit: unit)
    }

    private func isAngle(_ field: ModelInputError.Field) -> Bool {
        switch field {
        case .rotation, .alignmentTwist, .chamferAngle, .sweep: true
        case .amount: kind == .revolve || kind == .draft
        default: false
        }
    }

    static func angleText(_ radians: Double) -> String {
        Dimensions.formatAngle(radians)
    }

    private func length(_ unit: LengthUnit) throws -> Double {
        let value = try dimensionValue(.amount, unit: unit)
        guard (0.001...100_000).contains(value) else {
            throw ModelInputError("Enter a \(amountLabel.lowercased()) from 0.001 to 100,000 mm.", fields: .amount)
        }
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
    enum Kind: Equatable { case length, angle, count }

    private enum Storage {
        case command(WritableKeyPath<ModelCommand, String>)
        case hole(WritableKeyPath<HoleCommandDraft, String>)
    }

    let field: ModelInputError.Field
    let kind: Kind
    private let storage: Storage
    private let range: ClosedRange<Double>
    private let keepSign: Bool

    private init(_ field: ModelInputError.Field, _ storage: Storage, _ kind: Kind,
                 _ range: ClosedRange<Double>, keepSign: Bool = false) {
        self.field = field
        self.storage = storage
        self.kind = kind
        self.range = range
        self.keepSign = keepSign
    }

    init?(_ field: ModelInputError.Field, for command: ModelCommand, sketchSpace: SketchCoordinateSpace) {
        let length = 0.001...100_000.0
        let diameter = 0.002...100_000.0
        let sweep = 1e-6...(2 * Double.pi)
        let faceLimit = SketchCoordinateSpace.planarFace.coordinateLimit
        let patternLimit = switch command.kind {
        case .hole: faceLimit
        case .bodyPattern: command.bodyPatternCoordinateSpace.coordinateLimit
        default: sketchSpace.coordinateLimit
        }
        let unrestricted = -Double.greatestFiniteMagnitude...Double.greatestFiniteMagnitude
        func count(_ pairedWith: String) -> ClosedRange<Double> {
            let other: ModelInputError.Field = field == .columns ? .rows : .columns
            let paired = min(CutPattern.maximumInstances, max(1, (try? command.patternCount(pairedWith, field: other)) ?? 1))
            return Double(paired == 1 ? 2 : 1)...Double(CutPattern.maximumInstances / paired)
        }
        switch field {
        case .amount:
            let angle = command.kind == .revolve || command.kind == .draft
            let range: ClosedRange<Double> = switch command.kind {
            case .revolve: sweep
            case .draft: DraftParameters.angleMagnitude
            case .bodyMirror: BodyMirrorParameters.offsetRange
            case .bodySplit: BodySplitParameters.offsetRange
            case .shell: ShellParameters.thicknessRange
            case .loft: Feature.loftWallThicknessRange
            case .sweep: SweepParameters.wallThicknessRange
            default: length
            }
            self.init(field, .command(\.amount), angle ? .angle : .length, range, keepSign: angle)
        case .filletEndRadius:
            guard command.kind == .fillet, command.variableFillet else { return nil }
            self.init(field, .command(\.filletEndRadius), .length, VariableFilletParameters.radiusRange)
        case .thinWallThickness:
            guard command.acceptsSweepExtent, command.usesThinWall else { return nil }
            self.init(field, .command(\.thinWallThickness), .length, SketchDraft.thinWallThicknessRange)
        case .startOffset:
            guard command.acceptsSweepExtent, command.usesStartOffset else { return nil }
            self.init(field, .command(\.startOffset), .length, ExtrudeParameters.startOffsetRange)
        case .otherChamferDistance:
            guard command.kind == .chamfer, command.chamferMethod == .twoDistances else { return nil }
            self.init(field, .command(\.otherChamferDistance), .length, length)
        case .chamferAngle:
            guard command.kind == .chamfer, command.chamferMethod == .distanceAngle else { return nil }
            self.init(field, .command(\.chamferAngle), .angle, DistanceAngleChamferParameters.angleRange)
        case .floorThickness:
            guard command.kind == .shell, command.hasIndependentShellFloor else { return nil }
            self.init(field, .command(\.shellFloorThickness), .length, ShellParameters.thicknessRange)
        case .centerX: self.init(field, .hole(\.centerX), .length, -faceLimit...faceLimit)
        case .centerY: self.init(field, .hole(\.centerY), .length, -faceLimit...faceLimit)
        case .pitchDiameter:
            guard command.usesPitchCircle else { return nil }
            self.init(field, .hole(\.pitchDiameter), .length, HoleParameters.PitchCircle.diameterRange)
        case .seedAngle:
            guard command.usesPitchCircle else { return nil }
            self.init(field, .hole(\.seedAngle), .angle, HoleParameters.PitchCircle.seedAngleRange)
        case .diameter: self.init(field, .hole(\.diameter), .length, diameter)
        case .blindDepth: self.init(field, .hole(\.depth), .length, length)
        case .drillPointAngle:
            guard command.hole?.hasActiveDrillPoint == true else { return nil }
            self.init(field, .hole(\.drillPointAngle), .angle, HoleParameters.drillPointAngleRange)
        case .entranceDiameter: self.init(field, .hole(\.entranceDiameter), .length, diameter)
        case .entranceDepth: self.init(field, .hole(\.entranceDepth), .length, length)
        case .entranceAngle: self.init(field, .hole(\.entranceAngle), .angle, 1e-6...(.pi - 1e-6))
        case .columns: self.init(field, .command(\.patternColumns), .count, count(command.patternRows))
        case .rows: self.init(field, .command(\.patternRows), .count, count(command.patternColumns))
        case .columnSpacing:
            self.init(field, .command(\.columnSpacing), .length, RectangularCutPattern.spacingMagnitude, keepSign: true)
        case .rowSpacing:
            self.init(field, .command(\.rowSpacing), .length, RectangularCutPattern.spacingMagnitude, keepSign: true)
        case .instances: self.init(field, .command(\.circularCount), .count, 2...Double(CutPattern.maximumInstances))
        case .patternCenterX: self.init(field, .command(\.circularCenterX), .length, -patternLimit...patternLimit)
        case .patternCenterY: self.init(field, .command(\.circularCenterY), .length, -patternLimit...patternLimit)
        case .sweep: self.init(field, .command(\.circularSweep), .angle, sweep, keepSign: true)
        case .rotation(let index): self.init(field, .command(\ModelCommand.rotation[index]), .angle, unrestricted)
        case .translation(let index): self.init(field, .command(\ModelCommand.translation[index]), .length, unrestricted)
        case .alignmentGap:
            guard command.kind == .transform, command.alignsReferences else { return nil }
            self.init(field, .command(\.alignmentGap), .length, RigidTransform.FaceAlignment.gapRange)
        case .alignmentTwist:
            guard command.kind == .transform, command.alignsReferences else { return nil }
            self.init(field, .command(\.alignmentTwist), .angle, RigidTransform.FaceAlignment.twistRange)
        default: return nil
        }
    }

    var step: Double { kind == .angle ? .pi / 180 : 1 }

    func bounds(at value: Double) -> ClosedRange<Double> {
        keepSign && value < 0 ? -range.upperBound ... -range.lowerBound : range
    }

    func text(in command: ModelCommand) -> String? {
        switch storage {
        case .command(let path): command[keyPath: path]
        case .hole(let path): command.hole?[keyPath: path]
        }
    }

    func value(in command: ModelCommand, unit: LengthUnit) -> Double? {
        if kind == .count, let text = text(in: command) {
            return (try? command.patternCount(text, field: field, unit: unit)).map(Double.init)
        }
        switch storage {
        case .command: return try? command.dimensionValue(field, unit: unit)
        case .hole: return try? command.hole?.dimensionValue(field, unit: unit)
        }
    }

    func linkedExpression(in command: ModelCommand, unit: LengthUnit) -> String? {
        let type: ParameterKind = switch kind {
        case .length: .length
        case .angle: .angle
        case .count: .number
        }
        guard let text = text(in: command), command.linksParameter(text, field: field, kind: type, unit: unit) else { return nil }
        return text
    }

    func setText(_ text: String, in command: inout ModelCommand) {
        guard text != self.text(in: command) else { return }
        switch storage {
        case .command(let path):
            command[keyPath: path] = text
            if kind != .count { command.dimensionWasTyped(field) }
        case .hole(let path):
            command.hole?[keyPath: path] = text
            command.hole?.dimensionWasTyped(field)
        }
    }

    func setExact(_ value: Double, unit: LengthUnit, in command: inout ModelCommand) {
        switch storage {
        case .command(let path):
            let text = kind == .count ? String(Int(value)) : command.exactDimensionText(value, for: field, unit: unit)
            command[keyPath: path] = text
        case .hole(let path):
            if var hole = command.hole {
                let text = hole.exactDimensionText(value, for: field, unit: unit)
                hole[keyPath: path] = text
                command.hole = hole
            }
        }
    }
}

struct HoleCommandDraft: Equatable {
    enum SeedPlacement: String, CaseIterable {
        case cartesian = "Coordinates"
        case pitchCircle = "Pitch Circle"
    }

    enum Depth: String, CaseIterable {
        case blind = "Blind"
        case throughAll = "Through All"
        case toFace = "To Face"
    }

    enum Entrance: String, CaseIterable {
        case standard = "Standard"
        case counterbore = "Counterbore"
        case countersink = "Countersink"
    }

    private(set) var frame: SketchFrame
    private(set) var layoutFrame: SketchFrame
    private(set) var support: FeatureInput
    private(set) var placementOrigin = HoleParameters.PlacementOrigin.authoredFrame
    private var stored: HoleParameters?
    private var preservesLegacyPlacement = false
    private var dimensionEdits = DimensionEdits()
    fileprivate var parameterContext = ModelParameterContext()
    var centerX = "0"
    var centerY = "0"
    var usesSketchCenters = false
    var layoutSketch: CADID?
    var sketchCenters: [CADID] = []
    var seedPlacement = SeedPlacement.cartesian
    var pitchDiameter = "0"
    var seedAngle = "0"
    var diameter: String
    var depthKind = Depth.blind
    var depth: String
    var usesDrillPoint = false
    var drillPointAngle = "118"
    var hasActiveDrillPoint: Bool { depthKind == .blind && usesDrillPoint }
    var entrance = Entrance.standard
    var entranceDiameter: String
    var entranceDepth: String
    var entranceAngle = "90"
    var omittedPositions: Set<HolePatternPosition> = []

    init(frame: SketchFrame, layoutFrame: SketchFrame? = nil, support: FeatureInput, unit: LengthUnit) {
        self.frame = frame
        self.layoutFrame = layoutFrame ?? frame
        self.support = support
        diameter = Dimensions.format(5, unit: unit)
        depth = Dimensions.format(5, unit: unit)
        entranceDiameter = Dimensions.format(8, unit: unit)
        entranceDepth = Dimensions.format(2.5, unit: unit)
    }

    init(_ parameters: HoleParameters, frame: SketchFrame? = nil, layoutFrame: SketchFrame? = nil,
         support: FeatureInput, unit: LengthUnit, layoutSketch: CADID? = nil) {
        self.init(frame: frame ?? parameters.frame, layoutFrame: layoutFrame, support: support, unit: unit)
        stored = parameters
        preservesLegacyPlacement = frame == nil
        placementOrigin = parameters.placementOrigin
        omittedPositions = parameters.omittedPositions
        usesSketchCenters = parameters.sketchCenters != nil
        self.layoutSketch = layoutSketch
        sketchCenters = parameters.sketchCenters ?? []
        centerX = Dimensions.format(parameters.center.x, unit: unit)
        centerY = Dimensions.format(parameters.center.y, unit: unit)
        if let pitch = parameters.pitchCircle {
            seedPlacement = .pitchCircle
            pitchDiameter = Dimensions.format(pitch.diameter, unit: unit)
            seedAngle = ModelCommand.angleText(pitch.seedAngle)
        }
        diameter = Dimensions.format(parameters.diameter, unit: unit)
        switch parameters.depth {
        case .blind(let depth): self.depth = Dimensions.format(depth, unit: unit)
        case .throughAll: depthKind = .throughAll
        case .toFace: depthKind = .toFace
        }
        if let angle = parameters.drillPointAngle {
            usesDrillPoint = true
            drillPointAngle = ModelCommand.angleText(angle)
        }
        switch parameters.entrance {
        case .standard:
            break
        case .counterbore(let diameter, let depth):
            entrance = .counterbore
            entranceDiameter = Dimensions.format(diameter, unit: unit)
            entranceDepth = Dimensions.format(depth, unit: unit)
        case .countersink(let diameter, let angle):
            entrance = .countersink
            entranceDiameter = Dimensions.format(diameter, unit: unit)
            entranceAngle = ModelCommand.angleText(angle)
        }
    }

    func placementCoordinates(at location: SIMD3<Double>) -> Point2 {
        let offset = location - layoutFrame.origin
        return Point2(simd_dot(offset, layoutFrame.xDirection), simd_dot(offset, layoutFrame.yDirection))
    }

    mutating func reattach(to frame: SketchFrame, layoutFrame: SketchFrame? = nil, support: FeatureInput) {
        guard support != self.support else { return }
        self.frame = frame
        self.layoutFrame = layoutFrame ?? frame
        self.support = support
        preservesLegacyPlacement = false
    }

    mutating func setPlacementOrigin(_ origin: HoleParameters.PlacementOrigin, layoutFrame: SketchFrame) {
        placementOrigin = origin
        self.layoutFrame = layoutFrame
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
        let text: String
        let original: Double?
        switch field {
        case .centerX: (text, original) = (centerX, stored?.center.x)
        case .centerY: (text, original) = (centerY, stored?.center.y)
        case .pitchDiameter: (text, original) = (pitchDiameter, stored?.pitchCircle?.diameter)
        case .seedAngle: (text, original) = (seedAngle, stored?.pitchCircle?.seedAngle)
        case .diameter: (text, original) = (diameter, stored?.diameter)
        case .blindDepth:
            text = depth
            original = if case .blind(let value)? = stored?.depth { value } else { nil }
        case .drillPointAngle: (text, original) = (drillPointAngle, stored?.drillPointAngle)
        case .entranceDiameter:
            text = entranceDiameter
            switch stored?.entrance {
            case .counterbore(let value, _)?, .countersink(let value, _)?: original = value
            default: original = nil
            }
        case .entranceDepth:
            text = entranceDepth
            original = if case .counterbore(_, let value)? = stored?.entrance { value } else { nil }
        case .entranceAngle:
            text = entranceAngle
            original = if case .countersink(_, let value)? = stored?.entrance { value } else { nil }
        default: throw ModelInputError("This dimension is unavailable.", fields: field)
        }
        return try dimensionEdits.value(text, original: original, field: field, ofAngle: isAngle(field), unit: unit,
                                        parameters: parameterContext)
    }

    mutating func dimensionWasTyped(_ field: ModelInputError.Field) { dimensionEdits.type(field) }

    mutating func exactDimensionText(_ value: Double, for field: ModelInputError.Field, unit: LengthUnit) -> String {
        dimensionEdits.setExact(value, for: field, ofAngle: isAngle(field), unit: unit)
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

    func parameters(unit: LengthUnit, pattern: CutPattern?) throws -> HoleParameters {
        let depth: HoleParameters.Depth = switch depthKind {
        case .blind: .blind(try dimensionValue(.blindDepth, unit: unit))
        case .throughAll: .throughAll
        case .toFace: .toFace
        }
        let entrance: HoleParameters.Entrance
        switch self.entrance {
        case .standard:
            entrance = .standard
        case .counterbore:
            entrance = .counterbore(diameter: try dimensionValue(.entranceDiameter, unit: unit),
                                    depth: try dimensionValue(.entranceDepth, unit: unit))
        case .countersink:
            entrance = .countersink(diameter: try dimensionValue(.entranceDiameter, unit: unit),
                                    angle: try dimensionValue(.entranceAngle, unit: unit))
        }
        let diameter = try dimensionValue(.diameter, unit: unit)
        let pointAngle = hasActiveDrillPoint ? try dimensionValue(.drillPointAngle, unit: unit) : nil
        if usesSketchCenters {
            return try HoleParameters(frame: frame, center: .zero, diameter: diameter, depth: depth, entrance: entrance,
                                      drillPointAngle: pointAngle, sketchCenters: sketchCenters)
        }
        if seedPlacement == .pitchCircle, case .circular(let circular)? = pattern {
            return try HoleParameters(frame: frame, pitchCircle: pitchCircle(unit: unit), diameter: diameter,
                                      depth: depth, entrance: entrance, circularPattern: circular,
                                      placementOrigin: placementOrigin, omittedPositions: omittedPositions,
                                      drillPointAngle: pointAngle)
        }
        return try HoleParameters(frame: frame, center: cartesianCenter(unit: unit), diameter: diameter,
                                  depth: depth, entrance: entrance, pattern: pattern, placementOrigin: placementOrigin,
                                  omittedPositions: omittedPositions, drillPointAngle: pointAngle)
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

    init(parameters: HoleParameters, frame: SketchFrame, sketchCenters: [Point2]? = nil) {
        let entrance: Double? = switch parameters.entrance {
        case .standard: nil
        case .counterbore(let diameter, _), .countersink(let diameter, _): diameter
        }
        self.init(center: parameters.center, diameter: parameters.diameter, entranceDiameter: entrance,
                  pattern: parameters.pattern, frame: frame, placementOrigin: parameters.placementOrigin,
                  omittedPositions: parameters.omittedPositions,
                  explicitCenters: parameters.sketchCenters == nil ? nil : sketchCenters ?? [])
    }

    fileprivate init(center: Point2, diameter: Double, entranceDiameter: Double?, pattern: CutPattern?, frame: SketchFrame,
                     placementOrigin: HoleParameters.PlacementOrigin, omittedPositions: Set<HolePatternPosition> = [],
                     explicitCenters: [Point2]? = nil) {
        switch pattern {
        case .rectangular(let grid):
            patternCenter = nil
            orbit = nil
            centers = (0..<grid.rows).flatMap { row in
                (0..<grid.columns).map { column in
                    center + Point2(Double(column) * grid.columnSpacing, Double(row) * grid.rowSpacing)
                }
            }
        case .circular(let pattern):
            let offset = center - pattern.center
            let radius = simd_length(offset)
            patternCenter = pattern.center
            orbit = radius == 0 ? nil : .arc(center: pattern.center, radius: radius,
                                            startAngle: atan2(offset.y, offset.x), sweep: pattern.sweep)
            centers = (0..<pattern.count).map { index in
                let angle = pattern.angle(at: index)
                return pattern.center + Point2(offset.x * cos(angle) - offset.y * sin(angle),
                                               offset.x * sin(angle) + offset.y * cos(angle))
            }
        case nil:
            patternCenter = nil
            orbit = nil
            centers = explicitCenters ?? [center]
        }
        radii = [diameter / 2] + (entranceDiameter.map { [$0 / 2] } ?? [])
        self.frame = frame
        self.placementOrigin = placementOrigin
        positions = pattern?.holePositions ?? []
        self.omittedPositions = omittedPositions
    }

    var patternedCenters: [(position: HolePatternPosition, center: Point2)] {
        zip(positions, centers).map { (position: $0, center: $1) }
    }

    var includedCenters: [Point2] {
        guard !positions.isEmpty else { return centers }
        return patternedCenters.compactMap { omittedPositions.contains($0.position) ? nil : $0.center }
    }

    var referenceOriginLines: [SIMD3<Double>] {
        guard placementOrigin == .faceCentroid else { return [] }
        let size = radii[0] * 0.65
        let rising = Point2(size, size)
        let falling = Point2(size, -size)
        return [frame.world(-rising), frame.world(rising), frame.world(-falling), frame.world(falling)]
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
        let halfTick = radii[0] * 0.45
        var result: [SIMD3<Double>] = []
        func line(_ a: Point2, _ b: Point2) {
            result.append(frame.world(a))
            result.append(frame.world(b))
        }
        for center in includedCenters {
            let horizontal = Point2(halfTick, 0)
            let vertical = Point2(0, halfTick)
            line(center - horizontal, center + horizontal)
            line(center - vertical, center + vertical)
            for radius in radii {
                let points = Curve.circle(center: center, radius: radius).points
                for (a, b) in zip(points, points.dropFirst()) { line(a, b) }
            }
        }
        return result
    }

    var omittedLines: [SIMD3<Double>] {
        let span = (radii.last ?? radii[0]) * 0.65
        let rising = Point2(span, span), falling = Point2(span, -span)
        return patternedCenters.filter { omittedPositions.contains($0.position) }.flatMap { _, center in
            [frame.world(center - rising), frame.world(center + rising),
             frame.world(center - falling), frame.world(center + falling)]
        }
    }
}
