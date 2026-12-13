import Foundation
import MacCadSketch

/// Inventory of the physical bodies in one committed native evaluation.
public struct PartsList: Equatable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        /// The precise design version shared by the member occurrences.
        public let design: BodyVersion
        public var id: BodyVersion { design }
        public let name: String
        public let hiddenQuantity: Int
        /// Native volume of one member in cubic millimeters.
        public let unitVolumeMM3: Double
        public let solidCount: Int
        public let memberIDs: [CADID]
        /// Shared values require the same saved density on every occurrence.
        public let densityKgM3: Double?
        public let unitMassKg: Double?
        /// Includes hidden occurrences, even when their densities differ.
        public let totalMassKg: Double?
        public let missingDensityCount: Int
        public let hasMixedDensities: Bool

        public var quantity: Int { memberIDs.count }
    }

    public static let maximumOccurrences = 4_096
    private static let maximumLineageSteps = 100_000

    public let documentID: CADID
    public let revision: UInt64
    public let evaluationID: UUID
    public let rows: [Row]
    public let totalQuantity: Int
    public let hiddenQuantity: Int
    public let totalVolumeMM3: Double
    public let totalMassKg: Double?
    public let hasDensities: Bool
    public let missingDensityCount: Int
    public let incompleteReasons: [String]
    public var isComplete: Bool { incompleteReasons.isEmpty }

    public static func build(from part: PartEvaluation) -> PartsList {
        let manifest = part.package.manifest
        var incomplete: [String] = []
        if manifest.features.contains(where: { $0.enabled && part.states[$0.id] != .valid }) {
            incomplete.append("One or more enabled features could not be rebuilt.")
        }
        let assembly = part.assembly
        if !assembly.diagnostics.isEmpty || !assembly.fittedDiagnostics.isEmpty || !assembly.screwDriveDiagnostics.isEmpty {
            incomplete.append("One or more assembly relationships could not be resolved.")
        }

        let records = Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0) })
        let ordered = manifest.bodies.lazy.filter { part.active[$0.id] != nil }
        var designs = DesignLookup(part)
        var rowIndices: [BodyVersion: Int] = [:], groups: [Group] = []
        var visited = 0, unavailable = 0, unverified = 0
        for record in ordered.prefix(maximumOccurrences) {
            visited += 1
            guard let version = part.active[record.id], let occurrence = part.assembledBody(version),
                  usable(occurrence.scene.properties) else {
                unavailable += 1
                continue
            }
            let actual = occurrence.scene.properties
            let found = designs.design(for: version)
            let root: BodyVersion
            let properties: SolidProperties
            if let found, let exact = part.versions[found]?.scene.properties,
               usable(exact), agrees(actual, with: exact), records[found.bodyId] != nil {
                root = found
                properties = exact
            } else {
                // Keep the physical occurrence visible when its grouping cannot be established.
                unverified += 1
                root = version
                properties = actual
            }
            let index: Int
            if let previous = rowIndices[root] { index = previous }
            else {
                index = groups.count
                rowIndices[root] = index
                groups.append(Group(design: root, name: records[root.bodyId]?.name ?? record.name, properties: properties))
            }
            groups[index].append(record)
        }

        if part.active.count > maximumOccurrences {
            incomplete.append("Parts List reached the \(maximumOccurrences.formatted()) body limit.")
        }
        if unavailable > 0 || (visited < part.active.count && visited < maximumOccurrences) {
            incomplete.append("One or more active bodies lack valid native geometry at the current pose.")
        }
        if designs.reachedLimit {
            incomplete.append("Parts List reached the \(maximumLineageSteps.formatted()) feature step limit.")
        } else if unverified > 0 {
            incomplete.append("One or more linked part designs could not be verified.")
        }
        let assigned = ordered.reduce(0) { $0 + (density(of: $1) == nil ? 0 : 1) }
        let missing = part.active.count - assigned
        var rows = [Row]()
        var totalVolume = 0.0
        var totalMass = MassSum()
        for group in groups {
            let row = group.row
            let next = totalVolume + row.unitVolumeMM3 * Double(row.quantity)
            guard next.isFinite else {
                incomplete.append("The combined volume is outside the supported range.")
                break
            }
            rows.append(row)
            totalVolume = next
            totalMass.add(row.totalMassKg)
        }
        return PartsList(documentID: manifest.documentId, revision: manifest.revision, evaluationID: part.evaluationID,
                         rows: rows, totalQuantity: rows.reduce(0) { $0 + $1.quantity },
                         hiddenQuantity: rows.reduce(0) { $0 + $1.hiddenQuantity },
                         totalVolumeMM3: totalVolume,
                         totalMassKg: incomplete.isEmpty && missing == 0 ? totalMass.value : nil,
                         hasDensities: assigned > 0, missingDensityCount: missing, incompleteReasons: incomplete)
    }

    /// Accumulate positive contributions without treating an absent or
    /// unrepresentable mass as a zero-weight component.
    private struct MassSum {
        private var sum = 0.0
        private var correction = 0.0
        private var valid = true
        var value: Double? { valid && sum > 0 ? sum : nil }

        mutating func add(_ mass: Double?) {
            guard valid, let mass, mass.isFinite, mass > 0 else { valid = false; return }
            let adjusted = mass - correction
            let next = sum + adjusted
            guard next.isFinite else { valid = false; return }
            correction = (next - sum) - adjusted
            sum = next
        }
    }

    private struct Group {
        let design: BodyVersion
        let name: String
        let properties: SolidProperties
        var members: [CADID] = []
        var hidden = 0
        var density: Double?
        var mixed = false
        var missing = 0
        var mass = MassSum()

        private func unitMass(_ density: Double) -> Double? {
            let amount = (properties.volume / 1e9) * density
            return amount.isFinite && amount > 0 ? amount : nil
        }

        mutating func append(_ record: BodyRecord) {
            members.append(record.id)
            if !record.visible { hidden += 1 }
            guard let saved = PartsList.density(of: record) else { missing += 1; return }
            if let density { mixed = mixed || density != saved }
            else { density = saved }
            mass.add(unitMass(saved))
        }

        var row: Row {
            let shared = !mixed && missing == 0 ? density : nil
            return Row(design: design, name: name, hiddenQuantity: hidden, unitVolumeMM3: properties.volume,
                       solidCount: properties.solidCount, memberIDs: members,
                       densityKgM3: shared, unitMassKg: shared.flatMap(unitMass), totalMassKg: missing == 0 ? mass.value : nil,
                       missingDensityCount: missing, hasMixedDensities: mixed)
        }
    }

    private static func density(of record: BodyRecord) -> Double? {
        guard let density = record.densityKgM3, density.isFinite, density > 0 else { return nil }
        return density
    }

    private static func usable(_ properties: SolidProperties) -> Bool {
        properties.solidCount > 0 && properties.volume.isFinite && properties.volume > 0
    }

    private static func agrees(_ actual: SolidProperties, with source: SolidProperties) -> Bool {
        actual.solidCount == source.solidCount &&
            abs(actual.volume - source.volume) <= max(1e-7, source.volume * 1e-9)
    }

    private struct DesignLookup {
        enum Resolution { case resolved(BodyVersion), unverified }
        private let part: PartEvaluation
        private let features: [CADID: Feature]
        private var cached: [BodyVersion: Resolution] = [:]
        private var steps = 0
        private(set) var reachedLimit = false

        init(_ part: PartEvaluation) {
            self.part = part
            features = Dictionary(uniqueKeysWithValues: part.package.manifest.features.map { ($0.id, $0) })
        }

        mutating func design(for version: BodyVersion) -> BodyVersion? {
            var current = version
            var path: [BodyVersion] = []
            var resolution = Resolution.unverified
            while true {
                if let known = cached[current] { resolution = known; break }
                guard steps < maximumLineageSteps else { reachedLimit = true; break }
                guard let feature = features[current.featureId],
                      part.states[feature.id] == .valid, part.versions[current] != nil else { break }
                steps += 1
                path.append(current)
                switch feature.parameters {
                case .transform:
                    guard part.resolvedAxisMoves[feature.id] != nil || part.resolvedFaceMoves[feature.id] != nil,
                          case .target(let prior)? = feature.inputs.first, prior.bodyId == current.bodyId else { break }
                    current = prior
                    continue
                case .pointPattern(let pattern) where pattern.result == .joinSource:
                    resolution = .resolved(current)
                case .bodyInstance, .pointPattern:
                    guard let copy = part.independentBodyCopy(current, producedBy: feature),
                          case .move = copy.placement else { break }
                    current = copy.source
                    continue
                default:
                    // A new design starts at material edits, scaling, reflection,
                    // body patterns, and any other operation beyond rigid copies.
                    resolution = .resolved(current)
                }
                break
            }
            for member in path { cached[member] = resolution }
            if case .resolved(let design) = resolution { return design }
            return nil
        }
    }
}
