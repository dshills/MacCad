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
              simd_reduce_max(simd_abs(origin)) <= 100_000 else {
            throw SketchError.invalid("Invalid sketch frame.")
        }
    }

    public static func planar(origin: SIMD3<Double>, normal: SIMD3<Double>,
                              preserving previous: SketchFrame?) throws -> SketchFrame {
        let length = simd_length(normal)
        guard length.isFinite, length > 0, [origin.x, origin.y, origin.z].allSatisfy(\.isFinite) else {
            throw GeometryFailure(.reference, "The support does not define a usable plane.")
        }
        let unit = normal / length
        let direction = previous.map { simd_dot($0.normal, unit) < 0 ? -unit : unit } ?? unit
        let oldOrigin = previous?.origin ?? .zero
        let projectedOrigin = oldOrigin - simd_dot(oldOrigin - origin, direction) * direction
        func project(_ vector: SIMD3<Double>) -> SIMD3<Double> { vector - simd_dot(vector, direction) * direction }
        var x = project(previous?.xDirection ?? SIMD3(1, 0, 0))
        if previous == nil && simd_length(x) < 1e-6 { x = project(SIMD3(0, 1, 0)) }
        guard simd_length(x) >= 1e-6 else { throw GeometryFailure(.reference, "The sketch frame no longer fits the support face.") }
        x = simd_normalize(x)
        return SketchFrame(origin: projectedOrigin, xDirection: x, yDirection: simd_cross(direction, x))
    }

    public func world(_ p: Point2) -> SIMD3<Double> { origin + p.x * xDirection + p.y * yDirection }
}

public struct BodyVersion: Hashable, Sendable {
    public let bodyId: CADID
    public let featureId: CADID
    public init(_ bodyId: CADID, _ featureId: CADID) { self.bodyId = bodyId; self.featureId = featureId }
}

public enum FeatureInput: Equatable, Codable, Sendable {
    case datum(DatumPlane), profile(CADID), target(BodyVersion), face(BodyVersion, String), edge(BodyVersion, String)

    public var producer: CADID? {
        switch self {
        case .datum: return nil
        case .profile(let id): return id
        case .target(let v), .face(let v, _), .edge(let v, _): return v.featureId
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
        case ("target", "body"):
            try object.requireKeys(base.union(["featureId", "bodyId"]))
            self = .target(BodyVersion(try object.decode(CADID.self, forKey: "bodyId"),
                                       try object.decode(CADID.self, forKey: "featureId")))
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
        case .target(let target):
            try object.encode("target", forKey: "role"); try object.encode("body", forKey: "kind")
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

public struct ExtrudeParameters: Codable, Equatable, Sendable {
    public enum Direction: String, CaseIterable, Codable, Sendable { case normal, reverse, symmetric }
    public enum Mode: String, Codable, Sendable { case newBody, cut }
    public var distance: Double
    public var direction: Direction
    public var mode: Mode
    public init(distance: Double, direction: Direction = .normal, mode: Mode = .newBody) {
        self.distance = distance; self.direction = direction; self.mode = mode
    }
    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["distance", "direction", "mode"])
        self.init(distance: try object.decode(Double.self, forKey: "distance"),
                  direction: try object.decode(Direction.self, forKey: "direction"),
                  mode: try object.decode(Mode.self, forKey: "mode"))
        guard (0.001...100_000).contains(distance) else { throw SketchError.invalid("Invalid extrusion distance.") }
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

    public init(bodyId: CADID, partKey: String, payload: CADID) {
        self.bodyId = bodyId; self.partKey = partKey; instancePath = []
        bodySlot = 0; sourceUnit = "mm"; millimetersPerSourceUnit = 1
        rgba = nil; payloadPath = "geometry/\(payload).brep"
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

public struct FeatureOutput: Codable, Equatable, Sendable {
    public enum Disposition: String, Codable, Sendable { case create, update }
    public let bodyId: CADID
    public let disposition: Disposition
    public let provenanceKey: String
    public init(_ id: CADID, _ disposition: Disposition, _ key: String) {
        bodyId = id; self.disposition = disposition; provenanceKey = key
    }
    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["bodyId", "disposition", "provenanceKey"])
        self.init(try object.decode(CADID.self, forKey: "bodyId"),
                  try object.decode(Disposition.self, forKey: "disposition"),
                  try object.decode(String.self, forKey: "provenanceKey"))
        guard provenanceKey.isProvenanceKey else { throw SketchError.invalid("Invalid body provenance key.") }
    }
}

public struct Feature: Identifiable, Codable, Equatable, Sendable {
    public enum Parameters: Equatable, Sendable {
        case sketch(SketchParameters), extrude(ExtrudeParameters), fillet(Double), importSTEP(String, [ImportedPart])
        public var title: String {
            switch self {
            case .sketch: return "Sketch"
            case .extrude(let p): return p.mode == .cut ? "Cut" : "Extrude"
            case .fillet: return "Fillet"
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
    public init(_ parameters: Parameters, inputs: [FeatureInput], name: String? = nil, id: CADID = CADID(),
                enabled: Bool = true, outputs: [FeatureOutput] = []) {
        self.id = id; self.name = name ?? parameters.title; self.enabled = enabled
        self.inputs = inputs; self.parameters = parameters; self.outputs = outputs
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
        switch try object.decode(String.self, forKey: "type") {
        case "sketch": parameters = .sketch(try object.decode(SketchParameters.self, forKey: "parameters"))
        case "extrude": parameters = .extrude(try object.decode(ExtrudeParameters.self, forKey: "parameters"))
        case "fillet":
            try body.requireKeys(["radius"])
            let radius = try body.decode(Double.self, forKey: "radius")
            guard (0.001...100_000).contains(radius) else { throw SketchError.invalid("Invalid fillet radius.") }
            parameters = .fillet(radius)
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
        case .fillet(let radius):
            try object.encode("fillet", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(radius, forKey: "radius")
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
