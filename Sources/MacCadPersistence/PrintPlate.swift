import Foundation
import MacCadCore
import MacCadSketch
import simd

/// A conservative rectangular layout in millimeters. Does not move the model.
public struct PrintPlate: Sendable {
    public struct Settings: Sendable {
        public let width, depth, height, margin, gap: Double
        public let allowRotation: Bool

        public init(width: Double, depth: Double, height: Double, margin: Double = 5,
                    gap: Double = 3, allowRotation: Bool = true) {
            self.width = width; self.depth = depth; self.height = height
            self.margin = margin; self.gap = gap; self.allowRotation = allowRotation
        }
    }

    public struct Placement: Sendable, Equatable {
        public let body: CADID
        public let x, y, width, depth, height: Double
        public let quarterTurn: Bool

        /// Seat the actual verified mesh, which can stop short of a curved
        /// solid's analytic extrema. 3MF uses a row vector and translations last.
        func transform(for mesh: VerifiedSTL) throws -> String {
            let lo = mesh.minimum, hi = mesh.maximum, size = hi - lo
            let w = quarterTurn ? size.y : size.x, d = quarterTurn ? size.x : size.y
            // Mesh vertices are Float32, so their rounding grows with distance from the origin.
            let extent = max(simd_reduce_max(simd_abs(lo)), simd_reduce_max(simd_abs(hi)))
            let allowance = max(0.00001, 2 * Double(Float(extent).ulp))
            guard w <= width + allowance, d <= depth + allowance, size.z <= height + allowance else {
                throw SketchError.invalid("The verified mesh exceeds its plate envelope. Move the model closer to the origin and retry.")
            }
            let dx = x + (width - w) / 2, dy = y + (depth - d) / 2
            if quarterTurn { return "0 1 0 -1 0 0 0 0 1 \(dx + hi.y) \(dy - lo.x) \(-lo.z)" }
            return "1 0 0 0 1 0 0 0 1 \(dx - lo.x) \(dy - lo.y) \(-lo.z)"
        }
    }

    public let settings: Settings
    public let placements: [Placement]
    public static let limit = 256

    public init(_ bodies: [PrintingSTLExport.SelectedBody], settings s: Settings) throws {
        try PrintingSTLExport.validate(bodies)
        guard bodies.count <= Self.limit else { throw SketchError.invalid("Arrange at most 256 bodies on a plate.") }
        guard [s.width, s.depth, s.height].allSatisfy({ (1...10000).contains($0) }),
              s.margin >= 0, s.margin * 2 < min(s.width, s.depth), (0.1...10000).contains(s.gap) else {
            throw SketchError.invalid("Use dimensions from 1 to 10,000 mm, a margin that leaves usable space and a gap of at least 0.1 mm.")
        }
        let sizes = bodies.map { $0.properties.maximum - $0.properties.minimum }
        for (body, size) in zip(bodies, sizes) {
            guard (0..<3).allSatisfy({ size[$0].isFinite && size[$0] > 0 }) else {
                throw SketchError.invalid("Check the solid bounds of \(body.name).")
            }
            guard size.z <= s.height + 1e-7 else {
                throw SketchError.invalid("\(body.name) exceeds the build height. Increase the height or reorient the body.")
            }
        }
        // Try both split directions. Keep the ordering stable for equal parts
        // and return the placements in selection order for build references.
        let order = bodies.indices.sorted {
            let a = sizes[$0], b = sizes[$1]
            return (max(a.x, a.y), a.x * a.y, -$0) > (max(b.x, b.y), b.x * b.y, -$1)
        }
        struct Rect { let x, y, w, d: Double }
        func pack(splitAlongLonger: Bool) -> [Placement]? {
            var free = [Rect(x: s.margin, y: s.margin, w: s.width - 2 * s.margin, d: s.depth - 2 * s.margin)]
            var result = [Placement?](repeating: nil, count: bodies.count)
            for i in order {
                let size = sizes[i]
                var best: (score: (Double, Double, Int, Double, Double), slot: Int, placement: Placement)?
                for (slot, rect) in free.enumerated() {
                    for turn in [false, true] {
                        if turn && (!s.allowRotation || size.x == size.y) { continue }
                        let w = turn ? size.y : size.x, d = turn ? size.x : size.y
                        let dw = rect.w - w, dd = rect.d - d
                        guard dw >= -1e-7, dd >= -1e-7 else { continue }
                        let score = (min(dw, dd), max(dw, dd), turn ? 1 : 0, rect.y, rect.x)
                        if let best, best.score <= score { continue }
                        best = (score, slot, Placement(body: bodies[i].id, x: rect.x, y: rect.y,
                            width: w, depth: d, height: size.z, quarterTurn: turn))
                    }
                }
                guard let best else { return nil }
                let p = best.placement, r = free.remove(at: best.slot)
                result[i] = p
                let dw = r.w - p.width - s.gap, dd = r.d - p.depth - s.gap
                let fullRight = (dw > dd) == splitAlongLonger
                if dw > 0 { free.append(Rect(x: r.x + p.width + s.gap, y: r.y, w: dw, d: fullRight ? r.d : p.depth)) }
                if dd > 0 { free.append(Rect(x: r.x, y: r.y + p.depth + s.gap, w: fullRight ? p.width : r.w, d: dd)) }
            }
            return result.compactMap { $0 }
        }
        guard let layout = pack(splitAlongLonger: true) ?? pack(splitAlongLonger: false) else {
            throw SketchError.invalid("No layout found for these rectangular footprints. Try fewer parts, more space or 90° turns.")
        }
        settings = s
        placements = layout
    }
}
