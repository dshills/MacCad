import Foundation
import MacCadSketch
import simd

/// A reference in the source assembly's saved coordinate system. Body IDs survive
/// feature replacement and renaming. Never use transient mesh or face indices.
public struct AssemblyDimension: Codable, Equatable, Sendable {
    public enum Axis: String, Codable, Sendable, CaseIterable {
        case x, y, z
        var index: Int { switch self { case .x: 0; case .y: 1; case .z: 2 } }
    }
    public enum Measure: String, Codable, Sendable, CaseIterable {
        case size, minimum, center, maximum, diameter, span, gap, pitch, offset, radialPitch
        public var needsPair: Bool {
            switch self {
            case .size, .minimum, .center, .maximum, .diameter: false
            case .span, .gap, .pitch, .offset, .radialPitch: true
            }
        }
    }
    public let body: CADID
    public let other: CADID?
    public let measure: Measure
    public let axis: Axis
    public let edge: String?

    public init(body: CADID, other: CADID? = nil, measure: Measure, axis: Axis, edge: String? = nil) throws {
        guard edge == nil || (edge?.isProvenanceKey == true && (measure == .center || measure == .diameter)) else {
            throw SketchError.invalid("Use a circular edge only for a center coordinate or diameter.")
        }
        self.edge = edge
        guard measure.needsPair == (other != nil), other != body else {
            throw SketchError.invalid(measure.needsPair ? "Choose two different source bodies." : "Choose just one source body.")
        }
        self.body = body; self.other = other; self.measure = measure; self.axis = axis
    }

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: ["body", "other", "measure", "axis", "edge"])
        try self.init(body: o.get("body"), other: o.getPresent("other"), measure: o.get("measure"), axis: o.get("axis"), edge: o.getPresent("edge"))
    }

    var name: String { "assembly_\(measure.rawValue)_\(axis.rawValue)" }

    public struct Rim: Sendable {
        public let edge: String
        public let center: SIMD3<Double>
        public let diameter: Double
    }

    /// Exact analytic centers and radii from the assembled occurrence. Only closed
    /// paths are eligible. A circular arc must never turn into an entire bore.
    public static func rims(on body: EvaluatedBody, normal: Axis? = nil) -> [Rim] {
        let mesh = body.scene.mesh
        guard !mesh.circularEdges.isEmpty else { return [] }
        let closed = Set(mesh.edges.compactMap { path -> UInt32? in
            guard path.isCircular, let start = mesh.edgePoints[path.points].first, let end = mesh.edgePoints[path.points].last,
                  simd_distance(start, end) < 1e-6 else { return nil }
            return path.key
        })
        return mesh.circularEdges.compactMap { rim in
            guard closed.contains(rim.key), let key = mesh.edgeReferences[rim.key], key.isProvenanceKey else { return nil }
            if let normal, abs(rim.normal[normal.index]) < 1 - 1e-10 { return nil }
            return Rim(edge: key, center: mesh.worldPoint(rim.center), diameter: 2 * rim.radius)
        }
    }

    public func value(in source: PartEvaluation) throws -> Double {
        func assembled(_ id: CADID) throws -> EvaluatedBody {
            guard let version = source.active[id], let body = source.assembledBody(version) else {
                throw SketchError.invalid("A referenced body is missing. Restore it or choose a replacement explicitly.")
            }
            return body
        }
        let primary = try assembled(body), a = primary.scene.properties, i = axis.index
        if let edge {
            let key = primary.scene.mesh.preferredEdgeReference(edge)
            let rims = Self.rims(on: primary, normal: measure == .diameter ? axis : nil).filter { $0.edge == key }
            guard rims.count == 1, let rim = rims.first else {
                throw SketchError.invalid("A circular edge is missing or misaligned. Choose a complete rim on the current body.")
            }
            return measure == .diameter ? rim.diameter : rim.center[i]
        }
        let lo = a.minimum[i], hi = a.maximum[i]
        guard let other else {
            switch measure {
            case .minimum: return lo
            case .maximum: return hi
            case .center: return (lo + hi) / 2
            case .diameter:
                let size = a.maximum - a.minimum, center = (a.maximum + a.minimum) / 2
                let u = (i + 1) % 3, v = (i + 2) % 3
                guard let rim = Self.rims(on: primary, normal: axis).first(where: {
                    abs($0.diameter - size[u]) <= 1e-5 && abs($0.diameter - size[v]) <= 1e-5 &&
                    abs($0.center[u] - center[u]) <= 1e-5 && abs($0.center[v] - center[v]) <= 1e-5
                }) else {
                    throw SketchError.invalid("Choose a shaft perpendicular to the plane, select a complete rim or use a rectangle.")
                }
                return rim.diameter
            default: return hi - lo
            }
        }
        let b = try assembled(other).scene.properties
        let delta = ((b.minimum + b.maximum) - (a.minimum + a.maximum)) / 2
        switch measure {
        case .span: return max(hi, b.maximum[i]) - min(lo, b.minimum[i])
        case .gap: return max(b.minimum[i] - hi, lo - b.maximum[i])
        case .offset: return delta[i]
        case .radialPitch: return hypot(delta[(i + 1) % 3], delta[(i + 2) % 3])
        default: return abs(delta[i])
        }
    }
}

/// A referenced dimension keeps its accepted value in the destination. Reopening
/// never requires file access or a particular order of opening the source parts.
public struct DimensionLink: Codable, Equatable, Sendable {
    public let targetID: CADID
    public let sourceDocumentID: CADID
    public let sourceParameterID: CADID?
    public let geometry: AssemblyDimension?
    public let sourceName: String
    public let sourceRevision: UInt64
    public let kind: ParameterKind
    /// Millimeters, degrees, or unitless numbers in the public interface.
    public let sourceValue, factor, offset: Double
    public let upstream: [CADID]
    public var value: Double { sourceValue * factor + offset }

    public static func display(_ value: ParameterValue) -> Double {
        value.kind == .angle ? value.value * 180 / .pi : value.value
    }

    private static func literal(_ value: Double, kind: ParameterKind) throws -> ParameterFormula {
        guard value.isFinite else { throw SketchError.invalid("Use a finite value for the linked dimension.") }
        let suffix = kind == .length ? " mm" : kind == .angle ? " deg" : ""
        return try ParameterFormula(ParameterFormula.decimalLiteral(value) + suffix, unit: .mm, locale: ParameterFormula.wireLocale)
    }

    func formula() throws -> ParameterFormula { try Self.literal(value, kind: kind) }

    public init(target: CADID, source: PartManifest, parameter: CADID, factor: Double = 1, offset: Double = 0) throws {
        guard let name = source.parameterName(for: parameter), let v = try source.parameterValues()[name] else {
            throw SketchError.invalid("The source dimension was deleted. Choose its replacement explicitly.")
        }
        targetID = target; sourceDocumentID = source.documentId; sourceParameterID = parameter; geometry = nil
        sourceName = name; sourceRevision = source.revision; kind = v.kind
        sourceValue = Self.display(v); self.factor = factor; self.offset = offset; upstream = source.upstreamDocuments
    }

    public init(target: CADID, source: PartEvaluation, geometry: AssemblyDimension, factor: Double = 1, offset: Double = 0) throws {
        let manifest = source.package.manifest
        guard source.rebuildIssues.isEmpty else { throw SketchError.invalid("Rebuild the source design before measuring it.") }
        targetID = target; sourceDocumentID = manifest.documentId; sourceParameterID = nil; self.geometry = geometry
        sourceName = geometry.name; sourceRevision = manifest.revision; kind = .length
        sourceValue = try geometry.value(in: source); self.factor = factor; self.offset = offset
        upstream = manifest.upstreamDocuments
    }

    public func refreshed(from source: PartEvaluation) throws -> Self {
        let manifest = source.package.manifest
        guard manifest.documentId == sourceDocumentID else { throw SketchError.invalid("Refresh requires the original source design.") }
        if let geometry {
            return try Self(target: targetID, source: source, geometry: geometry, factor: factor, offset: offset)
        }
        guard let sourceParameterID else { throw SketchError.invalid("The link has no source dimension.") }
        return try Self(target: targetID, source: manifest, parameter: sourceParameterID, factor: factor, offset: offset)
    }

    private static let allowedKeys: Set<String> = [
        "targetID", "sourceDocumentID", "sourceParameterID", "geometry", "sourceName",
        "sourceRevision", "kind", "sourceValue", "factor", "offset", "upstream"
    ]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        targetID = try o.get("targetID"); sourceDocumentID = try o.get("sourceDocumentID")
        sourceParameterID = try o.getPresent("sourceParameterID"); sourceName = try o.get("sourceName")
        geometry = try o.getPresent("geometry")
        sourceRevision = try o.get("sourceRevision"); kind = try o.get("kind")
        sourceValue = try o.get("sourceValue"); factor = try o.get("factor")
        offset = try o.get("offset"); upstream = try o.get("upstream")
        guard (sourceParameterID != nil) != (geometry != nil),
              geometry == nil || (kind == .length && geometry?.name == sourceName) else {
            throw SketchError.invalid("A dimension needs one parameter or body measurement as its source.")
        }
    }
}

extension PartManifest {
    public var dimensionLinks: [DimensionLink] { savedDimensionLinks ?? [] }

    public func dimensionLink(for id: CADID) -> DimensionLink? {
        savedDimensionLinks?.first { $0.targetID == id }
    }

    func validateDimensionLinks() throws {
        guard let links = savedDimensionLinks else { return }
        guard (1...64).contains(links.count), Set(links.map(\.targetID)).count == links.count else {
            throw SketchError.invalid("Link up to 64 distinct dimensions.")
        }
        for link in links {
            try DocumentParameter.validateName(link.sourceName)
            guard link.sourceDocumentID != documentId, !link.upstream.contains(documentId),
                  !link.upstream.contains(link.sourceDocumentID), link.upstream.count <= 64,
                  link.upstream == Set(link.upstream).sorted() else {
                throw SketchError.invalid("This would create a circular document link or exceed 64 upstream documents.")
            }
            guard let name = parameterName(for: link.targetID), let target = parameters?.first(where: { $0.name == name }),
                  link.kind == target.kind, link.factor.isFinite, link.factor != 0, link.offset.isFinite,
                  target.formula.withoutParameterBindings == (try link.formula()) else {
                throw SketchError.invalid("A linked dimension changed independently. Refresh or detach its link first.")
            }
        }
    }

    /// Stage the entire group together so interacting formulas never see a partial refresh.
    public mutating func updateDimensionLinks(_ updates: [DimensionLink], detaching: Set<CADID> = []) throws {
        let changed = Set(updates.map(\.targetID))
        guard changed.count == updates.count, changed.isDisjoint(with: detaching),
              detaching.isSubset(of: Set(dimensionLinks.map(\.targetID))) else {
            throw SketchError.invalid("Choose distinct linked dimensions to update or detach.")
        }
        var staged = self
        var definitions = parameters ?? []
        for link in updates {
            guard let name = parameterName(for: link.targetID),
                  let index = definitions.firstIndex(where: { $0.name == name }),
                  definitions[index].kind == link.kind else {
                throw SketchError.invalid("Link two existing dimensions of the same kind.")
            }
            if dimensionLink(for: link.targetID) == nil {
                guard !isParameterLocked(name), try definitions[index].formula.references().isEmpty else {
                    throw SketchError.invalid("Choose an unlocked, independent parameter for “\(name)”.")
                }
                guard !configurations.contains(where: { $0.overrides.contains { $0.parameterID == link.targetID } }) else {
                    throw SketchError.invalid("“\(name)” is driven by saved sizes. Choose a dimension outside those overrides.")
                }
            }
            definitions[index] = DocumentParameter(name: name, kind: link.kind, formula: try link.formula())
        }
        let merged = dimensionLinks.filter { !detaching.contains($0.targetID) && !changed.contains($0.targetID) } + updates
        staged.savedDimensionLinks = merged.isEmpty ? nil : merged.sorted { $0.targetID < $1.targetID }
        staged.setParameters(definitions)
        try staged.bindParameterReferences()
        try staged.validateDimensionLinks()
        try staged.validateConfigurationRules()
        self = staged
    }
}

/// A planar construction from a source body's assembled bounds. Emit regular sketch
/// expressions so downstream features and the editable clearance use normal replay.
public struct AssemblyProjection: Sendable {
    public enum Profile: String, Codable, Sendable, CaseIterable { case rectangle, circle }
    public let profile: Profile
    public let plane: DatumPlane
    public let center, size: Point2
    private let drivers: [(name: String, reference: AssemblyDimension)]
    private let clearance, offset: Double
    private let prefix: String
    private let source: PartEvaluation

    public init(source: PartEvaluation, body: CADID, profile: Profile, plane: DatumPlane,
                prefix: String, clearance: Double = 0, offset: Double = 0, edge: String? = nil) throws {
        guard edge == nil || profile == .circle else { throw SketchError.invalid("Choose a circular profile to project a rim.") }
        try DocumentParameter.validateName(prefix)
        try DocumentParameter.validateName(prefix + "_clearance")
        guard clearance.isFinite, SketchParameters.planeOffsetRange.contains(offset) else {
            throw SketchError.invalid("Enter a finite clearance and a valid plane offset.")
        }
        self.profile = profile; self.plane = plane; self.prefix = prefix
        self.clearance = clearance; self.offset = offset; self.source = source
        // Match the positive directions of both axes in SketchFrame(plane).
        let u: AssemblyDimension.Axis = plane == .yz ? .y : .x
        let v: AssemblyDimension.Axis = plane == .xy ? .y : .z
        let normal: AssemblyDimension.Axis = plane == .xy ? .z : plane == .xz ? .y : .x
        var dimensions = [(String, AssemblyDimension)]()
        func measure(_ suffix: String, _ kind: AssemblyDimension.Measure, _ axis: AssemblyDimension.Axis) throws -> Double {
            let name = prefix + "_" + suffix
            try DocumentParameter.validateName(name)
            let ref = try AssemblyDimension(body: body, measure: kind, axis: axis, edge: edge)
            dimensions.append((name, ref))
            return try ref.value(in: source)
        }
        center = try Point2(measure("u", .center, u), measure("v", .center, v))
        switch profile {
        case .rectangle:
            size = try Point2(measure("width", .size, u), measure("height", .size, v)) + 2 * clearance
        case .circle:
            size = try Point2(repeating: measure("diameter", .diameter, normal) + 2 * clearance)
        }
        guard SketchConstraint.linearDimensionRange.contains(size.x), SketchConstraint.linearDimensionRange.contains(size.y) else {
            throw SketchError.invalid("Adjust clearance to keep both profile spans between 0.001 and 200,000 mm.")
        }
        drivers = dimensions
    }

    public func inserting(in manifest: PartManifest) throws -> (PartManifest, Feature, [DimensionLink]) {
        var proposed = manifest
        let gap = prefix + "_clearance"
        func formula(_ text: String) throws -> ParameterFormula {
            try ParameterFormula(text, unit: .mm, locale: ParameterFormula.wireLocale)
        }
        var parameters = proposed.parameters ?? []
        for name in drivers.map(\.name) + [gap] {
            try DocumentParameter.validateName(name)
            guard proposed.parameterIdentity(named: name) == nil else {
                throw SketchError.invalid("“\(name)” already exists. Choose a different projection prefix.")
            }
            let value = name == gap ? ParameterFormula.decimalLiteral(clearance) : "0"
            parameters.append(DocumentParameter(name: name, kind: .length, formula: try formula(value + " mm")))
        }
        proposed.setParameters(parameters)
        let links = try drivers.map { name, ref -> DimensionLink in
            guard let id = proposed.parameterIdentity(named: name) else { throw SketchError.invalid("Missing projection parameter.") }
            return try DimensionLink(target: id, source: source, geometry: ref)
        }

        var draft = SketchDraft(), expressions = [FeatureExpression]()
        func bind(_ field: SketchDimensionField, _ expression: String) throws {
            expressions.append(FeatureExpression(field: .sketchDimension(field), formula: try formula(expression)))
        }
        let anchor: CADID
        switch profile {
        case .rectangle:
            let dims = try draft.positionedRectangle(anchor: center, placement: .center, width: size.x, height: size.y)
            anchor = dims.anchor
            try bind(.scalar(dims.width), "\(prefix)_width + 2 * \(gap)")
            try bind(.scalar(dims.height), "\(prefix)_height + 2 * \(gap)")
        case .circle:
            try draft.positionedCircle(center: center, radius: size.x / 2)
            guard let position = draft.constraints.first(where: { $0.kind == .fixPoint }),
                  let radius = draft.constraints.first(where: { $0.kind == .radius }) else {
                throw SketchError.invalid("The projected circle is missing its center or radius.")
            }
            anchor = position.id
            try bind(.scalar(radius.id), "\(prefix)_diameter / 2 + \(gap)")
        }
        try bind(.coordinate(anchor, 0), prefix + "_u")
        try bind(.coordinate(anchor, 1), prefix + "_v")
        let sketch = Feature(.sketch(.init(frame: SketchFrame(plane), draft: draft, planeOffset: offset)),
                             inputs: [.datum(plane)], name: "\(prefix) projection", expressions: expressions)
        proposed.features.append(sketch)
        try proposed.updateDimensionLinks(links)
        return (proposed, sketch, links)
    }
}
