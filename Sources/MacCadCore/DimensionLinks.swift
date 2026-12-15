import Foundation
import MacCadSketch

/// A referenced dimension keeps its accepted value in the destination. Reopening
/// never requires file access or a particular order of opening the source parts.
public struct DimensionLink: Codable, Equatable, Sendable {
    public let targetID: CADID
    public let sourceDocumentID: CADID
    public let sourceParameterID: CADID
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
        targetID = target
        sourceDocumentID = source.documentId
        sourceParameterID = parameter
        sourceName = name
        sourceRevision = source.revision
        kind = v.kind
        sourceValue = Self.display(v)
        self.factor = factor
        self.offset = offset
        upstream = Set(source.dimensionLinks.flatMap { [$0.sourceDocumentID] + $0.upstream }).sorted()
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["targetID", "sourceDocumentID", "sourceParameterID", "sourceName",
                                                           "sourceRevision", "kind", "sourceValue", "factor", "offset", "upstream"])
        targetID = try object.get("targetID")
        sourceDocumentID = try object.get("sourceDocumentID")
        sourceParameterID = try object.get("sourceParameterID")
        sourceName = try object.get("sourceName")
        sourceRevision = try object.get("sourceRevision")
        kind = try object.get("kind")
        sourceValue = try object.get("sourceValue")
        factor = try object.get("factor")
        offset = try object.get("offset")
        upstream = try object.get("upstream")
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
