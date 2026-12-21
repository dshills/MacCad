import Foundation
import MacCadSketch
import simd

/// Coordinates are millimetres at the anchor on the round wall. Text keeps its flattened
/// glyph outlines so a file can rebuild even on a Mac without the original font.
public struct WrappedRelief: Codable, Equatable, Sendable {
    /// Reusable dimensions in developed space. Each motif becomes a real
    /// Boolean tool on the cylindrical or conical stock, including the ticks.
    public struct Detail: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable {
            case scale, diamond, flute, chevron, lozenge
        }
        public var kind: Kind = .scale
        public var width = 0.5, length = 4.0
        public var majorEvery: Int?
        public var minorRatio: Double?
        public init() {}
        public func outline() throws -> [Point2] {
            guard (0.01...1000).contains(width), (0.01...1000).contains(length),
                  (2...120).contains(majorEvery ?? 5), (0.05...0.95).contains(minorRatio ?? 0.55),
                  kind == .scale || (majorEvery == nil && minorRatio == nil) else {
                throw SketchError.invalid("Use 0.01–1000 mm for width and length. Only a scale takes a major interval (2–120) and minor ratio (0.05–0.95).")
            }
            let x = width/2, y = length/2
            switch kind {
            case .scale: return [[-x,-y],[x,-y],[x,y],[-x,y]]
            case .diamond: return [[-x,0],[0,-y],[x,0],[0,y]]
            case .chevron: return [[-x,-y],[0,0.2*y],[x,-y],[x,-0.2*y],[0,y],[-x,-0.2*y]]
            case .flute:
                let c = min(x,y)*0.6
                return [[-x+c,-y],[x-c,-y],[x,-y+c],[x,y-c],[x-c,y],[-x+c,y],[-x,y-c],[-x,-y+c]]
            case .lozenge:
                return [[-x,0],[-0.35*x,-0.35*y],[0,-y],[0.35*x,-0.35*y],[x,0],[0.35*x,0.35*y],[0,y],[-0.35*x,0.35*y]]
            }
        }
    }
    public var detail: Detail?
    public struct Layout: Codable, Equatable, Sendable {
        public enum Reference: String, Codable, CaseIterable, Sendable {
            case automatic, x, y, z
            var axis: Int32 {
                switch self { case .automatic: 0; case .x: 1; case .y: 2; case .z: 3 }
            }
        }
        public enum Alignment: String, Codable, CaseIterable, Sendable {
            case origin, left, center, right
        }
        // Optional so files authored before pattern controls retain their full-turn layout.
        public struct Pattern: Codable, Equatable, Sendable {
            public var rows = 1
            public var rowStep = 4.0
            public var rowPhase = 0.0
            public var rowRotation = 0.0
            public var stagger = false
            public var pitchDegrees: Double?
            /// One-based cell numbers, in angular order across each row.
            public var omitted: [Int] = []
            public init() {}
        }
        public var pattern: Pattern?
        public var zeroReference = Reference.automatic
        public var alignment = Alignment.origin
        public var mirrored = false, reverseAxis = false, normalDepth = false
        public var copies = 1
        public var scale = 1.0
        public var pitchDegrees: Double { pattern?.pitchDegrees ?? 360 / Double(copies) }
        public var cellCount: Int { copies * (pattern?.rows ?? 1) }
        public var instanceCount: Int { cellCount - (pattern?.omitted.count ?? 0) }
        public init() {}
    }
    public var layout: Layout?
    public var loops: [[Point2]]
    public var label: EngravingLabel?
    public var angle, offset, rotation, depth: Double

    public init(loops: [[Point2]], label: EngravingLabel? = nil, angle: Double = -90,
                offset: Double = 0, rotation: Double = 0, depth: Double = 0.25) {
        self.loops = loops
        self.label = label
        self.angle = angle
        self.offset = offset
        self.rotation = rotation
        self.depth = depth
    }

    // Preserve the original unscaled outlines for repeated edits and replay.
    var positioned: [[Point2]] {
        guard let layout else { return loops }
        let scale = Point2(layout.mirrored ? -layout.scale : layout.scale, layout.scale)
        let scaled = loops.map { $0.map { $0 * scale } }
        guard layout.alignment != .origin else { return scaled }
        let points = scaled.joined()
        guard var low = points.first else { return scaled }
        var high = low
        for point in points { low = simd_min(low, point); high = simd_max(high, point) }
        var anchor = (low + high) * 0.5
        if layout.alignment == .left { anchor.x = low.x }
        if layout.alignment == .right { anchor.x = high.x }
        return scaled.map { $0.map { $0 - anchor } }
    }

    public func validate() throws {
        try label?.validate()
        if let detail {
            let expected = try detail.outline()
            guard label == nil, loops == [expected] else {
                throw SketchError.invalid("Regenerate the detail from its saved dimensions.")
            }
        }
        if let layout {
            guard (0.001...1000).contains(layout.scale), (1...120).contains(layout.copies) else {
                throw SketchError.invalid("Use a scale of 0.001–1,000 and 1–120 copies.")
            }
            if let p = layout.pattern {
                guard (1...120).contains(p.rows), layout.cellCount <= 120 else {
                    throw SketchError.invalid("Use at most 120 cells across all rows.")
                }
                guard (0.001...100_000).contains(abs(p.rowStep)), abs(p.rowPhase) <= 360,
                      abs(p.rowRotation) <= 360, (0.001...360).contains(abs(layout.pitchDegrees)),
                      abs(layout.pitchDegrees) * Double(layout.copies - 1) < 360 else {
                    throw SketchError.invalid("Use a nonzero axial step, angles within ±360° and a pitch that keeps all copies within one turn.")
                }
                guard layout.instanceCount > 0, Set(p.omitted).count == p.omitted.count,
                      p.omitted.allSatisfy({ (1...layout.cellCount).contains($0) }) else {
                    throw SketchError.invalid("Omit each cell number only once, starting at 1. Keep at least one cell.")
                }
            }
        }
        guard abs(angle) <= 360, abs(rotation) <= 360, abs(offset) <= 100_000,
              (0.001...1000).contains(abs(depth)) else {
            throw SketchError.invalid("Use angles within ±360°, a finite axial offset and 0.001–1000 mm relief.")
        }
        guard (1...128).contains(loops.count), loops.reduce(0, { $0 + $1.count }) <= 1024,
              loops.allSatisfy({ $0.count >= 3 && $0.allSatisfy { abs($0.x) <= 100_000 && abs($0.y) <= 100_000 } }) else {
            throw SketchError.invalid("Wrap needs 1–128 closed outlines with at most 1,024 total vertices.")
        }
    }

    public static func outlines(_ sketch: SketchDraft) throws -> [[Point2]] {
        var paths = [[Point2]]()
        var count = 0
        for entity in sketch.entities where entity.contributesToProfile {
            let points = entity.curve.splinePoints(maximumDeviation: 0.015) ?? entity.curve.points
            count += points.count - 1
            guard count <= 1024 else { throw SketchError.invalid("Simplify the outline to at most 1,024 segments.") }
            paths.append(points)
        }
        func near(_ a: Point2, _ b: Point2) -> Bool { simd_distance_squared(a, b) < 1e-12 }
        var result = [[Point2]]()
        while var path = paths.popLast() {
            while let end = path.last, !near(path[0], end) {
                guard let index = paths.firstIndex(where: { near($0[0], end) || near($0.last!, end) }) else {
                    throw SketchError.invalid("Close the sketch outlines before wrapping them.")
                }
                var next = paths.remove(at: index)
                if !near(next[0], end) { next.reverse() }
                path.append(contentsOf: next.dropFirst())
            }
            result.append(Array(path.dropLast()))
        }
        return result
    }
}
