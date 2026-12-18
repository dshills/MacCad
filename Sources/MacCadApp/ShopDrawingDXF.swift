import CoreGraphics
import Foundation
import simd

enum ShopDrawingDXF {
    private typealias Point = SIMD2<Double>
    private typealias Span = ClosedRange<Double>
    private static let flatness = 0.02 // PDF points
    private static let tolerance = 1e-8 // PDF points
    private static let parameterTolerance = 1e-10
    private static let maximumBytes = 32 * 1024 * 1024

    static func encode(_ page: ShopDrawingVectorPage) throws -> Data {
        guard !page.bounds.isEmpty, page.items.count <= 300_000,
              [page.bounds.minX, page.bounds.minY, page.bounds.maxX, page.bounds.maxY].allSatisfy(\.isFinite) else {
            throw limit()
        }
        var export = Export(bounds: page.bounds)
        return try export.encode(page.items)
    }

    private struct MaskGrid {
        private let origin: Point
        private let invCell: Point
        private let cols: Int
        private let rows: Int
        private let cells: [[Int]]
        private let global: [Int]

        init(bounds: CGRect, masks: [Mask]) {
            cols = 32; rows = 24
            origin = Point(Double(bounds.minX), Double(bounds.minY))
            invCell = Point(Double(cols) / max(Double(bounds.width), 1), Double(rows) / max(Double(bounds.height), 1))
            var cells = Array(repeating: [Int](), count: cols * rows)
            var global: [Int] = []
            for (index, mask) in masks.enumerated() {
                let b = mask.fill.bounds
                guard b.low.x.isFinite && b.high.x.isFinite && b.low.y.isFinite && b.high.y.isFinite else { continue }
                let (x0, x1, y0, y1) = Self.range(b, origin: origin, invCell: invCell, cols: cols, rows: rows)
                if (x1 - x0 + 1) * (y1 - y0 + 1) > 192 {
                    global.append(index)
                } else {
                    for y in y0...y1 {
                        let row = y * cols
                        for x in x0...x1 { cells[row + x].append(index) }
                    }
                }
            }
            self.cells = cells
            self.global = global
        }

        private static func clamp(_ value: Int, _ upper: Int) -> Int { min(max(0, value), upper) }

        private static func range(_ box: Box, origin: Point, invCell: Point, cols: Int, rows: Int) -> (Int, Int, Int, Int) {
            let x0 = clamp(Int(floor((box.low.x - tolerance - origin.x) * invCell.x)), cols - 1)
            let x1 = clamp(Int(floor((box.high.x + tolerance - origin.x) * invCell.x)), cols - 1)
            let y0 = clamp(Int(floor((box.low.y - tolerance - origin.y) * invCell.y)), rows - 1)
            let y1 = clamp(Int(floor((box.high.y + tolerance - origin.y) * invCell.y)), rows - 1)
            return (x0, x1, y0, y1)
        }

        func query(_ box: Box, firstLaterMask: Int, masks: [Mask], stamp: inout Int, visited: inout [Int], into out: inout [Int]) {
            out.removeAll(keepingCapacity: true)
            guard firstLaterMask < masks.count,
                  box.low.x.isFinite && box.high.x.isFinite && box.low.y.isFinite && box.high.y.isFinite else { return }
            stamp += 1
            for index in global.reversed() {
                if index < firstLaterMask { break }
                if masks[index].fill.bounds.overlaps(box) { out.append(index) }
            }
            let (x0, x1, y0, y1) = Self.range(box, origin: origin, invCell: invCell, cols: cols, rows: rows)
            for y in y0...y1 {
                let row = y * cols
                for x in x0...x1 {
                    for index in cells[row + x].reversed() {
                        if index < firstLaterMask { break }
                        if visited[index] != stamp {
                            visited[index] = stamp
                            if masks[index].fill.bounds.overlaps(box) { out.append(index) }
                        }
                    }
                }
            }
        }

        func contains(_ point: Point, firstLaterMask: Int, masks: [Mask]) -> Bool {
            guard firstLaterMask < masks.count else { return false }
            let box = Box(point)
            for index in global.reversed() {
                if index < firstLaterMask { break }
                if masks[index].fill.bounds.overlaps(box), masks[index].contains(point) { return true }
            }
            let cx = Self.clamp(Int(floor((point.x - origin.x) * invCell.x)), cols - 1)
            let cy = Self.clamp(Int(floor((point.y - origin.y) * invCell.y)), rows - 1)
            for index in cells[cy * cols + cx].reversed() {
                if index < firstLaterMask { break }
                if masks[index].fill.bounds.overlaps(box), masks[index].contains(point) { return true }
            }
            return false
        }
    }

    private struct Export {
        let bounds: CGRect
        var writer = Writer()
        var budget = Budget()
        var regions: [RegionKey: Region] = [:]

        mutating func encode(_ items: [ShopDrawingVectorPage.Item]) throws -> Data {
            let layers = ["0"] + Set(items.map(\.layer.rawValue)).sorted()
            writer.open(bounds: bounds, layers: layers)
            var masks: [Mask] = []
            for (index, item) in items.enumerated() {
                try Task.checkCancellation()
                guard case .fill(let path, let color) = item.content, color.alpha >= 1 - tolerance else { continue }
                let fill = try region(path, rule: .winding)
                let clips = try item.clips.map { try region($0.path, rule: $0.rule) }
                masks.append(Mask(index: index, fill: fill, clips: clips))
            }
            let maskGrid = MaskGrid(bounds: bounds, masks: masks)
            var visited = Array(repeating: 0, count: masks.count)
            var stamp = 0
            var contourMasks: [Int] = []
            var segmentMasks: [Int] = []
            var firstLaterMask = masks.startIndex
            for (index, item) in items.enumerated() {
                try Task.checkCancellation()
                while firstLaterMask < masks.endIndex, masks[firstLaterMask].index <= index { firstLaterMask += 1 }
                let clips = try item.clips.map { try region($0.path, rule: $0.rule) }
                let layer = item.layer.rawValue
                switch item.content {
                case .stroke(let path, let style):
                    try stroke(path, layer: layer, clips: clips, masks: masks, firstLaterMask: firstLaterMask,
                               grid: maskGrid, stamp: &stamp, visited: &visited, contourMasks: &contourMasks, segmentMasks: &segmentMasks,
                               width: Double(style.width), dash: style.dash.map { Double($0) }, phase: Double(style.phase))
                case .fill(let path, let color):
                    // White paper and knockout fills have no model-space entity. Their geometry
                    // still determines which earlier strokes were visible on the source sheet.
                    if !Self.isPaper(color), color.alpha > tolerance {
                        try stroke(path, layer: layer, clips: clips, masks: masks, firstLaterMask: firstLaterMask,
                                   grid: maskGrid, stamp: &stamp, visited: &visited, contourMasks: &contourMasks, segmentMasks: &segmentMasks,
                                   width: 0.35, dash: [], phase: 0, closesOpenPaths: true)
                    }
                case .text(let text):
                    let origin = Point(Double(text.origin.x), Double(text.origin.y))
                    guard origin.x.isFinite, origin.y.isFinite, text.fontSize.isFinite, text.fontSize > 0,
                          text.rotation.isFinite, text.value.utf16.count <= 8192 else {
                        throw ShopDrawingError.message("The drawing contains invalid text geometry.")
                    }
                    try budget.spend(1)
                    let hidden = maskGrid.contains(origin, firstLaterMask: firstLaterMask, masks: masks)
                    if !hidden, clips.allSatisfy({ $0.contains(origin) }) { writer.text(text, layer: layer, bounds: bounds) }
                }
                guard writer.content.utf8.count <= maximumBytes else { throw limit() }
            }
            writer.close()
            guard writer.content.utf8.count <= maximumBytes else { throw limit() }
            return Data(writer.content.utf8)
        }

        private static func isPaper(_ color: CGColor) -> Bool {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let rgb = color.converted(to: space, intent: .defaultIntent, options: nil)?.components, rgb.count >= 3 else { return false }
            return rgb.prefix(3).allSatisfy { $0 >= 0.96 }
        }

        private mutating func region(_ path: CGPath, rule: CGPathFillRule) throws -> Region {
            let key = RegionKey(path: ObjectIdentifier(path), evenOdd: rule == .evenOdd)
            if let cached = regions[key] { return cached }
            let region = Region(path: path, rule: rule, rings: try flatten(path, budget: &budget), bounds: Box(path.boundingBoxOfPath))
            regions[key] = region
            return region
        }

        private mutating func stroke(_ path: CGPath, layer: String, clips: [Region], masks: [Mask], firstLaterMask: Int,
                                     grid: MaskGrid, stamp: inout Int, visited: inout [Int],
                                     contourMasks: inout [Int], segmentMasks: inout [Int],
                                     width: Double, dash: [Double], phase: Double, closesOpenPaths: Bool = false) throws {
            let contours = try flatten(path, budget: &budget)
            for contour in contours where contour.points.count >= 2 {
                let closed = contour.closed || closesOpenPaths
                grid.query(contour.bounds, firstLaterMask: firstLaterMask, masks: masks, stamp: &stamp, visited: &visited, into: &contourMasks)
                try budget.spend(max(1, contourMasks.count))
                if dash.isEmpty, clips.isEmpty, contourMasks.isEmpty {
                    writer.path(contour.points, closed: closed, width: width, layer: layer, bounds: bounds)
                    continue
                }
                var dashCursor = try DashCursor(lengths: dash, phase: phase)
                var runs: [[Point]] = [], run: [Point] = []
                let points = contour.points
                let count = closed ? points.count : points.count - 1
                let useGridPerSegment = contourMasks.count > 8
                for index in 0..<count {
                    if index.isMultiple(of: 256) { try Task.checkCancellation() }
                    let segment = Segment(start: points[index], end: points[(index + 1) % points.count])
                    guard segment.length > tolerance else { continue }
                    let segmentBounds = Box(segment)
                    var visible = try dashCursor.spans(on: segment.length, budget: &budget)
                    for clip in clips where !visible.isEmpty {
                        visible = intersection(visible, try clip.spans(on: segment, bounds: segmentBounds, budget: &budget))
                    }
                    if !visible.isEmpty, !contourMasks.isEmpty {
                        if useGridPerSegment {
                            grid.query(segmentBounds, firstLaterMask: firstLaterMask, masks: masks,
                                       stamp: &stamp, visited: &visited, into: &segmentMasks)
                            for maskIndex in segmentMasks where !visible.isEmpty {
                                let covered = try masks[maskIndex].spans(on: segment, bounds: segmentBounds, budget: &budget)
                                if !covered.isEmpty { visible = intersection(visible, complement(of: covered)) }
                            }
                        } else {
                            for maskIndex in contourMasks where !visible.isEmpty && masks[maskIndex].fill.bounds.overlaps(segmentBounds) {
                                let covered = try masks[maskIndex].spans(on: segment, bounds: segmentBounds, budget: &budget)
                                if !covered.isEmpty { visible = intersection(visible, complement(of: covered)) }
                            }
                        }
                    }
                    if visible.isEmpty, !run.isEmpty { runs.append(run); run = [] }
                    for span in visible {
                        let start = segment.point(at: span.lowerBound), end = segment.point(at: span.upperBound)
                        if let last = run.last, simd_distance(last, start) <= tolerance {
                            run.append(end)
                        } else {
                            if !run.isEmpty { runs.append(run) }
                            run = [start, end]
                        }
                    }
                }
                if !run.isEmpty { runs.append(run) }
                if closed, runs.count > 1, let first = runs.first?.first, let last = runs.last?.last,
                   simd_distance(first, last) <= tolerance, let tail = runs.popLast() {
                    runs[0] = tail + runs[0].dropFirst()
                }
                for run in runs {
                    writer.path(run, closed: false, width: width, layer: layer, bounds: bounds)
                }
            }
        }
    }

    private struct Mask {
        let index: Int
        let fill: Region
        let clips: [Region]

        func contains(_ point: Point) -> Bool { fill.contains(point) && clips.allSatisfy { $0.contains(point) } }

        func spans(on segment: Segment, bounds: Box, budget: inout Budget) throws -> [Span] {
            var spans = try fill.spans(on: segment, bounds: bounds, budget: &budget, includesBoundary: false)
            for clip in clips where !spans.isEmpty {
                spans = intersection(spans, try clip.spans(on: segment, bounds: bounds, budget: &budget))
            }
            return spans
        }
    }

    private struct RegionKey: Hashable {
        let path: ObjectIdentifier
        let evenOdd: Bool
    }

    private struct Region {
        let path: CGPath
        let rule: CGPathFillRule
        let rings: [Contour]
        let bounds: Box

        func contains(_ point: Point) -> Bool {
            path.contains(CGPoint(x: point.x, y: point.y), using: rule)
        }

        func spans(on segment: Segment, bounds segmentBounds: Box, budget: inout Budget,
                   includesBoundary: Bool = true) throws -> [Span] {
            guard bounds.overlaps(segmentBounds) else { return [] }
            let delta = segment.end - segment.start
            let lengthSquared = simd_length_squared(delta)
            let zero = tolerance * segment.length
            var events: [Crossing] = [], boundary: [Span] = []
            for ring in rings where ring.points.count >= 3 && ring.bounds.overlaps(segmentBounds) {
                try budget.spend(ring.points.count)
                for index in ring.points.indices {
                    let a = ring.points[index] - segment.start
                    let b = ring.points[(index + 1) % ring.points.count] - segment.start
                    let first = cross(delta, a), second = cross(delta, b)
                    let ay = abs(first) <= zero ? 0 : first, by = abs(second) <= zero ? 0 : second
                    if (ay <= 0 && by > 0) || (by <= 0 && ay > 0) {
                        let crossing = (a * by - b * ay) / (by - ay)
                        events.append(Crossing(t: simd_dot(delta, crossing) / lengthSquared, step: by > ay ? 1 : -1))
                    } else if ay == 0, by == 0 {
                        let ta = simd_dot(a, delta) / lengthSquared, tb = simd_dot(b, delta) / lengthSquared
                        if let span = clippedSpan(min(ta, tb), max(ta, tb)) { boundary.append(span) }
                    }
                }
            }
            events.sort { $0.t < $1.t }
            var spans: [Span] = [], level = 0, prior = -Double.infinity, event = 0
            while event < events.count {
                let t = events[event].t
                let inside = rule == .evenOdd ? !level.isMultiple(of: 2) : level != 0
                if inside, let span = clippedSpan(prior, t) { spans.append(span) }
                repeat { level += events[event].step; event += 1 }
                while event < events.count && abs(events[event].t - t) <= parameterTolerance
                prior = t
            }
            if includesBoundary, !boundary.isEmpty { return merged(spans + boundary) }
            // A ray along an opaque fill boundary belongs to neither the knockout interior
            // nor theme-dependent paper; only the portion truly inside the fill is removed.
            return boundary.isEmpty ? merged(spans) : intersection(merged(spans), complement(of: merged(boundary)))
        }
    }

    private struct Crossing { let t: Double; let step: Int }

    private struct Segment {
        let start, end: Point
        var length: Double { simd_distance(start, end) }
        func point(at parameter: Double) -> Point { start + (end - start) * parameter }
    }

    private struct Box {
        var low = Point(repeating: .infinity), high = Point(repeating: -.infinity)

        init(_ point: Point) { low = point; high = point }

        init(points: [Point]) {
            for point in points { low = simd_min(low, point); high = simd_max(high, point) }
        }

        init(_ segment: Segment) {
            low = simd_min(segment.start, segment.end); high = simd_max(segment.start, segment.end)
        }

        init(_ rect: CGRect) {
            guard !rect.isNull else { return }
            low = Point(Double(rect.minX), Double(rect.minY)); high = Point(Double(rect.maxX), Double(rect.maxY))
        }

        func overlaps(_ other: Self) -> Bool {
            low.x <= other.high.x + tolerance && high.x >= other.low.x - tolerance &&
            low.y <= other.high.y + tolerance && high.y >= other.low.y - tolerance
        }
    }

    private struct Contour {
        let points: [Point]
        let closed: Bool
        let bounds: Box

        init(_ points: [Point], closed: Bool) {
            let coincident = points.count > 2 && simd_distance(points[0], points[points.count - 1]) <= tolerance
            self.points = coincident ? Array(points.dropLast()) : points
            self.closed = closed || coincident
            bounds = Box(points: self.points)
        }
    }

    private struct Budget {
        var remaining = 42_000_000
        mutating func spend(_ count: Int) throws {
            remaining -= count
            guard remaining >= 0 else { throw limit() }
        }
    }

    private struct DashCursor {
        let lengths: [Double]
        var index = 0, used = 0.0

        init(lengths: [Double], phase: Double) throws {
            guard phase.isFinite, lengths.count <= 64, lengths.allSatisfy({ $0.isFinite && $0 >= 0.01 && $0 <= 100_000 }) else {
                throw ShopDrawingError.message("The drawing contains an invalid dash pattern.")
            }
            self.lengths = lengths.count.isMultiple(of: 2) ? lengths : lengths + lengths
            guard !lengths.isEmpty else { return }
            let cycle = self.lengths.reduce(0, +)
            used = phase.truncatingRemainder(dividingBy: cycle)
            if used < 0 { used += cycle }
            while used >= self.lengths[index] {
                used -= self.lengths[index]
                index = (index + 1) % self.lengths.count
            }
        }

        mutating func spans(on length: Double, budget: inout Budget) throws -> [Span] {
            guard !lengths.isEmpty else { return [0...1] }
            var output: [Span] = [], offset = 0.0
            while offset < length - tolerance {
                try budget.spend(1)
                let available = lengths[index] - used
                let step = min(available, length - offset)
                if index.isMultiple(of: 2), step > tolerance { output.append((offset / length)...((offset + step) / length)) }
                offset += step
                if step >= available {
                    index = (index + 1) % lengths.count
                    used = 0
                } else { used += step }
            }
            return output
        }
    }

    private static func cross(_ a: Point, _ b: Point) -> Double { a.x * b.y - a.y * b.x }

    private static func clippedSpan(_ low: Double, _ high: Double) -> Span? {
        let low = max(0, low), high = min(1, high)
        return high - low > parameterTolerance ? low...high : nil
    }

    private static func intersection(_ first: [Span], _ second: [Span]) -> [Span] {
        var result: [Span] = [], i = 0, j = 0
        while i < first.count && j < second.count {
            let a = first[i], b = second[j]
            if let span = clippedSpan(max(a.lowerBound, b.lowerBound), min(a.upperBound, b.upperBound)) { result.append(span) }
            if a.upperBound < b.upperBound { i += 1 } else { j += 1 }
        }
        return result
    }

    private static func merged(_ spans: [Span]) -> [Span] {
        var result: [Span] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, span.lowerBound <= last.upperBound + parameterTolerance {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else { result.append(span) }
        }
        return result
    }

    private static func complement(of spans: [Span]) -> [Span] {
        var result: [Span] = [], prior = 0.0
        for span in spans {
            if let gap = clippedSpan(prior, span.lowerBound) { result.append(gap) }
            prior = span.upperBound
        }
        if let gap = clippedSpan(prior, 1) { result.append(gap) }
        return result
    }

    private static func flatten(_ path: CGPath, budget: inout Budget) throws -> [Contour] {
        var flattener = Flattener()
        path.applyWithBlock { flattener.add($0.pointee) }
        flattener.finish()
        guard !flattener.invalid else { throw limit() }
        try budget.spend(flattener.count)
        return flattener.contours
    }

    private struct Flattener {
        var contours: [Contour] = [], points: [Point] = []
        var count = 0, invalid = false
        var previousStart: Point?

        mutating func finish(closed: Bool = false) {
            if points.count > 1 { contours.append(Contour(points, closed: closed)) }
            previousStart = points.first
            points = []
        }

        mutating func add(_ element: CGPathElement) {
            guard !invalid else { return }
            func point(_ index: Int) -> Point { Point(Double(element.points[index].x), Double(element.points[index].y)) }
            if element.type == .moveToPoint { finish(); append(point(0)); return }
            if element.type == .closeSubpath { finish(closed: true); return }
            if points.isEmpty, let previousStart { append(previousStart) }
            guard let start = points.last else { invalid = true; return }
            switch element.type {
            case .addLineToPoint: append(point(0))
            case .addQuadCurveToPoint:
                let control = point(0), end = point(1)
                cubic(start, start + (control - start) * (2.0 / 3), end + (control - end) * (2.0 / 3), end)
            case .addCurveToPoint: cubic(start, point(0), point(1), point(2))
            default: invalid = true
            }
        }

        mutating func append(_ point: Point) {
            count += 1
            guard count <= 500_000, abs(point.x) <= 100_000, abs(point.y) <= 100_000 else { invalid = true; return }
            if let last = points.last, simd_distance(last, point) <= tolerance { return }
            points.append(point)
        }

        mutating func cubic(_ a: Point, _ b: Point, _ c: Point, _ d: Point, depth: Int = 0) {
            guard !invalid else { return }
            let chord = d - a, squared = simd_length_squared(chord)
            func distance(_ point: Point) -> Double {
                guard squared > tolerance * tolerance else { return simd_distance(a, point) }
                let t = min(1, max(0, simd_dot(point - a, chord) / squared))
                return simd_distance(point, a + chord * t)
            }
            if max(distance(b), distance(c)) <= flatness { append(d); return }
            guard depth < 12 else { invalid = true; return }
            let ab = (a + b) / 2, bc = (b + c) / 2, cd = (c + d) / 2
            let first = (ab + bc) / 2, second = (bc + cd) / 2, middle = (first + second) / 2
            cubic(a, ab, first, middle, depth: depth + 1)
            cubic(middle, second, cd, d, depth: depth + 1)
        }
    }

    private struct Writer {
        var content = ""

        mutating func field(_ code: Int, _ value: String) { content += "\(code)\r\n\(value)\r\n" }
        mutating func field(_ code: Int, _ value: Int) { field(code, String(value)) }
        mutating func field(_ code: Int, _ value: Double) {
            let round = (value * 10_000_000).rounded() / 10_000_000
            field(code, round == 0 ? "0" : String(round))
        }

        mutating func open(bounds: CGRect, layers: [String]) {
            field(0, "SECTION"); field(2, "HEADER"); field(9, "$ACADVER"); field(1, "AC1015")
            field(9, "$INSUNITS"); field(70, 4)
            field(9, "$MEASUREMENT"); field(70, 1)
            field(9, "$LIMMIN"); field(10, 0); field(20, 0)
            field(9, "$LIMMAX"); field(10, millimeters(Double(bounds.width))); field(20, millimeters(Double(bounds.height)))
            field(0, "ENDSEC")
            field(0, "SECTION"); field(2, "TABLES"); field(0, "TABLE"); field(2, "LAYER"); field(70, layers.count)
            for layer in layers {
                field(0, "LAYER"); field(100, "AcDbSymbolTableRecord"); field(100, "AcDbLayerTableRecord")
                field(2, layer); field(70, 0); field(62, 7); field(6, "CONTINUOUS")
            }
            field(0, "ENDTAB"); field(0, "ENDSEC"); field(0, "SECTION"); field(2, "ENTITIES")
        }

        mutating func close() { field(0, "ENDSEC"); field(0, "EOF") }

        mutating func position(_ point: Point, code: Int, bounds: CGRect, includesZ: Bool = true) {
            field(code, millimeters(point.x - Double(bounds.minX)))
            field(code + 10, millimeters(point.y - Double(bounds.minY)))
            if includesZ { field(code + 20, 0) }
        }

        mutating func entity(_ kind: String, layer: String, subclass: String, width: Double? = nil) {
            field(0, kind); field(100, "AcDbEntity"); field(8, layer)
            if let width, width.isFinite, width >= 0 {
                let requested = millimeters(width) * 100
                let legal = [0, 5, 9, 13, 15, 18, 20, 25, 30, 35, 40, 50, 53, 60, 70, 80, 90, 100, 106, 120, 140, 158, 200, 211]
                if let weight = legal.min(by: { abs(Double($0) - requested) < abs(Double($1) - requested) }) { field(370, weight) }
            }
            field(100, subclass)
        }

        mutating func path(_ points: [Point], closed: Bool, width: Double, layer: String, bounds: CGRect) {
            guard points.count >= 2 else { return }
            let repeatsFirst = points.count > 2 && simd_distance(points[0], points[points.count - 1]) <= tolerance
            let closed = repeatsFirst || (closed && points.count > 2)
            let vertices = repeatsFirst ? points.dropLast() : points[...]
            if vertices.count == 2 {
                entity("LINE", layer: layer, subclass: "AcDbLine", width: width)
                position(vertices[vertices.startIndex], code: 10, bounds: bounds)
                position(vertices[vertices.index(after: vertices.startIndex)], code: 11, bounds: bounds)
            } else {
                entity("LWPOLYLINE", layer: layer, subclass: "AcDbPolyline", width: width)
                field(90, vertices.count); field(70, closed ? 1 : 0)
                for point in vertices { position(point, code: 10, bounds: bounds, includesZ: false) }
            }
        }

        mutating func text(_ text: ShopDrawingVectorPage.Text, layer: String, bounds: CGRect) {
            let pieces = textPieces(text.value)
            let origin = Point(Double(text.origin.x), Double(text.origin.y))
            let degrees = (Double(text.rotation) * 180 / .pi).truncatingRemainder(dividingBy: 360)
            let angle = degrees < 0 ? degrees + 360 : degrees
            if pieces.count == 1 {
                entity("TEXT", layer: layer, subclass: "AcDbText")
                position(origin, code: 10, bounds: bounds); field(40, millimeters(Double(text.fontSize)))
                field(1, pieces[0]); field(50, angle); field(7, "STANDARD")
                field(100, "AcDbText"); field(73, 0)
            } else {
                // TEXT is limited to one short group. MTEXT retains long Unicode labels as a single editable entity.
                entity("MTEXT", layer: layer, subclass: "AcDbMText")
                position(origin, code: 10, bounds: bounds); field(40, millimeters(Double(text.fontSize)))
                field(71, 7); field(72, 1); field(50, angle); field(7, "STANDARD")
                for piece in pieces.dropLast() { field(3, piece) }
                field(1, pieces[pieces.count - 1])
            }
        }

        private func textPieces(_ value: String) -> [String] {
            var pieces: [String] = [], piece = ""
            for unit in value.utf16 {
                let atom: String
                switch unit {
                case 0...31, 127: atom = " "
                case 37, 92, 94, 123, 125, 128...UInt16.max: atom = String(format: "\\U+%04X", Int(unit))
                default: atom = String(UnicodeScalar(UInt8(unit)))
                }
                if piece.utf8.count + atom.utf8.count > 250 { pieces.append(piece); piece = "" }
                piece += atom
            }
            pieces.append(piece)
            return pieces
        }
    }

    private static func millimeters(_ points: Double) -> Double { points / ShopDrawingVectorPage.pointsPerMillimeter }

    private static func limit() -> ShopDrawingError {
        .message("The shop drawing exceeds the DXF detail limit.")
    }
}
