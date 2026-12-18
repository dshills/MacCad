import AppKit
import MacCadCore
import MacCadSketch
import simd

/// Intersect only boxes that meet the finite line. Keep the distances in
/// millimetres from the first point even if that point is inside material.
struct MaterialStack {
    private static func vec(_ p: SIMD3<Double>) -> [Double] { [p.x, p.y, p.z] }

    struct Passage {
        let diameter, radius: Double; let id: CADID; let name: String; let axis, wall: SIMD3<Double>
        var margin: Double { radius - diameter / 2 }
        var fits: Bool { margin >= -1e-7 }
        var status: String { radius <= 1e-7 ? "blocked" : !fits ? "tooNarrow" : margin <= 1e-7 ? "touching" : "clear" }
        @MainActor var object: MacCadMCP.Object {
            ["status": status, "passed": fits, "diameterMM": diameter, "limitingDiameterMM": radius * 2,
             "radialMarginMM": margin, "bodyID": id.description, "name": name, "axisPointMM": MaterialStack.vec(axis),
             "bodyPointMM": MaterialStack.vec(wall), "endShape": "round"]
        }
    }

    struct Layer { let body: CADID; let name: String; let range: ClosedRange<Double> }

    var passage: Passage?; var alignment: Alignment?
    let start, end: SIMD3<Double>; let layers: [Layer]; let gaps: [ClosedRange<Double>]; let material, overlap: Double
    var length: Double { simd_distance(start, end) }
    var direction: SIMD3<Double> { (end - start) / length }

    init(start: SIMD3<Double>, end: SIMD3<Double>, layers: [Layer]) {
        self.start = start; self.end = end
        let ordered = layers.sorted {
            ($0.range.lowerBound, $0.range.upperBound, $0.body.description) <
            ($1.range.lowerBound, $1.range.upperBound, $1.body.description)
        }
        self.layers = ordered
        var spaces = [ClosedRange<Double>](), front = 0.0, filled = 0.0, shared = 0.0, prevShared = 0.0
        for (i, layer) in ordered.enumerated() {
            let a = layer.range.lowerBound, b = layer.range.upperBound
            if i > 0 && a - front > 1e-7 { spaces.append(front...a) }
            // Count each interval covered by two or more bodies just once.
            let overlapEnd = min(front, b)
            shared += max(0, overlapEnd - max(a, prevShared)); prevShared = max(prevShared, overlapEnd)
            filled += max(0, b - max(a, front)); front = max(front, b)
        }
        gaps = spaces; material = filled; overlap = shared
    }

    static func intersects(_ low: SIMD3<Double>, _ high: SIMD3<Double>, from a: SIMD3<Double>, to b: SIMD3<Double>) -> Bool {
        var enter = 0.0, exit = 1.0
        for n in 0..<3 {
            let u = low[n] - 1e-5 - a[n], v = high[n] + 1e-5 - a[n], d = b[n] - a[n]
            if d == 0 { if u > 0 || v < 0 { return false } }
            else { enter = max(enter, min(u / d, v / d)); exit = min(exit, max(u / d, v / d)); if enter > exit { return false } }
        }
        return true
    }

    @MainActor func report() -> MacCadMCP.Object {
        func interval(_ r: ClosedRange<Double>) -> MacCadMCP.Object {
            ["entryMM": r.lowerBound, "exitMM": r.upperBound, "lengthMM": r.upperBound - r.lowerBound,
             "fromMM": Self.vec(start + direction * r.lowerBound), "toMM": Self.vec(start + direction * r.upperBound)]
        }
        var result: MacCadMCP.Object = ["fromMM": Self.vec(start), "toMM": Self.vec(end), "lengthMM": length]
        if let passage { result["passage"] = passage.object; result["alignment"] = alignment?.object; return result }
        return result.merging(["materialMM": material, "overlapMM": overlap, "internalGaps": gaps.map(interval),
                               "layers": layers.map { interval($0.range).merging(["bodyID": $0.body.description, "name": $0.name]) { _, v in v } }]) { _, v in v }
    }
}

extension MacCadMCP {
    static var stackFields: Object {
        let span = modelingObject(["entryMM": number, "exitMM": number, "bodyID": string], requiring: ["entryMM", "exitMM", "bodyID"])
        return ["fromMM": xyz, "toMM": xyz, "bodyIDs": strings, "toleranceMM": range(0...100_000),
                "diameterMM": range(0.001...200_000), "expected": array(span, max: 512)]
    }

    static var stackRequirement: Object { modelingObject(stackFields, requiring: ["fromMM", "toMM", "toleranceMM", "expected"]) }

    static var probeStackTool: Tool {
        let options: Object = ["revision": integer, "frameID": string, "x": range(0...1), "y": range(0...1),
                               "allBodies": boolean, "includeImage": boolean, "planId": string,
                               "searchRadiusMM": range(0.001...100_000), "studyID": string, "index": integer,
                               "cornerIndex": integer, "configurationID": string, "variation": variationSchema]
        return tool("probe_stack", "Measure walls, buried parts and internal gaps along one line, using solid intersections. Supply a visual_pick frameID and normalized x,y for its original camera and scope, OR fromMM and toMM world XYZ points for a finite segment through visible bodies or explicit bodyIDs. Use allBodies true to include hidden solids. Instead of counting layers, use diameterMM to test a round-ended gauge along the segment, returning its limiting diameter and radial margin. With diameterMM, add searchRadiusMM to maximize clearance by moving the segment parallel to itself within a perpendicular disk (up to 24 probes). Check alignment.converged. The returned requirement locks the best measured axis. Supply toleranceMM to get a reusable requirement locking each entry and exit, or keeping an empty line clear. Replay the returned stack including expected to compare with the original crossings. World probes also support planId, studyID/index, cornerIndex and variation. Distances run from the first point. A line gap is not a minimum clearance. Include a PNG by default.",
                    stackFields.merging(options) { _, v in v }, requiring: ["revision"], readOnly: true)
    }

    private static func stackSegment(_ args: Arguments) throws -> (SIMD3<Double>, SIMD3<Double>) {
        func pt(_ key: String) throws -> SIMD3<Double> {
            let v: [Double] = try args.required(key); guard v.count == 3 else { throw MCPFailure("Use XYZ coordinates in millimetres.") }; return SIMD3(v)
        }
        return try (pt("fromMM"), pt("toMM"))
    }

    private static func stackBodies(_ args: Arguments, in part: PartEvaluation, all: Bool) throws -> [EvaluatedBody] {
        guard let requested: [CADID] = try args.optional("bodyIDs") else { return all ? part.assembledBodies : part.visibleAssembledBodies }
        guard !args.has("allBodies") else { throw MCPFailure("Choose allBodies or a bodyIDs list.") }
        let ids = Set(requested), bodies = part.assembledBodies.filter { ids.contains($0.id) }
        guard !bodies.isEmpty, requested.count == bodies.count else { throw MCPFailure("Choose distinct assembled bodies.") }
        return bodies
    }

    private static func measureStack(_ a: SIMD3<Double>, _ b: SIMD3<Double>, bodies: [EvaluatedBody],
                                     source: InspectionSource, geometry: GeometryService, diameter: Double?) async throws -> MaterialStack {
        guard !bodies.isEmpty else { throw MCPFailure("Choose a nonempty assembly for the line probe.") }
        guard simd_distance(a, b) >= 0.001, (0..<3).allSatisfy({ max(abs(a[$0]), abs(b[$0])) <= 1e7 }) else {
            throw MCPFailure("Use points at least 0.001 mm apart and within ±10 million mm.")
        }
        let records = bodyRecords(in: source.part)
        func run<T>(for body: EvaluatedBody, _ work: () async throws -> T) async throws -> (String, T) {
            try source.validate()
            let name = records[body.id]?.name ?? body.id.description
            do { return (name, try await work()) }
            catch is CancellationError { throw CancellationError() }
            catch { throw MCPFailure("\(name) — \(error.localizedDescription)") }
        }
        var stack: MaterialStack
        if let diameter {
            guard (0.001...200_000).contains(diameter) else { throw MCPFailure("Use a diameter of 0.001–200000 mm.") }
            stack = MaterialStack(start: a, end: b, layers: [])
            let low = simd_min(a, b), high = simd_max(a, b)
            let candidates = bodies.map { (simd_length(simd_max(SIMD3<Double>.zero, simd_max(low - $0.scene.properties.maximum, $0.scene.properties.minimum - high))), $0) }
                .sorted { $0.0 < $1.0 }
            for (lower, body) in candidates {
                if let best = stack.passage, lower > best.radius + 1e-5 { break }
                let (name, hit) = try await run(for: body) { try await geometry.segmentClearance(of: body.scene.solid, from: a, to: b) }
                if let current = stack.passage, current.radius <= hit.distance + 1e-9 { continue }
                stack.passage = .init(diameter: diameter, radius: hit.distance, id: body.id, name: name, axis: hit.axis, wall: hit.wall)
            }
        } else {
            var layers = [MaterialStack.Layer]()
            for body in bodies where MaterialStack.intersects(body.scene.properties.minimum, body.scene.properties.maximum, from: a, to: b) {
                let (name, spans) = try await run(for: body) { try await geometry.lineSpans(of: body.scene.solid, from: a, to: b) }
                guard layers.count + spans.count <= 512 else { throw MCPFailure("Narrow the probe to at most 512 material intervals.") }
                layers += spans.map { .init(body: body.id, name: name, range: $0) }
            }
            stack = MaterialStack(start: a, end: b, layers: layers)
        }
        try source.validate()
        return stack
    }

    /// Compare the ordered boundary crossings, including repeated walls of
    /// the same solid. Total thickness alone cannot detect a shifted bore.
    static func checkStack(_ args: Arguments, source: InspectionSource, geometry: GeometryService,
                           includeReplay: Bool) async throws -> (Object, [String]) {
        let (a, b) = try stackSegment(args), bodies = try stackBodies(args, in: source.part, all: true)
        let stack = try await measureStack(a, b, bodies: bodies, source: source, geometry: geometry, diameter: args.optional("diameterMM"))
        let (result, issues) = try compareStack(stack, args: args)
        var row: Object = ["stack": result, "problems": issues]
        if includeReplay, !issues.isEmpty { row["stackInspection"] = args.values }
        return (row, issues)
    }

    private static func compareStack(_ stack: MaterialStack, args: Arguments) throws -> (Object, [String]) {
        struct Crossing: Decodable { let bodyID: CADID; let entryMM, exitMM: Double }
        let expected: [Crossing] = try args.required("expected"), tolerance: Double = try args.required("toleranceMM")
        guard (0...100_000).contains(tolerance), expected.count <= 512,
              expected.allSatisfy({ $0.entryMM >= 0 && $0.entryMM < $0.exitMM && $0.exitMM <= stack.length + 1e-7 }),
              zip(expected, expected.dropFirst()).allSatisfy({ $0.entryMM <= $1.entryMM }) else {
            throw MCPFailure("Supply ordered entry and exit distances within the probe and a tolerance of 0–100000 mm.")
        }
        if let p = stack.passage {
            guard expected.isEmpty, tolerance == 0 else {
                throw MCPFailure("A diameter check requires an empty expected list and zero boundary tolerance.")
            }
            return (["passage": p.object, "passed": p.fits],
                    p.fits ? [] : ["\(p.name) limits the passage to Ø\(StudySheet.number(2 * p.radius)) mm."])
        }
        var result: Object = ["layerCount": stack.layers.count, "expectedCount": expected.count, "materialMM": stack.material, "toleranceMM": tolerance]
        var issues = stack.layers.count == expected.count ? [String]() : ["Expected \(expected.count) material spans and found \(stack.layers.count)."]
        var worst = 0.0
        for (i, (ref, layer)) in zip(expected, stack.layers).enumerated() {
            if ref.bodyID != layer.body { issues.append("Span \(i + 1) crosses \(layer.name) in place of \(ref.bodyID)."); break }
            for (key, nom, meas) in [("entry", ref.entryMM, layer.range.lowerBound), ("exit", ref.exitMM, layer.range.upperBound)] where abs(meas - nom) > worst {
                worst = abs(meas - nom)
                result["largestShift"] = ["span": i + 1, "bodyID": layer.body.description, "name": layer.name,
                                          "boundary": key, "expectedMM": nom, "measuredMM": meas] as Object
            }
        }
        if issues.isEmpty {
            result["maxShiftMM"] = worst
            if worst > tolerance + 1e-7 { issues.append("A material boundary moved \(StudySheet.number(worst)) mm, beyond \(StudySheet.number(tolerance)) mm.") }
        } else { result["largestShift"] = nil }
        result["passed"] = issues.isEmpty
        return (result, issues)
    }

    func probeStack(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        let token: UUID? = try args.optional("frameID"), comparing = args.has("expected")
        let radius: Double? = try args.optional("searchRadiusMM"), diameter: Double? = try args.optional("diameterMM")
        if let radius, comparing || diameter == nil || !(0.001...100_000).contains(radius) {
            throw MCPFailure("Use searchRadiusMM (0.001–100000 mm) with diameterMM on a new probe only.")
        }
        if comparing && (args.has("allBodies") || token != nil || !args.has("toleranceMM")) {
            throw MCPFailure("Compare the original world segment using expected and toleranceMM. Omit allBodies and frameID.")
        }
        if token != nil {
            guard !args.hasAny(["fromMM", "toMM", "bodyIDs", "allBodies", "planId", "studyID", "index", "cornerIndex", "configurationID", "variation"]) else {
                throw MCPFailure("Use frameID with x and y only. Replay fromMM and toMM to probe a proposal.")
            }
        } else if args.hasAny(["x", "y"]) { throw MCPFailure("Capture a visual_pick frame before probing a pixel.") }
        let source = try await variedInspection(args, in: doc), part = source.part
        let a: SIMD3<Double>, b: SIMD3<Double>, view: Camera, bodies: [EvaluatedBody]
        if let token {
            guard let frame = visualFrames.object(forKey: doc), frame.id == token, frame.evaluation == part.evaluationID else {
                throw MCPFailure("Capture a new visual_pick frame for this document.")
            }
            let x: Double = try args.required("x"), y: Double = try args.required("y"), sz = MCPVisualFrame.size
            view = frame.camera
            let inv = ViewportClip.preciseTransform(view.matrix(aspect: Float(sz.width / sz.height), relativeTo: view.center)).inverse
            func at(_ z: Double) -> SIMD3<Double> { let h = inv * SIMD4(2 * x - 1, 1 - 2 * y, z, 1); return view.center + SIMD3(h.x, h.y, h.z) / h.w }
            a = at(0); b = at(1)
            let ids = Set(frame.bodyIDs); bodies = part.assembledBodies.filter { ids.contains($0.id) }
            guard bodies.count == ids.count else { throw MCPFailure("Capture the current assembly again.") }
        } else {
            (a, b) = try Self.stackSegment(args); bodies = try Self.stackBodies(args, in: part, all: args.optional("allBodies") ?? comparing)
            var pose = Camera(); pose.angles = doc.camera.angles
            guard let framed = pose.framedForHD(bodies, offsets: [:], section: nil, fill: 0.85) else { throw MCPFailure("Choose bodies to frame.") }
            view = framed
        }
        func measure(_ from: SIMD3<Double>, _ to: SIMD3<Double>) async throws -> MaterialStack {
            try source.validate()
            return try await Self.measureStack(from, to, bodies: bodies, source: source, geometry: doc.geometry, diameter: diameter)
        }
        var stack = try await measure(a, b)
        if let radius { stack = try await stack.aligned(within: radius, measure: measure); try source.validate() }
        var info = source.details.merging(stack.report()) { _, v in v }
        info["bodyCount"] = bodies.count; info["frameID"] = token?.uuidString
        let scoped = args.has("bodyIDs") || bodies.count != part.assembledBodies.count, ids = bodies.map(\.id.description)
        if scoped || token != nil { info["bodyIDs"] = ids }
        var message: String?, mark: Double?
        if comparing {
            let (result, problems) = try Self.compareStack(stack, args: args)
            info["comparison"] = result; info["problems"] = problems; message = problems.first
            if let shift = result["largestShift"] as? Object, message != nil { mark = shift["measuredMM"] as? Double }
        } else if stack.passage != nil || args.has("toleranceMM") {
            var check = info.filter { $0.key == "fromMM" || $0.key == "toMM" }
            if scoped { check["bodyIDs"] = ids }
            if let p = stack.passage {
                let tolerance: Double = try args.optional("toleranceMM") ?? 0
                guard tolerance == 0 else {
                    throw MCPFailure("For radial clearance, increase diameterMM by twice the allowance and omit toleranceMM.")
                }
                check.merge(["diameterMM": p.diameter, "toleranceMM": 0, "expected": [Object]()]) { _, v in v }
                info["requirement"] = ["name": "Check the passage diameter", "stack": check] as Object
            } else if let tolerance: Double = try args.optional("toleranceMM") {
                check["toleranceMM"] = tolerance
                check["expected"] = stack.layers.map { ["bodyID": $0.body.description, "entryMM": $0.range.lowerBound, "exitMM": $0.range.upperBound] as Object }
                info["requirement"] = ["name": stack.layers.isEmpty ? "Keep the passage clear" : "Preserve the material stack", "stack": check] as Object
            }
        }
        guard try args.optional("includeImage") ?? true else { return (info, []) }
        do {
            let snapshot = ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(bodies, Self.bodyRecords(in: part)), camera: view)
            let png = try stack.sheet(try await ViewportPNG.image(snapshot, resolution: .viewport),
                                      view: view, issue: message, mark: mark, context: source.inspectionLabel)
            try source.validate(); return (info, [png])
        } catch is CancellationError { throw CancellationError() }
        catch { try source.validate(); info["imageUnavailable"] = error.localizedDescription; return (info, []) }
    }
}

private extension MaterialStack {
    @MainActor func sheet(_ photo: CGImage, view: Camera, issue: String?, mark: Double?, context: String?) throws -> Data {
        try mcpRenderPNG(width: 1920, height: 1180) { c in
            func ink(_ rgb: Int) -> NSColor {
                NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
            }
            let page = ink(0x08101B), card = ink(0x101E2C), muted = ink(0xAABDD2), aqua = ink(0x55E8D7)
            let coral = ink(0xFF8069), amber = ink(0xFFBF68)
            let palette = [aqua, amber, ink(0x81AFFF), ink(0xD5A1FF), ink(0xAFCF71), ink(0xF991B3)]
            func block(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: NSColor) { color.setFill(); CGRect(x: x, y: y, width: w, height: h).fill() }
            func disc(_ p: CGPoint, _ r: Double, fill: NSColor? = nil, stroke: NSColor? = nil, width: CGFloat = 0) {
                let box = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
                if let fill { c.setFillColor(fill.cgColor); c.fillEllipse(in: box) }
                if let stroke { c.setStrokeColor(stroke.cgColor); c.setLineWidth(width); c.strokeEllipse(in: box) }
            }
            func seg(_ a: CGPoint, _ b: CGPoint) { c.move(to: a); c.addLine(to: b) }
            func label(_ text: String, _ x: Double, _ y: Double, _ w: Double, _ sz: Double, _ color: NSColor, _ align: NSTextAlignment = .left) {
                mcpDrawLabel(text, in: CGRect(x: x, y: y, width: w, height: sz * 1.45),
                             font: .monospacedDigitSystemFont(ofSize: sz, weight: .semibold), color: color, align: align)
            }
            func mm(_ n: Double) -> String { StudySheet.number(abs(n) < 1e-7 ? 0 : n) }
            func coords(_ p: SIMD3<Double>, _ sep: String) -> String { [p.x, p.y, p.z].map(mm).joined(separator: sep) }
            block(0, 0, 1920, 1180, page); block(40, 318, 1096, 710, card); block(1160, 318, 720, 710, card); block(40, 40, 1840, 254, card)
            label("MACCAD    /    SOLID INSPECTION" + (context.map { "    /    " + $0 } ?? ""), 40, 1106, 940, 22, aqua)
            label(passage == nil ? "Material along the probe" : alignment == nil ? "Passage diameter" : "Passage alignment", 40, 1039, 1040, 48, .white)
            let totalGap = gaps.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
            let fields: [(String, Double)] = passage.map { [("Requested", $0.diameter), ("Limiting diameter", 2 * $0.radius), ("Radial margin", $0.margin)] }
                ?? [("Material", material), ("Internal gaps", totalGap), ("Overlap", overlap)]
            for (i, f) in fields.enumerated() {
                let x = 1040.0 + 286 * Double(i)
                label(f.0, x, 1106, 264, 22, muted, .right)
                label(mm(f.1) + " mm", x, 1049, 264, 32, i == 2 && (passage.map { !$0.fits } ?? (overlap > 1e-7)) ? coral : .white, .right)
            }
            let rect = CGRect(x: 40, y: 411.5, width: 1096, height: 616.5)
            c.interpolationQuality = .high; c.draw(photo, in: rect)
            let xform = ViewportClip.preciseTransform(view.matrix(aspect: 16.0 / 9, relativeTo: view.center))
            func clip(_ p: SIMD3<Double>) -> SIMD4<Double> { xform * SIMD4(p - view.center, 1) }
            func screen(_ p: SIMD4<Double>) -> CGPoint { CGPoint(x: rect.midX + rect.width * p.x / p.w / 2, y: rect.midY + rect.height * p.y / p.w / 2) }
            let trace = ViewportClip.segment(clip(start), clip(end), against: Array(ViewportClip.frustum.prefix(4)))
            if let (u, v) = trace {
                let a = screen(u), b = screen(v), point = hypot(a.x - b.x, a.y - b.y) < 2
                c.saveGState(); c.clip(to: rect); c.setLineCap(.round)
                for (stroke, width) in [(page, 7.0), (aqua, 3.0)] {
                    c.setLineWidth(width); c.setStrokeColor(stroke.cgColor)
                    if point {
                        c.strokeEllipse(in: CGRect(x: a.x - 16, y: a.y - 16, width: 32, height: 32))
                        for s in [-1.0, 1.0] {
                            seg(CGPoint(x: a.x + s * 8, y: a.y), CGPoint(x: a.x + s * 31, y: a.y))
                            seg(CGPoint(x: a.x, y: a.y + s * 8), CGPoint(x: a.x, y: a.y + s * 31))
                        }
                    } else {
                        seg(a, b); let angle = atan2(b.y - a.y, b.x - a.x)
                        for o in [-0.42, 0.42] { seg(b, CGPoint(x: b.x - cos(angle + o) * 21, y: b.y - sin(angle + o) * 21)) }
                    }
                    c.strokePath()
                }
                if let p = passage, case let pin = clip(p.axis), pin.w > 0 {
                    disc(screen(pin), 12, fill: p.fits ? (p.status == "touching" ? amber : aqua) : coral, stroke: page, width: 4)
                }
                c.restoreGState()
            }
            if let p = passage {
                let accent = !p.fits ? coral : p.status == "touching" ? amber : aqua
                let status = switch p.status { case "blocked": "Blocked"; case "tooNarrow": "Too narrow"; case "touching": "At contact"; default: "Clear" }
                label("Limiting body", 70, 343, 270, 24, muted); label(p.name, 346, 341, 760, 28, .white, .right)
                label(status, 1192, 944, 640, 36, accent, .center); label("Diameter comparison", 1192, 902, 640, 23, muted, .center)
                let center = CGPoint(x: 1520, y: 661), factor = 199 / max(p.radius, p.diameter / 2)
                c.saveGState()
                for r in [50.0, 100, 150, 200] { disc(center, r, stroke: ink(0x364A62), width: 2) }
                disc(center, p.diameter * factor / 2, fill: accent.withAlphaComponent(0.18), stroke: accent, width: 6)
                c.setLineDash(phase: 0, lengths: [10, 9]); disc(center, p.radius * factor, stroke: .white, width: 3)
                c.restoreGState()
                label("Ø" + mm(p.diameter), 1200, 626, 640, 46, .white, .center)
                label("Solid   /   Requested", 1192, 390, 650, 24, accent, .center)
                label("Dashed   /   Available", 1192, 347, 650, 24, .white, .center)
                if let a = alignment {
                    label("Parallel shift    " + mm(simd_length(a.offset)) + " mm", 80, 210, 900, 30, .white)
                    label("XYZ    " + coords(a.offset, ",  ") + " mm", 80, 144, 880, 27, aqua)
                    label("\(a.probes) probes    /    " + (a.converged ? "Within 0.001 mm on diameter" : "Search limit reached"),
                          80, 75, 900, 23, a.converged ? muted : amber)
                    let scale = 898 / max(2 * p.radius, p.diameter)
                    for (i, limit) in [a.initial.radius, p.radius].enumerated() {
                        let y = 215.0 - 81 * Double(i)
                        label(i == 0 ? "Original" : "Selected", 926, y - 10, 220, 23, muted)
                        label("Ø" + mm(2 * limit), 1530, y - 12, 294, 24, .white, .right)
                        block(926, y - 31, 898, 9, ink(0x425771)); block(926, y - 31, 2 * limit * scale, 9, i == 0 ? muted : accent)
                    }
                } else {
                    let station = max(0, min(length, simd_dot(p.axis - start, direction))), loc = 80 + 1760 * station / length
                    label("Limiting point   /   " + mm(station) + " mm from start", 80, 211, 1280, 28, .white)
                    label("Round ends", 1400, 215, 440, 24, muted, .right)
                    block(80, 145, 1760, 12, ink(0x425771)); block(80, 145, loc - 80, 12, accent)
                    disc(CGPoint(x: loc, y: 151), 15, fill: accent)
                    for (i, pt) in [start, end].enumerated() {
                        label((i == 0 ? "Start   " : "End   ") + coords(pt, ", "), 80 + 880 * Double(i), 68, 880, 24, muted, i == 0 ? .left : .right)
                    }
                }
            } else {
                var shades = [CADID: NSColor]()
                for l in layers where shades[l.body] == nil { shades[l.body] = palette[shades.count % palette.count] }
                if let issue { label(issue, 70, 343, 1036, 25, coral) }
                else {
                    label(trace == nil ? "Probe outside this view" : "Studio   /   Probe location", 70, 344, 480, 24, muted)
                    label("\(shades.count) \(shades.count == 1 ? "body" : "bodies")   ·   \(layers.count) material \(layers.count == 1 ? "span" : "spans")",
                          556, 344, 548, 24, .white, .right)
                }
                let limit = 11
                let rows = (layers.enumerated().map { (r: $0.element.range, idx: Optional($0.offset)) }
                    + gaps.map { (r: $0, idx: nil as Int?) }).sorted { $0.r.lowerBound < $1.r.lowerBound }
                label("Along the line", 1192, 949, 372, 32, .white); label("Thickness · mm", 1570, 953, 277, 23, muted, .right)
                if rows.isEmpty { label("No material on this line", 1192, 830, 620, 29, muted) }
                for (i, row) in rows.prefix(limit).enumerated() {
                    let y = 889.0 - 48 * Double(i), color = row.idx.flatMap { shades[layers[$0].body] } ?? muted
                    block(1194, y + 8, 12, 20, color)
                    label(row.idx.map { layers[$0].name } ?? "Gap", 1226, y, 387, 25, row.idx == nil ? muted : .white)
                    label(mm(row.r.upperBound - row.r.lowerBound), 1620, y, 226, 25, color, .right)
                }
                label(rows.count > limit ? "First \(limit) of \(rows.count) intervals   ·   Full list in data" : "Gaps are measured only along this line",
                      1192, 339, 656, 21, muted)
                let low = layers.first?.range.lowerBound ?? 0, high = layers.map(\.range.upperBound).max() ?? length
                func x(_ d: Double) -> Double { 80 + 1760 * (d - low) / (high - low) }
                label("Depth from probe start   /   mm", 80, 218, 862, 26, .white); label("Start     →     End", 1180, 220, 660, 23, muted, .right)
                block(80, 131, 1760, 56, ink(0x25394A))
                var last = 0.0
                for layer in layers {
                    let a = layer.range.lowerBound, b = layer.range.upperBound, left = x(a)
                    block(left, 131, max(1, x(b) - left), 56, shades[layer.body] ?? muted)
                    if min(last, b) - a > 1e-7 { block(left, 131, max(1, x(min(last, b)) - left), 56, coral) }
                    last = max(last, b)
                }
                if let mark {
                    let at = x(mark)
                    block(at - 5, 126, 10, 66, page); block(at - 2, 126, 4, 66, coral)
                    c.setFillColor(coral.cgColor)
                    c.move(to: CGPoint(x: at, y: 192)); c.addLine(to: CGPoint(x: at - 13, y: 211)); c.addLine(to: CGPoint(x: at + 13, y: 211)); c.fillPath()
                }
                for n in 0...8 {
                    let t = Double(n) / 8, d = (1 - t) * low + high * t, u = x(d)
                    block(u, 112, 1.5, 12, muted)
                    label(mm(d), n == 0 ? u : n == 8 ? u - 204 : u - 102, 65, 204, 23, muted, n == 0 ? .left : n == 8 ? .right : .center)
                }
            }
        }
    }
}
