import Foundation
import MacCadCore

/// Sun input, stationary internal ring and equally spaced planets. Integer
/// tooth counts determine both the carrier ratio and assembly phasing.
struct PlanetarySearch: Sendable {
    let request: GearTrainSearch
    let count: Int
    let rim, pressure, pin, helix: Double
    let pair: Bool
    let objective: String
    let millTravel, maxBlankMass: Double?
    let patternLimit: Int?
    var thickness: Double { max(0.5, request.faceWidth / 3) }
    var gap: Double { request.module / 3 }

    @MainActor init(_ args: MacCadMCP.Arguments) throws {
        request = try GearTrainSearch(args, planetary: true)
        count = try args.optional("planetCount") ?? 3; rim = try args.optional("rimThicknessMM") ?? 3 * request.module
        pressure = try args.optionalRadians("pressureAngleDegrees") ?? MacCadMCP.rad(20)
        pin = try args.optional("pinDiameterMM") ?? request.bore; helix = try args.optional("helixAngleDegrees") ?? 0
        pair = try args.optional("twoStage") ?? false; objective = try args.optional("objective") ?? "compact"
        millTravel = try args.optional("maxMillTravelMM"); maxBlankMass = try args.optional("maxBlankMassGrams"); patternLimit = try args.optional("maxGearPatterns")
        guard pair || (!args.has("objective") && millTravel == nil && maxBlankMass == nil && patternLimit == nil) else {
            throw MCPFailure("Use ranking and workshop constraints with twoStage.")
        }
        guard ["compact", "stock", "workshop", "mass"].contains(objective),
              [millTravel, maxBlankMass].compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 > 0 }),
              (3...6).contains(patternLimit ?? 6) else { throw MCPFailure("Check the ranking and machine limits.") }
        guard pin == 0 || (0.002...300).contains(pin) else { throw MCPFailure("Choose a valid planet bore.") }
        guard (2...5).contains(count), SpurGearParameters.rimThicknessRange.contains(rim), request.thinning > 0 else {
            throw MCPFailure("Use 2–5 planets, a positive tooth thinning and a 0.1–1,000 mm ring rim.")
        }
    }

    struct Layout: Sendable {
        let sun, planet: Int
        let orbit, outer, reduction, error: Double
        var ring: Int { sun + 2 * planet }
        var spin: Double { 1 - Double(ring) / Double(planet) }
        func phase(at azimuth: Double) -> Double {
            // The sun's tooth center lies on +X. Account for the half-pitch offset at inward contact and line-of-centers rotation.
            (azimuth + 180 + (azimuth * Double(sun) - 180) / Double(planet)).remainder(dividingBy: 360 / Double(planet))
        }
    }

    func solve() throws -> [Layout] {
        let input = request, helixRad = helix * .pi / 180
        func sizes(_ bore: Double) -> [Int] {
            SpurGearParameters.teethRange.filter {
                (try? SpurGearParameters(teeth: $0, module: input.module, faceWidth: input.faceWidth, boreDiameter: bore,
                                         toothThinning: input.thinning, pressureAngleRadians: pressure, helixAngle: helixRad)) != nil
            }
        }
        var choices = [Layout](); let satellites = sizes(pin)
        for sun in sizes(input.bore) {
            try Task.checkCancellation()
            for planet in satellites {
                let ring = sun + 2 * planet, orbit = Double(sun + planet) * input.module / 2
                guard SpurGearParameters.internalTeethRange.contains(ring), (ring + sun).isMultiple(of: count),
                      input.centerDistance.map({ abs($0 - orbit) <= 1e-7 }) ?? true,
                      2 * orbit * sin(.pi / Double(count)) > Double(planet + 2) * input.module + 1e-6,
                      let wheel = try? SpurGearParameters(teeth: ring, module: input.module, faceWidth: input.faceWidth, toothThinning: input.thinning,
                                                          rimThickness: rim, pressureAngleRadians: pressure, helixAngle: -helixRad),
                      wheel.outsideDiameter <= (input.maximumOD ?? .infinity) + 1e-9 else { continue }
                let ratio = 1 + Double(ring) / Double(sun)
                choices.append(.init(sun: sun, planet: planet, orbit: orbit, outer: wheel.outsideDiameter,
                                     reduction: ratio, error: 100 * (ratio - input.target) / input.target))
            }
        }
        return choices.sorted { (abs($0.error), $0.outer, $0.sun) < (abs($1.error), $1.outer, $1.sun) }
    }

    struct Pair: Sendable {
        let input, output: Layout
        let stock, mass, error, millSpan: Double
        let setups: Int
        var od: Double { max(input.outer, output.outer) }
        var ratio: Double { input.reduction * output.reduction }
    }

    // Compare turned blanks before cutting teeth, with the carrier holes removed.
    func blanks(_ set: Layout) -> (volume: Double, grams: Double, span: Double) {
        let m = request.module, n = Double(count), plate = (Double(set.ring) - 2.5) * m
        let sun = Double(set.sun + 2) * m, planet = Double(set.planet + 2) * m, scale = Double.pi / 4
        let steel = scale * request.faceWidth * (sun * sun - request.bore * request.bore)
        let brass = scale * request.faceWidth * (set.outer * set.outer - plate * plate)
        let aluminum = scale * (request.faceWidth * n * (planet * planet - pin * pin) + thickness * (plate * plate - request.bore * request.bore - n * pin * pin))
        return (steel + brass + aluminum, 1e-6 * (steel * 7850 + brass * 8500 + aluminum * 2700), pin > 0 ? 2 * set.orbit + pin : 0)
    }

    func paired() throws -> [Pair] {
        let layouts = try solve()
        var results = [Pair]()
        for a in layouts {
            try Task.checkCancellation()
            for b in layouts {
                let error = 100 * (a.reduction * b.reduction - request.target) / request.target
                guard abs(error) <= request.tolerance + 1e-10 else { continue }
                let setups = 3 + (a.ring == b.ring ? 0 : 1) + (a.planet == b.planet ? 0 : 1) + (a.sun == b.sun ? 0 : 1)
                let x = blanks(a), y = blanks(b), grams = x.grams + y.grams, span = max(x.span, y.span)
                guard setups <= (patternLimit ?? 6), grams <= (maxBlankMass ?? .infinity) + 1e-9, span <= (millTravel ?? .infinity) + 1e-9 else { continue }
                results.append(Pair(input: a, output: b, stock: x.volume + y.volume, mass: grams, error: error, millSpan: span, setups: setups))
            }
        }
        func score(_ p: Pair) -> Double { objective == "stock" ? p.stock : objective == "mass" ? p.mass : objective == "workshop" ? Double(p.setups) : p.od }
        return results.sorted { a, b in
            let l = (score(a), abs(a.error), a.stock, a.input.sun, a.input.planet, a.output.sun)
            let r = (score(b), abs(b.error), b.stock, b.input.sun, b.input.planet, b.output.sun)
            return l == r ? a.output.planet < b.output.planet : l < r
        }
    }
}

extension MacCadMCP {
    static var planetaryTool: Tool {
        Tool("maccad_design_planetary", "Find a fixed-ring planetary reducer for the requested input sun speed / output carrier speed. Use 2–5 equally spaced planets (default 3). centerDistanceMM is the orbit radius. Outside diameter includes the ring rim (default 3 modules). Bore applies to the sun and defaults the planet pin diameter. Supply a pressure angle and signed sun helix if needed. With twoStage, search two serial stages within the ratio tolerance. Rank by compact OD, stock volume, mass of blanks, or workshop gear pattern count. Optional maxMillTravelMM screens the carrier pin envelope, maxGearPatterns limits distinct patterns and maxBlankMassGrams uses steel suns, brass rings, aluminum planets and carriers. Recheck finished mass after building. Preview inputSteps then outputSteps on one new document. Bind the returned motor template by replacing @input.ALIAS and @output.ALIAS with bodyID results before saving. Returns ranked choices and one preview_plan for a new document with native gears, a carrier plate and initial clearance checks. Optional signed motorRPM saves motion for one carrier turn. Shafts and bearings are left to the designer. No document required.",
             gearDesignSchema(["rimThicknessMM": range(SpurGearParameters.rimThicknessRange), "twoStage": boolean,
                               "objective": choice(["compact","stock","workshop","mass"]), "maxMillTravelMM": number,
                               "maxGearPatterns": intRange(3...6), "pressureAngleDegrees": range(14.5...25),
                               "pinDiameterMM": range(0...300), "helixAngleDegrees": range(-45...45), "planetCount": intRange(2...5)]),
             requiring: ["reduction", "moduleMM", "faceWidthMM"], readOnly: true)
    }

    static func designPlanetary(_ args: Arguments) async throws -> Object {
        let search = try PlanetarySearch(args), request = search.request
        if search.pair { return try await designCompound(search) }
        let choices = try await runDetached { try search.solve() }
        let matched = choices.prefix { abs($0.error) <= request.tolerance + 1e-10 }.count
        let candidates = choices.prefix(10).enumerated().map { i, g -> Object in
            ["rank": i + 1, "accepted": i < matched, "sunTeeth": g.sun, "planetTeeth": g.planet, "ringTeeth": g.ring,
             "centerDistanceMM": g.orbit, "outsideDiameterMM": g.outer, "depthMM": request.faceWidth + search.thickness + search.gap,
             "reduction": g.reduction, "errorPercent": g.error, "carrierTurnsPerSunTurn": 1 / g.reduction, "planetSpinPerCarrierTurn": g.spin]
        }
        var result: Object = ["planetCount": search.count, "targetReduction": request.target, "rank": request.rank,
                              "matchingCount": matched, "feasibleCount": choices.count, "candidates": candidates, "maxErrorPercent": request.tolerance]
        finalizeGearSearch(&result, feasible: choices.count, matched: matched, rank: request.rank,
                           noLayout: "No gears fit with this spacing and equal planet phasing. Try fewer planets, a smaller bore or a larger housing.",
                           ratioMiss: "Review the nearest available ratios before changing the error allowance.",
                           rankUnavailable: "Choose an accepted rank.") { planetarySteps(search, choices[request.rank - 1]) }
        return result
    }

    private static func designCompound(_ search: PlanetarySearch) async throws -> Object {
        let pairs = try await runDetached { try search.paired() }
        let input = search.request, pitch = input.faceWidth + search.thickness + 2 * search.gap
        let rows: [Object] = pairs.prefix(10).enumerated().map { i, p in
            ["rank": i + 1, "reduction": p.ratio, "errorPercent": p.error, "outsideDiameterMM": p.od, "blankMassGrams": p.mass,
             "millSpanMM": p.millSpan, "gearPatterns": p.setups, "blankVolumeMM3": p.stock, "bodyCount": 2 * (3 + search.count),
             "inputTeeth": [p.input.sun, p.input.planet, p.input.ring], "outputTeeth": [p.output.sun, p.output.planet, p.output.ring]]
        }
        var result: Object = ["candidates": rows, "matchingCount": pairs.count, "objective": search.objective, "stagePitchMM": pitch,
                              "depthMM": 2 * pitch - search.gap, "rank": input.rank, "densityKgM3": ["sun": 7850, "ring": 8500, "planet": 2700, "carrier": 2700]]
        guard pairs.indices.contains(input.rank - 1) else { result["status"] = pairs.isEmpty ? "noLayout" : "rankUnavailable"; return result }
        let pair = pairs[input.rank - 1]
        result["status"] = "matched"; result["inputSteps"] = planetarySteps(search, pair.input); result["outputSteps"] = planetarySteps(search, pair.output, z: -pitch)
        if let rpm = input.motorRPM {
            var stages: [Object] = [["kind": "motor", "body": "@input.sun", "axis": "z", "pivot": [0, 0, 0]]]
            for name in ["@input.", "@output."] {
                var carrier: Object = ["kind": "carrier", "body": name + "carrier", "driver": name + "sun", "axis": "z", "fixedRing": name + "ring"]
                if name == "@input." { carrier["followers"] = ["@output.sun"] }
                stages.append(carrier)
                stages += (1...search.count).map { ["kind": "planet", "axis": "z", "body": "\(name)planet\($0)", "driver": name + "carrier"] }
            }
            result["motorTemplate"] = ["rpm": rpm, "turns": pair.ratio, "stages": stages] as Object
        }
        return result
    }

    private static func planetarySteps(_ search: PlanetarySearch, _ set: PlanetarySearch.Layout, z: Double = 0) -> [Object] {
        let input = search.request
        var steps = [Object]()
        func add(_ c: String, _ a: Object, as k: String? = nil) { steps.append(planStep(c, a, as: k)) }
        func style(_ body: String, _ name: String, _ finish: String) { add("set_body", ["body": body, "name": name, "appearance": finish]) }
        func circle(_ k: String, _ d: Double, _ x: Double = 0, _ y: Double = 0) -> Object { ["id": k, "shape": "circle", "x": x, "y": y, "diameter": d] }
        let stations = (0..<search.count).map { i -> (angle: Double, x: Double, y: Double) in
            let a = Double(i) * 360 / Double(search.count); return (a, set.orbit * cos(rad(a)), set.orbit * sin(rad(a)))
        }
        var profiles = [circle("rim", (Double(set.ring) - 2.5) * input.module)]
        if input.bore > 0 { profiles.append(circle("shaft", input.bore)) }
        if search.pin > 0 { profiles += stations.enumerated().map { circle("pin\($0)", search.pin, $1.x, $1.y) } }
        add("create_sketch_geometry", ["name": "Carrier profile", "plane": "XY", "offset": z - search.gap - search.thickness, "entities": [Object](), "profiles": profiles], as: "plate")
        add("extrude", ["sketch": "$plate", "distance": search.thickness], as: "carrier")
        let carrier = "$carrier.bodyID"; style(carrier, "Planet carrier", "cobaltMetallic")
        func gear(_ key: String, _ teeth: Int, phase: Double = 0, internalGear: Bool = false) -> String {
            add("spur_gear", ["teeth": teeth, "module": input.module, "faceWidth": input.faceWidth, "toothThinning": input.thinning,
                              "phaseDegrees": phase, "pressureAngleDegrees": deg(search.pressure), "helixAngleDegrees": key == "sun" ? search.helix : -search.helix,
                              internalGear ? "rimThickness" : "boreDiameter": internalGear ? search.rim : (key == "sun" ? input.bore : search.pin)], as: key)
            if z != 0 && (key == "sun" || key == "ring") { add("move_body", ["body": "$\(key).bodyID", "translationMM": [0, 0, z]]) }
            return "$\(key).bodyID"
        }
        let sun = gear("sun", set.sun); style(sun, "Sun · \(set.sun)T", "turnedBrass")
        let ring = gear("ring", set.ring, phase: set.planet.isMultiple(of: 2) ? 0 : 180 / Double(set.ring), internalGear: true)
        style(ring, "Fixed ring · \(set.ring)T", "turnedSteel")
        var ids = [sun, ring, carrier], stages: [Object] = [["kind": "motor", "body": sun, "axis": "z", "pivot": [0, 0, 0]],
                                                            ["kind": "carrier", "body": carrier, "driver": sun, "fixedRing": ring, "axis": "z"]]
        for (i, point) in stations.enumerated() {
            let planet = gear("planet\(i + 1)", set.planet, phase: set.phase(at: point.angle))
            add("move_body", ["body": planet, "translationMM": [point.x, point.y, z]])
            // Keep larger arrays within the native edit budget of a single plan.
            if search.count <= 3 && !search.pair { style(planet, "Planet \(i + 1) · \(set.planet)T", "turnedAluminum") }
            ids.append(planet); stages.append(["kind": "planet", "body": planet, "axis": "z", "driver": carrier])
        }
        if !search.pair, let rpm = input.motorRPM { add("motor", ["action": "save", "drive": ["rpm": rpm, "turns": set.reduction, "stages": stages] as Object]) }
        add("check_clearances", ["bodyIDs": ids, "requireClear": true])
        if search.pair { steps.removeAll { $0["command"] as? String == "maccad_set_body" } }
        return steps
    }
}
