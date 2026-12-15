import Foundation
import MacCadCore
import simd

extension MacCadMCP {
    static var designAdapterTool: Tool {
        let other = modelingObject(["document": string, "revision": integer, "body": string, "circle": integer],
                                   requiring: ["document", "revision", "body"])
        let seat = modelingObject(["diameterMM": number, "depthMM": number], requiring: ["diameterMM", "depthMM"])
        let fixture = modelingObject(["radialAllowanceMM": number, "landWidthMM": number], requiring: ["radialAllowanceMM", "landWidthMM"])
        return tool("design_adapter", "Design a circular adapter from centered bolt circles on two verified rectangular plates. The current plate supplies the front pattern and the other document supplies the back. Align recovered XY axes in the same direction. Clocking fixed preserves both angles. maximizeGap permits a signed rotation of the back plate. Uses through drill diameters, optional front and back counterbores, and worst projected web including the center and rim. Does not check the rest of the assembly, fastener seating or strength. Returns a fit report without changes by default. Set preview true to verify the solid and open a new unsaved plan when feasible. Use the returned id for plan_status and apply_plan. Supply preservePatterns with radialAllowanceMM and landWidthMM to attach verified fixed pin fixtures to both sides of the new model. Neither source changes.",
                    ["revision": integer, "body": string, "circle": integer, "other": other, "clocking": choice(["fixed", "maximizeGap"]),
                     "outsideDiameterMM": number, "boreDiameterMM": number, "thicknessMM": number, "minimumWebMM": number,
                     "frontCounterbore": seat, "backCounterbore": seat, "preview": boolean, "preservePatterns": fixture],
                    requiring: ["revision", "body", "other", "clocking", "outsideDiameterMM", "boreDiameterMM", "thicknessMM", "minimumWebMM"])
    }

    func designAdapter(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let other = Arguments(values: try args.object("other"))
        let handle: String = try other.required("document")
        guard let window = application.mcpWindows.first(where: { $0.automationID == handle }), window.sceneDocument !== doc else {
            throw MCPFailure("Choose the mating plate in another open document.")
        }
        func pattern(_ recovered: VerifiedPlate, args: Arguments, counterbore: AdapterRing.Seat?) throws -> AdapterRing {
            let rings = recovered.plate.rings
            let selected: Int? = try args.optional("circle")
            guard let n = selected ?? (rings.count == 1 ? 1 : nil), n > 0, n <= rings.count else {
                throw MCPFailure("Select one centered circle from recognize_plate on each part.")
            }
            return AdapterRing(source: rings[n - 1], seat: counterbore)
        }
        let a = try await verifiedPlate(args, in: doc)
        let b = try await verifiedPlate(other, in: window.sceneDocument)
        let front = try pattern(a, args: args, counterbore: args.optional("frontCounterbore"))
        let back = try pattern(b, args: other, counterbore: args.optional("backCounterbore"))
        let adapter = try PlateAdapter(front: front, back: back, outside: args.required("outsideDiameterMM"),
                                       bore: args.required("boreDiameterMM"), thickness: args.required("thicknessMM"),
                                       web: args.required("minimumWebMM"), rotate: args.required("clocking") == "maximizeGap")
        func validate() throws {
            try a.source.validate()
            try b.source.validate()
            guard application.mcpWindows.contains(where: { $0 === window }),
                  application.mcpWindows.contains(where: { $0.sceneDocument === doc }) else {
                throw MCPFailure("A source plate closed during design.")
            }
        }
        try validate()
        var report = adapter.report
        report["revision"] = a.source.part.package.manifest.revision
        report["otherRevision"] = b.source.part.package.manifest.revision
        let preview = try args.optional("preview") ?? false
        let guardBand: PlateAdapter.GuardBand? = try args.optional("preservePatterns")
        if let guardBand {
            guard preview else { throw MCPFailure("Use preservePatterns with preview set to true.") }
            try guardBand.validate(adapter)
        }
        if preview, adapter.feasible {
            let plan = try MacCadModelingPlan(label: "Bolt Circle Adapter", objects: adapter.steps)
            let rebuilt = try await evaluateRecipe(plan, geometry: doc.geometry)
            guard rebuilt.assembledBodies.count == 1, rebuilt.rebuildIssues.isEmpty,
                  let solid = rebuilt.assembledBodies.first?.scene.properties, solid.solidCount == 1,
                  abs(solid.volume - adapter.volume) < max(1e-6, adapter.volume * 1e-8) else {
                throw MCPFailure("The adapter solid did not match the blank and drill volumes.")
            }
            try validate()
            report["sourceRevision"] = report.removeValue(forKey: "revision")
            let receipt = try openRecipePreview(plan, from: doc) { history, geometry in
                guard let guardBand else { return }
                guard let body = history.current.assembledBodies.first else { throw MCPFailure("The adapter is missing.") }
                let requirements = adapter.requirements(body: body.id.description, band: guardBand)
                let source = InspectionSource(part: history.current, details: [:], validate: { try Task.checkCancellation() })
                let checks = try DesignRequirements(.init(values: ["requirements": requirements]))
                _ = try await checks.evaluate(source, geometry: geometry, requirePass: true, detail: .summary)
                let json = try JSONSerialization.data(withJSONObject: requirements, options: [.sortedKeys])
                let saved = try SavedDesignChecks(json: json, in: history.current.package.manifest)
                _ = try history.saveDesignChecks(saved)
            }
            report.merge(receipt) { _, new in new }
            report["fixturePins"] = guardBand == nil ? 0 : front.source.count + back.source.count
            report["volumeMM3"] = solid.volume
        }
        return report
    }
}

struct AdapterRing {
    struct Seat: Decodable {
        let diameterMM, depthMM: Double
    }
    let source: PlateRecipe.Ring
    let seat: Seat?
    var radius: Double { source.diameter / 2 }
    var cut: Double { (seat?.diameterMM ?? source.holeDiameter) / 2 }
    var pitch: Double { 2 * .pi / Double(source.count) }

    func validate(_ thickness: Double) throws {
        guard let seat else { return }
        guard seat.diameterMM > source.holeDiameter, seat.depthMM > 0, seat.depthMM < thickness else {
            throw MCPFailure("A counterbore must be wider than the drill and shallower than the adapter.")
        }
    }

    func volume(_ thickness: Double) -> Double {
        let shaft = source.holeDiameter / 2
        return .pi * Double(source.count) * (shaft * shaft * thickness + (cut * cut - shaft * shaft) * (seat?.depthMM ?? 0))
    }

    func centers(at degrees: Double) -> [SIMD2<Double>] {
        (0..<source.count).map { i in
            let angle = degrees * .pi / 180 + Double(i) * pitch
            return SIMD2(cos(angle), sin(angle)) * radius
        }
    }
}

struct PlateAdapter {
    typealias Object = MacCadMCP.Object
    let front, back: AdapterRing
    let outside, bore, thickness, web: Double
    let phase, bestPhase, fixedWeb, chosenWeb, bestWeb: Double
    let windows: [ClosedRange<Double>]

    init(front: AdapterRing, back: AdapterRing, outside: Double, bore: Double, thickness: Double,
         web: Double, rotate: Bool) throws {
        guard [outside, bore, thickness, web].allSatisfy({ (0.0001...1_000_000).contains($0) }), outside > bore else {
            throw MCPFailure("Use positive stock and web dimensions with the bore smaller than the outside diameter.")
        }
        try front.validate(thickness)
        try back.validate(thickness)
        self.front = front
        self.back = back
        self.outside = outside
        self.bore = bore
        self.thickness = thickness
        self.web = web

        let baseWeb = min(outside / 2 - front.radius - front.cut, front.radius - bore / 2 - front.cut,
                          2 * (front.radius * sin(front.pitch / 2) - front.cut))
        var cuts = front.centers(at: front.source.phase).map { PlateRecipe.Cut(center: $0, radius: front.cut, ring: nil) }
        cuts.append(.init(center: .zero, radius: bore / 2, ring: nil))
        let moving = PlateRecipe.Ring(count: back.source.count, diameter: back.source.diameter, phase: back.source.phase,
                                      cutRadius: back.cut, pitchName: "back_pitch", phaseName: "back_phase", holeDiameter: back.source.holeDiameter)
        let fit = PlateClocking(center: .zero, ring: moving, fixed: cuts, radius: back.radius, outsideRadius: outside / 2)
        let initial = back.source.phase * .pi / 180
        let optimum = fit.optimum(near: initial)
        let degrees = optimum * 180 / .pi
        let snapped = (degrees * 1e8).rounded() / 1e8
        let proposed = abs(snapped - degrees) < 1e-9 ? snapped : degrees
        bestPhase = abs(proposed - 360 / Double(back.source.count)) < 1e-9 ? 0 : proposed
        phase = rotate ? bestPhase : back.source.phase
        fixedWeb = min(baseWeb, fit.measure(initial).web)
        bestWeb = min(baseWeb, fit.measure(bestPhase * .pi / 180).web)
        chosenWeb = rotate ? bestWeb : fixedWeb
        windows = baseWeb >= web ? fit.windows(web: web) : []
    }

    var feasible: Bool { chosenWeb >= web - 1e-9 }
    var volume: Double {
        .pi * (outside * outside - bore * bore) * thickness / 4 - front.volume(thickness) - back.volume(thickness)
    }

    func turn(to angle: Double) -> Double {
        let pitch = 360 / Double(back.source.count)
        let delta = angle - back.source.phase
        return delta - (delta / pitch).rounded() * pitch
    }

    var report: Object {
        var result: Object = ["feasible": feasible, "minimumWebMM": web, "webMM": chosenWeb, "fixedWebMM": fixedWeb,
                              "bestWebMM": bestWeb, "bestBackTurnDegrees": turn(to: bestPhase), "backTurnDegrees": turn(to: phase),
                              "frontCount": front.source.count, "backCount": back.source.count,
                              "frontPitchMM": front.source.diameter, "backPitchMM": back.source.diameter,
                              "frontPhaseDegrees": front.source.phase, "backPhaseDegrees": phase]
        result["backPhaseWindowsDegrees"] = windows.map { [$0.lowerBound * 180 / .pi, $0.upperBound * 180 / .pi] }
        result["minimumOutsideDiameterMM"] = 2 * (max(front.radius + front.cut, back.radius + back.cut) + web)
        result["maximumBoreDiameterMM"] = max(0, 2 * (min(front.radius - front.cut, back.radius - back.cut) - web))
        return result
    }

    struct GuardBand: Decodable {
        let radialAllowanceMM, landWidthMM: Double
        func validate(_ design: PlateAdapter) throws {
            let small = min(design.front.source.holeDiameter, design.back.source.holeDiameter)
            guard radialAllowanceMM >= 0, 2 * radialAllowanceMM < small, landWidthMM > 0 else {
                throw MCPFailure("Use a positive land width and a nonnegative radial allowance smaller than both drill radii.")
            }
        }
    }

    func requirements(body: String, band: GuardBand) -> [Object] {
        func requirement(_ ring: AdapterRing, label: String, clock: Double, z: Double) -> Object {
            let pins: [Object] = ring.centers(at: clock).map { p in
                ["startMM": [p.x, p.y, z], "endMM": [p.x, p.y, thickness - z]]
            }
            let drill = ring.source.holeDiameter
            let fixture: Object = ["body": body, "pins": pins, "entryReliefMM": ring.seat?.depthMM ?? 0,
                                   "pinDiameterMM": drill - 2 * band.radialAllowanceMM,
                                   "landInsideDiameterMM": drill + 2 * band.radialAllowanceMM,
                                   "landWidthMM": band.landWidthMM]
            return ["name": label, "fixture": fixture]
        }
        return [requirement(front, label: "Front mounting pattern", clock: front.source.phase, z: thickness),
                requirement(back, label: "Back mounting pattern", clock: phase, z: 0)]
    }

    var steps: [Object] {
        var params: [Object] = []
        func add(_ name: String, _ value: Double, angle: Bool = false) {
            let unit = angle ? "deg" : "mm"
            params.append(["name": name, "kind": angle ? "angle" : "length", "formula": ["text": "\(value) \(unit)", "lengthUnit": "mm"]])
        }
        func step(_ command: String, _ args: Object, as alias: String? = nil) -> Object {
            var item: Object = ["command": "maccad_" + command, "arguments": args]
            item["as"] = alias
            return item
        }
        add("outside_diameter", outside)
        add("center_bore", bore)
        add("thickness", thickness)
        var entities: [Object] = [], constraints: [Object] = []
        for (key, d) in [("outside_diameter", outside), ("center_bore", bore)] {
            entities.append(["id": key, "type": "circle", "center": [0, 0], "radius": d / 2])
            constraints.append(["id": "center_" + key, "type": "fixPoint", "references": [["entity": key, "role": "center"]]])
            constraints.append(["id": "size_" + key, "type": "radius", "references": [["entity": key, "role": "entity"]],
                                "value": d / 2, "formula": key + " / 2"])
        }
        var steps = [step("create_sketch_geometry", ["name": "Adapter ring", "plane": "XY", "entities": entities, "constraints": constraints], as: "ring"),
                     step("extrude", ["sketch": "$ring", "distance": thickness, "distanceFormula": "thickness"], as: "blank")]
        for (side, pattern, clock) in [("front", front, front.source.phase), ("back", back, phase)] {
            let label = side.capitalized
            add(side + "_pitch", pattern.source.diameter)
            add(side + "_phase", clock, angle: true)
            add(side + "_drill", pattern.source.holeDiameter)
            var points: [Object] = [], fixes: [Object] = [], references: [String] = []
            for (i, position) in pattern.centers(at: clock).enumerated() {
                let id = "p\(i)"
                let angle = "\(side)_phase + 360 deg * \(i) / \(pattern.source.count)"
                points.append(["type": "point", "id": id, "position": [position.x, position.y]])
                fixes.append(["type": "fixPoint", "id": "anchor\(i)", "references": [["entity": id, "role": "point"]],
                              "xFormula": "\(side)_pitch / 2 * cos(\(angle))", "yFormula": "\(side)_pitch / 2 * sin(\(angle))"])
                references.append("$\(side).entityIDs.\(id)")
            }
            var layout: Object = ["name": label + " pattern", "plane": "XY", "entities": points, "constraints": fixes]
            if side == "front" {
                layout["offset"] = thickness
                layout["offsetFormula"] = "thickness"
            }
            steps.append(step("create_sketch_geometry", layout, as: side))
            let placement: Object = ["type": "sketchPlane", "sketch": "$" + side, "centers": references,
                                     "direction": side == "front" ? "reverse" : "normal"]
            var hole: Object = ["name": label + " holes", "placement": placement, "targets": ["$blank.bodyID"],
                                "diameter": pattern.source.holeDiameter, "depth": ["type": "throughAll"]]
            var formulas = ["diameter": side + "_drill"]
            if let seat = pattern.seat {
                add(side + "_seat", seat.diameterMM)
                add(side + "_depth", seat.depthMM)
                hole["entrance"] = ["type": "counterbore", "diameter": seat.diameterMM, "depth": seat.depthMM]
                formulas["entranceDiameter"] = side + "_seat"
                formulas["entranceDepth"] = side + "_depth"
            }
            hole["formulas"] = formulas
            steps.append(step("hole", hole))
        }
        steps.insert(step("set_parameters", ["parameters": params]), at: 0)
        return steps
    }
}
