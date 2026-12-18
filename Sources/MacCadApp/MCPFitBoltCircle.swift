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
    let center: V; let ring: PlateRecipe.Ring; let fixed: [PlateRecipe.Cut]; let radius: Double
    var radiusTolerance = 0.0, phaseTolerance = 0.0; var outsideRadius: Double?
    var inner: Double { radius - radiusTolerance }
    var outer: Double { radius + radiusTolerance }
    var pitch: Double { 2 * .pi / Double(ring.count) }
    var neighborWeb: Double { 2 * (inner * sin(pitch / 2) - ring.cutRadius) }
    var edges: [(String, Double, Double)] {
        outsideRadius != nil ? [] : [("right", center.x, 0), ("top", center.y, .pi / 2), ("left", center.x, .pi), ("bottom", center.y, -.pi / 2)]
    }

    func normalized(_ phase: Double) -> Double {
        let a = phase.truncatingRemainder(dividingBy: pitch); return a < 0 ? a + pitch : a
    }

    func windows(web: Double) -> [Span] {
        guard neighborWeb >= web, outsideRadius.map({ $0 - outer - ring.cutRadius >= web }) ?? true else { return [] }
        let clearance = ring.cutRadius + web
        var result: [Span] = [0...pitch]
        func exclude(_ bearing: Double, _ cosine: Double) {
            guard cosine < 1, !result.isEmpty else { return }
            let half = acos(max(-1, cosine)) + phaseTolerance
            guard half <= pitch / 2 else { result = []; return }
            let mid = normalized(bearing)
            for p in [mid - pitch, mid, mid + pitch] {
                let low = p - half, high = p + half
                if high <= 0 || low >= pitch { continue }
                result = result.flatMap { s -> [Span] in
                    if high <= s.lowerBound || low >= s.upperBound { return [s] }
                    return (low >= s.lowerBound ? [s.lowerBound...low] : []) + (high <= s.upperBound ? [high...s.upperBound] : [])
                }
            }
        }
        for (_, distance, normal) in edges { exclude(normal, (distance - clearance) / outer) }
        for cut in fixed {
            let delta = cut.center - center, d = simd_length(delta), limit = clearance + cut.radius
            if limit <= max(0, inner - d, d - outer) { continue }
            if d == 0 { return [] }
            // Minimize the cosine threshold over the entire pitch radius band.
            let at = min(outer, max(inner, sqrt(max(0, (d - limit) * (d + limit)))))
            exclude(atan2(delta.y, delta.x), (d * d + at * at - limit * limit) / (2 * d * at))
            if result.isEmpty { break }
        }
        return result
    }

    func nearest(in spans: [Span], to target: Double) -> Double? {
        var best: Double?, dist = Double.infinity
        for span in spans {
            for value in [target, target - pitch, target + pitch] {
                let pt = min(span.upperBound, max(value, span.lowerBound))
                if abs(pt - value) < dist { dist = abs(pt - value); best = normalized(pt) }
            }
        }
        return best
    }

    /// Feasibility is monotone in web size. Bisect on clearance instead of
    /// sampling phases, so a very narrow valid window cannot fall between samples.
    func optimum(near target: Double) -> Double {
        var low = measure(target).web, high = neighborWeb, best = target
        for _ in 0..<56 where high - low >= 1e-10 {
            let mid = (low + high) / 2
            if let pt = nearest(in: windows(web: mid), to: target) { best = pt; low = mid } else { high = mid }
        }
        return best
    }

    func measure(_ phase: Double) -> (web: Double, witness: Object) {
        func dir(_ a: Double) -> V { V(cos(a), sin(a)) }
        func xy(_ p: V) -> [Double] { [p.x, p.y] }
        func closest(_ bearing: Double) -> (Double, Double) {
            let base = phase + ((bearing - phase) / pitch).rounded() * pitch
            let drift = min(phaseTolerance, max(-phaseTolerance, bearing - base))
            return (base + drift, drift)
        }
        var web = neighborWeb
        var witness: Object = ["kind": "neighbor", "movingMM": xy(center + inner * dir(phase)),
                               "otherMM": xy(center + inner * dir(phase + pitch)), "atDiameterMM": inner * 2, "phaseDriftDegrees": 0]
        func consider(_ gap: Double, _ kind: String, _ moving: V, _ at: Double, _ drift: Double = 0, _ extra: Object = [:]) {
            guard gap < web else { return }
            web = gap
            witness = extra.merging(["kind": kind, "movingMM": xy(moving), "atDiameterMM": at * 2,
                                     "phaseDriftDegrees": drift * 180 / Double.pi]) { _, v in v }
        }
        if let outsideRadius { consider(outsideRadius - outer - ring.cutRadius, "rim", center + outer * dir(phase), outer) }
        for (edge, distance, normal) in edges {
            let (angle, drift) = closest(normal)
            consider(distance - outer * cos(angle - normal) - ring.cutRadius, "edge", center + outer * dir(angle), outer, drift, ["edge": edge])
        }
        for cut in fixed {
            let delta = cut.center - center, (angle, drift) = closest(atan2(delta.y, delta.x)), ray = dir(angle)
            let at = min(outer, max(inner, simd_dot(delta, ray))), p = center + at * ray
            consider(simd_distance(p, cut.center) - cut.radius - ring.cutRadius, "hole", p, at, drift,
                     ["otherMM": xy(cut.center), "otherDiameterMM": cut.radius * 2])
        }
        return (web, witness)
    }
}

extension MacCadMCP {
    static var fitBoltCircleTool: Tool {
        tool("fit_bolt_circle", "Find every allowed phase over one repeat pitch of a centered bolt circle on a verified rectangular plate. Optional circle is the 1-based index in recognize_plate. Omit diameterMM or phaseDegrees for measured values. minimumWebMM must be positive. Uses maximum projected cut diameters on both sides, including recesses. Reports actual, requested, nearest feasible, and maximum-web orientations, plus limiting edge or hole. Optional diameterToleranceMM and phaseToleranceDegrees cover continuous ± changes to the proposed pitch diameter and whole-pattern angle. actual stays nominal. Edit steps for the best feasible orientation target a recovered copy only. Read only. Pass planId to inspect a ready preview.",
             ["revision": integer, "body": string, "planId": string, "circle": integer, "minimumWebMM": number,
              "diameterMM": number, "phaseDegrees": number, "diameterToleranceMM": number, "phaseToleranceDegrees": number],
             requiring: ["revision", "body", "minimumWebMM"], readOnly: true)
    }

    static var exportBoltCircleTool: Tool {
        tool("export_bolt_circle", "Export a verified plate’s bolt circle fit as a self-contained HTML report. Drag the pattern, inspect the limiting hole or edge and copy a request for an MCP client. Same projected clearance calculation as fit_bolt_circle. Exports the live model only.",
             ["revision": integer, "body": string, "circle": integer, "minimumWebMM": number,
              "diameterMM": number, "phaseDegrees": number, "title": string, "path": string, "overwrite": boolean],
             requiring: ["revision", "body", "minimumWebMM", "path"])
    }

    func exportBoltCircle(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let url = try args.path(extensions: ["html"]), overwrite = try args.overwrite()
        let doc = window.sceneDocument, camera = doc.camera
        let (verified, report) = try await boltCircleReport(args, in: doc)
        let part = verified.source.part, plate = verified.plate, records = Self.bodyRecords(in: part)
        let title = try Self.validatedTitle(args, default: records[verified.id]?.name ?? "Bolt circle")
        let cuts: [Object] = plate.cuts.map { c in
            var item: Object = ["x": c.center.x, "y": c.center.y, "radius": c.radius]; item["circle"] = c.ring; return item
        }
        let summary = report.merging(["title": title, "stock": vector(plate.size), "cuts": cuts]) { _, v in v }
        let frame = ViewportPNG.comparisonBodies(part.assembledBodies.filter { $0.id == verified.id }, records)
        try await writeExport(to: url, overwrite: overwrite, in: window, beforeWrite: { try verified.source.validate() }) {
            try await StudySheet.offlineReport("BoltCircleExplorer", frames: [frame], entries: [[:]],
                                               summary: summary, view: camera, preset: .gallery)
        }
        return report.merging(["path": url.path]) { _, v in v }
    }

    func fitBoltCircle(_ args: Arguments, in doc: SceneDocument) async throws -> Object { try await boltCircleReport(args, in: doc).1 }

    private func boltCircleReport(_ args: Arguments, in doc: SceneDocument) async throws -> (VerifiedPlate, Object) {
        let web: Double = try args.required("minimumWebMM")
        let diameter: Double? = try args.optional("diameterMM"), phase: Double? = try args.optional("phaseDegrees")
        let dTol: Double = try args.optional("diameterToleranceMM") ?? 0, pTol: Double = try args.optional("phaseToleranceDegrees") ?? 0
        guard dTol >= 0, (0...360).contains(pTol) else {
            throw MCPFailure("Use nonnegative ± tolerances and at most 360° of phase variation.")
        }
        let selected: Int? = try args.optional("circle")
        guard web.isFinite, web > 0, diameter.map({ (1e-6...1e7).contains($0) }) ?? true, phase.map({ abs($0) <= 360_000 }) ?? true else {
            throw MCPFailure("Use a positive web, a diameter from 0.000001 to 10000000 mm and a phase within ±360000°.")
        }
        let verified = try await verifiedPlate(args, in: doc), plate = verified.plate
        guard !plate.rings.isEmpty else { throw MCPFailure("No complete centered bolt circle of five or more matching holes was found.") }
        guard let index = selected ?? (plate.rings.count == 1 ? 1 : nil), (1...plate.rings.count).contains(index) else {
            throw MCPFailure("Select a circle from 1 through \(plate.rings.count) using recognize_plate.")
        }
        let ring = plate.rings[index - 1], fixed = plate.cuts.filter { $0.ring != index }
        func layout(_ d: Double) -> PlateClocking {
            PlateClocking(center: SIMD2(plate.size.x, plate.size.y) / 2, ring: ring, fixed: fixed, radius: d / 2)
        }
        var fit = layout(diameter ?? ring.diameter)
        guard dTol < 2 * fit.radius else { throw MCPFailure("The minimum pitch diameter must stay positive throughout the tolerance range.") }
        fit.radiusTolerance = dTol / 2; fit.phaseTolerance = Self.rad(pTol)
        let requested = fit.normalized(Self.rad(phase ?? ring.phase))
        func degrees(_ a: Double) -> Double {
            let v = Self.deg(a), n = (v * 1e8).rounded() / 1e8; return abs(v - n) < 1e-10 ? n : v
        }
        func describe(_ layout: PlateClocking, _ angle: Double) -> Object {
            let r = layout.measure(angle)
            var item: Object = ["phaseDegrees": degrees(angle), "diameterMM": 2 * layout.radius, "webMM": r.web,
                                "meetsMinimum": r.web >= web - 1e-9, "limiting": r.witness]
            if layout.radiusTolerance > 0 || layout.phaseTolerance > 0 {
                var nominal = layout; nominal.radiusTolerance = 0; nominal.phaseTolerance = 0
                item["nominalWebMM"] = nominal.measure(angle).web
            }
            return item
        }
        let spans = fit.windows(web: web), best = fit.optimum(near: requested)
        var result = verified.source.details.merging([
            "body": verified.id.description, "circle": index, "count": ring.count, "pitchDegrees": degrees(fit.pitch),
            "projectedDiameterMM": ring.cutRadius * 2, "minimumWebMM": web, "diameterToleranceMM": dTol,
            "phaseToleranceDegrees": pTol, "actual": describe(layout(ring.diameter), Self.rad(ring.phase)),
            "requested": describe(fit, requested), "windowsDegrees": spans.map { [degrees($0.lowerBound), degrees($0.upperBound)] },
            "best": describe(fit, best), "feasible": !spans.isEmpty
        ]) { _, v in v }
        if let nearest = fit.nearest(in: spans, to: requested) {
            result["nearest"] = describe(fit, nearest)
            let bestValid = fit.nearest(in: spans, to: best) ?? nearest
            func edit(_ name: String, _ value: Double, _ unit: String) -> Object {
                let text = value.formatted(.number.locale(Self.posixLocale).grouping(.never).precision(.fractionLength(0...14)))
                return Self.planStep("edit_parameter", ["action": "set", "name": name, "formula": ["text": "\(text) \(unit)", "lengthUnit": "mm"]])
            }
            result["bestStepsForRecoveredCopy"] = [edit(ring.pitchName, fit.radius * 2, "mm"), edit(ring.phaseName, degrees(bestValid), "deg")]
        }
        return (verified, result)
    }
}
