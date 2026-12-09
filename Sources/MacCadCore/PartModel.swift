import Foundation
import MacCadSketch
import simd

public enum DatumPlane: String, CaseIterable, Codable, Sendable { case xy = "XY", xz = "XZ", yz = "YZ" }

public struct SketchFrame: Codable, Equatable, Sendable {
    public let origin: SIMD3<Double>
    public let xDirection: SIMD3<Double>
    public let yDirection: SIMD3<Double>
    public var normal: SIMD3<Double> { simd_cross(xDirection, yDirection) }

    public init(origin: SIMD3<Double>, xDirection: SIMD3<Double>, yDirection: SIMD3<Double>) {
        self.origin = origin; self.xDirection = xDirection; self.yDirection = yDirection
    }

    public init(_ plane: DatumPlane) {
        self.init(origin: .zero, xDirection: plane == .yz ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0),
                  yDirection: plane == .xy ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1))
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["origin", "xDirection", "yDirection"])
        self.init(origin: try object.decode(SIMD3<Double>.self, forKey: "origin"),
                  xDirection: try object.decode(SIMD3<Double>.self, forKey: "xDirection"),
                  yDirection: try object.decode(SIMD3<Double>.self, forKey: "yDirection"))
        guard abs(simd_length(xDirection) - 1) < 1e-8, abs(simd_length(yDirection) - 1) < 1e-8,
              abs(simd_dot(xDirection, yDirection)) < 1e-8,
              Self.validOrigin(origin) else {
            throw SketchError.invalid("Invalid sketch frame.")
        }
    }

    public static func planar(origin: SIMD3<Double>, normal: SIMD3<Double>,
                              preserving previous: SketchFrame?, preserveNormal: Bool = true) throws -> SketchFrame {
        let length = simd_length(normal)
        guard length.isFinite, length > 0, [origin.x, origin.y, origin.z].allSatisfy(\.isFinite) else {
            throw GeometryFailure(.reference, "The support does not define a usable plane.")
        }
        let unit = normal / length
        let direction = preserveNormal && (previous.map { simd_dot($0.normal, unit) < 0 } ?? false) ? -unit : unit
        let oldOrigin = previous?.origin ?? .zero
        let projectedOrigin = oldOrigin - simd_dot(oldOrigin - origin, direction) * direction
        guard validOrigin(projectedOrigin) else {
            throw GeometryFailure(.reference, "The projected sketch frame is outside the supported coordinate range.")
        }
        func project(_ vector: SIMD3<Double>) -> SIMD3<Double> { vector - simd_dot(vector, direction) * direction }
        var x = project(previous?.xDirection ?? SIMD3(1, 0, 0))
        if previous == nil && simd_length(x) < 1e-6 { x = project(SIMD3(0, 1, 0)) }
        guard simd_length(x) >= 1e-6 else { throw GeometryFailure(.reference, "The sketch frame no longer fits the support face.") }
        x = simd_normalize(x)
        return SketchFrame(origin: projectedOrigin, xDirection: x, yDirection: simd_cross(direction, x))
    }

    public func world(_ p: Point2) -> SIMD3<Double> { origin + p.x * xDirection + p.y * yDirection }

    /// An explicitly chosen replacement may be perpendicular to the saved X axis.
    /// Keep its projected origin and use the new face's canonical axes in that case.
    public func reattached(to replacement: SketchFrame) throws -> SketchFrame {
        let normal = simd_dot(self.normal, replacement.normal) < 0 ? -replacement.normal : replacement.normal
        let projected = xDirection - simd_dot(xDirection, normal) * normal
        let x = simd_length(projected) >= 1e-6 ? simd_normalize(projected) : replacement.xDirection
        let origin = self.origin - simd_dot(self.origin - replacement.origin, normal) * normal
        guard Self.validOrigin(origin) else {
            throw GeometryFailure(.reference, "The projected sketch frame is outside the supported coordinate range.")
        }
        return SketchFrame(origin: origin, xDirection: x, yDirection: simd_cross(normal, x))
    }

    private static func validOrigin(_ value: SIMD3<Double>) -> Bool {
        [value.x, value.y, value.z].allSatisfy { abs($0) <= SketchCoordinateSpace.faceFrameOriginLimit }
    }
}

public struct BodyVersion: Hashable, Sendable {
    public let bodyId: CADID
    public let featureId: CADID
    public init(_ bodyId: CADID, _ featureId: CADID) { self.bodyId = bodyId; self.featureId = featureId }
}

public enum FeatureInput: Equatable, Codable, Sendable {
    case datum(DatumPlane), profile(CADID), target(BodyVersion), tool(BodyVersion), face(BodyVersion, String), edge(BodyVersion, String)

    public var producer: CADID? {
        switch self {
        case .datum: return nil
        case .profile(let id): return id
        case .target(let v), .tool(let v), .face(let v, _), .edge(let v, _): return v.featureId
        }
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        let role = try object.decode(String.self, forKey: "role"), kind = try object.decode(String.self, forKey: "kind")
        let base: Set<String> = ["role", "kind"]
        switch (role, kind) {
        case ("support", "datum"):
            try object.requireKeys(base.union(["plane"]))
            self = .datum(try object.decode(DatumPlane.self, forKey: "plane"))
        case ("profile", "feature"):
            try object.requireKeys(base.union(["featureId"]))
            self = .profile(try object.decode(CADID.self, forKey: "featureId"))
        case ("target", "body"), ("tool", "body"):
            try object.requireKeys(base.union(["featureId", "bodyId"]))
            let body = BodyVersion(try object.decode(CADID.self, forKey: "bodyId"),
                                   try object.decode(CADID.self, forKey: "featureId"))
            self = role == "target" ? .target(body) : .tool(body)
        case ("support", "subshape"), ("edge", "subshape"):
            try object.requireKeys(base.union(["featureId", "bodyId", "subshapeType", "provenanceKey"]))
            let type = try object.decode(String.self, forKey: "subshapeType")
            let key = try object.decode(String.self, forKey: "provenanceKey")
            guard type == (role == "support" ? "face" : "edge"), key.isProvenanceKey else {
                throw SketchError.invalid("Invalid subshape reference.")
            }
            let version = BodyVersion(try object.decode(CADID.self, forKey: "bodyId"),
                                      try object.decode(CADID.self, forKey: "featureId"))
            self = role == "support" ? .face(version, key) : .edge(version, key)
        default: throw SketchError.invalid("Unsupported feature input.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        func version(_ value: BodyVersion) throws {
            try object.encode(value.bodyId, forKey: "bodyId")
            try object.encode(value.featureId, forKey: "featureId")
        }
        switch self {
        case .datum(let plane):
            try object.encode("support", forKey: "role"); try object.encode("datum", forKey: "kind")
            try object.encode(plane, forKey: "plane")
        case .profile(let id):
            try object.encode("profile", forKey: "role"); try object.encode("feature", forKey: "kind")
            try object.encode(id, forKey: "featureId")
        case .target(let target), .tool(let target):
            let role = if case .tool = self { "tool" } else { "target" }
            try object.encode(role, forKey: "role"); try object.encode("body", forKey: "kind")
            try version(target)
        case .face(let target, let key), .edge(let target, let key):
            let isFace: Bool
            if case .face = self { isFace = true } else { isFace = false }
            try object.encode(isFace ? "support" : "edge", forKey: "role")
            try object.encode("subshape", forKey: "kind")
            try object.encode(isFace ? "face" : "edge", forKey: "subshapeType")
            try object.encode(key, forKey: "provenanceKey")
            try version(target)
        }
    }
}

public struct SketchParameters: Codable, Equatable, Sendable {
    public var frame: SketchFrame
    public var entities: [SketchEntity]
    public var constraints: [SketchConstraint]
    public var draft: SketchDraft { SketchDraft(entities: entities, constraints: constraints) }
    public init(frame: SketchFrame, draft: SketchDraft) {
        self.frame = frame; entities = draft.entities; constraints = draft.constraints
    }
    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["frame", "entities", "constraints"])
        self.init(frame: try object.decode(SketchFrame.self, forKey: "frame"),
                  draft: SketchDraft(entities: try object.decode([SketchEntity].self, forKey: "entities"),
                                     constraints: try object.decode([SketchConstraint].self, forKey: "constraints")))
    }
}

public struct RectangularCutPattern: Codable, Equatable, Sendable {
    public static let spacingMagnitude = 0.001...100_000.0
    public let columns: Int
    public let rows: Int
    public let columnSpacing: Double
    public let rowSpacing: Double

    public init(columns: Int, rows: Int, columnSpacing: Double, rowSpacing: Double) throws {
        let range = 1...CutPattern.maximumInstances
        guard range.contains(columns) else { throw ModelInputError("Enter a column count from 1 to \(range.upperBound).", fields: .columns) }
        guard range.contains(rows) else { throw ModelInputError("Enter a row count from 1 to \(range.upperBound).", fields: .rows) }
        guard (2...range.upperBound).contains(columns * rows) else {
            throw ModelInputError("Rows and columns must make 2 to \(range.upperBound) positions.", fields: .columns, .rows)
        }
        func validSpacing(_ spacing: Double, count: Int) -> Bool {
            count == 1 ? spacing == 0 : Self.spacingMagnitude.contains(abs(spacing))
        }
        guard validSpacing(columnSpacing, count: columns) else {
            throw ModelInputError("Use a column step with magnitude 0.001 to 100,000 mm on a repeated axis.", fields: .columnSpacing)
        }
        guard validSpacing(rowSpacing, count: rows) else {
            throw ModelInputError("Use a row step with magnitude 0.001 to 100,000 mm on a repeated axis.", fields: .rowSpacing)
        }
        self.columns = columns
        self.rows = rows
        self.columnSpacing = columnSpacing
        self.rowSpacing = rowSpacing
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["columns", "rows", "columnSpacing", "rowSpacing"])
        try self.init(columns: object.decode(Int.self, forKey: "columns"),
                      rows: object.decode(Int.self, forKey: "rows"),
                      columnSpacing: object.decode(Double.self, forKey: "columnSpacing"),
                      rowSpacing: object.decode(Double.self, forKey: "rowSpacing"))
    }
}

public struct CircularCutPattern: Equatable, Sendable {
    public let count: Int
    public let center: Point2
    public let sweep: Double

    public init(count: Int, center: Point2, sweep: Double) throws {
        guard (2...CutPattern.maximumInstances).contains(count) else {
            throw ModelInputError("A circular pattern needs 2 to \(CutPattern.maximumInstances) positions.", fields: .instances)
        }
        guard (1e-6...2 * Double.pi).contains(abs(sweep)) else {
            throw ModelInputError("Enter a nonzero sweep up to 360° in either direction.", fields: .sweep)
        }
        self.count = count
        self.center = center
        self.sweep = sweep
        try validateCenter(in: .planarFace)
    }

    public func validateCenter(in coordinates: SketchCoordinateSpace) throws {
        let limit = coordinates.coordinateLimit
        let label = Int(limit).formatted()
        guard abs(center.x) <= limit else {
            throw ModelInputError("Enter a pattern center X within ±\(label) mm.", fields: .patternCenterX)
        }
        guard abs(center.y) <= limit else {
            throw ModelInputError("Enter a pattern center Y within ±\(label) mm.", fields: .patternCenterY)
        }
    }

    private var isFullTurn: Bool { abs(sweep) == 2 * .pi }

    public var angularStep: Double {
        sweep / Double(isFullTurn ? count : count - 1)
    }

    public func angle(at position: Int) -> Double {
        if !isFullTurn && position == count - 1 { return sweep }
        return angularStep * Double(position)
    }
}

public enum CutPattern: Codable, Equatable, Sendable {
    public static let maximumInstances = 100
    case rectangular(RectangularCutPattern)
    case circular(CircularCutPattern)

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        if !object.contains("kind") {
            self = .rectangular(try RectangularCutPattern(from: decoder))
            return
        }
        guard try object.decode(String.self, forKey: "kind") == "circular" else {
            throw SketchError.invalid("Unsupported cut pattern type.")
        }
        try object.requireKeys(["kind", "count", "center", "sweep"])
        self = .circular(try CircularCutPattern(count: object.decode(Int.self, forKey: "count"),
                                                center: object.decode(Point2.self, forKey: "center"),
                                                sweep: object.decode(Double.self, forKey: "sweep")))
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .rectangular(let pattern):
            try pattern.encode(to: encoder)
        case .circular(let pattern):
            var object = encoder.container(keyedBy: WireKey.self)
            try object.encode("circular", forKey: "kind")
            try object.encode(pattern.count, forKey: "count")
            try object.encode(pattern.center, forKey: "center")
            try object.encode(pattern.sweep, forKey: "sweep")
        }
    }
}

public struct HoleParameters: Codable, Equatable, Sendable {
    private static let entranceDepthRange = 0.001...100_000.0

    public enum Depth: Equatable, Sendable {
        case blind(Double)
        case throughAll
    }

    public enum Entrance: Equatable, Sendable {
        case standard
        case counterbore(diameter: Double, depth: Double)
        case countersink(diameter: Double, angle: Double)

    }

    public let frame: SketchFrame
    public let center: Point2
    public let diameter: Double
    public let depth: Depth
    public let entrance: Entrance
    public let pattern: CutPattern?
    // Original Hole records used the support plane without its boundary.
    public private(set) var requiresCenterOnFace = true

    public init(frame: SketchFrame, center: Point2, diameter: Double, depth: Depth,
                entrance: Entrance = .standard, pattern: CutPattern? = nil) throws {
        let limit = SketchCoordinateSpace.planarFace.coordinateLimit
        guard abs(center.x) <= limit else {
            throw ModelInputError("Enter a hole center X within ±\(Int(limit).formatted()) mm.", fields: .centerX)
        }
        guard abs(center.y) <= limit else {
            throw ModelInputError("Enter a hole center Y within ±\(Int(limit).formatted()) mm.", fields: .centerY)
        }
        guard (0.002...100_000).contains(diameter) else {
            throw ModelInputError("Enter a shaft diameter from 0.002 to 100,000 mm.", fields: .diameter)
        }
        self.frame = frame
        self.center = center
        self.diameter = diameter
        self.depth = depth
        self.entrance = entrance
        self.pattern = pattern
        if case .countersink(_, let angle) = entrance, !(angle > 0 && angle < .pi) {
            throw ModelInputError("Enter a countersink included angle greater than 0° and less than 180°.", fields: .entranceAngle)
        }
        let seat = self.seat
        if let seat {
            guard Self.acceptsEntranceDiameter(seat.diameter, forShaft: diameter) else {
                throw ModelInputError("The entrance diameter must be at most 100,000 mm and exceed the shaft diameter by at least 0.002 mm.",
                                      fields: .entranceDiameter)
            }
            guard Self.entranceDepthRange.contains(seat.depth) else {
                if case .countersink = entrance {
                    throw ModelInputError("Adjust the included angle or entrance diameter so the countersink is 0.001 to 100,000 mm deep.",
                                          fields: .entranceAngle, .entranceDiameter)
                }
                throw ModelInputError("Enter a counterbore depth from 0.001 to 100,000 mm.", fields: .entranceDepth)
            }
        }
        if case .blind(let blindDepth) = depth {
            guard (0.001...100_000).contains(blindDepth) else {
                throw ModelInputError("Enter a blind depth from 0.001 to 100,000 mm.", fields: .blindDepth)
            }
            if let seat {
                let minimum = seat.depth + Self.entranceDepthRange.lowerBound
                guard blindDepth + seat.roundoff + minimum.ulp >= minimum else {
                    throw ModelInputError("The blind depth must extend at least 0.001 mm past the entrance.", fields: .blindDepth)
                }
            }
        }
    }

    public static func acceptsEntranceDiameter(_ entrance: Double, forShaft shaft: Double) -> Bool {
        guard entrance.isFinite, shaft.isFinite, entrance <= 100_000 else { return false }
        return (entrance - shaft) + (entrance.ulp + shaft.ulp) / 2 >= 0.002
    }

    var coincidentCircularPattern: CircularCutPattern? {
        guard case .circular(let circle)? = pattern, circle.center == center else { return nil }
        return circle
    }

    var seat: (diameter: Double, depth: Double, roundoff: Double)? {
        switch entrance {
        case .standard:
            return nil
        case .counterbore(let diameter, let depth):
            return (diameter, depth, 0)
        case .countersink(let outerDiameter, let angle):
            let divisor = 2 * tan(angle / 2)
            let depth = (outerDiameter - diameter) / divisor
            guard depth.isFinite, divisor > 0 else { return (outerDiameter, depth, 0) }
            // Subtracting two authored diameters magnifies their rounding in a shallow seat.
            let roundoff = (outerDiameter.ulp + diameter.ulp) / (2 * divisor) + 4 * depth.ulp
            let range = Self.entranceDepthRange
            let nearestLimit = min(max(depth, range.lowerBound), range.upperBound)
            let supportedDepth = abs(depth - nearestLimit) <= roundoff ? nearestLimit : depth
            return (outerDiameter, supportedDepth, roundoff)
        }
    }

    public func preservingLegacyPlacement(from previous: HoleParameters?) -> HoleParameters {
        guard let previous, !previous.requiresCenterOnFace,
              frame == previous.frame, center == previous.center else { return self }
        var result = self
        result.requiresCenterOnFace = false
        return result
    }

    private enum DepthKind: String, Codable { case blind, throughAll }
    private enum EntranceKind: String, Codable { case standard, counterbore, countersink }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        let depthKind = try object.decode(DepthKind.self, forKey: "depthKind")
        let entranceKind = try object.decode(EntranceKind.self, forKey: "entrance")
        var keys: Set<String> = ["frame", "center", "diameter", "depthKind", "entrance", "pattern", "centerOnFace"]
        let depth: Depth
        switch depthKind {
        case .blind:
            keys.insert("depth")
            depth = .blind(try object.decode(Double.self, forKey: "depth"))
        case .throughAll:
            depth = .throughAll
        }
        let entrance: Entrance
        switch entranceKind {
        case .standard:
            entrance = .standard
        case .counterbore:
            keys.formUnion(["entranceDiameter", "entranceDepth"])
            entrance = .counterbore(diameter: try object.decode(Double.self, forKey: "entranceDiameter"),
                                    depth: try object.decode(Double.self, forKey: "entranceDepth"))
        case .countersink:
            keys.formUnion(["entranceDiameter", "entranceAngle"])
            entrance = .countersink(diameter: try object.decode(Double.self, forKey: "entranceDiameter"),
                                    angle: try object.decode(Double.self, forKey: "entranceAngle"))
        }
        try object.requireKeys(keys)
        try self.init(frame: object.decode(SketchFrame.self, forKey: "frame"),
                      center: object.decode(Point2.self, forKey: "center"),
                      diameter: object.decode(Double.self, forKey: "diameter"), depth: depth, entrance: entrance,
                      pattern: object.decodeIfPresent(CutPattern.self, forKey: "pattern"))
        requiresCenterOnFace = try object.decodeIfPresent(Bool.self, forKey: "centerOnFace") ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(frame, forKey: "frame")
        try object.encode(center, forKey: "center")
        if requiresCenterOnFace { try object.encode(true, forKey: "centerOnFace") }
        try object.encode(diameter, forKey: "diameter")
        switch depth {
        case .blind(let value):
            try object.encode(DepthKind.blind, forKey: "depthKind")
            try object.encode(value, forKey: "depth")
        case .throughAll:
            try object.encode(DepthKind.throughAll, forKey: "depthKind")
        }
        switch entrance {
        case .standard:
            try object.encode(EntranceKind.standard, forKey: "entrance")
        case .counterbore(let diameter, let depth):
            try object.encode(EntranceKind.counterbore, forKey: "entrance")
            try object.encode(diameter, forKey: "entranceDiameter")
            try object.encode(depth, forKey: "entranceDepth")
        case .countersink(let diameter, let angle):
            try object.encode(EntranceKind.countersink, forKey: "entrance")
            try object.encode(diameter, forKey: "entranceDiameter")
            try object.encode(angle, forKey: "entranceAngle")
        }
        try object.encodeIfPresent(pattern, forKey: "pattern")
    }
}

public struct ExtrudeParameters: Codable, Equatable, Sendable {
    public enum Direction: String, CaseIterable, Codable, Sendable { case normal, reverse, symmetric }
    public enum Mode: String, CaseIterable, Codable, Sendable {
        case newBody, join, cut
        public var title: String { self == .newBody ? "New Body" : rawValue.capitalized }
    }
    public enum Extent: String, CaseIterable, Codable, Sendable {
        case distance, throughAll
        public var title: String { self == .throughAll ? "Through All" : "Fixed Depth" }
    }

    public var distance: Double
    public var direction: Direction
    public var mode: Mode
    public var extent: Extent
    public var pattern: CutPattern?

    public init(distance: Double, direction: Direction = .normal, mode: Mode = .newBody,
                extent: Extent = .distance, pattern: CutPattern? = nil) {
        self.distance = distance
        self.direction = direction
        self.mode = mode
        self.extent = extent
        self.pattern = pattern
    }

    func validate() throws {
        guard (0.001...100_000).contains(distance) else { throw SketchError.invalid("Invalid extrusion distance.") }
        guard mode == .cut || (extent == .distance && pattern == nil) else {
            throw SketchError.invalid("Through All and cut patterns require a cut.")
        }
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["distance", "direction", "mode", "extent", "pattern"])
        self.init(distance: try object.decode(Double.self, forKey: "distance"),
                  direction: try object.decode(Direction.self, forKey: "direction"),
                  mode: try object.decode(Mode.self, forKey: "mode"),
                  extent: try object.decodeIfPresent(Extent.self, forKey: "extent") ?? .distance,
                  pattern: try object.decodeIfPresent(CutPattern.self, forKey: "pattern"))
        try validate()
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(distance, forKey: "distance")
        try object.encode(direction, forKey: "direction")
        try object.encode(mode, forKey: "mode")
        if extent != .distance { try object.encode(extent, forKey: "extent") }
        try object.encodeIfPresent(pattern, forKey: "pattern")
    }

    func sweepRange(frame: SketchFrame, target: SolidProperties?) -> (start: Double, distance: Double) {
        guard extent == .throughAll, let target else {
            let start = direction == .symmetric ? -distance / 2 : 0
            return (start, direction == .reverse ? -distance : distance)
        }

        // Project the target's world bounds onto the sketch normal. Using bounds
        // can extend the temporary tool past the stock, but never short of it.
        let normal = frame.normal
        let center = (target.minimum + target.maximum) / 2
        let halfSize = (target.maximum - target.minimum) / 2
        let projectedCenter = simd_dot(center - frame.origin, normal)
        let projectedHalfSize = simd_dot(halfSize, simd_abs(normal))
        let clearance = 0.01
        let low = min(-clearance, projectedCenter - projectedHalfSize - clearance)
        let high = max(clearance, projectedCenter + projectedHalfSize + clearance)
        switch direction {
        case .normal: return (0, high)
        case .reverse: return (0, low)
        case .symmetric: return (low, high - low)
        }
    }
}

public struct RevolveParameters: Codable, Equatable, Sendable {
    public var angle: Double
    public var mode: ExtrudeParameters.Mode
    public var axisEntityId: CADID

    public init(angle: Double, mode: ExtrudeParameters.Mode = .newBody, axisEntityId: CADID) {
        self.angle = angle
        self.mode = mode
        self.axisEntityId = axisEntityId
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["angle", "mode", "axisEntityId"])
        self.init(angle: try object.decode(Double.self, forKey: "angle"),
                  mode: try object.decode(ExtrudeParameters.Mode.self, forKey: "mode"),
                  axisEntityId: try object.decode(CADID.self, forKey: "axisEntityId"))
        guard (1e-6...2 * Double.pi).contains(abs(angle)) else { throw SketchError.invalid("Invalid revolve angle.") }
    }
}

public enum BooleanOperation: String, CaseIterable, Codable, Sendable { case union, cut }

public struct RigidTransform: Codable, Equatable, Sendable {
    public var rotation: SIMD3<Double>
    public var translation: SIMD3<Double>

    public init(rotation: SIMD3<Double> = .zero, translation: SIMD3<Double> = .zero) {
        self.rotation = rotation
        self.translation = translation
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["rotation", "translation"])
        rotation = try object.decode(SIMD3<Double>.self, forKey: "rotation")
        translation = try object.decode(SIMD3<Double>.self, forKey: "translation")
    }
}

public struct ImportedPart: Codable, Equatable, Sendable {
    public let bodyId: CADID
    public let partKey: String
    public let instancePath: [String]
    public let bodySlot: Int
    public let sourceUnit: String
    public let millimetersPerSourceUnit: Double
    public let rgba: [Double]?
    public let payloadPath: String

    public init(bodyId: CADID, partKey: String, payload: CADID, instancePath: [String] = [],
                bodySlot: Int = 0, sourceUnit: String = "mm", millimetersPerSourceUnit: Double = 1, rgba: [Double]? = nil) {
        self.bodyId = bodyId
        self.partKey = partKey
        self.instancePath = instancePath
        self.bodySlot = bodySlot
        self.sourceUnit = sourceUnit
        self.millimetersPerSourceUnit = millimetersPerSourceUnit
        self.rgba = rgba
        payloadPath = "geometry/\(payload).brep"
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["bodyId", "partKey", "instancePath", "bodySlot", "sourceUnit",
                                "millimetersPerSourceUnit", "rgba", "payloadPath"])
        bodyId = try object.decode(CADID.self, forKey: "bodyId")
        partKey = try object.decode(String.self, forKey: "partKey")
        instancePath = try object.decode([String].self, forKey: "instancePath")
        bodySlot = try object.decode(Int.self, forKey: "bodySlot")
        sourceUnit = try object.decode(String.self, forKey: "sourceUnit")
        millimetersPerSourceUnit = try object.decode(Double.self, forKey: "millimetersPerSourceUnit")
        rgba = try object.decodeIfPresent([Double].self, forKey: "rgba")
        payloadPath = try object.decode(String.self, forKey: "payloadPath")
        guard bodySlot >= 0, millimetersPerSourceUnit.isFinite, millimetersPerSourceUnit > 0,
              rgba.map({ $0.count == 4 && $0.allSatisfy { (0...1).contains($0) } }) ?? true else {
            throw SketchError.invalid("Invalid STEP body metadata.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(bodyId, forKey: "bodyId")
        try object.encode(partKey, forKey: "partKey")
        try object.encode(instancePath, forKey: "instancePath")
        try object.encode(bodySlot, forKey: "bodySlot")
        try object.encode(sourceUnit, forKey: "sourceUnit")
        try object.encode(millimetersPerSourceUnit, forKey: "millimetersPerSourceUnit")
        try object.encode(rgba, forKey: "rgba")
        try object.encode(payloadPath, forKey: "payloadPath")
    }
}

struct SweepCapKeys: Codable, Equatable, Sendable {
    let start: String
    let end: String

    init(start: String, end: String) {
        self.start = start
        self.end = end
    }

    init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["start", "end"])
        self.init(start: try object.decode(String.self, forKey: "start"),
                  end: try object.decode(String.self, forKey: "end"))
        guard start != end, [start, end].allSatisfy({ key in
            key.hasPrefix("shape/") && key.utf8.count == 70
                && key.utf8.dropFirst(6).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }) else { throw SketchError.invalid("Invalid sweep cap provenance keys.") }
    }
}

public struct FeatureOutput: Codable, Equatable, Sendable {
    public enum Disposition: String, Codable, Sendable { case create, update }
    public let bodyId: CADID
    public let disposition: Disposition
    public let provenanceKey: String
    let sweepCaps: SweepCapKeys?
    public init(_ id: CADID, _ disposition: Disposition, _ key: String) {
        self.init(id, disposition, key, sweepCaps: nil)
    }
    init(_ id: CADID, _ disposition: Disposition, _ key: String, sweepCaps: SweepCapKeys?) {
        bodyId = id
        self.disposition = disposition
        provenanceKey = key
        self.sweepCaps = sweepCaps
    }
    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["bodyId", "disposition", "provenanceKey", "sweepCaps"])
        self.init(try object.decode(CADID.self, forKey: "bodyId"),
                  try object.decode(Disposition.self, forKey: "disposition"),
                  try object.decode(String.self, forKey: "provenanceKey"),
                  sweepCaps: try object.decodeIfPresent(SweepCapKeys.self, forKey: "sweepCaps"))
        guard provenanceKey.isProvenanceKey else { throw SketchError.invalid("Invalid body provenance key.") }
    }
}

public struct Feature: Identifiable, Codable, Equatable, Sendable {
    public enum Parameters: Equatable, Sendable {
        case sketch(SketchParameters), extrude(ExtrudeParameters), revolve(RevolveParameters), hole(HoleParameters)
        case boolean(BooleanOperation), fillet(Double), chamfer(Double), transform(RigidTransform)
        case importSTEP(String, [ImportedPart])
        public var title: String {
            switch self {
            case .sketch: return "Sketch"
            case .extrude(let p): return p.mode == .cut ? "Cut" : "Extrude"
            case .revolve: return "Revolve"
            case .hole: return "Hole"
            case .boolean(let operation): return operation == .union ? "Boolean Union" : "Boolean Cut"
            case .fillet: return "Fillet"
            case .chamfer: return "Chamfer"
            case .transform: return "Move / Rotate"
            case .importSTEP: return "Import STEP"
            }
        }
    }
    public let id: CADID
    public var name: String
    public var enabled: Bool
    public var inputs: [FeatureInput]
    public var parameters: Parameters
    public var outputs: [FeatureOutput]
    public private(set) var requiresExplicitTangentEdges = true
    public init(_ parameters: Parameters, inputs: [FeatureInput], name: String? = nil, id: CADID = CADID(),
                enabled: Bool = true, outputs: [FeatureOutput] = []) {
        self.id = id; self.name = name ?? parameters.title; self.enabled = enabled
        self.inputs = inputs; self.parameters = parameters; self.outputs = outputs
    }

    mutating func preserveLegacyTangentEdges(from previous: Feature?) {
        requiresExplicitTangentEdges = true
        guard let previous, !previous.requiresExplicitTangentEdges, inputs.first == previous.inputs.first else { return }
        switch (parameters, previous.parameters) {
        case (.fillet, .fillet), (.chamfer, .chamfer):
            requiresExplicitTangentEdges = edgeKeys != previous.edgeKeys
        default: break
        }
    }

    private var edgeKeys: Set<String> {
        Set(inputs.compactMap { if case .edge(_, let key) = $0 { key } else { nil } })
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["id", "type", "name", "enabled", "inputs", "parameters", "outputs"])
        id = try object.decode(CADID.self, forKey: "id")
        name = try object.decode(String.self, forKey: "name")
        enabled = try object.decode(Bool.self, forKey: "enabled")
        inputs = try object.decode([FeatureInput].self, forKey: "inputs")
        outputs = try object.decode([FeatureOutput].self, forKey: "outputs")
        let body = try object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
        let type = try object.decode(String.self, forKey: "type")
        switch type {
        case "sketch": parameters = .sketch(try object.decode(SketchParameters.self, forKey: "parameters"))
        case "extrude": parameters = .extrude(try object.decode(ExtrudeParameters.self, forKey: "parameters"))
        case "revolve": parameters = .revolve(try object.decode(RevolveParameters.self, forKey: "parameters"))
        case "hole": parameters = .hole(try object.decode(HoleParameters.self, forKey: "parameters"))
        case "transform": parameters = .transform(try object.decode(RigidTransform.self, forKey: "parameters"))
        case "boolean":
            try body.requireKeys(["operation"])
            parameters = .boolean(try body.decode(BooleanOperation.self, forKey: "operation"))
        case "chamfer", "fillet":
            let amountKey: WireKey = type == "fillet" ? "radius" : "distance"
            try body.requireKeys([amountKey.stringValue, "explicitTangentEdges"])
            let amount = try body.decode(Double.self, forKey: amountKey)
            guard (0.001...100_000).contains(amount) else {
                throw SketchError.invalid("Invalid \(type) \(amountKey.stringValue).")
            }
            parameters = type == "fillet" ? .fillet(amount) : .chamfer(amount)
            requiresExplicitTangentEdges = body.contains("explicitTangentEdges")
            if requiresExplicitTangentEdges, try !body.decode(Bool.self, forKey: "explicitTangentEdges") {
                throw SketchError.invalid("The explicit tangent edge marker must be true.")
            }
        case "importSTEP":
            try body.requireKeys(["sourceName", "solids"])
            parameters = .importSTEP(try body.decode(String.self, forKey: "sourceName"),
                                     try body.decode([ImportedPart].self, forKey: "solids"))
        default: throw SketchError.invalid("Unsupported feature type in version 1 package.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(id, forKey: "id"); try object.encode(name, forKey: "name")
        try object.encode(enabled, forKey: "enabled"); try object.encode(inputs, forKey: "inputs")
        try object.encode(outputs, forKey: "outputs")
        switch parameters {
        case .sketch(let p):
            try object.encode("sketch", forKey: "type"); try object.encode(p, forKey: "parameters")
        case .extrude(let p):
            try object.encode("extrude", forKey: "type"); try object.encode(p, forKey: "parameters")
        case .revolve(let p):
            try object.encode("revolve", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .hole(let p):
            try object.encode("hole", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .transform(let p):
            try object.encode("transform", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .boolean(let operation):
            try object.encode("boolean", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(operation, forKey: "operation")
        case .chamfer(let distance):
            try object.encode("chamfer", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(distance, forKey: "distance")
            if requiresExplicitTangentEdges { try body.encode(true, forKey: "explicitTangentEdges") }
        case .fillet(let radius):
            try object.encode("fillet", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(radius, forKey: "radius")
            if requiresExplicitTangentEdges { try body.encode(true, forKey: "explicitTangentEdges") }
        case .importSTEP(let name, let parts):
            try object.encode("importSTEP", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(name, forKey: "sourceName"); try body.encode(parts, forKey: "solids")
        }
    }
}

public struct BodyRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: CADID
    public var name: String
    public var visible: Bool
    public init(id: CADID, name: String, visible: Bool = true) { self.id = id; self.name = name; self.visible = visible }
    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["id", "name", "visible"])
        self.init(id: try object.decode(CADID.self, forKey: "id"), name: try object.decode(String.self, forKey: "name"),
                  visible: try object.decode(Bool.self, forKey: "visible"))
    }
}

public enum LengthUnit: String, CaseIterable, Codable, Sendable {
    case mm, cm, m, inch = "in"
    public var multiplier: Double {
        switch self {
        case .mm: return 1
        case .cm: return 10
        case .m: return 1000
        case .inch: return 25.4
        }
    }
}

public extension String {
    var isProvenanceKey: Bool { !isEmpty && utf8.count <= 256 && utf8.allSatisfy { (0x21...0x7E).contains($0) } }
}
