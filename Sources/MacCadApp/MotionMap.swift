import AppKit
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var motionEnvelopeTool: Tool {
        var fields = travelProperties
        fields.removeValue(forKey: "minimumClearanceMM")
        fields.removeValue(forKey: "clearanceBodyID")
        fields.merge(["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
                      "variation": variationSchema, "bodyIDs": strings, "clearanceMM": number, "includeImage": boolean,
                      "projection": choice(["xy", "xz", "yz"]), "intervals": integer]) { _, new in new }
        return tool("motion_envelope", "Size a world-aligned guard for one saved joint axis or drive from start (default saved) to target. Includes all moving bodies unless bodyIDs specified. Adds clearanceMM on every side. Uses solid bounds and a conservative curvature allowance between 1–128 intervals. Full geometric stroke, even through contact. Run check_travel separately for interference. Returns dimensions and by default a PNG motion map. Supports plan, study and temporary parameter variation.",
                    fields, requiring: ["revision", "motionID", "target"], readOnly: true)
    }

    func motionEnvelope(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        let source = try await variedInspection(args, in: doc)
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
        let camera = doc.camera
        let rows = try await motion.occupancy(in: part, from: from, to: to, selecting: included,
                                               intervals: count, using: doc.geometry)
        try source.validate()
        let box = rows.dropFirst().reduce(rows[0].envelope) { $0.including($1.envelope) }
        let endpoints = rows.reduce(rows[0].start) { $0.including($1.start).including($1.end) }
        let guardBox = box.expanded(by: SIMD3(repeating: margin))
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        func dimensions(_ bounds: InteractiveMotion.Box) -> Object {
            ["minimumMM": vector(bounds.minimum), "maximumMM": vector(bounds.maximum),
             "centerMM": vector(bounds.center), "sizeMM": vector(bounds.size)]
        }
        let projection: String = try args.optional("projection") ?? MotionMap.bestPlane(guardBox.size)
        let map = MotionMap(motion: motion, start: from, target: to, bounds: guardBox, clearance: margin, projection: projection)
        var info = source.details
        info["motionID"] = motion.id.description
        info["name"] = motion.name
        info["axis"] = motion.coordinate?.rawValue ?? "primary"
        info["unit"] = unit
        info["start"] = from
        info["target"] = to
        info["projection"] = projection
        info["clearanceMM"] = margin
        info["endpoints"] = dimensions(endpoints)
        info["sweptBounds"] = dimensions(box)
        info["guardInterior"] = dimensions(guardBox)
        info["interferenceChecked"] = false
        info["members"] = rows.map { row -> Object in
            ["bodyID": row.id.description, "name": records[row.id]?.name ?? row.id.description,
             "intervals": row.intervals, "curvatureAllowanceMM": vector(row.curvatureAllowance),
             "sampled": dimensions(row.sampled), "sweptBounds": dimensions(row.envelope)]
        }
        guard try args.optional("includeImage") ?? true else { return (info, []) }
        do {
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
            let label = (source.details["variationLabel"] as? String).map { "   /   " + $0 } ?? ""
            let png = try map.sheet(photo, trace: trace, scope: scope + label)
            return (info, [png])
        } catch is CancellationError { throw CancellationError() }
        catch {
            try source.validate()
            info["imageUnavailable"] = error.localizedDescription
            return (info, [])
        }
    }
}

private struct MotionMap: Sendable {
    let motion: InteractiveMotion
    let start, target: Double
    let bounds: InteractiveMotion.Box
    let clearance: Double
    let projection: String

    static func bestPlane(_ size: SIMD3<Double>) -> String {
        if size.z <= min(size.x, size.y) { return "xy" }
        return size.x < size.y ? "yz" : "xz"
    }

    private var horizontal: Int { projection == "yz" ? 1 : 0 }
    private var vertical: Int { projection == "xy" ? 1 : 2 }
    private var factor: Double { min(620 / bounds.size[horizontal], 682 / bounds.size[vertical]) }
    private func project(_ p: SIMD3<Double>) -> CGPoint {
        let delta = (p - bounds.center) * factor
        return CGPoint(x: 406 + delta[horizontal], y: 400 + delta[vertical])
    }

    /// Rasterize sampled silhouettes off the main actor. They illustrate
    /// orientation only. All dimensions come from the solid bounds above.
    func trace(_ bodies: [EvaluatedBody]) async throws -> CGImage {
        let triangles = bodies.reduce(0) { $0 + $1.scene.mesh.indices.count / 3 }
        let steps = min(abs(target - start) > 2 * .pi && motion.angular ? 23 : 24, 2_000_000 / max(1, triangles) - 1)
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
            let poses = motion.pose(at: start + (target - start) * t)
            c.saveGState()
            c.setAlpha(step == 0 || step == steps ? 0.90 : 0.22)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            if step == 0 { c.setFillColor(red: 0.22, green: 0.92, blue: 0.82, alpha: 1) }
            else if step == steps { c.setFillColor(red: 1, green: 0.67, blue: 0.27, alpha: 1) }
            else { c.setFillColor(red: 0.21 + 0.25*t, green: 0.65, blue: 1, alpha: 1) }
            for body in bodies {
                let pose = poses[body.id], mesh = body.scene.mesh
                let rotation = simd_quatd(angle: pose?.angle ?? 0, axis: motion.axis.direction)
                let pivot = motion.axis.origin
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
        guard let image = c.makeImage() else { throw ViewportPNG.Failure.encode }
        return image
    }

    @MainActor func sheet(_ photo: CGImage, trace: CGImage, scope: String) throws -> Data {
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
        func position(_ n: Double) -> String { motion.angular ? value(n * 180 / .pi) + "°" : value(n) + " mm" }
        NSColor(srgbRed: 0.033, green: 0.059, blue: 0.094, alpha: 1).setFill()
        CGRect(x: 0, y: 0, width: 1720, height: 1100).fill()
        card.setFill()
        CGRect(x: 32, y: 32, width: 824, height: 426).fill()
        CGRect(x: 876, y: 32, width: 812, height: 910).fill()
        c.interpolationQuality = .high
        c.draw(photo, in: CGRect(x: 32, y: 478, width: 824, height: 464))
        c.draw(trace, in: CGRect(x: 876, y: 101, width: 812, height: 800))
        label("MACCAD    /    MOTION ENVELOPE", 34, 1032, 540, 22, aqua)
        label("Studio   " + position(motion.saved), 520, 1032, 335, 22, muted, .right)
        let title = motion.name + (motion.coordinate.map { "   /   " + $0.rawValue.capitalized } ?? "")
        let titleWidth = (title as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 48, weight: .semibold)]).width
        label(title, 32, 961, 818, min(48, max(28, 48 * 808 / max(titleWidth, 1))), .white)
        label(scope, 876, 1017, 812, 24, muted, .right)
        label(position(start) + "    →    " + position(target), 876, 954, 812, 38, .white, .right)
        label("Guard interior", 60, 379, 350, 34, .white)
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
        label("Full stroke    ·    Check travel separately for collisions.", 60, 58, 764, 21, muted)
        label(projection.uppercased() + "   /   PROJECTED PATH", 904, 891, 460, 21, muted)
        let closed = motion.angular && abs((target-start).remainder(dividingBy: 2 * .pi)) < 1e-10
            && abs(motion.axialPosition(target) - motion.axialPosition(start)) < 1e-9
        if closed {
            label("Start and end coincide", 904, 51, 756, 24, gold, .center)
        } else {
            label("Start   " + position(start), 904, 51, 344, 24, aqua)
            label("End   " + position(target), 1316, 51, 344, 24, gold, .right)
        }
        let w = bounds.size[horizontal] * factor, h = bounds.size[vertical] * factor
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
