import AppKit
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var envelopeProperties: Object {
        var fields = travelProperties
        fields.removeValue(forKey: "minimumClearanceMM")
        fields.removeValue(forKey: "clearanceBodyID")
        let xyz: Object = ["type": "array", "items": number, "minItems": 3, "maxItems": 3]
        fields["inside"] = ["anyOf": [
            modelingObject(["minimumMM": xyz, "maximumMM": xyz], requiring: ["minimumMM", "maximumMM"]),
            modelingObject(["enclosureBodyID": string], requiring: ["enclosureBodyID"])
        ]]
        fields["bodyIDs"] = strings
        fields["intervals"] = integer
        fields["clearanceMM"] = number
        return fields
    }

    static var motionEnvelopeTool: Tool {
        var fields = envelopeProperties
        fields.merge(["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
                      "configurationID": string, "variation": variationSchema, "includeImage": boolean,
                      "projection": choice(["xy", "xz", "yz"])] as Object) { _, new in new }
        return tool("motion_envelope", "Size a world-aligned guard for one saved joint axis or drive from start (default saved) to target. Includes all moving bodies unless bodyIDs specified. Adds clearanceMM on every side. Set inside to minimumMM and maximumMM XYZ corners or enclosureBodyID for a stationary axis-aligned box with one rectangular cavity. Only contained proves fit. Uses solid bounds and a conservative curvature allowance between 1–128 intervals. Full geometric stroke, even through contact. Run check_travel separately for interference. Returns dimensions and by default a PNG motion map. Supports plan, study and temporary parameter variation.",
                    fields, requiring: ["revision", "motionID", "target"], readOnly: true)
    }

    static func measureEnvelope(_ args: Arguments, source: InspectionSource, geometry: GeometryService) async throws -> (Object, MotionMap) {
        let part = source.part
        let motion = try InteractiveMotion(id: args.required("motionID"), in: part, coordinate: args.optional("axis"))
        let from = try args.optional("start") ?? motion.saved
        let to: Double = try args.required("target")
        let unit = motion.angular ? "rad" : "mm"
        let margin: Double = try args.optional("clearanceMM") ?? 0
        let ids: [CADID] = try args.optional("bodyIDs") ?? Array(motion.members)
        let included = Set(ids)
        let requestedUnit: String = try args.optional("unit") ?? unit
        guard requestedUnit == unit, (0...100_000).contains(margin),
              ids.count == included.count, included.isSubset(of: motion.members), !ids.isEmpty else {
            throw MCPFailure("Use \(unit), a clearance of 0–100000 mm and distinct moving body IDs from the selected motion.")
        }
        let count: Int = try args.optional("intervals") ?? (motion.angular ? 64 : 1)
        let space = try await MotionSpace.resolve(args, in: part, moving: motion.members, geometry: geometry)
        let rows = try await motion.occupancy(in: part, from: from, to: to, selecting: included,
                                               intervals: count, using: geometry)
        try source.validate()
        var (info, guardBox, fit) = envelopeReport(source, rows: rows, margin: margin, space: space)
        let projection: String = try args.optional("projection") ?? MotionMap.bestPlane(guardBox.size, including: fit?.axis)
        let map = MotionMap(path: .joint(motion), start: from, target: to, bounds: guardBox, clearance: margin, projection: projection, fit: fit)
        info["motionID"] = motion.id.description
        info["name"] = motion.name
        info["axis"] = motion.coordinate?.rawValue ?? "primary"
        info["unit"] = unit
        info["start"] = from
        info["target"] = to
        info["projection"] = projection
        return (info, map)
    }

    static var driveEnvelopeProperties: Object {
        envelopeProperties.filter { ["bodyIDs", "inside", "clearanceMM", "intervals"].contains($0.key) }
    }

    static var driveEnvelopeTool: Tool {
        var fields = driveEnvelopeProperties
        fields.merge(["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
                      "configurationID": string, "variation": variationSchema, "includeMembers": boolean, "includeImage": boolean,
                      "projection": choice(["xy", "xz", "yz"])] as Object) { _, new in new }
        return tool("drive_envelope", "Bound the space used by a complete saved motor drive, including followers, keyed motion and orbiting stages. Optional bodyIDs select moving parts only. Add clearanceMM on all six sides. Set inside to minimumMM and maximumMM XYZ corners or enclosureBodyID to follow a stationary axis-aligned box with one rectangular cavity. Only contained proves fit. Uses 1–128 intervals (automatic by default) within 4096 rotated bounds. Set includeMembers true for per-body dimensions. Set includeImage true for a projected path PNG with optional projection xy, xz or yz. Stationary parts and internal collisions are excluded. Supports plans, studies and variations.",
                    fields, requiring: ["revision"], readOnly: true)
    }

    static func measureDriveEnvelope(_ args: Arguments, source: InspectionSource, geometry: GeometryService)
        async throws -> (Object, MotionMap) {
        let part = source.part
        guard let drive = part.package.manifest.motorDrive else { throw MCPFailure("Save a motor first.") }
        return try await measureDriveEnvelope(args, source: source, geometry: geometry, motion: drive.resolve(in: part))
    }

    static func measureDriveEnvelope(_ args: Arguments, source: InspectionSource, geometry: GeometryService,
                                     motion: MotorDrive.Resolved) async throws -> (Object, MotionMap) {
        let part = source.part, drive = motion.drive
        let margin: Double = try args.optional("clearanceMM") ?? 0
        let ids: [CADID] = try args.optional("bodyIDs") ?? drive.stages.flatMap(\.members)
        guard (0...100_000).contains(margin), !ids.isEmpty, ids.count == Set(ids).count else {
            throw MCPFailure("Use 0–100000 mm clearance and distinct moving body IDs.")
        }
        let space = try await MotionSpace.resolve(args, in: part, moving: Set(drive.stages.flatMap(\.members)), geometry: geometry)
        let rows = try await motion.occupancy(in: part, selecting: Set(ids), intervals: args.optional("intervals"), using: geometry)
        try source.validate()
        var (info, bounds, fit) = envelopeReport(source, rows: rows, margin: margin, space: space,
                                                 members: try args.optional("includeMembers") ?? false)
        info["movingBodyCount"] = rows.count
        info["durationSeconds"] = motion.duration
        info["inputTurns"] = drive.turns
        let projection: String = try args.optional("projection") ?? MotionMap.bestPlane(bounds.size, including: fit?.axis)
        info["projection"] = projection
        return (info, MotionMap(path: .drive(motion), start: 0, target: 1, bounds: bounds,
                                clearance: margin, projection: projection, fit: fit))
    }

    private static func envelopeReport(_ source: InspectionSource, rows: [InteractiveMotion.Occupancy],
                                       margin: Double, space: MotionSpace?, members: Bool = true)
        -> (Object, InteractiveMotion.Box, MotionFit?) {
        let part = source.part
        let box = rows.dropFirst().reduce(rows[0].envelope) { $0.including($1.envelope) }
        let endpoints = rows.reduce(rows[0].start) { $0.including($1.start).including($1.end) }
        let guardBox = box.expanded(by: SIMD3(repeating: margin))
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        func vector(_ p: SIMD3<Double>) -> [Double] { [p.x, p.y, p.z] }
        func dimensions(_ bounds: InteractiveMotion.Box) -> Object {
            ["minimumMM": vector(bounds.minimum), "maximumMM": vector(bounds.maximum),
             "centerMM": vector(bounds.center), "sizeMM": vector(bounds.size)]
        }
        let fit = space.map { MotionFit(inside: $0, rows: rows, margin: margin) }
        var info = source.details
        info["clearanceMM"] = margin
        info["endpoints"] = dimensions(endpoints)
        info["sweptBounds"] = dimensions(box)
        info["guardInterior"] = dimensions(guardBox)
        info["interferenceChecked"] = false
        if members {
            info["members"] = rows.map { row -> Object in
                ["bodyID": row.id.description, "name": records[row.id]?.name ?? row.id.description,
                 "intervals": row.intervals, "curvatureAllowanceMM": vector(row.curvatureAllowance),
                 "sampled": dimensions(row.sampled), "sweptBounds": dimensions(row.envelope)]
            }
        }
        if let fit {
            if let id = fit.space.enclosure {
                info["enclosure"] = ["bodyID": id.description, "name": records[id]?.name ?? id.description,
                                     "minimumMM": vector(fit.space.low), "maximumMM": vector(fit.space.high),
                                     "sizeMM": vector(fit.space.high - fit.space.low)] as Object
            }
            var result = fit.object
            result["body"] = records[fit.bodyID]?.name ?? fit.bodyID.description
            info["fit"] = result
        }
        return (info, guardBox, fit)
    }

    func motionEnvelope(_ args: Arguments, in doc: SceneDocument, motor: Bool = false) async throws -> (Object, [Data]) {
        let source = try await variedInspection(args, in: doc)
        let camera = doc.camera
        let (report, map) = if motor {
            try await Self.measureDriveEnvelope(args, source: source, geometry: doc.geometry)
        } else {
            try await Self.measureEnvelope(args, source: source, geometry: doc.geometry)
        }
        guard try args.optional("includeImage") ?? !motor else { return (report, []) }
        var info = report
        do {
            let part = source.part
            let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
            let included = Set(try args.optional("bodyIDs") ?? map.path.members)
            let members = part.assembledBodies.filter { included.contains($0.id) }
            let visible = part.assembledBodies.filter { included.contains($0.id) || records[$0.id]?.visible == true }
            guard let view = camera.framedForHD(visible, offsets: [:], section: nil, fill: 0.88) else {
                throw MCPFailure("Unable to frame the assembly.")
            }
            let frame = ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(visible, records), camera: view)
            let photo = try await ViewportPNG.image(frame, resolution: .viewport)
            let trace = try await map.trace(members)
            try source.validate()
            let scope = members.count == 1 ? records[members[0].id]?.name ?? "Moving body" : "\(members.count) moving bodies"
            let label = (source.inspectionLabel).map { "   /   " + $0 } ?? ""
            let limiting = map.fit.flatMap { records[$0.bodyID]?.name }
            let png = try map.sheet(photo, trace: trace, scope: scope + label, limiting: limiting)
            return (info, [png])
        } catch is CancellationError { throw CancellationError() }
        catch {
            try source.validate()
            info["imageUnavailable"] = error.localizedDescription
            return (info, [])
        }
    }
}

struct MotionSpace: Sendable {
    let low, high: SIMD3<Double>
    let enclosure: CADID?

    /// Derive the cavity anew from the assembled B-rep, including in previews and
    /// tolerance corners. A bounding box alone could silently hide a boss or a rib.
    @MainActor static func resolve(_ args: MacCadMCP.Arguments, in part: PartEvaluation, moving: Set<CADID>,
                                   geometry: GeometryService) async throws -> MotionSpace? {
        guard args.values["inside"] != nil else { return nil }
        let box = MacCadMCP.Arguments(values: try args.object("inside"))
        guard let id: CADID = try box.optional("enclosureBodyID") else { return try MotionSpace(args) }
        guard box.values.count == 1, !moving.contains(id), let version = part.active[id],
              let body = part.assembledBody(version), body.scene.properties.solidCount == 1 else {
            throw MCPFailure("Choose one stationary enclosure body and omit explicit corners.")
        }
        return try await MotionSpace(enclosure: body, geometry: geometry)
    }

    init(enclosure body: EvaluatedBody, geometry: GeometryService) async throws {
        func stock(_ bounds: SolidProperties) async throws -> Solid {
            let size = bounds.maximum - bounds.minimum
            let solid = try await geometry.box(width: size.x, depth: size.y, height: size.z)
            return try await geometry.transform(solid, by: .init(translation: bounds.minimum))
        }
        let outer = try await stock(body.scene.properties)
        let missing = try await geometry.materialDifference(outer, minus: body.scene.solid, includeMesh: false)
        let unsupported = MCPFailure("Use an axis-aligned box with one rectangular cavity. For holes, ribs or rounded walls, specify the available corners.")
        guard let inner = missing.properties, inner.solidCount == 1 else { throw unsupported }
        let cavity = try await stock(inner)
        let expected = try await geometry.cut(outer, with: [cavity])
        let extra = try await geometry.materialDifference(body.scene.solid, minus: expected, includeMesh: false)
        let absent = try await geometry.materialDifference(expected, minus: body.scene.solid, includeMesh: false)
        guard extra.properties == nil, absent.properties == nil else { throw unsupported }
        low = inner.minimum
        high = inner.maximum
        enclosure = body.id
    }

    @MainActor init?(_ args: MacCadMCP.Arguments) throws {
        guard args.values["inside"] != nil else { return nil }
        let box = MacCadMCP.Arguments(values: try args.object("inside"))
        let a: [Double] = try box.required("minimumMM"), b: [Double] = try box.required("maximumMM")
        guard a.count == 3, b.count == 3, zip(a, b).allSatisfy({ abs($0) <= 1e9 && abs($1) <= 1e9 && $0 < $1 }) else {
            throw MCPFailure("Use two XYZ corners within ±1 billion mm. Each minimum must be less than its maximum.")
        }
        low = SIMD3(a)
        high = SIMD3(b)
        enclosure = nil
    }
}

/// A padded bound crossing a wall is inconclusive unless a measured pose
/// also crosses it. Keep the worst measured and conservative margins apart.
struct MotionFit: Sendable {
    let space: MotionSpace
    let axis: Int
    let upper: Bool
    let bodyID: CADID
    let slack, sampledSlack: Double
    let margins: [Double]
    let measuredMargins: [Double]
    var face: String { (upper ? "+" : "-") + ["X", "Y", "Z"][axis] }
    var status: String { slack >= 0 ? "contained" : sampledSlack < 0 ? "outside" : "unresolved" }

    init(inside: MotionSpace, rows: [InteractiveMotion.Occupancy], margin: Double) {
        space = inside
        var gaps = Array(repeating: Double.infinity, count: 6)
        var observed = gaps
        var worst = Double.infinity
        var index = 0, id = rows[0].id
        for row in rows {
            for i in 0..<6 {
                let n = i / 2
                func gap(_ box: InteractiveMotion.Box) -> Double {
                    // Sub-picometre residuals arise from the assembly transforms
                    // even at a nominally exact contact with a box face.
                    let delta = i.isMultiple(of: 2) ? (box.minimum[n] - margin) - inside.low[n] : inside.high[n] - (box.maximum[n] + margin)
                    return abs(delta) < 1e-10 ? 0 : delta
                }
                let distance = gap(row.envelope)
                gaps[i] = min(distance, gaps[i])
                observed[i] = min(observed[i], gap(row.sampled))
                if distance < worst {
                    worst = distance
                    index = i
                    id = row.id
                }
            }
        }
        slack = worst
        measuredMargins = observed
        sampledSlack = observed.min() ?? .infinity
        axis = index / 2
        upper = !index.isMultiple(of: 2)
        bodyID = id
        margins = gaps
    }

    @MainActor var object: MacCadMCP.Object {
        let faces = ["-X","+X","-Y","+Y","-Z","+Z"]
        return ["status": status, "limitingFace": face, "bodyID": bodyID.description, "slackMM": slack,
                "sampledSlackMM": sampledSlack, "faceMarginsMM": Dictionary(uniqueKeysWithValues: zip(faces, margins)),
                "sampledFaceMarginsMM": Dictionary(uniqueKeysWithValues: zip(faces, measuredMargins))]
    }
}

struct MotionMap: Sendable {
    enum Path: Sendable {
        case joint(InteractiveMotion)
        case drive(MotorDrive.Resolved)

        var members: [CADID] {
            switch self {
            case .joint(let joint): Array(joint.members)
            case .drive(let motor): motor.drive.stages.flatMap(\.members)
            }
        }

        func pose(at value: Double) -> [CADID: MotorDrive.Motion] {
            switch self {
            case .joint(let joint): joint.pose(at: value)
            case .drive(let motor): motor.pose(at: value)
            }
        }
    }

    let path: Path
    let start, target: Double
    let bounds: InteractiveMotion.Box
    let clearance: Double
    let projection: String

    let fit: MotionFit?

    static func bestPlane(_ size: SIMD3<Double>, including axis: Int? = nil) -> String {
        if axis == 2 { return size.x >= size.y ? "xz" : "yz" }
        if axis == 1 { return size.x >= size.z ? "xy" : "yz" }
        if axis == 0 { return size.y >= size.z ? "xy" : "xz" }
        if size.z <= min(size.x, size.y) { return "xy" }
        return size.x < size.y ? "yz" : "xz"
    }

    private var horizontal: Int { projection == "yz" ? 1 : 0 }
    private var vertical: Int { projection == "xy" ? 1 : 2 }
    private var extent: SIMD3<Double> {
        guard let space = fit?.space else { return bounds.size }
        return simd_max(bounds.size, simd_max(bounds.center - space.low, space.high - bounds.center) * 2)
    }
    private var factor: Double { min(620 / extent[horizontal], 682 / extent[vertical]) }
    private func project(_ p: SIMD3<Double>) -> CGPoint {
        let delta = (p - bounds.center) * factor
        return CGPoint(x: 406 + delta[horizontal], y: 400 + delta[vertical])
    }

    /// Rasterize sampled silhouettes off the main actor. They illustrate
    /// orientation only. All dimensions come from the solid bounds above.
    func trace(_ bodies: [EvaluatedBody]) async throws -> CGImage {
        let triangles = bodies.reduce(0) { $0 + $1.scene.mesh.indices.count / 3 }
        let desired: Int
        switch path {
        case .joint(let joint): desired = abs(target - start) > 2 * .pi && joint.angular ? 23 : 24
        case .drive: desired = 23
        }
        let steps = min(desired, 2_000_000 / max(1, triangles) - 1)
        guard steps >= 2 else { throw MCPFailure("Select fewer moving bodies to draw the path.") }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let c = CGContext(data: nil, width: 1624, height: 1600, bitsPerComponent: 8,
                                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ViewportPNG.Failure.encode }
        c.scaleBy(x: 2, y: 2)
        c.setLineWidth(1)
        c.setStrokeColor(red: 0.14, green: 0.22, blue: 0.30, alpha: 0.68)
        for x in stride(from: 6, through: 806, by: 40) {
            c.move(to: CGPoint(x: x, y: 0))
            c.addLine(to: CGPoint(x: x, y: 800))
            c.move(to: CGPoint(x: 0, y: x - 6))
            c.addLine(to: CGPoint(x: 812, y: x - 6))
        }
        c.strokePath()
        let low = project(bounds.minimum), high = project(bounds.maximum)
        c.saveGState()
        c.setLineDash(phase: 0, lengths: [7, 5])
        c.setStrokeColor(red: 0.61, green: 0.78, blue: 0.90, alpha: 0.95)
        c.setLineWidth(1.8)
        c.stroke(CGRect(x: low.x, y: low.y, width: high.x-low.x, height: high.y-low.y))
        c.restoreGState()

        for step in Array(1..<steps) + [0, steps] {
            try Task.checkCancellation()
            let t = Double(step) / Double(steps)
            let poses = path.pose(at: start + (target - start) * t)
            c.saveGState()
            c.setAlpha(step == 0 || step == steps ? 0.90 : 0.22)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            if step == 0 { c.setFillColor(red: 0.22, green: 0.92, blue: 0.82, alpha: 1) }
            else if step == steps { c.setFillColor(red: 1, green: 0.67, blue: 0.27, alpha: 1) }
            else { c.setFillColor(red: 0.21 + 0.25*t, green: 0.65, blue: 1, alpha: 1) }
            for body in bodies {
                let pose = poses[body.id], mesh = body.scene.mesh
                let rotation = simd_quatd(angle: pose?.angle ?? 0, axis: pose?.axis ?? SIMD3(0, 0, 1))
                let pivot = pose?.pivot ?? .zero
                let base = pivot + (pose?.translation ?? .zero) + rotation.act(mesh.origin - pivot)
                let points = mesh.vertices.map { project(base + rotation.act($0.position)) }
                for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                    if i.isMultiple(of: 3072) {
                        c.fillPath()
                        try Task.checkCancellation()
                    }
                    let a = points[Int(mesh.indices[i])], b = points[Int(mesh.indices[i+1])], d = points[Int(mesh.indices[i+2])]
                    guard (b.x-a.x)*(d.y-a.y) > (b.y-a.y)*(d.x-a.x) else { continue }
                    c.move(to: a)
                    c.addLine(to: b)
                    c.addLine(to: d)
                    c.closePath()
                }
                c.fillPath()
            }
            c.endTransparencyLayer()
            c.restoreGState()
        }
        if let fit {
            let lower = project(fit.space.low), upper = project(fit.space.high)
            let rect = CGRect(x: lower.x, y: lower.y, width: upper.x-lower.x, height: upper.y-lower.y)
            c.setStrokeColor(red: 0.33, green: 0.91, blue: 0.84, alpha: 0.85)
            c.setLineWidth(2)
            c.stroke(rect)
            c.setLineWidth(5)
            for (offset, axis) in [horizontal, vertical].enumerated() {
                for side in 0...1 where fit.margins[axis * 2 + side] < 0 {
                    let outside = fit.measuredMargins[axis * 2 + side] < 0
                    c.setStrokeColor(red: 1, green: outside ? 0.4 : 0.74, blue: outside ? 0.3 : 0.25, alpha: 1)
                    let p = side == 0 ? lower : upper
                    c.move(to: offset == 0 ? CGPoint(x: p.x, y: lower.y) : CGPoint(x: lower.x, y: p.y))
                    c.addLine(to: offset == 0 ? CGPoint(x: p.x, y: upper.y) : CGPoint(x: upper.x, y: p.y))
                    c.strokePath()
                }
            }
        }
        guard let image = c.makeImage() else { throw ViewportPNG.Failure.encode }
        return image
    }

    @MainActor func sheet(_ photo: CGImage, trace: CGImage, scope: String, limiting: String?) throws -> Data {
        guard let c = CGContext(data: nil, width: 1720, height: 1100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ViewportPNG.Failure.encode }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        let card = NSColor(srgbRed: 0.065, green: 0.106, blue: 0.153, alpha: 1)
        let aqua = NSColor(srgbRed: 0.33, green: 0.91, blue: 0.84, alpha: 1)
        let gold = NSColor(srgbRed: 1, green: 0.73, blue: 0.35, alpha: 1)
        let muted = NSColor(srgbRed: 0.68, green: 0.76, blue: 0.85, alpha: 1)
        func label(_ text: String, _ x: Double, _ y: Double, _ width: Double, _ size: Double, _ color: NSColor,
                   _ alignment: NSTextAlignment = .left) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.alignment = alignment
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
            (text as NSString).draw(in: CGRect(x: x, y: y, width: width, height: size * 1.5),
                                    withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }
        func value(_ n: Double) -> String { StudySheet.number(abs(n) < 1e-9 ? 0 : n) }
        let title: String, saved: String, closed: Bool
        func position(_ n: Double) -> String {
            switch path {
            case .joint(let motion): motion.angular ? value(n * 180 / .pi) + "°" : value(n) + " mm"
            case .drive(let motor): value(n * motor.duration) + " s"
            }
        }
        switch path {
        case .joint(let motion):
            title = motion.name + (motion.coordinate.map { "   /   " + $0.rawValue.capitalized } ?? "")
            saved = position(motion.saved)
            closed = motion.angular && abs((target-start).remainder(dividingBy: 2 * .pi)) < 1e-10
                && abs(motion.axialPosition(target) - motion.axialPosition(start)) < 1e-9
        case .drive(let motor):
            title = "Motor drive"
            saved = value(motor.drive.rpm) + " rpm"
            closed = false
        }
        NSColor(srgbRed: 0.033, green: 0.059, blue: 0.094, alpha: 1).setFill()
        CGRect(x: 0, y: 0, width: 1720, height: 1100).fill()
        card.setFill()
        CGRect(x: 32, y: 32, width: 824, height: 426).fill()
        CGRect(x: 876, y: 32, width: 812, height: 910).fill()
        c.interpolationQuality = .high
        c.draw(photo, in: CGRect(x: 32, y: 478, width: 824, height: 464))
        c.draw(trace, in: CGRect(x: 876, y: 101, width: 812, height: 800))
        label("MACCAD    /    MOTION ENVELOPE", 34, 1032, 540, 22, aqua)
        label(saved, 560, 1032, 295, 22, muted, .right)
        let titleWidth = (title as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 48, weight: .semibold)]).width
        label(title, 32, 961, 818, min(48, max(28, 48 * 808 / max(titleWidth, 1))), .white)
        label(scope, 876, 1017, 812, 24, muted, .right)
        label(position(start) + "    →    " + position(target), 876, 954, 812, 38, .white, .right)
        label(fit == nil ? "Guard interior" : "Required space", 60, 379, 350, 34, .white)
        label(value(clearance) + " mm per side", 402, 384, 426, 25, muted, .right)
        let columns = [60.0, 166, 398, 633]
        for (i, name) in ["Axis", "Min · mm", "Max · mm", "Size · mm"].enumerated() {
            label(name, columns[i], 324, 194, 22, muted)
        }
        for (i, axis) in ["X", "Y", "Z"].enumerated() {
            let y = 253.0 - Double(i) * 62
            label(axis, columns[0], y, 64, 28, muted)
            label(value(bounds.minimum[i]), columns[1], y, 226, 28, .white)
            label(value(bounds.maximum[i]), columns[2], y, 226, 28, .white)
            label(value(bounds.size[i]), columns[3], y, 202, 28, aqua)
        }
        let note = fit == nil ? "Full stroke    ·    Check travel separately for collisions." : "Dashed line    /    Required space including clearance"
        label(limiting.map { "Limiting part    /    " + $0 } ?? note, 60, 58, 764, 21, muted)
        label(projection.uppercased() + "   /   PROJECTED PATH", 904, 891, 460, 21, muted)
        if let fit {
            let state = fit.status == "contained" ? "Fits" : fit.status == "outside" ? "Outside" : "Unresolved"
            let color = fit.slack >= 0 ? aqua : fit.status == "unresolved" ? gold : NSColor(srgbRed: 1, green: 0.46, blue: 0.35, alpha: 1)
            label(state + "   /   " + fit.face + " margin   " + value(fit.slack) + " mm", 904, 51, 756, 24, color, .center)
        } else if closed {
            label("Start and end coincide", 904, 51, 756, 24, gold, .center)
        } else {
            label("Start   " + position(start), 904, 51, 344, 24, aqua)
            label("End   " + position(target), 1316, 51, 344, 24, gold, .right)
        }
        let w = extent[horizontal] * factor, h = extent[vertical] * factor
        if fit != nil { label("Solid   /   cavity     ·     Dashed   /   required", 1179, 891, 480, 20, aqua, .right) }
        label(value(bounds.size[horizontal]) + " mm", 1032, 507 + h / 2, 500, 24, .white, .center)
        c.saveGState()
        c.translateBy(x: 1271 - w / 2, y: 501)
        c.rotate(by: .pi / 2)
        label(value(bounds.size[vertical]) + " mm", -240, 0, 480, 24, .white, .center)
        c.restoreGState()
        guard let image = c.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw ViewportPNG.Failure.encode }
        return data
    }
}

/// Interior covers the swept volume and every saved solid, including hidden supports.
struct MotionCaseInterior {
    let low, high: SIMD3<Double>
    var size: SIMD3<Double> { high - low }
    var center: SIMD3<Double> { (high + low) / 2 }
    func exterior(wall: Double) -> SIMD3<Double> { size + SIMD3(2 * wall, 2 * wall, wall) }

    init(part: PartEvaluation, bounds: InteractiveMotion.Box, margin: Double) {
        var lo = bounds.minimum, hi = bounds.maximum
        for body in part.assembledBodies {
            lo = simd_min(lo, body.scene.properties.minimum - SIMD3(repeating: margin))
            hi = simd_max(hi, body.scene.properties.maximum + SIMD3(repeating: margin))
        }
        low = lo
        high = hi
    }
}

extension MacCadMCP {
    static var motionGuardTool: Tool {
        var fields = travelProperties
        fields.removeValue(forKey:"minimumClearanceMM")
        fields.removeValue(forKey:"clearanceBodyID")
        fields.merge(["revision":integer,"wallMM":number,"clearanceMM":number,"intervals":integer,
                      "prefix":string,"preview":boolean,"motor":boolean,"checkName":string]) { _, new in new }
        return tool("design_motion_enclosure", "Design an editable rectangular open-top enclosure around a saved joint stroke (motionID and target) or the full saved motor (motor true, omit joint fields). Includes all stationary solids, hidden bodies and the starting model. Positive clearanceMM and wallMM. All walls and the floor share the wall parameter. Report only by default. Preview checks interference with the new case at the current pose. For motor true, optional checkName verifies the full drive inside the new cavity and adds the named requirement in the same edit. Internal collisions need a separate check. Rerun sizing after edits to the mechanism.",
                    fields,requiring:["revision","wallMM","clearanceMM"])
    }

    func designMotionEnclosure(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args,in:doc)
        let source = try await variedInspection(args,in:doc)
        let measured: Object, bounds: InteractiveMotion.Box
        if try args.optional("motor") == true {
            guard ["motionID", "axis", "start", "target", "unit"].allSatisfy({ args.values[$0] == nil }) else {
                throw MCPFailure("Use motor alone for the full drive. Omit the joint ID, axis, unit and positions.")
            }
            let (report, map) = try await Self.measureDriveEnvelope(args, source: source, geometry: doc.geometry)
            measured = report
            bounds = map.bounds
        } else {
            let (report, map) = try await Self.measureEnvelope(args, source: source, geometry: doc.geometry)
            measured = report
            bounds = map.bounds
        }
        try source.validate()
        return try prepareEnclosure(args, in: doc, bounds: bounds, measured: measured)
    }

    /// Use the exact measured draft after checking that it matches the saved drive.
    /// Finish all synchronous validation before handing the editor to plan review.
    func previewMotorCase(_ reading: MotorSpaceReading, in doc: SceneDocument, wall: Double, track: Bool) throws {
        try reading.validate(doc)
        guard reading.map.fit == nil, doc.workflowRecording == nil, !doc.saving, !doc.isWorking, !doc.isExporting else {
            throw MCPFailure("Finish the current operation and measure with Space needed only.")
        }
        let manifest = doc.part.package.manifest
        let keys = Set((manifest.parameters ?? []).map(\.name))
        let names = track ? try Self.storedChecks(manifest).compactMap { ($0["name"] as? String)?.lowercased() } : []
        var prefix = "guard", serial = 1
        while ["wall","height","width","depth","base"].contains(where: { keys.contains(prefix + "_" + $0) })
                || names.contains("motor travel · " + prefix) {
            serial += 1
            prefix = "guard\(serial)"
        }
        var values: Object = ["motor": true, "prefix": prefix, "wallMM": wall, "clearanceMM": reading.map.clearance, "preview": true]
        if track { values["checkName"] = "Motor travel · " + prefix }
        _ = try prepareEnclosure(.init(values: values), in: doc, bounds: reading.map.bounds, measured: [:], fromEditor: true)
    }

    private func prepareEnclosure(_ args: Arguments, in doc: SceneDocument, bounds: InteractiveMotion.Box,
                                  measured: Object, fromEditor: Bool = false) throws -> Object {
        let wall: Double = try args.required("wallMM"), margin: Double = try args.required("clearanceMM")
        guard (0.1...500).contains(wall), (0.001...1000).contains(margin) else {
            throw MCPFailure("Choose 0.1–500 mm walls and 0.001–1000 mm clearance.")
        }
        let part = doc.part
        guard part.assembledBodies.count == part.active.count else {
            throw MCPFailure("Repair unavailable bodies before sizing an enclosure.")
        }
        let name = try (args.optional("checkName") as String?)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let intervals: Int? = try args.optional("intervals")
        if let name {
            guard try args.optional("motor") == true else { throw MCPFailure("A case check needs a saved motor drive.") }
            // Preflight the name and document check budgets before allocating geometry.
            _ = try MotorSpaceReading.checks(in: part.package.manifest, name: name, id: CADID(), gap: margin, intervals: intervals)
        }
        let room = MotionCaseInterior(part: part, bounds: bounds, margin: margin)
        let lo = room.low, extent = room.size, center = room.center
        let outer = room.exterior(wall: wall)
        guard max(outer.x,outer.y,outer.z) <= 100000 else { throw MCPFailure("Enclosure exceeds the modeling range.") }
        var recipe = MechanicalRecipe(prefix:try args.optional("prefix") ?? "guard")
        let skin = try recipe.length("wall",wall)
        let width = try recipe.length("width",extent.x)
        let depth = try recipe.length("depth",extent.y)
        let height = try recipe.length("height",extent.z)
        let base = try recipe.length("base",lo.z)
        func outline(_ w: String, _ d: String) -> Object {
            ["shape":"rectangle","id":"frame","anchor":"center","x":center.x,"y":center.y,"width":w,"height":d]
        }
        recipe.add("create_sketch_geometry",["name":"Enclosure footprint","plane":"XY","offset":lo.z-wall,
                   "offsetFormula":"\(base) - \(skin)","entities":[],"profiles":[outline(width+" + 2 * "+skin,depth+" + 2 * "+skin)]],as:"stock")
        recipe.add("extrude",["sketch":"$stock","distance":outer.z,"distanceFormula":"\(height) + \(skin)"],as:"blank")
        recipe.add("create_sketch_geometry",["name":"Motion envelope","plane":"XY","offset":lo.z,"offsetFormula":base,
                   "entities":[],"profiles":[outline(width,depth)]],as:"interior")
        recipe.add("extrude",["sketch":"$interior","mode":"cut","target":"$blank.bodyID","termination":["type":"throughAll"]])
        recipe.add("set_body",["body":"$blank.bodyID","name":"Motion enclosure","appearance":"cobaltMetallic","densityKgM3":2700])
        var report = measured
        report["interiorMM"] = vector(extent)
        report["exteriorMM"] = vector(outer)
        report["interiorCenterMM"] = vector(center)
        report["parameters"] = recipe.definitions.map(\.name)
        report["scope"] = "Open top. Includes the requested path and all bodies at the saved pose. Check interference along travel separately."
        report["checkName"] = name
        let plan = try recipe.plan(in: part.package.manifest, label: name == nil ? "Design Motion Enclosure" : "Enclosure + Fit Check")
        guard try args.optional("preview") ?? false else { return report }
        if fromEditor { doc.closeMotor() }
        try beginInsertion(plan, in: doc) { history, geometry, created in
            guard let name else { return }
            guard created.count == 1, let id = created.first?.id else { throw MCPFailure("Expected one new enclosure.") }
            let built = history.current
            var values: Object = ["inside": ["enclosureBodyID": id.description], "clearanceMM": margin]
            values["intervals"] = intervals
            let source = InspectionSource(part: built, details: [:]) { try Task.checkCancellation() }
            let (_, map) = try await Self.measureDriveEnvelope(.init(values: values), source: source, geometry: geometry)
            guard map.fit?.status == "contained" else { throw MCPFailure("The new case could not be verified over the full drive.") }
            let checks = try MotorSpaceReading.checks(in: built.package.manifest, name: name, id: id, gap: margin, intervals: intervals)
            _ = try history.saveDesignChecks(checks)
        }
        return report.merging(planStatus(in: doc, compact: true)) { _, new in new }
    }
}
