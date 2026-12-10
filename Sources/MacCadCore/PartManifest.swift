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

public struct FeatureMoveBounds: Equatable, Sendable {
    public let currentIndex: Int
    /// Final zero-based indices after removing the feature from its current position.
    public let allowed: ClosedRange<Int>
    public let lastProducer: CADID?
    public let firstDependent: CADID?
}

public struct PartManifest: Codable, Equatable, Sendable {
    public private(set) var schemaVersion = 1
    public private(set) var documentId: CADID
    public var revision: UInt64
    public var displayLengthUnit: LengthUnit
    public var features: [Feature]
    public private(set) var parameters: [DocumentParameter]?
    public var bodies: [BodyRecord]
    public var sketchVisibility: [String: Bool]
    public var payloads: [PayloadRecord]
    public var writtenWithOCCT: String

    public init(occt: String, documentId: CADID = CADID()) {
        self.documentId = documentId; revision = 0; displayLengthUnit = .mm
        features = []; parameters = nil; bodies = []; sketchVisibility = [:]; payloads = []; writtenWithOCCT = occt
    }

    public mutating func reidentify(_ id: CADID) { documentId = id }

    public func featureMoveBounds(for featureID: CADID) -> FeatureMoveBounds? {
        guard let current = features.firstIndex(where: { $0.id == featureID }) else { return nil }
        let referenced = Set(features[current].inputs.compactMap(\.producer))
        // Deleted producers have no position in this history. Keep their references in place.
        let producer = features.lastIndex(where: { referenced.contains($0.id) })
        let dependent = features.firstIndex { feature in
            feature.inputs.contains { $0.producer == featureID }
        }
        let earliest = (producer ?? -1) + 1
        let latest = (dependent ?? features.endIndex) - 1
        guard earliest <= current, current <= latest else { return nil }
        return FeatureMoveBounds(currentIndex: current, allowed: earliest...latest,
                                 lastProducer: producer.map { features[$0].id },
                                 firstDependent: dependent.map { features[$0].id })
    }

    public mutating func moveFeature(_ featureID: CADID, to index: Int) throws {
        guard let bounds = featureMoveBounds(for: featureID) else {
            throw SketchError.invalid("Choose a feature with a valid position in the history.")
        }
        guard features.indices.contains(index) else {
            throw SketchError.invalid("Choose a position within the feature history.")
        }
        let name = features[bounds.currentIndex].name
        if index < bounds.allowed.lowerBound {
            let producer = features[bounds.allowed.lowerBound - 1].name
            throw SketchError.invalid("\(name) uses \(producer) and must stay after it.")
        }
        if index > bounds.allowed.upperBound {
            let dependent = features[bounds.allowed.upperBound + 1].name
            throw SketchError.invalid("\(dependent) uses \(name) and must stay after it.")
        }
        guard index != bounds.currentIndex else { return }
        let feature = features.remove(at: bounds.currentIndex)
        features.insert(feature, at: index)
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["schemaVersion", "documentId", "revision", "displayLengthUnit", "features",
                                "bodies", "sketchVisibility", "payloads", "writtenWithOCCT", "parameters"])
        guard try object.decode(Int.self, forKey: "schemaVersion") == 1 else {
            throw SketchError.invalid("This MacCad package version is unsupported.")
        }
        documentId = try object.decode(CADID.self, forKey: "documentId")
        revision = try object.decode(UInt64.self, forKey: "revision")
        displayLengthUnit = try object.decode(LengthUnit.self, forKey: "displayLengthUnit")
        features = try object.decode([Feature].self, forKey: "features")
        parameters = try object.decodeIfPresent([DocumentParameter].self, forKey: "parameters")
        bodies = try object.decode([BodyRecord].self, forKey: "bodies")
        sketchVisibility = try object.decode([String: Bool].self, forKey: "sketchVisibility")
        payloads = try object.decode([PayloadRecord].self, forKey: "payloads")
        writtenWithOCCT = try object.decode(String.self, forKey: "writtenWithOCCT")
        try validate()
    }

    public func validate() throws {
        var resolved = self
        try resolved.resolveParameters()
        try resolved.validateResolved()
    }

    public mutating func setParameters(_ values: [DocumentParameter]) {
        parameters = values.isEmpty ? nil : values
    }

    public func parameterValues() throws -> [String: ParameterValue] {
        try DocumentParameter.values(of: parameters ?? [])
    }

    mutating func resolveParameters() throws {
        let values = try parameterValues()
        for index in features.indices where !features[index].expressions.isEmpty {
            let feature = features[index]
            do {
                features[index].parameters = try feature.parameters.resolving(feature.expressions, parameters: values)
            } catch {
                throw SketchError.invalid("\(feature.name): \(error.localizedDescription)")
            }
        }
    }

    func validateResolved() throws {
        var identities: Set<CADID> = [documentId]
        func define(_ id: CADID) throws {
            guard identities.insert(id).inserted else { throw SketchError.invalid("Duplicate document identity.") }
        }
        var indexById: [CADID: Int] = [:]
        for (index, feature) in features.enumerated() {
            try define(feature.id)
            indexById[feature.id] = index
        }
        func validatePatternCenter(_ pattern: CutPattern?, for feature: Feature) throws {
            if case .circular(let circle)? = pattern,
               case .profile(let id)? = feature.inputs.first, let profile = indexById[id],
               case .datum? = features[profile].inputs.first {
                try circle.validateCenter(in: .datum)
            }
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
                let supports = feature.sketchPlaneInputs
                let projections = feature.projectedEdgeInputs
                guard feature.outputs.isEmpty,
                      supports.count + projections.count == feature.inputs.count,
                      supports.count == 1 || feature.isMidplaneSketch || feature.isAngledSketch || feature.isThreeVertexSketch,
                      (sketch.planeAngle != nil) == feature.isAngledSketch else { throw invalidRoles() }
                try SketchParameters.validatePlaneOffset(sketch.planeOffset)
                if let angle = sketch.planeAngle { try SketchParameters.validatePlaneAngle(angle) }
                if case .pathNormal(_, _, .customAngle) = supports[0] {
                    guard let angle = sketch.pathAngle else { throw invalidRoles() }
                    try SketchParameters.validatePathAngle(angle)
                } else if sketch.pathAngle != nil {
                    throw invalidRoles()
                }
                if case .pathNormal(_, _, let position) = supports[0], position.usesPathDistance {
                    guard let distance = sketch.pathDistance else { throw invalidRoles() }
                    try SketchParameters.validatePathDistance(distance)
                } else if sketch.pathDistance != nil {
                    throw invalidRoles()
                }
                switch supports[0] {
                case .datum:
                    guard sketch.entities.allSatisfy({ $0.curve.isValid(in: .datum) }) else {
                        throw SketchError.invalid("Invalid datum sketch entity dimensions.")
                    }
                case .face(_, let key):
                    if feature.isMidplaneSketch, !supports.allSatisfy(Self.validModelPlane) {
                        throw invalidRoles()
                    }
                    if feature.isAngledSketch {
                        guard key.isProvenanceKey, case .edge(_, let hinge) = supports[1], hinge.isProvenanceKey else {
                            throw invalidRoles()
                        }
                    }
                case .vertex:
                    guard feature.isThreeVertexSketch else { throw invalidRoles() }
                    var keys: [BodyVersion: Set<String>] = [:]
                    for support in supports {
                        guard case .vertex(let version, let key) = support, key.isProvenanceKey,
                              keys[version, default: []].insert(key).inserted else { throw invalidRoles() }
                    }
                case .pathNormal(let id, _, _):
                    // Missing sketch and entity IDs are preserved for reference repair.
                    if let producer = indexById[id] {
                        guard case .sketch = features[producer].parameters else {
                            throw GeometryFailure(.invalidInput, "A path-normal plane requires an upstream sketch.", fields: .support)
                        }
                    }
                default: throw invalidRoles()
                }
                for entity in sketch.entities { try define(entity.id) }
                for offset in sketch.outlineOffsets { try define(offset.id) }
                if !sketch.outlineOffsets.isEmpty { try sketch.draft.validateOutlineOffsets() }
                if sketch.hasLinkedCopies {
                    var draft = sketch.draft
                    draft.coordinateSpace = if case .datum = supports[0] { .datum } else { .planarFace }
                    try draft.validateLinkedSketchCopies()
                    let links = sketch.rectangularPatterns.map(\.id) + sketch.circularPatterns.map(\.id) + sketch.mirrorLinks.map(\.id)
                    for id in links { try define(id) }
                    for output in draft.linkedCopyEntities { try define(output) }
                }
                let localIds = Set(sketch.entities.map(\.id))
                for constraint in sketch.constraints {
                    try define(constraint.id)
                    guard constraint.refs.allSatisfy({ $0.entityId.map(localIds.contains) ?? true }) else {
                        throw SketchError.invalid("A constraint references an unknown sketch entity.")
                    }
                }
                try validateSketchProjections(projections, sketch: sketch, expressions: feature.expressions)
            case .extrude(let parameters):
                try parameters.validate()
                try validateProfile(feature, mode: parameters.mode, support: parameters.extent == .toFace ? .endFace : nil)
                try validatePatternCenter(parameters.pattern, for: feature)
            case .revolve(let parameters):
                try parameters.validate()
                try validateProfile(feature, mode: parameters.mode, support: parameters.axis == .referenceEdge ? .axisEdge : nil)
                try validatePatternCenter(parameters.pattern, for: feature)
            case .loft, .hollowLoft:
                if let thickness = feature.parameters.loftWallThickness { try Feature.validateLoftWallThickness(thickness) }
                let profiles = try feature.validatedLoftProfiles()
                // A removed sketch remains a repairable reference in the history.
                for id in profiles {
                    guard let producer = indexById[id] else { continue }
                    guard case .sketch = features[producer].parameters else {
                        throw GeometryFailure(.invalidInput, "A loft section must reference a sketch.", fields: .profile)
                    }
                }
                if let output = feature.outputs.first {
                    guard feature.outputs == [FeatureOutput(output.bodyId, .create, feature.loftOutputKey)] else {
                        throw invalidRoles()
                    }
                }
            case .sweep(let parameters):
                let inputs = try feature.validatedSweepInputs(for: parameters.mode)
                for (id, field) in [(inputs.section, ModelInputError.Field.profile), (inputs.path, .path)] {
                    guard let producer = indexById[id] else { continue }
                    guard case .sketch = features[producer].parameters else {
                        throw GeometryFailure(.invalidInput, "Sweep requires two sketch inputs.", fields: field)
                    }
                }
                let created = feature.outputs.filter { $0.disposition == .create }
                if let output = created.first, created != [FeatureOutput(output.bodyId, .create, feature.sweepOutputKey)] {
                    throw invalidRoles()
                }
                let updated = feature.outputs.filter { $0.disposition == .update }
                guard inputs.target.map({ validUpdate(updated, $0) }) ?? updated.isEmpty else { throw invalidRoles() }
            case .hole(let parameters):
                let inputs = try feature.validatedHoleInputs(parameters)
                guard validUpdate(feature.outputs, inputs.target) else { throw invalidRoles() }
                // A removed layout sketch remains a repairable reference.
                if let id = inputs.sketch, let producer = indexById[id] {
                    guard case .sketch = features[producer].parameters else {
                        throw GeometryFailure(.invalidInput, "Hole centers require an upstream sketch.", fields: .profile)
                    }
                }
            case .shell:
                guard feature.inputs.count == 2, case .target(let target) = feature.inputs[0],
                      case .face(let support, let key) = feature.inputs[1], support == target, key.isProvenanceKey,
                      validUpdate(feature.outputs, target) else { throw invalidRoles() }
            case .draft:
                let draft = try feature.validatedDraftInputs()
                guard validUpdate(feature.outputs, draft.target) else { throw invalidRoles() }
            case .boolean:
                let boolean = try feature.validatedBooleanInputs()
                guard validUpdate(feature.outputs, boolean.target) else { throw invalidRoles() }
            case .transform(let transform):
                if let alignment = transform.faceAlignment {
                    let references = try feature.validatedAlignmentInputs(for: alignment.referenceKind)
                    guard transform.rotation == .zero, transform.translation == .zero,
                          validUpdate(feature.outputs, references.moving) else { throw invalidRoles() }
                } else {
                    let r = transform.rotation
                    let t = transform.translation
                    guard [r.x, r.y, r.z, t.x, t.y, t.z].allSatisfy(\.isFinite),
                          feature.inputs.count == 1, case .target(let target) = feature.inputs[0],
                          validUpdate(feature.outputs, target) else { throw invalidRoles() }
                }
            case .bodyPattern(let parameters):
                guard case .target(let target)? = feature.inputs.first,
                      feature.outputs.filter({ $0.disposition == .create }).allSatisfy({ $0.sweepCaps == nil }) else {
                    throw invalidRoles()
                }
                let updates = feature.outputs.filter { $0.disposition == .update }
                guard parameters.result == .newBody ? updates.isEmpty : validUpdate(updates, target) else {
                    throw invalidRoles()
                }
                if parameters.plane != nil {
                    guard feature.inputs.count == 1 else { throw invalidRoles() }
                } else {
                    guard feature.inputs.count == 2, case .face(_, let key) = feature.inputs[1],
                          key.isProvenanceKey else { throw invalidRoles() }
                }
            case .bodyMirror(let parameters):
                guard feature.inputs.count == 2, case .target(let target) = feature.inputs[0],
                      Self.validModelPlane(feature.inputs[1]),
                      feature.outputs.filter({ $0.disposition == .create }).allSatisfy(Self.validMirrorOutput) else {
                    throw invalidRoles()
                }
                let updates = feature.outputs.filter { $0.disposition == .update }
                guard parameters.result == .newBody ? updates.isEmpty : validUpdate(updates, target) else {
                    throw invalidRoles()
                }
            case .bodySplit:
                guard feature.inputs.count == 2, case .target(let target) = feature.inputs[0],
                      Self.validModelPlane(feature.inputs[1]),
                      validUpdate(feature.outputs.filter { $0.disposition == .update }, target),
                      feature.outputs.filter({ $0.disposition == .create }).allSatisfy(Self.validSplitOutput) else {
                    throw invalidRoles()
                }
            case .fillet(let radius), .chamfer(let radius):
                guard (0.001...100_000).contains(radius), feature.inputs.count >= 2,
                      case .target(let target) = feature.inputs[0],
                      feature.inputs.dropFirst().allSatisfy({
                          if case .edge(let version, _) = $0 { return version == target }; return false
                      }), validUpdate(feature.outputs, target) else { throw invalidRoles() }
            case .variableFillet:
                let inputs = try feature.validatedVariableFilletInputs()
                guard validUpdate(feature.outputs, inputs.target) else { throw invalidRoles() }
            case .twoDistanceChamfer, .distanceAngleChamfer:
                let inputs = try feature.validatedFaceChamferInputs()
                guard validUpdate(feature.outputs, inputs.target) else { throw invalidRoles() }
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

    private static func validMirrorOutput(_ output: FeatureOutput) -> Bool {
        let prefix = "mirror/"
        guard output.disposition == .create, output.sweepCaps == nil, output.provenanceKey.hasPrefix(prefix) else { return false }
        let source = String(output.provenanceKey.dropFirst(prefix.count))
        return UUID(uuidString: source)?.uuidString.lowercased() == source
    }

    private static func validSplitOutput(_ output: FeatureOutput) -> Bool {
        let prefix = "split/", suffix = "/positive"
        let key = output.provenanceKey
        guard output.sweepCaps == nil, key.count > prefix.count + suffix.count,
              key.hasPrefix(prefix), key.hasSuffix(suffix) else { return false }
        let source = String(key.dropFirst(prefix.count).dropLast(suffix.count))
        return UUID(uuidString: source)?.uuidString.lowercased() == source
    }

    private static func validModelPlane(_ input: FeatureInput) -> Bool {
        switch input {
        case .datum: return true
        case .face(_, let key): return key.isProvenanceKey
        default: return false
        }
    }

    private func validateSketchProjections(_ inputs: [FeatureInput], sketch: SketchParameters,
                                           expressions: [FeatureExpression]) throws {
        var unownedLocks = Set(sketch.constraints.lazy.filter { $0.kind == .lockCurve }.map(\.id))
        guard !inputs.isEmpty || !unownedLocks.isEmpty else { return }
        let entities = Dictionary(uniqueKeysWithValues: sketch.entities.map { ($0.id, $0) })
        let fixed = Dictionary(grouping: sketch.constraints.filter { $0.kind == .fixPoint || $0.kind == .lockCurve }) {
            $0.refs.first?.entityId
        }
        let driven = Set(expressions.compactMap { expression in
            if case .sketchDimension(let dimension) = expression.field { return dimension.constraint }
            return nil
        })
        var projectedEntities: Set<CADID> = []
        var projectedKeys: [BodyVersion: Set<String>] = [:]
        for input in inputs {
            guard case .projectedEdge(let source, let key, let id) = input, key.isProvenanceKey,
                  projectedEntities.insert(id).inserted, projectedKeys[source, default: []].insert(key).inserted,
                  let entity = entities[id] else {
                throw SketchError.invalid("Each projected edge must have a distinct source and destination curve.")
            }
            let anchors = fixed[id] ?? []
            switch entity.curve.kind {
            case .line:
                guard anchors.count == 2,
                      Set(anchors.map(\.refs)) == Set([[SketchRef(id, .start)], [SketchRef(id, .end)]]),
                      anchors.allSatisfy({ anchor in
                          guard anchor.kind == .fixPoint, case .point(let point)? = anchor.value,
                                let role = anchor.refs.first?.role, let end = entity.curve.point(role),
                                !driven.contains(anchor.id) else { return false }
                          return max(abs(end.x - point.x), abs(end.y - point.y)) <= SketchSolver.linearTolerance
                      }) else {
                    throw SketchError.invalid("A projected line requires two source-controlled endpoint constraints.")
                }
            case .circle, .arc, .spline:
                guard anchors.count == 1, let anchor = anchors.first, anchor.kind == .lockCurve,
                      anchor.refs == [SketchRef(id, .entity)], anchor.value == nil, !driven.contains(anchor.id) else {
                    throw SketchError.invalid("A projected circle, arc, or spline requires one source-controlled curve lock.")
                }
                unownedLocks.remove(anchor.id)
            }
        }
        guard unownedLocks.isEmpty else {
            throw SketchError.invalid("A curve lock must belong to a projected circle, arc, or spline.")
        }
    }

    private enum ProfileSupport { case endFace, axisEdge }

    private func validateProfile(_ feature: Feature, mode: ExtrudeParameters.Mode, support: ProfileSupport?) throws {
        let sweepInputCount = mode == .newBody ? 1 : 2
        guard feature.inputs.count == sweepInputCount + (support == nil ? 0 : 1),
              case .profile = feature.inputs[0] else { throw invalidRoles() }
        switch support {
        case .endFace:
            guard case .face(_, let key) = feature.inputs[sweepInputCount], key.isProvenanceKey else { throw invalidRoles() }
        case .axisEdge:
            guard case .edge(_, let key) = feature.inputs[sweepInputCount], key.isProvenanceKey else { throw invalidRoles() }
        case nil: break
        }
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
