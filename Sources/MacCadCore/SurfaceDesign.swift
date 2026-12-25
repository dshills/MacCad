import Foundation
import simd
import MacCadGeometry
import MacCadSketch

/// Tensor grid of bicubic Bézier patches in a common local frame.
public struct SurfaceDesign: Equatable, Codable, Sendable {
    public enum Continuity: String, Codable, CaseIterable, Sendable { case G0, G1, G2 }

    /// Span is U, chord V. The mid-chord locus carries sweep and rise.
    /// Tip chord endpoints rotate around it. Camber and pole displacements
    /// stay additive so the designer can tune the planform independently.
    public struct Wing: Equatable, Codable, Sendable {
        public var sweepMM, riseMM, tipScale, twistDegrees: Double
        public var symmetric: Bool

        public init(sweepMM: Double = 0, riseMM: Double = 0, tipScale: Double = 1,
                    twistDegrees: Double = 0, symmetric: Bool = true) {
            self.sweepMM = sweepMM; self.riseMM = riseMM
            self.tipScale = tipScale; self.twistDegrees = twistDegrees; self.symmetric = symmetric
        }
    }

    public struct Patch: Equatable, Codable, Sendable {
        /// U columns of four V ordinates in the working frame, millimeters.
        public var heights: [Double]
        public var fill: Bool
        /// Local span/chord offsets from the nominal lattice, in the same order as heights.
        public var offsets: [SIMD2<Double>]?
        public init(heights: [Double], fill: Bool = false, offsets: [SIMD2<Double>]? = nil) {
            self.heights = heights; self.fill = fill; self.offsets = offsets
        }

        private enum CodingKeys: CodingKey { case heights, fill, offsets }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(heights: c.decode([Double].self, forKey: .heights),
                          fill: c.decodeIfPresent(Bool.self, forKey: .fill) ?? false,
                          offsets: c.decodeIfPresent([SIMD2<Double>].self, forKey: .offsets))
        }
    }

    public var origin, axisU, axisV: SIMD3<Double>
    public var width, height, depth: Double
    public var patches: [Patch]
    public var wing: Wing?
    public var cage: Cage?
    /// A cutter snapshot in component coordinates. A UV seed, rather than
    /// the kernel's face order, selects the region on each rebuild.
    public struct Region: Equatable, Codable, Sendable {
        public var cutter: Cage
        public var trimU, trimV, keepUV: SIMD2<Double>
    }
    public var region: Region?
    public var match: RimMatch?
    // Keep the original single-rim representation for existing documents.
    var otherMatches: [RimMatch]?
    public var trimSource: CADID?
    public var sew: [CADID]?
    /// Row-major patch order, U first. Default to legacy single-row panels.
    public var rows: Int
    public var columns: Int { cage != nil ? 1 : (rows > 0 ? patches.count / rows : 0) }
    public var continuity: Continuity
    public var seamsU, seamsV: [Continuity]?
    /// U end, V end, opposite corner. The base depth is at U = V = 0.
    public var endDepths: SIMD3<Double>?
    public var trimU, trimV: SIMD2<Double>

    public init(origin: SIMD3<Double> = .zero, axisU: SIMD3<Double> = [1,0,0], axisV: SIMD3<Double> = [0,1,0],
                width: Double = 120, height: Double = 80, depth: Double = 4, patches: [Patch],
                continuity: Continuity = .G2, trimU: SIMD2<Double> = [0,1], trimV: SIMD2<Double> = [0,1],
                rows: Int = 1, seamsU: [Continuity]? = nil, seamsV: [Continuity]? = nil,
                endDepths: SIMD3<Double>? = nil, wing: Wing? = nil) {
        self.origin = origin; self.axisU = axisU; self.axisV = axisV
        self.width = width; self.height = height; self.depth = depth
        self.patches = patches; self.wing = wing; self.rows = rows
        self.continuity = continuity; self.seamsU = seamsU; self.seamsV = seamsV
        self.endDepths = endDepths; self.trimU = trimU; self.trimV = trimV
    }

    private enum CodingKeys: CodingKey { case origin, axisU, axisV, width, height, depth, patches, continuity, trimU, trimV, rows, seamsU, seamsV, endDepths, wing, cage, region, match, otherMatches, trimSource, sew }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(origin: try c.decodeIfPresent(SIMD3<Double>.self, forKey: .origin) ?? .zero,
                  axisU: try c.decodeIfPresent(SIMD3<Double>.self, forKey: .axisU) ?? [1,0,0],
                  axisV: try c.decodeIfPresent(SIMD3<Double>.self, forKey: .axisV) ?? [0,1,0],
                  width: try c.decodeIfPresent(Double.self, forKey: .width) ?? 120,
                  height: try c.decodeIfPresent(Double.self, forKey: .height) ?? 80,
                  depth: try c.decodeIfPresent(Double.self, forKey: .depth) ?? 4,
                  patches: try c.decodeIfPresent([Patch].self, forKey: .patches) ?? [],
                  continuity: try c.decodeIfPresent(Continuity.self, forKey: .continuity) ?? .G2,
                  trimU: try c.decodeIfPresent(SIMD2<Double>.self, forKey: .trimU) ?? [0,1],
                  trimV: try c.decodeIfPresent(SIMD2<Double>.self, forKey: .trimV) ?? [0,1],
                  rows: try c.decodeIfPresent(Int.self, forKey: .rows) ?? 1,
                  seamsU: try c.decodeIfPresent([Continuity].self, forKey: .seamsU),
                  seamsV: try c.decodeIfPresent([Continuity].self, forKey: .seamsV),
                  endDepths: try c.decodeIfPresent(SIMD3<Double>.self, forKey: .endDepths),
                  wing: try c.decodeIfPresent(Wing.self, forKey: .wing))
        cage = try c.decodeIfPresent(Cage.self, forKey: .cage)
        match = try c.decodeIfPresent(RimMatch.self, forKey: .match)
        otherMatches = try c.decodeIfPresent([RimMatch].self, forKey: .otherMatches)
        trimSource = try c.decodeIfPresent(CADID.self, forKey: .trimSource)
        sew = try c.decodeIfPresent([CADID].self, forKey: .sew)
        region = try c.decodeIfPresent(Region.self, forKey: .region)
        try validate()
    }

    public func validate() throws {
        guard otherMatches == nil || (match != nil && (1...3).contains(otherMatches?.count ?? 0)),
              Set(matches.map(\.edge)).count == matches.count else {
            throw SketchError.invalid("Use a single link per driven edge, up to four edges.")
        }
        if let sew {
            guard (2...128).contains(sew.count), Set(sew).count == sew.count,
                  match == nil, trimSource == nil, depth == 0, cage != nil else {
                throw SketchError.invalid("Choose 2–128 distinct sheet features to sew.")
            }
        }
        guard (match == nil || cage != nil), (trimSource == nil || region != nil),
              Set(surfaceSources).count == surfaceSources.count else {
            throw SketchError.invalid("Use a NURBS cage and distinct upstream match and trim features.")
        }
        if let region {
            try region.cutter.validate()
            let seed = region.keepUV
            guard cage != nil, trimU.x < seed.x, seed.x < trimU.y, trimV.x < seed.y, seed.y < trimV.y,
                  [region.trimU,region.trimV].allSatisfy({$0.x >= 0 && $0.y <= 1 && $0.y-$0.x >= 0.0001}) else {
                throw SketchError.invalid("Choose a keep point inside the NURBS domain and ascending cutter trims inside 0–1.")
            }
        }
        if let cage {
            try cage.validate()
            guard rows == 1, patches.isEmpty, origin == .zero, axisU == [1,0,0], axisV == [0,1,0],
                  width == 120, height == 80, wing == nil, endDepths == nil, seamsU == nil, seamsV == nil,
                  (depth == 0 || (0.05...10000).contains(depth)),
                  [trimU,trimV].allSatisfy({$0.x >= 0 && $0.y <= 1 && $0.y-$0.x >= 0.0001}) else {
                throw SketchError.invalid("Use component XYZ poles, a single normal depth and ascending U,V trims inside 0–1. Omit Bézier patch settings.")
            }
            return
        }
        guard (1...8).contains(rows), (1...8).contains(columns), columns*rows == patches.count,
              patches.allSatisfy({ $0.heights.count == 16 && $0.heights.allSatisfy { abs($0) <= 10000 } }) else {
            throw SketchError.invalid("Use 1–8 rows and columns with 16 heights per patch within ±10,000 mm.")
        }
        if let wing {
            guard (0.01...10).contains(wing.tipScale), abs(wing.sweepMM) <= 10000,
                  abs(wing.riseMM) <= 10000, abs(wing.twistDegrees) < 90 else {
                throw SketchError.invalid("Use a tip scale of 0.01–10, twist under 90° and sweep and rise within ±10,000 mm.")
            }
        }
        for patch in patches {
            if let offsets = patch.offsets {
                guard offsets.count == 16, offsets.allSatisfy({ abs($0.x) <= 10000 && abs($0.y) <= 10000 }) else {
                    throw SketchError.invalid("Each freeform patch needs 16 finite offset pairs within ±10,000 mm.")
                }
            }
        }
        guard seamsU == nil || seamsU?.count == columns-1, seamsV == nil || seamsV?.count == rows-1 else {
            throw SketchError.invalid("Use one continuity setting at each internal boundary along the chosen axis.")
        }
        guard [width,height,depth].allSatisfy({ (0.05...10000).contains($0) }),
              abs(simd_length(axisU)-1) < 1e-9, abs(simd_length(axisV)-1) < 1e-9,
              abs(simd_dot(axisU, axisV)) < 1e-9, origin.x.isFinite, origin.y.isFinite, origin.z.isFinite else {
            throw SketchError.invalid("Use perpendicular unit axes, a finite origin and dimensions from 0.05 to 10,000 mm.")
        }
        for (bounds, span) in [(trimU, 1 / Double(columns)), (trimV, 1 / Double(rows))] {
            guard bounds.x >= -span/2, bounds.y <= 1 + span/2,
                  bounds.x < span-0.01, bounds.y > 1-span+0.01, bounds.y-bounds.x >= 0.01 else {
                throw SketchError.invalid("Keep part of every span. Extend at most half an end patch using the normalized U and V limits.")
            }
        }
        if let d = endDepths {
            let corners = [d.x, d.y, d.z, depth(atU:trimU.x, atV:trimV.x), depth(atU:trimU.y, atV:trimV.x),
                           depth(atU:trimU.x, atV:trimV.y), depth(atU:trimU.y, atV:trimV.y)]
            guard corners.allSatisfy({ (0.05...10000).contains($0) }) else {
                throw SketchError.invalid("Keep depths between 0.05 and 10,000 mm, including the extended corners.")
            }
        }
        guard controlHeights().joined().allSatisfy({ abs($0) <= 20000 }) else {
            throw SketchError.invalid("The continuity constraints drive a pole outside ±20,000 mm. Reduce the end tangent or curvature.")
        }
        if wing != nil || patches.contains(where: { $0.offsets != nil }) {
            try validateProjection()
        }
    }

    public func depth(atU u: Double, atV v: Double) -> Double {
        guard let d = endDepths else { return depth }
        return (1-v)*((1-u)*depth + u*d.x) + v*((1-u)*d.y + u*d.z)
    }

    public func seam(alongU: Bool, after index: Int) -> Continuity {
        let options = alongU ? seamsU : seamsV
        guard let options, options.indices.contains(index) else { return continuity }
        return options[index]
    }

    public mutating func setSeam(_ value: Continuity, alongU: Bool, after index: Int) {
        let count = (alongU ? columns : rows) - 1
        guard index >= 0 && index < count else { return }
        var values = (0..<count).map { seam(alongU:alongU, after:$0) }
        values[index] = value
        let overrides = values.allSatisfy { $0 == continuity } ? nil : values
        if alongU { seamsU = overrides } else { seamsV = overrides }
    }

    private func driven(_ span: Int, alongU: Bool) -> Int {
        guard span > 0 else { return 0 }
        return switch seam(alongU: alongU, after: span - 1) { case .G0: 1; case .G1: 2; case .G2: 3 }
    }

    public func isDriven(patch: Int, column: Int, row: Int) -> Bool {
        if cage != nil { return false }
        guard columns > 0, patches.indices.contains(patch) else { return true }
        if column < driven(patch % columns, alongU:true) || row < driven(patch / columns, alongU:false) { return true }
        return patches[patch].fill && (1...2).contains(column) && (1...2).contains(row)
    }

    /// Each boundary constraint spans the entire grid. At intersections the
    /// U and V extensions commute because they act on separate tensor axes.
    public func controlHeights() -> [[Double]] { cage.map { [$0.poles.map(\.z)] } ?? resolve { $0.heights } }

    private func resolve(_ values: (Patch) -> [Double]) -> [[Double]] {
        guard columns > 0, patches.allSatisfy({ $0.heights.count == 16 }) else { return [] }
        var strips: [[Double]] = []
        for (k,patch) in patches.enumerated() {
            var z = values(patch)
            let uCount = driven(k % columns, alongU:true), vCount = driven(k / columns, alongU:false)
            func join(_ previous: [Double], stride: Int, run: Int, count: Int) {
                for i in 0..<4 {
                    let j = i*run
                    z[j] = previous[j+3*stride]
                    if count > 1 { z[j+stride] = 2*z[j] - previous[j+2*stride] }
                    if count > 2 { z[j+2*stride] = 4*z[j] - 4*previous[j+2*stride] + previous[j+stride] }
                }
            }
            if uCount > 0 { join(strips[k-1],stride:4,run:1,count:uCount) }
            if vCount > 0 { join(strips[k-columns],stride:1,run:4,count:vCount) }
            if patch.fill {
                // Coons blend in Bernstein form, excluding constrained poles.
                for i in 1...2 where i >= uCount {
                    let u = Double(i)/3
                    for j in 1...2 where j >= vCount {
                        let v = Double(j)/3
                        let bottom = z[4*i] - (1-u)*z[0] - u*z[12]
                        let top = z[4*i+3] - (1-u)*z[3] - u*z[15]
                        z[4*i+j] = (1-u)*z[j] + u*z[12+j] + (1-v)*bottom + v*top
                    }
                }
            }
            strips.append(z)
        }
        return strips
    }

    /// Split every span of one direction at its midpoint without moving the
    /// surface. Materialize Coons controls because new edges are interior cuts.
    public func subdividing(alongU: Bool) throws -> Self {
        try validate()
        let count = alongU ? columns : rows
        if var c = cage {
            let knots=c.knots(alongU:alongU)
            for (a,b) in zip(knots,knots.dropFirst()) where a < b {
                c=try c.inserting((a+b)/2,alongU:alongU)
            }
            var result=self
            result.cage=c
            return result
        }
        guard count <= 4 else { throw SketchError.invalid("Subdivision would exceed eight spans on this axis.") }
        let controls = controlHeights()
        let offset = resolvedOffsets()
        var result = self
        let half = [Self.restriction(0,0.5),Self.restriction(0.5,1)]
        let full = Self.restriction(0,1)
        result.patches = []
        for r in 0..<(alongU ? rows : rows*2) {
            for c in 0..<(alongU ? columns*2 : columns) {
                let index = alongU ? r*columns+c/2 : (r/2)*columns+c
                let basisU = alongU ? half[c%2] : full
                let basisV = alongU ? full : half[r%2]
                func split(_ z: [Double]) -> [Double] {
                    basisU.flatMap { u in basisV.map { v in simd_dot(Self.columns(z,v),u) } }
                }
                let xy = offset.map { values in
                    zip(split(values.x[index]),split(values.y[index])).map { SIMD2($0,$1) }
                }
                result.patches.append(Patch(heights:split(controls[index]), offsets:xy))
            }
        }
        let joins = (0..<(2*count-1)).map { $0%2 == 0 ? Continuity.G2 : seam(alongU:alongU,after:$0/2) }
        if alongU { result.seamsU = joins }
        else { result.rows *= 2; result.seamsV = joins }
        try result.validate()
        return result
    }

    /// Append a copy of the outer strip, or drop it. Keep internal join settings.
    public mutating func resize(alongU: Bool, adding: Bool) {
        let oldCount = alongU ? columns : rows
        let count = oldCount + (adding ? 1 : -1)
        guard (1...8).contains(count), columns > 0, rows > 0 else { return }
        let newColumns = alongU ? count : columns, newRows = alongU ? rows : count
        var grid: [Patch] = []
        for r in 0..<newRows {
            for c in 0..<newColumns {
                grid.append(patches[min(r,rows-1)*columns+min(c,columns-1)])
            }
        }
        let joins = (0..<(count-1)).map { seam(alongU:alongU,after:$0) }
        if alongU, seamsU != nil { seamsU = joins }
        if !alongU, seamsV != nil { seamsV = joins }
        patches = grid
        rows = newRows
    }

    static func weights(_ t: Double) -> SIMD4<Double> {
        let r = 1-t
        return [r*r*r, 3*r*r*t, 3*r*t*t, t*t*t]
    }

    /// Cubic blossom restricted to [a,b]. Negative/oversize bounds are
    /// polynomial extensions, not extrapolated straight edges.
    static func restriction(_ a: Double, _ b: Double) -> [SIMD4<Double>] {
        func blend(_ x: Double, _ y: Double) -> SIMD4<Double> {
            let s = 1-x, t = 1-y
            return [s*s*t, s*s*y + 2*x*s*t, x*x*t + 2*x*s*y, x*x*y]
        }
        return [weights(a), blend(a,b), blend(b,a), weights(b)]
    }

    var normal: SIMD3<Double> { simd_cross(axisU,axisV) }

    func bounds(_ span: Int, alongU: Bool = true) -> SIMD2<Double> {
        let count = alongU ? columns : rows, trim = alongU ? trimU : trimV
        return [span == 0 ? trim.x*Double(count) : 0, span == count-1 ? 1+(trim.y-1)*Double(count) : 1]
    }

    private typealias Point = SIMD3<Double>
    private func resolvedOffsets() -> (x:[[Double]],y:[[Double]])? {
        guard patches.contains(where:{ $0.offsets != nil }) else { return nil }
        let zero = Array(repeating:0.0,count:16)
        func axis(_ index:Int) -> [[Double]] {
            resolve { patch in
                guard let xy = patch.offsets, xy.count == 16 else { return zero }
                return xy.map { $0[index] }
            }
        }
        return (axis(0),axis(1))
    }

    /// Coefficients of the exact (quadratic × linear) wing deformation in the
    /// cubic Bernstein basis. Sampling the wing at the pole abscissas would
    /// alter both the center section and the shape after splitting a span.
    public func localPoles() -> [[SIMD3<Double>]] {
        if let cage { return [cage.poles] }
        let offsets = resolvedOffsets()
        let angle = (wing?.twistDegrees ?? 0) * .pi / 180
        let scale = wing?.tipScale ?? 1
        let delta = Point(0,scale*cos(angle)-1,scale*sin(angle))
        let tip = Point(0,wing?.sweepMM ?? 0,wing?.riseMM ?? 0)
        return controlHeights().enumerated().map { k, heights in
            let a = Double(k%columns)/Double(columns), b = 1/Double(columns)
            let c = 2*a-1, d = 2*b
            return (0..<16).map { index in
                let i = Double(index/4)
                let u = a + b*i/3
                let v = (Double(k/columns)+Double(index%4)/3)/Double(rows)
                let blend = wing?.symmetric == true ? c*c + (2*c*d*i)/3 + d*d*i*(i-1)/6 : u
                let x = width*u + (offsets?.x[k][index] ?? 0)
                let y = height*v + (offsets?.y[k][index] ?? 0)
                let shift = tip + delta*((v-0.5)*height)
                return Point(x,y,heights[index]) + blend*shift
            }
        }
    }

    /// Update an independent pole in local XYZ. Derived seam and Coons
    /// controls must be edited at their sources.
    public mutating func movePole(patch k:Int, column:Int, row:Int, by delta:SIMD3<Double>) throws {
        if var c=cage {
            try validate()
            guard k == 0, (0..<c.columns).contains(column), (0..<c.rows).contains(row) else {
                throw SketchError.invalid("Choose a pole inside the NURBS cage.")
            }
            c.poles[column*c.rows+row] += delta
            try c.validate()
            cage=c
            return
        }
        guard patches.indices.contains(k), (0..<4).contains(column), (0..<4).contains(row),
              !isDriven(patch:k,column:column,row:row) else {
            throw SketchError.invalid("Select an independent pole. Filled or joined poles follow their source controls.")
        }
        try validate()
        var candidate = self
        let i = 4*column+row
        candidate.patches[k].heights[i] += delta.z
        if delta.x != 0 || delta.y != 0 {
            var xy = patches[k].offsets ?? Array(repeating:.zero,count:16)
            xy[i] += SIMD2(delta.x,delta.y)
            candidate.patches[k].offsets = xy
        }
        try candidate.validate()
        self = candidate
    }

    /// Shared boundary vertices are evaluated once for the editor wireframe.
    public func lattice(intervalsU: Int = 10, intervalsV: Int = 8) throws -> [[SIMD3<Double>]] {
        try validate()
        guard (1...32).contains(intervalsU), (1...32).contains(intervalsV) else {
            throw SketchError.invalid("Choose 1–32 intervals per direction.")
        }
        if cage != nil {
            let samples = try differentials(grid(intervalsU,intervalsV))
            return (0...intervalsV).map { j in
                (0...intervalsU).map { i in samples[j*(intervalsU+1)+i].position }
            }
        }
        let controls = localPoles().map(Net.init)
        func basis(count:Int, steps:Int, alongU:Bool) -> [(Int,SIMD4<Double>)] {
            (0...count*steps).map { index in
                let span = min(count-1,index/steps), range = bounds(span,alongU:alongU)
                let t = Double(index-span*steps)/Double(steps)
                return (span,Self.weights(range.x + t*(range.y-range.x)))
            }
        }
        let u = basis(count:columns,steps:intervalsU,alongU:true)
        return basis(count:rows,steps:intervalsV,alongU:false).map { r,v in
            u.map { c,u in controls[r*columns+c].value(u,v) }
        }
    }

    private func restricted(_ poles:[Point], _ col:Int, _ row:Int) -> [Point] {
        let u = bounds(col), v = bounds(row,alongU:false)
        let uBasis = Self.restriction(u.x,u.y), vBasis = Self.restriction(v.x,v.y)
        if u == [0,1] && v == [0,1] { return poles }
        let net = Net(poles)
        return uBasis.flatMap { a in vBasis.map { b in net.value(a,b) } }
    }

    /// Every projected U/V derivative is a positive combination of control
    /// differences. Bound the two slope cones over the entire trimmed grid.
    /// Positive component advances and a positive determinant for every pair
    /// also apply to integrals between any two points, ruling out foldovers.
    private func validateProjection() throws {
        var uLo = 0.0, uHi = 0.0, vLo = 0.0, vHi = 0.0
        for (k,poles) in localPoles().enumerated() {
            let p = restricted(poles,k%columns,k/columns)
            for i in p.indices {
                if i < 12 {
                    let d = p[i+4]-p[i]
                    guard d.x > 1e-7 else { throw SketchError.invalid("Keep U controls ordered in patch \(k+1).") }
                    uLo = min(uLo,d.y/d.x); uHi = max(uHi,d.y/d.x)
                }
                if i%4 < 3 {
                    let d = p[i+1]-p[i]
                    guard d.y > 1e-7 else { throw SketchError.invalid("Keep V controls ordered in patch \(k+1).") }
                    vLo = min(vLo,d.x/d.y); vHi = max(vHi,d.x/d.y)
                }
            }
        }
        guard max(uLo*vLo,uHi*vHi) < 1-1e-7 else {
            throw SketchError.invalid("The projected control grid risks folding. Reduce lateral offsets, sweep or extension.")
        }
    }

    func nets() -> (front:[MCGPoint], rear:[MCGPoint]) {
        var front = [MCGPoint](), rear = [MCGPoint]()
        for (k,poles) in localPoles().enumerated() {
            let col = k % columns, row = k / columns
            let u = bounds(col), v = bounds(row,alongU:false)
            let local = restricted(poles,col,row)
            for i in 0..<4 {
                let x = (Double(col)+u.x+(u.y-u.x)*Double(i)/3) / Double(columns)
                for j in 0..<4 {
                    let y = (Double(row)+v.x+(v.y-v.x)*Double(j)/3) / Double(rows)
                    let a = local[4*i+j]
                    let p = origin + a.x*axisU + a.y*axisV + a.z*normal
                    let q = p - depth(atU:x, atV:y)*normal
                    front.append(MCGPoint(x:p.x,y:p.y,z:p.z))
                    rear.append(MCGPoint(x:q.x,y:q.y,z:q.z))
                }
            }
        }
        return (front,rear)
    }

    /// Scalar coordinate planes let us use SIMD Bernstein contractions.
    private struct Net {
        let x,y,z: [Double]
        init(_ pts: [Point]) {
            x = pts.map(\.x); y = pts.map(\.y); z = pts.map(\.z)
        }
        func value(_ u: SIMD4<Double>, _ v: SIMD4<Double>) -> Point {
            Point(simd_dot(columns(x,v),u),simd_dot(columns(y,v),u),simd_dot(columns(z,v),u))
        }
    }

    static func columns(_ z: [Double], _ weights: SIMD4<Double>) -> SIMD4<Double> {
        var result = SIMD4<Double>.zero
        for i in 0..<4 {
            result[i] = simd_dot(SIMD4<Double>(z[(i*4)..<(i*4+4)]),weights)
        }
        return result
    }
}

extension GeometryService {
    public func surfaceDesign(_ p: SurfaceDesign, id: CADID) async throws -> Solid {
        try await runSolid(surfaceBuilder(p, id: id))
    }

    func surfaceBuilder(_ p: SurfaceDesign, id: CADID) throws -> SolidBuilder {
        try p.validate()
        guard p.sew == nil else { throw SketchError.invalid("Sew requires the source sheets.") }
        if p.depth != 0 { try p.checkNormalDepth() }
        return { result in
            if let cage=p.cage {
                return cage.boundedFace(p) { mcg_nurbs_solid($0,p.depth,id.description,result) }
            }
            let nets = p.nets()
            return nets.front.withUnsafeBufferPointer { front in
                nets.rear.withUnsafeBufferPointer { rear in
                    id.description.withCString { seed in
                        mcg_surface_design(front.baseAddress, rear.baseAddress, front.count, p.columns, seed, result)
                    }
                }
            }
        }
    }
}

extension SurfaceDesign {
    /// Exact derivatives along a constant-U or constant-V section, including both one-sided
    /// values at every join. Curvature is signed relative to the frame normal.
    public struct Station: Encodable, Sendable {
        public let alongMM, liftMM, slope, curvaturePerMM: Double
        public let localMM: SIMD3<Double>
    }
    public struct Seam: Encodable, Sendable {
        public let afterPatch: Int
        public let gapMM, turnDegrees, normalTurnDegrees, curvatureJumpPerMM: Double
        public let continuity: Continuity
    }
    public struct Section: Encodable, Sendable {
        public let atV, atU: Double?
        public let spans: [[Station]]
        public let seams: [Seam]
    }

    public struct Probe: Encodable, Sendable {
        public let atU, atV: Double
        public let positionMM, normal: SIMD3<Double>
        public let depthMM, minimumCurvaturePerMM, maximumCurvaturePerMM, gaussianPerMM2: Double
    }

    /// Exact first and second Bernstein derivatives in physical coordinates.
    private static func gradients(_ t: Double, length: Double) -> (first: SIMD4<Double>, second: SIMD4<Double>) {
        let r = 1-t
        let first: SIMD4<Double> = [-r*r, r*r-2*t*r, 2*t*r-t*t, t*t]
        let second: SIMD4<Double> = [r, t-2*r, r-2*t, t]
        return (first * (3/length), second * (6/(length*length)))
    }

    // Use the high side of internal seams and the original end patch for extensions.
    private func locate(_ value: Double, count: Int) -> (index: Int, local: Double) {
        let scaled = value * Double(count)
        let index = min(count-1, max(0,Int(scaled)))
        return (index, scaled-Double(index))
    }

    public func probe(atU u: Double, atV v: Double) throws -> Probe {
        try validate()
        guard (trimU.x...trimU.y).contains(u), (trimV.x...trimV.y).contains(v) else {
            throw SketchError.invalid("Choose a probe inside the trimmed panel.")
        }
        if cage != nil { return try probe(u,v,differentials([[u,v]])[0]) }
        let x = locate(u,count:columns), y = locate(v,count:rows)
        let net = Net(localPoles()[y.index*columns+x.index])
        return probe(u,v,x,y,net)
    }

    private struct Sample {
        let position, u, v, uu, uv, vv: Point
        var normal: Point { simd_normalize(simd_cross(u,v)) }
    }

    private func sample(_ x:Double, _ y:Double, _ net:Net) -> Sample {
        let du = Self.gradients(x,length:width/Double(columns))
        let dv = Self.gradients(y,length:height/Double(rows))
        let wu = Self.weights(x), wv = Self.weights(y)
        return Sample(position:net.value(wu,wv),u:net.value(du.first,wv),v:net.value(wu,dv.first),
                      uu:net.value(du.second,wv),uv:net.value(du.first,dv.first),vv:net.value(wu,dv.second))
    }

    private func probe(_ u: Double, _ v: Double, _ x: (index:Int,local:Double),
                       _ y: (index:Int,local:Double), _ net: Net) -> Probe {
        probe(u,v,sample(x.local,y.local,net))
    }

    private func probe(_ u:Double, _ v:Double, _ p:Sample) -> Probe {
        let n = p.normal
        // Both fundamental forms for a general parametric surface. No
        // assumption that the tangent vectors are orthogonal or unit.
        let E = simd_dot(p.u,p.u), F = simd_dot(p.u,p.v), G = simd_dot(p.v,p.v)
        let e = simd_dot(p.uu,n), f = simd_dot(p.uv,n), g = simd_dot(p.vv,n)
        let det = simd_length_squared(simd_cross(p.u,p.v))
        let mean = (E*g - 2*F*f + G*e)/(2*det)
        let gaussian = (e*g-f*f)/det
        let spread = sqrt(max(0,mean*mean-gaussian))
        let frame = simd_double3x3(columns:(axisU,axisV,normal))
        return Probe(atU:u,atV:v,positionMM:origin+frame*p.position,normal:frame*n,
                     depthMM:depth(atU:u,atV:v),minimumCurvaturePerMM:mean-spread,
                     maximumCurvaturePerMM:mean+spread,gaussianPerMM2:gaussian)
    }

    public func section(atV v: Double, steps: Int = 32) throws -> Section {
        try section(v,alongU:true,steps:steps)
    }
    public func section(atU u: Double, steps: Int = 32) throws -> Section {
        try section(u,alongU:false,steps:steps)
    }

    private func section(_ value: Double, alongU: Bool, steps: Int) throws -> Section {
        try validate()
        let trim = alongU ? trimV : trimU
        guard (trim.x...trim.y).contains(value), (4...128).contains(steps) else {
            throw SketchError.invalid("Choose a section inside the trimmed panel and 4–128 intervals per span.")
        }
        if cage != nil {
            let range = alongU ? trimU : trimV
            let pairs = (0...steps).map { j -> SIMD2<Double> in
                let t = range.x + (range.y-range.x)*Double(j)/Double(steps)
                return alongU ? [t,value] : [value,t]
            }
            var arc=0.0, last:Point?
            let stations=try differentials(pairs).map { p in
                let d=alongU ? p.u:p.v, dd=alongU ? p.uu:p.vv
                let whereNormal=simd_dot(dd,p.normal)/simd_length_squared(d)
                if let last { arc+=simd_distance(last,p.position) }
                last=p.position
                return Station(alongMM:arc,liftMM:p.position.z,slope:d.z/simd_length(d),
                               curvaturePerMM:whereNormal,localMM:p.position)
            }
            return Section(atV:alongU ? value:nil,atU:alongU ? nil:value,spans:[stations],seams:[])
        }
        let n = alongU ? columns : rows
        let transverse = alongU ? rows : columns
        let fixed = locate(value,count:transverse)
        let controls = localPoles()
        var spans = [[Station]](), seams = [Seam]()
        var prior: Sample?
        func angle(_ a:Point, _ b:Point) -> Double {
            atan2(simd_length(simd_cross(a,b)),simd_dot(a,b))*180 / .pi
        }
        func tangent(_ p:Sample) -> Point { alongU ? p.u : p.v }
        let axis = alongU ? 0 : 1
        for k in 0..<n {
            let net = Net(controls[alongU ? fixed.index*columns+k : k*columns+fixed.index])
            let u = bounds(k,alongU:alongU)
            var stations = [Station]()
            for i in 0...steps {
                let t = i == steps ? u.y : u.x+(u.y-u.x)*Double(i)/Double(steps)
                let p = alongU ? sample(t,fixed.local,net) : sample(fixed.local,t,net)
                let d = tangent(p), dd = alongU ? p.uu : p.vv
                let sign = d[axis]*dd.z - d.z*dd[axis] < 0 ? -1.0 : 1.0
                let bend = sign*simd_length(simd_cross(d,dd))/pow(simd_length(d),3)
                let station = Station(alongMM:p.position[axis],liftMM:p.position.z,
                                      slope:d.z/d[axis],curvaturePerMM:bend,localMM:p.position)
                if i == 0, let prior, let before = spans.last?.last {
                    seams.append(Seam(afterPatch:k,gapMM:simd_distance(prior.position,p.position),
                                      turnDegrees:angle(tangent(prior),d),normalTurnDegrees:angle(prior.normal,p.normal),
                                      curvatureJumpPerMM:abs(before.curvaturePerMM-station.curvaturePerMM),
                                      continuity:seam(alongU:alongU,after:k-1)))
                }
                stations.append(station)
                if i == steps { prior = p }
            }
            spans.append(stations)
        }
        return Section(atV:alongU ? value : nil, atU:alongU ? nil : value, spans:spans, seams:seams)
    }
}

extension SurfaceDesign {
    public enum Border: String, Codable, CaseIterable, Sendable { case free, position, tangent }

    /// Add a separable, C² displacement. Its clamped cubic basis lives on the
    /// visible interval, so edge locks hold even after trimming or extending.
    public func sculpted(atU u: Double, atV v: Double, liftMM: Double, spreadMM: SIMD2<Double>,
                         border: Border = .position, mirrorU: Bool = false, mirrorV: Bool = false) throws -> Self {
        guard cage == nil else { throw SketchError.invalid("Use pole deltas or weights to shape a NURBS surface.") }
        let start = try probe(atU:u, atV:v)
        guard abs(liftMM) <= 10000, liftMM != 0, (0.01...10000).contains(spreadMM.x),
              (0.01...10000).contains(spreadMM.y) else {
            throw SketchError.invalid("Use a nonzero lift within ±10,000 mm and two spreads from 0.01 to 10,000 mm.")
        }
        let a = try brush(axisU:true, center:u, sigma:spreadMM.x/width, border:border, mirror:mirrorU)
        let b = try brush(axisU:false, center:v, sigma:spreadMM.y/height, border:border, mirror:mirrorV)
        var result = self
        let offsets = resolvedOffsets()
        // Materialize fills just as subdivision does. Preserve the join settings.
        result.patches = controlHeights().enumerated().map { k, net in
            var values = net
            for i in 0..<16 {
                values[i] += liftMM * a[k % columns][i/4] * b[k / columns][i%4]
            }
            let xy = offsets.map { grid in zip(grid.x[k],grid.y[k]).map { SIMD2($0,$1) } }
            return Patch(heights:values,offsets:xy)
        }
        let end = try result.probe(atU:u,atV:v)
        guard simd_distance(end.positionMM, start.positionMM + liftMM*normal) < 1e-5 else {
            throw SketchError.invalid("The lift is unstable on this grid. Reduce it or move farther from a locked edge.")
        }
        return result
    }

    private func brush(axisU: Bool, center: Double, sigma: Double, border: Border,
                       mirror: Bool) throws -> [SIMD4<Double>] {
        let trim = axisU ? trimU : trimV, count = axisU ? columns : rows
        if mirror && count > 1 && abs(trim.x+trim.y-1) > 1e-12 {
            throw SketchError.invalid("Use symmetric trim limits on the mirrored axis.")
        }
        let edge = border == .free ? 0 : (border == .position ? 1 : 2)
        let n = count+3
        guard n > 2*edge else {
            throw SketchError.invalid("Split both axes into at least two spans to lock border tangents.")
        }
        var knots = Array(repeating:trim.x,count:4)
        for i in 1..<count { knots.append(Double(i)/Double(count)) }
        knots += Array(repeating:trim.y,count:4)
        // Gaussian weights on Greville abscissae. Subtract the smallest
        // exponent so a narrow brush still picks out the closest control.
        var exponents = [Double]()
        for i in edge..<(n-edge) {
            let t = (knots[i+1]+knots[i+2]+knots[i+3])/3
            let d = (t-center)/sigma
            exponents.append(0.5*d*d)
        }
        let nearest = exponents.min() ?? 0
        var coefficients = Array(repeating:0.0,count:n)
        for (i,e) in exponents.enumerated() {
            coefficients[i+edge] += exp(nearest-e)
            if mirror { coefficients[n-i-edge-1] += exp(nearest-e) }
        }
        // De Boor on a specified span. Evaluate its polynomial continuation
        // back to the untrimmed ends to obtain the model's Bernstein controls.
        func value(_ t: Double, span: Int) -> Double {
            var d = SIMD4<Double>(coefficients[span...span+3])
            for r in 1...3 {
                for j in stride(from:3,through:r,by:-1) {
                    let i = span+j
                    let alpha = (t-knots[i])/(knots[i+4-r]-knots[i])
                    d[j] = (1-alpha)*d[j-1] + alpha*d[j]
                }
            }
            return d[3]
        }
        let norm = value(center,span:locate(center,count:count).index)
        guard norm >= 1e-5 else {
            throw SketchError.invalid("Move the brush away from the locked border or release the border lock.")
        }
        return (0..<count).map { k in
            func sample(_ x: Double) -> Double { value((Double(k)+x)/Double(count),span:k)/norm }
            let a = sample(0), b = sample(1)
            let left = 27*sample(1/3)-8*a-b, right = 27*sample(2/3)-a-8*b
            return [a,(2*left-right)/18,(2*right-left)/18,b]
        }
    }

    public enum Field: String, Codable, CaseIterable, Sendable { case bend, gaussian, slope, lift }
    public struct Peak: Encodable, Sendable {
        public let value, atU, atV: Double
        public let patch: Int
    }
    public struct JoinScan: Encodable, Sendable {
        public let axis: String
        public let afterSpan: Int
        public let continuity: Continuity
        public fileprivate(set) var normalTurnDegrees, principalJumpPerMM: Peak
    }
    public struct Analysis: Encodable, Sendable {
        public let field: Field
        public let intervals: Int
        public let minimum, maximum, maximumBendPerMM, maximumSlopeDegrees: Peak
        public let joins: [JoinScan]
        /// One (intervals + 1)² grid per patch, U varying fastest.
        public let values: [[Double]]
    }

    /// Sample both sides of every seam, including four limits at crossings.
    /// Extrema are sampled, derivatives at each point are analytic.
    public func analysis(field: Field, intervals: Int = 8) throws -> Analysis {
        try validate()
        guard (2...24).contains(intervals) else {
            throw SketchError.invalid("Use 2–24 analysis intervals per patch direction.")
        }
        var low = Peak(value:.infinity,atU:0,atV:0,patch:1)
        var high = Peak(value:-.infinity,atU:0,atV:0,patch:1)
        var sharpest = high, steepest = high
        var joins = [JoinScan]()
        for axis in [true,false] {
            for i in 1..<(axis ? columns : rows) {
                joins.append(JoinScan(axis:axis ? "U" : "V",afterSpan:i,continuity:seam(alongU:axis,after:i-1),
                                      normalTurnDegrees:high,principalJumpPerMM:high))
            }
        }
        let rational = cage == nil ? nil : try differentials(grid(intervals,intervals))
        var grids = [[Double]]()
        var top = Array(repeating:[Probe](),count:columns)
        var right = [Probe]()
        for (k,poles) in localPoles().enumerated() {
            let z = cage == nil ? Net(poles) : nil
            let c = k%columns, r = k/columns
            let a = bounds(c), b = bounds(r,alongU:false)
            var grid = [Double](), nextRight = [Probe](), nextTop = [Probe]()
            for j in 0...intervals {
                let y = j == intervals ? b.y : b.x+(b.y-b.x)*Double(j)/Double(intervals)
                for i in 0...intervals {
                    let x = i == intervals ? a.y : a.x+(a.y-a.x)*Double(i)/Double(intervals)
                    let u = (Double(c)+x)/Double(columns), v = (Double(r)+y)/Double(rows)
                    let p:Probe
                    if let rational { p=probe(u,v,rational[grid.count]) }
                    else if let z { p=probe(u,v,(c,x),(r,y),z) }
                    else { throw SketchError.invalid("Cannot sample this surface.") }
                    func peak(_ value: Double) -> Peak { Peak(value:value,atU:u,atV:v,patch:k+1) }
                    let bend = max(abs(p.minimumCurvaturePerMM),abs(p.maximumCurvaturePerMM))
                    let slope = atan2(simd_length(simd_cross(p.normal,normal)),simd_dot(p.normal,normal))*180 / .pi
                    let value: Double
                    switch field {
                    case .bend: value = bend
                    case .gaussian: value = p.gaussianPerMM2
                    case .slope: value = slope
                    case .lift: value = simd_dot(p.positionMM-origin,normal)
                    }
                    if value < low.value { low = peak(value) }
                    if value > high.value { high = peak(value) }
                    if bend > sharpest.value { sharpest = peak(bend) }
                    if slope > steepest.value { steepest = peak(slope) }
                    grid.append(value)
                    func compare(_ q: Probe, _ index: Int) {
                        let angle = atan2(simd_length(simd_cross(q.normal,p.normal)),simd_dot(q.normal,p.normal))*180 / .pi
                        let jump = max(abs(q.minimumCurvaturePerMM-p.minimumCurvaturePerMM),
                                       abs(q.maximumCurvaturePerMM-p.maximumCurvaturePerMM))
                        if angle > joins[index].normalTurnDegrees.value { joins[index].normalTurnDegrees = peak(angle) }
                        if jump > joins[index].principalJumpPerMM.value { joins[index].principalJumpPerMM = peak(jump) }
                    }
                    if i == 0 && c > 0 { compare(right[j],c-1) }
                    if j == 0 && r > 0 { compare(top[c][i],columns-1+r-1) }
                    if i == intervals { nextRight.append(p) }
                    if j == intervals { nextTop.append(p) }
                }
            }
            right = nextRight
            top[c] = nextTop
            grids.append(grid)
        }
        return Analysis(field:field,intervals:intervals,minimum:low,maximum:high,
                        maximumBendPerMM:sharpest,maximumSlopeDegrees:steepest,joins:joins,values:grids)
    }
}

extension SurfaceDesign {
    /// A nonperiodic tensor product in component coordinates. Knots include
    /// endpoint multiplicities. The V index varies fastest, as for patches.
    public struct Cage: Equatable, Codable, Sendable {
        public var degreeU, degreeV, columns: Int
        public var poles: [SIMD3<Double>]
        public var weights, knotsU, knotsV: [Double]?
        public var rows: Int { columns > 0 ? poles.count/columns : 0 }
        public init(degreeU:Int, degreeV:Int, columns:Int, poles:[SIMD3<Double>],
                    weights:[Double]? = nil, knotsU:[Double]? = nil, knotsV:[Double]? = nil) {
            self.degreeU=degreeU; self.degreeV=degreeV; self.columns=columns
            self.poles=poles; self.weights=weights; self.knotsU=knotsU; self.knotsV=knotsV
        }

        public func knots(alongU:Bool) -> [Double] {
            if let list = alongU ? knotsU : knotsV { return list }
            let d = alongU ? degreeU : degreeV
            let n = alongU ? columns : rows
            guard (1...7).contains(d), n > d, n <= 32 else { return [] }
            return (0...n+d).map { min(1,max(0,Double($0-d)/Double(n-d))) }
        }

        fileprivate func validate() throws {
            guard (2...32).contains(columns), (2...32).contains(rows), columns*rows == poles.count,
                  poles.allSatisfy({simd_length($0)<1e6}), weights == nil || weights?.count == poles.count,
                  (weights ?? []).allSatisfy({ (0.0001...10000).contains($0) }) else {
                throw SketchError.invalid("Use 2–32 columns and rows of finite XYZ poles. Each weight must be between 0.0001 and 10,000.")
            }
            for axis in [true,false] {
                let k = knots(alongU:axis), d = axis ? degreeU : degreeV, n = axis ? columns : rows
                guard (1...7).contains(d), d<n, k.count == n+d+1,
                      k.prefix(d+1).allSatisfy({$0 == 0}), k.suffix(d+1).allSatisfy({$0 == 1}) else {
                    throw SketchError.invalid("Use degree 1–7 below the pole count, with clamped knots from 0 to 1.")
                }
                for i in (d+1)...n {
                    let gap = k[i]-k[i-1]
                    guard gap >= 1e-7 || (gap == 0 && i<n && k[i] > 0 && k[i] < 1 && k[i] > k[i-d+1]) else {
                        throw SketchError.invalid("Use ascending knots at least 0.0000001 apart. Keep interior multiplicity below the degree for a smooth offset.")
                    }
                }
            }
        }

        fileprivate func bound<T>(_ p: SurfaceDesign, _ body: (MCGNurbs) throws -> T) rethrows -> T {
            var values = [Double]()
            for (i,a) in poles.enumerated() { values += [a.x,a.y,a.z,weights?[i] ?? 1] }
            return try values.withUnsafeBufferPointer { data in
                try knots(alongU:true).withUnsafeBufferPointer { u in
                    try knots(alongU:false).withUnsafeBufferPointer { v in
                        try body(MCGNurbs(columns:Int32(columns),rows:Int32(rows),degreeU:Int32(degreeU),
                            degreeV:Int32(degreeV),xyzw:data.baseAddress,knotsU:u.baseAddress,knotsV:v.baseAddress,
                            u0:p.trimU.x,u1:p.trimU.y,v0:p.trimV.x,v1:p.trimV.y))
                    }
                }
            }
        }

        fileprivate func boundedFace<T>(_ p: SurfaceDesign, _ action:(MCGTrimmedNurbs) -> T) -> T {
            bound(p) { base in
                guard let region = p.region else {
                    return action(MCGTrimmedNurbs(base:base,cutter:nil,keepU:0,keepV:0))
                }
                let other = SurfaceDesign(cage:region.cutter,depth:p.depth,trimU:region.trimU,trimV:region.trimV)
                return region.cutter.bound(other) { tool in
                    withUnsafePointer(to:tool) { pointer in
                        action(MCGTrimmedNurbs(base:base,cutter:pointer,keepU:region.keepUV.x,keepV:region.keepUV.y))
                    }
                }
            }
        }

        /// Boehm insertion in homogeneous coordinates keeps the same rational
        /// surface, even if the weights vary along both parameter axes.
        public func inserting(_ t:Double, alongU:Bool) throws -> Cage {
            try validate()
            let k = knots(alongU:alongU), d = alongU ? degreeU : degreeV
            let n = alongU ? columns : rows, m = alongU ? rows : columns
            guard n < 32, t>0, t<1, d>1, let end=k.firstIndex(where:{$0>t}) else {
                throw SketchError.invalid("Insert an interior knot on a degree 2–7 axis with fewer than 32 poles.")
            }
            var list=k
            list.insert(t,at:end)
            var c=self
            if alongU { c.columns += 1; c.knotsU=list } else { c.knotsV=list }
            c.poles=Array(repeating:.zero,count:(n+1)*m)
            var w=Array(repeating:1.0,count:c.poles.count)
            func point(_ i:Int,_ j:Int) -> SIMD4<Double> {
                let index = alongU ? i*m+j : j*n+i
                return SIMD4(poles[index],1)*(weights?[index] ?? 1)
            }
            for j in 0..<m {
                for i in 0...n {
                    let a:SIMD4<Double>
                    if i < end-d { a=point(i,j) }
                    else if i>=end { a=point(i-1,j) }
                    else {
                        let f=(t-k[i])/(k[i+d]-k[i])
                        a=point(i-1,j)*(1-f)+point(i,j)*f
                    }
                    let index = alongU ? i*m+j : j*(n+1)+i
                    w[index]=a.w
                    c.poles[index]=SIMD3(a.x,a.y,a.z)/a.w
                }
            }
            c.weights = weights == nil ? nil : w
            try c.validate()
            return c
        }
    }

    public init(cage: Cage, depth: Double, trimU:SIMD2<Double> = [0,1], trimV:SIMD2<Double> = [0,1]) {
        self.init(depth:depth,patches:[],trimU:trimU,trimV:trimV)
        self.cage=cage
    }

    private func requireCage() throws -> Cage {
        try validate()
        guard let cage else { throw SketchError.invalid("Select a NURBS surface.") }
        return cage
    }

    /// Use the exact front of a bounded NURBS wall or a single bicubic patch as a cutting tool.
    public func cuttingFace() throws -> Self {
        try validate()
        if cage != nil { return self }
        guard patches.count == 1 else {
            throw SketchError.invalid("Use a NURBS cage or one bicubic patch as the cutter.")
        }
        let xyz = nets().front.map { Point($0.x,$0.y,$0.z) }
        return Self(cage:Cage(degreeU:3,degreeV:3,columns:4,poles:xyz),depth:depth)
    }

    public func trimmed(by other: Self, keepUV: SIMD2<Double>) throws -> Self {
        let tool = try other.cuttingFace()
        guard let cutter = tool.cage, tool.region == nil else {
            throw SketchError.invalid("Choose a cutter without a region trim.")
        }
        var copy = self
        copy.region = Region(cutter:cutter, trimU:tool.trimU, trimV:tool.trimV, keepUV:keepUV)
        try copy.validate()
        return copy
    }

    /// A negative normal offset becomes singular at a negative principal
    /// radius. A folded wall can still have a closed shell, so sample every
    /// visible span before the kernel checks for self-intersecting faces.
    fileprivate func checkNormalDepth() throws {
        guard let cage else { return }
        func stations(_ u:Bool) -> [Double] {
            let trim=u ? trimU:trimV
            var values=[trim.x]
            let knots=cage.knots(alongU:u)
            for (a,b) in zip(knots,knots.dropFirst()) {
                let start=max(a,trim.x), end=min(b,trim.y)
                guard start < end else {continue}
                let steps=max(4,Int(ceil(16*(end-start))))
                for i in 1...steps {values.append(start+(end-start)*Double(i)/Double(steps))}
            }
            return values
        }
        let u=stations(true), v=stations(false)
        let points=u.flatMap { x in v.map { SIMD2(x,$0) } }
        for (uv,p) in zip(points,try differentials(points)) {
            let k=probe(uv.x,uv.y,p).minimumCurvaturePerMM
            guard 1+depth*k > 1e-7 else {
                throw SketchError.invalid("The normal depth reaches a local radius of curvature. Reduce the depth or soften the bend.")
            }
        }
    }

    private func differentials(_ pairs:[SIMD2<Double>]) throws -> [Sample] {
        let cage = try requireCage()
        let uv=pairs.flatMap { [$0.x,$0.y] }
        var results=Array(repeating:MCGDifferential(),count:pairs.count)
        let status=cage.bound(self) { mcg_nurbs_sample($0,uv,pairs.count,&results) }
        guard status.code == MCG_OK else { throw GeometryFailure(status) }
        func xyz(_ p:MCGPoint) -> Point { [p.x,p.y,p.z] }
        return results.map { Sample(position:xyz($0.position),u:xyz($0.u),v:xyz($0.v),
                                    uu:xyz($0.uu),uv:xyz($0.uv),vv:xyz($0.vv)) }
    }

    /// Project a point or sampled path, accounting for the parameter trims.
    public func projecting(_ points:[SIMD3<Double>]) throws -> [Probe] {
        let cage = try requireCage()
        guard (1...1024).contains(points.count), points.allSatisfy({simd_length($0)<1e6}) else {
            throw SketchError.invalid("Project 1–1,024 points within the modeling envelope.")
        }
        var result=Array(repeating:0.0,count:2*points.count)
        let xyz=points.map { MCGPoint(x:$0.x,y:$0.y,z:$0.z) }
        let status=cage.boundedFace(self) { mcg_nurbs_project($0,xyz,points.count,&result) }
        guard status.code == MCG_OK else { throw GeometryFailure(status) }
        let pairs=points.indices.map { SIMD2(result[2*$0],result[2*$0+1]) }
        return try zip(pairs,differentials(pairs)).map { probe($0.x,$0.y,$1) }
    }

    /// Sample each OCCT section edge independently. Tangencies producing only
    /// a vertex do not yield a curve.
    public func intersections(with other:Self, steps:Int = 32) throws -> [[SIMD3<Double>]] {
        if cage == nil || other.cage == nil {
            return try cuttingFace().intersections(with:other.cuttingFace(),steps:steps)
        }
        let a = try requireCage(), b = try other.requireCage()
        guard (4...128).contains(steps) else { throw SketchError.invalid("Choose 4–128 steps per edge.") }
        var count:Int32=0
        var result=Array(repeating:MCGPoint(),count:128*(steps+1))
        let status=a.boundedFace(self) { first in
            b.boundedFace(other) { mcg_nurbs_section(first,$0,Int32(steps),&result,128,&count) }
        }
        guard status.code == MCG_OK else { throw GeometryFailure(status) }
        return (0..<Int(count)).map { i in
            (0...steps).map { j in
                let p=result[i*(steps+1)+j]
                return Point(p.x,p.y,p.z)
            }
        }
    }

    private func grid(_ x:Int,_ y:Int) -> [SIMD2<Double>] {
        var uv=[SIMD2<Double>]()
        for j in 0...y {
            let v=j == y ? trimV.y : trimV.x + (trimV.y-trimV.x)*Double(j)/Double(y)
            for i in 0...x {
                let u=i == x ? trimU.y : trimU.x + (trimU.y-trimU.x)*Double(i)/Double(x)
                uv.append([u,v])
            }
        }
        return uv
    }
}

extension SurfaceDesign {
    public enum Join: String, Codable, CaseIterable, Sendable { case stitch, tangent, curvature }

    /// The two U rims share the same V basis. Match in homogeneous space
    /// before dividing by the weights. This preserves the rational rims
    /// exactly and agrees in the mixed derivative along their full width.
    public func joined(to other: Self, using join: Join, reach:Double = 0.4, endReach:Double? = nil,
                       from edge:Edge = .uEnd, to otherEdge:Edge = .uStart, reverse:Bool = false) throws -> Self {
        let left = try oriented(for:edge, atEnd:true, reverse:false)
        let right = try other.oriented(for:otherEdge, atEnd:false, reverse:reverse)
        return try left.joinCanonical(right,using:join,reach:reach,endReach:endReach ?? reach)
    }

    /// Rotate each parameter rectangle so the requested edge lies at the
    /// canonical U end/start. Swap or reverse knots with the poles and weights.
    /// By default preserve the surface normal via an even number of reflections.
    private func oriented(for edge:Edge, atEnd:Bool, reverse:Bool) throws -> Self {
        let c = try requireCage()
        guard region == nil else { throw SketchError.invalid("Remove the region trim before joining a complete rim.") }
        let swap = edge == .vStart || edge == .vEnd
        let flipU = atEnd == (edge == .uStart || edge == .vStart)
        let flipV = (flipU != swap) != reverse
        if !swap && !flipU && !flipV { return self }
        let n = swap ? c.rows : c.columns, m = swap ? c.columns : c.rows
        var indices = [Int]()
        for i in 0..<n {
            for j in 0..<m {
                let a = flipU ? n-1-i : i, b = flipV ? m-1-j : j
                indices.append(swap ? b*c.rows+a : a*c.rows+b)
            }
        }
        func knots(_ k:[Double]?, _ flip:Bool) -> [Double]? {
            flip ? k?.reversed().map { 1-$0 } : k
        }
        func trim(_ t:SIMD2<Double>, _ flip:Bool) -> SIMD2<Double> {
            flip ? [1-t.y,1-t.x] : t
        }
        let rotated = Cage(degreeU:swap ? c.degreeV : c.degreeU, degreeV:swap ? c.degreeU : c.degreeV,
                           columns:n,poles:indices.map { c.poles[$0] },
                           weights:c.weights.map { w in indices.map { w[$0] } },
                           knotsU:knots(swap ? c.knotsV : c.knotsU,flipU),
                           knotsV:knots(swap ? c.knotsU : c.knotsV,flipV))
        return Self(cage:rotated,depth:depth,trimU:trim(swap ? trimV : trimU,flipU),
                    trimV:trim(swap ? trimU : trimV,flipV))
    }

    private func joinCanonical(_ other:Self, using join:Join, reach:Double, endReach:Double) throws -> Self {
        var a = try requireCage(), b = try other.requireCage()
        guard trimU == [0,1], other.trimU == [0,1], simd_length(trimV-other.trimV)<1e-12,
              a.degreeV == b.degreeV, (0.001...10).contains(reach), (0.001...10).contains(endReach) else {
            throw SketchError.invalid("Use full cross-rim ranges, matching along-rim trims and degrees, and reach from 0.001 to 10.")
        }
        // Match the union of interior knots including multiplicity. Equal
        // degree does not require equal row counts or uniform knot spacing.
        let originalA = a.knots(alongU:false), originalB = b.knots(alongU:false)
        var i = 0, j = 0
        while i < originalA.count && j < originalB.count {
            let x = originalA[i], y = originalB[j]
            if abs(x-y) < 1e-12 {
                i += 1
                j += 1
            } else if x < y {
                b = try b.inserting(x,alongU:false)
                i += 1
            } else {
                a = try a.inserting(y,alongU:false)
                j += 1
            }
        }
        guard i == originalA.count, j == originalB.count, a.rows == b.rows else {
            throw SketchError.invalid("Could not align the rim knots.")
        }
        typealias H = SIMD4<Double>
        func point(_ c:Cage,_ i:Int,_ j:Int) -> H {
            let k=i*c.rows+j
            return H(c.poles[k],1)*(c.weights?[k] ?? 1)
        }
        let n=a.columns, m=a.rows
        var output=[H]()
        var knots:[Double]?
        let degree:Int
        if join == .stitch {
            // Undo one knot insertion at a tangent seam. This turns two
            // independent end tangents into one C1 knot, without refitting.
            guard a.degreeU == b.degreeU, a.degreeU >= 2, n+b.columns-2 <= 32, depth == other.depth else {
                throw SketchError.invalid("Stitch matching depths and U degrees (at least 2) into at most 32 columns.")
            }
            degree=a.degreeU
            let left=a.knots(alongU:true), right=b.knots(alongU:true)
            let sizeA=1-left[n-1], sizeB=right[degree+1]
            let scale=point(a,n-1,0).w/point(b,0,0).w
            for j in 0..<m {
                let edge=point(a,n-1,j)
                let limit=(point(a,n-2,j)*sizeB+point(b,1,j)*(scale*sizeA))/(sizeA+sizeB)
                guard simd_length(edge-point(b,0,j)*scale)<1e-7, simd_length(edge-limit)<1e-7 else {
                    throw SketchError.invalid("Stitch needs coincident U rims with matching first derivatives and weights. Use a bridge across a gap.")
                }
            }
            for i in 0..<(n-1) { for j in 0..<m { output.append(point(a,i,j)) } }
            for i in 1..<b.columns { for j in 0..<m { output.append(point(b,i,j)*scale) } }
            knots=left.dropLast(degree+1).map { $0*0.5 } + Array(repeating:0.5,count:degree-1)
                + right.dropFirst(degree+1).map { 0.5+$0*0.5 }
        } else {
            degree=join == .curvature ? 5:3
            output=Array(repeating:.zero,count:(degree+1)*m)
            for start in [true,false] {
                let reach = start ? reach : endReach
                let c=start ? a:b
                let k=c.knots(alongU:true), d=c.degreeU
                let edge=start ? c.columns-1:0, direction=start ? -1:1
                let i=start ? 0:degree, step=start ? 1:-1
                let span=start ? 1-k[c.columns-1]:k[d+1]
                for j in 0..<m {
                    let end=point(c,edge,j), near=point(c,edge+direction,j)
                    let velocity=(end-near)*(Double(d)/span)
                    let arm=velocity*(reach/Double(degree))
                    output[i*m+j]=end
                    output[(i+step)*m+j]=end+arm
                    if degree == 5 {
                        var acceleration=H.zero
                        if d>1 {
                            let p=point(c,edge+2*direction,j)
                            let span2=start ? 1-k[c.columns-2]:k[d+2]
                            let adjacent=(near-p)*(Double(d)/span2)
                            acceleration=(velocity-adjacent)*(Double(d-1)/span)
                        }
                        output[(i+2*step)*m+j]=end+2*arm+acceleration*(reach*reach/20)
                    }
                }
            }
        }
        let points=output.map { Point($0.x,$0.y,$0.z)/$0.w }
        let result=Cage(degreeU:degree,degreeV:a.degreeV,columns:points.count/m,poles:points,
                        weights:output.map(\.w),knotsU:knots,knotsV:a.knotsV)
        try result.validate()
        return Self(cage:result,depth:depth,trimV:trimV)
    }
}

extension SurfaceDesign {
    /// Reflect the analytic surface normals at each vertex toward the
    /// orthographic eye. Contour the result at 0.5 for zebra stripes.
    public func zebraGrid(intervals n:Int, plan:Bool) throws -> (points:[[SIMD3<Double>]],bands:[[Double]]) {
        guard (4...96).contains(n) else {throw SketchError.invalid("Use 4–96 zebra intervals.")}
        let surface=try differentials(grid(n,n))
        let eye=plan ? Point(0,0,1) : simd_normalize(Point(0.52,-1,0.4988))
        var points=[[Point]](), bands=[[Double]]()
        for j in 0...n {
            let k=j*(n+1)
            points.append(surface[k...k+n].map(\.position))
            var row=[Double]()
            for i in 0...n {
                let r=surface[k+i].normal
                let ray=2*simd_dot(eye,r)*r-eye
                row.append(0.5+0.5*sin(24*ray.x+11*ray.z))
            }
            bands.append(row)
        }
        return (points,bands)
    }
}

extension SurfaceDesign {
    public enum Edge:String, Codable, CaseIterable, Sendable {
        case uStart,uEnd,vStart,vEnd
    }

    /// Continue the terminal polynomial span, then return to a 0...1 domain.
    /// In the de Boor triangle the diagonal point of row r is the blossom with
    /// r copies of the new endpoint. These are the new clamped controls.
    /// Work in homogeneous space, reversing the axis to extend a start rim.
    public func extending(_ edge:Edge, fraction:Double) throws -> Self {
        var c=try requireCage()
        let u=edge == .uStart || edge == .uEnd
        let start=edge == .uStart || edge == .vStart
        let trim=u ? trimU:trimV
        guard (0.001...1).contains(fraction), start ? trim.x==0 : trim.y==1 else {
            throw SketchError.invalid("Use an untrimmed edge and 0.001–1 of its adjacent knot span.")
        }
        let n=u ? c.columns:c.rows, lines=u ? c.rows:c.columns
        let degree=u ? c.degreeU:c.degreeV
        let knots=c.knots(alongU:u)
        func radius(_ index:Int) -> Double {
            start ? knots[knots.count-1-index] : 1-knots[index]
        }
        let extra=fraction*radius(n-1)
        let base=n-degree-1
        for line in 0..<lines {
            func index(_ i:Int) -> Int {
                let station=start ? n-1-i:i
                return u ? station*lines+line : line*n+station
            }
            var row=(base..<n).map { i -> SIMD4<Double> in
                let k=index(i)
                return SIMD4(c.poles[k],1)*(c.weights?[k] ?? 1)
            }
            for r in 1...degree {
                for j in stride(from:degree,through:r,by:-1) {
                    let t=extra/radius(base+j)
                    row[j] += (row[j]-row[j-1])*t
                }
                let a=row[r], k=index(base+r)
                guard (0.0001...10000).contains(a.w) else {
                    throw SketchError.invalid("This extension exceeds the positive weight range. Reduce the fraction.")
                }
                c.poles[k]=Point(a.x,a.y,a.z)/a.w
                c.weights?[k]=a.w
            }
        }
        func normalize(_ t:Double) -> Double {
            (t+(start ? extra:0))/(1+extra)
        }
        let next=knots.map { $0==0 || $0==1 ? $0:normalize($0) }
        let visible=start ? SIMD2(0,normalize(trim.y)):SIMD2(normalize(trim.x),1)
        var result=self
        if u {c.knotsU=next; result.trimU=visible}
        else {c.knotsV=next; result.trimV=visible}
        result.cage=c
        if var region = self.region {
            let axis = u ? 0 : 1
            region.keepUV[axis] = normalize(region.keepUV[axis])
            result.region = region
        }
        try result.validate()
        return result
    }
}

// MARK: - Bounded normal-curvature fairing (MOD-141)

extension SurfaceDesign {
    public enum FairDirection: String, CaseIterable, Codable, Sendable { case both, U, V }

    public struct Fairing: Codable, Equatable, Sendable {
        public var hold: Continuity
        public var direction: FairDirection
        public var iterations: Int
        public var maxDeviationMM: Double

        public init(hold: Continuity = .G0, direction: FairDirection = .both,
                    iterations: Int = 8, maxDeviationMM: Double = 0.5) {
            self.hold = hold
            self.direction = direction
            self.iterations = iterations
            self.maxDeviationMM = maxDeviationMM
        }
    }

    public struct FairingReport: Encodable, Sendable {
        public let beforeRMSPerMM, afterRMSPerMM: Double
        public let sampledDeviationMM, maxPoleMoveMM: Double
        public let movedPoles, lockedPoles, acceptedSteps, samples: Int
    }

    public struct FairingResult: Sendable {
        public let design: SurfaceDesign
        public let report: FairingReport
    }

    /// B-spline basis jet (B, B', B'') inside each span. Avoid evaluating
    /// exactly on a knot where the two curvature limits can differ.
    private struct FairStation {
        let t: Double
        let first: Int
        let basis: [Point]

        static func stations(_ knots: [Double], degree: Int) -> [Self] {
            var stations = [Self]()
            for span in degree..<(knots.count - degree - 1) where knots[span+1] > knots[span] {
                for fraction in [1.0/6, 0.5, 5.0/6] {
                    let t = knots[span] + (knots[span+1]-knots[span])*fraction
                    var values = [Point(1,0,0)]
                    for order in 1...degree {
                        var next = Array(repeating: Point.zero, count: order+1)
                        for (j, value) in values.enumerated() {
                            let k = span - order + 1 + j
                            let inv = 1 / (knots[k+order] - knots[k])
                            let rising = (t-knots[k])*inv
                            let jet = value*rising + Point(0,value.x,2*value.y)*inv
                            next[j] += value - jet
                            next[j+1] += jet
                        }
                        values = next
                    }
                    stations.append(.init(t: t, first: span-degree, basis: values))
                }
            }
            return stations
        }
    }

    private struct Influence {
        let pole: Int
        let du, dv, duu, dvv: Double

        // Weights and knots stay fixed, so the rational basis derivatives
        // can be cached across all optimization passes.
        static func active(_ u: FairStation, _ v: FairStation, _ cage: Cage, _ locked: [Bool]) -> [Self] {
            var terms = [(Int, Double, SIMD4<Double>)]()
            var w = 0.0, dw = SIMD4<Double>.zero
            for (i,a) in u.basis.enumerated() {
                for (j,b) in v.basis.enumerated() {
                    let index = (i + u.first)*cage.rows + j + v.first
                    let weight = cage.weights?[index] ?? 1
                    let value = a.x*b.x*weight
                    let d = SIMD4(a.y*b.x,a.x*b.y,a.z*b.x,a.x*b.z)*weight
                    w += value
                    dw += d
                    if !locked[index] { terms.append((index,value,d)) }
                }
            }
            return terms.map { index, value, d in
                let q = (d - dw*(value/w))/w
                return Self(pole: index, du: q.x, dv: q.y,
                            duu: q.z - 2*q.x*dw.x/w, dvv: q.w - 2*q.y*dw.y/w)
            }
        }
    }

    // Sum of squared changes of normal curvature on adjacent isoparametric
    // stations. Derivatives with respect to the sampled curvatures omit a
    // constant factor of two, which cancels when the descent is normalized.
    private struct Bending {
        var differences: [SIMD2<Double>]
        let rms: Double

        init(_ samples: [Sample], stride: Int, direction: FairDirection) {
            let curvature = samples.map { p in
                SIMD2(simd_dot(p.normal,p.uu)/simd_length_squared(p.u),
                      simd_dot(p.normal,p.vv)/simd_length_squared(p.v))
            }
            var energy = 0.0, count = 0
            var d = Array(repeating: SIMD2<Double>.zero, count: samples.count)
            for i in samples.indices {
                func add(_ j: Int, _ axis: Int) {
                    let delta = curvature[i][axis] - curvature[j][axis]
                    energy += delta*delta
                    d[i][axis] += delta
                    d[j][axis] -= delta
                    count += 1
                }
                if direction != .V && i % stride != 0 { add(i-1,0) }
                if direction != .U && i >= stride { add(i-stride,1) }
            }
            differences = d
            rms = sqrt(energy/Double(count))
        }

        func gradient(_ samples: [Sample], _ basis: [[Influence]], count: Int) -> [Point] {
            var g = Array(repeating: Point.zero, count: count)
            for (i,p) in samples.enumerated() where !basis[i].isEmpty {
                // Differentiate k = n·Suu / |Su|² (and similarly kV).
                // The dual tangent frame accounts for the changing normal.
                let cross = simd_cross(p.u,p.v)
                let n = p.normal, scale = simd_length(cross)
                let eu = simd_length_squared(p.u), ev = simd_length_squared(p.v)
                let a = differences[i].x/eu, b = differences[i].y/ev
                let h = p.uu*a + p.vv*b
                let uNormal = simd_dot(h,simd_cross(p.v,n))/scale
                let vNormal = simd_dot(h,simd_cross(n,p.u))/scale
                let gu = n*uNormal + p.u*(2*a*simd_dot(n,p.uu)/eu)
                let gv = n*vNormal + p.v*(2*b*simd_dot(n,p.vv)/ev)
                for s in basis[i] {
                    g[s.pole] += n*(s.duu*a+s.dvv*b) - gu*s.du - gv*s.dv
                }
            }
            return g
        }
    }

    /// Only the original support poles move. With positive unchanged weights,
    /// every displacement at fixed UV is a convex combination of pole moves.
    /// This bounds the entire front surface, not its normal-offset underside.
    public func faired(_ settings: Fairing, driven: [ModelInputError.Field] = []) throws -> FairingResult {
        let net = try requireCage()
        guard sew == nil, region == nil, trimU == [0,1], trimV == [0,1] else {
            throw SketchError.invalid("Fair an untrimmed NURBS surface before trimming or sewing its rims.")
        }
        guard (1...32).contains(settings.iterations), (0.001...1000).contains(settings.maxDeviationMM) else {
            throw SketchError.invalid("Use 1–32 fairing passes and a deviation limit of 0.001–1000 mm.")
        }
        func bands(_ edge: Edge) -> Int {
            func count(_ c: Continuity) -> Int {
                switch c { case .G0: 1; case .G1: 2; case .G2: 3 }
            }
            let linked = matches.first { $0.edge == edge }?.continuity ?? .G0
            return max(count(settings.hold),count(linked))
        }
        let u0 = bands(.uStart), u1 = net.columns - bands(.uEnd)
        let v0 = bands(.vStart), v1 = net.rows - bands(.vEnd)
        guard u0 < u1, v0 < v1 else {
            throw SketchError.invalid("No free poles. Insert a knot or reduce the rim hold. Linked edges keep their requested continuity.")
        }
        // A Shape Study can drive a single coordinate without locking the
        // other two. Exclude those components before normalizing the step.
        var movable = Array(repeating: Point(repeating: 1), count: net.poles.count)
        for field in driven {
            guard case .stationCoordinate(let station,let axis) = field else { continue }
            guard (1...net.poles.count).contains(station), (0...2).contains(axis) else {
                throw SketchError.invalid("Restore the driven cage or detach its dimension links in Shape Study.")
            }
            movable[station-1][axis] = 0
        }
        let locked = net.poles.indices.map {
            movable[$0] == .zero || !(u0..<u1).contains($0/net.rows) || !(v0..<v1).contains($0%net.rows)
        }
        guard locked.contains(false) else {
            throw SketchError.invalid("Shape Study drives every free pole. Detach one dimension before fairing.")
        }
        let us = FairStation.stations(net.knots(alongU:true), degree:net.degreeU)
        let vs = FairStation.stations(net.knots(alongU:false), degree:net.degreeV)
        let uv = vs.flatMap { v in us.map { u in SIMD2(u.t,v.t) } }
        let baseline = try differentials(uv)
        let basis = try vs.flatMap { v in
            try Task.checkCancellation()
            return us.map { u in Influence.active(u,v,net,locked) }
        }
        var samples = baseline
        var bend = Bending(samples,stride:us.count,direction:settings.direction)
        let initial = bend.rms, limit = settings.maxDeviationMM
        var best = self, poles = net.poles, step = limit, passes = 0
        for _ in 0..<settings.iterations where bend.rms > 1e-12 {
            try Task.checkCancellation()
            var g = bend.gradient(samples,basis,count:poles.count)
            for i in g.indices { g[i] *= movable[i] }
            let longest = g.reduce(0.0) { max($0,simd_length($1)) }
            guard longest > 0 && longest.isFinite else { break }
            var accepted = false
            while step > 1e-8 {
                var trial = net
                for i in poles.indices where !locked[i] {
                    let move = (poles[i]-net.poles[i]) - g[i]*(step/longest)
                    trial.poles[i] += move / max(1,simd_length(move)/limit)
                }
                var candidate = self
                candidate.cage = trial
                if let proposed = try? candidate.differentials(uv),
                   zip(baseline,proposed).allSatisfy({ simd_dot($0.normal,$1.normal) > 0 }) {
                    let score = Bending(proposed,stride:us.count,direction:settings.direction)
                    if score.rms < bend.rms {
                        best = candidate
                        poles = trial.poles
                        samples = proposed
                        bend = score
                        passes += 1
                        step = min(limit,step * 1.5)
                        accepted = true
                        break
                    }
                }
                step *= 0.5
            }
            if !accepted { break }
        }
        let moves = zip(poles,net.poles).map { simd_distance($0,$1) }
        let deviation = zip(samples,baseline).map { simd_distance($0.position,$1.position) }.max() ?? 0
        let report = FairingReport(beforeRMSPerMM:initial, afterRMSPerMM:bend.rms,
            sampledDeviationMM:deviation, maxPoleMoveMM:moves.max() ?? 0,
            movedPoles:moves.filter { $0 > 0 }.count, lockedPoles:locked.filter { $0 }.count,
            acceptedSteps:passes, samples:samples.count)
        return FairingResult(design:best, report:report)
    }

    public func fairingPreview(_ settings: Fairing, driven: [ModelInputError.Field] = []) async throws -> FairingResult {
        let worker = Task.detached(priority:.userInitiated) { try faired(settings, driven:driven) }
        return try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
    }
}
