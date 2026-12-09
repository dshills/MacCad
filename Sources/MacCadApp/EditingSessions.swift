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

private struct DimensionEdits: Equatable {
    private var exactValues: [ModelInputError.Field: Double] = [:]

    func value(_ text: String, original: Double?, field: ModelInputError.Field, ofAngle: Bool, unit: LengthUnit) throws -> Double {
        if let exact = exactValues[field] ?? original, format(exact, ofAngle: ofAngle, unit: unit) == text { return exact }
        return try ModelInputError.parsing(field, ofAngle ? Dimensions.angle(text) : Dimensions.length(text, unit: unit))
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
    let frame: SketchFrame
    let support: FeatureInput
    var draft = SketchDraft()
    var status: SketchSolution.Status?
    var degreesOfFreedom: Int?
    var enabled = true
    var supportOutline: SketchSupportOutline?
}

enum SketchDimensionEdit {
    case scalar(Double)
    case point(x: Double?, y: Double?)

    func fields(of constraint: CADID) -> [SketchDimensionField] {
        switch self {
        case .scalar:
            return [.scalar(constraint)]
        case .point(let x, let y):
            return [x == nil ? nil : .coordinate(constraint, 0),
                    y == nil ? nil : .coordinate(constraint, 1)].compactMap { $0 }
        }
    }

    func applying(to value: SketchConstraint.Value?) -> SketchConstraint.Value? {
        switch (self, value) {
        case (.scalar(let amount), .scalar):
            return .scalar(amount)
        case (.point(let x, let y), .point(let point)):
            return .point(Point2(x ?? point.x, y ?? point.y))
        default:
            return nil
        }
    }
}

enum SketchDimensionField: Hashable {
    case scalar(CADID)
    case coordinate(CADID, Int)

    var constraint: CADID {
        switch self {
        case .scalar(let id), .coordinate(let id, _): id
        }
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

    let source: Source
    let bodies: [EvaluatedBody]
    var support: Support?
    var faceKey: String?
    var frame: SketchFrame?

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
        guard command.hole != nil else { return false }
        switch self {
        case .center: return command.patternKind == .circular
        case .columnStep: return command.patternKind == .rectangular && (Dimensions.integer(command.patternColumns) ?? 0) > 1
        case .rowStep: return command.patternKind == .rectangular && (Dimensions.integer(command.patternRows) ?? 0) > 1
        }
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

        var usesProfile: Bool { self == .extrude || self == .cut || self == .revolve }
        var usesEdges: Bool { self == .fillet || self == .chamfer }
    }

    enum PatternKind: String, CaseIterable {
        case none = "None"
        case rectangular = "Rectangular"
        case circular = "Circular"
    }

    enum BodyRole: String {
        case target = "Target"
        case tool = "Tool"
    }

    struct EdgeSlot: Equatable {
        let body: BodyVersion
        let key: String
    }

    private static let defaultPatternStep = 15.0

    var id = CADID()
    var name: String?
    var enabled = true
    let kind: Kind
    var profile: CADID?
    var target: BodyVersion?
    var amount: String
    var storedAmount: Double?
    var direction = ExtrudeParameters.Direction.normal
    var edgeSlots: [EdgeSlot] = []
    var replacingEdgeIndex: Int?
    var edges: [String] {
        get { edgeSlots.map(\.key) }
        set { edgeSlots = target.map { body in newValue.map { EdgeSlot(body: body, key: $0) } } ?? [] }
    }
    var mode = ExtrudeParameters.Mode.newBody
    var extent = ExtrudeParameters.Extent.distance
    var patternKind = PatternKind.none
    var patternColumns = "2"
    var patternRows = "1"
    var columnSpacing = "15"
    var rowSpacing = "15"
    var circularCount = "6"
    var circularCenterX = "0"
    var circularCenterY = "0"
    var circularSweep = "360"
    var storedPattern: CutPattern?
    private var dimensionEdits = DimensionEdits()
    var axis: CADID?
    var tool: BodyVersion?
    var operation = BooleanOperation.union
    var rotation = ["0", "0", "0"]
    var translation = ["0", "0", "0"]
    var storedTransform: RigidTransform?
    var hole: HoleCommandDraft?

    var isExtrudedCut: Bool { kind == .cut || (kind == .extrude && mode == .cut) }
    var isThroughCut: Bool { isExtrudedCut && extent == .throughAll }
    var supportsCutPattern: Bool { isExtrudedCut || kind == .hole }

    var needsTarget: Bool { !kind.usesProfile || kind == .cut || mode != .newBody }

    func accepts(_ role: BodyRole) -> Bool {
        switch role {
        case .target: needsTarget && kind != .hole
        case .tool: kind == .boolean
        }
    }

    func body(in role: BodyRole) -> BodyVersion? {
        role == .target ? target : tool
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
        case .fillet: "Radius"
        case .revolve: "Angle (degrees)"
        default: "Distance"
        }
    }

    func feature(unit: LengthUnit) throws -> Feature {
        var inputs: [FeatureInput] = []
        if kind.usesProfile {
            guard let profile else { throw ModelInputError("Select a closed sketch profile.", fields: .profile) }
            inputs.append(.profile(profile))
        }
        if needsTarget {
            guard let target else { throw ModelInputError("Select a target body.", fields: .target) }
            inputs.append(.target(target))
        }
        let parameters: Feature.Parameters
        switch kind {
        case .extrude, .cut:
            let mode = kind == .cut ? .cut : self.mode
            let distance = isThroughCut ? (try? length(unit)) ?? 8 : try length(unit)
            parameters = .extrude(.init(distance: distance, direction: direction, mode: mode,
                                        extent: isExtrudedCut ? extent : .distance, pattern: try cutPattern(unit: unit)))
        case .hole:
            guard let hole else { throw ModelInputError("Select a planar face to place the hole.", fields: .support) }
            inputs.append(hole.support)
            parameters = .hole(try hole.parameters(unit: unit, pattern: cutPattern(unit: unit)))
        case .revolve:
            guard let axis else { throw ModelInputError("Select a construction line as the axis.", fields: .axis) }
            let angle = try dimensionValue(.amount, unit: unit)
            guard (1e-6...2 * Double.pi).contains(abs(angle)) else {
                throw ModelInputError("Enter a nonzero angle up to 360°.", fields: .amount)
            }
            parameters = .revolve(.init(angle: angle, mode: mode, axisEntityId: axis))
        case .fillet, .chamfer:
            guard let target, !edgeSlots.isEmpty else { throw ModelInputError("Select at least one edge.", fields: .edges) }
            guard edgeSlots.allSatisfy({ $0.body == target }) else {
                throw ModelInputError("Replace or remove the edges from the previous target.", fields: .edges)
            }
            inputs += edgeSlots.map { .edge($0.body, $0.key) }
            let distance = try length(unit)
            parameters = kind == .fillet ? .fillet(distance) : .chamfer(distance)
        case .boolean:
            guard let tool else { throw ModelInputError("Select a tool body.", fields: .tool) }
            guard tool.bodyId != target?.bodyId else {
                throw ModelInputError("Select a different body as the tool.", fields: .tool)
            }
            inputs.append(.tool(tool))
            parameters = .boolean(operation)
        case .transform:
            let angles = try (0..<3).map { try dimensionValue(.rotation($0), unit: unit) }
            let offsets = try (0..<3).map { try dimensionValue(.translation($0), unit: unit) }
            parameters = .transform(.init(rotation: SIMD3(angles), translation: SIMD3(offsets)))
        }
        return Feature(parameters, inputs: inputs, name: name, id: id, enabled: enabled)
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
        guard let hole else { return }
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

    func cutPattern(unit: LengthUnit) throws -> CutPattern? {
        guard supportsCutPattern else { return nil }
        func count(_ text: String, field: ModelInputError.Field) throws -> Int {
            guard let parsed = Dimensions.integer(text) else {
                throw ModelInputError("Enter a whole number for the pattern count.", fields: field)
            }
            return parsed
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
            let center = Point2(try dimensionValue(.patternCenterX, unit: unit), try dimensionValue(.patternCenterY, unit: unit))
            let sweep = try dimensionValue(.sweep, unit: unit)
            return .circular(try CircularCutPattern(count: count(circularCount, field: .instances), center: center, sweep: sweep))
        }
    }

    func holePlacementGuide(unit: LengthUnit) -> HolePlacementGuide? {
        guard let hole else { return nil }
        func placementValue(_ field: ModelInputError.Field) -> Double? {
            guard let input = ModelNumericInput(field, for: self, sketchSpace: .planarFace),
                  let value = input.value(in: self, unit: unit), input.bounds(at: value).contains(value) else { return nil }
            return value
        }
        guard let x = placementValue(.centerX), let y = placementValue(.centerY),
              let shaft = placementValue(.diameter) else { return nil }
        var entrance: Double?
        if hole.entrance != .standard, let diameter = placementValue(.entranceDiameter),
           HoleParameters.acceptsEntranceDiameter(diameter, forShaft: shaft) {
            entrance = diameter
        }
        // Depth and included angle do not change the openings on the support plane.
        return HolePlacementGuide(center: Point2(x, y), diameter: shaft, entranceDiameter: entrance,
                                  pattern: try? cutPattern(unit: unit), frame: hole.layoutFrame)
    }

    func dimensionValue(_ field: ModelInputError.Field, unit: LengthUnit) throws -> Double {
        let grid: RectangularCutPattern? = if case .rectangular(let value)? = storedPattern { value } else { nil }
        let circle: CircularCutPattern? = if case .circular(let value)? = storedPattern { value } else { nil }
        let text: String
        let original: Double?
        switch field {
        case .amount: (text, original) = (amount, storedAmount)
        case .rotation(let index): (text, original) = (rotation[index], storedTransform?.rotation[index])
        case .translation(let index): (text, original) = (translation[index], storedTransform?.translation[index])
        case .columnSpacing:
            (text, original) = (columnSpacing, grid.flatMap { $0.columns > 1 ? $0.columnSpacing : nil } ?? Self.defaultPatternStep)
        case .rowSpacing:
            (text, original) = (rowSpacing, grid.flatMap { $0.rows > 1 ? $0.rowSpacing : nil } ?? Self.defaultPatternStep)
        case .patternCenterX: (text, original) = (circularCenterX, circle?.center.x)
        case .patternCenterY: (text, original) = (circularCenterY, circle?.center.y)
        case .sweep: (text, original) = (circularSweep, circle?.sweep)
        default: throw ModelInputError("This dimension is unavailable.", fields: field)
        }
        return try dimensionEdits.value(text, original: original, field: field, ofAngle: isAngle(field), unit: unit)
    }

    mutating func dimensionWasTyped(_ field: ModelInputError.Field) { dimensionEdits.type(field) }

    mutating func exactDimensionText(_ value: Double, for field: ModelInputError.Field, unit: LengthUnit) -> String {
        let ofAngle = isAngle(field)
        return dimensionEdits.setExact(value, for: field, ofAngle: ofAngle, unit: unit)
    }

    private func isAngle(_ field: ModelInputError.Field) -> Bool {
        switch field {
        case .rotation, .sweep: true
        case .amount: kind == .revolve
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
        let patternLimit = command.kind == .hole ? faceLimit : sketchSpace.coordinateLimit
        let unrestricted = -Double.greatestFiniteMagnitude...Double.greatestFiniteMagnitude
        func count(_ pairedWith: String) -> ClosedRange<Double> {
            let paired = min(CutPattern.maximumInstances, max(1, Dimensions.integer(pairedWith) ?? 1))
            return Double(paired == 1 ? 2 : 1)...Double(CutPattern.maximumInstances / paired)
        }
        switch field {
        case .amount:
            let angle = command.kind == .revolve
            self.init(field, .command(\.amount), angle ? .angle : .length, angle ? sweep : length, keepSign: angle)
        case .centerX: self.init(field, .hole(\.centerX), .length, -faceLimit...faceLimit)
        case .centerY: self.init(field, .hole(\.centerY), .length, -faceLimit...faceLimit)
        case .diameter: self.init(field, .hole(\.diameter), .length, diameter)
        case .blindDepth: self.init(field, .hole(\.depth), .length, length)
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
        if kind == .count { return text(in: command).flatMap(Dimensions.integer).map(Double.init) }
        switch storage {
        case .command: return try? command.dimensionValue(field, unit: unit)
        case .hole: return try? command.hole?.dimensionValue(field, unit: unit)
        }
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
    enum Depth: String, CaseIterable {
        case blind = "Blind"
        case throughAll = "Through All"
    }

    enum Entrance: String, CaseIterable {
        case standard = "Standard"
        case counterbore = "Counterbore"
        case countersink = "Countersink"
    }

    private(set) var frame: SketchFrame
    private(set) var layoutFrame: SketchFrame
    private(set) var support: FeatureInput
    private var stored: HoleParameters?
    private var preservesLegacyPlacement = false
    private var dimensionEdits = DimensionEdits()
    var centerX = "0"
    var centerY = "0"
    var diameter: String
    var depthKind = Depth.blind
    var depth: String
    var entrance = Entrance.standard
    var entranceDiameter: String
    var entranceDepth: String
    var entranceAngle = "90"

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
         support: FeatureInput, unit: LengthUnit) {
        self.init(frame: frame ?? parameters.frame, layoutFrame: layoutFrame, support: support, unit: unit)
        stored = parameters
        preservesLegacyPlacement = frame == nil
        centerX = Dimensions.format(parameters.center.x, unit: unit)
        centerY = Dimensions.format(parameters.center.y, unit: unit)
        diameter = Dimensions.format(parameters.diameter, unit: unit)
        switch parameters.depth {
        case .blind(let depth): self.depth = Dimensions.format(depth, unit: unit)
        case .throughAll: depthKind = .throughAll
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

    mutating func reattach(to frame: SketchFrame, support: FeatureInput) {
        guard support != self.support else { return }
        self.frame = frame
        layoutFrame = frame
        self.support = support
        preservesLegacyPlacement = false
    }

    mutating func place(at location: SIMD3<Double>, unit: LengthUnit) {
        let center = placementCoordinates(at: location)
        centerX = exactDimensionText(center.x, for: .centerX, unit: unit)
        centerY = exactDimensionText(center.y, for: .centerY, unit: unit)
    }

    func dimensionValue(_ field: ModelInputError.Field, unit: LengthUnit) throws -> Double {
        let text: String
        let original: Double?
        switch field {
        case .centerX: (text, original) = (centerX, stored?.center.x)
        case .centerY: (text, original) = (centerY, stored?.center.y)
        case .diameter: (text, original) = (diameter, stored?.diameter)
        case .blindDepth:
            text = depth
            original = if case .blind(let value)? = stored?.depth { value } else { nil }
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
        return try dimensionEdits.value(text, original: original, field: field, ofAngle: field == .entranceAngle, unit: unit)
    }

    mutating func dimensionWasTyped(_ field: ModelInputError.Field) { dimensionEdits.type(field) }

    mutating func exactDimensionText(_ value: Double, for field: ModelInputError.Field, unit: LengthUnit) -> String {
        dimensionEdits.setExact(value, for: field, ofAngle: field == .entranceAngle, unit: unit)
    }

    func parameters(unit: LengthUnit, pattern: CutPattern?) throws -> HoleParameters {
        let depth: HoleParameters.Depth = depthKind == .blind ? .blind(try dimensionValue(.blindDepth, unit: unit)) : .throughAll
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
        let center = Point2(try dimensionValue(.centerX, unit: unit), try dimensionValue(.centerY, unit: unit))
        return try HoleParameters(frame: frame, center: center, diameter: dimensionValue(.diameter, unit: unit),
                                  depth: depth, entrance: entrance, pattern: pattern)
            .preservingLegacyPlacement(from: preservesLegacyPlacement ? stored : nil)
    }
}

struct HolePlacementGuide: Equatable {
    let centers: [Point2]
    let radii: [Double]
    let frame: SketchFrame
    private let patternCenter: Point2?
    private let orbit: Curve?

    init(parameters: HoleParameters, frame: SketchFrame) {
        let entrance: Double? = switch parameters.entrance {
        case .standard: nil
        case .counterbore(let diameter, _), .countersink(let diameter, _): diameter
        }
        self.init(center: parameters.center, diameter: parameters.diameter, entranceDiameter: entrance,
                  pattern: parameters.pattern, frame: frame)
    }

    fileprivate init(center: Point2, diameter: Double, entranceDiameter: Double?, pattern: CutPattern?, frame: SketchFrame) {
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
            centers = [center]
        }
        radii = [diameter / 2] + (entranceDiameter.map { [$0 / 2] } ?? [])
        self.frame = frame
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
        for center in centers {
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
}
