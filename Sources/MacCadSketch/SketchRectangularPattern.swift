import CryptoKit
import Foundation

/// Repeats the selected curves over a signed grid. The origin cell is the source.
public struct SketchRectangularPattern: Codable, Equatable, Identifiable, Sendable {
    public static let positionRange = 2...100
    public static let maximumCurveCount = 2_048

    struct Copy: Equatable, Sendable {
        let id: CADID
        let sourceID: CADID
        let row: Int
        let column: Int
    }

    public let id: CADID
    public let sourceIDs: [CADID]
    public let columns: Int
    public let rows: Int
    public let columnSpacing: Double
    public let rowSpacing: Double
    let copies: [Copy]
    public let outputIDs: Set<CADID>
    public var activeOutputIDs: [CADID] { copies.map(\.id) }

    public init(id: CADID = CADID(), sourceIDs: [CADID], columns: Int, rows: Int,
                columnSpacing: Double, rowSpacing: Double) throws {
        let limit = Self.positionRange.upperBound
        guard (1...limit).contains(columns), (1...limit).contains(rows), Self.positionRange.contains(columns * rows) else {
            throw SketchError.invalid("Use 2 to \(limit) total sketch pattern positions, including the source.")
        }
        let copyCount = columns * rows - 1
        guard !sourceIDs.isEmpty, sourceIDs.count <= Self.maximumCurveCount / copyCount,
              Set(sourceIDs).count == sourceIDs.count else {
            throw SketchError.invalid("Select distinct source curves within the sketch pattern's curve limit.")
        }
        for (count, spacing) in [(columns, columnSpacing), (rows, rowSpacing)] {
            let magnitude = abs(spacing)
            guard magnitude <= SketchConstraint.linearDimensionRange.upperBound,
                  count == 1 || magnitude >= SketchConstraint.linearDimensionRange.lowerBound else {
                throw SketchError.invalid("Enter a signed spacing of 0.001 to 200,000 mm for each repeated direction.")
            }
        }
        self.id = id
        self.sourceIDs = sourceIDs
        self.columns = columns
        self.rows = rows
        self.columnSpacing = columnSpacing
        self.rowSpacing = rowSpacing
        var copies: [Copy] = []
        copies.reserveCapacity(copyCount * sourceIDs.count)
        for row in 0..<rows {
            for column in 0..<columns where row != 0 || column != 0 {
                for sourceID in sourceIDs {
                    let key = "org.maccad.sketch-rectangular-pattern/\(id)/\(row)/\(column)/\(sourceID)"
                    copies.append(Copy(id: .derived(from: key), sourceID: sourceID, row: row, column: column))
                }
            }
        }
        self.copies = copies
        outputIDs = Set(copies.map(\.id))
    }

    public func outputID(sourceID: CADID, row: Int, column: Int) -> CADID? {
        copies.first { $0.sourceID == sourceID && $0.row == row && $0.column == column }?.id
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, sourceIDs, columns, rows, columnSpacing, rowSpacing
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(Set(CodingKeys.allCases.map(\.rawValue)))
        try self.init(id: object.decode(CADID.self, forKey: "id"), sourceIDs: object.decode([CADID].self, forKey: "sourceIDs"),
                      columns: object.decode(Int.self, forKey: "columns"), rows: object.decode(Int.self, forKey: "rows"),
                      columnSpacing: object.decode(Double.self, forKey: "columnSpacing"),
                      rowSpacing: object.decode(Double.self, forKey: "rowSpacing"))
    }
}

public extension SketchDraft {
    var linkedPatternEntities: Set<CADID> { Set(rectangularPatterns.flatMap(\.outputIDs)) }
    var linkedGeneratedEntities: Set<CADID> { linkedOutlineEntities.union(linkedPatternEntities) }

    func settingRectangularPattern(_ pattern: SketchRectangularPattern) throws -> SketchDraft {
        var patterns = rectangularPatterns
        if let index = patterns.firstIndex(where: { $0.id == pattern.id }) { patterns[index] = pattern }
        else { patterns.append(pattern) }
        return try settingRectangularPatterns(patterns)
    }

    /// Updates the layout as one transaction. Expression replay can defer geometry to the solver.
    func settingRectangularPatterns(_ patterns: [SketchRectangularPattern], validatingPlacement: Bool = true) throws -> SketchDraft {
        var result = rectangularPatternSourceDraft
        result.rectangularPatterns = patterns
        guard result.linkedPatternEntities.isDisjoint(with: result.entities.lazy.map(\.id)) else {
            throw SketchError.invalid("A pattern copy identity conflicts with an existing sketch curve.")
        }
        try result.validateRectangularPatterns()
        guard validatingPlacement, !patterns.isEmpty else { return result }
        try result.materializeRectangularPatterns()
        result.preserveRectangularPatternOrder(from: self)
        return result
    }

    mutating func makeRectangularPatternIndependent(_ id: CADID) {
        rectangularPatterns.removeAll { $0.id == id }
    }

    /// Checks dependency structure. Derived curves may be absent until the solver runs.
    func validateRectangularPatterns() throws {
        guard !rectangularPatterns.isEmpty else { return }
        let invalid = SketchError.invalid("Invalid rectangular sketch pattern references.")
        let entitiesByID = Set(entities.map(\.id))
        let patternIDs = Set(rectangularPatterns.map(\.id))
        let outputs = linkedPatternEntities
        let authored = entitiesByID.subtracting(outputs)
        let outlineIDs = Set(outlineOffsets.map(\.id))
        let constraintIDs = Set(constraints.map(\.id))
        guard entitiesByID.count == entities.count, patternIDs.count == rectangularPatterns.count,
              outputs.count == rectangularPatterns.reduce(0, { $0 + $1.copies.count }),
              patternIDs.isDisjoint(with: entitiesByID), patternIDs.isDisjoint(with: outputs),
              patternIDs.isDisjoint(with: outlineIDs), patternIDs.isDisjoint(with: constraintIDs),
              outputs.isDisjoint(with: linkedOutlineEntities), outputs.isDisjoint(with: outlineIDs),
              outputs.isDisjoint(with: constraintIDs) else { throw invalid }
        guard authored.count + outputs.count <= SketchRectangularPattern.maximumCurveCount else {
            throw SketchError.invalid("A sketch pattern can contain at most \(SketchRectangularPattern.maximumCurveCount) curves with its copies.")
        }
        guard !constraints.contains(where: { $0.refs.contains { $0.entityId.map(outputs.contains) == true } }) else {
            throw SketchError.invalid("Make the sketch pattern independent before constraining its copies.")
        }
        guard outlineOffsets.allSatisfy({ outputs.isDisjoint(with: $0.sourceIDs) }) else {
            throw SketchError.invalid("Make the sketch pattern independent before linking an outline to its copies.")
        }
        for pattern in rectangularPatterns {
            guard pattern.sourceIDs.allSatisfy(authored.contains) else {
                throw SketchError.invalid("A pattern source is missing or is a copy from another pattern.")
            }
            guard pattern.outputIDs.isDisjoint(with: entitiesByID) || pattern.outputIDs.isSubset(of: entitiesByID) else {
                throw invalid
            }
        }
    }
}

extension SketchDraft {
    var rectangularPatternSourceDraft: SketchDraft {
        let outputs = linkedPatternEntities
        var result = self
        result.rectangularPatterns = []
        result.entities.removeAll { outputs.contains($0.id) }
        return result
    }

    func replayingRectangularPatterns(on solved: SketchDraft) throws -> SketchDraft {
        var result = try solved.settingRectangularPatterns(rectangularPatterns)
        result.preserveRectangularPatternOrder(from: self)
        return result
    }

    private mutating func materializeRectangularPatterns() throws {
        let sources = Dictionary(uniqueKeysWithValues: entities.map { ($0.id, $0) })
        let outlineIDs = linkedOutlineEntities
        let outlines = entities.filter { outlineIDs.contains($0.id) && !$0.construction }.map(\.curve)
        var nearby: [CurveCell: [Curve]] = [:]
        for entity in entities where entity.curve.isValid(in: coordinateSpace) {
            nearby[CurveCell(entity.curve), default: []].append(entity.curve)
        }
        for pattern in rectangularPatterns {
            for copy in pattern.copies {
                try Task.checkCancellation()
                guard let source = sources[copy.sourceID] else { throw SketchError.invalid("A pattern source is missing.") }
                let offset = Point2(Double(copy.column) * pattern.columnSpacing, Double(copy.row) * pattern.rowSpacing)
                let curve = source.curve.translated(by: offset)
                let position = "column \(copy.column + 1), row \(copy.row + 1)"
                guard curve.isValid(in: coordinateSpace), curve.offsetFits(in: coordinateSpace) else {
                    throw SketchError.invalid("The pattern copy at \(position) exceeds the sketch coordinate or size limits.")
                }
                let cell = CurveCell(curve)
                guard !cell.neighbors.contains(where: { nearby[$0]?.contains(where: curve.coincidesWithWholeCurve) == true }) else {
                    throw SketchError.invalid("The pattern copy at \(position) coincides with an existing curve.")
                }
                if !source.construction && !outlines.isEmpty {
                    try curve.requireClearOfLinkedOutlines(outlines, at: position)
                }
                nearby[cell, default: []].append(curve)
                entities.append(SketchEntity(curve, construction: source.construction, id: copy.id))
            }
        }
    }

    private mutating func preserveRectangularPatternOrder(from previous: SketchDraft) {
        let current = Dictionary(uniqueKeysWithValues: entities.map { ($0.id, $0) })
        let previousIDs = Set(previous.entities.map(\.id))
        entities = previous.entities.compactMap { current[$0.id] } + entities.filter { !previousIDs.contains($0.id) }
    }
}

// Bucket candidate duplicates by a reversal-invariant anchor. The exact
// comparison still runs against adjacent cells to cover rounding at a boundary.
private struct CurveCell: Hashable {
    let x: Int
    let y: Int

    init(_ curve: Curve) {
        let anchor: Point2
        switch curve {
        case .line(let start, let end), .spline(let start, _, _, let end): anchor = (start + end) * 0.5
        case .circle(let center, _), .arc(let center, _, _, _): anchor = center
        }
        x = Int(floor(anchor.x * 1_000))
        y = Int(floor(anchor.y * 1_000))
    }

    private init(x: Int, y: Int) { self.x = x; self.y = y }

    var neighbors: [Self] {
        (-1...1).flatMap { dx in (-1...1).map { dy in Self(x: x + dx, y: y + dy) } }
    }
}

extension CADID {
    static func derived(from key: String) -> Self {
        var bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return Self(uuid: UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                                     bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])))
    }
}
