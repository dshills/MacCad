import CryptoKit
import Foundation
import MacCadSketch

public struct PayloadRecord: Codable, Equatable, Sendable {
    public enum Purpose: String, Codable, Sendable { case importedBRep, derivedBRep }
    public let path: String
    public let lengthBytes: Int
    public let sha256: String
    public let purpose: Purpose
    public let cacheKey: String?

    public init(path: String, bytes: Data) {
        self.path = path; lengthBytes = bytes.count
        sha256 = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        purpose = .importedBRep; cacheKey = nil
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["path", "lengthBytes", "sha256", "purpose", "cacheKey"])
        path = try object.decode(String.self, forKey: "path")
        lengthBytes = try object.decode(Int.self, forKey: "lengthBytes")
        sha256 = try object.decode(String.self, forKey: "sha256")
        purpose = try object.decode(Purpose.self, forKey: "purpose")
        cacheKey = try object.decodeIfPresent(String.self, forKey: "cacheKey")
        guard isWellFormed else { throw SketchError.invalid("Invalid geometry payload record.") }
    }

    public var isWellFormed: Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2, components[1].hasSuffix(".brep"),
              components[0] == (purpose == .importedBRep ? "geometry" : "cache"),
              (cacheKey != nil) == (purpose == .derivedBRep),
              lengthBytes > 0, sha256.utf8.count == 64,
              sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
        let stem = String(components[1].dropLast(5))
        return UUID(uuidString: stem)?.uuidString.lowercased() == stem
    }
}

public struct ImportedGeometryBudget: Sendable {
    public static let maximumPayloadBytes = 256 * 1024 * 1024
    static let maximumRequiredBytes = 1024 * 1024 * 1024
    private static let maximumPayloadCount = 10_000

    private var remainingBytes = Self.maximumRequiredBytes
    private var remainingPayloads = Self.maximumPayloadCount

    public init() {}

    public init(payloads: [PayloadRecord]) throws {
        guard payloads.count <= remainingPayloads else { throw Self.payloadCountError }
        remainingPayloads -= payloads.count
        for payload in payloads where payload.purpose == .importedBRep { try reserveBytes(payload.lengthBytes) }
    }

    public mutating func include(bytes: Int) throws {
        guard remainingPayloads > 0 else { throw Self.payloadCountError }
        try reserveBytes(bytes)
        remainingPayloads -= 1
    }

    private mutating func reserveBytes(_ bytes: Int) throws {
        guard bytes > 0 else { throw SketchError.invalid("An imported geometry payload is empty.") }
        guard bytes <= Self.maximumPayloadBytes else { throw SketchError.invalid("A required payload exceeds 256 MiB.") }
        guard bytes <= remainingBytes else { throw SketchError.invalid("Required geometry exceeds 1 GiB.") }
        remainingBytes -= bytes
    }

    private static var payloadCountError: SketchError {
        .invalid("A package may declare at most 10,000 payloads.")
    }
}

public struct PartManifest: Codable, Equatable, Sendable {
    public private(set) var schemaVersion = 1
    public private(set) var documentId: CADID
    public var revision: UInt64
    public var displayLengthUnit: LengthUnit
    public var features: [Feature]
    public var bodies: [BodyRecord]
    public var sketchVisibility: [String: Bool]
    public var payloads: [PayloadRecord]
    public var writtenWithOCCT: String

    public init(occt: String, documentId: CADID = CADID()) {
        self.documentId = documentId; revision = 0; displayLengthUnit = .mm
        features = []; bodies = []; sketchVisibility = [:]; payloads = []; writtenWithOCCT = occt
    }

    public mutating func reidentify(_ id: CADID) { documentId = id }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["schemaVersion", "documentId", "revision", "displayLengthUnit", "features",
                                "bodies", "sketchVisibility", "payloads", "writtenWithOCCT"])
        guard try object.decode(Int.self, forKey: "schemaVersion") == 1 else {
            throw SketchError.invalid("This MacCad package version is unsupported.")
        }
        documentId = try object.decode(CADID.self, forKey: "documentId")
        revision = try object.decode(UInt64.self, forKey: "revision")
        displayLengthUnit = try object.decode(LengthUnit.self, forKey: "displayLengthUnit")
        features = try object.decode([Feature].self, forKey: "features")
        bodies = try object.decode([BodyRecord].self, forKey: "bodies")
        sketchVisibility = try object.decode([String: Bool].self, forKey: "sketchVisibility")
        payloads = try object.decode([PayloadRecord].self, forKey: "payloads")
        writtenWithOCCT = try object.decode(String.self, forKey: "writtenWithOCCT")
        try validate()
    }

    public func validate() throws {
        var identities: Set<CADID> = [documentId]
        func define(_ id: CADID) throws {
            guard identities.insert(id).inserted else { throw SketchError.invalid("Duplicate document identity.") }
        }
        var indexById: [CADID: Int] = [:]
        for (index, feature) in features.enumerated() {
            try define(feature.id)
            indexById[feature.id] = index
        }
        let sketches = Set(features.compactMap { feature -> String? in
            if case .sketch = feature.parameters { return feature.id.description }; return nil
        })
        _ = try ImportedGeometryBudget(payloads: payloads)
        guard Set(sketchVisibility.keys).isSubset(of: sketches),
              !writtenWithOCCT.isEmpty,
              Set(payloads.map(\.path)).count == payloads.count, payloads.allSatisfy(\.isWellFormed) else {
            throw SketchError.invalid("Invalid document metadata.")
        }
        let requiredPayloads = Set(payloads.filter { $0.purpose == .importedBRep }.map(\.path))
        var referencedPayloads: Set<String> = []
        var bodyIds: Set<CADID> = []
        for (index, feature) in features.enumerated() {
            guard (1...128).contains(feature.name.unicodeScalars.count),
                  feature.name == feature.name.trimmingCharacters(in: .whitespacesAndNewlines),
                  feature.inputs.allSatisfy({ $0.producer.flatMap { indexById[$0] }.map { $0 < index } ?? true }) else {
                throw SketchError.invalid("Invalid feature name or forward reference.")
            }
            switch feature.parameters {
            case .sketch(let sketch):
                guard feature.inputs.count == 1, feature.outputs.isEmpty else { throw invalidRoles() }
                switch feature.inputs[0] {
                case .datum:
                    guard sketch.entities.allSatisfy({ $0.curve.isValid(in: .datum) }) else {
                        throw SketchError.invalid("Invalid datum sketch entity dimensions.")
                    }
                case .face: break
                default: throw invalidRoles()
                }
                for entity in sketch.entities { try define(entity.id) }
                let localIds = Set(sketch.entities.map(\.id))
                for constraint in sketch.constraints {
                    try define(constraint.id)
                    guard constraint.refs.allSatisfy({ $0.entityId.map(localIds.contains) ?? true }) else {
                        throw SketchError.invalid("A constraint references an unknown sketch entity.")
                    }
                }
            case .extrude(let parameters):
                try parameters.validate()
                try validateProfile(feature, mode: parameters.mode)
                if case .circular(let pattern)? = parameters.pattern,
                   case .profile(let id)? = feature.inputs.first, let profile = indexById[id],
                   case .datum? = features[profile].inputs.first {
                    try pattern.validateCenter(in: .datum)
                }
            case .revolve(let parameters):
                guard (1e-6...2 * Double.pi).contains(abs(parameters.angle)) else { throw invalidRoles() }
                try validateProfile(feature, mode: parameters.mode)
            case .hole:
                guard feature.inputs.count == 2, case .target(let target) = feature.inputs[0],
                      case .face(let support, _) = feature.inputs[1], support == target,
                      validUpdate(feature.outputs, target) else { throw invalidRoles() }
            case .boolean:
                guard feature.inputs.count == 2, case .target(let target) = feature.inputs[0],
                      case .tool(let tool) = feature.inputs[1], tool.bodyId != target.bodyId,
                      validUpdate(feature.outputs, target) else { throw invalidRoles() }
            case .transform(let transform):
                let r = transform.rotation
                let t = transform.translation
                guard [r.x, r.y, r.z, t.x, t.y, t.z].allSatisfy(\.isFinite),
                      feature.inputs.count == 1, case .target(let target) = feature.inputs[0],
                      validUpdate(feature.outputs, target) else { throw invalidRoles() }
            case .fillet(let radius), .chamfer(let radius):
                guard (0.001...100_000).contains(radius), feature.inputs.count >= 2,
                      case .target(let target) = feature.inputs[0],
                      feature.inputs.dropFirst().allSatisfy({
                          if case .edge(let version, _) = $0 { return version == target }; return false
                      }), validUpdate(feature.outputs, target) else { throw invalidRoles() }
            case .importSTEP(_, let parts):
                guard feature.inputs.isEmpty, !parts.isEmpty,
                      parts.count == feature.outputs.count,
                      Set(parts.map(\.bodyId)) == Set(feature.outputs.map(\.bodyId)),
                      feature.outputs.allSatisfy({ $0.disposition == .create && $0.sweepCaps == nil }) else { throw invalidRoles() }
                for part in parts { referencedPayloads.insert(part.payloadPath) }
            }
            guard Set(feature.outputs.map(\.provenanceKey)).count == feature.outputs.count else { throw invalidRoles() }
            for output in feature.outputs where output.disposition == .create {
                try define(output.bodyId); bodyIds.insert(output.bodyId)
            }
        }
        guard bodies.count == bodyIds.count, Set(bodies.map(\.id)) == bodyIds,
              referencedPayloads == requiredPayloads else {
            throw SketchError.invalid("Body or payload records do not match their features.")
        }
    }

    private func validateProfile(_ feature: Feature, mode: ExtrudeParameters.Mode) throws {
        guard feature.inputs.count == (mode == .newBody ? 1 : 2),
              case .profile = feature.inputs[0] else { throw invalidRoles() }
        let updates = feature.outputs.filter { $0.disposition == .update }
        if mode == .newBody {
            guard updates.isEmpty else { throw invalidRoles() }
        } else {
            // Created outputs reserve their identities while the sweep updates a target.
            guard case .target(let target) = feature.inputs[1],
                  validUpdate(updates, target) else { throw invalidRoles() }
        }
    }

    private func invalidRoles() -> SketchError { .invalid("Feature inputs or outputs do not match its operation.") }
    private func validUpdate(_ outputs: [FeatureOutput], _ target: BodyVersion) -> Bool {
        outputs.isEmpty || outputs == [FeatureOutput(target.bodyId, .update, "target/\(target.bodyId)")]
    }
}

public struct PartPackage: Sendable {
    public var manifest: PartManifest
    public var geometry: [String: Data]
    public init(manifest: PartManifest, geometry: [String: Data] = [:]) {
        self.manifest = manifest; self.geometry = geometry
    }
}

public enum Provenance {
    public static func imported(partKey: String, instancePath: [String], slot: Int) -> String {
        func quote(_ text: String) -> String {
            var result = "\""
            for scalar in text.unicodeScalars {
                switch scalar.value {
                case 0...31: result += String(format: "\\u%04x", scalar.value)
                case 34: result += "\\\""
                case 92: result += "\\\\"
                default: result.unicodeScalars.append(scalar)
                }
            }
            return result + "\""
        }
        let tuple = "[\(quote(partKey)),[\(instancePath.map(quote).joined(separator: ","))],\(slot)]"
        let hash = SHA256.hash(data: Data(tuple.utf8)).map { String(format: "%02x", $0) }.joined()
        return "import/\(hash)"
    }
}
