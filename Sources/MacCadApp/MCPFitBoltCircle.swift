import Foundation
import MacCadPersistence
import simd

/// A centered ring repeats after one pitch. Each fixed circular obstruction
/// excludes an angular interval around its bearing. Each straight stock edge
/// excludes an interval around its outward normal. Work with the largest radius
/// at any depth so opposite-side recesses are protected too.
struct PlateClocking {
    typealias V = SIMD2<Double>
    typealias Span = ClosedRange<Double>
    typealias Object = MacCadMCP.Object
    let center: V
    let ring: PlateRecipe.Ring
    let fixed: [PlateRecipe.Cut]
    let radius: Double
    var radiusTolerance = 0.0
    var phaseTolerance = 0.0
    var outsideRadius: Double?
    var inner: Double { radius - radiusTolerance }
    var outer: Double { radius + radiusTolerance }
    var pitch: Double { 2 * .pi / Double(ring.count) }
    var neighborWeb: Double { 2 * (inner * sin(pitch / 2) - ring.cutRadius) }
    var edges: [(String, Double, Double)] {
        if outsideRadius != nil { return [] }
        return [("right", center.x, 0), ("top", center.y, .pi / 2),
         ("left", center.x, .pi), ("bottom", center.y, -.pi / 2)]
    }

    func normalized(_ phase: Double) -> Double {
        let a = phase.truncatingRemainder(dividingBy: pitch)
        return a < 0 ? a + pitch : a
    }

    func windows(web: Double) -> [Span] {
        guard neighborWeb >= web else { return [] }
        if let outsideRadius, outsideRadius - outer - ring.cutRadius < web { return [] }
        let clearance = ring.cutRadius + web
        var result: [Span] = [0...pitch]
        func exclude(_ bearing: Double, _ cosine: Double) {
            guard cosine < 1, !result.isEmpty else { return }
            let half = acos(max(-1, cosine)) + phaseTolerance
            guard half <= pitch / 2 else { result = []; return }
            let middle = normalized(bearing)
            for p in [middle - pitch, middle, middle + pitch] {
                let low = p - half, high = p + half
                if high <= 0 || low >= pitch { continue }
                var kept: [Span] = []
                for span in result {
                    if high <= span.lowerBound || low >= span.upperBound {
                        kept.append(span)
                    } else {
                        if low >= span.lowerBound { kept.append(span.lowerBound...low) }
                        if high <= span.upperBound { kept.append(high...span.upperBound) }
                    }
                }
                result = kept
            }
        }
        for (_, distance, normal) in edges {
            exclude(normal, (distance - clearance) / outer)
        }
        for cut in fixed {
            let delta = cut.center - center, d = simd_length(delta)
            let limit = clearance + cut.radius
            if limit <= max(0, inner - d, d - outer) { continue }
            if d == 0 { return [] }
            // Minimize the cosine threshold over the entire pitch radius band.
            // The widest exclusion can be tangent at an interior radius.
            let critical = sqrt(max(0, (d - limit) * (d + limit)))
            let at = min(outer, max(inner, critical))
            let cosine = (d * d + at * at - limit * limit) / (2 * d * at)
            exclude(atan2(delta.y, delta.x), cosine)
            if result.isEmpty { break }
        }
        return result
    }

    func nearest(in spans: [Span], to target: Double) -> Double? {
        var best: Double?, distance = Double.infinity
        for span in spans {
            for value in [target, target - pitch, target + pitch] {
                let point = min(span.upperBound, max(value, span.lowerBound))
                if abs(point - value) < distance {
                    distance = abs(point - value)
                    best = normalized(point)
                }
            }
        }
        return best
    }

    /// Feasibility is monotone in web size. Bisect on clearance instead of
    /// sampling phases, so a very narrow valid window cannot fall between samples.
    func optimum(near target: Double) -> Double {
        var low = measure(target).web, high = neighborWeb
        var best = target
        for _ in 0..<56 {
            if high - low < 1e-10 { break }
            let mid = (low + high) / 2
            if let point = nearest(in: windows(web: mid), to: target) {
                best = point
                low = mid
            } else {
                high = mid
            }
        }
        return best
    }

    func measure(_ phase: Double) -> (web: Double, witness: Object) {
        func direction(_ a: Double) -> V { V(cos(a), sin(a)) }
        func xy(_ p: V) -> [Double] { [p.x, p.y] }
        func closest(_ bearing: Double) -> (angle: Double, drift: Double) {
            let base = phase + ((bearing - phase) / pitch).rounded() * pitch
            let drift = min(phaseTolerance, max(-phaseTolerance, bearing - base))
            return (base + drift, drift)
        }
        var web = neighborWeb
        var witness: Object = ["kind": "neighbor", "movingMM": xy(center + inner * direction(phase)),
                               "otherMM": xy(center + inner * direction(phase + pitch)),
                               "atDiameterMM": inner * 2, "phaseDriftDegrees": 0]
        if let outsideRadius, outsideRadius - outer - ring.cutRadius < web {
            web = outsideRadius - outer - ring.cutRadius
            witness = ["kind": "rim", "movingMM": xy(center + outer * direction(phase)),
                       "atDiameterMM": outer * 2, "phaseDriftDegrees": 0]
        }
        for (edge, distance, normal) in edges {
            let (angle, drift) = closest(normal)
            let gap = distance - outer * cos(angle - normal) - ring.cutRadius
            if gap < web {
                web = gap
                witness = ["kind": "edge", "edge": edge, "movingMM": xy(center + outer * direction(angle)),
                           "atDiameterMM": outer * 2, "phaseDriftDegrees": drift * 180 / Double.pi]
            }
        }
        for cut in fixed {
            let delta = cut.center - center
            let (angle, drift) = closest(atan2(delta.y, delta.x))
            let ray = direction(angle)
            // Project the fixed center onto the closest permitted radial segment.
            let at = min(outer, max(inner, simd_dot(delta, ray)))
            let p = center + at * ray
            let gap = simd_distance(p, cut.center) - cut.radius - ring.cutRadius
            if gap < web {
                web = gap
                witness = ["kind": "hole", "movingMM": xy(p), "otherMM": xy(cut.center), "otherDiameterMM": cut.radius * 2,
                           "atDiameterMM": at * 2, "phaseDriftDegrees": drift * 180 / Double.pi]
            }
        }
        return (web, witness)
    }
}

extension MacCadMCP {
    static var fitBoltCircleTool: Tool {
        tool("fit_bolt_circle", "Find every allowed phase over one repeat pitch of a centered bolt circle on a verified rectangular plate. Optional circle is the 1-based index in recognize_plate. Omit diameterMM or phaseDegrees for measured values. minimumWebMM must be positive. Uses maximum projected cut diameters on both sides, including recesses. Reports actual, requested, nearest feasible, and maximum-web orientations, plus limiting edge or hole. Optional diameterToleranceMM and phaseToleranceDegrees cover continuous ± changes to the proposed pitch diameter and whole-pattern angle. actual stays nominal. Edit steps for the best feasible orientation target a recovered copy only. Read only. Pass planId to inspect a ready preview.",
             ["revision": integer, "body": string, "planId": string, "circle": integer, "minimumWebMM": number,
              "diameterMM": number, "phaseDegrees": number, "diameterToleranceMM": number, "phaseToleranceDegrees": number], requiring: ["revision", "body", "minimumWebMM"], readOnly: true)
    }

    static var exportBoltCircleTool: Tool {
        tool("export_bolt_circle", "Export a verified plate’s bolt circle fit as a self-contained HTML report. Drag the pattern, inspect the limiting hole or edge and copy a request for an MCP client. Same projected clearance calculation as fit_bolt_circle. Exports the live model only.",
             ["revision": integer, "body": string, "circle": integer, "minimumWebMM": number,
              "diameterMM": number, "phaseDegrees": number, "title": string, "path": string, "overwrite": boolean],
             requiring: ["revision", "body", "minimumWebMM", "path"])
    }

    func exportBoltCircle(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let url = try args.path(extensions: ["html"])
        let overwrite = try args.optional("overwrite") ?? false
        let doc = window.sceneDocument, camera = doc.camera
        let (verified, report) = try await boltCircleReport(args, in: doc)
        let part = verified.source.part, plate = verified.plate
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        let title = try args.optional("title") ?? records[verified.id]?.name ?? "Bolt circle"
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 240 else {
            throw MCPFailure("Use a nonempty title up to 240 UTF-8 bytes.")
        }
        var summary = report
        summary["title"] = title
        summary["stock"] = vector(plate.size)
        summary["cuts"] = plate.cuts.map { cut -> Object in
            var item: Object = ["x": cut.center.x, "y": cut.center.y, "radius": cut.radius]
            item["circle"] = cut.ring
            return item
        }
        let frame = ViewportPNG.comparisonBodies(part.assembledBodies.filter { $0.id == verified.id }, records)
        try await withModelExportTicket(in: window) { ticket in
            let html = try await StudySheet.offlineReport("BoltCircleExplorer", frames: [frame], entries: [[:]],
                                                         summary: summary, view: camera, preset: .gallery)
            try verified.source.validate()
            try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { staged in
                try html.write(to: staged)
            }
        }
        var receipt = report
        receipt["path"] = url.path
        return receipt
    }

    func fitBoltCircle(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try await boltCircleReport(args, in: doc).1
    }

    private func boltCircleReport(_ args: Arguments, in doc: SceneDocument) async throws -> (VerifiedPlate, Object) {
        let web: Double = try args.required("minimumWebMM")
        let diameter: Double? = try args.optional("diameterMM")
        let phase: Double? = try args.optional("phaseDegrees")
        let diameterTolerance: Double = try args.optional("diameterToleranceMM") ?? 0
        let phaseTolerance: Double = try args.optional("phaseToleranceDegrees") ?? 0
        guard diameterTolerance >= 0, (0...360).contains(phaseTolerance) else {
            throw MCPFailure("Use nonnegative ± tolerances and at most 360° of phase variation.")
        }
        let selected: Int? = try args.optional("circle")
        guard web.isFinite, web > 0, diameter.map({ (1e-6...1e7).contains($0) }) ?? true,
              phase.map({ abs($0) <= 360_000 }) ?? true else {
            throw MCPFailure("Use a positive web, a diameter from 0.000001 to 10000000 mm and a phase within ±360000°.")
        }
        let verified = try await verifiedPlate(args, in: doc)
        let plate = verified.plate
        guard !plate.rings.isEmpty else { throw MCPFailure("No complete centered bolt circle of five or more matching holes was found.") }
        guard let index = selected ?? (plate.rings.count == 1 ? 1 : nil), (1...plate.rings.count).contains(index) else {
            throw MCPFailure("Select a circle from 1 through \(plate.rings.count) using recognize_plate.")
        }
        let ring = plate.rings[index - 1]
        let fixed = plate.cuts.filter { $0.ring != index }
        func layout(_ d: Double) -> PlateClocking {
            PlateClocking(center: SIMD2(plate.size.x, plate.size.y) / 2, ring: ring, fixed: fixed, radius: d / 2)
        }
        var fit = layout(diameter ?? ring.diameter)
        guard diameterTolerance < 2 * fit.radius else {
            throw MCPFailure("The minimum pitch diameter must stay positive throughout the tolerance range.")
        }
        fit.radiusTolerance = diameterTolerance / 2
        fit.phaseTolerance = phaseTolerance * .pi / 180
        let requested = fit.normalized((phase ?? ring.phase) * .pi / 180)
        func degrees(_ a: Double) -> Double {
            let value = a * 180 / .pi, nominal = (value * 1e8).rounded() / 1e8
            return abs(value - nominal) < 1e-10 ? nominal : value
        }
        func describe(_ layout: PlateClocking, _ angle: Double) -> Object {
            let result = layout.measure(angle)
            var item: Object = ["phaseDegrees": degrees(angle), "diameterMM": 2 * layout.radius, "webMM": result.web,
                                "meetsMinimum": result.web >= web - 1e-9, "limiting": result.witness]
            if layout.radiusTolerance > 0 || layout.phaseTolerance > 0 {
                var nominal = layout
                nominal.radiusTolerance = 0
                nominal.phaseTolerance = 0
                item["nominalWebMM"] = nominal.measure(angle).web
            }
            return item
        }
        var result = verified.source.details
        result["body"] = verified.id.description
        result["circle"] = index
        result["count"] = ring.count
        result["pitchDegrees"] = degrees(fit.pitch)
        result["projectedDiameterMM"] = ring.cutRadius * 2
        result["minimumWebMM"] = web
        result["diameterToleranceMM"] = diameterTolerance
        result["phaseToleranceDegrees"] = phaseTolerance
        result["actual"] = describe(layout(ring.diameter), ring.phase * .pi / 180)
        result["requested"] = describe(fit, requested)
        let spans = fit.windows(web: web)
        result["windowsDegrees"] = spans.map { [degrees($0.lowerBound), degrees($0.upperBound)] }
        let best = fit.optimum(near: requested)
        result["best"] = describe(fit, best)
        result["feasible"] = !spans.isEmpty
        if let nearest = fit.nearest(in: spans, to: requested) {
            result["nearest"] = describe(fit, nearest)
            let bestValid = fit.nearest(in: spans, to: best) ?? nearest
            func edit(_ name: String, _ value: String) -> Object {
                let args: Object = ["action": "set", "name": name, "formula": ["text": value, "lengthUnit": "mm"]]
                return ["command": "maccad_edit_parameter", "arguments": args]
            }
            func literal(_ value: Double) -> String {
                value.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))
                    .grouping(.never).precision(.fractionLength(0...14)))
            }
            result["bestStepsForRecoveredCopy"] = [edit(ring.pitchName, "\(literal(fit.radius * 2)) mm"),
                                                   edit(ring.phaseName, "\(literal(degrees(bestValid))) deg")]
        }
        return (verified, result)
    }
}
