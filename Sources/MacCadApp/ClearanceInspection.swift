import AppKit
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var inspectClearanceTool: Tool {
        tool("inspect_clearance", "Measure the nearest gap between two bodies, check optional inclusive minimumClearanceMM and maximumClearanceMM, return a native PNG with a magnified section. Set detailWidthMM to 3–20 times the gap. Overlap shows the shared material in red. translationMM moves only the first part temporarily in XYZ and isolates the pair. Use it separately from pose and motorFraction. Contact or an unresolved section returns measurements and imageUnavailable. Inspect the current revision, a ready planId, or a measured studyID with index and optional cornerIndex for a tolerance case. Optional variation sets 1–5 unlocked drivers to absolute values in mm, degrees or numbers before posing. Use motorFraction (0–1) to isolate a pair at a saved drive position instead of pose. Accepts inspection fields from check_drive and travel corners. No changes.",
             ["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
              "configurationID": string, "variation": variationSchema, "motorFraction": number, "pose": modelingObject(["motionID": string, "axis": choice(AssemblyJoint.Axis.allCases.map(\.rawValue)),
                                      "target": number, "unit": choice(["mm", "rad"])], requiring: ["motionID", "target", "unit"]),
              "minimumClearanceMM": number, "maximumClearanceMM": number, "detailWidthMM": number,
              "translationMM": ["type": "array", "items": number, "minItems": 3, "maxItems": 3] as Object,
              "bodyIDs": ["type": "array", "items": string, "minItems": 2, "maxItems": 2, "uniqueItems": true] as Object],
             requiring: ["revision", "bodyIDs"], readOnly: true)
    }

    func inspectClearance(_ args: Arguments, in doc: SceneDocument,
                          pull: ClearanceInspection.Stop? = nil) async throws -> (Object, [Data]) {
        let minimum: Double = try args.optional("minimumClearanceMM") ?? 0
        let maximum: Double? = try args.optional("maximumClearanceMM")
        if let maximum, !maximum.isFinite || maximum < minimum {
            throw MCPFailure("Choose a finite maximum clearance at least as large as the minimum.")
        }
        let source = try await variedInspection(args, in: doc)
        let camera = doc.camera
        var part = source.part
        var positionLabel = ""
        let fraction: Double? = try args.optional("motorFraction")
        if args.values["pose"] != nil {
            guard fraction == nil else { throw MCPFailure("Choose either a joint pose or a motorFraction.") }
            let input = Arguments(values: try args.object("pose"))
            let move = try Self.motionChange(input, in: part)
            let value: Double = try input.required("target")
            part = try await PartEvaluator(geometry: doc.geometry).positioning(move.configuration, in: part)
            try source.validate()
            guard part.rebuildIssues.isEmpty else { throw MCPFailure(part.rebuildIssues.joined(separator: " ")) }
            let position = move.unit == "mm" ? StudySheet.number(value) + " mm" : StudySheet.number(value * 180 / .pi) + "°"
            positionLabel = "    /    " + position
        }
        let ids: [CADID] = try args.required("bodyIDs")
        guard minimum.isFinite, minimum >= 0 else { throw ClearanceReport.InputError.minimum }
        guard ids.count == 2, ids[0] != ids[1] else { throw MCPFailure("Choose two bodies.") }
        var bodies: [EvaluatedBody]
        if let fraction {
            let drive = try DrivePair(ids, in: part, requireMotion: false)
            bodies = try await drive.positioned(at: fraction, using: doc.geometry)
            positionLabel = "    /    INPUT " + StudySheet.number(drive.motor.inputAngle * drive.motor.drive.clock.position(fraction) * 180 / .pi) + "°"
        } else {
            bodies = try ids.map { id in
                guard let version = part.active[id], let body = part.assembledBody(version) else {
                    throw ClearanceReport.InputError.inactive(id)
                }
                return body
            }
        }
        let translation: [Double]? = try args.optional("translationMM")
        if let translation {
            guard fraction == nil, args.values["pose"] == nil, translation.count == 3,
                  translation.allSatisfy({ $0.isFinite && abs($0) <= 1_000_000 }) else {
                throw MCPFailure("Choose one temporary XYZ translation of the first body without a joint or motor pose.")
            }
            let delta = SIMD3<Double>(translation)
            if delta != .zero {
                let moved = try await doc.geometry.translatedScene(of: bodies[0].scene, by: delta)
                bodies[0] = EvaluatedBody(version: bodies[0].version, scene: moved, rgba: bodies[0].rgba)
            }
            positionLabel = "    /    TRAVEL " + StudySheet.number(simd_length(delta)) + " mm"
        }
        try source.validate()
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        let reading = try await doc.geometry.clearance(between: bodies[0].scene.solid, and: bodies[1].scene.solid)
        try source.validate()
        let status = ClearanceReport.Status(reading, minimum: minimum)
        var result: Object = ["bodyIDs": ids.map(\.description),
                              "status": status.rawValue, "distanceMM": reading.distance,
                              "minimumClearanceMM": minimum, "overlapMM3": reading.overlapVolume]
        result["pose"] = args.values["pose"]
        result["motorFraction"] = fraction
        result["translationMM"] = translation
        result.merge(source.details) { _, value in value }
        if let maximum {
            result["maximumClearanceMM"] = maximum
            if status == .clear, reading.exceeds(maximum) { result["status"] = "aboveMaximum" }
        }
        if reading.overlapVolume == 0 {
            result["firstPointMM"] = vector(reading.firstPoint)
            result["secondPointMM"] = vector(reading.secondPoint)
        }
        if let label = source.inspectionLabel { positionLabel += "    /    " + label }
        if reading.overlapVolume > 0 {
            guard let overlap = reading.overlapMesh else {
                result["imageUnavailable"] = "The shared volume could not be meshed."
                return (result, [])
            }
            let meshes = ViewportPNG.comparisonBodies(bodies, records)
            var panels = [StudySheet.Panel(bodies: meshes, label: "Assembly" + positionLabel,
                                           dimensions: "Interfering pair", measurement: "", flagged: true)]
            for (index, body) in bodies.enumerated() {
                panels.append(.init(bodies: [meshes[index]], label: "Body \(index + 1)",
                                    dimensions: records[body.id]?.name ?? body.id.description,
                                    measurement: "\(StudySheet.number(body.scene.properties.volume)) mm³", flagged: false))
            }
            panels.append(.init(bodies: [.init(mesh: overlap, preset: .anodizedRed)], label: "Interference",
                                dimensions: "Shared material", measurement: "\(StudySheet.number(reading.overlapVolume)) mm³",
                                flagged: true))
            do {
                let png = try await StudySheet.render(panels, view: camera, preset: .gallery)
                try source.validate()
                result["imageKind"] = "interference"
                return (result, [png])
            } catch {
                try source.validate()
                result["imageUnavailable"] = error.localizedDescription
                return (result, [])
            }
        }
        guard reading.distance > 0 else {
            result["imageUnavailable"] = "There is no positive gap to magnify."
            return (result, [])
        }
        let width: Double = try args.optional("detailWidthMM") ?? reading.distance * 6
        let multiple = width / reading.distance
        guard multiple.isFinite, multiple >= 3 - 1e-8, multiple <= 20 + 1e-8 else {
            throw MCPFailure("Choose detailWidthMM between 3 and 20 times the measured gap of \(reading.distance) mm.")
        }
        let section: ClearanceInspection?
        do {
            section = try await ClearanceInspection.section(bodies, reading: reading, width: width, geometry: doc.geometry)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try source.validate()
            result["imageUnavailable"] = error.localizedDescription
            return (result, [])
        }
        try source.validate()
        guard let section else {
            result["imageUnavailable"] = "A section could not resolve both measured edges at this scale."
            return (result, [])
        }
        let selected = Set(ids)
        let visible = fraction != nil || translation != nil ? bodies : part.assembledBodies.filter { selected.contains($0.id) || records[$0.id]?.visible == true }
        guard let pose = camera.framedForHD(visible, offsets: [:], section: nil, fill: 0.86) else {
            throw MCPFailure("Unable to frame the assembly.")
        }
        let frame = ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(visible, records), camera: pose)
        let photo = try await ViewportPNG.image(frame, resolution: .viewport)
        let names = ids.map { records[$0]?.name ?? $0.description }
        let subject: String
        if let index = source.details["index"] as? Int {
            let corner = (source.details["cornerIndex"] as? Int).map { "    /    CORNER \($0)" } ?? ""
            subject = "STUDY ROW \(index)" + corner
        }
        else if source.details["planId"] != nil { subject = "PLAN PREVIEW" }
        else { subject = "MACCAD" }
        let png = try section.sheet(photo: photo, names: names, minimum: minimum, maximum: maximum, subject: subject + positionLabel, pull: pull)
        try source.validate()
        result["sectionOriginMM"] = vector(section.center)
        result["sectionNormal"] = vector(section.normal)
        result["detailWidthMM"] = section.detailWidth
        result["names"] = names
        return (result, [png])
    }
}

/// A planar cut through the kernel's closest points. Keep the actual gap
/// vertical in both panels and magnify both axes by exactly the same factor.
struct ClearanceInspection {
    let reading: BodyClearance
    let center: SIMD3<Double>
    let right, up: SIMD3<Double>
    let meshes: [DisplayMesh]
    var normal: SIMD3<Double> { simd_cross(right, up) }
    let detailWidth: Double

    static func section(_ pair: [EvaluatedBody], reading: BodyClearance, width: Double,
                        geometry: GeometryService) async throws -> Self? {
        let difference = reading.secondPoint - reading.firstPoint
        let pointGap = simd_length(difference)
        guard pair.count == 2, pointGap > 0, abs(pointGap - reading.distance) < reading.distance * 1e-5 else { return nil }
        let center = reading.firstPoint + difference * 0.5
        let up = difference / pointGap
        let extent = pair.reduce(SIMD3<Double>.zero) { $0 + $1.scene.properties.maximum - $1.scene.properties.minimum }
        // Prefer the long dimension of the parts in the section. A diagonal
        // plane also catches measurements at a box corner or a planar rim.
        var axes = [SIMD3<Double>(1,0,0), SIMD3<Double>(0,1,0), SIMD3<Double>(0,0,1)]
        axes.sort { simd_length_squared($0 * extent) > simd_length_squared($1 * extent) }
        guard let tangent = axes.map({ $0 - up * simd_dot(up, $0) }).first(where: { simd_length_squared($0) > 0.01 }) else { return nil }
        let x = simd_normalize(tangent), y = simd_cross(up, x)
        // Aim for less than half a pixel of chord error across the 764 px
        // detail. Keep the ordinary section viewport at its usual resolution.
        let deflection = min(0.1, max(0.00001, width / 2048))
        for right in [x, y, simd_normalize(x+y), simd_normalize(x-y)] {
            var meshes: [DisplayMesh] = []
            for (body, witness) in zip(pair, [reading.firstPoint, reading.secondPoint]) {
                try Task.checkCancellation()
                let cut = try await geometry.section(of: body.scene.solid, origin: center, normal: simd_cross(right, up),
                                                     displayDeflection: deflection)
                guard let mesh = cut?.mesh, !mesh.indices.isEmpty,
                      resolves(witness, on: mesh, tolerance: reading.distance / 150) else { break }
                meshes.append(mesh)
            }
            if meshes.count == 2 {
                return Self(reading: reading, center: center, right: right, up: up, meshes: meshes, detailWidth: width)
            }
        }
        return nil
    }

    private static func resolves(_ point: SIMD3<Double>, on mesh: DisplayMesh, tolerance: Double) -> Bool {
        let p = point - mesh.origin
        for edge in mesh.edges {
            var hit = false
            mesh.forEachDisplaySegment(of: edge) { a, b in
                let d = b - a
                let length = simd_length_squared(d)
                let t = length == 0 ? 0 : min(1, max(0, simd_dot(p-a, d) / length))
                if simd_distance(p, a + d*t) <= tolerance { hit = true }
            }
            if hit { return true }
        }
        return false
    }
}

extension ClearanceInspection {
    private func project(_ point: SIMD3<Double>) -> SIMD2<Double> {
        SIMD2(simd_dot(point - center, right), simd_dot(point - center, up))
    }

    struct Stop {
        let direction: String
        let clearThrough: Double
        let hitBy: Double
    }

    @MainActor func sheet(photo: CGImage, names: [String], minimum: Double, maximum: Double?,
                          subject: String, pull: Stop? = nil) throws -> Data {
        let size = CGRect(x: 0, y: 0, width: 1680, height: 1100)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ViewportPNG.Failure.encode }
        try draw(in: context, photo: photo, names: names, minimum: minimum, maximum: maximum, subject: subject, pull: pull)
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw ViewportPNG.Failure.encode }
        return data
    }

    @MainActor func draw(in context: CGContext, photo: CGImage, names: [String], minimum: Double, maximum: Double?,
                         subject: String, pull: Stop?) throws {
        let size = CGRect(x: 0, y: 0, width: 1680, height: 1100)
        let overview = CGRect(x: 32, y: 32, width: 832, height: 434)
        let detail = CGRect(x: 884, y: 214, width: 764, height: 702)
        let canvas = CGRect(x: detail.minX, y: 32, width: detail.width, height: 922)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let navy = NSColor(srgbRed: 0.033, green: 0.059, blue: 0.094, alpha: 1)
        let card = NSColor(srgbRed: 0.065, green: 0.106, blue: 0.153, alpha: 1)
        let aqua = NSColor(srgbRed: 0.32, green: 0.83, blue: 0.88, alpha: 1)
        let amber = NSColor(srgbRed: 1, green: 0.73, blue: 0.32, alpha: 1)
        let colors = [aqua, amber]
        let muted = NSColor(srgbRed: 0.66, green: 0.74, blue: 0.84, alpha: 1)
        func label(_ text: String, _ box: CGRect, _ size: CGFloat, _ color: NSColor, align: NSTextAlignment = .left) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.alignment = align
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
            (text as NSString).draw(in: box, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }
        func line(_ start: CGPoint, _ end: CGPoint, _ color: NSColor, _ width: CGFloat) {
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(width)
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()
        }
        navy.setFill()
        size.fill()
        card.setFill()
        overview.fill()
        canvas.fill()
        context.interpolationQuality = .high
        context.draw(photo, in: CGRect(x: 32, y: 486, width: 832, height: 468))
        let distance = StudySheet.number(reading.distance) + " mm"
        let below = reading.fallsBelow(minimum)
        let above = maximum.map { reading.exceeds($0) } ?? false
        let limit: String
        if let maximum {
            let state = below ? "Below" : above ? "Above" : "Within"
            limit = "\(state) range of \(StudySheet.number(minimum))–\(StudySheet.number(maximum)) mm"
        } else {
            limit = minimum > 0 ? (below ? "Below" : "Meets") + " minimum of " + StudySheet.number(minimum) + " mm" : "Positive clearance"
        }
        let suffix = pull == nil ? "CLEARANCE INSPECTION" : "GAP BEFORE STOP"
        label(subject + "    /    " + suffix, CGRect(x: 34, y: 1022, width: 1080, height: 40), 20, aqua)
        label(names.joined(separator: "   ×   "), CGRect(x: 32, y: 964, width: pull == nil ? 1100 : 915, height: 64), 40, .white)
        if let pull {
            let range = "\(StudySheet.number(pull.clearThrough)) – \(StudySheet.number(pull.hitBy)) mm"
            let title = "FIRST OBSTRUCTION    /    \(pull.direction.uppercased()) TRAVEL"
            label(title, CGRect(x: 1120, y: 1022, width: 526, height: 40), 20, amber, align: .right)
            label(range, CGRect(x: 963, y: 964, width: 683, height: 64), 35, .white, align: .right)
        } else {
            label(distance, CGRect(x: 1140, y: 999, width: 506, height: 80), 52, .white, align: .right)
            label(limit, CGRect(x: 1100, y: 965, width: 546, height: 38), 21, below || above ? amber : aqua, align: .right)
        }
        var low = SIMD2<Double>(repeating: .infinity), high = -low
        for mesh in meshes {
            for v in mesh.vertices {
                let xy = project(mesh.worldPoint(v.position))
                low = simd_min(low, xy)
                high = simd_max(high, xy)
            }
        }
        let span = high - low
        let scale = min((overview.width - 104) / span.x, (overview.height - 124) / span.y)
        let zoom = detail.width / detailWidth
        guard scale.isFinite, scale > 0, zoom.isFinite, zoom > 0 else { throw ViewportPNG.Failure.invalidScene }
        let mid = (high + low) * 0.5
        let locator = CGPoint(x: overview.midX - mid.x * scale, y: overview.midY - 20 - mid.y * scale)
        let focus = CGPoint(x: detail.midX, y: detail.midY)
        func draw(_ rect: CGRect, _ origin: CGPoint, _ factor: Double) throws {
            context.saveGState()
            defer { context.restoreGState() }
            context.clip(to: rect)
            for (i, mesh) in meshes.enumerated() {
                func point(_ v: SIMD3<Double>) -> CGPoint {
                    let p = project(mesh.worldPoint(v)) * factor
                    return CGPoint(x: origin.x + p.x, y: origin.y + p.y)
                }
                let vertices = mesh.vertices.map { point($0.position) }
                let fill = CGMutablePath()
                for j in stride(from: 0, to: mesh.indices.count, by: 3) {
                    if j.isMultiple(of: 3072) { try Task.checkCancellation() }
                    let a = vertices[Int(mesh.indices[j])], b = vertices[Int(mesh.indices[j+1])], c = vertices[Int(mesh.indices[j+2])]
                    guard max(a.x,b.x,c.x) >= rect.minX, min(a.x,b.x,c.x) <= rect.maxX,
                          max(a.y,b.y,c.y) >= rect.minY, min(a.y,b.y,c.y) <= rect.maxY else { continue }
                    fill.move(to: a)
                    fill.addLine(to: b)
                    fill.addLine(to: c)
                    fill.closeSubpath()
                }
                context.saveGState()
                context.addPath(fill)
                context.clip()
                context.setFillColor(colors[i].withAlphaComponent(0.32).cgColor)
                context.fill(rect)
                for x in stride(from: rect.minX - rect.height, to: rect.maxX, by: 14.0) {
                    line(CGPoint(x: x, y: i == 0 ? rect.minY : rect.maxY),
                         CGPoint(x: x + rect.height, y: i == 0 ? rect.maxY : rect.minY), colors[i].withAlphaComponent(0.48), 1.6)
                }
                context.restoreGState()
                context.setStrokeColor(colors[i].cgColor)
                context.setLineWidth(2.5)
                for edge in mesh.edges {
                    mesh.forEachDisplaySegment(of: edge) { a, b in
                        context.move(to: point(a))
                        context.addLine(to: point(b))
                    }
                }
                context.strokePath()
            }
        }
        try draw(overview, locator, scale)
        try draw(detail, focus, zoom)
        label("SECTION    /    MEASURED PAIR", CGRect(x: 58, y: 400, width: 650, height: 45), 19, muted)
        label("DETAIL    /    " + StudySheet.number(detailWidth) + " mm ACROSS", CGRect(x: 910, y: 912, width: 700, height: 34), 19, muted)
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(3)
        context.strokeEllipse(in: CGRect(x: locator.x - 19, y: locator.y - 19, width: 38, height: 38))
        context.setFillColor(NSColor.white.cgColor)
        context.fillEllipse(in: CGRect(x: locator.x - 4, y: locator.y - 4, width: 8, height: 8))
        let half = zoom * reading.distance / 2
        line(CGPoint(x: focus.x, y: focus.y - half), CGPoint(x: focus.x, y: focus.y + half), .white, 3)
        for i in 0...1 {
            let sign: CGFloat = i == 0 ? -1 : 1
            let tip = CGPoint(x: focus.x, y: focus.y + sign * half)
            for offset: CGFloat in [-9,9] { line(tip, CGPoint(x: tip.x + offset, y: tip.y - sign * 16), .white, 3) }
            let y: CGFloat = i == 0 ? 44 : 124
            let witness = i == 0 ? reading.firstPoint : reading.secondPoint
            let coords = [witness.x, witness.y, witness.z].map { abs($0) < 1e-10 ? "0" : StudySheet.number($0) }
                .joined(separator: ",  ")
            label(names[i], CGRect(x: 910, y: y + 28, width: 710, height: 40), 24, colors[i])
            label("XYZ   " + coords + " mm", CGRect(x: 910, y: y, width: 710, height: 33), 19, muted)
        }
        label(distance, CGRect(x: focus.x + 22, y: focus.y - 30, width: 350, height: 51), 31, .white)
    }
}
