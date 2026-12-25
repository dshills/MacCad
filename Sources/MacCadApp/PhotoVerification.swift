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
        let a: Point2
        var b: Point2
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
            // Bitmap memory starts at the top. Row zero must hold the lowest Y.
            c.translateBy(x: 0, y: CGFloat(h))
            c.scaleBy(x: 1 / step, y: -1 / step)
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
    }

    /// A sorted list of edge sites in each row. Only boundary cells ever
    /// query a distance, so avoid two full floating-point distance fields.
    /// Search outward until the vertical separation alone rules out a closer site.
    private struct Boundary {
        var rows: [[Int]]
        init(height: Int) { rows = Array(repeating: [], count: height) }

        func distance(x: Int, y: Int) -> Float {
            var best = Int.max
            func visit(_ row: Int, _ dy2: Int) {
                let sites = rows[row]
                guard let left = sites.first, let right = sites.last else { return }
                let dx: Int
                if x <= left { dx = left-x }
                else if x >= right { dx = x-right }
                else {
                    var low = 0, high = sites.count-1
                    while high-low > 1 {
                        let mid = (low+high)/2
                        if sites[mid] <= x { low = mid } else { high = mid }
                    }
                    dx = min(x-sites[low],sites[high]-x)
                }
                best = min(best, dx*dx+dy2)
            }
            visit(y,0)
            var dy = 1
            while dy < rows.count && dy*dy < best {
                if y >= dy { visit(y-dy, dy*dy) }
                if y+dy < rows.count { visit(y+dy, dy*dy) }
                dy += 1
            }
            return Float(sqrt(Double(best)))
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
        var traced = Boundary(height: g.h), projected = Boundary(height: g.h)
        var sites: [Int] = []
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
            if i % 65536 == 0 { try Task.checkCancellation() }
            if model[i] == 0 && trace[i] == 0 { continue }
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
            let t = g.edge(trace,i), m = g.edge(model,i)
            if t || m {
                let x = i % g.w, y = i / g.w
                if t { traced.rows[y].append(x) }
                if m { projected.rows[y].append(x) }
                sites.append(i)
                guard sites.count <= 500_000 else {
                    throw SketchError.invalid("Select fewer contours or reduce the comparison resolution.")
                }
            }
        }
        guard traced.rows.contains(where: { !$0.isEmpty }), projected.rows.contains(where: { !$0.isEmpty }) else {
            throw SketchError.invalid("A profile is too small at this scale. Increase resolution or check alignment.")
        }
        // Contiguous, equally classified cells share one straight edge. This
        // preserves gaps and tolerance changes and avoids thousands of
        // overlapping round caps in both Core Graphics and the printed PDF.
        var runs = Array(repeating: (end: -1, stroke: -1), count: g.w+g.h)
        func line(x: Int, y: Int, vertical: Bool, deviation: Double) {
            let key = vertical ? x : g.w + y
            let start = vertical ? y : x
            let last = runs[key]
            let end = g.low + Point2(Double(vertical ? x : x+1),Double(vertical ? y+1 : y))*g.step
            if last.end == start && lines[last.stroke].deviation == deviation {
                lines[last.stroke].b = end
                runs[key].end += 1
            } else {
                runs[key] = (start+1, lines.count)
                let origin = g.low + Point2(Double(x),Double(y))*g.step
                lines.append(Stroke(a:origin,b:end,deviation:deviation))
            }
        }
        for (offset, i) in sites.enumerated() {
            if offset % 512 == 0 { try Task.checkCancellation() }
            let x = i % g.w, y = i / g.w
            let t = g.edge(trace,i), m = g.edge(model,i)
            if t { sample(m ? 0 : projected.distance(x:x,y:y)) }
            guard m else { continue }
            let deviation: Float = t ? 0 : traced.distance(x:x,y:y)
            sample(deviation)
            let mm = Double(deviation)*g.step
            if model[i-1] == 0 { line(x:x, y:y, vertical:true, deviation:mm) }
            if model[i+1] == 0 { line(x:x+1, y:y, vertical:true, deviation:mm) }
            if model[i-g.w] == 0 { line(x:x, y:y, vertical:false, deviation:mm) }
            if model[i+g.w] == 0 { line(x:x, y:y+1, vertical:false, deviation:mm) }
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
            // Bound the complexity of stroking a path of overlapping subpaths.
            var batch = 0
            for line in strokes where (line.deviation > tolerance) == outside {
                if batch == 128 { try Task.checkCancellation(); c.strokePath(); batch = 0 }
                batch += 1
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
        let visible = doc.photoBodies
        guard let selection else { return visible.map { $0.scene.mesh } }
        let ids = Set(selection)
        let chosen = visible.filter { ids.contains($0.id) }
        guard !ids.isEmpty, chosen.count == selection.count else {
            throw SketchError.invalid("Choose distinct visible bodies from this assembly.")
        }
        return chosen.map { $0.scene.mesh }
    }
}

/// One trace and one comparison per document snapshot. Geometry, metadata
/// and undo all replace the owning cache. Only keep mesh IDs, never the solids.
actor PhotoAnalysis {
    struct Trace: Sendable {
        let id = UUID()
        let source: PhotoReference
        let loops: [PhotoTrace.Loop]
    }
    private struct Projection: Equatable {
        let trace: UUID
        let indices: Set<Int>
        let meshes: [UUID]
        let resolution: Int
    }
    private var last: (PhotoTrace.Options, Trace)?
    private var proof: (Projection, PhotoVerification)?

    func trace(_ ref: PhotoReference, options: PhotoTrace.Options) throws -> Trace {
        try Task.checkCancellation()
        if let (settings, result) = last, settings == options, result.source == ref { return result }
        let result = Trace(source: ref, loops: try PhotoTrace.detect(ref,options:options))
        last = (options,result)
        proof = nil
        return result
    }

    func compare(_ trace: Trace, indices: Set<Int>,
                 meshes: [DisplayMesh], resolution: Int) throws -> PhotoVerification {
        try Task.checkCancellation()
        let key = Projection(trace: trace.id, indices: indices, meshes: meshes.map(\.id), resolution: resolution)
        if let (previous, result) = proof, previous == key { return result }
        let loops = trace.loops.filter { indices.contains($0.index) }
        guard loops.count == indices.count else { throw SketchError.invalid("Trace the selected profiles again.") }
        let result = try PhotoVerification.compare(reference:trace.source, loops:loops, meshes:meshes, resolution:resolution)
        proof = (key,result)
        return result
    }
}
