import Foundation
import MacCadCore
import simd

extension MacCadMCP {
    func otherWindow(for handle: String, excluding doc: SceneDocument, message: String) throws -> DocumentWindow {
        let window = try openWindow(for: handle, message: message)
        guard window.sceneDocument !== doc else { throw MCPFailure(message) }
        return window
    }

    static var designAdapterTool: Tool {
        let other = modelingObject(["document": string, "revision": integer, "body": string, "circle": integer],
                                   requiring: ["document", "revision", "body"])
        let seat = uniformObject(["diameterMM", "depthMM"]), fixture = uniformObject(["radialAllowanceMM", "landWidthMM"])
        return tool("design_adapter", "Design a circular adapter from centered bolt circles on two verified rectangular plates. The current plate supplies the front pattern and the other document supplies the back. Align recovered XY axes in the same direction. Clocking fixed preserves both angles. maximizeGap permits a signed rotation of the back plate. Uses through drill diameters, optional front and back counterbores, and worst projected web including the center and rim. Does not check the rest of the assembly, fastener seating or strength. Returns a fit report without changes by default. Set preview true to verify the solid and open a new unsaved plan when feasible. Use the returned id for plan_status and apply_plan. Supply preservePatterns with radialAllowanceMM and landWidthMM to attach verified fixed pin fixtures to both sides of the new model. Neither source changes.",
                    ["revision": integer, "body": string, "circle": integer, "other": other, "clocking": choice(["fixed", "maximizeGap"]),
                     "outsideDiameterMM": number, "boreDiameterMM": number, "thicknessMM": number, "minimumWebMM": number,
                     "frontCounterbore": seat, "backCounterbore": seat, "preview": boolean, "preservePatterns": fixture],
                    requiring: ["revision", "body", "other", "clocking", "outsideDiameterMM", "boreDiameterMM", "thicknessMM", "minimumWebMM"])
    }

    func designAdapter(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let other = try args.sub("other")
        let window = try otherWindow(for: other.required("document"), excluding: doc,
                                     message: "Choose the mating plate in another open document.")
        func pattern(_ recovered: VerifiedPlate, _ args: Arguments, _ seat: AdapterRing.Seat?) throws -> AdapterRing {
            let rings = recovered.plate.rings, selected: Int? = try args.optional("circle")
            guard let n = selected ?? (rings.count == 1 ? 1 : nil), (1...rings.count).contains(n) else {
                throw MCPFailure("Select one centered circle from recognize_plate on each part.")
            }
            return AdapterRing(source: rings[n - 1], seat: seat)
        }
        let a = try await verifiedPlate(args, in: doc), b = try await verifiedPlate(other, in: window.sceneDocument)
        let front = try pattern(a, args, args.optional("frontCounterbore"))
        let back = try pattern(b, other, args.optional("backCounterbore"))
        let adapter = try PlateAdapter(front: front, back: back, outside: args.required("outsideDiameterMM"),
                                       bore: args.required("boreDiameterMM"), thickness: args.required("thicknessMM"),
                                       web: args.required("minimumWebMM"), rotate: args.required("clocking") == "maximizeGap")
        func validate() throws {
            try a.source.validate(); try b.source.validate()
            guard application.mcpWindows.contains(where: { $0 === window }),
                  application.mcpWindows.contains(where: { $0.sceneDocument === doc }) else {
                throw MCPFailure("A source plate closed during design.")
            }
        }
        try validate()
        var report = adapter.report
        report["revision"] = a.source.part.package.manifest.revision
        report["otherRevision"] = b.source.part.package.manifest.revision
        let preview = try args.optional("preview") ?? false, guardBand: PlateAdapter.GuardBand? = try args.optional("preservePatterns")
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
                let reqs = adapter.requirements(body: body.id.description, band: guardBand)
                let src = InspectionSource(part: history.current, details: [:], validate: { try Task.checkCancellation() })
                _ = try await DesignRequirements(.init(values: ["requirements": reqs]))
                    .evaluate(src, geometry: geometry, requirePass: true, detail: .summary)
                _ = try history.saveDesignChecks(try SavedDesignChecks(
                    json: JSONSerialization.data(withJSONObject: reqs, options: [.sortedKeys]), in: history.current.package.manifest))
            }
            report.merge(receipt) { _, v in v }
            report["fixturePins"] = guardBand == nil ? 0 : front.source.count + back.source.count
            report["volumeMM3"] = solid.volume
        }
        return report
    }
}

struct AdapterRing {
    struct Seat: Decodable { let diameterMM, depthMM: Double }
    let source: PlateRecipe.Ring; let seat: Seat?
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
        (0..<source.count).map { let a = degrees * .pi / 180 + Double($0) * pitch; return SIMD2(cos(a), sin(a)) * radius }
    }
}

struct PlateAdapter {
    typealias Object = MacCadMCP.Object
    let front, back: AdapterRing
    let outside, bore, thickness, web, phase, bestPhase, fixedWeb, chosenWeb, bestWeb: Double
    let windows: [ClosedRange<Double>]

    init(front: AdapterRing, back: AdapterRing, outside: Double, bore: Double, thickness: Double, web: Double, rotate: Bool) throws {
        guard [outside, bore, thickness, web].allSatisfy({ (0.0001...1_000_000).contains($0) }), outside > bore else {
            throw MCPFailure("Use positive stock and web dimensions with the bore smaller than the outside diameter.")
        }
        try front.validate(thickness); try back.validate(thickness)
        self.front = front; self.back = back
        self.outside = outside; self.bore = bore; self.thickness = thickness; self.web = web
        let baseWeb = min(outside / 2 - front.radius - front.cut, front.radius - bore / 2 - front.cut,
                          2 * (front.radius * sin(front.pitch / 2) - front.cut))
        let cuts = front.centers(at: front.source.phase).map { PlateRecipe.Cut(center: $0, radius: front.cut, ring: nil) }
            + [.init(center: .zero, radius: bore / 2, ring: nil)]
        let moving = PlateRecipe.Ring(count: back.source.count, diameter: back.source.diameter, phase: back.source.phase,
                                      cutRadius: back.cut, pitchName: "back_pitch", phaseName: "back_phase", holeDiameter: back.source.holeDiameter)
        let fit = PlateClocking(center: .zero, ring: moving, fixed: cuts, radius: back.radius, outsideRadius: outside / 2)
        let initial = back.source.phase * .pi / 180, degrees = fit.optimum(near: initial) * 180 / .pi
        let snapped = (degrees * 1e8).rounded() / 1e8, proposed = abs(snapped - degrees) < 1e-9 ? snapped : degrees
        bestPhase = abs(proposed - 360 / Double(back.source.count)) < 1e-9 ? 0 : proposed
        phase = rotate ? bestPhase : back.source.phase
        fixedWeb = min(baseWeb, fit.measure(initial).web); bestWeb = min(baseWeb, fit.measure(bestPhase * .pi / 180).web)
        chosenWeb = rotate ? bestWeb : fixedWeb; windows = baseWeb >= web ? fit.windows(web: web) : []
    }

    var feasible: Bool { chosenWeb >= web - 1e-9 }
    var volume: Double {
        .pi * (outside * outside - bore * bore) * thickness / 4 - front.volume(thickness) - back.volume(thickness)
    }

    func turn(to angle: Double) -> Double {
        let pitch = 360 / Double(back.source.count), delta = angle - back.source.phase
        return delta - (delta / pitch).rounded() * pitch
    }

    var report: Object {
        ["feasible": feasible, "minimumWebMM": web, "webMM": chosenWeb, "fixedWebMM": fixedWeb,
         "bestWebMM": bestWeb, "bestBackTurnDegrees": turn(to: bestPhase), "backTurnDegrees": turn(to: phase),
         "frontCount": front.source.count, "backCount": back.source.count, "frontPitchMM": front.source.diameter,
         "backPitchMM": back.source.diameter, "frontPhaseDegrees": front.source.phase, "backPhaseDegrees": phase,
         "backPhaseWindowsDegrees": windows.map { [$0.lowerBound * 180 / .pi, $0.upperBound * 180 / .pi] },
         "minimumOutsideDiameterMM": 2 * (max(front.radius + front.cut, back.radius + back.cut) + web),
         "maximumBoreDiameterMM": max(0, 2 * (min(front.radius - front.cut, back.radius - front.cut) - web))]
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
        func req(_ ring: AdapterRing, _ label: String, _ clock: Double, _ z: Double) -> Object {
            let drill = ring.source.holeDiameter
            let pins: [Object] = ring.centers(at: clock).map { ["startMM": [$0.x, $0.y, z], "endMM": [$0.x, $0.y, thickness - z]] }
            return ["name": label, "fixture": ["body": body, "pins": pins, "entryReliefMM": ring.seat?.depthMM ?? 0,
                                               "pinDiameterMM": drill - 2 * band.radialAllowanceMM,
                                               "landInsideDiameterMM": drill + 2 * band.radialAllowanceMM, "landWidthMM": band.landWidthMM] as Object]
        }
        return [req(front, "Front mounting pattern", front.source.phase, thickness), req(back, "Back mounting pattern", phase, 0)]
    }

    var steps: [Object] {
        var params = [mcpRecipeParam("outside_diameter", outside), mcpRecipeParam("center_bore", bore), mcpRecipeParam("thickness", thickness)]
        var entities: [Object] = [], constraints: [Object] = []
        for (key, d) in [("outside_diameter", outside), ("center_bore", bore)] {
            entities.append(["id": key, "type": "circle", "center": [0, 0], "radius": d / 2])
            constraints += [
                ["id": "center_" + key, "type": "fixPoint", "references": [["entity": key, "role": "center"]]],
                ["id": "size_" + key, "type": "radius", "references": [["entity": key, "role": "entity"]], "value": d / 2, "formula": key + " / 2"]
            ]
        }
        var steps = [
            mcpRecipeStep("create_sketch_geometry", ["name": "Adapter ring", "plane": "XY", "entities": entities, "constraints": constraints], as: "ring"),
            mcpRecipeStep("extrude", ["sketch": "$ring", "distance": thickness, "distanceFormula": "thickness"], as: "blank")
        ]
        for (side, pattern, clock) in [("front", front, front.source.phase), ("back", back, phase)] {
            let label = side.capitalized
            params += [mcpRecipeParam(side + "_pitch", pattern.source.diameter),
                       mcpRecipeParam(side + "_phase", clock, angle: true),
                       mcpRecipeParam(side + "_drill", pattern.source.holeDiameter)]
            let layout = mcpPointLayoutSketch(
                name: label + " pattern", alias: side, offset: side == "front" ? (thickness, "thickness") : nil, fixPrefix: "anchor",
                items: pattern.centers(at: clock).enumerated().map { i, pos in
                    let angle = "\(side)_phase + 360 deg * \(i) / \(pattern.source.count)"
                    return (pos, "\(side)_pitch / 2 * cos(\(angle))", "\(side)_pitch / 2 * sin(\(angle))")
                })
            var hole: Object = ["name": label + " holes", "targets": ["$blank.bodyID"], "diameter": pattern.source.holeDiameter,
                                "depth": ["type": "throughAll"],
                                "placement": ["type": "sketchPlane", "sketch": "$" + side, "centers": layout.refs,
                                              "direction": side == "front" ? "reverse" : "normal"]]
            var formulas = ["diameter": side + "_drill"]
            if let seat = pattern.seat {
                params += [mcpRecipeParam(side + "_seat", seat.diameterMM), mcpRecipeParam(side + "_depth", seat.depthMM)]
                hole["entrance"] = ["type": "counterbore", "diameter": seat.diameterMM, "depth": seat.depthMM]
                formulas["entranceDiameter"] = side + "_seat"; formulas["entranceDepth"] = side + "_depth"
            }
            hole["formulas"] = formulas
            steps += [layout.step, mcpRecipeStep("hole", hole)]
        }
        steps.insert(mcpRecipeStep("set_parameters", ["parameters": params]), at: 0)
        return steps
    }
}
