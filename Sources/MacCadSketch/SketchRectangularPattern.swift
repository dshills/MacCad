import CryptoKit
import Foundation

/// Repeats the selected curves over a signed grid. The origin cell is the source.
public struct SketchRectangularPattern: Codable, Equatable, Identifiable, Sendable, SketchCopyLink {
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
    var copyCount: Int { copies.count }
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

/// Repeats the selected curves around a point. Position zero is the source.
public struct SketchCircularPattern: Codable, Equatable, Identifiable, Sendable, SketchCopyLink {
    public static let positionRange = SketchRectangularPattern.positionRange
    public static let sweepMagnitude = 1e-6...2 * Double.pi

    struct Copy: Equatable, Sendable {
        let id: CADID
        let sourceID: CADID
        let instance: Int
    }

    public let id: CADID
    public let sourceIDs: [CADID]
    public let count: Int
    public let center: Point2
    public let sweep: Double
    let copies: [Copy]
    var copyCount: Int { copies.count }
    public let outputIDs: Set<CADID>
    public var activeOutputIDs: [CADID] { copies.map(\.id) }

    public init(id: CADID = CADID(), sourceIDs: [CADID], count: Int, center: Point2, sweep: Double) throws {
        guard Self.positionRange.contains(count) else {
            throw SketchError.invalid("Use 2 to \(Self.positionRange.upperBound) total sketch pattern positions, including the source.")
        }
        guard Self.sweepMagnitude.contains(abs(sweep)) else {
            throw SketchError.invalid("Enter a nonzero sweep up to 360° in either direction.")
        }
        try Self.validate(center: center, in: .planarFace)
        let copiesPerSource = count - 1
        guard !sourceIDs.isEmpty, sourceIDs.count <= SketchRectangularPattern.maximumCurveCount / copiesPerSource,
              Set(sourceIDs).count == sourceIDs.count else {
            throw SketchError.invalid("Select distinct source curves within the sketch pattern's curve limit.")
        }
        self.id = id
        self.sourceIDs = sourceIDs
        self.count = count
        self.center = center
        self.sweep = sweep
        copies = (1..<count).flatMap { instance in
            sourceIDs.map { sourceID in
                let key = "org.maccad.sketch-circular-pattern/\(id)/\(instance)/\(sourceID)"
                return Copy(id: .derived(from: key), sourceID: sourceID, instance: instance)
            }
        }
        outputIDs = Set(copies.map(\.id))
    }

    public func outputID(sourceID: CADID, instance: Int) -> CADID? {
        copies.first { $0.sourceID == sourceID && $0.instance == instance }?.id
    }

    /// A signed angle from the source, with the end of a partial sweep included.
    func angle(at instance: Int) -> Double {
        let fullTurn = abs(sweep) == 2 * .pi
        if !fullTurn && instance == count - 1 { return sweep }
        return sweep / Double(fullTurn ? count : count - 1) * Double(instance)
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, sourceIDs, count, center, sweep
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(Set(CodingKeys.allCases.map(\.rawValue)))
        try self.init(id: object.decode(CADID.self, forKey: "id"), sourceIDs: object.decode([CADID].self, forKey: "sourceIDs"),
                      count: object.decode(Int.self, forKey: "count"), center: object.decode(Point2.self, forKey: "center"),
                      sweep: object.decode(Double.self, forKey: "sweep"))
    }

    func validateCenter(in coordinates: SketchCoordinateSpace) throws {
        try Self.validate(center: center, in: coordinates)
    }

    private static func validate(center: Point2, in coordinates: SketchCoordinateSpace) throws {
        guard coordinates.contains(center) else {
            throw SketchError.invalid("Choose a pattern center within ±\(Int(coordinates.coordinateLimit).formatted()) mm.")
        }
    }
}

/// Reflects the selected curves around a straight sketch line.
public struct SketchMirrorLink: Codable, Equatable, Identifiable, Sendable, SketchCopyLink {
    struct Copy: Equatable, Sendable {
        let id: CADID
        let sourceID: CADID
    }

    public let id: CADID
    public let sourceIDs: [CADID]
    public let axisID: CADID
    let copies: [Copy]
    var copyCount: Int { copies.count }
    public let outputIDs: Set<CADID>
    public var activeOutputIDs: [CADID] { copies.map(\.id) }

    public init(id: CADID = CADID(), sourceIDs: [CADID], axisID: CADID) throws {
        guard !sourceIDs.isEmpty, sourceIDs.count <= SketchRectangularPattern.maximumCurveCount,
              Set(sourceIDs).count == sourceIDs.count, !sourceIDs.contains(axisID) else {
            throw SketchError.invalid("Select distinct source curves besides the mirror axis.")
        }
        self.id = id
        self.sourceIDs = sourceIDs
        self.axisID = axisID
        copies = sourceIDs.map { sourceID in
            Copy(id: .derived(from: "org.maccad.sketch-mirror/\(id)/\(sourceID)"), sourceID: sourceID)
        }
        outputIDs = Set(copies.map(\.id))
    }

    public func outputID(sourceID: CADID) -> CADID? {
        copies.first { $0.sourceID == sourceID }?.id
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case id, sourceIDs, axisID }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(Set(CodingKeys.allCases.map(\.rawValue)))
        try self.init(id: object.decode(CADID.self, forKey: "id"), sourceIDs: object.decode([CADID].self, forKey: "sourceIDs"),
                      axisID: object.decode(CADID.self, forKey: "axisID"))
    }
}

protocol SketchCopyLink {
    var id: CADID { get }
    var sourceIDs: [CADID] { get }
    var outputIDs: Set<CADID> { get }
    var copyCount: Int { get }
}

public extension SketchDraft {
    var linkedPatternEntities: Set<CADID> { Set(sketchPatterns.flatMap(\.outputIDs)) }
    var linkedMirrorEntities: Set<CADID> { Set(mirrorLinks.flatMap(\.outputIDs)) }
    var linkedCopyEntities: Set<CADID> { linkedPatternEntities.union(linkedMirrorEntities) }
    var linkedGeneratedEntities: Set<CADID> { linkedOutlineEntities.union(linkedCopyEntities) }

    func settingRectangularPattern(_ pattern: SketchRectangularPattern) throws -> SketchDraft {
        var patterns = rectangularPatterns
        if let index = patterns.firstIndex(where: { $0.id == pattern.id }) { patterns[index] = pattern }
        else { patterns.append(pattern) }
        return try settingRectangularPatterns(patterns)
    }

    /// Updates the layout as one transaction. Expression replay can defer geometry to the solver.
    func settingRectangularPatterns(_ patterns: [SketchRectangularPattern], validatingPlacement: Bool = true) throws -> SketchDraft {
        try settingSketchPatterns(rectangular: patterns, circular: circularPatterns, validatingPlacement: validatingPlacement)
    }

    func settingCircularPattern(_ pattern: SketchCircularPattern) throws -> SketchDraft {
        var patterns = circularPatterns
        if let index = patterns.firstIndex(where: { $0.id == pattern.id }) { patterns[index] = pattern }
        else { patterns.append(pattern) }
        return try settingCircularPatterns(patterns)
    }

    func settingCircularPatterns(_ patterns: [SketchCircularPattern], validatingPlacement: Bool = true) throws -> SketchDraft {
        try settingSketchPatterns(rectangular: rectangularPatterns, circular: patterns, validatingPlacement: validatingPlacement)
    }

    func settingSketchPatterns(rectangular: [SketchRectangularPattern], circular: [SketchCircularPattern],
                               validatingPlacement: Bool = true) throws -> SketchDraft {
        try settingLinkedSketchCopies(rectangular: rectangular, circular: circular, mirrors: mirrorLinks,
                                      validatingPlacement: validatingPlacement)
    }

    func settingSketchMirror(_ link: SketchMirrorLink) throws -> SketchDraft {
        var mirrors = mirrorLinks
        if let index = mirrors.firstIndex(where: { $0.id == link.id }) { mirrors[index] = link }
        else { mirrors.append(link) }
        return try settingLinkedSketchCopies(rectangular: rectangularPatterns, circular: circularPatterns, mirrors: mirrors)
    }

    func removingSketchMirror(_ id: CADID) throws -> SketchDraft {
        guard let index = mirrorLinks.firstIndex(where: { $0.id == id }) else { return self }
        var result = self
        let link = result.mirrorLinks.remove(at: index)
        result.entities.removeAll { link.outputIDs.contains($0.id) }
        try result.validateLinkedSketchCopies()
        return result
    }

    mutating func makeSketchMirrorIndependent(_ id: CADID) {
        guard let index = mirrorLinks.firstIndex(where: { $0.id == id }),
              mirrorLinks[index].outputIDs.isSubset(of: Set(entities.map(\.id))) else { return }
        mirrorLinks.remove(at: index)
    }

    private func settingLinkedSketchCopies(rectangular: [SketchRectangularPattern], circular: [SketchCircularPattern],
                                           mirrors: [SketchMirrorLink], validatingPlacement: Bool = true) throws -> SketchDraft {
        var result = linkedSketchCopySourceDraft
        result.rectangularPatterns = rectangular
        result.circularPatterns = circular
        result.mirrorLinks = mirrors
        guard result.linkedCopyEntities.isDisjoint(with: result.entities.lazy.map(\.id)) else {
            throw SketchError.invalid("A linked copy identity conflicts with an existing sketch curve.")
        }
        try result.validateLinkedSketchCopies()
        guard validatingPlacement, result.hasLinkedSketchCopies else { return result }
        try result.materializeLinkedSketchCopies()
        result.preserveLinkedCopyOrder(from: self)
        return result
    }

    mutating func makeRectangularPatternIndependent(_ id: CADID) {
        rectangularPatterns.removeAll { $0.id == id }
    }

    mutating func makeCircularPatternIndependent(_ id: CADID) {
        circularPatterns.removeAll { $0.id == id }
    }

    /// Checks dependency structure. Derived curves may be absent until the solver runs.
    func validateSketchPatterns() throws {
        try validateLinkedSketchCopies()
    }

    /// Checks dependencies and identifies copies, including mirrors, before solving.
    func validateLinkedSketchCopies() throws {
        guard hasLinkedSketchCopies else { return }
        let copies = sketchPatterns + (mirrorLinks as [any SketchCopyLink])
        let invalid = SketchError.invalid("Invalid linked copy references.")
        let entitiesByID = Set(entities.map(\.id))
        let linkIDs = Set(copies.map(\.id))
        let outputs = Set(copies.flatMap(\.outputIDs))
        let authored = entitiesByID.subtracting(outputs)
        let outlineIDs = Set(outlineOffsets.map(\.id))
        let constraintIDs = Set(constraints.map(\.id))
        guard entitiesByID.count == entities.count, linkIDs.count == copies.count,
              outputs.count == copies.reduce(0, { $0 + $1.copyCount }),
              linkIDs.isDisjoint(with: entitiesByID), linkIDs.isDisjoint(with: outputs),
              linkIDs.isDisjoint(with: outlineIDs), linkIDs.isDisjoint(with: constraintIDs),
              outputs.isDisjoint(with: linkedOutlineEntities), outputs.isDisjoint(with: outlineIDs),
              outputs.isDisjoint(with: constraintIDs) else { throw invalid }
        guard authored.count + outputs.count <= SketchRectangularPattern.maximumCurveCount else {
            throw SketchError.invalid("A sketch can contain at most \(SketchRectangularPattern.maximumCurveCount) curves with linked copies.")
        }
        guard !constraints.contains(where: { $0.refs.contains { $0.entityId.map(outputs.contains) == true } }) else {
            throw SketchError.invalid("Make linked copies independent before constraining them.")
        }
        guard outlineOffsets.allSatisfy({ outputs.isDisjoint(with: $0.sourceIDs) }) else {
            throw SketchError.invalid("Make linked copies independent before linking an outline to them.")
        }
        for pattern in circularPatterns { try pattern.validateCenter(in: coordinateSpace) }
        for link in copies {
            guard link.sourceIDs.allSatisfy(authored.contains) else {
                throw SketchError.invalid("A linked copy source is missing or is itself a pattern or mirror copy.")
            }
            guard link.outputIDs.isDisjoint(with: entitiesByID) || link.outputIDs.isSubset(of: entitiesByID) else {
                throw invalid
            }
        }
        if !mirrorLinks.isEmpty {
            let axes = Set(entities.lazy.filter { $0.curve.kind == .line && authored.contains($0.id) }.map(\.id))
            guard mirrorLinks.allSatisfy({ axes.contains($0.axisID) }) else {
                throw SketchError.invalid("Choose a straight sketch line for the mirror axis. A pattern or mirror copy must first be made independent.")
            }
        }
    }
}

extension SketchDraft {
    var hasSketchPatterns: Bool { !rectangularPatterns.isEmpty || !circularPatterns.isEmpty }
    var hasLinkedSketchCopies: Bool { hasSketchPatterns || !mirrorLinks.isEmpty }
    var sketchPatterns: [any SketchCopyLink] { rectangularPatterns + (circularPatterns as [any SketchCopyLink]) }

    var linkedSketchCopySourceDraft: SketchDraft {
        let outputs = linkedCopyEntities
        var result = self
        result.rectangularPatterns = []
        result.circularPatterns = []
        result.mirrorLinks = []
        result.entities.removeAll { outputs.contains($0.id) }
        return result
    }

    func replayingLinkedSketchCopies(on solved: SketchDraft) throws -> SketchDraft {
        var result = try solved.settingLinkedSketchCopies(rectangular: rectangularPatterns, circular: circularPatterns, mirrors: mirrorLinks)
        result.preserveLinkedCopyOrder(from: self)
        return result
    }

    private mutating func materializeLinkedSketchCopies() throws {
        let sources = Dictionary(uniqueKeysWithValues: entities.map { ($0.id, $0) })
        let outlineIDs = linkedOutlineEntities
        let outlines = entities.filter { outlineIDs.contains($0.id) && !$0.construction }.map(\.curve)
        var nearby: [CurveCell: [Curve]] = [:]
        for entity in entities where entity.curve.isValid(in: coordinateSpace) {
            nearby[CurveCell(entity.curve), default: []].append(entity.curve)
        }
        func appendCopy(_ id: CADID, of sourceID: CADID, named copy: String, applying transform: (Curve) -> Curve) throws {
            try Task.checkCancellation()
            guard let source = sources[sourceID] else { throw SketchError.invalid("A linked copy source is missing.") }
            let curve = transform(source.curve)
            guard curve.isValid(in: coordinateSpace), curve.offsetFits(in: coordinateSpace) else {
                throw SketchError.invalid("\(copy) exceeds the sketch coordinate or size limits.")
            }
            let cell = CurveCell(curve)
            guard !cell.neighbors.contains(where: { nearby[$0]?.contains(where: curve.coincidesWithWholeCurve) == true }) else {
                throw SketchError.invalid("\(copy) coincides with an existing curve.")
            }
            if !source.construction && !outlines.isEmpty {
                try curve.requireClearOfLinkedOutlines(outlines, for: copy)
            }
            nearby[cell, default: []].append(curve)
            entities.append(SketchEntity(curve, construction: source.construction, id: id))
        }
        for pattern in rectangularPatterns {
            for copy in pattern.copies {
                let offset = Point2(Double(copy.column) * pattern.columnSpacing, Double(copy.row) * pattern.rowSpacing)
                try appendCopy(copy.id, of: copy.sourceID, named: "The pattern copy at column \(copy.column + 1), row \(copy.row + 1)") {
                    $0.translated(by: offset)
                }
            }
        }
        for pattern in circularPatterns {
            for copy in pattern.copies {
                let angle = pattern.angle(at: copy.instance)
                try appendCopy(copy.id, of: copy.sourceID, named: "The pattern copy at instance \(copy.instance + 1)") {
                    $0.rotated(by: angle, around: pattern.center)
                }
            }
        }
        for link in mirrorLinks {
            guard let axis = sources[link.axisID]?.curve, case .line(let start, let end) = axis,
                  axis.isValid(in: coordinateSpace) else {
                throw SketchError.invalid("Choose a valid straight line for the mirror axis.")
            }
            let reflection = SketchReflection(start: start, end: end)
            for (index, copy) in link.copies.enumerated() {
                try appendCopy(copy.id, of: copy.sourceID, named: "Mirrored curve \(index + 1)", applying: reflection.curve)
            }
        }
    }

    private mutating func preserveLinkedCopyOrder(from previous: SketchDraft) {
        let current = Dictionary(uniqueKeysWithValues: entities.map { ($0.id, $0) })
        let previousIDs = Set(previous.entities.map(\.id))
        entities = previous.entities.compactMap { current[$0.id] } + entities.filter { !previousIDs.contains($0.id) }
    }
}

private extension Curve {
    func rotated(by angle: Double, around pivot: Point2) -> Curve {
        let c = cos(angle), s = sin(angle)
        func rotate(_ point: Point2) -> Point2 {
            let delta = point - pivot
            return pivot + Point2(c * delta.x - s * delta.y, s * delta.x + c * delta.y)
        }
        switch self {
        case .line(let a, let b): return .line(rotate(a), rotate(b))
        case .circle(let center, let radius): return .circle(center: rotate(center), radius: radius)
        case .arc(let center, let radius, let start, let sweep):
            return .arc(center: rotate(center), radius: radius, startAngle: Self.positiveAngle(start + angle), sweep: sweep)
        case .spline(let start, let control1, let control2, let end):
            return .spline(start: rotate(start), control1: rotate(control1), control2: rotate(control2), end: rotate(end))
        }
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
