import Foundation
import MacCadCore
import MacCadSketch
import simd

/// MOD-136. Fits are measured hypotheses in the active component's millimeter
/// coordinates. Only recipes supported by the observed geometry can be replayed.
enum ScanRecognition {
    typealias Point = SIMD3<Double>

    struct Bore: Codable, Sendable {
        let centerMM: Point
        let radiusMM: Double
    }

    struct Candidate: Codable, Sendable {
        var index = 0
        let kind: String
        let summary: String
        let centerMM: Point
        let axis: Point
        var radiusMM: Double?
        let rmsMM: Double
        let peakMM: Double
        let support: Int
        var canCreate = false
        var depthMM: Double?
        var sizeMM: Point?
        var holes: [Bore]?
        var surface: SurfaceDesign?
    }

    struct Report: Codable, Sendable {
        let candidates: [Candidate]
        let warnings: [String]
        let sampleCount: Int
        let axis: Int

        func features(index: Int, depthMM: Double, componentID: CADID? = nil) throws -> [Feature] {
            guard let fit = candidates.first(where: { $0.index == index }), fit.canCreate,
                  SketchConstraint.linearDimensionRange.contains(depthMM), (0...2).contains(axis) else {
                throw MCPFailure("Choose a reconstructable fit and a positive depth in millimeters.")
            }
            if var surface = fit.surface {
                surface.depth = depthMM
                try surface.validate()
                return [Feature(.spatial(.surface(surface)), inputs: [], name: "Scanned surface", componentID: componentID)]
            }
            let datum: DatumPlane = [.yz, .xz, .xy][axis]
            let frame = SketchFrame(datum)
            func uv(_ p: Point) -> Point2 { Point2(simd_dot(p, frame.xDirection), simd_dot(p, frame.yDirection)) }
            var draft = SketchDraft()
            let center = uv(fit.centerMM)
            if fit.kind == "plate", let size = fit.sizeMM {
                let span = uv(size)
                if let r = fit.radiusMM {
                    try draft.positionedRoundedRectangle(anchor: center, placement: .center, width: span.x, height: span.y, radius: r)
                } else {
                    try draft.positionedRectangle(anchor: center, placement: .center, width: span.x, height: span.y)
                }
                for hole in fit.holes ?? [] {
                    try draft.positionedCircle(center: uv(hole.centerMM), radius: hole.radiusMM)
                }
            } else if fit.kind == "cylinder", let radius = fit.radiusMM {
                try draft.positionedCircle(center: center, radius: radius)
            } else {
                throw MCPFailure("Choose a plate, cylinder or fitted surface.")
            }
            // XZ's positive normal is -Y. Start at the measured high Y end there.
            let offset = simd_dot(fit.centerMM, frame.normal) - (fit.depthMM ?? 0) / 2
            let parameters = SketchParameters(frame: frame, draft: draft, planeOffset: offset)
            let sketch = Feature(.sketch(parameters), inputs: [.datum(datum)], name: "Scan profile", componentID: componentID)
            let edges = draft.entities.filter(\.contributesToProfile).map(\.id)
            let body = Feature(.extrude(.init(distance: depthMM, profileCurveIDs: edges)),
                               inputs: [.profile(sketch.id)], name: "Scanned " + fit.kind, componentID: componentID)
            return [sketch, body]
        }
    }
}

extension ScanRecognition {
    struct View {
        let axis: Int
        let low, high: Point
        let tolerance: Double
        var u: Int { (axis+1)%3 }
        var v: Int { (axis+2)%3 }
        var normal: Point { ScanModeling.Axis.allCases[axis].normal }
        var mid: Point { (low + high)/2 }
        var depth: Double { high[axis]-low[axis] }
        func project(_ p: Point) -> Point2 { Point2(p[u], p[v]) }
        func position(_ p: Point2) -> Point {
            var result = mid
            result[u] = p.x
            result[v] = p.y
            return result
        }
    }

    static func analyze(_ cloud: ScanCloud, axis: Int = 2, toleranceMM: Double = 0.1,
                        regionMinMM: Point? = nil, regionMaxMM: Point? = nil) throws -> Report {
        guard (0...2).contains(axis), (1e-6...1000).contains(toleranceMM) else {
            throw MCPFailure("Use axis X, Y or Z and fit tolerance between 0.000001 and 1000 mm.")
        }
        _ = try cloud.validated()
        let points: [Point], triangles: [SIMD3<Int>]
        if regionMinMM != nil || regionMaxMM != nil {
            guard let lo = regionMinMM, let hi = regionMaxMM, (0...2).allSatisfy({
                lo[$0].isFinite && hi[$0].isFinite && lo[$0] <= hi[$0]
            }) else { throw MCPFailure("Set both region bounds with minimum at or below maximum.") }
            let region = ScanModeling.Region(minimum: lo, maximum: hi)
            let inside = cloud.points.map(region.contains)
            points = cloud.points.enumerated().compactMap { inside[$0.offset] ? $0.element : nil }
            triangles = cloud.triangles.filter { inside[$0.x] && inside[$0.y] && inside[$0.z] }
        } else {
            points = cloud.points
            triangles = cloud.triangles
        }
        guard points.count >= 3 else { throw MCPFailure("Include at least three points in the measured region.") }
        let view = View(axis: axis, low: points.reduce(points[0], simd_min),
                        high: points.reduce(points[0], simd_max), tolerance: toleranceMM)
        var candidates = [Candidate]()
        var warnings = [String]()
        if !triangles.isEmpty {
            candidates = try plate(cloud.points, triangles: triangles, view: view)
            if !candidates.isEmpty {
                warnings.append("Plate dimensions use matching end rims. Check hidden bores and internal details independently.")
            }
        } else {
            warnings.append("No complete facets in this region. Point fits cannot establish hole connectivity.")
        }
        try Task.checkCancellation()
        let sample = stride(from: 0, to: points.count, by: max(1, (points.count+8191)/8192)).map { points[$0] }
        if let plane = try dominantPlane(sample, tolerance: toleranceMM) { candidates.append(plane) }
        let fits = try ScanModeling.primitives(cloud.points, triangles: triangles, vertices: points)
        let cylinder = try axialCylinder(points, view: view)
        if let cylinder {
            candidates.append(cylinder)
            warnings.append("A round wall alone cannot distinguish a shaft from a bore. Rebuilding it creates a solid cylinder.")
        }
        for fit in fits where fit.kind != "plane" && fit.deviation.maxAbsMM <= toleranceMM {
            if fit.kind == "cylinder", cylinder != nil { continue }
            // Two circular rims of a cylinder also lie exactly on a sphere.
            // Require agreement at the intervening faces before suggesting one.
            if fit.kind == "sphere", let r = fit.radiusMM {
                let supported = try triangles.enumerated().allSatisfy { i, t in
                    if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                    let p = (cloud.points[t.x] + cloud.points[t.y] + cloud.points[t.z])/3
                    return abs(simd_distance(p, fit.originMM) - r) <= toleranceMM
                }
                guard supported else { continue }
                if cylinder != nil {
                    warnings.append("The samples fit both a cylinder and a sphere. Measure between the ends to distinguish them.")
                }
            }
            let radius = fit.radiusMM.map { " · R \(mm($0)) mm" } ?? ""
            let angle = fit.halfAngleDegrees.map { " · \(mm($0))°" } ?? ""
            candidates.append(Candidate(kind: fit.kind, summary: fit.kind.capitalized + radius + angle,
                                        centerMM: fit.originMM, axis: fit.direction ?? .zero, radiusMM: fit.radiusMM,
                                        rmsMM: fit.deviation.rmsMM, peakMM: fit.deviation.maxAbsMM,
                                        support: fit.deviation.samples))
        }
        if let patch = try patch(points, view: view) {
            candidates.append(patch)
            warnings.append("Surface error is axial at measured points. The rectangular patch bridges unmeasured gaps.")
        }
        if sample.count < points.count {
            warnings.append("Primitive fitting uses up to 8192 samples. Check candidate support before rebuilding.")
        }
        if !candidates.contains(where: \.canCreate) {
            warnings.append("No supported solid within tolerance. Isolate one feature or change the viewing axis.")
        }
        candidates.sort { $0.canCreate && !$1.canCreate }
        for i in candidates.indices { candidates[i].index = i+1 }
        return Report(candidates: candidates, warnings: warnings, sampleCount: points.count, axis: axis)
    }

    static func mm(_ value: Double) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...4)))
    }

    // Bounded, reproducible consensus search followed by least-squares refinement.
    private static func dominantPlane(_ points: [Point], tolerance: Double) throws -> Candidate? {
        var state: UInt64 = 39873
        func next() -> Point {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return points[Int((state >> 32) % UInt64(points.count))]
        }
        var best = [Point]()
        for i in 0..<64 {
            try Task.checkCancellation()
            let a = i == 0 ? points[0] : next()
            let b = i == 0 ? points[1] : next()
            let c = i == 0 ? points[2] : next()
            let cross = simd_cross(b-a, c-a)
            guard simd_length(cross) > 1e-10 else { continue }
            let n = simd_normalize(cross)
            let support = points.filter { abs(simd_dot($0-a, n)) <= tolerance }
            if support.count > best.count { best = support }
            if best.count == points.count { break }
        }
        guard best.count >= max(min(6, points.count), points.count / 4) else { return nil }
        let center = best.reduce(.zero, +) / Double(best.count)
        var n = ScanModeling.leastAxis(best)
        let major = (0...2).max { abs(n[$0]) < abs(n[$1]) }!
        if n[major] < 0 { n = -n }
        let errors = best.map { simd_dot($0-center, n) }.filter { abs($0) <= tolerance }
        guard errors.count >= max(min(6, points.count), points.count / 4) else { return nil }
        let d = ScanModeling.Deviation(errors)
        return Candidate(kind: "plane", summary: "Plane · \(d.samples) inliers", centerMM: center, axis: n,
                         rmsMM: d.rmsMM, peakMM: d.maxAbsMM, support: d.samples)
    }

    struct Circle {
        let center: Point2
        let radius: Double
        let deviation: ScanModeling.Deviation

        init?(_ points: [Point2], tolerance: Double) {
            guard points.count >= 8 else { return nil }
            let mid = points.reduce(.zero, +)/Double(points.count)
            let span = points.reduce(0.0) { max($0, simd_distance($1, mid)) }
            guard span > tolerance else { return nil }
            var fit = ScanModeling.Fit(3)
            for point in points {
                let p = (point-mid)/span
                fit.add([2*p.x, 2*p.y, 1], simd_length_squared(p))
            }
            guard let x = fit.solve() else { return nil }
            let c = Point2(x[0], x[1])
            let r = sqrt(max(0, x[2] + simd_length_squared(c))) * span
            guard r > tolerance, r <= 100000 else { return nil }
            let location = mid+c*span
            let errors = points.map { simd_distance($0, location)-r }
            let stats = ScanModeling.Deviation(errors)
            guard stats.maxAbsMM <= tolerance else { return nil }
            // A short arc, two opposed lines or a few repeated points do not prove a circle.
            let angles = points.map { atan2($0.y-location.y, $0.x-location.x) }.sorted()
            let maxGap = Double.pi * 0.34
            guard angles[0]+2*Double.pi-angles.last! <= maxGap,
                  !zip(angles, angles.dropFirst()).contains(where: { $1-$0 > maxGap }) else { return nil }
            center = location
            radius = r
            deviation = stats
        }
    }

    private static func axialCylinder(_ points: [Point], view: View) throws -> Candidate? {
        guard view.depth > view.tolerance * 2 else { return nil }
        let sample = stride(from: 0, to: points.count, by: max(1, (points.count+8191)/8192)).map { view.project(points[$0]) }
        guard let circle = Circle(sample, tolerance: view.tolerance) else { return nil }
        var errors = [Double]()
        for (i,p) in points.enumerated() {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            let error = simd_distance(view.project(p), circle.center) - circle.radius
            guard abs(error) <= view.tolerance else { return nil }
            errors.append(error)
        }
        let d = ScanModeling.Deviation(errors)
        let canCreate = [view.low[view.axis], view.high[view.axis]].allSatisfy { z in
            let rim = points.filter { abs($0[view.axis] - z) <= view.tolerance }
            return Circle(rim.map(view.project), tolerance: view.tolerance) != nil
        }
        return Candidate(kind: "cylinder", summary: "Cylinder · Ø\(mm(2*circle.radius)) × \(mm(view.depth)) mm",
                         centerMM: view.position(circle.center), axis: view.normal, radiusMM: circle.radius,
                         rmsMM: d.rmsMM, peakMM: d.maxAbsMM, support: d.samples, canCreate: canCreate, depthMM: view.depth)
    }

    /// Fit the actual sample coordinates, including irregularly spaced points. Refuse
    /// stacks of incompatible skins by checking the residual on *every* input point.
    private static func patch(_ points: [Point], view: View) throws -> Candidate? {
        let size = view.project(view.high-view.low)
        guard points.count >= 16, size.min() >= 0.05, size.max() <= 10000 else { return nil }
        let base = view.mid[view.axis]
        func basis(_ t: Double) -> [Double] {
            let r = 1-t
            return [r*r*r, 3*r*r*t, 3*r*t*t, t*t*t]
        }
        func uv(_ p: Point) -> Point2 { view.project(p-view.low)/size }
        func row(_ point: Point2) -> [Double] {
            let v = basis(point.y)
            return basis(point.x).flatMap { a in v.map { a*$0 } }
        }
        var fit = ScanModeling.Fit(16), occupied = Set<Int>()
        let strideSize = max(1, (points.count+8191)/8192)
        for i in stride(from: 0, to: points.count, by: strideSize) {
            if i.isMultiple(of: 512) { try Task.checkCancellation() }
            let q = uv(points[i])
            occupied.insert(min(3, Int(4*q.x)) + 4*min(3, Int(4*q.y)))
            fit.add(row(q), points[i][view.axis]-base)
        }
        guard occupied.count >= 14, let heights = fit.solve() else { return nil }
        var origin = view.low
        origin[view.axis] = base
        let design = SurfaceDesign(origin: origin, axisU: ScanModeling.Axis.allCases[view.u].normal,
                                   axisV: ScanModeling.Axis.allCases[view.v].normal,
                                   width: size.x, height: size.y, depth: 3, patches: [.init(heights: heights)])
        guard (try? design.validate()) != nil else { return nil }
        var squares = 0.0, peak = 0.0
        for (i,p) in points.enumerated() {
            if i.isMultiple(of: 512) { try Task.checkCancellation() }
            let z = zip(row(uv(p)), heights).reduce(base) { $0 + $1.0 * $1.1 }
            let error = abs(z-p[view.axis])
            guard error <= view.tolerance else { return nil }
            squares += error*error
            peak = max(peak,error)
        }
        return Candidate(kind: "surface", summary: "Bicubic surface · \(mm(size.x)) × \(mm(size.y)) mm",
                         centerMM: view.mid, axis: view.normal, rmsMM: sqrt(squares/Double(points.count)),
                         peakMM: peak, support: points.count, canCreate: true, surface: design)
    }
}
