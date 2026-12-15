import AppKit
import MacCadCore
import MacCadSketch
import simd

/// Intersect only boxes that meet the finite line. Keep the distances in
/// millimetres from the first point even if that point is inside material.
struct MaterialStack {
    struct Passage {
        let diameter, radius: Double
        let id: CADID
        let name: String
        let axis, wall: SIMD3<Double>

        var margin: Double { radius - diameter / 2 }
        var fits: Bool { margin >= -1e-7 }
        var status: String {
            if radius <= 1e-7 { return "blocked" }
            if !fits { return "tooNarrow" }
            return margin <= 1e-7 ? "touching" : "clear"
        }

        @MainActor var object: MacCadMCP.Object {
            ["status": status, "passed": fits, "diameterMM": diameter, "limitingDiameterMM": radius * 2,
             "radialMarginMM": margin, "bodyID": id.description, "name": name, "axisPointMM": [axis.x, axis.y, axis.z],
             "bodyPointMM": [wall.x, wall.y, wall.z], "endShape": "round"]
        }
    }

    var passage: Passage?
    var alignment: Alignment?

    struct Layer {
        let body: CADID
        let name: String
        let range: ClosedRange<Double>
    }

    let start, end: SIMD3<Double>
    let layers: [Layer]
    let gaps: [ClosedRange<Double>]
    let material: Double
    let overlap: Double
    var length: Double { simd_distance(start, end) }
    var direction: SIMD3<Double> { (end - start) / length }

    init(start: SIMD3<Double>, end: SIMD3<Double>, layers: [Layer]) {
        self.start = start
        self.end = end
        let ordered = layers.sorted {
            ($0.range.lowerBound, $0.range.upperBound, $0.body.description) <
            ($1.range.lowerBound, $1.range.upperBound, $1.body.description)
        }
        self.layers = ordered
        var spaces = [ClosedRange<Double>]()
        var front = 0.0, filled = 0.0, shared = 0.0, previousShared = 0.0
        for (i, layer) in ordered.enumerated() {
            let a = layer.range.lowerBound, b = layer.range.upperBound
            if i > 0 && a - front > 1e-7 { spaces.append(front...a) }
            // Count each interval covered by two or more bodies just once.
            let overlapEnd = min(front, b)
            shared += max(0, overlapEnd - max(a, previousShared))
            previousShared = max(previousShared, overlapEnd)
            filled += max(0, b - max(a, front))
            front = max(front, b)
        }
        gaps = spaces
        material = filled
        overlap = shared
    }

    static func intersects(_ low: SIMD3<Double>, _ high: SIMD3<Double>, from a: SIMD3<Double>, to b: SIMD3<Double>) -> Bool {
        var enter = 0.0, exit = 1.0
        for n in 0..<3 {
            let u = low[n] - 1e-5 - a[n], v = high[n] + 1e-5 - a[n], delta = b[n] - a[n]
            if delta == 0 {
                if u > 0 || v < 0 { return false }
            } else {
                enter = max(enter, min(u / delta, v / delta))
                exit = min(exit, max(u / delta, v / delta))
                if enter > exit { return false }
            }
        }
        return true
    }

    @MainActor func report() -> MacCadMCP.Object {
        func vector(_ p: SIMD3<Double>) -> [Double] { [p.x, p.y, p.z] }
        func interval(_ range: ClosedRange<Double>) -> MacCadMCP.Object {
            ["entryMM": range.lowerBound, "exitMM": range.upperBound, "lengthMM": range.upperBound - range.lowerBound,
             "fromMM": vector(start + direction * range.lowerBound), "toMM": vector(start + direction * range.upperBound)]
        }
        var result: MacCadMCP.Object = ["fromMM": vector(start), "toMM": vector(end), "lengthMM": length]
        if let passage {
            result["passage"] = passage.object
            result["alignment"] = alignment?.object
            return result
        }
        result["materialMM"] = material
        result["overlapMM"] = overlap
        result["internalGaps"] = gaps.map(interval)
        result["layers"] = layers.map { layer -> MacCadMCP.Object in
            var row = interval(layer.range)
            row["bodyID"] = layer.body.description
            row["name"] = layer.name
            return row
        }
        return result
    }
}

extension MacCadMCP {
    static var stackFields: Object {
        let xyz: Object = ["type": "array", "items": number, "minItems": 3, "maxItems": 3]
        let span = modelingObject(["entryMM": number, "exitMM": number, "bodyID": string], requiring: ["entryMM", "exitMM", "bodyID"])
        return ["fromMM": xyz, "toMM": xyz, "bodyIDs": strings, "toleranceMM": range(0...100_000),
                "diameterMM": range(0.001...200_000),
                "expected": ["type": "array", "items": span, "maxItems": 512] as Object]
    }

    static var stackRequirement: Object {
        modelingObject(stackFields, requiring: ["fromMM", "toMM", "toleranceMM", "expected"])
    }

    static var probeStackTool: Tool {
        let options: Object = ["revision": integer, "frameID": string, "x": range(0...1), "y": range(0...1),
                               "allBodies": boolean, "includeImage": boolean, "planId": string,
                               "searchRadiusMM": range(0.001...100_000),
                               "studyID": string, "index": integer, "cornerIndex": integer, "configurationID": string, "variation": variationSchema]
        return tool("probe_stack", "Measure walls, buried parts and internal gaps along one line, using solid intersections. Supply a visual_pick frameID and normalized x,y for its original camera and scope, OR fromMM and toMM world XYZ points for a finite segment through visible bodies or explicit bodyIDs. Use allBodies true to include hidden solids. Instead of counting layers, use diameterMM to test a round-ended gauge along the segment, returning its limiting diameter and radial margin. With diameterMM, add searchRadiusMM to maximize clearance by moving the segment parallel to itself within a perpendicular disk (up to 24 probes). Check alignment.converged. The returned requirement locks the best measured axis. Supply toleranceMM to get a reusable requirement locking each entry and exit, or keeping an empty line clear. Replay the returned stack including expected to compare with the original crossings. World probes also support planId, studyID/index, cornerIndex and variation. Distances run from the first point. A line gap is not a minimum clearance. Include a PNG by default.",
                    stackFields.merging(options) { _, value in value },
                    requiring: ["revision"], readOnly: true)
    }

    private static func stackSegment(_ args: Arguments) throws -> (SIMD3<Double>, SIMD3<Double>) {
        func point(_ key: String) throws -> SIMD3<Double> {
            let values: [Double] = try args.required(key)
            guard values.count == 3 else { throw MCPFailure("Use XYZ coordinates in millimetres.") }
            return SIMD3(values)
        }
        return try (point("fromMM"), point("toMM"))
    }

    private static func stackBodies(_ args: Arguments, in part: PartEvaluation, all: Bool) throws -> [EvaluatedBody] {
        guard let requested: [CADID] = try args.optional("bodyIDs") else {
            return all ? part.assembledBodies : part.visibleAssembledBodies
        }
        guard args.values["allBodies"] == nil else { throw MCPFailure("Choose allBodies or a bodyIDs list.") }
        let ids = Set(requested)
        let bodies = part.assembledBodies.filter { ids.contains($0.id) }
        guard !bodies.isEmpty, requested.count == bodies.count else { throw MCPFailure("Choose distinct assembled bodies.") }
        return bodies
    }

    private static func measureStack(_ a: SIMD3<Double>, _ b: SIMD3<Double>, bodies: [EvaluatedBody],
                                     source: InspectionSource, geometry: GeometryService, diameter: Double?) async throws -> MaterialStack {
        guard !bodies.isEmpty else { throw MCPFailure("Choose a nonempty assembly for the line probe.") }
        guard simd_distance(a, b) >= 0.001, (0..<3).allSatisfy({ max(abs(a[$0]), abs(b[$0])) <= 1e7 }) else {
            throw MCPFailure("Use points at least 0.001 mm apart and within ±10 million mm.")
        }
        let records = Dictionary(uniqueKeysWithValues: source.part.package.manifest.bodies.map { ($0.id, $0) })
        // A gauge can touch or follow a seam with no well-defined line
        // intervals. Measure its distance to the closed solids directly.
        guard let diameter else {
            var layers = [MaterialStack.Layer]()
            for body in bodies {
                let box = body.scene.properties
                guard MaterialStack.intersects(box.minimum, box.maximum, from: a, to: b) else { continue }
                try source.validate()
                let name = records[body.id]?.name ?? body.id.description
                do {
                    let intervals = try await geometry.lineSpans(of: body.scene.solid, from: a, to: b)
                    guard layers.count + intervals.count <= 512 else { throw MCPFailure("Narrow the probe to at most 512 material intervals.") }
                    layers += intervals.map { .init(body: body.id, name: name, range: $0) }
                } catch is CancellationError { throw CancellationError() }
                catch { throw MCPFailure("\(name) — \(error.localizedDescription)") }
            }
            try source.validate()
            return MaterialStack(start: a, end: b, layers: layers)
        }
        guard (0.001...200_000).contains(diameter) else { throw MCPFailure("Use a diameter of 0.001–200000 mm.") }
        var stack = MaterialStack(start: a, end: b, layers: [])
        // A segment's box can only be closer than the segment itself.
        // Keep all ties until a finite distance has been confirmed.
        let low = simd_min(a, b), high = simd_max(a, b)
        let candidates = bodies.map { body -> (Double, EvaluatedBody) in
            let bounds = body.scene.properties
            let delta = simd_max(SIMD3<Double>.zero, simd_max(low - bounds.maximum, bounds.minimum - high))
            return (simd_length(delta), body)
        }.sorted { $0.0 < $1.0 }
        for (lower, body) in candidates {
            if let best = stack.passage, lower > best.radius + 1e-5 { break }
            try source.validate()
            let name = records[body.id]?.name ?? body.id.description
            do {
                let hit = try await geometry.segmentClearance(of: body.scene.solid, from: a, to: b)
                if let current = stack.passage, current.radius <= hit.distance + 1e-9 { continue }
                stack.passage = .init(diameter: diameter, radius: hit.distance, id: body.id, name: name, axis: hit.axis, wall: hit.wall)
            } catch is CancellationError { throw CancellationError() }
            catch { throw MCPFailure("\(name) — \(error.localizedDescription)") }
        }
        try source.validate()
        return stack
    }

    /// Compare the ordered boundary crossings, including repeated walls of
    /// the same solid. Total thickness alone cannot detect a shifted bore.
    static func checkStack(_ args: Arguments, source: InspectionSource, geometry: GeometryService,
                           includeReplay: Bool) async throws -> (Object, [String]) {
        let (a, b) = try stackSegment(args)
        let bodies = try stackBodies(args, in: source.part, all: true)
        let stack = try await measureStack(a, b, bodies: bodies, source: source, geometry: geometry, diameter: args.optional("diameterMM"))
        let (result, issues) = try compareStack(stack, args: args)
        var row: Object = ["stack": result, "problems": issues]
        if includeReplay, !issues.isEmpty { row["stackInspection"] = args.values }
        return (row, issues)
    }

    private static func compareStack(_ stack: MaterialStack, args: Arguments) throws -> (Object, [String]) {
        struct Crossing: Decodable { let bodyID: CADID; let entryMM, exitMM: Double }
        let expected: [Crossing] = try args.required("expected")
        let tolerance: Double = try args.required("toleranceMM")
        let length = stack.length
        guard (0...100_000).contains(tolerance), expected.count <= 512,
              expected.allSatisfy({ $0.entryMM >= 0 && $0.entryMM < $0.exitMM && $0.exitMM <= length + 1e-7 }),
              zip(expected, expected.dropFirst()).allSatisfy({ $0.entryMM <= $1.entryMM }) else {
            throw MCPFailure("Supply ordered entry and exit distances within the probe and a tolerance of 0–100000 mm.")
        }
        if let passage = stack.passage {
            guard expected.isEmpty, tolerance == 0 else {
                throw MCPFailure("A diameter check requires an empty expected list and zero boundary tolerance.")
            }
            let result: Object = ["passage": passage.object, "passed": passage.fits]
            let issues = passage.fits ? [] : ["\(passage.name) limits the passage to Ø\(StudySheet.number(2 * passage.radius)) mm."]
            return (result, issues)
        }
        var result: Object = ["layerCount": stack.layers.count, "expectedCount": expected.count,
                              "materialMM": stack.material, "toleranceMM": tolerance]
        var issues = [String]()
        if stack.layers.count != expected.count {
            issues.append("Expected \(expected.count) material spans and found \(stack.layers.count).")
        }
        var worst = 0.0
        for (i, pair) in zip(expected, stack.layers).enumerated() {
            let (ref, layer) = pair
            if ref.bodyID != layer.body {
                issues.append("Span \(i+1) crosses \(layer.name) in place of \(ref.bodyID).")
                break
            }
            for (key, nominal, measured) in [("entry", ref.entryMM, layer.range.lowerBound), ("exit", ref.exitMM, layer.range.upperBound)] {
                let error = abs(measured - nominal)
                if error > worst {
                    worst = error
                    result["largestShift"] = ["span": i+1, "bodyID": layer.body.description, "name": layer.name,
                                              "boundary": key, "expectedMM": nominal, "measuredMM": measured] as Object
                }
            }
        }
        if issues.isEmpty {
            result["maxShiftMM"] = worst
            if worst > tolerance + 1e-7 {
                issues.append("A material boundary moved \(StudySheet.number(worst)) mm, beyond \(StudySheet.number(tolerance)) mm.")
            }
        }
        if result["maxShiftMM"] == nil { result["largestShift"] = nil }
        result["passed"] = issues.isEmpty
        return (result, issues)
    }

    func probeStack(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        let token: UUID? = try args.optional("frameID")
        let comparing = args.values["expected"] != nil
        let radius: Double? = try args.optional("searchRadiusMM")
        let diameter: Double? = try args.optional("diameterMM")
        if let radius, comparing || diameter == nil || !(0.001...100_000).contains(radius) {
            throw MCPFailure("Use searchRadiusMM (0.001–100000 mm) with diameterMM on a new probe only.")
        }
        if comparing && (args.values["allBodies"] != nil || token != nil || args.values["toleranceMM"] == nil) {
            throw MCPFailure("Compare the original world segment using expected and toleranceMM. Omit allBodies and frameID.")
        }
        if token != nil {
            guard ["fromMM", "toMM", "bodyIDs", "allBodies", "planId", "studyID", "index", "cornerIndex", "configurationID", "variation"].allSatisfy({ args.values[$0] == nil }) else {
                throw MCPFailure("Use frameID with x and y only. Replay fromMM and toMM to probe a proposal.")
            }
        } else if args.values["x"] != nil || args.values["y"] != nil {
            throw MCPFailure("Capture a visual_pick frame before probing a pixel.")
        }
        let source = try await variedInspection(args, in: doc)
        let part = source.part
        let a: SIMD3<Double>, b: SIMD3<Double>, view: Camera
        let bodies: [EvaluatedBody]
        let size = MCPVisualFrame.size
        if let token {
            guard let frame = visualFrames.object(forKey: doc), frame.id == token, frame.evaluation == part.evaluationID else {
                throw MCPFailure("Capture a new visual_pick frame for this document.")
            }
            let x: Double = try args.required("x"), y: Double = try args.required("y")
            view = frame.camera
            let inverse = ViewportClip.preciseTransform(view.matrix(aspect: Float(size.width / size.height), relativeTo: view.center)).inverse
            func at(_ z: Double) -> SIMD3<Double> {
                let h = inverse * SIMD4(2 * x - 1, 1 - 2 * y, z, 1)
                return view.center + SIMD3(h.x, h.y, h.z) / h.w
            }
            a = at(0)
            b = at(1)
            let ids = Set(frame.bodyIDs)
            bodies = part.assembledBodies.filter { ids.contains($0.id) }
            guard bodies.count == ids.count else { throw MCPFailure("Capture the current assembly again.") }
        } else {
            (a, b) = try Self.stackSegment(args)
            bodies = try Self.stackBodies(args, in: part, all: args.optional("allBodies") ?? comparing)
            var pose = Camera()
            pose.angles = doc.camera.angles
            guard let framed = pose.framedForHD(bodies, offsets: [:], section: nil, fill: 0.85) else {
                throw MCPFailure("Choose bodies to frame.")
            }
            view = framed
        }
        func measure(_ from: SIMD3<Double>, _ to: SIMD3<Double>) async throws -> MaterialStack {
            try source.validate()
            return try await Self.measureStack(from, to, bodies: bodies, source: source, geometry: doc.geometry, diameter: diameter)
        }
        var stack = try await measure(a, b)
        if let radius {
            stack = try await stack.aligned(within: radius, measure: measure)
            try source.validate()
        }
        var info = source.details.merging(stack.report()) { _, value in value }
        info["bodyCount"] = bodies.count
        info["frameID"] = token?.uuidString
        let scoped = args.values["bodyIDs"] != nil || bodies.count != part.assembledBodies.count
        let ids = bodies.map { $0.id.description }
        if scoped || token != nil { info["bodyIDs"] = ids }
        var message: String?
        var mark: Double?
        if comparing {
            let (result, problems) = try Self.compareStack(stack, args: args)
            info["comparison"] = result
            info["problems"] = problems
            message = problems.first
            if let shift = result["largestShift"] as? Object, message != nil {
                mark = shift["measuredMM"] as? Double
            }
        } else if let passage = stack.passage {
            let tolerance: Double = try args.optional("toleranceMM") ?? 0
            guard tolerance == 0 else {
                throw MCPFailure("For radial clearance, increase diameterMM by twice the allowance and omit toleranceMM.")
            }
            var check = info.filter { ["fromMM", "toMM"].contains($0.key) }
            if scoped { check["bodyIDs"] = ids }
            check["diameterMM"] = passage.diameter
            check["toleranceMM"] = 0
            check["expected"] = [Object]()
            info["requirement"] = ["name": "Check the passage diameter", "stack": check] as Object
        } else if let tolerance: Double = try args.optional("toleranceMM") {
            var check = info.filter { ["fromMM","toMM"].contains($0.key) }
            if scoped { check["bodyIDs"] = ids }
            check["toleranceMM"] = tolerance
            check["expected"] = stack.layers.map { layer -> Object in
                ["bodyID": layer.body.description, "entryMM": layer.range.lowerBound, "exitMM": layer.range.upperBound]
            }
            info["requirement"] = ["name": stack.layers.isEmpty ? "Keep the passage clear" : "Preserve the material stack", "stack": check] as Object
        }
        guard try args.optional("includeImage") ?? true else { return (info, []) }
        do {
            let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
            let snapshot = ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(bodies, records), camera: view)
            let photo = try await ViewportPNG.image(snapshot, resolution: .viewport)
            let png = try stack.sheet(photo, view: view, issue: message, mark: mark, context: source.inspectionLabel)
            try source.validate()
            return (info, [png])
        } catch is CancellationError { throw CancellationError() }
        catch {
            try source.validate()
            info["imageUnavailable"] = error.localizedDescription
            return (info, [])
        }
    }
}

private extension MaterialStack {
    @MainActor func sheet(_ photo: CGImage, view: Camera, issue: String?, mark: Double?, context: String?) throws -> Data {
        guard let c = CGContext(data: nil, width: 1920, height: 1180, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ViewportPNG.Failure.encode }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        func ink(_ rgb: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        let page = ink(0x08101B), card = ink(0x101E2C), muted = ink(0xAABDD2), aqua = ink(0x55E8D7)
        let coral = ink(0xFF8069), amber = ink(0xFFBF68)
        let palette = [aqua, amber, ink(0x81AFFF), ink(0xD5A1FF), ink(0xAFCF71), ink(0xF991B3)]
        func block(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: NSColor) {
            color.setFill()
            CGRect(x: x, y: y, width: w, height: h).fill()
        }
        func label(_ text: String, _ x: Double, _ y: Double, _ width: Double, _ size: Double, _ color: NSColor,
                   _ alignment: NSTextAlignment = .left) {
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            style.lineBreakMode = .byTruncatingTail
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
            (text as NSString).draw(in: CGRect(x: x, y: y, width: width, height: size * 1.45),
                                    withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }
        func mm(_ n: Double) -> String { StudySheet.number(abs(n) < 1e-7 ? 0 : n) }
        block(0, 0, 1920, 1180, page)
        block(40, 318, 1096, 710, card)
        block(1160, 318, 720, 710, card)
        block(40, 40, 1840, 254, card)
        label("MACCAD    /    SOLID INSPECTION" + (context.map { "    /    " + $0 } ?? ""), 40, 1106, 940, 22, aqua)
        let title = alignment == nil ? "Passage diameter" : "Passage alignment"
        label(passage == nil ? "Material along the probe" : title, 40, 1039, 1040, 48, .white)
        let totalGap = gaps.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
        let fields: [(String, Double)] = if let p = passage {
            [("Requested", p.diameter), ("Limiting diameter", 2 * p.radius), ("Radial margin", p.margin)]
        } else { [("Material", material), ("Internal gaps", totalGap), ("Overlap", overlap)] }
        for (i, field) in fields.enumerated() {
            let x = 1040.0 + 286 * Double(i)
            label(field.0, x, 1106, 264, 22, muted, .right)
            let color = i == 2 && (passage.map { !$0.fits } ?? (overlap > 1e-7)) ? coral : NSColor.white
            label(mm(field.1) + " mm", x, 1049, 264, 32, color, .right)
        }

        let rect = CGRect(x: 40, y: 411.5, width: 1096, height: 616.5)
        c.interpolationQuality = .high
        c.draw(photo, in: rect)
        let transform = ViewportClip.preciseTransform(view.matrix(aspect: 16.0 / 9, relativeTo: view.center))
        func clip(_ p: SIMD3<Double>) -> SIMD4<Double> { transform * SIMD4(p - view.center, 1) }
        func screen(_ p: SIMD4<Double>) -> CGPoint {
            CGPoint(x: rect.midX + rect.width * p.x / p.w / 2, y: rect.midY + rect.height * p.y / p.w / 2)
        }
        let trace = ViewportClip.segment(clip(start), clip(end), against: Array(ViewportClip.frustum.prefix(4)))
        if let (u, v) = trace {
            let a = screen(u), b = screen(v)
            c.saveGState()
            c.clip(to: rect)
            let point = hypot(a.x - b.x, a.y - b.y) < 2
            c.setLineCap(.round)
            for (stroke, width) in [(page, 7.0), (aqua, 3.0)] {
                c.setLineWidth(width)
                c.setStrokeColor(stroke.cgColor)
                if point {
                    c.strokeEllipse(in: CGRect(x: a.x - 16, y: a.y - 16, width: 32, height: 32))
                    for sign in [-1.0,1.0] {
                        c.move(to: CGPoint(x: a.x + sign * 8, y: a.y))
                        c.addLine(to: CGPoint(x: a.x + sign * 31, y: a.y))
                        c.move(to: CGPoint(x: a.x, y: a.y + sign * 8))
                        c.addLine(to: CGPoint(x: a.x, y: a.y + sign * 31))
                    }
                } else {
                    c.move(to: a)
                    c.addLine(to: b)
                    let angle = atan2(b.y-a.y, b.x-a.x)
                    for offset in [-0.42, 0.42] {
                        c.move(to: b)
                        c.addLine(to: CGPoint(x: b.x - cos(angle + offset)*21, y: b.y - sin(angle + offset)*21))
                    }
                }
                c.strokePath()
            }
            if let p = passage {
                let pin = clip(p.axis)
                if pin.w > 0 {
                    let pt = screen(pin)
                    let color = p.fits ? (p.status == "touching" ? amber : aqua) : coral
                    c.setLineWidth(4)
                    c.setStrokeColor(page.cgColor)
                    c.setFillColor(color.cgColor)
                    let dot = CGRect(x: pt.x-12, y: pt.y-12, width: 24, height: 24)
                    c.fillEllipse(in: dot)
                    c.strokeEllipse(in: dot)
                }
            }
            c.restoreGState()
        }
        if let p = passage {
            let accent = !p.fits ? coral : p.status == "touching" ? amber : aqua
            let status = switch p.status {
            case "blocked": "Blocked"
            case "tooNarrow": "Too narrow"
            case "touching": "At contact"
            default: "Clear"
            }
            label("Limiting body", 70, 343, 270, 24, muted)
            label(p.name, 346, 341, 760, 28, .white, .right)
            label(status, 1192, 944, 640, 36, accent, .center)
            label("Diameter comparison", 1192, 902, 640, 23, muted, .center)
            let center = CGPoint(x: 1520, y: 661)
            let factor = 199 / max(p.radius, p.diameter / 2)
            c.saveGState()
            c.setLineWidth(2)
            c.setStrokeColor(ink(0x364A62).cgColor)
            for r in [50.0, 100, 150, 200] {
                c.strokeEllipse(in: CGRect(x: center.x-r, y: center.y-r, width: 2*r, height: 2*r))
            }
            let r = p.diameter * factor / 2
            c.setFillColor(accent.withAlphaComponent(0.18).cgColor)
            c.setStrokeColor(accent.cgColor)
            c.setLineWidth(6)
            let circle = CGRect(x: center.x-r, y: center.y-r, width: 2*r, height: 2*r)
            c.fillEllipse(in: circle)
            c.strokeEllipse(in: circle)
            let limit = p.radius * factor
            c.setLineDash(phase: 0, lengths: [10, 9])
            c.setLineWidth(3)
            c.setStrokeColor(NSColor.white.cgColor)
            c.strokeEllipse(in: CGRect(x: center.x-limit, y: center.y-limit, width: 2*limit, height: 2*limit))
            c.restoreGState()
            label("Ø" + mm(p.diameter), 1200, 626, 640, 46, .white, .center)
            label("Solid   /   Requested", 1192, 390, 650, 24, accent, .center)
            label("Dashed   /   Available", 1192, 347, 650, 24, .white, .center)
            if let a = alignment {
                let coordinates = [a.offset.x, a.offset.y, a.offset.z].map(mm).joined(separator: ",  ")
                label("Parallel shift    " + mm(simd_length(a.offset)) + " mm", 80, 210, 900, 30, .white)
                label("XYZ    " + coordinates + " mm", 80, 144, 880, 27, aqua)
                let note = a.converged ? "Within 0.001 mm on diameter" : "Search limit reached"
                label("\(a.probes) probes    /    " + note, 80, 75, 900, 23, a.converged ? muted : amber)
                let scale = 898 / max(2 * p.radius, p.diameter)
                for (index, limit) in [a.initial.radius, p.radius].enumerated() {
                    let y = 215.0 - 81 * Double(index)
                    label(index == 0 ? "Original" : "Selected", 926, y-10, 220, 23, muted)
                    label("Ø" + mm(2 * limit), 1530, y-12, 294, 24, .white, .right)
                    block(926, y-31, 898, 9, ink(0x425771))
                    block(926, y-31, 2 * limit * scale, 9, index == 0 ? muted : accent)
                }
            } else {
                let station = max(0, min(length, simd_dot(p.axis - start, direction)))
                label("Limiting point   /   " + mm(station) + " mm from start", 80, 211, 1280, 28, .white)
                label("Round ends", 1400, 215, 440, 24, muted, .right)
                block(80, 145, 1760, 12, ink(0x425771))
                let location = 80 + 1760 * station / length
                block(80, 145, location - 80, 12, accent)
                c.setFillColor(accent.cgColor)
                c.fillEllipse(in: CGRect(x: location-15, y: 136, width: 30, height: 30))
                for (i, point) in [start, end].enumerated() {
                    let coordinates = [point.x, point.y, point.z].map(mm).joined(separator: ", ")
                    label((i == 0 ? "Start   " : "End   ") + coordinates, 80 + 880 * Double(i), 68, 880, 24, muted, i == 0 ? .left : .right)
                }
            }
        } else {
            var shades = [CADID: NSColor]()
            for layer in layers where shades[layer.body] == nil {
                shades[layer.body] = palette[shades.count % palette.count]
            }
            let bodies = shades.count == 1 ? "1 body" : "\(shades.count) bodies"
            let spans = layers.count == 1 ? "1 material span" : "\(layers.count) material spans"
            if let issue {
                label(issue, 70, 343, 1036, 25, coral)
            } else {
                label(trace == nil ? "Probe outside this view" : "Studio   /   Probe location", 70, 344, 480, 24, muted)
                label(bodies + "   ·   " + spans, 556, 344, 548, 24, .white, .right)
            }

            let limit = 11
            let ordered = layers.enumerated().map { (interval: $0.element.range, index: Optional($0.offset)) }
                + gaps.map { (interval: $0, index: nil as Int?) }
            let rows = ordered.sorted { $0.interval.lowerBound < $1.interval.lowerBound }
            label("Along the line", 1192, 949, 372, 32, .white)
            label("Thickness · mm", 1570, 953, 277, 23, muted, .right)
            if rows.isEmpty { label("No material on this line", 1192, 830, 620, 29, muted) }
            for (i, row) in rows.prefix(limit).enumerated() {
                let y = 889.0 - 48 * Double(i)
                let gap = row.index == nil
                let color = row.index.flatMap { shades[layers[$0].body] } ?? muted
                let title = row.index.map { layers[$0].name } ?? "Gap"
                block(1194, y + 8, 12, 20, color)
                label(title, 1226, y, 387, 25, gap ? muted : .white)
                label(mm(row.interval.upperBound - row.interval.lowerBound), 1620, y, 226, 25, color, .right)
            }
            let scope = rows.count > limit ? "First \(limit) of \(rows.count) intervals   ·   Full list in data" : "Gaps are measured only along this line"
            label(scope, 1192, 339, 656, 21, muted)

            let low = layers.first?.range.lowerBound ?? 0
            let high = layers.map(\.range.upperBound).max() ?? length
            func x(_ distance: Double) -> Double { 80 + 1760 * (distance - low) / (high - low) }
            label("Depth from probe start   /   mm", 80, 218, 862, 26, .white)
            label("Start     →     End", 1180, 220, 660, 23, muted, .right)
            block(80, 131, 1760, 56, ink(0x25394A))
            var last = 0.0
            for layer in layers {
                let a = layer.range.lowerBound, b = layer.range.upperBound
                let left = x(a), right = x(b)
                block(left, 131, max(1, right - left), 56, shades[layer.body] ?? muted)
                if min(last, b) - a > 1e-7 { block(left, 131, max(1, x(min(last, b)) - left), 56, coral) }
                last = max(last, b)
            }
            if let mark {
                let at = x(mark)
                block(at - 5, 126, 10, 66, page)
                block(at - 2, 126, 4, 66, coral)
                c.setFillColor(coral.cgColor)
                c.move(to: CGPoint(x: at, y: 192))
                c.addLine(to: CGPoint(x: at - 13, y: 211))
                c.addLine(to: CGPoint(x: at + 13, y: 211))
                c.fillPath()
            }
            for n in 0...8 {
                let t = Double(n) / 8, d = (1-t)*low + high*t
                let u = x(d)
                block(u, 112, 1.5, 12, muted)
                label(mm(d), n == 0 ? u : n == 8 ? u-204 : u-102, 65, 204, 23, muted, n == 0 ? .left : n == 8 ? .right : .center)
            }
        }
        guard let image = c.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw ViewportPNG.Failure.encode }
        return png
    }
}
