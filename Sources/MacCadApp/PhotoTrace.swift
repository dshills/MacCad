import CoreGraphics
import Foundation
import MacCadCore
import MacCadSketch
import simd

/// MOD-130. Work from the calibrated source image, independently of viewport resolution
/// or display opacity. The original image remains available for refitting and comparison.
enum PhotoTrace {
    struct Options: Equatable, Sendable {
        var threshold: Double? = nil
        var dark = true
        var minimumAreaMM2 = 1.0
        var toleranceMM = 0.3
        var smooth = false
        var minimumPixel: Point2? = nil
        var maximumPixel: Point2? = nil
    }

    struct Loop: Codable, Sendable {
        var index: Int
        let kind: String
        let hole: Bool
        let areaMM2: Double
        let center: Point2
        let radiusMM: Double?
        let sizeMM: Point2
        let angleDegrees: Double
        let points: [Point2]
        let errorMM: Double
        let segments: [Span]

        var arcCount: Int { kind == "roundedRectangle" ? 4 : segments.filter { $0.curve.kind == .arc }.count }
        var splineCount: Int { segments.filter { $0.curve.kind == .spline }.count }
    }

    enum Span: Sendable, Codable {
        case line(Point2, Point2)
        case arc(Point2, Double, Double, Double)
        case cubic(Point2, Point2, Point2, Point2)

        var curve: Curve {
            switch self {
            case let .line(a, b): .line(a, b)
            case let .arc(c, r, a, s): .arc(center: c, radius: r, startAngle: a, sweep: s)
            case let .cubic(a, b, c, d): .spline(start: a, control1: b, control2: c, end: d)
            }
        }
    }

    static func detect(_ reference: PhotoReference, options: Options = .init()) throws -> [Loop] {
        let mapping = try reference.mapping()
        let fits = try detect(reference.image.cgImage(), options: options, map: mapping.millimeters)
        // A fitted arc can extend past a perspective horizon even when its source pixels don't.
        // Keep the same projection bounds as the UI and exported registration overlay.
        var safe: [Loop] = []
        for var fit in fits where fit.points.allSatisfy({ point in
            let pixel = mapping.pixel(point)
            return abs(pixel.x) < 1e8 && abs(pixel.y) < 1e8
        }) {
            fit.index = safe.count
            safe.append(fit)
        }
        return safe
    }

    static func detect(_ image: CGImage, options: Options, map: (Point2) -> Point2) throws -> [Loop] {
        let extent = Point2(Double(image.width), Double(image.height))
        let a = options.minimumPixel ?? .zero, b = options.maximumPixel ?? extent
        guard (0...1).contains(options.threshold ?? 0), options.minimumAreaMM2.isFinite, options.minimumAreaMM2 >= 0,
              (0.001...1000).contains(options.toleranceMM), a.x >= 0, a.y >= 0, b.x <= extent.x, b.y <= extent.y,
              b.x - a.x >= 4, b.y - a.y >= 4 else {
            throw SketchError.invalid("Trace needs a valid crop, a threshold from 0 to 1, nonnegative area and a tolerance of 0.001 to 1000 mm.")
        }
        let origin = Point2(floor(a.x), floor(a.y)), size = Point2(ceil(b.x), ceil(b.y)) - origin
        let scale = min(1, 1600 / max(size.x, size.y))
        let w = Int(ceil(size.x * scale)), h = Int(ceil(size.y * scale))
        let spacing = size / Point2(Double(w), Double(h))
        let bounds = CGRect(x: origin.x, y: origin.y, width: size.x, height: size.y)
        guard let crop = image.cropping(to: bounds),
              let raster = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let storage = raster.data else { throw SketchError.invalid("Could not read the photo for tracing.") }
        let box = CGRect(x: 0, y: 0, width: w, height: h)
        raster.setFillColor(gray: 1, alpha: 1)
        raster.fill(box)
        raster.interpolationQuality = .high
        raster.draw(crop, in: box)
        let bytes = withExtendedLifetime(raster) {
            Array(UnsafeBufferPointer(start: storage.assumingMemoryBound(to: UInt8.self), count: w * h))
        }
        let threshold = options.threshold.map { Int(($0 * 255).rounded()) } ?? automaticThreshold(bytes)
        let outlines = try boundaries(bytes, w: w, h: h, threshold: threshold, dark: options.dark)
        var candidates: [(area: Double, hole: Bool, points: [Point2])] = []
        for path in outlines {
            try Task.checkCancellation()
            let points = path.map { map(origin + $0 * spacing) }
            guard points.allSatisfy({ SketchCoordinateSpace.datum.contains($0) }) else { continue }
            let area = signedArea(points)
            guard abs(area) >= options.minimumAreaMM2, abs(area) > 1e-6 else { continue }
            candidates.append((abs(area), signedArea(path) < 0, points))
        }
        // Stable ordering also makes repeated preview/commit requests address the same contour.
        let sorted = candidates.sorted {
            // Keep scan order for equally sized holes even if the world origin
            // shifts and floating point roundoff changes the last few bits.
            ($0.area * 1e8).rounded() > ($1.area * 1e8).rounded()
        }
        var loops: [Loop] = []
        for item in sorted.prefix(64) {
            try Task.checkCancellation()
            if let fit = fit(item.points, area: item.area, hole: item.hole, options: options, index: loops.count) {
                loops.append(fit)
            }
        }
        return loops
    }

    /// Otsu's between-class variance. Use the midpoint of a flat maximum so both
    /// polarities can use the same threshold on scans with two distinct tones.
    private static func automaticThreshold(_ bytes: [UInt8]) -> Int {
        var histogram = [Int](repeating: 0, count: 256)
        for v in bytes { histogram[Int(v)] += 1 }
        let total = histogram.indices.reduce(0) { $0 + histogram[$1] * $1 }
        var count = 0, sum = 0, best = 0.0, first = 0, last = 255
        for i in histogram.indices {
            count += histogram[i]
            sum += i * histogram[i]
            guard count > 0 && count < bytes.count else { continue }
            let delta = Double(sum) / Double(count) - Double(total - sum) / Double(bytes.count - count)
            let score = Double(count) * Double(bytes.count - count) * delta * delta
            if score > best { best = score; first = i }
            if score == best { last = i }
        }
        return (first + last) / 2
    }

    /// Directed pixel boundaries. Keep foreground on the right at diagonal contacts.
    /// A loop clipped by the image/crop edge is incomplete, not a measured outline.
    private static func boundaries(_ bytes: [UInt8], w: Int, h: Int, threshold: Int, dark: Bool) throws -> [[Point2]] {
        let stride = w + 1, steps = [1, stride, -1, -stride]
        var edges = [UInt8](repeating: 0, count: stride * (h + 1))
        let mask = bytes.map { (Int($0) <= threshold) == dark }
        var ink = mask
        // Suppress isolated scan noise without progressively rounding corners. Only
        // replace a pixel when at least seven of its eight neighbours disagree.
        if w >= 3 && h >= 3 {
            for y in 1..<(h - 1) {
                if y % 32 == 0 { try Task.checkCancellation() }
                for i in (y*w + 1)..<((y+1)*w - 1) {
                    let v = mask[i]
                    if mask[i-1] == v && mask[i+1] == v { continue }
                    var matches = 0
                    for k in (i-1)...(i+1) {
                        if mask[k-w] == v { matches += 1 }
                        if mask[k+w] == v { matches += 1 }
                        if mask[k] == v { matches += 1 }
                    }
                    if matches <= 2 { ink[i] = !v }
                }
            }
        }
        for y in 0..<h {
            if y % 32 == 0 { try Task.checkCancellation() }
            for x in 0..<w {
                let i = y * w + x
                guard ink[i] else { continue }
                let v = y * stride + x
                if y == 0 || !ink[i - w] { edges[v] |= 1 }
                if x == w - 1 || !ink[i + 1] { edges[v + 1] |= 2 }
                if y == h - 1 || !ink[i + w] { edges[v + stride + 1] |= 4 }
                if x == 0 || !ink[i - 1] { edges[v + stride] |= 8 }
            }
        }
        var paths: [[Point2]] = [], work = 0
        for start in edges.indices {
            while edges[start] != 0 {
                var v = start, direction = edges[start].trailingZeroBitCount
                var path: [Point2] = [], clipped = false
                repeat {
                    edges[v] &= ~(1 << direction)
                    let x = v % stride, y = v / stride
                    if x == 0 || y == 0 || x == w || y == h { clipped = true }
                    if !clipped { path.append(Point2(Double(x), Double(y))) }
                    v += steps[direction]
                    work += 1
                    if work % 4096 == 0 { try Task.checkCancellation() }
                    guard work < 1_500_000 else {
                        throw SketchError.invalid("Too many fine edges. Crop a smaller area or use a stronger contrast threshold.")
                    }
                    if v == start { break }
                    let right = (direction + 1) % 4
                    if edges[v] & (1 << right) != 0 { direction = right }
                    else if edges[v] & (1 << direction) == 0 { direction = (direction + 3) % 4 }
                } while true
                if !clipped && path.count >= 8 { paths.append(path) }
            }
        }
        return paths
    }

    private static func signedArea(_ points: [Point2]) -> Double {
        let origin = points[0]
        var sum = 0.0, last = Point2.zero
        for point in points {
            let p = point - origin
            sum += last.x * p.y - last.y * p.x
            last = p
        }
        return sum / 2
    }

    private static func fit(_ points: [Point2], area: Double, hole: Bool, options: Options, index: Int) -> Loop? {
        let low = points.reduce(points[0], simd_min), high = points.reduce(points[0], simd_max)
        let size = high - low, center = (high + low) / 2
        let radius = sqrt(area / .pi), tolerance = options.toleranceMM
        if points.count >= 16, abs(size.x - size.y) <= 2 * tolerance {
            let error = points.reduce(0.0) { max($0, abs(simd_distance(center, $1) - radius)) }
            if error <= min(tolerance, radius * 0.13) {
                let circle = Curve.circle(center: center, radius: radius)
                return Loop(index:index, kind:"circle", hole:hole, areaMM2:area, center:center,
                            radiusMM:radius, sizeMM:Point2(repeating:2 * radius), angleDegrees:0,
                            points:Array(circle.points.dropLast()), errorMM:error, segments:[])
            }
        }
        if let box = rectangle(points, angle:0, area:area, hole:hole, index:index, tolerance:tolerance) { return box }
        // Split at two far-apart vertices before simplifying. This removes dependence
        // on the scan starting halfway along a straight edge.
        let first = points.indices.max { simd_distance_squared(center,points[$0]) < simd_distance_squared(center,points[$1]) }!
        var ordered = Array(points[first...]) + Array(points[..<first])
        let middle = ordered.indices.max { simd_distance_squared(ordered[0],ordered[$0]) < simd_distance_squared(ordered[0],ordered[$1]) }!
        ordered.append(ordered[0])
        let pivots = simplify(ordered, split:middle, tolerance:tolerance)
        guard pivots.count >= 4 else { return nil }
        let vectors = zip(pivots,pivots.dropFirst()).map { ordered[$1] - ordered[$0] }
        if let i = vectors.indices.max(by: { simd_length_squared(vectors[$0]) < simd_length_squared(vectors[$1]) }) {
            // Fit the middle of the longest edge by orthogonal regression. Endpoints
            // alone are biased by the staircase at a rotated edge or rounded corner.
            let start = pivots[i], end = pivots[i+1], trim = (end-start)/5
            let line = ordered[(start+trim)...(end-trim)]
            let mean = line.reduce(Point2.zero, +) / Double(line.count)
            var xx = 0.0, xy = 0.0, yy = 0.0
            for p in line {
                let d = p-mean
                xx += d.x*d.x; xy += d.x*d.y; yy += d.y*d.y
            }
            let angle = (0.5 * atan2(2*xy,xx-yy)).remainder(dividingBy:.pi / 2)
            if abs(angle) > 1e-6, let box = rectangle(points,angle:angle,area:area,hole:hole,index:index,tolerance:tolerance) {
                return box
            }
        }
        var spans: [Span] = [], i = 0, error = 0.0
        let count = pivots.count - 1
        while i < count {
            let a = ordered[pivots[i]], b = ordered[pivots[i + 1]]
            var stop = i + 1, span = Span.line(a, b)
            // Fit runs by true point-to-arc deviation, not just control vertices.
            if count - i >= 3 {
                for j in stride(from:min(i + 14,count), through:i + 3, by:-1) {
                    let mid = ordered[pivots[(i + j) / 2]], end = ordered[pivots[j]]
                    guard let arc = try? Curve.through(a,mid,end),
                          case let .arc(c,r,angle,sweep) = arc, abs(sweep) <= .pi * 1.2,
                          abs(sweep) > 0.2, arc.isValid(in:.datum),
                          ordered[pivots[i]...pivots[j]].allSatisfy({ arc.distance(to:$0) <= tolerance }) else { continue }
                    span = .arc(c,r,angle,sweep)
                    stop = j
                    break
                }
            }
            let samples = ordered[pivots[i]...pivots[stop]]
            if options.smooth, stop == i + 1 {
                let before = ordered[pivots[(i + count - 1) % count]], after = ordered[pivots[(i + 2) % count]]
                let d = simd_distance(a,b) / 3
                let cubic = Span.cubic(a,a + simd_normalize(b - before) * d,b - simd_normalize(after - a) * d,b)
                if cubic.curve.isValid(in:.datum), samples.allSatisfy({ cubic.curve.distance(to:$0, splineDeviation:0.01) <= tolerance }) {
                    span = cubic
                }
            }
            let geometry = span.curve
            guard geometry.isValid(in:.datum) else { return nil }
            for pt in samples { error = max(error,geometry.distance(to:pt,splineDeviation:0.01)) }
            spans.append(span)
            i = stop
        }
        let preview = spans.flatMap { $0.curve.points.dropLast() }
        let smooth = spans.contains { $0.curve.kind != .line }
        return Loop(index:index, kind:smooth ? "curve" : "outline", hole:hole, areaMM2:area, center:center,
                    radiusMM:nil, sizeMM:size, angleDegrees:0, points:preview, errorMM:error, segments:spans)
    }

    private static func simplify(_ path: [Point2], split: Int, tolerance: Double) -> [Int] {
        let end = path.count - 1
        var keep = [0,split,end], stack = [(0,split),(split,end)]
        while let (a,b) = stack.popLast() {
            if b - a < 2 { continue }
            var farthest = a, deviation = tolerance
            let segment = Curve.line(path[a],path[b])
            for i in (a + 1)..<b {
                let error = segment.distance(to:path[i])
                if error > deviation { deviation = error; farthest = i }
            }
            if farthest != a {
                // Do not silently relax the tolerance for a noisy photograph.
                guard keep.count <= 192 else { return [] }
                keep.append(farthest)
                stack += [(a,farthest),(farthest,b)]
            }
        }
        return keep.sorted()
    }

    private static func rectangle(_ points:[Point2], angle:Double, area:Double, hole:Bool, index:Int,
                                  tolerance:Double) -> Loop? {
        let x = Point2(cos(angle),sin(angle)), y = Point2(-x.y,x.x)
        let p = angle == 0 ? points : points.map { Point2(simd_dot($0,x),simd_dot($0,y)) }
        let lo = p.reduce(p[0],simd_min), hi = p.reduce(p[0],simd_max)
        var mid = (lo + hi) * 0.5, half = (hi - lo) * 0.5
        let small = min(half.x, half.y), limit = min(tolerance,small * 0.12)
        guard small > 0.002, area >= 0.75 * 4 * half.x * half.y else { return nil }
        // Average the four straight sides away from corners. The bounding box of
        // a rotated scan includes a pixel staircase on all four sides.
        var sum = SIMD4<Double>.zero, count = SIMD4<Double>.zero
        for pt in p {
            let d = pt-mid
            if abs(d.y) < 0.35*half.y, abs(d.x) > half.x - limit {
                let k = d.x < 0 ? 0 : 1
                sum[k] += pt.x; count[k] += 1
            }
            if abs(d.x) < 0.35*half.x, abs(d.y) > half.y - limit {
                let k = d.y < 0 ? 2 : 3
                sum[k] += pt.y; count[k] += 1
            }
        }
        if count.min() > 2 {
            let sides = sum / count
            let a = Point2(sides[0],sides[2]), b = Point2(sides[1],sides[3])
            mid = (a+b)*0.5
            half = (b-a)*0.5
        }
        // At a rounded corner, the distance to the sharp corner along its
        // bisector is (sqrt(2)-1)*r. This bounds radius estimates from area
        // when a few pixels' width error dominates the small corner cutout.
        let deficit = max(0, 4 * half.x * half.y - area)
        var cornerSupport = SIMD4<Double>.zero
        for pt in p {
            let d = pt-mid, k = (d.x < 0 ? 0 : 1) + (d.y < 0 ? 0 : 2)
            cornerSupport[k] = max(cornerSupport[k], abs(d.x) + abs(d.y))
        }
        let support = (cornerSupport.sum() - cornerSupport.min() - cornerSupport.max()) * 0.5
        let diagonal = max(0,half.x + half.y - support) / (2 - sqrt(2))
        let estimate = sqrt(deficit / (4 - .pi))
        let inferred = abs(estimate-diagonal) < limit ? estimate : diagonal
        var radius = inferred < 2 * limit ? 0 : inferred
        if radius < 0.001 { radius = 0 }
        guard radius < small - 0.001 else { return nil }
        var error = 0.0
        for point in p {
            let q = simd_abs(point - mid) - half + Point2(repeating:radius)
            let distance = simd_length(simd_max(q,.zero)) + min(max(q.x,q.y),0) - radius
            error = max(error,abs(distance))
            if error > limit { return nil }
        }
        let c = x * mid.x + y * mid.y
        let rotation = angle < 0 ? angle + 2 * .pi : angle
        var draft = SketchDraft()
        do {
            if radius > 0 {
                try draft.positionedRoundedRectangle(anchor:c,placement:.center,width:2 * half.x,height:2 * half.y,
                                                     radius:radius,angle:rotation == 0 ? nil : rotation)
            } else {
                try draft.positionedRectangle(anchor:c,placement:.center,width:2 * half.x,height:2 * half.y,
                                              angle:rotation == 0 ? nil : rotation)
            }
        } catch { return nil }
        let preview = draft.entities.filter(\.contributesToProfile).flatMap { $0.curve.points.dropLast() }
        return Loop(index:index,kind:radius > 0 ? "roundedRectangle" : "rectangle",hole:hole,areaMM2:area,
                    center:c,radiusMM:radius > 0 ? radius : nil,sizeMM:2 * half,angleDegrees:rotation * 180 / .pi,
                    points:preview,errorMM:error,segments:[])
    }
}
