import Foundation
import MacCadSketch
import simd

public struct BodyPathPatternParameters: Codable, Equatable, Sendable {
    public let entity: CADID
    public let count: Int
    public let reverse: Bool
    public let keepOrientation: Bool
    public let result: BodyCopyResult
    /// One-based positions persist even while a smaller count makes them dormant.
    public let omittedInstances: Set<Int>

    public init(entity: CADID, count: Int, reverse: Bool = false, keepOrientation: Bool = false,
                result: BodyCopyResult = .newBody, omittedInstances: Set<Int> = []) throws {
        let copyPositions = 2...CutPattern.maximumInstances
        guard copyPositions.contains(count) else {
            throw ModelInputError("A path pattern needs 2 to \(CutPattern.maximumInstances) positions.", fields: .instances)
        }
        guard omittedInstances.allSatisfy(copyPositions.contains) else {
            throw ModelInputError("Omit only copy positions. The source must stay active.", fields: .instances)
        }
        guard (2...count).contains(where: { !omittedInstances.contains($0) }) else {
            throw ModelInputError("Keep at least one copy in the path pattern.", fields: .instances)
        }
        self.entity = entity
        self.count = count
        self.reverse = reverse
        self.keepOrientation = keepOrientation
        self.result = result
        self.omittedInstances = omittedInstances
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["entity", "count", "reverse", "keepOrientation", "result", "omittedInstances"])
        let omissions: [Int] = try object.getPresent("omittedInstances") ?? []
        let positions = Set(omissions)
        guard positions.count == omissions.count else { throw SketchError.invalid("Duplicate path pattern omission.") }
        try self.init(entity: object.get("entity"), count: object.get("count"), reverse: object.getPresent("reverse") ?? false,
                      keepOrientation: object.getPresent("keepOrientation") ?? false, result: object.getPresent("result") ?? .newBody,
                      omittedInstances: positions)
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(entity, forKey: "entity")
        try object.encode(count, forKey: "count")
        if reverse { try object.encode(true, forKey: "reverse") }
        if keepOrientation { try object.encode(true, forKey: "keepOrientation") }
        if result != .newBody { try object.encode(result, forKey: "result") }
        if !omittedInstances.isEmpty { try object.encode(omittedInstances.sorted(), forKey: "omittedInstances") }
    }

    public static func supports(_ entity: SketchEntity) -> Bool { entity.contributesToProfile }

    /// Sketch-local positions for the source, active copies and omitted copies, in travel order.
    public func stationPoints(on entity: SketchEntity) throws -> [Point2] {
        try stations(on: entity, in: SketchFrame(.xy)).map { Point2($0.origin.x, $0.origin.y) }
    }

    private typealias Station = (origin: SIMD3<Double>, tangent: SIMD3<Double>)

    private func stations(on edge: SketchEntity?, in frame: SketchFrame) throws -> [Station] {
        guard let edge, edge.id == entity, Self.supports(edge) else {
            throw GeometryFailure(.reference, "Select a non-construction line, arc, spline or circle for the path pattern.",
                                  fields: .path, sketchEntity: entity)
        }
        let curve = edge.curve
        do {
            if case .circle = curve {
                // A closed route starts on +X in both directions and never repeats the seam.
                let sign = reverse ? -1.0 : 1.0
                return try (0..<count).map { position in
                    let angle = sign * (Double(position) / Double(count)) * (2 * .pi)
                    let station = try SketchFrame.perpendicularToPath(curve, at: .customAngle, in: frame, circleAngle: angle)
                    return (station.origin, sign * station.normal)
                }
            }
            let spacing = try SketchFrame.pathLength(curve) / Double(count - 1)
            guard spacing >= SketchParameters.pathDistanceRange.lowerBound else {
                throw ModelInputError("Reduce the count or lengthen the path to space positions at least 0.001 mm apart.",
                                      fields: .instances, .path)
            }
            return try (0..<count).map { position in
                if position == 0 || position == count - 1 {
                    let last = position != 0
                    let endpoint: SketchPathEndpoint = last != reverse ? .end : .start
                    let station = try SketchFrame.perpendicularToPath(curve, at: endpoint, in: frame)
                    // Endpoint frames point into the curve, so flip the arriving tangent.
                    return (station.origin, last ? -station.normal : station.normal)
                }
                let direction: SketchPathEndpoint = reverse ? .distanceFromEnd : .distanceFromStart
                let station = try SketchFrame.perpendicularToPath(curve, at: direction, in: frame,
                                                                  pathDistance: spacing * Double(position))
                return (station.origin, station.normal)
            }
        } catch let failure as GeometryFailure {
            throw GeometryFailure(failure.kind, failure.message, fields: .path, .instances, sketchEntity: entity)
        }
    }

    func copies(of source: EvaluatedBody, along path: EvaluatedSketch) throws -> [BodyPatternParameters.Placement] {
        let edge = path.solution.sketch.entities.first { $0.id == entity }
        let positions = try stations(on: edge, in: path.frame)
        let start = positions[0]
        let axis = simd_normalize(path.frame.normal)
        return (1..<count).compactMap { position in
            guard !omittedInstances.contains(position + 1) else { return nil }
            let station = positions[position]
            let angle = keepOrientation ? 0 : atan2(simd_dot(axis, simd_cross(start.tangent, station.tangent)),
                                                   simd_dot(start.tangent, station.tangent))
            let rotation = simd_quatd(angle: angle, axis: axis)
            // Move the path's start station to this station, preserving any initial offset of the solid.
            let translation = station.origin - rotation.act(start.origin)
            return .init(provenanceKey: "pattern/\(source.id)/path/\(position)", label: "Position \(position + 1)",
                         motion: .oriented(rotation: rotation, translation: translation))
        }
    }
}
