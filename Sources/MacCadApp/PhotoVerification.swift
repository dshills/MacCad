import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MacCadCore
import MacCadSketch
import UniformTypeIdentifiers
import simd

/// MOD-134. Compare silhouettes on a uniform physical grid. Occluded edges
/// disappear in the union of projected triangles, while through holes remain.
struct PhotoVerification: Sendable {
    struct Summary: Encodable, Sendable {
        let stepMM, overlapFraction, extraMM2, missingMM2: Double
        let maximumEdgeErrorMM, rmsEdgeErrorMM: Double
    }
    struct Stroke: Sendable {
        let a, b: Point2
        let deviation: Double
    }
    struct Difference: Sendable {
        let start: Point2
        let width: Double
        let extra: Bool
    }
    let summary: Summary
    let strokes: [Stroke]
    let low, high: Point2
    let differences: [Difference]

    private struct Grid {
        let w, h: Int
        let low: Point2
        let step: Double
        init(low: Point2, high: Point2, resolution: Int) throws {
            let span = high - low
            guard (128...2400).contains(resolution), span.x.isFinite, span.y.isFinite,
                  span.min() > 0, span.max() < 1e7 else {
                throw SketchError.invalid("Use a finite, nonempty projection at 128 to 2400 samples.")
            }
            step = span.max() / Double(resolution)
            self.low = low - Point2(repeating: step * 2)
            w = Int(ceil(span.x / step)) + 4
            h = Int(ceil(span.y / step)) + 4
        }

        func mask(_ paint: (CGContext) throws -> Void) throws -> [UInt8] {
            guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                    bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0), let bytes = c.data else {
                throw SketchError.invalid("Could not allocate the comparison grid.")
            }
            c.setShouldAntialias(false)
            c.setFillColor(gray: 1, alpha: 1)
            c.scaleBy(x: 1 / step, y: 1 / step)
            c.translateBy(x: -low.x, y: -low.y)
            try paint(c)
            c.flush()
            return withExtendedLifetime(c) {
                Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: w*h))
            }
        }

        func edge(_ m: [UInt8], _ i: Int) -> Bool {
            m[i] != 0 && (m[i-1] == 0 || m[i+1] == 0 || m[i-w] == 0 || m[i+w] == 0)
        }

        // Exact Euclidean distances on the sampled grid. First find the nearest
        // edge within each row. In each column take the lower envelope of
        // parabolas f(y) = (y - row)² + horizontalDistance[row]². A row boundary
        // must never connect opposite sides of the image.
        func distances(_ m: [UInt8]) throws -> [Float] {
            var d = [Float](repeating: .infinity, count: m.count)
            var found = false
            for y in 1..<(h-1) {
                let row = y*w
                var left = -1
                for x in 1..<(w-1) {
                    let i = row+x
                    if edge(m,i) { left = x; found = true }
                    if left >= 0 { d[i] = Float(x-left) }
                }
                var right = w
                for x in (1..<(w-1)).reversed() {
                    let i = row+x
                    if d[i] == 0 { right = x }
                    if right < w { d[i] = min(d[i],Float(right-x)) }
                }
            }
            guard found else { throw SketchError.invalid("A profile is too small at this scale. Increase resolution or check alignment.") }
            var rows = [Int](repeating: 0, count: h)
            var starts = [Double](repeating: 0, count: h)
            var squared = [Double](repeating: 0, count: h)
            for x in 1..<(w-1) {
                if x % 64 == 0 { try Task.checkCancellation() }
                var n = 0
                for y in 1..<(h-1) {
                    let dx = Double(d[y*w+x])
                    guard dx.isFinite else { continue }
                    squared[y] = dx*dx
                    var start = -Double.infinity
                    while n > 0 {
                        let r = rows[n-1]
                        start = (squared[y] - squared[r] + Double(y*y-r*r)) / Double(2*(y-r))
                        if start > starts[n-1] { break }
                        n -= 1
                    }
                    rows[n] = y
                    starts[n] = start
                    n += 1
                }
                var index = 0
                for y in 1..<(h-1) {
                    while index+1 < n && starts[index+1] <= Double(y) { index += 1 }
                    let r = rows[index], dy = y-r
                    d[y*w+x] = Float(sqrt(squared[r] + Double(dy*dy)))
                }
            }
            return d
        }
    }

    static func compare(reference: PhotoReference, loops: [PhotoTrace.Loop], meshes: [DisplayMesh],
                        resolution: Int = 1200) throws -> Self {
        guard !meshes.isEmpty, !loops.isEmpty, meshes.reduce(0, { $0 + $1.indices.count/3 }) <= 2_000_000 else {
            throw SketchError.invalid("Select a traced outline and visible bodies up to two million triangles.")
        }
        let plane = reference.plane
        var lo = Point2(repeating: .infinity), hi = -lo
        func include(_ p: Point2) { lo = simd_min(lo,p); hi = simd_max(hi,p) }
        for m in meshes {
            for v in m.vertices { include(plane.local(m.origin + v.position)) }
        }
        let bodyLow = lo, bodyHigh = hi
        for loop in loops { loop.points.forEach(include) }
        let g = try Grid(low:lo, high:hi, resolution:resolution)
        let trace = try g.mask { c in
            for loop in loops {
                c.addLines(between:loop.points.map { CGPoint(x:$0.x,y:$0.y) })
                c.closePath()
            }
            c.fillPath(using:.evenOdd)
        }
        let model = try g.mask { c in
            for m in meshes {
                let pts = m.vertices.map { v -> CGPoint in
                    let p = plane.local(m.origin+v.position)
                    return CGPoint(x:p.x,y:p.y)
                }
                for i in stride(from:0,to:m.indices.count,by:3) {
                    if i % 3072 == 0 { try Task.checkCancellation() }
                    let a = pts[Int(m.indices[i])], b = pts[Int(m.indices[i+1])], p = pts[Int(m.indices[i+2])]
                    if (b.x-a.x)*(p.y-a.y) == (b.y-a.y)*(p.x-a.x) { continue }
                    c.move(to:a); c.addLine(to:b); c.addLine(to:p); c.closePath(); c.fillPath()
                }
            }
        }
        let toTrace = try g.distances(trace), toModel = try g.distances(model)
        var extra = 0, missing = 0, overlap = 0, count = 0
        var sum = 0.0, maximum = 0.0
        func sample(_ distance: Float) {
            let mm = Double(distance) * g.step
            count += 1; sum += mm*mm; maximum = max(maximum, mm)
        }
        var lines = [Stroke]()
        // Store horizontal spans rather than a polygon per mismatched cell.
        // This also lets the caller warp the comparison into the original photo.
        var differences = [Difference]()
        var start = 0
        for i in g.w..<(model.count-g.w) {
            if model[i] != 0 && trace[i] != 0 { overlap += 1 }
            else if model[i] != 0 { extra += 1 }
            else if trace[i] != 0 { missing += 1 }
            if (model[i] != 0) != (trace[i] != 0) {
                if start == 0 { start = i }
                if model[i+1] != model[i] || trace[i+1] != trace[i] {
                    let origin = g.low + Point2(Double(start % g.w), Double(start / g.w)) * g.step
                    differences.append(Difference(start: origin, width: Double(i-start+1) * g.step, extra: model[i] != 0))
                    guard differences.count <= 250_000 else {
                        throw SketchError.invalid("Select fewer contours or reduce the comparison resolution.")
                    }
                    start = 0
                }
            }
            if g.edge(trace,i) { sample(toModel[i]) }
            guard g.edge(model,i) else { continue }
            sample(toTrace[i])
            let x = i % g.w, y = i / g.w
            let p = g.low + Point2(Double(x),Double(y))*g.step
            let u = Point2(g.step,0), v = Point2(0,g.step)
            func line(_ a:Point2,_ b:Point2) {
                lines.append(.init(a:a,b:b,deviation:Double(toTrace[i])*g.step))
            }
            if model[i-1] == 0 { line(p,p+v) }
            if model[i+1] == 0 { line(p+u,p+u+v) }
            if model[i-g.w] == 0 { line(p,p+u) }
            if model[i+g.w] == 0 { line(p+v,p+v+u) }
            guard lines.count <= 250_000 else { throw SketchError.invalid("Isolate fewer bodies to compare the outline.") }
        }
        let area = g.step*g.step
        let summary = Summary(stepMM:g.step, overlapFraction:Double(overlap)/Double(overlap+extra+missing),
                              extraMM2:Double(extra)*area, missingMM2:Double(missing)*area,
                              maximumEdgeErrorMM:maximum, rmsEdgeErrorMM:sqrt(sum/Double(count)))
        return Self(summary:summary,strokes:lines,low:bodyLow,high:bodyHigh,differences:differences)
    }

    // Trace in cyan. Model edges outside the tolerance turn orange.
    func overlay(_ reference: PhotoReference, loops: [PhotoTrace.Loop], tolerance: Double) throws -> CGImage {
        let map = try reference.mapping()
        let photo = try reference.image.cgImage()
        let w = photo.width, h = photo.height
        guard tolerance.isFinite, tolerance >= 0,
              let c = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SketchError.invalid("Check the tolerance and image size.")
        }
        c.draw(photo,in:CGRect(x:0,y:0,width:w,height:h))
        c.translateBy(x:0,y:CGFloat(h)); c.scaleBy(x:1,y:-1)
        let weight = max(1.5,Double(max(w,h))/500)
        c.setLineCap(.round)
        c.setStrokeColor(red:0,green:0.8,blue:1,alpha:0.94)
        c.setLineWidth(weight*2.3)
        func position(_ point:Point2) throws -> CGPoint {
            let p = map.pixel(point)
            guard abs(p.x)<1e8, abs(p.y)<1e8 else { throw SketchError.invalid("The projection crosses the perspective horizon.") }
            return CGPoint(x:p.x,y:p.y)
        }
        c.saveGState()
        c.setShouldAntialias(false)
        let up = Point2(0, summary.stepMM)
        for band in differences {
            let a = band.start, b = a + Point2(band.width, 0)
            if band.extra { c.setFillColor(red:1,green:0.14,blue:0.32,alpha:0.65) }
            else { c.setFillColor(red:0.26,green:0.53,blue:1,alpha:0.65) }
            c.addLines(between:try [a,b,b+up,a+up].map(position))
            c.closePath()
            c.fillPath()
        }
        c.restoreGState()
        for loop in loops {
            c.addLines(between:try loop.points.map(position)); c.closePath()
        }
        c.strokePath()
        c.setLineWidth(weight)
        for outside in [false,true] {
            if outside { c.setStrokeColor(red:1,green:0.33,blue:0.04,alpha:1) }
            else { c.setStrokeColor(red:0.04,green:0.32,blue:0.22,alpha:1) }
            for line in strokes where (line.deviation > tolerance) == outside {
                c.move(to:try position(line.a)); c.addLine(to:try position(line.b))
            }
            c.strokePath()
        }
        guard let image = c.makeImage() else { throw SketchError.invalid("Could not draw the comparison.") }
        return image
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString,1,nil) else {
            throw SketchError.invalid("Could not prepare PNG.")
        }
        CGImageDestinationAddImage(out,image,nil)
        guard CGImageDestinationFinalize(out) else { throw SketchError.invalid("Could not encode PNG.") }
        return data as Data
    }

    /// Tiled A4 with 10 mm overlap. Use only the projected solid as the cutting
    /// guide, never features inferred from perspective outside the target plane.
    func template() throws -> Data {
        let unit = 72.0/25.4
        let span = high-low
        // 180 × 240 mm of usable area per tile, including 10 mm of overlap.
        let cols = max(1,Int(ceil((span.x-10)/170))), rows = max(1,Int(ceil((span.y-10)/230)))
        let data = NSMutableData()
        var page = CGRect(x:0,y:0,width:210*unit,height:297*unit)
        guard cols*rows <= 48, let sink = CGDataConsumer(data:data),
              let c = CGContext(consumer:sink,mediaBox:&page,nil) else {
            throw SketchError.invalid("Select a smaller template (up to 48 A4 sheets).")
        }
        let path = CGMutablePath()
        for stroke in strokes {
            path.move(to:CGPoint(x:stroke.a.x,y:stroke.a.y))
            path.addLine(to:CGPoint(x:stroke.b.x,y:stroke.b.y))
        }
        for row in 0..<rows { for col in 0..<cols {
            try Task.checkCancellation()
            c.beginPDFPage(nil)
            c.saveGState()
            func label(_ s:String,_ x:Double,_ y:Double,_ size:Double) {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string:s,attributes:[
                    NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString,size,nil)]))
                c.textPosition = CGPoint(x:x*unit,y:y*unit)
                CTLineDraw(line,c)
            }
            label("MacCad    /    1:1    ·    Print at actual size     |     Column \(col+1)/\(cols)    Row \(row+1)/\(rows) from bottom",15,281,11)
            label("Check the 50 mm bar before use.    10 mm tile overlap.    Projected outline, grid \(String(format:"%.3f",summary.stepMM)) mm.",15,275,9)
            c.scaleBy(x:unit,y:unit)
            c.setLineWidth(0.18)
            c.strokeLineSegments(between:[CGPoint(x:15,y:17),CGPoint(x:65,y:17),CGPoint(x:15,y:15),CGPoint(x:15,y:19),CGPoint(x:65,y:15),CGPoint(x:65,y:19)])
            let tile = CGRect(x:15,y:28,width:180,height:240)
            c.setStrokeColor(gray:0.68,alpha:1); c.stroke(tile)
            for x in [15,25,185,195] {
                for y in [28,38,258,268] {
                    c.strokeLineSegments(between:[CGPoint(x:x-2,y:y),CGPoint(x:x+2,y:y),CGPoint(x:x,y:y-2),CGPoint(x:x,y:y+2)])
                }
            }
            c.clip(to:tile)
            c.translateBy(x:15+(Double(cols*170+10)-span.x)/2-low.x-Double(col*170),
                          y:28+(Double(rows*230+10)-span.y)/2-low.y-Double(row*230))
            c.setStrokeColor(gray:0,alpha:1); c.setLineCap(.round)
            c.addPath(path); c.strokePath()
            c.restoreGState()
            c.endPDFPage()
        }}
        c.closePDF()
        return data as Data
    }
}

extension PhotoVerification {
    @MainActor static func meshes(_ doc:SceneDocument, selection:[CADID]?) throws -> [DisplayMesh] {
        let visible = doc.part.visibleAssembledBodies
        guard let selection else { return visible.map { $0.scene.mesh } }
        let ids = Set(selection)
        let chosen = visible.filter { ids.contains($0.id) }
        guard !ids.isEmpty, chosen.count == selection.count else {
            throw SketchError.invalid("Choose distinct visible bodies from this assembly.")
        }
        return chosen.map { $0.scene.mesh }
    }
}
