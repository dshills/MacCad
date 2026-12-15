import Foundation
import MacCadCore

/// Sun input, stationary internal ring and equally spaced planets. Integer
/// tooth counts determine both the carrier ratio and assembly phasing.
struct PlanetarySearch: Sendable {
    let request: GearTrainSearch
    let count: Int
    let rim: Double
    var thickness: Double { max(0.5, request.faceWidth / 3) }
    var gap: Double { request.module / 3 }

    @MainActor init(_ args: MacCadMCP.Arguments) throws {
        request = try GearTrainSearch(args)
        count = try args.optional("planetCount") ?? 3
        rim = try args.optional("rimThicknessMM") ?? 3 * request.module
        guard (2...5).contains(count), SpurGearParameters.rimThicknessRange.contains(rim),
              request.thinning > 0 else {
            throw MCPFailure("Use 2–5 planets, a positive tooth thinning and a 0.1–1,000 mm ring rim.")
        }
    }

    struct Layout: Sendable {
        let sun: Int
        let planet: Int
        var ring: Int { sun + 2 * planet }
        let orbit: Double
        let outer: Double
        let reduction: Double
        let error: Double
        var spin: Double { 1 - Double(ring) / Double(planet) }

        func phase(at azimuth: Double) -> Double {
            // The sun's tooth center lies on +X. Account for the half-pitch
            // offset at the inward contact and the rotation of the line of centers.
            let turn = azimuth + 180 + (azimuth * Double(sun) - 180) / Double(planet)
            return turn.remainder(dividingBy: 360 / Double(planet))
        }
    }

    func solve() throws -> [Layout] {
        let input = request
        let sizes = SpurGearParameters.teethRange.filter { teeth in
            (try? SpurGearParameters(teeth: teeth, module: input.module, faceWidth: input.faceWidth,
                                     boreDiameter: input.bore, toothThinning: input.thinning)) != nil
        }
        var choices = [Layout]()
        for sun in sizes {
            try Task.checkCancellation()
            for planet in sizes {
                let ring = sun + 2 * planet
                guard SpurGearParameters.internalTeethRange.contains(ring),
                      (ring + sun).isMultiple(of: count) else { continue }
                let orbit = Double(sun + planet) * input.module / 2
                if let required = input.centerDistance, abs(required - orbit) > 1e-7 { continue }
                let spacing = 2 * orbit * sin(.pi / Double(count))
                guard spacing > Double(planet + 2) * input.module + 1e-6,
                      let wheel = try? SpurGearParameters(teeth: ring, module: input.module, faceWidth: input.faceWidth,
                                                          toothThinning: input.thinning, rimThickness: rim),
                      wheel.outsideDiameter <= (input.maximumOD ?? .infinity) + 1e-9 else { continue }
                let ratio = 1 + Double(ring) / Double(sun)
                choices.append(.init(sun: sun, planet: planet, orbit: orbit, outer: wheel.outsideDiameter,
                                     reduction: ratio, error: 100 * (ratio - input.target) / input.target))
            }
        }
        return choices.sorted { (abs($0.error), $0.outer, $0.sun) < (abs($1.error), $1.outer, $1.sun) }
    }
}

extension MacCadMCP {
    static var planetaryTool: Tool {
        Tool("maccad_design_planetary", "Find a fixed-ring planetary reducer for the requested input sun speed / output carrier speed. Use 2–5 equally spaced planets (default 3). centerDistanceMM is the orbit radius. Outside diameter includes the ring rim (default 3 modules). Bore applies to sun, planets and carrier holes, default solid. Returns ranked choices and one preview_plan for a new document with native gears, a carrier plate and initial clearance checks. Optional signed motorRPM saves motion for one carrier turn. Shafts and bearings are left to the designer. No document required.",
             ["reduction": range(1...100), "moduleMM": range(SpurGearParameters.moduleRange),
              "faceWidthMM": range(SpurGearParameters.faceWidthRange), "boreDiameterMM": range(0...300),
              "toothThinningMM": range(0...1.25), "rimThicknessMM": range(SpurGearParameters.rimThicknessRange),
              "maxOutsideDiameterMM": range(0.001...1000), "centerDistanceMM": range(0.001...1000),
              "planetCount": ["type": "integer", "minimum": 2, "maximum": 5] as Object,
              "motorRPM": range(-3000...3000), "maxErrorPercent": range(0...25),
              "rank": ["type": "integer", "minimum": 1, "maximum": 10] as Object],
             requiring: ["reduction", "moduleMM", "faceWidthMM"], readOnly: true)
    }

    static func designPlanetary(_ args: Arguments) async throws -> Object {
        let search = try PlanetarySearch(args)
        let request = search.request
        let worker = Task.detached(priority: .userInitiated) { try search.solve() }
        let choices = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        let matched = choices.prefix { abs($0.error) <= request.tolerance + 1e-10 }.count
        let candidates = choices.prefix(10).enumerated().map { i, gear -> Object in
            ["rank": i + 1, "accepted": i < matched, "sunTeeth": gear.sun, "planetTeeth": gear.planet,
             "ringTeeth": gear.ring, "centerDistanceMM": gear.orbit, "outsideDiameterMM": gear.outer,
             "depthMM": request.faceWidth + search.thickness + search.gap, "reduction": gear.reduction,
             "errorPercent": gear.error, "carrierTurnsPerSunTurn": 1 / gear.reduction,
             "planetSpinPerCarrierTurn": gear.spin]
        }
        var result: Object = ["planetCount": search.count, "targetReduction": request.target,
                              "rank": request.rank, "matchingCount": matched, "feasibleCount": choices.count,
                              "candidates": candidates, "maxErrorPercent": request.tolerance]
        if choices.isEmpty {
            result["status"] = "noLayout"
            result["message"] = "No gears fit with this spacing and equal planet phasing. Try fewer planets, a smaller bore or a larger housing."
        } else if matched == 0 {
            result["status"] = "ratioMiss"
            result["message"] = "Review the nearest available ratios before changing the error allowance."
        } else if request.rank > matched {
            result["status"] = "rankUnavailable"
            result["message"] = "Choose an accepted rank."
        } else {
            result["status"] = "matched"
            result["steps"] = planetarySteps(search, choices[request.rank - 1])
        }
        return result
    }

    private static func planetarySteps(_ search: PlanetarySearch, _ set: PlanetarySearch.Layout) -> [Object] {
        let input = search.request
        var steps = [Object]()
        func add(_ command: String, _ fields: Object, alias: String? = nil) {
            var step: Object = ["command": "maccad_" + command, "arguments": fields]
            step["as"] = alias
            steps.append(step)
        }
        func circle(_ key: String, _ diameter: Double, _ x: Double = 0, _ y: Double = 0) -> Object {
            ["id": key, "shape": "circle", "x": x, "y": y, "diameter": diameter]
        }
        let stations = (0..<search.count).map { i -> (angle: Double, x: Double, y: Double) in
            let angle = Double(i) * 360 / Double(search.count)
            return (angle, set.orbit * cos(angle * .pi / 180), set.orbit * sin(angle * .pi / 180))
        }
        var profiles = [circle("rim", (Double(set.ring) - 2.5) * input.module)]
        if input.bore > 0 {
            profiles.append(circle("shaft", input.bore))
            for (i, point) in stations.enumerated() {
                profiles.append(circle("pin\(i)", input.bore, point.x, point.y))
            }
        }
        add("create_sketch_geometry", ["name": "Carrier profile", "plane": "XY", "offset": -search.gap - search.thickness,
                                       "entities": [Object](), "profiles": profiles], alias: "plate")
        add("extrude", ["sketch": "$plate", "distance": search.thickness], alias: "carrier")
        let carrier = "$carrier.bodyID"
        add("set_body", ["body": carrier, "name": "Planet carrier", "appearance": "cobaltMetallic"])
        func gear(_ key: String, _ teeth: Int, phase: Double = 0, internalGear: Bool = false) -> String {
            var fields: Object = ["teeth": teeth, "module": input.module, "faceWidth": input.faceWidth,
                                  "toothThinning": input.thinning, "phaseDegrees": phase]
            fields[internalGear ? "rimThickness" : "boreDiameter"] = internalGear ? search.rim : input.bore
            add("spur_gear", fields, alias: key)
            return "$\(key).bodyID"
        }
        let sun = gear("sun", set.sun)
        add("set_body", ["body": sun, "name": "Sun · \(set.sun)T", "appearance": "turnedBrass"])
        let ring = gear("ring", set.ring, phase: set.planet.isMultiple(of: 2) ? 0 : 180 / Double(set.ring), internalGear: true)
        add("set_body", ["body": ring, "name": "Fixed ring · \(set.ring)T", "appearance": "turnedSteel"])
        var ids = [sun, ring, carrier]
        var stages: [Object] = [["kind": "motor", "body": sun, "axis": "z", "pivot": [0, 0, 0]],
                                ["kind": "carrier", "body": carrier, "driver": sun, "fixedRing": ring, "axis": "z"]]
        for (i, point) in stations.enumerated() {
            let planet = gear("planet\(i + 1)", set.planet, phase: set.phase(at: point.angle))
            add("move_body", ["body": planet, "translationMM": [point.x, point.y, 0]])
            // Keep larger arrays within the native edit budget of a single plan.
            if search.count <= 3 {
                add("set_body", ["body": planet, "name": "Planet \(i + 1) · \(set.planet)T", "appearance": "turnedAluminum"])
            }
            ids.append(planet)
            stages.append(["kind": "planet", "body": planet, "axis": "z", "driver": carrier])
        }
        if let rpm = input.motorRPM {
            let drive: Object = ["rpm": rpm, "turns": set.reduction, "stages": stages]
            add("motor", ["action": "save", "drive": drive])
        }
        add("check_clearances", ["bodyIDs": ids, "requireClear": true])
        return steps
    }
}
